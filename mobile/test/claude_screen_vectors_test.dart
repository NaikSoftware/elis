import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:elis_mobile/chat/card_steps.dart';
import 'package:elis_mobile/chat/claude_screen.dart';
import 'package:elis_mobile/chat/grid.dart';
import 'package:elis_mobile/chat/prompt_dialog.dart';
import 'package:elis_mobile/chat/prompt_match.dart';
import 'package:elis_mobile/chat/transcript.dart';
import 'package:elis_mobile/chat/write_gate.dart';
import 'package:elis_mobile/terminal/vt.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ansi.dart';
import 'support/fake_claude.dart';

const _dir = 'test/fixtures/grid';
const _out = '../shared/fixtures/claude-screen-vectors.json';
const _widths = [45, 100];

String _file(String name) => File('$_dir/$name').readAsStringSync();

Grid _decoded(String name) => gridFromAnsi(_file(name));

String _uk(String s) => s.replaceAll('North Cape', 'Північ 🍎').replaceAll('Island tower', 'Острів');

String _n(String test, int i) => i == 0 ? test : '$test~${i + 1}';

VtRow _plainRow(String t) => VtRow([for (final c in t.runes) VtCell(String.fromCharCode(c))]);

/// The grid a spec describes; every vector grid is built here, so the file cannot describe a grid the phone did not read.
Grid _build(Map<String, dynamic> spec) {
  var g = switch (spec) {
    {'lines': final List<dynamic> lines} => Grid.text(lines.join('\n')),
    {'ansi': final String ansi} => gridFromAnsi(ansi),
    {'file': final String f} when f.endsWith('.txt') => Grid.text(_file(f)),
    {'file': final String f} => _decoded(f),
    _ => throw StateError('no grid source in $spec'),
  };
  for (final MapEntry(:key, :value) in (spec['rows'] as Map<String, dynamic>? ?? const {}).entries) {
    g.rows[int.parse(key)] = _plainRow(value as String);
  }
  for (final pair in spec['retext'] as List<dynamic>? ?? const []) {
    g = retext(g, pair[0] as String, pair[1] as String);
  }
  if (spec['colours'] == false && g.colours) g = Grid.text([for (var r = 0; r < g.rows.length; r++) g.text(r)].join('\n'));
  return g;
}

/// A review screen as card_steps_test.dart's `_review` draws it.
List<String> _review(String tabs, List<(String, String)> lines) => [
  '─' * 45,
  tabs,
  '',
  'Review your answers',
  '',
  for (final (q, a) in lines) ...[' ● $q', '   → $a'],
  '',
  '❯ 1. Submit answers',
  '  2. Cancel',
  '─' * 45,
];

