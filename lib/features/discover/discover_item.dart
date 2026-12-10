/// Availability of a title on the connected media server, as reported by
/// Seerr's `mediaInfo.status` field on a discover result.
enum MediaAvailability {
  /// Not in the library and not requested — can be requested.
  none,

  /// A request exists and is awaiting approval.
  pending,

  /// Approved and currently being downloaded/processed.
  processing,

  /// Some seasons/files are available, but not all.
  partial,

  /// Fully available to stream.
  available;

  /// Map Seerr's numeric `mediaInfo.status` to an enum.
  static MediaAvailability fromStatus(int? status) => switch (status) {
    2 => MediaAvailability.pending,
    3 => MediaAvailability.processing,
    4 => MediaAvailability.partial,
    5 => MediaAvailability.available,
    _ => MediaAvailability.none,
  };
}

/// The state a discover card surfaces, derived from a title's availability and
/// whether it has been released yet. Vixeo renders these as quiet glass chips
/// rather than the old colored-rectangle badges.
enum DiscoverTag {
  /// Already available in the library.
  available,

  /// Not in the library — the user can request it.
  request,

  /// Requested but not yet released.
  comingSoon,

  /// Requested, released, and being downloaded.
  pending,
}

/// A single trending/popular result from the Seerr discover API.
class DiscoverItem {
  const DiscoverItem({
    required this.tmdbId,
    required this.mediaType,
    required this.title,
    required this.availability,
    this.posterPath,
    this.backdropPath,
    this.overview,
    this.voteAverage,
    this.releaseDate,
    this.jellyfinMediaId,
  });

  final int tmdbId;

  /// `movie` or `tv`.
  final String mediaType;
  final String title;
  final MediaAvailability availability;
  final String? posterPath;
  final String? backdropPath;
  final String? overview;
  final double? voteAverage;

  /// Theatrical/first-air date, if known.
  final DateTime? releaseDate;

  /// The Jellyfin library item id, when Seerr reports this title is already in
  /// the library. Non-null means "we have it" — Discover can open the real
  /// Jellyfin detail page (with Play) instead of the request-only page.
  final String? jellyfinMediaId;

  /// Whether this title already lives in the Jellyfin library, so tapping it
  /// should route to the normal Jellyfin detail page rather than the
  /// request-only discover page.
  bool get inLibrary => jellyfinMediaId != null;

  /// Whether the title is out yet. Unknown dates are treated as released so a
  /// requested title without a date falls through to "Pending", not "Coming
  /// Soon".
  bool get released {
    final d = releaseDate;
    return d == null || !d.isAfter(DateTime.now());
  }

  /// The chip to show, combining availability with release timing.
  DiscoverTag get tag => switch (availability) {
    MediaAvailability.available ||
    MediaAvailability.partial => DiscoverTag.available,
    MediaAvailability.none => DiscoverTag.request,
    MediaAvailability.pending || MediaAvailability.processing =>
      released ? DiscoverTag.pending : DiscoverTag.comingSoon,
  };

  /// [tag], but flipped to Pending/Coming Soon if this title was just
  /// requested this session (see `requestedTmdbIdsProvider`) and Seerr's own
  /// data hasn't caught up yet.
  DiscoverTag tagWithLocalOverride(Set<int> requestedIds) {
    if (tag == DiscoverTag.request && requestedIds.contains(tmdbId)) {
      return released ? DiscoverTag.pending : DiscoverTag.comingSoon;
    }
    return tag;
  }

  /// Full TMDB poster URL at the given rendition width, or null if no poster.
  String? posterUrl({int width = 342}) => posterPath == null
      ? null
      : 'https://image.tmdb.org/t/p/w$width$posterPath';

  /// Full TMDB backdrop URL at the given rendition width, or null if no
  /// backdrop art. Used as the full-bleed art on the discover detail page.
  String? backdropUrl({int width = 1280}) => backdropPath == null
      ? null
      : 'https://image.tmdb.org/t/p/w$width$backdropPath';

  /// The unresized backdrop. TMDB's widest fixed rendition is w1280, which a
  /// 1080p screen has to upscale — use this where the art fills the display.
  String? get backdropUrlFull => backdropPath == null
      ? null
      : 'https://image.tmdb.org/t/p/original$backdropPath';

  /// Release year, if a date is known.
  int? get year => releaseDate?.year;

