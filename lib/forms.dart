import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'silky_chibi.dart';
import 'store.dart';
import 'theme.dart';

String? checkText(String? value, int max, {bool required = false}) {
  final text = value?.trim() ?? '';
  if (text.isEmpty && required) return '此项必填';
  if (text.length > max) return '最多输入 $max 个字符';
  return null;
}

Future<bool> confirmAction(
  BuildContext context,
  String title,
  String detail, {
  String action = '删除',
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: SizedBox(width: 350, child: Text(detail)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: dangerSolid,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

class FormDialog extends StatelessWidget {
  const FormDialog({
    super.key,
    required this.title,
    required this.body,
    required this.actions,
    this.titleIcon,
    this.eyebrow,
    this.width = 560,
    this.locked = false,
    this.scrollBody = true,
  });
  final String title;
  final String? eyebrow;
  final IconData? titleIcon;
  final Widget body;
  final List<Widget> actions;
  final double width;
  final bool locked;
  final bool scrollBody;

  @override
  Widget build(BuildContext context) {
    final pal = CompanionPalette.of(context);
    final compact = !scrollBody && MediaQuery.sizeOf(context).height < 700;
    final still =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.sizeOf(context).width < 720;
    final card = Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: EdgeInsets.all(compact ? 14 : 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: pal.hairlineStrong),
            boxShadow: pal.isDark
                ? [
                    const BoxShadow(
                      color: Color(0x8A010512),
                      blurRadius: 42,
                      spreadRadius: 2,
                      offset: Offset(0, 16),
                    ),
                    BoxShadow(
                      color: pal.accentBright.withValues(alpha: 0.14),
                      blurRadius: 28,
                      offset: const Offset(0, -2),
                    ),
                  ]
                : [
                    BoxShadow(
                      color: pal.shadowColor.withValues(alpha: 0.14),
                      blurRadius: 44,
                      spreadRadius: 1,
                      offset: const Offset(0, 18),
                    ),
                    BoxShadow(
                      color: pal.shadowColor.withValues(alpha: 0.05),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    ),
                  ],
          ),
          child: Material(
            color: pal.modalSurface,
            clipBehavior: Clip.antiAlias,
            borderRadius: BorderRadius.circular(22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: pal.isDark
                          ? [
                              pal.accent.withValues(alpha: 0.12),
                              Colors.transparent,
                            ]
                          : [
                              pal.ambientOrbA.withValues(alpha: 0.28),
                              pal.modalSurface,
                            ],
                    ),
                  ),
                  padding: EdgeInsets.fromLTRB(
                    24,
                    compact ? 12 : 20,
                    14,
                    compact ? 10 : 14,
                  ),
                  child: Row(
                    children: [
                      if (titleIcon != null) ...[
                        Container(
                          width: 36,
                          height: 36,
                          decoration: glassCard(
                            color: pal.selectedFill,
                            radius: 12,
                            edge: pal.hairline,
                          ),
                          child: Icon(titleIcon, color: pal.accent, size: 18),
                        ),
                        const SizedBox(width: 12),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (eyebrow != null) ...[
                              editorialEyebrow(eyebrow!, color: pal.accent),
                              const SizedBox(height: 3),
                            ],
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.2,
                                color: pal.ink,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: locked ? null : () => Navigator.pop(context),
                        icon: const Icon(LucideIcons.x),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: pal.hairline),
                Flexible(
                  child: scrollBody
                      ? SingleChildScrollView(
                          padding: const EdgeInsets.all(24),
                          child: body,
                        )
                      : Padding(
                          padding: EdgeInsets.all(compact ? 16 : 24),
                          child: body,
                        ),
                ),
                Divider(height: 1, color: pal.hairline),
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: compact ? 10 : 14,
                  ),
                  child: OverflowBar(
                    alignment: MainAxisAlignment.end,
                    spacing: 8,
                    overflowSpacing: 8,
                    children: actions,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return PopScope(
      canPop: !locked,
      child: still
          ? card
          : BackdropFilter(
              filter: ui.ImageFilter.blur(sigmaX: 11, sigmaY: 11),
              child: card,
            ),
    );
  }
}

class PartnerAvatar extends StatelessWidget {
  const PartnerAvatar(
    this.store,
    this.partner, {
    this.bytes,
    this.size = 42,
    this.showRing = true,
    this.stageGlow = false,
    super.key,
  });
  final Store store;
  final Record? partner;
  final Uint8List? bytes;
  final double size;
  final bool showRing;
  final bool stageGlow;
  @override
  Widget build(BuildContext context) {
    final path = partner?['avatar'] as String?;
    final name = partner?['name'] as String?;
    final fallback = name == null || name.isEmpty
        ? Icon(LucideIcons.userRound, color: accent, size: size * .46)
        : Text(
            name.characters.first,
            style: TextStyle(
              color: const Color(0xF0F5FAFF),
              fontWeight: FontWeight.w500,
              fontSize: size * .36,
              shadows: const [Shadow(color: Color(0x55040A18), blurRadius: 6)],
            ),
          );
    final defaultArt = (bytes == null && path == null && name != null)
        ? defaultFanartAvatarAsset(name)
        : null;
    final image = bytes != null
        ? Image.memory(
            bytes!,
            width: size,
            height: size,
            fit: BoxFit.cover,
            cacheWidth: (size * 2).ceil(),
            errorBuilder: (_, _, _) => Center(child: fallback),
          )
        : path != null
        ? Image.file(
            store.avatarFile(path),
            width: size,
            height: size,
            fit: BoxFit.cover,
            cacheWidth: (size * 2).ceil(),
            errorBuilder: (_, _, _) => Center(child: fallback),
          )
        : defaultArt != null
        ? Image.asset(
            defaultArt,
            width: size,
            height: size,
            fit: BoxFit.cover,
            alignment: const Alignment(0, -0.25),
            cacheWidth: (size * 2).ceil(),
            errorBuilder: (_, _, _) => Center(child: fallback),
          )
        : fallback;
    if (!showRing) {
      return SizedBox.square(dimension: size, child: Center(child: image));
    }
    final colors = const [
      [Color(0xFF476396), Color(0xFF1F2D4E)],
      [Color(0xFF685B9C), Color(0xFF2D254B)],
      [Color(0xFF3A7A86), Color(0xFF173647)],
      [Color(0xFF945F64), Color(0xFF3F2840)],
      [Color(0xFF4B64A6), Color(0xFF262D5E)],
    ][(partner?['id'] as int? ?? 0) % 5];
    final corners = BorderRadius.circular(size / 2);
    final ring = DecoratedBox(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0x66E6F4FF), Color(0x288CD8FF), Color(0x16FFFFFF)],
        ),
        borderRadius: corners,
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: stageGlow ? .30 : .10),
            blurRadius: stageGlow ? size * .42 : size * .22,
          ),
          if (stageGlow)
            BoxShadow(
              color: lavender.withValues(alpha: .16),
              blurRadius: size * .65,
              offset: Offset(0, size * .08),
            ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(1.1),
        child: ClipRRect(
          borderRadius: corners,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: colors,
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            child: SizedBox.square(
              dimension: size - 2.2,
              child: Center(child: image),
            ),
          ),
        ),
      ),
    );
    if (!stageGlow) return ring;
    return Stack(
      alignment: Alignment.center,
      clipBehavior: Clip.none,
      children: [
        IgnorePointer(
          child: Container(
            width: size * 1.65,
            height: size * 1.65,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: [
                  accent.withValues(alpha: .20),
                  lavender.withValues(alpha: .07),
                  Colors.transparent,
                ],
                stops: const [0, .52, 1],
              ),
            ),
          ),
        ),
        ring,
      ],
    );
  }
}

