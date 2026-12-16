import AppKit
import Foundation
import UniformTypeIdentifiers

/// Manages all currently pinned screenshot windows floating above other apps.
@MainActor
final class PinnedImageManager: ObservableObject {
    static let shared = PinnedImageManager()

    @Published private(set) var pinnedCount: Int = 0
    private var controllers: [PinnedImageWindowController] = []

    func pin(
        cgImage: CGImage,
        initialAppKitRect: CGRect,
        backingScaleFactor: CGFloat,
        defaultSaveURL: URL,
        playSound: Bool
    ) {
        let controller = PinnedImageWindowController(
            cgImage: cgImage,
            initialAppKitRect: initialAppKitRect,
            backingScaleFactor: backingScaleFactor,
            defaultSaveURL: defaultSaveURL,
            playSound: playSound,
            onClosed: { [weak self] closed in
                self?.remove(closed)
            },
            onCloseAllRequested: { [weak self] in
                self?.closeAll()
            }
        )
        controllers.append(controller)
        pinnedCount = controllers.count
        controller.show()

        if playSound {
            NSSound(named: NSSound.Name("Pop"))?.play()
        }
    }

    func closeAll() {
        let copy = controllers
        controllers.removeAll()
        pinnedCount = 0
        for controller in copy {
            controller.closeSilently()
        }
    }

    private func remove(_ controller: PinnedImageWindowController) {
        controllers.removeAll { $0 === controller }
        pinnedCount = controllers.count
    }
}

/// Borderless always-on-top floating panel for a single pinned screenshot.
private final class PinnedImagePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Controls a single floating pinned screenshot with drag, scroll/pinch zoom, opacity control, copy, and save.
@MainActor
final class PinnedImageWindowController: NSObject {
    private let cgImage: CGImage
    private let baseSizePoints: CGSize
    private let backingScaleFactor: CGFloat
    private let defaultSaveURL: URL
    private let playSound: Bool
    private let onClosed: (PinnedImageWindowController) -> Void
    private let onCloseAllRequested: () -> Void

    private var panel: PinnedImagePanel?
    private var contentView: PinnedImageContentView?
    private var currentScale: CGFloat = 1.0
    private var currentOpacity: CGFloat = 1.0
    private var isClosed: Bool = false

    private let minScale: CGFloat = 0.25
    private let maxScale: CGFloat = 4.0
    private let opacitySteps: [CGFloat] = [1.0, 0.80, 0.55]

    init(
        cgImage: CGImage,
        initialAppKitRect: CGRect,
        backingScaleFactor: CGFloat,
        defaultSaveURL: URL,
        playSound: Bool,
        onClosed: @escaping (PinnedImageWindowController) -> Void,
        onCloseAllRequested: @escaping () -> Void
    ) {
        self.cgImage = cgImage
        self.backingScaleFactor = max(1.0, backingScaleFactor)
        self.baseSizePoints = CGSize(
            width: max(48, round(initialAppKitRect.width)),
            height: max(48, round(initialAppKitRect.height))
        )
        self.defaultSaveURL = defaultSaveURL
        self.playSound = playSound
        self.onClosed = onClosed
        self.onCloseAllRequested = onCloseAllRequested
        super.init()

        let frame = CGRect(origin: initialAppKitRect.origin, size: baseSizePoints)
        let p = PinnedImagePanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        p.acceptsMouseMovedEvents = true
        p.becomesKeyOnlyIfNeeded = false

        let view = PinnedImageContentView(frame: CGRect(origin: .zero, size: baseSizePoints), cgImage: cgImage)
        view.onCycleOpacity = { [weak self] in self?.cycleOpacity() }
        view.onSetOpacity = { [weak self] value in self?.setOpacity(value) }
        view.onCopy = { [weak self] in self?.copyToClipboard() }
        view.onSave = { [weak self] in self?.saveToFile() }
        view.onClose = { [weak self] in self?.close() }
        view.onCloseAll = { [weak self] in self?.onCloseAllRequested() }
        view.onZoomByFactor = { [weak self] factor in self?.zoom(byFactor: factor) }
        view.onResetZoom = { [weak self] in self?.setScale(1.0) }
        view.currentOpacityProvider = { [weak self] in self?.currentOpacity ?? 1.0 }
        view.hasMultiplePinsProvider = { PinnedImageManager.shared.pinnedCount > 1 }

        p.contentView = view
        self.panel = p
        self.contentView = view
    }

