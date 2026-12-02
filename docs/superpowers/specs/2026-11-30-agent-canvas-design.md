# Agent Canvas: a second view of an agent pane

## Intent

The phone shows an agent session as a chat. The owner wants a desktop view that is not a chat:
a canvas where every event of a Claude Code session is a block, laid out in time, with motion that means something.
The test, in the owner's words: "I look at it and, without reading the texts, understand what is happening."
It is a mode of the agent pane, next to the terminal, not a replacement for it.

The design was worked out on a throwaway HTML prototype fed with real local transcripts (3 sessions, up to
1 100 lead items and 85 subagents), a census of 200 real transcripts, an independent design critique and
four reader maps of this codebase. The prototype is `assets/2026-11-30-agent-canvas-prototype.html`
(its data file came from private transcripts and is not committed; the page shows nothing without it).

## Goals

- Understand a session at a glance: what each turn did, how it ended, how long it took, what failed,
  what was denied, what runs now, which agents work, what waits for the user.
- Scale from a 10-event turn to a 1 000-event, 85-agent day without losing the overview.
- Act from the canvas where action is natural: answer a question, approve or deny a permission prompt,
  send the next prompt, open a file or image, pin a block.
- Work the same on a local pane, a pane attached from another Mac and an elis-server pane.

## Non-goals

- Not a chat and not a terminal emulator: the terminal stays one toggle away.
- Not a transcript editor and not a browser: file and image cards open the existing viewers.
- No Linux desktop port in this stage (owner: "Mac first, Linux later").
- No agents other than Claude Code in this stage; the toggle is disabled where `session.transcript` has no adapter.

## Anti-goals

- Decoration that carries no information (bounce, shake, endless rotation, skeleton bars standing in for text).
- Fake signals: nothing on the canvas may claim data that does not exist (rate limits are not in any transcript).
- A canvas that outlives what it describes.
- Keys reaching the hidden terminal behind the canvas.

## Constraints

- Native SwiftUI/AppKit on the Mac (owner decision). Hosts (another Mac, elis-server) serve data only.
- Shipped phones render unknown item kinds as text: new transcript item kinds are opt-in; new optional fields are safe.
- The deck's constant-shape rule (`libghostty.md`): the canvas is an always-present child of `deckPane`'s ZStack,
  gated inside, never inserted or removed; the GhosttySurfaceView is never unmounted.
- ElisCore has no AppKit/SwiftUI/CoreGraphics; model, parsing, classification and layout math live there as Double geometry.
- Every user action: protocol, dispatcher, `elisctl`, read-back, tests, skill, `site/`; `PARITY.md` and `linux.md` agree.
- `Session.swift` is at 984/1000 lines: new stored state goes in a value type, members in extensions.

## Approaches

1. **Native SwiftUI/AppKit view per pane (chosen).** Native look and input, Reduce Motion and accessibility for free,
   no page-navigation rules. Cost: a custom 2-D virtualized layout for thousands of variable-height blocks.
2. **WKWebView page served by Elis.** The prototype becomes the code; HTML is already served to remote viewers and the phone.
   Rejected by the owner: rendering happens on the Mac, so serving pages buys nothing, and the result is not native.
3. **Extend the phone-style chat to the Mac.** Cheapest, but it is a chat, which the owner ruled out.

## Design

### The mode

- A session has one view state: `terminal` (default) or `canvas` at a level. The canvas covers the session's `agentPane`,
  the one pane `session.transcript` can read; the other pane and the scratch stay terminals.
- The toggle is available while the session has an agent pane with a transcript adapter (`claude`; `agy` later),
  and disabled otherwise.
- Self-clearing rule, in the store: when an observed agent leaves (a sampled transition from a transcript-capable agent to
  none), the view returns to `terminal`. Absence alone never clears it: the process scan fills `runningAgent` only after
  launch, so a restored `canvas` waits (showing "очікую агента") until the first sample, and clears only if that sample
  finds no agent.
- The view persists with the session (snapshot, attached restore). Remote windows store it in `RemoteWindowViewState`
  keyed by the agent pane's identity (pane id), not its role, so a swap on the origin Mac cannot move it to the wrong pane.
- Keymap action `toggle_canvas`, a View menu item and the palette entry share one `AppActions` seam with the control command.
- Z-order inside the pane: terminal (hidden while canvas shows) < canvas < `PaneLeadCover` < pane overlay (program/page).
  The session-wide overlay slot, HUD and terminal ask stay above the whole pane, as today.
