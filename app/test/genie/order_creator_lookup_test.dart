import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/backend/models/customer.dart';
import 'package:stitch_lane_app/backend/models/measurement.dart';
import 'package:stitch_lane_app/domain/models/order_proposal.dart';
import 'package:stitch_lane_app/domain/services/order_creator/order_creator_agent.dart';
import 'package:stitch_lane_app/domain/services/genie/genie_data.dart';

import 'genie_test_kit.dart';

void main() {
  late TestShop shop;
  setUp(() async => shop = await TestShop.open('test_order_creator_lookup.db'));
  tearDown(() => shop.close());

  Customer priya() => Customer(
      id: TestShop.priya, name: 'Priya Shah', created: DateTime(2026, 9, 1));

  test('"same as last time" reads her saved measurements and reuses them',
      () async {
    await shop.measurements.addMeasurement(Measurement(
      id: 'm1',
      customerId: TestShop.priya,
      description: '### Blouse\n- **Bust:** 38',
      created: DateTime(2026, 9, 2),
      modified: DateTime(2026, 9, 2),
    ));

    final model = ScriptedModel([
      // The model passes someone else's id: it must be ignored.
      Turn.tools([('get_measurements', {'customerId': TestShop.meena})]),
      Turn.tools([
        ('add_order', {'title': 'Blouse', 'value': 700}),
        ('add_measurement', {'description': '### Blouse\n- **Bust:** 38'}),
      ]),
      const Turn.raw('Drafted 1 order with her saved measurements.'),
    ]);
    final agent = OrderCreatorAgent(model: model, data: const SqliteGenieData());

    final r = await agent.run(
      customer: priya(),
      draft: OrderProposalDraft.empty,
      transcript: 'ek blouse banao 700 ka, measurement same as last time',
    );

    expect(r.failed, isFalse, reason: r.errorMessage);
    final lookedUp = model.requests[1].toolResults.single;
    expect(lookedUp, contains('Bust'));
    expect(lookedUp, isNot(contains('Meena')));
    expect(r.draft.orders.single.title, 'Blouse');
    expect(r.draft.measurements.single.description, contains('38'));
    expect(model.requests.first.toolNames, contains('get_measurements'));
    expect(model.requests.first.systemPrompt, contains('LOOKING THINGS UP'));
  });

  test('with nothing saved the lookup says so instead of failing', () async {
    final model = ScriptedModel([
      Turn.tools([('get_measurements', {})]),
      const Turn.raw('No saved measurements for her.'),
    ]);
    final r = await OrderCreatorAgent(model: model).run(
      customer: priya(),
      draft: OrderProposalDraft.empty,
      transcript: 'same measurements',
    );
    expect(r.failed, isFalse);
    expect(model.requests.last.toolResults.single, contains('"count":0'));
  });
}
