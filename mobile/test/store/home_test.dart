import 'package:elis_mobile/assistant/assistant_model.dart';
import 'package:elis_mobile/client.dart';
import 'package:elis_mobile/main.dart';
import 'package:elis_mobile/model.dart';
import 'package:elis_mobile/screens/home.dart';
import 'package:elis_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'shots.dart';

// the agents' context lines, per locale
const _text = {
  'en': {'tests': 'Running tests', 'search': 'Rewriting the sidebar search'},
  'uk': {'tests': 'Запускаю тести', 'search': 'Переписую пошук у бічній панелі'},
  'ru': {'tests': 'Запускаю тесты', 'search': 'Переписываю поиск в боковой панели'},
};

// No link: the blocked card's screen read fails quietly, so it offers the plain Enter/Esc answers.
ElisModel _model(String loc) {
  final s = _text[loc]!;
  return ElisModel(Pairing(name: 'MacBook Pro', host: '192.168.1.24', port: 1, token: 't', fingerprint: 'f'))
    ..state = LinkState.connected
    ..loaded = true
    ..launcherIds = ['terminal', 'claude', 'codex', 'opencode', 'antigravity']
    ..assistant = AssistantState.fromJson({'provider': 'claude', 'providers': ['claude', 'codex'], 'running': false, 'unread': 0})
    ..workspaces = [
      Workspace({
        'id': 'w1', 'name': 'elis', 'tint': 'purple', 'active': true,
        'sessions': [
          {'id': 's1', 'name': 'phone-pairing', 'agent': 'claude', 'status': 'active', 'context': s['tests'], 'progress': {'fraction': 0.62}},
          {'id': 's2', 'name': 'sidebar-search', 'agent': 'antigravity', 'status': 'active', 'context': s['search']},
          {'id': 'c1', 'name': 'swift test', 'parent': 's2', 'status': 'idle', 'cwd': '/Users/me/Dev/elis/macos'},
          // runs on under the bar, so the list reads as continuing rather than ending on a sliver of the next card
          {'id': 's5', 'name': 'site-docs', 'agent': 'codex', 'status': 'idle', 'cwd': '/Users/me/Dev/elis/site'},
        ],
      }),
      // the Needs-you sessions' own card starts under the bar, so the elis card above ends on a whole row
      Workspace({
        'id': 'w2', 'name': 'server', 'tint': 'blue',
        'sessions': [
          {'id': 's3', 'name': 'relay-tls', 'agent': 'codex', 'status': 'blocked', 'cwd': '/Users/me/Dev/elis/server'},
          // OpenCode on a Needs-you card, where its name sits beside its plain-square mark
          {'id': 's4', 'name': 'release-notes', 'agent': 'opencode', 'status': 'completed', 'cwd': '/Users/me/Dev/elis/server'},
        ],
      }),
    ];
}

void main() {
  for (final loc in storeLocales) {
    testWidgets('home $loc', (t) async {
      await storeFonts();
      storeView(t);
      final m = _model(loc);
      await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: buildTheme(), home: HomeScreen(model: m, computers: Computers())));
      await stageHome(t);
      // 140 s: every pulse (2.8 s, 1 s round trips) is back at full opacity, and the 4.8 s row wave sits at
      // phase 1/6, where its visible half is an even wash instead of a bright streak
      for (var i = 0; i < 280; i++) {
        await t.pump(const Duration(milliseconds: 500));
      }
      await shoot(t, loc, 'home');
      await t.pump(const Duration(milliseconds: 200));
      await t.pumpWidget(const SizedBox());
    }, skip: storeSkip);
  }
}
