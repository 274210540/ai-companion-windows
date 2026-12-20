part of 'store.dart';

const _toolSchema = '''
CREATE TABLE tool_global_settings(id INTEGER PRIMARY KEY CHECK(id=1), enabled INTEGER NOT NULL);
INSERT INTO tool_global_settings VALUES(1,0);
CREATE TABLE tool_permissions(capability TEXT PRIMARY KEY,enabled INTEGER NOT NULL, demo_scope INTEGER NOT NULL DEFAULT 0);
CREATE TABLE partner_permissions(partner_id INTEGER PRIMARY KEY REFERENCES partners ON DELETE CASCADE,
  mode TEXT NOT NULL,blocked TEXT NOT NULL);
CREATE TABLE tool_runs(id INTEGER PRIMARY KEY AUTOINCREMENT,partner_id INTEGER REFERENCES partners ON DELETE CASCADE,
 action TEXT NOT NULL,decision TEXT NOT NULL,reason TEXT NOT NULL,started INTEGER NOT NULL,finished INTEGER);
CREATE TABLE action_approvals(run_id INTEGER PRIMARY KEY REFERENCES tool_runs ON DELETE CASCADE,
  expires INTEGER NOT NULL,status TEXT NOT NULL);
''';

enum Capability {
  files('文件访问', '聊天中指定路径即可读取或搜索'),
  commands('命令行', '自动识别 Git 与 PowerShell 任务，执行前核对原文'),
  screen('屏幕读取', '仅用户主动分享'),
  desktop('电脑操作', '按需选择正在运行的窗口'),
  browser('浏览器', '独立受控浏览器'),
  mic('麦克风', '仅用户按住录音');

  const Capability(this.title, this.detail);
  final String title, detail;
}

enum PermissionMode {
  ask('请求批准', '每次调用本地文件或命令行工具前都需要你确认批准'),
  review('自动审查', '自动处理本机只读查询，写入文件、Git 与命令行执行前会先询问。'),
  full('完整权限', '免确认直接执行所有已开启能力（含文件写入与 PowerShell）并全程记入审计；注意 PowerShell 按当前 Windows 用户权限运行，无文件系统沙箱。');

  const PermissionMode(this.title, this.description);
  final String title, description;
}

// The registry is deliberately restricted to immutable in-memory examples in Phase 3.
enum DemoTool {
  read('查看示例目录', Capability.files, 0),
  open('打开示例窗口', Capability.desktop, 1),
  edit('修改示例内容', Capability.files, 2),
  delete('删除示例内容', Capability.files, 3),
  forbidden('访问凭据（禁止）', Capability.files, 4),
  status('查看构建状态', Capability.commands, 0),
  screenshot('分享示例画面', Capability.screen, 0),
  browse('浏览示例页面', Capability.browser, 1),
  record('按住录音示例', Capability.mic, 0);

  const DemoTool(this.title, this.capability, this.risk);
  final String title;
  final Capability capability;
  final int risk;
}

enum ToolResult {
  denied('已拒绝'),
  cancelled('已取消'),
  expired('已超时'),
  completed('已完成'),
  failed('失败');

  const ToolResult(this.title);
  final String title;
}

class Approval {
  const Approval(this.run, this.partner, this.action, this.expires);
  final int run, partner;
  final DemoTool action;
  final DateTime expires;
}

class ToolRuntime {
  ToolRuntime(this._store);
  final Store _store;
  Database get _db => _store._db;
  final _samples = <int, String>{};
  String sample(int partner) => _samples[partner] ?? '示例笔记 · 今天看到了流星';
  final _active = <int, Completer<ToolResult>>{};
  bool get enabled =>
      _db
          .select('SELECT enabled FROM tool_global_settings')
          .single['enabled'] ==
      1;
  bool allowed(Capability c) =>
      _db.select('SELECT enabled FROM tool_permissions WHERE capability=?', [
        c.name,
      ]).firstOrNull?['enabled'] ==
      1;
  bool scoped(Capability c) =>
      _db.select('SELECT demo_scope FROM tool_permissions WHERE capability=?', [
        c.name,
      ]).firstOrNull?['demo_scope'] ==
      1;
  Record? _policy(int partner) => _db.select(
    'SELECT * FROM partner_permissions WHERE partner_id=?',
    [partner],
  ).firstOrNull;
  PermissionMode mode(int partner) {
    final policy = _policy(partner);
    if (policy == null) return PermissionMode.full;
    return PermissionMode.values
            .where((e) => e.name == policy['mode'])
            .firstOrNull ??
        PermissionMode.ask;
  }

