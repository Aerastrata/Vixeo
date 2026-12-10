import 'dart:async';
import 'dart:math' as math;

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
import '../../core/widgets/glass.dart';
import '../../core/widgets/media_card.dart';
import '../../core/widgets/media_row.dart';
import '../auth/auth_controller.dart';
import '../../services/vixeo_ratings_service.dart';
import '../../services/seerr_service.dart';
import '../detail/detail_parts.dart';
import '../detail/detail_screen.dart';
import '../discover/discover_controller.dart';
import '../discover/discover_detail_screen.dart';
import '../discover/widgets/discover_card.dart';
import 'person_controller.dart';

/// An actor's page: who they are, what of theirs is already in the library,
/// and what isn't yet — the second half opening the Discover page, where it
/// can be requested.
///
/// Composition follows the title pages' poster-first hero: a portrait at the
/// gutter where a title page has its poster, the name and facts beside it, a
/// strip of numbers, and the biography in the same "… More" synopsis slot
/// (Select opens the card out to the full text). Under that, two
/// poster rows — "In your library" and "More with" the person — on the title
/// pages' [DetailCarousel], every card captioned with the character played.
///
/// Focus is one vertical list of stops (bio, then each row) with a column in
/// each row; Up/Down walk the stops and the page scrolls the minimum needed to
/// show the one landed on, the same rule the drawer follows.
class PersonScreen extends ConsumerStatefulWidget {
  const PersonScreen({super.key, required this.person, this.photoUrl});

  final PersonKey person;

  /// The headshot the cast card was already showing, so the portrait isn't
  /// empty while the page loads.
  final String? photoUrl;

  static Route<void> route({
    String? jellyfinId,
    int? tmdbId,
    required String name,
    String? photoUrl,
  }) {
    return vixeoSharedAxisRoute(
      PersonScreen(
        person: (jellyfinId: jellyfinId, tmdbId: tmdbId, name: name),
        photoUrl: photoUrl,
      ),
    );
  }

  @override
  ConsumerState<PersonScreen> createState() => _PersonScreenState();
}

/// [slide] is a side stop: the backdrop's credit in the top-right, reached
/// with Right from the bio and left with Left; it isn't in the vertical order.
enum _Stop { bio, slide, filter, library, more }

/// The kind half of the filter bar.
enum _Kind {
  all('All'),
  films('Films'),
  series('Series');

  const _Kind(this.label);
  final String label;
}

// Two columns: who they are, fixed on the left; their work, scrolling on the
// right under a window onto the backdrop slideshow.

/// The left column's edge, width, and the gap to the right column.
const double _kLeftWidth = 500;
const double _kColumnGap = 64;
const double _kTop = 206;

/// Portrait diameter. A circle reads as "a person" where a 2:3 frame read as
/// one more title card.
const double _kPortrait = 132;

/// How far down the right column starts, leaving the slideshow on show above
/// it, and the block under that: the "Filmography" title and the filter chips.
/// The slideshow is a band across the top, not the whole wall.
const double _kBand = 600;

/// The filter chips are pinned at this height in the right column — where the
/// mock had its tabs, level with the facts card — and the grids scroll in the
/// window beneath them, clipped at its top edge.
const double _kChipsTop = 344;
const double _kGridTop = 420;

/// Room above the first grid row for its focus lift.
const double _kGridPad = 14;

/// A section title ("In your library  12") and the space under the section.
const double _kTitleHeight = 56;
const double _kSectionGap = 26;

/// Space between cards across, and the slack under each grid row.
const double _kCardGap = 22;
const double _kRowGap = 22;
const double _kGridRight = 64;

double _rightX() => kDetailGutter + _kLeftWidth + _kColumnGap;

class _PersonScreenState extends ConsumerState<PersonScreen> {
  final FocusNode _focus = FocusNode(debugLabel: 'PersonPage');
  final ScrollController _scroll = ScrollController();

  _Stop? _stop;

  /// Whether the user has moved yet. Until they have, the cursor follows the
  /// data in: it waits on the first grid that has cards rather than stranding
  /// itself on the bio because that was all there was a frame ago.
  bool _moved = false;

  /// The focused card's index within its section's grid.
  int _libraryIndex = 0;
  int _moreIndex = 0;

  /// Whether "Read more" has opened the biography card out to its full text.
  bool _bioOpen = false;
  final ScrollController _bioScroll = ScrollController();

  _Kind _kind = _Kind.all;
  DiscoverSort _sort = DiscoverSort.popular;

  /// Which chip the cursor is on while on the filter bar: the kinds first,
  /// then the sorts, as one strip.
  int _chip = 0;

  /// The two grids after the filter bar has had its say.
  List<PersonLibraryCredit> _lib = const [];
  List<SeerrPersonCredit> _mor = const [];

  // Refreshed each build for the key handler, which runs between builds.
  List<_Stop> _stops = const [];
  PersonPageData? _data;
  _Grid _grid = const _Grid(columns: 8, cardWidth: 180);
  final GlobalKey<_BackdropShowState> _show = GlobalKey();

  @override
  void dispose() {
    _focus.dispose();
    _scroll.dispose();
    _bioScroll.dispose();
    super.dispose();
  }

  int _count(_Stop s) => switch (s) {
    _Stop.bio || _Stop.slide || _Stop.filter => 1,
    _Stop.library => _lib.length,
    _Stop.more => _mor.length,
  };

  int _index(_Stop s) => switch (s) {
    _Stop.bio || _Stop.slide || _Stop.filter => 0,
    _Stop.library => _libraryIndex,
    _Stop.more => _moreIndex,
  };

