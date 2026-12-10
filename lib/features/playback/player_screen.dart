import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../../core/util/back_gate.dart';
import '../../services/display_mode_service.dart';
import '../../services/jellyfin_service.dart';
import '../../services/tmdb_service.dart';
import '../settings/api_keys_controller.dart';
import '../../core/motion.dart';
import '../../core/theme/app_theme.dart';
import '../../core/util/transitions.dart';
import '../auth/auth_controller.dart';
import '../detail/detail_parts.dart';
import '../detail/media_meta.dart';
import '../../core/util/pixels.dart';
import '../home/home_controller.dart';
import '../settings/languages.dart';
import 'playback_prefs.dart';
import '../screensaver/screensaver.dart';
import 'native_video.dart';

/// Full-screen video player for the **Android TV** build, backed by native
/// ExoPlayer rendering to a hardware **SurfaceView** (see [NativeVideoPlayer]).
/// The video rides the display's hardware compositor with the Flutter OSD on
/// top — the streaming-app path that plays smoothly on this box's weak PowerVR
/// GPU (the media_kit/mpv GL-texture path crawled at ~0.5fps here).
///
/// Embedded audio/subtitle tracks are selected through Media3's track selector
/// (see `NativeVideoView`), which also hosts the SubtitleView the captions are
/// drawn into. The media_kit build (main branch) is the Linux/Pi 5 path.
class PlayerScreen extends ConsumerStatefulWidget {
  const PlayerScreen({
    super.key,
    required this.item,
    this.startFromBeginning = false,
    this.trailerUrl,
  });

  final BaseItemDto item;

  /// Skip the saved playback position and start from the very beginning.
  final bool startFromBeginning;

  /// When set, plays this already-resolved trailer stream instead of the
  /// item's own file — full-screen, no resume.
  final String? trailerUrl;

  static Route<void> route(
    BaseItemDto item, {
    bool startFromBeginning = false,
  }) {
    return vixeoFadeRoute(
      PlayerScreen(item: item, startFromBeginning: startFromBeginning),
      reverseDuration: Duration.zero,
      settings: const RouteSettings(name: kPlayerRouteName),
    );
  }

  /// Route for playing an item's resolved [trailerUrl] as ordinary full-screen
  /// media (the OSD title shows the item's name).
  static Route<void> trailer(BaseItemDto item, String trailerUrl) {
    return vixeoFadeRoute(
      PlayerScreen(item: item, trailerUrl: trailerUrl),
      reverseDuration: Duration.zero,
      settings: const RouteSettings(name: kPlayerRouteName),
    );
  }

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

/// One control on the pause screen: an icon above the scrubber, or a text
/// button below it.
class _OsdBtn {
  const _OsdBtn(this.icon, this.onTap, {required this.label});
  final IconData? icon;
  final VoidCallback onTap;
  final String label;
}

class _PlayerScreenState extends ConsumerState<PlayerScreen> {
  NativeVideoController? _controller;

  /// Resolved once [_start] finishes; drives building the native video view.
  String? _url;
  int _startMs = 0;
  String? _error;

  /// Last value pushed to [videoPlayingProvider]; avoids notifying on every
  /// 250ms position tick when the play/pause state hasn't changed.
  bool _markedPlaying = false;

  /// The native video widget, built exactly once so the underlying platform
  /// view (and its ExoPlayer) isn't recreated on rebuild.
  Widget? _videoWidget;

  bool _controlsVisible = false;
  Timer? _hideTimer;

  bool _ratingVisible = false;
  Timer? _ratingShowTimer;
  Timer? _ratingHideTimer;

  Timer? _progressTimer;
  Duration _maxPosition = Duration.zero;
  bool _completedHandled = false;

  PlaybackSession? _session;

  int _row = 0;
  int _col = 0;

  /// The pause screen's two rows: icons above the scrubber ([_row] 1) and
  /// text buttons below it ([_row] 3). [_row] 0 is the scrubber itself.
  List<_OsdBtn> _buttons = const [];
  List<_OsdBtn> _bottom = const [];
  int _bcol = 0;

  Timer? _freeImagesTimer;
  ProviderContainer? _container;

  /// Server-provided intro/outro markers, when the library has them. Absent on
  /// a server with no segment provider, in which case only the time-based
  /// "Next Episode" fallback appears.
  ({Duration start, Duration end})? _intro;
  Duration? _outroStart;

  /// The episode that follows this one, resolved once at start so the Next
  /// Episode prompt can appear the moment the outro does.
  BaseItemDto? _next;

  /// Set when the viewer asks to watch the credits: the Next Episode prompt
  /// stays down for the rest of this episode. Playback still rolls into the
  /// next one when the file actually ends — the same as any other player.
  bool _watchingCredits = false;

  /// Which prompt button the d-pad is on: 0 = the action (Skip Intro / Next
  /// Episode), 1 = Watch credits, 2 = Back. The last two only exist on the
  /// post-play screen.
  int _promptCol = 0;

  /// The prompt showing as of the last position update, so its arrival can be
  /// spotted.
  _Prompt? _shownPrompt;

  /// Aspect the video surface is laid out to. Seeded from the item's own media
  /// stream so the very first frame is already the right shape (waiting for
  /// ExoPlayer's first `onVideoSizeChanged` would open every wide film stretched
  /// to 16:9 for a moment), then corrected by whatever the decoder reports.
  double _aspect = 16 / 9;

  @override
  void initState() {
    super.initState();
    _aspect = _itemAspect() ?? _aspect;
    _start();
    _loadCues();
    _titleLanguage = _resolveTitleLanguage();
    _scheduleRatingBadge();
    _freeBrowsingImages();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _container = ProviderScope.containerOf(context, listen: false);
  }

  void _scheduleRatingBadge() {
    if (widget.trailerUrl != null) return;
    final rating = widget.item.officialRating;
    if (rating == null || rating.trim().isEmpty) return;
    _ratingShowTimer = Timer(const Duration(milliseconds: 700), () {
      if (!mounted) return;
      setState(() => _ratingVisible = true);
      _ratingHideTimer = Timer(const Duration(milliseconds: 7000), () {
        if (mounted) setState(() => _ratingVisible = false);
      });
    });
  }

  /// The item's own video aspect from Jellyfin's stream metadata, if it has any.
  double? _itemAspect() {
    for (final s in widget.item.mediaStreams ?? const <MediaStream>[]) {
      if (s.type != MediaStreamType.video) continue;
      final w = s.width?.toDouble();
      final h = s.height?.toDouble();
      if (w != null && h != null && w > 0 && h > 0) return w / h;
      break;
    }
    return null;
  }

  /// Free the shell's decoded art shortly after playback starts (tight memory).
  void _freeBrowsingImages() {
    _freeImagesTimer?.cancel();
    _freeImagesTimer = Timer(const Duration(milliseconds: 900), () {
      final cache = PaintingBinding.instance.imageCache;
      cache.clearLiveImages();
      cache.clear();
    });
  }

  /// Resolve the stream URL + resume point, then let [build] mount the native
  /// video view (which creates the ExoPlayer and calls [_onControllerCreated]).
  Future<void> _start() async {
    final id = widget.item.id;
    if (widget.trailerUrl != null) {
      setState(() => _url = widget.trailerUrl);
      return;
    }
    if (id == null) {
      setState(() => _error = 'This item has no id.');
      return;
    }
    final service = ref.read(jellyfinServiceProvider);
    final ticks = widget.startFromBeginning
        ? null
        : widget.item.userData?.playbackPositionTicks;
    final startMs = (ticks != null && ticks > 0) ? (ticks ~/ 10000) : 0;
    _session = await service.openPlaybackSession(id);
    if (!mounted) return;
    setState(() {
      _startMs = startMs;
      _url = service.streamUrl(
        id,
        mediaSourceId: _session?.mediaSourceId,
        playSessionId: _session?.playSessionId,
      );
    });
  }

  /// Pull the intro/outro markers and the following episode in the background;
  /// both only decorate playback, so a failure just means no prompt.
  Future<void> _loadCues() async {
    final id = widget.item.id;
    if (id == null || widget.trailerUrl != null) return;
    final service = ref.read(jellyfinServiceProvider);

    unawaited(_loadTrickplay(id));

    final segments = await service.mediaSegments(id);
    if (!mounted) return;
    for (final seg in segments) {
      final start = seg.startTicks;
      final end = seg.endTicks;
      if (start == null || end == null || end <= start) continue;
      switch (seg.type) {
        case MediaSegmentType.intro:
          _intro = (
            start: Duration(microseconds: start ~/ 10),
            end: Duration(microseconds: end ~/ 10),
          );
        case MediaSegmentType.outro:
          _outroStart = Duration(microseconds: start ~/ 10);
        default:
          break;
      }
    }

    if (widget.item.type == BaseItemKind.episode) {
      final next = await service.nextEpisode(widget.item);
      if (!mounted) return;
      _next = next;
    }
    if (mounted) setState(() {});
  }

