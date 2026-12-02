# Agent Canvas (Mac: mode, `session.view`, native view) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Claude Code pane on the Mac toggles between its terminal and a native canvas of the session's transcript, driven by a titlebar button, a keymap action and `session.view`.

**Architecture:** `Session` stores one optional `SessionCanvas` value (pane identity + level); `AppStore+View` is the single seam the titlebar, menu, palette, keymap and `session.view` share. ElisCore owns the pure pipeline `CanvasFeed` (poll + upsert) → `CanvasBuilder` (turns, piles, rails, seams) → `CanvasLayout` (Double geometry, Fenwick prefix sums). The app mounts an always-present `PaneCanvasHost` in `deckPane`, whose `NSScrollView` document mounts one `NSHostingView` per visible block.

**Tech Stack:** Swift 6, ElisCore (swift-testing, no AppKit/CoreGraphics), SwiftUI + AppKit in `macos/Elis`, XCTest hosted tests (`ElisTests`), XCUITest (`ElisUITests`), ArgumentParser (`elisctlKit`), Qt/C++ for the Linux refusal.

**Spec:** `docs/superpowers/specs/2026-11-30-agent-canvas-design.md`. Visual reference: `docs/superpowers/specs/assets/2026-11-30-agent-canvas-prototype.html`.

## Global Constraints

- This plan starts after `docs/superpowers/plans/2026-12-01-agent-canvas-data.md` and `docs/superpowers/plans/2026-12-01-agent-canvas-prompt-port.md` have landed. Where a spelling here differs from those plans' Interfaces blocks, theirs wins.
- Names consumed from the data plan: `PathFinder.paths(in text: String) -> [String]` and `PathFinder.extensions` (paths come back as written, `~` unexpanded, `:line[:col]` stripped); item fields `doneTime: String?`, `durationMs`, `command`, `background`, `taskId`, `denial` (raw `toolDenialKind`: `permission-rule`, `automode-blocked`, `automode-unavailable`, `user-rejected`, `interrupted`), `decisionSource` (`hook` marks a hook denial), `messageCount`, `agentId` (on Agent/Task tool items), `runId` (on Workflow tool items); item kind `turn`; `ControlTranscriptMeta.cost: ControlTranscriptCost?` (`totalCostUSD`, `totalLinesAdded`, `totalLinesRemoved`); `ControlTranscriptAgent.agentId`; `ControlArgs.agent` and `ControlArgs.detailed` (`--agent`, `--detail`); an unknown agent id answers `subagent transcript not found`; `Command.sessionFile` with `ControlArgs.path`/`.maxBytes` answering `ControlResult.file: ControlFileRead?` (`path, size, mimeType, data?, text?, truncated?`), refusals `path is not in this session's transcript`, `file not found`, `file is not readable`.
- Names consumed from the prompt-port plan: `ScreenGrid` (`init(text:)`, the coloured decoder of `zmx screen NAME --vt`, `colours`), `ZmxClient.styledScreen(name:)` and its elis-server route, `ClaudeScreen.read` (`bottomStack`, `limit`, `statusRows`), `PromptDialog.read`, `PromptMatch.match`/`.anchored`, `PromptState`, `PromptAnswer`, `PromptKeys.steps(_:answer:)`, `PromptKeys.needsSecondTap`, `PromptKeys.discussRow`, `PromptWrite` (`.key(PromptKey) | .text | .paste`), `PromptKey.xterm`, `PromptGate.run(_:read:write:pasteSafe:)`, `PromptCardChecks.proven`.
- Prompt buttons are live only where a coloured grid exists: a zmx-backed (Live) pane whose zmx has `--vt`. A pane without a daemon, an older zmx, a failed read, and every case the phone keeps unproven (`PromptCardChecks`: single-choice Other, persistent-rule rows, preview notes, WebFetch) show the read-only block with `answer in the terminal` and `Show terminal`.
- Verbatim for every delegated agent: “never execute `elis`/`elisctl` against the default socket, never launch or quit the app, static reading only.” Task 12 (show me) belongs to the orchestrator, not to a subagent.
- Native SwiftUI/AppKit only. ElisCore imports no AppKit, SwiftUI, CoreGraphics or GhosttyKit; geometry is `Double`.
- `Session.swift` is at 984/1000 lines: it gains exactly one stored property (Task 1). Every other member goes in `Session+View.swift`.
- Deck constant-shape rule (`.claude/rules/libghostty.md`): the canvas host is an always-present child of `deckPane`'s `ZStack`, content gated inside; the `TerminalView` is never unmounted.
- Keys go only to what is visible: while the canvas shows, the hidden terminal never holds first responder.
- New public enum cases (`Command.sessionView`, `BuiltinAction` ×3, `InterfaceElement.canvasToggle`) can break exhaustive switches in the `agterm-linux` fork; `VisibleCover` gains no case (the canvas reuses `.focusedPane`), and the new `ControlActions` requirement gets a refusing default.
- Stage scope: Claude Code only. `SessionLauncher.hasCanvas` is true for `.claude` alone.
- UI copy is English, as all app chrome is (the spec's Ukrainian strings are examples): `waiting for the agent`, `paused 4 h 20 min`, `waiting for you`, `context compacted`, `the file is gone`, `no MCP`.
- Motion only where it carries information; every repeating animation stops under Reduce Motion; history renders still.
- Refusal texts, exact: `no adapter`, `invalid view mode`, `invalid canvas level`, `session.view takes --pane left or right`, `the agent canvas shows on the agent pane: <left|right>`, Linux `the agent canvas is not ported yet`.
- Gates run once, in Task 14: build, `scripts/test.sh`, `make test-app`, `make lint` (from `macos/`), plus `ctest` on Linux for the `linux/` edit. Every other run is targeted. A fresh worktree needs the six artifact symlinks (CLAUDE.md, Worktrees) before any `xcodebuild`.
- Commands, from the worktree root. CORE: `cd shared/ElisCore && swift test --filter <Suite>`. HOSTED: `cd macos && xcodegen generate && xcodebuild test -project Elis.xcodeproj -scheme ElisTests -destination 'platform=macOS' -derivedDataPath build/DerivedData -only-testing:ElisTests/<Class>`. UI: the same with `-scheme ElisUITests -only-testing:ElisUITests/<Class>/<method>`.
- View tasks 8–11 are not test-first: CLAUDE.md requires the owner to see the rendered control before its UI tests exist. They end with a compiling build; their hosted and UI tests are Task 13, after Task 12.
- Comments stay one line and state only a non-obvious constraint. Commit after each task; never push.

## Review Focus

1. **The transcript restarts under the canvas** (`/clear`, `/rewind`, a new Claude session in the same pane: a page with `reset`). Expected: every old block goes, the canvas rebuilds from the new file, nothing stale stays. Test: Task 7 `aResetPageReplacesEveryItem`.
2. **The canvas pane swaps, is promoted or closes.** Expected: the canvas follows its terminal through `session.swap` and promotion and is dropped when that terminal closes; it never lands on the other pane. Tests: Task 1 `theCanvasFollowsItsPaneThroughASwap`, `closingTheCanvasPaneDropsTheCanvas`.
3. **An old host** (no `turn` items, no `agentId`, no `durationMs`). Expected: the lead lane renders with turns cut at prompts, no rails, no durations, and the too-old line in the header. Test: Task 5 `itemsWithoutNewFieldsStillFormTurns`.
4. **Degenerate text**: empty, only markdown markers, one 200 KB line, a lone surrogate-heavy emoji run. Expected: a block never renders empty or taller than three lines collapsed. Test: Task 5 `aPreviewIsNeverEmptyAndNeverOverThreeLines`.
5. **A prompt answered elsewhere** (in the terminal, on the phone) between render and click. Expected: the click sends nothing and the block shows why; `PromptGate` reads the screen before every write. Test: Task 13 `testAStalePromptClickSendsNoKeys`.

---

## File Structure

ElisCore (`shared/ElisCore/Sources/ElisCore/`):
- Create `Canvas/SessionCanvas.swift` — `CanvasLevel`, `SessionCanvas`, `CanvasViewRequest`, `CanvasViewFailure`.
- Create `Session+View.swift` — derived pane, visible-layer predicates.
- Create `AppStore+View.swift` — `applyView`, `setCanvasLevel`, `settleCanvas`, `dropCanvasIfPaneGone`, `canvasNode`.
- Create `Canvas/BashAction.swift`, `Canvas/TestOutcome.swift`, `Canvas/CanvasText.swift`, `Canvas/CanvasModel.swift` (value types), `Canvas/CanvasBuilder.swift`, `Canvas/CanvasPrefixSums.swift`, `Canvas/CanvasLayout.swift`, `Canvas/CanvasFeed.swift`.
- Create `ControlDispatcher+View.swift`; `elisctlKit/Session+View.swift`.
- Modify `Session.swift` (one property), `Session+OverlayVisibility.swift`, `AppStore+Agent.swift`, `AppStore+Panes.swift`, `Snapshot.swift`, `AppStore+Snapshot.swift`, `RemoteWindowViewState.swift`, `ControlProtocol.swift`, `ControlProjection.swift`, `AppStore.swift` (projection call), `ControlDispatcher.swift`, `ControlActions.swift`, `ControlActionsDefaults.swift`, `PageSessionRefusal.swift`, `BuiltinAction.swift`, `PaletteCatalog.swift`, `ConfigPaths.swift`, `AppSettings.swift`, `elisctlKit/SocketClient.swift` (human tree), the `Session` command group registration.

App (`macos/Elis/`):
- Create `Views/Canvas/`: `PaneCanvasHost.swift` (deck child + zoom host), `PaneCanvasModel.swift` (`CanvasRegistry`, per-session view model), `PaneCanvasView.swift` (header, scroller, Now strip, orbit), `CanvasScrollView.swift` (`NSScrollView` + culling document), `CanvasBlockViews.swift`, `CanvasTextBlock.swift`, `CanvasPileView.swift`, `CanvasTurnStrip.swift`, `CanvasOverview.swift`, `CanvasRails.swift`, `CanvasNowStrip.swift`, `CanvasOrbit.swift`, `CanvasFileCards.swift`, `CanvasPromptBlock.swift`, `CanvasComposer.swift`, `CanvasPalette.swift`.
- Create `Control/ControlServer+View.swift`, `AppActions+Canvas.swift`.
- Modify `Views/WindowContentView+Detail.swift`, `+Zoom.swift`, `+Titlebar.swift`, `Views/HtmlOverlayRegistry.swift`, `Views/AssistantComposer.swift`, `Views/AssistantView.swift`, `Views/InterfaceElement+Icon.swift`, `AppActions.swift`, `AppActions+Palette.swift`, `elisApp+Menus.swift`, `SessionLaunchers.swift`, `Control/ControlServer.swift`, `Control/ControlServer+SessionTyping.swift`, `Control/ControlServer+SurfaceIO.swift`.

Elsewhere: `linux/src/core/commands.cpp`, `linux/tests/test_core.cpp`, `server/Tests/ElisServerTests/ServerCommandPolicyTests.swift`, docs (Task 14).

---

### Task 1: The mode in the store

**Files:**
- Create: `shared/ElisCore/Sources/ElisCore/Canvas/SessionCanvas.swift`, `Session+View.swift`, `AppStore+View.swift`
- Modify: `Session.swift` (one stored property after `agentPane`, line 58; `topmostSurface` and `focusTarget` at 936-953, moved with their doc comments into `Session+View.swift` so the file stays under 1000 lines), `Session+OverlayVisibility.swift` (`visibleCover`)
- Modify: `AppStore+Agent.swift` (`applyAgentSamples`, `applyRemoteAgent`), `AppStore+Panes.swift` (`promoteSplit`, the split teardown)
- Test: `shared/ElisCore/Tests/ElisCoreTests/AppStoreViewTests.swift`

**Interfaces:**
- Produces:

```swift
public enum CanvasLevel: String, Codable, Sendable, CaseIterable { case overview, turn, event }   // ordered: least to most detail
public struct SessionCanvas: Equatable, Sendable {
    public var pane: UUID            // pane identity, so it follows a swap or promotion like hudPaneIdentity
    public var level: CanvasLevel    // default .turn
    public var awaitingAgent: Bool   // true only on a restored value, until the first agent sample
}
public enum CanvasViewRequest: String, Sendable { case terminal, canvas, toggle }
public enum CanvasViewFailure: Equatable, Sendable {
    case unknownSession, noAdapter, notAgentPane(StatusPane), levelOnTerminal
    public var message: String   // "no such session", "no adapter", "the agent canvas shows on the agent pane: right", "session.view terminal takes no --level"
}
extension SessionLauncher { public var hasCanvas: Bool }             // self == .claude
extension Session {
    public var canvas: SessionCanvas?                                  // the ONE stored property, in Session.swift
    public var canvasPane: OverlayPane?                                // .left/.right by identity; nil when canvas is nil or its pane is gone
    public func paneCanvasVisible(_ pane: OverlayPane) -> Bool        // canvasPane == pane && content == .terminal
    public var canvasOwnsKeys: Bool                                    // !coverOverlayVisible && !scratchActive && focusedOverlayPane == nil && paneCanvasVisible(focusedPane)
    public var canvasAvailable: Bool                                   // runningAgent?.hasCanvas == true (observed; never reads agentPane)
}
extension AppStore {
    @discardableResult public func applyView(_ request: CanvasViewRequest, level: CanvasLevel?, pane: StatusPane?, forSession id: UUID) -> Result<SessionCanvas?, CanvasViewFailure>
    public func setCanvasLevel(_ level: CanvasLevel, forSession id: UUID)
    public func stepCanvasLevel(_ step: Int, forSession id: UUID)      // -1 toward overview, +1 toward event, clamped
    func settleCanvas(_ session: Session, agent: SessionLauncher?, pane: StatusPane?)
    func dropCanvasIfPaneGone(_ session: Session)
}
```

Rules the tests pin:
- `applyView`: `toggle` with a `level` means `canvas` at that level; `terminal` with a `level` fails `.levelOnTerminal`. `canvas`/`toggle`-on needs `runningAgent?.hasCanvas == true` and an `agentPane`, else `.noAdapter`; a given `pane` other than `agentPane` (scratch included) fails `.notAgentPane(agentPane)`. Turning on stores the agent pane's identity (`paneIdentity` for `.left`, `splitPaneIdentity` for `.right`), level `level ?? .turn`, `awaitingAgent` false. `terminal` on a terminal session answers success with nil. Every real change calls `scheduleTreeChanged()` and saves the layout as `splitRatio` does; a no-op emits nothing.
- `settleCanvas` runs at the top of `applyAgentSamples` (with the picked agent and pane) and of `applyRemoteAgent`, BEFORE their change guards: those guards return on nil→nil, which is exactly the "restored canvas, first sample finds no agent" case. No canvas: nothing. A canvas-capable agent sampled: `awaitingAgent = false` and `pane` moves to that agent pane's identity. No capable agent: clear the canvas (the observed exit and the first empty sample). One exception: `applyAgentSamples` settles nothing when `samples` has no entry for the canvas pane. `SessionAgentMonitor.sample` (`macos/Elis/SessionLaunchers.swift:108-116`) builds samples only for realized `GhosttySurfaceView` panes, so a restored pane still waiting for its surface yields an empty list, which is not a sample of it.
- `SessionAgentMonitor` skips rows with a `remoteHost`; those settle only through `applyRemoteAgent`. Read the presentation snapshot path that calls it: if a connect with no agent never calls it, call `settleCanvas(session, agent: nil, pane: nil)` where the snapshot is applied, or a restored remote canvas waits forever.
- `visibleCover` returns `.focusedPane` when `canvasOwnsKeys` (no new `VisibleCover` case). A pane overlay closing over the canvas leaves `visibleCover` at `.focusedPane`, so the deck's refocus (Task 8) is keyed on `canvasOwnsKeys` as well. `topmostSurface` and `focusTarget(wantSplit:)` return nil for a pane whose canvas is visible and has no pane overlay over it, exactly as they do under a page. `onScreenSurface` is unchanged (reads stay on the pane, the pane-overlay precedent).

- [ ] **Step 1: Write the failing tests** in `AppStoreViewTests` (swift-testing, `@MainActor`, the store fixture `AppStoreAgentTests` uses):

```swift
@Test func togglingOnStoresTheAgentPaneIdentityAtTurnLevel()        // #expect(session.canvas == SessionCanvas(pane: session.splitPaneIdentity!, level: .turn, awaitingAgent: false))
@Test func aSessionWithoutClaudeAnswersNoAdapter()                  // .failure(.noAdapter) for nil agent and for .antigravity
@Test func aPaneOtherThanTheAgentPaneIsRefusedByName()              // .failure(.notAgentPane(.right)).message == "the agent canvas shows on the agent pane: right"
@Test func toggleWithALevelShowsTheCanvasAtThatLevel()              // canvas on at .turn, toggle + .event -> still on, level .event
@Test func terminalWithALevelIsRefused()
@Test func aNoOpEmitsNoTreeChange()                                 // terminal on terminal; canvas at the same level
@Test func anObservedAgentExitReturnsToTheTerminal()                // sample claude, toggle on, sample none -> canvas == nil
@Test func aRestoredCanvasWaitsForTheFirstSample()                  // canvas(awaitingAgent: true), no sample yet -> still set
@Test func aRestoredCanvasClearsWhenTheFirstSampleFindsNoAgent()    // applyAgentSamples([left: nil]) with runningAgent already nil -> nil
@Test func aRestoredCanvasMovesToThePaneTheAgentIsSampledIn()
@Test func theCanvasFollowsItsPaneThroughASwap()                    // canvasPane .right -> swapPanes -> .left
@Test func promotionKeepsTheSurvivorsCanvas()
@Test func closingTheCanvasPaneDropsTheCanvas()                     // closeSplit on the canvas pane, and promoteSplit when the primary held it
@Test func theCanvasOwnsKeysOnlyWhenNothingCoversIt()               // false under scratch, session overlay, pane overlay; visibleCover == .focusedPane otherwise
@Test func theHiddenTerminalIsNeverAFocusTarget()                   // topmostSurface == nil, focusTarget(wantSplit:) == nil for the canvas pane; the sibling pane still resolves
@Test func aRemoteAgentFrameSettlesARestoredCanvas()                // applyRemoteAgent(nil) on an attached row clears it
@Test func aSampleWithoutTheCanvasPaneSettlesNothing()              // applyAgentSamples([]) and a sample of the other pane only -> the restored canvas stays, awaitingAgent stays true
```

- [ ] **Step 2: Run** CORE `--filter AppStoreViewTests`. Expected: FAIL (types missing).
- [ ] **Step 3: Implement** the types and members above. `dropCanvasIfPaneGone` is called from `promoteSplit` and from the split teardown path next to the `hudPaneIdentity` checks.
- [ ] **Step 4: Run** CORE `--filter 'AppStoreViewTests|AppStoreAgentTests|SessionTests'`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): session canvas view state with observed-exit self-clear`.

### Task 2: Persistence and remote windows

**Files:**
- Modify: `Snapshot.swift` (`SessionSnapshot`), `AppStore+Snapshot.swift:57,102-111`, `RemoteWindowViewState.swift`
- Test: `shared/ElisCore/Tests/ElisCoreTests/SessionCanvasPersistenceTests.swift` (new). An attached row saves through `AttachedSessionSnapshot.session`, a `SessionSnapshot`, so it needs no code of its own

**Interfaces:**
- Consumes: `SessionCanvas`, `CanvasLevel` (Task 1).
- Produces:

```swift
public struct CanvasSnapshot: Codable, Equatable, Sendable { public var pane: UUID; public var level: CanvasLevel }
// SessionSnapshot.canvas: CanvasSnapshot?  (decodeIfPresent with try?, like splitRatio; omitted when nil)
// RemoteWindowViewState.SessionView.canvas: CanvasSnapshot?  (in init, init(of:), isEmpty, apply(to:))
```

Restore sets `session.canvas = SessionCanvas(pane:, level:, awaitingAgent: true)` only when `pane` is one of the restored row's identities. `RemoteWindowViewState.SessionView.apply(to:)` does the same, so a swap on the server cannot move it. Inside `RemoteWindowViewState`, the name `SessionView` is the nested struct; never name a canvas type `SessionView`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func aCanvasRoundTripsThroughTheSessionSnapshot()             // level .event survives; restored value has awaitingAgent == true
@Test func aSnapshotWithoutCanvasDecodesAsTerminal()                // old JSON -> canvas == nil
@Test func aCanvasForAPaneTheRowNoLongerHasIsIgnored()
@Test func aRemoteWindowKeepsTheCanvasByPaneIdentity()              // SessionView(of:) then apply(to:) after the row's panes swapped -> canvasPane follows the identity
@Test func anEmptyRemoteViewStaysEmptyWithoutACanvas()              // isEmpty unchanged for a terminal row
```

