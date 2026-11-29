import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../theme.dart';
import 'claude_screen.dart';
import 'feed.dart';
import 'grid.dart';
import 'transcript.dart';

const _monoSmall = TextStyle(fontFamily: mono, fontFamilyFallback: monoFallback, fontSize: 11.5, color: C.muted);
const _muted = TextStyle(fontSize: 12, color: C.muted);

/// Finds a workflow in [workflows] by tool [id] or by [name] (preferring a running one).
WorkflowRef? findWorkflow(List<WorkflowRef> workflows, {String? id, String? name}) {
  if (id != null && id.isNotEmpty) {
    final byId = workflows.where((w) => w.id == id).firstOrNull;
    if (byId != null) return byId;
  }
  if (name == null || name.isEmpty) return null;
  return workflows.where((w) => w.name == name && w.running).firstOrNull ??
      workflows.where((w) => w.name == name).firstOrNull;
}

/// Shows a native bottom sheet tracking one specific Claude Code workflow live.
Future<void> showWorkflowSheet(
  BuildContext context, {
  required TranscriptFeed feed,
  required Listenable grids,
  required Grid? Function() grid,
  String? workflowId,
  required String workflowName,
  VoidCallback? onOpenTerminal,
  DateTime Function() now = DateTime.now,
}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: C.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(14))),
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.78,
        child: WorkflowSheet(
          feed: feed,
          grids: grids,
          grid: grid,
          workflowId: workflowId,
          workflowName: workflowName,
          onOpenTerminal: onOpenTerminal,
          now: now,
        ),
      ),
    );

/// Live progress view of a single Claude Code dynamic workflow: phases, running/done agents and current tool activity.
class WorkflowSheet extends StatefulWidget {
  const WorkflowSheet({
    super.key,
    required this.feed,
    required this.grids,
    required this.grid,
    this.workflowId,
    required this.workflowName,
    this.onOpenTerminal,
    this.now = DateTime.now,
  });

  final TranscriptFeed feed;
  final Listenable grids;
  final Grid? Function() grid;
  final String? workflowId;
  final String workflowName;
  final VoidCallback? onOpenTerminal;
  final DateTime Function() now;

  @override
  State<WorkflowSheet> createState() => _WorkflowSheetState();
}

class _WorkflowSheetState extends State<WorkflowSheet> {
  Timer? _tick;

