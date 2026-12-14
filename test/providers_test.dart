import 'dart:convert';
import 'dart:io';

import 'package:companion/store.dart';
import 'package:companion/chat.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  test(
    'v2 backup is recoverable and only verified identical accounts merge',
    () async {
      final folder = Directory.systemTemp.createTempSync('upgrade-');
      addTearDown(() => folder.deleteSync(recursive: true));
      var store = Store.open(folder);
      final ids = [
        for (final name in ['月', '星', '海', '风'])
          store.savePartner(null, {'name': name, 'description': '朋友'}),
      ];
      store.setMemoryIsolation(ids.first, false);
      final session = store.newSession(ids.first);
      final turn = store.beginTurn(ids.first, session, '我喜欢读书');
      store.finish(ids.first, turn, '嗯。', 'complete');
      store.close();
      final db = sqlite3.open(p.join(folder.path, 'companion.sqlite3'));
      db.execute(
        'DROP TABLE queued_turns; DROP TABLE outbox; DROP TABLE drafts; DROP TABLE action_approvals; DROP TABLE tool_runs; DROP TABLE tool_permissions; DROP TABLE tool_global_settings; DROP TABLE partner_permissions; DROP TABLE memory_events; DROP TABLE memory_preferences; DROP TABLE profile_versions; DROP TABLE shared_memory_sources; DROP TABLE shared_memories; DROP TABLE shared_memory_settings; DROP VIEW partner_profiles; DROP TABLE partner_model_bindings; DROP TABLE provider_models; DROP TABLE api_providers; PRAGMA user_version=2;',
      );
      for (final id in ids) {
        db.execute(
          "INSERT INTO models(id,name,base,model,window,secret_ref) VALUES (?, '服务','https://example.test/v1',?,8192,?)",
          [id, id == 2 ? 'fast' : 'chat', 'ref$id'],
        );
        db.execute('UPDATE partners SET model_id=? WHERE id=?', [id, id]);
      }
      db.close();
      store = Store.open(folder);
      final snapshot = folder.listSync().singleWhere(
        (f) => f.path.endsWith('.bak'),
      );
      final backup = sqlite3.open(snapshot.path, mode: OpenMode.readOnly);
      expect(backup.select('PRAGMA user_version').single.values.single, 2);
      expect(backup.select('SELECT * FROM models'), hasLength(4));
      backup.close();
      await store.groupLegacyProviders(
        (ref) async => ref == 'ref4' ? 'distinct-test-key' : 'same-test-key',
      );
      expect(store.providers(), hasLength(2));
      for (final id in ids) {
        final model = store.model(store.partner(id)!['model_id'] as int)!;
        expect(model['model'], id == 2 ? 'fast' : 'chat');
        expect(model['secret_ref'], id == 4 ? 'ref4' : 'ref1');
      }
      expect(store.messages(ids.first, session), hasLength(2));
      expect(store.pendingMemoryCount(ids.first), 1);
      expect(store.partner(ids.first)!['memory_isolated'], 0);
      expect(store.partner(ids.last)!['memory_isolated'], 1);
      store.close();
      store = Store.open(folder);
      expect(store.providers(), hasLength(2));
      expect(store.partner(ids[2])!['model_id'], 1);
      store.close();
      expect(
        utf8.decode(
          File(p.join(folder.path, 'companion.sqlite3')).readAsBytesSync(),
          allowMalformed: true,
        ),
        isNot(contains('test-key')),
      );
    },
  );

  test(
    'disabled models cannot be sent to or rebound, deletion preserves chats',
    () {
      final folder = Directory.systemTemp.createTempSync('bind-');
      final store = Store.open(folder);
      addTearDown(() {
        store.close();
        folder.deleteSync(recursive: true);
      });
      final a = store.savePartner(null, {'name': 'A', 'description': '朋友'});
      final b = store.savePartner(null, {'name': 'B', 'description': '朋友'});
      final session = store.newSession(a);
      int save({int? provider, bool enabled = true, bool visible = true}) =>
          store.saveProvider(
            id: provider,
            base: 'https://example.test/v1',
            name: 'test',
            kind: '自定义',
            reference: 'ref',
            enabled: enabled,
            models: [
              CatalogModel('a', enabled: visible),
              CatalogModel('b', enabled: true),
            ],
          );
      final provider = save();
      final first = store.catalog(provider).first['id'] as int;
      final second = store.catalog(provider).last['id'] as int;
      store.assignModel(a, first);
      store.assignModel(b, second);
      save(provider: provider, visible: false);
      expect(store.model(first), isNull);
      expect(() => store.assignModel(b, first), throwsStateError);
      expect(store.model(second)!['model'], 'b');
      save(provider: provider, enabled: false);
      expect(store.model(second), isNull);
      save(provider: provider);
      expect(store.partner(a)!['model_id'], first);
      expect(store.partner(b)!['model_id'], second);
      store.deleteProvider(provider);
      expect(store.partner(a)!['model_id'], isNull);
      expect(store.partner(b)!['model_id'], isNull);
      expect(store.sessions(a).single['id'], session);
    },
  );

  test('catalog checks auth, distinguishes unavailable, empty and malformed results', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}/v1/';
    var status = 200;
    var body =
        '{"data":[{"id":"demo","capabilities":{"vision":true},"context_window":16384},{"id":"chat"}]}';
    server.listen((req) async {
      expect(req.uri.path, '/v1/models');
      expect(req.headers.value('authorization'), 'Bearer mock-key');
      req.response.statusCode = status;
      if (status == 302) req.response.headers.set('location', '/redirect');
      req.response.write(body);
      await req.response.close();
    });
    Future<List<CatalogModel>> fetch() =>
        const OpenAiCatalog(allowLoopback: true).fetch(base, 'mock-key');
    final models = await fetch();
    expect(models.first.window, 16384);
    expect(models.first.capabilities, {'vision': true});
    expect(models.last.capabilities, isEmpty);
    expect(models.last.enabled, isFalse);
    body = '{"data":[]}';
    expect(await fetch(), isEmpty);
    body = '{"data":[{"id":"mock-key"}]}';
    for (final (code, error) in [
      (200, 'catalog'),
      (401, 'auth'),
      (404, 'unsupported'),
      (302, 'redirect'),
      (429, 'rate'),
    ]) {
      status = code;
      await expectLater(
        fetch(),
        throwsA(
          isA<ChatProblem>()
              .having((e) => e.code, 'code', error)
              .having((e) => e.message, 'secret', isNot(contains('mock-key'))),
        ),
      );
    }
  });
}
