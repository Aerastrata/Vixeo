import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/util/pixels.dart';
import '../../../core/widgets/glass.dart';
import '../../../core/widgets/hero_billboard.dart';
import '../discover_actions.dart';
import '../discover_controller.dart';
import '../discover_item.dart';
import 'discover_hover_hero.dart';
import 'tmdb_title.dart';

/// Lets the Discover screen's key handler step the spotlight, the way Home
/// steps its [HeroBillboard] through a [SpotlightController].
class DiscoverSpotlightController {
  _DiscoverSpotlightState? _state;

  void next() => _state?._userAdvance(1);
  void previous() => _state?._userAdvance(-1);
}

/// Discover's resting hero: the same full-screen spotlight Home opens on —
/// [SpotlightStage]'s backdrop, scrims, copy block and dots — rotating through
/// TMDB titles, with Request (or where the request has got to) and More Info
/// where Home has Play and More Info.
class DiscoverSpotlight extends ConsumerStatefulWidget {
  const DiscoverSpotlight({
    super.key,
    required this.items,
    required this.onPrimary,
    required this.onInfo,
    required this.contentBottomInset,
    this.controller,
    this.focusedButton,
    this.onCurrentChanged,
  });

  final List<DiscoverItem> items;
  final ValueChanged<DiscoverItem> onPrimary;
  final ValueChanged<DiscoverItem> onInfo;
  final double contentBottomInset;
  final DiscoverSpotlightController? controller;

  /// 0 = the primary button, 1 = More Info, null = the keyboard is elsewhere.
  final int? focusedButton;
  final ValueChanged<DiscoverItem>? onCurrentChanged;

  @override
  ConsumerState<DiscoverSpotlight> createState() => _DiscoverSpotlightState();
}

class _DiscoverSpotlightState extends ConsumerState<DiscoverSpotlight> {
  int _index = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    widget.controller?._state = this;
    _arm();
    _notifyCurrent();
    WidgetsBinding.instance.addPostFrameCallback((_) => _warm());
  }

  @override
  void didUpdateWidget(covariant DiscoverSpotlight old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, widget.controller)) {
      if (identical(old.controller?._state, this)) {
        old.controller?._state = null;
      }
      widget.controller?._state = this;
    }
    if (_index >= widget.items.length) _index = 0;
  }

  @override
  void dispose() {
    if (identical(widget.controller?._state, this)) {
      widget.controller?._state = null;
    }
    _timer?.cancel();
    super.dispose();
  }

  /// The same nine-second dwell as Home's spotlight.
  void _arm() {
    _timer?.cancel();
    if (widget.items.length <= 1) return;
    _timer = Timer.periodic(const Duration(seconds: 9), (_) {
      if (mounted) _goTo((_index + 1) % widget.items.length);
    });
  }

  void _userAdvance(int dir) {
    final len = widget.items.length;
    if (len <= 1) return;
    _goTo((_index + dir + len) % len);
    _arm();
  }

  void _goTo(int i) {
    if (i == _index) return;
    setState(() => _index = i);
    _notifyCurrent();
    _warm();
  }

  void _notifyCurrent() {
    final cb = widget.onCurrentChanged;
    if (cb == null || widget.items.isEmpty) return;
    final item = widget.items[_index.clamp(0, widget.items.length - 1)];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) cb(item);
    });
  }

  /// Has the next slide's art and logotype decoded before it's due, so the
  /// cross-fade lands on finished art rather than loading in under it.
  void _warm() {
    if (!mounted || widget.items.length < 2) return;
    final next = widget.items[(_index + 1) % widget.items.length];
    warmDiscoverLogo(ref, context, next);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final item = widget.items[_index.clamp(0, widget.items.length - 1)];
    final tag = item.tagWithLocalOverride(ref.watch(requestedTmdbIdsProvider));
    // A title already in the library reads "Available" here and its press
    // opens the library's own page, where Play lives — this hero only has the
    // TMDB record, not the Jellyfin item a player needs.
    final (icon, label) = discoverPrimaryAction(tag);
    final size = MediaQuery.sizeOf(context);
    return SpotlightStage(
      // The full-size original, decoded down to the screen. TMDB's w1280 is
      // the widest *fixed* rendition, and this hero fills the whole 1920 canvas
      // (which HWC then scales to 4K), so w1280 was being stretched 1.5x and
      // read as soft next to Home's billboard. `original` is often 4K, but
      // decodeWidth caps the decoded bitmap at the screen width (1920 here,
      // ~8 MB) — the cache cost is the screen's, not the source's.
      backdropUrl: item.backdropUrlFull ?? item.backdropUrl(width: 1280),
      decodeWidth: backdropDecodeWidth(context, size),
      itemCount: widget.items.length,
      index: _index,
      onSelect: (i) {
        _goTo(i);
        _arm();
      },
      contentBottomInset: widget.contentBottomInset,
      info: Column(
        // Keyed by title so a rotation swaps the block whole, rather than
        // the logo of one title sitting over the copy of the next.
        key: ValueKey(item.tmdbId),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TmdbTitle(
            mediaType: item.mediaType,
            tmdbId: item.tmdbId,
            title: item.title,
            height: 190,
            maxWidth: 480,
            textStyle: const TextStyle(
              color: Colors.white,
              fontSize: 82,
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
          const SizedBox(height: 22),
          DiscoverMetaLine(item: item),
          if (item.overview != null && item.overview!.isNotEmpty) ...[
            const SizedBox(height: 18),
            Text(
              item.overview!,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 23,
                height: 1.5,
                shadows: [Shadow(color: Colors.black87, blurRadius: 12)],
              ),
            ),
          ],
          const SizedBox(height: 28),
          Row(
            children: [
              AuroraButton(
                label: label,
                icon: icon,
                focused: widget.focusedButton == 0,
                onPressed: () => widget.onPrimary(item),
              ),
              const SizedBox(width: 14),
              GhostButton(
                label: 'More Info',
                icon: Icons.info_outline_rounded,
                focused: widget.focusedButton == 1,
                onPressed: () => widget.onInfo(item),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
