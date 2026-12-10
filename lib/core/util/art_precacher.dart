import 'package:flutter_cache_manager/flutter_cache_manager.dart';

/// Warms artwork into the on-disk image cache ahead of time so scrolling —
/// however fast — never waits on the network (the images decode straight from
/// local disk, like Kodi's texture cache).
///
/// Crucially this fetches to *disk*, not the in-memory decode cache, so warming
/// hundreds of posters costs no RAM; the memory cache only ever holds what's
/// actually on screen. Requests run through a small concurrency gate so we warm
/// everything quickly without flooding the server (which drops requests and
/// causes the "some posters never load" failures).
class ArtPrecacher {
  ArtPrecacher._();
  static final ArtPrecacher instance = ArtPrecacher._();

  final BaseCacheManager _cache = DefaultCacheManager();
  final Set<String> _queued = <String>{};
  final List<String> _pending = <String>[];
  int _active = 0;

  /// Max simultaneous downloads. Enough to warm a row in a beat or two over a
  /// LAN, low enough not to swamp the connection.
  static const int _maxConcurrent = 5;

  /// Queue [urls] for warming. Already-seen URLs are skipped, so calling this
  /// repeatedly (e.g. every time a row rebuilds) is cheap.
  void warm(Iterable<String> urls) {
    for (final u in urls) {
      if (u.isNotEmpty && _queued.add(u)) _pending.add(u);
    }
    _pump();
  }

  void _pump() {
    while (_active < _maxConcurrent && _pending.isNotEmpty) {
      final url = _pending.removeAt(0);
      _active++;
      _cache.getSingleFile(url).then((_) {}, onError: (_) {}).whenComplete(() {
        _active--;
        _pump();
      });
    }
  }
}
