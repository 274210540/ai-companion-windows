import 'dart:convert';
import 'dart:io';

import 'package:companion/auto_tools.dart';
import 'package:companion/bridge.dart';
import 'package:companion/chat.dart';
import 'package:companion/local_files.dart';
import 'package:companion/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
    'Windows paths, redirected folders, negations and interactive intents',
    () {
      expect(typedWindowsPath(r'帮我看看 D:\重庆大学 目录'), r'D:\重庆大学');
      expect(typedWindowsPath(r'看看D:\重庆大学里有什么？'), r'D:\重庆大学');
      expect(typedWindowsPath(r'查看 “E:\研讨 1\测试目录” 的内容'), r'E:\研讨 1\测试目录');
      expect(typedWindowsPath(r'查看 E:\测试目录'), r'E:\测试目录');
      expect(typedWindowsPath(r'D:\a 和 D:\b'), isNull);
      expect(
        familiarFolder('看看桌面上有什么', resolve: (s) => 'E:\\$s'),
        r'E:\Desktop',
      );
      expect(familiarFolder('看看d盘'), 'D:\\');
      expect(interactiveIntent('帮我看一下屏幕'), Capability.screen);
      expect(interactiveIntent('切换到另一个窗口'), Capability.desktop);
      expect(interactiveIntent('打开 https://example.org'), Capability.browser);
      expect(interactiveIntent('打开终端'), Capability.commands);
      expect(interactiveIntent('开始听写'), Capability.mic);
      for (final question in [
        '不要开始录音',
        '如何打开终端',
        '明早提醒我打开浏览器',
        '禁止截图',
        '别去看看屏幕',
        '怎么打开麦克风',
        '查看 D:\\截图',
      ]) {
        expect(interactiveIntent(question), isNull, reason: question);
      }
    },
  );

  late Directory dir, root;
  late Store db;
  late int partner, session, model;
  late Turn turn;
  late AutoTools auto;
  ChatFolder? folder;
  int asks = 0;
  bool accept = false;
  setUp(() {
    dir = Directory('build').absolute.createTempSync('smart-');
    root = Directory(p.join(dir.path, '重庆大学'))..createSync();
    File(p.join(root.path, '课程.pdf')).writeAsBytesSync([255, 0, 1]);
    File(p.join(root.path, '说明.log')).writeAsStringSync('晴朗');
    File(p.join(root.path, 'README')).writeAsStringSync('没有后缀');
    File(p.join(root.path, '.env')).writeAsStringSync('never');
    db = Store.open(dir);
    partner = db.savePartner(null, {'name': 'A', 'description': '朋友'});
    session = db.newSession(partner);
    model =
        db
                .catalog(
                  db.saveProvider(
                    name: '模拟',
                    kind: '自定义',
                    base: 'https://example.test/v1',
                    reference: 'fixture',
                    enabled: true,
                    models: [CatalogModel('alpha', enabled: true)],
                  ),
                )
                .single['id']
            as int;
    db.assignModel(partner, model);
    asks = 0;
    accept = false;
    folder = null;
  });
  tearDown(() {
    db.close();
    dir.deleteSync(recursive: true);
  });
  Future<NativeToolRequest?> start(String input, {bool native = true}) {
    turn = db.beginTurn(partner, session, input);
    auto = AutoTools(
      db,
      partner,
      turn,
      {
        ...db.model(model)!,
        if (!native) 'capabilities': '{"tool_calling":false}',
      },
      input,
      previous: folder,
      current: () => true,
      report: (_) {},
      approve: (_, _, _) async {
        asks++;
        return accept;
      },
      remember: (f) => folder = f,
      budget: 8000,
    );
    return auto.prepare();
  }

  void end() {
    auto.stop();
    db.finish(partner, turn, '结束', 'complete');
  }

  test('streaming model receives a database-backed memory receipt', () async {
    const input = '我每周三都去攀岩';
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final requests = <Map>[];
    server.listen((req) async {
      final data = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      requests.add(data);
      req.response.headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      );
      final call = requests.length == 1;
      final delta = call
          ? {
              'tool_calls': [
                {
                  'index': 0,
                  'type': 'function',
                  'id': 'm1',
                  'function': {
                    'name': 'remember_facts',
                    'arguments': jsonEncode({
                      'quotes': [input],
                    }),
                  },
                },
              ],
            }
          : {'content': '下次聊攀岩时我会记得。'};
      final payload = jsonEncode({
        'choices': [
          {'delta': delta, 'finish_reason': call ? 'tool_calls' : 'stop'},
        ],
      });
      req.response.write('data: $payload\n\ndata: [DONE]\n\n');
      await req.response.close();
    });
    final result = await const OpenAiClient(allowLoopback: true)
        .stream(
          base: 'http://127.0.0.1:${server.port}/v1',
          model: 'mock',
          secret: '',
          messages: [
            {'role': 'system', 'content': '测试'},
            {'role': 'user', 'content': input},
          ],
          task: await start(input),
        )
        .join();
    expect(result, '下次聊攀岩时我会记得。');
    expect(requests, hasLength(2));
    expect(requests.last['messages'].last['content'], contains('我记住了1条'));
    expect(db.recallMemories(partner).single['body'], input);
    end();
    db.learn(partner, turn);
    expect(db.memories(partner), hasLength(1));
  });
  test('model writes only exact durable first-person quotes without computer access', () async {
    db.tools.setEnabled(false);
    const original = '我每周三都去攀岩';
    final memory = (await start(original))!;
    expect(memory.tools, hasLength(1));
    expect(jsonEncode(memory.tools), contains('remember_facts'));
    final receipt = await memory.run('remember_facts', {
      'quotes': [original, '我是大一学生'],
    });
    expect(receipt, contains('记住了1条'));
    expect(db.recallMemories(partner).single['body'], original);
    expect(db.recallMemories(partner).single['evidence_id'], turn.userId);
    end();
    final guessed = (await start('我刚刚吃了饭'))!;
    await guessed.run('remember_facts', {
      'quotes': ['我刚刚吃了饭', '我喜欢米饭'],
    });
    expect(db.memories(partner), hasLength(1));
    end();
    final stale = (await start('我每周三都去游泳'))!;
    db.clearMemories(partner);
    await expectLater(
      stale.run('remember_facts', {
        'quotes': ['我每周三都去游泳'],
      }),
      throwsA(isA<LocalFailure>()),
    );
    expect(db.memories(partner), isEmpty);
    end();
    expect(await start('不要记住，我喜欢游泳'), isNull);
  });
  test(
    'direct listing and reading work without grants or native tools',
    () async {
      final req = await start('查看 ${root.path} 目录', native: false);
      expect(req!.contextData, contains('课程.pdf'));
      expect(req.contextData, isNot(contains('.env')));
      expect(db.tools.resources, isEmpty);
      expect(folder!.active(db.tools, partner, session), isTrue);
      expect(folder!.active(db.tools, partner, session + 1), isFalse);
      expect(folder!.active(db.tools, partner + 1, session), isFalse);
      expect(
        db.messages(partner, session).last['tool_source'],
        contains('重庆大学'),
      );
      end();
      expect(
        (await start('读一下 "${root.path}\\README"', native: false))!.contextData,
        contains('没有后缀'),
      );
      expect(asks, 0);
      end();
      await expectLater(
        start('读取 ${root.path}\\课程.pdf'),
        throwsA(isA<LocalFailure>()),
      );
    },
  );
  test('PowerShell checks full command, cancellation and closed folders stop access', () async {
    final command = (await start('用 PowerShell 查一下本机时间'))!;
    await expectLater(
      command.run('run_powershell', {'command': 'Get-Date'}),
      throwsA(isA<DeviceFailure>()),
    );
    expect(asks, 1);
    end();
    await start('查看 ${root.path} 目录');
    end();
    final next = (await start('帮我查找刚才目录里的文件'))!;
    folder!.closed = true;
    await expectLater(
      next.run('find_files', {'path': '', 'query': '课程'}),
      throwsA(isA<LocalFailure>()),
    );
  });
  test(
    'direct Git status works without a template grant in full mode',
    () async {
      final git = gitBinary();
      if (git == null) {
        markTestSkipped('Git for Windows unavailable');
        return;
      }
      expect(
        (await Process.run(git, [
          'init',
          '-q',
        ], workingDirectory: root.path)).exitCode,
        0,
      );
      final req = (await start('看看 ${root.path} 的 git status'))!;
      expect(req.contextData, contains('README'));
      expect(db.tools.resources, isEmpty);
      expect(asks, 0);
    },
  );
  test(
    'literal PowerShell is presented exactly once without native model support',
    () async {
      await expectLater(
        start('执行 PowerShell：Get-Date', native: false),
        throwsA(isA<DeviceFailure>()),
      );
      expect(asks, 1);
      end();
      db.tools.setPartner(partner, PermissionMode.full, {'commands'});
      await expectLater(
        start('运行 PowerShell: Get-Date', native: false),
        throwsA(isA<ChatProblem>()),
      );
      expect(asks, 1);
    },
  );
  test('follow-up stays in the same folder and stops on revocation', () async {
    await start('看看${root.path}里面有什么');
    end();
    final req = (await start('再读一下刚才目录里的说明.log'))!;
    expect(req.contextData, contains('晴朗'));
    expect(asks, 0);
    await expectLater(
      req.run('read_text', {'path': '说明.log'}),
      throwsA(isA<LocalFailure>()),
    );
    end();
    final next = (await start('再读取上面那份说明'))!;
    db.tools.setPartner(partner, PermissionMode.full, {'files'});
    expect(folder!.active(db.tools, partner, session), isFalse);
    await expectLater(
      next.run('read_text', {'path': '说明.log'}),
      throwsA(isA<ChatProblem>()),
    );
    end();
    await expectLater(start('看看 ${root.path}'), throwsA(isA<ChatProblem>()));
  });
  test(
    'ask mode can decline, review can list, uncertain paths need approval',
    () async {
      db.tools.setPartner(partner, PermissionMode.ask, {});
      await expectLater(start('查看 ${root.path}'), throwsA(isA<LocalFailure>()));
      expect(asks, 1);
      expect(folder, isNull);
      end();
      db.tools.setPartner(partner, PermissionMode.review, {});
      expect((await start('查看 ${root.path}'))!.contextData, contains('课程.pdf'));
      expect(asks, 1);
      end();
      await expectLater(start('再读一下说明.log'), throwsA(isA<LocalFailure>()));
      expect(asks, 2);
      end();
      folder = null;
      db.tools.setPartner(partner, PermissionMode.full, {'commands'});
      final uncertain = (await start('可以帮我整理资料吗'))!;
      expect(jsonEncode(uncertain.tools), isNot(contains('run_powershell')));
      await expectLater(
        uncertain.run('list_files', {'path': root.path}),
        throwsA(isA<LocalFailure>()),
      );
      expect(asks, 3);
    },
  );
  test(
    'no tools for examples, ambiguous path, greeting or disabled system',
    () async {
      for (final input in ['你好', '不要读取 ${root.path}', '如何查看 ${root.path} 目录']) {
        expect(await start(input), isNull);
        end();
      }
      await expectLater(start(r'查看 D:\a 和 E:\b'), throwsA(isA<ChatProblem>()));
      end();
      db.tools.setEnabled(false);
      expect(await start('查看 ${root.path}'), isNull);
    },
  );
  test('SSE tool call returns only local result, unsupported tool retries plain chat', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final bodies = <Map>[];
    server.listen((request) async {
      final obj = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      bodies.add(obj);
      if (bodies.length == 3) {
        request.response.statusCode = 400;
        request.response.write('{"error":{"message":"tools unsupported"}}');
      } else {
        request.response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        final call = bodies.length == 1;
        final delta = call
            ? {
                'tool_calls': [
                  {
                    'index': 0,
                    'id': 'c1',
                    'type': 'function',
                    'function': {
                      'name': 'find_files',
                      'arguments': '{"path":"","query":"课程"}',
                    },
                  },
                ],
              }
            : {'content': '收到'};
        final chunk = jsonEncode({
          'choices': [
            {'delta': delta, 'finish_reason': call ? 'tool_calls' : 'stop'},
          ],
        });
        request.response.write('data: $chunk\n\ndata: [DONE]\n\n');
      }
      await request.response.close();
    });
    Future<String> reply(String input) async =>
        const OpenAiClient(allowLoopback: true)
            .stream(
              base: 'http://127.0.0.1:${server.port}/v1',
              model: 'mock',
              secret: '',
              messages: [
                {'role': 'system', 'content': '测试'},
                {'role': 'user', 'content': input},
              ],
              task: await start(input),
            )
            .join();
    expect(await reply('查找 ${root.path} 里的课程'), '收到');
    expect(bodies[1]['messages'].last['content'], '课程.pdf');
    expect(bodies[1]['tools'], isNull);
    end();
    expect(await reply('今天可以做点什么呀'), '收到');
    expect(jsonEncode(bodies[2]['tools']), contains('run_powershell'));
    expect(bodies[3]['tools'], isNull);
    expect(auto.used, isFalse);
  });
}
