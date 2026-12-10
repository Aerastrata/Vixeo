import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../core/util/back_gate.dart';
import '../../core/motion.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/aurora_backdrop.dart';
import '../../core/widgets/glass.dart';
import 'avatars.dart';
import 'funemoji.dart';

/// Offline DiceBear "fun-emoji" character creator. Every part fragment ships
/// with the app (see [FunEmojiParts]), so the face is assembled entirely
/// on-device. Choosing "Save" stores the composed avatar as a `custom:`
/// descriptor for the given profile.
///
/// TV-first: up/down move between rows, left/right cycle the selected part,
/// Enter activates (shuffle / save), Esc/Back closes.
class CharacterCreatorScreen extends ConsumerStatefulWidget {
  const CharacterCreatorScreen({
    super.key,
    required this.serverUrl,
    required this.userId,
    this.initial,
  });

  final String serverUrl;
  final String userId;

  /// The spec to open with; when null the creator starts from the first of
  /// each part.
  final FunEmojiSpec? initial;

  static Route<void> route({
    required String serverUrl,
    required String userId,
    FunEmojiSpec? initial,
  }) {
    return MaterialPageRoute(
      builder: (_) => CharacterCreatorScreen(
        serverUrl: serverUrl,
        userId: userId,
        initial: initial,
      ),
    );
  }

  @override
  ConsumerState<CharacterCreatorScreen> createState() =>
      _CharacterCreatorScreenState();
}

