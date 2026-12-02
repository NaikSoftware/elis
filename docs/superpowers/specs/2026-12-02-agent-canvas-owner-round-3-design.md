# Agent canvas, owner round 3 (short design)

Amends `2026-11-30-agent-canvas-design.md`. Approved by the owner on 2026-12-02.

## Intent

The owner used the canvas live. The canvas must work like the terminal for daily prompting: two zoom levels, slash
commands from the composer, and a sent prompt shown at once, also while Claude is busy.

## Approaches

- Levels: hide Turn only in the picker (rejected: pinch and `session.view --level` would reach a level the picker
  cannot show), or remove Turn everywhere (chosen: one rule on every surface).
- Slash commands: a desktop-only list (rejected), or port the phone Chat behavior on the data `session.transcript`
  already serves (`commands`, `meta.queued`) (chosen; remote sessions work unchanged).
- Sent prompt: wait for the transcript (today; invisible while Claude is busy), or an optimistic local block confirmed
  by `meta.queued` and then by the transcript item (chosen).

## Decisions

1. Levels are `overview` and `detail`. `turn` is removed from `CanvasLevel`, the picker, the pinch steps,
   `session.view --level`, the skill and the docs. `detail` is today's `event` level. A saved or requested `turn` or
   `event` decodes as `detail`.
2. Slash commands, as the phone (`mobile/lib/chat/chat_composer.dart`):
   - `/` at the start of a draft with no whitespace opens a menu of the page's `commands` with descriptions,
     filtered by prefix; ↑/↓ move, Tab/Enter complete, Esc closes.
   - A command is typed as keys, never pasted, because a pasted `/prefix` + Enter completes to the menu's match.
     A command is one line.
   - A command with `panel` opens its panel in the terminal: after it is sent, the canvas switches the session to the
     terminal (`session.view terminal`).
3. A sent prompt shows at once as a prompt block at the lead lane's tail, marked `sending`. While its text is in
   `meta.queued` it reads `queued`. The block leaves when a transcript prompt item with the same normalized text
   arrives. The composer sends while Claude is busy, as the terminal does (Claude queues it).

## Left to the builder

Block styling of the local prompt, the menu's look (reuse an existing app popover or list style if one fits), and how
long a `sending` block may wait before it shows a failure.

## Decision 4 (owner, 2026-12-02): the canvas opens by itself, no setting

- When an agent with a canvas (`SessionLauncher.hasCanvas`) starts in a pane of a session that shows no canvas, the
  session switches to the canvas on that pane, at `detail`. Local and remote rows alike. The owner declined a setting.
- When the agent ends, the canvas drops as today, so the pane shows its terminal again.
- A manual switch to the terminal while the agent runs holds for that run: the session stays in the terminal until the
  next agent start. This flag is runtime-only, never saved.
- A restored canvas keeps its saved state; the rule acts only on an agent start.
