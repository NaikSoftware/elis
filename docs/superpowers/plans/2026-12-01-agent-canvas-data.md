# Agent Canvas Data Layer Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give `session.transcript` the fields, turn items and subagent paging the agent canvas needs, and add the scoped read `session.file`, on every host that serves the transcript.

**Architecture:** All parsing, validation, path scoping and file reading live in `ElisCore` (`ClaudeTranscriptItems`, `ClaudeTranscriptIndex`, `ClaudeTranscript`, a new `SessionFile`), so the Mac and elis-server answer the same way.
The Mac app only routes: an attached or server row's read goes to its host over the existing transcript ssh pools.
New item kinds are opt-in behind `--detail`; new optional fields are always on.

**Tech Stack:** Swift 6 (`ElisCore`, `elisctlKit`, `ElisServerKit`), swift-testing, XCTest (hosted `ElisTests`), ArgumentParser.

**Spec:** `docs/superpowers/specs/2026-11-30-agent-canvas-design.md` (sections Data, Control API, Remote, Docs and parity, Tests). Read it with this plan.

## Global Constraints

- Run every command from the worktree; paths below are relative to the repository root.
- Rule for every agent, verbatim: “never execute `elis`/`elisctl` against the default socket, never launch or quit the app, static reading only.”
- Shipped phones render unknown item kinds as text: the only new kind, `turn`, appears only with `--detail`; every other addition is an optional field.
- `ElisCore` imports no AppKit, CoreGraphics or GhosttyKit; it must build on Linux (elis-server).
- `ElisCore` is a library consumed by agterm-linux: every change to a `public` type adds members with defaults, never changes or removes one.
- Caps: `session.file` text 2 MiB (`2 << 20`), image 8 MiB (`8 << 20`), `--max-bytes` lowers either.
- Refusal for a path outside the transcript, exact: `path is not in this session's transcript`.
- Wire names, exact: tool item `doneTime`, `durationMs`, `command`, `background`, `taskId`, `denial`, `decisionSource`; `meta.cost`; `ControlTranscriptAgent.agentId`; item kind `turn` with `durationMs`, `messageCount`.
- `session.transcript --agent/--detail` and `session.file` are reads: no event, no tree field; the exemption is recorded in `.claude/rules/control-api.md`.
- `ControlProtocol.swift` is at 958/1000 lines: add only the fields named here.
- Fixtures are synthetic JSONL written in the test; never copy content from real transcripts.
- Gates once, at the end (Task 10): `make lint`, `scripts/test.sh`, `make test-app`, build. During tasks run only the named suites.

## Review Focus

1. A request path with `..`, `~`, a trailing `/` or a relative form that standardizes to a mentioned path is accepted; `/mentioned/dir/../../etc/passwd` is refused unless that exact standardized path was mentioned. Test `fileScopeStandardizesBeforeMatching` (Task 7).
2. A path that the canvas can see in any item (including in tool output past the 4 KiB clip and in subagent files) must pass the scope check, or a preview card fails. Test `pathsCoverEveryStringLeafAndSubagentFiles` (Task 7).
3. A FIFO, a directory or a missing file never blocks or crashes the host: FIFO and directory answer `file is not readable`, missing answers `file not found`. Test `specialFilesAreRefused` (Task 6).
4. Text cut at the cap must not end in U+FFFD from a split scalar. Test `textCutsOnACharacterBoundary` (Task 6).
5. An old host given `--agent` or `--detail` answers `the Elis on HOST is too old for session.transcript` (its elisctl refuses the option), never `gave no answer`. Test `testOriginRefusingAgentFlagIsTooOld` (Task 8).

---

### Task 1: Tool item fields, Agent `agentId` and the `turn` item

**Files:**
- Modify: `shared/ElisCore/Sources/ElisCore/ControlTranscript.swift:4-47` (`ControlTranscriptItem`)
- Modify: `shared/ElisCore/Sources/ElisCore/ClaudeTranscriptItems.swift:117-161` (`assistantItems`, `systemItems`), `:182-222` (`toolItem`), `:319-340` (`capped`)
- Test: `shared/ElisCore/Tests/ElisCoreTests/ClaudeTranscriptItemsTests.swift`

**Interfaces:**
- Produces, on `public struct ControlTranscriptItem` (all `public var`, nil-omitted):
  `doneTime: String?`, `command: String?`, `background: Bool?`, `taskId: String?`, `denial: String?`,
  `decisionSource: String?`, `messageCount: Int?`, `agentId: String?`, `runId: String?`. `durationMs: Int?` already exists and now also applies to `tool` and `turn`.
- Produces item kind `"turn"` (`uuid`, `at`, `time`, `durationMs`, `messageCount`), emitted by `ClaudeTranscriptItems.items` for a `system` record with `subtype` `turn_duration`. Task 3 hides it unless `--detail`.

Field sources, all read from the call's result record (`result` in `toolItem`) unless noted:
- `doneTime`: the result record's `timestamp`. `durationMs`: result `timestamp` minus the call record's `timestamp`, parsed with `Date.ISO8601FormatStyle(includingFractionalSeconds: true)`; nil when either is missing or the difference is negative.
- `command`: Bash `input.command` (call side), clipped to `clipBytes`.
- `background`: `true` when `input.run_in_background == true` (call side), else nil. `taskId`: `toolUseResult.backgroundTaskId`.
- `denial`: top-level `toolDenialKind`, raw string (seen: `permission-rule`, `automode-blocked`, `automode-unavailable`, `user-rejected`, `interrupted`).
- `decisionSource`: top-level `permissionDecision.source`, raw string.
- `agentId`: for `Agent`/`Task` calls, `toolUseResult.agentId` (present on foreground and launched results).
- `runId`: for `Workflow` calls, `toolUseResult.runId`, which `ClaudeTranscriptIndex.foldWorkflowResult` already reads on `async_launched`.
  The canvas pages an old workflow's step agents with it; their ids are in `subagents/workflows/<runId>/journal.jsonl`.
  `meta.agents` and `meta.workflows` list only running entries and the three latest finished, so these item fields are how older rails expand.

