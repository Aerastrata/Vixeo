import 'dart:ui' show lerpDouble;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../../core/motion.dart';
import '../../core/theme/app_theme.dart';
import '../../core/util/back_gate.dart';
import '../../core/util/pixels.dart';
import '../../core/util/transitions.dart';
import '../../core/widgets/ratings_strip.dart';
import '../../services/vixeo_ratings_service.dart';
import '../../services/seerr_service.dart';
import '../../services/trailer_service.dart';
import '../detail/detail_parts.dart';
import '../detail/detail_screen.dart';
import '../detail/info_panel.dart';
import '../person/person_screen.dart';
import '../playback/player_screen.dart';
import '../settings/appearance_prefs.dart';
import 'discover_actions.dart';
import 'discover_controller.dart';
import 'discover_item.dart';
import 'widgets/discover_card.dart';
import 'widgets/tmdb_title.dart';

/// The page for a Seerr/TMDB title that isn't in the library yet.
///
/// It is the library's [DetailScreen] in every respect it can be — the same
/// poster-first composition (or the classic one, per Settings → Appearance),
/// the same action bar, the same synopsis-and-drawer, the same hero ↔ browse
/// morph onto Episodes / Cast / More Like This — built from the same parts in
/// `detail_parts.dart`. What differs is only what a title you don't own can
/// do: the primary action is **Request** (or a readout of where the request
/// has got to) instead of Play, and the satellite actions are the ones that
/// make sense before it's in the library. Titles that *are* in the library
/// never reach this page; Discover routes those to the real [DetailScreen].
class DiscoverDetailScreen extends ConsumerStatefulWidget {
  const DiscoverDetailScreen({super.key, required this.item});

  final DiscoverItem item;

  static Route<void> route(DiscoverItem item) {
    return vixeoSharedAxisRoute(DiscoverDetailScreen(item: item));
  }

  @override
  ConsumerState<DiscoverDetailScreen> createState() =>
      _DiscoverDetailScreenState();
}

/// Resting hero, or the content browser reached by pressing Down.
enum _Mode { details, browse }

/// The hero's vertical axis: the synopsis (opens the drawer) above the bar.
enum _HeroRow { synopsis, actions }

enum _Tab { episodes, cast, moreLikeThis }

enum _ContentRow { seasons, episodes, cast, similar }

/// The action bar. No rating, watched or My List here: those are facts about
/// something you have, and this page is for something you don't yet.
enum _Slot { primary, trailer }

class _DiscoverDetailScreenState extends ConsumerState<DiscoverDetailScreen> {
  final FocusNode _focus = FocusNode(debugLabel: 'DiscoverDetail');

  /// Freezes the hero copy for the length of its fade — see the library page,
  /// where this was measured: re-rendering the shadowed copy every frame of an
  /// opacity-and-scale fade cost ~35ms a frame on the Streamer.
  final SnapshotController _copySnapshot = SnapshotController();

  /// Freezes the tab content into one image while it scales and fades in or
  /// out with the morph. See the note where it is toggled.
  final SnapshotController _rowsSnapshot = SnapshotController();

  _Mode _mode = _Mode.details;
  _HeroRow _heroRow = _HeroRow.actions;
  int _actionCol = 0;

  int _tabIndex = 0;

  /// 0 is the tab bar; 1..N are the active tab's content rows.
  int _browseRow = 0;
  int _seasonCol = 0;
  int _episodeCol = 0;
  int _castCol = 0;
  int _similarCol = 0;

  bool _infoOpen = false;

  /// Bumped on every open and used as the drawer's key, so each visit starts
  /// at the top rather than wherever the last one was left.
  int _infoOpens = 0;

  bool _requesting = false;
  bool _loadingTrailer = false;

  DetailLayout _layout = DetailLayout.modern;

  // Snapshots refreshed each build, so the key handler (which runs between
  // builds) always sees the bounds the screen is showing.
  List<_Tab> _tabs = const [];
  List<SeerrSeason> _seasons = const [];
  List<SeerrEpisode> _episodes = const [];
  List<DiscoverCredit> _cast = const [];
  List<DiscoverItem> _similar = const [];
  int? _lastSeason;

