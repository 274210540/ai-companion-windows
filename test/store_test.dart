import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:companion/chat.dart';
import 'package:companion/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory folder;
  late Store store;
  setUp(() {
    folder = Directory.systemTemp.createTempSync('companion-test-');
    store = Store.open(folder);
  });
  tearDown(() {
    store.close();
    folder.deleteSync(recursive: true);
  });

  test('old tool markup is hidden in bubbles, prompts and search without changing user input', () {
    final id = store.savePartner(null, {'name': '禾', 'description': '朋友'});
    final session = store.newSession(id);
    const raw = '<｜｜DSML｜｜calls>list_files</｜｜DSML｜｜calls>';
    final turn = store.beginTurn(id, session, raw);
    store.finish(id, turn, '说明$raw结束', 'complete');
    final rows = store.messages(id, session);
    expect(rows.first['body'], raw);
    expect(rows.last['body'], '说明结束');
    expect(
      store.history(id, session, turn.assistantId + 1).single.assistant,
      '说明结束',
    );
    expect(
      store.searchMessages(id, 'list_files', role: 'assistant').hits,
      isEmpty,
    );
    expect(store.searchMessages(id, '说明').hits.single['after_match'], '结束');
    final old = store.beginTurn(id, session, '下一条');
    store.finish(id, old, raw, 'complete');
    expect(store.messages(id, session).last['body'], '这次没有收到文字回复。');
    final db = sqlite3.open(p.join(folder.path, 'companion.sqlite3'));
    try {
      expect(
        db.select('SELECT body FROM messages WHERE id=?', [
          old.assistantId,
        ]).single['body'],
        raw,
      );
    } finally {
      db.close();
    }
  });

  test('v14 sessions migrate and custom titles survive restart and reset', () {
    final pid = store.savePartner(null, {'name': '老伙伴', 'description': '测试'});
    final sid = store.newSession(pid);
    final turn = store.beginTurn(pid, sid, '自动标题');
    store.finish(pid, turn, '旧回复', 'complete');
    store.close();
    final raw = sqlite3.open(p.join(folder.path, 'companion.sqlite3'));
    raw.execute('ALTER TABLE sessions DROP COLUMN custom_title');
    raw.execute('PRAGMA user_version=14');
    raw.close();
    store = Store.open(folder);
    expect(store.sessions(pid).single['title'], '自动标题');
    store.renameSession(pid, sid, '  自定义标题  ');
    store.close();
    store = Store.open(folder);
    expect(store.sessions(pid).single['title'], '自定义标题');
    expect(store.recentChats().single['title'], '自定义标题');
    expect(store.messages(pid, sid), hasLength(2));
    store.renameSession(pid, sid, '');
    expect(store.sessions(pid).single['title'], '自动标题');
  });

  test(
    'chat search matches punctuation literally and pages within the partner',
    () {
      int partner(String name) =>
          store.savePartner(null, {'name': name, 'description': '自然。'});
      final a = partner('阿沐');
      final b = partner('阿青');
      final first = store.newSession(a);
      final second = store.newSession(a);
      final other = store.newSession(b);
      final older = store.beginTurn(a, first, '第一段会话：前文茶？%_aBc后文');
      store.finish(a, older, '记下茶！', 'complete');
      final near = store.beginTurn(a, second, '第二段会话：茶？%_ABC');
      store.finish(a, near, '也喜欢茶？%_abc', 'complete');
      final excluded = store.beginTurn(b, other, '其他伙伴：茶？%_abc');
      store.finish(b, excluded, '还喜欢茶？XYabc', 'complete');
      const query = '茶？%_abc';
      final page = store.searchMessages(a, query, limit: 2);
      expect(page.hits.map((row) => row['id']), [
        near.assistantId,
        near.userId,
      ]);
      final newest = store.beginTurn(a, second, '稍后写入的茶？%_abc');
      store.finish(a, newest, '记下了', 'complete');
      final next = store.searchMessages(a, query, before: page.next, limit: 2);
      expect(next.next, isNull);
      expect(next.hits.single['id'], older.userId);
      expect(next.hits.single['matched'], '茶？%_aBc');
      expect(next.hits.single['title'], '第一段会话：前文茶？%_aBc后文');
      expect(next.hits.single['after_match'], '后文');
      expect(store.searchMessages(a, query, sessionId: other).hits, isEmpty);
      expect(
        store
            .searchMessages(a, query, sessionId: second, role: 'assistant')
            .hits
            .map((row) => row['id']),
        [near.assistantId],
      );
      expect(
        store.searchMessages(b, '茶？%_abc', role: 'assistant').hits,
        isEmpty,
      );
    },
  );

  test('only lasting user facts become deduplicated pending memories', () {
    final id = store.savePartner(null, {'name': '阿沐', 'description': '自然。'});
    final session = store.newSession(id);
    for (final text in [
      'hello',
      '我今天想喝茉莉花茶。',
      '我喜欢茉莉花茶吗？',
      '对了，我最喜欢茉莉花茶。',
      '我最喜欢茉莉花茶。',
      '以后叫我小松。',
      '今天天气不错，聊点什么吧。',
    ]) {
      final turn = store.beginTurn(id, session, text);
      store.finish(id, turn, '我喜欢跑步。', 'complete');
    }
    final candidates = store.memories(id);
    expect(
      candidates.map((row) => row['body']),
      unorderedEquals(['我最喜欢茉莉花茶', '以后叫我小松']),
    );
    expect(
      candidates.every(
        (row) => row['state'] == 'pending' && row['source_id'] != null,
      ),
      isTrue,
    );
    expect(store.availableMemories(id), isEmpty);
    final source = candidates.first['source_id'] as int;
    expect(store.sourceSession(id, source), session);
    expect(store.sourceSession(id + 1, source), isNull);
  });

  test(
    'isolation gates both directions and only confirmed memories are shared',
    () {
      int partner(String name) =>
          store.savePartner(null, {'name': name, 'description': '说话温和。'});
      final a = partner('阿沐');
      final b = partner('阿青');
      const type = '喜好／雷点';
      final tea = store.saveMemory(a, null, type, '饮品', '喜欢茉莉花茶');
      final cocoa = store.saveMemory(b, null, type, '饮品', '喜欢可可');
      final draft = store.saveMemory(
        a,
        null,
        type,
        '',
        '待核对的偏好',
        confirmed: false,
      );
      Iterable<Object?> visible(int id, {bool drafts = false}) => store
          .availableMemories(id, includePending: drafts)
          .map((row) => row['id']);
      expect(store.partner(a)!['memory_isolated'], 1);
      expect(visible(b), [cocoa]);
      store.setMemoryIsolation(a, false);
      expect(visible(a), [tea]);
      expect(visible(b), [cocoa]);
      store.setMemoryIsolation(b, false);
      expect(visible(a), unorderedEquals([tea, cocoa]));
      expect(visible(b, drafts: true), unorderedEquals([tea, cocoa]));
      expect(visible(a, drafts: true), unorderedEquals([tea, cocoa, draft]));
      final fromA = store
          .availableMemories(b)
          .singleWhere((row) => row['id'] == tea);
      expect(fromA['shared_from'], '阿沐');
      final request = buildPrompt(
        profile: persona(store.partner(b)!),
        input: '想喝什么茉莉花茶？',
        history: [],
        memories: store.availableMemories(b),
        window: 4096,
      );
      expect(
        request.first['content'],
        allOf(contains('喜欢茉莉花茶'), contains('阿沐')),
      );
      store.close();
      store = Store.open(folder);
      expect(visible(b), unorderedEquals([tea, cocoa]));
      store.setMemoryIsolation(a, true);
      expect(visible(b), [cocoa]);
      expect(visible(a), [tea]);
      expect(store.memories(a), hasLength(2));
    },
  );

  test('version 1 upgrades without exposing existing private memories', () {
    final partner = store.savePartner(null, {
      'name': '阿沐',
      'description': '说话温和。',
    });
    final id = store.saveMemory(partner, null, '基本信息', '', '已保留的私人记忆');
    store.close();
    final db = sqlite3.open(p.join(folder.path, 'companion.sqlite3'));
    db.execute(
      'DROP TABLE queued_turns; DROP TABLE outbox; DROP TABLE drafts; DROP TABLE action_approvals; DROP TABLE tool_runs; DROP TABLE tool_permissions; DROP TABLE tool_global_settings; DROP TABLE partner_permissions; DROP TABLE memory_events; DROP TABLE memory_preferences; DROP TABLE profile_versions; DROP TABLE shared_memory_sources; DROP TABLE shared_memories; DROP TABLE shared_memory_settings; DROP VIEW partner_profiles; DROP TABLE partner_model_bindings; DROP TABLE provider_models; DROP TABLE api_providers;',
    );
    db.execute('ALTER TABLE partners DROP COLUMN memory_isolated');
    db.execute('PRAGMA user_version = 1');
    db.close();
    store = Store.open(folder);
    expect(store.partner(partner)!['memory_isolated'], 1);
    expect(store.availableMemories(partner).single['id'], id);
    expect(store.availableMemories(partner).single['shared_from'], isNull);
  });

  test(
    'legacy fields and multiline greeting survive editing as one description',
    () {
      final old = {
        'name': '阿沐',
        'personality': '温和',
        'appearance': '银色短发',
        'examples': '我：在吗？\n阿沐：在。',
        'greeting': '晚上好。\n今天过得怎样？',
      };
      final legacyDb = sqlite3.open(p.join(folder.path, 'companion.sqlite3'));
      legacyDb.execute(
        'INSERT INTO partners(name, persona, updated) VALUES (?, ?, ?)',
        [old['name'], jsonEncode(old), 0],
      );
      final id = legacyDb.lastInsertRowId;
      legacyDb.close();
      final description = personaDescription(persona(store.partner(id)!));
      expect(description, contains('外貌描述：银色短发'));
      expect(description, contains(old['examples']!));
      final edited = '$description\n\n和我一起长大。';
      store.savePartner(id, {'name': '阿沐', 'description': edited});
      expect(persona(store.partner(id)!)['description'], edited);
      final session = store.newSession(id);
      expect(store.messages(id, session).single['body'], old['greeting']);
    },
  );

  test(
    'confirmed memory changes survive restart and stay isolated by partner',
    () {
      int partner(String name) => store.savePartner(null, {
        'name': name,
        'personality': '温和',
        'style': '用短句',
      });
      final a = partner('阿沐');
      final b = partner('阿青');
      const type = '喜好／雷点';
      final id = store.saveMemory(
        a,
        null,
        type,
        '花茶',
        '茉莉花茶',
        confirmed: false,
      );
      String promptFor(int partnerId) {
        final session = store.newSession(partnerId);
        final turn = store.beginTurn(partnerId, session, '想喝什么花茶？');
        expect(store.history(partnerId, session, turn.userId), isEmpty);
        final prompt = buildPrompt(
          profile: persona(store.partner(partnerId)!),
          input: '想喝什么花茶？',
          history: [],
          memories: store.memories(partnerId, confirmed: true),
          window: 4096,
        );
        store.finish(partnerId, turn, '我来想想。', 'complete');
        return prompt.first['content']!;
      }

      expect(promptFor(a), isNot(contains('茉莉花茶')));
      store.saveMemory(a, id, type, '花茶', '茉莉花茶');
      store.close();
      store = Store.open(folder);
      expect(promptFor(a), contains('茉莉花茶'));
      expect(promptFor(b), isNot(contains('茉莉花茶')));
      expect(
        () => store.saveMemory(a, null, type, '花茶', '乌龙茶'),
        throwsA(isA<MemoryConflict>()),
      );
      final replacement = store.saveMemory(
        a,
        null,
        type,
        '花茶',
        '乌龙茶',
        replaceId: id,
      );
      expect(promptFor(a), allOf(contains('乌龙茶'), isNot(contains('茉莉花茶'))));
      store.deleteMemory(a, replacement);
      expect(promptFor(a), isNot(contains('乌龙茶')));
      store.saveMemory(a, null, type, '花茶', '玫瑰花茶');
      store.clearMemories(a);
      expect(promptFor(a), isNot(contains('玫瑰花茶')));
      store.deletePartner(a);
      expect(store.deletionCounts(a), (sessions: 0, memories: 0));
      expect(store.partner(b), isNotNull);
    },
  );

  test('empty install, profile and private avatar survive restart', () {
    expect(store.partners(), isEmpty);
    final id = store.savePartner(null, {
      'name': '阿沐',
      'personality': '温和',
      'style': '短句',
      'greeting': '晚上好',
    }, avatar: Uint8List.fromList([1, 2, 3]));
    final other = store.savePartner(null, {
      'name': '阿青',
      'personality': '开朗',
      'style': '直接',
    });
    final session = store.newSession(id);
    expect(store.messages(id, session).single['body'], '晚上好');
    expect(store.messages(other, session), isEmpty);
    store.close();
    store = Store.open(folder);
    final avatar = store.avatarFile(store.partner(id)!['avatar'] as String);
    expect(avatar.readAsBytesSync(), [1, 2, 3]);
    final profileId =
        store
                .catalog(
                  store.saveProvider(
                    name: '测试',
                    kind: '自定义',
                    base: 'https://example.test/v1',
                    reference: 'key-reference',
                    enabled: true,
                    models: [CatalogModel('chat', window: 4096, enabled: true)],
                  ),
                )
                .single['id']
            as int;
    store.assignModel(id, profileId);
    expect(
      personaDescription(persona(store.partner(id)!)),
      contains('说话风格：短句'),
    );
    expect(store.messages(id, session), hasLength(1));
    store.deletePartner(id);
    expect(store.sessions(id), isEmpty);
    expect(store.messages(id, session), isEmpty);
    expect(avatar.existsSync(), isFalse);
    expect(store.partner(other), isNotNull);
  });

  test('interrupted and retried requests reuse both slots', () {
    final id = store.savePartner(null, {
      'name': '沐',
      'personality': '温和',
      'style': '短句',
    });
    final session = store.newSession(id);
    final turn = store.beginTurn(id, session, '记住：我喜欢茉莉花茶');
    expect(() => store.beginTurn(id, session, '重复发送'), throwsStateError);
    store.checkpoint(id, turn, '我记得');
    store.close();
    store = Store.open(folder);
    expect(store.messages(id, session).last['state'], 'interrupted');
    expect(store.messages(id, session).last['body'], '我记得');
    expect(store.history(id, session, turn.userId), isEmpty);
    store.retryTurn(id, session, turn.assistantId);
    store.finish(id, turn, '已记录', 'complete');
    expect(store.messages(id, session), hasLength(2));
    expect(store.memories(id), hasLength(1));
    expect(store.memories(id).single['state'], 'pending');
    store.deleteSession(id, session);
    expect(store.memories(id).single['source_id'], isNull);
  });
}
