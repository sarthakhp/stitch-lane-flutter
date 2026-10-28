import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/backend/models/customer.dart';
import 'package:stitch_lane_app/domain/state/main_shell_state.dart';

void main() {
  final priya = Customer(id: 'c1', name: 'Priya Shah', created: DateTime(2026));
  final meena = Customer(id: 'c2', name: 'Meena Patel', created: DateTime(2026));

  test('asking from a customer page opens the AI tab on that customer', () {
    final shell = MainShellState();
    shell.switchToAiTab(startVoice: true, focus: priya);
    expect(shell.selectedIndex, 3);
    expect(shell.aiFocus, priya);
    expect(shell.consumeAiVoice(), isTrue);
  });

  test('plain tab switches keep the focus until it is cleared or replaced', () {
    final shell = MainShellState()..switchToAiTab(focus: priya);
    shell.switchToTab(0);
    shell.switchToAiTab(startVoice: true);
    expect(shell.aiFocus, priya);

    shell.switchToAiTab(focus: meena);
    expect(shell.aiFocus, meena);

    var notified = 0;
    shell.addListener(() => notified++);
    shell.clearAiFocus();
    expect(shell.aiFocus, isNull);
    expect(notified, 1);
    shell.clearAiFocus(); // already clear: no extra rebuild
    expect(notified, 1);
  });
}
