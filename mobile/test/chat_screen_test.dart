import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:elis_mobile/chat/attachments.dart';
import 'package:elis_mobile/chat/chat_view.dart';
import 'package:elis_mobile/chat/grid.dart';
import 'package:elis_mobile/chat/mode.dart';
import 'package:elis_mobile/chat/prompt_cards.dart';
import 'package:elis_mobile/chat/write_gate.dart';
import 'package:elis_mobile/link/frame.dart';
import 'package:elis_mobile/model.dart';
import 'package:elis_mobile/notice.dart';
import 'package:elis_mobile/screens/new_session.dart';
import 'package:elis_mobile/screens/session.dart';
import 'package:elis_mobile/terminal/vt.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mux_test.dart' show frame, json;
import 'session_term_test.dart' show FakeVt, Harness, Relay, loadFonts, pauseResume, phone, treeOf;
import 'support/ansi.dart';

const _claude = {'agent': 'claude', 'agentSessionId': 'c1'};

List<Map> _watches(Harness h) => [
  for (final o in h.r.opens)
    if (o['claim'] != true) o,
];
List<Map> _claims(Harness h) => [
  for (final o in h.r.opens)
    if (o['claim'] == true) o,
];
bool _chat() => find.byType(ChatView).evaluate().isNotEmpty;
ChatView _view(WidgetTester t) => t.widget<ChatView>(find.byType(ChatView));

GateStep _up() => GateStep(KeyWrite(VtKey.arrowUp), ready: (_) => true, done: (_) => true);

/// The watch channel's grid changes: the gate checks `done`.
Future<void> _redraw(Harness h) async {
  h.r.send(frame(LinkKind.data, 2, utf8.encode('x')));
  await h.t.pump();
  await h.t.pump();
}

Future<void> _tapKey(WidgetTester t, String key) async {
  await t.tap(find.byKey(Key(key)));
  await t.pumpAndSettle(const Duration(milliseconds: 10));
}

Grid _g(String name) => gridFromAnsi(File('test/fixtures/grid/$name.ansi').readAsStringSync());
final _bashPending = jsonDecode(File('test/fixtures/grid/card-bash.pending.json').readAsStringSync()) as List<Object?>;
final _bashId = (_bashPending.single as Map)['id'] as String;

Map<String, Object> _page({List<Object?> pending = const [], List<Object?> items = const []}) =>
    {'transcript': 't1', 'size': 10, 'start': 0, 'next': 10, 'items': items, 'pending': pending};

/// The Live pane redraws [name]'s grid.
Future<void> _show(Harness h, String name) async {
  for (final v in h.vts) {
    v.lines = _g(name).rows;
  }
  await _redraw(h);
}

/// Chat over a Live pane whose transcript holds [pending]; the first poll has answered.
Future<Harness> _cardChat(WidgetTester t, {List<Object?>? pending, List<Object?> items = const [], Map<String, Object> session = _claude}) async {
  final h = Harness(t, treeOf(session: session));
  h.r.transcript = _page(pending: pending ?? _bashPending, items: items);
  await h.start();
  await h.opened();
  await t.pump(const Duration(milliseconds: 800));
  return h;
}

(IconData?, String?) _modeIcon(WidgetTester t) {
  final b = t.widget<IconButton>(find.byKey(const Key('modeButton')));
  return ((b.icon as Icon).icon, b.tooltip);
}

bool _panel() => find.byKey(const Key('panelSheet')).evaluate().isNotEmpty;