    func show() {
        panel?.orderFrontRegardless()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        panel?.orderOut(nil)
        panel = nil
        contentView = nil
        onClosed(self)
    }

    func closeSilently() {
        guard !isClosed else { return }
        isClosed = true
        panel?.orderOut(nil)
        panel = nil
        contentView = nil
    }

    private func cycleOpacity() {
        let next: CGFloat
        if let idx = opacitySteps.firstIndex(where: { abs($0 - currentOpacity) < 0.06 }) {
            next = opacitySteps[(idx + 1) % opacitySteps.count]
        } else {
            next = 1.0
        }
        setOpacity(next)
    }

    private func setOpacity(_ value: CGFloat) {
        currentOpacity = max(0.35, min(1.0, value))
        panel?.alphaValue = currentOpacity
        contentView?.showTransientBadge("透明度 \(Int(round(currentOpacity * 100)))%")
    }

    private func zoom(byFactor factor: CGFloat) {
        setScale(currentScale * factor)
    }

    private func setScale(_ targetScale: CGFloat) {
        guard let panel else { return }
        let clamped = max(minScale, min(maxScale, targetScale))
        guard abs(clamped - currentScale) > 0.002 else { return }
        currentScale = clamped

        let oldFrame = panel.frame
        let center = CGPoint(x: oldFrame.midX, y: oldFrame.midY)
        let newWidth = max(64, round(baseSizePoints.width * currentScale))
        let newHeight = max(64, round(baseSizePoints.height * currentScale))
        let newOrigin = CGPoint(
            x: round(center.x - newWidth * 0.5),
            y: round(center.y - newHeight * 0.5)
        )
        let newFrame = CGRect(origin: newOrigin, size: CGSize(width: newWidth, height: newHeight))
        panel.setFrame(newFrame, display: true, animate: false)
        contentView?.showTransientBadge("\(Int(round(currentScale * 100)))%")
    }

    private func copyToClipboard() {
        let nsImage = NSImage(
            cgImage: cgImage,
            size: NSSize(
                width: CGFloat(cgImage.width) / backingScaleFactor,
                height: CGFloat(cgImage.height) / backingScaleFactor
            )
        )
        let pb = NSPasteboard.general
        pb.clearContents()
        if let png = ImageCompositor.pngData(from: cgImage) {
            pb.setData(png, forType: .png)
        }
        pb.writeObjects([nsImage])

        if playSound {
            NSSound(named: NSSound.Name("Pop"))?.play()
        }
        CaptureToastHUD.shared.show(message: "钉图已复制到剪贴板")
    }

    private func saveToFile() {
        guard let pngData = ImageCompositor.pngData(from: cgImage) else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let defaultName = "SnapLens_Pin_\(formatter.string(from: Date())).png"

        let savePanel = NSSavePanel()
        savePanel.title = "保存钉图"
        savePanel.nameFieldStringValue = defaultName
        savePanel.allowedContentTypes = [.png]
        savePanel.directoryURL = defaultSaveURL
        savePanel.canCreateDirectories = true

        NSApp.activate(ignoringOtherApps: true)
        if savePanel.runModal() == .OK, let destURL = savePanel.url {
            do {
                try pngData.write(to: destURL, options: .atomic)
                if playSound {
                    NSSound(named: NSSound.Name("Glass"))?.play()
                }
                CaptureToastHUD.shared.show(message: "已保存到 \(destURL.lastPathComponent)")
            } catch {
                CaptureToastHUD.shared.show(
                    message: "保存失败：\(error.localizedDescription)",
                    icon: "exclamationmark.triangle.fill",
                    accent: .orange
                )
            }
        }
    }
}

/// Renders the pinned screenshot with crisp Retina scaling, hover controls, zoom badge, and context menu.
@MainActor
private final class PinnedImageContentView: NSView {
    private let cgImage: CGImage
    private var trackingAreaRef: NSTrackingArea?

    private let overlayBar = NSView()
    private let badgeContainer = NSView()
    private let badgeLabel = NSTextField(labelWithString: "")
    private var badgeHideWorkItem: DispatchWorkItem?

