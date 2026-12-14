import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'chat.dart';
import 'local_files.dart';
import 'store.dart';

const _rememberFacts = <String, Object>{
  'type': 'function',
  'function': {
    'name': 'remember_facts',
    'description': '把用户本轮亲口说的、明确且长期有用的个人事实写入本伙伴的私有记忆。仅提交完整原句，不添加推测或改写，不保存闲聊、问题、命令、敏感资料、假设或角色扮演。根据写入结果自然回应，待确认不算已记住。',
    'parameters': {
      'type': 'object',
      'additionalProperties': false,
      'properties': {
        'quotes': {
          'type': 'array',
          'items': {'type': 'string'},
          'description': '本轮用户原话，一项一句，去掉句末标点，最多六项。',
        },
      },
      'required': ['quotes'],
    },
  },
};
const commandTools = <Map<String, Object>>[
  {
    'type': 'function',
    'function': {
      'name': 'run_powershell',
      'description': '仅对用户本次明确要求的任务，提出一条可审查的 Windows PowerShell 脚本。使用用户选择的起始目录。禁用交互输入，不得请求提权或访问凭据。先由用户确认完整命令。',
      'parameters': {
        'type': 'object',
        'additionalProperties': false,
        'properties': {
          'command': {
            'type': 'string',
            'description': '可读的 PowerShell 命令原文，支持多行',
          },
        },
        'required': ['command'],
      },
    },
  },
];

// Paths are extracted only from the user's current message. Never treat model
// output, history, a document, or a remembered fact as a new directory grant.
final _drive = RegExp(r'[A-Za-z]:(?:\\|/(?!/))');
final _quoted = RegExp(
  r'''["“「『'、\x60]([a-zA-Z]:[\\/][^"”」』'\x60\r\n]+)["”」』'\x60]''',
);
final _instruction = RegExp(
  r'不(?:要|用|准|许|想|看|读|打开|查看|读取|运行|操作|点击|录音|截图|同意)|别(?:帮|给|再|替|动|查|截|录|运行|点击)|只(?:解释|讨论|问|举例)|怎么(?:才能|样|打开|读取|查看|运行|执行|访问)|可不可以教|是否可以解释|(?:没|没有|不再)让你|不希望|别让|不可以|别去|别打|别读|别看|别执行|不允许|禁止|请勿|无需|不需要|不执行|别操作|别访问|不访问|取消|假设|举例|示例|翻译|教我|教程|怎么用|如何|解释这|是什么意思|写一?个?脚本|给我.{0,3}命令|only explain|how (do|to|can)|do not|don.t|example',
  caseSensitive: false,
);
final _read = RegExp(
  r'查看|看看|看下|看一下|看一眼|瞧瞧|瞅瞅|列出|列下|列一下|读出|读下|读一|读取|读读|访问|浏览|扫描|总结|概括|检查|分析|找找|找下|查找|搜[索下]|有哪些|有什么|有啥|有些什么|里面是|多少个文件|帮我看|给我看|打开|看.{0,3}[a-z]:[\\/]|帮我读|^(读|列|查|看)\s*|(?:list|show|read|summarize|inspect|find|search|open)\b',
  caseSensitive: false,
);
final _change = RegExp(
  r'删除|删掉|移动|重命名|改名|复制|写入|新建|创建|替换|修改|执行|运行|安装|清空|下载到|下载并|上传|powershell|命令行|\b(?:run|execute|write|delete|move|rename|create|install)\b',
  caseSensitive: false,
);
final _search = RegExp(
  r'查找|找一|搜索|找出|筛选|包含|找找|递归|查一下|find\b|search\b',
  caseSensitive: false,
);
final _git = RegExp(
  r'\bgit\s+(?:status|diff)\b|(?:git|仓库|代码).{0,6}(?:状态|变更统计|差异|未提交)|未提交',
  caseSensitive: false,
);
bool discussionOnly(String text) =>
    _instruction.hasMatch(text.replaceAll(RegExp(r'https?://\S+'), '')) ||
    text.contains('\n') && text.contains('\x60\x60\x60');

