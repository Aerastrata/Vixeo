import 'dart:ui' show lerpDouble;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../core/motion.dart';
import '../../core/theme/app_theme.dart';
import '../../core/util/pixels.dart';
import '../../core/widgets/media_card.dart';

// The pieces a title page is built from, shared by the library's
// [DetailScreen] and Discover's page for titles that aren't in the library
// yet. They lived privately inside `detail_screen.dart` until Discover needed
// to look the same; keeping one copy means a fix to the action bar, the tabs or
// the poster lands on both pages at once.

/// The page's one left axis — title, copy, tab bar and every row line up on it.
const double kDetailGutter = 148;

/// Timing for the title page's details <-> browse morph, shared by the
/// library and Discover pages so the two can't drift apart.
///
/// One linear clock, sliced into three overlapping phases that each ease on
/// their own: the copy fades, the layout travels, the rows arrive. It used to
/// be one eased value cut into back-to-back segments by a linear remap, which
/// read as steps: the eased value was already near top speed when the layout
/// segment began, so the layout went from standing still to full speed in a
/// single frame, and the rows were a third beat after that.
///
/// The overlap stays small where it matters. The copy's slot clips from the
/// bottom, so the copy has to be essentially gone before the slot starts
/// closing, or coming back from the rows wipes the block in top-down and the
/// Play button slides out half-clipped. At t=0.2 the copy is down to ~0.1
/// opacity and the layout has moved 0.2%. The copy's curve is symmetric
/// because the same mapping plays backwards on the way out of the rows, where
/// it is the copy *arriving*.
abstract final class DetailMorph {
  static const Duration duration = Duration(milliseconds: 460);
  static const Curve copy = Interval(0.0, 0.26, curve: Curves.easeInOut);
  static const Curve layout = Interval(
    0.14,
    0.86,
    curve: Curves.easeInOutCubic,
  );
  static const Curve rows = Interval(0.46, 1.0, curve: Curves.easeOutCubic);

  /// Alpha of the extra dim laid over the art while browsing.
  static const double dim = 0.32;
}

/// The poster's resting size on the page, and the air between it and the copy.
const double kDetailPosterWidth = 330;
const double kDetailPosterHeight = kDetailPosterWidth * 3 / 2;
const double kDetailPosterGap = 44;

/// The drop shadow every line of hero copy wears.
///
/// Two of them, deliberately: a tight, almost opaque core that hugs the glyph
/// and gives it an edge against whatever is immediately behind it, and a wide
/// soft one that darkens the patch of picture the line sits on. One blur alone
/// can do either job but not both — at 14px it was too diffuse to separate a
/// thin stroke from a bright highlight, which is how the Creator/Genres line
/// came to be unreadable the moment the scrim was pulled back.
///
/// This is the alternative to painting the picture back out with a heavier
/// wash, and it is what the big TV apps do.
const List<Shadow> kCopyShadow = [
  Shadow(color: Color(0xF205060B), blurRadius: 5),
  Shadow(color: Color(0xCC05060B), blurRadius: 22, offset: Offset(0, 3)),
];

/// The poster itself: rounded, and lifted off the backdrop by a shadow so it
/// reads as an object standing in front of the art rather than a hole cut in
/// it. Falls back to a plain plate with the film icon, which is what the rows
/// already do for a title with no artwork.
class DetailPosterCard extends StatelessWidget {
  const DetailPosterCard({
    super.key,
    required this.url,
    this.decodeWidth = kDetailPosterWidth,
    this.fallbackIcon = Icons.movie_outlined,
  });

  final String? url;

  /// The width it is laid out at, which is what the art is decoded to.
  final double decodeWidth;