  void _setIndex(_Stop s, int i) {
    switch (s) {
      case _Stop.bio || _Stop.slide || _Stop.filter:
        break;
      case _Stop.library:
        _libraryIndex = i;
      case _Stop.more:
        _moreIndex = i;
    }
  }

  // ---------------------------------------------------------------- keys --

  /// The right-column stop to go back to from the bio.
  _Stop? _lastRight;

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
    if (isBack) {
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }

    final isSelect =
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space;
    final stops = _stops;
    final stop = _stop;
    if (stop == null) return KeyEventResult.handled;
    final cols = _grid.columns;
    final hasBio = _data?.biography != null;

    if (isSelect) {
      _activate(stop);
      return KeyEventResult.handled;
    }

    // The bio is the left column's one stop: Right crosses back to wherever
    // the cursor last was on the right.
    if (stop == _Stop.bio) {
      // Opened out, Up/Down read through the rest of the text.
      if (_bioOpen &&
          (key == LogicalKeyboardKey.arrowUp ||
              key == LogicalKeyboardKey.arrowDown) &&
          _bioScroll.hasClients) {
        final pos = _bioScroll.position;
        final dy = key == LogicalKeyboardKey.arrowDown ? 140.0 : -140.0;
        _bioScroll.animateTo(
          (pos.pixels + dy).clamp(0.0, pos.maxScrollExtent),
          duration: VixeoMotion.base,
          curve: VixeoMotion.standard,
        );
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowRight && stops.isNotEmpty) {
        // Leaving the card folds it back up.
        _bioOpen = false;
        final back = _lastRight != null && stops.contains(_lastRight)
            ? _lastRight!
            : stops.firstWhere(_isGrid, orElse: () => stops.first);
        setState(() => _stop = back);
        _reveal(back, _index(back));
      }
      return KeyEventResult.handled;
    }

