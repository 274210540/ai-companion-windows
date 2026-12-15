import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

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
    this.width = 560,
    this.locked = false,
    this.scrollBody = true,
  });
  final String title;
  final IconData? titleIcon;
  final Widget body;
  final List<Widget> actions;
  final double width;
  final bool locked;
  final bool scrollBody;

  @override
  Widget build(BuildContext context) {
    final compact = !scrollBody && MediaQuery.sizeOf(context).height < 700;
    return PopScope(
      canPop: !locked,
      child: Dialog(
        insetPadding: EdgeInsets.all(compact ? 14 : 24),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: width),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                decoration: const BoxDecoration(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
                  gradient: LinearGradient(
                    colors: [Color(0x1c689fff), Color(0x03041733)],
                  ),
                ),
                padding: EdgeInsets.fromLTRB(
                  24,
                  compact ? 9 : 17,
                  12,
                  compact ? 7 : 12,
                ),
                child: Row(
                  children: [
                    if (titleIcon != null) ...[
                      Container(
                        width: 34,
                        height: 34,
                        decoration: glassCard(color: glassSelected, radius: 10),
                        child: Icon(titleIcon, color: accent, size: 18),
                      ),
                      const SizedBox(width: 11),
                    ],
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w600,
                          color: ink,
                        ),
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
              const Divider(height: 1),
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
              const Divider(height: 1),
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: compact ? 9 : 13,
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
    super.key,
  });
  final Store store;
  final Record? partner;
  final Uint8List? bytes;
  final double size;
  final bool showRing;
  @override
  Widget build(BuildContext context) {
    final path = partner?['avatar'] as String?;
    final name = partner?['name'] as String?;
    final fallback = name == null || name.isEmpty
        ? Icon(LucideIcons.userRound, color: accent, size: size * .5)
        : Text(
            name.characters.first,
            style: TextStyle(
              color: ink,
              fontWeight: FontWeight.w700,
              fontSize: size * .38,
            ),
          );
    final image = bytes != null
        ? Image.memory(
            bytes!,
            width: size,
            height: size,
            fit: BoxFit.cover,
            cacheWidth: (size * 2).ceil(),
            errorBuilder: (_, _, _) => Center(child: fallback),
          )
        : path == null
        ? fallback
        : Image.file(
            store.avatarFile(path),
            width: size,
            height: size,
            fit: BoxFit.cover,
            cacheWidth: (size * 2).ceil(),
            errorBuilder: (_, _, _) => Center(child: fallback),
          );
    if (!showRing) {
      return SizedBox.square(dimension: size, child: Center(child: image));
    }
    final colors = const [
      [Color(0xff566f9e), Color(0xff2e3c62)],
      [Color(0xff776ba6), Color(0xff43375f)],
      [Color(0xff488889), Color(0xff214659)],
      [Color(0xffad7569), Color(0xff583d56)],
      [Color(0xff536bac), Color(0xff3d427e)],
    ][(partner?['id'] as int? ?? 0) % 5];
    final corners = BorderRadius.circular(size / 2);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: moonRing,
        borderRadius: corners,
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: .13),
            blurRadius: size * .20,
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(1.2),
        child: Container(
          decoration: BoxDecoration(color: canvas, borderRadius: corners),
          padding: const EdgeInsets.all(1.6),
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
                dimension: size - 5.6,
                child: Center(child: image),
              ),
            ),
          ),
        ),
      ),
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