  /// Parse one entry from a `/discover/*` results array. Returns null for
  /// non-media rows (e.g. `person`) that lack a usable poster/title.
  static DiscoverItem? fromJson(Map<dynamic, dynamic> json) {
    final mediaType = json['mediaType']?.toString() ?? 'movie';
    if (mediaType != 'movie' && mediaType != 'tv') return null;

    final id = json['id'];
    if (id is! int) return null;

    final title = (json['title'] ?? json['name'] ?? '').toString();
    final mediaInfo = json['mediaInfo'];
    final status = mediaInfo is Map ? mediaInfo['status'] as int? : null;
    // Seerr tags in-library titles with the Jellyfin item id here; absent on
    // Plex-backed setups (and on titles not yet in the library).
    final jellyfinId = mediaInfo is Map
        ? mediaInfo['jellyfinMediaId']?.toString()
        : null;
    final vote = json['voteAverage'];
    // Movies expose `releaseDate`, shows `firstAirDate`; both are YYYY-MM-DD.
    final dateStr = (json['releaseDate'] ?? json['firstAirDate'])?.toString();

    return DiscoverItem(
      tmdbId: id,
      mediaType: mediaType,
      title: title,
      availability: MediaAvailability.fromStatus(status),
      posterPath: json['posterPath']?.toString(),
      backdropPath: json['backdropPath']?.toString(),
      overview: json['overview']?.toString(),
      voteAverage: vote is num ? vote.toDouble() : null,
      releaseDate: (dateStr == null || dateStr.isEmpty)
          ? null
          : DateTime.tryParse(dateStr),
      jellyfinMediaId: (jellyfinId == null || jellyfinId.isEmpty)
          ? null
          : jellyfinId,
    );
  }
}

/// A movie/series genre from Seerr's `/discover/genreslider/*`, carrying a
/// representative backdrop so Discover can render it as a tinted genre tile
/// (tap to browse everything in that genre).
class DiscoverGenre {
  const DiscoverGenre({
    required this.id,
    required this.name,
    required this.mediaType,
    this.backdropPath,
    this.backdropPaths = const [],
  });

  final int id;
  final String name;

  /// `movie` or `tv` — decides which `/discover/*` endpoint the browse uses.
  final String mediaType;

  /// The single backdrop this tile renders. Seerr hands every genre the same
  /// pool of popular titles, so this is picked (see [withBackdrop]) to be unique
  /// across the row rather than always the first candidate.
  final String? backdropPath;

  /// All of Seerr's representative backdrops for this genre, best-first. Kept so
  /// a de-dupe pass can pick a distinct one per tile.
  final List<String> backdropPaths;

  String? backdropUrl({int width = 780}) => backdropPath == null
      ? null
      : 'https://image.tmdb.org/t/p/w$width$backdropPath';

  /// A copy showing [path] as its backdrop, preserving the candidate pool.
  DiscoverGenre withBackdrop(String? path) => DiscoverGenre(
    id: id,
    name: name,
    mediaType: mediaType,
    backdropPath: path,
    backdropPaths: backdropPaths,
  );

  static DiscoverGenre? fromJson(Map<dynamic, dynamic> json, String mediaType) {
    final id = json['id'];
    if (id is! int) return null;
    final name = json['name']?.toString();
    if (name == null || name.isEmpty) return null;
    final backdrops = json['backdrops'];
    final paths = <String>[
      if (backdrops is List)
        for (final b in backdrops)
          if (b != null && b.toString().isNotEmpty) b.toString(),
    ];
    return DiscoverGenre(
      id: id,
      name: name,
      mediaType: mediaType,
      backdropPath: paths.isEmpty ? null : paths.first,
      backdropPaths: paths,
    );
  }
}

/// A streaming network (Netflix, Disney+, …) surfaced in the Networks row. Tap
/// to browse everything on that network. The set of networks is a curated
/// constant (Seerr's own network slider is likewise a fixed list); each carries
/// a TMDB [logoPath] (from Seerr's `/network/{id}`) so the tile shows the real
/// logo rather than a text stand-in.
class DiscoverNetwork {
  const DiscoverNetwork({
    required this.id,
    required this.name,
    this.logoPath,
    this.backdropPath,
  });

  final int id;
  final String name;
  final String? logoPath;

  /// A representative backdrop for this network, filled in at load time from
  /// its own discover feed (see [SeerrService.getNetworks]) so the hero can
  /// show cover art behind the logo. Null until enriched / when it has none.
  final String? backdropPath;

