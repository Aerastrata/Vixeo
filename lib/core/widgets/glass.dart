import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../motion.dart';
import '../theme/app_theme.dart';
import 'vixeo_keyboard.dart';

/// Vixeo's loading spinner: a single aurora arc rotating at a constant rate.
///
/// Material's [CircularProgressIndicator] runs two animations at once (a
/// rotation *and* an arc sweep), which visibly stutters when the UI thread is
/// busy on first load. This is one linear rotation of a statically-painted arc
/// (the paint is cached, only a transform matrix changes per frame), so it
/// stays smooth even while the page is still doing work behind it.
class VixeoLoader extends StatefulWidget {
  const VixeoLoader({super.key, this.size = 46, this.strokeWidth});

  final double size;
  final double? strokeWidth;

  @override
  State<VixeoLoader> createState() => _VixeoLoaderState();
}

class _VixeoLoaderState extends State<VixeoLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1000),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: RotationTransition(
        turns: _c,
        child: CustomPaint(
          painter: _LoaderArcPainter(
            strokeWidth: widget.strokeWidth ?? widget.size * 0.085,
          ),
        ),
      ),
    );
  }
}

class _LoaderArcPainter extends CustomPainter {
  _LoaderArcPainter({required this.strokeWidth});
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    // A ~270° arc that tapers from transparent to full aurora, so the leading
    // head reads bright and the tail dissolves — the classic smooth "comet".
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..shader = SweepGradient(
        colors: [
          VixeoColors.auroraStart.withValues(alpha: 0.0),
          VixeoColors.auroraMid,
          VixeoColors.auroraEnd,
        ],
        stops: const [0.0, 0.75, 1.0],
      ).createShader(rect);
    final radius = (size.shortestSide - strokeWidth) / 2;
    canvas.drawArc(
      Rect.fromCircle(center: size.center(Offset.zero), radius: radius),
      -1.57, // start at top
      4.9, // ~280°
      false,
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _LoaderArcPainter old) =>
      old.strokeWidth != strokeWidth;
}

/// A frosted-glass surface: a blurred backdrop under a translucent white fill
/// and a hairline border. The recurring Vixeo motif for panels, nav, and
/// floating info cards.
class GlassPanel extends StatelessWidget {
  const GlassPanel({
    super.key,
    required this.child,
    this.radius = VixeoSpace.panelRadius,
    this.blur = 24,
    this.padding = EdgeInsets.zero,
    this.strong = false,
    this.border = true,
  });

  final Widget child;
  final double radius;
  final double blur;
  final EdgeInsetsGeometry padding;

  /// Use the more opaque fill (for surfaces over bright artwork).
  final bool strong;
  final bool border;

