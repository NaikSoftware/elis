import 'dart:io';

import 'package:elis_mobile/chat/chat_view.dart';
import 'package:elis_mobile/chat/feed.dart';
import 'package:elis_mobile/chat/grid.dart';
import 'package:elis_mobile/chat/transcript.dart';
import 'package:elis_mobile/chat/write_gate.dart';
import 'package:elis_mobile/model.dart';
import 'package:elis_mobile/terminal/vt.dart';
import 'package:elis_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ansi.dart';

Grid _g(String name) => gridFromAnsi(File('test/fixtures/grid/$name.ansi').readAsStringSync());

class _Writer implements GateWriter {
  final writes = <GateWrite>[];
  @override
  Future<bool> lead() async => true;
  @override
  Future<bool> write(GateWrite w) async {
    writes.add(w);
    return true;
  }

  @override
  bool pasteSafe(String text) => true;
}

class _Feed extends TranscriptFeed {
  _Feed() : super(call: (_) async => const {}, canPoll: () => false, remote: false);

  var polls = 0;

  void set(List<PendingCall> p) {
    pending = p;
    notifyListeners();
  }

  @override
  Future<void> pollNow() async => polls++;
}

class _P {
  _P(this.t, this.g);

  final WidgetTester t;
  Grid? g;
  final grids = ValueNotifier(0);
  final writer = _Writer();
  late final gate = WriteGate(grids: grids, grid: () => g, writer: () => writer, remote: () => false, blocked: () => null);
  final feed = _Feed()..loading = false;
  final keys = <(String?, VtKey?, int)>[];
  final typed = <String>[];
  var gateRuns = 0;
  PromptCardBuilder? card;
  void Function(String?, PendingCall?)? openPanel;

  Future<void> pump({bool exited = false, bool stale = false}) async {
    t.view.physicalSize = const Size(400, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    gate.addListener(() => gateRuns += gate.running ? 1 : 0);
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: Scaffold(
        body: ChatView(
            feed: feed,
            grid: () => g,
            grids: grids,
            gate: gate,
            s: Session({'id': 's1', 'name': 'One', 'cwd': '/work'}, 'w', 'W'),
            exited: exited,
            stale: stale,
            onTerm: () {},
            promptCard: (context, c) {
              openPanel = c.openPanel;
              return card?.call(context, c);
            },
            onKey: (seq, key, mods) => keys.add((seq, key, mods)),
            onAnswer: typed.add),
      ),
    ));
  }

  Future<void> show(String name) async {
    g = _g(name);
    grids.value++;
    await t.pump();
  }

  bool get panel => find.byKey(const Key('panelSheet')).evaluate().isNotEmpty;
}

