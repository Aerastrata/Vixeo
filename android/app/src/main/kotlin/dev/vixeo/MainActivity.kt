package dev.vixeo

import android.content.Context
import android.content.res.Configuration
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.Bundle
import android.util.DisplayMetrics
import android.view.Display
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.math.abs
import kotlin.math.roundToInt

/// Adds a `vixeo/display` method channel so the player can switch the TV to a
/// refresh rate that matches the video's frame rate (e.g. 24Hz for 24fps),
/// eliminating the 24/25-on-60 cadence judder — the same thing Kodi does.
///
/// Just as important the other way round: this box's panel defaults to
/// 3840x2160 @ 23.976Hz, so *without* intervention the whole browsing UI renders
/// at ~24fps and every scroll looks juddery/laggy no matter how the animation
/// curves are tuned. We therefore pin the UI to the highest refresh rate the
/// panel offers at the current resolution (60Hz here) whenever we're not
/// actively playing 24/25p video, and only drop to the content rate for the
/// duration of playback.
class MainActivity : FlutterActivity() {

    /// True between `matchFrameRate` and `resetFrameRate` — i.e. while video is
    /// on the panel and owns the refresh rate.
    ///
    /// Both lifecycle hooks below force the browsing rate, and both can fire
    /// *during* playback: this activity hosts the player too, so pressing Home
    /// mid-film and coming back resumes it, and any system dialog returns focus
    /// to it. Without this guard either one would yank a 23.976Hz film onto
    /// 60Hz and reintroduce the cadence judder the match exists to remove.
    private var contentRateActive = false

    /// Vixeo's UI is laid out for a 1920x1080 *logical* canvas. This box
    /// reports its 1080p panel at density 2.0 — a 960x540 canvas — so the app
    /// laid the tree out at the design size and scaled it down with a FittedBox
    /// (`_tvScaled` in app.dart). That put a 0.5x transform over the entire app,
    /// and Flutter only supports *translation* for Android platform views: the
    /// video's SurfaceView went on punching its transparent hole from its own
    /// untransformed bounds — twice as tall as the view, hanging off the bottom
    /// of it — which is what leaked the browsing UI through the letterbox bars,
    /// worse the further down the screen you looked.
    ///
    /// So ask Android for the density that makes the canvas 1920 wide to begin
    /// with. The UI lays out at its design size with no transform anywhere, and
    /// the platform view's bounds are simply its own. `_tvScaled` is left in
    /// place as the fallback: it re-enables itself on any device where this
    /// override doesn't take (it keys off the logical canvas being small).
    override fun attachBaseContext(base: Context) {
        super.attachBaseContext(withDesignDensity(base))
    }

    private fun withDesignDensity(base: Context): Context {
        // TV only. On a phone held sideways the panel is often 1920+ pixels
        // wide, and this would shrink the whole phone UI to a TV canvas.
        if (!BuildConfig.IS_TV) return base
        val physicalWidth = base.resources.displayMetrics.widthPixels
        if (physicalWidth < DESIGN_WIDTH) return base
        val dpi = (DisplayMetrics.DENSITY_DEFAULT.toFloat() * physicalWidth / DESIGN_WIDTH)
            .roundToInt()
        // Refuse anything absurd: a bad metric here would resize the whole UI.
        if (dpi < 120 || dpi > 640) return base
        val config = Configuration(base.resources.configuration)
        if (config.densityDpi == dpi) return base
        config.densityDpi = dpi
        return base.createConfigurationContext(config)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Keep the screen on for the whole life of the foreground activity. This
        // is what stops the TV's system screensaver/daydream (Google's) from ever
        // firing over Vixeo — the mpv path used to hold this for us; the raw
        // ExoPlayer SurfaceView does not. Idle art is handled by the app's own
        // in-app screensaver (see IdleScreensaver), so we never want the system
        // one. The flag only applies while this window is foreground, so the box
        // still sleeps normally once the user leaves the app.
        //
        // TV only: on a phone this would hold the screen on for as long as the
        // app is open. The phone player keeps the screen on itself, while
        // video is actually up (wakelock_plus).
        if (BuildConfig.IS_TV) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }

    override fun onResume() {
        super.onResume()
        // Coming back to the foreground: restore the smooth high-refresh mode so
        // scrolling is 60fps rather than the panel's 24Hz default — unless a
        // video is up, which owns the rate until it says otherwise.
        if (!contentRateActive) preferHighRefreshForUi()
    }

