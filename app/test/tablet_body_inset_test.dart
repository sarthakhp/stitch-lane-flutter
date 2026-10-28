import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/presentation/widgets/common/tablet_body_inset.dart';

/// A long scrolling screen like Developer, with a marker as its very last item.
Widget _screen() => Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          for (var i = 0; i < 40; i++) const SizedBox(height: 80, child: Text('card')),
          const SizedBox(key: Key('last'), height: 80, child: Text('last card')),
        ]),
      ),
    );

/// Tablet shell shape: a rail beside the content, system bar at the bottom.
Widget _tablet({required bool withInset}) => MaterialApp(
      home: Scaffold(
        body: Row(children: [
          const SizedBox(width: 80),
          Expanded(child: withInset ? TabletBodyInset(child: _screen()) : _screen()),
        ]),
      ),
    );

void _useTabletWithSystemBar(WidgetTester tester) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = const Size(1000, 800)
    ..padding = const FakeViewPadding(bottom: 48)
    ..viewPadding = const FakeViewPadding(bottom: 48);
  addTearDown(tester.view.reset);
}

void main() {
  testWidgets('without the inset the end of the screen stays under the system bar',
      (tester) async {
    _useTabletWithSystemBar(tester);
    await tester.pumpWidget(_tablet(withInset: false));
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -20000));
    await tester.pumpAndSettle();
    final bottom = tester.getBottomLeft(find.byKey(const Key('last'))).dy;
    expect(bottom, greaterThan(800 - 48), reason: 'the bug: hidden behind the bar');
  });

  testWidgets('with the inset the last card scrolls fully clear of the bar',
      (tester) async {
    _useTabletWithSystemBar(tester);
    await tester.pumpWidget(_tablet(withInset: true));
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -20000));
    await tester.pumpAndSettle();
    final bottom = tester.getBottomLeft(find.byKey(const Key('last'))).dy;
    expect(bottom, lessThanOrEqualTo(800 - 48));
  });
}
