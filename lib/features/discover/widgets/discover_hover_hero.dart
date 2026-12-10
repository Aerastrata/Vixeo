import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/util/letterbox_detector.dart';
import '../../../services/tmdb_service.dart';
import '../discover_item.dart';
import 'tmdb_title.dart';

/// Height of the Discover preview pane — the shorter hover banner driven by the
/// focused poster. Mirrors the home screen's hover-preview height so the two
/// tabs read the same.
double discoverPreviewHeight(BuildContext context) =>
    (MediaQuery.sizeOf(context).height * 0.5).clamp(460.0, 680.0);

/// The backdrop rendition width the preview requests. TMDB tops out at w1280
/// for backdrops, which decodes fast and is plenty for a two-thirds panel.
const int _kBackdropWidth = 1280;

/// Resolves [item]'s TMDB logo *and* decodes it, so a poster you arrow onto
/// already has its logotype rather than resolving one after you arrive.
///
/// Deliberately small in scope: the lookup is a few KB of JSON, cached for the
/// session by the provider, and a logo decodes to a fraction of a backdrop. The
/// version of this that caused stutter warmed a ±8 window of *backdrops* and
/// swept the whole catalogue's lookups — this is the two neighbours only.
Future<void> warmDiscoverLogo(
  WidgetRef ref,
  BuildContext context,
  DiscoverItem item,
) async {
  try {
    final url = await ref.read(
      tmdbLogoProvider((mediaType: item.mediaType, tmdbId: item.tmdbId)).future,
    );
    if (url == null || !context.mounted) return;
    await precacheImage(CachedNetworkImageProvider(url), context);
  } catch (_) {
    // No logo, or TMDB unreachable — the title falls back to text on its own.
  }
}

/// Precaches [item]'s TMDB backdrop so it's already decoded when a poster takes
/// focus. Errors are swallowed — a missing backdrop just falls back to the
/// surface color.
Future<void> warmDiscoverBackdrop(
  BuildContext context,
  DiscoverItem item,
) async {
  final url = item.backdropUrl(width: _kBackdropWidth);
  if (url == null) return;
  try {
    await precacheImage(CachedNetworkImageProvider(url), context);
  } catch (_) {}
}

/// A single-item preview pane for the Discover tab, driven by whichever poster
/// is currently keyboard-focused. Mirrors the home screen's `HoverHero`: a TMDB
/// backdrop tucked into the right two-thirds that fades into a muted trailer
/// (resolved from YouTube) a beat after focus lands, behind a left-anchored
/// title / meta / overview block. Unlike the library hero it has no logo art or
/// Jellyfin user-data — TMDB discover results carry neither — and it always
/// resolves its trailer by title search since there's no explicit trailer url.
class DiscoverHoverHero extends ConsumerStatefulWidget {
  const DiscoverHoverHero({
    super.key,
    required this.item,
    this.active,
    this.contentBottomInset = 64,
  });

  final DiscoverItem item;

  /// Pauses the trailer when the pane scrolls out of view. Null = always on.
  final ValueListenable<bool>? active;

  /// Distance the info block sits above the bottom of the (possibly over-tall)
  /// art box, so it clears the poster row peeking over the bottom.
  final double contentBottomInset;

  @override
  ConsumerState<DiscoverHoverHero> createState() => _DiscoverHoverHeroState();
}

class _DiscoverHoverHeroState extends ConsumerState<DiscoverHoverHero> {
  /// Bumped whenever the focused item changes so a slow lookup for a previous
  /// poster can't hijack the pane.

  /// Crop-zoom applied to the trailer to hide baked-in letterbox/pillarbox bars
  /// (see [detectLetterboxZoom]). Defaults to 1.0 (no zoom).

  /// Captured once: whether autoplay trailers are enabled. When off the mpv
  /// [Player] is never created (it's a `late final`), so no idle video context
  /// sits in memory on the 32-bit TV box.

  @override
  void initState() {
    super.initState();
    widget.active?.addListener(_onActiveChanged);
  }