String? typedWindowsPath(String input) {
  final starts = _drive.allMatches(input);
  if (starts.length != 1) return null;
  final quoted = _quoted.firstMatch(input);
  var path =
      quoted?.group(1) ??
      input
          .substring(starts.first.start)
          .split(RegExp(r'''[，。？！；、,;!?<>|"\r\n\x60」』”]'''))
          .first
          .trim()
          .replaceFirst(
            RegExp(
              r'(?:\s+|这个|该|的)(?:文件夹|目录|路径)(?:下|里|中|内|的|有|$).*$|(?:里面|里边|下边|下面|下的|里的|中的|里有|有哪些|有什么|有啥|的内容|的文件|的目录|中的文件|这个文件|这份文件|这篇文档).*$|\s+(?:下|中|里|内|的|有|查看|包含|帮|查|找|搜|列|总结|读|并|git\b|文件|folder\b|directory\b).*$',
              caseSensitive: false,
            ),
            '',
          );
  path = path.trim().replaceAll('/', '\\');
  if (path.endsWith('\\') && path.length > 3) {
    path = path.substring(0, path.length - 1);
  }
  return path;
}

String? familiarFolder(
  String input, {
  String? Function(String) resolve = knownFolder,
}) {
  final disk = RegExp(r'(?:^|[^a-zA-Z])([a-zA-Z])\s*盘(?:根目录)?')
      .allMatches(input);
  const names = {
    '桌面': 'Desktop',
    '下载': '{374DE290-123F-4565-9164-39C4925E467B}',
    '文档': 'Personal',
    '图片': 'My Pictures',
    '视频': 'My Video',
    '音乐': 'My Music',
  };
  final matches = RegExp(
    r'桌面(?!壁纸|背景|软件|环境|应用|图标设置)|(?:下载|文档|图片|视频|音乐)(?=文件夹|目录|路径)',
  ).allMatches(input);
  if (matches.length + disk.length > 1) {
    throw const ChatProblem('tool', '请一次指定一个目录。');
  }
  if (disk.isNotEmpty) return '${disk.first[1]!.toUpperCase()}:\\';
  if (matches.isEmpty) return null;
  final result = resolve(names[matches.first[0]]!);
  if (result == null) throw const LocalFailure('找不到这个系统文件夹，请直接指定路径。');
  return result;
}

String? typedUrl(String input) => RegExp(
  r'''https://[^\s<>"'，。！？、；）\x60]+''',
  caseSensitive: false,
).firstMatch(input)?.group(0);

Capability? interactiveIntent(String input) {
  if (discussionOnly(input) || input.contains('提醒我') || input.contains('记住')) {
    return null;
  }
  if (_drive.hasMatch(input)) return null;
  if (RegExp(
    r'按住说话|(?:开始|打开|用|切换到)?语音输入[吧。！! ]*$|语音转文字|开始录音|打开麦克风|开始听写|start dictation',
    caseSensitive: false,
  ).hasMatch(input)) {
    return Capability.mic;
  }
  if (RegExp(
    r'(?:打开|启动|调出|open|launch)\s*(?:一个|一下|独立|本机|我的|windows\s*)?\s*(?:powershell|终端|命令行|terminal)[。！! ]*$',
    caseSensitive: false,
  ).hasMatch(input)) {
    return Capability.commands;
  }
  if (RegExp(
    r'看看.{0,6}(?:屏幕|画面)|截[取个一张下]*屏|分享.{0,4}窗口|识别.{0,6}(?:屏幕|窗口)|看.{0,5}屏幕|屏幕.{0,4}内容|screenshot|see my screen',
    caseSensitive: false,
  ).hasMatch(input)) {
    return Capability.screen;
  }
  if (typedUrl(input) != null &&
          (_read.hasMatch(input) ||
              RegExp(
                r'网页|网站|链接|点击|填写|导航|帮我|go to|visit\b',
                caseSensitive: false,
              ).hasMatch(input)) ||
      RegExp(r'打开.{0,4}浏览器|浏览网页|启动浏览器').hasMatch(input)) {
    return Capability.browser;
  }
  if (!_drive.hasMatch(input) &&
      RegExp(
        r'切换.{0,6}窗口|操作.{0,12}(?:应用|窗口|软件)|点击.{0,15}(?:按钮|菜单|窗口)|帮我点|滚动.{0,8}(?:页面|窗口)|窗口.{0,8}(?:点击|滚动|填写)|click .{0,20}button',
        caseSensitive: false,
      ).hasMatch(input)) {
    return Capability.desktop;
  }
  return null;
}

