import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:companion/backup_archive.dart';
import 'package:companion/chat.dart';
import 'package:companion/data_root.dart';
import 'package:companion/legacy_importer.dart';
import 'package:companion/profiles.dart';
import 'package:companion/store.dart';
import 'package:companion/theme_palette.dart';
import 'package:companion/updater.dart';
import 'package:companion/web_bridge.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test(
    'AstralisWebBridge serves auth-gated state, CRUD, and UI prefs',
    () async {
      final dir = Directory.systemTemp.createTempSync('astralis_bridge_test_');
      final store = Store.open(dir);
      final theme = ThemeController(storageDirectory: dir);
      const token = 'test-secret-token-123456';
      final bridge = AstralisWebBridge(
        store: store,
        themeController: theme,
        token: token,
      );
      final port = await bridge.start(port: 0);
      final http = HttpClient();
      addTearDown(() async {
        http.close(force: true);
        await bridge.close();
        theme.dispose();
        store.close();
        dir.deleteSync(recursive: true);
      });

      Future<({int status, Map<String, dynamic> body})> req(
        String method,
        String path, {
        String? auth = token,
        Map<String, dynamic>? json,
      }) async {
        final request = await http.openUrl(
          method,
          Uri.parse('http://127.0.0.1:$port$path'),
        );
        if (auth != null) request.headers.set('X-Astralis-Token', auth);
        if (json != null) {
          request.headers.contentType = ContentType.json;
          request.write(jsonEncode(json));
        }
        final response = await request.close();
        final text = await utf8.decoder.bind(response).join();
        return (
          status: response.statusCode,
          body: jsonDecode(text) as Map<String, dynamic>,
        );
      }

      // Health is open
      final health = await req('GET', '/api/health', auth: null);
      expect(health.status, 200);
      expect(health.body['ok'], isTrue);

      // State rejects missing/wrong token
      expect((await req('GET', '/api/state', auth: null)).status, 401);
      expect((await req('GET', '/api/state', auth: 'wrong')).status, 401);

      // Create partner + session
      final created = await req(
        'POST',
        '/api/partners',
        json: {'name': '芙宁娜', 'description': '枫丹舞台伙伴'},
      );
      expect(created.status, 200);
      final pid = created.body['id'] as int;
      final sid = created.body['sessionId'] as int;

      // Fetch messages
      final msgs = await req('GET', '/api/sessions/$pid/$sid/messages');
      expect(msgs.status, 200);
      expect(msgs.body['messages'], isA<List>());

      // Add & delete memory
      final mem = await req(
        'POST',
        '/api/memories',
        json: {
          'partnerId': pid,
          'type': '喜好／雷点',
          'label': '茶饮',
          'body': '喜欢红茶与马卡龙',
        },
      );
      expect(mem.status, 200);
      final mid = mem.body['id'] as int;

      final state = await req('GET', '/api/state');
      expect(state.status, 200);
      final partners = state.body['partners'] as List;
      expect(partners.single['name'], '芙宁娜');
      expect((partners.single['memories'] as List).length, 1);

      // Update permissions
      final perm = await req(
        'PUT',
        '/api/permissions/$pid',
        json: {'mode': 'ask'},
      );
      expect(perm.status, 200);

      // Update UI prefs
      final ui = await req(
        'PUT',
        '/api/ui-prefs',
        json: {
          'palette': 'daylightBloom',
          'wallpaperId': 'elaina',
          'wallpaperFit': 'cover',
          'wallpaperMotion': 'parallax',
          'veilStrength': 0.14,
          'enabledFx': ['sakura', 'sparkles'],
          'showDeskPet': true,
        },
      );
      expect(ui.status, 200);
      expect(theme.wallpaperId, 'elaina');
      expect(theme.enabledFx, contains('sakura'));

      final turn = store.beginTurn(pid, sid, '这是提问');
      store.finish(pid, turn, '这是角色回复', 'complete');
      final fromMessage = {
        'partnerId': pid,
        'sessionId': sid,
        'messageId': turn.assistantId,
        'body': '不可代替真实回复',
      };
      for (var i = 0; i < 2; i++) {
        final saved = await req(
          'POST',
          '/api/memories/from-message',
          json: fromMessage,
        );
        expect(saved.status, 200);
      }
      expect(
        store
            .memories(pid, confirmed: true)
            .where((m) => m['source_id'] == turn.assistantId)
            .single['body'],
        '这是角色回复',
      );

      // RP endpoints enforce Base64-only upload, allowTools == false, and stage state
      final rpCardPath = '${dir.path}${Platform.pathSeparator}card.json';
      final cardJson = jsonEncode({
        'spec': 'chara_card_v2',
        'data': {'name': '测试剧本角色', 'first_mes': '开幕台词'},
      });
      File(rpCardPath).writeAsStringSync(cardJson);
      final rejectedPath = await req(
        'POST',
        '/api/rp/import',
        json: {'filePath': rpCardPath},
      );
      expect(rejectedPath.status, 400);
      final imported = await req(
        'POST',
        '/api/rp/import',
        json: {
          'fileName': 'card.json',
          'dataBase64': base64Encode(utf8.encode(cardJson)),
        },
      );
      expect(imported.status, 200);
      final charId = (imported.body['asset'] as Map)['id'] as int;
      final rpList = await req('GET', '/api/rp/assets?kind=character');
      expect((rpList.body['assets'] as List).length, 1);
      final started = await req(
        'POST',
        '/api/rp/sessions',
        json: {'characterId': charId, 'partnerId': pid},
      );
      expect(started.status, 200);
      final rpSid = started.body['sessionId'] as int;
      final stage = await req('GET', '/api/rp/stage/$rpSid');
      expect(stage.status, 200);
      expect((stage.body['binding'] as Map)['allowTools'], isFalse);
      // Saving reality memory from an RP message is hard-blocked (403)
      final rpMsgs = store.messages(pid, rpSid);
      expect(
        (await req(
          'POST',
          '/api/memories/from-message',
          json: {
            'partnerId': pid,
            'sessionId': rpSid,
            'messageId': rpMsgs.first['id'],
          },
        )).status,
        403,
      );

      // Cleanup memory & partner
      expect((await req('DELETE', '/api/memories/$pid/$mid')).status, 200);
      final other = await req(
        'POST',
        '/api/partners',
        json: {'name': '保留伙伴', 'description': '独立数据'},
      );
      final otherPid = other.body['id'] as int;
      final otherSid = other.body['sessionId'] as int;
      expect(
        (await req(
          'PUT',
          '/api/sessions/$pid/$sid',
          json: {'title': '新的会话标题'},
        )).status,
        200,
      );
      expect(
        store.sessions(pid).firstWhere((s) => s['id'] == sid)['title'],
        '新的会话标题',
      );
      expect(
        (await req(
          'PUT',
          '/api/sessions/$otherPid/$sid',
          json: {'title': '越权改名'},
        )).status,
        404,
      );
      expect((await req('DELETE', '/api/sessions/$pid/$otherSid')).status, 404);
      final preview = await req('GET', '/api/partners/$pid/deletion-preview');
      expect(preview.body['sessions'], 2);
      expect(
        (await req(
          'DELETE',
          '/api/partners/$pid',
          json: {...preview.body, 'sessions': 999},
        )).status,
        409,
      );
      expect((await req('DELETE', '/api/sessions/$pid/$sid')).status, 200);
      expect(store.memories(pid, confirmed: true), isNotEmpty);
      expect(
        (await req('DELETE', '/api/partners/$pid', json: preview.body)).status,
        409,
      );
      final updated = await req('GET', '/api/partners/$pid/deletion-preview');
      expect(
        (await req('DELETE', '/api/partners/$pid', json: updated.body)).status,
        200,
      );
      expect(store.partner(otherPid), isNotNull);
      expect(store.ownsSession(otherPid, otherSid), isTrue);
    },
  );

  test('AstralisWebBridge serves full M2 accounts/backup, M3 workshop/stage, and M4 updater APIs', () async {
    final dir = Directory.systemTemp.createTempSync('astralis_parity_test_');
    FlutterSecureStorage.setMockInitialValues({});
    final accounts = ProfileManager(DataRoot(dir));
    await accounts.initialize();
    final theme = ThemeController(storageDirectory: accounts.store?.directory);
    final legacy = LegacyImporter(accounts);
    final backups = BackupArchive(accounts);
    final updater = LocalUpdateService(
      store: accounts.store,
      dataRoot: accounts.store?.dataRoot,
    );
    const token = 'parity-secret-token-654321';
    final bridge = AstralisWebBridge(
      accounts: accounts,
      legacyImporter: legacy,
      backupArchive: backups,
      updateService: updater,
      themeController: theme,
      token: token,
    );
    final port = await bridge.start(port: 0);
    final http = HttpClient();
    addTearDown(() async {
      http.close(force: true);
      await bridge.close();
      theme.dispose();
      accounts.dispose();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    Future<({int status, Map<String, dynamic> body})> req(
      String method,
      String path, {
      Map<String, dynamic>? json,
    }) async {
      final request = await http.openUrl(
        method,
        Uri.parse('http://127.0.0.1:$port$path'),
      );
      request.headers.set('X-Astralis-Token', token);
      if (json != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(json));
      }
      final response = await request.close();
      final text = await utf8.decoder.bind(response).join();
      return (
        status: response.statusCode,
        body: jsonDecode(text) as Map<String, dynamic>,
      );
    }

    // M2: Accounts create, rename, PIN lock/unlock (423 guard)
    final acct0 = await req('GET', '/api/accounts');
    expect(acct0.status, 200);
    expect(acct0.body['locked'], isFalse);

    final createdAcct = await req(
      'POST',
      '/api/accounts',
      json: {'displayName': '副账户', 'pin': '2468'},
    );
    expect(createdAcct.status, 200);
    final secondId = (createdAcct.body['profile'] as Map)['id'] as String;

    final renamed = await req(
      'POST',
      '/api/accounts/rename',
      json: {'profileId': secondId, 'displayName': '备用账户'},
    );
    expect(renamed.status, 200);

    // Switch to PIN-protected account, lock -> /api/state returns 423, unlock with PIN
    expect(
      (await req(
        'POST',
        '/api/accounts/switch',
        json: {'profileId': secondId, 'pin': '2468'},
      )).status,
      200,
    );
    expect((await req('POST', '/api/accounts/lock')).status, 200);
    expect((await req('GET', '/api/state')).status, 423);

    // Unlock via switch with PIN
    final unlocked = await req(
      'POST',
      '/api/accounts/switch',
      json: {'profileId': secondId, 'pin': '2468'},
    );
    expect(unlocked.status, 200);
    expect((await req('GET', '/api/state')).status, 200);

    // M3: Base64 card upload import + worldbook/preset/persona + 409 delete guard
    final cardJson = jsonEncode({
      'spec': 'chara_card_v2',
      'data': {'name': '工坊女主', 'first_mes': '开幕啦'},
    });
    final impRes = await req(
      'POST',
      '/api/rp/import',
      json: {
        'fileName': 'heroine.json',
        'dataBase64': base64Encode(utf8.encode(cardJson)),
      },
    );
    expect(impRes.status, 200);
    final charId = (impRes.body['asset'] as Map)['id'] as int;

    expect(
      (await req(
        'POST',
        '/api/rp/worldbooks',
        json: {'name': '测试世界书', 'entries': []},
      )).status,
      200,
    );
    expect(
      (await req('POST', '/api/rp/presets', json: {'name': '默认预设'})).status,
      200,
    );
    expect(
      (await req(
        'POST',
        '/api/rp/personas',
        json: {'name': '旅人', 'description': '安静观察者'},
      )).status,
      200,
    );

    final rpSess = await req(
      'POST',
      '/api/rp/sessions',
      json: {'characterId': charId},
    );
    expect(rpSess.status, 200);
    final rpSid = rpSess.body['sessionId'] as int;

    // Switch binding to followGlobal -> DELETE must return 409 Conflict
    expect(
      (await req(
        'PUT',
        '/api/rp/stage/$rpSid/binding',
        json: {'pinMode': 'followGlobal', 'allowSharedMemory': true},
      )).status,
      200,
    );
    expect(
      (await req('DELETE', '/api/rp/assets/character/$charId')).status,
      409,
    );

    // Checkpoint + branch + revert to pinned + delete allowed
    expect(
      (await req(
        'POST',
        '/api/rp/stage/$rpSid/checkpoint',
        json: {'label': '第一章'},
      )).status,
      200,
    );
    final br = await req(
      'POST',
      '/api/rp/stage/$rpSid/branch',
      json: {'forkTurnId': 1, 'title': '支线A'},
    );
    expect(br.status, 200);
    final brSid = br.body['branchSessionId'] as int;
    expect(
      (await req(
        'PUT',
        '/api/rp/stage/$rpSid/binding',
        json: {'pinMode': 'pinned'},
      )).status,
      200,
    );
    expect(
      (await req(
        'PUT',
        '/api/rp/stage/$brSid/binding',
        json: {'pinMode': 'pinned'},
      )).status,
      200,
    );
    expect(
      (await req('DELETE', '/api/rp/assets/character/$charId')).status,
      200,
    );

    // M2 Backup export + grant enforcement + Dry Run preview cancel + import
    final exp = await req(
      'POST',
      '/api/backup/export',
      json: {'includeSecrets': false},
    );
    expect(exp.status, 200);
    final badDl = await HttpClient()
        .getUrl(
          Uri.parse(
            'http://127.0.0.1:${bridge.port}/api/backup/download/${exp.body['fileName']}?token=$token&grant=wrong',
          ),
        )
        .then((r) => r.close());
    expect(badDl.statusCode, 403);
    await badDl.drain<void>();
    final okDl = await HttpClient()
        .getUrl(Uri.parse(exp.body['downloadUrl'] as String))
        .then((r) => r.close());
    expect(okDl.statusCode, 200);
    await okDl.drain<void>();

    final zipBytes = File(exp.body['path'] as String).readAsBytesSync();
    // Canceling a preview cleans it up and prevents subsequent import
    final pvCancel = await req(
      'POST',
      '/api/backup/preview',
      json: {
        'fileName': exp.body['fileName'],
        'dataBase64': base64Encode(zipBytes),
      },
    );
    expect(pvCancel.status, 200);
    expect(
      (await req(
        'DELETE',
        '/api/backup/preview/${pvCancel.body['previewId']}',
      )).status,
      200,
    );
    expect(
      (await req(
        'POST',
        '/api/backup/import',
        json: {
          'previewId': pvCancel.body['previewId'],
          'targetDisplayName': '已取消预览',
        },
      )).status,
      400,
    );

    final pv = await req(
      'POST',
      '/api/backup/preview',
      json: {
        'fileName': exp.body['fileName'],
        'dataBase64': base64Encode(zipBytes),
      },
    );
    expect(pv.status, 200);
    final impBak = await req(
      'POST',
      '/api/backup/import',
      json: {'previewId': pv.body['previewId'], 'targetDisplayName': '备份导入号'},
    );
    expect(impBak.status, 200);

    // M4 Updater endpoints (unconfigured manifest returns idle with notice)
    final upd = await req('GET', '/api/updater/status');
    expect(upd.status, 200);
    final ch = await req(
      'PUT',
      '/api/updater/channel',
      json: {'channel': 'beta'},
    );
    expect(ch.status, 200);
    expect(ch.body['channel'], 'beta');
    final chk = await req('POST', '/api/updater/check');
    expect(chk.status, 200);
    expect(chk.body['phase'], 'idle');
    expect(chk.body['errorMessage'], contains('尚未配置签名更新源'));
  });

  test('Red #1/#2: wrong PIN switch preserves active stream; real switch cancels old DB; DELETE provider binds original store', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('astralis_red12_');
    final root = DataRoot(dir);
    final mgr = ProfileManager(root);
    await mgr.initialize();
    final p1 = await mgr.createProfile(displayName: '账户A', pin: '1234');
    final p2 = await mgr.createProfile(displayName: '账户B', pin: '5678');
    await mgr.switchProfile(p1.id, pin: '1234');

    final streamStarted = Completer<void>();
    final fakeClient = _ControllableChatClient(
      onListen: () {
        if (!streamStarted.isCompleted) streamStarted.complete();
      },
    );
    final theme = ThemeController(storageDirectory: mgr.store!.directory);
    const token = 'red12-token-1234567890';
    final bridge = AstralisWebBridge(
      accounts: mgr,
      themeController: theme,
      token: token,
      client: fakeClient,
    );
    final port = await bridge.start(port: 0);
    final http = HttpClient();
    addTearDown(() async {
      fakeClient.finish();
      http.close(force: true);
      await bridge.close();
      theme.dispose();
      mgr.dispose();
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    Future<({int status, Map<String, dynamic> body})> req(
      String method,
      String path, {
      Map<String, dynamic>? json,
    }) async {
      final r = await http.openUrl(
        method,
        Uri.parse('http://127.0.0.1:$port$path'),
      );
      r.headers.set('X-Astralis-Token', token);
      if (json != null) {
        r.headers.contentType = ContentType.json;
        r.write(jsonEncode(json));
      }
      final res = await r.close();
      final txt = await utf8.decoder.bind(res).join();
      return (
        status: res.statusCode,
        body: jsonDecode(txt) as Map<String, dynamic>,
      );
    }

    // Seed provider + partner in account A
    final provA = await req(
      'POST',
      '/api/providers',
      json: {
        'name': 'ProvA',
        'base': 'http://127.0.0.1:9999/v1',
        'apiKey': 'sk-test-a',
        'models': ['m1'],
      },
    );
    expect(provA.status, 200);
    final provAId = provA.body['id'] as int;
    final stateA = provA.body['state'] as Map<String, dynamic>;
    final modelAId = ((stateA['models'] as List).first as Map)['id'] as int;

    final partA = await req(
      'POST',
      '/api/partners',
      json: {'name': '伙伴A', 'description': '测试', 'modelId': modelAId},
    );
    final pidA = partA.body['id'] as int;
    final sidA = partA.body['sessionId'] as int;

    // Start SSE stream on account A
    final sseReq = await http.postUrl(
      Uri.parse('http://127.0.0.1:$port/api/chat/stream'),
    );
    sseReq.headers.set('X-Astralis-Token', token);
    sseReq.headers.contentType = ContentType.json;
    sseReq.write(
      jsonEncode({'partnerId': pidA, 'sessionId': sidA, 'input': '你好'}),
    );
    final sseRes = await sseReq.close();
    expect(sseRes.statusCode, 200);
    final sseBuffer = StringBuffer();
    final sseDone = utf8.decoder.bind(sseRes).forEach(sseBuffer.write);
    await streamStarted.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () => fail('streamStarted timed out'),
    );
    fakeClient.emit('正在思考…');
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect((await req('DELETE', '/api/partners/$pidA')).status, 409);
    expect((await req('DELETE', '/api/sessions/$pidA/$sidA')).status, 409);
    expect(mgr.store!.ownsSession(pidA, sidA), isTrue);

    // Attempt switch with WRONG PIN -> must fail and NOT kill/stall account A stream
    final badSw = await req(
      'POST',
      '/api/accounts/switch',
      json: {'profileId': p2.id, 'pin': '0000'},
    );
    expect(badSw.status, isNot(200));
    fakeClient.emit('完成啦！');
    fakeClient.finish();
    await sseDone.timeout(
      const Duration(seconds: 5),
      onTimeout: () => fail('sseDone timed out'),
    );
    final msgsAfterWrongPin = mgr.store!.messages(pidA, sidA, limit: 10);
    final aiAfterWrongPin = msgsAfterWrongPin.lastWhere(
      (m) => m['role'] == 'assistant',
    );
    expect(aiAfterWrongPin['state'], 'complete');
    expect(aiAfterWrongPin['body'], contains('完成啦'));

    // Now delete provider A and verify switch to account B preserves provider B
    await mgr.switchProfile(p2.id, pin: '5678');
    final provB = await req(
      'POST',
      '/api/providers',
      json: {
        'name': 'ProvB',
        'base': 'http://127.0.0.1:9998/v1',
        'apiKey': 'sk-test-b',
        'models': ['m2'],
      },
    );
    expect(provB.status, 200);
    final provBId = provB.body['id'] as int;
    expect(provBId, provAId); // Same numeric ID in separate profile DBs

    await mgr.switchProfile(p1.id, pin: '1234');
    final delA = await req('DELETE', '/api/providers/$provAId');
    expect(delA.status, 200);
    expect(mgr.store!.providers(), isEmpty);

    await mgr.switchProfile(p2.id, pin: '5678');
    expect(mgr.store!.providers().length, 1);
    expect(mgr.store!.providers().single['name'], 'ProvB');

    // Verify valid switch cancels an active stream on the detaching store
    final stream2 = Completer<void>();
    fakeClient.reset(
      onListen: () {
        if (!stream2.isCompleted) stream2.complete();
      },
    );
    final modelBId =
        (((await req('GET', '/api/state')).body['models'] as List).first
                as Map)['id']
            as int;
    final partB = await req(
      'POST',
      '/api/partners',
      json: {'name': '伙伴B', 'description': '测试', 'modelId': modelBId},
    );
    final pidB = partB.body['id'] as int;
    final sidB = partB.body['sessionId'] as int;
    final sseReq2 = await http.postUrl(
      Uri.parse('http://127.0.0.1:$port/api/chat/stream'),
    );
    sseReq2.headers.set('X-Astralis-Token', token);
    sseReq2.headers.contentType = ContentType.json;
    sseReq2.write(
      jsonEncode({'partnerId': pidB, 'sessionId': sidB, 'input': '开始'}),
    );
    final sseRes2 = await sseReq2.close();
    final sse2Done = sseRes2.drain<void>();
    await stream2.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () => fail('stream2 timed out'),
    );
    final okSw = await req(
      'POST',
      '/api/accounts/switch',
      json: {'profileId': p1.id, 'pin': '1234'},
    );
    expect(okSw.status, 200);
    await sse2Done.timeout(
      const Duration(seconds: 5),
      onTimeout: () => fail('sse2Done timed out'),
    );
    await mgr.switchProfile(p2.id, pin: '5678');
    final msgsB = mgr.store!.messages(pidB, sidB, limit: 10);
    expect(
      msgsB.lastWhere((m) => m['role'] == 'assistant')['state'],
      'cancelled',
    );
  });

  test('Red #3: OpenAiClient preserves chunk-split <state_patch> for RP engine while hiding it from SSE UI', () async {
    final sseServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    sseServer.listen((req) async {
      await req.drain<void>();
      req.response.bufferOutput = false;
      req.response.headers.set(
        'Content-Type',
        'text/event-stream; charset=utf-8',
      );
      final chunks = [
        '她轻声笑了。<sta',
        'te_patch>[{"key":"affection","op":"inc","value":5}]</state_patch>',
      ];
      for (final c in chunks) {
        req.response.write(
          'data: ${jsonEncode({
            'choices': [
              {
                'delta': {'content': c},
              },
            ],
          })}\n\n',
        );
        await req.response.flush();
      }
      req.response.write('data: [DONE]\n\n');
      await req.response.close();
    });

    final dir = Directory.systemTemp.createTempSync('astralis_red3_');
    final store = Store.open(dir);
    final theme = ThemeController(storageDirectory: dir);
    const token = 'red3-token-1234567890';
    final bridge = AstralisWebBridge(
      store: store,
      themeController: theme,
      token: token,
      client: const OpenAiClient(allowLoopback: true),
    );
    final port = await bridge.start(port: 0);
    final http = HttpClient();
    addTearDown(() async {
      http.close(force: true);
      await sseServer.close(force: true);
      await bridge.close();
      theme.dispose();
      store.close();
      dir.deleteSync(recursive: true);
    });

    final prov = store.saveProvider(
      name: 'Loopback',
      kind: 'openai_compatible',
      base: 'http://127.0.0.1:${sseServer.port}/v1',
      reference: 'ref_loop',
      enabled: true,
      models: [
        CatalogModel(
          'rp-model',
          name: 'rp-model',
          enabled: true,
          source: 'manual',
          fetchedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      ],
      checkedAt: DateTime.now().millisecondsSinceEpoch,
    );
    final modelId = store.catalog(prov).first['id'] as int;
    final partnerId = store.savePartner(null, {
      'name': '测试角色',
      'description': 'x',
    });
    store.assignModel(partnerId, modelId);
    final impReq = await http.postUrl(
      Uri.parse('http://127.0.0.1:$port/api/rp/import'),
    );
    impReq.headers.set('X-Astralis-Token', token);
    impReq.headers.contentType = ContentType.json;
    impReq.write(
      jsonEncode({
        'fileName': 'furina.json',
        'dataBase64': base64Encode(
          utf8.encode(
            jsonEncode({
              'spec': 'chara_card_v2',
              'spec_version': '2.0',
              'data': {'name': '芙宁娜', 'description': '舞台角色'},
            }),
          ),
        ),
      }),
    );
    final impRes = await impReq.close();
    final impBody = jsonDecode(
      await utf8.decoder.bind(impRes).join(),
    ) as Map<String, dynamic>;
    expect(impRes.statusCode, 200);
    final charId = (impBody['asset'] as Map)['id'] as int;
    final rpSid = store.startRpSession(
      characterId: charId,
      partnerId: partnerId,
    );
    expect(store.rpVarState(rpSid)['affection'], 50);

    final sseReq = await http.postUrl(
      Uri.parse('http://127.0.0.1:$port/api/chat/stream'),
    );
    sseReq.headers.set('X-Astralis-Token', token);
    sseReq.headers.contentType = ContentType.json;
    sseReq.write(
      jsonEncode({'partnerId': partnerId, 'sessionId': rpSid, 'input': '早上好'}),
    );
    final sseRes = await sseReq.close();
    final sseText = await utf8.decoder.bind(sseRes).join();
    expect(sseRes.statusCode, 200);
    expect(sseText, contains('她轻声笑了。'));
    expect(sseText.toLowerCase(), isNot(contains('state_patch')));
    expect(store.rpVarState(rpSid)['affection'], 55);
  });

  test('Stage 2: streaming body limit returns HTTP 413 and quotedText stays separate from user message body', () async {
    final dir = Directory.systemTemp.createTempSync('astralis_stage2_');
    final store = Store.open(dir);
    final theme = ThemeController(storageDirectory: dir);
    const token = 'stage2-token-1234567890';
    List<PromptMessage>? capturedPrompt;
    final client = _CapturingChatClient((msgs) => capturedPrompt = msgs);
    final bridge = AstralisWebBridge(
      store: store,
      themeController: theme,
      token: token,
      client: client,
    );
    final port = await bridge.start(port: 0);
    final http = HttpClient();
    addTearDown(() async {
      http.close(force: true);
      await bridge.close();
      theme.dispose();
      store.close();
      dir.deleteSync(recursive: true);
    });

    // 1. Oversized Content-Length / streaming body on /api/rp/import rejected with 413
    final bigReq = await http.postUrl(
      Uri.parse('http://127.0.0.1:$port/api/rp/import'),
    );
    bigReq.headers.set('X-Astralis-Token', token);
    bigReq.headers.contentType = ContentType.json;
    final bigPayload = utf8.encode(
      '{"fileName":"x.json","dataBase64":"${'A' * (25 * 1024 * 1024)}"}',
    );
    bigReq.contentLength = bigPayload.length;
    bigReq.add(bigPayload);
    final bigRes = await bigReq.close();
    await bigRes.drain<void>();
    expect(bigRes.statusCode, 413);

    // 2. Structured quotedText passed in prompt context, NOT concatenated into stored user message body
    final prov = store.saveProvider(
      name: 'Mock',
      kind: 'openai_compatible',
      base: 'http://127.0.0.1:9999/v1',
      reference: 'ref_mock',
      enabled: true,
      models: [
        CatalogModel(
          'm',
          name: 'm',
          enabled: true,
          source: 'manual',
          fetchedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      ],
      checkedAt: DateTime.now().millisecondsSinceEpoch,
    );
    final modelId = store.catalog(prov).first['id'] as int;
    final pid = store.savePartner(null, {'name': '引用测试', 'description': 'x'});
    store.assignModel(pid, modelId);
    final sid = store.newSession(pid);
    final sReq = await http.postUrl(
      Uri.parse('http://127.0.0.1:$port/api/chat/stream'),
    );
    sReq.headers.set('X-Astralis-Token', token);
    sReq.headers.contentType = ContentType.json;
    sReq.write(
      jsonEncode({
        'partnerId': pid,
        'sessionId': sid,
        'input': '这句话什么意思？',
        'quotedText': '原始被引用内容',
      }),
    );
    final sRes = await sReq.close();
    await sRes.drain<void>();
    expect(sRes.statusCode, 200);
    final userMsg = store
        .messages(pid, sid)
        .firstWhere((m) => m['role'] == 'user');
    expect(userMsg['body'], '这句话什么意思？');
    expect(capturedPrompt, isNotNull);
    expect(capturedPrompt!.last['content'], contains('原始被引用内容'));
    expect(capturedPrompt!.last['content'], contains('引用资料（JSON）'));
  });

  test('Round 3: prompt-too-long marks turn failed (not streaming), deleted reply never mis-pairs history, and blockedCapabilities persists', () async {
    final dir = Directory.systemTemp.createTempSync('astralis_round3_');
    final store = Store.open(dir);
    final theme = ThemeController(storageDirectory: dir);
    const token = 'round3-token-1234567890';
    List<PromptMessage>? lastPrompt;
    final client = _CapturingChatClient((msgs) => lastPrompt = msgs);
    final bridge = AstralisWebBridge(
      store: store,
      themeController: theme,
      token: token,
      client: client,
    );
    final port = await bridge.start(port: 0);
    final http = HttpClient();
    addTearDown(() async {
      http.close(force: true);
      await bridge.close();
      theme.dispose();
      store.close();
      dir.deleteSync(recursive: true);
    });

    Future<({int status, Map<String, dynamic> body})> req(
      String method,
      String path, {
      Map<String, dynamic>? json,
    }) async {
      final r = await http.openUrl(
        method,
        Uri.parse('http://127.0.0.1:$port$path'),
      );
      r.headers.set('X-Astralis-Token', token);
      if (json != null) {
        r.headers.contentType = ContentType.json;
        r.write(jsonEncode(json));
      }
      final res = await r.close();
      final txt = await utf8.decoder.bind(res).join();
      return (
        status: res.statusCode,
        body: jsonDecode(txt) as Map<String, dynamic>,
      );
    }

    final prov = store.saveProvider(
      name: 'Mock3',
      kind: 'openai_compatible',
      base: 'http://127.0.0.1:9999/v1',
      reference: 'ref_mock3',
      enabled: true,
      models: [
        CatalogModel(
          'm3',
          name: 'm3',
          enabled: true,
          source: 'manual',
          fetchedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      ],
      checkedAt: DateTime.now().millisecondsSinceEpoch,
    );
    final modelId = store.catalog(prov).first['id'] as int;
    final pid = store.savePartner(null, {'name': '长文测试', 'description': 'x'});
    store.assignModel(pid, modelId);
    final sid = store.newSession(pid);

    // 1. Red #1: oversized input triggers ChatProblem('context') -> HTTP 400 AND row finalized as 'failed'
    final tooLong = await req(
      'POST',
      '/api/chat/stream',
      json: {'partnerId': pid, 'sessionId': sid, 'input': '字' * 6000},
    );
    expect(tooLong.status, 400);
    expect(tooLong.body['error'], isNotEmpty);
    final rowsAfterFail = store.messages(pid, sid, limit: 10);
    final aiFail = rowsAfterFail.lastWhere((m) => m['role'] == 'assistant');
    expect(aiFail['state'], 'failed');

    // Subsequent normal message in the SAME session MUST succeed!
    final ok1 = await http.postUrl(
      Uri.parse('http://127.0.0.1:$port/api/chat/stream'),
    );
    ok1.headers.set('X-Astralis-Token', token);
    ok1.headers.contentType = ContentType.json;
    ok1.write(
      jsonEncode({'partnerId': pid, 'sessionId': sid, 'input': '正常短消息'}),
    );
    final ok1Res = await ok1.close();
    await ok1Res.drain<void>();
    expect(ok1Res.statusCode, 200);

    // 2. P1-3: orphaned user message (deleted assistant reply) must NOT mis-pair with next assistant turn
    final sid2 = store.newSession(pid);
    final t1 = store.beginTurn(pid, sid2, '孤立问题U1');
    store.finish(pid, t1, '被删回答A1', 'complete');
    final impact = store.deleteImpact(pid, sid2, t1.assistantId);
    store.deleteMessage(pid, sid2, t1.assistantId, expectedImpact: impact);
    final t2 = store.beginTurn(pid, sid2, '正常问题U2');
    store.finish(pid, t2, '正常回答A2', 'complete');

    final s3 = await http.postUrl(
      Uri.parse('http://127.0.0.1:$port/api/chat/stream'),
    );
    s3.headers.set('X-Astralis-Token', token);
    s3.headers.contentType = ContentType.json;
    s3.write(
      jsonEncode({'partnerId': pid, 'sessionId': sid2, 'input': '新问题U3'}),
    );
    final s3Res = await s3.close();
    await s3Res.drain<void>();
    expect(s3Res.statusCode, 200);
    final joined = lastPrompt!.map((m) => m['content']).join('\n');
    expect(joined, isNot(contains('孤立问题U1')));
    expect(joined, contains('正常问题U2'));
    expect(joined, contains('正常回答A2'));

    // 3. P2: PUT /api/permissions/:pid persists blocked capabilities
    final permRes = await req(
      'PUT',
      '/api/permissions/$pid',
      json: {
        'mode': 'review',
        'blocked': ['commands', 'browser'],
      },
    );
    expect(permRes.status, 200);
    final pJson =
        ((permRes.body['state'] as Map)['partners'] as List).single as Map;
    expect(pJson['blockedCapabilities'], containsAll(['commands', 'browser']));
    expect(store.tools.blocked(pid), containsAll(['commands', 'browser']));

    // 4. Round 4 Red #2 + Round 5 Polish #1: explicit chatOnly blocks ALL capabilities & sets title '仅聊天';
    //    leaving chatOnly restores prior per-capability blocks instead of enabling everything.
    final chatOnlyRes = await req(
      'PUT',
      '/api/permissions/$pid',
      json: {'mode': 'ask', 'chatOnly': true},
    );
    expect(chatOnlyRes.status, 200);
    final coJson =
        ((chatOnlyRes.body['state'] as Map)['partners'] as List).single as Map;
    expect(coJson['chatOnly'], isTrue);
    expect(coJson['permissionTitle'], '仅聊天');
    expect(
      store.tools.blocked(pid),
      containsAll(Capability.values.map((c) => c.name)),
    );

    final reviewRes = await req(
      'PUT',
      '/api/permissions/$pid',
      json: {'mode': 'review', 'chatOnly': false},
    );
    expect(reviewRes.status, 200);
    final rvJson =
        ((reviewRes.body['state'] as Map)['partners'] as List).single as Map;
    expect(rvJson['chatOnly'], isFalse);
    expect(rvJson['permissionMode'], 'review');
    expect(rvJson['permissionTitle'], '自动审查');
    expect(store.tools.blocked(pid), equals({'commands', 'browser'}));

    // Providing an explicit blocked list overrides & clears saved snapshot.
    final explicitRes = await req(
      'PUT',
      '/api/permissions/$pid',
      json: {'mode': 'full', 'chatOnly': false, 'blocked': <String>[]},
    );
    expect(explicitRes.status, 200);
    expect(store.tools.blocked(pid), isEmpty);

    // 5. Round 4 Red #4: ordinary chat completion runs shared learn() hook, while RP does NOT
    final ordSid = store.newSession(pid);
    final ordReq = await http.postUrl(
      Uri.parse('http://127.0.0.1:$port/api/chat/stream'),
    );
    ordReq.headers.set('X-Astralis-Token', token);
    ordReq.headers.contentType = ContentType.json;
    ordReq.write(
      jsonEncode({
        'partnerId': pid,
        'sessionId': ordSid,
        'input': '我叫林风，喜欢在雨夜喝热拿铁，明天提醒我交周报。',
      }),
    );
    final ordRes = await ordReq.close();
    await ordRes.drain<void>();
    expect(ordRes.statusCode, 200);
    expect(store.memories(pid, confirmed: false), isNotEmpty);

    final memCountBeforeRp = store.memories(pid, confirmed: false).length;
    final rpImp = await req(
      'POST',
      '/api/rp/import',
      json: {
        'fileName': 'r4.json',
        'dataBase64': base64Encode(
          utf8.encode(
            jsonEncode({
              'spec': 'chara_card_v2',
              'data': {'name': '隔离测试'},
            }),
          ),
        ),
      },
    );
    final rpCharId = (rpImp.body['asset'] as Map)['id'] as int;
    final rpSid = store.startRpSession(characterId: rpCharId, partnerId: pid);
    final rpReq = await http.postUrl(
      Uri.parse('http://127.0.0.1:$port/api/chat/stream'),
    );
    rpReq.headers.set('X-Astralis-Token', token);
    rpReq.headers.contentType = ContentType.json;
    rpReq.write(
      jsonEncode({
        'partnerId': pid,
        'sessionId': rpSid,
        'input': '我叫魔王，喜欢喝火山岩浆，明天提醒我征服星海。',
      }),
    );
    final rpRes = await rpReq.close();
    await rpRes.drain<void>();
    expect(rpRes.statusCode, 200);
    expect(store.memories(pid, confirmed: false).length, memCountBeforeRp);
  });

  test('Round 5: headless Web-engine ProactiveScheduler delivers due plans, respects account lock & RP isolation, and exposes poll/seen/options APIs', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('astralis_r5_proactive_');
    final accounts = ProfileManager(DataRoot(dir));
    await accounts.initialize();
    const vault = FlutterSecureStorage();
    var fakeNow = DateTime(2026, 12, 20, 14, 0);
    final bridge = AstralisWebBridge(
      accounts: accounts,
      themeController: ThemeController(),
      token: 'r5-proactive-token-123456',
      vault: vault,
      client: _FailingChatClient(),
      proactiveTickInterval: const Duration(hours: 1),
      nowProvider: () => fakeNow,
    );
    final port = await bridge.start();
    final http = HttpClient();
    addTearDown(() async {
      http.close(force: true);
      await bridge.close();
      accounts.dispose();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    Future<({int status, Map<String, dynamic> body})> req(
      String method,
      String path, {
      Map<String, dynamic>? json,
    }) async {
      final r = await http.openUrl(
        method,
        Uri.parse('http://127.0.0.1:$port$path'),
      );
      r.headers.set('X-Astralis-Token', 'r5-proactive-token-123456');
      if (json != null) {
        r.headers.contentType = ContentType.json;
        r.write(jsonEncode(json));
      }
      final resp = await r.close();
      final text = await utf8.decodeStream(resp);
      return (
        status: resp.statusCode,
        body: text.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(text) as Map<String, dynamic>,
      );
    }

    final store = accounts.store!;
    final pid = store.savePartner(null, {'name': '星澜', 'description': '测试伙伴'});
    final sid = store.newSession(pid);

    // Enable proactive reminders via Web API (no quiet hours blocking 14:00)
    final optRes = await req(
      'PUT',
      '/api/proactive/options',
      json: {
        'options': {'enabled': 1, 'remind': 1, 'quiet': 0},
        'privacyMode': false,
      },
    );
    expect(optRes.status, 200);
    expect((optRes.body['options'] as Map)['enabled'], 1);

    // Schedule a reminder due 5 minutes ago
    store.schedule(
      pid,
      sid,
      'remind',
      '记得喝温水',
      fakeNow.subtract(const Duration(minutes: 5)),
      origin: '测试提醒',
    );

    // Also verify defense-in-depth RP isolation: an RP session rule must be skipped
    final rpImp = await req(
      'POST',
      '/api/rp/import',
      json: {
        'fileName': 'rp_iso.json',
        'dataBase64': base64Encode(
          utf8.encode(
            jsonEncode({
              'spec': 'chara_card_v2',
              'data': {'name': '剧本角色'},
            }),
          ),
        ),
      },
    );
    final rpCharId = (rpImp.body['asset'] as Map)['id'] as int;
    final rpSid = store.startRpSession(characterId: rpCharId, partnerId: pid);
    store.schedule(
      pid,
      rpSid,
      'remind',
      '不该触发的剧本提醒',
      fakeNow.subtract(const Duration(minutes: 10)),
      origin: '越界测试',
    );

    // Initial poll before tick
    final poll0 = await req('GET', '/api/proactive/poll');
    expect(poll0.status, 200);
    final baseId = poll0.body['latestMessageId'] as int;

    // Run headless proactive tick (no Flutter UI mounted!)
    final delivery = await bridge.tickProactive();
    expect(delivery, isNotNull);
    expect(delivery!.row['session_id'], sid);
    expect(delivery.text, contains('记得喝温水'));
    // RP session must NOT receive any proactive message
    expect(
      store
          .messages(pid, rpSid)
          .where((m) => (m['body'] as String).contains('不该触发')),
      isEmpty,
    );

    // Poll with sinceId returns the newly delivered message
    final poll1 = await req('GET', '/api/proactive/poll?sinceId=$baseId');
    expect(poll1.status, 200);
    final deliveries = poll1.body['deliveries'] as List;
    expect(deliveries.length, 1);
    expect((deliveries.first as Map)['sessionId'], sid);
    expect((deliveries.first as Map)['body'], contains('记得喝温水'));
    expect(poll1.body['unread'], 1);

    // Mark session seen
    final seenRes = await req(
      'POST',
      '/api/proactive/seen',
      json: {'sessionId': sid},
    );
    expect(seenRes.status, 200);
    expect(seenRes.body['unread'], 0);

    // Lock account: scheduler must not deliver while locked (store == null)
    await accounts.setActivePin('1234');
    store.schedule(
      pid,
      sid,
      'remind',
      '锁定期间不应投递',
      fakeNow.subtract(const Duration(minutes: 1)),
      origin: '锁屏测试',
    );
    await accounts.lockActiveProfile();
    expect(await bridge.tickProactive(), isNull);

    // Unlock and verify SSE done event carries 'error' on stream failure
    final activeId = accounts.listProfiles().firstWhere((p) => p.isActive).id;
    await accounts.switchProfile(activeId, pin: '1234');
    final unlockedStore = accounts.store!;
    final provId = unlockedStore.saveProvider(
      name: 'FailProv',
      kind: 'openai_compatible',
      base: 'http://127.0.0.1:9999/v1',
      reference: 'fail_ref',
      enabled: true,
      models: [
        CatalogModel(
          'fail-model',
          name: 'FailModel',
          enabled: true,
          source: 'manual',
          fetchedAt: 1,
        ),
      ],
      checkedAt: 1,
    );
    final mid = unlockedStore.catalog(provId).first['id'] as int;
    unlockedStore.assignModel(pid, mid);

    final failReq = await http.postUrl(
      Uri.parse('http://127.0.0.1:$port/api/chat/stream'),
    );
    failReq.headers.set('X-Astralis-Token', 'r5-proactive-token-123456');
    failReq.headers.contentType = ContentType.json;
    failReq.write(
      jsonEncode({'partnerId': pid, 'sessionId': sid, 'input': '触发流错误'}),
    );
    final failRes = await failReq.close();
    final sseBody = await utf8.decodeStream(failRes);
    expect(failRes.statusCode, 200);
    expect(sseBody, contains('event: error'));
    expect(sseBody, contains('event: done'));
    expect(sseBody, contains('"state":"failed"'));
    expect(sseBody, contains('"error":"模拟上游中断"'));
  });

  test('Batch 1: Memory CRUD (create, edit, conflict replace, delete) and source message/session provenance', () async {
    final dir = await Directory.systemTemp.createTemp('astralis_b1_mem_');
    final store = Store.open(dir);
    final theme = ThemeController(storageDirectory: dir);
    const token = 'b1-mem-token-1234567890';
    final bridge = AstralisWebBridge(
      store: store,
      themeController: theme,
      token: token,
    );
    final port = await bridge.start(port: 0);
    final http = HttpClient();
    addTearDown(() async {
      http.close(force: true);
      await bridge.close();
      theme.dispose();
      store.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    Future<({int status, Map<String, dynamic> body})> req(
      String method,
      String path, {
      Map<String, dynamic>? json,
    }) async {
      final r = await http.openUrl(
        method,
        Uri.parse('http://127.0.0.1:$port$path'),
      );
      r.headers.set('X-Astralis-Token', token);
      if (json != null) {
        r.headers.contentType = ContentType.json;
        r.write(jsonEncode(json));
      }
      final resp = await r.close();
      final txt = await utf8.decodeStream(resp);
      return (
        status: resp.statusCode,
        body: txt.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(txt) as Map<String, dynamic>,
      );
    }

    final pid = store.savePartner(null, {'name': '绫华', 'description': '测试'});
    final sid1 = store.newSession(pid);
    final turn = store.beginTurn(pid, sid1, '我喜欢喝冰美式');
    store.finish(pid, turn, '记住了，你偏爱冰美式。', 'complete');

    // 1. Save memory from message -> state exposes sourceMessageId & sourceSessionId
    final fromMsg = await req(
      'POST',
      '/api/memories/from-message',
      json: {
        'partnerId': pid,
        'sessionId': sid1,
        'messageId': turn.assistantId,
      },
    );
    expect(fromMsg.status, 200);
    final fromMsgId = fromMsg.body['id'] as int;
    final partners1 = ((fromMsg.body['state'] as Map)['partners'] as List);
    final mems1 = ((partners1.single as Map)['memories'] as List)
        .cast<Map<String, dynamic>>();
    final savedFromMsg = mems1.singleWhere((m) => m['id'] == fromMsgId);
    expect(savedFromMsg['sourceMessageId'], turn.assistantId);
    expect(savedFromMsg['sourceSessionId'], sid1);

    // 2. Edit memory via PUT /api/memories/:pid/:id
    final editRes = await req(
      'PUT',
      '/api/memories/$pid/$fromMsgId',
      json: {
        'type': '喜好／雷点',
        'label': '咖啡偏好',
        'body': '偏爱不加糖的冰美式咖啡',
        'eventDay': '2026-12-25',
        'confirmed': true,
      },
    );
    expect(editRes.status, 200);
    final mems2 =
        ((((editRes.body['state'] as Map)['partners'] as List).single
                    as Map)['memories']
                as List)
            .cast<Map<String, dynamic>>();
    final edited = mems2.singleWhere((m) => m['id'] == fromMsgId);
    expect(edited['type'], '喜好／雷点');
    expect(edited['label'], '咖啡偏好');
    expect(edited['body'], '偏爱不加糖的冰美式咖啡');
    expect(edited['eventDay'], '2026-12-25');
    expect(edited['confirmed'], isTrue);
    // Provenance survives edit
    expect(edited['sourceMessageId'], turn.assistantId);
    expect(edited['sourceSessionId'], sid1);

    // 3. Validation errors: empty body (400), invalid type (400), unknown id (404)
    final badBody = await req(
      'PUT',
      '/api/memories/$pid/$fromMsgId',
      json: {'type': '喜好／雷点', 'body': '   '},
    );
    expect(badBody.status, 400);
    final badType = await req(
      'PUT',
      '/api/memories/$pid/$fromMsgId',
      json: {'type': '不存在类型', 'body': '正文'},
    );
    expect(badType.status, 400);
    final notFound = await req(
      'PUT',
      '/api/memories/$pid/999999',
      json: {'type': '喜好／雷点', 'body': '正文'},
    );
    expect(notFound.status, 404);

    // 4. Create manual memory & conflict detection (409) + replaceId resolution
    final conflict = await req(
      'POST',
      '/api/memories',
      json: {
        'partnerId': pid,
        'type': '喜好／雷点',
        'label': '咖啡偏好',
        'body': '现在改喝热拿铁了',
        'confirmed': true,
      },
    );
    expect(conflict.status, 409);
    expect(conflict.body['code'], 'memory_conflict');
    expect((conflict.body['conflict'] as Map)['id'], fromMsgId);

    final replaced = await req(
      'POST',
      '/api/memories',
      json: {
        'partnerId': pid,
        'type': '喜好／雷点',
        'label': '咖啡偏好',
        'body': '现在改喝热拿铁了',
        'confirmed': true,
        'replaceId': fromMsgId,
      },
    );
    expect(replaced.status, 200);
    final newId = replaced.body['id'] as int;
    final mems3 =
        ((((replaced.body['state'] as Map)['partners'] as List).single
                    as Map)['memories']
                as List)
            .cast<Map<String, dynamic>>();
    expect(mems3.where((m) => m['id'] == fromMsgId), isEmpty);
    final newMem = mems3.singleWhere((m) => m['id'] == newId);
    expect(newMem['body'], '现在改喝热拿铁了');
    expect(newMem['sourceMessageId'], isNull);

    // 5. Delete memory via DELETE /api/memories/:pid/:id
    final delRes = await req('DELETE', '/api/memories/$pid/$newId');
    expect(delRes.status, 200);
    final mems4 =
        ((((delRes.body['state'] as Map)['partners'] as List).single
                    as Map)['memories']
                as List)
            .cast<Map<String, dynamic>>();
    expect(mems4.where((m) => m['id'] == newId), isEmpty);

    // 6. Codex 08 Batch 1: separate eventDay vs validUntil, keepBoth conflict resolution, and >200-message around locate
    final datedRes = await req(
      'POST',
      '/api/memories',
      json: {
        'partnerId': pid,
        'type': '关系里程碑',
        'label': '海边约定',
        'body': '一起去看海',
        'eventDay': '2026-12-25',
        'validUntil': '2020-01-01',
        'confirmed': true,
      },
    );
    expect(datedRes.status, 200);
    final datedId = datedRes.body['id'] as int;
    final datedMem =
        ((((datedRes.body['state'] as Map)['partners'] as List).single
                    as Map)['memories']
                as List)
            .cast<Map<String, dynamic>>()
            .singleWhere((m) => m['id'] == datedId);
    expect(datedMem['eventDay'], '2026-12-25');
    expect(datedMem['validUntil'], isNotNull);
    // Expired validUntil excludes it from active recallMemories while keeping eventDay intact
    expect(store.recallMemories(pid).any((r) => r['id'] == datedId), isFalse);

    // Duplicate label -> 409 with conflictKind & canKeepBoth -> resolve with keepBoth: true
    final dupRes = await req(
      'POST',
      '/api/memories',
      json: {
        'partnerId': pid,
        'type': '关系里程碑',
        'label': '海边约定',
        'body': '第二次海边约定',
        'confirmed': true,
      },
    );
    expect(dupRes.status, 409);
    expect(dupRes.body['conflictKind'], 'same_label');
    expect(dupRes.body['canKeepBoth'], isTrue);
    final keepBothRes = await req(
      'POST',
      '/api/memories',
      json: {
        'partnerId': pid,
        'type': '关系里程碑',
        'label': '海边约定',
        'body': '第二次海边约定',
        'confirmed': true,
        'keepBoth': true,
      },
    );
    expect(keepBothRes.status, 200);
    final bothId = keepBothRes.body['id'] as int;
    final afterBoth =
        ((((keepBothRes.body['state'] as Map)['partners'] as List).single
                    as Map)['memories']
                as List)
            .cast<Map<String, dynamic>>();
    expect(afterBoth.any((m) => m['id'] == datedId), isTrue);
    expect(afterBoth.any((m) => m['id'] == bothId), isTrue);

    // Long session (>220 messages): early message is outside default 200-limit,
    // but ?around=<id> loads its window cleanly; deleted id returns found=false, deleted=true.
    final sidLong = store.newSession(pid);
    int? earlyMsgId;
    for (var i = 0; i < 115; i++) {
      final t = store.beginTurn(pid, sidLong, '长会话用户输入 #$i');
      store.finish(pid, t, '长会话回复 #$i', 'complete');
      if (i == 2) earlyMsgId = t.assistantId;
    }
    final defaultMsgs =
        (await req(
              'GET',
              '/api/sessions/$pid/$sidLong/messages',
            )).body['messages']
            as List;
    expect(defaultMsgs.length, 200);
    expect(defaultMsgs.any((m) => (m as Map)['id'] == earlyMsgId), isFalse);

    final aroundRes = await req(
      'GET',
      '/api/sessions/$pid/$sidLong/messages?around=$earlyMsgId&radius=20',
    );
    expect(aroundRes.status, 200);
    expect(aroundRes.body['found'], isTrue);
    final aroundMsgs = (aroundRes.body['messages'] as List)
        .cast<Map<String, dynamic>>();
    expect(aroundMsgs.any((m) => m['id'] == earlyMsgId), isTrue);

    final missingRes = await req(
      'GET',
      '/api/sessions/$pid/$sidLong/messages?around=9999999&radius=20',
    );
    expect(missingRes.status, 200);
    expect(missingRes.body['found'], isFalse);
    expect(missingRes.body['deleted'], isTrue);
  });

  test('Codex P0 #4 / P1 #6: /api/updater/install atomic lock blocks duplicate install & account switch (409), failed install persists cancelled stream', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('astralis_install_mutex_');
    final root = DataRoot(dir);
    final mgr = ProfileManager(root);
    await mgr.initialize();
    final second = await mgr.createProfile(displayName: '第二账户');
    final activeStore = mgr.store!;

    final streamStarted = Completer<void>();
    final fakeClient = _ControllableChatClient(
      onListen: () {
        if (!streamStarted.isCompleted) streamStarted.complete();
      },
    );
    final gate = Completer<void>();
    late final AstralisWebBridge bridge;
    final fakeUpdater = _GatedUpdateService(
      lockRoot: root,
      onInstall: () async {
        await bridge.prepareForUpdateInstall();
        await gate.future;
        throw StateError('simulated_install_failure');
      },
      onReset: () => bridge.recoverFromFailedUpdateInstall(),
    );
    bridge = AstralisWebBridge(
      accounts: mgr,
      updateService: fakeUpdater,
      themeController: ThemeController(storageDirectory: activeStore.directory),
      token: 'mutex-test-token-123456',
      client: fakeClient,
      catalog: const OpenAiCatalog(),
    );
    final port = await bridge.start();
    addTearDown(() async {
      fakeClient.finish();
      await bridge.close();
      mgr.dispose();
      try { dir.deleteSync(recursive: true); } catch (_) {}
    });

    Future<({int status, String body})> post(String path, [Map<String, Object?>? json]) async {
      final hc = HttpClient();
      try {
        final req = await hc.postUrl(Uri.parse('http://127.0.0.1:$port$path'));
        req.headers.set('X-Astralis-Token', 'mutex-test-token-123456');
        req.headers.contentType = ContentType.json;
        if (json != null) req.write(jsonEncode(json));
        final res = await req.close();
        return (status: res.statusCode, body: await utf8.decoder.bind(res).join());
      } finally {
        hc.close(force: true);
      }
    }

    // Seed provider + partner via HTTP API
    final provRes = await post('/api/providers', {
      'name': 'Mock',
      'base': 'http://127.0.0.1:9999/v1',
      'apiKey': 'sk-mock',
      'models': ['m1'],
    });
    expect(provRes.status, 200);
    final st = (jsonDecode(provRes.body) as Map<String, dynamic>)['state'] as Map<String, dynamic>;
    final modelId = ((st['models'] as List).first as Map)['id'] as int;
    final partRes = await post('/api/partners', {
      'name': '测试伙伴',
      'description': 'desc',
      'modelId': modelId,
    });
    expect(partRes.status, 200);
    final partBody = jsonDecode(partRes.body) as Map<String, dynamic>;
    final pid = partBody['id'] as int;
    final sid = partBody['sessionId'] as int;

    // Start an active SSE chat stream (never emits done)
    final chatHc = HttpClient();
    addTearDown(() => chatHc.close(force: true));
    final chatReq = await chatHc.postUrl(Uri.parse('http://127.0.0.1:$port/api/chat/stream'));
    chatReq.headers.set('X-Astralis-Token', 'mutex-test-token-123456');
    chatReq.headers.contentType = ContentType.json;
    chatReq.write(jsonEncode({'partnerId': pid, 'sessionId': sid, 'input': 'hello'}));
    final chatRes = await chatReq.close();
    expect(chatRes.statusCode, 200);
    final chatDone = utf8.decoder.bind(chatRes).drain<void>();
    await streamStarted.future.timeout(const Duration(seconds: 5));

    // 1. Start first install (acquires lock and waits at gate)
    final firstInstall = post('/api/updater/install');
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(bridge.isUpdateInstalling, isTrue);

    // 2. Duplicate install & account switch MUST both get 409 and MUST NOT unlock first install
    final dupInstall = await post('/api/updater/install');
    expect(dupInstall.status, 409);
    expect(bridge.isUpdateInstalling, isTrue);

    final switchAttempt = await post('/api/accounts/switch', {'profileId': second.id});
    expect(switchAttempt.status, 409);
    expect(bridge.isUpdateInstalling, isTrue);

    // 3. Release gate with simulated install failure -> lock released, stream persisted as 'cancelled'
    gate.complete();
    final firstRes = await firstInstall;
    expect(firstRes.status, 500);
    expect(bridge.isUpdateInstalling, isFalse);

    await chatDone;
    final msgs = activeStore.messages(pid, sid);
    final aiMsg = msgs.lastWhere((m) => m['role'] == 'assistant');
    expect(aiMsg['state'], 'cancelled');
  });

  test('Plan 09 Round 2: drain timeout aborts install & recovers, /api/health has zero backup side-effects, background check honors 24h remindLater', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('astralis_r2_bridge_');
    final root = DataRoot(dir);
    final mgr = ProfileManager(root);
    await mgr.initialize();
    final first = await mgr.createProfile(displayName: '主账户');
    final highSchemaProf = await mgr.createProfile(displayName: '高版本副账户');
    final third = await mgr.createProfile(displayName: '兼容副账户');
    await mgr.switchProfile(first.id);

    // Bump secondary profile DB schema above current app maxSchema
    final highRoot = mgr.dataRootFor(highSchemaProf.id);
    final rawHigh = sqlite3.open(highRoot.dbFile.path);
    rawHigh.execute('PRAGMA user_version = ${Store.schemaVersion + 5};');
    rawHigh.close();
    if (highRoot.backupsDir.existsSync()) {
      highRoot.backupsDir.deleteSync(recursive: true);
    }

    // Signed update manifest server
    final kp = await Ed25519().newKeyPair();
    final pubB64 = base64Encode((await kp.extractPublicKey()).bytes);
    final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    srv.listen((req) async {
      final m = <String, Object?>{
        'channel': 'stable',
        'version': '0.15.0',
        'build': 90,
        'published_at': '2026-12-22T09:00:00Z',
        'min_app_version': '0.11.0',
        'schema_version': Store.schemaVersion,
        'package_url': 'http://127.0.0.1:${srv.port}/pkg.zip',
        'sha256': 'f' * 64,
        'size_bytes': 123,
        'notes_md': 'r2',
      };
      final sig = await Ed25519().sign(
        utf8.encode(canonicalManifestPayload(m)),
        keyPair: kp,
      );
      m['signature_ed25519'] = base64Encode(sig.bytes);
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(m));
      await req.response.close();
    });

    final theme = ThemeController(storageDirectory: mgr.store!.directory);
    late AstralisWebBridge bridge;
    final updSvc = _DrainTestableUpdateService(
      lockRoot: root,
      manifestUrl: Uri.parse('http://127.0.0.1:${srv.port}/index.json'),
      publicKeyBase64: pubB64,
      onBeforeInstall: () => bridge.prepareForUpdateInstall(),
      onInstallFailed: () => bridge.recoverFromFailedUpdateInstall(),
      assertInstallBarrierHeld: () => bridge.assertInstallBarrierHeld(),
    );
    bridge = AstralisWebBridge(
      accounts: mgr,
      themeController: theme,
      token: 'r2-bridge-token-123456',
      updateService: updSvc,
      installDrainTimeout: const Duration(milliseconds: 400),
    );
    final port = await bridge.start(port: 0);
    addTearDown(() async {
      await srv.close(force: true);
      await bridge.close();
      theme.dispose();
      mgr.dispose();
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    Future<({int status, Map<String, dynamic> body})> req(
      String method,
      String path, {
      Map<String, dynamic>? json,
    }) async {
      final hc = HttpClient();
      try {
        final r = await hc.openUrl(
          method,
          Uri.parse('http://127.0.0.1:$port$path'),
        );
        r.headers.set('X-Astralis-Token', 'r2-bridge-token-123456');
        if (json != null) {
          r.headers.contentType = ContentType.json;
          r.write(jsonEncode(json));
        }
        final res = await r.close();
        final txt = await utf8.decoder.bind(res).join();
        return (
          status: res.statusCode,
          body: jsonDecode(txt) as Map<String, dynamic>,
        );
      } finally {
        hc.close(force: true);
      }
    }

    // 1. P1 #13: repeated /api/health reports incompatible secondary profile with ZERO backup side-effects
    for (var i = 0; i < 3; i++) {
      final h = await req('GET', '/api/health');
      expect(h.status, 200);
      expect(h.body['ok'], isFalse);
      expect(h.body['allProfilesCompatible'], isFalse);
    }
    expect(
      highRoot.backupsDir.existsSync(),
      isFalse,
      reason: 'Repeated /api/health MUST NOT create preserved-newer backup copies',
    );

    // 2. P1 #13: switching to high-schema profile returns 409 newer_schema_conflict, compatible profile still works
    final badSw = await req(
      'POST',
      '/api/accounts/switch',
      json: {'profileId': highSchemaProf.id},
    );
    expect(badSw.status, 409);
    expect(badSw.body['error'], 'newer_schema_conflict');
    expect(badSw.body['rollbackConflict'], isNotNull);
    final goodSw = await req(
      'POST',
      '/api/accounts/switch',
      json: {'profileId': third.id},
    );
    expect(goodSw.status, 200);

    // 3. P1 #12: background check respects 24h remindLater while manual check still shows update
    final c1 = await req('POST', '/api/updater/check', json: {'background': true});
    expect(c1.status, 200);
    expect(c1.body['phase'], 'available');
    await req('POST', '/api/updater/remind-later');
    final cBg = await req('POST', '/api/updater/check', json: {'background': true});
    expect(cBg.body['phase'], 'idle');
    expect(cBg.body['reminderActive'], isTrue);
    final cManual = await req('POST', '/api/updater/check', json: {'background': false});
    expect(cManual.body['phase'], 'available');

    // 4. P0 #4: pre-entered slow ProfileManager op -> drain timeout ABORTS install and releases locks cleanly
    final popStarted = Completer<void>();
    final popGate = Completer<void>();
    final slowStage = mgr.stageProfile(
      '慢账户创建',
      populate: (r) async {
        Store.openRoot(r).close();
        popStarted.complete();
        await popGate.future;
      },
    );
    await popStarted.future.timeout(const Duration(seconds: 5));
    final aborted = await req('POST', '/api/updater/install');
    expect(aborted.status, 500);
    expect(aborted.body['error'], contains('中止'));
    expect(bridge.isUpdateInstalling, isFalse);
    expect(mgr.updateInstallLocked, isFalse);

    popGate.complete();
    await slowStage;

    // 5. P0 #4: pre-entered slow op releasing BEFORE timeout -> drain completes cleanly & barrier verified
    final pop2Started = Completer<void>();
    final pop2Gate = Completer<void>();
    final drainingStage = mgr.stageProfile(
      '可排空账户创建',
      populate: (r) async {
        Store.openRoot(r).close();
        pop2Started.complete();
        await pop2Gate.future;
      },
    );
    await pop2Started.future.timeout(const Duration(seconds: 5));
    final okDrainFut = req('POST', '/api/updater/install');
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(bridge.isUpdateInstalling, isTrue);
    expect(mgr.updateInstallLocked, isTrue);
    expect(updSvc.barrierVerified, isFalse);
    pop2Gate.complete();
    await drainingStage;
    final okDrain = await okDrainFut;
    expect(okDrain.status, 200);
    expect(updSvc.barrierVerified, isTrue);
  });

  test('Plan 09 Round 3 P1 #13: restore non-active high-schema profile succeeds while running instance holds global instance.lock', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('astralis_r3_restore_lock_');
    final root = DataRoot(dir);
    root.rootDir.createSync(recursive: true);
    // Simulate main.dart holding exclusive OS lock on global home.instanceLockFile
    final globalLock = root.instanceLockFile.openSync(mode: FileMode.append);
    globalLock.lockSync(FileLock.exclusive);
    final mgr = ProfileManager(root, ownsGlobalInstanceLock: true);
    await mgr.initialize();
    final mainProf = await mgr.createProfile(displayName: '正常主账户');
    final conflictProf = await mgr.createProfile(displayName: '待恢复高版本账户');

    // Seed recognizable pre-update snapshot + later newer schema DB in conflictProf
    await mgr.switchProfile(conflictProf.id);
    final cRoot = mgr.dataRootFor(conflictProf.id);
    final cStore = mgr.store!;
    final oldPid = cStore.savePartner(null, {
      'name': '升级前伙伴',
      'description': 'snapshot partner',
    });
    final oldSid = cStore.newSession(oldPid);
    final t1 = cStore.beginTurn(oldPid, oldSid, '快照前消息');
    cStore.finish(oldPid, t1, '快照前回复', 'complete');
    cRoot.backupsDir.createSync(recursive: true);
    final snapFile = File(
      '${cRoot.backupsDir.path}/pre-update-0.11.1-v${Store.schemaVersion}-1000.sqlite3',
    );
    cStore.snapshot(snapFile);
    final t2 = cStore.beginTurn(oldPid, oldSid, '新版新增消息');
    cStore.finish(oldPid, t2, '新版新增回复', 'complete');

    // Switch back to healthy mainProf so conflictProf is inactive
    await mgr.switchProfile(mainProf.id);
    final bumped = sqlite3.open(cRoot.dbFile.path);
    bumped.execute('PRAGMA user_version = ${Store.schemaVersion + 5};');
    bumped.close();

    final theme = ThemeController(storageDirectory: mgr.store!.directory);
    final bridge = AstralisWebBridge(
      accounts: mgr,
      themeController: theme,
      token: 'r3-restore-token-123456',
      updateService: LocalUpdateService(store: null, lockRoot: root),
    );
    final port = await bridge.start(port: 0);
    addTearDown(() async {
      await bridge.close();
      theme.dispose();
      mgr.dispose();
      try {
        globalLock.unlockSync();
      } catch (_) {}
      globalLock.closeSync();
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    Future<({int status, Map<String, dynamic> body})> req(
      String method,
      String path, {
      Map<String, dynamic>? json,
    }) async {
      final hc = HttpClient();
      try {
        final r = await hc.openUrl(
          method,
          Uri.parse('http://127.0.0.1:$port$path'),
        );
        r.headers.set('X-Astralis-Token', 'r3-restore-token-123456');
        if (json != null) {
          r.headers.contentType = ContentType.json;
          r.write(jsonEncode(json));
        }
        final res = await r.close();
        final txt = await utf8.decoder.bind(res).join();
        return (
          status: res.statusCode,
          body: jsonDecode(txt) as Map<String, dynamic>,
        );
      } finally {
        hc.close(force: true);
      }
    }

    // 1. Switch returns 409 newer_schema_conflict with valid snapshot & preserved copy
    final sw409 = await req(
      'POST',
      '/api/accounts/switch',
      json: {'profileId': conflictProf.id},
    );
    expect(sw409.status, 409);
    expect(sw409.body['error'], 'newer_schema_conflict');
    final rc = sw409.body['rollbackConflict'] as Map<String, dynamic>;
    expect(rc['preUpdateSnapshotPath'], isNotEmpty);
    final preservedPath = rc['preservedNewDbCopyPath'] as String;
    expect(File(preservedPath).existsSync(), isTrue);

    // 2. Restore succeeds EVEN THOUGH global home.instanceLockFile is held exclusively!
    final restored = await req(
      'POST',
      '/api/updater/restore-snapshot',
      json: {'profileId': conflictProf.id},
    );
    expect(restored.status, 200, reason: '${restored.body}');
    expect(restored.body['ok'], isTrue);

    // 3. Preserved newer copy stays untouched at higher schema
    final checkNew = sqlite3.open(preservedPath, mode: OpenMode.readOnly);
    expect(
      checkNew.select('PRAGMA user_version').single.values.single,
      Store.schemaVersion + 5,
    );
    checkNew.close();

    // 4. Re-opening the recovered profile now succeeds and contains the pre-update partner
    final swOk = await req(
      'POST',
      '/api/accounts/switch',
      json: {'profileId': conflictProf.id},
    );
    expect(swOk.status, 200);
    final st = await req('GET', '/api/state');
    final partners = st.body['partners'] as List;
    expect(partners.any((p) => (p as Map)['name'] == '升级前伙伴'), isTrue);
  });
}

class _DrainTestableUpdateService extends LocalUpdateService {
  _DrainTestableUpdateService({
    required super.lockRoot,
    required super.manifestUrl,
    required super.publicKeyBase64,
    required super.onBeforeInstall,
    required super.onInstallFailed,
    required super.assertInstallBarrierHeld,
  }) : super(store: null, betaChannelEnabled: false);

  bool barrierVerified = false;

  @override
  Future<void> launchInstallerAndExit() async {
    try {
      await onBeforeInstall?.call();
      assertInstallBarrierHeld?.call();
      barrierVerified = true;
    } catch (_) {
      await onInstallFailed?.call();
      rethrow;
    }
  }
}

class _GatedUpdateService extends LocalUpdateService {
  _GatedUpdateService({
    required super.lockRoot,
    required this.onInstall,
    required this.onReset,
  }) : super(store: null, betaChannelEnabled: false);

  final Future<void> Function() onInstall;
  final Future<void> Function() onReset;

  @override
  Future<void> launchInstallerAndExit() async {
    try {
      await onInstall();
    } catch (_) {
      await onReset();
      rethrow;
    }
  }
}

class _FailingChatClient implements ChatClient {
  @override
  Stream<String> stream({
    required String base,
    required String model,
    required String secret,
    required List<PromptMessage> messages,
    void Function()? onAccepted,
  }) => Stream<String>.error(const ChatProblem('upstream', '模拟上游中断'));
}

class _CapturingChatClient implements ChatClient {
  _CapturingChatClient(this.onMessages);
  final void Function(List<PromptMessage>) onMessages;

  @override
  Stream<String> stream({
    required String base,
    required String model,
    required String secret,
    required List<PromptMessage> messages,
    void Function()? onAccepted,
  }) {
    onMessages(messages);
    return Stream.value('好的，我看到了引用。');
  }
}

class _ControllableChatClient implements ChatClient {
  _ControllableChatClient({this.onListen});
  void Function()? onListen;
  StreamController<String>? _ctrl;

  void reset({void Function()? onListen}) {
    this.onListen = onListen;
    _ctrl = null;
  }

  void emit(String text) {
    final c = _ctrl;
    if (c != null && !c.isClosed) c.add(text);
  }

  void finish() {
    final c = _ctrl;
    if (c != null && !c.isClosed) c.close();
  }

  @override
  Stream<String> stream({
    required String base,
    required String model,
    required String secret,
    required List<PromptMessage> messages,
    void Function()? onAccepted,
  }) {
    final c = StreamController<String>(onListen: () => onListen?.call());
    _ctrl = c;
    return c.stream;
  }
}
