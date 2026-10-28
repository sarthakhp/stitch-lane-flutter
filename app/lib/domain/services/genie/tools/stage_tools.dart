import 'package:langchain/langchain.dart';
import 'package:uuid/uuid.dart';

import '../../ai_action/ai_action_tools.dart';
import '../../ai_action/proposed_action.dart';
import '../../ai_action/proposed_action_factory.dart';
import '../genie_tool.dart';

class GenieStageToolNames {
  GenieStageToolNames._();
  static const addOrderNote = 'propose_add_order_note';
  static const createOrders = 'propose_create_orders';
  static const addMeasurement = 'propose_add_measurement';
  static const addCustomer = 'propose_add_customer';
  static const draftMessage = 'draft_message';
}

/// Tools that stage a change for the user to confirm. None of them writes:
/// each validates its arguments against the real data (so a made-up id comes
/// back to the model as an error it can fix) and returns a [ProposedAction].
class GenieStageTools {
  GenieStageTools._();

  /// Told to the model after every successful staging.
  static const stagedNote =
      'Staged for the user to confirm. If the user asked for more changes, '
      'stage them too; otherwise reply with one short sentence.';

  static String _staged([Map<String, Object?> extra = const {}]) {
    final parts = [
      '"staged": true',
      for (final e in extra.entries) '"${e.key}": ${_json(e.value)}',
      '"note": "$stagedNote"',
    ];
    return '{${parts.join(', ')}}';
  }

  static String _json(Object? v) =>
      v is String ? '"${v.replaceAll('"', r'\"')}"' : '$v';

  static List<GenieTool> build() => [
        ..._orderChanges(),
        _addOrderNote,
        _createOrders,
        _addMeasurement,
        _addCustomer,
        _draftMessage,
      ];

  // ── changes to existing orders ───────────────────────────────────────────

  static List<GenieTool> _orderChanges() => [
        for (final spec in aiActionToolSpecs)
          GenieTool(
            spec: spec,
            kind: GenieToolKind.stage,
            mutatesData: true,
            run: (args, env) async {
              final ids = ((args['orderIds'] as List?) ?? const [])
                  .map((e) => e.toString())
                  .where((e) => e.isNotEmpty)
                  .toList();
              if (ids.isEmpty) {
                return GenieToolResult.error(
                    'orderIds is empty. Find the order first and pass its id.');
              }
              final known = <String>[];
              for (final id in ids) {
                if (await env.data.orderDetails(id) != null) known.add(id);
              }
              if (known.isEmpty) {
                return GenieToolResult.error(
                    'None of those order ids exist. Use ids returned by a '
                    'lookup tool, never invent them.');
              }
              final problem = _invalidOrderArgs(spec.name, args, env.today);
              if (problem != null) return GenieToolResult.error(problem);

              final action = ProposedActionFactory.build(
                  spec.name, {...args, 'orderIds': known});
              return GenieToolResult(_staged(), staged: action);
            },
          ),
      ];

  static String? _invalidOrderArgs(
      String tool, Map<String, dynamic> args, DateTime today) {
    switch (tool) {
      case AiActionToolNames.proposeSetStatus:
        const ok = {'pending', 'ready', 'done'};
        return ok.contains(args['status'])
            ? null
            : 'status must be pending, ready or done.';
      case AiActionToolNames.proposeRecordPayment:
        final amount = args['amount'];
        if (amount != null && (amount is! num || amount <= 0)) {
          return 'amount must be a positive number of rupees (or omitted to '
              'pay the full remaining).';
        }
        return null;
      case AiActionToolNames.proposeSetPrice:
        final value = args['value'];
        return (value is num && value >= 0)
            ? null
            : 'value must be a price in rupees, zero or more.';
      case AiActionToolNames.proposeSetDueDate:
        return _dateProblem(args['dueDate'], today);
    }
    return null;
  }

