import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';

import 'core/theme/app_theme.dart';
import 'core/widgets/aurora_backdrop.dart';
import 'core/widgets/vixeo_intro.dart';
import 'features/auth/auth_controller.dart';
import 'features/auth/profile_screen.dart';
import 'features/auth/server_connect_screen.dart';
import 'features/playback/playback_prefs.dart';
import 'features/screensaver/screensaver.dart';
import 'features/shell/app_shell.dart';
import 'services/display_mode_service.dart';
import 'services/loved_items_store.dart';

/// Lets any screen (e.g. Home, to pause its spotlight/hover trailers) know
/// when a route is pushed on top of it or popped back to it, since a pushed
/// route (Detail, Player) otherwise leaves screens beneath it fully mounted
/// and still playing.
final RouteObserver<ModalRoute<void>> vixeoRouteObserver =
    RouteObserver<ModalRoute<void>>();

/// Root of the Vixeo app. Restores any saved session on startup, then routes
/// between the connect / profile / shell flows based on auth status.
class VixeoApp extends ConsumerStatefulWidget {
  const VixeoApp({super.key});

  @override
  ConsumerState<VixeoApp> createState() => _VixeoAppState();
}

class _VixeoAppState extends ConsumerState<VixeoApp> {
  /// Once the branded intro has played out and been removed, the app is shown
  /// bare (no overlay). Never shows again for the life of the process.
  bool _introDone = false;

  @override
  void initState() {
    super.initState();
    // Keep the intro's opening beats on a clear UI thread: hold the heavy
    // startup work — native player init and the session restore (network +
    // profile-list JSON parse, the part that janks) — off the first frames so
    // the bumper animates smoothly instead of sharing frames with it. Playback
    // is many seconds away (intro → profile → browse), so deferring mpv init is
    // safe, and the bumper covers the restore latency.
    Future.delayed(const Duration(milliseconds: 900), () {
      if (!mounted) return;
      MediaKit.ensureInitialized();
      ref.read(authControllerProvider.notifier).restore();
      ref.read(playbackPrefsProvider.notifier).restore();
      ref.read(lovedItemsProvider.notifier).restore();
    });
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(authControllerProvider).status;
    // The bumper holds until the session has resolved past `loading`.
    final ready = status != AuthStatus.loading;

    return MaterialApp(
      title: 'Vixeo',
      debugShowCheckedModeBanner: false,

      theme: AppTheme.dark,
      // Let horizontal carousels be dragged with a mouse/trackpad on desktop.
      scrollBehavior: const _DragScrollBehavior(),
      // [DisplayModeObserver] is what puts the panel back on the browsing
      // refresh rate when a player pops — independent of that screen's own
      // teardown, because a missed restore strands the whole UI at the last
      // video's frame rate.
      navigatorObservers: [vixeoRouteObserver, DisplayModeObserver()],
      // IdleScreensaver wraps the whole app *outside* the TV letterbox scaling,
      // so its rotating art fills the physical panel edge-to-edge and its key /
      // pointer listeners catch activity anywhere in the app.
      builder: (context, child) =>
          IdleScreensaver(child: _tvScaled(context, _withIntro(child, ready))),
      home: switch (status) {
        AuthStatus.loading => const _Splash(),
        AuthStatus.needsServer => const ServerConnectScreen(),
        AuthStatus.selectingProfile => const ProfileScreen(),
        AuthStatus.authenticated => const AppShell(),
      },
    );
  }

  /// Overlays the cold-start bumper on top of the app until it has played out.
  Widget _withIntro(Widget? child, bool ready) {
    final content = child ?? const SizedBox.shrink();
    if (_introDone) return content;
    return Stack(
      fit: StackFit.expand,
      children: [
        content,
        VixeoIntro(
          ready: ready,
          onFinished: () => setState(() => _introDone = true),
        ),
      ],
    );
  }
}

/// Vixeo's fixed sizes are tuned for a ~1920×1080 logical canvas (the desktop).
/// Android TV hands apps a ~960×540 logical canvas (devicePixelRatio 2 over a
/// 1080p surface), which makes every size 2× too big and overflows the screen.
/// On TV-shaped displays (a large physical panel but a small logical size), lay
/// the UI out at the 1920×1080 design size and scale it down to fit, so it
/// looks exactly like the desktop. Desktop (already ~1920 logical) and phones
/// are left untouched.
///
/// This is a *fallback*. MainActivity asks Android for the density that makes
/// the canvas 1920 wide, so on the TV this normally finds `mq.size.width` is
/// already 1920 and does nothing. Scaling the whole app is not free: it puts a
/// transform over every layer, and Flutter only supports translation for
/// Android platform views — under it the video's SurfaceView punched its
/// transparent hole from untransformed bounds and leaked the UI beneath into
/// the letterbox bars. So this only engages where the density override didn't
/// take, and the player is the thing to check if it ever does.
Widget _tvScaled(BuildContext context, Widget? child) {
  final content = child ?? const SizedBox.shrink();
  final mq = MediaQuery.of(context);
  final physicalWidth = mq.size.width * mq.devicePixelRatio;
  final isTv = physicalWidth >= 1920 && mq.size.width < 1400;
  if (!isTv) return content;

  const design = Size(1920, 1080);
  return ColoredBox(
    color: VixeoColors.canvas,
    child: FittedBox(
      fit: BoxFit.contain,
      clipBehavior: Clip.hardEdge,
      child: SizedBox(
        width: design.width,
        height: design.height,
        child: MediaQuery(
          data: mq.copyWith(size: design),
          child: content,
        ),
      ),
    ),
  );
}

/// Enables click-and-drag scrolling with a mouse, trackpad, and stylus in
/// addition to touch, so the horizontal poster rows can be scrolled on desktop.
class _DragScrollBehavior extends MaterialScrollBehavior {
  const _DragScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
  };
}

/// Shown behind the intro bumper while the session restores. Deliberately a
/// static brand mark (no spinner): the bumper sits on top until the app is
/// ready, so a rotating loader here would only ever risk peeking through as
/// jitter. Kept as a defensive fallback for the rare frame it's uncovered.
class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: AuroraBackdrop(
        child: Center(
          child: Image(
            image: AssetImage('assets/branding/vixeo_wordmark.png'),
            width: 320,
            filterQuality: FilterQuality.medium,
            isAntiAlias: true,
          ),
        ),
      ),
    );
  }
}