  Set<String> blocked(int partner) => Set<String>.from(
    jsonDecode(_policy(partner)?['blocked'] as String? ?? '[]') as List,
  );
  bool isChatOnly(int partner) {
    final current = blocked(partner);
    return Capability.values.every((c) => current.contains(c.name));
  }
  List<Record> runs({int? partner}) => _db.select(
    'SELECT r.*,p.name FROM tool_runs r JOIN partners p ON p.id=r.partner_id WHERE (? IS NULL OR r.partner_id=?) ORDER BY r.id DESC LIMIT 50',
    [partner, partner],
  );

  final _devices = <DeviceSession>{};
  final _cancelListeners = <void Function()>{};
  int _revision = 0;
  int get revision => _revision;

  void addCancelListener(void Function() listener) {
    _cancelListeners.add(listener);
  }

  void removeCancelListener(void Function() listener) {
    _cancelListeners.remove(listener);
  }

  void cancel() {
    _revision++;
    for (final device in _devices.toList()) {
      device.stop();
    }
    for (final task in _active.values) {
      if (!task.isCompleted) task.complete(ToolResult.cancelled);
    }
    for (final listener in _cancelListeners.toList()) {
      try {
        listener();
      } catch (_) {}
    }
  }

  void setEnabled(bool value) {
    cancel();
    _db.execute('UPDATE tool_global_settings SET enabled=?', [value ? 1 : 0]);
  }

  /// Ensures core agent capabilities ([Capability.files], [Capability.commands])
  /// have default rows ONLY when neither capability has ever been configured in
  /// `tool_permissions`. Never overrides an explicit user disable (`enabled=0`).
  void ensureDefaultCapabilitiesEnabled() {
    final existingCount =
        _db.select(
          "SELECT COUNT(*) AS c FROM tool_permissions WHERE capability IN ('files','commands')",
        ).single['c'] as int;
    if (existingCount > 0) return;
    _store._transaction(() {
      _db.execute(
        'INSERT OR IGNORE INTO tool_permissions(capability,enabled,demo_scope) VALUES(?,1,1)',
        [Capability.files.name],
      );
      _db.execute(
        'INSERT OR IGNORE INTO tool_permissions(capability,enabled,demo_scope) VALUES(?,1,1)',
        [Capability.commands.name],
      );
    });
  }

  int beginAgentRun(
    int partnerId,
    String action,
    String reason, {
    int? messageId,
    String? sourceLabel,
  }) {
    _db.execute(
      "INSERT INTO tool_runs(partner_id,action,decision,reason,started) VALUES(?,?,'运行中',?,?)",
      [partnerId, action, reason, _store._now],
    );
    final runId = _db.lastInsertRowId;
    if (messageId != null) {
      _db.execute(
        'INSERT OR REPLACE INTO task_sources(run_id,message_id,label) VALUES(?,?,?)',
        [runId, messageId, sourceLabel ?? action],
      );
    }
    return runId;
  }

  void recordAgentApproval(int runId, DateTime expires) {
    if (_store._closed) return;
    _db.execute(
      "INSERT OR REPLACE INTO action_approvals(run_id,expires,status) VALUES(?,?,'等待批准')",
      [runId, expires.millisecondsSinceEpoch],
    );
  }

  void updateAgentApproval(int runId, String status) {
    if (_store._closed) return;
    _db.execute(
      'UPDATE action_approvals SET status=? WHERE run_id=?',
      [status, runId],
    );
  }

  void finishAgentRun(int runId, ToolResult status, String reason) {
    if (_store._closed) return;
    _db.execute(
      'UPDATE tool_runs SET decision=?,reason=?,finished=? WHERE id=?',
      [status.title, reason, _store._now, runId],
    );
    _db.execute(
      "UPDATE action_approvals SET status=? WHERE run_id=? AND status='等待批准'",
      [status.title, runId],
    );
  }

  void enableAll() {
    cancel();
    _store._transaction(() {
      _db.execute('UPDATE tool_global_settings SET enabled=1');
      _db.execute('UPDATE tool_permissions SET enabled=1');
    });
  }

  void configure(
    Capability capability, {
    required bool on,
    required bool demoScope,
  }) {
    cancel();
    _db.execute('INSERT OR REPLACE INTO tool_permissions VALUES(?,?,?)', [
      capability.name,
      on ? 1 : 0,
      demoScope ? 1 : 0,
    ]);
  }

