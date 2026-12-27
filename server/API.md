# Server routes

Every frontend talks to the server through the routes below and nothing else. The server does not know
or ask which frontend is calling, so there are no adapters, no per-platform code, and no generated client.
If a frontend needs something new, it becomes a route here and every frontend gets it.

**Status:** the server and the Linux frontend use these routes. The macOS app still links the server's libraries
directly; see [`PLAN.md`](./PLAN.md).

## Finding the server

One rule for every frontend: start the bundled `jarvis-server` and read one line from its stdout.

`{"url": "http://127.0.0.1:53124", "token": "…"}`

`JARVIS_SERVER` may name another build of it to start, for development.

Keep the server's stdin open. When the frontend quits or crashes, stdin closes and the server stops, so
nothing is left running. The port is picked by the OS and the token is new on every start; neither is
saved or logged.

If the server dies, stop capturing and start it again; the session is over. Never go back to the old address:
another program may own that port by then, and it would receive the token and the audio.

## Rules

- The server listens on `127.0.0.1` only. Every request carries `Authorization: Bearer <token>`.
- Bodies are JSON with `snake_case` names, except audio, which is raw bytes. A field without a value is left out.
- Errors use the HTTP status plus `{"error": {"code": "no_session", "message": "…"}}`. The message can be
  shown to the user as it is.
- The server checks every rule itself. A frontend may check first for a faster answer, never instead.
- A frontend ships with the server it was built with, so there is one version and no compatibility layer.

## Coaching

These are all a frontend needs for a working session.

| Route | Purpose |
|---|---|
| `GET /health` | Is it up. |
| `GET /events` | Everything the server has to say, one JSON object per line, for as long as the frontend runs. |
| `POST /session` | Start, or replace the live session. `202`; progress arrives as `state` events. Optional body: `{"microphone": "near"}`, or `"far"`; it picks the noise profile. |
| `DELETE /session` | Stop. |
| `POST /session/audio/me?at=…` | A chunk of microphone audio. |
| `POST /session/audio/them?at=…` | A chunk of system audio. |
| `POST /session/capture` | `{"recovering": true}` while a device is being opened or reopened, `false` after, with `microphone` again if it changed. `{"unavailable": "reason"}` when there is no microphone; it ends the session. |
| `POST /session/ask` | `{"kind": "hint"}`, `"explanation"`, or `"code"`: the user pressed a shortcut. |
| `POST /session/screens/{id}` | The answer to a `screen_request`: `{"image": "<base64 JPEG>"}`, or `{}` if there is none. An optional `text` list adds words read from the screen, shaped like [`ScreenTextEvidence`](./Sources/JarvisCore/Screen/ScreenTextEvidence.swift). |
| `GET /settings`, `PATCH /settings` | Brain route and effort, transcription, coaching mode, skills, references, and whether providers may keep conversations. A patch holds only what changes. The answer has everything, including which keys are saved and whether one is still needed. |
| `GET /catalog` | The choices to offer, with their names: providers, models, efforts, languages, keys, skills. |
| `PUT /credentials/{id}` | Save an API key. Keys are never sent back. |
| `POST /credentials/{id}/check` | Ask the vendor whether a key works, including one that is not saved yet. |
| `POST /credentials/{id}/adopt` | Make this vendor the default for coaching and transcription (first-run setup). |

### Audio

- PCM, signed 16-bit little-endian, mono, 48 kHz, for both streams. The server resamples and detects speech.
- `at` is the Unix time in seconds of the first sample in the chunk.
- Send what has been captured, about 50 ms at a time, and wait for the answer before the next chunk of the
  same stream. If the server is briefly slow, the next chunk is simply longer, up to 1 MiB (almost 11 seconds).
- Capture while `state` has a session id and stop when it has none. The id appears once a Start has passed every
  check, so a refused Start never opens the microphone. When a session is replaced the id changes; keep sending
  without a break.
- Silence is zeros, not a pause. No audio for 6 seconds at the start, or 12 seconds later on, counts as a lost
  device: without a microphone the session ends, without system audio it continues on the microphone alone.
- Send the microphone as it is. The server removes the echo of the speakers, for which it lines up both streams by `at`.
  Count samples to keep `at` steady; a clock read for every chunk jitters.

### Events

`GET /events` starts with `settings`, `state`, `subscriptions`, `transcript`, and every `reply` of the live session.
While the server runs, connecting again is therefore all the recovery there is: drop what you show and rebuild it.
Each line carries the whole current value, never a difference.

| `type` | Contents |
|---|---|
| `state` | `status` (`checking`, `ready`, `recovering`, `cycle_failed`, `blocked`, or `stopped`), a `summary` of it in one sentence, `running` (offer Stop, otherwise Start), `coaching_mode`, and while there are any, the live `session`'s id and the `brain` that answers. Also sent every 15 seconds, so a silent stream means a dead server. |
| `settings` | Same as `GET /settings`, after any change. |
| `reply` | `id`, `at` (Unix time), `hint`, `detail` (Markdown), `diagram`, `final`. Repeats with the same `id` while the reply is being written, up to 50 times a second; until `final`, `hint` may be empty and the last code block unclosed. `diagram` is the first `mermaid` block of the detail, already parsed: `direction` (`right` or `down`), `nodes`, and `edges`. Draw it in that block's place. |
| `reply_withdrawn` | `id`: remove a reply that will not be finished. |
| `transcript` | The rows to show: `speaker` (`me` or `them`), `text`, and `state` (`handled`, `unhandled`, or `in_progress`). |
| `screen_request` | `id`: take a screenshot and answer within 5 seconds, or coaching continues without it. |
| `screen_cancelled` | `id`: the picture is no longer needed. |
| `notice` | A problem to tell the user about: `title`, `message`, and `alert`. Open a dialog only if `alert` is true; it never is during a live session. |
| `subscriptions` | Same as `GET /subscriptions`, after any change. |

No event may make a frontend steal focus, play a sound, or open a window other than the overlay.

## The rest of the app

Not needed to coach; they bring a frontend level with today's macOS app.

| Route | Purpose |
|---|---|
| `GET /subscriptions`, `POST /subscriptions/refresh` | Codex and Claude Code sign-in status, each with a sentence to show and the actions to offer. A saved sign-in is only checked when asked, so refresh when you show them. |
| `POST /subscriptions/{id}/{action}` | `sign_in`, `sign_out`, `retry`, or `cancel`. Signing in answers with the `page` to open in the browser. |
| `GET /sessions`, `DELETE /sessions` | List past sessions; delete them all, except a live one. |
| `GET /sessions/{id}`, `GET /sessions/{id}/images/{name}` | One session's activity and its screenshots. |
| `GET /sessions/{id}/export` | The same as one Markdown document. |

Reviewing a session with a command-line agent has no routes yet.

## What stays in the frontend

Microphone and system-audio capture, screenshots and which screen to take them of, OS permissions, the overlay and its look, menu or tray, shortcuts, windows, and app updates. None of it appears
in a route.
