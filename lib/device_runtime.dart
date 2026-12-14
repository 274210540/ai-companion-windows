part of 'store.dart';

const _deviceSchema = """
CREATE TABLE IF NOT EXISTS device_scopes(
 id INTEGER PRIMARY KEY AUTOINCREMENT, capability TEXT NOT NULL, target TEXT NOT NULL COLLATE NOCASE,
 fingerprint TEXT NOT NULL DEFAULT '', UNIQUE(capability,target));
UPDATE tool_permissions SET enabled=0 WHERE capability IN ('screen','desktop','browser','mic');
""";
const deviceLabels = {
  'windows': '选择窗口',
  'inspect': '读取控件结构',
  'capture': '截取窗口并识别文字',
  'launch': '打开应用',
  'focus': '切换窗口',
  'click': '点击',
  'select': '选择',
  'expand': '展开菜单',
  'up': '向上滚动',
  'down': '向下滚动',
  'copy': '复制文字',
  'fill': '替换文本框内容',
  'open': '打开网站',
  'page': '读取页面',
  'back': '上一页',
  'forward': '下一页',
  'reload': '刷新页面',
  'voice': '本地语音识别',
  'share': '发送本轮资料',
};
typedef DeviceApproval = Future<bool> Function(
  String,
  String,
  Future<ToolResult>,
);

extension DeviceAccess on ToolRuntime {
  List<Record> scopes(Capability capability) => _db.select(
    'SELECT * FROM device_scopes WHERE capability=? ORDER BY id',
    [capability.name],
  );
  void setScope(
    Capability capability,
    String target,
    bool granted, {
    String fingerprint = '',
  }) {
    if (target.isEmpty || target.length > 1024) {
      throw const DeviceFailure('授权目标无效。');
    }
    cancel();
    if (granted) {
      _db.execute(
        'INSERT OR REPLACE INTO device_scopes(capability,target,fingerprint) VALUES(?,?,?)',
        [capability.name, target, fingerprint],
      );
    } else {
      _db.execute('DELETE FROM device_scopes WHERE capability=? AND target=?', [
        capability.name,
        target,
      ]);
    }
  }

  bool enabledFor(int id, Capability c) =>
      !_store._closed &&
      enabled &&
      allowed(c) &&
      _store.partner(id) != null &&
      !blocked(id).contains(c.name);
  DeviceSession device(
    int id,
    Capability capability,
    DeviceApproval approve, {
    DeviceHost Function()? host,
  }) {
    if (!enabledFor(id, capability)) {
      throw const DeviceFailure('能力未授权，请检查系统和伙伴权限。');
    }
    final task = DeviceSession._(
      this,
      id,
      capability,
      approve,
      host ?? DeviceHost.new,
    );
    _devices.add(task);
    return task;
  }
}

class DeviceSession {
  DeviceSession._(
    this.runtime,
    this.partner,
    this.capability,
    this.approve,
    this.factory,
  );
  final ToolRuntime runtime;
  final int partner;
  final Capability capability;
  final DeviceApproval approve;
  final DeviceHost Function() factory;
  final _stop = Completer<ToolResult>();
  final _children = <DeviceHost>{};
  final _timers = <Timer>{};
  Future<ToolResult> get stopped => _stop.future;
  bool get valid =>
      !_stop.isCompleted && runtime.enabledFor(partner, capability);
  bool get rawAllowed =>
      valid &&
      capability == Capability.screen &&
      runtime.scopes(capability).any((r) => r['target'] == 'image');
  Record? scope(String target) => runtime
      .scopes(capability)
      .where((r) => r['target'] == target)
      .firstOrNull;
  Map<String, dynamic>? _window;
  List<Map<String, dynamic>> _nodes = [];
  List<Map<String, dynamic>> get nodes => List.unmodifiable(_nodes);
  String? get title => _window?['title'] as String?;
  bool _busy = false;
  bool _shared = false;
  void stop() {
    if (_stop.isCompleted) return;
    _stop.complete(ToolResult.cancelled);
    runtime._devices.remove(this);
    for (final child in _children) {
      child.close();
    }
    for (final t in _timers) {
      t.cancel();
    }
    _children.clear();
    _timers.clear();
    _nodes = [];
    _window = null;
  }

