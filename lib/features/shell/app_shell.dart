import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/util/back_gate.dart';
import '../../app.dart';
import '../../core/motion.dart';
import '../../core/theme/app_theme.dart';
import '../auth/auth_controller.dart';
import '../auth/avatars.dart';
import '../auth/profile_settings.dart';
import '../categories/categories_screen.dart';
import '../discover/discover_screen.dart';
import '../home/home_controller.dart';
import '../home/home_screen.dart';
import '../mylist/my_list_screen.dart';
import '../search/search_screen.dart';
import '../settings/discovery_prefs.dart';
import '../settings/settings_screen.dart';
import '../sync/vixeo_sync_controller.dart';
import '../../services/vixeo_config_service.dart';

class _Dest {
  const _Dest(this.icon, this.label, {this.screen});
  final IconData icon;
  final String label;

  /// Index into the body [IndexedStack]. `null` marks a placeholder tile that
  /// is shown but not yet wired to a screen.
  final int? screen;
}

/// The centered nav group. Home/Search are live; the rest are placeholders for
/// now (they render and react to hover but don't navigate yet). Home sits
/// second, just under Search, and is still what the app launches on (see
/// [_AppShellState._index]); `screen` indices stay fixed to the body
/// [IndexedStack] regardless of tile order.
const _mainDestinations = [
  _Dest(Icons.search_rounded, 'Search', screen: 1),
  _Dest(Icons.home_rounded, 'Home', screen: 0),
  _Dest(Icons.travel_explore_rounded, 'Discover', screen: 3),
  _Dest(Icons.live_tv_rounded, 'TV Shows', screen: 5),
  _Dest(Icons.movie_rounded, 'Movies', screen: 6),
  _Dest(Icons.category_rounded, 'Categories', screen: 7),
  _Dest(Icons.bookmark_rounded, 'My List', screen: 4),
];

/// Body slot of the Discover tab — the one destination that can be hidden.
const int _discoverScreen = 3;

const _settingsDestination = _Dest(
  Icons.settings_rounded,
  'Settings',
  screen: 2,
);

/// Imperative handle for pulling keyboard focus onto the side nav rail from
/// outside it — used by tab content (poster rows, Discover) so that reaching
/// the leftmost column and pressing left again opens the rail instead of
/// going nowhere.
class NavRailController {
  _NavRailState? _state;

  /// Continuous open progress (0 collapsed → 1 expanded), for the shell to drive
  /// a content scrim in step with the rail. Lives here (not in the rail's State)
  /// so it survives the rail widget rebuilding.
  final ValueNotifier<double> progress = ValueNotifier<double>(0);

  void _attach(_NavRailState s) => _state = s;
  void _detach(_NavRailState s) {
    if (identical(_state, s)) _state = null;
  }

  /// Requests keyboard focus on the rail, which opens it (see
  /// [_NavRailState._onFocusChange]) and starts arrow-key navigation there.
  void focusOpen() => _state?._focusNode.requestFocus();

  /// Immediately drop focus off the rail and collapse it, skipping the
  /// mouse-exit grace delay. Used when returning to the shell so a stray focus
  /// grab during a route pop can't leave the sidebar hanging open.
  void close() => _state?._forceClose();

  /// Force the rail closed *and* suppress focus-driven opening for a short
  /// window, so that neither Flutter's focus restoration nor a leaked Back can
  /// pop the menu open while a route is popping back to the shell. Any focus
  /// that lands on the rail during the window is bounced back to the content.
  void guard() => _state?._guard();

  /// Whether the rail currently holds focus (i.e. is open).
  bool get isOpen => _state?._focusNode.hasFocus ?? false;
}

