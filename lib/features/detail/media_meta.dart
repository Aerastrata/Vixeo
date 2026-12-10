import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../../services/taste_profile.dart';

/// Derives the metadata badges (match %, year, rating, runtime, resolution,
/// audio channels, Dolby/HDR) from a fully-populated [BaseItemDto].
class MediaMeta {
  const MediaMeta({
    this.matchPercent,
    this.year,
    this.officialRating,
    this.runtime,
    this.resolution,
    this.audioChannels,
    this.isDolby = false,
    this.isHdr = false,
    this.isDolbyVision = false,
  });

  /// A "% Match" personalized against the account's [TasteProfile] — see
  /// [_personalize]. Falls back to the plain community rating (0–10 → 0–100)
  /// when no profile is supplied or it has no opinion on this item's genres.
  final int? matchPercent;
  final int? year;
  final String? officialRating;

  /// Human runtime, e.g. "2h 10m" or "22m".
  final String? runtime;

  /// Resolution badge, e.g. "4K", "FHD", "HD".
  final String? resolution;

  /// Audio layout badge, e.g. "5.1", "7.1", "2.0".
  final String? audioChannels;
  final bool isDolby;

  /// HDR10/HLG video range.
  final bool isHdr;

  /// Dolby Vision video range.
  final bool isDolbyVision;

  static MediaMeta of(BaseItemDto item, {TasteProfile? profile}) {
    final community = item.communityRating;
    final streams = item.mediaStreams ?? const <MediaStream>[];

    MediaStream? video;
    MediaStream? audio;
    for (final s in streams) {
      if (s.type == MediaStreamType.video) video ??= s;
      if (s.type == MediaStreamType.audio) {
        // Prefer the default audio track for the badge.
        if (audio == null || s.isDefault == true) audio = s;
      }
    }

    final baseline = community == null ? null : (community * 10).round();
    return MediaMeta(
      matchPercent: _personalize(baseline, item.genres, profile),
      year: item.productionYear,
      officialRating: item.officialRating,
      runtime: _formatRuntime(item.runTimeTicks),
      resolution: _resolution(video?.height),
      audioChannels: _channels(audio?.channels, audio?.channelLayout),
      isDolby: _isDolby(audio),
      isHdr: _isHdr(video),
      isDolbyVision: _isDolbyVision(video),
    );
  }

  /// Shifts [baseline] toward the taste profile's opinion of [genres]. The
  /// shift scales with the profile's [TasteProfile.signalCount] (a brand-new
  /// account leaves the community-rating baseline untouched) and with how
  /// strongly the profile feels about these genres, up to roughly a
  /// quarter-turn either way at full confidence — enough that a Loved-driven
  /// genre visibly outranks a merely-Liked one without one good or bad genre
  /// match swinging every badge to 1% or 99%.
  ///
  /// Affinity is on the same scale as [TasteProfileService]'s per-tier
  /// weights (Loved is its largest magnitude), which is what the /4 below
  /// normalizes against. When there is no critic score to start from but the
  /// profile *does* have an opinion, this still produces a badge — a personal
  /// match doesn't need a critic's number to hang off of.
  static int? _personalize(
    int? baseline,
    List<String>? genres,
    TasteProfile? profile,
  ) {
    if (profile == null || genres == null || genres.isEmpty) return baseline;
    final affinity = profile.affinityFor(genres);
    if (affinity == 0) return baseline;
    final confidence = (profile.signalCount / 10).clamp(0.0, 1.0);
    final shift = affinity / 4.0 * 25 * confidence;
    return ((baseline ?? 70) + shift.round()).clamp(1, 99);
  }

  static bool _isDolbyVision(MediaStream? video) {
    final type = video?.videoRangeType;
    return type == VideoRangeType.DOVI ||
        type == VideoRangeType.dOVIWithHLG ||
        type == VideoRangeType.dOVIWithSDR ||
        type == VideoRangeType.dOVIWithEL;
  }

  static bool _isHdr(MediaStream? video) {
    // True HDR (HDR10/HLG) but not Dolby Vision, which gets its own badge.
    if (video == null || _isDolbyVision(video)) return false;
    return video.videoRange == VideoRange.HDR ||
        video.videoRangeType == VideoRangeType.HLG;
  }

