import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// How a title's page is put together.
///
/// Two compositions, both kept. They are not a skin over the same page — they
/// arrange it differently — but everything underneath (the state machine, the
/// focus model, the action bar and its wheels) is shared, so neither can drift
/// into being a second implementation.
enum DetailLayout {
  /// The original: a full-bleed backdrop with the copy in a column down the
  /// left, the way the streaming services lay their hero pages out.
  classic(
    'Classic',
    'The backdrop fills the frame and the copy runs down the '
        'left, the way the streaming apps do it.',
  ),

  /// Poster-first: the title's own poster at the gutter with the copy beside
  /// it, the backdrop the wall behind. A library owns curated poster art that a
  /// streaming service has no reason to show.
  modern(
    'Modern',
    'Leads with the poster, with the copy in a column beside '
        'it and the backdrop behind. Shows more of both.',
  );

  const DetailLayout(this.label, this.blurb);

  final String label;
  final String blurb;
}

class AppearancePrefs {
  const AppearancePrefs({this.detailLayout = DetailLayout.modern});

  final DetailLayout detailLayout;

  AppearancePrefs copyWith({DetailLayout? detailLayout}) =>
      AppearancePrefs(detailLayout: detailLayout ?? this.detailLayout);
}

/// Per-device, like every other choice about how this box looks: a household
/// may well want the familiar layout on the living-room TV and the new one
/// elsewhere.
class AppearancePrefsStore extends Notifier<AppearancePrefs> {
  static const _kDetailLayout = 'appearance_detail_layout';

  @override
  AppearancePrefs build() {
    _load();
    return const AppearancePrefs();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString(_kDetailLayout);
    state = AppearancePrefs(detailLayout: _parse(name));
  }

  Future<void> setDetailLayout(DetailLayout layout) async {
    state = state.copyWith(detailLayout: layout);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kDetailLayout, layout.name);
  }

  /// Unknown or missing falls back to the default rather than throwing — a
  /// value written by a future build must not brick the page.
  static DetailLayout _parse(String? name) {
    for (final layout in DetailLayout.values) {
      if (layout.name == name) return layout;
    }
    return DetailLayout.modern;
  }
}

final appearancePrefsProvider =
    NotifierProvider<AppearancePrefsStore, AppearancePrefs>(
      AppearancePrefsStore.new,
    );
