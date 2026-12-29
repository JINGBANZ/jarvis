# Plan: one server, a frontend per platform

Working notes for splitting Jarvis into a server and frontends, so it can run on Linux. Routes are in
[`API.md`](./API.md). Delete this file when the last step lands; lasting design facts belong in `wiki/`.

## Where it stands (2026-12-28)

The Linux app works from start to finish against a fake provider: first-run settings, keys, a live session with sound
and screenshots, streamed hints with code, tables and diagrams, hints that quote a chosen document, shortcuts, changing
or losing the microphone, a restarted sound server, a crashed server, and past sessions. Start it with
`frontend/linux/build.sh --run`.

It also works with a real OpenAI key. Two short sessions with `gpt-6-luna` heard both people, answered with a hint and
code, and read a problem from the screen. One used `gpt-transcribe`, where Jarvis finds the pauses, and one
`gpt-4o-transcribe`, where OpenAI does. Gemini, Deepgram and the more expensive models have not been tried on Linux.

The whole change was reviewed on 2026-12-27 and the problems found are fixed, except two unlikely ones: a PDF with more
than 100 MB of text is reported as a full disk, and a provider that refused a key with `WWW-Authenticate: Basic`, which
none does, would hold the request until it is cancelled. The edited macOS files were type-checked against stand-ins for
Apple's frameworks without an error, which is less than a build.

Left to do, in this order:

1. **The macOS Gate.** Someone with a Mac has to run it on the last commit before the merge. A trial run on an Intel
   Mac on 2026-12-27 compiled the code and passed all 2,019 tests. After that, the key check was changed, which has
   only been compiled there, and `check-ghost-mode.sh` got a rule for the Linux overlay, which has only run on Linux.
   Apple silicon has not been tried.
2. **One pull request** for the split and the Linux app together:
   [#524](https://github.com/JINGBANZ/jarvis/pull/524).
3. **A real sign-in** with a ChatGPT or Claude subscription. So far one was only started and cancelled.
4. Later: a Linux job in CI, and notices for the packages linked into `jarvis-server` before anyone distributes a binary.

Left out on purpose: reviewing a session with a command-line agent, updates, shortcuts on mouse buttons, and Wayland.

All 1,720 server tests and 23 frontend tests pass, and `./build.sh --install` and `--uninstall` work.

[CONTRIBUTING.md](../CONTRIBUTING.md#working-on-the-linux-app) shows how to run it without a key.

## Decisions

- **The server stays in Swift.** The coaching code already uses only Foundation, and all of it runs on Linux.
  Rewriting it would mean owning two versions.
- **One fixed list of routes, plain HTTP.** The server does not know which frontend is calling. No WebSocket,
  adapters, or generated client: a Python client needs only the standard library.
- **The frontend starts the server.** One rule for every platform, in [`API.md`](./API.md#finding-the-server).
- **Frontends stay as small as possible.** Whatever can live in the server does, including transcription, speech
  detection, and, on Linux, removing the speakers' echo from the microphone.
- **Linux first.** The server and the Linux frontend are finished and tested on Linux. Someone with a Mac then moves
  the macOS app onto the same routes. Until that day it links the server's libraries directly.
- **Moved, not copied.** Session and transcription code has one home, `server/Sources/JarvisSession`, used by the
  macOS app and by `jarvis-server`. Edits to the macOS app are limited to imports and passing in what is Mac-only.
- **The Linux frontend is Python with GTK 3.** GTK 4 can no longer place a window or keep it on top, which an overlay
  needs. It is called `linux`, not `cross-platform`: capture, screenshots, the overlay, and shortcuts differ on every
  system, and macOS already has its own app. The server is the cross-platform half.

## Layout

```
Package.swift       builds the macOS app and everything it links
server/             Package.swift  Sources/  Tests/  API.md  PLAN.md
frontend/macos/     Sources/  Tests/  Resources/
frontend/linux/     the Python app
Tests/              tests that need both halves
scripts/ wiki/ website/
```

`server/` has its own `Package.swift`. A single manifest that hides the Mac parts on Linux was tried and rejected:
building on Linux then deletes `Package.resolved`, because nothing there uses the pinned packages.

Rule for what goes where: if it needs a microphone, a screen, a window, or an OS permission, it is frontend.
Everything else is server.

## Order of work

- [x] **1. The backend builds and passes its tests on Linux.** `cd server && XDG_CONFIG_HOME=$(mktemp -d) swift test`,
  because the settings tests leave files in the configuration folder. On Debian this needs
  `libwebrtc-audio-processing-dev libsqlite3-dev zlib1g-dev poppler-utils`.
- [x] **2. Session code moves out of `JarvisApp`** into `JarvisSession`. No behavior change.
- [x] **3. `jarvis-server`** with every route in `API.md` that the Linux frontend uses.
- [x] **4. Linux frontend:** capture, screenshots, overlay, tray, shortcuts, settings, first run, history.
- [ ] **5. The macOS app switches to the routes** and bundles `jarvis-server`. Needs a Mac.

GitHub's macOS runners can show that the macOS app still compiles and passes the Gate after steps 1 and 2. The live
tests need API keys and a real Mac.

Step 5 removes the second copy of the start sequence: `JarvisService+Session.swift` follows `AppDelegate`, which stays
until the macOS app is a client. The server doesn't review sessions with a command-line agent, download Apple Speech
models, or update the app; the first two need routes before the macOS app can use them.

## What replaces what on Linux

| macOS | Linux |
|---|---|
| `URLSession.bytes` for streamed replies | `ByteStreamSession`, one shared session so connections are reused |
| `URLSessionWebSocketTask` | A small WebSocket client on SwiftNIO. Foundation's sends the wrong `Connection` header and splits messages at about 4 KB, and `WSClient` hides the HTTP status of a refused key |
| CryptoKit, `OSAllocatedUnfairLock`, `FileHandle.bytes` | `swift-crypto`, a lock of the same name, a reading thread |
| Core ML for Silero speech detection | The same weights file, run by plain Swift |
| `AVAudioConverter` | A small low-pass and decimation filter |
| The app's bundled WebRTC echo canceller | The same shim over the distribution's `webrtc-audio-processing` |
| PDFKit in the document helper | `pdftotext` |
| A file's birth time from `stat` | A `stat` of the same name, filled by `statx` |
| Watching document folders | Documents are read again at every Start |

## Traps

- **`Timer` fires only while the main run loop runs.** The server's `main` ends with `RunLoop.main.run()`.
- **On Linux, never close a `URLSession` that made an HTTPS request.** Foundation (Swift 6.0.3 with libcurl 8.14) then
  crashes the whole server. Keep one for as long as the server runs. Plain HTTP is fine, so the fake provider doesn't
  show it.
- **Ignore `SIGPIPE`; stop the session and helpers on `SIGTERM`.** Otherwise a helper that exits can take the server
  down.
- **On Linux, `UserDefaults` now and then loses a value when several threads save at once.** The server uses it only on
  the main actor. The settings tests run in parallel, so on a busy computer one can fail; run them again.
- **`Bundle.main` means nothing in a server.** The data folder, version, and development flag are passed in.
- **On macOS the server must open the app's own settings domain by name**, or saved settings look lost.
- **X11 cannot hide one window from a whole-screen share.** Sharing a single window stays clean.
- **The macOS app cannot be compiled on Linux.** `swiftc -frontend -parse` still catches syntax errors there.
