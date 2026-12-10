import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/discover/discover_item.dart';
import '../features/auth/auth_controller.dart';
import '../features/settings/seerr_controller.dart';
import 'vixeo_config_service.dart';

/// Thin client for a Seerr server (its API at /api/v1). Auth is
/// via the `X-Api-Key` header. This is the plumbing layer; the Discover tab
/// builds its rows on top of it.
///
/// When the Vixeo companion plugin advertises `seerrProxy`, calls route through
/// `{jellyfin}/Vixeo/Seerr` with only the Jellyfin token — the server holds the
/// Seerr key and stamps requests with the caller's mapped Seerr user (SSO). The
/// direct `X-Api-Key` path is the fallback for servers without the plugin.
/// Orderings the browse grid offers for a genre, network or studio.
enum DiscoverSort {
  popular('Popular'),
  newest('New'),
  topRated('Top rated');

  const DiscoverSort(this.label);
  final String label;
}

class SeerrService {
  SeerrService(this._ref);

  final Ref _ref;

  Dio _dioFor(String baseUrl, String apiKey) => Dio(
    BaseOptions(
      baseUrl: '$baseUrl/api/v1',
      headers: {'X-Api-Key': apiKey},
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 10),
    ),
  );

  /// A dio that talks to the plugin's Seerr proxy. Paths mirror the direct
  /// client (`/status`, `/request`, …); the server maps `{path}` onto
  /// `{SeerrUrl}/api/v1/{path}` and injects the key.
  Dio? _proxyDio() {
    final jf = _ref.read(jellyfinServiceProvider);
    final base = jf.baseUrl;
    final token = jf.token;
    if (base == null || token == null) return null;
    return Dio(
      BaseOptions(
        baseUrl: '$base/Vixeo/Seerr',
        headers: {'Authorization': 'MediaBrowser Token="$token"'},
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 10),
      ),
    );
  }

  /// Validate a URL + key by hitting the status endpoint. Returns the version.
  Future<String> testConnection({
    required String baseUrl,
    required String apiKey,
  }) async {
    final res = await _dioFor(baseUrl, apiKey).get('/status');
    final data = res.data;
    if (data is Map && data['version'] != null) {
      return data['version'].toString();
    }
    return 'connected';
  }

  /// A configured Dio for Seerr, or null when nothing is available. Prefers the
  /// companion plugin's proxy when it advertises `seerrProxy`; otherwise falls
  /// back to the user's directly-entered URL + key.
  Dio? get client {
    final vixeo = _ref.read(vixeoServerConfigProvider).asData?.value;
    if (vixeo != null && vixeo.seerrProxy) {
      final proxy = _proxyDio();
      if (proxy != null) return proxy;
    }
    final cfg = _ref.read(seerrConfigProvider);
    if (!cfg.isConfigured) return null;
    return _dioFor(cfg.baseUrl, cfg.apiKey);
  }

  /// Whether any Seerr backend is reachable — either the plugin proxy or a
  /// user-configured direct connection. Drives the Discover tab's availability.
  bool get isAvailable => client != null;

  /// Append a `page` query param, preserving any query already on [path].
  String _withPage(String path, int page) =>
      path.contains('?') ? '$path&page=$page' : '$path?page=$page';

  /// Fetch and parse one page of a `/discover/*` endpoint, also returning the
  /// server's `totalPages` so callers can decide how far to keep paging.
  Future<({List<DiscoverItem> items, int totalPages})> _discoverPage(
    Dio dio,
    String path,
    int page,
  ) async {
    final res = await dio.get(_withPage(path, page));
    final data = res.data;
    final results = data is Map ? data['results'] : null;
    final totalPages = data is Map && data['totalPages'] is int
        ? data['totalPages'] as int
        : 1;
    if (results is! List) {
      return (items: const <DiscoverItem>[], totalPages: totalPages);
    }
    return (
      items: [
        for (final r in results)
          if (r is Map) ?DiscoverItem.fromJson(r),
      ],
      totalPages: totalPages,
    );
  }

  /// Fetch and parse a single page of a `/discover/*` endpoint into discover
  /// items, dropping any non-media (e.g. person) rows. Used by the browse grid,
  /// which pages on demand as the user scrolls.
  Future<List<DiscoverItem>> _discover(String path, {int page = 1}) async {
    final dio = client;
    if (dio == null) return const [];
    return (await _discoverPage(dio, path, page)).items;
  }

  /// Fetch the first [pages] pages of a `/discover/*` endpoint concurrently and
  /// concatenate them (deduped), so a home carousel shows far more than the
  /// server's 20-per-page default. Clamped to the endpoint's `totalPages`.
  Future<List<DiscoverItem>> _discoverPages(
    String path, {
    int pages = 5,
  }) async {
    final dio = client;
    if (dio == null) return const [];
    final first = await _discoverPage(dio, path, 1);
    final want = pages.clamp(1, first.totalPages);
    final rest = want <= 1
        ? const <List<DiscoverItem>>[]
        : await Future.wait([
            for (var p = 2; p <= want; p++)
              _discoverPage(dio, path, p).then((r) => r.items),
          ]);
    final seen = <int>{};
    final out = <DiscoverItem>[];
    for (final chunk in [first.items, ...rest]) {
      for (final i in chunk) {
        if (seen.add(i.tmdbId)) out.add(i);
      }
    }
    return out;
  }

  /// Full TMDB details for one title, as a [DiscoverItem]. The `/movie|tv/{id}`
  /// details response doesn't echo a `mediaType`, so it's injected from the
  /// endpoint before parsing. Used to enrich request/media references (which
  /// only carry a tmdbId) into renderable poster tiles.
  Future<DiscoverItem?> getMediaDetails(String mediaType, int tmdbId) async {
    final dio = client;
    if (dio == null) return null;
    final res = await dio.get('/$mediaType/$tmdbId');
    final data = res.data;
    if (data is! Map) return null;
    return DiscoverItem.fromJson({...data, 'mediaType': mediaType});
  }

  /// The long-form facts for one title's detail page — genres, runtime,
  /// certification, makers, cast — from the same `/movie|tv/{id}` response.
  Future<DiscoverDetails?> getDetails(String mediaType, int tmdbId) async {
    final dio = client;
    if (dio == null) return null;
    final res = await dio.get('/$mediaType/$tmdbId');
    final data = res.data;
    if (data is! Map) return null;
    return DiscoverDetails.fromJson(data, mediaType);
  }

  /// TMDB's recommendations for a title — the Discover page's "More Like
  /// This". The results don't always name their media type, so it's taken from
  /// the title they were asked about.
  Future<List<DiscoverItem>> getRecommendations(
    String mediaType,
    int tmdbId,
  ) async {
    final dio = client;
    if (dio == null) return const [];
    final res = await dio.get('/$mediaType/$tmdbId/recommendations');
    final results = res.data is Map ? res.data['results'] : null;
    if (results is! List) return const [];
    return [
      for (final r in results)
        if (r is Map) ?DiscoverItem.fromJson({'mediaType': mediaType, ...r}),
    ];
  }

  /// The most recently-requested titles across all users, enriched to poster
  /// tiles (each request only carries a tmdbId, so its details are fetched).
  /// Rendered as a normal poster row whose status chips convey each request's
  /// state (Available / Pending / Coming Soon).
  Future<List<DiscoverItem>> getRecentRequests() async {
    final dio = client;
    if (dio == null) return const [];
    final res = await dio.get(
      '/request',
      queryParameters: {
        'take': 40,
        'skip': 0,
        'sort': 'added',
        'filter': 'all',
      },
    );
    final results = res.data is Map ? res.data['results'] : null;
    if (results is! List) return const [];

    final seen = <int>{};
    final refs = <({String mediaType, int tmdbId})>[];
    for (final r in results) {
      if (r is! Map) continue;
      final media = r['media'];
      if (media is! Map) continue;
      final tmdbId = media['tmdbId'];
      final mt = media['mediaType']?.toString();
      if (tmdbId is! int || (mt != 'movie' && mt != 'tv')) continue;
      if (!seen.add(tmdbId)) continue;
      refs.add((mediaType: mt!, tmdbId: tmdbId));
    }

    final items = await Future.wait(
      refs.take(30).map((e) => getMediaDetails(e.mediaType, e.tmdbId)),
    );
    return [for (final i in items) ?i];
  }

  /// The movie-genre slider (id, name, representative backdrops).
  Future<List<DiscoverGenre>> getMovieGenres() =>
      _genres('/discover/genreslider/movie', 'movie');

  /// The series-genre slider.
  Future<List<DiscoverGenre>> getTvGenres() =>
      _genres('/discover/genreslider/tv', 'tv');

  Future<List<DiscoverGenre>> _genres(String path, String mediaType) async {
    final dio = client;
    if (dio == null) return const [];
    final res = await dio.get(path);
    final data = res.data;
    if (data is! List) return const [];
    final genres = [
      for (final g in data)
        if (g is Map) ?DiscoverGenre.fromJson(g, mediaType),
    ];
    return _dedupeGenreBackdrops(genres);
  }

  /// Seerr draws every genre's backdrops from the same pool of popular titles,
  /// so `backdrops.first` collides across genres (a hit that's Adventure +
  /// Animation + Comedy shows up on all three). Give each genre the first
  /// backdrop no earlier genre has claimed so the row reads as distinct art,
  /// falling back to its own first candidate only when the pool is exhausted.
  List<DiscoverGenre> _dedupeGenreBackdrops(List<DiscoverGenre> genres) {
    final used = <String>{};
    final out = <DiscoverGenre>[];
    for (final g in genres) {
      String? chosen;
      for (final path in g.backdropPaths) {
        if (used.add(path)) {
          chosen = path;
          break;
        }
      }
      out.add(g.withBackdrop(chosen ?? g.backdropPath));
    }
    return out;
  }

  /// One page of movies in a genre, for the genre browse grid.
  Future<List<DiscoverItem>> discoverMoviesByGenre(
    int genreId, {
    int page = 1,
  }) => _discover('/discover/movies?genre=$genreId', page: page);

  /// One page of series in a genre.
  Future<List<DiscoverItem>> discoverTvByGenre(int genreId, {int page = 1}) =>
      _discover('/discover/tv?genre=$genreId', page: page);

  /// One page of series on a network (Netflix, Disney+, …), for the browse grid.
  Future<List<DiscoverItem>> discoverTvByNetwork(
    int networkId, {
    int page = 1,
  }) => _discover('/discover/tv/network/$networkId', page: page);

  /// One page of a studio's movies (Disney, Warner Bros., …), for the browse
  /// grid.
  Future<List<DiscoverItem>> discoverMoviesByStudio(
    int studioId, {
    int page = 1,
  }) => _discover('/discover/movies/studio/$studioId', page: page);

  /// One page of a genre, network or studio in the chosen [sort] order, for
  /// the browse grid's Popular / New / Top rated switch. Exactly one of
  /// [genre], [network] (series only) or [studio] (movies only) is set.
  ///
  /// "New" is newest release first, capped at today so announced titles don't
  /// bury what's actually out, and needs a few votes so it isn't a wall of
  /// one-off specials nobody has heard of. "Top rated" needs enough votes for
  /// the average to mean something.
  Future<List<DiscoverItem>> discoverSorted({
    required bool tv,
    required DiscoverSort sort,
    int? genre,
    int? network,
    int? studio,
    int page = 1,
  }) {
    final q = <String>[
      if (genre != null) 'genre=$genre',
      if (network != null) 'network=$network',
      if (studio != null) 'studio=$studio',
    ];
    final dateField = tv ? 'first_air_date' : 'primary_release_date';
    final today = DateTime.now().toIso8601String().substring(0, 10);
    switch (sort) {
      case DiscoverSort.popular:
        q.add('sortBy=popularity.desc');
      case DiscoverSort.newest:
        q
          ..add('sortBy=$dateField.desc')
          ..add('${tv ? 'firstAirDateLte' : 'primaryReleaseDateLte'}=$today')
          ..add('voteCountGte=10');
      case DiscoverSort.topRated:
        q
          ..add('sortBy=vote_average.desc')
          ..add('voteCountGte=${studio != null ? 100 : 200}');
    }
    return _discover(
      '/discover/${tv ? 'tv' : 'movies'}?${q.join('&')}',
      page: page,
    );
  }

  /// The curated set of networks shown in Discover's Networks row. TMDB network
  /// ids + logo paths (from Seerr's `/network/{id}`), matching Seerr's own
  /// (fixed) network slider.
  static const networks = <DiscoverNetwork>[
    DiscoverNetwork(
      id: 213,
      name: 'Netflix',
      logoPath: '/wwemzKWzjKYJFfCeiB57q3r4Bcm.png',
    ),
    DiscoverNetwork(
      id: 2739,
      name: 'Disney+',
      logoPath: '/1edZOYAfoyZyZ3rklNSiUpXX30Q.png',
    ),
    DiscoverNetwork(
      id: 1024,
      name: 'Prime Video',
      logoPath: '/w7HfLNm9CWwRmAMU58udl2L7We7.png',
    ),
    DiscoverNetwork(
      id: 2552,
      name: 'Apple TV+',
      logoPath: '/bngHRFi794mnMq34gfVcm9nDxN1.png',
    ),
    DiscoverNetwork(
      id: 453,
      name: 'Hulu',
      logoPath: '/pqUTCleNUiTLAVlelGxUgWn1ELh.png',
    ),
    DiscoverNetwork(
      id: 3186,
      name: 'HBO Max',
      logoPath: '/nmU0UMDJB3dRRQSTUqawzF2Od1a.png',
    ),
    DiscoverNetwork(
      id: 67,
      name: 'Showtime',
      logoPath: '/Allse9kbjiP6ExaQrnSpIhkurEi.png',
    ),
    DiscoverNetwork(
      id: 4330,
      name: 'Paramount+',
      logoPath: '/fi83B1oztoS47xxcemFdPMhIzK.png',
    ),
    DiscoverNetwork(
      id: 3353,
      name: 'Peacock',
      logoPath: '/gIAcGTjKKr0KOHL5s4O36roJ8p7.png',
    ),
    DiscoverNetwork(
      id: 174,
      name: 'AMC',
      logoPath: '/pmvRmATOCaDykE6JrVoeYxlFHw3.png',
    ),
  ];

  /// The curated set of studios shown in Discover's Studios row. TMDB company
  /// ids + logo paths (from Seerr's `/studio/{id}`), matching Seerr's own
  /// Studios slider.
  static const studios = <DiscoverStudio>[
    DiscoverStudio(
      id: 2,
      name: 'Walt Disney Pictures',
      logoPath: '/wdrCwmRnLFJhEoH8GSfymY85KHT.png',
    ),
    DiscoverStudio(
      id: 127928,
      name: '20th Century Studios',
      logoPath: '/h0rjX5vjW5r8yEnUBStFarjcLT4.png',
    ),
    DiscoverStudio(
      id: 3,
      name: 'Pixar',
      logoPath: '/1TjvGVDMYsj6JBxOAkUHpPEwLf7.png',
    ),
    DiscoverStudio(
      id: 420,
      name: 'Marvel Studios',
      logoPath: '/hUzeosd33nzE5MCNsZxCGEKTXaQ.png',
    ),
    DiscoverStudio(
      id: 174,
      name: 'Warner Bros. Pictures',
      logoPath: '/zhD3hhtKB5qyv7ZeL4uLpNxgMVU.png',
    ),
    DiscoverStudio(
      id: 33,
      name: 'Universal Pictures',
      logoPath: '/8lvHyhjr8oUKOOy2dKXoALWKdp0.png',
    ),
    DiscoverStudio(
      id: 5,
      name: 'Columbia Pictures',
      logoPath: '/71BqEFAF4V3qjjMPCpLuyJFB9A.png',
    ),
    DiscoverStudio(
      id: 34,
      name: 'Sony Pictures',
      logoPath: '/xAb1o9HrSvKBo9mnXC8fJKDNu00.png',
    ),
    DiscoverStudio(
      id: 4,
      name: 'Paramount Pictures',
      logoPath: '/jay6WcMgagAklUt7i9Euwj1pzTF.png',
    ),
  ];

  /// Trending movies and shows across the week (first several pages).
  Future<List<DiscoverItem>> getTrending() =>
      _discoverPages('/discover/trending');

  /// Popular movies (first several pages).
  Future<List<DiscoverItem>> getPopularMovies() =>
      _discoverPages('/discover/movies');

  /// Popular TV shows (first several pages).
  Future<List<DiscoverItem>> getPopularTv() => _discoverPages('/discover/tv');

  /// Movies releasing soon (first several pages).
  Future<List<DiscoverItem>> getUpcomingMovies() =>
      _discoverPages('/discover/movies/upcoming');

  /// TV shows airing soon (first several pages).
  Future<List<DiscoverItem>> getUpcomingTv() =>
      _discoverPages('/discover/tv/upcoming');

  /// Single on-demand pages of the discover feeds, powering the "More" tile's
  /// full paginated browse (Seerr's own "See More"). One page each so the
  /// browse grid can keep loading as the user scrolls.
  Future<List<DiscoverItem>> discoverTrendingPage(int page) =>
      _discover('/discover/trending', page: page);

  Future<List<DiscoverItem>> discoverMoviesPage(int page) =>
      _discover('/discover/movies', page: page);

  Future<List<DiscoverItem>> discoverTvPage(int page) =>
      _discover('/discover/tv', page: page);

  Future<List<DiscoverItem>> discoverUpcomingMoviesPage(int page) =>
      _discover('/discover/movies/upcoming', page: page);

  Future<List<DiscoverItem>> discoverUpcomingTvPage(int page) =>
      _discover('/discover/tv/upcoming', page: page);

  /// The curated studios, each enriched with a representative backdrop pulled
  /// from its own discover feed so the hero can show cover art behind the white
  /// logo (Seerr shows only the logo; Vixeo's hero wants art too). Failures
  /// fall back to the art-less studio.
  Future<List<DiscoverStudio>> getStudios() => Future.wait(
    studios.map((s) async {
      try {
        final items = await discoverMoviesByStudio(s.id, page: 1);
        return s.withBackdrop(_firstBackdrop(items));
      } catch (_) {
        return s;
      }
    }),
  );

  /// The curated networks, each enriched with a representative backdrop — see
  /// [getStudios].
  Future<List<DiscoverNetwork>> getNetworks() => Future.wait(
    networks.map((n) async {
      try {
        final items = await discoverTvByNetwork(n.id, page: 1);
        return n.withBackdrop(_firstBackdrop(items));
      } catch (_) {
        return n;
      }
    }),
  );

  /// The backdrop of the first result that has one, or null if none do.
  String? _firstBackdrop(List<DiscoverItem> items) {
    for (final i in items) {
      if (i.backdropPath != null) return i.backdropPath;
    }
    return null;
  }

  /// A person's TMDB profile — biography, birth and death, birthplace — from
  /// Seerr's `/person/{id}`.
  Future<SeerrPerson?> getPerson(int tmdbId) async {
    final dio = client;
    if (dio == null) return null;
    final res = await dio.get('/person/$tmdbId');
    final data = res.data;
    return data is Map ? SeerrPerson.fromJson(data) : null;
  }

  /// Everything a person has acted in, movies and TV together, from Seerr's
  /// `/person/{id}/combined_credits`. Each entry carries Seerr's `mediaInfo`,
  /// so it already knows whether the title is in the library or requested.
  /// Crew credits are left out: the page is reached from a cast row.
  Future<List<SeerrPersonCredit>> getPersonCredits(int tmdbId) async {
    final dio = client;
    if (dio == null) return const [];
    final res = await dio.get('/person/$tmdbId/combined_credits');
    final cast = res.data is Map ? res.data['cast'] : null;
    if (cast is! List) return const [];
    return [
      for (final c in cast)
        if (c is Map) ?SeerrPersonCredit.fromJson(c),
    ];
  }

  /// The seasons of a TV title from Seerr's TMDB-backed `/tv/{id}` details,
  /// dropping season 0 (Specials) so Discover's episode browser mirrors the
  /// library's numbered-season layout.
  Future<List<SeerrSeason>> getTvSeasons(int tmdbId) async {
    final dio = client;
    if (dio == null) return const [];
    final res = await dio.get('/tv/$tmdbId');
    final seasons = res.data is Map ? res.data['seasons'] : null;
    if (seasons is! List) return const [];
    return [
      for (final s in seasons)
        if (s is Map) ?SeerrSeason.fromJson(s),
    ]..sort((a, b) => a.seasonNumber.compareTo(b.seasonNumber));
  }

  /// Episodes of one TV season, from Seerr's `/tv/{id}/season/{n}` endpoint.
  Future<List<SeerrEpisode>> getSeasonEpisodes(
    int tmdbId,
    int seasonNumber,
  ) async {
    final dio = client;
    if (dio == null) return const [];
    final res = await dio.get('/tv/$tmdbId/season/$seasonNumber');
    final episodes = res.data is Map ? res.data['episodes'] : null;
    if (episodes is! List) return const [];
    return [
      for (final e in episodes)
        if (e is Map) SeerrEpisode.fromJson(e),
    ];
  }

  /// Cache of resolved trailer urls (and misses, as null) keyed by
  /// `mediaType:tmdbId`. A title's trailer never changes within a session, and
  /// the hero re-resolves every time you arrow back onto a poster, so without
  /// this a browse pass re-fetches the same details response repeatedly.
  final Map<String, String?> _trailerCache = {};

  /// The YouTube trailer url TMDB has for a discover title, via Seerr's
  /// `relatedVideos` on the details response — the same data Jellyfin's TMDB
  /// plugin writes into `RemoteTrailers` for library items, but for titles that
  /// aren't in the library at all (the Request rows). Null when TMDB has no
  /// video, or Seerr isn't configured.
  ///
  /// Deliberately routed through Seerr rather than TMDB directly: Discover only
  /// exists when Seerr is configured, so this needs no extra API key, and it's
  /// the same host the rest of the tab already talks to.
  Future<String?> trailerUrl(String mediaType, int tmdbId) async {
    final key = '$mediaType:$tmdbId';
    if (_trailerCache.containsKey(key)) return _trailerCache[key];

    final dio = client;
    if (dio == null) return null;
    String? found;
    try {
      final res = await dio.get('/$mediaType/$tmdbId');
      final data = res.data;
      final videos = data is Map ? data['relatedVideos'] : null;
      if (videos is List) found = _bestVideo(videos);
    } catch (_) {
      // Details unreachable — fall through as a miss. The caller still has its
      // search fallback, so a Seerr hiccup must not mean "no trailer".
      return null; // NOT cached: a transient failure shouldn't stick.
    }
    _trailerCache[key] = found;
    return found;
  }

  /// Pick the best entry out of TMDB's `relatedVideos`: YouTube only (that's
  /// all the resolver can handle), a real Trailer ahead of a Teaser, and the
  /// largest rendition to break ties.
  static String? _bestVideo(List<dynamic> videos) {
    String? best;
    var bestScore = -1;
    for (final v in videos) {
      if (v is! Map) continue;
      if ((v['site']?.toString().toLowerCase() ?? '') != 'youtube') continue;
      final url = v['url']?.toString();
      final vkey = v['key']?.toString();
      if ((url == null || url.isEmpty) && (vkey == null || vkey.isEmpty)) {
        continue;
      }
      final type = v['type']?.toString().toLowerCase() ?? '';
      final rank = switch (type) {
        'trailer' => 2000,
        'teaser' => 1000,
        _ => 0, // clips, featurettes, behind-the-scenes — last resort
      };
      final size = (v['size'] is num) ? (v['size'] as num).toInt() : 0;
      final score = rank + size;
      if (score > bestScore) {
        bestScore = score;
        best = (url != null && url.isNotEmpty)
            ? url
            : 'https://www.youtube.com/watch?v=$vkey';
      }
    }
    return best;
  }

  /// Submits a request for a title. Vixeo doesn't yet expose per-season
  /// selection, so TV requests ask for every season — matching Discover's
  /// "Request" action being a single one-tap gesture rather than a picker.
  Future<void> requestMedia({
    required String mediaType,
    required int tmdbId,
  }) async {
    final dio = client;
    if (dio == null) {
      throw StateError('Seerr is not configured');
    }
    try {
      await dio.post(
        '/request',
        data: {
          'mediaType': mediaType,
          'mediaId': tmdbId,
          if (mediaType == 'tv') 'seasons': 'all',
        },
      );
    } on DioException catch (e) {
      final data = e.response?.data;
      final msg = (data is Map ? data['message'] : null)?.toString();
      throw Exception(
        msg ?? 'Request failed (${e.response?.statusCode ?? 'network error'})',
      );
    }
  }
}

