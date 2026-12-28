<h1 align="center">Jarvis</h1>

<p align="center">
  <a href="./README.md">English</a> · <a href="./README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="https://github.com/JINGBANZ/jarvis/releases/latest/download/Jarvis.dmg"><img src="https://img.shields.io/badge/Download-macOS-111827?style=for-the-badge&amp;logo=apple&amp;logoColor=white" alt="下载 macOS 版本"></a>
  <a href="https://t.me/+-FDYU99oXTBlZmQx"><img src="https://img.shields.io/badge/Join-Telegram-26A5E4?style=for-the-badge&amp;logo=telegram&amp;logoColor=white" alt="加入 Telegram 社区"></a>
  <br>
  <sub>Apple 芯片和 Intel · macOS 15 或更高版本 · <a href="./SETUP.md#linux">Linux：自行构建</a></sub>
</p>

**你的纯语音 AI 助手，就像托尼·斯塔克的贾维斯。** 说出你的想法，随口问个问题，或是继续眼前的对话。Jarvis 会聆听双方的交流，在有帮助时查看屏幕，通过屏幕浮层轻轻提醒，让你专注于对话本身。目前，它可以陪你梳理行为面试、系统设计和编程问题。无需打字，也没有提示词输入框，自然地说话就好。

## 工作原理

```mermaid
flowchart TD
    A["对话 + 语音请求<br/>麦克风 + 系统音频"] --> B["理解对话内容"]
    B --> C{"Jarvis 能提供帮助吗？"}
    C -->|"暂无有用建议"| D["保持安静"]
    C -->|"上下文已足够"| E["在浮层中<br/>显示简短提示"]
    C -->|"需要视觉上下文"| F["查看屏幕"]
    F --> E
    G["提示快捷键<br/>（可选）"] --> F
```

### 功能

- **自然开口就好：** [纯语音交互](./wiki/architecture.md#1-vision)，无需输入提示词，把注意力留给对话。
- **听懂双方的交流：** 通过麦克风和系统音频，跟上对话的来龙去脉。
- **恰到好处的帮助：** 在需要时给出有用的建议，没有要补充的内容时就安静陪伴。
- **结合屏幕理解问题：** 按需查看屏幕。想马上获得提示？在会话中按 **⌥⌘J** 即可，Linux 上是 **Ctrl+Alt+J**。
- **随手可见的建议：** 在屏幕浮层中查看简短提示，无需离开当前对话。
- **陪你梳理思路：** 从行为面试到系统设计和编程问题，在思考的过程中提供一点指引。

## 安装与运行

### macOS

[下载 Jarvis](https://github.com/JINGBANZ/jarvis/releases/latest/download/Jarvis.dmg)，拖到“应用程序”文件夹后打开。它会请你填写 API 密钥并授予三项权限，之后就在菜单栏里待命。也可以[自行构建](./SETUP.md#build-it-yourself)。

### Linux

目前需要自己构建。需要 [X11 会话](./SETUP.md#check-your-desktop)，不支持 Wayland。已在 Debian 13（Xfce）上测试。

```bash
git clone https://github.com/JINGBANZ/jarvis.git
cd jarvis
cp .env.example .env    # 然后把 OpenAI 密钥写进 .env
./frontend/linux/build.sh --run
```

缺少软件包时，脚本会显示安装命令。第一次构建需要几分钟。完成后，点击托盘里的小机器人，选择 **Start Jarvis**。

你只需要启动应用。服务端由应用自己启动，退出应用时也会一起关闭。[SETUP.md](./SETUP.md)（英文）说明了为什么这样设计、`.env` 每一行的用途，以及遇到问题时怎么办。

## 两个应用，一个服务端

Jarvis 可以在 macOS 和 Linux 上使用。每个系统有自己的应用，两者共用同一套服务端代码。

```mermaid
flowchart TD
    mac["macOS 应用<br/>frontend/macos, Swift"]
    linux["Linux 应用<br/>frontend/linux, Python"]
    windows["Windows 应用<br/>还没有人开始做"]
    server["服务端<br/>server/, Swift"]
    ai["AI 服务<br/>OpenAI、Gemini 等"]
    mac -->|"内置"| server
    linux -->|"由应用启动，本机 HTTP"| server
    windows -.->|"欢迎提交 PR"| server
    server --> ai
```

应用负责录音、截屏和显示提示。服务端负责理解对话、请求 AI，并保存设置和历史会话。

- **Linux 版目前是开发者版本。** 没有安装包，也不会自动更新。共享整个屏幕时，别人能看到提示，请只共享单个窗口。
- **想在 Windows 上用 Jarvis？** 欢迎提交 PR，[贡献指南](./CONTRIBUTING.md#adding-an-app-for-another-system)里写了从哪里开始。
- **以后可能还会调整。** 应用和服务端刚刚拆分。

## 社区

欢迎来 [Telegram 社区](https://t.me/+-FDYU99oXTBlZmQx)打个招呼。分享一个想法，问个问题，或聊聊你平时如何使用 Jarvis。我们很期待听到你的声音。

## 项目链接

[官方网站](https://hijarvis.xyz/) · [安装说明](./SETUP.md) · [Wiki](./wiki/index.md) ·
[贡献指南](./CONTRIBUTING.md) · [安全政策](./SECURITY.md) ·
[许可证](./LICENSE) · [第三方声明](./THIRD_PARTY_NOTICES.md)

## 隐私

- 原始音频和滚动更新的实时转录不会在本地归档。
- Jarvis 会保留有容量限制、仅当前用户可访问的会话记录，包括已定稿的转录、辅导操作、诊断信息、与服务提供商的通信记录，以及它查看过的屏幕截图。
- 所选的远程服务提供商会接收其配置角色所需的音频、文本或屏幕截图。
- 可选的服务提供商会话存储默认关闭。直接发送给 OpenAI 的辅导请求遵循 **Settings → General → Privacy**（Linux 上是 **Settings → Brain**）中的 **Save conversations with AI providers** 设置；服务提供商的其他数据保留政策仍然适用。
- 浮层的屏幕捕获排除机制只能尽力而为，某些录屏或屏幕共享方式仍可能显示浮层。Linux 上没有这种机制，请只共享单个窗口，不要共享整个屏幕。请参阅[屏幕捕获说明](./wiki/overlay-invisibility.md)。

完整的数据外传与保留机制请参阅[隐私与安全](./wiki/sandbox.md)。
