import 'dart:convert';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;

import '../../../utils/app_logger.dart';

/// Thrown when the user's monthly AI wallet is empty (Worker returns HTTP 402).
class WalletEmptyException implements Exception {
  final int balanceMinor;
  const WalletEmptyException(this.balanceMinor);

  @override
  String toString() => 'WalletEmptyException: balance=$balanceMinor paise';
}

/// Request shape for the Worker /chat endpoint — mirrors the Gemini
/// generateContent API so the Worker can forward it directly.
class WorkerChatRequest {
  final String model;
  final List<Map<String, dynamic>> contents;
  final Map<String, dynamic>? systemInstruction;
  final Map<String, dynamic>? generationConfig;
  final List<Map<String, dynamic>>? tools;

  /// Gemini `toolConfig`, e.g. to force a tool call.
  final Map<String, dynamic>? toolConfig;

  const WorkerChatRequest({
    required this.model,
    required this.contents,
    this.systemInstruction,
    this.generationConfig,
    this.tools,
    this.toolConfig,
  });

  Map<String, dynamic> toJson() => {
        'model': model,
        'contents': contents,
        if (systemInstruction != null) 'systemInstruction': systemInstruction,
        if (generationConfig != null) 'generationConfig': generationConfig,
        if (tools != null) 'tools': tools,
        if (toolConfig != null) 'toolConfig': toolConfig,
      };
}

/// Worker rejected the call because this user sent too many requests.
class AiRateLimitedException implements Exception {
  const AiRateLimitedException();

  @override
  String toString() => 'AiRateLimitedException';
}

/// Non-200, non-402 response from the Worker.
class WorkerHttpException implements Exception {
  final String path;
  final int statusCode;
  final String body;
  const WorkerHttpException(this.path, this.statusCode, this.body);

  @override
  String toString() => 'Worker $path error $statusCode: $body';
}

/// Response from the Worker /chat endpoint.
class WorkerChatResponse {
  /// The raw Gemini generateContent response forwarded by the Worker.
  final Map<String, dynamic> geminiResponse;

  /// New wallet balance in paise after this call was deducted.
  final int newBalanceMinor;

  const WorkerChatResponse({
    required this.geminiResponse,
    required this.newBalanceMinor,
  });
}

/// HTTP client for the Cloudflare wallet Worker.
///
/// All AI calls that are routed through the Worker go here. The Worker holds
/// the real API keys and enforces the wallet balance server-side — the app
/// never touches the keys or writes the balance directly.
class WalletWorkerClient {
  WalletWorkerClient._();
  static final WalletWorkerClient instance = WalletWorkerClient._();

  // The deployed Worker URL. Update if the Worker is redeployed to a
  // custom domain.
  static const _baseUrl =
      'https://stitch-genie-wallet.sarthakpatel2002-61e.workers.dev';

  static const _timeout = Duration(seconds: 60);

  /// Sends a chat request to the Worker and returns the Gemini response +
  /// new balance. Throws [WalletEmptyException] on HTTP 402.
  Future<WorkerChatResponse> chat(WorkerChatRequest request) async {
    final body = await _post('/chat', request.toJson());
    return WorkerChatResponse(
      geminiResponse: body['result'] as Map<String, dynamic>,
      newBalanceMinor: (body['balanceMinor'] as num?)?.toInt() ?? 0,
    );
  }

  /// Like [chat], but the Worker passes Gemini's reply through as it is
  /// written. Yields each decoded Server-Sent-Events chunk. Throws the same
  /// exceptions as [chat], before any chunk, for 402 / 429 / other failures.
  Stream<Map<String, dynamic>> chatStream(WorkerChatRequest request) async* {
    final headers = await _authHeaders();
    final client = http.Client();
    try {
      final req = http.Request('POST', Uri.parse('$_baseUrl/chat-stream'))
        ..headers.addAll({...headers, 'Content-Type': 'application/json'})
        ..body = jsonEncode(request.toJson());
      var res = await client.send(req).timeout(_timeout);
      for (final delay in _retryDelays) {
        if (!_transientStatuses.contains(res.statusCode)) break;
        AppLogger.warning('WalletWorkerClient: /chat-stream got ${res.statusCode}, retrying');
        await res.stream.drain<void>();
        await Future.delayed(delay);
        final again = http.Request('POST', req.url)
          ..headers.addAll(req.headers)
          ..body = req.body;
        res = await client.send(again).timeout(_timeout);
      }

      if (res.statusCode != 200) {
        final text = await res.stream.bytesToString();
        if (res.statusCode == 402) {
          final body = jsonDecode(text) as Map<String, dynamic>;
          throw WalletEmptyException((body['balanceMinor'] as num?)?.toInt() ?? 0);
        }
        if (res.statusCode == 429) throw const AiRateLimitedException();
        throw WorkerHttpException('/chat-stream', res.statusCode, text);
      }

      final lines = res.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          // A stalled stream must fail, not hang the chat.
          .timeout(const Duration(seconds: 30));
      await for (final line in lines) {
        if (!line.startsWith('data:')) continue;
        final payload = line.substring(5).trim();
        if (payload.isEmpty || payload == '[DONE]') continue;
        yield jsonDecode(payload) as Map<String, dynamic>;
      }
    } finally {
      client.close();
    }
  }

