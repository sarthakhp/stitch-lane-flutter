import 'dart:async';
import '../domain/services/voice_context.dart';
import '../domain/services/genie/genie_step.dart';
import 'widgets/ai/steps/ai_agent_steps.dart';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../backend/backend.dart';
import '../config/app_config.dart';
import '../constants/app_constants.dart';
import '../domain/languages/languages.dart';
import '../domain/services/ai_action/ai_action_runner.dart';
import '../domain/services/ai_action/action_labels.dart';
import '../domain/services/ai_action/action_undo.dart';
import '../domain/services/ai_action/proposed_action.dart';
import '../domain/services/ai_action/standalone_action_runner.dart';
import '../domain/services/ai_action/whatsapp_link.dart';
import '../domain/services/ai_gateway/pricing.dart';
import '../domain/services/recordings/recording_metadata.dart';
import '../domain/services/recordings/recording_store.dart';
import '../domain/services/ai_gateway/usage_event.dart';
import '../domain/services/ai_chat_models.dart';
import '../domain/services/ai_chat_service.dart';
import '../domain/services/genie/genie_data.dart';
import '../domain/services/genie/genie_suggestions.dart';
import '../domain/services/tts_service.dart';
import '../domain/state/customer_state.dart';
import '../domain/state/measurement_state.dart';
import '../domain/state/main_shell_state.dart';
import '../domain/state/order_state.dart';
import '../domain/state/settings_state.dart';
import '../domain/state/sync_state.dart';
import '../presentation/presentation.dart';
import 'widgets/ai/action/ai_proposed_action_card.dart';
import 'widgets/ai/action/ai_standalone_action_card.dart';
import 'widgets/ai/ai_quick_replies.dart';
import 'widgets/ai/ai_message_bubble.dart';
import 'widgets/ai/ai_typing_indicator.dart';
import 'widgets/ai/ai_welcome_view.dart';
import '../presentation/widgets/wallet/wallet_balance_chip.dart';

class AiAssistantScreen extends StatefulWidget {
  /// When true the chat opens with the mic already listening. Used by the
  /// home-screen widget deep link.
  final bool autoStartVoice;

  /// Whether this tab is currently the visible one. When it goes false, an
  /// in-progress voice recording is paused (no background recording).
  final bool active;

  const AiAssistantScreen({
    super.key,
    this.autoStartVoice = false,
    this.active = true,
  });

  @override
  State<AiAssistantScreen> createState() => AiAssistantScreenState();
}

class AiAssistantScreenState extends State<AiAssistantScreen> {
  final _chatService = AiChatService();
  final _ttsService = TtsService();
  final _messages = <AiChatMessage>[];

  /// Ways to take back a confirmed change, by action id (memory only).
  final _undo = <String, ActionUndo>{};
  List<String> _suggestions = GenieSuggestions.fallback;
  final _inputController = TextEditingController();
  final _scrollController = ScrollController();
  bool _isLoading = false;

  /// The answer so far while the model is still writing it.
  String _streamingText = '';

  /// The agent's steps for the message being answered, in the order started.
  final List<GenieStep> _liveSteps = [];
  bool _isInitializing = true;

  // Bumping this re-creates the input area in voice mode — lets the shell
  // (re)start the mic on demand, e.g. when opened from the home-screen widget,
  // even though this screen lives on as a persistent tab.
  int _voiceKick = 0;

  /// Open the mic now. Called by the shell when the AI tab is opened with a
  /// voice request (home-screen widget "Chat").
  void startVoiceInput() {
    if (!mounted) return;
    setState(() => _voiceKick++);
  }

  @override
  void initState() {
    super.initState();
    _loadSavedChat();
    _loadSuggestions();
    _listenForTtsErrors();
    WidgetsBinding.instance.addPostFrameCallback((_) => _prewarmTts());
  }

  @override
  void didUpdateWidget(covariant AiAssistantScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Tab just became visible: the warm socket may have idled out.
    if (widget.active && !oldWidget.active) _prewarmTts();
  }

  StreamSubscription<TtsPlaybackState>? _ttsErrorSub;