- [ ] **Step 2: Run** CORE `--filter SessionCanvasPersistenceTests`. Expected: FAIL.
- [ ] **Step 3: Implement** the snapshot field, capture and restore.
- [ ] **Step 4: Run** the same filter. Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): persist the canvas view with the session and the remote window`.

### Task 3: `session.view` end to end

**Files:**
- Modify: `ControlProtocol.swift` (`Command.sessionView = "session.view"` after `sessionLead`; `ControlArgs.level: String?`; `ControlResult.level: String?`), `ControlDispatcher.swift:36` (surface-command group), `ControlActions.swift`, `ControlActionsDefaults.swift`, `PageSessionRefusal.swift` (`refused` set), `ControlProjection.swift` + `AppStore.swift:450`, `elisctlKit/SocketClient.swift` (~line 601), the `Session` subcommand list
- Create: `ControlDispatcher+View.swift`, `elisctlKit/Session+View.swift`, `macos/Elis/Control/ControlServer+View.swift`
- Modify: `macos/Elis/Control/ControlServer.swift:730` (fallback switch list), `linux/src/core/commands.cpp:36`, `linux/tests/test_core.cpp`, `server/Tests/ElisServerTests/ServerCommandPolicyTests.swift:33`
- Test: `ControlDispatcherTests.swift`, `MockControlActions.swift`, `elisctlKitTests/CommandsTests.swift`, `AppStoreTreeProjectionTests`, `macos/ElisTests/ControlServerPaneViewTests.swift` (new)

**Interfaces:**
- Consumes: `AppStore.applyView` (Task 1).
- Produces:

```swift
// ControlActions (default refuses "session.view is not supported by this host")
func setSessionView(_ target: String?, window: String?, mode: CanvasViewRequest, level: CanvasLevel?, pane: StatusPane?, paneID: String?) -> ControlResponse
public struct ControlCanvasNode: Codable, Equatable, Sendable { public let pane: String; public let level: String; public let zoom: Double? }   // ControlSessionNode.canvas, omitted on a terminal session
extension AppStore { func canvasNode(_ session: Session) -> ControlCanvasNode? }
```

Wire contract:
- Request: `target`, `args.mode` (`terminal|canvas|toggle`, default `toggle`), `args.level`, `args.pane`, `args.paneID`, `args.window`.
- Dispatcher order of refusals: `invalid view mode` → `invalid canvas level` → pane parse through `parseSurfacePane` (its own `invalid pane:` text) → `.scratch` answers `session.view takes --pane left or right`. Then `actions.setSessionView`.
- App action (`ControlServer+View.swift`): resolve the session; a `paneID` resolves against the row's live identities before `pane` (the `session.restore` rule; unknown token: `unknown pane id: <token>`); call `applyView`. Answer `result.id`, `result.pane` (`left|right`, the canvas's or the agent's pane), `result.text` (`canvas` or `terminal`), `result.level` (omitted for `terminal`).
- Routing: `.sessionView` is in none of `attachedRoute`'s `forwarded`, `RemoteOperation.structuralCommands`, `localOnlyCommands`, `waitsOnNetwork`; it runs on the viewing Mac for every row kind. `PageSessionRefusal` refuses it. `HtmlBridge` fills the page's session for it like any `session.` command; confirm in its test table.
- Server: add `.sessionView` to `refusedByDesign["Mac view state of a server window"]`; `ServerCommandPolicy.served` is unchanged.
- Linux: `{"session.view", "the agent canvas is not ported yet"}` in `unsupportedReason`'s `absent` list, and the same name in `test_core.cpp`'s absent list.
- CLI: `elisctl session view [terminal|canvas|toggle] [--level overview|turn|event] [--pane P] [--pane-id TOKEN] [--target] [--window]`; `validate()` reuses `validatePaneArgument`. Human tree: ` (canvas left)` after the session name.
- Event: `tree.changed` only, from `applyView`; no `EventFormatter` entry.
- `canvas.zoom` mirrors `htmlOverlays[].zoom`: the app-wide `HtmlZoom` factor, omitted at 1 (Task 10 owns the stepping).

- [ ] **Step 1: Write the failing tests**

```swift
// ControlDispatcherTests
@Test func sessionViewDefaultsToToggleAndRoutesItsArguments()       // calls == [.sessionView(target: "s", window: "w", mode: .toggle, level: nil, pane: nil, paneID: nil), .sessionView(…, mode: .canvas, level: .event, pane: .right, paneID: "tok")]
@Test func sessionViewRejectsAnUnknownMode()                        // error == "invalid view mode", actions.calls.isEmpty
@Test func sessionViewRejectsAnUnknownLevel()                       // "invalid canvas level"
@Test func sessionViewRejectsTheScratchPane()                       // "session.view takes --pane left or right"
// CommandsTests
@Test func sessionViewCarriesModeLevelAndPane()                     // request(["session","view","canvas","--level","overview","--pane","right","--target","s1"]) == ControlRequest(cmd: .sessionView, target: "s1", args: ControlArgs(mode: "canvas", level: "overview", pane: "right"))
@Test func sessionViewDefaultsToAToggleOfTheActiveSession()
// projection
@Test func aCanvasSessionProjectsItsPaneAndLevel()                  // node.canvas == ControlCanvasNode(pane: "right", level: "turn", zoom: nil)
@Test func aTerminalSessionOmitsTheCanvasKey()                      // encoded JSON has no "canvas"
@Test func theHumanTreeTagsACanvasSession()                         // line contains " (canvas left)"
// ControlDispatcherTests, beside the other PageSessionRefusal cases
@Test func sessionViewIsRefusedOnAPageSession()
// hosted ControlServerPaneViewTests (XCTest, the ControlServerPaneLeadTests fixture)
func testViewCanvasAnswersPaneTextAndLevel()                        // ok, result.text == "canvas", result.level == "turn", result.pane == "left"
func testViewOnAShellAnswersNoAdapter()
func testViewNamingTheOtherPaneIsRefused()                          // "the agent canvas shows on the agent pane: left"
func testAToggleEmitsOneTreeChanged()
func testViewRunsLocallyOnAnAttachedRow()                           // remoteRoute(request) == nil
```

- [ ] **Step 2: Run** CORE `--filter 'ControlDispatcherTests|CommandsTests|AppStoreTreeProjectionTests'`, `cd server && swift test --filter ServerCommandPolicyTests`, HOSTED `-only-testing:ElisTests/ControlServerPaneViewTests`. Expected: FAIL.
- [ ] **Step 3: Implement** protocol, dispatcher, actions default, mock case `sessionView(target:window:mode:level:pane:paneID:)`, app action, projection, CLI, human tree, Linux and server lists.
- [ ] **Step 4: Run** the three commands of Step 2. Expected: PASS. The `ctest` run for `linux/` happens in Task 14 on Linux; record that it is pending.
- [ ] **Step 5: Commit** `feat(control): session.view toggles the agent canvas`.

### Task 4: `BashAction` and `TestOutcome`

**Files:**
- Create: `Canvas/BashAction.swift`, `Canvas/TestOutcome.swift`
- Test: `BashActionTests.swift`, `TestOutcomeTests.swift`

**Interfaces:**
- Produces:

```swift
public enum BashAction: String, Sendable, CaseIterable { case test, build, lint, gitWrite, gitRead, search, run, other
    public static func classify(_ command: String) -> BashAction }
