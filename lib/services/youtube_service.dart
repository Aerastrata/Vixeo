import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

/// A resolved stream url with the moment it was resolved, so stale entries
/// (YouTube's signed urls expire after a while) can be dropped on read.
class _CachedStream {
  _CachedStream(this.url) : resolvedAt = DateTime.now();
  final String url;
  final DateTime resolvedAt;
}

/// How long a resolved stream url stays good in the cache. Comfortably covers
/// a browsing session (revisiting an already-seen item replays instantly)
/// while staying well inside the window before YouTube's signed urls go stale.
const _cacheTtl = Duration(minutes: 8);

final youtubeServiceProvider = Provider<YoutubeService>((ref) {
  final service = YoutubeService();
  ref.onDispose(service.dispose);
  return service;
});

/// Resolves YouTube trailers into directly-playable stream urls.
///
/// This used to go through a Piped instance. Piped is dead — YouTube blocks the
/// public instances' server IPs, so `/streams` and `/search` both fail at the
/// connection and *every* trailer silently came back as "none available",
/// whichever instance you pointed it at. Extraction now happens in-process
/// (youtube_explode_dart), from the TV's own IP: nothing to host, nothing to
/// configure in Settings, and no shared server to get blocked on your behalf.
class YoutubeService {
  /// One client for the app's lifetime — it keeps a warm HTTP client and the
  /// cached player/JS state that makes the second lookup much cheaper than the
  /// first. Rebuilding it per request threw that away every time.
  ///
  final YoutubeExplode _yt = YoutubeExplode();

  /// Resolved stream urls keyed by the request (explicit trailer url when
  /// present, else the search query). Keyed by request rather than by any
  /// carousel position, so it works regardless of navigation order: skip five
  /// posters, jump to another row, come back — every item you've already
  /// landed on replays instantly instead of paying another slow extraction.
  final Map<String, _CachedStream> _cache = {};

  void dispose() => _yt.close();

  /// Resolve a playable trailer url. Prefers an explicit YouTube [trailerUrl]
  /// (from Jellyfin's RemoteTrailers, or Seerr's relatedVideos); otherwise
  /// searches for [searchQuery] (e.g. `title year trailer`) and walks the
  /// ranked results until one actually yields a playable stream.
  ///
  /// Every candidate is tried in its own isolated try/catch: a video that's
  /// deleted, private, region-blocked or age-gated *throws* rather than coming
  /// back empty, and one bad candidate must only ever knock itself out of the
  /// running. An earlier version let that exception escape the candidate loop,
  /// which silently abandoned the whole resolution — search fallback included —
  /// on the very first failure. That was the real cause behind "this item
  /// definitely has a trailer, but nothing plays".
  ///
  /// Returns null when nothing usable is found.
  Future<String?> resolveTrailer({
    String? trailerUrl,
    String? searchQuery,
  }) async {
    final cacheKey = trailerUrl ?? searchQuery;
    if (cacheKey != null) {
      final hit = _cache[cacheKey];
      if (hit != null) {
        if (DateTime.now().difference(hit.resolvedAt) < _cacheTtl) {
          return hit.url;
        }
        _cache.remove(cacheKey); // expired — fall through and re-resolve
      }
    }

    final url = await _resolve(
      trailerUrl: trailerUrl,
      searchQuery: searchQuery,
    );
    if (url != null && cacheKey != null) _cache[cacheKey] = _CachedStream(url);
    return url;
  }

  Future<String?> _resolve({String? trailerUrl, String? searchQuery}) async {
    final explicitId = trailerUrl != null ? _videoIdFromUrl(trailerUrl) : null;
    if (explicitId != null) {
      final url = await _tryCandidate(explicitId);
      if (url != null) return url;
      debugPrint(
        '[YouTube] explicit trailer $explicitId unusable, falling back to search',
      );
    }

    if (searchQuery == null || searchQuery.trim().isEmpty) return null;
    List<String> candidates;
    try {
      candidates = await _searchVideoIds(searchQuery);
    } catch (e) {
      debugPrint('[YouTube] search failed for "$searchQuery": $e');
      return null;
    }
    if (candidates.isEmpty) {
      debugPrint('[YouTube] no video found for "$searchQuery"');
      return null;
    }

    // Probe the top candidates concurrently and return the first that actually
    // resolves — not the highest-ranked. A single dead/blocked/slow video can
    // eat the full request timeout, and animated titles (whose generic names
    // surface lots of clips/blocked uploads) routinely have several duds near
    // the top; awaiting them in strict preference order lets one slow dud block
    // a lower-ranked candidate that already succeeded, which was the bulk of
    // the wait. Racing them instead returns as soon as any one lands, at the
    // cost of the *fastest* working probe rather than the slowest dud.
    return _firstWorkingCandidate(candidates.take(3));
  }

