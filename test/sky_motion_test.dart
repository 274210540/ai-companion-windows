import 'dart:ui' as ui;

import 'package:companion/sky_motion.dart';
import 'package:companion/memory_graph.dart';
import 'package:flutter/gestures.dart';
import 'package:companion/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('star layer stays on the sky when panning the universe', (
    tester,
  ) async {
    await tester.pumpWidget(
      SkyMotion(
        child: MaterialApp(
          home: Scaffold(
            body: MemoryGraph(
              partnerName: '阿沐',
              memories: const [],
              onOpen: (_) {},
            ),
          ),
        ),
      ),
    );
    final sky = find.byType(SkyBackdrop);
    final stars = find.byType(SkyLights);
    final planet = find.byTooltip('回到全景');
    final origin = tester.getCenter(sky);
    final center = tester.getCenter(planet);
    final pointer = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await pointer.down(const Offset(90, 90));
    await pointer.moveBy(const Offset(110, 50));
    await pointer.up();
    await tester.pump();
    expect(tester.getRect(stars), tester.getRect(sky));
    expect(
      (tester.getCenter(stars) - origin).distance,
      inExclusiveRange(0, 10),
    );
    expect(tester.getCenter(planet) - center, const Offset(110, 50));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('welcome and chat skies drift behind stationary content', (
    tester,
  ) async {
    for (final chat in [false, true]) {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SkyMotion(
            child: NightSky(
              chat: chat,
              child: const Center(child: SizedBox.square(dimension: 32)),
            ),
          ),
        ),
      );
      final backdrop = find
          .descendant(
            of: find.byType(SkyDrift),
            matching: find.byType(DecoratedBox),
          )
          .first;
      final origin = tester.getTopLeft(backdrop);
      final content = tester.getCenter(find.byType(Center));
      await tester.pump(const Duration(seconds: 4));
      expect(tester.getTopLeft(backdrop), isNot(origin));
      expect(tester.getCenter(find.byType(Center)), content);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('sky pauses while hidden and respects reduced motion', (
    tester,
  ) async {
    Widget host(bool reduced) => MediaQuery(
      data: MediaQueryData(disableAnimations: reduced),
      child: const SkyMotion(child: SkyLights()),
    );
    await tester.pumpWidget(host(false));
    final lights = find.byType(SkyLights);
    final clock = SkyMotion.clockOf(tester.element(lights))!;
    await tester.pump(const Duration(milliseconds: 4810));
    expect(clock.value, closeTo(4.81, .04));
    final time = clock.value;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump(const Duration(seconds: 8));
    expect(clock.value, time);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 200));
    expect(clock.value, closeTo(time + .2, .04));
    await tester.pumpWidget(host(true));
    expect(SkyMotion.clockOf(tester.element(lights)), isNull);
    final paused = clock.value;
    await tester.pump(const Duration(seconds: 1));
    expect(clock.value, paused);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('planet shader loads from the app bundle', (tester) async {
    final program = await tester.runAsync(
      () => ui.FragmentProgram.fromAsset('shaders/planet.frag'),
    );
    final shader = program!.fragmentShader();
    shader.setFloat(5, 1);
    shader.dispose();
  });
}