List<Map<String, dynamic>> _specs(Map<String, List<dynamic>> pending) {
  final files = [for (final f in Directory(_dir).listSync()) f.uri.pathSegments.last]..sort();
  String base(String f) => f.substring(0, f.lastIndexOf('.'));
  final ansi = files.where((f) => f.endsWith('.ansi')), txt = files.where((f) => f.endsWith('.txt'));
  Map<String, dynamic> lines(String name, List<String> l) => {'name': name, 'lines': l, 'colours': false};
  Map<String, dynamic> rows(String name, String file, Map<int, String> r) => {
    'name': name,
    'file': file,
    'rows': {for (final e in r.entries) '${e.key}': e.value},
    'colours': true,
  };
  Map<String, dynamic> inline(String name, String a) => {'name': name, 'ansi': a, 'colours': true};
  Map<String, dynamic> re(String name, String file, List<List<String>> pairs) => {
    'name': name,
    'file': file,
    'retext': pairs,
    'colours': true,
  };
  List<List<String>> cursorTo(int from, int to) => [
    ['❯ $from.', '  $from.'],
    ['  $to. ', '❯ $to. '],
  ];

  final agy = [for (final r in _decoded('agy-dialog-70.ansi').rows) r.text];
  final bar = '─' * 80, narrowBar = '─' * 45;
  final idle = _decoded('idle-placeholder-45.ansi');
  final shift = ((pending['card-ask-two']!.first as Map)['input']['questions'] as List)[1]['question'] as String;
  const supplies = 'Which supplies should the keeper carry?';

  return [
    for (final f in ansi) {'name': base(f), 'file': f, 'colours': true},
    for (final f in txt) {'name': base(f), 'file': f, 'colours': false},
    for (final f in ansi) {'name': '${base(f)}~text', 'file': f, 'colours': false},
    inline('card-ask-single-uk-45', _uk(_file('card-ask-single-45.ansi'))),

    // claude_screen_test.dart
    for (final (i, w) in _widths.indexed)
      if (_decoded('working-mcp-$w.ansi') case final g)
        if (g.rows.indexWhere((row) => row.text.startsWith('⏺ memroot')) case final call)
          rows(_n('toolCallIsNotStreamingText', i), 'working-mcp-$w.ansi', {call: '  ${g.text(call).substring(2)}'}),
    for (final (i, header) in ['⏺ Fixing review findings via TDD; checking', '  Fixing review findings via TDD; checking'].indexed)
      rows(_n('collapsedCallGroupIsNotStreamingText', i), 'working-mcp-45.ansi', {
        4: header,
        5: '  item 5 label',
        6: '  ⎿  \$ flutter test 2>&1 | tail -1 (1m 23s)',
      }),
    if (_decoded('queued-45.ansi').rows.indexWhere((row) => row.text.startsWith('❯ QUEUED')) case final r)
      rows('wrappedQueuedRowJoins', 'queued-45.ansi', {r - 1: '❯ QUEUED reply with just ok', r: '  and nothing else'}),
    lines('blankGridIsNotADialog', ['']),
    rows('unknownModeLineHasNoMode', 'idle-placeholder-45.ansi', {
      idle.rows.lastIndexWhere((row) => row.text.contains('manual mode on')): '  ⏸ ручний режим',
    }),
    inline(
      'staleLimitAboveTheConversationIsGone',
      (_file('limit-45.ansi').split('\n')..insert(33, '⏺ Resumed after the reset')).join('\n'),
    ),
    inline(
      'spinnerAboveTheConversationIsNotWorking',
      (_file('idle-placeholder-45.ansi').split('\n')
            ..[5] = '· Loading…'
            ..[6] = '⏺ Loaded')
          .join('\n'),
    ),
    lines('antigravityPermissionDialogIsADialog', agy),
    lines('antigravityPermissionDialogIsADialog~2', [for (final l in agy) l.length > 45 ? l.substring(0, 45) : l]),
    lines('antigravityBackgroundTasksAndQueuedFooterKeepTheStack', [
      '⣽ Target module requires a swipe-to-dismiss implementation... 10s',
      '└ Tip: Press ctrl+b to send a long task to the background.',
      '- Open PR (alt+m to send immediately)',
      bar,
      '> ',
      bar,
      '• [19:09:01] flutter run -d web-server --web-port=8088 running',
      'Press up to edit queued messages      accept-edits · Gemini 4 Neon · high · 1 task(s) · /tasks',
    ]),
    lines('antigravityBackgroundTasksAndQueuedFooterKeepTheStack~2', [
      narrowBar,
      '> ',
      narrowBar,
      '• [19:09:01] flutter run -d web-server',
      '  --web-port=8088 running',
      '• [19:10:00] pytest -q running',
      'esc to cancel     accept-edits · Gemini',
      '4 Neon · high · 2 task(s) · /tasks',
    ]),
    lines('claudeWorkflowBelowModeLine', [
      '✻ Waiting for 1 dynamic workflow to finish · 4 messages hidden (/focus to show)',
      '▸ plugin panel hidden · ctrl+x ctrl+a or click to show',
      '─' * 120,
      '❯ ',
      '─' * 120,
      '  ~/Dev/app  186.9k/1M ▓░░░░░░░ 19%  ⎇ feat/charts',
      '  ⏵⏵ auto mode on (shift+tab to cycle)',
      '',
      '  ◯ nai11-wave2  ▰▰▰▰▰▰▰▰▰▰▰▰▰▰▰▰▰▰▱▱  9/10 · 2h32m · ↓ 1.9m tokens · ⚠ Large workflow · /workflows to stop',
    ]),
    lines('claudeWorkflowWrappedAndMultiple', [
      narrowBar,
      '❯ ',
      narrowBar,
      '  ⏵⏵ auto mode on (shift+tab to cycle)',
      '',
      '  ◯ landing-understand-strategy  ▰▰▰▰▰▰▰▰▰▰▰▰',
      '  ▰▰▰▰▰▰▱▱  10/11 · 37m26s · ↓ 1.7m tokens ·',
      '  ⚠ Large workflow · /workflows to stop',
      '  ◯ map-view-phase1  ▰▰▰▰▱▱▱▱  2/4 · 5m10s',
    ]),
    lines('claudeWorkflowWhileBusyAndNonWorkflowFooterRows', [
      '✶ Computing… (12s · ↓ 3.9k tokens)',
      '─' * 100,
      '❯ ',
      '─' * 100,
      '  ⏵⏵ auto mode on · esc to interrupt',
      '',
      '  ◯ map-view-phase1  ▰▰▰▰▰▰▰▰▰▰▰▰▰▰▰▰▱▱▱▱  8/10 · 20m19s · ↓ 529.5k tokens',
    ]),
    lines('claudeWorkflowWhileBusyAndNonWorkflowFooterRows~2', [
      '✻ Waiting for 1 dynamic workflow to finish',
      '⏺ Finished the reply.',
      '─' * 100,
      '❯ ',
      '─' * 100,
      '  ⏵⏵ auto mode on · 2 background tasks',
      '',
      '  ● main',
      '  ◯ general-purpose  Reading code  3m 30s · ↓ 152.1k tokens',
    ]),

    // prompt_dialog_test.dart
    lines('numberAwayFromTheDigitColumnIsText', [
      '❯ hi',
      '─────────────',
      ' Bash command',
      '',
      ' Do you want to proceed?',
      ' ❯ 1. Yes',
      '   2. No',
      '      3. not a row',
      '',
      ' Esc to cancel',
      '──── Title ─',
    ]),

    // prompt_match_test.dart
    for (final w in _widths) inline('lant1rn-$w', _file('card-bash-$w.ansi').replaceAll('lantern', 'lant1rn')),

    // card_steps_test.dart
    lines(
      'review-multiSelectSendsOnlyDifferingRows-45',
      _review('←  ☒ Supplies  ✔ Submit  →', [(supplies, 'Oil, Bread')]),
    ),
    lines(
      'review-twoQuestionsUseRight-45',
      _review('←  ☒ Supplies  ☒ Watch schedule  ✔ Submit  →', [(supplies, 'Oil, Rope'), (shift, 'Night')]),
    ),
    for (final w in _widths) ...[
      re('retext-multiSelectSendsOnlyDifferingRows-$w', 'card-ask-multi-ticked-$w.ansi', [
        ['[ ] Bread', '[✔] Bread'],
      ]),
      re('retext-multiSelectSendsOnlyDifferingRows~2-$w', 'card-ask-multi-ticked-$w.ansi', [
        ['[ ] Bread', '[✔] Bread'],
        ['[✔] Rope', '[ ] Rope'],
      ]),
      re('retext-previewDigitThenEnter-$w', 'card-ask-preview-$w.ansi', [
        ['❯ 1.', '  1.'],
        ['  2. Stack', '❯ 2. Stack'],
      ]),
      inline('discussNeedsItsLabel-$w', _file('card-ask-single-$w.ansi').replaceAll('Chat about this', 'Skip this item')),
      re('retext-yesWithNote-$w', 'card-bash-amend-$w.ansi', [
        ['Yes, and tell Claude what to do next', 'Yes, mind the stairs'],
      ]),
      re('retext-noWithReasonWalksDown-$w', 'card-bash-$w.ansi', cursorTo(1, 2)),
      re('retext-noWithReasonWalksDown~2-$w', 'card-bash-$w.ansi', [...cursorTo(1, 2), ...cursorTo(2, 3)]),
      re('retext-noWithReasonWalksDown~3-$w', 'card-bash-$w.ansi', [...cursorTo(1, 2), ...cursorTo(2, 3), ...cursorTo(3, 4)]),
      re('retext-noWithReasonWalksDown~4-$w', 'card-bash-no-amend-$w.ansi', [
        ['No, and tell Claude what to do differe', 'No, too early'],
      ]),
      re('retext-noteNeedsCursorOnYes-$w', 'card-bash-$w.ansi', cursorTo(1, 2)),
      re('retext-planChange-$w', 'card-plan-change-$w.ansi', [
        ['Tell Claude what to change', 'two lanterns'],
      ]),
    ],
    re('retext-previewNotesSteps-100', 'card-ask-preview-notes-100.ansi', [
      ['Add notes on this design…', 'brass lamp'],
    ]),
  ];
}

