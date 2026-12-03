# Agent Canvas as a Plain Chat Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Mac agent canvas draws the phone's Chat rows (`mobile/lib/chat/rows.dart`, `items.dart`) in one vertical list,
and levels, orbit, rails, turn strip, overview, pins and replay are gone.

**Architecture:** ElisCore gets a Swift port of `chatRows` (`CanvasChat`) and a one-column layout over prefix sums
(`CanvasChatLayout`).
The app keeps its AppKit document scroller (`CanvasDocumentView`), cut to one column of hosted SwiftUI rows: it already
culls, follows the bottom and keeps the read row while backfill prepends, and macOS 14 has no SwiftUI scroll API that does
the last two.
Then the old builder, model, layout and the `level` API are deleted, and the docs follow.

**Tech Stack:** Swift 6, SwiftUI + AppKit (`NSScrollView`, `NSHostingView`), Swift Testing (ElisCore), XCTest (hosted
`ElisTests`, `ElisUITests`), swift-argument-parser (elisctl).

**Spec:** `docs/superpowers/specs/2026-12-03-agent-canvas-chat-design.md`

## Global Constraints

- Row content and grouping follow the phone exactly: day separator, user bubble on the right, assistant markdown,
  "Thought for Ns", one tool row or a run of two or more tool calls as one expandable row, thinking inside a run joins
  it, Agent/Workflow calls and calls with an open prompt keep their own row, compact divider with its folded summary,
  interrupted/notice rows, diffs and images in the expanded tool row.
- Kept as is: composer with slash menu, optimistic sending/queued prompts, `CanvasPromptBlock`, `CanvasNowStrip`
  (statusline, limit banner, agents), file/image cards from paths, status/seen clearing, `CanvasKeySink`, zoom (⌘+/⌘−),
  empty states "waiting for the agent" and "no messages yet".
- Scroll: follows the bottom while at the bottom; scrolled up, an append or a backfilled page keeps the read row in place.
- Removed with no compatibility shim: `CanvasLevel`, the Level picker, `session view --level`, the reply and tree `level`
  field, `canvas_level_up`/`canvas_level_down`, orbit/flights, rails and agent lanes, turn strip, overview, pins and
  shelf, replay, and their ElisCore builders and tests.
  An old saved snapshot with a `level` key still decodes, the key ignored.
- No new Settings preference. Code and API keep the name "canvas". Remote is unchanged: hosts serve `session.transcript`.
- `ElisCore` imports no AppKit, SwiftUI or CoreGraphics; geometry stays `Double`/`CanvasRect`.
- Lint limits: 200-column lines, 1000-line files, 800-line types. Comments are one line of non-obvious why, or nothing.
- Every implementer that might touch the app or CLI obeys verbatim: “never execute `elis`/`elisctl` against the default
  socket, never launch or quit the app, static reading only.” Hosted tests and XCUITests are allowed; manual launches are not.
- Commands run from `macos/`. Per task, run only the changed tests; Task 6 runs each full gate once.

## Review Focus

- A backfilled page that adds older calls to the oldest run changes its id from `group-<uuid>` to an earlier uuid:
  the run stays expanded if it was (Task 3, `testARunStaysExpandedWhenBackfillPrependsACall`).
- A run the reader expanded keeps growing above the viewport while they read below it: the read row does not move
  (Task 3, `testAnAppendWhileScrolledUpKeepsTheReadRow` grows a run above the read row).
- A transcript reset (`/clear`, a new held file) drops expansions and measured heights and lands at the bottom
  (Task 3, `testANewTranscriptClearsTheExpandedRows`).
- A zoom step while at the bottom stays at the bottom after the rows re-measure
  (Task 3, `testAZoomStepAtTheBottomStaysAtTheBottom`).
- A saved canvas from the unreleased build carries `"level":"overview"` or `"level":"bogus"`: it restores, the key ignored
  (Task 5, `anOldSnapshotWithALevelStillRestores`).

---

### Task 1: `CanvasChat` row grouping and wording in ElisCore

**Files:**
- Create: `shared/ElisCore/Sources/ElisCore/Canvas/CanvasChat.swift`
- Modify: `shared/ElisCore/Sources/ElisCore/Canvas/CanvasLocalPrompts.swift` (add `rows`; keep `append(to:)` until Task 4)
- Test: `shared/ElisCore/Tests/ElisCoreTests/CanvasChatTests.swift`

