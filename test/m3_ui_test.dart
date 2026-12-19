import 'package:companion/contracts/m3_workshop_contract.dart';
import 'package:companion/stage_panel.dart';
import 'package:companion/theme.dart';
import 'package:companion/workshop_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _FakeWorkshopRepo implements M3WorkshopRepository {
  final List<RpAssetSummary> _cards = [
    const RpAssetSummary(
      id: 1,
      kind: RpAssetKind.character,
      name: '星海旅人 · 赛琳',
      subtitle: 'SillyTavern V3 · 绑定 1 个进行中剧本',
      specTag: 'CCv3',
      boundSessionCount: 1,
    ),
  ];

  int? lastStartedCardId;

  @override
  List<RpAssetSummary> listAssets(RpAssetKind kind) =>
      kind == RpAssetKind.character ? List.unmodifiable(_cards) : const [];

  @override
  Future<RpAssetSummary> importCharacterCard(String filePath) async {
    const added = RpAssetSummary(
      id: 2,
      kind: RpAssetKind.character,
      name: '白银钟表匠',
      subtitle: '已保留扩展字段',
      specTag: 'V2',
    );
    _cards.add(added);
    return added;
  }

  @override
  Future<void> deleteAsset(RpAssetKind kind, int id) async {
    _cards.removeWhere((e) => e.id == id);
  }

  @override
  Future<int> startScriptSession({
    required int characterId,
    int? worldbookId,
    int? presetId,
    int? personaId,
  }) async {
    lastStartedCardId = characterId;
    return 77;
  }
}

class _FakeStageController implements M3StageController {
  SessionRpBindingSummary _binding = const SessionRpBindingSummary(
    sessionId: 77,
    characterName: '星海旅人 · 赛琳',
    worldbookName: '旧港星图设定集',
    presetName: '细腻叙事',
    personaName: '观测者',
    pinMode: RpPinMode.pinned,
    allowSharedMemory: false,
  );

  int? lastRollbackId;

  @override
  SessionRpBindingSummary binding() => _binding;

  @override
  List<RpHudMetric> hudMetrics() => const [
    RpHudMetric(
      key: 'trust',
      label: '信赖度',
      displayValue: '72 / 100',
      kind: RpHudMetricKind.bar,
      ratio: 0.72,
    ),
    RpHudMetric(
      key: 'mood',
      label: '心境',
      displayValue: '宁静',
      kind: RpHudMetricKind.badge,
    ),
    RpHudMetric(
      key: 'compass',
      label: '黄铜星盘',
      displayValue: '1',
      kind: RpHudMetricKind.item,
    ),
  ];

  @override
  List<RpCheckpointSummary> checkpoints() => [
    RpCheckpointSummary(
      snapshotId: 9,
      turnId: 4,
      label: '进入灯塔前',
      diffSummary: '信赖度 +6，获得「黄铜星盘」',
      createdAt: DateTime(2026, 12, 18),
    ),
  ];

  @override
  RequestInspectSnapshot? latestInspect() => const RequestInspectSnapshot(
    totalEstimatedTokens: 920,
    tokenBudget: 4096,
    segments: [
      PromptSegmentCost(label: '角色卡与系统底稿', tokens: 420, preview: '...'),
      PromptSegmentCost(label: '世界书命中片段', tokens: 180, preview: '...'),
    ],
    worldbookTrace: [
      WorldbookTraceEntry(
        entryId: 1,
        title: '旧港灯塔',
        hit: true,
        reason: 'keyword_matched',
        tokenCost: 180,
      ),
      WorldbookTraceEntry(
        entryId: 2,
        title: '深海传说',
        hit: false,
        reason: 'budget_exceeded',
        tokenCost: 600,
      ),
    ],
  );

