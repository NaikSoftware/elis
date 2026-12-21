import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../terminal/vt.dart';
import '../theme.dart';
import 'checks.dart';
import 'claude_screen.dart';
import 'feed.dart';
import 'grid.dart';
import 'transcript.dart';
import 'workflow_sheet.dart';
import 'write_gate.dart';

const _checks = checks; // the field below shadows the constant in its own default
const _small = TextStyle(fontSize: 12, color: C.muted);
const _mono = TextStyle(fontFamily: mono, fontFamilyFallback: monoFallback, fontSize: 12, color: C.termText);

// markdown markers too: Claude's TUI draws `# Title` and `**bold**` without them
String _key(String s) => norm(s).replaceAll(RegExp(r'[#*_`>]'), '');

/// One Esc that ends once [showing] goes or a new `Interrupted` row appears (check 13: the queue may keep Claude busy).
GateStep _esc(bool Function(ClaudeScreen s) showing) {
  int? at;
  return GateStep(KeyWrite(VtKey.escape), ready: (g) {
    final s = ClaudeScreen.read(g);
    at = s.interrupted;
    return showing(s) && !s.dialog;
  }, done: (g) {
    final s = ClaudeScreen.read(g);
    return !showing(s) || s.interrupted != at;
  });
}

/// Claude's live state between the list and the composer: streaming rows, working line, workflows, limit, queue, statusline.
class BottomStack extends StatefulWidget {
  const BottomStack(
      {super.key,
      required this.screen,
      required this.grid,
      required this.feed,
      required this.gate,
      required this.stale,
      required this.remote,
      this.server = false,
      this.checks = _checks,
      this.onAgent,
      this.onWorkflow,
      this.now = DateTime.now});

  final ClaudeScreen? screen;
  final Grid? grid;
  final TranscriptFeed feed;
  final WriteGate gate;
  final bool stale, remote, server;
  final Checks checks;
  /// A tap on an agent in the expanded statusline, with its Agent call's tool id.
  final void Function(String id)? onAgent;
  /// A tap on a running workflow row, naming that workflow.
  final void Function(String name)? onWorkflow;
  final DateTime Function() now;

  @override
  State<BottomStack> createState() => _BottomStackState();
}

class _BottomStackState extends State<BottomStack> {
  List<VtRow> _status = const [];
  List<ClaudeWorkflow> _workflows = const [];
  bool _colours = true, _expanded = false;
  String? _running; // the label of the button whose sequence the gate runs