  void _check() {
    if (!valid) throw const DeviceFailure('任务已停止或授权已撤销。');
  }

  Future<Map<String, dynamic>> _one(Map<String, dynamic> request) async {
    _check();
    final child = factory();
    _children.add(child);
    try {
      return await child.request(request);
    } finally {
      _children.remove(child);
      child.close();
    }
  }

  Future<T> _run<T>(
    String action,
    String target,
    int risk,
    Future<T> Function() work, {
    bool direct = true,
    bool force = false,
  }) async {
    _check();
    if (_busy || !deviceLabels.containsKey(action) || risk >= 4) {
      throw const DeviceFailure('操作无效或已有任务在运行。');
    }
    _busy = true;
    final db = runtime._db;
    final mode = runtime.mode(partner);
    final ask =
        force ||
        risk >= 2 ||
        mode == PermissionMode.ask ||
        risk == 1 && mode == PermissionMode.review && !direct;
    final label = deviceLabels[action]!;
    db.execute(
      "INSERT INTO tool_runs(partner_id,action,decision,reason,started) VALUES(?,?,'检查中',?,?)",
      [partner, label, capability.title, runtime._store._now],
    );
    final id = db.lastInsertRowId;
    var status = ToolResult.denied;
    final signal = Completer<ToolResult>();
    final timer = Timer(const Duration(seconds: 60), () {
      if (!signal.isCompleted) signal.complete(ToolResult.expired);
    });
    _timers.add(timer);
    unawaited(
      stopped.then((s) {
        if (!signal.isCompleted) signal.complete(s);
      }),
    );
    try {
      if (ask) {
        final expires = DateTime.now().add(const Duration(seconds: 60));
        db.execute("INSERT INTO action_approvals VALUES(?,?,'等待批准')", [
          id,
          expires.millisecondsSinceEpoch,
        ]);
        final ok = await Future.any([
          approve('$label · P$risk\n$target', switch (action) {
            'fill' => '替换目标框原文。请先保留原值，部分应用可用 Ctrl+Z 撤销。',
            'copy' => '覆盖系统剪贴板。',
            'launch' => '打开指定程序，不传递参数。',
            'click' ||
            'select' ||
            'expand' => '可能触发提交、发送、支付或删除。请确认真实目标，操作可能无法撤销。',
            'capture' => '仅本次截图，在本机预览和识别，不自动发送。',
            'share' => '所选资料将发送给当前模型，可能包含隐私并产生额外费用。',
            _ => '仅限本次选择，不会授予持续控制。',
          }, signal.future),
          signal.future.then((_) => false),
        ]);
        _check();
        if (signal.isCompleted || DateTime.now().isAfter(expires)) {
          status = ToolResult.expired;
          throw const DeviceFailure('批准已过期。');
        }
        if (!ok) throw const DeviceFailure('已拒绝本次操作。');
        db.execute("UPDATE action_approvals SET status='已批准' WHERE run_id=?", [
          id,
        ]);
      }
      timer.cancel();
      _check();
      status = ToolResult.failed;
      db.execute("UPDATE tool_runs SET decision='运行中' WHERE id=?", [id]);
      final result = await work();
      _check();
      status = ToolResult.completed;
      return result;
    } finally {
      _busy = false;
      timer.cancel();
      _timers.remove(timer);
      if (!signal.isCompleted) signal.complete(status);
      if (_stop.isCompleted) status = ToolResult.cancelled;
      if (!runtime._store._closed) {
        db.execute(
          "UPDATE action_approvals SET status=? WHERE run_id=? AND status='等待批准'",
          [status.title, id],
        );
        db.execute(
          'UPDATE tool_runs SET decision=?,reason=?,finished=? WHERE id=?',
          [
            status.title,
            '${capability.title} · ${ask ? "单次授权" : mode.title}',
            runtime._store._now,
            id,
          ],
        );
      }
    }
  }

