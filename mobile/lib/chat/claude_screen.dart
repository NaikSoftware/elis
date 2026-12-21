import 'dart:math';

import '../screens/prompt.dart';
import '../terminal/vt.dart';
import 'grid.dart';

enum ClaudeMode { manual, acceptEdits, plan, auto, bypass }

final _rule = RegExp(r'^─+( .* ─+)?$');
final _spinner = RegExp(r'^[✶✻✽✢·] \S+…( \(|$)');
final _waiting = RegExp(r'^[✶✻✽✢·]\s+(Waiting for .+?)(?:\s+·\s+\d+\s+messages? hidden\b.*)?$');
final _workflowLead = RegExp(r'^([◯●◐◌✓✔✗✕⊘])\s+(.+)$');
final _workflowBar = RegExp(r'[▰▱]{2,}');
final _fraction = RegExp(r'^(\d+)/(\d+)$');
final _duration = RegExp(r'^\d+[dhms](?:\s*\d+[hms])*$');
final _toolCall = RegExp(r'^(?:[\w.:-]+|[^(]+ \(MCP\))\(');
final _blinkedCall = RegExp(r'^(?:[A-Z][\w.:-]*|[^(]+ \(MCP\))\(');
final _paste = RegExp(r'\[Pasted text #\d+(?: \+\d+ lines)?\]|\[Pasted Content \d+ chars\]');
final _shells = RegExp(r'·\s*(\d+)\s*shells?');
final _agySpinner = RegExp(r'^[⣾⣽⣻⢿⡿⣟⣯⣷]\s+(\S.*)$');
final _codexNumbered = RegExp(r'^›\s*\d+\.');
final _codexWorking = RegExp(r'^[•◦⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏]\s+(.+?)\s*\(([^)]*esc to interrupt[^)]*)\)', caseSensitive: false);
final _codexShiftLeft = RegExp(r'shift\+←\s+to\s+(\w+)', caseSensitive: false);
const _modes = {
  'manual': ClaudeMode.manual,
  'acceptedits': ClaudeMode.acceptEdits,
  'planmode': ClaudeMode.plan,
  'automode': ClaudeMode.auto,
  'bypass': ClaudeMode.bypass,
};

/// One dynamic workflow row drawn below Claude's mode line.
class ClaudeWorkflow {
  const ClaudeWorkflow({required this.name, this.progress, this.count, this.elapsed, this.detail = '', this.running = true});

  final String name;
  final double? progress;
  final String? count, elapsed;
  final String detail;
  final bool running;
}

/// Claude Code's live state read from one grid frame; every rule compares width-agnostically.
/// Antigravity's (`agy`) input box (`>` between rules) and Codex's (`›` shaded band) read into the same fields.
class ClaudeScreen {
  ClaudeScreen._(this._blank);

  final bool _blank;
  Grid? _pane;
  bool agy = false;
  bool codex = false;

  /// Row [r] within the active agent pane (sliced past Codex's Command Center sidebar when present).
  VtRow rowOf(Grid g, int r) => _pane?.rows[r] ?? g.rows[r];

  /// The agent's name for the composer's and Chat's messages.
  String get name => agy ? 'Antigravity' : codex ? 'Codex' : 'Claude';
  bool bottomStack = false;
  String? input;
  (int, int)? inputRows; // the input block's first row and its closing rule
  String draft = '';
  bool pastePlaceholder = false;
  String? working;
  /// Pending async Codex question (`? 1 question` / `shift+← to answer`) shown above the input band.
  String? codexQuestion;
  String codexQuestionAction = 'Answer';
  /// Background-wait status (`Waiting for 1 dynamic workflow to finish`), without marking the main prompt busy.
  String? waiting;
  List<ClaudeWorkflow> workflows = const [];

  /// The spinner row or `esc to interrupt` on the footer: 2.1.329 drops the spinner row while reply text streams.
  bool busy = false;
  String? limit;
  List<String> queued = [];
  List<int> statusRows = [];
  (int, int)? streaming;
  int? interrupted;
  ClaudeMode? mode;
  String? modeText;
  int shells = 0;

