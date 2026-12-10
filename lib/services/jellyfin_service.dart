import 'package:flutter/foundation.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

/// A server-opened play session: the [playSessionId] that stitches
/// start/progress/stopped reports together, and the real [mediaSourceId] to
/// stream and report against.
class PlaybackSession {
  const PlaybackSession({
    required this.playSessionId,
    required this.mediaSourceId,
    this.frameRate,
  });
  final String? playSessionId;
  final String mediaSourceId;

  /// The video stream's real frame rate (e.g. 23.976) from the server's
  /// PlaybackInfo. Used to switch the TV to an exactly-matching refresh rate —
  /// more precise than the item DTO's fps (which can arrive rounded to 24) and
  /// available even for items whose DTO omitted media streams.
  final double? frameRate;
}

/// Thin wrapper around the generated [JellyfinDart] client. Holds connection
/// state (server url, token, user) and exposes the few helpers the UI needs.
class JellyfinService {
  JellyfinService({this.appVersion = '0.1.0'});

  final String appVersion;

  JellyfinDart? _client;
  String? _baseUrl;
  String? _token;
  String? _userId;
  String? _deviceId;

  bool get isConfigured => _client != null;
  bool get isAuthenticated => _token != null && _userId != null;
  String? get baseUrl => _baseUrl;
  String? get userId => _userId;
  String? get token => _token;

  /// The stable per-install id sent to the server. The Vixeo plugin stamps it
  /// on preference writes so a device can ignore the echo of its own change.
  String? get deviceId => _deviceId;
  JellyfinDart get client {
    final c = _client;
    if (c == null) {
      throw StateError('JellyfinService not connected to a server');
    }
    return c;
  }

  /// Point the client at a server (no auth yet).
  void connect({required String baseUrl, required String deviceId}) {
    _baseUrl = _normalize(baseUrl);
    _deviceId = deviceId;
    _client = JellyfinDart(basePathOverride: _baseUrl)
      ..setMediaBrowserAuth(deviceId: deviceId, version: appVersion);
    // jellyfin_dart defaults to a 5s connect / 3s receive timeout, which is far
    // too aggressive for a remote server (login and Quick Connect abort before
    // the server can answer). Give requests room to breathe.
    _client!.dio.options
      ..connectTimeout = const Duration(seconds: 20)
      ..receiveTimeout = const Duration(seconds: 30);
  }

  /// Restore a previously-saved authenticated session.
  void restoreSession({
    required String baseUrl,
    required String deviceId,
    required String token,
    required String userId,
  }) {
    connect(baseUrl: baseUrl, deviceId: deviceId);
    _token = token;
    _userId = userId;
    _client!.setToken(token);
  }

  /// Fetch the server's public users (the "who's watching" list). No auth needed.
  Future<List<UserDto>> getPublicUsers() async {
    final res = await client.getUserApi().getPublicUsers();
    return res.data?.toList() ?? const [];
  }

  /// Authenticate with username/password. Returns the access token on success.
  Future<AuthenticationResult> login(String username, String password) async {
    final res = await client.getUserApi().authenticateUserByName(
      authenticateUserByName: AuthenticateUserByName(
        username: username,
        pw: password,
      ),
    );
    final data = res.data;
    final token = data?.accessToken;
    final uid = data?.user?.id;
    if (token == null || uid == null) {
      throw StateError('Login failed: server returned no token');
    }
    _token = token;
    _userId = uid;
    client.setToken(token);
    return data!;
  }

  /// Confirm the configured base url is a reachable Jellyfin server, returning
  /// its name. `/System/Info/Public` needs no auth and exists on every server,
  /// so it answers both questions at once: is anything there, and is it
  /// Jellyfin rather than some other box that happens to have the port open.
  /// Throws when it isn't — callers must not advance past the connect screen
  /// on a failure.
  Future<String> verifyServer() async {
    final res = await client.getSystemApi().getPublicSystemInfo();
    final info = res.data;
    if (info == null || info.version == null) {
      throw StateError('Not a Jellyfin server');
    }
    return info.serverName ?? 'Jellyfin';
  }

