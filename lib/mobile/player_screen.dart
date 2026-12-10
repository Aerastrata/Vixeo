import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../core/theme/app_theme.dart';
import '../features/auth/auth_controller.dart';
import '../features/home/home_controller.dart';
import '../features/playback/native_video.dart';
import '../services/jellyfin_service.dart';
import 'widgets.dart';

/// Full-screen playback on a phone, landscape and immersive.
///
/// Built on the same pieces as the TV player: the native ExoPlayer view
/// ([NativeVideoPlayer]), Jellyfin's play session, and the same start /
/// progress / stopped reporting, so resume points and Continue Watching stay in
/// step across devices. The controls are touch-first instead: tap to show or
/// hide, double-tap either side to skip 10s, drag the scrubber.
///
/// Not in this first slice: audio and subtitle pickers, the viewer's language
/// rules, skip-intro and the next-episode prompt. An episode that plays to the
/// end still rolls straight into the next one.
class MobilePlayerScreen extends ConsumerStatefulWidget {
  const MobilePlayerScreen({
    super.key,
    required this.item,
    this.startFromBeginning = false,
  });

  /// A movie or episode, or a series (plays Next Up, else the first episode).
  final BaseItemDto item;
  final bool startFromBeginning;

  /// A plain fade, never a slide or zoom: the video is an Android platform
  /// view, and Flutter can only move one by translation. A scaled transition
  /// punched its hole from the wrong bounds on the TV.
  static Route<void> route(
    BaseItemDto item, {
    bool startFromBeginning = false,
  }) {
    return PageRouteBuilder<void>(
      transitionDuration: const Duration(milliseconds: 200),
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => MobilePlayerScreen(
        item: item,
        startFromBeginning: startFromBeginning,
      ),
      transitionsBuilder: (_, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    );
  }

  @override
  ConsumerState<MobilePlayerScreen> createState() => _MobilePlayerScreenState();
}

class _MobilePlayerScreenState extends ConsumerState<MobilePlayerScreen> {
  late final JellyfinService _service = ref.read(jellyfinServiceProvider);

  /// Held for [dispose], where `ref` can no longer be used.
  ProviderContainer? _container;

  /// The episode or movie actually playing, once a series has been resolved.
  BaseItemDto? _playing;
  PlaybackSession? _session;
  String? _url;
  int _startMs = 0;
  String? _error;

  NativeVideoController? _controller;
  NativeVideoValue _value = const NativeVideoValue();
  Timer? _progressTimer;
  Timer? _hideTimer;
  bool _controlsVisible = true;
  bool _stoppedReported = false;
  bool _completedHandled = false;

  /// While dragging the scrubber: the position under the thumb, which the
  /// slider shows instead of the player's (so it doesn't jump back mid-drag).
  double? _scrubMs;

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    WakelockPlus.enable();
    _start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _container ??= ProviderScope.containerOf(context, listen: false);
  }

