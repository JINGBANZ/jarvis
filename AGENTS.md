# AGENTS.md

<!-- shared-rules:begin — machine-managed block; do not edit — propose changes in JINGBANZ/rules. -->

## Working principles

- **Think before coding.** State assumptions explicitly. If a request has multiple reasonable
  interpretations, surface them and ask — don't silently pick one. Push back when something
  looks wrong instead of running with it.
- **Define the scope contract.** Before non-trivial work, agree on the expected user behavior,
  failure behavior, acceptable degradation or data loss, explicit non-goals, and completion
  criteria. Treat this contract as the PR scope.
- **Review against the contract.** A confirmed contract, security, or privacy violation is
  actionable. Feedback that expands the contract or adds lifecycle state, retries, timers, or
  cross-component coordination requires owner approval before editing. Do not optimize for zero
  comments; stop when the contract is satisfied and the Gate passes.
- **Simplicity first.** Choose the smallest implementation that fully meets the current
  requirements. Avoid speculative features, abstractions, configuration, and indirection; do not
  add error handling for cases that can't occur. Ask whether a senior engineer would find the
  solution overcomplicated.
- **Avoid legacy baggage.** Preserve backward compatibility only when current project requirements
  demand it—for example, for a public API contract, persisted data, or a rolling deployment. When
  project context confirms compatibility is no longer required, remove obsolete paths instead of
  adding compatibility layers, fallbacks, or migrations.
- **Build in working layers.** Start with the smallest version that works end to end, then add each
  capability on top of a product that already works. Never trade a working product for unfinished
  complexity.
- **Keep boundaries clear.** Keep components modular and concerns separated.
- **Build for the long term.** Make durable architectural decisions. Do not accept a stopgap that
  only works for now and is meant to be replaced later.
- **Surgical changes.** Every changed line should trace to the request — but it's fine to refactor
  or improve nearby code and remove pre-existing dead code where there's clear room for improvement.
- **Goal-driven execution.** Turn the request into verifiable success criteria, state a brief plan
  for complex tasks, then loop until the criteria are met.
- **Comment only what the code can't say.** Make code explain itself through names and structure.
  Add a comment only for a tool directive, a required marker, or a short *why* a reader couldn't get
  from the code, such as a hidden constraint, a platform quirk, or the race a lock prevents. Never
  restate what the code does, narrate its history, or copy a design doc; link the doc instead.

## Workflow

- **Explore → plan → implement.** For non-trivial changes, understand the relevant code and
  agree on an approach before editing. Skip planning only for small, well-scoped fixes.
- **Evidence, not assertion.** Before claiming work is done, run the **Gate** command and show the
  output. Don't say "it works" without the passing result to back it.
- **Adopt proven patterns.** Before designing a solution, study how established products solve the
  problem and adopt their proven patterns and conventions. Within the repo, find similar code and
  mirror its structure, naming, and idioms rather than imposing a new approach.
- **Reuse before building.** Check the documentation and types of dependencies already in the
  project before writing your own implementation or adding a package. Prefer established,
  well-maintained libraries when they reduce overall complexity or improve reliability; reimplement
  common functionality only with a clear reason.
- **Prefer running focused tests** over the whole suite while iterating, then run the full **Gate**
  before finishing.
- **Open a PR when the work is done.** Once the change is complete and the **Gate** passes, commit
  to a branch and open a pull request without waiting to be asked. Don't leave finished work
  uncommitted on a local branch.

## Commit messages