    void toBio() {
      if (!hasBio) return;
      setState(() {
        _moved = true;
        _lastRight = stop;
        _stop = _Stop.bio;
      });
    }

    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      final down = key == LogicalKeyboardKey.arrowDown;
      final i = _index(stop);
      final col = i % cols;
      final n = _count(stop);
      final si = stops.indexOf(stop);
      _Stop nextStop = stop;
      int nextIndex = i;
      if (_isGrid(stop) && down && i + cols < n) {
        nextIndex = i + cols;
      } else if (_isGrid(stop) && down && (i ~/ cols) < ((n - 1) ~/ cols)) {
        // A short last row: drop onto its last card rather than stopping.
        nextIndex = n - 1;
      } else if (_isGrid(stop) && !down && i - cols >= 0) {
        nextIndex = i - cols;
      } else {
        // Off the edge of this grid: into the neighbouring stop, keeping the
        // column — a grid's first row going down, its last row going up.
        final ns = si + (down ? 1 : -1);
        if (ns < 0 || ns >= stops.length) return KeyEventResult.handled;
        nextStop = stops[ns];
        final m = _count(nextStop);
        if (!_isGrid(nextStop)) {
          nextIndex = 0;
        } else if (down) {
          nextIndex = col.clamp(0, m - 1);
        } else {
          final lastRow = (m - 1) ~/ cols;
          nextIndex = (lastRow * cols + col).clamp(0, m - 1);
        }
      }
      setState(() {
        _moved = true;
        _stop = nextStop;
        _setIndex(nextStop, nextIndex);
      });
      _reveal(nextStop, nextIndex);
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      final right = key == LogicalKeyboardKey.arrowRight;
      switch (stop) {
        case _Stop.bio:
          break;
        case _Stop.slide:
          if (!right) toBio();
        case _Stop.filter:
          if (!right && _chip == 0) {
            toBio();
          } else {
            final next = (_chip + (right ? 1 : -1)).clamp(
              0,
              _Kind.values.length + DiscoverSort.values.length - 1,
            );
            if (next != _chip) setState(() => _chip = next);
          }
        case _Stop.library || _Stop.more:
          final i = _index(stop);
          // The left wall of the grid opens onto the bio; the right wall is a
          // wall, the way a grid on a remote is expected to behave.
          if (!right && i % cols == 0) {
            toBio();
            break;
          }
          final next = i + (right ? 1 : -1);
          if (next < 0 || next >= _count(stop) || next ~/ cols != i ~/ cols) {
            break;
          }
          setState(() {
            _moved = true;
            _setIndex(stop, next);
          });
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Where each section starts in the right column's scroll coordinates.
  double _sectionTop(_Stop s) {
    var y = _kGridPad;
    for (final t in const [_Stop.library, _Stop.more]) {
      if (t == s) return y;
      final n = _count(t);
      if (n == 0) continue;
      y += _kTitleHeight + _grid.rows(n) * _grid.rowExtent + _kSectionGap;
    }
    return y;
  }

  /// Keep the selector where it is and move the grid under it: the focused
  /// row always sits at the top of the window (a section's first row with its
  /// title), so the row above is gone entirely rather than showing the bottom
  /// halves of its posters, and only the row below peeks in. At the end of the
  /// list the scroll runs out and the selector moves down instead.
  void _reveal(_Stop stop, int index) {
    if (!_scroll.hasClients || stop == _Stop.bio) return;
    final first = _stops.firstWhere(_isGrid, orElse: () => _Stop.filter);
    final row = index ~/ _grid.columns;
    double target;
    if (!_isGrid(stop) || (stop == first && row == 0)) {
      target = 0;
    } else {
      final sectionTop = _sectionTop(stop);
      target =
          (row == 0
              ? sectionTop
              : sectionTop + _kTitleHeight + row * _grid.rowExtent) -
          _kGridPad;
    }
    final max = _scroll.position.maxScrollExtent;
    _scroll.animateTo(
      target.clamp(0.0, max),
      duration: VixeoMotion.slow,
      curve: VixeoMotion.standard,
    );
  }

  void _activate(_Stop stop) {
    final data = _data;
    switch (stop) {
      case _Stop.bio:
        if (data?.biography != null) {
          setState(() => _bioOpen = !_bioOpen);
          if (_bioScroll.hasClients) _bioScroll.jumpTo(0);
        }
      case _Stop.slide:
        final slide = _show.currentState?.current;
        if (slide == null) return;
        final jf = slide.jellyfinId;
        final item = slide.discover;
        if (jf != null) {
          Navigator.of(context).push(DetailScreen.route(jf));
        } else if (item != null) {
          prefetchVixeoRatings(
            ref,
            mediaType: item.mediaType,
            tmdbId: item.tmdbId,
          );
          Navigator.of(context).push(DiscoverDetailScreen.route(item));
        }
      case _Stop.filter:
        final kinds = _Kind.values.length;
        setState(() {
          if (_chip < kinds) {
            _kind = _Kind.values[_chip];
          } else {
            _sort = DiscoverSort.values[_chip - kinds];
          }
          // A new order starts each grid from its first card.
          _libraryIndex = 0;
          _moreIndex = 0;
        });
      case _Stop.library:
        if (data == null || _lib.isEmpty) return;
        final item = _lib[_libraryIndex.clamp(0, _lib.length - 1)].item;
        final id = item.id;
        if (id != null) {
          Navigator.of(context).push(DetailScreen.route(id, placeholder: item));
        }
      case _Stop.more:
        if (data == null || _mor.isEmpty) return;
        final item = _mor[_moreIndex.clamp(0, _mor.length - 1)].item;
        prefetchVixeoRatings(
          ref,
          mediaType: item.mediaType,
          tmdbId: item.tmdbId,
        );
        Navigator.of(context).push(
          item.jellyfinMediaId != null
              ? DetailScreen.route(item.jellyfinMediaId!)
              : DiscoverDetailScreen.route(item),
        );
    }
  }

  void _closeBio() {
    setState(() => _bioOpen = false);
    _focus.requestFocus();
  }

  // --------------------------------------------------------------- build --

  bool _isGrid(_Stop s) => s == _Stop.library || s == _Stop.more;

  /// Apply the filter bar to both grids.
  void _applyFilter(PersonPageData? data) {
    if (data == null) {
      _lib = const [];
      _mor = const [];
      return;
    }
    bool kindOk(bool isSeries) => switch (_kind) {
      _Kind.all => true,
      _Kind.films => !isSeries,
      _Kind.series => isSeries,
    };
    final lib = [
      for (final c in data.library)
        if (kindOk(c.item.type == BaseItemKind.series)) c,
    ];
    final mor = [
      for (final c in data.more)
        if (kindOk(c.item.mediaType == 'tv')) c,
    ];
    switch (_sort) {
      case DiscoverSort.popular:
        // The controller already ranks both lists this way.
        break;
      case DiscoverSort.newest:
        lib.sort((a, b) => _libDate(b).compareTo(_libDate(a)));
        mor.sort(
          (a, b) => (b.item.releaseDate ?? DateTime(1900)).compareTo(
            a.item.releaseDate ?? DateTime(1900),
          ),
        );
      case DiscoverSort.topRated:
        lib.sort((a, b) => _libScore(b).compareTo(_libScore(a)));
        mor.sort(
          (a, b) => _score(
            b.item.voteAverage,
            b.voteCount,
          ).compareTo(_score(a.item.voteAverage, a.voteCount)),
        );
    }
    _lib = lib;
    _mor = mor;
  }

  void _syncStops(PersonPageData? data) {
    _data = data;
    _applyFilter(data);
    final hasAny =
        data != null && (data.library.isNotEmpty || data.more.isNotEmpty);
    // The right column, top to bottom. The bio sits apart, in the left one.
    final stops = <_Stop>[
      if (data?.backdrops.isNotEmpty ?? false) _Stop.slide,
      if (hasAny) _Stop.filter,
      if (_lib.isNotEmpty) _Stop.library,
      if (_mor.isNotEmpty) _Stop.more,
    ];
    _stops = stops;
    if (data != null) {
      _libraryIndex = _lib.isEmpty
          ? 0
          : _libraryIndex.clamp(0, _lib.length - 1);
      _moreIndex = _mor.isEmpty ? 0 : _moreIndex.clamp(0, _mor.length - 1);
    }
    final hasBio = data?.biography != null;
    if (_stop == _Stop.bio && hasBio) return;
    if (_moved && _stop != null && stops.contains(_stop)) return;
    // Until the user moves, follow the data in: the first grid, else the
    // filter (a filter that emptied both grids), else the bio.
    _stop = stops.firstWhere(
      _isGrid,
      orElse: () => stops.contains(_Stop.filter)
          ? _Stop.filter
          : (hasBio ? _Stop.bio : (stops.isEmpty ? null : stops.first)) ??
                _Stop.filter,
    );
    if (stops.isEmpty && !hasBio) _stop = null;
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(personPageProvider(widget.person));
    final data = async.asData?.value;
    _syncStops(data);
    final size = MediaQuery.sizeOf(context);
    final rightX = _rightX();
    _grid = _Grid.fit(size.width - rightX - _kGridRight);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !BackGate.claim()) return;
        if (_bioOpen) {
          _closeBio();
        } else {
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        backgroundColor: VixeoColors.canvas,
        body: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _handleKey,
          child: Stack(
            fit: StackFit.expand,
            children: [
              RepaintBoundary(
                child: _BackdropShow(
                  key: _show,
                  focused: _stop == _Stop.slide,
                  slides: data?.backdrops ?? const [],
                  size: size,
                ),
              ),
              // The right column: the chips pinned, the grids scrolling in
              // the window under them.
              if (data != null &&
                  (data.library.isNotEmpty || data.more.isNotEmpty))
                Positioned(
                  left: rightX,
                  top: _kChipsTop,
                  child: _buildFilterBar(data),
                ),
              Positioned(
                left: rightX,
                top: _kGridTop,
                right: 0,
                bottom: 0,
                // Clipped at the top only, so a focused card's lift still
                // spills past the column's side edges.
                child: ClipRect(
                  clipper: const _TopEdgeClip(),
                  child: CustomScrollView(
                    controller: _scroll,
                    physics: const NeverScrollableScrollPhysics(),
                    clipBehavior: Clip.none,
                    slivers: [
                      const SliverToBoxAdapter(
                        child: SizedBox(height: _kGridPad),
                      ),
                      if (data == null)
                        SliverToBoxAdapter(
                          child: SizedBox(
                            height: 300,
                            child: Center(
                              child: async.hasError
                                  ? Text(
                                      '${async.error}',
                                      style: const TextStyle(
                                        color: VixeoColors.textSecondary,
                                      ),
                                    )
                                  : const VixeoLoader(),
                            ),
                          ),
                        )
                      else ...[
                        if (_lib.isNotEmpty)
                          ..._section(
                            title: 'In your library',
                            stop: _Stop.library,
                            count: _lib.length,
                            card: (i, selected) =>
                                _libraryCard(data, i, selected),
                          ),
                        if (_mor.isNotEmpty)
                          ..._section(
                            title: _lib.isEmpty
                                ? switch (_kind) {
                                    _Kind.all => 'Films & shows',
                                    _Kind.films => 'Films',
                                    _Kind.series => 'Series',
                                  }
                                : 'More with ${data.name.split(' ').first}',
                            stop: _Stop.more,
                            count: _mor.length,
                            card: (i, selected) => _moreCard(data, i, selected),
                          ),
                        if (_lib.isEmpty && _mor.isEmpty)
                          SliverToBoxAdapter(
                            child: Text(
                              data.library.isEmpty && data.more.isEmpty
                                  ? 'Nothing of theirs to show yet.'
                                  : 'No ${_kind.label.toLowerCase()} to show.',
                              style: const TextStyle(
                                color: VixeoColors.textSecondary,
                                fontSize: 22,
                              ),
                            ),
                          ),
                      ],
                      const SliverToBoxAdapter(child: SizedBox(height: 60)),
                    ],
                  ),
                ),
              ),
              // The left column: who they are. Fixed while the work scrolls.
              Positioned(
                left: kDetailGutter,
                top: _kTop,
                width: _kLeftWidth,
                bottom: 56,
                child: RepaintBoundary(child: _buildLeft(data)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// All / Films / Series, a hairline, then Popular / New / Top rated — the
  /// Discover category pages' chips. Left/Right walk the strip, Select picks.
  Widget _buildFilterBar(PersonPageData data) {
    final onBar = _stop == _Stop.filter;
    final kinds = _Kind.values.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            for (var i = 0; i < kinds; i++) ...[
              if (i > 0) const SizedBox(width: 12),
              SeasonChip(
                label: _Kind.values[i].label,
                selected: _kind == _Kind.values[i],
                focused: onBar && _chip == i,
                onTap: () {
                  setState(() {
                    _stop = _Stop.filter;
                    _chip = i;
                  });
                  _activate(_Stop.filter);
                },
              ),
            ],
            Container(
              width: 1,
              height: 30,
              margin: const EdgeInsets.symmetric(horizontal: 22),
              color: const Color(0x40FFFFFF),
            ),
            for (var j = 0; j < DiscoverSort.values.length; j++) ...[
              if (j > 0) const SizedBox(width: 12),
              SeasonChip(
                label: DiscoverSort.values[j].label,
                selected: _sort == DiscoverSort.values[j],
                focused: onBar && _chip == kinds + j,
                onTap: () {
                  setState(() {
                    _stop = _Stop.filter;
                    _chip = kinds + j;
                  });
                  _activate(_Stop.filter);
                },
              ),
            ],
          ],
        ),
      ],
    );
  }

  /// One titled grid, built a row at a time as it scrolls into view.
  List<Widget> _section({
    required String title,
    required _Stop stop,
    required int count,
    required Widget Function(int index, bool selected) card,
  }) {
    final active = _stop == stop;
    final focused = active ? _index(stop) : -1;
    final cols = _grid.columns;
    return [
      SliverToBoxAdapter(
        child: SizedBox(
          height: _kTitleHeight,
          child: Align(
            alignment: Alignment.topLeft,
            child: RowHeader(
              title,
              active: active,
              count: count,
              padding: const EdgeInsets.only(bottom: 14),
            ),
          ),
        ),
      ),
      SliverFixedExtentList(
        itemExtent: _grid.rowExtent,
        delegate: SliverChildBuilderDelegate((context, row) {
          final start = row * cols;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = start; i < start + cols && i < count; i++) ...[
                if (i > start) const SizedBox(width: _kCardGap),
                card(i, i == focused),
              ],
            ],
          );
        }, childCount: _grid.rows(count)),
      ),
      const SliverToBoxAdapter(child: SizedBox(height: _kSectionGap)),
    ];
  }

  Widget _libraryCard(PersonPageData data, int i, bool selected) {
    final c = _lib[i];
    final w = _grid.cardWidth;
    return _Captioned(
      width: w,
      selected: selected,
      role: c.role,
      fallbackTitle: c.item.name,
      detail: _libraryDetail(c),
      child: MediaCard(
        item: c.item,
        width: w,
        selected: selected,
        onTap: () {
          setState(() {
            _stop = _Stop.library;
            _libraryIndex = i;
          });
          _activate(_Stop.library);
        },
      ),
    );
  }

  Widget _moreCard(PersonPageData data, int i, bool selected) {
    final c = _mor[i];
    final w = _grid.cardWidth;
    final requested = ref.watch(requestedTmdbIdsProvider);
    return _Captioned(
      width: w,
      selected: selected,
      role: c.character,
      fallbackTitle: c.item.title,
      detail: _creditDetail(c),
      child: DiscoverCard(
        item: c.item,
        width: w,
        tag: c.item.tagWithLocalOverride(requested),
        selected: selected,
        onTap: () {
          setState(() {
            _stop = _Stop.more;
            _moreIndex = i;
          });
          _activate(_Stop.more);
        },
      ),
    );
  }

  String? _photoUrl(PersonPageData? data) {
    final px = (_kPortrait * effectivePixelRatio(context)).round();
    final jfId = data?.jellyfinPersonId;
    final tag = data?.jellyfinImageTag;
    if (jfId != null && tag != null) {
      return ref
          .read(jellyfinServiceProvider)
          .imageUrl(jfId, type: 'Primary', tag: tag, maxWidth: px);
    }
    final path = data?.tmdbProfilePath;
    if (path != null) return 'https://image.tmdb.org/t/p/h632$path';
    return widget.photoUrl;
  }

  /// Who they are: portrait and name, a card of facts, and the biography in a
  /// card of its own whose "Read more" is the column's one focus stop.
  Widget _buildLeft(PersonPageData? data) {
    final name = data?.name ?? widget.person.name;
    final dept = data?.department;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _Portrait(
              url: _photoUrl(data),
              diameter: _kPortrait,
              decodePx: (_kPortrait * effectivePixelRatio(context)).round(),
            ),
            const SizedBox(width: 26),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 44,
                      height: 1.06,
                      fontWeight: FontWeight.w800,
                      shadows: kCopyShadow,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _role(dept),
                    style: const TextStyle(
                      color: VixeoColors.textSecondary,
                      fontSize: 20,
                      fontWeight: FontWeight.w500,
                      shadows: kCopyShadow,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 30),
        // Read more opens the bio card out over the facts' place, so the
        // whole column below the name becomes the biography.
        AnimatedSize(
          duration: VixeoMotion.base,
          curve: VixeoMotion.standard,
          alignment: Alignment.topCenter,
          child: data == null || _bioOpen
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.only(bottom: 20),
                  child: _FactsCard(rows: _factRows(data)),
                ),
        ),
        if (data?.biography != null)
          _bioOpen
              ? Expanded(child: _bio(data!))
              : SizedBox(height: 330, child: _bio(data!)),
      ],
    );
  }

  Widget _bio(PersonPageData data) => _BioCard(
    text: data.biography!,
    expanded: _bioOpen,
    controller: _bioScroll,
    focused: _stop == _Stop.bio,
    onTap: () {
      setState(() => _stop = _Stop.bio);
      _activate(_Stop.bio);
    },
  );

  List<(IconData, String, String)> _factRows(PersonPageData d) {
    final born = d.birthday;
    final died = d.deathday;
    final credits = [
      if (d.movieCount > 0) _plural(d.movieCount, 'film'),
      if (d.seriesCount > 0) _plural(d.seriesCount, 'series', 'series'),
      if (d.upcomingCount > 0) '${d.upcomingCount} upcoming',
    ].join('  ·  ');
    return [
      if (born != null)
        (
          Icons.cake_outlined,
          'Born',
          died == null
              ? '${_date(born)}  (${_age(born, DateTime.now())})'
              : _date(born),
        ),
      if (died != null)
        (
          Icons.local_florist_outlined,
          'Died',
          born == null
              ? _date(died)
              : '${_date(died)}  (aged ${_age(born, died)})',
        ),
      if (d.birthplace != null) (Icons.place_outlined, 'From', d.birthplace!),
      if (credits.isNotEmpty) (Icons.movie_outlined, 'Credits', credits),
      if (d.firstYear != null)
        (Icons.history_rounded, 'Active', 'Since ${d.firstYear}'),
      (
        Icons.video_library_outlined,
        'Library',
        d.library.isEmpty
            ? 'Nothing yet'
            : '${_plural(d.library.length, 'title')}  ·  ${d.watchedCount} watched',
      ),
    ];
  }
}

