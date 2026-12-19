import 'dart:io';

import 'package:companion/contracts/m1_chat_contract.dart';
import 'package:companion/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory root;
  late Store store;
  late int partner, other, session, model;
  setUp(() {
    root = Directory.systemTemp.createTempSync('impact-');
    store = Store.open(root);
    partner = store.savePartner(null, {'name': '星遥', 'description': '朋友'});
    other = store.savePartner(null, {'name': '小雪', 'description': '朋友'});
    session = store.newSession(partner);
    final provider = store.saveProvider(
      name: '模拟',
      kind: '自定义',
      base: 'https://example.test/v1',
      reference: 'fixture',
      enabled: true,
      models: [CatalogModel('mock', enabled: true, window: 8192)],
    );
    model = store.catalog(provider).single['id'] as int;
    store.assignModel(partner, model);
  });
  tearDown(() {
    store.close();
    root.deleteSync(recursive: true);
  });

  Turn send(String text, {bool ordinary = true}) {
    final t = store.beginTurn(partner, session, text);
    store.finish(
      partner,
      t,
      '收到。',
      'complete',
      ordinaryModel: ordinary ? model : null,
    );
    return t;
  }

  test('delete impact covers all six dependencies and makes no writes', () {
    final t = send('我喜欢羽毛球');
    store.learn(partner, t);
    final memory = store.turnMemories(partner, t.userId).single['id'] as int;
    store.setMemoryIsolation(partner, false);
    final shared = store.saveSharedMemory(
      null,
      '偏好',
      '运动',
      '周末打球',
      fromPartner: partner,
      fromMemory: memory,
    );
    store.quote(session, t.userId);
    send('说说这个');
    store.quote(session, t.userId);
    store.enqueue(session, '排队正文');
    store.quote(session, t.userId);
    store.saveDraft(session, '草稿正文');
    final plan = store.schedule(
      partner,
      session,
      'remind',
      '打球',
      DateTime(2035, 5, 4, 12),
      source: t.userId,
    );
    final check = sqlite3.open('${root.path}/companion.sqlite3');
    addTearDown(check.close);
    int revision() =>
        check.select('PRAGMA data_version').single.values.first as int;
    final before = revision();
    final preview = store.deleteImpact(partner, session, t.userId);
    expect(preview.kind, MessageImpactKind.deleteMessage);
    expect(preview.quotedByHistoryCount, 1);
    expect(preview.referencedByDraft, isTrue);
    expect(preview.referencedByOutboxCount, 1);
    expect(preview.turnMemories.single.id, memory);
    expect(preview.turnMemories.single.action, 'inserted');
    expect(preview.sharedCopies.single.sharedId, shared);
    expect(preview.linkedPlans.single.ruleId, plan);
    expect(preview.baseline.linkedPlanIds, [plan]);
    expect(preview.linkedPlans.clear, throwsUnsupportedError);
    expect(
      store.deleteImpact(partner, session, t.assistantId).hasAnyImpact,
      isFalse,
    );
    expect(store.draft(session), '草稿正文');
    expect(store.waiting(session).single['body'], '排队正文');
    expect(revision(), before);
  });

  test('edit checks both messages and distinguishes a paused queue from a running one', () {
    final t = send('周五打球');
    store.quote(session, t.assistantId);
    store.enqueue(session, '保留下来');
    expect(store.canEditTurn(partner, session, t.userId), isFalse);
    store.pause(session, true);
    store.quote(session, t.userId);
    final due = DateTime(2035, 5, 4, 12);
    final one = store.schedule(
      partner,
      session,
      'remind',
      '打球',
      due,
      source: t.userId,
    );
    final two = store.schedule(
      partner,
      session,
      'follow',
      '今天打球吗',
      due,
      source: t.assistantId,
      pending: true,
    );
    store.stateOfRule(one, false);
    final preview = store.editTurnImpact(partner, session, t.userId);
    expect(preview.kind, MessageImpactKind.editTurn);
    expect(preview.baseline.pairedAssistantId, t.assistantId);
    expect(preview.baseline.pairedAssistantSelectedVersion, 1);
    expect(preview.referencedByDraft, isTrue);
    expect(preview.referencedByOutboxCount, 1);
    expect(preview.baseline.linkedPlanIds, [one, two]);
    expect(
      store
          .deleteImpact(partner, session, t.assistantId)
          .linkedPlans
          .single
          .ruleId,
      two,
    );
    expect(
      store.deleteImpact(partner, session, t.userId).referencedByOutboxCount,
      0,
    );
  });

  test('retains the write type and includes manual sources only once', () {
    final first = send('我喜欢羽毛球');
    store.learn(partner, first);
    final repeat = send('我喜欢羽毛球');
    store.learn(partner, repeat);
    final preview = store.editTurnImpact(partner, session, repeat.userId);
    expect(preview.turnMemories.single.action, 'updated');
    final original = store.deleteImpact(partner, session, first.userId);
    expect(original.turnMemories.single.action, 'inserted');
    expect(preview.turnMemories.single.id, original.turnMemories.single.id);
    final manual = send('请保留这句话');
    final item = store.candidate(partner, session, manual.userId);
    final impact = store.deleteImpact(partner, session, manual.userId);
    expect(impact.turnMemories.single.id, item['id']);
    expect(impact.turnMemories.single.action, 'source');
  });

  test(
    'edit commits both rows, resets revisions and preserves queued bodies',
    () {
      final t = send('我喜欢羽毛球');
      store.learn(partner, t);
      store.revise(partner, t, body: '旧版本二', model: model);
      store.quote(session, t.assistantId);
      store.enqueue(session, '继续排队');
      store.pause(session, true);
      store.quote(session, t.userId);
      store.saveDraft(session, '继续写');
      final preview = store.editTurnImpact(partner, session, t.userId);
      store.commitEditedTurn(
        partner,
        session,
        t.userId,
        expectedImpact: preview,
        newUserBody: '周六去游泳',
        newAssistantBody: '好呀',
        actualModelId: model,
      );
      final rows = store.messages(partner, session);
      expect(rows.first['edited_at'], isNotNull);
      expect(rows.last['versions'], 1);
      expect(store.history(partner, session, t.assistantId + 1).single, (
        user: '周六去游泳',
        assistant: '好呀',
      ));
      expect(store.waiting(session).single['quote_excerpt'], isNull);
      expect(store.waiting(session).single['body'], '继续排队');
      expect(store.draftQuote(session), isNull);
      expect(store.draft(session), '继续写');
      expect(store.turnMemories(partner, t.userId), isEmpty);
      expect(store.memories(partner), isNotEmpty);
      expect(() => store.revise(partner, t, version: 2), throwsStateError);
    },
  );

  test(
    'plan choice is explicit and same-ID rescheduling invalidates a preview',
    () {
      final t = send('周五打球');
      final due = DateTime(2035, 5, 4, 12);
      final rule = store.schedule(
        partner,
        session,
        'remind',
        '打球',
        due,
        source: t.userId,
      );
      final before = store.editTurnImpact(partner, session, t.userId);
      void submit(MessageImpact preview, [PlanResolution? action]) =>
          store.commitEditedTurn(
            partner,
            session,
            t.userId,
            expectedImpact: preview,
            newUserBody: '周六打球',
            newAssistantBody: '好',
            actualModelId: model,
            linkedPlanAction: action,
          );
      expect(() => submit(before), throwsStateError);
      store.schedule(partner, session, 'remind', '改时间', due, replace: rule);
      expect(
        () => submit(before, PlanResolution.cancel),
        throwsA(isA<StaleMessageImpactException>()),
      );
      expect(store.messages(partner, session).first['body'], '周五打球');
      expect(store.rules.single['body'], '改时间');
      submit(
        store.editTurnImpact(partner, session, t.userId),
        PlanResolution.keep,
      );
      expect(store.rules.single['id'], rule);
      store.deleteMessage(
        partner,
        session,
        t.userId,
        expectedImpact: store.deleteImpact(partner, session, t.userId),
        linkedPlanAction: PlanResolution.cancel,
      );
      expect(store.rules, isEmpty);
      expect(store.messages(partner, session).single['body'], '好');
      expect(store.history(partner, session, t.assistantId + 1), isEmpty);
    },
  );

  test(
    'deleting a quoted answer invalidates every excerpt, not the user text',
    () {
      final first = send('第一轮');
      store.quote(session, first.assistantId);
      final next = send('第二轮');
      final stale = store.deleteImpact(partner, session, first.assistantId);
      store.quote(session, first.assistantId);
      store.enqueue(session, '排队');
      store.quote(session, first.assistantId);
      store.saveDraft(session, '草稿');
      expect(
        () => store.deleteMessage(
          partner,
          session,
          first.assistantId,
          expectedImpact: stale,
        ),
        throwsA(isA<StaleMessageImpactException>()),
      );
      store.deleteMessage(
        partner,
        session,
        first.assistantId,
        expectedImpact: store.deleteImpact(partner, session, first.assistantId),
      );
      expect(store.quotedContext(session, next.userId), isNull);
      expect(store.messages(partner, session)[1]['quote_id'], isNull);
      expect(store.draftQuote(session), isNull);
      expect(store.draft(session), '草稿');
      expect(store.waiting(session).single['quote_excerpt'], isNull);
      expect(
        store.history(partner, session, next.assistantId + 1).single.user,
        '第二轮',
      );
    },
  );

  test('v11 migrates with a recoverable snapshot and retains messages', () {
    final t = send('旧库');
    store.close();
    final db = sqlite3.open('${root.path}/companion.sqlite3');
    db.execute(
      'ALTER TABLE messages DROP COLUMN edited_at; PRAGMA user_version=11;',
    );
    db.close();
    store = Store.open(root);
    expect(store.userText(partner, session, t.userId), '旧库');
    expect(store.messages(partner, session).first['edited_at'], isNull);
    final snapshot = sqlite3.open(
      root.listSync().singleWhere((f) => f.path.endsWith('.bak')).path,
      mode: OpenMode.readOnly,
    );
    expect(snapshot.select('PRAGMA user_version').single.values.single, 11);
    snapshot.close();
  });

  test('rejects foreign, streaming, older and unmarked targets', () {
    final t = send('第一轮');
    expect(store.canEditTurn(partner, session, t.userId), isTrue);
    expect(store.canEditTurn(other, session, t.userId), isFalse);
    expect(
      () => store.deleteImpact(other, session, t.userId),
      throwsStateError,
    );
    final second = store.newSession(partner);
    expect(
      () => store.deleteImpact(partner, second, t.userId),
      throwsStateError,
    );
    expect(
      () => store.editTurnImpact(partner, session, t.assistantId),
      throwsStateError,
    );
    final old = send('旧记录', ordinary: false);
    expect(store.canEditTurn(partner, session, old.userId), isFalse);
    expect(
      () => store.editTurnImpact(partner, session, t.userId),
      throwsStateError,
    );
    final live = store.beginTurn(partner, session, '还在回答');
    expect(
      () => store.deleteImpact(partner, session, live.assistantId),
      throwsStateError,
    );
    expect(
      () => store.deleteImpact(partner, session, live.userId),
      throwsStateError,
    );
  });
}
