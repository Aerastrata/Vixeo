import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

export 'package:flutter_animate/flutter_animate.dart';

/// Shared motion tokens so timing and easing feel consistent across Vixeo,
/// instead of every widget hand-picking its own duration/curve.
///
/// Rather than numbers picked by feel, these map onto Material 3's published
/// motion spec, which ships *inside* Flutter as the [Durations] and [Easing]
/// token sets. They're researched, standard values — the point being we don't
/// have to tune them by eye. Built on flutter_animate for entrance choreography.
class VixeoMotion {
  const VixeoMotion._();

  /// Quick tactile response (press-down, small state flips). M3 short3.
  static const Duration fast = Durations.short3; // 150ms

  /// D-pad selection stepping — moving the highlight card→card. Short and
  /// snappy so rapid presses stay crisp instead of piling up. M3 short4.
  static const Duration step = Durations.short4; // 200ms

  /// Vertical row→row travel: a larger positional move, so a touch longer so
  /// it reads as a glide rather than a jump. M3 medium1.
  static const Duration rowStep = Durations.medium1; // 250ms

  /// The default for in-screen position/opacity moves. M3 medium2.
  static const Duration base = Durations.medium2; // 300ms

  /// Longer, for entrances and larger moves. M3 medium4.
  static const Duration slow = Durations.medium4; // 400ms

  /// M3 "standard" easing — an element moving between two on-screen states.
  /// Ease-in-*out*, so it has a slow start. Fine for one-off moves; NOT for
  /// D-pad stepping (see [glide]).
  static const Curve standard = Easing.standard;

  /// D-pad stepping curve — a pure decelerate (fast-in, ease-out, no overshoot).
  /// This is the Android-TV feel: a keypress moves the row at full speed
  /// immediately and glides to rest. Crucially, when you press again mid-glide
  /// the new move *also* starts at full speed, so held/rapid presses read as one
  /// continuous flowing scroll instead of the pulsing stutter an ease-in-out
  /// curve gives (every step there restarts with a visible slow-in).
  static const Curve glide = Curves.easeOutCubic;

  /// M3 "emphasized decelerate" — for things arriving/settling into place
  /// (scroll landing, panels opening). Strong, graceful deceleration.
  static const Curve emphasized = Easing.emphasizedDecelerate;

  /// M3 "emphasized" — the full ease-in-out. Used for the vertical row step,
  /// where the row being left behind fades out as it goes: the slow start
  /// holds it nearly still for the first ~100ms, so the fade finishes while
  /// it has barely moved and it never reads as a row sliding across the
  /// banner. Prime's row step measures this exact shape — ~8% of the distance
  /// in the first 100ms, then the bulk, then a long tail. Not for horizontal
  /// card stepping, where [glide]'s instant start is what keeps held presses
  /// flowing (see its note).
  static const Curve emphasizedInOut = Curves.easeInOutCubicEmphasized;

  /// Springy overshoot, reserved for genuine one-off "pop" moments (choosing a
  /// profile, a button release) — *not* per-step navigation.
  static const Curve pop = Curves.easeOutBack;

  /// Scale a pressable settles to while held down.
  static const double pressScale = 0.96;

  /// Scale a selected tile grows to. Modest, so the lift reads as elegant while
  /// the card is also translating into the selector slot.
  static const double selectedScale = 1.045;

  /// Scale a hovered/selected profile tile grows to (a bolder, standalone pop).
  static const double hoverScale = 1.06;
}

/// Rise-and-fade entrance choreography, applied via flutter_animate. Use on
/// grid/list items to have them settle in rather than pop, optionally staggered
/// by [index].
extension VixeoEntrance on Widget {
  Widget vixeoEnter({int index = 0, Duration? delay}) {
    final wait = delay ?? Duration(milliseconds: 45 * index);
    return animate(delay: wait)
        .fadeIn(duration: 360.ms, curve: Curves.easeOut)
        .moveY(
          begin: 14,
          end: 0,
          duration: 420.ms,
          curve: VixeoMotion.emphasized,
        );
  }
}

/// Wraps a tappable child so it dips slightly while pressed, giving keyboard/
/// mouse interactions a physical feel. Pairs with any existing hover/selection
/// scaling on the child.
class Pressable extends StatefulWidget {
  const Pressable({
    super.key,
    required this.child,
    this.onTap,
    this.scale = VixeoMotion.pressScale,
  });

  final Widget child;
  final VoidCallback? onTap;
  final double scale;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;

  void _set(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: widget.onTap,
      onTapDown: (_) => _set(true),
      onTapUp: (_) => _set(false),
      onTapCancel: () => _set(false),
      child: AnimatedScale(
        scale: _down ? widget.scale : 1.0,
        duration: VixeoMotion.fast,
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}
