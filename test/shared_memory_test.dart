import 'dart:io';

import 'package:companion/chat.dart';
import 'package:companion/main.dart';
import 'package:companion/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory folder;
  late Store store;
  late int a, b;
  setUp(() {
    folder = Directory.systemTemp.createTempSync('companion-shared-');
    store = Store.open(folder);
    a = store.savePartner(null, {'name': '海', 'description': '朋友'});
    b = store.savePartner(null, {'name': '月', 'description': '朋友'});
  });
  tearDown(() {
    store.close();
    folder.deleteSync(recursive: true);
  });
  List<Object?> facts(int viewer) =>
      store.recallMemories(viewer).map((m) => m['body']).toList();

  test('v3 migration preserves isolation, chats and originals without publishing them', () {
    store.setMemoryIsolation(a, false);
    store.saveMemory(a, null, '基本信息', '名字', '小松');
    final session = store.newSession(a);
    final turn = store.beginTurn(a, session, '你好');
    store.finish(a, turn, '早上好', 'complete');
    store.close();
    final db = sqlite3.open(p.join(folder.path, 'companion.sqlite3'));
    db.execute(
      'DROP TABLE queued_turns; DROP TABLE outbox; DROP TABLE drafts; DROP TABLE action_approvals; DROP TABLE tool_runs; DROP TABLE tool_permissions; DROP TABLE tool_global_settings; DROP TABLE partner_permissions; DROP TABLE memory_events; DROP TABLE memory_preferences; DROP TABLE profile_versions; DROP TABLE shared_memory_sources; DROP TABLE shared_memories; DROP TABLE shared_memory_settings; PRAGMA user_version=3;',
    );
    db.close();
    store = Store.open(folder);
    final backup = sqlite3.open(
      folder.listSync().singleWhere((f) => f.path.endsWith('.bak')).path,
    );
    expect(backup.select('PRAGMA user_version').single.values.single, 3);
    backup.close();
    expect(store.messages(a, session), hasLength(2));
    expect(facts(a), ['小松']);
    expect(store.partner(a)!['memory_isolated'], 0);
    expect(store.partner(b)!['memory_isolated'], 1);
    expect(store.sharedMemories(), isEmpty);
    expect(facts(b), isEmpty);
  });

  test(
    'mutual consent and manual library use different gates across restart',
    () {
      store.saveMemory(a, null, '基本信息', '', '个人');
      store.saveMemory(a, null, '基本信息', '', '草稿', confirmed: false);
      store.saveSharedMemory(null, '目标', '计划', '阅读');
      for (final owner in [true, false]) {
        for (final viewer in [false, true]) {
          store.setMemoryIsolation(a, owner);
          store.setMemoryIsolation(b, viewer);
          expect(facts(b), [if (!owner && !viewer) '个人', if (!viewer) '阅读']);
        }
      }
      store.setMemoryIsolation(b, false);
      store.setSharedInjection(false);
      store.close();
      store = Store.open(folder);
      expect(facts(b), ['个人']);
      expect(store.sharedMemories(), hasLength(1));
      store.setMemoryIsolation(a, true);
      expect(facts(b), isEmpty);
      store.setSharedInjection(true);
      expect(facts(b), ['阅读']);
    },
  );

  test('promotion checks ownership and confirmation, withdrawal cannot leak the original', () {
    final id = store.saveMemory(a, null, '喜好／雷点', '茶', '私下的原文');
    final pending = store.saveMemory(
      a,
      null,
      '基本信息',
      '',
      '未确认',
      confirmed: false,
    );
    int publish(int owner, int source) => store.saveSharedMemory(
      null,
      '偏好',
      '茶',
      '共享文案',
      fromPartner: owner,
      fromMemory: source,
    );
    expect(() => publish(a, id), throwsStateError);
    store.setMemoryIsolation(a, false);
    store.setMemoryIsolation(b, false);
    expect(() => publish(b, id), throwsStateError);
    expect(() => publish(a, pending), throwsStateError);
    final shared = publish(a, id);
    expect(() => publish(a, id), throwsStateError);
    expect(facts(b), ['共享文案']);
    expect(store.availableMemories(b), isEmpty);
    expect(store.sharedMemories().single['source_name'], '海');
    store.setSharedInjection(false);
    expect(facts(b), isEmpty);
    expect(facts(a), ['私下的原文']);
    store.setSharedInjection(true);
    store.deleteSharedMemory(shared);
    expect(facts(b), isEmpty);
    expect(facts(a), ['私下的原文']);
    publish(a, id);
    store.deleteMemory(a, id);
    store.deletePartner(a);
    expect(facts(b), ['共享文案']);
    store.clearSharedMemories();
    expect(facts(b), isEmpty);
  });

  test('conflicts need explicit replacement and edits preserve provenance', () {
    store.setMemoryIsolation(a, false);
    final id = store.saveSharedMemory(
      null,
      '偏好',
      'Coffee',
      '浅烘',
      fromPartner: a,
    );
    store.saveSharedMemory(id, '偏好', 'Coffee', '深烘');
    expect(
      store.sharedMemories(search: '深', category: '偏好').single['origin'],
      'chat',
    );
    expect(store.sharedMemories(category: '目标'), isEmpty);
    expect(
      () => store.saveSharedMemory(null, '偏好', 'coffee', '中烘'),
      throwsA(isA<MemoryConflict>()),
    );
    expect(facts(a), ['深烘']);
    store.saveSharedMemory(null, '偏好', 'coffee', '中烘', replaceId: id);
    expect(facts(a), ['中烘']);
  });

  test(
    'shared references never alias private IDs and repeated facts use one slot',
    () {
      store.setMemoryIsolation(a, false);
      final local = store.saveMemory(a, null, '基本信息', '称呼', '小松', pinned: true);
      final global = store.saveSharedMemory(
        null,
        '目标',
        '阅读',
        '每周读书',
        pinned: true,
      );
      store.saveSharedMemory(null, '其他', '', '小松', pinned: true);
      final prompt = assemblePrompt(
        profile: {'name': '海'},
        input: '改叫我青松',
        history: [],
        memories: store.recallMemories(a),
        window: 8192,
      );
      expect(prompt.memoryIds, [local, -global]);
      expect(prompt.messages.first['content'], contains('"范围":"共享总记忆"'));
      expect(prompt.messages.last['content'], '改叫我青松');
      expect(store.recallMemories(a, ids: [-global]).single['body'], '每周读书');
      store.setMemoryIsolation(a, true);
      expect(store.recallMemories(a, ids: [-global]), isEmpty);
    },
  );

  Future<void> start(WidgetTester t) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(CompanionApp(store: store));
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.tap(f);
    await t.pumpAndSettle();
  }

  testWidgets(
    'sharing via chat is local and cancellable even without a model',
    (t) async {
      store.setMemoryIsolation(a, false);
      await start(t);
      await tap(t, find.text('海').first);
      await t.enterText(find.byType(TextField), '所有伙伴都记住：喝花茶');
      await tap(t, find.text('发送'));
      await tap(t, find.byTooltip('关闭').last);
      expect(store.sharedMemories(), isEmpty);
      expect(find.text('所有伙伴都记住：喝花茶'), findsOneWidget);
      await tap(t, find.text('发送'));
      await tap(t, find.text('保存共享记忆'));
      expect(store.sharedMemories().single['body'], '喝花茶');
      expect(store.availableMemories(a, includePending: true), isEmpty);
    },
  );

  testWidgets(
    'isolated promotion blocked then opt-in needs explicit approval',
    (t) async {
      store.saveMemory(a, null, '基本信息', '', '学画画');
      await start(t);
      await tap(t, find.text('海').first);
      await tap(t, find.text('记忆'));
      Future<void> promote() async {
        await tap(t, find.byTooltip('记忆操作').first);
        await tap(t, find.text('提升为共享记忆'));
      }

      await promote();
      await tap(t, find.text('知道了'));
      expect(store.sharedMemories(), isEmpty);
      store.setMemoryIsolation(a, false);
      await promote();
      await tap(t, find.byTooltip('关闭').last);
      expect(store.sharedMemories(), isEmpty);
      await promote();
      await tap(t, find.text('确认提升'));
      expect(store.sharedMemories().single['origin'], 'promotion');
    },
  );

  testWidgets('manual shared memory can be created, edited and deleted', (
    t,
  ) async {
    await start(t);
    await tap(t, find.text('系统设置'));
    await tap(t, find.text('共享总记忆'));
    await tap(t, find.text('新增共享记忆'));
    await t.enterText(find.widgetWithText(TextFormField, '正文'), '骑行');
    await tap(t, find.text('保存共享记忆'));
    expect(store.sharedMemories().single['origin'], 'manual');
    await tap(t, find.byTooltip('编辑共享记忆'));
    await t.enterText(find.widgetWithText(TextFormField, '正文'), '周末骑行');
    await tap(t, find.text('保存共享记忆'));
    expect(store.sharedMemories().single['body'], '周末骑行');
    await tap(t, find.byTooltip('删除共享记忆'));
    await tap(t, find.text('删除'));
    expect(store.sharedMemories(), isEmpty);
  });

  testWidgets(
    'system settings filters, pauses and confirms clearing hidden rows',
    (t) async {
      store.saveSharedMemory(null, '目标', '运动', '游泳');
      store.saveSharedMemory(null, '偏好', '茶', '绿茶');
      await start(t);
      await tap(t, find.text('系统设置'));
      await tap(t, find.text('共享总记忆'));
      await tap(t, find.text('向伙伴提供共享记忆'));
      expect(store.sharedInjection, false);
      await tap(t, find.text('目标'));
      expect(find.text('绿茶'), findsNothing);
      expect(find.text('游泳'), findsOneWidget);
      await t.enterText(find.byType(TextField), '其他');
      await t.pumpAndSettle();
      expect(find.text('游泳'), findsNothing);
      await tap(t, find.text('清空总库'));
      await tap(t, find.text('取消'));
      expect(store.sharedMemories(), hasLength(2));
      await tap(t, find.text('清空总库'));
      await tap(t, find.text('清空'));
      expect(store.sharedMemories(), isEmpty);
    },
  );
}