  @override
  Widget build(BuildContext context) {
    final shape = BorderRadius.circular(radius);
    return ClipRRect(
      borderRadius: shape,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: strong ? VixeoSpace.glassFillStrong : VixeoSpace.glassFill,
            borderRadius: shape,
            border: border
                ? Border.all(color: VixeoSpace.glassBorder, width: 1)
                : null,
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Paints any text with the aurora gradient (wordmark, section accents).
class GradientText extends StatelessWidget {
  const GradientText(
    this.text, {
    super.key,
    this.style,
    this.gradient = VixeoColors.aurora,
  });

  final String text;
  final TextStyle? style;
  final Gradient gradient;

  @override
  Widget build(BuildContext context) {
    return ShaderMask(
      blendMode: BlendMode.srcIn,
      shaderCallback: (rect) => gradient.createShader(rect),
      child: Text(text, style: style),
    );
  }
}

/// The primary call-to-action: frosted glass at rest, the white slab under
/// the cursor (see [VixeoFocus]).
class AuroraButton extends StatefulWidget {
  const AuroraButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.expand = false,
    this.busy = false,
    this.focused = false,
    this.focusable = false,
    this.autofocus = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool expand;
  final bool busy;

  /// Keyboard-highlighted (driven externally for TV-style nav on the browsing
  /// screens that manage focus themselves).
  final bool focused;

  /// Opt into native focus so a D-pad/remote can land on the button via
  /// directional traversal and activate it with Select/Enter. Used on form and
  /// dialog screens that rely on Flutter's own focus traversal rather than a
  /// hand-rolled key handler.
  final bool focusable;
  final bool autofocus;

  @override
  State<AuroraButton> createState() => _AuroraButtonState();
}

class _AuroraButtonState extends State<AuroraButton> {
  bool _hot = false;
  bool _down = false;
  bool _focusHi = false;

  void _activate() {
    if (widget.onPressed != null && !widget.busy) widget.onPressed!();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null && !widget.busy;
    final highlighted = widget.focused || _focusHi;
    final hot = (_hot || highlighted) && enabled;
    Widget content = Semantics(
      button: true,
      label: widget.label,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: (_) => setState(() => _hot = true),
        onExit: (_) => setState(() => _hot = false),
        child: GestureDetector(
          onTap: enabled ? widget.onPressed : null,
          onTapDown: enabled ? (_) => setState(() => _down = true) : null,
          onTapUp: enabled ? (_) => setState(() => _down = false) : null,
          onTapCancel: enabled ? () => setState(() => _down = false) : null,
          child: AnimatedScale(
            scale: _down && enabled ? VixeoMotion.pressScale : 1.0,
            duration: VixeoMotion.fast,
            curve: Curves.easeOut,
            child: AnimatedContainer(
              duration: VixeoMotion.base,
              curve: VixeoMotion.emphasized,
              padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 15),
              width: widget.expand ? double.infinity : null,
              decoration: BoxDecoration(
                color: VixeoFocus.plate(hot ? 1 : 0),
                borderRadius: BorderRadius.circular(VixeoSpace.buttonRadius),
                // Constant 2px, transparent until highlighted. A border that
                // only *exists* on focus grows the button by 4px in each axis
                // — BoxDecoration adds the border to the container's own size
                // — which nudged everything beside it every time the cursor
                // landed here.
                border: Border.all(
                  color: hot ? VixeoColors.focusFill : VixeoSpace.buttonEdge,
                  width: 2,
                ),
                boxShadow: VixeoFocus.lift(hot ? 1 : 0),
              ),
              child: Opacity(
                opacity: enabled ? 1 : 0.5,
                child: Row(
                  mainAxisSize: widget.expand
                      ? MainAxisSize.max
                      : MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (widget.busy)
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: VixeoFocus.ink(hot ? 1 : 0),
                        ),
                      )
                    else if (widget.icon != null)
                      Icon(
                        widget.icon,
                        color: VixeoFocus.ink(hot ? 1 : 0),
                        size: 20,
                      ),
                    if ((widget.icon != null || widget.busy))
                      const SizedBox(width: 10),
                    Text(
                      widget.label,
                      style: TextStyle(
                        color: VixeoFocus.ink(hot ? 1 : 0),
                        fontWeight: FontWeight.w700,
                        fontSize: 19,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );

    if (widget.focusable) {
      content = FocusableActionDetector(
        autofocus: widget.autofocus,
        enabled: enabled,
        onShowFocusHighlight: (v) => setState(() => _focusHi = v),
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _activate();
              return null;
            },
          ),
        },
        child: content,
      );
    }
    return content;
  }
}

/// A secondary action: a glass pill with an icon + label that brightens on
/// hover/focus.
class GhostButton extends StatefulWidget {
  const GhostButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.expand = false,
    this.focused = false,
    this.focusable = false,
    this.autofocus = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool expand;

  /// Keyboard-highlighted (driven externally for TV-style nav).
  final bool focused;

  /// Opt into native focus for D-pad/remote traversal on form/dialog screens.
  final bool focusable;
  final bool autofocus;

  @override
  State<GhostButton> createState() => _GhostButtonState();
}

class _GhostButtonState extends State<GhostButton> {
  bool _hot = false;
  bool _down = false;
  bool _focusHi = false;

  @override
  Widget build(BuildContext context) {
    final highlighted = widget.focused || _focusHi;
    final hot = _hot || highlighted;
    Widget content = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hot = true),
      onExit: (_) => setState(() => _hot = false),
      child: GestureDetector(
        onTap: widget.onPressed,
        onTapDown: (_) => setState(() => _down = true),
        onTapUp: (_) => setState(() => _down = false),
        onTapCancel: () => setState(() => _down = false),
        child: AnimatedScale(
          scale: _down ? VixeoMotion.pressScale : 1.0,
          duration: VixeoMotion.fast,
          curve: Curves.easeOut,
          child: AnimatedContainer(
            duration: VixeoMotion.base,
            curve: VixeoMotion.emphasized,
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 15),
            width: widget.expand ? double.infinity : null,
            decoration: BoxDecoration(
              color: hot ? VixeoColors.focusFill : VixeoSpace.glassFill,
              borderRadius: BorderRadius.circular(VixeoSpace.buttonRadius),
              boxShadow: VixeoFocus.lift(hot ? 1 : 0),
              border: Border.all(
                color: hot ? VixeoColors.focusFill : VixeoSpace.buttonEdge,
                // Constant width; only the colour moves (see AuroraButton).
                width: 2,
              ),
            ),
            child: Row(
              mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (widget.icon != null) ...[
                  Icon(
                    widget.icon,
                    color: VixeoFocus.ink(hot ? 1 : 0),
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                ],
                Text(
                  widget.label,
                  style: TextStyle(
                    color: VixeoFocus.ink(hot ? 1 : 0),
                    fontWeight: FontWeight.w600,
                    fontSize: 19,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (widget.focusable) {
      content = FocusableActionDetector(
        autofocus: widget.autofocus,
        onShowFocusHighlight: (v) => setState(() => _focusHi = v),
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onPressed?.call();
              return null;
            },
          ),
        },
        child: content,
      );
    }
    return content;
  }
}

/// A [TextField] that cooperates with D-pad/remote focus: Up/Down move focus to
/// the next focusable (field or button) instead of being swallowed as no-op
/// cursor moves on a single-line field. Left/Right still move the caret. Use on
/// TV/remote form and dialog screens.
class TvTextField extends StatefulWidget {
  const TvTextField({
    super.key,
    required this.controller,
    this.decoration,
    this.obscureText = false,
    this.autofocus = false,
    this.textInputAction,
    this.onSubmitted,
    this.onChanged,
    this.style,
    this.textAlign = TextAlign.start,
    this.textCapitalization = TextCapitalization.none,
    this.keyboardType,
    this.maxLength,
    this.inputFormatters,
  });

  final TextEditingController controller;
  final InputDecoration? decoration;
  final bool obscureText;
  final bool autofocus;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;
  final TextStyle? style;
  final TextAlign textAlign;
  final TextCapitalization textCapitalization;
  final TextInputType? keyboardType;
  final int? maxLength;
  final List<TextInputFormatter>? inputFormatters;

  @override
  State<TvTextField> createState() => _TvTextFieldState();
}

class _TvTextFieldState extends State<TvTextField> {
  late final FocusNode _node = FocusNode()..onKeyEvent = _onKey;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    // Up/Down move focus to the next field/button.
    if (key == LogicalKeyboardKey.arrowDown) {
      node.focusInDirection(TraversalDirection.down);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      node.focusInDirection(TraversalDirection.up);
      return KeyEventResult.handled;
    }
    // Select/Enter opens Vixeo's own on-screen keyboard.
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.gameButtonA) {
      _openKeyboard();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Open the themed D-pad keyboard instead of the Google/leanback IME. The
  /// field itself stays a read-only display; all editing happens in the
  /// overlay, which shows the text so it can't be hidden behind the keyboard.
  void _openKeyboard() {
    final dec = widget.decoration;
    showVixeoKeyboard(
      context,
      controller: widget.controller,
      obscure: widget.obscureText,
      numeric:
          widget.keyboardType == TextInputType.number ||
          widget.keyboardType == TextInputType.phone,
      label: dec?.labelText ?? dec?.hintText,
      onChanged: widget.onChanged,
      onSubmitted: widget.onSubmitted,
      maxLength: widget.maxLength,
      formatters: widget.inputFormatters,
    );
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // A pure display: never editable in place (so the system keyboard can never
    // appear); tapping or pressing Select opens [showVixeoKeyboard].
    return TextField(
      controller: widget.controller,
      focusNode: _node,
      autofocus: widget.autofocus,
      readOnly: true,
      showCursor: false,
      obscureText: widget.obscureText,
      onTap: _openKeyboard,
      textAlign: widget.textAlign,
      style: widget.style ?? const TextStyle(color: VixeoColors.textPrimary),
      decoration: widget.decoration,
    );
  }
}
