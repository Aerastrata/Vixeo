import 'dart:typed_data';
import 'dart:ui' as ui;

/// Computes the average luma (perceived brightness, 0-255) of a decoded
/// frame, sampled on a coarse grid for speed.
///
/// Used to spot the sudden brightness/composition jump that marks the
/// boundary between a trailer's actual content and its baked-in
/// outro/endscreen (subscribe cards, studio logo bumpers, "in theaters"
/// cards) — these are almost always a flat backdrop that reads as
/// distinctly brighter or darker than the footage immediately before it,
/// unlike an ordinary in-trailer scene cut.
///
/// Returns `null` if the frame can't be decoded.
Future<double?> averageFrameLuma(Uint8List encodedFrame) async {
  ui.Image? image;
  try {
    final codec = await ui.instantiateImageCodec(encodedFrame);
    final frame = await codec.getNextFrame();
    image = frame.image;
    final width = image.width;
    final height = image.height;
    if (width <= 0 || height <= 0) return null;

    final byteData = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (byteData == null) return null;
    final bytes = byteData.buffer.asUint8List();

    const gridSize = 24; // sampled points per axis, for speed
    final stepX = (width / gridSize).clamp(1, width).floor();
    final stepY = (height / gridSize).clamp(1, height).floor();

    var total = 0.0;
    var samples = 0;
    for (var y = 0; y < height; y += stepY) {
      for (var x = 0; x < width; x += stepX) {
        final i = (y * width + x) * 4;
        total += bytes[i] * 0.299 + bytes[i + 1] * 0.587 + bytes[i + 2] * 0.114;
        samples++;
      }
    }
    if (samples == 0) return null;
    return total / samples;
  } catch (_) {
    return null;
  } finally {
    image?.dispose();
  }
}