**Interfaces:**
- Produces:
  ```swift
  public struct CanvasChatRow: Equatable, Sendable, Identifiable {
      public var id: String                       // item uuid, "group-<first call uuid>", "day-yyyy-MM-dd", or "local-<id>"
      public var item: ControlTranscriptItem?      // nil for a run and a day
      public var group: [ControlTranscriptItem]    // a run's calls and the thinking between them, in order
      public var day: Date?                        // start of the local day for a day row
      public var interruptedAfter: Bool            // an `interrupted` item follows: an open call reads "stopped"
      public var summary: ControlTranscriptItem?   // the `compactSummary` folded under a `compact` row
      public var paths: [String]                   // PathFinder paths of the row's text/arg/args/file/command, first 6
      public var morePaths: Int
      public var local: CanvasLocalPrompt.State?   // set on a composer prompt not yet in the transcript
  }
  public enum CanvasSubagentState: Sendable { case running, finished, stopped }
  public enum CanvasChat {
      public static let maxPaths = 6
      /// Oldest first, for a top-to-bottom list; a day row sits above each day's first item.
      public static func rows(_ items: [ControlTranscriptItem], pending: Set<String>, calendar: Calendar = .current) -> [CanvasChatRow]
      public static func runLabel(_ calls: [ControlTranscriptItem]) -> String
      public static func runMark(_ calls: [ControlTranscriptItem], promptMark: (String) -> String?, stopped: Bool) -> String
      public static func toolMark(_ call: ControlTranscriptItem, promptMark: (String) -> String?) -> String
      public static func markText(_ mark: String?) -> String
      public static func subagentState(_ call: ControlTranscriptItem, interruptedAfter: Bool, gone: Bool) -> CanvasSubagentState
      public static func workflowName(_ call: ControlTranscriptItem) -> String
      public static func messageTitle(_ message: ControlTranscriptItem) -> (title: String, failed: Bool)
      public static func thought(_ thinking: ControlTranscriptItem) -> String
      public static func byteSize(_ bytes: Int) -> String
  }
  extension CanvasLocalPrompts { public var rows: [CanvasChatRow] }  // id "local-<id>", item kind "user" with the text, `local` set
  ```

- [ ] **Step 1: Write the failing tests** in `CanvasChatTests.swift`, mirroring `mobile/test/chat_items_test.dart` in oldest-first
  order. Build items with `ControlTranscriptItem(kind:uuid:at:time:)` and set fields; times carry `Z`; pass
  `calendar` with `TimeZone(identifier: "UTC")`.

```swift
@Test func daySeparatorBetweenDays()          // u1, a1 on 2026-11-19, u2 on 2026-11-20
    #expect(rows.map(\.id) == ["day-2026-11-19", "u1", "a1", "day-2026-11-20", "u2"])
    #expect(rows[3].day == utc.date(from: DateComponents(year: 2026, month: 11, day: 20)) && rows[3].item == nil)
@Test func anItemWithoutTimeAddsNoDayRow()    // ["u1"] with time nil → ids ["u1"]
@Test func consecutiveToolCallsFold()
    // [Read r1, Edit e1] → single row "group-r1", item nil, runLabel(group) == "Read, Edit"
    // [Read r1, Edit e1, Bash b1] → still "group-r1"
    // [Read r1, text a1, Edit e1] → ["r1", "a1", "e1"]
@Test func thinkingBetweenCallsJoinsTheRun()
    // [k0, Read r1, k1, Edit e1, k2] → ["k0", "group-r1", "k2"]; group uuids ["r1", "k1", "e1"]
    // [Read r1, k1, text a1] → ["r1", "k1", "a1"]
@Test func runLabelNamesThreeToolsAndCountsTheRest()
    // Read, Grep, mcp__docs__search, Read, Bash, Edit, Grep, Write → "Read, Grep, search and 5 other calls"; first 4 → "… and 1 other call"
@Test func agentAndPendingCallsBreakARun()
    // [r1, r2, Agent a1, r3] → ["group-r1", "a1", "r3"]
    // [r1, r2 (id toolu_2), r3] with pending ["toolu_2"] → ["r1", "r2", "r3"]
@Test func workflowCallsKeepTheirOwnRowAndReadTheNameFromOutput()
    // [Read r1, Workflow w1, Edit e1] → ["r1", "w1", "e1"]; workflowName(w1) == "play-store-assets-w1"
    // (output fixture verbatim from the phone test); arg "explicit-name" wins
@Test func subagentStates()
    // running+mark running → .running; mark done/error → .finished; interruptedAfter or gone → .stopped
    // rows([open, interrupted i1]).first?.interruptedAfter == true; rows([open]).single.interruptedAfter == false
@Test func compactSummaryFoldsUnderItsDivider()
    // [compact s1, compactSummary s2] → ["day-2026-11-20", "s1"]; row s1 .summary?.uuid == "s2"
@Test func runMarkAggregates()
    // a running call → "◯ running", stopped → "stopped"; one isError + one rejected → "✗ 2"; else "✓"
    // promptMark returning "✗ Closed on the computer" for a call counts it as failed
@Test func markTextWords()
    // nil "", "ok" "✓", "error" "✗", "done" "✓ done", "exit 2" "✗ exit 2", other verbatim
@Test func messageTitles()
    // channel task, status failed, from "worker" → ("worker failed", true); no from, summary "Build" → ("Build", false)
    // killed/stopped → "… stopped"; otherwise "… finished"
    // other channel: "Message from alice · <summary or first line>"; no from → "another session"
@Test func thoughtAndByteSize()
    // durationMs 1000 → "Thought for 1s"; nil → "Thought"; 67 → "67 B", 12_288 → "12 KB", 2_411_724 → "2.3 MB"
@Test func rowPathsAreCappedAtSix()
    // a text naming 8 distinct absolute paths → paths.count == 6, morePaths == 2; a run gathers its calls' arg/file paths
@Test func localPromptsBecomeUserRowsAfterTheTranscript()
    // CanvasLocalPrompts.append("hi") → rows.single: id "local-<id>", item?.kind "user", item?.text "hi", local == .sending
```

