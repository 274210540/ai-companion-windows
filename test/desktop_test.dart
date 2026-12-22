import 'dart:async';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:companion/chat.dart';
import 'package:companion/main.dart';
import 'package:companion/profiles.dart';
import 'package:companion/profile_host.dart';
import 'package:companion/data_root.dart';
import 'package:companion/memory_graph.dart';
import 'package:companion/store.dart';
import 'package:companion/theme.dart' show companionTheme;
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'directory_fixture.dart';

class _CatalogFixture extends OpenAiCatalog {
  int calls = 0;
  @override
  Future<List<CatalogModel>> fetch(String base, String secret) async {
    expect(base, 'https://api.deepseek.com');
    expect(secret, 'synthetic-only');
    calls++;
    return [
      for (final id in ['alpha', 'beta', if (calls > 1) 'gamma'])
        CatalogModel(id, source: 'remote', fetchedAt: calls),
    ];
  }
}

class _ControlledChat implements ChatClient {
  final requests = <List<PromptMessage>>[];
  final replies = <StreamController<String>>[];
  final acceptances = <void Function()?>[];
  int cancellations = 0;

  @override
  Stream<String> stream({
    required String base,
    required String model,
    required String secret,
    required List<PromptMessage> messages,
    void Function()? onAccepted,
  }) {
    requests.add(messages);
    acceptances.add(onAccepted);
    final controller = StreamController<String>(
      onCancel: () {
        cancellations++;
      },
    );
    replies.add(controller);
    return controller.stream;
  }
}

class _LocalChat extends OpenAiClient {
  NativeToolRequest? recorded;
  @override
  Stream<String> stream({
    required String base,
    required String model,
    required String secret,
    required List<PromptMessage> messages,
    void Function()? onAccepted,
    NativeToolRequest? task,
    Map<String, Object?>? extraParams,
    bool preserveStatePatch = false,
  }) {
    recorded = task;
    onAccepted?.call();
    return Stream.value('读取完成');
  }
}

