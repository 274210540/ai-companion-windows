import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'contracts/m2_accounts_contract.dart';
import 'profiles.dart';
import 'store.dart' show Store;

Map<String, int> databaseCounts(Database db) {
  final tables = db
      .select("SELECT name FROM sqlite_master WHERE type='table'")
      .map((r) => r['name'])
      .toSet();
  final version = db.select('PRAGMA user_version').single.values.single as int;
  if (version < 1 ||
      version > Store.schemaVersion ||
      !tables.containsAll([
        'partners',
        'sessions',
        'messages',
        'memories',
        version >= 3 ? 'api_providers' : 'models',
      ])) {
    throw const FormatException('无法识别的数据库版本或表结构。');
  }
  return {
    'schema': version,
    for (final table in [
      'partners',
      'sessions',
      'messages',
      'memories',
      version >= 3 ? 'api_providers' : 'models',
    ])
      table == 'models' ? 'api_providers' : table:
          db.select('SELECT count(*) n FROM $table').single['n'] as int,
  };
}

Map<String, int> inspectDatabase(File file, {bool thorough = false}) {
  final db = sqlite3.open(file.path, mode: OpenMode.readOnly);
  try {
    db.execute('PRAGMA trusted_schema=OFF');
    final counts = databaseCounts(db);
    if (thorough &&
        (db.select('PRAGMA integrity_check').single.values.single != 'ok' ||
            db.select('PRAGMA foreign_key_check').isNotEmpty)) {
      throw const FormatException('数据库完整性检查失败。');
    }
    return counts;
  } finally {
    db.close();
  }
}

void verifyCounts(Map<String, int> old, Map<String, int> current) {
  for (final key in [
    'partners',
    'sessions',
    'messages',
    'memories',
    'api_providers',
  ]) {
    if (old[key] != current[key]) throw const FormatException('迁移前后数据计数不一致。');
  }
}

class LegacyImporter implements M2LegacyImporterContract {
  LegacyImporter(this.profiles);
  final ProfileManager profiles;
  Map<String, int>? _preview;

  @override
  Future<LegacyProbeResult> probeLegacyData() async {
    final legacy = profiles.legacy;
    if (profiles.isPortableMode ||
        profiles.legacyImported ||
        legacy == null ||
        !legacy.dbFile.existsSync()) {
      return LegacyProbeResult.none;
    }
    final counts = inspectDatabase(legacy.dbFile);
    _preview = counts;
    return LegacyProbeResult(
      detected: true,
      legacyPath: legacy.rootDir.path,
      schemaVersion: counts['schema'],
      partnerCount: counts['partners']!,
      sessionCount: counts['sessions']!,
      messageCount: counts['messages']!,
      memoryCount: counts['memories']!,
      providerCount: counts['api_providers']!,
    );
  }

  static Future<void> _copy(Directory source, Directory dest) async {
    dest.createSync(recursive: true);
    await for (final item in source.list(followLinks: false)) {
      final path = p.join(dest.path, p.basename(item.path));
      if (item is Link) throw const FormatException('旧目录中有链接，已停止复制。');
      if (item is Directory) await _copy(item, Directory(path));
      if (item is File) {
        if (p.basename(item.path) == 'instance.lock') continue;
        final copy = await item.copy(path);
        if (await copy.length() != await item.length()) {
          throw StateError('复制不完整。');
        }
      }
    }
  }

  @override
  Future<LegacyMigrationResult> migrateLegacyData({
    required String targetProfileName,
  }) async {
    final legacy = profiles.legacy;
    final counts = _preview;
    if (counts == null ||
        legacy == null ||
        profiles.isPortableMode ||
        profiles.legacyImported) {
      throw StateError('请重新查看迁移预览。');
    }
    final snapshot =
        'legacy-pre-migration-${DateTime.now().microsecondsSinceEpoch}';
    final profile = await profiles.stageProfile(
      targetProfileName,
      fromLegacy: true,
      populate: (root) async {
        final backup = Directory(p.join(root.backupsDir.path, snapshot));
        final lock = legacy.instanceLockFile.existsSync()
            ? legacy.instanceLockFile.openSync()
            : null;
        try {
          try {
            lock?.lockSync(FileLock.shared);
          } on FileSystemException {
            throw StateError('请先退出旧版本（包括托盘）。');
          }
          verifyCounts(counts, inspectDatabase(legacy.dbFile, thorough: true));
          await _copy(legacy.rootDir, backup);
        } finally {
          lock?.closeSync();
        }
        for (final suffix in ['', '-wal', '-shm']) {
          final copy = File(p.join(backup.path, 'companion.sqlite3$suffix'));
          if (copy.existsSync()) await copy.copy('${root.dbFile.path}$suffix');
        }
        for (final name in ['avatars', 'custom_media']) {
          final dir = Directory(p.join(backup.path, name));
          if (dir.existsSync()) {
            await _copy(dir, Directory(p.join(root.rootDir.path, name)));
          }
        }
        final theme = File(p.join(backup.path, 'ui_theme.json'));
        if (theme.existsSync()) {
          await theme.copy(p.join(root.rootDir.path, 'ui_theme.json'));
        }
        final db = Store.openRoot(root);
        try {
          for (final row in db.providers()) {
            final ref = row['secret_ref'] as String;
            final value = await profiles.credentials.read(
              key: legacy.secretKey(ref),
            );
            if (value != null && value.isNotEmpty) {
              await profiles.credentials.write(
                key: root.secretKey(ref),
                value: value,
              );
            }
          }
        } finally {
          db.close();
        }
        verifyCounts(counts, inspectDatabase(root.dbFile, thorough: true));
      },
    );
    final result = LegacyMigrationResult(
      createdProfileId: profile.id,
      backupPath: p.join(
        profiles.dataRootFor(profile.id).backupsDir.path,
        snapshot,
      ),
      migratedPartners: counts['partners']!,
      migratedMessages: counts['messages']!,
    );
    await profiles.switchProfile(profile.id);
    return result;
  }
}
