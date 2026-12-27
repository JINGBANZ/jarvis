# Transcription Benchmark

> The explicit signed-app regression harness for Jarvis's transcription paths. It plays fixed
> synthetic speech through Jarvis's own process, measures what happened, and writes a repeatable
> result without opening the microphone or changing the Mac's network connectivity.

## Purpose and Boundary

The benchmark answers a narrow question: **given known audio, does each production transcription
path receive it continuously and return the expected result with a healthy lifecycle?** It uses the
real signed `Jarvis Dev.app`, process-scoped system-audio capture, provider sessions, reconnect code,
and replay buffer. It does not start a coaching session or evaluate what the coach did. Its sibling,
the [live e2e mode](./live-e2e-tests.md), runs whole coaching sessions from synthesized speech and
asserts on what the coach did.

The runner and scorer have different jobs:

```text
fixed synthetic speech
        │
        ▼
hidden signed Jarvis Dev.app ─ lifecycle + capture observations ─► deterministic scorer
        │                                                           │
        └──────── real transcription provider path ─────────────────┘
                                                                    ▼
                                                               summary.json
```

The app-side runner is the experiment. The Foundation-only scorer is the referee: it receives the
known phrase, ordered lifecycle events, timestamps, and content-free capture counters, then always
produces the same result for the same input. Keeping that calculation in
[`server/Sources/JarvisCore/Benchmark/`](../server/Sources/JarvisCore/Benchmark/) makes it unit-testable without
macOS permissions, audio hardware, or a provider connection. Capture, playback, and provider wiring
stay in [`frontend/macos/Sources/JarvisApp/Benchmark/`](../frontend/macos/Sources/JarvisApp/Benchmark/).

This is separate from session auditing:

