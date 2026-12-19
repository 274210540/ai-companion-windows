import 'dart:convert';
import 'dart:io';

import 'package:companion/chat.dart';
import 'package:companion/contracts/m3_workshop_contract.dart';
import 'package:companion/rp_card_codec.dart';
import 'package:companion/rp_worldbook.dart';
import 'package:companion/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('rp_workshop_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('RpCardCodec imports V1/V2/V3 JSON & PNG with lossless extensions & book', () {
    final v1 = RpCardCodec.parseJsonString(
      jsonEncode({
        'name': '林晚',
        'description': '古书修复师',
        'personality': '温柔安静',
        'scenario': '雨夜图书馆',
        'first_mes': '窗外又开始下雨了。',
        'mes_example': '<START>\n{{user}}: 你好',
        'custom_v1_ext': 'keep-me',
      }),
    );
    expect(v1.specVersion, 'v1');
    expect(v1.name, '林晚');
    expect(v1.rawExtensions['custom_v1_ext'], 'keep-me');

    final v3 = ImportedRpCard(
      name: '星轨守望者',
      specVersion: 'v3',
      description: '守望星海的旅人',
      personality: '冷静敏锐',
      scenario: '星港观测站',
      firstMes: '你听见信号了吗？',
      tags: const ['sci-fi', 'mystery'],
      rawExtensions: const {
        'extensions': {'author_tool': {'level': 7}},
        'unknown_future_field': 'preserve-verbatim',
      },
      characterBook: const ImportedWorldbook(
        name: '星港设定集',
        scanDepth: 4,
        tokenBudget: 800,
        entries: [
          ImportedWorldbookEntry(
            title: '观测站规则',
            keys: [],
            secondaryKeys: [],
            content: '观测站禁止明火。',
            constant: true,
          ),
          ImportedWorldbookEntry(
            title: '星轨密钥',
            keys: ['星轨', 'key'],
            secondaryKeys: ['观测站'],
            content: '密钥藏在北翼钟楼。',
          ),
        ],
      ),
    );

    final pngBytes = RpCardCodec.exportToPng(RpCardCodec.buildMinimalPng(), v3);
    final reimported = RpCardCodec.parsePngBytes(pngBytes);
    expect(reimported.specVersion, 'v3');
    expect(reimported.name, '星轨守望者');
    expect(reimported.rawExtensions['unknown_future_field'], 'preserve-verbatim');
    expect(
      (reimported.rawExtensions['extensions'] as Map)['author_tool'],
      {'level': 7},
    );
    expect(reimported.characterBook?.entries.length, 2);
  });

  test('Worldbook engine triggers deterministically and logs all 5 reasons', () {
    final entries = [
      const WorldbookEntryRecord(
        id: 1,
        title: '禁用条目',
        keys: ['星港'],
        secondaryKeys: [],
        content: '不应触发',
        enabled: false,
      ),
      const WorldbookEntryRecord(
        id: 2,
        title: '常驻总则',
        keys: [],
        secondaryKeys: [],
        content: '常驻内容A',
        constant: true,
        priority: 100,
      ),
      const WorldbookEntryRecord(
        id: 3,
        title: '主次词命中',
        keys: ['钥匙', '星门'],
        secondaryKeys: ['北塔'],
        content: '星门钥匙在北塔三层。',
        priority: 90,
      ),
      const WorldbookEntryRecord(
        id: 4,
        title: '缺次关键词',
        keys: ['钥匙'],
        secondaryKeys: ['地窖'],
        content: '地窖里的秘钥',
        priority: 80,
      ),
      WorldbookEntryRecord(
        id: 5,
        title: '超预算条目',
        keys: ['钥匙'],
        secondaryKeys: const [],
        content: '长' * 600,
        priority: 50,
      ),
    ];

    final eval = evaluateWorldbook(
      entries: entries,
      currentInput: '我们在北塔找到了钥匙',
      recentMessages: const [],
      scanDepth: 4,
      tokenBudget: 120,
    );

    expect(eval.selected.map((e) => e.id).toList(), [2, 3]);
    final byId = {for (final t in eval.trace) t.entryId: t};
    expect(byId[1]!.reason, 'disabled');
    expect(byId[2]!.reason, 'constant');
    expect(byId[3]!.reason, 'keyword_matched');
    expect(byId[4]!.reason, 'keyword_not_matched');
    expect(byId[5]!.reason, 'budget_exceeded');
  });

  test('Deletion guard blocks follow_global assets and DB enforces allow_tools = 0', () async {
    final store = Store.open(tempDir);
    try {
      final cardPath = p.join(tempDir.path, 'hero.json');
      File(cardPath).writeAsStringSync(
        jsonEncode({
          'spec': 'chara_card_v2',
          'spec_version': '2.0',
          'data': {
            'name': '艾琳',
            'description': '旅店老板娘',
            'first_mes': '欢迎光临。',
          },
        }),
      );
      final ws = RpStoreWorkshop(store);
      final imported = await ws.importCharacterCard(cardPath);
      final sid = await ws.startScriptSession(characterId: imported.id);

      // DB-level CHECK(allow_tools = 0) cannot be violated directly.
      final rawDb = sqlite3.open(store.dataRoot.dbFile.path);
      try {
        expect(
          () => rawDb.execute(
            'UPDATE session_rp_bindings SET allow_tools = 1 WHERE session_id = ?',
            [sid],
          ),
          throwsA(isA<SqliteException>()),
        );
      } finally {
        rawDb.close();
      }

      // Pinned binding allows switching to follow_global, which blocks delete.
      final stage = RpSessionStageController(store: store, sessionId: sid);
      await stage.setPinMode(RpPinMode.followGlobal);
      expect(
        () => ws.deleteAsset(RpAssetKind.character, imported.id),
        throwsStateError,
      );

      // Reverting to pinned unblocks global library cleanup.
      await stage.setPinMode(RpPinMode.pinned);
      await ws.deleteAsset(RpAssetKind.character, imported.id);
      expect(ws.listAssets(RpAssetKind.character), isEmpty);
    } finally {
      store.close();
    }
  });

  test('Bidirectional isolation: RP turns never write reality memories & inspector redacts secrets', () {
    final store = Store.open(tempDir);
    try {
      final pid = store.savePartner(null, {'name': '现实伙伴', 'description': '日常陪伴'});
      final charId = store.saveRpCharacter(
        const ImportedRpCard(
          name: '赛博侦探',
          specVersion: 'v2',
          description: '持有密钥 sk-supersecret1234567890 的角色背景',
          systemPrompt: 'Authorization: Bearer my-real-bearer-token-9999',
        ),
      );
      final presetId = store.saveRpPreset(
        name: '创意预设',
        params: {
          'temperature': 0.8,
          'top_p': 0.9,
          'top_k': 40,
          'min_p': 0.05,
        },
      );
      final rpSid = store.startRpSession(
        characterId: charId,
        presetId: presetId,
        partnerId: pid,
      );

      final turn = store.beginTurn(pid, rpSid, '记住：我最喜欢在火星喝岩浆咖啡');
      store.finish(pid, turn, '收到！火星咖啡真特别。', 'complete');
      store.learn(pid, turn);
      expect(store.memories(pid, confirmed: false), isEmpty);

      // Storage-level RP isolation blocks explicit memory, reminder & candidate confirmation
      expect(
        () => store.writeMemoryTurn(pid, rpSid, '记住：剧内台词'),
        throwsStateError,
      );
      expect(
        () => store.createFromChat(pid, rpSid, '明天9点提醒我开会', DateTime.now()),
        throwsStateError,
      );
      expect(
        () => store.candidate(pid, rpSid, turn.assistantId),
        throwsStateError,
      );

      // Shared memory helper respects both memory_isolated (default 1) and inject_enabled
      store.saveSharedMemory(null, '基本信息', '偏好', '全局共享测试偏好');
      expect(store.sharedMemoriesForPartner(pid), isEmpty);
      store.setMemoryIsolation(pid, false);
      expect(store.sharedMemoriesForPartner(pid), isNotEmpty);
      store.setSharedInjection(false);
      expect(store.sharedMemoriesForPartner(pid), isEmpty);
      store.setSharedInjection(true);
      store.setMemoryIsolation(pid, true);
      expect(store.sharedMemoriesForPartner(pid), isEmpty);
      store.setMemoryIsolation(pid, false);

      // Unrelated worldbooks are NOT auto-bound when starting a script session
      final unrelatedWb = store.saveRpWorldbook(name: '无关设定集');
      expect(unrelatedWb, greaterThan(0));
      final explicitSid = store.startRpSession(
        characterId: charId,
        partnerId: pid,
      );
      expect(store.rpBinding(explicitSid)?['worldbook_id'], isNull);

      final ctx = store.resolveRpContext(rpSid);
      final built = assembleRpPrompt(
        character: ctx.character,
        worldbookEntries: ctx.entries,
        preset: ctx.preset,
        input: '继续调查',
        history: const [],
        storySummaries: const [
          {'summary': '前情：侦探在旧港发现 sk-summarysecret123456 线索'},
        ],
        window: 4096,
      );
      expect(built.safeParams, {'temperature': 0.8, 'top_p': 0.9});
      expect(built.inspect.degradedParams, containsAll(['top_k', 'min_p']));
      final serialized = built.inspect.segments.map((s) => s.preview).join('\n');
      expect(serialized, isNot(contains('sk-supersecret1234567890')));
      expect(serialized, isNot(contains('my-real-bearer-token-9999')));
      expect(serialized, isNot(contains('sk-summarysecret123456')));
      expect(serialized, contains('[REDACTED]'));
      expect(
        built.inspect.segments.any((s) => s.label == '前情剧情摘要'),
        isTrue,
      );
    } finally {
      store.close();
    }
  });
}
