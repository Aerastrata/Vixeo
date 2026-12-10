import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/auth/auth_controller.dart';
import 'jellyfin_service.dart';
import 'vixeo_config_service.dart';

/// Aggregated ratings for a title, served by the companion plugin's
/// `/Vixeo/Ratings` endpoint (MDBList upstream, cached server-side). Every score
/// is nullable — a source simply may not carry a given title.
class VixeoRatings {
  const VixeoRatings({
    this.imdb,
    this.tmdb,
    this.rottenTomatoes,
    this.rottenTomatoesAudience,
    this.metacritic,
    this.letterboxd,
    this.trakt,
  });

  final double? imdb;
  final double? tmdb;
  final double? rottenTomatoes;
  final double? rottenTomatoesAudience;
  final double? metacritic;
  final double? letterboxd;
  final double? trakt;

  static const empty = VixeoRatings();

  /// True when no source returned a score, so callers can skip rendering.
  bool get isEmpty =>
      imdb == null &&
      tmdb == null &&
      rottenTomatoes == null &&
      rottenTomatoesAudience == null &&
      metacritic == null &&
      letterboxd == null &&
      trakt == null;

  static double? _num(dynamic v) => v is num ? v.toDouble() : null;

  factory VixeoRatings.fromJson(Map<String, dynamic> json) => VixeoRatings(
    imdb: _num(json['imdb']),
    tmdb: _num(json['tmdb']),
    rottenTomatoes: _num(json['rottenTomatoes']),
    rottenTomatoesAudience: _num(json['rottenTomatoesAudience']),
    metacritic: _num(json['metacritic']),
    letterboxd: _num(json['letterboxd']),
    trakt: _num(json['trakt']),
  );
}

/// Reads aggregated ratings from the companion plugin. Only meaningful when the
/// server advertises `ratingsProxy`; otherwise callers get [VixeoRatings.empty].
class VixeoRatingsService {
  VixeoRatingsService(this._ref);

  final Ref _ref;

  JellyfinService get _jf => _ref.read(jellyfinServiceProvider);

  Dio? _dio() {
    final base = _jf.baseUrl;
    final token = _jf.token;
    if (base == null || token == null) return null;
    return Dio(
      BaseOptions(
        baseUrl: base,
        headers: {'Authorization': 'MediaBrowser Token="$token"'},
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 8),
      ),
    );
  }

  /// Ratings for a TMDB id. [mediaType] is `movie` or `tv`. Returns
  /// [VixeoRatings.empty] when the proxy is off, the title has none (204), or
  /// the lookup fails — ratings are strictly decorative, never blocking.
  Future<VixeoRatings> get(String mediaType, int tmdbId) async {
    final dio = _dio();
    if (dio == null) return VixeoRatings.empty;
    try {
      final res = await dio.get<Map<String, dynamic>>(
        '/Vixeo/Ratings/$mediaType/$tmdbId',
      );
      final data = res.data;
      if (res.statusCode == 204 || data == null) return VixeoRatings.empty;
      return VixeoRatings.fromJson(data);
    } catch (_) {
      return VixeoRatings.empty;
    }
  }
}

final vixeoRatingsServiceProvider = Provider<VixeoRatingsService>(
  (ref) => VixeoRatingsService(ref),
);

/// Ratings for a single ((mediaType, tmdbId)) title, gated on the server
/// advertising `ratingsProxy`. Cached for the session (not autodisposed): a
/// title's ratings never change, so once fetched they're instant on every
/// revisit, and a [prefetchVixeoRatings] warm survives until its detail page
/// mounts — that's what lets scores be ready on first paint instead of popping
/// in. `ref.watch` on the config means a title warmed before discovery resolves
/// self-heals once `ratingsProxy` is known.
final vixeoRatingsProvider =
    FutureProvider.family<VixeoRatings, ({String mediaType, int tmdbId})>((
      ref,
      key,
    ) async {
      final ratingsOn =
          ref.watch(vixeoServerConfigProvider).asData?.value.ratingsProxy ??
          false;
      if (!ratingsOn) return VixeoRatings.empty;
      return ref
          .read(vixeoRatingsServiceProvider)
          .get(key.mediaType, key.tmdbId);
    });

/// Kicks off a ratings fetch ahead of navigation so a title's scores are warm
/// (and, with the session cache above, still there) by the time its detail page
/// opens. A no-op when already cached. Only useful where the TMDB id is known
/// before the detail loads — i.e. Discover titles.
void prefetchVixeoRatings(
  WidgetRef ref, {
  required String mediaType,
  required int tmdbId,
}) {
  ref.read(vixeoRatingsProvider((mediaType: mediaType, tmdbId: tmdbId)));
}
