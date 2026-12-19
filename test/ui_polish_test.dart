import 'dart:io';

import 'package:companion/chat.dart';
import 'package:companion/composer.dart';
import 'package:companion/main.dart';
import 'package:companion/memory_graph.dart';
import 'package:companion/permissions.dart';
import 'package:companion/sky_motion.dart';
import 'package:companion/store.dart';
import 'package:companion/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _SilentClient implements ChatClient {
  @override
  Stream<String> stream({
    required String base,
    required String model,
    required String secret,
    required List<PromptMessage> messages,
    void Function()? onAccepted,
  }) => const Stream.empty();
}

void main() {
  testWidgets(
    'welcome shows time greeting, privacy toggle masks previews and session titles',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final dir = Directory.systemTemp.createTempSync('ui-polish-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = Store.open(dir);
      addTearDown(store.close);

      final partner = store.savePartner(null, {'name': '星遥', 'description': '温和陪伴'});
      final session = store.newSession(partner);
      final turn = store.beginTurn(partner, session, '今天晚上吃火锅');
      store.finish(partner, turn, '听起来很暖和。', 'complete');
      final preview = store.partners().single['recent_text'] as String;
      expect(preview, isNotEmpty);

      await tester.pumpWidget(
        CompanionApp(store: store, client: _SilentClient()),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('继续和星遥聊天'), findsOneWidget);
      expect(find.text(preview), findsWidgets);

      await tester.tap(find.byTooltip('开启隐私模式'));
      await tester.pumpAndSettle();

      expect(find.text('已隐藏对话预览'), findsWidgets);
      expect(find.text(preview), findsNothing);
      expect(find.byTooltip('关闭隐私模式'), findsOneWidget);

      await tester.tap(find.byTooltip('关闭隐私模式'));
      await tester.pumpAndSettle();
      expect(find.text(preview), findsWidgets);
    },
  );

  testWidgets(
    'MemoryGraph newlyAddedIds pulses once and stays safe in reduced motion',
    (tester) async {
      const mem = <Record>[
        {'id': 11, 'type': '基本信息', 'label': '昵称', 'body': '叫我阿星'},
      ];
      for (final reduced in [false, true]) {
        await tester.pumpWidget(
          SkyMotion(
            child: MaterialApp(
              home: MediaQuery(
                data: MediaQueryData(disableAnimations: reduced),
                child: Scaffold(
                  body: SizedBox(
                    width: 720,
                    height: 440,
                    child: MemoryGraph(
                      partnerName: '星遥',
                      memories: mem,
                      newlyAddedIds: const {11},
                      onOpen: (_) {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump(const Duration(milliseconds: 1100));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );

  testWidgets(
    'GlassAccordion stays collapsed by default and expands without mutating settings',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('accordion-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = Store.open(dir);
      addTearDown(store.close);
      final beforeEnabled = store.tools.enabled;

      await tester.pumpWidget(
        MaterialApp(
          theme: companionTheme(),
          home: Scaffold(
            body: SingleChildScrollView(child: AccessPanel(store)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('高级权限设置'), findsOneWidget);
      expect(find.text('文件访问'), findsNothing);

      await tester.tap(find.text('高级权限设置'));
      await tester.pumpAndSettle();

      expect(find.text('文件访问'), findsOneWidget);
      expect(store.tools.enabled, beforeEnabled);
    },
  );

  test(
    'resolveSelectedQuoteSource maps cross-Markdown & roleplay selections without silent full-message fallback',
    () {
      final dir = Directory.systemTemp.createTempSync('quote-map-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = Store.open(dir);
      addTearDown(store.close);
      final partner = store.savePartner(null, {
        'name': '星遥',
        'description': '测试伙伴',
      });
      final session = store.newSession(partner);

      void assertValidStoreQuote(String raw, String excerpt) {
        final turn = store.beginTurn(partner, session, '问题');
        store.finish(partner, turn, raw, 'complete');
        expect(() => store.quote(session, turn.assistantId, excerpt), returnsNormally);
        expect(store.draftQuote(session)?['excerpt'], excerpt);
        store.quote(session, null);
      }

      // 1. Plain text partial selection
      const plain = '今天晚上的星星很亮';
      final parsedPlain = parseMessageContent(plain);
      final plainQuote = resolveSelectedQuoteSource(
        plain,
        parsedPlain,
        const TextSelection(baseOffset: 5, extentOffset: 7),
        renderedText: parsedPlain.renderedText,
      );
      expect(plainQuote, '星星');
      assertValidStoreQuote(plain, plainQuote!);

      // 2. Roleplay parentheses partial & cross-boundary selection
      const rp = '（把灯芯挑亮了些）这夜风很轻';
      final parsedRp = parseMessageContent(rp);
      expect(parsedRp.renderedText, rp);
      final rpQuote = resolveSelectedQuoteSource(
        rp,
        parsedRp,
        const TextSelection(baseOffset: 4, extentOffset: 11),
        renderedText: parsedRp.renderedText,
      );
      expect(rpQuote, '挑亮了些）这夜');
      assertValidStoreQuote(rp, rpQuote!);

      // 3. Cross-bold selections (forward, reversed, full inline wrapper)
      const bold = '请看**重点内容**说明';
      final parsedBold = parseMessageContent(bold);
      expect(parsedBold.renderedText, '请看重点内容说明');

      final insideBold = resolveSelectedQuoteSource(
        bold,
        parsedBold,
        const TextSelection(baseOffset: 2, extentOffset: 4),
        renderedText: parsedBold.renderedText,
      );
      expect(insideBold, '重点');
      assertValidStoreQuote(bold, insideBold!);

      final crossBoldPartial = resolveSelectedQuoteSource(
        bold,
        parsedBold,
        const TextSelection(baseOffset: 1, extentOffset: 5),
        renderedText: parsedBold.renderedText,
      );
      expect(crossBoldPartial, '看**重点内');
      expect(crossBoldPartial!.contains('请'), isFalse);
      expect(crossBoldPartial.contains('说明'), isFalse);
      assertValidStoreQuote(bold, crossBoldPartial);

      final crossBoldReversed = resolveSelectedQuoteSource(
        bold,
        parsedBold,
        const TextSelection(baseOffset: 7, extentOffset: 1),
        renderedText: parsedBold.renderedText,
      );
      expect(crossBoldReversed, '看**重点内容**说');
      assertValidStoreQuote(bold, crossBoldReversed!);

      final boldIntoPlain = resolveSelectedQuoteSource(
        bold,
        parsedBold,
        const TextSelection(baseOffset: 2, extentOffset: 7),
        renderedText: parsedBold.renderedText,
      );
      expect(boldIntoPlain, '**重点内容**说');
      assertValidStoreQuote(bold, boldIntoPlain!);

      // 4. Cross inline-code + italic selection
      const mixed = '先运行`flutter test`再看*结果*即可';
      final parsedMixed = parseMessageContent(mixed);
      expect(parsedMixed.renderedText, '先运行flutter test再看结果即可');
      final mixedQuote = resolveSelectedQuoteSource(
        mixed,
        parsedMixed,
        const TextSelection(baseOffset: 1, extentOffset: 19),
        renderedText: parsedMixed.renderedText,
      );
      expect(mixedQuote, '运行`flutter test`再看*结果*');
      expect(mixedQuote!.contains('先'), isFalse);
      expect(mixedQuote.contains('即可'), isFalse);
      assertValidStoreQuote(mixed, mixedQuote);

      // 5. Heading + fenced code block cross selection
      const block = '## 标题\n示例：\n```dart\nfinal x = 1;\n```\n尾注';
      final parsedBlock = parseMessageContent(block);
      final codeIdx = parsedBlock.renderedText.indexOf('final x');
      final blockQuote = resolveSelectedQuoteSource(
        block,
        parsedBlock,
        TextSelection(baseOffset: codeIdx, extentOffset: codeIdx + 12),
        renderedText: parsedBlock.renderedText,
      );
      expect(blockQuote, 'final x = 1;');
      assertValidStoreQuote(block, blockQuote!);

      // 6. Unmappable / collapsed / whitespace / out-of-sync selections MUST return null
      expect(
        resolveSelectedQuoteSource(
          bold,
          parsedBold,
          const TextSelection.collapsed(offset: 2),
          renderedText: parsedBold.renderedText,
        ),
        isNull,
      );
      expect(
        resolveSelectedQuoteSource(
          '前   后',
          parseMessageContent('前   后'),
          const TextSelection(baseOffset: 1, extentOffset: 4),
          renderedText: '前   后',
        ),
        isNull,
      );
      expect(
        resolveSelectedQuoteSource(
          bold,
          parsedBold,
          const TextSelection(baseOffset: 0, extentOffset: 999),
          renderedText: parsedBold.renderedText,
        ),
        isNull,
      );
      expect(
        resolveSelectedQuoteSource(
          bold,
          parsedBold,
          const TextSelection(baseOffset: 1, extentOffset: 5),
          renderedText: '已变更的文本',
        ),
        isNull,
      );
    },
  );

  testWidgets(
    'messageContent context menu quotes exact cross-Markdown selection and never silently quotes whole message',
    (tester) async {
      const raw = '前缀**加粗文字**后缀';
      String? quoted;

      await tester.pumpWidget(
        MaterialApp(
          theme: companionTheme(),
          home: Scaffold(
            body: Center(
              child: messageContent(raw, onQuote: (value) => quoted = value),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final editable = tester.state<EditableTextState>(
        find.byType(EditableText),
      );

      // 1. Cross-bold selection: rendered is "前缀加粗文字后缀", select [1, 6) -> "缀加粗文字"
      editable.userUpdateTextEditingValue(
        editable.textEditingValue.copyWith(
          selection: const TextSelection(baseOffset: 1, extentOffset: 6),
        ),
        SelectionChangedCause.drag,
      );
      editable.showToolbar();
      await tester.pumpAndSettle();

      expect(find.text('引用选中内容'), findsOneWidget);
      expect(find.text('引用整条消息'), findsNothing);

      await tester.tap(find.text('引用选中内容'));
      await tester.pumpAndSettle();

      expect(quoted, '缀**加粗文字**');
      expect(quoted!.contains('前'), isFalse);
      expect(quoted!.contains('后缀'), isFalse);

      // 2. Collapsed selection explicitly labels whole-message quote
      quoted = null;
      editable.userUpdateTextEditingValue(
        editable.textEditingValue.copyWith(
          selection: const TextSelection.collapsed(offset: 0),
        ),
        SelectionChangedCause.tap,
      );
      editable.showToolbar();
      await tester.pumpAndSettle();

      expect(find.text('引用选中内容'), findsNothing);
      expect(find.text('引用整条消息'), findsOneWidget);

      await tester.tap(find.text('引用整条消息'));
      await tester.pumpAndSettle();

      expect(quoted, raw);
    },
  );

  testWidgets(
    'Bloom 5-palette system switches live between light/dark modes, persists across restart, and stays overflow-free',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final dir = Directory.systemTemp.createTempSync('bloom-theme-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = Store.open(dir);
      addTearDown(store.close);

      final partner = store.savePartner(null, {'name': '芙宁娜', 'description': '灵动活泼'});
      final session = store.newSession(partner);
      final turn = store.beginTurn(partner, session, '换个明亮的配色看看');
      store.finish(partner, turn, '（转了个圈）晨光素白和樱雾琉璃都很清爽哦。', 'complete');

      final ctrl = ThemeController(storageDirectory: dir);
      addTearDown(ctrl.dispose);
      expect(ctrl.paletteId, AppPaletteId.starlight);

      await tester.pumpWidget(
        CompanionApp(
          store: store,
          client: _SilentClient(),
          themeController: ctrl,
        ),
      );
      await tester.pumpAndSettle();

      for (final pal in CompanionPalette.all) {
        ctrl.selectPalette(pal.id);
        await tester.pumpAndSettle();
        expect(ctrl.palette.id, pal.id);
        expect(tester.takeException(), isNull);
      }

      // Switch to Daylight Bloom and verify persistence across restart
      ctrl.selectPalette(AppPaletteId.daylightBloom);
      await tester.pumpAndSettle();
      final reloaded = ThemeController(storageDirectory: dir);
      addTearDown(reloaded.dispose);
      expect(reloaded.paletteId, AppPaletteId.daylightBloom);
      expect(reloaded.showStarfield, isTrue);

      // Open System Settings -> 05 主题与色调 and verify zero overflow in Light mode
      await tester.tap(find.text('系统设置').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('主题与色调'));
      await tester.pumpAndSettle();
      expect(find.text('选择你喜爱的光影与界面色调'), findsOneWidget);
      expect(find.text('樱雾琉璃'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
