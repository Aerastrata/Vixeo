import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../../services/seerr_service.dart';
import '../auth/auth_controller.dart';

/// Which browse hub a tile belongs to — decides how opening it queries the
/// library (genre id, studio id, or collection parent id).
enum HubKind { genre, collection, studio }

/// A single browse tile on the Categories tab. [imageUrl] is the art shown in
/// the square (a representative poster for genres, the collection's own poster);
/// [logoUrl] is the TMDB studio logo shown instead of art for studios.
class HubTile {
  const HubTile({
    required this.id,
    required this.name,
    required this.kind,
    this.imageUrl,
    this.logoUrl,
    this.ids = const [],
  });

  final String id;

  /// Every library id this tile stands for. Only studios use it: one studio
  /// tile gathers all the names a studio is tagged under ("Walt Disney
  /// Pictures", "Walt Disney Animation Studios", …), and opening it has to
  /// query all of them. Empty means just [id].
  final List<String> ids;

  /// [ids], or [id] alone when there is no group.
  List<String> get allIds => ids.isEmpty ? [id] : ids;
  final String name;
  final HubKind kind;
  final String? imageUrl;
  final String? logoUrl;
}

/// The three browse hubs shown on the Categories tab.
class CategoriesData {
  const CategoriesData({
    required this.genres,
    required this.collections,
    required this.studios,
  });

  final List<HubTile> genres;
  final List<HubTile> collections;
  final List<HubTile> studios;

  bool get isEmpty => genres.isEmpty && collections.isEmpty && studios.isEmpty;
}

/// Which curated studio (from Discover's Studios row) a library studio name
/// belongs to, or null if none.
///
/// Metadata tags a title with whichever company TMDB lists, and studios are
/// split many ways there: Frozen is "Walt Disney Animation Studios", Alien is
/// "20th Century Fox", Spider-Verse is "Sony Pictures Animation". Matching on
/// the exact name left the Disney tile with one film and hid the rest. These
/// prefixes gather each studio's variants. Streaming services ("Disney+",
/// "Paramount+") are platforms, not studios, so they are left out.
String? _curatedStudioFor(String name) {
  final n = name.toLowerCase().trim();
  if (n.endsWith('+')) return null;
  bool starts(String p) => n.startsWith(p);
  if (n.contains('pixar')) return 'Pixar';
  if (starts('walt disney') || starts('disney')) return 'Walt Disney Pictures';
  if (starts('20th century') || starts('20th television')) {
    return '20th Century Studios';
  }
  if (starts('marvel')) return 'Marvel Studios';
  if (starts('warner')) return 'Warner Bros. Pictures';
  if (starts('universal')) return 'Universal Pictures';
  if (starts('columbia')) return 'Columbia Pictures';
  if (starts('sony pictures')) return 'Sony Pictures';
  if (starts('paramount')) return 'Paramount Pictures';
  return null;
}

final categoriesDataProvider = FutureProvider.autoDispose<CategoriesData>((
  ref,
) async {
  final service = ref.watch(jellyfinServiceProvider);
  final client = service.client;
  final userId = service.userId!;

  String? posterUrl(BaseItemDto item, {int width = 480}) {
    final id = item.id;
    final tag = item.imageTags?['Primary'];
    if (id == null || tag == null) return null;
    return service.imageUrl(id, type: 'Primary', tag: tag, maxWidth: width);
  }

  // A single representative backdrop for a genre: a random well-arted title in
  // it, using its landscape backdrop so the tile reads as background art rather
  // than a poster. Avoids Jellyfin's auto-generated montage.
  Future<String?> genreBackdrop(String genreId) async {
    final items =
        (await client.getItemsApi().getItems(
          userId: userId,
          recursive: true,
          genreIds: [genreId],
          includeItemTypes: [BaseItemKind.movie, BaseItemKind.series],
          sortBy: [ItemSortBy.random],
          limit: 1,
          imageTypes: [ImageType.backdrop],
        )).data?.items ??
        const <BaseItemDto>[];
    if (items.isEmpty) return null;
    final item = items.first;
    final id = item.id;
    final tags = item.backdropImageTags;
    if (id == null || tags == null || tags.isEmpty) return null;
    return service.imageUrl(
      id,
      type: 'Backdrop',
      tag: tags.first,
      maxWidth: 780,
    );
  }

  Future<List<HubTile>> genres() async {
    final raw =
        (await client.getGenresApi().getGenres(
          userId: userId,
          includeItemTypes: [BaseItemKind.movie, BaseItemKind.series],
          sortBy: [ItemSortBy.sortName],
          limit: 100,
        )).data?.items?.toList() ??
        const <BaseItemDto>[];
    final withId = raw
        .where((g) => g.id != null && (g.name?.isNotEmpty ?? false))
        .toList();
    // Resolve one representative backdrop per genre in parallel.
    final posters = await Future.wait(withId.map((g) => genreBackdrop(g.id!)));
    return [
      for (var i = 0; i < withId.length; i++)
        HubTile(
          id: withId[i].id!,
          name: withId[i].name!,
          kind: HubKind.genre,
          imageUrl: posters[i],
        ),
    ];
  }

  Future<List<HubTile>> studios() async {
    // No limit: the library tags hundreds of studios (454 here), and the old
    // `limit: 100` stopped partway through the alphabet, so Paramount, Pixar,
    // Universal, Walt Disney and Warner never came back at all.
    final raw =
        (await client.getStudiosApi().getStudios(
          userId: userId,
          includeItemTypes: [BaseItemKind.movie, BaseItemKind.series],
        )).data?.items?.toList() ??
        const <BaseItemDto>[];
    // Gather every library studio under the curated one it belongs to, so one
    // tile per studio queries all of its variants.
    final idsByStudio = <String, List<String>>{};
    for (final s in raw) {
      final id = s.id;
      final name = s.name;
      if (id == null || name == null || name.isEmpty) continue;
      final key = _curatedStudioFor(name);
      if (key != null) (idsByStudio[key] ??= []).add(id);
    }
    // Discover's running order, which is also where the logos come from.
    return [
      for (final c in SeerrService.studios)
        if (idsByStudio[c.name] case final ids?)
          HubTile(
            id: ids.first,
            ids: ids,
            name: c.name,
            kind: HubKind.studio,
            logoUrl: c.logoUrl(),
          ),
    ];
  }

  Future<List<HubTile>> collections() async {
    final raw =
        (await client.getItemsApi().getItems(
          userId: userId,
          recursive: true,
          includeItemTypes: [BaseItemKind.boxSet],
          sortBy: [ItemSortBy.sortName],
          fields: const [ItemFields.primaryImageAspectRatio],
          limit: 100,
        )).data?.items?.toList() ??
        const <BaseItemDto>[];
    return [
      for (final c in raw)
        if (c.id != null && (c.name?.isNotEmpty ?? false))
          HubTile(
            id: c.id!,
            name: c.name!,
            kind: HubKind.collection,
            imageUrl: posterUrl(c),
          ),
    ];
  }

  final results = await Future.wait([genres(), collections(), studios()]);

  return CategoriesData(
    genres: results[0],
    collections: results[1],
    studios: results[2],
  );
});