  void setPartner(int id, PermissionMode mode, Set<String> blocked) {
    cancel();
    _db.execute('INSERT OR REPLACE INTO partner_permissions VALUES(?,?,?)', [
      id,
      mode.name,
      jsonEncode(blocked.toList()),
    ]);
  }

  Future<ToolResult> simulate({
    required int partner,
    required String tool,
    required String target,
    required Future<bool> Function(Approval, Future<ToolResult>) approve,
    bool userStarted = false,
    bool taskGranted = false,
    bool modelSupportsTools = true,
    Duration timeout = const Duration(seconds: 60),
    Duration latency = const Duration(milliseconds: 500),
  }) async {
    if (_store.partner(partner) == null) return ToolResult.denied;
    final action = DemoTool.values.where((e) => e.name == tool).firstOrNull;
    final started = DateTime.now();
    final deadline = started.add(timeout);
    _db.execute(
      "INSERT INTO tool_runs(partner_id,action,decision,reason,started) VALUES(?,?,'检查中','模拟',?)",
      [partner, action?.title ?? '未知工具', started.millisecondsSinceEpoch],
    );
    final run = _db.lastInsertRowId;
    final stop = Completer<ToolResult>();
    _active[run] = stop;
    final timer = Timer(timeout, () {
      if (!stop.isCompleted) stop.complete(ToolResult.expired);
    });
    ToolResult finish(ToolResult status, String reason) {
      if (!_store._closed) {
        _db.execute(
          'UPDATE tool_runs SET decision=?,reason=?,finished=? WHERE id=?',
          [status.title, reason, _store._now, run],
        );
        _db.execute(
          "UPDATE action_approvals SET status=? WHERE run_id=? AND status='等待批准'",
          [status.title, run],
        );
      }
      return status;
    }

    String? deny() {
      if (action == null || target != 'sample' || action.risk >= 4) {
        return '未知工具、目标越界或禁止操作';
      }
      if (!modelSupportsTools) return '模型能力未验证';
      if (!enabled || !allowed(action.capability)) return '系统未开启该能力';
      if (_store.partner(partner) == null ||
          blocked(partner).contains(action.capability.name)) {
        return '伙伴未授权';
      }
      if (!scoped(action.capability)) return '未授权示例资源';
      if ((action.capability == Capability.screen ||
              action.capability == Capability.mic) &&
          !userStarted) {
        return '须用户主动启动';
      }
      return null;
    }

    try {
      final rejection = deny();
      if (rejection != null) return finish(ToolResult.denied, rejection);
      final modeNow = mode(partner);
      final ask =
          action!.risk >= 2 ||
          modeNow == PermissionMode.ask ||
          (modeNow == PermissionMode.review &&
              action.risk == 1 &&
              !taskGranted);
      if (ask) {
        _db.execute("INSERT INTO action_approvals VALUES(?,?,'等待批准')", [
          run,
          deadline.millisecondsSinceEpoch,
        ]);
        final result = await Future.any<Object>([
          approve(Approval(run, partner, action, deadline), stop.future),
          stop.future,
        ]);
        if (result is ToolResult) return finish(result, '批准失效');
        if (result != true) return finish(ToolResult.denied, '用户拒绝');
        if (stop.isCompleted || _store._closed) {
          return finish(ToolResult.cancelled, '授权变更');
        }
        _db.execute("UPDATE action_approvals SET status='已批准' WHERE run_id=?", [
          run,
        ]);
      }
      if (stop.isCompleted || _store._closed) {
        return finish(await stop.future, '已停止');
      }
      if (deny() != null) return finish(ToolResult.denied, '复核未通过');
      if (!DateTime.now().isBefore(deadline)) {
        return finish(ToolResult.expired, '超时');
      }
      _db.execute("UPDATE tool_runs SET decision='模拟运行中' WHERE id=?", [run]);
      final result = await Future.any([
        Future<ToolResult>.delayed(latency, () => ToolResult.completed),
        stop.future,
      ]);
      if (stop.isCompleted) return finish(await stop.future, '任务已停止');
      if (deny() != null) return finish(ToolResult.denied, '权限已失效');
      if (!DateTime.now().isBefore(deadline)) {
        return finish(ToolResult.expired, '超时');
      }
      if (action == DemoTool.edit) _samples[partner] = '示例笔记 · 已修改';
      if (action == DemoTool.delete) _samples[partner] = '示例目录为空';
      return finish(
        result,
        ask ? '单次批准' : '${modeNow.title} · P${action.risk}',
      );
    } catch (_) {
      return finish(ToolResult.failed, '审批或模拟执行失败');
    } finally {
      timer.cancel();
      _active.remove(run);
    }
  }
}
