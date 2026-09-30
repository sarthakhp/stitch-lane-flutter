import 'dart:convert';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;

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

  const WorkerChatRequest({
    required this.model,
    required this.contents,
    this.systemInstruction,
    this.generationConfig,
    this.tools,
  });

  Map<String, dynamic> toJson() => {
        'model': model,
        'contents': contents,
        if (systemInstruction != null) 'systemInstruction': systemInstruction,
        if (generationConfig != null) 'generationConfig': generationConfig,
        if (tools != null) 'tools': tools,
      };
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
    final idToken = await _getIdToken();
    final uri = Uri.parse('$_baseUrl/chat');

    final response = await http
        .post(
          uri,
          headers: {
            'Authorization': 'Bearer $idToken',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(request.toJson()),
        )
        .timeout(_timeout);

    if (response.statusCode == 402) {
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      throw WalletEmptyException((body['balanceMinor'] as num?)?.toInt() ?? 0);
    }

    if (response.statusCode != 200) {
      throw Exception('Worker /chat error ${response.statusCode}: ${response.body}');
    }

    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return WorkerChatResponse(
      geminiResponse: body['result'] as Map<String, dynamic>,
      newBalanceMinor: (body['newBalanceMinor'] as num).toInt(),
    );
  }

  Future<String> _getIdToken() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw Exception('WalletWorkerClient: user not signed in');
    final token = await user.getIdToken();
    if (token == null) throw Exception('WalletWorkerClient: could not get ID token');
    return token;
  }
}
