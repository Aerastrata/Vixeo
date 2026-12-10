import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

/// Offline DiceBear "fun-emoji" character composer.
///
/// Rather than hitting the DiceBear API, Vixeo ships every eyes/mouth part
/// fragment (extracted from real API output) in assets/avatars/funemoji_parts.
/// json and assembles a complete SVG on-device. This keeps the creator fully
/// offline while still being fully customizable.
///
/// A composed avatar is persisted as a compact descriptor string of the form
///   custom:eyes=wink;mouth=kissHeart;bg=059ff2
/// so the store can tell it apart from a bundled asset filename.
const String kCustomAvatarPrefix = 'custom:';

/// The catalogue of part fragments plus their canonical option order, loaded
/// once from the bundled JSON.
class FunEmojiParts {
  FunEmojiParts._({
    required this.eyesOrder,
    required this.mouthOrder,
    required this.backgrounds,
    required this.eyes,
    required this.mouth,
  });

  final List<String> eyesOrder;
  final List<String> mouthOrder;
  final List<String> backgrounds;
  final Map<String, String> eyes;
  final Map<String, String> mouth;

  static const _assetPath = 'assets/avatars/funemoji_parts.json';
  static FunEmojiParts? _cached;

  /// Loads (and caches) the part catalogue from the app bundle.
  static Future<FunEmojiParts> load() async {
    final cached = _cached;
    if (cached != null) return cached;
    final raw = await rootBundle.loadString(_assetPath);
    final json = jsonDecode(raw) as Map<String, dynamic>;
    final parts = FunEmojiParts._(
      eyesOrder: (json['eyesOrder'] as List).cast<String>(),
      mouthOrder: (json['mouthOrder'] as List).cast<String>(),
      backgrounds: (json['backgrounds'] as List).cast<String>(),
      eyes: (json['eyes'] as Map<String, dynamic>).cast<String, String>(),
      mouth: (json['mouth'] as Map<String, dynamic>).cast<String, String>(),
    );
    _cached = parts;
    return parts;
  }

  /// Assembles a complete fun-emoji SVG document from the chosen part variants.
  /// The mouth is drawn first so the eyes render on top, matching DiceBear's
  /// own layering.
  String build({
    required String eyes,
    required String mouth,
    required String background,
  }) {
    final mouthFrag = this.mouth[mouth] ?? this.mouth[mouthOrder.first]!;
    final eyesFrag = this.eyes[eyes] ?? this.eyes[eyesOrder.first]!;
    return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200" '
        'fill="none" shape-rendering="auto">'
        '<mask id="viewboxMask"><rect width="200" height="200" x="0" y="0" '
        'fill="#fff"/></mask>'
        '<g mask="url(#viewboxMask)">'
        '<rect width="200" height="200" x="0" y="0" fill="#$background"/>'
        '$mouthFrag$eyesFrag'
        '</g></svg>';
  }
}

/// A parsed custom-avatar descriptor.
class FunEmojiSpec {
  const FunEmojiSpec({
    required this.eyes,
    required this.mouth,
    required this.background,
  });

  final String eyes;
  final String mouth;
  final String background;

  FunEmojiSpec copyWith({String? eyes, String? mouth, String? background}) =>
      FunEmojiSpec(
        eyes: eyes ?? this.eyes,
        mouth: mouth ?? this.mouth,
        background: background ?? this.background,
      );

  /// The persisted descriptor string, e.g. `custom:eyes=wink;mouth=cute;bg=...`.
  String encode() =>
      '${kCustomAvatarPrefix}eyes=$eyes;mouth=$mouth;bg=$background';

  /// Parses a descriptor produced by [encode]; returns null if [value] isn't a
  /// custom descriptor.
  static FunEmojiSpec? tryParse(String value) {
    if (!value.startsWith(kCustomAvatarPrefix)) return null;
    final body = value.substring(kCustomAvatarPrefix.length);
    String? eyes, mouth, bg;
    for (final pair in body.split(';')) {
      final i = pair.indexOf('=');
      if (i < 0) continue;
      final key = pair.substring(0, i);
      final val = pair.substring(i + 1);
      switch (key) {
        case 'eyes':
          eyes = val;
        case 'mouth':
          mouth = val;
        case 'bg':
          bg = val;
      }
    }
    if (eyes == null || mouth == null || bg == null) return null;
    return FunEmojiSpec(eyes: eyes, mouth: mouth, background: bg);
  }
}

/// True when a stored avatar value is a composed custom character rather than a
/// bundled asset filename.
bool isCustomAvatar(String value) => value.startsWith(kCustomAvatarPrefix);
