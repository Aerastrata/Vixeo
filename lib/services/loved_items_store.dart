import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Item ids marked "Loved" on the detail page's Rate wheel. Jellyfin's own
/// rating is a plain like/dislike bool with no third tier, so a loved item is
/// also sent to the server as a like — this store only remembers the extra
/// step, purely on this device, local to whichever profile is signed in when
/// [restore] runs at startup.
class LovedItemsStore extends Notifier<Set<String>> {
  static const _key = 'loved_item_ids';

  @override
  Set<String> build() => const {};

  /// Load the saved set on startup, before any account is signed in.
  Future<void> restore() async {
    final prefs = await SharedPreferences.getInstance();
    state = (prefs.getStringList(_key) ?? const <String>[]).toSet();
  }

  Future<void> setLoved(String itemId, bool loved) async {
    final next = {...state};
    final changed = loved ? next.add(itemId) : next.remove(itemId);
    if (!changed) return;
    state = next;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_key, next.toList());
    } catch (e) {
      debugPrint('[LovedItems] failed to persist: $e');
    }
  }
}

final lovedItemsProvider = NotifierProvider<LovedItemsStore, Set<String>>(
  LovedItemsStore.new,
);