  /// Fetch the trickplay manifest and pick a thumbnail size. Missing or
  /// failing just means the scrubber shows the time without pictures.
  Future<void> _loadTrickplay(String id) async {
    try {
      final manifest = await ref.read(jellyfinServiceProvider).trickplay(id);
      if (!mounted || manifest.isEmpty) return;
      final sourceId = manifest.containsKey(_session?.mediaSourceId)
          ? _session!.mediaSourceId
          : manifest.containsKey(id)
          ? id
          : manifest.keys.first;
      final bySize = manifest[sourceId]!;
      // Smallest width that's still at least 320 (sharp at the strip's
      // size), else the largest there is.
      final widths = bySize.keys.map(int.tryParse).whereType<int>().toList()
        ..sort();
      if (widths.isEmpty) return;
      final width = widths.firstWhere(
        (w) => w >= 320,
        orElse: () => widths.last,
      );
      final info = bySize['$width'];
      final t = _Trickplay.from(
        itemId: id,
        mediaSourceId: sourceId,
        info: info,
      );
      if (t != null) setState(() => _trickplay = t);
    } catch (_) {}
  }

  /// Which prompt, if any, the current position calls for.
  _Prompt? _promptAt(Duration position, Duration duration) {
    if (_error != null) return null;
    final intro = _intro;
    if (intro != null && position >= intro.start && position < intro.end) {
      return _Prompt.skipIntro;
    }
    if (_next == null || _watchingCredits) return null;
    final outro = _outroStart;
    if (outro != null) {
      return position >= outro ? _Prompt.playNext : null;
    }
    // No outro marker: fall back to the closing stretch of the episode.
    if (duration <= Duration.zero) return null;
    return duration - position <= const Duration(seconds: 45)
        ? _Prompt.playNext
        : null;
  }

  /// The prompt as of the controller's latest reported position.
  _Prompt? get _currentPrompt {
    final v = _controller?.value;
    return v == null ? null : _promptAt(v.position, v.duration);
  }

  void _firePrompt(_Prompt prompt) {
    switch (prompt) {
      case _Prompt.skipIntro:
        final end = _intro?.end;
        if (end != null) _controller?.seekTo(end);
      case _Prompt.playNext:
        _playNext();
    }
  }

  /// Select on a prompt, honouring which of its buttons is focused.
  void _pressPrompt(_Prompt prompt) {
    if (prompt == _Prompt.playNext && _promptCol == 1) {
      _watchCredits();
    } else if (prompt == _Prompt.playNext && _promptCol == 2) {
      _leave();
    } else {
      _firePrompt(prompt);
    }
  }

  /// Let the credits run: drop the prompt for the rest of the episode.
  void _watchCredits() {
    setState(() {
      _watchingCredits = true;
      _promptCol = 0;
    });
  }

  /// Whether [prompt] counts itself down, per the viewer's settings.
  bool _autoFires(_Prompt prompt) {
    final prefs = ref.read(playbackPrefsProvider);
    return switch (prompt) {
      _Prompt.skipIntro => prefs.autoSkipIntro,
      _Prompt.playNext => prefs.autoPlayNext,
    };
  }

  void _onControllerCreated(NativeVideoController controller) {
    _controller = controller;
    controller.addListener(_onValue);
    controller.tracksRevision.addListener(_applyLanguagePrefs);
    final id = widget.item.id;
    if (widget.trailerUrl == null && id != null) {
      final service = ref.read(jellyfinServiceProvider);
      unawaited(
        service.reportPlaybackStart(
          id,
          Duration(milliseconds: _startMs),
          playSessionId: _session?.playSessionId,
          mediaSourceId: _session?.mediaSourceId,
        ),
      );
      _progressTimer = Timer.periodic(
        const Duration(seconds: 10),
        (_) => _reportProgress(),
      );
    }
    _matchDisplayFps();
    if (mounted) setState(() {});
  }

  /// Whether the viewer's language choices have already been applied to this
  /// playback. ExoPlayer reports its tracks more than once (again after the
  /// first override lands), and re-running would fight any pick the viewer made
  /// from the player's own audio/subtitle buttons.
  bool _languagePrefsApplied = false;
  bool _languagePrefsRunning = false;

  /// What kind of title this is for the per-category language rules: whether
  /// it's anime, and its original language. Started in initState so it's
  /// usually settled by the time ExoPlayer reports its tracks.
  Future<({bool anime, String? original})>? _titleLanguage;

  Future<({bool anime, String? original})> _resolveTitleLanguage() async {
    if (widget.trailerUrl != null) return (anime: false, original: null);
    final item = widget.item;
    // Episodes rarely carry genres or a TMDB id of their own — the series does.
    BaseItemDto title = item;
    final seriesId = item.seriesId;
    try {
      final service = ref.read(jellyfinServiceProvider);
      if (seriesId != null) {
        title = await service.getItem(seriesId);
      } else if (item.genres == null && item.id != null) {
        title = await service.getItem(item.id!);
      }
    } catch (_) {}
    final anime = title.genres?.any((g) => g.toLowerCase() == 'anime') ?? false;

    String? original;
    final tmdbId = int.tryParse(title.providerIds?['Tmdb']?.toString() ?? '');
    final key = ref.read(apiKeysProvider).tmdb;
    if (tmdbId != null && key.isNotEmpty) {
      final type = title.type == BaseItemKind.series || seriesId != null
          ? 'tv'
          : 'movie';
      original = await ref
          .read(tmdbServiceProvider)
          .originalLanguage(type, tmdbId, key);
    }
    if (original == null && anime) original = 'ja';
    return (anime: anime, original: original);
  }

  /// Open on the viewer's preferred spoken language and subtitles. Anime and
  /// foreign-language titles can override the general choice (Settings →
  /// Accessibility): "Original" audio, a dub language, or subtitles forced off.
  /// A title with no matching track is left as the container opened it —
  /// silence is the right answer here, not a guess at a near-enough language.
  Future<void> _applyLanguagePrefs() async {
    if (_languagePrefsApplied || _languagePrefsRunning) return;
    final c = _controller;
    if (c == null) return;
    final prefs = ref.read(playbackPrefsProvider);
    final hasRules = !prefs.anime.isEmpty || !prefs.foreign.isEmpty;
    if (prefs.audioLanguage.isEmpty &&
        prefs.subtitleLanguage.isEmpty &&
        !hasRules) {
      _languagePrefsApplied = true;
      return;
    }
    _languagePrefsRunning = true;
    try {
      final tracks = await c.tracks();
      // Nothing to choose between yet: the track list arrives empty before the
      // media is prepared, and this listener fires again when it isn't.
      if (tracks.audio.isEmpty && tracks.subtitle.isEmpty) return;
      _languagePrefsApplied = true;

      var audioWant = prefs.audioLanguage;
      var subWant = prefs.subtitleLanguage;
      String? original;
      if (hasRules) {
        final info = await (_titleLanguage ?? _resolveTitleLanguage()).timeout(
          const Duration(seconds: 4),
          onTimeout: () => (anime: false, original: null),
        );
        if (!mounted || _controller != c) return;
        // No TMDB answer: the first audio track is the original in nearly
        // every release (dual-audio anime puts Japanese first).
        original =
            info.original ??
            (tracks.audio.isNotEmpty ? tracks.audio.first.language : null);
        final home = prefs.audioLanguage.isEmpty ? 'en' : prefs.audioLanguage;
        final foreign =
            original != null &&
            original.isNotEmpty &&
            !sameLanguage(original, home);
        final rule = info.anime
            ? prefs.anime
            : foreign
            ? prefs.foreign
            : null;
        if (rule != null) {
          if (rule.audio.isNotEmpty) audioWant = rule.audio;
          if (rule.subtitle.isNotEmpty) subWant = rule.subtitle;
        }
      }

      VideoTrack? pick(List<VideoTrack> from, String tag) {
        final matches = [
          for (final t in from)
            if (sameLanguage(t.language, tag)) t,
        ];
        if (matches.isEmpty) return null;
        // Prefer full subtitles over "Signs & Songs" / forced tracks.
        bool partial(VideoTrack t) {
          final l = t.label.toLowerCase();
          return l.contains('sign') ||
              l.contains('forced') ||
              l.contains('song');
        }

        return matches.firstWhere(
          (t) => !partial(t),
          orElse: () => matches.first,
        );
      }

      final audioTag = audioWant == LanguageRule.original
          ? (original ?? '')
          : audioWant;
      if (audioTag.isNotEmpty) {
        final audio = pick(tracks.audio, audioTag);
        if (audio != null && !audio.selected) await c.setAudioTrack(audio.id);
      }

      if (subWant == LanguageRule.off) {
        if (tracks.subtitle.any((t) => t.selected)) {
          await c.setSubtitleTrack(null);
        }
      } else if (subWant.isNotEmpty) {
        final subtitle = pick(tracks.subtitle, subWant);
        if (subtitle != null && !subtitle.selected) {
          await c.setSubtitleTrack(subtitle.id);
        }
      }
    } finally {
      _languagePrefsRunning = false;
    }
  }

