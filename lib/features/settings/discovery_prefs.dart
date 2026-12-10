import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Per-device choices about the Discover tab. Deliberately local rather than
/// account-synced: whether the tab is worth a slot in the menu is a decision
/// about *this* box — a household may run Seerr for one TV and not another.
class DiscoveryPrefs {
  const DiscoveryPrefs({this.hideTab = false});

  /// Drops Discover from the side nav rail entirely (see `_NavRailState`).
  /// Requests can still be made from a title's own page.
  final bool hideTab;

  DiscoveryPrefs copyWith({bool? hideTab}) =>
      DiscoveryPrefs(hideTab: hideTab ?? this.hideTab);
}

class DiscoveryPrefsStore extends Notifier<DiscoveryPrefs> {
  static const _kHideTab = 'discover_hide_tab';

  @override
  DiscoveryPrefs build() {
    _load();
    return const DiscoveryPrefs();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    state = DiscoveryPrefs(hideTab: prefs.getBool(_kHideTab) ?? false);
  }

  Future<void> setHideTab(bool value) async {
    state = state.copyWith(hideTab: value);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kHideTab, value);
  }
}

final discoveryPrefsProvider =
    NotifierProvider<DiscoveryPrefsStore, DiscoveryPrefs>(
      DiscoveryPrefsStore.new,
    );
