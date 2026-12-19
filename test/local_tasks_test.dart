import 'dart:convert';
import 'dart:io';

import 'package:companion/store.dart';
import 'package:companion/chat.dart';
import 'package:companion/local_files.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'directory_fixture.dart';

void main() {
  late Directory dir, root;
  late Store db;
  late int partner, session, grant;
  late ToolRuntime engine;
  setUp(() {
    dir = memoryTestDirectory('scope-');
    root = Directory(p.join(dir.path, '项目Demo'))..createSync();
    db = Store.open(dir);
    partner = db.savePartner(null, {'name': 'A', 'description': '朋友'});
    session = db.newSession(partner);
    final provider = db.saveProvider(
      name: '模拟',
      kind: '自定义',
      base: 'https://example.test/v1',
      reference: 'fixture',
      enabled: true,
      models: [CatalogModel('alpha', enabled: true)],
    );
    db.assignModel(partner, db.catalog(provider).single['id'] as int);
    engine = db.tools;
    engine.authorize(root.path, 'files');
    grant = engine.resources.first['id'] as int;
    engine.setEnabled(true);
    engine.configure(Capability.files, on: true, demoScope: false);
  });
  tearDown(() {
    db.close();
    dir.deleteSync(recursive: true);
  });
  Future<String> run(
    String tool,
    Map<String, dynamic> args, {
    bool accept = true,
    void Function()? prompt,
    String input = '测试',
  }) async {
    final turn = db.beginTurn(partner, session, input);
    try {
      return await engine.execute(
        engine.selectTask(partner, grant)!,
        turn.assistantId,
        tool,
        args,
        report: (_) {},
        approve: (target, stop) async {
          prompt?.call();
          return accept;
        },
      );
    } finally {
      db.finish(partner, turn, '结束', 'complete');
    }
  }

  test(
    'directory recall ignores Windows path casing and keeps the source',
    () async {
      final source = engine.selectTask(partner, grant)!.root;
      final typed = source.toLowerCase();
      expect(typed, isNot(source));
      await run('list_files', {'path': ''}, input: '查看 $typed 目录');
      db.writeMemoryTurn(
        partner,
        session,
        '把目前知道的写入记忆',
        activeDirectory: typed,
        entries: const ['线性代数/'],
      );
      final body = db.recallMemories(partner).single['body'];
      expect(body, contains(source));
      expect(body, contains('线性代数'));
    },
  );
  test('directory recall skips sensitive numeric identifiers', () async {
    final folder = Directory(p.join(root.path, 'scope-f3339242'))..createSync();
    await run('list_files', {
      'path': 'scope-f3339242',
    }, input: '查看 ${folder.path} 目录');
    expect(engine.runs().single['decision'], '已完成');
    db.writeMemoryTurn(
      partner,
      session,
      '把目前知道的写入记忆',
      activeDirectory: folder.path,
      entries: const ['线性代数/'],
    );
    expect(db.memories(partner), isEmpty);
  });

  test('one-shot approval expires and cannot be replayed', () async {
    engine.setPartner(partner, PermissionMode.ask, {});
    final turn = db.beginTurn(partner, session, '查看目录');
    final task = engine.selectTask(partner, grant)!;
    Future<String> attempt() => engine.execute(
      task,
      turn.assistantId,
      'list_files',
      {'path': ''},
      report: (_) {},
      timeout: const Duration(milliseconds: 20),
      approve: (_, stop) => stop.then((_) => true),
    );
    await expectLater(attempt(), throwsA(isA<LocalFailure>()));
    expect(engine.runs().single['decision'], '已超时');
    await expectLater(attempt(), throwsA(isA<LocalFailure>()));
    expect(engine.runs(), hasLength(1));
  });
  test('text access, citation, permission gates and revocation', () async {
    File(p.join(root.path, '周记.md')).writeAsStringSync('晴天\n去看海');
    File(p.join(root.path, 'private.txt'))
        .writeAsStringSync('password = example');
    expect(await run('list_files', {'path': ''}), contains('周记.md'));
    expect(await run('read_text', {'path': '周记.md'}), contains('晴天'));
    expect(
      db.messages(partner, session).last['tool_source'],
      contains('周记.md'),
    );
    expect(
      await run('find_files', {'path': '', 'query': '周记'}),
      contains('周记.md'),
    );
    expect(
      await run('search_text', {'path': '', 'query': '看海'}),
      contains('周记.md:2'),
    );
    for (final name in [
      '../out.md',
      'C:/outside.md',
      '\\\\server\\file.md',
      'a:ads.txt',
      '.git/config',
      'private.txt',
      'web/../x.md',
      'password.txt',
      'Chrome/User Data/x.txt',
    ]) {
      await expectLater(
        run('read_text', {'path': name}),
        throwsA(isA<LocalFailure>()),
      );
    }
    await expectLater(run('git_status', {}), throwsA(isA<LocalFailure>()));
    await expectLater(
      run('list_files', {'path': '', 'args': 'extra'}),
      throwsA(isA<LocalFailure>()),
    );
    engine.setPartner(partner, PermissionMode.ask, {});
    await expectLater(
      run('list_files', {'path': ''}, accept: false),
      throwsA(isA<LocalFailure>()),
    );
    await expectLater(
      run('read_text', {'path': '周记.md'}, prompt: () => engine.revoke(grant)),
      throwsA(isA<LocalFailure>()),
    );
    expect(engine.selectTask(partner, grant), isNull);
    expect(engine.runs().toString(), isNot(contains('晴天')));
  });
  test(
    'result can trigger a private task notice, with no tool output copied',
    () async {
      db.option('enabled', 1);
      db.option('task', 1);
      File(p.join(root.path, 'note.md')).writeAsStringSync('private note body');
      await run('read_text', {'path': 'note.md'});
      expect(db.rules.single['kind'], 'task');
      expect(db.rules.single['body'], isNot(contains('private note body')));
    },
  );
  test('directory junction and replaced grant are not followed', () async {
    final outside = Directory(p.join(dir.path, 'other'))..createSync();
    File(p.join(outside.path, 'outside.md')).writeAsStringSync('outside');
    // A junction works on Windows without symlink privileges.
    final made = await Process.run(
      p.join(Platform.environment['SystemRoot']!, 'System32', 'cmd.exe'),
      ['/d', '/c', 'mklink', '/J', 'link', '..\\other'],
      workingDirectory: root.path,
    );
    expect(made.exitCode, 0);
    final link = Link(p.join(root.path, 'link'));
    await expectLater(
      run('read_text', {'path': 'link/outside.md'}),
      throwsA(isA<LocalFailure>()),
    );
    link.deleteSync();
    final path = root.path;
    root.renameSync('${path}_old');
    Directory(path).createSync();
    await expectLater(
      run('list_files', {'path': ''}),
      throwsA(isA<LocalFailure>()),
    );
  });
  test(
    'repository templates use the installed binary and fixed arguments',
    () async {
      final git = gitBinary();
      if (git == null) {
        markTestSkipped('Git for Windows not installed');
        return;
      }
      expect(
        (await Process.run(git, [
          'init',
          '-q',
        ], workingDirectory: root.path)).exitCode,
        0,
      );
      File(p.join(root.path, 'note.md')).writeAsStringSync('draft');
      engine.configure(Capability.commands, on: true, demoScope: false);
      for (final key in gitTemplates.keys) {
        engine.authorize(root.path, key);
        grant = engine.resources.last['id'] as int;
        await expectLater(
          run(key, {'args': '-v'}),
          throwsA(isA<LocalFailure>()),
        );
        expect(
          await run(key, {}),
          key == 'git_status' ? contains('note.md') : contains('没有变更'),
        );
      }
    },
  );
  test('only a complete native call can return one tool result to the same endpoint', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final bodies = <Map>[];
    server.listen((request) async {
      final obj = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      bodies.add(obj);
      request.response.headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      );
      void chunk(Map delta, String? end) => request.response.write(
        'data: ${jsonEncode({
          'choices': [
            {'delta': delta, 'finish_reason': end},
          ],
        })}\n\n',
      );
      if (obj['tools'] != null) {
        chunk({
          'tool_calls': [
            {
              'index': 0,
              'id': 'call_1',
              'type': 'function',
              'function': {'name': 'read_text', 'arguments': '{"path":'},
            },
          ],
        }, null);
        chunk({
          'tool_calls': [
            {
              'index': 0,
              'function': {'arguments': '"a.md"}'},
            },
          ],
        }, 'tool_calls');
      } else {
        chunk({'content': '收到文件'}, 'stop');
      }
      request.response.write('data: [DONE]\n\n');
      await request.response.close();
    });
    final task = engine.selectTask(partner, grant)!;
    File(p.join(root.path, 'a.md')).writeAsStringSync('示例正文');
    final output = await const OpenAiClient(allowLoopback: true)
        .stream(
          base: 'http://127.0.0.1:${server.port}/v1',
          model: 'mock',
          secret: '',
          messages: [
            {'role': 'user', 'content': '读 a.md'},
          ],
          task: NativeToolRequest(
            task.definitions,
            (name, args) => run(name, args),
            () => true,
          ),
        )
        .join();
    expect(output, '收到文件');
    expect(bodies, hasLength(2));
    expect(bodies.last['messages'].last['role'], 'tool');
    expect(bodies.last['messages'].last['content'], '示例正文');
    expect(bodies.last.containsKey('tools'), false);
  });

  test('one-time folder can be used without creating a stored grant', () async {
    engine.revoke(grant);
    final task = engine.selectFolderOnce(partner, root.path);
    expect(engine.resources, isEmpty);
    expect(engine.valid(task), isTrue);
    final turn = db.beginTurn(partner, session, '查看');
    final value = await engine.execute(
      task,
      turn.assistantId,
      'list_files',
      {'path': ''},
      approve: (_, _) async =>
          fail('Full mode should not prompt for this selection'),
      report: (_) {},
    );
    expect(value, isNotEmpty);
    engine.setEnabled(false);
    expect(engine.valid(task), isFalse);
  });
}
