import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/ai_action/whatsapp_link.dart';

void main() {
  test('a 10-digit number gets the India prefix', () {
    final u = WhatsAppLink.build('98200 11111', 'Hi')!;
    expect(u.host, 'wa.me');
    expect(u.path, '/919820011111');
    expect(u.queryParameters['text'], 'Hi');
  });

  test('+91 and 0-prefixed forms normalise to the same number', () {
    expect(WhatsAppLink.build('+91 98200-11111', 'x')!.path, '/919820011111');
    expect(WhatsAppLink.build('09820011111', 'x')!.path, '/919820011111');
    expect(WhatsAppLink.build('0091 9820011111', 'x')!.path, '/919820011111');
  });

  test('other countries are kept as written', () {
    expect(WhatsAppLink.build('+1 415 555 0100', 'x')!.path, '/14155550100');
  });

  test('too-short numbers give no link', () {
    expect(WhatsAppLink.build('12345', 'x'), isNull);
    expect(WhatsAppLink.build('', 'x'), isNull);
  });

  test('the message is URL-encoded, including non-latin text', () {
    final u = WhatsAppLink.build('9820011111', 'તમારો ઓર્ડર તૈયાર છે & ₹500')!;
    expect(u.toString(), contains('text='));
    expect(u.queryParameters['text'], 'તમારો ઓર્ડર તૈયાર છે & ₹500');
  });
}
