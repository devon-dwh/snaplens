import AppKit
import CoreGraphics
import Foundation

/// Interactive state exposed by `CaptureCanvasView` to the toolbar and coordinator.
@MainActor
final class CaptureCanvasState: ObservableObject {
    @Published var selectionRect: CGRect? = nil
    @Published var isDraggingSelection: Bool = false
    @Published var activeTool: AnnotationTool = .none
    @Published var lastShapeTool: AnnotationTool = .rectangle
    @Published var lastDrawTool: AnnotationTool = .arrow
    @Published var selectedColor: AnnotationColor = .defaultRed
    @Published var strokeWeight: StrokeWeight = .medium
    @Published var mosaicStyle: MosaicStyle = .pixelate
    @Published var selectedEmoji: String = EmojiStickerCatalog.items[0]
    @Published var annotations: [AnnotationItem] = []
    @Published var redoStack: [AnnotationItem] = []
    @Published var selectedAnnotationID: UUID? = nil

    var canUndo: Bool { !annotations.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var hasSelection: Bool {
        guard let r = selectionRect else { return false }
        return r.width >= 4 && r.height >= 4
    }
}

/// High-responsiveness AppKit canvas for a single display during a screenshot session.
/// Uses flipped top-left coordinates (`isFlipped == true`) to match CGImage pixels and window bounds 1:1.
@MainActor
final class CaptureCanvasView: NSView {
    let snapshot: DisplayCaptureSnapshot
    let state: CaptureCanvasState
    let showMagnifier: Bool
    let smartWindowDetection: Bool

    var onSelectionChanged: ((CGRect?, Bool) -> Void)?
    var onCommitCopy: (() -> Void)?
    var onCommitSave: (() -> Void)?
    var onCommitPin: (() -> Void)?
    var onCancelRequested: (() -> Void)?
    var onHexColorCopied: ((String) -> Void)?
    var onCanvasBecameActive: (() -> Void)?

    // Cached filtered images generated lazily only when the user actually uses Mosaic/Blur.
    private(set) var pixelatedImage: CGImage?
    private(set) var blurredImage: CGImage?

    private enum ResizeHandle: CaseIterable {
        case topLeft, topCenter, topRight
        case middleLeft, middleRight
        case bottomLeft, bottomCenter, bottomRight
    }

    private enum DragMode {
        case none
        case creatingSelection(anchor: CGPoint)
        case movingSelection(startPoint: CGPoint, originalRect: CGRect)
        case resizingSelection(handle: ResizeHandle, startPoint: CGPoint, originalRect: CGRect)
        case drawingAnnotation(startPoint: CGPoint)
        case draggingAnnotation(id: UUID, lastPoint: CGPoint)
    }

    private var dragMode: DragMode = .none
    private var draftAnnotation: AnnotationItem?
    private var hoverPoint: CGPoint?
    private var hoveredWindow: DetectedWindowRect?
    private var trackingAreaRef: NSTrackingArea?
    private var inlineTextField: NSTextField?
    private var inlineTextOrigin: CGPoint?
    private var selectionCreatedAt: TimeInterval = 0
    private var lastMouseUpTimestamp: TimeInterval = 0
    private var lastStationaryClickInSelection: (time: TimeInterval, point: CGPoint)?

