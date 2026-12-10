import 'package:flutter/material.dart';

/// Vixeo's original design language: a cinematic, premium dark canvas with an
/// indigo→cyan "aurora" brand gradient, frosted-glass surfaces, and soft glows.
/// Deliberately distinct from the Netflix/Disney/Prime houses — calmer, with
/// more negative space and a single signature gradient used for every accent.
class VixeoColors {
  VixeoColors._();

  /// Near-black canvas. The artwork feathers across the app fade *to this
  /// colour*; black (not grey) keeps those fades reading as the art
  /// dissolving into the page rather than a haze over it. Was a navy
  /// #080A12 until 2026-12-03 — neutral black lets the cyan be the only
  /// colour in the chrome.
  static const Color canvas = Color(0xFF050505);
  static const Color canvasAlt = Color(0xFF0D0D0D);

  /// Elevated opaque surface (cards, sheets).
  static const Color surface = Color(0xFF161616);
  static const Color surfaceHigh = Color(0xFF222222);

  /// Text ramp.
  static const Color textPrimary = Color(0xFFFFFFFF);
  static const Color textSecondary = Color(0xFFB3B3B3);
  static const Color textMuted = Color(0xFF808080);

  /// The brand gradient — focus rings, primary buttons, the active nav pill.
  /// Built around the cyan in the Vixeo mark (#1DD5DF), running deep to light
  /// so a sweep still reads as a sweep. (The `aurora*` names are kept so the
  /// hundreds of references don't churn; only the hues ever change.)
  static const Color auroraStart = Color(0xFF12A9B8);
  static const Color auroraMid = Color(0xFF1DD5DF);
  static const Color auroraEnd = Color(0xFF7BEAF2);

  /// A single solid pull from the gradient — the brand cyan itself.
  static const Color accent = auroraMid;

  /// The focus fill, and the ink that goes on it.
  ///
  /// Whatever the cursor is on is a white slab with black copy; a focused
  /// picture wears a white [ring]. On the black canvas that is the brightest
  /// thing on screen and needs no colour to say "here".
  ///
  /// The brand cyan is only for *state*, where it carries information:
  /// progress bars, the new-episodes badge, row title ticks, an "on" glyph
  /// (liked, in list), toggles, the logo. Never the cursor.
  ///
  /// History, 2026-12-03: white/dark, cyan/white and white/blue on the old
  /// navy, then cyan/white on black; this is where it landed.
  static const Color focusFill = Color(0xFFF5F5F7);
  static const Color onFocus = Color(0xFF000000);
  static const Color onFocusMuted = Color(0xFF555555);

  /// The ring round a focused picture.
  static const Color ring = Color(0xFFF5F5F7);

  /// Positive / "match" green.
  static const Color match = Color(0xFF57D9A3);

  static const LinearGradient aurora = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [auroraStart, auroraMid, auroraEnd],
  );

  /// A subtler horizontal sweep for large fills (hero washes, headers).
  static const LinearGradient auroraSoft = LinearGradient(
    begin: Alignment.centerLeft,
    end: Alignment.centerRight,
    colors: [auroraStart, auroraEnd],
  );
}

/// Shared geometry tokens.
class VixeoSpace {
  VixeoSpace._();
  static const double cardRadius = 14;
  static const double panelRadius = 22;
  static const double pill = 999;

  /// Buttons: a rounded rectangle, not a pill — squarer reads as more
  /// deliberate, and matches the cards' corners rather than inventing a shape.
  static const double buttonRadius = 12;

  /// The white ring a focused picture (poster, still, avatar) wears, drawn
  /// outside it.
  static const double ringWidth = 3.5;
  static const double ringGap = 4;

  /// Glass surface fill + hairline border, the recurring Vixeo motif.
  static const Color glassFill = Color(0x14FFFFFF); // white @ ~8%
  static const Color glassFillStrong = Color(0x24FFFFFF); // white @ ~14%
  static const Color glassBorder = Color(0x33FFFFFF); // white @ ~20%

  /// A button's resting edge: none. Buttons are a fill, never an outline.
  /// (Kept as a transparent 2px border so lighting one never resizes it.)
  static const Color buttonEdge = Color(0x00FFFFFF);
}

/// The one way every control shows focus, as values that lerp on a single
/// 0..1 focus progress. Rest is translucent glass with white ink; focus is the
/// white slab with black ink.
class VixeoFocus {
  VixeoFocus._();

  static Color plate(double t, {Color rest = VixeoSpace.glassFillStrong}) =>
      Color.lerp(rest, VixeoColors.focusFill, t)!;

  static Color ink(double t, {Color rest = Colors.white}) =>
      Color.lerp(rest, VixeoColors.onFocus, t)!;

  /// A soft dark lift under a focused slab. Never coloured.
  static List<BoxShadow> lift(double t) => [
    BoxShadow(
      color: Colors.black.withValues(alpha: 0.5 * t),
      blurRadius: 10 + 14 * t,
      offset: Offset(0, 4 + 4 * t),
    ),
  ];

  /// The shadow under a focused picture's ring.
  static const List<BoxShadow> ringShadow = [
    BoxShadow(color: Color(0x99000000), blurRadius: 22, offset: Offset(0, 8)),
  ];
}

class AppTheme {
  static const String fontFamily = 'Rubik';

  // Back-compat aliases used across widgets.
  static const Color accent = VixeoColors.accent;
  static const Color background = VixeoColors.canvas;
  static const Color surface = VixeoColors.surface;
  static const Color surfaceHigh = VixeoColors.surfaceHigh;
  static const double cardRadius = VixeoSpace.cardRadius;

  static ThemeData get dark {
    final base = ThemeData.dark(useMaterial3: true);
    final scheme =
        ColorScheme.fromSeed(
          seedColor: VixeoColors.auroraStart,
          brightness: Brightness.dark,
        ).copyWith(
          primary: VixeoColors.auroraStart,
          secondary: VixeoColors.auroraEnd,
          surface: VixeoColors.surface,
        );

    return base.copyWith(
      colorScheme: scheme,
      scaffoldBackgroundColor: VixeoColors.canvas,
      canvasColor: VixeoColors.canvas,
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
      ),
      cardColor: VixeoColors.surface,
      textTheme: base.textTheme.apply(
        fontFamily: fontFamily,
        bodyColor: VixeoColors.textPrimary,
        displayColor: VixeoColors.textPrimary,
      ),
      primaryTextTheme: base.primaryTextTheme.apply(fontFamily: fontFamily),
      tooltipTheme: const TooltipThemeData(
        decoration: BoxDecoration(
          color: VixeoColors.surfaceHigh,
          borderRadius: BorderRadius.all(Radius.circular(8)),
        ),
        textStyle: TextStyle(color: VixeoColors.textPrimary, fontSize: 16),
      ),
    );
  }
}
