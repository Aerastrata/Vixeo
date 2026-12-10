import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app.dart';
import '../../core/widgets/tab_focus_shell.dart';
import '../../core/widgets/media_row.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/genre_palette.dart';
import '../../core/util/art_precacher.dart';
import '../../core/util/pixels.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/hero_billboard.dart';
import '../../services/vixeo_ratings_service.dart';
import '../../services/seerr_service.dart';
import '../detail/detail_screen.dart';
import 'discover_actions.dart';
import 'discover_browse_screen.dart';
import 'discover_controller.dart';
import 'discover_detail_screen.dart';
import 'discover_item.dart';
import 'widgets/discover_card.dart';
import 'widgets/discover_hover_hero.dart';
import 'widgets/discover_spotlight.dart';
import 'widgets/discover_static_hero.dart';

/// The Discover tab: a Seerr-backed feed of trending/popular/upcoming titles,
/// recent requests, genre tiles, and network tiles — rendered as Vixeo poster
/// rows with full keyboard navigation and a one-tap Request action. Quiet
/// prompt when Seerr isn't configured yet.
class DiscoverScreen extends ConsumerWidget {
  const DiscoverScreen({
    super.key,
    this.isActive = true,
    this.openNavRail,
    this.contentFocus,
  });

  /// Whether this is the currently-selected tab in the app shell. The shell's
  /// [IndexedStack] keeps every tab mounted, so this is passed explicitly — it's
  /// how the hover preview's trailer knows to pause when another tab is showing.
  final bool isActive;

  /// Requests keyboard focus (and thus opens) the app shell's side nav rail.
  /// Called when the keyboard selector is already at the leftmost column of a
  /// row and arrowLeft is pressed again — that edge has nowhere else to go.
  final VoidCallback? openNavRail;

  /// Shell-owned focus node for this tab's content, so arrowing right out of
  /// the nav rail lands focus here. Null falls back to an internal node.
  final FocusNode? contentFocus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Widget idle(Widget child) => TabFocusShell(
      contentFocus: contentFocus,
      openNavRail: openNavRail,
      child: child,
    );

    if (!ref.watch(seerrAvailableProvider)) return idle(const _NotConfigured());

    final async = ref.watch(discoverSectionsProvider);

    return async.when(
      loading: () => idle(const Center(child: VixeoLoader())),
      error: (e, _) => idle(
        _Message(
          icon: Icons.cloud_off_rounded,
          text: 'Could not reach Seerr.\n$e',
        ),
      ),
      data: (sections) {
        if (sections.isEmpty) {
          return idle(
            const _Message(
              icon: Icons.travel_explore_rounded,
              text: 'Nothing to discover right now.',
            ),
          );
        }
        return _DiscoverList(
          sections: sections,
          isActive: isActive,
          openNavRail: openNavRail,
          contentFocus: contentFocus,
        );
      },
    );
  }
}

/// The number of horizontally-selectable cells in a section. Poster rows carry
/// one extra cell — the trailing "More" tile — when they have a browse fetcher.
int _sectionLength(DiscoverSection s) => switch (s) {
  PosterSection() => s.items.length + (s.more != null ? 1 : 0),
  GenreSection() => s.genres.length,
  NetworkSection() => s.networks.length,
  StudioSection() => s.studios.length,
};

class _DiscoverList extends ConsumerStatefulWidget {
  const _DiscoverList({
    required this.sections,
    required this.isActive,
    required this.openNavRail,
    this.contentFocus,
  });

  final List<DiscoverSection> sections;
  final bool isActive;
  final VoidCallback? openNavRail;
  final FocusNode? contentFocus;

  @override
  ConsumerState<_DiscoverList> createState() => _DiscoverListState();
}

class _DiscoverListState extends ConsumerState<_DiscoverList> with RouteAware {
  final FocusNode _ownFocus = FocusNode(debugLabel: 'DiscoverContent');
  FocusNode get _contentFocus => widget.contentFocus ?? _ownFocus;
  final ScrollController _pageScroll = ScrollController();

  late List<int> _selected;
  late List<GlobalKey> _rowKeys;

  /// The focused row, or -1 while the spotlight hero holds the keyboard —
  /// which is where the tab opens, the same as Home.
  int _rowIndex = -1;

  bool get _onHero => _rowIndex < 0;

  final DiscoverSpotlightController _spotlight = DiscoverSpotlightController();

  /// 0 = the spotlight's primary button, 1 = More Info.
  int _heroButton = 0;

  /// The title the spotlight is showing, kept in step through
  /// [DiscoverSpotlight.onCurrentChanged] so Select acts on what's on screen.
  DiscoverItem? _spotlightCurrent;

