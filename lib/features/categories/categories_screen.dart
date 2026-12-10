import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../../core/theme/app_theme.dart';
import '../../core/theme/genre_palette.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/media_row.dart';
import '../../core/widgets/tab_focus_shell.dart';
import '../auth/auth_controller.dart';
import 'categories_controller.dart';
import 'library_browse_screen.dart';

/// The Categories tab: a browse hub of the Jellyfin library grouped into
/// Categories (genres), Collections, and Studios. Each is a horizontal row of
/// square tiles; opening one drills into a paginated poster grid of everything
/// under it. Full keyboard navigation, matching the other library tabs.
class CategoriesScreen extends ConsumerWidget {
  const CategoriesScreen({super.key, this.openNavRail, this.contentFocus});

  /// Requests keyboard focus (and thus opens) the app shell's side nav rail.
  /// Called when the selector is already at the leftmost column of a row and
  /// arrowLeft is pressed again.
  final VoidCallback? openNavRail;

  /// Shell-owned focus node for this tab's content, so arrowing right out of
  /// the nav rail lands focus here. Null falls back to an internal node.
  final FocusNode? contentFocus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(categoriesDataProvider);

    Widget idle(Widget child) => TabFocusShell(
      contentFocus: contentFocus,
      openNavRail: openNavRail,
      child: child,
    );

    return async.when(
      loading: () => idle(const Center(child: VixeoLoader())),
      error: (e, _) => idle(
        _Message(
          icon: Icons.cloud_off_rounded,
          text: 'Could not load categories.\n$e',
        ),
      ),
      data: (data) {
        if (data.isEmpty) {
          return idle(
            const _Message(
              icon: Icons.category_rounded,
              text: 'Nothing to browse yet.',
            ),
          );
        }
        return _CategoriesList(
          data: data,
          openNavRail: openNavRail,
          contentFocus: contentFocus,
        );
      },
    );
  }
}

/// One browse row: its heading and the tiles.
class _Section {
  const _Section({required this.title, required this.items});
  final String title;
  final List<HubTile> items;
}

class _CategoriesList extends ConsumerStatefulWidget {
  const _CategoriesList({
    required this.data,
    this.openNavRail,
    this.contentFocus,
  });

  final CategoriesData data;
  final VoidCallback? openNavRail;
  final FocusNode? contentFocus;

  @override
  ConsumerState<_CategoriesList> createState() => _CategoriesListState();
}

class _CategoriesListState extends ConsumerState<_CategoriesList> {
  final FocusNode _ownFocus = FocusNode(debugLabel: 'CategoriesContent');
  FocusNode get _contentFocus => widget.contentFocus ?? _ownFocus;
  final ScrollController _pageScroll = ScrollController();

  late List<_Section> _sections;
  late List<int> _selected;
  late List<GlobalKey> _rowKeys;
  int _rowIndex = 0;

  @override
  void initState() {
    super.initState();
    _rebuildSections();
  }

  @override
  void didUpdateWidget(covariant _CategoriesList old) {
    super.didUpdateWidget(old);
    if (old.data != widget.data) _rebuildSections();
  }

  void _rebuildSections() {
    final d = widget.data;
    _sections = [
      if (d.genres.isNotEmpty) _Section(title: 'Categories', items: d.genres),
      if (d.collections.isNotEmpty)
        _Section(title: 'Collections', items: d.collections),
      if (d.studios.isNotEmpty) _Section(title: 'Studios', items: d.studios),
    ];
    _selected = List<int>.filled(_sections.length, 0);
    _rowKeys = List<GlobalKey>.generate(_sections.length, (_) => GlobalKey());
    _rowIndex = _rowIndex.clamp(
      0,
      _sections.isEmpty ? 0 : _sections.length - 1,
    );
  }

  @override
  void dispose() {
    _ownFocus.dispose();
    _pageScroll.dispose();
    super.dispose();
  }

