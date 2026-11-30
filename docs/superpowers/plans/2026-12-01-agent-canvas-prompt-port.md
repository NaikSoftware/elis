# Agent Canvas Prompt Port Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** ElisCore reads Claude Code's screen and its prompt dialogs, matches a dialog to a pending call, and turns an
answer into the same gated key sequence the phone sends, held to the phone's Dart code by shared golden vectors.

**Architecture:** A line-for-line Swift port of the phone's `grid.dart`, `claude_screen.dart`, `prompt_dialog.dart`,
`prompt_match.dart`, `card_steps.dart`, `card_checks.dart` and the step runner of `write_gate.dart` into ElisCore.
The Dart code stays the reference: a new Dart test generates `shared/fixtures/claude-screen-vectors.json` from it
and fails when the phone's output drifts from the file; the Swift tests read the same file and must agree.
The captures stay in `mobile/test/fixtures/grid/` (one copy); the vectors name them and inline only synthetic grids.

**Tech Stack:** Swift 6 ElisCore (complete concurrency checking, Swift Testing, `Regex`), Dart/Flutter tests,
Zig 0.16 for the zmx patch (`zmx screen --vt`, the canvas's styled cell source).

**Spec:** `docs/superpowers/specs/2026-11-30-agent-canvas-design.md`, section Interaction (and Mac architecture,
"`PromptKeys` maps prompts to keys"). Mac canvas UI, transcript fields, `session.file` and `session.view` are other plans.

## Global Constraints

- "The phone keeps its Dart code; both are held together by shared golden vectors in `shared/` (screen grids in, prompt and
  keys out), the precedent being the phone link vectors." `mobile/lib/` does not change; `mobile/test/` gains one test.
- "ElisCore has no AppKit/SwiftUI/CoreGraphics." Every new type is `Sendable`; no `@MainActor`.
- `ElisCore` public symbols have a downstream consumer (agterm-linux): add, never rename or narrow existing ones.
- New public names must not collide with SwiftUI/AppKit in the app target: never `Grid`, `Cell`, `Prompt`.
- Lint: 200-column lines, 1000-line files, 800-line types, `make lint` zero findings.
- Port faithfully: the vectors are the oracle. Where Swift and Dart differ (offsets, regex classes), make Swift match Dart.
- No control command, CLI or docs page: this is a library the canvas plan consumes. The only docs are one line in
  `.claude/rules/control-api.md` next to the phone link vectors, one line in `mobile/test/fixtures/grid/README.md`,
  and the `0008` bullet in `macos/scripts/zmx-patches/README.md`.
- A zmx patch builds for macOS and for Linux musl (`scripts/setup-zmx-linux.sh`), and runs `zig build test` with `zig@0.16`.
- Never execute `elis`/`elisctl` against the default socket, never launch or quit the app.
- `mobile/` gates: `flutter analyze --no-pub` and `flutter test --no-pub`. If the local Flutter SDK does not satisfy
  `pubspec.yaml`'s `sdk: ^3.13.7`, set a temporary `sdk:` constraint, run `flutter pub get`, and restore
  `pubspec.yaml` and `pubspec.lock` before every commit.

## Port rules (apply in every Swift task)

- **Offsets.** Dart string lengths and match offsets are UTF-16 code units, and the Dart code uses them as cell indexes
  (`digitCol`, `textCol`, `lead`, `_cells(row)[digitCol]`). Compute every such column as `String.utf16.count` of the
  prefix and index the spacer-free cell array with it, as Dart does.