Map<String, List<dynamic>> _pending() {
  final files = [
    for (final f in Directory(_dir).listSync())
      if (f.path.endsWith('.pending.json')) f.uri.pathSegments.last,
  ]..sort();
  final pending = <String, List<dynamic>>{
    for (final f in files) f.replaceFirst('.pending.json', ''): jsonDecode(_file(f)) as List<dynamic>,
    'card-ask-single-uk': jsonDecode(_uk(_file('card-ask-single.pending.json'))) as List<dynamic>,
    'discussNeedsItsLabel': jsonDecode(_file('card-ask-single.pending.json')) as List<dynamic>,
  };

  // prompt_match_test.dart's `_call(name, edit)` calls, each edit copied verbatim
  Map<String, dynamic> call(String set, [Map<String, dynamic> Function(Map<String, dynamic>)? edit]) {
    final m = jsonDecode(jsonEncode(pending[set]!.first)) as Map<String, dynamic>;
    return edit == null ? m : edit(m);
  }

  Map<String, dynamic> withInput(Map<String, dynamic> m, void Function(Map<String, dynamic>) f) {
    f(m['input'] as Map<String, dynamic>);
    return m;
  }

  Map<String, dynamic> sub({String? type, String? name, String id = 'toolu_sub'}) => call('card-subagent-bash', (m) {
    m.remove('agentType');
    return m
      ..['id'] = id
      ..['agentType'] = type
      ..['agentName'] = name;
  });

  final mutated = <String, List<Map<String, dynamic>>>{
    'otherCallDoesNotMatch': [call('card-bash', (m) => withInput(m, (i) => i['command'] = 'touch /tmp/other.txt'))],
    'twoMatchesGoToPanel': [call('card-bash', (m) => m..['id'] = 'toolu_second')],
    'bashPrefixCommandDoesNotMatch': [
      call('card-bash', (m) {
        m['id'] = 'toolu_prefix';
        return withInput(m, (i) => i['command'] = 'touch /tmp/elis-fixture-lantern-keeper');
      }),
    ],
    'editAndWriteAnchorOnContentToo': [
      call('card-edit', (m) => withInput(m, (i) => i['new_string'] = 'delta')),
      call('card-write', (m) => withInput(m, (i) => i['content'] = 'omega\nbeta\n')),
      call('card-edit', (m) => withInput(m, (i) => i['new_string'] = '')),
    ],
    'mcpAnchorsOnItsToolName': [call('card-mcp', (m) => m..['name'] = 'mcp__claude_ai_Claude_Docs__read')],
    'mcpWithoutArgumentsHasNoCard': [call('card-mcp', (m) => m..['input'] = <String, dynamic>{})],
    'mcpDoesNotAnchorAnotherToolsDialog': [
      call('card-mcp', (m) => m..['input'] = <String, dynamic>{'path': 'tmp'}),
      call('card-mcp', (m) => m..['input'] = <String, dynamic>{'items': 'topic.instructions'}),
    ],
    'mcpShortValueDoesNotAnchorABashDialog': [call('card-mcp', (m) => m..['input'] = <String, dynamic>{'n': 1})],
    'mcpValueMustFollowItsKey': [
      call('card-mcp', (m) => m..['input'] = <String, dynamic>{'items': 'topic'}),
      call(
        'card-mcp',
        (m) => m
          ..['input'] = <String, dynamic>{
            'topics': ['topic.index'],
          },
      ),
    ],
    'subagentSourceNeedsTheHeader': [
      call('card-subagent-bash', (m) => m..['source'] = 'main'),
      call(
        'card-bash',
        (m) => m
          ..['source'] = 'a1'
          ..['agentType'] = 'general-purpose',
      ),
    ],
    'subagentHeaderNamesTypeOrName': [
      sub(type: 'general-purpose'),
      sub(name: 'general-purpose'),
      sub(type: 'Explore'),
      sub(),
      sub(type: 'general-purpose', id: 'toolu_other'),
    ],
    'clippedInputHasNoCard': [
      call('card-bash', (m) {
        m.remove('input');
        return m..['clipped'] = true;
      }),
    ],
    'planAnchorsOnHeadingWithoutFile': [call('card-plan', (m) => withInput(m, (i) => i.remove('planFilePath')))],
    'webFetchTrailingSlash': [
      call('card-webfetch', (m) => withInput(m, (i) => i['url'] = 'https://example.org')),
      call('card-webfetch', (m) => withInput(m, (i) => i['url'] = 'https://example.org/page')),
    ],
    'unknownToolHasNoKind': [call('card-bash', (m) => m..['name'] = 'NotebookEdit')],
  };
  for (final MapEntry(:key, :value) in mutated.entries) {
    for (final (i, m) in value.indexed) {
      pending[_n('mut-$key', i)] = [m];
    }
  }
  return pending;
}

