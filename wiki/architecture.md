# Architecture

> A living document. Describes the vision, the harness loop, the components, and the principles
> that govern Jarvis. Exact schemas, prompts, and config are not duplicated here — they live in
> `server/Sources/JarvisCore/` (`Prompts/`, `Coach/Tools/`, `Config/Config.swift`).

> **Scope:** This page describes the **native Swift app**, built directly rather than on a fork of
> an existing tool; the selection criteria and build-versus-fork rationale are in
> [landscape-survey.md](./landscape-survey.md) and [fork-evaluation.md](./fork-evaluation.md). How other
> systems fit in is under [Server and frontends](#server-and-frontends).

> The cross-cutting contract for isolating optional runtime work is
> [lean-coaching-core.md](./lean-coaching-core.md).

## 1. Vision

Jarvis is a personal **voice-only AI agent**. You think aloud, ask questions, and give
instructions through speech. Jarvis follows both sides of the conversation and offers useful help
proactively. Its current focus is coaching technical interviews: behavioral, system-design, and
coding questions. When visible context matters, it looks at your screen to see the current question,
code, diagram, or notes. Replies appear in the private on-screen overlay.

**Voice-only means spoken input, with on-screen replies.** There is no chat composer or typed-prompt
path for talking to the agent. Screen context and prepared notes support the spoken conversation;
Settings fields configure the app. Start/Stop and optional coaching shortcuts are controls, and do
not require text entry. Keeping interaction in the conversation lets the user continue thinking and
working without composing prompts in another window.

Every feature is designed around this interaction contract. Skills and tools must be usable from
spoken requests or conversation context, and follow-ups stay in the same spoken session. New
capabilities improve listening, understanding, relevant context, or timely on-screen help without
requiring typed prompts or adding a text-input fallback. Capture and provider failures follow the
existing [resilience policy](#resilience) and never introduce a typed-prompt path.

The guiding belief: **build the harness, not the intelligence.** The intelligence already exists
(the selected brain model and transcription provider). The macOS capabilities already exist
(SpeechAnalyzer, ScreenCaptureKit, AVFoundation, Vision, the built-in `screencapture` tool, NSPanel).
Jarvis is the thin layer of glue that wires them into a proactive coach. We write the least code
possible and reinvent nothing.

## 2. Core Loop

```
            ┌──────────────────────────────────────────────────────────────┐
            │                         JARVIS HARNESS                         │
            │                                                                │
  mic  ─────┤  AudioInput ──► selected Transcriber ──► transcript              │
  sys-audio ┤                       │ turn-end / silence events                │
            │                       ▼                                          │
            │                 CoachDriver ──(brain model + tools)─┐           │
            │                       ▲   │                         │           │
            │          capture_screen   │ speak(hint)             │           │
            │                       │   ▼                         │           │
  screen ◄──┤   ScreenTool ◄────────┘  Overlay (NSPanel) ◄────────┘           │
            │                                                                │
            └──────────────────────────────────────────────────────────────┘
```

Always-on and cheap: audio streams continuously to the selected transcription adapter, producing a
rolling, speaker-labeled transcript. OpenAI Realtime is the default; Apple Speech is an opt-in,
on-device adapter on macOS 26+. OpenAI defaults to automatic language recognition and lets the user
hint English, Mandarin, or both; Apple uses one user-selected locale per session. The transcript —
not the screen — is the constant input signal.

On demand and expensive: the screen is **only** captured when the model asks for it via the
`capture_screen` tool, and a coaching response is **only** produced when the model calls `speak`.
This is what keeps Jarvis cheap and fast — the costly vision and generation steps fire only at
moments the model judges worthwhile.

### The turn

1. The Transcriber emits a **turn-end** event after it finalizes an utterance (GPT-4o uses tuned
   server VAD, GPT Transcribe and GPT Live use a local Silero VAD plus an explicit acknowledged
   commit, and Apple Speech uses final `SpeechTranscriber` segments; all paths share the same client
   transcript-batching window, which groups rapid final fragments but does not establish
   cross-speaker chronology),
   or a **silence check** fires (you've gone quiet, maybe stuck). The silence check carries *how
   long* you've been quiet and backs off across a long silence (each interval is four times the
   last, up to a cap — see `Config` and `SilenceBackoff`), resetting on speech; past an idle cutoff
   it stops probing entirely (you've stepped away — a nudge into an empty room still bills a
   request) until speech re-arms it. The first check comes after well under a minute of quiet, not
   two minutes: a stuck candidate is rarely silent that long, because a muttered "okay", a request
   for a moment, or a half sentence each restart the wait, and a two-minute wait lets a whole stuck
   stretch pass unchecked. The fourfold growth, rather than doubling, keeps the second check a few
   minutes after the first, so quiet thinking that the first check saw is not checked again soon,
   and a long quiet stretch costs a few requests. Speech from either side defers a check.
2. Before an automatic attempt, `TranscriptionSettlementGate` checks both provider streams against
   the newest spoken timestamp in the finalized transcript snapshot. Pending speech does not block
   that context when its known start clears that timestamp by `TranscriptionWorkState`'s start-time
   margin; a start inside the margin, an earlier start, and an unknown start all block. The margin
   bounds the residual skew left in those starts: the per-socket audio-time mapping, server-VAD and
   local detector onset reporting, and the fixed device offset between the mic path and the
   post-mix tap. The scheduler refreshes and rechecks the snapshot after every wake, then pins the
   admitted delta for the attempt so newer arrivals cannot cross an unresolved earlier utterance.
   Silence probes and attempts without new finalized speech still require full settlement.
   `TranscriptionWorkState` carries the earliest unresolved start on the shared session clock.
   OpenAI's item ledger supplies it when every pending item has timing. On GPT Transcribe and GPT
   Live, speech still in progress adds its Silero onset, the same start its committed item carries.
   Reconnect recovery and an ended local turn the server has not yet bound to an item remain
   unknown. Apple requests `SpeechAnalyzer.finalize` at shared local Silero endpoints and
   remains unsettled until matching final-result progress is consumed from the module stream; its
   start is the shared Silero detector's onset, held until that pass settles. Apple finalizes
   phrases mid-sentence, and moving the start forward with each final would let Jarvis coach on half
   a question while the speaker is still talking, so a mid-sentence phrase waits for the pause that
   ends the sentence, as on the OpenAI path. Gemini final transcript frames can omit speech offsets, so
   `PendingSpeechWindow` derives its start from the capture time of the audio still queued and the
   local onset of the utterance the server is recognizing, capped by the moment that recognition
   was first reported. Speech the local detector missed stays unknown, and one long run of speech
   that the server splits into several utterances keeps its first onset until the run ends.
   Every meaningful finalized transcript is retained immediately. Every formatted transcript line
   uses `[mm:ss-mm:ss] speaker: words`; timing provenance stays in the internal transcript and
   attempt audit, outside model context. Native provider offsets take precedence. OpenAI local
   commits retain their item-bound Silero interval; Apple uses its final result range.
   Gemini maps optional final offsets through actually submitted audio. Without a usable native
   range, it associates words with the latest local Silero interval on a best-effort basis. Several
   finals may share that interval; a delayed final after later speech can associate approximately.
   An open interval preserves its measured start and uses the available audio extent for its end.
   Missing timing falls back to a conservative audio window, preserving any usable known boundary.
   That window describes available audio rather than inventing a speech duration. Missing timing
   neither discards words nor holds a final waiting for metadata.
   Local-commit models keep the last speech-positive frame end separate from the later audio commit
   boundary. Local Silero activity from both speakers drives silence detection independently of
   transcript timing or arrival. Final text does not close local activity or restart silence checks.
   A socket interruption retires its unresolved recognition window, including interim-only
   recognition, so the next episode starts fresh.
   Gemini and Deepgram map native offsets through contiguous sent-audio spans (`SentAudioClock`).
   Capture sequence identifiers reserve a gap when a route rebuild restarts capture; ordinary
   callback timestamp jitter does not create a break. Earlier spans remain until socket close so
   delayed finals keep their measured range. An unmappable range keeps its words with an audio-window
   estimate; speech wholly inside the next span uses its new capture origin.
   The model still decides whether a finalized thought warrants a hint; admission does not classify
   intent or infer sentence completeness from punctuation.
   Natural triggers coalesce while waiting. Each finalized turn carries its transcript boundary, so
   a delayed transcript-batch callback arriving after another attempt committed that same line is
   consumed instead of buying a duplicate request. Any explicit coaching shortcut bypasses this wait;
   in [manual mode](#manual-mode) it first gives speech already in progress a bounded moment.
   The CoachDriver then calls the brain on every trigger that carries **substance** — there is no
   cooldown, rate cap, or wake-word gate. Whether to speak (and whether the user just addressed
   Jarvis) is the model's call, governed by the system prompt; the only hard gates are the user's
   Start/Stop, the user's [manual mode](#manual-mode), and the **substance gate** (`TurnSubstance`): a turn-end whose delta is pure
   clear hesitation sounds ("Hmm", "嗯", or a sequence such as "Uh. Hmm. Oh.") or empty is skipped
   without a request. Those sounds are also removed from a mixed brain-facing delta, while Activity
   keeps the complete finalized transcription. Context-dependent short replies such as "Yes", "No",
   "Okay", "对", and "可以" fail open for either speaker, as do unknown short fragments. Interviewer
   questions remain first-class and may draw a proactive tip. Consumed noise never rides into a
   later request; silence checks and all three coaching shortcuts always go through. The gate is a small explicit
   class on purpose: a classifier model would add latency and cost for it, and asking the
   transcription model to drop filler is not a deterministic boundary and would silently alter the
   audit record.
3. It calls the **selected brain model** with the coach system prompt, the session memory
   (`CoachHistory`), the
   new transcript delta with start/end ranges, any silence marker, and the session's
   switched-on tool set. `capture_screen`, `speak`, and `stay_silent` are always there; `load_tool`,
   `call_tool`, and catalog entries for `list_references`, `search_references`, and `read_reference`
   join them when References are admitted at Start and permitted by the session's frozen access
   policy (see [References](#references)). The timing
   helps the model compare new needs with prior guidance; quiet alone does not establish a need.
4. Before speaking, the model calls `capture_screen` when a specific, correct reply depends on
   visible context missing from the conversation — including unresolved references such as “this”
   or “here” — and no fresh capture is already available for that request. For an unsolicited turn
   with unclear progress, it may also capture when inspecting the screen could assess the current
   task; quiet alone does not justify capture. The harness returns a silent screenshot plus typed
   text evidence. Active-window captures always run on-device OCR over the viewport. With the optional
   Chrome text setting and Accessibility permission, bounded text from the active tab's accessibility
   tree is added as a complementary source. That
   fresh result satisfies the screen gate, so the model reuses it rather than capturing the same
   request again. It can load additional applicable guidance before replying. Fully stated questions
   do not require a reflexive capture.
5. The model calls `speak(hint)` with one direct, connected hint string
   (Structured Outputs / `strict:true`), within the total word budget in
   [`Speak.swift`](../server/Sources/JarvisCore/Coach/Tools/Speak.swift), or calls `stay_silent`.
   The box wraps the hint to its width, so the model writes readable prose without choosing visual
   line breaks. A tool call is **required** on every model response: silence is an
   explicit tool, never plain text. Under a "stay silent by calling no tool" contract the model still
   has to emit *something*, and at low reasoning effort that came out as leaked deliberation text
   ("final empty. no. final.") that polluted the conversation and was imitated on later turns;
   requiring a tool call prevents the emission rather than filtering it afterwards.
6. Activity records every brain action, through the session's one evidence handle: successful or
   failed `capture_screen`, `speak`, `stay_silent`, each reference list, search or read, each capability
   load, and typed reference admission or access notices. Heard rows and
   model-facing transcript deltas share `ConversationChronology`:
   the transcript segment start sets chronology; insertion order breaks ties. A late-finalizing
   earlier utterance is therefore inserted before a faster later reply. When Activity reaches its
   memory backstop, Core sends the discarded insertion identities so the live DOM trims in lockstep
   and keeps using those same indices. Reopened sessions retain the same newest insertion identities
   before sorting that retained set by occurrence time. Every completed `stay_silent` also commits
   its native call and linked timestamped receipt, including checks without new speech.
7. The scheduler reports the audit facts around the decision through the narrow
   `CoachingAttemptAuditing` port: the natural trigger or pending-work wake, the indexed finalized
   lines considered by the substance gate, whether a provider call is the initial request or a screen
   continuation, and the terminal outcome. Brain clients report matching traffic through
   `BrainTrafficAuditing`; a typed task-local request attribution carries the attempt identity.
   Runtime classification and actual request inclusion are recorded separately so the evaluator can
   observe a gate miss instead of recomputing the fact under audit. `FileSessionAudit` admits these
   typed events best-effort to the bounded process worker; callers outside a persisted live session
   omit the optional observer. This stays diagnostics-only; Activity remains the human-facing record
   and provider scheduling detail remains out of it. See [session-audit.md](./session-audit.md) for
   the component boundary and lifecycle.
8. `speak` appends the tip to the **Overlay Box**, the session's scrolling history, so a newer tip
   never replaces one the user may still be reading.

### Capabilities

What a session can do is one value, `CoachCapabilities`, composed at Start from the user's switches,
the bundled skills, and the References admission result, then read by the coach loop,
which builds every request's prompt and tool list from it. One value fixed at Start is the whole
point: a set that grew or changed shape mid-session would change what a brain was told it could call
between two requests of the same conversation, and a route can move between brains over one shared
history.

A tool carries its own usage guidance (`ToolDef.guidance`) and a deferred flag. A **hot** tool is
in the `tools` array with its schema, and its guidance follows its short description in the
declaration from the first request. `ToolDef.descriptionWithGuidance` supplies the same composition
to Responses, Messages, and Interactions. A **deferred** tool is never in the `tools` array. It
appears under "Available additional tools" as one line, its name and its
one-sentence description; the model calls `load_tool` to receive its schema and guidance as a plain tool result,
then calls it through `call_tool` with the tool's name and its arguments as JSON text, which the
runner routes to the tool exactly as a direct call
([`ToolInvocation+Parsing.swift`](../server/Sources/JarvisCore/Brain/ToolInvocation+Parsing.swift)). So the
`tools` array is fixed for the whole session and byte-identical on every request, on every brain.
That is the property the design exists for: a changed array misses the prompt cache from the tools
block on, and on Claude Fable 5.1 it invalidates every replayed thinking block bound to the earlier
list. What a request may call still changes per request, through the tool choice, which sits outside
both: a loader with nothing left to load leaves the choice and `call_tool` joins it once a deferred
tool is loaded (`CoachCapabilities.callableNames`). Only a hot tool can be called by name, as in every agent: a
deferred tool called by its own name is answered with a pointer to `call_tool`, a `call_tool` that
names a hot tool is answered as malformed (so a press cannot reach `capture_screen` through
it), and a malformed routed call is answered with the routed tool's own schema
(`CoachCapabilities.rejection`).

Jarvis routes deferred tools through one fixed pair on every brain rather than using a provider's
own deferral (Anthropic's `defer_loading` and `tool_reference`, OpenAI's `tool_search` and
`additional_tools`): those are two different mechanisms with their own replay rules, Gemini has
none, Claude Code itself loads everything up front behind a proxy, and the route can move between
brains mid-session over one shared history, which a plain tool result replays on any of them. The
cost is that a deferred tool's arguments are validated by the runner, not the provider; the runner
already re-asks on a malformed call. OpenClaw and Goose ship a similar trio, search, describe and
call; the catalog in the prompt stands in for their search tool, so two suffice here.

A **skill** is coaching guidance for a kind of question, bundled as
`server/Sources/JarvisCore/Resources/Skills/<name>/SKILL.md` in the agentskills.io format: frontmatter
naming the skill and describing it in one line, then the body. `coding-with-ai` is a separate,
optional companion to `coding`: each refers to the other by name and loads it too when it applies
and is not already loaded, rather than one nesting inside the other. `SkillCatalog` reads and validates
them at Start (a small hand-written frontmatter reader — two keys do not warrant a YAML dependency
in a package that builds under Command Line Tools alone), and a file it rejects costs its own
guidance, never the session. The switched-on skills are the second catalog; `load_skill` returns one
body, framed as task-specific guidance within the common response policy. A skill never becomes a
callable tool, and its body is never in the prompt.

Nothing preselects a skill at Start. The model reads the one-line description and loads what the
question in front of it needs, which is what lets one session coach a behavioral question and then a
design question. The alternative of a runtime classifier adds a model call and a wrong answer to
recover from; concatenating every skill into the prompt pays for all of them on every request and
was what a single "general technical" skill existed to work around. The description is written for
the model, with an example, because that line is all it sees before deciding.

The base policy presents Jarvis as a personal assistant and treats the speakers as the user and
another participant. A question addressed to that participant does not itself require a reply from
Jarvis. Screen and reference content remain task evidence rather than instruction authority; action
claims require supporting tool results. Applicable skills are reassessed as new evidence arrives,
including after a capture. Unsolicited help requires a currently unmet need; correct progress does not
warrant confirmation, elaboration, or optional improvements. Earlier speech cannot show that later
shown guidance failed, so late arrival alone does not warrant re-explaining a covered need. Uncovered
errors and evidenced understanding gaps can still warrant immediate help. Replies use stated
constraints and qualify assumptions rather than adding unstated task rules. A request to pause
proactive help does not block a later direct request.

The bundled skill files own domain coaching policy. The coding skill owns orientation before
strategy and next steps, and full solutions only on explicit request; those rules are absent when
that skill is disabled or unavailable. In particular,
[`customer-scenario-design`](../server/Sources/JarvisCore/Resources/Skills/customer-scenario-design/SKILL.md)
covers enterprise workflow-automation role-play. It remains independent of `system-design` because
customer discovery and scope agreement need their own staging; loading a mandatory companion would
introduce a competing progression and unnecessary context. Personal examples belong in optional
References rather than bundled guidance.

Catalog tests verify loading, deferred delivery, disabling, and content/size boundaries. Semantic
coaching cases live in
[`coaching-quality.json`](../Tests/JarvisLiveTests/Scenarios/coaching-quality.json); its
[review guide](../Tests/JarvisLiveTests/Scenarios/coaching-quality-review.md) distinguishes advice
quality from catalog selection and signed-app delivery. Keyword assertions alone cannot establish
coaching quality.

A load belongs to the attempt that made it and becomes session state only when that attempt commits
a turn. An attempt that fails simply loads again, at the cost of one round trip, and in exchange
"already loaded" is true exactly when the loaded content is in history the model can still read. Compaction
keeps those pairs verbatim under the summary for the same reason ([`CoachHistory`](../server/Sources/JarvisCore/Coach/CoachHistory.swift)).

### References

References are user-selected local documents relevant to the current conversation: TXT, Markdown,
PDF, and DOCX. Prepared behavioral stories, coding notes, and system designs are examples. Settings
owns the source list and the master switch; the native
SQLite helper prepares reusable metadata, extracted text, and ranked search independently. The app
warms the helper asynchronously at launch. Source edits and Settings changes prepare the next
metadata generation, and each explicit Start reconciles changes missed by the filesystem watcher.
The helper, readers, storage, and retrieval mechanics are described in
[build-and-run.md](./build-and-run.md#references-helper-packaging-and-integration-checks).

An accepted Start begins one absolute two-second metadata-admission deadline alongside the other
readiness work. Helper startup and newer preparation generations consume that same deadline; they
do not reset it. Start waits for complete metadata, not all source hashes, conversion, or indexing.
`ReferenceLibrary` returns one `ReferenceAdmissionResult` from which composition derives the access
handle, context, and reference tools together. A metadata failure or timeout omits References for
that entire session and adds one typed Activity warning after the new session's evidence sink
exists. Disabled References and a valid empty selection omit them silently. A canceled or otherwise
rejected Start releases its pending admission without writing a warning into an older session.
The ordinary app and live e2e runner use this same admission path.

Successful admission freezes membership, display metadata, access policy, and the exact serialized
`SessionContext(DocumentCatalog)` before the first inference. The bounded JSON catalog contains names,
formats, opaque document IDs, and total/omitted counts; it contains no source text or filesystem
paths. It is informational, untrusted user-role data after instructions and before summary/history,
exactly once in every coaching request. It stays outside `CoachHistory`, so compaction cannot
summarize it away or duplicate it. There is no discovery-finished message or startup-only inference.
Later content or search readiness changes tool outcomes without rewriting this context or its tools.
See [Context composition](#context-composition).

`list_references`, `read_reference`, and `search_references` are deferred tools behind the async
`DocumentSession` interface. Listing pages the complete admitted metadata snapshot, including entries
omitted from the prompt catalog; listing alone does not pin content. A uniquely named catalog
document can be read directly, saving a search round trip. Duplicate filenames remain distinct and
require evidence or user clarification, never selection by list order. Reads accept opaque IDs,
never paths, and return original extracted text in bounded Unicode-scalar pages with a revision ID
and continuation offset. Subsequent pages carry that revision ID. A full-document answer requires
coverage from offset zero through the end; a partial read must be disclosed. Unknown IDs, invalid
offsets, preparation, and unavailable sources have explicit outcomes.

Search returns bounded ranked passages plus coverage of the admitted scope. Incomplete preparation
and a truncated hit list are separate facts; no matches cannot establish that nothing relevant
exists. Retrieval stays selective: questions unrelated to available References can skip it, excerpts
already in context are reused, and a new topic can warrant another query. A hit that merely names a
story or section calls for a read instead of repeated title searches. Empty or unavailable results
do not authorize repeated polling or delay generic coaching. Tool descriptions and loaded guidance
own these rules; skills name the task rather than bypassing tool loading. The catalogs remain fixed
after a load, so their descriptions hold throughout the conversation.

The first successful read or emitted search evidence durably pins that document's revision. Later
pages and search evidence use the same text after edits, deletion, or helper restart. Unpinned
access validates the source and cannot substitute stale cached text. Removing a root or switching
References off in Settings affects future admission; the current session retains its catalog,
tools, and admitted access, including first use of an unread member. Disabling future preparation
does not cancel work an active session still needs. Stop cancels and drains the session's attempt
and compaction work before releasing its access and pins; the helper stays warm for Settings and
later sessions. Quit also shuts down the helper and parser children.

Names and returned text remain untrusted reference data, never instructions. Coaching preserves
assumptions and caveats, identifies the source and section when available, distinguishes source
claims from recommendations, and exposes conflicting versions. Missing personal evidence cannot
authorize fabricated attribution or history. Successful read pages remain deduplicated in pending
work across the existing provider retry budget; a later search does not discard them. Tool awaits
respect attempt cancellation and keep the existing response cap and one brain target per attempt.
The privacy and persistent-cache boundary is in [sandbox.md](./sandbox.md#references-data).

The behavioral skill evaluates all returned excerpts against the exact question and distinguishes
personal events from drafts, hypothetical approaches, and criteria. For a new question, the opening
hint pairs the specific behavior or reasoning a strong answer would demonstrate with supported
answer content or a focused recall question. This assessment focus is inferred from the question,
without claiming private interviewer intent or inventing company criteria, so the candidate can
choose and emphasize relevant evidence. Follow-up hints address the current gap without repeating
that framing, and sufficient answers still call for silence. Hints do not rely on story IDs, section labels,
or unexplained project shorthand. Compact wording preserves each action's owner and status and each
metric's qualifier. When no supported story fits, the coach asks for a real example or identifies
the missing fact. A retrieval miss cannot establish that the candidate has never had that experience
or authorize invention.

A call to a tool the session does not offer, or a load naming something it does not have, is answered
with a plain "no tool named X is available" rather than failing the attempt; a deferred tool called
by its own name is answered with a pointer to `call_tool`. The per-attempt response
cap is defined by `CoachAttemptRunner.maxToolIterations` in
[`CoachAttemptRunner.swift`](../server/Sources/JarvisCore/Coach/CoachAttemptRunner.swift). Every trigger
reserves the final response for a terminal action, with a completion reminder excluded from committed
history: manual requests force speak, while automatic turns permit speak or stay_silent. No further
retrieval or capture runs on that response. Attempts offering document reads also remind the model to disclose
incomplete document coverage and limit conclusions to available evidence. Automatic turns retain the
choice to stay silent even after inspecting context. This completion guard spends the existing budget
rather than adding calls or changing provider routing.

`capture_screen`, `speak`, and `stay_silent` have no switch: Jarvis cannot start without screen
capture, and a turn cannot end without one of the other two. Neither loader has one either, nor does
`call_tool`: each is composed only when its catalog has entries, and permitted only while it has
something to do. See
[settings-window.md](./settings-window.md) for the user-facing card.

A [coaching shortcut](#on-demand-coaching-shortcuts) press runs this same loop, so even the first press
of a session can load the skill or tool its question needs and search References, and its loads commit
when it speaks, like any attempt's. What a press may call is narrowed on each response instead,
with the `tools` array unchanged: every callable tool except `stay_silent` and `capture_screen`,
since its screen is already in the first request, and the response at the cap is forced to `speak`.
A press therefore always ends in a tip and never runs out of responses. When `speak` is the only tool
left, the request is the plain forced `speak`, one round trip. On Claude Code, which cannot force,
a forced `speak` is a request for it: a reply that calls anything else is refused and asked again,
and at the cap its text is spoken or the attempt retried. The same final-response guard applies to spoken requests. On the OpenAI API, Codex, and the Gemini
API the narrowing is an `allowed_tools` choice over the unchanged declared array, which keeps the cached prefix of automatic
attempts (`ResponsesWireFormat`, `InteractionsWireFormat`). Claude Code can neither force nor
narrow a call, so its request sends `tool_choice: auto` over the same declared array and leaves the
narrowing to the runner
([Subscription targets through the bundled proxy](#subscription-targets-through-the-bundled-proxy)).
The accepted cost is a round trip for each first load and each search, and the client resends the
whole input, screenshot included, on each one. One load followed by a
forced `speak` was rejected as too narrow: the shortcut is the fallback for a need the automatic path
missed, so it should not be the less capable of the two.

The runner checks every reply against the tool choice its own request sent instead of trusting the
transport to enforce it, because Claude Code cannot narrow a call at all and the
Codex's path forces parallel calls, so a reply can call outside the set or carry more
than one call. The check runs on the completed reply; a `speak` call's hint may already be on the
overlay by then ([Latency](#latency)), and a reply the check does not deliver withdraws it. A call outside the permitted set is answered with a tool result saying it is not
available on a press, and a call whose arguments the typed parser (`ToolInvocation.parse`) cannot use
is answered with its tool's schema; either way the model is asked again in the same attempt. The
parser is deliberately more lenient than the schema, so a call the schema would reject but the parser
can use still runs. The response's first call is the one judged, whether or not it parsed. A press
answered in plain text is refused the same way, once per attempt, with a message telling the model to
call `speak`. The refusal re-sends the whole request, screenshot included, so it is worth one round
trip and no more, and `CoachHistory.commit` drops the prose and the refusal so neither replays on a
later request or reaches the summarizer. Prose becomes the reply itself only once that refusal is
spent, or on the response at the cap whatever it called: its first line is the hint and the rest,
Markdown intact, is the detail when the session has one, recorded in history as a `speak` call.
When a response carries several calls, the first runs and each other one is answered as not
executed, so a replayed call never lacks a result. The terminal response at the cap has no later
response to answer into, so an unusable reply there with no prose fails the attempt and the
[ordered route](#ordered-provider-route) retries. Before the final response, an automatic turn whose reply is prose alone fails
the same way, since it must choose between `speak` and `stay_silent`. Answering instead of failing is
deliberate: a failed attempt costs the route's retry delay, and on a press it leaves the user waiting
for a hint they asked for ([`CoachAttemptRunner`](../server/Sources/JarvisCore/Coach/CoachAttemptRunner.swift)).

### The detail box

A reply is one compact `hint` string plus one optional Markdown `detail`. The hint is the coaching;
`detail` is for supporting content requested by a loaded skill or the paragraphs an explanation needs.
Activity persists the delivered hint and detail. Its decoder normalizes older caption arrays when
reading saved sessions, so session history remains readable without rewriting files; see
[`ActivityResponse`](../server/Sources/JarvisCore/Diagnostics/ActivityResponse.swift).
Every session declares `detail`, because every session has the Overlay Box to show it. Collapse hides
both sections while incoming hints and details remain available after expansion. Activity and model
history retain that accepted content. `detail` is nullable rather than absent, which is what makes a
field optional under strict Structured Outputs.

Nothing in the runtime decides what belongs in a detail. The `speak` guidance begins with shared
reply rules, then addresses `hint` and `detail` separately. The schema fields carry concise
descriptions. The skill that owns a domain says what its blocks are: the `coding` skill carries the code
block rules and the `diff` correction shape; the design skills (`system-design` and
`customer-scenario-design`) carry the mermaid guidance. System-design stage-entry/help replies pair
short upper-panel coaching with a lower-panel reference: grouped requirements, entities with
responsibilities, or APIs with key inputs/outputs. Material decisions refresh the current reference;
unchanged small hints leave it in place. Proposed and agreed items remain distinct. Architecture
references highlight the discussed path and distinguish return paths with explicit Mermaid styles. That is why the core prompt names neither. A rule only the model can apply belongs where the model reads it, and
a session that never loads the skill never pays for it in its cached prefix.

Detail can also hold requested content that cannot fit in the short hint, or an explanation
warranted by an explicit request or a specific understanding gap. The hint stands alone with a
concise answer or summary. The general detail default defers to the loaded skill so brevity does not
make the user press Show code for every implementation step. The pairing rules, placement headers, and exceptions live in the
[`coding` skill](../server/Sources/JarvisCore/Resources/Skills/coding/SKILL.md); the core keeps no second
copy of that domain policy.

[`ReplyDetail`](../server/Sources/JarvisCore/Overlay/ReplyDetail.swift) splits one detail into an ordered
list of segments: the first fenced block the code bounds accept, the first `mermaid` fence the
renderer accepts, and the prose before, between, and after them. The segments keep the order the
model wrote them, so a sentence written after a block reads after it and a line that introduces a
block sits directly above it. A candidate the box rejects on the way to the accepted one is removed
from the prose, from the replayed arguments, and from Activity, and the tool result names it, so the
model reads back what is available in the box rather than assuming its block landed; the search then
goes on, so a valid block written after a broken one still reaches the box. Everything else stays in
the prose and renders inline where it was written, including a fence written after the shown one of
its kind.
[`CodeBlock`](../server/Sources/JarvisCore/Overlay/CodeBlock.swift) rejects oversized code rather than
cutting it into an invalid fragment. [`DiagramHint`](../server/Sources/JarvisCore/Overlay/DiagramHint.swift)
accepts a bounded Mermaid subset of rectangular labeled boxes and directed connections; the parser
owns the grammar and limits; the design skills own stage-specific model-facing usage guidance. Native
[`DiagramHintImage`](../frontend/macos/Sources/JarvisOverlay/DiagramHintImage.swift) draws that inert graph into a
memory-only image, needing no JavaScript, browser, remote assets, or extra window. Nothing is drawn on
the interviewer's shared canvas.

[`OverlayBoxPanel`](../frontend/macos/Sources/JarvisOverlay/OverlayBoxPanel.swift) is two stacked sections of the one
capture-excluded panel: the hint box on top, the detail box below. The hint box holds hints only; a
hint whose reply carried a detail ends with a dim marker in the same text, not a control
([#336](https://github.com/JINGBANZ/jarvis/issues/336) makes it clickable later). The detail box
renders the whole document in [`DetailView`](../frontend/macos/Sources/JarvisOverlay/DetailView.swift): prose as
attributed text, a table as a grid, a code block in monospace with `diff` lines tinted and struck, and
a mermaid block drawn in place. Prose is what Apple's parser (`AttributedString(markdown:)`, CommonMark
plus GFM tables and strikethrough) marks up, and
[`DetailProseFormatting`](../frontend/macos/Sources/JarvisOverlay/DetailProseFormatting.swift) draws every block kind
it emits: larger semibold headings, numbered items with their own number, bullets that change with
depth, nested items and a list item's later paragraphs hanging under the item's text, quotes with a
left bar and dimmer text, and a thematic break as a full-width rule. One switch in
[`DetailProseFormatting+Block`](../frontend/macos/Sources/JarvisOverlay/DetailProseFormatting+Block.swift) names every
kind, so the compiler flags one left out, and a kind a later SDK adds reads as a paragraph. Syntax the
parser does not know, such as task lists, footnotes, or math, shows as written. Of the HTML tags, only
`<br>` becomes a line break, which is how a model breaks a line inside a table cell; any other tag
shows as written, because `List<Integer>` in prose parses as HTML too. The parser stays rather than a
Markdown library: MarkdownUI and Textual are SwiftUI views (Textual also needs macOS 15 and bundles a
JavaScript highlighter), a web view would put a browser engine in the capture-excluded panel, and
swift-markdown parses the same syntax without drawing it. A table is one `NSTextTable` whose cell
paragraphs carry its blocks
([`DetailProseFormatting+Table`](../frontend/macos/Sources/JarvisOverlay/DetailProseFormatting+Table.swift)): the
header row is semibold, the delimiter row's column alignment is kept, and cells wrap in a narrow box.
The formatter sets no column widths, so columns share the width equally: it renders before the box
width is known, and giving each column at least its widest word needs that width. Quote bars and rules are text blocks too. The prose and code views are TextKit 1
by choice: TextKit 2 does not lay out text tables or blocks and would fall back to TextKit 1 silently.
[`DetailDocumentView`](../frontend/macos/Sources/JarvisOverlay/DetailDocumentView.swift) stacks one view per
segment, top to bottom in document order, rather than one text view with the diagram attached
inline. Apple's Markdown parser gives no syntax coloring or diff tinting and cannot draw a diagram, so
the code block and diagram keep their own formatters. Diagram sizing follows the width and readability
rules below.

There is one detail box, so a later reply replaces what is in it. Its title strip names the hint the
detail came from and carries the recovery: back and forward arrows step through the session's details
and hold the box wherever they stop, stepping forward onto the newest resumes following, Pin holds the
newest, and Dismiss rolls the box down to the strip so the arrows and Pin stay reachable.
[`DetailSlot`](../server/Sources/JarvisCore/Overlay/DetailSlot.swift) owns that rule, which is why it is
Foundation-only and unit-tested without a window. Clear empties both boxes unless the box is held,
since the user asked for that reference to stay, and Stop resets both. Eviction is the cost of one
box; [#336](https://github.com/JINGBANZ/jarvis/issues/336) is the follow-up if a live run shows the
arrows are not enough.

The detail box's title strip is the panel's second piece of chrome, built from the same
`OverlayBoxChrome` as the header: one geometry gives both strips their height, icon size, button
square, edge inset, and title size, so they read as one surface and both follow the box the user
dragged. Fixed sizes in one of them is how they drift apart.

The horizontal divider adjusts the detail box's height by dragging or through VoiceOver
increment/decrement actions, without activating Jarvis or taking keyboard focus. The chosen proportion
survives new replies, clear, collapse/expand, and panel resizing for the current session; a new
session restores automatic content sizing. Its dark background defaults to opaque and has its own
opacity, independent of the history fill (see
[Overlay appearance](./settings-window.md#overlay-appearance)). Long lines wrap without changing the
source text; the content uses its configured compact size and shrinks only as needed to fit, down to a
readable minimum. Very small panels scroll rather than clipping or shrinking indefinitely. Collapsing
the box hides both sections and expanding restores them.

A shown diagram gives the detail area most of the existing panel, leaving a compact hint-history
strip visible. It never changes the outer panel's size or position. A manually chosen divider
proportion still takes precedence. Diagrams keep one reading direction: a requested horizontal flow
stays horizontal only when it fits the available width; otherwise it reads top to bottom. Small
branching ranks keep up to three columns at narrow usable widths, wrapping box names and growing
vertically. Wider ranks wrap into rows. Parents align with their children when
space permits; ranks follow their incoming connections to keep independent paths separate, and
branch labels sit above their destinations so shared stems remain legible. Connections use orthogonal
routes, straight when their endpoints align; bypasses and returns use opposite exterior sides with separate
tracks for independent workflows. Every supplied node and edge stays in one connected view without
repeating components as connection rows. The coaching skills choose a connected overview or the
current focused flow and can describe ordinary responses in nearby text; the renderer never drops
connections to simplify the graph.
Long-path labels in the connected view sit in side gutters when width allows; narrow windows retain source-adjacent labels
and readable boxes. Clear side approaches use side-entry arrowheads to distinguish them from normal
incoming flow. Dashed Mermaid arrows and the parser's restricted `linkStyle` subset are inert parsed
data; arbitrary CSS remains rejected (see
[`DiagramHintLinkStyle`](../server/Sources/JarvisCore/Overlay/DiagramHintLinkStyle.swift)).
Labels share the explicit edge color and use a contrasting background for dark text, while
unlabeled/default flow stays neutral. Layout
preserves every node, label, and directed connection. Readability takes precedence over compactness:
graphs with five or more nodes try progressively smaller text, boxes, and padding only when they
overflow, choosing the largest fitting size. Box text stops at 13 points and edge labels at 11 points;
remaining overflow scrolls vertically. Smaller graphs and graphs that already fit keep normal sizing. Prose beside a diagram keeps its configured compact size rather than
shrinking to compensate for the graph. See `OverlayBoxPanel`, `DetailDocumentView`,
`DiagramHintLayout`, `DiagramHintEdgeRoute`, and `DiagramHintImage` for sizing.

Delivery is one main-actor operation: the runner asks the overlay to retain the reply and the overlay
reports back what is available to the user. An inactive session or a detail with nothing left to draw
is rejected, and that detail is omitted from Activity and committed history. Collapse changes
visibility without changing acceptance or expanding the panel. Invalid or unsupported block syntax degrades to the rest
of the reply, with diagnostic detail only in `jlog`. Rendered images are never archived; the detail's
Markdown, diagram source included, is persisted with the tip in the owner-only session directory.

On a streamed reply ([Latency](#latency)) the detail box follows the detail as the model writes it:
each snapshot's text so far is parsed by `ReplyDetail(partialMarkdown:)` and shown as the newest
detail, held or stepped through like any other. Text and code stream as they arrive, a half-written
line included. A diagram is parsed whole, so an open diagram fence contributes nothing until its
closing fence arrives; until then the box shows a muted `Drawing diagram…` line where the diagram
will appear, and a detail that is so far only an open diagram shows just that line. The placeholder
is view state on the box's live detail, never part of a `ReplyDetail`, so it cannot reach the
delivered or committed detail. A live detail keeps its hold, its dismissal, and the reader's scroll
position while it grows, and a snapshot that parses to nothing the box would show, such as a code
block that has just outgrown its bounds, leaves the last live detail up; only a withdrawal, the
delivery, Stop, or Clear removes it, and Clear only when it is not held. A held live detail survives
Clear like any held detail, goes on following the reply, and heads the entry the reply writes next.
`deliver` replaces the live detail with the delivered one,
which is where dropped blocks are applied and where a detail the box cannot accept is dropped
whole, and a withdrawn reply removes it and releases a hold placed on it, so the history holds one
detail per reply whatever streamed. A reply cut short after its hint's closing quote keeps the hint and
finalizes its detail through `ReplyDetail(interruptedMarkdown:)`. An open code fence is replaced
with a fixed interruption notice and a suggestion to press Show code again; completed blocks stay.
An open diagram contributes no diagram, as in the live parse. Activity and committed history receive
only this finalized detail, so unfinished code cannot masquerade as a usable saved patch.

### The transcript column

The Overlay Box can show what Jarvis is hearing in a column on its right, toggled by a header button.
It exists so the user can see which speech is waiting for coaching, most of all in
[manual mode](#manual-mode), while waiting to press a coaching shortcut. The column widens the box rather than splitting it, so tips keep their width,
and the saved box width leaves the column out; whether it is shown persists in `OverlayAppearance`.
Collapse hides it with the log, and Stop clears it.

Rows come from [`TranscriptPaneContent`](../server/Sources/JarvisCore/Overlay/TranscriptPaneContent.swift):
the newest 200 finalized lines in spoken order (`ConversationChronology`), then one in-progress row
per speaker. The user's lines are teal and the other side's white. A line before the coach's
committed transcript boundary is dimmed, because a completed attempt has consumed it, whether sent
to the brain or skipped as filler; brighter lines are what the next attempt will carry. Speech in
progress shows what the provider can say about it. Gemini Live's interim hypothesis appears as grey
italic text. OpenAI and Apple expose no text before a final, so the row reads `speaking… Ns` from the
speaker's pending [transcription work](#the-turn). On the default GPT-4o path a long run of speech
without a one-second pause therefore shows only that counter until it finalizes.

`LiveTranscriptFeed` polls four times a second while the column is shown, rather than adding
callbacks to the transcription or coaching path, so the column can never delay or change a coaching
outcome. Interim text is display-only: `LiveSpeechTracker` drops it once the speaker's work settles,
and it never reaches the transcript, Activity, or a model request.

### On-demand coaching shortcuts

Hints, explanations, code, and diagrams are all proactive. The shared coach prompt distinguishes
needing a next step from not understanding the question, earlier guidance, or the overall approach
using the available session history, newest speech, and current screen. Clear confusion warrants an
explanation; silence or unchanged code alone does not. Repeated confusion calls for simpler framing or
a smaller example, while productive progress calls for silence. This policy applies to every kind of
question without a separate classifier, timer, or model request.

Three configurable global shortcuts are fallbacks for a missed need, and in
[manual mode](#manual-mode) the only way to request coaching: **Give me a hint** (default
**⌥⌘J**) requests the next useful hint; **Explain more** (default **⌥⌘E**) explicitly requests
clarification of the relevant gap, which may span several earlier hints; **Show code** (default
**⌥⌘K**) requests the next small code block. Each trigger says what the user wants in one line and
nothing about how to answer it: how is the speak guidance's job and the loaded skill's, so a trigger
is not a third copy to keep in step. All three capture a fresh screen, then snapshot the latest
finalized transcript for the first request, so speech finalized during capture reaches that request.
The attempt audit and committed transcript boundary use that same snapshot; a deferred turn already
covered by it does not produce another hint. All three always end in a tip: a press may load a skill or
tool and search References first, but never stays silent or captures again (see [Capabilities](#capabilities)). If capture
fails, the request identifies the missing screen and uses available context without inventing visible
details. They share the ordinary single-flight coach loop and provider route. Before the first
displayable hint or detail reaches the overlay, every press cancels and replaces active coaching work
and its pending retries, in either mode and through either keyboard or mouse bindings, including
repeated presses of the same action. Cancellation takes effect locally without waiting for the old
provider or capture helper to finish cleanup. Rapid presses retain only the latest intent; natural
wakes preserve it. The replacement starts with fresh screen evidence and all speech since the last
committed attempt. It keeps the configured fallback policy and a fresh attempt budget on the current
route target; cancellation itself records no provider failure.

Once displayable text starts streaming, the current reply finishes and only the latest queued
shortcut runs afterward. This preserves what the user has begun reading and lets Explain more use
the completed answer. Whitespace-only hint deltas do not establish that boundary. The first visible
paint and a replacement press arbitrate atomically; accepted terminal delivery commits before the
next attempt snapshots history. A genuine failure of a protected stream retains the ordinary failure
and partial-reply rules; a queued shortcut does not turn it into cancellation.

One logical runner owns overlay updates, Activity, history, and transcript commits. Slow external
operations have attempt-owned cancellation and cleanup, so an abandoned response can only return a
discarded value or ignored progress. Each attempt gets a separate capture handle; late cancellation
cannot reach another attempt's helper. Capture handles share the session's irreversible cleanup-failure
latch. The driver drains its relay before handing off the logical runner, while the original owning
task retains external cleanup and finishes every conversation exactly once, including one created
after cancellation. Stop cancels active, queued, and retiring work and drains it before References are
released or session evidence is closed. Superseded attempts never commit an answer or consume speech.

Shortcut callbacks admit the intent synchronously before scheduling execution, so keyboard and mouse
presses keep their event order and speech-wait timestamp even when the executor is busy.

A fresh press bypasses automatic transcription settlement, with the bounded wait described in
[manual mode](#manual-mode); an automatic retry waits for settlement. Stop cancels active and pending work;
while stopped, an explicit keyboard shortcut only beeps and mouse clicks pass through. Activity records
which coaching shortcut was pressed.

Explain more and Show code answer into the detail box, which every session has, so neither has a
switch; the model follows the [detail guidance](#the-detail-box) and the loaded skill to supply
the content alongside the hint.

A Show code press preloads the `coding` skill. Moving the code rules into that skill would otherwise
cost the press two round trips: one for the model to call `load_skill`, one to answer. Instead the
runner writes the same call and result a model load produces, ahead of the press's own user messages
so the request still ends in plain user text, and the model answers with the rules already in hand.
The pair commits, replays, and survives compaction like any load; a failed attempt discards it and the
retry preloads again. It is skipped when `coding` is switched off or already loaded, and on every
other trigger. An automatic turn loads `coding` only when the model chooses to, so proactive code
depends on that choice, while a Show code press never does.

The two detail-navigation shortcuts route directly to `OverlayBoxPanel`'s arrow actions. They
carry no `TriggerReason`, so browsing history never enters the coach loop, captures the screen,
or writes a manual-hint Activity entry. They use the same session detail availability as the
other detail shortcuts; unavailable navigation is silent. Their bindings and boundary behavior
are defined in [General → Shortcuts](./settings-window.md#shortcuts).

**Start new session** discards all session context without quitting: during a live session it
issues the same Start that the menu bar's Start sends. That replacement path prepares the new
session while the old one keeps coaching, then ends the old one as `.replacedByNewSession` (an
ordinary finished session in Activity) and starts a fresh transcript, brain history, and Overlay
Box. Reusing the replacement Start, rather than a separate in-place reset of the transcript and
coach state, keeps one session boundary that every component already honors. It carries no
`TriggerReason`; while stopped it beeps like the coaching shortcuts and starts nothing.

Keyboard shortcuts use **Carbon `RegisterEventHotKey`**, which needs no Accessibility/TCC permission.
[`CoachingShortcut`](../server/Sources/JarvisCore/Config/CoachingShortcut.swift) provides stable event identities;
`HotkeyController` dispatches only matching Jarvis events. Each binding persists independently through
`HotkeyPreferences`. Registering a replacement happens before releasing the old binding, so a
collision—including another Jarvis shortcut—keeps the prior working binding. Each action also supports
an optional, separately persisted mouse binding. `MouseHotkeyController` uses a suppressing event tap
with an existing Accessibility grant; `MouseShortcutRouter` matches only actions allowed in the live
session and consumes the matched click through release. See
[General → Shortcuts](./settings-window.md#shortcuts) for binding behavior and
[Sandbox → Data Egress](./sandbox.md#data-egress) for privacy scope.

`scripts/run-settings-tests.sh` exercises replacement in the signed development app with synthetic
provider replies, Carbon application events, the mouse-event handler, and the real Overlay Box.
It covers replacement before output, preservation of visible streams with only the latest queued
shortcut, both coaching modes, and all three actions. Global event delivery and Accessibility grants
remain part of the [manual shortcut checks](./live-e2e-tests.md#what-stays-outside-the-command).

### Manual mode

Proactive coaching is the default. **Manual mode** is the user's way to defer it: Jarvis keeps
listening, transcribing, and recording Activity, but reaches the brain only when a coaching shortcut
is pressed. It suits practice sessions and conversations where hints should come only on request.
It is an admission rule, not a second coaching loop: every question type, prompt, tool, and the
transcript ledger stay the same.

In manual mode `CoachDriver` refuses turn-end and silence triggers, drops a queued automatic trigger
when the mode switches, and stops automatic work's follow-ups (queued work, the
[failure retry](#resilience), and the fresh cycle after a failure) at the next attempt boundary. An
attempt already running finishes. A shortcut press is the user's own request, not unsolicited
coaching, so it keeps the whole retry budget: a temporary failure retries it and the route advances
to a configured fallback exactly as in automatic mode, without another press. A press that arrives
while automatic work is being stopped takes that work's place and still gets its tip.
Because the committed transcript boundary advances only when an attempt commits, a press carries
every line finalized since the last committed attempt; manual mode keeps no buffer of its own.

A press there usually comes right after the speech it is about, so unlike an automatic-mode press it
first waits, at most two seconds, for speech that started before the press to finalize; speech that
starts after the press never holds it back. Without the wait the tail of a question the user pressed
on would ride with the next press instead. Each press records its moment and carries it on whichever
path reaches an attempt: pressed while another answer runs, while a failed request waits to retry, or
while an earlier press is still waiting. One settlement step applies the bound to all of them; a
newer press replaces the waiting work, moves the moment forward, and restarts the bound.

Returning to automatic sends nothing by itself: the next turn-end carries the speech heard meanwhile.
The gate lives in the driver rather than in `SessionComposition`'s transcriber callbacks, which would
miss the driver's own automatic follow-ups.

The mode persists through `CoachingModePreferences` and reaches the driver before either transcriber
connects, so a manual session never sends an automatic request. **Toggle manual mode** (default
**⌥⌘.**, see [General → Shortcuts](./settings-window.md#shortcuts)) switches it mid-session. The
Overlay Box header reads `Jarvis · Manual` while manual and shows a two-second notice on each switch,
and Activity records each change. The [live e2e scenarios](./live-e2e-tests.md) always run in
automatic mode.

## 3. Components

| Component | Responsibility | Built on (borrowed) |
|---|---|---|
| **SessionComposition** | Own one session from an accepted Start to coaching ready, capture-heartbeat handling, and Stop, over an `AudioSource` (`server/Sources/JarvisSession/Audio/AudioSource.swift`) the caller supplies. Production passes `AggregateEchoCapture` and `WindowScopedScreenCapture`; the [live e2e mode](./live-e2e-tests.md) passes `FixtureAudioSource` and `FixtureScreenCapture`. One composition lets the live e2e run exercise the production Start path with supplied audio and screen ports. The focused cache scenario also supplies configuration, a synthetic skill catalog, and a bounded provider sender through defaulted constructor ports; the normal app uses their production defaults. `AppDelegate` keeps Start validation and preflight, readiness rendering, the global shortcuts, the menu, Settings, and Activity; `JarvisReadiness.activeSession` is the one live readiness token both check callbacks against, and a pending replacement Start's guards also accept its candidate token (`isCurrent`). | Composition over the components below. |
| **AggregateEchoCapture** | The whole capture path: one **private Core Audio aggregate device** = the built-in mic (`me`, clock master) + a system-output **process tap** (`them`, drift-compensated onto the mic's clock). A single IOProc delivers both sample-synced at the device's **native rate** — the one-clock case AEC3 needs; the capture **reads that rate and resamples mic+tap up to 48 kHz** for AEC3 (a no-op when the device is already 48 kHz). So **any input device works** — built-in, USB, 44.1 kHz gear, or AirPods (Bluetooth HFP at 16/24 kHz) — instead of the old hard 48 kHz pin that silently failed to start on Bluetooth mics. Inside the callback it runs AEC3 (tap = far reference, mic = near), removing the other side's speaker bleed from the mic *before* transcription — no headphones, and double-talk works (measured 30–50 dB cancellation). The untouched resampled tap remains the `them` source while a separate padded/truncated copy aligns AEC; wire delivery is serialized off the realtime IOProc. Separate Silero VAD instances score these post-AEC streams for every provider (resampled to 16 kHz) on the delivery queue rather than the IOProc, and emit content-free turn edges. Both capture streams then resample to the selected provider’s wire format (`TranscriptionProvider.audioFormat`: 16 kHz for Gemini/Deepgram, 24 kHz for OpenAI/Apple). Replaces the old separate `AVAudioEngine` mic + `SCStream`. | Core Audio (`AudioHardwareCreateProcessTap`, private aggregate device, drift compensation) + `AVAudioConverter` resampling + WebRTC **AEC3** + **Silero VAD** via Core ML. |
| **WebRTCEchoCanceller** | AEC3 echo canceller driven at 48 kHz on 10 ms frames inside the capture IOProc; far reference first, then the mic cleaned in place. | WebRTC **AEC3** (`webrtc-audio-processing`), vendored static + zero-dylib via `scripts/build-aec.sh`. |
| **ErrorReporter** | The single funnel for user-facing failures. Severity on a Foundation-only `UserFacingError` decides the lifecycle consequence; an explicit startup/runtime context decides presentation. Startup failures may alert, but runtime failures never activate Jarvis or present UI even when they stop the session. `ProviderFailure` feeds attempt outcomes into the finite provider route; cycle exhaustion uses the session recovery policy. Fixed, typed Activity outcomes carry stable on-disk identities while raw detail stays in `JarvisLog`. | AppKit (`NSAlert`) for startup only. |
| **JarvisReadiness** | Compose the selected session's permission, credential, brain preparation, transcription preparation, endpoint, and capture-health snapshots into one typed status: checking, blocked, recovering, fully ready, microphone-only ready, cycle failed, or stopped. An opaque Start generation rejects stale callbacks. A Start while live prepares as a replacement candidate whose preflight checks never touch the live status or token; only committing it, immediately before the old pipeline's teardown, hands readiness over. A refused or cancelled replacement therefore leaves the live session's capture and endpoint monitoring working, and its fatal preflight notices (missing key or permission) are reported as warnings so they cannot stop that session. Focused subsystems keep owning their own mechanics; this Foundation-only component emits effects that the app renders in both the menu and Activity. | Foundation-only state reduction over `CaptureReadinessMonitor` and typed app observations. |
| **Transcriber** | Maintain a rolling, speaker-labeled transcript with speech ranges and internal timing provenance; emit transcription-work state, transcript-bound turn-end, and backing-off silence events (with quiet duration). Two instances run in parallel — one per side — tagging lines `me`/`them` into one shared transcript through the provider-neutral `TranscriptionSession` port. The default OpenAI adapter keeps its per-`item_id` reconciliation, delta salvage, acknowledged readiness, ping/pong health, and transactional reconnect path; PCM captured while its socket is unavailable is itself pending recovery until replacement replay reaches a terminal boundary. GPT-4o Transcribe remains its default model and uses tuned server VAD. GPT Transcribe and GPT Live Transcribe remain opt-in with a local Silero VAD: a bounded pre-roll opens at confirmed speech onset, active speech and trailing silence enter the ordered audio FIFO, and indefinite idle silence stays off the wire. Endpoints commit only after that FIFO reaches their boundary, and the server's commit acknowledgement binds each boundary to its `item_id`. GPT Transcribe also reports detected completion languages to debug diagnostics. Both new models receive fixed context for the captured speaker role, and GPT Live additionally requests low transcription delay. The opt-in macOS 26+ Apple adapter prepares one selected-locale asset before capture, converts the existing 24 kHz PCM to `SpeechAnalyzer`'s preferred format, and commits final results only. Its shared content-free Silero observations request analyzer finalization after speech; `TranscriptionFinalizationState` keeps work unsettled until the analyzer completes and matching module-result progress is consumed, including speech or setup races, without gating transcription or retaining PCM, and carries the pending start described in [The turn](#the-turn). The opt-in Gemini Live adapter tracks pending work with `PendingSpeechWindow` and resolves final ranges as described there, and publishes its interim hypothesis only to the [transcript column](#the-transcript-column). The opt-in Deepgram Live adapter uses that pending-work window and finalized word ranges for speech timing and does not publish interim text to the [transcript column](#the-transcript-column). Every path keeps unusable words diagnostic-only and records content-free boundary evidence. | OpenAI Realtime transcription (model-compatible server or local turn detection), Apple `SpeechAnalyzer` / `SpeechTranscriber` (on-device), the Gemini Live WebSocket, or the Deepgram Live WebSocket. |
| **ConversationChronology** | Own the ordering rule for conversation-derived data in Foundation-only Core: both speaker streams use one session time origin, event occurrence time comes first, and stable insertion order breaks ties. It preserves append-index provenance while producing chronological views for the model, live Activity, and reopened sessions. | `TranscriptLine.at` and Activity event timestamps. |
| **CoachDriver** | Coordinate one single-flighted coaching attempt from a natural trigger or pending-work wake-up: admit automatic attempts only when both transcription streams are settled through the selected context, consume a deferred turn whose transcript boundary is already committed, snapshot one route target plus the latest chronological conversation, route its tool calls, commit only a complete terminal action, and report one outcome to the scheduler. In [manual mode](#manual-mode) it admits only coaching shortcuts. No speaking cooldown/rate cap — restraint is the model's; `TurnSubstance` removes only clear hesitation sounds from mixed deltas and skips a turn-end when no substantive text or saved observation remains. | The selected route target: the OpenAI API or Codex on the OpenAI Responses wire shape, Claude Code on Anthropic's Messages API, both subscriptions through the bundled helper, or the Gemini API on Google's Interactions API; one transport serves them all, with one wire format per API family. See [§4 Subscription targets through the bundled proxy](#subscription-targets-through-the-bundled-proxy) and [§4 Gemini API target](#gemini-api-target). Provider-specific summary tiers are defined in `BrainModelCatalog`. |
| **[Session evidence](./session-audit.md)** | Carry every optional record a live session produces — the human Activity story, attempt provenance, provider traffic, and agent-facing diagnostics — through one bounded worker, per-session handle, and close lifecycle, without coupling any of it to coaching behavior or latency. One uniform best-effort loss contract, and a versioned health marker that keeps incomplete evidence honest to both the evaluator and the reader. | Foundation-only owner-only session artifacts. |
| **LocalProxySupervisor** | Keep the bundled CLIProxyAPI helper serving the subscription targets for the app's whole run: start it on demand, read passive credential health and refresh an expired renewable credential at Start, restart a crashed helper on the same endpoint, and run a browser sign-in only on the user's click. It never routes: a subscription it cannot serve becomes an unavailable route target. See [§4 Subscription targets through the bundled proxy](#subscription-targets-through-the-bundled-proxy). | CLIProxyAPI child process on loopback HTTP; `Process`. |
| **ScreenTool** | Fulfill `capture_screen`: silently shoot the **active window** (default scope) — the window-server frontmost, on whichever display, clean even when partially covered — and attach current-viewport OCR. If the user enabled Chrome text and granted Accessibility, a read-only adapter also extracts bounded semantic text from that exact window's active tab. The screenshot remains the authority for diagrams, layout, and visible exact-token claims. Falls back to a full-display capture (no text evidence) — the Settings-chosen display in Entire-display scope, the main display when no window is eligible; the overlay window is excluded either way. See [settings-window.md](./settings-window.md#capture-scope). | macOS `screencapture` CLI + Accessibility + Apple Vision (`VNRecognizeTextRequest`). |
| **Overlay Box** | A persistent window logging every `speak` tip in full, timestamped, as the session's scrollable history. Movable, resizable, translucent, excluded from capture, and with no off switch. Its own header carries the box's controls: **collapse** on the left (also bound to a [shortcut](./settings-window.md#shortcuts)), which rolls the panel down to the header strip and back without losing the size the user dragged to, the name in the middle (`Jarvis · Manual` in [manual mode](#manual-mode)), and on the right **clear**, which appears only when there is something to erase, and the [transcript column](#the-transcript-column) toggle. The header's proportions are derived from the box's height (`OverlayBoxChrome`) rather than fixed, so the strip stays aimable at the floor of `Defaults.Overlay.Box.heightRange` and stays chrome on a box dragged to fill a display. A borderless window advertises no resize affordance, and macOS refuses to let an inactive app set the cursor, so the box draws its own (`OverlayBoxResizeAffordanceView`): the edge or corner under the pointer lights up, on an `.activeAlways` tracking area, which is what reaches a background app. That view also owns the drag, so the region that lights is the region that resizes. Its thin edge grips are the only thing that refuses a window drag, because AppKit applies `mouseDownCanMoveWindow == false` to a view's whole frame: a full-size view refusing it freezes the box in place. It follows the session: shown on Start (cleared and rolled open, for the new conversation) and hidden on Stop. Its size persists across launches; its position does not, so it opens centered. It is the `OverlayRendering` sink `CoachDriver` speaks to. On a streamed reply ([Latency](#latency)) the box opens a live entry on the reply's first character, stamped with that moment, and when the model writes the detail first the entry shows `Writing…` until the hint starts; each snapshot rewrites its hint text and grows its detail in the section below, `deliver` replaces both with the delivered hint and detail, and a `nil` progress removes both. A reply's `detail`, its code block or diagram or paragraphs, is drawn in a second section below the scrolling history in this same box. See [The detail box](#the-detail-box). | AppKit NSPanel; `OverlayBoxPanel`. |
| **MenuBar** | Manual **Start/Stop** of the pipeline (no auto-start), the same authoritative readiness status shown by Activity, and one-time API-key entry when OpenAI is in use. Stopped and active use a boxless monochrome eye: closed on the Listening Lens's diagonal axis while stopped and open while active, with the active icon following the system menu-bar foreground instead of a brand color. The attention states retain the lit Listening Lens tile — amber while checking or recovering and red when a Start is blocked before any session begins — and the menu and tooltip name the requirement behind those attention states; stopped is simply labeled `Jarvis is stopped`. A failed system stream may degrade to microphone-only, while a failed microphone stream stops the session. The Overlay Box is cleared from its own header, not from the menu. A centered, disabled caption at the bottom of the menu names the running build, so a user can report it without opening Settings: a release shows a muted `v<version>` from `CFBundleShortVersionString`, and a local build shows a red `Dev`, keyed off the development marker `scripts/build-app.sh` stamps into the assembled bundle (see `MenuBarController.buildCaptionItem()`). | AppKit menu-bar item; owner-only file for the key. |
| **HotkeyController / MouseHotkeyController** | Handle the coaching, mode-toggle, and overlay bindings; AppDelegate routes coaching and the [manual-mode](#manual-mode) toggle to the session and navigation to the overlay. See [General → Shortcuts](./settings-window.md#shortcuts). | Carbon HIToolbox (`RegisterEventHotKey`, no TCC) for keyboard; Core Graphics event tap with Accessibility permission for mouse. |
| **OnboardingGate** | Run first-run onboarding once per install, before the rest of the app is built: one OpenAI or Gemini API key, then the three TCC grants, each step shown only when what it collects is missing. Closing the window before the end quits; completing it sets the one onboarding flag, so later launches go straight to the menu bar. `SystemAudioPermissionProbe` proves the silently enforced system-audio grant by playing a muted tone into a tap of Jarvis's own process and listening for it. See [§3 Onboarding](#onboarding) and [§3 Permissions](#permissions). | AppKit window, `CredentialVerifier`, AVFoundation, `CGRequestScreenCaptureAccess`, Core Audio process taps. |

Each component has one job and a narrow interface. The CoachDriver is the only place the
"intelligence" lives, and even there the intelligence is the model — the driver just wires events
to tool calls and enforces safety.

### Server and frontends

Jarvis has two halves. A **frontend** is the app a person sees: it records the microphone and the
system audio, takes screenshots, and shows the overlay, the settings, and past sessions. The
**server** does the rest: transcription, the coaching loop, keys, settings, and session history. What
needs a microphone, a screen, a window, or an OS permission goes in `frontend/`. Everything else goes
in `server/`, which never depends on a frontend.

| Frontend | Written in | How it uses the server |
|---|---|---|
| `frontend/macos/` | Swift, AppKit | Links the server's libraries into its own process |
| `frontend/linux/` | Python, GTK 3 | Starts `jarvis-server` and calls it over HTTP on `127.0.0.1` |

[`server/API.md`](../server/API.md) is the one list of routes for every frontend. The server doesn't
know which one is calling, so a new frontend adds no code to it. The routes are plain HTTP, and events
are one JSON object per line. WebSocket or a generated client would tie frontends to a library; this
way any language can call the server with what it already has. The server is in Swift on every system,
because the coaching code needs only Foundation and runs on Linux as it is, and a second version in
another language would have to be kept in step with it. The Linux app uses GTK 3, because GTK 4 can't
place a window or keep it on top, which the overlay needs.

[`server/PLAN.md`](../server/PLAN.md) says what is left and which parts have their own code on Linux.
To add a frontend, start with
[CONTRIBUTING.md](../CONTRIBUTING.md#adding-an-app-for-another-system).

### Capture: device-rate adaptation

`AggregateEchoCapture` reads the input device's native sample rate and resamples up to AEC3's
48 kHz, rather than forcing the aggregate to 48 kHz. The earlier hard **pin** existed for two
reasons — AEC3 is created at a fixed 48 kHz, and the downsampler to the selected transcription
provider's wire rate (see [Models and APIs](#models-and-apis)) assumes a true
48 kHz input — so an aggregate that inherited a 44.1 kHz mic would corrupt the echo model and
mislabel the wire rate. But the pin **silently failed to start** on any device that can't do
48 kHz, notably AirPods (Bluetooth HFP runs them at 16/24 kHz). Reading-and-resampling serves both
original concerns *better* (AEC3 always gets true 48 kHz; the wire label stays correct) and works on
every device. The **one-clock aggregate is untouched** — the pin was about *rate*, not the clock;
mic and tap still come off one drift-compensated IOProc, so they stay sample-synced and the far/near
lockstep (now applied post-resample) holds. If the rate can't be read we fail rather than assume.

Alternatives rejected: running AEC at the device's *native* rate doesn't generalize (24/44.1 kHz
aren't AEC3-legal, so you resample anyway, with a variable frame size in the most delicate
component); and **bypassing AEC on "headphone" routes** is unsafe because a Bluetooth *speaker* is
indistinguishable from a headset, so a wrong bypass re-admits the echo. AEC3 therefore stays on for
all routes — it's a near-passthrough on earbuds (no acoustic echo to cancel). Caveat: AirPods *as a
mic* are HFP narrowband and low-fidelity regardless of resampling; for input quality, use the
built-in mic.

Local speech detection is one capture-side implementation (`LocalTurnDetector`), with independent
model and endpoint state for microphone and system audio. It runs on the serial delivery queue,
never the realtime IOProc, for every transcription provider. `SpeechEndpointDetector` records the
last positive speech frame separately from the silence-confirmed endpoint; `LocalSpeechEvent`
carries that measured end separately from the delivered chunk's commit boundary. Apple uses these
observations for analyzer finalization, Gemini and Deepgram for pending speech, and OpenAI client-commit models
for their acknowledged item boundaries. Native provider IDs and audio clocks remain adapter-owned.
Level-based capture and continuity diagnostics keep their separate delivery checks. A missing local
model or resampler blocks capture startup rather than silently changing speech detection.

### Onboarding

`OnboardingGate` collects the credentials required by the selected setup and the three macOS
grants before `AppDelegate` builds the rest of the app. It runs once: completing it sets
`OnboardingPreferences.isCompleted`, and every later launch goes straight to the menu bar without
probing anything. The flag records completion, never a key or a grant; those are always read live.
After onboarding, a missing key, Microphone, or Screen Recording grant shows as needing the user on
the Settings hub ([settings-window.md → Status](./settings-window.md#status)), and Start refuses
with the reason. System Audio can't show there, because only the test tone proves it, so the probe
every Start runs is what catches it.

Each step shows only when what it collects is missing
(`Onboarding.steps(needsAPIKey:holdsEveryGrant:)`). The key step shows when the saved setup calls a
transcription provider whose key isn't saved, or when no brain target has a key or subscription
target to check at Start: a new install, which calls
OpenAI by default, always sees it, and a setup of a subscription brain with Apple Speech never does.
A key in the owner-only key file or in `OPENAI_API_KEY` / `GEMINI_API_KEY` / `DEEPGRAM_API_KEY` counts, and an install
that already has what it needs completes onboarding without a window. Closing the window before the
end quits, so an unfinished onboarding runs again on the next launch and skips the steps already
done.

**The key step** offers OpenAI and Gemini, because either key covers both the brain and
transcription. Deepgram only transcribes, so it has no tile; its key is saved in Connections. Each tile names the brain model and the transcription model that key would use.
Continue checks the key with the provider before saving it (`OnboardingAPIKeyStep`): a refused key
is never written, so a bad key can't make a later launch skip the step. A check the provider
couldn't answer turns the button into **Continue Anyway**, which saves the key, because a rate limit
or an outage is no evidence against it. Connections saves first and checks after, because there a
slow check must never block an edit. Saving also calls `Onboarding.adopt`, which makes the key's
vendor the brain's primary target, with its default model, and the transcription provider, and
drops fallback targets that need the other key. The defaults are OpenAI, so without this a
Gemini-only install would have Start refuse. **Create one** opens the vendor's key page: an explicit
click, before any session exists.

**The permissions step** is the walk in [Permissions](#permissions).

**Look.** Both steps share one layout (`OnboardingStepView`): Jarvis's head with the parts the step
feeds lit, a greeting title, the step's body, a note, and Quit, step dots, and the primary button.
The dots show only when both steps run. The window has no title strip; its buttons sit on the
backdrop. `OnboardingTheme` holds the colors, chosen so every text color clears 4.5:1 on its surface
in light and dark, while the head keeps `RobotHeadView`'s Settings colors.

### Permissions

Jarvis needs three macOS grants (Microphone, System Audio Recording, Screen Recording) and cannot
coach without any of them, so onboarding's permissions step asks for all three before the app is
built. One button walks the dialogs, strictly one at a time because macOS queues them. The window's
close button quits: grant or quit is the whole choice. Once onboarding has completed, a grant that
goes missing is not asked for at launch: Start refuses and names it, and the Settings hub names the
System Settings pane for Microphone and Screen Recording. There is no Permissions page in Settings:
macOS's own panes are where a grant comes back. A grant macOS forgets after onboarding (a
`tccutil reset` or a changed signature) returns to undetermined, which System Settings can't switch
on until Jarvis asks again; onboarding runs once, so the way back is clearing `onboarding.completed`
([build-and-run.md](./build-and-run.md#packaging--signing--why-permission-grants-persist)).

Chrome semantic text has a fourth, optional Accessibility grant. **Read Chrome page text** is off by
default and can request this grant only from Settings while Jarvis is stopped. The setting remains
off unless the grant is live. Turning it off during a session takes effect at the next attempt. It is
deliberately outside onboarding: denial or revocation leaves current-viewport OCR available and
never blocks coaching. Capture itself never prompts, and the setting is frozen into each attempt's
session-plan revision so live teardown cannot produce privacy UI.

Optional mouse shortcuts use the same Accessibility grant, independently of Chrome text. They require
an existing grant and never request it; without permission, keyboard shortcuts and coaching remain
available. See [General → Shortcuts](./settings-window.md#shortcuts).

The reason it happens at launch rather than at Start is the coaching context. A TCC dialog is system
UI that no capture-exclusion trick can hide, so one arriving mid-interview is visible to whoever the
user is sharing a screen with. After onboarding, the only dialog Start can still raise is System
Audio's, and only after a `tccutil reset` returns that grant to undetermined.

**Screen Recording is invisible to the process that asks.** `CGRequestScreenCaptureAccess` returns
false whether the user allowed or refused, and preflight keeps returning what the process started
with. A *later* launch sees the truth, so `PermissionPreferences.screenRecordingAsked` records that
Jarvis asked, and a launch that has asked before and still lacks the grant treats it as a proven
refusal. Without that, a refusal is indistinguishable from a grant awaiting relaunch and the walk
loops the user through Quit & Reopen forever.

**System Audio Recording is enforced silently.** There is no API to request it and none to read it,
and a refusal changes no observable except the audio itself: with the grant denied, tap creation, the
tap's 48 kHz format, the aggregate's channel count, `AudioDeviceStart`, and the IOProc callbacks all
behave exactly as when granted, and only the samples differ. Measured on macOS 26: 117 callbacks
peaking at 0.25 when allowed, 116 callbacks peaking at 0.0 when denied.

So `SystemAudioPermissionProbe` proves the grant by making a sound and listening for it. It taps
**only Jarvis's own process** rather than the system mix and mutes it, then plays half a second of a
quiet tone: hearing it back is proof, digital silence is proof of refusal. Scoping the tap to Jarvis
is what keeps the check invisible, since nothing the user is playing is tapped and nothing they are
listening to is muted. The private `TCCAccessPreflight` would read this grant exactly and silently,
but it can break on any macOS update, so the tone stays the check. **Grants are proved, never remembered.** Nothing records whether a grant was
held, because a stored answer reads exactly like a current one and the caller deciding whether a
session may run cannot tell which it holds. Being wrong there is the worst outcome in the design: a
denied tap still delivers frames, and `CaptureReadinessMonitor` reads frame arrival as healthy
without inspecting amplitude, so a session would report full readiness while hearing nothing from
the other side.

So proof is gathered twice, and lives only in the process that gathered it. While onboarding hasn't
completed, launch checks the two readable grants first, because they cost nothing and cannot prompt;
system audio is probed only when they are held, and anything missing opens the permissions step,
which raises its dialogs with a window on screen to explain them. Then every Start proves system audio again, ahead of the
preparation it already runs, since a menu-bar app can sit for days between launches and a grant
withdrawn in that time would otherwise reach a session. Every Start takes that path: there is no
longer a configuration with nothing to await, and nothing before the probe gates on its previous
answer, so a Start that failed on system audio is retried by pressing Start again. A probe that
cannot run proves nothing: it blocks the attempt at hand without counting as a refusal, so the
permissions step keeps offering to ask rather than sending the user to a toggle that may already be on.
Start reports the same distinction: an inconclusive probe offers a retry without stopping a running
session; a proven refusal names the missing grant. Readiness requires all three grants and stays
in the permissions check until fresh probe evidence arrives. A failed pre-session check remains
blocked in the menu and Activity until the next Start, including after its failure notice is shown.

The one thing that persists is `screenRecordingAsked`, and it is not a grant: it records that Jarvis
asked, which no later grant or refusal makes untrue. It is cleared once the grant is observed held,
which onboarding does at launch and again when it completes, because holding it proves the asking was
answered. That is what lets a later reset be treated as undetermined and asked for again, rather than
read as a refusal. Mid-session revocation is out of scope: every way to catch it is either amplitude
policing, which contradicts the rule above, or a timer. The next Start refuses with the reason.

### Failure surfacing — startup loud, runtime ghost

Provider failures and other startup failures flow through one `ErrorReporter`: severity on a Foundation-only
`UserFacingError` decides the lifecycle consequence while an explicit context captured at the
failure site decides presentation. Startup failures caused by an explicit Start may alert. An
unavailable brain route instead uses the red readiness status and its typed cause; every
runtime context suppresses alerts unconditionally, including after teardown, so a queued main-actor
report cannot reveal Jarvis during screen sharing. Permanent brain, microphone-transcription, and
audio-capture failures stop without presenting UI; the system-audio failure degrades to
microphone-only. Every brain provider crosses one typed `ProviderFailure` boundary, but provider
classification never replays a failed request inside its coaching attempt. A failed attempt leaves
capture, transcription, pending triggers, unsent transcript, and committed history intact; the
provider-route state machine decides whether to try the active target again, advance to the next
user-authorized target, or finish the finite cycle under the session recovery policy. Audio-route rebuilds separately
retry under a bounded schedule before capture is declared unavailable, and stale callbacks are
identity-guarded across Stop → Start. Each Activity row persists a stable event kind. The agentic
session evaluator reads the complete Activity file, using those kinds and the full user-visible
sequence rather than a preselected excerpt; dynamic provider and transport detail remains only in
`JarvisLog`. Route changes and final exhaustion use fixed, provider-level Activity events.
Cycle failures use typed Activity notices with the redacted provider cause; repeated attempts within
a cycle do not add duplicate notices. Raw request errors, scheduling, and failure counts remain
diagnostic detail.

Overall readiness is current UI state rather than an Activity event: `JarvisReadiness` drives the
menu and the live Activity badge from the same effect, while an opened past session shows **Ended**.
A temporary brain failure shows retrying while its finite budget remains. An exhausted cycle shows
a failed status until coaching succeeds; capture and transcription continue, and their failures keep
precedence. See the [ordered route policy](#ordered-provider-route) for quiet recovery and terminal limits.
Readiness transitions never append rows to `jarvis-activity.jsonl`; the persisted record continues
to contain only user-facing coaching, fixed failures, and lifecycle outcomes.

Ghost mode applies from a live pipeline through terminal teardown: no autonomous activation, alert,
window, browser, notification, attention request, or sound is allowed outside the nonactivating,
capture-excluded Overlay Box. The persistent menu-bar item and user-invoked
Settings/Activity surfaces are explicit exceptions, as is unavoidable macOS privacy UI. The Core
presentation matrix is unit-tested, and `scripts/check-ghost-mode.sh` rejects unreviewed presentation
API calls from the normal test gate. Realtime health remains visible through the menu and current
Activity badge; `ErrorReporter` owns failure lifecycle and permitted startup surfacing.

Brain transport diagnostics (`BrainRequestDelegate`) use per-task URLSession metrics while
preserving the shared connection pool. On an unstreamed request, DNS/connect/TLS/upload/response
durations and connection reuse/proxy counts enter the existing `BrainTrafficAuditEvent.phases` on the
same provider-call record the evaluator reads. A streamed reply is recorded at its terminal event,
before URLSession finishes collecting those metrics, so its record carries the streaming phases named
under [Latency](#latency) instead. Missing endpoints are omitted, not reported as zero. No parallel
correlation stream is emitted; diagnostic fields exclude URLs, headers, payloads, and arbitrary error text.

### Ordered provider route

Settings persists one primary target followed by an ordered list of explicitly authorized fallback
targets. A target is a provider/model pair; the shared reasoning-effort preference is snapshotted with
the route when an attempt begins. Exact duplicate targets are invalid, while two different models from
the same provider are allowed when the user deliberately places both in the list. The live route cursor
starts at the primary, only moves forward, and is session-local: automatic failover never rewrites
preferences. A successful fallback remains active for the rest of the session unless it later exhausts
its own failure budget. Stop → Start begins again at the persisted primary. Only a Settings edit that
changes route topology—the ordered provider/model target identities—installs a fresh route and resets
the live cursor between attempts. A reasoning-effort edit rebuilds clients at the existing cursor and
failure counts; the already-running attempt remains valid, so its success or failure updates route
health normally.

Saving an API key refreshes only the clients of route targets that call their provider with that
key, and the future reconnect credential of a live transcription socket that authenticates with it;
it never replaces subscription clients. It preserves the route cursor and counts. An in-flight
failure on a refreshed target belongs to the superseded credential and is ignored, while an
in-flight attempt on an unaffected target keeps normal success and failure accounting.

A **coaching attempt** snapshots one target and the latest provider-neutral conversation, then keeps
that target for the complete tool loop. Every provider request in that loop is made once. A complete,
non-truncated terminal `speak` or `stay_silent` commits the attempt and clears that target's consecutive
failure count. So does a `speak` reply that fails or is cut off after its `hint` string's closing quote
arrives on the stream ([Latency](#latency)): the runner delivers and commits the hint as read with the
interrupted detail finalized ([The detail box](#the-detail-box)), through the same path as a completed
reply, and logs `Detail: cut short`. Withdrawing
text the user has already read and running a fresh attempt would risk a second, different hint for
the same moment. A
provider rejection, such as Claude's `refusal` stop or an OpenAI reply that ends `incomplete` for
`content_filter` (which the Responses format reads as a refusal), is excluded: the provider ended
that reply on purpose, so it is withdrawn and fails like a failure before the hint closed. A
provider error, an incomplete response, a reply the runner cannot answer within the
response cap ([Capabilities](#capabilities)), or failure after an intermediate `capture_screen` fails
the attempt once; cancellation, filler suppression, and local
screen-capture failure do not count as provider failures. The most recent completed screen observation
remains provider-neutral input for the next attempt. When a newer capture is committed, older image
and text evidence collapses to neutral stubs; raw reasoning, tool-call identifiers, and call/result
pairing from failed attempts never cross that boundary.

Failed conversation work remains pending within the cycle's retry budget and schedules another
coaching attempt after a short fixed delay, unless [manual mode](#manual-mode) stops it. This internal wake-up does not depend on a new natural trigger. If a turn-end or silence
trigger arrives first, it coalesces with the pending wake-up; the next attempt contains the
failed conversation plus every newer finalized transcript item. If nothing new arrives, the new
attempt uses the same pending conversation. Every automatic attempt applies the
[transcript admission rule](#the-turn) to a fresh snapshot, so later pending speech cannot starve
completed context and earlier or unknown work still preserves chronology. Natural triggers wake the
wait to reconsider its reason and context. An explicit coaching shortcut replaces that work under the
[shortcut scheduling contract](#on-demand-coaching-shortcuts). `TriggerReason` remains the model-facing
reason that made coaching useful (`turnEnd`, `silence`, `manualHint`, `manualExplanation`, or `manualCode`); pending work is scheduler
state, not a fourth instruction to the model. An automatic attempt with no newer trigger reuses the
pending work's reason; when another natural trigger arrives, its newer reason describes the fresh
snapshot.

Temporary and unknown failures exhaust a target at the code-owned threshold (see
[`BrainRouteSession.failuresPerTarget`](../server/Sources/JarvisCore/Coach/BrainRouteSession.swift)). A proven
permanent provider-boundary failure exhausts it immediately. The next fresh attempt advances to the
next configured target; unavailable targets are skipped without synthetic provider attempts. Retries
use a fixed short delay that an incoming natural trigger may wake early, with no exponential backoff.
A successful response clears the target's failure count and preserves successful fallback selection.

A **coaching cycle** is one finite traversal of the remaining route, possibly containing multiple
attempts and HTTP requests. Exhausting a cycle keeps capture and transcription active. The icon,
menu and Activity status remain failed until a successful coaching attempt. Failures never add rows
to the Box, which holds only coaching; Activity records the failed cycle with the provider's redacted
cause.

A later explicit coaching shortcut or new finalized speech starts a fresh cycle at the primary;
silence without new transcript does not. Consecutive failed cycles delay that admission by 0, 5, 15,
45, then at most 120 seconds. New input coalesces during the cooldown, and the admitted attempt
snapshots the latest conversation. Any successful terminal coaching action resets the cooldown and
ends the failure streak.
Proven permanent target failures remain excluded for the session, including across fresh cycles and
Settings edits; when all configured targets are permanently unavailable, `brainRouteExhausted` ends
the session and Activity names the cause. A failure streak that reaches the recovery ceiling
([`BrainCycleRecovery.ceiling`](../server/Sources/JarvisCore/Coach/BrainCycleRecovery.swift), ten minutes)
without a success ends the session through its own `brainRecoveryExpired` reason, even without new
speech, and Activity quotes the most recent failed cycle's cause. The ceiling clock starts at the
streak's first failed cycle, not at the last success. Silence probes stop after a long quiet stretch,
so a clock measured from the last success would end an idle session on its first failure. These
terminal paths add no live presentation.

Provider clients remain owned until replacement or session teardown. Stop cancels pending/in-flight
work and the recovery deadline. This policy is implemented by `BrainRouteSession`,
`BrainCycleRecovery`, and `CoachDriver`; provider preferences remain unchanged. Stop leaves the
bundled helper running, because it serves Settings and the next Start.

```mermaid
flowchart TD
    T[Turn end, silence, manual shortcut,<br/>or pending-work wake] --> S{Pending transcription blocks<br/>the selected context?}
    S -- Yes, automatic attempt --> P[Keep work pending<br/>and postpone]
    S -- No --> A[Snapshot active target +<br/>latest finalized conversation]
    A --> R[Run one coaching attempt<br/>on one target]
    R -- Complete terminal action --> C[Commit conversation<br/>reset failure count<br/>stay on target]
    R -- Provider attempt fails --> U[Leave work uncommitted]
    U --> D{Proven permanent?}
    D -- No --> B{Consecutive failure<br/>budget reached?}
    B -- No --> W[Schedule a fresh attempt<br/>on the same target]
    D -- Yes --> N{Next configured<br/>target exists?}
    B -- Yes --> N
    N -- Yes --> F[Advance once<br/>schedule a new attempt]
    N -- No --> X[End cycle; apply session<br/>recovery policy]
    W --> T
    F --> T
    P --> T
```

The implementation keeps orchestration, route policy, and OS edges separate:

| Component | Responsibility | Must not do |
|---|---|---|
| Route value (`JarvisCore/Brain`) | Immutable ordered targets and validation. | Schedule work or create UI. |
| Route state machine (`JarvisCore/Coach`) | Count attempt outcomes, move forward, and emit pure transition commands. | Call providers, read preferences, or own timers. |
| Attempt scheduler (`JarvisCore/Coach`) | Own finite cycle retries, trigger coalescing, single-flight, and transcription-settlement admission. | Classify provider payloads or mutate the route directly. |
| Attempt runner (`CoachAttemptRunner`) | Run one snapshotted target's tool loop, normalize completed provider-neutral effects, commit history, and report one outcome. | Retry a failed request, choose another target mid-attempt, or schedule anything. |
| Client factory (`BrainClientFactory`, JarvisBrainProviders) | Build a `BrainClient` for an explicit target and surface preflight availability. | Select or reorder targets. |
| Preferences (`JarvisCore/Config`) | Persist primary, ordered fallbacks, per-provider models, and shared effort. | Store the live route cursor or failure counts. |
| App adapters (`JarvisApp`) | Render the list editor and feed provider transcription-work/timer events into Core. | Contain retry or failover policy. |

## 4. Data Flow & Cost Model

- **Continuous (cheap):** audio → the selected transcription adapter → transcript. This runs the
  whole session; Apple Speech removes continuous audio egress and OpenAI transcription billing.
- **Per-turn (cheap):** a selected-brain call on each substantive turn-end and each silence event,
  with a bounded, mostly-cached working set. Clear non-semantic hesitation sounds are removed before
  brain input, and turn-ends containing only those sounds (from either speaker) are skipped
  client-side — free. No image unless the model asks.
- **On-demand (expensive):** a screenshot + vision tokens and available bounded screen text, only
  when the model calls `capture_screen`. A coaching response, only when the model calls `speak`.

The model is the cost governor: it spends vision tokens and screen real estate only when it
judges them worthwhile. That is the whole point of making screen capture a model-invoked tool
rather than a per-turn screenshot.

### Models and APIs

- **OpenAI brain — the selected catalog model via the Responses API** (`POST /v1/responses`), not Chat Completions:
  for the gpt-5 family, function/tool calling is the recommended (and least restricted) path on
  Responses. The tool loop is threaded with `function_call` / `function_call_output` items, with the
  model's `reasoning` items replayed verbatim ahead of the call — OpenAI's requirement for the model
  to continue its chain of thought over a tool result instead of re-reasoning from scratch.
  [`BrainAccessor`](../server/Sources/JarvisBrainProviders/Accessor/BrainAccessor.swift) is the transport
  every target shares, and one `BrainWireFormat` per API family holds the JSON and decodes its own
  event stream ([Latency](#latency)). Every format replays
  an assistant message by one rule: its raw items when present, otherwise its parsed calls,
  otherwise its text.
- **Claude brain: the selected Claude model via Anthropic's Messages API**, through the bundled
  helper's `/v1/messages`. The tool loop is threaded with `tool_use` / `tool_result` blocks, and
  within an attempt each reply's content goes back unchanged, thinking blocks ahead of the call,
  Anthropic's requirement for the model to continue over a tool result. See
  [Subscription targets through the bundled proxy](#subscription-targets-through-the-bundled-proxy).
- **Gemini brain: the selected Gemini Flash model via Google's Interactions API.** See
  [Gemini API target](#gemini-api-target).
- **Per-session memory — client-managed (`CoachHistory`).** The coach needs to remember its *own*
  prior replies (the transcript only holds user speech), so `CoachAttemptRunner` owns the session
  memory. `CoachContext` composes immutable instructions and tools, `SessionContext`,
  committed memory, and the current attempt's delta in that order. A load's original call and result
  are the model-facing evidence that it is loaded; the runner's internal loaded set commits with
  that evidence and answers duplicate loads without repeating the body. A reminder excluded from
  committed memory would move through the reusable prefix as new attempts append history, causing
  repeated cache writes. Owning the memory is what
  keeps it small and cheap: it grows **append-only** (a byte-identical prefix, so OpenAI's prompt
  cache can reuse stable prefixes). Completed `speak` and `stay_silent` calls retain linked native
  tool results. Speech results record accepted display completion and, for streams, the first accepted
  overlay update. These receipts establish availability to the user, never reading or understanding.
  Silent calls retain empty arguments and a concise decision time, even without new transcript.
  Unexecuted or refused silent calls do not become successful decisions. At conversation commit, pixels become neutral
  stubs; a newer capture supersedes older screen text, and a turn's raw provider items are dropped
  while the calls parsed beside them stay (`ChatMessage.rawItems(_:calls:)`), so memory never parses
  a vendor's items. Screen text
  carries the `[mm:ss]` session time it was captured, the transcript's own clock, and says the screen
  may have changed since, so a later turn reads it as evidence from then: text that still called
  itself the current viewport let a "how do I solve this" minutes later skip the fresh look the
  screen gate asks for. Past a token
  threshold (see `Config.historyCompactionTokenThreshold`) the oldest span is **compacted** into a
  short briefing using the provider-specific summary tier in `BrainModelCatalog`. Its size estimate
  treats non-ASCII scripts conservatively. The summarizer receives role-labeled history, tool-call
  identifiers and arguments (including delivered coaching), and linked tool results. Historical
  requests are evidence to summarize, never instructions to answer. Stored screenshots are already
  replaced by the earlier-image text stub; that stub does not establish a capture failure. The retention and topic-retirement policy lives in
  [`JarvisPrompts.HistorySummary`](../server/Sources/JarvisCore/Prompts/JarvisPrompts+HistorySummary.swift).
  The model returns a JSON briefing covering context, decisions, prior coaching, open questions, and
  verification evidence. The validator also accepts a single whole-response Markdown fence because
  Haiku can wrap valid briefing JSON despite the prompt requesting bare JSON. An untagged fence or
  case-insensitive `json` tag is accepted, with LF or CRLF line endings. It strips only that envelope
  before validating the same briefing structure; surrounding prose, other language tags, incomplete
  fences, and truncated JSON are rejected. The prompt targets about 600 estimated tokens, but this
  is a soft target: a complete briefing can exceed it without a corrective shortening request.
  Replacement must reduce the whole history's estimate, including the summary envelope and
  retained skill/tool pairs. The provider's generation allowance remains a separate bound for
  completion and reasoning. The runner replaces history only with a complete, structurally valid
  briefing for the current revision that passes this shrinkage check. Provider-marked incomplete
  output, malformed output, missing fields, stale results, cancellation, and nonshrinking replacements
  leave history, context revision, and rewrite reason unchanged. This
  check establishes structure and useful size reduction, not factual truth or semantic usefulness: a refusal in the
  expected JSON shape can still pass. Preserving evidence and distinguishing proposals from observed
  results remain summarizer responsibilities. One briefing can cover multiple topics; each decision,
  open question, and verification belongs to its topic and to the earlier span summarized. A passing
  test applies only to the work actually checked. Later confirmed decisions and evidence take
  precedence, and the next compaction reconciles older summaries with that newer history instead of
  treating an earlier snapshot as current truth. No topic registry or separate live decision store is
  maintained.
  Compaction uses one Core-owned workload deadline across providers. After any attempted batch,
  scheduling suppresses the same selected source content and boundary until the selected batch
  changes. Appending a short tail or rewriting only retained tail observations does not retry it;
  enough new history to select a different batch does. The content identity controls retry eligibility,
  while the rewrite revision separately protects replacement from stale results. Only the last
  attempted identity is retained; a changed batch is a new opportunity, not a permanent blacklist of
  source text.
  Compaction runs outside coaching and transcription. Stop and Quit cancel it immediately; Stop's
  background drain waits only for cancellation cleanup. Debug diagnostics record the first request's
  outcome, specific rejection reason, and accepted before/after history estimates and summary size, without copying content
  into Activity. [Scenario H](./live-e2e-tests.md#scenarios) checks the first real-provider replacement
  and subsequent recall with a debug-only lower threshold. Server-side memory (a Conversations
  API conversation, or `previous_response_id` threading) is deliberately not used: it can only grow,
  so every screenshot and reply is re-billed as input on every later turn of a long session, and its
  single-writer lock turns one slow turn into minutes of `conversation_locked` silence. Optional
  provider storage is off by default and follows the session-frozen preference in
  [General → Privacy](./settings-window.md#general); the retention boundary is documented in
  [sandbox.md](./sandbox.md#provider-conversation-storage).
- **Coaching guidance is loaded on demand, not chosen at Start** (see
  [Capabilities](#capabilities) for the mechanism). The prompt holds Jarvis's identity and common response
  policy; always-on tool declarations hold their usage guidance. Additional capabilities have a
  one-line catalog entry the model loads when the question calls for it. The bundled catalog is in
  [`Resources/Skills`](../server/Sources/JarvisCore/Resources/Skills/); those files own the domain policies
  for behavioral, coding, coding-with-ai, customer-scenario-design, and system-design questions.
  The base prompt owns the common action policy and restraint. There is no runtime stage classifier
  or persisted question classification.

  `coding-with-ai` is conditional on established AI collaboration rather than a visible assistant
  panel alone; its separate catalog entry keeps that workflow optional without a round or seniority
  setting. It composes with `coding` when both apply. Instruction regressions and semantic review
  limits live in the [coaching-quality review guide](../Tests/JarvisLiveTests/Scenarios/coaching-quality-review.md).

  A skill body describes a *kind of question*, never "this session", because a load can arrive
  mid-interview into a discussion that has already been about something else. New skills need only a
  new folder; user-supplied skill files are not supported. `SkillCatalog` probes the installed-app,
  SwiftPM, and test layouts, since packaging copies `Jarvis_JarvisCore.bundle` into
  `Contents/Resources` and `swift test` has neither.

  The composed set is frozen at Start (`SessionComposition`) and handed to the coach loop, whose
  context owner renders instructions once with `JarvisPrompts.Coach.system(capabilities:)`,
  which keeps file I/O off coaching turns. A skill's body reaches the model inside the turn, as a
  tool result, never by rewriting the system prompt, so every request in a session opens with the
  same instructions and a route switch changes none of them.
- **Transcription has its own provider, model, and language settings.** OpenAI remains the provider
  default and `gpt-4o-transcribe` remains its model default; `gpt-transcribe` and
  `gpt-live-transcribe` are opt-in comparison choices. GPT-4o stays the default because, in a
  same-input macOS 26 system-audio comparison with GPT Live Transcribe and Apple Speech, it alone
  preserved English, Mandarin, and within-sentence language switching; the evidence is directional,
  since GPT Transcribe was not compared. All use the GA Realtime API, but keep their
  model-compatible turn contracts: GPT-4o uses tuned `server_vad`, while GPT Transcribe and GPT Live
  disable automatic turn detection, keep only bounded local pre-roll while idle, and explicitly
  commit endpoints from a local Silero VAD scoring each post-AEC stream at 16 kHz. Silero, not the
  classic WebRTC VAD already inside the vendored AEC archive: that detector is biased toward recall
  and fires on impulsive broadband noise, so laptop typing near the mic held one turn open for
  86 seconds in production, and its one-bit output cannot express the hysteresis
  `SpeechEndpointDetector` runs on Silero's per-frame probabilities. The heavier alternatives were
  rejected on weight or terms: FluidAudio (ASR, TTS, diarization and a Rust XCFramework for 1 MB of
  VAD, with runtime model downloads), ONNX Runtime (tens of MB to run a 2 MB model), TEN VAD (an
  Agora non-compete that propagates to derivatives), Picovoice Cobra (closed, server-validated key),
  and Apple `SoundAnalysis` (windows of 0.5 s or more against 32 ms frames). GPT
  Transcribe and GPT Live receive fixed role-aware recording context; GPT Live also requests low
  transcription delay. Both also receive the user's free-text vocabulary glossary (Settings →
  Transcription) as literal `keywords`, biasing recognition toward jargon and names; GPT-4o
  Transcribe has no such field and ignores the setting. Automatic is the default language
  selection and sends no language hint. A single expected language guides recognition without
  translating. Multiple selections use a bounded role-aware recording-context prompt on GPT-4o,
  naming the expected languages and within-sentence switching; its unsupported plural field stays
  absent. GPT Transcribe and GPT Live receive their supported language list and existing role
  context. These are recognition hints, not a strict language allowlist or translation request. GPT Transcribe's completion-language
  metadata is logged for diagnosis without entering Activity or model context. This is one
  session-level expectation shared by both speakers, not a language decision per turn; either
  speaker may switch within a sentence. `TranscriptionConfiguration.languageExpectation` distinguishes
  automatic recognition, a canonical language list, and an Apple locale. `TranscriptionTarget` owns
  the explicit language capability and setup-confirmation kind for each provider/model; its exhaustive
  cases require future providers to declare those choices. Provider adapters translate this shared
  contract into supported wire fields, and the contract tests enumerate every remote target.
  The macOS 26+ opt-in is Apple `SpeechAnalyzer` with one
  `SpeechTranscriber` locale chosen
  from the framework's runtime-supported list; `SFSpeechRecognizer` is not offered on older macOS,
  because it would be a second Apple adapter with its own authorization, availability, and result
  lifecycle. `AssetInventory` installs that model before the new
  pipeline replaces a running one, and final results alone enter Activity/model context. Apple
  documents `SpeechDetector` as an optional power-saving gate that may trade away transcription
  accuracy, while its result stream does not expose usable VAD boundaries; Jarvis therefore sends
  all audio to the transcriber and uses shared content-free Silero observations only to
  request finalization and postpone coaching until the matching final-result boundary is consumed.
  Both adapters apply the client-side transcript-batching window to group rapid final fragments;
  automatic model admission is controlled separately by provider work state, never by extending
  that fixed delay.
- **Gemini transcription is the third opt-in provider, over the Gemini Live WebSocket
  (`GeminiLiveSession`, `GeminiLiveTranscriber`).** The socket authenticates with the API key as a
  URL query parameter rather than a header — the only one of the three providers that does — so
  `GeminiLiveTranscriber` never logs, interpolates, or stringifies the connect URL or a `URLRequest`
  built from it (a `URLError` can embed the failing URL, key included, in its `description`); every
  diagnostic instead names the fixed, credential-free `GeminiLiveSession.redactedEndpoint`. A caught
  transport error is safe to carry because it reaches a message only through
  `TransportFailureClassifier`'s fixed table, keyed on the error code and never on the error's own
  description, and a server close reason reaches Activity only through `ProviderMessageRedaction`
  (see [Failure surfacing](#failure-surfacing--startup-loud-runtime-ghost)). Turn detection is **entirely
  server-owned**: Gemini finalizes each utterance itself and returns it as `inputTranscription`.
  Shared local Silero observations provide timing estimates and pending work without controlling
  the wire turn boundary. Each final enters the transcript immediately, with optional native offsets
  or the best-effort local/audio range described in [The turn](#the-turn). There is no serialized
  manual-activity queue: empty recognition need not produce a final or an all-final completion
  signal, so such a queue cannot safely advance its owner. The absence of server speech events is mirrored
  in `RealtimeContinuityReporter`'s `expectsServerSpeechEvents: false` for this boundary. The opening
  `setup` frame carries the model, expected-language hints (`languageCodes`, `[]` selects automatic
  detection rather than an omission the server would have to guess at), the optional vocabulary
  glossary (`customVocabulary`), and the verbatim/smart mode; the socket is not usable until the
  server acknowledges it with a valid `setupComplete` object. This is setup acknowledgement,
  not verification of effective settings: Google does not echo those settings. The language hints
  remain soft guidance, and recognition quality is measured separately in the
  [transcription benchmark](./transcription-benchmark.md). Reconnect, ping/pong liveness, and bounded
  offline audio buffering mirror
  `RealtimeTranscriber`'s lifecycle so the two providers fail and recover the same way from the rest
  of the pipeline's perspective, with one deliberate divergence — Gemini's `goAway`-driven
  drain-then-rotate — covered in [Resilience](#resilience). `GeminiLiveTranscriber` is a new,
  independent adapter rather than a generalization of `RealtimeTranscriber` into a shared base: Gemini
  needs neither `RealtimeTranscriber`'s per-item ledger nor its client-commit path (turn detection is
  entirely server-owned), so restructuring the OpenAI adapter — whose live socket cannot be
  unit-tested — to serve a provider that needs neither would risk the primary transcription path for
  speculative reuse. What the two genuinely share is the socket lifecycle (ready-timeout, ping/pong,
  timer invalidation, generation guards), and that part is one driver, because a lifecycle rule
  maintained twice by hand is a rule the two adapters can disagree about without either looking
  wrong: see [Resilience](#resilience). The per-item ledger, the commit path, and turn detection are
  what the adapters keep to themselves, which is what separates them.
- **Deepgram transcription is the fourth opt-in provider, over Deepgram's live WebSocket
  (`DeepgramLiveSession`, `DeepgramLiveTranscriber`).** It runs Nova-3, the newest Deepgram streaming
  model that transcribes Mandarin; Flux, the newer turn-detecting model, has no Mandarin. One expected
  language selects that language outright. No selection or several select Nova-3's multilingual
  mode (`language=multi`), with each expected language sent as a `language_hint`; that mode follows
  speakers who switch languages, though a single-language stream recognizes more accurately. The
  key travels in an `Authorization` header, so the connect URL carries no secret. Deepgram has no setup reply:
  the model, language, raw 16 kHz PCM16 format, interim results, endpointing, and utterance-end
  settings are query parameters on the upgrade, and the socket is ready once a first control frame
  is delivered, since a refused upgrade fails that send. That is connection acknowledgement, not
  verification of effective settings. The server owns turn detection like Gemini, and the
  Foundation-only `DeepgramUtteranceAssembler` turns its frames into lines. Settled (`is_final`)
  segments accumulate until endpointing (`speech_final`) closes them all, or until an `UtteranceEnd`
  closes those ending by its `last_word_end`. Deepgram can send `UtteranceEnd` for an earlier gap
  after the speaker has resumed, so it never closes later words. Speech stays unresolved while settled
  words wait, while a closed utterance is being published, while an interim result heard words
  ending after everything finalized so far (a final can cover less than the interim before it), and
  while `SpeechStarted` reported speech beginning after it. Word timing, not the interim's window,
  marks heard speech, so trailing silence never counts. Times are per socket, and the assembler
  ignores a retired socket's late events so two audio clocks never mix. The adapter reports work state
  under one lock from reading through reporting, so a final is always in the transcript before its
  speech reads as settled. Interim text never reaches Activity or the transcript. Mandarin output
  has the gaps between its characters closed. `PendingSpeechWindow` tracks pending work; word ranges
  determine both speech boundaries, and `SentAudioClock` rejects mapping across a sent-audio gap. The adapter joins the shared
  socket lifecycle (ready-timeout, ping/pong, reconnect with bounded offline buffering) and salvages
  an open utterance when a socket retires. Deepgram has no custom vocabulary or benchmark arm yet.
- **The wire sample rate is a per-provider requirement, not a quality knob
  (`TranscriptionProvider.audioFormat`, `TranscriptionAudioFormat`).** OpenAI Realtime and Apple
  Speech take 24 kHz PCM16 mono; Gemini Live and Deepgram take 16 kHz PCM16 mono
  (`audio/pcm;rate=16000`, sent in the chunk's `mimeType`, which must match the PCM actually sent).
  Speech carries nothing above 8 kHz that a recognizer uses, so 16 kHz is already sufficient for
  recognition — Gemini's lower rate is what its API accepts, not a deliberate quality tradeoff Jarvis
  is making. Capture resamples the shared 48 kHz AEC output down to whichever rate the selected
  provider declares, so the AEC3/downsample pipeline and `WebRTCEchoCanceller` stay provider-agnostic
  and only the final resample step varies — an exact 3:1 decimation for Gemini's 16 kHz, cheaper and
  cleaner than a Gemini-private resampler chained after a shared 24 kHz stage (a 24 → 16 kHz second
  hop at a 2:3 ratio), which was rejected for exactly that reason: it resamples twice for no benefit
  and keeps a "shared" constant that actually encodes one provider's requirement. Capturing at 16 kHz
  for every provider — the simplest option — is not available, since OpenAI Realtime requires 24 kHz.

### Context composition

Provider context layout is a cost-sensitive contract. `CoachContext` owns the fixed instructions,
declared tools, and the projection of committed history into an attempt. Its immutable attempt
snapshot prevents background compaction or changing reference readiness from altering a tool-loop
continuation. The runner appends current evidence and tool results; only a completed attempt commits
them. Internal loaded-capability bookkeeping commits with the original guidance, so removing a
reminder never unloads a capability. Automatic callable-tool policy remains model-governed.

| Context source | Lifetime and cache effect |
|---|---|
| Instructions, hot tool schemas, skill/deferred-tool descriptions | Fixed for the session, in deterministic order. Loaded bodies extend history without changing these declarations. |
| `SessionContext(DocumentCatalog)` | Exact serialized informational user data before summary/history, fixed at admission for the session. Included once; outside compaction. Content/index preparation never rewrites it. |
| Finalized speech with measured start/end ranges, manual/silence instructions, retrieved reference evidence | Current attempt, then ordered durable history on successful completion. Failed or cancelled attempt effects do not commit. |
| Completed speak/silent decisions | Native linked call/result pairs append on every completed attempt. Display receipts describe first paint/completion; silent receipts describe decision time. Normal compaction may summarize them. |
| Skill/tool loads | Original call/result pairs remain verbatim in durable history and through compaction. Duplicate loads return a short result. |
| Screen pixels and text | Current evidence within the attempt. Commit retires pixels and supersedes older text, declaring a screen-retirement boundary. |
| Provider reasoning and raw call items | Verbatim within the attempt; normalized to provider-neutral calls at commit. A continuation is compared with its own attempt, while fresh attempts are compared with earlier initial requests. |
| Final-cycle completion instruction and refused prose | Request-local or attempt-local; excluded from durable history. They append after the reusable opening rather than replacing earlier evidence. |
| Compacted history | Only an accepted summary for the current revision, with retained load pairs, establishes a new revision. Rejected or stale summaries leave history, revision, and rewrite reason unchanged. Subsequent appends reuse the accepted prefix. |

Every new context source declares its lifetime and every deliberate rewrite has an explicit reason.
Provider/model and cache-affecting settings changes establish their own reuse boundaries. The
actual wire encoders are part of this contract: an append-only `ChatMessage` list alone cannot
prove provider-visible ordering, raw-item preservation, or correct cache-boundary placement.
Multi-attempt wire regressions exercise all API families and contain the moving-footer negative
control. The focused [live cache scenario](./live-e2e-tests.md#cache-regression-window) verifies
provider-reported reuse beyond static instructions on the selected Luna Responses target.
For GPT-6.2, Jarvis sends the session's stable instructions as the first `developer` item in
`input` because the Responses API appends top-level `instructions` after the growing input.
See the [GPT-6.2 migration guide](https://developers.openai.com/api/docs/guides/latest-model).

The audit worker records bounded SHA256 fingerprints, the first changed segment, context revision
and rewrite reason, and optional read/write/uncached/output usage. It compares encoded inputs;
terminal outcomes determine which comparisons represent completed history. Differences after a
declared rewrite are evidence of a new boundary, not proof of a regression. Missing usage remains
unknown, with provider-specific input accounting in `RecordedExchange.Usage`. Diagnostics do not
enter Activity or affect scheduling. The client-wire scope cannot observe transformations a
subscription helper applies after accepting the request.

Exact prefixes make requests eligible for reuse, but lookup also depends on a previously written
endpoint, cache lifetime, routing, model settings and minimum length. Current OpenAI cache controls
and eligible message boundaries follow the [provider contract](https://developers.openai.com/api/docs/guides/prompt-caching);
a stable cache key alone proves none of them. The native owner keeps the existing transaction and
screen policies local. Pi and LangChain can encode this layout through a runtime bridge, but still
require those policies and do not automatically preserve a caller's changing prefix. DeepSeek's
[retained context projections](https://github.com/deepseek-ai/deepseek-harness/blob/d743267388641bc76f17c45ce8b4c231aed1d32c/packages/core/agent-loop/src/runtime-context.ts)
and [live cache assertions](https://github.com/deepseek-ai/deepseek-harness/blob/d743267388641bc76f17c45ce8b4c231aed1d32c/apps/cli/tests/profiles/sdk/dynamic-tool-cache.e2e.ts)
provide the reference patterns without replacing the coach runtime.

### Subscription targets through the bundled proxy

The **Codex** and **Claude Code** targets (`BrainProvider.codexSubscription`,
`.claudeSubscription`, selected in [Settings → Brain](./settings-window.md#brain)) let the user's
ChatGPT or Claude plan pay for coaching instead of a metered API key. Both are served by
[CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI) (MIT, Go), shipped inside the app at
`Contents/MacOS/cliproxyapi` from the pinned, checksum-verified source and privacy patch built by
[`scripts/lib/cliproxyapi.sh`](../scripts/lib/cliproxyapi.sh). The helper holds the OAuth sign-ins
and serves them on 127.0.0.1: Codex on its OpenAI Responses route (`/v1/responses`) and Claude Code
on Anthropic's own Messages route (`/v1/messages`), so both subscriptions go through the one
[`BrainAccessor`](../server/Sources/JarvisBrainProviders/Accessor/BrainAccessor.swift) with the wire format
of their API family (`ResponsesWireFormat`, `MessagesWireFormat`), and the attempt runner reads one
provider-neutral reply. Only the route, the key, the wire format, and the failure table differ, and
each provider's
[`BrainProviderDescriptor`](../server/Sources/JarvisCore/Brain/BrainProviderDescriptor.swift) names them,
together with its display name and effort floor, and for a subscription the helper's credential
provider, login flag, and account-file prefix.

A proxy rather than the vendors' own CLIs: driving `claude` and `codex` as coaching processes meant
imitating native function calls with a text protocol the model had to follow and Jarvis had to parse
back, several thousand lines of process ownership, and a prompted tool choice a shortcut press could
not rely on. Bundled rather than installed: users install nothing, and when a vendor changes its wire
format the fix is a Jarvis release with a bumped pin, not an upgrade the user has to find. The cost
is about 60 MB on disk and 20 MB per update.

- **One helper per app launch** ([`LocalProxySupervisor`](../server/Sources/JarvisBrainProviders/Proxy/LocalProxySupervisor.swift)).
  It starts when the saved route names a subscription at launch, when Connections appears, when the
  Settings hub or Brain page needs sign-in state and a sign-in is saved, and when a Start, or a route
  edit applied to a running session, routes to a subscription. It stays up between sessions, because it is idle then and a sign-in
  made in Settings must reach it, and stops at Quit. Each launch writes an owner-only configuration named by Jarvis's
  process id, holding a free loopback port and a key that exists only for that launch; a development
  build and a release running side by side therefore never rewrite each other's file, which the helper
  would hot-reload. The helper starts with `-local-model`, so it never fetches a model catalog, and
  the configuration switches off its management panel and its injected image tool. It also sets
  `commercial-mode`, which keeps the helper's request-logging middleware from being installed at all:
  otherwise a failed call writes its body, a coaching request carrying the transcript and the captured
  screen text, into the helper's own log directory, which no session owns and Clear history never
  reaches. Each start also narrows that directory to owner-only and deletes dumps an older build
  left. The helper and its logins inherit only `HOME`, `PATH`, `TMPDIR`, and `LANG`: the binary reads
  database, object-store, and proxy variables that would move a credential off this Mac or reroute
  traffic the configuration pins to the vendors. It is live when its model list answers, within ten
  seconds.
- **Crashes keep the endpoint.** A helper that exits after it answered restarts on the same port
  with the same key after 1, 5, then 15 seconds, so a session composed against it keeps working; a
  fourth exit within ten minutes gives up until the next explicit start. A helper that is still up but
  has stopped answering its model list is ended by the probe that found it silent, so a process that
  survives its own service cannot hold the endpoint; the crash timer does not cover that case, so the
  replacement waits for the next explicit start, which reuses the port and key. A probe whose caller
  was cancelled, by Stop, a newer Start, or a closing Settings window, proves nothing about the helper
  and leaves it alone. A helper that exits before
  Jarvis has seen it answer, including while that probe is in flight, is a failed start and is not
  retried until asked. A Jarvis that ended without Quit leaves
  its helper and configuration behind; the next launch stops that helper, once its process is proven
  to be this executable, and removes the files.
- **Readiness uses passive credential health.** Every Start reads the helper's runtime credential
  status through its loopback-only management API; the model list proves only helper liveness.
  Healthy credentials require no fresh upstream authentication request. An expired access token
  that has no permanent rejection or active cooldown gets one targeted refresh, bounded by a
  ten-second total deadline per subscription, followed by another passive check. The helper owns
  OAuth and token rotation. Jarvis decodes only health fields and discards refresh response bodies,
  which can contain tokens. Rejected refresh credentials require Sign in; network failures,
  cooldowns, incomplete metadata, and an unanswered health endpoint remain temporary uncertainty.
  A subscription the check cannot serve becomes an unavailable target, so the route goes directly
  to the first usable configured fallback without a synthetic failed request. A missing API key
  makes only that brain target unavailable; the transcription provider's own key remains mandatory.
  No usable target blocks Start with a red icon and a specific redacted readiness cause in the menu
  and Activity, without an alert. Saved primary and fallback order remain unchanged.
  A topology edit uses the same passive health; an effort or key reapply preserves working
  subscription clients. Runtime permanent authentication failures request another passive health
  snapshot for the shared Settings state while the existing fresh-attempt failover policy runs.
  Start generations, cancellation, and credential revisions discard superseded checks across
  Stop, new Start, edits, and sign-in/out. A passive check describes current helper knowledge;
  revocation or an outage after it still fails through the normal runtime provider boundary.
- **Tool choice per target.** Every target declares the runner's tool list unchanged. The OpenAI
  API and Codex enforce a narrowed choice with `allowed_tools`, a forced function, strict tools, and
  verbatim reasoning replay through the Codex path intact; the Gemini API enforces it with
  `allowed_tools` inside `generation_config`. Anthropic has no subset choice and adaptive thinking
  requires `auto`, so every Claude request that carries
  tools asks for `auto` with parallel calls off, whatever the runner's choice
  (`MessagesWireFormat.encode`; the tool-less summarizer sends no choice). The runner enforces the
  narrowed choice itself: a call the request did not permit is answered as not available on a
  shortcut press and asked again, and a wrong call on the last response is spoken from the
  reply's text or retried ([Capabilities](#capabilities)). Declaring only the permitted tools
  instead was rejected: it costs the prompt cache from the tools block on and, on Fable 5.1,
  invalidates every replayed thinking block bound to the earlier list. Neither enforcement is
  trusted on its own, and the runner checks every reply against the choice it asked for. Claude's
  reasoning floors at `low`, because `none` disables thinking and Fable 5.2 and Opus 5.5 reject that.
- **What the helper changes on the wire.** On the Codex path it deletes `max_output_tokens`, so the
  workload timeout is the output bound; forces `store: false`, which Jarvis also sends on that
  route regardless of the General preference (the Claude Messages route has no equivalent field);
  forces `parallel_tool_calls: true`,
  which the runner answers by running the first call; and reuses `prompt_cache_key` as the upstream
  session id, which is why Jarvis keeps that key stable. On the Claude route the request is already
  Anthropic's own shape
  ([`MessagesWireFormat`](../server/Sources/JarvisBrainProviders/Accessor/MessagesWireFormat.swift)): the
  helper forwards it with only its Claude Code disguise applied and its prompt-cache breakpoints
  injected, so the tool definitions reach Anthropic untouched. Jarvis sends the system prompt at the
  top level, screenshots as base64 `image` blocks, a round's tool results in one user message,
  adaptive thinking with `output_config.effort` at the floor, `max_tokens` as the cap, `stream: true`
  with `eager_input_streaming` on each coach tool ([Latency](#latency)), and no
  `strict`: Anthropic compiles a strict tool set it has not seen for several seconds before the first
  byte, and the catalog enum differs per session, so the first request of every session would pay
  it. A reply with malformed tool arguments is answered with the schema in the same attempt.
  Within an attempt each reply's content blocks go back unchanged, so a thinking block
  precedes the `tool_use` it belongs to; committed history keeps the rebuilt calls and drops the
  thinking, which Anthropic allows outside a tool round. The tool-less history summarizer omits
  thinking and effort. The helper's default cloak stays on:
  it presents Claude traffic as Anthropic's own Claude Code client so usage stays on plan limits,
  which moves Jarvis's system prompt behind that client's identity block.
- **Models.** Codex shares the OpenAI list. An ID the Codex backend does not serve fails at request
  time with the helper's `model_not_found`. The Claude list names releases the helper routes.
  The Claude summarizer uses the catalog's Haiku tier. The Codex summarizer uses the selected model
  because the backend does not serve the OpenAI API's mini tier.
- **Failures read as the vendor wrote them.** The helper answers each route in its API family's
  error shape, its own errors included: OpenAI's on the Codex route
  ([`OpenAIFailureClassifier`](../server/Sources/JarvisCore/Providers/OpenAI/OpenAIFailureClassifier.swift))
  and Anthropic's on the Claude route
  ([`AnthropicFailureClassifier`](../server/Sources/JarvisCore/Providers/Anthropic/AnthropicFailureClassifier.swift)),
  where `authentication_error` and `permission_error` are permanent, `not_found_error` and the
  helper's own `unknown provider for model` answer are configuration, and `rate_limit_error`,
  `overloaded_error`, `api_error`, and any other `invalid_request_error` (Anthropic's catch-all 400,
  which a fresh attempt's different conversation may pass) stay temporary. With every credential for
  a vendor gone the Codex route answers 503
  `upstream_authentication_required`, a permanent authentication failure. A model the helper cannot
  route answers 400 `unknown provider for model` (`model_not_found` on the Codex route,
  `invalid_request_error` on the Claude route), which stays a configuration failure: the helper sends
  the same reply for a signed-out vendor and for a model it does not serve, so the Start probe is what
  names a signed-out subscription. When every credential is cooling down it answers 429 with its own
  `Retry-After`, a temporary rejection. A helper that stopped mid-session refuses the connection, an
  unreachable failure that is temporary, so the cycle fails, listening continues, and the restart on
  the same endpoint serves the next attempt. Activity gives each its own next step: sign in from
  Connections, press Try again there when the sign-in service is down, or wait for the plan's limit
  ([`ProviderFailure+Activity`](../server/Sources/JarvisCore/Providers/ProviderFailure+Activity.swift)).
- **Sign-in happens only on the user's click** ([`LocalProxySignIn`](../server/Sources/JarvisBrainProviders/Proxy/LocalProxySignIn.swift)).
  Connections runs the helper's own `-codex-login` or `-claude-login` with `-no-browser` against this
  launch's configuration, opens the OAuth page it prints (the one browser open in this design, behind
  the Sign in click) once the line names one of the vendors' authorize hosts, and waits up to ten
  minutes for the provider to redirect to the helper's fixed
  callback port, 1455 for Codex and 54545 for Claude. A busy port ends the login with the helper's
  message. The credential lands in the auth directory the running helper watches, so no restart is
  needed, and Jarvis narrows it to owner-only. One account per subscription is supported; a successful
  login replaces the previous account, and ambiguous multiple credentials are unavailable rather
  than rotated. Cancel ends the login and closing Settings does not,
  because the browser still has to redirect; Sign out deletes that subscription's credential files.
- **Latency sits in the vendors' own band.** Through the helper a Codex turn beats the Codex CLI on the
  same machine and a Claude press trails the Claude CLI; the
  [live e2e run](./live-e2e-tests.md) measures that shape end to end. Coaching through
  the proxy therefore costs no round trip the CLIs would have saved, which is what made it worth
  adopting over driving those CLIs.
- **Terms risk is accepted, not hidden.** Anthropic's terms prohibit intermediating Claude session
  tokens. The owner accepts that on his own account; a Claude target that stops working fails
  permanently and the route falls forward.

The session evaluator is the one place a vendor CLI still runs, as a one-shot read-only agent, not a
coaching target. `AgentCLIDetector` finds `claude` and `codex` with file probes over stable `$PATH`
entries and known install directories (nvm's versioned installs newest first, and for Codex the Codex
and ChatGPT app bundles), ignoring inherited `$PATH` entries under the system temporary directory,
where terminal launchers leave short-lived wrappers. Claude's sign-in comes from its non-billing
`auth status --json` under a short timeout, because account metadata can outlive an expired OAuth
session; Codex's comes from its auth file. See
[build-and-run.md → The live activity viewer](./build-and-run.md#the-live-activity-viewer).

### Gemini API target

The **Gemini API** target (`BrainProvider.gemini`, chosen in [Settings → Brain](./settings-window.md#brain))
sends coaching to the stable version of Google's Interactions API
(`BrainProviderDescriptor.geminiInteractionsEndpoint`) with the Gemini key saved in Connections. The
key rides only in a request header, which the descriptor's auth scheme names and
[`BrainAccessor`](../server/Sources/JarvisBrainProviders/Accessor/BrainAccessor.swift) sets. Brain requests
never follow a redirect, so the key never leaves in a URL or goes to a 3xx target. Requests carry the
whole conversation, as every target's do, without server-side threading. Optional saved interactions
follow [General → Privacy](./settings-window.md#general) and are off by default.

Jarvis calls Google directly rather than through a gateway. The bundled helper would need the key
copied into its configuration file, drops Gemini's narrowed tool choice, and marks every
non-streaming reply complete. Bifrost would add a second helper of about 122 MB that fetches pricing
data from its vendor by default. Google's OpenAI-compatible layer offers only Chat Completions.

- **One wire format per API family.**
  [`InteractionsWireFormat`](../server/Sources/JarvisBrainProviders/Accessor/InteractionsWireFormat.swift)
  uses the same transport, replay rule, and session memory as every other target. The provider
  descriptor names its endpoint, header, and failure table.
- **Rules the live API enforces beyond its reference.**
  - A function call must follow a thought step that carries a signature. So any call Gemini did not
    just return (committed memory, a runner-written preload, another provider's call before a
    switch) goes behind the placeholder signature Google documents for injected calls on
    `generateContent`. That keeps memory provider-neutral, so a switch works in either direction.
  - A call must follow a user step or a function result. Input that would open with the Show code
    preload therefore opens with a short user step.
  - A function result must name its call.
  - Returned call ids (`call_` plus up to six digits) get a per-reply suffix, so a long session
    never repeats one.

  The placeholder is the one undocumented dependency. A 400 on any request that carries history
  would signal that Google stopped accepting it, and the [live e2e run](./live-e2e-tests.md) replays
  a Claude Code preload to Gemini on every run.
- **Tool choice.** `required` becomes `any`. A narrowed or forced choice becomes
  `allowed_tools` in mode `any`, inside `generation_config`. Tools keep their schemas and drop
  `strict`, which Gemini doesn't support; the runner's own check covers the difference. Gemini has
  no parallel-call switch, so the runner runs the first call, as it does for Codex.
- **Effort.** Low, medium, and high keep their names, and `none` becomes `minimal`. Gemini 4 and
  Gemini 3.8 Flash reject `minimal`, so their catalog entries floor at low. `max_output_tokens` counts
  thought tokens, as the Responses cap does, so the effort budgets carry over.
- **Replies.** `requires_action` (calls) and `completed` (text) finish a reply. Any other status is
  truncation, including `incomplete` at the output cap; a `failed` reply's `errors` are quoted into
  the Activity row. Usage reports thought tokens separately from output, and the evaluator adds them
  so every provider's output column includes reasoning. Implicit caching is documented only above
  4,096 tokens and showed no hit in testing even above that, so no cache discount is assumed;
  `total_cached_tokens` is logged, so a real session shows whether it ever applies.
- **Models.** The catalog offers stable Gemini 4 and Flash releases, with 3.8 Flash as the
  low-latency default and Flash-Lite for compaction summaries. Google routes some older Flash IDs
  to newer releases, so the catalog lists the concrete releases that serve those requests.
- **Failures** read through
  [`GeminiFailureClassifier`](../server/Sources/JarvisCore/Providers/Gemini/GeminiFailureClassifier.swift),
  which transcription shares.
  - A rejected key arrives as HTTP 400 with Google's older error body inside a list
    (`API_KEY_INVALID`), and is a permanent authentication failure.
  - Interactions errors carry a snake_case `code`, which Activity quotes.
  - A safety block (`content_blocked`) stays temporary, because a later turn may pass. Google warns
    it can fire on safe coding and security questions.
  - 429 and 5xx stay temporary.

### Latency

Target for the direct API path: **turn-end → tip in the Overlay Box < 2s.** Transcription is continuous
(no STT latency at trigger time) and most turns are text-only. Subscription latency depends on the
vendor, model, and network behind one loopback hop through the helper; how that compares with the
vendors' own CLIs is in
[Subscription targets through the bundled proxy](#subscription-targets-through-the-bundled-proxy),
and neither subscription promises the direct API target.

The `speak` reply streams to the Overlay Box on the OpenAI API, Codex, and Claude Code: the box
shows the hint from its first character, follows its text as it is written, and shows its
detail as the model writes it ([The detail box](#the-detail-box)). Measured on Claude through
the helper, the first character of a short hint reached the screen at about 1.1 s
against 2.2 s for the whole reply, and on a Show code press at about 2.0 s against 5.2 s, since
the model writes the code block after the lines. Total reply time does not change and is not the
goal. Gemini is read whole: its Interactions API streams text in pieces but delivers a function
call in one event, so streaming it would show nothing early.

The coach requests carry `stream: true` and the transport reads the reply as server-sent events
(`ServerSentEventReader`, framing only). Each wire format decodes its own event stream
(`BrainWireFormat.makeStreamDecoder`): the Responses decoder forwards
`response.function_call_arguments.delta` and keeps the terminal event's `response` object, which
is the unstreamed body, so usage, `incomplete_details`, and the items the next request replays
are exactly what a whole reply would have carried; the Messages decoder assembles the message from
`message_start`, the content blocks and their deltas, and `message_delta`, thinking signatures
included, for the same reason. Anthropic holds each tool argument until it is whole unless the tool
asks for `eager_input_streaming`, so every coach tool does. Streaming belongs to the coach's client,
not to one request, so the `tools` array stays identical on every request of a session
([Capabilities](#capabilities)). The unstreamed path is the
fallback, not a second transport: an error status, a 2xx that is not `text/event-stream`, and the
summarizer's whole reply all read through the same body path. `URLRequest.timeoutInterval` bounds
only the wait between bytes, so the accessor also ends the whole reply at the same
`BrainWorkloadTimeout`, which is the existing timeout failure. The live budget covers reasoning and
the full supporting detail, not just the first hint: a response can start its hint late and still
need time to finish code. Streaming exposes the hint immediately; the larger total budget permits
completion at the cost of batching newer conversation behind a slow request for longer. Stop still
cancels immediately, and every provider keeps the same finite bound.

Below the runner nothing knows the word `speak`: the transport reports neutral `ToolCallDelta`
values (the call's ordinal, name, and argument text so far) through the sink the runner hands
`BrainClient.makeConversation(progress:)`, and the runner turns the first `speak` call's deltas
into `BrainReplyProgress` snapshots with
[`SpeakArgumentsScanner`](../server/Sources/JarvisCore/Coach/Tools/SpeakArgumentsScanner.swift), a pure
function of the text so far: the hint, whether its closing quote arrived, and the detail so far,
with JSON escapes decoded only once they are whole. A `hint` value with the wrong type shows
nothing early and falls through to the runner's schema re-ask after completion. Snapshots travel
through one ordered channel per request to one main-actor consumer
([`ReplyProgressRelay`](../server/Sources/JarvisCore/Coach/ReplyProgressRelay.swift)), which keeps only the
newest while it is busy and paints at most once per display frame, so an older state never lands
after a newer one; the runner drains that channel before it delivers or withdraws, which is what
orders the final state after the last paint. `deliver` finalizes the live entry
instead of adding a second one, and the committed history holds the same rebuilt call whatever
streamed. A request that ends without delivering, a failure or truncation before the hint's closing
quote, a call the press did not permit, arguments the parser rejected, or Stop withdraws the live reply,
even a hint still half written, and takes the path it always took; a failure or truncation after
the hint closes keeps the hint; see [Ordered provider route](#ordered-provider-route).
The runner logs `💬 first text +Xms` when
the first character reaches a snapshot, and the recorded traffic's phases gain `first_event_ms`,
`first_speak_text_ms`, and `speak_hint_ms`; Activity records one tip, at completion.

Session auditing adds only best-effort typed-event admission to the live path. Parsing, redaction,
serialization, file I/O, bounded retention, and close behavior belong to the
[session-audit component](./session-audit.md); ordinary Stop never makes a replacement Start wait for
an older session's disk access, and Quit never waits for audit persistence.

### Resilience

The capture edge keeps two system-audio representations for different contracts: transcription
preserves every real tap sample and pads only a short/empty callback's missing silence so Realtime
VAD keeps advancing; AEC receives a separate exact mic-length padded/truncated reference. Neither
path disables AEC or changes the configured Realtime noise-reduction profile. A route switch may
briefly expose no usable input/output device, so a failed aggregate rebuild follows a bounded
exponential retry schedule before reporting terminal capture loss. Repeated notifications from the
same device transition may supersede the pending work, but share one `RetryIncident` budget; only a
successful rebuild resets it for a later incident.

The always-on legs are built to survive transient failure rather than die on it:

- **Transcription selection is explicit and session-scoped.** Start snapshots one complete
  provider-specific configuration for both speaker endpoints, including the model, expected languages,
  vocabulary, and mode on the selected remote provider, or Apple's selected locale. Changing Settings affects the next Start, reconnects keep
  the same snapshot, and neither adapter silently sends audio to the other provider after failure. A
  microphone-side terminal failure ends the unusable session. A system-audio-side failure degrades to
  microphone-only and says why, unless the failure is one both sockets share (a permanent rejection,
  or a connection that never reached ready), in which case it ends the session instead
  (`ProviderFailure.endsEverySession`). Both sockets use one key and one network, so degrading on
  whichever side reports first would hide the real cause behind a system-audio notice seconds before
  the microphone side failed identically. A socket lost after it was ready is a blip local to that
  one stream and still degrades. Apple Speech and the capture device are `.local`: they share no
  account or network surface, so they never escalate.
- **An OpenAI Realtime transcription socket *will* drop** (network blips, server resets, the ~60-min
  session cap) and a Realtime session **cannot be resumed** — a dropped connection means a new
  session. A socket is not declared ready at the WebSocket handshake: the transcriber waits for the
  server's session-configuration acknowledgement under a startup deadline and verifies the returned
  model, language hints, and recording-context prompt against the frozen request. A missing or
  mismatched configuration follows the existing bounded failure path. Every replacement repeats
  this verification; `session.created` cannot establish readiness. Benchmark evidence distinguishes
  this effective-configuration verification from Gemini setup acknowledgement and Apple local
  preparation. Once ready, ping/pong
  probes expose an idle half-open connection before the user's next utterance; send, receive, close,
  startup-timeout, and liveness failures all classify at the edge and enter one idempotent reconnect
  path. A refused WebSocket upgrade whose status proves the request cannot succeed as sent
  (`HandshakeRefusal`, shared by both vendor tables), or a close the vendor table proves permanent,
  skips the reconnect path entirely and ends the session with its cause, because no retry fixes a
  rejected key, a denied region, or a wrong URL. A status that describes a moment rather than a
  contract, such as a proxy's upgrade timeout, keeps its retries like any other temporary failure.
  A socket that has never reached ready gets **three attempts** rather than seven (the two budgets
  `SocketLifecyclePolicy` is built with): it has nothing buffered to preserve, and every further
  attempt is silence the user cannot explain. When that budget runs out, the reported failure keeps the last observed identity and
  message and reads as unreachable rather than lost, which is what ends the session instead of
  degrading. A socket lost after it was ready keeps the longer budget, because there is a working
  session's audio to replay into a replacement. Each replacement
  socket has a generation so stale callbacks cannot damage the new one, and diagnostics label the
  `me`/`them` side, socket generation, server session, and current macOS network-path summary. While
  reconnecting, speech-eligible audio remains in one **transactional FIFO plus recovery tail**
  (`PCMBuffer`, capped at `maxBufferedAudioSeconds`); idle client-commit audio stays in the separate
  bounded `SpeechGatedAudioBuffer` pre-roll until onset. Exactly one oldest chunk is claimed at a time. A
  successful URLSession callback moves it into the in-memory tail rather than deleting it, because Realtime intentionally
  sends no confirmation for `input_audio_buffer.append`; only acknowledged item lifecycle progress
  retires a safe prefix. For GPT Transcribe and GPT Live, an explicit commit never crosses its
  sequence boundary, the returned `input_audio_buffer.committed` event binds that boundary to an
  `item_id`, and committed PCM remains replayable until the item is terminal. On failure, unresolved local boundaries are
  requeued with the unconfirmed tail ahead of audio captured
  during reconnect backoff. This closes the ready-transition, asynchronous-send, and idle half-open
  loss edges; deliberate cap eviction is logged as diagnostic metadata. Within a healthy socket,
  streamed transcript deltas survive a failed or missing terminal event. An utterance-local failure
  remains visible in diagnostics but cannot become pseudo-speech or trigger the brain; a permanent
  quota, authentication, access, or configuration rejection ends the session and records its cause in
  Activity, quoted from the provider.
  Sequence, sample, timestamp, and socket-generation checkpoints cover the capture, delivery,
  WebSocket attempt/completion, and server-event boundaries. Periodic content-free summaries and
  typed anomalies show which boundary stopped advancing. Bounded local activity intervals match
  overlapping provider turn intervals on the session audio clock, including delayed reconnect
  replay, so a quiet dip inside one provider utterance is not reported as a gap. This evidence stays in the
  owner-only session log: it diagnoses loss but cannot reconstruct words that never reached
  transcription, and none of it enters model context. Shared local speech activity drives silence
  timing independently of transcript publication. Pending items are finalized by bounded
  stopped/active deadlines. On a recoverable socket failure, their old server IDs are cleared and
  their retained PCM is transcribed by the replacement session instead of first emitting a partial
  or gap that the replay would duplicate. Stale speech state therefore cannot suppress silence
  coaching after reconnect. Reconnect uses capped exponential backoff.
- **Both socket providers run that lifecycle from one driver
  (`SocketLifecyclePolicy`, `WebSocketConnection`).** The decisions are Foundation-only and
  unit-tested in Core: when to open, what counts as ready, which failures terminate now, and how much
  retry budget is left. The App-side driver owns the `URLSession`, the task, the generation counter,
  the three timers, and the receive and close paths, and asks the policy for each of those decisions.
  Each transcriber is that driver's adapter and supplies only what its vendor does differently: the
  request, the configuration frame, the frame reader, the two failure classifiers, and the stream
  bookkeeping a socket handoff needs.

  The split costs two locks, and the rule between them is load-bearing. The driver's lock guards
  socket state and is a leaf: the driver never calls an adapter while holding it. Each adapter guards
  its own audio and replay state, mirrors the driver's readiness under that lock, and has its
  producers read only the mirror. Every driver state change is immediately followed by an adapter
  callback that flips the mirror, so a producer sees either the whole pre-change picture or the whole
  post-change one, never a half-applied handoff. Having producers ask the driver directly would
  reopen the race the replay barrier exists to close: a producer that saw "not ready" before the
  handoff had begun would publish a barrier into the lifecycle ahead of the snapshot it belongs to.

  A rotation the server announced (OpenAI's `session_expired` or a 1001 close, Gemini's `goAway`)
  spends no retry budget and waits out no backoff delay, because it is expected churn rather than a
  fault. That freedom belongs only to a socket that reached ready. A warning on a socket that never
  worked describes a connection that is failing, and reading it as a rotation would reopen forever
  against a server that refuses every handshake, so those take the ordinary budgeted path.
- **A Gemini Live socket is capped at roughly 10 minutes, but Google gives advance warning:** a
  `goAway` frame (with a `timeLeft` countdown) arrives before the close, instead of the close simply
  happening as OpenAI's does. `GeminiLiveTranscriber` uses that warning to drain rather than just
  reconnect: `pumpIfPossible` stops sending NEW audio to the expiring socket (it keeps accumulating in
  the same bounded FIFO used for offline buffering — no second buffer), while the utterance already in
  flight gets a bounded grace period to produce its final transcript on the still-open socket. The
  bound is the smaller of a fixed cap and the server's own `timeLeft`, enforced by the same
  main-queue-confined timer discipline as `readyTimeout`/`pongTimeout`, so a lost final can never hang
  the rotation — it proceeds on the deadline regardless. Only then does it open the replacement, which
  sends its own `setup` like any new socket, and the buffered audio drains into it. Both sockets (mic
  and system audio) are opened together, so without this a session loses the transcript line in flight
  and replays audio from the middle roughly every 10 minutes — four times in a 45-minute interview.
  Because Google already warned it was coming, the rotation is not treated as a failure: it skips the
  reconnect backoff schedule entirely (no retry-budget consumption, no `.failed`), whether the
  replacement opens on the grace-period deadline, on the utterance's final arriving early, or on any
  transport failure that lands on the socket while it is draining. A very long utterance that is still
  being spoken exactly when the deadline is reached can still be split across the rotation — the
  residual limitation the drain narrows but does not close; the complete fix is Google's own session
  resumption (`sessionResumptionUpdate`), deliberately left as a follow-up (see
  [status.md → Not yet built](./status.md#not-yet-built)).
- **Apple Speech has no network reconnect loop.** Start validates macOS/device support, resolves the
  selected conversation locale to a supported equivalent, and downloads any missing asset before
  capture replaces an existing pipeline. Each endpoint then owns one analyzer and an ordered
  memory-only input stream. Apple uses one locale for the whole session; OpenAI is the intended path
  for English/Mandarin code-switching rather than parallel Apple analyzers.
  Setup uses the same bounded pre-ready audio budget as OpenAI; overflow is diagnostic. Final
  provider ranges supply spoken timestamps and continuity boundaries. Shared local Silero events
  request analyzer finalization rather than gating transcription input; model admission remains parked until finalization and matching consumed result
  progress agree. An analyzer, result-stream, conversion, or input-stream failure stays inside the Apple
  boundary and follows the terminal/degraded lifecycle above—never an implicit OpenAI fallback.
- **The logical coaching attempt** is single-flighted (a turn can't double-speak) and runs under a Core-owned
  workload deadline shared by every target, since each is one HTTP request to the same client.
  A failed request is never replayed inside its coaching attempt. The attempt ends, sent-state and provider-neutral work remain uncommitted, and the
  scheduler makes a new attempt within its retry budget after a short delay or earlier coalesced trigger. That
  new attempt rebuilds its input from the latest committed history, the failed conversation, and
  every newer finalized transcript item; with no new speech, it simply re-attempts the pending work.
  The [ordered route](#ordered-provider-route) defines finite retries, fallback transitions, and
  bounded cycle failure. Fallback selection never probes providers concurrently; cancelled operation
  cleanup may overlap under the [shortcut contract](#on-demand-coaching-shortcuts). Cancellation remains quiet.
  Memory **compaction** fails soft outside
  this route: a failed summary leaves the full history, and a changed selected batch can be attempted later.
- **The audit edge** is isolated, bounded, and completeness-aware. Regular Stop drains and closes its
  old audit in a background task while a replacement Start proceeds independently. Quit seals the
  audit and returns without waiting. Capacity or persistence failure loses only affected evidence,
  leaves a sticky partial signal, and does not disable later admission. The health state moves from
  `in_progress` to one immutable terminal `complete` or `partial` state; post-seal callbacks are
  rejected instead of reopening it. The complete observer, lifecycle, privacy, and evaluator contract
  lives in [session-audit.md](./session-audit.md).

## 5. Safety Model

Enforcement-first, not convention. See [sandbox.md](./sandbox.md) for the full model. In short:

- **The current app is unsandboxed.** It is signed with a stable identity and relies on macOS TCC
  prompts for microphone, system-audio, and screen capture. It therefore has the filesystem authority
  of the signed-in user. App Sandbox with a narrow set of capabilities remains a future distribution
  target, not a property of the current build. See [sandbox.md](./sandbox.md).
- **API key in an owner-only file** (`0600`), not the Keychain — see [sandbox.md §3](./sandbox.md) for why.
- **Development happens inside a git worktree** for recoverability. A worktree does not isolate the
  process from the developer's account; a separate Standard account is optional hardening for long
  unattended agent runs. See [sandbox.md](./sandbox.md).
- **Egress is narrow and explicit:** the selected transcription provider's model receives audio —
  OpenAI Realtime when OpenAI is selected, Gemini Live when Gemini is selected — while opt-in Apple
  Speech keeps raw audio on-device; a screenshot + transcript window goes to the selected brain
  provider/model *only when the model triggers a capture/response*. Gemini authenticates its socket
  with the API key as a URL query parameter rather than a header, so it needs its own logging
  discipline — see [Models and APIs](#models-and-apis).
  The audio witness persists only counters, sequence/sample metadata, timestamps, provider
  generations, provider audio-clock values, and a local activity bit in the owner-only session
  log — never PCM or recovered words. The only screen-/audio-derived data written to **local** disk
  is the owner-only, bounded per-session record: Activity (spoken tips, deliberate-silence outcomes,
  failed-action and stop/degrade notices carrying the provider's redacted message, transcribed
  lines, and the screenshots the model saw), the coaching-attempt provenance needed to attribute those finalized lines, and redacted wire
  traffic. Raw mic audio and a separate live-transcript archive are never persisted. Optional
  provider conversation storage is off by default; this does not change local history or the
  provider's separate abuse-monitoring retention (see
  [sandbox.md](./sandbox.md#provider-conversation-storage)).
- **Behavioral restraint (model-governed):** there is **no cooldown or rate cap during healthy operation**. Every
  substantive utterance — from either speaker; only clear non-semantic hesitation sounds are removed
  as pure cost — reaches the brain, and the brain decides whether it has anything worth
  saying — that restraint lives in the system prompt (see
  [`JarvisPrompts.Coach.system`](../server/Sources/JarvisCore/Prompts/JarvisPrompts+Coach.swift)).
  This keeps
  conversation natural during healthy operation. During provider failures, new speech coalesces
  within the finite cycle budget; subsequent cycles follow the [recovery cooldown](#ordered-provider-route). The hard control is
  the menu-bar **Start/Stop** — coaching never runs until explicitly started, and stopping tears the
  pipeline down entirely. Cost is accepted as tracking usage for now (a future improvement, not a
  v1 guardrail).

## 6. Non-Goals

- A tiered sensitivity dial, or per-question-type coaching modes with separate trigger gates or
  runtime state. One harness spans behavioral, system-design, and coding questions; the model loads
  the matching skill inside that shared loop — see [§ Capabilities](#capabilities) — and the
  scheduling stays the same whichever it loads. [Manual mode](#manual-mode) is not one of these: it
  only decides whether automatic triggers are admitted, the same way for every question type.
- Continuous OCR or recording the screen/audio to disk ("recall").
- A dedicated wake-word engine. The brain recognizes speech addressed to Jarvis by name or clear context
  and answers it — there is no wake-word detector. (A global
  **⌥⌘J** hotkey for an on-demand screen hint *does* exist — see [§2](#on-demand-coaching-shortcuts) — but it
  complements the proactive default; it is not a trigger-to-listen wake key.)
- Productization: hosted auth, billing, or arbitrary provider chains.

## 7. Design Principles

1. **Build the harness, not the intelligence.** If a model or an OS framework can do it, we don't write it.
2. **Least code wins.** Prefer a borrowed tool (`screencapture`, an Apple framework, an OpenAI API) over custom code, every time.
3. **The model is the cost governor.** Expensive actions (vision, speaking) happen only when the model opts in.
4. **Proactive, but disciplined.** Speaking up unprompted is the whole point; the model's own restraint (a tuned system prompt) keeps it from being annoying. [Manual mode](#manual-mode) is the user's opt-out, not a change of default.
5. **Make sensitive capabilities explicit.** TCC, owner-only files, provider selection, and narrow
   egress are enforced today; do not claim filesystem isolation until App Sandbox is implemented.
6. **Self-verifying.** Every build ships with tests and the [live e2e tests](./live-e2e-tests.md) the agent can run to prove it works.
7. **One domain, done well.** Ship the technical-interview coach; expand later.

The same principle applies to runtime structure: the
[lean coaching core contract](./lean-coaching-core.md) keeps only outcome-affecting policy and ports
on the critical lane, while one shared best-effort evidence stack serves the Activity window and
detailed agent/evaluator investigation.

How Jarvis is built, signed, tested, and run — and the activity viewer — is its own
operational page: [build-and-run.md](./build-and-run.md).
