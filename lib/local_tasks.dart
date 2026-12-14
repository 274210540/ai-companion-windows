part of 'store.dart';

const _localSchema = '''
CREATE TABLE IF NOT EXISTS authorized_paths(
 id INTEGER PRIMARY KEY AUTOINCREMENT,root TEXT NOT NULL COLLATE NOCASE,
 identity TEXT NOT NULL,scope TEXT NOT NULL, UNIQUE(root,scope));
CREATE TABLE IF NOT EXISTS task_sources(
 run_id INTEGER PRIMARY KEY REFERENCES tool_runs ON DELETE CASCADE,
 message_id INTEGER NOT NULL REFERENCES messages ON DELETE CASCADE,label TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS task_messages ON task_sources(message_id);
UPDATE tool_global_settings SET enabled=0;
''';

const fileTools = {
  'list_files': '列出目录',
  'read_text': '读取文本',
  'find_files': '搜索文件名',
  'search_text': '搜索文本内容',
};
const taskScopes = {'files': '只读文件', ...gitTemplates};

class LocalTask {
  LocalTask(this.resource, this.partner, this.model, this.revision)
    : _temporary = false,
      _preview = false;
  LocalTask._once(
    this.resource,
    this.partner,
    this.model,
    this.revision,
    this._preview,
  ) : _temporary = true;
  final bool _temporary, _preview;
  final Record resource;
  final int partner, model, revision;
  final stopped = Completer<void>();
  bool _used = false;
  void cancel() {
    if (!stopped.isCompleted) stopped.complete();
  }

  String get root => resource['root'] as String;
  String get scope => resource['scope'] as String;
  String get title => '${taskScopes[scope]} · ${p.basename(root)}';
  List<String> get actions =>
      scope == 'files' ? fileTools.keys.toList() : [scope];
  List<Map<String, Object>> get definitions => _toolDefinitions(actions, scope);
}

final absoluteFileTools = _toolDefinitions(
  fileTools.keys,
  'files',
  absolute: true,
);
List<Map<String, Object>> _toolDefinitions(
  Iterable<String> actions,
  String scope, {
  bool absolute = false,
}) => [
  for (final action in actions)
    {
      'type': 'function',
      'function': {
        'name': action,
        'description': fileTools[action] ?? gitTemplates[action]!,
        'parameters': {
          'type': 'object',
          'additionalProperties': false,
          'properties': {
            if (scope == 'files')
              'path': {
                'type': 'string',
                'description': absolute
                    ? '用户明确指定的 Windows 绝对路径。read_text 填文件路径，其他填目录。路径不明确时询问用户，不要猜测。'
                    : '相对于已选目录的路径，根目录用空字符串。只允许普通文本文件和子目录。',
              },
            if (action == 'search_text' || action == 'find_files')
              'query': {'type': 'string', 'description': '要查找的文字，最多 80 字符'},
          },
          'required': [
            if (scope == 'files') 'path',
            if (action == 'search_text' || action == 'find_files') 'query',
          ],
        },
      },
    },
];

extension RealTasks on ToolRuntime {
  List<Record> get resources =>
      _db.select('SELECT * FROM authorized_paths ORDER BY id');
  void authorize(String folder, String scope) {
    if (!taskScopes.containsKey(scope)) throw ArgumentError();
    final identity = folderIdentity(folder);
    if (scope != 'files' &&
        (!Directory(p.join(folder, '.git')).existsSync() ||
            gitBinary() == null)) {
      throw const LocalFailure('请选择标准 Git 仓库根目录，并确认已安装 Git for Windows。');
    }
    cancel();
    _db.execute(
      'INSERT OR REPLACE INTO authorized_paths(root,identity,scope)VALUES(?,?,?)',
      [folder, identity, scope],
    );
  }

  void revoke(int id) {
    cancel();
    _db.execute('DELETE FROM authorized_paths WHERE id=?', [id]);
  }

  LocalTask? selectTask(int partner, int id) {
    final model = _store.partner(partner)?['model_id'] as int?;
    final row = resources.where((r) => r['id'] == id).firstOrNull;
    if (row == null || model == null) return null;
    final selection = LocalTask(row, partner, model, _revision);
    return valid(selection) ? selection : null;
  }

  LocalTask selectFolderOnce(
    int partner,
    String folder, {
    bool preview = false,
    String scope = 'files',
  }) {
    final model = _store.partner(partner)?['model_id'] as int?;
    final capability = scope == 'files'
        ? Capability.files
        : Capability.commands;
    if (!taskScopes.containsKey(scope) ||
        model == null ||
        !enabledFor(partner, capability)) {
      throw const LocalFailure('当前伙伴没有此工具的使用权限。');
    }
    final task = LocalTask._once(
      Map.unmodifiable({
        'scope': scope,
        'root': folder,
        'identity': folderIdentity(folder),
        'id': '本次',
      }),
      partner,
      model,
      _revision,
      preview,
    );
    if (!valid(task)) throw const LocalFailure('当前模型不支持工具调用。');
    return task;
  }

  bool valid(LocalTask task) {
    if (_store._closed ||
        task.stopped.isCompleted ||
        task.revision != _revision ||
        !enabled ||
        _store.partner(task.partner)?['model_id'] != task.model) {
      return false;
    }
    final model = _store.model(task.model);
    if (model == null ||
        !task._preview &&
            jsonDecode(model['capabilities'] as String)['tool_calling'] ==
                false) {
      return false;
    }
    final c = task.scope == 'files' ? Capability.files : Capability.commands;
    return allowed(c) &&
        !blocked(task.partner).contains(c.name) &&
        (task._temporary ||
            resources.any(
              (r) =>
                  r['id'] == task.resource['id'] &&
                  r['scope'] == task.scope &&
                  r['root'] == task.root &&
                  r['identity'] == task.resource['identity'],
            ));
  }