  Future<void> _run(String label, int total, Future<void> Function(GateSequence s) body) async {
    setState(() => _running = label);
    final r = await widget.gate.run(total, body);
    if (!mounted) return;
    setState(() => _running = null);
    if (!r.ok) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(r.reason)));
  }

  Widget _button(String label, VoidCallback? onPressed) => FilledButton.tonal(
        style: FilledButton.styleFrom(
            visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 12), minimumSize: const Size(0, 32)),
        onPressed: widget.gate.running ? null : onPressed,
        child: Text(_running == label ? widget.gate.progress : label),
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([widget.feed, widget.gate]),
        builder: (context, _) {
          final s = widget.screen, g = widget.grid;
          if (s == null || g == null) return const SizedBox.shrink();
          if (!s.dialog) {
            _status = [for (final r in s.statusRows) s.rowOf(g, r)];
            _workflows = s.workflows;
            _colours = g.colours;
          }
          final live = !widget.stale;
          return Opacity(
            opacity: live ? 1 : 0.45,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _streaming(s, g),
              if (s.busy || s.working != null) _working(s, live),
              if (s.codexQuestion case final q?) _codexQuestion(s, q, live),
              if (_workflows.isNotEmpty)
                for (final w in _workflows) _workflow(s, w, live)
              else if (!s.busy && s.working == null && s.waiting != null && s.waiting!.toLowerCase().contains('workflow'))
                _waitingRow(s, s.waiting!, live),
              if (s.limit case final l?) _limit(s, l, live),
              ..._queued(s, live),
              if (_status.isNotEmpty) _statusline(s),
            ]),
          );
        },
      );

  Widget _streaming(ClaudeScreen s, Grid g) {
    final lines = switch (s.streaming) {
      (final a, final b) => [for (var r = a; r <= b; r++) g.text(r).trimRight()],
      null => const <String>[],
    };
    if (lines.isNotEmpty) lines[0] = lines[0].replaceFirst(RegExp(r'^⏺\s*'), '');
    final last = widget.feed.items.where((i) => i.kind == 'text').lastOrNull?.text ?? '';
    final show = s.busy &&
        lines.isNotEmpty &&
        !widget.stale &&
        !widget.feed.loading &&
        !_key(last).startsWith(_key(lines[0]));
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 250),
      child: show
          ? Padding(
              key: const ValueKey('streaming'),
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Text(withGridGlyphs(lines.join('\n')), style: const TextStyle(color: C.muted)),
            )
          : const SizedBox.shrink(),
    );
  }

  Widget _working(ClaudeScreen s, bool live) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
        child: Row(spacing: 8, children: [
          SizedBox.square(
              dimension: 14, child: CircularProgressIndicator(strokeWidth: 2, value: live ? null : 0.25, color: C.accent)),
          Expanded(
              child: Text(s.working ?? 'Working…', style: _small, maxLines: 1, overflow: TextOverflow.ellipsis, softWrap: false)),
          _button('Stop', live && s.busy && !s.dialog ? () => _run('Stop', 1, (q) => q.send(_esc((s) => s.busy))) : null),
        ]),
      );

  bool _canOpenWorkflow(ClaudeScreen s, bool live, {required bool hasNative}) {
    if (widget.onWorkflow == null) return false;
    if (hasNative) return !s.dialog;
    return live &&
        !s.dialog &&
        !widget.gate.running &&
        widget.checks.writeBlockedOn(remote: widget.remote, server: widget.server) == null;
  }

  Widget _workflow(ClaudeScreen s, ClaudeWorkflow w, bool live) {
    final hidden = s.dialog;
    final ref = findWorkflow(widget.feed.meta?.workflows ?? const [], name: w.name);
    final canOpen = _canOpenWorkflow(s, live, hasNative: ref != null);
    final runningSteps = ref == null ? const <WorkflowStepRef>[] : [for (final st in ref.steps) if (st.running) st];
    final activeHint = runningSteps.isEmpty
        ? null
        : runningSteps.length == 1 && runningSteps.first.activity != null
            ? '${runningSteps.first.label} · ${runningSteps.first.activity}'
            : '${runningSteps.length} running: ${runningSteps.take(3).map((st) => st.label).join(', ')}';
    final detail = activeHint ?? w.detail;
    final steps = ref?.steps ?? const <WorkflowStepRef>[];
    final count = w.count ?? (steps.isEmpty ? null : '${steps.where((st) => st.done).length}/${steps.length}');
    final elapsed = w.elapsed ?? (ref?.startedAt == null ? null : _elapsed(widget.now().difference(ref!.startedAt!)));
    final progress = steps.isNotEmpty ? steps.where((st) => st.done).length / steps.length : w.progress;
    final meta = [?count, ?elapsed].join(' · ');
    final bar = progress == null
        ? null
        : ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(value: progress, minHeight: 4, backgroundColor: C.surface2, color: C.accent),
          );
    return GestureDetector(
      key: Key('workflow-${w.name}'),
      behavior: HitTestBehavior.opaque,
      onTap: canOpen ? () => widget.onWorkflow!(w.name) : null,
      child: Opacity(
        opacity: hidden ? 0.45 : 1,
        child: Container(
          margin: const EdgeInsets.fromLTRB(12, 3, 12, 3),
          padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
          decoration: BoxDecoration(color: C.surface, borderRadius: BorderRadius.circular(8), border: Border.all(color: C.line)),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(spacing: 6, children: [
              if (w.running)
                SizedBox.square(
                    dimension: 12,
                    child: CircularProgressIndicator(strokeWidth: 1.8, value: live && !hidden ? null : 0.25, color: C.accent))
              else
                const Icon(Icons.check_circle_outline, size: 13, color: C.completedText),
              Expanded(
                child: Text(w.name,
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: C.termText),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
              ),
              if (meta.isNotEmpty) Text(meta, style: _small.copyWith(fontFamily: mono, fontSize: 11)),
              if (widget.onWorkflow != null) Icon(Icons.chevron_right, size: 16, color: canOpen ? C.dim : C.dim.withValues(alpha: 0.4)),
            ]),
            if (bar != null || detail.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Row(spacing: 8, children: [
                  if (bar != null) detail.isEmpty ? Expanded(child: bar) : SizedBox(width: 88, child: bar),
                  if (detail.isNotEmpty)
                    Expanded(child: Text(detail, style: const TextStyle(fontSize: 11, color: C.dim), maxLines: 1, overflow: TextOverflow.ellipsis)),
                ]),
              ),
          ]),
        ),
      ),
    );
  }

  Widget _waitingRow(ClaudeScreen s, String text, bool live) {
    final runningWf = widget.feed.meta?.workflows.where((w) => w.running).firstOrNull;
    final canOpen = _canOpenWorkflow(s, live, hasNative: runningWf != null);
    return GestureDetector(
      key: const Key('workflowWaiting'),
      behavior: HitTestBehavior.opaque,
      onTap: canOpen ? () => widget.onWorkflow!(runningWf?.name ?? '') : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
        child: Row(spacing: 8, children: [
          SizedBox.square(
              dimension: 14, child: CircularProgressIndicator(strokeWidth: 2, value: live ? null : 0.25, color: C.accent)),
          Expanded(child: Text(text, style: _small, maxLines: 1, overflow: TextOverflow.ellipsis)),
          if (widget.onWorkflow != null) Icon(Icons.chevron_right, size: 16, color: canOpen ? C.dim : C.dim.withValues(alpha: 0.4)),
        ]),
      ),
    );
  }

  Widget _codexQuestion(ClaudeScreen s, String text, bool live) {
    final blocked = widget.checks.writeBlockedOn(remote: widget.remote, server: widget.server);
    final action = s.codexQuestionAction;
    return Container(
      key: const Key('codexQuestion'),
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
      decoration: BoxDecoration(color: C.blockedBg, borderRadius: BorderRadius.circular(8), border: Border.all(color: C.blockedLine)),
      child: Row(spacing: 8, children: [
        const Icon(Icons.help_outline, size: 16, color: C.blockedText),
        Expanded(child: Text(text, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: C.blockedText))),
        _button(
          action,
          live && blocked == null && !s.dialog
              ? () => _run(
                  action,
                  1,
                  (q) => q.send(GateStep(
                        KeyWrite(VtKey.arrowLeft, vtShift),
                        ready: (g) => ClaudeScreen.read(g).codexQuestion != null,
                        done: (g) {
                          final now = ClaudeScreen.read(g);
                          return now.dialog || now.codexQuestion == null;
                        },
                      )))
              : null,
        ),
      ]),
    );
  }

  Widget _limit(ClaudeScreen s, String text, bool live) => Container(
        margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
        decoration: BoxDecoration(color: C.blockedBg, borderRadius: BorderRadius.circular(8), border: Border.all(color: C.blockedLine)),
        child: Row(spacing: 8, children: [
          Expanded(child: Text(text, style: const TextStyle(fontSize: 12, color: C.blockedText))),
          _button('Cancel', live && !s.dialog ? () => _run('Cancel', 1, (q) => q.send(_esc((s) => s.limit != null))) : null),
        ]),
      );

  List<Widget> _queued(ClaudeScreen s, bool live) {
    final shown = {for (final q in s.queued) norm(q)};
    final rows = [for (final q in widget.feed.meta?.queued ?? const <String>[]) if (shown.contains(norm(q))) q];
    final c = widget.checks;
    final blocked = c.writeBlockedOn(remote: widget.remote, server: widget.server);
    return [
      for (final q in rows)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 8, 2),
          child: Row(spacing: 8, children: [
            const Icon(Icons.schedule, size: 14, color: C.dim),
            Expanded(child: Text(q, style: const TextStyle(color: C.dim), maxLines: 2, overflow: TextOverflow.ellipsis)),
            if (c.sendNow)
              Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
                _button('Send now', live && blocked == null && !s.dialog ? () => _run('Send now', 2, (g) => _sendNow(g, q)) : null),
                if (blocked != null) Text(blocked, style: const TextStyle(fontSize: 11, color: C.dim)),
              ]),
          ]),
        ),
    ];
  }

  Future<void> _sendNow(GateSequence q, String prompt) async {
    bool queued(ClaudeScreen s) => s.queued.any((x) => norm(x) == norm(prompt));
    String? before;
    String all(Grid g) => [for (var r = 0; r < g.rows.length; r++) g.text(r)].join('\n');
    // shortcut: check 12 has not run, so Ctrl+X ends on any screen change; set it from the check once it does
    await q.send(GateStep(KeyWrite(VtKey.x, vtCtrl), ready: (g) {
      before = all(g);
      final s = ClaudeScreen.read(g);
      return !s.dialog && queued(s);
    }, done: (g) => all(g) != before));
    await q.send(GateStep(KeyWrite(VtKey.s, vtCtrl), ready: (g) => !ClaudeScreen.read(g).dialog, done: (g) => !queued(ClaudeScreen.read(g))));
  }

  Widget _statusline(ClaudeScreen s) {
    final hidden = s.dialog; // a dialog covers them: the last seen rows, dimmed
    final agents = widget.feed.meta?.agents ?? const <AgentRef>[];
    final running = agents.where((a) => a.running).length;
    Widget row(VtRow r) => Text.rich(_colours ? _spans(r) : TextSpan(text: r.text.trim()),
        style: _mono, maxLines: _expanded ? null : 1, softWrap: _expanded, overflow: _expanded ? null : TextOverflow.ellipsis);
    return GestureDetector(
      key: const Key('statusline'),
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => _expanded = !_expanded),
      child: Opacity(
        opacity: hidden ? 0.45 : 1,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 8, 4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [for (final r in _expanded ? _status : _status.take(1)) row(r)])),
              if (!_expanded && running > 0)
                Text(running == 1 ? '· 1 agent' : '· $running agents', key: const Key('agentsHint'), style: _small),
              Icon(_expanded ? Icons.expand_less : Icons.expand_more, size: 16, color: C.dim),
            ]),
            if (_expanded && agents.isNotEmpty)
              _Ticking(
                  active: running > 0,
                  now: widget.now,
                  builder: (now) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        const Padding(padding: EdgeInsets.only(top: 6, bottom: 2), child: Text('Agents', style: _small)),
                        for (final a in [...agents.where((a) => a.running), ...agents.where((a) => !a.running).take(3)])
                          _agent(a, now),
                      ])),
          ]),
        ),
      ),
    );
  }

  Widget _agent(AgentRef a, DateTime now) {
    final colour = a.color == null ? null : tintColor(a.color!);
    final started = a.startedAt;
    return GestureDetector(
      key: Key('agent-${a.id}'),
      behavior: HitTestBehavior.opaque,
      onTap: widget.onAgent == null ? null : () => widget.onAgent!(a.id),
      child: Opacity(
        opacity: a.running ? 1 : 0.5,
        child: Padding(
          padding: const EdgeInsets.only(top: 2, bottom: 2, right: 24),
          child: Row(spacing: 6, children: [
            SizedBox.square(
                dimension: 8,
                child: colour == null ? null : DecoratedBox(decoration: BoxDecoration(color: colour, shape: BoxShape.circle))),
            Text(a.name ?? a.agentType ?? 'agent', style: const TextStyle(fontSize: 12, color: C.termText, fontWeight: FontWeight.w600)),
            if (a.description case final d?)
              Expanded(child: Text(d, style: _small, maxLines: 1, overflow: TextOverflow.ellipsis))
            else
              const Spacer(),
            Text(a.running ? (started == null ? '' : _elapsed(now.difference(started))) : a.state, style: _small),
          ]),
        ),
      ),
    );
  }

  static String _elapsed(Duration d) {
    final s = max(0, d.inSeconds);
    if (s < 60) return '${s}s';
    if (s < 3600) return '${s ~/ 60}m ${s % 60}s';
    return '${s ~/ 3600}h ${s % 3600 ~/ 60}m';
  }

  static TextSpan _spans(VtRow r) {
    final spans = <TextSpan>[];
    final cells = r.cells.where((c) => !c.spacer).toList();
    var end = cells.length;
    while (end > 0 && cells[end - 1].text.trim().isEmpty) {
      end--;
    }
    for (var i = 0; i < end;) {
      final c = cells[i];
      final b = StringBuffer();
      while (i < end && cells[i].fg == c.fg && cells[i].flags == c.flags) {
        b.write(cells[i].text.isEmpty ? ' ' : cells[i].text);
        i++;
      }
      spans.add(TextSpan(
        text: b.toString().replaceAll(' ', ' '),
        style: TextStyle(
          color: (c.fg == null ? _mono.color! : Color(c.fg!)).withValues(alpha: c.faint ? 0.6 : 1),
          fontWeight: c.bold ? FontWeight.w700 : null,
          fontStyle: c.italic ? FontStyle.italic : null,
        ),
      ));
    }
    return TextSpan(children: spans);
  }
}

/// Rebuilds [builder] each second while [active], so a running agent's elapsed time moves between polls.
class _Ticking extends StatefulWidget {
  const _Ticking({required this.active, required this.now, required this.builder});

  final bool active;
  final DateTime Function() now;
  final Widget Function(DateTime now) builder;

  @override
  State<_Ticking> createState() => _TickingState();
}

class _TickingState extends State<_Ticking> {
  Timer? _timer;

  void _arm() {
    _timer?.cancel();
    _timer = widget.active ? Timer.periodic(const Duration(seconds: 1), (_) => setState(() {})) : null;
  }

  @override
  void initState() {
    super.initState();
    _arm();
  }

  @override
  void didUpdateWidget(_Ticking old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active) _arm();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(widget.now());
}
