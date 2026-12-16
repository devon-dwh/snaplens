import AppKit
import Combine
import SwiftUI

/// Shared window levels for all SnapLens capture UI.
/// Placed above Dock (20), MainMenu (24), and StatusBar (25), while staying below
/// PopUpMenu (101) so Share pickers, SwiftUI Menus, tooltips, and Chinese IME bars stay visible on top.
enum CaptureWindowLevel {
    static let overlay = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
    static let toolbar = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)
    static let aiPanel = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 4)
    static let toastHUD = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 10)
}

/// Borderless full-screen capture overlay window that receives keyboard & mouse events reliably on any Space.
/// Overrides `constrainFrameRect` so macOS never shifts the overlay below the menu bar or MacBook notch.
final class CaptureOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// GPU-backed image view that renders the frozen Retina CGImage directly via CALayer.contents
/// without any CPU bitmap redraw or implicit animations.
@MainActor
private final class FrozenImageView: NSView {
    private let image: CGImage
    private let scale: CGFloat

    init(frame: NSRect, image: CGImage, scale: CGFloat) {
        self.image = image
        self.scale = scale
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        applyLayerContents()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        applyLayerContents()
    }

    private func applyLayerContents() {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = image
        layer.contentsGravity = .resize
        layer.contentsScale = scale
        layer.isOpaque = true
        layer.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "contents": NSNull()
        ]
        CATransaction.commit()
    }
}

/// Container stacking the GPU frozen display backdrop underneath the interactive `CaptureCanvasView`.
@MainActor
private final class FrozenDisplayContainerView: NSView {
    init(frame: NSRect, snapshot: DisplayCaptureSnapshot, canvas: CaptureCanvasView) {
        super.init(frame: frame)
        wantsLayer = true

        let backdrop = FrozenImageView(
            frame: CGRect(origin: .zero, size: frame.size),
            image: snapshot.image,
            scale: snapshot.backingScaleFactor
        )
        backdrop.autoresizingMask = [.width, .height]
        addSubview(backdrop)

        canvas.frame = CGRect(origin: .zero, size: frame.size)
        canvas.autoresizingMask = [.width, .height]
        addSubview(canvas)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { true }
    override var wantsUpdateLayer: Bool { true }
}

/// Borderless floating toolbar panel that accepts immediate clicks without stealing keyboard focus from the canvas.
final class CaptureToolbarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// SwiftUI hosting view that accepts first-mouse clicks even when its panel is not the active key window.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Orchestrates a complete multi-display screenshot session:
/// captures all displays, presents full-screen canvases, positions the WeChat toolbar,
/// manages the Multimodal AI drawer, and handles Copy / Save / Share actions.
@MainActor
final class CaptureSessionCoordinator: NSObject {
    private let settingsStore: AppSettingsStore
    private let onRequestSettings: () -> Void

    private var isCapturing: Bool = false
    private var isSessionActive: Bool = false

    private var displayEntries: [(panel: CaptureOverlayPanel, canvas: CaptureCanvasView, state: CaptureCanvasState)] = []
    private weak var activeCanvas: CaptureCanvasView?
    private weak var activeState: CaptureCanvasState?
    private var previousFrontmostApp: NSRunningApplication?
    private var toolbarPanel: CaptureToolbarPanel?
    private var toolbarHostingView: FirstMouseHostingView<CaptureToolbarView>?
    private var toolbarStateCancellables: Set<AnyCancellable> = []
    private let aiPanelController = MultimodalAIPanelController()
    private var temporaryShareURL: URL?

    init(settingsStore: AppSettingsStore, onRequestSettings: @escaping () -> Void) {
        self.settingsStore = settingsStore
        self.onRequestSettings = onRequestSettings
        super.init()
    }

