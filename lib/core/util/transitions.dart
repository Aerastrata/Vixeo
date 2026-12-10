import 'package:animations/animations.dart';
import 'package:flutter/material.dart';

import '../motion.dart';

/// Route builders backed by the official `animations` package — the Flutter
/// team's implementation of the Material motion patterns. These are tested,
/// spec-correct transitions we drop in wholesale rather than hand-rolling
/// `PageRouteBuilder` tweens by feel.

/// Navigating *into* content (opening a show/movie detail). Material "shared
/// axis (scaled)": the incoming page fades up with a subtle zoom while the
/// outgoing one recedes — the standard "drilling deeper" motion.
Route<T> vixeoSharedAxisRoute<T>(
  Widget page, {
  SharedAxisTransitionType type = SharedAxisTransitionType.scaled,
}) {
  return PageRouteBuilder<T>(
    transitionDuration: VixeoMotion.base,
    reverseTransitionDuration: VixeoMotion.base,
    pageBuilder: (context, animation, secondaryAnimation) => page,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      return _sharedAxis(animation, secondaryAnimation, type, child);
    },
  );
}

Widget _sharedAxis(
  Animation<double> animation,
  Animation<double> secondaryAnimation,
  SharedAxisTransitionType type,
  Widget child,
) {
  return SharedAxisTransition(
    animation: animation,
    secondaryAnimation: secondaryAnimation,
    transitionType: type,
    fillColor: Colors.transparent,
    child: SnapshotDuringTransition(
      animation: animation,
      secondaryAnimation: secondaryAnimation,
      child: child,
    ),
  );
}

/// Paints a page as one cached image while its route transition runs.
///
/// A scaled transition changes the transform every frame, which defeats the
/// raster cache, so without this both pages — the one leaving and the one
/// arriving — were re-rendered from their display lists every frame: on the
/// TV that measured 80-140ms a frame for the whole 300ms push, about four
/// frames, against ~28ms for either page at rest. Scaling and fading one
/// texture is nearly free. This is what Flutter's own Zoom transition does.
///
/// The arriving page is frozen at its first frame for the length of the push.
/// Measured, that costs nothing visible: 300ms is too soon for any of the
/// page's art to have arrived, so the live page would show the same empty
/// poster slot and bare canvas — and the art then fades in once the page is
/// live, exactly as before. Snapshotting only the leaving page still left
/// three ~100ms frames. A page that is leaving (covered, or popped) is static
/// either way.
class SnapshotDuringTransition extends StatefulWidget {
  const SnapshotDuringTransition({
    super.key,
    required this.animation,
    required this.secondaryAnimation,
    required this.child,
    this.snapshotEnter = true,
  });

  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final bool snapshotEnter;
  final Widget child;

  @override
  State<SnapshotDuringTransition> createState() =>
      _SnapshotDuringTransitionState();
}

class _SnapshotDuringTransitionState extends State<SnapshotDuringTransition> {
  final SnapshotController _controller = SnapshotController();

  @override
  void initState() {
    super.initState();
    widget.animation.addStatusListener(_sync);
    widget.secondaryAnimation.addStatusListener(_sync);
    _sync(AnimationStatus.dismissed);
  }

  @override
  void didUpdateWidget(SnapshotDuringTransition old) {
    super.didUpdateWidget(old);
    if (old.animation != widget.animation) {
      old.animation.removeStatusListener(_sync);
      widget.animation.addStatusListener(_sync);
    }
    if (old.secondaryAnimation != widget.secondaryAnimation) {
      old.secondaryAnimation.removeStatusListener(_sync);
      widget.secondaryAnimation.addStatusListener(_sync);
    }
    _sync(AnimationStatus.dismissed);
  }

  void _sync(AnimationStatus _) {
    final primary = widget.animation.status;
    final secondary = widget.secondaryAnimation.status;
    _controller.allowSnapshotting =
        (primary == AnimationStatus.forward && widget.snapshotEnter) ||
        primary == AnimationStatus.reverse ||
        secondary.isAnimating;
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_sync);
    widget.secondaryAnimation.removeStatusListener(_sync);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Permissive: a page holding a platform view (the player's video) just
    // renders live instead of throwing.
    return SnapshotWidget(
      controller: _controller,
      mode: SnapshotMode.permissive,
      child: widget.child,
    );
  }
}

/// Entering an unrelated fullscreen surface (the player). Material "fade
/// through": the old screen fades out as the new one fades and scales gently
/// in — no directional slide, which suits jumping straight to video.
Route<T> vixeoFadeThroughRoute<T>(Widget page) {
  return PageRouteBuilder<T>(
    transitionDuration: VixeoMotion.base,
    reverseTransitionDuration: VixeoMotion.base,
    pageBuilder: (context, animation, secondaryAnimation) => page,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      return FadeThroughTransition(
        animation: animation,
        secondaryAnimation: secondaryAnimation,
        fillColor: Colors.transparent,
        child: child,
      );
    },
  );
}

/// A pure opacity cross-fade — no scale, no slide. Used for the player so that
/// entering/leaving playback never zooms the page underneath (the "shift" a
/// fade-*through* introduces on the way back out).
///
/// [reverseDuration] can kill the fade on the way *out*. The player uses that:
/// its video is an Android platform view, which ignores opacity, so a reverse
/// cross-dissolve holds the picture at full strength while the black around it
/// fades — flashing the page underneath through the letterbox bars. With no
/// reverse fade there are no part-way frames for it to show through.
Route<T> vixeoFadeRoute<T>(
  Widget page, {
  Duration? reverseDuration,
  RouteSettings? settings,
}) {
  return PageRouteBuilder<T>(
    settings: settings,
    transitionDuration: VixeoMotion.base,
    reverseTransitionDuration: reverseDuration ?? VixeoMotion.base,
    pageBuilder: (context, animation, secondaryAnimation) => page,
    transitionsBuilder: (context, animation, secondaryAnimation, child) =>
        FadeTransition(opacity: animation, child: child),
  );
}
