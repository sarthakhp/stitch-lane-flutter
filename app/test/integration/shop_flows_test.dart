import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/backend/backend.dart';
import 'package:stitch_lane_app/domain/services/ai_action/ai_action_runner.dart';
import 'package:stitch_lane_app/domain/services/ai_action/proposed_action.dart';
import 'package:stitch_lane_app/domain/services/customer_service.dart';
import 'package:stitch_lane_app/domain/services/order_action_service.dart';
import 'package:stitch_lane_app/domain/services/order_service.dart';
import 'package:stitch_lane_app/domain/state/customer_state.dart';
import 'package:stitch_lane_app/domain/state/order_state.dart';

import 'integration_kit.dart';

/// The things the shop does every day, through the same services and state
/// objects the screens use, on a real database. If one of these breaks, the app
/// is broken for her, whatever else passes.
void main() {
  final kit = IntegrationKit('test_shop_flows.db');
  setUpAll(kit.setUpAll);
  tearDownAll(kit.cleanUp);
  setUp(kit.freshDatabase);
  tearDown(kit.tearDown);

  late CustomerState customerState;
  late OrderState orderState;
  setUp(() {
    customerState = CustomerState();
    orderState = OrderState();
  });

  Future<Order> newOrder(String id, String customerId, {int? value = 1000}) async {
    final order = anOrder(id, customerId, value: value);
    await OrderService.addOrder(orderState, kit.orders, order);
    return order;
  }

  test('a customer and their order are saved, and screen state matches the database',
      () async {
    await CustomerService.addCustomer(customerState, kit.customers, aCustomer('c1', phone: '9820011111'));
    await newOrder('o1', 'c1');

    expect(customerState.customers.single.id, 'c1');
    expect(orderState.orders.single.id, 'o1');
    expect((await kit.customers.getAllCustomers()).single.phoneNumber, '9820011111');
    expect((await kit.orders.getOrderById('o1'))!.value, 1000);
  });

  group('money', () {
    late Order order;
    setUp(() async {
      await kit.customers.addCustomer(aCustomer('c1'));
      order = await newOrder('o1', 'c1', value: 1000);
    });

    test('part payments add up and the balance falls to zero exactly', () async {
      var o = await OrderActionService.recordPayment(orderState, kit.orders, order, amount: 300);
      expect([o.totalPaidAmount, o.outstanding, o.isPaid], [300, 700, false]);

      o = await OrderActionService.recordPayment(orderState, kit.orders, o, amount: 200);
      expect([o.totalPaidAmount, o.outstanding], [500, 500]);

      o = await OrderActionService.recordPayment(orderState, kit.orders, o); // the rest
      expect([o.totalPaidAmount, o.outstanding, o.isPaid], [1000, 0, true]);
      expect(o.payments.map((p) => p.amount), [300, 200, 500]);

      final stored = (await kit.orders.getOrderById('o1'))!;
      expect([stored.totalPaidAmount, stored.isPaid, stored.payments.length], [1000, true, 3]);
    });

    test('changing the price re-works what is owed', () async {
      final paid = await OrderActionService.recordPayment(orderState, kit.orders, order, amount: 400);
      final repriced = await OrderActionService.setPrice(orderState, kit.orders, paid, 900);
      expect(repriced.outstanding, 500);
      expect((await kit.orders.getOrderById('o1'))!.outstanding, 500);
    });

    test('an order with no price is left out of what customers owe', () async {
      final undecided = await newOrder('o2', 'c1', value: null);
      expect(undecided.outstanding, 0);
      expect(undecided.value, isNull);
    });

    test('the assistant cannot record a payment on an order with no price', () async {
      await newOrder('o3', 'c1', value: null);
      const action = ProposedAction(
        id: 'a', kind: ProposedActionKind.recordPayment,
        params: {'amount': 100}, candidateOrderIds: ['o3']);

      final r = await AiActionRunner.run(action,
          orderIds: const ['o3'], orderState: orderState, orderRepo: kit.orders);

      expect(r.ok, isFalse);
      expect((await kit.orders.getOrderById('o3'))!.totalPaidAmount, 0);
    });
  });

  test('an order moves pending, ready, done and round again', () async {
    await kit.customers.addCustomer(aCustomer('c1'));
    var o = await newOrder('o1', 'c1');
    final seen = <OrderStatus>[o.status];
    for (var i = 0; i < 3; i++) {
      o = await OrderService.toggleOrderStatus(orderState, kit.orders, o);
      seen.add(o.status);
      expect((await kit.orders.getOrderById('o1'))!.status, o.status);
    }
    expect(seen, [OrderStatus.pending, OrderStatus.ready, OrderStatus.done, OrderStatus.pending]);
  });

  test('moving the due date is saved', () async {
    await kit.customers.addCustomer(aCustomer('c1'));
    final o = await newOrder('o1', 'c1');
    await OrderActionService.setDueDate(orderState, kit.orders, o, DateTime(2026, 12, 25));
    expect((await kit.orders.getOrderById('o1'))!.dueDate, DateTime(2026, 12, 25));
  });

  test('deleting a customer removes their orders and leaves everyone else alone',
      () async {
    await CustomerService.addCustomer(customerState, kit.customers, aCustomer('gone'));
    await CustomerService.addCustomer(customerState, kit.customers, aCustomer('stay'));
    await newOrder('o-gone-1', 'gone');
    await newOrder('o-gone-2', 'gone');
    await newOrder('o-stay', 'stay');

    await CustomerService.deleteCustomer(customerState, kit.customers, 'gone',
        orderState: orderState, orderRepository: kit.orders);

    expect(customerState.customers.map((c) => c.id), ['stay']);
    expect(orderState.orders.map((o) => o.id), ['o-stay']);
    expect((await kit.orders.getAllOrders()).map((o) => o.id), ['o-stay']);
    expect((await kit.customers.getAllCustomers()).map((c) => c.id), ['stay']);
  });

  test('deleting one order leaves the customer and their other orders', () async {
    await kit.customers.addCustomer(aCustomer('c1'));
    await newOrder('o1', 'c1');
    await newOrder('o2', 'c1');

    await OrderService.deleteOrder(orderState, kit.orders, 'o1');

    expect((await kit.orders.getAllOrders()).map((o) => o.id), ['o2']);
    expect(await kit.customers.getCustomerById('c1'), isNotNull);
  });

  test('settings written once are read back (auto backup, language, models)', () async {
    final s = (await kit.settings.getSettings()).copyWith(
      autoBackupEnabled: true,
      autoBackupTime: '01:30',
      aiChatModel: 'gemini-3.1-flash-lite',
      ttsAutoPlay: true,
    );
    await kit.settings.saveSettings(s);

    final back = await kit.settings.getSettings();
    expect([back.autoBackupEnabled, back.autoBackupTime, back.aiChatModel, back.ttsAutoPlay],
        [true, '01:30', 'gemini-3.1-flash-lite', true]);
  });
}
