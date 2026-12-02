# Agent Canvas Owner Round 3 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Two canvas levels (Overview, Detail), slash commands in the canvas composer, and a sent prompt that shows at once.

**Architecture:** ElisCore keeps the pure parts (level enum and decoding, the slash menu filter, the local-prompt
reconcile); the app wires them into `PaneCanvasView`, `CanvasComposer` and `PaneCanvasModel`.

**Tech Stack:** Swift 6, ElisCore (swift-testing), SwiftUI/AppKit in `macos/Elis`, `elisctlKit`.

**Spec:** `docs/superpowers/specs/2026-12-02-agent-canvas-owner-round-3-design.md` (amends
`docs/superpowers/specs/2026-11-30-agent-canvas-design.md`).

## Global Constraints

- Verbatim for every delegated agent: “never execute `elis`/`elisctl` against the default socket, never launch or quit the app, static reading only.”
- An owner Debug instance runs from `macos/build/DerivedData`: implementers build with `-derivedDataPath build/DerivedData-impl` and never touch processes.
- ElisCore imports no AppKit, SwiftUI or CoreGraphics. Files ≤1000 lines; `ControlServer.swift` and `AppStore.swift` stay line-neutral.
- UI copy is English: `Overview`, `Detail`, `sending`, `queued`.
- Wire values: `session.view --level overview|detail`; `turn` and `event` are accepted on input and mean `detail`; the
  refusal for anything else stays `invalid canvas level`.
- Hosted and UI tests for these views belong to mac plan Task 13; these tasks end with ElisCore tests and a build.
- The phone is the reference for slash commands: `mobile/lib/chat/chat_composer.dart` (`slashMatches`, the menu, the
  typed-command write) and `mobile/lib/chat/transcript.dart` (`SlashCommand`). Claude Code facts: a pasted bare
  `/prefix` + Enter completes to the menu's match; a typed command runs as typed.
- Commit after each task with the line `Claude-Session: https://claude.ai/code/session_018MUCCQenBCcC9gJ7wMpu1G`; never push.

## Review Focus

1. A canvas saved at `turn` restores as `detail`, never drops the canvas.
2. The same prompt text sent twice in a row: two local blocks, each confirmed by its own transcript item.
3. A slash menu with zero matches: no menu, Enter sends the typed text as a command.
4. A send that fails after the paste (gate step 2): the local block does not stay as `sending` forever.
5. A multi-line draft starting with `/`: sent as a message, not as a command.

---

### Task 1: Two levels

**Files:** `shared/ElisCore/Sources/ElisCore/Canvas/SessionCanvas.swift`, `CanvasLayout.swift`, `CanvasBuilder.swift`
(any `.turn`/`.event` level use), `ControlDispatcher+View.swift`, `elisctlKit/Session+View.swift`, the app's
`PaneCanvasView.swift`, `PaneCanvasModel.swift`, `CanvasScrollView.swift`, `CanvasPromptBlock.swift`,
`AppActions+Canvas.swift`, `AppActions+Palette.swift`, `elisApp+Menus.swift`, `SidebarOutlineView.swift`, and every
test that names a level (grep `CanvasLevel`, `.turn`, `.event`, `"turn"`, `"event"` under the canvas and view code).

**Interfaces:** Produces `CanvasLevel` with cases `overview, detail` (raw values `"overview"`, `"detail"`), a
`Decodable` init that maps `"turn"` and `"event"` to `.detail`, and `CanvasLevel(argument:)` (or the existing parse
site) accepting the same. Default level is `.detail`.

- [ ] Write failing tests: `aSavedTurnLevelRestoresAsDetail` and `aSavedEventLevelRestoresAsDetail`
  (SessionCanvasPersistenceTests); `sessionViewAcceptsTurnAndEventAsDetail` and an unknown level still answers
  `invalid canvas level` (AppStoreViewTests or the dispatcher test); `elisctl session view --level` help lists
  `overview|detail` (SessionViewCommandsTests).
- [ ] Remove `turn`; rename `event` to `detail`. `detail` keeps today's `event` behavior (every block expanded,
  `eventWidth` floor). Pinch steps between the two levels. The picker shows `Overview` and `Detail`.
  Today's `turn`-only metrics (`leadWidth` floor, collapsed blocks) go if nothing else uses them.
- [ ] `cd shared/ElisCore && swift test --skip HudHelperTests` (foreground, filter `✘|Test run with`); the app
  builds into `build/DerivedData-impl`.
- [ ] Commit `feat(mac): canvas levels are Overview and Detail`.

### Task 2: A sent prompt shows at once