public struct TestOutcome: Equatable, Sendable { public var passed: Int?; public var failed: Int?
    public var ok: Bool; public var label: String                    // "412 ok", "3 fail", or "ok"/"fail" from the exit code
    public static func parse(output: String?, exitCode: Int?) -> TestOutcome? }   // nil when neither says anything
```

`classify` splits the command on `&&`, `||`, `;` and `|`, drops leading `VAR=value` words, `cd DIR`, `time`, `sudo`, `env`, and classifies each segment by its program and, for multiplexers, its first subcommand; arguments are never scanned for words. The command's class is the first of `test, build, lint, gitWrite, run, gitRead, search, other` that any segment has.

| Class | Programs |
| --- | --- |
| test | `swift test`, `xcodebuild … test`, `*/test.sh`, `*/test-app.sh`, `make test`, `make test-app`, `ctest`, `flutter test`, `pytest`, `npm test`, `npm run test`, `go test`, `cargo test`, `npx jest`, `npx vitest` |
| build | `swift build`, `xcodebuild` (no `test`), `xcodegen`, `make` (other targets), `cmake`, `zig build`, `flutter build`, `cargo build`, `npm run build`, `*/build.sh`, `*/setup.sh` |
| lint | `swiftlint`, `make lint`, `flutter analyze`, `shellcheck`, `eslint`, `dart format`, `swift-format` |
| gitWrite | `git add|commit|push|merge|rebase|checkout|switch|stash|reset|tag|cherry-pick|revert|restore|rm|mv`, `git worktree add|remove`, `gh pr create|merge|close|comment`, `gh release create` |
| gitRead | every other `git` and `gh` |
| search | `grep`, `rg`, `ag`, `fd`, `find`, `ls`, `cat`, `head`, `tail`, `wc`, `sed -n`, `awk`, `jq`, `tree`, `stat`, `which` |
| run | a path program (`./x`, `/abs/x`), `open`, `node`, `python`, `python3`, `sh`, `bash`, `zsh`, `flutter run`, `npm start`, `elisctl`, `curl` |

`TestOutcome.parse` reads the LAST match in the output of, in order: XCTest `Executed N tests?, with M failures?`; swift-testing `Test run with N tests? (passed|failed)` with `with M issues?`; flutter `+N( ~S)?( -M)?: (All tests passed|Some tests failed)`; ctest `M tests? failed out of N`; Qt `Totals: N passed, M failed`. No match: `exitCode` 0 gives `ok`, non-zero `fail`, nil gives nil.

- [ ] **Step 1: Write the failing tests**

```swift
@Test(arguments: [("swift test --filter Foo", BashAction.test), ("cd macos && make lint", .lint), ("FOO=1 xcodebuild -scheme Elis build", .build),
                  ("git status && git commit -m 'run the test'", .gitWrite), ("grep -rn test src | head", .search), ("git log --oneline", .gitRead),
                  ("./scripts/run.sh", .run), ("echo build test lint", .other), ("", .other)])
func classifiesByProgramNeverByArgumentWords(_ command: String, _ expected: BashAction)
@Test func xctestSummaryGivesCounts()            // "Executed 412 tests, with 0 failures" -> passed 412, failed 0, label "412 ok"
@Test func swiftTestingFailureGivesIssues()      // "Test run with 30 tests failed after 1.2 seconds with 3 issues." -> label "3 fail"
@Test func flutterSummaryGivesBothCounts()       // "+40 -2: Some tests failed." -> passed 40, failed 2, label "2 fail"
@Test func ctestSummaryGivesFailedOutOfTotal()   // "92% tests passed, 3 tests failed out of 38" -> passed 35, failed 3
@Test func qtTotalsGiveCounts()                  // "Totals: 12 passed, 1 failed, 0 skipped" -> label "1 fail"
@Test func theLastSummaryWins()                  // two XCTest lines -> the second
@Test func withoutASummaryTheExitCodeDecides()   // (nil, 0) -> "ok"; ("noise", 1) -> "fail"; (nil, nil) -> nil
```

- [ ] **Step 2: Run** CORE `--filter 'BashActionTests|TestOutcomeTests'`. Expected: FAIL.
- [ ] **Step 3: Implement** both files.
- [ ] **Step 4: Run** the same filter. Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): classify Bash calls and parse test summaries for the canvas`.

### Task 5: `CanvasBuilder`: items to turns, blocks, piles, rails, seams

**Files:**
- Create: `Canvas/CanvasModel.swift`, `Canvas/CanvasBuilder.swift`, `Canvas/CanvasText.swift`
- Test: `CanvasBuilderTests.swift`, `CanvasTextTests.swift`

**Interfaces:**
- Consumes: `ControlTranscriptItem`, `ControlTranscriptPending`, `ControlTranscriptMeta` with the data plan's fields; `BashAction`, `TestOutcome`, `PathFinder`.
- Produces:

```swift
public enum CanvasChipClass: String, Sendable { case test, build, lint, gitWrite, gitRead, search, run, other, read, edit, mcp, agent, workflow, skill, web }
public enum CanvasDenial: String, Sendable { case auto, rule, hook, user }
public struct CanvasChip: Equatable, Sendable, Identifiable { public var id: String /* item uuid */; public var cls: CanvasChipClass; public var name: String
    public var durationMs: Int?; public var failed: Bool; public var denial: CanvasDenial?; public var background: Bool; public var running: Bool
    public var outcome: TestOutcome?; public var server: String? /* mcp__SERVER__x */ }
public enum CanvasBlockKind: Equatable, Sendable { case prompt, reply, pile, edit, agent, workflow, question, permission, badge, message, taskEnd, recap, compactBand, error, command }
public struct CanvasBlock: Equatable, Sendable, Identifiable { public var id: String; public var kind: CanvasBlockKind; public var turn: Int; public var lane: CanvasLane
    public var at: Int; public var time: Date?; public var text: String?; public var chips: [CanvasChip]; public var thinkingMs: Int?
    public var paths: [String]; public var morePaths: Int; public var itemIDs: [String]; public var sender: String?; public var color: String? }
public enum CanvasLane: Hashable, Sendable { case lead, agent(String) }
public enum CanvasTurnEnd: String, Sendable { case done, failed, waiting, running }
public struct CanvasTurn: Equatable, Sendable, Identifiable { public var id: Int /* 1-based */; public var start: Date?; public var durationMs: Int?
    public var end: CanvasTurnEnd; public var added: Int; public var removed: Int; public var errors: Int; public var denials: [CanvasDenial: Int]
    public var pr: String?; public var sequence: [CanvasRun]; public var prompt: String; public var blocks: Range<Int> }
public struct CanvasRun: Equatable, Sendable { public var cls: CanvasChipClass; public var count: Int; public var failed: Bool }
public struct CanvasRailMark: Equatable, Sendable { public enum Kind: Sendable { case testOk, testFail, error, denial, message }; public var kind: Kind; public var time: Date }
public struct CanvasRail: Equatable, Sendable, Identifiable { public var id: String /* agentId */; public var name: String; public var color: String?
    public var start: Date?; public var end: Date?; public var state: String /* running|done|failed */; public var marks: [CanvasRailMark]; public var column: Int }
public struct CanvasSeam: Equatable, Sendable { public var afterBlock: Int; public var gapMs: Int }
public struct CanvasServer: Equatable, Sendable, Identifiable { public var id: String; public var calls: Int; public var errors: Int; public var medianMs: Int?; public var inFlight: Int }
public struct CanvasNow: Equatable, Sendable { public var turn: Int?; public var turnStart: Date?; public var running: CanvasChip?; public var agents: Int; public var background: [CanvasChip]; public var waiting: Bool }
public struct CanvasModel: Equatable, Sendable { public var blocks: [CanvasBlock]; public var turns: [CanvasTurn]; public var rails: [CanvasRail]; public var seams: [CanvasSeam]
    public var servers: [CanvasServer]; public var now: CanvasNow; public var costUSD: Double? /* meta.cost?.totalCostUSD */ }
public enum CanvasBuilder { public static func build(items: [ControlTranscriptItem], pending: [ControlTranscriptPending], meta: ControlTranscriptMeta?,
                                                     agentItems: [String: [ControlTranscriptItem]] = [:], screenPrompt: Bool = false) -> CanvasModel }
public enum CanvasText { public static let shortLimit = 160
    public static func preview(_ text: String) -> (text: String, clamped: Bool) }
```

