import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/motion.dart';
import '../../core/theme/app_theme.dart';

/// One `Label / value` block in the panel's lower half.
class InfoSection {
  const InfoSection(this.label, this.value);
  final String label;
  final String value;
}

/// The "More" drawer: everything the hero deliberately can't fit — the full
/// synopsis and the long-form metadata — in a right-hand column over a dimmed
/// page.
///
/// Modelled on HBO Max's, which is already the reference for this page's hero.
/// Measured off the Google TV Streamer at 1920x1080: its panel is an opaque,
/// hard-edged column filling the right ~40% of the frame (771px), content
/// inset ~80px, with the page behind multiplied to 0.6 — a flat 40% black
/// scrim. Those proportions are kept; the skin is Vixeo's (surface fill, glass
/// rows, aurora marker for the focused section) rather than HBO's
/// white-on-black inversion, so focus here reads the same as focus everywhere
/// else in the app.
///
/// It carries no buttons. Every action this title has is on the page behind —
/// a press away, and already the first thing the d-pad lands on there — so
/// restating them here only pushed the synopsis, the one thing the drawer
/// exists to show, down the column. The panel is something to read.
///
/// The panel owns its own focus node and key handling. Anything it doesn't
/// consume — Back, notably — bubbles to the detail page's handler, which is
/// what closes it.
/// The two shadows a bare panel's copy wears — the same recipe the hero uses:
/// a tight near-opaque core that gives a glyph an edge, and a wide soft one
/// that darkens the patch of picture behind the line.
const List<Shadow> _kPanelShadow = [
  Shadow(color: Color(0xF205060B), blurRadius: 5),
  Shadow(color: Color(0xCC05060B), blurRadius: 22, offset: Offset(0, 3)),
];

class InfoPanel extends StatefulWidget {
  const InfoPanel({
    super.key,
    required this.title,
    required this.sections,
    this.kicker,
    this.overview,
    this.bare = false,
  });

  /// Drop the fill and the border and sit straight on the artwork.
  ///
  /// The opaque column is right when the panel covers the page — it has to
  /// hide what is under it. In the poster layout it doesn't cover anything:
  /// it lives in the dead space to the right of the copy, nothing is dimmed,
  /// and a solid slab there would be a panel pasted over a picture for no
  /// reason. Bare, the copy carries itself on [_kPanelShadow] instead.
  final bool bare;

  /// Small line above the title: the series' name when the page is describing
  /// one of its episodes. Null on a movie or an unstarted series.
  final String? kicker;

  /// Already carries the "S1 E11" prefix for an episode — the panel doesn't
  /// re-derive it.
  final String title;

  final String? overview;
  final List<InfoSection> sections;

  @override
  State<InfoPanel> createState() => _InfoPanelState();
}

class _InfoPanelState extends State<InfoPanel> {
  final FocusNode _focus = FocusNode(debugLabel: 'InfoPanel');
  final ScrollController _scroll = ScrollController();

  /// Where the d-pad is in [_stops] — one stop per metadata section. Row 0 is
  /// the panel's resting state, which is the top of the copy; the drawer is
  /// rebuilt fresh on every open so it always returns there.
  int _row = 0;

  /// One key per stop, so a move can pull its own stop into view.
  final List<GlobalKey> _keys = [];

  /// Every stop the d-pad can land on, in visual order. The sections aren't
  /// activatable, but walking them one press at a time is what keeps the lower
  /// half of the panel from being a free-scrolling page. HBO does this too: a
  /// caret moves down its metadata headings rather than the page sliding under
  /// a fixed highlight.
  int get _stops => widget.sections.length;