    /// The last line of defence for the browsing refresh rate.
    ///
    /// `onResume` alone is not enough: the player lives in *this* activity, so
    /// leaving playback for the browsing UI never resumes anything — the rate
    /// is restored purely by the Dart side asking. Window focus, on the other
    /// hand, comes back after anything that took it away (a system dialog, the
    /// launcher overlay, an HDMI renegotiation), which is exactly when the
    /// panel is most likely to have been left somewhere we did not put it.
    ///
    /// Safe to call often — [preferHighRefreshForUi] no-ops when the preferred
    /// mode is already the best one, so this never triggers a mode switch (and
    /// so never a black flash) on its own.
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && !contentRateActive) preferHighRefreshForUi()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Native SurfaceView video (hardware overlay) — the streaming-grade path.
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "vixeo/native_video",
            NativeVideoFactory(flutterEngine.dartExecutor.binaryMessenger),
        )
        // Read-only facts about this box, for Settings -> Info. Cheaper than
        // pulling device_info_plus/package_info_plus in for eleven strings.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "vixeo/device")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "info" -> result.success(deviceInfo())
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "vixeo/display")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "matchFrameRate" -> {
                        contentRateActive = true
                        matchFrameRate(call.argument<Double>("fps") ?: 0.0)
                        result.success(null)
                    }
                    "resetFrameRate" -> {
                        // "Reset" back to the browsing state = the smooth
                        // high-refresh UI mode, NOT modeId 0 (which hands the
                        // panel back to its 23.976Hz default and makes scrolling
                        // judder again).
                        contentRateActive = false
                        preferHighRefreshForUi()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /// The Info tab's contents. Anything the platform can't answer is simply
    /// left out of the map rather than sent as a placeholder, so the Dart side
    /// can drop the row instead of printing "unknown".
    private fun deviceInfo(): Map<String, Any?> {
        val info = HashMap<String, Any?>()
        info["brand"] = Build.BRAND
        info["manufacturer"] = Build.MANUFACTURER
        info["model"] = Build.MODEL
        info["device"] = Build.DEVICE
        info["androidRelease"] = Build.VERSION.RELEASE
        info["sdkInt"] = Build.VERSION.SDK_INT
        info["fingerprintId"] = Build.ID

        try {
            val pkg = packageManager.getPackageInfo(packageName, 0)
            info["appVersion"] = pkg.versionName
            info["appBuild"] = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                pkg.longVersionCode.toString()
            } else {
                @Suppress("DEPRECATION")
                pkg.versionCode.toString()
            }
        } catch (_: Exception) {
            // Package lookup can't realistically fail for our own package, but a
            // missing version is not worth taking the whole tab down for.
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            displayCompat()?.mode?.let { mode ->
                info["displayWidth"] = mode.physicalWidth
                info["displayHeight"] = mode.physicalHeight
                info["refreshRate"] = mode.refreshRate.toDouble()
            }
        }
        return info
    }

    /// Whether the user lets apps switch the HDMI output to a video's frame rate
    /// (Settings -> Display & Sound -> Match content frame rate).
    ///
    /// Only "Always" counts. On this box every refresh-rate change is a full HDMI
    /// renegotiation (black flash), so "Seamless only" can never be met, and
    /// "Never" means never. `preferredDisplayModeId` bypasses the setting
    /// entirely, so it has to be checked here. Ignoring it froze the whole
    /// Streamer on a Hisense set (2026-11-27): the forced switch to 4K@23.976
    /// was followed within a minute by SurfaceFlinger no longer returning
    /// buffers to anyone, and only a power cycle recovered it.
    private fun contentRateSwitchAllowed(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return false
        val dm = getSystemService(DisplayManager::class.java) ?: return false
        return dm.matchContentFrameRateUserPreference ==
            DisplayManager.MATCH_CONTENT_FRAMERATE_ALWAYS
    }

    private fun matchFrameRate(fps: Double) {
        // Display-mode switching is for an HDMI panel. A phone picks its own
        // refresh rate, and the phone UI never asks for this anyway.
        if (!BuildConfig.IS_TV) return
        if (fps <= 0.0 || Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        if (!contentRateSwitchAllowed()) return
        val disp = displayCompat() ?: return
        val current = disp.mode ?: return
        var best: Display.Mode? = null
        var bestScore = Double.MAX_VALUE
        for (m in disp.supportedModes) {
            // Keep the same resolution — only change the refresh rate.
            if (m.physicalWidth != current.physicalWidth ||
                m.physicalHeight != current.physicalHeight
            ) continue
            val multiple = (m.refreshRate / fps).roundToInt()
            if (multiple < 1) continue
            val err = abs(m.refreshRate - multiple * fps)
            // Prefer a near-exact match; nudge toward the lowest clean multiple.
            val score = err + (multiple - 1) * 0.05
            if (err <= 0.6 && score < bestScore) {
                bestScore = score
                best = m
            }
        }
        best?.let { setModeId(it.modeId) }
    }

    /// Pick the highest refresh rate the panel supports at the *current*
    /// resolution and make it the preferred mode. Prefers a clean 60 over 59.94
    /// on a tie so UI motion lands on whole frames. No-op if we're already on the
    /// best mode (so returning to an already-60Hz UI never re-triggers an HDMI
    /// mode switch / black flash).
    private fun preferHighRefreshForUi() {
        if (!BuildConfig.IS_TV) return // see matchFrameRate
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        val disp = displayCompat() ?: return
        val current = disp.mode ?: return
        var best: Display.Mode? = null
        for (m in disp.supportedModes) {
            if (m.physicalWidth != current.physicalWidth ||
                m.physicalHeight != current.physicalHeight
            ) continue
            val b = best
            if (b == null ||
                m.refreshRate > b.refreshRate + 0.5f ||
                // Within ~0.5Hz of the best so far: prefer the one nearer a whole
                // number (60.000 over 59.94).
                (abs(m.refreshRate - b.refreshRate) <= 0.5f &&
                    frac(m.refreshRate) < frac(b.refreshRate))
            ) {
                best = m
            }
        }
        best?.let { setModeId(it.modeId) }
    }

    private fun frac(v: Float): Float = abs(v - v.roundToInt())

    private fun setModeId(id: Int) {
        runOnUiThread {
            val lp = window.attributes
            if (lp.preferredDisplayModeId != id) {
                lp.preferredDisplayModeId = id
                window.attributes = lp
            }
        }
    }

    companion object {
        /// The logical canvas every fixed size in the Dart UI is tuned for.
        private const val DESIGN_WIDTH = 1920
    }

    @Suppress("DEPRECATION")
    private fun displayCompat(): Display? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) display
        else windowManager.defaultDisplay
}