class PartnerForm extends StatefulWidget {
  const PartnerForm(this.store, {this.partner, super.key});
  final Store store;
  final Record? partner;
  @override
  State<PartnerForm> createState() => _PartnerFormState();
}

class _PartnerFormState extends State<PartnerForm> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(
    text: widget.partner?['name'] as String?,
  );
  late final _description = TextEditingController(
    text: widget.partner == null
        ? ''
        : personaDescription(persona(widget.partner!)),
  );
  Uint8List? _avatar;
  bool _remove = false;
  bool _picking = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    setState(() {
      _picking = true;
      _error = null;
    });
    try {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(label: '图片', extensions: ['png', 'jpg', 'jpeg', 'webp']),
        ],
      );
      if (file == null) return;
      if (await file.length() > 10 * 1024 * 1024) throw const FormatException();
      final bytes = await file.readAsBytes();
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 96,
        targetHeight: 96,
      );
      try {
        final frame = await codec.getNextFrame();
        frame.image.dispose();
      } finally {
        codec.dispose();
      }
      if (mounted) {
        setState(() {
          _avatar = bytes;
          _remove = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _error = '请选择可以读取且小于 10 MB 的图片。');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    try {
      final id = widget.store.savePartner(
        widget.partner?['id'] as int?,
        {'name': _name.text, 'description': _description.text},
        avatar: _avatar,
        removeAvatar: _remove,
      );
      Navigator.pop(context, id);
    } catch (_) {
      setState(() => _error = '无法保存伙伴，请检查本地磁盘或图片。');
    }
  }

  @override
  Widget build(BuildContext context) => FormDialog(
    title: widget.partner == null ? '创建伙伴' : '编辑伙伴',
    titleIcon: LucideIcons.userRound,
    width: 620,
    body: Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              PartnerAvatar(
                widget.store,
                _remove ? null : widget.partner,
                bytes: _avatar,
                size: 60,
              ),
              const SizedBox(width: 14),
              OutlinedButton.icon(
                onPressed: _picking ? null : _pick,
                icon: const Icon(LucideIcons.image, size: 18),
                label: const Text('选择头像'),
              ),
              if (_avatar != null ||
                  (!_remove && widget.partner?['avatar'] != null))
                TextButton(
                  onPressed: () => setState(() {
                    _avatar = null;
                    _remove = true;
                  }),
                  child: const Text('移除'),
                ),
            ],
          ),
          const SizedBox(height: 22),
          TextFormField(
            controller: _name,
            decoration: const InputDecoration(labelText: '伙伴名称 *'),
            validator: (value) =>
                checkText(value, maxPersonaNameLength, required: true),
          ),
          const SizedBox(height: 13),
          TextFormField(
            controller: _description,
            minLines: MediaQuery.sizeOf(context).height < 700 ? 4 : 7,
            maxLines: 12,
            decoration: const InputDecoration(
              labelText: '人设描述 *',
              alignLabelWithHint: true,
              hintText: '把性格、背景、关系、说话风格和示例对话等一起写在这里。',
              helperText: '想让伙伴先打招呼，可以另起一行写「开场白：晚上好」。',
              helperMaxLines: 2,
            ),
            validator: (value) {
              if ((value?.length ?? 0) > maxPersonaDescriptionLength) {
                return '最多输入 $maxPersonaDescriptionLength 个字符';
              }
              return checkText(
                value,
                maxPersonaDescriptionLength,
                required: true,
              );
            },
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: _picking ? null : _save,
        child: const Text('保存伙伴'),
      ),
    ],
  );
}
