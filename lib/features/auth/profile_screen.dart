import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/motion.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/aurora_backdrop.dart';
import '../../core/widgets/glass.dart';
import 'auth_controller.dart';
import 'avatars.dart';
import 'pin_dialog.dart';
import 'profile_editor_screen.dart';
import 'profile_settings.dart';

/// "Who's watching?" — a grid of profile tiles over the aurora backdrop. A
/// tile with a saved session enters straight away; otherwise a glass password
/// sheet slides in. The pencil below the grid toggles edit mode, in which
/// picking a profile opens its editor instead of signing in. Fully
/// keyboard-navigable: arrows move across the tiles, Enter selects.
class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  final FocusNode _focus = FocusNode(debugLabel: 'ProfileGrid');
  int _selected = 0;

  /// The profile-row stop Down last left from, so Up back out of the Edit
  /// pencil returns to the same tile instead of always landing on the first.
  int _lastRowIndex = 0;

  /// When on, the pencil is lit and tapping a profile opens its editor.
  bool _editing = false;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  /// The profiles in their on-screen (user-customized) order.
  List<Profile> _orderedProfiles(AuthState state) => sortByOrder(
    ref.read(profileSettingsProvider),
    state.serverUrl,
    state.profiles,
    (p) => p.userId,
  );

  KeyEventResult _handleKey(int count, FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (count == 0) return KeyEventResult.ignored;
    // Two rows: the profile tiles (+ "Add") on top, the Edit pencil on its
    // own below. Left/Right only ever move across the top row; Down drops
    // straight to Edit from wherever you are in it, and Up returns to
    // whichever tile you left — neither one steps sideways.
    final addStop = count - 2;
    final editStop = count - 1;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight) {
      if (_selected < addStop) {
        setState(() => _lastRowIndex = ++_selected);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (_selected > 0 && _selected <= addStop) {
        setState(() => _lastRowIndex = --_selected);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (_selected <= addStop) setState(() => _selected = editStop);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (_selected == editStop) {
        setState(() => _selected = _lastRowIndex.clamp(0, addStop));
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space) {
      _activate();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _activate() {
    final profiles = _orderedProfiles(ref.read(authControllerProvider));
    if (_selected < profiles.length) {
      _open(profiles[_selected]);
    } else if (_selected == profiles.length) {
      _showAddProfile();
    } else {
      setState(() => _editing = !_editing);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(authControllerProvider);
    final settings = ref.watch(profileSettingsProvider);
    final profiles = _orderedProfiles(state);

    // Profile tiles, then the "add" tile, then the edit pencil.
    final addStop = profiles.length;
    final editStop = profiles.length + 1;
    final count = profiles.length + 2;
    if (_selected >= count) _selected = count - 1;

    return Scaffold(
      body: AuroraBackdrop(
        child: SafeArea(
          child: Focus(
            focusNode: _focus,
            autofocus: true,
            onKeyEvent: (node, event) => _handleKey(count, node, event),
            child: Column(
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(48, 28, 48, 0),
                  child: Row(
                    children: [
                      Image(
                        image: AssetImage('assets/branding/vixeo_wordmark.png'),
                        height: 34,
                        filterQuality: FilterQuality.medium,
                        isAntiAlias: true,
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          "Who's watching?",
                          style: TextStyle(
                            color: VixeoColors.textPrimary,
                            fontSize: 56,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 52),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1248),
                          child: Wrap(
                            alignment: WrapAlignment.center,
                            // Tile size and this gap are sized off Bingie's
                            // (Kodi skin) own profile picker, measured directly
                            // on the TV: a 240px tile with a 56px gap, vs this
                            // screen's old 200/36.
                            spacing: 56,
                            runSpacing: 56,
                            children: [
                              for (var i = 0; i < profiles.length; i++)
                                _ProfileTile(
                                  username: displayNameFor(
                                    settings,
                                    state.serverUrl,
                                    profiles[i].userId,
                                    profiles[i].username,
                                  ),
                                  serverUrl: state.serverUrl,
                                  userId: profiles[i].userId,
                                  busy: state.busyUserId == profiles[i].userId,
                                  editing: _editing,
                                  selected: _selected == i,
                                  onTap: () => _open(profiles[i]),
                                ).vixeoEnter(index: i),
                              _AddProfileTile(
                                selected: _selected == addStop,
                                onTap: _showAddProfile,
                              ).vixeoEnter(index: profiles.length),
                            ],
                          ),
                        ),
                        const SizedBox(height: 36),
                        _EditToggle(
                          active: _editing,
                          focused: _selected == editStop,
                          onTap: () => setState(() => _editing = !_editing),
                        ),
                        if (state.error != null) ...[
                          const SizedBox(height: 24),
                          Text(
                            state.error!,
                            style: const TextStyle(
                              color: Color(0xFFFF6B7A),
                              fontSize: 18,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _open(Profile p) async {
    final state = ref.read(authControllerProvider);
    final serverUrl = state.serverUrl;

    // Edit mode: open the profile editor rather than signing in.
    if (_editing) {
      if (serverUrl == null) return;
      Navigator.of(context).push(
        ProfileEditorScreen.route(
          serverUrl: serverUrl,
          userId: p.userId,
          username: p.username,
          orderedIds: [for (final e in _orderedProfiles(state)) e.userId],
        ),
      );
      return;
    }

    // A local PIN, if set, gates entry before we hand off to the session.
    final settings = ref
        .read(profileSettingsProvider.notifier)
        .settingsFor(serverUrl ?? '', p.userId);
    if (settings.hasPin) {
      final name = displayNameFor(
        ref.read(profileSettingsProvider),
        serverUrl,
        p.userId,
        p.username,
      );
      final entered = await showPinDialog(
        context,
        title: 'Enter PIN',
        subtitle: "Enter $name's PIN to continue.",
      );
      if (entered == null) return;
      if (entered != settings.pin) {
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Incorrect PIN')));
        return;
      }
    }

    if (!mounted) return;
    final notifier = ref.read(authControllerProvider.notifier);
    // A saved session carries a valid token — go straight in. Only profiles
    // without a session need a (first-time) password.
    if (p.hasSession) {
      notifier.selectProfile(p);
    } else {
      _showPasswordSheet(p);
    }
  }

  void _showPasswordSheet(Profile p) {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black54,
      builder: (_) => _PasswordDialog(profile: p),
    );
  }

  void _showAddProfile() {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black54,
      builder: (_) => const _AddProfileDialog(),
    );
  }
}

/// The pencil below the grid. Lit while edit mode is on; picking a profile then
/// opens its editor.
class _EditToggle extends StatefulWidget {
  const _EditToggle({
    required this.active,
    required this.focused,
    required this.onTap,
  });

  final bool active;
  final bool focused;
  final VoidCallback onTap;

  @override
  State<_EditToggle> createState() => _EditToggleState();
}

class _EditToggleState extends State<_EditToggle> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final hot = _hover || widget.focused || widget.active;
    return Tooltip(
      message: widget.active ? 'Done editing' : 'Edit profiles',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: 58,
            height: 58,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: widget.active || widget.focused
                  ? VixeoColors.focusFill
                  : VixeoSpace.glassFill,
              border: Border.all(
                color: widget.focused
                    ? Colors.white
                    : (hot ? Colors.white70 : VixeoSpace.buttonEdge),
                width: widget.focused ? 2 : 1.5,
              ),
            ),
            child: Icon(
              Icons.edit_rounded,
              size: 27,
              color: widget.active || widget.focused
                  ? VixeoColors.onFocus
                  : (hot ? Colors.white : VixeoColors.textSecondary),
            ),
          ),
        ),
      ),
    );
  }
}

/// A dashed "+" tile that opens a username/password sheet to add another
/// account on this server.
class _AddProfileTile extends StatefulWidget {
  const _AddProfileTile({required this.onTap, this.selected = false});
  final VoidCallback onTap;
  final bool selected;

  @override
  State<_AddProfileTile> createState() => _AddProfileTileState();
}

class _AddProfileTileState extends State<_AddProfileTile> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final hot = _hover || widget.selected;
    final scale = _down
        ? VixeoMotion.pressScale
        : (hot ? VixeoMotion.hoverScale : 1.0);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        onTapDown: (_) => setState(() => _down = true),
        onTapUp: (_) => setState(() => _down = false),
        onTapCancel: () => setState(() => _down = false),
        child: Column(
          children: [
            AnimatedScale(
              scale: scale,
              duration: VixeoMotion.base,
              curve: _down ? Curves.easeOut : VixeoMotion.pop,
              child: Container(
                width: 240,
                height: 240,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(36),
                  color: VixeoSpace.glassFill,
                  border: Border.all(
                    color: hot ? VixeoColors.ring : VixeoSpace.buttonEdge,
                    width: hot ? VixeoSpace.ringWidth : 1.5,
                  ),
                ),
                child: Icon(
                  Icons.add_rounded,
                  size: 86,
                  color: hot ? Colors.white : VixeoColors.textSecondary,
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Add profile',
              style: TextStyle(
                color: hot ? Colors.white : VixeoColors.textSecondary,
                fontSize: 28,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProfileTile extends StatefulWidget {
  const _ProfileTile({
    required this.username,
    required this.serverUrl,
    required this.userId,
    required this.busy,
    required this.onTap,
    this.editing = false,
    this.selected = false,
  });

  final String username;
  final String? serverUrl;
  final String userId;
  final bool busy;
  final VoidCallback onTap;

  /// Edit mode is active — show a pencil badge to signal a tap opens the editor.
  final bool editing;
  final bool selected;

  @override
  State<_ProfileTile> createState() => _ProfileTileState();
}

/// The avatar's corner radius inside a profile tile; the focus plate wraps it
/// at this plus [VixeoSpace.ringWidth].
const double _kAvatarRadius = 32.5;

class _ProfileTileState extends State<_ProfileTile> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final hot = _hover || widget.selected;
    final scale = _down
        ? VixeoMotion.pressScale
        : (hot ? VixeoMotion.hoverScale : 1.0);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        onTapDown: (_) => setState(() => _down = true),
        onTapUp: (_) => setState(() => _down = false),
        onTapCancel: () => setState(() => _down = false),
        child: Column(
          children: [
            AnimatedScale(
              scale: scale,
              duration: VixeoMotion.base,
              curve: _down ? Curves.easeOut : VixeoMotion.pop,
              child: AnimatedContainer(
                duration: VixeoMotion.base,
                curve: VixeoMotion.emphasized,
                width: 240,
                height: 240,
                padding: EdgeInsets.all(hot ? VixeoSpace.ringWidth : 0),
                // Concentric corners: the ring is the plate showing through
                // the padding, so the plate's radius must be the avatar's plus
                // the ring width. With 36 over 29 the avatar's corners poked
                // out toward the plate and the ring thinned to ~2px on every
                // diagonal. Same rule as MediaCard.
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(
                    _kAvatarRadius + VixeoSpace.ringWidth,
                  ),
                  color: hot ? VixeoColors.ring : null,
                  boxShadow: hot ? VixeoFocus.ringShadow : null,
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(_kAvatarRadius),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ProfileAvatar(
                        serverUrl: widget.serverUrl,
                        userId: widget.userId,
                      ),
                      if (widget.editing)
                        const ColoredBox(
                          color: Colors.black45,
                          child: Center(
                            child: Icon(
                              Icons.edit_rounded,
                              color: Colors.white,
                              size: 48,
                            ),
                          ),
                        ),
                      if (widget.busy)
                        const ColoredBox(
                          color: Colors.black45,
                          child: Center(
                            child: CircularProgressIndicator(
                              color: Colors.white,
                              strokeWidth: 2.5,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              widget.username,
              style: TextStyle(
                color: hot ? Colors.white : VixeoColors.textSecondary,
                fontSize: 28,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PasswordDialog extends ConsumerStatefulWidget {
  const _PasswordDialog({required this.profile});
  final Profile profile;

  @override
  ConsumerState<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends ConsumerState<_PasswordDialog> {
  final _controller = TextEditingController();

  /// Whether the dialog has swapped to the Quick Connect code panel.
  bool _qc = false;

  @override
  void dispose() {
    if (_qc) ref.read(authControllerProvider.notifier).cancelQuickConnect();
    _controller.dispose();
    super.dispose();
  }

  void _startQuickConnect() {
    ref.read(authControllerProvider.notifier).startQuickConnect();
    setState(() => _qc = true);
  }

  void _cancelQuickConnect() {
    ref.read(authControllerProvider.notifier).cancelQuickConnect();
    setState(() => _qc = false);
  }

  Future<void> _submit() async {
    await ref
        .read(authControllerProvider.notifier)
        .authenticate(
          username: widget.profile.username,
          password: _controller.text,
        );
    if (!mounted) return;
    final state = ref.read(authControllerProvider);
    if (state.status == AuthStatus.authenticated) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(authControllerProvider);
    final busy = state.busyUserId == widget.profile.userId;

    // Approved on another client — dismiss the whole dialog.
    if (_qc && state.status == AuthStatus.authenticated) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (Navigator.of(context).canPop()) Navigator.of(context).pop();
      });
    }

    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      alignment: const Alignment(0, -0.5),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: GlassPanel(
          strong: true,
          padding: const EdgeInsets.all(28),
          child: _qc
              ? _QuickConnectPanel(state: state, onBack: _cancelQuickConnect)
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Sign in as ${widget.profile.username}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 20),
                    TvTextField(
                      controller: _controller,
                      autofocus: true,
                      obscureText: true,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _submit(),
                      decoration: _glassInput('Password'),
                    ),
                    const SizedBox(height: 22),
                    AuroraButton(
                      label: 'Sign in',
                      expand: true,
                      busy: busy,
                      focusable: true,
                      onPressed: _submit,
                    ),
                    const SizedBox(height: 12),
                    // The whole point of Quick Connect on a TV is not typing a
                    // password on a remote, so it belongs here most of all — this is
                    // the dialog you actually land in when the server already lists
                    // your account. It was only ever offered on the "add account"
                    // form, which is the one path where you don't need it.
                    GhostButton(
                      label: 'Quick Connect',
                      icon: Icons.qr_code_rounded,
                      expand: true,
                      focusable: true,
                      onPressed: _startQuickConnect,
                    ),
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

/// Sign in with a username and password not already shown in the grid (e.g.
/// when the server hides its user list, or to add another account).
class _AddProfileDialog extends ConsumerStatefulWidget {
  const _AddProfileDialog();

  @override
  ConsumerState<_AddProfileDialog> createState() => _AddProfileDialogState();
}

class _AddProfileDialogState extends ConsumerState<_AddProfileDialog> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;

  /// Whether the dialog is showing the Quick Connect code panel.
  bool _qc = false;

  @override
  void dispose() {
    if (_qc) ref.read(authControllerProvider.notifier).cancelQuickConnect();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_username.text.trim().isEmpty) return;
    setState(() => _busy = true);
    await ref
        .read(authControllerProvider.notifier)
        .authenticate(
          username: _username.text.trim(),
          password: _password.text,
        );
    if (!mounted) return;
    setState(() => _busy = false);
    if (ref.read(authControllerProvider).status == AuthStatus.authenticated) {
      Navigator.of(context).pop();
    }
  }

  void _startQuickConnect() {
    ref.read(authControllerProvider.notifier).startQuickConnect();
    setState(() => _qc = true);
  }

  void _cancelQuickConnect() {
    ref.read(authControllerProvider.notifier).cancelQuickConnect();
    setState(() => _qc = false);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(authControllerProvider);

    // Approved on another client — dismiss the whole dialog.
    if (_qc && state.status == AuthStatus.authenticated) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (Navigator.of(context).canPop()) Navigator.of(context).pop();
      });
    }

    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      // Anchor high: the Android TV leanback keyboard floats over the bottom
      // without resizing, so a centred dialog's fields would be covered.
      alignment: const Alignment(0, -0.5),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: GlassPanel(
          strong: true,
          padding: const EdgeInsets.all(28),
          child: _qc ? _quickConnectPanel(state) : _formPanel(state.error),
        ),
      ),
    );
  }

  Widget _formPanel(String? error) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Add a profile',
          style: TextStyle(
            color: Colors.white,
            fontSize: 24,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 20),
        TvTextField(
          controller: _username,
          autofocus: true,
          decoration: _glassInput('Username'),
        ),
        const SizedBox(height: 14),
        TvTextField(
          controller: _password,
          obscureText: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _submit(),
          decoration: _glassInput('Password'),
        ),
        if (error != null) ...[
          const SizedBox(height: 14),
          Text(
            error,
            style: const TextStyle(color: Color(0xFFFF6B7A), fontSize: 17),
          ),
        ],
        const SizedBox(height: 22),
        AuroraButton(
          label: 'Sign in',
          expand: true,
          busy: _busy,
          focusable: true,
          onPressed: _submit,
        ),
        const SizedBox(height: 12),
        GhostButton(
          label: 'Quick Connect',
          icon: Icons.qr_code_rounded,
          expand: true,
          focusable: true,
          onPressed: _startQuickConnect,
        ),
      ],
    );
  }

  Widget _quickConnectPanel(AuthState state) =>
      _QuickConnectPanel(state: state, onBack: _cancelQuickConnect);
}

/// The Quick Connect code panel, shared by both sign-in dialogs. Pulled out
/// because tapping a profile that already exists on the server used to offer
/// only a password box — Quick Connect lived solely in the "add account" form,
/// which is the one place you don't need it if the server already listed you.
class _QuickConnectPanel extends StatelessWidget {
  const _QuickConnectPanel({required this.state, required this.onBack});

  final AuthState state;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final code = state.quickConnectCode;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Quick Connect',
          style: TextStyle(
            color: Colors.white,
            fontSize: 24,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          'Enter this code in Quick Connect on a device where you are '
          'already signed in.',
          style: TextStyle(color: VixeoColors.textSecondary, fontSize: 18),
        ),
        const SizedBox(height: 24),
        Center(
          child: code == null
              ? const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: CircularProgressIndicator(
                    color: Colors.white,
                    strokeWidth: 2.5,
                  ),
                )
              : GradientText(
                  code,
                  style: const TextStyle(
                    fontSize: 56,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 8,
                  ),
                ),
        ),
        if (state.error != null) ...[
          const SizedBox(height: 16),
          Text(
            state.error!,
            style: const TextStyle(color: Color(0xFFFF6B7A), fontSize: 17),
          ),
        ],
        const SizedBox(height: 24),
        Align(
          alignment: Alignment.centerRight,
          child: GhostButton(
            label: 'Back',
            icon: Icons.arrow_back_rounded,
            focusable: true,
            autofocus: true,
            onPressed: onBack,
          ),
        ),
      ],
    );
  }
}
