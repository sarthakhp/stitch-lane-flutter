import 'dart:convert';

import '../backup_format.dart';

/// A restore drill: read a backup the way a real restore would and report what
/// is in it, WITHOUT touching the database. A backup nobody has ever tried to
/// read is a hope, not a backup; this finds a bad one while the data is still
/// on the phone.
class BackupDrillResult {
  final bool ok;
  final int customers;
  final int orders;
  final int measurements;
  final String summary;

  const BackupDrillResult({
    required this.ok,
    required this.customers,
    required this.orders,
    required this.measurements,
    required this.summary,
  });
}

class BackupDrill {
  BackupDrill._();

  /// A backup much smaller than what is on the phone now is suspicious, but
  /// only worth flagging once there is a meaningful amount of data.
  static const _minItemsToCompare = 20;

  static BackupDrillResult check(
    String backupJson, {
    required int localCustomers,
    required int localOrders,
  }) {
    final Object? decoded;
    try {
      decoded = jsonDecode(backupJson);
    } catch (_) {
      return _bad('The backup file is damaged and cannot be read.');
    }
    if (decoded is! Map<String, dynamic>) {
      return _bad('The backup file is not in the expected format.');
    }

    final Map<String, dynamic> upgraded;
    try {
      upgraded = BackupFormat.upgrade(decoded);
    } on BackupFormatException catch (e) {
      return _bad(e.message);
    } catch (e) {
      return _bad('The backup could not be read: $e');
    }

    final boxes = upgraded['boxes'];
    if (boxes is! Map<String, dynamic>) {
      return _bad('The backup has no data in it.');
    }

    // Count what is really in the records, not what the metadata claims, and
    // make sure each record has the fields a restore needs.
    int count(String key, List<String> required) {
      final list = boxes[key];
      if (list == null) return 0;
      if (list is! List) throw FormatException('"$key" is not a list');
      for (final item in list) {
        if (item is! Map) throw FormatException('a record in "$key" is broken');
        for (final field in required) {
          if (item[field] == null) {
            throw FormatException('a record in "$key" is missing "$field"');
          }
        }
      }
      return list.length;
    }

    final int customers, orders, measurements;
    try {
      customers = count('customers', const ['id', 'name']);
      orders = count('orders', const ['id', 'customerId']);
      measurements = count('measurements', const ['id', 'customerId']);
    } on FormatException catch (e) {
      return _bad('The backup is damaged: ${e.message}.');
    }

    final localItems = localCustomers + localOrders;
    final backedUp = customers + orders;
    if (localItems >= _minItemsToCompare && backedUp * 2 < localItems) {
      return BackupDrillResult(
        ok: false,
        customers: customers,
        orders: orders,
        measurements: measurements,
        summary: 'The backup has far less than this phone: $customers '
            'customers and $orders orders, against $localCustomers and '
            '$localOrders here. Back up again.',
      );
    }

    return BackupDrillResult(
      ok: true,
      customers: customers,
      orders: orders,
      measurements: measurements,
      summary: 'Backup is readable: $customers customers, $orders orders, '
          '$measurements measurements.',
    );
  }

  static BackupDrillResult _bad(String why) => BackupDrillResult(
        ok: false,
        customers: 0,
        orders: 0,
        measurements: 0,
        summary: why,
      );
}
