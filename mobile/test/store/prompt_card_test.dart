import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:elis_mobile/chat/prompt_cards.dart';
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

typedef _Text = ({String title, String ask, String found, String question, String header, List<(String, String)> options});

const _copy = <String, _Text>{
  'en': (
    title: 'Phone relay reconnect',
    ask: 'When the Mac sleeps, the phone drops off the relay and never reconnects. Fix it in the client.',
    found: '`Connection` just goes **offline** and never retries. Which policy do you want?',
    question: 'How should the phone retry when the relay drops?',
    header: 'Retry',
    options: [
      ('Exponential backoff', '1 s, 2 s, 4 s… up to 30 s'),
      ('Every 5 seconds', 'Simple, but drains the battery'),
      ('Only on network change', 'Waits for Wi-Fi or mobile data'),
    ],
  ),
  'uk': (
    title: 'Автоперепідключення',
    ask: 'Коли Mac засинає, телефон втрачає зв’язок із ретранслятором. Виправ.',
    found: '`Connection` переходить в **offline** і більше не пробує. Обери політику:',
    question: 'Як перепідключатися до ретранслятора?',
    header: 'Повторні спроби',
    options: [
      ('Експоненційна затримка', '1 с, 2 с, 4 с… до 30 с'),
      ('Кожні 5 секунд', 'Просто, але розряджає батарею'),
      ('Лише при зміні мережі', 'Чекає на Wi-Fi або мобільний інтернет'),
    ],
  ),
  'ru': (
    title: 'Автопереподключение',
    ask: 'Когда Mac засыпает, телефон теряет связь с relay-сервером и не переподключается. Почини.',
    found: '`Connection` уходит в **offline** и больше не пытается переподключиться. Выбери политику:',
    question: 'Как переподключаться к relay-серверу?',
    header: 'Повторы',
    options: [
      ('Экспоненциальная задержка', '1 с, 2 с, 4 с… до 30 с'),
      ('Каждые 5 секунд', 'Просто, но разряжает батарею'),
      ('Только при смене сети', 'Ждёт Wi-Fi или мобильный интернет'),
    ],
  ),
};

const _callId = 'toolu_01Rk7reconnectPolicy';

/// The captured AskUserQuestion dialog with the agent's words swapped, so the card anchors to the localized call.
String _dialog(_Text x) {
  const en = [
    ('North Cape', 'A cold rocky point.'),
    ('Harbour light on the long southern breakwater', 'A calm port town.'),
    ('Island tower', 'Far out at sea.'),
  ];
  var s = File('test/fixtures/grid/card-ask-single-100.ansi')
      .readAsStringSync()
      .replaceAll('Which lighthouse should the story visit?', x.question)
      .replaceAll('Lighthouse', x.header);
  for (var i = 0; i < en.length; i++) {
    s = s.replaceAll(en[i].$1, x.options[i].$1).replaceAll(en[i].$2, x.options[i].$2);
  }
  return s;
}

Map<String, Object> _page(_Text x) {
  var at = 0;
  Map<String, Object> item(String kind, Map<String, Object> m) {
    at += 400;
    return {'kind': kind, 'uuid': 'i$at', 'at': at, 'time': '2026-11-28T10:${(at ~/ 400).toString().padLeft(2, '0')}:00.000Z', ...m};
  }

  final call = {
    'questions': [
      {
        'question': x.question,
        'header': x.header,
        'multiSelect': false,
        'options': [
          for (final (label, description) in x.options) {'label': label, 'description': description},
        ],
      },
    ],
  };
  return {
    'transcript': 't1',
    'size': 9000,
    'start': 0,
    'next': 9000,
    'items': [
      item('user', {'text': x.ask, 'promptSource': 'typed', 'origin': 'human'}),
      // args as ElisCore's shortArgument writes them: a Read's basename, none for Grep or AskUserQuestion
      item('tool', {'id': 'toolu_r1', 'name': 'Read', 'arg': 'client.dart', 'readOnly': true, 'file': '/Users/me/Dev/elis/mobile/lib/client.dart'}),
      item('tool', {'id': 'toolu_r2', 'name': 'Grep', 'readOnly': true}),
      item('tool', {'id': 'toolu_r3', 'name': 'Read', 'arg': 'model.dart', 'readOnly': true, 'file': '/Users/me/Dev/elis/mobile/lib/model.dart'}),
      item('text', {'text': x.found}),
      item('tool', {'id': _callId, 'name': 'AskUserQuestion', 'running': true}),
    ],
    'pending': [
      {'id': _callId, 'uuid': 'p1', 'source': 'main', 'name': 'AskUserQuestion', 'input': call},
    ],
    'meta': {'title': x.title, 'model': 'claude-opus-4-5', 'effort': 'high'},
  };
}

/// The app theme with the bundled symbols font as fallback: Android's system fonts draw `▸`, flutter_test's Inter does not.
ThemeData _theme() {
  final t = buildTheme();
  return t.copyWith(
    textTheme: t.textTheme.apply(fontFamilyFallback: monoFallback),
    primaryTextTheme: t.primaryTextTheme.apply(fontFamilyFallback: monoFallback),
  );
}

void main() {
  for (final loc in storeLocales) {
    testWidgets('prompt_card $loc', (t) async {
      await storeFonts();
      storeView(t);
      final x = _copy[loc]!;
      final h = Harness(
        t,
        treeOf(session: {'name': 'relay-reconnect', 'agent': 'claude', 'agentSessionId': 'c1', 'status': 'blocked', 'cwd': '/Users/me/Dev/elis'}),
      );
      h.r.transcript = _page(x);
      // Harness.start, with fixed pumps: the blocked status keeps animating, so pumpAndSettle never settles
      h.m = ElisModel(pairing, open: (p, {preferBluetooth = false}) => Connection.open(p, tls: (p, _) async => h.r.link))..start();
      await t.pumpWidget(MaterialApp(
        navigatorKey: h.nav,
        debugShowCheckedModeBanner: false,
        theme: _theme(),
        // the blocked mark pulses; with animations off it rests at full opacity instead of a random phase
        builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(disableAnimations: true), child: child!),
        home: const SizedBox(),
      ));
      await t.pump(const Duration(milliseconds: 10));
      unawaited(h.nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => h.screen())));
      await t.pump(const Duration(milliseconds: 500));
      await h.opened(cols: 100, rows: 30);
      await t.pump(const Duration(milliseconds: 800));
      final rows = gridFromAnsi(_dialog(x)).rows;
      for (var i = 0; i < 2; i++) {
        for (final v in h.vts) {
          v.lines = rows;
        }
        h.r.send(frame(LinkKind.data, 2, utf8.encode('x'))); // the watch channel redraws; the card docks on the second
        await t.pump();
        await t.pump();
      }
      await t.pump(const Duration(milliseconds: 600));
      expect(find.byType(AskCard), findsOneWidget);
      await shoot(t, loc, 'prompt_card');
      await t.pump(const Duration(milliseconds: 200));
      await h.stop();
    }, skip: storeSkip);
  }
}
