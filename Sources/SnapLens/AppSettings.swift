import AppKit
import Combine
import Foundation

/// API wire format for Multimodal Vision AI providers.
enum AIProviderProtocol: String, Codable, CaseIterable, Identifiable, Sendable {
    case openAICompatible = "openai"
    case geminiNative = "gemini"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openAICompatible: return "OpenAI 兼容接口"
        case .geminiNative: return "Google Gemini 原生"
        }
    }
}

struct VisionAIProfile: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var apiProtocol: AIProviderProtocol
    var baseURL: String
    var apiKey: String
    var model: String

    var hasAPIKey: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Returns true if this profile targets a local endpoint (Ollama / LM Studio / vLLM) where API key may be optional.
    var isLocalEndpoint: Bool {
        guard let url = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    var isReadyToCall: Bool {
        hasAPIKey || isLocalEndpoint
    }

    var normalizedOpenAICompletionsURL: URL? {
        var raw = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while raw.hasSuffix("/") { raw.removeLast() }
        guard !raw.isEmpty else { return nil }
        let full = raw.hasSuffix("/chat/completions") ? raw : "\(raw)/chat/completions"
        guard let url = URL(string: full), EndpointSecurity.isAllowedAIEndpointURL(url) else { return nil }
        return url
    }

    var normalizedGeminiStreamURL: URL? {
        var raw = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while raw.hasSuffix("/") { raw.removeLast() }
        guard !raw.isEmpty else { return nil }
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanModel.isEmpty else { return nil }
        let encodedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let full = "\(raw)/models/\(cleanModel):streamGenerateContent?alt=sse&key=\(encodedKey)"
        guard let url = URL(string: full), EndpointSecurity.isAllowedAIEndpointURL(url) else { return nil }
        return url
    }
}

struct SnapLensConfig: Codable, Equatable, Sendable {
    var hotKeyPreset: CaptureHotKeyPreset
    var defaultSaveDirectoryPath: String
    var playCaptureSound: Bool
    var showMagnifier: Bool
    var smartWindowDetection: Bool
    var imageUploadMaxDimension: Int
    var activeAIProfileID: String
    var aiProfiles: [VisionAIProfile]

    static func defaultSaveDirectory() -> String {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        return desktop?.path ?? NSHomeDirectory()
    }

    static func defaultConfig() -> SnapLensConfig {
        let openai = VisionAIProfile(
            id: "preset-openai",
            name: "OpenAI GPT-4o",
            apiProtocol: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            apiKey: "",
            model: "gpt-4o"
        )
        let gemini = VisionAIProfile(
            id: "preset-gemini",
            name: "Gemini 2.5 Flash",
            apiProtocol: .geminiNative,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            apiKey: "",
            model: "gemini-2.5-flash"
        )
        let qwenVL = VisionAIProfile(
            id: "preset-qwen-vl",
            name: "通义千问 Qwen-VL",
            apiProtocol: .openAICompatible,
            baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
            apiKey: "",
            model: "qwen-vl-max"
        )
        let ollama = VisionAIProfile(
            id: "preset-ollama",
            name: "本地 Ollama (无需 Key)",
            apiProtocol: .openAICompatible,
            baseURL: "http://127.0.0.1:11434/v1",
            apiKey: "",
            model: "llama3.2-vision"
        )
        return SnapLensConfig(
            hotKeyPreset: .optionA,
            defaultSaveDirectoryPath: defaultSaveDirectory(),
            playCaptureSound: true,
            showMagnifier: true,
            smartWindowDetection: true,
            imageUploadMaxDimension: 1600,
            activeAIProfileID: gemini.id,
            aiProfiles: [gemini, openai, qwenVL, ollama]
        )
    }
}

/// Persistent app configuration backed by 0600 JSON + macOS Keychain for API keys.
@MainActor
final class AppSettingsStore: ObservableObject {
    @Published var config: SnapLensConfig

    var onHotKeyChanged: ((CaptureHotKeyPreset) -> Void)?

    private static var configFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("SnapLens", isDirectory: true)
            .appendingPathComponent("settings.json", isDirectory: false)
    }

    init() {
        self.config = Self.loadFromDisk()
    }

    var activeAIProfile: VisionAIProfile {
        config.aiProfiles.first(where: { $0.id == config.activeAIProfileID })
            ?? config.aiProfiles.first
            ?? SnapLensConfig.defaultConfig().aiProfiles[0]
    }

    var defaultSaveURL: URL {
        let path = config.defaultSaveDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !path.isEmpty, FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return URL(fileURLWithPath: SnapLensConfig.defaultSaveDirectory(), isDirectory: true)
    }

    func setHotKeyPreset(_ preset: CaptureHotKeyPreset) {
        config.hotKeyPreset = preset
        saveToDisk()
        onHotKeyChanged?(preset)
    }

    func selectAIProfile(id: String) {
        guard config.aiProfiles.contains(where: { $0.id == id }) else { return }
        config.activeAIProfileID = id
        saveToDisk()
    }

    func upsertAIProfile(_ profile: VisionAIProfile, makeActive: Bool = false) {
        var cleaned = profile
        cleaned.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.baseURL = profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.apiKey = profile.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.model = profile.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.name.isEmpty {
            cleaned.name = cleaned.model.isEmpty ? "自定义视觉模型" : cleaned.model
        }

        if let idx = config.aiProfiles.firstIndex(where: { $0.id == cleaned.id }) {
            config.aiProfiles[idx] = cleaned
        } else {
            config.aiProfiles.append(cleaned)
        }
        if makeActive {
            config.activeAIProfileID = cleaned.id
        }
        saveToDisk()
    }

    func deleteAIProfile(id: String) {
        guard config.aiProfiles.count > 1 else { return }
        config.aiProfiles.removeAll { $0.id == id }
        KeychainSecretStore.delete(account: Self.keychainAccount(for: id))
        if config.activeAIProfileID == id, let first = config.aiProfiles.first {
            config.activeAIProfileID = first.id
        }
        saveToDisk()
    }

    func saveToDisk() {
        var persisted = config
        for i in persisted.aiProfiles.indices {
            let profileID = persisted.aiProfiles[i].id
            let secret = persisted.aiProfiles[i].apiKey
            _ = KeychainSecretStore.save(secret, account: Self.keychainAccount(for: profileID))
            persisted.aiProfiles[i].apiKey = ""
        }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(persisted)
            try SecureFileWriter.writeAtomically(data, to: Self.configFileURL, permissions: 0o600)
        } catch {
            NSLog("SnapLens failed to save settings: %@", error.localizedDescription)
        }
    }

    private static func keychainAccount(for profileID: String) -> String {
        "vision_ai_key.\(profileID)"
    }

    private static func loadFromDisk() -> SnapLensConfig {
        guard let data = try? Data(contentsOf: configFileURL),
              var decoded = try? JSONDecoder().decode(SnapLensConfig.self, from: data),
              !decoded.aiProfiles.isEmpty else {
            return SnapLensConfig.defaultConfig()
        }
        for i in decoded.aiProfiles.indices {
            let pid = decoded.aiProfiles[i].id
            if let key = KeychainSecretStore.read(account: keychainAccount(for: pid)) {
                decoded.aiProfiles[i].apiKey = key
            }
        }
        if !decoded.aiProfiles.contains(where: { $0.id == decoded.activeAIProfileID }),
           let first = decoded.aiProfiles.first {
            decoded.activeAIProfileID = first.id
        }
        return decoded
    }
}
