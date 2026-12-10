import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../../core/motion.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/media_card.dart';
import '../detail/detail_screen.dart';
import 'search_controller.dart';

/// Which pane the keyboard selector is currently in.
enum _Region { keyboard, suggestions, results }

/// Special key tokens used in the on-screen keyboard grid.
const String _kSpace = '__space__';
const String _kDelete = '__delete__';

/// The on-screen keyboard layout, row by row. The top row holds the wide
/// Space bar and Backspace; every row below is a uniform 6-column grid of
/// letters then digits, so grid navigation stays simple and predictable.
const List<List<String>> _kbRows = [
  [_kSpace, _kDelete],
  ['a', 'b', 'c', 'd', 'e', 'f'],
  ['g', 'h', 'i', 'j', 'k', 'l'],
  ['m', 'n', 'o', 'p', 'q', 'r'],
  ['s', 't', 'u', 'v', 'w', 'x'],
  ['y', 'z', '0', '1', '2', '3'],
  ['4', '5', '6', '7', '8', '9'],
];

/// The search tab, styled for keyboard/d-pad use: an on-screen alphabet
/// keyboard and live title suggestions on the left, a poster grid of matching
/// movies & series on the right.
class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key, this.openNavRail, this.contentFocus});

  /// Requests keyboard focus (and thus opens) the app shell's side nav rail.
  /// Called when the selector is already at the leftmost column and arrowLeft
  /// is pressed again.
  final VoidCallback? openNavRail;

  /// Shell-owned focus node for this tab's content, so arrowing right out of
  /// the nav rail lands focus here. Null falls back to an internal node.
  final FocusNode? contentFocus;

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final FocusNode _ownFocus = FocusNode(debugLabel: 'SearchContent');
  FocusNode get _focus => widget.contentFocus ?? _ownFocus;

  final ScrollController _resultsScroll = ScrollController();
  Timer? _debounce;

  /// The query as typed on the on-screen keyboard, pushed (debounced) to the
  /// provider that drives the results.
  String _query = '';

  _Region _region = _Region.keyboard;

  // Keyboard selector position.
  int _kbRow = 1;
  int _kbCol = 0;

  int _sugIndex = 0;
  int _resultsIndex = 0;
  int _columns = 1;

  List<GlobalKey> _resultKeys = const [];
  List<GlobalKey> _sugKeys = const [];

  @override
  void dispose() {
    _debounce?.cancel();
    _ownFocus.dispose();
    _resultsScroll.dispose();
    super.dispose();
  }

  /// Keep the selected suggestion in view as the selector moves down/up the
  /// list — the suggestions live inside the left column's scroll view, which
  /// otherwise never follows the selection, leaving the bottom ones clipped.
  /// [down] picks the alignment edge so it only scrolls as far as needed.
  void _ensureSuggestionVisible(bool down) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_sugIndex < 0 || _sugIndex >= _sugKeys.length) return;
      final ctx = _sugKeys[_sugIndex].currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        duration: VixeoMotion.step,
        curve: VixeoMotion.standard,
        alignmentPolicy: down
            ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
            : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      );
    });
  }

  void _pushQuery() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () {
      ref.read(searchQueryProvider.notifier).state = _query;
    });
  }

  void _type(String ch) {
    setState(() => _query += ch);
    _pushQuery();
  }

  void _backspace() {
    if (_query.isEmpty) return;
    setState(() => _query = _query.substring(0, _query.length - 1));
    _pushQuery();
  }

  void _activateKey(String token) {
    switch (token) {
      case _kSpace:
        _type(' ');
      case _kDelete:
        _backspace();
      default:
        _type(token);
    }
  }

  void _open(BaseItemDto item) {
    final id = item.id;
    if (id == null) return;
    Navigator.of(context).push(DetailScreen.route(id, placeholder: item));
  }

  void _ensureResultVisible() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_resultsIndex < 0 || _resultsIndex >= _resultKeys.length) return;
      final ctx = _resultKeys[_resultsIndex].currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: 0.5,
        );
      }
    });
  }

  KeyEventResult _handleKey(
    List<BaseItemDto> results,
    List<String> suggestions,
    KeyEvent event,
  ) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;

    // Hardware typing: printable letters/digits from a real keyboard feed the
    // query directly, so desktop users aren't forced through the on-screen grid.
    if (key == LogicalKeyboardKey.backspace) {
      _backspace();
      return KeyEventResult.handled;
    }
    final ch = event.character;
    if (ch != null &&
        ch.length == 1 &&
        RegExp(r'[A-Za-z0-9]').hasMatch(ch) &&
        key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter &&
        key != LogicalKeyboardKey.space) {
      _type(ch.toLowerCase());
      return KeyEventResult.handled;
    }

    switch (_region) {
      case _Region.keyboard:
        return _handleKeyboard(key, results, suggestions);
      case _Region.suggestions:
        return _handleSuggestions(key, results, suggestions);
      case _Region.results:
        return _handleResults(key, results);
    }
  }

  KeyEventResult _handleKeyboard(
    LogicalKeyboardKey key,
    List<BaseItemDto> results,
    List<String> sug,
  ) {
    final row = _kbRows[_kbRow];
    if (key == LogicalKeyboardKey.arrowRight) {
      if (_kbCol < row.length - 1) {
        setState(() => _kbCol += 1);
      } else if (results.isNotEmpty) {
        setState(() => _region = _Region.results);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (_kbCol > 0) {
        setState(() => _kbCol -= 1);
      } else {
        widget.openNavRail?.call();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (_kbRow < _kbRows.length - 1) {
        setState(() {
          _kbRow += 1;
          _kbCol = _kbCol.clamp(0, _kbRows[_kbRow].length - 1);
        });
      } else if (sug.isNotEmpty) {
        setState(() {
          _region = _Region.suggestions;
          _sugIndex = 0;
        });
        _ensureSuggestionVisible(true);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (_kbRow > 0) {
        setState(() {
          _kbRow -= 1;
          _kbCol = _kbCol.clamp(0, _kbRows[_kbRow].length - 1);
        });
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space) {
      _activateKey(row[_kbCol]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _handleSuggestions(
    LogicalKeyboardKey key,
    List<BaseItemDto> results,
    List<String> sug,
  ) {
    if (sug.isEmpty) {
      setState(() => _region = _Region.keyboard);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (_sugIndex < sug.length - 1) {
        setState(() => _sugIndex += 1);
        _ensureSuggestionVisible(true);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (_sugIndex > 0) {
        setState(() => _sugIndex -= 1);
        _ensureSuggestionVisible(false);
      } else {
        setState(() {
          _region = _Region.keyboard;
          _kbRow = _kbRows.length - 1;
          _kbCol = 0;
        });
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (results.isNotEmpty) setState(() => _region = _Region.results);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      widget.openNavRail?.call();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space) {
      setState(() => _query = sug[_sugIndex]);
      _debounce?.cancel();
      ref.read(searchQueryProvider.notifier).state = _query;
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _handleResults(
    LogicalKeyboardKey key,
    List<BaseItemDto> results,
  ) {
    final count = results.length;
    if (count == 0) {
      setState(() => _region = _Region.keyboard);
      return KeyEventResult.handled;
    }
    final col = _columns <= 0 ? 1 : _columns;
    if (key == LogicalKeyboardKey.arrowRight) {
      if (_resultsIndex < count - 1) {
        setState(() => _resultsIndex += 1);
        _ensureResultVisible();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (_resultsIndex % col != 0) {
        setState(() => _resultsIndex -= 1);
        _ensureResultVisible();
      } else {
        setState(() => _region = _Region.keyboard);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (_resultsIndex + col < count) {
        setState(() => _resultsIndex += col);
        _ensureResultVisible();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (_resultsIndex - col >= 0) {
        setState(() => _resultsIndex -= col);
        _ensureResultVisible();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space) {
      _open(results[_resultsIndex.clamp(0, count - 1)]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  List<String> _suggestionsFrom(List<BaseItemDto> results) {
    final seen = <String>{};
    final out = <String>[];
    for (final item in results) {
      final name = item.name;
      if (name == null || name.isEmpty) continue;
      if (seen.add(name.toLowerCase())) out.add(name);
      if (out.length >= 8) break;
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(searchResultsProvider);
    final results = async.asData?.value ?? const <BaseItemDto>[];
    final suggestions = _query.trim().isEmpty
        ? const <String>[]
        : _suggestionsFrom(results);

    // Keep selection indices and the results grid's keys in sync with whatever
    // the latest query returned.
    if (_resultKeys.length != results.length) {
      _resultKeys = List<GlobalKey>.generate(
        results.length,
        (_) => GlobalKey(),
      );
    }
    if (_sugKeys.length != suggestions.length) {
      _sugKeys = List<GlobalKey>.generate(
        suggestions.length,
        (_) => GlobalKey(),
      );
    }
    _resultsIndex = results.isEmpty
        ? 0
        : _resultsIndex.clamp(0, results.length - 1);
    _sugIndex = suggestions.isEmpty
        ? 0
        : _sugIndex.clamp(0, suggestions.length - 1);
    if (_region == _Region.results && results.isEmpty) {
      _region = _Region.keyboard;
    }
    if (_region == _Region.suggestions && suggestions.isEmpty) {
      _region = _Region.keyboard;
    }

    final screenW = MediaQuery.sizeOf(context).width;
    final keySize = (screenW * 0.03).clamp(46.0, 60.0);
    const kbGap = 10.0;
    final kbWidth = keySize * 6 + kbGap * 5;

    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: (_, e) => _handleKey(results, suggestions, e),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(148, 28, 48, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: kbWidth,
                child: SingleChildScrollView(
                  // As with the results grid, don't clip the cross axis so the
                  // rightmost/leftmost key's aurora glow can bloom past the
                  // column edge rather than being sliced off.
                  clipBehavior: Clip.none,
                  padding: const EdgeInsets.only(top: 8, bottom: 32),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _QueryDisplay(query: _query),
                      const SizedBox(height: 20),
                      _Keyboard(
                        keySize: keySize,
                        gap: kbGap,
                        selectedRow: _kbRow,
                        selectedCol: _kbCol,
                        active: _region == _Region.keyboard,
                        onKey: _activateKey,
                      ),
                      if (suggestions.isNotEmpty) ...[
                        const SizedBox(height: 28),
                        _Suggestions(
                          suggestions: suggestions,
                          itemKeys: _sugKeys,
                          selected: _sugIndex,
                          active: _region == _Region.suggestions,
                          onTap: (s) {
                            setState(() => _query = s);
                            _debounce?.cancel();
                            ref.read(searchQueryProvider.notifier).state = s;
                          },
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 40),
              Expanded(
                child: _query.trim().isEmpty
                    ? const _Prompt()
                    : async.when(
                        loading: () => results.isEmpty
                            ? const Center(
                                child: CircularProgressIndicator(
                                  color: VixeoColors.accent,
                                ),
                              )
                            : _resultsBody(results, screenW),
                        error: (e, _) => Center(
                          child: Text(
                            '$e',
                            style: const TextStyle(
                              color: VixeoColors.textSecondary,
                            ),
                          ),
                        ),
                        data: (items) => items.isEmpty
                            ? const _NoResults()
                            : _resultsBody(items, screenW),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _resultsBody(List<BaseItemDto> items, double screenW) {
    final cardW = (screenW * 0.105).clamp(140.0, 190.0);
    final cardH = cardW / (2 / 3);
    const gap = 18.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        _columns = ((constraints.maxWidth + gap) / (cardW + gap)).floor().clamp(
          1,
          999,
        );
        return SingleChildScrollView(
          controller: _resultsScroll,
          // Don't clip the cross axis: a selected poster's scale-up + aurora
          // glow at the left/right column can bleed past the viewport edge
          // instead of being sliced off. Vertical overflow lands in empty
          // canvas above/below, so it reads clean.
          clipBehavior: Clip.none,
          padding: const EdgeInsets.fromLTRB(2, 12, 2, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Results (${items.length})',
                style: const TextStyle(
                  color: VixeoColors.textPrimary,
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (var i = 0; i < items.length; i++)
                    KeyedSubtree(
                      key: _resultKeys[i],
                      child: SizedBox(
                        width: cardW,
                        height: cardH * 1.02,
                        child: Center(
                          child: MediaCard(
                            item: items[i],
                            width: cardW,
                            selected:
                                _region == _Region.results &&
                                _resultsIndex == i,
                            onTap: () => _open(items[i]),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The text-entry read-out above the keyboard: the query so far with a blinking
/// caret, or a hint when empty.
class _QueryDisplay extends StatelessWidget {
  const _QueryDisplay({required this.query});
  final String query;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 60,
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      decoration: BoxDecoration(
        color: VixeoSpace.glassFill,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: VixeoSpace.glassBorder),
      ),
      child: Row(
        children: [
          const Icon(Icons.search_rounded, color: VixeoColors.textSecondary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              query.isEmpty ? 'Search…' : query,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: query.isEmpty
                    ? VixeoColors.textMuted
                    : VixeoColors.textPrimary,
                fontSize: 22,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Keyboard extends StatelessWidget {
  const _Keyboard({
    required this.keySize,
    required this.gap,
    required this.selectedRow,
    required this.selectedCol,
    required this.active,
    required this.onKey,
  });

  final double keySize;
  final double gap;
  final int selectedRow;
  final int selectedCol;
  final bool active;
  final ValueChanged<String> onKey;

  @override
  Widget build(BuildContext context) {
    final fullWidth = keySize * 6 + gap * 5;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var r = 0; r < _kbRows.length; r++) ...[
          if (r > 0) SizedBox(height: gap),
          _buildRow(r, fullWidth),
        ],
      ],
    );
  }

  Widget _buildRow(int r, double fullWidth) {
    final row = _kbRows[r];
    if (r == 0) {
      // Space (wide) + Backspace share the top row.
      final delW = keySize;
      final spaceW = fullWidth - delW - gap;
      return Row(
        children: [
          _KeyCell(
            width: spaceW,
            height: keySize,
            focused: active && selectedRow == 0 && selectedCol == 0,
            icon: Icons.space_bar_rounded,
            onTap: () => onKey(_kSpace),
          ),
          SizedBox(width: gap),
          _KeyCell(
            width: delW,
            height: keySize,
            focused: active && selectedRow == 0 && selectedCol == 1,
            icon: Icons.backspace_rounded,
            onTap: () => onKey(_kDelete),
          ),
        ],
      );
    }
    return Row(
      children: [
        for (var c = 0; c < row.length; c++) ...[
          if (c > 0) SizedBox(width: gap),
          _KeyCell(
            width: keySize,
            height: keySize,
            focused: active && selectedRow == r && selectedCol == c,
            label: row[c].toUpperCase(),
            onTap: () => onKey(row[c]),
          ),
        ],
      ],
    );
  }
}

class _KeyCell extends StatelessWidget {
  const _KeyCell({
    required this.width,
    required this.height,
    required this.focused,
    required this.onTap,
    this.label,
    this.icon,
  });

  final double width;
  final double height;
  final bool focused;
  final VoidCallback onTap;
  final String? label;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          // Snap the highlight quickly with a tight, low-bloom glow. A slow
          // fade of a big blurred shadow leaves each just-left key glowing as
          // the next lights up — reading as a smear/trail when arrowing fast.
          duration: const Duration(milliseconds: 70),
          curve: VixeoMotion.standard,
          width: width,
          height: height,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: focused ? VixeoColors.focusFill : VixeoSpace.glassFill,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: VixeoSpace.buttonEdge),
            boxShadow: focused ? VixeoFocus.ringShadow : null,
          ),
          child: icon != null
              ? Icon(
                  icon,
                  color: focused
                      ? VixeoColors.onFocus
                      : VixeoColors.textSecondary,
                  size: 24,
                )
              : Text(
                  label ?? '',
                  style: TextStyle(
                    color: focused
                        ? VixeoColors.onFocus
                        : VixeoColors.textPrimary,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
        ),
      ),
    );
  }
}

class _Suggestions extends StatelessWidget {
  const _Suggestions({
    required this.suggestions,
    required this.itemKeys,
    required this.selected,
    required this.active,
    required this.onTap,
  });

  final List<String> suggestions;
  final List<GlobalKey> itemKeys;
  final int selected;
  final bool active;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(left: 4, bottom: 8),
          child: Text(
            'Suggestions',
            style: TextStyle(
              color: VixeoColors.textMuted,
              fontSize: 15,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
            ),
          ),
        ),
        for (var i = 0; i < suggestions.length; i++)
          KeyedSubtree(
            key: i < itemKeys.length ? itemKeys[i] : null,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => onTap(suggestions[i]),
                child: AnimatedContainer(
                  duration: VixeoMotion.fast,
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: active && selected == i
                        ? VixeoColors.focusFill
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: active && selected == i
                          ? VixeoColors.focusFill
                          : Colors.transparent,
                    ),
                  ),
                  child: Text(
                    suggestions[i],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: active && selected == i
                          ? VixeoColors.onFocus
                          : VixeoColors.textSecondary,
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _Prompt extends StatelessWidget {
  const _Prompt();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.travel_explore_rounded,
            color: VixeoColors.textMuted,
            size: 52,
          ),
          SizedBox(height: 16),
          Text(
            'Find something to watch',
            style: TextStyle(color: VixeoColors.textSecondary, fontSize: 21),
          ),
        ],
      ),
    );
  }
}

class _NoResults extends StatelessWidget {
  const _NoResults();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Text(
        'No matches.',
        style: TextStyle(color: VixeoColors.textSecondary, fontSize: 20),
      ),
    );
  }
}