  /// Ask the server to start a Quick Connect session. The returned result's
  /// [QuickConnectResult.code] is shown to the user, and [secret] is used to
  /// poll for approval.
  Future<QuickConnectResult> initiateQuickConnect() async {
    final res = await client.getQuickConnectApi().initiateQuickConnect();
    final data = res.data;
    if (data == null) throw StateError('Quick Connect is unavailable');
    return data;
  }

  /// Poll the state of a pending Quick Connect session.
  Future<QuickConnectResult> getQuickConnectState(String secret) async {
    final res = await client.getQuickConnectApi().getQuickConnectState(
      secret: secret,
    );
    final data = res.data;
    if (data == null) throw StateError('Quick Connect state is unavailable');
    return data;
  }

  /// Exchange an approved Quick Connect secret for an access token.
  Future<AuthenticationResult> authenticateWithQuickConnect(
    String secret,
  ) async {
    final res = await client.getUserApi().authenticateWithQuickConnect(
      quickConnectDto: QuickConnectDto(secret: secret),
    );
    final data = res.data;
    final token = data?.accessToken;
    final uid = data?.user?.id;
    if (token == null || uid == null) {
      throw StateError('Quick Connect failed: server returned no token');
    }
    _token = token;
    _userId = uid;
    client.setToken(token);
    return data!;
  }

  void logout() {
    _token = null;
    _userId = null;
    _client?.setToken(null);
  }

  /// Fetch a single item with full metadata (media streams, people, genres)
  /// for the detail screen.
  Future<BaseItemDto> getItem(String itemId) async {
    final res = await client.getUserLibraryApi().getItem(
      itemId: itemId,
      userId: _userId,
    );
    final item = res.data;
    if (item == null) throw StateError('Item $itemId not found');
    return item;
  }

  /// A directly-playable url for a *local* trailer file — one that lives on
  /// disk beside the media (a `trailers/` subfolder, or a `-trailer` suffixed
  /// file) and was picked up by the scanner as an extra. Unlike RemoteTrailers
  /// (which are only YouTube links the server can't serve), these are real
  /// library items, so they stream straight off the server: no YouTube round
  /// trip, no extraction step, no resolution latency.
  ///
  /// Returns null when the item has none. [BaseItemDto.localTrailerCount] is
  /// used to skip the round-trip entirely when the server has already told us
  /// there are none; when that field wasn't requested (it's null) the lookup
  /// runs anyway, so this can't silently go dead on a caller that forgot to
  /// ask for it.
  Future<String?> localTrailerUrl(String itemId, {int? knownCount}) async {
    if (knownCount != null && knownCount <= 0) return null;
    try {
      final res = await client.getUserLibraryApi().getLocalTrailers(
        itemId: itemId,
        userId: _userId,
      );
      final trailers = res.data?.toList() ?? const <BaseItemDto>[];
      for (final t in trailers) {
        final id = t.id;
        if (id != null) return streamUrl(id);
      }
    } catch (e) {
      debugPrint('[Jellyfin] local trailer lookup failed for $itemId: $e');
    }
    return null;
  }

  /// Add or remove an item from the user's favorites ("My List").
  Future<void> setFavorite(String itemId, bool favorite) async {
    final api = client.getUserLibraryApi();
    if (favorite) {
      await api.markFavoriteItem(itemId: itemId, userId: _userId);
    } else {
      await api.unmarkFavoriteItem(itemId: itemId, userId: _userId);
    }
  }

  /// Set or clear the user's like/dislike for an item. Jellyfin's rating is
  /// just this bool — null clears it back to unrated.
  Future<void> setRating(String itemId, bool? likes) async {
    final api = client.getUserLibraryApi();
    if (likes == null) {
      await api.deleteUserItemRating(itemId: itemId, userId: _userId);
    } else {
      await api.updateUserItemRating(
        itemId: itemId,
        userId: _userId,
        likes: likes,
      );
    }
  }

