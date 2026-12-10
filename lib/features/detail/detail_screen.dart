import 'dart:ui' show lerpDouble;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../../core/util/back_gate.dart';
import '../../core/motion.dart';
import '../../core/theme/app_theme.dart';
import '../../core/util/pixels.dart';
import '../../core/util/transitions.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/media_card.dart';
import '../../core/widgets/media_row.dart';
import '../../core/widgets/ratings_strip.dart';
import '../../services/jellyfin_service.dart';
import '../home/home_controller.dart';
import '../../services/loved_items_store.dart';
import '../../services/trailer_service.dart';
import '../auth/auth_controller.dart';
import '../mylist/my_list_controller.dart';
import '../person/person_screen.dart';
import '../playback/player_screen.dart';
import '../settings/appearance_prefs.dart';
import 'detail_controller.dart';
import 'detail_parts.dart';
import 'info_panel.dart';
import 'media_meta.dart';

/// Vixeo's detail page: a full-bleed backdrop washing into the canvas, with a
/// left-anchored editorial column (logo/title, meta, overview, cast/genres) and
/// a glass action bar. Clean and spacious — the artwork carries the page.
class DetailScreen extends ConsumerWidget {
  const DetailScreen({super.key, required this.itemId, this.placeholder});

  final String itemId;
  final BaseItemDto? placeholder;

  static Route<void> route(String itemId, {BaseItemDto? placeholder}) {
    return vixeoSharedAxisRoute(
      DetailScreen(itemId: itemId, placeholder: placeholder),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(itemDetailProvider(itemId));
    final item = async.asData?.value ?? placeholder;

    // An episode has no page of its own — it *is* its series' page, with the
    // episode's copy in the hero (see [_Body.initialEpisode]). So anything
    // that opens an episode (Continue Watching, search, a deep link) lands on
    // the series page with that episode already picked, instead of a stripped
    // page with no seasons, no tabs and the show's identity missing.
    final seriesId = item?.type == BaseItemKind.episode ? item?.seriesId : null;
    if (item != null && seriesId != null) {
      final seriesAsync = ref.watch(itemDetailProvider(seriesId));
      final series = seriesAsync.asData?.value;
      return Scaffold(
        body: series != null
            ? _Body(item: series, initialEpisode: item)
            : seriesAsync.hasError
            ? _Error(message: '${seriesAsync.error}')
            : const Center(child: VixeoLoader()),
      );
    }

    // No on-screen back affordance: this is a TV surface — Back on the remote
    // (handled in [_BodyState._handleKey]) pops the page.
    return Scaffold(
      body: item != null
          ? _Body(item: item)
          : async.hasError
          ? _Error(message: '${async.error}')
          : const Center(child: VixeoLoader()),
    );
  }
}

/// The page has two states: the resting hero ([details]) and the content
/// browser ([browse]) reached by pressing Down onto the tab bar.
enum _Mode { details, browse }

/// A tab in the bar. Only the ones with content for this item are shown.
enum _Tab { episodes, cast, moreLikeThis, collection }

/// A focusable content row inside the browser, below the tab bar.
enum _ContentRow { seasons, episodes, cast, similar, collection }

/// The two focusable rows of the resting hero. The synopsis is a control in
/// its own right — pressing it opens [InfoPanel] — so the hero needs a
/// vertical axis it never had: Up/Down walk synopsis <-> actions, and only
/// Down *from the actions* still falls through into the browser.
enum _HeroRow { synopsis, actions }

/// The individual, keyboard-selectable slots inside the actions row.
///
/// [rate] and [watched] are *wheels*: Select opens them into a short vertical
/// list of options rather than flipping a value outright. Everything else acts
/// on the press.
enum _ActionSlot { play, restart, rate, watched, favorite, trailer }

/// One stop on a wheel. [value] is the state the option commits — the rating
/// (-1 dislike / 1 like / 2 loved) or the watched flag (0 / 1).
@immutable
class _WheelOption {
  const _WheelOption(this.icon, this.label, this.value);
  final IconData icon;
  final String label;
  final int value;
}

class _Body extends ConsumerStatefulWidget {
  const _Body({required this.item, this.initialEpisode});

  /// The page's subject: a movie, or the *series* — never an episode. An
  /// episode arrives as [initialEpisode] on top of its series.
  final BaseItemDto item;

  /// The episode to open on, when the page was entered from one (Continue
  /// Watching, search). Seeds the season chip, the row's selection and the
  /// hero's copy; Back from here leaves the page rather than stepping to the
  /// series, because the series isn't where the user came from.
  final BaseItemDto? initialEpisode;

  @override
  ConsumerState<_Body> createState() => _BodyState();
}

class _BodyState extends ConsumerState<_Body> {
  final FocusNode _focus = FocusNode(debugLabel: 'DetailBody');

  /// Hero (details) vs the content browser (browse).
  _Mode _mode = _Mode.details;

  /// Which of the hero's two rows the d-pad is on. Starts on the actions —
  /// Play is what the page is for; the synopsis is a step *up* from it.
  _HeroRow _heroRow = _HeroRow.actions;

  /// Which action slot the d-pad is on in the hero.
  int _actionCol = 0;

  /// Whether the "More" drawer is up. It owns the d-pad while open (its own
  /// focus node sits under this one and consumes every direction), so the only
  /// key the page still sees is Back — which closes it.
  bool _infoOpen = false;

  /// Bumped on every open, and used as the drawer's key. Resume is the
  /// drawer's resting state, and it has to be the resting state *every* time
  /// it opens — not just the first. The panel normally unmounts at the end of
  /// its close animation and so resets itself, but reopening inside those
  /// 300ms would reuse the old State and land on whatever section the last
  /// visit had walked down to. A new key rebuilds it from the top.
  int _infoOpens = 0;

  /// The tabs available for this item (computed each build) and which is active.
  List<_Tab> _tabs = const [];
  int _tabIndex = 0;

  /// Browse-mode focus row: 0 = the tab bar, 1.. = the active tab's content
  /// rows (see [_contentRows]).
  int _browseRow = 0;

  int _seasonCol = 0;
  int _episodeCol = 0;
  int _castCol = 0;
  int _similarCol = 0;
  int _collectionCol = 0;

  /// The slot whose wheel is open, and the option sitting in the wheel's own
  /// slot. Null when every button is a plain button again.
  _ActionSlot? _wheel;
  int _wheelIndex = 0;

  /// The episode the page is pinned to, when something has deliberately said
  /// "stay here" — marking an episode watched, which must not walk the hero on
  /// to the next one. Cleared by [_refreshProgress], so returning from the
  /// player still follows the viewer forward.
  String? _pinnedEpisodeId;

  /// The episode the page is describing, resolved every build, or null while
  /// the show is still unstarted. Held so [_handleKey] and the action bar —
  /// which run outside build — describe the same item the hero does. See
  /// [_info] and [featuredEpisodeProvider].
  BaseItemDto? _episode;

  /// Whether [widget.initialEpisode] has been folded into the season/episode
  /// selection yet; that can only happen once those rows have loaded.
  bool _seeded = false;

  /// A deep link onto an episode leads with that episode rather than the
  /// show's Next Up — but only until the user watches something, at which
  /// point the page goes back to following where they actually are.
  bool _followNextUp = true;

  /// Optimistic override of the item's favorite state until the refetch
  /// triggered by [_toggleFavorite] lands.
  bool? _favoriteOverride;

  /// Optimistic watched overrides, id → played, held until the refetch
  /// triggered by [_toggleWatched] lands. Keyed by id because the hero can be
  /// describing either the series/movie or any one of its episodes.
  final Map<String, bool> _playedOverride = {};

  /// Optimistic override of Jellyfin's like/dislike for whatever the hero is
  /// describing, until the refetch triggered by [_setRating] lands. Keyed by
  /// id like [_playedOverride]. A key present with a null value means "rating
  /// cleared" — distinct from no override at all, which falls through to
  /// [BaseItemDto.userData].
  final Map<String, bool?> _likesOverride = {};

  /// Item ids marked "Loved" from the Rate wheel, snapshotted each build from
  /// [lovedItemsProvider]. Jellyfin's own rating has no third tier above
  /// "like" — this is purely local, layered on top of a server-side like (see
  /// [_rating] and [_setRating]).
  Set<String> _lovedIds = const {};

  /// True while a trailer is being resolved, to swallow repeat
  /// presses until the player pushes (or resolution fails).
  bool _loadingTrailer = false;

  /// Freezes the hero copy into a single image for the length of its fade.
  ///
  /// The fade is an opacity *and* a scale, and a scale that changes every
  /// frame defeats the raster cache, so without this each frame re-rendered
  /// the whole block — every line of shadowed copy, the ratings strip, the
  /// action bar — into an offscreen layer. Measured on the Streamer: ~35ms a
  /// frame for the length of the fade, against ~3ms either side of it. With
  /// the snapshot the block is rendered once and the fade just draws a
  /// picture. Live again the moment the copy is fully shown or fully gone.
  final SnapshotController _copySnapshot = SnapshotController();

  /// Freezes the tab content into one image while it scales and fades in or
  /// out with the morph. See the note where it is toggled.
  final SnapshotController _rowsSnapshot = SnapshotController();

  /// True while a series' Play/Resume press is resolving to an episode (Next
  /// Up), to swallow repeat presses until the player pushes.
  bool _loadingPlay = false;

  /// Snapshots of the latest async row data, refreshed every build, so
  /// [_handleKey] (which runs between builds) always sees consistent bounds.
  List<BaseItemDto> _seasons = const [];
  List<BaseItemDto> _episodes = const [];
  List<BaseItemDto> _similar = const [];
  CollectionData? _collection;
  List<BaseItemPerson> _cast = const [];
  String? _lastSeasonId;

  bool get _isFavorite =>
      _favoriteOverride ?? (widget.item.userData?.isFavorite ?? false);

  /// The item the hero describes and the action bar acts on: the active
  /// episode when there is one, otherwise the page's own movie/series.
  BaseItemDto get _info => _episode ?? widget.item;

  bool get _isWatched {
    final item = _info;
    final id = item.id;
    final override = id == null ? null : _playedOverride[id];
    return override ?? (item.userData?.played ?? false);
  }

  /// The server-side like/dislike for whatever the hero is describing, with
  /// [_likesOverride] taking priority while a write is in flight.
  bool? get _likes {
    final id = _info.id;
    if (id != null && _likesOverride.containsKey(id)) {
      return _likesOverride[id];
    }
    return _info.userData?.likes;
  }

  /// -1 dislike, 0 unrated, 1 like, 2 loved. Loved is a like plus the local
  /// [_lovedIds] flag — see [_setRating].
  int get _rating {
    final likes = _likes;
    if (likes == null) return 0;
    if (!likes) return -1;
    return _lovedIds.contains(_info.id) ? 2 : 1;
  }

  /// The active tab, or null when the item has no browsable content at all.
  _Tab? get _activeTab =>
      _tabs.isEmpty ? null : _tabs[_tabIndex.clamp(0, _tabs.length - 1)];

