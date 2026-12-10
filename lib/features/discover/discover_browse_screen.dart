import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/util/back_gate.dart';
import '../../core/theme/app_theme.dart';
import '../../services/vixeo_ratings_service.dart';
import '../../services/seerr_service.dart';
import '../detail/detail_parts.dart';
import '../detail/detail_screen.dart';
import 'discover_controller.dart';
import 'discover_detail_screen.dart';
import 'discover_item.dart';
import 'widgets/discover_card.dart';

/// A full-page poster grid for browsing everything in a genre, on a network, or
/// from a studio. Fed by a [fetchPage] closure the caller supplies (one screen
/// serves all three), it pages on demand — loading more as the selector or the
/// scroll reaches the end — so the grid isn't capped at the server's 20-per-page
/// default. Full keyboard navigation: arrows move the selector, Enter opens a
/// title, Esc goes back.
///
/// Built with [fetchSorted] (genres, networks, studios), it also shows a
/// Popular / New / Top rated switch above the grid: Up from the top row lands
/// on it, Left/Right changes the order, Down goes back to the posters.
class DiscoverBrowseScreen extends ConsumerStatefulWidget {
  const DiscoverBrowseScreen({
    super.key,
    required this.title,
    this.fetchPage,
    this.fetchSorted,
  }) : assert((fetchPage == null) != (fetchSorted == null));

  final String title;

  /// Fetches one (1-based) page of results. Returning an empty list signals the
  /// end of the collection.
  final Future<List<DiscoverItem>> Function(int page)? fetchPage;

  /// Like [fetchPage], in the order the user picked on the sort switch.
  final Future<List<DiscoverItem>> Function(DiscoverSort sort, int page)?
  fetchSorted;

  static Route<void> route({
    required String title,
    Future<List<DiscoverItem>> Function(int page)? fetchPage,
    Future<List<DiscoverItem>> Function(DiscoverSort sort, int page)?
    fetchSorted,
  }) {
    return MaterialPageRoute(
      builder: (_) => DiscoverBrowseScreen(
        title: title,
        fetchPage: fetchPage,
        fetchSorted: fetchSorted,
      ),
    );
  }

  @override
  ConsumerState<DiscoverBrowseScreen> createState() =>
      _DiscoverBrowseScreenState();
}

class _DiscoverBrowseScreenState extends ConsumerState<DiscoverBrowseScreen> {
  final FocusNode _focus = FocusNode(debugLabel: 'DiscoverBrowse');
  final ScrollController _scroll = ScrollController();

  final List<DiscoverItem> _items = [];
  final Set<int> _seen = {};
  int _selected = 0;
  int _columns = 1;
  double _rowStep = 0;

  int _page = 0;
  bool _loading = false;
  bool _hasMore = true;
  Object? _error;

  DiscoverSort _sort = DiscoverSort.popular;

  /// Whether the d-pad is on the sort switch rather than the grid.
  bool _onSort = false;

  /// Bumped on every sort change, so a page that was already in flight for
  /// the old order is dropped instead of being appended to the new one.
  int _generation = 0;

  bool get _sortable => widget.fetchSorted != null;

  /// What the grid shows: only whole rows while there are more pages to come.
  /// TMDB pages hold 20, which never divides evenly by the column count, so
  /// showing everything left a ragged last row on screen (14 + 6 at 7 wide)
  /// that looked like a missing poster. The leftovers appear once the next
  /// page fills their row; only the true end of the list may be short.
  List<DiscoverItem> get _visible {
    final cols = _columns <= 0 ? 1 : _columns;
    if (!_hasMore || _items.length < cols) return _items;
    return _items.sublist(0, _items.length - _items.length % cols);
  }