  void _onValue() {
    final c = _controller;
    if (c == null) return;
    final v = c.value;
    // Let the idle screensaver know a video is on, so it won't fade an opaque
    // overlay over it. A paused player leaves this false on purpose so the
    // screensaver can still cover a frozen frame after the idle timeout.
    //
    // Gated on playWhenReady, *not* isPlaying: ExoPlayer drops isPlaying to
    // false every time it stalls to buffer, and a stall that happened to
    // coincide with the screensaver's idle check let it cover a running film —
    // which is why the movie would "just stop and the screensaver start" partway
    // through. playWhenReady is the user's intent and rides straight through a
    // stall, so only a real pause opens the door.
    if (v.playWhenReady != _markedPlaying) {
      _markedPlaying = v.playWhenReady;
      ref.read(videoPlayingProvider.notifier).state = v.playWhenReady;
    }
    if (v.aspectRatio != _aspect && v.aspectRatio > 0) {
      setState(() => _aspect = v.aspectRatio);
    }
    if (v.position > _maxPosition) _maxPosition = v.position;
    // A prompt that turns up takes the d-pad, whether or not the controls are
    // showing — it's the thing the viewer is about to want. Before this it
    // only *looked* selected with the controls down, and any arrow press
    // brought the controls up and moved focus onto them, so Watch Credits
    // (and, with the controls up, the prompt itself) could never be reached.
    final prompt = _promptAt(v.position, v.duration);
    if (prompt != _shownPrompt) {
      _shownPrompt = prompt;
      if (prompt != null) {
        setState(() {
          _promptCol = 0;
          // Post-play is a screen of its own, like Netflix's: the scrubber
          // and transport buttons go away rather than sharing the screen.
          if (prompt == _Prompt.playNext) _controlsVisible = false;
        });
      }
    }
    if (v.isCompleted && !_completedHandled) {
      _completedHandled = true;
      _onCompleted();
    }
  }

  void _onCompleted() {
    final id = widget.item.id;
    if (id != null && widget.trailerUrl == null) {
      final service = ref.read(jellyfinServiceProvider);
      final end = _controller?.value.duration ?? _maxPosition;
      service.reportPlaybackStopped(
        id,
        end,
        playSessionId: _session?.playSessionId,
        mediaSourceId: _session?.mediaSourceId,
      );
      service.markPlayed(id);
      _stoppedReported = true;
      _container?.invalidate(homeDataProvider);
    }
    if (widget.item.type == BaseItemKind.episode) {
      _playNextOrExit();
    } else if (mounted) {
      _leave();
    }
  }

  Future<void> _playNextOrExit() async {
    final service = ref.read(jellyfinServiceProvider);
    final next = await service.nextEpisode(widget.item);
    if (!mounted) return;
    await _teardownForNav();
    if (!mounted) return;
    if (next != null) {
      Navigator.of(
        context,
      ).pushReplacement(PlayerScreen.route(next, startFromBeginning: true));
    } else {
      _leave();
    }
  }

  Future<void> _teardownForNav() async {
    _reportStopped();
    _progressTimer?.cancel();
    final c = _controller;
    if (c != null) {
      c.removeListener(_onValue);
      await c.pause();
    }
  }

  void _matchDisplayFps() {
    // Prefer the precise fps from the server's PlaybackInfo (e.g. 23.976); fall
    // back to the item DTO's video stream fps.
    double? fps = _session?.frameRate;
    if (fps == null || fps <= 0) {
      for (final s in widget.item.mediaStreams ?? const <MediaStream>[]) {
        if (s.type == MediaStreamType.video) {
          fps = s.realFrameRate ?? s.averageFrameRate;
          break;
        }
      }
    }
    if (fps != null && fps > 0) {
      DisplayMode.matchContent(fps);
    }
  }

  void _reportProgress() {
    final id = widget.item.id;
    final c = _controller;
    if (id == null || widget.trailerUrl != null || c == null) return;
    ref
        .read(jellyfinServiceProvider)
        .reportPlaybackProgress(
          id,
          c.value.position,
          isPaused: !c.value.isPlaying,
          playSessionId: _session?.playSessionId,
          mediaSourceId: _session?.mediaSourceId,
        );
  }

  /// Whether [position] is in the closing credits: past the outro marker, or
  /// with no marker, in the last 45 seconds (the same stretch that shows the
  /// Next Episode prompt).
  bool _inCredits(Duration position) {
    final outro = _outroStart;
    if (outro != null && outro > Duration.zero) return position >= outro;
    final duration = _controller?.value.duration ?? Duration.zero;
    if (duration <= Duration.zero || position <= Duration.zero) return false;
    return duration - position <= const Duration(seconds: 45);
  }

  bool _stoppedReported = false;
  Future<void> _reportStopped() async {
    if (_stoppedReported) return;
    _stoppedReported = true;
    final id = widget.item.id;
    if (id == null || widget.trailerUrl != null) return;
    final container = _container;
    if (container == null) return;
    final pos = _controller?.value.position ?? Duration.zero;
    var reportPos = (pos <= Duration.zero && _maxPosition > Duration.zero)
        ? _maxPosition
        : pos;
    // Stopping in the credits — Next Episode firing at the outro, or backing
    // out of post-play — is a finished episode. Jellyfin only counts it as
    // played past 90%, and anime credits + preview often start earlier than
    // that, which left whole series showing as part-watched. Report the end
    // and mark it played outright.
    final finished = _inCredits(reportPos);
    final duration = _controller?.value.duration ?? Duration.zero;
    if (finished && duration > reportPos) reportPos = duration;
    final service = container.read(jellyfinServiceProvider);
    try {
      await service.reportPlaybackStopped(
        id,
        reportPos,
        playSessionId: _session?.playSessionId,
        mediaSourceId: _session?.mediaSourceId,
      );
      // After the stop report, so its position can't overwrite the flag.
      if (finished) await service.markPlayed(id);
    } finally {
      container.invalidate(homeDataProvider);
    }
  }

  void _leave() {
    _reportStopped();
    _hideTimer?.cancel();
    _progressTimer?.cancel();
    // Straight out: the route has no reverse fade (see [PlayerScreen.route]),
    // so there's nothing to hold a frame for. Blanking the screen first and
    // popping a frame later — the earlier fix for the platform view not fading
    // — showed as its own black stage, then a glimpse of the page, then black
    // again while the video surface tore down.
    Navigator.of(context).pop();
  }

  /// Netflix's model: the controls are the *pause* screen. Pausing brings
  /// them up with the scrubber selected; playing puts them away.
  void _showPause() {
    _controller?.pause();
    _hideTimer?.cancel();
    setState(() {
      _controlsVisible = true;
      _row = 0;
    });
  }

  void _resume() {
    _controller?.play();
    _hideTimer?.cancel();
    setState(() => _controlsVisible = false);
  }

  /// Netflix-style scrubbing: Left/Right pause the video and walk a preview
  /// position over the trickplay thumbnails instead of seeking the stream
  /// on every press (each real seek flushes the decoder and rebuffers, which
  /// is what made scrubbing crawl). Select seeks once, to here; Back cancels.
  /// Null when not scrubbing.
  Duration? _scrubTo;

  /// Whether the video was playing when scrubbing began, so committing or
  /// cancelling resumes it.
  bool _scrubResume = false;

  /// The thumbnail sheet layout for this item, once the manifest has loaded.
  _Trickplay? _trickplay;

  /// Start scrubbing (pausing the video), or take another step: one 10-second
  /// mark per press, as on Netflix. Holding the button just repeats it.
  void _scrub(int direction) {
    final c = _controller;
    if (c == null) return;
    final v = c.value;
    if (_scrubTo == null) {
      _scrubResume = v.playWhenReady;
      if (_scrubResume) c.pause();
      _scrubTo = v.position;
    }
    // Land on the 10-second marks, not 10s from wherever playback was:
    // from 10:58, Right goes to 11:00, then 11:10. Every stop then lines up
    // with a trickplay frame (Jellyfin takes one every 10s).
    const stepMs = 10000;
    final ms = _scrubTo!.inMilliseconds;
    final snapped = direction > 0
        ? (ms ~/ stepMs + 1) * stepMs
        : ((ms + stepMs - 1) ~/ stepMs - 1) * stepMs;
    var to = Duration(milliseconds: snapped);
    if (to < Duration.zero) to = Duration.zero;
    if (v.duration > Duration.zero && to > v.duration) to = v.duration;
    _hideTimer?.cancel();
    setState(() {
      _scrubTo = to;
      _row = 0;
      _controlsVisible = true;
    });
  }

