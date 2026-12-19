import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:companion/backup_archive.dart';
import 'package:companion/contracts/m2_accounts_contract.dart';
import 'package:companion/data_root.dart';
import 'package:companion/profiles.dart';
import 'package:companion/store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory temp;
  late ProfileManager first, second;
  late File zip;
  late BackupArchive exporter, importer;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    temp = Directory.systemTemp.createTempSync('backup-');
    zip = File(p.join(temp.path, 'fixture.aipartner.zip'));
    first = ProfileManager(DataRoot(Directory(p.join(temp.path, 'source'))));
    second = ProfileManager(DataRoot(Directory(p.join(temp.path, 'target'))));
    await first.initialize();
    await second.initialize();
    exporter = BackupArchive(first);
    importer = BackupArchive(second);
    final db = first.store!;
    final id = db.savePartner(null, {'name': '星遥', 'description': '朋友'});
    final s = db.newSession(id);
    db.finish(id, db.beginTurn(id, s, '你好'), '晚上好', 'complete');
    db.saveMemory(id, null, '基本信息', '名字', '小白');
    db.saveProvider(
      name: '模拟',
      kind: '自定义',
      base: 'https://example.test/v1',
      reference: 'fixture',
      enabled: true,
      models: [CatalogModel('mock', enabled: true, window: 8192)],
    );
    await first.credentials.write(
      key: db.dataRoot.secretKey('fixture'),
      value: 'sk-local-fake-secret',
    );
    final sql = sqlite3.open(db.dataRoot.dbFile.path);
    sql.execute(
      "INSERT INTO authorized_paths(root,identity,scope) VALUES('fixture','1','read');INSERT INTO device_scopes(capability,target) VALUES('desktop','fixture');",
    );
    sql.close();
  });
  tearDown(() {
    first.dispose();
    second.dispose();
    temp.deleteSync(recursive: true);
  });
  Future<ProfileSummary> restore(
    BackupDryRunPreview preview, [
    String? password,
  ]) => importer.importArchive(
    preview: preview,
    strategy: BackupImportStrategy.asNewProfile,
    targetProfileName: '新账户',
    passphrase: password,
  );
  test('default export excludes keys and import preserves current user, resets grants', () async {
    await exporter.exportArchive(
      BackupExportRequest(destinationPath: zip.path),
    );
    final entries = ZipDecoder().decodeBytes(
      zip.readAsBytesSync(),
      verify: true,
    );
    expect(entries.any((f) => f.name == 'secrets.enc'), isFalse);
    for (final f in entries) {
      expect(latin1.decode(f.content), isNot(contains('sk-local-fake-secret')));
    }
    final original = second.activeProfile();
    final preview = await importer.previewArchive(zip.path);
    expect(preview.messageCount, 2);
    expect(preview.memoryCount, 1);
    expect(preview.crossDeviceRequiresReauth, isTrue);
    expect(second.listProfiles(), hasLength(1));
    final created = await restore(preview);
    expect(second.activeProfile().id, original.id);
    await second.switchProfile(created.id);
    final db = second.store!;
    expect(db.messages(1, 1).last['body'], '晚上好');
    expect(db.contactOptions['pause'], 1);
    expect(
      await second.credentials.read(key: db.dataRoot.secretKey('fixture')),
      isNull,
    );
    final sql = sqlite3.open(db.dataRoot.dbFile.path, mode: OpenMode.readOnly);
    for (final table in ['authorized_paths', 'device_scopes', 'task_sources']) {
      expect(sql.select('SELECT * FROM $table'), isEmpty);
    }
    expect(
      sql.select('SELECT * FROM tool_permissions WHERE enabled=1'),
      isEmpty,
    );
    sql.close();
  });
  test(
    'encrypted keys reject a wrong password and restore under a new namespace',
    () async {
      const pass = 'a unique passphrase';
      await exporter.exportArchive(
        BackupExportRequest(
          destinationPath: zip.path,
          includeEncryptedSecrets: true,
          passphrase: pass,
        ),
      );
      final preview = await importer.previewArchive(zip.path);
      expect(preview.includesEncryptedSecrets, isTrue);
      await expectLater(restore(preview, 'wrong'), throwsFormatException);
      expect(second.listProfiles(), hasLength(1));
      final profile = await restore(preview, pass);
      expect(
        await second.credentials.read(
          key: second.dataRootFor(profile.id).secretKey('fixture'),
        ),
        'sk-local-fake-secret',
      );
    },
  );
  test(
    'substitution, unsafe paths and changed checksums cannot reach a profile',
    () async {
      await exporter.exportArchive(
        BackupExportRequest(destinationPath: zip.path),
      );
      final preview = await importer.previewArchive(zip.path);
      final bytes = zip.readAsBytesSync();
      for (final name in [
        '../bad',
        'C:/bad',
        'avatars/../bad',
        'avatars/CON.image',
        'checksums.json',
      ]) {
        final entries = ZipDecoder().decodeBytes(bytes);
        entries.addFile(ArchiveFile.string(name, '{}'));
        zip.writeAsBytesSync(ZipEncoder().encodeBytes(entries));
        await expectLater(importer.previewArchive(zip.path), throwsA(anything));
      }
      zip.writeAsBytesSync(bytes);
      final before = await importer.previewArchive(zip.path);
      zip.writeAsBytesSync([1], mode: FileMode.append);
      await expectLater(restore(before), throwsFormatException);
      await expectLater(restore(preview), throwsStateError);
      expect(second.listProfiles(), hasLength(1));
      expect(File(p.join(temp.path, 'bad')).existsSync(), isFalse);
    },
  );
}
