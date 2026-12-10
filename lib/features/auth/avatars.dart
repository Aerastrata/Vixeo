import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/motion.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass.dart';
import 'character_creator_screen.dart';
import 'funemoji.dart';

/// Vixeo ships its own avatar set so profile pictures are handled locally
/// rather than fetched from Jellyfin. The art lives under assets/avatars/ and
/// each profile's choice is persisted on-device, keyed by server + user id.
const String _avatarDir = 'assets/avatars';

/// Shown for any profile that hasn't picked an avatar yet.
const String kDefaultAvatar = 'fun-emoji-1783252997753.svg';

/// Every avatar bundled with the app (the default is listed first).
const List<String> kAvatars = [
  kDefaultAvatar,
  'fun-emoji-1783253050655.svg',
  'fun-emoji-1783253095502.svg',
  'fun-emoji-1783253133820.svg',
  'fun-emoji-1783253172085.svg',
  'fun-emoji-1783253206290.svg',
  'fun-emoji-1783253256121.svg',
  'fun-emoji-1783253340567.svg',
  'fun-emoji-1783253406002.svg',
  'fun-emoji-1783253506171.svg',
  'fun-emoji-1783253739776.svg',
];

String avatarAsset(String file) => '$_avatarDir/$file';

String _avatarKey(String serverUrl, String userId) => '$serverUrl|$userId';

/// Persisted map of "serverUrl|userId" → chosen avatar filename.
class AvatarStore extends Notifier<Map<String, String>> {
  static const _prefsKey = 'profile_avatars';

  @override
  Map<String, String> build() {
    _load();
    return const {};
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    if (raw == null || raw.isEmpty) return;
    final decoded = (jsonDecode(raw) as Map<String, dynamic>).map(
      (k, v) => MapEntry(k, v as String),
    );
    state = decoded;
  }

  Future<void> setAvatar(String serverUrl, String userId, String file) async {
    state = {...state, _avatarKey(serverUrl, userId): file};
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode(state));
  }
}

final avatarStoreProvider = NotifierProvider<AvatarStore, Map<String, String>>(
  AvatarStore.new,
);

/// The avatar filename for a profile, falling back to the default when the
/// profile hasn't chosen one (or its identity isn't known yet).
String avatarFor(Map<String, String> store, String? serverUrl, String? userId) {
  if (serverUrl == null || userId == null) return kDefaultAvatar;
  return store[_avatarKey(serverUrl, userId)] ?? kDefaultAvatar;
}

/// Renders a profile's locally-stored avatar, reacting to changes as the user
/// picks a new one.
class ProfileAvatar extends ConsumerWidget {
  const ProfileAvatar({
    super.key,
    required this.serverUrl,
    required this.userId,
  });

  final String? serverUrl;
  final String? userId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final store = ref.watch(avatarStoreProvider);
    return AvatarImage(value: avatarFor(store, serverUrl, userId));
  }
}

/// Renders any stored avatar value: a bundled asset filename via
/// [SvgPicture.asset], or a composed `custom:` descriptor assembled on-device
/// and drawn via [SvgPicture.string].
class AvatarImage extends StatelessWidget {
  const AvatarImage({super.key, required this.value});

  final String value;

  @override
  Widget build(BuildContext context) {
    if (!isCustomAvatar(value)) {
      return SvgPicture.asset(avatarAsset(value), fit: BoxFit.cover);
    }
    final spec = FunEmojiSpec.tryParse(value);
    if (spec == null) {
      return SvgPicture.asset(avatarAsset(kDefaultAvatar), fit: BoxFit.cover);
    }
    return FutureBuilder<FunEmojiParts>(
      future: FunEmojiParts.load(),
      builder: (context, snap) {
        final parts = snap.data;
        if (parts == null) return const SizedBox.shrink();
        return SvgPicture.string(
          parts.build(
            eyes: spec.eyes,
            mouth: spec.mouth,
            background: spec.background,
          ),
          fit: BoxFit.cover,
          placeholderBuilder: (_) => ColoredBox(
            color: Color(int.parse('FF${spec.background}', radix: 16)),
          ),
        );
      },
    );
  }
}