  /// The spotlight's slides: the head of the first poster row (Trending),
  /// limited to titles with backdrop art — a slide without one is a blank
  /// stage behind a title.
  List<DiscoverItem> get _spotlightItems {
    for (final s in widget.sections) {
      if (s is PosterSection) {
        return [
          for (final it in s.items)
            if (it.backdropPath != null) it,
        ].take(8).toList();
      }
    }
    return const [];
  }

  /// Gates the hover preview's trailer: true only while a poster is focused and
  /// this tab is visible on top.
  final ValueNotifier<bool> _hoverActive = ValueNotifier<bool>(false);

  /// Last poster shown in the preview pane; kept so it has something to display
  /// while it fades back out (e.g. when focus moves onto a genre row).
  DiscoverItem? _lastPreview;

  /// Last genre/network/studio hero shown, kept so the static hero has something
  /// to display while it fades back out (e.g. when focus moves onto a poster).
  DiscoverHeroSpec? _lastHero;

  /// False while this tab is covered by a pushed route (a discover/detail page),
  /// as reported by [vixeoRouteObserver]. Combined with [_DiscoverList.isActive]
  /// to pause the preview trailer when it isn't on screen.
  bool _routeVisible = true;

  /// Holds the warming off until the selection stops moving, so a held d-pad
  /// queues no work at all and only the poster you actually land near is
  /// prepared.
  Timer? _warmTimer;
  static const Duration _warmSettle = Duration(milliseconds: 180);