  /// A single-frame reading; callers act on it only as plan B Task 18 says.
  bool get dialog => !_blank && !bottomStack;
  bool get idle => bottomStack && !busy;

  static ClaudeScreen read(Grid g) {
    final s = ClaudeScreen._(g.blank);
    final n = g.rows.length;
    bool rule(int r) => _rule.hasMatch(g.text(r).trim());

    // the last rule directly followed by a `❯` (or bash-mode `!`, or agy's `>`) row at column 0, then a closing rule
    var top = -1, bottom = -1;
    for (var r = n - 2; r >= 0 && top < 0; r--) {
      final next = g.text(r + 1);
      if (!rule(r) || !(next.startsWith('❯') || next.startsWith('!') || next == '>' || next.startsWith('> '))) continue;
      for (var b = r + 2; b < n; b++) {
        if (!rule(b)) continue;
        final agy = next.startsWith('>');
        if (!agy || _agyInputBox(g, r, b)) {
          (top, bottom) = (r, b);
          s.agy = agy;
        }
        break;
      }
    }
    if (top < 0 && _readCodex(g, s)) return s;
    final above = top < 0 ? n : top;

    if (top >= 0) {
      s.bottomStack = true;
      s.inputRows = (top + 1, bottom);
      String strip(String t, int i) => (i == 0 && t.isNotEmpty ? t.substring(1) : t).trim();
      final rows = [for (var r = top + 1; r < bottom; r++) r];
      s.input = [for (final (i, r) in rows.indexed) strip(g.text(r), i)].join('\n').trim();
      // agy draws its placeholder in a colour, not faint
      s.draft = [for (final (i, r) in rows.indexed) strip(s.agy ? g.plain(r) : g.bright(r), i)].join('\n').trim();
      if (s.draft == 'Press up to edit queued messages') s.draft = '';
      s.pastePlaceholder = _paste.hasMatch(s.input!);

      var afterMode = false;
      final footerRows = <String>[];
      for (var r = bottom + 1; r < n; r++) {
        final t = g.text(r).trim();
        if (t.isEmpty) continue;
        if (!afterMode && (t.contains('mode on') || t.startsWith('⏸') || t.startsWith('⏵'))) {
          s.modeText = t;
          afterMode = true;
          continue;
        }
        if (afterMode) {
          footerRows.add(t);
        } else if (footerRows.isEmpty && _workflowLead.hasMatch(t) && (_workflowBar.hasMatch(t) || t.contains('/workflows'))) {
          afterMode = true;
          footerRows.add(t);
        } else {
          s.statusRows.add(r);
        }
      }
      if (!s.agy && footerRows.isNotEmpty) s.workflows = _parseWorkflows(footerRows);
      final m = s.modeText;
      if (m != null) {
        final k = norm(m);
        s.mode = _modes.entries.where((e) => k.contains(e.key)).firstOrNull?.value;
        s.shells = int.tryParse(_shells.firstMatch(m)?.group(1) ?? '') ?? 0;
      }
      final footer = norm([for (var r = bottom + 1; r < n; r++) g.text(r)].join()).toLowerCase();
      s.busy = s.agy ? footer.contains('esctocancel') || footer.contains('pressuptoeditqueuedmessages') : footer.contains('esctointerrupt');
    }
    if (s.agy) {
      // agy's history and spinner rows follow none of Claude's markers below
      if (s.busy) s.working = [for (var r = 0; r < above; r++) _agySpinner.firstMatch(g.text(r))?.group(1)].nonNulls.lastOrNull;
      return s;
    }

    var prompt = -1, spin = -1, wait = -1, reply = -1, limit = -1;
    for (var r = 0; r < above; r++) {
      final t = g.text(r);
      if (_spinner.hasMatch(t)) spin = r;
      if (_waiting.hasMatch(t)) wait = r;
      if (t.startsWith('⏺')) reply = r;
      if (t.trimLeft().startsWith('⎿') && t.contains('Interrupted')) s.interrupted = r;
      if (limit <= max(prompt, reply) && (t.contains('Usage limit reached') || t.contains('Continuing automatically at'))) limit = r;
      if (!t.startsWith('❯ ')) continue;
      final p = [t.substring(2).trim()];
      var e = r + 1;
      for (; e < above && g.text(e).startsWith('  ') && !norm(g.text(e)).startsWith('⎿'); e++) {
        p.add(g.text(e).trim());
      }
      if (e < n && norm(g.text(e)).startsWith('⎿Queued')) {
        s.queued.add(p.join(' '));
      } else {
        prompt = r;
      }
    }
    // the spinner and the limit live below the conversation: an older row of either is history
    final live = max(prompt, reply);
    if (limit > live) s.limit = _block(g, limit, above);
    if (wait > live && spin <= wait) s.waiting = _waiting.firstMatch(g.text(wait))!.group(1)!.trim();
    if (spin > live) {
      s.busy = s.bottomStack;
      final w = StringBuffer(g.text(spin).substring(2).trim());
      for (var r = spin + 1; w.toString().contains(' (') && !w.toString().contains(')') && r < above; r++) {
        final t = g.text(r).trim();
        if (t.isEmpty || rule(r)) break;
        w.write(' $t');
      }
      s.working = w.toString();
    }

    if (s.busy) {
      // `⏺ server - tool (MCP)(` may wrap; a running call blinks its ⏺ off, leaving the indent after a blank row
      // a collapsed call group's header is free text; its `⎿` row is what tells it from reply text
      bool result(int r) {
        var e = r + 1;
        while (e < above && g.text(e).startsWith('  ') && !norm(g.text(e)).startsWith('⎿')) {
          e++;
        }
        return e < above && norm(g.text(e)).startsWith('⎿');
      }

      bool call(int r) {
        final t = g.text(r);
        if (t.startsWith('⏺ ')) return _toolCall.hasMatch(_block(g, r, above).substring(2)) || result(r);
        return t.startsWith('  ') &&
            r > 0 &&
            g.text(r - 1).trim().isEmpty &&
            (_blinkedCall.hasMatch(_block(g, r, above)) || result(r));
      }

      final start = [for (var r = prompt + 1; r < above; r++) r].where((r) => g.text(r).startsWith('⏺ ') && !call(r)).lastOrNull;
      if (start != null) {
        var end = start;
        for (var r = start + 1; r < above; r++) {
          final t = g.text(r);
          if (t.isEmpty) continue;
          if (!t.startsWith('  ') || call(r)) break;
          end = r;
        }
        s.streaming = (start, end);
      }
    }
    return s;
  }

