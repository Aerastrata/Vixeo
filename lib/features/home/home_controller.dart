import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../auth/auth_controller.dart';

/// A horizontal row of media items shown on the home screen.
class MediaRow {
  const MediaRow({
    required this.title,
    required this.items,
    this.landscape = false,
    this.resumeRow = false,
  });
  final String title;
  final List<BaseItemDto> items;

  /// Continue-watching style rows use landscape (16:9) thumbnails instead of
  /// portrait posters.
  final bool landscape;

  /// Items in a resume row play immediately (resuming from their saved
  /// position) instead of opening a detail page — that's the point of the row.
  final bool resumeRow;
}

class HomeData {
  const HomeData({required this.spotlight, required this.rows});

  /// A handful of items rotated through the top billboard.
  final List<BaseItemDto> spotlight;
  final List<MediaRow> rows;
}

const _detailFields = [
  ItemFields.overview,
  ItemFields.primaryImageAspectRatio,
  ItemFields.mediaStreams,
  ItemFields.genres,
];

/// Which library the home layout is scoped to. [all] is the real Home tab
/// (movies + series together); [movies] and [series] reuse the identical
/// layout for the Movies / TV Shows tabs, querying Jellyfin for just that kind.
enum HomeFilter { all, movies, series }

final homeDataProvider = FutureProvider.autoDispose.family<HomeData, HomeFilter>((
  ref,
  filter,
) async {
  final service = ref.watch(jellyfinServiceProvider);
  final client = service.client;
  final userId = service.userId!;

  final includeMovies = filter != HomeFilter.series;
  final includeSeries = filter != HomeFilter.movies;
  // Kinds used for the genre category rows: both on Home, else the single kind.
  final genreKinds = filter == HomeFilter.all
      ? const [BaseItemKind.movie, BaseItemKind.series]
      : (filter == HomeFilter.movies
            ? const [BaseItemKind.movie]
            : const [BaseItemKind.series]);

  Future<List<BaseItemDto>> latest(BaseItemKind kind) async =>
      (await client.getItemsApi().getItems(
        userId: userId,
        recursive: true,
        includeItemTypes: [kind],
        sortBy: [ItemSortBy.dateCreated],
        sortOrder: [SortOrder.descending],
        fields: _detailFields,
        limit: 20,
      )).data?.items?.toList() ??
      const <BaseItemDto>[];

  final resumeAll =
      (await client.getItemsApi().getResumeItems(
        userId: userId,
        limit: 20,
        fields: _detailFields,
        mediaTypes: [MediaType.video],
      )).data?.items?.toList() ??
      const <BaseItemDto>[];

  // When each series was last actually watched, for queue ordering. Jellyfin
  // dates the *episode* you played, so a Next Up entry whose episode hasn't
  // been started carries no date at all — you have never played that episode.
  // Ordering on the item's own date alone would therefore bury exactly the
  // shows you're partway through beneath every movie. The most recently played
  // episode of each series stands in as the show's place in the queue.
  //
  // Fired now and awaited below so it overlaps the Next Up round trip instead
  // of adding its own latency to the home load.
  final seriesPlayedFuture = client
      .getItemsApi()
      .getItems(
        userId: userId,
        recursive: true,
        includeItemTypes: [BaseItemKind.episode],
        filters: [ItemFilter.isPlayed],
        sortBy: [ItemSortBy.datePlayed],
        sortOrder: [SortOrder.descending],
        enableUserData: true,
        limit: 60,
      )
      .then((r) => r.data?.items?.toList() ?? const <BaseItemDto>[])
      // Non-fatal: without it, an unstarted next episode just falls back to
      // its own (absent) date and sorts last, rather than failing the row.
      .catchError((_) => const <BaseItemDto>[]);

  // Next Up: the next episode to watch for series in progress — including the
  // case where the current episode is finished but the next hasn't started,
  // which getResumeItems doesn't return. Best-effort; never fail the home load.
  List<BaseItemDto> nextUp = const <BaseItemDto>[];
  try {
    nextUp =
        (await client.getTvShowsApi().getNextUp(
          userId: userId,
          limit: 20,
          fields: _detailFields,
          enableUserData: true,
        )).data?.items?.toList() ??
        const <BaseItemDto>[];
  } catch (_) {
    // Older servers or a disabled endpoint — just skip Next Up.
  }

  // Episodes come from Next Up: it already returns the right episode per series
  // (the in-progress one, with its resume position, or the next unstarted one).
  // Resume is only used for in-progress movies, which Next Up doesn't cover.
  final resumeMovies = resumeAll
      .where((i) => i.type == BaseItemKind.movie)
      .toList();

  final seriesLastPlayed = <String, DateTime>{};
  for (final e in await seriesPlayedFuture) {
    final seriesId = e.seriesId;
    final at = e.userData?.lastPlayedDate;
    if (seriesId == null || at == null) continue;
    // Newest first, so the first entry seen for a series is its latest.
    seriesLastPlayed.putIfAbsent(seriesId, () => at);
  }

  /// When this entry was last watched — the item's own play date, or the
  /// series' if the item is an episode you haven't started yet. Takes the later
  /// of the two when both exist, so a part-watched episode still outranks the
  /// older one it follows.
  DateTime watchedAt(BaseItemDto i) {
    final own = i.userData?.lastPlayedDate;
    final seriesId = i.seriesId;
    final series = seriesId == null ? null : seriesLastPlayed[seriesId];
    if (own == null) return series ?? DateTime.fromMillisecondsSinceEpoch(0);
    if (series == null) return own;
    return own.isAfter(series) ? own : series;
  }

  // One queue in watch order, newest first. Concatenating the two lists (which
  // is what this used to do) pinned every movie behind every show no matter how
  // recently it was played, so a film you were halfway through could never
  // reach the front.
  final continueItems = <BaseItemDto>[...nextUp, ...resumeMovies]
    ..sort((a, b) => watchedAt(b).compareTo(watchedAt(a)));

  // Continue Watching narrows to the tab's kind: movies show resumable movies,
  // TV Shows show next-up episodes.
  final resume = switch (filter) {
    HomeFilter.all => continueItems,
    HomeFilter.movies => resumeMovies,
    HomeFilter.series => nextUp,
  };

  // A shuffled mix of movies & series within a single genre, for the category
  // rows below. Random sort keeps each visit fresh rather than always leading
  // with the same few titles. [excludeGenre] drops titles that also carry
  // another genre — used to keep Anime out of the Animation row (a title tagged
  // both belongs only in Anime). We over-fetch when excluding so the row still
  // fills after the drop, then trim back to 20.
  Future<List<BaseItemDto>> byGenre(
    String genre, {
    String? excludeGenre,
  }) async {
    final items =
        (await client.getItemsApi().getItems(
          userId: userId,
          recursive: true,
          includeItemTypes: genreKinds,
          genres: [genre],
          sortBy: [ItemSortBy.random],
          fields: _detailFields,
          limit: excludeGenre == null ? 20 : 40,
        )).data?.items?.toList() ??
        const <BaseItemDto>[];
    if (excludeGenre == null) return items;
    return items
        .where(
          (i) =>
              !(i.genres?.any(
                    (g) => g.toLowerCase() == excludeGenre.toLowerCase(),
                  ) ??
                  false),
        )
        .take(20)
        .toList();
  }

  final latestMovies = includeMovies
      ? await latest(BaseItemKind.movie)
      : const <BaseItemDto>[];
  final latestShows = includeSeries
      ? await latest(BaseItemKind.series)
      : const <BaseItemDto>[];

  // Highest-rated titles for a "Top Picks" row — movies on Home/Movies, series
  // on the TV Shows tab.
  final topRatedKind = filter == HomeFilter.series
      ? BaseItemKind.series
      : BaseItemKind.movie;
  final topRated =
      (await client.getItemsApi().getItems(
        userId: userId,
        recursive: true,
        includeItemTypes: [topRatedKind],
        sortBy: [ItemSortBy.communityRating],
        sortOrder: [SortOrder.descending],
        fields: _detailFields,
        limit: 20,
      )).data?.items?.toList() ??
      const <BaseItemDto>[];

  // Genre category rows. First value is the Jellyfin genre to query (TMDB
  // naming), second is the row title shown to the user. Fetched in parallel;
  // only genres that actually return titles become rows, so empty categories
  // for a given library just drop out.
  const genreCategories = <(String, String)>[
    ('Science Fiction', 'Sci-Fi'),
    ('Drama', 'Drama'),
    ('Comedy', 'Comedy'),
    ('Action', 'Action & Adventure'),
    ('Thriller', 'Thrillers'),
    ('Horror', 'Horror'),
    ('Animation', 'Animation'),
    ('Anime', 'Anime'),
    ('Documentary', 'Documentaries'),
    ('Romance', 'Romance'),
    ('Fantasy', 'Fantasy'),
  ];
  // Animation excludes Anime so anime only ever lands in its own row.
  final genreResults = await Future.wait(
    genreCategories.map(
      (g) => byGenre(g.$1, excludeGenre: g.$1 == 'Animation' ? 'Anime' : null),
    ),
  );

  final rows = <MediaRow>[
    // Poster row up top; Continue Watching sits just beneath it.
    if (topRated.isNotEmpty)
      MediaRow(title: 'Top Picks for You', items: topRated),
    if (resume.isNotEmpty)
      MediaRow(
        title: 'Continue Watching',
        items: resume,
        landscape: true,
        resumeRow: true,
      ),
    if (latestMovies.isNotEmpty)
      MediaRow(title: 'New Movies', items: latestMovies),
    if (latestShows.isNotEmpty)
      MediaRow(title: 'New Series', items: latestShows),
    for (var i = 0; i < genreCategories.length; i++)
      if (genreResults[i].isNotEmpty)
        MediaRow(title: genreCategories[i].$2, items: genreResults[i]),
  ];

  // The billboard rotates through whichever well-arted titles we have. A title
  // can show up in more than one source list (e.g. a top-rated title that's
  // also a recent movie), so dedupe by id to avoid it appearing twice.
  final seenSpotlight = <String>{};
  final spotlight =
      <BaseItemDto>[
            ...topRated.take(3),
            ...latestMovies.take(2),
            ...latestShows.take(2),
          ]
          .where(
            (i) =>
                i.backdropImageTags?.isNotEmpty == true &&
                i.id != null &&
                seenSpotlight.add(i.id!),
          )
          .take(6)
          .toList();

  return HomeData(
    spotlight: spotlight.isNotEmpty
        ? spotlight
        : [if (latestMovies.isNotEmpty) latestMovies.first],
    rows: rows,
  );
});