void main() {
  testWidgets(
    'Chinese control labels retain the Windows font after state changes',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: companionTheme(),
          home: Scaffold(
            body: Wrap(
              children: [
                for (final selected in [true, false])
                  ChoiceChip(
                    label: Text(selected ? '计划' : '收件箱'),
                    selected: selected,
                    onSelected: (_) {},
                  ),
                FilterChip(
                  label: const Text('置顶'),
                  selected: false,
                  onSelected: (_) {},
                ),
                OutlinedButton(onPressed: () {}, child: const Text('记忆')),
                FilledButton(onPressed: () {}, child: const Text('发送')),
              ],
            ),
          ),
        ),
      );
      for (final label in ['计划', '收件箱', '置顶', '记忆', '发送']) {
        final style = DefaultTextStyle.of(tester.element(find.text(label)))
            .style;
        expect(
          [style.fontFamily, ...?style.fontFamilyFallback],
          contains('Microsoft YaHei UI'),
          reason: label,
        );
      }
    },
  );

  testWidgets(
    'Enter reads a typed directory without picking a tool and can end access',
    (tester) async {
      final folder = memoryTestDirectory('smart-ui-');
      final root = Directory('${folder.path}\\重庆大学')..createSync();
      File('${root.path}\\课程.pdf').writeAsStringSync('synthetic');
      Directory('${root.path}\\线性代数').createSync();
      final store = Store.open(folder);
      addTearDown(() {
        store.close();
        folder.deleteSync(recursive: true);
      });
      final id = store.savePartner(null, {'name': '阿沐', 'description': '朋友'});
      final provider = store.saveProvider(
        name: '模拟',
        kind: '自定义',
        base: 'https://example.test/v1',
        reference: 'fixture',
        enabled: true,
        models: [CatalogModel('alpha', window: 8192, enabled: true)],
      );
      store.assignModel(id, store.catalog(provider).single['id'] as int);
      FlutterSecureStorage.setMockInitialValues({'fixture': 'test'});
      final client = _LocalChat();
      await tester.pumpWidget(CompanionApp(store: store, client: client));
      await tester.pumpAndSettle();
      await tester.tap(find.text('阿沐'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '查看 ${root.path} 目录');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      for (var i = 0; i < 30 && client.recorded == null; i++) {
        await tester.pump(const Duration(milliseconds: 80));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      await tester.pumpAndSettle();
      expect(client.recorded?.contextData, contains('课程.pdf'));
      expect(find.text('读取完成'), findsOneWidget);
      final original = client.recorded;
      await tester.enterText(find.byType(TextField), '把你目前知道的写进记忆里吧');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(client.recorded, same(original));
      expect(store.recallMemories(id).single['body'], contains('线性代数'));
      expect(store.recallMemories(id).single['body'], isNot(contains('就读')));
      expect(find.textContaining('我记住了1条'), findsWidgets);
      final end = find.byTooltip('结束目录访问');
      await tester.tap(end);
      await tester.pumpAndSettle();
      expect(end, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'catalog refresh keeps explicit selections and hides credentials',
    (tester) async {
      final folder = Directory.systemTemp.createTempSync('provider-ui-');
      final store = Store.open(folder);
      addTearDown(() {
        store.close();
        folder.deleteSync(recursive: true);
      });
      FlutterSecureStorage.setMockInitialValues({});
      final fixture = _CatalogFixture();
      await tester.pumpWidget(CompanionApp(store: store, catalog: fixture));
      await tester.pumpAndSettle();
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.text('系统设置'));
      await tap(find.text('添加供应商'));
      await tester.enterText(
        find.byKey(const ValueKey('api-key')),
        'synthetic-only',
      );
      await tap(find.text('获取模型列表'));
      await tap(find.text('beta'));
      await tap(find.text('刷新模型列表'));
      await tap(find.text('保存供应商'));
      expect(fixture.calls, 2);
      final provider = store.providers().single;
      expect(provider['active'], 1);
      expect(provider['total'], 3);
      expect(provider.values, isNot(contains('synthetic-only')));
      final models = store.catalog(provider['id'] as int);
      expect(models.first['model'], 'beta');
      expect(models.first['enabled'], 1);
      await tap(find.byTooltip('管理供应商'));
      final keyField = tester.widget<TextField>(
        find.byKey(const ValueKey('api-key')),
      );
      expect(keyField.controller!.text, isEmpty);
      expect(keyField.obscureText, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'welcome resumes the last chat and pending review opens directly',
    (tester) async {
      final folder = Directory.systemTemp.createTempSync('companion-resume-');
      final store = Store.open(folder);
      addTearDown(() {
        store.close();
        folder.deleteSync(recursive: true);
      });
      final id = store.savePartner(null, {'name': '阿沐', 'description': '自然。'});
      final session = store.newSession(id);
      final turn = store.beginTurn(id, session, '晚安');
      store.finish(id, turn, '明天见。', 'complete');
      store.newSession(id);
      store.saveMemory(id, null, '基本信息', '称呼', '小青');
      store.saveMemory(id, null, '喜好／雷点', '', '喜欢散步', confirmed: false);
      await tester.pumpWidget(CompanionApp(store: store));
      await tester.pumpAndSettle();
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.text('继续最近的会话'));
      expect(find.text('明天见。'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '待发送内容');
      await tap(find.byTooltip('返回首页'));
      expect(find.byType(TextField), findsNothing);
      expect(store.sessions(id), hasLength(2));
      await tap(find.text('继续最近的会话'));
      expect(find.text('待发送内容'), findsOneWidget);
      expect(find.text('明天见。'), findsOneWidget);
      await tap(find.text('新会话'));
      expect(find.text('有未发送的草稿'), findsOneWidget);
      await tap(find.text('晚安').last);
      expect(find.text('待发送内容'), findsOneWidget);
      await tap(find.text('1 条待确认'));
      expect(find.text('审阅并确认'), findsOneWidget);
      await tap(find.text('宇宙'));
      expect(find.text('1 条记忆'), findsOneWidget);
      final graph = find.byType(MemoryGraph);
      final original = tester.state(graph);
      final height = tester.getSize(graph).height;
      await tap(find.byTooltip('展开记忆宇宙'));
      expect(tester.getSize(graph).height, greaterThan(height));
      expect(tester.state(graph), same(original));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(tester.getSize(graph).height, height);
      expect(tester.state(graph), same(original));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets('search resumes for a partner after locating an old reply', (
    tester,
  ) async {
    final folder = Directory.systemTemp.createTempSync('companion-search-');
    final store = Store.open(folder);
    addTearDown(() {
      store.close();
      folder.deleteSync(recursive: true);
    });
    tester.view.physicalSize = const Size(1100, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final a = store.savePartner(null, {'name': '阿沐', 'description': '自然。'});
    final b = store.savePartner(null, {'name': '阿青', 'description': '自然。'});
    final old = store.newSession(a);
    final latest = store.newSession(a);
    final foreign = store.newSession(b);
    final target = store.beginTurn(a, old, '定位前一条');
    store.finish(a, target, '茶？%_旧目标', 'complete');
    final after = store.beginTurn(a, old, '定位后一条');
    store.finish(a, after, '前后的上下文都保留。', 'complete');
    for (var index = 0; index < 31; index++) {
      final turn = store.beginTurn(a, latest, '第 $index 条');
      store.finish(a, turn, '茶？%_新消息 $index', 'complete');
    }
    final foreignTurn = store.beginTurn(b, foreign, '另一位伙伴的会话');
    store.finish(b, foreignTurn, '茶？%_其他伙伴', 'complete');
    await tester.pumpWidget(CompanionApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.text('阿沐'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '最新会话的草稿');
    final search = find.byTooltip('搜索聊天');
    final searchInput = find.descendant(
      of: find.byType(Dialog),
      matching: find.byType(TextField),
    );
    final results = find.descendant(
      of: find.byType(Dialog),
      matching: find.byType(ListView),
    );
    await tester.tap(search);
    await tester.pumpAndSettle();
    await tester.enterText(searchInput, '不该保留的旧查询');
    await tester.enterText(searchInput, '茶？%_');
    await tester.tap(find.text('仅伙伴'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    final resultScroll = tester.widget<ListView>(results).controller!;
    resultScroll.jumpTo(resultScroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    resultScroll.jumpTo(resultScroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.textContaining('其他伙伴'), findsNothing);
    final savedOffset = resultScroll.offset;
    await tester.tap(find.textContaining('旧目标', findRichText: true));
    await tester.pumpAndSettle();
    expect(find.text('正在查看搜索结果'), findsOneWidget);
    final highlighted = find.widgetWithText(SelectableText, '茶？%_旧目标');
    expect(highlighted.hitTestable(), findsOneWidget);
    final afterTarget = find.widgetWithText(SelectableText, '定位后一条');
    expect(afterTarget.hitTestable(), findsOneWidget);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 200));
    await tester.pumpAndSettle();
    final beforeTarget = find.widgetWithText(SelectableText, '定位前一条');
    expect(beforeTarget.hitTestable(), findsOneWidget);

    await tester.tap(search);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(searchInput).controller!.text, '茶？%_');
    expect(tester.widget<ListView>(results).controller!.offset, savedOffset);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('阿青'));
    await tester.pumpAndSettle();
    await tester.tap(search);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(searchInput).controller!.text, isEmpty);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('阿沐'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '最新会话的草稿',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reply references follow sent requests and current permissions', (
    tester,
  ) async {
    final folder = Directory.systemTemp.createTempSync('companion-references-');
    final store = Store.open(folder);
    addTearDown(() {
      store.close();
      folder.deleteSync(recursive: true);
    });
    tester.view.physicalSize = const Size(1100, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final viewer = store.savePartner(null, {
      'name': '阿沐',
      'description': '自然。',
    });
    final owner = store.savePartner(null, {'name': '阿青', 'description': '自然。'});
    store.setMemoryIsolation(viewer, false);
    store.setMemoryIsolation(owner, false);
    store.saveSharedMemory(null, '偏好', '温度', '茶要温热', pinned: true);
    final reference = store.saveMemory(
      owner,
      null,
      memoryTypes.first,
      '茶叶',
      '阿青喜欢的绿茶',
      pinned: true,
    );
    final model =
        store
                .catalog(
                  store.saveProvider(
                    name: '测试',
                    kind: '自定义',
                    base: 'https://example.test/v1',
                    reference: 'reference',
                    enabled: true,
                    models: [CatalogModel('mock', window: 8192, enabled: true)],
                  ),
                )
                .single['id']
            as int;
    store.assignModel(viewer, model);
    FlutterSecureStorage.setMockInitialValues({'reference': 'fixture'});
    final client = _ControlledChat();
    await tester.pumpWidget(CompanionApp(store: store, client: client));
    await tester.pumpAndSettle();
    await tester.tap(find.text('阿沐'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '最近想聊聊喝茶的事。');
    await tester.tap(find.text('发送'));
    await tester.pump(const Duration(milliseconds: 60));
    expect(client.requests.single.first['content'], contains('阿青喜欢的绿茶'));
    expect(client.requests.single.first['content'], contains('茶要温热'));
    final references = find.text('已发送给模型的记忆');
    expect(references, findsNothing);
    client.acceptances.single!.call();
    client.replies.single.addError(
      const ChatProblem('disconnected', '回复意外中断。'),
    );
    await tester.pumpAndSettle();
    await tester.tap(references);
    await tester.pumpAndSettle();
    expect(find.text('阿青喜欢的绿茶'), findsOneWidget);
    expect(find.text('茶要温热'), findsOneWidget);
    expect(find.textContaining('共享总记忆'), findsOneWidget);
    store.saveMemory(owner, reference, memoryTypes.first, '茶叶', '阿青喜欢的红茶');
    await tester.tap(references);
    await tester.pumpAndSettle();
    await tester.tap(references);
    await tester.pumpAndSettle();
    expect(find.text('该条记忆已不可用'), findsOneWidget);
    expect(find.text('阿青喜欢的红茶'), findsNothing);
    store.setSharedInjection(false);
    store.setMemoryIsolation(owner, true);
    await tester.tap(references);
    await tester.pumpAndSettle();
    await tester.tap(references);
    await tester.pumpAndSettle();
    expect(find.text('该条记忆已不可用'), findsNWidgets(2));
    expect(find.text('茶要温热'), findsNothing);
    expect(find.text('阿青喜欢的绿茶'), findsNothing);
    await tester.tap(find.text('重试'));
    await tester.pump(const Duration(milliseconds: 60));
    expect(client.requests.last.first['content'], isNot(contains('茶要温热')));
    expect(client.requests.last.first['content'], isNot(contains('阿青喜欢的绿茶')));
    expect(client.requests.last.first['content'], isNot(contains('阿青喜欢的红茶')));
    client.replies.last.addError(const ChatProblem('network', '连接失败。'));
    await tester.pumpAndSettle();
    expect(references, findsNothing);
    final session = store.sessions(viewer).single['id'] as int;
    expect(store.messages(viewer, session), hasLength(2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('top fade preserves message actions and resize in long chats', (
    tester,
  ) async {
    final folder = Directory.systemTemp.createTempSync('companion-fade-');
    final store = Store.open(folder);
    addTearDown(() {
      store.close();
      folder.deleteSync(recursive: true);
    });
    tester.view.physicalSize = const Size(920, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final partner = store.savePartner(null, {
      'name': '阿沐',
      'description': '自然。',
    });
    final provider = store.saveProvider(
      name: '测试',
      kind: '自定义',
      base: 'https://example.test/v1',
      reference: 'fade',
      enabled: true,
      models: [CatalogModel('mock', enabled: true, window: 8192)],
    );
    final model = store.catalog(provider).single['id'] as int;
    store.assignModel(partner, model);
    final session = store.newSession(partner);
    final turn = store.beginTurn(partner, session, '想去海边');
    final answer = List.filled(30, '沿着海岸散步。').join('\n');
    store.finish(partner, turn, answer, 'complete', ordinaryModel: model);
    FlutterSecureStorage.setMockInitialValues({'fade': 'fixture'});
    final client = _ControlledChat();
    await tester.pumpWidget(CompanionApp(store: store, client: client));
    await tester.pumpAndSettle();
    await tester.tap(find.text('阿沐'));
    await tester.pumpAndSettle();
    final list = find.byWidgetPredicate(
      (w) => w is ListView && w.controller != null,
    );
    final controller = tester.widget<ListView>(list).controller!;
    final quote = find.byTooltip('引用回复').last;
    controller.jumpTo(
      controller.offset +
          tester.getCenter(quote).dy -
          tester.getTopLeft(list).dy -
          23,
    );
    await tester.pumpAndSettle();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(quote));
    await tester.pumpAndSettle();
    expect(
      tester.getCenter(quote).dy - tester.getTopLeft(list).dy,
      closeTo(23, 1),
    );
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.tap(find.byTooltip('复制消息').last);
    await tester.pumpAndSettle();
    expect(copied, answer);
    await tester.tap(quote);
    await tester.pumpAndSettle();
    expect(store.draftQuote(session)?['excerpt'], answer);
    await tester.tap(find.byTooltip('取消引用'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多操作').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('重新生成').last);
    await tester.pumpAndSettle();
    expect(client.requests, hasLength(1));
    client.replies.single.add('散步回来啦。');
    unawaited(client.replies.single.close());
    await tester.pumpAndSettle();
    for (final size in [const Size(1280, 800), const Size(920, 640)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(controller.positions, hasLength(1));
      expect(find.text('散步回来啦。'), findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'edit and delete from chat preserve original until successful completion',
    (tester) async {
      final folder = Directory.systemTemp.createTempSync('edit-chat-');
      final store = Store.open(folder);
      addTearDown(() {
        store.close();
        folder.deleteSync(recursive: true);
      });
      tester.view.physicalSize = const Size(920, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final id = store.savePartner(null, {'name': '星遥', 'description': '朋友'});
      final provider = store.saveProvider(
        name: '模拟',
        kind: '自定义',
        base: 'https://example.test/v1',
        reference: 'fixture',
        enabled: true,
        models: [CatalogModel('mock', enabled: true, window: 8192)],
      );
      final model = store.catalog(provider).single['id'] as int;
      store.assignModel(id, model);
      FlutterSecureStorage.setMockInitialValues({'fixture': 'test'});
      final session = store.newSession(id);
      final t = store.beginTurn(id, session, '周五打球');
      store.finish(id, t, '旧回答', 'complete', ordinaryModel: model);
      final client = _ControlledChat();
      await tester.pumpWidget(CompanionApp(store: store, client: client));
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tap(find.text('星遥'));
      await tester.enterText(find.byType(TextField), '草稿');
      Future<void> edit() async {
        await tap(find.byTooltip('更多操作').first);
        await tap(find.text('编辑消息'));
        final editor = find.descendant(
          of: find.byType(Dialog),
          matching: find.byType(TextField),
        );
        await tester.enterText(editor, '周六打球');
        await tester.pumpAndSettle();
        await tap(find.text('确认并重新生成'));
      }

      await edit();
      expect(client.requests.single.last['content'], contains('周六打球'));
      client.replies.single.addError(const ChatProblem('network', '网络异常'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(SelectableText, '周五打球'), findsOneWidget);
      expect(find.text('旧回答'), findsOneWidget);
      await edit();
      client.replies.last.add('还没写完');
      await tester.pump();
      await tap(find.text('取消'));
      expect(store.userText(id, session, t.userId), '周五打球');
      expect(find.text('旧回答'), findsOneWidget);
      await edit();
      client.replies.last.add('新回答');
      await tester.pump();
      expect(store.userText(id, session, t.userId), '周五打球');
      unawaited(client.replies.last.close());
      await tester.pumpAndSettle();
      expect(find.text('新回答'), findsOneWidget);
      expect(find.text('已编辑'), findsOneWidget);
      expect(find.text('草稿'), findsOneWidget);
      await tap(find.byTooltip('更多操作').first);
      await tap(find.text('删除消息'));
      await tap(find.text('确认删除'));
      expect(find.text('周六打球'), findsNothing);
      expect(find.text('新回答'), findsOneWidget);
      expect(find.text('重新生成'), findsNothing);
      expect(store.history(id, session, 1000), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('save an older partner reply as a confirmed private memory', (
    tester,
  ) async {
    final folder = Directory.systemTemp.createTempSync('save-reply-');
    final db = Store.open(folder);
    addTearDown(() {
      db.close();
      folder.deleteSync(recursive: true);
    });
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final a = db.savePartner(null, {'name': '星遥', 'description': '朋友'});
    final s = db.newSession(a);
    final t = db.beginTurn(a, s, '今天去哪');
    db.finish(a, t, '我们去江边看晚霞吧。', 'complete');
    db.finish(a, db.beginTurn(a, s, '然后呢'), '沿河散步。', 'complete');
    await tester.pumpWidget(CompanionApp(store: db));
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tap(find.text('星遥'));
    await tap(find.byTooltip('更多操作').at(1));
    await tap(find.text('保存为记忆'));
    expect(db.memories(a).single['body'], '我们去江边看晚霞吧。');
    await tap(find.text('确认并保存'));
    expect(db.memories(a, confirmed: true).single['source_id'], t.assistantId);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'switch during streaming drops late output and restores only the owner draft',
    (tester) async {
      final folder = Directory.systemTemp.createTempSync('account-epoch-');
      final manager = ProfileManager(DataRoot(folder));
      await manager.initialize();
      addTearDown(() {
        manager.dispose();
        folder.deleteSync(recursive: true);
      });
      tester.view.physicalSize = const Size(920, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final first = manager.activeProfile(),
          second = await manager.createProfile(displayName: '另一个');
      final db = manager.store!;
      final id = db.savePartner(null, {'name': '星遥', 'description': '朋友'});
      final provider = db.saveProvider(
        name: '模拟',
        kind: '自定义',
        base: 'https://example.test/v1',
        reference: 'fixture',
        enabled: true,
        models: [CatalogModel('mock', enabled: true, window: 8192)],
      );
      db.assignModel(id, db.catalog(provider).single['id'] as int);
      FlutterSecureStorage.setMockInitialValues({
        db.dataRoot.secretKey('fixture'): 'test',
      });
      final client = _ControlledChat();
      await tester.pumpWidget(
        ProfileHost(
          manager: manager,
          builder: (store) => CompanionApp(store: store, client: client),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('星遥'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '在吗');
      await tester.tap(find.text('发送'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '只属于甲');
      await tester.pump();
      expect(client.requests, hasLength(1));
      Future<void> switchTo(String id) async {
        final switching = manager.switchProfile(id);
        await tester.pumpAndSettle();
        await switching;
        await tester.pumpAndSettle();
      }

      await switchTo(second.id);
      expect(client.cancellations, 1);
      client.replies.single.add('延迟结果');
      unawaited(client.replies.single.close());
      await tester.pumpAndSettle();
      expect(find.text('只属于甲'), findsNothing);
      expect(manager.store!.partners(), isEmpty);
      await switchTo(first.id);
      expect(manager.store!.draft(1), '只属于甲');
      expect(manager.store!.messages(id, 1).last['state'], 'interrupted');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('narrow drawer and live replies preserve the reading position', (
    tester,
  ) async {
    final folder = Directory.systemTemp.createTempSync('companion-reading-');
    final store = Store.open(folder);
    addTearDown(() {
      store.close();
      folder.deleteSync(recursive: true);
    });
    final partner = store.savePartner(null, {
      'name': '阿沐',
      'description': '自然。',
    });
    final model =
        store
                .catalog(
                  store.saveProvider(
                    name: '测试',
                    kind: '自定义',
                    base: 'https://example.test/v1',
                    reference: 'reading',
                    enabled: true,
                    models: [CatalogModel('mock', window: 8192, enabled: true)],
                  ),
                )
                .single['id']
            as int;
    store.assignModel(partner, model);
    final session = store.newSession(partner);
    for (var index = 0; index < 12; index++) {
      final turn = store.beginTurn(partner, session, '过往消息 $index');
      store.finish(partner, turn, '我在好好听。', 'complete');
    }
    FlutterSecureStorage.setMockInitialValues({'reading': 'fixture'});
    tester.view.physicalSize = const Size(750, 650);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final client = _ControlledChat();
    await tester.pumpWidget(CompanionApp(store: store, client: client));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('伙伴和会话'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('阿沐'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '想继续聊聊');
    await tester.tap(find.text('发送'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final scroller = find.byWidgetPredicate(
      (widget) => widget is ListView && widget.controller != null,
    );
    final controller = tester.widget<ListView>(scroller).controller!;
    controller.jumpTo(controller.position.maxScrollExtent - 240);
    await tester.pump();
    final viewport = tester.getRect(scroller).deflate(24);
    final anchor = find
        .byWidgetPredicate(
          (widget) =>
              widget is SelectableText &&
              (widget.data ?? '').startsWith('过往消息'),
        )
        .evaluate()
        .map((element) => find.byWidget(element.widget))
        .firstWhere((finder) => viewport.contains(tester.getCenter(finder)));
    final anchorText = tester.widget<SelectableText>(anchor).data!;
    final reading = find.widgetWithText(SelectableText, anchorText);
    final before = tester.getCenter(reading).dy;
    client.replies.single.add(List.filled(6, '这里继续显示新回复。').join('\n'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    expect(tester.getCenter(reading).dy, closeTo(before, 2));
    expect(find.text('回到最新'), findsOneWidget);
    await tester.tap(find.text('回到最新'));
    await tester.pump();
    await tester.pump();
    expect(controller.position.extentAfter, lessThan(2));
    unawaited(client.replies.single.close());
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'desktop creates partner, configures model, cancels and retries a chat',
    (tester) async {
      final folder = Directory.systemTemp.createTempSync('companion-widget-');
      final store = Store.open(folder);
      addTearDown(() {
        store.close();
        folder.deleteSync(recursive: true);
      });
      tester.view.physicalSize = const Size(1200, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      FlutterSecureStorage.setMockInitialValues({});
      final client = _ControlledChat();
      await tester.pumpWidget(CompanionApp(store: store, client: client));
      await tester.pumpAndSettle();
      expect(store.partners(), isEmpty);
      await tester.tap(find.widgetWithText(FilledButton, '创建伙伴'));
      await tester.pumpAndSettle();
      final textFields = find.byType(TextFormField);
      expect(textFields, findsNWidgets(2));
      const description = '温和，习惯用短句。\n\n和我一起长大，叫我小松。';
      await tester.enterText(textFields.at(0), '阿沐');
      await tester.enterText(textFields.at(1), description);
      await tester.tap(find.widgetWithText(FilledButton, '保存伙伴'));
      await tester.pumpAndSettle();
      final partner = store.partners().single['id'] as int;
      final session = store.sessions(partner).single['id'] as int;
      await tester.enterText(find.byType(TextField), '配置前的草稿');
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.text('选择聊天模型'));
      await tap(find.text('前往系统设置'));
      await tap(find.text('添加供应商'));
      await tester.enterText(
        find.byKey(const ValueKey('api-key')),
        'mock-only',
      );
      await tester.enterText(
        find.widgetWithText(TextField, '手动添加模型 ID'),
        'deepseek-flash',
      );
      await tap(find.text('添加模型'));
      await tap(find.text('保存供应商'));
      await tap(find.byTooltip('关闭'));
      expect(find.text('API Key'), findsNothing);
      await tap(find.byType(DropdownButtonFormField<int>));
      await tap(find.text('DeepSeek').last);
      await tap(find.text('deepseek-flash'));
      final model = store.model(store.partner(partner)!['model_id'] as int)!;
      expect(model['base'], 'https://api.deepseek.com');
      expect(model['model'], 'deepseek-flash');
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '配置前的草稿',
      );

      await tap(find.byTooltip('选择伙伴模型'));
      expect(find.text('API Key'), findsNothing);
      expect(find.textContaining('https://'), findsNothing);
      await tap(find.byTooltip('关闭'));
      await tap(find.text('返回首页'));
      await tap(find.text('系统设置'));
      await tap(find.byTooltip('管理供应商'));
      await tester.enterText(
        find.widgetWithText(TextField, 'API Base URL'),
        'https://example.test/v1',
      );
      await tap(find.text('保存供应商'));
      expect(find.textContaining('服务地址已更换'), findsOneWidget);
      expect(
        store.model(model['id'] as int)!['base'],
        'https://api.deepseek.com',
      );
      await tap(find.byTooltip('关闭').last);
      await tap(find.byTooltip('关闭'));
      await tap(find.text('继续最近的会话'));
      await tester.enterText(find.byType(TextField), '我对茉莉花茶过敏');
      await tester.tap(find.text('发送'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(client.requests.single.last['content'], '我对茉莉花茶过敏');
      expect(client.requests.single.first['content'], contains(description));
      expect(client.requests.single.first['content'], isNot(contains('茉莉花茶')));
      client.replies.single.add('收到');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('收到'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(client.cancellations, 1);
      expect(store.messages(partner, session).last['state'], 'cancelled');
      expect(store.messages(partner, session).last['body'], '收到');
      await tester.tap(find.text('重试'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      client.replies.last.add('好，我知道了。');
      unawaited(client.replies.last.close());
      await tester.pumpAndSettle();
      expect(store.messages(partner, session), hasLength(2));
      expect(store.messages(partner, session).last['body'], '好，我知道了。');
      expect(store.memories(partner), hasLength(1));

      await tester.enterText(find.byType(TextField), 'hello');
      await tester.tap(find.text('发送'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      const code = '@AfterAll\nstatic void clean() {\n  Demo.reset();\n}';
      client.replies.last.add(code);
      unawaited(client.replies.last.close());
      await tester.pumpAndSettle();
      expect(store.messages(partner, session).last['state'], 'failed');
      expect(store.messages(partner, session).last['body'], isEmpty);
      expect(find.text(code), findsNothing);
      await tester.tap(find.text('记忆'));
      await tester.pumpAndSettle();
      expect(find.textContaining('记忆隔离中'), findsOneWidget);
      await tester.tap(find.byTooltip('记忆管理'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byWidgetPredicate(
          (widget) =>
              widget is CheckedPopupMenuItem<String> &&
              widget.value == 'isolation',
        ),
      );
      await tester.pumpAndSettle();
      expect(store.partner(partner)!['memory_isolated'], 0);
      await tester.tap(find.text('待确认 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('宇宙'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('列表'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('审阅并确认'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认并保存'));
      await tester.pumpAndSettle();
      expect(
        store.memories(partner, confirmed: true).single['body'],
        '我对茉莉花茶过敏',
      );
      await tester.tap(find.widgetWithText(ChoiceChip, '已确认'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('查看来源'));
      await tester.pumpAndSettle();
      expect(find.text('正在查看记忆来源'), findsOneWidget);
      expect(
        find.widgetWithText(SelectableText, '我对茉莉花茶过敏').hitTestable(),
        findsOneWidget,
      );
      await tester.tap(find.text('回到最新'));
      await tester.pumpAndSettle();
      expect(find.text('正在查看记忆来源'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Plan 09 P1 #7: native install barrier cancels preparing _send awaiting vault.read and blocks new sends until recovery',
    (tester) async {
      final rootDir = Directory.systemTemp.createTempSync('astralis_nb_');
      final store = Store.open(rootDir);
      addTearDown(() {
        store.close();
        try {
          rootDir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final prov = store.saveProvider(
        name: 'Test',
        kind: 'openai_compatible',
        base: 'https://api.deepseek.com',
        reference: 'ref_nb',
        enabled: true,
        models: [
          CatalogModel(
            'm1',
            name: 'm1',
            enabled: true,
            source: 'manual',
            fetchedAt: 1,
          ),
        ],
      );
      final modelId = store.catalog(prov).first['id'] as int;
      final partner = store.savePartner(null, {
        'name': '星澜测试',
        'description': 'desc',
      });
      store.assignModel(partner, modelId);
      final session = store.newSession(partner);
      final client = _ControlledChat();

      final vaultGate = Completer<String?>();
      final vaultEntered = Completer<void>();
      final gatedVault = _GatedSecureStorage(vaultEntered, vaultGate);

      Future<void> Function()? beforeHook;
      Future<void> Function()? failedHook;

      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        CompanionApp(
          store: store,
          client: client,
          vaultOverride: gatedVault,
          registerInstallHooks: (before, failed) {
            beforeHook = before;
            failedHook = failed;
          },
        ),
      );
      await tester.pumpAndSettle();
      if (find.byType(TextField).evaluate().isEmpty) {
        final resume = find.text('继续最近的会话');
        await tester.tap(resume.evaluate().isNotEmpty ? resume.first : find.text('星澜测试').first);
        await tester.pumpAndSettle();
      }

      // Start preparing a send that suspends inside vault.read(...)
      await tester.enterText(find.byType(TextField), '准备中被拦截');
      await tester.tap(find.text('发送'));
      for (var i = 0; i < 10 && !vaultEntered.isCompleted; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(vaultEntered.isCompleted, isTrue, reason: 'vault.read should have started');
      expect(beforeHook, isNotNull);

      // Trigger install barrier BEFORE vault.read resolves
      await beforeHook!();
      await tester.pump(const Duration(milliseconds: 20));

      // Now let vault.read resolve -> preparing send MUST NOT write to Store
      vaultGate.complete('sk-synthetic');
      await tester.pump(const Duration(milliseconds: 50));
      expect(store.messages(partner, session), isEmpty);
      expect(client.requests, isEmpty);

      // Sending while locked is blocked
      await tester.enterText(find.byType(TextField), '锁定时发送');
      await tester.tap(find.text('发送'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(store.messages(partner, session), isEmpty);

      // Recover after failed install -> sending works again
      await failedHook!();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.enterText(find.byType(TextField), '恢复后发送');
      await tester.tap(find.text('发送'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(store.messages(partner, session), hasLength(2));
      client.replies.last.add('收到啦');
      unawaited(client.replies.last.close());
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
  );

  testWidgets(
    'Plan 09 Round 3 P1 #7: CompanionApp installBarrier overlay freezes entire Navigator UI during update install',
    (tester) async {
      final rootDir = Directory.systemTemp.createTempSync('astralis_ui_barrier_');
      final store = Store.open(rootDir);
      addTearDown(() {
        store.close();
        try {
          rootDir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final barrier = ValueNotifier<bool>(false);
      addTearDown(barrier.dispose);
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        CompanionApp(
          store: store,
          client: _ControlledChat(),
          installBarrier: barrier,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('正在安全准备安装更新，请稍候…'), findsNothing);

      barrier.value = true;
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('正在安全准备安装更新，请稍候…'), findsOneWidget);
      final abs = tester.widget<AbsorbPointer>(
        find.byWidgetPredicate((w) => w is AbsorbPointer && w.absorbing).first,
      );
      expect(abs.absorbing, isTrue);

      barrier.value = false;
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('正在安全准备安装更新，请稍候…'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
  );
}

class _GatedSecureStorage extends FlutterSecureStorage {
  _GatedSecureStorage(this.entered, this.gate);
  final Completer<void> entered;
  final Completer<String?> gate;
  int _reads = 0;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _reads++;
    if (_reads == 1) {
      if (!entered.isCompleted) entered.complete();
      return gate.future;
    }
    return 'sk-synthetic';
  }
}
