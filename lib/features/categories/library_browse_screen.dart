import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../../core/util/back_gate.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/media_card.dart';
import '../detail/detail_screen.dart';

/// A full-page poster grid for browsing a Jellyfin library slice — everything in
/// a genre, a collection, or from a studio. Fed by a [fetchPage] closure the
/// caller supplies (one screen serves all three), it pages on demand as the
/// selector or scroll nears the end, so the grid isn't capped at one API page.
/// Full keyboard navigation: arrows move the selector, Enter opens a title, Esc
/// goes back.
class LibraryBrowseScreen extends ConsumerStatefulWidget {
  const LibraryBrowseScreen({
    super.key,
    required this.title,
    required this.fetchPage,
  });

  final String title;

  /// Fetches one (0-based) page given its start index and page size. Returning
  /// fewer items than [limit] signals the end of the collection.
  final Future<List<BaseItemDto>> Function(int startIndex, int limit) fetchPage;

  static Route<void> route({
    required String title,
    required Future<List<BaseItemDto>> Function(int startIndex, int limit)
    fetchPage,
  }) {
    return MaterialPageRoute(
      builder: (_) => LibraryBrowseScreen(title: title, fetchPage: fetchPage),
    );
  }

  @override
  ConsumerState<LibraryBrowseScreen> createState() =>
      _LibraryBrowseScreenState();
}

class _LibraryBrowseScreenState extends ConsumerState<LibraryBrowseScreen> {
  static const int _pageSize = 60;

  final FocusNode _focus = FocusNode(debugLabel: 'LibraryBrowse');
  final ScrollController _scroll = ScrollController();

  final List<BaseItemDto> _items = [];
  final Set<String> _seen = {};
  int _selected = 0;
  int _columns = 1;
  double _rowStep = 0;

  bool _loading = false;
  bool _hasMore = true;
  Object? _error;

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
    setState(() => _loading = true);
    try {
      final next = await widget.fetchPage(_items.length, _pageSize);
      if (!mounted) return;
      setState(() {
        var added = 0;
        for (final i in next) {
          final id = i.id;
          if (id != null && _seen.add(id)) {
            _items.add(i);
            added++;
          }
        }
        // Short page (or all duplicates) means we've reached the end.
        if (next.length < _pageSize || added == 0) _hasMore = false;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
        if (_items.isEmpty) _hasMore = false;
      });
    }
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
    if (count == 0) return KeyEventResult.ignored;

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
      move(_selected - _columns);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space) {
      if (_selected >= 0 && _selected < _items.length) _open(_items[_selected]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _open(BaseItemDto item) {
    final id = item.id;
    if (id == null) return;
    Navigator.of(context).push(DetailScreen.route(id, placeholder: item));
  }

  @override
  Widget build(BuildContext context) {
    final count = _items.length;
    if (count > 0 && _selected >= count) _selected = count - 1;

    // The remote's Back arrives as a system pop (not a key event). canPop is
    // false so we fully consume it and pop exactly once — otherwise Back leaked
    // past this grid down to the shell, which then jumped tabs (back to Home),
    // dropping the user on the launch page instead of the page they came from.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !BackGate.claim()) return;
        Navigator.of(context).pop();
      },
      child: Scaffold(
        backgroundColor: VixeoColors.surface,
        body: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: (node, event) => _handleKey(count, node, event),
          // No on-screen back affordance: this is a TV surface and the remote's
          // Back already pops the page (see the PopScope above). An arrow in
          // the corner is a second control for the thing the hardware button
          // does, and it sits where nothing else is focusable.
          child: SafeArea(child: _body()),
        ),
      ),
    );
  }

  Widget _body() {
    if (_items.isEmpty) {
      if (_loading) {
        return const Center(
          child: CircularProgressIndicator(color: VixeoColors.accent),
        );
      }
      if (_error != null) {
        return _Message(text: 'Could not load "${widget.title}".\n$_error');
      }
      return _Message(text: 'Nothing in "${widget.title}" right now.');
    }
    return _Grid(
      title: widget.title,
      items: _items,
      selected: _selected,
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
    required this.title,
    required this.items,
    required this.selected,
    required this.scroll,
    required this.loadingMore,
    required this.onOpen,
    required this.onLayout,
  });

  final String title;
  final List<BaseItemDto> items;
  final int selected;
  final ScrollController scroll;
  final bool loadingMore;
  final ValueChanged<BaseItemDto> onOpen;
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
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(hPad, 28, hPad, 20),
                child: Text(
                  title,
                  style: const TextStyle(
                    color: VixeoColors.textPrimary,
                    fontSize: 38,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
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
                  return MediaCard(
                    item: item,
                    width: cellW,
                    selected: i == selected,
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
