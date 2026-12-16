import AppKit
import Foundation
import SwiftUI

@MainActor
final class SnapLensAppDelegate: NSObject, NSApplicationDelegate {
    private let singleInstanceGuard = SingleInstanceGuard()
    private let settingsStore = AppSettingsStore()
    private let launchAtLogin = LaunchAtLoginManager()
    private let hotKeyManager = HotKeyManager()
    private let updater = AppUpdaterService()

    private var statusMenuController: StatusMenuController?
    private var settingsWindowController: SettingsWindowController?
    private var captureCoordinator: CaptureSessionCoordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard singleInstanceGuard.acquirePrimaryInstanceLock() else {
            NSApp.terminate(nil)
            return
        }

        NSApp.setActivationPolicy(.accessory)

        let settingsVC = SettingsWindowController(
            settingsStore: settingsStore,
            launchAtLogin: launchAtLogin,
            hotKeyManager: hotKeyManager,
            updater: updater
        )
        self.settingsWindowController = settingsVC

        let coordinator = CaptureSessionCoordinator(
            settingsStore: settingsStore,
            onRequestSettings: { [weak settingsVC] in
                settingsVC?.show()
            }
        )
        self.captureCoordinator = coordinator

        let menuController = StatusMenuController(
            settingsStore: settingsStore,
            launchAtLogin: launchAtLogin,
            updater: updater
        )
        menuController.onStartCapture = { [weak coordinator] in
            coordinator?.startCapture()
        }
        menuController.onOpenSettings = { [weak settingsVC] in
            settingsVC?.show()
        }
        menuController.onQuit = {
            NSApp.terminate(nil)
        }
        self.statusMenuController = menuController

        updater.onBeforeRelaunchTerminate = { [weak self] in
            self?.hotKeyManager.stop()
            self?.singleInstanceGuard.release()
        }
        updater.onUpdateReadyToast = { release in
            CaptureToastHUD.shared.show(
                message: "SnapLens v\(release.version) 已下载就绪，点击菜单栏即可重启更新",
                icon: "arrow.down.circle.fill"
            )
        }
        updater.onUserInitiatedResultToast = { message, isError in
            CaptureToastHUD.shared.show(
                message: message,
                icon: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                accent: isError ? .orange : Color(red: 0.03, green: 0.76, blue: 0.38)
            )
        }
        updater.start()

        settingsStore.onHotKeyChanged = { [weak hotKeyManager] preset in
            hotKeyManager?.updatePreset(preset)
        }
        hotKeyManager.onTriggerCapture = { [weak coordinator] in
            coordinator?.startCapture()
        }
        hotKeyManager.start(preset: settingsStore.config.hotKeyPreset)

        singleInstanceGuard.observeReopenRequests { [weak settingsVC] in
            settingsVC?.show()
        }

        // First-launch convenience: prompt HUD showing active shortcut so user knows SnapLens is live in the menu bar.
        let shortcut = settingsStore.config.hotKeyPreset.displayLabel
        CaptureToastHUD.shared.show(
            message: "SnapLens v\(updater.currentVersion) 已就绪 · 按 \(shortcut) 开始截图",
            icon: "viewfinder"
        )
    }

    func applicationWillTerminate(_ notification: Notification) {
        updater.stop()
        hotKeyManager.stop()
        singleInstanceGuard.release()
    }
}

let app = NSApplication.shared
let delegate = SnapLensAppDelegate()
app.delegate = delegate
app.run()
