import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../domain/services/debug_report_service.dart';
import '../../../domain/services/dev_access_service.dart';
import '../../../domain/state/auth_controller.dart';
import '../../../domain/state/sync_state.dart';

/// Floating "send debug report" button drawn over every screen, shown only
/// on tester devices listed in Firestore (`app_config/dev_devices`, see
/// [DevAccessService]). Regular users never see it; the child is returned
/// untouched for them.
class DebugReportOverlay extends StatelessWidget {
  const DebugReportOverlay({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: DevAccessService.allowed,
      builder: (context, allowed, _) {
        if (!allowed) return child;
        return Stack(children: [child, const _DraggableDebugButton()]);
      },
    );
  }
}

class _DraggableDebugButton extends StatefulWidget {
  const _DraggableDebugButton();

  @override
  State<_DraggableDebugButton> createState() => _DraggableDebugButtonState();
}

class _DraggableDebugButtonState extends State<_DraggableDebugButton> {
  static const _size = 44.0;
  Offset? _pos;
  bool _busy = false;

  Future<void> _send() async {
    if (_busy) return;
    setState(() => _busy = true);
    final auth = context.read<AuthController>();
    final sync = context.read<SyncState>();
    await DebugReportService.share(extra: {
      'authStatus': auth.status.name,
      'appUid': auth.uid ?? 'none',
      'syncRole': sync.role.name,
    });
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final screen = media.size;
    final pos = _pos ?? Offset(screen.width - _size - 12, screen.height * 0.6);
    final scheme = Theme.of(context).colorScheme;

    return Positioned(
      left: pos.dx,
      top: pos.dy,
      child: GestureDetector(
        // Read the latest _pos, not the build-time `pos`: several pan events
        // can arrive per frame, and adding each delta to the stale value
        // drops movement, so the button lags behind the finger.
        onPanUpdate: (d) => setState(() {
          final next = (_pos ?? pos) + d.delta;
          _pos = Offset(
            next.dx.clamp(0, screen.width - _size),
            next.dy.clamp(media.padding.top, screen.height - _size - media.padding.bottom),
          );
        }),
        child: Material(
          color: scheme.errorContainer.withValues(alpha: 0.9),
          shape: const CircleBorder(),
          elevation: 4,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: _send,
            child: SizedBox.square(
              dimension: _size,
              child: _busy
                  ? Padding(
                      padding: const EdgeInsets.all(12),
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: scheme.onErrorContainer,
                      ),
                    )
                  : Icon(Icons.bug_report_outlined,
                      color: scheme.onErrorContainer,
                      semanticLabel: 'Send debug report'),
            ),
          ),
        ),
      ),
    );
  }
}