final seerrServiceProvider = Provider<SeerrService>((ref) => SeerrService(ref));

/// Whether Discover has a Seerr backend at all — the companion plugin's proxy
/// (advertised via `/Vixeo/Config`) or a user-entered direct connection. Rebuilds
/// when either source changes, so the Discover tab appears the moment the plugin
/// reports the proxy is live, without the user pasting a key.
final seerrAvailableProvider = Provider<bool>((ref) {
  final proxy =
      ref.watch(vixeoServerConfigProvider).asData?.value.seerrProxy ?? false;
  final direct = ref.watch(seerrConfigProvider).isConfigured;
  return proxy || direct;
});

/// A season summary from Seerr's `/tv/{id}` details. Season 0 (Specials) is
/// filtered out upstream.
class SeerrSeason {
  const SeerrSeason({required this.seasonNumber, required this.name});

  final int seasonNumber;
  final String name;

  static SeerrSeason? fromJson(Map<dynamic, dynamic> json) {
    final n = json['seasonNumber'];
    if (n is! int || n <= 0) return null; // drop Specials / malformed
    return SeerrSeason(
      seasonNumber: n,
      name: (json['name'] ?? 'Season $n').toString(),
    );
  }
}

/// A single episode from Seerr's `/tv/{id}/season/{n}` details, carrying just
/// what Discover's episode card renders (no library/user-data — the title
/// isn't in the library yet).
class SeerrEpisode {
  const SeerrEpisode({
    required this.episodeNumber,
    required this.seasonNumber,
    required this.name,
    this.overview,
    this.stillPath,
  });