- [ ] **Step 1: Write the failing tests** in `ClaudeTranscriptItemsTests` (the `toolUse`/`toolResult` helpers take an `extra` top-level JSON fragment; add a `time` parameter to `toolResult` that writes `"timestamp"`):

```swift
@Test func toolCarriesDoneTimeAndDuration() {
    let call = #"{"type":"assistant","uuid":"a1","timestamp":"2026-11-30T10:00:00.000Z","message":{"id":"m","content":[{"type":"tool_use","id":"t1","name":"Read","input":{"file_path":"/a.txt"}}]}}"#
    let result = toolResult(#""ok""#, extra: #","timestamp":"2026-11-30T10:00:01.250Z""#)
    let item = items(call, result: result)[0]
    #expect(item.doneTime == "2026-11-30T10:00:01.250Z")
    #expect(item.durationMs == 1250)
}
@Test func openToolHasNoDoneTime() { /* result nil → doneTime nil, durationMs nil */ }
@Test func bashCarriesCommandBackgroundAndTask() {
    let item = tool("Bash", input: #"{"command":"swift test","description":"Run tests","run_in_background":true}"#,
                    result: toolResult(#""started""#, extra: #","toolUseResult":{"backgroundTaskId":"bg1"}"#))
    #expect(item.command == "swift test")
    #expect(item.arg == "Run tests")
    #expect(item.background == true)
    #expect(item.taskId == "bg1")
}
@Test func longCommandIsClippedAndShrinksFirstUnderTheCap() { /* 20 000-byte command → command.utf8.count <= 4096, clipped == true, encoded size <= ClaudeTranscriptItems.itemCap */ }
@Test func denialAndDecisionSourcePassThrough() {
    let item = tool("Bash", input: #"{"command":"rm x"}"#,
                    result: toolResult(#""denied""#, isError: true,
                                       extra: #","toolDenialKind":"permission-rule","permissionDecision":{"decision":"deny","source":"config"}"#))
    #expect(item.denial == "permission-rule")
    #expect(item.decisionSource == "config")
}
@Test func agentResultCarriesAgentId() {
    let item = tool("Agent", input: #"{"description":"d","subagent_type":"Explore"}"#,
                    result: toolResult(#""done""#, extra: #","toolUseResult":{"status":"completed","agentId":"a9f"}"#))
    #expect(item.agentId == "a9f")
}
@Test func workflowResultCarriesRunId() {
    let item = tool("Workflow", input: #"{"scriptPath":"/w/flow.js"}"#,
                    result: toolResult(#""launched""#, extra: #","toolUseResult":{"status":"async_launched","runId":"r1"}"#))
    #expect(item.runId == "r1")
}
@Test func turnDurationBecomesATurnItem() {
    let list = items(#"{"type":"system","subtype":"turn_duration","uuid":"s1","timestamp":"T","durationMs":5000,"messageCount":12,"isMeta":true}"#)
    #expect(list.map(\.kind) == ["turn"])
    #expect(list[0].durationMs == 5000)
    #expect(list[0].messageCount == 12)
}
@Test func newFieldsAreOmittedWhenNil() { /* encoded(plain Read item) contains none of "doneTime","command","background","taskId","denial","decisionSource","messageCount","agentId","runId" */ }
```

- [ ] **Step 2: Run to verify they fail**

Run: `cd shared/ElisCore && swift test --filter ClaudeTranscriptItemsTests`
Expected: FAIL, compile errors on the missing members.

- [ ] **Step 3: Implement**
  - Add the eight fields to `ControlTranscriptItem` (no `init` change).
  - Pass the call record's `timestamp` from `assistantItems` into `toolItem(_:result:spilled:callTime:)`; set `command`, `background` on the call side before the result guard, the rest after it.
  - Add `case "turn_duration"` to `systemItems`.
  - Add `\.command` to the shrink list in `capped(_:)`.

- [ ] **Step 4: Run to verify they pass**

Run: `cd shared/ElisCore && swift test --filter ClaudeTranscriptItemsTests`
Expected: PASS, the existing cases included.

- [ ] **Step 5: Commit**

```bash
git add shared/ElisCore/Sources/ElisCore/ControlTranscript.swift shared/ElisCore/Sources/ElisCore/ClaudeTranscriptItems.swift shared/ElisCore/Tests/ElisCoreTests/ClaudeTranscriptItemsTests.swift
git commit -m "feat(core): transcript tool timing, command, background, denial fields and turn items"
```

### Task 2: `meta.cost` and `ControlTranscriptAgent.agentId`

**Files:**
- Modify: `shared/ElisCore/Sources/ElisCore/ControlTranscript.swift:113-146`
- Modify: `shared/ElisCore/Sources/ElisCore/ClaudeTranscriptIndex.swift:192-251` (`fold`), `:286-296` (`foldAgentResult`)
- Test: `shared/ElisCore/Tests/ElisCoreTests/ClaudeTranscriptIndexTests.swift`, `ClaudeTranscriptAgentsTests.swift`

**Interfaces:**
- Produces:
  ```swift
  public struct ControlTranscriptCost: Codable, Sendable, Equatable {
      public var totalCostUSD: Double?
      public var totalDuration: Int?        // ms, as Claude Code writes them
      public var totalAPIDuration: Int?
      public var totalToolDuration: Int?
      public var totalLinesAdded: Int?
      public var totalLinesRemoved: Int?
      public init() {}
  }
  ```
  `ControlTranscriptMeta.cost: ControlTranscriptCost?` (the last `cost-state` record wins); `ControlTranscriptAgent.agentId: String?`.

- [ ] **Step 1: Write the failing tests**