List<int>? _pair((int, int)? p) => p == null ? null : [p.$1, p.$2];

Map<String, dynamic> _screen(ClaudeScreen s) => {
  'bottomStack': s.bottomStack,
  'dialog': s.dialog,
  'idle': s.idle,
  'agy': s.agy,
  'busy': s.busy,
  'input': s.input,
  'inputRows': _pair(s.inputRows),
  'draft': s.draft,
  'pastePlaceholder': s.pastePlaceholder,
  'working': s.working,
  'waiting': s.waiting,
  'limit': s.limit,
  'queued': s.queued,
  'statusRows': s.statusRows,
  'streaming': _pair(s.streaming),
  'interrupted': s.interrupted,
  'mode': s.mode?.name,
  'modeText': s.modeText,
  'shells': s.shells,
  'workflows': [
    for (final w in s.workflows)
      {'name': w.name, 'progress': w.progress, 'count': w.count, 'elapsed': w.elapsed, 'detail': w.detail, 'running': w.running},
  ],
};

Map<String, dynamic>? _dialog(PromptDialog? d) => d == null
    ? null
    : {
        'top': d.top,
        'header': d.header,
        'body': d.body,
        'boxed': d.boxed,
        'question': d.question,
        'footer': d.footer,
        'review': d.review,
        'preview': d.preview,
        'answers': d.answers,
        'reviewQuestions': d.reviewQuestions,
        'options': [
          for (final o in d.options)
            {
              'number': o.number,
              'label': o.label,
              'checked': o.checked,
              'cursor': o.cursor,
              'belowRule': o.belowRule,
              'row': o.row,
              'lastRow': o.lastRow,
            },
        ],
      };

