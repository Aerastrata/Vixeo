import 'package:flutter/foundation.dart';

/// One choice in the Accessibility tab's language pickers.
///
/// A track's language comes off the container, so the same language arrives
/// spelled several ways — ExoPlayer normalises most of it to ISO 639-2, but
/// files in the wild still carry 639-1 codes ("en"), bibliographic variants
/// ("ger" vs "deu") and locale tags ("pt-BR"). [aliases] holds every spelling
/// we're willing to accept for one entry, so matching is a set membership test
/// rather than a pile of special cases at the call site.
@immutable
class AppLanguage {
  const AppLanguage(this.code, this.name, this.aliases);

  /// The value stored in preferences — the ISO 639-1 code where one exists.
  final String code;

  /// What the picker shows.
  final String name;

  /// Every code (including [code]) that should be taken to mean this language.
  final List<String> aliases;

  /// Whether [raw] — a track's reported language tag — is this language.
  /// Locale tags are cut at the first separator, so "pt-BR" matches Portuguese.
  bool matches(String raw) {
    final tag = raw.trim().toLowerCase();
    if (tag.isEmpty) return false;
    final base = tag.split(RegExp(r'[-_]')).first;
    return aliases.contains(tag) || aliases.contains(base);
  }
}

/// The languages offered in Settings → Accessibility. Deliberately a curated
/// list rather than the full ISO table: a d-pad has to walk it.
const List<AppLanguage> kLanguages = [
  AppLanguage('en', 'English', ['en', 'eng']),
  AppLanguage('es', 'Spanish', ['es', 'spa', 'esp']),
  AppLanguage('fr', 'French', ['fr', 'fra', 'fre']),
  AppLanguage('de', 'German', ['de', 'deu', 'ger']),
  AppLanguage('it', 'Italian', ['it', 'ita']),
  AppLanguage('pt', 'Portuguese', ['pt', 'por']),
  AppLanguage('nl', 'Dutch', ['nl', 'nld', 'dut']),
  AppLanguage('sv', 'Swedish', ['sv', 'swe']),
  AppLanguage('no', 'Norwegian', ['no', 'nor', 'nb', 'nob', 'nn', 'nno']),
  AppLanguage('da', 'Danish', ['da', 'dan']),
  AppLanguage('fi', 'Finnish', ['fi', 'fin']),
  AppLanguage('pl', 'Polish', ['pl', 'pol']),
  AppLanguage('cs', 'Czech', ['cs', 'ces', 'cze']),
  AppLanguage('el', 'Greek', ['el', 'ell', 'gre']),
  AppLanguage('tr', 'Turkish', ['tr', 'tur']),
  AppLanguage('ru', 'Russian', ['ru', 'rus']),
  AppLanguage('uk', 'Ukrainian', ['uk', 'ukr']),
  AppLanguage('he', 'Hebrew', ['he', 'heb', 'iw']),
  AppLanguage('ar', 'Arabic', ['ar', 'ara']),
  AppLanguage('hi', 'Hindi', ['hi', 'hin']),
  AppLanguage('th', 'Thai', ['th', 'tha']),
  AppLanguage('vi', 'Vietnamese', ['vi', 'vie']),
  AppLanguage('id', 'Indonesian', ['id', 'ind', 'in']),
  AppLanguage('ko', 'Korean', ['ko', 'kor']),
  AppLanguage('ja', 'Japanese', ['ja', 'jpn']),
  AppLanguage('zh', 'Chinese', ['zh', 'zho', 'chi', 'cmn', 'yue']),
];

/// The language stored under [code], or null for the empty code (which means
/// "the file's own default" for audio and "off" for subtitles).
AppLanguage? languageFor(String code) {
  if (code.isEmpty) return null;
  for (final l in kLanguages) {
    if (l.code == code) return l;
  }
  return null;
}

/// [kLanguages] preceded by an entry for the empty code, whose label differs
/// between the two pickers ("Original" for audio, "Off" for subtitles). Used to
/// drive a picker where index 0 is always that entry.
List<String> languageOptions(String firstLabel) => [
  firstLabel,
  for (final l in kLanguages) l.name,
];

