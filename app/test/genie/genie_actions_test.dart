import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/backend/models/measurement.dart';
import 'package:stitch_lane_app/domain/services/ai_action/ai_action_runner.dart';
import 'package:stitch_lane_app/domain/services/ai_action/proposed_action.dart';
import 'package:stitch_lane_app/domain/services/ai_action/standalone_action_runner.dart';
import 'package:stitch_lane_app/domain/services/genie/genie_agent.dart';

import 'genie_test_kit.dart';

void main() {
  late TestShop shop;

  setUp(() async => shop = await TestShop.open('test_genie_actions.db'));
  tearDown(() => shop.close());

  /// Runs one scripted turn that calls [tool], and returns what got staged
  /// plus what the tool told the model. (A turn that only stages ends without
  /// a second model call, so the reply is read from the tool record.)
  Future<({GenieResult result, String toolReply})> stage(
    String tool,
    Map<String, dynamic> args, {
    String message = 'make it so',
  }) async {
    final model = ScriptedModel([
      Turn.tools([(tool, args)]),
      Turn.answer('ok'),
      // A failed staging call earns the model one more try.
      Turn.answer('ok'),
    ]);
    final result = await shop.agent(model).run(GenieRequest(userMessage: message));
    return (result: result, toolReply: result.toolCalls.single.response);
  }

  group('propose_create_orders', () {
    test('stages orders for an existing customer', () async {
      final s = await stage('propose_create_orders', {
        'customerId': TestShop.meena,
        'orders': [
          {'title': 'Blouse', 'value': 800, 'dueDate': '2026-10-30'},
          {'title': 'Blouse', 'value': 800, 'dueDate': '2026-10-30'},
          {'title': 'Kurti', 'description': '- **Fabric:** cotton'},
        ],
        'measurement': '### Blouse\n- **Bust:** 39',
      });

      final a = s.result.proposedActions.single;
      expect(a.kind, ProposedActionKind.createOrders);
      expect(a.isStandalone, isTrue);
      expect(a.params['customerName'], 'Meena Patel');
      expect((a.params['orders'] as List), hasLength(3));
      // The model is told one order still needs a date.
      expect(s.toolReply, contains('"missing_due_date": 1'));
    });

    test('a customer id the model made up is an error', () async {
      final s = await stage('propose_create_orders', {
        'customerId': 'nope',
        'orders': [{'title': 'Blouse'}],
      });
      expect(s.result.proposedActions, isEmpty);
      expect(s.toolReply, contains('No customer'));
    });

    test('a new customer that already exists is refused', () async {
      final s = await stage('propose_create_orders', {
        'newCustomer': {'name': 'meena patel'},
        'orders': [{'title': 'Blouse'}],
      });
      expect(s.result.proposedActions, isEmpty);
      expect(s.toolReply, contains('already exists'));
    });

    test('a past due date is refused', () async {
      final s = await stage('propose_create_orders', {
        'customerId': TestShop.meena,
        'orders': [{'title': 'Blouse', 'dueDate': '2026-01-05'}],
      });
      expect(s.result.proposedActions, isEmpty);
      expect(s.toolReply, contains('in the past'));
    });

    test('empty and oversized lists are refused', () async {
      expect((await stage('propose_create_orders',
              {'customerId': TestShop.meena, 'orders': []}))
          .result.proposedActions, isEmpty);
      expect((await stage('propose_create_orders', {
        'customerId': TestShop.meena,
        'orders': List.generate(13, (_) => {'title': 'Blouse'}),
      })).result.proposedActions, isEmpty);
    });

    test('negative price is refused', () async {
      final s = await stage('propose_create_orders', {
        'customerId': TestShop.meena,
        'orders': [{'title': 'Blouse', 'value': -1}],
      });
      expect(s.result.proposedActions, isEmpty);
    });
  });

  group('confirming a created-orders card', () {
    Future<ProposedAction> staged(Map<String, dynamic> args) async =>
        (await stage('propose_create_orders', args)).result.proposedActions.single;

    test('saves the orders and the measurement to the database', () async {
      final action = await staged({
        'customerId': TestShop.meena,
        'orders': [
          {'title': 'Blouse', 'value': 800, 'dueDate': '2026-10-30'},
          {'title': 'Pant', 'dueDate': '2026-11-02', 'description': '- **Lining:** yes'},
        ],
        'measurement': '### Blouse\n- **Bust:** 39',
      });

      final r = await StandaloneActionRunner.run(action, shop.deps());

      expect(r.ok, isTrue, reason: r.message);
      expect(r.executedOrderIds, hasLength(2));
      final saved = await shop.orders.getOrdersByCustomerId(TestShop.meena);
      expect(saved.map((o) => o.title), containsAll(['Suit', 'Blouse', 'Pant']));
      final blouse = saved.firstWhere((o) => o.title == 'Blouse');
      expect(blouse.value, 800);
      expect(blouse.dueDate, DateTime(2026, 10, 30));
      final pant = saved.firstWhere((o) => o.title == 'Pant');
      expect(pant.value, isNull);
      expect(pant.description, '- **Lining:** yes');
      final m = await shop.measurements.getMeasurementsByCustomerId(TestShop.meena);
      expect(m.single.description, contains('Bust'));
    });

    test('creates the new customer along with the orders', () async {
      final action = await staged({
        'newCustomer': {'name': 'Kavita Rao', 'phone': '9000000001'},
        'orders': [{'title': 'Kurti', 'dueDate': '2026-11-01'}],
      });
      final r = await StandaloneActionRunner.run(action, shop.deps());

      expect(r.ok, isTrue, reason: r.message);
      final all = await shop.customers.getAllCustomers();
      final kavita = all.firstWhere((c) => c.name == 'Kavita Rao');
      expect(kavita.phoneNumber, '9000000001');
      expect(
          (await shop.orders.getOrdersByCustomerId(kavita.id)).single.title,
          'Kurti');
    });

    test('refuses to save while an order has no due date, saving nothing',
        () async {
      final action = await staged({
        'customerId': TestShop.meena,
        'orders': [{'title': 'Blouse'}],
      });
      final before = (await shop.orders.getAllOrders()).length;

      final r = await StandaloneActionRunner.run(action, shop.deps());

      expect(r.ok, isFalse);
      expect(r.message, contains('due date'));
      expect((await shop.orders.getAllOrders()).length, before);
    });

    test('saves once the card supplies the missing date', () async {
      final action = await staged({
        'customerId': TestShop.meena,
        'orders': [{'title': 'Blouse', 'value': 500}],
      });
      final fixed = action.copyWith(params: {
        ...action.params,
        'orders': [
          {...(action.params['orders'] as List).first as Map, 'dueDate': '2026-11-03'}
        ],
      });

      final r = await StandaloneActionRunner.run(fixed, shop.deps());
      expect(r.ok, isTrue, reason: r.message);
    });
  });

  group('other staged tools', () {
    test('add customer saves a new person, and warns about a duplicate', () async {
      final dup = await stage('propose_add_customer', {'name': 'Priya Shah'});
      expect(dup.result.proposedActions, isEmpty);
      expect(dup.toolReply, contains('already exists'));

      final ok = await stage('propose_add_customer',
          {'name': 'Sunita Joshi', 'phone': '9111111111'});
      final r = await StandaloneActionRunner.run(
          ok.result.proposedActions.single, shop.deps());
      expect(r.ok, isTrue);
      expect(
          (await shop.customers.getAllCustomers()).map((c) => c.name),
          contains('Sunita Joshi'));
    });

    test('two customers may share a name once the user said so', () async {
      final s = await stage('propose_add_customer',
          {'name': 'Priya Shah', 'allowDuplicate': true});
      expect(s.result.proposedActions, hasLength(1));
    });

    test('add measurement needs a real customer and saves the text', () async {
      final bad = await stage(
          'propose_add_measurement', {'customerId': 'nope', 'text': 'x'});
      expect(bad.result.proposedActions, isEmpty);

      final ok = await stage('propose_add_measurement',
          {'customerId': TestShop.priya, 'text': '### Kurti\n- **Length:** 40'});
      final r = await StandaloneActionRunner.run(
          ok.result.proposedActions.single, shop.deps());
      expect(r.ok, isTrue);
      final m = await shop.measurements.getMeasurementsByCustomerId(TestShop.priya);
      expect(m.single.description, contains('Length'));
    });

    test('a WhatsApp draft needs a phone number', () async {
      final noPhone = await stage('draft_message',
          {'customerId': TestShop.meena, 'message': 'Your suit is ready'});
      expect(noPhone.result.proposedActions, isEmpty);
      expect(noPhone.toolReply, contains('no phone number'));

      final ok = await stage('draft_message',
          {'customerId': TestShop.priya, 'message': 'Your blouse is ready'});
      final a = ok.result.proposedActions.single;
      expect(a.kind, ProposedActionKind.sendMessage);
      expect(a.params['phone'], '9820011111');
    });

    test('a draft is allowed on a read-only device, other changes are not',
        () async {
      final model = ScriptedModel([Turn.answer('ok')]);
      await shop.agent(model).run(const GenieRequest(
          userMessage: 'send priya a whatsapp message', canWrite: false));
      expect(model.requests.single.toolNames, contains('draft_message'));
    });

    test('adding a note appends to the order description', () async {
      final s = await stage('propose_add_order_note',
          {'orderIds': ['o-priya-blouse'], 'note': 'Use red lining'});
      final r = await AiActionRunner.run(
        s.result.proposedActions.single,
        orderIds: ['o-priya-blouse'],
        orderState: shop.orderState,
        orderRepo: shop.orders,
      );
      expect(r.ok, isTrue, reason: r.message);
      final order = await shop.orders.getOrderById('o-priya-blouse');
      expect(order!.description, '- Use red lining');
    });
  });

  group('reads the chat could not do before', () {
    test('get_measurements and get_order_details return real rows', () async {
      await shop.measurements.addMeasurement(_measure());
      final model = ScriptedModel([
        Turn.tools([
          ('get_measurements', {'customerId': TestShop.priya}),
          ('get_order_details', {'orderId': 'o-priya-blouse'}),
        ]),
        Turn.answer('ok'),
      ]);
      await shop.agent(model).run(const GenieRequest(userMessage: 'her measurements'));

      final replies = model.requests.last.toolResults;
      expect(replies[0], contains('Bust'));
      expect(replies[1], contains('Blouse'));
      expect(replies[1], contains('"outstanding":500'));
    });
  });
}

Measurement _measure() => Measurement(
      id: 'm1',
      customerId: TestShop.priya,
      description: '### Blouse\n- **Bust:** 38',
      created: DateTime(2026, 9, 2),
      modified: DateTime(2026, 9, 2),
    );