Map<String, dynamic> _write(GateWrite w) => switch (w) {
  TextWrite(:final text) => {'text': text},
  KeyWrite(:final key) => {'key': key.name},
  PasteWrite(:final text) => {'paste': text},
};

Map<String, dynamic> _question(QuestionAnswer q) => {'labels': q.labels, 'other': q.other, 'notes': q.notes};

Map<String, dynamic> _answerJson(CardAnswer a) => switch (a) {
  AskAnswer(:final questions) => {'kind': 'ask', 'questions': [for (final q in questions) _question(q)]},
  AskDiscuss() => {'kind': 'discuss'},
  AskCancel() => {'kind': 'cancel'},
  OptionAnswer(:final label) => {'kind': 'option', 'label': label},
  NoteAnswer(:final yes, :final text) => {'kind': 'note', 'yes': yes, 'text': text},
  PlanChange(:final text) => {'kind': 'planChange', 'text': text},
};

List<CardAnswer> _answers(PromptMatch m) {
  final numbered = [
    for (final o in m.dialog.options)
      if (o.number != null) o.label,
  ];
  switch (m.kind) {
    case PromptKind.permission:
      return [
        for (final l in numbered) OptionAnswer(l),
        NoteAnswer(yes: true, text: 'mind the stairs'),
        NoteAnswer(yes: false, text: 'too early'),
      ];
    case PromptKind.plan:
      return [for (final l in numbered) OptionAnswer(l), PlanChange('two lanterns')];
    case PromptKind.ask:
      final qs = [for (final q in m.call.input!['questions'] as List<dynamic>) q as Map<String, dynamic>];
      List<Map<String, dynamic>> options(Map<String, dynamic> q) => [for (final o in q['options'] as List<dynamic>) o as Map<String, dynamic>];
      String label(Map<String, dynamic> q, int k) => options(q)[k]['label'] as String;
      bool multi(Map<String, dynamic> q) => q['multiSelect'] == true;
      bool preview(Map<String, dynamic> q) => options(q).any((o) => o['preview'] != null);
      final most = qs.map((q) => options(q).length).reduce(max);
      return [
        for (var k = 0; k < most; k++)
          AskAnswer([
            for (final q in qs) QuestionAnswer(labels: [label(q, min(k, options(q).length - 1))]),
          ]),
        AskAnswer([for (final _ in qs) const QuestionAnswer(other: 'a spare lens')]),
        if (qs.any(multi))
          AskAnswer([
            for (final q in qs)
              QuestionAnswer(labels: [label(q, 0), if (multi(q) && options(q).length > 2) label(q, 2)]),
          ]),
        if (qs.any(preview))
          AskAnswer([
            for (final q in qs) QuestionAnswer(labels: [label(q, 0)], notes: preview(q) ? 'brass lamp' : null),
          ]),
        AskAnswer([for (final _ in qs) const QuestionAnswer(other: '  ')]),
        AskDiscuss(),
        AskCancel(),
      ];
  }
}

