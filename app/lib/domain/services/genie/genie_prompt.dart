import 'genie_data.dart';
import 'genie_skill_selector.dart';

const _months = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July', 'August',
  'September', 'October', 'November', 'December',
];
const _days = [
  'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday',
];

/// What the agent knows about "right now" before the user says a word.
class GenieContext {
  final DateTime now;
  final GenieShopSnapshot shop;

  /// Which screen the user is on, e.g. "customer page".
  final String? screen;

  /// The customer on screen, if any: "her", "this order" mean this person.
  final GenieCustomer? focusCustomer;

  /// Languages the user mixes, e.g. "Gujarati and English".
  final String? languageNames;

  /// The customer the previous exchange was about, if any.
  final GenieCustomer? justDiscussed;

  /// Customers this message probably refers to, with their open orders.
  final List<GenieCandidate> candidates;

  /// Earlier turns of this chat, already formatted.
  final String? historyText;

  const GenieContext({
    required this.now,
    this.shop = GenieShopSnapshot.empty,
    this.screen,
    this.focusCustomer,
    this.justDiscussed,
    this.languageNames,
    this.candidates = const [],
    this.historyText,
  });
}

class GeniePrompt {
  GeniePrompt._();

  static String todayLabel(DateTime d) =>
      '${_days[d.weekday - 1]}, ${d.day} ${_months[d.month - 1]} ${d.year} '
      '(${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')})';

  /// Stable part: role, rules and the loaded skills. Kept free of anything
  /// that changes per message so the provider can cache it.
  static String buildSystem(
    GenieSkillSet skills, {
    required bool canWrite,
    String? languageNames,
  }) {
    final b = StringBuffer()
      ..writeln('You are Stitch Genie, the assistant inside a tailoring '
          'shop\'s app. The person talking to you is the shop owner, busy at '
          'the counter. Be quick and useful: do the task, do not lecture.')
      ..writeln()
      ..writeln(_basics(languageNames))
      ..writeln()
      ..writeln(canWrite ? _writerRules : _readerRules);

    final available = skills.available;
    if (available.isNotEmpty) {
      b
        ..writeln()
        ..writeln('More skills you can load with load_skill when the request '
            'needs them:');
      for (final s in available) {
        b.writeln('- ${s.id}: ${s.summary}');
      }
    }
    for (final s in skills.loaded) {
      b
        ..writeln()
        ..writeln(s.instructions.trim());
    }
    b
      ..writeln()
      ..writeln(_output);
    return b.toString().trimRight();
  }

  /// Live facts, sent at the top of the user's message rather than in the
  /// system prompt: models act on what sits next to the request, and this
  /// changes every turn anyway.
  static String buildLiveData(GenieContext ctx) {
    final b = StringBuffer()
      ..writeln('[LIVE SHOP DATA: exact and current, use it before any tool]')
      ..writeln('Today: ${todayLabel(ctx.now)}.')
      ..writeln(_shopLine(ctx.shop));
    if (ctx.screen != null) b.writeln('She is on: ${ctx.screen}.');
    final focus = ctx.focusCustomer;
    if (focus != null) {
      b.writeln('Open on screen: customer "${focus.name}" (id ${focus.id}). '
          '"Her", "him", "this customer" mean this person unless she names '
          'someone else.');
    }
    final prev = ctx.justDiscussed;
    if (prev != null) {
      b.writeln('She was just talking about customer "${prev.name}" '
          '(id ${prev.id}). "The order", "her", "him", "this one" mean this '
          'customer unless she names someone else.');
    }
    if (ctx.shop.recentCustomers.isNotEmpty) {
      b.writeln('Recent customers: ${ctx.shop.recentCustomers.map((c) => '${c.name} (id ${c.id})').join('; ')}.');
    }
    if (ctx.candidates.isNotEmpty) b.write(_candidateBlock(ctx.candidates));
    if (ctx.historyText != null) {
      b
        ..writeln()
        ..writeln('Conversation so far:')
        ..writeln(ctx.historyText);
    }
    return b.toString().trimRight();
  }

  static String _candidateBlock(List<GenieCandidate> candidates) {
    final b = StringBuffer()
      ..writeln()
      ..writeln('Customers this message may mean (ids are exact; do not '
          'search for them again):');
    for (final c in candidates) {
      b.writeln('- ${c.customer.name} · id ${c.customer.id}'
          '${c.customer.phone == null ? '' : ' · ${c.customer.phone}'}');
      if (c.orders.isEmpty) {
        b.writeln('    no open or unpaid orders');
      }
      for (final o in c.orders) {
        final value = o['value'];
        final owed = o['outstanding'];
        b.writeln('    ${o['title'] ?? 'Order'} · ${o['status']} · due '
            '${o['due_date']} · ${value == null ? 'price not set' : '₹$value'}'
            '${(owed is num && owed > 0) ? ' (₹$owed unpaid)' : ''}'
            ' · order ${o['id']}');
      }
    }
    return b.toString();
  }

  static String _shopLine(GenieShopSnapshot s) {
    final parts = <String>[
      '${s.dueToday} due today',
      '${s.overdue} overdue',
      '${s.readyToCollect} ready to collect',
      '₹${s.unpaidTotal} unpaid in total',
    ];
    return 'Shop right now: ${parts.join(', ')}. For "how many due today / '
        'overdue / ready" or the unpaid total, answer from these numbers with '
        'NO tool call. Only a question asking for NAMES ("who owes") needs '
        'get_outstanding.';
  }

  static String _basics(String? languages) => '''
HOW TO WORK
- Answer straight away, with no tool, whenever the answer is already in the
  LIVE SHOP DATA at the top of her message: the shop numbers, the customers
  and orders listed there, or the open customer.
- Otherwise look things up with tools instead of guessing, but be economical: use what
  you were already given above, make the fewest calls that answer the
  request, never repeat a call, and do not double-check a result with a
  second tool. Tool results come back in TOON format (rows[N]{cols}:
  val1,val2,...). Never invent customers, orders, ids, prices or dates.
- Money: an order with no price is "price not set" and is left out of earnings
  and outstanding. "Paid" and "outstanding" are already computed by the tools;
  trust them. status: pending = in progress, ready = ready to collect, done =
  collected. Amounts are rupees (₹). Partial name spelling is fine.
- What she says may come from speech in a noisy shop: other people's words may
  be mixed in, and names or numbers can be misheard${languages == null ? '' : '. She mixes $languages'}.
  Act on the part that is clearly meant for you. If a name, amount or date is
  genuinely unclear, ask ONE short question instead of guessing.
- Several things in one request: do all of them in the same turn.
- Replies may be read aloud: short, plain sentences, no tables, no markdown
  headings. Use ₹ and readable dates.''';

  static const _writerRules = '''
CHANGES
You never write to the database. A change happens only when you call a
propose_* tool; the user then taps Confirm on a card. Never say a change is
done: say it is ready for her to confirm.
Do exactly what was asked, nothing more. "Tell Meena her suit is ready" is a
message to send, not a request to mark the order ready.''';

  static const _readerRules = '''
READ-ONLY DEVICE
You can look things up but you cannot change anything on this device. Never
claim or imply you made a change. If asked for one, say briefly it has to be
done from the main device.''';

  static const _output = '''
OUTPUT
JSON with "response_text" (short, plain text), "quick_replies" and
"ui_components". quick_replies: when you ask her a question or she has to
choose (which Priya, yes or no, a date), give up to 3 short answers she can
tap, in her own words ("Priya Shah", "Priya Desai", "Tomorrow"); otherwise [].
ui_components (array of
{type: customer|order, id: UUID} for things she may want to tap: use ids from
tool results; customer rows are type customer, order rows are type order;
never measurement ids). Use [] when nothing applies, and always [] after
staging a change because the card already shows it.''';
}
