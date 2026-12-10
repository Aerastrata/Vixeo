import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/util/pixels.dart';
import '../discover_item.dart';

/// A portrait poster tile for a Seerr discover result, styled to match Vixeo's
/// library [MediaCard]: clean by default, lifting with an aurora-gradient ring
/// on hover *or* when the row's keyboard selector lands on it. A quiet glass
/// status chip sits in the top-left corner — the reworked tag system (request
/// stands out in the aurora gradient; everything else is a frosted chip).
class DiscoverCard extends StatefulWidget {
  const DiscoverCard({
    super.key,
    required this.item,
    this.width = 150,
    this.onTap,
    this.tag,
    this.selected = false,
  });

  final DiscoverItem item;
  final double width;
  final VoidCallback? onTap;

  /// Overrides [DiscoverItem.tag] — used to reflect a request made earlier
  /// this session before Seerr's own data has caught up. Falls back to
  /// `item.tag` when null.
  final DiscoverTag? tag;

  /// Keyboard-driven highlight from the owning row, same as [MediaCard].
  final bool selected;

  @override
  State<DiscoverCard> createState() => _DiscoverCardState();
}

class _DiscoverCardState extends State<DiscoverCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final url = item.posterUrl();
    final pr = effectivePixelRatio(context);
    final active = _hover || widget.selected;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: active ? 1.05 : 1.0,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          child: SizedBox(
            width: widget.width,
            child: AspectRatio(
              aspectRatio: 2 / 3,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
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
                          memCacheWidth: (widget.width * pr).round(),
                          // No fade: warmed art (see _PosterRowView) paints
                          // straight from cache, so a fade only reads as a
                          // "loading in" flash.
                          fadeInDuration: Duration.zero,
                          placeholderFadeInDuration: Duration.zero,
                          placeholder: (_, _) =>
                              const ColoredBox(color: VixeoColors.surfaceHigh),
                          errorWidget: (_, _, _) => _Fallback(
                            title: item.title,
                            subtitle: _year(item),
                          ),
                        )
                      else
                        // No poster: title (and year) are the tile, shown
                        // permanently rather than only on hover/selection.
                        _Fallback(title: item.title, subtitle: _year(item)),
                      Positioned(
                        top: 8,
                        left: 8,
                        child: _TagChip(widget.tag ?? item.tag),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Vixeo's reworked discover status chip. `request` is the actionable one, so
/// it wears the full aurora gradient; the rest are frosted glass chips that sit
/// back against the artwork. `available` is intentionally unlabeled — just a
/// small match-green check so owned titles read at a glance without shouting.
class _TagChip extends StatelessWidget {
  const _TagChip(this.tag);

  final DiscoverTag tag;

  @override
  Widget build(BuildContext context) {
    switch (tag) {
      case DiscoverTag.available:
        return const _IconDot(
          icon: Icons.check_rounded,
          color: VixeoColors.match,
        );
      case DiscoverTag.request:
        return const _Pill(
          label: 'Request',
          icon: Icons.add_rounded,
          gradient: VixeoColors.aurora,
        );
      case DiscoverTag.comingSoon:
        return const _Pill(
          label: 'Soon',
          icon: Icons.schedule_rounded,
          tint: VixeoColors.auroraMid,
        );
      case DiscoverTag.pending:
        return const _Pill(
          label: 'Pending',
          icon: Icons.downloading_rounded,
          tint: VixeoColors.auroraEnd,
        );
    }
  }
}

/// A small frosted pill. With [gradient] it fills with the aurora sweep (the
/// request CTA); otherwise it's translucent glass with a [tint]ed icon.
class _Pill extends StatelessWidget {
  const _Pill({
    required this.label,
    required this.icon,
    this.gradient,
    this.tint,
  });

  final String label;
  final IconData icon;
  final Gradient? gradient;
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final solid = gradient != null;
    final iconColor = solid ? Colors.white : (tint ?? Colors.white);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        gradient: gradient,
        color: solid ? null : const Color(0xCC0B0E16),
        borderRadius: BorderRadius.circular(VixeoSpace.pill),
        border: solid
            ? null
            : Border.all(color: VixeoSpace.glassBorder, width: 1),
        boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 8)],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: iconColor),
          const SizedBox(width: 4),
          Text(
            label,
            style: const TextStyle(
              fontSize: 15,
              color: Colors.white,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

/// A bare circular chip carrying just an icon — used for the quiet
/// "available" state where a word would be noise.
class _IconDot extends StatelessWidget {
  const _IconDot({required this.icon, required this.color});

  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: const Color(0xCC0B0E16),
        shape: BoxShape.circle,
        border: Border.all(color: VixeoSpace.glassBorder, width: 1),
        boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 8)],
      ),
      child: Icon(icon, size: 14, color: color),
    );
  }
}

String? _year(DiscoverItem item) => item.releaseDate?.year.toString();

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