  /// A voice that fails must say why, not stay silent.
  void _listenForTtsErrors() {
    _ttsErrorSub = _ttsService.stateChanges.listen((state) {
      if (state != TtsPlaybackState.error || !mounted) return;
      final message = _ttsService.lastError;
      if (message == null) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(message),
          duration: const Duration(seconds: 8),
        ));
    });
  }

  void _prewarmTts() {
    if (!mounted) return;
    final settings = context.read<SettingsState>().settings;
    if (settings.ttsEnabled) _ttsService.prewarm(settings.ttsSpeaker);
  }

  Future<void> _loadSuggestions() async {
    try {
      final snap = await const SqliteGenieData().snapshot(DateTime.now());
      if (mounted) setState(() => _suggestions = GenieSuggestions.from(snap));
    } catch (_) {
      // Generic suggestions are fine; never block the screen on this.
    }
  }

  Future<void> _loadSavedChat() async {
    final modelName = context.read<SettingsState>().settings.aiChatModel;
    final canWrite = context.read<SyncState>().canWrite;
    final saved = await _chatService.loadChat(modelName: modelName, canWrite: canWrite);
    if (mounted) {
      setState(() {
        _messages.addAll(saved);
        _isInitializing = false;
      });
      if (_messages.isNotEmpty) _scrollToBottom(jump: true);
    }
  }

  @override
  void dispose() {
    _ttsErrorSub?.cancel();
    _ttsService.dispose();
    _chatService.dispose();
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _sendMessage(
    String text, {
    bool wasVoiceInput = false,
    String? audioWavPath,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || _isLoading) return;

    if (_ttsService.isActive) _ttsService.stop();

    // The LLM round trip hides the TTS connect time.
    final ttsSettings = context.read<SettingsState>().settings;
    if (ttsSettings.ttsEnabled) _ttsService.prewarm(ttsSettings.ttsSpeaker, textHint: trimmed);

    _inputController.clear();
    final userIndex = _messages.length;
    setState(() {
      _messages.add(AiChatMessage(text: trimmed, isUser: true, wasVoiceInput: wasVoiceInput));
      _isLoading = true;
      _streamingText = '';
      _liveSteps.clear();
    });
    _scrollToBottom();

    final settings = context.read<SettingsState>().settings;
    final canWrite = context.read<SyncState>().canWrite;
    final focus = context.read<MainShellState>().aiFocus;
    final response = await _chatService.sendMessage(
      trimmed,
      customerRepo: context.read<CustomerRepository>(),
      orderRepo: context.read<OrderRepository>(),
      modelName: settings.aiChatModel,
      canWrite: canWrite,
      screen: focus == null
          ? 'the assistant chat'
          : 'the assistant chat, opened from ${focus.name}\'s page',
      focusCustomer: focus,
      languageNames:
          LanguagePrompts.hasNative ? LanguagePrompts.names : null,
      audioWavPath: wasVoiceInput ? audioWavPath : null,
      onStep: (step) {
        if (!mounted) return;
        setState(() {
          final i = _liveSteps.indexWhere((s) => s.id == step.id);
          if (i >= 0) {
            _liveSteps[i] = step;
          } else {
            _liveSteps.add(step);
          }
        });
        _scrollToBottom();
      },
      onPartialAnswer: (text) {
        if (!mounted) return;
        setState(() => _streamingText = text);
        _scrollToBottom();
      },
    );

    if (mounted) {
      setState(() {
        // The model heard the audio itself, so show what it understood in
        // place of the rougher live transcript.
        final heard = response.heardText;
        if (wasVoiceInput &&
            heard != null &&
            userIndex < _messages.length &&
            _messages[userIndex].isUser &&
            heard != trimmed) {
          _messages[userIndex] =
              AiChatMessage(text: heard, isUser: true, wasVoiceInput: true);
        }
        _messages.add(AiChatMessage(
          text: response.text,
          isUser: false,
          wasVoiceInput: wasVoiceInput,
          uiComponents: response.uiComponents,
          proposedActions: response.proposedActions,
          quickReplies: response.quickReplies,
          steps: response.steps,
        ));
        _isLoading = false;
        _streamingText = '';
        _liveSteps.clear();
      });
      await _chatService.saveChat();
      _scrollToBottom();

      // Best-effort: link the voice recording to what was asked and what the
      // AI proposed, so it surfaces in the Recordings debugger.
      if (wasVoiceInput && audioWavPath != null) {
        await RecordingStore.writeSidecar(
          audioWavPath,
          RecordingMetadata(
            source: RecordingSource.assistant,
            transcript: trimmed,
            actions: [
              if (response.text.trim().isNotEmpty)
                'Reply: ${response.text.trim()}',
              for (final a in response.proposedActions)
                'Proposed: ${ActionLabels.changeSummary(a)}'
                    '${_candidateNames(a).isEmpty ? '' : ' — ${_candidateNames(a)}'}',
            ],
          ),
        );
      }

      if (settings.ttsEnabled && settings.ttsAutoPlay && response.text.isNotEmpty) {
        _ttsService.speak(response.text, speaker: settings.ttsSpeaker);
      }
    }
  }

  /// Distinct customer names across an action's candidates, for the recording
  /// sidecar's "what the AI did" line.
  String _candidateNames(ProposedAction action) =>
      action.candidates.map((c) => c.title).toSet().join(', ');

  Future<void> _confirmAction(
    int messageIndex,
    ProposedAction action,
    List<String> orderIds,
  ) async {
    // Read context-bound deps up front — the rest is async.
    final orderState = context.read<OrderState>();
    final orderRepo = context.read<OrderRepository>();
    final wasVoice = _messages[messageIndex].wasVoiceInput;
    final ttsSettings = context.read<SettingsState>().settings;
    final ttsSpeaker = ttsSettings.ttsSpeaker;

    final before = await ActionUndo.snapshotOrders(orderRepo.getOrderById, orderIds);
    final result = await AiActionRunner.run(
      action,
      orderIds: orderIds,
      orderState: orderState,
      orderRepo: orderRepo,
    );
    final status = result.ok ? ActionStatus.done : ActionStatus.failed;
    if (result.ok) {
      _undo[action.id] = ActionUndo.forOrders(
        before: before,
        changedIds: result.executedOrderIds,
        state: orderState,
        repo: orderRepo,
      );
    }

    _applyActionOutcome(messageIndex, action.id, status, result.message,
        executedOrderIds: result.executedOrderIds);
    await _chatService.updateActionOutcome(action.id, status,
        resultMessage: result.message,
        executedOrderIds: result.executedOrderIds);

    if (mounted && ttsSettings.ttsEnabled && ttsSettings.ttsAutoPlay && wasVoice && result.ok) {
      _ttsService.speak(result.message, speaker: ttsSpeaker);
    }
  }

  /// Confirms a standalone action (new orders, measurements, customer,
  /// WhatsApp draft). [edited] carries anything the user changed on the card.
  Future<void> _confirmStandalone(int messageIndex, ProposedAction edited) async {
    final deps = StandaloneActionDeps(
      customerState: context.read<CustomerState>(),
      customerRepo: context.read<CustomerRepository>(),
      orderState: context.read<OrderState>(),
      orderRepo: context.read<OrderRepository>(),
      measurementState: context.read<MeasurementState>(),
      measurementRepo: context.read<MeasurementRepository>(),
    );

    final ActionResult result;
    if (edited.kind == ProposedActionKind.sendMessage) {
      result = await _openWhatsApp(edited);
    } else {
      result = await StandaloneActionRunner.run(edited, deps);
    }
    final status = result.ok ? ActionStatus.done : ActionStatus.failed;
    final undo = ActionUndo.forStandalone(action: edited, result: result, deps: deps);
    if (undo != null) _undo[edited.id] = undo;
    _applyActionOutcome(messageIndex, edited.id, status, result.message,
        executedOrderIds: result.executedOrderIds);
    await _chatService.updateActionOutcome(edited.id, status,
        resultMessage: result.message,
        executedOrderIds: result.executedOrderIds,
        editedParams: edited.params);
  }

  Future<ActionResult> _openWhatsApp(ProposedAction action) async {
    final uri = WhatsAppLink.build(
      action.params['phone'] as String? ?? '',
      action.params['message'] as String? ?? '',
    );
    if (uri == null) {
      return const ActionResult(false, 'That phone number does not look right.');
    }
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      return opened
          ? ActionResult(true, 'Opened WhatsApp for ${action.params['customerName']}.')
          : const ActionResult(false, 'Could not open WhatsApp.');
    } catch (_) {
      return const ActionResult(false, 'Could not open WhatsApp.');
    }
  }

  /// The Undo button for a finished action, or null once it is too late.
  Future<void> Function()? _undoFor(int messageIndex, ProposedAction action) {
    final undo = _undo[action.id];
    if (undo == null || undo.isExpired || action.status != ActionStatus.done) {
      return null;
    }
    return () => _undoAction(messageIndex, action, undo);
  }

  Future<void> _undoAction(
      int messageIndex, ProposedAction action, ActionUndo undo) async {
    String message;
    try {
      message = await undo.run();
    } catch (_) {
      message = 'Could not undo that.';
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
      return;
    }
    _undo.remove(action.id);
    _applyActionOutcome(messageIndex, action.id, ActionStatus.undone, message);
    await _chatService.updateActionOutcome(action.id, ActionStatus.undone,
        resultMessage: message);
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _openOrder(String orderId) async {
    final orderRepo = context.read<OrderRepository>();
    final customerRepo = context.read<CustomerRepository>();
    final order = await orderRepo.getOrderById(orderId);
    if (order == null || !mounted) return;
    final customer = await customerRepo.getCustomerById(order.customerId);
    if (customer == null || !mounted) return;
    Navigator.pushNamed(
      context,
      AppConstants.orderDetailRoute,
      arguments: {'order': order, 'customer': customer},
    );
  }

  void _cancelAction(int messageIndex, ProposedAction action) {
    _applyActionOutcome(messageIndex, action.id, ActionStatus.cancelled, null);
    _chatService.updateActionOutcome(action.id, ActionStatus.cancelled);
  }

  /// Replaces a single action on a message with its new status (immutable
  /// update) so the card re-renders.
  void _applyActionOutcome(
    int messageIndex,
    String actionId,
    ActionStatus status,
    String? message, {
    List<String> executedOrderIds = const [],
  }) {
    if (!mounted || messageIndex >= _messages.length) return;
    final message0 = _messages[messageIndex];
    final updatedActions = message0.proposedActions
        .map((a) => a.id == actionId
            ? a.copyWith(
                status: status,
                resultMessage: message,
                executedOrderIds: executedOrderIds,
              )
            : a)
        .toList();
    setState(() {
      _messages[messageIndex] =
          message0.copyWith(proposedActions: updatedActions);
    });
  }

  Future<void> _startNewChat() async {
    context.read<MainShellState>().clearAiFocus();
    await _ttsService.stop();
    await _chatService.clearChat();
    if (mounted) {
      setState(() {
        _messages.clear();
      });
      _loadSuggestions();
    }
  }

  

  void _scrollToBottom({bool jump = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      if (jump) {
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
        // Second pass after cards finish loading
        Future.delayed(const Duration(milliseconds: 100), () {
          if (_scrollController.hasClients) {
            _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
          }
        });
      } else {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: CustomAppBar(
        title: const Text('Stitch Genie'),
        actions: [
          const Center(child: WalletBalanceChip()),
          if (_messages.isNotEmpty)
            IconButton(
              onPressed: _isLoading ? null : _startNewChat,
              icon: const Icon(Icons.add_comment_outlined),
              tooltip: 'New Chat',
            ),
        ],
      ),
      body: _isInitializing
          ? const Center(child: CircularProgressIndicator())
          : Column(
        children: [
          Expanded(
            child: _messages.isEmpty
                ? AiWelcomeView(
                    onSuggestionTap: _sendMessage,
                    suggestions: _suggestions,
                  )
                : _buildMessageList(context),
          ),
          _buildTokenUsage(context),
          _buildFocusChip(context),
          AiInputArea(
            key: ValueKey('ai_input_$_voiceKick'),
            controller: _inputController,
            isLoading: _isLoading,
            onSend: _sendMessage,
            autoStartVoice: widget.autoStartVoice || _voiceKick > 0,
            active: widget.active,
            // Names and measurements are hard for plain speech recognition;
            // the model gets her customer list and the tailoring words.
            transcriptionPrompt: () =>
                VoiceContext.promptFor(context.read<CustomerRepository>()),
          ),
        ],
      ),
    );
  }

  /// "About: Priya Shah ✕" above the input, so it is clear who "her" means
  /// and one tap lets go of it.
  Widget _buildFocusChip(BuildContext context) {
    final focus = context.watch<MainShellState>().aiFocus;
    if (focus == null) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppConfig.spacing12),
        child: InputChip(
          avatar: const Icon(Icons.person_outline, size: 16),
          label: Text('About ${focus.name}'),
          visualDensity: VisualDensity.compact,
          onDeleted: context.read<MainShellState>().clearAiFocus,
        ),
      ),
    );
  }

  Widget _buildMessageList(BuildContext context) {
    final totalItems = _messages.length + (_isLoading ? 1 : 0);
    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.symmetric(
        horizontal: AppConfig.spacing16,
        vertical: AppConfig.spacing8,
      ),
      itemCount: totalItems,
      itemBuilder: (context, index) {
        if (index == _messages.length) {
          // Until the first words arrive, the dots; then the answer itself.
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AiLiveSteps(steps: _liveSteps),
              _streamingText.isEmpty
                  ? const AiTypingIndicator()
                  : AiMessageBubble(
                      message: AiChatMessage(text: _streamingText, isUser: false)),
            ],
          );
        }
        final message = _messages[index];
        final bubble = message.steps.isEmpty
            ? AiMessageBubble(message: message, ttsService: _ttsService)
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // The steps come before the answer they led to.
                  AiStepsSummary(steps: message.steps),
                  AiMessageBubble(message: message, ttsService: _ttsService),
                ],
              );
        final Widget content = message.proposedActions.isEmpty
            ? bubble
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  bubble,
                  for (final action in message.proposedActions)
                    action.isStandalone
                        ? AiStandaloneActionCard(
                            key: ValueKey(action.id),
                            action: action,
                            onConfirm: (edited) =>
                                _confirmStandalone(index, edited),
                            onCancel: (a) => _cancelAction(index, a),
                            onUndo: _undoFor(index, action),
                          )
                        : AiProposedActionCard(
                            key: ValueKey(action.id),
                            action: action,
                            onConfirm: (a, orderIds) =>
                                _confirmAction(index, a, orderIds),
                            onCancel: (a) => _cancelAction(index, a),
                            onOpen: _openOrder,
                            onUndo: _undoFor(index, action),
                          ),
                ],
              );
        final isLastMessage = index == _messages.length - 1;
        if (!isLastMessage) return content;
        final withReplies = (message.isUser || message.quickReplies.isEmpty)
            ? content
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  content,
                  AiQuickReplies(
                    replies: message.quickReplies,
                    enabled: !_isLoading,
                    onTap: _sendMessage,
                  ),
                ],
              );
        return TweenAnimationBuilder<double>(
          tween: Tween(begin: 0.0, end: 1.0),
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
          builder: (context, value, child) {
            return Opacity(
              opacity: value,
              child: Transform.translate(
                offset: Offset(0, 12 * (1 - value)),
                child: child,
              ),
            );
          },
          child: withReplies,
        );
      },
    );
  }

  Widget _buildTokenUsage(BuildContext context) {
    final usage = _chatService.sessionUsage;
    if (usage.totalTokens == 0) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    // Price against the actually-selected chat model (rates live in [Pricing]),
    // so the estimate stays correct when the model is changed in settings.
    final model = context.read<SettingsState>().settings.aiChatModel;
    final usd = Pricing.estimate(
      provider: UsageProvider.gemini,
      model: model,
      kind: UsageKind.chat,
      inputTokens: usage.promptTokens,
      outputTokens: usage.responseTokens,
    );
    final costInr = usd == null ? null : Pricing.toInr(usd);
    final costLabel = costInr == null
        ? '${usage.totalTokens} tokens'
        : '~\u20B9${costInr.toStringAsFixed(3)}';

    return GestureDetector(
      onTap: () {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Token Usage'),
            content: Text(
              'Model: $model\n'
              'Input tokens: ${usage.promptTokens}\n'
              'Output tokens: ${usage.responseTokens}\n'
              'Total tokens: ${usage.totalTokens}\n'
              '${costInr == null ? 'Estimated cost: rate unavailable for this model' : 'Estimated cost: ~\u20B9${costInr.toStringAsFixed(3)}'}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('OK'),
              ),
            ],
          ),
        );
      },
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppConfig.spacing16,
          vertical: AppConfig.spacing4,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.bolt, size: 14, color: colorScheme.onSurfaceVariant),
            const SizedBox(width: AppConfig.spacing4),
            Text(
              costLabel,
              style: theme.textTheme.labelSmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