  /// Shown on the empty plate when there is no art.
  final IconData fallbackIcon;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        boxShadow: const [
          BoxShadow(
            color: Color(0x99000000),
            blurRadius: 40,
            spreadRadius: 2,
            offset: Offset(0, 14),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: url == null
            ? ColoredBox(
                color: VixeoColors.surfaceHigh,
                child: Center(
                  child: Icon(
                    fallbackIcon,
                    color: VixeoColors.textMuted,
                    size: 56,
                  ),
                ),
              )
            : CachedNetworkImage(
                imageUrl: url!,
                fit: BoxFit.cover,
                fadeInDuration: VixeoMotion.base,
                memCacheWidth: (decodeWidth * effectivePixelRatio(context))
                    .round(),
                placeholder: (_, _) =>
                    const ColoredBox(color: VixeoColors.surfaceHigh),
                errorWidget: (_, _, _) =>
                    const ColoredBox(color: VixeoColors.surfaceHigh),
              ),
      ),
    );
  }
}

/// The Resume readout under the Play button: a season/episode tag, how much
/// time is left, and a thin progress bar showing how far into the title the
/// user got.
/// A season picker. The chosen season is bright glass with bold copy; the
/// cursor makes it the white slab.
class SeasonChip extends StatelessWidget {
  const SeasonChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.focused = false,
  });

  final String label;
  final bool selected;
  final bool focused;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          decoration: BoxDecoration(
            color: focused
                ? VixeoColors.focusFill
                : (selected
                      ? VixeoSpace.glassFillStrong
                      : VixeoSpace.glassFill),
            borderRadius: BorderRadius.circular(VixeoSpace.buttonRadius - 2),
            border: Border.all(
              color: focused ? VixeoColors.focusFill : VixeoSpace.buttonEdge,
              // Constant, so lighting the ring never resizes the chip and
              // shuffles the row along (see AuroraButton).
              width: 2,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: focused ? VixeoColors.onFocus : Colors.white,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
              fontSize: 16,
            ),
          ),
        ),
      ),
    );
  }
}

