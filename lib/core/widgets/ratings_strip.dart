import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../services/vixeo_ratings_service.dart';
import '../theme/app_theme.dart';

/// A compact row of aggregated critic/audience scores (IMDb, Rotten Tomatoes,
/// Metacritic, …) for a title, served by the Vixeo companion plugin. Each score
/// wears its source's mark rather than a text label. The strip grows and fades
/// into place when scores land — never a hard snap — and stays fully collapsed
/// (no gap) for titles with none, so the reveal only ever plays when there's
/// something to show. Ratings are decorative, so their absence never leaves a
/// spinner or a hole on the page.
class RatingsStrip extends ConsumerWidget {
  const RatingsStrip({
    super.key,
    required this.mediaType,
    required this.tmdbId,
    this.padding = const EdgeInsets.only(top: 16),
  });

  /// `movie` or `tv`.
  final String mediaType;
  final int tmdbId;

  /// Applied only when scores actually render, so an empty strip leaves no gap.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(
      vixeoRatingsProvider((mediaType: mediaType, tmdbId: tmdbId)),
    );
    final r = async.asData?.value;

    final badges = <Widget>[
      if (r != null && !r.isEmpty) ...[
        if (r.imdb != null)
          _Badge(mark: _RatingMark.imdb, value: r.imdb!.toStringAsFixed(1)),
        if (r.rottenTomatoes != null)
          _Badge(
            mark: _RatingMark.rottenTomatoes,
            value: '${r.rottenTomatoes!.round()}%',
          ),
        if (r.rottenTomatoesAudience != null)
          _Badge(
            mark: _RatingMark.rottenTomatoesAudience,
            value: '${r.rottenTomatoesAudience!.round()}%',
          ),
        if (r.metacritic != null) _MetascoreBadge(r.metacritic!),
        if (r.letterboxd != null)
          _Badge(
            mark: _RatingMark.letterboxd,
            value: r.letterboxd!.toStringAsFixed(1),
          ),
        if (r.trakt != null)
          _Badge(mark: _RatingMark.trakt, value: '${r.trakt!.round()}%'),
      ],
    ];

    final hasBadges = badges.isNotEmpty;
    return AnimatedSize(
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topLeft,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 280),
        opacity: hasBadges ? 1 : 0,
        child: hasBadges
            ? Padding(
                padding: padding,
                child: Wrap(spacing: 10, runSpacing: 10, children: badges),
              )
            // Zero-height, full-width placeholder while loading/empty, so the
            // reveal grows from nothing and leaves no gap when there's none.
            : const SizedBox(width: double.infinity),
      ),
    );
  }
}

/// A source's badge mark: an official brand file when one has been dropped into
/// `assets/ratings/official/`, otherwise the built-in stylized fallback. This
/// lets an operator supply the real (licensed) logos without touching code —
/// see [_BrandMark].
class _RatingMark {
  const _RatingMark._(this.stylized, {this.officialBase, this.height = 18});

  /// The always-available fallback drawn when no official file is present.
  final Widget stylized;

  /// Filename stem under `assets/ratings/official/` to look for (any of a few
  /// extensions). Null for marks that are purely computed (e.g. Metacritic's
  /// colour-banded swatch, which has no single logo).
  final String? officialBase;

  /// Render height for an official raster/vector logo.
  final double height;

  static const imdb = _RatingMark._(_ImdbMark(), officialBase: 'imdb');
  static const rottenTomatoes = _RatingMark._(
    _StylizedSvg('assets/ratings/rt_fresh.svg'),
    officialBase: 'rt_fresh',
  );
  static const rottenTomatoesAudience = _RatingMark._(
    _StylizedSvg('assets/ratings/rt_audience.svg'),
    officialBase: 'rt_audience',
  );
  static const letterboxd = _RatingMark._(
    _StylizedSvg('assets/ratings/letterboxd.svg', height: 12),
    officialBase: 'letterboxd',
    height: 14,
  );
  static const trakt = _RatingMark._(
    _StylizedSvg('assets/ratings/trakt.svg'),
    officialBase: 'trakt',
  );