  /// null when [raw] is a valid ISO date that is not in the past.
  static String? _dateProblem(Object? raw, DateTime today) {
    final parsed = raw is String ? DateTime.tryParse(raw.trim()) : null;
    if (parsed == null) {
      return 'Dates must be ISO YYYY-MM-DD. Resolve words like "next Friday" '
          'from today\'s date.';
    }
    final day = DateTime(parsed.year, parsed.month, parsed.day);
    if (day.isBefore(today)) {
      return '${raw as String} is in the past (today is '
          '${_iso(today)}). Re-check the date you resolved.';
    }
    return null;
  }

  static String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static final _addOrderNote = GenieTool(
    kind: GenieToolKind.stage,
    mutatesData: true,
    spec: const ToolSpec(
      name: GenieStageToolNames.addOrderNote,
      description:
          'Propose adding a note (fabric, style, instruction, reminder) to '
          'one or more existing orders. Stages it for the user to confirm.',
      inputJsonSchema: {
        'type': 'object',
        'properties': {
          'orderIds': {
            'type': 'array',
            'items': {'type': 'string'},
          },
          'note': {'type': 'string', 'description': 'The note, one line.'},
        },
        'required': ['orderIds', 'note'],
      },
    ),
    run: (args, env) async {
      final note = (args['note'] as String?)?.trim() ?? '';
      if (note.isEmpty) return GenieToolResult.error('note is empty.');
      final ids = ((args['orderIds'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList();
      final known = <String>[];
      for (final id in ids) {
        if (await env.data.orderDetails(id) != null) known.add(id);
      }
      if (known.isEmpty) {
        return GenieToolResult.error(
            'No such order. Use ids returned by a lookup tool.');
      }
      return GenieToolResult(
        _staged(),
        staged: ProposedAction(
          id: const Uuid().v4(),
          kind: ProposedActionKind.addOrderNote,
          params: {'note': note},
          candidateOrderIds: known,
        ),
      );
    },
  );

  // ── standalone changes ───────────────────────────────────────────────────

  static final _createOrders = GenieTool(
    kind: GenieToolKind.stage,
    mutatesData: true,
    spec: const ToolSpec(
      name: GenieStageToolNames.createOrders,
      description:
          'Propose creating one or more new orders for ONE customer, '
          'optionally with a measurement record. Pass customerId for an '
          'existing customer or newCustomer for someone new. Stages it for '
          'the user to confirm; nothing is saved until she does.',
      inputJsonSchema: {
        'type': 'object',
        'properties': {
          'customerId': {
            'type': 'string',
            'description': 'Existing customer id from find_customers.',
          },
          'newCustomer': {
            'type': 'object',
            'description': 'Only when the customer is not in the app yet.',
            'properties': {
              'name': {'type': 'string'},
              'phone': {'type': 'string'},
            },
            'required': ['name'],
          },
          'orders': {
            'type': 'array',
            'description': 'One entry per garment / stitching job.',
            'items': {
              'type': 'object',
              'properties': {
                'title': {
                  'type': 'string',
                  'description': 'Short garment label, e.g. "Blouse".',
                },
                'value': {
                  'type': 'integer',
                  'description':
                      'Price in rupees. OMIT when not decided (0 is a real price).',
                },
                'dueDate': {
                  'type': 'string',
                  'description':
                      'ISO YYYY-MM-DD. OMIT unless the tailor said a date.',
                },
                'description': {
                  'type': 'string',
                  'description':
                      'Notes for this garment (fabric, style, charges) as '
                      '"- **Label:** value" bullets. No body measurements.',
                },
              },
              'required': ['title'],
            },
          },
          'measurement': {
            'type': 'string',
            'description':
                'Body measurements as markdown ("### Blouse" then '
                '"- **Bust:** 39" bullets). OMIT when none were given.',
          },
        },
        'required': ['orders'],
      },
    ),
    run: (args, env) async {
      final rawOrders = args['orders'];
      if (rawOrders is! List || rawOrders.isEmpty) {
        return GenieToolResult.error('orders must list at least one order.');
      }
      if (rawOrders.length > 12) {
        return GenieToolResult.error('At most 12 orders at a time.');
      }

      String customerName;
      final customerId = (args['customerId'] as String?)?.trim();
      final fresh = args['newCustomer'];
      Map<String, dynamic>? newCustomer;
      if (customerId != null && customerId.isNotEmpty) {
        final found = await env.data.customerById(customerId);
        if (found == null) {
          return GenieToolResult.error(
              'No customer with that id. Use find_customers to get it.');
        }
        customerName = found.name;
      } else if (fresh is Map &&
          ((fresh['name'] as String?)?.trim().isNotEmpty ?? false)) {
        customerName = (fresh['name'] as String).trim();
        final phone = (fresh['phone'] as String?)?.trim();
        newCustomer = {
          'name': customerName,
          if (phone != null && phone.isNotEmpty) 'phone': phone,
        };
        final same = await env.data.customersNamed(customerName);
        final exact = same
            .where((c) => c.name.toLowerCase() == customerName.toLowerCase())
            .toList();
        if (exact.isNotEmpty) {
          return GenieToolResult.error(
              'A customer named "$customerName" already exists '
              '(id ${exact.first.id}). Use customerId, or ask the user if '
              'this is a different person.');
        }
      } else {
        return GenieToolResult.error(
            'Give customerId (existing) or newCustomer.name (new).');
      }

      final orders = <Map<String, dynamic>>[];
      var missingDue = 0;
      for (final raw in rawOrders) {
        if (raw is! Map) {
          return GenieToolResult.error('Each order must be an object.');
        }
        final title = (raw['title'] as String?)?.trim() ?? '';
        if (title.isEmpty) {
          return GenieToolResult.error('Every order needs a title.');
        }
        final value = raw['value'];
        if (value != null && (value is! num || value < 0)) {
          return GenieToolResult.error(
              'value must be rupees, zero or more (or omitted).');
        }
        final due = raw['dueDate'];
        if (due != null && !(due is String && due.trim().isEmpty)) {
          final problem = _dateProblem(due, env.today);
          if (problem != null) return GenieToolResult.error(problem);
        } else {
          missingDue++;
        }
        final notes = (raw['description'] as String?)?.trim();
        orders.add({
          'title': title,
          if (value != null) 'value': (value as num).toInt(),
          if (due is String && due.trim().isNotEmpty) 'dueDate': due.trim(),
          if (notes != null && notes.isNotEmpty) 'description': notes,
        });
      }

      final measurement = (args['measurement'] as String?)?.trim();
      final action = ProposedAction(
        id: const Uuid().v4(),
        kind: ProposedActionKind.createOrders,
        params: {
          if (customerId != null && customerId.isNotEmpty)
            'customerId': customerId,
          if (newCustomer != null) 'newCustomer': newCustomer,
          'customerName': customerName,
          'orders': orders,
          if (measurement != null && measurement.isNotEmpty)
            'measurement': measurement,
        },
        candidateOrderIds: const [],
      );
      return GenieToolResult(
        _staged({'orders': orders.length, 'missing_due_date': missingDue}),
        staged: action,
      );
    },
  );

  static final _addMeasurement = GenieTool(
    kind: GenieToolKind.stage,
    mutatesData: true,
    spec: const ToolSpec(
      name: GenieStageToolNames.addMeasurement,
      description:
          'Propose saving a measurement record for an existing customer '
          '(without any order). Stages it for the user to confirm.',
      inputJsonSchema: {
        'type': 'object',
        'properties': {
          'customerId': {'type': 'string'},
          'text': {
            'type': 'string',
            'description':
                'Markdown: "### Garment" heading, then "- **Label:** value" '
                'bullets. Keep every measurement, words as spoken.',
          },
        },
        'required': ['customerId', 'text'],
      },
    ),
    run: (args, env) async {
      final id = (args['customerId'] as String?)?.trim() ?? '';
      final text = (args['text'] as String?)?.trim() ?? '';
      if (text.isEmpty) return GenieToolResult.error('text is empty.');
      final customer = id.isEmpty ? null : await env.data.customerById(id);
      if (customer == null) {
        return GenieToolResult.error(
            'No customer with that id. Use find_customers to get it.');
      }
      return GenieToolResult(
        _staged(),
        staged: ProposedAction(
          id: const Uuid().v4(),
          kind: ProposedActionKind.addMeasurement,
          params: {
            'customerId': id,
            'customerName': customer.name,
            'text': text,
          },
          candidateOrderIds: const [],
        ),
      );
    },
  );

  static final _addCustomer = GenieTool(
    kind: GenieToolKind.stage,
    mutatesData: true,
    spec: const ToolSpec(
      name: GenieStageToolNames.addCustomer,
      description:
          'Propose adding a new customer. Stages it for the user to confirm.',
      inputJsonSchema: {
        'type': 'object',
        'properties': {
          'name': {'type': 'string'},
          'phone': {'type': 'string'},
          'notes': {'type': 'string'},
          'allowDuplicate': {
            'type': 'boolean',
            'description':
                'Only true after the user said this is a different person '
                'with the same name.',
          },
        },
        'required': ['name'],
      },
    ),
    run: (args, env) async {
      final name = (args['name'] as String?)?.trim() ?? '';
      if (name.isEmpty) return GenieToolResult.error('name is empty.');
      if (args['allowDuplicate'] != true) {
        final same = (await env.data.customersNamed(name))
            .where((c) => c.name.toLowerCase() == name.toLowerCase())
            .toList();
        if (same.isNotEmpty) {
          return GenieToolResult.error(
              'A customer named "$name" already exists (id ${same.first.id}). '
              'Use that customer, or ask the user if this is a different '
              'person.');
        }
      }
      final phone = (args['phone'] as String?)?.trim();
      final notes = (args['notes'] as String?)?.trim();
      return GenieToolResult(
        _staged(),
        staged: ProposedAction(
          id: const Uuid().v4(),
          kind: ProposedActionKind.addCustomer,
          params: {
            'name': name,
            if (phone != null && phone.isNotEmpty) 'phone': phone,
            if (notes != null && notes.isNotEmpty) 'notes': notes,
          },
          candidateOrderIds: const [],
        ),
      );
    },
  );

  static final _draftMessage = GenieTool(
    kind: GenieToolKind.stage,
    spec: const ToolSpec(
      name: GenieStageToolNames.draftMessage,
      description:
          'Draft a WhatsApp message to a customer (order ready, payment '
          'reminder, pickup, thanks). The user taps to open WhatsApp with the '
          'text filled in and presses send herself; nothing is sent by the '
          'app.',
      inputJsonSchema: {
        'type': 'object',
        'properties': {
          'customerId': {'type': 'string'},
          'message': {
            'type': 'string',
            'description': 'Ready to send, in the language the user asked for.',
          },
        },
        'required': ['customerId', 'message'],
      },
    ),
    run: (args, env) async {
      final id = (args['customerId'] as String?)?.trim() ?? '';
      final message = (args['message'] as String?)?.trim() ?? '';
      if (message.isEmpty) return GenieToolResult.error('message is empty.');
      final customer = id.isEmpty ? null : await env.data.customerById(id);
      if (customer == null) {
        return GenieToolResult.error(
            'No customer with that id. Use find_customers to get it.');
      }
      final phone = customer.phone?.trim() ?? '';
      if (phone.isEmpty) {
        return GenieToolResult.error(
            '${customer.name} has no phone number saved, so nothing can be '
            'drafted. Tell the user plainly and stop; do not stage anything '
            'else.');
      }
      return GenieToolResult(
        _staged(),
        staged: ProposedAction(
          id: const Uuid().v4(),
          kind: ProposedActionKind.sendMessage,
          params: {
            'customerId': id,
            'customerName': customer.name,
            'phone': phone,
            'message': message,
          },
          candidateOrderIds: const [],
        ),
      );
    },
  );
}