- Terminal zoom on a canvas pane zooms the canvas. A dashboard cell keeps showing the terminal cover.

### Three levels

The level switch is a segmented control in the canvas header, a pinch, and a keymap action (`canvas_level_up/down`)
whose chord the builder picks after checking the keymap; the turn under the pointer stays in place.
⌘+ / ⌘− keep their meaning everywhere: on the canvas they scale its text, as they zoom an HTML overlay page.

- **Overview.** One row per turn: the turn strip (below), the prompt's first line, and an agent gantt on the right.
  A 38-turn, 1 000-event day fits in about 1.5 screens. Idle gaps over 10 minutes collapse into one seam, "пауза 4 год 20 хв".
- **Turn.** Blocks in time, the lead lane on the left and agent rails on the right (default level).
- **Event.** Every text block and pile expanded, diffs inline.

### Turn strip

Each turn separator is a one-line outcome:

```
27 ▶  20.11 15:33  1 год 38 хв  ◆ готово  +65 −17  ✗ 11  🔒 1 hook  🔒 5 auto  PR #50 відкрито  ⚙⚙✓✓⇡⌕⌕▶…
```

Number (▶ replays from here), start, duration (`turn` item), end sign (done / failed / ⏳ waiting for you when a question or
permission is open), lines added/removed (Edit/Write marks), error count, denials split by kind, PR state change, and the
run-length sequence of action classes. It updates live while the turn runs.

### Blocks

| Transcript item | Canvas |
| --- | --- |
| `user` prompt | Prompt block; starts a turn. |
| `text` reply | Reply block. |
| `thinking` | A thin purple tick as wide as its duration, on the next block; never a row of its own. |
| `tool` (any run of 2+ in a row, Agent/question/Skill excluded) | One **pile**: chips in order, count, the first tool names, aggregate mark; click lists every call. |
| `tool` Bash | A chip of its **action class**, derived from the command's program, never from words in its arguments: test ✓/✗ (with "412 ok" / "3 fail" parsed from XCTest, swift-testing, flutter, ctest, Qt output, else the exit code), build ⚙, lint ≋, git write ⇡, git read ⎇, search ⌕, run ▶, other ›. |
| `tool` Edit/Write | Edit chip and a file card with the patch thumbnail. |
| `tool` `mcp__server__x` | A round chip; the call travels to the server's planet (MCP, below). |
| `tool` Agent/Task | Agent block; spawns a rail. |
| `tool` Workflow | Workflow block with phases and steps; each step agent gets a rail. |
| `tool` AskUserQuestion / pending permission | Interactive block (Interaction, below). |
| `tool` Skill, Enter/ExitWorktree | Small badge with the skill or worktree name. |
| `message` teammate / session | Message block with the sender's colour; a mark on the sender's rail. |
| `message` task | "◆ completed" / "■ failed" landing on the agent's rail end. |
| `notice`, `compactSummary` | Dimmed recap block. |
| `compact` | Full-width band "⇊ контекст стиснуто". |
| `error` | Red block. |
| `command` | `/name args` badge. |
| denial (`denial` field) | A 🔒 sign on the chip, distinct from an error, split auto-mode / rule / hook / user. |
| background call | Chip with a ◷ corner while the job runs (until its task notification, else its TaskStop). |

Chip width grows with the log of the call's duration. A failed call's chip carries a red ring; nothing shakes.

### Text

Short text (≤ 160 characters, one line) shows whole. Longer text shows its own first three lines, markdown markers stripped,
clamped with an ellipsis at the normal size. A click expands it to full markdown (reusing `AssistantMarkdown`);
a second click collapses. Never placeholder bars.

### Agents as rails

At overview and turn level a subagent is a 14 pt rail: its length is its lifetime, marks on it show tests, errors, denials
and messages, and its end cap shows the state (◆ done, ✕ failed, a fading circle while running, per the status glyph rule).
A click expands a rail into a full lane with its own blocks and piles (read with `session.transcript --agent`); ⊟ collapses it.
Rails reuse freed columns, so 85 agents fit. Messages are marks on rails, not wires across the screen.

### Now strip

Pinned at the bottom: the current turn and its elapsed time, the running call with its elapsed time, agents working,
background jobs (a failed one keeps a ✗ until the next turn), and "⏳ чекає на вас" when a question or permission is open.
While replaying, it follows the replay clock.

### MCP

