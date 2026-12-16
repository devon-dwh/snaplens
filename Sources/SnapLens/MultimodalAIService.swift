import CoreGraphics
import Foundation

/// Quick presets for Multimodal AI screenshot analysis.
enum MultimodalAIPreset: String, CaseIterable, Identifiable, Sendable {
    case offlineOCR = "ocr"
    case translate = "translate"
    case explain = "explain"
    case extractCodeOrTable = "code"
    case debugError = "debug"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .offlineOCR: return "提取文字"
        case .translate: return "图片翻译"
        case .explain: return "解读内容"
        case .extractCodeOrTable: return "提取代码/表格"
        case .debugError: return "报错排查"
        }
    }

    var icon: String {
        switch self {
        case .offlineOCR: return "text.viewfinder"
        case .translate: return "character.book.closed"
        case .explain: return "sparkles"
        case .extractCodeOrTable: return "chevron.left.forwardslash.chevron.right"
        case .debugError: return "ladybug"
        }
    }

    var prompt: String {
        switch self {
        case .offlineOCR:
            return "请准确提取图片中的所有文字，保持原有排版和换行，不要添加额外解释。"
        case .translate:
            return "请识别这张截图中的文字并将其自然流畅地翻译为简体中文（如果截图主要是中文，则翻译为地道的英文）。保持原有结构和段落清晰，直接输出译文。"
        case .explain:
            return "请用简洁清晰的中文解读这张截图的核心内容、重点信息或界面含义。"
        case .extractCodeOrTable:
            return "请提取这张截图中的代码、公式或表格内容，以标准 Markdown 格式（代码块或 Markdown 表格）精准输出，方便直接复制使用。"
        case .debugError:
            return "这是一张报错/日志/代码截图。请指出核心错误原因，并给出最直接可行的排查步骤和修复方案。"
        }
    }
}

/// Streaming Multimodal Vision AI service supporting both OpenAI-compatible Vision APIs and native Google Gemini API.
@MainActor
final class MultimodalAIService: ObservableObject {
    @Published private(set) var activePreset: MultimodalAIPreset = .offlineOCR
    @Published private(set) var responseText: String = ""
    @Published private(set) var statusLabel: String = ""
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var errorMessage: String? = nil
    @Published private(set) var needsAPIConfiguration: Bool = false