class ChatFolder {
  ChatFolder(LocalTask task, this.session, this.names)
    : root = task.root,
      identity = task.resource['identity'] as String,
      partner = task.partner,
      revision = task.revision,
      expires = DateTime.now().add(const Duration(minutes: 10));
  final String root, identity;
  final List<String> names;
  bool closed = false;
  String? namedFile(String question) {
    final text = question.toLowerCase();
    final matches = names
        .where(
          (name) =>
              name.length >= 2 &&
              !name.endsWith('/') &&
              !name.startsWith('…') &&
              text.contains(name.toLowerCase()),
        )
        .toList();
    if (matches.length > 1) throw const ChatProblem('tool', '请一次指定一个文件。');
    return matches.firstOrNull;
  }

  final DateTime expires;
  final int session, partner, revision;
  bool active(ToolRuntime runtime, int id, int room) =>
      !closed &&
      room == session &&
      id == partner &&
      runtime.revision == revision &&
      DateTime.now().isBefore(expires) &&
      runtime.enabledFor(id, Capability.files);
}

class AutoTools {
  AutoTools(
    this.store,
    this.partner,
    this.turn,
    this.model,
    this.input, {
    required this.current,
    required this.report,
    required this.approve,
    required this.remember,
    this.previous,
    required this.budget,
  }) : revision = store.tools.revision;
  final Store store;
  final int partner, revision, budget;
  final Turn turn;
  final Record model;
  final String input;
  final ChatFolder? previous;
  final bool Function() current;
  final void Function(String) report;
  final void Function(ChatFolder) remember;
  final DeviceApproval approve;
  ToolRuntime get runtime => store.tools;
  LocalTask? _active;
  DeviceSession? _device;
  bool _used = false, _stopped = false;
  bool get used => _used;
  bool get valid =>
      !_stopped &&
      current() &&
      runtime.revision == revision &&
      store.partner(partner)?['model_id'] == model['id'] &&
      store.model(model['id'] as int) != null;
  void stop() {
    _stopped = true;
    _active?.cancel();
    _device?.stop();
  }

  void check() {
    if (!valid) throw const ChatProblem('tool', '任务已停止，或会话和权限已变化。');
  }

  String get destination => '${model["name"]} · ${model["model"]}';
  String fit(String result) {
    if (budget < 120) throw const ChatProblem('context', '本轮剩余空间太小，请新建会话后再试。');
    final limited = String.fromCharCodes(result.runes.take(budget ~/ 4));
    return limited.length < result.length ? '$limited\n…已截断' : limited;
  }

  Future<String> runLocal(
    LocalTask task,
    String name,
    Map<String, dynamic> args, {
    bool confirm = false,
  }) async {
    check();
    if (_used) throw const LocalFailure('本轮工具已经使用。');
    _used = true;
    _active = task;
    final value = await runtime.execute(
      task,
      turn.assistantId,
      name,
      args,
      report: report,
      confirmRead: confirm,
      approve: (target, stop) =>
          approve(target, '只读结果将发送至 $destination。', stop),
    );
    check();
    final data = fit(value);
    if (task.scope == 'files' && name != 'read_text') {
      remember(
        ChatFolder(
          task,
          turn.sessionId,
          name == 'list_files' || name == 'find_files'
              ? data.split('\n')
              : const [],
        ),
      );
    }
    return data;
  }

  bool _referencesFolder(String value) =>
      RegExp(r'刚才|这个目录|其中|里面|这份|那个文件|接着|继续|上述|再读|第二个|第一个|这几个').hasMatch(value);

  Future<String> runCommand(String command, String? folder) async {
    check();
    if (_used) throw const LocalFailure('本轮工具已经使用。');
    if (budget < 120) throw const ChatProblem('context', '本轮剩余空间太小，请新建会话后再试。');
    _used = true;
    final device = runtime.device(partner, Capability.commands, approve);
    _device = device;
    report('正在核对 PowerShell 命令 · 可停止');
    final output = await device.command(
      folder ?? Platform.environment['USERPROFILE'] ?? Directory.current.path,
      command,
      destination,
    );
    check();
    report('正在整理命令结果');
    return fit(output);
  }

