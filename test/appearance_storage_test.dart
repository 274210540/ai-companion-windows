import 'dart:io';

import 'package:companion/contracts/m1_chat_contract.dart';
import 'package:companion/data_root.dart';
import 'package:companion/main.dart';
import 'package:companion/store.dart';
import 'package:companion/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory support;
  late DataRoot root;
  late Store store;
  setUp(() {
    support = Directory.systemTemp.createTempSync('appearance-');
    root = DataRoot.installed(support);
    store = Store.openRoot(root);
  });
  tearDown(() {
    store.close();
    support.deleteSync(recursive: true);
  });
  test('legacy layout and settings survive reopening and scoped reset', () {
    expect(
      root.dbFile.path,
      p.join(support.path, 'companion', 'companion.sqlite3'),
    );
    expect(root.dbFile.existsSync(), isTrue);
    expect(
      root.instanceLockFile.path,
      p.join(store.directory.path, 'instance.lock'),
    );
    expect(
      store.avatarFile('file.png').path,
      p.join(store.directory.path, 'avatars', 'file.png'),
    );
    expect(root.secretKey('old'), 'old');
    expect(
      DataRoot(root.rootDir, secretNamespace: 'p/').secretKey('old'),
      'p/old',
    );
    store.setPreference('privacy_mode', true);
    const custom = AppearancePrefs(
      bubbleOpacityPercent: 83,
      fontScalePercent: 120,
      roleplayItalic: false,
    );
    store.saveAppearance(custom);
    store.close();
    store = Store.open(root.rootDir);
    expect(store.loadAppearance(), custom);
    expect(store.supportsNativeCaptionTint, isFalse);
    store.resetAppearance();
    expect(store.preference('privacy_mode'), isTrue);
    expect(store.loadAppearance(), AppearancePrefs.defaults);
    store.saveAppearance(
      const AppearancePrefs(bubbleOpacityPercent: 100, fontScalePercent: 999),
    );
    expect(store.loadAppearance().bubbleOpacityPercent, 95);
    expect(store.loadAppearance().fontScalePercent, 100);
  });

  testWidgets('Bloom narrow chat with 120% text and plain role actions', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(920, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    store.saveAppearance(
      const AppearancePrefs(fontScalePercent: 120, roleplayItalic: false),
    );
    final a = store.savePartner(null, {'name': '星遥', 'description': '朋友'});
    final session = store.newSession(a);
    final t = store.beginTurn(a, session, '你好');
    store.finish(a, t, '（抬头看看星空）一起散步吧。', 'complete');
    final controller = ThemeController(
      initialPalette: AppPaletteId.daylightBloom,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      CompanionApp(store: store, themeController: controller),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('星遥'));
    await tester.pumpAndSettle();
    for (final palette in AppPaletteId.values) {
      controller.selectPalette(palette);
      await tester.pumpAndSettle();
      final message = find.byWidgetPredicate(
        (w) =>
            w is SelectableText &&
            w.textSpan?.toPlainText().startsWith('（抬头') == true,
      );
      final span = tester.widget<SelectableText>(message).textSpan!;
      expect(span.children!.first.style?.fontStyle, isNot(FontStyle.italic));
      final normal = bodyStyle(tester.element(message)).fontSize!;
      expect(span.style!.fontSize, closeTo(normal * 1.2, 0.01));
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