Rules (each pinned by a test below):
- A `user` item starts a turn; items before the first prompt form turn 0, shown without a strip. A `turn` item sets its turn's `durationMs`; without one the duration is last item time − first, and nil while the turn is the last and runs.
- Pile: any run of 2+ consecutive `tool` items in one lane, excluding Agent/Task, Workflow, AskUserQuestion, Skill, Enter/ExitWorktree and Edit/Write. One tool alone is a pile of one chip. `thinking` adds `thinkingMs` to the NEXT block and is never a block.
- Chip class: Bash through `BashAction.classify(item.command ?? "")`, upgraded to `.test` when `TestOutcome.parse` finds a summary in a `run`, `build` or `other` call; `mcp__SERVER__tool` → `.mcp` with `server`; Read/Grep/Glob → `.read`/`.search`; WebFetch/WebSearch → `.web`. `failed` from `isError`, never when `denial` is set. A chip's `denial` is `.hook` when `decisionSource == "hook"`, else from the item's `denial`: `automode-blocked` and `automode-unavailable` → `.auto`, `permission-rule` → `.rule`, `user-rejected` and `interrupted` → `.user`; an unknown value → `.rule`. `background` chips run until a `message` task item names their `taskId`, else a TaskStop.
- Turn end: `waiting` when `pending` is non-empty or `screenPrompt`; `running` for the last turn with a running call or agent; `failed` when its last item is an `error`; else `done`. `added`/`removed` count `+`/`-` lines of Edit/Write `patch` hunks. `pr` is set when `meta.pr.prNumber` first appears in or after that turn (`PR #50`).
- `sequence` is the run-length list of chip classes in order, a run marked `failed` when any member failed.
- Seam: a gap over 10 minutes (600 000 ms) between consecutive lead items.
- Rails: one per Agent/Task tool item with an `agentId` (`meta.agents` lists only running agents and the three latest finished, so it only refines name, colour and state), `start` the item's `time`, `end` its `doneTime` or its task notification. A Workflow tool item with a `runId` gives one rail per step agent the same way. `column` is the lowest column free at `start` (a column frees at its rail's `end`). Marks come from that agent's task/message items in the lead file and, when `agentItems[id]` is loaded, its own test/error/denial items.
- Paths: `PathFinder.paths` over the block's text and its tools' `args`, `file` and `command`; a pile dedupes; at most 6 (`paths`), the rest counted in `morePaths`. Order is first appearance; the view moves missing files last (Task 9).
- `CanvasText.preview`: text of ≤ 160 characters on one line returns whole, `clamped` false. Otherwise the first three non-blank lines, each stripped of leading `#`, `>`, list markers, and of `*`, `_`, backticks and fence lines, each cut to 240 characters, `clamped` true. An input whose stripped lines are all empty returns the first 160 characters of the raw text; an empty input returns `""` and the builder makes no block for it.

- [ ] **Step 1: Write the failing tests** (fixtures are item arrays built inline by a `item(kind:…)` helper):

```swift
@Test func aPromptStartsATurnAndATurnItemGivesItsDuration()
@Test func twoToolsInARowFormOnePileAndAnAgentCallBreaksIt()
@Test func thinkingBecomesATickOnTheNextBlock()
@Test func bashChipsTakeTheirActionClassAndTestOutcome()            // command "swift test", output "Executed 412 tests, with 0 failures" -> cls .test, outcome.label "412 ok"
@Test func aDenialIsNotAnError()                                     // denial "hook" -> chip.denial == .hook, failed == false; turn.errors == 0, turn.denials == [.hook: 1]
@Test func aBackgroundCallRunsUntilItsTaskNotification()
@Test func theTurnStripCountsEditedLinesErrorsAndRuns()             // added 65, removed 17, errors 11, sequence [(.build,2,false),(.test,2,false),(.gitWrite,1,false),(.search,2,false),(.run,1,false)]
@Test func anOpenQuestionMakesTheTurnWait()                         // pending non-empty -> .waiting; screenPrompt alone -> .waiting
@Test func anIdleGapOverTenMinutesBecomesASeam()                    // 4 h 20 min gap -> seams == [CanvasSeam(afterBlock: n, gapMs: 15_600_000)]
@Test func railsReuseFreedColumns()                                 // agents A(0-10), B(5-20), C(12-30) -> columns 0, 1, 0
@Test func mcpCallsFoldIntoServersWithMedianLatency()
@Test func aBlockKeepsSixPathsAndCountsTheRest()
@Test func itemsWithoutNewFieldsStillFormTurns()                    // Review Focus 3: no durationMs/turn/agentId -> turns cut at prompts, rails == [], durations nil
@Test func upsertedItemsRebuildToTheSameModel()                     // build(a) == build(a with one tool re-sent with its result, in place)
// CanvasTextTests
@Test func shortTextShowsWhole()
@Test func longTextShowsItsFirstThreeLinesWithoutMarkdownMarkers()  // "# Title\n\n- **one**\n- two\n- three\n- four" -> ("Title\none\ntwo", true)
@Test func aPreviewIsNeverEmptyAndNeverOverThreeLines()             // Review Focus 4: "```\n```\n***", a 200 000-character line, "👨‍👩‍👧‍👦" × 500
```

- [ ] **Step 2: Run** CORE `--filter 'CanvasBuilderTests|CanvasTextTests'`. Expected: FAIL.
- [ ] **Step 3: Implement** the model types, `CanvasBuilder.build` (one pass over items sorted by `at`, per-lane state) and `CanvasText`.
- [ ] **Step 4: Run** the same filter. Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): build the canvas model from transcript items`.

### Task 6: `CanvasLayout` and the 5 000-item benchmark

**Files:**
- Create: `Canvas/CanvasPrefixSums.swift`, `Canvas/CanvasLayout.swift`
- Test: `CanvasLayoutTests.swift`, `CanvasLayoutBenchmarkTests.swift`

**Interfaces:**
- Consumes: `CanvasModel`, `CanvasLevel`.
- Produces:

```swift
public struct CanvasRect: Equatable, Sendable { public var x, y, width, height: Double; public func intersects(_ other: CanvasRect) -> Bool }
public struct CanvasMetrics: Sendable { public var leadWidth = 320.0; public var eventWidth = 600.0; public var agentWidth = 230.0; public var gap = 10.0
    public var railWidth = 14.0; public var railGap = 6.0; public var orbitWidth = 110.0; public var stripHeight = 24.0; public var seamHeight = 22.0
    public var bandHeight = 30.0; public var overviewRow = 28.0; public var lineHeight = 16.0; public var blockPadding = 14.0; public var chipCap = 40; public var scale = 1.0
    public static func chipWidth(durationMs: Int?) -> Double      // clamp(14, 12 + 7·log10(ms/100 + 1), 46); 14 for nil
    public static func tickWidth(durationMs: Int) -> Double       // clamp(3, 14·log10(ms/100 + 1), 60)
    public func estimatedHeight(_ block: CanvasBlock, level: CanvasLevel, expanded: Bool) -> Double }
public struct CanvasPrefixSums: Sendable { public init(_ values: [Double]); public mutating func set(_ index: Int, _ value: Double)
    public func sum(upTo index: Int) -> Double; public func index(atOffset offset: Double) -> Int; public var total: Double }   // Fenwick tree, O(log n)
public enum CanvasElement: Hashable, Sendable { case block(String), strip(Int), seam(Int), rail(String), overviewRow(Int) }
public struct CanvasLayout: Sendable {
    public init(model: CanvasModel, level: CanvasLevel, width: Double, expanded: Set<String>, lanes: [String], metrics: CanvasMetrics = .init())
    public var contentSize: (width: Double, height: Double) { get }
    public func frame(of element: CanvasElement) -> CanvasRect?
    public func elements(in rect: CanvasRect, margin: Double) -> [CanvasElement]
    public mutating func setMeasuredHeight(_ height: Double, of blockID: String)   // moves everything below in its lane
    public func y(ofTurn id: Int) -> Double?
    public func turn(atY y: Double) -> Int? }
```

Geometry: a lane is a vertical stack with `gap` between elements; the lead lane sits at x 0, expanded agent lanes (`lanes`, by `agentId`) follow at `agentWidth` each, rails take `railWidth + railGap` per column after them. A turn strip spans the full width at its turn's first block. At `.overview` every turn is one `overviewRow` and blocks are not laid out. At `.event` the lead lane is `eventWidth` and every block is expanded. A rail's y range is the y of the lead block nearest its `start` to that nearest its `end`. `elements(in:margin:)` finds each lane's range with `index(atOffset:)`, never by scanning.

Benchmark fixture: `CanvasFixtures.synthetic(items: 5000)` in the test target makes 40 turns of prompts, replies, tools (30% Bash, 10% MCP, 10% Edit) and 85 agents. Ceilings are for a pathological slowdown on a slow runner (`.claude/rules/tests.md`), not targets: build + layout ≤ 1.0 s; 1 000 `setMeasuredHeight` + `elements(in:)` pairs ≤ 0.5 s. The test prints the measured values.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func prefixSumsFindTheIndexAtAnOffsetAndUpdateInPlace()       // [10, 20, 30]: index(atOffset: 15) == 1; set(0, 40) -> sum(upTo: 3) == 90
@Test func blocksOfOneLaneNeverOverlap()
@Test func theChipWidthGrowsWithTheLogOfTheDuration()               // chipWidth(nil) == 14, chipWidth(100) ≈ 14.11, chipWidth(60_000) ≈ 31.45, chipWidth(3_600_000) ≈ 43.89, chipWidth(Int.max) == 46
@Test func onlyElementsInTheRectPlusMarginAreReturned()             // 1 000 blocks, rect of 800 pt -> fewer than 60 elements, all intersecting the grown rect
@Test func aMeasuredHeightMovesEverythingBelowIt()                  // y of block n+1 grows by the delta; y of block n-1 unchanged
@Test func overviewHasOneRowPerTurnAndSeams()                       // 38 turns + 1 seam -> contentSize.height == 38 * 28 + 22
@Test func theTurnUnderAPointSurvivesALevelChange()                 // y(ofTurn: turn(atY: p)) defined at every level
@Test func aRailSpansItsAgentsLifetime()
@Test func anEmptyModelHasAZeroContentSize()
// CanvasLayoutBenchmarkTests
@Test func fiveThousandItemsBuildAndLayOutUnderTheCeiling()         // ContinuousClock().measure { build + CanvasLayout(...) } <= .seconds(1)
@Test func aThousandScrollStepsStayUnderTheCeiling()                // <= .milliseconds(500)
```

