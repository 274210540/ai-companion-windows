import 'dart:async';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

import 'chat.dart';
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
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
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
              Padding(
                padding: EdgeInsets.fromLTRB(
                  24,
                  compact ? 9 : 17,
                  12,
                  compact ? 7 : 12,
                ),
                child: Row(
                  children: [
                    if (titleIcon != null) ...[
                      Icon(titleIcon, color: accent, size: 22),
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
                      icon: const Icon(Icons.close),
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
    super.key,
  });
  final Store store;
  final Record? partner;
  final Uint8List? bytes;
  final double size;
  @override
  Widget build(BuildContext context) {
    final path = partner?['avatar'] as String?;
    final name = partner?['name'] as String?;
    final fallback = name == null || name.isEmpty
        ? Icon(Icons.person_outline_rounded, color: accent, size: size * .5)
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
        border: Border.all(color: colors.first.withValues(alpha: .8)),
        borderRadius: corners,
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: .13),
            blurRadius: size * .20,
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(1.5),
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
              dimension: size - 3,
              child: Center(child: image),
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
    titleIcon: Icons.person_outline_rounded,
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
                icon: const Icon(Icons.image_outlined, size: 18),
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

const vault = FlutterSecureStorage();
const showSavedModels = -2;
const _customProvider = '自定义';
const _providers = <String, (String, List<String>)>{
  'DeepSeek': (
    'https://api.deepseek.com',
    ['deepseek-flash', 'deepseek-v4-pro'],
  ),
  'OpenAI': ('https://api.openai.com/v1', ['gpt-6-luna', 'gpt-6.2-sol']),
  '阿里云百炼（中国）': (
    'https://dashscope.aliyuncs.com/compatible-mode/v1',
    ['qwen-plus', 'qwen4-max'],
  ),
  '硅基流动（中国）': (
    'https://api.siliconflow.cn/v1',
    ['deepseek-ai/DeepSeek-V4-Flash'],
  ),
};

String? _providerFor(String? base) {
  if (base == null) return null;
  final normalized = base.trim().replaceAll(RegExp(r'/+$'), '');
  if (normalized == 'https://api.deepseek.com/v1') return 'DeepSeek';
  return _providers.entries
          .where((entry) => entry.value.$1 == normalized)
          .firstOrNull
          ?.key ??
      _customProvider;
}

class ModelPicker extends StatefulWidget {
  const ModelPicker(this.store, this.client, this.modelId, {super.key});
  final Store store;
  final ChatClient client;
  final int? modelId;
  @override
  State<ModelPicker> createState() => _ModelPickerState();
}

class _ModelPickerState extends State<ModelPicker> {
  late int? _selected = widget.modelId;

  Future<void> _edit([Record? model]) async {
    final id = await showDialog<int>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ModelForm(widget.store, widget.client, model: model),
    );
    if (!mounted || id == null) return;
    if (model == null) {
      Navigator.pop(context, id);
    } else {
      setState(() => _selected = id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final models = widget.store.models();
    return FormDialog(
      title: '模型设置',
      titleIcon: Icons.tune_rounded,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('选择当前伙伴使用的模型。', style: TextStyle(color: muted)),
          const SizedBox(height: 10),
          for (final model in models)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                _selected == model['id']
                    ? Icons.radio_button_checked
                    : Icons.radio_button_off,
                color: accent,
              ),
              title: Text(model['name'] as String),
              subtitle: Text(
                model['model'] as String,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => setState(() => _selected = model['id'] as int),
              trailing: IconButton(
                tooltip: '编辑配置',
                onPressed: () => _edit(model),
                icon: const Icon(Icons.edit_outlined),
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _edit,
              icon: const Icon(Icons.add),
              label: const Text('新增模型配置'),
            ),
          ),
        ],
      ),
      actions: [
        if (widget.modelId != null)
          TextButton(
            onPressed: () => Navigator.pop(context, -1),
            child: const Text('解除配置'),
          ),
        FilledButton(
          onPressed: _selected == null
              ? null
              : () => Navigator.pop(context, _selected),
          child: const Text('使用此配置'),
        ),
      ],
    );
  }
}