  @override
  void didUpdateWidget(covariant DiscoverHoverHero old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active) {
      old.active?.removeListener(_onActiveChanged);
      widget.active?.addListener(_onActiveChanged);
    }
  }

  void _onActiveChanged() {
    if (!mounted) return;
    // Art only now — nothing to start or stop. Kept so the listener wiring
    // stays symmetric with dispose().
  }

  @override
  void dispose() {
    widget.active?.removeListener(_onActiveChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final size = MediaQuery.sizeOf(context);
    final backdropUrl =
        item.backdropUrl(width: _kBackdropWidth) ?? item.posterUrl(width: 780);

    // The art reads as a panel tucked into the right corner — the same aspect
    // the trailer fills, so the two share one rectangle and the video never
    // reveals a seam against the still.
    return SizedBox.expand(
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Solid canvas base: the left stays solid for the info block.
          const ColoredBox(color: VixeoColors.canvas),
          // Art / trailer panel, spanning ~two-thirds of the width from the
          // right edge so the still reads large behind the info block.
          Positioned(
            top: 0,
            bottom: 0,
            right: 0,
            width: size.width * 0.66,
            child: SizedBox.expand(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // Backdrop art, cross-faded as focus moves between posters.
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 400),
                    child: backdropUrl == null
                        ? const ColoredBox(
                            key: ValueKey('empty'),
                            color: VixeoColors.surfaceHigh,
                          )
                        : SizedBox.expand(
                            key: ValueKey(backdropUrl),
                            child: CachedNetworkImage(
                              imageUrl: backdropUrl,
                              fit: BoxFit.cover,
                              alignment: Alignment.topCenter,
                              filterQuality: FilterQuality.low,
                              memCacheWidth: _kBackdropWidth,
                              fadeInDuration: const Duration(milliseconds: 300),
                            ),
                          ),
                  ),
                  // Left feather — the strongest edge: the art melts fully into
                  // the solid canvas where the info sits.
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [
                          Color(0xFF050505),
                          Color(0xCC050505),
                          Color(0x00050505),
                        ],
                        stops: [0.0, 0.32, 0.62],
                      ),
                    ),
                  ),
                  // Right feather — a thin blend back to canvas at the edge.
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerRight,
                        end: Alignment.centerLeft,
                        colors: [Color(0xFF050505), Color(0x00050505)],
                        stops: [0.0, 0.18],
                      ),
                    ),
                  ),
                  // Top feather.
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0xFF050505), Color(0x00050505)],
                        stops: [0.0, 0.22],
                      ),
                    ),
                  ),
                  // Bottom feather → canvas so the pane melts into the rows below.
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        // Raised from a bare 0→30% ramp: the art's bottom
                        // edge read as a hard-ish line above the row titles.
                        colors: [
                          Color(0xFF050505),
                          Color(0xB3050505),
                          Color(0x00050505),
                        ],
                        stops: [0.0, 0.16, 0.42],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          // Info block — aligned with the first poster column (left: 148) and
          // kept narrow so the copy wraps before the right-corner art. Passive:
          // the keyboard selection lives in the posters, so there are no actions.
          Positioned(
            left: 148,
            right: size.width * 0.55,
            bottom: widget.contentBottomInset,
            child: _InfoPanel(item: item),
          ),
        ],
      ),
    );
  }
}

/// The left-anchored title / meta / overview for the focused discover title.
class _InfoPanel extends StatelessWidget {
  const _InfoPanel({required this.item});

  final DiscoverItem item;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TmdbTitle(
          mediaType: item.mediaType,
          tmdbId: item.tmdbId,
          title: item.title,
          height: 148,
          maxWidth: 600,
          textStyle: const TextStyle(
            color: Colors.white,
            fontSize: 72,
            fontWeight: FontWeight.w800,
            height: 1.02,
            letterSpacing: -1,
            shadows: [
              Shadow(
                color: Colors.black54,
                blurRadius: 24,
                offset: Offset(0, 4),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        DiscoverMetaLine(item: item),
        if (item.overview != null && item.overview!.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text(
            item.overview!,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 22,
              height: 1.5,
              shadows: [Shadow(color: Colors.black87, blurRadius: 12)],
            ),
          ),
        ],
      ],
    );
  }
}

/// A compact meta line: type (Movie/Series), year, and TMDB rating.
class DiscoverMetaLine extends StatelessWidget {
  const DiscoverMetaLine({super.key, required this.item});

  final DiscoverItem item;

  @override
  Widget build(BuildContext context) {
    const labelStyle = TextStyle(
      color: Colors.white,
      fontSize: 20,
      fontWeight: FontWeight.w600,
      shadows: [Shadow(color: Colors.black87, blurRadius: 10)],
    );
    final vote = item.voteAverage;
    return Wrap(
      spacing: 14,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(item.mediaType == 'tv' ? 'Series' : 'Movie', style: labelStyle),
        if (item.year != null) Text('${item.year}', style: labelStyle),
        if (vote != null && vote > 0)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.star_rounded,
                color: VixeoColors.match,
                size: 20,
              ),
              const SizedBox(width: 4),
              Text(
                vote.toStringAsFixed(1),
                style: const TextStyle(
                  color: VixeoColors.match,
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
      ],
    );
  }
}
