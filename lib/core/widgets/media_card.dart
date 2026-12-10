import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../../features/auth/auth_controller.dart';
import '../../services/jellyfin_service.dart';
import '../motion.dart';
import '../theme/app_theme.dart';
import '../util/pixels.dart';

/// Vixeo's signature tile. A rounded poster (or 16:9 thumb) that, when its
/// row's keyboard selector lands on it, lifts with a soft shadow, gains an
/// aurora-gradient ring, and slides up a scrim revealing the title + a thin
/// meta line. Clean by default so a wall of them reads as artwork, not chrome.
/// Selection is driven entirely from the parent (keyboard); the card itself is
/// inert to the mouse.
class MediaCard extends ConsumerWidget {
  const MediaCard({
    super.key,
    required this.item,
    required this.width,
    required this.onTap,
    this.landscape = false,
    this.selected = false,
  });

  final BaseItemDto item;
  final double width;
  final bool landscape;
  final VoidCallback onTap;

  /// Keyboard-driven highlight from the owning row.
  final bool selected;

  /// The artwork URL a card would load for [item] at [width], so rows can
  /// pre-cache the exact same image ahead of scrolling. Landscape rows prefer
  /// the thumb/backdrop; posters use the primary art.
  ///
  /// [pixelRatio] is the *effective* device-pixel ratio for the current layout
  /// (see `effectivePixelRatio` in `core/util/pixels.dart`), so Jellyfin is
  /// asked for the image at its true on-screen size — not the ~2×-inflated size
  /// the raw TV device-pixel ratio would imply. Callers must pass the same value
  /// they use for `memCacheWidth`, and warmers must pass the same value the card
  /// uses, or the cache keys won't match.
  static String? imageUrlFor(
    JellyfinService service,
    BaseItemDto item, {
    required double width,
    required bool landscape,
    required double pixelRatio,
  }) {
    final id = item.id;
    if (id == null) return null;
    final maxWidth = (width * pixelRatio).round();
    if (landscape) {
      final tag = item.backdropImageTags?.isNotEmpty == true
          ? item.backdropImageTags!.first
          : item.imageTags?['Thumb'];
      return service.imageUrl(
        id,
        type: tag != null && item.backdropImageTags?.isNotEmpty == true
            ? 'Backdrop'
            : (item.imageTags?['Thumb'] != null ? 'Thumb' : 'Primary'),
        tag: tag ?? item.imageTags?['Primary'],
        maxWidth: maxWidth,
      );
    }
    return service.imageUrl(
      id,
      type: 'Primary',
      tag: item.imageTags?['Primary'],
      maxWidth: maxWidth,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final service = ref.read(jellyfinServiceProvider);
    final active = selected;

    final aspect = landscape ? 16 / 9 : 2 / 3;

    // True on-screen pixel size, so the image is fetched and decoded at exactly
    // what's painted (not the ~2×-inflated size the raw TV dpr would give). One
    // value drives both the URL and the decode width so their cache keys agree.
    final pr = effectivePixelRatio(context);
    final cachePx = (width * pr).round();
    final url = imageUrlFor(
      service,
      item,
      width: width,
      landscape: landscape,
      pixelRatio: pr,
    );
    final progress = _progress(item);
    final title = landscape && item.type == BaseItemKind.episode
        ? (item.seriesName ?? item.name ?? '')
        : (item.name ?? '');
    final sub = _subtitle(item);

    // "New episodes" corner badge (aurora): shown only while a series is a
    // *recent* addition — either the series itself or a fresh batch of episodes
    // landed in the last couple of weeks — so it's a temporary marker, not a
    // permanent count of anything left unwatched.
    final newCount = _newEpisodeCount(item);

    return GestureDetector(
      onTap: onTap,
      child: AnimatedScale(
        scale: active ? VixeoMotion.selectedScale : 1.0,
        duration: VixeoMotion.step,
        curve: VixeoMotion.standard,
        child: SizedBox(
          width: width,
          child: AspectRatio(
            aspectRatio: aspect,
            child: AnimatedContainer(
              duration: VixeoMotion.step,
              curve: VixeoMotion.standard,
              padding: EdgeInsets.all(active ? VixeoSpace.ringWidth : 0),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(
                  VixeoSpace.cardRadius + VixeoSpace.ringWidth,
                ),
                color: active ? VixeoColors.ring : null,
                boxShadow: active ? VixeoFocus.ringShadow : null,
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
                        // No cross-fade: on a memory-cache hit (a card scrolling
                        // back into view, or a tab returning) the bitmap is
                        // already decoded and must paint in the same frame, the
                        // way Glide/Fresco do on the big TV apps — a fade here is
                        // exactly the "posters fade in and out" we're removing.
                        fadeInDuration: Duration.zero,
                        fadeOutDuration: Duration.zero,
                        placeholder: (_, _) =>
                            const ColoredBox(color: VixeoColors.surfaceHigh),
                        errorWidget: (_, _, _) =>
                            _Fallback(title: title, subtitle: sub),
                      )
                    else
                      // No artwork: the title (and meta line) are the tile, so
                      // they stay permanently visible rather than riding the
                      // selection highlight like a poster card's would.
                      _Fallback(title: title, subtitle: sub),

                    // Resume progress: a rounded, inset pill near the bottom
                    // edge (like the Google TV cards) rather than a full-bleed
                    // bar welded to the frame.
                    if (progress != null)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: ResumeBar(progress: progress),
                      ),

                    // "New episodes" count, top-right, in the aurora accent.
                    if (newCount != null)
                      Positioned(
                        top: 0,
                        right: 0,
                        child: _NewCountBadge(count: newCount),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The unplayed-episode count to badge, but only for series whose newest
  /// media arrived recently (a new series, or new episodes added to an existing
  /// one). Returns null once the addition ages out or nothing's left unwatched,
  /// so the badge is temporary rather than a standing "you have unwatched" mark.
  static const _newWindow = Duration(days: 14);
  int? _newEpisodeCount(BaseItemDto item) {
    if (item.type != BaseItemKind.series) return null;
    final added = item.dateLastMediaAdded ?? item.dateCreated;
    if (added == null) return null;
    if (DateTime.now().difference(added.toLocal()) > _newWindow) return null;
    final unplayed = item.userData?.unplayedItemCount ?? 0;
    return unplayed > 0 ? unplayed : null;
  }

  double? _progress(BaseItemDto item) {
    final pct = item.userData?.playedPercentage;
    if (pct != null && pct > 0 && pct < 100) return pct / 100.0;
    return null;
  }

  String? _subtitle(BaseItemDto item) {
    if (item.type == BaseItemKind.episode) {
      final s = item.parentIndexNumber, e = item.indexNumber;
      if (s != null && e != null) return 'S$s · E$e';
    }
    final year = item.productionYear;
    return year?.toString();
  }
}

/// A resume/duration bar as a rounded, inset pill sitting just above the bottom
/// edge of a card — the treatment used across the app's poster, episode, and
/// continue-watching tiles. Caller positions it (typically full-width, bottom).
class ResumeBar extends StatelessWidget {
  const ResumeBar({
    super.key,
    required this.progress,
    this.margin = const EdgeInsets.fromLTRB(12, 0, 12, 10),
  });

  /// 0..1 watched fraction.
  final double progress;
  final EdgeInsets margin;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: margin,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: LinearProgressIndicator(
          value: progress.clamp(0.0, 1.0),
          minHeight: 5,
          // Opaque track. A translucent one (the old Colors.black54) let the
          // artwork show through the unwatched remainder, so the bar read as a
          // stray grey smear across the bottom of the card rather than as a
          // progress track.
          backgroundColor: const Color(0xFF2A3042),
          valueColor: const AlwaysStoppedAnimation(VixeoColors.auroraEnd),
        ),
      ),
    );
  }
}

/// A small aurora corner badge showing a series' unplayed-episode count.
class _NewCountBadge extends StatelessWidget {
  const _NewCountBadge({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: const BoxDecoration(
        gradient: VixeoColors.aurora,
        borderRadius: BorderRadius.only(
          topRight: Radius.circular(VixeoSpace.cardRadius),
          bottomLeft: Radius.circular(12),
        ),
      ),
      child: Text(
        '$count',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 15,
          fontWeight: FontWeight.w800,
          height: 1.0,
        ),
      ),
    );
  }
}

class _Fallback extends StatelessWidget {
  const _Fallback({required this.title, this.subtitle});
  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: VixeoColors.surfaceHigh,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            maxLines: 3,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: VixeoColors.textSecondary,
              fontWeight: FontWeight.w600,
              fontSize: 17,
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(
              subtitle!,
              maxLines: 1,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: VixeoColors.textSecondary,
                fontSize: 15,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
