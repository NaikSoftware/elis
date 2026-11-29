// Play Store scene renders: `flutter test --no-pub --update-goldens --dart-define=STORE_OUT=<abs dir> test/store/`.
// Without STORE_OUT every scene skips, so a plain `flutter test` never writes them.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../session_term_test.dart' show loadFonts;

const storeOut = String.fromEnvironment('STORE_OUT');
const storeSkip = storeOut == '';
const storeLocales = ['en', 'uk', 'ru'];

/// The screen card of a 1080×1920 listing image: a 390×740 pt phone, 1:1 with the composite, under a 24 pt status bar.
const shotWidth = 820.0, shotDpr = shotWidth / 390, shotHeight = 1556.0, statusBar = 24.0;

Future<void> storeFonts() async {
  await loadFonts();
  await (FontLoader('NotoSansSymbols2')..addFont(rootBundle.load('assets/fonts/NotoSansSymbols2.ttf'))).load();
  // flutter_tester lives in <flutter>/bin/cache/artifacts/engine/<host>/
  final icons = File('${File(Platform.resolvedExecutable).parent.parent.parent.path}/material_fonts/MaterialIcons-Regular.otf');
  await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())))).load();
}

void storeView(WidgetTester t) {
  t.view.physicalSize = const Size(shotWidth, shotHeight);
  t.view.devicePixelRatio = shotDpr;
  t.view.padding = const FakeViewPadding(top: statusBar * shotDpr);
  t.view.viewPadding = const FakeViewPadding(top: statusBar * shotDpr);
  debugDisableShadows = false; // flutter_test draws elevation as a black outline otherwise
  addTearDown(t.view.reset);
}

/// Home as every home-based shot shows it: the header's top padding off screen (room for the terminal companion
/// above the bar's fade), and the filter row, wider than the phone, swiped to its end so Flagged ends inside the frame.
Future<void> stageHome(WidgetTester t) async {
  ScrollPosition list(AxisDirection d) => t.state<ScrollableState>(find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == d).first).position;
  final home = list(AxisDirection.down)..jumpTo(16);
  // the same offset whatever the counts: the "All" label 11 pt from the edge, about as far as Flagged ends from the other
  final all = find.descendant(of: find.byKey(const Key('filter-all')), matching: find.text('All'));
  list(AxisDirection.right).jumpTo(t.getRect(all).left - 11);
  await t.pump();
  expect(home.pixels, 16, reason: 'a list shorter than the screen cannot scroll its header up as far as shot 1');
  expect(t.getRect(find.byKey(const Key('filter-flagged'))).right, lessThanOrEqualTo(390 - 6));
}

/// Captures the whole app, sheets and popups included (they live in the root navigator and overlay).
/// Ends the scene: restores the shadow flag before flutter_test's invariant check, which runs before tear-downs.
Future<void> shoot(WidgetTester t, String locale, String scene) async {
  await expectLater(find.byType(MaterialApp).first, matchesGoldenFile(Uri.file('$storeOut/$locale/$scene.png')));
  debugDisableShadows = true;
}