    var onCycleOpacity: (() -> Void)?
    var onSetOpacity: ((CGFloat) -> Void)?
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onClose: (() -> Void)?
    var onCloseAll: (() -> Void)?
    var onZoomByFactor: ((CGFloat) -> Void)?
    var onResetZoom: (() -> Void)?
    var currentOpacityProvider: (() -> CGFloat)?
    var hasMultiplePinsProvider: (() -> Bool)?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(frame frameRect: NSRect, cgImage: CGImage) {
        self.cgImage = cgImage
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true

        setupHoverControls()
        setupTransientBadge()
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
            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        ctx.saveGState()
        let clipPath = CGPath(roundedRect: bounds, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.addPath(clipPath)
        ctx.clip()
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: bounds)
        ctx.restoreGState()

        // Crisp subtle dual-tone frame so pinned image edges remain sharp on both light and dark screens.
        ctx.saveGState()
        let outerRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let outerPath = CGPath(roundedRect: outerRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.addPath(outerPath)
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.32).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        let innerRect = bounds.insetBy(dx: 1.5, dy: 1.5)
        let innerPath = CGPath(roundedRect: innerRect, cornerWidth: 5, cornerHeight: 5, transform: nil)
        ctx.addPath(innerPath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(0.8)
        ctx.strokePath()
        ctx.restoreGState()
    }

    override func layout() {
        super.layout()
        let barSize = CGSize(width: 112, height: 26)
        let pad: CGFloat = 8
        overlayBar.frame = CGRect(
            x: max(pad, bounds.width - barSize.width - pad),
            y: max(pad, bounds.height - barSize.height - pad),
            width: barSize.width,
            height: barSize.height
        )
        overlayBar.isHidden = bounds.width < 120 || bounds.height < 48

        badgeLabel.sizeToFit()
        let bw = badgeLabel.frame.width + 18
        let bh: CGFloat = 24
        badgeContainer.frame = CGRect(
            x: round((bounds.width - bw) * 0.5),
            y: 10,
            width: bw,
            height: bh
        )
        badgeLabel.frame = CGRect(
            x: 9,
            y: round((bh - badgeLabel.frame.height) * 0.5),
            width: badgeLabel.frame.width,
            height: badgeLabel.frame.height
        )
    }

    private func setupHoverControls() {
        overlayBar.wantsLayer = true
        overlayBar.layer?.cornerRadius = 13
        overlayBar.layer?.backgroundColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 0.80).cgColor
        overlayBar.layer?.borderWidth = 0.7
        overlayBar.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        overlayBar.alphaValue = 0

        let stack = NSStackView(views: [
            makeOverlayButton(symbol: "circle.lefthalf.filled", tooltip: "切换透明度", action: #selector(handleCycleOpacity)),
            makeOverlayButton(symbol: "doc.on.doc", tooltip: "复制图片 (⌘C)", action: #selector(handleCopy)),
            makeOverlayButton(symbol: "square.and.arrow.down", tooltip: "保存图片 (⌘S)", action: #selector(handleSave)),
            makeOverlayButton(symbol: "xmark", tooltip: "关闭钉图 (Esc)", action: #selector(handleClose), tint: NSColor(srgbRed: 1.0, green: 0.45, blue: 0.42, alpha: 1.0))
        ])
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        overlayBar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: overlayBar.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: overlayBar.trailingAnchor, constant: -4),
            stack.topAnchor.constraint(equalTo: overlayBar.topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: overlayBar.bottomAnchor, constant: -2)
        ])

        addSubview(overlayBar)
    }

    private func makeOverlayButton(
        symbol: String,
        tooltip: String,
        action: Selector,
        tint: NSColor = NSColor.white.withAlphaComponent(0.92)
    ) -> NSButton {
        let btn = PinControlButton()
        btn.isBordered = false
        btn.bezelStyle = .regularSquare
        btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
        btn.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        btn.contentTintColor = tint
        btn.toolTip = tooltip
        btn.target = self
        btn.action = action
        return btn
    }

    private func setupTransientBadge() {
        badgeContainer.wantsLayer = true
        badgeContainer.layer?.cornerRadius = 12
        badgeContainer.layer?.backgroundColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 0.84).cgColor
        badgeContainer.layer?.borderWidth = 0.7
        badgeContainer.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        badgeContainer.alphaValue = 0

        badgeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        badgeLabel.textColor = .white
        badgeContainer.addSubview(badgeLabel)
        addSubview(badgeContainer)
    }

