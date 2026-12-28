# Setup

On a Mac, you download Jarvis. On Linux, you build it, which is one command and a few minutes of waiting.
Either way you only start the app. [The server comes with it](#why-you-never-start-the-server).

## macOS

[Download Jarvis.dmg](https://github.com/JINGBANZ/jarvis/releases/latest/download/Jarvis.dmg), drag Jarvis
to Applications and open it. It needs macOS 15 or later, on Apple silicon or Intel.

The first time, it asks for an OpenAI or Gemini API key and for three permissions: microphone, system
audio and screen recording. Then it waits in the menu bar. Choose **Start Jarvis** there when your
conversation begins.

### Build it yourself

You need Swift 6, Python 3 and Apple's [Command Line Tools](./wiki/build-and-run.md#toolchain).

```bash
git clone https://github.com/JINGBANZ/jarvis.git
cd jarvis
./scripts/build-app.sh --run
```

On the first build, macOS asks whether `codesign` may use a new key. Choose **Always Allow**. You get an
app called Jarvis Dev, which can stay next to the one you downloaded.
[Build and run](./wiki/build-and-run.md) explains the signing and the permissions.

## Linux

### Check your desktop

```bash
echo $XDG_SESSION_TYPE
```

This has to print `x11`. Jarvis needs shortcuts that work in every program, a tray icon and a window that
stays on top, and it can't have those on Wayland. If you see `wayland`, look for an X11 or Xorg session on
your login screen. The newest GNOME and KDE no longer have one. Xfce, Cinnamon and MATE do.

Jarvis is tested on Debian 13 with Xfce. Standard Ubuntu doesn't work: 24.04 is missing packages, and newer
versions have no X11 session. Xubuntu 25.10 or later should work, but nobody has tried it yet.

### Build and start it

```bash
git clone https://github.com/JINGBANZ/jarvis.git
cd jarvis
cp .env.example .env
```

Open `.env` and paste your [OpenAI key](https://platform.openai.com/api-keys) right after
`OPENAI_API_KEY=`, without a space. If you have a Gemini key instead, leave the file as it is and save your
key in the app when it asks. A ChatGPT or Claude subscription can write the hints, but turning speech into
text always needs a key.

Then start Jarvis:

```bash
./frontend/linux/build.sh --run
```

If packages are missing, the script stops and prints the `apt` command that installs them. Run that, then
the script again. The first build took four minutes on a 20-core desktop, so expect more on a laptop. It
needs about 3 GB of disk space. After that, Jarvis starts in seconds.

With a key in `.env`, no window opens. Look in the tray for a small gray robot, click it and choose
**Start Jarvis**. The robot gets its colors and a green light, and a box for the hints appears in the top
right corner of your screen. Jarvis is listening.

To try it on your own, play a mock interview in your browser. Jarvis hears your speakers as well as your
microphone. Press Ctrl+Alt+J when you want a hint right away. The
[Linux README](./frontend/linux/README.md#using-it) lists the other shortcuts.

OpenAI charges you for every session. While you try things out, choose **GPT-6 Luna** under
**Settings → Brain** and **GPT Transcribe** under **Settings → Transcription**. They are the cheapest OpenAI
models in the list.

**Quit Jarvis** in the tray menu stops everything. So does Ctrl+C in the terminal.

### Add it to your applications menu

```bash
./frontend/linux/build.sh --install
```

The installed app doesn't read `.env`, so save your key once under **Settings → Connections**. It doesn't
update itself either: run `git pull` and the same command again. `--uninstall` removes the app and keeps
your settings and past sessions.

### If something doesn't work

**`apt` can't find `swiftlang`.** Your distribution doesn't have the packages Jarvis needs.
[Check your desktop](#check-your-desktop) says which ones do.

**It's built, but nothing opens.** Look for the robot in the tray. If your desktop has no tray, run the same
command a second time. That opens the settings, which have a **Start Jarvis** button too.

**It doesn't hear you or the other person.** For every sentence it understands, Jarvis prints a line with
`heard (me)` or `heard (them)` in the terminal. If one of the two never shows up, check your sound settings.
Jarvis records the default microphone and whatever plays on the default speakers.

**A shortcut does nothing.** Another program probably uses it. **Settings → Shortcuts** tells you, and lets
you choose other keys.

**Other people see the hints when you share your screen.** On Linux, Jarvis can't hide them. Share one window
instead of the whole screen.

For anything else, [open an issue](https://github.com/JINGBANZ/jarvis/issues) or ask on
[Telegram](https://t.me/+-FDYU99oXTBlZmQx). Read the terminal output before you paste it, because it can
quote your conversation.

## Why you never start the server

Jarvis has two parts. The app in `frontend/` records the sound, takes screenshots and shows the hints. The
server in `server/` turns speech into text, asks the AI, and keeps your keys and past sessions.

In many projects you start the backend in one terminal and the frontend in another. Here the app starts its
own server, because that server holds your API keys and hears your microphone. It should run only while you
use Jarvis, and it should listen to nobody but your app.

On Linux, the app runs `jarvis-server`. The server picks a free port on your computer, makes up a token, and
prints both:

```json
{"url": "http://127.0.0.1:41305", "token": "32jo1z…"}
```

The app reads that line and sends the token with every request. A web page or another user on your computer
doesn't have it, so the server turns them away. When you quit the app, or when it crashes, the server
notices and exits. If the server crashes, the app starts a new one. Port and token are different every time,
so there is nothing for you to set up.

On macOS there is no second program. The server's code is built into the app.

If you want to change the server, or write an app for another system, [`server/API.md`](./server/API.md)
lists everything the two say to each other.

## What goes in `.env`

`.env` holds your keys when you run Jarvis from this folder on Linux. `build.sh --run` reads it. The Mac app
and the installed Linux app don't, and use the keys you save under **Settings → Connections**.

You can leave every line empty. Jarvis then opens its settings when it starts, and you add a key there.

| Line | What it's for |
|---|---|
| `OPENAI_API_KEY` | Turns speech into text and writes the hints. The only key you need. |
| `GEMINI_API_KEY` | Can do both too, but Jarvis uses OpenAI until you change that. If Gemini is your only key, save it in the app instead of here. The app then switches to Gemini by itself. |
| `DEEPGRAM_API_KEY` | Turns speech into text, once you choose Deepgram under **Settings → Transcription**. |
| `JARVIS_SERVER` | Starts another build of the server, for [working on the code](./CONTRIBUTING.md#working-on-the-linux-app). |
| `JARVIS_FAKE_PROVIDER` | Gives you ready-made hints without a key or a bill, also for working on the code. |

A key you saved in the app is used before the one in `.env`. If you change `.env` and nothing happens, change
the key in the app.

Git ignores `.env`, and `build.sh --run` makes it readable only by you. Never put a key in `.env.example`.
That file is public.
