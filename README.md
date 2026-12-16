# SnapLens

**轻量级 macOS 原生截图、置顶钉图与多模态 AI 视觉分析工具**

*纯原生 Swift 6 + AppKit + SwiftUI + ScreenCaptureKit + Vision · 零第三方依赖*

---

## 安装使用

### 方式一：一行命令自动安装（免 Gatekeeper 弹窗 · 推荐）

打开「终端」粘贴并回车，脚本将自动查询最新 Release、强制校验 **SHA-256 哈希**与 **`codesign` 代码签名**、安装至 `/Applications` 并直接启动：

```bash
curl -fsSL https://raw.githubusercontent.com/16655355004/snaplens/main/install.sh | bash
```

> 安装完成后内置**后台自动检查下载 + 一键重启更新**功能（SHA-256 + Bundle ID + 代码签名/Team ID 全链路校验），新版本静默下载完成后点击菜单栏「重启并更新」即可零打断升级。

### 方式二：手动下载安装包

前往 [GitHub Releases](https://github.com/16655355004/snaplens/releases/latest)（或本仓库 [releases/SnapLens-v0.2.0.dmg](releases/SnapLens-v0.2.0.dmg)）下载 DMG / ZIP 安装包，将 `SnapLens.app` 拖入 `Applications` 即可运行。

- 首次截图时，请按弹窗提示在 **系统设置 → 隐私与安全性 → 录屏与系统录音** 中勾选 **SnapLens**。

---

## 核心特性

- **微信同款流畅截图交互**：全局快捷键（默认 `⌥A`，可在设置中切换）瞬间冻结多显示器 Retina 画面；支持**悬停自动识别窗口边框**、像素级放大镜与取色器（悬停按 `C` 复制 `#HEX`）、`W × H` 尺寸角标、8 锚点拖拽缩放、方向键 1px 微调；自动屏蔽外部划词翻译工具注入的模拟 `⌘C` 干扰。
- **完整矢量标注工具栏**：
  - **矩形 / 椭圆**（按住 `Shift` 绘制正方/正圆）
  - **渐细箭头 / 自由画笔**（按住 `Shift` 吸附 45°）
  - **表情贴纸**（24 枚高频 Emoji 一键盖章）
  - **行内文字标注**（所见即所得输入）
  - **马赛克 / 高斯模糊**（CoreImage 硬件加速隐私涂抹）
  - **二次拖动编辑 & 撤销/重做**（`⌘Z` / `⇧⌘Z` / `Delete` 删除选中标注）
  - **置顶钉图 (`⌘P`) / 保存 PNG (`⌘S`) / 原生系统分享 (AirDrop 等) / 一键复制 (`Enter` / 双击)**
- **置顶钉图（Pin to Screen）**：
  - 点击工具栏图钉按钮或按 `⌘P`，可将当前截图（含标注）直接无缝钉在屏幕最顶层，跨桌面空间常驻显示。
  - 支持**拖动位置**、**滚轮 / 触控板双指捏合自由缩放**（25%–400%，双击或 `⌘0` 还原 100%）、**悬停快捷栏切换透明度 / 复制 / 保存 / 关闭**、**右键菜单**及菜单栏一键关闭全部钉图。
- **「用 AI 处理」多模态视觉能力**：
  - **离线提取文字（Vision OCR）**：零网络、零 API Key，中英日混排高精度识字。
  - **图片翻译 / 解读内容 / 提取代码与表格 / 报错排查 / 自定义提问**：直接将裁剪后的截图发送给多模态视觉大模型流式输出。
  - **双协议支持**：兼容 **Google Gemini 原生 API**（默认预置 `gemini-2.5-flash`）及所有 **OpenAI 兼容接口**（GPT-4o、通义千问 Qwen-VL、OpenRouter、本地 Ollama `llama3.2-vision` 等）。
  - **钥匙串安全存储**：API Key 仅加密保存在本机 macOS Keychain。

- **应用内自动更新**：
  - 基于 GitHub Releases API，自动在后台静默检查并下载新版 ZIP 更新包，严格校验 **64 位 SHA-256**、**Bundle ID**、**`codesign --verify --deep --strict`** 与证书 **Team ID**。
  - 永不打断当前截图或钉图，就绪后通过菜单栏或「偏好设置 → 软件更新」一键原子替换并重启生效（失败自动回滚）。

## 本地编译与打包

需要 **macOS 14.0+** 与 **Swift 6.0+**：

```bash
chmod +x build_app.sh build_dmg.sh install.sh
./build_app.sh    # 仅编译打包 SnapLens.app
./build_dmg.sh    # 编译并生成 releases/SnapLens-v0.2.0.{dmg,zip,zip.sha256}
open SnapLens.app
```