A narrow orbit column (about 110 pt): one planet per server, sized by its call count relative to the busiest server.
A satellite orbits a planet while one of its calls is in flight. In live mode a call travels to the planet and back, its
flight time following the real duration (clamped); an error shows a red flare. Hover shows count, errors and median latency.
In history and at overview, no flights: counts only.

### Files and images

Paths found in prompt, reply, message and recap text and in tool arguments (absolute or `~`, known extensions) become
preview cards on that block; a pile dedupes them by path. The Mac reads them on the session's host (`session.file`, below).
- An image shows a thumbnail; a click opens the existing image page.
- A text file shows a code thumbnail (the patch when the call has one); a click opens the existing text/markdown page.
- A missing file is a one-line "∅ name" chip; a click shows the path and "файлу вже немає".
- At most 6 cards per block, real files first, the rest behind "+N".
Pasted images (no path) show as an image chip with size; their bytes are out of this stage.

### Interaction

- **Composer** at the end of the lead lane, the existing `AssistantComposer`; Enter types the prompt into the pane.
- **Questions** (AskUserQuestion) and **permission prompts** render as blocks with their options as buttons and, for questions,
  a field for a free answer. A click sends the same keys the phone sends.
- Whether a prompt is open needs two sources, as on the phone: `pending` from the transcript and Claude's screen.
  The Mac reads the agent pane's screen with cell styles from its zmx daemon (`zmx screen NAME --vt`, a new zmx patch; for
  attached and server rows, the same read over the attach route), because GhosttyKit exposes text only and the phone's
  prompt logic needs styles. A pane without zmx, an older zmx or a failed read gives a text grid, and the prompt block says
  "answer in the terminal". The phone's screen and prompt logic (`mobile/lib/chat/claude_screen.dart`, `grid.dart`,
  `prompt_dialog.dart`, `prompt_match.dart`, `prompt_cards.dart`, `mobile/lib/screens/prompt.dart`) is ported to ElisCore
  Swift as `ClaudeScreen` and `PromptKeys`. The phone keeps its Dart code; both are held together by shared golden vectors
  in `shared/` (screen grids in, prompt and keys out), the precedent being the phone link vectors. `mobile/lib/` does not change; `mobile/test/` gains the vector generator.
- Pins: a pinned block flies to a shelf in the canvas header; a click on it scrolls back.
- A pane whose input this Mac cannot deliver (a `.remote`/`.refused` pane source) shows the composer and buttons disabled with the reason.
- Keys go only to what is visible: while the canvas shows, the hidden terminal never has first responder.

### Motion

Motion only where it carries information: a new block arriving in live mode, the pulse of what runs, MCP flights with real
duration, rails growing. History renders still. Every repeating animation stops under Reduce Motion.
Replay (▶ on a turn) re-animates from that turn at 1×, 3× or 10×.

## Data

### `session.transcript` additions

All in ElisCore (`ClaudeTranscriptItems`, `ClaudeTranscriptIndex`, `ClaudeTranscript`); the phone keeps working unchanged.

Always-on optional fields (old phones ignore them):
- tool items: `doneTime` (result record timestamp) and `durationMs` (result − call; the phone reads `durationMs` only for thinking);
  `command` (raw Bash `input.command`, clipped, in `capped()`'s shrink list); `background` and `taskId`
  (`run_in_background`, `toolUseResult.backgroundTaskId`); `denial` (`toolDenialKind`) and `decisionSource`
  (`permissionDecision.source`).
- `meta.cost`: the last `cost-state` record (`totalCostUSD`, durations, lines added/removed).
- `ControlTranscriptAgent.agentId`: the subagent file id, taken from `toolUseResult.agentId` for every Agent result.

Opt-in with `--detail` (new item kinds that old phones would print as text):
- `turn` items from `system` records of subtype `turn_duration` (`durationMs`, `messageCount`).

New argument `--agent ID` pages a subagent's own file (`subagents/agent-<id>.jsonl`, or
`subagents/workflows/<runId>/agent-<id>.jsonl` for runIds the index already knows), with the same cursors over that file's
offsets. `activeRecords`/`leftChain` must accept sidechain records when reading a subagent file, or the page is empty.
Antigravity refuses `--agent` and ignores `--detail`.

Remote: `TranscriptForward.words` adds `--agent`/`--detail` only when set, so phone reads to old hosts are unchanged.
An old host answers "the Elis on HOST is too old for session.transcript"; the canvas then shows the lead lane without rails,
durations and turn strips, with that line in its header.

