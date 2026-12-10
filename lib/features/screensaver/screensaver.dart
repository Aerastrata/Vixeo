import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/aurora_backdrop.dart';
import '../../core/widgets/title_logo.dart';
import '../../services/seerr_service.dart';
import '../../services/tmdb_service.dart';
import '../auth/auth_controller.dart';
import '../discover/discover_item.dart';

/// Set to true by the player while a video is *actively playing*, so the idle
/// screensaver never draws an opaque overlay over a running movie. A paused
/// player leaves this false on purpose: after the idle timeout the screensaver
/// then covers the frozen frame, sparing the panel from burn-in.
final videoPlayingProvider = StateProvider<bool>((_) => false);

/// How long the app sits without any remote/pointer input before Vixeo's own
/// screensaver fades in. Google's system daydream is suppressed natively (the
/// activity holds FLAG_KEEP_SCREEN_ON), so this is the only screensaver the box
/// ever shows.
const Duration kScreensaverIdle = Duration(minutes: 3);

/// Wraps the whole app, watches for user activity, and fades in a full-screen
/// screensaver ([_ScreensaverView]) once the box has been idle for
/// [kScreensaverIdle]. Any key or pointer event wakes it again.
class IdleScreensaver extends ConsumerStatefulWidget {
  const IdleScreensaver({
    super.key,
    required this.child,
    this.idle = kScreensaverIdle,
  });

  final Widget child;
  final Duration idle;

  @override
  ConsumerState<IdleScreensaver> createState() => _IdleScreensaverState();
}

class _IdleScreensaverState extends ConsumerState<IdleScreensaver> {
  Timer? _timer;
  bool _showing = false;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    _resetTimer();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _timer?.cancel();
    super.dispose();
  }

  /// Global key hook: every remote/keyboard press flows through here before the
  /// app sees it. While the screensaver is up we swallow the first key (it just
  /// wakes, it shouldn't also move focus underneath); otherwise we let the key
  /// through and treat it as activity.
  bool _onKey(KeyEvent event) {
    if (_showing) {
      if (event is KeyDownEvent) _wake();
      return true;
    }
    _resetTimer();
    return false;
  }

  void _onPointer(PointerEvent _) {
    if (_showing) {
      _wake();
    } else {
      _resetTimer();
    }
  }

  void _resetTimer() {
    _timer?.cancel();
    _timer = Timer(widget.idle, _maybeShow);
  }

  void _maybeShow() {
    if (!mounted || _showing) return;
    // Never cover an actively-playing video; try again later instead.
    if (ref.read(videoPlayingProvider)) {
      _resetTimer();
      return;
    }
    setState(() => _showing = true);
  }

  void _wake() {
    if (!mounted) return;
    if (_showing) setState(() => _showing = false);
    _resetTimer();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointer,
      onPointerMove: _onPointer,
      onPointerHover: _onPointer,
      onPointerSignal: _onPointer,
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          // Fade the screensaver in/out over the whole app.
          IgnorePointer(
            ignoring: !_showing,
            child: AnimatedOpacity(
              opacity: _showing ? 1 : 0,
              duration: const Duration(milliseconds: 700),
              child: _showing
                  ? const _ScreensaverView()
                  : const SizedBox.shrink(),
            ),
          ),
        ],
      ),
    );
  }
}

/// One card in the screensaver's rotation: a backdrop, the title's own logo
/// artwork (or its name when it has none), and the line underneath saying *why*
/// it's on screen — when new episodes land, that it just arrived, or, for
/// anything without news attached, its genres.
@immutable
class ScreensaverSlide {
  const ScreensaverSlide({
    required this.backdropUrl,
    required this.title,
    required this.kicker,
    this.logoUrl,
    this.tmdbLogo,
    this.fromLibrary = true,
  });

  /// Whether the art comes off the Jellyfin server rather than TMDB. Library
  /// art is on the LAN and its logo url is known up front; a requested title's
  /// backdrop is a public CDN fetch and its logo needs a TMDB lookup *before*
  /// the image request even starts. That difference is invisible mid-rotation
  /// — every slide gets a 14s head start from the one before it — but it
  /// decides what the *opening* card can be (see the hoist in [_buildSlides]).
  final bool fromLibrary;