  Future<String> execute(
    LocalTask task,
    int message,
    String action,
    Map<String, dynamic> args, {
    required Future<bool> Function(String target, Future<ToolResult> stop)
    approve,
    required void Function(String) report,
    bool confirmRead = false,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    if (task._used) throw const LocalFailure('本轮授权已经使用。');
    task._used = true;
    if (_store._closed ||
        _db.select(
          "SELECT 1 FROM messages m JOIN sessions s ON s.id=m.session_id WHERE m.id=? AND m.role='assistant' AND m.state='streaming' AND s.partner_id=?",
          [message, task.partner],
        ).isEmpty) {
      throw const LocalFailure('当前会话无效。');
    }
    final file = task.scope == 'files';
    final name = fileTools[action] ?? gitTemplates[action] ?? '未知操作';
    _db.execute(
      "INSERT INTO tool_runs(partner_id,action,decision,reason,started) VALUES(?,?,'检查中',?,?)",
      [task.partner, name, '授权目录 #${task.resource['id']}', _store._now],
    );
    final id = _db.lastInsertRowId;
    final stop = Completer<ToolResult>();
    final deadline = DateTime.now().add(timeout);
    final timer = Timer(timeout, () {
      if (!stop.isCompleted) stop.complete(ToolResult.expired);
    });
    _active[id] = stop;
    unawaited(
      task.stopped.future.then((_) {
        if (!stop.isCompleted) stop.complete(ToolResult.cancelled);
      }),
    );
    var result = ToolResult.denied;
    var basis = '范围或参数不允许';
    void check() {
      if (stop.isCompleted ||
          !valid(task) ||
          !DateTime.now().isBefore(deadline)) {
        throw const LocalFailure('操作已取消、超时或被撤权。');
      }
    }

    try {
      check();
      final search = action == 'search_text' || action == 'find_files';
      if (!task.actions.contains(action) ||
          args.length != (file ? (search ? 2 : 1) : 0) ||
          file && args['path'] is! String ||
          search && args['query'] is! String) {
        throw const LocalFailure('工具参数无效。');
      }
      final relative = file
          ? relativeName(args['path'] as String, file: action == 'read_text')
          : '';
      final query = search ? (args['query'] as String).trim() : '';
      if (search &&
          (query.isEmpty ||
              query.length > 80 ||
              credentialText.hasMatch(query) ||
              RegExp(r'[\x00-\x1f]').hasMatch(query))) {
        throw const LocalFailure('搜索条件无效。');
      }
      final target =
          '$name · ${task.root}${relative.isEmpty ? "" : "/$relative"}';
      _db.execute('INSERT INTO task_sources VALUES(?,?,?)', [
        id,
        message,
        target,
      ]);
      final ask =
          confirmRead ||
          mode(task.partner) == PermissionMode.ask ||
          !file &&
              (!task._preview || mode(task.partner) != PermissionMode.full);
      if (ask) {
        report('等待批准 · $target');
        _db.execute("INSERT INTO action_approvals VALUES(?,?,'等待批准')", [
          id,
          deadline.millisecondsSinceEpoch,
        ]);
        basis = '未获批准';
        final ok = await Future.any([
          approve('$target${search ? "\n查找 · $query" : ""}', stop.future),
          stop.future.then((_) => false),
        ]);
        check();
        if (!ok) throw const LocalFailure('本次请求已拒绝。');
        _db.execute("UPDATE action_approvals SET status='已批准' WHERE run_id=?", [
          id,
        ]);
      }
      check();
      basis = ask ? '单次批准' : mode(task.partner).title;
      result = ToolResult.failed;
      _db.execute("UPDATE tool_runs SET decision='运行中' WHERE id=?", [id]);
      report('运行中 · $target');
      final key = task.resource['identity'] as String;
      final limit = Timer(const Duration(seconds: 12), () {
        if (!stop.isCompleted) stop.complete(ToolResult.expired);
      });
      try {
        check();
        final output = await Future.any([
          file
              ? fileQuery(
                  task.root,
                  key,
                  action,
                  relative,
                  query,
                  () => stop.isCompleted,
                )
              : gitQuery(task.root, key, action, stop.future.then((_) {})),
          stop.future.then<String>((_) => throw const LocalFailure('已停止或超时。')),
        ]);
        check();
        result = ToolResult.completed;
        report('正在整理结果 · $target');
        return output;
      } finally {
        limit.cancel();
      }
    } on LocalFailure {
      rethrow;
    } catch (_) {
      throw const LocalFailure('操作未完成，请检查路径、编码或权限。');
    } finally {
      timer.cancel();
      _active.remove(id);
      if (stop.isCompleted) result = await stop.future;
      if (!_store._closed) {
        _db.execute(
          "UPDATE action_approvals SET status=? WHERE run_id=? AND status='等待批准'",
          [result.title, id],
        );
        _db.execute(
          'UPDATE tool_runs SET decision=?,reason=?,finished=? WHERE id=?',
          [
            result.title,
            '目录 #${task.resource['id']} · $basis',
            _store._now,
            id,
          ],
        );
        final cfg = _store.contactOptions;
        if (cfg['enabled'] == 1 &&
            cfg['task'] == 1 &&
            !_store.silenced(task.partner) &&
            (result == ToolResult.completed || result == ToolResult.failed)) {
          final session = _db.select(
            'SELECT session_id FROM messages WHERE id=?',
            [message],
          ).firstOrNull;
          if (session != null) {
            _store.schedule(
              task.partner,
              session['session_id'] as int,
              'task',
              '$name · ${result.title}',
              DateTime.now(),
              origin: '电脑任务 #$id',
            );
          }
        }
      }
    }
  }
}