  /// Movies/series the user has explicitly liked or disliked (Loved counts as
  /// a like server-side — see [setRating]), for the taste profile behind the
  /// personalized "% Match" badge.
  Future<List<BaseItemDto>> getRatedItems({required bool likes}) async {
    final res = await client.getItemsApi().getItems(
      userId: _userId,
      recursive: true,
      filters: [likes ? ItemFilter.likes : ItemFilter.dislikes],
      includeItemTypes: [BaseItemKind.movie, BaseItemKind.series],
      fields: const [ItemFields.genres],
    );
    return res.data?.items?.toList() ?? const [];
  }

  /// Everything the user has finished, for the same taste profile — a weaker
  /// signal than an explicit rating, but the only one most watched titles
  /// ever get.
  Future<List<BaseItemDto>> getWatchedItems() async {
    final res = await client.getItemsApi().getItems(
      userId: _userId,
      recursive: true,
      isPlayed: true,
      includeItemTypes: [BaseItemKind.movie, BaseItemKind.series],
      fields: const [ItemFields.genres],
    );
    return res.data?.items?.toList() ?? const [];
  }

  /// Favorited movies/series for the "My List" tab.
  Future<List<BaseItemDto>> getFavorites() async {
    final res = await client.getItemsApi().getItems(
      userId: _userId,
      recursive: true,
      isFavorite: true,
      includeItemTypes: [BaseItemKind.movie, BaseItemKind.series],
      sortBy: [ItemSortBy.sortName],
      fields: const [ItemFields.overview, ItemFields.primaryImageAspectRatio],
    );
    return res.data?.items?.toList() ?? const [];
  }

  /// Seasons of a series, in broadcast order.
  Future<List<BaseItemDto>> getSeasons(String seriesId) async {
    final res = await client.getTvShowsApi().getSeasons(
      seriesId: seriesId,
      userId: _userId,
    );
    return res.data?.items?.toList() ?? const [];
  }

  /// Episodes of a series, optionally scoped to one season. Carries
  /// mediaStreams because these DTOs are handed straight to the player when a
  /// card is pressed, and it matches the display refresh rate off the video
  /// stream's fps.
  Future<List<BaseItemDto>> getEpisodes(
    String seriesId, {
    String? seasonId,
  }) async {
    final res = await client.getTvShowsApi().getEpisodes(
      seriesId: seriesId,
      userId: _userId,
      seasonId: seasonId,
      fields: const [ItemFields.overview, ItemFields.mediaStreams],
    );
    return res.data?.items?.toList() ?? const [];
  }

  /// The series' Next Up: the episode part-way through, else the one after the
  /// last finished. Null for a series nobody has started — which is the answer,
  /// not a failure, and is what tells the detail page to describe the show
  /// itself rather than an episode. [resolveEpisodeToPlay] is the variant with
  /// a first-episode fallback, because Play always has to do something.
  Future<BaseItemDto?> nextUpEpisode(String seriesId) async {
    try {
      final res = await client.getTvShowsApi().getNextUp(
        seriesId: seriesId,
        userId: _userId,
        fields: const [ItemFields.overview, ItemFields.mediaStreams],
        enableUserData: true,
        limit: 1,
      );
      final items = res.data?.items?.toList() ?? const <BaseItemDto>[];
      return items.isNotEmpty ? items.first : null;
    } catch (_) {
      return null;
    }
  }

  /// Every BoxSet (collection) in the library.
  ///
  /// There is no endpoint that answers "which collections is this item in".
  /// A BoxSet holds its members as `LinkedChildren`, which is *not* a parent
  /// relationship: verified against Jellyfin 10.11, `/Items/{id}/Ancestors`
  /// for a film in the Toy Story collection returns only `CollectionFolder`
  /// (Movies) and `UserRootFolder`. Asking for ancestors and filtering for a
  /// boxSet — which is what this used to do — therefore never matched, and
  /// every film looked like it belonged to nothing.
  ///
  /// So the membership map is built the only way the API allows: list the
  /// collections, then read each one's children. Both are cheap (11
  /// collections resolved in ~60ms on a LAN) and [collectionIndexProvider]
  /// does it once per session rather than per page.
  Future<List<BaseItemDto>> getBoxSets() async {
    try {
      final res = await client.getItemsApi().getItems(
        userId: _userId,
        includeItemTypes: const [BaseItemKind.boxSet],
        recursive: true,
      );
      return res.data?.items?.toList() ?? const [];
    } catch (_) {
      return const [];
    }
  }