  Future<List<Map<String, dynamic>>> windows() async {
    _check();
    if (![Capability.screen, Capability.desktop].contains(capability)) {
      throw const DeviceFailure('未授权窗口。');
    }
    final data = await _run(
      'windows',
      '仅列出本机可用窗口标题',
      0,
      () => _one({'op': 'windows'}),
    );
    _check();
    return (data['windows'] as List)
        .cast<Map<String, dynamic>>()
        .where(
          (w) => capability == Capability.screen || scope(w['file']) != null,
        )
        .toList();
  }

  Future<Map<String, dynamic>> select(Map<String, dynamic> window) async {
    _check();
    final screen = capability == Capability.screen;
    final grant = screen ? null : scope(window['file']);
    if (!screen && (capability != Capability.desktop || grant == null)) {
      throw const DeviceFailure('此应用未授权。');
    }
    final args = Map<String, dynamic>.unmodifiable({
      ...window,
      if (!screen) 'hash': grant!['fingerprint'],
    });
    final op = screen ? 'capture' : 'inspect';
    _window = null;
    _nodes = [];
    final data = await _run(
      op,
      args['title'],
      0,
      () => _one({...args, 'op': op}),
    );
    _window = args;
    if (!screen) _setNodes(data);
    return data;
  }

  void _setNodes(Map<String, dynamic> data) {
    _nodes = (data['nodes'] as List)
        .cast<Map<String, dynamic>>()
        .map((n) => Map<String, dynamic>.unmodifiable(n))
        .toList();
  }

  Future<void> launch(String path) async {
    _check();
    final grant = scope(path);
    if (capability != Capability.desktop || grant == null) {
      throw const DeviceFailure('应用未授权。');
    }
    await _run(
      'launch',
      path,
      1,
      () => _one({'op': 'launch', 'file': path, 'hash': grant['fingerprint']}),
      force: true,
    );
  }

  Future<void> act(
    String action,
    int index,
    String value, {
    bool direct = true,
  }) async {
    _check();
    if (_window == null ||
        capability != Capability.desktop && capability != Capability.browser) {
      throw const DeviceFailure('未选择目标。');
    }
    final node = index >= 0 && index < _nodes.length ? _nodes[index] : null;
    final focus = action == 'focus' && capability == Capability.desktop;
    if (!focus &&
        (node == null || !(node['actions'] as List).contains(action))) {
      throw const DeviceFailure('控件不可用，请刷新。');
    }
    if (action == 'fill' &&
        (value.trim().isEmpty ||
            value.length > 500 ||
            credentialText.hasMatch(value) ||
            RegExp(r'[\x00-\x1f]|\d{4,}|支付|转账|授权|付款|信用卡').hasMatch(value))) {
      throw const DeviceFailure('禁止填写凭据、验证码、付款信息或多行指令。');
    }
    final risk = switch (action) {
      'up' || 'down' || 'focus' => 1,
      'fill' || 'copy' => 2,
      'click' || 'select' || 'expand' => 3,
      _ => 4,
    };
    final target =
        '$title\n${node?["type"] ?? ""} · ${node?["name"] ?? ""}${action == "fill" ? "\n替换为 · $value" : ""}';
    final args = {
      ..._window!,
      if (node != null) ...{
        'id': node['id'],
        'type': node['type'],
        'name': node['name'],
      },
      'action': action,
      if (action == 'fill') 'value': value,
    };
    await _run(action, target, risk, () async {
      await _one({...args, 'op': 'uia'});
      _nodes = [];
    }, direct: direct);
  }

  Future<void> allowShare(String destination, {bool image = false}) async {
    _check();
    if (_shared || _window == null || image && !rawAllowed) {
      throw const DeviceFailure('无法分享当前内容。');
    }
    await _run(
      'share',
      '$title\n${image ? "含截图" : "仅文字"} · $destination',
      3,
      () async {
        _shared = true;
      },
    );
  }
}
