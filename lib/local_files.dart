import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

const _maxBytes = 256 * 1024;
const maxToolOutput = 4000;
final _kernel = DynamicLibrary.open('kernel32.dll');
final _open = _kernel
    .lookupFunction<
      IntPtr Function(
        Pointer<Utf16>,
        Uint32,
        Uint32,
        IntPtr,
        Uint32,
        Uint32,
        IntPtr,
      ),
      int Function(Pointer<Utf16>, int, int, int, int, int, int)
    >('CreateFileW');
final _info = _kernel
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint32>),
      int Function(int, Pointer<Uint32>)
    >('GetFileInformationByHandle');
final _path = _kernel
    .lookupFunction<
      Uint32 Function(IntPtr, Pointer<Utf16>, Uint32, Uint32),
      int Function(int, Pointer<Utf16>, int, int)
    >('GetFinalPathNameByHandleW');
final _close = _kernel
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
final _replaceFile = _kernel
    .lookupFunction<
      Int32 Function(
        Pointer<Utf16>,
        Pointer<Utf16>,
        Pointer<Utf16>,
        Uint32,
        Pointer<Void>,
        Pointer<Void>,
      ),
      int Function(
        Pointer<Utf16>,
        Pointer<Utf16>,
        Pointer<Utf16>,
        int,
        Pointer<Void>,
        Pointer<Void>,
      )
    >('ReplaceFileW');
final _read = _kernel
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, IntPtr),
      int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, int)
    >('ReadFile');
final _drive = _kernel
    .lookupFunction<
      Uint32 Function(Pointer<Utf16>),
      int Function(Pointer<Utf16>)
    >('GetDriveTypeW');
final _admin = DynamicLibrary.open('shell32.dll')
    .lookupFunction<Int32 Function(), int Function()>('IsUserAnAdmin');
final _reg = DynamicLibrary.open('advapi32.dll')
    .lookupFunction<
      Int32 Function(
        IntPtr,
        Pointer<Utf16>,
        Pointer<Utf16>,
        Uint32,
        IntPtr,
        Pointer<Utf16>,
        Pointer<Uint32>,
      ),
      int Function(
        int,
        Pointer<Utf16>,
        Pointer<Utf16>,
        int,
        int,
        Pointer<Utf16>,
        Pointer<Uint32>,
      )
    >('RegGetValueW');

class LocalFailure implements Exception {
  const LocalFailure(this.message);
  final String message;
}

Never _deny() => throw const LocalFailure('路径、文件类型或内容不在允许范围内。');
final _blocked = RegExp(
  r'^(windows|users\\public|program files(?: \(x86\))?|programdata|system volume information|appdata|application data|credentials?|vault|keychains?|user data|google chrome|mozilla|firefox|edge|chromium|bravesoftware|companion|[.$].*|con|aux|nul|prn|com\d|lpt\d)(?:\.|$)|password|secret|token|private.key|api.key|credential|密码|凭据|密钥|验证码|银行卡|~\d',
  caseSensitive: false,
);
final _private = RegExp(
  r'password|passwd|secret|authorization\s*:|bearer\s|api[_ -]?key|token\s*[:=]|sk-[\w-]{10,}|private key|密码|密钥|验证码|银行卡|[a-z0-9+/_-]{48,}',
  caseSensitive: false,
);

// Resolve redirected folders locally. RegGetValue expands environment variables.
String? knownFolder(String name) => using((a) {
  final buf = a<Uint16>(32768).cast<Utf16>(), size = a<Uint32>()..value = 65536;
  final ok = _reg(
    -2147483647,
    r'Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'
        .toNativeUtf16(allocator: a),
    name.toNativeUtf16(allocator: a),
    2,
    0,
    buf,
    size,
  );
  return ok == 0 ? buf.toDartString() : null;
});

