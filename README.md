<h1 align="center">Jarvis</h1>

<p align="center">
  <a href="./README.md">English</a> · <a href="./README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="https://github.com/JINGBANZ/jarvis/releases/latest/download/Jarvis.dmg"><img src="https://img.shields.io/badge/Download-macOS-111827?style=for-the-badge&amp;logo=apple&amp;logoColor=white" alt="Download the macOS version"></a>
  <a href="https://t.me/+-FDYU99oXTBlZmQx"><img src="https://img.shields.io/badge/Join-Telegram-26A5E4?style=for-the-badge&amp;logo=telegram&amp;logoColor=white" alt="Join us on Telegram"></a>
  <br>
  <sub>Apple silicon and Intel · macOS 15 or later · <a href="./SETUP.md#linux">Linux: build it yourself</a></sub>
</p>

**Your voice-only AI agent. Like Jarvis for Tony Stark.** Think out loud, ask a question, or just
keep the conversation going. Jarvis listens to both sides, checks your screen when helpful, and
offers a quiet nudge in an on-screen overlay so you can stay focused on the conversation.
Today, it helps you work through behavioral interviews, system-design discussions, and coding
questions. No typing, no prompt box—just talk naturally.

## How it works

```mermaid
flowchart TD
    A["Conversation + spoken requests<br/>Microphone + system audio"] --> B["Follow the discussion"]
    B --> C{"Can Jarvis help?"}
    C -->|"Nothing useful"| D["Stay quiet"]
    C -->|"Enough context"| E["Show a short tip<br/>in the overlay"]
    C -->|"Needs visual context"| F["Check the screen"]
    F --> E
    G["Hint shortcut<br/>(optional)"] --> F
```

### Features

- **Just talk:** [voice-only interaction](./wiki/architecture.md#1-vision) keeps your attention on
  the conversation, with no prompts to type.
- **Both sides of the story:** Jarvis listens through your microphone and system audio to follow
  the discussion.
- **Help at the right moment:** get a useful suggestion when you need it. When there is nothing
  to add, Jarvis stays quiet.
- **Context from your screen:** Jarvis checks the screen when needed. Want a hint right away?
  Press **⌥⌘J** during a session, or **Ctrl+Alt+J** on Linux.
- **Tips close at hand:** read short suggestions in an on-screen overlay without leaving the
  conversation.
- **Support as you think:** work through behavioral, system-design, and coding questions with
  a little guidance along the way.

## Setup

### macOS

[Download Jarvis](https://github.com/JINGBANZ/jarvis/releases/latest/download/Jarvis.dmg), drag it to
Applications and open it. It asks for an API key and three permissions, then waits in the menu bar.
You can also [build it yourself](./SETUP.md#build-it-yourself).

### Linux

You build it yourself for now. You need an [X11 session](./SETUP.md#check-your-desktop), not Wayland.
It's tested on Debian 13 with Xfce.

```bash
git clone https://github.com/JINGBANZ/jarvis.git
cd jarvis
cp .env.example .env    # then put your OpenAI key in .env
./frontend/linux/build.sh --run
```

If a package is missing, the script prints the command that installs it. The first build takes a few
minutes. When it's done, click the small robot in your tray and choose **Start Jarvis**.

You only start the app. It starts the server itself and stops it when you quit. [SETUP.md](./SETUP.md)
says why, explains every line of `.env`, and helps when something doesn't work.

## Two apps, one server

Jarvis works on macOS and Linux. Each system has its own app, and both run on the same server code.

```mermaid
flowchart TD
    mac["macOS app<br/>frontend/macos, Swift"]
    linux["Linux app<br/>frontend/linux, Python"]
    windows["Windows app<br/>nobody has started it yet"]
    server["Server<br/>server/, Swift"]
    ai["AI services<br/>OpenAI, Gemini and others"]
    mac -->|"built in"| server
    linux -->|"starts it, then HTTP on your computer"| server
    windows -.->|"open for a PR"| server
    server --> ai
```

The app records the sound, takes screenshots and shows the hints. The server follows the
conversation, asks the AI, and keeps your settings and past sessions.

- **The Linux app is a developer build for now.** It has no package and doesn't update itself. If you
  share your whole screen, other people can see the hints, so share one window.
- **Do you want Jarvis on Windows?** Send a pull request.
  [Adding an app for another system](./CONTRIBUTING.md#adding-an-app-for-another-system) says where
  to start.
- **This can still change.** The split into apps and a server is new.

## Community

Come say hello in our [Telegram community](https://t.me/+-FDYU99oXTBlZmQx). Share an idea, ask a
question, or tell us how Jarvis fits into your day. We'd love to hear from you.

## Project links

[Official website](https://hijarvis.xyz/) · [Setup](./SETUP.md) · [Wiki](./wiki/index.md) ·
[Contributing](./CONTRIBUTING.md) · [Security](./SECURITY.md) · [License](./LICENSE) ·
[Third-party notices](./THIRD_PARTY_NOTICES.md)

## Privacy

- Raw audio and the rolling live transcript are not archived locally.
- Jarvis keeps bounded, owner-only session records of finalized speech, coaching actions,
  diagnostics, provider traffic, and screenshots it viewed.
- Selected remote providers receive the audio, text, or screenshots their configured role needs.
- Optional provider conversation storage is off by default. Direct OpenAI coaching requests follow
  the **Save conversations with AI providers** setting in **Settings → General → Privacy**
  (**Settings → Brain** on Linux); other provider retention policies still apply.
- Overlay capture exclusion is best-effort; some recording or screen-sharing paths may show it.
  On Linux there is none, so share a single window there, never the whole screen.
  See the [capture guidance](./wiki/overlay-invisibility.md).

See [Privacy and security](./wiki/sandbox.md) for the complete egress and retention model.
