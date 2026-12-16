import AppKit
import SwiftUI

/// Floating Multimodal AI & OCR result drawer anchored neatly beside the screenshot selection.
@MainActor
final class MultimodalAIPanelController {
    private var panel: NSPanel?
    private let aiService = MultimodalAIService()
    private weak var settingsStore: AppSettingsStore?

    private var currentImageProvider: (() -> CGImage?)?
    private var onOpenSettings: (() -> Void)?
    private var onCloseCallback: (() -> Void)?

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    func show(
        near selectionAppKitRect: CGRect,
        on screen: NSScreen,
        settingsStore: AppSettingsStore,
        initialPreset: MultimodalAIPreset?,
        imageProvider: @escaping () -> CGImage?,
        onOpenSettings: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.settingsStore = settingsStore
        self.currentImageProvider = imageProvider
        self.onOpenSettings = onOpenSettings
        self.onCloseCallback = onClose

        let panelSize = CGSize(width: 400, height: 470)
        let origin = computeOrigin(
            near: selectionAppKitRect,
            panelSize: panelSize,
            screenFrame: screen.visibleFrame
        )
        let frame = CGRect(origin: origin, size: panelSize)

        let rootView = MultimodalAIPanelView(
            aiService: aiService,
            settingsStore: settingsStore,
            onRunPreset: { [weak self] preset in
                self?.triggerPreset(preset)
            },
            onSendCustomPrompt: { [weak self] prompt in
                self?.triggerCustomPrompt(prompt)
            },
            onOpenSettings: { [weak self] in
                self?.close()
                self?.onOpenSettings?()
            },
            onClose: { [weak self] in
                self?.close()
            }
        )

        if let existing = panel {
            existing.setFrame(frame, display: true)
            existing.contentView = FirstMouseHostingView(rootView: rootView)
            existing.makeKeyAndOrderFront(nil)
        } else {
            let p = KeyableFloatingPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.level = CaptureWindowLevel.aiPanel
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.isMovableByWindowBackground = true
            p.contentView = FirstMouseHostingView(rootView: rootView)
            p.makeKeyAndOrderFront(nil)
            self.panel = p
        }

        // Default to instant offline OCR if no specific preset was requested (or run requested preset immediately).
        let presetToRun = initialPreset ?? .offlineOCR
        triggerPreset(presetToRun)
    }

    func close() {
        aiService.cancel()
        panel?.orderOut(nil)
        panel = nil
        onCloseCallback?()
    }

    private func triggerPreset(_ preset: MultimodalAIPreset) {
        guard let image = currentImageProvider?(), let settings = settingsStore else { return }
        if preset == .offlineOCR {
            aiService.runOfflineOCR(on: image)
        } else {
            aiService.runMultimodalAI(
                image: image,
                prompt: preset.prompt,
                preset: preset,
                profile: settings.activeAIProfile,
                maxDimension: settings.config.imageUploadMaxDimension
            )
        }
    }

    private func triggerCustomPrompt(_ prompt: String) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let image = currentImageProvider?(), let settings = settingsStore else { return }
        aiService.runMultimodalAI(
            image: image,
            prompt: trimmed,
            preset: nil,
            profile: settings.activeAIProfile,
            maxDimension: settings.config.imageUploadMaxDimension
        )
    }

    private func computeOrigin(near selectionRect: CGRect, panelSize: CGSize, screenFrame: CGRect) -> CGPoint {
        let gap: CGFloat = 14
        // Prefer right side of selection, fallback to left side, fallback to clamped inside screen.
        var x = selectionRect.maxX + gap
        if x + panelSize.width > screenFrame.maxX - 10 {
            let leftCandidate = selectionRect.minX - panelSize.width - gap
            if leftCandidate >= screenFrame.minX + 10 {
                x = leftCandidate
            } else {
                x = screenFrame.maxX - panelSize.width - 16
            }
        }
        var y = selectionRect.maxY - panelSize.height
        y = max(screenFrame.minY + 16, min(screenFrame.maxY - panelSize.height - 16, y))
        return CGPoint(x: x, y: y)
    }
}

