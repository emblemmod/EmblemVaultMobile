import 'package:material_ui/material_ui.dart';

/// Semantic colors and gradients that extend the base Material 3 [ColorScheme]
/// for high-contrast Light and Dark vault surfaces.
@immutable
class VaultPalette extends ThemeExtension<VaultPalette> {
  const VaultPalette({
    required this.heroGradient,
    required this.brandGradient,
    required this.favoriteAccent,
    required this.favoriteContainer,
    required this.onFavoriteContainer,
    required this.securityAccent,
    required this.securityContainer,
    required this.onSecurityContainer,
    required this.cardBorder,
    required this.heroShadow,
    required this.pdfColor,
    required this.imageColor,
    required this.archiveColor,
    required this.docColor,
  });

  final List<Color> heroGradient;
  final List<Color> brandGradient;
  final Color favoriteAccent;
  final Color favoriteContainer;
  final Color onFavoriteContainer;
  final Color securityAccent;
  final Color securityContainer;
  final Color onSecurityContainer;
  final Color cardBorder;
  final Color heroShadow;
  final Color pdfColor;
  final Color imageColor;
  final Color archiveColor;
  final Color docColor;

  static const light = VaultPalette(
    heroGradient: [
      Color(0xFF172554),
      Color(0xFF1D4ED8),
      Color(0xFF0F766E),
    ],
    brandGradient: [Color(0xFF1D4ED8), Color(0xFF0EA5A4)],
    favoriteAccent: Color(0xFFD97706),
    favoriteContainer: Color(0xFFFEF3C7),
    onFavoriteContainer: Color(0xFF78350F),
    securityAccent: Color(0xFF0F766E),
    securityContainer: Color(0xFFCCFBF1),
    onSecurityContainer: Color(0xFF115E59),
    cardBorder: Color(0xFFD5E0EE),
    heroShadow: Color(0x381D4ED8),
    pdfColor: Color(0xFFDC2626),
    imageColor: Color(0xFF7C3AED),
    archiveColor: Color(0xFFD97706),
    docColor: Color(0xFF0284C7),
  );

  static const dark = VaultPalette(
    heroGradient: [
      Color(0xFF0F1D42),
      Color(0xFF1E40AF),
      Color(0xFF0F766E),
    ],
    brandGradient: [Color(0xFF3B82F6), Color(0xFF14B8A6)],
    favoriteAccent: Color(0xFFFBBF24),
    favoriteContainer: Color(0xFF3B2606),
    onFavoriteContainer: Color(0xFFFDE68A),
    securityAccent: Color(0xFF2DD4BF),
    securityContainer: Color(0xFF0E3A38),
    onSecurityContainer: Color(0xFF99F6E4),
    cardBorder: Color(0xFF243454),
    heroShadow: Color(0x52000000),
    pdfColor: Color(0xFFF87171),
    imageColor: Color(0xFFA78BFA),
    archiveColor: Color(0xFFFBBF24),
    docColor: Color(0xFF38BDF8),
  );

  static VaultPalette of(BuildContext context) {
    final ext = Theme.of(context).extension<VaultPalette>();
    if (ext != null) return ext;
    return Theme.of(context).brightness == Brightness.dark ? dark : light;
  }

  @override
  VaultPalette copyWith({
    List<Color>? heroGradient,
    List<Color>? brandGradient,
    Color? favoriteAccent,
    Color? favoriteContainer,
    Color? onFavoriteContainer,
    Color? securityAccent,
    Color? securityContainer,
    Color? onSecurityContainer,
    Color? cardBorder,
    Color? heroShadow,
    Color? pdfColor,
    Color? imageColor,
    Color? archiveColor,
    Color? docColor,
  }) {
    return VaultPalette(
      heroGradient: heroGradient ?? this.heroGradient,
      brandGradient: brandGradient ?? this.brandGradient,
      favoriteAccent: favoriteAccent ?? this.favoriteAccent,
      favoriteContainer: favoriteContainer ?? this.favoriteContainer,
      onFavoriteContainer: onFavoriteContainer ?? this.onFavoriteContainer,
      securityAccent: securityAccent ?? this.securityAccent,
      securityContainer: securityContainer ?? this.securityContainer,
      onSecurityContainer: onSecurityContainer ?? this.onSecurityContainer,
      cardBorder: cardBorder ?? this.cardBorder,
      heroShadow: heroShadow ?? this.heroShadow,
      pdfColor: pdfColor ?? this.pdfColor,
      imageColor: imageColor ?? this.imageColor,
      archiveColor: archiveColor ?? this.archiveColor,
      docColor: docColor ?? this.docColor,
    );
  }