  final String backdropUrl;
  final String title;
  final String kicker;

  /// A logo we already know the URL of — Jellyfin serves one per item.
  final String? logoUrl;

  /// A TMDB title whose logo the caption looks up for itself. Deliberately not
  /// resolved up front: the rotation must never wait on TMDB, which is exactly
  /// what blocked it before.
  final ({String mediaType, int tmdbId})? tmdbLogo;
}

/// What put a slide in the rotation, which decides its kicker line.
enum _SlideKind { comingSoon, newArrival, popular }

/// The screensaver's rotation: what's coming, what just landed, and what's
/// worth watching — interleaved so consecutive cards aren't all the same kind,
/// rather than the random library sweep this used to be. Auto-disposed, so it
/// re-rolls the next time the screensaver mounts.
final screensaverSlidesProvider =
    FutureProvider.autoDispose<List<ScreensaverSlide>>((ref) async {
      try {
        return await _buildSlides(ref);
      } catch (e, st) {
        // A thrown provider is an AsyncError, which the view can only render as an
        // empty rotation — i.e. a black screen. Say so out loud instead.
        debugPrint('[Vixeo] screensaver failed: $e\n$st');
        return const <ScreensaverSlide>[];
      }
    });

Future<List<ScreensaverSlide>> _buildSlides(Ref ref) async {
  final service = ref.read(jellyfinServiceProvider);
  if (!service.isAuthenticated) {
    // No session — sitting on the profile picker, say. There's no library to
    // advertise, so the view falls back to the branded canvas.
    debugPrint('[Vixeo] screensaver: no session, nothing to rotate');
    return const <ScreensaverSlide>[];
  }
  final client = service.client;
  final userId = service.userId;
  const fields = [ItemFields.genres, ItemFields.dateCreated];
  const kinds = [BaseItemKind.movie, BaseItemKind.series];

  /// Nothing here is allowed to hang the screensaver: every call is bounded and
  /// every failure degrades to an empty bucket. A blank screen is the one
  /// outcome worse than a thin rotation.
  Future<List<T>> guard<T>(Future<List<T>> Function() run) async {
    try {
      return await run().timeout(const Duration(seconds: 8));
    } catch (e) {
      debugPrint('[Vixeo] screensaver bucket failed: $e');
      return <T>[];
    }
  }

  Future<List<BaseItemDto>> sorted(ItemSortBy by, {int limit = 24}) {
    return guard(() async {
      final res = await client.getItemsApi().getItems(
        userId: userId,
        recursive: true,
        includeItemTypes: kinds,
        sortBy: [by],
        sortOrder: const [SortOrder.descending],
        fields: fields,
        limit: limit,
      );
      return res.data?.items?.toList() ?? const <BaseItemDto>[];
    });
  }

  // Older servers (or a user without the permission) just lose this bucket.
  Future<List<BaseItemDto>> upcomingEpisodes() {
    return guard(() async {
      final res = await client.getTvShowsApi().getUpcomingEpisodes(
        userId: userId,
        limit: 12,
        fields: fields,
      );
      return res.data?.items?.toList() ?? const <BaseItemDto>[];
    });
  }

  /// Titles that have actually been *requested* through Seerr and haven't
  /// landed yet — not Seerr's general "upcoming" catalogue, which is full of
  /// things nobody here asked for.
  Future<List<DiscoverItem>> requested() {
    return guard(() async {
      if (!ref.read(seerrAvailableProvider)) return <DiscoverItem>[];
      final all = await ref.read(seerrServiceProvider).getRecentRequests();
      // Requested but not out yet — the state the app already badges "Coming
      // Soon". A request that's merely downloading isn't news worth a card.
      return all
          .where((i) => !i.inLibrary && i.tag == DiscoverTag.comingSoon)
          .toList();
    });
  }

  final requests = requested();
  final buckets = await Future.wait([
    upcomingEpisodes(),
    sorted(ItemSortBy.dateCreated),
    sorted(ItemSortBy.communityRating, limit: 30),
  ]);

  // Only call something a new arrival while it actually is one.
  final freshSince = DateTime.now().subtract(const Duration(days: 60));
  final arrivals = buckets[1]
      .where((i) => (i.dateCreated ?? DateTime(1970)).isAfter(freshSince))
      .toList();

  final seen = <String>{};
  List<ScreensaverSlide> slidesFor(List<BaseItemDto> items, _SlideKind kind) {
    final out = <ScreensaverSlide>[];
    for (final item in items) {
      // An episode's art belongs to its series — that's what we're advertising.
      final isEpisode = item.type == BaseItemKind.episode;
      final artId = isEpisode ? item.seriesId : item.id;
      final tags = isEpisode
          ? item.parentBackdropImageTags
          : item.backdropImageTags;
      final tag = (tags?.isNotEmpty ?? false) ? tags!.first : null;
      if (artId == null || tag == null || !seen.add(artId)) continue;
      out.add(
        ScreensaverSlide(
          backdropUrl: service.imageUrl(
            artId,
            type: 'Backdrop',
            tag: tag,
            maxWidth: 1920,
            quality: 90,
          ),
          // No tag for the logo: an episode doesn't carry its series' image tags,
          // and a missing logo simply 404s into the title-text fallback.
          logoUrl: service.imageUrl(artId, type: 'Logo', maxWidth: 720),
          title: (isEpisode ? item.seriesName : item.name) ?? '',
          // A title with nothing to say for itself still shows; it just gets no
          // caption line rather than being dropped from the rotation.
          kicker: _kickerFor(item, kind),
        ),
      );
    }
    return out;
  }

  // What's been asked for and is on its way, then the next episodes of shows
  // already in the library — both are things arriving on *this* server.
  final requestedItems = [
    for (final item in await requests)
      if (seen.add('tmdb:${item.tmdbId}')) item,
  ];
  final coming = [
    for (final item in requestedItems)
      if (_requestSlide(item) case final ScreensaverSlide slide) slide,
    ...slidesFor(buckets[0], _SlideKind.comingSoon),
  ];
  final fresh = slidesFor(arrivals, _SlideKind.newArrival);
  final popular = slidesFor(buckets[2], _SlideKind.popular);

  // Round-robin the three buckets so the rotation keeps changing character.
  final mixed = <ScreensaverSlide>[];
  for (var i = 0; mixed.length < 30; i++) {
    var added = false;
    for (final bucket in [coming, fresh, popular]) {
      if (i < bucket.length) {
        mixed.add(bucket[i]);
        added = true;
      }
    }
    if (!added) break;
  }
  // Open on something that's actually in the library. The round-robin above
  // starts with the `coming` bucket, so the very first card was always a Seerr
  // request — a TMDB backdrop plus a logo that needs a TMDB round trip before
  // its image request can even begin. Every other slide is warmed a full hold
  // ahead by the one before it, but the first has nobody to warm it, so it was
  // the one card guaranteed to arrive cold: "Coming Soon" in plain type over a
  // backdrop still loading. A library slide opens instantly instead — the art
  // is on the LAN and its logo url is already known.
  final opener = mixed.indexWhere((s) => s.fromLibrary);
  if (opener > 0) mixed.insert(0, mixed.removeAt(opener));

  debugPrint(
    '[Vixeo] screensaver: ${coming.length} coming, '
    '${fresh.length} new, ${popular.length} popular '
    '(raw ${buckets[0].length}/${buckets[1].length}/${buckets[2].length}); '
    'opens on ${mixed.isEmpty ? "nothing" : (mixed.first.fromLibrary ? "library" : "request — no library slide available")}',
  );
  if (mixed.isNotEmpty) return mixed;

  // Nothing qualified (a brand-new or tiny library): fall back to a random
  // sweep so the screensaver still has something to show.
  final random = slidesFor(
    await sorted(ItemSortBy.random, limit: 40),
    _SlideKind.popular,
  );
  debugPrint('[Vixeo] screensaver: fell back to ${random.length} random');
  return random;
}

