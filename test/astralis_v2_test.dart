import 'dart:io';

import 'package:companion/ambient_fx.dart';
import 'package:companion/context_panel.dart';
import 'package:companion/silky_chibi.dart';
import 'package:companion/store.dart';
import 'package:companion/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  group('Astralis v2 theme, FX, and silky chibi', () {
    test('ThemeController persists wallpaper, FX, pet, and partner chibi', () {
      final dir = Directory.systemTemp.createTempSync('astralis_theme_test_');
      addTearDown(() => dir.deleteSync(recursive: true));

      final ctrl = ThemeController(storageDirectory: dir);
      ctrl.selectWallpaper('snow');
      ctrl.setAutoAnimateWallpaper(false);
      ctrl.setWallpaperFit('contain');
      ctrl.setWallpaperMotion('parallax');
      ctrl.setVeilStrength(0.42);
      ctrl.toggleFx('sakura');
      ctrl.setFxIntensity(1.3);
      ctrl.setShowDeskPet(false);
      ctrl.setPartnerChibi(7, 'ayaka');

      final reloaded = ThemeController(storageDirectory: dir);
      expect(reloaded.wallpaperId, 'snow');
      expect(reloaded.autoAnimateWallpaper, isTrue);
      expect(reloaded.wallpaperFit, 'contain');
      expect(reloaded.wallpaperMotion, 'parallax');
      expect(reloaded.veilStrength, closeTo(0.42, 0.001));
      expect(reloaded.enabledFx, contains('sakura'));
      expect(reloaded.fxIntensity, closeTo(1.3, 0.001));
      expect(reloaded.showDeskPet, isFalse);
      expect(reloaded.partnerChibi(7), 'ayaka');
      ctrl.dispose();
      reloaded.dispose();
    });

    test('Fanart avatars and context whispers match known personas', () {
      expect(
        defaultFanartAvatarAsset('芙宁娜'),
        'assets/avatars/furina_art.jpg',
      );
      expect(
        defaultFanartAvatarAsset('神里绫华'),
        'assets/avatars/ayaka_art.jpg',
      );
      expect(
        defaultFanartAvatarAsset('胡桃'),
        'assets/avatars/hutao_art.jpg',
      );
      expect(defaultFanartAvatarAsset('星遥'), isNull);

      final whisper = buildContextPetWhisper(
        partner: {'id': 1, 'name': '芙宁娜'},
        latestMessage: '今晚好累，想休息一下',
        wallpaperId: 'starfall',
      );
      expect(whisper, isNotEmpty);
    });

    testWidgets('Wallpaper/FX dialog and Character Studio dialog work cleanly', (
      tester,
    ) async {
      final ctrl = ThemeController();
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        ThemeScope(
          controller: ctrl,
          child: MaterialApp(
            theme: companionTheme(ctrl.palette),
            home: Scaffold(
              body: Stack(
                children: [
                  const Positioned.fill(
                    child: AmbientFxLayer(
                      enabledFx: {
                        'meteors',
                        'sparkles',
                        'sakura',
                        'snow',
                        'fireflies',
                        'rain',
                      },
                    ),
                  ),
                  Builder(
                    builder: (context) => Center(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ElevatedButton(
                            onPressed: () =>
                                showWallpaperFxDialog(context, ctrl),
                            child: const Text('open-fx'),
                          ),
                          ElevatedButton(
                            onPressed: () => showCharacterStudioDialog(
                              context,
                              partner: const {'id': 1, 'name': '芙宁娜'},
                              controller: ctrl,
                            ),
                            child: const Text('open-studio'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open-fx'));
      await tester.pumpAndSettle();
      expect(find.text('壁纸画布与内置特效'), findsOneWidget);
      expect(find.text('龙族 · 绘梨衣'), findsOneWidget);
      expect(find.text('窗畔白丝少女'), findsOneWidget);
      expect(find.text('Minecraft 壁炉'), findsOneWidget);
      expect(find.text('神里绫华 · 光影'), findsOneWidget);
      await tester.tap(find.text('龙族 · 绘梨衣'));
      await tester.pumpAndSettle();
      expect(ctrl.wallpaperId, 'dragon');
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('open-studio'));
      await tester.pumpAndSettle();
      expect(find.text('互动姿态'), findsOneWidget);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
    });

    testWidgets('PartnerContext card invokes editPartner when tapped', (
      tester,
    ) async {
      final dir = Directory.systemTemp.createTempSync('astralis_ctx_test_');
      final store = Store.open(dir);
      addTearDown(() {
        store.close();
        dir.deleteSync(recursive: true);
      });
      final pid = store.savePartner(null, const {
        'name': '芙宁娜',
        'description': '灵动活泼的枫丹舞台伙伴',
      });
      final partner = store.partner(pid)!;
      var edited = false;
      var studioOpened = false;

      final ctrl = ThemeController();
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        ThemeScope(
          controller: ctrl,
          child: MaterialApp(
            theme: companionTheme(ctrl.palette),
            home: Scaffold(
              body: SizedBox(
                width: 300,
                height: 760,
                child: PartnerContext(
                  store,
                  partner,
                  openMemory: () {},
                  openAccess: () {},
                  close: () {},
                  editPartner: () => edited = true,
                  openStudio: () => studioOpened = true,
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      expect(edited, isTrue);

      await tester.tap(find.text('角色展示室 · 60fps 小人'));
      await tester.pumpAndSettle();
      expect(studioOpened, isTrue);
    });
  });
}
