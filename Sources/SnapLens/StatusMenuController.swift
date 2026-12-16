import AppKit
import Combine
import Foundation

/// Native macOS menu bar icon and dropdown menu for SnapLens.
@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let settingsStore: AppSettingsStore
    private let launchAtLogin: LaunchAtLoginManager

    var onStartCapture: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onQuit: (() -> Void)?

    private var menu = NSMenu()

    init(settingsStore: AppSettingsStore, launchAtLogin: LaunchAtLoginManager) {
        self.settingsStore = settingsStore
        self.launchAtLogin = launchAtLogin
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "SnapLens")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "SnapLens 截图工具"
        }

        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        launchAtLogin.refreshStatus()

        let hotkey = settingsStore.config.hotKeyPreset.displayLabel
        let captureItem = NSMenuItem(
            title: "开始截图  (\(hotkey))",
            action: #selector(handleStartCapture),
            keyEquivalent: ""
        )
        captureItem.target = self
        captureItem.image = NSImage(systemSymbolName: "crop", accessibilityDescription: nil)
        menu.addItem(captureItem)

        let pinnedCount = PinnedImageManager.shared.pinnedCount
        if pinnedCount > 0 {
            let closePinsItem = NSMenuItem(
                title: "关闭全部钉图 (\(pinnedCount))",
                action: #selector(handleCloseAllPins),
                keyEquivalent: ""
            )
            closePinsItem.target = self
            closePinsItem.image = NSImage(systemSymbolName: "pin.slash", accessibilityDescription: nil)
            menu.addItem(closePinsItem)
        }

        menu.addItem(.separator())

        // Permission status indicator
        let hasPerm = ScreenCaptureEngine.hasScreenRecordingPermission
        let permTitle = hasPerm ? "屏幕录制权限：已开启" : "屏幕录制权限：未授权（点此开启）"
        let permItem = NSMenuItem(
            title: permTitle,
            action: hasPerm ? nil : #selector(handleOpenPermissionSettings),
            keyEquivalent: ""
        )
        permItem.target = self
        permItem.image = NSImage(
            systemSymbolName: hasPerm ? "checkmark.shield.fill" : "exclamationmark.shield.fill",
            accessibilityDescription: nil
        )
        menu.addItem(permItem)

        // Active AI profile quick info
        let activeProfile = settingsStore.activeAIProfile
        let aiStatus = activeProfile.isReadyToCall ? "已就绪" : "待配置 Key"
        let aiItem = NSMenuItem(
            title: "当前 AI：\(activeProfile.name) (\(aiStatus))",
            action: #selector(handleOpenSettings),
            keyEquivalent: ""
        )
        aiItem.target = self
        aiItem.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        menu.addItem(aiItem)

        menu.addItem(.separator())

        let loginItem = NSMenuItem(
            title: "开机自动启动",
            action: #selector(handleToggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = launchAtLogin.isEnabled ? .on : .off
        menu.addItem(loginItem)

        let settingsItem = NSMenuItem(
            title: "偏好设置...",
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "退出 SnapLens",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func handleStartCapture() {
        // Brief delay so the status bar menu closes cleanly before capturing the screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
            self?.onStartCapture?()
        }
    }

    @objc private func handleCloseAllPins() {
        PinnedImageManager.shared.closeAll()
    }

    @objc private func handleOpenPermissionSettings() {
        _ = ScreenCaptureEngine.requestScreenRecordingPermission()
        ScreenCaptureEngine.openScreenRecordingSettings()
    }

    @objc private func handleToggleLaunchAtLogin() {
        launchAtLogin.toggle()
    }

    @objc private func handleOpenSettings() {
        onOpenSettings?()
    }

    @objc private func handleQuit() {
        onQuit?()
    }
}
