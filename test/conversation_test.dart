import 'dart:io';

import 'package:companion/store.dart';
import 'package:companion/chat.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory dir;
  late Store db;
  late int a, b, s;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('v11-');
    db = Store.open(dir);
    a = db.savePartner(null, {'name': '甲', 'description': '朋友'});
    b = db.savePartner(null, {'name': '乙', 'description': '朋友'});
    s = db.newSession(a);
  });
  tearDown(() {
    db.close();
    dir.deleteSync(recursive: true);
  });
  int bind() {
    final provider = db.saveProvider(
      name: '模拟',
      kind: '自定义',
      base: 'https://example.test/v1',
      reference: 'fixture',
      enabled: true,
      models: [CatalogModel('alpha', enabled: true, window: 8192)],
    );
    final model = db.catalog(provider).single['id'] as int;
    db.assignModel(a, model);
    return model;
  }

  Turn say(String text, {int? model, bool learn = true}) {
    final turn = db.beginTurn(a, s, text);
    db.finish(a, turn, '收到', 'complete', ordinaryModel: model);
    if (learn) db.learn(a, turn);
    return turn;
  }

  void reopen() {
    db.close();
    db = Store.open(dir);
  }

  test(
    'v10 migrates with backup, legacy replies and permissions preserved',
    () {
      final model = bind();
      final t = say('原有消息');
      db.chatOnly(a);
      db.close();
      final sql = sqlite3.open('${dir.path}/companion.sqlite3');
      sql.execute("""
    DROP TRIGGER clear_quote;
    DROP TRIGGER clear_drafts_quote;
    DROP TRIGGER clear_outbox_quote;
    DROP TABLE message_quotes;
    DROP TABLE memory_writes;
    DROP TABLE message_revisions;
    DROP TABLE contact_muted_topics;
    DROP TABLE app_preferences;
    ALTER TABLE drafts DROP COLUMN quote_message_id;
    ALTER TABLE drafts DROP COLUMN quote_excerpt;
    ALTER TABLE outbox DROP COLUMN quote_message_id;
    ALTER TABLE outbox DROP COLUMN quote_excerpt;
    ALTER TABLE messages DROP COLUMN selected_version;
    ALTER TABLE messages DROP COLUMN reply_model;
    ALTER TABLE memory_events DROP COLUMN temporal;
    ALTER TABLE memory_events DROP COLUMN valid_until;
    PRAGMA user_version=10;
    """);
      sql.close();
      db = Store.open(dir);
      expect(
        dir.listSync().where((f) => f.path.endsWith('.bak')),
        hasLength(1),
      );
      expect(db.partner(a)!['model_id'], model);
      expect(db.tools.blocked(a), hasLength(Capability.values.length));
      expect(db.onboardingStep(db.partner(a)), 4);
      expect(db.messages(a, s).last['body'], '收到');
      expect(() => db.revisionTurn(a, s, t.assistantId), throwsStateError);
    },
  );
  test('onboarding follows real state, private previews and chat-only survive restart', () {
    expect(db.onboardingStep(null), 1);
    expect(db.onboardingStep(db.partner(a)), 2);
    bind();
    expect(db.onboardingStep(db.partner(a)), 3);
    db.setPreference('onboarding_skipped', true);
    db.setPreference('privacy_mode', true);
    db.chatOnly(a);
    reopen();
    expect(db.preference('privacy_mode'), isTrue);
    expect(db.preference('onboarding_skipped'), isTrue);
    expect(db.tools.blocked(b), isEmpty);
    expect(db.tools.blocked(a), hasLength(6));
    say('你好');
    expect(db.onboardingStep(db.partner(a)), 4);
  });
  test('manual reply saves are scoped and survive regenerating the answer', () {
    final model = bind();
    final t = say('这句话是提问', model: model, learn: false);
    final m = db.candidate(a, s, t.assistantId);
    expect(m['body'], '收到');
    expect(db.sourceSession(a, t.assistantId), s);
    expect(db.sourceSession(b, t.assistantId), isNull);
    expect(() => db.candidate(b, s, t.assistantId), throwsStateError);
    expect(
      () => db.candidate(a, db.newSession(a), t.assistantId),
      throwsStateError,
    );
    expect(() => db.userText(a, s, t.assistantId), throwsStateError);
    expect(db.candidate(a, s, t.assistantId)['id'], m['id']);
    db.revise(a, t, body: '换个说法');
    expect(db.candidate(a, s, t.assistantId)['body'], '换个说法');
    expect(db.memories(a).map((m) => m['body']), containsAll(['收到', '换个说法']));
    final live = db.beginTurn(a, s, '还在回复');
    expect(() => db.candidate(a, s, live.assistantId), throwsStateError);
    db.finish(a, live, '未完成', 'cancelled');
    expect(() => db.candidate(a, s, live.assistantId), throwsStateError);
  });
  test('quotes follow draft and outbox independently, never cross sessions or execute', () {
    bind();
    final t = say(r'明天三点提醒我检查 D:\大学', learn: false);
    expect(() => db.quote(db.newSession(b), t.userId), throwsStateError);
    expect(() => db.quote(s, t.userId, '外来内容'), throwsStateError);
    db.quote(s, t.userId);
    db.saveDraft(s, '解释一下');
    reopen();
    expect(db.draft(s), '解释一下');
    db.enqueue(s, '解释一下');
    expect(db.draftQuote(s), isNull);
    db.quote(s, t.assistantId, '收');
    final q = db.waiting(s).single;
    final next = db.beginTurn(a, s, '解释一下', queuedId: q['id'] as int);
    expect(db.draftQuote(s)!['excerpt'], '收');
    expect(db.quotedContext(s, next.userId), contains('提醒我'));
    expect(db.quotedContext(db.newSession(b), next.userId), isNull);
    expect(
      db.messages(a, s).where((m) => m['id'] == next.userId).single['quote_id'],
      t.userId,
    );
    expect(db.rules, isEmpty);
    final sql = sqlite3.open('${dir.path}/companion.sqlite3');
    sql.execute('PRAGMA foreign_keys=ON');
    sql.execute('DELETE FROM messages WHERE session_id=? AND id IN (?,?)', [
      s,
      t.userId,
      t.assistantId,
    ]);
    expect(
      sql.select('SELECT quote_excerpt FROM drafts WHERE session_id=?', [
        s,
      ]).single['quote_excerpt'],
      isNull,
    );
    expect(
      sql.select('SELECT excerpt FROM message_quotes').single['excerpt'],
      '',
    );
    sql.close();
    expect(db.quotedContext(s, next.userId), isNull);
  });
  test('latest ordinary reply only, five versions max, selected text survives restart', () {
    final m = bind();
    final t = say('你好', model: m);
    expect(() => db.revise(b, t, body: '错伙伴'), throwsStateError);
    expect(() => db.revise(a, t, body: '  '), throwsStateError);
    for (var i = 2; i <= 5; i++) {
      db.revise(a, t, body: '版本$i', model: m);
    }
    expect(() => db.revise(a, t, body: '版本6'), throwsStateError);
    expect(db.messages(a, s).last['body'], '版本5');
    db.revise(a, t, version: 1);
    reopen();
    expect(db.messages(a, s).last['versions'], 5);
    expect(db.messages(a, s).last['body'], '收到');
    final receipt = say('操作回执');
    expect(() => db.revise(a, t, version: 2), throwsStateError);
    expect(() => db.revisionTurn(a, s, receipt.assistantId), throwsStateError);
    expect(db.history(a, s, receipt.userId).toString(), isNot(contains('版本5')));
  });
  test('similar preferences require review, never merge across partners', () {
    say('我喜欢喝茉莉花茶');
    say('我晚上喜欢喝无糖热茉莉花茶');
    final pending = db.memories(a).singleWhere((r) => r['state'] == 'pending');
    final old = db.recallMemories(a).single;
    int confirm({int? replace, bool both = false}) => db.saveMemory(
      a,
      pending['id'] as int,
      pending['type'] as String,
      pending['label'] as String,
      pending['body'] as String,
      replaceId: replace,
      keepBoth: both,
    );
    expect(() => confirm(), throwsA(isA<MemoryConflict>()));
    expect(() => confirm(replace: 999), throwsA(isA<MemoryConflict>()));
    confirm(replace: old['id'] as int);
    expect(db.recallMemories(a).single['body'], contains('无糖'));
    expect(db.recallMemories(b), isEmpty);
  });

  test('negative preferences, fuzzy durations and one-off moods keep their meaning', () {
    say('今天有点累');
    say('明天要考高数，有点紧张');
    expect(db.memories(a), isEmpty);
    say('我喜欢咖啡');
    say('我不喜欢咖啡');
    expect(db.pendingMemoryCount(a), 1);
    expect(db.recallMemories(a).single['body'], '我喜欢咖啡');
    final recent = say('这几天戒咖啡');
    final temp = db.turnMemories(a, recent.userId).single;
    expect(temp['temporal'], 'temporary');
    expect(temp['valid_until'], isNull);
    expect(db.recallMemories(a), hasLength(2));
    final explicit = say('3 天内先不跑步');
    final dated = db.turnMemories(a, explicit.userId).single;
    expect(dated['valid_until'], isNotNull);
  });

  test('explicit retrospective records operation separately from source', () {
    final prior = say('我在重庆大学读自动化，平时喜欢打羽毛球。', learn: false);
    db.writeMemoryTurn(a, s, '把目前知道的写入记忆');
    final last = db.messages(a, s).last;
    expect(last['selected_version'], isNull);
    final user = last['operation_id'] as int;
    final items = db.turnMemories(a, user);
    expect(items, isNotEmpty);
    expect(items.every((m) => m['evidence_id'] == prior.userId), isTrue);
    expect(items.every((m) => m['action'] == 'inserted'), isTrue);
    db.undoMemories(a, user, items.map((m) => m['id'] as int).toSet());
    expect(db.recallMemories(a), isEmpty);
    expect(db.messages(a, s).last['saved_count'], 0);
  });

  test('repeat is an update, temporary restriction expires, undo respects ownership', () {
    final first = say('我喜欢羽毛球');
    final again = say('我喜欢羽毛球');
    expect(db.recallMemories(a), hasLength(1));
    expect(db.turnMemories(a, first.userId).single['action'], 'inserted');
    final old = db.turnMemories(a, again.userId).single;
    expect(old['action'], 'updated');
    expect(
      () => db.undoMemories(a, again.userId, {old['id'] as int}),
      throwsStateError,
    );
    final injury = say('最近脚伤，这两周先不打');
    final temp = db.turnMemories(a, injury.userId).single;
    expect(temp['temporal'], 'temporary');
    final until = DateTime.fromMillisecondsSinceEpoch(
      temp['valid_until'] as int,
    );
    expect(until.difference(DateTime.now()).inHours, closeTo(336, 2));
    String context(DateTime at) => assemblePrompt(
      profile: {},
      history: [],
      input: '约我打羽毛球吗',
      window: 8192,
      memories: db.recallMemories(a),
      now: at,
    ).messages.first['content']!;
    expect(context(DateTime.now()), contains('脚伤'));
    expect(
      context(until.subtract(const Duration(milliseconds: 1))),
      contains('当前限时状态（优先于长期偏好）'),
    );
    expect(context(until), isNot(contains('脚伤')));
    expect(context(until), contains('我喜欢羽毛球'));
    expect(db.turnMemories(b, injury.userId), isEmpty);
    expect(db.recallMemories(b), isEmpty);
    db.undoMemories(a, injury.userId, {temp['id'] as int});
    expect(db.recallMemories(a).single['body'], '我喜欢羽毛球');
  });
  test('migration failure rolls back schema changes, preserving the original and backup', () {
    say('迁移前的消息');
    db.close();
    final path = '${dir.path}/companion.sqlite3';
    final broken = sqlite3.open(path);
    broken.execute("""DROP TABLE memory_writes;
        CREATE TABLE memory_writes(placeholder TEXT);
        ALTER TABLE messages DROP COLUMN selected_version;
        PRAGMA user_version=10;""");
    broken.close();
    expect(() => Store.open(dir), throwsA(isA<SqliteException>()));
    final backup = dir.listSync().singleWhere((f) => f.path.endsWith('.bak'));
    for (final file in [path, backup.path]) {
      final prior = sqlite3.open(file);
      expect(prior.select('PRAGMA user_version').single.values.single, 10);
      expect(
        prior
            .select("SELECT body FROM messages WHERE role='user'")
            .single['body'],
        '迁移前的消息',
      );
      expect(
        prior
            .select('PRAGMA table_info(messages)')
            .any((c) => c['name'] == 'selected_version'),
        isFalse,
      );
      if (file == path) prior.execute('DROP TABLE memory_writes');
      prior.close();
    }
    db = Store.open(dir);
  });
  test('delivery revalidates every pause, quiet time, update and topic after drafting', () {
    final at = DateTime(2030, 7, 4, 22, 29);
    db.option('enabled', 1);
    db.option('follow', 1);
    final id = db.schedule(a, s, 'follow', '高数考试', at);
    final draft = db.dueContact(at)!;
    void blocked(DateTime when) {
      expect(db.pendingContact(draft, when), isNull);
      expect(db.deliver(draft, when, '考试怎么样？'), isNull);
      expect(db.unread, 0);
    }

    db.option('pause', 1);
    blocked(at);
    db.option('pause', 0);
    db.silence(a, true);
    blocked(at);
    db.silence(a, false);
    blocked(at.add(const Duration(minutes: 1)));
    expect(db.pendingContact(draft, at), isNotNull);
    db.schedule(a, s, 'follow', '数学考试', at, replace: id);
    blocked(at);
    final revised = db.dueContact(at)!;
    say('以后别问考试了');
    expect(db.deliver(revised, at, '考试怎么样？'), isNull);
    expect(db.mutedTopics, isNotEmpty);
    expect(db.unread, 0);
  });
  test(
    'delivery rechecks the topic after drafting and ignores unrelated endings',
    () {
      db.option('enabled', 1);
      db.option('follow', 1);
      db.option('quiet', 0);
      final at = DateTime.now().add(const Duration(minutes: 10));
      db.schedule(a, s, 'follow', '高数考试', at);
      say('电影结束了');
      say('过了');
      say('英语考完了');
      final due = db.dueContact(at)!;
      say('高数考完了');
      expect(db.deliver(due, at, '考试怎么样？'), isNull);
      expect(db.unread, 0);
      say('我明天面试');
      db.schedule(a, s, 'follow', '面试', at);
      say('今天不想聊了');
      expect(db.mutedTopics, isEmpty);
      expect(db.rules, isEmpty);
    },
  );
  test(
    'follow up respects early completion, topic opt-out and explicit reminders',
    () {
      final now = DateTime(2026, 12, 17, 9);
      db.option('enabled', 1);
      db.option('follow', 1);
      db.option('remind', 1);
      db.option('quiet', 0);
      say('明天考高数紧张');
      expect(db.rules, isEmpty);
      expect(db.recallMemories(a), isEmpty);
      db.createFromChat(a, s, '明午四点问我', now);
      expect(
        db.rules.single['due'],
        DateTime(2026, 12, 18, 16).millisecondsSinceEpoch,
      );
      expect(db.rules.single['state'], 'on');
      say('考完了');
      expect(db.rules, isEmpty);
      db.createFromChat(a, s, '明天下午四点考完，到时候问问我吧', now);
      say('以后别问这个');
      reopen();
      expect(db.mutedTopics.single['partner_id'], a);
      expect(db.rules, isEmpty);
      db.schedule(a, s, 'follow', '考试', now);
      final other = db.newSession(b);
      db.schedule(b, other, 'follow', '考试', now);
      expect(db.dueContact(now)?['partner_id'], b);
      expect(db.dueContact(now.add(const Duration(hours: 13))), isNull);
      expect(db.rules, isEmpty);
      db.schedule(a, s, 'remind', '考试', now);
      expect(
        db.dueContact(now.add(const Duration(hours: 13)))?['kind'],
        'remind',
      );
    },
  );
}
