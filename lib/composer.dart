import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'bloom_motion.dart';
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
    this.quote,
    this.partnerName,
    this.onTapQuote,
    this.onClearQuote,
  });
  final ValueChanged<Capability> device;
  final String? activeFolder;
  final VoidCallback forgetFolder;
  final Record? quote;
  final String? partnerName;
  final VoidCallback? onTapQuote;
  final VoidCallback? onClearQuote;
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
    builder: (context, constraints) {
      final pal = CompanionPalette.of(context);
      final compact = constraints.maxWidth < 590;
      return Padding(
        padding: EdgeInsets.fromLTRB(
          compact ? 10 : 20,
          4,
          compact ? 10 : 20,
          14,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListenableBuilder(
              listenable: focus,
              builder: (context, child) => GlassSurface(
                radius: 28,
                blur: 26,
                color: pal.composerGlass,
                focus: focus.hasFocus,
                edge: pal.hairlineStrong,
                shadows: pal.islandShadows,
                child: child!,
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    AnimatedSize(
                      duration: motionDuration(
                        context,
                        const Duration(milliseconds: 180),
                      ),
                      curve: motionCurve,
                      alignment: Alignment.topCenter,
                      child: quote == null
                          ? const SizedBox.shrink()
                          : Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: Material(
                                type: MaterialType.transparency,
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(10),
                                  onTap: onTapQuote,
                                  child: Container(
                                    constraints: const BoxConstraints(
                                      minHeight: 36,
                                    ),
                                    padding: const EdgeInsets.fromLTRB(
                                      10,
                                      5,
                                      4,
                                      5,
                                    ),
                                    decoration: glassCard(
                                      color: pal.hoverFill,
                                      radius: 10,
                                      edge: pal.hairline,
                                    ),
                                    child: Row(
                                      children: [
                                        Container(
                                          width: 2.5,
                                          height: 20,
                                          decoration: BoxDecoration(
                                            color: pal.accent,
                                            borderRadius: BorderRadius.circular(
                                              2,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 9),
                                        Expanded(
                                          child: Text.rich(
                                            TextSpan(
                                              children: [
                                                TextSpan(
                                                  text:
                                                      '${quote!["role"] == "user" ? "你" : (partnerName ?? "伙伴")} · ',
                                                  style: TextStyle(
                                                    color: pal.accent,
                                                    fontSize: 12.5,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                                TextSpan(
                                                  text:
                                                      (quote!['excerpt']
                                                              as String)
                                                          .replaceAll(
                                                            RegExp(r'\s+'),
                                                            ' ',
                                                          ),
                                                  style: TextStyle(
                                                    color: pal.muted,
                                                    fontSize: 12.5,
                                                  ),
                                                ),
                                              ],
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        const SizedBox(width: 4),
                                        SizedBox.square(
                                          dimension: 24,
                                          child: IconButton(
                                            tooltip: '取消引用',
                                            padding: EdgeInsets.zero,
                                            constraints: const BoxConstraints(
                                              minWidth: 24,
                                              minHeight: 24,
                                            ),
                                            onPressed: onClearQuote,
                                            icon: Icon(
                                              LucideIcons.x,
                                              size: 14,
                                              color: pal.muted,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                    ),
                    if (activeFolder != null)
                      Row(
                        children: [
                          Icon(
                            LucideIcons.folderOpen,
                            size: 15,
                            color: pal.accent,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Tooltip(
                              message: activeFolder!,
                              child: Text(
                                '本会话 · $activeFolder',
                                style: captionStyle(context),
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
                            icon: Icon(
                              LucideIcons.x,
                              size: 15,
                              color: pal.muted,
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
                            Text('仅本地预览  ', style: captionStyle(context)),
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
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        PopupMenuButton<String>(
                          tooltip: '工具与输入',
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(minWidth: 180),
                          icon: Icon(
                            LucideIcons.plus,
                            size: 18,
                            color: pal.muted,
                          ),
                          style: IconButton.styleFrom(
                            minimumSize: const Size.square(32),
                            padding: EdgeInsets.zero,
                            backgroundColor: pal.hoverFill,
                            shape: const CircleBorder(),
                          ),
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                              value: 'files',
                              child: Text('添加附件预览（仅文件名）'),
                            ),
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
                            if (action == 'files') {
                              addFiles();
                            } else if ([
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
                                    'Enter 发送，Shift + Enter 换行，Ctrl + Enter 排队。支持 Markdown 标题、粗体、斜体与代码。\n\n拖入或选择附件只会预览文件名。直接输入「看看桌面上有什么」、文件路径或命令需求即可。用左侧 + 菜单也能手动选工具。只读结果可能发送给当前模型，运行 PowerShell 前会先显示命令。',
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
                        IconButton(
                          tooltip: '添加附件预览（仅文件名）',
                          style: IconButton.styleFrom(
                            minimumSize: const Size.square(32),
                            padding: EdgeInsets.zero,
                          ),
                          onPressed: addFiles,
                          icon: Icon(
                            LucideIcons.paperclip,
                            size: 16,
                            color: pal.muted,
                          ),
                        ),
                        IconButton(
                          tooltip: '按住说话 · 本地转文字',
                          style: IconButton.styleFrom(
                            minimumSize: const Size.square(32),
                            padding: EdgeInsets.zero,
                          ),
                          onPressed: () => device(Capability.mic),
                          icon: Icon(
                            LucideIcons.mic,
                            size: 16,
                            color: pal.muted,
                          ),
                        ),
                        Expanded(
                          child: Focus(
                            onKeyEvent: _key,
                            child: TextField(
                              controller: input,
                              focusNode: focus,
                              minLines: 1,
                              maxLines: MediaQuery.sizeOf(context).height < 620
                                  ? 3
                                  : 5,
                              style: bodyStyle(context).copyWith(fontSize: 14.5),
                              onChanged: changed,
                              keyboardType: TextInputType.multiline,
                              decoration: InputDecoration(
                                hintText: online
                                    ? '继续写点什么，Ctrl + Enter 排队…'
                                    : (partnerName != null
                                          ? '和$partnerName聊聊此刻的想法…'
                                          : '输入消息…'),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                                isDense: true,
                                filled: false,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                              ),
                            ),
                          ),
                        ),
                        if (pending > 0) ...[
                          TextButton.icon(
                            style: microPillStyle(
                              color: paused ? warmGold : accent,
                            ),
                            onPressed: openQueue,
                            icon: Icon(
                              paused
                                  ? LucideIcons.pause
                                  : LucideIcons.listOrdered,
                              size: 14,
                            ),
                            label: Text(
                              '${paused ? "已暂停" : "队列"} $pending',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 6),
                        ] else if (!compact) ...[
                          IconButton(
                            tooltip: '加入队列 · Ctrl + Enter',
                            style: IconButton.styleFrom(
                              minimumSize: const Size.square(32),
                              padding: EdgeInsets.zero,
                            ),
                            onPressed: enqueue,
                            icon: Icon(
                              LucideIcons.listOrdered,
                              size: 16,
                              color: pal.muted,
                            ),
                          ),
                          const SizedBox(width: 4),
                        ],
                        if (online)
                          OutlinedButton.icon(
                            style: dangerStyle.copyWith(
                              minimumSize: const WidgetStatePropertyAll(
                                Size(0, 36),
                              ),
                              padding: const WidgetStatePropertyAll(
                                EdgeInsets.symmetric(horizontal: 12),
                              ),
                            ),
                            onPressed: cancel,
                            icon: const Icon(LucideIcons.square, size: 14),
                            label: const Text('取消'),
                          )
                        else
                          BloomTapScale(
                            borderRadius: 99,
                            hoverScale: 1.03,
                            pressScale: 0.96,
                            spotlight: false,
                            child: FilledButton.icon(
                              style: primaryPill.copyWith(
                                minimumSize: const WidgetStatePropertyAll(
                                  Size(0, 36),
                                ),
                                padding: const WidgetStatePropertyAll(
                                  EdgeInsets.symmetric(horizontal: 14),
                                ),
                              ),
                              onPressed: preparing ? null : send,
                              icon: const Icon(LucideIcons.arrowUp, size: 16),
                              label: Text(preparing ? '准备中' : '发送'),
                            ),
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

@visibleForTesting
class MessageTextSegment {
  const MessageTextSegment({
    required this.renderedStart,
    required this.renderedEnd,
    required this.sourceStart,
    required this.sourceEnd,
    required this.outerStart,
    required this.outerEnd,
    this.symmetricInline = false,
  });

  final int renderedStart;
  final int renderedEnd;
  final int sourceStart;
  final int sourceEnd;
  final int outerStart;
  final int outerEnd;
  final bool symmetricInline;
}

@visibleForTesting
class ParsedMessageContent {
  const ParsedMessageContent({
    required this.renderedText,
    required this.spans,
    required this.segments,
  });

  final String renderedText;
  final List<TextSpan> spans;
  final List<MessageTextSegment> segments;
}

@visibleForTesting
ParsedMessageContent parseMessageContent(
  String text, {
  CompanionPalette palette = CompanionPalette.starlight,
  bool roleplayItalic = true,
  double fontScale = 1,
  Color? textColor,
}) {
  final syntax = RegExp(
    r'```[^\n]*\n([\s\S]*?)```|^#{1,4} (.+)$|\*\*([^*\n]+)\*\*|`([^`\n]+)`|\*([^*\n]+)\*|(\n\n+)|(（[^（）\n]{2,120}）)',
    multiLine: true,
  );
  final spans = <TextSpan>[];
  final segments = <MessageTextSegment>[];
  final rendered = StringBuffer();
  var renderedOffset = 0;
  var start = 0;

  void addSegment({
    required String piece,
    required int sourceStart,
    required int sourceEnd,
    required int outerStart,
    required int outerEnd,
    TextStyle? style,
    bool symmetricInline = false,
  }) {
    if (style?.fontSize case final size?) {
      style = style!.copyWith(fontSize: size * fontScale);
    }
    spans.add(TextSpan(text: piece, style: style));
    if (piece.isEmpty) return;
    final nextOffset = renderedOffset + piece.length;
    segments.add(
      MessageTextSegment(
        renderedStart: renderedOffset,
        renderedEnd: nextOffset,
        sourceStart: sourceStart,
        sourceEnd: sourceEnd,
        outerStart: outerStart,
        outerEnd: outerEnd,
        symmetricInline: symmetricInline,
      ),
    );
    rendered.write(piece);
    renderedOffset = nextOffset;
  }

  for (final m in syntax.allMatches(text)) {
    if (m.start > start) {
      addSegment(
        piece: text.substring(start, m.start),
        sourceStart: start,
        sourceEnd: m.start,
        outerStart: start,
        outerEnd: m.start,
      );
    }
    if (m[6] != null) {
      addSegment(
        piece: m[6]!,
        sourceStart: m.start,
        sourceEnd: m.end,
        outerStart: m.start,
        outerEnd: m.end,
        style: const TextStyle(fontSize: 9, height: 1.25),
      );
    } else if (m[7] != null) {
      addSegment(
        piece: m[7]!,
        sourceStart: m.start,
        sourceEnd: m.end,
        outerStart: m.start,
        outerEnd: m.end,
        style: !roleplayItalic
            ? null
            : TextStyle(
                color: textColor != null
                    ? textColor.withValues(alpha: 0.84)
                    : palette.roleplayCue,
                fontStyle: FontStyle.italic,
                fontSize: 14.3,
              ),
      );
    } else {
      final full = m[0]!;
      final piece = m[1] ?? m[2] ?? m[3] ?? m[4] ?? m[5]!;
      late final int sourceStart;
      late final int sourceEnd;
      var symmetricInline = false;
      if (m[1] != null) {
        final nl = full.indexOf('\n');
        sourceStart = m.start + nl + 1;
        sourceEnd = sourceStart + piece.length;
      } else if (m[2] != null) {
        sourceStart = m.end - piece.length;
        sourceEnd = m.end;
      } else if (m[3] != null) {
        sourceStart = m.start + 2;
        sourceEnd = m.end - 2;
        symmetricInline = true;
      } else {
        sourceStart = m.start + 1;
        sourceEnd = m.end - 1;
        symmetricInline = true;
      }
      addSegment(
        piece: piece,
        sourceStart: sourceStart,
        sourceEnd: sourceEnd,
        outerStart: m.start,
        outerEnd: m.end,
        symmetricInline: symmetricInline,
        style: m[1] != null || m[4] != null
            ? TextStyle(
                fontFamily: 'Consolas',
                color: textColor ?? palette.accent,
                backgroundColor: textColor != null
                    ? const Color(0x28000000)
                    : palette.codeBg,
              )
            : m[5] != null
            ? const TextStyle(fontStyle: FontStyle.italic)
            : TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: m[2] != null ? 18 : null,
              ),
      );
    }
    start = m.end;
  }

  if (spans.isEmpty) {
    if (text.isNotEmpty) {
      segments.add(
        MessageTextSegment(
          renderedStart: 0,
          renderedEnd: text.length,
          sourceStart: 0,
          sourceEnd: text.length,
          outerStart: 0,
          outerEnd: text.length,
        ),
      );
    }
    return ParsedMessageContent(
      renderedText: text,
      spans: const [],
      segments: segments,
    );
  }

  if (start < text.length) {
    addSegment(
      piece: text.substring(start),
      sourceStart: start,
      sourceEnd: text.length,
      outerStart: start,
      outerEnd: text.length,
    );
  }

  return ParsedMessageContent(
    renderedText: rendered.toString(),
    spans: spans,
    segments: segments,
  );
}

/// Maps a rendered [TextSelection] back to the exact raw substring in [rawText].
/// Returns `null` when no valid non-empty selection can be mapped—callers MUST
/// never silently substitute the entire message under a "quote selection" label.
@visibleForTesting
String? resolveSelectedQuoteSource(
  String rawText,
  ParsedMessageContent parsed,
  TextSelection selection, {
  String? renderedText,
}) {
  if (!selection.isValid || selection.isCollapsed) return null;
  if (renderedText != null && renderedText != parsed.renderedText) return null;
  final start = selection.start;
  final end = selection.end;
  if (start < 0 || end > parsed.renderedText.length || start >= end) {
    return null;
  }
  if (parsed.segments.isEmpty) return null;

  int? startIndex;
  int? endIndex;
  for (var i = 0; i < parsed.segments.length; i++) {
    final seg = parsed.segments[i];
    if (startIndex == null &&
        seg.renderedStart <= start &&
        start < seg.renderedEnd) {
      startIndex = i;
    }
    if (seg.renderedStart < end && end <= seg.renderedEnd) {
      endIndex = i;
    }
  }
  if (startIndex == null || endIndex == null || startIndex > endIndex) {
    return null;
  }

  final startSeg = parsed.segments[startIndex];
  final endSeg = parsed.segments[endIndex];
  final crossing = startIndex != endIndex;

  final rawStart =
      crossing && startSeg.symmetricInline && start == startSeg.renderedStart
      ? startSeg.outerStart
      : startSeg.sourceStart + (start - startSeg.renderedStart);
  final rawEnd = crossing && endSeg.symmetricInline && end == endSeg.renderedEnd
      ? endSeg.outerEnd
      : endSeg.sourceStart + (end - endSeg.renderedStart);

  if (rawStart < 0 || rawEnd > rawText.length || rawStart >= rawEnd) {
    return null;
  }
  final excerpt = rawText.substring(rawStart, rawEnd);
  if (excerpt.trim().isEmpty || !rawText.contains(excerpt)) return null;
  return excerpt;
}

// Render a small, offline Markdown subset. Never resolve external URLs or images.
Widget messageContent(
  String text, {
  ValueChanged<String>? onQuote,
  bool roleplayItalic = true,
  double fontScale = 1,
  Color? textColor,
}) => Builder(
  builder: (context) {
    final pal = CompanionPalette.of(context);
    final parsed = parseMessageContent(
      text,
      palette: pal,
      textColor: textColor,
      fontScale: fontScale,
      roleplayItalic: roleplayItalic,
    );
    final baseStyle = bodyStyle(
      context,
      color: textColor ?? pal.ink,
    ).apply(fontSizeFactor: fontScale);

    Widget menu(BuildContext context, EditableTextState state) {
      final value = state.textEditingValue;
      final selectedQuote = resolveSelectedQuoteSource(
        text,
        parsed,
        value.selection,
        renderedText: value.text,
      );
      return AdaptiveTextSelectionToolbar.buttonItems(
        anchors: state.contextMenuAnchors,
        buttonItems: [
          if (onQuote != null && selectedQuote != null)
            ContextMenuButtonItem(
              label: '引用选中内容',
              onPressed: () {
                state.hideToolbar();
                onQuote(selectedQuote);
              },
            ),
          if (onQuote != null && selectedQuote == null)
            ContextMenuButtonItem(
              label: '引用整条消息',
              onPressed: () {
                state.hideToolbar();
                onQuote(text);
              },
            ),
          ...state.contextMenuButtonItems,
        ],
      );
    }

    if (parsed.spans.isEmpty) {
      return SelectableText(text, style: baseStyle, contextMenuBuilder: menu);
    }
    return SelectableText.rich(
      TextSpan(style: baseStyle, children: parsed.spans),
      contextMenuBuilder: menu,
    );
  },
);