  /// Row [r] joined with its indented continuation rows.
  static String _block(Grid g, int r, int end) {
    final b = [g.text(r).trim()];
    for (var i = r + 1; i < end && g.text(i).startsWith('  '); i++) {
      b.add(g.text(i).trim());
    }
    return b.join(' ');
  }

  /// Parses workflow entries below the mode line, joining narrow-screen wraps before reading the bar and stats.
  static List<ClaudeWorkflow> _parseWorkflows(List<String> rows) {
    final entries = <(String, String)>[];
    for (final t in rows) {
      final m = _workflowLead.firstMatch(t);
      if (m != null) {
        entries.add((m.group(1)!, m.group(2)!.trim()));
      } else if (entries.isNotEmpty) {
        final (glyph, prev) = entries.last;
        final midBar = (prev.endsWith('▰') || prev.endsWith('▱')) && (t.startsWith('▰') || t.startsWith('▱'));
        entries[entries.length - 1] = (glyph, midBar ? '$prev$t' : '$prev $t');
      }
    }
    final out = <ClaudeWorkflow>[];
    for (final (glyph, body) in entries) {
      final bar = _workflowBar.firstMatch(body);
      if (bar == null && !body.contains('/workflows')) continue;
      final running = const {'◯', '◐', '◌'}.contains(glyph);
      final String name;
      final String rawAfter;
      if (bar != null) {
        name = body.substring(0, bar.start).trim();
        rawAfter = body.substring(bar.end).trim();
      } else {
        final firstDot = body.indexOf('·');
        name = (firstDot < 0 ? body : body.substring(0, firstDot)).trim();
        rawAfter = firstDot < 0 ? '' : body.substring(firstDot + 1).trim();
      }
      if (name.isEmpty) continue;
      final truncated = rawAfter.startsWith('…');
      final after = truncated ? rawAfter.substring(1).trim() : rawAfter;
      final parts = [
        for (final p in after.split('·'))
          if (p.trim() case final s when s.isNotEmpty && s != '…' && !s.startsWith('/workflows')) s,
      ];
      String? count, elapsed;
      double? progress;
      if (parts.isNotEmpty) {
        if (_fraction.firstMatch(parts.first) case final f?) {
          count = parts.removeAt(0);
          final done = int.parse(f.group(1)!), total = int.parse(f.group(2)!);
          progress = total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
        }
      }
      if (progress == null && bar != null && !truncated) {
        final glyphs = bar.group(0)!;
        progress = '▰'.allMatches(glyphs).length / glyphs.length;
      }
      if (parts.isNotEmpty && _duration.hasMatch(parts.first)) elapsed = parts.removeAt(0);
      out.add(ClaudeWorkflow(name: name, progress: progress, count: count, elapsed: elapsed, detail: parts.join(' · '), running: running));
    }
    return out;
  }