/// The picker index for [code] in a list built by [languageOptions].
int languageIndex(String code) {
  if (code.isEmpty) return 0;
  final at = kLanguages.indexWhere((l) => l.code == code);
  return at < 0 ? 0 : at + 1;
}

/// The stored code for picker index [i]; empty for index 0.
String languageCodeAt(int i) => i <= 0 ? '' : kLanguages[i - 1].code;

/// Options for a per-category override picker ([LanguageRule]): index 0
/// follows the general setting, index 1 is [special] ("Original" for audio,
/// "Off" for subtitles), then every [kLanguages] entry.
List<String> ruleOptions(String specialLabel) => [
  'Same as Default',
  specialLabel,
  for (final l in kLanguages) l.name,
];

/// The picker index for a stored rule value in a list built by [ruleOptions].
int ruleIndex(String value, String special) {
  if (value.isEmpty) return 0;
  if (value == special) return 1;
  final at = kLanguages.indexWhere((l) => l.code == value);
  return at < 0 ? 0 : at + 2;
}

/// The stored rule value for picker index [i].
String ruleValueAt(int i, String special) {
  if (i <= 0) return '';
  if (i == 1) return special;
  return kLanguages[i - 2].code;
}

/// Whether two language tags of any spelling ("ja", "jpn", "ja-JP") name the
/// same language. Falls back to comparing display names, so languages outside
/// [kLanguages] still match when [languageName] knows them.
bool sameLanguage(String a, String b) {
  if (a.trim().isEmpty || b.trim().isEmpty) return false;
  for (final l in kLanguages) {
    if (l.matches(a)) return l.matches(b);
  }
  return languageName(a).toLowerCase() == languageName(b).toLowerCase();
}

/// Languages that only ever need a display name (track lists name every
/// language a file carries), on top of the pickable [kLanguages].
const Map<String, String> _extraNames = {
  'ca': 'Catalan',
  'cat': 'Catalan',
  'hu': 'Hungarian',
  'hun': 'Hungarian',
  'ro': 'Romanian',
  'ron': 'Romanian',
  'rum': 'Romanian',
  'hr': 'Croatian',
  'hrv': 'Croatian',
  'sr': 'Serbian',
  'srp': 'Serbian',
  'sk': 'Slovak',
  'slk': 'Slovak',
  'slo': 'Slovak',
  'sl': 'Slovenian',
  'slv': 'Slovenian',
  'bg': 'Bulgarian',
  'bul': 'Bulgarian',
  'lt': 'Lithuanian',
  'lit': 'Lithuanian',
  'lv': 'Latvian',
  'lav': 'Latvian',
  'et': 'Estonian',
  'est': 'Estonian',
  'is': 'Icelandic',
  'isl': 'Icelandic',
  'ice': 'Icelandic',
  'ms': 'Malay',
  'msa': 'Malay',
  'may': 'Malay',
  'fil': 'Filipino',
  'tl': 'Filipino',
  'tgl': 'Filipino',
  'ta': 'Tamil',
  'tam': 'Tamil',
  'te': 'Telugu',
  'tel': 'Telugu',
  'bn': 'Bengali',
  'ben': 'Bengali',
  'fa': 'Persian',
  'fas': 'Persian',
  'per': 'Persian',
  'eu': 'Basque',
  'eus': 'Basque',
  'baq': 'Basque',
  'gl': 'Galician',
  'glg': 'Galician',
};

/// A readable name for a track's language tag ("en", "eng", "pt-BR"), or the
/// tag itself when it isn't one we know.
String languageName(String raw) {
  final tag = raw.trim().toLowerCase();
  if (tag.isEmpty) return '';
  for (final l in kLanguages) {
    if (l.matches(tag)) return l.name;
  }
  final base = tag.split(RegExp(r'[-_]')).first;
  return _extraNames[tag] ?? _extraNames[base] ?? raw;
}