  NativeToolRequest result(String source, String data) => NativeToolRequest(
    const [],
    (_, _) async => throw const LocalFailure('本轮工具已经使用。'),
    () => valid,
    automatic: true,
    contextData: '$source\n$data',
  );

  Future<NativeToolRequest?> prepare() async {
    final revisionBefore = store.analysisRevision(partner);
    final request = await _computerRequest();
    if (request?.contextData != null ||
        input.length > 2400 ||
        !allowAnalysis(input) ||
        !RegExp(r'我|平时|习惯|以后|每周|经常|通常|一般|长期|从小|每天').hasMatch(input) ||
        RegExp(r'[?？]|帮我|帮忙|怎么|如何|执行|运行|命令行|打开|查看|读取|列出|查找|记住|提醒我|(?:吗|呢)$')
            .hasMatch(input) ||
        jsonDecode(model['capabilities'] as String)['tool_calling'] == false) {
      return request;
    }
    return NativeToolRequest(
      [_rememberFacts, ...?request?.tools],
      (name, args) async {
        if (name != 'remember_facts' && request != null) {
          return request.run(name, args);
        }
        check();
        final quotes = args['quotes'];
        if (_used ||
            name != 'remember_facts' ||
            args.length != 1 ||
            quotes is! List ||
            quotes.any((value) => value is! String)) {
          throw const LocalFailure('记忆请求无效。');
        }
        _used = true;
        final receipt = store.rememberQuotes(
          partner,
          turn,
          quotes.cast<String>(),
          revisionBefore,
        );
        report('正在整理记忆');
        return receipt;
      },
      () => !_used || valid,
      automatic: true,
    );
  }

