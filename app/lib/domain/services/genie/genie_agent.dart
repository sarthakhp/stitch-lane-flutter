import 'dart:async';
import 'dart:convert';

import 'package:langchain/langchain.dart';
import 'package:uuid/uuid.dart';

import '../../../utils/app_logger.dart';
import '../ai_action/proposed_action.dart';
import '../ai_chat_config.dart' show aiResponseSchema;
import '../ai_chat_history.dart' show ToolCallRecord;
import '../ai_chat_models.dart';
import 'genie_data.dart';
import 'genie_model.dart';
import 'genie_prompt.dart';
import 'genie_registry.dart';
import 'genie_skill_selector.dart';
import 'genie_tool.dart';

/// One user turn to run.
class GenieRequest {
  final String userMessage;
  final bool canWrite;
  final String? screen;
  final GenieCustomer? focusCustomer;
  final String? languageNames;
  final String? historyText;

  const GenieRequest({
    required this.userMessage,
    this.canWrite = true,
    this.screen,
    this.focusCustomer,
    this.languageNames,
    this.historyText,
  });
}

class GenieResult {
  final String responseText;
  final List<UiComponent> uiComponents;
  final List<ProposedAction> proposedActions;
  final List<ToolCallRecord> toolCalls;
  final AiTokenUsage usage;

  /// Model calls made (1 = answered without any tool).
  final int modelCalls;
  final Set<String> skillsLoaded;

  /// True when the step or time limit cut the run short.
  final bool stoppedEarly;

  const GenieResult({
    required this.responseText,
    required this.uiComponents,
    required this.proposedActions,
    required this.toolCalls,
    required this.usage,
    required this.modelCalls,
    required this.skillsLoaded,
    required this.stoppedEarly,
  });
}

/// The one agent behind the chat: model call, run the tools it asks for, feed
/// the results back, repeat until it answers. Everything environmental (the
/// LLM, the database, the clock) is injected, so the same loop runs in the app
/// and in tests.
class GenieAgent {
  final GenieModel model;
  final GenieToolRegistry registry;
  final GenieData data;
  final DateTime Function() now;
  final int maxModelCalls;
  final Duration maxDuration;

  GenieAgent({
    required this.model,
    required this.data,
    GenieToolRegistry? registry,
    DateTime Function()? now,
    this.maxModelCalls = 8,
    this.maxDuration = const Duration(seconds: 60),
  })  : registry = registry ?? GenieToolRegistry.standard(),
        now = now ?? DateTime.now;

