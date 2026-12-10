import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../features/auth/auth_controller.dart';
import '../../features/auth/avatars.dart';
import '../../features/auth/profile_settings.dart';
import '../widgets.dart';

/// "Who's watching?" on a phone: the same profiles, avatars, names, order and
/// PINs as the TV (all of it lives in the shared auth and profile stores), as a
/// tap grid. A profile with a saved session goes straight in; one without asks
/// for a password or a Quick Connect code.
class MobileProfilesScreen extends ConsumerWidget {
  const MobileProfilesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authControllerProvider);
    final settings = ref.watch(profileSettingsProvider);
    final profiles = sortByOrder<Profile>(
      settings,
      auth.serverUrl,
      auth.profiles,
      (p) => p.userId,
    );

    return Scaffold(
      backgroundColor: VixeoColors.canvas,
      body: SafeArea(
        child: Column(
          children: [
            const SizedBox(height: 48),
            const Text(
              "Who's watching?",
              style: TextStyle(
                color: VixeoColors.textPrimary,
                fontSize: 26,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 32),
            Expanded(
              child: GridView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 150,
                  mainAxisSpacing: 24,
                  crossAxisSpacing: 24,
                  childAspectRatio: 0.78,
                ),
                itemCount: profiles.length + 1,
                itemBuilder: (context, i) {
                  if (i == profiles.length) {
                    return _Tile(
                      label: 'Add profile',
                      onTap: () => _signIn(context, null),
                      child: const ColoredBox(
                        color: VixeoColors.surfaceHigh,
                        child: Icon(
                          Icons.add_rounded,
                          size: 40,
                          color: VixeoColors.textSecondary,
                        ),
                      ),
                    );
                  }
                  final p = profiles[i];
                  return _Tile(
                    label: displayNameFor(
                      settings,
                      auth.serverUrl,
                      p.userId,
                      p.username,
                    ),
                    busy: auth.busyUserId == p.userId,
                    onTap: () => _open(context, ref, p),
                    child: ProfileAvatar(
                      serverUrl: auth.serverUrl,
                      userId: p.userId,
                    ),
                  );
                },
              ),
            ),
            TextButton(
              onPressed: () =>
                  ref.read(authControllerProvider.notifier).changeServer(),
              child: const Text(
                'Change server',
                style: TextStyle(color: VixeoColors.textSecondary),
              ),
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  Future<void> _open(BuildContext context, WidgetRef ref, Profile p) async {
    final serverUrl = ref.read(authControllerProvider).serverUrl;
    final settings = ref
        .read(profileSettingsProvider.notifier)
        .settingsFor(serverUrl ?? '', p.userId);
    if (settings.hasPin) {
      final entered = await _askPin(context);
      if (entered == null || !context.mounted) return;
      if (entered != settings.pin) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Incorrect PIN')));
        return;
      }
    }
    if (!context.mounted) return;
    if (p.hasSession) {
      ref.read(authControllerProvider.notifier).selectProfile(p);
    } else {
      _signIn(context, p);
    }
  }

  void _signIn(BuildContext context, Profile? p) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: VixeoColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _SignInSheet(profile: p),
    );
  }

  Future<String?> _askPin(BuildContext context) {
    final pin = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: VixeoColors.surface,
        title: const Text('Enter PIN'),
        content: TextField(
          controller: pin,
          autofocus: true,
          obscureText: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          onSubmitted: (v) => Navigator.of(context).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(pin.text),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    required this.label,
    required this.onTap,
    required this.child,
    this.busy = false,
  });

  final String label;
  final VoidCallback onTap;
  final Widget child;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: busy ? null : onTap,
      behavior: HitTestBehavior.opaque,
      child: Column(
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(22),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  child,
                  if (busy)
                    const ColoredBox(
                      color: Colors.black45,
                      child: Center(
                        child: CircularProgressIndicator(strokeWidth: 2.6),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: VixeoColors.textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// Password sign-in for a profile without a saved session, or for a username
/// typed by hand ([profile] null). Quick Connect is offered too: approve the
/// code from another signed-in device and no password is needed.
class _SignInSheet extends ConsumerStatefulWidget {
  const _SignInSheet({this.profile});

  final Profile? profile;

  @override
  ConsumerState<_SignInSheet> createState() => _SignInSheetState();
}

class _SignInSheetState extends ConsumerState<_SignInSheet> {
  late final TextEditingController _user = TextEditingController(
    text: widget.profile?.username ?? '',
  );
  final TextEditingController _pass = TextEditingController();
  bool _busy = false;
  bool _quickConnect = false;

  @override
  void dispose() {
    if (_quickConnect) {
      ref.read(authControllerProvider.notifier).cancelQuickConnect();
    }
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final user = _user.text.trim();
    if (user.isEmpty) return;
    setState(() => _busy = true);
    await ref
        .read(authControllerProvider.notifier)
        .authenticate(username: user, password: _pass.text);
    if (!mounted) return;
    setState(() => _busy = false);
  }

  void _startQuickConnect() {
    setState(() => _quickConnect = true);
    ref.read(authControllerProvider.notifier).startQuickConnect();
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authControllerProvider);
    // Signed in: the app has already switched to the shell under this sheet.
    if (auth.status == AuthStatus.authenticated) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).maybePop();
      });
    }
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 24, 24, 24 + inset),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: _quickConnect ? _quickConnectBody(auth) : _passwordBody(auth),
      ),
    );
  }

  List<Widget> _passwordBody(AuthState auth) {
    final fixedUser = widget.profile != null;
    return [
      Text(
        fixedUser ? 'Sign in as ${widget.profile!.username}' : 'Sign in',
        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 16),
      if (!fixedUser) ...[
        _field(_user, 'Username', autofocus: true),
        const SizedBox(height: 12),
      ],
      _field(_pass, 'Password', obscure: true, autofocus: fixedUser),
      if (auth.error != null) ...[
        const SizedBox(height: 10),
        Text(auth.error!, style: const TextStyle(color: Color(0xFFFF8A80))),
      ],
      const SizedBox(height: 18),
      PrimaryButton(
        label: 'Sign in',
        onPressed: _submit,
        busy: _busy,
        expand: true,
      ),
      const SizedBox(height: 10),
      SecondaryButton(
        label: 'Use Quick Connect',
        onPressed: _startQuickConnect,
        expand: true,
      ),
    ];
  }

  List<Widget> _quickConnectBody(AuthState auth) {
    final code = auth.quickConnectCode;
    return [
      const Text(
        'Quick Connect',
        style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 8),
      const Text(
        'On a device that is already signed in, open Quick Connect in your '
        'Jellyfin settings and enter this code.',
        style: TextStyle(color: VixeoColors.textSecondary),
      ),
      const SizedBox(height: 24),
      Center(
        child: code == null
            ? const CircularProgressIndicator(strokeWidth: 2.6)
            : SelectableText(
                code,
                style: const TextStyle(
                  fontSize: 40,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 8,
                ),
              ),
      ),
      if (auth.error != null) ...[
        const SizedBox(height: 12),
        Text(auth.error!, style: const TextStyle(color: Color(0xFFFF8A80))),
      ],
      const SizedBox(height: 24),
      SecondaryButton(
        label: 'Use a password instead',
        onPressed: () {
          ref.read(authControllerProvider.notifier).cancelQuickConnect();
          setState(() => _quickConnect = false);
        },
        expand: true,
      ),
    ];
  }

  Widget _field(
    TextEditingController c,
    String hint, {
    bool obscure = false,
    bool autofocus = false,
  }) {
    return TextField(
      controller: c,
      obscureText: obscure,
      autofocus: autofocus,
      autocorrect: false,
      onSubmitted: obscure ? (_) => _submit() : null,
      decoration: InputDecoration(
        hintText: hint,
        filled: true,
        fillColor: VixeoColors.surfaceHigh,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(kMobileRadius),
          borderSide: BorderSide.none,
        ),
      ),
    );
  }
}
