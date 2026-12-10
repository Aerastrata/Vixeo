import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../../app.dart';
import '../../services/jellyfin_service.dart';
import '../../core/widgets/tab_focus_shell.dart';
import '../../core/theme/app_theme.dart';
import '../../core/motion.dart';
import '../../core/util/art_precacher.dart';
import '../../core/util/pixels.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/hero_billboard.dart';
import '../../core/widgets/media_card.dart';
import '../../core/widgets/media_row.dart';
import '../auth/auth_controller.dart';
import '../detail/detail_screen.dart';
import '../playback/player_screen.dart';
import 'home_controller.dart';

/// The home tab. Keyboard-only, built toward the TV form factor: you land on
/// the tall rotating spotlight (its Play / More Info buttons are arrow-key
/// selectable). Pressing down drops into the poster rows; the hero stage then
/// shrinks into a [HoverHero] preview of whatever poster the selector is on.

/// Space above the first row while the spotlight is up. Once you're in the
/// rows it scrolls away, so a focused row sits flush under the pane.
const double _kRowsTopPad = 24;

class HomeScreen extends ConsumerWidget {
  const HomeScreen({
    super.key,
    this.isActive = true,
    this.filter = HomeFilter.all,
    this.openNavRail,
    this.contentFocus,
  });

  /// Which library this instance shows. The Movies and TV Shows tabs reuse this
  /// exact screen with [HomeFilter.movies] / [HomeFilter.series]; the Home tab
  /// leaves it at [HomeFilter.all].
  final HomeFilter filter;

  /// Whether this is the currently-selected tab in the app shell. The shell's
  /// [IndexedStack] keeps every tab mounted (so scroll position etc. survives
  /// switching), so this needs to be passed explicitly — it's how the
  /// spotlight/hover trailers know to pause when another tab is showing.
  final bool isActive;

  /// Requests keyboard focus (and thus opens) the app shell's side nav rail.
  /// Called when the poster selector is already at the leftmost column of a
  /// row and arrowLeft is pressed again.
  final VoidCallback? openNavRail;

  /// The shell-owned focus node for this tab's content, so the nav rail can
  /// hand focus straight back here (landing on the spotlight) when the user
  /// arrows right out of the menu. Null falls back to an internal node.
  final FocusNode? contentFocus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(homeDataProvider(filter));

    Widget idle(Widget child) => TabFocusShell(
      contentFocus: contentFocus,
      openNavRail: openNavRail,
      child: child,
    );

    return async.when(
      loading: () => idle(const Center(child: VixeoLoader())),
      error: (e, _) => idle(_Error(message: '$e')),
      data: (data) {
        if (data.rows.isEmpty && data.spotlight.isEmpty) {
          return idle(const _Empty());
        }
        return _HomeList(
          key: ValueKey(filter),
          data: data,
          isActive: isActive,
          openNavRail: openNavRail,
          contentFocus: contentFocus,
        );
      },
    );
  }
}

class _HomeList extends ConsumerStatefulWidget {
  const _HomeList({
    super.key,
    required this.data,
    required this.isActive,
    this.openNavRail,
    this.contentFocus,
  });

  final HomeData data;
  final bool isActive;
  final VoidCallback? openNavRail;
  final FocusNode? contentFocus;

  @override
  ConsumerState<_HomeList> createState() => _HomeListState();
}

class _HomeListState extends ConsumerState<_HomeList> with RouteAware {
  /// Falls back to an internally-owned node when the shell doesn't supply one
  /// (so this stays usable standalone); only the internal node is disposed.
  final FocusNode _ownFocus = FocusNode(debugLabel: 'HomeContent');
  FocusNode get _contentFocus => widget.contentFocus ?? _ownFocus;
  final ScrollController _rowsScroll = ScrollController();
  final SpotlightController _spotlight = SpotlightController();

  /// -1 = on the spotlight hero, 0..n-1 = inside that poster row.
  int _rowIndex = -1;

  /// Which spotlight button the keyboard is on: 0 = Play, 1 = More Info.
  int _heroButton = 0;

  late List<int> _selected;
  late List<GlobalKey> _rowKeys;

  /// The spotlight item currently on screen, reported up by [HeroBillboard] as
  /// it rotates, so Enter on the hero acts on the right title.
  BaseItemDto? _spotlightCurrent;

  /// Gates trailer playback for the spotlight vs. the hover preview.
  final ValueNotifier<bool> _spotlightActive = ValueNotifier<bool>(true);
  final ValueNotifier<bool> _hoverActive = ValueNotifier<bool>(false);

