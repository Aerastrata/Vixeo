import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';

/// What a static hero is reflecting, shown as the small uppercase label above
/// the name. Genres carry landscape art; networks and studios carry a logo.
enum DiscoverHeroKind { genre, network, studio }

/// The data a [DiscoverStaticHero] renders — a focused genre/network/studio
/// cell distilled to a kind, a name, and whichever art it has.
class DiscoverHeroSpec {
  const DiscoverHeroSpec({
    required this.kind,
    required this.name,
    this.artUrl,
    this.logoUrl,
  });

  final DiscoverHeroKind kind;
  final String name;

  /// Landscape cover art (genres). Fills the right panel.
  final String? artUrl;

  /// Logo art (networks, studios). Centered on the tinted right panel.
  final String? logoUrl;

  String get kindLabel => switch (kind) {
    DiscoverHeroKind.genre => 'GENRE',
    DiscoverHeroKind.network => 'NETWORK',
    DiscoverHeroKind.studio => 'STUDIO',
  };
}

/// A still, trailer-less counterpart to [DiscoverHoverHero] for the Discover
/// rows that have no title to preview — genres, networks and studios. Mirrors
/// its layout: a feathered art panel tucked into the right two-thirds behind a
/// left-anchored kind label and name. Genres show representative backdrop art
/// (cover-filled); networks and studios show their logo centered on a tinted
/// panel.
class DiscoverStaticHero extends StatelessWidget {
  const DiscoverStaticHero({
    super.key,
    required this.spec,
    this.contentBottomInset = 64,
  });

  final DiscoverHeroSpec spec;

  /// Distance the info block sits above the bottom of the (possibly over-tall)
  /// art box, so it clears the row peeking over the bottom.
  final double contentBottomInset;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return SizedBox.expand(
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: VixeoColors.canvas),
          // Art panel, spanning ~two-thirds of the width from the right edge.
          Positioned(
            top: 0,
            bottom: 0,
            right: 0,
            width: size.width * 0.66,
            child: _ArtPanel(spec: spec),
          ),
          // Left-anchored kind label + name, aligned with the first row column.
          Positioned(
            left: 148,
            right: size.width * 0.55,
            bottom: contentBottomInset,
            child: _InfoPanel(spec: spec),
          ),
        ],
      ),
    );
  }
}

/// The feathered right-side art: a cover backdrop for genres, or a centered logo
/// on a tinted panel for networks/studios. The feathers match the hover hero so
/// the two panes read identically as focus moves between row types.
class _ArtPanel extends StatelessWidget {
  const _ArtPanel({required this.spec});

  final DiscoverHeroSpec spec;

  @override
  Widget build(BuildContext context) {
    final hasArt = spec.artUrl != null;
    final hasLogo = spec.logoUrl != null;
    return SizedBox.expand(
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Everything sits on the canvas colour so any cover-cropped art edge
          // (and the logo panel's own bounds) melts away invisibly — no lighter
          // panel to leave a vertical seam. Logos read fine on canvas now that
          // they're rendered white via TMDB's duotone filter.
          const ColoredBox(color: VixeoColors.canvas),
          if (hasArt)
            CachedNetworkImage(
              imageUrl: spec.artUrl!,
              fit: BoxFit.cover,
              alignment: Alignment.topCenter,
              filterQuality: FilterQuality.high,
              fadeInDuration: const Duration(milliseconds: 300),
              placeholder: (_, _) =>
                  const ColoredBox(color: VixeoColors.canvas),
              errorWidget: (_, _, _) =>
                  const ColoredBox(color: VixeoColors.canvas),
            ),
          // The logo only stands in when there's no backdrop art — otherwise it
          // covered the art, which the name label on the left already conveys.
          // Networks/studios with art now show it clean, like genres.
          if (hasLogo && !hasArt)
            Padding(
              padding: const EdgeInsets.fromLTRB(120, 64, 96, 96),
              child: Center(
                child: CachedNetworkImage(
                  // Already white via TMDB's duotone filter (see
                  // DiscoverNetwork.logoUrl), matching Seerr.
                  imageUrl: spec.logoUrl!,
                  fit: BoxFit.contain,
                  placeholder: (_, _) => const SizedBox.shrink(),
                  errorWidget: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            ),
          // Left feather — the art melts fully into the canvas under the info.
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
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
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
    );
  }
}

/// The left-anchored kind label and name.
class _InfoPanel extends StatelessWidget {
  const _InfoPanel({required this.spec});

  final DiscoverHeroSpec spec;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          spec.kindLabel,
          style: const TextStyle(
            color: VixeoColors.accent,
            fontSize: 20,
            fontWeight: FontWeight.w700,
            letterSpacing: 3,
            shadows: [Shadow(color: Colors.black87, blurRadius: 10)],
          ),
        ),
        const SizedBox(height: 14),
        Text(
          spec.name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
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
      ],
    );
  }
}
