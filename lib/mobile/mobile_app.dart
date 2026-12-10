import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme/app_theme.dart';
import '../features/auth/auth_controller.dart';
import '../features/playback/playback_prefs.dart';
import '../services/loved_items_store.dart';
import 'auth/connect_screen.dart';
import 'auth/profiles_screen.dart';
import 'shell.dart';

/// Root of the phone app (`--flavor mobile`).
///
/// Shares everything below the screens with the TV app: the Jellyfin service,
/// auth, the feature controllers and the native video view. What it does not
/// share is the TV's presentation: no 1920 canvas, no D-pad focus, no intro
/// bumper, no screensaver and no display-mode switching. The browsing UI is
/// portrait; the player turns the phone sideways for itself.
class MobileApp extends ConsumerStatefulWidget {
  const MobileApp({super.key});

  @override
  ConsumerState<MobileApp> createState() => _MobileAppState();
}

class _MobileAppState extends ConsumerState<MobileApp> {
  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    Future.microtask(() {
      ref.read(authControllerProvider.notifier).restore();
      ref.read(playbackPrefsProvider.notifier).restore();
      ref.read(lovedItemsProvider.notifier).restore();
    });
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(authControllerProvider).status;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.light,
      ),
      child: MaterialApp(
        title: 'Vixeo',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.dark,
        home: AnimatedSwitcher(
          duration: const Duration(milliseconds: 250),
          child: switch (status) {
            AuthStatus.loading => const _Splash(key: ValueKey('splash')),
            AuthStatus.needsServer => const MobileConnectScreen(
              key: ValueKey('connect'),
            ),
            AuthStatus.selectingProfile => const MobileProfilesScreen(
              key: ValueKey('profiles'),
            ),
            AuthStatus.authenticated => const MobileShell(
              key: ValueKey('shell'),
            ),
          },
        ),
      ),
    );
  }
}

class _Splash extends StatelessWidget {
  const _Splash({super.key});

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: VixeoColors.canvas,
      body: Center(
        child: SizedBox(
          width: 28,
          height: 28,
          child: CircularProgressIndicator(
            strokeWidth: 2.6,
            color: VixeoColors.textSecondary,
          ),
        ),
      ),
    );
  }
}
