import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../../features/auth/auth_controller.dart';
import '../../features/detail/detail_controller.dart';
import '../../features/detail/media_meta.dart';
import '../../services/jellyfin_service.dart';
import '../theme/app_theme.dart';
import '../util/letterbox_detector.dart';
import '../util/pixels.dart';
import 'glass.dart';

/// How far right the spotlight artwork is nudged, as a fraction of the hero's
/// width. Counters the centre-weighted composition of TMDB/Jellyfin backdrops
/// so the subject sits clear of the title column, the way HBO Max's bespoke key
/// art does. Raise it to push the art further right; the scale that keeps the
/// left edge covered follows automatically.
const double _kArtShift = 0.05;

/// Height of the spotlight: a tall stage held just short of the full viewport
/// so the next poster row peeks through at the bottom. Shared with the home
/// screen so it can tell when the hero has scrolled out of view.
double heroBillboardHeight(BuildContext context) {
  final h = MediaQuery.sizeOf(context).height;
  return (h - 150).clamp(360.0, h);
}

/// Height of the shorter hover-preview pane that replaces the spotlight while
/// the user is browsing the poster rows.
double hoverPreviewHeight(BuildContext context) =>
    (MediaQuery.sizeOf(context).height * 0.5).clamp(460.0, 680.0);

/// The backdrop image width the hover preview renders at. The panel is only
/// ~two-thirds of the width and sits behind an info block and feathers, so a
/// full 4K key-art request is pure download latency for no visible gain — this
/// caps it to a size that decodes in a blink so the art is ready almost
/// immediately when a poster takes focus.
const int kHoverBackdropWidth = 1280;

/// Resolves the backdrop URL the hover preview shows for [item]. Shared by the
/// preview widget and the home screen's neighbour-warming so a precache hits
/// the *exact* cache entry the widget later reads. Episodes borrow the series'
/// backdrop. Returns null when the item has no usable art.
String? hoverBackdropUrl(JellyfinService service, BaseItemDto item) {
  final id = item.id;
  if (id == null) return null;
  final isEpisode = item.type == BaseItemKind.episode;
  String? backdropId = id;
  var backdropTag = item.backdropImageTags?.isNotEmpty == true
      ? item.backdropImageTags!.first
      : null;
  if (isEpisode &&
      backdropTag == null &&
      item.parentBackdropImageTags?.isNotEmpty == true) {
    backdropId = item.parentBackdropItemId;
    backdropTag = item.parentBackdropImageTags!.first;
  }
  if (backdropId == null) return null;
  return service.imageUrl(
    backdropId,
    type: backdropTag != null ? 'Backdrop' : 'Primary',
    tag: backdropTag ?? item.imageTags?['Primary'],
    maxWidth: kHoverBackdropWidth,
    quality: 85,
  );
}

/// Precaches [item]'s hover backdrop (right-sized, [kHoverBackdropWidth]) into
/// the image cache so it's already decoded when a poster takes focus. Errors
/// are swallowed — a missing backdrop just falls back to the surface color.
Future<void> warmHoverBackdrop(
  BuildContext context,
  JellyfinService service,
  BaseItemDto item,
) async {
  final url = hoverBackdropUrl(service, item);
  if (url == null) return;
  try {
    await precacheImage(
      CachedNetworkImageProvider(url, maxWidth: kHoverBackdropWidth),
      context,
    );
  } catch (_) {}
}

/// Imperative handle for nudging the spotlight to the next/previous item from
/// outside the widget (e.g. the home screen's keyboard nav). Attach it to a
/// [HeroBillboard] via its `controller` argument.
class SpotlightController {
  _HeroBillboardState? _state;

  void _attach(_HeroBillboardState s) => _state = s;
  void _detach(_HeroBillboardState s) {
    if (identical(_state, s)) _state = null;
  }

  /// Advance to the next spotlight item (wraps).
  void next() => _state?._userAdvance(1);

  /// Step back to the previous spotlight item (wraps).
  void previous() => _state?._userAdvance(-1);
}