  /// Holds the artwork warming off until the selection stops moving. Warming
  /// fires from [_recompute], which runs on *every* keypress, so on a fast
  /// scroll it was queueing a backdrop plus a logo decode for three posters per
  /// press — work that lands on the UI isolate and competes with the posters
  /// the row is actually trying to draw. Held-down arrows outran it, which is
  /// both the stutter and the "catching up with the images" you can see.
  @override
  void initState() {
    super.initState();
    _selected = List<int>.filled(widget.sections.length, 0);
    _rowKeys = List<GlobalKey>.generate(
      widget.sections.length,
      (_) => GlobalKey(),
    );
    _recompute();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null) vixeoRouteObserver.subscribe(this, route);
  }

  @override
  void didUpdateWidget(covariant _DiscoverList old) {
    super.didUpdateWidget(old);
    if (old.sections.length != widget.sections.length) {
      _selected = List<int>.filled(widget.sections.length, 0);
      _rowKeys = List<GlobalKey>.generate(
        widget.sections.length,
        (_) => GlobalKey(),
      );
      _rowIndex = _rowIndex.clamp(-1, widget.sections.length - 1);
    }
    if (old.isActive != widget.isActive) _recompute();
  }

  @override
  void didPushNext() {
    // A discover detail page was pushed on top of this tab.
    _routeVisible = false;
    _recompute();
  }

  @override
  void didPopNext() {
    // Back on top after the covering route was popped.
    _routeVisible = true;
    _recompute();
  }

  @override
  void dispose() {
    vixeoRouteObserver.unsubscribe(this);
    _warmTimer?.cancel();
    _ownFocus.dispose();
    _pageScroll.dispose();
    _hoverActive.dispose();
    super.dispose();
  }

  /// The focused poster while a [PosterSection] row is active, else null (genre,
  /// network and studio rows have no title to preview).
  DiscoverItem? get _focusedItem {
    final sections = widget.sections;
    if (sections.isEmpty || _onHero) return null;
    final section = sections[_rowIndex.clamp(0, sections.length - 1)];
    if (section is! PosterSection || section.items.isEmpty) return null;
    final col = _selected[_rowIndex];
    // The trailing "More" cell has no title to preview.
    if (col >= section.items.length) return null;
    return section.items[col.clamp(0, section.items.length - 1)];
  }

  /// The focused genre/network/studio cell distilled to a static-hero spec, or
  /// null while a poster (or nothing) is focused.
  DiscoverHeroSpec? get _focusedHero {
    final sections = widget.sections;
    if (sections.isEmpty || _onHero) return null;
    final section = sections[_rowIndex.clamp(0, sections.length - 1)];
    final col = _selected[_rowIndex];
    switch (section) {
      case PosterSection():
        return null;
      case GenreSection():
        if (section.genres.isEmpty) return null;
        final g = section.genres[col.clamp(0, section.genres.length - 1)];
        return DiscoverHeroSpec(
          kind: DiscoverHeroKind.genre,
          name: g.name,
          artUrl: g.backdropUrl(width: 1280),
        );
      case NetworkSection():
        if (section.networks.isEmpty) return null;
        final n = section.networks[col.clamp(0, section.networks.length - 1)];
        return DiscoverHeroSpec(
          kind: DiscoverHeroKind.network,
          name: n.name,
          logoUrl: n.logoUrl(width: 500),
          artUrl: n.backdropUrl(width: 1280),
        );
      case StudioSection():
        if (section.studios.isEmpty) return null;
        final s = section.studios[col.clamp(0, section.studios.length - 1)];
        return DiscoverHeroSpec(
          kind: DiscoverHeroKind.studio,
          name: s.name,
          logoUrl: s.logoUrl(width: 500),
          artUrl: s.backdropUrl(width: 1280),
        );
    }
  }

  /// Refreshes the preview: tracks the focused poster, gates the trailer on tab
  /// visibility, and warms neighbouring backdrops so arrowing feels instant.
  void _recompute() {
    final focused = _focusedItem;
    if (focused != null) _lastPreview = focused;
    final hero = _focusedHero;
    if (hero != null) _lastHero = hero;
    final canPlay = widget.isActive && _routeVisible;
    _hoverActive.value = canPlay && focused != null;
    _warmTimer?.cancel();
    _warmTimer = Timer(_warmSettle, () {
      if (mounted) _warmNeighbours();
    });
  }

  /// Precaches the hover backdrops for the posters immediately left/right of the
  /// current selection so arrowing onto them is a cache hit.
  void _warmNeighbours() {
    final sections = widget.sections;
    if (sections.isEmpty || _onHero) return;
    final section = sections[_rowIndex.clamp(0, sections.length - 1)];
    if (section is! PosterSection) return;
    final items = section.items;
    final sel = _selected[_rowIndex.clamp(0, sections.length - 1)];
    for (final i in [sel, sel - 1, sel + 1]) {
      if (i < 0 || i >= items.length) continue;
      warmDiscoverBackdrop(context, items[i]);
      // The title too. Resolving the logo only once a poster is focused is why
      // it arrived a beat after you got there; the neighbours now have theirs
      // ready before you arrow on. Two small lookups and two small decodes per
      // settle — not the ±8 backdrop window that made scrolling stutter.
      warmDiscoverLogo(ref, context, items[i]);
    }
  }

  void _ensureRowVisible() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Back on the spotlight: the rows return to their resting place under
      // its fold.
      if (_onHero) {
        if (_pageScroll.hasClients) {
          _pageScroll.animateTo(
            0,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
          );
        }
        return;
      }
      if (_rowIndex >= _rowKeys.length) return;
      final ctx = _rowKeys[_rowIndex].currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
          // Flush the focused row to the top of the list, directly beneath the
          // hero pane. Any positive alignment would leave a gap that the bottom
          // of the row above pokes through.
          alignment: 0.0,
        );
      }
    });
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final sections = widget.sections;
    if (sections.isEmpty) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final isSelect =
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space;

    // --- On the spotlight, exactly as Home's ---
    if (_onHero) {
      if (key == LogicalKeyboardKey.arrowRight) {
        // Primary → More Info, then past the edge to the next slide.
        if (_heroButton < 1) {
          setState(() => _heroButton += 1);
        } else {
          _spotlight.next();
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowLeft) {
        if (_heroButton > 0) {
          setState(() => _heroButton -= 1);
        } else {
          _spotlight.previous();
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        setState(() => _rowIndex = 0);
        _ensureRowVisible();
        _recompute();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowUp) return KeyEventResult.handled;
      if (isSelect) {
        final item = _spotlightCurrent;
        if (item != null) {
          if (_heroButton == 0 && !item.inLibrary) {
            requestDiscoverItem(context, ref, item);
          } else {
            _open(item);
          }
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.arrowRight) {
      setState(() {
        final len = _sectionLength(sections[_rowIndex]);
        if (len > 0) {
          _selected[_rowIndex] = (_selected[_rowIndex] + 1).clamp(0, len - 1);
        }
      });
      _recompute();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (_selected[_rowIndex] > 0) {
        setState(() => _selected[_rowIndex] -= 1);
        _recompute();
      } else {
        // Already at the leftmost column — nowhere further to go in the
        // content, so hand focus to the side nav rail instead of swallowing
        // the keypress.
        widget.openNavRail?.call();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      setState(() => _rowIndex = (_rowIndex + 1).clamp(0, sections.length - 1));
      _ensureRowVisible();
      _recompute();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      // Up off the first row returns to the spotlight, when there is one.
      final floor = _spotlightItems.isEmpty ? 0 : -1;
      setState(
        () => _rowIndex = (_rowIndex - 1).clamp(floor, sections.length - 1),
      );
      _ensureRowVisible();
      _recompute();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space) {
      _activateSelected();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _activateSelected() {
    final section = widget.sections[_rowIndex];
    final col = _selected[_rowIndex];
    switch (section) {
      case PosterSection():
        if (col >= 0 && col < section.items.length) {
          _open(section.items[col]);
        } else if (section.more != null) {
          _openMore(section);
        }
      case GenreSection():
        if (col >= 0 && col < section.genres.length) {
          _openGenre(section.genres[col]);
        }
      case NetworkSection():
        if (col >= 0 && col < section.networks.length) {
          _openNetwork(section.networks[col]);
        }
      case StudioSection():
        if (col >= 0 && col < section.studios.length) {
          _openStudio(section.studios[col]);
        }
    }
  }

  /// Opens a title's detail page. If Seerr says it's already in the Jellyfin
  /// library, opens the real Jellyfin detail page (with Play); otherwise the
  /// request-only discover detail page.
  void _open(DiscoverItem item) {
    // Warm ratings ahead of the push so they're already there when the detail
    // page paints, rather than popping in a beat later.
    prefetchVixeoRatings(ref, mediaType: item.mediaType, tmdbId: item.tmdbId);
    final route = item.jellyfinMediaId != null
        ? DetailScreen.route(item.jellyfinMediaId!)
        : DiscoverDetailScreen.route(item);
    Navigator.of(context).push(route);
  }

  /// Opens the full paginated browse behind a poster row's "More" tile.
  void _openMore(PosterSection section) {
    final more = section.more;
    if (more == null) return;
    Navigator.of(
      context,
    ).push(DiscoverBrowseScreen.route(title: section.title, fetchPage: more));
  }

  void _openGenre(DiscoverGenre genre) {
    final seerr = ref.read(seerrServiceProvider);
    Navigator.of(context).push(
      DiscoverBrowseScreen.route(
        title: genre.name,
        fetchSorted: (sort, page) => seerr.discoverSorted(
          tv: genre.mediaType == 'tv',
          genre: genre.id,
          sort: sort,
          page: page,
        ),
      ),
    );
  }

  void _openNetwork(DiscoverNetwork network) {
    final seerr = ref.read(seerrServiceProvider);
    Navigator.of(context).push(
      DiscoverBrowseScreen.route(
        title: network.name,
        fetchSorted: (sort, page) => seerr.discoverSorted(
          tv: true,
          network: network.id,
          sort: sort,
          page: page,
        ),
      ),
    );
  }

  void _openStudio(DiscoverStudio studio) {
    final seerr = ref.read(seerrServiceProvider);
    Navigator.of(context).push(
      DiscoverBrowseScreen.route(
        title: studio.name,
        fetchSorted: (sort, page) => seerr.discoverSorted(
          tv: false,
          studio: studio.id,
          sort: sort,
          page: page,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sections = widget.sections;
    final requestedIds = ref.watch(requestedTmdbIdsProvider);
    final screenH = MediaQuery.sizeOf(context).height;
    final previewH = discoverPreviewHeight(context);
    final spotlightH = heroBillboardHeight(context);
    final spotlightItems = _spotlightItems;
    final hasSpotlight = spotlightItems.isNotEmpty;
    final previewItem = _lastPreview;
    final heroSpec = _lastHero;
    // The pane stands up whenever a cell is focused: a poster shows the trailer
    // hover hero, a genre/network/studio shows the still static hero. On the
    // spotlight it is the spotlight's own tall fold, transparent, so the
    // full-screen hero behind shows through with the first row peeking under.
    final showTrailer = _focusedItem != null;
    final showStatic = _focusedHero != null;
    final paneH = _onHero
        ? spotlightH
        : (showTrailer || showStatic)
        ? previewH
        : 0.0;
    // How far the art overflows below its pane, behind the first row, so the art
    // + bottom fade sits behind the row tops rather than stopping cleanly above
    // them.
    const hoverArtOverlap = 150.0;
    // Keeps the spotlight's title and buttons above the row peeking over the
    // bottom fold — Home's own inset.
    final heroInset = (screenH - spotlightH) + 44;

    return Focus(
      focusNode: _contentFocus,
      autofocus: true,
      onKeyEvent: _handleKey,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Full-screen spotlight behind everything, as on Home. Opacity 0
          // while browsing skips its paint outright but keeps it built, so its
          // rotation and current slide survive the trip into the rows.
          if (hasSpotlight)
            Positioned.fill(
              child: Opacity(
                opacity: _onHero ? 1 : 0,
                child: DiscoverSpotlight(
                  items: spotlightItems,
                  controller: _spotlight,
                  focusedButton: _onHero ? _heroButton : null,
                  contentBottomInset: heroInset,
                  onCurrentChanged: (item) => _spotlightCurrent = item,
                  onPrimary: (item) => item.inLibrary
                      ? _open(item)
                      : requestDiscoverItem(context, ref, item),
                  onInfo: _open,
                ),
              ),
            ),
          // Opaque canvas over the spotlight while browsing. Snaps rather than
          // fades, for the reason Home gives: a fade showed the billboard
          // dissolving under the preview banner.
          if (hasSpotlight && !_onHero)
            const Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(color: VixeoColors.canvas),
              ),
            ),
          SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AnimatedContainer(
                  height: paneH,
                  duration: const Duration(milliseconds: 320),
                  curve: Curves.easeOutCubic,
                  child: _onHero
                      ? null
                      : (previewItem == null && heroSpec == null)
                      ? null
                      : _previewPane(
                          previewItem: previewItem,
                          heroSpec: heroSpec,
                          showStatic: showStatic,
                          previewH: previewH,
                          hoverArtOverlap: hoverArtOverlap,
                        ),
                ),
                Expanded(
                  child: ListView(
                    controller: _pageScroll,
                    padding: EdgeInsets.only(
                      top: 24,
                      bottom: (screenH - previewH).clamp(120.0, screenH),
                    ),
                    children: [
                      for (var i = 0; i < sections.length; i++) ...[
                        KeyedSubtree(
                          key: _rowKeys[i],
                          // A row stepped past stops painting outright rather
                          // than riding up across the banner — Home measured
                          // that any fade at all leaves a ghost of poster
                          // bottoms over the art.
                          child: Opacity(
                            opacity: !_onHero && i < _rowIndex ? 0.0 : 1.0,
                            child: _sectionRow(
                              sections[i],
                              selectedIndex: _selected[i],
                              active: _rowIndex == i,
                              requestedIds: requestedIds,
                            ),
                          ),
                        ),
                        if (i != sections.length - 1)
                          const SizedBox(height: 36),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// The browsing banner: the focused poster's trailer hero, or the still hero
  /// for a genre, network or studio.
  Widget _previewPane({
    required DiscoverItem? previewItem,
    required DiscoverHeroSpec? heroSpec,
    required bool showStatic,
    required double previewH,
    required double hoverArtOverlap,
  }) {
    return Stack(
      fit: StackFit.expand,
      children: [
        // Static hero (genre/network/studio) sits underneath,
        // fading in when a non-poster row is focused. Like the
        // trailer hero, its art box is grown taller than the pane
        // and top-aligned so it overflows down behind the first
        // row of cards.
        if (heroSpec != null)
          IgnorePointer(
            child: AnimatedOpacity(
              opacity: showStatic ? 1 : 0,
              duration: Duration(milliseconds: showStatic ? 260 : 140),
              curve: Curves.easeOut,
              child: OverflowBox(
                alignment: Alignment.topCenter,
                minHeight: 0,
                maxHeight: previewH + hoverArtOverlap,
                child: DiscoverStaticHero(
                  spec: heroSpec,
                  contentBottomInset: hoverArtOverlap + 64,
                ),
              ),
            ),
          ),
        // Trailer hover hero (posters) sits on top, gated by the
        // trailer's active flag.
        if (previewItem != null)
          ValueListenableBuilder<bool>(
            valueListenable: _hoverActive,
            builder: (_, on, child) => IgnorePointer(
              ignoring: !on,
              child: AnimatedOpacity(
                opacity: on ? 1 : 0,
                duration: Duration(milliseconds: on ? 260 : 140),
                curve: Curves.easeOut,
                child: child,
              ),
            ),
            // The art box is grown taller than the pane and
            // top-aligned so it overflows downward behind the
            // first poster row. The info block is lifted by the
            // same overlap so the copy stays above the posters.
            child: OverflowBox(
              alignment: Alignment.topCenter,
              minHeight: 0,
              maxHeight: previewH + hoverArtOverlap,
              child: DiscoverHoverHero(
                item: previewItem,
                active: _hoverActive,
                contentBottomInset: hoverArtOverlap + 64,
              ),
            ),
          ),
      ],
    );
  }

  Widget _sectionRow(
    DiscoverSection section, {
    required int selectedIndex,
    required bool active,
    required Set<int> requestedIds,
  }) {
    switch (section) {
      case PosterSection():
        return _PosterRowView(
          title: section.title,
          items: section.items,
          hasMore: section.more != null,
          selectedIndex: selectedIndex,
          active: active,
          requestedIds: requestedIds,
          onOpen: _open,
          onMore: () => _openMore(section),
        );
      case GenreSection():
        return _GenreRowView(
          title: section.title,
          genres: section.genres,
          selectedIndex: selectedIndex,
          active: active,
          onOpen: _openGenre,
        );
      case NetworkSection():
        return _LogoRowView(
          title: section.title,
          count: section.networks.length,
          logoUrlAt: (i) => section.networks[i].logoUrl(),
          nameAt: (i) => section.networks[i].name,
          selectedIndex: selectedIndex,
          active: active,
          onOpen: (i) => _openNetwork(section.networks[i]),
        );
      case StudioSection():
        return _LogoRowView(
          title: section.title,
          count: section.studios.length,
          logoUrlAt: (i) => section.studios[i].logoUrl(),
          nameAt: (i) => section.studios[i].name,
          selectedIndex: selectedIndex,
          active: active,
          onOpen: (i) => _openStudio(section.studios[i]),
        );
    }
  }
}

/// A horizontal carousel that pins its selected cell into view, shared by every
/// Discover row type. [itemWidth] drives the scroll step; [itemBuilder] renders
/// each cell given whether it's the active selection.
class _CarouselRow extends StatefulWidget {
  const _CarouselRow({
    required this.title,
    required this.itemCount,
    required this.itemWidth,
    required this.rowHeight,
    required this.selectedIndex,
    required this.active,
    required this.itemBuilder,
  });

  final String title;
  final int itemCount;
  final double itemWidth;
  final double rowHeight;
  final int selectedIndex;
  final bool active;
  final Widget Function(BuildContext, int, bool selected) itemBuilder;

  @override
  State<_CarouselRow> createState() => _CarouselRowState();
}

class _CarouselRowState extends State<_CarouselRow> {
  final ScrollController _controller = ScrollController();

  @override
  void didUpdateWidget(covariant _CarouselRow old) {
    super.didUpdateWidget(old);
    if (old.selectedIndex != widget.selectedIndex) _pinSelected();
  }

  void _pinSelected() {
    if (!_controller.hasClients) return;
    final step = widget.itemWidth + 16;
    final target = (widget.selectedIndex * step).clamp(
      0.0,
      _controller.position.maxScrollExtent,
    );
    _controller.animateTo(
      target,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        RowHeader(widget.title, active: widget.active),
        SizedBox(
          height: widget.rowHeight,
          child: RailEdgeFade(
            dimmed: !widget.active,
            child: ListView.separated(
              controller: _controller,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(left: 148, right: 48),
              clipBehavior: Clip.none,
              itemCount: widget.itemCount,
              separatorBuilder: (_, _) => const SizedBox(width: 16),
              itemBuilder: (context, i) => Center(
                child: widget.itemBuilder(
                  context,
                  i,
                  widget.active && i == widget.selectedIndex,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// A poster carousel (trending, popular, upcoming, recent requests…), optionally
/// capped by a trailing "More" tile that opens the full paginated browse.
class _PosterRowView extends StatelessWidget {
  const _PosterRowView({
    required this.title,
    required this.items,
    required this.hasMore,
    required this.selectedIndex,
    required this.active,
    required this.requestedIds,
    required this.onOpen,
    required this.onMore,
  });

  final String title;
  final List<DiscoverItem> items;
  final bool hasMore;
  final int selectedIndex;
  final bool active;
  final Set<int> requestedIds;
  final ValueChanged<DiscoverItem> onOpen;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final screenW = MediaQuery.sizeOf(context).width;
    final cardW = (screenW * 0.115).clamp(150.0, 240.0);
    final cardH = cardW / (2 / 3);
    // Warm the whole row's posters to the on-disk cache so they're decoded and
    // ready as the user scrolls, rather than streaming in on demand. Cheap and
    // idempotent (ArtPrecacher dedupes), so calling it each build is fine.
    ArtPrecacher.instance.warm([
      for (final it in items)
        if (it.posterUrl() case final String u) u,
    ]);
    return _CarouselRow(
      title: title,
      itemCount: items.length + (hasMore ? 1 : 0),
      itemWidth: cardW,
      rowHeight: cardH * 1.08,
      selectedIndex: selectedIndex,
      active: active,
      itemBuilder: (context, i, selected) {
        if (i >= items.length) {
          return _MoreCard(
            posters: [
              for (final it in items.take(4))
                if (it.posterUrl() != null) it.posterUrl()!,
            ],
            width: cardW,
            selected: selected,
            onTap: onMore,
          );
        }
        final item = items[i];
        return DiscoverCard(
          item: item,
          width: cardW,
          selected: selected,
          tag: item.tagWithLocalOverride(requestedIds),
          onTap: () => onOpen(item),
        );
      },
    );
  }
}

/// The trailing "More" tile at the end of a poster row: a 2×2 collage of the
/// row's first four posters under a dimming scrim with a "More" label, matching
/// Seerr's "See More". Opens the full paginated browse of that collection.
class _MoreCard extends StatefulWidget {
  const _MoreCard({
    required this.posters,
    required this.width,
    required this.selected,
    required this.onTap,
  });

  final List<String> posters;
  final double width;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_MoreCard> createState() => _MoreCardState();
}

class _MoreCardState extends State<_MoreCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final active = _hover || widget.selected;
    final height = widget.width / (2 / 3);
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
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            width: widget.width,
            height: height,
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
                  _collage(),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0xCC050505), Color(0xE6050505)],
                      ),
                    ),
                  ),
                  const Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.arrow_forward_rounded,
                          color: Colors.white,
                          size: 34,
                        ),
                        SizedBox(height: 8),
                        Text(
                          'More',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// A 2×2 grid of the row's leading posters behind the scrim. Falls back to a
  /// flat surface when there aren't enough posters with art.
  Widget _collage() {
    if (widget.posters.isEmpty) {
      return const ColoredBox(color: VixeoColors.surfaceHigh);
    }
    Widget tile(int i) => i < widget.posters.length
        ? CachedNetworkImage(
            imageUrl: widget.posters[i],
            fit: BoxFit.cover,
            // A quarter-tile of the card, decoded at that size — not at the
            // poster's full rendition.
            memCacheWidth: (widget.width / 2 * effectivePixelRatio(context))
                .round(),
            placeholder: (_, _) =>
                const ColoredBox(color: VixeoColors.surfaceHigh),
            errorWidget: (_, _, _) =>
                const ColoredBox(color: VixeoColors.surfaceHigh),
          )
        : const ColoredBox(color: VixeoColors.surfaceHigh);
    return Column(
      children: [
        Expanded(
          child: Row(
            children: [
              Expanded(child: tile(0)),
              Expanded(child: tile(1)),
            ],
          ),
        ),
        Expanded(
          child: Row(
            children: [
              Expanded(child: tile(2)),
              Expanded(child: tile(3)),
            ],
          ),
        ),
      ],
    );
  }
}

/// A carousel of tinted genre tiles.
class _GenreRowView extends StatelessWidget {
  const _GenreRowView({
    required this.title,
    required this.genres,
    required this.selectedIndex,
    required this.active,
    required this.onOpen,
  });

  final String title;
  final List<DiscoverGenre> genres;
  final int selectedIndex;
  final bool active;
  final ValueChanged<DiscoverGenre> onOpen;

  @override
  Widget build(BuildContext context) {
    final screenW = MediaQuery.sizeOf(context).width;
    final cardW = (screenW * 0.16).clamp(220.0, 300.0);
    final cardH = cardW * 0.6;
    return _CarouselRow(
      title: title,
      itemCount: genres.length,
      itemWidth: cardW,
      rowHeight: cardH * 1.08,
      selectedIndex: selectedIndex,
      active: active,
      itemBuilder: (context, i, selected) => _GenreCard(
        genre: genres[i],
        width: cardW,
        height: cardH,
        selected: selected,
        onTap: () => onOpen(genres[i]),
      ),
    );
  }
}

/// A carousel of logo tiles (networks and studios), each a glass card showing
/// the provider's real logo. Indexed accessors keep it agnostic to whether the
/// row is networks or studios.
class _LogoRowView extends StatelessWidget {
  const _LogoRowView({
    required this.title,
    required this.count,
    required this.logoUrlAt,
    required this.nameAt,
    required this.selectedIndex,
    required this.active,
    required this.onOpen,
  });

  final String title;
  final int count;
  final String? Function(int) logoUrlAt;
  final String Function(int) nameAt;
  final int selectedIndex;
  final bool active;
  final ValueChanged<int> onOpen;

  @override
  Widget build(BuildContext context) {
    final screenW = MediaQuery.sizeOf(context).width;
    final cardW = (screenW * 0.16).clamp(220.0, 300.0);
    final cardH = cardW * 0.6;
    return _CarouselRow(
      title: title,
      itemCount: count,
      itemWidth: cardW,
      rowHeight: cardH * 1.08,
      selectedIndex: selectedIndex,
      active: active,
      itemBuilder: (context, i, selected) => _LogoCard(
        logoUrl: logoUrlAt(i),
        name: nameAt(i),
        width: cardW,
        height: cardH,
        selected: selected,
        onTap: () => onOpen(i),
      ),
    );
  }
}

/// A landscape genre tile: a representative backdrop under an aurora-tinted wash
/// with the genre name, lifting with an aurora ring on hover/selection.
class _GenreCard extends StatefulWidget {
  const _GenreCard({
    required this.genre,
    required this.width,
    required this.height,
    required this.selected,
    required this.onTap,
  });

  final DiscoverGenre genre;
  final double width;
  final double height;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_GenreCard> createState() => _GenreCardState();
}

class _GenreCardState extends State<_GenreCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final active = _hover || widget.selected;
    final url = widget.genre.backdropUrl();
    final tint = genreColor(widget.genre.name);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: active ? 1.04 : 1.0,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            width: widget.width,
            height: widget.height,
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
                  // Parallax: the art zooms in behind the fixed rounded frame
                  // while the whole card lifts, matching the poster cards' feel.
                  AnimatedScale(
                    scale: active ? 1.08 : 1.0,
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOut,
                    child: url != null
                        ? CachedNetworkImage(
                            imageUrl: url,
                            fit: BoxFit.cover,
                            // At the size the tile draws it (with room for the
                            // focus zoom). Left at TMDB's full w780 rendition,
                            // every genre tile on the tab held a 1.4 MB GPU
                            // texture for as long as the tab stayed mounted —
                            // including underneath every page opened from it.
                            memCacheWidth:
                                (widget.width *
                                        1.08 *
                                        effectivePixelRatio(context))
                                    .round(),
                            placeholder: (_, _) => const ColoredBox(
                              color: VixeoColors.surfaceHigh,
                            ),
                            errorWidget: (_, _, _) => const ColoredBox(
                              color: VixeoColors.surfaceHigh,
                            ),
                          )
                        : const ColoredBox(color: VixeoColors.surfaceHigh),
                  ),
                  // Per-genre colour wash (Seerr-style), diagonally fading so the
                  // art still reads through the lighter corner.
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.bottomLeft,
                        end: Alignment.topRight,
                        colors: [
                          tint.withValues(alpha: 0.88),
                          tint.withValues(alpha: 0.34),
                        ],
                      ),
                    ),
                  ),
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Text(
                        widget.genre.name,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 24,
                          fontWeight: FontWeight.w800,
                          shadows: [
                            Shadow(color: Color(0xAA000000), blurRadius: 8),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A landscape logo tile (network or studio): a glass card showing the
/// provider's real TMDB logo, lifting with an aurora ring on hover/selection.
/// Falls back to the name if the logo is missing or fails to load.
class _LogoCard extends StatefulWidget {
  const _LogoCard({
    required this.logoUrl,
    required this.name,
    required this.width,
    required this.height,
    required this.selected,
    required this.onTap,
  });

  final String? logoUrl;
  final String name;
  final double width;
  final double height;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_LogoCard> createState() => _LogoCardState();
}

class _LogoCardState extends State<_LogoCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final active = _hover || widget.selected;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: active ? 1.04 : 1.0,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            width: widget.width,
            height: widget.height,
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 18),
            decoration: BoxDecoration(
              color: VixeoSpace.glassFill,
              borderRadius: BorderRadius.circular(VixeoSpace.cardRadius),
              border: Border.all(
                color: active ? VixeoColors.ring : VixeoSpace.glassBorder,
                width: active ? 2 : 1,
              ),
              boxShadow: active ? VixeoFocus.ringShadow : null,
            ),
            child: widget.logoUrl == null
                ? _name()
                : CachedNetworkImage(
                    // The logo URL already renders white via TMDB's duotone
                    // filter (see DiscoverNetwork.logoUrl), matching Seerr.
                    imageUrl: widget.logoUrl!,
                    fit: BoxFit.contain,
                    memCacheWidth: (widget.width * effectivePixelRatio(context))
                        .round(),
                    placeholder: (_, _) => const SizedBox.shrink(),
                    errorWidget: (_, _, _) => _name(),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _name() => Center(
    child: Text(
      widget.name,
      textAlign: TextAlign.center,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 22,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

/// Shown when no Seerr server has been set up yet — points the user at
/// Settings rather than leaving the tab blank.
class _NotConfigured extends StatelessWidget {
  const _NotConfigured();

  @override
  Widget build(BuildContext context) {
    return const _Message(
      icon: Icons.travel_explore_rounded,
      text:
          'Connect a Seerr server in Settings to discover\n'
          'trending and popular titles.',
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: VixeoColors.textMuted, size: 44),
            const SizedBox(height: 14),
            Text(
              text,
              textAlign: TextAlign.center,
              style: const TextStyle(color: VixeoColors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}
