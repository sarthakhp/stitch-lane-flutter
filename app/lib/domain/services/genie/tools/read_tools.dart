import 'dart:convert';

import 'package:toonx/toonx.dart' as toonx;

import '../../ai_query/ai_query_dispatcher.dart';
import '../../ai_query/ai_query_tools.dart';
import '../genie_tool.dart';
import 'package:langchain/langchain.dart';

class GenieReadToolNames {
  GenieReadToolNames._();
  static const getMeasurements = 'get_measurements';
  static const getOrderDetails = 'get_order_details';
}

/// Lookup tools. The seven shared query tools are wrapped so the agent has a
/// single registry; two more cover what the chat could not see before: a
/// customer's measurement text and one order's notes and payment history.
class GenieReadTools {
  GenieReadTools._();

  static List<GenieTool> build() => [
        for (final spec in aiQueryToolSpecs)
          GenieTool(
            spec: spec,
            kind: GenieToolKind.read,
            run: (args, env) async {
              final result = await AiQueryDispatcher.dispatch(spec.name, args);
              return GenieToolResult(toonx.encode(result.toJson()));
            },
          ),
        _getMeasurements,
        _getOrderDetails,
      ];

  static final _getMeasurements = GenieTool(
    kind: GenieToolKind.read,
    spec: const ToolSpec(
      name: GenieReadToolNames.getMeasurements,
      description:
          'A customer\'s saved measurement records (newest first), as the '
          'text the tailor wrote. Use it for "her measurements", "same as '
          'last time" and before saving new ones.',
      inputJsonSchema: {
        'type': 'object',
        'properties': {
          'customerId': {'type': 'string'},
          'limit': {
            'type': 'integer',
            'description': 'How many records, newest first. Default 3.',
          },
        },
        'required': ['customerId'],
      },
    ),
    run: (args, env) async {
      final id = (args['customerId'] as String?)?.trim() ?? '';
      if (id.isEmpty) return GenieToolResult.error('customerId is required.');
      final limit = ((args['limit'] as num?)?.toInt() ?? 3).clamp(1, 10);
      final rows = await env.data.measurementsFor(id, limit: limit);
      return GenieToolResult(jsonEncode({
        'count': rows.length,
        'measurements': rows,
      }));
    },
  );

  static final _getOrderDetails = GenieTool(
    kind: GenieToolKind.read,
    spec: const ToolSpec(
      name: GenieReadToolNames.getOrderDetails,
      description:
          'Everything about one order: notes, price, payments so far, '
          'status and due date. Use it when asked what was said or decided '
          'about a specific order.',
      inputJsonSchema: {
        'type': 'object',
        'properties': {
          'orderId': {'type': 'string'},
        },
        'required': ['orderId'],
      },
    ),
    run: (args, env) async {
      final id = (args['orderId'] as String?)?.trim() ?? '';
      if (id.isEmpty) return GenieToolResult.error('orderId is required.');
      final order = await env.data.orderDetails(id);
      if (order == null) return GenieToolResult.error('No order with that id.');
      return GenieToolResult(jsonEncode(order));
    },
  );
}
