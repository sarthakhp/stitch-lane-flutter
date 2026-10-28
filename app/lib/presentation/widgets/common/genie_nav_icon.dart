import 'package:flutter/material.dart';

/// The Assistant tab's sparkle. Unselected it is a plain outline like the other
/// tabs; selected it is filled with the app's primary-to-tertiary gradient (the
/// same one as the mic button) instead of the flat colour a selected nav icon
/// would get, which reads as white on the indicator.
class GenieNavIcon extends StatelessWidget {
  const GenieNavIcon({super.key, required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    if (!selected) return const Icon(Icons.auto_awesome_outlined);
    final scheme = Theme.of(context).colorScheme;
    return ShaderMask(
      blendMode: BlendMode.srcIn,
      shaderCallback: (bounds) => LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [scheme.primary, scheme.tertiary],
      ).createShader(bounds),
      child: const Icon(Icons.auto_awesome),
    );
  }
}