void main() {
  testWidgets('dialogOpensPanel', (t) async {
    final p = _P(t, _g('idle-placeholder-45'));
    await p.pump();
    await p.show('dialog-bash-45');
    expect(p.panel, isFalse);
    await p.show('dialog-bash-45');
    expect(p.panel, isTrue);
    expect(find.textContaining('Do you want to proceed?'), findsOneWidget);
    expect(find.byKey(const Key('answer-1')), findsOneWidget);
    expect(find.byKey(const Key('key-Escape')), findsOneWidget);
    expect(find.byKey(const Key('key-Control C')), findsNothing);
  });

  testWidgets('dialogOnOpenShowsAfterReread', (t) async {
    final p = _P(t, _g('dialog-bash-45'));
    await p.pump();
    expect(p.panel, isFalse);
    await t.pump(const Duration(milliseconds: 500));
    expect(p.panel, isTrue);
  });

  testWidgets('oneFrameDialogOpensNothing', (t) async {
    final p = _P(t, _g('idle-placeholder-45'));
    await p.pump();
    await p.show('dialog-bash-45');
    await p.show('idle-placeholder-45');
    await t.pump(const Duration(seconds: 1));
    expect(p.panel, isFalse);
  });

  testWidgets('noPanelWhileExitedOrStale', (t) async {
    for (final (exited, stale) in [(true, false), (false, true)]) {
      final p = _P(t, _g('dialog-bash-45'));
      await p.pump(exited: exited, stale: stale);
      await p.show('dialog-bash-45');
      await p.show('dialog-bash-45');
      await t.pump(const Duration(seconds: 1));
      expect(p.panel, isFalse);
    }
  });

  testWidgets('readsWhileStaleDoNotCount', (t) async {
    for (final (exited, stale) in [(true, false), (false, true)]) {
      final p = _P(t, _g('idle-placeholder-45'));
      await p.pump(exited: exited, stale: stale);
      await p.show('dialog-bash-45');
      await p.show('dialog-bash-45');
      await p.pump();
      expect(p.panel, isFalse, reason: 'exited $exited');
      await p.show('dialog-bash-45');
      expect(p.panel, isFalse, reason: 'exited $exited');
      await p.show('dialog-bash-45');
      expect(p.panel, isTrue, reason: 'exited $exited');
    }
  });

  testWidgets('panelTypesFromTheSoftKeyboard', (t) async {
    final p = _P(t, _g('dialog-bash-45'));
    await p.pump();
    await p.show('dialog-bash-45');
    expect(t.testTextInput.hasAnyClients, isFalse);
    await t.tap(find.byKey(const Key('softKeyboard')));
    await t.pump();
    expect(t.testTextInput.hasAnyClients, isTrue);
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(
        SystemChannels.textInput.name,
        SystemChannels.textInput.codec.encodeMethodCall(MethodCall('TextInputClient.updateEditingStateWithDeltas', [
          -1,
          {
            'deltas': [
              {'oldText': '  ', 'deltaText': 'ab', 'deltaStart': 2, 'deltaEnd': 2, 'selectionBase': 4, 'selectionExtent': 4, 'composingBase': -1, 'composingExtent': -1},
            ],
          },
        ])),
        (_) {});
    await t.pump();
    expect(p.typed, ['ab']);
    expect(p.writer.writes, isEmpty);
    await p.show('idle-placeholder-45');
    expect(t.testTextInput.hasAnyClients, isFalse);
  });

  testWidgets('blankOrReplayingGridOpensNothing', (t) async {
    final p = _P(t, null);
    await p.pump();
    p.grids.value++;
    await t.pump();
    p.g = Grid([VtRow(const [])]);
    p.grids.value++;
    await t.pump(const Duration(seconds: 1));
    expect(p.panel, isFalse);
  });

  testWidgets('panelClosesWhenStackReturns', (t) async {
    final p = _P(t, _g('dialog-bash-45'));
    await p.pump();
    await p.show('dialog-bash-45');
    expect(p.panel, isTrue);
    await p.show('idle-placeholder-45');
    expect(p.panel, isFalse);
    expect(find.byKey(const Key('composerHeld')), findsNothing);
  });

  testWidgets('swipedPanelLeavesOpenHint', (t) async {
    final p = _P(t, _g('dialog-bash-45'));
    await p.pump();
    await p.show('dialog-bash-45');
    await t.fling(find.byKey(const Key('panelHandle')), const Offset(0, 200), 1500);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(p.panel, isFalse);
    expect(find.textContaining('Claude shows a panel'), findsOneWidget);
    expect(t.widget<TextField>(find.byKey(const Key('composer'))).enabled, isFalse);
    await p.show('dialog-bash-45');
    expect(p.panel, isFalse);
    await t.tap(find.byKey(const Key('panelOpen')));
    await t.pump();
    expect(p.panel, isTrue);
    await t.pump(const Duration(milliseconds: 300));
  });

  testWidgets('panelFollowsDragAndSpringsBackWhenLetGoEarly', (t) async {
    final p = _P(t, _g('dialog-bash-45'));
    await p.pump();
    await p.show('dialog-bash-45');
    final top = t.getRect(find.byKey(const Key('panelSheet'))).top;
    final g = await t.startGesture(t.getCenter(find.byKey(const Key('panelHandle'))));
    await g.moveBy(const Offset(0, 50));
    await g.moveBy(const Offset(0, 50));
    await t.pump();
    expect(t.getRect(find.byKey(const Key('panelSheet'))).top, moreOrLessEquals(top + 100, epsilon: 1));
    await g.moveBy(const Offset(0, -60));
    await t.pump();
    expect(t.getRect(find.byKey(const Key('panelSheet'))).top, moreOrLessEquals(top + 40, epsilon: 1));
    await t.pump(const Duration(seconds: 1)); // no fling
    await g.up();
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(p.panel, isTrue);
    expect(t.getRect(find.byKey(const Key('panelSheet'))).top, top);
  });

  testWidgets('slowDragPastThresholdSlidesPanelDownAndOpenSlidesItBackUp', (t) async {
    final p = _P(t, _g('dialog-bash-45'));
    await p.pump();
    await p.show('dialog-bash-45');
    final rect = t.getRect(find.byKey(const Key('panelSheet')));
    await t.timedDrag(find.byKey(const Key('panelHandle')), Offset(0, rect.height * 0.6), const Duration(seconds: 2));
    await t.pump(const Duration(milliseconds: 16));
    expect(p.panel, isTrue); // still sliding down
    await t.pump(const Duration(milliseconds: 300));
    expect(p.panel, isFalse);
    await t.tap(find.byKey(const Key('panelOpen')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(t.getRect(find.byKey(const Key('panelSheet'))).top, greaterThan(rect.top)); // sliding up
    await t.pump(const Duration(milliseconds: 300));
    expect(t.getRect(find.byKey(const Key('panelSheet'))).top, rect.top);
  });

  testWidgets('panelKeysBypassGate', (t) async {
    final p = _P(t, _g('dialog-bash-45'));
    await p.pump();
    await p.show('dialog-bash-45');
    await t.tap(find.byKey(const Key('key-Escape')));
    await t.pump();
    expect(p.keys, [('\x1b', VtKey.escape, 0)]);
    expect(p.writer.writes, isEmpty);
    expect(p.gateRuns, 0);
  });

  testWidgets('cardSlotDocksInsteadOfPanel', (t) async {
    final p = _P(t, _g('dialog-bash-45'))..card = (_, _) => const SizedBox(key: Key('stubCard'), height: 2000);
    await p.pump();
    await p.show('dialog-bash-45');
    expect(p.panel, isFalse);
    expect(find.byKey(const Key('stubCard')), findsOneWidget);
    expect(t.getSize(find.byKey(const Key('promptCard'))).height, lessThanOrEqualTo(800 * 0.6));
    expect(find.text('Answer the prompt above'), findsOneWidget);
    expect(find.byKey(const Key('panelOpen')), findsNothing);
    expect(t.widget<TextField>(find.byKey(const Key('composer'))).enabled, isFalse);
    expect(t.takeException(), isNull);
  });

  testWidgets('aCardReplacesThePanelWhenItsCallArrivesLate', (t) async {
    final p = _P(t, _g('dialog-bash-45'))..card = (_, c) => c.pending.isEmpty ? null : const SizedBox(key: Key('stubCard'), height: 40);
    await p.pump();
    await p.show('dialog-bash-45');
    expect(p.panel, isTrue);
    p.feed.set([PendingCall.fromJson(const {'id': 'toolu_1', 'name': 'Bash', 'input': {'command': 'ls'}})]);
    await t.pump();
    expect(p.panel, isFalse);
    expect(find.byKey(const Key('stubCard')), findsOneWidget);
  });

  testWidgets('aDialogPollsTheTranscriptAtOnce', (t) async {
    final p = _P(t, _g('idle-placeholder-45'));
    await p.pump();
    await p.show('dialog-bash-45');
    expect(p.feed.polls, 1);
    await p.show('dialog-bash-45');
    expect(p.feed.polls, 1);
    await t.pump(const Duration(milliseconds: 500));
  });

  testWidgets('stoppedMessageUntilClose', (t) async {
    const stopped = 'Stopped at step 2 of 3: the options changed. The prompt may be half answered.';
    final p = _P(t, _g('dialog-bash-45'))..card = (_, _) => const SizedBox(key: Key('stubCard'), height: 40);
    await p.pump();
    await p.show('dialog-bash-45');
    p.openPanel!(stopped, null);
    await t.pump();
    expect(p.panel, isTrue);
    expect(find.text(stopped), findsOneWidget);
    await p.show('dialog-bash-45');
    expect(find.text(stopped), findsOneWidget);
    await p.show('idle-placeholder-45');
    expect(p.panel, isFalse);
    await p.show('dialog-bash-45');
    await p.show('dialog-bash-45');
    expect(find.text(stopped), findsNothing);
    expect(find.byKey(const Key('stubCard')), findsOneWidget);
  });

  testWidgets('codexSplitDialogSlicesSidebarAndShowsAnswerButtons', (t) async {
    final splitDialog = Grid.text([
      '  ~/Dev/hp-fishing  1               │ Question 1/1',
      '  › ● HP Fishing Spike              │ Which landmark is closest?',
      '      Working                       │ › 1. North bay bridge',
      '  /workspace  1                     │   2. West pier',
      '    ○ ☁ task title …               │   3. Other',
      '      Ready                         │',
      '                                    │   enter to submit · esc to cancel',
      '  ^x a focus Command Center         │   ← for agents · ? for shortcuts',
    ].join('\n'));
    final p = _P(t, splitDialog);
    await p.pump();
    p.g = splitDialog;
    p.grids.value++;
    await t.pump();
    expect(p.panel, isTrue);
    expect(find.byKey(const Key('answer-1')), findsOneWidget);
    expect(find.byKey(const Key('answer-2')), findsOneWidget);
    expect(find.byKey(const Key('key-Shift Left')), findsOneWidget);
    final panelText = t.widget<Text>(find.byKey(const Key('panelText'))).data!;
    expect(panelText, contains('Which landmark is closest?'));
    expect(panelText, isNot(contains('Command Center')));
  });
}
