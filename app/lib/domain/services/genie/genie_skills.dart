import '../ai_action/ai_action_tools.dart';
import '../ai_query/ai_query_schema.dart';
import '../ai_query/ai_query_tools.dart';
import 'tools/read_tools.dart';
import 'tools/stage_tools.dart';

/// A bundle of instructions + tools the agent loads only when the request
/// needs it. Keeping the base prompt small is what keeps every turn fast and
/// cheap; the full order-intake rules, for example, are dead weight when she
/// only asks "who owes me money?".
class GenieSkill {
  final String id;

  /// One line shown in the catalog so the model knows it can load it.
  final String summary;

  /// Case-insensitive patterns (English, Hinglish, Devanagari, Gujarati) that
  /// load this skill before the first model call, saving a round trip.
  final List<RegExp> triggers;

  /// Extra instructions, added to the system prompt while loaded.
  final String instructions;

  /// Tools that become available while loaded.
  final Set<String> tools;

  /// Needs write tools; dropped entirely on a read-only device.
  final bool writes;

  const GenieSkill({
    required this.id,
    required this.summary,
    required this.triggers,
    required this.instructions,
    required this.tools,
    this.writes = false,
  });

  bool matches(String text) => triggers.any((t) => t.hasMatch(text));
}

RegExp _re(String pattern) => RegExp(pattern, caseSensitive: false, unicode: true);

/// Tools available from the first turn, whatever the request.
const Set<String> genieCoreTools = {
  AiQueryToolNames.findCustomers,
  AiQueryToolNames.getCustomerSummary,
  AiQueryToolNames.getOrders,
  AiQueryToolNames.getDueOrders,
  AiQueryToolNames.getOutstanding,
  AiQueryToolNames.getEarnings,
  GenieReadToolNames.getOrderDetails,
  GenieReadToolNames.getMeasurements,
};

class GenieSkills {
  GenieSkills._();

  static final List<GenieSkill> all = [
    _orders,
    _changes,
    _measurements,
    _customers,
    _messages,
    _analytics,
  ];

  static GenieSkill? byId(String id) {
    for (final s in all) {
      if (s.id == id) return s;
    }
    return null;
  }

  /// Skills loaded when nothing in the request points at a specific one:
  /// quick status/payment changes are by far the most common write.
  static const List<String> defaultIds = ['changes'];

  static final _orders = GenieSkill(
    id: 'orders',
    summary: 'create new orders (with measurements) from a spoken or typed '
        'description',
    triggers: [
      _re(r'\b(new|naya|nayi|nava|create|add|make|book|take)\b.*\border'),
      _re(r'\border\b.*\b(for|ke liye|mate|banao|bana do|karo|add)\b'),
      _re(r'\b(stitch|silai|silaai|banana|banao|bana do|sevo|sivvu)\b'),
      _re(r'\b(blouse|kurti|kurta|pant|trouser|suit|salwar|lehenga|saree|'
          r'saree fall|petticoat|gown|dress|shirt|dupatta|choli|chaniya)\b'),
      _re(r'ऑर्डर|ब्लाउज|कुर्ती|सिलाई|ઓર્ડર|બ્લાઉઝ|સિલાઈ'),
    ],
    tools: {GenieStageToolNames.createOrders, GenieStageToolNames.addCustomer},
    writes: true,
    instructions: '''
CREATING ORDERS
Turn what the tailor says into propose_create_orders for ONE customer. Find
the customer first (find_customers); if she is not in the app use newCustomer.
If the name matches several customers, ask which one (mention phone or last
order) before staging.
- One order per garment or stitching job: "two blouses and a kurti" = 3 orders
  (two Blouse rows). Same garment twice = separate rows so each can be priced.
- Capture everything she said; never drop or rewrite details. Anything about
  one garment that is not its price or a body measurement (fabric, colour,
  style, lining, cost breakdown, aside) goes in that order's description as
  "- **Label:** value" bullets. Keep a cost breakdown, not just its total.
- Price: omit when not decided (0 is a real price). With a total plus some
  item prices, allocate the rest sensibly or omit and say so.
- Due date: only when she stated one; resolve "Friday", "in 10 days" from
  today's date. Never invent a date. If none was given, stage anyway: the
  card asks her to pick it.
- Body measurements (bust, waist, length, sleeve, "size 38"...) go in
  `measurement` as ONE markdown record ("### Blouse" heading, "- **Bust:** 39"
  bullets), words as spoken, never translated. "X into Y" is "X x Y", "and
  half" is ".5", "quarter" is ".25". No measurements said: omit the field.
- "Same measurements as last time": call get_measurements and reuse that text.
- After staging, reply with one short sentence. Do not read the order back.''',
  );

