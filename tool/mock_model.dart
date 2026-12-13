import 'dart:convert';
import 'dart:io';

Future<void> main() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 8787);
  stdout.writeln('测试 API 前缀 http://127.0.0.1:8787/v1');
  await for (final request in server) {
    try {
      final response = request.response;
      if (request.method == 'GET' && request.uri.path == '/v1/models') {
        response.headers.contentType = ContentType.json;
        response.write(
          jsonEncode({
            'data': [
              for (final id in [
                'mock',
                'mock-401',
                'mock-429',
                'mock-disconnect',
                'mock-slow',
              ])
                {
                  'id': id,
                  'capabilities': {'text': true, 'streaming': true},
                },
            ],
          }),
        );
        await response.close();
        continue;
      }
      if (request.method != 'POST' ||
          request.uri.path != '/v1/chat/completions') {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        continue;
      }
      final payload =
          jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      stdout.writeln(
        jsonEncode({
          'model': payload['model'],
          'messages': payload['messages'],
        }),
      );
      final model = payload['model'];
      if (model == 'mock-401' || model == 'mock-429') {
        response.statusCode = model == 'mock-401' ? 401 : 429;
      } else {
        response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        response.bufferOutput = false;
        final first = utf8.encode(
          'data: {"choices":[{"delta":{"content":"收到。"}}]}\n\n',
        );
        final boundary = first.indexOf(0xe6) + 1;
        response.add(first.sublist(0, boundary));
        await response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        response.add(first.sublist(boundary));
        await response.flush();
        if (model != 'mock-disconnect') {
          await Future<void>.delayed(
            Duration(milliseconds: model == 'mock-slow' ? 5000 : 150),
          );
          response.add(
            utf8.encode(
              'data: {"choices":[{"delta":{"content":"可以接着聊。"}}]}\n\ndata: [DONE]\n\n',
            ),
          );
        }
      }
      await response.close();
    } on HttpException {
      // The desktop client may cancel a request while the mock is sending.
    } on FormatException {
      request.response.statusCode = HttpStatus.badRequest;
      await request.response.close();
    }
  }
}
