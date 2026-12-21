import 'dart:convert';
import 'dart:io';

import 'package:elis_mobile/chat/mode.dart';
import 'package:elis_mobile/client.dart';
import 'package:elis_mobile/link/frame.dart';
import 'package:elis_mobile/model.dart';
import 'package:elis_mobile/screens/session.dart';
import 'package:elis_mobile/terminal/key_bar.dart' show KeyBar;
import 'package:elis_mobile/terminal/terminal_view.dart';
import 'package:elis_mobile/terminal/vt.dart';
import 'package:elis_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../mux_test.dart' show frame, json, pairing;
import '../session_term_test.dart' show Relay;
import '../support/vt_lib.dart';
import 'shots.dart';

// What the agent wrote, per locale; Codex's own chrome stays English, as the real CLI's does.
const _text = {
  'en': (
    prompt: 'Make the phone reconnect to the relay with backoff and cover it with a test',
    intro: 'I’ll start with how a dropped link reconnects today.',
    plan: ['Find where a dropped link reconnects', 'Add a capped exponential backoff', 'Cover the retry delays with a test'],
    summary: 'Reconnect now waits 1, 2, 4… up to 30 s, and an opened link resets the delay. Writing the test next.',
  ),
  'uk': (
    prompt: 'Зроби, щоб телефон перепідключався до relay з backoff, і покрий це тестом',
    intro: 'Спершу подивлюся, як зараз перепідключається обірване з’єднання.',
    plan: ['Знайти перепідключення обірваного з’єднання', 'Додати експоненційний backoff з лімітом', 'Покрити затримки повторів тестом'],
    summary: 'Тепер перепідключення чекає 1, 2, 4… до 30 с, а відкрите з’єднання скидає затримку. Далі пишу тест.',
  ),
  'ru': (
    prompt: 'Сделай, чтобы телефон переподключался к relay с backoff, и покрой это тестом',
    intro: 'Сначала посмотрю, как сейчас переподключается оборванное соединение.',
    plan: ['Найти переподключение оборванного соединения', 'Добавить экспоненциальный backoff с лимитом', 'Покрыть задержки повторов тестом'],
    summary: 'Теперь переподключение ждёт 1, 2, 4… до 30 с, а открытое соединение сбрасывает задержку. Дальше пишу тест.',
  ),
};

const _r = '\x1b[0m', _b = '\x1b[1m', _d = '\x1b[2m', _strike = '\x1b[9m';
const _cyan = '\x1b[36m', _green = '\x1b[32m', _red = '\x1b[31m', _magenta = '\x1b[35m';
const _band = '\x1b[48;2;36;36;44m'; // Codex's user-message and composer band

/// [text] wrapped to [width] columns, the first row after [first], the rest after [rest].
List<String> _wrap(String text, int width, String first, String rest, {String style = ''}) {
  final rows = <String>[];
  var line = '';
  for (final w in text.split(' ')) {
    final lead = (rows.isEmpty ? first : rest).replaceAll(RegExp(r'\x1b\[[0-9;]*m'), '');
    if (line.isNotEmpty && lead.length + line.length + 1 + w.length > width) {
      rows.add(line);
      line = w;
    } else {
      line = line.isEmpty ? w : '$line $w';
    }
  }
  rows.add(line);
  return [for (var i = 0; i < rows.length; i++) '${i == 0 ? first : rest}$style${rows[i]}$_r'];
}

String _banded(String s) => '$_band${s.replaceAll(_r, '$_r$_band')}\x1b[K$_r';

