import '../../../backend/database/sqlite_database.dart';
import '../ai_query/ai_query_sql.dart';

/// A customer as the agent needs to see them.
class GenieCustomer {
  final String id;
  final String name;
  final String? phone;
  const GenieCustomer({required this.id, required this.name, this.phone});
}

/// Counts shown to the model on every turn so common questions
/// ("what's due today?") need no tool call at all.
class GenieShopSnapshot {
  final int dueToday;
  final int overdue;
  final int readyToCollect;
  final int unpaidTotal;
  final List<GenieCustomer> recentCustomers;

  const GenieShopSnapshot({
    this.dueToday = 0,
    this.overdue = 0,
    this.readyToCollect = 0,
    this.unpaidTotal = 0,
    this.recentCustomers = const [],
  });

  static const empty = GenieShopSnapshot();
}

/// Read access the agent's own tools need beyond the shared query handlers.
/// An interface so the agent can be driven by tests with canned data.
abstract class GenieData {
  Future<GenieCustomer?> customerById(String id);

  /// Customers whose name contains [nameLike] (case-insensitive).
  Future<List<GenieCustomer>> customersNamed(String nameLike);

  /// Newest-first measurement records for a customer.
  Future<List<Map<String, dynamic>>> measurementsFor(String customerId,
      {int limit = 3});

  /// One order with its notes and payment history, or null.
  Future<Map<String, dynamic>?> orderDetails(String orderId);

  Future<GenieShopSnapshot> snapshot(DateTime now);
}

class SqliteGenieData implements GenieData {
  const SqliteGenieData();

  @override
  Future<GenieCustomer?> customerById(String id) async {
    final rows = await SqliteDatabase.rawQuery(
      'SELECT id, name, phone_number FROM customers WHERE id = ? LIMIT 1',
      [id],
    );
    return rows.isEmpty ? null : _customer(rows.first);
  }

  @override
  Future<List<GenieCustomer>> customersNamed(String nameLike) async {
    final rows = await SqliteDatabase.rawQuery(
      'SELECT id, name, phone_number FROM customers '
      'WHERE LOWER(name) LIKE LOWER(?) ORDER BY name LIMIT 20',
      ['%${nameLike.trim()}%'],
    );
    return rows.map(_customer).toList();
  }

  @override
  Future<List<Map<String, dynamic>>> measurementsFor(String customerId,
      {int limit = 3}) {
    return SqliteDatabase.rawQuery(
      'SELECT id, description, created, modified FROM measurements '
      'WHERE customer_id = ? ORDER BY modified DESC LIMIT ?',
      [customerId, limit],
    );
  }

  @override
  Future<Map<String, dynamic>?> orderDetails(String orderId) async {
    final rows = await SqliteDatabase.rawQuery(
      'SELECT o.id, o.customer_id, c.name AS customer_name, o.title, '
      'o.description, o.value, o.status, o.due_date, o.created, '
      'o.total_paid_amount, o.payments, ${AiQuerySql.outstanding} AS outstanding '
      'FROM orders o JOIN customers c ON c.id = o.customer_id '
      'WHERE o.id = ? LIMIT 1',
      [orderId],
    );
    return rows.isEmpty ? null : rows.first;
  }

  @override
  Future<GenieShopSnapshot> snapshot(DateTime now) async {
    final today = _iso(now);
    final counts = await SqliteDatabase.rawQuery('''
      SELECT
        SUM(CASE WHEN status != 'done' AND substr(due_date,1,10) = ? THEN 1 ELSE 0 END) AS due_today,
        SUM(CASE WHEN status != 'done' AND substr(due_date,1,10) < ? THEN 1 ELSE 0 END) AS overdue,
        SUM(CASE WHEN status = 'ready' THEN 1 ELSE 0 END) AS ready,
        COALESCE(SUM(${AiQuerySql.outstanding}), 0) AS unpaid
      FROM orders o
    ''', [today, today]);
    final recent = await SqliteDatabase.rawQuery('''
      SELECT c.id, c.name, c.phone_number
      FROM customers c JOIN orders o ON o.customer_id = c.id
      GROUP BY c.id ORDER BY MAX(o.created) DESC LIMIT 3
    ''');
    final row = counts.isEmpty ? const <String, Object?>{} : counts.first;
    int n(String k) => (row[k] as num?)?.toInt() ?? 0;
    return GenieShopSnapshot(
      dueToday: n('due_today'),
      overdue: n('overdue'),
      readyToCollect: n('ready'),
      unpaidTotal: n('unpaid'),
      recentCustomers: recent.map(_customer).toList(),
    );
  }

  static GenieCustomer _customer(Map<String, Object?> r) => GenieCustomer(
        id: r['id'] as String,
        name: r['name'] as String,
        phone: r['phone_number'] as String?,
      );

  static String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
