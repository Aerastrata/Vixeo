import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../features/auth/auth_controller.dart';
import '../features/discover/discover_item.dart';
import 'youtube_service.dart';
import 'seerr_service.dart';

/// The single place that answers "what should this title's trailer play?".
///
/// There are three sources, and they are not interchangeable, so they're tried
/// in a fixed order of quality:
///
/// 1. **A local trailer file** — an extra on disk beside the media, scanned
///    into the library as a real item. Streams straight off Jellyfin: no
///    third-party instance in the path, no extraction step, no chance of
///    landing on the wrong video. Always preferred when one exists.
/// 2. **A remote trailer** — the YouTube link TMDB handed the server, stored on
///    a library item as `RemoteTrailers` or, for a title that isn't in the
///    library at all, read from Seerr's `relatedVideos`. Jellyfin can't serve
///    these (it only ever stored the url), so they're extracted from YouTube
///    on this device. Still an *exact* video id, which is the part that
///    matters — resolving a known id is far more reliable than guessing from
///    a title.
/// 3. **A title search** — the last resort, and the only path that can pick the
///    wrong video. Everything above exists to avoid reaching it.
class TrailerService {
  TrailerService(this._ref);

  final Ref _ref;

  /// The trailer for a Jellyfin library item: local file, else its
  /// RemoteTrailers link, else a search. Null when nothing resolves.
  Future<String?> forLibraryItem(BaseItemDto item) async {
    final itemId = item.id;
    if (itemId != null) {
      final local = await _ref
          .read(jellyfinServiceProvider)
          .localTrailerUrl(itemId, knownCount: item.localTrailerCount);
      if (local != null) {
        debugPrint('[Trailer] ${item.name}: local file $local');
        return local;
      }
    }
    final remote = _firstRemoteTrailer(item);
    debugPrint(
      '[Trailer] ${item.name}: no local file, '
      '${remote == null ? 'no RemoteTrailers either — searching' : 'RemoteTrailers $remote'}',
    );
    return _remote(
      trailerUrl: remote,
      title: item.name ?? '',
      year: item.productionYear,
    );
  }

  /// The trailer for a Discover/request title. Titles Seerr reports as already
  /// in the library still get the local-file check first — a request row and a
  /// library row showing the same film should not behave differently.
  Future<String?> forDiscoverItem(DiscoverItem item) async {
    final jellyfinId = item.jellyfinMediaId;
    if (jellyfinId != null) {
      // Count unknown here (this came from Seerr, not a Jellyfin DTO), so the
      // lookup runs and simply comes back empty for the common no-extras case.
      final local = await _ref
          .read(jellyfinServiceProvider)
          .localTrailerUrl(jellyfinId);
      if (local != null) return local;
    }
    final remote = await _ref
        .read(seerrServiceProvider)
        .trailerUrl(item.mediaType, item.tmdbId);
    debugPrint(
      '[Trailer] ${item.title}: '
      '${remote == null ? 'Seerr has no relatedVideos — searching' : 'Seerr relatedVideos $remote'}',
    );
    return _remote(trailerUrl: remote, title: item.title, year: item.year);
  }

  /// Hand an explicit YouTube url (when we have one) plus the search fallback
  /// to the resolver in a single call — it already prefers the explicit id and
  /// only falls through to the query if that video turns out to be unusable.
  Future<String?> _remote({
    required String? trailerUrl,
    required String title,
    required int? year,
  }) {
    final query = '$title${year != null ? ' $year' : ''} trailer';
    return _ref
        .read(youtubeServiceProvider)
        .resolveTrailer(trailerUrl: trailerUrl, searchQuery: query);
  }

  /// The first RemoteTrailers entry that actually carries a url. Entries with a
  /// name but no url do occur (a half-written NFO will do it), and taking
  /// `.first` blindly turned those into "this title has no trailer".
  static String? _firstRemoteTrailer(BaseItemDto item) {
    for (final t in item.remoteTrailers ?? const <MediaUrl>[]) {
      final url = t.url;
      if (url != null && url.isNotEmpty) return url;
    }
    return null;
  }
}

final trailerServiceProvider = Provider<TrailerService>(
  (ref) => TrailerService(ref),
);
