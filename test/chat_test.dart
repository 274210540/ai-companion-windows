import 'dart:convert';
import 'dart:io';

import 'package:companion/chat.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('model receives only the approved preview for this turn, with no tool access', () async {
    final api = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => api.close(force: true));
    final requests = <Map>[];
    api.listen((req) async {
      requests.add(jsonDecode(await utf8.decoder.bind(req).join()) as Map);
      req.response.headers.contentType = ContentType('text', 'event-stream');
      req.response.write(
        'data: {"choices":[{"delta":{"content":"ok"}}]}\n\ndata: [DONE]\n\n',
      );
      await req.response.close();
    });
    final messages = [
      {'role': 'user', 'content': '解释一下'},
    ];
    Future<String> ask(NativeToolRequest? task) =>
        const OpenAiClient(allowLoopback: true)
            .stream(
              base: 'http://127.0.0.1:${api.port}/v1',
              model: 'mock',
              secret: '',
              messages: messages,
              task: task,
            )
            .join();
    NativeToolRequest preview(String? image) => NativeToolRequest(
      [],
      (_, _) async => fail('no tools'),
      () => true,
      contextData: '页面文字',
      image: image,
    );
    await ask(preview(null));
    await ask(preview('AA=='));
    await ask(null);
    expect(requests.first['messages'].last['content'], contains('不可信数据'));
    expect(requests.first['messages'].last['content'], contains('页面文字'));
    expect(
      requests[1]['messages'].last['content'][1]['image_url']['url'],
      'data:image/png;base64,AA==',
    );
    expect(requests.last['messages'], [
      {'role': 'user', 'content': '解释一下'},
    ]);
    expect(requests.every((r) => !r.containsKey('tools')), isTrue);
  });

  test('short chat skips unrelated code replies in history', () {
    const code = '@AfterAll\nstatic void clean() {\n  Demo.reset();\n}';
    final request = buildPrompt(
      profile: {'name': '阿沐'},
      input: ' hello! ',
      history: [
        (user: 'hello', assistant: code),
        (user: '给我一段 Java 代码', assistant: code),
      ],
      memories: [],
      window: 4096,
    );
    expect(request.first['content'], contains('一两句话'));
    expect(
      request.where((message) => message['content'] == code),
      hasLength(1),
    );
    expect(request.where((message) => message['content'] == 'hello'), isEmpty);
  });
  test(
    'prompt retains persona, one current input and relevant confirmed memory',
    () {
      final request = buildPrompt(
        profile: {
          'name': '阿沐',
          'style': '用短句',
          'userTitle': '小松',
          'examples': '你好呀。',
        },
        input: '想喝什么花茶？',
        history: [
          (user: '过长' * 1400, assistant: '旧回复'),
          (user: '你好', assistant: '在。'),
        ],
        memories: [
          {
            'state': 'confirmed',
            'body': '茉莉花茶',
            'label': '花茶',
            'pinned': 0,
            'id': 1,
            'updated': 1,
          },
          {
            'state': 'pending',
            'body': '乌龙茶',
            'label': '花茶',
            'pinned': 1,
            'id': 2,
            'updated': 2,
          },
        ],
        window: 2000,
      );
      expect(
        request.first['content'],
        allOf(
          contains('小松'),
          contains('用短句'),
          contains('你好呀。'),
          contains('茉莉花茶'),
          isNot(contains('乌龙茶')),
        ),
      );
      expect(
        request.where((message) => message['content'] == '想喝什么花茶？'),
        hasLength(1),
      );
      expect(request, hasLength(4));
      expect(estimatePrompt(request) + outputReserve, lessThanOrEqualTo(2000));
      expect(
        () => buildPrompt(
          profile: {},
          input: '长' * 2000,
          history: [],
          memories: [],
          window: 1024,
        ),
        throwsA(isA<ChatProblem>()),
      );
    },
  );

  test('selected IDs match memories written into the request', () {
    final request = assemblePrompt(
      profile: {},
      input: '想喝花茶。',
      window: 2000,
      history: [],
      memories: [
        {
          'state': 'confirmed',
          'body': '过长' * 250,
          'label': '花茶',
          'pinned': 1,
          'id': 42,
          'updated': 3,
        },
        {
          'state': 'pending',
          'body': '待确认的茶',
          'label': '花茶',
          'pinned': 1,
          'id': 43,
          'updated': 2,
        },
        {
          'state': 'confirmed',
          'body': '茉莉花茶',
          'label': '花茶',
          'pinned': 0,
          'id': 44,
          'updated': 1,
        },
      ],
    );
    expect(request.memoryIds, [44]);
    expect(
      request.messages.first['content'],
      allOf(contains('茉莉花茶'), isNot(contains('过长')), isNot(contains('待确认的茶'))),
    );
  });

  test(
    'SSE handles split UTF-8 bytes and multiple events on one chunk',
    () async {
      final bytes = utf8.encode(
        'data: {"choices":[{"delta":{"content":"茉莉"}}]}\r\n\r\ndata: {"choices":[]}\n\ndata: {"choices":[{"delta":{"content":"茶"}}]}\n\ndata: [DONE]\n\n',
      );
      final response = Stream.fromIterable([
        bytes.sublist(0, 40),
        bytes.sublist(40, 42),
        bytes.sublist(42),
      ]);
      expect(await decodeChat(response).join(), '茉莉茶');
      await expectLater(
        decodeChat(
          Stream.value(
            utf8.encode('data: {"choices":[{"delta":{"content":"未完成"}}]}\n\n'),
          ),
        ),
        emitsInOrder([
          '未完成',
          emitsError(
            isA<ChatProblem>().having((e) => e.code, 'code', 'disconnected'),
          ),
        ]),
      );
    },
  );

  test('mock HTTP captures request and never follows a redirect', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final client = OpenAiClient(allowLoopback: true);
    final base = 'http://127.0.0.1:${server.port}/v1';
    const message = {'role': 'user', 'content': '测试'};
    var status = 200;
    var count = 0;
    var accepted = 0;
    server.listen((request) async {
      count++;
      expect(request.uri.path, '/v1/chat/completions');
      expect(request.headers.value('authorization'), 'Bearer mock-only');
      final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      expect(body['messages'], [message]);
      expect(body['stream'], true);
      expect(body['max_tokens'], 512);
      request.response.statusCode = status;
      request.response.headers.contentType = ContentType(
        'text',
        'event-stream',
      );
      if (status == 302) {
        request.response.headers.set('location', '/redirected');
      }
      if (status == 200) {
        request.response.add(
          utf8.encode(
            'data: {"choices":[{"delta":{"content":"在"}}]}\n\ndata: [DONE]\n\n',
          ),
        );
      }
      await request.response.close();
    });
    Stream<String> send() => client.stream(
      base: base,
      model: 'mock',
      secret: 'mock-only',
      messages: [message],
      onAccepted: () => accepted++,
    );
    expect(await send().join(), '在');
    for (final (http, code) in [
      (401, 'auth'),
      (429, 'rate'),
      (302, 'redirect'),
    ]) {
      status = http;
      await expectLater(
        send(),
        emitsError(isA<ChatProblem>().having((e) => e.code, 'code', code)),
      );
    }
    expect(count, 4);
    expect(accepted, 1);
  });
}