  /// Keeps at least a screenful of whole rows loaded, so trimming the ragged
  /// row never leaves the first screen short. Runs after layout, once
  /// [_columns] is known for this screen.
  void _topUp() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_hasMore || _loading) return;
      if (_items.length < _columns * 4) _loadMore();
    });
  }

  Future<List<DiscoverItem>> _fetch(int page) =>
      _sortable ? widget.fetchSorted!(_sort, page) : widget.fetchPage!(page);

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _loadMore();
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 700) {
      _loadMore();
    }
  }

  Future<void> _loadMore() async {
    if (_loading || !_hasMore) return;
    final generation = _generation;
    setState(() => _loading = true);
    try {
      final next = await _fetch(_page + 1);
      if (!mounted || generation != _generation) return;
      setState(() {
        _page += 1;
        var added = 0;
        for (final i in next) {
          if (_seen.add(i.tmdbId)) {
            _items.add(i);
            added++;
          }
        }
        // An empty (or fully-duplicate) page, or TMDB's hard 500-page ceiling,
        // means there's nothing more to fetch.
        if (added == 0 || _page >= 500) _hasMore = false;
        _loading = false;
      });
      _topUp();
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = e;
        _loading = false;
        if (_items.isEmpty) _hasMore = false;
      });
    }
  }

  /// Switches the grid to [sort] and starts over from its first page.
  void _setSort(DiscoverSort sort) {
    if (sort == _sort) return;
    setState(() {
      _sort = sort;
      _generation++;
      _items.clear();
      _seen.clear();
      _selected = 0;
      _page = 0;
      _loading = false;
      _hasMore = true;
      _error = null;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _loadMore();
  }

  KeyEventResult _handleSortKey(LogicalKeyboardKey key) {
    const sorts = DiscoverSort.values;
    final i = sorts.indexOf(_sort);
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (i > 0) _setSort(sorts[i - 1]);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (i < sorts.length - 1) _setSort(sorts[i + 1]);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space) {
      if (_items.isNotEmpty) setState(() => _onSort = false);
      return KeyEventResult.handled;
    }
    // Up: already the top of the page.
    return KeyEventResult.handled;
  }

  void _pinSelected() {
    if (!_scroll.hasClients || _rowStep == 0) return;
    final row = _selected ~/ _columns;
    final target = (row * _rowStep - 24).clamp(
      0.0,
      _scroll.position.maxScrollExtent,
    );
    _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
    );
  }

  KeyEventResult _handleKey(int count, FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.backspace ||
        key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.browserBack) {
      // No gate here: maybePop routes into this page's PopScope, which is
      // where the press is claimed. Claiming twice would starve it.
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    if (_onSort) return _handleSortKey(key);
    if (count == 0) {
      // Nothing to move through (a sort with no results, or still loading),
      // so Up must still reach the switch or the page is a dead end.
      if (_sortable && key == LogicalKeyboardKey.arrowUp) {
        setState(() => _onSort = true);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    void move(int to) {
      setState(() => _selected = to.clamp(0, count - 1));
      _pinSelected();
      // Prefetch the next page as the selector nears the end of what's loaded.
      if (_selected >= count - _columns * 2) _loadMore();
    }

    if (key == LogicalKeyboardKey.arrowRight) {
      move(_selected + 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      move(_selected - 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      move(_selected + _columns);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (_sortable && _selected < _columns) {
        setState(() => _onSort = true);
        if (_scroll.hasClients) {
          _scroll.animateTo(
            0,
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
          );
        }
      } else {
        move(_selected - _columns);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space) {
      if (_selected >= 0 && _selected < count) _open(_items[_selected]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _open(DiscoverItem item) {
    // Warm ratings ahead of the push so they're already there on first paint.
    prefetchVixeoRatings(ref, mediaType: item.mediaType, tmdbId: item.tmdbId);
    final route = item.jellyfinMediaId != null
        ? DetailScreen.route(item.jellyfinMediaId!)
        : DiscoverDetailScreen.route(item);
    Navigator.of(context).push(route);
  }

  @override
  Widget build(BuildContext context) {
    final requestedIds = ref.watch(requestedTmdbIdsProvider);
    final count = _visible.length;
    if (count > 0 && _selected >= count) _selected = count - 1;

    // The remote's Back arrives as a system pop (not a key event). canPop is
    // false so we fully consume it and pop exactly once — otherwise Back leaked
    // past this grid down to the shell, which then jumped tabs (back to Home),
    // dropping the user on the launch page instead of the page they came from.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && BackGate.claim()) Navigator.of(context).pop();
      },
      child: Scaffold(
        backgroundColor: VixeoColors.surface,
        body: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: (node, event) => _handleKey(count, node, event),
          // See the note in LibraryBrowseScreen: the remote's Back pops this
          // page, so a corner arrow is a duplicate of a hardware button.
          child: SafeArea(child: _body(requestedIds)),
        ),
      ),
    );
  }

  Widget _header() => _Header(
    title: widget.title,
    sort: _sortable ? _sort : null,
    sortFocused: _onSort,
    onSort: _setSort,
  );

  Widget _body(Set<int> requestedIds) {
    if (_items.isEmpty) {
      final Widget status;
      if (_loading) {
        status = const Center(
          child: CircularProgressIndicator(color: VixeoColors.accent),
        );
      } else if (_error != null) {
        status = _Message(text: 'Could not load "${widget.title}".\n$_error');
      } else {
        status = _Message(text: 'Nothing in "${widget.title}" right now.');
      }
      if (!_sortable) return status;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          Expanded(child: status),
        ],
      );
    }
    return _Grid(
      header: _header(),
      items: _visible,
      selected: _onSort ? -1 : _selected,
      requestedIds: requestedIds,
      scroll: _scroll,
      loadingMore: _loading,
      onOpen: _open,
      onLayout: (cols, step) {
        _columns = cols;
        _rowStep = step;
      },
    );
  }
}

class _Grid extends StatelessWidget {
  const _Grid({
    required this.header,
    required this.items,
    required this.selected,
    required this.requestedIds,
    required this.scroll,
    required this.loadingMore,
    required this.onOpen,
    required this.onLayout,
  });

  final Widget header;
  final List<DiscoverItem> items;
  final int selected;
  final Set<int> requestedIds;
  final ScrollController scroll;
  final bool loadingMore;
  final ValueChanged<DiscoverItem> onOpen;
  final void Function(int columns, double rowStep) onLayout;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const hPad = 80.0;
        const gap = 20.0;
        final available = constraints.maxWidth - hPad * 2;
        final cardW = (constraints.maxWidth * 0.115).clamp(150.0, 220.0);
        final columns = ((available + gap) / (cardW + gap))
            .floor()
            .clamp(1, 12)
            .toInt();
        final cellW = (available - gap * (columns - 1)) / columns;
        final cellH = cellW / (2 / 3);
        final rowStep = cellH + gap;
        onLayout(columns, rowStep);

        return CustomScrollView(
          controller: scroll,
          // Pre-render ~2 rows beyond the viewport so posters are already
          // decoded before a fast remote scroll reaches them (the grid's
          // equivalent of the rows' cardW*3 overscan).
          scrollCacheExtent: ScrollCacheExtent.pixels(rowStep * 2),
          slivers: [
            SliverToBoxAdapter(child: header),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(hPad, 0, hPad, 24),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  crossAxisSpacing: gap,
                  mainAxisSpacing: gap,
                  childAspectRatio: 2 / 3,
                ),
                delegate: SliverChildBuilderDelegate((context, i) {
                  final item = items[i];
                  return DiscoverCard(
                    item: item,
                    width: cellW,
                    selected: i == selected,
                    tag: item.tagWithLocalOverride(requestedIds),
                    onTap: () => onOpen(item),
                  );
                }, childCount: items.length),
              ),
            ),
            SliverToBoxAdapter(
              child: SizedBox(
                height: loadingMore ? 72 : 48,
                child: loadingMore
                    ? const Center(
                        child: SizedBox(
                          width: 26,
                          height: 26,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.6,
                            color: VixeoColors.accent,
                          ),
                        ),
                      )
                    : null,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The page title and, for sortable pages, the Popular / New / Top rated
/// switch under it.
class _Header extends StatelessWidget {
  const _Header({
    required this.title,
    required this.sort,
    required this.sortFocused,
    required this.onSort,
  });

  final String title;

  /// Null hides the switch.
  final DiscoverSort? sort;
  final bool sortFocused;
  final ValueChanged<DiscoverSort> onSort;

  @override
  Widget build(BuildContext context) {
    final current = sort;
    return Padding(
      padding: const EdgeInsets.fromLTRB(80, 28, 80, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: VixeoColors.textPrimary,
              fontSize: 38,
              fontWeight: FontWeight.w800,
            ),
          ),
          if (current != null) ...[
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              children: [
                for (final s in DiscoverSort.values)
                  SeasonChip(
                    label: s.label,
                    selected: s == current,
                    focused: sortFocused && s == current,
                    onTap: () => onSort(s),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: const TextStyle(color: VixeoColors.textSecondary),
        ),
      ),
    );
  }
}