bool _safePart(String name) =>
    name.isNotEmpty &&
    !_blocked.hasMatch(name) &&
    !RegExp(r'[\\/:*?"<>|\x00-\x1f\u202a-\u202e\u2066-\u2069]|[ .]$')
        .hasMatch(name);
String relativeName(String name, {bool file = false}) {
  if (name.isEmpty && !file) return '';
  final parts = name.replaceAll('\\', '/').split('/');
  if (name.length > 210 || !parts.every(_safePart)) {
    _deny();
  }
  return parts.join('/');
}

// Read and verify the same handle. Reject reparse points, aliases and hard links.
T _checked<T>(
  String path,
  bool directory,
  T Function(int, Pointer<Uint32>, Arena) use,
) => using((arena) {
  final h = _open(
    path.toNativeUtf16(allocator: arena),
    directory ? 0x80 : 0x80000000,
    directory ? 3 : 1,
    0,
    3,
    0x02200000,
    0,
  );
  if (h == -1) _deny();
  try {
    final info = arena<Uint32>(13);
    final buf = arena<Uint16>(32768).cast<Utf16>();
    final count = _path(h, buf, 32768, 0);
    if (count == 0 ||
        count >= 32768 ||
        _info(h, info) == 0 ||
        (info[0] & (directory && path.length == 3 ? 0x410 : 0x414)) !=
            (directory ? 0x10 : 0) ||
        !directory && info[10] != 1 ||
        buf.toDartString(length: count).toLowerCase() !=
            '\\\\?\\$path'.toLowerCase()) {
      _deny();
    }
    return use(h, info, arena);
  } finally {
    _close(h);
  }
});

String folderIdentity(String root) {
  if (!Platform.isWindows ||
      !RegExp(r'^[A-Za-z]:\\').hasMatch(root) ||
      root.length > 235 ||
      !p.equals(root, p.normalize(root)) ||
      !{2, 3}.contains(
        using((a) => _drive(root.substring(0, 3).toNativeUtf16(allocator: a))),
      )) {
    _deny();
  }
  String identity(int h, Pointer<Uint32> i, Arena a) =>
      '${i[7]}-${i[11]}-${i[12]}-${i[1]}-${i[2]}';
  if (root.length == 3) return _checked(root, true, identity);
  final parts = root.substring(3).split('\\');
  if (parts.isEmpty ||
      parts.length == 1 && parts.first.toLowerCase() == 'users') {
    _deny();
  }
  var current = root.substring(0, 3);
  var key = '';
  for (final part in parts) {
    if (!_safePart(part)) _deny();
    current = p.join(current, part);
    key = _checked(current, true, identity);
  }
  return key;
}

String _text(String path, {bool config = false}) => _checked(path, false, (
  h,
  i,
  a,
) {
  if (i[8] != 0 || i[9] > _maxBytes) {
    throw const LocalFailure('文件超过 256 KB，未读取内容。');
  }
  final buf = a<Uint8>(i[9] + 1), n = a<Uint32>();
  if (_read(h, buf, i[9], n, 0) == 0 || n.value != i[9]) _deny();
  final value = utf8.decode(buf.asTypedList(n.value));
  if (value.contains('\x00') || !config && _private.hasMatch(value)) _deny();
  return value;
});
String bounded(String value) {
  if (value.length <= maxToolOutput) return value;
  final end = value.codeUnitAt(maxToolOutput - 1);
  return '${value.substring(0, maxToolOutput - (end >= 0xd800 && end <= 0xdbff ? 1 : 0))}\n…已截断';
}

