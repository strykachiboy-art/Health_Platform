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

// THEME01 is independent of clinical gates. Graphite remains the default.
const ivoryWorkspaceThemeStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_GLOBAL_NAVIGATION_UI_STAGED') &&
    bool.fromEnvironment('CSP_IVORY_WORKSPACE_THEME_STAGED');

/// Device-local appearance for the lifetime of the app, not a session,
/// clinic setting, permission, or clinical record.
class WorkspaceAppearanceScope extends InheritedWidget {
  const WorkspaceAppearanceScope({super.key, required this.ivory,
    required this.onToggle, required super.child});
  final bool ivory;
  final VoidCallback onToggle;
  static WorkspaceAppearanceScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WorkspaceAppearanceScope>();
  @override
  bool updateShouldNotify(WorkspaceAppearanceScope oldWidget) =>
      ivory != oldWidget.ivory || onToggle != oldWidget.onToggle;
}

bool workspaceIvoryActive(BuildContext context) =>
    ivoryWorkspaceThemeStaged &&
    WorkspaceAppearanceScope.maybeOf(context)?.ivory == true;

/// Warm white surfaces, graphite text, and restrained deep sage. No change
/// to the original dark constants, modality pixels, or status meanings.
abstract final class IvoryWorkspacePalette {
  static const canvas = Color(0xFFF3F1E9);
  static const rail = Color(0xFFECEAE2);
  static const panel = Color(0xFFFCFBF7);
  static const elevated = Color(0xFFF0EEE6);
  static const header = Color(0xFFE7E9E0);
  static const selection = Color(0xFFE1ECE3);
  static const selectionBorder = Color(0xFF9CB6A3);
  static const border = Color(0xFFD0D4C9);
  static const divider = Color(0xFFDADDD3);
  static const ink = Color(0xFF24362F);
  static const muted = Color(0xFF53635B);
  static const secondaryInk = Color(0xFF475B51);
  static const mint = Color(0xFF28634E);
  static const onMint = Color(0xFFFFFFFF);
  static const mintInk = Color(0xFF20543F);
  static const input = Color(0xFFF8F7F1);
  static const inputBorder = Color(0xFFA6B0A4);
  static const focus = Color(0xFF28634E);
  static const avatar = Color(0xFFE0E5DB);
  static const selectedAvatar = Color(0xFFCDE0D2);
}

/// Exact mapping of known presentation tones, not a color filter. Diagnostic
/// image pixels, camera surfaces, and unrecognized colors are not transformed.
Color _ivoryTone(Color color) => switch (color.toARGB32()) {
  0xFF171C20 || 0xFF0A1111 || 0xFF081310 => IvoryWorkspacePalette.canvas,
  0xFF1C2328 => IvoryWorkspacePalette.rail,
  0xFF20272C || 0xFF121B1B || 0xFF0D1A18 => IvoryWorkspacePalette.panel,
  0xFF252D32 || 0xFF172120 || 0xFF101F1C => IvoryWorkspacePalette.elevated,
  0xFF293238 => IvoryWorkspacePalette.header,
  0xFF26332F || 0xFF1A2927 || 0xFF183E34 => IvoryWorkspacePalette.selection,
  0xFF394D45 => IvoryWorkspacePalette.selectionBorder,
  0xFF354047 || 0xFF2B3938 || 0xFF40504E || 0xFF29443E => IvoryWorkspacePalette.border,
  0xFF333D43 => IvoryWorkspacePalette.divider,
  0xFFE7EDEF || 0xFFEAF0EE || 0xFFE0F0EA => IvoryWorkspacePalette.ink,
  0xFF9AA9AF || 0xFF73938A => IvoryWorkspacePalette.muted,
  0xFFAAB8BD || 0xFFAAB9B6 || 0xFF97D6C4 || 0xFFA0B9B0 => IvoryWorkspacePalette.secondaryInk,
  0xFF8FD9BD || 0xFF39C79F || 0xFF30D3A9 => IvoryWorkspacePalette.mint,
  0xFF14221E || 0xFF06251C => IvoryWorkspacePalette.onMint,
  0xFFB9EBD6 || 0xFFD5FFF0 => IvoryWorkspacePalette.mintInk,
  0xFF171E22 => IvoryWorkspacePalette.input,
  0xFF3A454B => IvoryWorkspacePalette.inputBorder,
  0xFF83CDB2 => IvoryWorkspacePalette.focus,
  0xFF2C363B => IvoryWorkspacePalette.avatar,
  0xFF31483F => IvoryWorkspacePalette.selectedAvatar,
  // Status colors retain red, amber, blue, neutral, and green associations.
  0xFFF3A5A5 || 0xFFF49A96 || 0xFFE4AAAA || 0xFFFFB4AB || 0xFFFFB4B9 =>
    const Color(0xFF9C353A),
  0xFFE5C17C || 0xFFF3C080 || 0xFFFFD69E || 0xFFE4C28A || 0xFFDDBB8B || 0xFFD7B47C =>
    const Color(0xFF79500F),
  0xFFE9B08A => const Color(0xFF91491E),
  0xFF94B8E6 || 0xFF9AAFC0 => const Color(0xFF3B5D85),
  0xFF899893 => const Color(0xFF53635B),
  0xFF35272B => const Color(0xFFF8E8E7),
  0xFF302B24 => const Color(0xFFF7EEDB),
  _ => color,
};