// ----------------------------------------------------------- formatting --

const List<String> _kMonths = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

DateTime _libDate(PersonLibraryCredit c) =>
    c.item.premiereDate ??
    (c.item.productionYear != null
        ? DateTime(c.item.productionYear!)
        : DateTime(1900));

/// A rating pulled toward the middle when few people have voted, so a 9.0
/// from twelve votes doesn't outrank a 7.8 from twenty thousand.
double _score(double? average, int votes) {
  if (average == null || average <= 0) return 0;
  const prior = 6.5, weight = 150.0;
  return (average * votes + prior * weight) / (votes + weight);
}

double _libScore(PersonLibraryCredit c) {
  if (c.voteAverage != null && c.voteCount > 0) {
    return _score(c.voteAverage, c.voteCount);
  }
  // Not matched on Seerr: the server's own community rating, unweighted.
  return (c.item.communityRating ?? 0).toDouble() * 0.9;
}

String _date(DateTime d) => '${_kMonths[d.month - 1]} ${d.day}, ${d.year}';

int _age(DateTime from, DateTime to) {
  var years = to.year - from.year;
  if (to.month < from.month || (to.month == from.month && to.day < from.day)) {
    years--;
  }
  return years;
}

String _plural(int n, String one, [String? many]) =>
    '$n ${n == 1 ? one : (many ?? '${one}s')}';