**Files:** Create `shared/ElisCore/Sources/ElisCore/Canvas/CanvasLocalPrompts.swift` and its test file; modify
`CanvasFeed.swift` (keep `commands` and `meta.queued` from pages), `CanvasBuilder.swift` or the model's block list
(append local prompt blocks at the lead tail), `macos/Elis/Views/Canvas/PaneCanvasModel.swift` (`send`),
`CanvasBlockViews.swift` (the `sending`/`queued` mark).

**Interfaces:** Produces `struct CanvasLocalPrompt: Equatable, Sendable { id: String; text: String; sentAt: Date;
state: State }` with `enum State { case sending, queued, failed }`, and
`static func reconcile(_ local: [CanvasLocalPrompt], items: [ControlTranscriptItem], queued: [String]?, now: Date)
-> [CanvasLocalPrompt]`.

- [ ] Write failing tests in `CanvasLocalPromptsTests`: `aTranscriptPromptWithTheSameTextRemovesTheLocalOne`
  (whitespace-normalized match, only prompt items that arrived after `sentAt`'s page);
  `twoEqualTextsNeedTwoTranscriptItems`; `aQueuedTextReadsQueued`; `aSendingPromptFailsAfterThirtySeconds`
  (30 s with no queue entry and no item → `failed`); `queuedStaysUntilItsItemArrives` (no timeout while queued).
- [ ] Implement `reconcile`. `PaneCanvasModel.send` appends a `.sending` local prompt when the gate wrote the text
  (success, or the paste-landed step 2) and removes it on a refusal before any write. Every feed revision runs
  `reconcile`. Local prompts render as prompt blocks at the lead tail with a small `sending`/`queued`/`failed` mark.
- [ ] Sending while Claude is busy works: if the gate refuses only because a turn is running, fix the precondition so a
  visible empty input box suffices (Claude queues the message). Keep the dialog and paste-hint refusals.
- [ ] ElisCore tests pass; the app builds into `build/DerivedData-impl`.
- [ ] Commit `feat(mac): a sent canvas prompt shows at once, queued while Claude works`.

### Task 3: Slash commands

**Files:** Create `shared/ElisCore/Sources/ElisCore/Canvas/CanvasSlashMenu.swift` and its test; modify
`PromptKeys.swift` (a typed command sequence), `macos/Elis/Views/Canvas/CanvasComposer.swift`,
`PaneCanvasModel.swift`, and `AssistantComposer.swift` only if it needs a key hook for ↑/↓/Tab/Esc while a menu
shows.

**Interfaces:** Consumes `CanvasFeedState.commands: [ControlTranscriptCommand]` from Task 2. Produces
`CanvasSlashMenu.matches(_ all: [ControlTranscriptCommand], typed: String) -> [ControlTranscriptCommand]` (prefix
matches first, then substring, as the phone's `slashMatches`) and `PromptKeys.command(_ text: String) -> [PromptWrite]`
(typed text, then Enter).

- [ ] Write failing tests: `CanvasSlashMenuTests` (`aSlashOpensEveryCommand`, `prefixMatchesComeFirst`,
  `whitespaceClosesTheMenu`, `noMatchGivesNoMenu`); `PromptKeysTests.aCommandIsTypedThenEntered`.
- [ ] Implement. In the composer, `/` at the start of a draft with no whitespace shows the menu above the field with
  each command's name and description; ↑/↓ move, Tab/Enter complete (Enter on a completed full name sends), Esc
  closes; a click picks. `send` routes a one-line draft starting with `/` through `PromptKeys.command` and the gate; a
  multi-line one is a message.
- [ ] After a command whose `panel` is true is sent, switch the session to the terminal through the same seam as
  `session.view terminal`.
- [ ] The sent command shows as a local prompt (Task 2) until its `command` item arrives.
- [ ] ElisCore tests pass; the app builds into `build/DerivedData-impl`.
- [ ] Commit `feat(mac): canvas composer runs slash commands`.

### Task 4: Tool piles fold as on the phone

Owner 2026-12-02: "fold tool groups, as the phone already does". Reference: `mobile/lib/chat/items.dart` `runLabel` and
`_runMark`.

**Files:** `shared/ElisCore/Sources/ElisCore/Canvas/CanvasLayout.swift` (pile height), a new pure helper in
`shared/ElisCore/Sources/ElisCore/Canvas/` for the label and mark, `macos/Elis/Views/Canvas/CanvasPileView.swift`,
`CanvasBlockViews.swift`, tests.

**Interfaces:** Produces `CanvasPile.label(_ chips: [CanvasChip]) -> String` (first three distinct tool names, an MCP
tool by the part after the last `__`, then `and N other call(s)`) and `CanvasPile.mark(_ chips: [CanvasChip]) -> String`
(`◯ running` if any runs, else `✗ N` failed, else `✓`).

- [ ] Write failing tests: `aPileLabelNamesThreeToolsThenCounts` (`Read, Grep, search and 5 other calls`),
  `aSinglePileOfOneToolHasNoCount`, `aRunningPileMarksRunning`, `aFailedPileCountsFailures`, and a layout test that a
  collapsed pile at detail is one row high and an expanded one grows by its call rows.
- [ ] A pile at detail starts collapsed to one row: the label, the mark, a chevron. A click expands it to today's open
  pile (one row per call) and back. It uses the same per-block expand state as text blocks; the duplicated
  "pile always open" rule (CanvasLayout.swift ~153, CanvasBlockViews.swift ~38) goes.
- [ ] ElisCore tests pass; the app builds into `build/DerivedData-impl`.
- [ ] Commit `feat(mac): canvas tool piles fold into one row, as on the phone`.

### Task 5: The canvas opens when Claude starts

Spec: decision 4 of `docs/superpowers/specs/2026-12-02-agent-canvas-owner-round-3-design.md`. No setting.

**Files:** `shared/ElisCore/Sources/ElisCore/AppStore+Agent.swift` (the agent settle and the remote report path),
`Canvas/Session+View.swift` or `Canvas/AppStore+View.swift` (the runtime opt-out), tests. `Session.swift` gains at most
one stored property.

**Interfaces:** Produces a runtime per-session opt-out, set by a switch to the terminal while the agent runs and
cleared when the agent ends; the settle opens the canvas on an agent start unless it is set.

- [ ] Write failing tests (ElisCore): `aClaudeStartOpensTheCanvas`, `aManualTerminalSwitchHoldsUntilTheNextStart`,
  `aRemoteAgentReportOpensTheCanvas`, `aRestoredCanvasIsNotChangedByAStart`, `anAgentWithoutACanvasOpensNothing`,
  `theAgentEndingShowsTheTerminal`.
- [ ] Implement in the shared settle seam so local samples and remote reports take the same path.
- [ ] ElisCore tests pass; the app builds into `build/DerivedData-impl`.
- [ ] Commit `feat(mac): the canvas opens when Claude starts`.

### Task 6: Canvas input and focus count as the pane's

Owner 2026-12-02 approved: reading and answering in the canvas must clear the session's status and badge as the
terminal does. Today canvas writes (`ControlServer+SessionTyping.write`: `insertPasted`, `sendKey`, `zmx type`) fire
neither `onUserInputClearsStatus` nor `onUserInput`, the OSC focus suppression (`NotificationManager.swift` ~66)
looks only for a first-responder `GhosttySurfaceView`, and `clearUnseenOnRefocus` runs only for a focused surface.

One rule: the canvas stands in for its pane's terminal, so input and focus in it count as that pane's.

**Files:** one app-side seam reused by the canvas (for example a static helper beside `elisApp.wireStatusClear` that
runs the same steps as the surface closures: `noteUserActivity`, `forwardSeenKeystroke` / badge reset,
`forwardStatusKeystroke` else `clearStatus(by:)` under the live `GhosttyApp.shared.statusReset`/`badgeReset`);
`CanvasComposer.swift` / `PaneCanvasModel.swift` (`send`, `answer`); `NotificationManager.swift`; the canvas host
for refocus; ElisCore only if a pure predicate is worth a test.

**Interfaces:** Consumes `Session.canvasOwnsKeys`, `Session.canvasPane`, `AppStore.clearStatus(by:pane:reset:forSession:)`,
`forwardStatusKeystroke`, `forwardSeenKeystroke`, `clearUnseen`, `markSeen`, `NotificationManager.clearDelivered`.

- [ ] A key typed in the composer counts as `.other` typing in the canvas pane; a send, a slash command and a sent
  answer (`PaneCanvasModel.answer` success, the permission card included) count as `.submit`. Esc that the canvas
  forwards as an interrupt counts as `.interrupt`. The terminal's own routes stay unchanged; a remote row goes
  through `forwardStatusKeystroke` first, exactly as `wireStatusClear` does.
- [ ] Notification suppression: an OSC notification from a pane whose canvas owns the keys of the key window of an
  active app is suppressed, as for a focused terminal surface (`TerminalNotification.shouldDeliver` unchanged;
  compute `firingIsFocused` to include that case).
- [ ] Refocus: when the window becomes key while the canvas owns the keys, clear the badge and delivered banners as
  `clearUnseenOnRefocus` does for a surface. Composer focus taken by a click already clears through `focusPane`.
- [ ] Tests: host-free where a predicate is extracted; otherwise leave hosted tests to mac Task 13 and list them in
  the report. ElisCore tests pass; the app builds into `build/DerivedData-impl`.
- [ ] Commit `fix(mac): typing and focus in the canvas count as the pane's`.
