import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import 'contracts/m1_chat_contract.dart';
import 'forms.dart';
import 'theme.dart';

/// Explicit confirmation returned by [showMessageImpactDialog].
///
/// Closing or cancelling the dialog returns `null` (never an implicit `keep`).
class MessageActionConfirmation {
  const MessageActionConfirmation({this.linkedPlanAction, this.editedUserBody});

  /// Guaranteed non-null when `impact.linkedPlans` is non-empty.
  final PlanResolution? linkedPlanAction;

  /// Guaranteed non-empty trimmed text when `impact.kind == editTurn`.
  final String? editedUserBody;
}

/// Opens the Starlight-glass impact preview dialog for either paired latest-turn
/// editing or single-message deletion.
///
/// Returns `null` when the user cancels or dismisses the dialog.
Future<MessageActionConfirmation?> showMessageImpactDialog(
  BuildContext context, {
  required MessageImpact impact,
  String? initialUserBody,
  String? staleNotice,
}) => showDialog<MessageActionConfirmation>(
  context: context,
  builder: (context) => _MessageImpactDialog(
    impact: impact,
    initialUserBody: initialUserBody,
    staleNotice: staleNotice,
  ),
);

class _MessageImpactDialog extends StatefulWidget {
  const _MessageImpactDialog({
    required this.impact,
    this.initialUserBody,
    this.staleNotice,
  });

  final MessageImpact impact;
  final String? initialUserBody;
  final String? staleNotice;

  @override
  State<_MessageImpactDialog> createState() => _MessageImpactDialogState();
}

class _MessageImpactDialogState extends State<_MessageImpactDialog> {
  late final TextEditingController _editor;
  PlanResolution? _planChoice;

  bool get _isEdit => widget.impact.kind == MessageImpactKind.editTurn;
  bool get _needsPlanChoice => widget.impact.linkedPlans.isNotEmpty;

  bool get _canSubmit {
    if (_needsPlanChoice && _planChoice == null) return false;
    if (_isEdit) {
      final trimmed = _editor.text.trim();
      if (trimmed.isEmpty) return false;
      if (widget.initialUserBody != null &&
          trimmed == widget.initialUserBody!.trim()) {
        return false;
      }
    }
    return true;
  }

