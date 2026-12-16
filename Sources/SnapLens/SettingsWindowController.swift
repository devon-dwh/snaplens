import AppKit
import SwiftUI

/// Native macOS Settings window for shortcuts, capture options, and Multimodal Vision AI models.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let settingsStore: AppSettingsStore
    private let launchAtLogin: LaunchAtLoginManager
    private let hotKeyManager: HotKeyManager
    private let updater: AppUpdaterService
    private var window: NSWindow?

    init(
        settingsStore: AppSettingsStore,
        launchAtLogin: LaunchAtLoginManager,
        hotKeyManager: HotKeyManager,
        updater: AppUpdaterService
    ) {
        self.settingsStore = settingsStore
        self.launchAtLogin = launchAtLogin
        self.hotKeyManager = hotKeyManager
        self.updater = updater
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let view = SettingsRootView(
            settingsStore: settingsStore,
            launchAtLogin: launchAtLogin,
            hotKeyManager: hotKeyManager,
            updater: updater
        )
        let hosting = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: hosting)
        win.title = "SnapLens 偏好设置"
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.setContentSize(NSSize(width: 600, height: 540))
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.makeKeyAndOrderFront(nil)
        self.window = win
    }
}

private enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "通用与截图"
    case multimodalAI = "多模态 AI"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .multimodalAI: return "sparkles"
        }
    }
}

private struct SettingsRootView: View {
    @ObservedObject var settingsStore: AppSettingsStore
    @ObservedObject var launchAtLogin: LaunchAtLoginManager
    @ObservedObject var hotKeyManager: HotKeyManager
    @ObservedObject var updater: AppUpdaterService

    @State private var selectedTab: SettingsTab = .general

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $selectedTab) {
                ForEach(SettingsTab.allCases) { tab in
                    Label(tab.rawValue, systemImage: tab.icon).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 24)
            .padding(.vertical, 14)

            Divider()

            Group {
                switch selectedTab {
                case .general:
                    GeneralSettingsPane(
                        settingsStore: settingsStore,
                        launchAtLogin: launchAtLogin,
                        hotKeyManager: hotKeyManager,
                        updater: updater
                    )
                case .multimodalAI:
                    MultimodalAISettingsPane(settingsStore: settingsStore)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 600, height: 540)
    }
}

// MARK: - General & Capture Tab

private struct GeneralSettingsPane: View {
    @ObservedObject var settingsStore: AppSettingsStore
    @ObservedObject var launchAtLogin: LaunchAtLoginManager
    @ObservedObject var hotKeyManager: HotKeyManager
    @ObservedObject var updater: AppUpdaterService

    @State private var hasPermission: Bool = ScreenCaptureEngine.hasScreenRecordingPermission

