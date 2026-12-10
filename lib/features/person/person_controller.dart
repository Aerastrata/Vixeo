import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../auth/auth_controller.dart';
import '../../services/seerr_service.dart';
import '../discover/discover_item.dart';

/// Who the person page is about. A library title's cast knows the Jellyfin
/// person id; a Discover title's cast knows the TMDB one. Either is enough:
/// the other side is looked up.
typedef PersonKey = ({String? jellyfinId, int? tmdbId, String name});

/// A title in the library this person is in.
class PersonLibraryCredit {
  const PersonLibraryCredit({
    required this.item,
    this.role,
    this.episodeCount,
    this.popularity,
    this.voteAverage,
    this.voteCount = 0,
  });

  final BaseItemDto item;

  /// TMDB's rating and how many votes it rests on, when Seerr matched it.
  final double? voteAverage;
  final int voteCount;
  final String? role;
  final int? episodeCount;

  /// Ranking score (see [_rank]) when Seerr matched it; null sorts after
  /// every match.
  final double? popularity;
}

/// One slide of the person page's backdrop, and the title it's from.
class PersonBackdrop {
  const PersonBackdrop({
    required this.url,
    required this.title,
    this.year,
    this.owned = false,
    this.jellyfinId,
    this.discover,
  });

  final String url;
  final String title;
  final int? year;

  /// What Select on the slide opens: the library title, or the Discover page
  /// for one that isn't in the library.
  final String? jellyfinId;
  final DiscoverItem? discover;

  /// Whether the title is in the library.
  final bool owned;
}

class PersonPageData {
  const PersonPageData({
    required this.name,
    this.biography,
    this.birthday,
    this.deathday,
    this.birthplace,
    this.department,
    this.jellyfinPersonId,
    this.jellyfinImageTag,
    this.tmdbProfilePath,
    this.backdrops = const [],
    this.library = const [],
    this.more = const [],
    this.movieCount = 0,
    this.seriesCount = 0,
    this.firstYear,
    this.upcomingCount = 0,
    this.watchedCount = 0,
    this.hasSeerr = false,
  });

  final String name;
  final String? biography;
  final DateTime? birthday;
  final DateTime? deathday;
  final String? birthplace;
  final String? department;

  final String? jellyfinPersonId;
  final String? jellyfinImageTag;
  final String? tmdbProfilePath;

  /// The pool the backdrop slideshow draws from: backdrops of their titles,
  /// best-known first (the page shows the first, then a random mix).
  final List<PersonBackdrop> backdrops;

  final List<PersonLibraryCredit> library;

  /// Their filmography that isn't in the library, best-known first — each one
  /// opens the Discover page, where it can be requested.
  final List<SeerrPersonCredit> more;

  final int movieCount;
  final int seriesCount;

  /// Year of the first credit that has been released.
  final int? firstYear;

  /// Credits dated in the future.
  final int upcomingCount;

  /// Library titles this user has finished.
  final int watchedCount;

  /// Whether the filmography came from Seerr at all. Without it the page is
  /// the library half alone.
  final bool hasSeerr;

  int get creditCount => movieCount + seriesCount;
}

/// TMDB genres that are someone being themselves rather than acting: talk
/// shows, news and reality TV.
const Set<int> _kSelfGenres = {10767, 10763, 10764};

final RegExp _kSelfRole = RegExp(
  r'^(self|himself|herself|themselves|themself)\b',
  caseSensitive: false,
);

/// TMDB biographies lifted from Wikipedia end on an attribution line that is
/// for the licence, not the reader.
final RegExp _kWikipediaTail = RegExp(
  r'\s*(Description above from the Wikipedia article|From Wikipedia, the free encyclopedia).*$',
  dotAll: true,
);

Future<T> _safe<T>(Future<T> Function() f, T fallback) async {
  try {
    return await f();
  } catch (_) {
    return fallback;
  }
}

