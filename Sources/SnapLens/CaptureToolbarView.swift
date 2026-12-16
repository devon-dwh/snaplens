import AppKit
import SwiftUI

/// Callbacks bridging the floating WeChat-style SwiftUI toolbar to the capture session coordinator.
struct CaptureToolbarCallbacks {
    let onOpenAI: (MultimodalAIPreset?) -> Void
    let onSelectTool: (AnnotationTool) -> Void
    let onUndo: () -> Void
    let onPin: () -> Void
    let onSave: () -> Void
    let onShare: (NSView) -> Void
    let onCancel: () -> Void
    let onConfirmCopy: () -> Void
}

/// WeChat-inspired crisp white floating toolbar with an expandable sub-bar for stroke/color/mosaic/emoji options.
struct CaptureToolbarView: View {
    @ObservedObject var state: CaptureCanvasState
    let isAIPanelOpen: Bool
    let callbacks: CaptureToolbarCallbacks

    @State private var isHoveringAI: Bool = false

    private let wechatGreen = Color(red: 0.027, green: 0.757, blue: 0.376)
    private let cancelRed = Color(red: 0.94, green: 0.32, blue: 0.30)

    private var showsSubBar: Bool {
        state.activeTool != .none
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            mainBar
                .fixedSize()
            if showsSubBar {
                subOptionBar
                    .fixedSize()
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            }
        }
        .animation(.easeOut(duration: 0.14), value: state.activeTool)
        .padding(10)
    }

    // MARK: - Primary Floating Toolbar

    private var mainBar: some View {
        HStack(spacing: 5) {
            // 1. "用 AI 处理" button (matches WeChat's leftmost AI capsule)
            aiActionButton

            toolbarDivider

            // 2. Shape (Rectangle / Ellipse)
            toolIconButton(
                icon: state.lastShapeTool == .ellipse ? "circle" : "square",
                hasChevron: true,
                isActive: state.activeTool == .rectangle || state.activeTool == .ellipse,
                tooltip: "矩形 / 椭圆标注"
            ) {
                callbacks.onSelectTool(state.lastShapeTool)
            }

            // 3. Arrow / Freehand Pen
            toolIconButton(
                icon: state.lastDrawTool == .pen ? "pencil.tip" : "arrow.up.right",
                hasChevron: true,
                isActive: state.activeTool == .arrow || state.activeTool == .pen,
                tooltip: "箭头 / 画笔"
            ) {
                callbacks.onSelectTool(state.lastDrawTool)
            }

            // 4. Emoji Sticker
            toolIconButton(
                icon: "face.smiling",
                hasChevron: false,
                isActive: state.activeTool == .emoji,
                tooltip: "表情贴纸"
            ) {
                callbacks.onSelectTool(.emoji)
            }

            // 5. Text
            toolIconButton(
                icon: "t.square",
                hasChevron: false,
                isActive: state.activeTool == .text,
                tooltip: "文字标注"
            ) {
                callbacks.onSelectTool(.text)
            }

            // 6. Mosaic / Blur
            toolIconButton(
                icon: "checkerboard.rectangle",
                hasChevron: false,
                isActive: state.activeTool == .mosaic,
                tooltip: "马赛克 / 模糊"
            ) {
                callbacks.onSelectTool(.mosaic)
            }

            // 7. Undo
            toolIconButton(
                icon: "arrow.uturn.backward",
                hasChevron: false,
                isActive: false,
                isDisabled: !state.canUndo,
                tooltip: "撤销 (⌘Z)"
            ) {
                callbacks.onUndo()
            }

            toolbarDivider

            // 8. Pin to Screen (钉图)
            toolIconButton(
                icon: "pin",
                hasChevron: false,
                isActive: false,
                tooltip: "钉在屏幕上 (⌘P)"
            ) {
                callbacks.onPin()
            }

            // 9. Save
            toolIconButton(
                icon: "square.and.arrow.down",
                hasChevron: false,
                isActive: false,
                tooltip: "保存图片 (⌘S)"
            ) {
                callbacks.onSave()
            }

            // 10. Native macOS Share
            ShareAnchorButton { anchorView in
                callbacks.onShare(anchorView)
            }
            .frame(width: 36, height: 34)
            .help("分享 / AirDrop")

            // 11. Cancel (Red ×)
            Button(action: callbacks.onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(cancelRed)
                    .frame(width: 36, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ToolbarIconButtonStyle(isActive: false))
            .help("取消截图 (Esc)")

            // 12. Confirm & Copy (WeChat Green ✓)
            Button(action: callbacks.onConfirmCopy) {
                Image(systemName: "checkmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(wechatGreen)
                    .frame(width: 38, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ToolbarIconButtonStyle(isActive: false))
            .help("完成并复制到剪贴板 (Enter)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.97))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.8)
                )
        )
        .shadow(color: .black.opacity(0.22), radius: 14, y: 5)
        .environment(\.colorScheme, .light)
    }

    private var aiActionButton: some View {
        Button {
            callbacks.onOpenAI(nil)
        } label: {
            HStack(spacing: 8) {
                // Minimal dual-dot AI emblem inspired by the WeChat reference
                HStack(spacing: 3) {
                    Circle()
                        .fill(isAIPanelOpen ? wechatGreen : Color(white: 0.22))
                        .frame(width: 5.5, height: 5.5)
                    Circle()
                        .fill(isAIPanelOpen ? wechatGreen.opacity(0.75) : Color(white: 0.22))
                        .frame(width: 5.5, height: 5.5)
                }
                .padding(.leading, 2)

                VStack(alignment: .leading, spacing: 0.5) {
                    Text("用 AI 处理")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(isAIPanelOpen ? wechatGreen : Color(white: 0.12))
                    Text("提取文字、翻译、多模态识图")
                        .font(.system(size: 9.5, weight: .regular))
                        .foregroundStyle(Color(white: 0.48))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        isAIPanelOpen
                            ? wechatGreen.opacity(0.12)
                            : (isHoveringAI ? Color.black.opacity(0.06) : Color.clear)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHoveringAI = hovering
        }
        .help("打开多模态 AI 处理面板（离线 OCR / 图片翻译 / AI 分析）")
    }

    private var toolbarDivider: some View {
        Rectangle()
            .fill(Color.black.opacity(0.10))
            .frame(width: 1, height: 22)
            .padding(.horizontal, 5)
    }

    private func toolIconButton(
        icon: String,
        hasChevron: Bool,
        isActive: Bool,
        isDisabled: Bool = false,
        tooltip: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .regular))
                if hasChevron {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .opacity(0.65)
                }
            }
            .foregroundStyle(
                isDisabled
                    ? Color(white: 0.72)
                    : (isActive ? wechatGreen : Color(white: 0.22))
            )
            .frame(width: hasChevron ? 42 : 36, height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(ToolbarIconButtonStyle(isActive: isActive))
        .disabled(isDisabled)
        .help(tooltip)
    }

    // MARK: - Contextual Sub-Toolbar

    @ViewBuilder
    private var subOptionBar: some View {
        HStack(spacing: 12) {
            // Mode switchers for paired tools
            if state.activeTool == .rectangle || state.activeTool == .ellipse {
                HStack(spacing: 4) {
                    subModeChip(icon: "square", label: "矩形", isSelected: state.activeTool == .rectangle) {
                        state.lastShapeTool = .rectangle
                        state.activeTool = .rectangle
                    }
                    subModeChip(icon: "circle", label: "椭圆", isSelected: state.activeTool == .ellipse) {
                        state.lastShapeTool = .ellipse
                        state.activeTool = .ellipse
                    }
                }
                subDivider
            } else if state.activeTool == .arrow || state.activeTool == .pen {
                HStack(spacing: 4) {
                    subModeChip(icon: "arrow.up.right", label: "箭头", isSelected: state.activeTool == .arrow) {
                        state.lastDrawTool = .arrow
                        state.activeTool = .arrow
                    }
                    subModeChip(icon: "pencil.tip", label: "画笔", isSelected: state.activeTool == .pen) {
                        state.lastDrawTool = .pen
                        state.activeTool = .pen
                    }
                }
                subDivider
            } else if state.activeTool == .mosaic {
                HStack(spacing: 4) {
                    ForEach(MosaicStyle.allCases) { style in
                        subModeChip(
                            icon: style == .pixelate ? "checkerboard.rectangle" : "drop.halffull",
                            label: style.displayName,
                            isSelected: state.mosaicStyle == style
                        ) {
                            state.mosaicStyle = style
                        }
                    }
                }
                subDivider
            }

            // Stroke / Font / Brush size dots
            HStack(spacing: 6) {
                ForEach(StrokeWeight.allCases) { weight in
                    Button {
                        state.strokeWeight = weight
                    } label: {
                        ZStack {
                            Circle()
                                .fill(state.strokeWeight == weight ? wechatGreen.opacity(0.16) : Color.clear)
                                .frame(width: 22, height: 22)
                            Circle()
                                .fill(state.strokeWeight == weight ? wechatGreen : Color(white: 0.45))
                                .frame(width: weight.dotDiameter, height: weight.dotDiameter)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            // Color swatches (for shape/arrow/pen/text) OR Emoji Picker (for emoji tool)
            if state.activeTool == .emoji {
                subDivider
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(EmojiStickerCatalog.items, id: \.self) { emoji in
                            Button {
                                state.selectedEmoji = emoji
                            } label: {
                                Text(emoji)
                                    .font(.system(size: 18))
                                    .frame(width: 26, height: 26)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(state.selectedEmoji == emoji ? wechatGreen.opacity(0.18) : Color.clear)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(width: 300, height: 28)
            } else if state.activeTool != .mosaic {
                subDivider
                HStack(spacing: 6) {
                    ForEach(AnnotationColor.palette) { swatch in
                        Button {
                            state.selectedColor = swatch
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(Color(nsColor: swatch.nsColor))
                                    .frame(width: 16, height: 16)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(Color.black.opacity(0.18), lineWidth: 0.8)
                                    )
                                if state.selectedColor == swatch {
                                    Circle()
                                        .strokeBorder(wechatGreen, lineWidth: 2)
                                        .frame(width: 22, height: 22)
                                }
                            }
                            .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.96))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.8)
                )
        )
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        .environment(\.colorScheme, .light)
    }

    private var subDivider: some View {
        Rectangle()
            .fill(Color.black.opacity(0.10))
            .frame(width: 1, height: 18)
    }

    private func subModeChip(icon: String, label: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .medium))
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(isSelected ? wechatGreen : Color(white: 0.30))
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? wechatGreen.opacity(0.14) : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }
}

private struct ToolbarIconButtonStyle: ButtonStyle {
    let isActive: Bool

    func makeBody(configuration: Configuration) -> some View {
        ToolbarIconButtonBody(configuration: configuration, isActive: isActive)
    }
}

private struct ToolbarIconButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let isActive: Bool
    @State private var isHovered: Bool = false

    var body: some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        configuration.isPressed
                            ? Color.black.opacity(0.11)
                            : (isActive
                                ? Color(red: 0.027, green: 0.757, blue: 0.376).opacity(0.14)
                                : (isHovered ? Color.black.opacity(0.06) : Color.clear))
                    )
            )
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

private final class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// AppKit-backed button so `NSSharingServicePicker` anchors at the exact button bounds.
private struct ShareAnchorButton: NSViewRepresentable {
    let onTap: (NSView) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onTap: onTap)
    }

    func makeNSView(context: Context) -> NSButton {
        let btn = FirstMouseButton()
        btn.isBordered = false
        btn.bezelStyle = .regularSquare
        btn.image = NSImage(systemSymbolName: "arrowshape.turn.up.right", accessibilityDescription: "分享")
        btn.contentTintColor = NSColor(white: 0.22, alpha: 1.0)
        btn.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        btn.target = context.coordinator
        btn.action = #selector(Coordinator.clicked(_:))
        return btn
    }

    func updateNSView(_ nsView: NSButton, context: Context) {
        context.coordinator.onTap = onTap
    }

    @MainActor
    final class Coordinator: NSObject {
        var onTap: (NSView) -> Void
        init(onTap: @escaping (NSView) -> Void) { self.onTap = onTap }

        @objc func clicked(_ sender: NSButton) {
            onTap(sender)
        }
    }
}
