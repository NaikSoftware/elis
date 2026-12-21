import 'dart:io';

import 'package:elis_mobile/chat/claude_screen.dart';
import 'package:elis_mobile/chat/grid.dart';
import 'package:elis_mobile/terminal/vt.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ansi.dart';

Grid _g(String name) => gridFromAnsi(File('test/fixtures/grid/$name.ansi').readAsStringSync());
ClaudeScreen _s(String name) => ClaudeScreen.read(_g(name));

void main() {
  test('idleWithPlaceholderHasNoDraft', () {
    for (final f in ['idle-placeholder-45', 'idle-placeholder-100']) {
      final s = _s(f);
      expect(s.bottomStack, isTrue, reason: f);
      expect(s.idle, isTrue, reason: f);
      expect(s.input, startsWith('Try "'), reason: f);
      expect(s.draft, '', reason: f);
      expect(s.statusRows.length, 1, reason: f);
      expect(s.mode, ClaudeMode.manual, reason: f);
    }
  });
  test('typedDraftIsAdoptable', () => expect(_s('idle-draft-45').draft, 'hello there'));
  test('multilineDraftJoins', () => expect(_s('idle-draft-multiline-45').draft, 'first line\nsecond line'));
  test('wrappedDraftJoins', () {
    final d = _s('idle-draft-wrapped-45').draft;
    expect(norm(d), norm('first line\nthe middle line is long enough to wrap here ok\nthird line'));
    expect(d.split('\n').first, 'first line');
  });
  test('suggestionIsNotADraft', () {
    final s = _s('idle-suggestion-45');
    expect(s.input, 'write one about the mountains');
    expect(s.draft, '');
  });
  test('noStatuslineConfigured', () {
    final s = _s('idle-no-statusline-45');
    expect(s.statusRows, isEmpty);
    expect(s.mode, ClaudeMode.manual);
  });
  test('workingLine', () {
    final s = _s('working-thinking-45');
    expect(s.working, startsWith('Wrangling… ('));
    expect(s.busy, isTrue);
    expect(s.idle, isFalse);
    for (final f in ['working-45', 'working-100']) {
      final s = _s(f);
      expect(s.busy, isTrue, reason: f);
      expect(s.idle, isFalse, reason: f);
      expect(s.streaming, isNotNull, reason: f);
    }
    final g = _g('working-45');
    final (a, b) = _s('working-45').streaming!;
    expect(g.text(a), '⏺ The Sea Keeps Its Own Time');
    expect(g.text(b), '  Fishermen read it like a page.');
    expect(_g('working-100').text(_s('working-100').streaming!.$1), startsWith('⏺ '));
  });
  test('toolCallIsNotStreamingText', () {
    for (final f in ['working-mcp-45', 'working-mcp-100']) {
      final g = _g(f);
      final call = g.rows.indexWhere((row) => row.text.startsWith('⏺ memroot'));
      for (final blinked in [false, true]) {
        // Claude blinks a running call's ⏺ off
        if (blinked) g.rows[call] = VtRow([for (final c in '  ${g.text(call).substring(2)}'.runes) VtCell(String.fromCharCode(c))]);
        final (a, b) = ClaudeScreen.read(g).streaming!;
        expect((g.text(a), b), ("⏺ I'll check the project memory first.", a), reason: '$f blinked: $blinked');
      }
    }
  });
  test('collapsedCallGroupIsNotStreamingText', () {
    final g = _g('working-mcp-45');
    VtRow row(String t) => VtRow([for (final c in t.runes) VtCell(String.fromCharCode(c))]);
    g.rows[5] = row('  item 5 label');
    g.rows[6] = row('  ⎿  \$ flutter test 2>&1 | tail -1 (1m 23s)');
    for (final header in ['⏺ Fixing review findings via TDD; checking', '  Fixing review findings via TDD; checking']) {
      g.rows[4] = row(header);
      final (a, b) = ClaudeScreen.read(g).streaming!;
      expect((g.text(a), b), ("⏺ I'll check the project memory first.", a), reason: header);
    }
  });
  test('wrappedWorkingLineJoins', () {
    final s = _s('working-wrapped-45');
    expect(s.working, 'Incubating… (running PreToolUse hooks… 2/3 · 1s · ↓ 25 tokens)');
    expect(s.idle, isFalse);
  });
  test('queuedRows', () {
    final s = _s('queued-45');
    expect(s.queued, ['QUEUED reply with just ok']);
    expect(s.draft, '');
    expect(s.busy, isTrue);
    expect(s.working, 'Germinating…');
    expect(s.streaming, isNull);
  });
  test('wrappedQueuedRowJoins', () {
    final g = _g('queued-45');
    final r = g.rows.indexWhere((row) => row.text.startsWith('❯ QUEUED'));
    VtRow row(String t) => VtRow([for (final c in t.runes) VtCell(String.fromCharCode(c))]);
    g.rows[r - 1] = row('❯ QUEUED reply with just ok');
    g.rows[r] = row('  and nothing else');
    final s = ClaudeScreen.read(g);
    expect(s.queued, ['QUEUED reply with just ok and nothing else']);
    expect(s.busy, isTrue);
  });
  test('slashMenuAndBashModeKeepTheStack', () {
    for (final f in ['slash-menu-45', 'bash-mode-45']) {
      final s = _s(f);
      expect(s.bottomStack, isTrue, reason: f);
      expect(s.dialog, isFalse, reason: f);
    }
    expect(_s('slash-menu-45').input, '/mo');
  });
  test('modeCycle', () {
    expect(_s('mode-accept-45').mode, ClaudeMode.acceptEdits);
    expect(_s('mode-plan-45').mode, ClaudeMode.plan);
    expect(_s('mode-auto-45').mode, ClaudeMode.auto);
    expect(_s('shell-45').shells, 1);
    expect(_s('idle-placeholder-45').shells, 0);
  });
  test('pastePlaceholderSeen', () {
    expect(_s('paste-placeholder-45').pastePlaceholder, isTrue);
    final s = _s('paste-inline-45');
    expect(s.pastePlaceholder, isFalse);
    expect(s.draft, 'alpha line one\nbeta line two\ngamma line three');
  });
  test('interruptedRowFound', () {
    final s = _s('interrupted-queued-45');
    expect(s.interrupted, isNotNull);
    expect(s.working, startsWith('Computing…'));
    // working-45 still shows an older turn's Interrupted row
    expect(_s('working-100').interrupted, isNull);
  });
  test('dialogsAndPanelsAreDialogs', () {
    for (final f in [
      'dialog-bash-45', 'dialog-bash-100', 'dialog-ask-45', 'dialog-ask-100', //
      'panel-model-45', 'panel-usage-45', 'ctrl-o-45',
    ]) {
      final s = _s(f);
      expect(s.dialog, isTrue, reason: f);
      expect(s.bottomStack, isFalse, reason: f);
    }
  });
  test('classicLayout', () {
    final idle = _s('classic-idle-100');
    expect(idle.idle, isTrue);
    expect(idle.draft, '');
    expect(idle.statusRows.length, 1);
    expect(idle.mode, ClaudeMode.manual);
    final working = _s('classic-working-100');
    expect(working.bottomStack, isTrue);
    expect(working.busy, isTrue);
    expect(working.idle, isFalse);
    expect(working.streaming, isNotNull);
  });
  test('limitBanner', () => expect(_s('limit-45').limit, contains('Usage limit reached')));
  test('blankGridIsNotADialog', () {
    final s = ClaudeScreen.read(Grid.text(''));
    expect(s.dialog, isFalse);
    expect(s.bottomStack, isFalse);
  });
  test('unknownModeLineHasNoMode', () {
    final g = _g('idle-placeholder-45');
    final r = g.rows.lastIndexWhere((row) => row.text.contains('manual mode on'));
    g.rows[r] = VtRow([for (final c in '  ⏸ ручний режим'.runes) VtCell(String.fromCharCode(c))]);
    final s = ClaudeScreen.read(g);
    expect(s.mode, isNull);
    expect(s.modeText, isNotNull);
  });

  test('staleLimitAboveTheConversationIsGone', () {
    final rows = File('test/fixtures/grid/limit-45.ansi').readAsStringSync().split('\n')..insert(33, '⏺ Resumed after the reset');
    expect(ClaudeScreen.read(gridFromAnsi(rows.join('\n'))).limit, isNull);
  });

  test('spinnerAboveTheConversationIsNotWorking', () {
    final rows = File('test/fixtures/grid/idle-placeholder-45.ansi').readAsStringSync().split('\n');
    rows[5] = '· Loading…';
    rows[6] = '⏺ Loaded';
    final s = ClaudeScreen.read(gridFromAnsi(rows.join('\n')));
    expect((s.working, s.busy, s.idle), (null, false, true));
  });

  test('antigravityPlaceholderIsNoDraft', () {
    final s = _s('agy-idle-70');
    expect((s.agy, s.name, s.bottomStack, s.idle, s.draft, s.mode), (true, 'Antigravity', true, true, '', null));
    expect(s.input, startsWith('Accept-edits mode'));
  });
  test('antigravityDraftIsAdoptable', () => expect(_s('agy-draft-70').draft, 'hello there'));
  test('antigravityBusyReadsItsSpinner', () {
    final s = _s('agy-busy-70');
    expect((s.busy, s.dialog, s.draft, s.working), (true, false, '', 'Running command...'));
  });
  test('antigravityPermissionDialogIsADialog', () {
    final s = _s('agy-dialog-70');
    expect((s.dialog, s.bottomStack, s.idle), (true, false, false));
    // colourless (session.text) and narrow (<=60 cols, where both rules share a width) still read as a dialog
    final plain = [for (final r in _g('agy-dialog-70').rows) r.text].join('\n');
    expect(ClaudeScreen.read(Grid.text(plain)).dialog, isTrue);
    final narrow = plain.split('\n').map((l) => l.length > 45 ? l.substring(0, 45) : l).join('\n');
    expect(ClaudeScreen.read(Grid.text(narrow)).dialog, isTrue);
  });

  test('antigravityBackgroundTasksAndQueuedFooterKeepTheStack', () {
    final bar = '─' * 80;
    final g = Grid.text([
      '⣽ Target module requires a swipe-to-dismiss implementation... 10s',
      '└ Tip: Press ctrl+b to send a long task to the background.',
      '- Open PR (alt+m to send immediately)',
      bar,
      '> ',
      bar,
      '• [19:09:01] flutter run -d web-server --web-port=8088 running',
      'Press up to edit queued messages      accept-edits · Gemini 4 Neon · high · 1 task(s) · /tasks',
    ].join('\n'));
    final s = ClaudeScreen.read(g);
    expect((s.agy, s.bottomStack, s.dialog, s.busy, s.idle), (true, true, false, true, false));
    expect(s.working, startsWith('Target module requires'));

    // narrow screen: multiple wrapped task rows and a wrapped footer stay on the bottom stack
    final narrowBar = '─' * 45;
    final narrow = Grid.text([
      narrowBar,
      '> ',
      narrowBar,
      '• [19:09:01] flutter run -d web-server',
      '  --web-port=8088 running',
      '• [19:10:00] pytest -q running',
      'esc to cancel     accept-edits · Gemini',
      '4 Neon · high · 2 task(s) · /tasks',
    ].join('\n'));
    final ns = ClaudeScreen.read(narrow);
    expect((ns.agy, ns.bottomStack, ns.dialog, ns.busy), (true, true, false, true));
  });

  test('claudeWorkflowBelowModeLine', () {
    final bar = '─' * 120;
    final g = Grid.text([
      '✻ Waiting for 1 dynamic workflow to finish · 4 messages hidden (/focus to show)',
      '▸ plugin panel hidden · ctrl+x ctrl+a or click to show',
      bar,
      '❯ ',
      bar,
      '  ~/Dev/app  186.9k/1M ▓░░░░░░░ 19%  ⎇ feat/charts',
      '  ⏵⏵ auto mode on (shift+tab to cycle)',
      '',
      '  ◯ nai11-wave2  ▰▰▰▰▰▰▰▰▰▰▰▰▰▰▰▰▰▰▱▱  9/10 · 2h32m · ↓ 1.9m tokens · ⚠ Large workflow · /workflows to stop',
    ].join('\n'));
    final s = ClaudeScreen.read(g);
    expect((s.bottomStack, s.dialog, s.busy, s.idle, s.mode), (true, false, false, true, ClaudeMode.auto));
    expect(s.statusRows.length, 1);
    expect(s.waiting, 'Waiting for 1 dynamic workflow to finish');
    expect(s.workflows.length, 1);
    final w = s.workflows.single;
    expect((w.name, w.count, w.elapsed, w.running), ('nai11-wave2', '9/10', '2h32m', true));
    expect(w.progress, closeTo(0.9, 0.001));
    expect(w.detail, '↓ 1.9m tokens · ⚠ Large workflow');
  });

  test('claudeWorkflowWrappedAndMultiple', () {
    final bar = '─' * 45;
    final g = Grid.text([
      bar,
      '❯ ',
      bar,
      '  ⏵⏵ auto mode on (shift+tab to cycle)',
      '',
      '  ◯ landing-understand-strategy  ▰▰▰▰▰▰▰▰▰▰▰▰',
      '  ▰▰▰▰▰▰▱▱  10/11 · 37m26s · ↓ 1.7m tokens ·',
      '  ⚠ Large workflow · /workflows to stop',
      '  ◯ map-view-phase1  ▰▰▰▰▱▱▱▱  2/4 · 5m10s',
    ].join('\n'));
    final s = ClaudeScreen.read(g);
    expect(s.statusRows, isEmpty);
    expect(s.workflows.length, 2);
    expect(s.workflows[0].name, 'landing-understand-strategy');
    expect((s.workflows[0].count, s.workflows[0].elapsed), ('10/11', '37m26s'));
    expect(s.workflows[0].progress, closeTo(10 / 11, 0.001));
    expect(s.workflows[0].detail, '↓ 1.7m tokens · ⚠ Large workflow');
    expect((s.workflows[1].name, s.workflows[1].count, s.workflows[1].elapsed, s.workflows[1].detail), ('map-view-phase1', '2/4', '5m10s', ''));
    expect(s.workflows[1].progress, closeTo(0.5, 0.001));
  });

  test('claudeWorkflowWhileBusyAndNonWorkflowFooterRows', () {
    final bar = '─' * 100;
    final busy = ClaudeScreen.read(Grid.text([
      '✶ Computing… (12s · ↓ 3.9k tokens)',
      bar,
      '❯ ',
      bar,
      '  ⏵⏵ auto mode on · esc to interrupt',
      '',
      '  ◯ map-view-phase1  ▰▰▰▰▰▰▰▰▰▰▰▰▰▰▰▰▱▱▱▱  8/10 · 20m19s · ↓ 529.5k tokens',
    ].join('\n')));
    expect((busy.busy, busy.idle, busy.working, busy.waiting), (true, false, 'Computing… (12s · ↓ 3.9k tokens)', null));
    expect(busy.workflows.single.name, 'map-view-phase1');

    final agents = ClaudeScreen.read(Grid.text([
      '✻ Waiting for 1 dynamic workflow to finish',
      '⏺ Finished the reply.',
      bar,
      '❯ ',
      bar,
      '  ⏵⏵ auto mode on · 2 background tasks',
      '',
      '  ● main',
      '  ◯ general-purpose  Reading code  3m 30s · ↓ 152.1k tokens',
    ].join('\n')));
    expect(agents.workflows, isEmpty);
    expect(agents.waiting, isNull);
  });

  test('codexPlaceholderIsNoDraft', () {
    final s = _s('codex-idle-70');
    expect((s.codex, s.name, s.bottomStack, s.idle, s.draft, s.mode), (true, 'Codex', true, true, '', null));
    expect(s.input, 'Ask Codex to do anything');
    expect(s.statusRows.length, 2);
  });

  test('codexDraftAndMultilineAndPastePlaceholder', () {
    expect(_s('codex-draft-70').draft, 'hello there');
    final multi = Grid.text([
      '› line one',
      '  line two',
      '',
      '  GPT-6.3-Astra low · ~/project',
      '  tab to queue message',
    ].join('\n'));
    final ms = ClaudeScreen.read(multi);
    expect((ms.codex, ms.bottomStack, ms.draft), (true, true, 'line one\nline two'));

    final pasted = Grid.text([
      '› [Pasted Content 1440 chars] [Image #1]',
      '',
      '  GPT-6.3-Astra low · ~/project',
    ].join('\n'));
    final ps = ClaudeScreen.read(pasted);
    expect((ps.codex, ps.pastePlaceholder), (true, true));
  });

  test('codexCommandCenterSplitReadsRightPaneAndStatus', () {
    final screen = Grid.text([
      '  ~/Dev/hp-fishing  1               │ • Working on scene',
      '  › ● HP Fishing Spike              │     ▸ 8 tool calls',
      '      Working                       │ • Refining water mesh (4h 37m • esc to interrupt) · 2 background terminals',
      '  /workspace  1                     │',
      '    ○ ☁ task title …               │ • Queued follow-up inputs',
      '      Ready                         │   ? 1 question',
      '                                    │     shift+← to answer',
      '                                    │',
      '      Show more                     │',
      '                                    │ › Ask Codex to do anything',
      '                                    │',
      '                                    │   GPT-6.3-Astra persistent · ~/Dev/hp-fishing · Main [default]',
      '  ^x a focus Command Center         │   ← for agents · ? for shortcuts                     f2 to view',
    ].join('\n'));
    final s = ClaudeScreen.read(screen);
    expect((s.codex, s.bottomStack, s.dialog, s.busy), (true, true, false, true));
    expect(s.working, 'Refining water mesh (4h 37m • esc to interrupt)');
    expect((s.codexQuestion, s.codexQuestionAction), ('1 question', 'Answer'));
    expect(s.statusRows.length, 2);
    expect(s.rowOf(screen, s.statusRows.last).text.trim(), startsWith('← for agents'));

    final coloured = gridFromAnsi([
      '  ~/Dev/hp-fishing  1               │ • Ready',
      '  › ● HP Fishing Spike              │',
      '      Working                       │ \x1b[48;2;57;57;71m                                        \x1b[0m',
      '                                    │ \x1b[48;2;57;57;71m\x1b[1m›\x1b[22m \x1b[2mAsk Codex to do anything\x1b[22m              \x1b[0m',
      '                                    │ \x1b[48;2;57;57;71m                                        \x1b[0m',
      '                                    │   GPT-6.3-Astra persistent · ~/Dev/hp-fishing',
      '  ^x a focus Command Center         │   ← for agents · ? for shortcuts',
    ].join('\n'));
    final cs = ClaudeScreen.read(coloured);
    expect((cs.codex, cs.bottomStack, cs.dialog, cs.idle, cs.draft), (true, true, false, true, ''));

    // Dialog on the right pane of a Command Center split stays a dialog.
    final splitDialog = Grid.text([
      '  ~/Dev/hp-fishing  1               │ › run rm',
      '  › ● HP Fishing Spike              │',
      '      Working                       │ Allow command?',
      '                                    │ › 1. Yes, proceed (y)',
      '                                    │   2. No (esc)',
      '  ^x a focus Command Center         │   Press enter to confirm or esc to cancel',
    ].join('\n'));
    expect(ClaudeScreen.read(splitDialog).dialog, isTrue);

    // Focused Command Center sidebar (navigating threads) reads as a dialog, not idle chat input.
    final sidebarFocused = Grid.text([
      '  ~/Dev/hp-fishing  1               │',
      '  › ● HP Fishing Spike              │',
      '      Working                       │ › Ask Codex to do anything',
      '                                    │',
      '                                    │   GPT-6.3-Astra persistent · ~/Dev/hp-fishing',
      '  ↑/↓ move · enter open · esc close │   ← for agents · ? for shortcuts',
    ].join('\n'));
    expect(ClaudeScreen.read(sidebarFocused).dialog, isTrue);
  });

  test('codexUnshadedRulesSkipClosingRuleFromStatusRows', () {
    final screen = Grid.text([
      '──────────────────────────────────────────────────',
      '› Ask Codex to do anything',
      '──────────────────────────────────────────────────',
      '  GPT-6.3-Astra low · /tmp/work',
      '  ← for agents · ? for shortcuts',
    ].join('\n'));
    final s = ClaudeScreen.read(screen);
    expect((s.codex, s.bottomStack, s.dialog, s.statusRows.length), (true, true, false, 2));
    expect(s.rowOf(screen, s.statusRows.first).text.trim(), startsWith('GPT-6.3-Astra'));
  });

  test('codexBusyReadsItsWorkingLine', () {
    final s = _s('codex-busy-70');
    expect((s.codex, s.busy, s.dialog, s.draft, s.working), (true, true, false, '', 'Working (48s • esc to interrupt)'));
    final plain = [for (final r in _g('codex-busy-70').rows) r.text].join('\n');
    final ps = ClaudeScreen.read(Grid.text(plain));
    expect((ps.codex, ps.busy, ps.dialog, ps.working), (true, true, false, 'Working (48s • esc to interrupt)'));
  });

  test('codexDialogsReadAsDialog', () {
    final s = _s('codex-dialog-70');
    expect((s.dialog, s.bottomStack, s.idle), (true, false, false));
    final plain = [for (final r in _g('codex-dialog-70').rows) r.text].join('\n');
    expect(ClaudeScreen.read(Grid.text(plain)).dialog, isTrue);

    final approval = Grid.text([
      '› run rm',
      '',
      'Allow command?',
      '› 1. Yes, proceed (y)',
      '  2. No (esc)',
      '  Press enter to confirm or esc to cancel',
    ].join('\n'));
    expect(ClaudeScreen.read(approval).dialog, isTrue);
  });
}