/// Borderless NSPanel subclass that allows keyboard input in TextFields inside the AI drawer.
final class KeyableFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct MultimodalAIPanelView: View {
    @ObservedObject var aiService: MultimodalAIService
    @ObservedObject var settingsStore: AppSettingsStore

    let onRunPreset: (MultimodalAIPreset) -> Void
    let onSendCustomPrompt: (String) -> Void
    let onOpenSettings: () -> Void
    let onClose: () -> Void

    @State private var customPrompt: String = ""
    @State private var copiedFeedback: Bool = false

    private let accentGreen = Color(red: 0.027, green: 0.757, blue: 0.376)

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.15)
            presetStrip
            Divider().opacity(0.12)
            resultBody
            Divider().opacity(0.15)
            customPromptBar
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(red: 0.11, green: 0.12, blue: 0.14).opacity(0.96))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Circle().fill(accentGreen).frame(width: 6, height: 6)
                Circle().fill(accentGreen.opacity(0.6)).frame(width: 6, height: 6)
            }
            Text("SnapLens AI")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white)

            Spacer()

            // Model profile switcher
            Menu {
                ForEach(settingsStore.config.aiProfiles) { profile in
                    Button {
                        settingsStore.selectAIProfile(id: profile.id)
                    } label: {
                        HStack {
                            Text(profile.name)
                            if profile.id == settingsStore.activeAIProfile.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                Divider()
                Button("配置多模态 AI 模型...") {
                    onOpenSettings()
                }
            } label: {
                HStack(spacing: 4) {
                    Text(settingsStore.activeAIProfile.name)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(Color.white.opacity(0.82))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.10))
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.65))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help("关闭 AI 面板")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var presetStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(MultimodalAIPreset.allCases) { preset in
                    let selected = aiService.activePreset == preset
                    Button {
                        onRunPreset(preset)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: preset.icon)
                                .font(.system(size: 11, weight: .medium))
                            Text(preset.title)
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(selected ? .white : Color.white.opacity(0.75))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(selected ? accentGreen : Color.white.opacity(0.08))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    private var resultBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if aiService.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                }
                Text(aiService.statusLabel.isEmpty ? "就绪" : aiService.statusLabel)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))

                Spacer()

                if !aiService.responseText.isEmpty {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(aiService.responseText, forType: .string)
                        copiedFeedback = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                            copiedFeedback = false
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: copiedFeedback ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 11))
                            Text(copiedFeedback ? "已复制" : "复制内容")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(copiedFeedback ? accentGreen : Color.white.opacity(0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.white.opacity(0.10))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let error = aiService.errorMessage {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Color.orange)
                                .fixedSize(horizontal: false, vertical: true)

                            if aiService.needsAPIConfiguration {
                                Button {
                                    onOpenSettings()
                                } label: {
                                    Text("打开设置配置 API Key")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .fill(accentGreen)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.orange.opacity(0.12))
                        )
                    } else if aiService.responseText.isEmpty && !aiService.isLoading {
                        Text("点击上方功能按钮，或直接输入问题让多模态 AI 分析当前截图。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.white.opacity(0.45))
                            .padding(.top, 6)
                    } else {
                        Text(aiService.responseText)
                            .font(.system(size: 13))
                            .lineSpacing(4)
                            .foregroundStyle(Color.white.opacity(0.92))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var customPromptBar: some View {
        HStack(spacing: 8) {
            TextField("针对这张截图向 AI 提问...", text: $customPrompt)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                )
                .onSubmit {
                    submitCustomPrompt()
                }

            if aiService.isLoading {
                Button {
                    aiService.cancel()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.red.opacity(0.85)))
                }
                .buttonStyle(.plain)
                .help("停止生成")
            } else {
                Button {
                    submitCustomPrompt()
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(
                            Circle().fill(
                                customPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? Color.white.opacity(0.15)
                                    : accentGreen
                            )
                        )
                }
                .buttonStyle(.plain)
                .disabled(customPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("发送给多模态 AI")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func submitCustomPrompt() {
        let prompt = customPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        onSendCustomPrompt(prompt)
        customPrompt = ""
    }
}
