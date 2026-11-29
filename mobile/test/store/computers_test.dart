import 'package:elis_mobile/client.dart';
import 'package:elis_mobile/main.dart';
import 'package:elis_mobile/model.dart';
import 'package:elis_mobile/screens/home.dart';
import 'package:elis_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'shots.dart';

const _context = {
  'en': ['Wiring the pairing QR into Settings', 'Writing the migration for session tags', 'Release built, all 214 tests passed', 'Porting the sidebar drag to Qt'],
  'uk': ['Додаю QR-код у налаштування', 'Пишу міграцію для тегів сесій', 'Реліз зібрано, 214 тестів пройдено', 'Переношу перетягування в сайдбарі на Qt'],
  'ru': ['Добавляю QR-код в настройки', 'Пишу миграцию для тегов сессий', 'Релиз собран, все 214 тестов прошли', 'Переношу перетаскивание в сайдбаре на Qt'],
};

void main() {
  for (final loc in storeLocales) {
    testWidgets('computers $loc', (t) async {
      await storeFonts();
      storeView(t);
      final c = _context[loc]!;
      final mac = Pairing(name: 'MacBook Pro', host: '192.168.1.24', port: 7429, token: 't', fingerprint: 'a1', bluetooth: true);
      final computers = Computers()
        ..all = [
          mac,
          Pairing(name: 'ubuntu-build-server', host: '10.0.0.12', port: 7429, token: 't', fingerprint: 'b2'),
        ];
      final m = ElisModel(mac)
        ..state = LinkState.connected
        ..loaded = true
        ..workspaces = [
          Workspace({
            'id': 'w1', 'name': 'elis', 'tint': 'purple', 'active': true, 'folder': '/Users/me/Dev/elis',
            'sessions': [
              {'id': 's1', 'name': 'pair-settings', 'agent': 'claude', 'status': 'active', 'active': true, 'context': c[0]},
              {'id': 's2', 'name': 'db-migration', 'agent': 'codex', 'status': 'active', 'context': c[1]},
              {'id': 's3', 'name': 'release-build', 'agent': 'antigravity', 'status': 'completed', 'context': c[2]},
            ],
          }),
          Workspace({
            'id': 'w2', 'name': 'linux', 'tint': 'blue',
            'sessions': [
              {'id': 's4', 'name': 'sidebar-drag', 'agent': 'antigravity', 'status': 'active', 'context': c[3]},
              // under the sheet: makes the list long enough to scroll the header as far as shot 1
              {'id': 's5', 'name': 'tray-menu', 'agent': 'claude', 'status': 'idle', 'cwd': '/Users/me/Dev/elis/linux'},
            ],
          }),
        ];
      await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: buildTheme(), home: HomeScreen(model: m, computers: computers)));
      await stageHome(t);
      // through More ▸ Computers: a tap on the header would leave its ink highlight behind the sheet
      await t.tap(find.byKey(const Key('menu')));
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await t.tap(find.text('Computers'));
      // a route's animation starts on the frame after the push, so step the clock in frames
      for (var i = 0; i < 10; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await shoot(t, loc, 'computers');
      await t.pump(const Duration(milliseconds: 200));
      await t.pumpWidget(const SizedBox());
    }, skip: storeSkip);
  }
}
