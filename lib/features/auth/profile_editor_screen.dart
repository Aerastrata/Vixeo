import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/util/back_gate.dart';
import '../../core/motion.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/aurora_backdrop.dart';
import '../../core/widgets/glass.dart';
import 'avatars.dart';
import 'name_dialog.dart';
import 'pin_dialog.dart';
import 'profile_settings.dart';

/// Editor for a single profile's Vixeo-owned preferences: avatar, maximum
/// viewable rating, position in the grid, and an optional PIN lock. Reached by
/// entering edit mode on the "who's watching" screen and picking a profile.
/// TV-first: up/down move between rows, left/right adjust the selected row's
/// value, Enter activates, Esc/Back closes.
class ProfileEditorScreen extends ConsumerStatefulWidget {
  const ProfileEditorScreen({
    super.key,
    required this.serverUrl,
    required this.userId,
    required this.username,
    required this.orderedIds,
  });

  final String serverUrl;
  final String userId;
  final String username;

  /// The current on-screen order of every profile's user id (for repositioning).
  final List<String> orderedIds;

  static Route<void> route({
    required String serverUrl,
    required String userId,
    required String username,
    required List<String> orderedIds,
  }) {
    return MaterialPageRoute(
      builder: (_) => ProfileEditorScreen(
        serverUrl: serverUrl,
        userId: userId,
        username: username,
        orderedIds: orderedIds,
      ),
    );
  }

  @override
  ConsumerState<ProfileEditorScreen> createState() =>
      _ProfileEditorScreenState();
}

class _ProfileEditorScreenState extends ConsumerState<ProfileEditorScreen> {
  final FocusNode _focus = FocusNode(debugLabel: 'ProfileEditor');

  static const int _rowPicture = 0;
  static const int _rowName = 1;
  static const int _rowRating = 2;
  static const int _rowPosition = 3;
  static const int _rowPin = 4;
  static const int _rowDone = 5;
  static const int _rowCount = 6;

  int _selected = 0;

  ProfileSettingsStore get _store => ref.read(profileSettingsProvider.notifier);