Future<String> fileQuery(
  String root,
  String identity,
  String action,
  String relative,
  String query,
  bool Function() stop,
) async {
  if (folderIdentity(root) != identity) _deny();
  relative = relativeName(relative, file: action == 'read_text');
  if (stop()) throw const LocalFailure('已停止');
  if (relative.isEmpty && root.length == 3 && action != 'list_files') {
    throw const LocalFailure('搜索时请指定盘内的具体文件夹。');
  }
  final dir = relative.isEmpty
      ? root
      : p.joinAll([root, ...relative.split('/')]);
  if (dir != root && !p.isWithin(root, dir)) _deny();
  if (action == 'read_text') {
    folderIdentity(p.dirname(dir));
    try {
      return bounded(_text(dir));
    } on FormatException {
      throw const LocalFailure('文件存在，但不是可直接读取的 UTF-8 文本。请先转换格式。');
    }
  }
  if (!['list_files', 'find_files', 'search_text'].contains(action)) _deny();
  final lines = <String>[];
  final queue = [dir];
  var count = 0, bytes = 0;
  while (queue.isNotEmpty) {
    final path = queue.removeLast();
    folderIdentity(path);
    await for (final e in Directory(path).list(followLinks: false)) {
      if (stop()) throw const LocalFailure('已停止');
      if (++count > 600 || lines.length >= 50 || bytes >= 2 * 1024 * 1024) {
        return bounded([...lines, '…已达到扫描上限'].join('\n'));
      }
      final name = p.basename(e.path);
      if (!_safePart(name) || e is Link) continue;
      final rel = p.relative(e.path, from: root).replaceAll('\\', '/');
      try {
        if (e is Directory) {
          _checked(e.path, true, (_, i, a) => true);
          if (action == 'list_files') {
            lines.add('$rel/');
          } else if (p.split(rel).length <= 6) {
            queue.add(e.path);
          }
        } else if (e is File) {
          if (action == 'search_text') {
            final content = _text(e.path);
            bytes += utf8.encode(content).length;
            var n = 0;
            for (final line in const LineSplitter().convert(content)) {
              n++;
              if (line.toLowerCase().contains(query.toLowerCase())) {
                lines.add(
                  '$rel:$n  ${line.substring(0, line.length.clamp(0, 160))}',
                );
                break;
              }
            }
          } else if (name.toLowerCase().contains(query.toLowerCase())) {
            _checked(e.path, false, (_, i, a) => true);
            lines.add(rel);
          }
        }
      } on LocalFailure {
        continue;
      } on FormatException {
        continue;
      }
    }
  }
  return lines.isEmpty ? '没有匹配的可见文件或目录' : bounded(lines.join('\n'));
}

String? gitBinary() => using((a) {
  final buf = a<Uint16>(1024).cast<Utf16>(), n = a<Uint32>()..value = 2048;
  if (_reg(
        -2147483646,
        'SOFTWARE\\GitForWindows'.toNativeUtf16(allocator: a),
        'InstallPath'.toNativeUtf16(allocator: a),
        2,
        0,
        buf,
        n,
      ) !=
      0) {
    return null;
  }
  for (final name in ['ucrt64', 'mingw64']) {
    final exe = p.join(buf.toDartString(), name, 'bin', 'git.exe');
    if (RegExp(r'^[A-Za-z]:\\').hasMatch(exe) && File(exe).existsSync()) {
      return exe;
    }
  }
  return null;
});

