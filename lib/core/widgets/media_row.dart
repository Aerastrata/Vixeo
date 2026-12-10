import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../../features/auth/auth_controller.dart';
import '../motion.dart';
import '../theme/app_theme.dart';
import '../util/art_precacher.dart';
import '../util/pixels.dart';
import 'media_card.dart';

/// A titled horizontal carousel of [MediaCard]s with a *fixed selector*: the
/// highlight stays pinned to the leftmost slot and the row scrolls so the
/// selected item slides into that slot, rather than the highlight travelling
/// down the row. Portrait by default; landscape (16:9) for continue-watching
/// style rows. Card size scales with the viewport.
class MediaRowView extends ConsumerStatefulWidget {
  const MediaRowView({
    super.key,
    required this.title,
    required this.items,
    required this.onOpen,
    this.landscape = false,
    this.selectedIndex = 0,
    this.active = false,
    this.showTitle = true,
    this.dimInactive = false,
  });

  final String title;
  final List<BaseItemDto> items;
  final bool landscape;

  /// Whether to draw the [title] heading. Suppressed when an outer control
  /// (e.g. the detail page's tab bar) already labels the row.
  final bool showTitle;
  final ValueChanged<BaseItemDto> onOpen;

  /// Which item is pinned to the leftmost selector slot.
  final int selectedIndex;

  /// True when this row owns the keyboard selection — draws the selector ring
  /// on the pinned card.
  /// Fade this row's cards while it isn't the one you're on. Only the browse
  /// tabs set it; a detail page's lone row has no neighbours to defer to.
  final bool dimInactive;

  final bool active;

  /// Card width for a given viewport. Portrait cards ~ 11.5% of width;
  /// landscape ~ 20%. Clamped for sane bounds. Exposed so callers can warm the
  /// matching artwork URLs ahead of time.
  static double cardWidth(double screenW, bool landscape) => landscape
      ? (screenW * 0.20).clamp(240.0, 400.0)
      : (screenW * 0.115).clamp(150.0, 240.0);

  @override
  ConsumerState<MediaRowView> createState() => _MediaRowViewState();
}

class _MediaRowViewState extends ConsumerState<MediaRowView> {
  final ScrollController _controller = ScrollController();

  /// Pixel advance per card (card width + separator), set during build so the
  /// pin animation knows how far to scroll.
  double _step = 0;

  bool _warmed = false;

  @override
  void initState() {
    super.initState();
    // A row can be *mounted* with the selector already deep into it — the page
    // rebuilding under it after a refetch, or a tab remounting from the LRU
    // cache. Its controller starts at 0 and didUpdateWidget never fires (the
    // index didn't change), so without this the row sits at the start while the
    // selector insists it's on card 12. Pin once the viewport exists, without
    // animating: this is a restore, not a move.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _pinSelected(animate: false);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_warmed) return;
    _warmed = true;
    // Warm the whole row's artwork to the on-disk cache (throttled, no memory
    // cost) so scrolling — however fast — reads art straight from local disk.
    final w = MediaRowView.cardWidth(
      MediaQuery.sizeOf(context).width,
      widget.landscape,
    );
    final pr = effectivePixelRatio(context);
    final service = ref.read(jellyfinServiceProvider);
    final urls = <String>[
      for (final item in widget.items)
        if (MediaCard.imageUrlFor(
              service,
              item,
              width: w,
              landscape: widget.landscape,
              pixelRatio: pr,
            )
            case final String u)
          u,
    ];
    ArtPrecacher.instance.warm(urls);
  }

  @override
  void didUpdateWidget(covariant MediaRowView old) {
    super.didUpdateWidget(old);
    if (old.selectedIndex != widget.selectedIndex) {
      _pinSelected();
    }
  }

