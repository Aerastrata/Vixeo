import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show appFlavor;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'mobile/mobile_app.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // The phone app (`flutter run --flavor mobile`). It shares the services and
  // controllers below the screens, but none of the TV tuning that follows:
  // the image-cache cap is about this TV box's GPU texture memory, and phones
  // are fine on Flutter's defaults.
  if (appFlavor == 'mobile') {
    runApp(const ProviderScope(child: MobileApp()));
    return;
  }
  // Note: the native player backend (MediaKit.ensureInitialized) is initialised
  // a beat after launch, off the intro bumper's opening frames — see VixeoApp.
  // Playback is many seconds away, so it always finishes first.
  // Decoded-image cache — the RAM LRU of already-decoded bitmaps that lets a
  // poster scrolled back into view repaint without a re-decode.
  //
  // Kept deliberately small. This was 800 / 128 MB, on the theory that a big
  // working set stops posters fading in and out — but every decoded bitmap in
  // here becomes a GPU texture when it's drawn, and on this box that put
  // `GL mtrack` at **241 MB**. The result was scrolling that stalled for
  // 150-250ms at a time while textures were evicted and re-uploaded — invisible
  // to the performance overlay, which showed both threads nearly idle (UI avg
  // 1.6ms, raster avg 4.5ms) because the frames were never scheduled at all,
  // not slow to draw.
  //
  // Measured on a single row-step, which is the clean repeatable test:
  //   800 / 128 MB -> gaps 98,162,200,200,251,199,150,184,183 ms
  //   400 /  64 MB -> gaps 8-35 ms, one 195 ms spike     (GL 202 MB)
  //   220 /  32 MB -> gaps 15-79 ms, no spike            (GL 166 MB)
  //
  // The trade is a re-decode when art comes back into view after a long
  // absence. That costs a fade; the old setting cost the scroll.
  PaintingBinding.instance.imageCache
    ..maximumSize = 220
    ..maximumSizeBytes = 32 << 20; // 32 MB
  runApp(const ProviderScope(child: VixeoApp()));
}
