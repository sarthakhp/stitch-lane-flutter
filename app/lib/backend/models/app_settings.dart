import '../../domain/languages/languages.dart';

class AppSettings {
  final int dueDateWarningThreshold;

  final bool? pendingOrdersReminderEnabledRaw;

  final String? pendingOrdersReminderTimeRaw;

  final bool? autoBackupEnabledRaw;

  final String? autoBackupTimeRaw;

  final DateTime? lastBackupTime;

  final bool? debugLogsEnabledRaw;

  final String? aiChatModelRaw;

  final String? aiFormattingModelRaw;

  final String? lastBackupStatus; // 'success', 'partial', 'failed'

  final String? lastBackupError;

  final String? sttModelRaw;

  final String? ttsSpeakerRaw;

  /// Feature flag: chat reply play/pause button + auto-play of replies.
  final bool? ttsEnabledRaw;

  /// Speak every AI reply automatically. Off by default: each spoken reply
  /// costs wallet balance, so the user opts in; the play button always works.
  final bool? ttsAutoPlayRaw;

  /// Language codes (e.g. `gu-IN`) the user turned on, besides English.
  /// Null = never set; falls back to today's default (Gujarati).
  final List<String>? enabledLanguagesRaw;

  /// Language used for voice input; must be one of [enabledLanguages].
  final String? primaryLanguageRaw;

  /// Garment headings the user dictates frequently (e.g. Blouse, Pant). Used
  /// as a hint to the AI when sectioning a transcript and as the chip row
  /// above the measurement form. Not a constraint — the user/AI can use any
  /// heading. Null means "not configured yet"; the UI falls back to
  /// [DefaultMeasurementFields.defaultHeadings].
  final List<String>? commonGarmentHeadings;

  bool get pendingOrdersReminderEnabled => pendingOrdersReminderEnabledRaw ?? false;
  String get pendingOrdersReminderTime => pendingOrdersReminderTimeRaw ?? '08:30';
  bool get autoBackupEnabled => autoBackupEnabledRaw ?? false;
  String get autoBackupTime => autoBackupTimeRaw ?? '03:00';
  // On by default so we always have logs to debug from; users can turn it off.
  bool get debugLogsEnabled => debugLogsEnabledRaw ?? true;
  // 3.1 was the old default and is no longer offered, so a stored 3.1 follows
  // the current default instead of pinning the app to it.
  String get aiChatModel =>
      aiChatModelRaw == null || aiChatModelRaw == 'gemini-3.1-flash-lite'
          ? 'gemini-3.5-flash-lite'
          : aiChatModelRaw!;
  String get aiFormattingModel => aiFormattingModelRaw ?? 'gemini-2.5-flash-lite';
  String get sttModel =>
      sttModelRaw == null || sttModelRaw == 'gemini:gemini-3.1-flash-lite'
          ? 'gemini:gemini-3.5-flash-lite'
          : sttModelRaw!;
  bool get ttsEnabled => ttsEnabledRaw ?? true;
  bool get ttsAutoPlay => ttsAutoPlayRaw ?? false;
  List<String> get enabledLanguages => enabledLanguagesRaw ?? LanguageRegistry.defaultEnabledCodes;
  String? get primaryLanguage => primaryLanguageRaw;
  String get ttsSpeaker => ttsSpeakerRaw ?? 'pooja_gu_conversational';

  AppSettings({
    this.dueDateWarningThreshold = 3,
    this.pendingOrdersReminderEnabledRaw,
    this.pendingOrdersReminderTimeRaw,
    this.autoBackupEnabledRaw,
    this.autoBackupTimeRaw,
    this.lastBackupTime,
    this.debugLogsEnabledRaw,
    this.aiChatModelRaw,
    this.aiFormattingModelRaw,
    this.lastBackupStatus,
    this.lastBackupError,
    this.sttModelRaw,
    this.ttsSpeakerRaw,
    this.ttsEnabledRaw,
    this.ttsAutoPlayRaw,
    this.enabledLanguagesRaw,
    this.primaryLanguageRaw,
    this.commonGarmentHeadings,
  });