const gitTemplates = {
  'git_status': 'git status --short --branch',
  'git_diff': 'git diff --stat',
};
Future<String> gitQuery(
  String root,
  String identity,
  String action,
  Future<void> cancel,
) async {
  final exe = gitBinary();
  if (exe == null) throw const LocalFailure('未找到系统安装的 Git for Windows。');
  if (_admin() != 0) throw const LocalFailure('请以普通用户身份启动后使用命令。');
  if (folderIdentity(root) != identity || !gitTemplates.containsKey(action)) {
    _deny();
  }
  final repo = p.join(root, '.git');
  _checked(repo, true, (_, i, a) => true);
  final config = _text(p.join(repo, 'config'), config: true);
  // Only regular worktrees without delegated configuration or executable filters.
  if (RegExp(
        r'include|filter|fsmonitor|hooksPath|worktree\s*=|external|textconv|command|alternate|sshcommand|pager|\\\s*[\r\n]',
        caseSensitive: false,
      ).hasMatch(config) ||
      [
        'commondir',
        'config.worktree',
        'objects/info/alternates',
      ].any((name) => File(p.join(repo, name)).existsSync())) {
    _deny();
  }
  final args = [
    '--no-pager',
    '--no-optional-locks',
    '-c',
    'core.fsmonitor=false',
    '-c',
    'core.hooksPath=NUL',
    '-c',
    'core.quotePath=false',
    '-c',
    'core.untrackedCache=false',
    if (action == 'git_status') ...[
      'status',
      '--short',
      '--branch',
      '--untracked-files=normal',
      '--ignore-submodules=all',
    ] else ...[
      'diff',
      '--stat',
      '--no-ext-diff',
      '--no-textconv',
      '--ignore-submodules=all',
    ],
  ];
  final system = Platform.environment['SystemRoot']!;
  final process = await Process.start(
    exe,
    args,
    workingDirectory: root,
    runInShell: false,
    includeParentEnvironment: false,
    environment: {
      'SYSTEMROOT': system,
      'WINDIR': system,
      'PATH': p.join(system, 'System32'),
      'GIT_DIR': repo,
      'GIT_WORK_TREE': root,
      'GIT_CONFIG_NOSYSTEM': '1',
      'GIT_CONFIG_GLOBAL': 'NUL',
      'GIT_TERMINAL_PROMPT': '0',
      'GIT_NO_LAZY_FETCH': '1',
      'GIT_ATTR_NOSYSTEM': '1',
      'GIT_OPTIONAL_LOCKS': '0',
    },
  );
  var done = false, overflow = false;
  unawaited(
    cancel.then((_) {
      if (!done) process.kill();
    }),
  );
  final buffer = BytesBuilder();
  void collect(List<int> data) {
    if (buffer.length + data.length > 32768) {
      overflow = true;
      process.kill();
    } else {
      buffer.add(data);
    }
  }

  try {
    await Future.wait([
      process.stdout.forEach(collect),
      process.stderr.drain<void>(),
    ]);
    if (await process.exitCode != 0 || overflow) {
      throw const LocalFailure('命令失败或输出超限。请检查项目与权限。');
    }
    final output = utf8.decode(buffer.takeBytes()).trim();
    return bounded(
      output.isEmpty
          ? '没有变更'
          : const LineSplitter()
                .convert(output)
                .map(
                  (s) => _private.hasMatch(s) || _blocked.hasMatch(s.trim())
                      ? '[隐去敏感条目]'
                      : s,
                )
                .join('\n'),
    );
  } finally {
    done = true;
  }
}

/// Redacts lines containing suspected credentials/secrets before returning
/// tool output to the model.
String redactSensitiveLines(String text) {
  if (text.isEmpty) return text;
  return const LineSplitter()
      .convert(text)
      .map((line) => _private.hasMatch(line) ? '[已隐去疑似凭据]' : line)
      .join('\n');
}

/// Resolves common user directory aliases (e.g. "桌面", "Desktop", "文档", "下载", "~")
/// or normalizes a Windows path for safe agent file tools.
String resolveAgentPath(String rawPath) {
  var trimmed = rawPath.trim();
  if (trimmed.isEmpty) {
    final desktop = knownFolder('Desktop');
    if (desktop != null && desktop.isNotEmpty) return p.normalize(desktop);
    final home = Platform.environment['USERPROFILE'] ?? '';
    if (home.isNotEmpty) return p.normalize(home);
    _deny();
  }
  final normalizedSlash = trimmed.replaceAll('/', '\\');
  final lower = normalizedSlash.toLowerCase();
  final home = Platform.environment['USERPROFILE'] ?? '';
  String? aliasBase;
  String rest = '';
  void matchAlias(List<String> keys, String? resolved) {
    if (aliasBase != null || resolved == null || resolved.isEmpty) return;
    for (final k in keys) {
      if (lower == k) {
        aliasBase = resolved;
        rest = '';
        return;
      }
      if (lower.startsWith('$k\\')) {
        aliasBase = resolved;
        rest = normalizedSlash.substring(k.length + 1);
        return;
      }
    }
  }

  matchAlias(['桌面', 'desktop'], knownFolder('Desktop'));
  matchAlias(['文档', 'documents', '我的文档'], knownFolder('Personal'));
  matchAlias([
    '下载',
    'downloads',
  ], knownFolder('{374DE290-123F-4565-9164-39C4925E467B}'));
  matchAlias(['图片', 'pictures'], knownFolder('My Pictures'));
  matchAlias(['~', '用户目录', 'home'], home);
  if (aliasBase != null) {
    return p.normalize(rest.isEmpty ? aliasBase! : p.join(aliasBase!, rest));
  }
  return p.normalize(normalizedSlash);
}

