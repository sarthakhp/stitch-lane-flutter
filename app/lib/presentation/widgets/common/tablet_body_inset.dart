import 'package:flutter/material.dart';

/// Keeps the tablet shell's content clear of the system navigation bar.
///
/// On phones the shell's bottom [NavigationBar] absorbs that inset, so screens
/// inside never see it. With the side [NavigationRail] on tablets there is no
/// bottom bar, so without this the end of every scrolling screen sits under the
/// system bar and its last part can never be reached. [SafeArea] also removes
/// the inset from [MediaQuery] below it, so screens that already pad for it
/// (like the chat input) are not padded twice.
class TabletBodyInset extends StatelessWidget {
  const TabletBodyInset({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      left: false,
      top: false,
      right: false,
      child: child,
    );
  }
}
