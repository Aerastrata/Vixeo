import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/seerr_service.dart';
import 'discover_item.dart';

/// The full Discover feed sourced from Seerr — poster carousels, genre tiles,
/// and network tiles interleaved to mirror Seerr's own Discover layout. Empty
/// when Seerr isn't configured. Each section's fetch is independent so one
/// failing endpoint doesn't blank the others.
final discoverSectionsProvider = FutureProvider.autoDispose<List<DiscoverSection>>((
  ref,
) async {
  // Rebuild when either Seerr source (plugin proxy or direct settings) changes.
  if (!ref.watch(seerrAvailableProvider)) return const [];

  final seerr = ref.read(seerrServiceProvider);

  Future<PosterSection?> posters(
    String title,
    Future<List<DiscoverItem>> Function() fetch, {
    Future<List<DiscoverItem>> Function(int page)? more,
  }) async {
    try {
      final items = await fetch();
      return items.isEmpty
          ? null
          : PosterSection(title: title, items: items, more: more);
    } catch (_) {
      return null;
    }
  }

  Future<GenreSection?> genres(
    String title,
    Future<List<DiscoverGenre>> Function() fetch,
  ) async {
    try {
      final g = await fetch();
      return g.isEmpty ? null : GenreSection(title: title, genres: g);
    } catch (_) {
      return null;
    }
  }

  // The curated studio/network rows, enriched with representative backdrops so
  // the hero can show cover art. On failure, fall back to the art-less consts.
  Future<StudioSection> studioSection() async {
    try {
      return StudioSection(title: 'Studios', studios: await seerr.getStudios());
    } catch (_) {
      return const StudioSection(
        title: 'Studios',
        studios: SeerrService.studios,
      );
    }
  }

  Future<NetworkSection> networkSection() async {
    try {
      return NetworkSection(
        title: 'Networks',
        networks: await seerr.getNetworks(),
      );
    } catch (_) {
      return const NetworkSection(
        title: 'Networks',
        networks: SeerrService.networks,
      );
    }
  }

  // Fetched concurrently, then assembled in a fixed running order so the feed
  // reads the same every load regardless of which request finishes first.
  final trending = posters(
    'Trending',
    seerr.getTrending,
    more: seerr.discoverTrendingPage,
  );
  final requests = posters('Recent Requests', seerr.getRecentRequests);
  final popularMovies = posters(
    'Popular Movies',
    seerr.getPopularMovies,
    more: seerr.discoverMoviesPage,
  );
  final movieGenres = genres('Movie Genres', seerr.getMovieGenres);
  final upcomingMovies = posters(
    'Upcoming Movies',
    seerr.getUpcomingMovies,
    more: seerr.discoverUpcomingMoviesPage,
  );
  final popularTv = posters(
    'Popular Shows',
    seerr.getPopularTv,
    more: seerr.discoverTvPage,
  );
  final tvGenres = genres('Series Genres', seerr.getTvGenres);
  final upcomingTv = posters(
    'Upcoming Shows',
    seerr.getUpcomingTv,
    more: seerr.discoverUpcomingTvPage,
  );
  final studios = studioSection();
  final networks = networkSection();

  final ordered = <DiscoverSection?>[
    await trending,
    await requests,
    await popularMovies,
    await movieGenres,
    await upcomingMovies,
    await studios,
    await popularTv,
    await tvGenres,
    await upcomingTv,
    await networks,
  ];

  return [for (final s in ordered) ?s];
});

/// Seasons of a TV discover title, sourced from Seerr's TMDB details. Empty
/// for movies or when the lookup fails, so the episode browser simply doesn't
/// render.
final seerrTvSeasonsProvider = FutureProvider.autoDispose
    .family<List<SeerrSeason>, int>((ref, tmdbId) {
      return ref.read(seerrServiceProvider).getTvSeasons(tmdbId);
    });

/// Episodes of one season of a TV discover title.
final seerrSeasonEpisodesProvider = FutureProvider.autoDispose
    .family<List<SeerrEpisode>, ({int tmdbId, int seasonNumber})>((ref, args) {
      return ref
          .read(seerrServiceProvider)
          .getSeasonEpisodes(args.tmdbId, args.seasonNumber);
    });

/// The detail page's long-form facts for one discover title.
final discoverDetailsProvider = FutureProvider.autoDispose
    .family<DiscoverDetails?, ({String mediaType, int tmdbId})>((ref, args) {
      return ref
          .read(seerrServiceProvider)
          .getDetails(args.mediaType, args.tmdbId);
    });

/// The detail page's "More Like This" row for one discover title.
final discoverRecommendationsProvider = FutureProvider.autoDispose
    .family<List<DiscoverItem>, ({String mediaType, int tmdbId})>((ref, args) {
      return ref
          .read(seerrServiceProvider)
          .getRecommendations(args.mediaType, args.tmdbId);
    });

/// Tracks titles requested this session so Discover can flip their chip to
/// "Pending"/"Coming Soon" the instant a request succeeds, without waiting on
/// a full refetch of [discoverRowsProvider] (Seerr's own state takes a beat
/// to catch up, and the underlying provider doesn't auto-poll).
class RequestedIdsController extends Notifier<Set<int>> {
  @override
  Set<int> build() => const {};

  void add(int tmdbId) => state = {...state, tmdbId};
}

final requestedTmdbIdsProvider =
    NotifierProvider<RequestedIdsController, Set<int>>(
      RequestedIdsController.new,
    );