  List<String> get _orderedNow => sortByOrder(
    ref.read(profileSettingsProvider),
    widget.serverUrl,
    widget.orderedIds,
    (id) => id,
  );

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.backspace ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.browserBack) {
      // No gate here: maybePop routes into this page's PopScope, which is
      // where the press is claimed. Claiming twice would starve it.
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      setState(() => _selected = (_selected + 1).clamp(0, _rowCount - 1));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      setState(() => _selected = (_selected - 1).clamp(0, _rowCount - 1));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _adjust(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _adjust(-1);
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

  /// Left/right on a value row.
  void _adjust(int delta) {
    switch (_selected) {
      case _rowRating:
        _cycleRating(delta);
      case _rowPosition:
        _store.move(widget.serverUrl, _orderedNow, widget.userId, delta);
      default:
        break;
    }
  }

  void _activate() {
    switch (_selected) {
      case _rowPicture:
        _changePicture();
      case _rowName:
        _changeName();
      case _rowRating:
        _cycleRating(1);
      case _rowPin:
        _togglePin();
      case _rowDone:
        Navigator.of(context).maybePop();
      default:
        break;
    }
  }

  Future<void> _changeName() async {
    final current = _store.settingsFor(widget.serverUrl, widget.userId);
    final entered = await showNameDialog(
      context,
      title: 'Display name',
      subtitle: 'Shown in Vixeo only — your Jellyfin account is unchanged.',
      initial: current.displayName ?? widget.username,
    );
    if (entered == null) return;
    await _store.setDisplayName(widget.serverUrl, widget.userId, entered);
  }

  void _changePicture() {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black54,
      builder: (_) =>
          AvatarPickerSheet(serverUrl: widget.serverUrl, userId: widget.userId),
    );
  }

  void _cycleRating(int delta) {
    final current = _store.settingsFor(widget.serverUrl, widget.userId);
    final idx = current.maxRating == null
        ? 0
        : kMaxRatingOptions
              .indexOf(current.maxRating!)
              .clamp(0, kMaxRatingOptions.length - 1);
    final next = (idx + delta).clamp(0, kMaxRatingOptions.length - 1);
    _store.setMaxRating(
      widget.serverUrl,
      widget.userId,
      kMaxRatingOptions[next],
    );
  }

  Future<void> _togglePin() async {
    final current = _store.settingsFor(widget.serverUrl, widget.userId);
    if (current.hasPin) {
      await _store.setPin(widget.serverUrl, widget.userId, null);
      return;
    }
    final name = displayNameFor(
      ref.read(profileSettingsProvider),
      widget.serverUrl,
      widget.userId,
      widget.username,
    );
    final pin = await showPinDialog(
      context,
      title: 'Set a PIN',
      subtitle: 'Required to enter $name.',
    );
    if (pin != null && pin.length == 4) {
      await _store.setPin(widget.serverUrl, widget.userId, pin);
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settingsMap = ref.watch(profileSettingsProvider);
    final settings = settingsMap[_settingsKey] ?? const ProfileSettings();
    final ordered = sortByOrder(
      settingsMap,
      widget.serverUrl,
      widget.orderedIds,
      (id) => id,
    );
    final position = ordered.indexOf(widget.userId) + 1;

    // Back arrives twice on this box — as a key event and as the platform's
    // own pop — so it's claimed in one place here; see [BackGate].
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && BackGate.claim()) Navigator.of(context).pop();
      },
      child: Scaffold(
        body: AuroraBackdrop(
          child: SafeArea(
            child: Focus(
              focusNode: _focus,
              autofocus: true,
              onKeyEvent: _handleKey,
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(vertical: 40),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _Avatar(
                          serverUrl: widget.serverUrl,
                          userId: widget.userId,
                          highlight: _selected == _rowPicture,
                          onTap: _changePicture,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          displayNameFor(
                            settingsMap,
                            widget.serverUrl,
                            widget.userId,
                            widget.username,
                          ),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 30,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 32),
                        GlassPanel(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            children: [
                              _EditorRow(
                                icon: Icons.image_outlined,
                                label: 'Profile picture',
                                trailing: const Text(
                                  'Change',
                                  style: TextStyle(
                                    color: VixeoColors.textSecondary,
                                    fontSize: 18,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                selected: _selected == _rowPicture,
                                onTap: () {
                                  setState(() => _selected = _rowPicture);
                                  _changePicture();
                                },
                              ),
                              _EditorRow(
                                icon: Icons.badge_outlined,
                                label: 'Display name',
                                trailing: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 200,
                                  ),
                                  child: Text(
                                    displayNameFor(
                                      settingsMap,
                                      widget.serverUrl,
                                      widget.userId,
                                      widget.username,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.right,
                                    style: const TextStyle(
                                      color: VixeoColors.textSecondary,
                                      fontSize: 18,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                selected: _selected == _rowName,
                                onTap: () {
                                  setState(() => _selected = _rowName);
                                  _changeName();
                                },
                              ),
                              _EditorRow(
                                icon: Icons.shield_outlined,
                                label: 'Maximum rating',
                                trailing: _Stepper(
                                  text: settings.maxRating ?? kNoRatingLimit,
                                  onLeft: () {
                                    setState(() => _selected = _rowRating);
                                    _cycleRating(-1);
                                  },
                                  onRight: () {
                                    setState(() => _selected = _rowRating);
                                    _cycleRating(1);
                                  },
                                ),
                                selected: _selected == _rowRating,
                                onTap: () =>
                                    setState(() => _selected = _rowRating),
                              ),
                              _EditorRow(
                                icon: Icons.swap_horiz_rounded,
                                label: 'Position in selector',
                                trailing: _Stepper(
                                  text: '$position of ${ordered.length}',
                                  onLeft: () {
                                    setState(() => _selected = _rowPosition);
                                    _store.move(
                                      widget.serverUrl,
                                      ordered,
                                      widget.userId,
                                      -1,
                                    );
                                  },
                                  onRight: () {
                                    setState(() => _selected = _rowPosition);
                                    _store.move(
                                      widget.serverUrl,
                                      ordered,
                                      widget.userId,
                                      1,
                                    );
                                  },
                                ),
                                selected: _selected == _rowPosition,
                                onTap: () =>
                                    setState(() => _selected = _rowPosition),
                              ),
                              _EditorRow(
                                icon: Icons.lock_outline_rounded,
                                label: 'PIN lock',
                                trailing: Text(
                                  settings.hasPin ? 'On' : 'Off',
                                  style: TextStyle(
                                    color: settings.hasPin
                                        ? VixeoColors.match
                                        : VixeoColors.textSecondary,
                                    fontSize: 18,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                selected: _selected == _rowPin,
                                onTap: () {
                                  setState(() => _selected = _rowPin);
                                  _togglePin();
                                },
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 28),
                        AuroraButton(
                          label: 'Done',
                          icon: Icons.check_rounded,
                          focused: _selected == _rowDone,
                          onPressed: () => Navigator.of(context).maybePop(),
                        ),
                      ],
                    ).vixeoEnter(),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  String get _settingsKey => '${widget.serverUrl}|${widget.userId}';
}

class _Avatar extends StatelessWidget {
  const _Avatar({
    required this.serverUrl,
    required this.userId,
    required this.highlight,
    required this.onTap,
  });

  final String serverUrl;
  final String userId;
  final bool highlight;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: VixeoMotion.base,
          curve: VixeoMotion.emphasized,
          width: 156,
          height: 156,
          padding: EdgeInsets.all(highlight ? 3 : 0),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28),
            color: highlight ? VixeoColors.ring : null,
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(25),
            child: Stack(
              fit: StackFit.expand,
              children: [
                ProfileAvatar(serverUrl: serverUrl, userId: userId),
                Positioned(
                  right: 0,
                  bottom: 0,
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: const BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.only(
                        topLeft: Radius.circular(12),
                      ),
                    ),
                    child: const Icon(
                      Icons.edit_rounded,
                      color: Colors.white,
                      size: 18,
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
}

class _EditorRow extends StatelessWidget {
  const _EditorRow({
    required this.icon,
    required this.label,
    required this.trailing,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Widget trailing;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: VixeoMotion.base,
          curve: VixeoMotion.emphasized,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            color: selected ? VixeoSpace.glassFillStrong : Colors.transparent,
            border: Border.all(
              color: selected ? Colors.white : Colors.transparent,
              width: selected ? 2 : 1,
            ),
          ),
          child: Row(
            children: [
              Icon(icon, color: Colors.white, size: 22),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 19,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              trailing,
            ],
          ),
        ),
      ),
    );
  }
}

class _Stepper extends StatelessWidget {
  const _Stepper({
    required this.text,
    required this.onLeft,
    required this.onRight,
  });

  final String text;
  final VoidCallback onLeft;
  final VoidCallback onRight;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _arrow(Icons.chevron_left_rounded, onLeft),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 108),
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        _arrow(Icons.chevron_right_rounded, onRight),
      ],
    );
  }

  Widget _arrow(IconData icon, VoidCallback onTap) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Icon(icon, color: VixeoColors.textSecondary, size: 26),
      ),
    );
  }
}