/// A requested title as a slide. TMDB gives us a backdrop but no logo artwork,
/// so these fall back to the name in type. Null when there's no backdrop to
/// show — a card with no art isn't worth a slot.
ScreensaverSlide? _requestSlide(DiscoverItem item) {
  final backdrop = item.backdropUrlFull;
  if (backdrop == null) return null;
  return ScreensaverSlide(
    backdropUrl: backdrop,
    // Seerr carries no logo art; the caption asks TMDB for it as it draws.
    tmdbLogo: (mediaType: item.mediaType, tmdbId: item.tmdbId),
    title: item.title,
    kicker: _airing(item.releaseDate) ?? 'Coming Soon',
    fromLibrary: false,
  );
}

/// The line under the title: news if there is any, genres otherwise.
String _kickerFor(BaseItemDto item, _SlideKind kind) {
  switch (kind) {
    case _SlideKind.comingSoon:
      final season = item.parentIndexNumber;
      final head = (season != null && item.indexNumber == 1)
          ? 'Season $season'
          : 'New Episodes';
      final when = _airing(item.premiereDate);
      return when == null ? head : '$head $when';
    case _SlideKind.newArrival:
      return item.type == BaseItemKind.series ? 'New Season' : 'New Arrival';
    case _SlideKind.popular:
      return _genreLine(item);
  }
}

