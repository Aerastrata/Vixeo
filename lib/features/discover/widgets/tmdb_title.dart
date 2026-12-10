import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../services/tmdb_service.dart';

/// A discover title rendered as its TMDB logo ("title treatment") artwork when
/// one exists, falling back to [title] in [textStyle] only when TMDB has
/// settled on there being no logo at all. Mirrors the
/// library detail page, whose logos come from Jellyfin — discover titles are
/// TMDB-sourced, so their logos are looked up via [tmdbLogoProvider].
///
/// The logo image is **precached before it's shown** (like the home hero), so it
/// pops in already-decoded from cache rather than fading/loading in over the
/// text. A fixed [height] is reserved so the block never reflows.
class TmdbTitle extends ConsumerStatefulWidget {
  const TmdbTitle({
    super.key,
    required this.mediaType,
    required this.tmdbId,
    required this.title,
    required this.textStyle,
    this.height = 130,
    this.maxWidth = 460,
  });

  final String mediaType;
  final int tmdbId;
  final String title;
  final TextStyle textStyle;
  final double height;
  final double maxWidth;

  @override
  ConsumerState<TmdbTitle> createState() => _TmdbTitleState();
}

class _TmdbTitleState extends ConsumerState<TmdbTitle> {
  /// The precached logo URL for the current item, or null to show the text.
  String? _logoUrl;

  /// Guards against a slow lookup for a previous item landing after focus moved.
  int _token = 0;

  /// A logo url that exists but wouldn't decode. Without this the title would
  /// hold its blank space forever waiting for artwork that can never arrive;
  /// an undecodable logo is, in practice, no logo, so it earns the name.
  String? _undecodable;

  /// Decode [url] off-screen, then adopt it, so the logo paints already formed
  /// instead of fading in over the text.
  Future<void> _adopt(String url) async {
    final token = ++_token;
    try {
      await precacheImage(CachedNetworkImageProvider(url), context);
    } catch (_) {
      if (mounted && token == _token) setState(() => _undecodable = url);
      return;
    }
    if (!mounted || token != _token) return;
    setState(() => _logoUrl = url);
  }

  @override
  Widget build(BuildContext context) {
    // Watched, not awaited once in initState. ApiKeysController seeds the TMDB
    // key synchronously and then re-assigns it after reading SharedPreferences,
    // which rebuilds this provider — and a future captured from the *first*
    // build is stranded by that rebuild and never completes.
    //
    // Measured: the Discover preview pane sat on the plain text title for 11
    // seconds with its lookup never returning, and only resolved at the instant
    // the request page (mounting later, against the surviving build) asked for
    // the same title. That stranded lookup is why opening a request page had to
    // start from scratch and you watched the name swap to the logotype.
    //
    // Watching costs nothing extra — no additional request, no prefetching — it
    // just means a rebuild mid-flight delivers the value rather than losing it.
    // `select` keeps the rebuild to this one title.
    //
    // The projection carries whether the lookup has *settled* as well as its
    // url, because those are two different kinds of null. A title still being
    // looked up, or whose logo is decoding, holds a blank space — it has a
    // logotype coming and showing its name in type first would only be a
    // flicker to replace. Only a title TMDB has settled on having no logo for
    // falls back to type, and that one never changes.
    final key = (mediaType: widget.mediaType, tmdbId: widget.tmdbId);
    final logo = ref.watch(
      tmdbLogoProvider(
        key,
      ).select((v) => (settled: v.hasValue, url: v.asData?.value)),
    );
    final resolved = logo.url;
    if (resolved != null && resolved != _logoUrl) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _adopt(resolved);
      });
    } else if (resolved == null && _logoUrl != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _logoUrl = null);
      });
    }
    // Settled with nothing is the only case that earns the text.
    final hasNoLogo =
        (logo.settled && resolved == null) ||
        (resolved != null && resolved == _undecodable);

    final text = Align(
      alignment: Alignment.centerLeft,
      child: Text(
        widget.title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: widget.textStyle,
      ),
    );

    final url = _logoUrl;
    return SizedBox(
      height: widget.height,
      child: url == null
          ? (hasNoLogo ? text : const SizedBox.shrink())
          : Align(
              alignment: Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: widget.height,
                  maxWidth: widget.maxWidth,
                ),
                // Plain Image from the already-precached provider: paints
                // synchronously from cache, so no fade/load-in.
                child: Image(
                  image: CachedNetworkImageProvider(url),
                  fit: BoxFit.contain,
                  alignment: Alignment.centerLeft,
                  errorBuilder: (_, _, _) => text,
                ),
              ),
            ),
    );
  }
}
