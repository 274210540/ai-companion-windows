import 'dart:io';

import 'package:companion/memory.dart';
import 'package:companion/store.dart';
import 'package:companion/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'batch confirms compatible candidates and reports the old and new values',
    (tester) async {
      final folder = Directory.systemTemp.createTempSync('companion-inbox-');
      final store = Store.open(folder);
      addTearDown(() {
        store.close();
        folder.deleteSync(recursive: true);
      });
      final id = store.savePartner(null, {'name': '阿沐', 'description': '自然。'});
      store.saveMemory(id, null, '基本信息', '称呼', '旧称呼');
      final conflict = store.saveMemory(
        id,
        null,
        '基本信息',
        '称呼',
        '新称呼',
        confirmed: false,
      );
      final compatible = store.saveMemory(
        id,
        null,
        '喜好／雷点',
        '',
        '喜欢茉莉花茶',
        confirmed: false,
      );
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: companionTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => MemoryPage(store, store.partner(id)!),
                ),
                child: const Text('打开记忆'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开记忆'));
      await tester.pumpAndSettle();
      expect(store.availableMemories(id).map((row) => row['body']), ['旧称呼']);
      await tester.tap(find.text('多选审核'));
      await tester.pumpAndSettle();
      expect(find.byType(Checkbox), findsNWidgets(2));
      await tester.tap(find.byType(Checkbox).first);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, '已确认'));
      await tester.pumpAndSettle();
      expect(find.text('退出多选'), findsNothing);
      expect(find.text('确认所选 1'), findsNothing);
      await tester.tap(find.text('多选审核'));
      await tester.pumpAndSettle();
      expect(find.text('确认所选 0'), findsOneWidget);
      for (var index = 0; index < 2; index++) {
        await tester.tap(find.byType(Checkbox).at(index));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('确认所选 2'));
      await tester.pumpAndSettle();
      expect(find.text('批量审核结果'), findsOneWidget);
      expect(find.text('原值 · 旧称呼'), findsOneWidget);
      expect(find.text('候选 · 新称呼'), findsOneWidget);
      expect(
        store.availableMemories(id).map((row) => row['body']),
        unorderedEquals(['旧称呼', '喜欢茉莉花茶']),
      );
      expect(
        store.memories(id).singleWhere((row) => row['id'] == conflict)['state'],
        'pending',
      );
      expect(
        store
            .memories(id)
            .singleWhere((row) => row['id'] == compatible)['state'],
        'confirmed',
      );
      await tester.tap(find.text('审阅此条'));
      await tester.pumpAndSettle();
      expect(find.text('确认并保存'), findsOneWidget);
    },
  );
}