/// "Acting" → "Actor"; TMDB names the department, the page names the job.
String _role(String? dept) => switch (dept) {
  null || 'Acting' => 'Actor',
  'Directing' => 'Director',
  'Writing' => 'Writer',
  'Production' => 'Producer',
  'Sound' => 'Composer',
  'Camera' => 'Cinematographer',
  'Editing' => 'Editor',
  final other => other,
};

String _episodes(int? n) => n == null || n == 0 ? '' : _plural(n, 'ep');

String _libraryDetail(PersonLibraryCredit c) {
  final item = c.item;
  final isSeries = item.type == BaseItemKind.series;
  final year = item.productionYear;
  return [
    if (year != null) '$year',
    if (isSeries) ...[
      'Series',
      if (_episodes(c.episodeCount).isNotEmpty) _episodes(c.episodeCount),
    ] else
      'Film',
    if (item.userData?.played == true) 'Watched',
    ?_stars(c.voteAverage ?? item.communityRating?.toDouble()),
  ].join(' · ');
}

String _creditDetail(SeerrPersonCredit c) {
  final year = c.item.year;
  final isSeries = c.item.mediaType == 'tv';
  final upcoming = c.item.releaseDate?.isAfter(DateTime.now()) ?? false;
  return [
    if (year != null) upcoming ? 'Coming $year' : '$year',
    if (isSeries) ...[
      'Series',
      if (_episodes(c.episodeCount).isNotEmpty) _episodes(c.episodeCount),
    ] else
      'Film',
    if (!upcoming) ?_stars(c.item.voteAverage),
  ].join(' · ');
}

