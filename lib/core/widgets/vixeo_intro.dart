import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Vixeo's branded cold-start bumper — the animation that plays over a clean
/// canvas before the app is revealed (à la a streaming service's intro sting).
///
/// It runs in two beats: an **enter** (an aurora bloom + the wordmark scaling
/// up with an accent underline drawing in) and an **exit** (the whole overlay
/// scaling up and fading out to reveal the app beneath). The exit only fires
/// once [ready] is true *and* a minimum on-screen time has passed, so the app's
/// session restore can finish behind the bumper and the user never sees a
/// half-loaded frame or a spinner.
///
/// Crucially the animation is deliberately fade/scale based (not a spinning
/// ring): its opening beats run while the app defers its heavy startup work
/// (native player init, profile-list JSON), so it stays smooth — and even a
/// stray dropped frame reads as motion, not stutter.
class VixeoIntro extends StatefulWidget {
  const VixeoIntro({super.key, required this.ready, required this.onFinished});

  /// Whether the app is ready to show (auth resolved past `loading`). The bumper
  /// holds until this is true, then plays its exit.
  final bool ready;

  /// Called once the exit animation has fully played out; the parent then
  /// removes the overlay.
  final VoidCallback onFinished;

  @override
  State<VixeoIntro> createState() => _VixeoIntroState();
}

class _VixeoIntroState extends State<VixeoIntro> with TickerProviderStateMixin {
  late final AnimationController _enter = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );
  late final AnimationController _exit = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 650),
  );
  late final Animation<double> _enterT = CurvedAnimation(
    parent: _enter,
    curve: Curves.easeOutCubic,
  );
  late final Animation<double> _exitT = CurvedAnimation(
    parent: _exit,
    curve: Curves.easeInOutCubic,
  );

  /// Minimum time the bumper stays up, so a fast restore doesn't make it flash.
  bool _minMet = false;
  bool _exiting = false;
  Timer? _minTimer;

  @override
  void initState() {
    super.initState();
    _enter.forward();
    _enter.addStatusListener((s) {
      if (s == AnimationStatus.completed) _tryExit();
    });
    _minTimer = Timer(const Duration(milliseconds: 1500), () {
      _minMet = true;
      _tryExit();
    });
  }

  @override
  void didUpdateWidget(covariant VixeoIntro old) {
    super.didUpdateWidget(old);
    if (widget.ready && !old.ready) _tryExit();
  }

  /// Play the exit once the enter has finished, the minimum time has elapsed,
  /// and the app is ready — whichever lands last.
  void _tryExit() {
    if (_exiting || !_enter.isCompleted || !_minMet || !widget.ready) return;
    _exiting = true;
    _exit.forward().whenComplete(widget.onFinished);
  }

  @override
  void dispose() {
    _minTimer?.cancel();
    _enter.dispose();
    _exit.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The bumper renders in MaterialApp.builder, *above* the Navigator/Material,
    // so wrap it in a transparent Material to give text a clean default style
    // (otherwise Flutter's "missing style" debug underline shows under the mark).
    return Material(
      type: MaterialType.transparency,
      child: AnimatedBuilder(
        animation: Listenable.merge([_enter, _exit]),
        builder: (context, _) {
          final e = _enterT.value; // 0 → 1 enter progress
          final x = _exitT.value; // 0 → 1 exit progress
          // Content: fades in with the enter, fades with the exit.
          final appear = (e * (1 - x)).clamp(0.0, 1.0);
          // Scales up gently as it enters, then pushes toward the viewer on exit.
          final scale = (0.9 + 0.1 * e) * (1 + 0.14 * x);
          return Opacity(
            // The whole overlay (canvas included) fades out on exit, revealing the
            // app underneath.
            opacity: (1 - x).clamp(0.0, 1.0),
            child: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: VixeoColors.canvas),
                // Aurora bloom behind the wordmark, expanding as it enters.
                Center(
                  child: Transform.scale(
                    scale: 0.6 + 0.6 * e,
                    child: Opacity(
                      opacity: 0.5 * e,
                      child: Container(
                        width: 900,
                        height: 900,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: RadialGradient(
                            colors: [
                              VixeoColors.auroraMid.withValues(alpha: 0.55),
                              VixeoColors.auroraStart.withValues(alpha: 0.0),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                // Wordmark + accent underline.
                Center(
                  child: Opacity(
                    opacity: appear,
                    child: Transform.scale(
                      scale: scale,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Image(
                            image: AssetImage(
                              'assets/branding/vixeo_wordmark.png',
                            ),
                            width: 620,
                            filterQuality: FilterQuality.medium,
                            isAntiAlias: true,
                          ),
                          const SizedBox(height: 24),
                          // The underline draws outward from the centre as it enters.
                          Container(
                            width: 60 + 240 * e,
                            height: 5,
                            decoration: BoxDecoration(
                              gradient: VixeoColors.aurora,
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