  /// The titles in a collection, **in release order, oldest first**.
  ///
  /// The server's stored order is the order things were added to the boxset —
  /// for Toy Story that is 3, 1, 2, 4 — so an order has to be asked for. A
  /// collection is a chronology (the first film, then its sequels), so it is
  /// sorted by premiere date rather than by name: alphabetical puts "Toy
  /// Story 2" before "Toy Story", which is nobody's idea of the running order.
  Future<List<BaseItemDto>> getCollectionItems(String collectionId) async {
    try {
      final res = await client.getItemsApi().getItems(
        userId: _userId,
        parentId: collectionId,
        sortBy: const [ItemSortBy.premiereDate],
        sortOrder: const [SortOrder.ascending],
        fields: const [ItemFields.overview, ItemFields.primaryImageAspectRatio],
      );
      final items = res.data?.items?.toList() ?? const <BaseItemDto>[];
      // Sorted again locally: the server honours `sortBy` here, but a title
      // with no premiere date sorts unpredictably against one that has it, and
      // a collection is short enough that making the order certain is free.
      return sortByReleaseDate(items);
    } catch (_) {
      return const [];
    }
  }

  /// Oldest first, by premiere date and falling back to production year.
  /// Anything that can date itself sorts ahead of anything that can't, so a
  /// title with no metadata lands at the end instead of at the front.
  static List<BaseItemDto> sortByReleaseDate(List<BaseItemDto> items) {
    final sorted = items.toList();
    sorted.sort((a, b) {
      final da = _releaseKey(a);
      final db = _releaseKey(b);
      if (da == null && db == null) {
        return (a.name ?? '').compareTo(b.name ?? '');
      }
      if (da == null) return 1;
      if (db == null) return -1;
      return da.compareTo(db);
    });
    return sorted;
  }

  static DateTime? _releaseKey(BaseItemDto item) {
    final premiere = item.premiereDate;
    if (premiere != null) return premiere;
    final year = item.productionYear;
    return year != null ? DateTime(year) : null;
  }

  /// Titles Jellyfin considers similar to [itemId] (its /Items/{id}/Similar
  /// recommendations) — powers the "More Like This" tab on the detail page.
  Future<List<BaseItemDto>> getSimilar(String itemId, {int limit = 20}) async {
    try {
      final res = await client.getLibraryApi().getSimilarItems(
        itemId: itemId,
        userId: _userId,
        limit: limit,
        fields: const [ItemFields.overview, ItemFields.primaryImageAspectRatio],
      );
      return res.data?.items?.toList() ?? const [];
    } catch (_) {
      return const [];
    }
  }

  /// The person page's fields on a library title: enough for a poster card
  /// (image tags, resume progress, watched state) plus the TMDB id the page
  /// matches Seerr's filmography against.
  static const List<ItemFields> _personPageFields = [
    ItemFields.providerIds,
    ItemFields.primaryImageAspectRatio,
    ItemFields.dateCreated,
  ];

  /// The movies and series [personId] is credited on, straight from
  /// Jellyfin's people index. A guest star credited only on an episode doesn't
  /// show up here (Jellyfin keeps that credit on the episode, not the series),
  /// so the person page tops this up from Seerr's `jellyfinMediaId`s.
  Future<List<BaseItemDto>> getPersonItems(String personId) async {
    try {
      final res = await client.getItemsApi().getItems(
        userId: _userId,
        personIds: [personId],
        recursive: true,
        includeItemTypes: const [BaseItemKind.movie, BaseItemKind.series],
        fields: _personPageFields,
      );
      return res.data?.items?.toList() ?? const [];
    } catch (_) {
      return const [];
    }
  }

  /// Library items by id, for titles Seerr knows are in the library but the
  /// people index doesn't credit to this person.
  Future<List<BaseItemDto>> getItemsByIds(List<String> ids) async {
    if (ids.isEmpty) return const [];
    try {
      final res = await client.getItemsApi().getItems(
        userId: _userId,
        ids: ids,
        fields: _personPageFields,
      );
      return res.data?.items?.toList() ?? const [];
    } catch (_) {
      return const [];
    }
  }