Clients replace items by uuid (a tool item is re-sent when its result lands on a later page); the canvas must upsert, never append.

### `session.file` (new)

A pure read: `session.file PATH [--max-bytes N] [--target] [--pane]` answers `{path, size, mimeType, data | text, truncated}`.
- Runs on the session's host: the Mac locally, the origin Mac for attached rows, elis-server for server rows
  (a `fileRoute` beside `transcriptRoute`, same ssh pools, path passed as an operand after `--`).
- Reads through `BoundedFile` (FIFOs, devices, iCloud placeholders, oversize refused); images sniffed with
  `ImagePage.mimeType(sniffing:)`; caps 2 MiB text, 8 MiB image for previews.
- A relative path resolves against the pane's cwd on the host.
- Refused from overlay pages (`HtmlBridge.refused`) and from the phone in this stage.
- Served by elis-server (`ServerCommandPolicy.served`); old hosts answer "too old".
- Read scope (owner, 2026-11-30): only paths that appear in this session's transcript. The host checks the requested
  path against the path set it extracts with the same `PathFinder` from its own transcript index (main file and subagent
  files), and refuses any other path with `path is not in this session's transcript`.

## Control API

- `session.view [terminal|canvas|toggle] [--level overview|turn|event] [--pane left|right] [--pane-id TOKEN] [--target] [--window]`;
  `elisctl session view`. Positional mode defaults to `toggle`; `--level` applies to the canvas (not "zoom": that word belongs to
  `surface.zoom` and `window.zoom`). The canvas always lands on `agentPane`; `--pane`/`--pane-id` are accepted only to refuse a
  pane that is not the agent pane (`the agent canvas shows on the agent pane: right`).
- Answer: `id`, `pane`, `text` (`canvas` or `terminal`), `level`.
- Refusals: `no adapter` on a pane without a transcript source (the same text `session.transcript` uses); `invalid view mode`;
  `invalid canvas level`; `session.view takes --pane left or right`.
- Read-back: session node `canvas: {pane, level}?`, omitted while the session shows terminals.
- Events: `tree.changed` only (the `session.lead` and overlay-hide precedent).
- Runs on the viewing Mac for every row kind (not structural, not attached-forward); refused for page rows
  (`PageSessionRefusal`); classified in `ServerCommandPolicyTests` as Mac view state of a server window.
- Linux: `unsupportedReason` "the agent canvas is not ported yet"; `linux/tests/test_core.cpp` absent list.
- elisctl human tree: ` (canvas left)` beside the session.
- `session.transcript --agent/--detail` and `session.file` are reads: no event, read-back exemption recorded in `control-api.md`.

## Mac architecture

- **Model (ElisCore).** A `SessionCanvas?` value (pane id, level, awaiting agent; `SessionView` is taken by
  `RemoteWindowViewState`) stored once on `Session`, members in
  `Session+View.swift`; `AppStore+View.swift` with `applyView` (scheduleTreeChanged on change), the self-clearing hook in the
  agent sampler, and `canvasNode`; snapshot and attached restore. Visible-layer predicate `paneCanvasVisible(_:)` folded into
  `topmostSurface`, `focusTarget` and the `control-api.md` site list (overlaid gates, suppressAutoFocus). `onScreenSurface`
  keeps addressing the pane, as under every cover, and search refuses with `the agent canvas covers this pane`.
  `session.view terminal` refuses `--level` (`session.view terminal takes no --level`).
- **Feed and layout (ElisCore).** `CanvasFeed` polls `session.transcript` (700 ms local, 2 s remote, `after`/`held` cursors,
  upsert by uuid) only while the canvas is on screen, and pages rails' agents on demand. `CanvasLayout` turns items into
  turns, piles, rails and seams with Double geometry and per-lane prefix sums; `BashAction` classifies commands;
  `TestOutcome` parses test summaries; `PathFinder` finds preview paths; `PromptKeys` maps prompts to keys (hoisted from Dart).
- **View (app).** `macos/Elis/Views/Canvas/`: `PaneCanvasView` mounted always-present in `deckPane` between `PaneLeadCover` and
  `paneOverlayPanel`, hiding the terminal through `PaneOverlayCover` semantics (deckVisible false, no drag registration).
  An `NSScrollView` document view sized from the layout; only blocks intersecting the visible rect plus a margin are mounted
  (`NSHostingView` per block); the overview, rails and the MCP orbit are drawn with SwiftUI `Canvas` + `TimelineView`,
  paused when off screen. Reuse `AssistantMarkdown`, `AssistantChip`, `AssistantComposer`, the assistant card chrome and
  `StatusGlyph` (moved from private to internal, or into a shared file).
