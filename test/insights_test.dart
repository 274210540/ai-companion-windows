import 'dart:io';

import 'package:companion/store.dart';
import 'package:companion/chat.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('personal memory commands distinguish statements, review, questions and refusal', () {
    for (final s in [
      '把目前知道的写入记忆',
      '你先把你目前所知道的写进记忆里吧',
      '帮我把刚才说的记下来',
      '把上面的内容都记住',
      '记住这些',
      '请把这些保存到你的长期记忆里',
      '把我刚刚说的话写进你的记忆',
    ]) {
      expect(memoryInstruction(s), '', reason: s);
    }
    for (final s in [
      '请帮我记住我叫小川',
      '以后叫我小川，记住',
      '我叫小川，帮我记住',
      '记住：我叫小川',
      '把我叫小川写入记忆',
    ]) {
      expect(memoryInstruction(s), contains('小川'), reason: s);
    }
    for (final s in [
      '你还记得我叫什么吗？',
      '你记住了吗',
      '不要记住我说的话',
      '怎么写入记忆',
      '我想问一下你能记住什么',
      '记忆里有什么？',
      '别保存这些',
      '你还记得上次吗',
    ]) {
      expect(memoryInstruction(s), isNull, reason: s);
    }
  });
  group('partner memory', () {
    late Directory dir;
    late Store db;
    late int a, b, session;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('remember-');
      db = Store.open(dir);
      a = db.savePartner(null, {'name': '甲', 'description': '朋友'});
      b = db.savePartner(null, {'name': '乙', 'description': '朋友'});
      session = db.newSession(a);
    });
    tearDown(() {
      db.close();
      dir.deleteSync(recursive: true);
    });
    Turn say(String text, {bool learn = true, String reply = '收到'}) {
      final turn = db.beginTurn(a, session, text);
      db.finish(a, turn, reply, 'complete');
      if (learn) db.learn(a, turn);
      return turn;
    }

    test(
      'opposite preferences require review, and another person is not the user',
      () {
        say('我喜欢咖啡');
        say('我不喜欢咖啡');
        say('我室友叫小川，喜欢茉莉花茶。');
        expect(db.recallMemories(a).single['body'], '我喜欢咖啡');
        expect(db.pendingMemoryCount(a), 1);
      },
    );
    test('stable facts split, save, recall in another session, survive restart and stay private', () {
      final turn = say('我在重庆大学就读，我的专业是机械工程，我喜欢茉莉花茶。');
      expect(
        db.recallMemories(a).map((r) => r['body']),
        unorderedEquals(['我在重庆大学就读', '我的专业是机械工程', '我喜欢茉莉花茶']),
      );
      expect(db.messages(a, session).last['saved_count'], 3);
      db.learn(a, turn);
      db.writeMemoryTurn(a, session, '记住：我在重庆大学就读');
      expect(db.memories(a), hasLength(3));
      db.close();
      db = Store.open(dir);
      expect(
        db
            .recallMemories(a)
            .every(
              (m) => m['automatic'] == 1 && m['evidence_id'] == turn.userId,
            ),
        isTrue,
      );
      final newChat = db.newSession(a);
      final next = db.beginTurn(a, newChat, '我在哪所学校上学？');
      final prompt = assemblePrompt(
        profile: {},
        input: '我在哪所学校上学？',
        history: db.history(a, newChat, next.userId),
        memories: db.recallMemories(a),
        window: 8192,
      );
      expect(prompt.messages.first['content'], contains('重庆大学'));
      db.setMemoryIsolation(a, false);
      db.setMemoryIsolation(b, false);
      expect(db.recallMemories(b), isEmpty);
      expect(db.sharedMemories(), isEmpty);
    });
    const intro = '我在重庆大学读自动化，平时喜欢打羽毛球。';
    const expected = ['我在重庆大学', '我的专业是自动化', '我平时喜欢打羽毛球'];
    test(
      'a natural introduction saves school, major and hobby without tools',
      () {
        say(intro);
        expect(
          db.recallMemories(a).map((m) => m['body']),
          unorderedEquals(expected),
        );
        expect(db.messages(a, session).last['saved_count'], 3);
        expect(db.recallMemories(b), isEmpty);
        say('我的专业是物理学。');
        expect(db.pendingMemoryCount(a), 1);
      },
    );
    test(
      'native quotes cover only supported clauses, without duplicate learning',
      () {
        final turn = db.beginTurn(a, session, intro);
        String write(List<String> quotes) =>
            db.rememberQuotes(a, turn, quotes, db.analysisRevision(a));
        write(['我在重庆大学读数学', '我平时喜欢打羽毛球']);
        expect(db.recallMemories(a), isEmpty);
        expect(write(['平时喜欢打羽毛球']), contains('记住了1条'));
        expect(db.recallMemories(a).single['body'], expected.last);
        expect(write([intro]), contains('记住了2条'));
        db.finish(a, turn, '好的', 'complete');
        db.learn(a, turn);
        expect(
          db.recallMemories(a).map((m) => m['body']),
          unorderedEquals(expected),
        );
        expect(db.messages(a, session).last['saved_count'], 3);
      },
    );
    test('exclude guessed, third-person and hypothetical study details', () {
      for (final body in [
        '我室友在重庆大学读自动化，平时喜欢打羽毛球。',
        '我在重庆大学读自动化吗？',
        '如果我在重庆大学读自动化，平时喜欢打羽毛球。',
        '我在重庆大学读研究生。',
        '别记住我在重庆大学读自动化。',
        '我在重庆大学读什么专业？',
        '我在重庆大学读过一本书。',
      ]) {
        say(body);
      }
      expect(db.recallMemories(a), isEmpty);
    });
    test('retrospective request only uses evidenced, same-session facts', () {
      final other = db.newSession(a);
      final t = db.beginTurn(a, other, '我喜欢游泳');
      db.finish(a, t, '好', 'complete');
      say('我就读于重庆大学。我的专业是自动化。', learn: false, reply: '你大概是大一，工科背景。');
      say('帮我列出学习目录。', learn: false, reply: '你肯定学过Python。');
      say('不要记住我喜欢跑步', learn: false);
      db.writeMemoryTurn(a, session, '你把目前知道的写进记忆里吧');
      expect(db.messages(a, session).last['body'], contains('记住了2条'));
      expect(
        db.recallMemories(a).map((m) => m['body']),
        unorderedEquals(['我就读于重庆大学', '我的专业是自动化']),
      );
      db.writeMemoryTurn(a, session, '把这些都记住');
      expect(db.messages(a, session).last['body'], contains('已经记住'));
      expect(db.recallMemories(a), hasLength(2));
    });
    test(
      'short answers and multi-clause introductions use direct evidence',
      () {
        say('我想聊聊大学', reply: '你在哪所学校上学？');
        say('重庆大学', reply: '你现在大几？');
        say('大一');
        say('我叫小川，主修机械工程，喜欢茉莉花茶。');
        expect(
          db.recallMemories(a).map((m) => m['body']),
          unorderedEquals(['我就读于重庆大学', '我现在是大一', '我叫小川', '我主修机械工程', '我喜欢茉莉花茶']),
        );
      },
    );
    test(
      'private, ambiguous and conflicting facts never silently overwrite',
      () {
        db.writeMemoryTurn(a, session, '记住：我的生日是5月4日');
        expect(db.messages(a, session).last['body'], contains('确认'));
        db.writeMemoryTurn(a, session, '帮我记住我的密码是123456');
        expect(db.messages(a, session).last['body'], contains('没有'));
        db.writeMemoryTurn(a, session, '以后叫我星星，记住');
        db.writeMemoryTurn(a, session, '请记住以后叫我月亮');
        expect(db.recallMemories(a).single['body'], '以后叫我星星');
        expect(db.pendingMemoryCount(a), 2);
        expect(db.memories(a).toString(), isNot(contains('123456')));
      },
    );
    test('no automatic storage for chatter, third parties, guesses, roleplay and opt-outs', () {
      for (final body in [
        '今天挺好',
        '你猜我叫什么',
        '我喜欢奶茶吗？',
        '不要记，我叫小星',
        '我朋友在重庆大学就读',
        '我可能会在重庆大学上学',
        '如果我在重庆大学就读',
        '我刚才喝了水',
        '我们来角色扮演，我是一个侦探。',
      ]) {
        say(body);
      }
      expect(db.recallMemories(a), isEmpty);
    });
  });

  test('local dates keep uncertainty, civil calendar and leap years', () {
    final at = DateTime(2024, 2, 29);
    expect(eventDate('9月15日', at), '09-15');
    expect(eventDate('明年9月15日', at), '2025-09-15');
    expect(eventDate('昨天', at), '2024-02-28');
    expect(eventDate('明年这个时候', at), '2025-02-28');
    expect(eventDate('上周', at), '2024-02-19 至 2024-02-25');
    expect(eventDate('下周二', at), '2024-03-05');
    expect(eventDate('那年', at), isNull);
    expect(eventDate('2月31日', at), isNull);
    expect(eventDate('生日9月15日', at), '每年 09-15');
  });
  test('context, fiction and sensitive details stay distinct', () {
    List<Insight> read(String x, [List<String> history = const []]) =>
        extractInsights(x, history, DateTime(2026, 1, 1));
    expect(read('今天真好。天气不错。'), isEmpty);
    expect(read('今天我毕业了！').single.save, isTrue);
    expect(read('我们第一次去了海边。', ['我们来角色扮演吧']).single.save, isFalse);
    expect(read('还记得我们第一次见面吗？'), isEmpty);
    expect(read('记住：我的生日是5月4日').single.save, isFalse);
    expect(read('记住：我的密码是123456'), isEmpty);
    expect(read('终于通过了，我准备了整整半年。').single.save, isFalse);
    expect(read('终于通过了，我准备了整整半年。', ['我明天有驾照考试']).single.body, contains('考试'));
    expect(
      extractInsights(
        '我常在海边冥想',
        [],
        DateTime.now(),
        suggestions: [
          {'quote': '编造的事实', 'importance': 100},
        ],
      ),
      isEmpty,
    );
    expect(
      extractInsights(
        '我常在海边冥想',
        [],
        DateTime.now(),
        suggestions: [
          {'quote': '我常在海边冥想', 'importance': 92},
        ],
      ).single.save,
      isFalse,
    );
  });
  test(
    'multiple facts stay private and traceable, even on retry and restart',
    () {
      final d = Directory.systemTemp.createTempSync('insight-');
      var store = Store.open(d);
      addTearDown(() {
        store.close();
        d.deleteSync(recursive: true);
      });
      int create(String name) =>
          store.savePartner(null, {'name': name, 'description': '朋友'});
      final a = create('甲'), b = create('乙');
      store.setMemoryIsolation(a, false);
      store.setMemoryIsolation(b, false);
      final sid = store.newSession(a);
      final turn = store.beginTurn(a, sid, '今天我毕业了。昨天我们第一次去看海。');
      store.learn(a, turn);
      expect(store.memories(a), isEmpty);
      store.finish(a, turn, '好', 'complete');
      store.learn(a, turn);
      store.learn(a, turn);
      expect(store.recallMemories(a), hasLength(2));
      expect(
        store.recallMemories(a).every((e) => e['evidence_id'] == turn.userId),
        isTrue,
      );
      expect(store.recallMemories(b), isEmpty);
      expect(store.sharedMemories(), isEmpty);
      store.setSemantic(a, true);
      store.saveProfile(a, '亲切');
      store.saveProfile(a, '自然');
      store.saveProfile(a, store.profiles(a).last['body'] as String);
      store.close();
      store = Store.open(d);
      expect(store.semanticEnabled(a), isTrue);
      expect(store.semanticEnabled(b), isFalse);
      expect(store.profiles(a).first['body'], '亲切');
      store.deleteSession(a, sid);
      expect(store.recallMemories(a).first['evidence_id'], isNull);
      store.clearMemories(a);
      store.learn(a, turn);
      expect(store.memories(a), isEmpty);
      expect(store.profiles(a), isEmpty);
    },
  );
}
