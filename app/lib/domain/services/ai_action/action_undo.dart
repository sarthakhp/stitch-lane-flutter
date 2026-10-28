import '../../../backend/models/order.dart';
import '../../../backend/repositories/order_repository.dart';
import '../../state/order_state.dart';
import '../order_service.dart';
import 'ai_action_runner.dart';
import 'proposed_action.dart';
import 'standalone_action_runner.dart';

/// How long after confirming a change it can still be taken back.
const Duration kUndoWindow = Duration(minutes: 10);

/// Takes back a confirmed action. Built *before* the action runs (it needs the
/// "before" picture), kept in memory only, and good for [kUndoWindow]: it is a
/// safety net for a mis-tap at the counter, not a history feature.
class ActionUndo {
  final Future<String> Function() _run;
  final DateTime expires;

  ActionUndo._(this._run, this.expires);

  bool get isExpired => DateTime.now().isAfter(expires);

  /// Runs the undo and returns what happened, in a short sentence.
  Future<String> run() => _run();

  // ── order changes ─────────────────────────────────────────────────────────

  /// The orders as they are now, to put back. Call before running [action].
  static Future<Map<String, Order>> snapshotOrders(
    OrderStateReader read,
    List<String> orderIds,
  ) async {
    final out = <String, Order>{};
    for (final id in orderIds) {
      final order = await read(id);
      if (order != null) out[id] = order;
    }
    return out;
  }

  /// Undo for an order change: write the earlier copies back.
  static ActionUndo forOrders({
    required Map<String, Order> before,
    required List<String> changedIds,
    required OrderState state,
    required OrderRepository repo,
    DateTime Function()? now,
  }) {
    return ActionUndo._(() async {
      var restored = 0;
      for (final id in changedIds) {
        final original = before[id];
        if (original == null) continue;
        await OrderService.updateOrder(state, repo, original);
        restored++;
      }
      return restored == 0
          ? 'Nothing to undo.'
          : (restored == 1 ? 'Undone.' : 'Undone on $restored orders.');
    }, (now ?? DateTime.now)().add(kUndoWindow));
  }

  // ── standalone changes ───────────────────────────────────────────────────

  /// Undo for new orders / a measurement / a customer: delete exactly what the
  /// action created. A customer is only removed if it is still empty, so
  /// anything added since is never lost.
  static ActionUndo? forStandalone({
    required ProposedAction action,
    required ActionResult result,
    required StandaloneActionDeps deps,
  }) {
    if (!result.ok) return null;
    final created = result.executedOrderIds.isNotEmpty ||
        result.createdCustomerId != null ||
        result.createdMeasurementId != null;
    if (!created) return null;

    return ActionUndo._(() async {
      for (final id in result.executedOrderIds) {
        await OrderService.deleteOrder(deps.orderState, deps.orderRepo, id);
      }
      final measurementId = result.createdMeasurementId;
      if (measurementId != null) {
        await deps.measurementRepo.deleteMeasurement(measurementId);
        deps.measurementState.removeMeasurement(measurementId);
      }
      final customerId = result.createdCustomerId;
      if (customerId != null) {
        final orders = await deps.orderRepo.getOrdersByCustomerId(customerId);
        final notes =
            await deps.measurementRepo.getMeasurementsByCustomerId(customerId);
        if (orders.isNotEmpty || notes.isNotEmpty) {
          return 'Undone. ${action.params['customerName'] ?? 'The customer'} '
              'was kept because it has other records now.';
        }
        await deps.customerRepo.deleteCustomer(customerId);
        deps.customerState.removeCustomer(customerId);
      }
      return 'Undone.';
    }, deps.now().add(kUndoWindow));
  }
}

typedef OrderStateReader = Future<Order?> Function(String id);
