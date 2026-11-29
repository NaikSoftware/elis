import 'package:elis_mobile/client.dart';
import 'package:elis_mobile/main.dart';
import 'package:elis_mobile/model.dart';
import 'package:elis_mobile/screens/home.dart';
import 'package:elis_mobile/screens/new_session.dart';
import 'package:elis_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'shots.dart';

const _context = {
  'en': ('Wiring the Bluetooth pairing screen', 'Allow edits to lib/link/ble.dart?', 'Fixed the relay reconnect test'),
  'uk': ('Підключаю екран пейринга через Bluetooth', 'Дозволити зміни в lib/link/ble.dart?', 'Виправив тест перепідключення relay'),
  'ru': ('Подключаю экран пейринга по Bluetooth', 'Разрешить правки в lib/link/ble.dart?', 'Починил тест переподключения relay'),
};

void main() {
  for (final loc in storeLocales) {
    testWidgets('new_session $loc', (t) async {
      await storeFonts();
      storeView(t);
      final (working, blocked, done) = _context[loc]!;
      final m = ElisModel(Pairing(name: 'MacBook Pro', host: '192.168.1.24', port: 1, token: 't', fingerprint: 'f'))
        ..state = LinkState.connected
        ..loaded = true
        ..launcherIds = ['terminal', 'claude', 'codex', 'opencode', 'antigravity']
        ..workspaces = [
          Workspace({
            'id': 'w1',
            'name': 'elis',
            'tint': 'purple',
            'active': true,
            'folder': '/Users/me/Dev/elis',
            'sessions': [
              {'id': 's1', 'name': 'phone-pairing', 'agent': 'claude', 'status': 'active', 'active': true, 'cwd': '/Users/me/Dev/elis', 'context': working},
              {'id': 's2', 'name': 'ble-link', 'agent': 'codex', 'status': 'blocked', 'cwd': '/Users/me/Dev/elis/mobile', 'context': blocked},
              {'id': 's3', 'name': 'relay-tests', 'agent': 'antigravity', 'status': 'completed', 'cwd': '/Users/me/Dev/elis/server', 'context': done},
            ],
          }),
          // a third chip wraps "+ New workspace" to a second row and the sheet then runs under the status bar
          Workspace({'id': 'w2', 'name': 'mobile', 'tint': 'green', 'folder': '/Users/me/Dev/elis/mobile', 'sessions': []}),
        ];
      await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: buildTheme(), home: HomeScreen(model: m, computers: Computers())));
      await t.pump(const Duration(milliseconds: 300));
      await stageHome(t);
      showNewSession(t.element(find.byType(HomeScreen)), m, workspaceId: 'w1');
      for (var i = 0; i < 10; i++) {
        await t.pump(const Duration(milliseconds: 100)); // the sheet's slide-in must finish before taps land
      }
      await t.tap(find.text('Claude Code'));
      await t.tap(find.byType(Checkbox));
      // set the controllers directly: enterText focuses a field and leaves its copper focus border in the shot
      t.widget<TextField>(find.byKey(const Key('newName'))).controller!.text = 'store-listing';
      t.widget<TextField>(find.byType(TextField).last).controller!.text = '~/Dev/elis';
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 100)); // tile, checkbox and ink animations start on the first frame
      }
      expect(find.text('Start Claude Code'), findsOneWidget);
      expect(t.getRect(find.byType(BottomSheet)).top, greaterThanOrEqualTo(t.getRect(find.byType(AppMark).first).bottom));
      expect(t.getRect(find.byKey(const Key('createSession'))).bottom, lessThanOrEqualTo(740));
      await shoot(t, loc, 'new_session');
      await t.pump(const Duration(milliseconds: 200));
      await t.pumpWidget(const SizedBox());
    }, skip: storeSkip);
  }
}
