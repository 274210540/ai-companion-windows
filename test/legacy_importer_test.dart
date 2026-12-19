import 'dart:io';

import 'package:companion/data_root.dart';
import 'package:companion/legacy_importer.dart';
import 'package:companion/profiles.dart';
import 'package:companion/store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory temp;
  late DataRoot legacy;
  late ProfileManager manager;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({'ref': 'old-key'});
    temp = Directory.systemTemp.createTempSync('legacy-test-');
    legacy = DataRoot.installed(temp);
    manager = ProfileManager(
      DataRoot(Directory(p.join(temp.path, 'new'))),
      legacy: legacy,
    );
    await manager.initialize();
  });
  tearDown(() {
    manager.dispose();
    temp.deleteSync(recursive: true);
  });
  for (final version in [6, 10, 11, 12]) {
    test('read-only v$version probe and verified migration', () async {
      final old = Store.openRoot(legacy);
      final a = old.savePartner(null, {'name': '星遥', 'description': '朋友'});
      final s = old.newSession(a);
      old.finish(a, old.beginTurn(a, s, '旧消息'), '旧回复', 'complete');
      old.saveProvider(
        name: '模拟',
        kind: '自定义',
        base: 'https://example.test/v1',
        reference: 'ref',
        enabled: true,
        models: [CatalogModel('mock', enabled: true, window: 8192)],
      );
      old.close();
      legacy.instanceLockFile.createSync();
      final db = sqlite3.open(legacy.dbFile.path);
      if (version < 12) {
        db.execute('ALTER TABLE messages DROP COLUMN edited_at');
      }
      if (version < 11) {
        db.execute("""DROP TRIGGER clear_quote;
    DROP TRIGGER clear_drafts_quote;
    DROP TRIGGER clear_outbox_quote;
    DROP TABLE message_quotes;
    DROP TABLE memory_writes;
    DROP TABLE message_revisions;
    DROP TABLE contact_muted_topics;
    DROP TABLE app_preferences;
    ALTER TABLE drafts DROP COLUMN quote_message_id;
    ALTER TABLE drafts DROP COLUMN quote_excerpt;
    ALTER TABLE outbox DROP COLUMN quote_message_id;
    ALTER TABLE outbox DROP COLUMN quote_excerpt;
    ALTER TABLE messages DROP COLUMN selected_version;
    ALTER TABLE messages DROP COLUMN reply_model;
    ALTER TABLE memory_events DROP COLUMN temporal;
    ALTER TABLE memory_events DROP COLUMN valid_until;
""");
      }
      if (version == 6) {
        db.execute(
          'DROP TABLE device_scopes; DROP TABLE contact_inbox; DROP TABLE contact_rules; DROP TABLE contact_pauses; DROP TABLE contact_options; DROP TABLE task_sources; DROP TABLE authorized_paths;',
        );
      }
      db.execute('PRAGMA user_version=$version');
      db.close();
      final bytes = legacy.dbFile.readAsBytesSync();
      final importer = LegacyImporter(manager);
      final preview = await importer.probeLegacyData();
      expect(preview.messageCount, 2);
      expect(preview.schemaVersion, version);
      expect(manager.listProfiles(), hasLength(1));
      expect(legacy.dbFile.readAsBytesSync(), bytes);
      final result = await importer.migrateLegacyData(targetProfileName: '原账户');
      expect(manager.store!.messages(a, s).last['body'], '旧回复');
      expect(
        await manager.credentials.read(
          key: manager.store!.dataRoot.secretKey('ref'),
        ),
        'old-key',
      );
      expect(
        File(p.join(result.backupPath, 'companion.sqlite3')).readAsBytesSync(),
        bytes,
      );
      expect(legacy.dbFile.readAsBytesSync(), bytes);
      expect((await importer.probeLegacyData()).detected, isFalse);
    });
  }
  test(
    'corruption after preview leaves the open profile and original intact',
    () async {
      Store.openRoot(legacy).close();
      final importer = LegacyImporter(manager);
      await importer.probeLegacyData();
      final before = manager.store;
      legacy.dbFile.writeAsStringSync('invalid');
      await expectLater(
        importer.migrateLegacyData(targetProfileName: '失败'),
        throwsA(anything),
      );
      expect(manager.store, same(before));
      expect(manager.listProfiles(), hasLength(1));
      expect(legacy.dbFile.readAsStringSync(), 'invalid');
    },
  );
}
