/// One press of Back on this box arrives **twice**: once as a key event through
/// the focus tree, and once as the platform's own pop (`PopScope`). Whichever
/// lands first pops the page — and the second then lands on the page underneath
/// that was just revealed and pops *that* too. Backing out of a detail page
/// dropped the user two levels, out of the category grid they were browsing and
/// onto the category list.
///
/// It reads as intermittent because the two deliveries are only microseconds to
/// a few frames apart: a guard that lasts a single frame catches the echo
/// sometimes and misses it otherwise.
///
/// So every Back handler in the app claims the press here first, and the losing
/// delivery is dropped. The window is long enough to swallow a duplicate but
/// short enough that a deliberate second press — the user walking back up two
/// levels — still counts.
abstract final class BackGate {
  /// Duplicate deliveries land within a frame or two; a person pressing Back
  /// twice on purpose is far slower than this.
  static const Duration window = Duration(milliseconds: 350);

  /// Monotonic, and — unlike the scheduler's frame timestamp — it keeps running
  /// while the app is idle and rendering nothing.
  static final Stopwatch _clock = Stopwatch()..start();
  static Duration? _last;

  /// True if this press is ours to act on. Claim it *before* popping, and claim
  /// it for any Back you consume without popping (stepping a page back into its
  /// own previous state, say) — that press is spent either way, and the echo
  /// must not pop the page out from under it.
  static bool claim() {
    final now = _clock.elapsed;
    final last = _last;
    if (last != null && now - last < window) return false;
    _last = now;
    return true;
  }
}
