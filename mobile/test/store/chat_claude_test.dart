import 'dart:convert';

import 'package:elis_mobile/link/frame.dart';
import 'package:elis_mobile/model.dart';
import 'package:elis_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../mux_test.dart' show frame;
import '../session_term_test.dart' show Harness, treeOf;
import '../support/ansi.dart';
import 'shots.dart';

/// What a person and Claude wrote, per locale: the prompt, the note before the edit, and the closing summary.
const _text = {
  'en': (
    'On the home screen, show the session folder under its name when there is no context line. And add a test.',
    "The subtitle falls back to the agent only. I'll put the folder in front of it:",
    'Now a widget test, then the suite:',
    'Done. A row without context now reads:\n\n`~/Dev/elis · claude`\n\n'
        '- new test `cwdShowsWithoutContext`\n'
        '- all 87 tests pass',
  ),
  'uk': (
    'На головному екрані показуй теку сесії під її назвою, коли немає рядка контексту. І додай тест.',
    'Зараз підпис показує лише агента. Додам теку перед ним:',
    'Тепер віджет-тест і запуск усіх тестів:',
    'Готово. Рядок без контексту тепер виглядає так:\n\n`~/Dev/elis · claude`\n\n'
        '- новий тест `cwdShowsWithoutContext`\n'
        '- усі 87 тестів проходять',
  ),
  'ru': (
    'На главном экране показывай папку сессии под её названием, если нет строки контекста. И добавь тест.',
    'Сейчас подпись показывает только агента. Добавлю папку перед ним:',
    'Теперь виджет-тест и прогон всего набора:',
    'Готово. Строка без контекста теперь выглядит так:\n\n`~/Dev/elis · claude`\n\n'
        '- новый тест `cwdShowsWithoutContext`\n'
        '- все 87 тестов проходят',
  ),
};

List<Map<String, Object>> _items(String loc) {
  final (ask, note, check, done) = _text[loc]!;
  return [
    {'kind': 'user', 'uuid': 'u1', 'text': ask, 'promptSource': 'typed', 'origin': 'human'},
    {'kind': 'tool', 'uuid': 'g1', 'id': 'toolu_1', 'name': 'Grep', 'arg': '"context.isNotEmpty" lib/screens', 'readOnly': true, 'mark': 'ok'},
    {'kind': 'thinking', 'uuid': 'k1', 'durationMs': 3000},
    {'kind': 'tool', 'uuid': 'r1', 'id': 'toolu_2', 'name': 'Read', 'arg': 'lib/screens/home.dart', 'readOnly': true, 'mark': 'ok'},
    {'kind': 'text', 'uuid': 'a1', 'text': note},
    {
      'kind': 'tool', 'uuid': 'e1', 'id': 'toolu_3', 'name': 'Edit', 'arg': 'lib/screens/home.dart', 'mark': '+1 −1',
      'file': 'home.dart',
      'patch': [
        {
          'oldStart': 214, 'oldLines': 3, 'newStart': 214, 'newLines': 3,
          'lines': [
            ' final sub = s.context.isNotEmpty',
            '     ? s.context',
            '-    : s.agent;',
            "+    : [s.shortCwd, s.agent].join(' · ');",
          ],
        },
      ],
    },
    {'kind': 'text', 'uuid': 'a2', 'text': check},
    {'kind': 'tool', 'uuid': 't1', 'id': 'toolu_4', 'name': 'Edit', 'arg': 'test/home_test.dart', 'mark': '+14'},
    {'kind': 'tool', 'uuid': 'b1', 'id': 'toolu_5', 'name': 'Bash', 'arg': 'flutter test', 'mark': 'ok', 'exitCode': 0, 'output': '00:04 +87: All tests passed!'},
    {'kind': 'text', 'uuid': 'a3', 'text': done},
  ];
}

const _rule = '\x1b[38;2;110;110;118m─────────────────────────────────────────────\x1b[39m';

/// An idle Claude Code screen: the input box between its rules, a statusline and the mode line.
final _idle = gridFromAnsi([
  for (var i = 0; i < 18; i++) '',
  _rule,
  '❯ ',
  _rule,
  '\x1b[38;2;150;150;160mContext \x1b[38;2;120;200;140m31%\x1b[38;2;150;150;160m | 5h: 22% | \x1b[38;2;200;140;230mrow-subtitle\x1b[39m',
  '  \x1b[38;2;175;135;255m⏵⏵ accept edits on\x1b[38;2;150;150;160m (shift+tab to cycle)\x1b[39m',
].join('\n'));

void main() {
  for (final loc in storeLocales) {
    testWidgets('chat_claude $loc', (t) async {
      await storeFonts();
      storeView(t);
      ComposerPref.shown = true;
      addTearDown(() => ComposerPref.shown = false);
      final h = Harness(
          t,
          treeOf(session: {
            'name': 'row-subtitle',
            'agent': 'claude',
            'agentSessionId': 'c1',
            'status': 'completed',
            'cwd': '/Users/me/Dev/elis/mobile',
          }));
      h.r.transcript = {
        'transcript': 't1',
        'size': 9,
        'start': 0,
        'next': 9,
        'items': _items(loc),
        'meta': {
          'model': 'claude-opus-4-5',
          'effort': 'high',
          'permissionMode': 'acceptEdits',
          'pr': {'prNumber': 148, 'prRepository': 'NaikSoftware/elis', 'prUrl': 'https://github.com/NaikSoftware/elis/pull/148'},
        },
      };
      await h.start();
      // the same app without the debug banner; Android's symbol fallback draws Inter's missing ▸ ▾
      final base = buildTheme();
      await t.pumpWidget(MaterialApp(
          navigatorKey: h.nav,
          debugShowCheckedModeBanner: false,
          theme: base.copyWith(textTheme: base.textTheme.apply(fontFamilyFallback: const ['NotoSansSymbols2'])),
          home: const SizedBox()));
      await h.opened();
      for (final v in h.vts) {
        v.lines = _idle.rows;
      }
      h.r.send(frame(LinkKind.data, 2, utf8.encode('x')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 800));
      for (final key in ['tool-e1', 'group-t1']) {
        await t.tap(find.byKey(ValueKey(key)).last); // the group's row and its _Expandable share the key
        await t.pump(const Duration(milliseconds: 400));
      }
      await t.pump(const Duration(milliseconds: 400));
      await shoot(t, loc, 'chat_claude');
      await t.pump(const Duration(milliseconds: 200));
      await h.stop();
    }, skip: storeSkip);
  }
}
