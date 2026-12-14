import 'dart:async';
import 'dart:io';

import 'package:companion/store.dart';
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
}
