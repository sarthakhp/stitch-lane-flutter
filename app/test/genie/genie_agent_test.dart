import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/ai_action/proposed_action.dart';
import 'package:stitch_lane_app/domain/services/genie/genie_agent.dart';

import 'genie_test_kit.dart';

void main() {
  late TestShop shop;

  setUp(() async => shop = await TestShop.open('test_genie_agent.db'));
  tearDown(() => shop.close());

  GenieRequest ask(String text, {bool canWrite = true}) =>
      GenieRequest(userMessage: text, canWrite: canWrite);

  group('answering', () {
    test('a simple question needs one model call and no tools', () async {
      final model = ScriptedModel([Turn.answer('1 order is due today.')]);
      final r = await shop.agent(model).run(ask('what is due today'));

      expect(r.modelCalls, 1);
      expect(r.toolCalls, isEmpty);
      expect(r.responseText, '1 order is due today.');
      // The live snapshot is in the prompt so the model can answer directly.
      final prompt = model.requests.single.systemPrompt;
      expect(prompt, contains('1 due today'));
      expect(prompt, contains('1 overdue'));
      expect(prompt, contains('Wednesday, 28 October 2026 (2026-10-28)'));
      // Unpaid: blouse 800-300 + kurti 1200; the suit has no price.
      expect(prompt, contains('₹1700 unpaid'));
    });

    test('lookup results come back to the model and tokens add up', () async {
      final model = ScriptedModel([
        Turn.tools([('find_customers', {'nameLike': 'priya'})]),
        Turn.answer('Two Priyas.'),
      ]);
      final r = await shop.agent(model).run(ask('find priya'));

      expect(r.modelCalls, 2);
      expect(r.toolCalls.single.name, 'find_customers');
      final fed = model.requests.last.toolResults.single;
      expect(fed, contains('Priya Shah'));
      expect(fed, contains('Priya Desai'));
      expect(r.usage.totalTokens, 240);
    });

    test('several lookups in one step are all answered', () async {
      final model = ScriptedModel([
        Turn.tools([
          ('find_customers', {'nameLike': 'meena'}),
          ('get_due_orders', {'withinDays': 3}),
        ]),
        Turn.answer('ok'),
      ]);
      final r = await shop.agent(model).run(ask('meena and what is due'));

      expect(r.toolCalls.map((c) => c.name),
          ['find_customers', 'get_due_orders']);
      expect(model.requests.last.toolResults, hasLength(2));
    });

    test('plain text instead of JSON is still shown', () async {
      final model = ScriptedModel([const Turn.raw('Namaste!')]);
      final r = await shop.agent(model).run(ask('hi'));
      expect(r.responseText, 'Namaste!');
    });
  });

  group('skills', () {
    test('an order request loads the orders skill before the first call',
        () async {
      final model = ScriptedModel([Turn.answer('ok')]);
      final r = await shop.agent(model).run(
          ask('Meena ke liye 2 blouse banao, 800 each, Friday tak'));
      final req = model.requests.single;

      expect(r.skillsLoaded, contains('orders'));
      expect(req.toolNames, contains('propose_create_orders'));
      expect(req.systemPrompt, contains('CREATING ORDERS'));
    });

    test('a money question does not load order intake', () async {
      final model = ScriptedModel([Turn.answer('ok')]);
      await shop.agent(model).run(ask('who owes me money?'));
      final req = model.requests.single;

      expect(req.toolNames, isNot(contains('propose_create_orders')));
      expect(req.systemPrompt, isNot(contains('CREATING ORDERS')));
      // But the model is told it can load it.
      expect(req.systemPrompt, contains('- orders:'));
      // And the SQL schema only arrives with the analytics skill.
      expect(req.systemPrompt, isNot(contains('TABLES (SQLite')));
    });

    test('with nothing recognisable the common change tools are on', () async {
      final model = ScriptedModel([Turn.answer('ok')]);
      await shop.agent(model).run(ask('hello'));
      expect(model.requests.single.toolNames, contains('propose_set_status'));
    });

    test('load_skill adds the tools for the next call', () async {
      final model = ScriptedModel([
        Turn.tools([('load_skill', {'skill': 'analytics'})]),
        Turn.answer('done'),
      ]);
      final r = await shop.agent(model).run(ask('hello there'));

      expect(model.requests.first.toolNames, isNot(contains('run_sql')));
      expect(model.requests.last.toolNames, contains('run_sql'));
      expect(model.requests.last.systemPrompt, contains('TABLES (SQLite'));
      expect(r.skillsLoaded, contains('analytics'));
    });

    test('a read-only device is never offered a changing tool', () async {
      final model = ScriptedModel([Turn.answer('ok')]);
      await shop.agent(model).run(
          ask('mark priya blouse done and make a new order', canWrite: false));
      final tools = model.requests.single.toolNames;

      for (final t in const [
        'propose_set_status',
        'propose_create_orders',
        'propose_add_customer',
        'propose_add_measurement',
        'propose_add_order_note',
      ]) {
        expect(tools, isNot(contains(t)), reason: t);
      }
      expect(model.requests.single.systemPrompt, contains('READ-ONLY'));
    });

    test('a changing tool called anyway on a read-only device does not run',
        () async {
      final model = ScriptedModel([
        Turn.tools([
          ('propose_set_status', {'orderIds': ['o-priya-blouse'], 'status': 'done'})
        ]),
        Turn.answer('Cannot do that here.'),
      ]);
      final r = await shop.agent(model).run(
          ask('mark it done', canWrite: false));

      expect(r.proposedActions, isEmpty);
      expect(model.requests.last.toolResults.single, contains('read-only'));
    });
  });

  group('staging changes', () {
    test('a status change for a real order is staged', () async {
      final model = ScriptedModel([
        Turn.tools([
          ('propose_set_status', {'orderIds': ['o-priya-blouse'], 'status': 'ready'})
        ]),
        Turn.answer('Tap confirm.'),
      ]);
      final r = await shop.agent(model).run(ask('priya blouse is ready'));

      final a = r.proposedActions.single;
      expect(a.kind, ProposedActionKind.setStatus);
      expect(a.params['status'], 'ready');
      expect(a.candidateOrderIds, ['o-priya-blouse']);
    });

    test('an invented order id comes back as an error, not a card', () async {
      final model = ScriptedModel([
        Turn.tools([
          ('propose_set_status', {'orderIds': ['made-up'], 'status': 'done'})
        ]),
        Turn.answer('Sorry.'),
      ]);
      final r = await shop.agent(model).run(ask('mark done'));

      expect(r.proposedActions, isEmpty);
      expect(model.requests.last.toolResults.single, contains('error'));
    });

    test('two changes in one turn give two cards; same change merges', () async {
      final model = ScriptedModel([
        Turn.tools([
          ('propose_set_status', {'orderIds': ['o-priya-blouse'], 'status': 'done'}),
          ('propose_set_status', {'orderIds': ['o-priya-kurti'], 'status': 'done'}),
          ('propose_record_payment', {'orderIds': ['o-meena-suit'], 'amount': 500}),
        ]),
        Turn.answer('Ready.'),
      ]);
      final r = await shop.agent(model).run(ask('mark priya all done, meena paid 500'));

      expect(r.proposedActions, hasLength(2));
      final status = r.proposedActions
          .firstWhere((a) => a.kind == ProposedActionKind.setStatus);
      expect(status.candidateOrderIds,
          unorderedEquals(['o-priya-blouse', 'o-priya-kurti']));
    });

    test('a due date in the past is rejected so the model can fix it', () async {
      final model = ScriptedModel([
        Turn.tools([
          ('propose_set_due_date', {'orderIds': ['o-priya-blouse'], 'dueDate': '2025-11-02'})
        ]),
        Turn.tools([
          ('propose_set_due_date', {'orderIds': ['o-priya-blouse'], 'dueDate': '2026-11-02'})
        ]),
        Turn.answer('ok'),
      ]);
      final r = await shop.agent(model).run(ask('push the blouse to 2nd november'));

      expect(model.requests[1].toolResults.single, contains('in the past'));
      expect(r.proposedActions.single.params['dueDate'], '2026-11-02');
    });

    test('a bad payment amount is rejected', () async {
      final model = ScriptedModel([
        Turn.tools([
          ('propose_record_payment', {'orderIds': ['o-priya-blouse'], 'amount': -5})
        ]),
        Turn.answer('ok'),
      ]);
      final r = await shop.agent(model).run(ask('priya paid'));
      expect(r.proposedActions, isEmpty);
    });
  });

  group('limits', () {
    test('repeating the same call three times forces an answer', () async {
      final same = Turn.tools([('find_customers', {'nameLike': 'x'})]);
      final model = ScriptedModel([same, same, same, Turn.answer('Gave up.')]);
      final r = await shop.agent(model).run(ask('find x'));

      expect(model.requests.last.forceTextOnly, isTrue);
      expect(r.responseText, 'Gave up.');
    });

    test('the model-call budget forces a final text answer', () async {
      final model = ScriptedModel([
        Turn.tools([('find_customers', {'nameLike': 'a'})]),
        Turn.tools([('find_customers', {'nameLike': 'b'})]),
        Turn.answer('Final.'),
      ]);
      final r = await shop.agent(model, maxModelCalls: 2).run(ask('go'));

      expect(model.requests.last.forceTextOnly, isTrue);
      expect(r.responseText, 'Final.');
    });

    test('an unknown tool is reported back instead of crashing', () async {
      final model = ScriptedModel([
        Turn.tools([('delete_everything', {})]),
        Turn.answer('Cannot.'),
      ]);
      final r = await shop.agent(model).run(ask('wipe it'));
      expect(model.requests.last.toolResults.single, contains('not a tool'));
      expect(r.responseText, 'Cannot.');
    });
  });
}
