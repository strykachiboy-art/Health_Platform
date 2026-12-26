import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

/// Independent UI gate; neither flag changes backend authorization.
const patientWorkspaceUiStaged =
    bool.fromEnvironment('CLINIC_INTEGRATION_PROFILE') &&
    bool.fromEnvironment('CSP_PATIENT_WORKSPACE_UI_STAGED');

abstract final class PatientWorkspaceColors {
  static const premium = patientWorkspaceUiStaged && premiumWorkspaceThemeStaged;
  static const rail = premium ? PremiumWorkspacePalette.rail : Colors.transparent;
  static const avatar = PremiumWorkspacePalette.avatar;
  static const selectedAvatar = PremiumWorkspacePalette.selectedAvatar;
  static const selectionBorder = PremiumWorkspacePalette.selectionBorder;
  static const canvas = PremiumWorkspaceTokens.legacyCanvas;
  static const panel = PremiumWorkspaceTokens.legacyPanel;
  static const shelf = PremiumWorkspaceTokens.legacyElevated;
  static const selection = PremiumWorkspaceTokens.legacySelection;
  static const rule = PremiumWorkspaceTokens.legacyBorder;
  static const ink = PremiumWorkspaceTokens.legacyInk;
  static const muted = PremiumWorkspaceTokens.legacySecondaryInk;
  static const mint = PremiumWorkspaceTokens.legacyMint;
}

Widget patientWorkspaceTheme(Widget child) {
  if (!patientWorkspaceUiStaged) return child;
  final colors = ColorScheme.fromSeed(
    seedColor: PatientWorkspaceColors.mint,
    brightness: Brightness.dark,
  ).copyWith(
    primary: PatientWorkspaceColors.mint,
    onPrimary: PremiumWorkspaceTokens.legacyOnMint,
    primaryContainer: PatientWorkspaceColors.selection,
    onPrimaryContainer: PatientWorkspaceColors.ink,
    surface: PatientWorkspaceColors.panel,
    surfaceContainerHigh: PatientWorkspaceColors.shelf,
    onSurface: PatientWorkspaceColors.ink,
    onSurfaceVariant: PatientWorkspaceColors.muted,
    outline: PatientWorkspaceColors.rule,
  );
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(8),
    borderSide: const BorderSide(color: PatientWorkspaceColors.rule),
  );
  return workspaceThemeBoundary(
    applyPremiumWorkspaceTheme(ThemeData(
      useMaterial3: true,
      colorScheme: colors,
      scaffoldBackgroundColor: PatientWorkspaceColors.canvas,
      dividerColor: PatientWorkspaceColors.rule,
      appBarTheme: const AppBarTheme(
        backgroundColor: PatientWorkspaceColors.canvas,
        foregroundColor: PatientWorkspaceColors.ink,
        surfaceTintColor: Colors.transparent,
      ),
      cardTheme: CardThemeData(
        color: PatientWorkspaceColors.panel,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(premiumWorkspaceThemeStaged ? PremiumWorkspacePalette.cardRadius : 12),
          side: const BorderSide(color: PatientWorkspaceColors.rule),
        ),
      ),
      textTheme: const TextTheme(
        bodyMedium: TextStyle(fontSize: 14, height: 1.35),
        bodySmall: TextStyle(fontSize: 12, color: PatientWorkspaceColors.muted, height: 1.35),
        titleMedium: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        titleLarge: TextStyle(fontSize: 21, fontWeight: FontWeight.w700),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: PatientWorkspaceColors.panel,
        border: border,
        enabledBorder: border,
        focusedBorder: border.copyWith(
          borderSide: const BorderSide(color: PatientWorkspaceColors.mint),
        ),
      ),
    )),
    child,
  );
}

class PatientWorkspaceEmptySelection extends StatelessWidget {
  const PatientWorkspaceEmptySelection({super.key});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.folder_shared_outlined,
                color: Theme.of(context).colorScheme.primary, size: 42),
            const SizedBox(height: 16),
            Text('Select a patient', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            const Text(
              'Choose an exact patient record from the directory to review the chart.',
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
