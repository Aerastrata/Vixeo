import 'package:flutter/widgets.dart';

/// The number of *physical* device pixels one logical unit of the current
/// layout occupies — the correct multiplier for decoding/fetching artwork at
/// its true on-screen size, and nothing more.
///
/// This is deliberately **not** `MediaQuery.devicePixelRatioOf`. On TV the whole
/// UI is laid out on a 1920×1080 *design* canvas and then scaled down by a
/// [FittedBox] to fit the real (smaller) logical panel — see `_tvScaled` in
/// `app.dart`. Inside that scaled subtree `devicePixelRatioOf` still reports the
/// panel's raw ratio (e.g. 2), so `width * devicePixelRatio` decodes art at ~2×
/// the size it is actually painted (4× the pixels, RAM and download). Dividing
/// the real physical width by the (possibly design-inflated) logical width folds
/// the FittedBox scale back in:
///
/// * TV:      1920 physical / 1920 design  = 1.0  (raw dpr was 2 → 4× too big)
/// * Desktop: 1920 physical / 1920 logical = 1.0  (dpr 1, unchanged)
/// * Retina:  3840 physical / 1920 logical = 2.0  (dpr 2, correct)
double effectivePixelRatio(BuildContext context) {
  final physicalWidth = View.of(context).physicalSize.width;
  final logicalWidth = MediaQuery.sizeOf(context).width;
  if (logicalWidth <= 0) return View.of(context).devicePixelRatio;
  return physicalWidth / logicalWidth;
}

/// The width to request and decode a **full-bleed backdrop** at, given the
/// layout [size] it will fill.
///
/// Capped at 1080p on purpose, even on a 4K panel, because of what these
/// images cost in the shared [ImageCache]:
///
/// * A 3840-wide backdrop decodes to 3840x2160x4 = **31.6 MiB**.
/// * The cache is **32 MiB** total (see `main.dart`).
///
/// So a single 4K backdrop is 94% of the cache. Admitting one evicts nearly
/// everything else in it — every poster, every row thumbnail — and they then
/// re-decode the next time they are painted. That is what made opening a
/// detail page feel heavy and made its poster visibly reload: the poster was
/// not slow, it had been thrown out by the backdrop that landed on top of it.
/// Home's spotlight rotates every 9s, so the flush was happening on a timer.
///
/// At 1920 the same image is 8.3 MiB — a quarter of the memory, a quarter of
/// the decode, and a quarter of the download — which leaves the cache doing
/// what it is sized for. The cost is a 2x upscale on a 4K panel, on art that
/// is drawn with `FilterQuality.low` behind a scrim, where it does not read.
///
/// Raising the cache instead was measured and rejected: see the note on GPU
/// texture thrash — more cache meant more GPU texture memory, which is the
/// more expensive resource on this box.
int backdropDecodeWidth(BuildContext context, Size size) {
  final physical = (size.width * effectivePixelRatio(context)).round();
  return physical.clamp(1920, kMaxBackdropWidth);
}

/// The ceiling for full-bleed artwork. Not a panel property — a cache budget.
const int kMaxBackdropWidth = 1920;