  /// The content rows shown below the tab bar for the active tab, top to
  /// bottom. These are browse rows 1..N (row 0 is the tab bar itself).
  List<_ContentRow> _contentRows() {
    switch (_activeTab) {
      case _Tab.episodes:
        return [
          if (_seasons.length > 1) _ContentRow.seasons,
          _ContentRow.episodes,
        ];
      case _Tab.cast:
        return const [_ContentRow.cast];
      case _Tab.moreLikeThis:
        return const [_ContentRow.similar];
      case _Tab.collection:
        return const [_ContentRow.collection];
      case null:
        return const [];
    }
  }

  /// Whether content row [r] currently owns the d-pad in the browser.
  bool _rowActive(_ContentRow r, List<_ContentRow> rows) {
    final idx = rows.indexOf(r);
    return idx >= 0 && _browseRow == idx + 1;
  }

  void _resetContentCols() {
    _episodeCol = 0;
    _castCol = 0;
    _similarCol = 0;
    _collectionCol = 0;
  }

  @override
  void initState() {
    super.initState();
    _followNextUp = widget.initialEpisode == null;
  }

  @override
  void dispose() {
    _focus.dispose();
    _copySnapshot.dispose();
    _rowsSnapshot.dispose();
    super.dispose();
  }

  Future<void> _toggleFavorite() async {
    final id = widget.item.id;
    if (id == null) return;
    final next = !_isFavorite;
    setState(() => _favoriteOverride = next);
    try {
      await ref.read(jellyfinServiceProvider).setFavorite(id, next);
      ref.invalidate(itemDetailProvider(id));
      ref.invalidate(myListProvider);
    } catch (_) {
      if (!mounted) return;
      setState(() => _favoriteOverride = !next);
    }
  }

  /// Set the watched flag on whatever the hero is describing — the episode
  /// when one is picked, otherwise the movie/series (Jellyfin cascades a
  /// series' played state to its children).
  Future<void> _setWatched(bool next) async {
    final id = _info.id;
    if (id == null) return;
    if (next == _isWatched) return;
    setState(() => _playedOverride[id] = next);
    try {
      await ref.read(jellyfinServiceProvider).setPlayed(id, next);
      ref.invalidate(itemDetailProvider(id));
      ref.invalidate(tasteProfileProvider);
      // Home's banner, Continue Watching and poster bars were loaded before
      // this; without a reload they keep showing the old progress (a finished
      // show still "60% watched") until the app restarts.
      ref.invalidate(homeDataProvider);
      // Deliberately *not* [_refreshProgress]: ticking an episode off moves the
      // show's Next Up, and re-resolving it here walked the hero straight on to
      // the following episode — which is not what marking something watched
      // asks for. Pin the page to what it is describing and refresh only the
      // rows underneath it.
      _pinToCurrent();
    } catch (_) {
      if (!mounted) return;
      setState(() => _playedOverride.remove(id));
    }
  }

  /// Set the Rate wheel's value on whatever the hero is describing: -1
  /// dislike, 0 clear, 1 like, 2 loved. Loved sends a plain like to Jellyfin
  /// (it has no third tier of its own) and remembers the extra step locally
  /// via [lovedItemsProvider] — see [_rating].
  Future<void> _setRating(int value) async {
    final id = _info.id;
    if (id == null) return;
    final likes = switch (value) {
      -1 => false,
      1 || 2 => true,
      _ => null,
    };
    final loved = value == 2;
    final prevLikes = _likes;
    final prevLoved = _lovedIds.contains(id);
    setState(() => _likesOverride[id] = likes);
    ref.read(lovedItemsProvider.notifier).setLoved(id, loved);
    try {
      await ref.read(jellyfinServiceProvider).setRating(id, likes);
      ref.invalidate(itemDetailProvider(id));
      ref.invalidate(tasteProfileProvider);
    } catch (_) {
      if (!mounted) return;
      setState(() => _likesOverride[id] = prevLikes);
      ref.read(lovedItemsProvider.notifier).setLoved(id, prevLoved);
    }
  }

  static BaseItemDto? _findEpisode(List<BaseItemDto> episodes, String id) {
    for (final e in episodes) {
      if (e.id == id) return e;
    }
    return null;
  }

  /// "S2 E4" for an episode, null for anything else.
  static String? _episodeTag(BaseItemDto item) {
    if (item.type != BaseItemKind.episode) return null;
    final season = item.parentIndexNumber;
    final number = item.indexNumber;
    if (season == null || number == null) return null;
    return 'S$season E$number';
  }

  List<_ActionSlot> _actionSlots(bool started) => [
    _ActionSlot.play,
    if (started) _ActionSlot.restart,
    _ActionSlot.rate,
    _ActionSlot.watched,
    _ActionSlot.favorite,
    _ActionSlot.trailer,
  ];

  /// The stops a wheel offers, top to bottom. A wheel opens centred on the
  /// value that is already set, so what sits above and below follows from the
  /// current state: with nothing watched, "Watched" is the option underneath.
  List<_WheelOption> _wheelOptions(_ActionSlot slot) => switch (slot) {
    _ActionSlot.rate => const [
      _WheelOption(Icons.favorite_rounded, 'Loved', 2),
      _WheelOption(Icons.thumb_up_alt_rounded, 'Like', 1),
      _WheelOption(Icons.thumb_down_alt_rounded, 'Dislike', -1),
    ],
    _ActionSlot.watched => const [
      _WheelOption(Icons.check_circle_outline_rounded, 'Unwatched', 0),
      _WheelOption(Icons.check_circle_rounded, 'Watched', 1),
    ],
    _ => const [],
  };

  /// The value a wheel's slot currently holds, in [_WheelOption.value] terms.
  int _wheelValue(_ActionSlot slot) => switch (slot) {
    _ActionSlot.rate => _rating,
    _ActionSlot.watched => _isWatched ? 1 : 0,
    _ => 0,
  };

  void _openWheel(_ActionSlot slot) {
    final options = _wheelOptions(slot);
    if (options.isEmpty) return;
    var at = options.indexWhere((o) => o.value == _wheelValue(slot));
    // Nothing set yet: open on the middle stop, which for Rate is Like — the
    // one the button is really offering, with Loved above and Dislike below.
    if (at < 0) at = options.length ~/ 2;
    setState(() {
      _wheel = slot;
      _wheelIndex = at;
    });
  }

  void _closeWheel() {
    if (_wheel != null) setState(() => _wheel = null);
  }

  /// Take the option under the wheel's slot and shut it. Choosing the value
  /// that is already set clears it — otherwise there would be no way to take a
  /// rating back off.
  void _commitWheel() {
    final slot = _wheel;
    if (slot == null) return;
    final options = _wheelOptions(slot);
    final option = options[_wheelIndex.clamp(0, options.length - 1)];
    setState(() => _wheel = null);
    switch (slot) {
      case _ActionSlot.rate:
        _setRating(_rating == option.value ? 0 : option.value);
      case _ActionSlot.watched:
        final want = option.value == 1;
        if (want != _isWatched) _setWatched(want);
      default:
        break;
    }
  }

  void _open(BaseItemDto item) {
    final id = item.id;
    if (id == null) return;
    // The collection row contains this film, and on a film that is in no
    // collection it is the only thing in it. Pushing the page you are already
    // standing on is never what the press meant.
    if (id == widget.item.id) return;
    Navigator.of(context).push(DetailScreen.route(id, placeholder: item));
  }

  /// A cast member's page: their library titles and the rest of their work.
  void _openPerson(BaseItemPerson person) {
    final id = person.id;
    final name = person.name;
    if (name == null || name.isEmpty) return;
    final tag = person.primaryImageTag;
    Navigator.of(context).push(
      PersonScreen.route(
        jellyfinId: id,
        name: name,
        photoUrl: (id != null && tag != null)
            ? ref
                  .read(jellyfinServiceProvider)
                  .imageUrl(id, type: 'Primary', tag: tag, maxWidth: 264)
            : null,
      ),
    );
  }

  /// Pressing an episode card plays it, the way the Continue Watching row
  /// does. The hero isn't touched on the way in — it re-reads Next Up when the
  /// player pops, so the page comes back describing wherever the user actually
  /// got to, finished or not.
  Future<void> _playEpisode(BaseItemDto episode) async {
    await Navigator.of(context).push(PlayerScreen.route(episode));
    if (!mounted) return;
    _refreshProgress();
  }

  /// Everything [_refreshProgress] refreshes *except* which episode the hero
  /// leads with: the episode row's ticks and resume bars, and the series' own
  /// rolled-up state. The page stays on the episode it is already describing.
  void _pinToCurrent() {
    _followNextUp = false;
    final info = _info;
    if (info.type == BaseItemKind.episode) _pinnedEpisodeId = info.id;
    final seriesId = widget.item.id;
    if (seriesId == null) return;
    ref.invalidate(itemDetailProvider(seriesId));
    final seasonId = _lastSeasonId;
    if (seasonId != null) {
      ref.invalidate(
        episodesProvider((seriesId: seriesId, seasonId: seasonId)),
      );
    }
  }

  /// Re-resolve everything watch progress feeds: which episode the page leads
  /// with, the row's resume bars and watched ticks, and the show's own state.
  void _refreshProgress() {
    _followNextUp = true;
    // Coming back from the player is exactly when the page *should* move on,
    // so whatever pinned it earlier is spent.
    _pinnedEpisodeId = null;
    final seriesId = widget.item.id;
    if (seriesId == null) return;
    ref.invalidate(featuredEpisodeProvider(seriesId));
    ref.invalidate(itemDetailProvider(seriesId));
    final seasonId = _lastSeasonId;
    if (seasonId != null) {
      ref.invalidate(
        episodesProvider((seriesId: seriesId, seasonId: seasonId)),
      );
    }
  }

  void _activateAction(_ActionSlot slot) {
    switch (slot) {
      case _ActionSlot.play:
        _play(fromBeginning: false);
      case _ActionSlot.restart:
        _play(fromBeginning: true);
      case _ActionSlot.rate:
      case _ActionSlot.watched:
        _openWheel(slot);
      case _ActionSlot.favorite:
        _toggleFavorite();
      case _ActionSlot.trailer:
        _playTrailer();
    }
  }

  /// Open the player for this item. Movies and episodes play directly; a
  /// series has no media source of its own (handing its id to the player makes
  /// the server 500 and the screen go black), so it's first resolved to the
  /// episode to play — Next Up: the in-progress episode, else the next
  /// unwatched, else the first.
  Future<void> _play({required bool fromBeginning}) async {
    if (_loadingPlay) return;
    final item = _info;
    if (item.type != BaseItemKind.series) {
      await Navigator.of(
        context,
      ).push(PlayerScreen.route(item, startFromBeginning: fromBeginning));
      if (mounted) _refreshProgress();
      return;
    }
    setState(() => _loadingPlay = true);
    BaseItemDto? episode;
    try {
      episode = await ref
          .read(jellyfinServiceProvider)
          .resolveEpisodeToPlay(item);
    } finally {
      if (mounted) setState(() => _loadingPlay = false);
    }
    if (!mounted) return;
    if (episode == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No episodes available to play.')),
      );
      return;
    }
    await Navigator.of(
      context,
    ).push(PlayerScreen.route(episode, startFromBeginning: fromBeginning));
    if (mounted) _refreshProgress();
  }