  static String? _formatRuntime(int? ticks) {
    if (ticks == null || ticks <= 0) return null;
    final totalMinutes = (ticks / 600000000).round(); // 100ns ticks → minutes
    final h = totalMinutes ~/ 60;
    final m = totalMinutes % 60;
    if (h > 0) return m > 0 ? '${h}h ${m}m' : '${h}h';
    return '${m}m';
  }

  static String? _resolution(int? height) {
    if (height == null) return null;
    if (height >= 2160) return '4K';
    if (height >= 1080) return 'FHD';
    if (height >= 720) return 'HD';
    return 'SD';
  }

  static String? _channels(int? channels, String? layout) {
    if (layout != null && layout.contains('.')) {
      // Layouts like "5.1(side)" → "5.1".
      final match = RegExp(r'\d\.\d').firstMatch(layout);
      if (match != null) return match.group(0);
    }
    return switch (channels) {
      1 => '1.0',
      2 => '2.0',
      6 => '5.1',
      7 => '6.1',
      8 => '7.1',
      _ => null,
    };
  }

  static bool _isDolby(MediaStream? audio) {
    if (audio == null) return false;
    final codec = (audio.codec ?? '').toLowerCase();
    final profile = (audio.profile ?? '').toLowerCase();
    final layout = (audio.channelLayout ?? '').toLowerCase();
    const dolbyCodecs = ['ac3', 'eac3', 'truehd'];
    if (dolbyCodecs.any(codec.contains)) return true;
    return profile.contains('atmos') || layout.contains('atmos');
  }
}

/// Human-readable track lists for the detail page's info drawer.
///
/// [MediaStream.displayTitle] looks like the obvious source and isn't: the
/// server builds it for a settings menu, so it carries the container's codec
/// and bitrate alongside the language — "5.1 opus 256 kbps - English -
/// Default", "Arabic - SUBRIP". Joined into a paragraph that reads as noise.
/// What belongs on a detail page is the set of *languages* the title is
/// available in; which decoder carries them is the player's business.
abstract final class TrackSummary {
  /// "English 5.1, Spanish 2.0" — the language, with the layout appended when
  /// the stream declares one, since that's the part a viewer actually chooses
  /// between on a title that carries the same language twice.
  static String? audio(BaseItemDto item) =>
      _join(item, MediaStreamType.audio, (s) {
        final name = _languageName(s);
        final layout = MediaMeta._channels(s.channels, s.channelLayout);
        if (name != null) return layout == null ? name : '$name $layout';
        // An untagged track is still a track. A foreign-language rip whose
        // audio carries no language code would otherwise drop the Audio row
        // altogether, which reads as "this has no sound" rather than "nobody
        // labelled it" — so fall back to what the stream does say.
        final codec = s.codec?.toUpperCase();
        if (layout == null) return codec;
        return codec == null ? layout : '$codec $layout';
      });

  /// "Arabic, Chinese, English, English CC" — languages only. Two subtitle
  /// files in one language collapse to one entry unless one of them is for the
  /// hard of hearing, which is a genuinely different thing to pick.
  static String? subtitles(BaseItemDto item) =>
      _join(item, MediaStreamType.subtitle, (s) {
        final name = _languageName(s);
        if (name == null) return null;
        return s.isHearingImpaired == true ? '$name CC' : name;
      });

  static String? _join(
    BaseItemDto item,
    MediaStreamType type,
    String? Function(MediaStream) label,
  ) {
    final out = <String>{};
    for (final s in item.mediaStreams ?? const <MediaStream>[]) {
      if (s.type != type) continue;
      final l = label(s);
      if (l != null && l.isNotEmpty) out.add(l);
      // Long enough to be informative, short enough not to become the page.
      if (out.length >= 10) break;
    }
    return out.isEmpty ? null : out.join(', ');
  }