/// A segmented switcher (e.g. Episodes / Cast) that toggles which section
/// shows below it. Plain words, no chips: the chosen one is white with a short
/// white rule under it, the rest sit dimmed. With the d-pad on the bar
/// ([active]) the chosen one becomes the white slab.
class SectionTabs extends StatelessWidget {
  const SectionTabs({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelect,
    this.active = false,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelect;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 6,
      runSpacing: 12,
      // Left-aligned: the tab bar shares the page's content gutter with the
      // title, copy and rows rather than floating centred on its own axis.
      alignment: WrapAlignment.start,
      children: [
        for (var i = 0; i < labels.length; i++)
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: () => onSelect(i),
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(end: active && i == selected ? 1 : 0),
                duration: VixeoMotion.step,
                curve: VixeoMotion.glide,
                builder: (context, t, _) {
                  final chosen = i == selected;
                  return Container(
                    // Fixed padding and a fixed-height rule slot: neither the
                    // slab arriving nor the selection moving resizes a tab.
                    padding: const EdgeInsets.fromLTRB(28, 14, 28, 10),
                    decoration: BoxDecoration(
                      color: VixeoFocus.plate(t, rest: const Color(0x00FFFFFF)),
                      borderRadius: BorderRadius.circular(
                        VixeoSpace.buttonRadius,
                      ),
                      boxShadow: VixeoFocus.lift(t),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          labels[i],
                          style: TextStyle(
                            color: VixeoFocus.ink(
                              t,
                              rest: chosen
                                  ? Colors.white
                                  : VixeoColors.textSecondary,
                            ),
                            fontWeight: chosen
                                ? FontWeight.w700
                                : FontWeight.w600,
                            fontSize: 26,
                          ),
                        ),
                        const SizedBox(height: 6),
                        AnimatedContainer(
                          duration: VixeoMotion.step,
                          curve: VixeoMotion.glide,
                          height: 3,
                          width: chosen ? 28 : 0,
                          decoration: BoxDecoration(
                            color: Color.lerp(
                              Colors.white,
                              VixeoColors.onFocus,
                              t,
                            ),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
      ],
    );
  }
}

/// The hero's primary action: always expanded, always labelled, and — once the
/// title has been started — carrying its own progress bar rather than a strip
/// of text and a rule sitting underneath it. Its height is the same either way,
/// so the bar arriving never moves the button.
///
/// Under the cursor it is the white slab with dark copy, as every focused
/// control in the app is; with the cursor elsewhere it drops to frosted glass
/// with white copy.
class HeroPlayButton extends StatelessWidget {
  const HeroPlayButton({
    super.key,
    required this.label,
    this.icon = Icons.play_arrow_rounded,
    required this.progress,
    required this.focused,
    required this.onTap,
  });

  final String label;

  /// The glyph in front of the label: play on a library title, a plus or a
  /// clock on a Discover title that has to be requested first.
  final IconData icon;

  /// Watched fraction (0..1), or null when the title hasn't been started — the
  /// bar is then simply absent.
  final double? progress;
  final bool focused;
  final VoidCallback onTap;

  static const double _height = 76;

  @override
  Widget build(BuildContext context) {
    final bar = progress;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: TweenAnimationBuilder<double>(
          // One value drives the plate, its glow and the bar's own colours, so
          // they can't arrive at different times.
          tween: Tween<double>(end: focused ? 1 : 0),
          duration: VixeoMotion.step,
          curve: VixeoMotion.glide,
          builder: (context, t, _) {
            final ink = VixeoFocus.ink(t);
            return Container(
              height: _height,
              padding: const EdgeInsets.symmetric(horizontal: 34),
              decoration: BoxDecoration(
                color: VixeoFocus.plate(t),
                borderRadius: BorderRadius.circular(VixeoSpace.buttonRadius),
                boxShadow: VixeoFocus.lift(t),
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Padding(
                    // Lifts the copy off the bar so the pair reads as one block
                    // centred in the button, not as a label with a rule hanging
                    // under it.
                    padding: EdgeInsets.only(bottom: bar == null ? 0 : 14),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(icon, color: ink, size: 32),
                        const SizedBox(width: 12),
                        Text(
                          label,
                          style: TextStyle(
                            color: ink,
                            fontSize: 24,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (bar != null)
                    // Spans the copy, not the button, so it reads as a rule
                    // under the label rather than an edge of the plate.
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 15,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: SizedBox(
                          height: 5,
                          child: LinearProgressIndicator(
                            value: bar,
                            backgroundColor: Color.lerp(
                              Colors.white24,
                              const Color(0x33000000),
                              t,
                            ),
                            valueColor: AlwaysStoppedAnimation(
                              // Brand cyan on the glass, ink on the white slab.
                              Color.lerp(
                                VixeoColors.auroraEnd,
                                VixeoColors.onFocus,
                                t,
                              )!,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// A [ClipRect] that can be switched off, so a subtree may overflow its box
/// while nothing needs clipping. Used by the hero copy block, whose clip exists
/// only for the collapse into browse.
class Unclipped extends StatelessWidget {
  const Unclipped({super.key, required this.clip, required this.child});

  final bool clip;
  final Widget child;

  @override
  Widget build(BuildContext context) => clip ? ClipRect(child: child) : child;
}

/// Every action in the bar wears this button: one height, one radius, one way
/// of showing focus. [lit] runs 0..1 as the cursor arrives (the glass plate
/// turns white and the ink goes dark) and [open] runs 0..1 as the label is
/// revealed; the two usually move together, but a wheel's stops are open
/// without being lit.
class ActionPill extends StatelessWidget {
  const ActionPill({
    super.key,
    required this.icon,
    required this.label,
    required this.on,
    required this.lit,
    required this.open,
    this.width,
  });

  final IconData icon;
  final String label;

  /// Whether the state this button reports is *set* — shown by the glyph,
  /// filled and teal, never by the plate. The plate means focus.
  final bool on;

  /// 0..1 focus progress.
  final double lit;

  /// 0..1 label reveal.
  final double open;

  /// An explicit width, for a wheel's stops — they all take the widest one's,
  /// so the wheel is a column rather than a ragged stack. Null hugs the
  /// content, which is what every button in the bar itself does.
  final double? width;

  /// The height every button in the bar shares, play button included.
  static const double height = 76;

  /// 22 + 28 icon + 22 + two 2px borders = 76 on the nose, so a closed button
  /// is a square.
  static const double _inset = 22;

  /// The label's style, minus the fade. Shared so the width measurement in
  /// the library page's rating wheel lays the copy out exactly as this paints it.
  static const TextStyle labelStyle = TextStyle(
    fontSize: 21,
    fontWeight: FontWeight.w700,
  );

  /// Everything a fully open pill costs besides the label itself: both borders,
  /// both insets, the icon and the gap around the copy. Kept here beside the
  /// values it adds up, so the two can't drift apart.
  static const double openChrome = 4 + 26 + 28 + 28 + 12 + 4;

  @override
  Widget build(BuildContext context) {
    final iconInk = VixeoFocus.ink(
      lit,
      rest: on ? VixeoColors.auroraMid : Colors.white,
    );
    return Container(
      height: height,
      width: width,
      padding: EdgeInsets.only(
        left: _inset + 4 * open,
        right: _inset + 6 * open,
      ),
      decoration: BoxDecoration(
        color: VixeoFocus.plate(lit, rest: VixeoSpace.glassFill),
        borderRadius: BorderRadius.circular(VixeoSpace.buttonRadius),
        boxShadow: VixeoFocus.lift(lit),
        border: Border.all(
          color: Color.lerp(VixeoSpace.buttonEdge, VixeoColors.focusFill, lit)!,
          // Constant, so lighting the plate is never what resizes the button;
          // the label is.
          width: 2,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: iconInk, size: 28),
          if (open > 0)
            ClipRect(
              child: Align(
                alignment: Alignment.centerLeft,
                widthFactor: open,
                child: Padding(
                  padding: const EdgeInsets.only(left: 12, right: 4),
                  child: Text(
                    label,
                    softWrap: false,
                    maxLines: 1,
                    // Fades in with the width, so the copy is never a pale
                    // sliver on a half-open pill.
                    style: labelStyle.copyWith(
                      color: VixeoFocus.ink(lit).withValues(alpha: open),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A secondary action in the hero bar: a rounded square carrying nothing but
/// its icon, which grows into a labelled button when the remote lands on it.
///
/// Three states, and the glyph carries two of them:
///  * off — an *outlined* glyph in white, on glass.
///  * on — the same glyph *filled*, in brand teal. That is the whole signal
///    that you have liked something or put it in your list; no second cue.
///  * under the cursor — the plate turns white and the glyph goes dark,
///    filled or outlined as before.
///
/// Width, fill and ink all ride one 0..1 focus value, so the label doesn't
/// arrive after the shape has finished moving. The label subtree isn't built at
/// all at rest — this widget rebuilds on every frame of the browse morph, and a
/// text layout per button per frame is not worth paying for something nobody
/// can see.
class ExpandingAction extends StatelessWidget {
  const ExpandingAction({
    super.key,
    required this.icon,
    required this.label,
    required this.on,
    required this.focused,
    required this.onTap,
    this.expandedWidth,
  });

  final IconData icon;
  final String label;
  final bool on;
  final bool focused;
  final VoidCallback onTap;

  /// What this button opens out to when the cursor lands on it. Null lets the
  /// label decide, which is right for a button that only ever grows once.
  ///
  /// A **wheel** passes its stop width here instead, so the shape the cursor
  /// gives you is already the shape the wheel opens into: press Select and the
  /// stops appear beside a button that hasn't moved. Left to hug its own label,
  /// Rate — a short word — jumped wider the moment it opened, because the wheel
  /// sizes every stop to "Dislike".
  final double? expandedWidth;

  @override
  Widget build(BuildContext context) {
    final target = expandedWidth;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: focused ? 1 : 0),
          duration: VixeoMotion.step,
          curve: VixeoMotion.glide,
          builder: (context, t, _) => ActionPill(
            icon: icon,
            label: label,
            on: on,
            lit: t,
            open: t,
            // Out from the closed circle to the width the wheel will want. At
            // t=0 that is ActionPill.height, which is exactly what the pill
            // measures when it is hugging nothing but its icon.
            width: target == null
                ? null
                : lerpDouble(ActionPill.height, target, t),
          ),
        ),
      ),
    );
  }
}

/// The hero's synopsis, as a control: pressing it opens [InfoPanel] with the
/// whole thing plus the long-form metadata.
///
/// Unfocused it is bare copy on the artwork with a bold "More" sitting inline
/// at the truncation — no box, no chrome. That is exactly HBO Max's treatment
/// (measured off its own detail page, where the copy is chrome-less until the
/// d-pad lands on it), and it is the right one here: the hero's whole job is
/// to keep the picture, and a permanent panel behind three lines of text would
/// be the largest opaque object on the page.
///
/// Focus paints the ring *around* the copy without moving a glyph. The
/// decoration is a [Positioned] bleeding outside a [Stack] that takes its size
/// from the text alone; insetting it with padding instead would push the copy
/// right and down by that padding every time the ring lit, and holding the
/// copy — and with it the action bar — on one fixed line is the entire point
/// of the detail page's synopsis slot.
class SynopsisButton extends StatefulWidget {
  const SynopsisButton({
    super.key,
    required this.text,
    required this.maxLines,
    required this.focused,
    required this.onTap,
  });

  final String text;

  /// How much of the slot this copy gets: two lines on an episode, where the
  /// episode's own title has taken the top one, three otherwise.
  final int maxLines;

  final bool focused;
  final VoidCallback onTap;

  @override
  State<SynopsisButton> createState() => _SynopsisButtonState();
}

class _SynopsisButtonState extends State<SynopsisButton> {
  static const String _kMore = 'More';

  /// How far the focus ring bleeds past the copy on each axis.
  static const double _kRingX = 14;
  static const double _kRingY = 8;

  static const TextStyle _copy = TextStyle(
    color: Color(0xFFE9EDF7),
    fontSize: 24,
    height: 1.5,
    shadows: kCopyShadow,
  );

  /// Only the two properties that set "More" apart — everything else is
  /// inherited from the copy, since `pushStyle` merges onto the enclosing one.
  static const TextStyle _moreAccent = TextStyle(
    color: Colors.white,
    fontWeight: FontWeight.w700,
  );

  /// The clamped span, cached against everything that can change it. The hero
  /// copy is rebuilt on every frame of the browse morph, and the search below
  /// costs a dozen trial text layouts — running that per frame would make this
  /// the most expensive thing on the page.
  InlineSpan? _span;
  String? _forText;
  double? _forWidth;
  int? _forLines;
  TextScaler? _forScaler;
  TextStyle? _forStyle;

  InlineSpan _clamped(double width, TextScaler scaler, TextStyle base) {
    if (_span != null &&
        _forText == widget.text &&
        _forWidth == width &&
        _forLines == widget.maxLines &&
        _forScaler == scaler &&
        _forStyle == base) {
      return _span!;
    }
    final span = _fit(widget.text, widget.maxLines, width, scaler, base);
    _span = span;
    _forText = widget.text;
    _forWidth = width;
    _forLines = widget.maxLines;
    _forScaler = scaler;
    _forStyle = base;
    return span;
  }

  /// Fit [text] into [maxLines] with a bold "More" inline at the cut.
  ///
  /// Flutter's own ellipsis can't do this: it truncates whatever span it is
  /// handed, suffix included, so "More" would be the first thing to go. The
  /// cut is found instead by binary search over trial layouts — the largest
  /// prefix that still leaves room for "… More" on the last line. HBO cuts
  /// mid-word ("settle into t… More"), so no word boundary is sought here
  /// either.
  ///
  /// [base] must be the *resolved* style — the ambient [DefaultTextStyle]
  /// merged with the copy style. Measuring with the bare style would use a
  /// different font from the one that ends up painted, and the cut would land
  /// in the wrong place.
  static InlineSpan _fit(
    String text,
    int maxLines,
    double width,
    TextScaler scaler,
    TextStyle base,
  ) {
    final moreStyle = base.merge(_moreAccent);

    InlineSpan compose(String body, String gap) => TextSpan(
      style: base,
      children: [
        TextSpan(text: '$body$gap'),
        TextSpan(text: _kMore, style: moreStyle),
      ],
    );

    bool overflows(InlineSpan span) {
      final painter = TextPainter(
        text: span,
        maxLines: maxLines,
        textDirection: TextDirection.ltr,
        textScaler: scaler,
      )..layout(maxWidth: width);
      final over = painter.didExceedMaxLines;
      painter.dispose();
      return over;
    }

    // Short enough to fit whole. "More" still goes on the end: the drawer
    // carries the cast, the tracks and the rest, so there is something behind
    // it even when the copy isn't cut.
    final whole = compose(text, '  ');
    if (!overflows(whole)) return whole;

    var lo = 0;
    var hi = text.length;
    while (lo < hi) {
      final mid = (lo + hi + 1) ~/ 2;
      if (overflows(compose(text.substring(0, mid).trimRight(), '… '))) {
        hi = mid - 1;
      } else {
        lo = mid;
      }
    }
    return compose(text.substring(0, lo).trimRight(), '… ');
  }

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final base = DefaultTextStyle.of(context).style.merge(_copy);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onTap,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final span = _clamped(constraints.maxWidth, scaler, base);
            return Stack(
              clipBehavior: Clip.none,
              children: [
                // First, so it paints behind the glyphs — and positioned, so
                // it contributes nothing to the Stack's size. The text alone
                // decides that, which is what keeps the copy still.
                Positioned(
                  left: -_kRingX,
                  right: -_kRingX,
                  top: -_kRingY,
                  bottom: -_kRingY,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 140),
                    decoration: BoxDecoration(
                      color: widget.focused
                          ? VixeoSpace.glassFillStrong
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: widget.focused
                            ? Colors.white
                            : Colors.transparent,
                        width: 2,
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: double.infinity,
                  child: Text.rich(span, maxLines: widget.maxLines),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class MetaChip extends StatelessWidget {
  const MetaChip(this.label, {super.key});
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        border: Border.all(color: VixeoSpace.glassBorder),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: const TextStyle(
          color: VixeoColors.textSecondary,
          fontSize: 15,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}

/// A horizontal row with a pinned selector — the selection is held at the
/// row's left edge and the strip glides under it, the same decelerate step the
/// home rows use. Every row on a title page (episodes, cast) is one of these;
/// what goes in the slots is up to [itemBuilder].
class DetailCarousel extends StatefulWidget {
  const DetailCarousel({
    super.key,
    required this.itemCount,
    required this.itemWidth,
    required this.height,
    required this.itemBuilder,
    this.selectedIndex = 0,
    this.gap = 16,
  });

  final int itemCount;

  /// The width of every slot — the step the strip moves by is this plus [gap].
  final double itemWidth;
  final double height;
  final double gap;
  final int selectedIndex;
  final IndexedWidgetBuilder itemBuilder;

  @override
  State<DetailCarousel> createState() => _DetailCarouselState();
}

class _DetailCarouselState extends State<DetailCarousel> {
  final ScrollController _controller = ScrollController();

  double get _step => widget.itemWidth + widget.gap;

  @override
  void initState() {
    super.initState();
    // Open already scrolled to the selection, rather than showing the start of
    // the row with the highlight somewhere off the right edge.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _pinSelected(animate: false),
    );
  }

  @override
  void didUpdateWidget(covariant DetailCarousel old) {
    super.didUpdateWidget(old);
    if (old.selectedIndex != widget.selectedIndex ||
        old.itemCount != widget.itemCount) {
      _pinSelected();
    }
  }

  void _pinSelected({bool animate = true}) {
    if (!mounted || !_controller.hasClients) return;
    final target = (widget.selectedIndex * _step).clamp(
      0.0,
      _controller.position.maxScrollExtent,
    );
    if ((target - _controller.offset).abs() < 0.5) return;
    if (!animate) {
      _controller.jumpTo(target);
      return;
    }
    _controller.animateTo(
      target,
      duration: VixeoMotion.step,
      curve: VixeoMotion.glide,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: widget.height,
      child: ListView.separated(
        controller: _controller,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.only(left: kDetailGutter, right: 48),
        clipBehavior: Clip.none,
        itemCount: widget.itemCount,
        separatorBuilder: (_, _) => SizedBox(width: widget.gap),
        itemBuilder: widget.itemBuilder,
      ),
    );
  }
}

/// A cast member: a circular headshot (falling back to a person glyph) with
/// the actor's name and role beneath. Lifts with a white ring when the d-pad
/// lands on it, matching the app's other keyboard highlights.
class PersonCard extends StatelessWidget {
  const PersonCard({
    super.key,
    required this.name,
    required this.width,
    this.imageUrl,
    this.role,
    this.selected = false,
  });

  final String name;
  final String? role;

  /// Already sized for the slot — see [personCardDecodeWidth].
  final String? imageUrl;
  final double width;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final url = imageUrl;
    final cachePx = (width * effectivePixelRatio(context)).round();
    return SizedBox(
      width: width,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedScale(
            scale: selected ? 1.06 : 1.0,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              width: width,
              height: width,
              padding: EdgeInsets.all(selected ? 3 : 0),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected ? VixeoColors.ring : null,
                boxShadow: selected ? VixeoFocus.ringShadow : null,
              ),
              child: ClipOval(
                child: url != null
                    ? CachedNetworkImage(
                        imageUrl: url,
                        fit: BoxFit.cover,
                        alignment: Alignment.topCenter,
                        memCacheWidth: cachePx,
                        fadeInDuration: Duration.zero,
                        fadeOutDuration: Duration.zero,
                        placeholder: (_, _) => const _PersonGlyph(),
                        errorWidget: (_, _, _) => const _PersonGlyph(),
                      )
                    : const _PersonGlyph(),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.w600,
              shadows: kCopyShadow,
            ),
          ),
          if (role?.isNotEmpty ?? false) ...[
            const SizedBox(height: 2),
            Text(
              role!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Color(0xFFB9C0D2),
                fontSize: 13,
                shadows: kCopyShadow,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The width a cast row's headshots are laid out at on a [screenWidth] frame.
double personCardWidth(double screenWidth) =>
    (screenWidth * 0.095).clamp(120.0, 180.0);

/// The width an episode row's stills are laid out at on a [screenWidth] frame.
double stillCardWidth(double screenWidth) =>
    (screenWidth * 0.225).clamp(240.0, 440.0);

/// Placeholder for a cast member with no headshot art.
class _PersonGlyph extends StatelessWidget {
  const _PersonGlyph();

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(
      color: VixeoColors.surfaceHigh,
      child: Icon(Icons.person_rounded, color: Colors.white24, size: 44),
    );
  }
}

/// A landscape episode tile: a 16:9 still with the title and a
/// season/episode + runtime line captioned underneath, and — when partway
/// watched — a resume bar along the bottom of the still. When [selected] (the
/// d-pad is on it) it lifts with a white ring, like [MediaCard]'s keyboard
/// highlight.
class StillCard extends StatelessWidget {
  const StillCard({
    super.key,
    required this.title,
    required this.width,
    this.imageUrl,
    this.subtitle,
    this.progress,
    this.watched = false,
    this.selected = false,
    this.current = false,
    this.onTap,
  });

  final String title;
  final String? subtitle;
  final String? imageUrl;
  final double width;

  /// Watched fraction strictly between 0 and 1, or null for no resume bar.
  final double? progress;
  final bool watched;
  final bool selected;

  /// This is the episode the hero is describing. Wears a quiet grey outline
  /// even when the d-pad is elsewhere, so the row still says which one the
  /// page is on.
  final bool current;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final url = imageUrl;
    final cachePx = (width * effectivePixelRatio(context)).round();
    final sub = subtitle;
    final bar = progress;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedScale(
        scale: selected ? 1.05 : 1.0,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        child: SizedBox(
          width: width,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AspectRatio(
                aspectRatio: 16 / 9,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  padding: EdgeInsets.all(
                    selected ? VixeoSpace.ringWidth : (current ? 2 : 0),
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(
                      VixeoSpace.cardRadius + VixeoSpace.ringWidth,
                    ),
                    color: selected
                        ? VixeoColors.ring
                        : current
                        ? const Color(0x66FFFFFF)
                        : null,
                    boxShadow: selected ? VixeoFocus.ringShadow : null,
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(VixeoSpace.cardRadius),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (url != null)
                          CachedNetworkImage(
                            imageUrl: url,
                            fit: BoxFit.cover,
                            memCacheWidth: cachePx,
                            fadeInDuration: Duration.zero,
                            fadeOutDuration: Duration.zero,
                            placeholder: (_, _) => const ColoredBox(
                              color: VixeoColors.surfaceHigh,
                            ),
                            errorWidget: (_, _, _) => const ColoredBox(
                              color: VixeoColors.surfaceHigh,
                            ),
                          )
                        else
                          const ColoredBox(color: VixeoColors.surfaceHigh),
                        // The same inset pill the Continue Watching cards
                        // wear — one resume treatment across the app.
                        if (bar != null)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: ResumeBar(progress: bar),
                          ),
                        if (watched)
                          const Positioned(
                            top: 8,
                            right: 8,
                            child: _WatchedTick(),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              // Caption below the still rather than burned into it, so no
              // thumbnail has to wear a permanent dark wash to keep it legible.
              const SizedBox(height: 10),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                  fontSize: 17,
                  shadows: kCopyShadow,
                ),
              ),
              if (sub != null && sub.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFFCBD2E2),
                    fontSize: 15,
                    shadows: kCopyShadow,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The small filled check an episode still wears once it's been watched.
class _WatchedTick extends StatelessWidget {
  const _WatchedTick();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: const BoxDecoration(
        color: Color(0xE60B0E17),
        shape: BoxShape.circle,
      ),
      child: const Icon(
        Icons.check_rounded,
        size: 16,
        color: VixeoColors.textPrimary,
      ),
    );
  }
}

/// One "Director  Nathan Greno" line under the hero copy: a bold label and the
/// brighter value after it, single line, on the copy shadow.
class HeroCreditLine extends StatelessWidget {
  const HeroCreditLine({super.key, required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: RichText(
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        text: TextSpan(
          // Off the muted ramp: #6B7390 is a fine label colour on the canvas
          // and invisible on a sunlit frame, which is what this line sits on.
          // The hierarchy is kept by the weight and by the value being the
          // brighter of the two.
          style: const TextStyle(
            color: VixeoColors.textSecondary,
            fontSize: 21,
            shadows: kCopyShadow,
          ),
          children: [
            TextSpan(
              text: '$label  ',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            TextSpan(
              text: value,
              style: const TextStyle(color: VixeoColors.textPrimary),
            ),
          ],
        ),
      ),
    );
  }
}