| | Transcription benchmark | Session audit and evaluation |
|---|---|---|
| Question | Does known synthetic audio survive and transcribe correctly? | What happened during a real coaching session, and why? |
| Input | Fixed non-user audio and benchmark lifecycle events | User-visible Activity, coaching-attempt provenance, provider traffic, and screenshots |
| Invocation | Explicit developer command | Normal session persistence plus an explicit completed-session evaluation |
| Output location | `.jarvis/transcription-benchmarks/<run>/` | The matching build-specific session directory; see [history isolation](./build-and-run.md#the-live-activity-viewer) |
| Code ownership | `JarvisCore/Benchmark` and `JarvisApp/Benchmark` | `JarvisCore/Diagnostics`, the coach/provider observer seams, and the app session lifecycle |

The benchmark uses the shared evidence transport for its diagnostics: the runner opens one
`FileSessionAudit` handle in its run directory and closes it on success or failure. Scoring remains
benchmark-owned and does not participate in coaching or completed-session evaluation.

## Isolation From Normal Use

The normal app constructs transcription sessions without benchmark instrumentation. Its
[`TranscriptionSession`](../server/Sources/JarvisCore/Transcription/TranscriptionSession.swift) contract and
`AppDelegate` and `SessionComposition` wiring expose no benchmark callback or transport-fault capability. Only
[`TranscriptionBenchmarkRunner`](../frontend/macos/Sources/JarvisApp/Benchmark/TranscriptionBenchmarkRunner.swift)
supplies the optional
[`TranscriptionBenchmarkInstrumentation`](../server/Sources/JarvisCore/Benchmark/TranscriptionBenchmarkInstrumentation.swift)
bundle.

When that bundle is absent:

- provider adapters do not construct or record benchmark events;
- no benchmark recorder, scorer, artifact writer, or session-audit integration exists;
- Realtime uses its direct production reconnect schedule, with no fault hold or polling; and
- Apple Speech keeps its normal finalized-result and continuity behavior.

The small optional probe points remain inside the provider adapters because readiness, endpoint,
commit, provider-final, reconciled-final, and replay evidence exists only at those private production
boundaries. The injected observer follows the same absence-means-disabled shape as the session-audit
ports, but it is a separate benchmark-owned contract. The reconnect controller likewise exists only
for an explicit reconnect run and owns the hold outside `WebSocketConnection`'s normal state.

## Running It

The launcher builds the signed app and opens a hidden benchmark mode so macOS attributes System Audio
Recording permission to the stable app identity. It is not a separate SwiftPM executable because the
experiment must exercise the same signed app, TCC identity, capture edge, and transcription
composition used in production.

| Mode | Command | Use it for |
|---|---|---|
| Standard matrix | `./scripts/transcription-benchmark.sh standard` | Compare every selectable transcription path over the fixed English, Mandarin, and bilingual fixtures. |
| Standard matrix with more repetitions | `./scripts/transcription-benchmark.sh standard --repetitions N` | Gather a larger sample; `N` must preserve the source-owned minimum. |
| Selected standard arms | `./scripts/transcription-benchmark.sh standard --filter TEXT` | Check one path quickly, such as one model's spoken-start offset; only arms whose id contains `TEXT` run. Combines with `--repetitions`. |
| Language guidance | `./scripts/transcription-benchmark.sh languages [--filter TEXT]` | Compare automatic recognition and English/Mandarin guidance on identical speech, short acknowledgements, silence, and noise. |
| Scoped reconnect | `./scripts/transcription-benchmark.sh reconnect` | Verify OpenAI reconnect, buffering, replay, final ordering, and provider identity. |
| Two-turn session | `./scripts/transcription-benchmark.sh turns` | Verify that a session which already finalized one utterance still transcribes the next one. |

Every mode is an explicit developer operation. They never run as part of `swift build`,
`./scripts/run-tests.sh`, or the normal GitHub Actions gate. The live runner needs macOS TCC access;
OpenAI and Gemini arms make real provider requests, and Apple Speech may need to prepare its selected locale
model. The deterministic scorer and its edge cases still run automatically as unit tests in the
normal gate.

Run the standard matrix after changing transcription model configuration, capture delivery,
endpoint/commit/final handling, benchmark scoring, or the default transcription choice. Run reconnect
after changing WebSocket failure handling, generations, the recovery buffer, replay, or final
reconciliation. Run turns after changing how a path finalizes an utterance, including analyzer
finalization, commit boundaries, or turn detection. Run the relevant mode before merging or releasing
a transcription-sensitive change; ordinary UI, overlay, or coaching-only changes do not need it.

## Standard Matrix

Standard mode synthesizes each fixed non-user phrase once per run and replays the same bytes for every
repetition of that phrase. The summary records the fixture hash so repetitions cannot silently use
different input. The process tap includes only Jarvis's synthetic playback process, so unrelated
desktop audio is outside the capture and the microphone is never opened.

The matrix in
[`TranscriptionBenchmark.standardArms`](../server/Sources/JarvisCore/Benchmark/TranscriptionBenchmark.swift)
covers every remote target from `TranscriptionTarget.remoteTargets`, including OpenAI and Gemini,
with the matching language profile, plus Apple Speech with one locale at a time. Capture converts
into each target's declared wire sample rate rather than assuming one provider's rate. Standard mode requires every selected arm to finish every requested
repetition with continuous capture. Transcript quality and lifecycle measurements remain visible in
the summary rather than being hidden behind one universal accuracy threshold, which would make
provider comparisons less informative.

Without `--filter`, every arm is selected. A filtered run judges only the arms it ran and records its
filter in `summary.json`, so a partial matrix is never read as the whole one. A filter that matches
no arm is rejected before any audio plays, and a run in which no selected arm could run fails
acceptance, because either would otherwise pass with nothing measured.

## Language Guidance Comparison

Language mode reuses the same generated fixture bytes across automatic and English/Mandarin
selections on every remote target. The fixed inputs include English, Mandarin, a technical sentence
that switches language, short acknowledgements in both languages, silence, and deterministic low-level
noise. One fixture hash identifies the input across models and selections. Apple keeps its single-locale
contract and remains in the standard and turns matrices; a bilingual language-list comparison would
misrepresent that capability.

Each repetition records its provider's setup confirmation, reported usage, normalized character error
rate for speech, final latency, missing finals, and unexpected-script character count. The script
count is a fixture-specific diagnostic for alphabetic characters outside Latin and Han; it never
filters production speech or prevents a brain request. Non-speech controls retain any returned text
and do not treat an empty transcript as missing speech. Reported usage is optional and preserves the
provider's units; absent usage is not a zero-cost claim.

OpenAI readiness verifies returned effective model and language/context settings. Gemini records
setup acknowledgement because its response does not echo effective settings; Apple records local
preparation. Recognition quality remains a separate measurement from configuration acceptance.
Future remote targets enter these matrices through the shared target catalog and must declare their
language capability and confirmation kind before the exhaustive switches compile.

## Two-Turn Session Regression

Every real session speaks many times over one connection, and a path that finalizes an utterance can
damage what it hears next: the same analyzer, socket, or commit boundary carries both turns. The
standard matrix cannot see that, because each repetition opens a fresh session, speaks once, and
stops. Turns mode closes the gap by speaking twice on one connection.

Each arm in
[`TranscriptionBenchmark.turnArms`](../server/Sources/JarvisCore/Benchmark/TranscriptionBenchmark.swift)
runs English and bilingual sessions on every remote target, plus an English session on Apple
Speech in `en_US`. Each session plays two different phrases separated by the same endpoint silence
the standard matrix uses. The mode waits for each turn's finalized stream to settle before the next turn
speaks, so a final belongs to whichever turn was speaking when it arrived. Attribution is therefore
by observation time rather than by matching text, which is what makes answering the second turn with
the first turn's transcript a miss instead of a match.

Apple's arm uses two English phrases because it analyzes one locale per session. Remote bilingual
arms exercise a language switch after the first utterance has finalized. An arm passes
when each turn's own finals match its phrase within the shared maximum character error rate, capture
stayed continuous, and no reconnect intervened. This mode keeps an accuracy bound where the standard
matrix deliberately has none, because a turn that returns a fragment of its phrase is the failure
being measured rather than a provider-quality difference. Per-turn transcripts, error rates, and
final latency stay in `summary.json`, so a partial loss is visible rather than reduced to a verdict.

A script that only plays audio and saves whatever transcript arrives is a demo, not a benchmark. A
benchmark needs a consistent way to compare the observed result with the known input and to separate
provider quality from harness or reconnect failures.

| Signal | Simple question it answers | Regression it exposes |
|---|---|---|
| Readiness latency | How long after `connect()` was the session actually usable? | Slow or missing provider setup |
| Endpoint or commit latency | How long after speech ended did the server detect the endpoint, or Jarvis send the client-owned commit? | Turn-detection or local-commit delay |
| Final latency | How long after speech ended did the accepted final arrive? | End-to-end finalization delay |
| Spoken-start offset | Where did the provider place the start of speech relative to playback, and how much does that move between repetitions? | Timing jitter beyond the [start-time margin](./architecture.md#the-turn) that orders pending speech against finalized lines |
| Transcript quality and heard order | How close was the final text to the known phrase, and did fragments remain in spoken order? | Recognition errors or reordered delivery |
| Missing, duplicate, revised, or unavailable finals | Did Jarvis lose a final, deliver one twice, observe changing text for one provider item, or reach a final state without recoverable text? | Lifecycle reconciliation bugs that a plausible-looking transcript can hide |
| Capture continuity | Were captured chunk sequence numbers continuous and did they contain samples? | Audio lost before it reached the provider path |
| Replay eviction | Did the bounded recovery tail discard audio needed after interruption? | Reconnect data loss even when the replacement socket becomes ready |

The spoken-start offset carries a constant bias per path, from the fixture's lead-in silence and,
on OpenAI's server-VAD path, `audio_start_ms` including the session's prefix padding. Only its spread
across repetitions is jitter.

These are measurements of the controlled experiment, not an audit of a user session. For example,
suppose the expected fixture is “alpha beta.” A provider could return “alpha beta” once and look
correct, while Jarvis also received the same finalized item twice. Text accuracy alone would say the
run was good; duplicate scoring reveals the lifecycle regression. Likewise, a wrong transcript with
continuous capture points toward recognition quality, while a capture sequence gap shows the input
path itself was incomplete and the provider comparison is not trustworthy.

The scoring contract lives in
[`TranscriptionBenchmark.evaluate`](../server/Sources/JarvisCore/Benchmark/TranscriptionBenchmark+Evaluation.swift)
and the machine-readable result types live in
[`TranscriptionBenchmark+Report.swift`](../server/Sources/JarvisCore/Benchmark/TranscriptionBenchmark+Report.swift).
The wiki explains what the signals mean; source remains authoritative for exact fields and acceptance
conditions.

## Scoped Reconnect Regression

Reconnect mode closes only Jarvis's active transcription WebSocket through the production
transport-failure path, then holds the replacement connection while two ordered synthetic phrases
fill the real recovery buffer. Releasing the hold exercises the normal replacement generation and
audio replay.

The mode passes a model only when one replacement generation returns both phrases exactly once and in
order, buffered chunks were actually replayed, capture stayed continuous, no required chunks were
evicted, and the configured provider/model did not change. Host Wi-Fi, Ethernet, VPNs, and other
processes remain online throughout. This is therefore an end-to-end regression of Jarvis's reconnect
and replay behavior, not a test of macOS network-outage detection.

## Artifacts, Privacy, and Interpretation

Each run writes owner-only `summary.json`, `jarvis-debug.log`, progress state, and any typed failure
under `.jarvis/transcription-benchmarks/<run>/`. The run store retains only the bounded number owned by
[`TranscriptionBenchmark.retainedRunCount`](../server/Sources/JarvisCore/Benchmark/TranscriptionBenchmark.swift).
Generated fixture audio lives temporarily inside that run directory and is removed at exit. Captured
PCM is never persisted. A fixture-cleanup failure is a run failure and prevents the launcher from
publishing a success marker.

The command exits nonzero when a platform-supported arm is unavailable or incomplete, capture
continuity fails, a turn goes unrecognized, or the strict reconnect acceptance criteria fail. On
macOS 15–25, Apple Speech arms remain visible in `summary.json` as unavailable because that
provider requires macOS 26, but they do not fail the runnable matrix unless a filter selected nothing
else. Inspect the summary to distinguish provider recognition/finalization
behavior from capture or replay failure. A run's results belong in the pull request that ran it, not
on this operating-contract page.
