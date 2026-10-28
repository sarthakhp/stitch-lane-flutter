import '../ai_action/proposed_action.dart';

/// The one-line reply shown with confirm cards when the model's only work in a
/// turn was to stage changes. Writing it here instead of asking the model saves
/// a whole round trip (about a second and a half) on the most common request;
/// the cards already carry every detail.
class GenieStagedReply {
  GenieStagedReply._();

  static String forActions(List<ProposedAction> actions) {
    if (actions.isEmpty) return '';
    if (actions.length > 1) {
      return 'Ready: ${actions.length} changes. Check each card and confirm.';
    }
    final a = actions.single;
    switch (a.kind) {
      case ProposedActionKind.createOrders:
        final n = (a.params['orders'] as List?)?.length ?? 0;
        final missing = (a.params['orders'] as List? ?? const [])
            .any((o) => (o as Map)['dueDate'] == null);
        final what = n == 1 ? '1 order' : '$n orders';
        return missing
            ? 'Ready: $what for ${a.params['customerName']}. Pick the due date, then Save.'
            : 'Ready: $what for ${a.params['customerName']}. Tap Save.';
      case ProposedActionKind.addMeasurement:
        return 'Measurements ready for ${a.params['customerName']}. Tap Save.';
      case ProposedActionKind.addCustomer:
        return 'Ready to add ${a.params['name']}. Tap Save.';
      case ProposedActionKind.sendMessage:
        return 'Message ready for ${a.params['customerName']}. Tap Open WhatsApp.';
      case ProposedActionKind.setStatus:
      case ProposedActionKind.recordPayment:
      case ProposedActionKind.setPrice:
      case ProposedActionKind.setDueDate:
      case ProposedActionKind.addOrderNote:
        return a.candidateOrderIds.length > 1
            ? 'Tick the orders and tap Confirm.'
            : 'Tap Confirm to apply.';
    }
  }
}