Color workspaceTone(BuildContext context, Color graphite) =>
    workspaceIvoryActive(context) ? _ivoryTone(graphite) : graphite;

/// Use the palette only where appearance was explicitly chosen. A legacy
/// Light ThemeData passed by tests or old navigation is not an ivory request.
ThemeData ivoryWorkspaceTheme(ThemeData reference) {
  final scheme = ColorScheme.fromSeed(
    seedColor: IvoryWorkspacePalette.mint,
    brightness: Brightness.light,
  ).copyWith(
    primary: IvoryWorkspacePalette.mint, onPrimary: IvoryWorkspacePalette.onMint,
    primaryContainer: IvoryWorkspacePalette.selection,
    onPrimaryContainer: IvoryWorkspacePalette.mintInk,
    secondary: IvoryWorkspacePalette.secondaryInk,
    onSecondary: IvoryWorkspacePalette.onMint,
    secondaryContainer: IvoryWorkspacePalette.header,
    onSecondaryContainer: IvoryWorkspacePalette.ink,
    surface: IvoryWorkspacePalette.panel, onSurface: IvoryWorkspacePalette.ink,
    onSurfaceVariant: IvoryWorkspacePalette.secondaryInk,
    surfaceContainerLowest: IvoryWorkspacePalette.panel,
    surfaceContainerLow: IvoryWorkspacePalette.canvas,
    surfaceContainer: IvoryWorkspacePalette.rail,
    surfaceContainerHigh: IvoryWorkspacePalette.elevated,
    surfaceContainerHighest: IvoryWorkspacePalette.header,
    outline: IvoryWorkspacePalette.muted, outlineVariant: IvoryWorkspacePalette.border,
    surfaceTint: Colors.transparent,
    error: const Color(0xFF9C353A), onError: Colors.white,
    errorContainer: const Color(0xFFF8E8E7), onErrorContainer: const Color(0xFF761F25),
  );
  const border = OutlineInputBorder(
    borderRadius: BorderRadius.all(Radius.circular(PremiumWorkspacePalette.controlRadius)),
    borderSide: BorderSide(color: IvoryWorkspacePalette.inputBorder),
  );
  final light = ThemeData(
    useMaterial3: reference.useMaterial3,
    platform: reference.platform,
    visualDensity: reference.visualDensity,
    colorScheme: scheme,
    scaffoldBackgroundColor: IvoryWorkspacePalette.canvas,
    canvasColor: IvoryWorkspacePalette.rail,
    dividerColor: IvoryWorkspacePalette.divider,
    textTheme: reference.textTheme.apply(
      bodyColor: IvoryWorkspacePalette.ink,
      displayColor: IvoryWorkspacePalette.ink,
    ).copyWith(bodySmall: reference.textTheme.bodySmall?.copyWith(color: IvoryWorkspacePalette.muted)),
    inputDecorationTheme: reference.inputDecorationTheme.copyWith(
      filled: true, fillColor: IvoryWorkspacePalette.input,
      hintStyle: reference.inputDecorationTheme.hintStyle?.copyWith(color: IvoryWorkspacePalette.muted),
      labelStyle: reference.inputDecorationTheme.labelStyle?.copyWith(color: IvoryWorkspacePalette.secondaryInk),
      border: border, enabledBorder: border,
      focusedBorder: border.copyWith(borderSide: const BorderSide(color: IvoryWorkspacePalette.focus, width: 2)),
      errorBorder: border.copyWith(borderSide: const BorderSide(color: Color(0xFF9C353A))),
      focusedErrorBorder: border.copyWith(borderSide: const BorderSide(color: Color(0xFF9C353A), width: 2)),
    ),
    appBarTheme: reference.appBarTheme.copyWith(
      backgroundColor: IvoryWorkspacePalette.rail, foregroundColor: IvoryWorkspacePalette.ink,
      elevation: 0, surfaceTintColor: Colors.transparent,
    ),
    cardTheme: reference.cardTheme.copyWith(
      color: IvoryWorkspacePalette.panel, elevation: 0, surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(PremiumWorkspacePalette.cardRadius)),
        side: BorderSide(color: IvoryWorkspacePalette.border),
      ),
    ),
    dividerTheme: reference.dividerTheme.copyWith(color: IvoryWorkspacePalette.divider),
    dataTableTheme: reference.dataTableTheme.copyWith(
      headingRowColor: const WidgetStatePropertyAll(IvoryWorkspacePalette.header),
      dividerThickness: 1,
    ),
  );
  // Preserve explicitly chosen density, padding, shapes, and disabled policy.
  // Styles with no overrides fall back to the light Material color scheme.
  ButtonStyle? buttons(ButtonStyle? style) {
    if (style == null) return null;
    WidgetStateProperty<Color?>? colors(WidgetStateProperty<Color?>? source) =>
      source == null ? null : WidgetStateProperty.resolveWith((states) {
        final value = source.resolve(states);
        return value == null ? null : _ivoryTone(value);
      });
    final side = style.side;
    return style.copyWith(
      foregroundColor: colors(style.foregroundColor), backgroundColor: colors(style.backgroundColor),
      overlayColor: colors(style.overlayColor), iconColor: colors(style.iconColor),
      side: side == null ? null : WidgetStateProperty.resolveWith((states) {
        final original = side.resolve(states);
        if (original == null) {
          return null;
        }
        return original.copyWith(color: _ivoryTone(original.color));
      }),
    );
  }
  return light.copyWith(
    filledButtonTheme: FilledButtonThemeData(style: buttons(reference.filledButtonTheme.style)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: buttons(reference.outlinedButtonTheme.style)),
    textButtonTheme: TextButtonThemeData(style: buttons(reference.textButtonTheme.style)),
    elevatedButtonTheme: ElevatedButtonThemeData(style: buttons(reference.elevatedButtonTheme.style)),
    iconButtonTheme: IconButtonThemeData(style: buttons(reference.iconButtonTheme.style)),
  );
}