  @override
  Future<void> setPinMode(RpPinMode mode) async {
    _binding = SessionRpBindingSummary(
      sessionId: _binding.sessionId,
      characterName: _binding.characterName,
      worldbookName: _binding.worldbookName,
      presetName: _binding.presetName,
      personaName: _binding.personaName,
      pinMode: mode,
      allowSharedMemory: _binding.allowSharedMemory,
    );
  }

  @override
  Future<void> setAllowSharedMemory(bool allow) async {
    _binding = SessionRpBindingSummary(
      sessionId: _binding.sessionId,
      characterName: _binding.characterName,
      worldbookName: _binding.worldbookName,
      presetName: _binding.presetName,
      personaName: _binding.personaName,
      pinMode: _binding.pinMode,
      allowSharedMemory: allow,
    );
  }

  @override
  Future<void> rollbackToCheckpoint(int snapshotId) async {
    lastRollbackId = snapshotId;
  }

  @override
  Future<void> markCheckpoint(String label) async {}
}

void main() {
  testWidgets(
    'RpWorkshopView guards referenced asset deletion, imports card and opens unified chat session',
    (tester) async {
      final repo = _FakeWorkshopRepo();
      int? openedSession;

      await tester.pumpWidget(
        MaterialApp(
          theme: companionTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: RpWorkshopView(
                repository: repo,
                pickCardPath: () async => r'D:\Cards\clockmaker.png',
                onOpenSession: (id) => openedSession = id,
              ),
            ),
          ),
        ),
      );

      // Referenced card cannot be blindly deleted
      await tester.tap(find.byTooltip('删除素材'));
      await tester.pumpAndSettle();
      expect(find.textContaining('仍被 1 个活跃剧本会话引用'), findsOneWidget);

      // Import a new PNG card
      await tester.tap(find.text('导入 PNG / JSON 角色卡'));
      await tester.pumpAndSettle();
      expect(find.text('白银钟表匠'), findsOneWidget);

      // Start script session opens explicit binding dialog (defaults to no worldbook)
      await tester.tap(find.text('开始剧本').first);
      await tester.pumpAndSettle();
      expect(find.text('不绑定世界书'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('开始剧本'),
        ),
      );
      await tester.pumpAndSettle();
      expect(repo.lastStartedCardId, 1);
      expect(openedSession, 77);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'RpStagePanel shows hard tool isolation, native HUD, variable-only rollback & redacted Worldbook trace at 150%',
    (tester) async {
      tester.view.physicalSize = const Size(920, 640);
      tester.view.devicePixelRatio = 1.5;
      addTearDown(tester.view.reset);

      final ctrl = _FakeStageController();
      expect(ctrl.binding().allowTools, isFalse);

      await tester.pumpWidget(
        MaterialApp(
          theme: companionTheme(),
          home: Scaffold(
            body: SizedBox(
              width: 340,
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: RpStagePanel(controller: ctrl),
              ),
            ),
          ),
        ),
      );

      expect(find.textContaining('电脑工具已硬隔离关闭'), findsOneWidget);
      expect(find.text('原生安全 HUD'), findsOneWidget);
      expect(find.text('信赖度'), findsOneWidget);
      expect(find.text('黄铜星盘 ×1'), findsOneWidget);

      // Variable checkpoint rollback tab
      await tester.tap(find.text('变量回滚'));
      await tester.pumpAndSettle();
      expect(find.textContaining('绝不删除历史聊天与现实长期记忆'), findsOneWidget);
      await tester.tap(find.text('回滚变量'));
      await tester.pumpAndSettle();
      expect(ctrl.lastRollbackId, 9);

      // Request Inspector tab with hit & miss Worldbook diagnostics
      await tester.tap(find.text('请求透视'));
      await tester.pumpAndSettle();
      expect(find.textContaining('已自动脱敏 API Key'), findsOneWidget);
      expect(find.textContaining('旧港灯塔 · 关键词命中'), findsOneWidget);
      expect(find.textContaining('深海传说 · 超出 Token 预算'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
