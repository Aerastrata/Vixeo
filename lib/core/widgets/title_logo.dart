import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// A title's own logo artwork, from wherever it came from — Jellyfin serves
/// PNGs, TMDB serves a mix of PNG and SVG — falling back to [fallback] when
/// there's no logo, the fetch fails, or the file turns out to be neither.
///
/// Kept in one place because the alternative is every caller sprouting its own
/// "is this an svg" branch, and because the fallback matters as much as the
/// image: a title with no logo should still say its name.
class TitleLogo extends StatelessWidget {
  const TitleLogo({
    super.key,
    required this.url,
    required this.height,
    required this.fallback,
    this.alignment = Alignment.bottomLeft,
  });

  /// Logo URL, or null when the title has none.
  final String? url;
  final double height;

  /// Shown while there's nothing to draw — normally the title set in type.
  final Widget fallback;

  final Alignment alignment;

  bool get _isSvg => (url ?? '').toLowerCase().endsWith('.svg');

  @override
  Widget build(BuildContext context) {
    final logo = url;
    if (logo == null || logo.isEmpty) return fallback;

    if (_isSvg) {
      return SvgPicture.network(
        logo,
        height: height,
        fit: BoxFit.contain,
        alignment: alignment,
        // SvgPicture has no error builder that can hand back a widget on a
        // failed *fetch*, so the placeholder doubles as the fallback: a title
        // whose SVG never arrives reads as its name rather than a gap.
        placeholderBuilder: (_) => fallback,
      );
    }

    return CachedNetworkImage(
      imageUrl: logo,
      height: height,
      fit: BoxFit.contain,
      alignment: alignment,
      errorWidget: (_, _, _) => fallback,
      placeholder: (_, _) => SizedBox(height: height),
    );
  }
}
