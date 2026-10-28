import 'genie_data.dart';

/// Start-screen suggestions built from what is actually going on in the shop,
/// so the first tap is already useful ("2 overdue") instead of a generic
/// question. Tapping one sends it as her message.
class GenieSuggestions {
  GenieSuggestions._();

  static const fallback = [
    'What is due today?',
    'Who owes me money?',
    'How much did I earn this month?',
    'Show orders due this week',
  ];

  static List<String> from(GenieShopSnapshot s, {int max = 4}) {
    final out = <String>[
      if (s.overdue > 0) 'Show my ${s.overdue} overdue order${s.overdue == 1 ? '' : 's'}',
      if (s.dueToday > 0) 'What is due today? (${s.dueToday})',
      if (s.readyToCollect > 0)
        'Remind customers whose orders are ready (${s.readyToCollect})',
      if (s.unpaidTotal > 0) 'Who owes me money? (₹${s.unpaidTotal})',
      'How much did I earn this month?',
      'Show orders due this week',
    ];
    return out.take(max).toList();
  }
}
