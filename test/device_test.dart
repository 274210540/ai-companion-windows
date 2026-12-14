import 'dart:async';
import 'dart:io';

import 'package:companion/store.dart';
import 'package:companion/voice_panel.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;
import 'package:companion/bridge.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeHost extends DeviceHost {
  final calls = <String>[];
  bool closed = false;
  final Completer<void>? wait;
  FakeHost({this.wait});
  @override
  void close() {
    closed = true;
  }

  @override
  Future<Map<String, dynamic>> request(
    Map<String, dynamic> input, {
    int seconds = 14,
  }) async {
    calls.add(input['op']);
    if (wait != null) await wait!.future;
    return switch (input['op']) {
      'voice' => {'ready': true, 'language': '中文'},
      'start' => {'recording': true},
      'stop' => {'text': '今天天气很好'},
      'capture' => {'png': 'AA==', 'text': 'Hello'},
      'page' => {
        'text': 'local',
        'token': 'one',
        'nodes': [
          {
            'id': 'one',
            'name': '发布',
            'type': '按钮',
            'actions': ['click'],
          },
        ],
      },
      'inspect' => {
        'nodes': [
          {
            'id': 'one',
            'name': '发布',
            'type': 'Button',
            'actions': ['click'],
          },
          {
            'id': 'two',
            'name': '名字',
            'type': 'Edit',
            'actions': ['fill'],
          },
        ],
      },
      _ => {'ok': true},
    };
  }
}

