import 'package:flutter/foundation.dart';

/// A settings tab described as **data** rather than as a widget tree.
///
/// Every tab is the same shape — headings, cards of rows, notes — so declaring
/// them this way means one renderer, one focus walker and one scroll policy
/// serve all seven. A new tab is a list of [SettingsBlock]s; it can't invent
/// its own key handling or drift out of step with its neighbours.
@immutable
sealed class SettingsBlock {
  const SettingsBlock();

  /// The focusable rows this block contributes, in the order the d-pad walks
  /// them. Blocks that are pure presentation contribute none.
  List<SettingsRow> get stops => const [];
}

/// A bold label above a group ("Browse", "Video Player").
class SettingsHeading extends SettingsBlock {
  const SettingsHeading(this.text);
  final String text;
}

/// A muted paragraph. Used to explain what a group does or, where a control is
/// deliberately inert, to say so.
class SettingsNote extends SettingsBlock {
  const SettingsNote(this.text);
  final String text;
}

/// One card holding [rows], hairline-divided. Each row is a focus stop.
class SettingsGroup extends SettingsBlock {
  const SettingsGroup(this.rows);
  final List<SettingsRow> rows;

  @override
  List<SettingsRow> get stops => rows;
}

/// One card of label → value lines that can't be acted on (Info, the legal
/// addresses). Not a focus stop: there is nothing to press.
class SettingsFacts extends SettingsBlock {
  const SettingsFacts(this.facts, {this.lead, this.tail});
  final List<SettingsFact> facts;

  /// Optional sentences above and below the table, inside the same card.
  final String? lead;
  final String? tail;
}

@immutable
class SettingsFact {
  const SettingsFact(this.label, this.value);
  final String label;
  final String value;
}

/// The account card at the top of the Account tab: avatar, display name and the
/// account it belongs to. Rendered specially (it is the only block with an
/// image) and holds no focus stop of its own.
class SettingsIdentity extends SettingsBlock {
  const SettingsIdentity({
    required this.name,
    required this.detail,
    this.serverUrl,
    this.userId,
  });

  final String name;

  /// The line under the name — the real Jellyfin username and its server.
  final String detail;
  final String? serverUrl;
  final String? userId;
}

/// The attribution a data provider's terms require, set apart from the notes
/// around it so it reads as a credit rather than as more explanation.
class SettingsAttribution extends SettingsBlock {
  const SettingsAttribution({required this.lead, required this.name, required this.note});

  /// "Powered by" — the words before the provider's name.
  final String lead;

  /// The provider's name, drawn in its own colours.
  final String name;

  /// The disclaimer underneath.
  final String note;
}

/// A large question with no card around it, for the Sign Out tab.
class SettingsPrompt extends SettingsBlock {
  const SettingsPrompt(this.text);
  final String text;
}

/// One focusable line inside a [SettingsGroup].
@immutable
sealed class SettingsRow {
  const SettingsRow({required this.title, this.subtitle});
  final String title;
  final String? subtitle;
}

/// Select flips it.
class SettingsToggle extends SettingsRow {
  const SettingsToggle({
    required super.title,
    super.subtitle,
    required this.value,
    required this.onToggle,
  });

  final bool value;
  final VoidCallback onToggle;
}

/// Left/Right step through [options]; Select advances by one, so the row still
/// works if you only ever press the middle button.
class SettingsChoice extends SettingsRow {
  const SettingsChoice({
    required super.title,
    super.subtitle,
    required this.options,
    required this.index,
    required this.onChanged,
  });

  final List<String> options;
  final int index;
  final ValueChanged<int> onChanged;
}

/// Select opens something — a dialog, a reader, a different screen. [value] is
/// the current state shown on the right ("Connected", "On", the display name).
class SettingsAction extends SettingsRow {
  const SettingsAction({
    required super.title,
    super.subtitle,
    this.value,
    required this.onPressed,
    this.emphasis = SettingsEmphasis.normal,
  });

  final String? value;
  final VoidCallback onPressed;
  final SettingsEmphasis emphasis;
}

/// How an action row carries itself: [normal] is a settings line, [primary] is
/// the one thing the tab exists to do (Sign Out's confirm button).
enum SettingsEmphasis { normal, primary }
