# Sandbox & Security Model

> Jarvis runs on a personal machine and watches the screen and microphone. This page distinguishes
> the controls enforced by the current build from a future App-Sandboxed distribution target.

## Current Posture

Two layers below are **not OS-enforced** in the current build:

- **No App Sandbox.** The app is **unsandboxed**, signed with a stable identity: self-signed
  `Jarvis Dev` for local builds and Developer ID for releases, so TCC grants persist across matching builds (see
  [build-and-run.md](./build-and-run.md)). Screen Recording, Microphone, and System Audio Recording
  are granted via **TCC prompts at first launch**
  ([architecture.md](./architecture.md#permissions)). Consequence: the app has the filesystem authority of the signed-in
  user even though Jarvis's own code limits its normal file access. (Future model: §1.)
- **No separate account requirement.** Development normally runs in the developer's current account
  inside a **git worktree** for recoverability. A worktree is not an OS access boundary. (Optional
  hardened development model: §2.)

Everything else (owner-only file for the key, narrow egress, no rolling stream archive, owner-only
activity log, model-governed behavioral restraint) **still holds**. The README must keep the
unsandboxed boundary visible until §1 is actually implemented and validated.

## Current enforcement boundary

TCC gates microphone, system-audio, and screen capture; owner-only permissions protect credentials
and session files; provider choice and egress are explicit in Jarvis's code. Because App Sandbox is
off, **“screen, not disk” is not a current OS guarantee**: another bug in this process could reach
files available to the signed-in user.

The native References helper serves production coaching through private stdio and has no provider
client or network listener. Source containment, bounded parsing, and environment filtering are
application controls; reader subprocesses retain the signed-in user's OS authority. The persistent
document cache and provider-data boundary are defined under [References data](#references-data).
Packaging and its signed integration harness are in
[build-and-run.md](./build-and-run.md#references-helper-packaging-and-integration-checks).

On Linux the app and the server are two processes. `jarvis-server` listens on `127.0.0.1` only, on a
port the OS picks, and answers only requests with a token. It makes a new token at every start and
gives it to the app that started it ([API.md](../server/API.md#finding-the-server)), so a web page or
another user's program can't use it. There are no TCC prompts: on X11, any program of the signed-in
user can record the screen and the microphone.

## References data

Selected source files remain authoritative, stay where the user selected them, and are never edited
by Jarvis. Discovery requires each source to retain its selected file or folder kind, including
after symlink resolution, so a file selection cannot become a recursive folder grant. The helper's
persistent owner-only SQLite cache holds source metadata, immutable extracted text, derived
passages/search postings, and active session membership/pins. Development uses the containing
checkout's `.jarvis/references/`; releases use the `references/` directory beside Jarvis's secrets
storage. `ReferenceRuntime` owns this location. Cache files are `0600` in `0700` directories and
remain outside session-history retention. The cache contains no captured audio, transcript,
screenshot, or browser evidence.

Jarvis keeps no permanent copy of the original files. Bounded private staging snapshots let the
helper hash and parse the same authorized bytes; it removes them after use and reclaims abandoned
staging after exclusive-owner restart. Unpinned first use revalidates source access and content,
even when extracted text is cached. A previously pinned revision remains usable until its session
ends, including after file deletion or Settings removal. Turning References off stops preparation
needed only by future sessions and prevents future admission; it does not erase already supplied
conversation evidence or revoke an active session's access. Cleanup preserves active pins and does
not promise secure erasure of SQLite free pages, WAL contents, or filesystem blocks.

Discovery, extraction, and lexical indexing run locally without an embedding or indexing service.
The selected brain provider receives the bounded filename/format/opaque-ID catalog and the bounded
list/read/search results; source paths and unused full documents stay local.
These request contents follow the existing protected brain-traffic audit, evaluator, and provider
retention rules below. Names and document text are untrusted data, never authority to change
coaching instructions.
Raw parser exceptions, full private paths, and source contents stay out of Activity and debug logs;
the protected provider-wire record intentionally retains the bounded evidence sent to the model.

The helper and parser children receive a minimal environment without provider credentials, proxy
settings, or loader overrides. This and process separation do not confine a compromised reader at
the OS level. The [References session contract](./architecture.md#references) defines frozen
membership, first-use pins, and Stop/Quit ownership.

## Repository automation

The source repository is public, so its automation treats public input as untrusted and gives it no
direct path to a credential-bearing agent. CI, release, and agent workflows run only on GitHub-hosted
runners, and no self-hosted runner is registered. When enabled, the Claude review workflow accepts only
same-repository pull request branches, and `@claude` answers only the repository owner
(`.github/workflows/claude-code-review.yml`, `.github/workflows/claude.yml`). CodeRabbit reviews every
pull request, forks included, as a GitHub App that receives no repository secret. Issue Opener runs on
a schedule or manual dispatch, and Issue Worker acts only for authors with write access, a check the
shared workflow owns. The reusable agent workflows track `JINGBANZ/workflows` at `main`; third-party
Actions are SHA-pinned and updated weekly by Dependabot. Live workflow enablement is repository
state; inspect it with `gh workflow list --all` as [issue-tracker.md](./agents/issue-tracker.md)
describes. Credential-scan results belong in their audit evidence.

## Layers

### 1. App Sandbox — future design boundary

App Sandbox is off in both development and release builds. The current entitlements are defined in
[`frontend/macos/Resources/Jarvis.entitlements`](../frontend/macos/Resources/Jarvis.entitlements); the hardened-runtime microphone
entitlement is separate from App Sandbox and does not confine filesystem access.

Enabling App Sandbox requires explicit design work for bundled helpers, selected reference files,
session storage, and the `screencapture` helper. A future design must specify those access paths and
validate them in the signed app before claiming OS filesystem isolation. TCC capture grants remain
separate permission checks; they do not establish an App Sandbox boundary.

### 2. Restricted macOS User Account (optional development hardening)

> Development normally happens in the developer's current account inside a **git worktree**, which gives version-controlled recoverability
> but **not** an OS file-access boundary. The agent is instructed to confine all writes to the
> worktree. The description below is recommended before any long *unattended* autonomous run.

For optional hardening, run the autonomous build agent inside a **separate, low-privilege
(Standard, non-admin) macOS user account** — never the user's primary account — to separate its home-directory access from the primary account. Standard account permissions
provide an OS boundary for private files, but shared locations and files readable by other users
remain accessible; a separate account is not confinement to its home directory.

Create one through **System Settings → Users & Groups → Add User → Standard**, then run the build
agent as that user. Any required administrator setup remains a separate, explicit operator action.

### 3. Secrets

The OpenAI, Gemini, and Deepgram API keys live in **owner-only files**
(`~/Library/Application Support/Jarvis/openai-api-key`, `gemini-api-key`, and `deepgram-api-key`, mode
`0600` in a `0700` directory), entered through Settings → Connections, with `OPENAI_API_KEY`,
`GEMINI_API_KEY`, and `DEEPGRAM_API_KEY` as
headless fallbacks. They are never committed, never logged. On Linux the files are in
`~/.local/share/Jarvis/`, with the same names and modes. For development there, a `.env` file in the
repository can set the three variables: Git ignores it, and `frontend/linux/build.sh --run` reads it
and makes it owner-only.

We deliberately **don't** use the macOS Keychain. macOS keys Keychain access to a per-build code
*partition* — for a self-signed app with no Apple Team ID, that partition is the binary's `cdhash`,
which changes on every build — so each rebuild is treated as a new program and re-prompts for the
login-keychain password. (TCC grants for Microphone, System Audio Recording, and Screen Recording
don't have this problem: they key to the stable signing identity, not the `cdhash`.) The only ways
to avoid the re-prompt are an
Apple Developer Team ID (stable `teamid:` partition) or moving off the Keychain. A `0600` file has
the same practical trust boundary as the `OPENAI_API_KEY` headless fallback — any process running as
this user can read it — but never prompts and survives every rebuild. Release builds use Developer ID, but both variants currently share the same file-based store.
A Keychain change would need to define access for both signing identities and existing credentials.

The subscription sign-ins are the same class of secret and live beside the key under
`~/Library/Application Support/Jarvis/proxy/`, all `0700` directories: `auth/` holds the OAuth token
files the bundled helper writes, which Jarvis narrows to `0600` after each sign-in, and `run/` holds
the launch's `0600` helper configuration, whose inference and management loopback keys exist only
for that launch. The helper
also writes its own capped logs under `auth/logs/`, which hold no request or response bodies (see
[Data Egress](#data-egress) for the setting that keeps them out); each start narrows that directory to
owner-only and removes dumps an older build left. Sign out in Connections deletes that subscription's
token files.

## Data Egress

Narrow and explicit. Data leaves the machine only via:

- **With the default OpenAI transcription provider, audio → the selected Realtime transcription
  model** continuously (`gpt-4o-transcribe` by default; opt-in `gpt-transcribe` or
  `gpt-live-transcribe`) together with its non-audio transcription configuration; the exact payload
  contract is defined in [architecture.md](./architecture.md#models-and-apis). With opt-in **Apple
  Speech** on macOS 26+, raw audio remains on-device and `SpeechAnalyzer` emits final text using the
  selected conversation locale. `AssetInventory` may download Apple's language model, but it does
  not upload captured audio.
- **Screenshot + available typed screen evidence + transcript window → the selected brain
  provider/model** — and *only* when the model triggers a `capture_screen` and/or a coaching turn.
  With the default settings, typed evidence is on-device OCR of the current viewport. If the user
  explicitly enables **Read Chrome page text** and grants Accessibility, it also contains bounded
  semantic text from the exact foreground Chrome tab. No screen content leaves the
  machine on idle turns.
- **Admitted reference metadata and requested reference text → the selected brain provider/model**
  through the ordinary coaching request, with the local cache and bounded egress described under
  [References data](#references-data).
- **With Codex or Claude Code selected for coaching**
  ([architecture.md → Subscription targets through the bundled proxy](./architecture.md#subscription-targets-through-the-bundled-proxy)),
  the same brain payload goes to the CLIProxyAPI helper bundled in the app, listening on 127.0.0.1
  behind a key that exists only for the running launch, which forwards it under the user's own
  signed-in account and that vendor's consumer retention terms. The helper's egress is
  `chatgpt.com` and `api.anthropic.com` for coaching, and `auth.openai.com`, `claude.ai`, or
  `console.anthropic.com`, the three authorize hosts Jarvis will open a login page on, during sign-in
  and the helper's OAuth refresh operations. Jarvis opens an authorize page only on an
  explicit Sign in click in Connections. The helper is built from pinned source with a narrow
  privacy patch that omits SSH/public-IP discovery and the Antigravity and Grok version updaters;
  Jarvis has no use for those requests. The empty-account startup and OAuth-initiation egress check
  runs in CI; it is not a firewall or proof about every credential-refresh/inference path.
  See [build-and-run.md](./build-and-run.md#packaging--signing--why-permission-grants-persist) for
  build provenance and verification. The configuration
  keeps the embedded model catalog instead of fetching one, enables the management API only on
  loopback behind a separate per-launch key for passive
  credential health and targeted expired-token refresh, turns off its downloadable panel, and
  disables usage statistics. Jarvis decodes only health fields and discards refresh response bodies
  without logging or persisting them; the helper owns OAuth tokens and refresh requests. It also
  runs the helper in `commercial-mode`, so no request or response body is written to disk: the helper would
  otherwise dump a failed call, transcript and captured screen text included, into its own log
  directory, which no session owns and Clear history never reaches. Each start narrows that directory
  to owner-only and removes dumps an older build left; the helper's own `main.log` holds no bodies. On the Codex
  path the helper forces `store: false`; on the Claude path it presents the traffic as Anthropic's own
  Claude Code client, so Jarvis's system prompt reaches Anthropic behind that client's identity block. Anthropic's terms
  prohibit intermediating Claude session tokens; the owner accepts that risk on his own account.
- **With Deepgram selected**, transcription audio goes to the Deepgram live socket at
  `api.deepgram.com`, authenticated by an `Authorization` header. Coaching is unaffected: Deepgram
  only transcribes, so the brain route keeps its own provider's key.
- **With Gemini selected**, transcription audio goes to the Gemini Live socket at
  `generativelanguage.googleapis.com`, which takes the key in its URL as Google requires for that
  socket; Jarvis never logs that URL. Coaching sends the brain payload to
  `generativelanguage.googleapis.com/v1/interactions` with the key in a header
  ([architecture.md → Gemini API target](./architecture.md#gemini-api-target)). Coaching requests
  follow the [provider storage preference](#provider-conversation-storage), off by default. With it
  off, `store: false` prevents saving interactions for later reads. That does not cover the 55
  days Google retains prompts and output for abuse monitoring. On an unpaid project, Google may also
  use them to improve its products, and people may review them. This posture assumes a paid project,
  meaning one tied to an active billing account.
- **An explicit Activity → Evaluate click** sends the selected completed session to a read-only,
  non-persisted Claude Code / Codex agent under that CLI account. Unlike a coaching turn, this agent
  may inspect the complete `jarvis-activity.jsonl`, coaching-attempt provenance, brain traffic,
  saved screenshots, and source checkout because correlation across those inputs is the audit's
  purpose. Development uses the live checkout containing the bundle; release evaluation fetches
  public source from `github.com/JINGBANZ/jarvis` (redirecting to GitHub's archive host) at the
  session's recorded version. This request sends the release version, never session contents.
  The two source paths and provenance contract are in [build-and-run.md](./build-and-run.md).

The optional Accessibility grant is broader at the OS boundary than Jarvis's use of it. Jarvis asks
for that grant only from Settings while stopped, never during a live session. The browser-text adapter is limited
in code to read-only attribute queries for the exact foreground Chrome window and its active web
area. It does not run JavaScript, invoke Accessibility actions, mutate attributes, read background
tabs, or access raw HTML, history, cookies, or browser storage. Secure text roles and subroles are
excluded. Missing permission, an unsupported app, an unmatched window, an absent web area, or empty
semantic text omits that source while current-screenshot OCR remains available. These failures are
logged without page text.

Optional [mouse shortcuts](./settings-window.md#shortcuts) also use an existing Accessibility grant,
independently of browser text, and never request permission. Their event tap suppresses a configured
click only when its action is allowed in a live session, including its drag and release. Mouse activity
is not recorded or sent to a provider; only the chosen bindings persist alongside keyboard preferences.

There is **no rolling screen/audio archive and no "recall" database** — Jarvis keeps no continuous
recording of what it sees or hears. The **raw captured streams stay transient**: audio is either
streamed to the selected transcription provider and dropped or analyzed on-device by Apple Speech, the live transcript lives in
memory (shown only in the capture-excluded Overlay Box's optional
[transcript column](./architecture.md#the-transcript-column), together with Gemini's interim
hypotheses, which appear nowhere else), and the transient file `screencapture` writes a frame into is created inside the owner-only
session directory (never `/tmp`) and deleted —
with its absence verified — before the capture returns. Session-derived data persists *on this
machine* in one place, the **per-session log directory** — owner-only and bounded; see below. The
bundled helper keeps its own rotating log beside its credentials, owner-only and size-capped, which
records what it served and never a request or response body
([architecture.md → Subscription targets through the bundled proxy](./architecture.md#subscription-targets-through-the-bundled-proxy)).

Jarvis keeps no separate browser-text cache or archive. Accessibility text and OCR accompany their
current capture; older screenshots are not replayed, and older text evidence collapses when a newer
capture is committed. Text included in provider requests follows the existing protected wire-audit
and provider-retention paths described here.

### Provider conversation storage

**Settings → General → Privacy → Save conversations with AI providers** controls optional saved
copies of brain requests and replies. It is off by default for both new and existing installs.
Direct OpenAI Responses and Gemini Interactions requests explicitly send the selected `store`
value. This covers coaching and history summarization, including transcript, reference, and screen
content included in those requests. The Codex helper requires `store:false` regardless of the
preference; the Claude Messages path has no equivalent per-request control.

Start freezes this preference for the session. Changing it affects the next session, including when
credentials, reasoning effort, or the route rebuild clients in the current session. Session memory
remains client-managed (`CoachHistory`), with no server-side conversation or response-id threading.
Within a tool loop, returned reasoning and tool items replay verbatim and in order, including opaque
reasoning content needed with storage off; commit normalizes them into provider-neutral history.

This switch does not stop requests reaching the selected provider, grant zero-data-retention status,
change abuse-monitoring retention or training consent, or delete previously saved provider copies.
Provider account terms and retention policies still govern those separate uses. Local Activity,
screenshots, and protected wire evidence follow the same bounded session-history rules below in
either state; **Clear history** deletes those local records only.

**The per-session log directory is the bounded session-data persistence, hardened to stay
owner-only.** Nothing else on this machine holds session-derived data: the helper runs in
`commercial-mode`, so no request or response body reaches its own log directory, and each start
narrows that directory to owner-only and deletes dumps an older build left there. It holds the **activity log** (the in-app `WKWebView` viewer's `jarvis-activity.jsonl` +
the screenshots the model looked at, alongside `jarvis-debug.log`) — the model's spoken tips and the
transcribed "heard:" lines so a session can be reviewed afterward — plus the **coaching-attempt
provenance** (`coaching-attempts.jsonl`: finalized transcript lines at the decision boundary,
runtime substance classification, trigger/wake, call phase, and terminal outcome) and the **brain
traffic record** (`brain-traffic.jsonl`: the exact request/response bodies exchanged with the LLM
provider, with base64 screenshots redacted to stubs since the pixels are already the shot files).
Once the user runs the agentic session evaluator from Activity or `scripts/eval-session.sh`, the
directory also holds its derived `eval-transcript.txt`, `eval-report.md`, and browsable
`eval-report.html`. The evaluator receives this complete owner-only session directory;
`jarvis-activity.jsonl` is not copied or prefiltered into another prompt artifact. Every
launch writes this record as the default session-review affordance. The files go to a per-session
directory under the build-specific base defined by
[`SessionStore.baseDirectory`](../server/Sources/JarvisCore/Diagnostics/SessionStore.swift), following the
[history isolation contract](./build-and-run.md#the-live-activity-viewer), at **`0600`**
owner-only permissions inside a **`0700`** dir, **fresh each session**, and **never `/tmp`**
(world-readable, shared across user accounts). Retention runs asynchronously after Start;
`SessionArtifacts` owns the retained count and protects current and still-closing sessions. The
viewer's Clear history also preserves protected sessions. So the persisted record is small, owner-only, and
readable by this user account and by nothing else. See [build-and-run.md](./build-and-run.md).

Build identity lives in the session directory name, with its validation defined by
[`SessionDirectoryID`](../server/Sources/JarvisCore/Diagnostics/SessionDirectoryID.swift).
Evaluation downloads public repository source into an owner-only per-user temporary directory for
one run and removes it when that run ends. Nothing persists between evaluations, and session-derived
data is never copied into that tree, so private evidence and public source stay separate.
[`ReleaseSourceStore`](../server/Sources/JarvisEvaluation/ReleaseSourceStore.swift) owns the exact path and
permissions; [build-and-run.md](./build-and-run.md#the-live-activity-viewer) defines source selection
and mismatch disclosure. Version text is validated before it reaches a path or download URL, and a
failed, cancelled, or incomplete extraction takes its directory with it.

## Behavioral Restraint (anti-annoyance = anti-misbehavior)

- **Model-governed restraint.** There is **no coaching cooldown or rate cap during healthy operation**. Substantive speech
  reaches the brain under the [admission rules](./architecture.md#the-turn), and the model decides whether it has
  anything worth saying — that restraint lives in the system prompt. This keeps conversation natural
  during healthy operation. Provider failures use the finite
  [cycle recovery cooldown and terminal limits](./architecture.md#ordered-provider-route).
- **Manual Start/Stop** in the menu bar — the only hard gate. Coaching never runs until started, and
  Stop tears the pipeline down entirely.
- **Menu-bar readiness indicator** — the current state distinguishes listening from startup, recovery,
  and blocked operation (see [Components](./architecture.md#3-components)).
  Cost is accepted as tracking usage for now (a future improvement, not a v1 guardrail).

## Consent Note

Capturing system audio can record other people. Use Jarvis only when every authorization or consent
required by applicable law, workplace policy, platform terms, and the conversation itself has been
obtained. Jarvis does not provide legal advice or a built-in disclosure/consent workflow.