  @override
  void initState() {
    super.initState();
    // Taken explicitly rather than with `autofocus:`. Autofocus only fires
    // when its scope has no focused child, and the detail page's own node is
    // already that child when this mounts — so the flag would be skipped, the
    // page would keep the d-pad, and arrows would walk the hero's hidden
    // selection while the drawer sat open in front of it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Move the highlight one stop and scroll the *minimum* needed to show it.
  ///
  /// This used to centre each stop (`alignment: 0.5`) and then, once the
  /// buttons ran out, jump the page by a fixed 320px instead. Two different
  /// motions, and the centring one re-scrolled on every single press even when
  /// the next stop was already in plain sight — which is what made the panel
  /// feel jerky. `keepVisibleAtEnd`/`keepVisibleAtStart` scroll by exactly the
  /// overshoot and nothing when there is none, so a press either walks the
  /// highlight down a still page or nudges the page by one stop's worth.
  ///
  /// The one exception is the first stop, which scrolls the page fully home so
  /// the synopsis above the buttons comes back with it.
  void _moveTo(int row, {required bool down}) {
    setState(() => _row = row);
    // After the frame that applies the new highlight, so the stop is measured
    // where it actually ended up.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || row >= _keys.length) return;
      // Walking back onto the first stop takes the page all the way home.
      // Everything the panel is *for* — the title and the full synopsis — sits
      // above the sections, and `keepVisibleAtStart` only ever pulls the stop
      // itself to the top edge, so returning to the first section left the copy
      // stranded off-screen above with no way back to it. Row 0 means the top
      // of the panel, not merely "the first section is visible".
      if (row == 0) {
        if (_scroll.hasClients && _scroll.offset > 0) {
          _scroll.animateTo(
            0,
            duration: VixeoMotion.step,
            curve: VixeoMotion.glide,
          );
        }
        return;
      }
      final ctx = _keys[row].currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        alignmentPolicy: down
            ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
            : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        duration: VixeoMotion.step,
        curve: VixeoMotion.glide,
      );
    });
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;

    // One press, one stop, in both directions — so Up always undoes the Down
    // that came before it.
    if (key == LogicalKeyboardKey.arrowDown) {
      if (_row < _stops - 1) _moveTo(_row + 1, down: true);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (_row > 0) _moveTo(_row - 1, down: false);
      return KeyEventResult.handled;
    }
    // Left/Right have nothing to do in a single column, but they must not fall
    // through to the page underneath and move its hidden selection.
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.handled;
    }
    // Select is swallowed rather than acted on. The panel is something to
    // read, not a menu: every control lives on the page behind it, and letting
    // Select through would fire whichever of those the hidden selection
    // happens to be sitting on.
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space) {
      return KeyEventResult.handled;
    }
    // Everything else — Back above all — belongs to the page.
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final sections = widget.sections;
    while (_keys.length < _stops) {
      _keys.add(GlobalKey());
    }
    final row = _stops == 0 ? 0 : _row.clamp(0, _stops - 1);
    final overview = widget.overview;
    final kicker = widget.kicker;

    return Focus(
      focusNode: _focus,
      onKeyEvent: _handleKey,
      child: _Shell(
        bare: widget.bare,
        child: SafeArea(
          child: ListView(
            controller: _scroll,
            // Tighter insets when bare: the dead-space column is a good deal
            // narrower than the 40%-of-frame slab, and 64 a side ate it.
            padding: widget.bare
                ? const EdgeInsets.fromLTRB(36, 64, 8, 64)
                : const EdgeInsets.fromLTRB(64, 72, 64, 72),
            children: [
              if (kicker != null) ...[
                Text(
                  kicker,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: VixeoColors.textSecondary,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
              ],
              Text(
                widget.title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 38,
                  fontWeight: FontWeight.w800,
                  height: 1.2,
                ),
              ),
              // The synopsis follows the title directly. The meta line that used
              // to sit between them is already on the page behind this panel,
              // an inch away and unobscured — repeating it here only pushed the
              // one thing the drawer exists to show further down the column.
              if (overview != null && overview.isNotEmpty) ...[
                const SizedBox(height: 22),
                Text(
                  overview,
                  style: const TextStyle(
                    color: VixeoColors.textPrimary,
                    fontSize: 24,
                    height: 1.5,
                  ),
                ),
              ],
              // Sections carry their spacing underneath, so the first one needs
              // its gap from the copy here.
              if (sections.isNotEmpty) const SizedBox(height: 30),
              for (var i = 0; i < sections.length; i++)
                _SectionBlock(
                  key: _keys[i],
                  section: sections[i],
                  focused: i == row,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One `Label / value` block, and a stop the d-pad can land on.
///
/// Landing on it lights the 4x18 aurora bar the app already uses to mark a
/// section title everywhere else (the row headings on Home, TV Shows and
/// Movies all wear it), so the cue is one the page has already taught. The
/// bar's width is reserved whether it is lit or not — appearing it would shunt
/// the whole block sideways on every press, which is exactly the kind of
/// twitch this list is meant to be rid of. The value brightens alongside it,
/// because a 4px bar alone is thin to find from across a room.
class _SectionBlock extends StatelessWidget {
  const _SectionBlock({
    super.key,
    required this.section,
    required this.focused,
  });

  final InfoSection section;
  final bool focused;

  /// Matches [MediaRowView]'s row-title marker exactly.
  static const double _kBarWidth = 4;
  static const double _kBarHeight = 18;
  static const double _kBarGap = 12;

  @override
  Widget build(BuildContext context) {
    // The gap between sections is carried *below* each one rather than above,
    // so it is inside the box `ensureVisible` measures. Landing on the last
    // section therefore still leaves a section's worth of air beneath it
    // instead of parking the value hard against the bottom edge of the screen.
    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                width: _kBarWidth,
                height: _kBarHeight,
                decoration: BoxDecoration(
                  color: focused ? VixeoColors.ring : null,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: _kBarGap),
              Expanded(
                child: Text(
                  section.label,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // Indented to the label's text, not the bar, so the block reads as
          // one column rather than the value hanging off the marker.
          Padding(
            padding: const EdgeInsets.only(left: _kBarWidth + _kBarGap),
            child: AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 140),
              style: TextStyle(
                color: focused
                    ? VixeoColors.textPrimary
                    : VixeoColors.textSecondary,
                fontSize: 22,
                height: 1.45,
              ),
              child: Text(section.value),
            ),
          ),
        ],
      ),
    );
  }
}

class _Shell extends StatelessWidget {
  const _Shell({required this.bare, required this.child});

  final bool bare;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!bare) {
      return DecoratedBox(
        decoration: const BoxDecoration(
          color: VixeoColors.surface,
          border: Border(
            left: BorderSide(color: VixeoSpace.glassBorder, width: 1),
          ),
        ),
        child: child,
      );
    }
    return DefaultTextStyle.merge(
      style: const TextStyle(shadows: _kPanelShadow),
      child: child,
    );
  }
}
