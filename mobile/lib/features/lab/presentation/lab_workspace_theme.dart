import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

const laboratoryWorkspaceUiStaged =
    bool.fromEnvironment('CLINIC_INTEGRATION_PROFILE') &&
    bool.fromEnvironment('CSP_LABORATORY_WORKSPACE_UI_STAGED');

ThemeData laboratoryWorkspaceTheme() => applyPremiumWorkspaceTheme(ThemeData(
  useMaterial3: true,
  brightness: Brightness.dark,
  scaffoldBackgroundColor: PremiumWorkspaceTokens.legacyCanvas,
  colorScheme: const ColorScheme.dark(
    primary: PremiumWorkspaceTokens.legacyMint, onPrimary: PremiumWorkspaceTokens.legacyOnMint, surface: PremiumWorkspaceTokens.legacyPanel,
    onSurface: PremiumWorkspaceTokens.legacyInk, outline: PremiumWorkspaceTokens.legacyBorder, error: Color(0xFFF49A96),
  ),
  dividerColor: PremiumWorkspaceTokens.legacyBorder,
  inputDecorationTheme: InputDecorationTheme(
    filled: true, fillColor: PremiumWorkspaceTokens.legacyElevated, isDense: true,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: const BorderSide(color: PremiumWorkspaceTokens.legacyBorder),
    ),
  ),
));

