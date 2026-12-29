# Live E2E Tests and Evaluations

> One command owns coaching replay evaluations and signed-app interview scenarios. Replay isolates
> intervention quality from audio recognition; signed-app scenarios retain capture, transcription,
> app composition, and session-evidence checks. This page holds the boundaries and case index.

## What the run is and is not

For spoken scenarios, `./scripts/run-live-tests.sh` launches `Jarvis Dev.app` once per scenario in an explicit live e2e
mode. Interviewer and candidate lines are synthesized at run time and fed as audio into the
scenario-selected real transcription provider. The real coach uses only the Codex subscription by
default, loads skills and tools on demand, views a fixture screenshot when it asks for the screen, delivers to the real Overlay Box,
and writes a normal session directory. A provider option selects another coaching target or enables
the scenario files' explicit switches between Claude Code, OpenAI, Codex, and Gemini. A test target
then reads that directory and records one result per case ID.

Explicit REF01–REF07 selectors delegate to the signed deterministic References harness described in
[build-and-run.md](./build-and-run.md#references-helper-packaging-and-integration-checks). Those cases
use scripted brain replies with the production tool handlers and packaged helper; they call no
provider, capture no audio or screen, and need none of the provider/TCC prerequisites below. They
are separate from the spoken scenarios and excluded from `all`.

The mode is a sibling of the [transcription benchmark](./transcription-benchmark.md) and follows its
conventions: `--live-e2e` in `frontend/macos/Sources/JarvisApp/App/main.swift` selects `LiveE2EAppDelegate`
(`frontend/macos/Sources/JarvisApp/Testing/`), a hidden `.prohibited` process like the benchmark's. It is an app
mode because the run has to exercise the signed app's TCC identity, capture edge, and composition.
The native adapters therefore live inside the app executable. Shared scenario definitions live in
the ordinary `JarvisScenarioHarness` library under `Tests/Support/`; their directory does not make
them a Swift test target. The debug app and both harness test targets import that library.

The mode exists only in debug builds. `liveE2ESettings` in `Package.swift` defines `JARVIS_LIVE_E2E`
for the scenario harness and app. The shared harness, native app adapters, and `main.swift`
switch compile only under it; `scripts/check-audio-capture-config.sh` enforces that. The run builds the
debug app, and the Gate's debug build keeps the code compiling, while the release app that
`scripts/package-app.sh` builds contains none of it. The launch additionally requires the development
bundle, so a debug build without that identity still refuses a scenario.

`LiveE2ERunner` hosts the brain composition and drives one scenario through `SessionComposition`,
the object a production Start uses ([architecture.md → Components](./architecture.md#3-components)).
Two ports are substituted: the audio source, `FixtureAudioSource` in place of
`AggregateEchoCapture`, and the screen capture, `FixtureScreenCapture` in place of
`WindowScopedScreenCapture`. Direct fixture delivery bypasses device capture, echo cancellation,
and local voice-activity inference; clip boundaries supply speech-activity events.
The composition also takes an optional attempt-auditing factory;
production records straight into the session evidence, and the runner wraps it to watch attempts
start and finish. The Foundation-only scenario model, launch options, and audio timeline live in
`Tests/Support/ScenarioHarness/Scenarios/`.

The opt-in cache scenario also supplies a synthetic skill catalog, a compaction threshold that keeps
its measured window intact, and a budgeted provider sender through defaulted composition ports.
Scenario H supplies its optional compaction threshold through the same configuration port.
Other scenarios retain the production catalog, configuration, and sender. The budgeted sender
forwards the native encoded request, refuses redirects, and cancels its byte producer when the
consumer ends.

The run is not:

- **Part of the Gate or CI.** It reaches real providers and needs TCC grants and signed-in
  subscriptions. The
  Gate compiles the `JarvisLiveTests` target but never runs it
  ([build-and-run.md → Toolchain](./build-and-run.md#toolchain)). Unit targets never reach a
  provider. Scenario and evaluation provider entry points live under `Tests/JarvisLiveTests/`
  and invoke the shared harness; offline harness tests inject synthetic adapters. Their live
  execution stays explicit through the existing command. The external installed-app readiness
  runner has a separate [ownership boundary](#external-installed-app-readiness).
- **A timing test.** Press-to-tip and question-to-tip times are printed as `time` lines and never
  asserted, because provider latency varies between runs. Scenarios A and B also print a `tokens`
  line per provider with its coach calls and their input, cache-read, cache-write, and output
  totals, so a prompt change shows its token cost from one run to the next. They are never
  asserted in these ordinary scenarios, and never summed across providers because OpenAI's input count includes cached input
  and Anthropic's excludes cache reads and writes. Totals cover the calls that reported usage, and the line counts the calls that did
  not, such as a timed-out request, rather than reading them as zero.
- **A transcription accuracy comparison.** The benchmark owns isolated recognition comparisons and
  reconnect. Scenario L verifies that bilingual speech from both speakers reaches real coaching on
  every remote transcription target.
- **A UI test.** Nothing asserts on Settings, the menu, or overlay rendering. Overlay rendering has Gate coverage; capture protection needs the separate
  [validation layers](./overlay-invisibility.md#validation-layers), including signed-app and receiving-app checks.
- **A way to force rare paths.** A real model cannot be made to hit the response cap, load inside a
  failed attempt or call an unknown name on purpose, and the recovery cooldown
  and ceiling need a clock the run does not control. Those stay in scripted-brain tests in the Gate.
  So does a failed coaching cycle that keeps listening: the subscription path has no temporary fault
  a scenario can inject and then lift, since a stopped helper restarts by itself and a bad
  credential is permanent, which ends a lone target's session instead of leaving a cycle to recover.
  Scenario H lowers only the debug scenario's history threshold to exercise ordinary compaction
  with real transcription and summarizer output. Invalid, unfinished, stale, and cancelled summaries
  remain scripted-brain cases.

## Code ownership

Test code is placed by responsibility and by which executable must run it. A directory under
`Tests/Support/` can be an ordinary Swift library: `Package.swift` declares its source path.
Product modules expose the interfaces exercised by the harness and do not import the harness.

| Owner | Responsibility |
| --- | --- |
| `server/Sources/JarvisEvaluation/` | Product analysis of recorded sessions, shared by Activity's Evaluate flow and `EvalPrep`. |
| `Tests/Support/ScenarioHarness/` (`JarvisScenarioHarness`) | Shared scenario definitions and validation, transcript replay, grading, reports, and suite execution. |
| `server/Tests/Support/ProcessOwnership/` (`JarvisTestProcesses`) | Debug-only tracked process launch and ownership reporting, depending only on `JarvisProcess`. |
| `Tests/Support/TestDisplay/` (`JarvisTestDisplay`) | Debug-only display discovery, window placement, containment, and refusal, shared by overlay tests and signed-app composition. |
| `Tests/Support/TestHost/` (`JarvisTestHost`) | Test-bundle load-time host registration before discovery, linked into every test product. |
| `frontend/macos/Sources/JarvisApp/Testing/` | Debug-only signed-app adapters and explicit native harness modes requiring app composition or macOS frameworks. |
| `Tests/JarvisScenarioHarnessTests/` | Offline verification of the shared harness; included in the Gate with synthetic dependencies. |
| `Tests/JarvisLiveTests/` | Real-provider and signed-app test entry points, the suite catalog, scenarios, and fixtures; excluded from Gate execution. |
| `Tests/ReleaseReadiness/` | External XCTest UI runner, native permission-form automation, virtual-device selection, and synthetic system playback for the installed production app. It imports no Jarvis product module and is not linked into the shipped app. |

`EvaluationSuiteRunner` in
[`Execution/`](../Tests/Support/ScenarioHarness/Execution/EvaluationSuiteRunner.swift) owns provider
configuration, credentials, fixed repetitions, calibration, audit closure, and report publication.
The caller injects a process launcher, a synthetic screen, and a signed-app adapter; it receives
reports and applies test assertions. Native launch and legacy Scenario A checks stay in the live
adapter. Shared execution code does not import the Testing framework.

The scenario harness depends on product interfaces and receives its process launcher explicitly.
Product Core, provider, capture, evaluation, process, and overlay libraries cannot depend directly or
transitively on test-support modules. Overlay rendering accepts a panel factory; debug executable
composition and overlay fixtures supply the constrained test panel. The process-ownership module
remains independent of coaching
so native helpers and other test executables can use it without importing model execution.
[`check-process-launching.py`](../scripts/check-process-launching.py) enforces these dependency and
source-placement rules; its negative fixtures run in the Gate. The debug compilation guard keeps
scenario machinery and ownership reporting out of release execution.

An ordinary new eval adds scenarios and a manifest entry under
[`Scenarios/`](../Tests/JarvisLiveTests/Scenarios), using an existing executor and acceptance contract.
A new execution mode or grading contract extends the shared harness with focused offline checks;
it does not create a parallel script, provider lifecycle, or product-side test utility.
Keep expectations and grading goals separate from model input. Changes to ownership update this
page, the affected package declarations, and their guards together. Existing product unit tests
remain beside the product target they verify.

The transcription benchmark retains its own capture instrumentation and scoring contract described
in [transcription-benchmark.md](./transcription-benchmark.md). It is not an alternate entry point for
coaching regression suites.

### External installed-app readiness

The external `ReleaseReadiness` target is an Xcode UI-test boundary because it drives the ordinary
installed app through Accessibility and native consent controls. It launches the signed app outside
the checkout, without a product diagnostic mode, injected transcript, or product-module import.
[`probe-release-ui.py`](../scripts/probe-release-ui.py) owns the hosted command and exact app/test-runner
process cleanup. It mounts the verified disk image for each install and detaches it before app launch.
Fresh installation and retained-profile upgrade start on separate disposable runners so macOS sees
only one Jarvis version during each onboarding. The upgrade runner performs normal onboarding and
creates a used profile with the predecessor, then installs the candidate at the same path with the
predecessor's profile and permission grants intact.

[`ReleaseAudioDevices`](../Tests/ReleaseReadiness/ReleaseAudioDevices.swift) selects BlackHole 16-channel
input for silent microphone frames, preserves the hosted Mac's existing output, verifies those
defaults, and restores them at teardown. The existing output keeps system playback working under
hosted UI automation. The Python driver plays a fixed synthetic question generated with the
built-in speech tool when XCTest requests it; playback does not run inside the UI-test process.
Audio stays owner-only under the run's workspace-local `.jarvis/` directory.
The app receives it through its ordinary system-audio capture path.

[`ReleaseReadinessTests+Journey.swift`](../Tests/ReleaseReadiness/ReleaseReadinessTests+Journey.swift)
owns the basic working-app contract: all five bundled skills, native permissions,
and normal Settings selection of GPT Transcribe and GPT-4o Transcribe. It leaves the app's coaching
mode unchanged. Each candidate configuration
must reach the exact full-active status, produce a fresh finalized system transcript, and deliver a
fresh nonempty hint after the ordinary Hint shortcut. Stop/restart requires fresh session evidence;
upgrade preserves the predecessor's used profile and credentials. Client-commit startup constructs
both local turn detectors, so missing bundled models fail on the normal Start path. These checks do
not establish spoken-microphone recognition, acoustic echo suppression, route isolation, automatic
intervention policy, or hint usefulness. Component tests, capture integration checks, transcription
benchmarks, and coaching evals own those separate contracts.

The hosted journey needs a dedicated provider key written by trusted setup to the app's normal
owner-only secrets file; UI automation does not type it. Only allowlisted scalar receipts are uploaded.
Private XCTest results, UI logs, session content, screenshots, and synthetic audio stay on the disposable
runner. Permission-form automation uses a temporary owned administrator account on that runner;
[`prepare-release-ui-account.py`](../scripts/prepare-release-ui-account.py) owns its creation and cleanup.

The setup matrix requires Apple silicon on macOS 15 and 26, and Intel on macOS 15. Intel macOS 26
retains ordinary source-Gate coverage; installed-app readiness has no Intel macOS 26 coverage. The
product minimum is macOS 15. Setup-only probe receipts cannot authorize release publication.
The display-free probe and promotion regressions run in the ordinary Gate; the expensive
installed-app journey runs for release PRs. The
[`release-ready.yml`](../.github/workflows/release-ready.yml) worker owns required fresh-candidate
and retained-profile upgrade validation before merge, and
[`release.yml`](../.github/workflows/release.yml) promotes its accepted artifacts after merge.

## Evaluation suites

`./scripts/run-live-tests.sh --list` discovers suites and cases from
`Tests/JarvisLiveTests/Scenarios/evaluation-suites.json`. The same manifest selects the executor,
input catalog, and acceptance contract. Existing positional scenario selectors and their flags
continue to select the signed-app checks below.

```sh
./scripts/run-live-tests.sh --suite coaching/intervention --provider openai --repeat 3
./scripts/run-live-tests.sh --suite app/coaching --provider codex-subscription --repeat 2
```

The coaching replay adapter injects synthetic Mandarin and English transcript events at the
transcriber-to-`CoachDriver` boundary. It uses the production context builder, tools, provider
adapters, and model; a recording overlay retains every visible streamed snapshot, including
provisional replies subsequently withdrawn. One streamed reply counts once. The catalog contains
24 isolated decisions and eight sequential episodes, with 47 graded decisions including the queued follow-up. Later turns retain actual generated
hints and silence decisions in production history. The delayed English and Mandarin stories each
contain four rounds: help, silence on a late covered need, help on a new error, and silence during
correct reconstruction. Contrast stories require immediate help for an uncovered late need and an
error immediately after a narrower hint. Rounds are conversation turns; repetitions rerun the fixed catalog.
Most candidate lines address the interviewer naturally and do not ask Jarvis about its hint.
Direct-request contrasts explicitly address Jarvis. Hidden expectations and grading goals go only
to the independent judge.

The Foundation replay engine lives in `Tests/Support/ScenarioHarness/Suites/`; its screen port is
injected. The live adapter supplies a neutral synthetic viewport and explicit synthetic screen text.
Only successful normal `capture_screen` observations become judge evidence. A synchronized virtual
session clock controls spoken/arrival chronology. A request-boundary milestone holds the first
provider request while in-flight speech queues a real pending trigger; the follow-up has its own
expectation and result. Provider wall time is recorded separately and is never a cooldown criterion.
Each decision has a bounded wall deadline. Invalid chronology, speakers, duplicate IDs, or unresolved
speech state are rejected before provider work. Every synthetic transcript event declares measured
start/end times, both no later than its arrival; hidden grading goals never enter coach context.

Replay uses the normal test-command admission and tracked process launcher, but its manifest executor
classification does not create or require a test display, signed app, TCC grants, audio, or ASR.
Subscription targets provision the same pinned, privacy-patched helper used by app builds and use
saved sign-ins. API targets use the owner-only secret store with the normal environment fallback.
Replay uses `LiveE2EScenario.target(for:modelID:)`, the same default as signed scenarios and CACHE.
Provider and model defaults live in the shared
[`test-providers.json`](../Tests/Support/ScenarioHarness/Resources/test-providers.json) resource.
Scenario target selection, replay judge selection, and the shell runner read that configuration.
The runner provisions the subscription helper when either effective provider needs it, including
an API coach paired with a subscription judge.
`JARVIS_EVALUATION_MODEL` and `JARVIS_EVALUATION_EFFORT` override the replay coach;
`JARVIS_EVALUATION_JUDGE_PROVIDER`, `JARVIS_EVALUATION_JUDGE_MODEL`, and
`JARVIS_EVALUATION_JUDGE_EFFORT` select the independent judge. A provider override without a model
uses that provider's configured judge model, falling back to its configured coaching model.
The judge runs at low effort by default in a separate invocation with no coaching
conversation state. Its model ID must differ from the coach's. Unknown
provider/effort values fail before calls. Provider-native effort floors still apply.

The versioned `intervention-v1` acceptance contract requires every decision to pass:
required silence exposes no reply; required help supplies grounded, useful, proportionate,
nonredundant guidance; either-acceptable permits silence or guidance meeting that same standard.
A sequence succeeds only when all its decisions pass. Reports separate unwanted interventions,
helpful fulfillment, redundancy, and sequence success. Unwanted and redundant intervention metrics
count affected decisions; per-attempt evidence retains every exposed reply. Reply counts and elapsed times are diagnostics.
There are no tuned aggregate percentages or fixed silence/cooldown thresholds. Provider failures,
incomplete responses, uncertain/malformed judge verdicts, timeouts, calibration mismatches, and
incomplete wire audits prevent a passing report. Production retries remain visible and do not erase
a failed attempt.

Each fixed repetition writes `evaluation.json` and `evaluation.md` under an owner-only
`.jarvis/live-e2e/.../repeat-N/` directory. JSON includes explicit per-case status, metrics, run-level
errors, model/provider/effort settings, source revision and content fingerprint, fixture fingerprint,
and rubric version. `catalog.json` preserves inputs; separate `coach-wire/` and `judge-wire/` audit
folders preserve exact requests, outputs, failures, and available usage. Episode identity and attempt
wall bounds disambiguate repeated production attempt numbers when joining wire records. Partial
reports remain unsealed until audit closure. No run is retried until green, and every requested
repetition is retained.

`JARVIS_EVALUATION_CALIBRATE_JUDGE=1` also evaluates the checked-in `judge-calibration.json` examples
and records verdicts before the replay. A mismatch skips that repetition's coach requests and seals
a failed report with zero graded decisions and explicit calibration errors. These are
developer-authored positive, incorrect, redundant,
uncertain, and overwhelming-guidance contracts; independent human calibration remains outstanding.
Deterministic Gate tests verify verdict handling, exported results, production-loop replay,
pending-trigger/history behavior, rubric isolation, and streamed withdrawal accounting. Those tests
establish framework correctness; they do not establish a real-model behavioral pass.

`app/coaching` runs the existing Scenario A launcher and checks, with its existing audio, ASR,
app, helper teardown, and evidence mechanics. Its `signed-app-A-v1` contract requires a finished
scenario and nonempty passing assertions. The adapter publishes the same report format with the
original per-check results. Each repetition keeps raw app evidence in the direct scenario child
`<run>/A-repeat-N/` and its report in `<run>/repeat-N/`; the report links the evidence directory.
This preserves the app's exactly-two-level output boundary. The launcher validates app options
before spawning, and suite repetitions continue independently of the legacy stop-after-failure marker.
Its prerequisites are the
ones below. Structural app checks do not substitute for semantic intervention grading.

## Prerequisites and standing conditions

The toolchain is the one [build-and-run.md → Toolchain](./build-and-run.md#toolchain) describes.
Local runs require the [test-command ownership acceptance prerequisites](./test-command-ownership.md#acceptance-and-recovery).
Set up once per machine:

- **Microphone, System Audio Recording, and Screen Recording**, granted to the development identity.
  The grants survive rebuilds because `build-app.sh` signs with a stable identity
  ([build-and-run.md → Packaging & signing](./build-and-run.md#packaging--signing--why-permission-grants-persist)).
  Screen Recording is part of the readiness a Start checks, though no scenario shoots the screen.
  Nothing needs Accessibility or Automation: the runner requests shortcuts through the composition.
- **An OpenAI key** saved in Settings, which writes the owner-only secrets file. OpenAI
  transcription uses that key; the invalid-key fixture supplies its own deliberately invalid key.
  `OPENAI_API_KEY` does not serve the run: the app is launched through `open`, and LaunchServices
  does not pass the shell's environment.
- **A Gemini key** saved in Settings for Scenario L's Gemini transcription target.
- **Codex**, signed in from Settings → Connections for the default run. Selecting another coaching
  provider requires its saved API key or subscription sign-in. Preflight checks the effective scenario's
  primary brain, fallbacks, explicit brain switches, and transcription key before launch. Single-provider
  runs require only that brain and the transcription key; `--provider scenario` requires the original
  scenario targets, including a Gemini key for B. These requirements are derived by
  `LiveE2EScenario+Prerequisites.swift` and covered in the Gate.
- **The `codex` CLI**, installed and signed in, for `--evaluate` only. `EVAL_AGENT=claude` selects
  the installed, signed-in `claude` CLI instead. These evaluator CLIs are separate from subscription
  coaching, which the bundled helper serves.

During a run:

- **The Mac stays usable.** Scenarios use fixture screenshots. The Overlay Box renders on the
  [automatic test display](./build-and-run.md#automatic-test-display), keeping it off the developer's
  working screens without additional setup.
- **Scenario R hears the room.** It records the real microphone and system audio for the few seconds
  from Start to coaching ready, so keep calls and media off while it runs.
- **No other Jarvis Dev.app runs.** Two instances would contend for the capture device and the session
  base, so the script refuses to start beside one.

## Running it

```sh
./scripts/run-live-tests.sh [A|B|C|D|H|L|P|R|F01|F02|CACHE|all] [--provider <selection>] [--evaluate] [--keep-going]
./scripts/run-live-tests.sh REF01
```

The second form accepts any selector from REF01 through REF07 and delegates to
`./scripts/run-reference-tests.sh` with that selector. Provider and evaluation options apply to
spoken scenarios; use the [References harness](./build-and-run.md#references-helper-packaging-and-integration-checks)
directly for its full suite or Quit-only check.

The script acquires whole-command ownership before preflight and refuses a proven running
Jarvis Dev.app without signalling it. Its external supervisor owns the keep-awake process while it
builds with `./scripts/build-app.sh debug`, creates the run directory, and runs the `JarvisLiveTests` target
filtered to the chosen scenarios. `F01` selects both F01 scenario files. Each test launches the app
with its scenario, waits for the app to exit, and asserts on the session folder.
`Tests/JarvisLiveTests/LiveE2ELauncher.swift` holds the preflight and the launch.
`CACHE` is opt-in and excluded from `all`; run it after changing context composition, history replay,
provider encoding, or cache accounting. It uses Codex by default; an explicit `--provider openai`
selects the OpenAI API. Both use the shared live-test default described in
[How a scenario runs](#how-a-scenario-runs). CACHE uses one target with no fallback; other provider
selections are rejected before launch.

- `--provider` selects `codex-subscription` (the default), `claude-subscription`, `openai`, or
  `gemini` for all coaching. The launcher removes scenario fallbacks and brain-switch steps, then
  writes the effective `scenario.json` before launch; preflight, the app, and the checker all use
  that configuration. `--provider scenario` preserves each scenario file's route and switches.
  For example, `./scripts/run-live-tests.sh C --provider claude-subscription` runs C on Claude Code,
  while `./scripts/run-live-tests.sh B --provider scenario` exercises the Gemini switch.
- `--keep-going` runs every chosen scenario. Without it the run stops after the first scenario that
  writes a `fail` line, since later scenarios spend model calls and a failure deserves a look first.
- `--evaluate` runs [`scripts/eval-session.sh`](../scripts/eval-session.sh) on Scenario A's session
  with Codex by default and adds a G09 line. `EVAL_AGENT=claude` overrides the evaluator independently
  of `--provider`. Evaluation is off by default because it is an agentic run of its own.

Default coaching and evaluation spend only the Codex subscription. Audio transcription still uses
the OpenAI API key in ordinary scenarios; Scenario L also exercises Gemini transcription.
Selecting an API coaching provider or `--provider scenario` adds metered coaching requests.

## Run directory and results

```text
.jarvis/live-e2e/<run>/     owner-only (0700); the newest ten runs are kept
  results.txt               one line per case ID, plus time and token lines
  <id>/                     one per launch, named by the scenario file
    scenario.json
    steps.jsonl             each step and the attempt it waited on
    session/dev-…/          a normal session directory
    live-e2e-finished       or live-e2e-error.json
```

A result line is `<case> pass`, `fail`, `note`, or `skipped`. `pass` and `fail` come from assertions.
`note` records a model's choice and never affects the exit code (see
[Notes and the rerun rule](#notes-and-the-rerun-rule)). The fixed `skipped` lines are G07 (offline),
G10 (dropped), C21 (optional), and F03, R01, R02, S01 (manual). Single-provider runs also skip
C14 and C27, whose assertions require explicit provider switches. The exit code counts only `fail`
lines, missing finished markers, and a failed test process, so a launch that dies mid-scenario fails
the run even when no assertion ran.

Each session directory is an ordinary one, so `scripts/eval-session.sh` or an agent reads it like any
other. Run directories hold screenshots and finalized speech, which is why they stay owner-only under
`.jarvis/` with the same bounded retention as benchmark runs. Synthesized speech is deleted right
after decoding, and no audio is archived.

## Scenarios

Capabilities are fixed at Start, so each capability configuration is its own scenario. All scenarios
run on Codex by default or on the selected single provider. With `--provider scenario`, brain switches
happen inside a scenario, applied the way a Settings edit applies them. Steps live in
`Tests/JarvisLiveTests/Scenarios/`; fixtures in `Tests/JarvisLiveTests/Fixtures/` are the coding
screenshot `coding-problem.jpg` and fictional `prep-notes.md`, including a short search-design
section with cache invalidation. Each story is one section with no sub-headings, so one search returns the whole story and the behavioral skill has no reason to search
again. The manager story stays out of everything a teammate query returns, so the first behavioral
search never already answers the second. Both behavioral questions precede the design search,
which can also return a behavioral story on shared vocabulary, so C08 tests a new lookup rather
than penalizing valid reuse. `LiveE2EScenarioTests` pins the layout and step order in the Gate.
The design question refers explicitly to preparation notes. The later coding question explicitly
returns to the screen and asks for inspection, so its capture check does not depend on interpreting
an ambiguous "this" after a design discussion.

| Scenario | Brain with `--provider scenario` | What it drives |
|---|---|---|
| A | Claude Code, then Codex, then OpenAI, then Codex | Every capability on, References from the fixture. Presses and spoken turns across coding, behavioral, and design questions. The OpenAI turn is the interviewer's spoken design question, which states the agreed requirements and asks for the high-level architecture, the stage where the system-design skill attaches a diagram, so the switch runs in both directions and the metered requests stay on one turn. |
| B | Claude Code, then Gemini API | Behavioral, system design, customer-scenario design, coding with AI, and References off. A fresh-session Show code press on the coding screen and an Explain more press on Claude Code, then a switch to the Gemini API for the behavioral question and a hint press. The cold Show code press is what proves the preload: the session has never loaded `coding`, so the runner writes the load itself. Gemini's first request replays that runner-written preload, a call Gemini never made, which proves Gemini accepts provider-neutral memory. |
| C | Claude Code | A stated, viable merge-intervals approach on the coding fixture, then two ordinary hint presses. Each must deliver hint text and a usable code block together, without any Show code press. |
| D | Claude Code | Code with AI permission changes, understanding and reviewing a reported proposal, a corrective prompt for a blocked delegation step, and explanation detail while reviewing valid AI-generated code without a confusion signal. C28/C29/C30 assert activation and delivery; the companion semantic rubric evaluates advice quality separately. |
| H | Codex | An admitted reference, Cedar's queue decision and inclusive cutoff, and a separate Java exercise's version-specific test report precede resolved discussions. A lower debug threshold triggers real-provider compaction; a later queue change must supersede the summary while Java's changed code stays unverified. C35/C36 check replacement, size reduction, replay, and delivery. REF06-H checks exact session-context preservation and reports provider usage; `Scenarios/H-review.md` covers factual quality. |
| L | Codex | The same bilingual technical conversation on every remote transcription target, with both speaker streams retaining Mandarin and English technical terms in coach input, provider-specific setup confirmation, and a clean end. |
| P | Codex | An explicit full-document request over the reference fixture admitted by the real helper; verifies direct `read_reference` from the frozen catalog → reply without search and complete extracted text in the brain request. Design follow-ups exercise source attribution, cache invalidation, and a conflicting draft reported in speech. |
| CACHE | Shared live-test default: Codex by default or explicit `--provider openai` | Warm-up and measured spoken attempts over a long synthetic retained skill and fictional Harbor Ledger preparation notes. Verifies real loading continuations, committed hints, stable encoded prefixes, and history-cache reuse. |
| R | Claude Code | The real capture device with no speech: Start, coaching ready, Stop. |
| F01 | Claude Code | Two launches, `F01-system` and `F01-microphone`: a fixture source that delivers no system frames, then one that delivers no microphone frames. |
| F02 | Claude Code | Transcription with a run-local invalid OpenAI key. |

F02 retains any required non-OpenAI coaching key in its owner-only fixture store and replaces only
the OpenAI key. The saved keys stay unchanged; `LiveE2EScenario+Secrets.swift` builds that fixture,
and the Gate checks it with synthetic credentials for every selectable provider.

## How a scenario runs

- **Isolated preferences.** Brain route and capability switches go to the private defaults suite
  `com.jarvis.coach.dev.live-e2e`, cleared per scenario, so a run never reads or changes the
  developer's own settings. [`LiveE2EScenario.target(for:modelID:)`](../Tests/Support/ScenarioHarness/Scenarios/LiveE2EScenario+Target.swift)
  resolves each provider's model from the shared test configuration described under
  [Evaluation suites](#evaluation-suites), shared by scenario preferences, brain switches,
  and CACHE validation. Ordinary scenarios can select explicit model IDs; CACHE uses that provider's
  shared default. Transcription provider, model or locale, and expected languages come from the
  scenario. Existing scenarios default to OpenAI; Scenario L enumerates the shared remote target
  catalog over one fixture file.
- **Synthesized speech.** `FixtureSpeech` renders each line with `/usr/bin/say` to the selected
  provider's PCM16 wire rate at
  run time and deletes the file right after decoding. `FixtureAudioSource` feeds both transcription
  streams as audio frames; nothing plays through the speakers.
- **Waits on attempts, never timers.** A spoken step waits for an automatic attempt containing new
  finalized speech from its speaker, using the transcript boundary captured before playback;
  a press waits for its manual attempt. Early playback retains its original boundary.
  Pacing follows the app's own state, which is what lets the
  chronology and in-flight cases land where they are meant to whatever the provider latency.
  A quiet check can already include finalized speech when its later turn-end event is batched into
  that attempt; the runner accepts that automatic attempt too. A quiet check with only earlier
  speech or another speaker's speech cannot advance the step.
  [`LiveE2EAttemptMatch`](../Tests/Support/ScenarioHarness/Scenarios/LiveE2EAttemptMatch.swift) owns this rule;
  its regressions run in the offline Gate.
  H's `waitForCompaction` step waits on the first compaction outcome in the normal session log and
  fails if that first outcome rejects or fails, even if a later request could succeed. Its optional
  `historyCompactionTokenThreshold` affects only that debug scenario; production keeps `Config.default`.
  H prints coach and summarizer usage separately, plus the accepted before/after history estimates.
  Its reference check requires the full requested fixture text to reach the provider before the
  first summarizer request, and compares the frozen context, instructions, and tools on every coach
  request. The authoritative context is excluded from summarizer input and remains once before
  accepted condensed history. REF06-H usage lines retain cache-read, cache-write, uncached-input,
  and output counts, with missing values unknown. Compaction starts a new cache epoch, so H does not
  assert a cache-hit threshold across that rewrite; CACHE owns steady-history reuse.
- **An injected screen.** A `screen` step hands a JPEG fixture to `FixtureScreenCapture`, and every
  later capture returns that image with its on-device OCR as current-viewport text evidence, the
  snapshot the window path produces for a non-browser window. Only coding needs one: an interviewer states behavioral and design questions aloud,
  so Scenario A speaks its design question rather than showing it.

## Evidence rules

- **Order and count.** Model phrasing and latency vary between runs, so ordinary assertions use
  ordering and counts, labeled with their case IDs. Scenario L also checks the fixed input's
  Mandarin script and English technical terms in Activity and the transcript sent to coaching,
  and requires the provider's setup-confirmation marker separately for each speaker stream.
  CACHE additionally checks the synthetic reference's explicit phrase in delivered hints to prove
  retained guidance is used.
  H also checks actual size reduction, the earlier queue identifier before its replacement, and
  the newer decision in recall input. The summary size target is soft, with no acceptance ceiling.
  Factual meaning and verification attribution require the separate content review below.
- **Stored order is not spoken order.** Activity rows and attempt transcripts keep insertion order,
  and `ConversationChronology` uses each resolved transcript segment's start. Formatted context
  always uses start/end ranges; internal timing provenance distinguishes native offsets, item-bound
  local utterances, approximate local association, and audio-window fallback. A chronology case
  requires measured evidence rather than estimated timestamps or positions in a file. Missing timing
  must preserve finalized words; deterministic regressions cover fallback bounds and internal
  provenance separately from real-provider accuracy.
- **Activity rows belong to attempts by time and file order.** An Activity row carries no attempt id,
  and attempt records stamp whole seconds. The checker assigns a row to the attempt whose start and
  finish bracket its second and breaks ties by file order, which is safe because attempts are strictly
  serialized. `LiveSessionEvidence` in `server/Sources/JarvisEvaluation/` implements the rule and is tested
  offline in the Gate.
- **Load counts run over committed attempts.** A capability load inside a failed attempt is discarded
  by design ([architecture.md → Capabilities](./architecture.md#capabilities)), so uniqueness and
  count checks on loads ignore attempts that did not commit a turn.
- **Steps map to attempts through `steps.jsonl`.** The automatic silence check is armed at Start and
  can add attempts between steps, so the Nth attempt is not the Nth step. The runner records which
  attempt each step waited on, and the checker reads that map instead of counting.
- **A provider stall is judged through its retry.** When a provider request times out, the app
  retries the same work on the same target as a `pending_work` attempt, carrying the screen and
  reference observations but not the loads. A step's cases read that whole chain and its last
  attempt, the one that answered, and the stall shows as a slower time and a note. The run cares
  about the model's response, and a retried timeout is the design working. Only timeouts count:
  any other failure, or a chain that times out until the target's failure budget is spent, still
  fails the step's cases. `LiveSessionEvidence.retryChain` implements the rule.

### Cache regression window

[`LiveE2ETests+Cache.swift`](../Tests/JarvisLiveTests/LiveE2ETests+Cache.swift) takes the first native
provider request of each completed spoken attempt from the step map rather than request order.
`LiveE2ECacheCheck.warmupAttempts` and `measuredAttempts` own the sampling counts.
Failed attempts, pending-work retries, extra initial
requests, missing usage, and truncated prefix evidence cannot pass. Skill, tool, and preparation
search continuations must occur during warm-up, and the loaders must not run again. Each measured
attempt commits one delivered hint that uses the retained reference's explicit term.

[`LiveE2ECacheCheck.evaluate`](../Tests/Support/ScenarioHarness/Scenarios/LiveE2ECacheCheck.swift) owns the required
history-hit count, token-weighted cache-read floor, and beyond-static guard. A history hit compares
cache reads with the preceding initial request's input, allowing only the provider's checkpoint
tolerance from `prefixTokenAllowance(for:)`. The Codex allowance is calibrated against observed
Luna behavior measured through CLIProxyAPI 8.0.20: 1,024-token checkpoint spacing and
128-token cache-read reporting increments. A controlled pair of identical requests confirms the
next checkpoint predicted for the tested request. This observation applies to that tested route;
it does not establish a universal checkpoint rule or a public Responses API guarantee. Repeat the
controlled probe when changing the helper or model. The beyond-static guard uses the
first initial request's static baseline, which can itself have cache reads, so caching only
instructions and tool schemas cannot pass. Results print the history-hit
count and weighted rate; ordinary scenario token lines remain diagnostic. Per-request usage labels
warm-up and measured requests and keeps missing counters unknown; cost estimates require every
counter needed for the calculation.

The checker compares the full ordered provider input as well as instructions, tools, settings, and
context revision. This is a steady-history window: manual screenshots, target changes, and
compaction intentionally reset a prefix, so they stay outside this measurement. Their boundary
and replay behavior is covered by `CoachContextCacheTests` and the ordinary live scenarios. A
declared reset starts a new window; its non-null reason alone does not imply another reset.

[`LiveE2ECacheBudget`](../Tests/Support/ScenarioHarness/Scenarios/LiveE2ECacheBudget.swift) owns the request, duration,
and API reservation limits in its `maximumRequests`, `maximumDuration`, and
`maximumReservedCoachCost` constants; `reserve(inputBytes:now:)` enforces the body-size bound.
The sender accepts only the shared live-test target and `maximumOutputTokens` client output cap
and performs no transport retry. That cap is a client request bound: the Codex helper removes
`max_output_tokens`, so it does not enforce the cap upstream. Request, time, and body limits still
apply on that route.
Codex coaching uses the subscription; paid API cost reservations and estimates belong only to the
explicit OpenAI route, use that model's accounting, and exclude transcription. The scenario model,
budget, threshold checker, and their failure cases run in the offline Gate; the actual hit rate is
verified only by the signed-app run on the selected provider.

C26 checks the delivered Activity response, after overlay acceptance, for both a nonempty hint
and a code block accepted by `ReplyDetail`. The candidate already understands a viable approach
and is stuck implementing it, so code accompanies these actionable hints. A missing block is a
regression failure, not a note; conceptual orientation is covered by other scenarios.
C33 checks those same delivered replies for prose immediately before the code block containing a
nonempty inline code anchor. It fails when placement is absent, only in the hint, after the
code, or missing its inline anchor. It does not require fixed model wording or judge whether the
anchor names the correct editor location; the Gate's layout test covers rendering separately.

C29 and C30 evaluate the automatic reply for their spoken stage together with the following hint
press. Either can supply the stage's supporting detail; a detail from an earlier stage cannot satisfy
the check. A subsequent hint can omit detail when the stage's reference is already available.

Scenario D's AI proposal and test output are candidate reports carried through real transcription.
Its JPEG remains the coding fixture, so its assertions do not establish Chrome panel detection or
observed test execution. Advice quality, restrictions, and factual caveats are judged against the
[scenario rubric](../Tests/JarvisLiveTests/Scenarios/D-review.md). Results explicitly record semantic
review as not evaluated; structural success alone does not establish that the advice is correct.

## Notes and the rerun rule

Some cases depend on what the model chose rather than on what the app did, and those write a `note`
line instead of failing: C02 and G05 (staying silent on small talk), C03 (which skill the model
picks), the second request in C11, the follow-up diagram in C12, C13, how Scenario B's behavioral
question ends in C16, C20, C24 on both scenarios, and C01 on Scenario B's press. C09 and C17 are
checks on Scenario B, because the preload puts `coding` in the press's own request rather than leaving
the load to the model. Failing a note would fail a correct app on a model's judgment call.

For legacy positional scenarios, an asserted case that fails because of a model choice gets one rerun of its scenario alone; a second
failure is real. No assertion is loosened to make a run pass. A provider stall is neither a model
choice nor a failure: it is judged through its retry, as the evidence rules above describe.
The evaluation suites use only their requested fixed repetitions and preserve each result; the legacy rerun rule does not apply.
For CACHE, a stall or incomplete attempt fails that run: its cache threshold applies only to fresh,
successful attempts. Any rerun is a separate reported result.

## Three accepted constraints

- **Both speech streams are injected.** `FixtureAudioSource` hands frames straight to the two real
  transcription sessions, so the run is silent. Everything downstream of the audio source is
  production code, which is all the coaching cases need. Playing the interviewer into a private
  process tap, the way the benchmark does, would add a Core Audio edge the benchmark already covers
  and no coaching coverage in return.
- **Only Scenario R among these scenarios touches the real audio device.** The physical microphone,
  the aggregate device, echo cancellation, and the system-wide tap run only in R, which starts the production capture and
  waits for readiness on real frames. The [transcription benchmark](./transcription-benchmark.md)
  covers the tap with known audio; Scenario R does not drive onboarding.
- **The screen is injected.** No scenario shoots the Mac's screen, so the front-window pick, the
  `screencapture` helper, and its cleanup run only in their Gate tests (`FrontWindowSelectorTests`,
  `ScreenCaptureRunnerTests`) and in everyday use. A real front window would need an idle, unlocked
  Mac for the whole run, and a click during it would send whatever window came forward to a
  provider, where the checker cannot tell it from the fixture.

## Case index

Where names the scenario and, when it helps, the moment in it. The steps are in the scenario files;
each case's predicate is in `Tests/JarvisLiveTests/LiveE2ETests.swift`, labeled with its ID.

### On-demand tools and skills

| ID | Case | Where |
|---|---|---|
| C01 | A press loads what its screen needs and still ends in one clean tip | A: initial press; B: its press |
| C02 | Small talk loads nothing | A: the interviewer's logistics line |
| C03 | The first behavioral question picks the behavioral skill | A: the first behavioral question |
| C04 | An already-loaded kind never reloads | A: every turn |
| C05 | Reference search loads on demand, never runs before its load, and stays callable on every brain | A: the first behavioral question and the design question |
| C06 | The behavioral skill loads before the first behavioral tip | A: the first behavioral question |
| C07 | The longest realistic chains stay inside one attempt | A: the first behavioral question and the design question |
| C08 | A second prepared question searches without loading | A: the second behavioral question |
| C09 | The coding skill loads on the coding screen | A: the first press; B: the Show code press, through the preload |
| C10 | The whole session shows four load rows, each once | A, after Stop |
| C11 | A press after the load is one round trip | A: the two later presses |
| C12 | A diagram arrives at the architecture stage | A: the design question and its follow-up |
| C13 | No diagram outside that stage | A: the coding and behavioral turns |
| C14 | A brain switch keeps loaded state, in both directions | A with `--provider scenario`: Claude Code to Codex to OpenAI, then OpenAI to Codex |
| C15 | Coaching continues after loads with stable instructions | A: the initial and later behavioral providers |
| C16 | A switched-off skill is never loaded, and its question gets generic coaching | B: the behavioral question |
| C17 | The remaining skill still loads when others are off | B: the Show code press |
| C18 | References off leaves no reference tool or session catalog | B: initial provider instructions and input |
| C19 | Switched-off capabilities apply as configured | B: initial provider instructions list only coding |
| C20 | A reply the runner answered instead of running is reported, never failed | A and B |
| C21 | Loaded guidance survives compaction | Not scheduled; unit-tested |
| C22 | A Show code press preloads `coding` in its own request, and preloads nothing once it is loaded | B: the Show code press; A: the Show code press |
| C23 | Every coach request declares the session's one composed `speak` schema | A: every coach request |
| C24 | A Show code reply delivers a code block in its detail | A and B: their Show code presses |
| C25 | Explain more delivers a detail, even when the model first answers in prose | B: the Explain more press |
| C26 | Ordinary hint presses deliver hint and code in the same reply without Show code | C: both hint presses |
| C27 | A keyed target coaches after a switch, replaying another provider's calls | B with `--provider scenario`: the behavioral question and the hint press, on Gemini |
| C28 | Code with AI guidance loads before permitted review and ordinary hint presses deliver committed replies | D |
| C29 | A blocked delegation step delivers supporting detail without an explicit prompt request | D; semantics use `Tests/JarvisLiveTests/Scenarios/D-review.md` |
| C30 | Review of a valid AI proposal delivers supporting detail without a confusion signal | D; explanation quality uses the same semantic rubric |
| C31 | Technical preparation is searched when relevant and reused; unrelated coding skips search | A: design, cache invalidation, and one-pass questions |
| C32 | Cold unrelated coding hints and small talk do not force prep retrieval | A: initial hint and logistics line |
| C33 | Code hints retain a preceding placement header with an inline code anchor | C: both hint presses |
| C34 | A named-document request reads directly from the catalog before replying; design follow-ups deliver answers | P; semantics use Tests/JarvisLiveTests/Scenarios/P-review.md |
| C35 | The first complete real summary is accepted and reduces history size | H |
| C36 | Subsequent coaching replays condensed memory, carries a newer decision, and delivers a reply | H; semantics use Tests/JarvisLiveTests/Scenarios/H-review.md |
| REF06-H | A real reference read precedes compaction; exact SessionContext remains once before history and outside summarizer input | H; predicates in `LiveE2ETests+HistoryCompaction.swift` |

C31 checks Scenario A's selective technical retrieval: the existing design question searches before
answering, its cache-invalidation follow-up reuses the excerpt, and the one-pass coding question
answers without a reference search. The Gate checks that the technical section includes the follow-up
and stays out of the teammate and manager searches. C32 covers the cold coding hint and small talk.
A5/A9 replies are recorded for the manual content rubric in
[`A-prep-review.md`](../Tests/JarvisLiveTests/Scenarios/A-prep-review.md); a search-count pass alone
must not be reported as proof of grounded answer content.

### General coaching flow

| ID | Case | Where |
|---|---|---|
| G01 | Start reaches coaching ready on real frames, and both sides are heard | R; A: the first "them" and "me" lines |
| G02 | Overlapping speech keeps chronology | A: the reply that starts inside the design question |
| G03 | Speech during an in-flight attempt waits its turn | A: the cache question |
| G04 | The screen gate captures once, only when needed, and passes the recognized text | A: the first press and the explicit return to the coding screen; none on stated questions |
| G05 | A deliberate no-op is visible | A: the interviewer's logistics line |
| G06 | Each shortcut works, and a second press advances | A: the two hint presses and the Show code press |
| G07 | Overlay capture protection | Separate [capture checks](./overlay-invisibility.md#validation-layers); skipped by this command |
| G08 | Stop ends cleanly, the evidence seals, and no subscription helper outlives the app | Every scenario |
| G09 | Evaluate works on the stopped session | `--evaluate`, on A's session, with Codex by default |
| G10 | The development menu has no update item | Dropped; `build-app.sh` strips the feed |
| G11 | Recorded traffic holds no screenshot bytes for any provider | A and B |

### Faults and change-triggered checks

| ID | Case | Where |
|---|---|---|
| F01 | Frames never arrive | F01: no system frames degrades to microphone-only; no microphone frames ends the session |
| F02 | The transcription provider refuses the key | F02: the session ends naming the rejection and `invalid_api_key` |
| F03 | The onboarding walk | Manual |
| S01 | Realtime reconnect recovery | `./scripts/transcription-benchmark.sh reconnect` |
| S02 | A session that speaks twice | `./scripts/transcription-benchmark.sh turns` |
| R01 | Check for Updates in a signed build | Manual, when update code changes |
| R02 | Evaluate picks the right release source | Manual, when evaluation source selection changes |

## What stays outside the command

These checks need the host network, a second provider, a real browser, a person at Settings, a signed
release, a real device change, or macOS's own dialogs, so the run cannot perform them. Each names when
to run it and what to confirm. A pull request that changes one of these areas runs its check or names
it as unverified in its description.

- **Onboarding walk (F03),** when onboarding, its key check, or its permission probes change. The
  scenario command does not drive the normal onboarding UI; hosted native permission automation
  belongs to [external installed-app readiness](#external-installed-app-readiness). For a manual walk, reset as
  [build-and-run.md → Packaging & signing](./build-and-run.md#packaging--signing--why-permission-grants-persist)
  describes, then walk both steps against [architecture.md → Onboarding](./architecture.md#onboarding)
  and [Permissions](./architecture.md#permissions).
- **Check for Updates (R01),** when the updater or feed code changes. In a signed release build, confirm
  the item is greyed out while a session runs, enabled once stopped, and reports the app up to date
  against the current release. Releases themselves are verified by the release workflow.
- **Release evaluation source (R02),** when evaluation source selection changes. In an installed
  release, evaluate a stopped session, pick an agent, and confirm the button shows **Fetching source…** then
  **Evaluating…**, the recorded version is used after an update, a second evaluation fetches the
  source again, the offline dialog names the session's recorded version, cancelling during the fetch
  leaves no source tree, and Quit ends the run immediately. The contract is in
  [build-and-run.md → The live activity viewer](./build-and-run.md#the-live-activity-viewer).
- **Realtime reconnect (S01),** after changing WebSocket failure handling, generations, the recovery
  buffer, or replay. Run `./scripts/transcription-benchmark.sh reconnect` and confirm both
  scoped-interruption phrases return exactly once; never disable the Mac's network instead.
- **Two-turn session (S02),** after changing how a path finalizes an utterance, because the run
  asserts on what the coach did and a half-heard second turn can still produce a plausible hint. Run
  `./scripts/transcription-benchmark.sh turns` and confirm every arm recognizes both turns.
- **Standard transcription benchmark,** after changing transcription models, capture delivery, or
  finalization. Run `./scripts/transcription-benchmark.sh standard` and read the summary as
  [transcription-benchmark.md](./transcription-benchmark.md) describes.
- **Provider failure with Wi-Fi off,** because the run never takes the network away. With a valid key
  and Wi-Fi off, confirm Start ends the session within about fifteen seconds naming the network cause,
  with no system-audio degradation row before it.
- **Gemini Settings and rotation,** because Scenario L covers transcription but does not interact
  with Settings or wait for the provider's session cap. Confirm that selecting
  Gemini with no Gemini key saved refuses Start and names the missing credential, and that switching
  back to OpenAI starts cleanly. Leave a Gemini session past ten minutes and confirm the `goAway` rotation replaces the
  socket with no user-visible notice.
- **Transcription configuration,** when credential requirements or transcription provider selection
  change, because it needs Settings and Apple Speech on macOS 26. Confirm Apple Speech with a
  subscription-only brain route starts without an API key, the transcription provider's own key is
  mandatory, and brain targets with missing keys are skipped when another configured target can
  serve. Confirm a transcription setting changed mid-session leaves the running snapshot active until the next
  Start, and a forced Apple analyzer failure never sends audio to OpenAI as a fallback.
- **Shortcut bindings and the detail box's controls,** because the run requests shortcuts without
  the global hotkeys and never clicks the box. Press all three shortcuts from another app and confirm
  distinct requests, rebind them independently and try a collision, and confirm an explanation after clear confusion and silence during healthy
  progress. Then step the detail box's back and forward arrows, Pin, Unpin, and Dismiss and confirm
  each takes the click without moving focus off the editor.
- **Mixed practice,** because it judges coaching on a screen a person changes. With the OpenAI brain,
  work through demonstrated understanding, a local block, a visible bug, completion without tests, and
  valid progress; confirm hints stay direct, connect related sentences naturally, and follow
  [the total word budget](./architecture.md#the-turn), while healthy progress stays silent.
- **Browser screen text,** when screen capture, OCR, or Chrome Accessibility extraction changes,
  because the run views a fixture screenshot instead of Chrome. Follow
  [build-and-run.md → Browser screen-text validation](./build-and-run.md#browser-screen-text-validation).
- **Coding with AI in CoderPad,** when the `coding-with-ai` skill or browser text extraction changes,
  because it needs a live CoderPad page with Chrome page text enabled. Establish an AI-assisted
  workflow and confirm the skill loads, then check an omitted constraint, an AI-only "tests pass"
  claim, an unresolved algorithm tradeoff, a false AI counterexample, a minimal bug fix with a
  reproducing test, repeated ineffective repair prompts, and productive review with observed test
  output. Confirm Jarvis separates proposed from adopted code, qualifies missing evidence, and stays
  silent during healthy progress. Switch to ordinary coding and confirm AI-specific advice stops;
  disable the skill and confirm ordinary coding still works on the next Start.
- **Settings route walk,** because it needs Settings and faults on several targets. Check the first-open
  Brain state, the Connections **Add API key** state, and Sign in, Cancel, and Sign out for each subscription in
  Connections; with
  multiple fallbacks, force a temporary
  budget transition, a permanent one-attempt transition, an unavailable-target skip, and final route
  exhaustion; exercise a failed replacement with a pending conversation and Stop during a retry; and
  confirm a successful fallback stays active without changing preferences. With invalidated Codex
  credentials, confirm Start uses a working fallback directly; with no usable fallback, confirm a
  red menu-bar icon and readiness cause with no popup. Healthy credentials need no fresh upstream
  authentication request at Start; an expired renewable access token gets one bounded refresh.
- **Audio-route switch,** because it needs a real device change. Switch devices mid-session and confirm
  Activity says listening continues, the next turn includes any unsent speech, and capture recovers
  without rotating the session.
- **Overlay appearance and visibility,** when the Mouth page or panel lifecycle changes. Adjust the
  appearance controls and confirm preview behavior and persistence after relaunch. Confirm Start
  shows the cleared box, collapse/expand preserves content, and Stop hides it. The box has no off switch.
- **Session lifecycle in the app,** because the live e2e mode has no menu, Settings, or Activity window.
  Start, Stop, and restart immediately; apply a Settings change to a running session and trigger a
  failed preflight; browse a finished session in Activity.