- **Focus.** A canvas case in `HtmlOverlayRegistry.focusCover/refocus` and `AppActions.focusActiveSession`; the composer focus
  request mirrors `.elisFocusAssistantComposer`. Input goes through a pane-aware `SessionTyping.typeKeys(_:into:pane:)`.
- **Titlebar.** The canvas button in `titlebarTrailingActions` (group counts and width math updated), enabled from the
  observed `runningAgent`, never from `@ObservationIgnored` `agentPane`.
- **Previews.** Thumbnails decoded off the main actor (`ImageProbe`); a card click opens the existing page through `LinkOpener`.

## Remote

Rendering is always on the viewing Mac. Data comes through `transcriptRoute` and the new `fileRoute`.
The toggle is viewer-local: `session.view` is never forwarded. Accepted gap (owner, 2026-11-30): an agent inside a remote pane
that runs `elisctl session view` reaches its origin, not the viewing Mac; elis-server refuses it and another Mac toggles its
own view. The user toggles on the viewing Mac. `site/docs.html` and the skill say so.

## Docs and parity

`site/docs.html` (a user section with screenshots), `site/commands.html#session`, `plugins/elis/skills/elis/`
(SKILL.md trigger and summary, reference.md, examples.md), `.claude/rules/control-api.md`, `PARITY.md` Mac only and
`plugins/elis/skills/elis/linux.md` Not supported, `site/index.html` major-feature line. `shared/` gains the prompt golden vectors.

## Tests

- ElisCore: transcript fields and `--agent`/`--detail` (`ClaudeTranscriptItemsTests`, `ClaudeTranscriptIndexTests`,
  `ClaudeTranscriptAgentsTests`), dispatcher validation, `CanvasLayout`, `BashAction`, `TestOutcome`, `PathFinder`, `PromptKeys`
  (shared vectors with the phone), `session.file` read and refusals, store follow-on-swap/promote, tree projection.
- elisctlKit: `session view`, `session file`, transcript flags.
- server: `ServerCommandPolicyTests`, `session.file` on the server.
- Hosted: `ControlServerPaneViewTests`, culling (mounted subviews at an offset), focus not on the hidden surface.
- XCUITest: one or two targeted methods for the toggle, run with `-only-testing`.
- A layout benchmark on a 5 000-item synthetic feed before the view lands.

## Calls I made (the owner can overturn any)

- One canvas per session, always on the agent pane (the transcript has one source per session).
- Revert to terminal on an observed agent exit only; persisted otherwise, keyed by pane id for remote windows.
- ⌘+/− scale canvas text; levels get their own action.
- Prompt detection ported to Swift with shared golden vectors; the phone is untouched.
- Overlays and lead cover above the canvas; zoom zooms the canvas; dashboard keeps the terminal.
- `session.view` with a named mode and `--level`, read back as `canvas`; `tree.changed` only.
- `--detail` gates new item kinds; new fields are always on.
- Pasted images without a path: chip only in this stage.
- `session.file` refused for overlay pages and the phone.
- Caps: 2 MiB text, 8 MiB image.

- Prompt buttons read styles through `zmx screen --vt` (2026-12-01, during planning): GhosttyKit's embedded API has no
  per-cell styles, and a ghostty patch would touch the pinned terminal core. Buttons work on Live (zmx) panes only.
- Now strip limits are the agent's own statusline rows and the usage-limit banner, verbatim: Elis has no structured limits
  source.

## Owner decisions (2026-11-30)

- Native Mac UI; hosts serve data only. Mac first, Linux later.
- Collapsed text shows its own first lines; never placeholder bars. Files and images come from paths in the text.
- MCP stays visualized, tied to real durations.
- `session.file` reads only paths that appear in the session's transcript.
- A titlebar Terminal ↔ Canvas button, a new `InterfaceElement` shown by default, visible and disabled without an agent;
  it sits in the scratch/split/overlay group.
- The remote-agent gap for `elisctl session view` is accepted.

## Left to the builder

Exact geometry, colours (reuse the app's status and tint palette), glyph choices, the rail column count per width,
animation curves, polling back-off when nothing changes, and file splits within the lint limits.