  /// Resolves the item's trailer and plays it full-screen with
  /// the normal player OSD — plain contained playback, no letterbox crop.
  Future<void> _playTrailer() async {
    if (_loadingTrailer) return;
    setState(() => _loadingTrailer = true);
    final item = widget.item;
    try {
      final streamUrl = await ref
          .read(trailerServiceProvider)
          .forLibraryItem(item);
      if (!mounted) return;
      if (streamUrl == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No trailer available for this title.')),
        );
        return;
      }
      Navigator.of(context).push(PlayerScreen.trailer(item, streamUrl));
    } finally {
      if (mounted) setState(() => _loadingTrailer = false);
    }
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;

    final isBack =
        key == LogicalKeyboardKey.backspace ||
        key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.browserBack;
    final isSelect =
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space;

    if (isBack) {
      // An open wheel is the innermost thing Back can unwind, and it is not a
      // route — claim the press here so the echo (see [BackGate]) can't reach
      // the PopScope and pop the page out from under it.
      if (_wheel != null) {
        if (BackGate.claim()) _closeWheel();
        return KeyEventResult.handled;
      }
      // Straight to maybePop, which routes into this page's PopScope — the one
      // place that decides between stepping back to the hero and leaving, and
      // the one place that claims the press. See [BackGate].
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }

    return _mode == _Mode.browse
        ? _handleBrowseKey(key, isSelect)
        : _handleDetailsKey(key, isSelect);
  }

  /// Hero state: the synopsis, the actions row under it and, below that, the
  /// tab bar. Up/Down walk synopsis ↔ actions; Down from the actions drops
  /// into the browser.
  KeyEventResult _handleDetailsKey(LogicalKeyboardKey key, bool isSelect) {
    if (_wheel != null) return _handleWheelKey(key, isSelect);
    final pct = _info.userData?.playedPercentage;
    final started = pct != null && pct > 0 && pct < 100;
    final slots = _actionSlots(started);
    _actionCol = _actionCol.clamp(0, slots.length - 1);
    // Nothing written about the title means nothing to open and nothing to
    // ring: the row simply isn't there, and Up from the actions does nothing,
    // exactly as before.
    if (!_hasSynopsis) _heroRow = _HeroRow.actions;
    final onSynopsis = _heroRow == _HeroRow.synopsis;

    if (key == LogicalKeyboardKey.arrowUp) {
      if (!onSynopsis && _hasSynopsis) {
        setState(() => _heroRow = _HeroRow.synopsis);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (onSynopsis) {
        setState(() => _heroRow = _HeroRow.actions);
      } else {
        // Straight into the browser (Cast / Episodes / …) — no intermediate
        // "highlight the tab bar" step (which also shifted the layout).
        _enterBrowse();
      }
      return KeyEventResult.handled;
    }
    // The synopsis is one wide block, so sideways has nowhere to go — but it
    // must still be swallowed, or it would walk the action bar's highlight
    // while the ring is sitting up on the copy.
    if (key == LogicalKeyboardKey.arrowRight) {
      if (!onSynopsis && _actionCol < slots.length - 1) {
        setState(() => _actionCol += 1);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (!onSynopsis && _actionCol > 0) setState(() => _actionCol -= 1);
      return KeyEventResult.handled;
    }
    if (isSelect) {
      if (onSynopsis) {
        _openInfo();
      } else {
        _activateAction(slots[_actionCol.clamp(0, slots.length - 1)]);
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Whether the hero has a synopsis to ring and open. The drawer carries far
  /// more than the overview, but an empty slot is not something to put a focus
  /// ring around — so the overview is what decides the row exists.
  bool get _hasSynopsis => (_info.overview ?? '').trim().isNotEmpty;

  void _openInfo() {
    setState(() {
      _infoOpen = true;
      _infoOpens += 1;
    });
  }

  /// Close the drawer and hand the d-pad back to the page. The panel's own
  /// focus node goes away with it, and nothing would otherwise claim what it
  /// was holding.
  void _closeInfo() {
    setState(() => _infoOpen = false);
    _focus.requestFocus();
  }

  /// The small line above the drawer's title: the show's name, when what the
  /// page is describing is one of its episodes. On a movie — or a series
  /// nobody has started, which describes itself — the title alone says it.
  String? _infoKicker() =>
      _info.type == BaseItemKind.episode ? widget.item.name : null;

  /// "S1 E11: School Musical Part 3" for an episode, the title itself
  /// otherwise. The tag leads the line here the same way it leads the hero's.
  String _infoTitle() {
    final name = _info.name ?? widget.item.name ?? '';
    final tag = _episodeTag(_info);
    return tag == null ? name : '$tag: $name';
  }

  /// The long-form metadata under the synopsis. Facts about the *title* — cast,
  /// genres, who made it, the studio — come from [widget.item] the way the
  /// hero's own Creator/Genres line does, so they hold steady whichever
  /// episode the page happens to be describing. The track lists describe
  /// [_info], because those belong to the file that would actually play.
  List<InfoSection> _infoSections() {
    final item = widget.item;
    final people = item.people ?? const <BaseItemPerson>[];

    String? names(Set<PersonKind> kinds, {int limit = 12}) {
      final out = people
          .where((p) => kinds.contains(p.type))
          .map((p) => p.name)
          .whereType<String>()
          .where((n) => n.isNotEmpty)
          .toSet()
          .take(limit)
          .toList();
      return out.isEmpty ? null : out.join(', ');
    }

    final isSeries = item.type == BaseItemKind.series;
    final genres = item.genres ?? const <String>[];
    final studios = (item.studios ?? const <NameGuidPair>[])
        .map((s) => s.name)
        .whereType<String>()
        .where((n) => n.isNotEmpty)
        .take(3)
        .toList();

    return [
      for (final (label, value) in <(String, String?)>[
        // No 'Rating' row: the certificate is already a chip in the meta line
        // directly above it. HBO gives that section over to its descriptors
        // ("Strong Animated Violence"), which Jellyfin doesn't carry.
        ('Genres', genres.isEmpty ? null : genres.join(', ')),
        ('Starring', names({PersonKind.actor, PersonKind.guestStar})),
        if (isSeries)
          ('Created By', names({PersonKind.creator}, limit: 4))
        else
          ('Director', names({PersonKind.director}, limit: 4)),
        ('Writers', names({PersonKind.writer}, limit: 4)),
        (
          isSeries ? 'Network' : 'Studio',
          studios.isEmpty ? null : studios.join(', '),
        ),
        ('Audio', TrackSummary.audio(_info)),
        ('Subtitles', TrackSummary.subtitles(_info)),
      ])
        if (value != null && value.isNotEmpty) InfoSection(label, value),
    ];
  }

  void _enterBrowse() {
    if (_tabs.isEmpty) return;
    setState(() {
      _wheel = null;
      _mode = _Mode.browse;
      _browseRow = 0; // land on the selector (pinned to the bottom)
    });
  }

  /// An open wheel takes the whole d-pad: Up/Down turn it, Select takes the
  /// option sitting in its slot and shuts it, and sideways shuts it without
  /// changing anything. Nothing here falls through to the action bar — walking
  /// off a half-open wheel is how you end up committing something you only
  /// looked at.
  KeyEventResult _handleWheelKey(LogicalKeyboardKey key, bool isSelect) {
    final options = _wheelOptions(_wheel!);
    if (key == LogicalKeyboardKey.arrowUp) {
      if (_wheelIndex > 0) setState(() => _wheelIndex -= 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (_wheelIndex < options.length - 1) setState(() => _wheelIndex += 1);
      return KeyEventResult.handled;
    }
    if (isSelect) {
      _commitWheel();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      _closeWheel();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Browse state. The selector (tab bar) stays pinned to the **top** as row 0;
  /// the active tab's content rows sit centred below it as rows 1..N. Up walks
  /// content → selector → hero; Down walks down into the content.
  KeyEventResult _handleBrowseKey(LogicalKeyboardKey key, bool isSelect) {
    final rows = _contentRows();
    final n = rows.length; // number of content rows (0 = selector)
    _browseRow = _browseRow.clamp(0, n);

    if (key == LogicalKeyboardKey.arrowUp) {
      if (_browseRow > 0) {
        setState(() => _browseRow -= 1);
      } else {
        // Off the top selector → back to the hero.
        setState(() => _mode = _Mode.details);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (_browseRow < n) setState(() => _browseRow += 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (_browseRow == 0) {
        if (_tabIndex < _tabs.length - 1) {
          setState(() {
            _tabIndex += 1;
            _resetContentCols();
            _browseRow = 0;
          });
        }
      } else {
        _moveContent(rows[_browseRow - 1], 1);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (_browseRow == 0) {
        if (_tabIndex > 0) {
          setState(() {
            _tabIndex -= 1;
            _resetContentCols();
            _browseRow = 0;
          });
        }
      } else {
        _moveContent(rows[_browseRow - 1], -1);
      }
      return KeyEventResult.handled;
    }
    if (isSelect) {
      if (_browseRow == 0) {
        if (n >= 1) setState(() => _browseRow = 1); // enter the first row
      } else {
        _activateContent(rows[_browseRow - 1]);
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _moveContent(_ContentRow row, int delta) {
    int step(int cur, int len) =>
        (cur + delta).clamp(0, (len - 1).clamp(0, 1 << 30));
    setState(() {
      switch (row) {
        case _ContentRow.seasons:
          _seasonCol = step(_seasonCol, _seasons.length);
        case _ContentRow.episodes:
          _episodeCol = step(_episodeCol, _episodes.length);
        case _ContentRow.cast:
          _castCol = step(_castCol, _cast.length);
        case _ContentRow.similar:
          _similarCol = step(_similarCol, _similar.length);
        case _ContentRow.collection:
          _collectionCol = step(_collectionCol, _collection?.items.length ?? 0);
      }
    });
  }

  void _activateContent(_ContentRow row) {
    switch (row) {
      case _ContentRow.seasons:
        break; // live-selected by left/right
      case _ContentRow.episodes:
        if (_episodes.isNotEmpty) {
          _playEpisode(_episodes[_episodeCol.clamp(0, _episodes.length - 1)]);
        }
      case _ContentRow.cast:
        if (_cast.isNotEmpty) {
          _openPerson(_cast[_castCol.clamp(0, _cast.length - 1)]);
        }
      case _ContentRow.similar:
        if (_similar.isNotEmpty) {
          _open(_similar[_similarCol.clamp(0, _similar.length - 1)]);
        }
      case _ContentRow.collection:
        final items = _collection?.items ?? const <BaseItemDto>[];
        if (items.isNotEmpty) {
          _open(items[_collectionCol.clamp(0, items.length - 1)]);
        }
    }
  }

  /// The play button's label: the verb, plus the episode tag when the page is
  /// describing one. "Watch" / "Watch S1 E1" / "Resume S1 E1". No time
  /// remaining — the bar drawn inside the button says the same thing without
  /// asking anyone to read a number from across the room.
  String _playLabel(BaseItemDto item, bool started) {
    final verb = started ? 'Resume' : 'Watch';
    final tag = _episodeTag(item);
    return tag == null ? verb : '$verb $tag';
  }

  /// The hero's action bar: one always-expanded play button, then a row of
  /// icon buttons that grow into labelled pills as the cursor reaches them.
  /// Every button is the same height, so the row reads as one bar rather than
  /// as a big thing with small things beside it.
  ///
  /// Nothing here changes size with focus except the button being focused, and
  /// that growth is deliberate. Focus used to *add* a 2px border, which made
  /// every button 4px wider the moment the cursor arrived and shunted its
  /// neighbours along — see [AuroraButton], where that was fixed at source.
  Widget _buildActions(bool active) {
    final item = _info;
    final pct = item.userData?.playedPercentage;
    final started = pct != null && pct > 0 && pct < 100;

    final slots = _actionSlots(started);
    _actionCol = _actionCol.clamp(0, slots.length - 1);
    final watched = _isWatched;

    Widget slot(_ActionSlot s, int i) {
      final focused = active && _actionCol == i;
      if (s == _ActionSlot.play) {
        return HeroPlayButton(
          label: _playLabel(item, started),
          progress: started ? (pct / 100).clamp(0.0, 1.0) : null,
          focused: focused,
          onTap: () => _activateAction(s),
        );
      }
      // On/off is carried by the glyph — filled when the state is on, outlined
      // when it isn't — so the button's plate is free to mean one thing only:
      // the cursor is here.
      final (IconData icon, String label, bool on) = switch (s) {
        _ActionSlot.restart => (Icons.replay_rounded, 'Restart', false),
        _ActionSlot.rate => switch (_rating) {
          2 => (Icons.favorite_rounded, 'Loved', true),
          1 => (Icons.thumb_up_alt_rounded, 'Like', true),
          -1 => (Icons.thumb_down_alt_rounded, 'Dislike', true),
          // The *_rounded* off_alt variants render filled in this font, which
          // defeats the whole point — the outline is what says "nothing set".
          // The plain one is genuinely hollow.
          _ => (Icons.thumb_up_off_alt, 'Rate', false),
        },
        _ActionSlot.watched => (
          watched
              ? Icons.check_circle_rounded
              : Icons.check_circle_outline_rounded,
          watched ? 'Watched' : 'Unwatched',
          watched,
        ),
        _ActionSlot.favorite => (
          _isFavorite ? Icons.check_rounded : Icons.add_rounded,
          _isFavorite ? 'In My List' : 'My List',
          _isFavorite,
        ),
        _ActionSlot.trailer => (Icons.movie_outlined, 'Trailer', false),
        // Handled above; the switch only has to be exhaustive.
        _ActionSlot.play => (Icons.play_arrow_rounded, '', false),
      };

      final options = _wheelOptions(s);
      if (options.isNotEmpty) {
        return _WheelAction(
          icon: icon,
          label: label,
          on: on,
          focused: focused,
          open: _wheel == s,
          options: options,
          index: _wheelIndex,
          onTap: () {
            if (_wheel == s) {
              _commitWheel();
            } else {
              setState(() => _actionCol = i);
              _openWheel(s);
            }
          },
        );
      }
      return ExpandingAction(
        icon: icon,
        label: label,
        on: on,
        focused: focused,
        onTap: () => _activateAction(s),
      );
    }

    return Wrap(
      spacing: 14,
      runSpacing: 14,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [for (var i = 0; i < slots.length; i++) slot(slots[i], i)],
    );
  }

  Widget _buildSeasons(bool active, List<BaseItemDto> seasons) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(148, 0, 48, 18),
      child: Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          for (var i = 0; i < seasons.length; i++)
            SeasonChip(
              label: seasons[i].name ?? 'Season',
              selected: i == _seasonCol,
              focused: active && i == _seasonCol,
              onTap: () => setState(() => _seasonCol = i),
            ),
        ],
      ),
    );
  }

  /// Labels for the tab bar, in the same order as [_tabs].
  List<String> _tabLabels() => [
    for (final t in _tabs)
      switch (t) {
        _Tab.episodes => 'Episodes',
        _Tab.cast => 'Cast',
        _Tab.moreLikeThis => 'More Like This',
        _Tab.collection => _collection?.title ?? 'Collection',
      },
  ];

  /// The active tab's content rows for the browser (titles suppressed — the tab
  /// bar labels the section).
  Widget _buildTabContent() {
    final rows = _contentRows();
    switch (_activeTab) {
      case _Tab.episodes:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_seasons.length > 1)
              _buildSeasons(_rowActive(_ContentRow.seasons, rows), _seasons),
            if (_episodes.isNotEmpty)
              _EpisodesRow(
                episodes: _episodes,
                selectedIndex: _episodeCol,
                active: _rowActive(_ContentRow.episodes, rows),
                onOpen: _playEpisode,
                currentId: _episode?.id,
                showTitle: false,
              ),
          ],
        );
      case _Tab.cast:
        return _CastRow(
          cast: _cast,
          selectedIndex: _castCol,
          active: _rowActive(_ContentRow.cast, rows),
          showTitle: false,
        );
      case _Tab.moreLikeThis:
        return MediaRowView(
          title: '',
          items: _similar,
          selectedIndex: _similarCol,
          active: _rowActive(_ContentRow.similar, rows),
          onOpen: _open,
          showTitle: false,
        );
      case _Tab.collection:
        return MediaRowView(
          title: _collection?.title ?? '',
          items: _collection?.items ?? const <BaseItemDto>[],
          selectedIndex: _collectionCol,
          active: _rowActive(_ContentRow.collection, rows),
          onOpen: _open,
          showTitle: false,
        );
      case null:
        return const SizedBox.shrink();
    }
  }

  /// Horizontal content gutter — the single left axis everything on the page
  /// lines up on: title, hero copy, the tab bar and every content row. The
  /// rows already used 148; the hero column used to sit at 80, so the page had
  /// two competing left edges.
  static const double _kGutter = kDetailGutter;

  /// The poster's resting size, and the air between it and the copy.
  ///
  /// A streaming service hides its poster art — it has a hero still for every
  /// title and no reason to show you anything else. A library doesn't: the
  /// poster is the thing on the shelf, it is often the best artwork the item
  /// has, and it is what the rows are already made of. So the page leads with
  /// it, and the backdrop becomes the wall behind rather than the whole page.
  static const double _kPosterWidth = kDetailPosterWidth;
  static const double _kPosterHeight = kDetailPosterHeight;
  static const double _kPosterGap = kDetailPosterGap;

  /// The page body: one persistent, top-anchored column that morphs between the
  /// resting hero and the content browser.
  ///
  /// Modelled on HBO Max's detail page. The title logo never leaves the screen
  /// — it rises and settles a little smaller — while the hero copy (meta,
  /// synopsis, actions) collapses its own height away and the rows rise into
  /// the room that frees. This replaces a cross-fade between two independent
  /// full-page layouts, which showed both of them at once through the middle of
  /// the flip and read as a double exposure.
  ///
  /// Everything is interpolated off a single value, so the two states can never
  /// disagree about where anything is.
  Widget _buildStage({
    required BaseItemDto item,
    required BaseItemDto info,
    required Size size,
    required MediaMeta meta,
    required String? logoUrl,
    required String? posterUrl,
    required String? seasonsLabel,
  }) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: _mode == _Mode.browse ? 1 : 0),
      // Linear on purpose: t is a clock, and each element takes its own eased
      // slice of it (see [DetailMorph]). The copy is gone in ~120ms, the
      // layout travels from ~65ms to ~395ms, and the rows land at 460ms.
      // (HBO's expand/collapse measures ~250ms end to end; this is longer
      // overall, but nothing on screen waits for anything else to finish.)
      duration: DetailMorph.duration,
      curve: Curves.linear,
      builder: (context, t, _) {
        final hasTabs = _tabs.isNotEmpty;
        // One clock, three overlapping phases — see [DetailMorph].
        final copyOpacity = 1 - DetailMorph.copy.transform(t);
        final layout = DetailMorph.layout.transform(t);
        final rowsIn = DetailMorph.rows.transform(t);
        final fading = copyOpacity > 0 && copyOpacity < 1;
        if (_copySnapshot.allowSnapshotting != fading) {
          _copySnapshot.allowSnapshotting = fading;
        }
        // The rows get the same treatment as the copy. Their scale and opacity
        // change every frame, which rules out the raster cache, so without
        // this the whole row was redrawn from scratch each frame. Cast
        // was the one that showed it: 18 captions, each with a double blurred
        // shadow, measured 66-76ms raster frames three or four times per morph
        // on the TV, against at most one slow frame for More Like This. As one
        // frozen image it costs a single redraw when the fade starts.
        final rowsMoving = rowsIn > 0 && rowsIn < 1;
        if (_rowsSnapshot.allowSnapshotting != rowsMoving) {
          _rowsSnapshot.allowSnapshotting = rowsMoving;
        }
        // The poster retracts as the page goes browsing: width and height
        // scale together off one factor, so it keeps its 2:3 and simply gets
        // smaller rather than squashing. The title, sitting in the column
        // beside it, travels left to the gutter as the space closes — the one
        // horizontal move on the page, and it reads as the shelf card being
        // put away.
        final posterK = 1 - layout;
        return Padding(
          padding: EdgeInsets.only(
            top: lerpDouble(size.height * 0.26 - _heroLift, 36, layout)!,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Title — pinned to the top, above both columns, and never
              // unmounted. Beside the poster it read as a second, competing
              // masthead; the poster usually carries the title's own logo, so
              // the two sat side by side saying the same word twice.
              Padding(
                padding: const EdgeInsets.fromLTRB(_kGutter, 0, 48, 0),
                child: Transform.scale(
                  scale: lerpDouble(1, 0.78, layout)!,
                  alignment: Alignment.centerLeft,
                  child: RepaintBoundary(
                    child: _TitleBlock(
                      item: item,
                      logoUrl: logoUrl,
                      // Classic has no poster naming the title, so the logo is
                      // the only masthead and keeps its full size.
                      compact: _layout == DetailLayout.modern,
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(_kGutter, 0, 48, 0),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Top-aligned, and sized so its base lands on the action
                    // bar's: the poster is exactly as tall as the block of copy
                    // beside it, which is what makes the pair read as one
                    // spread rather than as a picture with text near it.
                    //
                    // Classic has no poster at all, and with the width and the
                    // gap at zero this Row degenerates to the single column it
                    // used to be — the two layouts share one structure rather
                    // than being two builders that can drift apart.
                    if (_layout == DetailLayout.modern) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 22),
                        child: SizedBox(
                          width: _kPosterWidth * posterK,
                          height: _kPosterHeight * posterK,
                          child: Opacity(
                            opacity: copyOpacity,
                            child: RepaintBoundary(
                              child: DetailPosterCard(url: posterUrl),
                            ),
                          ),
                        ),
                      ),
                      SizedBox(width: _kPosterGap * posterK),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // Hero copy — collapses its own height to nothing,
                          // and fades out before the rows arrive.
                          //
                          // The fade carries a small scale anchored at its
                          // top-left corner, so the block grows out of the
                          // point just under the title rather than
                          // materialising flat in place. A pure opacity ramp
                          // with nothing moving read as a flop: every other
                          // element had already finished travelling, so the
                          // copy just appeared. Transform.scale doesn't touch
                          // layout, so this adds the motion without
                          // reintroducing the clipped reveal.
                          //
                          // The clip only has a job while the block is
                          // collapsing. At rest it is a no-op that costs
                          // nothing to look at and everything to draw through:
                          // an open wheel's stops sit a slot above and below
                          // the action bar, outside this block, and a ClipRect
                          // here is what would swallow them. A wheel can't be
                          // open during the morph — entering browse shuts it.
                          Unclipped(
                            clip: layout > 0,
                            child: Align(
                              alignment: Alignment.topLeft,
                              heightFactor: 1 - layout,
                              child: Opacity(
                                opacity: copyOpacity,
                                child: Transform.scale(
                                  scale: lerpDouble(0.95, 1, copyOpacity)!,
                                  alignment: Alignment.topLeft,
                                  child: SnapshotWidget(
                                    controller: _copySnapshot,
                                    // An open wheel's stops paint outside this
                                    // box, but a wheel is shut before the fade
                                    // starts, so nothing is lost by clipping.
                                    mode: SnapshotMode.permissive,
                                    child: Padding(
                                      padding: const EdgeInsets.only(top: 22),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          ConstrainedBox(
                                            // A measure, not a margin. The copy
                                            // no longer has to dodge the
                                            // artwork's subject — the poster
                                            // does that — so this is simply the
                                            // width prose wants at 26px.
                                            constraints: BoxConstraints(
                                              maxWidth:
                                                  size.width *
                                                  (_layout ==
                                                          DetailLayout.modern
                                                      ? 0.36
                                                      : 0.38),
                                            ),
                                            child: RepaintBoundary(
                                              child: _buildHeroCopy(
                                                item: info,
                                                meta: meta,
                                                seasonsLabel: seasonsLabel,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(
                                            height: _kWheelHeadroom,
                                          ),
                                          // Outside the copy's cap on purpose:
                                          // buttons are not prose. Held to the
                                          // measure, a single action expanding
                                          // to its label pushed the last button
                                          // onto a second line, and that second
                                          // line shoved the tab bar down.
                                          RepaintBoundary(
                                            child: _buildActions(
                                              _heroRow == _HeroRow.actions,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              // The gap above the tab bar and the row area below it trade space
              // as t moves: at rest the gap owns it all and the tab bar sits low
              // on the page (filling it, rather than leaving a dead band under
              // the copy); in browse the gap closes and the rows take over.
              // Flex has to be an int, so t is quantised — 1000 steps is far
              // finer than a frame can show.
              Expanded(
                flex: ((1 - layout) * 1000).round() + 1,
                child: const SizedBox.shrink(),
              ),
              if (hasTabs)
                Padding(
                  padding: const EdgeInsets.fromLTRB(_kGutter, 0, 48, 0),
                  child: RepaintBoundary(
                    child: SectionTabs(
                      labels: _tabLabels(),
                      selected: _tabIndex,
                      active: _mode == _Mode.browse && _browseRow == 0,
                      onSelect: (i) {
                        if (_mode == _Mode.browse) {
                          setState(() {
                            _tabIndex = i;
                            _resetContentCols();
                            _browseRow = 0;
                          });
                        } else {
                          setState(() => _tabIndex = i);
                          _enterBrowse();
                        }
                      },
                    ),
                  ),
                ),
              Expanded(
                flex: (layout * 1000).round() + 1,
                child: (hasTabs && layout > 0)
                    // The rows keep their natural height and are clipped by the
                    // shrinking slot, so they rise out from under the tab bar
                    // rather than squashing into it, and carry the same
                    // top-left scale as the hero copy so both directions share
                    // one motion: content growing out of the upper-left corner
                    // rather than cross-fading in place.
                    ? ClipRect(
                        child: OverflowBox(
                          alignment: Alignment.topLeft,
                          // Natural height, both ways. Without minHeight the
                          // box inherits the slot's growing minimum, so the
                          // rows' height changed every frame of the morph, and
                          // the snapshot below (one fixed image) was stretched
                          // to fit it like a band, then snapped back.
                          minHeight: 0,
                          maxHeight: double.infinity,
                          child: Opacity(
                            opacity: rowsIn,
                            child: Transform.scale(
                              scale: lerpDouble(0.95, 1, rowsIn)!,
                              alignment: Alignment.topLeft,
                              // Sits well clear of the tab bar rather than
                              // hugging it: a single row of 16:9 stills can't
                              // fill a 1080 page on its own, so tucking it
                              // right under the tabs left a large dead band
                              // beneath. HBO lands its row around the middle of
                              // the page for the same reason.
                              child: Padding(
                                padding: const EdgeInsets.only(top: 100),
                                child: SnapshotWidget(
                                  controller: _rowsSnapshot,
                                  mode: SnapshotMode.permissive,
                                  child: RepaintBoundary(
                                    child: _buildTabContent(),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
              SizedBox(height: lerpDouble(44, 28, layout)!),
            ],
          ),
        );
      },
    );
  }

  /// One synopsis line: 24px copy on a 1.5 line height.
  static const double _kSynopsisLine = 36;

  /// The synopsis slot is always exactly four lines tall, whatever goes in it.
  /// On an episode the episode's title takes the top line and the synopsis gets
  /// the other three; on a movie or a series the synopsis takes all four; with
  /// no synopsis at all the space is simply left empty. Four rather than three
  /// because the poster took the copy out of the artwork's way — there is a
  /// column to write in now, so most titles say their whole first paragraph
  /// without anyone opening the drawer. That's what keeps
  /// the action bar on one fixed line across the page — picking an episode
  /// used to grow this block by a line and shove the buttons down the screen.
  /// Four lines in [DetailLayout.modern], where the poster took the copy out
  /// of the artwork's way and there is a column to write in; three in
  /// [DetailLayout.classic], which wraps at 38% and has to leave the picture
  /// room. Whatever it is, it is fixed — that is what pins the action bar to
  /// one y across every item on the page.
  double get _synopsisSlot =>
      _kSynopsisLine * (_layout == DetailLayout.modern ? 4 : 3);

  /// How far the hero block is lifted. Modern pays for both a taller synopsis
  /// slot and the room a wheel's lower stop needs under the action bar.
  double get _heroLift => _layout == DetailLayout.modern ? 148 : 112;

  /// The composition this page is wearing, refreshed every build from
  /// Settings -> Appearance. Held as a field because the stage and the copy
  /// builders both need it and neither takes it as an argument.
  DetailLayout _layout = DetailLayout.modern;

  /// The resting hero's copy: meta line, ratings, synopsis, cast/genres and the
  /// action bar. Everything under the title, which [_buildStage] owns because
  /// it outlives this block.
  Widget _buildHeroCopy({
    required BaseItemDto item,
    required MediaMeta meta,
    required String? seasonsLabel,
  }) {
    final episodeName = item.type == BaseItemKind.episode ? item.name : null;
    final episodeTag = _episodeTag(item);
    final overview = item.overview;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _MetaLine(meta: meta, seasonsLabel: seasonsLabel),
        // The ratings strip belongs to the title, not the episode: it stays
        // put while the copy above and below it swaps.
        _ratingsFor(widget.item),
        const SizedBox(height: 20),
        SizedBox(
          height: _synopsisSlot,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (episodeName != null)
                SizedBox(
                  height: _kSynopsisLine,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text.rich(
                      TextSpan(
                        children: [
                          // "S1 E3" leads the line, in front of the episode's
                          // own title rather than buried in the meta row.
                          if (episodeTag != null)
                            TextSpan(
                              text: '$episodeTag  ',
                              style: const TextStyle(color: Color(0xFFCBD2E2)),
                            ),
                          TextSpan(text: episodeName),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 26,
                        fontWeight: FontWeight.w700,
                        shadows: kCopyShadow,
                      ),
                    ),
                  ),
                ),
              if (overview != null && overview.trim().isNotEmpty)
                SynopsisButton(
                  text: overview,
                  // The episode's own title has taken the top line of the
                  // slot, so the copy gets the other three.
                  maxLines:
                      (_layout == DetailLayout.modern ? 4 : 3) -
                      (episodeName != null ? 1 : 0),
                  focused: _heroRow == _HeroRow.synopsis,
                  onTap: _openInfo,
                ),
            ],
          ),
        ),
        const SizedBox(height: 22),
        // Creator and genres are facts about the show, so they hold steady
        // across episodes rather than blinking out on the ones whose DTO
        // carries neither.
        _People(item: widget.item),
      ],
    );
  }

  /// Clear air kept between the Creator/Genres line and the action bar, so a
  /// wheel's upper stop lands on the artwork instead of across the copy. One
  /// slot pitch (86) plus a little.
  static const double _kWheelHeadroom = 96;

  /// [_kWheelHeadroom] alone only buys room *above* the bar; the stop below it
  /// still lands across the tab row, which sits at a fixed y off the flex split
  /// underneath and does not move when this block grows. [_heroLift] opens both
  /// sides at once — measured on a 1080p panel that puts the bar at y≈784, with
  /// 96 above it and 103 below before the tabs.

  @override
  Widget build(BuildContext context) {
    _layout = ref.watch(appearancePrefsProvider).detailLayout;
    final service = ref.read(jellyfinServiceProvider);
    final item = widget.item;
    final id = item.id;
    final size = MediaQuery.sizeOf(context);
    // Full-bleed backdrop, sized by what the image cache can afford rather than
    // by the panel — see [backdropDecodeWidth]. Matches hero_billboard.
    // Sampling is FilterQuality.low: cubic filtering (high) bought nothing and
    // measured ~4ms/frame of raster on the TV's PowerVR GPU.
    final backdropWidth = backdropDecodeWidth(context, size);

    final backdropUrl = _backdropUrl(service, item, backdropWidth);
    final logoTag = item.imageTags?['Logo'];
    final logoUrl = (id != null && logoTag != null)
        ? service.imageUrl(id, type: 'Logo', tag: logoTag, maxWidth: 600)
        : null;
    // The *title's* poster, never the episode's — an episode's Primary is a
    // still from the episode, which is not what belongs on the shelf. Asked for
    // at the size it is drawn at (see the posters commit): requesting a 1000px
    // image to paint into 320 is how the texture memory on this box goes.
    final posterUrl = _posterUrl(
      service,
      item,
      (_kPosterWidth * effectivePixelRatio(context)).round(),
    );

    final isSeries = item.type == BaseItemKind.series;
    final seasonCount = item.childCount;
    final showSeasons = (isSeries && seasonCount != null && seasonCount > 0)
        ? '$seasonCount Season${seasonCount == 1 ? '' : 's'}'
        : null;

    // Which episode the page leads with. A deep link onto an episode wins —
    // that's the one the user asked for — otherwise it's the show's Next Up,
    // which is null right up until they start watching and from then on
    // follows them through the series.
    final nextUpAsync = (isSeries && id != null)
        ? ref.watch(featuredEpisodeProvider(id))
        : null;
    final nextUp = nextUpAsync?.asData?.value;

    // --- async row data, snapshotted for _handleKey ---
    final seasonsAsync = (isSeries && id != null)
        ? ref.watch(seasonsProvider(id))
        : null;
    final seasons = seasonsAsync?.asData?.value ?? const <BaseItemDto>[];
    // The season chip and the row's selection open on whichever episode the
    // page is leading with, so Down-then-Enter resumes where the user is
    // rather than restarting episode one. Seeded before anything downstream
    // reads _seasonCol, so the season that loads is the right one.
    final seed = widget.initialEpisode ?? nextUp;
    if (!_seeded && seed != null && seasons.isNotEmpty) {
      final i = seasons.indexWhere((s) => s.id == seed.seasonId);
      if (i >= 0) _seasonCol = i;
    }
    _seasonCol = seasons.isEmpty ? 0 : _seasonCol.clamp(0, seasons.length - 1);
    final activeSeasonId = seasons.isNotEmpty ? seasons[_seasonCol].id : null;
    if (activeSeasonId != _lastSeasonId) {
      _lastSeasonId = activeSeasonId;
      _episodeCol = 0;
    }

    final episodesAsync = (isSeries && id != null && activeSeasonId != null)
        ? ref.watch(episodesProvider((seriesId: id, seasonId: activeSeasonId)))
        : null;
    final episodes = episodesAsync?.asData?.value ?? const <BaseItemDto>[];
    // Seeding is one-shot, and it ends as soon as both the episode list and
    // Next Up have resolved — even to nothing. Leaving it armed would re-apply
    // the seed's season on every build and pin the chips where the user can't
    // move them; ending it early would drop the seed on a slow Next Up.
    final seedResolved =
        widget.initialEpisode != null ||
        nextUpAsync == null ||
        nextUpAsync.hasValue;
    if (!_seeded && seedResolved && episodesAsync?.hasValue == true) {
      if (seed != null) {
        final i = episodes.indexWhere((e) => e.id == seed.id);
        if (i >= 0) _episodeCol = i;
      }
      _seeded = true;
    }
    _episodeCol = episodes.isEmpty
        ? 0
        : _episodeCol.clamp(0, episodes.length - 1);

    final isMovie = item.type == BaseItemKind.movie;
    final collectionAsync = (isMovie && id != null)
        ? ref.watch(movieCollectionProvider(id))
        : null;
    // A movie always gets the tab, in the slot a series gives Episodes — it is
    // the same question ("what else belongs with this?") and it should be in
    // the same place. A film that is in no collection is a collection of one:
    // the tab still opens and this title is what is in it, which reads as an
    // answer rather than as a tab that mysteriously isn't there.
    //
    // Only once the lookup has actually landed, though. `asData` is null while
    // it is still in flight too, and falling back then would show the
    // one-item row for a beat before the real collection replaced it.
    final collection =
        collectionAsync?.asData?.value ??
        ((isMovie && (collectionAsync?.hasValue ?? false))
            ? CollectionData(title: 'Collection', items: [item])
            : null);
    _collectionCol = (collection == null || collection.items.isEmpty)
        ? 0
        : _collectionCol.clamp(0, collection.items.length - 1);

    // Jellyfin "similar to this" — only for movies and series.
    final similarAsync =
        (id != null &&
            (item.type == BaseItemKind.movie ||
                item.type == BaseItemKind.series))
        ? ref.watch(similarProvider(id))
        : null;
    final similar = similarAsync?.asData?.value ?? const <BaseItemDto>[];
    _similarCol = similar.isEmpty
        ? 0
        : _similarCol.clamp(0, similar.length - 1);

    // Billed cast (actors with a name), for the visual cast row.
    final cast = (item.people ?? const <BaseItemPerson>[])
        .where(
          (p) => p.type == PersonKind.actor && (p.name?.isNotEmpty ?? false),
        )
        .take(20)
        .toList();
    _castCol = cast.isEmpty ? 0 : _castCol.clamp(0, cast.length - 1);

    final pinned = _pinnedEpisodeId;
    final featured = pinned != null
        ? (_findEpisode(episodes, pinned) ?? _episode)
        : (_followNextUp
              ? (nextUp ?? widget.initialEpisode)
              : (widget.initialEpisode ?? nextUp));
    final featuredId = featured?.id;
    // Upgrade to the fully-populated DTO when it lands: the resolution and
    // audio badges come off mediaStreams, which Next Up carries but a deep
    // link's placeholder may not.
    _episode = featuredId == null
        ? null
        : (ref.watch(itemDetailProvider(featuredId)).asData?.value ??
              _findEpisode(episodes, featuredId) ??
              featured);
    final info = _info;

    _seasons = seasons;
    _episodes = episodes;
    _similar = similar;
    _collection = collection;
    _cast = cast;
    _lovedIds = ref.watch(lovedItemsProvider);

    // While an episode is showing, the meta line describes it — its runtime
    // stands in for the show's season count, and its streams drive the
    // resolution/audio badges.
    final meta = MediaMeta.of(
      info,
      profile: ref.watch(tasteProfileProvider).asData?.value,
    );
    final seasonsLabel = _episode == null ? showSeasons : null;

    // The tab bar's contents, in fixed order — only the ones with data show.
    final hasEpisodeContent =
        isSeries && (seasons.length > 1 || episodes.isNotEmpty);
    final tabs = <_Tab>[
      if (hasEpisodeContent) _Tab.episodes,
      if (collection != null) _Tab.collection,
      if (cast.isNotEmpty) _Tab.cast,
      if (similar.isNotEmpty) _Tab.moreLikeThis,
    ];
    _tabs = tabs;
    _tabIndex = tabs.isEmpty ? 0 : _tabIndex.clamp(0, tabs.length - 1);
    // Nothing to browse into (e.g. a bare episode) — keep focus on the hero.
    if (tabs.isEmpty && _mode == _Mode.browse) _mode = _Mode.details;

    // The remote's Back arrives as a system pop (not a key event), so intercept
    // it here. canPop is always false so we fully consume Back and pop
    // explicitly — a `canPop: true` here let the pop happen but the Back event
    // still leaked down to the shell, which then jumped tabs (back to Home).
    // While browsing, Back steps up to the hero; on the hero it pops the page.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !BackGate.claim()) return;
        // The drawer is the innermost thing open, so it unwinds first.
        if (_infoOpen) {
          _closeInfo();
        } else if (_mode == _Mode.browse) {
          setState(() => _mode = _Mode.details);
        } else {
          Navigator.of(context).pop();
        }
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _handleKey,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // The backdrop and both scrims are one static layer of their own.
            // Without the boundary, every frame of a focus animation in the
            // action bar re-recorded and re-rastered the whole 4K page under
            // it — measured on the Streamer at 25ms of GPU per frame (30fps)
            // against Home's 6ms.
            RepaintBoundary(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // The show's own art, whichever episode the page is describing.
                  if (backdropUrl != null)
                    CachedNetworkImage(
                      imageUrl: backdropUrl,
                      fit: BoxFit.cover,
                      alignment: Alignment.topCenter,
                      memCacheWidth: backdropWidth,
                      filterQuality: FilterQuality.low,
                    )
                  else
                    const ColoredBox(color: VixeoColors.surfaceHigh),
                  // Left + bottom washes into the canvas, cut to the same ramp HBO
                  // Max uses on its detail page. The old pair was far heavier than it
                  // needed to be — the left wash started fully opaque and was still
                  // at 0.80 alpha halfway across the screen, so the backdrop didn't
                  // reappear until the right-hand third and the artwork behind the
                  // title was simply gone. HBO measures ~0.75 at the left edge
                  // falling to nothing by ~55-60%, with the bottom wash only starting
                  // to bite around 60% down the frame. Where the copy actually sits
                  // (bottom-left) the two still composite to ~0.89, so text contrast
                  // is unchanged; everything else gets its picture back.
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: _layout == DetailLayout.modern
                          // Enough to carry the copy, and no more. This was briefly a
                          // solid wall out to 36% — legible, but it turned the left
                          // half of every backdrop off, and the poster is already an
                          // opaque object standing there. It starts at 85%, is down
                          // to a fifth by the end of the synopsis and gone by 84%, so
                          // the picture runs most of the frame; what actually carries
                          // the text is [kCopyShadow].
                          ? const LinearGradient(
                              begin: Alignment.centerLeft,
                              end: Alignment.centerRight,
                              colors: [
                                Color(0xD9050505),
                                Color(0x99050505),
                                Color(0x38050505),
                                Color(0x00050505),
                              ],
                              stops: [0.0, 0.30, 0.58, 0.84],
                            )
                          // Classic's copy sits *on* the picture, so it needs the
                          // ramp HBO uses for exactly that: ~0.75 at the left edge
                          // falling to nothing by ~60%.
                          : const LinearGradient(
                              begin: Alignment.centerLeft,
                              end: Alignment.centerRight,
                              colors: [
                                Color(0xC4050505),
                                Color(0x5C050505),
                                Color(0x00050505),
                              ],
                              stops: [0.0, 0.32, 0.60],
                            ),
                    ),
                  ),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        colors: [
                          Color(0xD9050505),
                          Color(0x6E050505),
                          Color(0x00050505),
                        ],
                        stops: [0.0, 0.18, 0.44],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // Extra dim while browsing, so the content rows read cleanly over the
            // art. Fades in/out with the mode switch.
            //
            // Rides the morph's own clock and layout phase (an identical tween
            // started in the same frame), so the dim lands with the layout
            // instead of on a separate 300ms timer of its own. Alpha on the
            // colour rather than an Opacity: no saveLayer over the full page.
            IgnorePointer(
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(end: _mode == _Mode.browse ? 1 : 0),
                duration: DetailMorph.duration,
                curve: Curves.linear,
                builder: (context, t, _) {
                  final a = DetailMorph.dim * DetailMorph.layout.transform(t);
                  return a == 0
                      ? const SizedBox.expand()
                      : ColoredBox(
                          color: const Color(0xFF05060B).withValues(alpha: a),
                        );
                },
              ),
            ),
            SafeArea(
              child: _buildStage(
                item: item,
                info: info,
                size: size,
                meta: meta,
                logoUrl: logoUrl,
                posterUrl: posterUrl,
                seasonsLabel: seasonsLabel,
              ),
            ),
            // The "More" drawer, over a dimmed page. Both halves ride one
            // value so the scrim can never linger after the panel has gone.
            // Built only while there is something to show — at rest this is a
            // zero-cost branch, not a hidden page's worth of widgets.
            TweenAnimationBuilder<double>(
              tween: Tween<double>(end: _infoOpen ? 1 : 0),
              duration: VixeoMotion.base,
              curve: VixeoMotion.emphasized,
              builder: (context, t, _) {
                if (t == 0) return const SizedBox.shrink();
                final bare = _layout == DetailLayout.modern;
                // Modern: the dead space, measured rather than guessed —
                // everything right of where the copy stops wrapping, less a gap
                // and the page's own right gutter. The panel never reaches the
                // description, so nothing has to be dimmed or covered to make
                // room for it, which is the whole reason it can be bare.
                //
                // Classic: HBO's own proportions, an opaque column filling the
                // right 40% over a page multiplied to 0.6. There the copy is
                // *under* the panel, so it does have to be covered.
                final copyRight =
                    _kGutter + _kPosterWidth + _kPosterGap + size.width * 0.36;
                const gap = 56.0;
                final panelWidth = bare
                    ? size.width - copyRight - gap - _kGutter
                    : size.width * 0.40;
                final inset = bare ? _kGutter : 0.0;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    // Both layouts put something behind the panel; they differ
                    // in what the panel is standing on.
                    //
                    // Classic covers the copy with an opaque slab, so the page
                    // behind it is flatly dimmed — HBO's own 40% black.
                    //
                    // Bare has no slab: the copy sits straight on the artwork,
                    // and a 24px synopsis over a bright backdrop is a hard read
                    // no matter how heavy its shadow. So the artwork is faded
                    // *under the column only* — a horizontal ramp anchored to
                    // the right edge that is gone well before it reaches the
                    // page's own copy, in the same language as the hero's
                    // scrim. The panel gets its contrast and the picture keeps
                    // the two thirds of frame the drawer isn't using.
                    IgnorePointer(
                      child: Opacity(
                        opacity: bare ? t : t * 0.4,
                        child: bare
                            ? const DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.centerRight,
                                    end: Alignment.centerLeft,
                                    colors: [
                                      Color(0xF2050505),
                                      Color(0xB3050505),
                                      Color(0x00050505),
                                    ],
                                    stops: [0.0, 0.26, 0.62],
                                  ),
                                ),
                              )
                            : const ColoredBox(color: Color(0xFF000000)),
                      ),
                    ),
                    Positioned(
                      right: inset,
                      top: 0,
                      bottom: 0,
                      width: panelWidth,
                      child: Transform.translate(
                        // Starts fully off the right edge — the inset is part
                        // of the distance, or it would appear to slide out of
                        // thin air that far inside the frame.
                        offset: Offset((panelWidth + inset) * (1 - t), 0),
                        child: Opacity(
                          opacity: bare ? t : 1,
                          child: InfoPanel(
                            key: ValueKey(_infoOpens),
                            kicker: _infoKicker(),
                            title: _infoTitle(),
                            overview: info.overview,
                            sections: _infoSections(),
                            bare: bare,
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// The poster url for [item] at [width] real pixels, or null when the title has
/// no Primary image and the page should show its placeholder instead.
String? _posterUrl(JellyfinService service, BaseItemDto item, int width) {
  final id = item.id;
  final tag = item.imageTags?['Primary'];
  if (id == null || tag == null) return null;
  return service.imageUrl(id, type: 'Primary', tag: tag, maxWidth: width);
}

/// A full-bleed backdrop url for [item] at [width] real pixels. Episodes carry
/// their still as Primary far more often than as a Backdrop, so the type falls
/// back the same way the episode cards do.
String? _backdropUrl(JellyfinService service, BaseItemDto item, int width) {
  final id = item.id;
  if (id == null) return null;
  final backdrop = item.backdropImageTags?.isNotEmpty == true
      ? item.backdropImageTags!.first
      : null;
  final primary = item.imageTags?['Primary'];
  if (backdrop == null && primary == null) return null;
  return service.imageUrl(
    id,
    type: backdrop != null ? 'Backdrop' : 'Primary',
    tag: backdrop ?? primary,
    maxWidth: width,
  );
}

/// The page's title slot: logo art or a plain-text fallback. When logo art is
/// coming, it's precached before being shown so the title never flashes as
/// plain text (from a placeholder item, or while the image downloads) before
/// popping to the branded art and reflowing the column beneath it.
/// How tall the title is allowed to be, with and without a poster beside it.
///
/// [_kTitleHeightFull] is the original: the logo was the only thing naming the
/// title, so it took the room. In the poster layout the poster names it — and
/// on a movie the poster usually carries this very logo — so at the full size
/// the two sat side by side saying the same word twice, both shouting.
/// [_kTitleHeight] steps it down to read as the column's heading instead.
const double _kTitleHeight = 150;
const double _kTitleHeightFull = 200;

class _TitleBlock extends StatefulWidget {
  const _TitleBlock({
    required this.item,
    required this.logoUrl,
    this.compact = false,
  });

  final BaseItemDto item;
  final String? logoUrl;

  /// Steps the title down, for a layout where the poster is already naming the
  /// title. See [_kTitleHeight].
  final bool compact;

  @override
  State<_TitleBlock> createState() => _TitleBlockState();
}

class _TitleBlockState extends State<_TitleBlock> {
  bool _logoReady = false;
  int _token = 0;

  @override
  void initState() {
    super.initState();
    _logoReady = widget.logoUrl == null;
    if (widget.logoUrl != null) _resolve(widget.logoUrl!);
  }

  @override
  void didUpdateWidget(covariant _TitleBlock old) {
    super.didUpdateWidget(old);
    if (old.logoUrl == widget.logoUrl) return;
    if (widget.logoUrl == null) {
      setState(() => _logoReady = true);
    } else {
      setState(() => _logoReady = false);
      _resolve(widget.logoUrl!);
    }
  }

  Future<void> _resolve(String url) async {
    final token = ++_token;
    try {
      await precacheImage(CachedNetworkImageProvider(url), context);
    } catch (_) {
      // No logo art available — falls back to the plain title below, which
      // is still the correct final state.
    }
    if (!mounted || token != _token) return;
    setState(() => _logoReady = true);
  }

  @override
  Widget build(BuildContext context) {
    // Reserve the same footprint the logo would take so nothing below jumps
    // once it (or the fallback) appears.
    final maxHeight = widget.compact ? _kTitleHeight : _kTitleHeightFull;
    if (!_logoReady) return SizedBox(height: maxHeight);

    if (widget.logoUrl != null) {
      return ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: maxHeight,
          maxWidth: widget.compact ? 430 : 560,
        ),
        child: Align(
          alignment: Alignment.centerLeft,
          child: CachedNetworkImage(
            imageUrl: widget.logoUrl!,
            fit: BoxFit.contain,
          ),
        ),
      );
    }
    return Text(
      widget.item.name ?? '',
      style: TextStyle(
        color: Colors.white,
        fontSize: widget.compact ? 62 : 82,
        fontWeight: FontWeight.w800,
        height: 1.02,
      ),
    );
  }
}

/// A titled horizontal carousel of [_EpisodeCard]s with a pinned selector,
/// matching [MediaRowView]'s scroll-to-reveal behavior. Each card carries its
/// own title/duration/progress permanently (not gated on selection), with an
/// additional aurora ring + scale-up when the d-pad lands on it.
class _EpisodesRow extends StatefulWidget {
  const _EpisodesRow({
    required this.episodes,
    required this.onOpen,
    this.selectedIndex = 0,
    this.active = false,
    this.currentId,
    this.showTitle = true,
  });

  final List<BaseItemDto> episodes;
  final ValueChanged<BaseItemDto> onOpen;
  final int selectedIndex;
  final bool active;

  /// The episode the hero is currently describing, marked in the row so it's
  /// findable again after the page collapses back to the hero.
  final String? currentId;

  /// Whether to draw the "Episodes" heading (suppressed when the tab bar labels
  /// the section).
  final bool showTitle;

  @override
  State<_EpisodesRow> createState() => _EpisodesRowState();
}

class _EpisodesRowState extends State<_EpisodesRow> {
  final ScrollController _controller = ScrollController();
  double _step = 0;

  @override
  void initState() {
    super.initState();
    // Open already scrolled to the selection. The row is built the moment the
    // page expands into browse, so a deep episode — seeded from Continue
    // Watching, or still selected from an earlier visit — would otherwise show
    // the season from episode 1 with the highlight off past the right edge.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _pinSelected(animate: false),
    );
  }

  @override
  void didUpdateWidget(covariant _EpisodesRow old) {
    super.didUpdateWidget(old);
    if (old.selectedIndex != widget.selectedIndex ||
        old.episodes != widget.episodes) {
      _pinSelected();
    }
  }

  void _pinSelected({bool animate = true}) {
    if (!mounted || !_controller.hasClients || _step == 0) return;
    final target = (widget.selectedIndex * _step).clamp(
      0.0,
      _controller.position.maxScrollExtent,
    );
    if ((target - _controller.offset).abs() < 0.5) return;
    if (!animate) {
      _controller.jumpTo(target);
      return;
    }
    // Same decelerate glide as the home rows so stepping feels identical here.
    _controller.animateTo(
      target,
      duration: VixeoMotion.step,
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
    final cardW = (screenW * 0.225).clamp(240.0, 440.0);
    final cardH = cardW / (16 / 9);
    // Still + caption (title and the runtime line), plus headroom for the 1.05
    // lift on the focused card.
    final rowH = cardH + 72;
    _step = cardW + 16;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.showTitle)
          Padding(
            padding: const EdgeInsets.fromLTRB(148, 0, 48, 14),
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
                const Text(
                  'Episodes',
                  style: TextStyle(
                    color: VixeoColors.textPrimary,
                    fontSize: 28,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        SizedBox(
          height: rowH,
          child: ListView.separated(
            controller: _controller,
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(left: 148, right: 48),
            clipBehavior: Clip.none,
            itemCount: widget.episodes.length,
            separatorBuilder: (_, _) => const SizedBox(width: 16),
            itemBuilder: (context, i) {
              final ep = widget.episodes[i];
              return Center(
                child: _EpisodeCard(
                  episode: ep,
                  width: cardW,
                  selected: widget.active && i == widget.selectedIndex,
                  current: ep.id != null && ep.id == widget.currentId,
                  onTap: () => widget.onOpen(ep),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// A landscape episode tile: a 16:9 still with the title and a
/// season/episode + runtime line captioned underneath, and — when partway
/// watched — a resume bar flush to the bottom of the still. When [selected]
/// (the d-pad is on it) it lifts with an aurora ring, like [MediaCard]'s
/// keyboard highlight.
class _EpisodeCard extends ConsumerWidget {
  const _EpisodeCard({
    required this.episode,
    required this.width,
    required this.onTap,
    this.selected = false,
    this.current = false,
  });

  final BaseItemDto episode;
  final double width;
  final VoidCallback onTap;
  final bool selected;

  /// This is the episode the hero is describing. Wears a quiet aurora outline
  /// even when the d-pad is elsewhere, so the row still says which one the
  /// page is on.
  final bool current;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final service = ref.read(jellyfinServiceProvider);
    final id = episode.id;
    final hasBackdrop = episode.backdropImageTags?.isNotEmpty == true;
    final tag = hasBackdrop
        ? episode.backdropImageTags!.first
        : episode.imageTags?['Primary'];
    final pr = effectivePixelRatio(context);
    final cachePx = (width * pr).round();
    final url = (id != null && tag != null)
        ? service.imageUrl(
            id,
            type: hasBackdrop ? 'Backdrop' : 'Primary',
            tag: tag,
            maxWidth: cachePx,
          )
        : null;

    final season = episode.parentIndexNumber;
    final epNum = episode.indexNumber;
    final tagLine = (season != null && epNum != null)
        ? 'S$season E$epNum'
        : null;
    final runtime = MediaMeta.of(episode).runtime;
    final sub = [?tagLine, ?runtime].join(' · ');
    final pct = episode.userData?.playedPercentage;
    return StillCard(
      title: episode.name ?? '',
      subtitle: sub,
      imageUrl: url,
      width: width,
      progress: (pct != null && pct > 0 && pct < 100) ? pct / 100 : null,
      watched: episode.userData?.played ?? false,
      selected: selected,
      current: current,
      onTap: onTap,
    );
  }
}

/// A titled horizontal carousel of cast headshots with a pinned selector,
/// mirroring [_EpisodesRow]'s scroll-to-reveal behaviour. Passive: each card
/// shows an actor and their role; the d-pad highlight moves along it but there
/// is no per-person page to open.
class _CastRow extends StatefulWidget {
  const _CastRow({
    required this.cast,
    this.selectedIndex = 0,
    this.active = false,
    this.showTitle = true,
  });

  final List<BaseItemPerson> cast;
  final int selectedIndex;
  final bool active;

  /// Whether to render the "Cast" heading. Suppressed when a section switcher
  /// above already labels this section.
  final bool showTitle;

  @override
  State<_CastRow> createState() => _CastRowState();
}

class _CastRowState extends State<_CastRow> {
  final ScrollController _controller = ScrollController();
  double _step = 0;

  @override
  void didUpdateWidget(covariant _CastRow old) {
    super.didUpdateWidget(old);
    if (old.selectedIndex != widget.selectedIndex || old.cast != widget.cast) {
      _pinSelected();
    }
  }

  void _pinSelected() {
    if (!_controller.hasClients || _step == 0) return;
    final target = (widget.selectedIndex * _step).clamp(
      0.0,
      _controller.position.maxScrollExtent,
    );
    if ((target - _controller.offset).abs() < 0.5) return;
    // Same decelerate glide as the home rows so stepping feels identical here.
    _controller.animateTo(
      target,
      duration: VixeoMotion.step,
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
    final cardW = (screenW * 0.095).clamp(120.0, 180.0);
    // Circular headshot + two lines of text beneath it.
    final rowH = cardW + 70;
    _step = cardW + 20;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.showTitle)
          Padding(
            padding: const EdgeInsets.fromLTRB(148, 0, 48, 14),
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
                const Text(
                  'Cast',
                  style: TextStyle(
                    color: VixeoColors.textPrimary,
                    fontSize: 28,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        SizedBox(
          height: rowH,
          child: ListView.separated(
            controller: _controller,
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(left: 148, right: 48),
            clipBehavior: Clip.none,
            itemCount: widget.cast.length,
            separatorBuilder: (_, _) => const SizedBox(width: 20),
            itemBuilder: (context, i) {
              return _CastCard(
                person: widget.cast[i],
                width: cardW,
                selected: widget.active && i == widget.selectedIndex,
              );
            },
          ),
        ),
      ],
    );
  }
}

/// A single cast member: a circular headshot (falling back to a person glyph)
/// with the actor's name and role beneath. Lifts with an aurora ring when the
/// d-pad lands on it, matching the app's other keyboard highlights.
class _CastCard extends ConsumerWidget {
  const _CastCard({
    required this.person,
    required this.width,
    this.selected = false,
  });

  final BaseItemPerson person;
  final double width;
  final bool selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final service = ref.read(jellyfinServiceProvider);
    final id = person.id;
    final tag = person.primaryImageTag;
    final pr = effectivePixelRatio(context);
    final cachePx = (width * pr).round();
    final url = (id != null && tag != null)
        ? service.imageUrl(id, type: 'Primary', tag: tag, maxWidth: cachePx)
        : null;

    return PersonCard(
      name: person.name ?? '',
      role: person.role,
      imageUrl: url,
      width: width,
      selected: selected,
    );
  }
}

/// An action that asks a question instead of flipping a value: Select opens it
/// into a short wheel of stops, Up/Down turn the wheel, and Select again takes
/// whatever is sitting in the button's own slot and shuts it.
///
/// Only the **immediate** neighbours show — one above and one below at most,
/// never two stacked on the same side. The button does not change shape when it
/// opens either: every stop shares one width (the widest label's), and the
/// closed button already grows to that same width when the cursor lands on it,
/// so Select only ever adds stops beside a button that has not moved.
///
/// They are drawn *outside* the button's box through a
/// `Stack(clipBehavior: Clip.none)`, so nothing in the layout grows and opening
/// a wheel cannot move the action bar or the tab bar under it. `_buildStage`
/// drops its `ClipRect` while the hero is at rest so the overflow has somewhere
/// to paint, and reserves [_kWheelHeadroom] of clear air above the bar so the
/// stop above lands on the artwork rather than on the Creator/Genres line.
class _WheelAction extends StatelessWidget {
  const _WheelAction({
    required this.icon,
    required this.label,
    required this.on,
    required this.focused,
    required this.open,
    required this.options,
    required this.index,
    required this.onTap,
  });

  /// The closed button's glyph and copy — the state the wheel currently holds.
  final IconData icon;
  final String label;
  final bool on;
  final bool focused;
  final bool open;
  final List<_WheelOption> options;

  /// Which stop is sitting in the button's slot.
  final int index;
  final VoidCallback onTap;

  /// Slot pitch: a button plus the air between two of them.
  static const double pitch = ActionPill.height + 10;

  /// Laid-out label widths, keyed by the copy and the style that painted it.
  /// These are a handful of fixed strings, but this rebuilds on every turn of
  /// the wheel and there is no reason to lay them out again each time.
  static final Map<String, double> _labelWidths = {};

  /// The width every stop takes: the widest label's, plus a pill's chrome. The
  /// stops have to agree on one width, or the wheel reads as a ragged stack
  /// instead of one thing turning — Unwatched and Watched especially, being the
  /// same control in two states.
  ///
  /// Measured with the *resolved* style (the theme supplies the family), or the
  /// painter lays the copy out in a different font from the one on screen.
  static double _stopWidth(BuildContext context, List<_WheelOption> options) {
    final style = DefaultTextStyle.of(
      context,
    ).style.merge(ActionPill.labelStyle);
    var widest = 0.0;
    for (final option in options) {
      final key = '${option.label}|${style.fontFamily}|${style.fontSize}';
      final w = _labelWidths.putIfAbsent(key, () {
        final painter = TextPainter(
          text: TextSpan(text: option.label, style: style),
          maxLines: 1,
          textDirection: TextDirection.ltr,
        )..layout();
        final width = painter.width;
        painter.dispose();
        return width;
      });
      if (w > widest) widest = w;
    }
    return widest + ActionPill.openChrome;
  }

  @override
  Widget build(BuildContext context) {
    if (!open) {
      return ExpandingAction(
        icon: icon,
        label: label,
        on: on,
        focused: focused,
        onTap: onTap,
        expandedWidth: _stopWidth(context, options),
      );
    }
    final at = index.clamp(0, options.length - 1);
    final width = _stopWidth(context, options);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.centerLeft,
          children: [
            // Not positioned: the stop in the slot is what gives the stack its
            // size, so the wheel stays exactly as wide as the button is.
            _WheelStop(option: options[at], selected: true, width: width),
            if (at > 0)
              Positioned(
                left: 0,
                top: -pitch,
                child: _WheelStop(
                  option: options[at - 1],
                  selected: false,
                  width: width,
                ),
              ),
            if (at + 1 < options.length)
              Positioned(
                left: 0,
                top: pitch,
                child: _WheelStop(
                  option: options[at + 1],
                  selected: false,
                  width: width,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One stop on an open wheel. Fades up on mount so the stops arrive when the
/// wheel opens rather than being there all along; the one in the slot is lit
/// from the first frame, because it is simply the button the user just pressed.
class _WheelStop extends StatelessWidget {
  const _WheelStop({
    required this.option,
    required this.selected,
    required this.width,
  });

  final _WheelOption option;
  final bool selected;
  final double width;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: VixeoMotion.base,
      curve: VixeoMotion.glide,
      builder: (context, m, child) =>
          Opacity(opacity: selected ? 1 : m, child: child),
      child: ActionPill(
        icon: option.icon,
        label: option.label,
        on: false,
        lit: selected ? 1 : 0,
        open: 1,
        width: width,
      ),
    );
  }
}

/// Aggregated critic/audience ratings (via the Vixeo plugin) for a library
/// title, keyed by its TMDB provider id. Only movies and series carry one; other
/// kinds — and titles without a TMDB id — render nothing.
Widget _ratingsFor(BaseItemDto item) {
  final type = switch (item.type) {
    BaseItemKind.movie => 'movie',
    BaseItemKind.series => 'tv',
    _ => null,
  };
  final ids = item.providerIds;
  final tmdb = ids?['Tmdb'] ?? ids?['tmdb'];
  final tmdbId = tmdb == null ? null : int.tryParse(tmdb);
  if (type == null || tmdbId == null) return const SizedBox.shrink();
  return RatingsStrip(mediaType: type, tmdbId: tmdbId);
}

class _MetaLine extends StatelessWidget {
  const _MetaLine({required this.meta, this.seasonsLabel});
  final MediaMeta meta;
  final String? seasonsLabel;

  @override
  Widget build(BuildContext context) {
    final extent = seasonsLabel ?? meta.runtime;
    const metaStyle = TextStyle(
      color: Color(0xFFD5DAE8),
      fontSize: 21,
      shadows: kCopyShadow,
    );
    return Wrap(
      spacing: 16,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (meta.matchPercent != null)
          Text(
            '${meta.matchPercent}% Match',
            style: const TextStyle(
              color: VixeoColors.match,
              fontWeight: FontWeight.w700,
              fontSize: 21,
              shadows: kCopyShadow,
            ),
          ),
        if (meta.year != null) Text('${meta.year}', style: metaStyle),
        if (meta.officialRating != null) MetaChip(meta.officialRating!),
        if (extent != null) Text(extent, style: metaStyle),
        if (meta.resolution != null) MetaChip(meta.resolution!),
        if (meta.isDolbyVision) MetaChip('DOLBY VISION'),
        if (meta.isHdr) MetaChip('HDR'),
        if (meta.isDolby) MetaChip('ATMOS'),
      ],
    );
  }
}

class _People extends StatelessWidget {
  const _People({required this.item});
  final BaseItemDto item;

  @override
  Widget build(BuildContext context) {
    final isSeries = item.type == BaseItemKind.series;
    final people = item.people ?? const <BaseItemPerson>[];
    // Cast is shown as a dedicated headshot row lower down, so it's dropped
    // from this text block to avoid duplicating it.
    final makers =
        (isSeries
                ? people.where(
                    (p) =>
                        p.type == PersonKind.writer ||
                        p.type == PersonKind.director,
                  )
                : people.where((p) => p.type == PersonKind.director))
            .map((p) => p.name)
            .whereType<String>()
            .toSet()
            .take(2)
            .toList();
    final genres = item.genres ?? const <String>[];

    Widget line(String label, String value) =>
        HeroCreditLine(label: label, value: value);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (makers.isNotEmpty)
          line(isSeries ? 'Creator' : 'Director', makers.join(' / ')),
        if (genres.isNotEmpty) line('Genres', genres.join(' / ')),
      ],
    );
  }
}

class _Error extends StatelessWidget {
  const _Error({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          message,
          textAlign: TextAlign.center,
          style: const TextStyle(color: VixeoColors.textSecondary),
        ),
      ),
    );
  }
}