  void _ensureRowVisible() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_rowIndex < 0 || _rowIndex >= _rowKeys.length) return;
      final ctx = _rowKeys[_rowIndex].currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
          alignment: 0.18,
        );
      }
    });
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (_sections.isEmpty) return KeyEventResult.ignored;
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.arrowRight) {
      setState(() {
        final len = _sections[_rowIndex].items.length;
        if (len > 0) {
          _selected[_rowIndex] = (_selected[_rowIndex] + 1).clamp(0, len - 1);
        }
      });
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (_selected[_rowIndex] > 0) {
        setState(() => _selected[_rowIndex] -= 1);
      } else {
        widget.openNavRail?.call();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      setState(
        () => _rowIndex = (_rowIndex + 1).clamp(0, _sections.length - 1),
      );
      _ensureRowVisible();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      setState(
        () => _rowIndex = (_rowIndex - 1).clamp(0, _sections.length - 1),
      );
      _ensureRowVisible();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space) {
      final section = _sections[_rowIndex];
      final col = _selected[_rowIndex];
      if (col >= 0 && col < section.items.length) _open(section.items[col]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _open(HubTile tile) {
    final service = ref.read(jellyfinServiceProvider);
    final api = service.client.getItemsApi();

    // Anime is split out of Animation: a title tagged both genres belongs only
    // in Anime, so it's dropped from the Animation grid. Because that filter
    // runs client-side, the caller's (post-filter) item count no longer matches
    // the server's offset — so for this case we keep our own server cursor and
    // keep pulling batches until the requested page is full.
    if (tile.kind == HubKind.genre && tile.name.toLowerCase() == 'animation') {
      var serverOffset = 0;
      var exhausted = false;
      Future<List<BaseItemDto>> fetchAnimation(int start, int limit) async {
        final out = <BaseItemDto>[];
        while (out.length < limit && !exhausted) {
          final res = await api.getItems(
            userId: service.userId,
            recursive: true,
            genreIds: [tile.id],
            includeItemTypes: [BaseItemKind.movie, BaseItemKind.series],
            sortBy: [ItemSortBy.sortName],
            fields: const [
              ItemFields.primaryImageAspectRatio,
              ItemFields.genres,
            ],
            startIndex: serverOffset,
            limit: limit,
          );
          final batch = res.data?.items?.toList() ?? const <BaseItemDto>[];
          serverOffset += batch.length;
          if (batch.length < limit) exhausted = true;
          for (final it in batch) {
            final isAnime =
                it.genres?.any((g) => g.toLowerCase() == 'anime') ?? false;
            if (!isAnime) out.add(it);
          }
        }
        return out;
      }

      Navigator.of(context).push(
        LibraryBrowseScreen.route(title: tile.name, fetchPage: fetchAnimation),
      );
      return;
    }

    Future<List<BaseItemDto>> fetch(int start, int limit) async {
      final res = switch (tile.kind) {
        HubKind.genre => await api.getItems(
          userId: service.userId,
          recursive: true,
          genreIds: [tile.id],
          includeItemTypes: [BaseItemKind.movie, BaseItemKind.series],
          sortBy: [ItemSortBy.sortName],
          fields: const [ItemFields.primaryImageAspectRatio],
          startIndex: start,
          limit: limit,
        ),
        HubKind.studio => await api.getItems(
          userId: service.userId,
          recursive: true,
          studioIds: tile.allIds,
          includeItemTypes: [BaseItemKind.movie, BaseItemKind.series],
          sortBy: [ItemSortBy.sortName],
          fields: const [ItemFields.primaryImageAspectRatio],
          startIndex: start,
          limit: limit,
        ),
        HubKind.collection => await api.getItems(
          userId: service.userId,
          parentId: tile.id,
          // Release order, not alphabetical — a franchise reads as Iron Man
          // 1/2/3, not 1/2/3 by coincidence of title. Matches the Detail
          // page's own Collection tab (see JellyfinService.getCollectionItems).
          sortBy: [ItemSortBy.premiereDate],
          sortOrder: [SortOrder.ascending],
          fields: const [ItemFields.primaryImageAspectRatio],
          startIndex: start,
          limit: limit,
        ),
      };
      return res.data?.items?.toList() ?? const <BaseItemDto>[];
    }

    Navigator.of(
      context,
    ).push(LibraryBrowseScreen.route(title: tile.name, fetchPage: fetch));
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _contentFocus,
      autofocus: true,
      onKeyEvent: _handleKey,
      child: SafeArea(
        child: ListView(
          controller: _pageScroll,
          padding: const EdgeInsets.only(top: 36, bottom: 48),
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(148, 0, 48, 24),
              child: Text(
                'Categories',
                style: TextStyle(
                  color: VixeoColors.textPrimary,
                  fontSize: 38,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            for (var i = 0; i < _sections.length; i++) ...[
              KeyedSubtree(
                key: _rowKeys[i],
                child: _HubRow(
                  title: _sections[i].title,
                  items: _sections[i].items,
                  selectedIndex: _selected[i],
                  active: _rowIndex == i,
                  poster: _sections[i].items.first.kind == HubKind.collection,
                  onOpen: _open,
                ),
              ),
              if (i != _sections.length - 1) const SizedBox(height: 36),
            ],
          ],
        ),
      ),
    );
  }
}

/// A horizontal carousel of hub tiles that pins its selection into view.
class _HubRow extends StatefulWidget {
  const _HubRow({
    required this.title,
    required this.items,
    required this.selectedIndex,
    required this.active,
    required this.onOpen,
    this.poster = false,
  });

  final String title;
  final List<HubTile> items;
  final int selectedIndex;
  final bool active;
  final ValueChanged<HubTile> onOpen;

  /// Portrait 2:3 poster cards at the same size as the library rows, instead of
  /// the landscape name-over-art card. Collections have a real poster of their
  /// own, so showing it whole reads as part of the library rather than as a
  /// browse chip with the art cropped to a letterbox behind a title wash.
  final bool poster;

  @override
  State<_HubRow> createState() => _HubRowState();
}

class _HubRowState extends State<_HubRow> {
  final ScrollController _controller = ScrollController();

  @override
  void didUpdateWidget(covariant _HubRow old) {
    super.didUpdateWidget(old);
    if (old.selectedIndex != widget.selectedIndex) _pinSelected();
  }

  void _pinSelected() {
    if (!_controller.hasClients) return;
    final screenW = MediaQuery.sizeOf(context).width;
    final step = _cardWidth(screenW) + 16;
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

  // Poster rows borrow the library rows' own card width so a collection lines
  // up with the titles inside it; everything else keeps the landscape tile
  // matching the Discover page's genre/network/studio cards.
  double _cardWidth(double screenW) => widget.poster
      ? MediaRowView.cardWidth(screenW, false)
      : (screenW * 0.16).clamp(220.0, 300.0);
  double _cardHeight(double screenW) =>
      widget.poster ? _cardWidth(screenW) / (2 / 3) : _cardWidth(screenW) * 0.6;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screenW = MediaQuery.sizeOf(context).width;
    final cardW = _cardWidth(screenW);
    final cardH = _cardHeight(screenW);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        RowHeader(widget.title, active: widget.active),
        SizedBox(
          height: cardH * 1.08,
          child: RailEdgeFade(
            dimmed: !widget.active,
            child: ListView.separated(
              controller: _controller,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(left: 148, right: 48),
              clipBehavior: Clip.none,
              itemCount: widget.items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 16),
              itemBuilder: (context, i) => Center(
                child: _HubCard(
                  tile: widget.items[i],
                  width: cardW,
                  height: cardH,
                  poster: widget.poster,
                  selected: widget.active && i == widget.selectedIndex,
                  onTap: () => widget.onOpen(widget.items[i]),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// A square browse tile. Genres/collections show a single representative poster
/// (cover-cropped) with the name over a scrim; studios show their TMDB logo
/// (contain-fit) on a glass card. Both lift with an aurora ring on
/// hover/selection. Art-less tiles fall back to a name-tinted gradient.
class _HubCard extends StatefulWidget {
  const _HubCard({
    required this.tile,
    required this.width,
    required this.height,
    required this.selected,
    required this.onTap,
    this.poster = false,
  });

  final HubTile tile;
  final double width;
  final double height;

  /// Show the tile's art whole in a 2:3 frame, with no wash and no name over
  /// it — the poster already carries the name.
  final bool poster;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_HubCard> createState() => _HubCardState();
}

class _HubCardState extends State<_HubCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final active = _hover || widget.selected;
    final tile = widget.tile;
    final isStudio = tile.kind == HubKind.studio;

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
          child: isStudio
              ? _studio(tile, active)
              : widget.poster
              ? _poster(tile, active)
              : _artwork(tile, active),
        ),
      ),
    );
  }

  /// The tile's own poster at full 2:3, framed like a library card: no wash and
  /// no title overlay, since the poster art already carries the name. Only an
  /// art-less collection falls back to the tinted fill with its name on it.
  Widget _poster(HubTile tile, bool active) {
    final url = tile.imageUrl;
    return AnimatedContainer(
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
        child: url != null
            ? CachedNetworkImage(
                imageUrl: url,
                fit: BoxFit.cover,
                // Decoded at the size it is drawn, not the source resolution —
                // a row of full-height posters is otherwise the largest single
                // block of image memory on the page.
                memCacheWidth: (widget.width * 1.5).round(),
                placeholder: (_, _) => _tint(tile.name),
                errorWidget: (_, _, _) => _fallback(tile.name),
              )
            : _fallback(tile.name),
      ),
    );
  }

  /// Art-less poster: the deterministic tint with the name centred on it, so a
  /// collection without a poster still reads as itself.
  Widget _fallback(String name) => Stack(
    fit: StackFit.expand,
    children: [
      _tint(name),
      Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: _name(name),
        ),
      ),
    ],
  );

  /// A landscape card of the genre/collection's representative art under an
  /// aurora-tinted wash with the name centered, matching the Discover genre
  /// cards. Lifts with an aurora ring on hover/selection.
  Widget _artwork(HubTile tile, bool active) {
    final url = tile.imageUrl;
    // Genres get a Seerr-style per-genre colour wash; collections keep the
    // neutral aurora scrim.
    final isGenre = tile.kind == HubKind.genre;
    final wash = isGenre
        ? _genreWash(tile.name)
        : const LinearGradient(
            begin: Alignment.bottomLeft,
            end: Alignment.topRight,
            colors: [Color(0xCC1B1036), Color(0x66050505)],
          );
    return AnimatedContainer(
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
            // Parallax: the art zooms in behind the fixed rounded frame while
            // the whole card lifts, matching the poster cards' feel.
            AnimatedScale(
              scale: active ? 1.08 : 1.0,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
              child: url != null
                  ? CachedNetworkImage(
                      imageUrl: url,
                      fit: BoxFit.cover,
                      placeholder: (_, _) => _tint(tile.name),
                      errorWidget: (_, _, _) => _tint(tile.name),
                    )
                  : _tint(tile.name),
            ),
            DecoratedBox(decoration: BoxDecoration(gradient: wash)),
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: _name(tile.name),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// A landscape glass card centered on the studio's TMDB logo, falling back to
  /// its name when there's no logo. Mirrors the Discover network/studio cards.
  Widget _studio(HubTile tile, bool active) {
    return AnimatedContainer(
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
      child: tile.logoUrl == null
          ? _name(tile.name)
          : CachedNetworkImage(
              // Already white via TMDB's duotone filter (see
              // DiscoverNetwork.logoUrl), matching Seerr.
              imageUrl: tile.logoUrl!,
              fit: BoxFit.contain,
              placeholder: (_, _) => const SizedBox.shrink(),
              errorWidget: (_, _, _) => _name(tile.name),
            ),
    );
  }

  Widget _name(String name) => Text(
    name,
    textAlign: TextAlign.center,
    maxLines: 2,
    overflow: TextOverflow.ellipsis,
    style: const TextStyle(
      color: Colors.white,
      fontSize: 24,
      fontWeight: FontWeight.w800,
      shadows: [Shadow(color: Color(0xAA000000), blurRadius: 8)],
    ),
  );

  /// The per-genre colour wash overlaid on genre art, diagonally fading so the
  /// backdrop still reads through the lighter corner (mirrors Discover).
  LinearGradient _genreWash(String name) {
    final tint = genreColor(name);
    return LinearGradient(
      begin: Alignment.bottomLeft,
      end: Alignment.topRight,
      colors: [tint.withValues(alpha: 0.88), tint.withValues(alpha: 0.34)],
    );
  }

  /// A deterministic aurora-tinted fill keyed off the name, so art-less tiles
  /// still read as distinct rather than a wall of identical grey.
  Widget _tint(String name) {
    final h = name.hashCode;
    final a = _paletteA[(h & 0x7fffffff) % _paletteA.length];
    final b = _paletteB[((h >> 8) & 0x7fffffff) % _paletteB.length];
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [a, b],
        ),
      ),
    );
  }

  static const _paletteA = [
    Color(0xFF2A2350),
    Color(0xFF1E2A44),
    Color(0xFF332049),
    Color(0xFF1B2E3A),
    Color(0xFF2C2440),
  ];
  static const _paletteB = [
    Color(0xFF161616),
    Color(0xFF10131F),
    Color(0xFF181022),
    Color(0xFF0E1620),
    Color(0xFF12101C),
  ];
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
