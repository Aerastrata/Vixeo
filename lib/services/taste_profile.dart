import 'package:jellyfin_dart/jellyfin_dart.dart';

import 'jellyfin_service.dart';

/// A per-account content-taste profile built from the user's ratings and
/// watch history: a signed weight per genre, positive for "watch more like
/// this", negative for "avoid". Powers the personalized "% Match" badge in
/// `MediaMeta` — see [TasteProfileService.build].
class TasteProfile {
  const TasteProfile({required this.genreWeight, required this.signalCount});

  /// Genre → average signed weight of the rated/watched items that carried
  /// it (see [TasteProfileService] for the per-tier weights). Averaged, not
  /// summed, so a heavily-watched genre like Action doesn't grow without
  /// bound just from library size.
  final Map<String, double> genreWeight;

  /// How many rated/watched titles fed the profile. A brand-new account has
  /// none, so `MediaMeta` fades personalization in as this grows rather than
  /// letting a single rating swing every badge.
  final int signalCount;

  static const empty = TasteProfile(genreWeight: {}, signalCount: 0);

  /// The average weight across [genres] the profile has an opinion on —
  /// averaged so a five-genre title doesn't outscore a one-genre title
  /// purely by carrying more tags. 0 when none of [genres] appear in the
  /// profile at all (no opinion either way, not "neutral").
  double affinityFor(Iterable<String> genres) {
    var sum = 0.0;
    var hits = 0;
    for (final g in genres) {
      final w = genreWeight[g];
      if (w != null) {
        sum += w;
        hits++;
      }
    }
    return hits == 0 ? 0 : sum / hits;
  }
}

/// Builds [TasteProfile] from the account's Jellyfin ratings and watch
/// history. Loved and Liked both send a plain Jellyfin "like" (there is no
/// server-side third tier — see [JellyfinService.setRating]), so the two are
/// told apart here using [lovedIds] (the local set from `LovedItemsStore`)
/// and Loved is weighted well above Liked: that is the entire reason the
/// Loved tier exists rather than just being a second way to Like something.
abstract final class TasteProfileService {
  static const _lovedWeight = 4.0;
  static const _likedWeight = 2.0;
  static const _dislikedWeight = -3.0;

  /// Finishing something is a weaker, implicit signal than rating it —
  /// almost everything watched never gets an explicit rating, so this is
  /// what keeps the profile from being built out of just the handful of
  /// titles someone bothered to rate.
  static const _watchedWeight = 1.0;

  static Future<TasteProfile> build(
    JellyfinService jellyfin,
    Set<String> lovedIds,
  ) async {
    final results = await Future.wait([
      jellyfin.getRatedItems(likes: true),
      jellyfin.getRatedItems(likes: false),
      jellyfin.getWatchedItems(),
    ]);
    final liked = results[0];
    final disliked = results[1];
    final watched = results[2];
    final rated = {
      for (final i in liked)
        if (i.id != null) i.id!,
      for (final i in disliked)
        if (i.id != null) i.id!,
    };

    final sum = <String, double>{};
    final count = <String, int>{};
    var signals = 0;

    void apply(BaseItemDto item, double w) {
      final genres = item.genres ?? const <String>[];
      if (genres.isEmpty) return;
      signals++;
      for (final g in genres) {
        sum[g] = (sum[g] ?? 0) + w;
        count[g] = (count[g] ?? 0) + 1;
      }
    }

    for (final item in liked) {
      final loved = item.id != null && lovedIds.contains(item.id);
      apply(item, loved ? _lovedWeight : _likedWeight);
    }
    for (final item in disliked) {
      apply(item, _dislikedWeight);
    }
    for (final item in watched) {
      if (!rated.contains(item.id)) apply(item, _watchedWeight);
    }

    final weight = <String, double>{
      for (final g in sum.keys) g: sum[g]! / count[g]!,
    };
    return TasteProfile(genreWeight: weight, signalCount: signals);
  }
}
