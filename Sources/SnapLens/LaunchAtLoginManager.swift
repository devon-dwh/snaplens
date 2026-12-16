import Foundation
import ServiceManagement

@MainActor
final class LaunchAtLoginManager: ObservableObject {
    @Published private(set) var isEnabled: Bool = false

    private let label = "com.dwh.SnapLens"

    private var agentPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    private var isRunningAsAppBundle: Bool {
        Bundle.main.bundlePath.hasSuffix(".app")
    }

    init() {
        refreshStatus()
    }

    func refreshStatus() {
        if isRunningAsAppBundle {
            if SMAppService.mainApp.status == .enabled {
                isEnabled = true
                return
            }
        }
        isEnabled = FileManager.default.fileExists(atPath: agentPlistURL.path)
    }

    func setEnabled(_ enabled: Bool) {
        if enabled {
            enable()
        } else {
            disable()
        }
        refreshStatus()
    }

    func toggle() {
        setEnabled(!isEnabled)
    }

    private func enable() {
        if isRunningAsAppBundle {
            do {
                try SMAppService.mainApp.register()
                try? FileManager.default.removeItem(at: agentPlistURL)
                return
            } catch {
                // Fall back to LaunchAgent plist for ad-hoc signed builds.
            }
        }

        let dir = agentPlistURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let bundlePath = Bundle.main.bundlePath
        let programArgs: [String]
        if bundlePath.hasSuffix(".app") {
            programArgs = ["/usr/bin/open", "-a", bundlePath]
        } else if let execPath = Bundle.main.executablePath {
            programArgs = [execPath]
        } else {
            return
        }

        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": programArgs,
            "RunAtLoad": true,
            "KeepAlive": false
        ]

        if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? data.write(to: agentPlistURL, options: .atomic)
        }
    }

    private func disable() {
        if isRunningAsAppBundle {
            try? SMAppService.mainApp.unregister()
        }
        try? FileManager.default.removeItem(at: agentPlistURL)
    }
}