    private var activeTask: Task<Void, Never>?
    private var currentRequestID: UUID?

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        currentRequestID = nil
        isLoading = false
    }

    func reset() {
        cancel()
        responseText = ""
        statusLabel = ""
        errorMessage = nil
        needsAPIConfiguration = false
    }

    /// Runs offline Apple Vision OCR (zero network, zero API key).
    func runOfflineOCR(on image: CGImage) {
        cancel()
        activePreset = .offlineOCR
        responseText = ""
        errorMessage = nil
        needsAPIConfiguration = false
        statusLabel = "正在本地离线识别文字..."
        isLoading = true

        let reqID = UUID()
        currentRequestID = reqID

        activeTask = Task { [weak self] in
            let result = await VisionOCRService.recognizeText(from: image)
            guard let self, self.currentRequestID == reqID, !Task.isCancelled else { return }
            self.isLoading = false
            switch result {
            case .success(let text):
                self.statusLabel = "本地 Vision OCR 完成"
                self.responseText = text
            case .failure(let err):
                self.statusLabel = ""
                self.errorMessage = err.localizedDescription
            }
        }
    }

    /// Sends the actual cropped screenshot as base64 JPEG to the configured Multimodal Vision model with streaming output.
    func runMultimodalAI(
        image: CGImage,
        prompt: String,
        preset: MultimodalAIPreset?,
        profile: VisionAIProfile,
        maxDimension: Int
    ) {
        cancel()
        if let preset {
            activePreset = preset
        }
        responseText = ""
        errorMessage = nil
        needsAPIConfiguration = false

        guard profile.isReadyToCall else {
            needsAPIConfiguration = true
            errorMessage = "当前模型「\(profile.name)」尚未配置 API Key，请先在设置中填写后使用多模态 AI。"
            statusLabel = ""
            return
        }

        guard let jpegData = ImageCompositor.jpegDataForAI(from: image, maxDimension: maxDimension) else {
            errorMessage = "无法编码截图数据，请重试。"
            return
        }

        let base64 = jpegData.base64EncodedString()
        isLoading = true
        statusLabel = "正在调用 \(profile.name) 分析截图..."

        let reqID = UUID()
        currentRequestID = reqID

        activeTask = Task { [weak self] in
            do {
                switch profile.apiProtocol {
                case .openAICompatible:
                    try await self?.streamOpenAIVision(
                        profile: profile,
                        prompt: prompt,
                        base64JPEG: base64,
                        requestID: reqID
                    )
                case .geminiNative:
                    try await self?.streamGeminiVision(
                        profile: profile,
                        prompt: prompt,
                        base64JPEG: base64,
                        requestID: reqID
                    )
                }
                guard let self, self.currentRequestID == reqID, !Task.isCancelled else { return }
                self.isLoading = false
                if self.responseText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && self.errorMessage == nil {
                    self.errorMessage = "模型未返回有效文本内容，请确认当前模型支持图像多模态输入。"
                } else {
                    self.statusLabel = "\(profile.name) · 完成"
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.currentRequestID == reqID else { return }
                self.isLoading = false
                self.statusLabel = ""
                self.errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - OpenAI-Compatible Multimodal Streaming

    private func streamOpenAIVision(
        profile: VisionAIProfile,
        prompt: String,
        base64JPEG: String,
        requestID: UUID
    ) async throws {
        guard let url = profile.normalizedOpenAICompletionsURL else {
            throw NSError(
                domain: "MultimodalAIService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "接口地址无效（仅支持 HTTPS 或本机 localhost）。"]
            )
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if profile.hasAPIKey {
            request.setValue("Bearer \(profile.apiKey)", forHTTPHeaderField: "Authorization")
        }

        let payload: [String: Any] = [
            "model": profile.model,
            "stream": true,
            "messages": [
                [
                    "role": "user",
                    "content": [
                        [
                            "type": "text",
                            "text": prompt
                        ],
                        [
                            "type": "image_url",
                            "image_url": [
                                "url": "data:image/jpeg;base64,\(base64JPEG)"
                            ]
                        ]
                    ]
                ]
            ]
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "MultimodalAIService", code: -2, userInfo: [NSLocalizedDescriptionKey: "无有效网络响应"])
        }

        if !(200...299).contains(http.statusCode) {
            var body = ""
            for try await line in bytes.lines {
                body += line
                if body.count > 600 { break }
            }
            throw NSError(
                domain: "MultimodalAIService",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "API 请求失败 (HTTP \(http.statusCode))：\(Self.extractFriendlyError(body))"]
            )
        }

        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard currentRequestID == requestID else { return }

            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("data:") else { continue }
            let jsonPart = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if jsonPart == "[DONE]" { break }
            guard let data = jsonPart.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = obj["choices"] as? [[String: Any]],
                  let first = choices.first,
                  let delta = first["delta"] as? [String: Any] else {
                continue
            }
            if let chunk = delta["content"] as? String, !chunk.isEmpty {
                responseText += chunk
            }
        }
    }

    // MARK: - Google Gemini Native Multimodal Streaming

    private func streamGeminiVision(
        profile: VisionAIProfile,
        prompt: String,
        base64JPEG: String,
        requestID: UUID
    ) async throws {
        guard let url = profile.normalizedGeminiStreamURL else {
            throw NSError(
                domain: "MultimodalAIService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Gemini 接口地址或模型名称无效。"]
            )
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload: [String: Any] = [
            "contents": [
                [
                    "role": "user",
                    "parts": [
                        ["text": prompt],
                        [
                            "inline_data": [
                                "mime_type": "image/jpeg",
                                "data": base64JPEG
                            ]
                        ]
                    ]
                ]
            ]
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "MultimodalAIService", code: -2, userInfo: [NSLocalizedDescriptionKey: "无有效网络响应"])
        }

        if !(200...299).contains(http.statusCode) {
            var body = ""
            for try await line in bytes.lines {
                body += line
                if body.count > 600 { break }
            }
            throw NSError(
                domain: "MultimodalAIService",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Gemini 请求失败 (HTTP \(http.statusCode))：\(Self.extractFriendlyError(body))"]
            )
        }

        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard currentRequestID == requestID else { return }

            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("data:") else { continue }
            let jsonPart = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            guard let data = jsonPart.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = obj["candidates"] as? [[String: Any]],
                  let first = candidates.first,
                  let content = first["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]] else {
                continue
            }
            for part in parts {
                if let text = part["text"] as? String, !text.isEmpty {
                    responseText += text
                }
            }
        }
    }

    private static func extractFriendlyError(_ rawBody: String) -> String {
        if let data = rawBody.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
                return msg
            }
            if let msg = obj["message"] as? String {
                return msg
            }
        }
        let cleaned = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "请检查模型名称与 API Key 是否正确" : String(cleaned.prefix(180))
    }
}