  @override
  VaultPalette lerp(covariant ThemeExtension<VaultPalette>? other, double t) {
    if (other is! VaultPalette) return this;
    return VaultPalette(
      heroGradient: [
        for (var i = 0; i < heroGradient.length; i++)
          Color.lerp(heroGradient[i], other.heroGradient[i], t)!,
      ],
      brandGradient: [
        for (var i = 0; i < brandGradient.length; i++)
          Color.lerp(brandGradient[i], other.brandGradient[i], t)!,
      ],
      favoriteAccent: Color.lerp(favoriteAccent, other.favoriteAccent, t)!,
      favoriteContainer: Color.lerp(
        favoriteContainer,
        other.favoriteContainer,
        t,
      )!,
      onFavoriteContainer: Color.lerp(
        onFavoriteContainer,
        other.onFavoriteContainer,
        t,
      )!,
      securityAccent: Color.lerp(securityAccent, other.securityAccent, t)!,
      securityContainer: Color.lerp(
        securityContainer,
        other.securityContainer,
        t,
      )!,
      onSecurityContainer: Color.lerp(
        onSecurityContainer,
        other.onSecurityContainer,
        t,
      )!,
      cardBorder: Color.lerp(cardBorder, other.cardBorder, t)!,
      heroShadow: Color.lerp(heroShadow, other.heroShadow, t)!,
      pdfColor: Color.lerp(pdfColor, other.pdfColor, t)!,
      imageColor: Color.lerp(imageColor, other.imageColor, t)!,
      archiveColor: Color.lerp(archiveColor, other.archiveColor, t)!,
      docColor: Color.lerp(docColor, other.docColor, t)!,
    );
  }
}

const ColorScheme vaultLightColorScheme = ColorScheme(
  brightness: Brightness.light,
  primary: Color(0xFF1D4ED8),
  onPrimary: Color(0xFFFFFFFF),
  primaryContainer: Color(0xFFDBEAFE),
  onPrimaryContainer: Color(0xFF1E3A8A),
  secondary: Color(0xFF0F766E),
  onSecondary: Color(0xFFFFFFFF),
  secondaryContainer: Color(0xFFCCFBF1),
  onSecondaryContainer: Color(0xFF115E59),
  tertiary: Color(0xFFB45309),
  onTertiary: Color(0xFFFFFFFF),
  tertiaryContainer: Color(0xFFFEF3C7),
  onTertiaryContainer: Color(0xFF78350F),
  error: Color(0xFFDC2626),
  onError: Color(0xFFFFFFFF),
  errorContainer: Color(0xFFFEE2E2),
  onErrorContainer: Color(0xFF991B1B),
  surface: Color(0xFFFFFFFF),
  onSurface: Color(0xFF0B1324),
  surfaceDim: Color(0xFFE2E8F0),
  surfaceBright: Color(0xFFFFFFFF),
  surfaceContainerLowest: Color(0xFFFFFFFF),
  surfaceContainerLow: Color(0xFFFFFFFF),
  surfaceContainer: Color(0xFFF8FAFD),
  surfaceContainerHigh: Color(0xFFEEF3FA),
  surfaceContainerHighest: Color(0xFFE6EEF8),
  onSurfaceVariant: Color(0xFF475569),
  outline: Color(0xFF94A3B8),
  outlineVariant: Color(0xFFD5E0EE),
  shadow: Color(0xFF0F172A),
  scrim: Color(0xFF0F172A),
  inverseSurface: Color(0xFF0F172A),
  onInverseSurface: Color(0xFFF8FAFC),
  inversePrimary: Color(0xFF93C5FD),
  surfaceTint: Color(0xFF1D4ED8),
);

const ColorScheme vaultDarkColorScheme = ColorScheme(
  brightness: Brightness.dark,
  primary: Color(0xFF60A5FA),
  onPrimary: Color(0xFF06152E),
  primaryContainer: Color(0xFF172E59),
  onPrimaryContainer: Color(0xFFBFDBFE),
  secondary: Color(0xFF2DD4BF),
  onSecondary: Color(0xFF042F2E),
  secondaryContainer: Color(0xFF0E3A38),
  onSecondaryContainer: Color(0xFF99F6E4),
  tertiary: Color(0xFFFBBF24),
  onTertiary: Color(0xFF291800),
  tertiaryContainer: Color(0xFF3B2606),
  onTertiaryContainer: Color(0xFFFDE68A),
  error: Color(0xFFF87171),
  onError: Color(0xFF3B0A0A),
  errorContainer: Color(0xFF451218),
  onErrorContainer: Color(0xFFFECACA),
  surface: Color(0xFF0E1628),
  onSurface: Color(0xFFF1F5F9),
  surfaceDim: Color(0xFF070C17),
  surfaceBright: Color(0xFF1E2B45),
  surfaceContainerLowest: Color(0xFF070C17),
  surfaceContainerLow: Color(0xFF111C33),
  surfaceContainer: Color(0xFF0D1526),
  surfaceContainerHigh: Color(0xFF172542),
  surfaceContainerHighest: Color(0xFF1C2C4D),
  onSurfaceVariant: Color(0xFF94A3B8),
  outline: Color(0xFF475569),
  outlineVariant: Color(0xFF243454),
  shadow: Color(0xFF000000),
  scrim: Color(0xFF000000),
  inverseSurface: Color(0xFFF1F5F9),
  onInverseSurface: Color(0xFF0F172A),
  inversePrimary: Color(0xFF1D4ED8),
  surfaceTint: Color(0xFF60A5FA),
);

