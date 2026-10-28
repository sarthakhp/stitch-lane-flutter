import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/presentation/widgets/common/genie_nav_icon.dart';

void main() {
  Widget host(bool selected) => MaterialApp(
        theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo)),
        home: Scaffold(body: Center(child: GenieNavIcon(selected: selected))),
      );

  testWidgets('selected: a filled sparkle painted with a gradient', (tester) async {
    await tester.pumpWidget(host(true));
    expect(find.byIcon(Icons.auto_awesome), findsOneWidget);
    final mask = tester.widget<ShaderMask>(find.byType(ShaderMask));
    expect(mask.blendMode, BlendMode.srcIn);
  });

  test('the gradient colours are vivid, not pastel (legible on light and dark)', () {
    for (final c in GenieNavIcon.gradientColors) {
      final hsv = HSVColor.fromColor(c);
      expect(hsv.saturation, greaterThan(0.55), reason: '$c');
      expect(hsv.value, greaterThan(0.6), reason: '$c');
    }
    expect(GenieNavIcon.gradientColors.toSet().length, 3);
  });

  testWidgets('unselected: the plain outline, no gradient', (tester) async {
    await tester.pumpWidget(host(false));
    expect(find.byIcon(Icons.auto_awesome_outlined), findsOneWidget);
    expect(find.byType(ShaderMask), findsNothing);
  });
}