  /// Scroll so [widget.selectedIndex] lands at the leftmost selector slot.
  /// [animate] is false when restoring a remounted row to where the selector
  /// already is — there's no movement to show, so it shouldn't glide.
  void _pinSelected({bool animate = true}) {
    if (!_controller.hasClients || _step == 0) return;
    final target = (widget.selectedIndex * _step).clamp(
      0.0,
      _controller.position.maxScrollExtent,
    );
    if ((target - _controller.offset).abs() < 0.5) return;
    if (!animate) {
      _controller.jumpTo(target);
      return;
    }
    // Decelerate curve (fast-in): a single tap glides and settles, while a held
    // D-pad — which re-targets this every ~60ms before the tail is reached —
    // stays in the fast early phase throughout, so the row flows continuously
    // instead of stuttering. An ease-in-out curve restarted into its slow-in on
    // every step, which is what made rapid stepping feel laggy/jumpy.
    // Same duration as the vertical row step, so a d-pad press costs the same
    // time whichever direction it goes — and it matches Prime, whose card step
    // measures ~260ms of travel with the same decelerate shape.
    _controller.animateTo(
      target,
      duration: VixeoMotion.rowStep,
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
    final screenW = MediaQuery.sizeOf(context).width;
    final cardW = MediaRowView.cardWidth(screenW, widget.landscape);
    final cardH = widget.landscape ? cardW / (16 / 9) : cardW / (2 / 3);
    // Leave headroom for the 1.05 focus scale + reveal scrim.
    final rowH = cardH * 1.08;
    _step = cardW + 16;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.showTitle) RowHeader(widget.title, active: widget.active),
        SizedBox(
          height: rowH,
          // Fade the row's left edge to transparent so a card *dissolves* as it
          // scrolls behind the nav bar, rather than sliding under a dark panel.
          // The fade lives on the cards (this row), not on the bar. It reaches
          // full opacity by the 148px content inset, so a card at rest — and
          // the pinned selector slot — is never dimmed; only cards scrolled off
          // to the left fade out under the bar.
          child: RailEdgeFade(
            dimmed: widget.dimInactive && !widget.active,
            child: ListView.separated(
              controller: _controller,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(left: 148, right: 48),
              clipBehavior: Clip.none,
              // Build a few cards past the edge so their art is on screen the
              // instant they scroll in, rather than popping in after.
              // ignore: deprecated_member_use
              cacheExtent: cardW * 3,
              itemCount: widget.items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 16),
              itemBuilder: (context, i) {
                final item = widget.items[i];
                return Center(
                  child: MediaCard(
                    item: item,
                    width: cardW,
                    landscape: widget.landscape,
                    selected: widget.active && i == widget.selectedIndex,
                    onTap: () => widget.onOpen(item),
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

/// Fades a horizontal carousel's left edge to transparent so a card *dissolves*
/// as it scrolls behind the nav rail instead of sliding under it at full
/// strength, which is what keeps the rail's icons readable over the art.
///
/// Every tab's carousel uses this (Home/TV Shows/Movies via [MediaRowView],
/// Discover, Categories). The fade reaches full opacity at the 148px content
/// inset the rows all share, so a card at rest is never dimmed. Only cards
/// scrolled off to the left fade out.
class RailEdgeFade extends StatelessWidget {
  const RailEdgeFade({
    super.key,
    required this.child,
    this.inset = 148,
    this.dimmed = false,
  });

  final Widget child;

  /// Where the fade reaches full opacity: the rows' left padding.
  final double inset;

  /// Whether this row is one you're not on. Its cards then fade to
  /// [dimmedOpacity] along with its title (see [RowHeader]).
  ///
  /// Done here, in the mask the row already draws through, rather than with
  /// an Opacity widget: the mask is already an offscreen pass, so lowering its
  /// alpha costs nothing extra, where an Opacity would add a second full-row
  /// layer on a GPU that is already the bottleneck.
  final bool dimmed;

  /// How far a row you're not on fades.
  static const double dimmedOpacity = 0.5;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(end: dimmed ? dimmedOpacity : 1.0),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      child: child,
      builder: (context, alpha, child) => ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (rect) {
          final frac = (inset / rect.width).clamp(0.0, 1.0);
          final solid = Colors.black.withValues(alpha: alpha);
          return LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: [Colors.transparent, solid],
            stops: [0.0, frac],
          ).createShader(rect);
        },
        child: child,
      ),
    );
  }
}

/// A carousel's title: the aurora accent bar and the name.
///
/// Rows you're not on dim to 40%. The page keeps showing the next row's title
/// below the one you're on (that peek is how you know there's more), but at
/// full strength it competed with the row you were actually in. Dimming it
/// keeps the layout perfectly still, and the title brightening as you land on
/// a row is what reads as *you* moving down the page rather than the page
/// sliding under you. Shared by Home/TV Shows/Movies, Discover and Categories.
class RowHeader extends StatelessWidget {
  const RowHeader(
    this.title, {
    super.key,
    this.active = true,
    this.padding = const EdgeInsets.fromLTRB(148, 0, 48, 14),
    this.count,
  });

  final String title;
  final bool active;

  /// A quiet tally after the title ("In your library  6").
  final int? count;
  final EdgeInsetsGeometry padding;

  /// How far an inactive row's title fades.
  static const double inactiveOpacity = 0.4;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: AnimatedOpacity(
        opacity: active ? 1 : inactiveOpacity,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        child: Row(
          children: [
            Container(
              width: 4,
              height: 18,
              decoration: BoxDecoration(
                gradient: VixeoColors.aurora,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(width: 12),
            Text(
              title,
              style: const TextStyle(
                color: VixeoColors.textPrimary,
                fontSize: 28,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (count != null) ...[
              const SizedBox(width: 14),
              Text(
                '$count',
                style: const TextStyle(
                  color: VixeoColors.textMuted,
                  fontSize: 24,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
