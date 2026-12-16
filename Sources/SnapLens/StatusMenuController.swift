import AppKit
import Combine
import Foundation

/// Native macOS menu bar icon and dropdown menu for SnapLens.
@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let settingsStore: AppSettingsStore
    private let launchAtLogin: LaunchAtLoginManager
    private let updater: AppUpdaterService

    var onStartCapture: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onQuit: (() -> Void)?

    private var menu = NSMenu()
    private var cancellables: Set<AnyCancellable> = []

    init(
        settingsStore: AppSettingsStore,
        launchAtLogin: LaunchAtLoginManager,
        updater: AppUpdaterService
    ) {
        self.settingsStore = settingsStore
        self.launchAtLogin = launchAtLogin
        self.updater = updater
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "SnapLens")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "SnapLens 截图工具"
        }

        updater.$status
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                self?.refreshStatusButtonBadge(for: status)
            }
            .store(in: &cancellables)

        menu.delegate = self
        statusItem.menu = menu
    }

    private func refreshStatusButtonBadge(for status: AppUpdateStatus) {
        guard let button = statusItem.button else { return }
        switch status {
        case .readyToRestart(let release):
            let img = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: "SnapLens 更新就绪")
            img?.isTemplate = true
            button.image = img
            button.toolTip = "SnapLens v\(release.version) 已下载就绪，点击重启更新"
        case .available(let release):
            let img = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "SnapLens")
            img?.isTemplate = true
            button.image = img
            button.toolTip = "SnapLens 发现新版本 v\(release.version)"
        default:
            let img = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "SnapLens")
            img?.isTemplate = true
            button.image = img
            button.toolTip = "SnapLens 截图工具 (v\(updater.currentVersion))"
        }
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

        menu.addItem(makeUpdateMenuItem())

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

    private func makeUpdateMenuItem() -> NSMenuItem {
        let item: NSMenuItem
        switch updater.status {
        case .readyToRestart(let release):
            item = NSMenuItem(
                title: "重启并更新到 v\(release.version)",
                action: #selector(handleApplyStagedUpdate),
                keyEquivalent: ""
            )
            item.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath.circle.fill", accessibilityDescription: nil)
        case .available(let release):
            item = NSMenuItem(
                title: "下载新版本 v\(release.version)...",
                action: #selector(handleDownloadAvailableUpdate),
                keyEquivalent: ""
            )
            item.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
        case .checking:
            item = NSMenuItem(title: "正在检查更新...", action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        case .downloading(let version, let progress):
            let pct = Int(round(progress * 100))
            item = NSMenuItem(title: "正在后台下载 v\(version) (\(pct)%)...", action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
        case .verifying(let version):
            item = NSMenuItem(title: "正在安全校验 v\(version)...", action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "checkmark.shield", accessibilityDescription: nil)
        case .installing(let version):
            item = NSMenuItem(title: "正在重启安装 v\(version)...", action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
        case .upToDate:
            item = NSMenuItem(
                title: "已是最新版本 (v\(updater.currentVersion))",
                action: #selector(handleCheckForUpdates),
                keyEquivalent: ""
            )
            item.image = NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: nil)
        case .failed:
            item = NSMenuItem(
                title: "检查更新失败（点击重试）",
                action: #selector(handleCheckForUpdates),
                keyEquivalent: ""
            )
            item.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        case .idle:
            item = NSMenuItem(
                title: "检查更新 (v\(updater.currentVersion))...",
                action: #selector(handleCheckForUpdates),
                keyEquivalent: ""
            )
            item.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
        }
        item.target = self
        return item
    }

    @objc private func handleCheckForUpdates() {
        updater.checkForUpdates(userInitiated: true)
    }

    @objc private func handleDownloadAvailableUpdate() {
        if let release = updater.availableRelease {
            updater.downloadAndStage(release, silent: false)
        } else {
            updater.checkForUpdates(userInitiated: true)
        }
    }

    @objc private func handleApplyStagedUpdate() {
        updater.applyStagedUpdateAndRestart()
    }

    @objc private func handleOpenSettings() {
        onOpenSettings?()
    }

    @objc private func handleQuit() {
        onQuit?()
    }
}
