import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../motion.dart';
import '../theme/app_theme.dart';

/// Vixeo's own on-screen keyboard — a wide, themed panel that replaces the
/// Google/leanback keyboard for D-pad text entry. It's laid out like a desktop
/// keyboard (wide, few rows) rather than the tall square grid the search screen
/// uses, but it borrows that screen's key style and aurora selector.
///
/// It edits the given [controller] live (so `onChanged` fires as you type) and
/// shows the text it's editing in its own preview bar, so — unlike the system
/// keyboard — it can never float over and hide the field.
///
/// Open it with [showVixeoKeyboard]; it takes over the screen (dimmed backdrop)
/// and pops on Done or Back.
Future<void> showVixeoKeyboard(
  BuildContext context, {
  required TextEditingController controller,
  bool obscure = false,
  bool numeric = false,
  String? label,
  ValueChanged<String>? onChanged,
  ValueChanged<String>? onSubmitted,
  int? maxLength,
  List<TextInputFormatter>? formatters,
}) {
  return Navigator.of(context).push(
    PageRouteBuilder<void>(
      opaque: false,
      // Light scrim only — the field and content stay visible above the
      // floating keyboard, like the Google/leanback one.
      barrierColor: Colors.black.withValues(alpha: 0.35),
      barrierDismissible: true,
      transitionDuration: VixeoMotion.base,
      reverseTransitionDuration: VixeoMotion.fast,
      pageBuilder: (_, _, _) => VixeoKeyboard(
        controller: controller,
        obscure: obscure,
        numeric: numeric,
        label: label,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        maxLength: maxLength,
        formatters: formatters,
      ),
      transitionsBuilder: (_, anim, _, child) {
        final curved = CurvedAnimation(
          parent: anim,
          curve: VixeoMotion.emphasized,
        );
        return FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.06),
              end: Offset.zero,
            ).animate(curved),
            child: child,
          ),
        );
      },
    ),
  );
}

// Special-key tokens (distinct from any printable character).
const String _kSpace = 'space';
const String _kBackspace = 'back';
const String _kCaps = 'caps';
const String _kLayer = 'layer';
const String _kDone = 'done';
const String _kLeft = 'left';
const String _kRight = 'right';

/// Superscript number hints on the top letter row (like the Fire TV / Gboard TV
/// keyboard), keyed by letter.
const Map<String, String> _numberHints = {
  'q': '1',
  'w': '2',
  'e': '3',
  'r': '4',
  't': '5',
  'y': '6',
  'u': '7',
  'i': '8',
  'o': '9',
  'p': '0',
};

const List<List<String>> _lettersRows = [
  ['q', 'w', 'e', 'r', 't', 'y', 'u', 'i', 'o', 'p'],
  ['a', 's', 'd', 'f', 'g', 'h', 'j', 'k', 'l'],
  ['z', 'x', 'c', 'v', 'b', 'n', 'm'],
];