Map<String, dynamic> _built() {
  final pending = _pending();
  // calls are read back from the JSON the file stores, so ElisCore decodes exactly these
  final stored = jsonDecode(jsonEncode(pending)) as Map<String, dynamic>;
  final calls = <String, List<(String, PendingCall)>>{
    for (final MapEntry(:key, :value) in stored.entries)
      key: [for (final (i, m) in (value as List<dynamic>).indexed) ('$key#$i', PendingCall.fromJson(m as Map<String, dynamic>))],
  };
  final all = [for (final set in calls.values) ...set];
  String idOf(PendingCall c) => all.firstWhere((e) => identical(e.$2, c)).$1;

  final specs = _specs(pending);
  final names = [for (final s in specs) s['name'] as String];
  expect(names.toSet().length, names.length, reason: 'grid names are unique');
  final grids = {for (final s in specs) s['name'] as String: _build(s)};

  List<PendingCall> setOf(String name) {
    final bare = name.replaceFirst(RegExp(r'~text$'), '').replaceFirst(RegExp(r'-\d+$'), '');
    return [for (final e in calls[bare] ?? calls[name] ?? const <(String, PendingCall)>[]) e.$2];
  }

  final records = <Map<String, dynamic>>[];
  final answers = <Map<String, dynamic>>[];
  for (final spec in specs) {
    final name = spec['name'] as String, g = grids[name]!, d = PromptDialog.read(g);
    final m = d == null || !g.colours ? null : matchPrompt(d, setOf(name));
    records.add({
      'name': name,
      for (final e in spec.entries)
        if (e.key != 'name' && e.key != 'colours') e.key: e.value,
      'colours': g.colours,
      'screen': _screen(ClaudeScreen.read(g)),
      'dialog': _dialog(d),
      'anchors': [
        if (d != null)
          for (final (id, c) in all)
            if (anchored(d, c)) id,
      ],
      'state': d == null
          ? {'kind': 'none'}
          : m == null
          ? {'kind': 'unmatched'}
          : {'kind': 'matched', 'call': idOf(m.call), 'prompt': m.kind.name, 'question': m.question},
    });
    if (m == null) continue;
    final suffix = RegExp(r'-\d+$').firstMatch(name)!.group(0)!;
    final probes = [for (final n in names) if (n.endsWith(suffix)) grids[n]!];
    String bits(bool Function(Grid g) f) => [for (final p in probes) f(p) ? '1' : '0'].join();
    for (final a in _answers(m)) {
      List<GateStep> steps;
      var error = false;
      try {
        steps = cardSteps(m, a);
      } catch (e) {
        if (e is! ArgumentError || e is RangeError) rethrow;
        steps = const [];
        error = true;
      }
      answers.add({
        'grid': name,
        'call': idOf(m.call),
        'answer': _answerJson(a),
        'error': error,
        'writes': [for (final s in steps) _write(s.write)],
        'ready': [for (final s in steps) bits(s.ready)],
        'done': [for (final s in steps) bits(s.done)],
      });
    }
  }

  String? matchId(String grid, List<String> ids) {
    final m = matchPrompt(PromptDialog.read(grids[grid]!), [for (final id in ids) all.firstWhere((e) => e.$1 == id).$2]);
    return m == null ? null : idOf(m.call);
  }

  return {
    'captures': 'mobile/$_dir',
    'pending': pending,
    'grids': records,
    'matches': [
      for (final (grid, ids) in [
        ('card-bash', ['card-bash#0', 'mut-twoMatchesGoToPanel#0']),
        ('card-bash', ['card-bash#0', 'card-write#0']),
        ('card-bash', ['mut-bashPrefixCommandDoesNotMatch#0', 'card-bash#0']),
        ('card-subagent-bash', ['mut-subagentHeaderNamesTypeOrName#0', 'mut-subagentHeaderNamesTypeOrName~5#0']),
      ])
        for (final w in _widths) {'grid': '$grid-$w', 'calls': ids, 'match': matchId('$grid-$w', ids)},
    ],
    'answers': answers,
  };
}