/// Resolve a forced-dark workspace boundary against the explicit app choice.
/// Do not recreate routers, session stores, or route children when toggled.
ThemeData workspaceThemeFor(BuildContext context, ThemeData graphite) =>
    workspaceIvoryActive(context) ? ivoryWorkspaceTheme(graphite) : graphite;

Widget workspaceThemeBoundary(ThemeData graphite, Widget child) {
  if (!ivoryWorkspaceThemeStaged) return Theme(data: graphite, child: child);
  return Builder(builder: (context) =>
    Theme(data: workspaceThemeFor(context, graphite), child: child));
}

class WorkspaceAppearanceButton extends StatelessWidget {
  const WorkspaceAppearanceButton({super.key});
  @override
  Widget build(BuildContext context) {
    if (!ivoryWorkspaceThemeStaged) return const SizedBox.shrink();
    final scope = WorkspaceAppearanceScope.maybeOf(context);
    if (scope == null) return const SizedBox.shrink();
    return IconButton(
      key: const ValueKey('csp-theme-toggle'),
      tooltip: scope.ivory ? 'Switch to graphite mode' : 'Switch to ivory mode',
      onPressed: scope.onToggle,
      icon: Icon(scope.ivory ? Icons.dark_mode_outlined : Icons.light_mode_outlined),
    );
  }
}