```swift
// ClaudeTranscriptIndexTests
@Test func lastCostStateWins() throws {
    // two records {"type":"cost-state","totalCostUSD":0.5,...} then {"type":"cost-state","totalCostUSD":1.25,"totalDuration":60000,
    // "totalAPIDuration":40000,"totalToolDuration":9000,"totalLinesAdded":65,"totalLinesRemoved":17}
    #expect(index.meta.cost?.totalCostUSD == 1.25)
    #expect(index.meta.cost?.totalLinesAdded == 65)
    #expect(index.meta.cost?.totalDuration == 60000)
}
// ClaudeTranscriptAgentsTests
@Test func foregroundAndLaunchedAgentsCarryTheirAgentId() throws {
    // foreground: agentResult(... result: #"{"status":"completed","agentId":"f1"}"#); background: launched("b1")
    #expect(try fixture.agents.map(\.agentId).sorted() == ["b1", "f1"])
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `cd shared/ElisCore && swift test --filter "ClaudeTranscriptIndexTests|ClaudeTranscriptAgentsTests"`
Expected: FAIL, missing members.

- [ ] **Step 3: Implement**
  - `case "cost-state"` in `fold`; read numbers through `NSNumber` (`(object[key] as? NSNumber)?.intValue` / `.doubleValue`) because whole values may decode as either.
  - In `foldAgentResult`, set `agents[id]?.wire.agentId = result?["agentId"] as? String` before the launch guard.

- [ ] **Step 4: Run to verify they pass** (same command). Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add shared/ElisCore/Sources/ElisCore/ControlTranscript.swift shared/ElisCore/Sources/ElisCore/ClaudeTranscriptIndex.swift shared/ElisCore/Tests/ElisCoreTests/ClaudeTranscriptIndexTests.swift shared/ElisCore/Tests/ElisCoreTests/ClaudeTranscriptAgentsTests.swift
git commit -m "feat(core): transcript meta.cost and subagent agentId"
```

### Task 3: Reader: `detail` and `agent` paging

**Files:**
- Modify: `shared/ElisCore/Sources/ElisCore/ClaudeTranscript.swift:4-19` (request), `:50-54` (error), `:104-121` (`page`), `:441-485` (`PageBuilder.page`), `:517-529` (`leftChain`), `:562-577` (`raw`)
- Modify: `shared/ElisCore/Sources/ElisCore/ClaudeTranscriptIndex.swift:88-120` (`activeChain`, `activeRecords`)
- Test: `shared/ElisCore/Tests/ElisCoreTests/ClaudeTranscriptTests.swift`, `ClaudeTranscriptAgentsTests.swift`