- [ ] **Step 2: Run** CORE `--filter 'CanvasLayoutTests|CanvasLayoutBenchmarkTests'`. Expected: FAIL.
- [ ] **Step 3: Implement** `CanvasPrefixSums` and `CanvasLayout`.
- [ ] **Step 4: Run** the same filter. Expected: PASS; copy the printed benchmark values into the commit message. If a ceiling fails, fix the layout (no scan in `elements(in:)`), never the ceiling.
- [ ] **Step 5: Commit** `feat(core): canvas layout with prefix sums and a 5 000-item benchmark`.

### Task 7: `CanvasFeed`

**Files:**
- Create: `Canvas/CanvasFeed.swift`
- Test: `CanvasFeedTests.swift`

**Interfaces:**
- Consumes: `ControlRequest`/`ControlResponse`, `Command.sessionTranscript`, `ControlArgs.detailed`, `ControlArgs.agent`.
- Produces:

```swift
public struct CanvasFeedState: Equatable, Sendable {
    public private(set) var items: [ControlTranscriptItem]      // sorted by `at`, unique by uuid
    public private(set) var pending: [ControlTranscriptPending]; public private(set) var meta: ControlTranscriptMeta?
    public private(set) var held: String?; public private(set) var next: Int?; public private(set) var start: Int?
    public private(set) var notice: String?                      // "the Elis on HOST is too old for session.transcript", or the last read error
    public private(set) var revision: Int                        // bumps only when items, pending or meta changed
    public mutating func apply(_ response: ControlResponse, earlier: Bool = false)
    public func request(session: String, paneID: String?, earlier: Bool) -> ControlRequest }
@MainActor @Observable public final class CanvasFeed {
    public typealias Perform = @MainActor (ControlRequest) async -> ControlResponse
    public init(session: UUID, paneID: UUID?, remote: Bool, perform: @escaping Perform, sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) })
    public private(set) var state: CanvasFeedState; public private(set) var agentItems: [String: [ControlTranscriptItem]]
    public func start(); public func stop()                      // start is idempotent; stop cancels the loop
    public func loadAgent(_ agentId: String) async
    public static func interval(remote: Bool, unchangedPolls: Int) -> Duration }
```

Behavior: the loop sends a tail page, then pages `before` until `start == 0` or 20 000 items, then polls `after: next` with `held`. Every request sets `args.detailed = true`; `loadAgent` adds `args.agent`. `apply` upserts by `uuid` (replace in place, insert by `at`), replaces everything on `reset`, and keeps `items` on an error while setting `notice`; a later ok page clears it. `interval`: 700 ms local, 2 s remote; after 10 unchanged polls the interval doubles, capped at 4× the base; any change resets it. The view starts the feed when the canvas comes on screen and stops it when it leaves (Task 8), so an off-screen canvas polls nothing.

- [ ] **Step 1: Write the failing tests** (a scripted `perform` returning queued responses; `sleep` returns at once and records its argument):

```swift
@Test func aReSentToolItemReplacesItsEarlierCopy()                  // two pages with uuid "t1" -> items.count == 1, the second's output kept
@Test func aResetPageReplacesEveryItem()                            // Review Focus 1
@Test func itemsStaySortedByOffsetAcrossBackwardPages()
@Test func anUnchangedPageDoesNotBumpTheRevision()
@Test func aTooOldHostSetsTheNoticeAndKeepsPolling()
@Test func aReadErrorKeepsTheItems()
@Test func theFollowingRequestCarriesAfterHeldAndDetailed()        // args.after == "1200", args.transcript == held, args.detailed == true
@Test func theIntervalBacksOffAfterTenUnchangedPolls()              // interval(remote: false, unchangedPolls: 9) == .milliseconds(700); 10 -> 1400; 30 -> 2800; remote base 2 s
@Test func stopEndsTheLoop()                                        // after stop(), perform is not called again
@Test func loadAgentPagesTheAgentsOwnFile()                         // request.args.agent == "abc"; agentItems["abc"] filled
```

- [ ] **Step 2: Run** CORE `--filter CanvasFeedTests`. Expected: FAIL.
- [ ] **Step 3: Implement** `CanvasFeedState` and `CanvasFeed`.
- [ ] **Step 4: Run** the same filter. Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): canvas feed polls and upserts the transcript`.

### Task 8: Deck mount, focus, actions seam, titlebar, menu, keymap

**Files:**
- Create: `macos/Elis/Views/Canvas/PaneCanvasHost.swift`, `PaneCanvasModel.swift`, `PaneCanvasView.swift` (header + empty state only in this task), `CanvasPalette.swift`, `macos/Elis/AppActions+Canvas.swift`
- Modify: `Views/WindowContentView+Detail.swift:188` (refocus key) and `:247-290` (`deckPane`), `Views/WindowContentView+Zoom.swift:63-97` and `:141-160` (zoom focus and `zoomedSessionTerminal`), `Control/ControlServer+View.swift` (call `canvasViewChanged` after a successful `applyView`), `Views/WindowContentView+Titlebar.swift:143-177`, `Views/HtmlOverlayRegistry.swift:136-149`, `AppActions.swift:895-930`, `AppActions+Palette.swift`, `elisApp+Menus.swift` (View menu, next to Scratch at ~404), `Control/ControlServer+SurfaceIO.swift:538-553`, `Views/InterfaceElement+Icon.swift`
- Modify (ElisCore): `AppSettings.swift` (`InterfaceElement`), `BuiltinAction.swift`, `PaletteCatalog.swift`, `ConfigPaths.swift` (keymap template comment)
- Test: `InterfaceElementTests`/`AppSettingsTests`, `BuiltinActionTests`, `PaletteCatalogTests` (CORE, test-first for the host-free parts only)

**Interfaces:**
- Consumes: Tasks 1, 3, 7.
- Produces:

```swift
// ElisCore
InterfaceElement.canvasToggle            // raw "canvasToggle", title bar, shown by default, displayName "Agent canvas", symbolName "rectangle.3.group"
BuiltinAction.toggleCanvas = "toggle_canvas"          // default ⌃⌘C
BuiltinAction.canvasLevelUp = "canvas_level_up"       // toward overview, default ⌃⌘↑
BuiltinAction.canvasLevelDown = "canvas_level_down"   // toward event, default ⌃⌘↓
PaletteCommand.toggleCanvas, .canvasLevelUp, .canvasLevelDown   // titles "Toggle Agent Canvas", "Canvas: Less Detail", "Canvas: More Detail"
PaletteContext.canvasAvailable: Bool, .canvasShown: Bool        // new fields, init defaults false; toggle enabled when canvasAvailable || canvasShown, the level rows when canvasShown
// App
@MainActor @Observable final class PaneCanvasModel { let sessionID: UUID; let feed: CanvasFeed; var model: CanvasModel; var layout: CanvasLayout
    var expanded: Set<String>; var lanes: [String]; var pins: [String]; var scrollY: Double; var replay: CanvasReplay?
    func appeared(); func disappeared() }                        // start/stop the feed by host count
@MainActor final class CanvasRegistry { static let shared: CanvasRegistry
    var perform: CanvasFeed.Perform                              // ControlServer sets it to its own dispatch, as HtmlOverlayRegistry.dispatch
    func model(for session: Session) -> PaneCanvasModel; func release(session: UUID)
    @discardableResult func focus(_ session: Session) -> Bool }  // posts .elisFocusCanvasComposer; false when no host is in a window
extension Notification.Name { static let elisFocusCanvasComposer: Notification.Name }
extension AppActions { func toggleCanvas(); func stepCanvasLevel(_ step: Int); func canvasViewChanged(_ session: Session) }
struct PaneCanvasHost: View { let session: Session; let pane: OverlayPane; let shown: Bool; let visible: Bool }
```

Decisions:
- `deckPane`: `let canvased = session.paneCanvasVisible(pane)`. The `TerminalView` gets `isActive: … && !canvased`, `deckVisible: … && !canvased`, `onScreen: … && !canvased` and `PaneOverlayCover(covered: covered || canvased)`. `PaneCanvasHost(session:pane:shown: canvased && !covered, visible: gates.visible)` is inserted between the terminal branch and `PaneLeadCover`, outside the `if`, always present; its body is a `ZStack` that builds `PaneCanvasView` only while `canvased` and applies `.opacity(shown ? 1 : 0).allowsHitTesting(shown && visible)`. Resulting z-order: terminal < canvas < `PaneLeadCover` < `paneOverlayPanel`.
- Zoom: the zoom host keeps hosting the `TerminalView` for `.primary`/`.split` (the surface must stay mounted somewhere). For a pane whose canvas is visible it passes `isActive: false`, `deckVisible: false`, adds `PaneOverlayCover(covered: true)` and puts `PaneCanvasView` in an `.overlay` under the `PaneLeadCover` overlay, over the same `PaneCanvasModel` from `CanvasRegistry`; the deck host renders nothing while `!deckHostsSurface`. `focusZoomedSessionSurface` calls `CanvasRegistry.shared.focus(session)` instead of focusing the surface for such a pane. The dashboard is untouched and keeps the terminal cell.
- Refocus key: next to `.onChange(of: session.visibleCover)` add `.onChange(of: session.canvasOwnsKeys)` with the same guard and body, so a pane overlay or scratch closing over the canvas hands the keyboard to the composer.
- `canvasViewChanged`: when the session is selected in its window and that window is key, call `HtmlOverlayRegistry.shared.refocus(session)`; an unselected or background session only changes state; this is what takes first responder off the terminal on toggle-on and returns it on toggle-off. The titlebar button, menu item, palette row, keymap action and `ControlServer.setSessionView` all end in `store.applyView` + `canvasViewChanged`.
- `HtmlOverlayRegistry.focusCover(of:)`: after the page branch, `if session.canvasOwnsKeys { CanvasRegistry.shared.focus(session); return true }`. `focusActiveSession` and `refocus` inherit it. Every other focus site reads `topmostSurface`/`focusTarget`, which Task 1 made nil under the canvas; check each still compiles to a no-op and none force-unwraps: `elisApp+Surfaces.swift:175-247`, `WorkspaceSidebar.swift:869-878`, `AskDialogView.swift:694`, `AppActions.swift:930`, `elisApp.swift:258` (`suppressAutoFocus` also true when the scratch opens over a canvas).
- Search: `AppActions.searchTarget` returns nil and `session.search` (open or navigate) answers `the agent canvas covers this pane` while `canvasOwnsKeys`; a search bar on a hidden terminal is an artifact. `session.text`, `session.type` and `session.copy` keep addressing the pane, as under a pane overlay.
- Titlebar: `titlebarGroupCounts` flags gain `shows(.canvasToggle)` in group b, after `overlayToggle` (`flags[1] + flags[2] + flags[3] + flags[4]`, group c indices shift by one); `titlebarTrailingActions` adds `canvasToggleButton` after `overlayToggleButton`. The button is `ChromeButtonStyle(foreground: chromeText, isOn: session.canvas != nil)`, `.disabled(!(store.activeSession?.canvasAvailable ?? false))`, tooltip `helpHint(isOn ? "Show terminal" : "Show agent canvas", .toggleCanvas)`, accessibility id `titlebar-canvas-toggle`. It never hides by state.
- Chords: before pinning ⌃⌘C/⌃⌘↑/⌃⌘↓, check `BuiltinAction.defaultChord`, `.claude/rules/keymap.md` and libghostty's default binds at `GHOSTTY_REV` (`src/config/Config.zig`); a taken chord ships keyless (`nil`) and the docs say so.
- Header in this task: session title, the level segmented control (`Overview | Turn | Event`, accessibility id `canvas-level`), the feed notice line, and the empty state `waiting for the agent` while `canvas.awaitingAgent` or the feed has no items.
- `CanvasPalette` maps block and chip classes to colours from the app's status and tint palette (`GhosttyApp.statusColor`, `Color.appAccent`, `GhosttyApp.terminalPalette` slots), one table for light and dark.

- [ ] **Step 1: Write the failing CORE tests**: `canvasToggleIsATitleBarElementShownByDefault` (`!InterfaceElement.canvasToggle.hiddenByDefault`, section `.titleBar`, `AppSettings().isInterfaceElementHidden(.canvasToggle) == false`), `theCanvasActionsParseFromTheirKeymapNames` (`BuiltinAction(rawValue: "toggle_canvas") == .toggleCanvas`, both level names), `theCanvasPaletteRowsMapToTheirActions`, `theCanvasRowsAreDisabledWithoutAClaudeAgent`.
- [ ] **Step 2: Run** CORE `--filter 'AppSettingsTests|BuiltinActionTests|PaletteCatalogTests'`. Expected: FAIL.
- [ ] **Step 3: Implement** the ElisCore cases, then the app wiring above.
- [ ] **Step 4: Run** the CORE filter (PASS), then `cd macos && xcodegen generate && xcodebuild build -project Elis.xcodeproj -scheme Elis -configuration Debug -derivedDataPath build/DerivedData`. Expected: BUILD SUCCEEDED.
- [ ] **Step 5: Commit** `feat(mac): mount the agent canvas in the deck with its titlebar button and actions`.

### Task 9: Scroller, culling and the turn-level blocks

**Files:**
- Create: `Views/Canvas/CanvasScrollView.swift`, `CanvasBlockViews.swift`, `CanvasTextBlock.swift`, `CanvasPileView.swift`, `CanvasTurnStrip.swift`, `CanvasFileCards.swift`
- Modify: `Views/Canvas/PaneCanvasView.swift`, `PaneCanvasModel.swift`

**Interfaces:**
- Consumes: `CanvasLayout.elements(in:margin:)`, `setMeasuredHeight`, `CanvasModel`, `CanvasText.preview`, `AssistantMarkdown`, `AssistantChip`, `ImageProbe.loadDetached`/`probe`, `LinkOpener`, `session.file` through `CanvasRegistry.perform`.
- Produces:

```swift
struct CanvasScrollView: NSViewRepresentable { let model: PaneCanvasModel }           // NSScrollView, flipped CanvasDocumentView
final class CanvasDocumentView: NSView { var mounted: [CanvasElement: NSView] { get }  // read by the culling test
    func reconcile(visible: CGRect) }                                                  // mounts/unmounts NSHostingView per element; margin 600 pt