- [ ] **Step 2: Run them to see them fail**

Run: `(cd ../shared/ElisCore && swift test --filter CanvasChatTests)`
Expected: compile failure, `cannot find 'CanvasChat' in scope`.

- [ ] **Step 3: Implement `CanvasChat.swift` and `CanvasLocalPrompts.rows`**

Port `chatRows` line for line, but append in natural order and do not reverse.
Parse `time` with `Date.ISO8601FormatStyle(includingFractionalSeconds: true)`, falling back to the form without
fractional seconds; the day is `calendar.startOfDay(for:)`, its id formatted from `calendar` components.
`isAgent` is name `Agent` or `Task`, `isWorkflow` is `Workflow`; keep them `private` helpers in this file.
`runLabel` and `runMark` count only `kind == "tool"` members, as `items.dart` does.
Paths go through `PathFinder.paths(in:)`, deduplicated within a row.

- [ ] **Step 4: Run them to see them pass**

Run: `(cd ../shared/ElisCore && swift test --filter CanvasChatTests)`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add shared/ElisCore/Sources/ElisCore/Canvas/CanvasChat.swift shared/ElisCore/Sources/ElisCore/Canvas/CanvasLocalPrompts.swift shared/ElisCore/Tests/ElisCoreTests/CanvasChatTests.swift
git commit -m "feat(core): the canvas groups transcript items into the phone's chat rows"
```

---

### Task 2: `CanvasChatLayout`, one column over prefix sums

**Files:**
- Create: `shared/ElisCore/Sources/ElisCore/Canvas/CanvasChatLayout.swift`
- Test: `shared/ElisCore/Tests/ElisCoreTests/CanvasChatLayoutTests.swift`
- Reuse unchanged: `CanvasPrefixSums.swift`, `CanvasRect` (move `CanvasRect` into `CanvasChatLayout.swift` in Task 4 when `CanvasLayout.swift` goes)

**Interfaces:**
- Consumes: `CanvasChatRow` (Task 1), `CanvasPrefixSums`, `CanvasRect`.
- Produces:
  ```swift
  public struct CanvasChatLayout: Sendable {
      public static let gap = 8.0
      public init(rows: [CanvasChatRow], width: Double, expanded: Set<String>, scale: Double)
      public let width: Double
      public var contentHeight: Double { get }
      public func frame(of rowID: String) -> CanvasRect?
      public func rows(in rect: CanvasRect, margin: Double) -> [String]   // ids top to bottom
      public mutating func setMeasuredHeight(_ height: Double, of rowID: String)
      public static func estimatedHeight(_ row: CanvasChatRow, expanded: Bool, width: Double, scale: Double) -> Double
  }
  ```

- [ ] **Step 1: Write the failing tests**

```swift
@Test func rowsStackTopToBottomWithTheGap()       // frame(of: rows[1]).y == frame(of: rows[0]).maxY + gap
@Test func aMeasuredHeightMovesLaterRowsOnly()     // set row 0 to 500 → row 0 height 500, row 1 y == 500 + gap, contentHeight grows
@Test func rowsInARectAreTheOnesItTouches()        // 1000 rows; rows(in: y 40_000 h 600, margin 600) is non-empty, < 100, each frame intersects the grown rect
@Test func aCollapsedRunEstimatesOneLineAndAnExpandedOneMore()
@Test func longerTextEstimatesTallerAndZoomScalesIt()  // 2× scale → greater height for the same row
@Test func anUnknownRowHasNoFrame()
```

- [ ] **Step 2: Run them to see them fail**

Run: `(cd ../shared/ElisCore && swift test --filter CanvasChatLayoutTests)`
Expected: compile failure, `cannot find 'CanvasChatLayout' in scope`.

- [ ] **Step 3: Implement `CanvasChatLayout`**

One `CanvasPrefixSums` of `height + gap` and an `[String: Int]` position map; `rows(in:)` uses `index(atOffset:)` for
both ends, as `CanvasLayout.elements(in:margin:)` does for one lane. Estimates: a line is `16 * scale`, a character
`7 * scale` wide; a collapsed run, a tool row, a day, a divider and a thought are one line plus padding.

- [ ] **Step 4: Run them to see them pass**

Run: `(cd ../shared/ElisCore && swift test --filter CanvasChatLayoutTests)`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add shared/ElisCore/Sources/ElisCore/Canvas/CanvasChatLayout.swift shared/ElisCore/Tests/ElisCoreTests/CanvasChatLayoutTests.swift
git commit -m "feat(core): a one-column canvas layout for chat rows"
```

