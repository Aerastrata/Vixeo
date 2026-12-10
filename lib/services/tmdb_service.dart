import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/settings/api_keys_controller.dart';

/// Looks up TMDB "title treatment" (logo) artwork for a discover title, which
/// Jellyfin library items get from the server but Seerr/TMDB discover results
/// don't include. Movies/series only. The read-only TMDB v3 key comes from
/// [apiKeysProvider] (Settings → API Keys).
class TmdbService {
  TmdbService()
    : _dio = Dio(
        BaseOptions(
          baseUrl: 'https://api.themoviedb.org/3',
          connectTimeout: const Duration(seconds: 8),
          receiveTimeout: const Duration(seconds: 8),
        ),
      );

  final Dio _dio;

  /// The best logo image URL for [tmdbId] ([mediaType] = `movie`/`tv`), or null
  /// when TMDB has none (or no [apiKey] is set). Prefers an English (or
  /// language-neutral) PNG with the highest community vote.
  /// The best title-logo URL for a title, or null when there isn't a usable
  /// one. [allowSvg] widens the search to TMDB's SVG logos and, failing that,
  /// to any language — a caller that can render SVG (see `TitleLogo`) gets a
  /// logotype for far more titles than the PNG-only path finds.
  Future<String?> logoUrl(
    String mediaType,
    int tmdbId,
    String apiKey, {
    bool allowSvg = false,
  }) async {
    if (apiKey.isEmpty) return null;
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        '/$mediaType/$tmdbId/images',
        queryParameters: {
          'api_key': apiKey,
          // English + language-neutral logos, widening to every language when
          // the caller can take whatever it gets.
          'include_image_language': allowSvg ? 'en,null,xx' : 'en,null',
        },
      );
      final logos = res.data?['logos'];
      if (logos is! List || logos.isEmpty) return null;

      // Only PNG logos (they render through CachedNetworkImage; SVG would need a
      // separate path). Score: prefer an English match, then TMDB's community
      // vote. Titles with only SVG/foreign logos fall back to the text title.
      Map<dynamic, dynamic>? best;
      double bestScore = -1;
      for (final l in logos) {
        if (l is! Map) continue;
        final path = l['file_path']?.toString();
        if (path == null) continue;
        final isPng = path.toLowerCase().endsWith('.png');
        final isSvg = path.toLowerCase().endsWith('.svg');
        if (!isPng && !(allowSvg && isSvg)) continue;
        final isEn = l['iso_639_1'] == 'en';
        final vote = (l['vote_average'] is num)
            ? (l['vote_average'] as num).toDouble()
            : 0.0;
        // Raster first (cheaper to draw), then English, then TMDB's vote.
        final score = (isPng ? 1000 : 0) + (isEn ? 100 : 0) + vote;
        if (score > bestScore) {
          bestScore = score;
          best = l;
        }
      }
      final path = best?['file_path']?.toString();
      if (path == null || path.isEmpty) return null;
      // SVG has no rendition sizes on TMDB — it's served from `original`.
      final size = path.toLowerCase().endsWith('.svg') ? 'original' : 'w500';
      return 'https://image.tmdb.org/t/p/$size$path';
    } catch (_) {
      return null;
    }
  }

  /// The title's original language as TMDB records it (ISO 639-1, e.g. "ja"),
  /// or null when unknown or no key is set.
  Future<String?> originalLanguage(
    String mediaType,
    int tmdbId,
    String apiKey,
  ) async {
    if (apiKey.isEmpty) return null;
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        '/$mediaType/$tmdbId',
        queryParameters: {'api_key': apiKey},
      );
      final lang = res.data?['original_language']?.toString();
      return (lang == null || lang.isEmpty) ? null : lang;
    } catch (_) {
      return null;
    }
  }
}

final tmdbServiceProvider = Provider<TmdbService>((ref) => TmdbService());

/// Cached TMDB logo URL for a title (null while loading / when none exists or no
/// TMDB key is configured). Not autodisposed — a title's logo never changes, so
/// it's instant on revisit; `watch` on the key means it self-heals if the key is
/// added/changed in Settings.
final tmdbLogoProvider =
    FutureProvider.family<String?, ({String mediaType, int tmdbId})>((
      ref,
      key,
    ) async {
      final tmdbKey = ref.watch(apiKeysProvider).tmdb;
      if (tmdbKey.isEmpty) return null;
      return ref
          .read(tmdbServiceProvider)
          .logoUrl(key.mediaType, key.tmdbId, tmdbKey);
    });

/// As [tmdbLogoProvider], but taking SVG and any-language logos too. For
/// callers that render through [TitleLogo] and would rather have the real
/// logotype in another language than fall back to plain type.
final tmdbAnyLogoProvider =
    FutureProvider.family<String?, ({String mediaType, int tmdbId})>((
      ref,
      key,
    ) async {
      final tmdbKey = ref.watch(apiKeysProvider).tmdb;
      if (tmdbKey.isEmpty) return null;
      return ref
          .read(tmdbServiceProvider)
          .logoUrl(key.mediaType, key.tmdbId, tmdbKey, allowSvg: true);
    });