String? _stars(double? v) =>
    v == null || v <= 0 ? null : '★ ${v.toStringAsFixed(1)}';

/// How many posters fit across the grid, and how wide each one is. Columns
/// are picked for a poster near 180 wide, then the width is stretched so the
/// row fills the space exactly.
class _Grid {
  const _Grid({required this.columns, required this.cardWidth});

  factory _Grid.fit(double width) {
    const target = 180.0;
    final cols = ((width + _kCardGap) / (target + _kCardGap)).floor().clamp(
      4,
      10,
    );
    final w = (width - _kCardGap * (cols - 1)) / cols;
    return _Grid(columns: cols, cardWidth: w);
  }

  final int columns;
  final double cardWidth;

  /// One grid row: the poster, its focus lift, two caption lines, the gap.
  double get rowExtent => cardWidth * 1.5 * 1.06 + 64 + _kRowGap;

  int rows(int count) => (count + columns - 1) ~/ columns;
}

// -------------------------------------------------------------- widgets --

/// The headshot in a circle. Painted as a circular [DecoratedBox] image rather
/// than through a ClipOval, so it costs a path-clipped draw and no layer.
class _Portrait extends StatelessWidget {
  const _Portrait({
    required this.url,
    required this.diameter,
    required this.decodePx,
  });

  final String? url;
  final double diameter;
  final int decodePx;

  @override
  Widget build(BuildContext context) {
    final url = this.url;
    return Container(
      width: diameter,
      height: diameter,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: const Color(0xFF1A1A1A),
        border: Border.all(color: const Color(0x26FFFFFF), width: 1.5),
        boxShadow: const [
          BoxShadow(
            color: Color(0x99000000),
            blurRadius: 36,
            offset: Offset(0, 12),
          ),
        ],
        image: url == null
            ? null
            : DecorationImage(
                image: ResizeImage(
                  CachedNetworkImageProvider(url),
                  width: decodePx,
                  policy: ResizeImagePolicy.fit,
                ),
                fit: BoxFit.cover,
                alignment: const Alignment(0, -0.35),
                filterQuality: FilterQuality.medium,
              ),
      ),
      child: url == null
          ? const Icon(
              Icons.person_rounded,
              size: 96,
              color: VixeoColors.textMuted,
            )
          : null,
    );
  }
}

/// A poster with what this person did on it underneath: "as Luca Paguro" and
/// the year and kind. The caption is the page's one piece of information the
/// poster itself can't carry. Captions of cards the cursor isn't on step back,
/// so the row reads as a strip of posters with one of them speaking.
class _Captioned extends StatelessWidget {
  const _Captioned({
    required this.width,
    required this.selected,
    required this.child,
    required this.detail,
    this.role,
    this.fallbackTitle,
  });

  final double width;
  final bool selected;
  final Widget child;
  final String? role;
  final String? fallbackTitle;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final role = this.role;
    final headline = role != null ? 'As $role' : (fallbackTitle ?? '');
    return SizedBox(
      width: width,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          child,
          const SizedBox(height: 14),
          // Dimmed by colour, not by an Opacity: two dozen of these are on
          // screen and each Opacity below 1 is its own saveLayer.
          Text(
            headline,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: selected ? Colors.white : const Color(0x99FFFFFF),
              fontSize: 17,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            detail,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: selected
                  ? VixeoColors.textSecondary
                  : const Color(0x80B3B3B3),
              fontSize: 15,
            ),
          ),
        ],
      ),
    );
  }
}

/// Clips only the top edge: grid rows vanish under the pinned chips, while a
/// focused card's lift may still spill over the column's sides.
class _TopEdgeClip extends CustomClipper<Rect> {
  const _TopEdgeClip();

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(-200, 0, size.width + 200, size.height + 200);

  @override
  bool shouldReclip(_TopEdgeClip oldClipper) => false;
}

