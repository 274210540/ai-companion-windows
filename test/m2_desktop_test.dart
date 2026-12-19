import 'dart:io';

import 'package:companion/account_pill.dart';
import 'package:companion/data_root.dart';
import 'package:companion/main.dart';
import 'package:companion/profiles.dart';
import 'package:companion/profile_host.dart';
import 'package:companion/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

void main() {
  testWidgets(
    'Astralis shows a non-destructive import preview and routes account controls',
    (tester) async {
      tester.view.physicalSize = const Size(920, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final temp = Directory.systemTemp.createTempSync('desktop-profiles-');
      final legacy = DataRoot.installed(temp);
      final old = Store.openRoot(legacy);
      old.savePartner(null, {'name': '星遥', 'description': '朋友'});
      old.close();
      final before = legacy.dbFile.readAsBytesSync();
      final manager = ProfileManager(
        DataRoot(Directory(p.join(temp.path, 'new'))),
        legacy: legacy,
      );
      await manager.initialize();
      addTearDown(() {
        manager.dispose();
        temp.deleteSync(recursive: true);
      });
      await tester.pumpWidget(
        ProfileHost(
          manager: manager,
          builder: (s) => CompanionApp(store: s),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('确认无损迁移为新账户'), findsOneWidget);
      expect(manager.listProfiles(), hasLength(1));
      expect(legacy.dbFile.readAsBytesSync(), before);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(ProfileAccountPill));
      await tester.pumpAndSettle();
      await tester.tap(find.text('备份与迁移'));
      await tester.pumpAndSettle();
      expect(find.text('选择位置并导出备份'), findsOneWidget);
      expect(find.text('合并到当前账户'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