  /// Tells agy's real input box from a prompt echo (`───\n> …`) followed later by a dialog's top rule.
  static bool _agyInputBox(Grid g, int r, int b) {
    // agy's prompt echo draws a 60-col divider while its input box rules span the full width
    if (g.text(r).trim().length != g.text(b).trim().length) return false;
    // on a coloured grid, a prompt echo's `>` is bold while the input box's `>` is not
    if (g.colours && g.rows[r + 1].cells.isNotEmpty && g.rows[r + 1].cells.first.bold) return false;
    var end = g.rows.length;
    while (end > b + 1 && g.text(end - 1).trim().isEmpty) {
      end--;
    }
    // below the box sit only background-task rows and the footer, packed directly under `b` with no blank gap or dialog
    for (var f = b + 1; f < end; f++) {
      final t = g.text(f).trim();
      if (t.isEmpty || t.contains('↑/↓')) return false;
    }
    return promptOptions([for (var f = b + 1; f < end; f++) g.text(f)].join('\n')).isEmpty;
  }

  static bool _hasBg(Grid g, int r) => g.colours && g.rows[r].cells.any((c) => c.bg != null);

  static bool _isCodexFooter(String trimmed) {
    final lower = trimmed.toLowerCase();
    return lower.contains('? for shortcuts') ||
        lower.contains('context left') ||
        lower.contains('% left') ||
        lower.contains('tab to queue') ||
        lower.contains('for agents') ||
        lower.contains('esc to interrupt') ||
        lower.contains('f2 to view') ||
        trimmed.contains(' · ~/') ||
        trimmed.contains(' · /');
  }

  static bool _isCodexDialogLine(String trimmed) {
    final lower = trimmed.toLowerCase();
    return lower.contains('enter select') ||
        lower.contains('esc back') ||
        lower.contains('press enter to confirm') ||
        lower.contains('enter to submit') ||
        lower.contains('allow command?') ||
        trimmed.contains('↑/↓');
  }

  static int _findBar(VtRow row, int target, bool exact) {
    if (exact) return target < row.cells.length && row.cells[target].text == '│' ? target : -1;
    var best = -1;
    for (var c = max(10, target - 3); c <= min(row.cells.length - 1, target + 3); c++) {
      if (row.cells[c].text != '│') continue;
      if (best < 0 || (c - target).abs() < (best - target).abs()) best = c;
    }
    return best;
  }

