import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/ai_action/proposed_action.dart';
import 'package:stitch_lane_app/screens/widgets/ai/action/ai_standalone_action_card.dart';

ProposedAction _create({String? due}) => ProposedAction(
      id: 'a1',
      kind: ProposedActionKind.createOrders,
      candidateOrderIds: const [],
      params: {
        'customerId': 'c1',
        'customerName': 'Meena Patel',
        'orders': [
          {'title': 'Blouse', 'value': 800, if (due != null) 'dueDate': due},
          {'title': 'Pant'},
        ],
      },
    );

Widget _host(ProposedAction a,
        {Future<void> Function(ProposedAction)? onConfirm}) =>
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AiStandaloneActionCard(
            action: a,
            onConfirm: onConfirm ?? (_) async {},
            onCancel: (_) {},
          ),
        ),
      ),
    );

void main() {
  testWidgets('shows the orders and asks for a due date before saving',
      (tester) async {
    await tester.pumpWidget(_host(_create()));

    expect(find.text('New 2 orders for Meena Patel'), findsOneWidget);
    expect(find.textContaining('Blouse'), findsOneWidget);
    expect(find.text('Pick a due date'), findsOneWidget);
    final save = tester.widget<FilledButton>(find.byType(FilledButton));
    expect(save.onPressed, isNull);
  });

  testWidgets('picking one date fills every order that has none',
      (tester) async {
    ProposedAction? confirmed;
    await tester.pumpWidget(_host(_create(),
        onConfirm: (a) async => confirmed = a));

    await tester.tap(find.byType(ActionChip).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    expect(find.byType(ActionChip), findsNothing);
    final save = tester.widget<FilledButton>(find.byType(FilledButton));
    expect(save.onPressed, isNotNull);

    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();

    final orders = confirmed!.params['orders'] as List;
    expect(orders.every((o) => (o as Map)['dueDate'] != null), isTrue);
    expect((orders[0] as Map)['dueDate'], (orders[1] as Map)['dueDate']);
  });

  testWidgets('a draft message shows its text and an Open WhatsApp button',
      (tester) async {
    final msg = ProposedAction(
      id: 'm1',
      kind: ProposedActionKind.sendMessage,
      candidateOrderIds: const [],
      params: {
        'customerId': 'c1',
        'customerName': 'Priya Shah',
        'phone': '9820011111',
        'message': 'Your blouse is ready.',
      },
    );
    await tester.pumpWidget(_host(msg));

    expect(find.text('Your blouse is ready.'), findsOneWidget);
    expect(find.text('Open WhatsApp'), findsOneWidget);
    expect(find.text('Dismiss'), findsOneWidget);
  });

  testWidgets('a finished card is read-only with its result', (tester) async {
    final done = _create(due: '2026-10-30').copyWith(
        status: ActionStatus.done, resultMessage: 'Saved 2 orders for Meena.');
    await tester.pumpWidget(_host(done));

    expect(find.text('Saved 2 orders for Meena.'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
  });
}