const _weekdays = [
  'Monday', 'Tuesday', 'Wednesday', 'Thursday',
  'Friday', 'Saturday', 'Sunday', //
];
const _monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July',
  'August', 'September', 'October', 'November', 'December', //
];

/// "Coming Friday" inside the week, "Coming March 14" beyond it, and nothing
/// at all for a date that has already passed.
String? _airing(DateTime? date) {
  if (date == null) return null;
  final now = DateTime.now();
  final days = date.difference(now).inHours / 24;
  if (days < 0) return null;
  if (days < 7) return 'Coming ${_weekdays[date.weekday - 1]}';
  return 'Coming ${_monthNames[date.month - 1]} ${date.day}';
}

/// Up to three genres, the way a streaming card reads them.
String _genreLine(BaseItemDto item) {
  final genres =
      item.genres?.where((g) => g.trim().isNotEmpty).toList() ?? const [];
  if (genres.isEmpty) return '';
  return genres.take(3).join(' • ');
}

/// The screensaver itself: a slow crossfade through the rotation, each card
/// captioned with its logo and news line, with the clock parked out of the way
/// in the opposite corner. Falls back to the branded canvas when there's no art
/// (offline, empty library, or still loading).
class _ScreensaverView extends ConsumerStatefulWidget {
  const _ScreensaverView();

  @override
  ConsumerState<_ScreensaverView> createState() => _ScreensaverViewState();
}

class _ScreensaverViewState extends ConsumerState<_ScreensaverView> {
  static const Duration _hold = Duration(seconds: 14);

  Timer? _advance;
  int _index = 0;
  bool _warmedOpening = false;

  @override
  void initState() {
    super.initState();
    _advance = Timer.periodic(_hold, (_) => _next());
  }

  @override
  void dispose() {
    _advance?.cancel();
    _unpinExcept(const {});
    super.dispose();
  }

  List<ScreensaverSlide> get _slides =>
      ref.read(screensaverSlidesProvider).asData?.value ??
      const <ScreensaverSlide>[];

  void _next() {
    final slides = _slides;
    if (slides.length < 2 || !mounted) return;
    setState(() => _index = (_index + 1) % slides.length);
    // Warm the slide after this one — a whole hold's worth of head start.
    final next = slides[(_index + 1) % slides.length];
    _warm(next);
    // Only the visible slide and the one queued behind it stay pinned.
    _unpinExcept({slides[_index].backdropUrl, next.backdropUrl});
  }