/// Vixeo's editorial hero: a tall backdrop that, a beat after a title appears,
/// fades a muted trailer in behind the floating glass info panel (logo/title,
/// meta, overview, Play + More Info). Trailers are resolved through the
/// YouTube link TMDB gave the server. Rotates through [items] with a slow cross-fade
/// and a row of selectable dots.
class HeroBillboard extends ConsumerStatefulWidget {
  const HeroBillboard({
    super.key,
    required this.items,
    required this.onPlay,
    required this.onInfo,
    this.active,
    this.focusedButton,
    this.onCurrentChanged,
    this.controller,
    this.contentBottomInset = 80,
  });

  final List<BaseItemDto> items;
  final ValueChanged<BaseItemDto> onPlay;
  final ValueChanged<BaseItemDto> onInfo;

  /// Distance from the bottom of the (now full-screen) hero to the info block
  /// and dots, so they clear the poster row peeking over the bottom.
  final double contentBottomInset;

  /// Optional handle for driving item changes from outside (keyboard nav).
  final SpotlightController? controller;

  /// Gates trailer playback: when this reports false (hero scrolled out of
  /// view) the trailer pauses. Null means always active.
  final ValueListenable<bool>? active;

  /// Which action button the keyboard is on (0 = Play, 1 = More Info), or null
  /// when the hero doesn't hold the keyboard selection.
  final int? focusedButton;

  /// Fires with the spotlight item whenever it rotates, so a parent can act on
  /// the currently-shown title (e.g. keyboard Play/Info).
  final ValueChanged<BaseItemDto>? onCurrentChanged;

  @override
  ConsumerState<HeroBillboard> createState() => _HeroBillboardState();
}

class _HeroBillboardState extends ConsumerState<HeroBillboard> {
  int _index = 0;
  Timer? _timer;

  /// Bumped every time the spotlight item changes; async trailer resolution
  /// checks it so a slow lookup for a previous item can't hijack the stage.
  // The full-screen spotlight always plays with sound.

  /// True while a trailer lookup for the current item is in flight (from the
  /// network resolve through to the first decoded frame). The auto-rotate
  /// holds while this is set so slow lookups — animated titles with no
  /// explicit trailer often need several candidate probes — get a chance to
  /// finish instead of the carousel sliding past them. [_resolveStartedAt]
  /// caps the hold so a genuinely stuck lookup can't freeze rotation.

  /// Extra crop-zoom for the current trailer. Defaults to unzoomed so nothing
  /// is needlessly cropped (e.g. a corner studio watermark); it's set to the
  /// measured crop ([_measureTrailerZoom]) in the same frame the trailer is
  /// revealed, only rising above 1.0 when real baked-in bars were found.

  /// Timer sampling frames late in trailer playback to spot the brightness
  /// jump that marks the start of a baked-in outro/endscreen, so playback can
  /// be cut right there instead of riding a generic fixed offset that's
  /// either too early (cuts off real trailer content) or too late (still
  /// shows a beat of "subscribe" cards). The fixed cutoff in [_onPosition]
  /// stays in place regardless as an unconditional safety net.

  /// The item whose title/logo is safe to show in the info panel. When the
  /// incoming item has logo art, that image is precached before this flips,
  /// so the panel only ever shows the final, correctly positioned title —
  /// the backdrop crossfades immediately regardless, since that never
  /// reflows and looks fine mid-load.
  BaseItemDto? _readyItem;
  int _displayToken = 0;

  @override
  void initState() {
    super.initState();
    widget.active?.addListener(_onActiveChanged);
    widget.controller?._attach(this);
    _arm();
    _notifyCurrent();
    _resolveDisplay(widget.items[_index.clamp(0, widget.items.length - 1)]);
    WidgetsBinding.instance.addPostFrameCallback((_) => _warmBackdrops());
  }

  /// Precaches the current and next spotlight backdrops at the same URL the
  /// build uses, so the full-res art is already decoded when it's shown — both
  /// on first paint and as the carousel rotates — instead of loading in visibly
  /// after the crossfade starts.
  void _warmBackdrops() {
    if (!mounted) return;
    final len = widget.items.length;
    if (len == 0) return;
    final cur = _index.clamp(0, len - 1);
    _precacheBackdrop(widget.items[cur]);
    if (len > 1) _precacheBackdrop(widget.items[(cur + 1) % len]);
  }

