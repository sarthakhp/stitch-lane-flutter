import '../../backend/models/customer.dart';
import '../../backend/repositories/customer_repository.dart';
import '../../constants/gemini_prompts.dart';

/// What the transcriber is told about her shop, so "Meena", "Meenaben" and
/// "Mina" come back as the customer she means and measurement words are
/// spelled the way her records spell them. Used only to *spell* what was said.
class VoiceContext {
  VoiceContext._();

  /// Enough for a big shop; names beyond this are rarely the ones she says.
  static const maxNames = 400;

  static const _terms = 'blouse, kurti, pant, salwar, lehenga, suit, dupatta, '
      'gown, choli, bust, waist, hip, shoulder, sleeve, armhole, length, '
      'neck, inch, ready, delivery, advance, balance';

  /// The text added to the transcription prompt; empty if there is nothing to add.
  static String describe(List<Customer> customers) {
    final names = <String>[];
    final seen = <String>{};
    for (final c in customers) {
      final name = c.name.trim();
      if (name.isNotEmpty && seen.add(name.toLowerCase())) names.add(name);
      if (names.length >= maxNames) break;
    }
    return '\nContext, only for spelling what was actually said (never add '
        'words she did not say, never translate):\n'
        '${names.isEmpty ? '' : 'Customer names: ${names.join(', ')}.\n'}'
        'Tailoring words: $_terms.\n'
        'If she says a name that sounds like one of the customer names, write '
        'it exactly as listed.';
  }

  /// The full transcription prompt for the assistant's microphone.
  static Future<String> promptFor(CustomerRepository customers) async {
    List<Customer> all;
    try {
      all = await customers.getAllCustomers();
    } catch (_) {
      all = const [];
    }
    return GeminiPrompts.transcriptionPrompt + describe(all);
  }
}