    // Signature WeChat capture green (#07C160)
    private let wechatGreen = NSColor(srgbRed: 0.027, green: 0.757, blue: 0.376, alpha: 1.0)

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(
        snapshot: DisplayCaptureSnapshot,
        state: CaptureCanvasState,
        showMagnifier: Bool,
        smartWindowDetection: Bool,
        initialGlobalMouseLocation: CGPoint? = nil
    ) {
        self.snapshot = snapshot
        self.state = state
        self.showMagnifier = showMagnifier
        self.smartWindowDetection = smartWindowDetection
        super.init(frame: CGRect(origin: .zero, size: snapshot.displaySizePoints))
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        // Pre-populate hover point & hovered window before Frame 1 renders so there is zero
        // all-dark -> bright-window flash when the overlay first appears.
        if let globalPt = initialGlobalMouseLocation,
           NSMouseInRect(globalPt, snapshot.screen.frame, false) {
            let sf = snapshot.screen.frame
            let localPt = CGPoint(
                x: max(0, min(sf.width, globalPt.x - sf.minX)),
                y: max(0, min(sf.height, sf.maxY - globalPt.y))
            )
            self.hoverPoint = localPt
            if smartWindowDetection {
                self.hoveredWindow = snapshot.windowRects.first { $0.rect.contains(localPt) }
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    // MARK: - Public Actions from Toolbar / Shortcuts

    func selectTool(_ tool: AnnotationTool) {
        commitInlineTextIfNeeded()
        if state.activeTool == tool {
            state.activeTool = .none
        } else {
            state.activeTool = tool
            if tool == .mosaic {
                ensureMosaicTexturesReady()
            }
        }
        state.selectedAnnotationID = nil
        updateCursorForCurrentContext()
        needsDisplay = true
    }

    func undo() {
        commitInlineTextIfNeeded()
        guard let last = state.annotations.popLast() else { return }
        state.redoStack.append(last)
        if state.selectedAnnotationID == last.id {
            state.selectedAnnotationID = nil
        }
        needsDisplay = true
    }

    func redo() {
        commitInlineTextIfNeeded()
        guard let item = state.redoStack.popLast() else { return }
        state.annotations.append(item)
        needsDisplay = true
    }

    func deleteSelectedAnnotation() {
        guard let id = state.selectedAnnotationID,
              let idx = state.annotations.firstIndex(where: { $0.id == id }) else {
            return
        }
        let removed = state.annotations.remove(at: idx)
        state.redoStack.append(removed)
        state.selectedAnnotationID = nil
        needsDisplay = true
    }

    func commitInlineTextIfNeeded() {
        guard let field = inlineTextField, let origin = inlineTextOrigin else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.removeFromSuperview()
        inlineTextField = nil
        inlineTextOrigin = nil

        if !text.isEmpty {
            let item = AnnotationItem.text(
                id: UUID(),
                origin: origin,
                text: text,
                color: state.selectedColor,
                fontSize: state.strokeWeight.fontSize
            )
            state.annotations.append(item)
            state.redoStack.removeAll()
        }
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func cancelInlineTextIfActive() -> Bool {
        guard let field = inlineTextField else { return false }
        field.removeFromSuperview()
        inlineTextField = nil
        inlineTextOrigin = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
        return true
    }

    func makeCompositedSelectionImage() -> CGImage? {
        commitInlineTextIfNeeded()
        guard let rect = state.selectionRect else { return nil }
        let hasMosaic = state.annotations.contains {
            if case .mosaic = $0 { return true }
            return false
        }
        if hasMosaic {
            ensureMosaicTexturesReady()
        }
        return ImageCompositor.compositeSelection(
            snapshot: snapshot,
            selectionRect: rect,
            annotations: state.annotations,
            pixelatedImage: pixelatedImage,
            blurredImage: blurredImage
        )
    }

    private func ensureMosaicTexturesReady() {
        if pixelatedImage == nil {
            pixelatedImage = ImageCompositor.makeFilteredImage(
                from: snapshot.image,
                style: .pixelate,
                scale: snapshot.backingScaleFactor
            )
        }
        if blurredImage == nil {
            blurredImage = ImageCompositor.makeFilteredImage(
                from: snapshot.image,
                style: .blur,
                scale: snapshot.backingScaleFactor
            )
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Frozen Retina display image is rendered directly by the GPU CALayer backdrop underneath this view.
        // 1. Draw committed + draft annotations clipped inside the selection rectangle.
        if let sel = state.selectionRect, sel.width >= 2, sel.height >= 2 {
            ctx.saveGState()
            ctx.clip(to: sel)

            let allItems = draftAnnotation.map { state.annotations + [$0] } ?? state.annotations
            let mosaics = allItems.filter {
                if case .mosaic = $0 { return true }
                return false
            }
            let vectors = allItems.filter {
                if case .mosaic = $0 { return false }
                return true
            }

            for item in mosaics + vectors {
                ImageCompositor.draw(
                    annotation: item,
                    in: ctx,
                    offset: .zero,
                    pixelatedImage: pixelatedImage,
                    blurredImage: blurredImage,
                    fullDisplaySize: bounds.size
                )
            }

            // Selected annotation highlight frame
            if let selID = state.selectedAnnotationID,
               let selectedItem = state.annotations.first(where: { $0.id == selID }) {
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
                ctx.setLineWidth(1.2)
                ctx.setLineDash(phase: 0, lengths: [4, 3])
                ctx.stroke(selectedItem.boundingRect)
                ctx.restoreGState()
            }

            ctx.restoreGState()
        }

        // 3. Dimmed overlay outside the active selection (or hovered window before selection).
        let clearRect: CGRect? = state.selectionRect ?? hoveredWindow?.rect
        ctx.saveGState()
        let dimPath = CGMutablePath()
        dimPath.addRect(bounds)
        if let clearRect, clearRect.width >= 2, clearRect.height >= 2 {
            dimPath.addRect(clearRect)
        }
        ctx.addPath(dimPath)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.42).cgColor)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        // 4. Selection frame (or smart window hover outline).
        if let sel = state.selectionRect, sel.width >= 2, sel.height >= 2 {
            drawSelectionFrame(in: ctx, rect: sel, showHandles: !state.isDraggingSelection)
            drawDimensionPill(in: ctx, rect: sel, subtitle: nil)
        } else if let win = hoveredWindow {
            drawSelectionFrame(in: ctx, rect: win.rect, showHandles: false)
            let label = win.ownerName.isEmpty ? nil : win.ownerName
            drawDimensionPill(in: ctx, rect: win.rect, subtitle: label)
        }

        // 5. Pixel magnifier loupe while hovering before selection or dragging selection edges.
        if showMagnifier, let pt = hoverPoint {
            let shouldShowLoupe: Bool
            switch dragMode {
            case .creatingSelection, .resizingSelection:
                shouldShowLoupe = true
            case .none:
                shouldShowLoupe = !state.hasSelection
            default:
                shouldShowLoupe = false
            }
            if shouldShowLoupe {
                drawMagnifierLoupe(in: ctx, at: pt)
            }
        }
    }

    private func drawSelectionFrame(in ctx: CGContext, rect: CGRect, showHandles: Bool) {
        ctx.saveGState()
        ctx.setStrokeColor(wechatGreen.cgColor)
        ctx.setLineWidth(2.0)
        ctx.stroke(rect)

        if showHandles {
            ctx.setFillColor(wechatGreen.cgColor)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
            ctx.setLineWidth(1.0)
            for handle in ResizeHandle.allCases {
                let hr = handleRect(for: handle, in: rect)
                ctx.fillEllipse(in: hr)
                ctx.strokeEllipse(in: hr)
            }
        }
        ctx.restoreGState()
    }

    private func drawDimensionPill(in ctx: CGContext, rect: CGRect, subtitle: String?) {
        let w = Int(round(rect.width))
        let h = Int(round(rect.height))
        let label = subtitle.map { "\(w) × \(h)  ·  \($0)" } ?? "\(w) × \(h)"

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let textSize = (label as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 9
        let padY: CGFloat = 4
        let pillW = ceil(textSize.width) + padX * 2
        let pillH = ceil(textSize.height) + padY * 2

        let pillX = max(8, min(rect.minX, bounds.width - pillW - 8))
        let pillY: CGFloat = rect.minY >= pillH + 10 ? (rect.minY - pillH - 6) : (rect.minY + 8)
        let pillRect = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)

        ctx.saveGState()
        let bgPath = CGPath(roundedRect: pillRect, cornerWidth: 5, cornerHeight: 5, transform: nil)
        ctx.addPath(bgPath)
        ctx.setFillColor(NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 0.84).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        (label as NSString).draw(
            at: CGPoint(x: pillRect.minX + padX, y: pillRect.minY + padY - 0.5),
            withAttributes: attrs
        )
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawMagnifierLoupe(in ctx: CGContext, at point: CGPoint) {
        let loupeW: CGFloat = 132
        let previewH: CGFloat = 94
        let infoH: CGFloat = 34
        let totalH = previewH + infoH

        var originX = point.x + 20
        var originY = point.y + 20
        if originX + loupeW > bounds.width - 10 {
            originX = point.x - loupeW - 20
        }
        if originY + totalH > bounds.height - 10 {
            originY = point.y - totalH - 20
        }
        let cardRect = CGRect(x: originX, y: originY, width: loupeW, height: totalH)
        let previewRect = CGRect(x: cardRect.minX, y: cardRect.minY, width: loupeW, height: previewH)
        let infoRect = CGRect(x: cardRect.minX, y: previewRect.maxY, width: loupeW, height: infoH)

        ctx.saveGState()
        let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.setShadow(offset: CGSize(width: 0, height: 4), blur: 12, color: NSColor.black.withAlphaComponent(0.45).cgColor)
        ctx.addPath(cardPath)
        ctx.setFillColor(NSColor(srgbRed: 0.10, green: 0.11, blue: 0.13, alpha: 0.94).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        // Zoomed pixel preview
        ctx.saveGState()
        ctx.addPath(cardPath)
        ctx.clip()

        let sampleRadiusPoints: CGFloat = 8
        let cropLocal = CGRect(
            x: point.x - sampleRadiusPoints,
            y: point.y - sampleRadiusPoints * (previewH / loupeW),
            width: sampleRadiusPoints * 2,
            height: sampleRadiusPoints * 2 * (previewH / loupeW)
        )
        if let zoomed = snapshot.croppedCGImage(for: cropLocal) {
            ctx.saveGState()
            ctx.translateBy(x: 0, y: previewRect.minY + previewRect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .none
            ctx.draw(zoomed, in: previewRect)
            ctx.restoreGState()
        }

        // Crosshair inside loupe
        let cx = previewRect.midX
        let cy = previewRect.midY
        ctx.setStrokeColor(wechatGreen.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(1.5)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: previewRect.minX, y: cy))
        ctx.addLine(to: CGPoint(x: previewRect.maxX, y: cy))
        ctx.move(to: CGPoint(x: cx, y: previewRect.minY))
        ctx.addLine(to: CGPoint(x: cx, y: previewRect.maxY))
        ctx.strokePath()

        // Info footer: coordinates + HEX
        ctx.setFillColor(NSColor(srgbRed: 0.10, green: 0.11, blue: 0.13, alpha: 0.96).cgColor)
        ctx.fill(infoRect)

        let hex = sampledHexColor(at: point) ?? "#------"
        let infoText = "\(Int(point.x)),\(Int(point.y))  \(hex)"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.92)
        ]
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        (infoText as NSString).draw(at: CGPoint(x: infoRect.minX + 8, y: infoRect.minY + 4), withAttributes: attrs)
        let tipAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.55)
        ]
        ("按 C 复制色值" as NSString).draw(at: CGPoint(x: infoRect.minX + 8, y: infoRect.minY + 18), withAttributes: tipAttrs)
        NSGraphicsContext.restoreGraphicsState()

        ctx.restoreGState()

        // Outer crisp border
        ctx.saveGState()
        ctx.addPath(cardPath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.28).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func sampledHexColor(at localPoint: CGPoint) -> String? {
        let px = max(0, min(snapshot.image.width - 1, Int(round(localPoint.x * snapshot.pixelScaleX))))
        let py = max(0, min(snapshot.image.height - 1, Int(round(localPoint.y * snapshot.pixelScaleY))))
        guard let onePx = snapshot.image.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else {
            return nil
        }
        var rgba: [UInt8] = [0, 0, 0, 0]
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: &rgba,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.draw(onePx, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return String(format: "#%02X%02X%02X", rgba[0], rgba[1], rgba[2])
    }

    // MARK: - Mouse Events

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        hoverPoint = pt
        if !state.hasSelection && smartWindowDetection {
            hoveredWindow = snapshot.windowRects.first { $0.rect.contains(pt) }
        } else {
            hoveredWindow = nil
        }
        updateCursorForCurrentContext(at: pt)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hoverPoint = nil
        if !state.hasSelection {
            hoveredWindow = nil
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        onCanvasBecameActive?()
        window?.makeFirstResponder(self)
        let pt = convert(event.locationInWindow, from: nil)
        hoverPoint = pt

        // Commit any open inline text editor first.
        if inlineTextField != nil {
            commitInlineTextIfNeeded()
            return
        }

        // Case 1: No selection yet -> start dragging a new selection (or click to lock hovered window).
        guard let sel = state.selectionRect, sel.width >= 4, sel.height >= 4 else {
            lastStationaryClickInSelection = nil
            state.isDraggingSelection = true
            dragMode = .creatingSelection(anchor: pt)
            onSelectionChanged?(nil, true)
            needsDisplay = true
            return
        }

        // Case 2: Deliberate double-click inside an ALREADY-existing selection with no active tool -> finish & copy.
        // Guarded so clicking/double-clicking a hovered window or clicking right after drag creation never auto-copies.
        if event.clickCount == 2,
           state.activeTool == .none,
           sel.contains(pt),
           hitTestResizeHandle(at: pt, in: sel) == nil,
           !state.annotations.contains(where: { $0.hitTest(point: pt) }),
           event.timestamp - selectionCreatedAt > 0.6,
           let prev = lastStationaryClickInSelection,
           hypot(pt.x - prev.point.x, pt.y - prev.point.y) <= 8 {
            lastStationaryClickInSelection = nil
            onCommitCopy?()
            return
        }

        // Case 3: Resize handle hit-test (always allowed even when a tool is active so adjusting crop is effortless).
        if let handle = hitTestResizeHandle(at: pt, in: sel) {
            lastStationaryClickInSelection = nil
            state.isDraggingSelection = true
            dragMode = .resizingSelection(handle: handle, startPoint: pt, originalRect: sel)
            onSelectionChanged?(sel, true)
            needsDisplay = true
            return
        }

        // Case 4: Active drawing / stamping tool inside selection.
        if state.activeTool != .none, sel.contains(pt) {
            lastStationaryClickInSelection = nil
            handleToolMouseDown(at: pt)
            return
        }

        // Case 5: No active tool -> hit-test existing vector annotations to drag/select them.
        if state.activeTool == .none, sel.contains(pt) {
            if let hit = state.annotations.reversed().first(where: { $0.hitTest(point: pt) }) {
                lastStationaryClickInSelection = nil
                state.selectedAnnotationID = hit.id
                dragMode = .draggingAnnotation(id: hit.id, lastPoint: pt)
                needsDisplay = true
                return
            }
            state.selectedAnnotationID = nil
            lastStationaryClickInSelection = (event.timestamp, pt)
            state.isDraggingSelection = true
            dragMode = .movingSelection(startPoint: pt, originalRect: sel)
            onSelectionChanged?(sel, true)
            needsDisplay = true
            return
        }

        // Clicking outside selection without a tool starts a fresh selection.
        lastStationaryClickInSelection = nil
        state.annotations.removeAll()
        state.redoStack.removeAll()
        state.selectedAnnotationID = nil
        state.activeTool = .none
        state.selectionRect = nil
        state.isDraggingSelection = true
        dragMode = .creatingSelection(anchor: pt)
        onSelectionChanged?(nil, true)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = clampedPoint(convert(event.locationInWindow, from: nil))
        hoverPoint = pt
        let shiftHeld = event.modifierFlags.contains(.shift)

        switch dragMode {
        case .none:
            break

        case .creatingSelection(let anchor):
            let r = CGRect(
                x: min(anchor.x, pt.x),
                y: min(anchor.y, pt.y),
                width: abs(pt.x - anchor.x),
                height: abs(pt.y - anchor.y)
            )
            if r.width >= 4 || r.height >= 4 {
                hoveredWindow = nil
                state.selectionRect = r
                onSelectionChanged?(r, true)
            }
            needsDisplay = true

        case .movingSelection(let startPoint, let originalRect):
            let dx = pt.x - startPoint.x
            let dy = pt.y - startPoint.y
            if hypot(dx, dy) > 4 {
                lastStationaryClickInSelection = nil
            }
            var moved = originalRect.offsetBy(dx: dx, dy: dy)
            moved.origin.x = max(0, min(bounds.width - moved.width, moved.origin.x))
            moved.origin.y = max(0, min(bounds.height - moved.height, moved.origin.y))
            state.selectionRect = moved
            onSelectionChanged?(moved, true)
            needsDisplay = true

        case .resizingSelection(let handle, let startPoint, let originalRect):
            let resized = resizedRect(originalRect, handle: handle, delta: CGPoint(x: pt.x - startPoint.x, y: pt.y - startPoint.y))
            state.selectionRect = resized
            onSelectionChanged?(resized, true)
            needsDisplay = true

        case .drawingAnnotation(let startPoint):
            updateDraftAnnotation(from: startPoint, to: pt, constrain: shiftHeld)
            needsDisplay = true

        case .draggingAnnotation(let id, let lastPoint):
            let delta = CGPoint(x: pt.x - lastPoint.x, y: pt.y - lastPoint.y)
            if let idx = state.annotations.firstIndex(where: { $0.id == id }) {
                state.annotations[idx] = state.annotations[idx].translated(by: delta)
            }
            dragMode = .draggingAnnotation(id: id, lastPoint: pt)
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = clampedPoint(convert(event.locationInWindow, from: nil))
        hoverPoint = pt

        switch dragMode {
        case .creatingSelection(let anchor):
            let dist = hypot(pt.x - anchor.x, pt.y - anchor.y)
            if dist < 5, let win = hoveredWindow {
                state.selectionRect = win.rect
                hoveredWindow = nil
            } else if let r = state.selectionRect, r.width < 6 || r.height < 6 {
                state.selectionRect = nil
            }
            if state.selectionRect != nil {
                selectionCreatedAt = event.timestamp
            }
            lastStationaryClickInSelection = nil
            state.isDraggingSelection = false
            onSelectionChanged?(state.selectionRect, false)

        case .movingSelection, .resizingSelection:
            state.isDraggingSelection = false
            onSelectionChanged?(state.selectionRect, false)

        case .drawingAnnotation:
            if let finished = draftAnnotation {
                state.annotations.append(finished)
                state.redoStack.removeAll()
                draftAnnotation = nil
            }

        case .draggingAnnotation, .none:
            break
        }

        dragMode = .none
        lastMouseUpTimestamp = event.timestamp
        updateCursorForCurrentContext(at: pt)
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        // Right-click cancels active selection or exits capture (just like WeChat / Snipaste).
        if inlineTextField != nil {
            _ = cancelInlineTextIfActive()
            return
        }
        if state.hasSelection {
            state.selectionRect = nil
            state.annotations.removeAll()
            state.redoStack.removeAll()
            state.activeTool = .none
            state.selectedAnnotationID = nil
            onSelectionChanged?(nil, false)
            needsDisplay = true
        } else {
            onCancelRequested?()
        }
    }

    // MARK: - Keyboard Shortcuts

    /// Filters out synthetic keyboard events (such as `⌘C`) injected by external drag-to-translate
    /// or clipboard helper apps (e.g. NotchIsland, Youdao, Bob, PopClip) right after a mouse drag.
    private func isSyntheticExternalKeyEvent(_ event: NSEvent) -> Bool {
        guard let cgEvent = event.cgEvent else { return false }
        let sourcePID = cgEvent.getIntegerValueField(.eventSourceUnixProcessID)
        let myPID = Int64(ProcessInfo.processInfo.processIdentifier)
        if sourcePID != 0 && sourcePID != myPID {
            return true
        }
        if cgEvent.getIntegerValueField(.eventSourceUserData) != 0 {
            return true
        }
        return false
    }

    override func keyDown(with event: NSEvent) {
        if isSyntheticExternalKeyEvent(event) {
            return
        }

        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if event.keyCode == 53 { // Escape
            if cancelInlineTextIfActive() { return }
            onCancelRequested?()
            return
        }

        if event.keyCode == 36 || event.keyCode == 76 { // Return / Keypad Enter
            if state.hasSelection {
                onCommitCopy?()
                return
            }
        }

        // Delete / Backspace -> remove selected annotation
        if event.keyCode == 51 || event.keyCode == 117 {
            if state.selectedAnnotationID != nil {
                deleteSelectedAnnotation()
                return
            }
        }

        // ⌘Z / ⇧⌘Z -> Undo / Redo
        if mods.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z" {
            if mods.contains(.shift) {
                redo()
            } else {
                undo()
            }
            return
        }

        // ⌘C -> Copy & finish (guarded against any residual drag-selection copy triggers right after mouseUp)
        if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "c" {
            if state.hasSelection, event.timestamp - lastMouseUpTimestamp > 0.6 {
                onCommitCopy?()
                return
            }
            return
        }

        // ⌘S -> Save
        if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "s" {
            if state.hasSelection {
                onCommitSave?()
                return
            }
        }

        // ⌘P -> Pin screenshot floating on screen
        if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "p" {
            if state.hasSelection {
                onCommitPin?()
                return
            }
        }

        // 'c' while hovering before selection -> copy HEX color under magnifier
        if mods.isEmpty, event.charactersIgnoringModifiers?.lowercased() == "c", !state.hasSelection,
           let pt = hoverPoint, let hex = sampledHexColor(at: pt) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(hex, forType: .string)
            onHexColorCopied?(hex)
            return
        }

        // Arrow keys -> nudge selection by 1pt (or 10pt with Shift)
        if state.hasSelection, var sel = state.selectionRect {
            let step: CGFloat = mods.contains(.shift) ? 10 : 1
            var nudged = true
            switch event.keyCode {
            case 123: sel.origin.x = max(0, sel.origin.x - step)
            case 124: sel.origin.x = min(bounds.width - sel.width, sel.origin.x + step)
            case 126: sel.origin.y = max(0, sel.origin.y - step)
            case 125: sel.origin.y = min(bounds.height - sel.height, sel.origin.y + step)
            default: nudged = false
            }
            if nudged {
                state.selectionRect = sel
                onSelectionChanged?(sel, false)
                needsDisplay = true
                return
            }
        }

        // Consume unhandled keys during active capture overlay to prevent macOS system beeps.
    }

    // MARK: - Tool Helpers

    private func handleToolMouseDown(at pt: CGPoint) {
        switch state.activeTool {
        case .none:
            break
        case .text:
            beginInlineTextEntry(at: pt)
        case .emoji:
            let item = AnnotationItem.emoji(
                id: UUID(),
                center: pt,
                emoji: state.selectedEmoji,
                size: state.strokeWeight.emojiSize
            )
            state.annotations.append(item)
            state.redoStack.removeAll()
            needsDisplay = true
        case .pen:
            draftAnnotation = .pen(
                id: UUID(),
                points: [pt],
                color: state.selectedColor,
                lineWidth: state.strokeWeight.lineWidth
            )
            dragMode = .drawingAnnotation(startPoint: pt)
        case .mosaic:
            ensureMosaicTexturesReady()
            draftAnnotation = .mosaic(
                id: UUID(),
                points: [pt],
                brushWidth: state.strokeWeight.mosaicBrushWidth,
                style: state.mosaicStyle
            )
            dragMode = .drawingAnnotation(startPoint: pt)
            needsDisplay = true
        case .rectangle, .ellipse, .arrow:
            dragMode = .drawingAnnotation(startPoint: pt)
        }
    }

    private func updateDraftAnnotation(from start: CGPoint, to end: CGPoint, constrain: Bool) {
        switch state.activeTool {
        case .rectangle:
            let rect = makeShapeRect(from: start, to: end, square: constrain)
            draftAnnotation = .rectangle(
                id: draftAnnotation?.id ?? UUID(),
                rect: rect,
                color: state.selectedColor,
                lineWidth: state.strokeWeight.lineWidth
            )
        case .ellipse:
            let rect = makeShapeRect(from: start, to: end, square: constrain)
            draftAnnotation = .ellipse(
                id: draftAnnotation?.id ?? UUID(),
                rect: rect,
                color: state.selectedColor,
                lineWidth: state.strokeWeight.lineWidth
            )
        case .arrow:
            let targetEnd = constrain ? snapped45DegreeEnd(from: start, to: end) : end
            draftAnnotation = .arrow(
                id: draftAnnotation?.id ?? UUID(),
                start: start,
                end: targetEnd,
                color: state.selectedColor,
                lineWidth: state.strokeWeight.lineWidth
            )
        case .pen:
            if case .pen(let id, var pts, let color, let lw) = draftAnnotation {
                if let last = pts.last, hypot(end.x - last.x, end.y - last.y) >= 1.5 {
                    pts.append(end)
                }
                draftAnnotation = .pen(id: id, points: pts, color: color, lineWidth: lw)
            }
        case .mosaic:
            if case .mosaic(let id, var pts, let bw, let style) = draftAnnotation {
                if let last = pts.last, hypot(end.x - last.x, end.y - last.y) >= 2.0 {
                    pts.append(end)
                }
                draftAnnotation = .mosaic(id: id, points: pts, brushWidth: bw, style: style)
            }
        case .none, .text, .emoji:
            break
        }
    }

    private func beginInlineTextEntry(at pt: CGPoint) {
        commitInlineTextIfNeeded()
        let fontSize = state.strokeWeight.fontSize
        let fieldHeight = max(28, fontSize + 12)
        let field = NSTextField(frame: CGRect(x: pt.x - 4, y: pt.y - 4, width: 220, height: fieldHeight))
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = NSColor.black.withAlphaComponent(0.35)
        field.textColor = state.selectedColor.nsColor
        field.font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        field.focusRingType = .none
        field.placeholderString = "输入文字，回车确认"
        field.wantsLayer = true
        field.layer?.cornerRadius = 4
        field.layer?.borderWidth = 1.2
        field.layer?.borderColor = wechatGreen.cgColor
        field.delegate = self

        addSubview(field)
        inlineTextField = field
        inlineTextOrigin = pt
        window?.makeFirstResponder(field)
    }

    // MARK: - Geometry Helpers

    private func makeShapeRect(from start: CGPoint, to end: CGPoint, square: Bool) -> CGRect {
        var dx = end.x - start.x
        var dy = end.y - start.y
        if square {
            let side = max(abs(dx), abs(dy))
            dx = dx >= 0 ? side : -side
            dy = dy >= 0 ? side : -side
        }
        return CGRect(
            x: min(start.x, start.x + dx),
            y: min(start.y, start.y + dy),
            width: abs(dx),
            height: abs(dy)
        )
    }

    private func snapped45DegreeEnd(from start: CGPoint, to end: CGPoint) -> CGPoint {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let len = hypot(dx, dy)
        let angle = atan2(dy, dx)
        let snapped = round(angle / (.pi / 4)) * (.pi / 4)
        return CGPoint(x: start.x + cos(snapped) * len, y: start.y + sin(snapped) * len)
    }

    private func handleRect(for handle: ResizeHandle, in rect: CGRect) -> CGRect {
        let size: CGFloat = 8
        let half = size / 2
        let pt: CGPoint
        switch handle {
        case .topLeft: pt = CGPoint(x: rect.minX, y: rect.minY)
        case .topCenter: pt = CGPoint(x: rect.midX, y: rect.minY)
        case .topRight: pt = CGPoint(x: rect.maxX, y: rect.minY)
        case .middleLeft: pt = CGPoint(x: rect.minX, y: rect.midY)
        case .middleRight: pt = CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomLeft: pt = CGPoint(x: rect.minX, y: rect.maxY)
        case .bottomCenter: pt = CGPoint(x: rect.midX, y: rect.maxY)
        case .bottomRight: pt = CGPoint(x: rect.maxX, y: rect.maxY)
        }
        return CGRect(x: pt.x - half, y: pt.y - half, width: size, height: size)
    }

    private func hitTestResizeHandle(at point: CGPoint, in rect: CGRect) -> ResizeHandle? {
        for handle in ResizeHandle.allCases {
            if handleRect(for: handle, in: rect).insetBy(dx: -5, dy: -5).contains(point) {
                return handle
            }
        }
        return nil
    }

    private func resizedRect(_ original: CGRect, handle: ResizeHandle, delta: CGPoint) -> CGRect {
        var minX = original.minX
        var maxX = original.maxX
        var minY = original.minY
        var maxY = original.maxY

        switch handle {
        case .topLeft: minX += delta.x; minY += delta.y
        case .topCenter: minY += delta.y
        case .topRight: maxX += delta.x; minY += delta.y
        case .middleLeft: minX += delta.x
        case .middleRight: maxX += delta.x
        case .bottomLeft: minX += delta.x; maxY += delta.y
        case .bottomCenter: maxY += delta.y
        case .bottomRight: maxX += delta.x; maxY += delta.y
        }

        let normMinX = max(0, min(minX, maxX))
        let normMaxX = min(bounds.width, max(minX, maxX))
        let normMinY = max(0, min(minY, maxY))
        let normMaxY = min(bounds.height, max(minY, maxY))
        return CGRect(
            x: normMinX,
            y: normMinY,
            width: max(8, normMaxX - normMinX),
            height: max(8, normMaxY - normMinY)
        )
    }

    private func clampedPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: max(0, min(bounds.width, point.x)),
            y: max(0, min(bounds.height, point.y))
        )
    }

    private func updateCursorForCurrentContext(at point: CGPoint? = nil) {
        if !state.hasSelection {
            NSCursor.crosshair.set()
            return
        }
        guard let sel = state.selectionRect else {
            NSCursor.crosshair.set()
            return
        }
        if let pt = point, let handle = hitTestResizeHandle(at: pt, in: sel) {
            switch handle {
            case .topCenter, .bottomCenter: NSCursor.resizeUpDown.set()
            case .middleLeft, .middleRight: NSCursor.resizeLeftRight.set()
            default: NSCursor.crosshair.set()
            }
            return
        }
        if state.activeTool == .text {
            NSCursor.iBeam.set()
        } else if state.activeTool != .none {
            NSCursor.crosshair.set()
        } else if let pt = point, sel.contains(pt) {
            NSCursor.openHand.set()
        } else {
            NSCursor.crosshair.set()
        }
    }
}

extension CaptureCanvasView: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitInlineTextIfNeeded()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            _ = cancelInlineTextIfActive()
            return true
        }
        return false
    }
}