String _key(String mediaType, Object id) => '$mediaType:$id';

/// How much a credit says about the person, for ordering their work.
///
/// Ranked on TMDB *vote count*, not popularity. Popularity is a trending score
/// that runs several times higher for a long-running series than for any
/// film, so ranked on it a single episode of The Simpsons led Stephen Root's
/// row and a soap opera led Michael B. Jordan's, ahead of Creed. Vote count
/// tracks how many people know the title and compares across films and shows.
/// Popularity still breaks ties and lifts the newest titles, which haven't had
/// time to collect votes.
///
/// A series is then weighted by how much of it they're in: full weight from
/// 20 episodes, falling off steeply below that, so a guest spot still appears,
/// just behind the work they're known for.
/// [_rank] for the page's Popular sort.
double personCreditRank(SeerrPersonCredit c) => _rank(c);

double _rank(SeerrPersonCredit c) {
  final base = c.voteCount + c.popularity * 4;
  if (c.item.mediaType != 'tv') return base;
  final eps = c.episodeCount;
  if (eps == null) return base * 0.2;
  final share = (eps / 20).clamp(0.0, 1.0);
  return base * share * math.sqrt(share);
}

String? _libraryKey(BaseItemDto item) {
  final tmdb = item.providerIds?['Tmdb'];
  if (tmdb == null || tmdb.isEmpty) return null;
  return switch (item.type) {
    BaseItemKind.movie => _key('movie', tmdb),
    BaseItemKind.series => _key('tv', tmdb),
    _ => null,
  };
}

/// One title can appear several times in TMDB's combined credits — a voice and
/// a live role in the same film, or a different character per season. They
/// are folded into one entry with the characters joined.
List<SeerrPersonCredit> _mergeCredits(List<SeerrPersonCredit> raw) {
  final byKey = <String, SeerrPersonCredit>{};
  final roles = <String, List<String>>{};
  for (final c in raw) {
    if (c.genreIds.any(_kSelfGenres.contains)) continue;
    final role = c.character;
    if (role != null && _kSelfRole.hasMatch(role)) continue;
    final k = _key(c.item.mediaType, c.item.tmdbId);
    final names = roles.putIfAbsent(k, () => []);
    if (role != null) {
      for (final part in role.split(RegExp(r'\s*/\s*'))) {
        if (part.isNotEmpty && !names.contains(part)) names.add(part);
      }
    }
    final prev = byKey[k];
    byKey[k] = prev == null
        ? c
        : SeerrPersonCredit(
            item: prev.item,
            popularity: prev.popularity > c.popularity
                ? prev.popularity
                : c.popularity,
            voteCount: prev.voteCount,
            episodeCount: (prev.episodeCount ?? 0) + (c.episodeCount ?? 0),
            genreIds: prev.genreIds,
          );
  }
  return [
    for (final e in byKey.entries)
      SeerrPersonCredit(
        item: e.value.item,
        character: roles[e.key]!.isEmpty ? null : roles[e.key]!.join(' / '),
        popularity: e.value.popularity,
        voteCount: e.value.voteCount,
        episodeCount: e.value.episodeCount == 0 ? null : e.value.episodeCount,
        genreIds: e.value.genreIds,
      ),
  ];
}

