import 'package:elis_mobile/assistant/assistant_model.dart';
import 'package:elis_mobile/client.dart';
import 'package:elis_mobile/main.dart';
import 'package:elis_mobile/model.dart';
import 'package:elis_mobile/screens/home.dart';
import 'package:elis_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'shots.dart';

// (question tagging @relay-tls, overview, what Elis sent it, its reply)
const _chat = {
  'en': (
    'What needs my attention? Ask @relay-tls how the tests are going.',
    'Here’s where things stand:\n\n'
        '- **Needs you:** @pair-link wants to `git push`.\n'
        '- **Working:** @side-filter (step 3 of 5), @relay-tls (`make test`).\n'
        '- **Done:** @docs-sync updated the docs.\n\n'
        'Asked @relay-tls about the tests.',
    'How are the tests going?',
    '182 of 214 passed, no failures. About two minutes left.',
  ),
  'uk': (
    'Що потребує моєї уваги? Спитай @relay-tls, як там тести.',
    'Ось що зараз відбувається:\n\n'
        '- **Чекає на вас:** @pair-link просить `git push`.\n'
        '- **Працюють:** @side-filter (крок 3 з 5), @relay-tls (`make test`).\n'
        '- **Готово:** @docs-sync оновив документацію.\n\n'
        'Спитала @relay-tls про тести.',
    'Як там тести?',
    'Пройшло 182 тести з 214, збоїв немає. Лишилося хвилини дві.',
  ),
  'ru': (
    'Что требует моего внимания? Спроси @relay-tls, как там тесты.',
    'Вот что сейчас происходит:\n\n'
        '- **Ждёт вас:** @pair-link хочет сделать `git push`.\n'
        '- **Работают:** @side-filter (шаг 3 из 5), @relay-tls (`make test`).\n'
        '- **Готово:** @docs-sync обновил документацию.\n\n'
        'Спросила @relay-tls про тесты.',
    'Как там тесты?',
    'Прошло 182 из 214, падений нет. Осталось минуты две.',
  ),
};

// an earlier answer, so the transcript starts just under the sheet's handle; an earlier bubble would show only its cut edge
const _earlier = {
  'en': 'Started `make test` in @relay-tls.',
  'uk': 'Запустила `make test` в @relay-tls.',
  'ru': 'Запустила `make test` в @relay-tls.',
};

class _Model extends ElisModel {
  _Model(this.entries) : super(Pairing(name: 'MacBook Pro', host: '192.168.1.24', port: 1, token: 't', fingerprint: 'f')) {
    state = LinkState.connected;
    loaded = true;
    launcherIds = ['terminal', 'claude', 'codex', 'opencode', 'antigravity'];
    workspaces = [
      Workspace({
        'id': 'w1',
        'handle': 'elis',
        'name': 'elis',
        'tint': 'purple',
        'active': true,
        'sessions': [
          {'id': 's1', 'handle': 'pair-link', 'name': 'Pair link', 'agent': 'codex', 'status': 'blocked'},
          {'id': 's2', 'handle': 'side-filter', 'name': 'Sidebar filter', 'agent': 'claude', 'status': 'active'},
          {'id': 's3', 'handle': 'relay-tls', 'name': 'Relay TLS', 'agent': 'antigravity', 'status': 'active'},
          {'id': 's4', 'handle': 'docs-sync', 'name': 'Docs sync', 'agent': 'opencode', 'status': 'completed'},
        ],
      }),
    ];
    assistant = AssistantState.fromJson({'provider': 'claude', 'providers': ['claude', 'codex', 'antigravity'], 'running': false});
  }

  final List<Map> entries;

  @override
  Future<Map<String, dynamic>> call(String cmd, {String? target, Map<String, dynamic>? args, bool windowed = true}) async =>
      cmd == 'assistant.read' ? {'assistant': {'entries': entries}} : {};

  @override
  Future<void> refresh() async {}
}

void main() {
  for (final loc in storeLocales) {
    testWidgets('ask_elis $loc', (t) async {
      await storeFonts();
      storeView(t);
      final (ask, overview, sent, reply) = _chat[loc]!;
      final m = _Model([
        {'id': 'e0', 'kind': 'assistant', 'text': _earlier[loc]!, 'ts': 0},
        {'id': 'e1', 'kind': 'user', 'text': ask, 'ts': 1},
        {'id': 'e2', 'kind': 'assistant', 'text': overview, 'ts': 2},
        {'id': 'e4', 'kind': 'sent', 'text': sent, 'to': ['s3'], 'ts': 4},
        {'id': 'e5', 'kind': 'reply', 'text': reply, 'from': 's3', 'ts': 5},
      ]);
      await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: buildTheme(), home: HomeScreen(model: m, computers: Computers())));
      await t.pump();
      await t.tap(find.byKey(const Key('askElis')));
      await t.pump(); // the sheet's animation starts its clock on this frame
      await t.pump(const Duration(milliseconds: 800));
      final first = find.byKey(const ValueKey('e0'));
      expect(t.getRect(first).top, greaterThanOrEqualTo(t.getRect(find.ancestor(of: first, matching: find.byType(Scrollable)).first).top));
      await shoot(t, loc, 'ask_elis');
      await t.pump(const Duration(milliseconds: 200));
      await t.pumpWidget(const SizedBox());
    }, skip: storeSkip);
  }
}