Follow [Conventional Commits](https://www.conventionalcommits.org/): `type(scope): summary` in
lowercase imperative mood (`feat`, `fix`, `docs`, `refactor`, `perf`, `test`, `build`, `ci`, `chore`).
Mark breaking changes with `!` (`feat!:`) or a `BREAKING CHANGE:` footer. One logical change per commit.

## Security & safety

- Never hardcode or log secrets, tokens, or credentials; read them from env/secret storage.
- Validate and sanitize all external input; treat user data as untrusted.

## Never

- **Never** skip pre-commit/pre-push hooks (e.g. `--no-verify`) or the **Gate**.
- **Never** commit secrets, `.env` files, or credentials — nor generated artifacts or large binaries.
- **Never** commit directly to the default branch; open a PR.
- **Never** `git push --force` to a shared branch.
- **Never** modify or delete a test to make a broken change pass — fix the code, not the test.
- **Never** suppress an error or warning to hide a problem — address the root cause.

<!-- shared-rules:end -->

## Project overview

Jarvis is a voice-only agent, currently focused on technical-conversation coaching. The macOS
menu-bar app is built with Swift 6, SwiftPM, and macOS 15+ APIs; the Linux app is Python around
`jarvis-server` ([server and frontends](wiki/architecture.md#server-and-frontends)). Code that needs
a microphone, a screen, a window, or an OS permission lives in `frontend/`; everything else belongs
in `server/`, which never depends on `frontend/`. One live session is composed in
`server/Sources/JarvisSession`; see `server/PLAN.md`. Keep Foundation-only product logic in
`JarvisCore`; keep AppKit, audio, capture, and other OS-bound code thin in `JarvisOverlay` or
`JarvisApp`. The event loop starts at `server/Sources/JarvisCore/Coach/CoachDriver.swift`.

## Commands

| Task | Command |
|---|---|
| Compile | `swift build` |
| Test | `./scripts/run-tests.sh` (never raw `swift test`, except from `run-live-tests.sh`, the one other caller, because `run-tests.sh` skips the live target by name) |
| Build or run app | `./scripts/build-app.sh [release\|debug]` or `./scripts/build-app.sh --run` |
| Live e2e tests and evals | `./scripts/run-live-tests.sh [scenario] [--evaluate] [--keep-going]` |
| Discover evaluation suites | `./scripts/run-live-tests.sh --list` |
| **Gate** | `swift build && ./scripts/run-tests.sh` |
| Linux: build and run app | `./frontend/linux/build.sh --run` (reads `.env`; see `.env.example`) |
| Linux: test | `cd frontend/linux && python3 -m unittest`, and `cd server && XDG_CONFIG_HOME="$(mktemp -d)" swift test` |

## Development rules

- Before opening any PR, run the complete unfiltered Gate locally on the submitted revision and
  include the passing output and test count. A blocked, failed, partial, or CI-only run does not
  satisfy this rule; resolve the blocker before creating the PR. Open PRs ready for review.
  Follow [developer setup](CONTRIBUTING.md#developer-setup); the test display initializes automatically.
- Reuse the shared test display, creating it only when absent. Never destroy it during command
  completion, failure cleanup, or recovery; clean up test apps and helpers while retaining the display.
- Build every capability around the [voice-only interaction contract](wiki/architecture.md#1-vision).
- Build the harness, not model or OS intelligence. Add a target only for an isolated test boundary, a
  compiler-enforced boundary, or code shared by another executable.
- Before adding or moving test infrastructure, follow [test code ownership](wiki/live-e2e-tests.md#code-ownership).
  Regression orchestration belongs in the shared scenario harness; `JarvisEvaluation` owns the
  product session-review feature. Keep product libraries independent of test modules and keep
  process ownership independent of coaching. Extend the existing suite catalog and runner for
  ordinary evals instead of adding another runner. Update the ownership docs and dependency
  guards with any deliberate change to these rules.
- Preserve one brain target for an entire coaching attempt: no in-attempt provider retry or switch.
  Temporary or unknown failures exhaust a target after three failed attempts; proven permanent
  provider-boundary failures exhaust it immediately and exclude it for the session. A failed cycle
  ends its route budget while listening continues under the cooldown and terminal limits in
  `wiki/architecture.md#ordered-provider-route`. Successful fallback selection stays active.
  Never rewrite saved preferences or switch targets inside an attempt.
- Keep route and scheduling policy as Foundation-only state machines; the app supplies clients,
  timers, and speech-activity events.
- Use Swift 6 strict concurrency. Do not use `@unchecked` or `nonisolated(unsafe)` without a written
  reason. Keep one primary type per file; name focused extensions `Type+Purpose.swift`.
- Use swift-testing for Core, Overlay, and Viewer behavior. Verify `JarvisApp` through the live e2e
  tests (`wiki/live-e2e-tests.md`) because it depends on TCC permissions and real capture devices.
- Work in an isolated git worktree. PRs squash-merge with the PR number in the subject.
- Read `wiki/AGENTS.md` before wiki edits; the wiki is the design source of truth.
- Read [`website/AGENTS.md`](website/AGENTS.md) before editing anything under `website/`.
- Treat provider context layout as a cost-sensitive contract. Preserve session-stable instructions
  and tools and ordered reusable history. Every context source declares its lifetime and cache
  boundary; deliberate rewrites are explicit. Context, serializer, and provider/model changes pass
  multi-attempt provider-wire prefix regressions and the appropriate focused live cache validation,
  with cache-read, cache-write, uncached-input, and output accounting. A stable cache key alone is
  not evidence of reuse. See [context composition](wiki/architecture.md#context-composition).

## Pull-request review follow-through

- Inspect current review threads, including outdated threads, when addressing PR feedback.
- Once a finding is addressed on the pushed revision, reply with the fixing commit and available
  validation evidence, then resolve its GitHub review thread. Editing code or the PR description
  alone does not complete the follow-through.
- If a finding is demonstrably invalid, explain the supporting evidence and resolve it. Leave
  uncertain findings and outstanding validation requirements open; do not resolve them just to
  clear the queue. Follow the user's test restrictions and state any unrun validation explicitly.
- Recheck thread state before handing the PR back and report anything still unresolved.

## Runtime safety boundaries

- During the live pipeline and teardown, no autonomous path may activate Jarvis, present UI beyond
  the nonactivating capture-excluded Overlay Box panel, open apps or URLs, request attention, notify,
  or play sound. Explicit user-opened Settings/Activity and unavoidable macOS privacy UI are the only
  other presentation paths. Every presentation API call needs an inline `ghost-mode-allowed` reason.
- `ActivityLog` contains finalized speech, manual hints, brain actions, and typed session-end or
  degradation notices. A failure notice carries the provider's structured identity and its redacted
  message (`ProviderFailure`), never raw text. Retry, transport, timing, and lifecycle detail goes
  only through `jlog` to `jarvis-debug.log`; never mirror debug logs into Activity.
- Persist screen- or audio-derived data only in owner-only files inside the workspace-local `.jarvis/`
  session directory, never `/tmp`. Never archive raw microphone audio or the live transcript.
- Store the API key only in the owner-only `0600` secrets file; `OPENAI_API_KEY` is a headless fallback.

## Gotchas

- The Gate and the live e2e tests need only the Command Line Tools; no Xcode project exists.
  Developer desktops also have full Xcode and the Xcode MCP; see `wiki/build-and-run.md#toolchain`.
  SwiftPM downloads the checksum-pinned universal AEC library on both Intel and Apple silicon.
- Launch the signed app through `./scripts/build-app.sh --run` / `open`, never the bare executable.

## Agent skills

### Issue tracker

Issues and specs live as GitHub issues on `JINGBANZ/jarvis`, driven through the `gh` CLI. See
`wiki/agents/issue-tracker.md`.

### Triage labels

The five canonical triage roles, each label string equal to its name: `needs-triage`, `needs-info`,
`ready-for-agent`, `ready-for-human`, `wontfix`. See `wiki/agents/triage-labels.md`.

### Domain docs

Single-context. The wiki is the design source of truth: `wiki/index.md` to navigate; rationale lives
on each design page beside the design it explains. See `wiki/agents/domain.md`.

## Further context

- Start with `wiki/index.md` and `wiki/status.md`; the full security posture is in `wiki/sandbox.md`.