  /// Resolves [ids] concurrently and completes with the first url that works,
  /// or null once every probe has failed.
  Future<String?> _firstWorkingCandidate(Iterable<String> ids) {
    final completer = Completer<String?>();
    var pending = 0;
    for (final id in ids) {
      pending++;
      _tryCandidate(id).then((url) {
        if (completer.isCompleted) return;
        if (url != null) {
          completer.complete(url);
        } else if (--pending == 0) {
          completer.complete(null);
        }
      });
    }
    if (pending == 0) return Future.value(null);
    return completer.future;
  }

  /// Resolves a single candidate, absorbing *any* failure — a thrown exception
  /// (deleted, private, age-gated, region-blocked, network hiccup) as much as a
  /// clean empty result — as just "this candidate doesn't work".
  Future<String?> _tryCandidate(String videoId) async {
    try {
      final manifest = await _yt.videos.streamsClient.getManifest(videoId);
      return _bestStreamUrl(manifest);
    } catch (e) {
      debugPrint('[YouTube] candidate $videoId unusable: $e');
      return null;
    }
  }

  /// Pick one url the player can open directly, which means it has to carry
  /// audio *and* video in a single stream — neither player here can take two
  /// urls, and YouTube serves everything above 360p as separate video-only and
  /// audio-only tracks.
  ///
  /// **This is why trailers are 360p, and it isn't fixable from here.**
  /// Measured on the device against the live API: the adaptive ladder is there
  /// (2160p down), but every one of those urls — video-only *and* audio-only —
  /// answers 403. That gate is not the `n` signature challenge, which was the
  /// obvious suspect: a QuickJS engine was embedded and yt-dlp's EJS solver ran
  /// in it successfully, and the 403s did not move (the solver was in fact
  /// never even called, because the client that returns working streams doesn't
  /// use signature challenges at all). What's being asked for is a proof-of-
  /// origin token, which means running YouTube's attestation — well beyond a
  /// JS engine. The single progressive muxed rendition is the one stream served
  /// without one, and YouTube caps those at 360p30. Don't re-try the solver
  /// route; it cost 3.4MB of APK and changed nothing.
  ///
  /// HLS is tried first anyway: a video that exposes a muxed HLS variant gets
  /// the full quality ladder for free. In practice the clients that return an
  /// HLS manifest are the same ones whose urls 403, so this rarely fires — but
  /// it costs nothing and is the path that improves if that ever changes. Note
  /// it filters to [HlsMuxedStreamInfo], not all of `manifest.hls`, which also
  /// holds video-only and audio-only variants that would play silently or not
  /// at all.
  static String? _bestStreamUrl(StreamManifest manifest) {
    final hlsMuxed = manifest.hls.whereType<HlsMuxedStreamInfo>().toList();
    if (hlsMuxed.isNotEmpty) {
      hlsMuxed.sort(
        (a, b) => b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond),
      );
      debugPrint('[YouTube] HLS muxed ${hlsMuxed.first.qualityLabel}');
      return hlsMuxed.first.url.toString();
    }
    final muxed = manifest.muxed.toList();
    if (muxed.isNotEmpty) {
      muxed.sort(
        (a, b) => b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond),
      );
      debugPrint('[YouTube] progressive muxed ${muxed.first.qualityLabel}');
      return muxed.first.url.toString();
    }
    return null;
  }

  /// Bare title search is noisy — fan edits, reaction videos, full
  /// episodes/movies, and clips regularly outrank (or replace) the actual
  /// trailer, which is the biggest source of "wrong video" trailer failures.
  /// Rotten Tomatoes' family of trailer channels (Trailers, Classic Trailers,
  /// TV, Coming Soon, Indie, Family — all re-uploads under the Movieclips
  /// network) is a single, consistently-formatted source of genuine trailers
  /// that covers roughly three quarters of a typical library, new releases
  /// and classics alike. Prefer the first proper trailer upload from that
  /// family; fall back to the plain top search result otherwise.
  /// Returns candidate video ids in preference order — Rotten Tomatoes-family
  /// trailer uploads first, then the rest of the ranked results — so callers
  /// can fall through to the next candidate if the top pick's lookup fails.
  Future<List<String>> _searchVideoIds(String query) async {
    final results = await _yt.search.search(query);

    final dubbed = <String>[]; // explicit English-dub trailers — top priority
    final preferred = <String>[]; // Rotten Tomatoes-family genuine trailers
    final rest = <String>[]; // everything else that isn't a foreign/subbed cut
    final seen = <String>{};
    for (final video in results) {
      final id = video.id.value;
      if (id.isEmpty || !seen.add(id)) continue;

      final uploader = video.author.toLowerCase();
      final title = video.title.toLowerCase();

      // English audio is a hard requirement. Anime especially carries both a
      // subtitled and an English-dub trailer on YouTube: the subbed cut is in
      // the original language and burns subtitles straight into the frame —
      // often right over the letterbox bar, which is exactly what threw the
      // bar scan on Jujutsu Kaisen 0. Drop any candidate whose title marks it
      // as a subtitled or non-English-dubbed cut outright, so a foreign/subbed
      // trailer can never be chosen even when it outranks the dub.
      if (_looksForeignOrSubbed(title)) continue;

      if (_looksEnglishDub(title)) {
        dubbed.add(id);
      } else if (uploader.contains('rotten tomatoes') &&
          title.contains('trailer')) {
        preferred.add(id);
      } else {
        rest.add(id);
      }
    }
    return [...dubbed, ...preferred, ...rest];
  }

  /// Whether a search-result title marks it as an English-dub trailer, which
  /// takes priority so anime with both a sub and a dub upload resolves to the
  /// dub. Matches "english dub"/"eng dub" and a bare "dub"/"dubbed" (already
  /// past the foreign filter, so a bare "dub" here means an English dub).
  static bool _looksEnglishDub(String title) => _englishDubRe.hasMatch(title);

  /// Whether a title marks a trailer as a subtitled or non-English-dubbed cut
  /// (original-language audio, usually with burned-in subs). Word-boundaried
  /// so "sub" only matches the standalone token, never words like "submarine".
  static bool _looksForeignOrSubbed(String title) =>
      _foreignSubRe.hasMatch(title);

  static final _englishDubRe = RegExp(
    r'\b(english dub|eng dub|dubbed in english|dub|dubbed)\b',
  );

  // Common subtitled / foreign-dub language markers. English dubs are handled
  // separately above, so "dubbed"/"dub" is deliberately absent here.
  static final _foreignSubRe = RegExp(
    r'\b(sub|subbed|subtitled|subtitulado|legendado|vostfr|vostf|castellano|espanol|español|latino|doblado|dublado|deutsch|german|francais|français|italiano|napisy|türkçe|turkce|hindi|dublagem)\b',
  );

  /// Pull the 11-char YouTube id out of any of the common url shapes:
  /// watch?v=ID, youtu.be/ID, or /embed/ID.
  static String? _videoIdFromUrl(String raw) {
    var input = raw.trim();
    if (input.startsWith('/')) input = 'https://youtube.com$input';
    final uri = Uri.tryParse(input);
    if (uri == null) return null;

    final v = uri.queryParameters['v'];
    if (v != null && v.isNotEmpty) return v;

    if (uri.host.contains('youtu.be') && uri.pathSegments.isNotEmpty) {
      return uri.pathSegments.first;
    }

    final segments = uri.pathSegments;
    final embedIdx = segments.indexOf('embed');
    if (embedIdx != -1 && embedIdx + 1 < segments.length) {
      return segments[embedIdx + 1];
    }
    return null;
  }
}
