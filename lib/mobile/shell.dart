import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme/app_theme.dart';
import '../features/auth/auth_controller.dart';
import '../features/auth/avatars.dart';
import 'home_screen.dart';
import 'widgets.dart';

/// The signed-in phone app: a bottom tab bar over the main sections.
///
/// First slice: Home and Account. Search, Discover and My List come next; the
/// tabs are an [IndexedStack] so each keeps its scroll position when you come
/// back to it.
class MobileShell extends ConsumerStatefulWidget {
  const MobileShell({super.key});

  @override
  ConsumerState<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends ConsumerState<MobileShell> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: VixeoColors.canvas,
      body: IndexedStack(
        index: _index,
        children: const [MobileHomeScreen(), _AccountTab()],
      ),
      bottomNavigationBar: NavigationBarTheme(
        data: NavigationBarThemeData(
          backgroundColor: const Color(0xF2050505),
          indicatorColor: VixeoSpace.glassFillStrong,
          labelTextStyle: WidgetStateProperty.resolveWith(
            (states) => TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: states.contains(WidgetState.selected)
                  ? VixeoColors.textPrimary
                  : VixeoColors.textMuted,
            ),
          ),
          iconTheme: WidgetStateProperty.resolveWith(
            (states) => IconThemeData(
              color: states.contains(WidgetState.selected)
                  ? VixeoColors.textPrimary
                  : VixeoColors.textMuted,
            ),
          ),
        ),
        child: NavigationBar(
          height: 64,
          selectedIndex: _index,
          onDestinationSelected: (i) => setState(() => _index = i),
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.home_outlined),
              selectedIcon: Icon(Icons.home_rounded),
              label: 'Home',
            ),
            NavigationDestination(
              icon: Icon(Icons.person_outline_rounded),
              selectedIcon: Icon(Icons.person_rounded),
              label: 'Account',
            ),
          ],
        ),
      ),
    );
  }
}

/// Who is signed in, and the ways out: switch profile or change server.
class _AccountTab extends ConsumerWidget {
  const _AccountTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authControllerProvider);
    final service = ref.watch(jellyfinServiceProvider);
    final notifier = ref.read(authControllerProvider.notifier);
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(kMobileGutter),
        children: [
          const SizedBox(height: 24),
          Center(
            child: SizedBox(
              width: 96,
              height: 96,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(22),
                child: ProfileAvatar(
                  serverUrl: auth.serverUrl,
                  userId: service.userId,
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            auth.activeUsername ?? '',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text(
            auth.serverUrl ?? '',
            textAlign: TextAlign.center,
            style: const TextStyle(color: VixeoColors.textMuted),
          ),
          const SizedBox(height: 32),
          SecondaryButton(
            label: 'Switch profile',
            icon: Icons.people_alt_outlined,
            onPressed: notifier.switchProfile,
            expand: true,
          ),
          const SizedBox(height: 10),
          SecondaryButton(
            label: 'Change server',
            icon: Icons.dns_outlined,
            onPressed: notifier.changeServer,
            expand: true,
          ),
        ],
      ),
    );
  }
}
