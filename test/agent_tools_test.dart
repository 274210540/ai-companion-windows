import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:companion/agent_tools.dart';
import 'package:companion/chat.dart';
import 'package:companion/local_files.dart';
import 'package:companion/store.dart';
import 'package:companion/theme_palette.dart';
import 'package:companion/web_bridge.dart';

void main() {
  test('Batch 2: Permission gating disables tools when global OFF, chatOnly, or RP session', () async {
    final dir = Directory.systemTemp.createTempSync('astralis_agent_gate_');
    final store = Store.open(dir);
    addTearDown(() {
      store.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    final pid = store.savePartner(null, {'name': '绫华', 'description': '测试'});
    store.tools.setPartner(pid, PermissionMode.full, const {});

    // 1. Global OFF -> null
    store.tools.setEnabled(false);
    expect(store.tools.enabled, isFalse);
    expect(
      AgentTools.build(
        store: store,
        partnerId: pid,
        isRp: false,
        isValid: () => true,
        cancelFuture: Completer<void>().future,
        onApproval: (_) async => AgentApprovalOutcome.denied,
      ),
      isNull,
    );

    // 2. Global ON -> tools built
    store.tools.setEnabled(true);
    store.tools.ensureDefaultCapabilitiesEnabled();
    final fullTask = AgentTools.build(
      store: store,
      partnerId: pid,
      isRp: false,
      isValid: () => true,
      cancelFuture: Completer<void>().future,
      onApproval: (_) async => AgentApprovalOutcome.denied,
    );
    expect(fullTask, isNotNull);
    final names = fullTask!.tools
        .map((t) => (t['function'] as Map)['name'] as String)
        .toSet();
    expect(
      names,
      containsAll([
        'get_system_time',
        'get_system_info',
        'list_files',
        'read_text',
        'find_files',
        'search_text',
        'write_text',
        'patch_text',
        'document_inspect',
        'document_edit',
        'archive_list',
        'archive_read',
        'git_status',
        'git_diff',
        'run_powershell',
      ]),
    );

    // 3. RP session -> null even in full mode
    expect(
      AgentTools.build(
        store: store,
        partnerId: pid,
        isRp: true,
        isValid: () => true,
        cancelFuture: Completer<void>().future,
        onApproval: (_) async => AgentApprovalOutcome.denied,
      ),
      isNull,
    );

    // 4. chatOnly partner -> null even when global ON
    store.chatOnly(pid);
    expect(
      AgentTools.build(
        store: store,
        partnerId: pid,
        isRp: false,
        isValid: () => true,
        cancelFuture: Completer<void>().future,
        onApproval: (_) async => AgentApprovalOutcome.denied,
      ),
      isNull,
    );

    // 5. get_system_info is strictly gated by Capability.files
    store.tools.setPartner(pid, PermissionMode.full, const {'files'});
    final noFilesTask = AgentTools.build(
      store: store,
      partnerId: pid,
      isRp: false,
      isValid: () => true,
      cancelFuture: Completer<void>().future,
      onApproval: (_) async => AgentApprovalOutcome.denied,
    )!;
    final noFilesNames = noFilesTask.tools
        .map((t) => (t['function'] as Map)['name'] as String)
        .toSet();
    expect(noFilesNames, contains('get_system_time'));
    expect(noFilesNames, isNot(contains('get_system_info')));
    expect(noFilesNames, isNot(contains('read_text')));
    expect(noFilesNames, isNot(contains('document_edit')));
    expect(noFilesNames, isNot(contains('archive_read')));
    await expectLater(
      () => noFilesTask.run('get_system_info', const {}),
      throwsA(isA<LocalFailure>()),
    );
  });

  test('Batch 2: Full permission executes time, write/read/search, and PowerShell WITHOUT confirmation while enforcing hard guardrails and audit logs', () async {
    final dir = Directory.systemTemp.createTempSync('astralis_agent_full_');
    final workBase = Directory(p.join(Directory.current.path, 'build'))
      ..createSync(recursive: true);
    final workDir = workBase.createTempSync('astralis_work_');
    final store = Store.open(dir);
    addTearDown(() {
      store.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
      if (workDir.existsSync()) workDir.deleteSync(recursive: true);
    });

    final pid = store.savePartner(null, {'name': '胡桃', 'description': '测试'});
    store.tools.setEnabled(true);
    store.tools.ensureDefaultCapabilitiesEnabled();
    store.tools.setPartner(pid, PermissionMode.full, const {});

    var approvalCalls = 0;
    final fixedNow = DateTime(2026, 12, 20, 16, 42, 15);
    final task = AgentTools.build(
      store: store,
      partnerId: pid,
      isRp: false,
      isValid: () => true,
      cancelFuture: Completer<void>().future,
      nowProvider: () => fixedNow,
      onApproval: (_) async {
        approvalCalls++;
        return AgentApprovalOutcome.denied;
      },
    )!;

    // 1. get_system_time
    final timeOut = await task.run('get_system_time', const {});
    expect(timeOut, contains('2026-12-20 16:42:15'));
    expect(timeOut, contains('星期日'));

    // 2. write_text + read_text + list_files + search_text (all ZERO confirmation in full mode!)
    final notePath = p.join(workDir.path, 'notes.md');
    final writeOut = await task.run('write_text', {
      'path': notePath,
      'content': '第一行星澜测试\n',
    });
    expect(writeOut, contains('已写入'));

    final appendOut = await task.run('write_text', {
      'path': notePath,
      'content': '第二行追加内容',
      'append': true,
    });
    expect(appendOut, contains('已追加写入'));

    final readOut = await task.run('read_text', {'path': notePath});
    expect(readOut, contains('第一行星澜测试'));
    expect(readOut, contains('第二行追加内容'));

    final searchOut = await task.run('search_text', {
      'path': workDir.path,
      'query': '星澜测试',
    });
    expect(searchOut, contains('notes.md:1'));

    await task.run('patch_text', {
      'path': notePath,
      'old_text': '第一行星澜测试',
      'new_text': '第一行已修正',
    });
    expect(File(notePath).readAsStringSync(), '第一行已修正\n第二行追加内容');
    await expectLater(
      () => task.run('patch_text', {
        'path': notePath,
        'old_text': '不存在的内容',
        'new_text': '不能改变',
      }),
      throwsA(isA<LocalFailure>()),
    );
    expect(File(notePath).readAsStringSync(), '第一行已修正\n第二行追加内容');

    // 3. run_powershell executes WITHOUT confirmation in full mode and redacts credentials!
    final psOut = await task.run('run_powershell', {
      'workingDirectory': workDir.path,
      'command': 'Write-Output "HELLO_AGENT_PS"; Write-Output "api_key=sk-1234567890abcdef123456"',
    });
    expect(psOut, contains('退出码：0'));
    expect(psOut, contains('HELLO_AGENT_PS'));
    expect(psOut, contains('[已隐去疑似凭据]'));
    expect(psOut, isNot(contains('sk-1234567890abcdef')));
    await expectLater(
      () => task.run('run_powershell', {
        'workingDirectory': workDir.path,
        'command': 'exit 7',
      }),
      throwsA(
        isA<LocalFailure>().having(
          (e) => e.message,
          'message',
          contains('退出码：7'),
        ),
      ),
    );

    // ZERO approval prompts occurred in full mode!
    expect(approvalCalls, 0);

    // 4. Hard guardrails still block system dirs, secret filenames, and elevation even in full mode!
    await expectLater(
      () => task.run('write_text', {
        'path': r'C:\Windows\System32\evil.txt',
        'content': 'nope',
      }),
      throwsA(isA<LocalFailure>()),
    );
    await expectLater(
      () => task.run('write_text', {
        'path': p.join(workDir.path, 'password_backup.txt'),
        'content': 'nope',
      }),
      throwsA(isA<LocalFailure>()),
    );
    await expectLater(
      () => task.run('run_powershell', {
        'workingDirectory': workDir.path,
        'command': 'Start-Process cmd -Verb RunAs',
      }),
      throwsA(isA<LocalFailure>()),
    );

    // 5. All runs logged into tool_runs audit table
    final runs = store.tools.runs(partner: pid);
    expect(runs.length, greaterThanOrEqualTo(6));
    expect(
      runs.any(
        (r) => r['action'] == '执行 PowerShell 命令' && r['decision'] == '已完成',
      ),
      isTrue,
    );
    expect(
      runs.any(
        (r) =>
            r['action'] == '执行 PowerShell 命令' &&
            r['decision'] == '失败' &&
            r['reason'] == 'PowerShell 退出码：7',
      ),
      isTrue,
    );
    expect(
      runs.any((r) => r['action'] == '写入文本文件' && r['decision'] == '已完成'),
      isTrue,
    );
  });

  test('Batch 2: OpenAiClient multi-step ReAct loop + WebBridge SSE tool_start/tool_approval/tool_result end-to-end', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('astralis_agent_sse_');
    final workBase = Directory(p.join(Directory.current.path, 'build'))
      ..createSync(recursive: true);
    final workDir = workBase.createTempSync('astralis_sse_work_');
    final store = Store.open(dir);
    final theme = ThemeController(storageDirectory: dir);
    const token = 'b2-agent-sse-token-123456';

    // Mock OpenAI-compatible SSE server driving a 2-step tool loop:
    // Step 0: calls get_system_time (empty args "") + write_text (requires approval in review mode)
    // Step 1: receives both tool outputs and streams final natural-language answer.
    var llmPass = 0;
    final recordedPayloads = <Map<String, dynamic>>[];
    final mockLlm = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final targetFile = p.join(workDir.path, 'agent_out.txt');
    mockLlm.listen((req) async {
      final raw = await utf8.decodeStream(req);
      recordedPayloads.add(jsonDecode(raw) as Map<String, dynamic>);
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      );
      if (llmPass == 0) {
        llmPass++;
        // Emit two parallel tool calls in one turn (one with empty args "")
        final call1 = {
          'choices': [
            {
              'delta': {
                'tool_calls': [
                  {
                    'index': 0,
                    'id': 'call_time_0',
                    'type': 'function',
                    'function': {'name': 'get_system_time', 'arguments': ''},
                  },
                ],
              },
            },
          ],
        };
        final call2 = {
          'choices': [
            {
              'delta': {
                'tool_calls': [
                  {
                    'index': 1,
                    'id': 'call_write_1',
                    'type': 'function',
                    'function': {
                      'name': 'write_text',
                      'arguments': jsonEncode({
                        'path': targetFile,
                        'content': '星澜真实写入验证',
                      }),
                    },
                  },
                ],
              },
              'finish_reason': 'tool_calls',
            },
          ],
        };
        req.response.write('data: ${jsonEncode(call1)}\n\n');
        req.response.write('data: ${jsonEncode(call2)}\n\n');
        req.response.write('data: [DONE]\n\n');
      } else {
        final finalChunk = {
          'choices': [
            {
              'delta': {'content': '已为你查明当前时间并写入文件！'},
              'finish_reason': 'stop',
            },
          ],
        };
        req.response.write('data: ${jsonEncode(finalChunk)}\n\n');
        req.response.write('data: [DONE]\n\n');
      }
      await req.response.close();
    });

    final bridge = AstralisWebBridge(
      store: store,
      themeController: theme,
      token: token,
      client: const OpenAiClient(allowLoopback: true),
      nowProvider: () => DateTime(2026, 12, 20, 17, 5, 0),
    );
    final port = await bridge.start(port: 0);
    final http = HttpClient();
    addTearDown(() async {
      http.close(force: true);
      await bridge.close();
      await mockLlm.close(force: true);
      theme.dispose();
      store.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
      if (workDir.existsSync()) workDir.deleteSync(recursive: true);
    });

    Future<({int status, Map<String, dynamic> body})> apiReq(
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

    // Configure model + partner in REVIEW mode (so get_system_time auto-runs, write_text asks approval)
    final prov = store.saveProvider(
      name: 'MockLLM',
      kind: 'openai_compatible',
      base: 'http://127.0.0.1:${mockLlm.port}/v1',
      reference: 'ref_mock_llm',
      enabled: true,
      models: [
        CatalogModel(
          'mock-agent',
          name: 'mock-agent',
          enabled: true,
          source: 'manual',
          fetchedAt: 1,
        ),
      ],
      checkedAt: 1,
    );
    final modelId = store.catalog(prov).first['id'] as int;
    final pid = store.savePartner(null, {'name': '芙宁娜', 'description': '测试'});
    store.assignModel(pid, modelId);
    final sid = store.newSession(pid);

    // Enable global tools via Web API -> auto-enables files & commands!
    final globalRes = await apiReq(
      'PUT',
      '/api/permissions/global',
      json: {'enabled': true},
    );
    expect(globalRes.status, 200);
    final caps = (globalRes.body['state'] as Map)['toolCapabilities'] as Map;
    expect(caps['files'], isTrue);
    expect(caps['commands'], isTrue);

    await apiReq(
      'PUT',
      '/api/permissions/$pid',
      json: {'mode': 'review', 'chatOnly': false, 'blocked': <String>[]},
    );

    // Open SSE chat stream and approve the pending write_text call live!
    final req = await http.postUrl(
      Uri.parse('http://127.0.0.1:$port/api/chat/stream'),
    );
    req.headers.set('X-Astralis-Token', token);
    req.headers.contentType = ContentType.json;
    req.write(
      jsonEncode({'partnerId': pid, 'sessionId': sid, 'input': '查一下时间并帮我写个文件'}),
    );
    final res = await req.close();
    expect(res.statusCode, 200);

    final events = <({String type, Map<String, dynamic> data})>[];
    var buf = '';
    await for (final chunk in utf8.decoder.bind(res)) {
      buf += chunk;
      while (buf.contains('\n\n')) {
        final idx = buf.indexOf('\n\n');
        final rawEvent = buf.substring(0, idx);
        buf = buf.substring(idx + 2);
        var evType = 'message';
        var dataStr = '';
        for (final ln in rawEvent.split('\n')) {
          if (ln.startsWith('event:')) evType = ln.substring(6).trim();
          if (ln.startsWith('data:')) dataStr += ln.substring(5).trim();
        }
        if (dataStr.isEmpty) continue;
        final payload = jsonDecode(dataStr) as Map<String, dynamic>;
        events.add((type: evType, data: payload));
        if (evType == 'tool_approval') {
          final approvalId = payload['approvalId'] as String;
          final apr = await apiReq(
            'POST',
            '/api/tools/approvals/$approvalId',
            json: {'approved': true},
          );
          expect(apr.status, 200);
        }
      }
    }

    // Verify SSE lifecycle events
    expect(events.where((e) => e.type == 'tool_start').length, 2);
    expect(events.where((e) => e.type == 'tool_approval').length, 1);
    expect(events.where((e) => e.type == 'tool_result').length, 2);
    expect(
      events
          .where((e) => e.type == 'tool_result')
          .every((e) => e.data['ok'] == true),
      isTrue,
    );
    final doneEv = events.lastWhere((e) => e.type == 'done');
    expect(doneEv.data['state'], 'complete');
    expect(doneEv.data['body'], contains('已为你查明当前时间并写入文件'));

    // Verify file was actually written on disk!
    expect(File(targetFile).existsSync(), isTrue);
    expect(File(targetFile).readAsStringSync(), '星澜真实写入验证');

    // Verify second LLM pass received both tool results
    expect(recordedPayloads.length, 2);
    final secondMsgs = (recordedPayloads[1]['messages'] as List)
        .cast<Map<String, dynamic>>();
    final toolMsgs = secondMsgs.where((m) => m['role'] == 'tool').toList();
    expect(toolMsgs.length, 2);
    expect(toolMsgs[0]['content'], contains('2026-12-20 17:05:00'));
    expect(toolMsgs[1]['content'], contains('已写入'));

    // Verify GET /api/tools/runs returns audit records
    final runsRes = await apiReq('GET', '/api/tools/runs?partnerId=$pid');
    expect(runsRes.status, 200);
    final runsList = (runsRes.body['runs'] as List)
        .cast<Map<String, dynamic>>();
    expect(runsList.length, greaterThanOrEqualTo(2));

    // Verify ASK mode denial recovers gracefully without crashing the stream
    await apiReq(
      'PUT',
      '/api/permissions/$pid',
      json: {'mode': 'ask', 'chatOnly': false, 'blocked': <String>[]},
    );
    llmPass = 0;
    final denyReq = await http.postUrl(
      Uri.parse('http://127.0.0.1:$port/api/chat/stream'),
    );
    denyReq.headers.set('X-Astralis-Token', token);
    denyReq.headers.contentType = ContentType.json;
    denyReq.write(
      jsonEncode({
        'partnerId': pid,
        'sessionId': sid,
        'input': '再试一次但这次我拒绝写文件',
      }),
    );
    final denyRes = await denyReq.close();
    expect(denyRes.statusCode, 200);
    final denyEvents = <({String type, Map<String, dynamic> data})>[];
    var denyBuf = '';
    await for (final chunk in utf8.decoder.bind(denyRes)) {
      denyBuf += chunk;
      while (denyBuf.contains('\n\n')) {
        final idx = denyBuf.indexOf('\n\n');
        final rawEvent = denyBuf.substring(0, idx);
        denyBuf = denyBuf.substring(idx + 2);
        var evType = 'message';
        var dataStr = '';
        for (final ln in rawEvent.split('\n')) {
          if (ln.startsWith('event:')) evType = ln.substring(6).trim();
          if (ln.startsWith('data:')) dataStr += ln.substring(5).trim();
        }
        if (dataStr.isEmpty) continue;
        final payload = jsonDecode(dataStr) as Map<String, dynamic>;
        denyEvents.add((type: evType, data: payload));
        if (evType == 'tool_approval') {
          final approvalId = payload['approvalId'] as String;
          await apiReq(
            'POST',
            '/api/tools/approvals/$approvalId',
            json: {'approved': false},
          );
        }
      }
    }
    expect(
      denyEvents.any((e) => e.type == 'tool_result' && e.data['ok'] == false),
      isTrue,
    );
    expect(
      denyEvents.lastWhere((e) => e.type == 'done').data['state'],
      'complete',
    );
    // Verify audit log records '已拒绝' (NOT generic '失败')
    final denyRuns =
        (await apiReq('GET', '/api/tools/runs?partnerId=$pid')).body['runs']
            as List;
    expect(denyRuns.any((r) => (r as Map)['decision'] == '已拒绝'), isTrue);

    // Verify regenerating a tool-executed assistant message is strictly rejected
    final lastAssistantId =
        denyEvents.lastWhere((e) => e.type == 'done').data['assistantId']
            as int;
    final regenToolRes = await apiReq(
      'POST',
      '/api/chat/regenerate',
      json: {'partnerId': pid, 'sessionId': sid, 'messageId': lastAssistantId},
    );
    expect(regenToolRes.status, 400);
    expect('${regenToolRes.body['error']}', contains('不可重新生成'));
  });

  test('Codex 08 blockers: regenerate never sends tools, explicit disable persists, approval shows full 1500-char cmd, live revocation kills running PowerShell & records cancelled, and call budget caps runaway loops', () async {
    final dir = Directory.systemTemp.createTempSync('astralis_codex08_');
    final workBase = Directory(p.join(Directory.current.path, 'build'))
      ..createSync(recursive: true);
    final workDir = workBase.createTempSync('astralis_codex08_work_');
    final store = Store.open(dir);
    final recordedPayloads = <Map<String, dynamic>>[];
    var scenario = 'plain';
    var passCount = 0;

    final fakeLlm = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    fakeLlm.listen((req) async {
      final rawBody = await utf8.decoder.bind(req).join();
      final payload = jsonDecode(rawBody) as Map<String, dynamic>;
      recordedPayloads.add(payload);
      passCount++;

      req.response.statusCode = HttpStatus.ok;
      req.response.headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      );
      if (scenario == 'plain') {
        req.response.write(
          'data: ${jsonEncode({
            'choices': [
              {
                'delta': {'content': '纯文本回复 #$passCount'},
                'finish_reason': 'stop',
              },
            ],
          })}\n\n',
        );
        req.response.write('data: [DONE]\n\n');
      } else if (scenario == 'long_cmd') {
        if (passCount == 1) {
          final longComment = '#${'A' * 1450}';
          final fullCmd = '$longComment\nWrite-Output "TAIL_MARKER_1500"';
          req.response.write(
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {
                    'tool_calls': [
                      {
                        'index': 0,
                        'id': 'call_long_ps',
                        'type': 'function',
                        'function': {
                          'name': 'run_powershell',
                          'arguments': jsonEncode({'command': fullCmd, 'workingDirectory': workDir.path}),
                        },
                      },
                    ],
                  },
                  'finish_reason': 'tool_calls',
                },
              ],
            })}\n\n',
          );
          req.response.write('data: [DONE]\n\n');
        } else {
          req.response.write(
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {'content': '已完成审阅'},
                  'finish_reason': 'stop',
                },
              ],
            })}\n\n',
          );
          req.response.write('data: [DONE]\n\n');
        }
      } else if (scenario == 'budget') {
        if (payload.containsKey('tools')) {
          req.response.write(
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {
                    'tool_calls': [
                      for (var i = 0; i < 6; i++) {
                          'index': i,
                          'id': 'call_b_${passCount}_$i',
                          'type': 'function',
                          'function': {'name': 'get_system_time', 'arguments': '{}'},
                        },
                    ],
                  },
                  'finish_reason': 'tool_calls',
                },
              ],
            })}\n\n',
          );
          req.response.write('data: [DONE]\n\n');
        } else {
          req.response.write(
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {'content': '预算触顶后正常总结'},
                  'finish_reason': 'stop',
                },
              ],
            })}\n\n',
          );
          req.response.write('data: [DONE]\n\n');
        }
      }
      await req.response.close();
    });

    FlutterSecureStorage.setMockInitialValues({'ref_codex08': 'k'});
    const vault = FlutterSecureStorage();
    final provider = store.saveProvider(
      name: 'Mock-Codex08',
      kind: 'openai_compatible',
      base: 'http://127.0.0.1:${fakeLlm.port}/v1',
      reference: 'ref_codex08',
      enabled: true,
      models: [CatalogModel('mock-codex08', enabled: true, window: 32000)],
    );
    final modelId = store.catalog(provider).single['id'] as int;
    final pid = store.savePartner(null, {'name': '芙宁娜', 'description': '测试伙伴'});
    store.assignModel(pid, modelId);
    final sid = store.newSession(pid);
    final bridge = AstralisWebBridge(
      store: store,
      themeController: ThemeController(storageDirectory: dir),
      token: 'tok-codex08',
      vault: vault,
      client: const OpenAiClient(allowLoopback: true),
    );
    final port = await bridge.start();
    final http = HttpClient();

    addTearDown(() async {
      http.close(force: true);
      await bridge.close();
      await fakeLlm.close(force: true);
      store.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
      if (workDir.existsSync()) workDir.deleteSync(recursive: true);
    });

    Future<({int status, Map<String, dynamic> body})> apiReq(
      String method,
      String path, {
      Map<String, dynamic>? json,
    }) async {
      final r = await http.openUrl(
        method,
        Uri.parse('http://127.0.0.1:$port$path'),
      );
      r.headers.set('X-Astralis-Token', 'tok-codex08');
      if (json != null) {
        r.headers.contentType = ContentType.json;
        r.write(jsonEncode(json));
      }
      final res = await r.close();
      final raw = await utf8.decoder.bind(res).join();
      return (
        status: res.statusCode,
        body: raw.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(raw) as Map<String, dynamic>,
      );
    }

    // 1. Explicit disable of both files & commands MUST NOT be overwritten by GET /api/state or global toggle
    await apiReq(
      'PUT',
      '/api/permissions/capabilities',
      json: {
        'capabilities': {'files': false, 'commands': false},
      },
    );
    final stateAfterDisable = await apiReq('GET', '/api/state');
    expect(
      (stateAfterDisable.body['toolCapabilities'] as Map)['files'],
      isFalse,
    );
    expect(
      (stateAfterDisable.body['toolCapabilities'] as Map)['commands'],
      isFalse,
    );
    await apiReq('PUT', '/api/permissions/global', json: {'enabled': true});
    final stateAfterGlobalOn = await apiReq('GET', '/api/state');
    expect(
      (stateAfterGlobalOn.body['toolCapabilities'] as Map)['files'],
      isFalse,
    );
    expect(
      (stateAfterGlobalOn.body['toolCapabilities'] as Map)['commands'],
      isFalse,
    );

    // Re-enable explicitly via global capabilities endpoint
    await apiReq(
      'PUT',
      '/api/permissions/capabilities',
      json: {
        'capabilities': {'files': true, 'commands': true},
      },
    );
    await apiReq(
      'PUT',
      '/api/permissions/$pid',
      json: {'mode': 'full', 'chatOnly': false, 'blocked': <String>[]},
    );

    // 2. Normal text turn followed by regenerate -> regenerate payload MUST NOT contain `tools`
    scenario = 'plain';
    passCount = 0;
    recordedPayloads.clear();
    Future<List<({String type, Map<String, dynamic> data})>> readSse(
      String path,
      Map<String, dynamic> body, {
      Future<void> Function(String type, Map<String, dynamic> data)? onEvent,
    }) async {
      final r = await http.postUrl(Uri.parse('http://127.0.0.1:$port$path'));
      r.headers.set('X-Astralis-Token', 'tok-codex08');
      r.headers.contentType = ContentType.json;
      r.write(jsonEncode(body));
      final res = await r.close();
      expect(res.statusCode, 200);
      final out = <({String type, Map<String, dynamic> data})>[];
      var buf = '';
      await for (final chunk in utf8.decoder.bind(res)) {
        buf += chunk;
        while (buf.contains('\n\n')) {
          final idx = buf.indexOf('\n\n');
          final raw = buf.substring(0, idx);
          buf = buf.substring(idx + 2);
          var evType = 'message';
          var dataStr = '';
          for (final ln in raw.split('\n')) {
            if (ln.startsWith('event:')) evType = ln.substring(6).trim();
            if (ln.startsWith('data:')) dataStr += ln.substring(5).trim();
          }
          if (dataStr.isEmpty) continue;
          final data = jsonDecode(dataStr) as Map<String, dynamic>;
          out.add((type: evType, data: data));
          if (onEvent != null) await onEvent(evType, data);
        }
      }
      return out;
    }

    final plainEv = await readSse('/api/chat/stream', {
      'partnerId': pid,
      'sessionId': sid,
      'input': '打个招呼',
    });
    final plainAssistId =
        plainEv.lastWhere((e) => e.type == 'done').data['assistantId'] as int;
    expect(recordedPayloads.last.containsKey('tools'), isTrue);

    recordedPayloads.clear();
    final regenEv = await readSse('/api/chat/regenerate', {
      'partnerId': pid,
      'sessionId': sid,
      'messageId': plainAssistId,
    });
    expect(
      regenEv.lastWhere((e) => e.type == 'done').data['state'],
      'complete',
    );
    expect(recordedPayloads.single.containsKey('tools'), isFalse);

    // 3. Long 1500-char PowerShell command in ask mode -> approval payload MUST contain full untruncated command
    await apiReq(
      'PUT',
      '/api/permissions/$pid',
      json: {'mode': 'ask', 'chatOnly': false, 'blocked': <String>[]},
    );
    scenario = 'long_cmd';
    passCount = 0;
    String? seenDetail;
    int? seenDetailLen;
    await readSse(
      '/api/chat/stream',
      {'partnerId': pid, 'sessionId': sid, 'input': '执行长命令'},
      onEvent: (type, data) async {
        if (type == 'tool_approval') {
          seenDetail = data['detail'] as String?;
          seenDetailLen = (data['detailLength'] as num?)?.toInt();
          // Cancel via partner permission change -> must cancel approval & record '已取消'
          await apiReq(
            'PUT',
            '/api/permissions/$pid',
            json: {'mode': 'ask', 'chatOnly': true},
          );
        }
      },
    );
    expect(seenDetail, isNotNull);
    expect(seenDetail!, contains('TAIL_MARKER_1500'));
    expect(seenDetail!.length, greaterThan(1450));
    expect(seenDetailLen, seenDetail!.length);
    final afterRevokeRuns =
        (await apiReq('GET', '/api/tools/runs?partnerId=$pid')).body['runs']
            as List;
    expect((afterRevokeRuns.first as Map)['decision'], '已取消');

    // 4. Live revocation kills a running 20s PowerShell process immediately & records '已取消'
    if (Platform.isWindows) {
      store.tools.setEnabled(true);
      store.tools.setPartner(pid, PermissionMode.full, const {});
      final task = AgentTools.build(
        store: store,
        partnerId: pid,
        isRp: false,
        isValid: () => true,
        cancelFuture: Completer<void>().future,
        onApproval: (_) async => AgentApprovalOutcome.denied,
      )!;
      final sw = Stopwatch()..start();
      final fut = task.run('run_powershell', {
        'command': 'Start-Sleep -Seconds 20; Write-Output SHOULD_NOT_FINISH',
        'workingDirectory': workDir.path,
        'timeoutSeconds': 25,
      });
      // Trigger real permission revocation after 600ms
      Timer(const Duration(milliseconds: 600), () {
        store.tools.setPartner(pid, PermissionMode.ask, const {'commands'});
      });
      await expectLater(fut, throwsA(isA<LocalFailure>()));
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(6000));
      final killRuns = store.tools.runs(partner: pid);
      expect(killRuns.first['decision'], '已取消');
    }

    // 5. Total tool-call budget caps runaway parallel calls cleanly
    await apiReq(
      'PUT',
      '/api/permissions/$pid',
      json: {'mode': 'full', 'chatOnly': false, 'blocked': <String>[]},
    );
    scenario = 'budget';
    passCount = 0;
    recordedPayloads.clear();
    final budgetEv = await readSse('/api/chat/stream', {
      'partnerId': pid,
      'sessionId': sid,
      'input': '连续查时间',
    });
    expect(budgetEv.where((e) => e.type == 'tool_start').length, 12);
    expect(
      budgetEv.lastWhere((e) => e.type == 'done').data['state'],
      'complete',
    );
  });
}
