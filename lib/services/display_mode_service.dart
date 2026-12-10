import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Native channel to the TV's display mode — see `MainActivity.kt`.
const MethodChannel _channel = MethodChannel('vixeo/display');

/// Marks a route that puts video on the panel, so [DisplayModeObserver] can
/// tell "left the player" from any other pop. Set by [PlayerScreen]'s route
/// builders; nothing else should carry it.
const String kPlayerRouteName = 'player';

/// Owns the panel's refresh rate.
///
/// Two states only. **Content rate** while video is on screen, so 23.976/25p
/// lands on whole frames instead of juddering against 60. **Browsing rate** —
/// the highest the panel offers — for everything else, because this box's
/// default is 3840x2160 @ 23.976Hz and a UI running at 24Hz feels broken no
/// matter how the motion is tuned.
///
/// The restore is deliberately *not* a single fire-and-forget call. Measured on
/// the Streamer (2026-09-20): the UI was found sitting at mode 2014 (4K @ 24Hz)
/// while browsing, with 96% janky frames, a 42ms median (exactly the 24Hz vsync
/// period) and a 7ms GPU median — i.e. frames were being scheduled at 24Hz, not
/// drawn slowly. Backgrounding and returning fixed it, which means
/// `preferHighRefreshForUi()` works fine and simply hadn't been called since
/// something set the content rate. The player's `dispose` did ask for it, but
/// the native SurfaceView is torn down *after* that, and the surface's own
/// frame-rate vote lands last and wins.
///
/// So [restoreUi] asks again on a short schedule rather than once. The native
/// side is idempotent — `setModeId` no-ops when the preferred mode already
/// matches — so the repeats cost nothing when they're not needed, and no extra
/// HDMI mode switch (black flash) can come out of them.
abstract final class DisplayMode {
  /// Re-asserts queued by the last [restoreUi]. Held so a new call — or
  /// entering a player again — cancels them rather than fighting a mode the
  /// user has since moved away from.
  static final List<Timer> _pending = [];

  /// Match the panel to a video's frame rate. Cancels any pending restore:
  /// entering playback outranks a re-assert queued on the way out of the last
  /// one (relevant for back-to-back autoplay, where the two overlap).
  static void matchContent(double fps) {
    if (fps <= 0) return;
    _cancelPending();
    _send('matchFrameRate', {'fps': fps});
  }

  /// Put the panel back on the browsing rate, and keep asking for a beat.
  ///
  /// The delays cover the platform-view teardown described above. 700ms is past
  /// the route's own fade; 2s is past a slow surface release on this box.
  static void restoreUi() {
    _cancelPending();
    _send('resetFrameRate');
    for (final d in const [
      Duration(milliseconds: 700),
      Duration(seconds: 2),
    ]) {
      _pending.add(Timer(d, () => _send('resetFrameRate')));
    }
  }

  static void _cancelPending() {
    for (final t in _pending) {
      t.cancel();
    }
    _pending.clear();
  }

  static void _send(String method, [Map<String, Object?>? args]) {
    // Fire-and-forget by design: nothing downstream waits on a mode switch, and
    // a box without this channel (the Linux/Pi build) simply has no display
    // control — a MissingPluginException there is not an error worth surfacing.
    _channel.invokeMethod<void>(method, args).catchError((Object _) {});
  }
}

/// Restores the browsing refresh rate whenever navigation leaves a player.
///
/// This is the second, independent path to [DisplayMode.restoreUi] — the first
/// being the player's own `dispose`. One teardown callback is too thin a thread
/// to hang the whole UI's frame rate on: if it is ever missed, *every* screen
/// afterwards runs at the last video's frame rate until the app is
/// backgrounded, which is exactly the failure this was written for. The two
/// paths are harmless together, since the call is idempotent.
class DisplayModeObserver extends NavigatorObserver {
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_isPlayer(route)) DisplayMode.restoreUi();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_isPlayer(route)) DisplayMode.restoreUi();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (_isPlayer(oldRoute) && !_isPlayer(newRoute)) DisplayMode.restoreUi();
  }

  static bool _isPlayer(Route<dynamic>? route) =>
      route?.settings.name == kPlayerRouteName;
}