  /// Resolve and decode everything a slide needs *before* it reaches the
  /// screen: the backdrop, and the logo — including the TMDB lookup, which is a
  /// network round trip in its own right. Without this the logotype lands after
  /// the slide and visibly replaces the title text.
  /// Backdrops held alive by an active listener, keyed by url.
  ///
  /// precacheImage alone wasn't enough. A full-screen backdrop decodes to
  /// 1920x1080x4 ≈ 8.3MB, and measured on this box the image cache oscillates
  /// between ~17MB and ~27MB of its 32MB cap holding only 3-7 entries — so in
  /// the 14s between warming a slide and showing it the warm was routinely
  /// evicted (7 entries / 28.8MB down to 3 / 16.9MB inside one hold). It then
  /// re-decoded on display, and CachedNetworkImage only skips its 400ms fade on
  /// a *memory* hit, which is what read as the slide visibly fetching.
  ///
  /// An image with a live listener is exempt from that eviction, so the two
  /// that matter — the slide on screen and the one queued behind it — are
  /// pinned rather than merely cached. The rest are released as the rotation
  /// moves on, so this holds ~17MB rather than a growing pile.
  final Map<String, ({ImageStream stream, ImageStreamListener listener})>
  _pinned = {};

  void _pin(String url) {
    if (_pinned.containsKey(url)) return;
    final stream = CachedNetworkImageProvider(
      url,
      maxWidth: 1920,
    ).resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener((_, _) {}, onError: (_, _) {});
    stream.addListener(listener);
    _pinned[url] = (stream: stream, listener: listener);
  }

  /// Release every pin except the urls still in play.
  void _unpinExcept(Set<String> keep) {
    for (final url in _pinned.keys.toList()) {
      if (keep.contains(url)) continue;
      final held = _pinned.remove(url);
      held?.stream.removeListener(held.listener);
    }
  }

  Future<void> _warm(ScreensaverSlide slide) async {
    if (!mounted) return;
    _pin(slide.backdropUrl);

    var logo = slide.logoUrl;
    final tmdb = slide.tmdbLogo;
    if (logo == null && tmdb != null) {
      // Reading `.future` is fine here — this is a widget, not a provider
      // build, which is what deadlocked when slides resolved logos up front.
      logo = await ref.read(tmdbAnyLogoProvider(tmdb).future);
    }
    if (!mounted || logo == null) return;

    // SVG needs warming through flutter_svg's own cache, not Flutter's image
    // cache. This used to bail out on `.svg` entirely — and since
    // tmdbAnyLogoProvider deliberately accepts SVG, that meant most *request*
    // titles were never warmed at all. SvgPicture then fetched and parsed at
    // draw time, and its placeholderBuilder is the fallback, so the slide
    // opened on the plain name and swapped to the logotype a beat later.
    //
    // SvgLoader.loadBytes populates the same cache SvgPicture.network reads,
    // under the same key, so the picture is ready on its first frame.
    if (logo.toLowerCase().endsWith('.svg')) {
      SvgNetworkLoader(logo).loadBytes(null).then((_) {}, onError: (_, _) {});
      return;
    }

    // Raster logos get pinned like the backdrop rather than merely precached,
    // for the same reason: a warm that gets evicted inside the hold is a warm
    // that did nothing.
    _pin(logo);
  }

  @override
  Widget build(BuildContext context) {
    final slides =
        ref.watch(screensaverSlidesProvider).asData?.value ??
        const <ScreensaverSlide>[];
    final slide = slides.isEmpty ? null : slides[_index % slides.length];
    // The first card can't be warmed by the one before it, so warm the opening
    // pair the moment the rotation arrives.
    if (!_warmedOpening && slides.isNotEmpty) {
      _warmedOpening = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _warm(slides.first);
        if (slides.length > 1) _warm(slides[1]);
      });
    }

    // The screensaver renders in MaterialApp.builder, *above* the Navigator and
    // its Material, so there's no DefaultTextStyle in scope: every Text falls
    // back to Flutter's "missing style" — a yellow double underline, set in the
    // platform font instead of ours. Put the app's own back.
    return DefaultTextStyle(
      style: const TextStyle(
        fontFamily: AppTheme.fontFamily,
        color: VixeoColors.textPrimary,
        decoration: TextDecoration.none,
      ),
      child: ColoredBox(
        color: VixeoColors.canvas,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Nothing to show — still loading, or offline with an empty rotation.
            // The branded canvas at least reads as deliberate; a bare black field
            // with a watermark floating in it reads as broken.
            if (slide == null) const AuroraBackdrop(),
            if (slide != null)
              // A straight crossfade — no pan or zoom. The card holds still and
              // the next one simply takes its place.
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 500),
                child: _Backdrop(
                  key: ValueKey(slide.backdropUrl),
                  url: slide.backdropUrl,
                ),
              ),
            // Shadow up from the bottom edge, so the title block and the
            // watermark keep their contrast over bright art.
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [
                    Color(0xF7000000),
                    Color(0xB3000000),
                    Color(0x00000000),
                  ],
                  stops: [0.0, 0.34, 0.72],
                ),
              ),
            ),
            if (slide != null) _SlideCaption(slide: slide),
            const _Watermark(),
          ],
        ),
      ),
    );
  }
}