/// Safely writes or appends UTF-8 text to a local file while enforcing the same
/// Win32 reparse-point, symlink, hard-link, and protected-directory guards as
/// [fileQuery].
String writeTextFile(String rawPath, String content, {bool append = false}) {
  if (content.contains('\x00')) {
    throw const LocalFailure('文件内容包含非法空字节，已拒绝写入。');
  }
  final encoded = utf8.encode(content);
  if (encoded.length > _maxBytes) {
    throw const LocalFailure('单次写入内容超过 256 KB 上限，已拒绝写入。');
  }
  final target = resolveAgentPath(rawPath);
  if (!Platform.isWindows ||
      !RegExp(r'^[A-Za-z]:\\').hasMatch(target) ||
      target.length > 235) {
    _deny();
  }
  final fileName = p.basename(target);
  if (!_safePart(fileName)) _deny();
  final parent = p.dirname(target);
  if (parent == target || parent.length <= 3) {
    throw const LocalFailure('不允许直接在磁盘根目录写入文件，请指定具体文件夹。');
  }
  // Validate every component of the parent path before creating missing folders.
  final parentParts = parent.substring(3).split('\\');
  if (parentParts.isEmpty ||
      (parentParts.length == 1 && parentParts.first.toLowerCase() == 'users') ||
      !parentParts.every(_safePart)) {
    _deny();
  }
  // Ensure existing ancestor chain has no symlinks / junctions.
  var existingAncestor = parent;
  while (existingAncestor.length > 3 &&
      !Directory(existingAncestor).existsSync()) {
    existingAncestor = p.dirname(existingAncestor);
  }
  folderIdentity(existingAncestor);
  if (!Directory(parent).existsSync()) {
    Directory(parent).createSync(recursive: true);
  }
  folderIdentity(parent);

  final entityType = FileSystemEntity.typeSync(target, followLinks: false);
  if (entityType == FileSystemEntityType.link ||
      entityType == FileSystemEntityType.directory) {
    _deny();
  }
  final file = File(target);
  if (entityType == FileSystemEntityType.file) {
    // Reject symlinks, reparse points, and hard links on existing target file.
    _checked(target, false, (_, info, _) {
      if (append &&
          (info[8] != 0 || info[9] + encoded.length > _maxBytes * 2)) {
        throw const LocalFailure('追加后文件将超过 512 KB 上限，已拒绝写入。');
      }
      return true;
    });
  }
  file.writeAsStringSync(
    content,
    mode: append ? FileMode.append : FileMode.write,
    flush: true,
  );
  final bytes = file.lengthSync();
  return '${append ? '已追加写入' : '已写入'} $target（$bytes 字节）';
}

const _maxDocumentBytes = 16 * 1024 * 1024;

String _existingEditPath(String rawPath) {
  if (rawPath.trim().isEmpty) _deny();
  final path = resolveAgentPath(rawPath);
  if (!_safePart(p.basename(path)) || p.dirname(path).length <= 3) _deny();
  folderIdentity(p.dirname(path));
  return path;
}

