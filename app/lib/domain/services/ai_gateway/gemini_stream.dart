import 'dart:convert';

/// Puts the pieces of a streamed Gemini reply back together into the single
/// response shape the non-streaming call returns, so everything downstream
/// (tool calls, thought signatures, usage) is parsed by the same code.
class GeminiStreamAssembler {
  final List<Map<String, dynamic>> _parts = [];
  Map<String, dynamic>? _usage;
  String? _finishReason;

  /// All text received so far, joined.
  String get text => [
        for (final p in _parts)
          if (p.containsKey('text') && p['thought'] != true) p['text'] as String,
      ].join();

  void add(Map<String, dynamic> chunk) {
    final usage = chunk['usageMetadata'];
    if (usage is Map<String, dynamic>) _usage = usage;

    final candidates = chunk['candidates'];
    if (candidates is! List || candidates.isEmpty) return;
    final candidate = candidates.first as Map<String, dynamic>;
    _finishReason = candidate['finishReason'] as String? ?? _finishReason;

    final parts = (candidate['content'] as Map<String, dynamic>?)?['parts'];
    if (parts is! List) return;
    for (final raw in parts) {
      final part = Map<String, dynamic>.from(raw as Map);
      final last = _parts.isEmpty ? null : _parts.last;
      // Consecutive plain text pieces are one text; anything else (a tool
      // call, a thought signature) is kept verbatim and in order.
      if (last != null && _isPlainText(part) && _isPlainText(last)) {
        last['text'] = (last['text'] as String) + (part['text'] as String);
      } else {
        _parts.add(part);
      }
    }
  }

  static bool _isPlainText(Map<String, dynamic> p) =>
      p.containsKey('text') &&
      p['thought'] != true &&
      !p.containsKey('thoughtSignature') &&
      !p.containsKey('functionCall');

  /// The reply as one non-streaming style response.
  Map<String, dynamic> get response => {
        'candidates': [
          {
            'content': {'role': 'model', 'parts': _parts},
            if (_finishReason != null) 'finishReason': _finishReason,
          },
        ],
        if (_usage != null) 'usageMetadata': _usage,
      };

  bool get isEmpty => _parts.isEmpty;
}

/// Reads the value of one top-level string field out of JSON that is still
/// arriving, so the answer can be shown while the model is still writing it.
class PartialJsonString {
  PartialJsonString._();

  /// What has arrived of `"[key]": "..."` in [raw], unescaped, or '' if the
  /// field has not started. An unfinished escape at the end is left out.
  static String extract(String raw, String key) {
    final marker = RegExp('"${RegExp.escape(key)}"\\s*:\\s*"');
    final start = marker.firstMatch(raw);
    if (start == null) return '';

    final out = StringBuffer();
    var i = start.end;
    while (i < raw.length) {
      final c = raw[i];
      if (c == '"') break; // the field is complete
      if (c != r'\') {
        out.write(c);
        i++;
        continue;
      }
      if (i + 1 >= raw.length) break; // escape cut off by the network
      final n = raw[i + 1];
      switch (n) {
        case 'n':
          out.write('\n');
        case 't':
          out.write('\t');
        case 'r':
          break;
        case 'u':
          if (i + 6 > raw.length) return out.toString();
          final code = int.tryParse(raw.substring(i + 2, i + 6), radix: 16);
          if (code != null) out.writeCharCode(code);
          i += 6;
          continue;
        default:
          out.write(n); // \" \\ \/
      }
      i += 2;
    }
    return out.toString();
  }

  /// True if [raw] is complete JSON (used to tell a final answer from text).
  static bool isComplete(String raw) {
    try {
      jsonDecode(raw);
      return true;
    } catch (_) {
      return false;
    }
  }
}
