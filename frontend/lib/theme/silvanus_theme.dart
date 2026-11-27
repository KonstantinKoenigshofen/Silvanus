// Legt die gemeinsame visuelle Gestaltung der Flutter-Oberfläche fest.

import 'package:flutter/material.dart';

/// Stellt die Farbpalette und das helle Material-Theme für die App bereit.
class SilvanusTheme {
  /// Beschränkt den Zugriff auf die gemeinsamen Farben und das Theme auf die Klassenebene.
  SilvanusTheme._();

  static const Color forest = Color(0xFF344E41);
  static const Color primary = Color(0xFF3A5A40);
  static const Color sage = Color(0xFFA3B18A);
  static const Color leaf = Color(0xFF588157);
  static const Color stone = Color(0xFFDAD7CD);
  static const Color canvas = Color(0xFFEEEDE6);
  static const Color paper = Color(0xFFFAFAF5);
  static const Color ink = Color(0xFF26332A);
  static const Color muted = Color(0xFF5B655C);

  static final ThemeData light = _buildLight();

  /// Erzeugt das helle Material-Theme für die Silvanus-Oberfläche.
  static ThemeData _buildLight() {
    // main.dart übergibt dieses Theme an MaterialApp. Widgets können die Farben
    // über ihre Rolle abrufen, etwa onSurface für Text auf einer Oberfläche.
    final scheme =
        ColorScheme.fromSeed(
          seedColor: primary,
          brightness: Brightness.light,
        ).copyWith(
          primary: primary,
          onPrimary: paper,
          primaryContainer: sage,
          onPrimaryContainer: ink,
          secondary: sage,
          onSecondary: ink,
          secondaryContainer: stone,
          onSecondaryContainer: ink,
          tertiary: forest,
          onTertiary: paper,
          surface: paper,
          onSurface: ink,
          onSurfaceVariant: muted,
          surfaceContainerHighest: stone,
          outline: muted,
          outlineVariant: stone,
        );
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: canvas,
      canvasColor: canvas,
    );
    return base.copyWith(
      textTheme: base.textTheme.apply(bodyColor: ink, displayColor: ink),
      appBarTheme: const AppBarThemeData(
        backgroundColor: forest,
        foregroundColor: paper,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
      ),
      cardTheme: CardThemeData(
        color: paper,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: stone),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: primary,
          foregroundColor: paper,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: primary,
          side: const BorderSide(color: leaf),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: primary,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: primary,
        foregroundColor: paper,
        elevation: 0,
        focusElevation: 2,
        hoverElevation: 2,
        highlightElevation: 1,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: forest,
        contentTextStyle: const TextStyle(color: paper),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      dividerTheme: const DividerThemeData(color: stone, thickness: 1),
      dialogTheme: DialogThemeData(
        backgroundColor: paper,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
    );
  }
}
