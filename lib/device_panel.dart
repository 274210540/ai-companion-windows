import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';

import 'dart:typed_data';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'bridge.dart';
import 'chat.dart';
import 'forms.dart';
import 'store.dart';
import 'theme.dart';

typedef DeviceView = ({DeviceSession device, NativeToolRequest request});

class DevicePanel extends StatefulWidget {
  const DevicePanel(this.device, this.model, this.question, {super.key});
  final DeviceSession device;
  final Record? model;
  final String question;
  @override
  State<DevicePanel> createState() => _DevicePanelState();
}

class _DevicePanelState extends State<DevicePanel> {
  DeviceSession get d => widget.device;
  bool get screen => d.capability == Capability.screen;
  bool get browser => d.capability == Capability.browser;
  final address = TextEditingController();
  List<Map<String, dynamic>>? windows;
  Map<String, dynamic>? selected;
  final text = TextEditingController();
  Uint8List? image;
  void clearImage() {
    if (image != null) MemoryImage(image!).evict();
    image = null;
    includeImage = false;
  }

  bool includeImage = false;
  String? status, progress;
  bool handed = false;
  @override
  void initState() {
    super.initState();
    d.stopped.then((_) {
      if (mounted && !handed) {
        setState(() {
          clearImage();
          text.clear();
          status = '本次协助已停止。';
        });
      }
    });
  }

  @override
  void dispose() {
    clearImage();
    address.dispose();
    text.dispose();
    if (!handed) d.stop();
    super.dispose();
  }

