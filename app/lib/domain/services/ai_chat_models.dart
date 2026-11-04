import 'ai_chat_history.dart' show ToolCallRecord;
import 'ai_action/proposed_action.dart';

class UiComponent {
  final String type; // 'customer' or 'order'
  final String id;
  final String? title;
  final List<String> details;

  /// Local image paths (orders only) — shown as the card's cover photo.
  final List<String> imagePaths;

  const UiComponent({
    required this.type,
    required this.id,
    this.title,
    this.details = const [],
    this.imagePaths = const [],
  });

  /// Summary for conversation history context.
  String get historyLabel {
    final parts = [if (title != null) title!, ...details];
    return parts.isEmpty ? '$type:$id' : '${parts.join(', ')} ($type:$id)';
  }

  Map<String, dynamic> toJson() => {
        'type': type,
        'id': id,
        if (title != null) 'title': title,
        if (details.isNotEmpty) 'details': details,
        if (imagePaths.isNotEmpty) 'imagePaths': imagePaths,
      };

  factory UiComponent.fromJson(Map<String, dynamic> json) => UiComponent(
        type: json['type'] as String,
        id: json['id'] as String,
        title: json['title'] as String?,
        details: (json['details'] as List<dynamic>?)
                ?.map((e) => e as String)
                .toList() ??
            [],
        imagePaths: (json['imagePaths'] as List<dynamic>?)
                ?.map((e) => e as String)
                .toList() ??
            [],
      );
}

class AiChatMessage {
  final String text;
  final bool isUser;
  final bool wasVoiceInput;
  final List<UiComponent> uiComponents;

  /// Staged changes the assistant proposed in this message (write actions).
  /// Mutated via [copyWith] as the user confirms/cancels them.
  final List<ProposedAction> proposedActions;

  /// Short tappable answers offered with a question (shown on the latest
  /// reply only, not saved with the chat).
  final List<String> quickReplies;

  /// The tool calls behind this answer, for the "Used N steps" row.
  final List<ToolCallRecord> steps;

  AiChatMessage({
    required this.text,
    required this.isUser,
    this.wasVoiceInput = false,
    this.uiComponents = const [],
    this.proposedActions = const [],
    this.quickReplies = const [],
    this.steps = const [],
  });

  AiChatMessage copyWith({List<ProposedAction>? proposedActions}) {
    return AiChatMessage(
      text: text,
      isUser: isUser,
      wasVoiceInput: wasVoiceInput,
      uiComponents: uiComponents,
      proposedActions: proposedActions ?? this.proposedActions,
      quickReplies: quickReplies,
      steps: steps,
    );
  }
}

class AiTokenUsage {
  final int promptTokens;
  final int responseTokens;
  final int totalTokens;

  /// Prompt tokens the provider served from its cache (part of [promptTokens]).
  final int cachedTokens;

  const AiTokenUsage({
    required this.promptTokens,
    required this.responseTokens,
    required this.totalTokens,
    this.cachedTokens = 0,
  });

  static const zero = AiTokenUsage(promptTokens: 0, responseTokens: 0, totalTokens: 0);

  AiTokenUsage operator +(AiTokenUsage other) => AiTokenUsage(
        promptTokens: promptTokens + other.promptTokens,
        responseTokens: responseTokens + other.responseTokens,
        totalTokens: totalTokens + other.totalTokens,
        cachedTokens: cachedTokens + other.cachedTokens,
      );
}

class AiChatResponse {
  final String text;
  final AiTokenUsage usage;
  final List<UiComponent> uiComponents;
  final List<ProposedAction> proposedActions;
  final List<String> quickReplies;

  /// What the model heard in her voice clip, when it said.
  final String? heardText;

  /// What the agent did to produce [text].
  final List<ToolCallRecord> steps;

  AiChatResponse({
    required this.text,
    required this.usage,
    this.uiComponents = const [],
    this.proposedActions = const [],
    this.quickReplies = const [],
    this.heardText,
    this.steps = const [],
  });
}
