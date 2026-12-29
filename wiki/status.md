# Status

> Snapshot of what is true *right now*. This is the entry point for picking the project up mid-stream:
> use [`index.md`](./index.md) to choose the relevant core page after reading this snapshot. Edit it only when
> one of its sections changes, per [`AGENTS.md`](./AGENTS.md) → "Keep-in-sync checklist"; a behavior
> change updates its design page, not this one. Every file pointer below either resolves to a real
> file or this page is wrong — fix the page.

## Current phase

**Released and hardening.** Jarvis coaches live technical interviews end to end, from two-speaker
transcription through an ordered brain route with on-demand skills and tools to a private
capture-excluded Overlay Box, with universal Apple silicon and Intel release packaging. A Linux app
does the same as a developer build, without a package or updates.

## Next action

Run the browser screen-text check in a development bundle, following
[build-and-run.md → Browser screen-text validation](./build-and-run.md#browser-screen-text-validation):
real Chrome coverage is the remaining acceptance check for bounded screen context. The other manual
checks, each with the change that calls for it, are in
[live-e2e-tests.md → What stays outside the command](./live-e2e-tests.md#what-stays-outside-the-command).

## Built

Each entry is one top-level area; its design lives on the linked page. The offline Gate tests every
target except `JarvisApp`, which the [live e2e run](./live-e2e-tests.md) verifies.

- `server/Sources/JarvisCore/Audio/`: PCM buffering, speech activity detection, and echo-reference alignment for both capture streams.
- `server/Sources/JarvisCore/Transcription/`: provider-neutral transcription contracts, the OpenAI Realtime and Gemini Live wire contracts, reconnect recovery, and the spoken-time conversation chronology ([architecture.md → Models and APIs](./architecture.md#models-and-apis)).
- `server/Sources/JarvisCore/Benchmark/` + `frontend/macos/Sources/JarvisApp/Benchmark/`: the transcription benchmark matrix, scoring, and signed-app runner ([transcription-benchmark.md](./transcription-benchmark.md)).
- `Tests/Support/ScenarioHarness/` + `Tests/JarvisScenarioHarnessTests/`: shared scenario contracts, replay, grading, and suite execution with offline harness tests ([test code ownership](./live-e2e-tests.md#code-ownership)).
- `frontend/macos/Sources/JarvisApp/Testing/`: debug-only signed-app scenario, References, Settings, and capture-privacy adapters ([live-e2e-tests.md](./live-e2e-tests.md#code-ownership)).
- `Tests/JarvisLiveTests/` + `scripts/run-live-tests.sh`: real-provider and signed-app entry points, the suite catalog, scenarios, fixtures, and command; the Gate compiles the target but never runs it.
- `Tests/ReleaseReadiness/` + `scripts/probe-release-ui.py`: external normal-app UI and basic synthetic-audio readiness checks on disposable hosted Macs ([external installed-app readiness](./live-e2e-tests.md#external-installed-app-readiness)).
- `scripts/run-tests.sh` + `scripts/run-ci-tests.sh` + `scripts/test-script-workflows.py` + `scripts/test-test-display.py` + `scripts/test-display/`: ordinary/hosted test entrypoints and the [command ownership and retained display](./test-command-ownership.md) shared by local harnesses.
- `server/Sources/JarvisCore/Brain/`: the provider-neutral brain domain: client and attempt-scoped conversation contracts, route targets, and the model catalog.
- `server/Sources/JarvisCore/Providers/`: provider failure classification, redaction, and credential checks shared by brain, transcription, and Settings.
- `server/Sources/JarvisBrainProviders/`: the concrete brain adapters: the Responses client, the bundled subscription helper's supervisor and sign-in, and the CLI detector and runner the session evaluator uses ([architecture.md → Subscription targets through the bundled proxy](./architecture.md#subscription-targets-through-the-bundled-proxy)).
- `server/Sources/JarvisCore/Coach/`: the coaching loop, where `CoachDriver` schedules attempts and `CoachAttemptRunner` runs one, with route state, session memory, capabilities, and one file per coach tool ([architecture.md → Core Loop](./architecture.md#2-core-loop)).
- `server/Sources/JarvisCore/Triggers/`: turn and silence triggers and silence backoff.
- `server/Sources/JarvisCore/References/` + `server/Sources/JarvisSession/References/` + `server/Sources/JarvisReferenceHelper/` + `scripts/reference-helper/`: References admission/context contracts, offset-preserving passage chunking, production helper integration, native SQLite document/search store, and signed integration harness ([architecture.md → References](./architecture.md#references), [build-and-run.md](./build-and-run.md#references-helper-packaging-and-integration-checks)).
- `server/Sources/JarvisCore/Screen/`: the model-facing screen port, front-window selection, and OCR layout.
- `frontend/macos/Sources/JarvisScreenCapture/`: the OS-bound screen-capture adapter, combining the `screencapture` helper, browser Accessibility text, and OCR ([settings-window.md → Capture Scope](./settings-window.md#capture-scope)).
- `server/Sources/JarvisCore/Overlay/`: the overlay output port, with its text model, code snippets, and diagram hints ([architecture.md → The detail box](./architecture.md#the-detail-box)).
- `server/Sources/JarvisCore/Config/` + `server/Sources/JarvisCore/Resources/Skills/`: preferences, owner-only secrets, the immutable `SessionPlan`, and the bundled coaching skills.
- `server/Sources/JarvisCore/Support/`: small shared runtime primitives.
- `server/Sources/JarvisProcess/`: the ordinary process-launch interface and native implementation shared by production OS adapters ([test command ownership](./test-command-ownership.md#whole-commands-and-process-roles)).
- `server/Tests/Support/ProcessOwnership/`: the `JarvisTestProcesses` debug-only tracked launch and reporting module supplied by development/test composition ([test command ownership](./test-command-ownership.md)).
- `Tests/Support/TestDisplay/`: the `JarvisTestDisplay` debug-only window placement and containment module ([test window containment](./test-command-ownership.md#test-window-containment)).
- `Tests/Support/TestHost/`: the `JarvisTestHost` test-bundle bootstrap ([test command ownership](./test-command-ownership.md#whole-commands-and-process-roles)).
- `server/Sources/JarvisCore/Diagnostics/`: session evidence, Activity, readiness, capture health, and session history ([session-audit.md](./session-audit.md)).
- `server/Sources/JarvisCore/Prompts/`: the predefined model-facing text.
- `server/Sources/JarvisEvaluation/`: sealed-session evaluation, from evidence parsing and metrics to the agentic evaluator and its report.
- `frontend/macos/Sources/JarvisOverlay/`: the capture-excluded Overlay Box panel and its chrome ([overlay-invisibility.md](./overlay-invisibility.md)).
- `server/Sources/JarvisSession/`: one live session, from an accepted Start to Stop: the session, brain, and artifact composition owners, the transcription provider adapters, echo cancellation, and Silero VAD ([lean-coaching-core.md](./lean-coaching-core.md)).
- `server/Sources/JarvisServer/`: `jarvis-server`, one live session behind the routes in [`server/API.md`](../server/API.md) ([architecture.md → Server and frontends](./architecture.md#server-and-frontends)).
- `frontend/linux/`: the Linux app, Python and GTK 3 around `jarvis-server` ([its README](../frontend/linux/README.md)). The Gate doesn't cover it; its own tests run on Linux.
- `frontend/macos/Sources/JarvisApp/App/` + `frontend/macos/Sources/JarvisApp/MenuBar/`: the entry point, Start validation, and Stop.
- `frontend/macos/Sources/JarvisApp/Capture/`: microphone and system-audio capture, permissions, and the window screenshot edge.
- `frontend/macos/Sources/JarvisApp/Onboarding/`: first-run onboarding, an API key then the permissions ([architecture.md → Onboarding](./architecture.md#onboarding)).
- `frontend/macos/Sources/JarvisApp/Settings/`: the Settings window ([settings-window.md](./settings-window.md)).
- `frontend/macos/Sources/JarvisApp/Shortcuts/HotkeyController.swift`: the global coaching shortcuts.
- `frontend/macos/Sources/JarvisApp/Updates/UpdateController.swift`: the **Check for Updates** menu item ([build-and-run.md → In-app updates](./build-and-run.md#in-app-updates--sparkle-over-the-release-feed)).
- `frontend/macos/Sources/JarvisApp/Viewer/ActivityViewer.swift`: the Activity window and its **Evaluate** flow ([build-and-run.md → The live activity viewer](./build-and-run.md#the-live-activity-viewer)).
- `server/Sources/EvalPrep/main.swift` + `scripts/eval-session.sh`: the terminal entry point for the same evaluator.
- `Package.swift` + `server/Sources/CJarvisAEC/` + `server/Sources/CJarvisAECHeader/` + `scripts/aec/` + `scripts/build-aec.sh`: the hosted universal WebRTC AEC3 dependency and its maintainer build recipe ([build-and-run.md](./build-and-run.md#architectures-and-audio-dependency)).
- `server/Sources/JarvisSession/Resources/SileroVAD.mlmodelc`: the Silero VAD model, rebuilt by `scripts/build-vad.sh`.
- `scripts/run-capture-privacy-tests.sh`: the signed-app capture check ([overlay-invisibility.md](./overlay-invisibility.md)).
- `scripts/run-settings-tests.sh`: signed-app General page, preference persistence, and session storage checks with synthetic traffic ([settings-window.md](./settings-window.md#general)).
- `scripts/test-proxy-privacy.sh`: the bundled-helper egress check ([build-and-run.md](./build-and-run.md)).
- `scripts/build-app.sh` + `scripts/lib/cliproxyapi.sh`: the local `Jarvis Dev.app` build and the pinned subscription helper both app builds bundle ([build-and-run.md](./build-and-run.md)).
- `.github/workflows/` + `scripts/package-app.sh`: CI, agent automation, and the signed, notarized release pipeline ([build-and-run.md → Distribution](./build-and-run.md#distribution--signed-notarized-releases-from-ci), [sandbox.md → Repository automation](./sandbox.md#repository-automation)).
- `AGENTS.md` + `.github/workflows/sync-shared-rules.yml`: agent guidance whose shared-rules block syncs weekly from `JINGBANZ/rules`.

## Not yet built

- **The macOS app on the server's routes.** It links the server's libraries directly. The order of work is in
  [`server/PLAN.md`](../server/PLAN.md).
- **A Windows app.** Open to contributors; see
  [CONTRIBUTING.md](../CONTRIBUTING.md#adding-an-app-for-another-system).
- **Neural double-talk canceller** (DTLN / Muesli-style on the same aligned streams) — the escalation if AEC3 over-attenuates the user under loud far audio in practice.
- **Gemini Live session resumption** (`sessionResumptionUpdate`) — `GeminiLiveTranscriber` drains and
  rotates ahead of the ~10-minute `goAway` close ([architecture.md → Resilience](./architecture.md#resilience)),
  which recovers the common case, but a single utterance long enough to still be in progress exactly
  when the bounded grace period elapses can still be split across the rotation. Google's own session
  resumption is the complete fix; adopting it is deliberately left as a follow-up rather than bundled
  into the drain.