**Interfaces:**
- Consumes: Task 1's `turn` kind.
- Produces:
  - `ClaudeTranscriptRequest.agent: String?` and `.detail: Bool`; `init(sessionID:after:before:held:maxBytes:agent: String? = nil, detail: Bool = false)`.
  - `ClaudeTranscriptError.agentNotFound`, description `subagent transcript not found`.
  - An agent page: `transcript` is the lead's session id (so `held` keeps working), items and cursors over the subagent file's own offsets, `pending` from that file with `source` = the agent id, `meta` folded from that file only (no `agents`, `workflows`), `commands` nil.
  - `--agent` takes the subagent file id (`ControlTranscriptAgent.agentId`, a tool item's `agentId`, or a workflow step `id`). Lookup order: `<session>/subagents/agent-<id>.jsonl`, then `<session>/subagents/workflows/<runId>/agent-<id>.jsonl` for each `runId` in the lead index's `workflows` that passes `SessionLauncher.plainSessionID`.

- [ ] **Step 1: Write the failing tests**

```swift
// ClaudeTranscriptTests
@Test func turnItemsAppearOnlyWithDetail() throws {
    // lead: user u1 → assistant a1 → system turn_duration s1 (parent a1) → user u2 (parent s1)
    #expect(try reader.page(ClaudeTranscriptRequest(sessionID: "s1")).get().items.map(\.kind).contains("turn") == false)
    #expect(try reader.page(ClaudeTranscriptRequest(sessionID: "s1", detail: true)).get().items.map(\.kind).contains("turn"))
}
// ClaudeTranscriptAgentsTests
@Test func agentPageReadsTheSubagentFile() throws {
    // agentFile("x1", [sidechain user "go" uuid su1, sidechain assistant text "found it" uuid sa1 parent su1])
    let page = try fixture.reader.page(ClaudeTranscriptRequest(sessionID: "s1", agent: "x1")).get()
    #expect(page.transcript == "s1")
    #expect(page.items.compactMap(\.text) == ["go", "found it"])
    #expect(page.meta.agents == nil)
    #expect(page.commands == nil)
}
@Test func agentPageAfterCursorReadsOnlyAppendedRecords() throws { /* next of the first page as after → only the appended item */ }
@Test func agentPagePendingNamesTheAgent() throws { /* open AskUserQuestion in agent-x1 → pending[0].source == "x1" */ }
@Test func workflowStepAgentPagesFromItsRunDirectory() throws {
    // lead Workflow call answered {"status":"async_launched","runId":"r1"}; file subagents/workflows/r1/agent-w1.jsonl
    #expect(try fixture.reader.page(ClaudeTranscriptRequest(sessionID: "s1", agent: "w1")).get().items.isEmpty == false)
}
@Test func unknownAgentIsNotFound() {
    #expect(fixture.reader.page(ClaudeTranscriptRequest(sessionID: "s1", agent: "nope")) == .failure(.agentNotFound))
}
@Test func leadPageStillDropsSidechainRecords() throws { /* a sidechain record in the lead file stays off the lead page */ }
```

- [ ] **Step 2: Run to verify they fail**

Run: `cd shared/ElisCore && swift test --filter "ClaudeTranscriptTests|ClaudeTranscriptAgentsTests"`
Expected: FAIL.

- [ ] **Step 3: Implement**
  - In `ClaudeTranscriptIndex`, the three sidechain tests in `activeChain` (`lastIndex`, `chain.append`) and `activeRecords` (the `messageID` loop) become `!record.sidechain || keepsSidechains`; so does `PageBuilder.leftChain`'s `!entry.sidechain` (read `index.keepsSidechains`).
  - `PageBuilder.page(_:id:source:)`: `source` replaces the literal `"main"` for pending; `raw(_:)` drops `turn` items unless `request.detail` (store `detail` on the builder).
  - `ClaudeTranscript.page`: when `request.agent` is set, resolve the file as above (refresh the lead index first to read `workflows`), page it through `index(path, keepsSidechains: true)` with `source: agent`, then clear `commands`; skip `subagentPending`, `listed` and `listedWorkflows`.
  - File split: if `ClaudeTranscript.swift` passes 700 lines, move the agent-page resolution into an extension in `ClaudeTranscript+Agent.swift` (make `path(for:)` and `index(_:keepsSidechains:)` internal).

- [ ] **Step 4: Run to verify they pass** (same command, plus `--filter ClaudeTranscriptIndexTests`). Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add shared/ElisCore/Sources/ElisCore/ClaudeTranscript*.swift shared/ElisCore/Tests/ElisCoreTests/ClaudeTranscript*Tests.swift
git commit -m "feat(core): session.transcript pages subagent files and gates turn items behind detail"
```

### Task 4: Transcript flags: protocol, dispatcher, remote words, elisctl

**Files:**
- Modify: `shared/ElisCore/Sources/ElisCore/ControlProtocol.swift:561-564` (`ControlArgs`)
- Modify: `shared/ElisCore/Sources/ElisCore/ControlDispatcher+Transcript.swift:5-82`
- Modify: `shared/ElisCore/Sources/ElisCore/ControlTranscript.swift:298-307` (`TranscriptForward.words`)
- Modify: `shared/ElisCore/Sources/elisctlKit/Session+Transcript.swift:9-43`
- Test: `shared/ElisCore/Tests/ElisCoreTests/ControlDispatcherTranscriptTests.swift`, `shared/ElisCore/Tests/elisctlKitTests/SessionTranscriptCommandTests.swift`

**Interfaces:**
- Consumes: Task 3's request fields.
- Produces:
  - `ControlArgs.agent: String?` (the subagent id) and `ControlArgs.detailed: Bool?` (wire name `detailed`: `detail` is taken by the HUD's `String?` second line).
  - `ClaudeTranscriptArguments.agent: String?`, `.detail: Bool`.
  - Refusals: `agent must be a subagent id` (fails `SessionLauncher.plainSessionID`); `antigravity has no subagent transcripts` (agy source with `agent`); agy ignores `detail`.
  - `TranscriptForward.words` appends `--agent=<id>` only when `agent` is set and `--detail` only when `detail` is true.
  - CLI: `elisctl session transcript ... [--agent ID] [--detail]`.

- [ ] **Step 1: Write the failing tests**

```swift
// ControlDispatcherTranscriptTests
@Test func agentMustBeAPlainID() async { var a = args(); a.agent = "../x"; #expect(await error(a) == "agent must be a subagent id") }
@Test func antigravityRefusesAgent() async { /* source agent .antigravity, args.agent "x1" → "antigravity has no subagent transcripts" */ }
@Test func detailAndAgentReachTheReader() async throws { /* fixture with turn_duration and subagents/agent-x1.jsonl: detailed=true shows "turn"; agent "x1" pages the subagent */ }
@Test func defaultPageHasNoTurnItems() async throws { /* phone-shaped request (no detailed) → no item.kind == "turn" */ }
// SessionTranscriptCommandTests
@Test func agentAndDetailBuildTheRequest() throws {
    var args = ControlArgs(); args.agent = "x1"; args.detailed = true
    #expect(try request(["session", "transcript", "--agent", "x1", "--detail"]) == ControlRequest(cmd: .sessionTranscript, target: "active", args: args))
}
@MainActor @Test func forwardWordsAddFlagsOnlyWhenSet() throws {
    let plain = try ControlDispatcher.transcriptArguments(ControlArgs()).get()
    #expect(!TranscriptForward.words(session: "s", paneID: nil, pane: nil, arguments: plain).contains { $0.hasPrefix("--agent") || $0 == "--detail" })
    var args = ControlArgs(); args.agent = "-x"; args.detailed = true
    let words = TranscriptForward.words(session: "s", paneID: nil, pane: nil, arguments: try ControlDispatcher.transcriptArguments(args).get())
    #expect(try request(words) == ControlRequest(cmd: .sessionTranscript, target: "s", args: { var a = args; a.maxBytes = ClaudeTranscript.pageBudget; return a }()))
}
```

(`-x` fails `plainSessionID`; use `x-1` in the forward test if the dispatcher check runs first.)

- [ ] **Step 2: Run to verify they fail**

Run: `cd shared/ElisCore && swift test --filter "ControlDispatcherTranscriptTests|SessionTranscriptCommandTests"`
Expected: FAIL.

- [ ] **Step 3: Implement** the fields, the two checks in `transcriptArguments` (before the pane parse), the agy check in `transcriptResponse`, the request mapping, the words, and an `@Option var agent: String?` plus `@Flag var detail = false` on `Session.Transcript` (`args.detailed = detail ? true : nil`). Extend the discussion line with `[--agent ID] [--detail]`.

- [ ] **Step 4: Run to verify they pass** (same command). Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add shared/ElisCore/Sources shared/ElisCore/Tests
git commit -m "feat(control): session transcript --agent and --detail"
```

### Task 5: `PathFinder`

The canvas plan consumes this for preview cards; Task 7 uses it for the `session.file` scope, so both see the same paths.

**Files:**
- Create: `shared/ElisCore/Sources/ElisCore/PathFinder.swift`
- Test: `shared/ElisCore/Tests/ElisCoreTests/PathFinderTests.swift`

**Interfaces:**
- Produces:
  ```swift
  public enum PathFinder {
      /// Lowercased extensions a preview can show.
      public static let extensions: Set<String>
      /// Absolute (`/…`) and home (`~/…`) paths in `text` with a known extension, as written, first appearance first, no duplicates.
      public static func paths(in text: String) -> [String]
  }
  ```
- Rules: a path starts at the start of `text` or after whitespace or one of `"'`([<=:,`; it runs to whitespace or one of `"'`)]>,`.
  Trailing `.`, `:`, `;` and a `:<line>` or `:<line>:<col>` suffix are dropped. `~` counts only as `~/`; `//`, `://` (URLs) and `~user` never start a path.
  `extensions`: images `png jpg jpeg gif webp heic tiff bmp svg`; text `swift md markdown txt json jsonl yaml yml toml js mjs ts tsx jsx py rb go rs c h cc cpp hpp m mm java kt kts dart sh zsh bash fish html htm css scss xml plist log csv tsv sql conf ini cfg cmake gradle patch diff`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func findsAbsoluteAndHomePathsWithKnownExtensions() {
    #expect(PathFinder.paths(in: "see /w/a.swift and ~/notes.md, then /w/bin/tool") == ["/w/a.swift", "~/notes.md"])
}
@Test func stripsLineSuffixAndTrailingPunctuation() {
    #expect(PathFinder.paths(in: "at /w/a.swift:12:4. Also (/w/b.png).") == ["/w/a.swift", "/w/b.png"])
}
@Test func ignoresURLsAndOtherUsersHomes() {
    #expect(PathFinder.paths(in: "https://x.org/a.png file:///w/c.txt ~bob/d.txt") == [])
}
@Test func findsPathsInsideQuotesAndJSONValues() {
    #expect(PathFinder.paths(in: #"{"file_path":"/w/a.json"} `~/b.txt` '/w/c.log'"#) == ["/w/a.json", "~/b.txt", "/w/c.log"])
}
@Test func dedupesInFirstAppearanceOrder() { #expect(PathFinder.paths(in: "/w/b.md /w/a.md /w/b.md") == ["/w/b.md", "/w/a.md"]) }
@Test func extensionMatchIsCaseInsensitive() { #expect(PathFinder.paths(in: "/w/Shot.PNG") == ["/w/Shot.PNG"]) }
@Test func nonASCIINamesAndSpacesStopAtWhitespace() { #expect(PathFinder.paths(in: "/w/звіт.md /w/my file.txt") == ["/w/звіт.md"]) }
```

- [ ] **Step 2: Run to verify they fail**: `cd shared/ElisCore && swift test --filter PathFinderTests` → FAIL (no `PathFinder`).
- [ ] **Step 3: Implement** with one pass over `text.unicodeScalars`; no regex (Linux Foundation's `NSRegularExpression` is slow on long tool output).
- [ ] **Step 4: Run to verify they pass** (same command). Expected: PASS.
- [ ] **Step 5: Commit**

```bash
git add shared/ElisCore/Sources/ElisCore/PathFinder.swift shared/ElisCore/Tests/ElisCoreTests/PathFinderTests.swift
git commit -m "feat(core): PathFinder finds previewable paths in text"
```

### Task 6: `BoundedFile.readHead` and `SessionFile.read`

**Files:**
- Modify: `shared/ElisCore/Sources/ElisCore/BoundedFile.swift` (after `read`, line 53)
- Create: `shared/ElisCore/Sources/ElisCore/SessionFile.swift`
- Test: `shared/ElisCore/Tests/ElisCoreTests/SessionFileTests.swift`

**Interfaces:**
- Produces:
  ```swift
  extension BoundedFile {
      public struct HeadRead: Sendable, Equatable { public let data: Data; public let size: Int }
      /// The first `maxBytes` of a regular file of any size, through the one descriptor it checked.
      public static func readHead(path: String, maxBytes: Int) -> Result<HeadRead, Failure>
  }
  public struct ControlFileRead: Codable, Sendable, Equatable {
      public var path: String; public var size: Int; public var mimeType: String
      public var data: String?      // base64, images only
      public var text: String?
      public var truncated: Bool?   // nil when whole
  }
  public enum SessionFile {
      public static let textCap = 2 << 20, imageCap = 8 << 20
      /// `path` is absolute and already scope-checked.
      public static func read(path: String, maxBytes: Int?) -> Result<ControlFileRead, ControlResponse>
  }
  ```
- Rules: read the head with limit `min(maxBytes ?? imageCap, imageCap)`; `ImagePage.mimeType(sniffing:)` decides image. An image whose `size` exceeds the limit answers no `data` and `truncated: true`. Otherwise text limit `min(maxBytes ?? textCap, textCap)`: bytes with a NUL in the head, or not UTF-8, answer `mimeType` `application/octet-stream` with no `text`; else `mimeType` `text/plain` and the text clipped with `ClaudeTranscriptItems.clip` (decode `limit + 4` bytes first, as `toolItem` does), `truncated` when `size` exceeds the limit. Failures: missing → `file not found`; `BoundedFile` `.unreadable` → `file is not readable`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func smallTextIsWhole() { /* "hello\n" → text "hello\n", mimeType "text/plain", size 6, truncated nil */ }
@Test func textOverTheCapReturnsItsHead() { /* maxBytes 4 on "abcdefgh" → text "abcd", truncated true, size 8 */ }
@Test func textCutsOnACharacterBoundary() { /* "ab€" with maxBytes 4 → text "ab", no "\u{FFFD}" */ }
@Test func pngIsBase64() { /* 1×1 PNG bytes → mimeType "image/png", Data(base64Encoded: data!) == bytes */ }
@Test func imageOverTheLimitHasNoData() { /* PNG with maxBytes 10 → data nil, truncated true */ }
@Test func binaryIsNotText() { /* [0x00, 0x01] → mimeType "application/octet-stream", text nil */ }
@Test func specialFilesAreRefused() { /* mkfifo path and a directory → "file is not readable"; missing → "file not found" */ }
```

- [ ] **Step 2: Run to verify they fail**: `cd shared/ElisCore && swift test --filter SessionFileTests` → FAIL.
- [ ] **Step 3: Implement** as specified; `readHead` reuses `withDescriptor(path:maxBytes: nil)` and `readFully(fd, offset: 0, count: min(size, maxBytes))`.
- [ ] **Step 4: Run to verify they pass** (same command, plus `--filter "LogTailTests|PageServeFramesTests"` for `BoundedFile`'s callers). Expected: PASS.
- [ ] **Step 5: Commit**

```bash
git add shared/ElisCore/Sources/ElisCore/BoundedFile.swift shared/ElisCore/Sources/ElisCore/SessionFile.swift shared/ElisCore/Tests/ElisCoreTests/SessionFileTests.swift
git commit -m "feat(core): bounded head read and session file previews"
```

### Task 7: Transcript path scope and `session.file` in ElisCore and elisctl


**Files:**
- Create: `shared/ElisCore/Sources/ElisCore/ClaudeTranscriptPaths.swift`
- Create: `shared/ElisCore/Sources/ElisCore/ControlDispatcher+File.swift`
- Create: `shared/ElisCore/Sources/elisctlKit/Session+File.swift`
- Modify: `shared/ElisCore/Sources/ElisCore/ControlProtocol.swift:65-66` (`Command`), `ControlResult` (one field)
- Modify: `shared/ElisCore/Sources/ElisCore/ControlDispatcher.swift:45-48`
- Modify: `shared/ElisCore/Sources/ElisCore/ControlTranscript.swift:267-279` (`ControlTranscriptSource`), and add `FileForward` beside `TranscriptForward`
- Modify: `shared/ElisCore/Sources/ElisCore/AppStore+Agent.swift:66-81` (`Session.transcriptSource` fills `cwd`)
- Modify: `shared/ElisCore/Sources/ElisCore/PageSessionRefusal.swift:6-8`, `HtmlBridge.swift:49-51`
- Modify: `shared/ElisCore/Sources/elisctlKit/PhoneSession.swift:200-201` (phone refusal), `SessionCommands.swift:21`, `SocketClient.swift:309` (human output)
- Test: `shared/ElisCore/Tests/ElisCoreTests/ClaudeTranscriptPathsTests.swift`, `ControlDispatcherFileTests.swift`, `HtmlBridgeTests.swift`, `AppStoreAgentTests.swift`; `shared/ElisCore/Tests/elisctlKitTests/SessionFileCommandTests.swift`, `PhoneLinkSessionTests.swift`

**Interfaces:**
- Consumes: Task 5's `PathFinder.paths(in:)`; Task 6's `SessionFile.read`.
- Produces:
  - `Command.sessionFile = "session.file"`; `ControlResult.file: ControlFileRead?` (nested, as `upload` is; flat `text`/`size` already mean other things).
  - `ControlTranscriptSource.cwd: String?`, init parameter `cwd: String? = nil` last. `Session.transcriptSource` sets it to `paneAgentCwd[resolved]`, else `cwd(for:)` of the resolved pane.
  - `final class ClaudeTranscriptPaths` with `static func normalized(_ path: String, cwd: String?, home: String) -> String?` (expand a leading `~`, join a relative path to `cwd`, nil when relative without `cwd`, then `URL(fileURLWithPath:).standardized.path`, trailing `/` dropped).
  - `extension ClaudeTranscript { public func mentions(_ path: String, sessionID: String) -> Bool }`: `path` is already normalized. The set holds `normalized(found, cwd: nil, home:)` for every `PathFinder` hit in every string leaf of every record (`JSONSerialization` per line, recursive walk) of the lead file, `subagents/agent-*.jsonl` and `subagents/workflows/*/agent-*.jsonl`. Each file's set is cached with the byte offset scanned and extended from there; a file that shrank is rescanned.
  - `public struct SessionFileArguments: Sendable, Equatable { pane: StatusPane?; paneID: String?; path: String; maxBytes: Int? }`
  - `ControlDispatcher.fileArguments(_ args: ControlArgs?) -> Result<SessionFileArguments, ControlResponse>`: `args.path` empty or nil → `session.file needs a path`; `maxBytes <= 0` → `max-bytes must be greater than 0`; scratch → `session.file reads --pane left or right`. Wire reuses `ControlArgs.path` and `.maxBytes`.
  - `ControlDispatcher.fileResponse(_ source: ControlTranscriptSource, _ arguments: SessionFileArguments) -> ControlResponse`, run on `DispatchQueue.global` like `readTranscript`. Order: agy source → `no adapter`; normalize (nil → refuse); `mentions` false → `path is not in this session's transcript`; then `SessionFile.read`. No filesystem call happens before the scope check.
  - The lookup is `actions.transcriptSource`; its `.tooOld` default maps to `the Elis on this host is too old for session.file`.
  - `FileForward.words(session: String, paneID: String?, pane: StatusPane?, arguments: SessionFileArguments) -> [String]`: `["session", "file", "--target", session]` + pane words as `TranscriptForward` + `--max-bytes=N` when set + `["--", path]`.
  - CLI `elisctl session file PATH [--max-bytes N] [--pane P] [--pane-id T] [--target T]`; human output prints `text`, else `<mimeType> <size> bytes`, with ` (truncated)` when set.
  - Refusals elsewhere: `PageSessionRefusal` (`session.file: not available on a page session`), `HtmlBridge.refused` (overlay pages), `PhoneSession.forward` (`session.file is not available from a phone`).

- [ ] **Step 1: Write the failing tests**

```swift
// ClaudeTranscriptPathsTests (fixture as ClaudeTranscriptAgentsTests)
@Test func pathsCoverEveryStringLeafAndSubagentFiles() throws {
    // lead tool_result content mentions "/w/out.log" after 5 000 bytes of filler; agent-x1 mentions "/w/sub.md";
    // subagents/workflows/r1/agent-w1.jsonl mentions "~/notes.txt"
    #expect(reader.mentions("/w/out.log", sessionID: "s1"))
    #expect(reader.mentions("/w/sub.md", sessionID: "s1"))
    #expect(reader.mentions(home + "/notes.txt", sessionID: "s1"))
    #expect(!reader.mentions("/w/other.log", sessionID: "s1"))
}
@Test func appendedRecordsExtendTheSet() throws { /* mention appears only after an append → true on the next call */ }
@Test func fileScopeStandardizesBeforeMatching() {
    #expect(ClaudeTranscriptPaths.normalized("src/../a.swift", cwd: "/w", home: "/h") == "/w/a.swift")
    #expect(ClaudeTranscriptPaths.normalized("~/x", cwd: nil, home: "/h") == "/h/x")
    #expect(ClaudeTranscriptPaths.normalized("a.swift", cwd: nil, home: "/h") == nil)
    #expect(ClaudeTranscriptPaths.normalized("/w/d/../../etc/passwd", cwd: nil, home: "/h") == "/etc/passwd")
}
// ControlDispatcherFileTests (MockControlActions answers transcriptSource with a temp claude dir)
@Test func mentionedFileIsRead() async throws { /* reply.result?.file?.text == "hi" */ }
@Test func unmentionedPathIsRefused() async { #expect(await error(path: "/etc/hosts") == "path is not in this session's transcript") }
@Test func refusalComesBeforeAnyFileAccess() async { /* unmentioned missing path → scope refusal, not "file not found" */ }
@Test func relativePathResolvesAgainstTheSourceCwd() async throws { /* source cwd "/w", path "a.txt", mentioned "/w/a.txt" → read */ }
@Test func argumentChecks() async { /* no path, maxBytes 0, pane scratch → the three exact texts */ }
@Test func antigravityHasNoAdapter() async { /* → "no adapter" */ }
@Test func defaultLookupIsTooOldForSessionFile() async { /* → "the Elis on this host is too old for session.file" */ }
@Test func pageRowRefusesFile() { /* PageSessionRefusal.refusal(.sessionFile on a page) == "session.file: not available on a page session" */ }
@Test func fileResultRoundTripsAndOmitsNil() throws { /* encode ControlResult(file:) has no "data" when nil */ }
// AppStoreAgentTests
@Test func transcriptSourceCarriesTheAgentCwd() { /* paneAgentCwd[.left] = "/w/tree" → source.cwd == "/w/tree"; absent → effectiveCwd */ }
// HtmlBridgeTests: add "session.file" to the refused-commands list case.
// SessionFileCommandTests
@Test func fileBuildsRequest() throws {
    var args = ControlArgs(pane: "right"); args.path = "-odd.txt"; args.maxBytes = 4096
    #expect(try request(["session", "file", "--pane", "right", "--max-bytes", "4096", "--", "-odd.txt"]) == ControlRequest(cmd: .sessionFile, target: "active", args: args))
}
@MainActor @Test func fileForwardWordsParse() throws { /* FileForward.words(...) parses back to the same request */ }
@Test func humanOutputPrintsTextOrKind() { /* text → text; image → "image/png 12 bytes (truncated)" */ }
// PhoneLinkSessionTests: extend the refused-commands loop with "session.file".
```

- [ ] **Step 2: Run to verify they fail**

Run: `cd shared/ElisCore && swift test --filter "ClaudeTranscriptPathsTests|ControlDispatcherFileTests|AppStoreAgentTests|HtmlBridgeTests|SessionFileCommandTests|PhoneLinkSessionTests"`
Expected: FAIL.

- [ ] **Step 3: Implement** the types and wiring above. In `PhoneSession.forward`, the refusal becomes: `phone.*` for `phone.` commands, else `cmd` for `session.attach` and `session.file`. Get `home` from `FileManager.default.homeDirectoryForCurrentUser.path` at the call site, not inside `normalized`.

- [ ] **Step 4: Run to verify they pass** (same command, plus `--filter ControlProtocolTests`). Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add shared/ElisCore/Sources shared/ElisCore/Tests
git commit -m "feat(control): session.file reads files the session's transcript mentions"
```

### Task 8: Mac routing for attached and server rows

**Files:**
- Modify: `macos/Elis/Control/ControlServer+Transcript.swift:18-66`
- Modify: `macos/Elis/Control/ControlServer+RemoteActions.swift:14-15, 30, 132-133`
- Modify: `macos/Elis/Control/ControlServer.swift:642, 646, 746`
- Test: `macos/ElisTests/ControlServerTranscriptTests.swift`

**Interfaces:**
- Consumes: `FileForward.words`, `ControlDispatcher.fileArguments`, `Command.sessionFile`, Task 4's flags in `TranscriptForward.words`.
- Produces:
  - `RemoteRoute.transcript(host: String, row: UUID, words: [String], command: Command)`; `runTranscript(host:row:words:command:)` names `command.rawValue` in its too-old text and checks `reply.refusesUnknown(command)`.
  - `func fileRoute(_ request: ControlRequest) -> RemoteRoute?`, beside `transcriptRoute`, sharing one private helper for row/host resolution, `pageCompanionRefusal` and the attached pane-token mapping.
  - `static let fileReadDeadline: TimeInterval = 30` on `ControlServer`, used for `session.file` (an 8 MiB image is about 10.7 MiB of base64 on one ssh line); transcripts keep `remoteTreeDeadline`.
  - `.sessionFile` joins `waitsOnNetwork`, `leavesWindowsUnchanged` and the "control dispatcher did not handle" list; `remoteRoute` sends it to `fileRoute`.

- [ ] **Step 1: Write the failing tests** in `ControlServerTranscriptTests` (the `Runner` also records lines containing `session file`):

```swift
func testAttachedRowForwardsFileWithPathAfterDoubleDash() async throws {
    runner.reply = #"{"ok":true,"result":{"file":{"path":"/w/a.txt","size":2,"mimeType":"text/plain","text":"hi"}}}"#
    let row = try attachedRow()
    var args = ControlArgs(paneID: row.paneIdentity.uuidString); args.path = "/w/a.txt"
    let reply = await server.dispatch(ControlRequest(cmd: .sessionFile, target: row.id.uuidString, args: args))
    XCTAssertEqual(reply.result?.file?.text, "hi")
    XCTAssertTrue(Runner.line(try XCTUnwrap(runner.reads.first)).contains("session file --target origin-1 --pane-id=\(originLeft.uuidString) -- /w/a.txt"))
}
func testServerRowForwardsFile() async throws { /* server row → "session file --target <rowID>" on the pooled path */ }
func testOriginTooOldForFileIsNamed() async throws { /* unknown-command reply → "the Elis on buildbox is too old for session.file" */ }
func testOriginRefusingAgentFlagIsTooOld() async throws {
    runner.status = 64; runner.stderr = "Error: Unknown option '--agent'"
    var args = ControlArgs(); args.agent = "x1"
    let reply = await server.dispatch(ControlRequest(cmd: .sessionTranscript, target: try attachedRow().id.uuidString, args: args))
    XCTAssertEqual(reply.error, "the Elis on buildbox is too old for session.transcript")
}
func testAttachedTranscriptForwardsAgentAndDetail() async throws { /* line contains "--agent=x1" and "--detail" */ }
func testLocalRowFileAnswersNoAdapterWithoutClaude() async throws { /* local session, no agent → "no adapter" */ }
```

- [ ] **Step 2: Run to verify they fail**

Run: `cd macos && ./scripts/setup.sh && xcodegen generate && xcodebuild test -project Elis.xcodeproj -scheme ElisTests -destination 'platform=macOS' -derivedDataPath build/DerivedData -only-testing:ElisTests/ControlServerTranscriptTests`
Expected: FAIL (compile error on `.sessionFile` routing or assertions).

- [ ] **Step 3: Implement** as in Interfaces.
- [ ] **Step 4: Run to verify they pass** (same command). Expected: all `ControlServerTranscriptTests` PASS. Then run `lsappinfo list | grep -A4 elis.debug` and handle leftovers per CLAUDE.md.
- [ ] **Step 5: Commit**

```bash
git add macos/Elis/Control macos/ElisTests/ControlServerTranscriptTests.swift
git commit -m "feat(mac): route session.file and transcript flags to a row's host"
```

### Task 9: elis-server serves `session.file`; Linux names it unported

**Files:**
- Modify: `server/Sources/ElisServerKit/ServerCommandPolicy.swift:23`
- Modify: `linux/src/core/commands.cpp:33-60` (`unsupportedReason`)
- Test: `server/Tests/ElisServerTests/ServerCommandPolicyTests.swift`, `server/Tests/ElisServerTests/ServerActionsSessionsTests.swift`, `linux/tests/test_core.cpp:2334-2347`

The Linux app has no remote or attached rows, so nothing there forwards `session.file` to an elis-server.
It answers `session.file is not supported on this platform (the agent canvas is not ported yet)`.

**Interfaces:**
- Consumes: Task 7 (the server's `transcriptSource` already calls `Session.transcriptSource`, which now fills `cwd`).

- [ ] **Step 1: Write the failing tests**

```swift
@Test func fileIsServed() { #expect(ServerCommandPolicy.refusal(.sessionFile) == nil) }
@Test func serverReadsAFileItsTranscriptMentions() async throws {
    // as serverAnswersTranscriptFromItsClaudeDir, with the prompt naming <scratch>/a.txt, which holds "hi"
    var args = ControlArgs(); args.path = scratch + "/a.txt"
    let reply = await harness.actions.serve(ControlRequest(cmd: .sessionFile, target: session.id.uuidString, args: args))
    #expect(reply.result?.file?.text == "hi")
}
@Test func serverRefusesAnUnmentionedFile() async throws { /* → "path is not in this session's transcript" */ }
```

```cpp
// test_core.cpp absentFeaturesAndArgumentRules
absent << "session.file";
```

- [ ] **Step 2: Run to verify they fail**: `cd server && swift test --filter "ServerCommandPolicyTests|ServerActionsSessionsTests"` → FAIL.
- [ ] **Step 3: Implement**: add `.sessionFile` to `served`; add `{"session.file", "the agent canvas is not ported yet"}` to Linux `absent`.
- [ ] **Step 4: Run to verify they pass** (same command). Expected: PASS.
  On Linux (`linux/README.md`): `cmake --build build && ctest --test-dir build` → PASS.
- [ ] **Step 5: Commit**

```bash
git add server linux/src/core/commands.cpp linux/tests/test_core.cpp
git commit -m "feat(server): serve session.file"
```

### Task 10: Docs, skill, parity and gates

**Files:**
- Modify: `site/commands.html:1632-1680` (`session transcript` block: `--agent`, `--detail`, the new fields, `meta.cost`, `agentId`, `turn`; a new `session file` block after it)
- Modify: `site/docs.html:2530-2540` (the transcript section: subagent paging, `--detail`, and `session file` with its scope, caps and refusals; remote hosts)
- Modify: `plugins/elis/skills/elis/SKILL.md:471` (one line each for `--agent/--detail` and `session file`), `plugins/elis/skills/elis/reference.md:809-837`, `plugins/elis/skills/elis/linux.md`
- Modify: `PARITY.md` (Mac only: `session.file`, which Linux refuses as not ported; the Linux elisctl lacks `--agent`/`--detail`, which the Linux app serves through `ElisBridge`)
- Modify: `.claude/rules/control-api.md:205-207` (catalog: `.file`), `:1638-1688` (Claude transcript: agent pages, `detail`, `fileRoute`, `fileReadDeadline`, the scope set, the read-back exemption for both commands)

- [ ] **Step 1: Write the docs** with the exact flag names, refusal texts and caps from Tasks 4-8. Keep each addition to the surrounding entries' length; no command count anywhere.
- [ ] **Step 2: Run the gates once**

Run: `cd macos && make lint && scripts/test.sh && make test-app && scripts/build.sh`
Expected: zero SwiftLint findings; every suite passes; Release build succeeds.
Then: `lsappinfo list | grep -A4 elis.debug` and handle leftovers per CLAUDE.md.

- [ ] **Step 3: Commit**

```bash
git add site plugins PARITY.md .claude/rules/control-api.md
git commit -m "docs: session.file and session transcript --agent/--detail"
```
