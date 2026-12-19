import 'dart:io';

import 'package:path/path.dart' as p;

// Windows temp suffixes can contain seven digits, which memory treats as private.
Directory memoryTestDirectory(String prefix) {
  final build = Directory('build').absolute;
  for (var attempt = 0; attempt < 16; attempt++) {
    final dir = build.createTempSync(prefix);
    if (!RegExp(r'\d{7}').hasMatch(p.basename(dir.path))) return dir;
    dir.deleteSync();
  }
  throw StateError('Could not generate a non-sensitive test directory name');
}
