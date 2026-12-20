import 'package:flutter/material.dart';

/// Subordinate presentation gate: does not grant route or clinical authority.
const premiumWorkspaceThemeStaged =
    bool.fromEnvironment('CLINIC_INTEGRATION_PROFILE') &&
    bool.fromEnvironment('CSP_PREMIUM_WORKSPACE_THEME_STAGED');

/// Exact dark tokens from the approved patient-directory export, globals.css.
/// Clinical severity and modality-specific colors are deliberately not here.
abstract final class PremiumWorkspacePalette {
  static const canvas = Color(0xFF171C20);
  static const rail = Color(0xFF1C2328);
  static const panel = Color(0xFF20272C);
  static const elevated = Color(0xFF252D32);
  static const header = Color(0xFF293238);
  static const selection = Color(0xFF26332F);
  static const selectionBorder = Color(0xFF394D45);
  static const border = Color(0xFF354047);
  static const divider = Color(0xFF333D43);
  static const ink = Color(0xFFE7EDEF);
  static const muted = Color(0xFF9AA9AF);
  static const secondaryInk = Color(0xFFAAB8BD);
  static const mint = Color(0xFF8FD9BD);
  static const onMint = Color(0xFF14221E);
  static const mintInk = Color(0xFFB9EBD6);
  static const input = Color(0xFF171E22);
  static const inputBorder = Color(0xFF3A454B);
  static const focus = Color(0xFF83CDB2);
  static const avatar = Color(0xFF2C363B);
  static const selectedAvatar = Color(0xFF31483F);
  static const cardRadius = 8.0;
  static const controlRadius = 6.0;
}

/// Shared staged theme. Retains the caller's error semantics, typography,
/// minimum control sizes, visual density, and disabled-state styles.
ColorScheme premiumWorkspaceColorScheme(ColorScheme base) {
  if (!premiumWorkspaceThemeStaged || base.brightness != Brightness.dark) {
    return base;
  }
  return base.copyWith(
    primary: PremiumWorkspacePalette.mint,
    onPrimary: PremiumWorkspacePalette.onMint,
    primaryContainer: PremiumWorkspacePalette.selection,
    onPrimaryContainer: PremiumWorkspacePalette.mintInk,
    secondary: PremiumWorkspacePalette.secondaryInk,
    onSecondary: PremiumWorkspacePalette.canvas,
    secondaryContainer: PremiumWorkspacePalette.header,
    onSecondaryContainer: PremiumWorkspacePalette.ink,
    surface: PremiumWorkspacePalette.panel,
    onSurface: PremiumWorkspacePalette.ink,
    onSurfaceVariant: PremiumWorkspacePalette.secondaryInk,
    surfaceContainerLowest: PremiumWorkspacePalette.canvas,
    surfaceContainerLow: PremiumWorkspacePalette.rail,
    surfaceContainer: PremiumWorkspacePalette.panel,
    surfaceContainerHigh: PremiumWorkspacePalette.elevated,
    surfaceContainerHighest: PremiumWorkspacePalette.header,
    outline: PremiumWorkspacePalette.muted,
    outlineVariant: PremiumWorkspacePalette.border,
    surfaceTint: Colors.transparent,
  );
}

/// Apply only inside the existing staged workspace's own theme boundary.
ThemeData applyPremiumWorkspaceTheme(ThemeData base) {
  if (!premiumWorkspaceThemeStaged || base.brightness != Brightness.dark) {
    return base;
  }
  const inputBorder = OutlineInputBorder(
    borderRadius: BorderRadius.all(Radius.circular(PremiumWorkspacePalette.controlRadius)),
    borderSide: BorderSide(color: PremiumWorkspacePalette.inputBorder),
  );
  const cardShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(PremiumWorkspacePalette.cardRadius)),
    side: BorderSide(color: PremiumWorkspacePalette.border),
  );
  return base.copyWith(
    colorScheme: premiumWorkspaceColorScheme(base.colorScheme),
    scaffoldBackgroundColor: PremiumWorkspacePalette.canvas,
    canvasColor: PremiumWorkspacePalette.rail,
    dividerColor: PremiumWorkspacePalette.divider,
    dividerTheme: base.dividerTheme.copyWith(
      color: PremiumWorkspacePalette.divider,
    ),
    appBarTheme: base.appBarTheme.copyWith(
      backgroundColor: PremiumWorkspacePalette.rail,
      foregroundColor: PremiumWorkspacePalette.ink,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
    ),
    cardTheme: base.cardTheme.copyWith(
      color: PremiumWorkspacePalette.panel,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      shape: cardShape,
    ),
    inputDecorationTheme: base.inputDecorationTheme.copyWith(
      filled: true,
      fillColor: PremiumWorkspacePalette.input,
      border: inputBorder,
      enabledBorder: inputBorder,
      focusedBorder: inputBorder.copyWith(
        borderSide: const BorderSide(color: PremiumWorkspacePalette.focus, width: 2),
      ),
    ),
    dataTableTheme: base.dataTableTheme.copyWith(
      headingRowColor: const WidgetStatePropertyAll(PremiumWorkspacePalette.header),
      dividerThickness: 1,
    ),
  );
}

/// Compile-time adapters keep the exact pre-UI08 colors when the gate is off.
abstract final class PremiumWorkspaceTokens {
  static const legacyOnMint = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.onMint : Color(0xFF0A1111);
  static const legacyCanvas = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.canvas : Color(0xFF0A1111);
  static const legacyPanel = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.panel : Color(0xFF121B1B);
  static const legacyElevated = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.elevated : Color(0xFF172120);
  static const legacySelection = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.selection : Color(0xFF1A2927);
  static const legacyBorder = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.border : Color(0xFF2B3938);
  static const legacyInk = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.ink : Color(0xFFEAF0EE);
  static const legacySecondaryInk = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.secondaryInk : Color(0xFFAAB9B6);
  static const legacyMint = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.mint : Color(0xFF39C79F);
  static const legacyStrongBorder = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.border : Color(0xFF40504E);
  static const radCanvas = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.canvas : Color(0xFF081310);
  static const radPanel = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.panel : Color(0xFF0D1A18);
  static const radBorder = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.border : Color(0xFF29443E);
  static const radMint = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.mint : Color(0xFF30D3A9);
  static const radOnMint = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.onMint : Color(0xFF06251C);
  static const radSecondaryInk = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.secondaryInk : Color(0xFF97D6C4);
  static const radInk = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.ink : Color(0xFFE0F0EA);
  static const radMutedText = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.secondaryInk : Color(0xFFA0B9B0);
  static const radMuted = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.muted : Color(0xFF73938A);
  static const radSelection = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.selection : Color(0xFF183E34);
  static const radMintInk = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.mintInk : Color(0xFFD5FFF0);
  static const radIdleSurface = premiumWorkspaceThemeStaged
      ? PremiumWorkspacePalette.elevated : Color(0xFF101F1C);
}
