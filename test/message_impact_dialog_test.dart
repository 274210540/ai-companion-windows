import 'dart:io';

import 'package:companion/impact_dialog.dart';
import 'package:companion/store.dart';
import 'package:companion/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'a real linked reminder requires a choice and cancel preserves the draft',
    (tester) async {
      final folder = Directory.systemTemp.createTempSync('impact-dialog-');
      final store = Store.open(folder);
      addTearDown(() {
        store.close();
        folder.deleteSync(recursive: true);
      });
      final partner = store.savePartner(null, {
        'name': '星遥',
        'description': '朋友',
      });
      final session = store.newSession(partner);
      final t = store.beginTurn(partner, session, '周五打球');
      store.finish(partner, t, '好呀', 'complete');
      store.quote(session, t.userId);
      store.saveDraft(session, '要带什么？');
      final id = store.schedule(
        partner,
        session,
        'remind',
        '去球场',
        DateTime(2035, 5, 4, 12),
        source: t.userId,
      );
      await tester.pumpWidget(
        MaterialApp(theme: companionTheme(), home: const Scaffold()),
      );
      final result = showMessageImpactDialog(
        tester.element(find.byType(Scaffold)),
        impact: store.deleteImpact(partner, session, t.userId),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('去球场'), findsOneWidget);
      expect(find.text('引用影响'), findsOneWidget);
      final confirm = find.widgetWithText(FilledButton, '确认删除');
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
      await tester.tap(find.text('取消关联计划'));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(await result, isNull);
      expect(store.rules.single['id'], id);
      expect(store.draft(session), '要带什么？');
      expect(store.draftQuote(session)?['id'], t.userId);
    },
  );
}
