import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/vixeo_sync_service.dart';
import '../sync/vixeo_sync_controller.dart';

/// An override of the general audio/subtitle choice for one kind of title
/// (anime, or anything whose original language isn't the viewer's own). Each
/// half is independent: an empty value means "follow the general setting".
@immutable
class LanguageRule {
  const LanguageRule({this.audio = '', this.subtitle = ''});

  /// [audio] value meaning "the title's original language" — Japanese for
  /// most anime, French for a French film. Resolved per title at play time.
  static const original = 'orig';

  /// [subtitle] value meaning "actively off", even when the file opens with a
  /// subtitle track switched on (as a lot of anime releases do).
  static const off = 'off';

  /// '' (follow general), [original], or an [AppLanguage.code] to dub into.
  final String audio;

  /// '' (follow general), [off], or an [AppLanguage.code].
  final String subtitle;

  bool get isEmpty => audio.isEmpty && subtitle.isEmpty;

  LanguageRule copyWith({String? audio, String? subtitle}) => LanguageRule(
    audio: audio ?? this.audio,
    subtitle: subtitle ?? this.subtitle,
  );

  Map<String, Object?> toJson() => {'audio': audio, 'subtitle': subtitle};

  static LanguageRule fromValue(Object? v, LanguageRule base) {
    if (v is String && v.isNotEmpty) {
      try {
        v = jsonDecode(v);
      } catch (_) {
        return base;
      }
    }
    if (v is! Map) return base;
    return LanguageRule(
      audio: v['audio'] as String? ?? base.audio,
      subtitle: v['subtitle'] as String? ?? base.subtitle,
    );
  }
}

/// Everything under Settings → Playback and Settings → Accessibility: how the
/// player's Skip Intro / Next Episode prompts behave, whether browsing plays
/// previews, and which audio/subtitle language a title should open on. Synced
/// across the account via the Vixeo server plugin, with a local copy for
/// instant reads and for when the plugin isn't reachable — the same arrangement
/// as the trailer toggle.
@immutable
class PlaybackPrefs {
  const PlaybackPrefs({
    this.autoPlayPreviews = true,
    this.previewAudio = false,
    this.autoSkipIntro = true,
    this.autoPlayNext = true,
    this.promptSeconds = 5,
    this.audioLanguage = '',
    this.subtitleLanguage = '',
    this.anime = const LanguageRule(),
    this.foreign = const LanguageRule(),
  });

  /// Whether artwork panes start their preview on their own while browsing.
  /// Nothing reads this yet — the spotlight and preview panes are artwork only
  /// (see Settings → Playback, where the row says as much).
  final bool autoPlayPreviews;

  /// Whether a browsing preview plays with sound. Also not yet wired, and
  /// meaningless until [autoPlayPreviews] does something.
  final bool previewAudio;

  /// Whether the Skip Intro button fills on its own and skips when it's full.
  /// Off means it sits there until you press it.
  final bool autoSkipIntro;

  /// The same for Next Episode at the outro. Off hides Watch Credits too —
  /// there's nothing running to call off.
  final bool autoPlayNext;

  /// How long a button takes to fill before it fires itself.
  final int promptSeconds;

  /// Preferred spoken language, as an [AppLanguage.code]. Empty means "whatever
  /// the file opens on" — the container's own default track.
  final String audioLanguage;

  /// Preferred subtitle language, as an [AppLanguage.code]. Empty means off.
  final String subtitleLanguage;

  /// Override for anything tagged with the Anime genre.
  final LanguageRule anime;

  /// Override for titles whose original language isn't the viewer's own (their
  /// [audioLanguage], or English when that's unset). Anime uses [anime] instead.
  final LanguageRule foreign;

  /// The choices offered in Settings. Five seconds is long enough to read the
  /// button and reach for the remote, short enough not to feel stuck.
  static const List<int> secondsOptions = [3, 5, 8, 10];

  Duration get fill => Duration(seconds: promptSeconds);

  PlaybackPrefs copyWith({
    bool? autoPlayPreviews,
    bool? previewAudio,
    bool? autoSkipIntro,
    bool? autoPlayNext,
    int? promptSeconds,
    String? audioLanguage,
    String? subtitleLanguage,
    LanguageRule? anime,
    LanguageRule? foreign,
  }) {
    return PlaybackPrefs(
      autoPlayPreviews: autoPlayPreviews ?? this.autoPlayPreviews,
      previewAudio: previewAudio ?? this.previewAudio,
      autoSkipIntro: autoSkipIntro ?? this.autoSkipIntro,
      autoPlayNext: autoPlayNext ?? this.autoPlayNext,
      promptSeconds: promptSeconds ?? this.promptSeconds,
      audioLanguage: audioLanguage ?? this.audioLanguage,
      subtitleLanguage: subtitleLanguage ?? this.subtitleLanguage,
      anime: anime ?? this.anime,
      foreign: foreign ?? this.foreign,
    );
  }