    func startCapture() {
        guard !isCapturing else { return }
        if isSessionActive {
            endSession()
            return
        }

        isCapturing = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isCapturing = false }
            do {
                let snapshots = try await ScreenCaptureEngine.captureAllDisplays()
                self.presentOverlay(for: snapshots)
            } catch ScreenCaptureError.permissionDenied {
                self.showPermissionPrompt()
            } catch {
                CaptureToastHUD.shared.show(
                    message: error.localizedDescription,
                    icon: "exclamationmark.triangle.fill",
                    accent: .orange
                )
            }
        }
    }

    func endSession(restorePreviousApp: Bool = true) {
        aiPanelController.close()
        toolbarStateCancellables.removeAll()
        toolbarPanel?.orderOut(nil)
        toolbarPanel = nil
        toolbarHostingView = nil

        let appToRestore = restorePreviousApp ? previousFrontmostApp : nil
        previousFrontmostApp = nil

        // Re-activate the previous app right as we dismiss the overlay so focus restores without a flash.
        if let appToRestore, appToRestore.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            appToRestore.activate()
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for entry in displayEntries {
            entry.panel.orderOut(nil)
        }
        CATransaction.commit()

        displayEntries.removeAll()
        activeCanvas = nil
        activeState = nil
        isSessionActive = false
        NSCursor.arrow.set()
    }

    // MARK: - Overlay Lifecycle

    private func presentOverlay(for snapshots: [DisplayCaptureSnapshot]) {
        isSessionActive = true

        // Remember the frontmost app BEFORE activating SnapLens so we never cause a focus flicker on entry or exit.
        let frontApp = NSWorkspace.shared.frontmostApplication
        if frontApp?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousFrontmostApp = frontApp
        } else {
            previousFrontmostApp = nil
        }

        let mouseLocation = NSEvent.mouseLocation
        var initialKeyPanel: CaptureOverlayPanel?

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        for snapshot in snapshots {
            let state = CaptureCanvasState()
            let canvas = CaptureCanvasView(
                snapshot: snapshot,
                state: state,
                showMagnifier: settingsStore.config.showMagnifier,
                smartWindowDetection: settingsStore.config.smartWindowDetection,
                initialGlobalMouseLocation: mouseLocation
            )
            let container = FrozenDisplayContainerView(
                frame: CGRect(origin: .zero, size: snapshot.displaySizePoints),
                snapshot: snapshot,
                canvas: canvas
            )

            let panel = CaptureOverlayPanel(
                contentRect: snapshot.screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.animationBehavior = .none
            panel.isOpaque = true
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = CaptureWindowLevel.overlay
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.ignoresMouseEvents = false
            panel.acceptsMouseMovedEvents = true
            panel.contentView = container
            panel.setFrame(snapshot.screen.frame, display: false)
            panel.displayIfNeeded()

            canvas.onCanvasBecameActive = { [weak self, weak canvas, weak state] in
                guard let self, let canvas, let state else { return }
                self.activateCanvas(canvas, state: state)
            }
            canvas.onSelectionChanged = { [weak self, weak canvas, weak state] rect, isDragging in
                guard let self, let canvas, let state else { return }
                self.activateCanvas(canvas, state: state)
                self.handleSelectionChanged(rect: rect, isDragging: isDragging, on: canvas, state: state)
            }
            canvas.onCommitCopy = { [weak self] in
                self?.commitCopyToClipboard()
            }
            canvas.onCommitSave = { [weak self] in
                self?.commitSaveToFile()
            }
            canvas.onCommitPin = { [weak self] in
                self?.commitPinToScreen()
            }
            canvas.onCancelRequested = { [weak self] in
                guard let self else { return }
                if self.aiPanelController.isVisible {
                    self.aiPanelController.close()
                    self.refreshToolbarContent()
                } else {
                    self.endSession()
                }
            }
            canvas.onHexColorCopied = { hex in
                CaptureToastHUD.shared.show(message: "已复制颜色 \(hex)", icon: "eyedropper.halffull")
            }

            // Show the frozen overlay FIRST so the entire screen is covered pixel-for-pixel before activating.
            panel.orderFrontRegardless()
            if NSMouseInRect(mouseLocation, snapshot.screen.frame, false) {
                initialKeyPanel = panel
            }
            displayEntries.append((panel: panel, canvas: canvas, state: state))
        }

        CATransaction.commit()

        let targetEntry = displayEntries.first(where: { $0.panel === initialKeyPanel }) ?? displayEntries.first
        if let targetEntry {
            activeCanvas = targetEntry.canvas
            activeState = targetEntry.state
            observeToolbarSizeChanges(for: targetEntry.state)
            // Activate AFTER the frozen overlays are already covering all displays, hiding any focus shift behind the overlay.
            NSApp.activate(ignoringOtherApps: true)
            targetEntry.panel.makeKeyAndOrderFront(nil)
            targetEntry.panel.makeFirstResponder(targetEntry.canvas)
        }
        NSCursor.crosshair.set()
    }

    private func activateCanvas(_ canvas: CaptureCanvasView, state: CaptureCanvasState) {
        if activeCanvas === canvas { return }
        // Clear any stale selection on other displays when user switches monitors.
        for entry in displayEntries where entry.canvas !== canvas {
            if entry.state.selectionRect != nil {
                entry.state.selectionRect = nil
                entry.state.annotations.removeAll()
                entry.state.activeTool = .none
                entry.canvas.needsDisplay = true
            }
        }
        aiPanelController.close()
        activeCanvas = canvas
        activeState = state
        observeToolbarSizeChanges(for: state)
    }

    private func observeToolbarSizeChanges(for state: CaptureCanvasState) {
        toolbarStateCancellables.removeAll()
        state.$activeTool
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.repositionToolbarIfVisible()
            }
            .store(in: &toolbarStateCancellables)
    }

    // MARK: - Floating WeChat Toolbar Placement

    private func handleSelectionChanged(
        rect: CGRect?,
        isDragging: Bool,
        on canvas: CaptureCanvasView,
        state: CaptureCanvasState
    ) {
        guard let rect, rect.width >= 6, rect.height >= 6, !isDragging else {
            toolbarPanel?.orderOut(nil)
            return
        }
        showOrUpdateToolbar(below: rect, on: canvas, state: state)
    }

    private func showOrUpdateToolbar(
        below localSelectionRect: CGRect,
        on canvas: CaptureCanvasView,
        state: CaptureCanvasState
    ) {
        let toolbarView = makeToolbarView(for: canvas, state: state)
        let hosting: FirstMouseHostingView<CaptureToolbarView>
        if let existingHosting = toolbarHostingView {
            existingHosting.rootView = toolbarView
            hosting = existingHosting
        } else {
            let created = FirstMouseHostingView(rootView: toolbarView)
            toolbarHostingView = created
            hosting = created
        }
        hosting.layoutSubtreeIfNeeded()
        let fittingSize = hosting.fittingSize

        let appKitSelection = appKitScreenRect(forLocalRect: localSelectionRect, on: canvas.snapshot.screen)
        let screen = canvas.snapshot.screen
        let toolbarOrigin = computeToolbarOrigin(
            selectionAppKitRect: appKitSelection,
            toolbarSize: fittingSize,
            screenFrame: screen.frame,
            visibleFrame: screen.visibleFrame
        )
        let targetFrame = CGRect(origin: toolbarOrigin, size: fittingSize)

        if let existing = toolbarPanel {
            if existing.contentView !== hosting {
                existing.contentView = hosting
            }
            existing.setFrame(targetFrame, display: true)
            existing.orderFrontRegardless()
        } else {
            let p = CaptureToolbarPanel(
                contentRect: targetFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.animationBehavior = .none
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.becomesKeyOnlyIfNeeded = true
            p.hidesOnDeactivate = false
            p.acceptsMouseMovedEvents = true
            p.level = CaptureWindowLevel.toolbar
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.contentView = hosting
            p.orderFrontRegardless()
            toolbarPanel = p
        }
    }

    private func repositionToolbarIfVisible() {
        guard let canvas = activeCanvas,
              let state = activeState,
              let rect = state.selectionRect,
              !state.isDraggingSelection else {
            return
        }
        showOrUpdateToolbar(below: rect, on: canvas, state: state)
    }

    private func refreshToolbarContent() {
        repositionToolbarIfVisible()
    }

    private func makeToolbarView(for canvas: CaptureCanvasView, state: CaptureCanvasState) -> CaptureToolbarView {
        CaptureToolbarView(
            state: state,
            isAIPanelOpen: aiPanelController.isVisible,
            callbacks: CaptureToolbarCallbacks(
                onOpenAI: { [weak self] preset in
                    self?.toggleAIPanel(preset: preset)
                },
                onSelectTool: { [weak self, weak canvas] tool in
                    canvas?.selectTool(tool)
                    self?.restoreCanvasKeyFocusIfNeeded()
                },
                onUndo: { [weak self, weak canvas] in
                    canvas?.undo()
                    self?.restoreCanvasKeyFocusIfNeeded()
                },
                onPin: { [weak self] in
                    self?.commitPinToScreen()
                },
                onSave: { [weak self] in
                    self?.commitSaveToFile()
                },
                onShare: { [weak self] anchorView in
                    self?.presentSharePicker(from: anchorView)
                },
                onCancel: { [weak self] in
                    self?.endSession()
                },
                onConfirmCopy: { [weak self] in
                    self?.commitCopyToClipboard()
                }
            )
        )
    }

    /// Converts top-left display-local coordinates (`isFlipped == true`) to AppKit global bottom-left coordinates.
    private func appKitScreenRect(forLocalRect local: CGRect, on screen: NSScreen) -> CGRect {
        let sf = screen.frame
        return CGRect(
            x: sf.minX + local.minX,
            y: sf.maxY - local.maxY,
            width: local.width,
            height: local.height
        )
    }

    private func restoreCanvasKeyFocusIfNeeded() {
        guard !aiPanelController.isVisible,
              let canvas = activeCanvas,
              let panel = canvas.window as? CaptureOverlayPanel else {
            return
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(canvas)
        toolbarPanel?.orderFrontRegardless()
    }

    private func computeToolbarOrigin(
        selectionAppKitRect: CGRect,
        toolbarSize: CGSize,
        screenFrame: CGRect,
        visibleFrame: CGRect
    ) -> CGPoint {
        let margin: CGFloat = 10
        let gap: CGFloat = 4
        let safeMinY = max(visibleFrame.minY + margin, screenFrame.minY + margin)
        let safeMaxY = min(visibleFrame.maxY - margin, screenFrame.maxY - margin)

        // Align right edge of toolbar with right edge of selection (just like WeChat Screenshot!),
        // clamped neatly inside the screen bounds.
        var x = selectionAppKitRect.maxX - toolbarSize.width
        x = max(screenFrame.minX + margin, min(screenFrame.maxX - toolbarSize.width - margin, x))

        // Prefer directly below the selection; flip above if insufficient room; tuck inside bottom above Dock if full-height.
        let belowY = selectionAppKitRect.minY - gap - toolbarSize.height
        let aboveY = selectionAppKitRect.maxY + gap
        let y: CGFloat
        if belowY >= safeMinY {
            y = belowY
        } else if aboveY + toolbarSize.height <= safeMaxY {
            y = aboveY
        } else {
            y = max(safeMinY, min(safeMaxY - toolbarSize.height, selectionAppKitRect.minY + margin))
        }
        return CGPoint(x: x, y: y)
    }

    // MARK: - Actions: Copy, Save, Share, Multimodal AI

    private func toggleAIPanel(preset: MultimodalAIPreset?) {
        guard let canvas = activeCanvas,
              let state = activeState,
              let selection = state.selectionRect else { return }

        if aiPanelController.isVisible && preset == nil {
            aiPanelController.close()
            refreshToolbarContent()
            return
        }

        let appKitSelection = appKitScreenRect(forLocalRect: selection, on: canvas.snapshot.screen)
        aiPanelController.show(
            near: appKitSelection,
            on: canvas.snapshot.screen,
            settingsStore: settingsStore,
            initialPreset: preset,
            imageProvider: { [weak canvas] in
                canvas?.makeCompositedSelectionImage()
            },
            onOpenSettings: { [weak self] in
                self?.endSession(restorePreviousApp: false)
                self?.onRequestSettings()
            },
            onClose: { [weak self] in
                self?.refreshToolbarContent()
            }
        )
        refreshToolbarContent()
    }

    private func commitCopyToClipboard() {
        guard let canvas = activeCanvas,
              let cgImage = canvas.makeCompositedSelectionImage() else {
            endSession()
            return
        }

        let nsImage = NSImage(
            cgImage: cgImage,
            size: NSSize(
                width: CGFloat(cgImage.width) / canvas.snapshot.backingScaleFactor,
                height: CGFloat(cgImage.height) / canvas.snapshot.backingScaleFactor
            )
        )
        let pb = NSPasteboard.general
        pb.clearContents()
        if let png = ImageCompositor.pngData(from: cgImage) {
            pb.setData(png, forType: .png)
        }
        pb.writeObjects([nsImage])

        if settingsStore.config.playCaptureSound {
            NSSound(named: NSSound.Name("Pop"))?.play()
        }

        endSession()
        CaptureToastHUD.shared.show(message: "截图已复制到剪贴板")
    }

    private func commitPinToScreen() {
        guard let canvas = activeCanvas,
              let state = activeState,
              let selection = state.selectionRect,
              let cgImage = canvas.makeCompositedSelectionImage() else {
            endSession()
            return
        }

        let appKitRect = appKitScreenRect(forLocalRect: selection, on: canvas.snapshot.screen)
        let scale = canvas.snapshot.backingScaleFactor
        let saveDir = settingsStore.defaultSaveURL
        let playSound = settingsStore.config.playCaptureSound

        endSession()
        PinnedImageManager.shared.pin(
            cgImage: cgImage,
            initialAppKitRect: appKitRect,
            backingScaleFactor: scale,
            defaultSaveURL: saveDir,
            playSound: playSound
        )
        CaptureToastHUD.shared.show(message: "已钉在屏幕上 · 滚轮缩放，右键更多操作", icon: "pin.fill")
    }

    private func commitSaveToFile() {
        guard let canvas = activeCanvas,
              let cgImage = canvas.makeCompositedSelectionImage(),
              let pngData = ImageCompositor.pngData(from: cgImage) else {
            endSession()
            return
        }

        endSession(restorePreviousApp: false)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let defaultName = "SnapLens_\(formatter.string(from: Date())).png"

        let savePanel = NSSavePanel()
        savePanel.title = "保存截图"
        savePanel.nameFieldStringValue = defaultName
        savePanel.allowedContentTypes = [.png]
        savePanel.directoryURL = settingsStore.defaultSaveURL
        savePanel.canCreateDirectories = true

        NSApp.activate(ignoringOtherApps: true)
        if savePanel.runModal() == .OK, let destURL = savePanel.url {
            do {
                try pngData.write(to: destURL, options: .atomic)
                if settingsStore.config.playCaptureSound {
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

    private func presentSharePicker(from anchorView: NSView) {
        guard let canvas = activeCanvas,
              let cgImage = canvas.makeCompositedSelectionImage(),
              let pngData = ImageCompositor.pngData(from: cgImage) else { return }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SnapLens_Share_\(Int(Date().timeIntervalSince1970)).png")
        try? pngData.write(to: tempURL, options: .atomic)
        temporaryShareURL = tempURL

        let picker = NSSharingServicePicker(items: [tempURL])
        picker.delegate = self
        picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
    }

    private func showPermissionPrompt() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "需要「屏幕录制」权限"
        alert.informativeText = "SnapLens 需要屏幕录制权限才能截取屏幕画面。请在「系统设置 → 隐私与安全性 → 录屏与系统录音」中勾选 SnapLens，开启后重新触发截图即可。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")
        if alert.runModal() == .alertFirstButtonReturn {
            ScreenCaptureEngine.openScreenRecordingSettings()
        }
    }
}

extension CaptureSessionCoordinator: NSSharingServicePickerDelegate {
    nonisolated func sharingServicePicker(
        _ sharingServicePicker: NSSharingServicePicker,
        didChoose service: NSSharingService?
    ) {
        guard service != nil else { return }
        Task { @MainActor in
            self.endSession()
        }
    }
}
