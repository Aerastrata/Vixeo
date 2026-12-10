import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Holds a tab's keyboard focus while it has nothing to select — loading,
/// empty, or an error.
///
/// The shell hands focus to a tab's `contentFocus` when you arrow right out of
/// the nav rail. A tab whose empty state didn't attach that node left focus on
/// nothing at all, so Left (and every other key) went nowhere and the only way
/// out was to hunt for Back. This takes the node, and any direction that leads
/// off the page (Left, Up) or Select goes back to the menu.
class TabFocusShell extends StatefulWidget {
  const TabFocusShell({
    super.key,
    required this.child,
    this.contentFocus,
    this.openNavRail,
  });

  final Widget child;
  final FocusNode? contentFocus;
  final VoidCallback? openNavRail;

  @override
  State<TabFocusShell> createState() => _TabFocusShellState();
}

class _TabFocusShellState extends State<TabFocusShell> {
  final FocusNode _own = FocusNode(debugLabel: 'TabFocusShell');
  FocusNode get _focus => widget.contentFocus ?? _own;

  @override
  void dispose() {
    _own.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter) {
      widget.openNavRail?.call();
      return KeyEventResult.handled;
    }
    // Right/Down have nowhere to go; swallow them so focus can't wander off.
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowDown) {
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _focus,
    autofocus: true,
    onKeyEvent: _onKey,
    child: widget.child,
  );
}
