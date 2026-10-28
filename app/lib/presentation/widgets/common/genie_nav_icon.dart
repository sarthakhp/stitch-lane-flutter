import 'package:flutter/material.dart';

/// The Assistant tab's sparkle. Unselected it is a plain outline like the other
/// tabs; selected it is filled with a vivid blue-violet-pink gradient.
///
/// The colours are fixed on purpose: the theme's primary and tertiary are both
/// pale pastels in dark mode, which made the selected star read as white.
class GenieNavIcon extends StatelessWidget {
  const GenieNavIcon({super.key, required this.selected});

  final bool selected;

  static const gradientColors = [
    Color(0xFF3B82F6), // blue
    Color(0xFF8B5CF6), // violet
    Color(0xFFEC4899), // pink
  ];

  @override
  Widget build(BuildContext context) {
    if (!selected) return const Icon(Icons.auto_awesome_outlined);
    return ShaderMask(
      blendMode: BlendMode.srcIn,
      shaderCallback: (bounds) => const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: gradientColors,
      ).createShader(bounds),
      child: const Icon(Icons.auto_awesome),
    );
  }
}