  AppSettings copyWith({
    int? dueDateWarningThreshold,
    bool? pendingOrdersReminderEnabled,
    String? pendingOrdersReminderTime,
    bool? autoBackupEnabled,
    String? autoBackupTime,
    DateTime? lastBackupTime,
    bool? debugLogsEnabled,
    String? aiChatModel,
    String? aiFormattingModel,
    String? lastBackupStatus,
    String? lastBackupError,
    String? sttModel,
    String? ttsSpeaker,
    bool? ttsEnabled,
    bool? ttsAutoPlay,
    List<String>? enabledLanguages,
    String? primaryLanguage,
    List<String>? commonGarmentHeadings,
  }) {
    return AppSettings(
      dueDateWarningThreshold: dueDateWarningThreshold ?? this.dueDateWarningThreshold,
      pendingOrdersReminderEnabledRaw: pendingOrdersReminderEnabled ?? this.pendingOrdersReminderEnabled,
      pendingOrdersReminderTimeRaw: pendingOrdersReminderTime ?? this.pendingOrdersReminderTime,
      autoBackupEnabledRaw: autoBackupEnabled ?? this.autoBackupEnabled,
      autoBackupTimeRaw: autoBackupTime ?? this.autoBackupTime,
      lastBackupTime: lastBackupTime ?? this.lastBackupTime,
      debugLogsEnabledRaw: debugLogsEnabled ?? this.debugLogsEnabled,
      aiChatModelRaw: aiChatModel ?? aiChatModelRaw,
      aiFormattingModelRaw: aiFormattingModel ?? aiFormattingModelRaw,
      lastBackupStatus: lastBackupStatus ?? this.lastBackupStatus,
      lastBackupError: lastBackupError ?? this.lastBackupError,
      sttModelRaw: sttModel ?? sttModelRaw,
      ttsSpeakerRaw: ttsSpeaker ?? ttsSpeakerRaw,
      ttsEnabledRaw: ttsEnabled ?? this.ttsEnabled,
      ttsAutoPlayRaw: ttsAutoPlay ?? this.ttsAutoPlay,
      enabledLanguagesRaw: enabledLanguages ?? enabledLanguagesRaw,
      primaryLanguageRaw: primaryLanguage ?? primaryLanguageRaw,
      commonGarmentHeadings: commonGarmentHeadings ?? this.commonGarmentHeadings,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'dueDateWarningThreshold': dueDateWarningThreshold,
      'pendingOrdersReminderEnabled': pendingOrdersReminderEnabled,
      'pendingOrdersReminderTime': pendingOrdersReminderTime,
      'autoBackupEnabled': autoBackupEnabled,
      'autoBackupTime': autoBackupTime,
      'lastBackupTime': lastBackupTime?.toIso8601String(),
      'debugLogsEnabled': debugLogsEnabled,
      'aiChatModel': aiChatModelRaw,
      'aiFormattingModel': aiFormattingModelRaw,
      'lastBackupStatus': lastBackupStatus,
      'lastBackupError': lastBackupError,
      'sttModel': sttModelRaw,
      'ttsSpeaker': ttsSpeakerRaw,
      'ttsEnabled': ttsEnabled,
      'ttsAutoPlay': ttsAutoPlay,
      'enabledLanguages': enabledLanguagesRaw,
      'primaryLanguage': primaryLanguageRaw,
      'commonGarmentHeadings': commonGarmentHeadings,
    };
  }

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    DateTime? backupTime;
    if (json['lastBackupTime'] != null) {
      backupTime = DateTime.parse(json['lastBackupTime'] as String);
    } else if (json['lastAutoBackupTime'] != null) {
      backupTime = DateTime.parse(json['lastAutoBackupTime'] as String);
    }

