import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// A small mic that sits above every tab so she can talk to the assistant
/// without first finding it. Tap opens the assistant already listening.
/// She can drag it out of the way; it remembers where she left it for the
/// session and never covers the keyboard.
class FloatingMicButton extends StatefulWidget {
  final VoidCallback onPressed;

  /// Space the shell keeps for its own chrome at the bottom (the navigation
  /// bar) and at the left (the tablet rail), so the button starts clear of it.
  final EdgeInsets reserved;

  const FloatingMicButton({
    super.key,
    required this.onPressed,
    this.reserved = EdgeInsets.zero,
  });

  @override
  State<FloatingMicButton> createState() => _FloatingMicButtonState();
}

class _FloatingMicButtonState extends State<FloatingMicButton> {
  static const _size = 52.0;
  static const _margin = 12.0;

  /// Distance from the right and bottom edges of the free area.
  Offset? _fromBottomRight;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // Hide while typing so it never sits on the keyboard or the text field.
    if (media.viewInsets.bottom > 0) return const SizedBox.shrink();

    return LayoutBuilder(builder: (context, box) {
      final freeWidth = box.maxWidth - widget.reserved.left;
      final freeHeight = box.maxHeight - widget.reserved.bottom;
      final pos = _clamp(
          _fromBottomRight ?? const Offset(_margin, _margin + 64), freeWidth, freeHeight);

      return Stack(children: [
        Positioned(
          right: pos.dx,
          bottom: widget.reserved.bottom + pos.dy,
          child: GestureDetector(
            onPanUpdate: (d) => setState(() {
              final current = _clamp(
                  _fromBottomRight ?? const Offset(_margin, _margin + 64),
                  freeWidth,
                  freeHeight);
              _fromBottomRight = _clamp(
                  Offset(current.dx - d.delta.dx, current.dy - d.delta.dy),
                  freeWidth,
                  freeHeight);
            }),
            child: Semantics(
              button: true,
              label: 'Talk to the assistant',
              child: Material(
                color: Theme.of(context).colorScheme.primary,
                elevation: 6,
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () {
                    HapticFeedback.mediumImpact();
                    widget.onPressed();
                  },
                  child: SizedBox(
                    width: _size,
                    height: _size,
                    child: Icon(Icons.mic,
                        color: Theme.of(context).colorScheme.onPrimary),
                  ),
                ),
              ),
            ),
          ),
        ),
      ]);
    });
  }

  Offset _clamp(Offset o, double width, double height) => Offset(
        o.dx.clamp(_margin, (width - _size - _margin).clamp(_margin, double.infinity)),
        o.dy.clamp(_margin, (height - _size - _margin).clamp(_margin, double.infinity)),
      );
}
