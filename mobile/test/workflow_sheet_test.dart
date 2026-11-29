import 'dart:io';

import 'package:elis_mobile/chat/chat_composer.dart';
import 'package:elis_mobile/chat/claude_screen.dart';
import 'package:elis_mobile/chat/feed.dart';
import 'package:elis_mobile/chat/grid.dart';
import 'package:elis_mobile/chat/transcript.dart';
import 'package:elis_mobile/chat/workflow_sheet.dart';
import 'package:elis_mobile/chat/write_gate.dart';
import 'package:elis_mobile/terminal/vt.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ansi.dart';

class _Grids extends ChangeNotifier {
  _Grids(this.g);
  Grid g;
  void set(Grid n) {
    g = n;
    notifyListeners();
  }
}

class _Writer implements GateWriter {
  _Writer(this.onWrite);
  final void Function(GateWrite w) onWrite;
  final writes = <GateWrite>[];
  @override
  Future<bool> lead() async => true;
  @override
  Future<bool> write(GateWrite w) async {
    writes.add(w);
    onWrite(w);
    return true;
  }

  @override
  bool pasteSafe(String text) => true;
}

final _now = DateTime.utc(2026, 11, 29, 0, 15, 0);

Grid _listGrid({required int selected}) {
  String row(int i, String glyph, String name) => '${i == selected ? '  ❯ ' : '    '}$glyph $name  7m 3s · 4 agents';
  return Grid.text([
    'Dynamic workflows',
    '2 running · 1 completed',
    '',
    row(0, '●', 'other-workflow'),
    row(1, '●', 'landing-mockups'),
    row(2, '✔', 'landing-understand-strategy'),
    '',
    '↑/↓ to navigate · x to stop · s to save · Enter to view · Esc to close',
  ].join('\n'));
}