  void _precacheBackdrop(BaseItemDto item) {
    final id = item.id;
    if (id == null) return;
    final service = ref.read(jellyfinServiceProvider);
    final backdropTag = item.backdropImageTags?.isNotEmpty == true
        ? item.backdropImageTags!.first
        : null;
    final size = MediaQuery.sizeOf(context);
    final targetWidth = backdropDecodeWidth(context, size);
    final url = service.imageUrl(
      id,
      type: backdropTag != null ? 'Backdrop' : 'Primary',
      tag: backdropTag ?? item.imageTags?['Primary'],
      maxWidth: targetWidth,
      quality: 95,
    );
    precacheImage(
      CachedNetworkImageProvider(url, maxWidth: targetWidth),
      context,
    ).catchError((_) {});
  }

  /// Precaches the item's logo (if any) before letting the info panel show
  /// it, so titles never flash as plain text before the branded art pops in
  /// and reflows the panel.
  Future<void> _resolveDisplay(BaseItemDto item) async {
    final token = ++_displayToken;
    final id = item.id;
    final logoTag = item.imageTags?['Logo'];
    final needsLogo = id != null && logoTag != null;

    if (!needsLogo) {
      if (mounted && token == _displayToken) setState(() => _readyItem = item);
      return;
    }

    final service = ref.read(jellyfinServiceProvider);
    final logoUrl = service.imageUrl(
      id,
      type: 'Logo',
      tag: logoTag,
      maxWidth: 800,
    );
    try {
      await precacheImage(CachedNetworkImageProvider(logoUrl), context);
    } catch (_) {
      // No logo art available — the panel falls back to the plain title,
      // which is still the correct final state.
    }
    if (!mounted || token != _displayToken) return;
    setState(() => _readyItem = item);
  }

  @override
  void didUpdateWidget(covariant HeroBillboard old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, widget.controller)) {
      old.controller?._detach(this);
      widget.controller?._attach(this);
    }
  }

  /// Step the spotlight by [dir] (+1 next, -1 previous), wrapping. Resets the
  /// auto-rotate timer so manual nav feels deliberate.
  void _userAdvance(int dir) {
    final len = widget.items.length;
    if (len <= 1) return;
    _select((_index + dir + len) % len);
  }

  /// Report the currently-shown spotlight item to the parent (post-frame so it
  /// never fires mid-build).
  void _notifyCurrent() {
    final cb = widget.onCurrentChanged;
    if (cb == null) return;
    final item = widget.items[_index.clamp(0, widget.items.length - 1)];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) cb(item);
    });
  }

  void _arm() {
    _timer?.cancel();
    if (widget.items.length <= 1) return;
    _timer = Timer.periodic(const Duration(seconds: 9), (_) {
      if (!mounted) return;
      _goTo((_index + 1) % widget.items.length);
    });
  }

  void _select(int i) {
    _goTo(i);
    _arm();
  }

  void _goTo(int i) {
    if (i == _index) return;
    setState(() => _index = i);
    _notifyCurrent();
    _resolveDisplay(widget.items[i]);
  }

  void _onActiveChanged() {
    if (!mounted) return;
    // Nothing to start or stop any more — the spotlight is art only. Kept so
    // the listener wiring stays symmetric with dispose().
  }

  @override
  void dispose() {
    widget.active?.removeListener(_onActiveChanged);
    widget.controller?._detach(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    // The backdrop/trailer track the live rotation index and crossfade
    // immediately — that never reflows, so there's nothing to gate. The info
    // panel instead shows whichever item is confirmed ready (falling back to
    // the current one before its first resolve completes), so its title/logo
    // never flashes and reflows mid-load.
    final currentItem = widget.items[_index.clamp(0, widget.items.length - 1)];
    // The info panel only renders once the item's logo art is precached
    // (_readyItem set), so its title never appears as plain text and then swaps
    // to the logo. Until then only the backdrop shows — nothing to reflow.
    final displayItem = _readyItem;
    final service = ref.read(jellyfinServiceProvider);
    final id = currentItem.id;

    final backdropTag = currentItem.backdropImageTags?.isNotEmpty == true
        ? currentItem.backdropImageTags!.first
        : null;
    // Full-screen art, sized against the image cache rather than the panel —
    // see [backdropDecodeWidth] for why a 4K decode is the wrong trade here.
    final targetWidth = backdropDecodeWidth(context, size);
    final backdropUrl = (id != null)
        ? service.imageUrl(
            id,
            type: backdropTag != null ? 'Backdrop' : 'Primary',
            tag: backdropTag ?? currentItem.imageTags?['Primary'],
            maxWidth: targetWidth,
            quality: 95,
          )
        : null;
    final logoTag = displayItem?.imageTags?['Logo'];
    final logoUrl = (displayItem?.id != null && logoTag != null)
        ? service.imageUrl(
            displayItem!.id!,
            type: 'Logo',
            tag: logoTag,
            maxWidth: 800,
          )
        : null;

    return SpotlightStage(
      backdropUrl: backdropUrl,
      decodeWidth: targetWidth,
      itemCount: widget.items.length,
      index: _index,
      onSelect: _select,
      contentBottomInset: widget.contentBottomInset,
      // Only shown once the logo art is ready so the title never flashes and
      // reflows.
      info: displayItem == null
          ? null
          : _InfoPanel(
              item: displayItem,
              logoUrl: logoUrl,
              focusedButton: widget.focusedButton,
              onPlay: () => widget.onPlay(displayItem),
              onInfo: () => widget.onInfo(displayItem),
            ),
    );
  }
}

