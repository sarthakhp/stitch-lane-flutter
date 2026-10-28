import 'package:uuid/uuid.dart';

import '../../../backend/models/customer.dart';
import '../../../backend/models/measurement.dart';
import '../../../backend/models/order.dart';
import '../../../backend/repositories/customer_repository.dart';
import '../../../backend/repositories/measurement_repository.dart';
import '../../../backend/repositories/order_repository.dart';
import '../../state/customer_state.dart';
import '../../state/measurement_state.dart';
import '../../state/order_state.dart';
import '../customer_service.dart';
import '../measurement_service.dart';
import '../order_service.dart';
import 'action_labels.dart';
import 'ai_action_runner.dart';
import 'proposed_action.dart';

/// Everything a standalone action may write to. Passed in so the runner has no
/// BuildContext and can be driven from tests with a real (ffi) database.
class StandaloneActionDeps {
  final CustomerState customerState;
  final CustomerRepository customerRepo;
  final OrderState orderState;
  final OrderRepository orderRepo;
  final MeasurementState measurementState;
  final MeasurementRepository measurementRepo;
  final DateTime Function() now;

  StandaloneActionDeps({
    required this.customerState,
    required this.customerRepo,
    required this.orderState,
    required this.orderRepo,
    required this.measurementState,
    required this.measurementRepo,
    DateTime Function()? now,
  }) : now = now ?? DateTime.now;
}

/// Executes the confirmed standalone kinds (create orders, add measurement,
/// add customer). `sendMessage` has no write: the card opens WhatsApp itself.
class StandaloneActionRunner {
  StandaloneActionRunner._();

  static Future<ActionResult> run(
    ProposedAction action,
    StandaloneActionDeps deps,
  ) async {
    try {
      switch (action.kind) {
        case ProposedActionKind.createOrders:
          return await _createOrders(action, deps);
        case ProposedActionKind.addMeasurement:
          return await _addMeasurement(action, deps);
        case ProposedActionKind.addCustomer:
          return await _addCustomer(action, deps);
        case ProposedActionKind.sendMessage:
          return const ActionResult(true, 'Message ready.');
        default:
          return const ActionResult(false, 'That change needs an order.');
      }
    } catch (_) {
      return const ActionResult(
          false, 'Could not save that. Please try again.');
    }
  }

  static Future<ActionResult> _createOrders(
    ProposedAction action,
    StandaloneActionDeps deps,
  ) async {
    final now = deps.now();
    final params = action.params;
    final rawOrders = (params['orders'] as List?) ?? const [];
    if (rawOrders.isEmpty) {
      return const ActionResult(false, 'There are no orders to save.');
    }

    final dueDates = <DateTime>[];
    for (final raw in rawOrders) {
      final due = DateTime.tryParse(
          ((raw as Map)['dueDate'] as String?) ?? '');
      if (due == null) {
        return const ActionResult(false, 'Pick a due date for every order.');
      }
      dueDates.add(DateTime(due.year, due.month, due.day));
    }

    final isNewCustomer = (params['customerId'] as String?)?.isNotEmpty != true;
    final customer = await _resolveCustomer(params, deps, now);
    if (customer == null) {
      return const ActionResult(false, 'That customer no longer exists.');
    }

    final orders = <Order>[
      for (var i = 0; i < rawOrders.length; i++)
        _orderFrom(rawOrders[i] as Map, customer.id, dueDates[i], now),
    ];
    final saved = await OrderService.addOrders(
        deps.orderState, deps.orderRepo, orders);

    String? measurementId;
    final measurement = (params['measurement'] as String?)?.trim() ?? '';
    if (measurement.isNotEmpty) {
      measurementId = const Uuid().v4();
      await MeasurementService.addMeasurement(
        deps.measurementState,
        deps.measurementRepo,
        Measurement(
          id: measurementId,
          customerId: customer.id,
          description: measurement,
          created: now,
          modified: now,
        ),
      );
    }

    final what = saved.length == 1 ? '1 order' : '${saved.length} orders';
    return ActionResult(
      true,
      'Saved $what for ${customer.name}'
      '${measurementId != null ? ' and the measurements' : ''}.',
      executedOrderIds: saved.map((o) => o.id).toList(),
      createdCustomerId: isNewCustomer ? customer.id : null,
      createdMeasurementId: measurementId,
    );
  }

