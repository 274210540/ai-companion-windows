import 'dart:io';

import 'package:companion/store.dart';
import 'package:companion/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  late Store db;
  late int partner, session;
  final at = DateTime(2026, 12, 14, 9, 30);
  setUp(() {
    dir = Directory.systemTemp.createTempSync('contacts-');
    db = Store.open(dir);
    partner = db.savePartner(null, {'name': '星光', 'description': '朋友'});
    session = db.newSession(partner);
  });
  tearDown(() {
    db.close();
    dir.deleteSync(recursive: true);
  });
  test('reminder parser respects local dates and asks on vague time', () {
    expect(
      reminderFrom('明天下午三点半提醒我开会', at)!.time,
      DateTime(2026, 12, 15, 15, 30),
    );
    expect(
      reminderFrom('10分钟后提醒我休息', at)!.time,
      at.add(const Duration(minutes: 10)),
    );
    expect(reminderFrom('明天提醒我交作业', at)!.direct, isFalse);
    expect(reminderFrom('周五面试结束后问问我怎么样', at)!.direct, isFalse);
    expect(reminderFrom('不要提醒我', at), isNull);
    expect(reminderFrom('如果明天提醒我去散步', at), isNull);
    expect(reminderFrom('明天 25:89 提醒我去散步', at)!.time, isNull);
    expect(reminderFrom('提醒我保管密码', at), isNull);
  });
  test('version 6 backup upgrade resets demo grants and retains contacts on restart', () {
    db.tools.setEnabled(true);
    db.close();
    final sql = sqlite3.open(p.join(dir.path, 'companion.sqlite3'));
    sql.execute(
      'DROP TABLE contact_inbox; DROP TABLE contact_rules; DROP TABLE contact_pauses; DROP TABLE contact_options; DROP TABLE authorized_paths; DROP TABLE task_sources; PRAGMA user_version=6;',
    );
    sql.close();
    db = Store.open(dir);
    expect(db.tools.enabled, isFalse);
    expect(db.contactOptions['enabled'], 0);
    expect(dir.listSync().where((e) => e.path.endsWith('.bak')), hasLength(1));
    db.option('enabled', 1);
    expect(
      db.createFromChat(partner, session, '10分钟后提醒我喝水', at),
      contains('09:40'),
    );
    db.close();
    db = Store.open(dir);
    expect(db.dueContact(at), isNull);
    final due = at.add(const Duration(minutes: 10));
    final row = db.dueContact(due)!;
    expect(db.deliver(row, due, '喝水'), isNotNull);
    expect(db.deliver(row, due, '喝水'), isNull);
    expect(db.messages(partner, session).last['proactive'], contains('定时提醒'));
    expect(db.unread, 1);
    db.snooze(db.inbox.single['message_id'] as int, due);
    expect(db.unread, 0);
    expect(db.dueContact(due), isNull);
    expect(db.dueContact(due.add(const Duration(minutes: 10))), isNotNull);
    db.deleteSession(partner, session);
    expect(db.inbox, isEmpty);
    expect(db.rules, isEmpty);
  });
  test('quiet hours, daily cap, per-partner pause, stale rule and repeat', () {
    db.option('enabled', 1);
    db.option('hello', 1);
    final n = DateTime(2026, 12, 14, 22, 30);
    final morning = DateTime(2026, 12, 15, 8);
    final id = db.schedule(partner, session, 'hello', '早上好', n, period: 1);
    expect(db.dueContact(n), isNull);
    expect(db.dueContact(DateTime(2026, 12, 15, 7, 59)), isNull);
    final due = db.dueContact(morning)!;
    db.silence(partner, true);
    expect(db.deliver(due, morning, '早上好'), isNull);
    db.silence(partner, false);
    db.option('pause', 1);
    expect(db.dueContact(morning), isNull);
    db.option('pause', 0);
    db.stateOfRule(id, false);
    expect(db.dueContact(morning), isNull);
    db.stateOfRule(id, true);
    expect(db.deliver(due, morning, '早上好'), isNotNull);
    expect(
      db.rules.single['due'],
      DateTime(2026, 12, 15, 22, 30).millisecondsSinceEpoch,
    );
    db.schedule(partner, session, 'hello', '再会', morning);
    expect(db.dueContact(morning.add(const Duration(hours: 7))), isNull);
    db.option('limit', 2);
    expect(db.dueContact(morning.add(const Duration(hours: 5))), isNull);
    expect(db.dueContact(morning.add(const Duration(hours: 6))), isNotNull);
    db.schedule(partner, session, 'remind', '闹钟', morning);
    expect(db.dueContact(morning)!['kind'], 'remind');
    db.option(
      'until',
      morning.add(const Duration(hours: 12)).millisecondsSinceEpoch,
    );
    expect(db.dueContact(morning), isNull);
  });
  test('unconfirmed and disabled suggestions never send', () {
    db.option('enabled', 1);
    db.option('follow', 1);
    final turn = db.beginTurn(partner, session, '我的目标是学游泳');
    db.finish(partner, turn, '好的', 'complete');
    db.suggestContact(partner, turn, '我的目标是学游泳', at);
    expect(db.rules.single['state'], 'pending');
    expect(db.dueContact(at.add(const Duration(days: 2))), isNull);
    db.schedule(
      partner,
      session,
      'follow',
      '游泳',
      at,
      replace: db.rules.single['id'] as int,
    );
    final row = db.dueContact(at)!;
    db.removeRule(row['id'] as int);
    expect(db.deliver(row, at, '加油'), isNull);
  });
  test(
    'recurring reminders skip missed occurrences and preserve reply context',
    () {
      db.option('enabled', 1);
      db.schedule(
        partner,
        session,
        'remind',
        '回顾清单',
        at.subtract(const Duration(days: 23)),
        period: 7,
      );
      final row = db.dueContact(at)!;
      db.deliver(row, at, '回顾清单');
      expect(db.dueContact(at), isNull);
      final turn = db.beginTurn(partner, session, '好的');
      expect(db.precedingContact(partner, session, turn.userId), '回顾清单');
      expect(
        db.precedingContact(partner, db.newSession(partner), turn.userId),
        isNull,
      );
      expect(reminderFrom('以后请叫我阿沐', at), isNull);
      expect(reminderFrom('周五晚上八点提醒我买票', at)!.time, DateTime(2026, 12, 18, 20));
    },
  );
  test('two unread greetings back off for 48 hours', () {
    db.option('enabled', 1);
    db.option('hello', 1);
    db.schedule(partner, session, 'hello', '早上好', at, period: 1);
    for (final n in [0, 1]) {
      final tick = at.add(Duration(days: n));
      db.deliver(db.dueContact(tick)!, tick, '早上好');
    }
    expect(db.dueContact(at.add(const Duration(days: 2))), isNull);
    expect(db.dueContact(at.add(const Duration(days: 3))), isNotNull);
  });
  testWidgets(
    'tray and private notifications use a local channel and pause stops dispatch',
    (t) async {
      t.view.physicalSize = const Size(1280, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      const channel = MethodChannel('companion/notifications');
      final bridge = t.binding.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      bridge.setMockMethodCallHandler(channel, (c) async {
        calls.add(c);
        return true;
      });
      addTearDown(() => bridge.setMockMethodCallHandler(channel, null));
      db.option('enabled', 1);
      db.option('quiet', 0);
      db.option('notify', 1);
      db.option('tray', 1);
      db.schedule(
        partner,
        session,
        'remind',
        '未公开的行程',
        DateTime.now().subtract(const Duration(minutes: 1)),
      );
      await t.pumpWidget(CompanionApp(store: db));
      await t.pumpAndSettle();
      expect(calls.map((r) => r.method), ['tray', 'notify']);
      expect(calls.last.arguments, '伙伴给你发来一条消息');
      Future<void> trigger(String name) async {
        await bridge.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(MethodCall(name)),
          (_) {},
        );
        await t.pumpAndSettle();
      }

      await trigger('open');
      expect(db.unread, 0);
      expect(find.text('正在查看主动消息'), findsOneWidget);
      await trigger('pause');
      expect(db.contactOptions['pause'], 1);
      db.schedule(
        partner,
        session,
        'remind',
        '下一条',
        DateTime.now().subtract(const Duration(minutes: 1)),
      );
      await t.pump(const Duration(seconds: 90));
      expect(db.inbox, hasLength(1));
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'settings, direct local scheduling without an API, inbox and chat',
    (t) async {
      t.view.physicalSize = const Size(1280, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(CompanionApp(store: db));
      await t.pumpAndSettle();
      await t.tap(find.text('系统设置'));
      await t.pumpAndSettle();
      await t.tap(find.text('主动消息与更新'));
      await t.pumpAndSettle();
      await t.tap(find.text('允许主动消息'));
      await t.pumpAndSettle();
      expect(db.contactOptions['enabled'], 1);
      await t.tap(find.text('新增提醒'));
      await t.pumpAndSettle();
      expect(find.text('确认保存'), findsOneWidget);
      await t.tap(find.text('取消'));
      await t.pumpAndSettle();
      await t.tap(find.text('通知与频率'));
      await t.pumpAndSettle();
      expect(find.text('免打扰'), findsOneWidget);
      await t.tap(find.text('完成'));
      await t.pumpAndSettle();
      await t.tap(find.text('继续最近的会话'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '10分钟后提醒我喝水');
      await t.tap(find.text('发送'));
      await t.pumpAndSettle();
      expect(db.rules.single['body'], '喝水');
      db.option('quiet', 0);
      db.schedule(
        partner,
        session,
        'remind',
        '去看星星',
        DateTime.now().subtract(const Duration(minutes: 1)),
      );
      await t.pump(const Duration(seconds: 16));
      await t.pumpAndSettle();
      expect(db.inbox.single['body'], contains('去看星星'));
      await t.tap(find.text('系统设置'));
      await t.pumpAndSettle();
      await t.tap(find.text('主动消息与更新'));
      await t.pumpAndSettle();
      await t.tap(find.textContaining('收件箱 ·'));
      await t.pumpAndSettle();
      await t.tap(find.text('去回复'));
      await t.pumpAndSettle();
      expect(db.unread, 0);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
}