Uint8List _readCheckedBytes(String path, int limit) => _checked(path, false, (
  h,
  info,
  a,
) {
  if (info[8] != 0 || info[9] > limit) {
    throw const LocalFailure('文件超过处理大小限制。');
  }
  final buf = a<Uint8>(info[9] + 1), readCount = a<Uint32>();
  if (_read(h, buf, info[9], readCount, 0) == 0 || readCount.value != info[9]) {
    _deny();
  }
  return Uint8List.fromList(buf.asTypedList(readCount.value));
});

bool _sameBytes(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

String? _replaceCheckedFile(
  String target,
  String parentIdentity,
  Uint8List original,
  Uint8List result,
  bool Function() stop,
) {
  final parent = p.dirname(target);
  if (stop()) throw const LocalFailure('已停止');
  if (folderIdentity(parent) != parentIdentity) _deny();
  final random = Random.secure();
  final nonce = List.generate(
    6,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  final temp = File(p.join(parent, 'as-$nonce.tmp'));
  final backup = File(p.join(parent, 'as-$nonce.bak'));
  temp.createSync(exclusive: true);
  try {
    temp.writeAsBytesSync(result, flush: true);
    if (stop()) throw const LocalFailure('已停止');
    if (folderIdentity(parent) != parentIdentity ||
        !_sameBytes(original, _readCheckedBytes(target, _maxDocumentBytes))) {
      throw const LocalFailure('文件在编辑期间已变化，未覆盖原文。');
    }
    if (FileSystemEntity.typeSync(backup.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      _deny();
    }
    // ReplaceFile preserves the existing file's Windows access permissions.
    final replaced = using(
      (arena) => _replaceFile(
        target.toNativeUtf16(allocator: arena),
        temp.path.toNativeUtf16(allocator: arena),
        backup.path.toNativeUtf16(allocator: arena),
        0,
        nullptr,
        nullptr,
      ),
    );
    if (replaced == 0) {
      if (backup.existsSync() &&
          folderIdentity(parent) == parentIdentity &&
          _sameBytes(
            original,
            _readCheckedBytes(backup.path, _maxDocumentBytes),
          )) {
        // Windows may move the original to the backup name before reporting failure.
        if (!File(target).existsSync() ||
            !_sameBytes(
              original,
              _readCheckedBytes(target, _maxDocumentBytes),
            )) {
          backup.renameSync(target);
        } else {
          backup.deleteSync();
        }
      }
      throw const LocalFailure('无法安全替换文件，请检查文件是否被占用以及访问权限。');
    }
    if (backup.existsSync()) {
      try {
        if (folderIdentity(parent) != parentIdentity) return backup.path;
        backup.deleteSync();
      } on FileSystemException {
        return backup.path;
      }
    }
    return null;
  } finally {
    if (temp.existsSync() && folderIdentity(parent) == parentIdentity) {
      try {
        temp.deleteSync();
      } on FileSystemException {
        // A locked temporary file must never mask the operation's result.
      }
    }
  }
}

String patchTextFile(
  String rawPath,
  String oldText,
  String newText,
  bool Function() stop,
) {
  if (oldText.isEmpty || newText.contains('\x00')) {
    throw const LocalFailure('请提供非空原文与有效替换内容。');
  }
  final path = _existingEditPath(rawPath);
  final identity = folderIdentity(p.dirname(path));
  final original = _readCheckedBytes(path, _maxBytes);
  final hasBom =
      original.length >= 3 &&
      original[0] == 0xef &&
      original[1] == 0xbb &&
      original[2] == 0xbf;
  final text = utf8.decode(hasBom ? original.sublist(3) : original);
  if (text.contains('\x00') || _private.hasMatch(text)) _deny();
  final first = text.indexOf(oldText);
  if (first < 0 || text.indexOf(oldText, first + 1) >= 0) {
    throw const LocalFailure('原文不存在或不唯一，未修改文件。');
  }
  final edited = text.replaceRange(first, first + oldText.length, newText);
  final result = Uint8List.fromList([
    if (hasBom) ...[0xef, 0xbb, 0xbf],
    ...utf8.encode(edited),
  ]);
  if (result.length > _maxBytes) throw const LocalFailure('编辑后文件超过 256 KB。');
  final backup = _replaceCheckedFile(path, identity, original, result, stop);
  return '已替换唯一匹配的文本：$path${backup == null ? '' : '（旧版备份保留于 $backup）'}';
}

/// Passes checked bytes to the isolated document worker; the worker never
/// receives local paths. Only this process may commit a successful edit.
Future<String> documentFileOperation(
  String action,
  Map<String, dynamic> args,
  bool Function() stop,
  Future<void> cancel, {
  String? helperPath,
}) async {
  final path = _existingEditPath('${args['path'] ?? ''}');
  final extension = p.extension(path).toLowerCase();
  final allowed = action == 'archive_list' || action == 'archive_read'
      ? const {'.zip'}
      : const {'.docx', '.xlsx', '.pdf', '.png', '.jpg', '.jpeg', '.webp'};
  if (!allowed.contains(extension)) {
    throw const LocalFailure('不支持此文件格式。');
  }
  final parentIdentity = folderIdentity(p.dirname(path));
  final original = _readCheckedBytes(path, _maxDocumentBytes);
  final exe =
      helperPath ??
      p.join(
        p.dirname(Platform.resolvedExecutable),
        'DocumentTools',
        'DocumentTools.exe',
      );
  if (!File(exe).existsSync()) {
    throw const LocalFailure('文档处理组件缺失，请使用完整发行包。');
  }
  if (stop()) throw const LocalFailure('已停止');
  final process = await Process.start(
    exe,
    const [],
    workingDirectory: p.dirname(exe),
    runInShell: false,
    includeParentEnvironment: false,
    environment: {
      for (final entry in Platform.environment.entries)
        if (const {
          'systemroot',
          'windir',
          'temp',
          'tmp',
        }.contains(entry.key.toLowerCase()))
          entry.key: entry.value,
    },
  );
  var done = false;
  unawaited(
    cancel.then((_) {
      if (!done) process.kill();
    }),
  );
  final output = BytesBuilder();
  var overflow = false;
  try {
    final stdout = process.stdout.forEach((chunk) {
      if (output.length + chunk.length > 24 * 1024 * 1024) {
        overflow = true;
        process.kill();
      } else {
        output.add(chunk);
      }
    });
    final stderr = process.stderr.drain<void>();
    final request = jsonEncode({
      'op': action,
      'extension': extension.substring(1),
      'input': base64Encode(original),
      'args': {...args}..remove('path'),
    });
    process.stdin.add(utf8.encode('$request\n'));
    await process.stdin.close().timeout(const Duration(seconds: 30));
    await Future.wait([stdout, stderr]).timeout(const Duration(seconds: 30));
    if (await process.exitCode != 0 || overflow || stop()) {
      throw const LocalFailure('文档操作已停止、失败或输出超限。');
    }
    final response = jsonDecode(utf8.decode(output.takeBytes())) as Map;
    if (response['error'] is String) {
      throw LocalFailure(response['error'] as String);
    }
    if (action == 'document_edit') {
      final result = base64Decode(response['bytes'] as String);
      if (result.isEmpty || result.length > _maxDocumentBytes) _deny();
      final backup = _replaceCheckedFile(
        path,
        parentIdentity,
        original,
        result,
        stop,
      );
      return '已编辑文件：$path（${result.length} 字节）${backup == null ? '' : '（旧版备份保留于 $backup）'}';
    }
    return bounded(redactSensitiveLines(response['text'] as String));
  } on TimeoutException {
    throw const LocalFailure('文档处理超时，原文件未修改。');
  } finally {
    done = true;
    process.kill();
  }
}
