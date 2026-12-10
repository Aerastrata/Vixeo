import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../features/auth/auth_controller.dart';
import '../widgets.dart';

/// The address typed last, kept across the rebuild that a failed attempt
/// causes: connecting flips the app to its splash and back, which remounts
/// this screen, and losing what was typed would mean retyping it after every
/// typo.
String _lastAttempt = '';

/// First run: ask for the Jellyfin server's address.
class MobileConnectScreen extends ConsumerStatefulWidget {
  const MobileConnectScreen({super.key});

  @override
  ConsumerState<MobileConnectScreen> createState() =>
      _MobileConnectScreenState();
}

class _MobileConnectScreenState extends ConsumerState<MobileConnectScreen> {
  late final TextEditingController _url = TextEditingController(
    text: _lastAttempt,
  );

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  void _connect() {
    final url = _url.text.trim();
    if (url.isEmpty) return;
    _lastAttempt = url;
    FocusScope.of(context).unfocus();
    ref.read(authControllerProvider.notifier).setServer(url);
  }

  @override
  Widget build(BuildContext context) {
    final error = ref.watch(authControllerProvider.select((s) => s.error));
    return Scaffold(
      backgroundColor: VixeoColors.canvas,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'VIXEO',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: VixeoColors.textPrimary,
                      fontSize: 34,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 4,
                    ),
                  ),
                  const SizedBox(height: 40),
                  const Text(
                    'Connect to your server',
                    style: TextStyle(
                      color: VixeoColors.textPrimary,
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    "Your Jellyfin server's address, like 192.168.1.20:8096.",
                    style: TextStyle(color: VixeoColors.textSecondary),
                  ),
                  const SizedBox(height: 20),
                  TextField(
                    controller: _url,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    textInputAction: TextInputAction.go,
                    onSubmitted: (_) => _connect(),
                    style: const TextStyle(fontSize: 17),
                    decoration: InputDecoration(
                      hintText: 'Server address',
                      filled: true,
                      fillColor: VixeoColors.surface,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(kMobileRadius),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      error,
                      style: const TextStyle(color: Color(0xFFFF8A80)),
                    ),
                  ],
                  const SizedBox(height: 20),
                  PrimaryButton(
                    label: 'Connect',
                    onPressed: _connect,
                    expand: true,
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
