package dev.vixeo

import android.content.Context
import android.graphics.Color
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.SurfaceView
import android.view.View
import android.widget.FrameLayout
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.text.CueGroup
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.SubtitleView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.platform.PlatformView

/// A hardware-overlay video surface: ExoPlayer decoding straight to a
/// [SurfaceView], so the display's hardware compositor blends the video with the
/// Flutter OSD on top — the same path the big streaming apps use. This avoids
/// pulling every frame into Flutter's GPU scene as a texture (which crawled on
/// this box's PowerVR GPU). Controlled from Dart over a per-view method channel.
///
/// This view is the *picture only*: Dart sizes the platform view to the aspect
/// reported by [displayAspect], and the letterbox bars around it are the player
/// Scaffold's own black. That split matters — the platform view punches a hole
/// in the Flutter scene, and the hole doesn't reliably show what Flutter paints
/// beneath it, so anything it covers beyond the video shows through to whatever
/// was on screen before playback started. Don't grow this view to fill the
/// screen and letterbox inside it; that's what made the bars transparent.
///
/// Subtitles are drawn by a [SubtitleView] stacked over the surface: a bare
/// SurfaceView has no caption renderer of its own, so selecting a text track
/// decoded cues that had nowhere to go. Being a later sibling, it draws over
/// the surface the way PlayerView's own caption layer does.
class NativeVideoView(
    context: Context,
    id: Int,
    creationParams: Map<String, Any?>?,
    messenger: BinaryMessenger,
) : PlatformView, MethodChannel.MethodCallHandler {

    private val container = FrameLayout(context).apply { setBackgroundColor(Color.BLACK) }
    private val surfaceView = SurfaceView(context)
    private val subtitleView = SubtitleView(context)
    private val player: ExoPlayer = ExoPlayer.Builder(context).build()
    private val channel = MethodChannel(messenger, "vixeo/native_video_$id")
    private val handler = Handler(Looper.getMainLooper())
    private var polling = false

    private val ticker = object : Runnable {
        override fun run() {
            if (!polling) return
            channel.invokeMethod("position", player.currentPosition)
            handler.postDelayed(this, 250)
        }
    }

    init {
        container.addView(
            surfaceView,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
                Gravity.CENTER,
            ),
        )
        // Captions ride above the video surface (a later sibling draws over the
        // hole the SurfaceView punches), styled to the TV's own caption
        // settings the way ExoPlayer's PlayerView does.
        subtitleView.setUserDefaultStyle()
        subtitleView.setUserDefaultTextSize()
        container.addView(
            subtitleView,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
                Gravity.CENTER,
            ),
        )
        channel.setMethodCallHandler(this)
        player.setVideoSurfaceView(surfaceView)
        player.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(state: Int) {
                if (state == Player.STATE_ENDED) channel.invokeMethod("completed", null)
                sendState()
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) = sendState()

            /// Separate from isPlaying on purpose: this is the user's intent
            /// (play pressed / pause pressed), which survives a buffer stall.
            override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) =
                sendState()
            /// Dart re-sizes the platform view from the aspect in [sendState].
            override fun onVideoSizeChanged(videoSize: VideoSize) = sendState()

            override fun onCues(cueGroup: CueGroup) {
                subtitleView.setCues(cueGroup.cues)
            }

            override fun onTracksChanged(tracks: Tracks) {
                channel.invokeMethod("tracksChanged", null)
            }

            override fun onPlayerError(error: PlaybackException) {
                channel.invokeMethod("error", error.message ?: "Playback error")
            }
        })

        val url = creationParams?.get("url") as? String
        val startMs = (creationParams?.get("startMs") as? Number)?.toLong() ?: 0L
        if (url != null) {
            player.setMediaItem(MediaItem.fromUri(url))
            player.prepare()
            if (startMs > 0) player.seekTo(startMs)
            player.playWhenReady = true
            polling = true
            handler.post(ticker)
        }
    }

    /// The video's *display* aspect ratio, i.e. corrected for non-square pixels
    /// (anamorphic DVD-era content encodes 720x576 that must be shown at 16:9).
    /// Returns 0 until the first frame is decoded. Dart sizes the platform view
    /// to this, which is what letterboxes the picture.
    private fun displayAspect(): Float {
        val size = player.videoSize
        if (size.width <= 0 || size.height <= 0) return 0f
        val par = if (size.pixelWidthHeightRatio > 0) size.pixelWidthHeightRatio else 1f
        return size.width * par / size.height
    }

    private fun sendState() {
        channel.invokeMethod(
            "state",
            mapOf(
                "isPlaying" to player.isPlaying,
                // isPlaying drops to false every time the player stalls to
                // buffer. The idle screensaver must not treat that as "nobody
                // is watching", so it gates on this instead.
                "playWhenReady" to player.playWhenReady,
                "buffering" to (player.playbackState == Player.STATE_BUFFERING),
                "duration" to (if (player.duration == C.TIME_UNSET) 0L else player.duration),
                "aspect" to displayAspect().toDouble(),
            ),
        )
    }

    /// Flattens the current [Tracks] of one media type into a Dart-friendly list.
    /// Each entry's `id` is a stable `groupIndex:trackIndex` handle we can resolve
    /// back to a [TrackSelectionOverride] in [selectTrack].
    private fun trackList(type: Int): List<Map<String, Any?>> {
        val out = mutableListOf<Map<String, Any?>>()
        val groups = player.currentTracks.groups
        for (gi in groups.indices) {
            val g = groups[gi]
            if (g.type != type) continue
            for (ti in 0 until g.length) {
                val f = g.getTrackFormat(ti)
                out.add(
                    mapOf(
                        "id" to "$gi:$ti",
                        "label" to (f.label ?: ""),
                        "language" to (f.language ?: ""),
                        "codec" to (f.codecs ?: ""),
                        "channels" to f.channelCount,
                        "selected" to g.isTrackSelected(ti),
                        "supported" to g.isTrackSupported(ti),
                    ),
                )
            }
        }
        return out
    }

    private fun selectTrack(type: Int, id: String) {
        val parts = id.split(":")
        val gi = parts.getOrNull(0)?.toIntOrNull() ?: return
        val ti = parts.getOrNull(1)?.toIntOrNull() ?: return
        val groups = player.currentTracks.groups
        if (gi !in groups.indices) return
        player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
            .setOverrideForType(TrackSelectionOverride(groups[gi].mediaTrackGroup, ti))
            .setTrackTypeDisabled(type, false)
            .build()
    }

    /// Subtitles are special: a null id means "off", which both clears any
    /// override and disables the text track type so ExoPlayer renders none.
    private fun selectSubtitle(id: String?) {
        val builder = player.trackSelectionParameters.buildUpon()
        if (id == null) {
            builder.clearOverridesOfType(C.TRACK_TYPE_TEXT)
                .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
        } else {
            val parts = id.split(":")
            val gi = parts.getOrNull(0)?.toIntOrNull()
            val ti = parts.getOrNull(1)?.toIntOrNull()
            val groups = player.currentTracks.groups
            if (gi != null && ti != null && gi in groups.indices) {
                builder.setOverrideForType(TrackSelectionOverride(groups[gi].mediaTrackGroup, ti))
                    .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
            }
        }
        player.trackSelectionParameters = builder.build()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "play" -> { player.play(); result.success(null) }
            "pause" -> { player.pause(); result.success(null) }
            "seekTo" -> {
                player.seekTo((call.arguments as Number).toLong())
                result.success(null)
            }
            "getTracks" -> result.success(
                mapOf(
                    "audio" to trackList(C.TRACK_TYPE_AUDIO),
                    "subtitle" to trackList(C.TRACK_TYPE_TEXT),
                ),
            )
            "setAudioTrack" -> {
                selectTrack(C.TRACK_TYPE_AUDIO, call.arguments as String)
                result.success(null)
            }
            "setSubtitleTrack" -> {
                selectSubtitle(call.arguments as String?)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    override fun getView(): View = container

    override fun dispose() {
        polling = false
        handler.removeCallbacks(ticker)
        channel.setMethodCallHandler(null)
        player.release()
    }
}