    func showTransientBadge(_ text: String) {
        badgeHideWorkItem?.cancel()
        badgeLabel.stringValue = text
        needsLayout = true
        layoutSubtreeIfNeeded()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            badgeContainer.animator().alphaValue = 1
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                self.badgeContainer.animator().alphaValue = 0
            }
        }
        badgeHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    // MARK: - Interactions

    override func mouseEntered(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            overlayBar.animator().alphaValue = 1
        }
    }

    override func mouseExited(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            overlayBar.animator().alphaValue = 0
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)
        if event.clickCount == 2 {
            onResetZoom?()
            return
        }
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.05 else { return }
        let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.006 : 0.045
        let factor = exp(delta * sensitivity)
        onZoomByFactor?(factor)
    }

    override func magnify(with event: NSEvent) {
        let factor = 1.0 + event.magnification
        guard factor > 0.2 else { return }
        onZoomByFactor?(factor)
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if event.keyCode == 53 { // Esc
            onClose?()
            return
        }
        if mods == .command, let ch = event.charactersIgnoringModifiers?.lowercased() {
            switch ch {
            case "c":
                onCopy?()
                return
            case "s":
                onSave?()
                return
            case "0":
                onResetZoom?()
                return
            case "=", "+":
                onZoomByFactor?(1.15)
                return
            case "-":
                onZoomByFactor?(1.0 / 1.15)
                return
            case "w":
                onClose?()
                return
            default:
                break
            }
        }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()

        let copyItem = NSMenuItem(title: "复制图片", action: #selector(handleCopy), keyEquivalent: "c")
        copyItem.target = self
        menu.addItem(copyItem)

        let saveItem = NSMenuItem(title: "另存为 PNG...", action: #selector(handleSave), keyEquivalent: "s")
        saveItem.target = self
        menu.addItem(saveItem)

        menu.addItem(.separator())

        let resetZoom = NSMenuItem(title: "还原实际大小 (100%)", action: #selector(handleResetZoom), keyEquivalent: "0")
        resetZoom.target = self
        menu.addItem(resetZoom)

        let zoomIn = NSMenuItem(title: "放大", action: #selector(handleZoomIn), keyEquivalent: "+")
        zoomIn.target = self
        menu.addItem(zoomIn)

        let zoomOut = NSMenuItem(title: "缩小", action: #selector(handleZoomOut), keyEquivalent: "-")
        zoomOut.target = self
        menu.addItem(zoomOut)

        // Opacity submenu
        let opacityMenu = NSMenu()
        let currentOpacity = currentOpacityProvider?() ?? 1.0
        for percent in [100, 85, 65, 45] {
            let item = NSMenuItem(title: "\(percent)%", action: #selector(handleSelectOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.tag = percent
            if abs(CGFloat(percent) / 100.0 - currentOpacity) < 0.08 {
                item.state = .on
            }
            opacityMenu.addItem(item)
        }
        let opacityParent = NSMenuItem(title: "透明度", action: nil, keyEquivalent: "")
        opacityParent.submenu = opacityMenu
        menu.addItem(opacityParent)

        menu.addItem(.separator())

        let closeItem = NSMenuItem(title: "关闭此钉图", action: #selector(handleClose), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)

        if hasMultiplePinsProvider?() == true {
            let closeAllItem = NSMenuItem(title: "关闭全部钉图", action: #selector(handleCloseAll), keyEquivalent: "")
            closeAllItem.target = self
            menu.addItem(closeAllItem)
        }

        return menu
    }

    @objc private func handleCycleOpacity() { onCycleOpacity?() }
    @objc private func handleCopy() { onCopy?() }
    @objc private func handleSave() { onSave?() }
    @objc private func handleClose() { onClose?() }
    @objc private func handleCloseAll() { onCloseAll?() }
    @objc private func handleResetZoom() { onResetZoom?() }
    @objc private func handleZoomIn() { onZoomByFactor?(1.15) }
    @objc private func handleZoomOut() { onZoomByFactor?(1.0 / 1.15) }
    @objc private func handleSelectOpacity(_ sender: NSMenuItem) {
        onSetOpacity?(CGFloat(sender.tag) / 100.0)
    }
}

private final class PinControlButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