  /// TMDB logo URL at the given rendition width, rendered white via TMDB's
  /// duotone filter (white→light-grey), exactly as Seerr's own Networks slider
  /// does — so the logo arrives already monochrome rather than needing a
  /// client-side colour filter. Null if there's no logo.
  String? logoUrl({int width = 780}) =>
      logoPath == null ? null : _tmdbWhiteLogoUrl(logoPath!, width);

  /// Full TMDB backdrop URL at the given rendition width, or null if none.
  String? backdropUrl({int width = 1280}) => backdropPath == null
      ? null
      : 'https://image.tmdb.org/t/p/w$width$backdropPath';

  /// A copy carrying [path] as its representative backdrop.
  DiscoverNetwork withBackdrop(String? path) => DiscoverNetwork(
    id: id,
    name: name,
    logoPath: logoPath,
    backdropPath: path,
  );
}

/// A film studio (Disney, Warner Bros., …) surfaced in the Studios row. Tap to
/// browse that studio's movies. Curated constant with a TMDB [logoPath] (from
/// Seerr's `/studio/{id}`), mirroring Seerr's own Studios slider.
class DiscoverStudio {
  const DiscoverStudio({
    required this.id,
    required this.name,
    this.logoPath,
    this.backdropPath,
  });

  final int id;
  final String name;
  final String? logoPath;

  /// A representative backdrop for this studio, filled in at load time from its
  /// own discover feed (see [SeerrService.getStudios]) so the hero can show
  /// cover art behind the logo. Null until enriched / when it has none.
  final String? backdropPath;

  /// TMDB logo URL at the given rendition width, rendered white via TMDB's
  /// duotone filter — see [DiscoverNetwork.logoUrl]. Null if there's no logo.
  String? logoUrl({int width = 780}) =>
      logoPath == null ? null : _tmdbWhiteLogoUrl(logoPath!, width);

  /// Full TMDB backdrop URL at the given rendition width, or null if none.
  String? backdropUrl({int width = 1280}) => backdropPath == null
      ? null
      : 'https://image.tmdb.org/t/p/w$width$backdropPath';

  /// A copy carrying [path] as its representative backdrop.
  DiscoverStudio withBackdrop(String? path) => DiscoverStudio(
    id: id,
    name: name,
    logoPath: logoPath,
    backdropPath: path,
  );
}

/// Builds a TMDB image URL that renders a (colour) logo as a clean white
/// silhouette using TMDB's server-side `duotone` filter, shading between white
/// (`ffffff`) and light grey (`bababa`). This is the exact transform Seerr uses
/// for its Studios/Networks rows, so boxed logos (e.g. Marvel) come back as
/// crisp monochrome art instead of a solid white block.
String _tmdbWhiteLogoUrl(String logoPath, int width) =>
    'https://image.tmdb.org/t/p/w${width}_filter(duotone,ffffff,bababa)$logoPath';

/// A single horizontal row on the Discover page. Sealed so the screen can
/// render (and keyboard-navigate) each row type — poster carousels, genre
/// tiles, network tiles — through one exhaustive switch.
sealed class DiscoverSection {
  const DiscoverSection({required this.title});
  final String title;
}

/// A carousel of poster tiles (trending, popular, upcoming, recent requests…).
class PosterSection extends DiscoverSection {
  const PosterSection({required super.title, required this.items, this.more});
  final List<DiscoverItem> items;

  /// Fetches one (1-based) page of the full collection this row samples from,
  /// powering the trailing "More" tile that opens a full paginated browse.
  /// Null on rows that have no "everything" endpoint (e.g. Recent Requests).
  final Future<List<DiscoverItem>> Function(int page)? more;
}

/// A carousel of tinted genre tiles.
class GenreSection extends DiscoverSection {
  const GenreSection({required super.title, required this.genres});
  final List<DiscoverGenre> genres;
}

/// A carousel of network tiles.
class NetworkSection extends DiscoverSection {
  const NetworkSection({required super.title, required this.networks});
  final List<DiscoverNetwork> networks;
}

/// A carousel of studio tiles.
class StudioSection extends DiscoverSection {
  const StudioSection({required super.title, required this.studios});
  final List<DiscoverStudio> studios;
}

/// One cast member from TMDB's credits, as Seerr relays them.
class DiscoverCredit {
  const DiscoverCredit({
    required this.name,
    this.id,
    this.role,
    this.profilePath,
  });

