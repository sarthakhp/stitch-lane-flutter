/// Builds the `wa.me` link that opens a WhatsApp chat with the message already
/// typed in. The app never sends anything itself: the user presses send.
class WhatsAppLink {
  WhatsAppLink._();

  /// Returns null when [phone] has too few digits to be a number.
  ///
  /// A bare 10-digit number is taken as Indian (+91); anything longer is used
  /// as written, with any leading "+" or "00" dropped, since wa.me wants the
  /// full international number without them.
  static Uri? build(String phone, String message) {
    var digits = phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.startsWith('00')) digits = digits.substring(2);
    if (digits.length == 11 && digits.startsWith('0')) {
      digits = digits.substring(1); // 0-prefixed local format
    }
    if (digits.length == 10) digits = '91$digits';
    if (digits.length < 11) return null;
    return Uri.https('wa.me', '/$digits', {'text': message});
  }
}
