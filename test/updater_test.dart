import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:companion/contracts/m4_updater_contract.dart';
import 'package:companion/data_root.dart';
import 'package:companion/profiles.dart';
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

  test(
    'Ed25519 manifest signature accepts valid and rejects single-byte tamper',
    () async {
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
    },
  );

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
      p.join(
        root.backupsDir.path,
        'pre-update-0.11.0-v${Store.schemaVersion}-1000.sqlite3',
      ),
    );
    store.snapshot(snap);

    final t2 = store.beginTurn(pid, sid, '新消息 2');
    store.finish(pid, t2, '新回复 2', 'complete');
    store.saveMemory(pid, null, '喜好／雷点', '饮品', '冰美式', confirmed: true);
    store.close();

    final futureSchema = Store.schemaVersion + 1;
    // Simulate a database from a future application version.
    final raw = sqlite3.open(root.dbFile.path);
    raw.execute('PRAGMA user_version = $futureSchema');
    raw.close();

    expect(() => Store.openRoot(root), throwsA(isA<NewerSchemaException>()));

    final conflict = detectRollbackDbConflict(
      root,
      currentAppMaxSchema: Store.schemaVersion,
    );
    expect(conflict, isNotNull);
    expect(conflict!.detectedDbSchema, futureSchema);
    expect(conflict.newerMessagesCount, 2);
    expect(conflict.newerMemoriesCount, 1);
    expect(File(conflict.preservedNewDbCopyPath).existsSync(), isTrue);

    await restoreSnapshotPreservingNewCopyImpl(root, conflict);
    // Preserved newer copy stays untouched on disk.
    final checkNew = sqlite3.open(
      conflict.preservedNewDbCopyPath,
      mode: OpenMode.readOnly,
    );
    expect(
      checkNew.select('PRAGMA user_version').single.values.single,
      futureSchema,
    );
    checkNew.close();

    // Active DB is now the clean pre-update snapshot.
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
    expect(
      buildRes.exitCode,
      0,
      reason: '${buildRes.stdout}\n${buildRes.stderr}',
    );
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
        File.WriteAllText(p, "{\\"ok\\":true,\\"version\\":\\"2.0.0\\",\\"build\\":2,\\"schemaVersion\\":15,\\"allProfilesCompatible\\":true}");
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
    final dbHashBefore = crypto.sha256
        .convert(dbFile.readAsBytesSync())
        .toString();
    final logFile = File(p.join(tempDir.path, 'update.log'));

    v1Exe.copySync(p.join(appDir.path, 'companion.exe'));
    File(p.join(appDir.path, 'version.txt')).writeAsStringSync('v1');

    String shaOf(File f) =>
        crypto.sha256.convert(f.readAsBytesSync()).toString();
    Map<String, List<int>> withRequiredStubs(Map<String, List<int>> extra) => {
      'Astralis.exe': [1],
      'updater.exe': [1],
      'CompanionBridge.exe': [1],
      'flutter_windows.dll': [1],
      'sqlite3.dll': [1],
      'data/app.so': [1],
      'web_ui/index.html': [1],
      'DocumentTools/DocumentTools.exe': [1],
      ...extra,
    };

    // 1. userdata path guard (exit 3)
    final guardZip = makeZip('guard.zip', withRequiredStubs({'companion.exe': v2OkExe.readAsBytesSync()}));
    final guardRes = Process.runSync(updaterExe.path, [
      '--app-dir',
      userDataDir.path,
      '--pkg',
      guardZip.path,
      '--expected-sha256',
      shaOf(guardZip),
      '--expected-size',
      '${guardZip.lengthSync()}',
      '--backup-dir',
      backupDir.path,
      '--log',
      logFile.path,
    ]);
    expect(guardRes.exitCode, 3);

    // 2. Zip Slip malicious package rejected (exit 6)
    final badZip = makeZip('slip.zip', withRequiredStubs({
      '../escape.txt': utf8.encode('pwned'),
      'companion.exe': v2OkExe.readAsBytesSync(),
    }));
    final slipRes = Process.runSync(updaterExe.path, [
      '--app-dir',
      appDir.path,
      '--pkg',
      badZip.path,
      '--expected-sha256',
      shaOf(badZip),
      '--expected-size',
      '${badZip.lengthSync()}',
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
    final crashZip = makeZip('crash.zip', withRequiredStubs({
      'companion.exe': v2CrashExe.readAsBytesSync(),
      'version.txt': utf8.encode('v2-crash'),
    }));
    final crashRes = Process.runSync(updaterExe.path, [
      '--app-dir',
      appDir.path,
      '--pkg',
      crashZip.path,
      '--expected-sha256',
      shaOf(crashZip),
      '--expected-size',
      '${crashZip.lengthSync()}',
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
    final okZip = makeZip('ok.zip', withRequiredStubs({
      'companion.exe': v2OkExe.readAsBytesSync(),
      'version.txt': utf8.encode('v2-ok'),
    }));
    final okRes = Process.runSync(updaterExe.path, [
      '--app-dir',
      appDir.path,
      '--pkg',
      okZip.path,
      '--expected-sha256',
      shaOf(okZip),
      '--expected-size',
      '${okZip.lengthSync()}',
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
    expect(
      File(p.join(appDir.path, 'version.txt')).readAsStringSync(),
      'v2-ok',
    );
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
      '--expected-sha256',
      shaOf(okZip),
      '--expected-size',
      '${okZip.lengthSync()}',
      '--backup-dir',
      p.join(tempDir.path, 'portable_backup'),
      '--no-relaunch',
    ]);
    expect(pRes.exitCode, 3);

    // 5b. Nested backups/secret.db inside existing backupDir must be refused (exit 3)
    final nestedBackup = Directory(p.join(tempDir.path, 'nested_backup'));
    Directory(p.join(nestedBackup.path, 'backups')).createSync(recursive: true);
    File(p.join(nestedBackup.path, 'backups', 'secret.db')).writeAsStringSync('user');
    final nbRes = Process.runSync(updaterExe.path, [
      '--app-dir',
      appDir.path,
      '--pkg',
      okZip.path,
      '--expected-sha256',
      shaOf(okZip),
      '--expected-size',
      '${okZip.lengthSync()}',
      '--backup-dir',
      nestedBackup.path,
      '--owner-id',
      'inst-test-01',
      '--no-relaunch',
    ]);
    expect(nbRes.exitCode, 3);
    expect(File(p.join(nestedBackup.path, 'backups', 'secret.db')).existsSync(), isTrue);

    // 6. Unowned pre-existing backup directory must NOT be deleted (exit 11)
    final foreignBackup = Directory(p.join(tempDir.path, 'foreign_backup'))
      ..createSync(recursive: true);
    File(p.join(foreignBackup.path, 'keep.txt')).writeAsStringSync('mine');
    final fRes = Process.runSync(updaterExe.path, [
      '--app-dir',
      appDir.path,
      '--pkg',
      okZip.path,
      '--expected-sha256',
      shaOf(okZip),
      '--expected-size',
      '${okZip.lengthSync()}',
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
      '--expected-sha256',
      shaOf(okZip),
      '--expected-size',
      '${okZip.lengthSync()}',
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
    final snapFile = File(
      p.join(profRoot.backupsDir.path, 'pre-update-0.11.0-v14-1.sqlite3'),
    );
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
    final preservedDb = sqlite3.open(
      conflict!.preservedNewDbCopyPath,
      mode: OpenMode.readOnly,
    );
    final rows = preservedDb
        .select('SELECT body FROM messages')
        .map((r) => r['body'])
        .toList();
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
    final restored = sqlite3.open(
      profRoot.dbFile.path,
      mode: OpenMode.readOnly,
    );
    final restoredVer = restored
        .select('PRAGMA user_version')
        .single
        .values
        .single;
    restored.close();
    expect(restoredVer, 14);
  });

  test(
    'Stage 2: setChannel invalidates in-flight checkForUpdates writeback',
    () async {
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
    },
  );

  test('Round 3: restoreSnapshot re-snapshots writes made after detection & launchInstaller re-verifies SHA-256', () async {
    // 1. Red #2: fresh lock-held backup captures post-detection WAL writes
    final tmp = Directory.systemTemp.createTempSync('astralis_r3_restore_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final globalDir = Directory(p.join(tmp.path, 'global'))..createSync();
    final profDir = Directory(p.join(tmp.path, 'profile'))..createSync();
    final globalRoot = DataRoot(globalDir);
    final profRoot = DataRoot(profDir, secretNamespace: 'profile_r3_');
    profRoot.backupsDir.createSync(recursive: true);

    final snapFile = File(
      p.join(profRoot.backupsDir.path, 'pre-update-0.11.0-v14-1.sqlite3'),
    );
    final oldDb = sqlite3.open(snapFile.path);
    oldDb.execute('CREATE TABLE messages (id INTEGER PRIMARY KEY, body TEXT);');
    oldDb.execute("INSERT INTO messages(body) VALUES('old');");
    oldDb.execute('PRAGMA user_version = 14;');
    oldDb.close();

    final liveDb = sqlite3.open(profRoot.dbFile.path);
    liveDb.execute('PRAGMA journal_mode = WAL;');
    liveDb.execute(
      'CREATE TABLE messages (id INTEGER PRIMARY KEY, body TEXT);',
    );
    liveDb.execute("INSERT INTO messages(body) VALUES('initial_v15');");
    liveDb.execute('PRAGMA user_version = 15;');

    final conflict = detectRollbackDbConflict(
      profRoot,
      currentAppMaxSchema: 14,
    )!;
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
        .where(
          (f) => p.basename(f.path).startsWith('preserved-newer-v15-restore-'),
        )
        .toList();
    expect(freshSnaps, hasLength(1));
    final checkFresh = sqlite3.open(
      freshSnaps.single.path,
      mode: OpenMode.readOnly,
    );
    final bodies = checkFresh
        .select('SELECT body FROM messages')
        .map((r) => r['body'])
        .toList();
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
    final sig = await Ed25519().sign(
      utf8.encode(canonicalManifestPayload(m)),
      keyPair: kp,
    );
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
    expect(
      (await updSvc.downloadAndVerify()).phase,
      UpdatePhase.readyToInstall,
    );

    // Tamper with the downloaded file in temp dir
    final updDir = Directory(
      p.join(Directory.systemTemp.path, 'astralis_updates'),
    );
    final downloaded =
        updDir
            .listSync()
            .whereType<File>()
            .where((f) => p.basename(f.path).startsWith('astralis-0.12.0-e'))
            .toList()
          ..sort(
            (a, b) => b.statSync().modified.compareTo(a.statSync().modified),
          );
    expect(downloaded, isNotEmpty);
    final tampered = downloaded.first;
    final originalBytes = tampered.readAsBytesSync();
    addTearDown(() {
      try {
        if (tampered.existsSync()) tampered.deleteSync();
      } catch (_) {}
    });
    tampered.writeAsBytesSync([
      ...originalBytes.take(originalBytes.length - 1),
      0x00,
    ]);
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
    final snapFile = File(
      p.join(profRoot.backupsDir.path, 'pre-update-0.11.0-v14-1.sqlite3'),
    );
    final sDb = sqlite3.open(snapFile.path);
    sDb.execute('CREATE TABLE messages (id INTEGER PRIMARY KEY, body TEXT);');
    sDb.execute("INSERT INTO messages(body) VALUES('old_snap');");
    sDb.execute('PRAGMA user_version = 14;');
    sDb.close();

    // Preserved newer copy (v15)
    final preserved = File(
      p.join(profRoot.backupsDir.path, 'preserved-newer-v15-1.sqlite3'),
    );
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
    final rows = check
        .select('SELECT body FROM messages')
        .map((r) => r['body'])
        .toList();
    check.close();
    expect(rows, ['keep_me_v14']);
  });

  test('Plan 09 Stage A: strict manifest rules, anti-downgrade floor, HTTPS redirect guard, beta disabled, and updater --expected-sha256 / userdata-smuggling guards', () async {
    final algo = Ed25519();
    final kp = await algo.newKeyPair();
    final pubB64 = base64Encode((await kp.extractPublicKey()).bytes);

    Future<Map<String, Object?>> sign(Map<String, Object?> m) async {
      final copy = Map<String, Object?>.from(m);
      final sig = await algo.sign(
        utf8.encode(canonicalManifestPayload(copy)),
        keyPair: kp,
      );
      copy['signature_ed25519'] = base64Encode(sig.bytes);
      return copy;
    }

    // 1. Rejects /releases/latest/ package URL even when validly signed
    final latestUrl = await sign({
      'channel': 'stable',
      'version': '0.12.0',
      'build': 35,
      'published_at': '2026-12-21T12:00:00Z',
      'min_app_version': '0.11.0',
      'schema_version': Store.schemaVersion,
      'package_url':
          '$kDefaultReleaseBaseUrl/../latest/download/Astralis-0.12.0-Windows-x64.zip'.replaceAll('/download/../', '/'),
      'sha256': 'a' * 64,
      'size_bytes': 1234,
      'notes_md': 'bad url',
    });
    await expectLater(
      verifySignedManifest(latestUrl, publicKeyBase64: pubB64),
      throwsFormatException,
    );

    // 2. Rejects untrusted package prefix even when validly signed
    final untrusted = await sign({
      'channel': 'stable',
      'version': '0.12.0',
      'build': 35,
      'published_at': '2026-12-21T12:00:00Z',
      'min_app_version': '0.11.0',
      'schema_version': Store.schemaVersion,
      'package_url': 'https://evil.example.com/v0.12.0/Astralis-0.12.0-Windows-x64.zip',
      'sha256': 'a' * 64,
      'size_bytes': 1234,
      'notes_md': 'untrusted host',
    });
    await expectLater(
      verifySignedManifest(
        untrusted,
        publicKeyBase64: pubB64,
        requiredPackagePrefix: kDefaultReleaseBaseUrl,
      ),
      throwsFormatException,
    );

    // 3. Rejects invalid channel, non-semver, bad sha256, non-positive size
    final badChannel = await sign({
      'channel': 'nightly',
      'version': '0.12.0',
      'build': 35,
      'published_at': '2026-12-21T12:00:00Z',
      'min_app_version': '0.11.0',
      'schema_version': Store.schemaVersion,
      'package_url': '$kDefaultReleaseBaseUrl/v0.12.0/Astralis-0.12.0-Windows-x64.zip',
      'sha256': 'a' * 64,
      'size_bytes': 1234,
      'notes_md': 'bad channel',
    });
    await expectLater(
      verifySignedManifest(badChannel, publicKeyBase64: pubB64),
      throwsFormatException,
    );

    // 4. Rejects invalid key length (not 32 bytes)
    await expectLater(
      verifySignedManifest(
        badChannel,
        publicKeyBase64: base64Encode(List.filled(16, 1)),
      ),
      throwsFormatException,
    );

    // 5. Persisted anti-downgrade floor rejects replay of older signed manifest
    final floorDir = Directory(p.join(tempDir.path, 'floor'))..createSync();
    final floorRoot = DataRoot(floorDir);
    var serveOld = false;
    final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => srv.close(force: true));
    final newerManifest = await sign({
      'channel': 'stable',
      'version': '0.13.0',
      'build': 50,
      'published_at': '2026-12-21T12:00:00Z',
      'min_app_version': '0.11.0',
      'schema_version': Store.schemaVersion,
      'package_url': 'http://127.0.0.1:${srv.port}/pkg.zip',
      'sha256': 'b' * 64,
      'size_bytes': 1234,
      'notes_md': 'v0.13.0',
    });
    final olderManifest = await sign({
      'channel': 'stable',
      'version': '0.12.0',
      'build': 40,
      'published_at': '2026-12-20T12:00:00Z',
      'min_app_version': '0.11.0',
      'schema_version': Store.schemaVersion,
      'package_url': 'http://127.0.0.1:${srv.port}/pkg.zip',
      'sha256': 'c' * 64,
      'size_bytes': 1234,
      'notes_md': 'v0.12.0',
    });
    srv.listen((req) async {
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(serveOld ? olderManifest : newerManifest));
      await req.response.close();
    });
    final svc1 = LocalUpdateService(
      store: null,
      lockRoot: floorRoot,
      betaChannelEnabled: false,
      manifestUrl: Uri.parse('http://127.0.0.1:${srv.port}/index.json'),
      publicKeyBase64: pubB64,
    );
    // Stage 1: beta channel disabled
    await expectLater(
      () => svc1.setChannel(UpdateChannel.beta),
      throwsA(isA<StateError>()),
    );
    final accepted = await svc1.checkForUpdates();
    expect(accepted.phase, UpdatePhase.available);
    expect(accepted.manifest?.version, '0.13.0');

    // New service instance loads persisted floor and rejects older v0.12.0 replay
    serveOld = true;
    final svc2 = LocalUpdateService(
      store: null,
      lockRoot: floorRoot,
      betaChannelEnabled: false,
      manifestUrl: Uri.parse('http://127.0.0.1:${srv.port}/index.json'),
      publicKeyBase64: pubB64,
    );
    final replayed = await svc2.checkForUpdates();
    expect(replayed.phase, UpdatePhase.failed);
    expect(replayed.errorMessage, contains('旧版更新清单重放'));

    // 6. Native updater.exe rejects mismatched --expected-sha256 (exit 12) and userdata/ smuggled ZIP (exit 6)
    final csc = File(
      p.join(
        Platform.environment['WINDIR'] ?? r'C:\Windows',
        r'Microsoft.NET\Framework64\v4.0.30319\csc.exe',
      ),
    );
    if (csc.existsSync()) {
      final binDir = Directory(p.join(tempDir.path, 'upd09_bin'))..createSync();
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
      final appDir = Directory(p.join(tempDir.path, 'upd09_app'))..createSync();
      final backupDir = Directory(p.join(tempDir.path, 'upd09_prev'));

      final goodZip = File(p.join(tempDir.path, 'upd09_ok.zip'));
      final okArc = Archive()
        ..addFile(ArchiveFile('companion.exe', 3, utf8.encode('abc')));
      goodZip.writeAsBytesSync(ZipEncoder().encode(okArc));

      // Mandatory --expected-sha256 / --expected-size missing -> exit 12
      final missingShaRes = Process.runSync(updaterExe.path, [
        '--app-dir', appDir.path,
        '--pkg', goodZip.path,
        '--backup-dir', backupDir.path,
        '--no-relaunch',
      ]);
      expect(missingShaRes.exitCode, 12);

      // Mismatched expected SHA-256 -> exit 12
      final badShaRes = Process.runSync(updaterExe.path, [
        '--app-dir', appDir.path,
        '--pkg', goodZip.path,
        '--expected-sha256', '0' * 64,
        '--expected-size', '${goodZip.lengthSync()}',
        '--backup-dir', backupDir.path,
        '--no-relaunch',
      ]);
      expect(badShaRes.exitCode, 12);

      // Smuggled userdata/ entry inside ZIP -> exit 6
      final smuggleZip = File(p.join(tempDir.path, 'upd09_smuggle.zip'));
      final smuggleArc = Archive()
        ..addFile(ArchiveFile('companion.exe', 3, utf8.encode('abc')))
        ..addFile(ArchiveFile('userdata/companion.sqlite3', 4, utf8.encode('evil')));
      smuggleZip.writeAsBytesSync(ZipEncoder().encode(smuggleArc));
      final smuggleSha = crypto.sha256.convert(smuggleZip.readAsBytesSync()).toString();
      final smuggleRes = Process.runSync(updaterExe.path, [
        '--app-dir', appDir.path,
        '--pkg', smuggleZip.path,
        '--expected-sha256', smuggleSha,
        '--expected-size', '${smuggleZip.lengthSync()}',
        '--backup-dir', backupDir.path,
        '--no-relaunch',
      ]);
      expect(smuggleRes.exitCode, 6);

      // Windows reserved device name & case-collision ZIP -> exit 6
      for (final badEntryName in ['NUL.txt', 'foo.', 'backups/old.db']) {
        final badZip = File(p.join(tempDir.path, 'bad_${badEntryName.hashCode}.zip'));
        final badArc = Archive()
          ..addFile(ArchiveFile('companion.exe', 3, utf8.encode('abc')))
          ..addFile(ArchiveFile(badEntryName, 1, utf8.encode('x')));
        badZip.writeAsBytesSync(ZipEncoder().encode(badArc));
        final badSha = crypto.sha256.convert(badZip.readAsBytesSync()).toString();
        final badRes = Process.runSync(updaterExe.path, [
          '--app-dir', appDir.path,
          '--pkg', badZip.path,
          '--expected-sha256', badSha,
          '--expected-size', '${badZip.lengthSync()}',
          '--backup-dir', backupDir.path,
          '--no-relaunch',
        ]);
        expect(badRes.exitCode, 6, reason: 'Expected exit 6 for $badEntryName');
      }

      // Case-colliding duplicate entries -> exit 6
      final dupZip = File(p.join(tempDir.path, 'dup_case.zip'));
      final dupArc = Archive()
        ..addFile(ArchiveFile('companion.exe', 3, utf8.encode('abc')))
        ..addFile(ArchiveFile('data/app.so', 1, utf8.encode('a')))
        ..addFile(ArchiveFile('Data/App.so', 1, utf8.encode('b')));
      dupZip.writeAsBytesSync(ZipEncoder().encode(dupArc));
      final dupSha = crypto.sha256.convert(dupZip.readAsBytesSync()).toString();
      final dupRes = Process.runSync(updaterExe.path, [
        '--app-dir', appDir.path,
        '--pkg', dupZip.path,
        '--expected-sha256', dupSha,
        '--expected-size', '${dupZip.lengthSync()}',
        '--backup-dir', backupDir.path,
        '--no-relaunch',
      ]);
      expect(dupRes.exitCode, 6);
    }
  });

  test('Codex adversarial review: min>version, equivocation, corrupt watermark, HTTP bounds, cancel & host guard', () async {
    final algo = Ed25519();
    final kp = await algo.newKeyPair();
    final pubKey = await kp.extractPublicKey();
    final pubB64 = base64Encode(pubKey.bytes);
    Future<Map<String, Object?>> sign(Map<String, Object?> m) async {
      final copy = Map<String, Object?>.from(m);
      final sig = await algo.sign(
        utf8.encode(canonicalManifestPayload(copy)),
        keyPair: kp,
      );
      copy['signature_ed25519'] = base64Encode(sig.bytes);
      return copy;
    }

    // 1. min_app_version > target version rejected
    final badMin = await sign({
      'channel': 'stable',
      'version': '0.11.2',
      'build': 32,
      'published_at': '2026-12-21T12:00:00Z',
      'min_app_version': '0.12.0',
      'schema_version': Store.schemaVersion,
      'package_url': '$kDefaultReleaseBaseUrl/v0.11.2/Astralis-0.11.2-Windows-x64.zip',
      'sha256': 'a' * 64,
      'size_bytes': 1234,
      'notes_md': 'bad min',
    });
    await expectLater(
      verifySignedManifest(badMin, publicKeyBase64: pubB64, allowLoopback: false),
      throwsFormatException,
    );

    // 2. Non-GitHub host rejected on download
    final badHostFile = File(p.join(tempDir.path, 'bad_host.zip'));
    await expectLater(
      downloadAndVerifyPackage(
        url: Uri.parse('https://evil.example.com/pkg.zip'),
        targetFile: badHostFile,
        expectedSize: 10,
        expectedSha256: 'a' * 64,
      ),
      throwsFormatException,
    );

    // 3. Oversized streaming response hard-stops immediately & removes .part
    final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => srv.close(force: true));
    var mode = 'oversized';
    srv.listen((req) async {
      if (mode == 'oversized') {
        req.response.statusCode = HttpStatus.ok;
        req.response.add(List.filled(64, 0x41));
        await req.response.close();
      } else if (mode == 'bad_range') {
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes 0-5/100');
        req.response.add(List.filled(6, 0x42));
        await req.response.close();
      } else if (mode == 'huge_manifest') {
        req.response.headers.contentType = ContentType.json;
        req.response.write('x' * (300 * 1024));
        await req.response.close();
      } else if (mode == 'equivocate') {
        final m = await sign({
          'channel': 'stable',
          'version': '0.14.0',
          'build': 60,
          'published_at': '2026-12-21T12:00:00Z',
          'min_app_version': '0.11.0',
          'schema_version': Store.schemaVersion,
          'package_url': 'http://127.0.0.1:${srv.port}/pkg.zip',
          'sha256': 'd' * 64,
          'size_bytes': 100,
          'notes_md': 'first',
        });
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(m));
        await req.response.close();
      } else if (mode == 'equivocate2') {
        final m = await sign({
          'channel': 'stable',
          'version': '0.14.0',
          'build': 60,
          'published_at': '2026-12-21T12:00:00Z',
          'min_app_version': '0.11.0',
          'schema_version': Store.schemaVersion,
          'package_url': 'http://127.0.0.1:${srv.port}/pkg.zip',
          'sha256': 'e' * 64,
          'size_bytes': 100,
          'notes_md': 'different digest same version!',
        });
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(m));
        await req.response.close();
      }
    });

    final overTarget = File(p.join(tempDir.path, 'over.zip'));
    await expectLater(
      downloadAndVerifyPackage(
        url: Uri.parse('http://127.0.0.1:${srv.port}/over.zip'),
        targetFile: overTarget,
        expectedSize: 16,
        expectedSha256: 'a' * 64,
      ),
      throwsFormatException,
    );
    expect(File('${overTarget.path}.part').existsSync(), isFalse);

    // 4. Invalid 206 Content-Range rejected
    mode = 'bad_range';
    final rangeTarget = File(p.join(tempDir.path, 'range.zip'));
    File('${rangeTarget.path}.part').writeAsBytesSync(List.filled(10, 0x41));
    await expectLater(
      downloadAndVerifyPackage(
        url: Uri.parse('http://127.0.0.1:${srv.port}/range.zip'),
        targetFile: rangeTarget,
        expectedSize: 100,
        expectedSha256: 'a' * 64,
      ),
      throwsFormatException,
    );
    expect(File('${rangeTarget.path}.part').existsSync(), isFalse);

    // 5. Oversized manifest (>256 KB) rejected
    mode = 'huge_manifest';
    final mDir = Directory(p.join(tempDir.path, 'm_bounds'))..createSync();
    final mSvc = LocalUpdateService(
      store: null,
      lockRoot: DataRoot(mDir),
      betaChannelEnabled: false,
      manifestUrl: Uri.parse('http://127.0.0.1:${srv.port}/index.json'),
      publicKeyBase64: pubB64,
    );
    final hugeRes = await mSvc.checkForUpdates();
    expect(hugeRes.phase, UpdatePhase.failed);
    expect(hugeRes.errorMessage, contains('262144'));

    // 6. Same version+build with different SHA-256 rejected (anti-equivocation)
    mode = 'equivocate';
    final okEq = await mSvc.checkForUpdates();
    expect(okEq.phase, UpdatePhase.available);
    mode = 'equivocate2';
    final badEq = await mSvc.checkForUpdates();
    expect(badEq.phase, UpdatePhase.failed);
    expect(badEq.errorMessage, contains('不同摘要'));

    // 7. Corrupted update_state.json fails closed
    final corruptDir = Directory(p.join(tempDir.path, 'corrupt_state'))..createSync();
    File(p.join(corruptDir.path, 'update_state.json')).writeAsStringSync('{not-json');
    final corruptSvc = LocalUpdateService(
      store: null,
      lockRoot: DataRoot(corruptDir),
      betaChannelEnabled: false,
      manifestUrl: Uri.parse('http://127.0.0.1:${srv.port}/index.json'),
      publicKeyBase64: pubB64,
    );
    final corruptRes = await corruptSvc.checkForUpdates();
    expect(corruptRes.phase, UpdatePhase.failed);
    expect(corruptRes.errorMessage, contains('损坏'));

    // 8. downloadAndVerify fails closed when corrupted and throws StateError from idle phase
    final corruptDl = await corruptSvc.downloadAndVerify();
    expect(corruptDl.phase, UpdatePhase.failed);
    expect(corruptDl.errorMessage, contains('损坏'));
    final idleSvc = LocalUpdateService(
      store: null,
      lockRoot: DataRoot(Directory(p.join(tempDir.path, 'idle_state'))..createSync()),
      betaChannelEnabled: false,
      manifestUrl: Uri.parse('http://127.0.0.1:${srv.port}/index.json'),
      publicKeyBase64: pubB64,
    );
    await expectLater(
      () => idleSvc.downloadAndVerify(),
      throwsA(isA<StateError>()),
    );

    // 9. remindLater persists reminder and clears manifest
    await mSvc.remindLater();
    expect(mSvc.currentState().phase, UpdatePhase.idle);
    expect(mSvc.currentState().manifest, isNull);
    final stateJson = jsonDecode(
      File(p.join(mDir.path, 'update_state.json')).readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(stateJson['lastAcceptedVersion'], '0.14.0');
    expect(stateJson['lastAcceptedSha256'], 'd' * 64);

    // 10. validateSafeRedirectTarget blocks HTTPS->HTTP downgrade & non-GitHub host, allows GitHub CDN
    expect(
      () => validateSafeRedirectTarget(
        Uri.parse('https://github.com/274210540/ai-companion-windows/releases/download/v0.11.2/pkg.zip'),
        Uri.parse('http://objects.githubusercontent.com/pkg.zip'),
        requireHttps: true,
        allowLoopback: false,
      ),
      throwsFormatException,
    );
    expect(
      () => validateSafeRedirectTarget(
        Uri.parse('https://github.com/274210540/ai-companion-windows/releases/download/v0.11.2/pkg.zip'),
        Uri.parse('https://evil.example.com/pkg.zip'),
        requireHttps: true,
        allowLoopback: false,
      ),
      throwsFormatException,
    );
    expect(
      () => validateSafeRedirectTarget(
        Uri.parse('https://github.com/274210540/ai-companion-windows/releases/download/v0.11.2/pkg.zip'),
        Uri.parse('https://objects.githubusercontent.com/github-production-release-asset/pkg.zip'),
        requireHttps: true,
        allowLoopback: false,
      ),
      returnsNormally,
    );
  });

  test('Plan 09 Round 2: canonical URI, strict 206 Range, 24h remindLater, read-only probe, ProfileManager barrier & updater.exe strict checks', () async {
    final algo = Ed25519();
    final kp = await algo.newKeyPair();
    final pubB64 = base64Encode((await kp.extractPublicKey()).bytes);
    Future<Map<String, Object?>> sign(Map<String, Object?> raw) async {
      final copy = Map<String, Object?>.from(raw);
      final sig = await algo.sign(
        utf8.encode(canonicalManifestPayload(copy)),
        keyPair: kp,
      );
      copy['signature_ed25519'] = base64Encode(sig.bytes);
      return copy;
    }

    // 1. P1 #11: canonical URI validation with pinned prefix
    const prefix = 'https://github.com/274210540/ai-companion-windows/releases/download';
    final validPkg = '$prefix/v0.12.0/Astralis-0.12.0-Windows-x64.zip';
    final baseManifest = <String, Object?>{
      'channel': 'stable',
      'version': '0.12.0',
      'build': 50,
      'published_at': '2026-12-21T12:00:00Z',
      'min_app_version': '0.11.0',
      'schema_version': Store.schemaVersion,
      'package_url': validPkg,
      'sha256': 'a' * 64,
      'size_bytes': 1234,
      'notes_md': 'ok',
    };
    expect(
      (await verifySignedManifest(
        await sign(baseManifest),
        publicKeyBase64: pubB64,
        requiredPackagePrefix: prefix,
        allowLoopback: false,
      )).version,
      '0.12.0',
    );
    for (final badUrl in [
      '$validPkg?token=1',
      '$validPkg#frag',
      '$prefix/v0.12.0/extra/Astralis-0.12.0-Windows-x64.zip',
      '$prefix/v0.12.0/../v0.12.0/Astralis-0.12.0-Windows-x64.zip',
      '$prefix/v0.12.0//Astralis-0.12.0-Windows-x64.zip',
      '$prefix/v0.12.0/Astralis-0.12.0-Windows-x64.zip%2f',
      '$prefix/v0.12.0/WrongName.zip',
      'https://user:pass@github.com/274210540/ai-companion-windows/releases/download/v0.12.0/Astralis-0.12.0-Windows-x64.zip',
      '$prefix\\v0.12.0\\Astralis-0.12.0-Windows-x64.zip',
    ]) {
      final m = await sign({...baseManifest, 'package_url': badUrl});
      await expectLater(
        verifySignedManifest(
          m,
          publicKeyBase64: pubB64,
          requiredPackagePrefix: prefix,
          allowLoopback: false,
        ),
        throwsFormatException,
        reason: 'Expected URL to be rejected: $badUrl',
      );
    }

    // 2. P1 #11: strict 206 Content-Range rejects '*' total and invalid end/length
    var rangeHeader = 'bytes 10-99/*';
    var rangeBody = List<int>.filled(90, 0x42);
    final rangeSrv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => rangeSrv.close(force: true));
    rangeSrv.listen((req) async {
      req.response.statusCode = HttpStatus.partialContent;
      req.response.headers.set('Content-Range', rangeHeader);
      req.response.add(rangeBody);
      await req.response.close();
    });
    for (final caseData in [
      ('bytes 10-99/*', List<int>.filled(90, 0x42)),
      ('bytes 10-100/100', List<int>.filled(91, 0x42)),
      ('bytes 10-9/100', <int>[]),
      ('bytes 10-49/100', List<int>.filled(60, 0x42)),
    ]) {
      rangeHeader = caseData.$1;
      rangeBody = caseData.$2;
      final t = File(p.join(tempDir.path, 'strict_range.zip'));
      File('${t.path}.part').writeAsBytesSync(List<int>.filled(10, 0x41));
      await expectLater(
        downloadAndVerifyPackage(
          url: Uri.parse('http://127.0.0.1:${rangeSrv.port}/pkg.zip'),
          targetFile: t,
          expectedSize: 100,
          expectedSha256: 'a' * 64,
        ),
        throwsFormatException,
        reason: 'Expected Content-Range to be rejected: $rangeHeader',
      );
      expect(File('${t.path}.part').existsSync(), isFalse);
    }

    // 3. P1 #12: 24h remindLater persists across restarts (background suppressed; manual & newer version shown)
    var curVer = '0.13.0';
    var curBuild = 45;
    var clock = DateTime.utc(2026, 12, 22, 10, 0, 0);
    final remSrv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => remSrv.close(force: true));
    remSrv.listen((req) async {
      final m = await sign({
        'channel': 'stable',
        'version': curVer,
        'build': curBuild,
        'published_at': '2026-12-22T09:00:00Z',
        'min_app_version': '0.11.0',
        'schema_version': Store.schemaVersion,
        'package_url': 'http://127.0.0.1:${remSrv.port}/pkg.zip',
        'sha256': (curVer == '0.13.0' ? 'c' : 'd') * 64,
        'size_bytes': 123,
        'notes_md': 'release $curVer',
      });
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(m));
      await req.response.close();
    });
    final remDir = Directory(p.join(tempDir.path, 'rem_state'))..createSync();
    final svc1 = LocalUpdateService(
      store: null,
      lockRoot: DataRoot(remDir),
      betaChannelEnabled: false,
      manifestUrl: Uri.parse('http://127.0.0.1:${remSrv.port}/index.json'),
      publicKeyBase64: pubB64,
      nowUtcProvider: () => clock,
    );
    expect((await svc1.checkForUpdates(background: true)).phase, UpdatePhase.available);
    await svc1.remindLater();

    // Restart with new service instance 1 hour later -> background suppressed, manual shows
    clock = clock.add(const Duration(hours: 1));
    final svc2 = LocalUpdateService(
      store: null,
      lockRoot: DataRoot(remDir),
      betaChannelEnabled: false,
      manifestUrl: Uri.parse('http://127.0.0.1:${remSrv.port}/index.json'),
      publicKeyBase64: pubB64,
      nowUtcProvider: () => clock,
    );
    expect(svc2.reminderActive, isTrue);
    expect((await svc2.checkForUpdates(background: true)).phase, UpdatePhase.idle);
    expect((await svc2.checkForUpdates(background: false)).phase, UpdatePhase.available);

    // Re-remind then advance to newer version -> background surfaces newer version immediately
    await svc2.remindLater();
    curVer = '0.14.0';
    curBuild = 46;
    expect((await svc2.checkForUpdates(background: true)).phase, UpdatePhase.available);

    // Re-remind 0.14.0 then advance clock past 24h -> background surfaces again
    await svc2.remindLater();
    clock = clock.add(const Duration(hours: 25));
    expect((await svc2.checkForUpdates(background: true)).phase, UpdatePhase.available);

    // 4. P1 #13: readDbSchemaVersionReadOnly creates ZERO backup files
    final roDir = Directory(p.join(tempDir.path, 'ro_probe'))..createSync();
    final roRoot = DataRoot(roDir, secretNamespace: 'ro_');
    final roDb = sqlite3.open(roRoot.dbFile.path);
    roDb.execute('PRAGMA user_version = 99;');
    roDb.close();
    expect(readDbSchemaVersionReadOnly(roRoot), 99);
    expect(readDbSchemaVersionReadOnly(roRoot), 99);
    expect(roRoot.backupsDir.existsSync(), isFalse);

    // 5. P1 #7: ProfileManager updateInstallLocked + waitForIdle drain/timeout
    final pmDir = Directory(p.join(tempDir.path, 'pm_barrier'))..createSync();
    final pm = ProfileManager(DataRoot(pmDir));
    await pm.initialize();
    addTearDown(pm.dispose);
    final popStarted = Completer<void>();
    final popGate = Completer<void>();
    final stagingFut = pm.stageProfile(
      '慢创建',
      populate: (r) async {
        Store.openRoot(r).close();
        popStarted.complete();
        await popGate.future;
      },
    );
    await popStarted.future.timeout(const Duration(seconds: 5));
    pm.updateInstallLocked = true;
    await expectLater(
      pm.createProfile(displayName: '被拦'),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      pm.waitForIdle(const Duration(milliseconds: 100)),
      throwsA(isA<TimeoutException>()),
    );
    popGate.complete();
    await pm.waitForIdle(const Duration(seconds: 5));
    await stagingFut;
    expect(pm.hasInFlightOp, isFalse);

    // 6. P1 #8 & P1 #13: updater.exe implicit dir collisions (BOTH orders), strict JSON health check, and early-failure PID wait
    final csc = File(
      p.join(
        Platform.environment['WINDIR'] ?? r'C:\Windows',
        r'Microsoft.NET\Framework64\v4.0.30319\csc.exe',
      ),
    );
    if (!csc.existsSync()) return;
    final binDir = Directory(p.join(tempDir.path, 'u2_bin'))..createSync();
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

    File compileStub(String name, String code) {
      final cs = File(p.join(binDir.path, '$name.cs'))..writeAsStringSync(code);
      final out = File(p.join(binDir.path, '$name.exe'));
      final r = Process.runSync(csc.path, ['/nologo', '/target:exe', '/out:${out.path}', cs.path]);
      expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
      return out;
    }

    final nestedFakeExe = compileStub('fake_nested_json', '''
using System.IO;
class P {
  static int Main(string[] args) {
    foreach (var a in args) {
      if (a.StartsWith("--post-update-check=")) {
        string p = a.Substring(20).Trim('"');
        File.WriteAllText(p, "{\\"nested\\":{\\"ok\\":true,\\"allProfilesCompatible\\":true,\\"pageReady\\":true},\\"ok\\":false,\\"version\\":\\"2.0.0\\",\\"build\\":2,\\"schemaVersion\\":15}");
        return 0;
      }
    }
    return 0;
  }
}
''');
    final launchMarker = File(p.join(tempDir.path, 'relaunched_at.txt'));
    final exitMarker = File(p.join(tempDir.path, 'child_exited_at.txt'));
    final markerExe = compileStub('fake_relaunch', '''
using System; using System.IO;
class P {
  static int Main() {
    File.WriteAllText(@"${launchMarker.path}", DateTime.UtcNow.Ticks.ToString());
    return 0;
  }
}
''');
    final waiterChildExe = compileStub('fake_old_child', '''
using System; using System.IO; using System.Threading;
class P {
  static int Main() {
    Thread.Sleep(1200);
    File.WriteAllText(@"${exitMarker.path}", DateTime.UtcNow.Ticks.ToString());
    return 0;
  }
}
''');

    File makeOrderedZip(String name, List<MapEntry<String, List<int>>> entries) {
      final arc = Archive();
      for (final e in entries) {
        arc.addFile(ArchiveFile(e.key, e.value.length, e.value));
      }
      final z = File(p.join(tempDir.path, name));
      z.writeAsBytesSync(ZipEncoder().encode(arc));
      return z;
    }
    List<MapEntry<String, List<int>>> baseEntries() => [
      const MapEntry('Astralis.exe', [1]),
      const MapEntry('companion.exe', [1]),
      const MapEntry('updater.exe', [1]),
      const MapEntry('CompanionBridge.exe', [1]),
      const MapEntry('flutter_windows.dll', [1]),
      const MapEntry('sqlite3.dll', [1]),
      const MapEntry('data/app.so', [1]),
      const MapEntry('web_ui/index.html', [1]),
      const MapEntry('DocumentTools/DocumentTools.exe', [1]),
    ];
    String shaOf(File f) => crypto.sha256.convert(f.readAsBytesSync()).toString();

    final uApp = Directory(p.join(tempDir.path, 'u2_app'))..createSync();
    final uBak = Directory(p.join(tempDir.path, 'u2_bak'));
    markerExe.copySync(p.join(uApp.path, 'companion.exe'));

    // Implicit dir collision order 1: data/a/b.txt then data/a
    final col1 = makeOrderedZip('col1.zip', [
      ...baseEntries(),
      const MapEntry('data/a/b.txt', [1, 2]),
      const MapEntry('data/a', [3]),
    ]);
    final r1 = Process.runSync(updaterExe.path, [
      '--app-dir', uApp.path, '--pkg', col1.path,
      '--expected-sha256', shaOf(col1), '--expected-size', '${col1.lengthSync()}',
      '--backup-dir', uBak.path, '--no-relaunch',
    ]);
    expect(r1.exitCode, 6);

    // Implicit dir collision order 2: data/a then data/a/b.txt
    final col2 = makeOrderedZip('col2.zip', [
      ...baseEntries(),
      const MapEntry('data/a', [3]),
      const MapEntry('data/a/b.txt', [1, 2]),
    ]);
    final r2 = Process.runSync(updaterExe.path, [
      '--app-dir', uApp.path, '--pkg', col2.path,
      '--expected-sha256', shaOf(col2), '--expected-size', '${col2.lengthSync()}',
      '--backup-dir', uBak.path, '--no-relaunch',
    ]);
    expect(r2.exitCode, 6);

    // Strict JSON health check rejects nested fake ok:true
    final nestedZip = makeOrderedZip('nested.zip', [
      const MapEntry('Astralis.exe', [1]),
      MapEntry('companion.exe', nestedFakeExe.readAsBytesSync()),
      const MapEntry('updater.exe', [1]),
      const MapEntry('CompanionBridge.exe', [1]),
      const MapEntry('flutter_windows.dll', [1]),
      const MapEntry('sqlite3.dll', [1]),
      const MapEntry('data/app.so', [1]),
      const MapEntry('web_ui/index.html', [1]),
      const MapEntry('DocumentTools/DocumentTools.exe', [1]),
    ]);
    final rNested = Process.runSync(updaterExe.path, [
      '--app-dir', uApp.path, '--pkg', nestedZip.path,
      '--expected-sha256', shaOf(nestedZip), '--expected-size', '${nestedZip.lengthSync()}',
      '--backup-dir', uBak.path, '--expected-version', '2.0.0', '--expected-build', '2',
      '--expected-schema', '15', '--no-relaunch',
    ]);
    expect(rNested.exitCode, 9);

    // Early failure (bad SHA) waits for live child PID to exit BEFORE relaunching
    final child = await Process.start(waiterChildExe.path, []);
    final rWait = await Process.run(updaterExe.path, [
      '--pid', '${child.pid}',
      '--app-dir', uApp.path, '--pkg', nestedZip.path,
      '--expected-sha256', '0' * 64, '--expected-size', '${nestedZip.lengthSync()}',
      '--backup-dir', uBak.path,
    ]);
    expect(rWait.exitCode, 12);
    final swWait = Stopwatch()..start();
    while (!launchMarker.existsSync() && swWait.elapsed < const Duration(seconds: 5)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(exitMarker.existsSync(), isTrue);
    expect(launchMarker.existsSync(), isTrue);
    final exitTicks = int.parse(exitMarker.readAsStringSync().trim());
    final launchTicks = int.parse(launchMarker.readAsStringSync().trim());
    expect(launchTicks, greaterThanOrEqualTo(exitTicks));
  });

  test('Plan 09 Round 3 P1 #7: Store SQLite read-only barrier blocks writes while snapshot succeeds; ProfileManager.runNativeMutation drains & rejects', () async {
    final sDir = Directory(p.join(tempDir.path, 'ro_barrier_store'))..createSync();
    final store = Store.open(sDir);
    addTearDown(store.close);
    final pid = store.savePartner(null, {'name': '原伙伴', 'description': 'd'});
    final sid = store.newSession(pid);

    store.setReadOnlyBarrier(true);
    expect(store.isReadOnlyBarrierActive, isTrue);
    expect(
      () => store.savePartner(null, {'name': '被阻止', 'description': 'd'}),
      throwsA(isA<SqliteException>()),
    );
    expect(
      () => store.beginTurn(pid, sid, 'blocked'),
      throwsA(isA<SqliteException>()),
    );
    expect(
      () => store.deletePartner(pid),
      throwsA(isA<SqliteException>()),
    );
    // Snapshot MUST still succeed while read-only barrier is active
    final snap = File(p.join(sDir.path, 'ro_snap.sqlite3'));
    store.snapshot(snap);
    expect(snap.existsSync(), isTrue);
    final chk = sqlite3.open(snap.path, mode: OpenMode.readOnly);
    expect(chk.select('PRAGMA integrity_check').single.values.single, 'ok');
    chk.close();

    // Releasing barrier restores normal writes
    store.setReadOnlyBarrier(false);
    expect(store.isReadOnlyBarrierActive, isFalse);
    final p2 = store.savePartner(null, {'name': '恢复后伙伴', 'description': 'd'});
    expect(p2, greaterThan(0));

    // ProfileManager.runNativeMutation drain / reject / timeout
    final pmDir = Directory(p.join(tempDir.path, 'pm_native_mut'))..createSync();
    final pm = ProfileManager(DataRoot(pmDir));
    await pm.initialize();
    addTearDown(pm.dispose);
    final entered = Completer<void>();
    final gate = Completer<void>();
    final inFlight = pm.runNativeMutation(() async {
      entered.complete();
      await gate.future;
      return 42;
    });
    await entered.future.timeout(const Duration(seconds: 5));
    expect(pm.hasInFlightOp, isTrue);
    pm.updateInstallLocked = true;
    await expectLater(
      pm.runNativeMutation(() async => 1),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      pm.waitForIdle(const Duration(milliseconds: 80)),
      throwsA(isA<TimeoutException>()),
    );
    gate.complete();
    await pm.waitForIdle(const Duration(seconds: 5));
    expect(await inFlight, 42);
    expect(pm.hasInFlightOp, isFalse);
  });
}