  Widget build() => officialBase == null
      ? stylized
      : _BrandMark(
          officialBase: officialBase!,
          height: height,
          fallback: stylized,
        );
}

/// Resolves an official brand logo from `assets/ratings/official/<base>.<ext>`
/// if the operator has supplied one, falling back to the stylized [fallback]
/// until then. The lookup runs once per base and is cached, so this is cheap on
/// rebuild. Supported drop-in formats: `.svg`, `.png`, `.webp`.
class _BrandMark extends StatelessWidget {
  const _BrandMark({
    required this.officialBase,
    required this.height,
    required this.fallback,
  });

  final String officialBase;
  final double height;
  final Widget fallback;

  static const _dir = 'assets/ratings/official';
  static final Map<String, Future<String?>> _resolved = {};

  /// Returns the first existing official asset path for [base], or null. Probes
  /// the bundle (via [rootBundle]) for each candidate extension once, memoized.
  static Future<String?> _find(String base) {
    return _resolved.putIfAbsent(base, () async {
      for (final ext in const ['svg', 'png', 'webp']) {
        final path = '$_dir/$base.$ext';
        try {
          await rootBundle.load(path);
          return path;
        } catch (_) {
          // Not bundled — try the next extension.
        }
      }
      return null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String?>(
      future: _find(officialBase),
      builder: (context, snap) {
        final path = snap.data;
        if (path == null) return fallback;
        return path.endsWith('.svg')
            ? SvgPicture.asset(path, height: height)
            : Image.asset(
                path,
                height: height,
                errorBuilder: (_, _, _) => fallback,
              );
      },
    );
  }
}

/// One source's badge: its mark, then the score, inside the app's glass pill.
class _Badge extends StatelessWidget {
  const _Badge({required this.mark, required this.value});

  final _RatingMark mark;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: VixeoSpace.glassFill,
        border: Border.all(color: VixeoSpace.glassBorder),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          mark.build(),
          const SizedBox(width: 7),
          Text(
            value,
            style: const TextStyle(
              color: VixeoColors.textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

/// A bundled stylized SVG fallback mark.
class _StylizedSvg extends StatelessWidget {
  const _StylizedSvg(this.asset, {this.height = 18});

  final String asset;
  final double height;

  @override
  Widget build(BuildContext context) => SvgPicture.asset(asset, height: height);
}

/// IMDb's yellow wordmark chip.
class _ImdbMark extends StatelessWidget {
  const _ImdbMark();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      decoration: BoxDecoration(
        color: const Color(0xFFF5C518),
        borderRadius: BorderRadius.circular(3),
      ),
      child: const Text(
        'IMDb',
        style: TextStyle(
          color: Color(0xFF000000),
          fontSize: 11,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.2,
          height: 1.15,
        ),
      ),
    );
  }
}

/// Metacritic's Metascore box: the score sits *inside* a rounded square tinted
/// by band (green ≥61, yellow 40–60, red <40) — the way Metacritic actually
/// presents it — rather than a bare colour swatch next to a separate number.
/// Rendered as its own badge (not via [_Badge]) so the score isn't duplicated.
class _MetascoreBadge extends StatelessWidget {
  const _MetascoreBadge(this.score);

  final double score;

  @override
  Widget build(BuildContext context) {
    final c = score >= 61
        ? const Color(0xFF00CE7A)
        : score >= 40
        ? const Color(0xFFFFBD3F)
        : const Color(0xFFFF6874);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: VixeoSpace.glassFill,
        border: Border.all(color: VixeoSpace.glassBorder),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 27,
            height: 27,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: c,
              borderRadius: BorderRadius.circular(5),
            ),
            child: Text(
              '${score.round()}',
              style: const TextStyle(
                // Dark ink reads on all three bands (Metacritic's own style).
                color: Color(0xFF08110C),
                fontSize: 15,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
