import 'package:flutter/material.dart';
import '../../domain/services/connectivity/connectivity_service.dart';
import '../wallet_guard.dart';
import 'streaming_voice_input.dart';

class StreamingVoiceBottomSheet {
  static Future<VoiceInputResult?> show(
    BuildContext context, {
    // Default off: the typical voice-input consumer is an LLM (chat agent,
    // order creator) that handles raw STT fine. Only persisted human-readable
    // fields (order / measurement / customer description) should opt in by
    // passing `enableFormatting: true`.
    bool enableFormatting = false,
    String? formattingModelName,
    String? formattingPromptOverride,
  }) async {
    // Pre-flight: every voice flow needs the network up front — live STT
    // streams immediately, and batch STT records locally but can't transcribe
    // offline. Gating here, the single shared entry point, means the user
    // learns they're offline BEFORE recording a whole message rather than
    // after tapping Done.
    if (!WalletGuard.ensureFunds(context)) return null;

    // The sheet opens at once and the network probe runs alongside it, so the
    // tap never waits on a DNS lookup. If we turn out to be offline the sheet
    // closes itself and says why.
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    var sheetOpen = true;
    ConnectivityService.instance.hasInternet().then((online) {
      if (online || !sheetOpen) return;
      navigator.pop();
      messenger.showSnackBar(
        const SnackBar(content: Text(ConnectivityService.offlineMessage)),
      );
    });

    return showModalBottomSheet<VoiceInputResult?>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => StreamingVoiceInput(
        enableFormatting: enableFormatting,
        formattingModelName: formattingModelName,
        formattingPromptOverride: formattingPromptOverride,
        onDone: (result) => Navigator.of(sheetContext).pop(result),
        onCancel: () => Navigator.of(sheetContext).pop(null),
      ),
    ).whenComplete(() => sheetOpen = false);
  }
}