  Future<GenieResult> run(GenieRequest request) async {
    final clock = now();
    final env = GenieToolEnv(data: data, now: clock);
    final skills = GenieSkillSet.forRequest(
      request.userMessage,
      canWrite: request.canWrite,
    );
    final shop = await _snapshot(clock);

    String systemPrompt() => GeniePrompt.build(
          GenieContext(
            now: clock,
            shop: shop,
            screen: request.screen,
            focusCustomer: request.focusCustomer,
            languageNames: request.languageNames,
            historyText: request.historyText,
          ),
          skills,
          canWrite: request.canWrite,
        );

    final messages = <ChatMessage>[
      ChatMessage.system(systemPrompt()),
      ChatMessage.humanText(request.userMessage),
    ];
    final runId = const Uuid().v4();
    final clockwatch = Stopwatch()..start();
    final records = <ToolCallRecord>[];
    final staged = <ProposedAction>[];
    final seenCalls = <String, int>{};
    var usage = AiTokenUsage.zero;
    var calls = 0;
    var forceText = false;
    AIChatMessage reply;

    while (true) {
      final tools = registry.specsFor(skills.toolNames,
          canWrite: request.canWrite);
      final r = await model.generate(
        messages: messages,
        tools: tools,
        responseSchema: aiResponseSchema,
        runId: runId,
        forceTextOnly: forceText,
      );
      calls++;
      usage = usage + r.usage;
      reply = r.message;
      messages.add(reply);
      if (reply.toolCalls.isEmpty) break;
      if (forceText) break; // asked for text only but it still wants tools

      final outcomes = await Future.wait([
        for (final call in reply.toolCalls)
          _execute(call, env, canWrite: request.canWrite),
      ]);
      for (var i = 0; i < reply.toolCalls.length; i++) {
        final call = reply.toolCalls[i];
        var out = outcomes[i];

        if (out.unlockSkill != null && !skills.load(out.unlockSkill!)) {
          out = GenieToolResult.error(
              'Skill "${out.unlockSkill}" is not available on this device.');
        }
        final staging = out.staged;
        if (staging != null) _addStaged(staged, staging);

        final signature = '${call.name}:${jsonEncode(call.arguments)}';
        seenCalls[signature] = (seenCalls[signature] ?? 0) + 1;

        records.add(ToolCallRecord(
          id: call.id,
          name: call.name,
          arguments: call.arguments,
          response: out.content,
        ));
        messages.add(ChatMessage.tool(toolCallId: call.id, content: out.content));
      }

      // A loop (same call three times) or the budget running out: make the
      // model answer with what it has rather than spin.
      final looping = seenCalls.values.any((n) => n >= 3);
      final overBudget =
          calls >= maxModelCalls || clockwatch.elapsed >= maxDuration;
      forceText = looping || overBudget;
      messages[0] = ChatMessage.system(systemPrompt());
    }

    final stoppedEarly = reply.toolCalls.isNotEmpty;
    final parsed = _parse(reply.contentAsString);
    var text = parsed.text.trim();
    if (text.isEmpty) {
      text = staged.isNotEmpty
          ? 'Ready. Tap Confirm to apply.'
          : (stoppedEarly
              ? 'That took too many steps. Please try again, a bit simpler.'
              : '');
    }

    AppLogger.info('GENIE: calls=$calls tools=${records.map((r) => r.name).join(',')} '
        'skills=${skills.loadedIds.join(',')} staged=${staged.length} '
        'tokens=${usage.totalTokens} ms=${clockwatch.elapsedMilliseconds}');

    return GenieResult(
      responseText: text,
      uiComponents: parsed.components,
      proposedActions: staged,
      toolCalls: records,
      usage: usage,
      modelCalls: calls,
      skillsLoaded: skills.loadedIds,
      stoppedEarly: stoppedEarly,
    );
  }

  Future<GenieShopSnapshot> _snapshot(DateTime clock) async {
    try {
      return await data.snapshot(clock);
    } catch (e) {
      // A bad count must never stop her asking a question.
      AppLogger.warning('GENIE: shop snapshot failed: $e');
      return GenieShopSnapshot.empty;
    }
  }

  Future<GenieToolResult> _execute(
    AIChatMessageToolCall call,
    GenieToolEnv env, {
    required bool canWrite,
  }) async {
    final tool = registry[call.name];
    if (tool == null) {
      return GenieToolResult.error(
          '"${call.name}" is not a tool. Available: ${registry.names.join(', ')}.');
    }
    // Hiding a tool from the model is not enough: a made-up call must not run.
    if (!canWrite && tool.mutatesData) {
      return GenieToolResult.error(
          'This device is read-only; "${call.name}" is not available.');
    }
    try {
      return await tool.run(call.arguments, env);
    } catch (e) {
      AppLogger.warning('GENIE: tool ${call.name} failed: $e');
      return GenieToolResult.error('${call.name} failed: $e');
    }
  }

  /// Adds [action] unless it duplicates a staged one; same-change order
  /// actions merge into a single card with the union of their orders.
  static void _addStaged(List<ProposedAction> staged, ProposedAction action) {
    if (action.isStandalone) {
      final dup = staged.any((a) =>
          a.kind == action.kind && jsonEncode(a.params) == jsonEncode(action.params));
      if (!dup) staged.add(action);
      return;
    }
    final i = staged.indexWhere((a) => a.sameChange(action));
    if (i < 0) {
      staged.add(action);
      return;
    }
    staged[i] = staged[i].copyWith(candidateOrderIds: {
      ...staged[i].candidateOrderIds,
      ...action.candidateOrderIds,
    }.toList());
  }

  static ({String text, List<UiComponent> components}) _parse(String raw) {
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final text = json['response_text'] as String? ?? raw;
      final components = (json['ui_components'] as List<dynamic>?)
              ?.map((e) => UiComponent.fromJson(e as Map<String, dynamic>))
              .toList() ??
          <UiComponent>[];
      return (text: text, components: components);
    } catch (_) {
      return (text: raw, components: <UiComponent>[]);
    }
  }
}
