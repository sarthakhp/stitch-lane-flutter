/// Fuzzy matching of spoken or typed customer names against saved ones, so
/// "mina patel" finds "Meena Patel" and "priya shah" finds "Priya Shah"
/// before the model is even called. Latin script only; other scripts fall
/// through to the model's own lookup tools.
class NameMatcher {
  NameMatcher._();

  /// Words that appear in requests but are never part of a name.
  static const _stop = {
    'the', 'and', 'for', 'with', 'new', 'old', 'order', 'orders', 'done',
    'ready', 'mark', 'paid', 'pay', 'payment', 'price', 'rate', 'due', 'date',
    'today', 'tomorrow', 'friday', 'monday', 'tuesday', 'wednesday',
    'thursday', 'saturday', 'sunday', 'november', 'december', 'october',
    'aaj', 'kal', 'hai', 'hain', 'kar', 'karo', 'diya', 'diye', 'liya', 'bhi',
    'aur', 'tak', 'ruko', 'ek', 'kitne', 'kitna', 'baaki', 'whatsapp',
    'message', 'blouse', 'kurti', 'kurta', 'suit', 'pant', 'lehenga',
    'saree', 'dress', 'gown', 'banao', 'bana', 'dena', 'dedo', 'rakh', 'rupees',
    'rupaye', 'each', 'total', 'send', 'tell', 'text', 'customer', 'bust',
    'waist', 'hip', 'length', 'sleeve', 'size', 'same', 'last', 'time', 'next',
    'week', 'month', 'this', 'that', 'what', 'who', 'how', 'many', 'much',
    'owes', 'owe', 'money', 'show', 'give', 'make', 'push', 'move', 'change',
    'set', 'add', 'remove', 'note', 'picked', 'collected',
  };

  /// Lower-cased Latin words of 3+ letters that could be names.
  static List<String> tokens(String text) => [
        for (final m in RegExp(r'[a-zA-Z]{3,}').allMatches(text))
          if (!_stop.contains(m.group(0)!.toLowerCase())) m.group(0)!.toLowerCase(),
      ];

  /// Collapses the spellings Indian names vary in: ee/i, oo/u, sh/s, w/v...
  static String normalize(String word) {
    var s = word.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    for (final (from, to) in const [
      ('sh', 's'), ('ch', 'c'), ('kh', 'k'), ('gh', 'g'), ('th', 't'),
      ('dh', 'd'), ('bh', 'b'), ('ph', 'f'), ('jh', 'j'),
      ('ee', 'i'), ('oo', 'u'), ('ii', 'i'), ('aa', 'a'), ('ei', 'i'),
      ('w', 'v'), ('z', 'j'), ('y', 'i'), ('h', ''),
    ]) {
      s = s.replaceAll(from, to);
    }
    return s.replaceAllMapped(RegExp(r'(.)\1+'), (m) => m.group(1)!);
  }

  static bool wordsMatch(String queryWord, String nameWord) {
    final a = normalize(queryWord), b = normalize(nameWord);
    if (a.isEmpty || b.isEmpty) return false;
    if (a == b) return true;
    if (a.length >= 4 && b.startsWith(a)) return true; // "pri" style short forms
    // One slip is fine, but never in the first letter: Kavita and Savita are
    // different people.
    if (a.length >= 5 && b.length >= 5 && a[0] == b[0] && _distance(a, b) <= 1) return true;
    return false;
  }

  /// How many words of [name] are matched by some word in [queryTokens].
  static int score(List<String> queryTokens, String name) {
    var hits = 0;
    for (final nameWord in RegExp(r'[a-zA-Z]+').allMatches(name).map((m) => m.group(0)!)) {
      if (queryTokens.any((q) => wordsMatch(q, nameWord))) hits++;
    }
    return hits;
  }

  static int _distance(String a, String b) {
    if ((a.length - b.length).abs() > 1) return 2;
    var prev = List<int>.generate(b.length + 1, (i) => i);
    for (var i = 1; i <= a.length; i++) {
      final cur = List<int>.filled(b.length + 1, 0)..[0] = i;
      for (var j = 1; j <= b.length; j++) {
        final cost = a[i - 1] == b[j - 1] ? 0 : 1;
        cur[j] = [prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost]
            .reduce((x, y) => x < y ? x : y);
      }
      prev = cur;
    }
    return prev[b.length];
  }
}
