import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../../utils/app_logger.dart';

/// Remote control of which model the assistant uses and how hard it thinks,
/// without shipping a new build. Backed by `app_config/ai_config`:
///
///   { chatModel?: "gemini-3.5-flash-lite", thinkingLevel?: "minimal" }
///
/// `thinkingLevel` is minimal | low | medium | high (more thinking is slower
/// and costs more). Anything unset or invalid falls back to the built-in
/// default, and a read error changes nothing, like [MinVersionService]. The
/// Worker only accepts models it has a price for, so a typo here cannot run
/// up an unpriced bill.
class AiRuntimeConfig {
  AiRuntimeConfig._();

  static const _collection = 'app_config';
  static const _doc = 'ai_config';
  static const _levels = {'minimal', 'low', 'medium', 'high'};

  static String? _chatModel;
  static String _thinkingLevel = 'minimal';
  static StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _sub;

  /// Model to use for the assistant, or null for the app's own default.
  static String? get chatModel => _chatModel;

  static String get thinkingLevel => _thinkingLevel;

  static Future<void> listen() async {
    await _sub?.cancel();
    _sub = FirebaseFirestore.instance
        .collection(_collection)
        .doc(_doc)
        .snapshots()
        .listen(
      (snap) => apply(snap.data()),
      onError: (e) =>
          AppLogger.warning('AiRuntimeConfig: listener error, keeping current: $e'),
    );
  }

  /// Applies a config document. Public so tests need no Firestore.
  static void apply(Map<String, dynamic>? data) {
    final model = (data?['chatModel'] as String?)?.trim();
    _chatModel = (model == null || model.isEmpty) ? null : model;
    final level = (data?['thinkingLevel'] as String?)?.trim().toLowerCase();
    _thinkingLevel = _levels.contains(level) ? level! : 'minimal';
    AppLogger.info('AiRuntimeConfig: model=${_chatModel ?? 'default'} '
        'thinking=$_thinkingLevel');
  }

  static void resetForTesting() => apply(null);
}
