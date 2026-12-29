# Settings Window — Design

> The unified Settings window consolidates all user-facing configuration into one non-modal window
> reached via a single menu item. It opens on a hub drawn as Jarvis's head: the brain, ears, eye, and
> mouth open the pages that configure them, and a row of buttons opens the rest.

## Entry Point

One menu item — **"Settings"** — calls `SettingsWindow.show()`. The window always opens on the hub.
The window shell is kept between opens. The hub and each page are built on their first visit during
an open, kept while the window stays open, and released on close, so controls start fresh and no
hidden page is built before the window can appear.

## Architecture

`SettingsWindow` holds one `SettingsHome` (the hub) and the `[SettingsSection]` pages keyed by
`SettingsDestination`, and shows one of them at a time in a plain container view. Each section is
self-contained: it names its destination, builds its own page, and cleans up when the window closes.
A hub replaces a tab strip because the head is the map of what each page configures. The container
is a plain view rather than a tabless `NSTabView` so a page change can hold the outgoing and incoming
views on screen together while it animates ([Motion](#motion)).

### `SettingsSection` protocol

See `SettingsSection` in [`frontend/macos/Sources/JarvisApp/Settings/SettingsSection.swift`](../frontend/macos/Sources/JarvisApp/Settings/SettingsSection.swift).
A section names its destination, builds its page, and has three lifecycle hooks, each a no-op by
default. The protocol is the only seam between `SettingsWindow` and the individual pages — sections know
nothing about the hub, the window, or each other. On every navigation the window pairs
`didResignActive()` on the outgoing page with `didBecomeActive()` on the incoming one, and resigns
the visible page on close; the hub gets the same pair. This lets a page run side effects **only while
it is visible** rather than for the whole time the window is open. A section returns a typed
`SettingsPageView`, so the window attaches the back action without inspecting the page.

### Navigation

`SettingsDestination` names every page, with `home` for the hub, and is the one place the four head
parts map to their pages. The hub opens pages; every page header has a **‹ JARVIS** back button,
also bound to ⌘[. Esc closes the window. A page notice's **Open Connections** button moves straight
to Connections. Pages are added to and removed from the window while it is open, so the window
recalculates its key view loop automatically rather than each view wiring `nextKeyView`. Opening
the window focuses nothing, even with keyboard navigation on, so the hub never opens with a slot
lit; the first Tab starts keyboard focus.

### Window sizing

One user-resizable window size for every page, 820×600 by default, minimum 560×460, both measured
below the title bar. The title bar is transparent with its title hidden (the window keeps "Jarvis
Settings" for the Window menu and VoiceOver), so the window buttons sit on the backdrop while pages
lay out in the window's content layout rect. Navigating never resizes the window; whatever size the
user set stays. Every page uses `SettingsPageView`, so page margins and headers expand consistently
while cards and trailing controls adapt to the available width. Brain, Ear, Connections, Tools, and
General's Shortcuts tab use `SettingsCardStack`; Mouth, Skills, and the hub scroll their own documents;
Eye and Activity use the page shell without an outer scroll view.

### Shared visual system

The pages share these AppKit primitives rather than styling their controls independently:

- `SettingsTheme` owns every Settings color: purple for structure, teal for what is on, selected, or
  live, amber for attention or checking, and red for an unavailable configured brain route. Each
  color resolves per appearance, including the Increase
  Contrast appearances, where card lines draw at full strength, so every view follows light and dark
  mode without observing the change.
- `SettingsBackgroundView` draws the radial backdrop behind the hub and every page. Onboarding reuses
  it with its own two colors.
- `SettingsPageView` owns the page header: the back button (`SettingsBackButton`), the part's mini
  robot on the four head pages, the uppercase title, one-line summary, and an optional chip that
  says when edits apply or, in teal, what is live. It also owns an optional amber notice and the
  outer margins.
- `SettingsCardView` owns the opaque rounded group and its tracked uppercase header.
- `SettingsRowView` owns label/help typography, row height, separators, and responsive trailing
  control alignment.
- `SettingsCardStack` owns a top-aligned scrolling column of fixed-height cards that keeps the
  reader's distance from the top when a card changes height, and `SettingsCalloutView` owns the info
  or warning note under a card.
- `SettingsStyle` owns the spacing, corner radius, and sizing tokens.

Native controls (pop-up menus, switches, sliders, segmented controls, and buttons) keep the macOS
look and the system accent color. Restyling AppKit controls is fragile across macOS releases, and a
card reads better with one "on" color than with a teal switch beside an accent-colored slider. Cards
are opaque, so Reduce Transparency needs no special case.

Sections still own their behavior and concrete controls. The visual primitives do not read or write
preferences, start probes, load Activity, or know about another page. Activity keeps its `WKWebView`
lazy lifecycle and its own toolbar; its adaptive light/dark feed is framed by the same page and card
chrome.

Page copy speaks as Jarvis, in the first person ("Who does my thinking, and how hard I think.").
State labels stay functional ("Signed in", "Checking…").

## Hub

`RobotHub.state(for:)` in JarvisCore is the hub's one decision point. It turns one `RobotHubInputs`
value (the saved settings the hub summarizes, the keys, grants, and sign-ins in `RobotReadiness`,
and the brain the running session is using) into one `RobotHubState`: every slot's value and
detail line, its tone, the Brain slot's effort bars, each part's status, the readiness meter, and
whether the robot looks live. `RobotPartSummaries` writes the saved-setting lines and `RobotHealth`
holds the status rules. In the app, `SettingsHubModel` is the one reader of those inputs and
publishes the state; `SettingsHome` and its views only draw it. The decisions live in Core because
JarvisApp has no unit-test target.

**The head.** `RobotHeadView` draws Jarvis's head in code from the approved prototype's design
space, both as the hub's large robot and as the small badge on each head page. It is drawn rather
than shipped as images because the build has no asset catalog. Its four parts (`RobotPart`) open
their pages: the brain dome opens **Brain**, the ears **Ear**, the visor **Eye**, and the mouth
**Mouth**. The drawing is not an accessibility element; the slots are the accessible path to the
same pages.

**Slots.** Each part has a slot (`RobotSlotView`) with its icon, name, current value, and a short
detail line. Brain shows the primary model and `VIA <PROVIDER>`, with three bars lit for the
reasoning effort (none for None, three for High). Ear shows the transcription provider and short
model name and the languages it expects, including both selections on GPT-4o Transcribe. Eye shows the capture scope and
whether Chrome text is on, which needs both the switch and a live Accessibility grant.
Mouth shows the Overlay Box and its text size. Slots are keyboard-focusable buttons (Space or Return opens) that
VoiceOver reads as "<Part> settings" with the slot's value and detail. Hovering or focusing a slot
lights its part of the head and its connector; hovering a part lights its slot.

**Dock.** Five chamfered buttons (`HomeDockButton`) under the head open **Connections**, **Tools**,
**Skills**, **Activity**, and **General**.

**Layouts.** A window at least 780×560 shows the prototype's stage: the robot in the middle, Brain
and Ear slots on the left, Eye and Mouth on the right, connector lines to their parts, and the dock
along the bottom. A smaller window shows one scrolling column: a smaller robot, the slots in a 2×2
grid, and the dock wrapping into rows. Tab order reads Brain, Eye, Ear, Mouth, then the dock, in
both layouts.

**Animation.** The robot blinks, pulses its brain circuits, and moves its mouth only while the hub is
showing, the window is key and visible, and Reduce Motion is off; otherwise it holds the last frame
it drew. Its clocks advance only while it runs, so pausing, resuming, or switching to the live look
never makes the pose jump.

### Status

Each slot has a status light: teal when ready, amber when checking or needing attention, and red
when no target in the configured brain route is usable. The hub header shows the same signals in a
four-segment meter, with **SYSTEMS READY 4/4**, **CHECKING n/4**, **NEEDS YOU n/4**, or **NOT READY n/4**.
A problem replaces the slot's detail with its reason. The rules judge saved settings and grants the
way a Start would meet them, and name only what Settings can fix or explain:

- **Brain** is ready when its primary is usable. An unavailable primary with a usable configured
  fallback is amber, **PRIMARY UNAVAILABLE**; its notice carries the redacted cause and names the
  fallback. With no usable configured target it is red, **NO BRAIN AVAILABLE**, with the cause and
  next action. An unanswered initial credential check is amber, **CHECKING CONNECTIONS**. Temporary
  subscription failures affect readiness without claiming the account is signed out. Saved keys
  for providers outside the route do not count; an unavailable fallback alone does not block a
  usable primary.
- **Ear** needs its transcription provider's own key first, then microphone access.
- **Eye** needs Screen Recording.
- **Mouth** never needs the user: the Overlay Box has no off switch.

`BrainRouteAvailability` in Core evaluates target eligibility and fallback order for both the hub
and session Start. `RobotHealth` turns that result into the hub's wording and colors.

Subscription eligibility is checked per configured model. An active model cooldown from the helper
temporarily blocks that model while other models on the same signed-in account remain eligible;
a credential-wide cooldown blocks every model on that account. Matching follows the pinned helper's
model-key semantics, including its thinking suffix normalization. A later passive check makes a
model eligible again when the helper reports its cooldown expired or cleared. There is no countdown
or polling, and this does not switch a running session back to its primary.

A subscription counts as signed out only when that is proven: it has no saved sign-in, or the
helper reports a permanent authentication rejection. Temporary failures and an unanswered health
check prove no sign-out. Foundation-only `SubscriptionSignIns` in `JarvisBrainProviders` owns Settings health checks, explicit
connection actions, and their cached answer, shared by Connections, the hub, and the Brain page.
The answer includes temporary failures and an unchecked state. Hub and Brain visits ask the helper only when a sign-in is saved;
an explicit Connections visit can also start the helper to check empty accounts. Passive checks
share one pending task. Answers from Start replace a pending passive check, while an explicit
Settings retry keeps priority until it finishes. Closing Settings releases its views without
canceling the shared check; session Start keeps its own cancellation lifecycle. A runtime permanent
subscription authentication failure requests a passive refresh of this shared state.

**Refresh.** Visiting the hub and the window becoming key both re-read everything and probe the
sign-ins; coming back from System Settings is the usual way a grant changes. While the window is
open, preference edits re-judge the parts through `UserDefaults.didChangeNotification`, coalesced
into one refresh per burst (a slider drag) and never probing. Only while open, because Foundation
posts that notification for every write in the app, including a write of an unchanged value. The
same fact is why reading the route never writes: `BrainPreferences` rewrites the stored fallback list
only when normalization dropped an entry, so a refresh cannot trigger itself. Saving an API key
writes a file, not a preference, so a saved key refreshes the hub directly.

**Notices.** The four head pages show their part's advice as an amber notice above the page body,
its first sentence in bold. **Open Connections** is the one fix Settings takes the user to; the
permission notices name the System Settings pane instead, because nothing in the live pipeline or
Settings opens another app on its own.

**Live state.** While a session is coaching, the meter reads **ONLINE · COACHING**, the Brain slot
reads **THINKING WITH PRIMARY**, **THINKING WITH FALLBACK n**, or the provider's name when the
active target is not in the saved route, and the robot's eyes brighten while its mouth moves faster.
This follows the same active target as the Brain page's **In use** marker and never changes saved
settings. A Brain problem outranks the live line, because it is what the user can act on.

### Motion

Opening a page from the hub grows it out of the point that opened it (the slot, the head part, or
the dock button) while the hub swells slightly and fades; Back shrinks the page into the same
point. A move from one page to another (a notice's fix button) grows from the center, and Back from
there still returns to the hub's original point. Both use a critically damped spring with a 0.38 s
response, and a move that starts mid-animation begins from what is on screen, so reversing never
jumps. While a page animates away only the current view takes clicks (`SettingsPageContainer`),
because AppKit hit-tests by frame and would otherwise hand a click to a page that has faded out.
Under Reduce Motion pages cross-fade instead. The origin tells the user where a page came from
and how to get back to it. `SettingsPageTransition` owns the animation and knows nothing about which
pages it moves.

### Sections

| Section class | Page | Description |
|---|---|---|
| `BrainSection` | **Brain**: "Who does my thinking, and how hard I think." | The ordered provider route and the reasoning effort ([Brain](#brain)). Valid route and effort changes take effect between coaching attempts while running, which the header chip says. |
| `TranscriptionSection` | **Ear**: "How I turn the conversation into text." | The transcription provider and its model, language, vocabulary, mode, or locale rows ([Ear](#ear)). Applies on the next Start. |
| `DisplaySection` | **Eye**: "What I look at when I check your screen." | One **Screen capture** card with the capture-scope dropdown — **Active window** (default) or one **Entire display** entry per connected display — and the optional Chrome text switch, followed by a short fallback/privacy callout. Persists via `ScreenCapturePreferences` and applies to the next coaching attempt ([Capture Scope](#capture-scope)). |
| `OverlaySection` | **Mouth**: "How my hints show up on your screen." | One **Overlay Box** card (the persistent response history) with an icon, description, text size and opacity rows, and the detail box's own rows. It has no On/Off switch: the box shows for every session. Its live sample appears only while the Mouth page is visible (`didBecomeActive`/`didResignActive`). The header's live chip says the sliders act on screen. Persists via `OverlayAppearance` ([Overlay Appearance](#overlay-appearance)). |
| `ConnectionsSection` | **Connections**: "The accounts and keys I use." | Shared authentication and provider readiness in two stacked cards — **BYOK** and **Subscription** ([Connections](#connections)). The header chip counts saved managed API keys. |
| `ToolsSection` | **Tools**: "Extra things I can reach for while coaching." | References, with its switch and its list of local files and folders ([Tools](#tools)). Applies on the next Start. |
| `SkillsSection` | **Skills**: "Coaching know-how I load when a matching question comes up." | One card per bundled coaching skill, each with its own switch ([Skills](#skills)). Applies on the next Start. |
| `GeneralSection` | **General** | Left-side **Shortcuts** and **Privacy** tabs. Shortcuts retain immediate keyboard/mouse binding edits; Privacy owns optional provider conversation storage, applied next session ([General](#general)). |
| `ActivitySection` | **Activity**: "What I heard and said, session by session." | Embeds the viewer in the shared page shell, with the session directory ID, Copy ID, history, export, and evaluation controls. [Build and run](./build-and-run.md#the-live-activity-viewer) owns evaluation, report reuse, source provenance, and failure behavior. Evaluation, report opening, and history clearing stay disabled through live coaching and teardown. |

`AppDelegate` builds the hub model, the hub, and the section list at launch and passes them to
`SettingsWindow`. Every page is always reachable, but its content is created lazily on its first
visit during that open.

## Activation-Policy Switch

`SettingsWindow` runs non-modal. Because the app normally runs as `.accessory` (no Dock icon),
`show()` promotes the activation policy to `.regular` so the window can become key and accept
paste/keyboard input. `windowWillClose(_:)` drops it back to `.accessory`. This is the same pattern
the old API-key dialog and activity viewer each learned independently — now consolidated in one
place. The hub and every page render from preferences immediately. The hub, Brain, and Connections
ask the bundled helper for sign-in state away from the main actor and update when that probe
answers, so a helper that is still starting cannot delay presentation.

## Overlay Appearance

Overlay appearance is persisted through `OverlayAppearance`; every key, default, and clamp range is
declared in [`Defaults.Overlay`](../server/Sources/JarvisCore/Config/Defaults.swift). The box carries a font
size, an opacity, and its width and height. `AppDelegate` applies them at launch.

The box is a **session surface** with no off switch: it reaches the screen on Start (already
cleared, for the new conversation) and leaves it on Stop, so a stopped Jarvis puts nothing on the
desktop. `SessionComposition` calls `setSessionLive` from the one line that declares a session live
and the one that ends it, and a single private `applyVisibility()` in `OverlayBoxPanel` follows it.
Collapsing the box rolls it down to its header but never takes it off screen. The Settings preview
overrides the rule while the Mouth page is open and re-derives it on close.

Opacity governs the background fill only, so the box accepts 0%: a text-only surface with no
backdrop, not a hidden one. Nothing here takes the box off screen; only the end of a session does.
A corrupted non-finite stored value restores the setting's own default rather
than the range floor, which at 0% would read as breakage.

The Overlay Box card carries **Detail text size** and **Detail background opacity** sliders for the
[detail box](./architecture.md#the-detail-box), under the box's own Text size and Opacity rows. They
persist through `OverlayAppearance` independently of the history controls and apply live. The detail
box defaults to a compact size and an opaque backdrop; the selected size is the preferred size, with
its fit-to-space reduction retained. Separate background regions let its opacity reach zero without
revealing the history fill beneath it. Neither has an off switch: every reply may carry a detail, and
the model judges when one helps. Before the first
reply with a detail arrives, no detail area is reserved.

The box is the one surface the user sizes directly, by dragging its edges. `OverlayBoxPanel` reports a
finished drag through `onSizeChanged` and takes the restored size as an `init` parameter, so the panel
never touches UserDefaults and the size round-trips like every other appearance value. Construction,
not a later `setContentSize`, is what applies it: `setContentSize` pins the frame's top-left, so
resizing after the fact would leave a larger-than-default box off the centre `init` chose, and
re-centring afterwards would mean a second `center()` call. Building the panel at its final size and
centring once keeps placement correct by construction and keeps the AppKit surface minimal — which
matters here, because this panel is built on a CI runner with no GUI session.

The drag hook is `OverlayBoxResizeAffordanceView.onResizeFinished`, fired once when the user lets go
of an edge, not per frame — a per-frame signal would rewrite the preference dozens of times per
gesture. The affordance owns the drag itself (see [architecture.md → Overlay Box](./architecture.md)),
so AppKit is not the one resizing and its `viewDidEndLiveResize` does not fire for these; the box's
content view keeps that hook only for any resize AppKit still drives. Assigning `NSWindow.delegate`
would reach the same event but blocks AppKit without a GUI session, hanging every main-actor test on
CI. A programmatic resize raises no signal on either path, so nothing Jarvis does to the panel can
read back as a user edit — including collapsing it, which reports the height the user last dragged to
rather than the header's. The panel's `minSize` derives from the persisted range floors, so the drag
floor and the clamp floor cannot drift apart, and the affordance clamps its own drags against the
same `minSize`/`maxSize`.

`OverlaySection` applies changes live through the `OverlayBoxApplying` protocol, declared in
[`OverlayAppearance.swift`](../server/Sources/JarvisCore/Config/OverlayAppearance.swift) and conformed by
`OverlayBoxPanel`, with no direct dependency on the AppKit panel. All values round-trip through
`OverlayAppearance` so they survive an app relaunch.

The live sample is shown only while the Mouth page is visible: `didBecomeActive` requests it and
`didResignActive` withdraws it. `showAppearancePreview(_:)` re-asserts capture exclusion so the
preview stays hidden from screen capture, the same defense-in-depth as the coaching display path.
The box's preview shows sample text without disturbing the real log and re-derives the session
rule on close, so leaving the page leaves the box on screen only while a session is running. The box's sample stands in **only
while stopped**: during a session the box is already on screen carrying the conversation's own tips
and the sliders apply to it live, so a sample would replace real content with something worse. That
boundary is a correctness one as much as a display one, because it is what guarantees no tip can land
behind a sample and no collapse snapshot can cross a session boundary. Start therefore takes the
sample down.

Settings cannot see the session, so `showAppearancePreview(_:)` records a request rather than
obeying one: the sample shows when Settings wants it **and** no session
is running, derived in one place. A request made during a session is still standing when the session
stops, so a Stop taken without leaving the page brings the sample up rather than leaving the sliders
with nothing on screen to act on. Which source is showing is a value, `Display.log` or `.sample`, and
the readout and the clear button are derived from it together rather than each asking whether a
preview is running. The plain setters
(`setFontSize`/`setBackgroundOpacity`/`setOpacity`) only change appearance and don't touch
`sharingType`. See [overlay-invisibility.md](./overlay-invisibility.md).

## General

The hub's **General** button opens one page with **Shortcuts** and **Privacy** tabs on the left.
Shortcuts opens first. Tab icons stay flat when selected or pressed. Changing tabs keeps their labels
in place and cancels shortcut recording without changing any binding.

Privacy contains **Save conversations with AI providers**, with one short explanation and the note
**Applies next session. Local Jarvis history is unchanged.** The switch persists immediately through
`BrainPreferences`; its key and default live in `Defaults.Brain`. It is off for new and existing
installs unless explicitly enabled. Accepting Start freezes the value before asynchronous preparation
for coaching and summarization; edits during preparation apply to the next Start. Client rebuilds
during a running session keep that value. The provider storage and retention
boundaries are defined in [sandbox.md](./sandbox.md#provider-conversation-storage).

`./scripts/run-settings-tests.sh` builds and launches the signed development app twice with a
dedicated preference domain. It renders the real Connections and General pages off screen at
default/minimum sizes and in light/dark mode. Connections checks cover the two groups, saved and
empty key actions, and inline editing, cancellation, and empty-key feedback with isolated example
credentials. General checks stable tab labels, centered mouse controls, accessible keyboard bindings,
shortcut feedback and recording cancellation, changes the Privacy switch, and verifies persistence
after relaunch. Synthetic provider traffic exercises storage flags across preparation, session changes,
and client rebuilds. Screenshots and results stay inside the owner-only
`.jarvis/settings-harness/` directory. This check uses no real audio, screen, or provider requests;
the [live cache scenario](./live-e2e-tests.md#cache-regression-window) separately verifies reuse.

## Shortcuts

**Give me a hint** defaults to **⌥⌘J**, **Explain more** to **⌥⌘E**, and **Show code** to **⌥⌘K**.
They work during a session. All three are fallbacks for proactive coaching, and the only way to
request it in manual mode; [architecture.md](./architecture.md#on-demand-coaching-shortcuts) defines
their context, output, and scheduling behavior.

**Toggle manual mode** defaults to **⌥⌘.** and switches between automatic and
[manual](./architecture.md#manual-mode) coaching mid-session. The choice persists through
`CoachingModePreferences` and applies to the next Start too. While stopped it beeps, like the
coaching shortcuts, and changes nothing.

**Previous detail** and **Next detail** navigate the existing detail history with **⌥⌘←** and
**⌥⌘→**. They mirror the arrow buttons without activating Jarvis or requesting coaching. At either end
of history, while stopped, or with the box disabled or collapsed, they silently do nothing. Stepping
back holds the chosen detail; reaching the newest resumes following incoming details.

**Collapse overlay** defaults to **⌥⌘,** and toggles the Overlay Box exactly like its header's
collapse button, without activating Jarvis. While stopped, including while the Overlay tab's preview
shows, it silently does nothing. The default avoids ⌥⌘M, which macOS reserves for Minimize All in every app.

**Start new session** defaults to **⌃⇧⌘0** and fires with no confirmation; its session behavior is
defined in [architecture.md](./architecture.md#on-demand-coaching-shortcuts). The default stays
outside the ⌥⌘ family the other shortcuts share, so a near-miss on a coaching shortcut cannot end
the session.

General's Shortcuts tab is one scrolling card with a row for each action. Each row retains the
action's name and brief purpose, with keyboard and optional mouse binding buttons alongside.
VoiceOver exposes the current keyboard binding and recording instructions. Mouse controls are
centered in their column, including a saved binding's clear button.
Click the current keyboard binding (`HotkeyRecorderButton`) to record a replacement. Narrow windows
place both controls below the description. Keyboard recording requires
Command or Option; Escape cancels. Every action keeps its keyboard binding when a mouse binding is
added or cleared. Successful edits take effect immediately and persist independently through
`HotkeyPreferences`; defaults and storage keys live in `Defaults.Hotkey`.

The mouse button starts at **Not set +**; click it to record, or **×** to clear a saved binding.
After starting recording, click in
Jarvis with the desired button and modifiers. Middle and side buttons work alone or with modifiers;
left and right clicks require Command or Option to protect ordinary clicking. The modifier set must
match exactly. Escape, an ordinary unmodified primary click, focus loss, leaving the page, or closing
Settings cancels recording without changing the binding. Recording suspends mouse shortcut dispatch.
Clearing the mouse binding leaves the keyboard binding intact. Wheel scrolling and gestures are not
bindings.

Mouse shortcuts require the optional macOS Accessibility grant. The recorder checks permission and
shows instructions for **System Settings → Privacy & Security → Accessibility** when it is missing;
it never prompts or opens another app. After granting access, record again. A saved mouse binding
that cannot become active remains saved and shows an inline warning; keyboard shortcuts stay usable.
`MouseHotkeyController` installs a mouse-only Core Graphics event tap and routes through the same
actions as the keyboard controller. During a live session, a matching enabled
binding fires once on button-down and consumes the down, drag, and up events so the foreground app
does not also act on the click. While stopped or when an action is unavailable, clicks pass through.
An already consumed press finishes consuming its release even if the session or modifiers change;
an interrupted event stream clears pending presses. The tap is disabled when no bindings, pending
releases, or recording need mouse events, and is re-enabled when recording or binding again.
[Sandbox → Data Egress](./sandbox.md#data-egress) defines the mouse-input privacy scope.

**Explain more**, **Show code**, and the two navigation shortcuts all act on the detail box, which
every session has, so like **Give me a hint** they can always be bound and work whenever a session
is live. None has a switch of its own.

A keyboard collision with another application or another Jarvis shortcut leaves the old working
binding active, and that row's detail turns into an amber warning until the page is visited again.
Mouse bindings reject duplicates across every Jarvis action, including temporarily unavailable
actions, and keep the previous binding on failure. Other applications' mouse bindings cannot be
reserved or checked through Carbon. If a binding could not become active at launch, its warning
shows on every visit. Warnings live in the corresponding row. Keyboard recording instructions and
collision feedback take priority over a saved mouse warning; cancelling or successfully completing
keyboard recording restores that warning. A subsequent mouse operation shows its own feedback.
The Overlay Box shows
semibold hints in its upper section and the reply's detail in the lower one; a hint whose reply
carried a detail ends with a dim marker. Both use the configured text size, and the appearance
preview shows an example.

## Activity response sections

Each coaching response retains its delivered **Hint** and optional **Detail** as separate fields
through `ActivityResponse`. The Activity feed labels each present part, and the detail is written out
as the Markdown the model sent, fences and indentation intact. The same sections survive live replay,
reopening a saved session, and Markdown, plain-text, or HTML export. The recorder includes only the
detail the overlay actually accepted.

A session whose responses carry **Explanation** and **Code** fields opens and exports with those
sections: `ActivityResponse` decodes both fields and never writes them. Older sessions with no structured response fields at all display their original
messages; Activity does not guess boundaries from flattened prose. Every record also retains a
readable text message for older readers and the session evaluator; structured fields drive the
sectioned viewer.

## Brain

The Brain page owns the whole "who answers a coaching attempt" decision, persisted through
`BrainPreferences` (UserDefaults).

The page header sits above one vertically scrolling stack of two rounded groups: **Provider route**
and **Reasoning effort**. The Provider group is one uninterrupted route: Primary and every Fallback
row share the same label / provider / model alignment. There are no row dividers or permanent
explanatory paragraphs. Fallback rows expand the outer document instead of hiding inside a second
scroll area. While coaching runs, a compact teal **In use** tag exposes the runtime cursor without
moving or rewriting any saved target.

**Primary.** The first row selects a provider and model: the **OpenAI API** (metered by its key), the
**Gemini API** (metered by its key), the **Codex** (the user's ChatGPT plan), or **Claude Code** (the
user's Claude plan). The Gemini API is called directly; see
[architecture.md → Gemini API target](./architecture.md#gemini-api-target). Both subscriptions are
served by the helper bundled in the app and signed in from [Connections](#connections); see
[architecture.md → Subscription targets through the bundled proxy](./architecture.md#subscription-targets-through-the-bundled-proxy).
A subscription can be chosen for a new row only while the helper's last answer proved it signed in,
so the menu omits a signed-out one; an existing saved row stays visible so the user can repair or
remove it. The Brain page reads that answer from `SubscriptionSignIns` ([Status](#status)), which
probes when the page appears and only starts the helper to do so when a sign-in is saved; with
none, no subscription is selectable and nothing starts. The route menus show provider names only;
Connections owns sign-in status text.

A fresh install opens on the **OpenAI API** as Primary, so the Brain page always shows a complete,
usable route and Start never fails for want of a provider choice. That default costs the user nothing
extra: transcription defaults to OpenAI too, so the same one credential covers both, and a user who
wants a subscription brain signs in from Connections and changes Primary in one visit. There is no
"unconfigured" state; the saved route is always complete.

**Fallbacks and order.** Below the primary, an ordered list contains zero or more explicitly
authorized provider/model targets. **Add fallback** appends a row. Every row, the primary included,
has accessible `↑` / `↓` actions that swap it with its neighbor (`BrainRoute.movingTarget`), so the
primary can move down and a fallback can become the primary. Only fallback rows have `×` (Remove),
because a route always has a primary; the primary keeps the empty slot so its arrows line up with
the rows below. Rows are labelled **Primary**, **Fallback 1**, **Fallback 2**, and so on by position,
so visual order and failover order are identical. Exact duplicate targets are rejected; a second
model from the same provider is allowed as a deliberate separate target. Edits save immediately and
apply on the next coaching attempt, which the header chip says.

The [ordered provider-route contract](./architecture.md#ordered-provider-route) owns failure
budgets, fresh-attempt advancement, successful fallback retention, cycle cooldowns, and terminal
limits. Exhausting a cycle keeps listening active; a later eligible trigger can start a fresh cycle.
Proven permanent target failures remain excluded for the session. Activity shows typed failure
notices while request and scheduling detail stays in `jarvis-debug.log`.

A signed-out subscription is hidden from new selection while editing; an existing saved row stays
visible so the user can repair or remove it. A configured target that cannot serve when the session
starts or the route is edited (rejected or unavailable subscription credentials, an unanswered
health check, or a missing API key) stays in the runtime route as an unavailable entry: activation
skips it with a notice and moves forward without inventing provider requests solely to consume the
failure budget. Start is refused, with a red menu-bar icon and readiness status naming the first
target's redacted cause and next step, only when no target in the route can serve, because a
route with one usable target can still coach. Runtime movement through the route never changes the
saved list. Stop → Start begins at the saved primary again.

**Model + reasoning effort.** A **Model** dropdown is drawn from `BrainModelCatalog` per provider.
The OpenAI API and Codex share one model list. The OpenAI and Claude lists offer the newest supported
release of each model line. Gemini offers stable Gemini 4 and Flash releases. The catalog uses
concrete versions because a saved route must keep naming the release the user picked. A listed model
Codex does not serve fails at request time with the helper's `model_not_found`, which reads as a
configuration failure. Each provider remembers its own model. Without a valid preference, Jarvis
selects the first entry in that provider's catalog.
Moving a route row moves that provider's remembered model with it when the row becomes the primary.
The **Reasoning effort** group (`ReasoningEffort`: None / Low / Medium / High) is a four-segment
control whose segments show short labels and bar glyphs, so all four fit at the window's minimum
width. The effort is stored once and
applies uniformly to whichever provider is active; its default lives with the others in
[`Defaults.Brain`](../server/Sources/JarvisCore/Config/Defaults.swift). The brain client raises None to Low,
and the output budget to at least the Low budget, whenever the provider or model declares a Low floor.
The Claude Code provider declares that floor for adaptive thinking. The model catalog records which
OpenAI and Gemini releases require it. Jarvis applies the floor when encoding a request and retains
the user's saved effort.

Reads are validated: a persisted primary model id no longer in that provider's catalog uses the
provider default without rewriting the invalid value, while invalid fallback rows are removed during
route normalization, and the stored list is rewritten only when that removed something. An
unrecognized provider/effort likewise uses its existing default rather than reaching the API. A
running `CoachDriver` applies valid brain edits atomically at the coaching-attempt boundary while
transcript, client-managed history, audio pipeline, and session logs continue unchanged. A provider,
model, or route-order edit, moving the primary included, replaces the route for the next attempt
and resets the session-local cursor to the newly selected primary. Cycle recovery can also restart
at the primary, subject to session-long permanent exclusions. The old active provider is not retained as
a hidden fallback; it remains available only when the user includes it in the new list.

A reasoning-effort edit instead rebuilds the clients at the current forward-only cursor and preserves
its failure counts. An attempt already in flight keeps its snapshotted client and remains
authoritative: its success or failure updates route health normally, and the new effort begins with
the next attempt.

An edit to a route that names a subscription reads the helper first, so it meets the sign-ins
Settings showed. A route edit in which no target can serve is refused: the running route stays
intact and Activity records fixed settings-not-applied copy with runtime failure detail.
A missing brain API key makes that target unavailable; the edit can still apply when another
configured target is usable. Provider-specific partial tool-loop state from a
failed attempt is discarded, while provider-neutral pending conversation follows the newly installed
route on its next attempt. While stopped, persisted changes apply on the **next Start**. The helper's later state is
not a routing signal: if it stops or a subscription is signed out mid-session, that target's attempt
fails and follows the normal fresh-attempt route policy.

Brain-route choices persist via `BrainPreferences`. That type owns validation and normalization;
every key and default value it reads comes from
[`Defaults`](../server/Sources/JarvisCore/Config/Defaults.swift), and the per-provider model lists from
`server/Sources/JarvisCore/Brain/BrainModelCatalog.swift`.

## Tools

The Tools page lists the coaching tools the user can switch. References is the only card: the
always-on tools (screen capture, speak, stay silent) aren't listed, because Jarvis cannot start
without screen capture and a turn cannot end without one of the other two. Its one card holds the
**References** title, a brief introduction, and its switch in one row. The introduction stays
visible in both states. Below it, the list shows each selected file or folder's name and parent
location, with a remove button per source. **Add files or folders…** sits beside the supported
formats in the footer. The switch is always enabled. When it is on with no sources, an empty
state asks the user to add files or folders. Switching it off hides the
list and keeps it; switching it back on shows the same list. Source edits and the switch notify
`ReferenceRuntime` immediately to prepare future admission. A session already using References
retains its frozen access; the [References contract](./architecture.md#references) defines Start,
omission, and current-session behavior.

`ReferencePreferences` persists the selected paths and stable source identities. The source files
stay where they are and remain authoritative. The helper keeps a private, reusable cache of extracted
text and search data; removing a selection does not delete its file. Cache retention, the filename
catalog, and bounded read/search text sent to the brain provider are defined in
[sandbox.md → References data](./sandbox.md#references-data).

The picker accepts TXT, Markdown, PDF, DOCX, and folders; an unsupported direct file selection shows
inline feedback and is not saved. Unsupported files inside selected folders are excluded. Whether each source still exists is
checked off the main thread, because a stat can block on a network volume or a sleeping disk; a
missing source shows its title and path in amber. The page re-checks every time it becomes visible.
The [helper integration](./build-and-run.md#references-helper-packaging-and-integration-checks)
owns preparation and filesystem-change handling. Settings renders source feedback; preparation
progress stays out of the coaching conversation.

## Skills

The Skills page shows one card per bundled coaching skill (`SkillCatalog.bundled()`),
titled from the skill's folder name (`Skill.displayTitle`) and described by its `SKILL.md`
`description` verbatim, so the text the model reads and the text the user reads have one source.
Every card uses the same sparkles icon. Each card has its own switch and reads **EQUIPPED** or
**UNEQUIPPED**; a switched-off card dims but keeps a live switch, so it can be switched back on. The
cards sit in two columns, or one on a narrow window. The catalog is read when the page is built.

[Coding with AI](../server/Sources/JarvisCore/Resources/Skills/coding-with-ai/SKILL.md) is its own card,
a separate optional companion to [coding](../server/Sources/JarvisCore/Resources/Skills/coding/SKILL.md)
rather than nested inside it; see the skill file for its coaching rules.

Tools and Skills write `BrainPreferences.disabledTools` and `BrainPreferences.disabledSkills`, the
names that are OFF, so a capability added in a later version is on for everyone who never opened
these pages, and nothing else: a session resolves its capabilities once at Start and builds its
instructions and tool set from that one value, so a mid-session change would contradict what the
model was told earlier in the same conversation. Both header chips say edits apply on the next
Start. See [architecture.md → Capabilities](./architecture.md#capabilities).
`BrainPreferences` preserves saved reference master/read restrictions when loading preferences;
source persistence keeps its existing identities.

## Ear

The Ear page (`TranscriptionSection`) owns the speech-to-text role without conflating it with the
brain route. Its one card is `TranscriptionControls`, whose header detail says which key it uses or
that it runs on this Mac. The provider picker contains **OpenAI** (the default), **Gemini**, **Deepgram**, and
**Apple Speech (macOS 26+)**. Apple is enabled only when the running Mac and OS expose
`SpeechTranscriber`; selecting any provider persists through `TranscriptionPreferences` and applies
on the next Start, never halfway through a live session. `TranscriptionControls` shows one fixed row
set per provider — the provider row plus only that provider's rows (`visibleRows`) — so switching
providers never leaves a stale control from the previous choice visible.

With OpenAI selected, **Model** offers **GPT-4o Transcribe** (the default), opt-in **GPT
Transcribe**, and opt-in **GPT Live Transcribe** for session-by-session comparison. **Expected
languages** is a multi-select generated from the supported language values; English and Mandarin
are currently available and can be selected independently. No selection means Automatic and
sends no language hint. One selection guides recognition but does not translate. Multiple selections
guide all selectable OpenAI models through their supported fields or recording context. The row
states that selected languages guide recognition and that selecting none means automatic detection. The canonical list is one
immutable Start-time expectation shared by `me` and `them`,
so the transcription model—not a Jarvis per-turn classifier—handles a speaker switching languages
inside one sentence. **Vocabulary** is a free-text, comma-separated glossary of literal terms
(jargon, names) sent as `keywords` to bias recognition; it applies only to GPT Transcribe and GPT
Live and the row says so whenever GPT-4o Transcribe is selected. Blank entries are dropped on save.
Model-specific language, context, and turn-detection behavior is defined in
[architecture.md](./architecture.md#models-and-apis).

With Gemini selected, the card shows its own **Model**, **Expected languages**, **Vocabulary**, and
**Mode** rows, backed by their own preference fields (`geminiModel`, `geminiExpectedLanguages`,
`geminiVocabularyKeywords`, `geminiMode`) — none shared with the OpenAI rows above. **Model** offers
the one live/streaming model Jarvis supports (`GeminiTranscriptionModel`; Gemini's batch model has no
place in a live coaching session). **Expected languages** and **Vocabulary** behave the same as their
OpenAI counterparts — a multi-select language hint (empty means automatic) and a comma-separated
glossary sent as `customVocabulary` — but always apply, since Gemini's one live model accepts both
through its own supported fields. **Mode** (`GeminiTranscriptionMode`) picks **Verbatim** (the default,
preserves the raw utterance) or **Smart** (removes filler words and formats the output, so it reads
better but is no longer exactly what was said). Gemini's turn detection, wire format, and the
provider-derived wire sample rate are covered in
[architecture.md](./architecture.md#models-and-apis).

With Deepgram selected, the card shows one **Expected languages** row (`deepgramExpectedLanguages`),
a multi-select that behaves like the OpenAI one: none means automatic. Picking a single language
gives the most accurate recognition. Picking none or several uses Nova-3's multilingual mode
(`DeepgramTranscriptionModel`), which follows a speaker who switches languages. There is no
vocabulary row. Its wire format and turn detection are covered in
[architecture.md](./architecture.md#models-and-apis).

With Apple Speech selected, **Conversation locale** is populated from
`SpeechTranscriber.supportedLocales`; the initial suggestion is the supported equivalent of the
current macOS locale. Start downloads or reuses that selected model before replacing a running
pipeline. Apple Speech uses one locale for the whole session, which the row says. Jarvis does not run
parallel Apple transcribers, and the runtime never falls back to OpenAI implicitly if the Apple
analyzer fails.

Transcription preferences are validated independently: unknown OpenAI model ids use GPT-4o; unknown
or duplicate expected-language values are discarded and the remaining values use stable declaration
order; an empty list means Automatic. Gemini's model, expected languages, vocabulary, and mode each
fall back to their own default the same way on an unrecognized stored value. Existing fixed-profile
preferences are read into the matching list until the user edits it. An unsupported Apple locale
fails visibly at Start rather than choosing a different language. The provider, OpenAI
model/expected-language list, and Apple locale persist via `TranscriptionPreferences`, whose keys and
defaults come from [`Defaults`](../server/Sources/JarvisCore/Config/Defaults.swift).

## Connections

The Connections page owns authentication shared across Brain and Ear. Its two stacked cards are
**BYOK**, introduced as **Bring your own API keys**, and **Subscription**. BYOK groups **OpenAI**,
**Gemini**, and **Deepgram** into provider rows. The API-key rows each report and edit only their
own Jarvis-managed owner-only file through `APIKeyControls`
(one instance per `Credential`, keyed by `credential.rawValue` so their accessibility labels,
identifiers, and saved-key state never collide). Each row shows the key's saved state and what it
powers (`Credential.roles`) below the vendor name, with **Add API key** or **Edit** on the right.
The saved state reads **Saved** in teal once a key is saved; the role remains muted. Editors and
check results expand beneath their own provider, growing the BYOK card and the outer scrolling page.
The `OPENAI_API_KEY` fallback remains usable by Start but is deliberately not presented as a
Jarvis-managed saved key; Gemini has the same headless fallback in `GEMINI_API_KEY`
(`Credential.geminiAPIKey.environmentVariable`, read by `EnvSecretStore`), also not presented as a
saved key. Deepgram's row serves transcription only, with the same fallback in `DEEPGRAM_API_KEY`.

Saving a key checks it. One request goes out with the key in a header: a models-list request for
OpenAI and Gemini, or a token-description request for Deepgram (`CredentialVerifier.check`). The provider shows
what the vendor said under the row: **accepted**, **refused** with the provider's status, error code,
and redacted message, or **couldn't check the key** carrying the same evidence. The check answers one
question, whether the provider refused the key, so only an authentication failure is a refusal. An
exhausted quota, a blocked region, a rate limit, and a 5xx are all real problems, but none of them is
the key being wrong and rotating it fixes none of them, so each lands in the third case with its
cause quoted. They are not worth telling apart here: a session that actually hits one of them names
it in Activity. The verdict comes from the same
`CredentialCheck` table a live session uses (see
[architecture.md → Failure surfacing](./architecture.md#failure-surfacing--startup-loud-runtime-ghost)),
so Settings and a session that dies on the same key cannot disagree. The check never gates the save:
the key is written first, and a check that fails or times out lands in the inconclusive case with its
cause rather than blocking anything. While the request is in flight the provider reads **Checking the key
with …**; closing the window cancels the check and clears that state, so the next open shows no
answer rather than a check that is no longer running. An answered verdict belongs to the key that was
checked, so it survives a reopen and is cleared by editing the key. The request is a models list
rather than a real completion because it
costs nothing and still proves the key, the network path, and the region; it does not prove billing,
which OpenAI only reports on a real request, which is why the wording is "accepted" rather than a
claim that the account is healthy.

The **Subscription** card (`SubscriptionControls`) has one row each for **Codex**
and **Claude Code**. Opening Connections probes the bundled helper, starting it if it is
not running, through `SubscriptionSignIns`. The card renders account health from that shared owner's
answer; [model eligibility](#status) also informs the hub, Brain page, and Start. The state
reads under the row's title, as the key rows' does, with actions on the right. Foundation-only
`SubscriptionConnectionState` in Core derives those actions from saved accounts, health, and the
operation in progress. `SubscriptionSignIns` uses the same decision to accept clicks, so a stale
button cannot perform a different action. AppKit renders the result and opens a sign-in URL only
on the user's explicit request:

- **Checking…** until the probe answers, with **Sign out** available for a saved account.
- **Signed in** (teal), with the account's email and plan, and a **Sign out** button.
- **Signed out**, with a **Sign in** button that starts the helper if needed. No saved credentials
  means Sign in stays available even when an old health answer named that account healthy.
- **Sign in again** (amber) when the helper reports rejected credentials, with the redacted cause
  and a **Sign in** button.
- **Temporarily unavailable** (amber) for an expired access token, credential-wide cooldown, or unknown credential
  health, with **Try again** and **Sign out**; none proves the account signed out. Retry keeps the
  saved credentials; Sign out removes them so the user can start a fresh login.
- **Not running** (amber), with the helper's own reason and **Try again** plus **Sign out** when
  credentials exist, or **Sign in** when none exist. Local sign-out does not need a working helper.
- **Disabled credentials** or **multiple saved accounts** (amber), with the cause and only
  **Sign out**. Rejected authentication instead offers only Sign in, which replaces the old account
  on success; two actions would offer redundant recovery paths in that case.
- **Signing in…** while a sign-in runs, with a **Cancel** button.
- **Signing out…** while credentials are removed, with its action disabled.

**Try again** checks the clicked subscription and requests one targeted refresh if its access token
has expired and can still be renewed. It replaces a pending passive check immediately, and the
canceled check's late answer is ignored. While the requested retry runs, its button reads
**Trying again…**, retry and account-change buttons are disabled, and the previous health error
stays visible until the new answer arrives. The helper's check is shared by both rows, so account
changes wait for that bounded check to finish; a credential refresh must not race a deletion.
Retry stays disabled while a sign-in or sign-out is running. Completion publishes the new answer
and enables actions again; failure does not schedule another retry. Opening Connections keeps the check passive; healthy credentials and
rejected refresh tokens do not trigger a refresh request.

Subscription rows retain the redacted failure identity and cause without button instructions or
navigation advice; Activity retains the relevant next-step advice. Starting a new action clears
the previous action's error, so a recovered account cannot remain covered by a stale sign-in or
sign-out failure. The text wraps, is selectable, and has space between lines; each row and its card
measure the message at the current width and grow to
fit. Actions remain aligned at the top right, and the outer page scrolls when needed. This keeps
the cause readable at both the default and minimum window width.

**Sign in** runs the helper's login for that vendor, opens the vendor's sign-in page in the default
browser, and waits up to ten minutes for the browser to hand the account back. It is the one place
Jarvis opens a URL, and only because the user pressed the button. A failed sign-in shows the helper's
redacted reason under the row. **Sign out** cancels a pending Start whose configured route uses that
subscription before deleting the vendor's credential files, so a captured healthy answer cannot start
with removed credentials. The user presses Start again to recheck the route and use an available
configured fallback. One account per subscription is supported; a successful Sign in replaces the
previous account. The previous credentials
stay saved during browser sign-in and remain saved if the login fails or is canceled. A failed
sign-out reports the redacted cause and derives the available actions from whichever credentials
remain. Repeated clicks cannot start another operation for the same row.
Jarvis decodes only passive health fields and discards token-bearing refresh responses. Tokens
stay in the helper's owner-only credential directory, apart from the
secrets file ([sandbox.md](./sandbox.md) says where, and what a login reaches). The page's header
chip reads **n keys saved** (or **1 key saved**), counting only managed API keys. It describes saved
connections; the hub judges whether the configured session route can start.

An API key is mandatory for the selected transcription provider. Each brain target needs its own
key to be usable, and Start skips targets whose keys are missing when another target can serve.
Apple Speech with a
subscription-only route can start without either key. Saving a managed key while a session runs
preserves route health: it refreshes the brain clients of every route target that uses that key, and
the future reconnect credential of a live transcription socket for the same provider. Neither ever
replaces a subscription client, and a saved credential only ever reaches the clients built for its
own provider.

## Capture Scope

What `capture_screen` shoots, chosen on the Eye page — one dropdown covering both the scope and, for
entire-display capture, the display: **Active window (recommended)** plus one **Entire display**
entry per connected display. Active-window mode reads the window server's single front-to-back z-order at capture time
(`WindowScopedScreenCapture` in `JarvisScreenCapture`, with the pick itself pure logic in Core's
`FrontWindowSelector`) and shoots the window the user last clicked or typed into — whichever
display it lives on — via `screencapture -l`, which reads the window's own backing image (clean
even when partially covered; `-o` omits the shadow). Jarvis's own windows, non-app layers (dock,
panels), and tiny layer-0 helper windows are skipped.

The window shot also gets typed text evidence. **Read Chrome page text** is off by default. When the
user turns it on while Jarvis is stopped and grants the optional macOS Accessibility permission,
`BrowserAccessibilityReader` performs read-only queries against the exact foreground Chrome window
chosen for the screenshot. It extracts bounded text from that window's active web area, excludes
secure fields, and may include content above or below the viewport. It does not read raw HTML,
background tabs, browsing history, cookies, or hidden form values, and it never scrolls or changes
the page. Jarvis checks the active document identity around JPEG capture and discards Accessibility
text if the tab changes, leaving OCR as the matching evidence. Accessibility trees remain incomplete
for lazy or virtualized content, editors such as
Monaco, canvas, images, and diagrams. The switch remains Off unless permission is live. Enabling may
request permission only while stopped; turning it Off is available during a session and applies to
the next coaching attempt.

`ScreenTextRecognizer` always runs Apple Vision OCR (`.accurate`, language correction off) on an
active-window screenshot. OCR is marked as current-viewport, fallible evidence and accompanies
Accessibility text when that source is available. The screenshot stays ground truth for diagrams,
layout, and visible exact-token claims. Screen evidence has no separate historical cache.
Nothing eligible on screen falls back to a full shot of the **main display**; fallback and
entire-display captures omit text evidence because a whole display would include unrelated clutter.

The **Entire display** entries are named and numbered the way `screencapture -D` counts displays
(1 = the main display, the one with the menu bar; the dropdown enumerates `NSScreen.screens`, main
first, matching that order) and refresh when displays are plugged or unplugged while the Eye page is
visible. The chosen display persists as the 1-based `-D` index alongside the scope.

The scope, display, and browser-text choice are frozen in the session plan used by an attempt. A
change applies at the next attempt boundary. Reads are validated: an unrecognized
stored scope falls back to the default, a stored index < 1 clamps to the main display, and if the
chosen display no longer exists (the monitor was unplugged since it was chosen) `screencapture -D`
fails and `ScreenCaptureCLI` reshoots the main display rather than dropping the screenshot.
Fallbacks from active-window scope always capture the main display — a display index left over
from an old entire-display selection never steers them. A transient-file cleanup failure is not an
ordinary capture failure: it poisons the session-local runner and returns without a window/display
fallback or a later capture.

Both values, their keys, and the main-display floor are declared in
[`Defaults.Screen`](../server/Sources/JarvisCore/Config/Defaults.swift).

## Key Files

| File | Role |
|---|---|
| `frontend/macos/Sources/JarvisApp/Settings/SettingsSection.swift` | Page protocol definition |
| `frontend/macos/Sources/JarvisApp/Settings/SettingsWindow.swift` | Host window: hub and page container, navigation, notices, settings observation |
| `frontend/macos/Sources/JarvisApp/Settings/SettingsDestination.swift` | Every page's identity and the head-part-to-page map |
| `frontend/macos/Sources/JarvisApp/Settings/SettingsPageTransition.swift` | The grow-from-origin page animation and its Reduce Motion cross-fade |
| `frontend/macos/Sources/JarvisApp/Settings/SettingsPageContainer.swift` | Holds the hub and pages; only the current one takes clicks |
| `frontend/macos/Sources/JarvisApp/Settings/SettingsTheme.swift` | Every Settings color, per appearance and contrast |
| `frontend/macos/Sources/JarvisApp/Settings/NSView+SettingsTheme.swift` | Resolves a theme color for a layer property |
| `frontend/macos/Sources/JarvisApp/Settings/SettingsBackgroundView.swift` | The radial window backdrop |
| `frontend/macos/Sources/JarvisApp/Settings/SettingsStyle.swift` | Shared page/card/row sizing and spacing tokens |
| `frontend/macos/Sources/JarvisApp/Settings/SettingsPageView.swift` | Page header (back, badge, title, summary, chip), notice, and content shell |
| `frontend/macos/Sources/JarvisApp/Settings/SettingsBackButton.swift` | `‹ JARVIS`, bound to ⌘[ |
| `frontend/macos/Sources/JarvisApp/Settings/SettingsNoticeView.swift` | A page's amber notice and its fix button |
| `frontend/macos/Sources/JarvisApp/Settings/SettingsCardView.swift` | Rounded group boundary, optional header, and resize callback |
| `frontend/macos/Sources/JarvisApp/Settings/SettingsCardStack.swift` | Shared top-aligned scrolling column of cards |
| `frontend/macos/Sources/JarvisApp/Settings/SettingsCalloutView.swift` | Shared info and warning callout |
| `frontend/macos/Sources/JarvisApp/Settings/SettingsRowView.swift` | Shared label/help/trailing-control row |
| `frontend/macos/Sources/JarvisApp/Settings/SettingsScrollView.swift` | Viewport-change adapter for variable-height documents |
| `frontend/macos/Sources/JarvisApp/Settings/Home/SettingsHome.swift` | The hub page's lifecycle |
| `frontend/macos/Sources/JarvisApp/Settings/Home/SettingsHubModel.swift` | Reads the hub's inputs and publishes `RobotHubState` |
| `frontend/macos/Sources/JarvisApp/Settings/Home/SettingsHomeView.swift` | Hub layout: header, meter, robot, slots, connectors, dock |
| `frontend/macos/Sources/JarvisApp/Settings/Home/RobotHeadView.swift` | Jarvis's head, drawn and animated in code; `+Geometry` holds its shapes |
| `frontend/macos/Sources/JarvisApp/Settings/Home/RobotSlotView.swift` | One part's slot button |
| `frontend/macos/Sources/JarvisApp/Settings/Home/HomeDockButton.swift` | One chamfered dock button |
| `frontend/macos/Sources/JarvisApp/Settings/Home/ReadinessMeterView.swift` | The hub header's readiness meter |
| `frontend/macos/Sources/JarvisApp/Settings/Home/RobotPart+Presentation.swift` | Each part's title and symbol |
| `server/Sources/JarvisBrainProviders/Proxy/SubscriptionSignIns.swift` | Owns Settings health checks, sign-in/sign-out/retry operations, and the answer shared by Connections, the hub, and the Brain page |
| `server/Sources/JarvisCore/Config/SubscriptionConnectionState.swift` | Saved accounts, health, and current operation → Connections text and allowed actions |
| `server/Sources/JarvisCore/Brain/BrainRouteAvailability.swift` | Target eligibility and ordered fallback selection shared by readiness and Start |
| `server/Sources/JarvisCore/Config/RobotHub.swift` | Inputs → hub state, the hub's one decision point |
| `server/Sources/JarvisCore/Config/RobotHealth.swift` | The hub's status rules |
| `server/Sources/JarvisCore/Config/RobotPartSummaries.swift` | Each slot's saved-setting text |
| `server/Sources/JarvisCore/Config/RobotHubInputs.swift`, `RobotReadiness.swift` | Everything the hub reads |
| `server/Sources/JarvisCore/Config/RobotHubState.swift`, `RobotSlotState.swift`, `RobotHubMeter.swift`, `RobotPartHealth.swift`, `RobotPartSummary.swift`, `RobotPart.swift` | What the hub shows |
| `frontend/macos/Sources/JarvisApp/Settings/BrainSection.swift` | Brain page: provider route + reasoning effort |
| `frontend/macos/Sources/JarvisApp/Settings/TranscriptionSection.swift` | Ear page |
| `frontend/macos/Sources/JarvisApp/Settings/ToolsSection.swift` | Tools page: References and its sources |
| `server/Sources/JarvisSession/References/ReferenceRuntime.swift` | Preparation configuration shared by Settings and Start |
| `server/Sources/JarvisSession/References/ReferenceSourceWatcher.swift` | Selected-source filesystem events |
| `frontend/macos/Sources/JarvisApp/Settings/SkillsSection.swift` | Skills page |
| `frontend/macos/Sources/JarvisApp/Settings/SkillCardView.swift` | One skill's card |
| `frontend/macos/Sources/JarvisApp/Settings/SkillCardGridView.swift` | Responsive skill card grid |
| `server/Sources/JarvisCore/Config/Skill+DisplayTitle.swift` | A skill's card title from its folder name |
| `frontend/macos/Sources/JarvisApp/Settings/ConnectionsSection.swift` | BYOK card with per-credential API-key rows (OpenAI, Gemini, Deepgram) + the Subscription card |
| `frontend/macos/Sources/JarvisApp/Settings/SubscriptionControls.swift` | Renders the Subscription card's shared state and dispatches explicit actions |
| `server/Sources/JarvisBrainProviders/Proxy/LocalProxySupervisor.swift` | Starts, probes, and restarts the bundled helper; owns its credential directory |
| `server/Sources/JarvisBrainProviders/Proxy/LocalProxySignIn.swift` | Runs one browser sign-in through the helper and reports its URL and outcome |
| `server/Sources/JarvisSession/Session/CredentialVerifier.swift` | The provider-specific request behind a saved key's verdict: models-list for OpenAI and Gemini, token description for Deepgram |
| `frontend/macos/Sources/JarvisApp/Settings/BrainTargetRowView.swift` | Shared inline provider/model row for primary and fallback targets |
| `frontend/macos/Sources/JarvisApp/Settings/ProviderRouteEditor.swift` | Unified route card and its persistence mutations, including reorder |
| `server/Sources/JarvisCore/Brain/BrainRoute.swift` | The ordered route, its normalization, and `movingTarget(at:by:)` |
| `frontend/macos/Sources/JarvisApp/Settings/TranscriptionControls.swift` | Transcription provider/model/language-or-locale behavior card |
| `frontend/macos/Sources/JarvisApp/Settings/ExpectedLanguagePicker.swift` | Scalable expected-language chips + multi-select popover |
| `frontend/macos/Sources/JarvisApp/Settings/APIKeyControls.swift` | Collapsed Jarvis-managed API-key editor, one instance per `Credential` |
| `server/Sources/JarvisCore/Transcription/TranscriptionProvider.swift` | Provider identities, labels, per-provider credential + audio format |
| `frontend/macos/Sources/JarvisApp/Settings/OverlaySection.swift` | Mouth page: overlay appearance |
| `frontend/macos/Sources/JarvisApp/Settings/DisplaySection.swift` | Eye page: capture scope and optional Chrome text controls |
| `frontend/macos/Sources/JarvisApp/Capture/BrowserAccessibilityPermission.swift` | User-initiated Accessibility grant and status |
| `frontend/macos/Sources/JarvisScreenCapture/BrowserAccessibilityReader.swift` | Bounded, read-only active-tab semantic extraction |
| `frontend/macos/Sources/JarvisScreenCapture/ScreenTextResolver.swift` | Combines optional Accessibility text with current-view OCR |
| `frontend/macos/Sources/JarvisApp/Settings/OverlaySurfaceSettingsView.swift` | The Overlay Box card and its slider/readout rows |
| `frontend/macos/Sources/JarvisApp/Settings/NSScreen+DisplayTitles.swift` | Display naming for the dropdown's entire-display entries |
| `frontend/macos/Sources/JarvisApp/Settings/GeneralSection.swift`, `GeneralSettingsView.swift` | General's left-side tabs and Privacy switch |
| `frontend/macos/Sources/JarvisApp/Settings/HotkeySection.swift`, `HotkeyBindingView.swift`, `ShortcutSettingsRowView.swift` | Shortcut bindings, descriptions, and adaptive rows |
| `frontend/macos/Sources/JarvisApp/Settings/HotkeyRecorderButton.swift` | The keyboard binding and recording button |
| `frontend/macos/Sources/JarvisApp/Settings/MouseHotkeyBindingView.swift`, `MouseHotkeyRecorderButton.swift` | Optional mouse binding controls and cancellable recording |
| `frontend/macos/Sources/JarvisApp/Shortcuts/MouseHotkeyController.swift` | Permission-aware mouse event tap and dispatch |
| `server/Sources/JarvisCore/Config/MouseHotkeyCombination.swift`, `MouseShortcutRouter.swift` | Mouse validation, duplicate rejection, exact matching, and click consumption |
| `frontend/macos/Sources/JarvisApp/Settings/NSView+PixelGrid.swift` | Rounds centered text to the screen's pixel grid |
| `frontend/macos/Sources/JarvisApp/Settings/ActivitySection.swift` | Activity page |
| `server/Sources/JarvisCore/Brain/BrainProvider.swift` | The four providers: the OpenAI and Gemini APIs and the two subscriptions |
| `server/Sources/JarvisBrainProviders/LocalAgent/AgentCLIDetector.swift` | The evaluator's CLI binary discovery + bounded authentication-status detection |
| `server/Sources/JarvisCore/Brain/BrainModelCatalog.swift` | Curated per-provider model lists (`BrainModel`) |
| `server/Sources/JarvisCore/Brain/ReasoningEffort.swift` | The four effort levels |
| `server/Sources/JarvisEvaluation/AgenticEvaluator.swift` | Read-only Claude Code / Codex session audit invoked by Activity and `EvalPrep` |
| `server/Sources/JarvisCore/Config/Defaults.swift` | Every user setting's key, default, and valid range |
| `server/Sources/JarvisCore/Config/BrainPreferences.swift` | UserDefaults persistence, provider storage preference, and route validation |
| `server/Sources/JarvisCore/Config/ReferencePreferences.swift` | The reference sources Tools lists |
| `server/Sources/JarvisCore/Coach/CoachDriver.swift` | Between-attempt route application and attempt orchestration |
| `server/Sources/JarvisCore/Config/ScreenCapturePreferences.swift` | Capture scope + display persistence + clamping |
| `frontend/macos/Sources/JarvisScreenCapture/ScreenCaptureCLI.swift` | Executes the attempt's frozen `SessionPlan` capture selection and handles main-display fallback |
| `server/Sources/JarvisCore/Config/OverlayAppearance.swift` | UserDefaults persistence; `OverlayBoxApplying` protocol |
| `server/Sources/JarvisCore/Config/TranscriptionPreferences.swift` | Persisted transcription selection + validation |
| `frontend/macos/Sources/JarvisOverlay/OverlayBoxPanel.swift` | The Overlay Box; `OverlayBoxApplying` conformance |
| `frontend/macos/Sources/JarvisOverlay/NSWindow+CaptureExclusion.swift` | The shared window capture-exclusion helper |

## Related Pages

- [overlay-invisibility.md](./overlay-invisibility.md) — Settings, auxiliary windows, overlay protection, and capture limits
- [build-and-run.md](./build-and-run.md) — the embedded activity log
