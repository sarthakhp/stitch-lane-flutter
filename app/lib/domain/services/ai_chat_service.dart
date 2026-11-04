import 'dart:convert';
import 'dart:io';

import 'package:langchain_google/langchain_google.dart' show clearThoughtSignatureCache;
import '../../backend/backend.dart';
import '../../utils/app_logger.dart';
import 'ai_action/proposed_action.dart';
import 'ai_gateway/ai_error.dart';
import 'ai_gateway/gemini_rest_serializer.dart' show ChatAudioPart;
import 'ai_gateway/wallet_worker_client.dart';
import 'ai_chat_config.dart';
import 'ai_chat_history.dart';
import 'ai_chat_models.dart';
import 'ai_runtime_config.dart';
import 'genie/genie_agent.dart';
import 'genie/genie_data.dart';
import 'genie/genie_model.dart';
import 'genie/genie_step.dart';
import 'genie/history_replay.dart';

class AiChatService {
  List<ChatExchange> _exchanges = [];

  /// Skills loaded so far in this chat; carried into each request so the
  /// system prompt and tool list stay identical between messages.
  Set<String> _skills = {};
  AiTokenUsage _sessionUsage = AiTokenUsage.zero;

  AiTokenUsage get sessionUsage => _sessionUsage;

  Future<List<AiChatMessage>> loadChat({String modelName = defaultAiChatModel, bool canWrite = true}) async {
    _exchanges = await AiChatHistory.load();

    final savedUsage = await AiChatHistory.loadUsage();
    if (savedUsage != null) {
      _sessionUsage = AiTokenUsage(
        promptTokens: savedUsage['promptTokens'] ?? 0,
        responseTokens: savedUsage['responseTokens'] ?? 0,
        totalTokens: savedUsage['totalTokens'] ?? 0,
      );
    }

    return _exchanges
        .expand((e) => [
              AiChatMessage(text: e.userText, isUser: true),
              AiChatMessage(
                text: e.assistantText,
                isUser: false,
                uiComponents: e.uiComponents,
                proposedActions: e.proposedActions,
                steps: e.toolCalls,
              ),
            ])
        .toList();
  }

  Future<void> saveChat() async {
    await AiChatHistory.save(_exchanges);
    await AiChatHistory.saveUsage({
      'promptTokens': _sessionUsage.promptTokens,
      'responseTokens': _sessionUsage.responseTokens,
      'totalTokens': _sessionUsage.totalTokens,
    });
  }

  Future<void> clearChat() async {
    _exchanges.clear();
    _skills = {};
    _sessionUsage = AiTokenUsage.zero;
    await AiChatHistory.clear();
  }

  /// Off: the recording is already transcribed with her shop's context, so
  /// handing the model the audio too would only add cost. Flip to also send it.
  static const sendVoiceClipToModel = false;

  /// About 30 s of 16 kHz mono; longer clips go as text only.
  static const _maxClipBytes = 1000000;

  /// The recording as an inline audio part, or null if there is none, it is
  /// too long, or it can't be read (the text still carries the request).
  static Future<ChatAudioPart?> _clipFrom(String? wavPath) async {
    if (wavPath == null || !sendVoiceClipToModel) return null;
    try {
      final file = File(wavPath);
      if (await file.length() > _maxClipBytes) return null;
      return ChatAudioPart(
        base64Data: base64Encode(await file.readAsBytes()),
        mimeType: 'audio/wav',
      );
    } catch (_) {
      return null;
    }
  }

  Future<AiChatResponse> sendMessage(
    String userMessage, {
    required CustomerRepository customerRepo,
    required OrderRepository orderRepo,
    String modelName = defaultAiChatModel,
    bool canWrite = true,
    String? screen,
    Customer? focusCustomer,
    String? languageNames,
    String? audioWavPath,
    void Function(String answerSoFar)? onPartialAnswer,
    void Function(GenieStep step)? onStep,
    GenieData data = const SqliteGenieData(),
  }) async {
    try {
      final clip = await _clipFrom(audioWavPath);
      final agent = GenieAgent(
        model: GatewayGenieModel(
          modelName: AiRuntimeConfig.chatModel ?? modelName,
          thinkingLevel: AiRuntimeConfig.thinkingLevel,
        ),
        data: data,
      );
      final result = await agent.run(GenieRequest(
        userMessage: userMessage,
        canWrite: canWrite,
        screen: screen,
        focusCustomer: focusCustomer == null
            ? null
            : GenieCustomer(
                id: focusCustomer.id,
                name: focusCustomer.name,
                phone: focusCustomer.phoneNumber,
              ),
        languageNames: languageNames,
        priorMessages: HistoryReplay.build(_exchanges),
        carriedSkills: _skills,
        justDiscussedCustomerId: HistoryReplay.lastDiscussedCustomerId(_exchanges),
        audio: clip,
        onPartialAnswer: onPartialAnswer,
        onStep: onStep,
      ));
      _skills = {..._skills, ...result.skillsLoaded};

      final enriched = await _enrichComponents(
        result.uiComponents,
        customerRepo,
        orderRepo,
      );
      final enrichedActions = await _enrichActions(
        result.proposedActions,
        customerRepo,
        orderRepo,
      );

      // Drop navigation cards for orders that are already action candidates, so
      // a proposed change never shows a duplicate (action card + nav card).
      final actionOrderIds =
          enrichedActions.expand((a) => a.candidateOrderIds).toSet();
      final components = enriched
          .where((c) => !(c.type == 'order' && actionOrderIds.contains(c.id)))
          .toList();

      _exchanges.add(ChatExchange(
        userText: userMessage,
        assistantText: result.responseText,
        toolCalls: result.toolCalls,
        uiComponents: components,
        proposedActions: enrichedActions,
        customerId: result.discussedCustomerId,
      ));
      _sessionUsage = _sessionUsage + result.usage;

      return AiChatResponse(
        text: result.responseText,
        usage: result.usage,
        uiComponents: components,
        proposedActions: enrichedActions,
        quickReplies: result.quickReplies,
        heardText: result.heardText,
        steps: result.toolCalls,
      );
    } on WalletEmptyException {
      clearThoughtSignatureCache();
      return AiChatResponse(
        text: 'Your free AI allowance for this month is used up. It resets next month.',
        usage: AiTokenUsage.zero,
      );
    } catch (e) {
      AppLogger.error('AI chat error', e);
      clearThoughtSignatureCache();
      // Surface the real reason (out of credits, rate-limited, offline, …)
      // instead of a generic message, so the tailor knows what to do.
      return AiChatResponse(
        text: describeAiError(e),
        usage: AiTokenUsage.zero,
      );
    }
  }