  void _syncTick(bool running) {
    if (running && _tick == null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!running && _tick != null) {
      _tick?.cancel();
      _tick = null;
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  static String _elapsed(Duration d) {
    final s = max(0, d.inSeconds);
    if (s < 60) return '${s}s';
    if (s < 3600) return '${s ~/ 60}m ${s % 60}s';
    return '${s ~/ 3600}h ${s % 3600 ~/ 60}m';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([widget.feed, widget.grids]),
        builder: (context, _) {
          final workflows = widget.feed.meta?.workflows ?? const <WorkflowRef>[];
          final wf = findWorkflow(workflows, id: widget.workflowId, name: widget.workflowName);
          final g = widget.grid();
          final live = g == null
              ? null
              : ClaudeScreen.read(g).workflows.where((w) => w.name == (wf?.name ?? widget.workflowName)).firstOrNull;
          final running = wf?.running ?? live?.running ?? false;
          _syncTick(running);
          final now = widget.now();
          final steps = wf?.steps ?? const <WorkflowStepRef>[];
          final doneCount = steps.where((s) => s.done).length;
          final totalCount = steps.length;
          final progress = totalCount > 0 ? doneCount / totalCount : live?.progress;
          final countLabel = totalCount > 0 ? '$doneCount/$totalCount' : live?.count;
          final elapsedLabel = live?.elapsed ?? (running && wf?.startedAt != null ? _elapsed(now.difference(wf!.startedAt!)) : null);
          final stats = [
            if (countLabel != null) '$countLabel agents',
            ?elapsedLabel,
            if (live != null && live.detail.isNotEmpty) live.detail,
          ].join(' · ');
          final sections = _sections(wf?.phases ?? const [], steps);

          return SafeArea(
            top: false,
            child: Column(key: Key('workflowSheet-${wf?.name ?? widget.workflowName}'), children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 8, 8),
                child: Row(spacing: 8, children: [
                  _statusIcon(wf?.state ?? (running ? 'running' : 'done'), size: 15),
                  Expanded(
                    child: Text(wf?.name ?? widget.workflowName,
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600), maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                  _statusBadge(wf?.state ?? (running ? 'running' : 'done')),
                  IconButton(
                    key: const Key('workflowSheetClose'),
                    tooltip: 'Close',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close, size: 20, color: C.muted),
                    onPressed: () => Navigator.pop(context),
                  ),
                ]),
              ),
              if (wf?.summary case final sum? when sum.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Align(alignment: Alignment.centerLeft, child: Text(sum, style: _muted, maxLines: 3, overflow: TextOverflow.ellipsis)),
                ),
              if (progress != null || stats.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 6, children: [
                    if (progress != null)
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(value: progress, minHeight: 5, backgroundColor: C.surface2, color: C.accent),
                      ),
                    if (stats.isNotEmpty) Text(stats, style: _monoSmall),
                  ]),
                ),
              const Divider(height: 1),
              Expanded(
                child: sections.isEmpty
                    ? Center(
                        child: Text(running ? 'Starting workflow…' : 'No steps recorded', style: _muted),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                        itemCount: sections.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 12),
                        itemBuilder: (_, i) => _phaseCard(sections[i], now),
                      ),
              ),
              if (running && widget.onOpenTerminal != null) ...[
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      key: const Key('workflowOpenTerminal'),
                      icon: const Icon(Icons.terminal, size: 16),
                      label: const Text('Manage in terminal'),
                      onPressed: () {
                        Navigator.pop(context);
                        widget.onOpenTerminal!();
                      },
                    ),
                  ),
                ),
              ],
            ]),
          );
        },
      );

  Widget _phaseCard(_PhaseSection section, DateTime now) {
    final steps = section.steps;
    final done = steps.where((s) => s.done).length;
    final anyRunning = steps.any((s) => s.running);
    final anyFailed = steps.any((s) => s.failed);
    final phaseState = anyRunning
        ? 'running'
        : anyFailed
            ? 'failed'
            : steps.isNotEmpty && done == steps.length
                ? 'done'
                : 'pending';
    return Container(
      key: Key('wf-phase-${section.title}'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: C.bg, borderRadius: BorderRadius.circular(10), border: Border.all(color: C.line)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 6, children: [
        Row(spacing: 8, children: [
          _statusIcon(phaseState, size: 13),
          Expanded(
            child: Text(section.title,
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: phaseState == 'pending' ? C.muted : C.text)),
          ),
          Text(steps.isEmpty ? 'Pending' : '$done/${steps.length}', style: _monoSmall),
        ]),
        if (section.detail case final d? when d.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 21),
            child: Text(d, style: const TextStyle(fontSize: 11.5, color: C.dim)),
          ),
        for (final step in steps) _stepRow(step, now),
      ]),
    );
  }

  Widget _stepRow(WorkflowStepRef step, DateTime now) {
    final trailing = step.running
        ? (step.startedAt == null ? '' : _elapsed(now.difference(step.startedAt!)))
        : step.tools != null
            ? '${step.tools} ${step.tools == 1 ? 'tool' : 'tools'}'
            : step.state;
    return Opacity(
      opacity: step.done ? 0.65 : 1,
      child: Padding(
        key: Key('wf-step-${step.id}'),
        padding: const EdgeInsets.only(left: 6, top: 2),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 2, children: [
          Row(spacing: 8, children: [
            _statusIcon(step.state, size: 11),
            Expanded(
              child: Text(step.label,
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: C.termText),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis),
            ),
            if (trailing.isNotEmpty) Text(trailing, style: _monoSmall),
          ]),
          if (step.running && step.activity != null && step.activity!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 19),
              child: Text(step.activity!, style: _monoSmall.copyWith(color: C.dim), maxLines: 2, overflow: TextOverflow.ellipsis),
            ),
        ]),
      ),
    );
  }

  static Widget _statusIcon(String state, {required double size}) => switch (state) {
        'running' => SizedBox.square(dimension: size, child: const CircularProgressIndicator(strokeWidth: 1.8, color: C.accent)),
        'done' => Icon(Icons.check_circle_outline, size: size + 2, color: C.completedText),
        'failed' => Icon(Icons.error_outline, size: size + 2, color: C.danger),
        'stopped' => Icon(Icons.stop_circle_outlined, size: size + 2, color: C.muted),
        _ => Icon(Icons.radio_button_unchecked, size: size + 1, color: C.dim),
      };

  static Widget _statusBadge(String state) {
    final (label, color) = switch (state) {
      'running' => ('Running', C.accent),
      'done' => ('Done', C.completedText),
      'failed' => ('Failed', C.danger),
      'stopped' => ('Stopped', C.muted),
      _ => (state, C.muted),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(999)),
      child: Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color)),
    );
  }

  static List<_PhaseSection> _sections(List<WorkflowPhaseRef> declared, List<WorkflowStepRef> steps) {
    final byPhase = <String, List<WorkflowStepRef>>{};
    final unphased = <WorkflowStepRef>[];
    for (final s in steps) {
      if (s.phase case final p? when p.isNotEmpty) {
        (byPhase[p] ??= []).add(s);
      } else {
        unphased.add(s);
      }
    }
    final seen = <String>{};
    final out = <_PhaseSection>[];
    for (final p in declared) {
      if (!seen.add(p.title)) continue;
      out.add(_PhaseSection(p.title, p.detail, byPhase[p.title] ?? const []));
    }
    for (final e in byPhase.entries) {
      if (seen.add(e.key)) out.add(_PhaseSection(e.key, null, e.value));
    }
    if (unphased.isNotEmpty) out.add(_PhaseSection('Steps', null, unphased));
    return out;
  }
}

class _PhaseSection {
  const _PhaseSection(this.title, this.detail, this.steps);

  final String title;
  final String? detail;
  final List<WorkflowStepRef> steps;
}