  /// Seek once, to the scrubbed position, and carry on.
  void _commitScrub() {
    final to = _scrubTo;
    final c = _controller;
    if (to == null || c == null) return;
    c.seekTo(to);
    c.play();
    _hideTimer?.cancel();
    setState(() {
      _scrubTo = null;
      _controlsVisible = false;
    });
  }

  /// Drop the scrub and pick up where the video was.
  void _cancelScrub() {
    if (_scrubTo == null) return;
    if (_scrubResume) {
      // Scrubbing began mid-playback: carry on as if nothing happened.
      _controller?.play();
      setState(() {
        _scrubTo = null;
        _controlsVisible = false;
      });
    } else {
      // Began on the pause screen: back to it, unmoved.
      setState(() => _scrubTo = null);
    }
  }

  Future<void> _playNext() async {
    final service = ref.read(jellyfinServiceProvider);
    final next = await service.nextEpisode(widget.item);
    if (!mounted || next == null) return;
    await _teardownForNav();
    if (!mounted) return;
    Navigator.of(
      context,
    ).pushReplacement(PlayerScreen.route(next, startFromBeginning: true));
  }

  /// A panel (More Info, Episodes, Audio & Subtitles) is open over the
  /// pause screen, which steps aside rather than ghosting through it.
  bool _panelOpen = false;

  Future<T?> _panel<T>(Future<T?> Function() open) async {
    setState(() => _panelOpen = true);
    try {
      return await open();
    } finally {
      if (mounted) setState(() => _panelOpen = false);
    }
  }

  /// A track as the panel lists it: the language spelled out ("English",
  /// not "en"), with the file's own label after it when that adds something
  /// ("English (SDH)"). A label that already names the language stands alone.
  static String _trackName(VideoTrack t) {
    final lang = languageName(t.language);
    final label = t.label.trim();
    if (lang.isEmpty) return t.display;
    if (label.isEmpty) return lang;
    if (label.toLowerCase().contains(lang.toLowerCase())) return label;
    return '$lang ($label)';
  }

  /// Netflix's Audio & Subtitles panel: both lists side by side. Picking a
  /// track applies it and closes the panel.
  Future<void> _showAudioSubtitles() async {
    final c = _controller;
    if (c == null) return;
    final tracks = await c.tracks();
    if (!mounted) return;
    final audio = tracks.audio;
    final subs = tracks.subtitle;
    await _panel(
      () => showGeneralDialog<void>(
        context: context,
        barrierColor: const Color(0xB3000000),
        barrierDismissible: true,
        barrierLabel: 'Audio & Subtitles',
        transitionDuration: const Duration(milliseconds: 180),
        pageBuilder: (ctx, _, _) => _AvPanel(
          audio: [for (final t in audio) (_trackName(t), t.selected)],
          subtitles: [
            ('Off', !subs.any((t) => t.selected)),
            for (final t in subs) (_trackName(t), t.selected),
          ],
          onAudio: (i) {
            c.setAudioTrack(audio[i].id);
            Navigator.of(ctx).pop();
          },
          onSubtitle: (i) {
            c.setSubtitleTrack(i == 0 ? null : subs[i - 1].id);
            Navigator.of(ctx).pop();
          },
        ),
      ),
    );
  }

  /// Netflix's More Info: the title, its line, and the synopsis over a dark
  /// fade, with the video still paused behind.
  Future<void> _showMoreInfo() {
    return _panel(
      () => showGeneralDialog<void>(
        context: context,
        barrierColor: const Color(0x00000000),
        barrierDismissible: true,
        barrierLabel: 'More Info',
        transitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (ctx, _, _) => _MoreInfoPanel(item: widget.item),
      ),
    );
  }

  /// Netflix's Episodes: the season as a row of stills. Picking one plays it
  /// (from its saved position, if any).
  Future<void> _showEpisodes() async {
    final item = widget.item;
    final seriesId = item.seriesId;
    if (seriesId == null) return;
    final service = ref.read(jellyfinServiceProvider);
    List<BaseItemDto> eps;
    try {
      eps = await service.getEpisodes(seriesId, seasonId: item.seasonId);
    } catch (_) {
      return;
    }
    if (!mounted || eps.isEmpty) return;
    final picked = await _panel(
      () => showGeneralDialog<BaseItemDto>(
        context: context,
        barrierColor: const Color(0x00000000),
        barrierDismissible: true,
        barrierLabel: 'Episodes',
        transitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (ctx, _, _) => _EpisodesPanel(
          episodes: eps,
          currentId: item.id,
          seasonName: item.seasonName,
          onPick: (ep) => Navigator.of(ctx).pop(ep),
        ),
      ),
    );
    if (picked == null || !mounted || picked.id == item.id) return;
    await _teardownForNav();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(PlayerScreen.route(picked));
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.backspace ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.browserBack) {
      // Claim first either way: Back arrives twice (see BackGate), and the
      // echo must not leave the player after this press cancelled a scrub.
      if (!BackGate.claim()) return KeyEventResult.handled;
      if (_scrubTo != null) {
        _cancelScrub();
      } else {
        _leave();
      }
      return KeyEventResult.handled;
    }

    final isSelect =
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space;

    final isSide =
        key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight;
    final direction = key == LogicalKeyboardKey.arrowRight ? 1 : -1;
    if (_scrubTo != null) {
      if (isSide) {
        _scrub(direction);
      } else {
        _commitScrub();
      }
      return KeyEventResult.handled;
    }

    // The post-play screen owns the d-pad outright: Watch credits and Next
    // Episode side by side, Back above them. The OSD never comes up over it.
    if (_currentPrompt == _Prompt.playNext) {
      if (isSelect) {
        _pressPrompt(_Prompt.playNext);
        return KeyEventResult.handled;
      }
      final to = switch (key) {
        LogicalKeyboardKey.arrowLeft when _promptCol == 0 => 1,
        LogicalKeyboardKey.arrowRight when _promptCol == 1 => 0,
        LogicalKeyboardKey.arrowUp when _promptCol != 2 => 2,
        LogicalKeyboardKey.arrowDown when _promptCol == 2 => 0,
        _ => _promptCol,
      };
      if (to != _promptCol) setState(() => _promptCol = to);
      return KeyEventResult.handled;
    }

    final up = key == LogicalKeyboardKey.arrowUp;
    final down = key == LogicalKeyboardKey.arrowDown;

    if (!_controlsVisible) {
      // Playing. Left/Right scrub straight away; Select or Down pause and
      // bring up the pause screen. A Skip Intro button on screen is the one
      // exception: Select presses it.
      if (isSide) {
        _scrub(direction);
      } else if (isSelect) {
        final prompt = _currentPrompt;
        prompt != null ? _pressPrompt(prompt) : _showPause();
      } else if (down) {
        _showPause();
      }
      return KeyEventResult.handled;
    }

