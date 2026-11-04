/// Plain-words description of an agent step for the chat ("Looked up meena").
/// Unknown tools fall back to their own name, so a new tool is never blank.
class GenieStepLabels {
  GenieStepLabels._();

  /// While the step runs ("Looking up...").
  static String running(String tool, Map<String, dynamic> args) =>
      _describe(tool, args, running: true);

  /// Once it has finished ("Looked up...").
  static String done(String tool, Map<String, dynamic> args) =>
      _describe(tool, args, running: false);

  static String _describe(String tool, Map<String, dynamic> a, {required bool running}) {
    String pick(String ing, String ed) => running ? ing : ed;
    String q(Object? v) => (v == null || '$v'.isEmpty) ? '' : ' "$v"';
    final name = a['nameLike'] ?? a['name'] ?? a['customerName'];

    switch (tool) {
      case 'find_customers':
        return '${pick('Looking up', 'Looked up')} customer${q(name)}';
      case 'get_customer_summary':
        return '${pick('Opening', 'Opened')} the customer\'s summary';
      case 'get_orders':
        return '${pick('Checking', 'Checked')} orders';
      case 'get_due_orders':
        return '${pick('Checking', 'Checked')} what is due';
      case 'get_outstanding':
        return '${pick('Checking', 'Checked')} who owes money';
      case 'get_earnings':
        return '${pick('Adding up', 'Added up')} earnings';
      case 'get_order_details':
        return '${pick('Opening', 'Opened')} an order';
      case 'get_measurements':
        return '${pick('Reading', 'Read')} saved measurements';
      case 'load_skill':
        return '${pick('Getting ready for', 'Got ready for')} ${a['skill'] ?? 'the task'}';
      case 'propose_set_status':
        return '${pick('Preparing', 'Prepared')} a status change${q(a['status'])}';
      case 'propose_set_price':
        return '${pick('Preparing', 'Prepared')} a price change${a['value'] == null ? '' : ' to ₹${a['value']}'}';
      case 'propose_set_due_date':
        return '${pick('Preparing', 'Prepared')} a due date change${q(a['dueDate'])}';
      case 'propose_record_payment':
        return '${pick('Preparing', 'Prepared')} a payment${a['amount'] == null ? '' : ' of ₹${a['amount']}'}';
      case 'propose_create_orders':
        return '${pick('Preparing', 'Prepared')} new orders';
      case 'propose_add_measurement':
        return '${pick('Preparing', 'Prepared')} a measurement';
      case 'propose_add_customer':
        return '${pick('Preparing', 'Prepared')} a new customer${q(name)}';
      case 'propose_add_order_note':
        return '${pick('Preparing', 'Prepared')} an order note';
      case 'draft_message':
        return '${pick('Drafting', 'Drafted')} a WhatsApp message';
    }
    return tool;
  }
}
