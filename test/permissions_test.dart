import 'dart:async';
import 'dart:io';

import 'package:companion/store.dart';
import 'package:companion/permissions.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late Store store;
  late ToolRuntime runtime;
  late int a, b, asked;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('demo-access-');
    store = Store.open(dir);
    runtime = store.tools;
    a = store.savePartner(null, {'name': 'A', 'description': 'a'});
    b = store.savePartner(null, {'name': 'B', 'description': 'b'});
    asked = 0;
  });
  tearDown(() {
    store.close();
    dir.deleteSync(recursive: true);
  });
  Future<ToolResult> run(
    String tool, {
    bool approve = true,
    String target = 'sample',
    int? id,
    bool grant = false,
    bool start = false,
    bool support = true,
  }) => runtime.simulate(
    partner: id ?? a,
    tool: tool,
    target: target,
    latency: Duration.zero,
    modelSupportsTools: support,
    taskGranted: grant,
    userStarted: start,
    approve: (req, stop) async {
      asked++;
      return approve;
    },
  );
  void enable() {
    runtime.setEnabled(true);
    for (final c in Capability.values) {
      runtime.configure(c, on: true, demoScope: true);
    }
  }

  test('demo writes require consent and stay in the partner sandbox', () async {
    enable();
    final initial = runtime.sample(a);
    expect(await run('edit', approve: false), ToolResult.denied);
    expect(runtime.sample(a), initial);
    expect(await run('edit'), ToolResult.completed);
    expect(runtime.sample(a), contains('已修改'));
    expect(runtime.sample(b), initial);
    expect(await run('delete'), ToolResult.completed);
    expect(runtime.sample(a), contains('为空'));
  });
  testWidgets('approve once from the partner panel', (t) async {
    enable();
    runtime.setPartner(a, PermissionMode.ask, {});
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: AccessPanel(store, partner: a)),
        ),
      ),
    );
    expect(find.text('开始权限演练'), findsNothing);
    await t.ensureVisible(find.text('权限演练'));
    await t.tap(find.text('权限演练'));
    await t.pumpAndSettle();
    final start = find.text('开始权限演练');
    await t.ensureVisible(start);
    await t.pumpAndSettle();
    await t.tap(start);
    await t.pumpAndSettle();
    expect(find.text('允许这一次操作？'), findsOneWidget);
    await t.tap(find.text('允许一次'));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 3));
    await t.pumpAndSettle();
    expect(runtime.runs(partner: a).single['decision'], '已完成');
    expect(find.textContaining('今天看到了流星'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
  });

  test(
    'all three gates, resource, model and unknown actions fail closed',
    () async {
      expect(await run('read'), ToolResult.denied);
      runtime.setEnabled(true);
      expect(await run('read'), ToolResult.denied);
      runtime.configure(Capability.files, on: true, demoScope: false);
      expect(await run('read'), ToolResult.denied);
      enable();
      runtime.setPartner(a, PermissionMode.full, {'files'});
      expect(await run('read'), ToolResult.denied);
      expect(await run('unknown-secret'), ToolResult.denied);
      expect(await run('open', target: 'private-secret'), ToolResult.denied);
      expect(await run('open', support: false), ToolResult.denied);
      expect(await run('forbidden'), ToolResult.denied);
      expect(await run('screenshot'), ToolResult.denied);
      expect(await run('record'), ToolResult.denied);
      expect(await run('record', start: true), ToolResult.completed);
      expect(runtime.runs().toString(), isNot(contains('secret')));
      expect(asked, 0);
    },
  );
  test(
    'approval policy persists per partner and high risk always asks',
    () async {
      enable();
      runtime.setPartner(a, PermissionMode.ask, {});
      runtime.setPartner(b, PermissionMode.ask, {});
      expect(await run('read', approve: false), ToolResult.denied);
      runtime.setPartner(a, PermissionMode.review, {});
      expect(await run('read'), ToolResult.completed);
      expect(await run('open', approve: false), ToolResult.denied);
      expect(await run('open', grant: true), ToolResult.completed);
      runtime.setPartner(a, PermissionMode.full, {});
      expect(await run('open'), ToolResult.completed);
      expect(await run('edit', approve: false), ToolResult.denied);
      expect(await run('delete'), ToolResult.completed);
      expect(await run('open', id: b), ToolResult.completed);
      expect(asked, 5);
      store.close();
      store = Store.open(dir);
      expect(store.tools.mode(a), PermissionMode.full);
      expect(store.tools.mode(b), PermissionMode.ask);
      expect(store.tools.runs(), hasLength(8));
    },
  );
  test(
    'approval invalidated by revocation, timeout and emergency stop',
    () async {
      enable();
      final answer = Completer<bool>();
      final task = runtime.simulate(
        partner: a,
        tool: 'delete',
        target: 'sample',
        approve: (_, _) => answer.future,
      );
      runtime.configure(Capability.files, on: false, demoScope: false);
      answer.complete(true);
      expect(await task, ToolResult.cancelled);
      enable();
      expect(
        await runtime.simulate(
          partner: a,
          tool: 'open',
          target: 'sample',
          timeout: const Duration(milliseconds: 10),
          approve: (_, _) => Completer<bool>().future,
        ),
        ToolResult.expired,
      );
      runtime.setPartner(a, PermissionMode.full, {});
      final next = runtime.simulate(
        partner: a,
        tool: 'open',
        target: 'sample',
        approve: (_, _) async => true,
      );
      runtime.setEnabled(false);
      expect(await next, ToolResult.cancelled);
      expect(runtime.runs().where((r) => r['decision'] == '已完成'), isEmpty);
    },
  );

  testWidgets(
    'advanced controls stay folded and all six switches can be restored at once',
    (t) async {
      runtime.configure(Capability.mic, on: false, demoScope: false);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: AccessPanel(store)),
          ),
        ),
      );
      expect(find.text('授权只读目录'), findsNothing);
      expect(find.text('开始权限演练'), findsNothing);
      await t.tap(find.text('全部开启'));
      await t.pumpAndSettle();
      expect(find.text('已开启全部 6 项能力'), findsOneWidget);
      await t.tap(find.text('高级权限设置'));
      await t.pumpAndSettle();
      expect(find.text('授权只读目录'), findsNothing);
      expect(find.textContaining('授权 git'), findsNothing);
      expect(find.text('授权运行中的应用'), findsNothing);
      expect(find.text('授权网站'), findsNothing);
      expect(find.text('文件访问'), findsOneWidget);
      expect(find.text('命令行'), findsOneWidget);
      await t.tap(find.text('停止全部操作'));
      await t.pumpAndSettle();
      expect(runtime.enabled, isFalse);
    },
  );
}