  static int? _codexBarCol(Grid g) {
    final n = g.rows.length;
    var end = n;
    while (end > 0 && g.text(end - 1).trim().isEmpty) {
      end--;
    }
    if (end < 6) return null;

    final lastCells = g.rows[end - 1].cells;
    var barCol = -1;
    for (var c = 12; c < lastCells.length; c++) {
      if (lastCells[c].text == '│') {
        barCol = c;
        break;
      }
    }
    if (barCol < 0) return null;

    final sample = min(end, 8);
    for (var r = end - sample; r < end; r++) {
      if (_findBar(g.rows[r], barCol, g.colours) < 0) return null;
    }

    final leftHint = VtRow(lastCells.sublist(0, barCol)).text.trim().toLowerCase();
    if (leftHint.contains('↑/↓') || leftHint.contains('esc close') || leftHint.contains('esc back') || leftHint.contains('enter select')) {
      return null;
    }
    return barCol;
  }

  /// Column index where Codex's right pane starts past its Command Center `│` sidebar, or null when unsplit.
  static int? codexRightPaneStart(Grid g) {
    final barCol = _codexBarCol(g);
    if (barCol == null) return null;
    var end = g.rows.length;
    while (end > 0 && g.text(end - 1).trim().isEmpty) {
      end--;
    }
    final cells = g.rows[end - 1].cells;
    var k = barCol + 1;
    if (k < cells.length && cells[k].text == ' ') k++;
    return k;
  }

  /// Slices past Codex's left Command Center sidebar (`<sidebar> │ <pane>`) when a consistent vertical `│` divider
  /// runs through the bottom rows and the sidebar itself is not showing an active navigation/dialog hint.
  static Grid? codexRightPane(Grid g) {
    final barCol = _codexBarCol(g);
    if (barCol == null) return null;
    final n = g.rows.length;
    final sliced = <VtRow>[];
    for (var r = 0; r < n; r++) {
      final cells = g.rows[r].cells;
      final c = _findBar(g.rows[r], barCol, g.colours);
      if (c < 0) {
        sliced.add(VtRow(const []));
        continue;
      }
      var k = c + 1;
      if (k < cells.length && cells[k].text == ' ') k++;
      sliced.add(VtRow(k < cells.length ? cells.sublist(k) : const []));
    }
    return Grid(sliced, colours: g.colours);
  }

  /// Reads Codex's live input band (`› ...` near the bottom, shaded on coloured grids) and working/footer lines,
  /// both full-width and beside Codex's Command Center sidebar (`│`).
  static bool _readCodex(Grid g, ClaudeScreen s) {
    if (_readCodexPane(g, s)) return true;
    final right = codexRightPane(g);
    if (right == null || !_readCodexPane(right, s)) return false;
    s._pane = right;
    return true;
  }