  /// One-shot Sarvam transcription via the Worker. Returns the raw Sarvam
  /// response (`transcript` etc.). Throws [WalletEmptyException] on 402.
  Future<Map<String, dynamic>> sttBatch({
    required String audioBase64,
    required String mimeType,
    required int audioDurationMs,
    required String model,
    required String languageCode,
    required String mode,
  }) async {
    final body = await _post('/stt-batch', {
      'audioBase64': audioBase64,
      'mimeType': mimeType,
      'audioDurationMs': audioDurationMs,
      'model': model,
      'languageCode': languageCode,
      'mode': mode,
    });
    return body['result'] as Map<String, dynamic>;
  }

  /// Google's side sometimes fails for a moment (502/503/504 through the
  /// Worker). A call is only billed when it succeeds, so asking again is safe.
  static const _transientStatuses = {502, 503, 504};
  static const _retryDelays = [Duration(milliseconds: 800), Duration(seconds: 2)];

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> payload,
  ) async {
    final headers = await _authHeaders();
    http.Response response;
    var attempt = 0;
    while (true) {
      response = await http
          .post(
            Uri.parse('$_baseUrl$path'),
            headers: {...headers, 'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
          .timeout(_timeout);
      if (!_transientStatuses.contains(response.statusCode) ||
          attempt >= _retryDelays.length) {
        break;
      }
      AppLogger.warning('WalletWorkerClient: $path got ${response.statusCode}, retrying');
      await Future.delayed(_retryDelays[attempt++]);
    }

    if (response.statusCode == 402) {
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      throw WalletEmptyException((body['balanceMinor'] as num?)?.toInt() ?? 0);
    }
    if (response.statusCode == 429) throw const AiRateLimitedException();
    if (response.statusCode != 200) {
      throw WorkerHttpException(path, response.statusCode, response.body);
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// WebSocket URL + auth headers for a Worker streaming relay
  /// (`/stt-stream`, `/tts-stream`). The Worker adds the Sarvam key and
  /// meters the session itself.
  Future<({Uri uri, Map<String, String> headers})> streamTarget(
    String path,
    Map<String, String> query,
  ) async {
    final headers = await _authHeaders();
    final base = Uri.parse(_baseUrl);
    return (
      uri: base.replace(scheme: 'wss', path: path, queryParameters: query),
      headers: headers,
    );
  }

  DateTime? _appCheckRetryAt;

  Future<Map<String, String>> _authHeaders() async {
    final idToken = await _getIdToken();
    String? appCheck;
    final retryAt = _appCheckRetryAt;
    if (retryAt == null || DateTime.now().isAfter(retryAt)) {
      try {
        // SDK caches valid tokens, so this is normally instant.
        appCheck = await FirebaseAppCheck.instance.getToken();
        _appCheckRetryAt = null;
      } catch (e) {
        // A failing App Check (not set up, unregistered debug device) costs a
        // network round trip per AI call; back off instead of paying it on
        // every request. The Worker decides what a missing token means.
        _appCheckRetryAt = DateTime.now().add(const Duration(minutes: 10));
        AppLogger.warning('App Check token unavailable, retry in 10 min: $e');
      }
    }
    return {
      'Authorization': 'Bearer $idToken',
      if (appCheck != null) 'X-Firebase-AppCheck': appCheck,
    };
  }

  Future<String> _getIdToken() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw Exception('WalletWorkerClient: user not signed in');
    final token = await user.getIdToken();
    if (token == null) throw Exception('WalletWorkerClient: could not get ID token');
    return token;
  }
}
