import 'package:flutter_test/flutter_test.dart';
import 'package:langchain/langchain.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stitch_lane_app/backend/database/sqlite_database.dart';
import 'package:stitch_lane_app/backend/models/customer.dart';
import 'package:stitch_lane_app/backend/models/order.dart';
import 'package:stitch_lane_app/backend/models/order_status.dart';
import 'package:stitch_lane_app/backend/models/payment_entry.dart';
import 'package:stitch_lane_app/backend/repositories/sqlite_customer_repository.dart';
import 'package:stitch_lane_app/backend/repositories/sqlite_measurement_repository.dart';
import 'package:stitch_lane_app/backend/repositories/sqlite_order_repository.dart';
import 'package:stitch_lane_app/domain/services/ai_chat_models.dart';
import 'package:stitch_lane_app/domain/services/ai_gateway/gemini_rest_serializer.dart';
import 'package:stitch_lane_app/domain/services/genie/genie_agent.dart';
import 'package:stitch_lane_app/domain/services/genie/genie_data.dart';
import 'package:stitch_lane_app/domain/services/genie/genie_model.dart';
import 'package:stitch_lane_app/domain/state/customer_state.dart';
import 'package:stitch_lane_app/domain/state/measurement_state.dart';
import 'package:stitch_lane_app/domain/state/order_state.dart';
import 'package:stitch_lane_app/domain/services/ai_action/standalone_action_runner.dart';

/// "Today" for every genie test, so relative dates are deterministic.
final genieToday = DateTime(2026, 10, 28, 11, 30); // Wednesday

/// One scripted model turn.
class Turn {
  final List<(String name, Map<String, dynamic> args)> calls;
  final String? text;
  const Turn._(this.calls, this.text);

  /// The model asks for these tools (more than one = parallel calls).
  Turn.tools(List<(String, Map<String, dynamic>)> calls) : this._(calls, null);

  /// The model answers with the JSON the real one would produce.
  Turn.answer(String responseText,
      {List<Map<String, String>> ui = const [], List<String> replies = const []})
      : this._(const [], _json(responseText, ui, replies));

  /// The model ignores the JSON schema and replies with plain text.
  const Turn.raw(String text) : this._(const [], text);

  static String _json(String text, List<Map<String, String>> ui,
      [List<String> replies = const []]) {
    final comps = ui.map((u) => '{"type":"${u['type']}","id":"${u['id']}"}');
    final quick = replies.map(_q).join(',');
    return '{"response_text":${_q(text)},"ui_components":[${comps.join(',')}],'
        '"quick_replies":[$quick]}';
  }

  static String _q(String s) => '"${s.replaceAll('"', r'\"')}"';
}

/// A model that replays [turns] in order and records every request it got, so
/// tests can assert on what the agent sent (tools offered, results fed back).
class ScriptedModel implements GenieModel {
  final List<Turn> turns;
  final requests = <RecordedRequest>[];

  /// Per model call: whether a voice clip was attached.
  final audioSeen = <bool>[];

  /// Per model call: the tools it was forced to pick from, if any.
  final forcedTools = <Set<String>?>[];
  var _next = 0;
  var _callSeq = 0;

  /// Throws on any call that carries a voice clip, like a model or network
  /// that can't take audio.
  final bool rejectAudio;

  ScriptedModel(this.turns, {this.rejectAudio = false});

  @override
  Future<GenieModelReply> generate({
    required List<ChatMessage> messages,
    required List<ToolSpec> tools,
    Map<String, dynamic>? responseSchema,
    required String runId,
    bool forceTextOnly = false,
    ChatAudioPart? userAudio,
    void Function(String answerSoFar)? onPartialAnswer,
    Set<String>? forceToolNames,
  }) async {
    if (rejectAudio && userAudio != null) {
      throw Exception('audio not accepted');
    }
    audioSeen.add(userAudio != null);
    forcedTools.add(forceToolNames);
    requests.add(RecordedRequest(
      messages: List.of(messages),
      toolNames: tools.map((t) => t.name).toSet(),
      forceTextOnly: forceTextOnly,
    ));
    if (_next >= turns.length) {
      fail('Model called ${requests.length} times but only ${turns.length} '
          'turns were scripted.');
    }
    final turn = turns[_next++];
    const usage =
        AiTokenUsage(promptTokens: 100, responseTokens: 20, totalTokens: 120);
    if (turn.text != null) {
      return GenieModelReply(AIChatMessage(content: turn.text!), usage);
    }
    return GenieModelReply(
      AIChatMessage(content: '', toolCalls: [
        for (final (name, args) in turn.calls)
          AIChatMessageToolCall(
            id: '$name#${_callSeq++}',
            name: name,
            argumentsRaw: args.toString(),
            arguments: args,
          ),
      ]),
      usage,
    );
  }
}

