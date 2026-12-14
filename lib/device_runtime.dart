part of 'store.dart';

const _deviceSchema = """
CREATE TABLE IF NOT EXISTS device_scopes(
 id INTEGER PRIMARY KEY AUTOINCREMENT, capability TEXT NOT NULL, target TEXT NOT NULL COLLATE NOCASE,
 fingerprint TEXT NOT NULL DEFAULT '', UNIQUE(capability,target));
UPDATE tool_permissions SET enabled=0 WHERE capability IN ('screen','desktop','browser','mic');
""";
const deviceLabels = {
  'terminal': '打开独立 PowerShell',
  'powershell': '执行伙伴提出的 PowerShell 命令',
  'result': '分享命令结果',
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

String siteOrigin(String address) {
  final uri = Uri.tryParse(address.trim());
  if (uri == null ||
      uri.scheme != 'https' ||
      !uri.hasAuthority ||
      uri.userInfo.isNotEmpty ||
      uri.authority.contains('@') ||
      uri.port != 443 ||
      address.length > 2048 ||
      address.contains('\\') ||
      RegExp(r'[\s\x00-\x1f]').hasMatch(address) ||
      !RegExp(r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$')
          .hasMatch(uri.host) ||
      [
        '.local',
        '.localhost',
        '.internal',
        '.lan',
        '.home',
      ].any(uri.host.endsWith)) {
    throw const DeviceFailure('请输入完整的 HTTPS 网站地址，不支持本机、IP、非标准端口或账号信息。');
  }
  return uri.origin;
}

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
    if (granted &&
        capability == Capability.browser &&
        siteOrigin(target) != target) {
      throw const DeviceFailure('网站授权必须使用标准来源。');
    }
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
            'powershell' =>
              '命令以当前用户权限运行，起始目录不是沙箱。命令可能修改文件、访问其他目录或联网。仅在理解完整命令时允许。',
            'result' => '命令已运行。请核对以下内容再发给模型。拒绝分享不会撤销已执行的操作。',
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
        if (!ok) {
          throw DeviceFailure(action == 'result' ? '命令已运行，未分享输出。' : '已拒绝本次操作。');
        }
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
      status =
          action == 'powershell' && result is Map && result['exitCode'] != 0
          ? ToolResult.failed
          : ToolResult.completed;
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

  Future<List<Map<String, dynamic>>> windows({
    bool includeTemporary = false,
  }) async {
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
          (w) =>
              includeTemporary ||
              capability == Capability.screen ||
              scope(w['file']) != null,
        )
        .toList();
  }

  Future<Map<String, dynamic>> select(
    Map<String, dynamic> window, {
    bool once = false,
  }) async {
    _check();
    final screen = capability == Capability.screen;
    final grant = screen ? null : scope(window['file']);
    if (!screen &&
        (capability != Capability.desktop || grant == null && !once)) {
      throw const DeviceFailure('此应用未授权。');
    }
    final args = Map<String, dynamic>.of(window);
    final op = screen ? 'capture' : 'inspect';
    _window = null;
    _nodes = [];
    final data = await _run(
      op,
      screen ? args['title'] : '${args["title"]}\n${args["file"]}',
      0,
      () async {
        if (!screen) {
          args['hash'] =
              grant?['fingerprint'] ??
              (await _one({...args, 'op': 'grant'}))['hash'];
        }
        return _one({...args, 'op': op});
      },
      force:
          !screen &&
          grant == null &&
          runtime.mode(partner) != PermissionMode.full,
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

  bool _commandUsed = false;

  void _checkTerminal(String directory) {
    _check();
    if (capability != Capability.commands ||
        !RegExp(r'^[a-zA-Z]:\\').hasMatch(directory) ||
        !Directory(directory).existsSync() ||
        _hiddenCode.hasMatch(directory)) {
      throw const DeviceFailure('请检查命令行权限与起始目录。');
    }
  }

  static final _hiddenCode = RegExp(
    r'[\x00-\x08\x0b-\x1f\x7f-\x9f\u200b-\u200f\u2028-\u202e\u2066-\u2069\ufeff]',
  );

  Future<void> terminal(String directory) async {
    _checkTerminal(directory);
    await _run(
      'terminal',
      directory,
      1,
      () => _one({'op': 'terminal', 'directory': directory}),
    );
  }

  Future<String> command(
    String directory,
    String script,
    String destination,
  ) async {
    _checkTerminal(directory);
    final command = script.replaceAll('\r\n', '\n');
    if (_commandUsed ||
        command.trim().isEmpty ||
        command.length > 8192 ||
        _hiddenCode.hasMatch(command)) {
      throw const DeviceFailure('命令无效、含有隐藏字符或本轮已使用。');
    }
    _commandUsed = true;
    final result = await _run(
      'powershell',
      '起始目录 · $directory\n\n$command',
      3,
      () async {
        _checkTerminal(directory);
        final host = factory();
        _children.add(host);
        try {
          return await host.request({
            'op': 'powershell',
            'directory': directory,
            'command': command,
          }, seconds: 600);
        } finally {
          _children.remove(host);
          host.close();
        }
      },
      direct: false,
    );
    final output = [
      result['output'] as String,
      result['errorText'] as String,
    ].join('\n').trim();
    final filtered = const LineSplitter()
        .convert(output)
        .map(
          (line) => credentialText.hasMatch(line)
              ? '[已隐去疑似凭据]'
              : line.replaceAll(_hiddenCode, '�'),
        )
        .join('\n');
    final preview =
        "退出码 · ${result['exitCode']}\n${filtered.length > 5000 ? '${filtered.substring(0, 5000)}\n[已截断]' : filtered}";
    return _run(
      'result',
      '接收方 · $destination\n\n$preview',
      3,
      () async => preview,
      direct: false,
    );
  }

  Future<String> dictate({
    required void Function(String language) ready,
    required Future<void> pressed,
    required Future<void> released,
    required void Function() recording,
  }) async {
    _check();
    if (capability != Capability.mic) throw const DeviceFailure('没有麦克风权限。');
    return _run('voice', '按住后才录音，松开即停止，音频只在本机识别。', 0, () async {
      final host = factory();
      _children.add(host);
      try {
        final init = await host.request({'op': 'voice'});
        _check();
        if (init['ready'] != true) throw const DeviceFailure('语音组件不可用。');
        ready(init['language'] as String);
        final held = await Future.any([
          pressed.then((_) => true),
          stopped.then((_) => false),
          released.then((_) => false),
        ]).timeout(const Duration(seconds: 60), onTimeout: () => false);
        if (!held) throw const DeviceFailure('录音等待已结束，请重新开始。');
        _check();
        final started = await Future.any([
          host
              .request({'op': 'start'}, seconds: 4)
              .then((v) => v['recording'] == true),
          released.then((_) => false),
        ]);
        if (!started) throw const DeviceFailure('按住时间过短，已取消。');
        _check();
        recording();
        await Future.any([released, stopped.then<void>((_) {})])
            .timeout(const Duration(seconds: 44), onTimeout: () {});
        _check();
        final result = await host.request({'op': 'stop'}, seconds: 40);
        return (result['text'] as String).trim();
      } finally {
        _children.remove(host);
        host.close();
      }
    });
  }

  DeviceHost? _browser;
  Future<void> openSite(String url, {bool once = false}) async {
    _check();
    final origin = siteOrigin(url);
    if (capability != Capability.browser ||
        scope(origin) == null && !once ||
        _browser != null) {
      throw const DeviceFailure('每次协助仅限一个网站。请结束后重新打开。');
    }
    await _run('open', origin, 1, () async {
      final host = factory();
      _children.add(host);
      try {
        await host.request({
          'op': 'open',
          'origin': origin,
          'url': url,
        }, seconds: 25);
        _check();
        _browser = host;
        _window = {'title': origin};
      } catch (_) {
        _children.remove(host);
        host.close();
        rethrow;
      }
    }, force: scope(origin) == null);
  }

  Future<String> site(String op) async {
    _check();
    final host = _browser;
    if (host == null || !['page', 'reload', 'back', 'forward'].contains(op)) {
      throw const DeviceFailure('请先打开受控浏览器。');
    }
    return _run(op, title!, op == 'page' ? 0 : 1, () async {
      _nodes = [];
      _window!.remove('token');
      final reply = await host.request({'op': op});
      _check();
      if (op != 'page') return '';
      _window!['token'] = reply['token'] as String;
      _setNodes(reply);
      return reply['text'] as String;
    });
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
      _nodes = [];
      if (capability == Capability.browser) {
        _window!.remove('token');
        await _browser!.request({...args, 'op': 'webAct'});
      } else {
        await _one({...args, 'op': 'uia'});
      }
    }, direct: direct);
  }

  Future<void> allowShare(String destination, {bool image = false}) async {
    _check();
    if (_shared ||
        _window == null ||
        capability == Capability.browser && _window?['token'] == null ||
        image && !rawAllowed) {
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