    return AppSettings(
      dueDateWarningThreshold: json['dueDateWarningThreshold'] as int? ?? 3,
      pendingOrdersReminderEnabledRaw: json['pendingOrdersReminderEnabled'] as bool?,
      pendingOrdersReminderTimeRaw: json['pendingOrdersReminderTime'] as String?,
      autoBackupEnabledRaw: json['autoBackupEnabled'] as bool?,
      autoBackupTimeRaw: json['autoBackupTime'] as String?,
      lastBackupTime: backupTime,
      debugLogsEnabledRaw: json['debugLogsEnabled'] as bool?,
      aiChatModelRaw: json['aiChatModel'] as String?,
      aiFormattingModelRaw: json['aiFormattingModel'] as String? ?? json['aiVoiceModel'] as String?,
      lastBackupStatus: json['lastBackupStatus'] as String?,
      lastBackupError: json['lastBackupError'] as String?,
      sttModelRaw: json['sttModel'] as String?,
      ttsSpeakerRaw: json['ttsSpeaker'] as String?,
      ttsEnabledRaw: json['ttsEnabled'] as bool?,
      ttsAutoPlayRaw: json['ttsAutoPlay'] as bool?,
      enabledLanguagesRaw: (json['enabledLanguages'] as List?)?.map((e) => e.toString()).toList(),
      primaryLanguageRaw: json['primaryLanguage'] as String?,
      commonGarmentHeadings: (json['commonGarmentHeadings'] as List?)
          ?.map((e) => e.toString())
          .toList(),
    );
  }

  @override
  String toString() {
    return 'AppSettings(dueDateWarningThreshold: $dueDateWarningThreshold, pendingOrdersReminderEnabled: $pendingOrdersReminderEnabled, pendingOrdersReminderTime: $pendingOrdersReminderTime, autoBackupEnabled: $autoBackupEnabled, autoBackupTime: $autoBackupTime, lastBackupTime: $lastBackupTime, debugLogsEnabled: $debugLogsEnabled, aiChatModel: $aiChatModel, aiFormattingModel: $aiFormattingModel, sttModel: $sttModel, ttsSpeaker: $ttsSpeaker, ttsEnabled: $ttsEnabled, ttsAutoPlay: $ttsAutoPlay, enabledLanguages: $enabledLanguages, primaryLanguage: $primaryLanguage)';
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AppSettings &&
           other.dueDateWarningThreshold == dueDateWarningThreshold &&
           other.pendingOrdersReminderEnabled == pendingOrdersReminderEnabled &&
           other.pendingOrdersReminderTime == pendingOrdersReminderTime &&
           other.autoBackupEnabled == autoBackupEnabled &&
           other.autoBackupTime == autoBackupTime &&
           other.lastBackupTime == lastBackupTime &&
           other.debugLogsEnabled == debugLogsEnabled &&
           other.aiChatModelRaw == aiChatModelRaw &&
           other.aiFormattingModelRaw == aiFormattingModelRaw &&
           other.lastBackupStatus == lastBackupStatus &&
           other.lastBackupError == lastBackupError &&
           other.sttModelRaw == sttModelRaw &&
           other.ttsSpeakerRaw == ttsSpeakerRaw &&
           other.ttsEnabled == ttsEnabled &&
           other.ttsAutoPlay == ttsAutoPlay &&
           _listEquals(other.enabledLanguagesRaw, enabledLanguagesRaw) &&
           other.primaryLanguageRaw == primaryLanguageRaw &&
           _listEquals(other.commonGarmentHeadings, commonGarmentHeadings);
  }

  static bool _listEquals(List<String>? a, List<String>? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    dueDateWarningThreshold,
    pendingOrdersReminderEnabled,
    pendingOrdersReminderTime,
    autoBackupEnabled,
    autoBackupTime,
    lastBackupTime,
    debugLogsEnabled,
    aiChatModelRaw,
    aiFormattingModelRaw,
    lastBackupStatus,
    lastBackupError,
    sttModelRaw,
    ttsSpeakerRaw,
    ttsEnabled,
    ttsAutoPlay,
    enabledLanguagesRaw == null ? null : Object.hashAll(enabledLanguagesRaw!),
    primaryLanguageRaw,
    commonGarmentHeadings == null ? null : Object.hashAll(commonGarmentHeadings!),
  );
}