final personPageProvider = FutureProvider.autoDispose
    .family<PersonPageData, PersonKey>((ref, key) async {
      final jf = ref.read(jellyfinServiceProvider);
      final seerr = ref.read(seerrServiceProvider);
      final hasSeerr = ref.read(seerrAvailableProvider);

      final jfId = key.jellyfinId;
      final person = jfId != null
          ? await _safe<BaseItemDto?>(() => jf.getItem(jfId), null)
          : await jf.findPerson(key.name, tmdbId: key.tmdbId);
      final tmdbId =
          key.tmdbId ?? int.tryParse(person?.providerIds?['Tmdb'] ?? '');
      final useSeerr = hasSeerr && tmdbId != null;

      final personId = person?.id;
      final (items, profile, rawCredits) = await (
        personId != null
            ? jf.getPersonItems(personId)
            : Future<List<BaseItemDto>>.value(const []),
        useSeerr
            ? _safe<SeerrPerson?>(() => seerr.getPerson(tmdbId), null)
            : Future<SeerrPerson?>.value(null),
        useSeerr
            ? _safe(
                () => seerr.getPersonCredits(tmdbId),
                const <SeerrPersonCredit>[],
              )
            : Future<List<SeerrPersonCredit>>.value(const []),
      ).wait;

      final credits = _mergeCredits(rawCredits);
      final creditByKey = {
        for (final c in credits) _key(c.item.mediaType, c.item.tmdbId): c,
      };

      // The library half: Jellyfin's own index, topped up with anything Seerr
      // says is in the library under this person that the index doesn't credit
      // (guest spots, which Jellyfin keeps on the episode).
      final library = <BaseItemDto>[...items];
      final libraryIds = {for (final i in items) i.id};
      final libraryKeys = {for (final i in items) ?_libraryKey(i)};
      final missing = <String>[
        for (final c in credits)
          if (c.item.tag == DiscoverTag.available &&
              c.item.jellyfinMediaId != null &&
              !libraryIds.contains(c.item.jellyfinMediaId) &&
              !libraryKeys.contains(_key(c.item.mediaType, c.item.tmdbId)))
            c.item.jellyfinMediaId!,
      ];
      if (missing.isNotEmpty) {
        final extra = await jf.getItemsByIds(missing);
        for (final i in extra) {
          if (libraryIds.add(i.id)) library.add(i);
          final k = _libraryKey(i);
          if (k != null) libraryKeys.add(k);
        }
        // Seerr's id may point at a series the people index had under another
        // TMDB key; count it as owned by the Jellyfin id it named.
        for (final c in credits) {
          if (c.item.jellyfinMediaId != null &&
              libraryIds.contains(c.item.jellyfinMediaId)) {
            libraryKeys.add(_key(c.item.mediaType, c.item.tmdbId));
          }
        }
      }

      final libraryCredits = <PersonLibraryCredit>[
        for (final i in library)
          () {
            final c = creditByKey[_libraryKey(i)];
            return PersonLibraryCredit(
              item: i,
              role: c?.character,
              episodeCount: c?.episodeCount,
              popularity: c == null ? null : _rank(c),
              voteAverage: c?.item.voteAverage,
              voteCount: c?.voteCount ?? 0,
            );
          }(),
      ];
      libraryCredits.sort((a, b) {
        final pa = a.popularity, pb = b.popularity;
        if (pa != null && pb != null) return pb.compareTo(pa);
        if (pa != null) return -1;
        if (pb != null) return 1;
        final da = a.item.premiereDate, db = b.item.premiereDate;
        if (da == null || db == null) return 0;
        return db.compareTo(da);
      });

      final more = [
        for (final c in credits)
          if (!libraryKeys.contains(_key(c.item.mediaType, c.item.tmdbId)) &&
              c.item.posterPath != null)
            c,
      ]..sort((a, b) => _rank(b).compareTo(_rank(a)));

      final now = DateTime.now();
      // First role comes from films where there are any: a series credit is
      // dated by the *show's* first air date, not the person's episodes, so a
      // guest spot on a soap that began in 1970 made a man born in 1987 start
      // acting at minus seventeen. Nothing before their birth year counts.
      final born = (profile?.birthday ?? person?.premiereDate)?.year;
      int? firstYear;
      int? firstTvYear;
      var upcoming = 0;
      for (final c in credits) {
        final d = c.item.releaseDate;
        if (d == null) continue;
        if (d.isAfter(now)) {
          upcoming++;
          continue;
        }
        if (born != null && d.year < born) continue;
        if (c.item.mediaType == 'movie') {
          if (firstYear == null || d.year < firstYear) firstYear = d.year;
        } else if (firstTvYear == null || d.year < firstTvYear) {
          firstTvYear = d.year;
        }
      }
      firstYear ??= firstTvYear;
      if (credits.isEmpty) {
        for (final i in library) {
          final y = i.productionYear;
          if (y != null && (firstYear == null || y < firstYear)) firstYear = y;
        }
      }

      // The wall behind the header: backdrops of their best-known work,
      // ranked like the grids. A title in the library uses Jellyfin's own art
      // (local, and usually sharper); the rest come from TMDB at w1280.
      final backdrops = <PersonBackdrop>[];
      final seenBackdrop = <String>{};
      final libraryById = {for (final i in library) i.id: i};
      void addLibrary(BaseItemDto i) {
        final tags = i.backdropImageTags;
        final id = i.id;
        if (id == null || tags == null || tags.isEmpty) return;
        if (!seenBackdrop.add(_libraryKey(i) ?? id)) return;
        backdrops.add(
          PersonBackdrop(
            url: jf.imageUrl(
              id,
              type: 'Backdrop',
              tag: tags.first,
              maxWidth: 1280,
            ),
            title: i.name ?? '',
            year: i.productionYear,
            owned: true,
            jellyfinId: id,
          ),
        );
      }

      final byRank = [...credits]..sort((a, b) => _rank(b).compareTo(_rank(a)));
      for (final c in byRank) {
        if (backdrops.length >= 24) break;
        // Unreleased titles rarely have real stills yet.
        if (c.item.releaseDate?.isAfter(now) ?? false) continue;
        final owned = libraryById[c.item.jellyfinMediaId];
        if (owned != null && (owned.backdropImageTags?.isNotEmpty ?? false)) {
          seenBackdrop.add(_key(c.item.mediaType, c.item.tmdbId));
          addLibrary(owned);
          continue;
        }
        final url = c.item.backdropUrl(width: 1280);
        if (url == null) continue;
        if (!seenBackdrop.add(_key(c.item.mediaType, c.item.tmdbId))) continue;
        backdrops.add(
          PersonBackdrop(
            url: url,
            title: c.item.title,
            year: c.item.year,
            jellyfinId: c.item.jellyfinMediaId,
            discover: c.item,
          ),
        );
      }
      if (backdrops.length < 6) {
        for (final lc in libraryCredits) {
          if (backdrops.length >= 24) break;
          addLibrary(lc.item);
        }
      }

      final bio = (profile?.biography ?? person?.overview)
          ?.replaceAll(_kWikipediaTail, '')
          .trim();
      final locations = person?.productionLocations;

      return PersonPageData(
        name: profile?.name.isNotEmpty == true
            ? profile!.name
            : (person?.name ?? key.name),
        biography: (bio == null || bio.isEmpty) ? null : bio,
        birthday: profile?.birthday ?? person?.premiereDate,
        deathday: profile?.deathday ?? person?.endDate,
        birthplace:
            profile?.placeOfBirth ??
            ((locations != null && locations.isNotEmpty)
                ? locations.first
                : null),
        department: profile?.knownForDepartment,
        jellyfinPersonId: person?.id,
        jellyfinImageTag: person?.imageTags?['Primary'],
        tmdbProfilePath: profile?.profilePath,
        backdrops: backdrops,
        library: libraryCredits,
        more: more,
        movieCount: credits.isEmpty
            ? library.where((i) => i.type == BaseItemKind.movie).length
            : credits.where((c) => c.item.mediaType == 'movie').length,
        seriesCount: credits.isEmpty
            ? library.where((i) => i.type == BaseItemKind.series).length
            : credits.where((c) => c.item.mediaType == 'tv').length,
        firstYear: firstYear,
        upcomingCount: upcoming,
        watchedCount: library.where((i) => i.userData?.played == true).length,
        hasSeerr: useSeerr,
      );
    });