ThemeData buildVaultTheme(Brightness brightness) {
  final isDark = brightness == Brightness.dark;
  final scheme = isDark ? vaultDarkColorScheme : vaultLightColorScheme;
  final palette = isDark ? VaultPalette.dark : VaultPalette.light;
  final scaffoldBg = isDark ? const Color(0xFF070C17) : const Color(0xFFF1F5FA);

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: scaffoldBg,
    extensions: [palette],
    appBarTheme: AppBarTheme(
      backgroundColor: scaffoldBg,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleTextStyle: TextStyle(
        color: scheme.onSurface,
        fontSize: 20,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.3,
      ),
    ),
    cardTheme: CardThemeData(
      color: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: palette.cardBorder),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      elevation: 16,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: palette.cardBorder),
      ),
      titleTextStyle: TextStyle(
        color: scheme.onSurface,
        fontSize: 20,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.2,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerHigh,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      labelStyle: TextStyle(
        color: scheme.onSurfaceVariant,
        fontWeight: FontWeight.w500,
      ),
      hintStyle: TextStyle(color: scheme.onSurfaceVariant.withValues(alpha: .8)),
      prefixIconColor: scheme.onSurfaceVariant,
      suffixIconColor: scheme.onSurfaceVariant,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: palette.cardBorder, width: 1.2),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: palette.cardBorder, width: 1.2),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: scheme.primary, width: 2),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: scheme.error, width: 1.5),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        minimumSize: const Size(48, 50),
        elevation: 0,
        textStyle: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.1,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: scheme.primary,
        backgroundColor: scheme.primary.withValues(alpha: isDark ? .08 : .04),
        minimumSize: const Size(48, 50),
        side: BorderSide(
          color: scheme.primary.withValues(alpha: isDark ? .55 : .45),
          width: 1.5,
        ),
        textStyle: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: scheme.primary,
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: scheme.primary,
      foregroundColor: scheme.onPrimary,
      elevation: 4,
      highlightElevation: 6,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      extendedTextStyle: const TextStyle(
        fontWeight: FontWeight.w700,
        fontSize: 15,
      ),
    ),
    dividerTheme: DividerThemeData(
      color: palette.cardBorder,
      thickness: 1,
      space: 1,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surfaceContainer,
      surfaceTintColor: Colors.transparent,
      height: 72,
      indicatorColor: scheme.primaryContainer,
      indicatorShape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
      ),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          color: selected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
          size: 24,
        );
      }),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          color: selected ? scheme.primary : scheme.onSurfaceVariant,
          fontSize: 12,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        );
      }),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      elevation: 12,
      shadowColor: scheme.shadow.withValues(alpha: isDark ? .55 : .18),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: palette.cardBorder),
      ),
      menuPadding: const EdgeInsets.symmetric(vertical: 8),
      textStyle: TextStyle(
        color: scheme.onSurface,
        fontSize: 15,
        fontWeight: FontWeight.w600,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: isDark
          ? const Color(0xFF1E293B)
          : const Color(0xFF0F172A),
      contentTextStyle: const TextStyle(
        color: Color(0xFFF8FAFC),
        fontSize: 14,
        fontWeight: FontWeight.w500,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: isDark ? const Color(0xFF334155) : Colors.transparent,
        ),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return scheme.onPrimary;
        return scheme.onSurfaceVariant;
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return scheme.primary;
        return scheme.surfaceContainerHighest;
      }),
      trackOutlineColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return Colors.transparent;
        return palette.cardBorder;
      }),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: scheme.primary,
      linearTrackColor: scheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(8),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: scheme.onSurfaceVariant,
      titleTextStyle: TextStyle(
        color: scheme.onSurface,
        fontSize: 15.5,
        fontWeight: FontWeight.w600,
      ),
      subtitleTextStyle: TextStyle(
        color: scheme.onSurfaceVariant,
        fontSize: 13.5,
      ),
    ),
  );
}
