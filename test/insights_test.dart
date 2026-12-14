import 'dart:io';

import 'package:companion/store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