  /// The library's Person item for a TMDB person, found by name and confirmed
  /// by provider id — the Discover page's cast only knows the TMDB side.
  /// Without a TMDB id to confirm against, an exact name match is accepted.
  Future<BaseItemDto?> findPerson(String name, {int? tmdbId}) async {
    try {
      final res = await client.getPersonsApi().getPersons(
        searchTerm: name,
        userId: _userId,
        limit: 20,
        fields: const [ItemFields.providerIds],
      );
      final people = res.data?.items ?? const <BaseItemDto>[];
      if (tmdbId != null) {
        for (final p in people) {
          if (p.providerIds?['Tmdb'] == '$tmdbId') return p;
        }
      }
      final lower = name.toLowerCase();
      for (final p in people) {
        // A namesake carrying a *different* TMDB id is someone else.
        final other = p.providerIds?['Tmdb'];
        if (tmdbId != null && other != null) continue;
        if (p.name?.toLowerCase() == lower) return p;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// The intro and outro markers for an item, from Jellyfin's media segments —
  /// what the Intro Skipper plugin (and any other segment provider) writes.
  ///
  /// Returns empty when the server has no segments for the item, or is too old
  /// to have the endpoint at all: the player then simply never offers to skip,
  /// rather than failing playback over a missing nicety.
  Future<List<MediaSegmentDto>> mediaSegments(String itemId) async {
    try {
      final res = await client.getMediaSegmentsApi().getItemSegments(
        itemId: itemId,
        includeSegmentTypes: const [
          MediaSegmentType.intro,
          MediaSegmentType.outro,
        ],
      );
      return res.data?.items?.toList() ?? const <MediaSegmentDto>[];
    } catch (_) {
      return const <MediaSegmentDto>[];
    }
  }

  /// The episode that follows [episode] in its series (next in the same season,
  /// or the first of the next season). Returns null for the series finale or a
  /// non-episode item.
  Future<BaseItemDto?> nextEpisode(BaseItemDto episode) async {
    final seriesId = episode.seriesId;
    final epId = episode.id;
    if (seriesId == null || epId == null) return null;
    final res = await client.getTvShowsApi().getEpisodes(
      seriesId: seriesId,
      userId: _userId,
      adjacentTo: epId,
      fields: const [ItemFields.overview, ItemFields.mediaStreams],
    );
    final eps = res.data?.items?.toList() ?? const <BaseItemDto>[];
    final idx = eps.indexWhere((e) => e.id == epId);
    if (idx >= 0 && idx + 1 < eps.length) return eps[idx + 1];
    return null;
  }

  /// The episode a "Play"/"Resume" press on a series should open: the show's
  /// Next Up (the in-progress episode, else the next unwatched, else — for a
  /// never-watched series — the first episode). A series itself has no media
  /// source, so handing its id to the player makes the server 500 and the
  /// screen go black; callers must resolve to a real episode first.
  ///
  /// Non-series items are returned unchanged. Returns null only if the series
  /// genuinely has no episodes. The returned episode carries userData (for the
  /// resume position) and mediaStreams (for display-fps matching).
  Future<BaseItemDto?> resolveEpisodeToPlay(BaseItemDto item) async {
    if (item.type != BaseItemKind.series) return item;
    final seriesId = item.id;
    if (seriesId == null) return null;
    const fields = [ItemFields.overview, ItemFields.mediaStreams];
    try {
      final nextUp = await client.getTvShowsApi().getNextUp(
        seriesId: seriesId,
        userId: _userId,
        fields: fields,
        enableUserData: true,
        limit: 1,
      );
      final up = nextUp.data?.items?.toList() ?? const <BaseItemDto>[];
      if (up.isNotEmpty) return up.first;
    } catch (_) {
      // Fall through to the first-episode fallback below.
    }
    // No Next Up (server config can suppress it) — fall back to the very first
    // episode so Play always does something.
    final eps = await client.getTvShowsApi().getEpisodes(
      seriesId: seriesId,
      userId: _userId,
      limit: 1,
      fields: fields,
      enableUserData: true,
    );
    final first = eps.data?.items?.toList() ?? const <BaseItemDto>[];
    return first.isNotEmpty ? first.first : null;
  }

  /// Build a direct-play stream URL for an item. mpv (media_kit) plays the
  /// original file over HTTP; `static=true` asks the server not to transcode.
  /// [playSessionId] ties the byte stream to the reported play session so the
  /// server's "Now Playing" entry matches (and clears on stop).
  String streamUrl(
    String itemId, {
    String? mediaSourceId,
    String? playSessionId,
  }) {
    final params = <String, String>{
      'static': 'true',
      'mediaSourceId': mediaSourceId ?? itemId,
      'playSessionId': ?playSessionId,
      'api_key': ?_token,
    };
    final query = params.entries.map((e) => '${e.key}=${e.value}').join('&');
    return '$_baseUrl/Videos/$itemId/stream?$query';
  }

  static int _ticks(Duration d) => d.inMicroseconds * 10;

  /// Ask the server to open a play session for [itemId] (GET
  /// /Items/{id}/PlaybackInfo). Returns the server-issued PlaySessionId and the
  /// real MediaSourceId, which must be threaded through the stream URL and every
  /// playback report so start/progress/stopped are stitched into one session
  /// (and the "Now Playing" entry clears on stop). Falls back to the item id as
  /// the source and a null session if the call fails.
  Future<PlaybackSession> openPlaybackSession(String itemId) async {
    try {
      final res = await client.getMediaInfoApi().getPlaybackInfo(
        itemId: itemId,
        userId: _userId,
      );
      final data = res.data;
      final sources = data?.mediaSources;
      final source = (sources != null && sources.isNotEmpty)
          ? sources.first
          : null;
      double? fps;
      for (final s in source?.mediaStreams ?? const []) {
        if (s.type == MediaStreamType.video) {
          fps = s.realFrameRate ?? s.averageFrameRate;
          break;
        }
      }
      return PlaybackSession(
        playSessionId: data?.playSessionId,
        mediaSourceId: source?.id ?? itemId,
        frameRate: fps,
      );
    } catch (_) {
      return PlaybackSession(playSessionId: null, mediaSourceId: itemId);
    }
  }

  /// Tell Jellyfin playback of [itemId] started — registers a "now playing"
  /// session so the server (and the Vixeo plugin's live sync) track it, and
  /// begins recording watch history / resume position. Best-effort.
  Future<void> reportPlaybackStart(
    String itemId,
    Duration position, {
    String? playSessionId,
    String? mediaSourceId,
  }) async {
    try {
      await client.getPlaystateApi().reportPlaybackStart(
        playbackStartInfo: PlaybackStartInfo(
          itemId: itemId,
          mediaSourceId: mediaSourceId ?? itemId,
          playSessionId: playSessionId,
          positionTicks: _ticks(position),
          canSeek: true,
          playMethod: PlayMethod.directPlay,
        ),
      );
    } catch (_) {}
  }

  /// Report the current playback position (and pause state). Called on a timer
  /// and on pause/resume/seek so Jellyfin's resume point stays current.
  Future<void> reportPlaybackProgress(
    String itemId,
    Duration position, {
    required bool isPaused,
    String? playSessionId,
    String? mediaSourceId,
  }) async {
    try {
      await client.getPlaystateApi().reportPlaybackProgress(
        playbackProgressInfo: PlaybackProgressInfo(
          itemId: itemId,
          mediaSourceId: mediaSourceId ?? itemId,
          playSessionId: playSessionId,
          positionTicks: _ticks(position),
          isPaused: isPaused,
          canSeek: true,
          playMethod: PlayMethod.directPlay,
        ),
      );
    } catch (_) {}
  }

  /// Mark [itemId] fully watched for the current user (POST /UserPlayedItems).
  /// Deterministic — unlike position-based reporting it doesn't depend on the
  /// player's final position (which can reset to 0 on completion), so it's what
  /// we call when a title plays through to the end. Best-effort.
  Future<void> markPlayed(String itemId) async {
    try {
      await client.getPlaystateApi().markPlayedItem(
        itemId: itemId,
        userId: _userId,
      );
    } catch (_) {}
  }

  /// Set [itemId]'s watched state for the current user, both ways — the
  /// detail page's Watched toggle. Unlike [markPlayed] this one throws, so the
  /// caller can roll its optimistic state back when the server refuses.
  /// Marking a season or series played cascades to its children server-side.
  Future<void> setPlayed(String itemId, bool played) async {
    final api = client.getPlaystateApi();
    if (played) {
      await api.markPlayedItem(itemId: itemId, userId: _userId);
    } else {
      await api.markUnplayedItem(itemId: itemId, userId: _userId);
    }
  }

  /// Report that playback stopped at [position] — this is what commits the
  /// final resume point / watched state to Jellyfin. Best-effort.
  Future<void> reportPlaybackStopped(
    String itemId,
    Duration position, {
    String? playSessionId,
    String? mediaSourceId,
  }) async {
    try {
      await client.getPlaystateApi().reportPlaybackStopped(
        playbackStopInfo: PlaybackStopInfo(
          itemId: itemId,
          mediaSourceId: mediaSourceId ?? itemId,
          playSessionId: playSessionId,
          positionTicks: _ticks(position),
        ),
      );
    } catch (_) {}
  }

  /// The item's trickplay manifest: media source id → thumbnail width → tile
  /// layout. Empty when the server hasn't generated any (trickplay is a
  /// per-library option and runs as a scheduled task).
  Future<Map<String, Map<String, TrickplayInfoDto>>> trickplay(
    String itemId,
  ) async {
    final res = await client.getItemsApi().getItems(
      userId: _userId,
      ids: [itemId],
      fields: const [ItemFields.trickplay],
    );
    final items = res.data?.items?.toList() ?? const <BaseItemDto>[];
    return items.isEmpty ? const {} : (items.first.trickplay ?? const {});
  }

  /// Headers for media the server won't hand out on a URL token alone.
  /// Jellyfin 12 rejects `api_key` in the query for trickplay tiles (401) and
  /// only takes the token in the Authorization header.
  Map<String, String> get authHeaders => {
    if (_token != null) 'Authorization': 'MediaBrowser Token="$_token"',
  };

  /// One trickplay tile: a JPEG grid of `tileWidth × tileHeight` thumbnails,
  /// each [width] pixels wide, taken every `interval` ms. Tile [index] holds
  /// thumbnails `index * tileWidth * tileHeight` onward, left to right then
  /// top to bottom. Unlike item images these need the token, sent with
  /// [authHeaders].
  String trickplayTileUrl(
    String itemId, {
    required int width,
    required int index,
    String? mediaSourceId,
  }) {
    final params = <String, String>{'mediaSourceId': ?mediaSourceId};
    final query = params.entries.map((e) => '${e.key}=${e.value}').join('&');
    return '$_baseUrl/Videos/$itemId/Trickplay/$width/$index.jpg?$query';
  }

  /// Build a public image URL for an item (image endpoints don't need a token).
  String imageUrl(
    String itemId, {
    String type = 'Primary',
    String? tag,
    int? maxWidth,
    int? maxHeight,
    // Jellyfin re-encodes as JPEG; 90 leaves visible compression grain in flat
    // areas (skies, walls) on large images. 95 clears most of it for little
    // extra size.
    int quality = 95,
  }) {
    final params = <String, String>{'quality': '$quality'};
    if (tag != null) params['tag'] = tag;
    if (maxWidth != null) params['maxWidth'] = '$maxWidth';
    if (maxHeight != null) params['maxHeight'] = '$maxHeight';
    final query = params.entries.map((e) => '${e.key}=${e.value}').join('&');
    return '$_baseUrl/Items/$itemId/Images/$type?$query';
  }

  static String _normalize(String url) {
    var u = url.trim();
    if (u.endsWith('/')) u = u.substring(0, u.length - 1);
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'http://$u';
    }
    return u;
  }
}