void main() {
  testWidgets('workflowSheetRendersOnlySelectedWorkflowWithPhasesAndLiveSteps', (t) async {
    final feed = TranscriptFeed(call: (_) async => const {}, canPoll: () => false, remote: false)..loading = false;
    feed.meta = TranscriptMeta.fromJson({
      'workflows': [
        {
          'id': 'w1',
          'runId': 'wf_1',
          'name': 'landing-mockups',
          'summary': 'Draw 3 landing variants',
          'state': 'running',
          'startedAt': _now.subtract(const Duration(minutes: 7)).toIso8601String(),
          'phases': [
            {'title': 'Draw', 'detail': 'desktop + phone boards'},
            {'title': 'Critique', 'detail': 'independent critic'},
          ],
          'steps': [
            {'id': 'a1', 'label': 'draw:A', 'phase': 'Draw', 'state': 'done', 'tools': 8},
            {
              'id': 'a2',
              'label': 'draw:B',
              'phase': 'Draw',
              'state': 'running',
              'activity': 'Bash · Render board B',
              'startedAt': _now.subtract(const Duration(minutes: 2, seconds: 5)).toIso8601String(),
            },
          ],
        },
        {
          'id': 'w2',
          'runId': 'wf_2',
          'name': 'other-workflow',
          'state': 'done',
          'steps': [
            {'id': 'b1', 'label': 'other:step', 'state': 'done', 'tools': 2},
          ],
        },
      ],
    });
    final grids = _Grids(Grid.text(''));
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: WorkflowSheet(
          feed: feed,
          grids: grids,
          grid: () => grids.g,
          workflowId: 'w1',
          workflowName: 'landing-mockups',
          now: () => _now,
        ),
      ),
    ));

    expect(find.text('landing-mockups'), findsOneWidget);
    expect(find.text('Draw 3 landing variants'), findsOneWidget);
    expect(find.text('Draw'), findsOneWidget);
    expect(find.text('Critique'), findsOneWidget);
    expect(find.text('Pending'), findsOneWidget);
    expect(find.text('draw:A'), findsOneWidget);
    expect(find.text('8 tools'), findsOneWidget);
    expect(find.text('draw:B'), findsOneWidget);
    expect(find.text('Bash · Render board B'), findsOneWidget);
    expect(find.text('2m 5s'), findsOneWidget);
    expect(find.text('other-workflow'), findsNothing);
    expect(find.text('other:step'), findsNothing);
    expect(t.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, closeTo(0.5, 0.001));
  });

  testWidgets('openWorkflowSelectsTargetInDynamicWorkflowsList', (t) async {
    final idle = gridFromAnsi(File('test/fixtures/grid/idle-placeholder-45.ansi').readAsStringSync());
    final typed = gridFromAnsi(File('test/fixtures/grid/idle-placeholder-45.ansi').readAsStringSync());
    final promptRow = ClaudeScreen.read(typed).inputRows!.$1;
    typed.rows[promptRow] = VtRow([for (final c in '❯ /workflows'.runes) VtCell(String.fromCharCode(c))]);
    final grids = _Grids(idle);
    final detail = Grid.text('landing-mockups\nPhase: Draw\nEsc to go back');
    late final _Writer writer;
    writer = _Writer((w) {
      Future.microtask(() {
        if (w is PasteWrite && w.text == '/workflows') {
          grids.set(typed);
        } else if (w is KeyWrite && w.key == VtKey.enter && ClaudeScreen.read(grids.g).bottomStack) {
          grids.set(_listGrid(selected: 0));
        } else if (w is KeyWrite && w.key == VtKey.arrowDown) {
          grids.set(_listGrid(selected: 1));
        } else if (w is KeyWrite && w.key == VtKey.enter) {
          grids.set(detail);
        }
      });
    });
    final feed = TranscriptFeed(call: (_) async => const {}, canPoll: () => false, remote: false)..loading = false;
    final gate = WriteGate(grids: grids, grid: () => grids.g, writer: () => writer, remote: () => false, blocked: () => null);
    final composer = GlobalKey<ChatComposerState>();
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ChatComposer(
          key: composer,
          feed: feed,
          screen: () => ClaudeScreen.read(grids.g),
          colours: true,
          remote: false,
          gate: gate,
        ),
      ),
    ));

    final done = composer.currentState!.openWorkflow('landing-mockups');
    await t.pump(const Duration(seconds: 3));
    await done;
    expect(writer.writes.length, 4);
    expect((writer.writes[0] as PasteWrite).text, '/workflows');
    expect((writer.writes[1] as KeyWrite).key, VtKey.enter);
    expect((writer.writes[2] as KeyWrite).key, VtKey.arrowDown);
    expect((writer.writes[3] as KeyWrite).key, VtKey.enter);
  });

  testWidgets('closeWorkflowPanelSendsEscUntilBottomStackReturns', (t) async {
    final idle = gridFromAnsi(File('test/fixtures/grid/idle-placeholder-45.ansi').readAsStringSync());
    final detail = Grid.text('landing-mockups\nPhase: Draw\nEsc to go back');
    final grids = _Grids(detail);
    var escapes = 0;
    final writer = _Writer((w) {
      if (w is KeyWrite && w.key == VtKey.escape) {
        escapes++;
        Future.microtask(() => grids.set(escapes == 1 ? _listGrid(selected: 1) : idle));
      }
    });
    final feed = TranscriptFeed(call: (_) async => const {}, canPoll: () => false, remote: false)..loading = false;
    final gate = WriteGate(grids: grids, grid: () => grids.g, writer: () => writer, remote: () => false, blocked: () => null);
    final composer = GlobalKey<ChatComposerState>();
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ChatComposer(
          key: composer,
          feed: feed,
          screen: () => ClaudeScreen.read(grids.g),
          colours: true,
          remote: false,
          gate: gate,
        ),
      ),
    ));

    final done = composer.currentState!.closeWorkflowPanel();
    await t.pump(const Duration(seconds: 3));
    await done;
    expect(escapes, 2);
    expect(ClaudeScreen.read(grids.g).bottomStack, isTrue);
  });
}