  /// Display lines shared by order nav cards and action candidates:
  /// [optional phone], [optional title], price, due date.
  List<String> _orderSummaryLines(Order order, {String? phone}) {
    final lines = <String>[];
    if (phone != null && phone.trim().isNotEmpty) lines.add(phone);
    if (order.title != null && order.title!.trim().isNotEmpty) {
      lines.add(order.title!);
    }
    lines.add(order.value == null ? 'Price not set' : '₹${order.value}');
    final d = order.dueDate;
    lines.add('Due ${d.day}/${d.month}/${d.year}');
    return lines;
  }

  Future<List<UiComponent>> _enrichComponents(
    List<UiComponent> components,
    CustomerRepository customerRepo,
    OrderRepository orderRepo,
  ) async {
    final enriched = <UiComponent>[];
    for (final c in components) {
      try {
        if (c.type == 'customer') {
          final customer = await customerRepo.getCustomerById(c.id);
          if (customer == null) { enriched.add(c); continue; }

          final orders = await orderRepo.getOrdersByCustomerId(customer.id);
          final pending = orders.where((o) => o.status == OrderStatus.pending).length;
          final ready = orders.where((o) => o.status == OrderStatus.ready).length;
          final unpaid = orders
              .where((o) => !o.isPaid)
              .fold<int>(0, (sum, o) => sum + o.outstanding);

          final details = <String>[];
          if (pending > 0) details.add('$pending pending');
          if (ready > 0) details.add('$ready ready');
          if (unpaid > 0) details.add('₹$unpaid unpaid');

          enriched.add(UiComponent(
            type: c.type, id: c.id,
            title: customer.name,
            details: details,
          ));
        } else if (c.type == 'order') {
          final order = await orderRepo.getOrderById(c.id);
          if (order == null) { enriched.add(c); continue; }

          final customer = await customerRepo.getCustomerById(order.customerId);

          enriched.add(UiComponent(
            type: c.type, id: c.id,
            title: customer?.name ?? 'Order',
            details: _orderSummaryLines(order),
            imagePaths: order.imagePaths,
          ));
        } else {
          enriched.add(c);
        }
      } catch (_) {
        enriched.add(c);
      }
    }
    return enriched;
  }

  /// Fills each proposed action's candidate order ids with display info
  /// (customer name, phone, order title, price, due date) so the confirm card
  /// can tell same-name customers apart. Drops ids that no longer exist.
  Future<List<ProposedAction>> _enrichActions(
    List<ProposedAction> actions,
    CustomerRepository customerRepo,
    OrderRepository orderRepo,
  ) async {
    final enriched = <ProposedAction>[];
    for (final action in actions) {
      // Standalone actions carry their own display data; no orders to resolve.
      if (action.isStandalone) {
        enriched.add(action);
        continue;
      }
      final candidates = <ActionCandidate>[];
      for (final orderId in action.candidateOrderIds) {
        try {
          final order = await orderRepo.getOrderById(orderId);
          if (order == null) continue;
          final customer = await customerRepo.getCustomerById(order.customerId);

          candidates.add(ActionCandidate(
            orderId: orderId,
            title: customer?.name ?? 'Order',
            lines: _orderSummaryLines(order, phone: customer?.phoneNumber),
            imagePaths: order.imagePaths,
          ));
        } catch (_) {
          // Skip unreadable candidates rather than failing the whole turn.
        }
      }
      // Drop a proposal whose orders can't be resolved — no empty cards.
      if (candidates.isEmpty) continue;
      enriched.add(action.copyWith(candidates: candidates));
    }
    return enriched;
  }

  /// Records the outcome of a confirmed/cancelled action in the stored history
  /// (so a reloaded chat shows ✓ and follow-up turns know it happened) and
  /// persists. No-op if the action id isn't found.
  Future<void> updateActionOutcome(
    String actionId,
    ActionStatus status, {
    String? resultMessage,
    List<String> executedOrderIds = const [],
    Map<String, dynamic>? editedParams,
  }) async {
    for (var i = 0; i < _exchanges.length; i++) {
      final exchange = _exchanges[i];
      final idx =
          exchange.proposedActions.indexWhere((a) => a.id == actionId);
      if (idx < 0) continue;

      final updated = [...exchange.proposedActions];
      updated[idx] = updated[idx].copyWith(
        status: status,
        resultMessage: resultMessage,
        executedOrderIds: executedOrderIds,
        // What she changed on the card before confirming (a due date she
        // picked, a note she edited) is what was applied.
        params: editedParams,
      );
      _exchanges[i] = exchange.copyWith(proposedActions: updated);
      await saveChat();
      return;
    }
  }

  void dispose() {
    _exchanges.clear();
  }
}
