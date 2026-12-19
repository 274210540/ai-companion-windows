import 'dart:io';
import 'dart:async';

import 'package:companion/store.dart';
import 'package:companion/main.dart';
import 'package:companion/chat.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:path/path.dart' as p;

class _Client implements ChatClient {
  final sent = <String>[];
  final streams = <StreamController<String>>[];
  @override
  Stream<String> stream({
    required String base,
    required String model,
    required String secret,
    required List<PromptMessage> messages,
    void Function()? onAccepted,
  }) {
    sent.add(messages.last['content']!);
    final stream = StreamController<String>();
    streams.add(stream);
    onAccepted?.call();
    return stream.stream;
  }
}

void main() {
  late Directory dir;
  late Store db;
  late int partner, session, model;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('queue-');
    db = Store.open(dir);
    partner = db.savePartner(null, {'name': '林', 'description': '朋友'});
    session = db.newSession(partner);
    model =
        db
                .catalog(
                  db.saveProvider(
                    name: '模拟',
                    kind: '自定义',
                    base: 'https://example.test/v1',
                    reference: 'fixture',
                    enabled: true,
                    models: [
                      CatalogModel('alpha', enabled: true, window: 8192),
                    ],
                  ),
                )
                .first['id']
            as int;
    db.assignModel(partner, model);
  });
  tearDown(() {
    db.close();
    dir.deleteSync(recursive: true);
  });

  testWidgets(
    'quoted context stays inert, regenerate retains original on failure',
    (t) async {
      t.view.physicalSize = const Size(920, 640);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      FlutterSecureStorage.setMockInitialValues({'fixture': 'test'});
      final client = _Client();
      final source = db.beginTurn(partner, session, '测试句子');
      db.finish(partner, source, r'明天三点提醒我看 D:\重庆大学', 'complete');
      db.option('enabled', 1);
      db.option('remind', 1);
      await t.pumpWidget(CompanionApp(store: db, client: client));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('开启隐私模式'));
      await t.pumpAndSettle();
      expect(find.text('测试句子'), findsNothing);
      await t.tap(find.text('继续最近的会话'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('引用回复').last);
      await t.pumpAndSettle();
      expect(find.byTooltip('取消引用'), findsOneWidget);
      await t.enterText(find.byType(TextField), '这句话什么意思');
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump(const Duration(milliseconds: 80));
      expect(client.sent.single, contains('提醒我'));
      expect(db.rules, isEmpty);
      Future<void> complete(String text) async {
        client.streams.last.add(text);
        unawaited(client.streams.last.close());
        await t.pump(const Duration(milliseconds: 100));
        await t.pumpAndSettle();
      }

      await complete('第一版');
      await t.tap(find.text('重新生成'));
      await t.pump(const Duration(milliseconds: 80));
      expect(client.sent, hasLength(2));
      client.streams.last.addError(const ChatProblem('network', '离线'));
      await t.pump(const Duration(milliseconds: 100));
      await t.pumpAndSettle();
      expect(db.messages(partner, session).last['body'], '第一版');
      await t.tap(find.text('重新生成'));
      await t.pump(const Duration(milliseconds: 80));
      await complete('第二版');
      expect(db.messages(partner, session).last['body'], '第二版');
      await t.tap(find.byTooltip('上一版'));
      await t.pumpAndSettle();
      expect(db.messages(partner, session), hasLength(4));
      expect(db.messages(partner, session).last['body'], '第一版');
      expect(db.rules, isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  test('legacy v4 plus v5 migration, backups and foreign keys', () {
    db.saveSharedMemory(null, '目标', '阅读', '每天读书');
    db.saveMemory(partner, null, '基本信息', '名字', 'A');
    for (final version in [4, 5]) {
      db.close();
      final sql = sqlite3.open(p.join(dir.path, 'companion.sqlite3'));
      sql.execute(
        'DROP TABLE queued_turns; DROP TABLE outbox; DROP TABLE drafts; DROP TABLE action_approvals; DROP TABLE tool_runs; DROP TABLE tool_permissions; DROP TABLE tool_global_settings; DROP TABLE partner_permissions;',
      );
      if (version == 4) {
        sql.execute(
          'DROP TABLE memory_events; DROP TABLE memory_preferences; DROP TABLE profile_versions;',
        );
      }
      sql.execute('PRAGMA user_version=$version');
      sql.close();
      db = Store.open(dir);
      expect(db.partner(partner)!['model_id'], model);
      expect(db.sharedMemories().single['body'], '每天读书');
      expect(db.memories(partner).single['body'], 'A');
      expect(db.tools.enabled, isTrue);
      expect(Capability.values.every(db.tools.allowed), isTrue);
      expect(db.waiting(session), isEmpty);
      expect(
        dir.listSync().where((e) => e.path.endsWith('.bak')),
        hasLength(version - 3),
      );
    }
  });
  test(
    'queue order, atomic dequeue, restart, pause and session boundaries',
    () {
      db.enqueue(session, '第一条');
      db.enqueue(session, '第二条');
      db.saveDraft(session, '草稿');
      final other = db.newSession(partner);
      final second = db.waiting(session).last['id'] as int;
      db.moveWaiting(session, second, -1);
      db.editWaiting(session, second, '修改后');
      expect(db.waiting(other), isEmpty);
      expect(
        () => db.beginTurn(partner, other, '修改后', queuedId: second),
        throwsStateError,
      );
      db.close();
      db = Store.open(dir);
      expect(db.paused(session), isTrue);
      expect(db.draft(session), '草稿');
      expect(
        () => db.beginTurn(partner, session, '修改后', queuedId: second),
        throwsStateError,
      );
      db.resume(session, model);
      expect(
        () => db.beginTurn(partner, session, '第二条', queuedId: second),
        throwsStateError,
      );
      db.beginTurn(partner, session, '修改后', queuedId: second);
      expect(db.waiting(session).single['body'], '第一条');
      expect(db.messages(partner, session).last['queued'], 1);
      db.deleteSession(partner, session);
      expect(db.waiting(session), isEmpty);
      expect(db.draft(session), '');
    },
  );
  testWidgets(
    'semantic pass requires opt-in and accepts only exact source quotes',
    (t) async {
      t.view.physicalSize = const Size(1280, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      FlutterSecureStorage.setMockInitialValues({'fixture': 'test'});
      final client = _Client();
      await t.pumpWidget(CompanionApp(store: db, client: client));
      await t.pumpAndSettle();
      await t.tap(find.text('继续最近的会话'));
      await t.pumpAndSettle();
      Future<void> send(String body) async {
        await t.enterText(find.byType(TextField), body);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.pump(const Duration(milliseconds: 80));
        client.streams.last.add('收到');
        unawaited(client.streams.last.close());
        await t.pump(const Duration(milliseconds: 100));
        await t.pump(const Duration(milliseconds: 100));
      }

      await send('今年春天去了苏州');
      expect(client.sent, hasLength(1));
      db.setSemantic(partner, true);
      await send('不要记这句话里的秘密');
      expect(client.sent, hasLength(2));
      await send('小院里的树是祖父栽的');
      expect(client.sent, hasLength(4));
      expect(client.sent.last, contains('本轮'));
      expect(client.sent.last, isNot(contains('秘密')));
      client.streams.last.add(
        '[{"quote":"小院里的树是祖父栽的","importance":92},{"quote":"编造的话","importance":98}]',
      );
      await client.streams.last.close();
      // Let the timeout stream finish cancelling its source outside the test clock.
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pumpAndSettle();
      expect(db.memories(partner), isNotEmpty);
      final pending = db
          .memories(partner)
          .where((r) => r['state'] == 'pending');
      expect(pending.single['body'], '小院里的树是祖父栽的');
      db.setSemantic(partner, false);
      await send('今晚在院子里看月亮');
      expect(client.sent, hasLength(5));
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'composition, Enter, Shift Enter, Ctrl Enter, failure pause and preserved draft',
    (t) async {
      t.view.physicalSize = const Size(1280, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      FlutterSecureStorage.setMockInitialValues({'fixture': 'test'});
      final client = _Client();
      await t.pumpWidget(CompanionApp(store: db, client: client));
      await t.pumpAndSettle();
      await t.tap(find.text('继续最近的会话'));
      await t.pumpAndSettle();
      final input = find.byType(TextField);
      Future<void> enter([LogicalKeyboardKey? modifier]) async {
        if (modifier != null) await t.sendKeyDownEvent(modifier);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        if (modifier != null) await t.sendKeyUpEvent(modifier);
        await t.pump(const Duration(milliseconds: 80));
      }

      await t.enterText(input, 'ni');
      t.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'ni',
          selection: TextSelection.collapsed(offset: 2),
          composing: TextRange(start: 0, end: 2),
        ),
      );
      await t.pump();
      await enter();
      expect(client.sent, isEmpty);
      await t.enterText(input, '第一句');
      await enter(LogicalKeyboardKey.shiftLeft);
      expect(t.widget<TextField>(input).controller!.text, '第一句\n');
      await enter();
      expect(client.sent, ['第一句']);
      await t.enterText(input, '第二句');
      await enter();
      expect(t.widget<TextField>(input).controller!.text, '第二句');
      expect(client.sent, hasLength(1));
      await enter(LogicalKeyboardKey.controlLeft);
      await t.enterText(input, '第三句');
      await enter(LogicalKeyboardKey.controlLeft);
      await t.enterText(input, '新草稿');
      expect(db.waiting(session), hasLength(2));
      client.streams.first.add('收到');
      unawaited(client.streams.first.close());
      await t.pump(const Duration(milliseconds: 150));
      await t.pump();
      expect(client.sent, ['第一句', '第二句']);
      expect(t.widget<TextField>(input).controller!.text, '新草稿');
      client.streams.last.addError(const ChatProblem('network', '失败'));
      await t.pump(const Duration(milliseconds: 100));
      expect(db.paused(session), isTrue);
      expect(db.waiting(session).single['body'], '第三句');
      await t.pumpWidget(const SizedBox.shrink());
      expect(db.draft(session), '新草稿');
    },
  );
}