  @override
  void dispose() {
    _reportStopped();
    _progressTimer?.cancel();
    _hideTimer?.cancel();
    _controller?.removeListener(_onValue);
    _controller?.dispose();
    WakelockPlus.disable();
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  // ----------------------------------------------------------- lifecycle --

  Future<void> _start() async {
    try {
      final item = await _resolvePlayable(widget.item);
      if (!mounted) return;
      final id = item?.id;
      if (item == null || id == null) {
        setState(() => _error = 'Nothing to play here yet.');
        return;
      }
      final ticks = widget.startFromBeginning
          ? null
          : item.userData?.playbackPositionTicks;
      final session = await _service.openPlaybackSession(id);
      if (!mounted) return;
      setState(() {
        _playing = item;
        _session = session;
        _startMs = (ticks != null && ticks > 0) ? ticks ~/ 10000 : 0;
        _url = _service.streamUrl(
          id,
          mediaSourceId: session.mediaSourceId,
          playSessionId: session.playSessionId,
        );
      });
      _scheduleHide();
    } catch (e) {
      if (mounted) setState(() => _error = "Couldn't start playback.\n$e");
    }
  }

  /// A series plays its Next Up episode, or its first episode if it hasn't
  /// been started. Anything else plays as itself.
  Future<BaseItemDto?> _resolvePlayable(BaseItemDto item) async {
    if (item.type != BaseItemKind.series) return item;
    final seriesId = item.id;
    if (seriesId == null) return null;
    final next = await _service.nextUpEpisode(seriesId);
    if (next != null) return next;
    final seasons = await _service.getSeasons(seriesId);
    for (final s in seasons) {
      final eps = await _service.getEpisodes(seriesId, seasonId: s.id);
      if (eps.isNotEmpty) return eps.first;
    }
    return null;
  }

  void _onCreated(NativeVideoController controller) {
    _controller = controller;
    controller.addListener(_onValue);
    final id = _playing?.id;
    if (id == null) return;
    unawaited(
      _service.reportPlaybackStart(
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

  void _onValue() {
    final c = _controller;
    if (c == null || !mounted) return;
    final v = c.value;
    final wasPlaying = _value.playWhenReady;
    setState(() => _value = v);
    // Pausing reports at once, so the resume point is current even if the
    // app is killed from the recents screen while paused.
    if (wasPlaying != v.playWhenReady) _reportProgress();
    if (v.isCompleted && !_completedHandled) {
      _completedHandled = true;
      _onCompleted();
    }
  }

  Future<void> _onCompleted() async {
    final item = _playing;
    final id = item?.id;
    if (item == null || id == null) return;
    _stoppedReported = true;
    await _service.reportPlaybackStopped(
      id,
      _value.duration,
      playSessionId: _session?.playSessionId,
      mediaSourceId: _session?.mediaSourceId,
    );
    await _service.markPlayed(id);
    _container?.invalidate(homeDataProvider);
    if (!mounted) return;
    if (item.type == BaseItemKind.episode) {
      final next = await _service.nextEpisode(item);
      if (!mounted) return;
      if (next != null) {
        Navigator.of(context).pushReplacement(
          MobilePlayerScreen.route(next, startFromBeginning: true),
        );
        return;
      }
    }
    Navigator.of(context).maybePop();
  }

  void _reportProgress() {
    final id = _playing?.id;
    final c = _controller;
    if (id == null || c == null) return;
    _service.reportPlaybackProgress(
      id,
      c.value.position,
      isPaused: !c.value.playWhenReady,
      playSessionId: _session?.playSessionId,
      mediaSourceId: _session?.mediaSourceId,
    );
  }

  void _reportStopped() {
    if (_stoppedReported) return;
    _stoppedReported = true;
    final id = _playing?.id;
    if (id == null) return;
    final pos = _controller?.value.position ?? Duration.zero;
    unawaited(
      _service
          .reportPlaybackStopped(
            id,
            pos,
            playSessionId: _session?.playSessionId,
            mediaSourceId: _session?.mediaSourceId,
          )
          .whenComplete(() => _container?.invalidate(homeDataProvider)),
    );
  }

  // ------------------------------------------------------------ controls --

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(milliseconds: 3500), () {
      if (mounted && _value.playWhenReady && _scrubMs == null) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _scheduleHide();
  }

  void _togglePlay() {
    final c = _controller;
    if (c == null) return;
    if (_value.playWhenReady) {
      c.pause();
      _hideTimer?.cancel();
    } else {
      c.play();
      _scheduleHide();
    }
  }

  void _skip(int seconds) {
    final c = _controller;
    if (c == null) return;
    final target = _value.position + Duration(seconds: seconds);
    final clamped = target < Duration.zero
        ? Duration.zero
        : (_value.duration > Duration.zero && target > _value.duration)
        ? _value.duration
        : target;
    c.seekTo(clamped);
    if (_controlsVisible) _scheduleHide();
  }

  // --------------------------------------------------------------- build --

  @override
  Widget build(BuildContext context) {
    final url = _url;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (url != null)
            NativeVideoPlayer(
              url: url,
              startMs: _startMs,
              onCreated: _onCreated,
            ),
          // Gestures sit over the video: the platform view itself takes none.
          Row(
            children: [
              Expanded(child: _gestureZone(-10)),
              Expanded(child: _gestureZone(10)),
            ],
          ),
          if (_error != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: VixeoColors.textSecondary),
                ),
              ),
            )
          else if (_value.error != null)
            Center(
              child: Text(
                _value.error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: VixeoColors.textSecondary),
              ),
            )
          else if (url == null || (_value.isBuffering && !_controlsVisible))
            const Center(
              child: CircularProgressIndicator(
                strokeWidth: 2.6,
                color: Colors.white70,
              ),
            ),
          IgnorePointer(
            ignoring: !_controlsVisible,
            child: AnimatedOpacity(
              opacity: _controlsVisible ? 1 : 0,
              duration: const Duration(milliseconds: 200),
              child: _overlay(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _gestureZone(int seconds) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _toggleControls,
      onDoubleTap: () => _skip(seconds),
    );
  }

  Widget _overlay() {
    final item = _playing ?? widget.item;
    final duration = _value.duration.inMilliseconds.toDouble();
    final position = (_scrubMs ?? _value.position.inMilliseconds.toDouble())
        .clamp(0.0, duration > 0 ? duration : 0.0);
    final title = item.type == BaseItemKind.episode
        ? (item.seriesName ?? '')
        : (item.name ?? '');
    final subtitle = item.type == BaseItemKind.episode ? itemTitle(item) : null;
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xB3000000), Color(0x00000000), Color(0xB3000000)],
          stops: [0.0, 0.5, 1.0],
        ),
      ),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Column(
            children: [
              Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (subtitle != null)
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              color: VixeoColors.textSecondary,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              const Spacer(),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _RoundButton(
                    icon: Icons.replay_10_rounded,
                    onTap: () => _skip(-10),
                  ),
                  const SizedBox(width: 36),
                  _value.isBuffering && _controller != null
                      ? const SizedBox(
                          width: 72,
                          height: 72,
                          child: Padding(
                            padding: EdgeInsets.all(18),
                            child: CircularProgressIndicator(
                              strokeWidth: 3,
                              color: Colors.white,
                            ),
                          ),
                        )
                      : _RoundButton(
                          icon: _value.playWhenReady
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: 72,
                          onTap: _togglePlay,
                        ),
                  const SizedBox(width: 36),
                  _RoundButton(
                    icon: Icons.forward_10_rounded,
                    onTap: () => _skip(10),
                  ),
                ],
              ),
              const Spacer(),
              Row(
                children: [
                  _Time(Duration(milliseconds: position.round())),
                  Expanded(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 3,
                        activeTrackColor: VixeoColors.accent,
                        inactiveTrackColor: const Color(0x55FFFFFF),
                        thumbColor: Colors.white,
                        overlayColor: const Color(0x22FFFFFF),
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 7,
                        ),
                      ),
                      child: Slider(
                        value: position,
                        max: duration > 0 ? duration : 1,
                        onChangeStart: duration > 0
                            ? (v) {
                                _hideTimer?.cancel();
                                setState(() => _scrubMs = v);
                              }
                            : null,
                        onChanged: duration > 0
                            ? (v) => setState(() => _scrubMs = v)
                            : null,
                        onChangeEnd: duration > 0
                            ? (v) {
                                _controller?.seekTo(
                                  Duration(milliseconds: v.round()),
                                );
                                setState(() => _scrubMs = null);
                                _scheduleHide();
                              }
                            : null,
                      ),
                    ),
                  ),
                  _Time(_value.duration),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.icon, required this.onTap, this.size = 56});

  final IconData icon;
  final VoidCallback onTap;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0x33000000),
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          width: size,
          height: size,
          child: Icon(icon, size: size * 0.6, color: Colors.white),
        ),
      ),
    );
  }
}

class _Time extends StatelessWidget {
  const _Time(this.d);

  final Duration d;

  @override
  Widget build(BuildContext context) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(h > 0 ? 2 : 1, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return SizedBox(
      width: 64,
      child: Text(
        h > 0 ? '$h:$m:$s' : '$m:$s',
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontSize: 13,
          fontFeatures: [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}
