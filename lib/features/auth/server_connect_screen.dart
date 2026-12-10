import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/aurora_backdrop.dart';
import '../../core/widgets/glass.dart';
import 'auth_controller.dart';

/// First-run screen: enter the Jellyfin server address. A single glass card
/// centred over the aurora backdrop.
class ServerConnectScreen extends ConsumerStatefulWidget {
  const ServerConnectScreen({super.key});

  @override
  ConsumerState<ServerConnectScreen> createState() =>
      _ServerConnectScreenState();
}

class _ServerConnectScreenState extends ConsumerState<ServerConnectScreen> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _connect() {
    final url = _normalize(_controller.text);
    if (url.isEmpty) return;
    ref.read(authControllerProvider.notifier).setServer(url);
  }

  /// Make what someone actually types on a TV remote into a url the client can
  /// use. Typing "192.168.1.10:8096" is the natural thing to enter — the
  /// address *is* the address — but without a scheme it isn't a valid url and
  /// the connection just fails with nothing useful to show for it. Assume plain
  /// http (a Jellyfin box on the LAN, which is what this screen is for) unless
  /// a scheme was given, and drop a trailing slash so the paths built on top of
  /// it don't end up doubled.
  static String _normalize(String raw) {
    var u = raw.trim();
    if (u.isEmpty) return u;
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'http://$u';
    }
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(authControllerProvider);
    final connecting = state.status == AuthStatus.loading;

    return Scaffold(
      resizeToAvoidBottomInset: true,
      body: AuroraBackdrop(
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                // Anchor the card in the upper third. On Android TV the leanback
                // keyboard floats over the bottom of the screen without resizing
                // the app, so a vertically-centred field gets covered; keeping
                // the field high leaves the whole lower half free for the IME.
                child: Align(
                  alignment: const Alignment(0, -0.55),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: GlassPanel(
                      padding: const EdgeInsets.all(36),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const _Wordmark(),
                          const SizedBox(height: 6),
                          const Text(
                            'Your library, beautifully.',
                            style: TextStyle(
                              color: VixeoColors.textSecondary,
                              fontSize: 19,
                            ),
                          ),
                          const SizedBox(height: 32),
                          const Text(
                            'Server address',
                            style: TextStyle(
                              color: VixeoColors.textSecondary,
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 8),
                          TvTextField(
                            controller: _controller,
                            autofocus: true,
                            textInputAction: TextInputAction.go,
                            onSubmitted: (_) => _connect(),
                            decoration: InputDecoration(
                              hintText: 'http://192.168.1.10:8096',
                              hintStyle: const TextStyle(
                                color: VixeoColors.textMuted,
                              ),
                              filled: true,
                              fillColor: VixeoSpace.glassFill,
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: const BorderSide(
                                  color: VixeoSpace.glassBorder,
                                ),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: const BorderSide(
                                  color: VixeoColors.auroraMid,
                                  width: 1.5,
                                ),
                              ),
                            ),
                          ),
                          if (state.error != null) ...[
                            const SizedBox(height: 14),
                            Text(
                              state.error!,
                              style: const TextStyle(
                                color: Color(0xFFFF6B7A),
                                fontSize: 17,
                              ),
                            ),
                          ],
                          const SizedBox(height: 28),
                          AuroraButton(
                            label: 'Connect',
                            icon: Icons.arrow_forward_rounded,
                            expand: true,
                            busy: connecting,
                            focusable: true,
                            onPressed: _connect,
                          ),
                        ],
                      ), // Column
                    ), // GlassPanel
                  ), // ConstrainedBox (maxWidth)
                ), // Center
              ), // ConstrainedBox (minHeight)
            ), // SingleChildScrollView
          ), // LayoutBuilder
        ), // SafeArea
      ), // AuroraBackdrop
    );
  }
}

class _Wordmark extends StatelessWidget {
  const _Wordmark();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            gradient: VixeoColors.aurora,
            borderRadius: BorderRadius.circular(11),
            boxShadow: [
              BoxShadow(
                color: VixeoColors.auroraStart.withValues(alpha: 0.5),
                blurRadius: 18,
              ),
            ],
          ),
          child: const Icon(
            Icons.auto_awesome_rounded,
            color: Colors.white,
            size: 22,
          ),
        ),
        const SizedBox(width: 12),
        const Image(
          image: AssetImage('assets/branding/vixeo_wordmark.png'),
          height: 42,
          filterQuality: FilterQuality.medium,
          isAntiAlias: true,
        ),
      ],
    );
  }
}