class _CharacterCreatorScreenState
    extends ConsumerState<CharacterCreatorScreen> {
  final FocusNode _focus = FocusNode(debugLabel: 'CharacterCreator');
  final Random _rng = Random();

  static const int _rowEyes = 0;
  static const int _rowMouth = 1;
  static const int _rowBackground = 2;
  static const int _rowShuffle = 3;
  static const int _rowSave = 4;
  static const int _rowCount = 5;

  int _selected = 0;
  FunEmojiParts? _parts;
  late String _eyes;
  late String _mouth;
  late String _bg;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final parts = await FunEmojiParts.load();
    if (!mounted) return;
    setState(() {
      _parts = parts;
      _eyes = widget.initial?.eyes ?? parts.eyesOrder.first;
      _mouth = widget.initial?.mouth ?? parts.mouthOrder.first;
      _bg = widget.initial?.background ?? parts.backgrounds.first;
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  FunEmojiSpec get _spec =>
      FunEmojiSpec(eyes: _eyes, mouth: _mouth, background: _bg);

  /// Cycles a value within [options] by [delta], wrapping around.
  String _cycle(List<String> options, String current, int delta) {
    final i = options.indexOf(current);
    var n = (i < 0 ? 0 : i + delta) % options.length;
    if (n < 0) n += options.length;
    return options[n];
  }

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

  void _adjust(int delta) {
    final parts = _parts;
    if (parts == null) return;
    switch (_selected) {
      case _rowEyes:
        setState(() => _eyes = _cycle(parts.eyesOrder, _eyes, delta));
      case _rowMouth:
        setState(() => _mouth = _cycle(parts.mouthOrder, _mouth, delta));
      case _rowBackground:
        setState(() => _bg = _cycle(parts.backgrounds, _bg, delta));
      default:
        break;
    }
  }

  void _activate() {
    switch (_selected) {
      case _rowEyes:
      case _rowMouth:
      case _rowBackground:
        _adjust(1);
      case _rowShuffle:
        _shuffle();
      case _rowSave:
        _save();
      default:
        break;
    }
  }

  void _shuffle() {
    final parts = _parts;
    if (parts == null) return;
    setState(() {
      _eyes = parts.eyesOrder[_rng.nextInt(parts.eyesOrder.length)];
      _mouth = parts.mouthOrder[_rng.nextInt(parts.mouthOrder.length)];
      _bg = parts.backgrounds[_rng.nextInt(parts.backgrounds.length)];
    });
  }

  Future<void> _save() async {
    await ref
        .read(avatarStoreProvider.notifier)
        .setAvatar(widget.serverUrl, widget.userId, _spec.encode());
    if (mounted) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final parts = _parts;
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
              child: parts == null
                  ? const Center(child: CircularProgressIndicator())
                  : _body(parts),
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(FunEmojiParts parts) {
    final svg = parts.build(eyes: _eyes, mouth: _mouth, background: _bg);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 40),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 176,
                height: 176,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(30),
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black45,
                      blurRadius: 30,
                      offset: Offset(0, 12),
                    ),
                  ],
                ),
                // The scale pop wraps the rounded clip (not the SVG inside it),
                // so the corners scale as one unit. Animating the SVG within the
                // clip instead let its square edges pull away from the rounded
                // frame mid-pop, flashing a sharp square before it filled back in.
                child:
                    ClipRRect(
                          borderRadius: BorderRadius.circular(30),
                          child: SvgPicture.string(
                            svg,
                            fit: BoxFit.cover,
                            width: 176,
                            height: 176,
                            // Fill with the chosen background while the new SVG
                            // rasterizes, so a part change doesn't flash the empty
                            // placeholder (jarring now that backgrounds are saturated).
                            placeholderBuilder: (_) => ColoredBox(
                              color: Color(int.parse('FF$_bg', radix: 16)),
                            ),
                          ),
                        )
                        .animate(key: ValueKey('$_eyes|$_mouth|$_bg'))
                        .scaleXY(
                          begin: 0.9,
                          end: 1,
                          duration: 300.ms,
                          curve: VixeoMotion.pop,
                        ),
              ),
              const SizedBox(height: 20),
              const Text(
                'Create your character',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 30,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 28),
              GlassPanel(
                padding: const EdgeInsets.all(12),
                child: Column(
                  children: [
                    _row(
                      icon: Icons.remove_red_eye_outlined,
                      label: 'Eyes',
                      value: _labelFor(parts.eyesOrder, _eyes),
                      row: _rowEyes,
                    ),
                    _row(
                      icon: Icons.sentiment_satisfied_alt_outlined,
                      label: 'Mouth',
                      value: _labelFor(parts.mouthOrder, _mouth),
                      row: _rowMouth,
                    ),
                    _row(
                      icon: Icons.palette_outlined,
                      label: 'Background',
                      value: _labelFor(parts.backgrounds, _bg),
                      row: _rowBackground,
                      swatch: _bg,
                    ),
                    _ActionRow(
                      icon: Icons.casino_outlined,
                      label: 'Shuffle',
                      selected: _selected == _rowShuffle,
                      onTap: () {
                        setState(() => _selected = _rowShuffle);
                        _shuffle();
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 28),
              AuroraButton(
                label: 'Save',
                icon: Icons.check_rounded,
                focused: _selected == _rowSave,
                onPressed: _save,
              ),
            ],
          ).vixeoEnter(),
        ),
      ),
    );
  }

  /// Human label: the variant name plus its position within the set.
  String _labelFor(List<String> options, String current) {
    final i = options.indexOf(current);
    return '${i + 1} of ${options.length}';
  }

  Widget _row({
    required IconData icon,
    required String label,
    required String value,
    required int row,
    String? swatch,
  }) {
    return _StepperRow(
      icon: icon,
      label: label,
      value: value,
      swatch: swatch,
      selected: _selected == row,
      onSelect: () => setState(() => _selected = row),
      onLeft: () {
        setState(() => _selected = row);
        _adjust(-1);
      },
      onRight: () {
        setState(() => _selected = row);
        _adjust(1);
      },
    );
  }
}

class _StepperRow extends StatelessWidget {
  const _StepperRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.selected,
    required this.onSelect,
    required this.onLeft,
    required this.onRight,
    this.swatch,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool selected;
  final VoidCallback onSelect;
  final VoidCallback onLeft;
  final VoidCallback onRight;
  final String? swatch;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onSelect,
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
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _arrow(Icons.chevron_left_rounded, onLeft),
                  if (swatch != null) ...[
                    Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: Color(int.parse('FF$swatch', radix: 16)),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: Colors.white24),
                      ),
                    ),
                    const SizedBox(width: 10),
                  ],
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      minWidth: swatch != null ? 60 : 90,
                    ),
                    child: Text(
                      value,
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
              ),
            ],
          ),
        ),
      ),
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

class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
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
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 19,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