/// The Codex screen at [cols]x[rows]: history from the top (the oldest rows scroll off), the composer at the bottom.
String _codex(String loc, int cols, int rows) {
  final t = _text[loc]!;
  final w = cols - 2;
  const header = [' $_d>_$_r ${_b}OpenAI Codex$_r $_d(v0.63.0)$_r', ' ${_d}model:$_r     gpt-5.1-codex  $_cyan/model$_r to change', ' ${_d}directory:$_r ~/Dev/elis'];
  const inner = 44; // clear of the link icon in the top-right corner
  // the frame in the opaque colour faint text blends to: each box cell is its own half-alpha paragraph, so
  // faint neighbours double-blend where their glyphs overlap and the rules read as dashed
  const rule = '\x1b[38;2;117;116;123m';
  String boxed(String s) => '$rule│$_r$s\x1b[${inner + 2}G$rule│$_r';
  final history = [
    '$rule╭${'─' * inner}╮$_r',
    for (final h in header) boxed(h),
    '$rule╰${'─' * inner}╯$_r',
    '',
    // bands carry no blank padding rows: rows are 14 pt, 29.44 px here, so a seam between two shaded rows
    // antialiases darker unless it lands near a whole pixel, as this one (row 7) does
    for (final l in _wrap(t.prompt, w, '$_b›$_r ', '  ')) _banded(l),
    '',
    ..._wrap(t.intro, w, '$_d•$_r ', '  '),
    '',
    '$_green•$_r ${_b}Explored$_r',
    '  $_d└$_r ${_cyan}Search$_r reconnect in lib',
    '    ${_cyan}Read$_r client.dart',
    '',
    '$_green•$_r ${_b}Edited$_r lib/client.dart ($_green+14$_r $_red-3$_r)',
    '$_d   41$_r $_green+  final _backoff = Backoff(cap: _maxDelay);$_r',
    '$_d    …$_r', // hunk separator; the store fonts lack Codex's own ⋮
    '$_d  212$_r $_red-  _retry = Timer(_second, _connect);$_r',
    '$_d  212$_r $_green+  _retry = Timer(_backoff.next(), _connect);$_r',
    '$_d  230$_r $_green+  _backoff.reset();$_r',
    '',
    '$_green•$_r ${_b}Ran$_r ${_magenta}flutter$_r test test/client_test.dart',
    '  $_d└ 00:03 +41: All tests passed!$_r',
    '',
    '$_green•$_r ${_b}Updated Plan$_r',
    for (final (i, step) in t.plan.indexed)
      ..._wrap(step, w, '${i == 0 ? '  $_d└$_r ' : '    '}${i < 2 ? '$_green✔$_r ' : '□ '}', '      ', style: i < 2 ? '$_d$_strike' : ''),
    '',
    ..._wrap(t.summary, w, '$_d•$_r ', '  '),
  ];
  final bottom = [
    '$_cyan•$_r ${_b}Working$_r $_d(48s • esc to interrupt)$_r',
    '',
    _banded('$_b›$_r $_d${_band}Ask Codex to do anything'),
    '',
    '  ${_d}62% context left · ? for shortcuts$_r',
    '',
  ];
  final top = history.length + bottom.length + 1 > rows ? history.sublist(history.length + bottom.length + 1 - rows) : history;
  final out = StringBuffer('\x1b[?1049h\x1b[H\x1b[2J');
  for (final (i, l) in top.indexed) {
    out.write('\x1b[${i + 1};1H$l');
  }
  for (final (i, l) in bottom.indexed) {
    out.write('\x1b[${rows - bottom.length + i + 1};1H$l');
  }
  out.write('\x1b[${rows - 3};3H\x1b[?25h'); // the composer's caret
  return out.toString();
}

void main() {
  final lib = hostVtLib;
  for (final loc in storeLocales) {
    testWidgets('term_codex $loc', (t) async {
      await storeFonts();
      storeView(t);
      // a gesture-navigation inset, so the key bar's bottom edge is not the shot's last row
      t.view.padding = const FakeViewPadding(top: statusBar * shotDpr, bottom: 12 * shotDpr);
      t.view.viewPadding = const FakeViewPadding(top: statusBar * shotDpr, bottom: 12 * shotDpr);
      final relay = Relay({
        'workspaces': [
          {
            'id': 'w1',
            'name': 'elis',
            'sessions': [
              {
                'id': 's1',
                'name': 'relay-backoff',
                'status': 'active',
                'agent': 'codex',
                'cwd': '/Users/me/Dev/elis',
                'surfaces': [
                  {'id': 'surface:s1:left', 'kind': 'left', 'backedByZmx': true},
                ],
              },
            ],
          },
        ],
      });
      final m = ElisModel(pairing, open: (p, {preferBluetooth = false}) => Connection.open(p, tls: (p, _) async => relay.link))..start();
      ModePicks.pick('s1', ViewMode.term);
      addTearDown(() => ModePicks.pick('s1', null));
      final nav = GlobalKey<NavigatorState>();
      await t.pumpWidget(MaterialApp(navigatorKey: nav, debugShowCheckedModeBanner: false, theme: buildTheme(), home: const SizedBox()));
      await t.pump(const Duration(milliseconds: 10));
      nav.currentState!.push(MaterialPageRoute<void>(
          builder: (_) => SessionScreen(model: m, sessionId: 's1', pages: false, vt: (c, r) {
                Vt.open(lib);
                return Vt(c, r);
              })));
      await t.pump(const Duration(milliseconds: 600));
      relay.send(json(LinkKind.opened, relay.lastWatch, {'cols': 80, 'rows': 24}));
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
      // the claim made on OPENED leads at the phone's grid
      final claim = relay.lastChannel;
      relay.send([...json(LinkKind.opened, claim, {'cols': 80, 'rows': 24}), ...json(LinkKind.lead, claim, {'role': 'leader'})]);
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
      relay.send(frame(LinkKind.data, relay.lastWatch, utf8.encode('\x1b[?1049h')));
      await t.pump(const Duration(milliseconds: 50));
      final snap = t.widget<TerminalView>(find.byType(TerminalView)).snapshot!;
      relay.send(frame(LinkKind.data, relay.lastWatch, utf8.encode(_codex(loc, snap.cols, snap.rows))));
      // the key row cut mid-key at both ends, so it reads as a row that scrolls
      t.state<ScrollableState>(find.descendant(of: find.byType(KeyBar), matching: find.byType(Scrollable))).position.jumpTo(20);
      await t.pump();
      await t.pump(const Duration(milliseconds: 800));
      await shoot(t, loc, 'term_codex');
      await t.pump(const Duration(milliseconds: 200));
      await t.pumpWidget(const SizedBox());
      m.dispose();
      relay.drop();
      await t.pump(const Duration(seconds: 20));
    }, skip: storeSkip || !File(lib).existsSync());
  }
}
