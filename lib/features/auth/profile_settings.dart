import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Per-profile preferences Vixeo owns locally (independent of Jellyfin): the
/// maximum content rating this profile may view, its position in the "who's
/// watching" grid, and an optional PIN lock. Avatars are stored separately in
/// avatars.dart. Everything is keyed by "serverUrl|userId".
class ProfileSettings {
  const ProfileSettings({
    this.displayName,
    this.maxRating,
    this.order,
    this.pin,
  });

  /// A cosmetic name shown in place of the Jellyfin username. Purely local —
  /// changing it never renames the Jellyfin account. Null falls back to the
  /// real username.
  final String? displayName;

  /// Highest allowed rating (one of [kMaxRatingOptions]); null means no limit.
  final String? maxRating;

  /// Explicit position in the profile grid; null sorts after ordered ones.
  final int? order;

  /// A local PIN required to enter this profile; null means no lock.
  final String? pin;

  bool get hasPin => pin != null && pin!.isNotEmpty;

  ProfileSettings copyWith({
    Object? displayName = _unset,
    Object? maxRating = _unset,
    Object? order = _unset,
    Object? pin = _unset,
  }) {
    return ProfileSettings(
      displayName: displayName == _unset
          ? this.displayName
          : displayName as String?,
      maxRating: maxRating == _unset ? this.maxRating : maxRating as String?,
      order: order == _unset ? this.order : order as int?,
      pin: pin == _unset ? this.pin : pin as String?,
    );
  }

  Map<String, dynamic> toJson() => {
    if (displayName != null) 'displayName': displayName,
    if (maxRating != null) 'maxRating': maxRating,
    if (order != null) 'order': order,
    if (pin != null) 'pin': pin,
  };

  factory ProfileSettings.fromJson(Map<String, dynamic> json) =>
      ProfileSettings(
        displayName: json['displayName'] as String?,
        maxRating: json['maxRating'] as String?,
        order: json['order'] as int?,
        pin: json['pin'] as String?,
      );
}

const Object _unset = Object();

/// The rating ladder offered in the editor. The first entry means "no limit".
const List<String> kMaxRatingOptions = [
  'No limit',
  'G',
  'PG',
  'PG-13',
  'R',
  'NC-17',
  'TV-Y',
  'TV-G',
  'TV-PG',
  'TV-14',
  'TV-MA',
];

const String kNoRatingLimit = 'No limit';

String _key(String serverUrl, String userId) => '$serverUrl|$userId';

/// Persisted map of "serverUrl|userId" → [ProfileSettings].
class ProfileSettingsStore extends Notifier<Map<String, ProfileSettings>> {
  static const _prefsKey = 'profile_settings';

  @override
  Map<String, ProfileSettings> build() {
    _load();
    return const {};
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    if (raw == null || raw.isEmpty) return;
    final decoded = (jsonDecode(raw) as Map<String, dynamic>).map(
      (k, v) =>
          MapEntry(k, ProfileSettings.fromJson(v as Map<String, dynamic>)),
    );
    state = decoded;
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = state.map((k, v) => MapEntry(k, v.toJson()));
    await prefs.setString(_prefsKey, jsonEncode(encoded));
  }

  ProfileSettings settingsFor(String serverUrl, String userId) =>
      state[_key(serverUrl, userId)] ?? const ProfileSettings();

  Future<void> _write(
    String serverUrl,
    String userId,
    ProfileSettings value,
  ) async {
    state = {...state, _key(serverUrl, userId): value};
    await _persist();
  }

  Future<void> setMaxRating(
    String serverUrl,
    String userId,
    String? rating,
  ) async {
    final current = settingsFor(serverUrl, userId);
    await _write(
      serverUrl,
      userId,
      current.copyWith(maxRating: rating == kNoRatingLimit ? null : rating),
    );
  }

  Future<void> setDisplayName(
    String serverUrl,
    String userId,
    String? name,
  ) async {
    final current = settingsFor(serverUrl, userId);
    final trimmed = name?.trim();
    await _write(
      serverUrl,
      userId,
      current.copyWith(
        displayName: (trimmed == null || trimmed.isEmpty) ? null : trimmed,
      ),
    );
  }

  Future<void> setPin(String serverUrl, String userId, String? pin) async {
    final current = settingsFor(serverUrl, userId);
    await _write(
      serverUrl,
      userId,
      current.copyWith(pin: (pin == null || pin.isEmpty) ? null : pin),
    );
  }

  /// Reorder [userId] within [orderedIds] (the current on-screen order) by
  /// [delta] slots, then persist an explicit order for every profile so the
  /// arrangement is stable.
  Future<void> move(
    String serverUrl,
    List<String> orderedIds,
    String userId,
    int delta,
  ) async {
    final ids = [...orderedIds];
    final from = ids.indexOf(userId);
    if (from < 0) return;
    final to = (from + delta).clamp(0, ids.length - 1);
    if (to == from) return;
    ids.removeAt(from);
    ids.insert(to, userId);

    final next = {...state};
    for (var i = 0; i < ids.length; i++) {
      final k = _key(serverUrl, ids[i]);
      next[k] = (next[k] ?? const ProfileSettings()).copyWith(order: i);
    }
    state = next;
    await _persist();
  }
}

final profileSettingsProvider =
    NotifierProvider<ProfileSettingsStore, Map<String, ProfileSettings>>(
      ProfileSettingsStore.new,
    );

/// The cosmetic display name for a profile, falling back to [fallback] (the
/// real Jellyfin username) when none is set. Purely local — never touches the
/// Jellyfin account.
String displayNameFor(
  Map<String, ProfileSettings> settings,
  String? serverUrl,
  String? userId,
  String fallback,
) {
  if (serverUrl == null || userId == null) return fallback;
  final name = settings[_key(serverUrl, userId)]?.displayName;
  return (name == null || name.isEmpty) ? fallback : name;
}

/// Sorts [profiles] by their stored [ProfileSettings.order]; profiles without
/// an explicit order keep their original relative position, after ordered ones.
List<T> sortByOrder<T>(
  Map<String, ProfileSettings> settings,
  String? serverUrl,
  List<T> profiles,
  String Function(T) idOf,
) {
  if (serverUrl == null) return profiles;
  final indexed = [for (var i = 0; i < profiles.length; i++) (i, profiles[i])];
  indexed.sort((a, b) {
    final oa = settings[_key(serverUrl, idOf(a.$2))]?.order;
    final ob = settings[_key(serverUrl, idOf(b.$2))]?.order;
    if (oa == null && ob == null) return a.$1.compareTo(b.$1);
    if (oa == null) return 1;
    if (ob == null) return -1;
    return oa.compareTo(ob);
  });
  return [for (final e in indexed) e.$2];
}