/// The authenticated shell: a slim nav rail on the left that expands on hover to
/// reveal labels. The rail is clear when collapsed and washes in a
/// background-matching gradient when open. The body is an [IndexedStack] so each
/// tab keeps its scroll state.
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> with RouteAware {
  int _index = 0;
  final NavRailController _navRailController = NavRailController();

  /// True while a route (detail, player, dialog) is pushed over the shell, per
  /// [vixeoRouteObserver]. The shell's Back handler must stay out of the way
  /// then — that Back belongs to the route on top, which pops back to the tab
  /// the user was on. Without this guard the shell's own Back logic fired on
  /// route return and yanked the user to a different tab.
  bool _routeAbove = false;

  /// Switch tabs.
  void _goToTab(int i) {
    if (i == _index) return;
    setState(() => _index = i);
  }

  /// Content focus nodes owned here, keyed by body [IndexedStack] index, for
  /// the keyboard-navigable tabs. Owned by the shell (rather than each screen)
  /// so the rail can hand focus straight to the *currently visible* tab's
  /// content when the user arrows right out of the menu — landing them on that
  /// page's first item — no matter which tab it is.
  final Map<int, FocusNode> _contentFocus = {
    0: FocusNode(debugLabel: 'HomeContent'),
    1: FocusNode(debugLabel: 'SearchContent'),
    2: FocusNode(debugLabel: 'SettingsContent'),
    3: FocusNode(debugLabel: 'DiscoverContent'),
    4: FocusNode(debugLabel: 'MyListContent'),
    5: FocusNode(debugLabel: 'TvShowsContent'),
    6: FocusNode(debugLabel: 'MoviesContent'),
    7: FocusNode(debugLabel: 'CategoriesContent'),
  };

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Watch the shell's own route so we're told when a page pushed on top of it
    // (detail, player) is popped back off — see [didPopNext].
    final route = ModalRoute.of(context);
    if (route != null) vixeoRouteObserver.subscribe(this, route);
  }

  /// A route (detail / player) was pushed over the shell.
  @override
  void didPushNext() => _routeAbove = true;

  /// A route pushed over the shell (detail / player) was popped and the shell is
  /// visible again — on the *same tab* it was left on. Flutter's focus
  /// restoration doesn't reliably return focus to the tab content here (it lands
  /// on the nav rail, opening the sidebar), so force focus back onto the active
  /// tab's content — the user is dropped exactly where they were browsing.
  @override
  void didPopNext() {
    // Guard the rail for the return window: force it closed and bounce any focus
    // that lands on it (restoration, or a leaked Back reaching the shell's
    // PopScope) back to content — so it can't auto-open. Then pull focus onto
    // the tab the user was on.
    _navRailController.guard();
    _focusContent();
    WidgetsBinding.instance.addPostFrameCallback((_) => _routeAbove = false);
  }

  @override
  void dispose() {
    vixeoRouteObserver.unsubscribe(this);
    for (final n in _contentFocus.values) {
      n.dispose();
    }
    super.dispose();
  }

  /// Moves keyboard focus onto the active tab's content (its first item). The
  /// rail collapses on its own once it loses focus. Post-frame so the target
  /// tab is on-stage before it's asked to take focus (e.g. right after a tab
  /// switch from the same keypress).
  void _focusContent() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _contentFocus[_index]?.requestFocus();
    });
  }

  /// Builds the screen for body [IndexedStack] slot [i]. [active] is whether it
  /// is the visible tab (Home/Discover pause their trailers when not active).
  Widget _buildTab(BuildContext context, int i, bool active) {
    final focus = _contentFocus[i];
    switch (i) {
      case 0:
        return HomeScreen(
          isActive: active,
          openNavRail: _navRailController.focusOpen,
          contentFocus: focus,
        );
      case 1:
        return SearchScreen(
          openNavRail: _navRailController.focusOpen,
          contentFocus: focus,
        );
      case 2:
        return SettingsScreen(
          openNavRail: _navRailController.focusOpen,
          contentFocus: focus,
        );
      case 3:
        return DiscoverScreen(
          isActive: active,
          openNavRail: _navRailController.focusOpen,
          contentFocus: focus,
        );
      case 4:
        return MyListScreen(
          openNavRail: _navRailController.focusOpen,
          contentFocus: focus,
        );
      case 5:
        return HomeScreen(
          isActive: active,
          filter: HomeFilter.series,
          openNavRail: _navRailController.focusOpen,
          contentFocus: focus,
        );
      case 6:
        return HomeScreen(
          isActive: active,
          filter: HomeFilter.movies,
          openNavRail: _navRailController.focusOpen,
          contentFocus: focus,
        );
      case 7:
        return CategoriesScreen(
          openNavRail: _navRailController.focusOpen,
          contentFocus: focus,
        );
      default:
        return const SizedBox.shrink();
    }
  }

  @override
  Widget build(BuildContext context) {
    // Activate account preference sync and keep the live Sync (SSE) stream
    // connected for the whole authenticated session. Listening (not watching)
    // holds the providers alive without rebuilding the shell on every event.
    ref.listen(vixeoPreferencesProvider, (_, _) {});
    // Warm the companion server's capability discovery so plugin-backed features
    // (Seerr proxy, ratings) know whether to route through the server.
    ref.listen(vixeoServerConfigProvider, (_, _) {});

    // Hiding Discover while standing on it would leave the shell showing a tab
    // with no way back to it — the rail no longer draws the tile. Step home.
    ref.listen(discoveryPrefsProvider, (_, next) {
      if (next.hideTab && _index == _discoverScreen) setState(() => _index = 0);
    });

    // Back on the shell itself (no detail/player on top — those pop themselves
    // back to the tab the user was on). It NEVER changes tabs: the old
    // "go Home" fallback was firing on route returns (a leaked Back after a
    // detail/player popped) and yanking the user off their tab. Now Back on a
    // tab just opens the menu; tab switching is done there.
    //   0. a route is on top → not ours to handle (guard against the leak)
    //   1. rail open         → close it (focus returns to content)
    //   2. otherwise         → open the menu (never quit, never change tab)
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_routeAbove || !BackGate.claim()) return;
        if (_navRailController.isOpen) {
          _focusContent();
          return;
        }
        _navRailController.focusOpen();
      },
      child: Scaffold(
        body: Stack(
          children: [
            // Body fills the whole window; the rail floats over its left edge so
            // artwork bleeds under it.
            Positioned.fill(
              // Only the few most-recently-used tabs stay mounted; the rest are
              // disposed so their artwork is freed. Keeping all 8 tabs' art
              // resident (the old IndexedStack) piled up GPU/texture memory on
              // this box until posters could no longer load and began vanishing.
              // Recent tabs keep their scroll state; older ones re-decode from
              // the disk cache on return. Offstage tabs report isActive:false so
              // Home pauses its trailers.
              child: _LazyIndexedStack(
                index: _index,
                count: _contentFocus.length,
                itemBuilder: _buildTab,
              ),
            ),
            // Scrim that dims the page as the rail opens, so the menu reads as a
            // drawer over the content rather than icons floating on the art.
            // Driven by the rail's own animation via the controller.
            Positioned.fill(
              child: IgnorePointer(
                child: ValueListenableBuilder<double>(
                  valueListenable: _navRailController.progress,
                  // Carries the separation on its own. HBO's rail has no
                  // panel behind its labels at all — it simply takes the page
                  // most of the way to black, and that is what makes the menu
                  // read as being in front. At 0.45 the artwork stayed bright
                  // enough to compete with the labels sitting on it.
                  builder: (_, t, _) => ColoredBox(
                    color: Colors.black.withValues(alpha: 0.82 * t),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              child: _NavRail(
                index: _index,
                controller: _navRailController,
                onSelect: _goToTab,
                onExitToContent: _focusContent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// An [IndexedStack]-style body that keeps only the [maxAlive] most-recently
/// visited tabs mounted, disposing the rest so their decoded artwork is freed.
/// The visible tab is [index]; kept-but-hidden tabs are [Offstage] with their
/// tickers paused. Each tab is keyed by its slot so its state (scroll position)
/// survives the LRU reordering — evicted tabs re-decode from the disk cache on
/// return. This bounds the browsing memory footprint that made posters vanish.
class _LazyIndexedStack extends StatefulWidget {
  const _LazyIndexedStack({
    required this.index,
    required this.count,
    required this.itemBuilder,
    this.maxAlive = 3,
  });

  final int index;
  final int count;
  final Widget Function(BuildContext context, int index, bool active)
  itemBuilder;
  final int maxAlive;

  @override
  State<_LazyIndexedStack> createState() => _LazyIndexedStackState();
}

class _LazyIndexedStackState extends State<_LazyIndexedStack> {
  /// Visited tab slots, least-recently-used first.
  final List<int> _alive = [];

  @override
  void initState() {
    super.initState();
    _touch(widget.index);
  }

  @override
  void didUpdateWidget(covariant _LazyIndexedStack old) {
    super.didUpdateWidget(old);
    if (old.index != widget.index) setState(() => _touch(widget.index));
  }

  void _touch(int i) {
    _alive
      ..remove(i)
      ..add(i);
    while (_alive.length > widget.maxAlive) {
      _alive.removeAt(0);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Paint in ascending slot order for stability; keying by slot preserves each
    // tab's state regardless of LRU order.
    final slots = List<int>.from(_alive)..sort();
    return Stack(
      fit: StackFit.expand,
      children: [
        for (final i in slots)
          Offstage(
            offstage: i != widget.index,
            child: TickerMode(
              enabled: i == widget.index,
              child: KeyedSubtree(
                key: ValueKey<int>(i),
                child: widget.itemBuilder(context, i, i == widget.index),
              ),
            ),
          ),
      ],
    );
  }
}

class _NavRail extends ConsumerStatefulWidget {
  const _NavRail({
    required this.index,
    required this.onSelect,
    this.controller,
    this.onExitToContent,
  });

  final int index;
  final ValueChanged<int> onSelect;
  final NavRailController? controller;

  /// Called when the user arrows right out of the rail: it selects the
  /// highlighted destination and hands keyboard focus to that page's content.
  final VoidCallback? onExitToContent;

  @override
  ConsumerState<_NavRail> createState() => _NavRailState();
}

class _NavRailState extends ConsumerState<_NavRail>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _t;
  final FocusNode _focusNode = FocusNode(debugLabel: 'NavRail');
  Timer? _collapse;

  /// While true, focus landing on the rail is bounced back to content instead of
  /// opening it — set for a beat when a route pops back to the shell.
  bool _guarded = false;
  Timer? _guardTimer;

  /// The keyboard-highlighted tile while the rail has focus. Stop 0 is the
  /// pinned profile ("Switch profile") tile; stops 1..N map into
  /// [_navDestinations] (main destinations followed by Settings) offset by one.
  int _focusIndex = 0;

  /// Focus stop for the pinned profile tile at the top of the rail.
  static const int _profileStop = 0;

  /// Total number of keyboard stops: profile + every nav destination.
  int get _stopCount => _navDestinations.length + 1;

  /// Maps a focus stop onto its [_navDestinations] entry, or `null` for the
  /// profile stop (which isn't a destination).
  _Dest? _destForStop(int stop) =>
      stop == _profileStop ? null : _navDestinations[stop - 1];

  static const double _collapsedW = 120;
  static const double _expandedW = 320;

  /// The main group as it is actually drawn. Discover can be dropped from the
  /// menu entirely (Settings → Discovery → Hide the Discover Tab), so this is
  /// recomputed in [build] rather than being a const — every focus stop below
  /// counts off it, and a hidden tile must not leave a gap the cursor lands in.
  List<_Dest> _mains = _mainDestinations;

  /// All keyboard-reachable tiles, top to bottom: the main group then Settings.
  List<_Dest> get _navDestinations => [..._mains, _settingsDestination];

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
      // Collapsing is noticeably quicker than opening: once the user has left
      // the rail (moved on to content) it should get out of the way promptly
      // rather than lingering half-open.
      reverseDuration: const Duration(milliseconds: 140),
    );
    _t = CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic);
    // Publish the eased open-progress so the shell can dim the content behind
    // the rail in step with it.
    _t.addListener(() => widget.controller?.progress.value = _t.value);
    _focusNode.addListener(_onFocusChange);
    widget.controller?._attach(this);
  }

  @override
  void didUpdateWidget(covariant _NavRail old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, widget.controller)) {
      old.controller?._detach(this);
      widget.controller?._attach(this);
    }
  }

  @override
  void dispose() {
    widget.controller?._detach(this);
    _collapse?.cancel();
    _guardTimer?.cancel();
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  /// Suppress focus-driven opening for a short window and close now. See
  /// [NavRailController.guard].
  void _guard() {
    _guarded = true;
    _guardTimer?.cancel();
    _guardTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) _guarded = false;
    });
    _forceClose();
  }

  void _enter() {
    _collapse?.cancel();
    _ctrl.forward();
  }

  void _exit() {
    // Keep the rail open while it still holds keyboard focus.
    if (_focusNode.hasFocus) return;
    _collapse?.cancel();
    _collapse = Timer(const Duration(milliseconds: 300), () {
      if (mounted) _ctrl.reverse();
    });
  }

  /// Collapse the rail right now, skipping the mouse-exit grace delay. Used for
  /// a deliberate keyboard exit (arrow right onto content), where waiting is
  /// pure lag — the user has already committed to leaving.
  void _collapseNow() {
    _collapse?.cancel();
    _ctrl.reverse();
  }

  /// Drop keyboard focus and collapse immediately. Driven from the shell when a
  /// route pops back to it, so the rail can't be left open by focus landing on
  /// it during the pop.
  void _forceClose() {
    _focusNode.unfocus();
    _collapseNow();
  }

  /// Focusing the rail opens it and syncs the highlight to the live selection;
  /// blurring it lets it collapse again.
  void _onFocusChange() {
    if (_focusNode.hasFocus) {
      if (_guarded) {
        // A route is popping back to the shell and focus tried to land here —
        // bounce it straight to the page content instead of opening the menu.
        _focusNode.unfocus();
        widget.onExitToContent?.call();
        return;
      }
      final sel = _navDestinations.indexWhere((d) => d.screen == widget.index);
      if (sel != -1) _focusIndex = sel + 1;
      _enter();
    } else {
      _exit();
    }
    if (mounted) setState(() {});
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final count = _stopCount;
    if (key == LogicalKeyboardKey.arrowDown) {
      setState(() => _focusIndex = (_focusIndex + 1) % count);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      setState(() => _focusIndex = (_focusIndex - 1 + count) % count);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (_focusIndex == _profileStop) {
        ref.read(authControllerProvider.notifier).switchProfile();
      } else {
        final screen = _destForStop(_focusIndex)?.screen;
        if (screen != null) {
          // Committing to a section should drop back into the page, closing the
          // rail — same as arrowing right off it.
          widget.onSelect(screen);
          widget.onExitToContent?.call();
          _collapseNow();
        }
      }
      return KeyEventResult.handled;
    }
    // Arrowing right simply *closes* the rail and returns to the current page —
    // it does not select the highlighted destination. Left opens the menu,
    // right dismisses it; committing to a section is Select/Enter only. Focus
    // returns to the (unchanged) active page's content, which collapses the rail.
    if (key == LogicalKeyboardKey.arrowRight) {
      widget.onExitToContent?.call();
      _focusNode.unfocus();
      _collapseNow();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authControllerProvider);
    final settings = ref.watch(profileSettingsProvider);
    Profile? active;
    for (final p in auth.profiles) {
      if (p.username == auth.activeUsername) active = p;
    }

    _mains = ref.watch(discoveryPrefsProvider).hideTab
        ? [
            for (final d in _mainDestinations)
              if (d.screen != _discoverScreen) d,
          ]
        : _mainDestinations;

    final hasFocus = _focusNode.hasFocus;
    // Settings is the last entry in [_navDestinations]; its focus stop is that
    // position offset by one for the leading profile stop.
    final settingsStop = _mains.length + 1;

    return Focus(
      focusNode: _focusNode,
      onKeyEvent: _handleKey,
      child: MouseRegion(
        onEnter: (_) => _enter(),
        onExit: (_) => _exit(),
        child: AnimatedBuilder(
          animation: _t,
          builder: (context, _) {
            final t = _t.value;
            return ClipRect(
              // The interior is laid out at its full expanded width at all
              // times (see the OverflowBox below), so the rail's own animated
              // width has to do the hiding. Without this the collapsed rail
              // spilled its unused slot width over the page.
              child: SizedBox(
                width: _collapsedW + (_expandedW - _collapsedW) * t,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // No darken band on the bar itself: cards instead *fade out*
                    // as they scroll behind it (see the ShaderMask in MediaRowView),
                    // so the dimming lives on the content, not the rail.
                    // A background-matching gradient washes in (melting into the
                    // body on the right) as the rail opens — its opacity rides the
                    // same animation value.
                    Positioned.fill(
                      child: IgnorePointer(
                        // Runs ahead of the width so there is a surface under
                        // the labels by the time they show, rather than the two
                        // arriving together.
                        child: Opacity(
                          opacity: (t * 1.8).clamp(0.0, 1.0),
                          child: const _RailWash(),
                        ),
                      ),
                    ),
                    Padding(
                      // Extra left inset keeps the icons off the screen edge on
                      // TVs (overscan / action-safe margin) instead of hugging it.
                      padding: const EdgeInsets.only(
                        top: 22,
                        bottom: 22,
                        left: 44,
                        right: 12,
                      ),
                      // Laid out at the *expanded* content width no matter how
                      // wide the rail currently is. Squeezing the tiles into the
                      // collapsed 64px box is what cut things in half: a tile's
                      // ShaderMask only tints the area it was given, so a
                      // selected icon came out teal on its left half and plain
                      // white on the right, and the profile's focus box lost its
                      // right edge for the same reason. Nothing here reflows as
                      // the rail moves now — the rail's own ClipRect is what
                      // hides the unused width.
                      child: OverflowBox(
                        alignment: Alignment.topLeft,
                        minWidth: _kRailContentW,
                        maxWidth: _kRailContentW,
                        // The destinations are centred in the rail's full height
                        // and take their position from nothing else, so the profile
                        // and settings blocks growing in can't shift them. They
                        // used to sit in an Expanded *between* two reveals whose
                        // heights animate up from zero; the profile block is the
                        // taller of the pair, so the whole icon column drifted
                        // downward as the rail opened. That drift is bounce.
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            // Hidden while collapsed, but never *opening*: the
                            // avatar is laid out at full size the whole time and
                            // only its opacity moves, so it fades up in the place
                            // it already occupies. The old _Reveal animated its
                            // height from zero, which is what made it read as a
                            // block unfolding — and pushed the icon column around
                            // while it did.
                            // Positioned, not Align: Align resolved to the middle
                            // of the rail here (the tile landed across the TV Shows
                            // row) and no amount of bounding its height moved it.
                            // Positioned pins it outright.
                            Positioned(
                              top: 0,
                              left: 0,
                              child: _FadeIn(
                                t: t,
                                child: _ProfileTile(
                                  t: t,
                                  username: displayNameFor(
                                    settings,
                                    auth.serverUrl,
                                    active?.userId,
                                    auth.activeUsername ?? 'Profile',
                                  ),
                                  serverUrl: auth.serverUrl,
                                  userId: active?.userId,
                                  focused:
                                      hasFocus && _focusIndex == _profileStop,
                                  onTap: () {
                                    setState(() => _focusIndex = _profileStop);
                                    ref
                                        .read(authControllerProvider.notifier)
                                        .switchProfile();
                                  },
                                ),
                              ),
                            ),
                            // Centred vertically, pinned left. NOT Center(): that
                            // centres horizontally too, inside a content box that
                            // grows from 64px to 240px as the rail opens, which
                            // slides the whole column right no matter how fixed the
                            // icon's own slot is. crossAxisAlignment.start for the
                            // same reason one level down — the default centres each
                            // tile against the widest label, so rows with shorter
                            // words sat at a different x from their neighbours.
                            Align(
                              alignment: Alignment.centerLeft,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  for (var i = 0; i < _mains.length; i++)
                                    _NavTile(
                                      dest: _mains[i],
                                      t: t,
                                      selected:
                                          _mains[i].screen != null &&
                                          widget.index == _mains[i].screen,
                                      focused: hasFocus && _focusIndex == i + 1,
                                      onTap: _mains[i].screen != null
                                          ? () => _selectTile(i)
                                          : null,
                                    ),
                                ],
                              ),
                            ),
                            Positioned(
                              bottom: 0,
                              left: 0,
                              child: _FadeIn(
                                t: t,
                                child: _NavTile(
                                  dest: _settingsDestination,
                                  t: t,
                                  selected:
                                      widget.index ==
                                      _settingsDestination.screen,
                                  focused:
                                      hasFocus && _focusIndex == settingsStop,
                                  onTap: () => _selectTile(_mains.length),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// Activate a tile from a click: navigate, then collapse the rail and hand
  /// focus to the page's content — a click is a deliberate "go here" gesture,
  /// so the sidebar should get out of the way just like an arrow-right exit.
  void _selectTile(int navIndex) {
    _focusIndex = navIndex + 1;
    final screen = _navDestinations[navIndex].screen;
    if (screen != null) {
      widget.onSelect(screen);
      widget.onExitToContent?.call();
    }
    _focusNode.unfocus();
    _collapseNow();
  }
}

/// Fades a pinned tile (profile / settings) with the rail's open progress.
/// Deliberately opacity only: the child keeps its full size and position the
/// whole way, so it appears where it already was instead of unfolding — and
/// nothing else in the rail shifts as it comes and goes. It's held back to the
/// back half of the travel, matching the labels, so it lands once the wash
/// behind it is solid rather than half-lit over the page's own artwork.
class _FadeIn extends StatelessWidget {
  const _FadeIn({required this.t, required this.child});

  final double t;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final o = ((t - 0.45) / 0.55).clamp(0.0, 1.0);
    if (o == 0) return const SizedBox.shrink();
    return IgnorePointer(
      ignoring: o < 1,
      child: Opacity(opacity: o, child: child),
    );
  }
}

/// The expanded rail background: a wash in the canvas color that melts into the
/// body content on the right edge, so it reads as part of the backdrop rather
/// than a floating panel.
class _RailWash extends StatelessWidget {
  const _RailWash();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [
            // Deep on the left where the icons and words sit, easing out to
            // fully clear on the right so it melts into the body. Kept light:
            // the scrim above is what separates the menu from the page, so
            // this only has to settle the text, not hide the artwork.
            VixeoColors.canvas.withValues(alpha: 0.98),
            VixeoColors.canvas.withValues(alpha: 0.78),
            VixeoColors.canvas.withValues(alpha: 0.0),
          ],
          stops: const [0.0, 0.6, 1.0],
        ),
      ),
    );
  }
}

/// Width of the icon's slot: the collapsed rail's content box (its width less
/// the rail's own padding). Fixed, so an icon lands in the same pixel whether
/// the rail is open or shut.
const double _kIconSlot = 64;

/// Room the expanded rail gives a label. Also the reference the active-item
/// gradient is measured against, so an item's tint is identical open or shut.
const double _kLabelWidth = 168;

/// The rail's interior is always laid out this wide, collapsed or not: the icon
/// slot, a label's worth of room, and a tile's own horizontal inset on each
/// side. [_NavRailState._expandedW] is this plus the rail's outer insets.
const double _kRailContentW = _kIconSlot + _kLabelWidth + 32;

class _NavTile extends StatefulWidget {
  const _NavTile({
    required this.dest,
    required this.t,
    required this.selected,
    required this.onTap,
    this.focused = false,
  });

  final _Dest dest;

  /// The rail's open progress (0 collapsed → 1 expanded). Drives the label
  /// reveal so it grows in place rather than snapping.
  final double t;
  final bool selected;

  /// Keyboard-highlighted (the rail has focus and the arrow cursor is here).
  final bool focused;

  /// `null` for placeholder destinations that don't navigate yet.
  final VoidCallback? onTap;

  @override
  State<_NavTile> createState() => _NavTileState();
}

class _NavTileState extends State<_NavTile> {
  bool _hot = false;

  @override
  Widget build(BuildContext context) {
    // The cursor (keyboard focus or the mouse) is the white slab with dark
    // ink, as everywhere else in the app. The page you are on, with the cursor
    // elsewhere, is plain white with a short white marker beside its icon —
    // which still shows on the collapsed rail. Everything else sits dimmed.
    final cursor = widget.focused || _hot;
    final t = widget.t;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hot = true),
        onExit: (_) => setState(() => _hot = false),
        child: GestureDetector(
          onTap: widget.onTap,
          behavior: HitTestBehavior.opaque,
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(end: cursor ? 1 : 0),
            duration: VixeoMotion.fast,
            curve: Curves.easeOutCubic,
            builder: (context, f, _) {
              final ink = VixeoFocus.ink(
                f,
                rest: widget.selected ? Colors.white : _kRestInk,
              );
              final shadows = f > 0.5
                  ? null
                  : const [Shadow(color: Color(0x99000000), blurRadius: 8)];
              // The icon owns a fixed slot the width of the collapsed rail's
              // content box, so it sits in exactly the same place open or
              // shut: the rail grows to the *right* of it and the icon never
              // moves. Anything that ties the icon's placement to the open
              // progress reads as bounce.
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  // The slab spans the full open width at once, so every
                  // destination's cursor is the same bar however short its
                  // word; the rail's own clip reveals it as the rail opens.
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: VixeoFocus.plate(
                          f,
                          rest: const Color(0x00F5F5F7),
                        ),
                        borderRadius: BorderRadius.circular(
                          VixeoSpace.buttonRadius,
                        ),
                        boxShadow: VixeoFocus.lift(f),
                      ),
                    ),
                  ),
                  // The "you are here" marker: a short bar on the slot's left
                  // edge, gone while the slab is on this tile.
                  Positioned(
                    left: 2,
                    top: 19,
                    bottom: 19,
                    child: AnimatedOpacity(
                      opacity: widget.selected && f < 0.5 ? 1 : 0,
                      duration: VixeoMotion.fast,
                      child: Container(
                        width: 4,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(2),
                          boxShadow: const [
                            BoxShadow(color: Color(0x99000000), blurRadius: 6),
                          ],
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                    height: 62,
                    width: _kRailContentW,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Row(
                        children: [
                          SizedBox(
                            width: _kIconSlot,
                            child: Center(
                              child: Icon(
                                widget.dest.icon,
                                size: 30,
                                color: ink,
                                shadows: shadows,
                              ),
                            ),
                          ),
                          if (t > 0)
                            // The label only appears over the back half of the
                            // open, by which point the wash below is solid.
                            Opacity(
                              opacity: ((t - 0.45) / 0.55).clamp(0.0, 1.0),
                              child: Padding(
                                padding: const EdgeInsets.only(left: 4),
                                child: Text(
                                  widget.dest.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.clip,
                                  softWrap: false,
                                  style: TextStyle(
                                    color: ink,
                                    fontWeight: widget.selected || cursor
                                        ? FontWeight.w700
                                        : FontWeight.w600,
                                    fontSize: 22,
                                    shadows: shadows,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Ink for a destination that is neither the current page nor under the
/// cursor: dimmed, but light enough to hold over bright artwork.
const Color _kRestInk = Color(0xB3FFFFFF);

class _ProfileTile extends StatelessWidget {
  const _ProfileTile({
    required this.username,
    required this.serverUrl,
    required this.userId,
    required this.onTap,
    required this.t,
    this.focused = false,
  });

  final String username;
  final String? serverUrl;
  final String? userId;
  final VoidCallback onTap;

  /// Rail open progress, so the avatar can sit in the same fixed slot as the
  /// nav icons while only its name reveals.
  final double t;

  /// Keyboard-highlighted (the rail has focus and the arrow cursor is here).
  final bool focused;

  @override
  Widget build(BuildContext context) {
    final avatar = Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: VixeoColors.surfaceHigh,
        boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 10)],
      ),
      clipBehavior: Clip.antiAlias,
      child: ProfileAvatar(serverUrl: serverUrl, userId: userId),
    );

    return Padding(
      // 10 here + the container's own 6 = the nav tiles' 16, so the avatar and
      // the icons share a centre line.
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Tooltip(
        message: 'Switch profile',
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                color: focused ? VixeoColors.focusFill : Colors.transparent,
                boxShadow: VixeoFocus.lift(focused ? 1 : 0),
                border: Border.all(color: Colors.transparent, width: 2),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Same fixed slot as a nav icon, at the same offset, so the
                  // avatar is permanently present and lands on the icons' centre
                  // line instead of appearing from nothing when the rail opens.
                  SizedBox(
                    width: _kIconSlot,
                    child: Center(child: avatar),
                  ),
                  if (t > 0)
                    ClipRect(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        widthFactor: t,
                        child: Opacity(
                          opacity: ((t - 0.45) / 0.55).clamp(0.0, 1.0),
                          child: SizedBox(
                            width: 168,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  username,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: focused
                                        ? VixeoColors.onFocus
                                        : Colors.white,
                                    fontSize: 20,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  'Switch profile',
                                  style: TextStyle(
                                    color: focused
                                        ? VixeoColors.onFocusMuted
                                        : VixeoColors.textMuted,
                                    fontSize: 17,
                                  ),
                                ),
                              ],
                            ),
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