  @override
  void initState() {
    super.initState();
    _editor = TextEditingController(text: widget.initialUserBody ?? '');
  }

  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final impact = widget.impact;
    return FormDialog(
      eyebrow: _isEdit ? '影响预览 · 成对编辑' : '影响预览 · 单条删除',
      title: _isEdit ? '编辑本轮提问并重新生成回复' : '删除这条消息',
      titleIcon: _isEdit ? LucideIcons.pencilLine : LucideIcons.trash2,
      width: 540,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.staleNotice != null) ...[
            _NoticeCard(
              icon: LucideIcons.refreshCw,
              accentColor: warmGold,
              title: '内容已变化，请重新确认',
              detail: widget.staleNotice!,
            ),
            const SizedBox(height: 12),
          ],
          if (_isEdit) ...[
            Text('修改后的内容', style: captionStyle(context)),
            const SizedBox(height: 6),
            TextField(
              controller: _editor,
              minLines: 1,
              maxLines: 4,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(hintText: '输入修改后的消息内容…'),
            ),
            const SizedBox(height: 6),
            Text(
              '确认后将基于新提问生成纯文本回复；失败或取消时原问答完整保留，成功后替换本轮答句并清空旧版本，不重放工具、记忆或提醒。',
              style: captionStyle(context),
            ),
            const SizedBox(height: 10),
          ],
          if (impact.linkedPlans.isNotEmpty) ...[
            _NoticeCard(
              icon: LucideIcons.calendarClock,
              accentColor: warmGold,
              title: '检测到关联主动计划（请明确选择去留）',
              detail:
                  '系统不会静默改期，请手动决定以下 ${impact.linkedPlans.length} 条计划：\n'
                  '${impact.linkedPlans.map((p) => '· [${p.dueLabel}] ${p.body}').join('\n')}',
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: _ChoiceTile(
                    selected: _planChoice == PlanResolution.keep,
                    icon: LucideIcons.checkCircle2,
                    label: '保留原计划',
                    sublabel: '维持原状态（含启用/待确认/已暂停）',
                    onTap: () =>
                        setState(() => _planChoice = PlanResolution.keep),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _ChoiceTile(
                    selected: _planChoice == PlanResolution.cancel,
                    icon: LucideIcons.xCircle,
                    label: '取消关联计划',
                    sublabel: '取消后可稍后重新约定',
                    onTap: () =>
                        setState(() => _planChoice = PlanResolution.cancel),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
          ],
          if (!impact.hasAnyImpact)
            _NoticeCard(
              icon: LucideIcons.shieldCheck,
              accentColor: CompanionPalette.of(context).accent,
              title: '无关联引用或计划受影响',
              detail: _isEdit
                  ? '此轮问答未被其他消息引用，也没有关联的主动计划或共享记忆副本。'
                  : '删除后仅移除本条消息，不影响草稿、队列或长期记忆。',
            ),
          if (impact.hasQuoteImpact) ...[
            _NoticeCard(
              icon: LucideIcons.quote,
              accentColor: CompanionPalette.of(context).accent,
              title: '引用影响',
              detail: _quoteSummary(impact),
            ),
            const SizedBox(height: 8),
          ],
          if (impact.turnMemories.isNotEmpty) ...[
            _NoticeCard(
              icon: LucideIcons.sparkles,
              accentColor: const Color(0xFF91E5D2),
              title: '本轮关联记忆（${impact.turnMemories.length} 条）',
              detail:
                  '操作不会自动删除已有记忆，可稍后在记忆库核对：\n'
                  '${impact.turnMemories.map((m) => '· ${m.label.isEmpty ? m.body : "${m.label}：${m.body}"}').join('\n')}',
            ),
            const SizedBox(height: 8),
          ],
          if (impact.sharedCopies.isNotEmpty)
            _NoticeCard(
              icon: LucideIcons.lock,
              accentColor: warmGold,
              title: '共享总记忆副本独立保留（${impact.sharedCopies.length} 条）',
              detail:
                  '已提升至共享总记忆的副本绝不会随本次操作联动删除：\n'
                  '${impact.sharedCopies.map((c) => '· ${c.label.isEmpty ? c.body : "${c.label}：${c.body}"}').join('\n')}',
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          style: _isEdit
              ? primaryPill
              : FilledButton.styleFrom(
                  backgroundColor: dangerSolid,
                  foregroundColor: Colors.white,
                  shape: const StadiumBorder(),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 11,
                  ),
                ),
          onPressed: _canSubmit
              ? () => Navigator.pop(
                  context,
                  MessageActionConfirmation(
                    linkedPlanAction: _planChoice,
                    editedUserBody: _isEdit ? _editor.text.trim() : null,
                  ),
                )
              : null,
          child: Text(_isEdit ? '确认并重新生成' : '确认删除'),
        ),
      ],
    );
  }

  String _quoteSummary(MessageImpact impact) {
    final parts = <String>[];
    if (impact.quotedByHistoryCount > 0) {
      parts.add('${impact.quotedByHistoryCount} 条历史回复中的引用将显示为「原消息已删除」且不再送模');
    }
    if (impact.referencedByDraft) {
      parts.add('当前草稿的失效引用会被清除，草稿正文完整保留');
    }
    if (impact.referencedByOutboxCount > 0) {
      parts.add(
        '排队队列中 ${impact.referencedByOutboxCount} 条消息的失效引用会被清除，排队正文完整保留',
      );
    }
    return parts.join('；');
  }
}

class _NoticeCard extends StatelessWidget {
  const _NoticeCard({
    required this.icon,
    required this.accentColor,
    required this.title,
    required this.detail,
  });

  final IconData icon;
  final Color accentColor;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: CompanionPalette.of(context).cardGlass,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: accentColor.withValues(alpha: 0.28)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(icon, size: 16, color: accentColor),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: CompanionPalette.of(context).ink,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                detail,
                style: TextStyle(
                  color: CompanionPalette.of(context).muted,
                  fontSize: 12.5,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _ChoiceTile extends StatelessWidget {
  const _ChoiceTile({
    required this.selected,
    required this.icon,
    required this.label,
    required this.sublabel,
    required this.onTap,
  });

  final bool selected;
  final IconData icon;
  final String label;
  final String sublabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: selected
        ? CompanionPalette.of(context).hoverFill
        : CompanionPalette.of(context).cardGlass,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(
        color: selected
            ? CompanionPalette.of(context).accent
            : CompanionPalette.of(context).whisperRim,
        width: selected ? 1.3 : 1,
      ),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Icon(
              icon,
              size: 17,
              color: selected
                  ? CompanionPalette.of(context).accent
                  : CompanionPalette.of(context).muted,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      color: CompanionPalette.of(context).ink,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    sublabel,
                    style: TextStyle(
                      color: CompanionPalette.of(context).muted,
                      fontSize: 11.5,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
