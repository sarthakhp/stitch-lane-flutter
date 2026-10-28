import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/backup_format.dart';
import 'package:stitch_lane_app/domain/services/backup_safety/backup_drill.dart';

String _backup({
  int customers = 2,
  int orders = 3,
  int measurements = 1,
  int? formatVersion,
  void Function(Map<String, dynamic>)? tweak,
}) {
  final data = <String, dynamic>{
    'version': '1.0.0',
    'formatVersion': formatVersion ?? BackupFormat.current,
    'boxes': {
      'customers': [
        for (var i = 0; i < customers; i++) {'id': 'c$i', 'name': 'Customer $i'}
      ],
      'orders': [
        for (var i = 0; i < orders; i++) {'id': 'o$i', 'customerId': 'c0'}
      ],
      'measurements': [
        for (var i = 0; i < measurements; i++) {'id': 'm$i', 'customerId': 'c0'}
      ],
    },
  };
  tweak?.call(data);
  return jsonEncode(data);
}

BackupDrillResult drill(String json, {int c = 2, int o = 3}) =>
    BackupDrill.check(json, localCustomers: c, localOrders: o);

void main() {
  test('a good backup is readable and counts what is really inside', () {
    final r = drill(_backup(customers: 5, orders: 9, measurements: 4), c: 5, o: 9);
    expect(r.ok, isTrue);
    expect([r.customers, r.orders, r.measurements], [5, 9, 4]);
    expect(r.summary, contains('5 customers'));
  });

  test('damaged JSON is caught', () {
    final r = drill('{"boxes": [oops');
    expect(r.ok, isFalse);
    expect(r.summary, contains('damaged'));
  });

  test('a file that is not a backup is caught', () {
    expect(drill('[1,2,3]').ok, isFalse);
    expect(drill('"hello"').ok, isFalse);
  });

  test('a backup with no data section is caught', () {
    final r = drill(_backup(tweak: (d) => d.remove('boxes')));
    expect(r.ok, isFalse);
  });

  test('a record missing a required field is caught, naming the field', () {
    final r = drill(_backup(tweak: (d) {
      ((d['boxes'] as Map)['orders'] as List).add({'id': 'bad'});
    }));
    expect(r.ok, isFalse);
    expect(r.summary, contains('customerId'));
  });

  test('a backup from a NEWER app is refused with the app\'s own message', () {
    final r = drill(_backup(formatVersion: BackupFormat.current + 1));
    expect(r.ok, isFalse);
  });

  test('metadata that lies is ignored: real records are counted', () {
    final r = drill(_backup(customers: 2, orders: 2, tweak: (d) {
      d['metadata'] = {'customerCount': 999, 'orderCount': 999};
    }));
    expect([r.customers, r.orders], [2, 2]);
  });

  test('a backup far smaller than this phone is flagged once there is real data', () {
    final r = drill(_backup(customers: 3, orders: 4), c: 40, o: 120);
    expect(r.ok, isFalse);
    expect(r.summary, contains('far less'));
  });

  test('a small shop is never flagged for size', () {
    expect(drill(_backup(customers: 1, orders: 1), c: 5, o: 8).ok, isTrue);
  });
}