void main() {
  setUp(() => ComposerPref.shown = true);
  tearDown(() {
    ComposerPref.shown = false;
    ModePicks.pick('s1', null);
    ModePicks.tooOld.clear();
  });

  testWidgets('autoShowsChatForClaude', (t) async {
    final h = Harness(t, treeOf(session: _claude));
    await h.start();
    await t.pump(const Duration(milliseconds: 100));
    expect(_chat(), isTrue);
    expect(h.r.transcriptArgs.first['pane'], 'left');
    await h.stop();
  });

  for (final shown in [true, false]) {
    testWidgets('termAndChatSwitch${shown ? '' : 'WithoutComposer'}', (t) async {
      ComposerPref.shown = shown;
      final h = Harness(t, treeOf(session: _claude));
      await h.start();
      await h.opened();
      expect(_claims(h), isEmpty);
      expect(_modeIcon(t), (Icons.terminal, 'Chat — switch to Term'));
      final chatBar = t.getRect(find.byType(AppBar));
      final chatStatus = t.getRect(find.byKey(const Key('status')));
      await _tapKey(t, 'modeButton');
      expect(_chat(), isFalse);
      expect(_modeIcon(t), (Icons.chat_bubble_outline, 'Term — switch to Chat'));
      expect(t.getRect(find.byType(AppBar)), chatBar);
      expect(t.getRect(find.byKey(const Key('status'))).center.dy, chatStatus.center.dy);
      expect(find.descendant(of: find.byType(AppBar), matching: find.byKey(const Key('termSubtitle'))), findsOneWidget);
      expect(find.byKey(const Key('term')), findsOneWidget);
      expect(_claims(h), hasLength(1)); // Term's claim on OPENED, on the next frame
      await _tapKey(t, 'modeButton');
      expect(_chat(), isTrue);
      await h.stop();
    });
  }

  testWidgets('autoItemClearsTheManualPick', (t) async {
    final h = Harness(t, treeOf(session: _claude));
    await h.start();
    await _tapKey(t, 'modeButton');
    expect(_chat(), isFalse);
    await _tapKey(t, 'sessionMenu');
    await _tapKey(t, 'autoMode');
    expect(_chat(), isTrue);
    expect(ModePicks.of('s1'), isNull);
    await h.stop();
  });

  testWidgets('chatDisabledWithoutAgent', (t) async {
    final h = Harness(t, treeOf());
    await h.start();
    expect(t.widget<IconButton>(find.byKey(const Key('modeButton'))).onPressed, isNull);
    expect(_modeIcon(t), (Icons.chat_bubble_outline, 'Term — No Claude in this pane'));
    expect(_chat(), isFalse);
    expect(h.r.transcriptArgs, isEmpty);
    await h.stop();
  });

  for (final (name, session) in [('Claude', _claude), ('Agy', {'agent': 'antigravity'}), ('Codex', {'agent': 'codex'})]) {
    testWidgets('agentStartingLaterSwitchesToChat$name', (t) async {
      final h = Harness(t, treeOf());
      await h.start();
      expect(_chat(), isFalse);
      await h.retree(treeOf(session: session));
      await t.pump(const Duration(milliseconds: 100));
      expect(_chat(), isTrue);
      expect(h.r.transcriptArgs, isNotEmpty);
      await h.stop();
    });
  }

  testWidgets('manualTermPickStaysInTermWhenAgentStarts', (t) async {
    ModePicks.pick('s1', ViewMode.term);
    final h = Harness(t, treeOf());
    await h.start();
    expect(_chat(), isFalse);
    await h.retree(treeOf(session: _claude));
    await t.pump(const Duration(milliseconds: 100));
    expect(_chat(), isFalse);
    expect(h.r.transcriptArgs, isEmpty);
    await h.stop();
  });

  for (final (agent, label, readySession) in [
    ('claude', 'Claude', _claude),
    ('antigravity', 'Antigravity', {'agent': 'antigravity'}),
    ('codex', 'Codex', {'agent': 'codex'}),
  ]) {
    testWidgets('startingAgentOpensInChatImmediately$label', (t) async {
      final h = Harness(t, treeOf());
      h.r.errors['session.transcript'] = 'transcript not found';
      await h.start(startingAgent: agent);
      await h.opened();
      expect(_chat(), isTrue);
      expect(_view(t).exited, isFalse);
      expect(_view(t).agent, label);
      expect(find.byKey(const Key('chatSkeleton')), findsOneWidget);
      expect(find.byKey(const Key('chatExited')), findsNothing);
      expect(find.byKey(const Key('chatUnreadable')), findsNothing);
      expect(h.r.transcriptArgs, isEmpty); // waits until the host sampler sees the agent
      expect(_claims(h), isEmpty); // never claims or resizes while starting
      expect(h.r.grids, isEmpty);
      await h.retree(treeOf(session: readySession));
      await t.pump(const Duration(milliseconds: 100));
      expect(_chat(), isTrue);
      expect(_view(t).exited, isFalse);
      expect(h.r.transcriptArgs, isNotEmpty);
      expect(find.text('$label is ready'), findsOneWidget);
      await h.stop();
    });
  }

  testWidgets('startingAgentFallsBackToTermOnTimeout', (t) async {
    final h = Harness(t, treeOf());
    await h.start(startingAgent: 'claude');
    expect(_chat(), isTrue);
    await t.pump(const Duration(seconds: 15));
    await t.pump();
    expect(_chat(), isFalse);
    // once the agent eventually starts in Auto mode, it still switches to Chat
    await h.retree(treeOf(session: _claude));
    await t.pump(const Duration(milliseconds: 100));
    expect(_chat(), isTrue);
    await h.stop();
  });

  testWidgets('startingAgentCanSwitchToTermManually', (t) async {
    final h = Harness(t, treeOf());
    await h.start(startingAgent: 'antigravity');
    expect(_chat(), isTrue);
    await _tapKey(t, 'modeButton');
    expect(_chat(), isFalse);
    expect(ModePicks.of('s1'), ViewMode.term);
    await h.retree(treeOf(session: {'agent': 'antigravity'}));
    await t.pump(const Duration(milliseconds: 100));
    expect(_chat(), isFalse);
    await h.stop();
  });

  for (final (title, expectChat) in [('Claude Code', true), ('Antigravity', true), ('Codex', true), ('Terminal', false)]) {
    testWidgets('newSessionSheetOpens$title', (t) async {
      final h = Harness(t, {
        ...treeOf(live: false),
        'launchers': ['terminal', 'claude', 'antigravity', 'codex'],
      });
      h.r.newSessionId = 's1';
      await h.start();
      h.nav.currentState!.pop();
      await t.pumpAndSettle();
      unawaited(showNewSession(h.nav.currentContext!, h.m, workspaceId: 'w1'));
      await t.pumpAndSettle();
      await t.tap(find.text(title));
      await t.pump();
      await t.ensureVisible(find.byKey(const Key('createSession')));
      await t.pump();
      await t.tap(find.byKey(const Key('createSession')));
      await t.pumpAndSettle(const Duration(milliseconds: 50));
      expect(find.byType(SessionScreen), findsOneWidget);
      expect(_chat(), expectChat);
      await h.stop();
    });
  }

  for (final viaTerm in [false, true]) {
    testWidgets('chatNeverResizes${viaTerm ? 'AfterTerm' : ''}', (t) async {
      t.view.physicalSize = const Size(1080, 2340);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      final h = Harness(t, treeOf(session: _claude));
      await h.start();
      if (viaTerm) {
        await _tapKey(t, 'modeButton'); // Term lays out the phone grid
        await _tapKey(t, 'modeButton');
      }
      await h.opened();
      t.view.viewInsets = const FakeViewPadding(bottom: 900); // the soft keyboard
      await t.pump(const Duration(milliseconds: 400));
      t.view.physicalSize = const Size(2340, 1080); // a rotation
      await t.pump(const Duration(milliseconds: 400));
      expect(h.r.grids, isEmpty);
      expect(_claims(h), isEmpty);
      final result = _view(t).gate.run(1, (s) => s.send(_up()));
      await t.pump();
      await t.pump();
      expect(_claims(h), [
        {'type': 'vt', 'target': 's1', 'pane': 'left', 'claim': true, 'cols': 80, 'rows': 24},
      ]);
      h.r.send([
        ...json(LinkKind.opened, 3, {'cols': 80, 'rows': 24}),
        ...json(LinkKind.lead, 3, {'role': 'leader'}),
      ]);
      await t.pump();
      await t.pump();
      await _redraw(h);
      expect((await result).outcome, GateOutcome.done);
      t.view.physicalSize = const Size(1080, 2340);
      await t.pump(const Duration(milliseconds: 400));
      expect(h.r.of(LinkKind.resize), isEmpty);
      expect(h.r.grids, isEmpty);
      expect(_claims(h), hasLength(1));
      await h.stop();
    });
  }

  for (final viaTerm in [false, true]) {
    testWidgets('chatWriteBeforeOpenedClaimsNothing${viaTerm ? 'AfterTerm' : ''}', (t) async {
      final h = Harness(t, treeOf(session: _claude));
      await h.start();
      if (viaTerm) {
        await _tapKey(t, 'modeButton');
        await _tapKey(t, 'modeButton');
      }
      GateResult? early;
      unawaited(_view(t).gate.run(1, (s) => s.send(_up())).then((r) => early = r));
      await t.pump(const Duration(seconds: 11)); // the lead waits for a frame until its deadline
      expect(early?.outcome, GateOutcome.noLead);
      expect(_claims(h), isEmpty);
      expect(h.r.grids, isEmpty);
      await h.opened();
      unawaited(_view(t).gate.run(1, (s) => s.send(_up())));
      await t.pump();
      await t.pump();
      expect(_claims(h), [
        {'type': 'vt', 'target': 's1', 'pane': 'left', 'claim': true, 'cols': 80, 'rows': 24},
      ]);
      await h.stop();
    });
  }

  testWidgets('chatLinkLeadsBeforeItOpensThePage', (t) async {
    final h = Harness(t, treeOf(session: _claude));
    await h.start();
    await h.opened();
    expect(_claims(h), isEmpty);
    unawaited(_view(t).openImage!('/w/a.png'));
    await t.pump();
    await t.pump();
    expect(_claims(h), hasLength(1));
    expect(h.r.calls, isNot(contains('session.overlay.open')));
    final claim = h.r.lastChannel;
    h.r.send([
      ...json(LinkKind.opened, claim, {'cols': 80, 'rows': 24}),
      ...json(LinkKind.lead, claim, {'role': 'leader'}),
    ]);
    await t.pump();
    await t.pump();
    expect(h.r.calls, contains('session.overlay.open'));
    await h.stop();
  });

  for (final page in [true, false]) {
    testWidgets('chatLink${page ? 'ReplacesTheOpenPage' : 'NeverClosesAProgram'}', (t) async {
      final h = Harness(t, treeOf(session: {
        ..._claude,
        'overlay': true,
        if (page) 'htmlOverlays': [{'id': 'p1', 'file': '/w/old.mp4'}],
      }));
      await h.start();
      await h.opened();
      h.r.errors['session.overlay.open'] = 'session.overlay.open: overlay already open';
      unawaited(_view(t).openImage!('/w/a.png'));
      await t.pump();
      await t.pump();
      final claim = h.r.lastChannel;
      h.r.send([
        ...json(LinkKind.opened, claim, {'cols': 80, 'rows': 24}),
        ...json(LinkKind.lead, claim, {'role': 'leader'}),
      ]);
      for (var i = 0; i < 10; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      final calls = [for (final c in h.r.calls) if (c.startsWith('session.overlay')) c];
      expect(calls, page ? ['session.overlay.open', 'session.overlay.close', 'session.overlay.open'] : ['session.overlay.open']);
      await h.stop();
    });
  }

  testWidgets('chipsPickedWhileTheLinkIsDownUploadAfterTheReconnect', (t) async {
    final dir = Directory.systemTemp.createTempSync('attach');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/a.txt').writeAsBytesSync([1, 2, 3]);
    final picked = Completer<List<PickedFile>>();
    final h = Harness(t, treeOf(session: _claude))..pick = () => picked.future;
    await h.start();
    await h.opened();
    await _show(h, 'idle-placeholder-45');
    Future<void> settle() async {
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
    }

    // the Attach row's state and reason, read from the composer's menu
    Future<(bool, String?)> attach() async {
      await t.tap(find.byKey(const Key('composerMenu')));
      await settle();
      final row = t.widget<ListTile>(find.byKey(const Key('attach')));
      Navigator.pop(t.element(find.byKey(const Key('attach'))));
      await settle();
      return (row.enabled, (row.subtitle as Text?)?.data);
    }

    await t.tap(find.byKey(const Key('composerMenu')));
    await settle();
    await t.tap(find.byKey(const Key('attach')));
    AttachBlocks.tooOld['s1'] = 'Update Elis on the computer to attach files';
    addTearDown(AttachBlocks.tooOld.clear);
    await settle();
    expect(await attach(), (false, 'Update Elis on the computer to attach files'));
    final first = h.r;
    await pauseResume(h, watch: false, paused: () async {
      expect(h.m.mux, isNull);
      picked.complete([PickedFile(name: 'a.txt', path: '${dir.path}/a.txt', size: 3)]);
      await t.pump();
    });
    await t.pump(const Duration(milliseconds: 10));
    final Relay r = h.r;
    expect(r, isNot(same(first)));
    await h.opened();
    await _show(h, 'idle-placeholder-45');
    expect(find.byKey(const Key('tile-a.txt')), findsOneWidget);
    expect(await attach(), (true, null));
    await t.enterText(find.byKey(const Key('composer')), 'fix this');
    await t.pump();
    await t.tap(find.byKey(const Key('send')));
    await t.pump();
    final open = r.of(LinkKind.open).last;
    expect(jsonDecode(utf8.decode(open.payload)), {'type': 'upload', 'target': 's1', 'name': 'a.txt', 'size': 3});
    final up = open.channel;
    r.send([
      ...json(LinkKind.opened, up, {}),
      ...frame(LinkKind.credit, up, LinkFrame.credit(up, 3).payload),
      ...json(LinkKind.close, up, {'reason': 'uploaded', 'path': '/h/uploads/s1/a.txt'}),
    ]);
    await t.pump();
    await t.pump();
    final claim = r.of(LinkKind.open).last;
    expect(jsonDecode(utf8.decode(claim.payload))['claim'], isTrue);
    r.send([
      ...json(LinkKind.opened, claim.channel, {'cols': 80, 'rows': 24}),
      ...json(LinkKind.lead, claim.channel, {'role': 'leader'}),
    ]);
    await t.pump();
    await t.pump();
    final pasted = utf8.decode([for (final f in r.of(LinkKind.data)) if (f.channel == claim.channel) ...f.payload]);
    expect(pasted, contains("fix this Attached: '/h/uploads/s1/a.txt'"));
    await t.pump(const Duration(seconds: 3));
    await h.stop();
  });

  testWidgets('statusEventPollsAtOnce', (t) async {
    final h = Harness(t, treeOf(session: _claude));
    await h.start();
    await t.pump(const Duration(milliseconds: 300));
    h.r.events.add({
      'kind': 'status',
      'session': 's1',
      'payload': {'status': 'running'},
    });
    var last = 0, step = 0, delivered = -1, polled = -1;
    var count = h.r.transcriptArgs.length;
    while (polled < 0 && step < 300) {
      await t.pump(const Duration(milliseconds: 10));
      step++;
      if (delivered < 0 && h.r.eventsServed > 0) delivered = step;
      if (h.r.transcriptArgs.length > count) {
        count = h.r.transcriptArgs.length;
        if (delivered >= 0) {
          polled = step;
        } else {
          last = step;
        }
      }
    }
    expect(delivered, greaterThanOrEqualTo(0));
    expect(polled - delivered, lessThanOrEqualTo(2)); // at once
    expect(polled - last, lessThan(70)); // not the 700 ms tick
    await h.stop();
  });

  testWidgets('nonLivePanePollsText', (t) async {
    final h = Harness(t, treeOf(live: false, session: _claude));
    await h.start();
    await t.pump(const Duration(seconds: 2));
    expect(_chat(), isTrue);
    expect(h.r.textArgs, isNotEmpty);
    expect(h.r.textArgs.last['lines'], isNull); // the screen, not the history
    expect(h.r.grids, isEmpty);
    await h.stop();
  });

  testWidgets('exitKeepsChatShown', (t) async {
    final h = Harness(t, treeOf(session: _claude));
    await h.start();
    expect(_view(t).exited, isFalse);
    await h.retree(treeOf(session: {'agentSessionId': 'c1'}));
    await t.pump();
    expect(_chat(), isTrue);
    expect(_view(t).exited, isTrue);
    expect(t.getRect(find.byKey(const Key('chatExited'))).top, greaterThanOrEqualTo(t.getRect(find.byType(AppBar)).bottom));
    await h.stop();
  });

  testWidgets('refusedClaimWritesThroughSessionType', (t) async {
    final h = Harness(t, treeOf(session: _claude));
    await h.start();
    await h.opened();
    final first = _view(t).gate.run(1, (s) => s.send(_up()));
    await t.pump();
    await t.pump();
    expect(_claims(h), hasLength(1));
    h.r.send(json(LinkKind.opened, 3, {'error': 'session not realized'}));
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 10));
    }
    expect(h.r.typed, ['\x1b[A']); // the refusal turns this write to session.type, not after the lead's 10 s
    await _redraw(h);
    expect((await first).outcome, GateOutcome.done);
    h.r.typed.clear();
    final second = _view(t).gate.run(1, (s) => s.send(_up()));
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 10));
    }
    expect(h.r.typed, ['\x1b[A']);
    await _redraw(h);
    expect((await second).outcome, GateOutcome.done);
    expect(_claims(h), hasLength(1));
    expect(h.r.grids, isEmpty); // no refit after the refusal
    await h.stop();
  });

  testWidgets('paneSwitchStopsTheRun', (t) async {
    final h = Harness(t, treeOf(split: true, session: _claude));
    await h.start();
    await h.opened();
    final next = Completer<void>();
    GateResult? r;
    unawaited(_view(t).gate.run(2, (s) async {
      await s.send(_up());
      await next.future;
      await s.send(_up());
    }).then((v) => r = v));
    await t.pump();
    await t.pump();
    h.r.send(json(LinkKind.opened, 3, {'error': 'session not realized'}));
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 10));
    }
    await _redraw(h);
    expect(h.r.typed, ['\x1b[A']);
    hideNotice(); // the refusal's notice covers the app bar
    await t.pump();
    await t.tap(find.byKey(const Key('paneButton')));
    await t.pump();
    next.complete();
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 10));
    }
    expect((r?.outcome, r?.reason), (GateOutcome.blocked, 'The pane changed'));
    expect(h.r.typed, ['\x1b[A']);
    await h.stop();
  });

  testWidgets('opensOnTheAgentPane', (t) async {
    final h = Harness(t, treeOf(split: true, session: {..._claude, 'agentPane': 'right'}));
    await h.start();
    await t.pump(const Duration(milliseconds: 100));
    expect(_chat(), isTrue);
    expect(h.r.transcriptArgs.first['pane'], 'right');
    expect(_watches(h).first['pane'], 'right');
    await h.stop();
  });

  testWidgets('tooOldHostShowsTerm', (t) async {
    final h = Harness(t, treeOf(session: _claude));
    h.r.errors['session.transcript'] = 'unknown command: session.transcript';
    await h.start();
    await t.pump(const Duration(milliseconds: 100));
    expect(_chat(), isFalse);
    expect(t.widget<IconButton>(find.byKey(const Key('modeButton'))).onPressed, isNull);
    final calls = h.r.transcriptArgs.length;
    h.nav.currentState!.pop();
    await t.pumpAndSettle(const Duration(milliseconds: 10));
    unawaited(
      h.nav.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => SessionScreen(model: h.m, sessionId: 's1', vt: (c, r) => FakeVt(c, r)),
        ),
      ),
    );
    await t.pumpAndSettle(const Duration(milliseconds: 10));
    await t.pump(const Duration(seconds: 2));
    expect(_chat(), isFalse);
    expect(h.r.transcriptArgs.length, calls);
    await h.stop();
  });

  testWidgets('cardDocksForAMatchedCall', (t) async {
    final h = await _cardChat(t);
    await _show(h, 'card-bash-45');
    await _show(h, 'card-bash-45');
    expect(find.byType(PermissionCard), findsOneWidget);
    expect(_panel(), isFalse);
    await h.stop();
  });

  testWidgets('unmatchedDialogOpensPanel', (t) async {
    final h = await _cardChat(t, pending: const []);
    await _show(h, 'card-bash-45');
    await _show(h, 'card-bash-45');
    expect(find.byType(PermissionCard), findsNothing);
    expect(_panel(), isTrue);
    await h.stop();
  });

  testWidgets('noCardWithoutColours', (t) async {
    final h = Harness(t, treeOf(live: false, session: _claude));
    h.r.transcript = _page(pending: _bashPending);
    final g = _g('card-bash-45');
    h.r.text = [for (var r = 0; r < g.rows.length; r++) g.text(r)].join('\n');
    await h.start();
    await t.pump(const Duration(seconds: 2));
    expect(find.byType(PermissionCard), findsNothing);
    expect(_panel(), isTrue);
    await h.stop();
  });

  testWidgets('lateTranscriptReplacesPanel', (t) async {
    final h = await _cardChat(t, pending: const []);
    await _show(h, 'card-bash-45');
    await _show(h, 'card-bash-45');
    expect(_panel(), isTrue);
    h.r.transcript = _page(pending: _bashPending);
    await t.pump(const Duration(milliseconds: 800));
    await t.pump();
    expect(find.byType(PermissionCard), findsOneWidget);
    expect(_panel(), isFalse);
    await h.stop();
  });

  testWidgets('stopKeepsPanelAndNoCard', (t) async {
    final h = await _cardChat(t);
    await _show(h, 'card-bash-45');
    await _show(h, 'card-bash-45');
    await t.ensureVisible(find.text('Yes'));
    await t.pump();
    await t.tap(find.text('Yes'));
    await t.pump();
    await t.pump();
    h.r.send([
      ...json(LinkKind.opened, 3, {'cols': 80, 'rows': 24}),
      ...json(LinkKind.lead, 3, {'role': 'leader'}),
    ]);
    await t.pump();
    await t.pump(const Duration(seconds: 3)); // the digit's grid change never comes
    await t.pump();
    expect(_panel(), isTrue);
    expect(find.textContaining('Stopped at step 1 of'), findsOneWidget);
    expect(find.byType(PermissionCard), findsNothing);
    await _show(h, 'card-bash-45');
    await _show(h, 'card-bash-45');
    expect(find.byType(PermissionCard), findsNothing);
    expect(_panel(), isTrue);
    await h.stop();
  });

  testWidgets('stopTextLeavesWithItsPrompt', (t) async {
    final h = await _cardChat(t);
    await _show(h, 'card-bash-45');
    await _show(h, 'card-bash-45');
    await t.ensureVisible(find.text('Yes'));
    await t.pump();
    await t.tap(find.text('Yes'));
    await t.pump();
    await t.pump();
    h.r.send([
      ...json(LinkKind.opened, 3, {'cols': 80, 'rows': 24}),
      ...json(LinkKind.lead, 3, {'role': 'leader'}),
    ]);
    await t.pump();
    await t.pump(const Duration(seconds: 3));
    await t.pump();
    expect(find.textContaining('Stopped at step 1 of'), findsOneWidget);
    await _show(h, 'card-write-45');
    await _show(h, 'card-write-45');
    expect(find.textContaining('Stopped at step 1 of'), findsNothing);
    await h.stop();
  });

  testWidgets('remoteRowGetsDisabledCard', (t) async {
    final h = await _cardChat(t, session: {..._claude, 'remoteHost': 'studio'});
    await _show(h, 'card-bash-45');
    await _show(h, 'card-bash-45');
    expect(find.byType(PermissionCard), findsOneWidget);
    expect(find.text('Answering is off on remote rows until checked'), findsOneWidget);
    expect(find.text('Answer in panel'), findsOneWidget);
    await h.stop();
  });

  testWidgets('toolRowShowsClosedMark', (t) async {
    final h = await _cardChat(t, items: [
      {'kind': 'tool', 'uuid': 'u1', 'id': _bashId, 'name': 'Bash', 'arg': 'touch', 'running': true},
    ]);
    await _show(h, 'card-bash-45');
    await _show(h, 'card-bash-45');
    expect(find.byType(PermissionCard), findsOneWidget);
    expect(find.text('Closed on the computer'), findsNothing);
    await _show(h, 'idle-placeholder-45');
    await _show(h, 'idle-placeholder-45');
    expect(find.byType(PermissionCard), findsNothing);
    expect(find.text('Closed on the computer'), findsOneWidget);
    await h.stop();
  });

  testWidgets('toolRowShowsRejected', (t) async {
    final h = await _cardChat(t, pending: const [], items: [
      {'kind': 'tool', 'uuid': 'u1', 'id': 'r1', 'name': 'Bash', 'arg': 'rejected one', 'isError': true, 'rejected': true, 'mark': 'error'},
      {'kind': 'text', 'uuid': 't1', 'text': 'then'},
      {'kind': 'tool', 'uuid': 'u2', 'id': 'r2', 'name': 'Bash', 'arg': 'failed one', 'isError': true, 'mark': 'error'},
    ]);
    expect(find.text('Rejected'), findsOneWidget);
    expect(find.text('✗'), findsOneWidget);
    await h.stop();
  });

  testWidgets('chatShowsNoAnswerBarOutsidePanel', (t) async {
    final h = await _cardChat(t);
    await _show(h, 'card-bash-45');
    await _show(h, 'card-bash-45');
    expect(find.byType(PermissionCard), findsOneWidget);
    expect(find.byKey(const Key('answer-1')), findsNothing);
    await h.stop();
  });

  for (final split in [false, true]) {
    testWidgets('modelAndPrSitInTheAppBarSubtitle${split ? 'OnASplit' : ''}', (t) async {
      await loadFonts();
      phone(t);
      final h = Harness(t, treeOf(split: split, session: {..._claude, 'cwd': '/work/elis'}));
      h.r.transcript = {
        ..._page(items: [
          {'kind': 'text', 'uuid': 'a1', 'text': 'hello'},
        ]),
        'meta': {
          'title': 'Ask about the lighthouse keeper and the long southern breakwater',
          'model': 'claude-haiku-4-5',
          'effort': 'medium',
          'pr': {'prNumber': 446, 'prRepository': 'o/elis', 'prUrl': 'https://github.com/o/elis/pull/446'},
        },
      };
      await h.start();
      await h.opened();
      await t.pump(const Duration(milliseconds: 800));
      for (final key in ['modelChip', 'prChip']) {
        expect(find.descendant(of: find.byType(AppBar), matching: find.byKey(Key(key))), findsOneWidget);
      }
      expect(t.renderObject<RenderParagraph>(find.byKey(const Key('modelChip'))).didExceedMaxLines, isFalse); // the model is not cut
      expect(find.descendant(of: find.byType(AppBar), matching: find.byKey(const Key('via'))), findsNothing);
      expect(find.descendant(of: find.byType(ChatView), matching: find.byKey(const Key('via'))), findsNothing);
      expect(find.byKey(const Key('via')), findsOneWidget); // over the Chat view, not in it
      final title = t.getRect(find.byType(ChatTitle));
      final dot = t.getRect(find.byKey(const Key('status')));
      final mode = t.getRect(find.byKey(const Key('modeButton')));
      expect(dot.left, greaterThanOrEqualTo(title.right));
      expect(dot.left - title.right, lessThanOrEqualTo(12));
      expect(dot.right, lessThanOrEqualTo(mode.left));
      await expectLater(find.byType(Scaffold), matchesGoldenFile('goldens/session_chat${split ? '_split' : ''}.png'));
      await h.stop();
    });
  }
}