extension PaneCanvasModel { func toggleExpanded(_ blockID: String); func scroll(toBlock id: String); func preview(for path: String) async -> CanvasFilePreview }
enum CanvasFilePreview { case image(NSImage, bytes: Int), text(String, patch: [ControlTranscriptHunk]?), missing }
```

Decisions:
- The document view's frame is `layout.contentSize`; `reconcile` runs on `boundsDidChange` and on every model revision, reuses a hosting view whose element is still visible, and removes the rest. A hosting view reports its fitted height back through `setMeasuredHeight` once per block and width; the document then re-frames only that lane.
- Text block: `CanvasText.preview` output at the body size, `lineLimit(3)` with a trailing ellipsis; a click on a clamped block toggles `expanded` and renders `AssistantMarkdown(text:)`; a second click collapses. Selection inside an expanded block must not collapse it: the click handler is on the header row and the clamped text, never on the markdown body.
- Pile: chips in order, each `CanvasMetrics.chipWidth` wide, at most `chipCap` (40) then `+N`; count and the first three tool names; a click expands to one row per call (name, argument, mark, duration). A failed chip has a red ring; a denied chip a dashed lock-coloured outline with 🔒, `user` denials in white; a background chip a ◷ corner while it runs.
- Turn strip: `27 ▶  20.11 15:33  1 h 38 min  ◆ done  +65 −17  ✗ 11  🔒 1 hook  🔒 5 auto  PR #50  ⚙⚙✓✓⇡⌕⌕▶…`; absent parts are omitted, never zero-filled; `⏳ waiting for you` replaces the end sign for `.waiting`. Glyphs per class: test ✓/✗, build ⚙, lint ≋, gitWrite ⇡, gitRead ⎇, search ⌕, run ▶, other ›.
- Other kinds per the spec's Blocks table: agent and workflow blocks (phases and steps from `meta.workflows`), skill/worktree badge, message block with the sender's colour, `taskEnd` (`◆ completed` / `■ failed`), dimmed recap, full-width `⇊ context compacted` band, red error block, `/name args` badge.
- File cards: at most 6 per block, real files first, `+N` for the rest. A card sends `ControlRequest(cmd: .sessionFile, …)` with `args.path` and `args.paneID` through `CanvasRegistry.perform` and reads `result.file`; the host applies its caps (`SessionFile.textCap`, `.imageCap`), and `fileRoute` serves remote rows. Images decode off the main actor (`ImageProbe.probe` + a detached task) to a 148×104 px thumbnail; text shows the first 14 lines at 4 pt, the call's `patch` when it has one. A refusal or a missing file is a one-line `∅ name` chip whose click shows the path and `the file is gone`. A card click on a local row opens the existing page through the closures `elisApp.swift:163-178` installs: `LinkOpener.shared.image(url, sessionID, done)`, `.markdown(url, sessionID, nil, done)` or `.text(link, done)`, chosen by `LinkPolicy`'s extension sets. On a row with a `remoteHost` the path names a file on the far host, so the click takes the forwarded-click path a ⌘-click in a remote pane takes (`LinkOpener.shared.forward`, `ControlServer+RemoteLinkClick.swift`, `AppStore.linkClickRequest`); where that path refuses, its own refusal panel shows. A local open is never used for a remote row. A pasted image without a path is a chip with its byte size.
- Previews are cached in `PaneCanvasModel` by path and file size, 64 entries.

- [ ] **Step 1: Implement** `CanvasScrollView` and `CanvasDocumentView` with reconcile and measured heights.
- [ ] **Step 2: Implement** the block views, text clamp/expand, pile, turn strip and file cards.
- [ ] **Step 3: Run** `xcodebuild build` (Task 8 Step 4 command). Expected: BUILD SUCCEEDED.
- [ ] **Step 4: Commit** `feat(mac): canvas scroller with culled blocks, piles, turn strips and file cards`.

### Task 10: Levels, rails, Now strip, MCP orbit, pins, motion, replay, text scale

**Files:**
- Create: `Views/Canvas/CanvasOverview.swift`, `CanvasRails.swift`, `CanvasNowStrip.swift`, `CanvasOrbit.swift`
- Modify: `PaneCanvasView.swift`, `PaneCanvasModel.swift`, `CanvasScrollView.swift`, `AppActions.swift:903` (`resizeFont`), `Control/ControlServer+SurfaceIO.swift:80` (`font.*` under a canvas)

**Interfaces:**
- Consumes: `CanvasLayout`, `CanvasModel.rails/servers/now`, `CanvasFeed.loadAgent`, `AppStore.setCanvasLevel`, `StatusGlyph`, `SettingsModel.stepHtmlOverlayZoom`.
- Produces: `struct CanvasReplay { var from: Int; var speed: Int /* 1, 3, 10 */; var clock: Date }`; `PaneCanvasModel.setLevel(_:anchor:)`, `.pin(_:)`, `.startReplay(turn:speed:)`, `.stopReplay()`.

Decisions:
- Level switch: the header control, `MagnifyGesture` on the scroller (scale < 0.8 one level up, > 1.25 one level down, once per gesture) and the two keymap actions all call `store.setCanvasLevel`; the view reads `session.canvas?.level`. On a change, `turn(atY:)` under the pointer (or the viewport centre for a key or control change) is kept at the same viewport offset through `y(ofTurn:)`.
- Overview: one `Canvas` drawing per visible row: the strip, the prompt's first line, and a 200 pt agent gantt (3 pt bars, failed with a red end, running bars fading). Seams read `paused 4 h 20 min`. A row click sets level `.turn` anchored on that turn.
- Rails: drawn in one SwiftUI `Canvas` over the document, 14 pt wide; marks are 4 pt ticks (test ok green, test fail red, error red dot, denial 🔒, message blue dot); the end cap is ◆ done, ✕ failed, a fading circle while running. A click adds the `agentId` to `lanes` and calls `feed.loadAgent`; ⊟ in the lane header removes it. Messages are marks, never wires.
- Now strip: pinned at the bottom, 30 pt: current turn and elapsed, the running call and elapsed, working agents, background jobs (a failed one keeps ✗ until the next turn), `⏳ waiting for you`. Status line: the strip shows the agent's own statusline rows, the grid text of `ClaudeScreen.statusRows` joined into one compact line, verbatim (that is where the owner's limits, model and context live), plus the `ClaudeScreen.limit` banner while the screen shows it. Both come from the last `PaneScreenSource` read of Task 11 and disappear when that read has none. Elis has no structured limits source, so the strip computes no meter, percentage or countdown of its own. Elapsed values tick from a `TimelineView(.periodic(from:by: 1))` that is paused while the host is not `visible`.
- MCP orbit: a 110 pt column at the trailing edge, one planet per `CanvasServer`, diameter `18 + 26 * calls / maxCalls`. A satellite orbits while `inFlight > 0`. Live only: a call flies to its planet and back in `clamp(0.25 s, durationMs, 1.8 s)`, an error ends in a red flare. Hover shows count, errors and median latency. No MCP servers: the column shows `no MCP`. At overview and in history: counts only, no flights.
- Motion: a block that arrives while the feed is live fades in over 0.3 s; blocks present at first load or loaded backward do not animate. Every repeating animation (running pulse, satellite, fading cap, `waiting` fade) reads `@Environment(\.accessibilityReduceMotion)` and renders its still state when it is true; flights become an instant count change.
- Replay: ▶ on a strip starts `CanvasReplay` from that turn; the model shows only items with `time <= clock`, the clock advances at 1×, 3× or 10× from a `TimelineView(.animation)`, the Now strip follows the replay clock, and the header shows a speed control and ■. Under Reduce Motion replay steps one turn per second without flights.
- Pins: a pin button on block hover adds the block id to `pins`; the header shelf shows each pin as a one-line capsule; a click scrolls to the block. Pins are view state for the session's lifetime, not persisted.
- Text scale: `AppActions.resizeFont` steps `settingsModel.stepHtmlOverlayZoom(action)` when `store.activeSession?.canvasOwnsKeys == true` and first responder is not a `GhosttySurfaceView`; `font.inc|dec|reset --pane` on a pane whose canvas is visible does the same (the `htmlHidesTerminal` branch). `CanvasMetrics.scale` reads that factor and `canvas.zoom` reports it.

- [ ] **Step 1: Implement** the level switch with the anchor rule, the overview and the event level.
- [ ] **Step 2: Implement** rails with expand/collapse and the Now strip.
- [ ] **Step 3: Implement** the MCP orbit, arrival motion, Reduce Motion gates, replay and pins.
- [ ] **Step 4: Implement** the ⌘+/− and `font.*` routing.
- [ ] **Step 5: Run** `xcodebuild build`. Expected: BUILD SUCCEEDED.
- [ ] **Step 6: Commit** `feat(mac): canvas levels, rails, Now strip, MCP orbit, replay and text scale`.

### Task 11: Composer, questions and permission prompts

**Files:**
- Create: `Views/Canvas/CanvasComposer.swift`, `CanvasPromptBlock.swift`, `CanvasScreenSource.swift`; `shared/ElisCore/Sources/ElisCore/Canvas/PromptLedger.swift` with `Tests/ElisCoreTests/PromptLedgerTests.swift` (host-free, test-first)
- Modify: `Views/AssistantComposer.swift` (driver seam), `Views/AssistantView.swift:341-355` (pass the assistant driver), `SessionLaunchers.swift:6` (`SessionTyping`), `Control/ControlServer+SessionTyping.swift`, `Ghostty/GhosttySurfaceView+IO.swift` (`sendKey`), `PaneCanvasModel.swift`
- Test: `macos/ElisTests/AssistantComposerTests.swift` stays green (HOSTED `-only-testing:ElisTests/AssistantComposerTests`)

