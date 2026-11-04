import 'package:stitch_lane_app/domain/services/ai_chat_models.dart';

/// What an eval run cost, worked out the way the Worker bills a real call
/// (same per-million rates, cached tokens at a tenth of the input rate,
/// thinking tokens as output), so an eval's bill predicts a user's.
///
/// Rates mirror `backend/wallet-worker/src/pricing.ts`; `eval_cost_test.dart`
/// pins a few so the two cannot drift silently.
class EvalCost {
  /// ₹ per USD, as in the Worker.
  static const inrPerUsd = 83.0;

  /// USD per million tokens: input, output.
  static const Map<String, ({double input, double output})> rates = {
    'gemini-3.8-flash': (input: 0.75, output: 3.75),
    'gemini-3.6-flash': (input: 0.75, output: 3.75),
    'gemini-3-flash-preview': (input: 0.50, output: 3.00),
    'gemini-3.5-flash-lite': (input: 0.30, output: 2.50),
    'gemini-3.1-flash-lite': (input: 0.25, output: 1.50),
    'gemini-2.5-flash': (input: 0.30, output: 2.50),
    'gemini-2.5-flash-lite': (input: 0.10, output: 0.40),
    'gemini-2.0-flash': (input: 0.10, output: 0.40),
  };

  /// Cached prompt tokens are billed at this share of the input rate.
  static const cachedShare = 0.1;

  /// USD for [usage] on [model]; null if the model has no known rate (the
  /// report then says so instead of showing a made-up number).
  static double? usd(String model, AiTokenUsage usage) {
    final r = rates[model];
    if (r == null) return null;
    final cached = usage.cachedTokens.clamp(0, usage.promptTokens);
    final fresh = usage.promptTokens - cached;
    // Everything the model produced after the prompt, thinking included.
    final output = (usage.totalTokens - usage.promptTokens).clamp(0, 1 << 31);
    return (fresh / 1e6) * r.input +
        (cached / 1e6) * r.input * cachedShare +
        (output / 1e6) * r.output;
  }

  static double inr(double usd) => usd * inrPerUsd;
}