- **Regex.** Dart `\w` and `\d` are ASCII; Dart `\s` and `trim()` include U+00A0. Build every pattern through one internal
  helper `ScreenGrid.regex(_ pattern: String) -> Regex<AnyRegexOutput>` that applies
  `.matchingSemantics(.unicodeScalar).asciiOnlyWordCharacters().asciiOnlyDigits()`, plus `.anchorsMatchLineEndings()`
  when asked (`_plan`'s heading pattern is `multiLine`). Convert match ranges to UTF-16 offsets.
  Compile each pattern once per file in a `private let` global; if this toolchain's `Regex` is not `Sendable`, mark it
  `nonisolated(unsafe)` (it is immutable).
- **U+00A0.** `grid.dart`'s `text`, `bright` and `plain` all replace U+00A0 with a space (the `' '` literals are NBSP).
- **Comments.** Keep the Dart file's one-line why-comments and `shortcut:` comments with their code; add none.

## Cell source (decided: zmx, Tasks 6–8)

The canvas reads a pane's styled grid from its zmx daemon:
`ZmxClient.styledScreen(name:)` on the Mac, the `ZmxRunner` equivalent on elis-server, or `ControlAttach.screen + ["--vt"]`
for attached and server rows. Each returns a `ZmxScreen` whose `grid` is a coloured `ScreenGrid`. The canvas passes that grid
to `ClaudeScreen.read`, `PromptState.read` and `PromptGate.run(read:)`.
Rule: a zmx-backed pane gives a coloured grid. A pane without zmx (Fresh shells mode), an older zmx without `--vt`,
or a failed read gives a text grid (`ScreenGrid(text:)` from `ghostty_surface_read_text`). A text grid is always
`.unmatched`, so the prompt buttons show "answer in the terminal".

Why zmx (background, found 2026-12-01). No host-side code made a styled grid; the phone styles its cells itself:
- Host: `PhoneLinkTerminal` (`shared/ElisCore/Sources/elisctlKit/PhoneLinkTerminal.swift`) gets `ControlAttach`
  (`ElisCore/PhoneAttach.swift`) from `session.attach`. It runs `argv`, a viewer `zmx attach` of the pane (over ssh when
  `remote`), on a pty and sends the raw VT bytes as DATA frames.
  `ControlAttach.screen` runs `zmx screen`, which `ZmxScreen` (`ElisCore/ZmxLead.swift:119`) parses as size, cursor and
  **plain** text (`serializeScreenText` uses `ghostty_vt.formatter` `.plain`; zmx patch 0001).
- Phone: `TermSession` feeds those bytes to `Vt` (`mobile/lib/terminal/vt.dart`), a Dart FFI binding of
  `mobile/native/vtshim.c` over unpatched libghostty-vt. `Vt.snapshot()` gives the `VtCell`s with fg and flags, and
  `Grid.of(snapshot)` wraps them.
- Mac: the app links GhosttyKit (embedded apprt). Its `ghostty.h` exports only `ghostty_surface_read_text` and
  `ghostty_surface_read_selection`, with no cell styles, and the app does not link libghostty-vt.

The rejected options were a Mac-side libghostty-vt plus shim on a viewer attach stream (a new native artifact and one
pty per canvas) and a ghostty patch that exports styled cells (it changes the pinned core).

## Review Focus

- A text-only grid (no SGR, as `ghostty_surface_read_text` gives the Mac): option descriptions join labels, so the state
  must be `.unmatched`, never a wrong `.matched` card. Test: `textGridsNeverMatch` (Task 5).
- Ukrainian and astral (emoji) labels: UTF-16 offsets must agree with Dart, labels must read whole.
  Test: the `card-ask-single-uk-45` vector grid (Task 1) and `ukrainianLabelsReadWhole` (Task 4).
- A dialog on screen before its `tool_use` reaches the transcript (an empty `pending`): no keys may be offered.
  Test: `dialogWithoutPendingIsUnmatched` (Task 5).
- An MCP argument that is an object: Swift's `JSONValue` loses key order, Dart's `jsonEncode` keeps it. The port must fail
  safe (no anchor), never anchor a different call. Test: `dartJSONMatchesJsonEncode` (Task 5).
- A multi-line answer into a pane without bracketed paste would submit early; an Esc followed by a key within 100 ms
  reads as Alt+key. Tests: `multilinePasteWithoutBracketedPasteStops`, `escapeGapDelaysTheNextWrite` (Task 10).
- An old daemon or an old zmx client that does not know `--vt` and prints plain text would read as a coloured grid with no
  styles, so descriptions would join labels with `colours: true`. The 7th header field marks a styled reply; without it
  the reader falls back to a text grid. Tests: `oldZmxReplyIsNotStyled` (Task 7), `screenWithoutVtFlagIsPlain` (Task 6).

---

### Task 1: Shared vectors generated from the phone

**Files:**
- Create: `mobile/test/claude_screen_vectors_test.dart`
- Create: `shared/fixtures/claude-screen-vectors.json` (generated)
- Modify: `.claude/rules/control-api.md` (after line 453, the phone link vectors line)
- Modify: `mobile/test/fixtures/grid/README.md` (one line under the title)

**Interfaces:**
- Produces: the vector file every Swift task reads. Schema (all keys always present; `null` where Dart has null):

```json
{
  "captures": "mobile/test/fixtures/grid",
  "pending": { "card-bash": [ /* <set>.pending.json, verbatim */ ] },
  "grids": [
    {
      "name": "card-bash-45",
      "file": "card-bash-45.ansi",          // or "lines": ["…"] (a Grid.text grid) or "ansi": "…" (inline capture)
      "rows": { "4": "  plain text" },     // optional, after decode: these rows replaced by unstyled cells
      "retext": [["from", "to"]],          // optional, after rows: fake_claude.dart's retext, applied in order
      "colours": true,                      // false: Grid.text of the decoded rows' text(r), one per line
      "screen": { "bottomStack": false, "dialog": true, "idle": false, "agy": false, "busy": false,
                  "input": null, "inputRows": null, "draft": "", "pastePlaceholder": false,
                  "working": null, "waiting": null, "limit": null, "queued": [], "statusRows": [],
                  "streaming": null, "interrupted": null, "mode": null, "modeText": null, "shells": 0,
                  "workflows": [ { "name": "", "progress": null, "count": null, "elapsed": null, "detail": "", "running": true } ] },
      "dialog": null | { "top": 0, "header": "", "body": "", "boxed": "", "question": "", "footer": "",
                         "review": false, "preview": false, "answers": [], "reviewQuestions": [],
                         "options": [ { "number": 1, "label": "Yes", "checked": null, "cursor": true,
                                        "belowRule": false, "row": 0, "lastRow": 0 } ] },
      "anchors": ["card-bash#0"],          // every "<set>#<index>" call with anchored(dialog, call); [] without a dialog
      "state": { "kind": "none" } | { "kind": "unmatched" }
             | { "kind": "matched", "call": "card-bash#0", "prompt": "permission", "question": null }
    }
  ],
  "matches": [                             // matchPrompt over an explicit call list: the one-hit rule; match = call id
    { "grid": "card-bash-45", "calls": ["card-bash#0", "mut-twoMatchesGoToPanel#0"], "match": null }
  ],
  "answers": [
    { "grid": "card-bash-45", "call": "card-bash#0", "answer": { "kind": "option", "label": "Yes" },
      "error": false, "writes": [ { "text": "1" } ],   // or { "key": "enter" } or { "paste": "…" }
      "ready": ["0100…"], "done": ["1000…"] }           // per step: one char per probe grid, 1 true, 0 false
  ]
}
```

- `inputRows` is `[firstInputRow, closingRuleRow]`; `streaming` is `[start, end]` inclusive; `mode` is the `ClaudeMode` name.
- Answer kinds: `{"kind":"ask","questions":[{"labels":[],"other":null,"notes":null}]}`, `{"kind":"discuss"}`,
  `{"kind":"cancel"}`, `{"kind":"option","label":…}`, `{"kind":"note","yes":true,"text":…}`, `{"kind":"planChange","text":…}`.
- **Probe grids** of an answer: every grid whose name ends with the start grid's `-<width>` suffix, in `grids` order.

- [ ] **Step 1: Write the generator test**

`test('sharedVectorsMatchThePhone', …)` builds the map above and compares it with the file:
`expect(jsonDecode(File('../shared/fixtures/claude-screen-vectors.json').readAsStringSync()), jsonDecode(jsonEncode(built)))`.
With `Platform.environment['UPDATE_VECTORS'] == '1'` it first writes the file with `JsonEncoder.withIndent(' ')`.
It uses only public phone code: `gridFromAnsi` (`test/support/ansi.dart`), `Grid.text`, `ClaudeScreen.read`,
`PromptDialog.read`, `anchored`, `matchPrompt`, `cardSteps`, `PendingCall.fromJson`, and `sent`'s write shapes.

Grids, in this order:
1. Every `*.ansi` capture, sorted by name, `colours: true`.
2. Every `*.txt` capture (`card-ask-multi-82`, `card-bash-82`) as `Grid.text`, `colours: false`.
3. A `~text` twin of every `*.ansi` capture (`card-bash-45~text`), `colours: false`.
4. `card-ask-single-uk-45`: the `card-ask-single-45` capture inlined as `ansi` with `North Cape` → `Північ 🍎` and
   `Island tower` → `Острів`; its pending set `card-ask-single-uk` is `card-ask-single`'s with the same replacements.
5. The hand-made grids of the phone's tests, named after the test (`~2`, `~3` when one test has several):
   - `claude_screen_test.dart`: every `Grid.text` literal (`blankGridIsNotADialog`, `antigravityPermissionDialogIsADialog`,
     `antigravityBackgroundTasksAndQueuedFooterKeepTheStack`, the three `claudeWorkflow*` tests, `unknownModeLineHasNoMode`);
     `toolCallIsNotStreamingText` and `collapsedCallGroupIsNotStreamingText` as `file` + `rows`;
     `staleLimitAboveTheConversationIsGone` and `spinnerAboveTheConversationIsNotWorking` as inline `ansi`.
   - `prompt_dialog_test.dart`: every `Grid.text` literal (`numberAwayFromTheDigitColumnIsText`).
   - `prompt_match_test.dart`: `mcpShortValueDoesNotAnchorABashDialog`'s `lant1rn` grids, as inline `ansi`, named
     `lant1rn-45` and `lant1rn-100`.
   - `card_steps_test.dart`: each `_review(...)` grid as `lines`, named `review-<test>-45`; each `retext(...)` grid as
     `file` + `retext`, named `retext-<test>-<width>`; the `Skip this item` grid of `discussNeedsItsLabel` as inline `ansi`.
     The `-<width>` suffix makes them probe grids, so the paste and note steps' `done` checks see a positive grid.

Pending sets beyond the captures: every call `prompt_match_test.dart` builds with `_call(name, edit)`, with the edit copied
verbatim, as a one-call set `mut-<test>` (`~2` when a test builds several). The cross-product in `anchors` then pins each
near miss. `matches` holds every multi-call `matchPrompt` of that file (`twoMatchesGoToPanel`, `parallelBatchPicksTheShownCall`,
`bashPrefixCommandDoesNotMatch`, the two-call case of `subagentHeaderNamesTypeOrName`) at both widths.

A grid's pending set: its name without the trailing `-<digits>` (and `~text`), else its own name, else none (`[]`).
`state`: `none` when `PromptDialog.read` is null; `unmatched` when `!g.colours` or `matchPrompt(d, set)` is null;
else `matched`. This is `promptCardBuilder`'s rule in `prompt_ledger.dart` without the ledger.

Answers, for every `colours: true` grid whose state is `matched` with call `C` and kind `K`:
- `ask`, with `qs = C.input.questions` and `n` each question's option count:
  for `k` in `0..<max(n)`, every question answers `labels: [option[min(k, n-1)].label]`;
  every question `other: "a spare lens"`; every multi question `labels: [option 0, option 2 when n > 2]` (others option 0);
  when a question has a preview, it answers `labels: [option 0], notes: "keep it short"` (others option 0);
  every question `other: "  "` (an error); `discuss`; `cancel`.
- `permission`: `option` for each numbered dialog label; `note` yes `"be careful"`; `note` no `"use ls -la"`.
- `plan`: `option` for each numbered dialog label; `planChange` `"make it shorter"`.
An `ArgumentError` from `cardSteps` records `"error": true` with empty `writes`, `ready`, `done`.
A probe that throws is a phone bug: stop and report it, never record it.

- [ ] **Step 2: Run it to verify it fails**

Run (in `mobile/`): `flutter test --no-pub test/claude_screen_vectors_test.dart`
Expected: FAIL, the vector file does not exist.

- [ ] **Step 3: Generate the file**

Run: `UPDATE_VECTORS=1 flutter test --no-pub test/claude_screen_vectors_test.dart`, then the same without `UPDATE_VECTORS`.
Expected: PASS. Check the file: no `card-*.ansi` capture has `"dialog": null` (as `prompt_dialog_test.dart:176` asserts); at least one answer
of each kind has non-empty `writes`; `card-ask-single-uk-45` is `matched`; at least one grid has non-empty `workflows`,
one a non-null `waiting`, one a non-null `limit`, and one a non-null `streaming`; some `done` string of a `paste` step has a `1`.

- [ ] **Step 4: Document the contract**

`control-api.md`: one line, "`shared/fixtures/claude-screen-vectors.json` holds Claude screen, prompt and key vectors,
generated by `mobile/test/claude_screen_vectors_test.dart` (`UPDATE_VECTORS=1`) and read by ElisCore's tests."
`README.md`: one line saying the shared vectors read these captures, so a changed capture needs a regenerated vector file.

- [ ] **Step 5: Analyze and commit**

Run: `flutter analyze --no-pub` (in `mobile/`). Expected: `No issues found!`
```bash
git add mobile/test/claude_screen_vectors_test.dart shared/fixtures/claude-screen-vectors.json .claude/rules/control-api.md mobile/test/fixtures/grid/README.md
git commit -m "test(mobile): shared Claude screen and prompt key vectors generated from the phone"
```

---

### Task 2: `ScreenGrid` and the vector loader

**Files:**
- Create: `shared/ElisCore/Sources/ElisCore/ScreenGrid.swift`
- Create: `shared/ElisCore/Tests/ElisCoreTests/ScreenVectors.swift` (test support: loader and ANSI decoder)
- Test: `shared/ElisCore/Tests/ElisCoreTests/ScreenGridTests.swift`

**Interfaces:**
- Produces:
```swift
public struct ScreenCell: Sendable, Equatable {
    public var text: String          // the grapheme cluster, "" for an empty cell
    public var fg: Int?              // nil: default colour; compared for equality only
    public var bold: Bool, faint: Bool, spacer: Bool   // spacer: right half of a wide character
    public init(_ text: String, fg: Int? = nil, bold: Bool = false, faint: Bool = false, spacer: Bool = false)
}
public struct ScreenRows: Sendable, Equatable { public var start: Int; public var end: Int }
public struct ScreenGrid: Sendable, Equatable {
    public let rows: [[ScreenCell]]
    public let colours: Bool         // false: no SGR, as session.text or ghostty_surface_read_text gives
    public init(rows: [[ScreenCell]], colours: Bool = true)
    public init(text: String)        // one cell per Unicode scalar per line, colours false (Dart Grid.text)
    public func text(_ row: Int) -> String     // spacers skipped, "" cells as " ", NBSP → space, trailing blanks trimmed
    public func bright(_ row: Int) -> String   // faint cells as spaces
    public func plain(_ row: Int) -> String    // faint or (colours && fg != nil) cells as spaces
    public var blank: Bool
    public static func norm(_ s: String) -> String   // every whitespace removed
    static func regex(_ pattern: String, multiline: Bool = false) -> Regex<AnyRegexOutput>   // internal, see Port rules
}
```
- Test support (internal to the test target), used by Tasks 3–5, 7, 9 and 10:
```swift
enum ScreenVectors {
    static func load() throws -> Vectors            // decodes ../../../fixtures/claude-screen-vectors.json from #filePath
    static func grid(_ entry: Vectors.Grid) throws -> ScreenGrid   // file / lines / ansi, then rows, retext, colours
    static func retext(_ g: ScreenGrid, _ from: String, _ to: String) throws -> ScreenGrid   // port of fake_claude.dart retext
    static func capture(_ name: String) throws -> ScreenGrid       // mobile/test/fixtures/grid/<name>.ansi
    static func ansi(_ capture: String) -> ScreenGrid               // port of test/support/ansi.dart gridFromAnsi
    static func pending(_ ref: String, in v: Vectors) throws -> ControlTranscriptPending   // "set#index"
}
```
Captures resolve from `#filePath` as `../../../../mobile/test/fixtures/grid/`. `Vectors` mirrors Task 1's schema as `Decodable`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func ansiCaptureKeepsDimCells() throws {
    let g = try ScreenVectors.capture("idle-placeholder-45")
    let r = try #require(g.rows.indices.last { g.text($0).hasPrefix("❯ ") })
    #expect(g.text(r).hasPrefix("❯ Try"))
    #expect(g.bright(r).trimmingCharacters(in: .whitespaces) == "❯")
}
@Test func textGridHasNoColours() {
    let g = ScreenGrid(text: "a\n❯ hi")
    #expect(!g.colours)
    #expect(g.bright(1) == "❯ hi")
}
@Test func normDropsAllWhitespace() { #expect(ScreenGrid.norm(" a b\n c \u{00A0}") == "abc") }
@Test func nbspReadsAsSpace() { #expect(ScreenGrid(text: "❯\u{00A0}hi").text(0) == "❯ hi") }
@Test func everyVectorGridLoads() throws {
    let v = try ScreenVectors.load()
    #expect(v.grids.count >= 171)   // 84 captures, 84 ~text twins, 2 .txt, the uk grid
    for entry in v.grids { _ = try ScreenVectors.grid(entry) }
}
```

- [ ] **Step 2: Run them to verify they fail**

Run (in `shared/ElisCore`): `swift test --filter ScreenGridTests`
Expected: FAIL to compile, `ScreenGrid` is not defined.

- [ ] **Step 3: Port `mobile/lib/chat/grid.dart` to `ScreenGrid.swift` and `test/support/ansi.dart` to `ScreenVectors.swift`**

`ansi(_:)` keeps bold (SGR 1), faint (2), resets (0, 22, 39), palette fg 30–37 and 90–97, and 38;5 / 38;2 as Dart encodes them.

- [ ] **Step 4: Run them to verify they pass**

Run: `swift test --filter ScreenGridTests`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add shared/ElisCore/Sources/ElisCore/ScreenGrid.swift shared/ElisCore/Tests/ElisCoreTests/ScreenVectors.swift shared/ElisCore/Tests/ElisCoreTests/ScreenGridTests.swift
git commit -m "feat(core): ScreenGrid, a styled terminal grid for reading Claude's screen"
```

---

### Task 3: `ClaudeScreen`

**Files:**
- Create: `shared/ElisCore/Sources/ElisCore/ClaudeScreen.swift`
- Test: `shared/ElisCore/Tests/ElisCoreTests/ClaudeScreenTests.swift`

**Interfaces:**
- Consumes: `ScreenGrid`, `ScreenRows` (Task 2).
- Produces:
```swift
public enum ClaudeMode: String, Sendable { case manual, acceptEdits, plan, auto, bypass }
public struct ClaudeWorkflow: Sendable, Equatable {
    public var name: String; public var progress: Double?; public var count: String?; public var elapsed: String?
    public var detail: String; public var running: Bool
}
public struct ClaudeScreen: Sendable, Equatable {
    public var agy: Bool, bottomStack: Bool, busy: Bool, pastePlaceholder: Bool
    public var input: String?, draft: String, working: String?, waiting: String?, limit: String?, modeText: String?
    public var inputRows: ScreenRows?      // first input row, closing rule row
    public var streaming: ScreenRows?      // inclusive
    public var interrupted: Int?, mode: ClaudeMode?, shells: Int
    public var queued: [String], statusRows: [Int], workflows: [ClaudeWorkflow]
    public var dialog: Bool { get }        // !blank && !bottomStack
    public var idle: Bool { get }          // bottomStack && !busy
    public static func read(_ grid: ScreenGrid) -> ClaudeScreen
}
```
`promptOptions(_:)` from `mobile/lib/screens/prompt.dart` ports as a `private static` helper here (only `_agyInputBox` uses it).

- [ ] **Step 1: Write the failing tests**

```swift
@Test func screenMatchesThePhone() throws {
    let v = try ScreenVectors.load()
    for entry in v.grids {
        let s = ClaudeScreen.read(try ScreenVectors.grid(entry))
        #expect(VectorScreen(s) == entry.screen, "\(entry.name)")   // VectorScreen: test-side mirror, progress within 1e-9
    }
}
@Test func limitBanner() throws {
    #expect(ClaudeScreen.read(try ScreenVectors.capture("limit-45")).limit?.contains("Usage limit reached") == true)
}
```

- [ ] **Step 2: Run them to verify they fail**

Run: `swift test --filter ClaudeScreenTests`
Expected: FAIL to compile, `ClaudeScreen` is not defined.

- [ ] **Step 3: Port `mobile/lib/chat/claude_screen.dart` to `ClaudeScreen.swift`**

- [ ] **Step 4: Run them to verify they pass**

Run: `swift test --filter ClaudeScreenTests`
Expected: PASS. A failure names the grid; diff that grid's fields against the vector before changing code.

- [ ] **Step 5: Commit**

```bash
git add shared/ElisCore/Sources/ElisCore/ClaudeScreen.swift shared/ElisCore/Tests/ElisCoreTests/ClaudeScreenTests.swift
git commit -m "feat(core): ClaudeScreen reads Claude Code's live state from a grid, as the phone does"
```

---

### Task 4: `PromptDialog`

**Files:**
- Create: `shared/ElisCore/Sources/ElisCore/PromptDialog.swift`
- Test: `shared/ElisCore/Tests/ElisCoreTests/PromptDialogTests.swift`

**Interfaces:**
- Consumes: `ScreenGrid` (Task 2).
- Produces:
```swift
public struct DialogOption: Sendable, Equatable {
    public var number: Int?      // nil for Submit, Next and an unnumbered "Chat about this"
    public var label: String     // joined across wraps, without the preview box and the "[ ]" mark
    public var checked: Bool?    // "[ ]" false, "[✔]" true, nil without a box
    public var cursor: Bool, belowRule: Bool
    public var row: Int, lastRow: Int
}
public struct PromptDialog: Sendable, Equatable {
    public var top: Int
    public var header: String, body: String, boxed: String, question: String, footer: String
    public var options: [DialogOption]
    public var review: Bool, preview: Bool
    public var answers: [String], reviewQuestions: [String]
    public var cursorOption: DialogOption? { get }
    public func numbered(_ label: String) -> DialogOption?
    public static func read(_ grid: ScreenGrid) -> PromptDialog?
}
```

- [ ] **Step 1: Write the failing tests**

```swift
@Test func dialogMatchesThePhone() throws {
    let v = try ScreenVectors.load()
    for entry in v.grids {
        #expect(PromptDialog.read(try ScreenVectors.grid(entry)).map(VectorDialog.init) == entry.dialog, "\(entry.name)")
    }
}
@Test func ukrainianLabelsReadWhole() throws {
    let v = try ScreenVectors.load()
    let entry = try #require(v.grids.first { $0.name == "card-ask-single-uk-45" })
    let d = try #require(PromptDialog.read(try ScreenVectors.grid(entry)))
    #expect(d.options.compactMap { $0.number == nil ? nil : $0.label }.prefix(3)
        == ["Північ 🍎", "Harbour light on the long southern breakwater", "Острів"])
}
```

- [ ] **Step 2: Run them to verify they fail**

Run: `swift test --filter PromptDialogTests`
Expected: FAIL to compile, `PromptDialog` is not defined.

- [ ] **Step 3: Port `mobile/lib/chat/prompt_dialog.dart` to `PromptDialog.swift`**

`_Option` becomes a `private final class` (its `label` buffer and `open` flag mutate while rows are read).

- [ ] **Step 4: Run them to verify they pass**

Run: `swift test --filter PromptDialogTests`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add shared/ElisCore/Sources/ElisCore/PromptDialog.swift shared/ElisCore/Tests/ElisCoreTests/PromptDialogTests.swift
git commit -m "feat(core): PromptDialog splits a Claude Code prompt dialog into regions and options"
```

---

### Task 5: `PromptMatch` and `PromptState`

**Files:**
- Create: `shared/ElisCore/Sources/ElisCore/PromptMatch.swift`
- Test: `shared/ElisCore/Tests/ElisCoreTests/PromptMatchTests.swift`

**Interfaces:**
- Consumes: `PromptDialog` (Task 4), `ScreenGrid` (Task 2), existing `ControlTranscriptPending` and `JSONValue`
  (`ControlTranscript.swift`).
- Produces:
```swift
public enum PromptKind: String, Sendable {
    case ask, permission, plan
    public init?(toolName: String)   // AskUserQuestion; ExitPlanMode; Bash, Write, Edit, WebFetch, mcp__*
}
public struct PromptMatch: Sendable, Equatable {
    public var call: ControlTranscriptPending
    public var kind: PromptKind
    public var dialog: PromptDialog
    public var question: Int?        // the shown question's index in input.questions; nil on Review
    public static func match(_ dialog: PromptDialog?, pending: [ControlTranscriptPending]) -> PromptMatch?
    public static func anchored(_ dialog: PromptDialog, _ call: ControlTranscriptPending) -> Bool
}
/// What the composer offers: keys only for `.matched`; `.unmatched` means "answer in the terminal".
public enum PromptState: Sendable, Equatable {
    case none
    case unmatched(PromptDialog)     // a dialog with no single anchored call, or a grid without SGR
    case matched(PromptMatch)
    public static func read(_ grid: ScreenGrid, pending: [ControlTranscriptPending]) -> PromptState
}
func dartJSON(_ value: JSONValue) -> String   // internal: Dart jsonEncode's compact form, for _mcp
```
`dartJSON`: strings escaped as `jsonEncode` does (`\"`, `\\`, `\n`, `\r`, `\t`, `\b`, `\f`, other controls `\u00XX`,
non-ASCII raw); integral numbers without a fraction; object keys sorted, with
`// shortcut: JSONValue drops key order, so an object argument anchors only when its keys are sorted on screen; keep the order to upgrade`.
`PromptState.read` is `promptCardBuilder`'s rule without the ledger: no dialog `.none`; `!grid.colours` or no match `.unmatched`.
The caller passes only calls it has not answered yet (the phone's `PromptLedger.spent`): the pending list lags the
screen, so an answered call must never anchor again. The ledger itself belongs to the canvas plan.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func anchorsAndStateMatchThePhone() throws {
    let v = try ScreenVectors.load()
    let refs = v.pending.keys.sorted().flatMap { s in v.pending[s]!.indices.map { "\(s)#\($0)" } }
    for entry in v.grids {
        let g = try ScreenVectors.grid(entry)
        if let d = PromptDialog.read(g) {
            #expect(Set(try refs.filter { PromptMatch.anchored(d, try ScreenVectors.pending($0, in: v)) }) == Set(entry.anchors), "\(entry.name)")
        }
        #expect(VectorState(PromptState.read(g, pending: entry.pendingSet(in: v))) == entry.state, "\(entry.name)")
    }
    for m in v.matches {
        let g = try ScreenVectors.grid(try #require(v.grids.first { $0.name == m.grid }))
        let calls = try m.calls.map { try ScreenVectors.pending($0, in: v) }
        #expect(PromptMatch.match(PromptDialog.read(g), pending: calls)?.call.id == m.match, "\(m.grid) \(m.calls)")
    }
}
@Test func textGridsNeverMatch() throws {
    let v = try ScreenVectors.load()
    for entry in v.grids where !entry.colours {
        if case .matched = PromptState.read(try ScreenVectors.grid(entry), pending: entry.pendingSet(in: v)) {
            Issue.record("\(entry.name) matched without SGR")
        }
    }
}
@Test func dialogWithoutPendingIsUnmatched() throws {
    let g = try ScreenVectors.capture("card-bash-45")
    guard case .unmatched = PromptState.read(g, pending: []) else { Issue.record("expected unmatched"); return }
}
@Test func dartJSONMatchesJsonEncode() {
    #expect(dartJSON(.object(["b": .number(1), "a": .string("x\"y")])) == #"{"a":"x\"y","b":1}"#)
    #expect(dartJSON(.array([.number(1.5), .bool(true), .null, .string("Київ")])) == #"[1.5,true,null,"Київ"]"#)
}
```
`entry.pendingSet(in:)` is the test-side set lookup by Task 1's rule (name without `-<digits>` and `~text`, else name, else `[]`).

- [ ] **Step 2: Run them to verify they fail**

Run: `swift test --filter PromptMatchTests`
Expected: FAIL to compile, `PromptMatch` is not defined.

- [ ] **Step 3: Port `mobile/lib/chat/prompt_match.dart` to `PromptMatch.swift`, adding `PromptState` and `dartJSON`**

- [ ] **Step 4: Run them to verify they pass**

Run: `swift test --filter PromptMatchTests`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add shared/ElisCore/Sources/ElisCore/PromptMatch.swift shared/ElisCore/Tests/ElisCoreTests/PromptMatchTests.swift
git commit -m "feat(core): PromptMatch anchors a prompt dialog to one pending call, as the phone does"
```

---

### Task 6: zmx patch `0008-screen-vt`: `zmx screen NAME --vt`

**Files:**
- Create: `macos/scripts/zmx-patches/0008-screen-vt.patch`
- Modify: `macos/scripts/zmx-patches/README.md` (one bullet after `0007`)

**Interfaces:**
- Produces, for Task 7: `zmx screen NAME --vt` (with or without `--all`) answers with today's six header numbers plus a
  7th field `1`: `revision columns rows cursorColumn cursorRow alternate 1`. One line follows per active-screen row, rows
  separated by `\n`, never unwrapped. The only escape sequence in the body is SGR (`ESC[…m`), with no cursor moves and no
  OSC. Each row's style starts from the default, so a row begins with `ESC[0m` when its first cell is styled.
  Without `--vt` the reply is byte-identical to today's.
- The 7th field marks a styled reply. An old daemon or client ignores the flag, answers with six fields, and the reader
  falls back to a text grid. I chose this instead of "the same header as today" so that an old zmx can never pass plain
  text off as styled.
- The daemon formats the reply, as `serializeScreenText` does now, so a daemon started by an older zmx answers without
  the marker.

- [ ] **Step 1: Set up the trees**

Follow the patches README: check out `ZMX_REV` as `zmx` and its ghostty revision as `zmx-ghostty`. Apply
`ghostty/*.patch`, then `0001`–`0007`. Use `zig@0.16` (`/opt/homebrew/opt/zig@0.16/bin/zig`); 0.17 does not build zmx.

- [ ] **Step 2: Write the failing zig tests**

Next to `serializeScreenText`'s tests:
- `test "screen vt keeps faint and fg per row"`: a terminal fed `"\x1b[2mdim\x1b[0m \x1b[31mred\x1b[0m\r\nplain"` serializes
  to `"\x1b[0m\x1b[2mdim\x1b[0m \x1b[31mred\x1b[0m\nplain"`, or to the formatter's equivalent SGR. Assert that it holds no
  `ESC[` sequence other than `…m` and has exactly `rows` lines.
- `test "screen vt does not unwrap"`: a line longer than `columns` gives two body lines.
- `test "screen without vt is unchanged"`: the plain reply equals `serializeScreenText`'s output. In the plan this is
  `screenWithoutVtFlagIsPlain`.

- [ ] **Step 3: Run them to verify they fail**

Run (in `zmx`): `zig build test`
Expected: FAIL, `serializeScreenVT` is not defined.

- [ ] **Step 4: Implement `serializeScreenVT(alloc, term) ![]u8`, the `--vt` flag and the 7th header field**

Use `ghostty_vt.formatter.TerminalFormatter` with the VT format, `unwrap = false`, `extra = .none`, over the active
screen. If the formatter still emits cursor moves or a trailing `\r\n`, remove them in post-processing to meet the
contract above. Keep `serializeScreenText` and the plain reply untouched.

- [ ] **Step 5: Run the tests to verify they pass**

Run: `zig build test` and `python3 ../elis/macos/scripts/zmx-patches/check.py <zmx>`
Expected: all pass; check.py prints no broken rule.

- [ ] **Step 6: Regenerate the patch and document it**

Regenerate `0008-screen-vt.patch` with `diff -ruN` against a pristine `ZMX_REV` tree plus `0001`–`0007`, as the README says.
README bullet: "`0008-screen-vt.patch` adds `zmx screen NAME --vt`: the active screen with its SGR styles, one line per row,
and a 7th header field `1` that marks a styled reply. The canvas reads prompts from it; an older zmx answers six fields."

- [ ] **Step 7: Build for macOS and Linux**

Run (in `macos/`): `scripts/setup.sh --zmx-only`, then `scripts/setup-zmx-linux.sh`.
Expected: both build, and the `.zmx-build-stamp` digest changes. Then stop every daemon this step started; never touch the
live app's daemons.

- [ ] **Step 8: Capture a real reply as a fixture**

With the built zmx and a throwaway `ZMX_DIR` under `/tmp`:
`zmx attach --detached fx sh -c 'printf "\033[2mdim\033[0m \033[38;5;244m1.\033[0m Yes\n"; sleep 60'`,
then `zmx screen fx --vt > shared/fixtures/zmx-screen-vt.txt`. Also capture a Claude Code dialog from a Live Debug instance
on an isolated state dir, if one is already running for this work, as `shared/fixtures/zmx-screen-vt-dialog.txt`.
Kill the throwaway daemon by its pid.

- [ ] **Step 9: Commit**

```bash
git add macos/scripts/zmx-patches/0008-screen-vt.patch macos/scripts/zmx-patches/README.md shared/fixtures/zmx-screen-vt*.txt
git commit -m "feat(zmx): zmx screen --vt answers the screen with its SGR styles"
```

---

### Task 7: `ScreenGrid(vt:)` and the styled `ZmxScreen`

**Files:**
- Modify: `shared/ElisCore/Sources/ElisCore/ScreenGrid.swift` (the SGR decoder moves here from test support)
- Modify: `shared/ElisCore/Sources/ElisCore/ZmxLead.swift:118-151` (`ZmxScreen`)
- Modify: `shared/ElisCore/Tests/ElisCoreTests/ScreenVectors.swift` (`ansi(_:)` calls the production decoder)
- Test: `shared/ElisCore/Tests/ElisCoreTests/ZmxScreenVTTests.swift`

**Interfaces:**
- Consumes: Task 6's reply contract and fixtures; `ScreenGrid` (Task 2).
- Produces:
```swift
extension ScreenGrid {
    /// SGR-only lines, as `zmx screen --vt` or `tmux capture-pane -p -e` give them; colours true.
    /// Nil when there are more lines than `rows` or a row decodes wider than `columns`. A trailing empty line is dropped.
    public init?(vt: String, columns: Int, rows: Int)
}
extension ZmxScreen {   // additive: the existing init(output:), text and lastLines are unchanged
    public let styled: Bool                     // stored; false from init(output:)
    public init?(styledOutput: String)          // needs the 7th header field == 1, else nil
    public var grid: ScreenGrid { get }         // styled: ScreenGrid(vt:columns:rows:) ?? ScreenGrid(text:); else ScreenGrid(text: text)
}
```
`styled` is a stored property on the struct, not in an extension; the block above only shows the additions.
`ScreenVectors.ansi(_:)` becomes `ScreenGrid(vt: capture, columns: .max, rows: .max)!`, so the vectors also test the
production decoder.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func zmxVTReplyKeepsFaintAndColour() throws {
    let s = try #require(ZmxScreen(styledOutput: try fixture("zmx-screen-vt.txt")))
    #expect(s.styled)
    let g = s.grid
    #expect(g.colours && g.rows.count <= s.rows)
    #expect(g.text(0) == "dim 1. Yes")
    #expect(g.bright(0) == "    1. Yes")
    #expect(g.rows[0][4].fg != nil && g.rows[0][7].fg == nil)
}
@Test func oldZmxReplyIsNotStyled() throws {
    let plain = "7 45 40 0 0 1\n❯ 1. Yes"
    #expect(ZmxScreen(styledOutput: plain) == nil)
    #expect(!ZmxScreen(output: plain)!.grid.colours)
}
@Test func overlongVTIsRefused() {
    #expect(ScreenGrid(vt: "abcdef", columns: 3, rows: 1) == nil)
    #expect(ScreenGrid(vt: "a\nb\nc", columns: 3, rows: 2) == nil)
}
@Test func dialogCaptureReadsAsDialog() throws {   // only when zmx-screen-vt-dialog.txt was captured in Task 6
    let s = try #require(ZmxScreen(styledOutput: try fixture("zmx-screen-vt-dialog.txt")))
    #expect(PromptDialog.read(s.grid) != nil)
}
```
`fixture(_:)` reads `shared/fixtures/<name>` from `#filePath`.

- [ ] **Step 2: Run them to verify they fail**

Run (in `shared/ElisCore`): `swift test --filter ZmxScreenVTTests`
Expected: FAIL to compile, `ZmxScreen(styledOutput:)` is not defined.

- [ ] **Step 3: Move the decoder into `ScreenGrid(vt:columns:rows:)` and add the `ZmxScreen` members**

The SGR handling is unchanged from Task 2. A CSI other than `m`, and any OSC, is skipped, as Task 2 already does.

- [ ] **Step 4: Run the new and the vector tests to verify they pass**

Run: `swift test --filter "ZmxScreenVTTests|ScreenGridTests|ClaudeScreenTests|PromptDialogTests|PromptMatchTests"`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add shared/ElisCore/Sources/ElisCore/ScreenGrid.swift shared/ElisCore/Sources/ElisCore/ZmxLead.swift shared/ElisCore/Tests/ElisCoreTests/ScreenVectors.swift shared/ElisCore/Tests/ElisCoreTests/ZmxScreenVTTests.swift
git commit -m "feat(core): ScreenGrid(vt:) decodes zmx screen --vt into a styled grid"
```

---

### Task 8: `styledScreen` readers on the Mac and elis-server

**Files:**
- Modify: `macos/Elis/Ghostty/ZmxClient.swift:239-249` (beside `screen(name:all:)`)
- Modify: `server/Sources/ElisServerKit/ZmxRunner.swift:32` (the `ZmxRunner` protocol) and `:126-130` (`ProcessZmxRunner`)
- Modify: `server/Tests/ElisServerTests/ServerTestSupport.swift:162` (`FakeZmxRunner` gains the requirement)
- Test: `macos/ElisTests/ControlServerZmxTests.swift` (beside `testScreenReadsTheNamedDaemonAndKeepsTheLastLines`, line 760)
- Test: `server/Tests/ElisServerTests/ZmxRunnerTests.swift` (the `fake-zmx` script pattern of
  `aRunnerCreatesThroughAttachDetachedInTheLaunchDirectory`)

**Interfaces:**
- Consumes: `ZmxScreen(styledOutput:)` (Task 7); each runner's existing `screen` read: same invoke, same error handling.
- Produces, for the canvas plan:
```swift
// macos/Elis/Ghostty/ZmxClient.swift
func styledScreen(name: String) -> ZmxScreen?   // invoke(["screen", name, "--vt"]); nil on failure or a reply without the marker
// server/Sources/ElisServerKit/ZmxRunner.swift, protocol ZmxRunner and ProcessZmxRunner
func styledScreen(_ name: String) -> ZmxScreen? // same; ProcessZmxRunner also needs status 0 and stdoutComplete, as screen does
```
`ZmxRunner` is a public protocol in ElisServerKit. Add the requirement, and implement it in `ProcessZmxRunner` and
`FakeZmxRunner` (a `styledScreens: [String: String]` dictionary, beside `screens`).
- Attached-Mac and elis-server rows: the canvas runs `ControlAttach.screen + ["--vt"]` from `session.attach`, the argv
  the phone relay already runs over ssh, and parses the reply with `ZmxScreen(styledOutput:)`. Add no new control
  command.
  shortcut: one ssh `screen` per read, as the phone relay's remote poll does. Upgrade to a persistent viewer when the
  canvas needs a faster remote cadence.
- A pane with no zmx daemon has no name to pass; the canvas reads `ghostty_surface_read_text` into `ScreenGrid(text:)`.

- [ ] **Step 1: Write the failing tests**

- Mac, `testStyledScreenAsksForVTAndRefusesAnUnmarkedReply`: with `makeServer(runner:)` stubbed, the invocation is
  `["screen", "elis-a", "--vt"]`. A 7-field reply `"3 80 24 0 2 0 1\n\u{1B}[2mdim\u{1B}[0m"` gives a grid with
  `colours == true`, and a 6-field reply gives nil. Call `styledScreen` through the client `makeServer` builds; read the
  helper for how it exposes the client.
- Server, `aRunnerReadsTheStyledScreenWithTheVTFlag`: a `fake-zmx` script echoes its arguments to a log and prints a
  7-field reply. Assert that the log line ends with `screen elis-x --vt` and that `styledScreen("elis-x")?.styled == true`.

- [ ] **Step 2: Run them to verify they fail**

Run (in `macos/`): `scripts/test-app.sh -only-testing:ElisTests/ControlServerZmxTests/testStyledScreenAsksForVTAndRefusesAnUnmarkedReply`.
Read the script for how it passes `-only-testing`.
Run (in `server/`): `swift test --filter aRunnerReadsTheStyledScreenWithTheVTFlag`
Expected: both FAIL to compile, `styledScreen` is not defined.

- [ ] **Step 3: Implement both, reusing each file's screen runner with `--vt` appended**

- [ ] **Step 4: Run them to verify they pass**

Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add -u macos server
git commit -m "feat(zmx): styledScreen reads a pane's styled grid on the Mac and elis-server"
```

---

### Task 9: `PromptKeys`

**Files:**
- Create: `shared/ElisCore/Sources/ElisCore/PromptKeys.swift`
- Test: `shared/ElisCore/Tests/ElisCoreTests/PromptKeysTests.swift`

**Interfaces:**
- Consumes: `PromptMatch`, `PromptKind` (Task 5), `PromptDialog`, `DialogOption` (Task 4), `ScreenGrid` (Task 2).
- Produces (the contract the canvas composer answers through):
```swift
public struct PromptQuestionAnswer: Sendable, Equatable {
    public var labels: [String]      // single choice: one label, or none with other
    public var other: String?
    public var notes: String?
    public init(labels: [String] = [], other: String? = nil, notes: String? = nil)
}
public enum PromptAnswer: Sendable, Equatable {
    case ask([PromptQuestionAnswer])     // one per question, in input.questions order
    case discuss                         // "Chat about this"
    case cancel
    case option(String)                  // a numbered row by its verbatim screen label
    case note(yes: Bool, text: String)   // "Yes with a note" / "No with a reason"
    case planChange(String)              // "Tell Claude what to change"
}
public enum PromptKey: String, Sendable {
    case escape, tab, enter, arrowUp, arrowDown, arrowRight
    public var xterm: String             // "\u{1B}", "\t", "\r", "\u{1B}[A", "\u{1B}[B", "\u{1B}[C"
}
public enum PromptWrite: Sendable, Equatable { case key(PromptKey), text(String), paste(String) }
public struct PromptStep: Sendable {
    public let write: PromptWrite
    public let why: String?                              // the stop reason when ready fails
    public let ready: @Sendable (ScreenGrid) -> Bool     // checked right before the write
    public let done: @Sendable (ScreenGrid) -> Bool      // the change that ends the step
}
public struct PromptKeysError: Error, Equatable { public let reason: String }
public struct PromptCardChecks: Sendable, Equatable {   // card_checks.dart; every flag false until proven
    public var fileAndMcpNotes = false, persistOptions = false, previewNotes = false, webFetch = false, singleOther = false
    public static let proven = PromptCardChecks()
}
public enum PromptKeys {
    public static let escapeGap: Duration = .milliseconds(100)   // Ink reads Esc + key within ~60 ms as Alt+key
    public static func steps(_ match: PromptMatch, answer: PromptAnswer) throws(PromptKeysError) -> [PromptStep]
    public static func needsSecondTap(_ kind: PromptKind, label: String) -> Bool
    public static func discussRow(_ dialog: PromptDialog) -> DialogOption?
    public static func fieldShows(_ dialog: PromptDialog, text: String) -> Bool
}
```
`steps` throws wherever `card_steps.dart` throws `ArgumentError`, with its message as `reason`.
This task ports what a button sends, not which buttons exist. The canvas plan builds them from these rules of
`prompt_cards.dart` (private there, so no vector pins them), read with `PromptCardChecks.proven`:
- Permission and plan: one button per numbered dialog row, primary `Yes` (plan: `Yes, manually approve edits`); a row with
  `needsSecondTap` collapses into one "answer in the terminal" entry unless `persistOptions`; the plan's
  `Tell Claude what to change` row is a `planChange` field.
- Notes: `Yes with a note` / `No with a reason` when `numbered("Yes")` / `numbered("No")` exist, for Bash always, for
  Write, Edit and MCP only with `fileAndMcpNotes`, never for WebFetch. WebFetch has no buttons unless `webFetch`.
- Ask: one button per option of the shown question from `input.questions`; a single-choice Other field only with
  `singleOther`; a preview question's notes only with `previewNotes`; `discuss` when `discussRow` exists; `cancel` always.
  A single-choice step without `singleOther`, or a preview step without `previewNotes`, is answered in the terminal.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func stepsMatchThePhone() throws {
    let v = try ScreenVectors.load()
    let grids = try Dictionary(uniqueKeysWithValues: v.grids.map { ($0.name, try ScreenVectors.grid($0)) })
    for a in v.answers {
        let start = try #require(grids[a.grid])
        let call = try ScreenVectors.pending(a.call, in: v)
        let m = try #require(PromptMatch.match(PromptDialog.read(start), pending: [call]), "\(a.grid)")
        let label = "\(a.grid) \(a.answer)"
        guard let steps = try? PromptKeys.steps(m, answer: a.answer.value) else { #expect(a.error, "\(label)"); continue }
        #expect(!a.error, "\(label)")
        #expect(steps.map(\.write) == a.writes.map(\.value), "\(label)")
        let probes = v.probes(for: a.grid).map { grids[$0]! }
        for (i, step) in steps.enumerated() {
            #expect(String(probes.map { step.ready($0) ? "1" : "0" }) == a.ready[i], "\(label) ready \(i)")
            #expect(String(probes.map { step.done($0) ? "1" : "0" }) == a.done[i], "\(label) done \(i)")
        }
    }
}
@Test func secondTapRows() {
    #expect(!PromptKeys.needsSecondTap(.permission, label: "Yes"))
    #expect(PromptKeys.needsSecondTap(.permission, label: "Yes, and don't ask again for ls commands"))
    #expect(!PromptKeys.needsSecondTap(.plan, label: "Tell Claude what to change"))
    #expect(!PromptKeys.needsSecondTap(.ask, label: "anything"))
}
@Test func keySequences() {
    #expect(PromptKey.allCases.map(\.xterm) == ["\u{1B}", "\t", "\r", "\u{1B}[A", "\u{1B}[B", "\u{1B}[C"])
}
```
(`PromptKey` gets `CaseIterable`; `v.probes(for:)` applies Task 1's probe rule; `a.answer.value` and `a.writes[].value`
decode the vector shapes into `PromptAnswer` and `PromptWrite` in the test target.)

- [ ] **Step 2: Run them to verify they fail**

Run: `swift test --filter PromptKeysTests`
Expected: FAIL to compile, `PromptKeys` is not defined.

- [ ] **Step 3: Port `mobile/lib/chat/card_steps.dart` and `card_checks.dart` to `PromptKeys.swift`**

`_Card`, `_Ask`, `_Permission`, `_Plan` become private structs; closures capture only `Sendable` values (the match, labels).
Split into `PromptKeys+Ask.swift` if the file passes 600 lines.

- [ ] **Step 4: Run them to verify they pass**

Run: `swift test --filter PromptKeysTests`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add shared/ElisCore/Sources/ElisCore/PromptKeys*.swift shared/ElisCore/Tests/ElisCoreTests/PromptKeysTests.swift
git commit -m "feat(core): PromptKeys turns a prompt answer into the phone's gated key steps"
```

---

### Task 10: `PromptGate`, the step runner

**Files:**
- Create: `shared/ElisCore/Sources/ElisCore/PromptGate.swift`
- Test: `shared/ElisCore/Tests/ElisCoreTests/PromptGateTests.swift`

**Interfaces:**
- Consumes: `PromptStep`, `PromptWrite`, `PromptKeys.escapeGap` (Task 9), `ScreenGrid` (Task 2).
- Produces:
```swift
public enum PromptGateOutcome: String, Sendable { case done, mismatch, timeout, writeFailed }
public struct PromptGateResult: Sendable, Equatable {
    public var outcome: PromptGateOutcome
    public var step: Int, total: Int
    public var reason: String          // "" only when done
    public var ok: Bool { get }
}
public struct PromptGate: Sendable {
    public var timeout: Duration       // per step; the canvas passes 2 s for a local pane, 5 s for a remote one
    public var poll: Duration          // how often read() is called while a step waits
    public init(timeout: Duration = .seconds(2), poll: Duration = .milliseconds(50))
    public func run(_ steps: [PromptStep],
                    read: @Sendable () async -> ScreenGrid?,
                    write: @Sendable (PromptWrite) async -> Bool,
                    pasteSafe: @Sendable (String) -> Bool) async -> PromptGateResult
}
```
`PromptGate` keeps no state across runs (the phone's `_escape` does), so a run whose last write was Esc waits out
`escapeGap` before it returns.
Per step, in `WriteGate._send`'s order: wait out `escapeGap` after an earlier Esc; `read()` must be non-nil and pass
`ready`, else `.mismatch` with `why ?? "Claude's screen is not as expected"`; a paste failing `pasteSafe` is `.mismatch`
"Claude is not accepting pastes"; a false `write` is `.writeFailed` "The key did not reach the computer"; then poll `read()`
until `done`, else `.timeout` "Claude's screen did not change". The caller owns busy/blocked state and cancellation
(a cancelled task stops before the next write). The phone's claim channel (`lead`) has no Mac counterpart.

- [ ] **Step 1: Write the failing tests**

A test-side `actor Scripted` holds the current grid, records writes, and on a write matching its next script entry
switches to that entry's grid (the `ScriptedGrids` model of `test/support/fake_claude.dart`).

```swift
@Test func singleChoiceAnswers() async throws {
    // card-ask-single-45 + its call, answer North Cape; script: text "1" → idle-placeholder-45
    let r = await PromptGate(timeout: .seconds(30)).run(steps, read: s.grid, write: s.write, pasteSafe: { _ in true })
    #expect(r == PromptGateResult(outcome: .done, step: 1, total: 1, reason: ""))
    #expect(await s.writes == [.text("1")])
}
@Test func screenNotAsExpectedStops() async throws {
    // same steps, but the grid is idle-placeholder-45 from the start
    #expect(r.outcome == .mismatch && r.reason == "Claude's screen is not as expected")
    #expect(await s.writes.isEmpty)
}
@Test func unchangedScreenTimesOut() async throws {
    // empty script, timeout .milliseconds(200)
    #expect(r.outcome == .timeout && r.reason == "Claude's screen did not change")
}
@Test func multilinePasteWithoutBracketedPasteStops() async throws {
    // one hand-made step .paste("two\nlines"), ready/done always true, pasteSafe { !$0.contains("\n") }
    #expect(r.outcome == .mismatch && r.reason == "Claude is not accepting pastes")
    #expect(await s.writes.isEmpty)
}
@Test func escapeGapDelaysTheNextWrite() async throws {
    // hand-made steps .key(.escape) then .text("1"), ready/done always true; the actor stamps each write
    #expect(await s.stamps[1] - s.stamps[0] >= .milliseconds(100))
}
@Test func runEndingInEscapeReturnsAfterTheGap() async throws {
    // one hand-made step .key(.escape); Esc is always a card's last write, so the next run must not race it
    let start = ContinuousClock.now
    _ = await PromptGate(timeout: .seconds(30)).run([esc], read: s.grid, write: s.write, pasteSafe: { _ in true })
    #expect(ContinuousClock.now - start >= .milliseconds(100))
}
@Test func refusedWriteStops() async throws {
    // write returns false
    #expect(r.outcome == .writeFailed && r.reason == "The key did not reach the computer")
}
```
Wall-clock bounds follow `.claude/rules/tests.md`: success paths use a 30 s ceiling, the timeout test asserts `.timeout`
by name, and the gap test asserts only a lower bound.

- [ ] **Step 2: Run them to verify they fail**

Run: `swift test --filter PromptGateTests`
Expected: FAIL to compile, `PromptGate` is not defined.

- [ ] **Step 3: Implement `PromptGate.run` in `PromptGate.swift`, ported from `WriteGate._send` (`write_gate.dart`)**

Measure the gap with `ContinuousClock`; sleep with `Task.sleep(for:)`.

- [ ] **Step 4: Run them to verify they pass**

Run: `swift test --filter PromptGateTests`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add shared/ElisCore/Sources/ElisCore/PromptGate.swift shared/ElisCore/Tests/ElisCoreTests/PromptGateTests.swift
git commit -m "feat(core): PromptGate runs prompt key steps against the screen, one checked write at a time"
```

---

### Task 11: Gates

**Files:** none new; fixes go to the files of Tasks 1–10.

- [ ] **Step 1: Host-free tests**

Run (in `macos/`): `scripts/test.sh`
Expected: every suite passes (ElisCore, ElisMac, server).
Also run `zig build test` in the patched `zmx` tree once more if Task 6 changed after its own run.

- [ ] **Step 2: Lint**

Run (in `macos/`): `make lint`
Expected: zero findings in `macos`, `shared/ElisCore` and `server`.

- [ ] **Step 3: App build and hosted tests**

Run (in `macos/`): `make build`, then `make test-app`.
Expected: both succeed; the new public names collide with nothing in the app target.
Afterwards: `lsappinfo list | grep -A4 elis.debug` shows no leaked test process.

- [ ] **Step 4: Phone gates**

Run (in `mobile/`): `flutter analyze --no-pub` and `flutter test --no-pub`.
Expected: `No issues found!` and all tests pass. Restore `pubspec.yaml` and `pubspec.lock` if a temporary `sdk:` was set.

- [ ] **Step 5: Commit any gate fixes**

```bash
git add -u
git commit -m "fix(core): gate findings in the prompt port"
```
Skip the commit when nothing changed.

## Execution

Subagent-driven (`superpowers:subagent-driven-development`). Task 1 runs first, then Tasks 2–10 in order, each on the
previous task's types. Task 6 (zig) is independent of Tasks 2–5, so it may run beside them; Task 7 needs both.