class RecordedRequest {
  final List<ChatMessage> messages;
  final Set<String> toolNames;
  final bool forceTextOnly;
  RecordedRequest({
    required this.messages,
    required this.toolNames,
    required this.forceTextOnly,
  });

  String get systemPrompt => (messages.first as SystemChatMessage).content;

  /// The user's first message as the model saw it: live shop data, then hers.
  String get firstUserText =>
      messages.whereType<HumanChatMessage>().first.contentAsString;

  /// Text of every tool message sent on this request.
  List<String> get toolResults => [
        for (final m in messages)
          if (m is ToolChatMessage) m.contentAsString,
      ];
}

/// A real (ffi) SQLite database, repositories and states, seeded with a small
/// shop. The agent's tools run their real queries against it.
class TestShop {
  late final SqliteCustomerRepository customers;
  late final SqliteOrderRepository orders;
  late final SqliteMeasurementRepository measurements;
  final customerState = CustomerState();
  final orderState = OrderState();
  final measurementState = MeasurementState();

  static const priya = 'cust-priya';
  static const priya2 = 'cust-priya-2'; // a different Priya
  static const meena = 'cust-meena';

  static Future<TestShop> open(String dbName) async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SqliteDatabase.databaseNameForTesting = dbName;
    await SqliteDatabase.deleteDb();
    final shop = TestShop()
      ..customers = SqliteCustomerRepository()
      ..orders = SqliteOrderRepository()
      ..measurements = SqliteMeasurementRepository();
    await shop._seed();
    return shop;
  }

  Future<void> _seed() async {
    final created = DateTime(2026, 9, 1);
    await customers.addCustomer(Customer(
        id: priya, name: 'Priya Shah', phoneNumber: '9820011111', created: created));
    await customers.addCustomer(Customer(
        id: priya2, name: 'Priya Desai', phoneNumber: '9820022222', created: created));
    await customers.addCustomer(
        Customer(id: meena, name: 'Meena Patel', created: created));

    await orders.addOrder(Order(
      id: 'o-priya-blouse',
      customerId: priya,
      title: 'Blouse',
      dueDate: DateTime(2026, 10, 28), // today
      created: DateTime(2026, 10, 20),
      value: 800,
      totalPaidAmount: 300,
      payments: [PaymentEntry(id: 'p0', date: DateTime(2026, 10, 21), amount: 300)],
    ));
    await orders.addOrder(Order(
      id: 'o-priya-kurti',
      customerId: priya,
      title: 'Kurti',
      dueDate: DateTime(2026, 10, 25), // overdue
      created: DateTime(2026, 10, 18),
      value: 1200,
      status: OrderStatus.ready,
    ));
    await orders.addOrder(Order(
      id: 'o-meena-suit',
      customerId: meena,
      title: 'Suit',
      dueDate: DateTime(2026, 11, 5),
      created: DateTime(2026, 10, 22),
      value: null,
    ));
  }

  StandaloneActionDeps deps() => StandaloneActionDeps(
        customerState: customerState,
        customerRepo: customers,
        orderState: orderState,
        orderRepo: orders,
        measurementState: measurementState,
        measurementRepo: measurements,
        now: () => genieToday,
      );

  GenieAgent agent(GenieModel model, {int maxModelCalls = 8}) => GenieAgent(
        model: model,
        data: const SqliteGenieData(),
        now: () => genieToday,
        maxModelCalls: maxModelCalls,
      );

  Future<void> close() => SqliteDatabase.deleteDb();
}
