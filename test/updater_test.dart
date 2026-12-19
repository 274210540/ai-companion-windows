import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:companion/contracts/m4_updater_contract.dart';
import 'package:companion/data_root.dart';
import 'package:companion/store.dart';
import 'package:companion/updater.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('astralis_m4_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  test('Ed25519 manifest signature accepts valid and rejects single-byte tamper', () async {
    final algo = Ed25519();
    final kp = await algo.newKeyPair();
    final pubKey = await kp.extractPublicKey();
    final pubB64 = base64Encode(pubKey.bytes);

    final manifest = <String, Object?>{
      'channel': 'stable',
      'version': '1.0.0',
      'build': 100,
      'published_at': '2027-01-15T12:00:00Z',
      'min_app_version': '0.11.0',
      'schema_version': 14,
      'package_url': 'https://example.com/pkg.zip',
      'sha256': 'a' * 64,
      'size_bytes': 1234,
      'notes_md': '正式版发布',
    };
    final sig = await algo.sign(
      utf8.encode(canonicalManifestPayload(manifest)),
      keyPair: kp,
    );
    manifest['signature_ed25519'] = base64Encode(sig.bytes);

    final verified = await verifySignedManifest(
      manifest,
      publicKeyBase64: pubB64,
    );
    expect(verified.signatureVerified, isTrue);
    expect(verified.version, '1.0.0');

    // Single-byte tamper must fail
    final tampered = Map<String, Object?>.from(manifest)
      ..['notes_md'] = '正式版发币';
    await expectLater(
      verifySignedManifest(tampered, publicKeyBase64: pubB64),
      throwsFormatException,
    );
  });

  test('Resumable HTTP downloader recovers via Range 206 and rejects tampered SHA-256', () async {
    final payload = List<int>.generate(4096, (i) => i % 251);
    final goodHash = crypto.sha256.convert(payload).toString();
    var hits = 0;

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      hits++;
      final range = req.headers.value(HttpHeaders.rangeHeader);
      if (hits == 1 && range == null) {
        req.response.statusCode = HttpStatus.ok;
        req.response.add(payload.sublist(0, 1024));
        await req.response.flush();
        await req.response.close();
      } else if (range != null && range.startsWith('bytes=')) {
        final start = int.parse(range.substring(6).split('-').first);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(
          'Content-Range',
          'bytes $start-${payload.length - 1}/${payload.length}',
        );
        req.response.add(payload.sublist(start));
        await req.response.close();
      } else {
        req.response.statusCode = HttpStatus.ok;
        req.response.add(payload);
        await req.response.close();
      }
    });

    final url = Uri.parse('http://127.0.0.1:${server.port}/pkg.zip');
    final goodTarget = File(p.join(tempDir.path, 'good.zip'));
    final downloaded = await downloadAndVerifyPackage(
      url: url,
      targetFile: goodTarget,
      expectedSize: payload.length,
      expectedSha256: goodHash,
    );
    expect(downloaded.readAsBytesSync(), payload);
    expect(hits, greaterThanOrEqualTo(2));

    // Tampered expected SHA-256 must fail and clean up temp files
    final badTarget = File(p.join(tempDir.path, 'bad.zip'));
    await expectLater(
      downloadAndVerifyPackage(
        url: url,
        targetFile: badTarget,
        expectedSize: payload.length,
        expectedSha256: '0' * 64,
      ),
      throwsFormatException,
    );
    expect(badTarget.existsSync(), isFalse);
    expect(File('${badTarget.path}.part').existsSync(), isFalse);
  });

  test('Cross-schema RollbackDbConflict preserves full newer copy and restores only on explicit call', () async {
    final root = DataRoot(tempDir, secretNamespace: 'm4_');
    final store = Store.openRoot(root);
    final pid = store.savePartner(null, {'name': '测试伙伴', 'description': '跨版本'});
    final sid = store.newSession(pid);
    final t1 = store.beginTurn(pid, sid, '旧消息 1');
    store.finish(pid, t1, '旧回复 1', 'complete');
    store.saveMemory(pid, null, '基本信息', '城市', '上海', confirmed: true);

    root.backupsDir.createSync(recursive: true);
    final snap = File(
      p.join(root.backupsDir.path, 'pre-update-0.11.0-v14-1000.sqlite3'),
    );
    store.snapshot(snap);

    final t2 = store.beginTurn(pid, sid, '新消息 2');
    store.finish(pid, t2, '新回复 2', 'complete');
    store.saveMemory(pid, null, '喜好／雷点', '饮品', '冰美式', confirmed: true);
    store.close();

    // Bump DB user_version to simulate a future version v15.
    final raw = sqlite3.open(root.dbFile.path);
    raw.execute('PRAGMA user_version = 15');
    raw.close();

    expect(() => Store.openRoot(root), throwsA(isA<NewerSchemaException>()));

    final conflict = detectRollbackDbConflict(
      root,
      currentAppMaxSchema: Store.schemaVersion,
    );
    expect(conflict, isNotNull);
    expect(conflict!.detectedDbSchema, 15);
    expect(conflict.newerMessagesCount, 2);
    expect(conflict.newerMemoriesCount, 1);
    expect(File(conflict.preservedNewDbCopyPath).existsSync(), isTrue);

    await restoreSnapshotPreservingNewCopyImpl(root, conflict);
    // Preserved newer copy stays untouched on disk.
    final checkNew = sqlite3.open(
      conflict.preservedNewDbCopyPath,
      mode: OpenMode.readOnly,
    );
    expect(checkNew.select('PRAGMA user_version').single.values.single, 15);
    checkNew.close();

    // Active DB is now the clean pre-update v14 snapshot.
    final reopened = Store.openRoot(root);
    expect(reopened.messages(pid, sid).length, 2);
    expect(reopened.memories(pid, confirmed: true).length, 1);
    reopened.close();
  });

  test('Native updater.exe E2E: upgrade, crash rollback, Zip Slip & userdata guard', () async {
    final csc = File(
      p.join(
        Platform.environment['WINDIR'] ?? r'C:\Windows',
        r'Microsoft.NET\Framework64\v4.0.30319\csc.exe',
      ),
    );
    if (!csc.existsSync()) return;

    final binDir = Directory(p.join(tempDir.path, 'updater_bin'))
      ..createSync(recursive: true);
    final buildRes = Process.runSync('powershell', [
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      'windows/updater/build.ps1',
      '-Destination',
      binDir.path,
    ]);
    expect(buildRes.exitCode, 0, reason: '${buildRes.stdout}\n${buildRes.stderr}');
    final updaterExe = File(p.join(binDir.path, 'updater.exe'));
    expect(updaterExe.existsSync(), isTrue);

    // Build fake v1, healthy v2, and crashing v2 exes.
    File compileExe(String name, String code) {
      final cs = File(p.join(binDir.path, '$name.cs'))..writeAsStringSync(code);
      final out = File(p.join(binDir.path, '$name.exe'));
      final r = Process.runSync(csc.path, [
        '/nologo',
        '/target:exe',
        '/out:${out.path}',
        cs.path,
      ]);
      expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
      return out;
    }

    final v1Exe = compileExe('fake_v1', '''
using System;
class P { static int Main() { Console.Write("v1"); return 0; } }
''');
    final v2OkExe = compileExe('fake_v2_ok', '''
using System; using System.IO;
class P {
  static int Main(string[] args) {
    foreach (var a in args) {
      if (a.StartsWith("--post-update-check=")) {
        string p = a.Substring(20).Trim('"');
        File.WriteAllText(p, "{\\"ok\\":true,\\"version\\":\\"2.0.0\\"}");
        return 0;
      }
    }
    return 0;
  }
}
''');
    final v2CrashExe = compileExe('fake_v2_crash', '''
class P { static int Main() { return 1; } }
''');

    File makeZip(String name, Map<String, List<int>> entries) {
      final arc = Archive();
      for (final e in entries.entries) {
        arc.addFile(ArchiveFile(e.key, e.value.length, e.value));
      }
      final z = File(p.join(tempDir.path, name));
      z.writeAsBytesSync(ZipEncoder().encode(arc));
      return z;
    }

    final appDir = Directory(p.join(tempDir.path, 'app'))..createSync();
    final backupDir = Directory(p.join(tempDir.path, 'app_prev'));
    final userDataDir = Directory(p.join(tempDir.path, 'userdata'))
      ..createSync();
    final dbFile = File(p.join(userDataDir.path, 'companion.sqlite3'))
      ..writeAsStringSync('USER_REAL_DATA_MUST_NEVER_CHANGE');
    final dbHashBefore = crypto.sha256.convert(dbFile.readAsBytesSync()).toString();
    final logFile = File(p.join(tempDir.path, 'update.log'));

    v1Exe.copySync(p.join(appDir.path, 'companion.exe'));
    File(p.join(appDir.path, 'version.txt')).writeAsStringSync('v1');

    // 1. userdata path guard (exit 3)
    final guardRes = Process.runSync(updaterExe.path, [
      '--app-dir',
      userDataDir.path,
      '--pkg',
      p.join(tempDir.path, 'none.zip'),
      '--backup-dir',
      backupDir.path,
      '--log',
      logFile.path,
    ]);
    expect(guardRes.exitCode, 3);

    // 2. Zip Slip malicious package rejected (exit 6)
    final badZip = makeZip('slip.zip', {
      '../escape.txt': utf8.encode('pwned'),
      'companion.exe': v2OkExe.readAsBytesSync(),
    });
    final slipRes = Process.runSync(updaterExe.path, [
      '--app-dir',
      appDir.path,
      '--pkg',
      badZip.path,
      '--backup-dir',
      backupDir.path,
      '--log',
      logFile.path,
      '--no-relaunch',
    ]);
    expect(slipRes.exitCode, 6);
    expect(File(p.join(tempDir.path, 'escape.txt')).existsSync(), isFalse);
    expect(File(p.join(appDir.path, 'version.txt')).readAsStringSync(), 'v1');

    // 3. Crash auto-rollback (exit 9)
    final crashZip = makeZip('crash.zip', {
      'companion.exe': v2CrashExe.readAsBytesSync(),
      'version.txt': utf8.encode('v2-crash'),
    });
    final crashRes = Process.runSync(updaterExe.path, [
      '--app-dir',
      appDir.path,
      '--pkg',
      crashZip.path,
      '--backup-dir',
      backupDir.path,
      '--log',
      logFile.path,
      '--health-timeout-sec',
      '5',
      '--no-relaunch',
    ]);
    expect(crashRes.exitCode, 9);
    expect(File(p.join(appDir.path, 'version.txt')).readAsStringSync(), 'v1');
    expect(
      crypto.sha256.convert(dbFile.readAsBytesSync()).toString(),
      dbHashBefore,
    );

    // 4. Happy-path upgrade (exit 0)
    final okZip = makeZip('ok.zip', {
      'companion.exe': v2OkExe.readAsBytesSync(),
      'version.txt': utf8.encode('v2-ok'),
    });
    final okRes = Process.runSync(updaterExe.path, [
      '--app-dir',
      appDir.path,
      '--pkg',
      okZip.path,
      '--backup-dir',
      backupDir.path,
      '--owner-id',
      'inst-test-01',
      '--log',
      logFile.path,
      '--health-timeout-sec',
      '10',
      '--no-relaunch',
    ]);
    expect(okRes.exitCode, 0, reason: logFile.readAsStringSync());
    expect(File(p.join(appDir.path, 'version.txt')).readAsStringSync(), 'v2-ok');
    expect(
      crypto.sha256.convert(dbFile.readAsBytesSync()).toString(),
      dbHashBefore,
    );

    // 5. Same-level portable.flag inside appDir must be refused (exit 3)
    final portableApp = Directory(p.join(tempDir.path, 'portable_app'))
      ..createSync(recursive: true);
    File(p.join(portableApp.path, 'portable.flag')).writeAsStringSync('');
    final pRes = Process.runSync(updaterExe.path, [
      '--app-dir',
      portableApp.path,
      '--pkg',
      okZip.path,
      '--backup-dir',
      p.join(tempDir.path, 'portable_backup'),
      '--no-relaunch',
    ]);
    expect(pRes.exitCode, 3);

    // 6. Unowned pre-existing backup directory must NOT be deleted (exit 11)
    final foreignBackup = Directory(p.join(tempDir.path, 'foreign_backup'))
      ..createSync(recursive: true);
    File(p.join(foreignBackup.path, 'keep.txt')).writeAsStringSync('mine');
    final fRes = Process.runSync(updaterExe.path, [
      '--app-dir',
      appDir.path,
      '--pkg',
      okZip.path,
      '--backup-dir',
      foreignBackup.path,
      '--owner-id',
      'inst-test-01',
      '--no-relaunch',
    ]);
    expect(fRes.exitCode, 11);
    expect(File(p.join(foreignBackup.path, 'keep.txt')).existsSync(), isTrue);

    // 7. Re-running with matching owner marker succeeds (exit 0)
    final ok2Res = Process.runSync(updaterExe.path, [
      '--app-dir',
      appDir.path,
      '--pkg',
      okZip.path,
      '--backup-dir',
      backupDir.path,
      '--owner-id',
      'inst-test-01',
      '--log',
      logFile.path,
      '--health-timeout-sec',
      '10',
      '--no-relaunch',
    ]);
    expect(ok2Res.exitCode, 0, reason: logFile.readAsStringSync());
  });

  test('Unconfigured manifest reports idle notice, setChannel clears state, stable rejects beta', () async {
    final svc = LocalUpdateService(store: null, manifestUrl: null);
    final st = await svc.checkForUpdates();
    expect(st.phase, UpdatePhase.idle);
    expect(st.errorMessage, contains('尚未配置签名更新源'));

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final kp = await Ed25519().newKeyPair();
    final pub = await kp.extractPublicKey();
    final pubB64 = base64Encode(pub.bytes);

    Future<Map<String, Object?>> signedManifest(String ch, String ver) async {
      final m = <String, Object?>{
        'channel': ch,
        'version': ver,
        'build': 35,
        'published_at': '2026-12-19T12:00:00Z',
        'min_app_version': '0.10.0',
        'schema_version': 14,
        'package_url': 'https://example.com/app.zip',
        'sha256': List.filled(64, 'a').join(),
        'size_bytes': 1234,
        'notes_md': '测试',
      };
      final sig = await Ed25519().sign(
        utf8.encode(canonicalManifestPayload(m)),
        keyPair: kp,
      );
      m['signature_ed25519'] = base64Encode(sig.bytes);
      return m;
    }

    final betaManifest = await signedManifest('beta', '0.12.0');
    server.listen((req) async {
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(betaManifest));
      await req.response.close();
    });

    final stableSvc = LocalUpdateService(
      store: null,
      manifestUrl: Uri.parse('http://127.0.0.1:${server.port}/manifest.json'),
      publicKeyBase64: pubB64,
    );
    final rej = await stableSvc.checkForUpdates();
    expect(rej.phase, UpdatePhase.failed);
    expect(rej.errorMessage, contains('稳定通道'));

    final betaSvc = LocalUpdateService(
      store: null,
      manifestUrl: Uri.parse('http://127.0.0.1:${server.port}/manifest.json'),
      publicKeyBase64: pubB64,
    );
    await betaSvc.setChannel(UpdateChannel.beta);
    final ok = await betaSvc.checkForUpdates();
    expect(ok.phase, UpdatePhase.available);
    final cleared = await betaSvc.setChannel(UpdateChannel.stable);
    expect(cleared.phase, UpdatePhase.idle);
    expect(cleared.manifest, isNull);
  });

  test('Red #5: restoreSnapshot uses global lockRoot and detectRollback preserves WAL commits', () async {
    final tmp = Directory.systemTemp.createTempSync('astralis_red5_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final globalDir = Directory(p.join(tmp.path, 'global'))..createSync();
    final profDir = Directory(p.join(tmp.path, 'profile'))..createSync();
    final globalRoot = DataRoot(globalDir);
    final profRoot = DataRoot(profDir, secretNamespace: 'profile_x_');
    profRoot.backupsDir.createSync(recursive: true);

    // Create a pre-update v14 snapshot
    final snapFile = File(p.join(profRoot.backupsDir.path, 'pre-update-0.11.0-v14-1.sqlite3'));
    final oldDb = sqlite3.open(snapFile.path);
    oldDb.execute('CREATE TABLE messages (id INTEGER PRIMARY KEY, body TEXT);');
    oldDb.execute("INSERT INTO messages(body) VALUES('old');");
    oldDb.execute('PRAGMA user_version = 14;');
    oldDb.close();

    // Create a WAL-mode v15 DB with uncheckpointed WAL commit
    final walDb = sqlite3.open(profRoot.dbFile.path);
    walDb.execute('PRAGMA journal_mode = WAL;');
    walDb.execute('CREATE TABLE messages (id INTEGER PRIMARY KEY, body TEXT);');
    walDb.execute("INSERT INTO messages(body) VALUES('base');");
    walDb.execute("INSERT INTO messages(body) VALUES('wal_committed');");
    walDb.execute('PRAGMA user_version = 15;');

    final conflict = detectRollbackDbConflict(
      profRoot,
      currentAppMaxSchema: 14,
    );
    expect(conflict, isNotNull);
    final preservedDb = sqlite3.open(conflict!.preservedNewDbCopyPath, mode: OpenMode.readOnly);
    final rows = preservedDb.select('SELECT body FROM messages').map((r) => r['body']).toList();
    preservedDb.close();
    walDb.close();
    expect(rows, contains('wal_committed'));

    // Holding globalRoot.instanceLockFile MUST block restore even though profRoot.instanceLockFile is unlocked
    final holder = globalRoot.instanceLockFile.openSync(mode: FileMode.append);
    holder.lockSync(FileLock.exclusive);
    try {
      await expectLater(
        () => restoreSnapshotPreservingNewCopyImpl(
          profRoot,
          conflict,
          lockRoot: globalRoot,
        ),
        throwsA(isA<StateError>()),
      );
    } finally {
      holder.unlockSync();
      holder.closeSync();
    }

    // Once global lock is released, restore succeeds
    await restoreSnapshotPreservingNewCopyImpl(
      profRoot,
      conflict,
      lockRoot: globalRoot,
    );
    final restored = sqlite3.open(profRoot.dbFile.path, mode: OpenMode.readOnly);
    final restoredVer = restored.select('PRAGMA user_version').single.values.single;
    restored.close();
    expect(restoredVer, 14);
  });

  test('Stage 2: setChannel invalidates in-flight checkForUpdates writeback', () async {
    final gate = Completer<void>();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final kp = await Ed25519().newKeyPair();
    final pubB64 = base64Encode((await kp.extractPublicKey()).bytes);
    final m = <String, Object?>{
      'channel': 'beta',
      'version': '0.12.0',
      'build': 35,
      'published_at': '2026-12-19T12:00:00Z',
      'min_app_version': '0.10.0',
      'schema_version': 14,
      'package_url': 'https://example.com/app.zip',
      'sha256': List.filled(64, 'b').join(),
      'size_bytes': 1234,
      'notes_md': 'beta',
    };
    final sig = await Ed25519().sign(
      utf8.encode(canonicalManifestPayload(m)),
      keyPair: kp,
    );
    m['signature_ed25519'] = base64Encode(sig.bytes);
    server.listen((req) async {
      await gate.future;
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(m));
      await req.response.close();
    });

    final svc = LocalUpdateService(
      store: null,
      manifestUrl: Uri.parse('http://127.0.0.1:${server.port}/manifest.json'),
      publicKeyBase64: pubB64,
    );
    await svc.setChannel(UpdateChannel.beta);
    final pendingCheck = svc.checkForUpdates();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await svc.setChannel(UpdateChannel.stable);
    gate.complete();
    await pendingCheck;
    expect(svc.currentState().channel, UpdateChannel.stable);
    expect(svc.currentState().phase, UpdatePhase.idle);
    expect(svc.currentState().manifest, isNull);
  });

  test('Round 3: restoreSnapshot re-snapshots writes made after detection & launchInstaller re-verifies SHA-256', () async {
    // 1. Red #2: fresh lock-held backup captures post-detection WAL writes
    final tmp = Directory.systemTemp.createTempSync('astralis_r3_restore_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final globalDir = Directory(p.join(tmp.path, 'global'))..createSync();
    final profDir = Directory(p.join(tmp.path, 'profile'))..createSync();
    final globalRoot = DataRoot(globalDir);
    final profRoot = DataRoot(profDir, secretNamespace: 'profile_r3_');
    profRoot.backupsDir.createSync(recursive: true);

    final snapFile = File(p.join(profRoot.backupsDir.path, 'pre-update-0.11.0-v14-1.sqlite3'));
    final oldDb = sqlite3.open(snapFile.path);
    oldDb.execute('CREATE TABLE messages (id INTEGER PRIMARY KEY, body TEXT);');
    oldDb.execute("INSERT INTO messages(body) VALUES('old');");
    oldDb.execute('PRAGMA user_version = 14;');
    oldDb.close();

    final liveDb = sqlite3.open(profRoot.dbFile.path);
    liveDb.execute('PRAGMA journal_mode = WAL;');
    liveDb.execute('CREATE TABLE messages (id INTEGER PRIMARY KEY, body TEXT);');
    liveDb.execute("INSERT INTO messages(body) VALUES('initial_v15');");
    liveDb.execute('PRAGMA user_version = 15;');

    final conflict = detectRollbackDbConflict(profRoot, currentAppMaxSchema: 14)!;
    // Simulate newer app writing another message AFTER conflict detection
    liveDb.execute("INSERT INTO messages(body) VALUES('after_detect_msg');");
    liveDb.close();

    await restoreSnapshotPreservingNewCopyImpl(
      profRoot,
      conflict,
      lockRoot: globalRoot,
    );
    final freshSnaps = profRoot.backupsDir
        .listSync()
        .whereType<File>()
        .where((f) => p.basename(f.path).startsWith('preserved-newer-v15-restore-'))
        .toList();
    expect(freshSnaps, hasLength(1));
    final checkFresh = sqlite3.open(freshSnaps.single.path, mode: OpenMode.readOnly);
    final bodies = checkFresh.select('SELECT body FROM messages').map((r) => r['body']).toList();
    checkFresh.close();
    expect(bodies, contains('after_detect_msg'));

    // 2. Red #4: tampered downloaded package is rejected by launchInstallerAndExit pre-install check
    final payloadBytes = utf8.encode('fake-zip-content-for-hash-check');
    final payloadHash = crypto.sha256.convert(payloadBytes).toString();
    final kp = await Ed25519().newKeyPair();
    final pubB64 = base64Encode((await kp.extractPublicKey()).bytes);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final m = <String, Object?>{
      'channel': 'stable',
      'version': '0.12.0',
      'build': 40,
      'published_at': '2026-12-19T12:00:00Z',
      'min_app_version': '0.10.0',
      'schema_version': 14,
      'package_url': 'http://127.0.0.1:${server.port}/pkg.zip',
      'sha256': payloadHash,
      'size_bytes': payloadBytes.length,
      'notes_md': 'stable update',
    };
    final sig = await Ed25519().sign(utf8.encode(canonicalManifestPayload(m)), keyPair: kp);
    m['signature_ed25519'] = base64Encode(sig.bytes);
    server.listen((req) async {
      if (req.uri.path == '/manifest.json') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(m));
      } else {
        req.response.add(payloadBytes);
      }
      await req.response.close();
    });

    final storeDir = Directory(p.join(tmp.path, 'store'))..createSync();
    final store = Store.open(storeDir);
    addTearDown(store.close);
    final updSvc = LocalUpdateService(
      store: store,
      manifestUrl: Uri.parse('http://127.0.0.1:${server.port}/manifest.json'),
      publicKeyBase64: pubB64,
    );
    expect((await updSvc.checkForUpdates()).phase, UpdatePhase.available);
    expect((await updSvc.downloadAndVerify()).phase, UpdatePhase.readyToInstall);

    // Tamper with the downloaded file in temp dir
    final updDir = Directory(p.join(Directory.systemTemp.path, 'astralis_updates'));
    final downloaded = updDir
        .listSync()
        .whereType<File>()
        .where((f) => p.basename(f.path).startsWith('astralis-0.12.0-e'))
        .toList()
      ..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    expect(downloaded, isNotEmpty);
    final tampered = downloaded.first;
    final originalBytes = tampered.readAsBytesSync();
    addTearDown(() {
      try {
        if (tampered.existsSync()) tampered.deleteSync();
      } catch (_) {}
    });
    tampered.writeAsBytesSync([...originalBytes.take(originalBytes.length - 1), 0x00]);
    await expectLater(
      () => updSvc.launchInstallerAndExit(),
      throwsA(isA<StateError>()),
    );
  });

  test('Round 4 P1-3: restoreSnapshot refuses to overwrite an already-compatible DB', () async {
    final tmp = Directory.systemTemp.createTempSync('astralis_r4_compat_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final globalDir = Directory(p.join(tmp.path, 'global'))..createSync();
    final profDir = Directory(p.join(tmp.path, 'profile'))..createSync();
    final globalRoot = DataRoot(globalDir);
    final profRoot = DataRoot(profDir, secretNamespace: 'profile_r4_');
    profRoot.backupsDir.createSync(recursive: true);

    // Pre-update snapshot (v14)
    final snapFile = File(p.join(profRoot.backupsDir.path, 'pre-update-0.11.0-v14-1.sqlite3'));
    final sDb = sqlite3.open(snapFile.path);
    sDb.execute('CREATE TABLE messages (id INTEGER PRIMARY KEY, body TEXT);');
    sDb.execute("INSERT INTO messages(body) VALUES('old_snap');");
    sDb.execute('PRAGMA user_version = 14;');
    sDb.close();

    // Preserved newer copy (v15)
    final preserved = File(p.join(profRoot.backupsDir.path, 'preserved-newer-v15-1.sqlite3'));
    final pDb = sqlite3.open(preserved.path);
    pDb.execute('CREATE TABLE messages (id INTEGER PRIMARY KEY, body TEXT);');
    pDb.execute('PRAGMA user_version = 15;');
    pDb.close();

    // Live DB is NOW compatible (v14) with fresh data
    final live = sqlite3.open(profRoot.dbFile.path);
    live.execute('CREATE TABLE messages (id INTEGER PRIMARY KEY, body TEXT);');
    live.execute("INSERT INTO messages(body) VALUES('keep_me_v14');");
    live.execute('PRAGMA user_version = 14;');
    live.close();

    final conflict = RollbackDbConflict(
      currentAppMaxSchema: 14,
      detectedDbSchema: 15,
      newerMessagesCount: 1,
      newerMemoriesCount: 0,
      preservedNewDbCopyPath: preserved.path,
      preUpdateSnapshotPath: snapFile.path,
    );

    await expectLater(
      () => restoreSnapshotPreservingNewCopyImpl(
        profRoot,
        conflict,
        lockRoot: globalRoot,
      ),
      throwsA(isA<StateError>()),
    );

    final check = sqlite3.open(profRoot.dbFile.path, mode: OpenMode.readOnly);
    final rows = check.select('SELECT body FROM messages').map((r) => r['body']).toList();
    check.close();
    expect(rows, ['keep_me_v14']);
  });
}
