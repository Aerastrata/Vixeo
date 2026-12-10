import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/motion.dart';
import '../../core/theme/app_theme.dart';
import '../../core/util/back_gate.dart';
import '../../core/util/transitions.dart';
import '../../core/widgets/aurora_backdrop.dart';

/// A full-screen reader for the two long documents the app ships: the privacy
/// policy and the GNU GPL. Both are plain text, laid out for 80 columns, so the
/// column here is sized to hold 80 characters without re-wrapping — the source
/// line breaks are the layout, and reflowing them would destroy the licence's
/// indented sections.
///
/// Up/Down scroll a screenful at a time rather than a nudge: there are 674
/// lines of licence, and a remote held down on a 40px step is not a way to read
/// them. Back closes.
class DocumentScreen extends StatefulWidget {
  const DocumentScreen({super.key, required this.title, required this.asset});

  final String title;

  /// Path of the bundled text file, e.g. `assets/legal/gpl-3.0.txt`.
  final String asset;

  static Route<void> route({required String title, required String asset}) =>
      vixeoFadeRoute(DocumentScreen(title: title, asset: asset));

  @override
  State<DocumentScreen> createState() => _DocumentScreenState();
}

class _DocumentScreenState extends State<DocumentScreen> {
  final FocusNode _focus = FocusNode(debugLabel: 'Document');
  final ScrollController _scroll = ScrollController();
  String? _text;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // rootBundle, not DefaultAssetBundle.of(context): this runs from initState,
    // where an inherited-widget lookup is not allowed.
    final text = await rootBundle.loadString(widget.asset);
    if (!mounted) return;
    setState(() => _text = text);
  }

  @override
  void dispose() {
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _scrollBy(double amount) {
    if (!_scroll.hasClients) return;
    final target = (_scroll.offset + amount).clamp(
      0.0,
      _scroll.position.maxScrollExtent,
    );
    _scroll.animateTo(
      target,
      duration: VixeoMotion.rowStep,
      curve: VixeoMotion.glide,
    );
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
      // maybePop routes into this page's PopScope, where the press is claimed.
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    // A screenful less an overlap, so the line you were reading stays visible.
    const page = 640.0;
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.pageDown) {
      _scrollBy(page);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.pageUp) {
      _scrollBy(-page);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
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
              child: Padding(
                padding: const EdgeInsets.fromLTRB(148, 56, 148, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.title,
                      style: const TextStyle(
                        color: VixeoColors.textPrimary,
                        fontSize: 46,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'Up and Down scroll · Back closes',
                      style: TextStyle(
                        color: VixeoColors.textMuted,
                        fontSize: 19,
                      ),
                    ),
                    const SizedBox(height: 26),
                    Expanded(
                      child: _text == null
                          ? const SizedBox.shrink()
                          : ShaderMask(
                              // Fade the text into both edges: a page that
                              // continues never looks like it ended, and a line
                              // half-way through the top band dissolves instead
                              // of being sliced off square. The scroll view's
                              // top padding matches the band, so at rest the
                              // first line starts below it at full strength.
                              shaderCallback: (rect) => const LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.transparent,
                                  Colors.white,
                                  Colors.white,
                                  Colors.transparent,
                                ],
                                stops: [0.0, 0.035, 0.9, 1.0],
                              ).createShader(rect),
                              blendMode: BlendMode.dstIn,
                              child: SingleChildScrollView(
                                controller: _scroll,
                                padding: const EdgeInsets.only(
                                  top: 34,
                                  bottom: 80,
                                ),
                                // 25px puts the source's 80-column lines at
                                // roughly 990px — wide enough to use the page,
                                // narrow enough that nothing re-wraps, which is
                                // what keeps the licence's indented sections
                                // readable. Anything smaller left the copy
                                // huddled against the left third of a 1920
                                // panel; anything larger starts wrapping.
                                child: Text(
                                  _text!,
                                  style: const TextStyle(
                                    color: VixeoColors.textSecondary,
                                    fontSize: 25,
                                    height: 1.45,
                                  ),
                                ),
                              ),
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
