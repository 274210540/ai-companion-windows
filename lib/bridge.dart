import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

class DeviceFailure implements Exception {
  const DeviceFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

// Each task has a private child process. No network listener or shell.
class DeviceHost {
  Process? _process;
  StreamIterator<String>? _lines;
  bool _closed = false;
  bool _busy = false;
  Future<Map<String, dynamic>> request(
    Map<String, dynamic> input, {
    int seconds = 14,
  }) async {
    if (_closed || _busy) throw const DeviceFailure('任务已停止或仍在处理中。');
    _busy = true;
    try {
      return await _request(input).timeout(Duration(seconds: seconds));
    } on TimeoutException {
      close();
      throw const DeviceFailure('Windows 操作超时，已中止。');
    } on DeviceFailure {
      rethrow;
    } catch (_) {
      close();
      throw const DeviceFailure('无法连接桌面组件，请检查完整安装目录。');
    } finally {
      _busy = false;
    }
  }

  Future<Map<String, dynamic>> _request(Map<String, dynamic> input) async {
    if (_process == null) {
      final folder = p.dirname(Platform.resolvedExecutable);
      final exe = p.join(folder, 'CompanionBridge.exe');
      final proc = await Process.start(
        exe,
        const [],
        workingDirectory: folder,
        runInShell: false,
        // Only the user's independent console needs their complete toolchain environment.
        includeParentEnvironment: input['op'] == 'terminal',
        environment: {
          for (final e in Platform.environment.entries)
            if (input['op'] == 'powershell' &&
                    const [
                      'path',
                      'pathext',
                      'psmodulepath',
                      'systemdrive',
                      'comspec',
                      'os',
                      'processor_architecture',
                    ].contains(e.key.toLowerCase()) ||
                const [
                  'systemroot',
                  'windir',
                  'temp',
                  'tmp',
                  'localappdata',
                  'appdata',
                  'userprofile',
                  'programfiles',
                  'programfiles(x86)',
                  'programdata',
                  'commonprogramfiles',
                  'commonprogramfiles(x86)',
                  'username',
                  'userdomain',
                  'homedrive',
                  'homepath',
                ].contains(e.key.toLowerCase()))
              e.key: e.value,
        },
      );
      if (_closed) {
        proc.kill();
        throw const DeviceFailure('已停止。');
      }
      _process = proc;
      unawaited(proc.stderr.drain<void>());
      _lines = StreamIterator(
        proc.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );
    }
    _process!.stdin.add(utf8.encode('${jsonEncode(input)}\n'));
    await _process!.stdin.flush();
    if (!await _lines!.moveNext()) throw const DeviceFailure('任务窗口已关闭或组件不可用。');
    final data = jsonDecode(_lines!.current) as Map<String, dynamic>;
    if (data['error'] case final String error) throw DeviceFailure(error);
    if (_closed) throw const DeviceFailure('已停止。');
    return data;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    final child = _process;
    _process = null;
    if (child != null) {
      child.kill();
      unawaited(child.stdin.close().then<void>((_) {}, onError: (_) {}));
    }
    unawaited(_lines?.cancel());
  }
}