  DiscoverItem get _item => widget.item;
  bool get _isSeries => _item.mediaType == 'tv';
  bool get _hasSynopsis => (_item.overview ?? '').trim().isNotEmpty;
  ({String mediaType, int tmdbId}) get _key =>
      (mediaType: _item.mediaType, tmdbId: _item.tmdbId);

  static const List<_Slot> _slots = [_Slot.primary, _Slot.trailer];

  @override
  void dispose() {
    _focus.dispose();
    _copySnapshot.dispose();
    _rowsSnapshot.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------- keys --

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
      // Into the PopScope, the one place that decides between stepping back
      // to the hero and leaving, and the one place that claims the press.
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    return _mode == _Mode.browse
        ? _handleBrowseKey(key, isSelect)
        : _handleDetailsKey(key, isSelect);
  }

  KeyEventResult _handleDetailsKey(LogicalKeyboardKey key, bool isSelect) {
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
        _enterBrowse();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (!onSynopsis && _actionCol < _slots.length - 1) {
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
        _activate(_slots[_actionCol.clamp(0, _slots.length - 1)]);
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  _Tab? get _activeTab =>
      _tabs.isEmpty ? null : _tabs[_tabIndex.clamp(0, _tabs.length - 1)];

  List<_ContentRow> _contentRows() => switch (_activeTab) {
    _Tab.episodes => [
      if (_seasons.length > 1) _ContentRow.seasons,
      if (_episodes.isNotEmpty) _ContentRow.episodes,
    ],
    _Tab.cast => [if (_cast.isNotEmpty) _ContentRow.cast],
    _Tab.moreLikeThis => [if (_similar.isNotEmpty) _ContentRow.similar],
    null => const [],
  };

  bool _rowActive(_ContentRow row, List<_ContentRow> rows) =>
      _mode == _Mode.browse &&
      _browseRow > 0 &&
      _browseRow - 1 < rows.length &&
      rows[_browseRow - 1] == row;

  KeyEventResult _handleBrowseKey(LogicalKeyboardKey key, bool isSelect) {
    final rows = _contentRows();
    _browseRow = _browseRow.clamp(0, rows.length);
    if (key == LogicalKeyboardKey.arrowUp) {
      if (_browseRow > 0) {
        setState(() => _browseRow -= 1);
      } else {
        setState(() => _mode = _Mode.details);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (_browseRow < rows.length) setState(() => _browseRow += 1);
      return KeyEventResult.handled;
    }
    final dx = key == LogicalKeyboardKey.arrowRight
        ? 1
        : key == LogicalKeyboardKey.arrowLeft
        ? -1
        : 0;
    if (dx != 0) {
      if (_browseRow == 0) {
        final next = _tabIndex + dx;
        if (next >= 0 && next < _tabs.length) {
          setState(() => _tabIndex = next);
        }
      } else {
        _moveContent(rows[_browseRow - 1], dx);
      }
      return KeyEventResult.handled;
    }
    if (isSelect) {
      if (_browseRow == 0) {
        if (rows.isNotEmpty) setState(() => _browseRow = 1);
      } else if (rows[_browseRow - 1] == _ContentRow.similar &&
          _similar.isNotEmpty) {
        _open(_similar[_similarCol.clamp(0, _similar.length - 1)]);
      } else if (rows[_browseRow - 1] == _ContentRow.cast && _cast.isNotEmpty) {
        final c = _cast[_castCol.clamp(0, _cast.length - 1)];
        Navigator.of(context).push(
          PersonScreen.route(
            tmdbId: c.id,
            name: c.name,
            photoUrl: c.profileUrl(),
          ),
        );
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _moveContent(_ContentRow row, int dx) {
    int step(int col, int len) => (col + dx).clamp(0, len == 0 ? 0 : len - 1);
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
      }
    });
  }

  void _enterBrowse() {
    if (_tabs.isEmpty) return;
    setState(() {
      _mode = _Mode.browse;
      _browseRow = 0;
    });
  }

  void _openInfo() {
    setState(() {
      _infoOpen = true;
      _infoOpens += 1;
    });
  }

  /// The drawer's focus node goes with it, so the page has to take the d-pad
  /// back explicitly or it goes deaf.
  void _closeInfo() {
    setState(() => _infoOpen = false);
    _focus.requestFocus();
  }

  // ------------------------------------------------------------- actions --

  void _activate(_Slot slot) {
    switch (slot) {
      case _Slot.primary:
        _request();
      case _Slot.trailer:
        _playTrailer();
    }
  }

  /// Opens another title from More Like This: the library's page when it's
  /// already there, this page again when it isn't.
  void _open(DiscoverItem item) {
    prefetchVixeoRatings(ref, mediaType: item.mediaType, tmdbId: item.tmdbId);
    Navigator.of(context).push(
      item.jellyfinMediaId != null
          ? DetailScreen.route(item.jellyfinMediaId!)
          : DiscoverDetailScreen.route(item),
    );
  }

  /// The trailer comes from TMDB (via Seerr's `relatedVideos`) and plays
  /// against a stub item that only carries the title for the OSD — nothing
  /// here is in the library to hand the player.
  Future<void> _playTrailer() async {
    if (_loadingTrailer) return;
    setState(() => _loadingTrailer = true);
    try {
      final streamUrl = await ref
          .read(trailerServiceProvider)
          .forDiscoverItem(_item);
      if (!mounted) return;
      if (streamUrl == null) {
        _toast('No trailer available for "${_item.title}".');
        return;
      }
      Navigator.of(context).push(
        PlayerScreen.trailer(
          BaseItemDto(
            name: _item.title,
            type: _isSeries ? BaseItemKind.series : BaseItemKind.movie,
          ),
          streamUrl,
        ),
      );
    } finally {
      if (mounted) setState(() => _loadingTrailer = false);
    }
  }

  /// Requests the title, or says where its request has got to.
  Future<void> _request() async {
    if (_requesting) return;
    setState(() => _requesting = true);
    await requestDiscoverItem(context, ref, _item);
    if (mounted) setState(() => _requesting = false);
  }

  void _toast(String message) {
    if (message.isEmpty) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  // -------------------------------------------------------------- layout --

  static const double _kSynopsisLine = 36;

  /// Clear air between the credit lines and the bar. The library page keeps
  /// this much for its rating wheel's upper stop; it is kept here too so the
  /// bar lands on the same y on both pages.
  static const double _kBarHeadroom = 96;

  double get _synopsisSlot =>
      _kSynopsisLine * (_layout == DetailLayout.modern ? 4 : 3);
  double get _heroLift => _layout == DetailLayout.modern ? 148 : 112;

  String? _extentLabel(DiscoverDetails? d) {
    if (d == null) return null;
    final seasons = d.seasonCount;
    if (_isSeries && seasons != null && seasons > 0) {
      return seasons == 1 ? '1 Season' : '$seasons Seasons';
    }
    final m = d.runtimeMinutes;
    if (m == null) return null;
    final h = m ~/ 60;
    return h > 0 ? '${h}h ${m % 60}m' : '${m}m';
  }

  @override
  Widget build(BuildContext context) {
    _layout = ref.watch(appearancePrefsProvider).detailLayout;
    final item = _item;
    final size = MediaQuery.sizeOf(context);
    final tag = item.tagWithLocalOverride(ref.watch(requestedTmdbIdsProvider));
    final details = ref.watch(discoverDetailsProvider(_key)).asData?.value;
    final similar =
        ref.watch(discoverRecommendationsProvider(_key)).asData?.value ??
        const <DiscoverItem>[];

    // --- seasons / episodes, snapshotted for the key handler ---
    final seasons = _isSeries
        ? ref.watch(seerrTvSeasonsProvider(item.tmdbId)).asData?.value ??
              const <SeerrSeason>[]
        : const <SeerrSeason>[];
    _seasonCol = seasons.isEmpty ? 0 : _seasonCol.clamp(0, seasons.length - 1);
    final activeSeason = seasons.isNotEmpty
        ? seasons[_seasonCol].seasonNumber
        : null;
    if (activeSeason != _lastSeason) {
      _lastSeason = activeSeason;
      _episodeCol = 0;
    }
    final episodes = activeSeason != null
        ? ref
                  .watch(
                    seerrSeasonEpisodesProvider((
                      tmdbId: item.tmdbId,
                      seasonNumber: activeSeason,
                    )),
                  )
                  .asData
                  ?.value ??
              const <SeerrEpisode>[]
        : const <SeerrEpisode>[];

    _seasons = seasons;
    _episodes = episodes;
    _cast = details?.cast ?? const [];
    _similar = similar;
    _tabs = [
      if (_isSeries && seasons.isNotEmpty) _Tab.episodes,
      if (_cast.isNotEmpty) _Tab.cast,
      if (similar.isNotEmpty) _Tab.moreLikeThis,
    ];
    _tabIndex = _tabs.isEmpty ? 0 : _tabIndex.clamp(0, _tabs.length - 1);
    _episodeCol = episodes.isEmpty
        ? 0
        : _episodeCol.clamp(0, episodes.length - 1);
    _castCol = _cast.isEmpty ? 0 : _castCol.clamp(0, _cast.length - 1);
    _similarCol = similar.isEmpty
        ? 0
        : _similarCol.clamp(0, similar.length - 1);

    final backdropUrl = item.backdropUrl() ?? item.posterUrl(width: 780);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !BackGate.claim()) return;
        if (_infoOpen) {
          _closeInfo();
        } else if (_mode == _Mode.browse) {
          setState(() => _mode = _Mode.details);
        } else {
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        body: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _handleKey,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // One static layer, so nothing animating above it repaints it.
              RepaintBoundary(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (backdropUrl != null)
                      CachedNetworkImage(
                        imageUrl: backdropUrl,
                        fit: BoxFit.cover,
                        alignment: Alignment.topCenter,
                        // Never wider than TMDB's w1280 source — a larger
                        // decode only upscales it into a bigger texture.
                        memCacheWidth: backdropDecodeWidth(
                          context,
                          size,
                        ).clamp(0, 1280),
                        filterQuality: FilterQuality.low,
                        errorWidget: (_, _, _) =>
                            const ColoredBox(color: VixeoColors.surfaceHigh),
                      )
                    else
                      const ColoredBox(color: VixeoColors.surfaceHigh),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: _layout == DetailLayout.modern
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
              // On the morph's own clock — see the library page's note.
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
                child: _buildStage(size: size, details: details, tag: tag),
              ),
              _buildDrawer(size, details),
            ],
          ),
        ),
      ),
    );
  }

  /// The same single morphing column as the library page: one value `t`
  /// takes the hero (0) to the browser (1), on [DetailMorph]'s timing.
  Widget _buildStage({
    required Size size,
    required DiscoverDetails? details,
    required DiscoverTag tag,
  }) {
    final modern = _layout == DetailLayout.modern;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: _mode == _Mode.browse ? 1 : 0),
      duration: DetailMorph.duration,
      curve: Curves.linear,
      builder: (context, t, _) {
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
        final posterK = 1 - layout;
        final hasTabs = _tabs.isNotEmpty;
        return Padding(
          padding: EdgeInsets.only(
            top: lerpDouble(size.height * 0.26 - _heroLift, 36, layout)!,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(kDetailGutter, 0, 48, 0),
                child: Transform.scale(
                  scale: lerpDouble(1, 0.78, layout)!,
                  alignment: Alignment.centerLeft,
                  child: RepaintBoundary(
                    child: TmdbTitle(
                      mediaType: _item.mediaType,
                      tmdbId: _item.tmdbId,
                      title: _item.title,
                      height: modern ? 150 : 200,
                      maxWidth: modern ? 430 : 560,
                      textStyle: TextStyle(
                        color: Colors.white,
                        fontSize: modern ? 62 : 82,
                        fontWeight: FontWeight.w800,
                        height: 1.02,
                        shadows: kCopyShadow,
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(kDetailGutter, 0, 48, 0),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (modern) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 22),
                        child: SizedBox(
                          width: kDetailPosterWidth * posterK,
                          height: kDetailPosterHeight * posterK,
                          child: Opacity(
                            opacity: copyOpacity,
                            child: RepaintBoundary(
                              child: DetailPosterCard(
                                url: _item.posterUrl(width: 780),
                              ),
                            ),
                          ),
                        ),
                      ),
                      SizedBox(width: kDetailPosterGap * posterK),
                    ],
                    Expanded(
                      child: Unclipped(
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
                                mode: SnapshotMode.permissive,
                                child: Padding(
                                  padding: const EdgeInsets.only(top: 22),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxWidth:
                                              size.width *
                                              (modern ? 0.36 : 0.38),
                                        ),
                                        child: RepaintBoundary(
                                          child: _buildHeroCopy(details),
                                        ),
                                      ),
                                      const SizedBox(height: _kBarHeadroom),
                                      RepaintBoundary(
                                        child: _buildActions(
                                          tag,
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
                    ),
                  ],
                ),
              ),
              Expanded(
                flex: ((1 - layout) * 1000).round() + 1,
                child: const SizedBox.shrink(),
              ),
              if (hasTabs)
                Padding(
                  padding: const EdgeInsets.fromLTRB(kDetailGutter, 0, 48, 0),
                  child: RepaintBoundary(
                    child: SectionTabs(
                      labels: [
                        for (final tab in _tabs)
                          switch (tab) {
                            _Tab.episodes => 'Episodes',
                            _Tab.cast => 'Cast',
                            _Tab.moreLikeThis => 'More Like This',
                          },
                      ],
                      selected: _tabIndex,
                      active: _mode == _Mode.browse && _browseRow == 0,
                      onSelect: (i) {
                        setState(() => _tabIndex = i);
                        if (_mode != _Mode.browse) _enterBrowse();
                      },
                    ),
                  ),
                ),
              Expanded(
                flex: (layout * 1000).round() + 1,
                child: (hasTabs && layout > 0)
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
                              child: Padding(
                                padding: const EdgeInsets.only(top: 100),
                                child: SnapshotWidget(
                                  controller: _rowsSnapshot,
                                  mode: SnapshotMode.permissive,
                                  child: RepaintBoundary(
                                    child: _buildTabContent(size),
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

  Widget _buildHeroCopy(DiscoverDetails? details) {
    const metaStyle = TextStyle(
      color: Color(0xFFD5DAE8),
      fontSize: 21,
      shadows: kCopyShadow,
    );
    final extent = _extentLabel(details);
    final cert = details?.certification;
    final overview = _item.overview;
    final makers = details?.makers ?? const <String>[];
    final genres = details?.genres ?? const <String>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 16,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (_item.year != null) Text('${_item.year}', style: metaStyle),
            if (cert != null) MetaChip(cert),
            if (extent != null) Text(extent, style: metaStyle),
            // Not in the library is the one thing this page has to say that
            // the library's never does, so it says it where the library puts
            // its resolution and audio chips.
            if (!_item.released) const MetaChip('COMING SOON'),
          ],
        ),
        RatingsStrip(mediaType: _item.mediaType, tmdbId: _item.tmdbId),
        const SizedBox(height: 20),
        SizedBox(
          height: _synopsisSlot,
          child: Align(
            alignment: Alignment.topLeft,
            child: (overview != null && overview.trim().isNotEmpty)
                ? SynopsisButton(
                    text: overview,
                    maxLines: _layout == DetailLayout.modern ? 4 : 3,
                    focused: _heroRow == _HeroRow.synopsis,
                    onTap: _openInfo,
                  )
                : const SizedBox.shrink(),
          ),
        ),
        const SizedBox(height: 22),
        if (makers.isNotEmpty)
          HeroCreditLine(
            label: _isSeries ? 'Creator' : 'Director',
            value: makers.join(' / '),
          ),
        if (genres.isNotEmpty)
          HeroCreditLine(label: 'Genres', value: genres.join(' / ')),
      ],
    );
  }

  Widget _buildActions(DiscoverTag tag, bool active) {
    _actionCol = _actionCol.clamp(0, _slots.length - 1);
    final (icon, label) = discoverPrimaryAction(tag, busy: _requesting);
    return Wrap(
      spacing: 14,
      runSpacing: 14,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        HeroPlayButton(
          label: label,
          icon: icon,
          progress: null,
          focused: active && _actionCol == 0,
          onTap: () => _activate(_Slot.primary),
        ),
        ExpandingAction(
          icon: Icons.movie_outlined,
          label: 'Trailer',
          on: false,
          focused: active && _actionCol == 1,
          onTap: () => _activate(_Slot.trailer),
        ),
      ],
    );
  }

  Widget _buildTabContent(Size size) {
    final rows = _contentRows();
    switch (_activeTab) {
      case _Tab.episodes:
        final cardW = stillCardWidth(size.width);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_seasons.length > 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(kDetailGutter, 0, 48, 18),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (var i = 0; i < _seasons.length; i++)
                      SeasonChip(
                        label: _seasons[i].name,
                        selected: i == _seasonCol,
                        focused:
                            _rowActive(_ContentRow.seasons, rows) &&
                            i == _seasonCol,
                        onTap: () => setState(() => _seasonCol = i),
                      ),
                  ],
                ),
              ),
            if (_episodes.isNotEmpty)
              DetailCarousel(
                itemCount: _episodes.length,
                itemWidth: cardW,
                height: cardW / (16 / 9) + 72,
                selectedIndex: _episodeCol,
                itemBuilder: (context, i) {
                  final ep = _episodes[i];
                  return Center(
                    child: StillCard(
                      title: ep.name,
                      subtitle: 'S${ep.seasonNumber} E${ep.episodeNumber}',
                      imageUrl: ep.stillUrl(width: 500),
                      width: cardW,
                      selected:
                          _rowActive(_ContentRow.episodes, rows) &&
                          i == _episodeCol,
                    ),
                  );
                },
              ),
          ],
        );
      case _Tab.cast:
        final cardW = personCardWidth(size.width);
        return DetailCarousel(
          itemCount: _cast.length,
          itemWidth: cardW,
          height: cardW + 70,
          gap: 20,
          selectedIndex: _castCol,
          itemBuilder: (context, i) {
            final c = _cast[i];
            return PersonCard(
              name: c.name,
              role: c.role,
              imageUrl: c.profileUrl(),
              width: cardW,
              selected: _rowActive(_ContentRow.cast, rows) && i == _castCol,
            );
          },
        );
      case _Tab.moreLikeThis:
        // The same poster card, chips and proportions as Discover's own rows.
        final cardW = (size.width * 0.115).clamp(150.0, 240.0);
        final requested = ref.watch(requestedTmdbIdsProvider);
        return DetailCarousel(
          itemCount: _similar.length,
          itemWidth: cardW,
          height: cardW / (2 / 3) * 1.08,
          selectedIndex: _similarCol,
          itemBuilder: (context, i) {
            final it = _similar[i];
            return Center(
              child: DiscoverCard(
                item: it,
                width: cardW,
                tag: it.tagWithLocalOverride(requested),
                selected:
                    _rowActive(_ContentRow.similar, rows) && i == _similarCol,
                onTap: () => _open(it),
              ),
            );
          },
        );
      case null:
        return const SizedBox.shrink();
    }
  }

  /// The "More" drawer, in the same two shapes the library page uses: bare in
  /// the dead space right of the copy for the modern layout, HBO's opaque
  /// column over a dimmed page for the classic one.
  Widget _buildDrawer(Size size, DiscoverDetails? details) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: _infoOpen ? 1 : 0),
      duration: VixeoMotion.base,
      curve: VixeoMotion.emphasized,
      builder: (context, t, _) {
        if (t == 0) return const SizedBox.shrink();
        final bare = _layout == DetailLayout.modern;
        final copyRight =
            kDetailGutter +
            kDetailPosterWidth +
            kDetailPosterGap +
            size.width * 0.36;
        const gap = 56.0;
        final panelWidth = bare
            ? size.width - copyRight - gap - kDetailGutter
            : size.width * 0.40;
        final inset = bare ? kDetailGutter : 0.0;
        return Stack(
          fit: StackFit.expand,
          children: [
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
                offset: Offset((panelWidth + inset) * (1 - t), 0),
                child: Opacity(
                  opacity: bare ? t : 1,
                  child: InfoPanel(
                    key: ValueKey(_infoOpens),
                    title: _item.title,
                    overview: _item.overview,
                    sections: _infoSections(details),
                    bare: bare,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  List<InfoSection> _infoSections(DiscoverDetails? d) {
    if (d == null) return const [];
    final starring = d.cast.take(6).map((c) => c.name).join(', ');
    return [
      for (final (label, value) in [
        ('Starring', starring),
        (_isSeries ? 'Created By' : 'Directed By', d.makers.join(', ')),
        ('Genres', d.genres.join(', ')),
        (_isSeries ? 'Network' : 'Studio', d.studios.take(3).join(', ')),
        ('Rated', d.certification ?? ''),
        ('Status', d.status ?? ''),
      ])
        if (value.isNotEmpty) InfoSection(label, value),
    ];
  }
}