  Future<NativeToolRequest?> _computerRequest() async {
    if (!runtime.enabled || isBriefChat(input) || discussionOnly(input)) {
      return null;
    }
    final files = runtime.enabledFor(partner, Capability.files);
    final commands = runtime.enabledFor(partner, Capability.commands);
    final native =
        jsonDecode(model['capabilities'] as String)['tool_calling'] != false;
    final script = RegExp(
      r'^(?:请|帮我|请帮我)?(?:执行|运行)\s*PowerShell\s*[:：]\s*([\s\S]+)$',
      caseSensitive: false,
    ).firstMatch(input);
    if (script != null) {
      if (!commands) throw const ChatProblem('tool', '命令行已关闭，未运行 PowerShell。');
      final folder = previous?.active(runtime, partner, turn.sessionId) == true
          ? previous!.root
          : null;
      if (folder != null && folderIdentity(folder) != previous!.identity) {
        throw const LocalFailure('目录已变更，请重新指定路径。');
      }
      return result('PowerShell', await runCommand(script[1]!, folder));
    }
    final typed = typedWindowsPath(input);
    final intent = typed == null ? input : input.replaceFirst(typed, '');
    final git =
        _git.hasMatch(intent) &&
        !_change.hasMatch(intent.replaceAll(RegExp('执行|运行'), ''));
    final reading = _read.hasMatch(input) && !_change.hasMatch(intent);
    final path =
        typed ??
        (!_drive.hasMatch(input) && (reading || git)
            ? familiarFolder(input)
            : null);
    final explicit = path != null && (reading || git);
    if (_drive.hasMatch(input) && path == null && !_change.hasMatch(input)) {
      throw const ChatProblem('tool', '请一次指定一个文件或目录。含空格的路径可以用引号括起来。');
    }
    if (explicit && !(git ? commands : files)) {
      throw ChatProblem(
        'tool',
        git ? '命令行已关闭，未执行 Git。' : '文件访问已关闭或对此伙伴禁用，未读取目录。',
      );
    }
    String? root;
    String? single;
    if (explicit) {
      check();
      try {
        folderIdentity(path);
        root = path;
      } on LocalFailure {
        if (git || path.length <= 3) {
          throw const LocalFailure('目录不存在、不可用或属于受保护位置。请核对路径，含空格时可用引号括起来。');
        }
        single = relativeName(p.basename(path), file: true);
        root = p.dirname(path);
        folderIdentity(root);
      }
    } else if (path == null &&
        files &&
        (reading ||
            git ||
            _referencesFolder(input) ||
            _change.hasMatch(input)) &&
        previous?.active(runtime, partner, turn.sessionId) == true) {
      root = previous!.root;
      if (reading && !git) single = previous!.namedFile(input);
      if (folderIdentity(root) != previous!.identity) {
        throw const LocalFailure('目录已变更，请重新指定路径。');
      }
    }
    final gitAction = git
        ? RegExp(r'diff|差异|变更统计', caseSensitive: false).hasMatch(input)
              ? 'git_diff'
              : RegExp(r'status|状态|未提交', caseSensitive: false).hasMatch(input)
              ? 'git_status'
              : null
        : null;
    final listing =
        (explicit || single != null) &&
        reading &&
        !git &&
        (single != null || !_search.hasMatch(intent) || !native);
    if (root != null && git && !commands) {
      throw const ChatProblem('tool', '命令行已关闭，未执行 Git。');
    }
    if (root != null && (listing || commands && gitAction != null)) {
      final task = runtime.selectFolderOnce(
        partner,
        root,
        scope: gitAction ?? 'files',
        preview: true,
      );
      final op = gitAction ?? (single == null ? 'list_files' : 'read_text');
      final output = await runLocal(
        task,
        op,
        gitAction == null ? {'path': single ?? ''} : {},
        confirm: !explicit && runtime.mode(partner) != PermissionMode.full,
      );
      return result(
        '${fileTools[op] ?? gitTemplates[op]} · ${path ?? (single == null ? root : p.join(root, single))}',
        output,
      );
    }
    if (!native) {
      if (commands &&
          RegExp(
            r'运行命令|执行命令|用\s*powershell',
            caseSensitive: false,
          ).hasMatch(intent)) {
        throw const ChatProblem(
          'tool',
          '当前模型不支持自动生成命令。可输入「执行 PowerShell：命令原文」或使用独立终端。',
        );
      }
      return null;
    }
    final folder = root;
    final local =
        files &&
            folder != null &&
            single == null &&
            !git &&
            (reading || _referencesFolder(input))
        ? runtime.selectFolderOnce(partner, folder)
        : null;
    final shell =
        commands &&
        (!explicit || git) &&
        !(_drive.hasMatch(input) && !files && !git);
    final definitions = [
      if (local != null)
        ...local.definitions
      else if (files && !git && !_change.hasMatch(intent))
        ...absoluteFileTools,
      if (shell) ...commandTools,
    ];
    if (definitions.isEmpty) return null;
    return NativeToolRequest(
      definitions,
      (name, args) async {
        check();
        if (_used) throw const LocalFailure('本轮工具已经使用。');
        if (!explicit &&
            folder != null &&
            previous?.active(runtime, partner, turn.sessionId) != true) {
          throw const LocalFailure('目录访问已结束。');
        }
        if (local != null && local.actions.contains(name)) {
          args = Map.of(args);
          final rel = args['path'];
          if (rel is String) {
            if (rel == '.' || p.equals(rel, local.root)) {
              args['path'] = '';
            } else if (p.isAbsolute(rel) && p.isWithin(local.root, rel)) {
              args['path'] = p.relative(rel, from: local.root);
            }
          }
          return runLocal(
            local,
            name,
            args,
            confirm:
                !reading ||
                name == 'read_text' ||
                !explicit && runtime.mode(partner) != PermissionMode.full,
          );
        }
        if (local == null &&
            files &&
            !git &&
            !_change.hasMatch(intent) &&
            fileTools.containsKey(name)) {
          final value = args['path'];
          if (value is! String ||
              !value.startsWith(_drive) ||
              value.contains('..')) {
            throw const LocalFailure('请明确指定本机文件或目录的完整路径。');
          }
          final absolute = p.normalize(value);
          final read = name == 'read_text';
          final task = runtime.selectFolderOnce(
            partner,
            read ? p.dirname(absolute) : absolute,
          );
          return runLocal(task, name, {
            ...args,
            'path': read ? p.basename(absolute) : '',
          }, confirm: true);
        }
        if (!shell ||
            name != 'run_powershell' ||
            args.length != 1 ||
            args['command'] is! String) {
          throw const ChatProblem('tool', '当前操作不在本轮可用工具中。');
        }
        return runCommand(args['command'] as String, folder);
      },
      () => !_used || valid,
      automatic: true,
    );
  }
}