  final int episodeNumber;
  final int seasonNumber;
  final String name;
  final String? overview;
  final String? stillPath;

  /// TMDB still URL at the given rendition width, or null if there's no still.
  String? stillUrl({int width = 500}) =>
      stillPath == null ? null : 'https://image.tmdb.org/t/p/w$width$stillPath';

  static SeerrEpisode fromJson(Map<dynamic, dynamic> json) {
    return SeerrEpisode(
      episodeNumber: json['episodeNumber'] is int ? json['episodeNumber'] : 0,
      seasonNumber: json['seasonNumber'] is int ? json['seasonNumber'] : 0,
      name: (json['name'] ?? '').toString(),
      overview: json['overview']?.toString(),
      stillPath: json['stillPath']?.toString(),
    );
  }
}

/// A person's TMDB profile, from Seerr's `/person/{id}`.
class SeerrPerson {
  const SeerrPerson({
    required this.id,
    required this.name,
    this.biography,
    this.birthday,
    this.deathday,
    this.placeOfBirth,
    this.profilePath,
    this.knownForDepartment,
  });

  final int id;
  final String name;
  final String? biography;
  final DateTime? birthday;
  final DateTime? deathday;
  final String? placeOfBirth;
  final String? profilePath;

  /// "Acting", "Directing", …
  final String? knownForDepartment;

