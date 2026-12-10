import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass.dart';
import '../../services/seerr_service.dart';
import 'api_keys_controller.dart';
import 'seerr_controller.dart';

/// The settings rows that need typed input open one of these. They are dialogs
/// rather than another column in the page because this box's on-screen keyboard
/// covers the lower half of the screen — the panel is anchored high so the
/// field it is editing stays above it.
class _Pane extends StatelessWidget {
  const _Pane({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      alignment: const Alignment(0, -0.5),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: GlassPanel(
          strong: true,
          padding: const EdgeInsets.all(30),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 26,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 20),
              ...children,
            ],
          ),
        ),
      ),
    );
  }
}

InputDecoration _glassInput(String hint) => InputDecoration(
  hintText: hint,
  hintStyle: const TextStyle(color: VixeoColors.textMuted),
  filled: true,
  fillColor: VixeoSpace.glassFill,
  enabledBorder: OutlineInputBorder(
    borderRadius: BorderRadius.circular(12),
    borderSide: const BorderSide(color: VixeoSpace.glassBorder),
  ),
  focusedBorder: OutlineInputBorder(
    borderRadius: BorderRadius.circular(12),
    borderSide: const BorderSide(color: VixeoColors.auroraMid, width: 1.5),
  ),
);

/// Settings → Discovery → Seerr server.
Future<void> showSeerrDialog(BuildContext context) => showDialog<void>(
  context: context,
  barrierColor: Colors.black.withValues(alpha: 0.6),
  builder: (_) => const _SeerrDialog(),
);

class _SeerrDialog extends ConsumerStatefulWidget {
  const _SeerrDialog();

  @override
  ConsumerState<_SeerrDialog> createState() => _SeerrDialogState();
}

class _SeerrDialogState extends ConsumerState<_SeerrDialog> {
  late final TextEditingController _url = TextEditingController(
    text: ref.read(seerrConfigProvider).baseUrl,
  );
  late final TextEditingController _key = TextEditingController(
    text: ref.read(seerrConfigProvider).apiKey,
  );
  bool _busy = false;
  String? _status;
  bool _ok = false;

  @override
  void dispose() {
    _url.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _testAndSave() async {
    final url = _url.text.trim();
    final key = _key.text.trim();
    if (url.isEmpty || key.isEmpty) {
      setState(() {
        _ok = false;
        _status = 'Enter both a server URL and an API key.';
      });
      return;
    }
    setState(() {
      _busy = true;
      _status = null;
    });
    final normalized = url.startsWith('http') ? url : 'http://$url';
    try {
      final version = await ref
          .read(seerrServiceProvider)
          .testConnection(baseUrl: normalized, apiKey: key);
      await ref
          .read(seerrConfigProvider.notifier)
          .save(baseUrl: url, apiKey: key);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _ok = true;
        _status = 'Connected · v$version';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _ok = false;
        _status = 'Could not connect. Check the URL and API key.';
      });
    }
  }

  Future<void> _clear() async {
    await ref.read(seerrConfigProvider.notifier).clear();
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final configured = ref.watch(seerrConfigProvider).isConfigured;
    return _Pane(
      title: 'Seerr server',
      children: [
        const Text(
          'The Seerr instance used to browse and request titles.',
          style: TextStyle(color: VixeoColors.textMuted, fontSize: 17),
        ),
        const SizedBox(height: 14),
        TvTextField(
          controller: _url,
          autofocus: true,
          decoration: _glassInput('https://seerr.example.com'),
        ),
        const SizedBox(height: 12),
        TvTextField(
          controller: _key,
          obscureText: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _testAndSave(),
          decoration: _glassInput('API key'),
        ),
        if (_status != null) ...[
          const SizedBox(height: 14),
          Row(
            children: [
              Icon(
                _ok ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                color: _ok ? VixeoColors.match : VixeoColors.textMuted,
                size: 22,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  _status!,
                  style: const TextStyle(
                    color: VixeoColors.textSecondary,
                    fontSize: 17,
                  ),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 20),
        AuroraButton(
          label: 'Test & save',
          expand: true,
          busy: _busy,
          focusable: true,
          onPressed: _testAndSave,
        ),
        if (configured) ...[
          const SizedBox(height: 12),
          GhostButton(
            label: 'Disconnect',
            icon: Icons.link_off_rounded,
            expand: true,
            focusable: true,
            onPressed: _clear,
          ),
        ],
      ],
    );
  }
}

/// Settings → Discovery → TMDB API key.
Future<void> showTmdbDialog(BuildContext context) => showDialog<void>(
  context: context,
  barrierColor: Colors.black.withValues(alpha: 0.6),
  builder: (_) => const _TmdbDialog(),
);

class _TmdbDialog extends ConsumerStatefulWidget {
  const _TmdbDialog();

  @override
  ConsumerState<_TmdbDialog> createState() => _TmdbDialogState();
}

class _TmdbDialogState extends ConsumerState<_TmdbDialog> {
  late final TextEditingController _tmdb = TextEditingController(
    text: ref.read(apiKeysProvider).isPersonalTmdb
        ? ref.read(apiKeysProvider).tmdb
        : '',
  );
  String? _status;

  @override
  void dispose() {
    _tmdb.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    await ref.read(apiKeysProvider.notifier).setTmdb(_tmdb.text);
    if (!mounted) return;
    setState(
      () => _status = _tmdb.text.trim().isEmpty
          ? ApiKeys.defaultTmdb.isEmpty
              ? 'Cleared.'
              : 'Cleared — back to the built-in key.'
          : 'Saved. Artwork now goes through your key.',
    );
  }

  @override
  Widget build(BuildContext context) {
    return _Pane(
      title: 'Personal TMDB key',
      children: [
        const Text(
          'Title artwork is looked up with a TMDB key. If this build came '
          'with one built in, that is enough; enter your own to send the '
          'lookups through your account — a free v3 key from themoviedb.org, '
          'under Settings → API. Leave it empty to go back to the built-in one.',
          style: TextStyle(
            color: VixeoColors.textMuted,
            fontSize: 17,
            height: 1.35,
          ),
        ),
        const SizedBox(height: 16),
        TvTextField(
          controller: _tmdb,
          autofocus: true,
          obscureText: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _save(),
          decoration: _glassInput('TMDB API key (v3)'),
        ),
        if (_status != null) ...[
          const SizedBox(height: 12),
          Text(
            _status!,
            style: const TextStyle(
              color: VixeoColors.textSecondary,
              fontSize: 17,
            ),
          ),
        ],
        const SizedBox(height: 18),
        AuroraButton(
          label: 'Save',
          expand: true,
          focusable: true,
          onPressed: _save,
        ),
      ],
    );
  }
}
