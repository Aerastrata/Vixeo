import 'package:flutter/material.dart';

/// A Seerr-inspired distinct colour wash per genre. Known TMDB genres get
/// hand-picked hues that mirror Seerr's genre slider (Action red, Adventure
/// purple, Animation teal, Comedy amber, Crime blue…); anything unrecognised
/// falls back to a deterministic hue derived from the name so every tile still
/// reads as its own colour rather than sharing one wash.
Color genreColor(String name) {
  final key = name.toLowerCase().trim();
  final known = _known[key];
  if (known != null) return known;
  // Deterministic fallback: fold the name into a stable hue at a fixed
  // saturation/lightness so the colour is vivid but never washed out.
  final hash = key.codeUnits.fold<int>(0, (h, c) => (h * 31 + c) & 0x7fffffff);
  final hue = (hash % 360).toDouble();
  return HSLColor.fromAHSL(1, hue, 0.58, 0.44).toColor();
}

const Map<String, Color> _known = {
  'action': Color(0xFFE0245E),
  'action & adventure': Color(0xFFD1345B),
  'adventure': Color(0xFF7C4DFF),
  'animation': Color(0xFF12A9A0),
  'comedy': Color(0xFFEBA31D),
  'crime': Color(0xFF2F6BE0),
  'documentary': Color(0xFF2FA84F),
  'drama': Color(0xFFC0392B),
  'family': Color(0xFF16A085),
  'fantasy': Color(0xFF8E44AD),
  'history': Color(0xFF8D6E63),
  'horror': Color(0xFF7B241C),
  'kids': Color(0xFF00ACC1),
  'music': Color(0xFFD81B60),
  'mystery': Color(0xFF3949AB),
  'news': Color(0xFF37474F),
  'reality': Color(0xFFEF6C00),
  'romance': Color(0xFFE84393),
  'science fiction': Color(0xFF00838F),
  'sci-fi & fantasy': Color(0xFF6A1B9A),
  'soap': Color(0xFFAD1457),
  'talk': Color(0xFF00695C),
  'thriller': Color(0xFF455A64),
  'tv movie': Color(0xFF546E7A),
  'war': Color(0xFF5D4037),
  'war & politics': Color(0xFF4E342E),
  'western': Color(0xFFB9770E),
};
