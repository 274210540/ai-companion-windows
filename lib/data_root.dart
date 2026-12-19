import 'dart:io';

import 'package:path/path.dart' as p;

/// The existing single-profile layout. All paths stay relative to this root.
class DataRoot {
  const DataRoot(
    this.rootDir, {
    this.secretNamespace = '',
    this.isPortable = false,
  });

  factory DataRoot.installed(Directory support) =>
      DataRoot(Directory(p.join(support.path, 'companion')));

  final Directory rootDir;
  final String secretNamespace;
  final bool isPortable;
  File get dbFile => File(p.join(rootDir.path, 'companion.sqlite3'));
  File get instanceLockFile => File(p.join(rootDir.path, 'instance.lock'));
  Directory get backupsDir => secretNamespace.isEmpty
      ? rootDir
      : Directory(p.join(rootDir.path, 'backups'));
  Directory get exportsDir => Directory(p.join(rootDir.path, 'exports'));
  static Directory? portableDirectory(File executable) {
    final app = executable.parent;
    for (final dir in [app, app.parent]) {
      if (File(p.join(dir.path, 'portable.flag')).existsSync()) {
        return Directory(p.join(dir.path, 'userdata'));
      }
    }
    return null;
  }

  Directory get avatarsDir => Directory(p.join(rootDir.path, 'avatars'));
  String secretKey(String reference) => '$secretNamespace$reference';
}
