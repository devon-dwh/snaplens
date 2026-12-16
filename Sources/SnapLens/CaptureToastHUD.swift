import AppKit
import SwiftUI

/// Ephemeral native HUD toast shown after copying, saving, or copying a HEX color.
@MainActor
final class CaptureToastHUD {
    static let shared = CaptureToastHUD()

    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?

    func show(message: String, icon: String = "checkmark.circle.fill", accent: Color = Color(red: 0.03, green: 0.76, blue: 0.38)) {
        dismissTask?.cancel()
        panel?.orderOut(nil)

        let content = HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(accent)
            Text(message)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            Capsule(style: .continuous)
                .fill(Color(red: 0.11, green: 0.12, blue: 0.14).opacity(0.92))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
                )
        )
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)

        let hosting = NSHostingView(rootView: content)
        let size = hosting.fittingSize

        let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let screenFrame = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1200, height: 800)

        let frame = CGRect(
            x: screenFrame.midX - size.width / 2,
            y: screenFrame.minY + 86,
            width: size.width,
            height: size.height
        )

        let p = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = CaptureWindowLevel.toastHUD
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        p.contentView = hosting
        p.alphaValue = 0
        p.orderFrontRegardless()
        self.panel = p

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            p.animator().alphaValue = 1
        }

        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    private func dismiss() {
        guard let p = panel else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            p.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in
                p.orderOut(nil)
            }
        })
    }
}
