import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:companion/backup_archive.dart';
import 'package:companion/contracts/m2_accounts_contract.dart';
import 'package:companion/data_root.dart';
import 'package:companion/legacy_importer.dart';
import 'package:companion/profiles.dart';
import 'package:companion/rp_card_codec.dart';
import 'package:companion/store.dart';
import 'package:companion/updater.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  test(
    'Backup exports current app version, includes RP png avatars, and upgrades v12 archives safely to v14',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final dir = Directory.systemTemp.createTempSync('bak_v12_compat_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final root = DataRoot(Directory(p.join(dir.path, 'data')));
      final mgr = ProfileManager(root);
      await mgr.initialize();
      final store = mgr.store!;
      final pid = store.savePartner(null, {'name': '小星', 'description': '测试'});
      final sid = store.newSession(pid);
      final t1 = store.beginTurn(pid, sid, '你好');
      store.finish(pid, t1, '你好呀', 'complete');

      // Seed an RP character with a .png avatar in avatarsDir
      store.dataRoot.avatarsDir.createSync(recursive: true);
      const rpPngName = 'rp_compat_avatar.png';
      final pngBytes = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4];
      File(p.join(store.dataRoot.avatarsDir.path, rpPngName))
          .writeAsBytesSync(pngBytes);
      store.saveRpCharacter(
        const ImportedRpCard(name: '星辰旅人', specVersion: 'v2'),
        avatarFileName: rpPngName,
      );

      final bak = BackupArchive(mgr);
      final outZip = p.join(dir.path, 'current.aipartner.zip');
      await bak.exportArchive(
        BackupExportRequest(
          destinationPath: outZip,
          includeEncryptedSecrets: false,
        ),
      );
      final archive = ZipDecoder().decodeBytes(File(outZip).readAsBytesSync());
      final manifestFile = archive.findFile('manifest.json')!;
      final manifest =
          jsonDecode(utf8.decode(manifestFile.content as List<int>)) as Map;
      expect(manifest['app_version'], kCurrentAppVersion);
      expect(archive.findFile('avatars/$rpPngName'), isNotNull);

      // Build a synthetic v12 backup ZIP by dropping M3 tables from a snapshot
      final v12Dir = Directory(p.join(dir.path, 'v12_src'))..createSync();
      final v12DbPath = p.join(v12Dir.path, 'companion.sqlite3');
      store.snapshot(File(v12DbPath));
      final raw = sqlite3.open(v12DbPath);
      for (final tbl in [
        'rp_branches',
        'rp_story_summaries',
        'rp_var_snapshots',
        'rp_var_states',
        'rp_var_schemas',
        'session_rp_bindings',
        'rp_personas',
        'rp_presets',
        'rp_worldbook_entries',
        'rp_worldbooks',
        'rp_characters',
      ]) {
        raw.execute('DROP TABLE IF EXISTS $tbl');
      }
      raw.execute('PRAGMA user_version = 12');
      raw.close();

      final dbBytes = File(v12DbPath).readAsBytesSync();
      final counts = inspectDatabase(File(v12DbPath), thorough: true);
      final v12ManifestBytes = utf8.encode(
        jsonEncode({
          'format_version': 1,
          'app_version': '0.8.8',
          'schema_version': 12,
          'exported_at': DateTime.now().toUtc().toIso8601String(),
          'counts': counts,
          'source_device_fingerprint_hash': 'other-device',
          'database_sha256': sha256.convert(dbBytes).toString(),
          'includes_encrypted_secrets': false,
        }),
      );
      final entries = <String, List<int>>{
        'companion.sqlite3': dbBytes,
        'manifest.json': v12ManifestBytes,
      };
      final sumsBytes = utf8.encode(
        jsonEncode({
          for (final e in entries.entries)
            e.key: sha256.convert(e.value).toString(),
        }),
      );
      entries['checksums.json'] = sumsBytes;
      final zipOut = Archive();
      for (final e in entries.entries) {
        zipOut.addFile(ArchiveFile(e.key, e.value.length, e.value));
      }
      final v12ZipPath = p.join(dir.path, 'legacy_v12.aipartner.zip');
      File(v12ZipPath).writeAsBytesSync(ZipEncoder().encode(zipOut));

      final preview = await bak.previewArchive(v12ZipPath);
      expect(preview.sourceSchemaVersion, 12);
      expect(preview.partnerCount, 1);
      expect(preview.messageCount, 2);
      expect(
        preview.conflictNotes.any((n) => n.contains('自动升级至 v${Store.schemaVersion}')),
        isTrue,
      );

      final importedProfile = await bak.importArchive(
        preview: preview,
        strategy: BackupImportStrategy.asNewProfile,
        targetProfileName: 'v12升级账户',
      );
      await mgr.switchProfile(importedProfile.id);
      expect(mgr.store!.partners().single['name'], '小星');
      expect(mgr.store!.rpCharacters(), isEmpty);
      mgr.dispose();
    },
  );
}
