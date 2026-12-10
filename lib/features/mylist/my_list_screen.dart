import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/media_card.dart';
import '../../core/widgets/tab_focus_shell.dart';
import '../detail/detail_screen.dart';
import 'my_list_controller.dart';

/// The "My List" tab: a keyboard-navigable poster grid of everything the user
/// has favorited, sorted alphabetically. Quiet prompt when the list is empty.
class MyListScreen extends ConsumerWidget {
  const MyListScreen({super.key, this.openNavRail, this.contentFocus});

  /// Requests keyboard focus (and thus opens) the app shell's side nav rail.
  /// Called when the grid selector is already at the leftmost column and
  /// arrowLeft is pressed again.
  final VoidCallback? openNavRail;

  /// Shell-owned focus node for this tab's content, so arrowing right out of
  /// the nav rail lands focus here. Null falls back to an internal node.
  final FocusNode? contentFocus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(myListProvider);

    Widget idle(Widget child) => TabFocusShell(
      contentFocus: contentFocus,
      openNavRail: openNavRail,
      child: child,
    );

    return async.when(
      loading: () => idle(const Center(child: VixeoLoader())),
      error: (e, _) => idle(
        _Message(
          icon: Icons.cloud_off_rounded,
          text: 'Could not load My List.\n$e',
        ),
      ),
      data: (items) {
        if (items.isEmpty) {
          return idle(
            const _Message(
              icon: Icons.bookmark_border_rounded,
              text:
                  'Nothing in My List yet.\n'
                  'Add titles from their detail page.',
            ),
          );
        }
        return _MyListGrid(
          items: items,
          openNavRail: openNavRail,
          contentFocus: contentFocus,
        );
      },
    );
  }
}

class _MyListGrid extends StatefulWidget {
  const _MyListGrid({required this.items, this.openNavRail, this.contentFocus});

  final List<BaseItemDto> items;
  final VoidCallback? openNavRail;
  final FocusNode? contentFocus;

  @override
  State<_MyListGrid> createState() => _MyListGridState();
}

class _MyListGridState extends State<_MyListGrid> {
  final FocusNode _ownFocus = FocusNode(debugLabel: 'MyListContent');
  FocusNode get _focus => widget.contentFocus ?? _ownFocus;
  final ScrollController _scroll = ScrollController();
  late List<GlobalKey> _keys;
  int _selected = 0;
  int _columns = 1;

  @override
  void initState() {
    super.initState();
    _keys = List<GlobalKey>.generate(widget.items.length, (_) => GlobalKey());
  }

  @override
  void didUpdateWidget(covariant _MyListGrid old) {
    super.didUpdateWidget(old);
    if (old.items.length != widget.items.length) {
      _keys = List<GlobalKey>.generate(widget.items.length, (_) => GlobalKey());
      _selected = _selected.clamp(0, widget.items.length - 1);
    }
  }

  @override
  void dispose() {
    _ownFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _open(BaseItemDto item) {
    final id = item.id;
    if (id == null) return;
    Navigator.of(context).push(DetailScreen.route(id, placeholder: item));
  }

  void _ensureVisible() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_selected < 0 || _selected >= _keys.length) return;
      final ctx = _keys[_selected].currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: 0.5,
        );
      }
    });
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final count = widget.items.length;
    if (count == 0) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final col = _columns <= 0 ? 1 : _columns;

    if (key == LogicalKeyboardKey.arrowRight) {
      if (_selected < count - 1) {
        setState(() => _selected += 1);
        _ensureVisible();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (_selected % col != 0) {
        setState(() => _selected -= 1);
        _ensureVisible();
      } else {
        // Already at the leftmost column — nowhere further to go in the
        // grid, so hand focus to the side nav rail instead of swallowing
        // the keypress.
        widget.openNavRail?.call();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (_selected + col < count) {
        setState(() => _selected += col);
        _ensureVisible();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (_selected - col >= 0) {
        setState(() => _selected -= col);
        _ensureVisible();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space) {
      _open(widget.items[_selected.clamp(0, count - 1)]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final screenW = MediaQuery.sizeOf(context).width;
    final cardW = (screenW * 0.115).clamp(150.0, 240.0);
    final cardH = cardW / (2 / 3);
    const gap = 16.0;
    const hPad = 148.0;
    const rPad = 48.0;
    final usable = screenW - hPad - rPad;
    _columns = ((usable + gap) / (cardW + gap)).floor().clamp(1, 999);

    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _handleKey,
      child: SafeArea(
        child: SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(hPad, 36, rPad, 48),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'My List',
                style: TextStyle(
                  color: VixeoColors.textPrimary,
                  fontSize: 38,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 24),
              Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (var i = 0; i < widget.items.length; i++)
                    KeyedSubtree(
                      key: _keys[i],
                      child: SizedBox(
                        width: cardW,
                        height: cardH * 1.08,
                        child: Center(
                          child: MediaCard(
                            item: widget.items[i],
                            width: cardW,
                            selected: _selected == i,
                            onTap: () => _open(widget.items[i]),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: VixeoColors.textMuted, size: 44),
            const SizedBox(height: 14),
            Text(
              text,
              textAlign: TextAlign.center,
              style: const TextStyle(color: VixeoColors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}