class ModelForm extends StatefulWidget {
  const ModelForm(
    this.store,
    this.client, {
    this.model,
    this.canSwitch = false,
    super.key,
  });
  final Store store;
  final ChatClient client;
  final Record? model;
  final bool canSwitch;
  @override
  State<ModelForm> createState() => _ModelFormState();
}

class _ModelFormState extends State<ModelForm> {
  final _form = GlobalKey<FormState>();
  late final _oldBase = widget.model?['base'] as String?;
  late final _oldProvider = _providerFor(_oldBase);
  late String? _provider = _oldProvider;
  late final _base = TextEditingController(
    text: _oldProvider == _customProvider ? _oldBase : null,
  );
  late final _model = TextEditingController(
    text: widget.model?['model'] as String?,
  );
  final _key = TextEditingController();
  bool _busy = false;
  bool _success = false;
  bool _revealKey = false;
  String? _status;

  @override
  void dispose() {
    for (final field in [_base, _model, _key]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _submit({required bool test}) async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _status = null;
      _success = false;
    });
    final oldRef = widget.model?['secret_ref'] as String?;
    String? newRef;
    try {
      final provider = _provider!;
      final base = provider == _customProvider
          ? _base.text.trim()
          : provider == _oldProvider
          ? _oldBase!
          : _providers[provider]!.$1;
      final target = completionUrl(base, allowLoopback: kDebugMode);
      final sameTarget =
          _oldBase != null &&
          completionUrl(_oldBase, allowLoopback: true) == target;
      final typed = _key.text.trim();
      var secret = typed;
      if (typed.isEmpty && oldRef != null) {
        if (!sameTarget) {
          throw const ChatProblem('auth', '服务地址已更换，请重新填写该服务的 API Key。');
        }
        secret = await vault.read(key: oldRef) ?? '';
      }
      if (secret.isEmpty && target.scheme == 'https') {
        throw const ChatProblem('auth', '请填写 API Key。');
      }
      if (test) {
        await widget.client
            .stream(
              base: base,
              model: _model.text.trim(),
              secret: secret,
              messages: const [
                {'role': 'user', 'content': '请回复“连接成功”。'},
              ],
            )
            .drain<void>();
        if (mounted) {
          setState(() {
            _status = '连接成功，已收到流式回复。';
            _success = true;
          });
        }
      } else {
        final reference = oldRef == null || typed.isNotEmpty
            ? newReference()
            : oldRef;
        if (reference != oldRef && secret.isNotEmpty) {
          newRef = reference;
          await vault.write(key: reference, value: secret);
        }
        final id = widget.store.saveModel(
          widget.model?['id'] as int?,
          sameTarget ? widget.model!['name'] as String : provider,
          base,
          _model.text,
          sameTarget
              ? widget.model!['window'] as int
              : provider == _customProvider
              ? 8192
              : 65536,
          reference,
        );
        newRef = null;
        if (oldRef != null && reference != oldRef) {
          unawaited(_deleteKey(oldRef));
        }
        if (mounted) Navigator.pop(context, id);
      }
    } on ChatProblem catch (error) {
      if (mounted) setState(() => _status = error.message);
    } catch (_) {
      if (newRef != null) await _deleteKey(newRef);
      if (mounted) setState(() => _status = '无法访问系统安全存储或保存配置，请检查应用权限。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteKey(String reference) async {
    try {
      await vault.delete(key: reference);
    } catch (_) {
      // The saved configuration has already moved to its new reference.
    }
  }

  @override
  Widget build(BuildContext context) {
    final models = _providers[_provider]?.$2 ?? const <String>[];
    return FormDialog(
      title: widget.model == null ? '新增模型配置' : '编辑模型配置',
      titleIcon: Icons.tune_rounded,
      locked: _busy,
      body: Form(
        key: _form,
        onChanged: () {
          if (_status != null) setState(() => _status = null);
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.model != null)
              const Padding(
                padding: EdgeInsets.only(bottom: 16),
                child: Text('修改会影响使用此配置的所有伙伴。', style: caption),
              ),
            DropdownButtonFormField<String>(
              initialValue: _provider,
              decoration: const InputDecoration(
                labelText: '厂商',
                prefixIcon: Icon(Icons.cloud_outlined, size: 19),
              ),
              items: [
                for (final name in [..._providers.keys, _customProvider])
                  DropdownMenuItem(value: name, child: Text(name)),
              ],
              onChanged: _busy
                  ? null
                  : (value) {
                      if (value == _provider) return;
                      if (_provider != null) {
                        _model.clear();
                        _key.clear();
                      }
                      setState(() {
                        _provider = value;
                        _revealKey = false;
                        _status = null;
                      });
                    },
              validator: (value) => value == null ? '请选择厂商' : null,
            ),
            if (_provider == _customProvider) ...[
              const SizedBox(height: 12),
              TextFormField(
                key: const ValueKey('custom-api-base'),
                enabled: !_busy,
                controller: _base,
                decoration: const InputDecoration(
                  labelText: 'API Base URL',
                  hintText: 'https://api.example.com/v1',
                ),
                validator: (value) {
                  final invalidLength = checkText(value, 2048, required: true);
                  if (invalidLength != null) return invalidLength;
                  try {
                    completionUrl(value!, allowLoopback: kDebugMode);
                  } on ChatProblem catch (error) {
                    return error.message;
                  }
                  return null;
                },
              ),
            ],
            const SizedBox(height: 12),
            TextFormField(
              key: const ValueKey('model-id'),
              enabled: !_busy,
              controller: _model,
              decoration: InputDecoration(
                labelText: '模型',
                prefixIcon: const Icon(Icons.auto_awesome_outlined, size: 19),
                hintText: models.isEmpty ? '填写厂商提供的模型标识' : models.first,
                suffixIcon: models.isEmpty
                    ? null
                    : PopupMenuButton<String>(
                        tooltip: '选择常用模型',
                        enabled: !_busy,
                        icon: const Icon(Icons.arrow_drop_down),
                        onSelected: (model) => setState(() {
                          _model.text = model;
                          _status = null;
                        }),
                        itemBuilder: (_) => [
                          for (final model in models)
                            PopupMenuItem(value: model, child: Text(model)),
                        ],
                      ),
              ),
              validator: (v) => checkText(v, 160, required: true),
            ),
            const SizedBox(height: 12),
            TextFormField(
              key: const ValueKey('api-key'),
              enabled: !_busy,
              controller: _key,
              obscureText: !_revealKey,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'API Key',
                prefixIcon: const Icon(Icons.key_rounded, size: 19),
                suffixIcon: IconButton(
                  tooltip: _revealKey ? '隐藏密钥' : '显示本次输入的密钥',
                  onPressed: () => setState(() => _revealKey = !_revealKey),
                  icon: Icon(
                    _revealKey
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                    size: 19,
                  ),
                ),
                helperText: widget.model == null || _provider != _oldProvider
                    ? '存入 Windows 安全存储'
                    : '服务地址相同时，留空保留当前密钥',
              ),
              validator: (value) =>
                  validSecret(value?.trim() ?? '') ? null : '请检查密钥字符和长度',
            ),
            const Padding(
              padding: EdgeInsets.only(top: 15),
              child: Text(
                '聊天会发送人设、当前消息、部分历史及匹配的已确认记忆。测试连接只发送一条测试消息。',
                style: caption,
              ),
            ),
            if (_busy)
              const Padding(
                padding: EdgeInsets.only(top: 18),
                child: LinearProgressIndicator(),
              ),
            if (_status != null)
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: Text(
                  _status!,
                  style: TextStyle(
                    color: _success
                        ? accent
                        : Theme.of(context).colorScheme.error,
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        if (widget.canSwitch)
          TextButton(
            onPressed: _busy
                ? null
                : () => Navigator.pop(context, showSavedModels),
            child: const Text('已有配置'),
          ),
        OutlinedButton(
          onPressed: _busy ? null : () => _submit(test: true),
          child: const Text('测试连接'),
        ),
        FilledButton(
          onPressed: _busy ? null : () => _submit(test: false),
          child: const Text('保存配置'),
        ),
      ],
    );
  }
}