/// One backdrop, held still and filling the screen.
class _Backdrop extends StatelessWidget {
  const _Backdrop({super.key, required this.url});

  final String url;

  @override
  Widget build(BuildContext context) {
    // AnimatedSwitcher lays its children out in a *loose* Stack, so an image
    // left to its own devices takes its intrinsic size and sits centred: a
    // 1280-wide TMDB backdrop filled only the middle of a 1920 screen, while
    // Jellyfin art happened to fill it because we ask for exactly 1920. Expand
    // first, then cover.
    return SizedBox.expand(
      child: CachedNetworkImage(
        imageUrl: url,
        fit: BoxFit.cover,
        fadeInDuration: const Duration(milliseconds: 400),
        maxWidthDiskCache: 1920,
        placeholder: (_, _) => const ColoredBox(color: VixeoColors.canvas),
        errorWidget: (_, _, _) => const ColoredBox(color: VixeoColors.canvas),
      ),
    );
  }
}

/// The title's logo (or its name) with the news line beneath, bottom-left.
class _SlideCaption extends ConsumerWidget {
  const _SlideCaption({required this.slide});

  final ScreensaverSlide slide;

  static const _shadow = [Shadow(blurRadius: 18, color: Color(0xCC000000))];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // A TMDB title looks its logo up here rather than up front, so a slow
    // lookup delays nothing: the name shows, and the logotype replaces it if
    // and when it arrives.
    final tmdb = slide.tmdbLogo;
    final logoUrl =
        slide.logoUrl ??
        (tmdb == null
            ? null
            : ref.watch(tmdbAnyLogoProvider(tmdb)).asData?.value);
    final maxLogoWidth = MediaQuery.sizeOf(context).width * 0.55;

    final name = Text(
      slide.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        fontSize: 92,
        fontWeight: FontWeight.w800,
        height: 1.05,
        color: Color(0xFFFFFFFF),
        shadows: _shadow,
      ),
    );

    return Positioned(
      left: 84,
      right: 84,
      bottom: 78,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxLogoWidth),
            // Jellyfin logos are PNG; TMDB's are a mix of PNG and SVG. Either
            // way, no logo means the title in type.
            child: TitleLogo(url: logoUrl, height: 240, fallback: name),
          ),
          if (slide.kicker.isNotEmpty) ...[
            const SizedBox(height: 18),
            Text(
              slide.kicker,
              style: const TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.2,
                color: Color(0xF2FFFFFF),
                shadows: _shadow,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The Vixeo wordmark, sitting where a streaming service puts its own.
class _Watermark extends StatelessWidget {
  const _Watermark();

  @override
  Widget build(BuildContext context) {
    // The wordmark itself, the way a service signs the corner of its art. The
    // Q alone is for places too small for the full lockup.
    return const Positioned(
      right: 84,
      bottom: 78,
      child: Image(
        // The watermark cut: brand colour, with a soft dark glow baked into the
        // asset so it holds over a bright frame as well as a dark one.
        image: AssetImage('assets/branding/vixeo_wordmark_watermark.png'),
        height: 74,
        filterQuality: FilterQuality.medium,
        isAntiAlias: true,
      ),
    );
  }
}
