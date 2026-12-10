import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The client-side API keys the app itself needs, persisted across launches and
/// edited in Settings → API Keys. This is the single home for keys that live in
/// the app (as opposed to server-side keys held by the companion plugin, e.g.
/// MDBList for ratings, or the Seerr key which is paired with a server URL under
/// Settings → Discover).
class ApiKeys {
  const ApiKeys({this.tmdb = ''});

  /// TMDB v3 API key — used only to look up title-logo artwork for Discover
  /// titles (the images then load keyless from image.tmdb.org).
  final String tmdb;

  bool get hasTmdb => tmdb.trim().isNotEmpty;

  /// Whether the key in use is one the user entered, as opposed to the key
  /// baked in at build time. Settings shows the difference, since a personal
  /// key is the whole point of the row.
  bool get isPersonalTmdb => hasTmdb && tmdb.trim() != defaultTmdb;

  /// Build-time default so title logos work out of the box, passed with
  /// `--dart-define=TMDB_API_KEY=...` (tool/install-tv.sh reads it from the
  /// gitignored `tmdb.key`). Empty when not provided; a key entered in
  /// Settings always overrides it.
  static const String defaultTmdb = String.fromEnvironment('TMDB_API_KEY');

  ApiKeys copyWith({String? tmdb}) => ApiKeys(tmdb: tmdb ?? this.tmdb);
}

class ApiKeysController extends Notifier<ApiKeys> {
  static const _kTmdb = 'tmdb_api_key';

  @override
  ApiKeys build() {
    _load();
    return const ApiKeys(tmdb: ApiKeys.defaultTmdb);
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    state = ApiKeys(tmdb: prefs.getString(_kTmdb) ?? ApiKeys.defaultTmdb);
  }

  /// Persist a personal TMDB key (trimmed). Clearing it drops back to the
  /// build-time key rather than to no key at all — logos keep working, they
  /// just stop going through the user's account. That matches what a reset does
  /// on a cold start, where [_load] falls back to the same default.
  Future<void> setTmdb(String key) async {
    final value = key.trim();
    final prefs = await SharedPreferences.getInstance();
    if (value.isEmpty) {
      await prefs.remove(_kTmdb);
    } else {
      await prefs.setString(_kTmdb, value);
    }
    state = state.copyWith(
      tmdb: value.isEmpty ? ApiKeys.defaultTmdb : value,
    );
  }
}

final apiKeysProvider = NotifierProvider<ApiKeysController, ApiKeys>(
  ApiKeysController.new,
);
