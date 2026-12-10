import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../core/theme/app_theme.dart';
import '../services/jellyfin_service.dart';

/// Shared pieces of the phone UI. The TV widgets are laid out for a 1920 canvas
/// and steered with a D-pad; these are sized in phone points and driven by
/// touch, in the same look: black canvas, white primary button with black
/// text, cyan only for state, radius-12 corners, no outlines.

/// Horizontal page gutter on phones.
const double kMobileGutter = 16;

/// Card corner radius, matching the TV app's buttons.
const double kMobileRadius = 12;

// ---------------------------------------------------------------- art urls --

/// Poster (2:3) art for [item], fetched at [width] logical points.
String? posterUrl(
  JellyfinService service,
  BaseItemDto item,
  double width,
  double dpr,
) {
  final px = (width * dpr).round();
  // Episodes have no poster of their own: use the series'.
  if (item.type == BaseItemKind.episode && item.seriesId != null) {
    return service.imageUrl(
      item.seriesId!,
      tag: item.seriesPrimaryImageTag,
      maxWidth: px,
    );
  }
  final id = item.id;
  if (id == null) return null;
  return service.imageUrl(id, tag: item.imageTags?['Primary'], maxWidth: px);
}

/// Landscape (16:9) art for [item]: an episode's own still, else a backdrop,
/// else a thumb. Episodes without a still fall back to the series' backdrop.
String? landscapeUrl(
  JellyfinService service,
  BaseItemDto item,
  double width,
  double dpr,
) {
  final px = (width * dpr).round();
  final id = item.id;
  if (id == null) return null;
  if (item.type == BaseItemKind.episode && item.imageTags?['Primary'] != null) {
    return service.imageUrl(id, tag: item.imageTags!['Primary'], maxWidth: px);
  }
  return backdropUrl(service, item, px);
}

/// Full-width backdrop for [item] at [maxWidthPx] physical pixels, borrowing
/// the parent's when the item has none (episodes, seasons).
String? backdropUrl(JellyfinService service, BaseItemDto item, int maxWidthPx) {
  final id = item.id;
  if (id == null) return null;
  final own = item.backdropImageTags;
  if (own != null && own.isNotEmpty) {
    return service.imageUrl(
      id,
      type: 'Backdrop',
      tag: own.first,
      maxWidth: maxWidthPx,
    );
  }
  final parent = item.parentBackdropItemId;
  final parentTags = item.parentBackdropImageTags;
  if (parent != null && parentTags != null && parentTags.isNotEmpty) {
    return service.imageUrl(
      parent,
      type: 'Backdrop',
      tag: parentTags.first,
      maxWidth: maxWidthPx,
    );
  }
  final thumb = item.imageTags?['Thumb'];
  if (thumb != null) {
    return service.imageUrl(
      id,
      type: 'Thumb',
      tag: thumb,
      maxWidth: maxWidthPx,
    );
  }
  return null;
}

/// The title's logo art, or null when it has none (the caller shows text).
String? logoUrl(JellyfinService service, BaseItemDto item, int maxWidthPx) {
  final id = item.id;
  final own = item.imageTags?['Logo'];
  if (id != null && own != null) {
    return service.imageUrl(id, type: 'Logo', tag: own, maxWidth: maxWidthPx);
  }
  final parent = item.parentLogoItemId;
  final parentTag = item.parentLogoImageTag;
  if (parent != null && parentTag != null) {
    return service.imageUrl(
      parent,
      type: 'Logo',
      tag: parentTag,
      maxWidth: maxWidthPx,
    );
  }
  return null;
}

// ------------------------------------------------------------------ labels --

/// "S2 · E5 · Title" for an episode, or the item's own name.
String itemTitle(BaseItemDto item) {
  if (item.type == BaseItemKind.episode) {
    final s = item.parentIndexNumber;
    final e = item.indexNumber;
    final code = [if (s != null) 'S$s', if (e != null) 'E$e'].join(' · ');
    final name = item.name ?? '';
    return code.isEmpty ? name : '$code · $name';
  }
  return item.name ?? '';
}

/// "1h 42m" from Jellyfin ticks, or null.
String? runtimeLabel(int? ticks) {
  if (ticks == null || ticks <= 0) return null;
  final minutes = (ticks / 10000 / 1000 / 60).round();
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return h > 0 ? '${h}h ${m}m' : '${m}m';
}

/// Watched fraction strictly between 0 and 1, or null for no progress bar.
double? progressOf(BaseItemDto item) {
  final p = item.userData?.playedPercentage;
  if (p == null || p <= 0 || p >= 100) return null;
  return p / 100;
}

// ----------------------------------------------------------------- widgets --

/// Network art that fills its box, with a flat surface while it loads.
class MobileArt extends StatelessWidget {
  const MobileArt({super.key, required this.url, this.alignment});

  final String? url;
  final Alignment? alignment;

  @override
  Widget build(BuildContext context) {
    final u = url;
    const blank = ColoredBox(color: VixeoColors.surface);
    if (u == null) return blank;
    return CachedNetworkImage(
      imageUrl: u,
      fit: BoxFit.cover,
      alignment: alignment ?? Alignment.center,
      fadeInDuration: const Duration(milliseconds: 200),
      placeholder: (_, _) => blank,
      errorWidget: (_, _, _) => blank,
    );
  }
}

/// A thin cyan resume bar along the bottom of a card. Cyan because it is
/// state, the one place the look allows colour.
class ProgressBar extends StatelessWidget {
  const ProgressBar({super.key, required this.value});

  final double value;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 3,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: Color(0x66000000)),
          FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: value.clamp(0.0, 1.0),
            child: const ColoredBox(color: VixeoColors.accent),
          ),
        ],
      ),
    );
  }
}

/// The primary action: a white button with black text, the phone's version of
/// the TV's white selector.
class PrimaryButton extends StatelessWidget {
  const PrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.busy = false,
    this.expand = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool busy;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final child = busy
        ? const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2.4,
              color: VixeoColors.onFocus,
            ),
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 22),
                const SizedBox(width: 8),
              ],
              Text(label),
            ],
          );
    final button = FilledButton(
      onPressed: busy ? null : onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: VixeoColors.focusFill,
        foregroundColor: VixeoColors.onFocus,
        disabledBackgroundColor: VixeoColors.focusFill.withValues(alpha: 0.6),
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(horizontal: 22),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(kMobileRadius),
        ),
      ),
      child: child,
    );
    return expand ? SizedBox(width: double.infinity, child: button) : button;
  }
}

/// A secondary action: a translucent fill, no outline.
class SecondaryButton extends StatelessWidget {
  const SecondaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.expand = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final button = FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: VixeoSpace.glassFillStrong,
        foregroundColor: VixeoColors.textPrimary,
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(kMobileRadius),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: 22), const SizedBox(width: 8)],
          Text(label),
        ],
      ),
    );
    return expand ? SizedBox(width: double.infinity, child: button) : button;
  }
}

/// A row heading.
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(kMobileGutter, 0, kMobileGutter, 10),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: VixeoColors.textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// A full-page error with a retry.
class MobileError extends StatelessWidget {
  const MobileError({super.key, required this.message, this.onRetry});

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: VixeoColors.textSecondary),
            ),
            if (onRetry != null) ...[
              const SizedBox(height: 16),
              SecondaryButton(label: 'Try again', onPressed: onRetry),
            ],
          ],
        ),
      ),
    );
  }
}