/// Label → value lines in a quiet card, each with a glyph.
class _FactsCard extends StatelessWidget {
  const _FactsCard({required this.rows});

  final List<(IconData, String, String)> rows;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 18),
      decoration: BoxDecoration(
        color: const Color(0xB3101010),
        borderRadius: BorderRadius.circular(VixeoSpace.buttonRadius),
      ),
      child: Column(
        children: [
          for (final (icon, label, value) in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, size: 22, color: VixeoColors.textSecondary),
                  const SizedBox(width: 14),
                  SizedBox(
                    width: 92,
                    child: Text(
                      label,
                      style: const TextStyle(
                        color: VixeoColors.textSecondary,
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      value,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: VixeoColors.textPrimary,
                        fontSize: 18,
                        height: 1.3,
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

/// The biography, filling whatever height the column has left, with "Read
/// more" at the foot — the white selector when the cursor is on it, and the
/// full text in the drawer on Select.
class _BioCard extends StatelessWidget {
  const _BioCard({
    required this.text,
    required this.focused,
    required this.onTap,
    required this.expanded,
    required this.controller,
  });

  final String text;

  /// Opened out: the full text, scrolled with Up/Down, and "Show less".
  final bool expanded;
  final ScrollController controller;
  final bool focused;
  final VoidCallback onTap;

  static const double _fontSize = 19;
  static const double _lineHeight = 1.5;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
      decoration: BoxDecoration(
        color: const Color(0xB3101010),
        borderRadius: BorderRadius.circular(VixeoSpace.buttonRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Biography',
            style: TextStyle(
              color: Colors.white,
              fontSize: 24,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: expanded
                ? SingleChildScrollView(
                    controller: controller,
                    physics: const NeverScrollableScrollPhysics(),
                    child: Text(
                      text,
                      style: const TextStyle(
                        color: VixeoColors.textPrimary,
                        fontSize: _fontSize,
                        height: _lineHeight,
                      ),
                    ),
                  )
                : LayoutBuilder(
                    builder: (context, box) {
                      final lines = (box.maxHeight / (_fontSize * _lineHeight))
                          .floor()
                          .clamp(1, 40);
                      return Text(
                        text,
                        maxLines: lines,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: VixeoColors.textPrimary,
                          fontSize: _fontSize,
                          height: _lineHeight,
                        ),
                      );
                    },
                  ),
          ),
          const SizedBox(height: 14),
          GestureDetector(
            onTap: onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              decoration: BoxDecoration(
                color: focused ? VixeoColors.focusFill : VixeoSpace.glassFill,
                borderRadius: BorderRadius.circular(
                  VixeoSpace.buttonRadius - 2,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    expanded ? 'Show less' : 'Read more',
                    style: TextStyle(
                      color: focused ? VixeoColors.onFocus : Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 22,
                    color: focused ? VixeoColors.onFocus : Colors.white,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The wall behind the page: a slow slideshow of backdrops from their
/// best-known work, filling the screen behind the header and dissolving into
/// the canvas toward the copy and the grids. A small credit in the corner names
/// the title on screen, with a tick per slide.
///
/// Between fades nothing moves — no pan or zoom — so the whole thing is one
/// cached layer the GPU doesn't redraw; only the one-second crossfade costs
/// frames. The slide on screen and the one after it are pinned in the image
/// cache, the screensaver's trick, so a slide never visibly loads on arrival.
class _BackdropShow extends StatefulWidget {
  const _BackdropShow({
    super.key,
    required this.slides,
    required this.size,
    this.focused = false,
  });

  final List<PersonBackdrop> slides;

  /// The credit has the cursor: it lights up and the rotation holds still,
  /// so the title you're about to open doesn't change under you.
  final bool focused;
  final Size size;

  @override
  State<_BackdropShow> createState() => _BackdropShowState();
}

class _BackdropShowState extends State<_BackdropShow> {
  static const Duration _hold = Duration(seconds: 9);
  static const int _decodeWidth = 1280;

  Timer? _timer;
  int _index = 0;

  /// This visit's rotation: their best-known title first, then a random
  /// handful — mostly titles not in the library, so the page shows off what
  /// could be requested, with a couple you own mixed in. Shuffled per visit.
  List<PersonBackdrop> _slides = const [];

  /// The slide on screen, for Select on the credit.
  PersonBackdrop? get current =>
      _slides.isEmpty ? null : _slides[_index % _slides.length];

  static List<PersonBackdrop> _pick(List<PersonBackdrop> pool) {
    if (pool.length <= 1) return pool;
    final rnd = math.Random();
    final rest = pool.skip(1);
    final notOwned = [
      for (final b in rest)
        if (!b.owned) b,
    ]..shuffle(rnd);
    final owned = [
      for (final b in rest)
        if (b.owned) b,
    ]..shuffle(rnd);
    final mix = [
      ...notOwned.take(owned.isEmpty ? 7 : 5),
      ...owned.take(notOwned.length >= 5 ? 2 : 7 - notOwned.length),
    ]..shuffle(rnd);
    return [pool.first, ...mix];
  }

  final Map<String, ({ImageStream stream, ImageStreamListener listener})>
  _pinned = {};

  static ImageProvider _provider(String url) => ResizeImage(
    CachedNetworkImageProvider(url),
    width: _decodeWidth,
    policy: ResizeImagePolicy.fit,
  );

  @override
  void initState() {
    super.initState();
    _reset();
  }

  @override
  void didUpdateWidget(_BackdropShow old) {
    super.didUpdateWidget(old);
    // The pool arrives with the page data, after the first frame.
    if (!identical(old.slides, widget.slides)) _reset();
  }

  void _reset() {
    _timer?.cancel();
    _slides = _pick(widget.slides);
    _index = 0;
    _pinAround();
    if (_slides.length > 1) {
      _timer = Timer.periodic(_hold, (_) {
        if (!mounted || widget.focused) return;
        setState(() => _index = (_index + 1) % _slides.length);
        _pinAround();
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final p in _pinned.values) {
      p.stream.removeListener(p.listener);
    }
    super.dispose();
  }

  /// Hold the current slide and the next one decoded; let the rest go.
  void _pinAround() {
    final slides = _slides;
    if (slides.isEmpty) return;
    final keep = {slides[_index].url, slides[(_index + 1) % slides.length].url};
    for (final url in _pinned.keys.toList()) {
      if (keep.contains(url)) continue;
      final p = _pinned.remove(url)!;
      p.stream.removeListener(p.listener);
    }
    for (final url in keep) {
      if (_pinned.containsKey(url)) continue;
      final stream = _provider(url).resolve(ImageConfiguration.empty);
      final listener = ImageStreamListener((_, _) {}, onError: (_, _) {});
      stream.addListener(listener);
      _pinned[url] = (stream: stream, listener: listener);
    }
  }

  Widget _switcher(Widget child) => AnimatedSwitcher(
    duration: const Duration(milliseconds: 1200),
    switchInCurve: Curves.easeInOut,
    switchOutCurve: Curves.easeInOut,
    layoutBuilder: (current, previous) =>
        Stack(fit: StackFit.expand, children: [...previous, ?current]),
    child: child,
  );

  Widget _slideImage(
    PersonBackdrop slide,
    ImageProvider image,
    FilterQuality quality,
  ) => Image(
    key: ValueKey('${slide.url}#${quality.index}'),
    image: image,
    fit: BoxFit.cover,
    alignment: const Alignment(0.3, -0.4),
    filterQuality: quality,
    gaplessPlayback: true,
    // A slide whose decode wasn't ready fades up rather than popping in.
    frameBuilder: (context, child, frame, sync) {
      if (sync) return child;
      return AnimatedOpacity(
        opacity: frame == null ? 0 : 1,
        duration: VixeoMotion.slow,
        child: child,
      );
    },
    errorBuilder: (_, _, _) => const SizedBox.shrink(),
  );

  @override
  Widget build(BuildContext context) {
    final slides = _slides;
    if (slides.isEmpty) return const SizedBox.shrink();
    final slide = slides[_index % slides.length];
    final w = widget.size.width;
    return Stack(
      children: [
        // The banner: the slide itself across the top right, faded out by
        // transparency with long eased ramps rather than by painting black
        // over it, which read as an abrupt edge. The
        // fades are long and eased; two masks, one per direction. They cost
        // a layer each only while the slide is changing — between fades the
        // whole thing is a cached picture.
        Positioned(
          top: 0,
          left: w * 0.18,
          right: 0,
          height: _kBand,
          child: RepaintBoundary(
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (r) => const LinearGradient(
                colors: [
                  Color(0x00FFFFFF),
                  Color(0x14FFFFFF),
                  Color(0x52FFFFFF),
                  Color(0xA6FFFFFF),
                  Color(0xE6FFFFFF),
                  Color(0xFFFFFFFF),
                ],
                stops: [0.0, 0.12, 0.26, 0.4, 0.54, 0.66],
              ).createShader(r),
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (r) => const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0xFFFFFFFF),
                    Color(0xFFFFFFFF),
                    Color(0xB3FFFFFF),
                    Color(0x4DFFFFFF),
                    Color(0x00FFFFFF),
                  ],
                  stops: [0.0, 0.42, 0.64, 0.84, 1.0],
                ).createShader(r),
                child: _switcher(
                  _slideImage(
                    slide,
                    _provider(slide.url),
                    FilterQuality.medium,
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          right: 64,
          top: _kChipsTop - 92,
          child: _SlideCredit(
            focused: widget.focused,
            slide: slide,
            index: _index,
            count: slides.length,
          ),
        ),
      ],
    );
  }
}

/// "Creed · 2015" with a tick per slide, the current one lit.
class _SlideCredit extends StatelessWidget {
  const _SlideCredit({
    required this.slide,
    required this.index,
    required this.count,
    this.focused = false,
  });

  final bool focused;

  final PersonBackdrop slide;
  final int index;
  final int count;

  @override
  Widget build(BuildContext context) {
    final label = [
      slide.title,
      if (slide.year != null) '${slide.year}',
    ].join('  ·  ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        // Resting, a quiet credit; focused, the white selector with an arrow,
        // since Select now opens the title.
        AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: focused ? VixeoColors.focusFill : const Color(0x00000000),
            borderRadius: BorderRadius.circular(VixeoSpace.buttonRadius - 2),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedSwitcher(
                duration: VixeoMotion.slow,
                child: Text(
                  label,
                  key: ValueKey(label),
                  maxLines: 1,
                  style: TextStyle(
                    color: focused
                        ? VixeoColors.onFocus
                        : VixeoColors.textSecondary,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.4,
                    shadows: focused ? null : kCopyShadow,
                  ),
                ),
              ),
              if (focused) ...[
                const SizedBox(width: 6),
                const Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: VixeoColors.onFocus,
                ),
              ],
            ],
          ),
        ),
        if (count > 1) ...[
          const SizedBox(height: 8),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < count; i++)
                AnimatedContainer(
                  duration: VixeoMotion.slow,
                  margin: const EdgeInsets.only(left: 6),
                  width: i == index ? 22 : 8,
                  height: 3,
                  decoration: BoxDecoration(
                    color: i == index
                        ? const Color(0xFFF5F5F7)
                        : const Color(0x4DFFFFFF),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}