  /// TMDB person id — what opens the person page.
  final int? id;
  final String name;

  /// The character played.
  final String? role;
  final String? profilePath;

  String? profileUrl({int width = 185}) => profilePath == null
      ? null
      : 'https://image.tmdb.org/t/p/w$width$profilePath';
}

/// The long-form facts the detail page needs that a discover result row
/// doesn't carry: what the library page reads off a Jellyfin item (genres,
/// runtime, certification, the people who made it, the cast), here parsed from
/// Seerr's `/movie/{id}` or `/tv/{id}` details response.
class DiscoverDetails {
  const DiscoverDetails({
    this.genres = const [],
    this.runtimeMinutes,
    this.seasonCount,
    this.certification,
    this.makers = const [],
    this.cast = const [],
    this.studios = const [],
    this.status,
  });

  final List<String> genres;

  /// A movie's runtime, or a series' typical episode length.
  final int? runtimeMinutes;

  /// Numbered seasons, for a series.
  final int? seasonCount;

  /// The US age rating ("PG-13", "TV-MA"), when TMDB has one.
  final String? certification;

  /// Directors for a movie, creators for a series — what the library page
  /// labels "Director" / "Creator".
  final List<String> makers;
  final List<DiscoverCredit> cast;

  /// Production companies for a movie, networks for a series.
  final List<String> studios;

  /// TMDB's release status ("Released", "Returning Series", "In Production").
  final String? status;

  static DiscoverDetails fromJson(Map<dynamic, dynamic> json, String type) {
    List<String> names(Object? list) => [
      if (list is List)
        for (final e in list)
          if (e is Map && (e['name']?.toString().isNotEmpty ?? false))
            e['name'].toString(),
    ];

    final credits = json['credits'];
    final crew = credits is Map ? credits['crew'] : null;
    final castJson = credits is Map ? credits['cast'] : null;

    final isTv = type == 'tv';
    final makers = isTv
        ? names(json['createdBy'])
        : [
            if (crew is List)
              for (final c in crew)
                if (c is Map && c['job'] == 'Director' && c['name'] != null)
                  c['name'].toString(),
          ];

    int? runtime;
    if (isTv) {
      final ert = json['episodeRunTime'];
      if (ert is List && ert.isNotEmpty && ert.first is num) {
        runtime = (ert.first as num).toInt();
      }
    } else if (json['runtime'] is num) {
      runtime = (json['runtime'] as num).toInt();
    }
    if (runtime == 0) runtime = null;

    return DiscoverDetails(
      genres: names(json['genres']),
      runtimeMinutes: runtime,
      seasonCount: isTv && json['numberOfSeasons'] is int
          ? json['numberOfSeasons'] as int
          : null,
      certification: isTv ? _tvRating(json) : _movieRating(json),
      makers: makers.toSet().take(2).toList(),
      cast: [
        if (castJson is List)
          for (final c in castJson.take(30))
            if (c is Map && c['name'] != null)
              DiscoverCredit(
                id: c['id'] is int ? c['id'] as int : null,
                name: c['name'].toString(),
                role: c['character']?.toString(),
                profilePath: c['profilePath']?.toString(),
              ),
      ],
      studios: names(isTv ? json['networks'] : json['productionCompanies']),
      status: json['status']?.toString(),
    );
  }

  /// A movie's US certification from `releases.results[].release_dates[]`,
  /// skipping the blank entries TMDB keeps for undated releases.
  static String? _movieRating(Map<dynamic, dynamic> json) {
    final releases = json['releases'];
    final results = releases is Map ? releases['results'] : null;
    if (results is! List) return null;
    for (final r in results) {
      if (r is! Map || r['iso_3166_1'] != 'US') continue;
      final dates = r['release_dates'];
      if (dates is! List) continue;
      for (final d in dates) {
        final c = d is Map ? d['certification']?.toString() : null;
        if (c != null && c.isNotEmpty) return c;
      }
    }
    return null;
  }

  /// A series' US rating from `contentRatings.results[]`.
  static String? _tvRating(Map<dynamic, dynamic> json) {
    final ratings = json['contentRatings'];
    final results = ratings is Map ? ratings['results'] : null;
    if (results is! List) return null;
    for (final r in results) {
      if (r is Map && r['iso_3166_1'] == 'US') {
        final c = r['rating']?.toString();
        if (c != null && c.isNotEmpty) return c;
      }
    }
    return null;
  }
}