  static Order _orderFrom(
      Map raw, String customerId, DateTime due, DateTime now) {
    String? text(String key) {
      final v = (raw[key] as String?)?.trim();
      return (v == null || v.isEmpty) ? null : v;
    }

    final value = (raw['value'] as num?)?.toInt();
    return Order(
      id: const Uuid().v4(),
      customerId: customerId,
      title: text('title'),
      description: text('description'),
      dueDate: due,
      created: now,
      value: (value != null && value < 0) ? 0 : value,
    );
  }

  /// The existing customer, or a newly created one when the action names a
  /// `newCustomer`. Returns null when an existing id no longer resolves.
  static Future<Customer?> _resolveCustomer(
    Map<String, dynamic> params,
    StandaloneActionDeps deps,
    DateTime now,
  ) async {
    final id = params['customerId'] as String?;
    if (id != null && id.isNotEmpty) {
      return deps.customerRepo.getCustomerById(id);
    }
    final fresh = params['newCustomer'] as Map?;
    final name = (fresh?['name'] as String?)?.trim() ?? '';
    if (name.isEmpty) return null;
    final phone = (fresh?['phone'] as String?)?.trim();
    final customer = Customer(
      id: const Uuid().v4(),
      name: name,
      phoneNumber: (phone == null || phone.isEmpty) ? null : phone,
      created: now,
    );
    await CustomerService.addCustomer(
        deps.customerState, deps.customerRepo, customer);
    return customer;
  }

  static Future<ActionResult> _addMeasurement(
    ProposedAction action,
    StandaloneActionDeps deps,
  ) async {
    final id = action.params['customerId'] as String?;
    final text = (action.params['text'] as String?)?.trim() ?? '';
    if (id == null || text.isEmpty) {
      return const ActionResult(false, 'There was nothing to save.');
    }
    final customer = await deps.customerRepo.getCustomerById(id);
    if (customer == null) {
      return const ActionResult(false, 'That customer no longer exists.');
    }
    final now = deps.now();
    final measurementId = const Uuid().v4();
    await MeasurementService.addMeasurement(
      deps.measurementState,
      deps.measurementRepo,
      Measurement(
        id: measurementId,
        customerId: id,
        description: text,
        created: now,
        modified: now,
      ),
    );
    return ActionResult(true, 'Saved measurements for ${customer.name}.',
        createdMeasurementId: measurementId);
  }

  static Future<ActionResult> _addCustomer(
    ProposedAction action,
    StandaloneActionDeps deps,
  ) async {
    final name = (action.params['name'] as String?)?.trim() ?? '';
    if (name.isEmpty) {
      return const ActionResult(false, 'The customer needs a name.');
    }
    final phone = (action.params['phone'] as String?)?.trim();
    final notes = (action.params['notes'] as String?)?.trim();
    final customerId = const Uuid().v4();
    await CustomerService.addCustomer(
      deps.customerState,
      deps.customerRepo,
      Customer(
        id: customerId,
        name: name,
        phoneNumber: (phone == null || phone.isEmpty) ? null : phone,
        description: (notes == null || notes.isEmpty) ? null : notes,
        created: deps.now(),
      ),
    );
    return ActionResult(true, 'Added $name.', createdCustomerId: customerId);
  }

  /// Human summary of one order line for cards and logs, e.g.
  /// "Blouse · ₹800 · due 5 Jun 2026".
  static String orderLine(Map order) {
    final value = (order['value'] as num?)?.toInt();
    final due = order['dueDate'] as String?;
    return [
      (order['title'] as String?) ?? 'Order',
      value == null ? 'price not set' : '₹$value',
      due == null ? 'no due date' : 'due ${ActionLabels.prettyDate(due)}',
    ].join(' · ');
  }
}