void main() {
  test('sharedVectorsMatchThePhone', () {
    final built = _built();
    // each paste kind keeps a positive done vector, so the port's done check for it is pinned
    String kind(Map<String, dynamic> a) => switch (a['kind']) {
      'ask' => (a['questions'] as List).any((q) => q['notes'] != null) ? 'notes' : 'other',
      'note' => a['yes'] == true ? 'note yes' : 'note no',
      final k => k as String,
    };
    final positive = <String, int>{};
    for (final a in built['answers'] as List<Map<String, dynamic>>) {
      final writes = a['writes'] as List, done = a['done'] as List;
      for (var i = 0; i < writes.length; i++) {
        if ((writes[i] as Map).containsKey('paste') && (done[i] as String).contains('1')) {
          positive.update(kind(a['answer'] as Map<String, dynamic>), (n) => n + 1, ifAbsent: () => 1);
        }
      }
    }
    expect(positive.keys.toSet(), containsAll(['other', 'notes', 'note yes', 'note no', 'planChange']), reason: '$positive');
    final file = File(_out);
    if (Platform.environment['UPDATE_VECTORS'] == '1') file.writeAsStringSync('${const JsonEncoder.withIndent(' ').convert(built)}\n');
    expect(jsonDecode(file.readAsStringSync()), jsonDecode(jsonEncode(built)));
  }, timeout: const Timeout(Duration(minutes: 5)));
}
