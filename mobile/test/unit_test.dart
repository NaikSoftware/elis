import 'package:elis_mobile/chat/mode.dart';
import 'package:elis_mobile/client.dart';
import 'package:elis_mobile/model.dart';
import 'package:elis_mobile/screens/prompt.dart';
import 'package:elis_mobile/theme.dart';
import 'package:elis_mobile/watch.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Chat mode', () {
    test('chatNeedsTheTreesOwnAgentAndAnId', () {
      Session s(Map m) => Session(m, 'w', 'W');
      expect(chatAvailable(s({'agent': 'claude', 'agentSessionId': 'a1'}), 'left'), isTrue);
      expect(chatAvailable(s({'foreground': ['claude'], 'agentSessionId': 'a1'}), 'left'), isFalse); // origin sent no agent
      expect(chatAvailable(s({'agent': 'claude'}), 'left'), isFalse);
      expect(chatAvailable(s({'agent': 'claude', 'agentSessionId': 'a1', 'agentPane': 'right'}), 'left'), isFalse);
      expect(chatAvailable(s({'agent': 'antigravity', 'agentSessionId': 'a1'}), 'left'), isTrue);
      expect(chatAvailable(s({'agent': 'antigravity'}), 'left'), isTrue);
      expect(chatAvailable(s({'agent': 'codex', 'agentSessionId': 'a1'}), 'left'), isTrue);
      expect(chatAvailable(s({'agent': 'codex'}), 'left'), isTrue);
      expect(chatAvailable(s({'agent': 'opencode', 'agentSessionId': 'a1'}), 'left'), isFalse);
    });

    test('autoPicksChatAndAManualPickSticks', () {
      final c = Session({'id': 'x', 'agent': 'claude', 'agentSessionId': 'a1'}, 'w', 'W');
      ModePicks.pick('x', null);
      expect(shownMode(c, 'left'), ViewMode.chat);
      ModePicks.pick('x', ViewMode.term);
      expect(shownMode(c, 'left'), ViewMode.term);
      final gone = Session({'id': 'x'}, 'w', 'W');
      ModePicks.pick('x', ViewMode.chat);
      expect(shownMode(gone, 'left'), ViewMode.term); // a pick of an unavailable Chat shows Term
      ModePicks.pick('x', null);
    });

    test('a host too old for the transcript turns Chat off', () {
      final c = Session({'id': 'old', 'agent': 'claude', 'agentSessionId': 'a1'}, 'w', 'W');
      ModePicks.tooOld.add('old');
      expect(chatAvailable(c, 'left'), isFalse);
      ModePicks.tooOld.remove('old');
    });

    test('remote reads remoteHost', () {
      expect(Session({'remoteHost': 'mac'}, 'w', 'W').remote, isTrue);
      expect(Session({}, 'w', 'W').remote, isFalse);
    });

    test('remoteTerminalPanesAreLive', () {
      const surfaces = [
        {'kind': 'left', 'backedByZmx': false},
        {'kind': 'right', 'backedByZmx': false},
      ];
      expect(Session({'remoteHost': 'box', 'surfaces': surfaces}, 'w', 'W').livePanes, {'left', 'right'});
      expect(Session({'remoteHost': 'box', 'content': 'page', 'surfaces': surfaces}, 'w', 'W').livePanes, isEmpty);
      expect(Session({'surfaces': surfaces}, 'w', 'W').livePanes, isEmpty);
    });
  });

  group('AutoFit', () {
    test('fits a visible screen and gives the grid back when hidden', () {
      final f = AutoFit();
      expect(f.next(fitted: false, visible: true), isTrue);
      expect(f.next(fitted: true, visible: true), isNull);
      expect(f.next(fitted: true, visible: false), isFalse);
      expect(f.next(fitted: false, visible: false), isNull);
    });

    test('a manual restore or the computer taking the grid back stops refitting', () {
      final f = AutoFit()..wanted = false;
      expect(f.next(fitted: true, visible: true), isFalse);
      expect(f.next(fitted: false, visible: true), isNull);
    });
  });

  group('macOS server compat', () {
    test('blink reads statusBlink when blink is absent', () {
      expect(Session({'statusBlink': true}, 'w', 'W').blink, isTrue);
      expect(Session({'blink': true}, 'w', 'W').blink, isTrue);
      expect(Session({}, 'w', 'W').blink, isFalse);
    });

    test('agent comes from the foreground argv when the tree has no agent', () {
      expect(Session({'foreground': ['claude', '--resume', 'x']}, 'w', 'W').agent, 'claude');
      expect(Session({'foreground': ['/opt/bin/agy']}, 'w', 'W').agent, 'antigravity');
      expect(Session({'foreground': ['node', '--no-warnings', '/usr/lib/codex']}, 'w', 'W').agent, 'codex');
      expect(Session({'foreground': ['vim', 'claude']}, 'w', 'W').agent, '');
      expect(Session({'agent': 'codex', 'foreground': ['claude']}, 'w', 'W').agent, 'codex');
      expect(Session({}, 'w', 'W').agent, '');
    });

    test('shortens /home and /Users prefixes', () {
      expect(shortHome('/home/ann/src'), '~/src');
      expect(shortHome('/Users/ann'), '~');
      expect(shortHome('/opt/x'), '/opt/x');
    });

    test('expands ~ only as a leading path element', () {
      expect(expandHome('~/src', '/Users/ann'), '/Users/ann/src');
      expect(expandHome('~', '/Users/ann'), '/Users/ann');
      expect(expandHome('~x/a', '/Users/ann'), '~x/a');
    });

    test('parses palette names and hex tints', () {
      expect(tintColor('teal'), isNotNull);
      expect(tintColor('red'), isNotNull);
      expect(tintColor('#ff8800'), const Color(0xFFFF8800));
      expect(tintColor('#ff88'), isNull);
      expect(tintColor(''), isNull);
    });
  });

  group('Pairing.parse', () {
    const fp = 'd6804234939ad32471883bb5743cf3e435d24d0e1a02085f0adf7a51634cb443';
    const token = 'B9nEPMC4LDwT26URUTdmlho5YnA9mIq2gvBL86UnvVo';

    test('reads the link elisctl mobile serve prints', () {
      final p = Pairing.parse('elis://pair?h=192.168.1.20&p=8765&t=$token&f=$fp&n=naik-station')!;
      expect((p.host, p.port, p.token, p.fingerprint, p.name), ('192.168.1.20', 8765, token, fp, 'naik-station'));
    });

    test('names the computer by its address without n', () {
      expect(Pairing.parse('elis://pair?h=10.0.2.2&p=1&t=$token&f=${fp.toUpperCase()}')!.name, '10.0.2.2');
    });

    test('refuses anything else', () {
      for (final bad in [
        '',
        'https://pair?h=a&p=1&t=$token&f=$fp',
        'elis://pair?h=a&p=0&t=$token&f=$fp',
        'elis://pair?h=a&p=8765&t=short&f=$fp',
        'elis://pair?h=a&p=8765&t=$token&f=abc',
        'elis://pair?p=8765&t=$token&f=$fp',
      ]) {
        expect(Pairing.parse(bad), isNull, reason: bad);
      }
    });

    test('round-trips through JSON', () {
      final p = Pairing.parse('elis://pair?h=h&p=2&t=$token&f=$fp')!;
      expect(Pairing.fromJson(p.toJson()).toJson(), p.toJson());
    });
  });

  group('promptOptions', () {
    test("reads Claude Code's boxed permission prompt", () {
      const screen = '''
╭──────────────────────────────────────╮
│ Bash command                         │
│   cmake --build build -j8            │
│ Do you want to proceed?              │
│ ❯ 1. Yes                             │
│   2. Yes, and don't ask again for    │
│      cmake commands                  │
│   3. No, and tell Claude what to do  │
╰──────────────────────────────────────╯''';
      expect(promptOptions(screen).map((o) => o.key), ['1', '2', '3']);
      expect(promptOptions(screen).first.label, 'Yes');
    });

    test('a later list replaces an earlier one and gaps do not count', () {
      expect(promptOptions('1. old\n2. old\nthen\n1. A\n2. B').map((o) => o.label), ['A', 'B']);
      expect(promptOptions('1. A\n3. C'), isEmpty);
      expect(promptOptions('step 1. done'), isEmpty);
    });

    test('offers y/n for a trailing [y/N] question', () {
      expect(promptOptions('Overwrite file? [y/N]').map((o) => o.key), ['y', 'n']);
      expect(promptOptions('Overwrite? [y/N]\n\$ '), isEmpty);
    });

    test('long labels are cut', () {
      expect(promptOptions('1. ${'x' * 40}\n2. b').first.label.length, 24);
    });
  });

  test('a session row fills with its progress and waves while indeterminate, never while blocked', () {
    Session s(String status, Object? progress) => Session({'status': status, 'progress': progress}, 'w', 'W');
    expect(s('idle', {'value': '3/7', 'fraction': 3 / 7, 'source': 'control'}).fill, closeTo(3 / 7, 1e-9));
    expect(s('idle', {'value': '3/7', 'fraction': 3 / 7, 'source': 'control'}).waves, isFalse);
    expect(s('idle', {'value': 'indeterminate', 'source': 'terminal'}).fill, isNull);
    expect(s('idle', {'value': 'indeterminate', 'source': 'terminal'}).waves, isTrue);
    expect(s('blocked', {'value': '40%', 'fraction': 0.4, 'source': 'control'}).fill, isNull);
    expect(s('blocked', {'value': 'indeterminate', 'source': 'terminal'}).waves, isFalse);
    expect(s('active', null).waves, isTrue);
    expect(s('idle', null).fill, isNull);
  });

  test('promptTail drops frames and blank rows', () {
    expect(promptTail('╭────╮\n│ a  │\n\n│ b  │\n╰────╯', rows: 6), 'a\nb');
    expect(promptTail('1\n2\n3\n4', rows: 2), '3\n4');
  });

  test('Alert.of: blocked, completed and notify alert; other events do not', () {
    Alert? of(String kind, Map p) => Alert.of({'kind': kind, 'session': 's1', 'payload': p});
    final b = of('status', {'status': 'blocked', 'name': 'claude'})!;
    expect((b.sessionId, b.title, b.body, b.status), ('s1', 'claude', 'needs your input', 'blocked'));
    expect(of('status', {'status': 'completed'})!.body, 'finished');
    final n = of('notify', {'title': 'Build', 'body': 'green'})!;
    expect((n.title, n.body, n.status), ('Build', 'green', 'notify'));
    final c = of('notify', {'name': 'Redesign tree', 'title': 'Claude Code', 'body': 'Claude needs your permission'})!;
    expect((c.title, c.body), ('Redesign tree', 'Claude needs your permission'));
    expect(of('notify', {'name': 'Redesign tree', 'title': 'Claude Code', 'body': ''})!.body, 'Claude Code');
    expect(of('notify', {'name': 'Redesign tree', 'title': 'Redesign tree', 'body': ''})!.body, '');
    expect(of('status', {'status': 'active'}), isNull);
    expect(of('lifecycle', {}), isNull);
  });

  test('alert notifications stack under their workspace, and only the session alerts', () {
    final [n, sum] = alertNotifications(Alert('s1', 'claude', 'finished', 'completed'), 'elis');
    final other = alertNotifications(Alert('s2', 'codex', 'finished', 'completed'), 'site').last;
    expect((n.payload, n.details.groupKey, n.details.setAsGroupSummary), ('s1', 'ws:elis', false));
    expect((sum.title, sum.payload, sum.details.groupKey, sum.details.setAsGroupSummary), ('elis', '', 'ws:elis', true));
    expect(n.details.groupAlertBehavior, GroupAlertBehavior.children);
    expect((n.details.channelId, n.details.vibrationPattern), ('agent-alerts', alertVibration));
    expect(other.id, isNot(sum.id));
    expect(alertNotifications(Alert('s3', 'x', 'y', 'notify'), '').last.title, 'Sessions');
  });

  test('an alert goes once the computer shows its session read, and its summary with the last one', () {
    Session s(String id, {String status = 'idle', int unseen = 0}) => Session({'id': id, 'status': status, 'unseen': unseen}, 'w', 'W');
    final p = PostedAlerts();
    final [a, sum] = alertNotifications(Alert('s1', 'x', 'y', 'completed'), 'W');
    p.add('s1', sum.id);
    p.add('s2', sum.id);
    expect(p.read([s('s1'), s('s2')]), isEmpty, reason: 'a tree from before the alert');
    expect(p.read([s('s1', status: 'completed'), s('s2', unseen: 1)]), isEmpty);
    expect(p.read([s('s1')]), [a.id]);
    expect(p.read([s('s1')]), isEmpty);
    expect(p.closed('s2'), [alertNotifications(Alert('s2', 'x', 'y', 'notify'), 'W').first.id, sum.id]);
    expect(p.closed('s2'), isEmpty);
  });
}