**Interfaces:**
- Consumes: `ScreenGrid`, `ZmxClient.styledScreen(name:)` and its remote route, `ClaudeScreen.read`, `PromptDialog.read`, `PromptMatch.match`/`.anchored`, `PromptAnswer`, `PromptKeys.steps`/`.needsSecondTap`/`.discussRow`, `PromptWrite`, `PromptKey`, `PromptGate`, `PromptCardChecks.proven` (prompt-port plan); `ControlServer.paneSource`, `injectText(_:into:store:select:pane:)`.
- Produces:

```swift
struct AssistantComposerDriver {                                   // the one seam; no fork of the text view
    var placeholder: String; var identifier: String                // assistant: the existing placeholder, "assistant-composer"; canvas: "Message Claude…", "canvas-composer"
    var focusName: Notification.Name; var focusObject: AnyObject   // assistant: .elisFocusAssistantComposer, store; canvas: .elisFocusCanvasComposer, session
    var mayFocus: @MainActor () -> Bool
    var directory: @MainActor () -> AssistantDirectory?            // nil turns tags and @ completion off
    var send: @MainActor (String) async -> Bool }                  // true clears the field
// AssistantComposer(driver:store:state:), AssistantComposerTextView(driver:store:state:); AssistantComposerDriver.assistant(model:store:) keeps today's behavior
protocol SessionTyping { …
    func write(_ write: PromptWrite, into sessionID: UUID, pane: StatusPane, store: AppStore) async -> Bool
    func inputRefusal(for sessionID: UUID, pane: StatusPane, store: AppStore) -> String? }
extension GhosttySurfaceView { @discardableResult func sendKey(_ key: PromptKey) -> Bool }   // one press+release key event: escape 53, tab 48, enter 36, arrowUp 126, arrowDown 125, arrowRight 124
@MainActor protocol CanvasScreenSource { func grid(session: Session, pane: StatusPane) async -> ScreenGrid? }
struct PaneScreenSource: CanvasScreenSource                         // coloured grid for a zmx pane, else ScreenGrid(text:) of the viewport
enum CanvasPrompt: Equatable { case none, readOnly(ControlTranscriptPending?, PromptDialog?), card(PromptMatch) }
extension PaneCanvasModel { var inputRefusal: String? { get }; var prompt: CanvasPrompt { get }; var limit: String? { get }; var statusLine: String? { get }
    func send(prompt text: String) async -> Bool; func answer(_ answer: PromptAnswer) async -> PromptGateResult }
// ElisCore: prompt_ledger.dart's PromptLedger as a value type (no haptics, no listeners)
public struct PromptLedger: Sendable, Equatable {
    public static let closedText = "Closed on the computer"
    public init()
    public mutating func shown(_ id: String); public mutating func answered(_ id: String); public mutating func stopped(_ id: String)
    public func suppressed(_ id: String) -> Bool                     // stopped by the user
    public func spent(_ id: String) -> Bool                          // answered here, or shown and then the input box came back
    public func mark(_ toolID: String, blocked: Bool) -> String?     // closedText for a shown call whose dialog left the screen unanswered
    public mutating func read(_ grid: ScreenGrid, pending: [ControlTranscriptPending], blocked: Bool)   // _onGrid
    public mutating func feed(pending: [ControlTranscriptPending], switched: Bool, blocked: Bool) }    // _onFeed
```

Decisions:
- `write`: `.text(t)` is `injectText(t, into:store:select: false, pane:)`. `.key(k)` is `surface.sendKey(k)` when `paneSource` is `.surface` and `client.type(name:bytes: Array(k.xterm.utf8))` when it is `.daemon`. `.paste(t)` is libghostty's bracketed paste (`ghostty_surface_text`) on a surface and `ESC[200~ t ESC[201~` bytes through the daemon. `inject(text:)` is never used for a key: it sends text through `ghostty_surface_key`'s `.text` field, which cannot carry Escape or an arrow.
- `inputRefusal` returns the reason when `paneSource` is `.remote` (`ControlServer.remotePaneRefusal`) or `.refused(reason)`; the composer and every prompt button are then disabled with that line under them.
- Composer: `AssistantComposer` with the canvas driver at the end of the lead lane; `send` types `text + "\n"` into the canvas pane and returns `response.ok`. A refused send keeps the text.
- Screen source (`PaneScreenSource`): a local pane with a daemon (`surface.zmxSessionName` and `zmxClient`) reads `zmxClient.styledScreen(name:)`; an attached or server row reads the same through the prompt-port plan's remote route, with the daemon `liveSource` names for that pane; both give a coloured `ScreenGrid`. A pane without a daemon, a zmx without `--vt` and a failed read fall back to `ScreenGrid(text:)` of the viewport (the read `session.text --pane` uses), whose `colours` is false. Reads run off the main actor, at every feed poll while `pending` is non-empty or the last grid held a dialog, and inside `PromptGate`.
- `PromptLedger` is ported line for line from `mobile/lib/chat/prompt_ledger.dart`: `read` clears `stopped` and moves `shown` into `spent` when `ClaudeScreen.read(grid).bottomStack`; a shown pending call whose dialog is not anchored on two consecutive grids and was not answered here becomes marked; `feed` clears everything when `switched` (the feed saw `reset` or a new `held` id) and otherwise keeps only ids still pending; `blocked` clears the marks. A blank grid changes nothing.
- `PaneCanvasModel.prompt` follows `promptCardBuilder`: with a coloured grid, `PromptMatch.match(PromptDialog.read(grid), pending: pending.filter { !ledger.spent($0.id) })`; a match that is not `ledger.suppressed` is `.card(match)` and is recorded with `ledger.shown`. Everything else with a pending call or a dialog on screen is `.readOnly`; nothing of either is `.none`.
  - `.card(match)`: the buttons follow the rules the prompt-port plan lists under `PromptKeys` (from `prompt_cards.dart`), read with `PromptCardChecks.proven`: permission and plan get one button per numbered row, primary `Yes`; a row with `needsSecondTap` and every unproven case (single-choice Other, persistent-rule rows, preview notes, WebFetch) is one `answer in the terminal` entry; notes rows for Bash; ask gets one button per option of the shown question, `Chat about this` when `discussRow` exists, and Cancel. A click builds a `PromptAnswer`, calls `PromptKeys.steps` and runs them with `PromptGate(timeout: remote ? .seconds(5) : .seconds(2))`, `read:` the screen source, `write:` `SessionTyping.write`, `pasteSafe: { !$0.contains("\n") }`. An ok result calls `ledger.answered`; another result shows its `reason` under the block and calls `ledger.stopped`. `PromptGate` reads the screen before every write, which is what makes a stale click send nothing (Review Focus 5).
  - `.readOnly`: the question and options as text (from `pending.input` when present, else the dialog), the line `answer in the terminal`, and a `Show terminal` button that calls `store.applyView(.terminal, …)`. No key is offered. A call with `ledger.mark` shows `Closed on the computer` instead.
- `turn.end == .waiting` and the Now strip's `waiting` pass `screenPrompt: prompt != .none` into `CanvasBuilder.build`. `limit` is `ClaudeScreen.read(grid).limit` of the last grid, and `statusLine` its `statusRows` as `grid.text(row)`, joined with ` · `, nil when empty.
- The model takes its `CanvasScreenSource` by injection, so hosted tests feed it grids from the shared vectors.

- [ ] **Step 1: Write the failing `PromptLedgerTests`** (grids from `ScreenVectors`, as the prompt-port tests load them):

```swift
@Test func aShownCallIsSpentOnceTheInputBoxComesBack()       // shown("t1"); read(idle grid) -> spent("t1")
@Test func anAnsweredCallNeverAnchorsAgain()                  // answered("t1") -> spent("t1") while it is still pending
@Test func aDialogGoneForTwoGridsMarksTheCallClosed()         // shown, two reads of another dialog -> mark("t1", blocked: false) == "Closed on the computer"; one read -> nil
@Test func anAnsweredCallIsNeverMarked()
@Test func aStoppedCallIsSuppressedUntilTheInputBoxReturns()
@Test func aTranscriptSwitchClearsEverything()                // feed(pending: [], switched: true, …)
@Test func aCallNoLongerPendingIsForgotten()
@Test func aBlankGridChangesNothing()
@Test func blockedClearsTheMarks()
```

- [ ] **Step 2: Run** CORE `--filter PromptLedgerTests` (FAIL), implement `PromptLedger`, run again (PASS).
- [ ] **Step 3: Refactor** `AssistantComposerTextView` onto `AssistantComposerDriver`; run HOSTED `-only-testing:ElisTests/AssistantComposerTests`. Expected: PASS with no test edits beyond the initializer.
- [ ] **Step 4: Implement** `sendKey`, `SessionTyping.write`, `inputRefusal`, `PaneScreenSource`, the canvas composer and the prompt block with its states.
- [ ] **Step 5: Run** `xcodebuild build`. Expected: BUILD SUCCEEDED.
- [ ] **Step 6: Commit** `feat(mac): canvas composer and prompt blocks type into the agent pane`.

### Task 12: Show the owner (orchestrator only)

No subagent runs this task. CLAUDE.md: “Show me” means a separate interactive Debug instance.

- [ ] **Step 1:** Stop any earlier isolated instance of this DerivedData by its PID (SIGTERM). Build Debug (Task 8 Step 4 command).
- [ ] **Step 2:** `mkdir -p /tmp/elis-canvas/config`; copy `keymap.conf`, `ghostty.conf` and `restore-denylist.conf` from `~/.config/elis` when they exist.
- [ ] **Step 3:** Launch with every inherited `CLAUDE*`, `ELIS_*` and `GHOSTTY_*` variable named in `env -u …`, then `open -n --env ELIS_STATE_DIR=/tmp/elis-canvas macos/build/DerivedData/Build/Products/Debug/Elis.app` (no `-g`). Verify with `ps eww -p <pid>`; if `/tmp/elis-canvas/elis.sock` is absent after 10 s, activate the instance once, then relaunch.
- [ ] **Step 4:** In its first pane send `cd ~/IdeaProjects/elis && claude` (never a bare `claude`), through the Debug binary: `macos/build/DerivedData/Build/Products/Debug/Elis.app/Contents/MacOS/elisctl session type --socket /tmp/elis-canvas/elis.sock …`. Announce each action before taking it.
- [ ] **Step 5:** Tell the owner how to reach it: the titlebar Canvas button, ⌃⌘C, `elisctl session view --socket /tmp/elis-canvas/elis.sock`; the three levels, a pile, a text expand, a rail, the composer. Leave it running and do not touch it.
- [ ] **Step 6:** Record the owner's corrections as edits to Tasks 9–11's decisions and apply them before Task 13. After the owner is done: SIGTERM the PID, check `lsappinfo list | grep -A4 elis.debug`, report a lingering Dock tile.

### Task 13: View tests

**Files:**
- Create: `macos/ElisTests/PaneCanvasCullingTests.swift`, `PaneCanvasFocusTests.swift`, `PaneCanvasPromptTests.swift`, `macos/ElisUITests/ControlCanvasUITests.swift`
- Read first: `.claude/rules/tests.md`, `.claude/rules/ui-tests.md`

**Interfaces:**
- Consumes: `CanvasDocumentView.mounted`, `CanvasRegistry`, `ControlServer.setSessionView`, accessibility ids `titlebar-canvas-toggle`, `canvas-level`, `canvas-composer`.

