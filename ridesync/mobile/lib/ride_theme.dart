// Shared colors and geometry for both system appearances.
import 'package:material_ui/material_ui.dart';

ThemeData rideTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  const amber = Color(0xFFF4B655);
  const ink = Color(0xFF18231F);
  const fog = Color(0xFFF6F7F3);
  const night = Color(0xFF111917);
  final background = dark ? night : fog;
  final surface = dark ? const Color(0xFF1C2724) : const Color(0xFFFFFFFF);
  final text = dark ? fog : ink;
  final muted = dark ? const Color(0xFFAFBFB7) : const Color(0xFF52665B);
  final line = dark ? const Color(0xFF43554E) : const Color(0xFFD3DBD6);
  final contrast = dark ? amber : const Color(0xFF845113);
  final colors =
      ColorScheme.fromSeed(
        seedColor: const Color(0xFF50685A),
        brightness: brightness,
      ).copyWith(
        primary: contrast,
        onPrimary: dark ? ink : fog,
        secondary: muted,
        onSecondary: background,
        tertiary: amber,
        onTertiary: ink,
        surface: surface,
        onSurface: text,
        onSurfaceVariant: muted,
        outline: dark ? const Color(0xFF82958C) : const Color(0xFF73837A),
        outlineVariant: line,
        surfaceContainerHighest: dark
            ? const Color(0xFF283832)
            : const Color(0xFFE6ECE7),
        surfaceTint: const Color(0x00000000),
      );
  final base = ThemeData(useMaterial3: true, colorScheme: colors);
  final type = base.textTheme
      .apply(bodyColor: text, displayColor: text)
      .copyWith(
        headlineMedium: TextStyle(
          color: text,
          fontSize: 28,
          height: 1.15,
          fontWeight: FontWeight.w700,
          letterSpacing: -.8,
        ),
        headlineSmall: TextStyle(
          color: text,
          fontSize: 24,
          height: 1.2,
          fontWeight: FontWeight.w700,
          letterSpacing: -.6,
        ),
        titleLarge: TextStyle(
          color: text,
          fontSize: 23,
          height: 1.2,
          fontWeight: FontWeight.w600,
          letterSpacing: -.5,
        ),
        titleMedium: TextStyle(
          color: text,
          fontSize: 19,
          fontWeight: FontWeight.w600,
          height: 1.28,
        ),
        titleSmall: TextStyle(
          color: text,
          fontSize: 16,
          fontWeight: FontWeight.w600,
          height: 1.35,
        ),
        bodyLarge: TextStyle(color: text, fontSize: 16, height: 1.4),
        bodyMedium: TextStyle(color: text, fontSize: 16, height: 1.4),
        bodySmall: TextStyle(color: muted, fontSize: 14, height: 1.4),
      )
      .apply(fontFamily: base.textTheme.bodyMedium?.fontFamily);
  final buttonText = type.titleSmall!.copyWith(letterSpacing: 0);
  const tap = Size(48, 48);
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(18));
  return base.copyWith(
    scaffoldBackgroundColor: background,
    textTheme: type,
    dividerColor: line,
    dividerTheme: DividerThemeData(color: line, space: 1),
    appBarTheme: AppBarTheme(
      centerTitle: false,
      backgroundColor: background,
      foregroundColor: text,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleTextStyle: type.titleMedium,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: surface,
      dragHandleColor: line,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: amber,
        foregroundColor: ink,
        disabledBackgroundColor: colors.surfaceContainerHighest,
        disabledForegroundColor: muted,
        minimumSize: tap,
        textStyle: buttonText,
        shape: shape,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: tap,
        foregroundColor: text,
        side: BorderSide(color: colors.outline),
        textStyle: buttonText,
        shape: shape,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: tap,
        foregroundColor: text,
        textStyle: buttonText,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: surface,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: colors.outline),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: contrast, width: 2),
      ),
    ),
    sliderTheme: SliderThemeData(
      inactiveTrackColor: line,
      activeTrackColor: contrast,
      thumbColor: contrast,
    ),
  );
}