  Future<void> run(String label, Future<void> Function() work) async {
    if (progress != null || !d.valid) return;
    setState(() {
      progress = label;
      status = null;
    });
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (mounted && d.valid) await work();
    } catch (e) {
      if (mounted) status = e is DeviceFailure ? e.message : '操作失败，请重新选择。';
    } finally {
      if (mounted) setState(() => progress = null);
    }
  }

  Future<void> list() => run('正在列出可用窗口', () async {
    selected = null;
    clearImage();
    text.clear();
    windows = await d.windows(includeTemporary: true);
    if (windows!.isEmpty) {
      status = screen ? '未找到可分享的普通窗口。' : '请先打开要协助的普通应用。';
    }
  });
  Future<void> pick(Map<String, dynamic> item) =>
      run(screen ? '正在截取指定窗口并进行本机 OCR' : '正在读取所选窗口的控件', () async {
        clearImage();
        text.clear();
        selected = null;
        final result = await d.select(item, once: true);
        if (!mounted || !d.valid) return;
        selected = item;
        if (screen) {
          image = base64Decode(result['png'] as String);
          text.text = result['text'] as String;
          status = text.text.isEmpty
              ? '未识别到文字。请查看截图或检查 Windows OCR 语言包。'
              : '截图已结束。可以删去不想分享的文字。';
        }
      });
  Future<void> browse(String op) => run(deviceLabels[op]!, () async {
    selected = null;
    text.clear();
    if (op == 'open') {
      await d.openSite(address.text.trim(), once: true);
      status = '请在独立窗口中浏览。加载完成后点击「读取页面」。';
    } else {
      final result = await d.site(op);
      if (!mounted || !d.valid) return;
      if (op == 'page') {
        selected = {'title': d.title};
        text.text = result;
        status = '仅本次快照。发送前请核对文字和下方全部控件。';
      } else {
        status = '请等待页面加载后重新读取。';
      }
    }
  });

  String directory =
      Platform.environment['USERPROFILE'] ?? Directory.current.path;

  void proposeCommand() {
    final model = widget.model;
    if (model == null || widget.question.isEmpty || !d.valid) return;
    final destination = '${model["name"]} · ${model["model"]}';
    final workingDirectory = directory;
    final request = NativeToolRequest(
      [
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
      ],
      (name, args) async {
        if (name != 'run_powershell' ||
            args.length != 1 ||
            args['command'] is! String) {
          throw const DeviceFailure('无效的命令行请求。');
        }
        return d.command(
          workingDirectory,
          args['command'] as String,
          destination,
        );
      },
      () => d.valid,
    );
    handed = true;
    Navigator.pop(context, (device: d, request: request));
  }

  Widget terminalPanel() {
    final model = widget.model;
    final supports =
        model != null &&
        jsonDecode(model['capabilities'] as String)['tool_calling'] != false;
    final available = progress == null && d.valid;
    return FormDialog(
      title: 'PowerShell 命令行',
      titleIcon: LucideIcons.terminal,
      width: 580,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('起始目录', style: caption),
          Row(
            children: [
              Expanded(child: Text(directory, style: bodyText)),
              TextButton.icon(
                icon: const Icon(LucideIcons.folderOpen, size: 17),
                label: const Text('更换'),
                onPressed: !available
                    ? null
                    : () async {
                        final folder = await getDirectoryPath(
                          initialDirectory: directory,
                        );
                        if (mounted && folder != null) {
                          setState(() => directory = folder);
                        }
                      },
              ),
            ],
          ),
          const Divider(height: 24),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(LucideIcons.squareTerminal, color: accent),
            title: const Text('打开独立终端'),
            subtitle: const Text(
              '自己输入任意命令，可交互运行。内容不传给伙伴，窗口由你关闭。',
              style: caption,
            ),
            trailing: const Icon(LucideIcons.externalLink, size: 17),
            onTap: !available
                ? null
                : () => run('正在启动 PowerShell', () async {
                    await d.terminal(directory);
                    if (mounted) Navigator.pop(context);
                  }),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(LucideIcons.sparkles, color: accent),
            title: const Text('请伙伴执行本轮任务'),
            subtitle: Text(
              !supports
                  ? '请先选择支持工具调用的模型。'
                  : widget.question.isEmpty
                  ? '先在聊天框里写下任务，再选择此项。'
                  : '发送问题 · ${widget.question}',
              style: caption,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(LucideIcons.chevronRight, size: 17),
            onTap: available && supports && widget.question.isNotEmpty
                ? proposeCommand
                : null,
          ),
          const SizedBox(height: 12),
          const Text(
            '命令使用你的 Windows 账号权限，能访问起始目录以外的文件。伙伴每轮最多执行一次，运行前核对命令，回传前预览结果。',
            style: caption,
          ),
          if (status != null) Text(status!, style: bodyText),
          if (progress != null) const LinearProgressIndicator(),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () {
            d.stop();
            Navigator.pop(context);
          },
          child: const Text('关闭'),
        ),
      ],
    );
  }

  Widget siteControls() {
    final sites = d.runtime.scopes(Capability.browser);
    if (d.title != null) {
      return Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final op in ['page', 'back', 'forward', 'reload'])
            OutlinedButton(
              onPressed: () => browse(op),
              child: Text(deviceLabels[op]!),
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final site in sites)
              ActionChip(
                label: Text(site['target'] as String),
                onPressed: () => address.text = site['target'] as String,
              ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: address,
                decoration: const InputDecoration(
                  labelText: '输入 HTTPS 网址，可仅授权本次',
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: () => browse('open'),
              child: const Text('独立打开'),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> act(int index, String action) async {
    var value = '';
    if (action == 'fill') {
      final answer = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('替换文本框内容'),
          content: TextField(
            maxLength: 500,
            onChanged: (v) => value = v,
            autofocus: true,
            decoration: const InputDecoration(hintText: '仅限普通文字，禁止凭据和支付信息'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, value),
              child: const Text('核对'),
            ),
          ],
        ),
      );
      if (answer == null || !mounted) return;
      value = answer;
    }
    await run('正在核对 · ${deviceLabels[action]}', () async {
      await d.act(action, index, value);
      if (browser) {
        selected = null;
        if (mounted) text.clear();
        status = '请检查受控浏览器，需要继续时重新读取页面。';
        return;
      }
      status = '已执行${deviceLabels[action]}，请检查目标应用。刷新可重新读取控件。';
    });
  }

  Future<void> share(bool operate) => run('正在确认本轮资料', () async {
    final model = widget.model;
    if (model == null) throw const DeviceFailure('请先选择聊天模型。');
    if (widget.question.isEmpty) throw const DeviceFailure('请先在聊天输入框中写下问题。');
    final caps = jsonDecode(model['capabilities'] as String);
    if (includeImage && caps['vision'] == false) {
      throw const DeviceFailure('当前模型不支持图片，请仅发送文字。');
    }
    if (operate && caps['tool_calling'] == false) {
      throw const DeviceFailure('当前模型不支持工具调用。');
    }
    final nodes = d.nodes;
    final summary = screen
        ? text.text.trim()
        : jsonEncode([
            for (final (i, n) in nodes.indexed)
              {
                'index': i,
                'name': n['name'],
                'type': n['type'],
                'actions': n['actions'],
              },
          ]);
    final info = browser ? '${text.text.trim()}\n控件 · $summary' : summary;
    if (info.isEmpty && !includeImage) throw const DeviceFailure('没有可供发送的资料。');
    if (info.length > 24000) throw const DeviceFailure('资料过长，请缩小范围后重试。');
    if (credentialText.hasMatch(info)) {
      throw const DeviceFailure('内容可能含有凭据，已阻止发送。');
    }
    await d.allowShare(
      '${model["name"]} · ${model["model"]}${operate ? "，允许提出一次控件操作" : ""}',
      image: includeImage,
    );
    if (!mounted || !d.valid) return;
    var used = false;
    final request = NativeToolRequest(
      [
        if (operate)
          {
            'type': 'function',
            'function': {
              'name': 'control',
              'description':
                  '只操作用户明确要求的一个控件。index 必须是资料所列的编号，action 必须是该控件允许的动作。',
              'parameters': {
                'type': 'object',
                'additionalProperties': false,
                'properties': {
                  'index': {'type': 'integer'},
                  'action': {'type': 'string'},
                  'value': {'type': 'string'},
                },
                'required': ['index', 'action'],
              },
            },
          },
      ],
      (name, args) async {
        if (!operate ||
            used ||
            name != 'control' ||
            args['index'] is! int ||
            args['action'] is! String ||
            args.keys.any((k) => !['index', 'action', 'value'].contains(k)) ||
            args.containsKey('value') && args['value'] is! String) {
          throw const DeviceFailure('无效的控件请求。');
        }
        used = true;
        final index = args['index'] as int, action = args['action'] as String;
        if (index < 0 ||
            index >= nodes.length ||
            !(nodes[index]['actions'] as List).contains(action)) {
          throw const DeviceFailure('无权操作此控件。');
        }
        await d.act(
          action,
          index,
          args['value'] as String? ?? '',
          direct: false,
        );
        return '操作已经执行。请用户检查结果，不能据此推断外部操作一定成功。';
      },
      () => d.valid,
      contextData: info,
      image: includeImage ? base64Encode(image!) : null,
    );
    handed = true;
    Navigator.pop(context, (device: d, request: request));
  });
  @override
  Widget build(BuildContext context) {
    if (d.capability == Capability.commands) return terminalPanel();
    final busy = progress != null;
    final locked = busy || !d.valid;
    return FormDialog(
      title: browser
          ? '受控浏览器'
          : screen
          ? '分享指定窗口'
          : '应用协助',
      titleIcon: browser
          ? LucideIcons.globe
          : screen
          ? LucideIcons.monitor
          : LucideIcons.mouse,
      width: 740,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            browser
                ? '仅在授权网站内浏览。请亲自登录，网页内容不可信。关闭协助后结束本次独立浏览。'
                : screen
                ? '只截取你点选的窗口一次。截图和识别在本机完成，确认分享之前不会发送。'
                : '选择窗口即可申请本次协助。点击和输入前仍会确认。',
            style: caption,
          ),
          const SizedBox(height: 12),
          if (!locked && browser) siteControls(),
          if (!locked && !browser)
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                OutlinedButton.icon(
                  onPressed: list,
                  icon: const Icon(LucideIcons.appWindow, size: 16),
                  label: Text(windows == null ? '选择窗口' : '重新选择窗口'),
                ),
                if (selected != null && !screen) ...[
                  OutlinedButton(
                    onPressed: () => pick(selected!),
                    child: const Text('刷新控件'),
                  ),
                  OutlinedButton(
                    onPressed: () => act(-1, 'focus'),
                    child: const Text('切换到窗口'),
                  ),
                ],
                if (!screen && selected == null)
                  for (final scope in d.runtime.scopes(Capability.desktop))
                    TextButton(
                      onPressed: () => run('正在打开应用', () async {
                        await d.launch(scope['target'] as String);
                        status = '已请求启动，请稍后选择窗口。';
                      }),
                      child: Text(
                        '打开 ${p.basename(scope['target'] as String)}',
                      ),
                    ),
              ],
            ),
          if (busy) ...[
            const SizedBox(height: 14),
            const LinearProgressIndicator(),
            Text(progress!, style: bodyText),
          ],
          if (status != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(status!, style: const TextStyle(color: accent)),
            ),
          if (!locked && selected == null)
            for (final w in windows ?? <Map<String, dynamic>>[])
              ListTile(
                title: Text(
                  w['title'],
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  '${w['active'] == true ? "前台 · " : ""}${p.basename(w["file"])}',
                ),
                trailing: Text(
                  screen
                      ? '截取一次'
                      : d.scope(w['file']) == null
                      ? '本次授权'
                      : '查看控件',
                ),
                onTap: () => pick(w),
              ),
          if (!locked && selected != null) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(d.title ?? '', style: bodyText),
            ),
            if (screen && image != null) ...[
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 270),
                child: Image.memory(image!, fit: BoxFit.contain),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: text,
                minLines: 3,
                maxLines: 7,
                decoration: const InputDecoration(labelText: '将分享的识别文字'),
              ),
              if (d.rawAllowed)
                CheckboxListTile(
                  value: includeImage,
                  onChanged: (v) => setState(() => includeImage = v == true),
                  title: const Text('同时发送预览图（包含全部可见信息）'),
                ),
            ] else ...[
              if (browser)
                TextField(
                  controller: text,
                  minLines: 3,
                  maxLines: 7,
                  decoration: const InputDecoration(labelText: '将分享的网页正文'),
                ),
              Text('共 ${d.nodes.length} 个可见控件', style: caption),
              for (final (i, n) in d.nodes.indexed)
                Padding(
                  padding: EdgeInsets.only(
                    top: 6,
                    left: (n['depth'] as int).clamp(0, 5) * 9.0,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${n['type']}  ${n['name']}',
                          style: bodyText,
                        ),
                      ),
                      if ((n['actions'] as List).isNotEmpty)
                        Flexible(
                          child: Wrap(
                            alignment: WrapAlignment.end,
                            children: [
                              for (final action in n['actions'])
                                TextButton(
                                  onPressed: () => act(i, action),
                                  child: Text(deviceLabels[action]!),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
            ],
            const SizedBox(height: 10),
            if (widget.question.isNotEmpty)
              Text(
                '本轮问题 · ${widget.question}',
                style: caption,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              )
            else
              const Text('若要请伙伴分析，先在聊天输入框写好问题再进入。', style: caption),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () {
            d.stop();
            Navigator.pop(context);
          },
          child: Text(busy ? '立即停止' : '关闭'),
        ),
        if (!locked && selected != null && widget.question.isNotEmpty) ...[
          if (!screen && d.nodes.isNotEmpty)
            OutlinedButton(
              onPressed: () => share(true),
              child: const Text('请伙伴操作一次'),
            ),
          FilledButton(
            onPressed: () => share(false),
            child: Text(screen && !includeImage ? '仅发送文字' : '发送给伙伴'),
          ),
        ],
      ],
    );
  }
}
