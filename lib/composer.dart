import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'store.dart';

class Composer extends StatelessWidget {
  const Composer({
    super.key,
    required this.input,
    required this.focus,
    required this.send,
    required this.enqueue,
    required this.openQueue,
    required this.cancel,
    required this.pending,
    required this.paused,
    required this.preparing,
    required this.online,
    required this.changed,
    required this.files,
    required this.addFiles,
    required this.removeFile,
    required this.tools,
    required this.local,
    required this.device,
    this.activeFolder,
    required this.forgetFolder,
  });
  final ValueChanged<Capability> device;
  final String? activeFolder;
  final VoidCallback forgetFolder;
  final TextEditingController input;
  final FocusNode focus;
  final VoidCallback send, enqueue, openQueue, cancel, addFiles, tools, local;
  final ValueChanged<String> changed, removeFile;
  final List<String> files;
  final int pending;
  final bool paused, preparing, online;
  KeyEventResult _key(FocusNode _, KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.enter &&
        event.logicalKey != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    final value = input.value;
    if (value.composing.isValid && !value.composing.isCollapsed) {
      return KeyEventResult.skipRemainingHandlers;
    }
    if (event is! KeyDownEvent) return KeyEventResult.handled;
    final keys = HardwareKeyboard.instance;
    if (keys.isAltPressed || keys.isMetaPressed) return KeyEventResult.ignored;
    if (keys.isShiftPressed) {
      final selection = value.selection;
      final range = selection.isValid
          ? selection
          : TextSelection.collapsed(offset: value.text.length);
      input.value = value
          .replaced(range, '\n')
          .copyWith(
            selection: TextSelection.collapsed(offset: range.start + 1),
          );
      changed(input.text);
    } else if (keys.isControlPressed) {
      enqueue();
    } else {
      send();
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, constraints) {
      final compact = constraints.maxWidth < 590;
      return Padding(
        padding: EdgeInsets.fromLTRB(
          compact ? 10 : 20,
          6,
          compact ? 10 : 20,
          14,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: chatWidth),
            child: ListenableBuilder(
              listenable: focus,
              builder: (context, child) => GlassSurface(
                radius: 20,
                blur: 22,
                color: glassComposer,
                focus: focus.hasFocus,
                edge: hairlineStrong,
                child: child!,
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(13, 9, 12, 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (activeFolder != null)
                      Row(
                        children: [
                          const Icon(
                            LucideIcons.folderOpen,
                            size: 15,
                            color: accent,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Tooltip(
                              message: activeFolder!,
                              child: Text(
                                '本会话 · $activeFolder',
                                style: caption,
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: '结束目录访问',
                            onPressed: online || preparing
                                ? null
                                : forgetFolder,
                            icon: const Icon(
                              LucideIcons.x,
                              size: 15,
                              color: muted,
                            ),
                            visualDensity: VisualDensity.compact,
                          ),
                        ],
                      ),
                    if (files.isNotEmpty)
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            const Text('仅本地预览  ', style: caption),
                            for (final f in files)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: InputChip(
                                  avatar: const Icon(
                                    LucideIcons.fileText,
                                    size: 15,
                                  ),
                                  label: Text(f),
                                  onDeleted: () => removeFile(f),
                                ),
                              ),
                          ],
                        ),
                      ),
                    Focus(
                      onKeyEvent: _key,
                      child: TextField(
                        controller: input,
                        focusNode: focus,
                        minLines: 1,
                        maxLines: MediaQuery.sizeOf(context).height < 620
                            ? 3
                            : 6,
                        style: bodyText,
                        onChanged: changed,
                        keyboardType: TextInputType.multiline,
                        decoration: InputDecoration(
                          hintText: online
                              ? '继续写点什么，Ctrl + Enter 排队…'
                              : '输入消息…',
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 10,
                          ),
                          isDense: true,
                          filled: false,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        IconButton(
                          tooltip: '添加附件预览（仅文件名）',
                          onPressed: addFiles,
                          icon: const Icon(
                            LucideIcons.paperclip,
                            size: 18,
                            color: muted,
                          ),
                        ),
                        IconButton(
                          tooltip: '按住说话 · 本地转文字',
                          onPressed: () => device(Capability.mic),
                          icon: const Icon(
                            LucideIcons.mic,
                            size: 18,
                            color: muted,
                          ),
                        ),
                        Container(
                          height: 16,
                          width: 1,
                          color: hairlineStrong,
                          margin: const EdgeInsets.symmetric(horizontal: 4),
                        ),
                        PopupMenuButton<String>(
                          tooltip: '工具与输入',
                          icon: const Icon(
                            LucideIcons.slidersHorizontal,
                            size: 18,
                            color: muted,
                          ),
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                              value: 'local',
                              child: Text('读取文件或查看 Git'),
                            ),
                            PopupMenuItem(
                              value: 'commands',
                              child: Text('命令行 · PowerShell'),
                            ),
                            PopupMenuItem(
                              value: 'screen',
                              child: Text('分享指定窗口 · OCR'),
                            ),
                            PopupMenuItem(
                              value: 'desktop',
                              child: Text('应用协助'),
                            ),
                            PopupMenuItem(
                              value: 'browser',
                              child: Text('受控浏览器'),
                            ),
                            PopupMenuItem(value: 'tools', child: Text('伙伴权限')),
                            PopupMenuItem(
                              value: 'queue',
                              child: Text('加入队列   Ctrl + Enter'),
                            ),
                            PopupMenuItem(
                              value: 'help',
                              child: Text('输入与附件说明'),
                            ),
                          ],
                          onSelected: (action) {
                            if ([
                              'commands',
                              'screen',
                              'desktop',
                              'browser',
                            ].contains(action)) {
                              device(Capability.values.byName(action));
                            } else if (action == 'local') {
                              local();
                            } else if (action == 'tools') {
                              tools();
                            } else if (action == 'queue') {
                              enqueue();
                            } else {
                              showDialog<void>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: const Text('输入与附件'),
                                  content: const Text(
                                    'Enter 发送，Shift + Enter 换行，Ctrl + Enter 排队。支持 Markdown 标题、粗体、斜体与代码。\n\n拖入或选择附件只会预览文件名。直接输入「看看桌面上有什么」、文件路径或命令需求即可。用右侧滑杆也能手动选工具。只读结果可能发送给当前模型，运行 PowerShell 前会先显示命令。',
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () => Navigator.pop(ctx),
                                      child: const Text('知道了'),
                                    ),
                                  ],
                                ),
                              );
                            }
                          },
                        ),
                        if (pending > 0)
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton.icon(
                                style: microPillStyle(
                                  color: paused ? warmGold : accent,
                                ),
                                onPressed: openQueue,
                                icon: Icon(
                                  paused
                                      ? LucideIcons.pause
                                      : LucideIcons.listOrdered,
                                  size: 16,
                                ),
                                label: Text(
                                  '${paused ? "已暂停" : "队列"} $pending',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          )
                        else
                          IconButton(
                            onPressed: enqueue,
                            tooltip: '加入队列 · Ctrl + Enter',
                            icon: const Icon(
                              LucideIcons.listOrdered,
                              size: 18,
                              color: muted,
                            ),
                          ),
                        if (pending == 0) const Spacer(),
                        if (!compact && pending == 0)
                          const Padding(
                            padding: EdgeInsets.only(right: 14),
                            child: Text('Shift + Enter 换行', style: caption),
                          ),
                        if (online)
                          OutlinedButton.icon(
                            style: dangerStyle,
                            onPressed: cancel,
                            icon: const Icon(LucideIcons.square, size: 15),
                            label: const Text('取消'),
                          )
                        else
                          FilledButton.icon(
                            style: primaryPill,
                            onPressed: preparing ? null : send,
                            icon: const Icon(LucideIcons.arrowUp, size: 17),
                            label: Text(preparing ? '准备中' : '发送'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

// Render a small, offline Markdown subset. Never resolve external URLs or images.
Widget messageContent(String text) {
  final syntax = RegExp(
    r'```[^\n]*\n([\s\S]*?)```|^#{1,4} (.+)$|\*\*([^*\n]+)\*\*|`([^`\n]+)`|\*([^*\n]+)\*',
    multiLine: true,
  );
  final spans = <TextSpan>[];
  var start = 0;
  for (final m in syntax.allMatches(text)) {
    if (m.start > start) {
      spans.add(TextSpan(text: text.substring(start, m.start)));
    }
    spans.add(
      TextSpan(
        text: m[1] ?? m[2] ?? m[3] ?? m[4] ?? m[5],
        style: m[1] != null || m[4] != null
            ? const TextStyle(
                fontFamily: 'Consolas',
                color: accent,
                backgroundColor: Color(0xa6040d1e),
              )
            : m[5] != null
            ? const TextStyle(fontStyle: FontStyle.italic)
            : TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: m[2] != null ? 18 : null,
              ),
      ),
    );
    start = m.end;
  }
  if (spans.isEmpty) return SelectableText(text, style: bodyText);
  spans.add(TextSpan(text: text.substring(start)));
  return SelectableText.rich(TextSpan(style: bodyText, children: spans));
}
