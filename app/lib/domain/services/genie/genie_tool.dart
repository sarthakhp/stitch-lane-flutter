import 'package:langchain/langchain.dart';

import '../ai_action/proposed_action.dart';
import 'genie_data.dart';

enum GenieToolKind {
  /// Looks something up; safe to run immediately and in parallel.
  read,

  /// Stages a change for the user to confirm. Never writes.
  stage,

  /// Changes the agent's own state (e.g. loading a skill).
  control,
}

/// What the agent hands to a tool besides its arguments.
class GenieToolEnv {
  final GenieData data;
  final DateTime now;
  const GenieToolEnv({required this.data, required this.now});

  DateTime get today => DateTime(now.year, now.month, now.day);
}

/// A tool's reply: text for the model, plus optional side effects for the
/// agent loop to apply.
class GenieToolResult {
  final String content;
  final ProposedAction? staged;
  final String? unlockSkill;
  final bool isError;

  const GenieToolResult(this.content,
      {this.staged, this.unlockSkill, this.isError = false});

  /// A recoverable failure: the model reads [message] and tries again.
  factory GenieToolResult.error(String message) =>
      GenieToolResult('{"error": ${_quote(message)}}', isError: true);

  static String _quote(String s) =>
      '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"').replaceAll('\n', ' ')}"';
}

typedef GenieToolRun = Future<GenieToolResult> Function(
    Map<String, dynamic> args, GenieToolEnv env);

class GenieTool {
  final ToolSpec spec;
  final GenieToolKind kind;
  final GenieToolRun run;

  /// True when confirming the staged change writes to the shop's data. A
  /// read-only device never gets these tools. (Drafting a WhatsApp message
  /// stages something but writes nothing.)
  final bool mutatesData;

  const GenieTool({
    required this.spec,
    required this.kind,
    required this.run,
    this.mutatesData = false,
  });

  String get name => spec.name;
}
