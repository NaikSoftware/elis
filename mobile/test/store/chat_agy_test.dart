import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:elis_mobile/client.dart';
import 'package:elis_mobile/link/frame.dart';
import 'package:elis_mobile/model.dart';
import 'package:elis_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../mux_test.dart' show frame, pairing;
import '../session_term_test.dart' show Harness, treeOf;
import '../support/ansi.dart';
import 'shots.dart';

/// What a person and Antigravity wrote, per locale.
class _Copy {
  const _Copy(this.ask, this.look, this.cause, this.verify, this.tests, this.done);
  final String ask, look, cause, verify, tests, done;
}

const _copy = {
  'en': _Copy(
    'After a reconnect, every alert arrives twice. Find the cause, fix it and run the tests.',
    "I'll start by checking where the phone turns relay events into alerts.",
    'Found it: after a reconnect, `events.read` restarts from cursor `0` and replays old events.',
    "Now I'll verify it with the tests.",
    'Run the watch tests',
    '**Done.** The event cursor now survives a reconnect, so each alert shows exactly once. '
        'I added `reconnectReplaysNoAlert` to keep it that way.',
  ),
  'uk': _Copy(
    'Після перепідключення кожне сповіщення приходить двічі. Знайди причину, виправ і запусти тести.',
    'Перевірю, де події ретранслятора стають сповіщеннями.',
    'Знайшов: після перепідключення `events.read` читає з курсора `0` і повторює старі події.',
    'Тепер перевірю тестами.',
    'Запустити тести watch',
    '**Готово.** Курсор подій тепер зберігається після перепідключення, тож кожне сповіщення приходить один раз. '
        'Новий тест: `reconnectReplaysNoAlert`.',
  ),
  'ru': _Copy(
    'После переподключения уведомления дублируются. Найди причину, исправь и прогони тесты.',
    'Сначала найду, где создаются уведомления.',
    'Нашёл: после переподключения `events.read` читает с курсора `0` и повторяет старые события.',
    'Теперь проверю тестами.',
    'Запустить тесты watch',
    '**Готово.** Курсор событий теперь сохраняется при переподключении, и каждое уведомление приходит один раз. '
        'Новый тест: `reconnectReplaysNoAlert`.',
  ),
};

const _file = '/Users/me/Dev/elis/mobile/lib/watch.dart';

/// The items AntigravityTranscript emits for these planner steps: thinking, text and tool calls.
List<Map<String, Object>> _items(_Copy c) => [
      {'kind': 'user', 'uuid': '1', 'text': c.ask, 'promptSource': 'typed', 'time': '2026-11-29T10:12:00Z'},
      {'kind': 'thinking', 'uuid': '2#thinking'},
      {'kind': 'text', 'uuid': '2#text', 'text': c.look},
      {'kind': 'tool', 'uuid': '2#tool0', 'id': '2.0', 'name': 'grep_search', 'arg': 'events.read', 'readOnly': true,
        'output': "lib/watch.dart:61:  final r = await mux.call('events.read', {'from': 0});"},
      {'kind': 'tool', 'uuid': '2#tool1', 'id': '2.1', 'name': 'view_file', 'arg': 'watch.dart', 'file': _file, 'readOnly': true},
      {'kind': 'text', 'uuid': '4#text', 'text': c.cause},
      {'kind': 'tool', 'uuid': '4#tool0', 'id': '4.0', 'name': 'edit_file', 'arg': 'watch.dart', 'file': _file, 'mark': 'ok'},
      {'kind': 'text', 'uuid': '5#text', 'text': c.verify},
      {'kind': 'tool', 'uuid': '5#tool0', 'id': '5.0', 'name': 'run_command', 'arg': c.tests, 'mark': 'ok', 'exitCode': 0,
        'output': '\$ flutter test test/watch_test.dart\n'
            '00:03 +13: reconnectReplaysNoAlert\n'
            '00:04 +14: All tests passed!\n'
            'Command exited with code 0'},
      {'kind': 'text', 'uuid': '6#text', 'text': c.done},
    ];

void main() {
  for (final loc in storeLocales) {
    testWidgets('chat_agy $loc', (t) async {
      await storeFonts();
      storeView(t);
      final items = _items(_copy[loc]!);
      final h = Harness(t, treeOf(session: {
        'agent': 'antigravity',
        'name': 'alert-dedupe',
        'cwd': '/Users/me/Dev/elis',
        'status': 'completed',
      }));
      h.r.transcript = {
        'transcript': 't1', 'size': items.length, 'start': 0, 'next': items.length, 'items': items,
        'meta': {'model': 'gemini-4-neon-high'},
      };
      // Harness.start without its debug banner, and with the symbol fallback Android's system fonts give `▸`
      h.m = ElisModel(pairing, open: (p, {preferBluetooth = false}) => Connection.open(p, tls: (p, _) async => h.r.link))..start();
      final theme = buildTheme();
      await t.pumpWidget(MaterialApp(
          navigatorKey: h.nav,
          debugShowCheckedModeBanner: false,
          theme: theme.copyWith(textTheme: theme.textTheme.apply(fontFamilyFallback: monoFallback)),
          home: const SizedBox()));
      await t.pump(const Duration(milliseconds: 10));
      unawaited(h.nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => h.screen())));
      await t.pump(const Duration(milliseconds: 400));
      await h.opened();
      final idle = gridFromAnsi(File('test/fixtures/grid/agy-idle-70.ansi').readAsStringSync().replaceFirst(' ' * 20, ' ' * 12).replaceFirst(' · Gemini 4 Neon · high', '')
          // gridFromAnsi keeps palette SGRs as raw indices, which paint black; the real VT resolves them
          .replaceAll('\x1b[0;90m', '\x1b[0;38;2;150;150;160m')
          .replaceAll('\x1b[0;32m', '\x1b[0;38;2;95;215;135m')
          .replaceAll('\x1b[0;94m', '\x1b[0;38;2;110;150;255m'));
      for (final v in h.vts) {
        v.lines = idle.rows;
      }
      h.r.send(frame(LinkKind.data, 2, utf8.encode('x'))); // the watch channel redraws
      await t.pump();
      await t.pump(const Duration(milliseconds: 800));
      await t.tap(find.text(_copy[loc]!.tests)); // the run's output opens under it
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await shoot(t, loc, 'chat_agy');
      await t.pump(const Duration(milliseconds: 200));
      await h.stop();
    }, skip: storeSkip);
  }
}
