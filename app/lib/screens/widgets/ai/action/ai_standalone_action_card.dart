import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../config/app_config.dart';
import '../../../../domain/services/ai_action/action_labels.dart';
import '../../../../domain/services/ai_action/proposed_action.dart';
import '../../../../domain/services/ai_action/standalone_action_runner.dart';

/// Confirm card for actions that need no existing order: new orders, saving
/// measurements, adding a customer, a WhatsApp draft. [onConfirm] receives the
/// action with any edits the user made here (picked due dates).
class AiStandaloneActionCard extends StatefulWidget {
  final ProposedAction action;
  final Future<void> Function(ProposedAction edited) onConfirm;
  final void Function(ProposedAction action) onCancel;

  /// Shown on a finished card while the change can still be taken back.
  final Future<void> Function()? onUndo;

  const AiStandaloneActionCard({
    super.key,
    required this.action,
    required this.onConfirm,
    required this.onCancel,
    this.onUndo,
  });

  @override
  State<AiStandaloneActionCard> createState() => _AiStandaloneActionCardState();
}

class _AiStandaloneActionCardState extends State<AiStandaloneActionCard> {
  late List<Map<String, dynamic>> _orders;
  bool _running = false;

  ProposedAction get _action => widget.action;
  bool get _isCreate => _action.kind == ProposedActionKind.createOrders;
  bool get _isMessage => _action.kind == ProposedActionKind.sendMessage;

  @override
  void initState() {
    super.initState();
    _orders = _ordersFrom(_action);
  }

  @override
  void didUpdateWidget(covariant AiStandaloneActionCard old) {
    super.didUpdateWidget(old);
    if (old.action.status != _action.status) _running = false;
    if (old.action.id != _action.id) _orders = _ordersFrom(_action);
  }

  static List<Map<String, dynamic>> _ordersFrom(ProposedAction a) => [
        for (final o in (a.params['orders'] as List?) ?? const [])
          Map<String, dynamic>.from(o as Map),
      ];

  bool get _missingDate => _isCreate && _orders.any((o) => o['dueDate'] == null);

