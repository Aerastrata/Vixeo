import 'dart:typed_data';
import 'dart:ui' as ui;

/// Outcome of a single-frame letterbox scan.
///
/// [zoom] is the extra `Transform.scale` needed to crop baked-in bars out
/// (1.0 when the frame is clean). [conclusive] is false when the frame was too
/// dark to judge at all — a black intro/logo card or a near-black scene — in
/// which case the caller should keep sampling rather than trust the 1.0: a
/// clean reading from a dark frame is meaningless, and revealing on it is
/// exactly how a real bar slips through (the bar only becomes visible once the
/// actual footage, past the intro, starts playing).
class LetterboxResult {
  const LetterboxResult(this.zoom, {required this.conclusive});

  final double zoom;
  final bool conclusive;

  static const inconclusive = LetterboxResult(1.0, conclusive: false);
  static const clean = LetterboxResult(1.0, conclusive: true);
}

/// Estimates the extra `Transform.scale` zoom needed to crop bars baked
/// directly into a video/image's own frame (as opposed to bars added by a
/// `BoxFit` mismatch, which `cover` already handles on its own) — both
/// letterboxing (bars top/bottom, from wider-than-frame source footage) and
/// pillarboxing (bars left/right, from narrower-than-frame source art).
///
/// Samples a single decoded frame — [encodedFrame] should be a still grabbed
/// a moment into playback (e.g. via `Player.screenshot(format: 'image/png')`).
/// Returns a [LetterboxResult]: a conclusive crop when reliable bars are found,
/// a conclusive 1.0 when a well-lit frame carries none, or an *inconclusive*
/// result when the frame is too dark to judge (so the caller keeps sampling
/// instead of guessing). Deliberately conservative on the bar test itself: a
/// lopsided or negligible margin is treated as no-bar, since over-cropping a
/// false positive is worse than leaving a thin real bar for one more sample.
Future<LetterboxResult> detectLetterboxZoom(Uint8List encodedFrame) async {
  ui.Image? image;
  try {
    final codec = await ui.instantiateImageCodec(encodedFrame);
    final frame = await codec.getNextFrame();
    image = frame.image;
    final width = image.width;
    final height = image.height;
    if (width <= 0 || height <= 0) return LetterboxResult.inconclusive;

    final byteData = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (byteData == null) return LetterboxResult.inconclusive;
    final bytes = byteData.buffer.asUint8List();

    const darkLuma = 30.0; // near-black cutoff, 0-255 (tolerant of the slightly
    // lifted blacks YouTube/VP9 compression bakes into real letterbox bars)
    const darkLineFraction =
        0.92; // fraction of a sampled line that must be dark
    const sampleCount = 40; // samples per line, for speed

    double lumaAt(int x, int y) {
      final i = (y * width + x) * 4;
      return bytes[i] * 0.299 + bytes[i + 1] * 0.587 + bytes[i + 2] * 0.114;
    }

    // A frame is only judgeable if its *center* carries real picture. On a
    // black intro/logo card (or a near-black scene) the middle is dark, so the
    // whole frame reads as "bars everywhere" — meaningless. Sample a grid over
    // the central 60% and require a modest mean brightness to call it footage.
    double centerLuma() {
      var total = 0.0;
      var n = 0;
      final x0 = (width * 0.2).floor();
      final x1 = (width * 0.8).floor();
      final y0 = (height * 0.2).floor();
      final y1 = (height * 0.8).floor();
      final xStep = ((x1 - x0) / 12).clamp(1, width).floor();
      final yStep = ((y1 - y0) / 12).clamp(1, height).floor();
      for (var y = y0; y < y1; y += yStep) {
        for (var x = x0; x < x1; x += xStep) {
          total += lumaAt(x, y);
          n++;
        }
      }
      return n > 0 ? total / n : 0;
    }

    if (centerLuma() < 26.0) return LetterboxResult.inconclusive;

    bool rowIsDark(int y) {
      final step = (width / sampleCount).clamp(1, width).floor();
      var dark = 0;
      var samples = 0;
      for (var x = 0; x < width; x += step) {
        samples++;
        if (lumaAt(x, y) < darkLuma) dark++;
      }
      return samples > 0 && dark / samples >= darkLineFraction;
    }

    bool colIsDark(int x) {
      final step = (height / sampleCount).clamp(1, height).floor();
      var dark = 0;
      var samples = 0;
      for (var y = 0; y < height; y += step) {
        samples++;
        if (lumaAt(x, y) < darkLuma) dark++;
      }
      return samples > 0 && dark / samples >= darkLineFraction;
    }

    // Scans one axis (rows for letterboxing, columns for pillarboxing) for a
    // symmetric pair of near-black bars and returns the zoom needed to crop
    // them out, or null if nothing reliable is found on this axis.
    double? scanAxis(int extent, bool Function(int) lineIsDark) {
      // Never treat more than 40% of the frame as bars — beyond that it's
      // far more likely to be a dark scene (or a black intro card) than bars.
      final maxScan = (extent * 0.4).floor();

      int countDark(bool fromStart) {
        var count = 0;
        for (var i = 0; i < maxScan; i++) {
          final pos = fromStart ? i : extent - 1 - i;
          if (!lineIsDark(pos)) break;
          count++;
        }
        return count;
      }

      final startBars = countDark(true);
      final endBars = countDark(false);

      // Hitting the scan cap on either side means we can't tell where the
      // bar actually ends (or there isn't one) — bail out rather than guess.
      if (startBars >= maxScan || endBars >= maxScan) return null;
      if (startBars == 0 || endBars == 0) return null;

      // Real bars are symmetric; a lopsided result is more likely a dark
      // shot composed toward one edge than an actual bar.
      final ratio = startBars / endBars;
      if (ratio < 0.7 || ratio > 1.3) return null;

      final barFraction = (startBars + endBars) / extent;
      if (barFraction < 0.03) return null; // negligible, not worth zooming for

      final zoom = 1 / (1 - barFraction);
      return zoom.clamp(1.0, 1.6);
    }

    final letterboxZoom = scanAxis(height, rowIsDark); // top/bottom bars
    final pillarboxZoom = scanAxis(width, colIsDark); // left/right bars

    final zoom = (letterboxZoom == null)
        ? pillarboxZoom
        : (pillarboxZoom == null)
        ? letterboxZoom
        : (letterboxZoom > pillarboxZoom ? letterboxZoom : pillarboxZoom);

    // The frame was bright enough to judge, so this reading is trustworthy
    // either way: a real crop if bars were found, or a conclusive clean 1.0.
    return LetterboxResult(zoom ?? 1.0, conclusive: true);
  } catch (_) {
    return LetterboxResult.inconclusive;
  } finally {
    image?.dispose();
  }
}