void main() {
  late Directory dir;
  late Store db;
  late ToolRuntime runtime;
  late int a, b;
  const win = {'file': 'demo.exe', 'title': 'Example'};
  setUp(() {
    dir = Directory.systemTemp.createTempSync('devices');
    db = Store.open(dir);
    a = db.savePartner(null, {'name': 'A', 'description': 'a'});
    b = db.savePartner(null, {'name': 'B', 'description': 'b'});
    runtime = db.tools;
  });
  tearDown(() {
    db.close();
    dir.deleteSync(recursive: true);
  });
  void allow(Capability c) {
    runtime.setEnabled(true);
    runtime.configure(c, on: true, demoScope: false);
  }

  test('capture requires per-partner permission and one deliberate selection, raw off by default', () async {
    final host = FakeHost();
    DeviceSession start(int id) => runtime.device(
      id,
      Capability.screen,
      (_, _, _) async => true,
      host: () => host,
    );
    expect(() => start(a), throwsA(isA<DeviceFailure>()));
    allow(Capability.screen);
    runtime.setPartner(b, PermissionMode.full, {'screen'});
    expect(() => start(b), throwsA(isA<DeviceFailure>()));
    final s = start(a);
    expect(host.calls, isEmpty);
    await s.select(win);
    expect(host.calls, ['capture']);
    await expectLater(
      s.allowShare('example', image: true),
      throwsA(isA<DeviceFailure>()),
    );
    await s.allowShare('example');
    await expectLater(s.allowShare('example'), throwsA(isA<DeviceFailure>()));
    s.stop();
    await expectLater(s.select(win), throwsA(isA<DeviceFailure>()));
    expect(host.calls, hasLength(1));
    expect(runtime.runs().toString(), isNot(contains('Hello')));
  });
  test('revocation interrupts capture and discards late results', () async {
    allow(Capability.screen);
    final pending = Completer<void>();
    final host = FakeHost(wait: pending);
    runtime.setPartner(a, PermissionMode.review, {});
    final s = runtime.device(
      a,
      Capability.screen,
      (_, _, _) async => true,
      host: () => host,
    );
    final result = s.select(win);
    runtime.setEnabled(false);
    expect(host.closed, isTrue);
    pending.complete();
    await expectLater(result, throwsA(isA<DeviceFailure>()));
    expect(runtime.runs().single['decision'], '已取消');
  });
  test(
    'even full mode confirms user and model clicks, only bound actions allowed',
    () async {
      allow(Capability.desktop);
      final host = FakeHost();
      var approve = false, asked = 0;
      runtime.setPartner(a, PermissionMode.full, {});
      DeviceSession start() =>
          runtime.device(a, Capability.desktop, (_, _, _) async {
            asked++;
            return approve;
          }, host: () => host);
      await expectLater(start().select(win), throwsA(isA<DeviceFailure>()));
      runtime.setScope(Capability.desktop, 'demo.exe', true, fingerprint: 'a');
      final d = start();
      await d.select(win);
      await expectLater(
        d.act('fill', 1, '验证码 123456'),
        throwsA(isA<DeviceFailure>()),
      );
      await expectLater(
        d.act('fill', 0, 'hello'),
        throwsA(isA<DeviceFailure>()),
      );
      await expectLater(
        d.act('click', 0, '', direct: false),
        throwsA(isA<DeviceFailure>()),
      );
      expect(host.calls, ['inspect']);
      approve = true;
      await d.act('click', 0, '');
      expect(asked, 2);
      expect(host.calls, ['inspect', 'uia']);
      runtime.setScope(Capability.desktop, 'demo.exe', false);
      expect(d.valid, isFalse);
    },
  );
  test(
    'browser authorizes only exact HTTPS origin and consumes each page preview',
    () async {
      for (final url in [
        'http://example.org',
        'https://user@example.org',
        'https://127.0.0.1',
        'https://localhost',
        'https://10.0.0.1',
        'https://example.org:8080',
        'https://example.org\\@evil.com',
      ]) {
        expect(
          () => siteOrigin(url),
          throwsA(isA<DeviceFailure>()),
          reason: url,
        );
      }
      const origin = 'https://example.org';
      expect(siteOrigin('$origin/test?a=1'), origin);
      allow(Capability.browser);
      runtime.setPartner(a, PermissionMode.full, {});
      runtime.setScope(Capability.browser, origin, true);
      final host = FakeHost();
      var asked = 0;
      final d = runtime.device(a, Capability.browser, (_, _, _) async {
        asked++;
        return true;
      }, host: () => host);
      await expectLater(
        d.openSite('https://other.example.org'),
        throwsA(isA<DeviceFailure>()),
      );
      await d.openSite('$origin/news');
      await expectLater(d.allowShare('model'), throwsA(isA<DeviceFailure>()));
      expect(await d.site('page'), 'local');
      await d.act('click', 0, '', direct: false);
      expect(asked, 1);
      await expectLater(d.act('click', 0, ''), throwsA(isA<DeviceFailure>()));
      expect(host.calls, ['open', 'page', 'webAct']);
      runtime.setScope(Capability.browser, origin, false);
      expect(host.closed, isTrue);
      await expectLater(d.site('page'), throwsA(isA<DeviceFailure>()));
    },
  );

  test('mic opens only after press, stops before returning text, does not create chat', () async {
    allow(Capability.mic);
    final host = FakeHost();
    final device = runtime.device(
      a,
      Capability.mic,
      (_, _, _) async => true,
      host: () => host,
    );
    final press = Completer<void>(),
        release = Completer<void>(),
        ready = Completer<void>(),
        recording = Completer<void>();
    final text = device.dictate(
      ready: (_) => ready.complete(),
      pressed: press.future,
      released: release.future,
      recording: recording.complete,
    );
    await ready.future;
    expect(host.calls, ['voice']);
    press.complete();
    await recording.future;
    expect(host.calls, ['voice', 'start']);
    release.complete();
    expect(await text, '今天天气很好');
    expect(host.closed, isTrue);
    expect(host.calls, ['voice', 'start', 'stop']);
    expect(runtime.runs().toString(), isNot(contains('今天天气很好')));
  });
  test('revocation while ready can never start delayed mic capture', () async {
    allow(Capability.mic);
    final host = FakeHost();
    final device = runtime.device(
      a,
      Capability.mic,
      (_, _, _) async => true,
      host: () => host,
    );
    final press = Completer<void>(),
        release = Completer<void>(),
        ready = Completer<void>();
    final text = device.dictate(
      ready: (_) => ready.complete(),
      pressed: press.future,
      released: release.future,
      recording: () => fail('must not capture'),
    );
    await ready.future;
    runtime.configure(Capability.mic, on: false, demoScope: false);
    press.complete();
    await expectLater(text, throwsA(isA<DeviceFailure>()));
    expect(host.closed, isTrue);
    expect(host.calls, ['voice']);
  });

  test('v8 upgrade backs up the database, keeps partners and disables legacy demo grants', () {
    allow(Capability.mic);
    runtime.configure(Capability.browser, on: true, demoScope: true);
    db.close();
    final old = sqlite3.open('${dir.path}/companion.sqlite3');
    old.execute('DROP TABLE device_scopes; PRAGMA user_version=8;');
    old.close();
    db = Store.open(dir);
    expect(db.partner(a)!['name'], 'A');
    expect(db.tools.enabled, isTrue);
    expect(db.tools.allowed(Capability.browser), isFalse);
    expect(db.tools.allowed(Capability.mic), isFalse);
    expect(
      dir.listSync().where((e) => e.path.endsWith('.sqlite3.bak')),
      hasLength(1),
    );
  });
  testWidgets(
    'push to talk waits for a hold and lets the user edit the preview',
    (tester) async {
      allow(Capability.mic);
      final host = FakeHost();
      final d = runtime.device(
        a,
        Capability.mic,
        (_, _, _) async => true,
        host: () => host,
      );
      String? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await showDialog<String>(
                    context: context,
                    builder: (_) => VoicePanel(d),
                  );
                },
                child: const Text('测试输入'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('测试输入'));
      await tester.pumpAndSettle();
      expect(host.calls, ['voice']);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(KeyboardListener).last),
      );
      await tester.pump();
      expect(host.calls, ['voice', 'start']);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('今天天气很好'), findsOneWidget);
      expect(result, isNull);
      await tester.enterText(find.byType(TextField), '已修改');
      await tester.tap(find.text('放入草稿'));
      await tester.pumpAndSettle();
      expect(result, '已修改');
    },
  );
}