  /// The stream's language as a name. Falls back to the stream's own title
  /// (an unlabelled commentary track often has only that), then gives up —
  /// better to leave a track out than to print "und" at someone.
  static String? _languageName(MediaStream s) {
    final code = s.language?.trim().toLowerCase();
    if (code == null || code.isEmpty || code == 'und') {
      final title = s.title?.trim();
      return (title == null || title.isEmpty) ? null : title;
    }
    final known = _kLanguages[code];
    if (known != null) return known;
    // An unmapped code is still better than nothing, just not shouted.
    return code.length <= 3
        ? code.toUpperCase()
        : code[0].toUpperCase() + code.substring(1);
  }

  /// ISO 639-1 and both 639-2 sets, for the languages a library realistically
  /// carries. Anything missing falls back to its own code above.
  static const Map<String, String> _kLanguages = {
    'en': 'English',
    'eng': 'English',
    'es': 'Spanish',
    'spa': 'Spanish',
    'fr': 'French',
    'fre': 'French',
    'fra': 'French',
    'de': 'German',
    'ger': 'German',
    'deu': 'German',
    'it': 'Italian',
    'ita': 'Italian',
    'pt': 'Portuguese',
    'por': 'Portuguese',
    'ru': 'Russian',
    'rus': 'Russian',
    'ja': 'Japanese',
    'jpn': 'Japanese',
    'ko': 'Korean',
    'kor': 'Korean',
    'zh': 'Chinese',
    'chi': 'Chinese',
    'zho': 'Chinese',
    'ar': 'Arabic',
    'ara': 'Arabic',
    'hi': 'Hindi',
    'hin': 'Hindi',
    'nl': 'Dutch',
    'dut': 'Dutch',
    'nld': 'Dutch',
    'sv': 'Swedish',
    'swe': 'Swedish',
    'no': 'Norwegian',
    'nor': 'Norwegian',
    'da': 'Danish',
    'dan': 'Danish',
    'fi': 'Finnish',
    'fin': 'Finnish',
    'pl': 'Polish',
    'pol': 'Polish',
    'cs': 'Czech',
    'cze': 'Czech',
    'ces': 'Czech',
    'sk': 'Slovak',
    'slo': 'Slovak',
    'slk': 'Slovak',
    'hu': 'Hungarian',
    'hun': 'Hungarian',
    'el': 'Greek',
    'gre': 'Greek',
    'ell': 'Greek',
    'tr': 'Turkish',
    'tur': 'Turkish',
    'he': 'Hebrew',
    'heb': 'Hebrew',
    'th': 'Thai',
    'tha': 'Thai',
    'vi': 'Vietnamese',
    'vie': 'Vietnamese',
    'id': 'Indonesian',
    'ind': 'Indonesian',
    'ms': 'Malay',
    'may': 'Malay',
    'msa': 'Malay',
    'uk': 'Ukrainian',
    'ukr': 'Ukrainian',
    'ro': 'Romanian',
    'rum': 'Romanian',
    'ron': 'Romanian',
    'bg': 'Bulgarian',
    'bul': 'Bulgarian',
    'hr': 'Croatian',
    'hrv': 'Croatian',
    'sr': 'Serbian',
    'srp': 'Serbian',
    'sl': 'Slovenian',
    'slv': 'Slovenian',
    'et': 'Estonian',
    'est': 'Estonian',
    'lv': 'Latvian',
    'lav': 'Latvian',
    'lt': 'Lithuanian',
    'lit': 'Lithuanian',
    'ca': 'Catalan',
    'cat': 'Catalan',
    'gl': 'Galician',
    'glg': 'Galician',
    'eu': 'Basque',
    'baq': 'Basque',
    'eus': 'Basque',
    'fa': 'Persian',
    'per': 'Persian',
    'fas': 'Persian',
    'is': 'Icelandic',
    'ice': 'Icelandic',
    'isl': 'Icelandic',
    'tl': 'Filipino',
    'fil': 'Filipino',
    'bn': 'Bengali',
    'ben': 'Bengali',
    'ta': 'Tamil',
    'tam': 'Tamil',
    'te': 'Telugu',
    'tel': 'Telugu',
    'ml': 'Malayalam',
    'mal': 'Malayalam',
    'kn': 'Kannada',
    'kan': 'Kannada',
    'mr': 'Marathi',
    'mar': 'Marathi',
    'ur': 'Urdu',
    'urd': 'Urdu',
  };
}