/// The spotlight's stage, without any opinion about where its titles come
/// from: a full-bleed backdrop that cross-fades as the slide changes, the left
/// and bottom scrims, a copy block at the first poster column, and the row of
/// dots. [HeroBillboard] drives it with library items; Discover's spotlight
/// drives it with TMDB titles, so the two read as the same hero.
class SpotlightStage extends StatelessWidget {
  const SpotlightStage({
    super.key,
    required this.backdropUrl,
    required this.decodeWidth,
    required this.itemCount,
    required this.index,
    required this.onSelect,
    required this.contentBottomInset,
    this.info,
  });

  final String? backdropUrl;
  final int decodeWidth;
  final int itemCount;
  final int index;
  final ValueChanged<int> onSelect;
  final double contentBottomInset;

  /// The copy block — title, meta, overview, actions. Null holds the slot
  /// empty, which is how a title whose logo is still decoding waits.
  final Widget? info;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final backdropUrl = this.backdropUrl;
    final targetWidth = decodeWidth;
    return SizedBox.expand(
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Full-bleed backdrop, cross-faded as the spotlight rotates.
          // No scale/crop on the backdrop — it's key art that fills via
          // BoxFit.cover, and the old letterbox-crop zoom mis-fired on some
          // titles (e.g. Lucky), animating a jarring zoom.
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 600),
            child: backdropUrl == null
                ? const ColoredBox(
                    key: ValueKey('empty'),
                    color: VixeoColors.surfaceHigh,
                  )
                // SizedBox.expand forces the image to fill the hero box: the
                // AnimatedSwitcher's default layout constrains children
                // loosely and centers them, so without this the backdrop
                // would only be as wide as its decoded pixels and sit centered
                // with dark side bars whenever the window is wider than the
                // decode (or the source art is narrower than 4K).
                : SizedBox.expand(
                    key: ValueKey(backdropUrl),
                    // Nudge the art right so its centre of interest clears the
                    // title column. HBO gets this for free — their key art is
                    // composed with the subject right of centre — but TMDB /
                    // Jellyfin backdrops are centre-weighted, which parks the
                    // subject directly behind the text. Scaling by 2× the shift
                    // about the top edge means the translate can never expose a
                    // gap on the left, and anchoring the scale to topCenter
                    // keeps heads in frame rather than cropping them.
                    child: FractionalTranslation(
                      translation: const Offset(_kArtShift, 0),
                      child: Transform.scale(
                        scale: 1 + _kArtShift * 2,
                        alignment: Alignment.topCenter,
                        child: CachedNetworkImage(
                          imageUrl: backdropUrl,
                          fit: BoxFit.cover,
                          alignment: Alignment.topCenter,
                          filterQuality: FilterQuality.low,
                          memCacheWidth: targetWidth,
                          fadeInDuration: const Duration(milliseconds: 400),
                        ),
                      ),
                    ),
                  ),
          ),
          // Left scrim so the title text stays readable over the artwork.
          // Measured off HBO Max's hero, which runs an almost perfectly linear
          // ramp from ~0.75 alpha at the left edge to nothing by ~56% across —
          // it never reaches full black, so the art stays legible even directly
          // behind the copy. The old ramp peaked at 0.90 and sat ~0.14 heavier
          // all the way across, which is what was eating the artwork.
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: [
                  Color(0xBF050505),
                  Color(0x5C050505),
                  Color(0x00050505),
                ],
                stops: [0.0, 0.30, 0.56],
              ),
            ),
          ),
          // Bottom scrim → canvas so the hero melts into the rows below. Pushed
          // low so the dark band sits behind the poster row that peeks over the
          // bottom fold, while the art above the posters stays fully clear.
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [
                  Color(0xFF050505),
                  Color(0xCC050505),
                  Color(0x00050505),
                ],
                stops: [0.0, 0.10, 0.26],
              ),
            ),
          ),
          // Info block — aligned with the first poster column (left: 148) and
          // kept narrow so the copy wraps well before the artwork. Only shown
          // once the logo art is ready so the title never flashes/reflows.
          if (info != null)
            Positioned(
              left: 148,
              right: size.width * 0.55,
              bottom: contentBottomInset,
              child: info!,
            ),
          // Spotlight dots.
          if (itemCount > 1)
            Positioned(
              right: 64,
              bottom: contentBottomInset + 4,
              child: Row(
                children: [
                  for (var i = 0; i < itemCount; i++)
                    GestureDetector(
                      onTap: () => onSelect(i),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        margin: const EdgeInsets.only(left: 8),
                        width: i == index ? 26 : 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: i == index
                              ? Colors.white
                              : Colors.white30,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// A single-item hero used as the home screen's top preview pane: it mirrors
/// the spotlight (backdrop art that fades into a muted trailer after a beat),
/// but is driven by whichever poster is currently hovered or keyboard-focused
/// rather than rotating. The art block reads as 16:9 with a 35/65 left
/// gradient so the info stays legible.
class HoverHero extends ConsumerStatefulWidget {
  const HoverHero({
    super.key,
    required this.item,
    required this.onPlay,
    required this.onInfo,
    this.active,
    this.contentBottomInset = 64,
  });

  final BaseItemDto item;
  final ValueChanged<BaseItemDto> onPlay;
  final ValueChanged<BaseItemDto> onInfo;

  /// Pauses the trailer when the pane scrolls out of view. Null = always on.
  final ValueListenable<bool>? active;

  /// Distance the info block sits above the bottom of the (possibly
  /// over-tall) art box. Callers that let the art overflow downward behind
  /// the poster row raise this so the copy stays above the posters.
  final double contentBottomInset;

  @override
  ConsumerState<HoverHero> createState() => _HoverHeroState();
}

class _HoverHeroState extends ConsumerState<HoverHero> {
  /// Bumped whenever the focused item changes so a slow lookup for a previous
  /// poster can't hijack the pane.

  /// Crop-zoom applied to the trailer to hide baked-in letterbox/pillarbox
  /// bars (see [detectLetterboxZoom]). Defaults to 1.0 (no zoom) so clean
  /// trailers are shown untouched; only trailers found to carry real bars are
  /// scaled up — just enough to push the bars off the panel.

  /// The item currently safe to render. When it has logo art, that art is
  /// precached before this is set, so the panel only ever shows the final,
  /// branded title in its final position — never a plain-text stand-in that
  /// pops and reflows once the real art finishes loading.
  BaseItemDto? _readyItem;
  int _displayToken = 0;

  /// See [_HeroBillboardState._trailersOn] — when trailers are off the mpv
  /// [Player] is never created.

  @override
  void initState() {
    super.initState();
    widget.active?.addListener(_onActiveChanged);
    _resolveDisplay(widget.item);
  }

  /// Resolves which item is safe to display: if it carries logo art, that
  /// image is precached first so [_readyItem] only ever flips to a fully
  /// loaded, correctly positioned result. Items with no logo (or whose logo
  /// 404s) fall back to the plain title immediately — that's already the
  /// correct final state, so there's nothing to wait for.
  Future<void> _resolveDisplay(BaseItemDto item) async {
    final token = ++_displayToken;
    final isEpisode = item.type == BaseItemKind.episode;
    final logoId = isEpisode ? item.seriesId : item.id;
    final logoTag = isEpisode ? null : item.imageTags?['Logo'];
    final needsLogo = logoId != null && (isEpisode || logoTag != null);
    final service = ref.read(jellyfinServiceProvider);

    // Warm the backdrop, but do NOT block the reveal on it — the panel must
    // swap the moment focus moves (like Netflix/Bingii), so the title/info are
    // instant and the art cross-fades in behind as it lands. Waiting on the
    // download here is what made browsing feel frozen on the old poster.
    _precacheBackdrop(item);

    if (!needsLogo) {
      if (mounted && token == _displayToken) setState(() => _readyItem = item);
      return;
    }

    final logoUrl = service.imageUrl(
      logoId,
      type: 'Logo',
      tag: logoTag,
      maxWidth: 800,
    );
    try {
      await precacheImage(CachedNetworkImageProvider(logoUrl), context);
    } catch (_) {
      // No logo art available — the panel falls back to the plain title,
      // which is still the correct final state.
    }
    if (!mounted || token != _displayToken) return;
    setState(() => _readyItem = item);
  }

  /// Kicks off a background warm of [item]'s backdrop so it's decoded by the
  /// time the panel paints it — never awaited, so the reveal is never blocked
  /// on the download (see [_resolveDisplay]).
  void _precacheBackdrop(BaseItemDto item) {
    if (!mounted) return;
    warmHoverBackdrop(context, ref.read(jellyfinServiceProvider), item);
  }

  @override
  void didUpdateWidget(covariant HoverHero old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active) {
      old.active?.removeListener(_onActiveChanged);
      widget.active?.addListener(_onActiveChanged);
    }
    if (old.item.id != widget.item.id) _resolveDisplay(widget.item);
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
    final item = _readyItem;
    // Nothing is safe to paint yet (logo art for the focused item is still
    // precaching) — stay blank rather than showing a placeholder that will
    // shortly be replaced and reflowed.
    if (item == null) return const SizedBox.expand();

    final size = MediaQuery.sizeOf(context);
    final service = ref.read(jellyfinServiceProvider);
    final id = item.id;

    // Episodes (continue-watching) borrow the series' art + logo so the banner
    // reads as the show, not a lone still. [hoverBackdropUrl] handles the
    // episode→series backdrop borrowing itself.
    final isEpisode = item.type == BaseItemKind.episode;
    // Right-sized (not 4K) so it loads near-instantly; must match the URL
    // [_precacheBackdrop] warms so this build reads a cache hit.
    final backdropUrl = hoverBackdropUrl(service, item);
    // For episodes the logo lives on the series; request it without a tag and
    // let the info panel fall back to the title if there's no logo art.
    final logoId = isEpisode ? item.seriesId : id;
    final logoTag = isEpisode ? null : item.imageTags?['Logo'];
    final logoUrl = (logoId != null && (isEpisode || logoTag != null))
        ? service.imageUrl(logoId, type: 'Logo', tag: logoTag, maxWidth: 800)
        : null;

    // The art reads as a 16:9 panel tucked into the right corner — the same
    // aspect the trailer fills, so the two share one rectangle and the video
    // never reveals a seam against the still. Its width follows the pane height.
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
                  // Backdrop art. No scale/crop — the old letterbox-zoom
                  // mis-fired on some titles and animated a jarring zoom.
                  //
                  // [gaplessPlayback] is the whole trick here, and replaces an
                  // AnimatedSwitcher that was actively causing the flash: the
                  // switcher retired the outgoing art on its own 400ms timer
                  // whether or not the incoming art was ready, and
                  // CachedNetworkImage skips its own fade on a memory-cache hit
                  // — which this always is, because [warmHoverBackdrop]
                  // precaches the neighbours. So the pane went dark, stalled
                  // ~110ms decoding and uploading the new texture (measured: no
                  // frames rendered at all in that window), then snapped to the
                  // new art in a single frame, +16.6 luma. Holding the last
                  // frame until the next provider resolves removes the hole the
                  // flash was falling into.
                  //
                  // A raw [Image] rather than CachedNetworkImage because only
                  // Image exposes gaplessPlayback; the provider is the same one
                  // [warmHoverBackdrop] warms, so the cache key still matches.
                  ClipRect(
                    child: backdropUrl == null
                        ? const ColoredBox(color: VixeoColors.surfaceHigh)
                        : Image(
                            image: CachedNetworkImageProvider(
                              backdropUrl,
                              maxWidth: kHoverBackdropWidth,
                            ),
                            fit: BoxFit.cover,
                            alignment: Alignment.topCenter,
                            filterQuality: FilterQuality.low,
                            gaplessPlayback: true,
                          ),
                  ),
                  // Left feather — the strongest edge: the art melts fully into
                  // the solid canvas where the info sits. The very left edge
                  // stays opaque (that hard melt is what makes this read as a
                  // floating pane rather than a cropped one), but the mid-ramp
                  // is pulled back to sit closer to the spotlight's lighter
                  // scrim — otherwise the fade visibly stepped heavier the
                  // moment the hero shrank into this pane.
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [
                          Color(0xFF050505),
                          Color(0xA3050505),
                          Color(0x00050505),
                        ],
                        stops: [0.0, 0.26, 0.56],
                      ),
                    ),
                  ),
                  // No right or top feather. This panel's right and top edges
                  // *are* the screen's edges, so those two gradients weren't
                  // blending the art into anything — they just dimmed the
                  // corner of the picture. HBO Max runs its art clean to both
                  // edges and reads noticeably clearer for it. Only the left
                  // (into the solid canvas under the info block) and the bottom
                  // (into the poster rows) have something to melt into.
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
          // kept narrow so the copy wraps before the right-corner art. This is
          // a passive preview: the keyboard selection lives in the posters, so
          // the Play / More Info actions are hidden.
          Positioned(
            left: 148,
            right: size.width * 0.55,
            bottom: widget.contentBottomInset,
            child: _InfoPanel(
              item: item,
              logoUrl: logoUrl,
              showActions: false,
              logoMaxHeight: 135,
              onPlay: () => widget.onPlay(item),
              onInfo: () => widget.onInfo(item),
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoPanel extends ConsumerWidget {
  const _InfoPanel({
    required this.item,
    required this.logoUrl,
    required this.onPlay,
    required this.onInfo,
    this.focusedButton,
    this.showActions = true,
    this.logoMaxHeight = 190,
  });

  final BaseItemDto item;
  final String? logoUrl;
  final VoidCallback onPlay;
  final VoidCallback onInfo;

  /// Cap on the rendered logo height. The shorter hover-preview pane uses a
  /// smaller cap so a tall logo can't push the panel past the pane's top edge
  /// and clip.
  final double logoMaxHeight;

  /// 0 = Play focused, 1 = More Info focused, 2 = Trailer focused, null =
  /// neither (keyboard is elsewhere).
  final int? focusedButton;

  /// Whether to show the Play / More Info row. The row preview pane hides it
  /// since the keyboard selection lives in the posters, not on these buttons.
  final bool showActions;

  /// Series name for episodes (so the banner reads as the show), else the
  /// item's own name.
  String _displayTitle(BaseItemDto item) =>
      (item.type == BaseItemKind.episode
          ? (item.seriesName ?? item.name)
          : item.name) ??
      '';

  Widget _title(BaseItemDto item) => Text(
    _displayTitle(item),
    maxLines: 2,
    overflow: TextOverflow.ellipsis,
    style: const TextStyle(
      color: Colors.white,
      fontSize: 82,
      fontWeight: FontWeight.w800,
      height: 1.02,
      letterSpacing: -1,
      shadows: [
        Shadow(color: Colors.black54, blurRadius: 24, offset: Offset(0, 4)),
      ],
    ),
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final meta = MediaMeta.of(
      item,
      profile: ref.watch(tasteProfileProvider).asData?.value,
    );
    final pct = item.userData?.playedPercentage ?? 0;
    final inProgress = pct > 0 && pct < 100;
    // Episodes (in-progress and next-up) and in-progress movies show the
    // resume readout in place of the generic meta/overview. The progress bar
    // itself only appears when there's something to resume (see _ResumeInfo).
    final isResume = item.type == BaseItemKind.episode || inProgress;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (logoUrl != null)
          Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: logoMaxHeight,
                maxWidth: 480,
              ),
              // A plain Image (not CachedNetworkImage) from the already-warmed
              // provider: the hero precaches the logo before it lets this
              // panel render, so this paints synchronously from cache on the
              // first frame — no placeholder, no fade, no text-then-logo swap
              // and reflow. scaleDown sizes the widget to the logo's own
              // (contained) width so a tall/multi-line logo hugs the left edge
              // instead of sitting inside a full-width box.
              child: Image(
                image: CachedNetworkImageProvider(logoUrl!),
                fit: BoxFit.scaleDown,
                filterQuality: FilterQuality.high,
                alignment: Alignment.centerLeft,
                // The logo art is often missing/transparent; fall back to the
                // title rather than reserving a blank block over the artwork.
                errorBuilder: (_, _, _) => _title(item),
              ),
            ),
          )
        else
          _title(item),
        if (isResume) ...[
          const SizedBox(height: 22),
          _ResumeInfo(item: item, pct: pct),
        ] else ...[
          const SizedBox(height: 22),
          _MetaLine(meta: meta),
          if (item.overview != null) ...[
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
        ],
        if (showActions) ...[
          const SizedBox(height: 28),
          Row(
            children: [
              AuroraButton(
                label: 'Play',
                icon: Icons.play_arrow_rounded,
                focused: focusedButton == 0,
                onPressed: onPlay,
              ),
              const SizedBox(width: 14),
              GhostButton(
                label: 'More Info',
                icon: Icons.info_outline_rounded,
                focused: focusedButton == 1,
                onPressed: onInfo,
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// The continue-watching readout shown in place of the meta/overview: the
/// "Season X · Episode Y" line, a progress bar, and how much is left to watch.
class _ResumeInfo extends ConsumerWidget {
  const _ResumeInfo({required this.item, required this.pct});

  final BaseItemDto item;
  final double pct;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isEpisode = item.type == BaseItemKind.episode;
    final season = item.parentIndexNumber;
    final episode = item.indexNumber;
    final epTitle = item.name;
    final remaining = (100 - pct).round();

    final parts = <String>[
      if (season != null) 'Season $season',
      if (episode != null) 'Episode $episode',
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isEpisode) ...[
          if (parts.isNotEmpty)
            Text(
              parts.join(' · '),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 24,
                fontWeight: FontWeight.w700,
                shadows: [Shadow(color: Colors.black87, blurRadius: 10)],
              ),
            ),
          if (epTitle != null && epTitle.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              epTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: VixeoColors.textSecondary,
                fontSize: 21,
                shadows: [Shadow(color: Colors.black87, blurRadius: 10)],
              ),
            ),
          ],
        ] else
          // Movies keep their year · runtime · rating line above the progress.
          _MetaLine(
            meta: MediaMeta.of(
              item,
              profile: ref.watch(tasteProfileProvider).asData?.value,
            ),
          ),
        // Only a genuinely started episode gets the progress bar + remaining
        // readout; a next-up episode shows just the season/episode line above.
        if (pct > 0 && pct < 100) ...[
          const SizedBox(height: 18),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: pct / 100.0,
                minHeight: 6,
                backgroundColor: Colors.white24,
                valueColor: const AlwaysStoppedAnimation(VixeoColors.auroraEnd),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '$remaining% remaining',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 19,
              fontWeight: FontWeight.w600,
              shadows: [Shadow(color: Colors.black87, blurRadius: 10)],
            ),
          ),
        ],
      ],
    );
  }
}

/// A compact meta line: % match (green), year, rating chip, runtime, and
/// HDR/Dolby chips.
class _MetaLine extends StatelessWidget {
  const _MetaLine({required this.meta});
  final MediaMeta meta;

  @override
  Widget build(BuildContext context) {
    const labelStyle = TextStyle(
      color: Colors.white,
      fontSize: 20,
      fontWeight: FontWeight.w600,
      shadows: [Shadow(color: Colors.black87, blurRadius: 10)],
    );
    return Wrap(
      spacing: 14,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (meta.matchPercent != null)
          Text(
            '${meta.matchPercent}% Match',
            style: const TextStyle(
              color: VixeoColors.match,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
        if (meta.year != null) Text('${meta.year}', style: labelStyle),
        if (meta.officialRating != null) _Chip(meta.officialRating!),
        if (meta.runtime != null) Text(meta.runtime!, style: labelStyle),
        if (meta.resolution != null) _Chip(meta.resolution!),
        if (meta.isDolbyVision) _Chip('DOLBY VISION'),
        if (meta.isHdr) _Chip('HDR'),
        if (meta.isDolby) _Chip('ATMOS'),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip(this.label);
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
          color: Colors.white,
          fontSize: 16,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}
