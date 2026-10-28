import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/backend/models/order_status.dart';
import 'package:stitch_lane_app/domain/services/ai_action/action_undo.dart';
import 'package:stitch_lane_app/domain/services/ai_action/ai_action_runner.dart';
import 'package:stitch_lane_app/domain/services/ai_action/proposed_action.dart';
import 'package:stitch_lane_app/domain/services/ai_action/standalone_action_runner.dart';
import 'package:stitch_lane_app/domain/services/genie/genie_agent.dart';

import 'genie_test_kit.dart';

void main() {
  late TestShop shop;
  setUp(() async {
    shop = await TestShop.open('test_action_undo.db');
    // OrderState must know the seeded orders, as it does in the app.
    for (final o in await shop.orders.getAllOrders()) {
      shop.orderState.addOrder(o);
    }
  });
  tearDown(() => shop.close());

  Future<ProposedAction> stage(String tool, Map<String, dynamic> args) async {
    final model = ScriptedModel([Turn.tools([(tool, args)])]);
    final r = await shop.agent(model).run(const GenieRequest(userMessage: 'do it'));
    return r.proposedActions.single;
  }

  group('order changes', () {
    test('undoing a status change puts the old status back', () async {
      final action = await stage('propose_set_status',
          {'orderIds': ['o-priya-blouse'], 'status': 'done'});
      final before = await ActionUndo.snapshotOrders(
          shop.orders.getOrderById, ['o-priya-blouse']);

      final r = await AiActionRunner.run(action,
          orderIds: ['o-priya-blouse'],
          orderState: shop.orderState,
          orderRepo: shop.orders);
      expect((await shop.orders.getOrderById('o-priya-blouse'))!.status,
          OrderStatus.done);

      final undo = ActionUndo.forOrders(
          before: before,
          changedIds: r.executedOrderIds,
          state: shop.orderState,
          repo: shop.orders);
      expect(await undo.run(), 'Undone.');
      expect((await shop.orders.getOrderById('o-priya-blouse'))!.status,
          OrderStatus.pending);
    });

    test('undoing a payment removes it and restores the balance', () async {
      final action = await stage('propose_record_payment',
          {'orderIds': ['o-priya-blouse'], 'amount': 500});
      final before = await ActionUndo.snapshotOrders(
          shop.orders.getOrderById, ['o-priya-blouse']);
      final r = await AiActionRunner.run(action,
          orderIds: ['o-priya-blouse'],
          orderState: shop.orderState,
          orderRepo: shop.orders);
      expect((await shop.orders.getOrderById('o-priya-blouse'))!.outstanding, 0);

      await ActionUndo.forOrders(
              before: before,
              changedIds: r.executedOrderIds,
              state: shop.orderState,
              repo: shop.orders)
          .run();
      final back = (await shop.orders.getOrderById('o-priya-blouse'))!;
      expect(back.totalPaidAmount, 300);
      expect(back.payments.map((p) => p.amount), [300]);
      expect(back.outstanding, 500);
    });

    test('several orders are all restored', () async {
      final action = await stage('propose_set_status', {
        'orderIds': ['o-priya-blouse', 'o-priya-kurti'],
        'status': 'done'
      });
      final ids = ['o-priya-blouse', 'o-priya-kurti'];
      final before =
          await ActionUndo.snapshotOrders(shop.orders.getOrderById, ids);
      final r = await AiActionRunner.run(action,
          orderIds: ids, orderState: shop.orderState, orderRepo: shop.orders);
      final msg = await ActionUndo.forOrders(
              before: before,
              changedIds: r.executedOrderIds,
              state: shop.orderState,
              repo: shop.orders)
          .run();
      expect(msg, 'Undone on 2 orders.');
      expect((await shop.orders.getOrderById('o-priya-kurti'))!.status,
          OrderStatus.ready);
    });
  });

  group('created things', () {
    Future<(ProposedAction, ActionResult)> create(Map<String, dynamic> args) async {
      final a = await stage('propose_create_orders', args);
      return (a, await StandaloneActionRunner.run(a, shop.deps()));
    }

    test('undoing new orders for an existing customer deletes only those',
        () async {
      final (a, r) = await create({
        'customerId': TestShop.meena,
        'orders': [{'title': 'Blouse', 'dueDate': '2026-11-01'}],
        'measurement': '### Blouse\n- **Bust:** 38',
      });
      expect(r.ok, isTrue, reason: r.message);

      final undo = ActionUndo.forStandalone(action: a, result: r, deps: shop.deps())!;
      expect(await undo.run(), 'Undone.');

      final orders = await shop.orders.getOrdersByCustomerId(TestShop.meena);
      expect(orders.map((o) => o.title), ['Suit']); // the seeded one survives
      expect(await shop.measurements.getMeasurementsByCustomerId(TestShop.meena), isEmpty);
      expect(await shop.customers.getCustomerById(TestShop.meena), isNotNull);
    });

    test('undoing a brand-new customer removes them with their orders', () async {
      final (a, r) = await create({
        'newCustomer': {'name': 'Kavita Rao'},
        'orders': [{'title': 'Kurti', 'dueDate': '2026-11-01'}],
      });
      expect(r.createdCustomerId, isNotNull);
      await ActionUndo.forStandalone(action: a, result: r, deps: shop.deps())!.run();
      expect(await shop.customers.getCustomerById(r.createdCustomerId!), isNull);
      expect(await shop.orders.getOrdersByCustomerId(r.createdCustomerId!), isEmpty);
    });

    test('a new customer who has gained other records since is kept', () async {
      final (a, r) = await create({
        'newCustomer': {'name': 'Kavita Rao'},
        'orders': [{'title': 'Kurti', 'dueDate': '2026-11-01'}],
      });
      // Someone adds another order for her before undo is tapped.
      final extra = (await shop.orders.getOrdersByCustomerId(r.createdCustomerId!)).first;
      await shop.orders.addOrder(extra.copyWith(id: 'extra-order'));

      final msg = await ActionUndo.forStandalone(action: a, result: r, deps: shop.deps())!.run();
      expect(msg, contains('was kept'));
      expect(await shop.customers.getCustomerById(r.createdCustomerId!), isNotNull);
      expect(await shop.orders.getOrderById('extra-order'), isNotNull);
    });

    test('undoing an added customer or measurement', () async {
      final c = await stage('propose_add_customer', {'name': 'Sunita Joshi'});
      final cr = await StandaloneActionRunner.run(c, shop.deps());
      await ActionUndo.forStandalone(action: c, result: cr, deps: shop.deps())!.run();
      expect(await shop.customers.getCustomerById(cr.createdCustomerId!), isNull);

      final m = await stage('propose_add_measurement',
          {'customerId': TestShop.priya, 'text': '### Kurti\n- **Length:** 40'});
      final mr = await StandaloneActionRunner.run(m, shop.deps());
      await ActionUndo.forStandalone(action: m, result: mr, deps: shop.deps())!.run();
      expect(await shop.measurements.getMeasurementsByCustomerId(TestShop.priya), isEmpty);
    });

    test('a failed action, and a WhatsApp draft, have nothing to undo', () async {
      final failed = ProposedAction(
          id: 'x', kind: ProposedActionKind.createOrders, params: const {}, candidateOrderIds: const []);
      expect(
          ActionUndo.forStandalone(
              action: failed, result: const ActionResult(false, 'no'), deps: shop.deps()),
          isNull);
      expect(
          ActionUndo.forStandalone(
              action: failed, result: const ActionResult(true, 'Message ready.'), deps: shop.deps()),
          isNull);
    });

    test('the undo window is ten minutes', () async {
      final undo = ActionUndo.forOrders(
          before: const {},
          changedIds: const [],
          state: shop.orderState,
          repo: shop.orders,
          now: () => DateTime.now().subtract(const Duration(minutes: 11)));
      expect(undo.isExpired, isTrue);
    });
  });
}
