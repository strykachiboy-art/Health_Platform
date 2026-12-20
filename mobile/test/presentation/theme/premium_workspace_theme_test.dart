import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('approved reference tokens and readable foreground contrast', () {
    expect(PremiumWorkspacePalette.canvas, const Color(0xFF171C20));
    expect(PremiumWorkspacePalette.rail, const Color(0xFF1C2328));
    expect(PremiumWorkspacePalette.panel, const Color(0xFF20272C));
    expect(PremiumWorkspacePalette.elevated, const Color(0xFF252D32));
    expect(PremiumWorkspacePalette.header, const Color(0xFF293238));
    expect(PremiumWorkspacePalette.selection, const Color(0xFF26332F));
    expect(PremiumWorkspacePalette.selectionBorder, const Color(0xFF394D45));
    expect(PremiumWorkspacePalette.border, const Color(0xFF354047));
    expect(PremiumWorkspacePalette.divider, const Color(0xFF333D43));
    expect(PremiumWorkspacePalette.mint, const Color(0xFF8FD9BD));
    expect(PremiumWorkspacePalette.ink, const Color(0xFFE7EDEF));
    expect(PremiumWorkspacePalette.mintInk, const Color(0xFFB9EBD6));
    expect(PremiumWorkspacePalette.input, const Color(0xFF171E22));
    expect(PremiumWorkspacePalette.inputBorder, const Color(0xFF3A454B));
    expect(PremiumWorkspacePalette.focus, const Color(0xFF83CDB2));
    double contrast(Color lighter, Color darker) =>
        (lighter.computeLuminance() + .05) / (darker.computeLuminance() + .05);
    for (final surface in [
      PremiumWorkspacePalette.canvas, PremiumWorkspacePalette.rail,
      PremiumWorkspacePalette.panel, PremiumWorkspacePalette.elevated,
      PremiumWorkspacePalette.header, PremiumWorkspacePalette.selection,
    ]) {
      expect(contrast(PremiumWorkspacePalette.ink, surface), greaterThan(7));
      expect(contrast(PremiumWorkspacePalette.secondaryInk, surface), greaterThan(4.5));
      expect(contrast(PremiumWorkspacePalette.mintInk, surface), greaterThan(4.5));
    }
    expect(contrast(PremiumWorkspacePalette.mint, PremiumWorkspacePalette.onMint),
        greaterThan(7));
  });

  test('independent flag restores prior palette and exact theme identity', () {
    final original = ThemeData.dark();
    final enabled = const bool.fromEnvironment('CLINIC_INTEGRATION_PROFILE') &&
        const bool.fromEnvironment('CSP_PREMIUM_WORKSPACE_THEME_STAGED');
    expect(premiumWorkspaceThemeStaged, enabled);
    expect(PremiumWorkspaceTokens.legacyCanvas, enabled
        ? PremiumWorkspacePalette.canvas : const Color(0xFF0A1111));
    expect(PremiumWorkspaceTokens.radCanvas, enabled
        ? PremiumWorkspacePalette.canvas : const Color(0xFF081310));
    final actual = applyPremiumWorkspaceTheme(original);
    if (enabled) {
      expect(actual.scaffoldBackgroundColor, PremiumWorkspacePalette.canvas);
      expect(actual.colorScheme.primary, PremiumWorkspacePalette.mint);
      expect(actual.colorScheme.onPrimary, PremiumWorkspacePalette.onMint);
      expect(actual.colorScheme.surface, PremiumWorkspacePalette.panel);
      expect(actual.colorScheme.surfaceContainerLow, PremiumWorkspacePalette.rail);
      expect(actual.colorScheme.surfaceContainerHighest, PremiumWorkspacePalette.header);
      expect(actual.colorScheme.primaryContainer, PremiumWorkspacePalette.selection);
    } else {
      expect(identical(actual, original), isTrue);
      expect(identical(premiumWorkspaceColorScheme(original.colorScheme),
          original.colorScheme), isTrue);
    }
    final light = ThemeData.light();
    expect(identical(applyPremiumWorkspaceTheme(light), light), isTrue);
  });

  test('clinical error semantic colors and interaction geometry are retained', () {
    final base = ThemeData.dark().copyWith(
      colorScheme: const ColorScheme.dark(error: Color(0xFFF49A96),
        errorContainer: Color(0xFF773333)),
      filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(
        minimumSize: const Size(80, 46),
      )),
      textTheme: const TextTheme(bodyMedium: TextStyle(fontSize: 14)),
    );
    final styled = applyPremiumWorkspaceTheme(base);
    expect(styled.colorScheme.error, base.colorScheme.error);
    expect(styled.colorScheme.errorContainer, base.colorScheme.errorContainer);
    expect(styled.colorScheme.onError, base.colorScheme.onError);
    expect(styled.filledButtonTheme, base.filledButtonTheme);
    expect(styled.textTheme, base.textTheme);
    expect(styled.visualDensity, base.visualDensity);
    if (premiumWorkspaceThemeStaged) {
      expect(styled.cardTheme.elevation, 0);
      expect(styled.cardTheme.color, PremiumWorkspacePalette.panel);
      expect(styled.inputDecorationTheme.fillColor, PremiumWorkspacePalette.input);
      final focused = styled.inputDecorationTheme.focusedBorder!;
      expect(focused.borderSide.color, PremiumWorkspacePalette.focus);
      expect(focused.borderSide.width, 2);
    }
  });

  for (final width in [320.0, 1440.0]) {
    testWidgets('theme controls fit width $width and preserve disabled action',
        (tester) async {
      await tester.binding.setSurfaceSize(Size(width, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final theme = applyPremiumWorkspaceTheme(ThemeData.dark());
      var writes = 0;
      await tester.pumpWidget(MaterialApp(
        theme: theme,
        home: Scaffold(body: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(children: [
            const TextField(decoration: InputDecoration(labelText: 'Find patient')),
            Card(child: Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(spacing: 12, runSpacing: 8, children: [
                const FilledButton(onPressed: null, child: Text('Unavailable')),
                OutlinedButton(onPressed: () => writes++, child: const Text('Review')),
              ]),
            )),
          ]),
        )),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final disabled = tester.widget<FilledButton>(find.byType(FilledButton));
      expect(disabled.onPressed, isNull);
      expect(writes, 0);
      await tester.tap(find.text('Review'));
      await tester.pumpAndSettle();
      expect(writes, 1);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
