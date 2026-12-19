import 'package:companion/appearance_panel.dart';
import 'package:companion/contracts/m1_chat_contract.dart';
import 'package:companion/impact_dialog.dart';
import 'package:companion/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _FakeAppearanceRepository implements M1AppearanceRepository {
  _FakeAppearanceRepository({
    this.supportsNativeCaptionTint = false,
    AppearancePrefs initial = AppearancePrefs.defaults,
  }) : _current = initial;

  @override
  final bool supportsNativeCaptionTint;

  AppearancePrefs _current;
  int saveCount = 0;

  @override
  AppearancePrefs loadAppearance() => _current;

  @override
  void saveAppearance(AppearancePrefs prefs) {
    _current = prefs;
    saveCount++;
  }

  @override
  AppearancePrefs resetAppearance() {
    _current = AppearancePrefs.defaults;
    return _current;
  }
}

void main() {
  testWidgets(
    'showMessageImpactDialog requires explicit plan choice (no default keep) and returns null on cancel',
    (tester) async {
      tester.view.physicalSize = const Size(920, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      const impact = MessageImpact(
        kind: MessageImpactKind.editTurn,
        baseline: MessageImpactBaseline(
          targetMessageId: 10,
          targetBodySignature: 'sig-u',
          pairedAssistantId: 11,
          pairedAssistantBodySignature: 'sig-a',
          pairedAssistantSelectedVersion: 1,
          linkedPlanIds: [42],
        ),
        quotedByHistoryCount: 1,
        referencedByDraft: true,
        referencedByOutboxCount: 1,
        sharedCopies: [
          ImpactSharedCopy(sharedId: 7, label: '日程', body: '周五提交周报'),
        ],
        linkedPlans: [
          ImpactPlanItem(
            ruleId: 42,
            kind: 'remind',
            body: '周五提醒交周报',
            dueLabel: '周五 18:00',
          ),
        ],
      );

      MessageActionConfirmation? result;
      var completed = false;

      await tester.pumpWidget(
        MaterialApp(
          theme: companionTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () async {
                    result = await showMessageImpactDialog(
                      context,
                      impact: impact,
                      initialUserBody: '周五提醒我交周报',
                    );
                    completed = true;
                  },
                  child: const Text('打开编辑预览'),
                ),
              ),
            ),
          ),
        ),
      );

      // 1. Open dialog, modify text, confirm button MUST stay disabled until explicit plan choice
      await tester.tap(find.text('打开编辑预览'));
      await tester.pumpAndSettle();

      expect(find.textContaining('共享总记忆副本独立保留'), findsOneWidget);
      expect(find.textContaining('草稿正文完整保留'), findsOneWidget);
      expect(find.textContaining('系统不会静默改期'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '周六提醒我交周报');
      await tester.pumpAndSettle();

      final confirmBtnBefore = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '确认并重新生成'),
      );
      expect(confirmBtnBefore.onPressed, isNull);

      // 2. Cancelling MUST return null
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(completed, isTrue);
      expect(result, isNull);

      // 3. Re-open, edit text, explicitly pick PlanResolution.cancel -> enables submit
      completed = false;
      await tester.tap(find.text('打开编辑预览'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '周六提醒我交周报');
      await tester.ensureVisible(find.text('取消关联计划'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消关联计划'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('确认并重新生成'));
      await tester.pumpAndSettle();
      expect(completed, isTrue);
      expect(result, isNotNull);
      expect(result!.linkedPlanAction, PlanResolution.cancel);
      expect(result!.editedUserBody, '周六提醒我交周报');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'AppearancePanel hides native caption switch when unsupported and persists/resets prefs cleanly at 150%',
    (tester) async {
      tester.view.physicalSize = const Size(920, 640);
      tester.view.devicePixelRatio = 1.5;
      addTearDown(tester.view.reset);

      final repoUnsupported = _FakeAppearanceRepository(
        supportsNativeCaptionTint: false,
      );
      AppearancePrefs? latest;

      await tester.pumpWidget(
        MaterialApp(
          theme: companionTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: AppearancePanel(
                repository: repoUnsupported,
                onChanged: (p) => latest = p,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Unsupported OS must NOT show an empty/placeholder native caption switch
      expect(find.text('深空原生标题栏着色'), findsNothing);
      expect(find.text('气泡通透度'), findsOneWidget);
      expect(find.text('括号角色动作斜体排版'), findsOneWidget);

      await tester.tap(find.text('120%'));
      await tester.pumpAndSettle();
      expect(latest?.fontScalePercent, 120);
      expect(repoUnsupported.loadAppearance().fontScalePercent, 120);

      await tester.tap(find.text('恢复默认外观'));
      await tester.pumpAndSettle();
      expect(latest, AppearancePrefs.defaults);
      expect(repoUnsupported.loadAppearance(), AppearancePrefs.defaults);
      expect(tester.takeException(), isNull);

      // Supported OS DOES show native caption switch
      final repoSupported = _FakeAppearanceRepository(
        supportsNativeCaptionTint: true,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: companionTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: AppearancePanel(repository: repoSupported),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('深空原生标题栏着色'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'showMessageImpactDialog supports single-message delete, stale notice banner, and clean zero-impact confirm',
    (tester) async {
      const impact = MessageImpact(
        kind: MessageImpactKind.deleteMessage,
        baseline: MessageImpactBaseline(
          targetMessageId: 21,
          targetBodySignature: 'sig-21',
        ),
        quotedByHistoryCount: 0,
        referencedByDraft: false,
        referencedByOutboxCount: 0,
      );

      MessageActionConfirmation? confirmed;
      await tester.pumpWidget(
        MaterialApp(
          theme: companionTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () async {
                    confirmed = await showMessageImpactDialog(
                      context,
                      impact: impact,
                      staleNotice: '检测到消息刚被更新，已自动刷新最新影响预览。',
                    );
                  },
                  child: const Text('打开删除预览'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开删除预览'));
      await tester.pumpAndSettle();

      expect(find.textContaining('内容已变化，请重新确认'), findsOneWidget);
      expect(find.textContaining('无关联引用或计划受影响'), findsOneWidget);

      await tester.tap(find.text('确认删除'));
      await tester.pumpAndSettle();

      expect(confirmed, isNotNull);
      expect(confirmed!.linkedPlanAction, isNull);
      expect(confirmed!.editedUserBody, isNull);
      expect(tester.takeException(), isNull);
    },
  );
}
