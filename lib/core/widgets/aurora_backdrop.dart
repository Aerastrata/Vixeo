import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// The ambient backdrop used behind the auth / empty screens: the deep canvas
/// with two soft aurora glows bleeding in from the corners. Cheap (no blur),
/// purely decorative, and the same on every entry screen for brand cohesion.
class AuroraBackdrop extends StatelessWidget {
  const AuroraBackdrop({super.key, this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: VixeoColors.canvas),
        // Two soft lights on the blue-black ground, in the brand's own cyan.
        Positioned(
          left: -180,
          top: -180,
          child: _Glow(
            color: VixeoColors.auroraStart.withValues(alpha: 0.28),
            size: 560,
          ),
        ),
        Positioned(
          right: -200,
          bottom: -200,
          child: _Glow(
            color: VixeoColors.auroraEnd.withValues(alpha: 0.16),
            size: 600,
          ),
        ),
        ?child,
      ],
    );
  }
}

class _Glow extends StatelessWidget {
  const _Glow({required this.color, this.size = 520});
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(colors: [color, color.withValues(alpha: 0)]),
      ),
    );
  }
}