const List<List<String>> _symbolRows = [
  ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0'],
  ['@', '#', r'$', '%', '&', '*', '-', '+'],
  ['=', '/', '(', ')', '[', ']', '{', '}'],
  ['<', '>', '_', '~', ':', ';', '!', '?'],
  ['"', "'", '`', '^', '|', r'\', ',', '.'],
];

const List<List<String>> _numericRows = [
  ['1', '2', '3'],
  ['4', '5', '6'],
  ['7', '8', '9'],
  [_kBackspace, '0', _kDone],
];

class VixeoKeyboard extends StatefulWidget {
  const VixeoKeyboard({
    super.key,
    required this.controller,
    this.obscure = false,
    this.numeric = false,
    this.label,
    this.onChanged,
    this.onSubmitted,
    this.maxLength,
    this.formatters,
  });

  final TextEditingController controller;
  final bool obscure;
  final bool numeric;
  final String? label;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final int? maxLength;
  final List<TextInputFormatter>? formatters;

  @override
  State<VixeoKeyboard> createState() => _VixeoKeyboardState();
}

class _VixeoKeyboardState extends State<VixeoKeyboard> {
  final FocusNode _focus = FocusNode(debugLabel: 'VixeoKeyboard');
  bool _caps = false;
  bool _symbols = false;
  int _row = 1;
  int _col = 0;

  /// The keyboard rows for the current mode (numeric, letters or symbols) plus
  /// the shared utility row at the bottom (absent in numeric mode, which has
  /// its own compact layout).
  List<List<String>> get _rows {
    if (widget.numeric) return _numericRows;
    return [
      ...(_symbols ? _symbolRows : _lettersRows),
      const [_kCaps, _kLayer, _kLeft, _kRight, _kSpace, _kBackspace, _kDone],
    ];
  }

  @override
  void initState() {
    super.initState();
    _row = 0;
    // Start the caret at the end of any existing text.
    widget.controller.selection = TextSelection.collapsed(
      offset: widget.controller.text.length,
    );
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _insert(String s) {
    final v = widget.controller.value;
    final sel = v.selection.isValid
        ? v.selection
        : TextSelection.collapsed(offset: v.text.length);
    final text = v.text.replaceRange(sel.start, sel.end, s);
    _apply(
      TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: sel.start + s.length),
      ),
    );
  }

  void _backspace() {
    final v = widget.controller.value;
    final sel = v.selection.isValid
        ? v.selection
        : TextSelection.collapsed(offset: v.text.length);
    var start = sel.start;
    if (start == sel.end) {
      if (start == 0) return;
      start -= v.text.substring(0, start).characters.last.length;
    }
    final text = v.text.replaceRange(start, sel.end, '');
    _apply(
      TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: start),
      ),
    );
  }

  void _moveCaret(int dir) {
    final v = widget.controller.value;
    final base = v.selection.isValid ? v.selection.baseOffset : v.text.length;
    final off = (base + dir).clamp(0, v.text.length);
    widget.controller.value = v.copyWith(
      selection: TextSelection.collapsed(offset: off),
    );
    setState(() {});
  }

  void _apply(TextEditingValue value) {
    if (widget.maxLength != null && value.text.length > widget.maxLength!) {
      final t = value.text.substring(0, widget.maxLength!);
      value = TextEditingValue(
        text: t,
        selection: TextSelection.collapsed(
          offset: value.selection.baseOffset.clamp(0, t.length),
        ),
      );
    }
    final old = widget.controller.value;
    for (final f in widget.formatters ?? const <TextInputFormatter>[]) {
      value = f.formatEditUpdate(old, value);
    }
    widget.controller.value = value;
    widget.onChanged?.call(value.text);
  }

  void _activate(String token) {
    switch (token) {
      case _kSpace:
        _insert(' ');
      case _kBackspace:
        _backspace();
      case _kLeft:
        _moveCaret(-1);
      case _kRight:
        _moveCaret(1);
      case _kCaps:
        setState(() => _caps = !_caps);
      case _kLayer:
        setState(() {
          _symbols = !_symbols;
          _row = _row.clamp(0, _rows.length - 1);
          _col = _col.clamp(0, _rows[_row].length - 1);
        });
      case _kDone:
        _done();
      default:
        _insert(_caps ? token.toUpperCase() : token);
    }
  }

  void _done() {
    widget.onSubmitted?.call(widget.controller.text);
    Navigator.of(context).maybePop();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final rows = _rows;

    // Hardware typing from a paired keyboard feeds straight through.
    final ch = event.character;
    if (ch != null &&
        ch.length == 1 &&
        ch.codeUnitAt(0) >= 0x20 &&
        key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter) {
      _insert(ch);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.backspace) {
      _backspace();
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowRight) {
      setState(() => _col = (_col + 1).clamp(0, rows[_row].length - 1));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      setState(() => _col = (_col - 1).clamp(0, rows[_row].length - 1));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      setState(() {
        _row = (_row + 1).clamp(0, rows.length - 1);
        _col = _col.clamp(0, rows[_row].length - 1);
      });
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      setState(() {
        _row = (_row - 1).clamp(0, rows.length - 1);
        _col = _col.clamp(0, rows[_row].length - 1);
      });
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.gameButtonA) {
      _activate(rows[_row][_col]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // Compact metrics — sized to the Fire TV / Gboard TV keyboard, not a
  // full-screen panel.
  static const double _gap = 7;
  static const double _pad = 12;

  @override
  Widget build(BuildContext context) {
    final screenW = MediaQuery.sizeOf(context).width;
    // A small floating panel (~a third of the width), bottom-anchored.
    final panelW = (screenW * 0.34).clamp(460.0, 660.0);
    final inner = panelW - _pad * 2;
    // Letters: 10 keys + 9 gaps must fit the inner width exactly (minus a hair
    // so rounding never overflows the row). Numeric: a compact 3-col pad.
    final keySize = widget.numeric
        ? (inner * 0.26).clamp(60.0, 96.0)
        : (inner - 9 * _gap - 3) / 10;

    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        // Floats at the bottom over the (still-visible) content — the field
        // itself shows the live text, so no preview bar is needed.
        body: SafeArea(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 24),
              child: SizedBox(width: panelW, child: _grid(keySize)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _grid(double keySize) {
    final rows = _rows;
    return Container(
      padding: const EdgeInsets.all(_pad),
      decoration: BoxDecoration(
        // Opaque panel so the screen behind never bleeds through the keys.
        color: VixeoColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: VixeoSpace.glassBorder),
        boxShadow: const [
          BoxShadow(
            color: Color(0x66000000),
            blurRadius: 32,
            offset: Offset(0, 16),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var r = 0; r < rows.length; r++) ...[
            if (r > 0) const SizedBox(height: _gap),
            _buildRow(r, keySize, _gap),
          ],
        ],
      ),
    );
  }

  Widget _buildRow(int r, double keySize, double gap) {
    final row = _rows[r];
    final isUtility = !widget.numeric && r == _rows.length - 1;

    if (isUtility) {
      // caps | layer | space (wide) | backspace | done
      return Row(
        children: [
          for (var c = 0; c < row.length; c++) ...[
            if (c > 0) SizedBox(width: gap),
            _cellFor(r, c, keySize, expand: row[c] == _kSpace),
          ],
        ],
      );
    }

    // Letter/number rows: fixed-size keys, centered (staggered like a real
    // keyboard where shorter rows sit inset).
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var c = 0; c < row.length; c++) ...[
          if (c > 0) SizedBox(width: gap),
          _cellFor(r, c, keySize),
        ],
      ],
    );
  }

  Widget _cellFor(int r, int c, double keySize, {bool expand = false}) {
    final token = _rows[r][c];
    final focused = r == _row && c == _col;
    // Superscript number hint on the top letter row (letters mode only).
    final hint = (!widget.numeric && !_symbols) ? _numberHints[token] : null;
    final cell = _KeyCap(
      focused: focused,
      height: keySize,
      width: _specialWidth(token, keySize),
      label: _label(token),
      icon: _icon(token),
      hint: hint,
      onTap: () {
        setState(() {
          _row = r;
          _col = c;
        });
        _activate(token);
      },
    );
    return expand ? Expanded(child: cell) : cell;
  }

  double? _specialWidth(String token, double keySize) {
    if (token == _kSpace) return null; // Expanded
    if (token == _kDone) return keySize * 1.8;
    if (token == _kCaps || token == _kLayer || token == _kBackspace) {
      return keySize * 1.4;
    }
    return keySize;
  }

  String? _label(String token) {
    switch (token) {
      case _kSpace:
        return null;
      case _kBackspace:
      case _kDone:
        return token == _kDone ? 'Done' : null;
      case _kCaps:
        return null;
      case _kLayer:
        return _symbols ? 'ABC' : '?123';
      default:
        return _caps ? token.toUpperCase() : token;
    }
  }

  IconData? _icon(String token) {
    switch (token) {
      case _kSpace:
        return Icons.space_bar_rounded;
      case _kBackspace:
        return Icons.backspace_rounded;
      case _kCaps:
        return _caps
            ? Icons.keyboard_capslock_rounded
            : Icons.arrow_upward_rounded;
      case _kDone:
        return Icons.check_rounded;
      case _kLeft:
        return Icons.chevron_left_rounded;
      case _kRight:
        return Icons.chevron_right_rounded;
      default:
        return null;
    }
  }
}

