import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/ai_action/proposed_action.dart';
import 'package:stitch_lane_app/domain/services/ai_gateway/gemini_rest_serializer.dart';
import 'package:stitch_lane_app/domain/services/genie/genie_agent.dart';
import 'package:stitch_lane_app/domain/services/genie/genie_data.dart';

import 'genie_test_kit.dart';

void main() {
  late TestShop shop;

  setUp(() async => shop = await TestShop.open('test_genie_agent.db'));
  tearDown(() => shop.close());

  GenieRequest ask(String text, {bool canWrite = true}) =>
      GenieRequest(userMessage: text, canWrite: canWrite);

  group('voice clip', () {
    const clip = ChatAudioPart(base64Data: 'AAAA', mimeType: 'audio/wav');

    test('goes with the first call only, and the model says what it heard',
        () async {
      final model = ScriptedModel([
        Turn.tools([('get_outstanding', <String, dynamic>{})]),
        const Turn.raw('{"response_text":"Priya owes 300","heard":"priya ka kitna baki"}'),
      ]);
      final r = await shop.agent(model).run(
          const GenieRequest(userMessage: 'priya ka kitna', audio: clip));

      expect(model.audioSeen, [true, false]);
      expect(r.heardText, 'priya ka kitna baki');
      expect(model.requests.first.firstUserText, contains('voice clip is attached'));
    });

    test('a clip the model rejects falls back to the live transcript', () async {
      final model = ScriptedModel([Turn.answer('Nothing is due today.')],
          rejectAudio: true);
      final r = await shop.agent(model).run(
          const GenieRequest(userMessage: 'what is due', audio: clip));

      expect(r.responseText, 'Nothing is due today.');
      expect(model.audioSeen, [false]);
      expect(r.heardText, isNull);
    });

    test('no clip, no mention of one', () async {
      final model = ScriptedModel([Turn.answer('ok')]);
      await shop.agent(model).run(ask('hello'));
      expect(model.requests.single.firstUserText, isNot(contains('voice clip')));
    });
  });

  group('claiming a change without making it', () {
    test('is told once to make the call, and the change is then staged', () async {
      final model = ScriptedModel([
        Turn.answer("I've staged the price for Meena's suit."),
        Turn.tools([
          ('propose_set_price', {'orderIds': ['o-meena-suit'], 'value': 2500}),
        ]),
        Turn.answer('ok'),
      ]);
      final r = await shop.agent(model).run(ask('meena suit 2500'));

      expect(r.proposedActions.single.kind, ProposedActionKind.setPrice);
      expect(r.modelCalls, 2);
    });

    test('claiming it in Gujarati is caught too', () async {
      final model = ScriptedModel([
        Turn.answer('આની ડ્યુ ડેટ આજની કરવા માટે કન્ફર્મ કરો.'),
        Turn.tools([
          ('propose_set_due_date', {'orderIds': ['o-meena-suit'], 'dueDate': '2026-10-28'}),
        ]),
        Turn.answer('ok'),
      ]);
      final r = await shop.agent(model).run(ask('meena suit due date today'));
      expect(r.proposedActions, hasLength(1));
    });

    test('a failed staging call is reported to the model, which can retry',
        () async {
      final model = ScriptedModel([
        Turn.tools([('propose_set_price', {'orderIds': ['nope'], 'value': 2000})]),
        Turn.answer('Done, tap Confirm.'),
        Turn.tools([('propose_set_price', {'orderIds': ['o-meena-suit'], 'value': 2000})]),
        Turn.answer('ok'),
      ]);
      final r = await shop.agent(model).run(ask('meena suit 2000'));
      expect(r.proposedActions, hasLength(1));
      final nudge = model.requests[2].messages.last.contentAsString;
      expect(nudge, contains('Your staging call failed'));
    });

    test('if it still cannot, she is told nothing changed, not shown a false "confirm"',
        () async {
      final model = ScriptedModel([
        Turn.tools([('propose_set_price', {'orderIds': ['nope'], 'value': 2000})]),
        Turn.answer('Done, tap Confirm.'),
        Turn.answer('Done, tap Confirm.'),
      ]);
      final r = await shop.agent(model).run(ask('meena suit 2000'));
      expect(r.proposedActions, isEmpty);
      expect(r.responseText, contains('nothing was changed'));
    });

    test('the retry after a false claim may only answer with a change tool', () async {
      final model = ScriptedModel([
        Turn.answer("I've staged the price for Meena's suit."),
        Turn.tools([
          ('propose_set_price', {'orderIds': ['o-meena-suit'], 'value': 2500}),
        ]),
        Turn.answer('ok'),
      ]);
      await shop.agent(model).run(ask('meena suit 2500'));

      expect(model.forcedTools.first, isNull); // the first try is free
      final forced = model.forcedTools[1]!;
      expect(forced, contains('propose_set_price'));
      expect(forced.every((n) => n.startsWith('propose_') || n == 'draft_message'), isTrue,
          reason: 'only change tools: $forced');
    });

    test('ordinary calls are never forced', () async {
      final model = ScriptedModel([Turn.answer('Nothing is due today.')]);
      await shop.agent(model).run(ask('what is due'));
      expect(model.forcedTools.single, isNull);
    });

    test('a plain answer is not questioned', () async {
      final model = ScriptedModel([Turn.answer('Nothing is due today.')]);
      final r = await shop.agent(model).run(ask('what is due'));
      expect(r.modelCalls, 1);
    });
  });

  group('answering', () {
    test('a simple question needs one model call and no tools', () async {
      final model = ScriptedModel([Turn.answer('1 order is due today.')]);
      final r = await shop.agent(model).run(ask('what is due today'));

      expect(r.modelCalls, 1);
      expect(r.toolCalls, isEmpty);
      expect(r.responseText, '1 order is due today.');
      // The live snapshot is in the prompt so the model can answer directly.
      final prompt = model.requests.single.firstUserText;
      expect(prompt, contains('1 due today'));
      expect(prompt, contains('1 overdue'));
      expect(prompt, contains('Wednesday, 28 October 2026 (2026-10-28)'));
      // Unpaid: blouse 800-300 + kurti 1200; the suit has no price.
      expect(prompt, contains('₹1700 unpaid'));
      // Live data is in her message, so the system prompt stays cacheable.
      expect(model.requests.single.systemPrompt, isNot(contains('1 due today')));
      expect(prompt, contains('what is due today'));
    });

    test('customers named in the message arrive with their open orders',
        () async {
      final model = ScriptedModel([Turn.answer('ok')]);
      await shop.agent(model).run(ask('mina patel ka suit ready kar do'));
      final prompt = model.requests.single.firstUserText;

      expect(prompt, contains('Meena Patel · id cust-meena'));
      expect(prompt, contains('Suit · pending · due 2026-11-05 · price not set'));
      expect(prompt, contains('order o-meena-suit'));
      final block = prompt.substring(prompt.indexOf('Customers this message may mean'),
          prompt.indexOf('[HER MESSAGE]'));
      expect(block, isNot(contains('Priya')));
    });

    test('a full name settles it, a first name alone lists every match',
        () async {
      final full = ScriptedModel([Turn.answer('ok')]);
      await shop.agent(full).run(ask('priya shah ka blouse'));
      final fullBlock = full.requests.single.firstUserText;
      final section = fullBlock.substring(
          fullBlock.indexOf('Customers this message may mean'), fullBlock.indexOf('[HER MESSAGE]'));
      expect(section, contains('Priya Shah'));
      expect(section, isNot(contains('Priya Desai')));

      final first = ScriptedModel([Turn.answer('ok')]);
      await shop.agent(first).run(ask('priya ko 300 diye'));
      expect(first.requests.single.firstUserText, contains('Priya Shah'));
      expect(first.requests.single.firstUserText, contains('Priya Desai'));
      expect(first.requests.single.firstUserText, contains('Blouse · pending'));
    });

    test('the customer open on screen is always included', () async {
      final model = ScriptedModel([Turn.answer('ok')]);
      await shop.agent(model).run(const GenieRequest(
        userMessage: 'is it ready?',
        focusCustomer: GenieCustomer(id: TestShop.meena, name: 'Meena Patel'),
      ));
      expect(model.requests.single.firstUserText, contains('Meena Patel'));
      expect(model.requests.single.firstUserText, contains('Open on screen'));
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

    test('quick replies come through, trimmed and capped at three', () async {
      final model = ScriptedModel([
        Turn.answer('Which Priya?',
            replies: [' Priya Shah ', 'Priya Desai', '', 'Someone else', 'Fifth']),
      ]);
      final r = await shop.agent(model).run(ask('priya ko message'));
      expect(r.quickReplies, ['Priya Shah', 'Priya Desai', 'Someone else']);
    });

    test('staging a change carries no quick replies', () async {
      final model = ScriptedModel([
        Turn.tools([
          ('propose_set_status', {'orderIds': ['o-priya-blouse'], 'status': 'ready'})
        ]),
      ]);
      final r = await shop.agent(model).run(ask('priya shah blouse ready'));
      expect(r.quickReplies, isEmpty);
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

    test('staging only needs one model call; the reply is written locally',
        () async {
      final model = ScriptedModel([
        Turn.tools([
          ('propose_set_status', {'orderIds': ['o-priya-blouse'], 'status': 'ready'})
        ]),
      ]);
      final r = await shop.agent(model).run(ask('priya shah blouse ready'));

      expect(model.requests, hasLength(1));
      expect(r.modelCalls, 1);
      expect(r.responseText, 'Tap Confirm to apply.');
      expect(r.stoppedEarly, isFalse);
    });

    test('a lookup followed by staging still finishes without a last call',
        () async {
      final model = ScriptedModel([
        Turn.tools([('get_order_details', {'orderId': 'o-priya-blouse'})]),
        Turn.tools([
          ('propose_record_payment', {'orderIds': ['o-priya-blouse'], 'amount': 500})
        ]),
      ]);
      final r = await shop.agent(model).run(ask('priya shah paid 500'));
      expect(r.modelCalls, 2);
      expect(r.proposedActions.single.kind, ProposedActionKind.recordPayment);
    });

    test('after any error the model still writes the final reply', () async {
      final model = ScriptedModel([
        Turn.tools([('draft_message', {'customerId': TestShop.meena, 'message': 'hi'})]),
        Turn.tools([
          ('propose_set_status', {'orderIds': ['o-meena-suit'], 'status': 'ready'})
        ]),
        Turn.answer('Meena has no phone number saved.'),
      ]);
      final r = await shop.agent(model).run(ask('message meena'));
      expect(r.modelCalls, 3);
      expect(r.responseText, 'Meena has no phone number saved.');
    });

    test('a rejected staging call goes back to the model to fix', () async {
      final model = ScriptedModel([
        Turn.tools([
          ('propose_set_status', {'orderIds': ['nope'], 'status': 'done'})
        ]),
        Turn.tools([
          ('propose_set_status', {'orderIds': ['o-priya-blouse'], 'status': 'done'})
        ]),
        Turn.answer('Ready.'),
      ]);
      final r = await shop.agent(model).run(ask('mark done'));
      expect(r.modelCalls, 3);
      expect(r.proposedActions.single.candidateOrderIds, ['o-priya-blouse']);
    });

    test('an invented order id comes back as an error, not a card', () async {
      final model = ScriptedModel([
        Turn.tools([
          ('propose_set_status', {'orderIds': ['made-up'], 'status': 'done'})
        ]),
        Turn.answer('Sorry.'),
        Turn.answer("Sorry, I couldn't find that order."),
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
        Turn.answer('That amount is not valid.'),
      ]);
      final r = await shop.agent(model).run(ask('priya paid'));
      expect(r.proposedActions, isEmpty);
    });
  });

  group('limits', () {
    test('a repeated call is not run again and forces an answer', () async {
      final same = Turn.tools([('find_customers', {'nameLike': 'x'})]);
      final model = ScriptedModel([same, same, Turn.answer('Gave up.')]);
      final r = await shop.agent(model).run(ask('find x'));

      expect(model.requests[2].toolResults.last, contains('already made'));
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