/// A glass sheet of every bundled avatar; tapping one persists it for the given
/// profile and closes.
class AvatarPickerSheet extends ConsumerWidget {
  const AvatarPickerSheet({
    super.key,
    required this.serverUrl,
    required this.userId,
  });

  final String serverUrl;
  final String userId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final store = ref.watch(avatarStoreProvider);
    final current = avatarFor(store, serverUrl, userId);
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: GlassPanel(
          strong: true,
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Choose an avatar',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 16,
                runSpacing: 16,
                children: [
                  _CreateChoice(
                    selected: isCustomAvatar(current),
                    autofocus: true,
                    onTap: () {
                      Navigator.of(context).pop();
                      Navigator.of(context).push(
                        CharacterCreatorScreen.route(
                          serverUrl: serverUrl,
                          userId: userId,
                          initial: FunEmojiSpec.tryParse(current),
                        ),
                      );
                    },
                  ).vixeoEnter(),
                  for (var i = 0; i < kAvatars.length; i++)
                    _AvatarChoice(
                      file: kAvatars[i],
                      selected: kAvatars[i] == current,
                      onTap: () {
                        ref
                            .read(avatarStoreProvider.notifier)
                            .setAvatar(serverUrl, userId, kAvatars[i]);
                        Navigator.of(context).pop();
                      },
                    ).vixeoEnter(index: i + 1),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AvatarChoice extends StatefulWidget {
  const _AvatarChoice({
    required this.file,
    required this.selected,
    required this.onTap,
  });

  final String file;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_AvatarChoice> createState() => _AvatarChoiceState();
}

class _AvatarChoiceState extends State<_AvatarChoice> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final hot = _hover || widget.selected;
    return FocusableActionDetector(
      onShowFocusHighlight: (v) => setState(() => _hover = v),
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap();
            return null;
          },
        ),
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          onTapDown: (_) => setState(() => _down = true),
          onTapUp: (_) => setState(() => _down = false),
          onTapCancel: () => setState(() => _down = false),
          child: AnimatedScale(
            scale: _down ? VixeoMotion.pressScale : (hot ? 1.08 : 1.0),
            duration: VixeoMotion.base,
            curve: _down ? Curves.easeOut : VixeoMotion.pop,
            child: AnimatedContainer(
              duration: VixeoMotion.base,
              curve: VixeoMotion.emphasized,
              width: 76,
              height: 76,
              padding: EdgeInsets.all(hot ? 3 : 0),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                color: hot ? VixeoColors.ring : null,
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: AvatarImage(value: widget.file),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The "make your own" tile in the picker; opens the character creator.
class _CreateChoice extends StatefulWidget {
  const _CreateChoice({
    required this.selected,
    required this.onTap,
    this.autofocus = false,
  });

  final bool selected;
  final VoidCallback onTap;
  final bool autofocus;

  @override
  State<_CreateChoice> createState() => _CreateChoiceState();
}

class _CreateChoiceState extends State<_CreateChoice> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final hot = _hover || widget.selected;
    return FocusableActionDetector(
      onShowFocusHighlight: (v) => setState(() => _hover = v),
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap();
            return null;
          },
        ),
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          onTapDown: (_) => setState(() => _down = true),
          onTapUp: (_) => setState(() => _down = false),
          onTapCancel: () => setState(() => _down = false),
          child: AnimatedScale(
            scale: _down ? VixeoMotion.pressScale : (hot ? 1.08 : 1.0),
            duration: VixeoMotion.base,
            curve: _down ? Curves.easeOut : VixeoMotion.pop,
            child: AnimatedContainer(
              duration: VixeoMotion.base,
              curve: VixeoMotion.emphasized,
              width: 76,
              height: 76,
              padding: EdgeInsets.all(hot ? 3 : 0),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                color: hot ? VixeoColors.ring : null,
              ),
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  color: VixeoSpace.glassFill,
                  border: Border.all(color: VixeoSpace.glassBorder),
                ),
                child: const Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.auto_awesome, color: Colors.white, size: 26),
                    SizedBox(height: 4),
                    Text(
                      'Create',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