/// A single themed key: the search screen's look — glass by default, aurora
/// gradient + a tight glow when the selector lands on it (quick 70ms snap so
/// fast D-pad runs don't leave a glowing trail).
class _KeyCap extends StatelessWidget {
  const _KeyCap({
    required this.focused,
    required this.height,
    required this.onTap,
    this.width,
    this.label,
    this.icon,
    this.hint,
  });

  final bool focused;
  final double height;
  final double? width;
  final String? label;
  final IconData? icon;

  /// Small superscript hint in the top-right corner (e.g. the number a letter
  /// maps to), like the Fire TV keyboard.
  final String? hint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = focused ? VixeoColors.onFocus : VixeoColors.textPrimary;
    final glyph = icon != null
        ? Icon(
            icon,
            color: focused ? VixeoColors.onFocus : VixeoColors.textSecondary,
            size: height * 0.42,
          )
        : Text(
            label ?? '',
            style: TextStyle(
              color: fg,
              fontSize: height * 0.4,
              fontWeight: FontWeight.w600,
            ),
          );

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 70),
          curve: VixeoMotion.standard,
          width: width,
          height: height,
          decoration: BoxDecoration(
            color: focused ? VixeoColors.focusFill : null,
            gradient: focused
                ? null
                // Subtle top-lit gloss like the reference's soft keys.
                : const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xFF2A2A2A), Color(0xFF1C1C1C)],
                  ),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: VixeoSpace.buttonEdge),
            boxShadow: focused ? VixeoFocus.ringShadow : null,
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              glyph,
              if (hint != null)
                Positioned(
                  top: 4,
                  right: 6,
                  child: Text(
                    hint!,
                    style: TextStyle(
                      color:
                          (focused
                                  ? VixeoColors.onFocus
                                  : VixeoColors.textMuted)
                              .withValues(alpha: 0.65),
                      fontSize: height * 0.24,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