    var body: some View {
        Form {
            Section("截图快捷键与启动") {
                Picker("全局截图快捷键", selection: Binding(
                    get: { settingsStore.config.hotKeyPreset },
                    set: { settingsStore.setHotKeyPreset($0) }
                )) {
                    ForEach(CaptureHotKeyPreset.allCases) { preset in
                        Text(preset.displayLabel).tag(preset)
                    }
                }
                if !hotKeyManager.registrationSucceeded {
                    Text("当前快捷键可能已被其他应用占用，请切换其他组合键。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Toggle("开机自动启动", isOn: Binding(
                    get: { launchAtLogin.isEnabled },
                    set: { launchAtLogin.setEnabled($0) }
                ))
            }

            Section("截图体验") {
                Toggle("悬停自动识别窗口边框", isOn: Binding(
                    get: { settingsStore.config.smartWindowDetection },
                    set: {
                        settingsStore.config.smartWindowDetection = $0
                        settingsStore.saveToDisk()
                    }
                ))

                Toggle("显示像素放大镜与取色器（按 C 复制 HEX）", isOn: Binding(
                    get: { settingsStore.config.showMagnifier },
                    set: {
                        settingsStore.config.showMagnifier = $0
                        settingsStore.saveToDisk()
                    }
                ))

                Toggle("复制 / 保存时播放轻提示音", isOn: Binding(
                    get: { settingsStore.config.playCaptureSound },
                    set: {
                        settingsStore.config.playCaptureSound = $0
                        settingsStore.saveToDisk()
                    }
                ))

                HStack {
                    Text("默认保存目录")
                    Spacer()
                    Text(settingsStore.defaultSaveURL.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 230, alignment: .trailing)
                    Button("选择...") {
                        pickSaveDirectory()
                    }
                }
            }

            Section("系统权限") {
                HStack {
                    Image(systemName: hasPermission ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(hasPermission ? Color.green : Color.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("屏幕录制权限")
                            .font(.body)
                        Text(hasPermission ? "已授权，可正常进行多屏 Retina 截图。" : "需授权后方可截取屏幕内容。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("刷新状态") {
                        hasPermission = ScreenCaptureEngine.hasScreenRecordingPermission
                    }
                    if !hasPermission {
                        Button("前往授权") {
                            _ = ScreenCaptureEngine.requestScreenRecordingPermission()
                            ScreenCaptureEngine.openScreenRecordingSettings()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }

            Section("软件更新") {
                Toggle("自动检查并在后台静默下载更新", isOn: $updater.autoCheckEnabled)

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("当前版本：v\(updater.currentVersion)")
                            .font(.body)
                        updateStatusCaption
                    }
                    Spacer()
                    Button("发布页") {
                        updater.openReleasesPage()
                    }
                    updateActionButton
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            hasPermission = ScreenCaptureEngine.hasScreenRecordingPermission
            launchAtLogin.refreshStatus()
        }
    }

    @ViewBuilder
    private var updateStatusCaption: some View {
        switch updater.status {
        case .idle:
            Text("自动校验 SHA-256 与代码签名，下载就绪后手动点击重启更新。")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small).scaleEffect(0.75)
                Text("正在查询 GitHub Releases 最新版本...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .upToDate:
            Text("当前已是最新版本。")
                .font(.caption)
                .foregroundStyle(.green)
        case .available(let release):
            Text("发现新版本 v\(release.version)，点击右侧按钮开始下载。")
                .font(.caption)
                .foregroundStyle(.blue)
        case .downloading(let version, let progress):
            VStack(alignment: .leading, spacing: 4) {
                Text("正在下载 v\(version) (\(Int(round(progress * 100)))%)...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ProgressView(value: progress)
                    .frame(width: 220)
            }
        case .verifying(let version):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small).scaleEffect(0.75)
                Text("正在校验 v\(version) 的 SHA-256 与签名...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .readyToRestart(let release):
            Text("新版本 v\(release.version) 已校验完成，点击重启即可生效。")
                .font(.caption)
                .foregroundStyle(.green)
        case .installing(let version):
            Text("正在替换应用并重启至 v\(version)...")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .failed(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private var updateActionButton: some View {
        switch updater.status {
        case .readyToRestart(let release):
            Button("重启更新 v\(release.version)") {
                updater.applyStagedUpdateAndRestart()
            }
            .buttonStyle(.borderedProminent)
        case .available(let release):
            Button("下载 v\(release.version)") {
                updater.downloadAndStage(release, silent: false)
            }
            .buttonStyle(.borderedProminent)
        case .checking, .downloading, .verifying, .installing:
            Button("处理中...") {}
                .disabled(true)
        default:
            Button("检查更新") {
                updater.checkForUpdates(userInitiated: true)
            }
        }
    }

    private func pickSaveDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = settingsStore.defaultSaveURL
        if panel.runModal() == .OK, let url = panel.url {
            settingsStore.config.defaultSaveDirectoryPath = url.path
            settingsStore.saveToDisk()
        }
    }
}

// MARK: - Multimodal AI Tab

private struct MultimodalAISettingsPane: View {
    @ObservedObject var settingsStore: AppSettingsStore

    @State private var selectedProfileID: String = ""
    @State private var draftName: String = ""
    @State private var draftProtocol: AIProviderProtocol = .openAICompatible
    @State private var draftBaseURL: String = ""
    @State private var draftModel: String = ""
    @State private var draftAPIKey: String = ""
    @State private var savedBanner: Bool = false

    var body: some View {
        HSplitView {
            // Left: Profile List
            VStack(spacing: 0) {
                List(selection: $selectedProfileID) {
                    ForEach(settingsStore.config.aiProfiles) { profile in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(profile.name)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .lineLimit(1)
                                    if profile.id == settingsStore.activeAIProfile.id {
                                        Text("当前")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(Color.green))
                                    }
                                }
                                Text(profile.model)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Circle()
                                .fill(profile.isReadyToCall ? Color.green : Color.gray.opacity(0.4))
                                .frame(width: 7, height: 7)
                        }
                        .padding(.vertical, 2)
                        .tag(profile.id)
                    }
                }
                .listStyle(.sidebar)

                Divider()
                HStack(spacing: 8) {
                    Button {
                        addCustomProfile()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("新增自定义视觉模型")

                    Button {
                        deleteSelectedProfile()
                    } label: {
                        Image(systemName: "minus")
                    }
                    .buttonStyle(.borderless)
                    .disabled(settingsStore.config.aiProfiles.count <= 1)
                    .help("删除选中模型")

                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .frame(minWidth: 185, idealWidth: 200, maxWidth: 220)

            // Right: Profile Editor
            VStack(alignment: .leading, spacing: 12) {
                Form {
                    TextField("名称", text: $draftName)
                    Picker("协议类型", selection: $draftProtocol) {
                        ForEach(AIProviderProtocol.allCases) { proto in
                            Text(proto.displayName).tag(proto)
                        }
                    }
                    TextField("Base URL", text: $draftBaseURL)
                    TextField("模型名称（需支持图像输入）", text: $draftModel)
                    SecureField("API Key（本地 Ollama 可留空）", text: $draftAPIKey)

                    Picker("上传图片最大边长", selection: Binding(
                        get: { settingsStore.config.imageUploadMaxDimension },
                        set: {
                            settingsStore.config.imageUploadMaxDimension = $0
                            settingsStore.saveToDisk()
                        }
                    )) {
                        Text("1024 px（最快省流量）").tag(1024)
                        Text("1600 px（推荐均衡）").tag(1600)
                        Text("2400 px（超清细节）").tag(2400)
                    }
                }
                .formStyle(.grouped)

                HStack {
                    Text("API Key 仅加密保存在本机 macOS 钥匙串（Keychain）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if savedBanner {
                        Text("已保存")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                    Button("保存并设为当前") {
                        saveDraft(makeActive: true)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            selectedProfileID = settingsStore.activeAIProfile.id
            loadDraft(for: selectedProfileID)
        }
        .onChange(of: selectedProfileID) { _, newID in
            loadDraft(for: newID)
        }
    }

    private func loadDraft(for id: String) {
        guard let profile = settingsStore.config.aiProfiles.first(where: { $0.id == id }) else { return }
        draftName = profile.name
        draftProtocol = profile.apiProtocol
        draftBaseURL = profile.baseURL
        draftModel = profile.model
        draftAPIKey = profile.apiKey
    }

    private func saveDraft(makeActive: Bool) {
        guard !selectedProfileID.isEmpty else { return }
        let updated = VisionAIProfile(
            id: selectedProfileID,
            name: draftName,
            apiProtocol: draftProtocol,
            baseURL: draftBaseURL,
            apiKey: draftAPIKey,
            model: draftModel
        )
        settingsStore.upsertAIProfile(updated, makeActive: makeActive)
        savedBanner = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            savedBanner = false
        }
    }

    private func addCustomProfile() {
        let newProfile = VisionAIProfile(
            id: "custom-\(UUID().uuidString.prefix(8))",
            name: "自定义多模态模型",
            apiProtocol: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            apiKey: "",
            model: "gpt-4o-mini"
        )
        settingsStore.upsertAIProfile(newProfile, makeActive: false)
        selectedProfileID = newProfile.id
        loadDraft(for: newProfile.id)
    }

    private func deleteSelectedProfile() {
        guard settingsStore.config.aiProfiles.count > 1 else { return }
        settingsStore.deleteAIProfile(id: selectedProfileID)
        selectedProfileID = settingsStore.activeAIProfile.id
        loadDraft(for: selectedProfileID)
    }
}
