# Agent canvas as a plain chat — design

## Intent

The owner does not like the canvas look (levels, MCP orbit, rails, pins, replay).
The Mac agent canvas becomes the phone's Chat (`mobile/lib/chat/`), drawn natively in SwiftUI.
Mac and phone then read the same way.

## Goals

- One vertical chat list, newest at the bottom, the rows of `mobile/lib/chat/rows.dart` and `items.dart`:
  day separator, user bubble on the right, assistant markdown, "Thought for Ns", one tool row or a run of
  two or more tool calls as one expandable row (thinking inside the run joins it; Agent/Workflow calls and calls
  with an open prompt keep their own row), compact divider with its folded summary, interrupted/notice rows,
  diffs and images in the expanded tool row.
- Kept as is: composer with slash menu, optimistic sending/queued prompts, open-prompt block (`CanvasPromptBlock`),
  now strip (statusline, limit banner, agents), file/image cards from paths, the status/seen clearing,
  `CanvasKeySink`, zoom (⌘+/⌘−), empty states.
- Scroll: follows the bottom while at the bottom; scrolled up, an append keeps the read row in place
  (the phone's keep-view rule).

## Non-goals and removals

- Removed: Overview/Detail levels and the picker, `CanvasOrbit`/`CanvasFlights` (MCP), rails, turn strip,
  overview view, pins and the pin shelf, replay. Their ElisCore builders and tests go too.
- `session view --level` and the reply/tree `level` field are removed. The canvas is unreleased (not in v1.0.0),
  so no compatibility shim; an old snapshot's `level` is ignored on decode.
- No new Settings preference. The API and code keep the name "canvas".

## Approaches

- A (picked by the owner): drop everything the phone Chat lacks; Mac matches the phone.
- B: chat plus the MCP orbit as a side column. Rejected: the owner chose A.
- C: keep levels with chat rows inside. Rejected: two looks for one view.

## Decided by me

- Row grouping lives in ElisCore as a port of `rows.dart`, with Swift tests mirroring the phone cases,
  so the app target only draws.
- Remote: unchanged, hosts serve `session.transcript` only.
- Docs, skill, `site/docs.html`, `site/commands.html`, `PARITY.md` and `control-api.md` drop levels, pins, replay
  and the MCP visual, and describe the chat.

## Left to the builder

- Exact spacing, bubble color and fonts, taken from the terminal theme as the canvas does now.
- Whether `CanvasPileView`/`CanvasTextBlock`/`CanvasBlockViews` are reused or replaced.