    // The pause screen: icons above the scrubber, text buttons below.
    switch (_row) {
      case 1:
        if (up) {
          _resume();
        } else if (down) {
          setState(() => _row = 0);
        } else if (isSide) {
          setState(
            () => _col = (_col + direction).clamp(0, _buttons.length - 1),
          );
        } else if (isSelect && _col < _buttons.length) {
          _buttons[_col].onTap();
        }
      case 3:
        if (up) {
          setState(() => _row = 0);
        } else if (isSide) {
          setState(
            () => _bcol = (_bcol + direction).clamp(0, _bottom.length - 1),
          );
        } else if (isSelect && _bcol < _bottom.length) {
          _bottom[_bcol].onTap();
        }
      default:
        if (isSide) {
          _scrub(direction);
        } else if (isSelect) {
          _resume();
        } else if (up && _buttons.isNotEmpty) {
          setState(() {
            _row = 1;
            _col = _col.clamp(0, _buttons.length - 1);
          });
        } else if (down && _bottom.isNotEmpty) {
          setState(() {
            _row = 3;
            _bcol = _bcol.clamp(0, _bottom.length - 1);
          });
        }
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _ratingShowTimer?.cancel();
    _ratingHideTimer?.cancel();
    _freeImagesTimer?.cancel();
    _progressTimer?.cancel();
    // Also done by [DisplayModeObserver] when this route pops — see there for
    // why the restore does not hang on this one callback.
    DisplayMode.restoreUi();
    _reportStopped();
    // Leaving the player: the screensaver's idle clock starts fresh again.
    ref.read(videoPlayingProvider.notifier).state = false;
    final c = _controller;
    if (c != null) {
      c.removeListener(_onValue);
      c.tracksRevision.removeListener(_applyLanguagePrefs);
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isEpisode = widget.item.type == BaseItemKind.episode;
    _buttons = [
      _OsdBtn(Icons.replay_rounded, () {
        _controller?.seekTo(Duration.zero);
        _resume();
      }, label: 'Restart'),
      if (isEpisode && _next != null)
        _OsdBtn(Icons.skip_next_outlined, _playNext, label: 'Next Episode'),
      _OsdBtn(
        Icons.speaker_notes_outlined,
        _showAudioSubtitles,
        label: 'Audio & Subtitles',
      ),
    ];
    _bottom = [
      _OsdBtn(Icons.info_outline_rounded, _showMoreInfo, label: 'More Info'),
      if (isEpisode && widget.item.seriesId != null)
        _OsdBtn(Icons.video_library_outlined, _showEpisodes, label: 'Episodes'),
    ];
    if (_col >= _buttons.length) _col = _buttons.length - 1;
    if (_bcol >= _bottom.length) _bcol = _bottom.length - 1;

    // Build the native video widget once; keep it stable across rebuilds.
    if (_url != null) {
      _videoWidget ??= NativeVideoPlayer(
        url: _url!,
        startMs: _startMs,
        onCreated: _onControllerCreated,
      );
    }
    final controller = _controller;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !BackGate.claim()) return;
        if (_scrubTo != null) {
          _cancelScrub();
        } else {
          _leave();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          autofocus: true,
          onKeyEvent: _handleKey,
          child: MouseRegion(
            child: GestureDetector(
              onTap: () => _controlsVisible ? _resume() : _showPause(),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (_error != null)
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Text(
                          _error!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: VixeoColors.textSecondary,
                            fontSize: 18,
                          ),
                        ),
                      ),
                    )
                  else if (_videoWidget != null)
                    // The platform view is sized to the picture, not the screen,
                    // so the letterbox bars are just this Scaffold's black
                    // showing through — ordinary Flutter paint. The native view
                    // punches a hole in the Flutter scene wherever it sits, and
                    // that hole doesn't reliably show what's painted beneath it,
                    // so it must not cover anything but the video itself.
                    Center(
                      child: AspectRatio(
                        aspectRatio: _aspect,
                        child: _videoWidget!,
                      ),
                    )
                  else
                    const Center(
                      child: CircularProgressIndicator(color: Colors.white),
                    ),

                  // Buffering spinner: shown before the first frame and whenever
                  // the stream is rebuffering (e.g. after a seek).
                  if (controller != null)
                    ValueListenableBuilder<NativeVideoValue>(
                      valueListenable: controller,
                      builder: (_, v, _) => v.isBuffering && v.error == null
                          ? const Center(
                              child: CircularProgressIndicator(
                                color: Colors.white,
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),

                  if (controller != null)
                    _Osd(
                      controller: controller,
                      item: widget.item,
                      visible:
                          _controlsVisible &&
                          !_panelOpen &&
                          _shownPrompt != _Prompt.playNext,
                      row: _row,
                      buttons: _buttons,
                      col: _col,
                      bottom: _bottom,
                      bcol: _bcol,
                      scrubTo: _scrubTo,
                      trickplay: _trickplay,
                      logoUrl: ref
                          .read(jellyfinServiceProvider)
                          .imageUrl(
                            widget.item.seriesId ?? widget.item.id ?? '',
                            type: 'Logo',
                            maxWidth: 720,
                          ),
                    ),
                  // Above the OSD so its gradient never dims it. Driven straight off the
                  // position, so it appears and clears on its own.
                  if (controller != null)
                    ValueListenableBuilder<NativeVideoValue>(
                      valueListenable: controller,
                      builder: (_, v, _) {
                        final prompt = _promptAt(v.position, v.duration);
                        if (prompt == null) return const SizedBox.shrink();
                        final prefs = ref.watch(playbackPrefsProvider);
                        // With the OSD down the prompt is the only target, so
                        // it reads as focused; with the OSD up it's a row you
                        // walk down to.
                        // A filling button counts *itself* down; a static one
                        // waits to be pressed.
                        final fill = _autoFires(prompt)
                            ? prompt.fill ?? prefs.fill
                            : null;
                        if (prompt == _Prompt.playNext) {
                          return _PostPlay(
                            focused: _promptCol,
                            fill: fill,
                            // Pausing pauses the fill: nothing should move on
                            // while the viewer has stopped to look.
                            paused: !v.isPlaying,
                            onNext: () => _firePrompt(prompt),
                            onWatchCredits: _watchCredits,
                            onBack: _leave,
                          );
                        }
                        // Skip Intro lives on the playing screen only; the
                        // pause screen and a scrub have their own controls.
                        if (_controlsVisible) return const SizedBox.shrink();
                        return _PromptRow(
                          prompt: prompt,
                          fill: fill,
                          paused: !v.isPlaying,
                          focused: true,
                          raised: false,
                          onFire: () => _firePrompt(prompt),
                        );
                      },
                    ),

                  _RatingBadge(
                    rating: widget.item.officialRating,
                    visible: _ratingVisible && !_controlsVisible,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The two things playback offers to do for you: jump the intro, or move on to
/// the next episode.
enum _Prompt {
  skipIntro,
  playNext;

  String get label => switch (this) {
    _Prompt.skipIntro => 'Skip Intro',
    _Prompt.playNext => 'Next Episode',
  };

  IconData get icon => switch (this) {
    _Prompt.skipIntro => Icons.fast_forward_rounded,
    _Prompt.playNext => Icons.play_arrow,
  };

  /// A fixed countdown, overriding the Countdown setting. Next Episode takes
  /// Netflix's unhurried 15 seconds — long enough to catch the last of the
  /// credits' first card — where Skip Intro wants to be quick.
  Duration? get fill => switch (this) {
    _Prompt.skipIntro => null,
    _Prompt.playNext => const Duration(seconds: 15),
  };
}

/// Skip Intro: one button, bottom-right and clear of the OSD's scrubber.
class _PromptRow extends StatelessWidget {
  const _PromptRow({
    required this.prompt,
    required this.fill,
    required this.paused,
    required this.focused,
    required this.raised,
    required this.onFire,
  });

  final _Prompt prompt;

  /// How long the button takes to fill before firing itself. Null means it
  /// never fires on its own.
  final Duration? fill;
  final bool paused;
  final bool focused;

  /// The OSD is up, so the row lifts clear of its scrubber; otherwise it sits
  /// low in the corner where Netflix keeps it.
  final bool raised;
  final VoidCallback onFire;

  @override
  Widget build(BuildContext context) {
    return AnimatedPositioned(
      duration: VixeoMotion.fast,
      curve: Curves.easeOutCubic,
      right: 64,
      bottom: raised ? 196 : 72,
      child: _PillButton(
        key: ValueKey(prompt),
        label: prompt.label,
        icon: prompt.icon,
        focused: focused,
        fill: fill,
        paused: paused,
        onPressed: onFire,
        onFilled: onFire,
      ),
    );
  }
}

/// The post-play screen that takes over when the credits start, after
/// Netflix's: no scrubber, a dark fade along the bottom, Back top-left, and
/// Watch credits beside Next Episode bottom-right. Next Episode starts focused
/// and fills toward rolling over; moving off it holds the fill.
class _PostPlay extends StatelessWidget {
  const _PostPlay({
    required this.focused,
    required this.fill,
    required this.paused,
    required this.onNext,
    required this.onWatchCredits,
    required this.onBack,
  });

  /// 0 = Next Episode, 1 = Watch credits, 2 = Back.
  final int focused;
  final Duration? fill;
  final bool paused;
  final VoidCallback onNext;
  final VoidCallback onWatchCredits;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
        builder: (_, t, child) => Opacity(opacity: t, child: child),
        child: Stack(
          children: [
            // Scrims: enough at the bottom for the buttons and in the
            // top-left for Back, while the credits stay readable between.
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [Color(0xCC000000), Color(0x00000000)],
                    stops: [0.0, 0.38],
                  ),
                ),
              ),
            ),
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: Alignment.topLeft,
                    radius: 0.9,
                    colors: [Color(0x99000000), Color(0x00000000)],
                  ),
                ),
              ),
            ),
            Positioned(
              left: 64,
              top: 56,
              child: _PillButton(
                label: 'Back',
                icon: Icons.undo_rounded,
                focused: focused == 2,
                ghost: true,
                onPressed: onBack,
              ),
            ),
            Positioned(
              right: 64,
              bottom: 72,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _PillButton(
                    label: 'Watch credits',
                    icon: Icons.notes_rounded,
                    focused: focused == 1,
                    onPressed: onWatchCredits,
                  ),
                  const SizedBox(width: 24),
                  _PillButton(
                    label: 'Next Episode',
                    icon: Icons.play_arrow_rounded,
                    focused: focused == 0,
                    fill: fill,
                    paused: paused,
                    onPressed: onNext,
                    onFilled: onNext,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A Netflix-style button: a rounded rectangle, solid white with black ink
/// when focused and translucent grey with white ink when not, so whichever one
/// is white is the one Select will press. With a [fill] it counts down while
/// focused: a light grey ground the white sweeps across, firing [onFilled] when full. Moving focus off
/// holds the sweep where it is.
class _PillButton extends StatefulWidget {
  const _PillButton({
    super.key,
    required this.label,
    required this.focused,
    required this.onPressed,
    this.icon,
    this.fill,
    this.paused = false,
    this.ghost = false,
    this.onFilled,
  });

  final String label;
  final IconData? icon;
  final bool focused;

  /// Time to fill. Null leaves the button static — it only acts when pressed.
  final Duration? fill;

  /// Holds the fill where it is (playback is paused).
  final bool paused;

  /// No pill at all until focused, like Netflix's Back.
  final bool ghost;

  final VoidCallback onPressed;
  final VoidCallback? onFilled;

  @override
  State<_PillButton> createState() => _PillButtonState();
}

class _PillButtonState extends State<_PillButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: widget.fill ?? Duration.zero,
  );
  bool _fired = false;

  @override
  void initState() {
    super.initState();
    _c.addStatusListener((status) {
      if (status != AnimationStatus.completed || _fired) return;
      _fired = true;
      widget.onFilled?.call();
    });
    _sync();
  }

  @override
  void didUpdateWidget(covariant _PillButton old) {
    super.didUpdateWidget(old);
    if (widget.fill != old.fill) {
      _c.duration = widget.fill ?? Duration.zero;
    }
    _sync();
  }

  bool get _filling {
    final fill = widget.fill;
    return fill != null && fill > Duration.zero;
  }

  /// Run, hold or stay put, per the current props.
  void _sync() {
    if (!_filling || widget.paused || !widget.focused) {
      _c.stop();
    } else if (!_c.isAnimating && _c.value < 1) {
      _c.forward();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final focused = widget.focused;
    // A counting-down button is always lit, as on Netflix: a light-grey
    // ground the white wipes across, with dark ink from the first frame, so
    // it reads as the selected one before the sweep has got anywhere.
    final sweeping = focused && _filling;
    final radius = BorderRadius.circular(VixeoSpace.buttonRadius);
    return Semantics(
      button: true,
      label: widget.label,
      selected: focused,
      child: GestureDetector(
        onTap: widget.onPressed,
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: focused ? 1 : 0),
          duration: VixeoMotion.fast,
          curve: Curves.easeOutCubic,
          builder: (context, t, _) {
            final rest = widget.ghost
                ? const Color(0x00000000)
                : const Color(0xB35A5A5C);
            final ground = sweeping
                ? const Color(0xFFA8A8AA)
                : Color.lerp(rest, VixeoColors.focusFill, t)!;
            final ink = VixeoFocus.ink(t);
            return Container(
              height: 64,
              constraints: BoxConstraints(minWidth: widget.ghost ? 0 : 220),
              decoration: BoxDecoration(
                color: ground,
                borderRadius: radius,
                boxShadow: widget.ghost && t == 0
                    ? null
                    : const [
                        BoxShadow(
                          color: Color(0x40000000),
                          blurRadius: 16,
                          offset: Offset(0, 4),
                        ),
                      ],
              ),
              child: ClipRRect(
                borderRadius: radius,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    // The sweep. FractionallySizedBox, not Align.widthFactor:
                    // the stack hands its children tight constraints, under
                    // which Align ignores widthFactor and the "fill" was full
                    // from the first frame.
                    if (sweeping)
                      Positioned.fill(
                        child: AnimatedBuilder(
                          animation: _c,
                          builder: (_, _) => FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: _c.value.clamp(0.0, 1.0),
                            child: const ColoredBox(
                              color: VixeoColors.focusFill,
                            ),
                          ),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 32),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (widget.icon != null) ...[
                            Icon(widget.icon, color: ink, size: 36),
                            const SizedBox(width: 10),
                          ],
                          Text(
                            widget.label,
                            style: TextStyle(
                              color: ink,
                              fontSize: 26,
                              fontWeight: FontWeight.w600,
                              height: 1,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// The "Rated TV-MA" intro card that fades on in the top-left when a title
/// first opens.
class _RatingBadge extends StatelessWidget {
  const _RatingBadge({required this.rating, required this.visible});

  final String? rating;
  final bool visible;

  @override
  Widget build(BuildContext context) {
    final label = rating?.trim();
    if (label == null || label.isEmpty) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.topLeft,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(48, 40, 0, 0),
          child: IgnorePointer(
            child: AnimatedOpacity(
              opacity: visible ? 1 : 0,
              duration: const Duration(milliseconds: 600),
              curve: Curves.easeOut,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 4,
                    height: 34,
                    decoration: BoxDecoration(
                      gradient: VixeoColors.aurora,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Text(
                    'Rated $label',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 26,
                      fontWeight: FontWeight.w600,
                      shadows: [Shadow(color: Colors.black87, blurRadius: 12)],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Netflix's pause screen. Bottom-left: the title's logo, the episode line,
/// and the icon row; then the full-width scrubber with the time under each
/// end; then More Info / Episodes. While scrubbing it's only the scrubber and
/// the frame strip above it.
class _Osd extends StatelessWidget {
  const _Osd({
    required this.controller,
    required this.item,
    required this.visible,
    required this.row,
    required this.buttons,
    required this.col,
    required this.bottom,
    required this.bcol,
    required this.scrubTo,
    required this.trickplay,
    required this.logoUrl,
  });

  final NativeVideoController controller;
  final BaseItemDto item;
  final bool visible;

  /// 0 scrubber, 1 icons, 3 text buttons.
  final int row;
  final List<_OsdBtn> buttons;
  final int col;
  final List<_OsdBtn> bottom;
  final int bcol;

  /// The preview position while scrubbing; null otherwise.
  final Duration? scrubTo;
  final _Trickplay? trickplay;
  final String logoUrl;

  static const double _side = 150;

  String get _line {
    if (item.type == BaseItemKind.episode) {
      final s = item.parentIndexNumber;
      final e = item.indexNumber;
      final tag = (s != null && e != null) ? 'S$s E$e: ' : '';
      return '$tag${item.name ?? ''}';
    }
    return '';
  }

  String get _title =>
      (item.type == BaseItemKind.episode ? item.seriesName : item.name) ?? '';

  @override
  Widget build(BuildContext context) {
    final scrubbing = scrubTo != null;
    final full = visible && !scrubbing;
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: const Duration(milliseconds: 200),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Netflix keeps the picture bright: just enough fade along the
            // bottom and in the bottom-left for the text to read.
            AnimatedOpacity(
              opacity: full ? 1 : 0.6,
              duration: const Duration(milliseconds: 200),
              child: const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [Color(0xB3000000), Color(0x00000000)],
                    stops: [0.0, 0.6],
                  ),
                ),
              ),
            ),
            Positioned(
              left: _side,
              right: _side,
              bottom: 64,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (full) ...[
                    _Logo(url: logoUrl, title: _title),
                    if (_line.isNotEmpty) ...[
                      const SizedBox(height: 18),
                      Text(
                        _line,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 28,
                          fontWeight: FontWeight.w500,
                          shadows: [
                            Shadow(color: Color(0x99000000), blurRadius: 10),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 26),
                    Row(
                      children: [
                        for (var i = 0; i < buttons.length; i++)
                          _OsdIcon(
                            btn: buttons[i],
                            focused: row == 1 && col == i,
                          ),
                      ],
                    ),
                    const SizedBox(height: 18),
                  ],
                  if (scrubbing)
                    _ScrubStrip(
                      at: scrubTo!,
                      duration: controller.value.duration,
                      trickplay: trickplay,
                    ),
                  _Scrubber(
                    controller: controller,
                    focused: row == 0,
                    scrubTo: scrubTo,
                  ),
                  if (full) ...[
                    const SizedBox(height: 22),
                    Row(
                      children: [
                        for (var i = 0; i < bottom.length; i++)
                          _OsdText(
                            btn: bottom[i],
                            focused: row == 3 && bcol == i,
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The title's logo art, or its name in large type when there isn't one.
class _Logo extends StatelessWidget {
  const _Logo({required this.url, required this.title});
  final String url;
  final String title;

  @override
  Widget build(BuildContext context) {
    final fallback = Text(
      title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 52,
        fontWeight: FontWeight.w800,
        height: 1.05,
        shadows: [Shadow(color: Color(0x99000000), blurRadius: 14)],
      ),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 560, maxHeight: 150),
      child: Image.network(
        url,
        fit: BoxFit.contain,
        alignment: Alignment.bottomLeft,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }
}

/// An icon above the scrubber: the detail page's [ExpandingAction], a glass
/// circle that opens into a labelled teal pill under the cursor, so the
/// player's buttons are the same buttons as everywhere else.
class _OsdIcon extends StatelessWidget {
  const _OsdIcon({required this.btn, required this.focused});
  final _OsdBtn btn;
  final bool focused;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 16),
      child: ExpandingAction(
        icon: btn.icon ?? Icons.circle_outlined,
        label: btn.label,
        on: false,
        focused: focused,
        onTap: btn.onTap,
      ),
    );
  }
}

/// A button under the scrubber: the detail page's [ActionPill] with its label
/// always showing. Glass at rest, the teal gradient under the cursor.
class _OsdText extends StatelessWidget {
  const _OsdText({required this.btn, required this.focused});
  final _OsdBtn btn;
  final bool focused;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 16),
      child: GestureDetector(
        onTap: btn.onTap,
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: focused ? 1 : 0),
          duration: VixeoMotion.step,
          curve: VixeoMotion.glide,
          builder: (_, t, _) => ActionPill(
            icon: btn.icon ?? Icons.circle_outlined,
            label: btn.label,
            on: false,
            lit: t,
            open: 1,
          ),
        ),
      ),
    );
  }
}

/// The full-width bar: played part in the accent, the rest white, a knob
/// when it's selected, and the elapsed time under its left end and the total
/// under its right, as on Netflix.
class _Scrubber extends StatelessWidget {
  const _Scrubber({
    required this.controller,
    required this.focused,
    required this.scrubTo,
  });

  final NativeVideoController controller;
  final bool focused;

  /// Shown in place of the playback position while scrubbing.
  final Duration? scrubTo;

  static String _fmt(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes % 60;
    final s = d.inSeconds % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<NativeVideoValue>(
      valueListenable: controller,
      builder: (context, v, _) {
        final duration = v.duration;
        final position = scrubTo ?? v.position;
        final total = duration.inMilliseconds;
        final frac = total <= 0
            ? 0.0
            : (position.inMilliseconds / total).clamp(0.0, 1.0);
        // The knob shows on the selected bar, but not mid-scrub, where the
        // outlined frame above already marks the spot.
        final knob = focused && scrubTo == null;
        const style = TextStyle(
          color: Colors.white,
          fontSize: 22,
          fontWeight: FontWeight.w600,
          shadows: [Shadow(color: Color(0x99000000), blurRadius: 8)],
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 32,
              child: LayoutBuilder(
                builder: (context, box) {
                  final w = box.maxWidth;
                  return Stack(
                    clipBehavior: Clip.none,
                    alignment: Alignment.centerLeft,
                    children: [
                      Container(
                        height: 6,
                        decoration: BoxDecoration(
                          color: const Color(0xD9FFFFFF),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                      Container(
                        width: w * frac,
                        height: 6,
                        decoration: BoxDecoration(
                          color: VixeoColors.accent,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                      if (knob)
                        Positioned(
                          left: w * frac - 16,
                          child: Container(
                            width: 32,
                            height: 32,
                            decoration: const BoxDecoration(
                              color: Colors.white,
                              shape: BoxShape.circle,
                              boxShadow: [
                                BoxShadow(
                                  color: Color(0x66000000),
                                  blurRadius: 8,
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Text(_fmt(position), style: style),
                const Spacer(),
                Text(_fmt(duration), style: style),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// Audio & Subtitles: two lists side by side, as on Netflix. The current
/// track in each wears a tick; the d-pad walks both columns.
class _AvPanel extends StatelessWidget {
  const _AvPanel({
    required this.audio,
    required this.subtitles,
    required this.onAudio,
    required this.onSubtitle,
  });

  final List<(String, bool)> audio;
  final List<(String, bool)> subtitles;
  final ValueChanged<int> onAudio;
  final ValueChanged<int> onSubtitle;

  Widget _column(
    String title,
    List<(String, bool)> rows,
    ValueChanged<int> on, {
    required bool autofocus,
  }) {
    final selected = rows.indexWhere((r) => r.$2);
    return SizedBox(
      width: 520,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 34,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 18),
          if (rows.isEmpty)
            const Text(
              'Only the original audio',
              style: TextStyle(color: Colors.white60, fontSize: 24),
            )
          else
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: rows.length,
                itemBuilder: (_, i) => _PanelRow(
                  label: rows[i].$1,
                  selected: rows[i].$2,
                  autofocus:
                      autofocus && (selected < 0 ? i == 0 : i == selected),
                  onTap: () => on(i),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 760),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _column('Audio', audio, onAudio, autofocus: audio.isNotEmpty),
              const SizedBox(width: 120),
              _column(
                'Subtitles',
                subtitles,
                onSubtitle,
                autofocus: audio.isEmpty,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PanelRow extends StatefulWidget {
  const _PanelRow({
    required this.label,
    required this.selected,
    required this.autofocus,
    required this.onTap,
  });
  final String label;
  final bool selected;
  final bool autofocus;
  final VoidCallback onTap;

  @override
  State<_PanelRow> createState() => _PanelRowState();
}

class _PanelRowState extends State<_PanelRow> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      autofocus: widget.autofocus,
      onFocusChange: (f) => setState(() => _focused = f),
      onTap: widget.onTap,
      focusColor: Colors.transparent,
      hoverColor: Colors.transparent,
      splashColor: Colors.transparent,
      highlightColor: Colors.transparent,
      child: AnimatedContainer(
        duration: VixeoMotion.fast,
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
        decoration: BoxDecoration(
          color: _focused ? VixeoColors.focusFill : null,
          borderRadius: BorderRadius.circular(VixeoSpace.buttonRadius),
          boxShadow: VixeoFocus.lift(_focused ? 1 : 0),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 40,
              child: widget.selected
                  ? Icon(
                      Icons.check_rounded,
                      size: 28,
                      color: _focused
                          ? VixeoColors.onFocus
                          : VixeoColors.auroraMid,
                    )
                  : null,
            ),
            Expanded(
              child: Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: _focused
                      ? VixeoColors.onFocus
                      : (widget.selected ? Colors.white : Colors.white70),
                  fontSize: 26,
                  fontWeight: widget.selected
                      ? FontWeight.w700
                      : FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// More Info: the title, its details line and synopsis on a dark fade from
/// the left, the paused picture still showing on the right. Back closes it.
class _MoreInfoPanel extends StatelessWidget {
  const _MoreInfoPanel({required this.item});
  final BaseItemDto item;

  @override
  Widget build(BuildContext context) {
    final isEpisode = item.type == BaseItemKind.episode;
    final title = (isEpisode ? item.seriesName : item.name) ?? '';
    final ticks = item.runTimeTicks;
    final mins = ticks == null ? null : ticks ~/ 600000000;
    final details = [
      if (isEpisode &&
          item.parentIndexNumber != null &&
          item.indexNumber != null)
        'S${item.parentIndexNumber} E${item.indexNumber}',
      if (item.productionYear != null) '${item.productionYear}',
      if (mins != null && mins > 0)
        mins >= 60 ? '${mins ~/ 60}h ${mins % 60}m' : '${mins}m',
      if (item.officialRating != null) item.officialRating!,
    ].join('  ·  ');
    return Material(
      type: MaterialType.transparency,
      child: Focus(
        autofocus: true,
        child: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0xF2000000), Color(0xB3000000), Color(0x00000000)],
              stops: [0.0, 0.45, 0.8],
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(150, 0, 0, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 820),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 52,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (isEpisode && (item.name ?? '').isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        item.name!,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 32,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                    if (details.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Text(
                        details,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 24,
                        ),
                      ),
                    ],
                    if ((item.overview ?? '').isNotEmpty) ...[
                      const SizedBox(height: 24),
                      Text(
                        item.overview!,
                        maxLines: 8,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 26,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Episodes: the season as a row of stills along the bottom — the detail
/// page's own [StillCard]s, at its size, stepping with its glide, so the two
/// rows are one design. The episode playing wears the quiet "current" ring.
/// Left/Right walk it, Select plays, Back closes.
class _EpisodesPanel extends ConsumerStatefulWidget {
  const _EpisodesPanel({
    required this.episodes,
    required this.currentId,
    required this.seasonName,
    required this.onPick,
  });

  final List<BaseItemDto> episodes;
  final String? currentId;
  final String? seasonName;
  final ValueChanged<BaseItemDto> onPick;

  @override
  ConsumerState<_EpisodesPanel> createState() => _EpisodesPanelState();
}

class _EpisodesPanelState extends ConsumerState<_EpisodesPanel> {
  late int _i = widget.episodes
      .indexWhere((e) => e.id == widget.currentId)
      .clamp(0, widget.episodes.length - 1);
  final ScrollController _scroll = ScrollController();
  double _step = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _pin(animate: false));
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Same as the detail row's: keep the selection at the left edge, with the
  /// same decelerating glide, which restarts cleanly mid-flight on a fast
  /// run of presses.
  void _pin({bool animate = true}) {
    if (!mounted || !_scroll.hasClients || _step == 0) return;
    final target = (_i * _step).clamp(0.0, _scroll.position.maxScrollExtent);
    if ((target - _scroll.offset).abs() < 0.5) return;
    animate
        ? _scroll.animateTo(
            target,
            duration: VixeoMotion.step,
            curve: VixeoMotion.glide,
          )
        : _scroll.jumpTo(target);
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowLeft ||
        k == LogicalKeyboardKey.arrowRight) {
      final d = k == LogicalKeyboardKey.arrowRight ? 1 : -1;
      final to = (_i + d).clamp(0, widget.episodes.length - 1);
      if (to != _i) {
        setState(() => _i = to);
        _pin();
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.select ||
        k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.numpadEnter) {
      widget.onPick(widget.episodes[_i]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String? _still(BaseItemDto ep, double width) {
    final id = ep.id;
    final hasBackdrop = ep.backdropImageTags?.isNotEmpty == true;
    final tag = hasBackdrop
        ? ep.backdropImageTags!.first
        : ep.imageTags?['Primary'];
    if (id == null || tag == null) return null;
    return ref
        .read(jellyfinServiceProvider)
        .imageUrl(
          id,
          type: hasBackdrop ? 'Backdrop' : 'Primary',
          tag: tag,
          maxWidth: (width * effectivePixelRatio(context)).round(),
        );
  }

  @override
  Widget build(BuildContext context) {
    final eps = widget.episodes;
    final ep = eps[_i];
    final screenW = MediaQuery.sizeOf(context).width;
    // The detail row's exact sizing.
    final cardW = (screenW * 0.225).clamp(240.0, 440.0);
    final cardH = cardW / (16 / 9);
    _step = cardW + 16;
    return Material(
      type: MaterialType.transparency,
      child: Focus(
        autofocus: true,
        onKeyEvent: _key,
        child: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              colors: [Color(0xF2000000), Color(0xCC000000), Color(0x33000000)],
              stops: [0.0, 0.55, 1.0],
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.end,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // The detail page's section heading: aurora tick and title.
              Padding(
                padding: const EdgeInsets.fromLTRB(148, 0, 48, 14),
                child: Row(
                  children: [
                    Container(
                      width: 4,
                      height: 18,
                      decoration: BoxDecoration(
                        gradient: VixeoColors.aurora,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      widget.seasonName ?? 'Episodes',
                      style: const TextStyle(
                        color: VixeoColors.textPrimary,
                        fontSize: 28,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: cardH + 72,
                child: ListView.separated(
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.only(left: 148, right: 48),
                  clipBehavior: Clip.none,
                  itemCount: eps.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 16),
                  itemBuilder: (_, i) {
                    final e = eps[i];
                    final season = e.parentIndexNumber;
                    final n = e.indexNumber;
                    final sub = [
                      if (season != null && n != null) 'S$season E$n',
                      ?MediaMeta.of(e).runtime,
                    ].join(' · ');
                    final pct = e.userData?.playedPercentage;
                    return Center(
                      child: StillCard(
                        title: e.name ?? '',
                        subtitle: sub,
                        imageUrl: _still(e, cardW),
                        width: cardW,
                        progress: (pct != null && pct > 0 && pct < 100)
                            ? pct / 100
                            : null,
                        watched: e.userData?.played ?? false,
                        selected: i == _i,
                        current: e.id != null && e.id == widget.currentId,
                        onTap: () => widget.onPick(e),
                      ),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(148, 6, 148, 56),
                child: SizedBox(
                  width: 1100,
                  child: Text(
                    ep.overview ?? '',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFFCBD2E2),
                      fontSize: 22,
                      height: 1.35,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Where to find the thumbnail for a moment in the video: Jellyfin packs
/// trickplay frames into JPEG sheets of [tileWidth] × [tileHeight], each
/// frame [width] × [height], one every [interval].
class _Trickplay {
  const _Trickplay({
    required this.itemId,
    required this.mediaSourceId,
    required this.width,
    required this.height,
    required this.tileWidth,
    required this.tileHeight,
    required this.count,
    required this.interval,
  });

  static _Trickplay? from({
    required String itemId,
    required String? mediaSourceId,
    required TrickplayInfoDto? info,
  }) {
    final w = info?.width, h = info?.height;
    final tw = info?.tileWidth, th = info?.tileHeight;
    final n = info?.thumbnailCount, ms = info?.interval;
    if (w == null || h == null || tw == null || th == null) return null;
    if (n == null || ms == null || w <= 0 || h <= 0 || ms <= 0) return null;
    if (tw <= 0 || th <= 0 || n <= 0) return null;
    return _Trickplay(
      itemId: itemId,
      mediaSourceId: mediaSourceId,
      width: w,
      height: h,
      tileWidth: tw,
      tileHeight: th,
      count: n,
      interval: Duration(milliseconds: ms),
    );
  }

  final String itemId;
  final String? mediaSourceId;
  final int width;
  final int height;
  final int tileWidth;
  final int tileHeight;
  final int count;
  final Duration interval;

  /// Which sheet, and which cell in it, shows [at].
  ({int tile, int col, int row}) cellFor(Duration at) {
    final i = (at.inMilliseconds ~/ interval.inMilliseconds).clamp(
      0,
      count - 1,
    );
    final perTile = tileWidth * tileHeight;
    final local = i % perTile;
    return (
      tile: i ~/ perTile,
      col: local % tileWidth,
      row: local ~/ tileWidth,
    );
  }
}

/// The row of preview frames above the scrubber while scrubbing, after
/// Netflix's: the frame you're on, larger and outlined, centred, with the
/// frames either side of it trailing off the edges. With no trickplay on the
/// server it falls back to a plain time card, so scrubbing still works.
class _ScrubStrip extends ConsumerWidget {
  const _ScrubStrip({
    required this.at,
    required this.duration,
    required this.trickplay,
  });

  final Duration at;
  final Duration duration;
  final _Trickplay? trickplay;

  static const double _centerW = 460;
  static const double _sideW = 460;
  static const double _gap = 14;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = trickplay;
    final aspect = t == null ? 16 / 9 : t.width / t.height;
    final centerH = _centerW / aspect;
    final sideH = _sideW / aspect;
    final service = ref.read(jellyfinServiceProvider);

    Widget thumb(Duration when, double w, double h, {bool center = false}) {
      Widget child;
      if (t == null) {
        child = Center(
          child: Text(
            _Scrubber._fmt(when),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 44,
              fontWeight: FontWeight.w700,
            ),
          ),
        );
      } else {
        final cell = t.cellFor(when);
        final url = service.trickplayTileUrl(
          t.itemId,
          width: t.width,
          index: cell.tile,
          mediaSourceId: t.mediaSourceId,
        );
        child = OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: 0,
          minHeight: 0,
          maxWidth: double.infinity,
          maxHeight: double.infinity,
          child: Transform.translate(
            offset: Offset(-cell.col * w, -cell.row * h),
            child: Image.network(
              url,
              headers: service.authHeaders,
              width: t.tileWidth * w,
              height: t.tileHeight * h,
              fit: BoxFit.fill,
              gaplessPlayback: true,
              filterQuality: FilterQuality.medium,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
        );
      }
      // The selected frame wears the detail page's selection ring (the
      // StillCard's white ring); the others sit plain.
      final inner = ClipRRect(
        borderRadius: BorderRadius.circular(VixeoSpace.cardRadius),
        child: ColoredBox(color: const Color(0xFF16181F), child: child),
      );
      return Container(
        width: w,
        height: h,
        padding: EdgeInsets.all(center ? VixeoSpace.ringWidth : 0),
        decoration: BoxDecoration(
          color: center ? VixeoColors.ring : null,
          borderRadius: BorderRadius.circular(
            VixeoSpace.cardRadius + VixeoSpace.ringWidth,
          ),
          boxShadow: const [
            BoxShadow(color: Color(0x80000000), blurRadius: 18),
          ],
        ),
        child: inner,
      );
    }

    // Neighbours a step apart in time: the trickplay interval, but never
    // closer than the 10s a single press moves.
    final spacing = t == null || t.interval < const Duration(seconds: 10)
        ? const Duration(seconds: 10)
        : t.interval;

    return SizedBox(
      height: centerH + 28,
      child: LayoutBuilder(
        builder: (context, box) {
          final mid = box.maxWidth / 2;
          final children = <Widget>[];
          if (t != null) {
            for (final k in const [-2, -1, 1, 2]) {
              final when = at + spacing * k;
              if (when < Duration.zero || when > duration) continue;
              final left = k < 0
                  ? mid - _centerW / 2 - k.abs() * (_sideW + _gap)
                  : mid + _centerW / 2 + _gap + (k - 1) * (_sideW + _gap);
              children.add(
                Positioned(
                  left: left,
                  bottom: 28,
                  child: thumb(when, _sideW, sideH),
                ),
              );
            }
          }
          children.add(
            Positioned(
              left: mid - _centerW / 2,
              bottom: 28 - 6,
              child: thumb(at, _centerW, centerH, center: true),
            ),
          );
          return Stack(clipBehavior: Clip.none, children: children);
        },
      ),
    );
  }
}
