import 'dart:async';

import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'bridge.dart';
import 'forms.dart';
import 'store.dart';
import 'theme.dart';

class VoicePanel extends StatefulWidget {
  const VoicePanel(this.device, {super.key});
  final DeviceSession device;
  @override
  State<VoicePanel> createState() => _VoicePanelState();
}

class _VoicePanelState extends State<VoicePanel> with WidgetsBindingObserver {
  final draft = TextEditingController();
  final keyFocus = FocusNode();
  final pressed = Completer<void>(), released = Completer<void>();
  Timer? timer;
  int? pointer;
  int seconds = 0;
  bool ready = false, done = false;
  String status = '准备本地识别器，尚未录音';
  bool get listening => pointer != null;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) start();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && listening) cancel();
  }

  void cancel() {
    widget.device.stop();
    timer?.cancel();
    if (mounted) {
      setState(() {
        pointer = null;
        ready = false;
        status = '录音已取消。仍可用文字聊天。';
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    widget.device.stop();
    keyFocus.dispose();
    draft.dispose();
    super.dispose();
  }

  Future<void> start() async {
    try {
      final text = await widget.device.dictate(
        ready: (language) {
          if (!mounted) return;
          setState(() {
            ready = true;
            status = '本机识别 · $language';
          });
          keyFocus.requestFocus();
        },
        pressed: pressed.future,
        released: released.future,
        recording: () {
          if (!mounted || !listening) return;
          setState(() => status = '正在录音');
          timer = Timer.periodic(const Duration(seconds: 1), (t) {
            if (t.tick >= 44) {
              finish();
              return;
            }
            setState(() => seconds = t.tick);
          });
        },
      );
      if (!mounted || !widget.device.valid) return;
      draft.text = text;
      status = '识别完成，请核对后放入聊天草稿。';
      done = true;
    } catch (e) {
      if (mounted) status = e is DeviceFailure ? e.message : '语音识别失败，仍可使用文字输入。';
    } finally {
      timer?.cancel();
      if (mounted) {
        setState(() {
          ready = false;
          pointer = null;
        });
      }
    }
  }

  void begin(int id) {
    if (!ready || pressed.isCompleted || !widget.device.valid) return;
    setState(() {
      pointer = id;
      status = '正在启动录音';
    });
    pressed.complete();
  }

  void finish() {
    if (!listening || released.isCompleted) return;
    timer?.cancel();
    setState(() {
      ready = false;
      pointer = null;
      status = '已松开，正在本机识别…';
    });
    released.complete();
  }

  @override
  Widget build(BuildContext context) {
    final color = listening ? const Color(0xFFFF998F) : accent;
    return FormDialog(
      title: '按住说话',
      titleIcon: LucideIcons.mic,
      width: 460,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            '音频仅在本机处理，不存档。松开或最长 44 秒自动停止。只有发送草稿后，文字才会交给模型。',
            style: caption,
          ),
          const SizedBox(height: 20),
          if (ready)
            Center(
              child: KeyboardListener(
                focusNode: keyFocus,
                autofocus: true,
                onKeyEvent: (e) {
                  if (e.logicalKey != LogicalKeyboardKey.space) return;
                  if (e is KeyDownEvent) begin(-1);
                  if (e is KeyUpEvent && pointer == -1) finish();
                },
                child: Semantics(
                  label: '按住鼠标左键或空格说话，松开停止',
                  button: true,
                  child: Listener(
                    onPointerDown: (e) {
                      if (e.buttons == 1) begin(e.pointer);
                    },
                    onPointerUp: (e) {
                      if (e.pointer == pointer) finish();
                    },
                    onPointerCancel: (e) {
                      if (e.pointer == pointer) cancel();
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      width: 94,
                      height: 94,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: color.withValues(alpha: .66),
                          width: 1.2,
                        ),
                        gradient: RadialGradient(
                          colors: [
                            color.withValues(alpha: listening ? .28 : .13),
                            cardGlass,
                          ],
                        ),
                        boxShadow: [
                          if (listening)
                            BoxShadow(
                              color: color.withValues(alpha: .12),
                              spreadRadius: 8,
                            ),
                          BoxShadow(
                            color: color.withValues(
                              alpha: listening ? 0.36 : 0.14,
                            ),
                            blurRadius: 28,
                            spreadRadius: 4,
                          ),
                        ],
                      ),
                      child: Icon(
                        listening ? LucideIcons.audioLines : LucideIcons.mic,
                        size: 34,
                        color: color,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          const SizedBox(height: 14),
          Semantics(
            liveRegion: true,
            child: Text(
              listening
                  ? '$status   00:${seconds.toString().padLeft(2, '0')}'
                  : status,
              textAlign: TextAlign.center,
              style: TextStyle(color: color, fontSize: 15),
            ),
          ),
          if (ready && !listening)
            const Text(
              '按住上方按钮或空格开始',
              textAlign: TextAlign.center,
              style: caption,
            ),
          if (done) ...[
            const SizedBox(height: 16),
            TextField(
              controller: draft,
              minLines: 3,
              maxLines: 7,
              decoration: const InputDecoration(labelText: '识别文字'),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () {
            widget.device.stop();
            Navigator.pop(context);
          },
          child: const Text('取消'),
        ),
        if (listening)
          FilledButton.icon(
            onPressed: finish,
            icon: const Icon(LucideIcons.square, size: 15),
            label: const Text('停止'),
          ),
        if (done)
          FilledButton(
            onPressed: () {
              if (draft.text.trim().isNotEmpty) {
                Navigator.pop(context, draft.text.trim());
              }
            },
            child: const Text('放入草稿'),
          ),
      ],
    );
  }
}
