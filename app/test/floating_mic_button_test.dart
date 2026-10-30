import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/presentation/widgets/common/floating_mic_button.dart';

Widget _host(VoidCallback onPressed, {double keyboard = 0}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(viewInsets: EdgeInsets.only(bottom: keyboard)),
        // Outside any Scaffold, as in the shell, which would otherwise strip
        // the keyboard inset before the button sees it.
        child: Stack(children: [
          Positioned.fill(
            child: FloatingMicButton(
              onPressed: onPressed,
              reserved: const EdgeInsets.only(bottom: 80),
            ),
          ),
        ]),
      ),
    );

void main() {
  testWidgets('tapping it calls back', (tester) async {
    var taps = 0;
    await tester.pumpWidget(_host(() => taps++));
    await tester.tap(find.byIcon(Icons.mic));
    expect(taps, 1);
  });

  testWidgets('it can be dragged and still works', (tester) async {
    var taps = 0;
    await tester.pumpWidget(_host(() => taps++));
    final before = tester.getCenter(find.byIcon(Icons.mic));
    await tester.drag(find.byIcon(Icons.mic), const Offset(-120, -150));
    await tester.pump();
    final after = tester.getCenter(find.byIcon(Icons.mic));
    expect(after.dx, lessThan(before.dx));
    expect(after.dy, lessThan(before.dy));
    await tester.tap(find.byIcon(Icons.mic));
    expect(taps, 1);
  });

  testWidgets('it stays inside the screen however far it is dragged',
      (tester) async {
    await tester.pumpWidget(_host(() {}));
    await tester.drag(find.byIcon(Icons.mic), const Offset(-5000, -5000));
    await tester.pump();
    final c = tester.getCenter(find.byIcon(Icons.mic));
    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    expect(c.dx, inInclusiveRange(0, size.width));
    expect(c.dy, inInclusiveRange(0, size.height));
  });

  testWidgets('it hides while the keyboard is open', (tester) async {
    await tester.pumpWidget(_host(() {}, keyboard: 300));
    expect(find.byIcon(Icons.mic), findsNothing);
  });
}
