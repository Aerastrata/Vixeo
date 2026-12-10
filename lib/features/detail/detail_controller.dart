import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../../services/loved_items_store.dart';
import '../../services/taste_profile.dart';
import '../auth/auth_controller.dart';

/// Full metadata for a single library item, fetched on demand for the detail
/// screen (media streams, people, genres aren't included in the home rows).
final itemDetailProvider = FutureProvider.autoDispose
    .family<BaseItemDto, String>((ref, itemId) async {
      final service = ref.watch(jellyfinServiceProvider);
      return service.getItem(itemId);
    });

/// A series' seasons, in broadcast order.
final seasonsProvider = FutureProvider.autoDispose
    .family<List<BaseItemDto>, String>((ref, seriesId) async {
      final service = ref.watch(jellyfinServiceProvider);
      return service.getSeasons(seriesId);
    });

/// Episodes of one season of a series.
final episodesProvider = FutureProvider.autoDispose
    .family<List<BaseItemDto>, ({String seriesId, String seasonId})>((
      ref,
      args,
    ) async {
      final service = ref.watch(jellyfinServiceProvider);
      return service.getEpisodes(args.seriesId, seasonId: args.seasonId);
    });

/// The episode a series' detail page leads with. There is no separate "season"
/// and "episode" page: this is the one page, and how much of the show has been
/// watched decides which it describes. Null until the user has started the
/// series, when the page describes the show itself; from the first press of
/// Play it tracks Next Up, so re-opening the series lands on where they are.
final featuredEpisodeProvider = FutureProvider.autoDispose
    .family<BaseItemDto?, String>((ref, seriesId) async {
      final service = ref.watch(jellyfinServiceProvider);
      return service.nextUpEpisode(seriesId);
    });

/// Jellyfin's "similar to this" recommendations, for the More Like This tab.
final similarProvider = FutureProvider.autoDispose
    .family<List<BaseItemDto>, String>((ref, itemId) async {
      final service = ref.watch(jellyfinServiceProvider);
      return service.getSimilar(itemId);
    });

/// A movie's collection (box set) and its other entries — null if the movie
/// isn't part of one, or the collection only contains this single title.
class CollectionData {
  const CollectionData({required this.title, required this.items});
  final String title;
  final List<BaseItemDto> items;
}

/// Every collection in the library, resolved to a `movieId -> collection` map.
///
/// Built once and kept: the API has no "which collections contain this item"
/// call (see [JellyfinService.getBoxSets]), so the answer has to come from
/// reading all of them. Doing that per detail page would be a dozen requests
/// every time a poster is opened; doing it once makes every later lookup free.
///
/// Deliberately *not* autoDispose — the map outlives any one detail page, and
/// rebuilding it on every visit is the cost this provider exists to avoid.
final collectionIndexProvider = FutureProvider<Map<String, CollectionData>>((
  ref,
) async {
  final service = ref.watch(jellyfinServiceProvider);
  final boxSets = await service.getBoxSets();
  if (boxSets.isEmpty) return const {};

  // Children are fetched together rather than in sequence: eleven serial
  // round trips is a visible wait, eleven parallel ones is one round trip.
  final resolved = await Future.wait([
    for (final box in boxSets)
      if (box.id != null)
        service
            .getCollectionItems(box.id!)
            .then((items) => (box: box, items: items)),
  ]);

  final index = <String, CollectionData>{};
  for (final entry in resolved) {
    // A collection holding one title tells the viewer nothing they can't
    // see — it is the page they are already on.
    if (entry.items.length <= 1) continue;
    final data = CollectionData(
      title: entry.box.name ?? 'Collection',
      items: entry.items,
    );
    for (final item in entry.items) {
      final id = item.id;
      // First collection wins. A title in two collections is rare and
      // there is one tab to show it in; picking deterministically beats
      // whichever request happened to land last.
      if (id != null) index.putIfAbsent(id, () => data);
    }
  }
  return index;
});

/// The collection [movieId] belongs to, or null if it isn't in one.
final movieCollectionProvider = FutureProvider.autoDispose
    .family<CollectionData?, String>((ref, movieId) async {
      final index = await ref.watch(collectionIndexProvider.future);
      return index[movieId];
    });

/// The account's [TasteProfile], behind the personalized "% Match" badge.
/// Built from a handful of items-list requests (ratings + watch history)
/// rather than per poster, so — like [collectionIndexProvider] — it is built
/// once and kept rather than autoDispose. Watches [lovedItemsProvider] so a
/// fresh Loved rating (which has no server-side signal of its own) still
/// rebuilds the profile; a plain like/dislike/watch instead needs an explicit
/// invalidate from whoever changed it (see [DetailScreen]'s rating/watched
/// actions).
final tasteProfileProvider = FutureProvider<TasteProfile>((ref) async {
  final jellyfin = ref.watch(jellyfinServiceProvider);
  final lovedIds = ref.watch(lovedItemsProvider);
  if (!jellyfin.isAuthenticated) return TasteProfile.empty;
  return TasteProfileService.build(jellyfin, lovedIds);
});