  Map<String, Object?> toJson() => {
    'autoPlayPreviews': autoPlayPreviews,
    'previewAudio': previewAudio,
    'autoSkipIntro': autoSkipIntro,
    'autoPlayNext': autoPlayNext,
    'promptSeconds': promptSeconds,
    'audioLanguage': audioLanguage,
    'subtitleLanguage': subtitleLanguage,
    'anime': anime.toJson(),
    'foreign': foreign.toJson(),
  };

  static PlaybackPrefs fromMap(Map<String, Object?> m, PlaybackPrefs base) {
    final seconds = m['promptSeconds'];
    return PlaybackPrefs(
      autoPlayPreviews: m['autoPlayPreviews'] as bool? ?? base.autoPlayPreviews,
      previewAudio: m['previewAudio'] as bool? ?? base.previewAudio,
      autoSkipIntro: m['autoSkipIntro'] as bool? ?? base.autoSkipIntro,
      autoPlayNext: m['autoPlayNext'] as bool? ?? base.autoPlayNext,
      promptSeconds: seconds is int && secondsOptions.contains(seconds)
          ? seconds
          : base.promptSeconds,
      audioLanguage: m['audioLanguage'] as String? ?? base.audioLanguage,
      subtitleLanguage:
          m['subtitleLanguage'] as String? ?? base.subtitleLanguage,
      anime: LanguageRule.fromValue(m['anime'], base.anime),
      foreign: LanguageRule.fromValue(m['foreign'], base.foreign),
    );
  }
}

class PlaybackPrefsStore extends Notifier<PlaybackPrefs> {
  /// Local (SharedPreferences) keys — the offline fallback.
  static const _keyAutoPreviews = 'playback_auto_play_previews';
  static const _keyPreviewAudio = 'playback_preview_audio';
  static const _keyAutoIntro = 'playback_auto_skip_intro';
  static const _keyAutoNext = 'playback_auto_play_next';
  static const _keySeconds = 'playback_prompt_seconds';
  static const _keyAudioLang = 'playback_audio_language';
  static const _keySubtitleLang = 'playback_subtitle_language';
  static const _keyAnimeRule = 'playback_anime_language_rule';
  static const _keyForeignRule = 'playback_foreign_language_rule';

  /// Key inside the account-synced preference blob.
  static const _syncKey = 'playback';

  PlaybackPrefs _local = const PlaybackPrefs();

  @override
  PlaybackPrefs build() {
    final synced = ref.watch(vixeoPreferencesProvider).asData?.value;
    final value = synced?.data[_syncKey];
    return value is Map
        ? PlaybackPrefs.fromMap(value.cast<String, Object?>(), _local)
        : _local;
  }

  /// Restore the local fallback on startup, before any account is signed in.
  Future<void> restore() async {
    final prefs = await SharedPreferences.getInstance();
    final seconds = prefs.getInt(_keySeconds);
    _local = PlaybackPrefs(
      autoPlayPreviews:
          prefs.getBool(_keyAutoPreviews) ?? _local.autoPlayPreviews,
      previewAudio: prefs.getBool(_keyPreviewAudio) ?? _local.previewAudio,
      autoSkipIntro: prefs.getBool(_keyAutoIntro) ?? _local.autoSkipIntro,
      autoPlayNext: prefs.getBool(_keyAutoNext) ?? _local.autoPlayNext,
      promptSeconds:
          PlaybackPrefs.secondsOptions.contains(seconds) && seconds != null
          ? seconds
          : _local.promptSeconds,
      audioLanguage: prefs.getString(_keyAudioLang) ?? _local.audioLanguage,
      subtitleLanguage:
          prefs.getString(_keySubtitleLang) ?? _local.subtitleLanguage,
      anime: LanguageRule.fromValue(
        prefs.getString(_keyAnimeRule),
        _local.anime,
      ),
      foreign: LanguageRule.fromValue(
        prefs.getString(_keyForeignRule),
        _local.foreign,
      ),
    );
    state = _local;
  }

  Future<void> update(PlaybackPrefs next) async {
    _local = next;
    state = next; // instant feedback, no wait on the round-trip

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyAutoPreviews, next.autoPlayPreviews);
    await prefs.setBool(_keyPreviewAudio, next.previewAudio);
    await prefs.setBool(_keyAutoIntro, next.autoSkipIntro);
    await prefs.setBool(_keyAutoNext, next.autoPlayNext);
    await prefs.setInt(_keySeconds, next.promptSeconds);
    await prefs.setString(_keyAudioLang, next.audioLanguage);
    await prefs.setString(_keySubtitleLang, next.subtitleLanguage);
    await prefs.setString(_keyAnimeRule, jsonEncode(next.anime.toJson()));
    await prefs.setString(_keyForeignRule, jsonEncode(next.foreign.toJson()));

    // Best effort: the local copy already holds the choice.
    if (ref.read(vixeoSyncServiceProvider).isAvailable) {
      try {
        await ref.read(vixeoPreferencesProvider.notifier).merge({
          _syncKey: next.toJson(),
        });
      } catch (e) {
        debugPrint('[Vixeo] failed to sync playback prefs: $e');
      }
    }
  }
}

final playbackPrefsProvider =
    NotifierProvider<PlaybackPrefsStore, PlaybackPrefs>(PlaybackPrefsStore.new);