  String? profileUrl({String size = 'h632'}) => profilePath == null
      ? null
      : 'https://image.tmdb.org/t/p/$size$profilePath';

  static SeerrPerson? fromJson(Map<dynamic, dynamic> json) {
    final id = json['id'];
    if (id is! int) return null;
    String? text(Object? v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    DateTime? date(Object? v) {
      final s = text(v);
      return s == null ? null : DateTime.tryParse(s);
    }

    return SeerrPerson(
      id: id,
      name: text(json['name']) ?? '',
      biography: text(json['biography']),
      birthday: date(json['birthday']),
      deathday: date(json['deathday']),
      placeOfBirth: text(json['placeOfBirth']),
      profilePath: text(json['profilePath']),
      knownForDepartment: text(json['knownForDepartment']),
    );
  }
}

/// One acting credit from Seerr's `/person/{id}/combined_credits`: the title
/// (as a [DiscoverItem], availability and all) plus what the person did on it.
class SeerrPersonCredit {
  const SeerrPersonCredit({
    required this.item,
    this.character,
    this.popularity = 0,
    this.voteCount = 0,
    this.episodeCount,
    this.genreIds = const [],
  });

  final DiscoverItem item;

  /// The character played; TMDB marks voice work with a "(voice)" suffix.
  final String? character;
  final double popularity;

  /// How many TMDB ratings the title has — a steadier measure of how well
  /// known it is than [popularity], which is a short-term trending score.
  final int voteCount;

  /// For a series: how many episodes they're in.
  final int? episodeCount;
  final List<int> genreIds;

  static SeerrPersonCredit? fromJson(Map<dynamic, dynamic> json) {
    if (json['adult'] == true) return null;
    final item = DiscoverItem.fromJson(json);
    if (item == null) return null;
    final pop = json['popularity'];
    final eps = json['episodeCount'];
    final votes = json['voteCount'];
    final genres = json['genreIds'];
    final character = json['character']?.toString().trim();
    return SeerrPersonCredit(
      item: item,
      character: (character == null || character.isEmpty) ? null : character,
      popularity: pop is num ? pop.toDouble() : 0,
      voteCount: votes is num ? votes.toInt() : 0,
      episodeCount: eps is int ? eps : null,
      genreIds: [
        if (genres is List)
          for (final g in genres)
            if (g is int) g,
      ],
    );
  }
}