- [ ] **Step 1: Write the hosted tests** (XCTest, a window-hosted fixture as `ControlServerOverlayVisibilityTests` builds; the feed's `perform` is a scripted closure, never a socket):

```swift
// PaneCanvasCullingTests
func testOnlyBlocksNearTheVisibleRectAreMounted()                   // 2 000 blocks, 600 pt viewport at offset 40 000 -> mounted.count < 80, every mounted frame intersects the viewport grown by 600
func testScrollingReusesAndRemovesHostingViews()                    // after a 10 000 pt jump no mounted element lies outside the grown rect
func testAMeasuredHeightKeepsLaterBlocksBelow()
// PaneCanvasFocusTests
func testTheHiddenTerminalLosesFirstResponderWhenTheCanvasShows()   // window.firstResponder is not the pane's GhosttySurfaceView
func testFocusReturnsToTheTerminalWhenTheCanvasHides()
func testAScratchOverTheCanvasTakesFocusAndGivesItBackToTheCanvas() // close the scratch -> first responder is the canvas composer, never the hidden surface
func testAPaneOverlayDrawsAboveTheCanvasAndTheLeadCoverBelowIt()    // z-order by subview index / hit test
func testAPaneOverlayClosingOverTheCanvasFocusesTheComposer()       // visibleCover stays .focusedPane; first responder ends on canvas-composer
func testAnUnselectedSessionsCanvasTakesNoFocus()
func testSearchIsRefusedWhileTheCanvasCoversThePane()               // "the agent canvas covers this pane"
func testZoomHostsTheCanvasOfACanvasPane()                          // the surface view stays in a window; first responder is the composer, not the surface
func testTheDashboardCellKeepsTheTerminal()
func testCommandPlusScalesTheCanvasNotTheHiddenTerminal()           // HtmlZoom factor changed, surface font size unchanged; tree canvas.zoom reports it
// PaneCanvasPromptTests (the model gets a fake CanvasScreenSource fed with grids from the shared prompt vectors, and a recording SessionTyping)
func testATextOnlyScreenShowsTheReadOnlyBlockAndNoButtons()         // ScreenGrid(text:) -> prompt is .readOnly; no option button; "answer in the terminal" and "Show terminal" shown
func testAPaneWithoutADaemonFallsBackToTheTextGrid()                // PaneScreenSource on a non-zmx surface -> grid.colours == false
func testAMatchedPromptOffersThePhonesButtons()                     // styled vector grid + its pending call -> button labels equal the vector's option labels
func testAnUnprovenCaseIsAnsweredInTheTerminal()                    // a WebFetch permission grid and a single-choice Other step -> no button for them
func testAnAnsweredCallDoesNotComeBackWhileThePendingListLags()     // answer ok, same pending + idle grid -> prompt == .none
func testTheLimitBannerShowsOnlyWhileTheScreenHasIt()               // limit vector grid -> model.limit non-nil; idle grid -> nil
func testAnOptionClickWritesThePhonesKeys()                         // recorded writes == the vector's expected writes for that answer
func testAStalePromptClickSendsNoKeys()                             // Review Focus 5: the source returns the idle grid at click time -> outcome == .mismatch, no write recorded
func testARefusedPaneDisablesTheComposerWithItsReason()             // inputRefusal == ControlServer.remotePaneRefusal
func testAKeyGoesAsAKeyEventNeverAsInjectedText()                   // write(.key(.escape)) calls sendKey on a surface and types [0x1B] on a daemon pane
```

- [ ] **Step 2: Run** HOSTED with the three classes. Expected: PASS; fix the view, not the assertion, when one fails.
- [ ] **Step 3: Write the UI tests** in `ControlCanvasUITests` (isolated launch per `ui-tests.md`). The agent is detected from the foreground process's argv (`SessionLauncher.agent(group:)`), so the test writes an executable script named `claude` that sleeps into a temp directory, types its absolute path into the pane, and waits (bounded, 6 s: the monitor samples every 2 s) for `tree` to report `agent == "claude"`:

```swift
func testTheTitlebarButtonTogglesTheCanvasAndTheTreeReadsItBack()   // click titlebar-canvas-toggle -> tree session node canvas == {pane: "left", level: "turn"}; click again -> key absent
func testTheButtonIsVisibleAndDisabledWithoutAnAgent()              // exists, isEnabled == false, in a plain shell session
```

- [ ] **Step 4: Run** UI `-only-testing:ElisUITests/ControlCanvasUITests/<method>` for each. Expected: PASS. Then `lsappinfo list | grep -A4 elis.debug` and handle leaked test processes per CLAUDE.md.
- [ ] **Step 5: Commit** `test(mac): canvas culling, focus, prompts and the titlebar toggle`.

**Amendment (round 3, 2026-12-02).** Levels are `overview` and `detail` (default `detail`), so every `"turn"` above
reads `"detail"`. The canvas now opens by itself when Claude starts (`docs/superpowers/specs/2026-12-02-agent-canvas-owner-round-3-design.md`
decision 4): the UI test's fake `claude` makes the tree report `canvas` with no click; a click on
`titlebar-canvas-toggle` then shows the terminal and holds it (`canvas` absent) while the agent runs; a second click
shows the canvas again; ending the fake `claude` drops `canvas`. Reuse the existing hosted
`CanvasPromptModelTests` for prompt-model cases rather than a second file where they fit. Add hosted tests:
- `testAutoOpenMovesFocusToTheComposerAndAgentEndReturnsItToTheTerminal` (focus follows auto-open and auto-close on
  the selected session; an unselected session's auto-open takes no focus).
- `testASentPromptShowsALocalBlockUntilItsTranscriptItemArrives` (scripted feed: send -> `sending` block at the lead
  tail; a page with `meta.queued` holding the text -> `queued`; the prompt item -> block gone).
- `testTheSlashMenuFiltersAndCompletes` (`/co` in the composer lists matching `commands`; Tab completes; Esc closes).
- `testACollapsedPileExpandsOnClick` (pile row label and mark; click -> one row per call).
- `testComposerTypingClearsACompletedStatusOfItsPane` and `testAnOSCNotificationIsSuppressedWhileTheCanvasOwnsTheKeys`
  (Task 6 of round 3: `elisApp.paneInput`, `CanvasRegistry.keysFocused`).
Also run the existing `ControlServerPaneViewTests` and `CanvasPromptModelTests` once.

### Task 14: Docs, skill, parity, gates

**Files:**
- Modify: `.claude/rules/control-api.md` (catalog list: `.view` after `.lead`; a new `## Agent canvas` section; the visible-layer site list at ~line 945; the `canvas.zoom` and viewer-local notes), `.claude/rules/libghostty.md` (the canvas as a deck child, its gates), `.claude/rules/menu-actions.md`, `.claude/rules/keymap.md`, `.claude/rules/settings.md` (one line each), `ARCHITECTURE.md` (the `Canvas/` modules)
- Modify: `site/docs.html` (user section `#agent-canvas`, linked from the contents), `site/commands.html#session` (`session view`), `site/index.html` (major-feature line), `site/llms.txt` if it lists features
- Modify: `plugins/elis/skills/elis/SKILL.md` (a `description` trigger “switch a session between terminal and agent canvas” and a pointer), `reference.md` (`session view`, `canvas` read-back), `examples.md`, `linux.md` (Not supported), `PARITY.md` (Mac only)
- Create: `docs/screenshots/agent-canvas-*.png` and their `cwebp -q 82` copies in `site/assets/` (orchestrator, from the Task 12 instance, staged per the Website rules: real Claude Code on Elis, two or three statuses at most)

Content the docs must state: the toggle and its three surfaces; the three levels and `--level`; `canvas: {pane, level, zoom?}`; the refusals verbatim; that the view is viewer-local and never forwarded, so an agent in a remote pane running `elisctl session view` reaches its origin (accepted gap, owner 2026-11-30) and elis-server refuses it; that ⌘+/− scale the canvas text; that search is refused under the canvas; Claude Code only. Mechanism (poll intervals, prefix sums, registries) goes in `.claude/rules` and `ARCHITECTURE.md`, never the guide. No surface states a command count.

- [ ] **Step 1: Write** the rules, `ARCHITECTURE.md`, site, skill, `PARITY.md` and `linux.md` edits. If `site/style.css` changes, bump `?v=` on every page.
- [ ] **Step 2: Run the gates once**, from `macos/`: `make build`, `scripts/test.sh`, `make test-app`, `make lint`. Expected: all pass, zero lint findings. On Linux (or report as pending for the owner's Linux host): `cmake --build build && ctest --test-dir build`.
- [ ] **Step 3: Check** `lsappinfo list | grep -A4 elis.debug`; no `swift test` left holding `macos/ElisMac/.build`.
- [ ] **Step 4: Commit** `docs: agent canvas guide, command reference, skill and parity`.
- [ ] **Step 5: Request review**: `cross-model-review` on the branch diff; verify each finding against the code before acting.

**Amendment (round 3, 2026-12-02).** The docs follow `docs/superpowers/specs/2026-12-02-agent-canvas-owner-round-3-design.md`:
two levels, Overview and Detail (`--level overview|detail`; `turn` and `event` accepted as `detail`), not three; the
canvas opens by itself when Claude starts and drops when it ends, a manual switch to the terminal holds for that run,
no setting; the composer's slash menu (typed as keys; a command that opens a panel switches to the terminal); a sent
prompt shows at once as `sending`, `queued` while Claude works, `failed` after 30 s with a dismiss; tool groups fold
into one row as on the phone; typing, sending and answering in the canvas clear the pane's status and badge as
terminal keys do, and a canvas with the keys suppresses that pane's notification banners. `PARITY.md` lists these as
Mac only. `docs/ci-flakes.md` gains the load flakes seen on this branch, each passing alone:
`PromptGateTests.aPanelDrawnAfterAnEmptyDraftFrameIsSeen` plus any of `CIProbeTests`,
`AppStoreProgressTests.terminalProgressExpiresWithoutUpdates`, `PhoneLinkPresenterPagesTests`, `PhoneLinkPtyTests` not
already listed. Screenshots are deferred: this shell cannot capture windows (TCC); leave the docs without new images
and say so in the report. The two `ControlCanvasUITests` and the Linux `ctest` are owner-run; report them as pending.

---

## Decisions and limits

- Prompt buttons work only on zmx-backed (Live) panes whose zmx has `screen --vt` (prompt-port plan). libghostty gives text without cell styles, so a pane outside Live sessions, a daemon started by an older zmx and every unproven dialog shape get the read-only block.
- The Now strip shows the agent's own statusline rows and limit banner as text; Elis has no structured usage-limit source.
- A multi-line paste step is refused (`pasteSafe`), the conservative rule until the phone's paste check is ported.
- The stored value is `SessionCanvas?` with the pane's IDENTITY, not `SessionView (terminal | canvas(level))`: `agentPane` is neither persisted nor observed, so a restored canvas could not name its pane or re-render, and identity gives follow-on-swap for local rows too. `SessionView` is also already `RemoteWindowViewState.SessionView`.
- `onScreenSurface` is not folded: reads and `session.type` keep addressing the pane under the canvas (the pane-overlay rule); search is refused instead with `the agent canvas covers this pane`.
- `--level` with `toggle` shows the canvas at that level; with `terminal` it is refused `session.view terminal takes no --level`.
- `canvas.zoom` is added to the read-back, reusing the app-wide `HtmlZoom` factor for ⌘+/−.
- UI copy is English.
- A file card sends the path as `PathFinder` found it; the host expands `~` and checks the scope, since a remote host's home is not this Mac's.
- `applyRemoteAgent` takes the origin's pane ROLE as the local one (its own `shortcut:` comment), so after a swap on one side the canvas and its composer of an attached row land on the other pane. Fixing it means carrying the pane identity in `PresentationAgent`; not in this plan.
- A restored canvas in Re-run commands or Fresh shells mode is cleared by the first sample when the agent has not started yet (the spec's rule, kept).