  Future<void> _pickDate(int index) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: today.add(const Duration(days: 7)),
      firstDate: today,
      lastDate: today.add(const Duration(days: 365 * 2)),
      helpText: 'Due date',
    );
    if (picked == null || !mounted) return;
    final iso = DateFormat('yyyy-MM-dd').format(picked);
    setState(() {
      // Offer the same date to every order still without one: the usual case
      // is one pickup day for the whole set.
      for (var i = 0; i < _orders.length; i++) {
        if (i == index || _orders[i]['dueDate'] == null) {
          _orders[i] = {..._orders[i], 'dueDate': iso};
        }
      }
    });
  }

  Future<void> _confirm() async {
    if (_running || _missingDate) return;
    setState(() => _running = true);
    final edited = _isCreate
        ? _action.copyWith(params: {..._action.params, 'orders': _orders})
        : _action;
    await widget.onConfirm(edited);
    if (mounted) setState(() => _running = false);
  }

  Future<void> _undo() async {
    setState(() => _running = true);
    await widget.onUndo?.call();
    if (mounted) setState(() => _running = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = _action.status;
    final done = status == ActionStatus.done;
    final undone = status == ActionStatus.undone;
    final cancelled = status == ActionStatus.cancelled || undone;
    final failed = status == ActionStatus.failed;
    final resolved = done || cancelled;

    final border = failed
        ? scheme.error
        : resolved
            ? scheme.outlineVariant
            : scheme.primary;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(
        top: AppConfig.spacing8,
        left: 16.0 + AppConfig.spacing4,
      ),
      padding: const EdgeInsets.all(AppConfig.spacing12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border, width: 0.8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _header(theme, done: done, cancelled: cancelled),
          const SizedBox(height: AppConfig.spacing8),
          ..._body(theme),
          if (failed && _action.resultMessage != null) ...[
            const SizedBox(height: AppConfig.spacing8),
            Text(_action.resultMessage!,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
          ],
          if (!resolved) ...[
            const SizedBox(height: AppConfig.spacing8),
            _buttons(failed),
          ],
          if (done && widget.onUndo != null)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _running ? null : _undo,
                icon: const Icon(Icons.undo, size: 18),
                label: const Text('Undo'),
              ),
            ),
        ],
      ),
    );
  }

  Widget _header(ThemeData theme, {required bool done, required bool cancelled}) {
    final scheme = theme.colorScheme;
    final icon = done
        ? Icon(Icons.check_circle, size: 18, color: Colors.green.shade600)
        : cancelled
            ? Icon(Icons.cancel_outlined,
                size: 18, color: scheme.onSurfaceVariant)
            : Icon(_isMessage ? Icons.chat_outlined : Icons.bolt,
                size: 18, color: scheme.primary);
    final title = done
        ? (_action.resultMessage ?? '${ActionLabels.changeSummary(_action)} — done.')
        : _action.status == ActionStatus.undone
            ? '${ActionLabels.changeSummary(_action)} — Undone'
            : cancelled
                ? '${ActionLabels.changeSummary(_action)} — Cancelled'
                : ActionLabels.changeSummary(_action);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        icon,
        const SizedBox(width: AppConfig.spacing8),
        Expanded(
          child: Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: done || cancelled ? FontWeight.w500 : FontWeight.w600,
              color: scheme.onSurface,
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _body(ThemeData theme) {
    final p = _action.params;
    final muted = theme.textTheme.bodySmall
        ?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final readOnly = _action.status == ActionStatus.done ||
        _action.status == ActionStatus.cancelled ||
        _action.status == ActionStatus.undone;

    switch (_action.kind) {
      case ProposedActionKind.createOrders:
        return [
          if (p['newCustomer'] != null)
            Padding(
              padding: const EdgeInsets.only(bottom: AppConfig.spacing4),
              child: Text('New customer', style: muted),
            ),
          for (var i = 0; i < _orders.length; i++) _orderRow(theme, i, readOnly),
          if ((p['measurement'] as String?)?.isNotEmpty ?? false)
            Padding(
              padding: const EdgeInsets.only(top: AppConfig.spacing4),
              child: Text('+ measurements', style: muted),
            ),
        ];
      case ProposedActionKind.addMeasurement:
        return [
          Text(
            (p['text'] as String?) ?? '',
            maxLines: 8,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium,
          ),
        ];
      case ProposedActionKind.addCustomer:
        return [
          Text(
            [
              p['name'],
              if (p['phone'] != null) p['phone'],
              if (p['notes'] != null) p['notes'],
            ].join(' · '),
            style: theme.textTheme.bodyMedium,
          ),
        ];
      case ProposedActionKind.sendMessage:
        return [
          Text('To ${p['customerName']} · ${p['phone']}', style: muted),
          const SizedBox(height: AppConfig.spacing4),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppConfig.spacing8),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: SelectableText('${p['message']}',
                style: theme.textTheme.bodyMedium),
          ),
        ];
      default:
        return const [];
    }
  }

  Widget _orderRow(ThemeData theme, int i, bool readOnly) {
    final o = _orders[i];
    final missing = o['dueDate'] == null;
    final line = StandaloneActionRunner.orderLine(o);
    final text = Text(missing ? line.replaceAll(' · no due date', '') : line,
        style: theme.textTheme.bodyMedium);
    if (!missing || readOnly) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: text,
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(child: text),
          const SizedBox(width: AppConfig.spacing8),
          ActionChip(
            avatar: const Icon(Icons.event, size: 16),
            label: const Text('Due date'),
            visualDensity: VisualDensity.compact,
            onPressed: _running ? null : () => _pickDate(i),
          ),
        ],
      ),
    );
  }

  Widget _buttons(bool failed) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        TextButton(
          onPressed: _running ? null : () => widget.onCancel(_action),
          child: Text(_isMessage ? 'Dismiss' : 'Cancel'),
        ),
        const SizedBox(width: AppConfig.spacing8),
        FilledButton.icon(
          onPressed: (_running || _missingDate) ? null : _confirm,
          icon: _running
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(_isMessage ? Icons.open_in_new : Icons.check, size: 18),
          label: Text(_isMessage
              ? 'Open WhatsApp'
              : failed
                  ? 'Try again'
                  : _missingDate
                      ? 'Pick a due date'
                      : 'Save'),
        ),
      ],
    );
  }
}
