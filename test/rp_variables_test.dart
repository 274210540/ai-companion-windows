import 'dart:io';

import 'package:companion/chat.dart';
import 'package:companion/contracts/m3_workshop_contract.dart';
import 'package:companion/reply_text.dart';
import 'package:companion/rp_card_codec.dart';
import 'package:companion/rp_variables.dart';
import 'package:companion/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('rp_vars_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test(
    'All 6 whitelisted ops work, strip tags, clamp bounds, and reject attacks',
    () {
      const schema = [
        RpVarDef(
          name: 'hp',
          type: 'int',
          defaultValue: 80,
          label: '生命值',
          min: 0,
          max: 100,
          hudKind: RpHudMetricKind.bar,
        ),
        RpVarDef(
          name: 'gold',
          type: 'double',
          defaultValue: 10.5,
          min: 0,
          max: 999,
        ),
        RpVarDef(name: 'torch', type: 'bool', defaultValue: false),
        RpVarDef(name: 'mood', type: 'string', defaultValue: '平静'),
        RpVarDef(name: 'bag', type: 'list', defaultValue: ['地图']),
      ];
      final reply = '''
你点燃了火把，发现了金币与钥匙！
<state_patch>
[
  {"op":"inc","key":"hp","value":50},
  {"op":"dec","key":"gold","value":2.5},
  {"op":"toggle","key":"torch"},
  {"op":"set","key":"mood","value":"警觉"},
  {"op":"list_add","key":"bag","value":"银钥匙"},
  {"op":"list_remove","key":"bag","value":"地图"},
  {"op":"exec","key":"hp","value":"rm -rf"},
  {"op":"set","key":"unknown_var","value":123},
  {"op":"set","key":"hp","value":"not-a-number"}
]
</state_patch>
<state_patch><script>alert(1)</script></state_patch>''';

      expect(stripStatePatch(reply), '你点燃了火把，发现了金币与钥匙！');
      expect(ReplyText.history(reply), '你点燃了火把，发现了金币与钥匙！');

      final res = applyStatePatch(
        schema: schema,
        currentState: const {},
        rawReply: reply,
      );
      expect(res.nextState['hp'], 100); // clamped to max
      expect(res.nextState['gold'], 8.0);
      expect(res.nextState['torch'], true);
      expect(res.nextState['mood'], '警觉');
      expect(res.nextState['bag'], ['银钥匙']);
      expect(
        res.rejected,
        containsAll([
          'disallowed_op:exec',
          'unknown_key:unknown_var',
          'type_mismatch:hp',
          'blocked_script_payload',
        ]),
      );

      final metrics = buildHudMetrics(schema, res.nextState);
      expect(metrics.first.kind, RpHudMetricKind.bar);
      expect(metrics.first.ratio, 1.0);
    },
  );

  test('Checkpoint rollback preserves messages & memories; branch forks independently', () {
    final store = Store.open(tempDir);
    try {
      final pid = store.savePartner(null, {
        'name': '主线伙伴',
        'description': '测试',
      });
      store.saveMemory(pid, null, '基本信息', '名字', '阿星', confirmed: true);
      final charId = store.saveRpCharacter(
        const ImportedRpCard(name: '勇者', specVersion: 'v2'),
      );
      store.saveRpVarSchema(
        charId,
        const RpVarDef(
          name: 'trust',
          type: 'int',
          defaultValue: 10,
          label: '信任',
          min: 0,
          max: 100,
          hudKind: RpHudMetricKind.bar,
        ),
      );
      final sid = store.startRpSession(characterId: charId, partnerId: pid);

      final t1 = store.beginTurn(pid, sid, '帮她修好风车');
      store.finish(pid, t1, '她微笑道谢。', 'complete');
      store.applyRpTurnVariables(
        sessionId: sid,
        turnId: 1,
        rawReply: '<state_patch>[{"op":"inc","key":"trust","value":20}]</state_patch>',
      );
      expect(store.rpVarState(sid)['trust'], 30);
      final cp1 = store.rpCheckpoints(sid).first;

      final t2 = store.beginTurn(pid, sid, '不小心打翻茶杯');
      store.finish(pid, t2, '她略显惊讶。', 'complete');
      store.applyRpTurnVariables(
        sessionId: sid,
        turnId: 2,
        rawReply: '<state_patch>[{"op":"dec","key":"trust","value":15}]</state_patch>',
      );
      expect(store.rpVarState(sid)['trust'], 15);

      // Fork branch at turn 1 BEFORE rolling back main.
      final branchId = store.forkRpBranch(
        parentSessionId: sid,
        forkTurnId: 1,
        title: '另一条结局',
      );
      expect(store.rpVarState(branchId)['trust'], 30);
      expect(store.messages(pid, branchId).length, 2);

      // Roll back main storyline variables to cp1 -> messages & memories remain intact!
      store.rollbackRpCheckpoint(sid, cp1.snapshotId);
      expect(store.rpVarState(sid)['trust'], 30);
      expect(store.messages(pid, sid).length, 4);
      expect(store.memories(pid, confirmed: true).length, 1);

      // Branch stays independent from main storyline mutations.
      store.applyRpTurnVariables(
        sessionId: branchId,
        turnId: 2,
        rawReply: '<state_patch>[{"op":"set","key":"trust","value":99}]</state_patch>',
      );
      expect(store.rpVarState(branchId)['trust'], 99);
      expect(store.rpVarState(sid)['trust'], 30);
    } finally {
      store.close();
    }
  });

  test('Schema upgrades v12 to current with pre-backup and passes integrity checks', () {
    final s1 = Store.open(tempDir);
    s1.savePartner(null, {'name': '老伙伴', 'description': '测试升级'});
    s1.close();

    // Downgrade fixture DB to v12 by dropping M3 tables.
    final raw = sqlite3.open(p.join(tempDir.path, 'companion.sqlite3'));
    for (final tbl in [
      'rp_branches',
      'rp_story_summaries',
      'rp_var_snapshots',
      'rp_var_states',
      'rp_var_schemas',
      'session_rp_bindings',
      'rp_personas',
      'rp_presets',
      'rp_worldbook_entries',
      'rp_worldbooks',
      'rp_characters',
    ]) {
      raw.execute('DROP TABLE IF EXISTS $tbl');
    }
    raw.execute('PRAGMA user_version = 12');
    raw.close();

    final s2 = Store.open(tempDir);
    try {
      expect(s2.partners().single['name'], '老伙伴');
      final backupFiles = s2.dataRoot.backupsDir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.contains('companion-v12-'))
          .toList();
      expect(backupFiles, isNotEmpty);
      expect(s2.rpCharacters(), isEmpty);
    } finally {
      s2.close();
    }

    final check = sqlite3.open(p.join(tempDir.path, 'companion.sqlite3'));
    try {
      expect(
        check.select('PRAGMA user_version').single.values.single,
        Store.schemaVersion,
      );
      expect(check.select('PRAGMA integrity_check').single.values.single, 'ok');
      expect(check.select('PRAGMA foreign_key_check'), isEmpty);
    } finally {
      check.close();
    }
  });

  test('Starter schemas seeded, streaming state_patch filtered, reapply prevents double-delta, branch avoids future state & summaries compress', () {
    // Streaming chunk-boundary <state_patch> filter
    final filter = ReplyText();
    final visible = [
      filter.add('欢迎来到'),
      filter.add('星港。<sta'),
      filter.add('te_patch>[{"op":"inc","key":"affection","value":5}]</state_'),
      filter.add('patch> 请跟我来。'),
      filter.finish(),
    ].join();
    expect(visible.trim(), '欢迎来到星港。 请跟我来。');
    expect(visible, isNot(contains('state_patch')));

    final store = Store.open(tempDir);
    try {
      final pid = store.savePartner(null, {
        'name': '剧场伙伴',
        'description': '测试',
      });
      final charId = store.saveRpCharacter(
        const ImportedRpCard(name: '旅行诗人', specVersion: 'v2'),
      );
      final sid = store.startRpSession(characterId: charId, partnerId: pid);
      // Starter variable schema seeded automatically + turn-0 snapshot
      expect(store.rpVarSchemas(charId), isNotEmpty);
      expect(store.rpVarState(sid)['affection'], 50);
      expect(store.rpCheckpoints(sid).last.turnId, 0);

      // Apply turn 1 (+10), then reapply turn 1 (+5) -> must be 55, NOT 65!
      store.applyRpTurnVariables(
        sessionId: sid,
        turnId: 1,
        rawReply: '嗨 <state_patch>[{"op":"inc","key":"affection","value":10}]</state_patch>',
      );
      expect(store.rpVarState(sid)['affection'], 60);
      store.reapplyRpTurnVariables(
        sessionId: sid,
        turnId: 1,
        rawReply: '嗨 <state_patch>[{"op":"inc","key":"affection","value":5}]</state_patch>',
      );
      expect(store.rpVarState(sid)['affection'], 55);

      // Forking before turn 1 must use turn-0 baseline (50), NEVER current state (55)
      final earlyBranch = store.forkRpBranch(
        parentSessionId: sid,
        forkTurnId: 0,
        title: '初始分叉',
      );
      expect(store.rpVarState(earlyBranch)['affection'], 50);

      // Store.messages hides <state_patch> cleanly
      final t1 = store.beginTurn(pid, sid, '你好');
      store.finish(
        pid,
        t1,
        '很高兴见到你。<state_patch>[{"op":"inc","key":"affection","value":2}]</state_patch>',
        'complete',
      );
      final lastMsg = store.messages(pid, sid).last;
      expect(lastMsg['body'], '很高兴见到你。');

      // Generate enough turns to trigger deterministic story summary compression
      for (var i = 0; i < 12; i++) {
        final t = store.beginTurn(pid, sid, '第 $i 次探索');
        store.finish(pid, t, '第 $i 次回应', 'complete');
      }
      store.maybeCompressRpSummary(sid, keepRecentTurns: 6, triggerTurns: 10);
      expect(store.rpStorySummaries(sid), isNotEmpty);

      // Verify assembleRpPrompt injects the 6 MOST RECENT summaries, not the first 6
      final manySummaries = [
        for (var i = 1; i <= 8; i++)
          {'from_turn_id': i, 'to_turn_id': i, 'summary': 'SUM_MARKER_$i'},
      ];
      final built = assembleRpPrompt(
        character: {'name': '测试角色'},
        worldbookEntries: const [],
        scanDepth: 4,
        worldbookBudget: 1000,
        preset: null,
        personaRow: null,
        input: '继续',
        history: const [],
        window: 8192,
        varSchema: const [],
        varState: const {},
        sharedMemories: const [],
        storySummaries: manySummaries,
        allowSharedMemory: false,
      );
      final sys = built.messages.first['content'] ?? '';
      expect(sys, isNot(contains('SUM_MARKER_1')));
      expect(sys, isNot(contains('SUM_MARKER_2')));
      expect(sys, contains('SUM_MARKER_3'));
      expect(sys, contains('SUM_MARKER_8'));

      // P1-4: store.revise() on an RP session atomically updates body AND variable state in one tx
      final prov = store.saveProvider(
        name: 'RPTest',
        kind: 'openai_compatible',
        base: 'https://example.com/v1',
        reference: 'ref_rpt',
        enabled: true,
        models: [
          CatalogModel(
            'm',
            name: 'm',
            enabled: true,
            source: 'manual',
            fetchedAt: DateTime.now().millisecondsSinceEpoch,
          ),
        ],
        checkedAt: DateTime.now().millisecondsSinceEpoch,
      );
      final modelId = store.catalog(prov).first['id'] as int;
      final sid2 = store.startRpSession(characterId: charId, partnerId: pid);
      final tr = store.beginTurn(pid, sid2, '送礼物');
      store.finish(
        pid,
        tr,
        '谢谢你！<state_patch>[{"op":"inc","key":"affection","value":10}]</state_patch>',
        'complete',
        ordinaryModel: modelId,
      );
      final tRow = store.messages(pid, sid2).last;
      final turnId = (tRow['turn_id'] as int?) ?? tr.assistantId;
      store.applyRpTurnVariables(
        sessionId: sid2,
        turnId: turnId,
        rawReply: '谢谢你！<state_patch>[{"op":"inc","key":"affection","value":10}]</state_patch>',
      );
      expect(store.rpVarState(sid2)['affection'], 60);
      store.revise(
        pid,
        tr,
        body: '太开心了！<state_patch>[{"op":"inc","key":"affection","value":3}]</state_patch>',
        model: modelId,
      );
      expect(store.messages(pid, sid2).last['body'], '太开心了！');
      // Atomically replayed against turn-0 baseline (50) + 3 = 53, NOT 70 or 63!
      expect(store.rpVarState(sid2)['affection'], 53);
    } finally {
      store.close();
    }
  });
}