  static final _changes = GenieSkill(
    id: 'changes',
    summary: 'change existing orders: status, payments, price, due date, notes',
    triggers: [
      _re(r'\b(mark|set|change|update|move|make it|ready|done|deliver|delivered|'
          r'collect|collected|picked up|pickup|paid|pay|payment|received|'
          r'got|gave|advance|price|rate|charge|due|deadline|postpone|reschedule|'
          r'note)\b'),
      _re(r'\b(taiyar|ready hai|ho gaya|ho gayi|de diya|le liya|aaya|paise|'
          r'bhugtan|jama|tareekh|tarikh|badlo|badal)\b'),
      _re(r'तैयार|पैसे|जमा|तारीख|બદલ|પૈસા|તૈયાર|તારીખ'),
    ],
    tools: {
      AiActionToolNames.proposeSetStatus,
      AiActionToolNames.proposeRecordPayment,
      AiActionToolNames.proposeSetPrice,
      AiActionToolNames.proposeSetDueDate,
      GenieStageToolNames.addOrderNote,
    },
    writes: true,
    instructions: '''
CHANGING ORDERS
A change only happens when you call a propose_* tool; describing it in text
does nothing, and the user must tap Confirm. Find the order with a lookup tool
to get its id, then stage the change.
- propose_set_status(orderIds, status): pending = in progress, ready = ready
  to collect, done = collected by the customer.
- propose_record_payment(orderIds, amount?): omit amount to pay what remains;
  the order needs a price.
- propose_set_price(orderIds, value) in rupees.
- propose_set_due_date(orderIds, dueDate): resolve to YYYY-MM-DD from today.
- propose_add_order_note(orderIds, note).
Several changes in one request ("Priya's blouse is ready and Meena paid 500")
= one propose_* call each, in the same turn. For one change across several
orders, make ONE call listing every id. If you cannot tell which order is
meant, pass every plausible id so she can tick the right one.
Reply with one short sentence; the card already shows the details.''',
  );

  static final _measurements = GenieSkill(
    id: 'measurements',
    summary: 'save or read a customer\'s body measurements',
    triggers: [
      _re(r'\b(measure|measurement|measurements|naap|nap|size|chest|bust|waist|'
          r'hip|shoulder|sleeve|length|inseam|neck|armhole)\b'),
      _re(r'માપ|नाप|माप'),
    ],
    tools: {
      GenieReadToolNames.getMeasurements,
      GenieStageToolNames.addMeasurement,
    },
    instructions: '''
MEASUREMENTS
To read: call get_measurements and show the text as saved. To save without an
order use propose_add_measurement. Format: "### Garment" heading, then one
"- **Label:** value" bullet per measurement; keep every measurement; keep the
words exactly as spoken, never translate. "X into Y" is "X x Y", "and half"
is ".5", "quarter" is ".25". If measurements are saved along with a new order,
use propose_create_orders' measurement field instead. If
propose_add_measurement is not available you can only read measurements.''',
  );

  static final _customers = GenieSkill(
    id: 'customers',
    summary: 'add a new customer or fix customer details',
    triggers: [
      _re(r'\b(new customer|add customer|add (her|him|them)|naya customer|'
          r'naye customer|save (her|his)? ?(number|contact)|phone number|'
          r'contact)\b'),
      _re(r'ગ્રાહક|ग्राहक'),
    ],
    tools: {GenieStageToolNames.addCustomer},
    writes: true,
    instructions: '''
CUSTOMERS
Use propose_add_customer for a new person. Check find_customers first; two
different customers can share a name, so if one exists ask whether this is the
same person before adding another.''',
  );

  static final _messages = GenieSkill(
    id: 'messages',
    summary: 'draft a WhatsApp message to a customer (ready, reminder, thanks)',
    triggers: [
      _re(r'\b(whatsapp|message|msg|text|remind|reminder|tell (her|him|them)|'
          r'inform|notify|send)\b'),
      _re(r'\b(bol do|bata do|batao|kaho|yaad dila|sandesh)\b'),
      _re(r'સંદેશ|मैसेज|संदेश'),
    ],
    tools: {GenieStageToolNames.draftMessage},
    instructions: '''
MESSAGES
draft_message prepares a WhatsApp message; the user taps to open WhatsApp and
presses send herself. Keep it short, polite and specific (order, amount,
pickup). Write it in the language the customer is likely to read: if unsure,
use the language the user spoke to you. Never promise dates or prices that are
not in the data. Only message one customer per call.
A message about an order's state ("tell her it is ready") is ONLY a message:
do not also change the order's status or anything else unless she asks.
If drafting fails (no phone number), say so plainly and stop.''',
  );

  static final _analytics = GenieSkill(
    id: 'analytics',
    summary: 'unusual reports and totals that need a custom database query',
    triggers: [
      _re(r'\b(report|average|compare|comparison|trend|best|worst|most|least|'
          r'top|per month|monthly|weekly|last year|statistics|stats|breakdown)\b'),
      _re(r'\b(sabse|hisab|hisaab)\b'),
    ],
    tools: {AiQueryToolNames.runSql},
    instructions: '''
CUSTOM QUERIES
Use run_sql only when no typed tool answers the question. Schema and rules:
${AiQuerySchema.description}''',
  );
}