  static bool _readCodexPane(Grid g, ClaudeScreen s) {
    final n = g.rows.length;
    var end = n;
    while (end > 0 && g.text(end - 1).trim().isEmpty) {
      end--;
    }
    if (end == 0) return false;

    var start = -1;
    for (var r = end - 1; r >= 0; r--) {
      final t = g.text(r);
      if ((t == '›' || t.startsWith('› ')) && !_codexNumbered.hasMatch(t)) {
        start = r;
        break;
      }
    }
    if (start < 0) return false;

    final shaded = _hasBg(g, start);
    var inputEnd = start + 1;
    while (inputEnd < end) {
      final lt = g.text(inputEnd);
      if (shaded) {
        if (!_hasBg(g, inputEnd) || lt.trim().isEmpty) break;
      } else {
        final trimmed = lt.trim();
        if (trimmed.isEmpty || _rule.hasMatch(trimmed) || !lt.startsWith('  ') || _isCodexFooter(trimmed)) break;
      }
      inputEnd++;
    }
    var bandEnd = inputEnd;
    if (shaded) {
      while (bandEnd < end && _hasBg(g, bandEnd) && g.text(bandEnd).trim().isEmpty) {
        bandEnd++;
      }
    } else if (bandEnd < end && _rule.hasMatch(g.text(bandEnd).trim())) {
      bandEnd++;
    }

    // Any numbered choice or dialog line below `start` means `start` was an earlier prompt echo above a dialog.
    final below = <int>[];
    for (var r = bandEnd; r < end; r++) {
      final raw = g.text(r);
      final trimmed = raw.trim();
      if (_codexNumbered.hasMatch(raw) || _isCodexDialogLine(trimmed)) return false;
      if (trimmed.isNotEmpty) below.add(r);
    }
    if (below.length > 4) return false;
    if (below.isNotEmpty) {
      if (promptOptions([for (var r = bandEnd; r < end; r++) g.text(r)].join('\n')).isNotEmpty) return false;
      final hasFooter = below.any((r) => _isCodexFooter(g.text(r).trim()));
      if (below.first - bandEnd > (hasFooter ? 2 : 1)) return false;
      if (!hasFooter && !shaded) return false;
    } else if (!shaded && end - bandEnd > 1) {
      return false;
    }

    s.codex = true;
    s.bottomStack = true;
    s.inputRows = (start, inputEnd);
    String strip(String t, int i) => (i == 0 && t.isNotEmpty ? t.substring(1) : t).trim();
    final rows = [for (var r = start; r < inputEnd; r++) r];
    s.input = [for (final (i, r) in rows.indexed) strip(g.text(r), i)].join('\n').trim();
    s.draft = [for (final (i, r) in rows.indexed) strip(g.bright(r), i)].join('\n').trim();
    s.pastePlaceholder = _paste.hasMatch(s.input!);
    s.statusRows.addAll(below);

    final footerNorm = norm([for (final r in below) g.text(r)].join()).toLowerCase();
    if (footerNorm.contains('esctointerrupt')) s.busy = true;

    var above = start;
    if (above > 0 && shaded && _hasBg(g, above - 1) && g.text(above - 1).trim().isEmpty) {
      above--;
    } else if (above > 0 && !shaded && _rule.hasMatch(g.text(above - 1).trim())) {
      above--;
    }
    for (var r = above - 1; r >= max(0, above - 10); r--) {
      final t = g.text(r).trim();
      if (t.isEmpty) continue;
      if (t == '›' || t.startsWith('› ')) break;
      if (s.codexQuestion == null) {
        if (_codexShiftLeft.firstMatch(t) case final qm?) {
          final verb = qm.group(1)!;
          s.codexQuestionAction = '${verb[0].toUpperCase()}${verb.substring(1).toLowerCase()}';
          var label = '';
          final before = t.substring(0, qm.start).replaceFirst(RegExp(r'^[?•·\s]+'), '').replaceFirst(RegExp(r'[·\s]+$'), '');
          if (before.isNotEmpty) {
            label = before;
          } else {
            for (var p = r - 1; p >= max(0, r - 2); p--) {
              final pt = g.text(p).trim();
              if (pt.isEmpty) continue;
              if (pt.startsWith('?')) label = pt.substring(1).trim();
              break;
            }
          }
          s.codexQuestion = label.isEmpty ? 'Pending question' : label;
          continue;
        }
      }
      if (s.working == null) {
        if (_codexWorking.firstMatch(t) case final m?) {
          s.busy = true;
          s.working = '${m.group(1)!.trim()} (${m.group(2)!.trim()})';
          break;
        }
        if (norm(t).toLowerCase().contains('esctointerrupt')) {
          s.busy = true;
          s.working = t.replaceFirst(RegExp(r'^[•◦⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏]\s*'), '').trim();
          break;
        }
      }
    }
    return true;
  }
}