---

### Task 3: The app draws chat rows

The app stops using `CanvasBuilder`, `CanvasModel` and `CanvasLayout`; `SessionCanvas.level` still exists but nothing
reads it until Task 5.

**Files:**
- Create: `macos/Elis/Views/Canvas/CanvasChatRowView.swift` (row views, `CanvasDiffView`, `CanvasWorkflowSteps` and
  `CanvasFlow` moved here from `CanvasBlockViews.swift`)
- Modify: `macos/Elis/Views/Canvas/PaneCanvasModel.swift` (rows, layout, expansion; drop replay, pins, flights, lanes,
  level anchor, `CanvasReplay`, `CanvasPin`, `CanvasFlight`, `noteArrivals`' flights, `invalidatePreviews` over rows)
- Modify: `macos/Elis/Views/Canvas/CanvasScrollView.swift` (one column: drop rails, lane headers, pinch recognizer,
  overview width, level anchor; elements are row ids)
- Modify: `macos/Elis/Views/Canvas/PaneCanvasView.swift` (drop the Level picker, `CanvasReplayControl`, the shelf,
  `CanvasOrbit`, `CanvasFlights`; `CanvasRebuildKey` without level)
- Modify: `macos/Elis/Views/Canvas/CanvasNowStrip.swift` (agents, waiting, limit, statusline; move `CanvasRails.fade`
  into `CanvasWaiting`)
- Modify: `macos/Elis/Views/Canvas/CanvasTextBlock.swift` (keep `CanvasMarkdownCache` and `markdownBlocks`, delete the view)
- Modify: `macos/Elis/Views/Canvas/CanvasPalette.swift` (drop `chip(_:)` and `block(_:)`)
- Modify: `macos/Elis/Views/Canvas/CanvasFileCards.swift` (drop `CanvasPastedImageChip`)
- Delete: `CanvasOrbit.swift`, `CanvasOverview.swift`, `CanvasRails.swift`, `CanvasTurnStrip.swift`, `CanvasBlockViews.swift`,
  `CanvasPileView.swift` under `macos/Elis/Views/Canvas/`
- Modify tests: `macos/ElisTests/PaneCanvasCullingTests.swift`, `PaneCanvasPromptTests.swift`, `CanvasPromptModelTests.swift`
- Create test: `macos/ElisTests/CanvasChatSnapshotTests.swift` (not committed, Step 2)

**Interfaces:**
- Consumes: `CanvasChat`, `CanvasChatRow`, `CanvasSubagentState`, `CanvasLocalPrompts.rows` (Task 1), `CanvasChatLayout` (Task 2).
- Produces (later tasks and tests rely on these):
  ```swift
  // PaneCanvasModel
  private(set) var rows: [CanvasChatRow]
  private(set) var layout: CanvasChatLayout
  func rebuild(animates: Bool = true)
  func isExpanded(_ row: CanvasChatRow) -> Bool   // row.id, or for a run "group-<uuid>" of any member, is in `expanded`
  func toggleExpanded(_ row: CanvasChatRow)        // collapse removes every key isExpanded matched
  func dismissLocalPrompt(_ rowID: String)
  // CanvasDocumentView: mounted: [String: NSView] keyed by row id; update(), reconcile(visible:), scroll(toRow:)
  // CanvasChatRowView(row: CanvasChatRow, expanded: Bool, model: PaneCanvasModel)
  ```
- Accessibility ids: `canvas-row-<id>` on each row, `canvas-run-<id>` on a run's toggle, `canvas-day-<yyyy-MM-dd>`;
  keep `canvas-scroll`, `canvas-empty`, `canvas-local-<state>`, `canvas-local-dismiss`, `canvas-now`, `agent-canvas`.

- [ ] **Step 1: Build the rows and views**

`rebuild` sets `rows = CanvasChat.rows(feed.state.items, pending: Set(feed.state.pending.map(\.id))) + localPrompts.rows`
and lays out `CanvasChatLayout` at `HtmlOverlayRegistry.shared.zoom`, applying cached measured heights by
`width|scale|id` as today. `CanvasChatRowView` draws by kind as `items.dart` `_row` does, every kind in its switch:
`user` (right-aligned bubble, `foreground.opacity(0.10)`, max 75 % width, local state label and ✕ for `failed`),
`text` (`AssistantMarkdown` through `model.markdownBlocks`, selectable), `tool` (name, arg, mark; Agent tinted by
`CanvasPalette.sender`, state from `subagentState` with `gone` = the model's `blocked`; expanded body: `CanvasDiffView`
for `patch`, else monospaced `output` and "Full output in the terminal" when `clipped`; a Workflow shows
`CanvasWorkflowSteps` from `meta.workflows`), run (label, `runMark`, chevron; expanded body lists each call and
"Thought for Ns"), `compact`/`compactSummary` ("Conversation compacted" divider, summary under a click),
`interrupted` ("Interrupted" divider), `error` (red), `hook` and `notice` (warning or info glyph, `level == "warning"`),
`message` (`messageTitle`, body under a click), `thinking`, `command` (`/name` chip and args), `commandOutput`
(monospaced block), `bash` (`! text`), `image` (decoded `data` thumbnail up to 200 pt, else "`mediaType` · `byteSize`"),
`oversized` ("Record too large to show · `byteSize`"), anything else as `text ?? name ?? kind` dimmed; day rows show
`Text(day, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())`.
`CanvasFileCards(paths:more:patch:patchPath:settled:model:)` sits under a row with paths, for a run only when expanded.
Fonts go through `canvasFont`; colors through `CanvasPalette` and the terminal theme.
`CanvasNowStrip` shows "N agents working" from `meta.agents` with state `running`, `⏳ waiting for you` while
`prompt != .none` or `pending` is non-empty, the limit banner and the statusline. The empty state reads `rows.isEmpty`.

- [ ] **Step 2: Show the owner the rendered result before writing tests**

Write `CanvasChatSnapshotTests.testRenderTheChat`: a `CanvasWindowFixture` session with one item of every kind in Step 1
(two days, a three-call run expanded, an Agent running, a diff, an image, a compact with summary, a local `sending`
prompt), its `PaneCanvasView` in an `NSHostingView` 720 × 900 in a test window, then
`bitmapImageRepForCachingDisplay` + `cacheDisplay` as `AskDialogViewTests` does, PNG written to
`NSTemporaryDirectory()/canvas-chat.png` and attached with `.keepAlways`, in dark and light terminal themes.
Run: `xcodegen generate && xcodebuild test -project Elis.xcodeproj -scheme ElisTests -destination 'platform=macOS' -derivedDataPath build/DerivedData -only-testing:ElisTests/CanvasChatSnapshotTests`
Expected: PASS; send both PNG paths to the lead and wait for the owner's go-ahead. Do not commit this test.

- [ ] **Step 3: Write the failing hosted tests**

In `PaneCanvasCullingTests` (rows replace blocks; keep the three culling tests, retargeted to row ids) add:
```swift
func testAnAppendAtTheBottomFollowsIt()            // at bottom, 5 items arrive → visibleRect.maxY == document height ± 1
func testAnAppendWhileScrolledUpKeepsTheReadRow()  // scroll to row 40's top; grow the run above it and append 5 items → row 40's minY - visibleRect.minY unchanged ± 0.5
func testABackfilledPageKeepsTheReadRow()           // first page is items 500..<1000, then 0..<500 arrive earlier → the read row stays at the same viewport offset
func testAZoomStepAtTheBottomStaysAtTheBottom()     // at bottom, zoom 1 → 1.2, rebuild and flush heights → still at bottom
```
In `PaneCanvasPromptTests`: rename `testACollapsedPileExpandsOnClick` to `testARunRowExpandsOnClick` (click `canvas-run-group-…`,
the calls' args appear) and add `testARunStaysExpandedWhenBackfillPrependsACall` (expand `group-r2`, a page adds `r1` before
it → the row is `group-r1` and `isExpanded` is true).
In `CanvasPromptModelTests`: replace `testANewTranscriptDropsThePinsAndLanes` with `testANewTranscriptClearsTheExpandedRows`;
`testASentPromptShowsALocalBlockUntilItsTranscriptItemArrives` asserts `rows.last?.local` instead of `model.model.blocks`;
every `rebuild(level: .detail)` becomes `rebuild()`.

- [ ] **Step 4: Run them to see the new ones fail, then fix the scroller until they pass**

Run: `xcodebuild test -project Elis.xcodeproj -scheme ElisTests -destination 'platform=macOS' -derivedDataPath build/DerivedData -only-testing:ElisTests/PaneCanvasCullingTests -only-testing:ElisTests/PaneCanvasPromptTests -only-testing:ElisTests/CanvasPromptModelTests -only-testing:ElisTests/PaneCanvasFocusTests`
Expected: all pass. The read-row anchor is the topmost mounted row whose frame reaches into the viewport, as
`CanvasDocumentView.update` picks it today; `anchorBlock` becomes the toggled row id.

- [ ] **Step 5: Commit**

```bash
git add macos/Elis/Views/Canvas macos/ElisTests/PaneCanvasCullingTests.swift macos/ElisTests/PaneCanvasPromptTests.swift macos/ElisTests/CanvasPromptModelTests.swift
git commit -m "feat(mac): the agent canvas is the phone's chat"
```

---

### Task 4: Delete the old canvas model in ElisCore

**Files:**
- Delete: `shared/ElisCore/Sources/ElisCore/Canvas/CanvasBuilder.swift`, `CanvasBuilder+Rails.swift`, `CanvasModel.swift`,
  `CanvasLayout.swift` (move `CanvasRect` into `CanvasChatLayout.swift`), `CanvasPile.swift`, `CanvasText.swift`,
  `BashAction.swift`, `TestOutcome.swift`
- Modify: `CanvasLocalPrompts.swift` (delete `append(to:)` and `dismiss(block:)` matching on a block; `dismiss(row:)` takes the row id)
- Modify: `CanvasFeed.swift` (delete `agentItems`, `agents`, `loadingAgents`, `lanes`, `loadAgent`, and the lane reads in
  `step`; keep `CanvasFeedState.agent` and the request's `agent` argument)
- Delete tests: `CanvasBuilderTests.swift`, `CanvasLayoutTests.swift`, `CanvasLayoutBenchmarkTests.swift`, `CanvasPileTests.swift`,
  `CanvasTextTests.swift`, `BashActionTests.swift`, `TestOutcomeTests.swift`, and `CanvasFixtures.swift` if nothing else uses it
- Modify tests: `CanvasFeedTests.swift` (delete `aNewLeadTranscriptDropsTheAgentLanes`, `everyLeadPollReadsTheFollowedLanes`,
  `aNewLeadTranscriptStopsFollowingTheLanes`, `loadAgentDropsAPageThatArrivesAfterStop`, `loadAgentPagesTheAgentsOwnFile`),
  `CanvasLocalPromptsTests.swift` (assert through `rows`)

**Interfaces:**
- Consumes: Task 1–3 names; nothing in `macos/` references the deleted types after Task 3.
- Produces: `CanvasLocalPrompts.dismiss(row: String)`.

- [ ] **Step 1: Delete the files and members above**

`git grep -n -E "CanvasBuilder|CanvasModel\b|CanvasBlock\b|CanvasChip\b|CanvasLayout\b|CanvasMetrics|CanvasPile\b|CanvasText\b|BashAction|TestOutcome|agentItems|loadAgent"`
must list only plan and spec files under `docs/`. `agterm-linux` consumes `ElisCore` publicly; check a clone or
`fork:true` code search for these names and report any hit to the lead before deleting.

- [ ] **Step 2: Build and run ElisCore**

Run: `(cd ../shared/ElisCore && swift test)`
Expected: pass with no compile errors.

- [ ] **Step 3: Build the app and the touched hosted tests**

Run: `xcodebuild test -project Elis.xcodeproj -scheme ElisTests -destination 'platform=macOS' -derivedDataPath build/DerivedData -only-testing:ElisTests/CanvasPromptModelTests -only-testing:ElisTests/PaneCanvasPromptTests`
Expected: pass.

- [ ] **Step 4: Commit**

```bash
git add -A shared/ElisCore macos/Elis/Views/Canvas
git commit -m "refactor(core): drop the canvas builder, model, layout and agent lanes"
```

---

### Task 5: Remove the canvas level everywhere

**Files:**
- Modify: `shared/ElisCore/Sources/ElisCore/Canvas/SessionCanvas.swift` (delete `CanvasLevel`, `level` on `SessionCanvas` and
  `CanvasSnapshot`, `CanvasViewFailure.levelOnTerminal`)
- Modify: `Canvas/Session+View.swift` (`restoreCanvas` without level), `Canvas/AppStore+View.swift` (`applyView(_:pane:forSession:)`;
  delete `setCanvasLevel`, `stepCanvasLevel`; `canvasNode` without level)
- Modify: `ControlDispatcher+View.swift` (`SessionViewOptions` without `level`; no level parsing), `ControlProtocol.swift`
  (delete `ControlArgs.level` and its init parameter, `ControlResult.level`), `ControlProjection.swift`
  (`ControlCanvasNode(pane:zoom:)`), `RemoteWindowViewState.swift` (comment only if it names the level),
  `BuiltinAction.swift` and `PaletteCatalog.swift` (delete `canvasLevelUp`/`canvasLevelDown`)
- Modify: `shared/ElisCore/Sources/elisctlKit/Session+View.swift` (no `--level`, usage and abstract without it)
- Modify app: `macos/Elis/Control/ControlServer+View.swift` (no `level` in the reply), `macos/Elis/AppActions+Canvas.swift`
  (delete `stepCanvasLevel`), `macos/Elis/AppActions+Palette.swift`, `macos/Elis/elisApp+Menus.swift` (delete the two
  "Canvas: Less/More Detail" items), any `applyView(…, level: nil, …)` caller
- Modify tests: `AppStoreViewTests.swift` (delete `toggleWithALevelShowsTheCanvasAtThatLevel`, `terminalWithALevelIsRefused`,
  `steppingTheLevelClampsAtBothEnds`; rename `togglingOnStoresTheAgentPaneIdentityAtTurnLevel` to
  `togglingOnStoresTheAgentPaneIdentity`; drop `level:` everywhere), `SessionCanvasPersistenceTests.swift`,
  `AppStoreTreeProjectionTests.swift`, `ControlDispatcherTests.swift`, `BuiltinActionTests.swift`, `PaletteCatalogTests.swift`,
  `MockControlActions.swift`, `elisctlKitTests/SessionViewCommandsTests.swift`, `macos/ElisTests/ControlServerPaneViewTests.swift`,
  `macos/ElisTests/PaneCanvasFocusTests.swift`, `macos/ElisUITests/ControlCanvasUITests.swift` (line 10 polls `pane` only)

**Interfaces:**
- Produces: `AppStore.applyView(_ request: CanvasViewRequest, pane: StatusPane?, forSession: UUID) -> Result<SessionCanvas?, CanvasViewFailure>`,
  `SessionCanvas(pane:awaitingAgent:)`, `CanvasSnapshot(pane:)`, `SessionViewOptions(mode:pane:paneID:)`, `ControlCanvasNode(pane:zoom:)`.

- [ ] **Step 1: Write the failing tests**

```swift
// SessionCanvasPersistenceTests: replace aSavedTurnLevelRestoresAsDetail, aSavedEventLevelRestoresAsDetail, aMalformedCanvasDecodesAsTerminal's level case
@Test(arguments: [#""level":"overview","#, #""level":"bogus","#, ""])
func anOldSnapshotWithALevelStillRestores(_ level: String)
    // a SessionSnapshot JSON whose canvas is {<level>"pane":"<uuid>"} restores session.canvas == SessionCanvas(pane: uuid, awaitingAgent: true)
// ControlDispatcherTests
@Test func sessionViewPassesModeAndPane()  // args mode canvas, pane split, paneID tok → .sessionView(… SessionViewOptions(mode: .canvas, pane: .right, paneID: "tok"))
// SessionViewCommandsTests
#expect(throws: (any Error).self) { try request(["session", "view", "canvas", "--level", "overview"]) }
#expect(!help.contains("--level"))
// tree decode fixture: "canvas":{"pane":"left"}
// ControlServerPaneViewTests: testViewCanvasAnswersPaneAndText (no level in the result); delete testViewTerminalWithALevelIsRefused
```

- [ ] **Step 2: Run them to see them fail**

Run: `(cd ../shared/ElisCore && swift test --filter "SessionCanvasPersistenceTests|ControlDispatcherTests|SessionViewCommandsTests")`
Expected: fail; `--level` still parses and the persistence test does not compile against the new init.

- [ ] **Step 3: Remove the level** from every file above. `git grep -n -i -E "CanvasLevel|canvasLevel|canvas_level|levelOnTerminal|--level"` must list
  only `docs/superpowers/` and the doc files Task 6 edits. `ControlTranscriptItem.level` (a notice's warning level) stays.

- [ ] **Step 4: Run ElisCore and the scoped app tests**

Run: `(cd ../shared/ElisCore && swift test)`
Run: `xcodebuild test -project Elis.xcodeproj -scheme ElisTests -destination 'platform=macOS' -derivedDataPath build/DerivedData -only-testing:ElisTests/ControlServerPaneViewTests -only-testing:ElisTests/PaneCanvasFocusTests`
Run: `xcodebuild test -project Elis.xcodeproj -scheme Elis -destination 'platform=macOS' -derivedDataPath build/DerivedData -only-testing:ElisUITests/ControlCanvasUITests`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add -A shared/ElisCore macos/Elis macos/ElisTests macos/ElisUITests
git commit -m "refactor: the agent canvas has no level"
```

---

### Task 6: Docs, skill, site, PARITY, then the gates

**Files:**
- Modify: `site/docs.html` (Agent canvas section 760–805: delete "Overview and Detail" `#agent-canvas-levels`, describe the
  chat rows and the scroll rule under "Read the conversation", script example without `--level`, tree `canvas` as
  `{pane, zoom?}`; line 1493 keymap action list without `canvas_level_up   canvas_level_down`)
- Modify: `site/commands.html` (1886–1899: `session view` synopsis, `--level` text, `level` in Returns, the two level errors)
- Modify: `site/llms.txt:14` (no "rails"), `site/index.html:234` (the canvas reads as a chat, not blocks)
- Modify: `plugins/elis/skills/elis/SKILL.md:478-480`, `reference.md:905-913`, `examples.md:732-735` (no `--level`, no level read-back)
- Modify: `PARITY.md:38-41` (chat rows instead of folded tool groups wording if it names blocks; drop `canvas_level_up|down`)
- Modify: `.claude/rules/control-api.md` Agent canvas section (spec pointer adds `2026-12-03-agent-canvas-chat-design.md`;
  delete the `CanvasLevel` line, the level clause in the remote-window line and the tree `{pane, level, zoom?}` → `{pane, zoom?}`;
  `openCanvas` opens one "on an agent START only" without "at `detail`")
- Modify: `.claude/rules/keymap.md:284` (delete the `canvas_level_up`/`canvas_level_down` line)
- Modify: `macos/ARCHITECTURE.md:53` (the canvas module list: `CanvasChat`, `CanvasChatLayout`, no builder, rails or levels)

- [ ] **Step 1: Edit the files.** Grep `site plugins PARITY.md .claude/rules macos/ARCHITECTURE.md README.md` for
  `--level`, `canvas_level`, `Overview`, `orbit`, `rails`, `pin`, `replay`, `turn strip` near "canvas"; none may remain.
  Keep each fact on the surface that owns it (CLAUDE.md "Cross-surface contracts"); state no command count.

- [ ] **Step 2: Run each gate once**

Run: `scripts/test.sh`
Run: `make test-app`
Run: `make lint`
Run: `make build`
Expected: every gate passes with zero lint findings. Then `lsappinfo list | grep -A4 elis.debug` shows no leaked test process.

- [ ] **Step 3: Commit**

```bash
git add site plugins PARITY.md .claude/rules macos/ARCHITECTURE.md
git commit -m "docs: the agent canvas is a plain chat"
```