  /// Last item shown in the preview pane; kept so it has something to display
  /// while it fades back out.
  BaseItemDto? _lastPreview;

  /// Where the preview pane is pointed, lagging the live selection by
  /// [_previewSettle]. Swapping the pane's art means decoding a fresh
  /// full-width backdrop and uploading it to the GPU, and doing that *inside*
  /// the row's scroll animation is what drops the step from 30fps to 20 on the
  /// TV. Letting it land first takes the upload out of the animation window —
  /// the same trick the big TV apps use, where the rows move immediately and
  /// the backdrop follows once you've stopped.
  ///
  /// Held as row/column coordinates rather than a [BaseItemDto] snapshot so
  /// the pane still resolves the *live* DTO at build time (see [previewItem]
  /// in build: a snapshot goes stale once playback refetches the home data).
  static const Duration _previewSettle = Duration(milliseconds: 260);
  int _previewRow = -1;
  int _previewCol = 0;
  Timer? _previewTimer;

  /// False while this route is covered by a pushed route (Detail, Player),
  /// as reported by [vixeoRouteObserver]. Combined with [_HomeList.isActive]
  /// to gate trailer playback so it doesn't keep running underneath.
  bool _routeVisible = true;

  bool get _onHero => _rowIndex < 0;

  @override
  void initState() {
    super.initState();
    final rows = widget.data.rows;
    _selected = List<int>.filled(rows.length, 0);
    _rowKeys = List<GlobalKey>.generate(rows.length, (_) => GlobalKey());
    _spotlightCurrent = widget.data.spotlight.isNotEmpty
        ? widget.data.spotlight.first
        : null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null) vixeoRouteObserver.subscribe(this, route);
    _warmAllArt();
  }

  bool _artWarmed = false;

  /// Gates the fade-in reveal: the page stays hidden behind the loader until
  /// this flips true (above-the-fold art decoded, or a hard timeout).
  bool _revealed = false;

  /// Warm *every* row's artwork to the on-disk cache the moment the home data
  /// lands — not just the rows near the viewport. Vertical scrolling only
  /// mounts rows lazily, so without this a row five down ("Drama") wouldn't
  /// start fetching its art until you scrolled onto it. Warming to disk is
  /// cheap (no RAM, throttled to 5 concurrent), so priming the whole page up
  /// front means every card is already local by the time you reach it.
  void _warmAllArt() {
    if (_artWarmed) return;
    _artWarmed = true;
    final screenW = MediaQuery.sizeOf(context).width;
    final pr = effectivePixelRatio(context);
    final service = ref.read(jellyfinServiceProvider);
    final urls = <String>[
      for (final row in widget.data.rows)
        for (final item in row.items)
          if (MediaCard.imageUrlFor(
                service,
                item,
                width: MediaRowView.cardWidth(screenW, row.landscape),
                landscape: row.landscape,
                pixelRatio: pr,
              )
              case final String u)
            u,
    ];
    ArtPrecacher.instance.warm(urls);
    _prepareReveal(screenW, service);
  }

  /// Decode the first poster row's cards into the memory cache (the same
  /// resized entries the cards paint), then reveal the page. Capped by a hard
  /// timeout so a slow/absent network can never leave the user stuck on the
  /// loader. The billboard warms its own backdrop + logo in parallel.
  Future<void> _prepareReveal(double screenW, JellyfinService service) async {
    final rows = widget.data.rows;
    final firstRow = rows.isNotEmpty ? rows.first : null;
    final futures = <Future<void>>[];
    if (firstRow != null) {
      final w = MediaRowView.cardWidth(screenW, firstRow.landscape);
      final pr = effectivePixelRatio(context);
      final memW = (w * pr).round();
      for (final item in firstRow.items.take(12)) {
        final url = MediaCard.imageUrlFor(
          service,
          item,
          width: w,
          landscape: firstRow.landscape,
          pixelRatio: pr,
        );
        if (url == null) continue;
        futures.add(
          precacheImage(
            ResizeImage(CachedNetworkImageProvider(url), width: memW),
            context,
          ).catchError((_) {}),
        );
      }
    }
    await Future.any([
      Future.wait(futures),
      Future<void>.delayed(const Duration(milliseconds: 1400)),
    ]);
    if (mounted && !_revealed) setState(() => _revealed = true);
  }

  @override
  void didUpdateWidget(covariant _HomeList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive != widget.isActive) _recompute();
  }

  @override
  void didPushNext() {
    // Another route (Detail, Player) was pushed on top of this tab.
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
    _ownFocus.dispose();
    _rowsScroll.dispose();
    _previewTimer?.cancel();
    _spotlightActive.dispose();
    _hoverActive.dispose();
    super.dispose();
  }

  /// The selected poster while inside the rows, else null (spotlight showing).
  BaseItemDto? get _focusedItem {
    final rows = widget.data.rows;
    if (_onHero || rows.isEmpty) return null;
    final row = rows[_rowIndex.clamp(0, rows.length - 1)];
    if (row.items.isEmpty) return null;
    final i = _selected[_rowIndex].clamp(0, row.items.length - 1);
    return row.items[i];
  }

  /// The poster the *preview pane* is showing — [_focusedItem] one settle
  /// behind. Resolved live from the current data, like [_focusedItem].
  BaseItemDto? get _previewFocused {
    final rows = widget.data.rows;
    if (_previewRow < 0 || rows.isEmpty) return null;
    final row = rows[_previewRow.clamp(0, rows.length - 1)];
    if (row.items.isEmpty) return null;
    return row.items[_previewCol.clamp(0, row.items.length - 1)];
  }

  void _recompute() {
    final focused = _focusedItem;
    if (focused != null) _lastPreview = focused;
    final canPlay = widget.isActive && _routeVisible;
    // Read before the flip: a hidden pane has no art on screen to protect, so
    // it can take the new item at once.
    final paneWasHidden = !_hoverActive.value;
    _hoverActive.value = canPlay && focused != null;
    _spotlightActive.value = canPlay && focused == null;
    _schedulePreview(immediate: paneWasHidden);
    _warmNeighbours();
  }

  /// Points the preview pane at the current selection, deferred by
  /// [_previewSettle] so the backdrop's decode/upload lands after the row has
  /// finished scrolling. Every caller already wraps its own [setState], so the
  /// immediate path just assigns; only the deferred one needs to schedule a
  /// rebuild of its own.
  void _schedulePreview({bool immediate = false}) {
    _previewTimer?.cancel();
    // Focus has left the rows: hold the pane where it is so it fades out on
    // the art it was already showing.
    if (_onHero) return;
    final row = _rowIndex;
    final col = _selected[row.clamp(0, _selected.length - 1)];
    if (row == _previewRow && col == _previewCol) return;
    // Nothing showing yet, or dropping in from the hero — there is no swap to
    // hide, and deferring would pop the art in just as the pane finished
    // fading up.
    if (_previewRow < 0 || immediate) {
      _previewRow = row;
      _previewCol = col;
      return;
    }
    _previewTimer = Timer(_previewSettle, () {
      // Re-read the selection rather than closing over it, so holding the
      // d-pad down lands the pane on where you actually stopped.
      if (!mounted || _onHero) return;
      setState(() {
        _previewRow = _rowIndex;
        _previewCol = _selected[_rowIndex.clamp(0, _selected.length - 1)];
      });
    });
  }

  /// Precaches the hover backdrops for the posters immediately left/right of
  /// (and the one under) the current selection, so arrowing onto them is a
  /// cache hit and the art is already there — the difference between a preview
  /// that feels instant and one that visibly loads after you land.
  void _warmNeighbours() {
    if (_onHero) return;
    final rows = widget.data.rows;
    if (rows.isEmpty) return;
    final service = ref.read(jellyfinServiceProvider);
    void warm(int rowIdx, int itemIdx) {
      if (rowIdx < 0 || rowIdx >= rows.length) return;
      final items = rows[rowIdx].items;
      if (itemIdx < 0 || itemIdx >= items.length) return;
      warmHoverBackdrop(context, service, items[itemIdx]);
    }

    final r = _rowIndex.clamp(0, rows.length - 1);
    final sel = _selected[r];
    // Left / right in the current row, and the aligned poster in the next row
    // down (the most likely next moves while browsing).
    warm(r, sel - 1);
    warm(r, sel + 1);
    warm(r + 1, _selected[(r + 1).clamp(0, rows.length - 1)]);
  }

  /// Guards the walk-down retry below so overlapping key repeats don't each
  /// start their own chain.
  bool _chasingRow = false;

  void _ensureRowVisible({bool retry = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_rowIndex < 0 || _rowIndex >= _rowKeys.length) return;
      // The first row rests at the list's top padding, so it sits flush under
      // the pane like every other row. It's a fixed offset rather than
      // ensureVisible on purpose: dropping in from the spotlight runs this
      // while the pane is still shrinking from the tall spotlight height, and
      // ensureVisible would compute against that transient small viewport and
      // leave the row's title scrolled up under the fold once the pane settles.
      if (_rowIndex == 0) {
        if (_rowsScroll.hasClients) {
          _rowsScroll.animateTo(
            _kRowsTopPad.clamp(0.0, _rowsScroll.position.maxScrollExtent),
            duration: VixeoMotion.rowStep,
            curve: VixeoMotion.emphasizedInOut,
          );
        }
        return;
      }
      final ctx = _rowKeys[_rowIndex].currentContext;
      if (ctx == null) {
        // The row isn't mounted. A ListView only keeps the children near the
        // viewport alive, so holding the d-pad walks _rowIndex past the end of
        // that window in a few repeats — and this method used to just give up
        // when that happened, leaving the scroll stranded while the index kept
        // climbing. Every row still on screen then satisfied `i < _rowIndex`
        // and was painted at opacity 0, which is why the list went black and
        // only came back once you arrowed up into the mounted window again.
        //
        // Measured: idx=4 onward reported a null context while the offset sat
        // at 1245 of 6934.
        //
        // Scrolling is what mounts more rows, so nudge the viewport toward the
        // target and try again next frame. It converges in a handful of frames
        // and ensureVisible does the exact alignment once the row exists.
        if (!_rowsScroll.hasClients) return;
        if (_chasingRow && !retry) return;
        final pos = _rowsScroll.position;
        // Jump to where the row roughly ought to be — its index as a fraction
        // of the list — which lands close enough to mount it, in either
        // direction. Walking one viewport at a time only worked going down;
        // holding *up* stranded the scroll the same way.
        final rowCount = _rowKeys.length;
        final frac = rowCount > 1 ? _rowIndex / (rowCount - 1) : 0.0;
        final est = (frac * pos.maxScrollExtent).clamp(
          0.0,
          pos.maxScrollExtent,
        );
        if ((est - pos.pixels).abs() < 1) {
          _chasingRow = false;
          return; // already there and it still isn't mounted; nothing to chase
        }
        _chasingRow = true;
        _rowsScroll.jumpTo(est);
        _ensureRowVisible(retry: true);
        return;
      }
      _chasingRow = false;
      Scrollable.ensureVisible(
        ctx,
        duration: VixeoMotion.rowStep,
        curve: VixeoMotion.emphasizedInOut,
        // Flush under the pane, exactly as Discover does. This used to be
        // 0.18, which parked the focused row ~30px lower than Discover's: the
        // same 2:3 poster row then pushed the next row's cards just off the
        // bottom of the screen, leaving its title hanging there alone, while
        // Discover showed the tops of them.
        alignment: 0.0,
      );
    });
  }

  void _open(BaseItemDto item) {
    final id = item.id;
    if (id == null) return;
    Navigator.of(context).push(DetailScreen.route(id, placeholder: item));
  }

  void _play(BaseItemDto item) {
    Navigator.of(context).push(PlayerScreen.route(item));
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final rows = widget.data.rows;
    final key = event.logicalKey;

    // --- On the spotlight hero ---
    if (_onHero) {
      if (key == LogicalKeyboardKey.arrowRight) {
        // Right walks Play → More Info, then past the edge to the next item.
        if (_heroButton < 1) {
          setState(() => _heroButton += 1);
        } else {
          _spotlight.next();
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowLeft) {
        // Left walks More Info → Play, then past the edge to the previous item.
        if (_heroButton > 0) {
          setState(() => _heroButton -= 1);
        } else {
          _spotlight.previous();
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowDown && rows.isNotEmpty) {
        setState(() => _rowIndex = 0);
        _ensureRowVisible();
        _recompute();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter ||
          key == LogicalKeyboardKey.select ||
          key == LogicalKeyboardKey.space) {
        final item = _spotlightCurrent;
        if (item != null) {
          switch (_heroButton) {
            case 0:
              _play(item);
            default:
              _open(item);
          }
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    // --- Inside the poster rows ---
    if (key == LogicalKeyboardKey.arrowRight) {
      setState(() {
        final len = rows[_rowIndex].items.length;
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
        // rows, so hand focus to the side nav rail instead of swallowing
        // the keypress.
        widget.openNavRail?.call();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      setState(() => _rowIndex = (_rowIndex + 1).clamp(0, rows.length - 1));
      _ensureRowVisible();
      _recompute();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (_rowIndex == 0) {
        // Back up to the spotlight.
        setState(() => _rowIndex = -1);
        _rowsScroll.animateTo(
          0,
          duration: VixeoMotion.rowStep,
          curve: VixeoMotion.emphasized,
        );
      } else {
        setState(() => _rowIndex -= 1);
        _ensureRowVisible();
      }
      _recompute();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space) {
      final item = _focusedItem;
      if (item != null) {
        // Continue Watching plays straight away (resuming its saved position);
        // every other row opens the detail page.
        final row = rows[_rowIndex.clamp(0, rows.length - 1)];
        if (row.resumeRow) {
          _play(item);
        } else {
          _open(item);
        }
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final screenH = MediaQuery.sizeOf(context).height;
    final spotlightH = heroBillboardHeight(context);
    final previewH = hoverPreviewHeight(context);
    // Where the poster rows begin: the tall spotlight fold (rows peek over its
    // bottom) or the shorter preview pane while browsing.
    final paneH = _onHero ? spotlightH : previewH;
    // How far the browsing preview's art overflows below its pane, behind the
    // first row — the Column paints the pane before the rows, so the art passes
    // behind the poster tops instead of stopping cleanly above them.
    //
    // How far the browsing preview's art overflows below its pane, behind the
    // first row — the Column paints the pane before the rows, so the art passes
    // behind the poster tops instead of stopping cleanly above them. Matches
    // Discover, which has always used this and reads better for it.
    const hoverArtOverlap = 150.0;
    // Read the *live* DTO while something is focused: [_lastPreview] is a
    // snapshot taken when focus last moved, so after playback refetched the
    // home data it kept painting the old resume position until you arrowed off
    // the card and back. It's only here to have something to show on the way
    // out, once focus has already left for the hero.
    final previewItem = _previewFocused ?? _lastPreview;
    // The spotlight fills the whole screen; keep its title/buttons above the
    // poster row that peeks over the bottom fold.
    final heroInset = (screenH - spotlightH) + 44;

    final content = Focus(
      focusNode: _contentFocus,
      autofocus: true,
      onKeyEvent: _handleKey,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Full-screen spotlight behind everything so the art reaches the very
          // bottom of the screen. The foreground column's hero slot is
          // transparent on the spotlight, so the poster row peeks over its
          // bottom fold. The spotlight itself does NOT fade — the opaque canvas
          // mask below covers/reveals it as focus moves in and out of the rows.
          // (Fading it too made the billboard flash during the transition, as
          // the mask cleared before the spotlight had faded back in.)
          if (data.spotlight.isNotEmpty)
            Positioned.fill(
              // While browsing the rows the opaque canvas below covers this
              // entirely, so painting it is a full-screen image composite
              // thrown straight away. Opacity(0) skips the paint outright
              // (RenderOpacity short-circuits at alpha 0) while keeping the
              // billboard built, laid out and ticking, so its controller and
              // current item survive the trip into the rows.
              child: Opacity(
                opacity: _onHero ? 1 : 0,
                child: HeroBillboard(
                  items: data.spotlight,
                  active: _spotlightActive,
                  controller: _spotlight,
                  focusedButton: _onHero ? _heroButton : null,
                  contentBottomInset: heroInset,
                  onCurrentChanged: (item) => _spotlightCurrent = item,
                  onPlay: _play,
                  onInfo: _open,
                ),
              ),
            ),
          // Opaque canvas that masks the full-screen spotlight behind the rows
          // while browsing. It snaps in/out (no fade): fading it was what made
          // the spotlight visibly fade in/out under the banner during the
          // transition. On the hero it's simply absent so the spotlight shows.
          if (data.spotlight.isNotEmpty && !_onHero)
            const Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(color: VixeoColors.canvas),
              ),
            ),
          // Foreground: a hero slot over the scrolling rows. The slot is
          // transparent while on the spotlight (so the full-screen hero behind
          // shows through, with the first row peeking over its fold) and morphs
          // to the shorter HoverHero preview while browsing. The rows live in
          // their own viewport below the slot, so the preview is never scrolled
          // over.
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (data.spotlight.isNotEmpty)
                AnimatedContainer(
                  height: paneH,
                  duration: const Duration(milliseconds: 320),
                  curve: Curves.easeOutCubic,
                  child: previewItem == null
                      ? null
                      : ValueListenableBuilder<bool>(
                          valueListenable: _hoverActive,
                          builder: (_, on, child) => IgnorePointer(
                            ignoring: !on,
                            child: AnimatedOpacity(
                              opacity: on ? 1 : 0,
                              // Fades in when browsing, but clears INSTANTLY on
                              // the way out so it never cross-dissolves with the
                              // spotlight behind it (the "fade from banner to
                              // spotlight" the user saw).
                              duration: Duration(milliseconds: on ? 260 : 0),
                              curve: Curves.easeOut,
                              child: child,
                            ),
                          ),
                          // The art box is grown taller than the pane and
                          // top-aligned so it overflows downward behind the
                          // first poster row (the Column paints this pane
                          // before the rows below). The info block is lifted by
                          // the same overlap so the copy stays above the
                          // posters.
                          child: OverflowBox(
                            alignment: Alignment.topCenter,
                            minHeight: 0,
                            maxHeight: previewH + hoverArtOverlap,
                            child: HoverHero(
                              item: previewItem,
                              active: _hoverActive,
                              onPlay: _play,
                              onInfo: _open,
                              contentBottomInset: hoverArtOverlap + 64,
                            ),
                          ),
                        ),
                ),
              Expanded(
                child: ListView(
                  controller: _rowsScroll,
                  // Trailing space sized to the rows viewport so the *last* row
                  // can still scroll up to the same alignment as any other row.
                  // Without it the list bottoms out early, the last row can't
                  // reach its resting position, and the row above ends up
                  // peeking under the hero fold.
                  padding: EdgeInsets.only(
                    top: _kRowsTopPad,
                    bottom: (screenH - previewH).clamp(120.0, screenH),
                  ),
                  children: [
                    for (var i = 0; i < data.rows.length; i++) ...[
                      // A row you step past doesn't ride the scroll up across
                      // the banner. It's held at its screen position, fades out
                      // where it sits, and the row beneath rises to cover it —
                      // list children paint in order, so the riser is already
                      // on top. Only the row leaving the top slot is pinned;
                      // everything below scrolls normally.
                      //
                      // The fade is linear and runs the full step for two
                      // reasons. Home rasterises at ~30fps here, so the step is
                      // only ~10 frames and any cubic curve packs its change
                      // into two of them, which reads as a snap rather than a
                      // fade. And running the full step keeps the slot covered
                      // until the riser has arrived, so there's never a hole —
                      // that hole was the flash, measured as the band dropping
                      // to luma 36 and jumping back +22 in a single frame.
                      KeyedSubtree(
                        key: _rowKeys[i],
                        // Not a fade — the row you step away from stops being
                        // painted outright, in the same frame as the press.
                        //
                        // Any fade at all loses this. The row's bottom edge
                        // rests ~389px down the viewport while the banner art
                        // overflows 150px into it, so the edge crosses the
                        // banner ~138ms into the step; whatever opacity the row
                        // still has at that instant is a strip of poster
                        // bottoms drawn over the banner. 250ms linear left it
                        // at ~45% (clearly visible), 150ms fast-front left a
                        // readable ghost. Zero is the only value that can't
                        // show one.
                        //
                        // Opacity 0 skips the subtree's paint entirely, so the
                        // row also costs nothing while it's on its way out.
                        child: Opacity(
                          opacity: !_onHero && i < _rowIndex ? 0.0 : 1.0,
                          child: MediaRowView(
                            title: data.rows[i].title,
                            items: data.rows[i].items,
                            landscape: data.rows[i].landscape,
                            selectedIndex: _selected[i],
                            active: !_onHero && _rowIndex == i,
                            dimInactive: true,
                            onOpen: data.rows[i].resumeRow ? _play : _open,
                          ),
                        ),
                      ),
                      if (i != data.rows.length - 1) const SizedBox(height: 36),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );

    // Hold the page behind the loader until the above-the-fold art is decoded,
    // then cross-fade the whole thing in — so the first thing the user sees is
    // the finished page, never posters and the billboard popping in piecemeal.
    return Stack(
      fit: StackFit.expand,
      children: [
        AnimatedOpacity(
          opacity: _revealed ? 1 : 0,
          duration: const Duration(milliseconds: 420),
          curve: Curves.easeOut,
          child: content,
        ),
        if (!_revealed)
          const ColoredBox(
            color: VixeoColors.canvas,
            child: Center(child: VixeoLoader()),
          ),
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
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.cloud_off_rounded,
              color: VixeoColors.textMuted,
              size: 44,
            ),
            const SizedBox(height: 14),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: VixeoColors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Text(
        'Nothing here yet.',
        style: TextStyle(color: VixeoColors.textSecondary, fontSize: 20),
      ),
    );
  }
}
