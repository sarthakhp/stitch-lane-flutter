import '../../../backend/models/order.dart';
import '../../../backend/models/order_status.dart';
import '../../../backend/repositories/order_repository.dart';
import '../../state/order_state.dart';
import '../order_action_service.dart';
import '../order_service.dart';
import 'action_labels.dart';
import 'proposed_action.dart';

/// Outcome of running a confirmed action — drives the card's result text and
/// the history note. [executedOrderIds] are the orders that changed.
class ActionResult {
  final bool ok;
  final String message;
  final List<String> executedOrderIds;

  /// What a standalone action created, so it can be undone.
  final String? createdCustomerId;
  final String? createdMeasurementId;

  const ActionResult(
    this.ok,
    this.message, {
    this.executedOrderIds = const [],
    this.createdCustomerId,
    this.createdMeasurementId,
  });
}

/// Executes a confirmed [ProposedAction] against the chosen orders. Re-fetches
/// each order first (chat data may be stale) and delegates the actual mutation
/// to [OrderActionService]. Pure of any UI/context — deps are passed in.
class AiActionRunner {
  AiActionRunner._();

  static Future<ActionResult> run(
    ProposedAction action, {
    required List<String> orderIds,
    required OrderState orderState,
    required OrderRepository orderRepo,
  }) async {
    final succeeded = <String>[];
    var lastMessage = '';
    var lastFailure = '';

    for (final orderId in orderIds) {
      final order = await orderRepo.getOrderById(orderId);
      if (order == null) {
        lastFailure = 'That order no longer exists.';
        continue;
      }
      final outcome = await _applyOne(action, order, orderState, orderRepo);
      if (outcome.ok) {
        succeeded.add(orderId);
        lastMessage = outcome.message;
      } else {
        lastFailure = outcome.message;
      }
    }

    // Single target → keep the detailed per-order message (balance, date…).
    if (orderIds.length == 1) {
      final ok = succeeded.isNotEmpty;
      return ActionResult(
        ok,
        ok ? lastMessage : lastFailure,
        executedOrderIds: succeeded,
      );
    }

    // Multiple targets → an aggregated summary.
    final failed = orderIds.length - succeeded.length;
    final summary = ActionLabels.resultSummary(action, succeeded.length);
    final message = failed == 0 ? summary : '$summary $failed failed.';
    return ActionResult(
      succeeded.isNotEmpty,
      message,
      executedOrderIds: succeeded,
    );
  }

  /// Applies the change to one already-fetched order.
  static Future<ActionResult> _applyOne(
    ProposedAction action,
    Order order,
    OrderState orderState,
    OrderRepository orderRepo,
  ) async {
    try {
      switch (action.kind) {
        case ProposedActionKind.setStatus:
          final target = _statusFrom(action.params['status'] as String?);
          if (order.status == target) {
            return ActionResult(
                true, 'Already ${ActionLabels.statusLabel(target.name)}.');
          }
          final oldStatus = order.status;
          await OrderActionService.setStatus(
              orderState, orderRepo, order, target);
          return ActionResult(true,
              'Marked as ${ActionLabels.statusLabel(target.name)} (was ${ActionLabels.statusLabel(oldStatus.name)}).');

        case ProposedActionKind.recordPayment:
          if (order.value == null) {
            return const ActionResult(
                false, 'Set a price before recording a payment.');
          }
          final amount = action.params['amount'] as int?;
          if (amount != null && amount <= 0) {
            return const ActionResult(
                false, 'Payment amount must be more than zero.');
          }
          final updated = await OrderActionService.recordPayment(
              orderState, orderRepo, order,
              amount: amount);
          final paid = updated.totalPaidAmount - order.totalPaidAmount;
          final tail = updated.isFullyPaid
              ? 'Fully paid.'
              : '₹${updated.outstanding} remaining.';
          return ActionResult(true, 'Recorded ₹$paid. $tail');

        case ProposedActionKind.setPrice:
          final value = action.params['value'] as int? ?? 0;
          if (value < 0) {
            return const ActionResult(false, 'Price cannot be negative.');
          }
          final oldValue = order.value;
          await OrderActionService.setPrice(orderState, orderRepo, order, value);
          return ActionResult(true,
              'Price set to ₹$value (was ${oldValue == null ? 'not set' : '₹$oldValue'}).');

        case ProposedActionKind.setDueDate:
          final iso = action.params['dueDate'] as String?;
          final date = iso == null ? null : DateTime.tryParse(iso);
          if (date == null) {
            return const ActionResult(false, 'Could not read that date.');
          }
          final oldDue = order.dueDate;
          await OrderActionService.setDueDate(orderState, orderRepo, order, date);
          return ActionResult(true,
              'Due date set to ${ActionLabels.prettyDate(iso)} (was ${ActionLabels.prettyDate(oldDue.toIso8601String())}).');

        case ProposedActionKind.addOrderNote:
          final note = (action.params['note'] as String?)?.trim() ?? '';
          if (note.isEmpty) {
            return const ActionResult(false, 'There was no note to add.');
          }
          final existing = order.description?.trim() ?? '';
          final merged = existing.isEmpty ? '- $note' : '$existing\n- $note';
          await OrderService.updateOrder(
              orderState, orderRepo, order.copyWith(description: merged));
          return const ActionResult(true, 'Note added.');

        case ProposedActionKind.createOrders:
        case ProposedActionKind.addMeasurement:
        case ProposedActionKind.addCustomer:
        case ProposedActionKind.sendMessage:
          // Standalone kinds run through StandaloneActionRunner instead.
          return const ActionResult(false, 'That change needs no order.');
      }
    } catch (_) {
      return const ActionResult(
          false, 'Could not apply the change. Please try again.');
    }
  }

  static OrderStatus _statusFrom(String? name) => OrderStatus.values
      .firstWhere((e) => e.name == name, orElse: () => OrderStatus.pending);
}
