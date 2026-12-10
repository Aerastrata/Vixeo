import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Immutable playback state pushed up from the native ExoPlayer.
@immutable
class NativeVideoValue {
  const NativeVideoValue({
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.isPlaying = false,
    this.playWhenReady = false,
    this.isBuffering = true,
    this.isCompleted = false,
    this.aspectRatio = 16 / 9,
    this.error,
  });

  final Duration position;
  final Duration duration;
  /// ExoPlayer's `isPlaying` — actually rendering frames right now. Goes
  /// **false while buffering**, so it is not a safe answer to "is the user
  /// watching something".
  final bool isPlaying;

  /// The user's intent: they pressed play and haven't paused. Stays true
  /// through a buffer stall, which is exactly what the idle screensaver needs
  /// to know — see [videoPlayingProvider].
  final bool playWhenReady;

  final bool isBuffering;
  final bool isCompleted;
  final double aspectRatio;
  final String? error;

  NativeVideoValue copyWith({
    Duration? position,
    Duration? duration,
    bool? isPlaying,
    bool? playWhenReady,
    bool? isBuffering,
    bool? isCompleted,
    double? aspectRatio,
    String? error,
  }) {
    return NativeVideoValue(
      position: position ?? this.position,
      duration: duration ?? this.duration,
      isPlaying: isPlaying ?? this.isPlaying,
      playWhenReady: playWhenReady ?? this.playWhenReady,
      isBuffering: isBuffering ?? this.isBuffering,
      isCompleted: isCompleted ?? this.isCompleted,
      aspectRatio: aspectRatio ?? this.aspectRatio,
      error: error ?? this.error,
    );
  }
}

/// One selectable embedded audio or subtitle track, as reported by ExoPlayer's
/// track selector. [id] is an opaque `groupIndex:trackIndex` handle the native
/// side resolves back to a track-selection override.
@immutable
class VideoTrack {
  const VideoTrack({
    required this.id,
    required this.label,
    required this.language,
    required this.selected,
    this.channels = 0,
  });

  final String id;
  final String label;
  final String language;
  final bool selected;
  final int channels;

  factory VideoTrack.fromMap(Map<dynamic, dynamic> m) => VideoTrack(
    id: m['id'] as String,
    label: (m['label'] as String?)?.trim() ?? '',
    language: (m['language'] as String?)?.trim() ?? '',
    selected: m['selected'] as bool? ?? false,
    channels: (m['channels'] as num?)?.toInt() ?? 0,
  );

  /// A human-readable line for the picker: title and/or language, falling back
  /// to the channel layout or a generic label.
  String get display {
    final hasLabel = label.isNotEmpty;
    final hasLang = language.isNotEmpty;
    if (hasLabel && hasLang) return '$label ($language)';
    if (hasLabel) return label;
    if (hasLang) return language;
    if (channels == 2) return 'Stereo';
    if (channels == 6) return '5.1 Surround';
    if (channels == 8) return '7.1 Surround';
    return 'Track';
  }
}

/// The current audio + subtitle track lists pulled from the native player.
@immutable
class VideoTracks {
  const VideoTracks({this.audio = const [], this.subtitle = const []});
  final List<VideoTrack> audio;
  final List<VideoTrack> subtitle;
}

/// Dart handle to a native [NativeVideoView]. Mirrors the ExoPlayer's state into
/// [value] (a [ValueListenable]) and forwards transport commands over the
/// per-view method channel.
class NativeVideoController extends ValueNotifier<NativeVideoValue> {
  NativeVideoController(int id)
    : _channel = MethodChannel('vixeo/native_video_$id'),
      super(const NativeVideoValue()) {
    _channel.setMethodCallHandler(_onCall);
  }

  final MethodChannel _channel;

  /// Bumped whenever the native player reports its track list changed, so the
  /// UI can refetch (e.g. an open picker rebuilds as tracks resolve).
  final ValueNotifier<int> tracksRevision = ValueNotifier<int>(0);

  Future<dynamic> _onCall(MethodCall call) async {
    switch (call.method) {
      case 'position':
        value = value.copyWith(
          position: Duration(milliseconds: (call.arguments as num).toInt()),
        );
      case 'state':
        final m = (call.arguments as Map).cast<String, dynamic>();
        // The native side sends the *display* aspect (pixel aspect applied), so
        // the player's letterbox mask matches the bars it laid out. 0 until the
        // first frame is decoded.
        final aspect = (m['aspect'] as num?)?.toDouble() ?? 0;
        value = value.copyWith(
          isPlaying: m['isPlaying'] as bool? ?? value.isPlaying,
          playWhenReady: m['playWhenReady'] as bool? ?? value.playWhenReady,
          isBuffering: m['buffering'] as bool? ?? value.isBuffering,
          duration: Duration(
            milliseconds: (m['duration'] as num?)?.toInt() ?? 0,
          ),
          aspectRatio: aspect > 0 ? aspect : value.aspectRatio,
        );
      case 'completed':
        value = value.copyWith(isCompleted: true);
      case 'error':
        value = value.copyWith(error: call.arguments as String?);
      case 'tracksChanged':
        tracksRevision.value++;
    }
  }

  Future<void> play() => _channel.invokeMethod('play');
  Future<void> pause() => _channel.invokeMethod('pause');
  Future<void> seekTo(Duration position) =>
      _channel.invokeMethod('seekTo', position.inMilliseconds);

  /// Fetches the current embedded audio & subtitle tracks from ExoPlayer.
  Future<VideoTracks> tracks() async {
    final m = await _channel.invokeMapMethod<String, dynamic>('getTracks');
    List<VideoTrack> parse(String key) => ((m?[key] as List?) ?? const [])
        .whereType<Map>()
        .map(VideoTrack.fromMap)
        .toList();
    return VideoTracks(audio: parse('audio'), subtitle: parse('subtitle'));
  }

  Future<void> setAudioTrack(String id) =>
      _channel.invokeMethod('setAudioTrack', id);

  /// Passing `null` turns subtitles off.
  Future<void> setSubtitleTrack(String? id) =>
      _channel.invokeMethod('setSubtitleTrack', id);

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    tracksRevision.dispose();
    super.dispose();
  }
}

/// Hosts the native ExoPlayer SurfaceView via **hybrid composition**
/// (`initExpensiveAndroidView`), so it's a real hardware view in the Android
/// hierarchy rather than a Flutter texture. [onCreated] fires with the matching
/// [NativeVideoController] once the platform view exists.
class NativeVideoPlayer extends StatelessWidget {
  const NativeVideoPlayer({
    super.key,
    required this.url,
    required this.startMs,
    required this.onCreated,
  });

  final String url;
  final int startMs;
  final ValueChanged<NativeVideoController> onCreated;

  static const _viewType = 'vixeo/native_video';

  @override
  Widget build(BuildContext context) {
    final creationParams = <String, dynamic>{'url': url, 'startMs': startMs};
    return PlatformViewLink(
      viewType: _viewType,
      surfaceFactory: (context, controller) {
        return AndroidViewSurface(
          controller: controller as AndroidViewController,
          gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
          hitTestBehavior: PlatformViewHitTestBehavior.transparent,
        );
      },
      onCreatePlatformView: (params) {
        final controller =
            PlatformViewsService.initExpensiveAndroidView(
                id: params.id,
                viewType: _viewType,
                layoutDirection: TextDirection.ltr,
                creationParams: creationParams,
                creationParamsCodec: const StandardMessageCodec(),
              )
              ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
              ..addOnPlatformViewCreatedListener((_) {
                onCreated(NativeVideoController(params.id));
              });
        controller.create();
        return controller;
      },
    );
  }
}
