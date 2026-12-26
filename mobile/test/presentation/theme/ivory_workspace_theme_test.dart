import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/features/home/presentation/global_navigation_shell.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_workspace_layout.dart';
import 'package:clinic_system_pro/features/consultations/presentation/consultation_workspace_layout.dart';
import 'package:clinic_system_pro/features/clinical_orders/presentation/clinical_orders_workspace_layout.dart';
import 'package:clinic_system_pro/features/clinical_safety/presentation/clinical_safety_workspace_layout.dart';
import 'package:clinic_system_pro/features/medication_reconciliation/presentation/medication_reconciliation_workspace_layout.dart';
import 'package:clinic_system_pro/features/billing/presentation/finance_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/widgets/specialty_workspace_layout.dart';
import 'package:clinic_system_pro/features/radiology/presentation/rad01_acquisition_shell.dart';
import 'package:clinic_system_pro/features/inventory/presentation/inventory_workspace_layout.dart';

double contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (x > y ? x + .05 : y + .05) / (x > y ? y + .05 : x + .05);
}

class _Host extends StatefulWidget {
  const _Host({required this.child, this.initialIvory = false});
  final Widget child;
  final bool initialIvory;
  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late bool ivory = widget.initialIvory;
  @override
  Widget build(BuildContext context) {
    final dark = applyPremiumWorkspaceTheme(ThemeData.dark(useMaterial3: true));
    return WorkspaceAppearanceScope(
      ivory: ivory, onToggle: () => setState(() => ivory = !ivory),
      child: MaterialApp(themeAnimationDuration: Duration.zero,
        theme: ivoryWorkspaceThemeStaged && ivory ? ivoryWorkspaceTheme(dark) : dark,
        home: widget.child),
    );
  }
}

class _Probe extends StatefulWidget {
  const _Probe({required this.onMount});
  final VoidCallback onMount;
  @override
  State<_Probe> createState() => _ProbeState();
}
class _ProbeState extends State<_Probe> {
  @override
  void initState() { super.initState(); widget.onMount(); }
  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.all(16),
    child: Column(children: [
      TextField(key: ValueKey('theme-draft')),
      FilledButton(onPressed: null, child: Text('Unavailable clinical action')),
    ]),
  );
}

const _toggle = ValueKey('csp-theme-toggle');
const _probe = ValueKey('theme-probe');
const _shell = ValueKey('theme-shell');
const _launcher = ValueKey('csp-global-launcher');

void viewport(WidgetTester tester, double width) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 900);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  if (!ivoryWorkspaceThemeStaged) {
    testWidgets('ivory gate off retains graphite and hides the appearance switch', (tester) async {
      await tester.pumpWidget(_Host(initialIvory: true, child: Scaffold(
        body: Builder(builder: (context) {
          expect(workspaceIvoryActive(context), isFalse);
          expect(workspaceTone(context, PremiumWorkspacePalette.panel), PremiumWorkspacePalette.panel);
          expect(Theme.of(context).brightness, Brightness.dark);
          return const WorkspaceAppearanceButton();
        }),
      )));
      await tester.pumpAndSettle();
      expect(find.byKey(_toggle), findsNothing);
    });
    return;
  }

  test('ivory uses accessible graphite and sage against cream surfaces', () {
    final theme = ivoryWorkspaceTheme(applyPremiumWorkspaceTheme(ThemeData.dark()));
    final c = theme.colorScheme;
    expect(theme.brightness, Brightness.light);
    expect(theme.scaffoldBackgroundColor, IvoryWorkspacePalette.canvas);
    expect(c.surface, IvoryWorkspacePalette.panel);
    expect(c.primary, IvoryWorkspacePalette.mint);
    expect(c.onSurface, IvoryWorkspacePalette.ink);
    expect(c.primaryContainer, IvoryWorkspacePalette.selection);
    expect(contrast(c.onSurface, c.surface), greaterThanOrEqualTo(7));
    expect(contrast(c.onSurfaceVariant, c.surface), greaterThanOrEqualTo(4.5));
    expect(contrast(c.onPrimary, c.primary), greaterThanOrEqualTo(4.5));
    expect(contrast(c.onPrimaryContainer, c.primaryContainer), greaterThanOrEqualTo(4.5));
    expect(contrast(IvoryWorkspacePalette.muted, IvoryWorkspacePalette.canvas), greaterThanOrEqualTo(4.5));
    expect(contrast(c.error, c.surface), greaterThanOrEqualTo(4.5));
    expect(PremiumWorkspacePalette.canvas, const Color(0xFF171C20));
    expect(PremiumWorkspacePalette.mint, const Color(0xFF8FD9BD));
  });

  test('ivory preserves explicit control size and distinct error semantics', () {
    final base = ThemeData.dark().copyWith(
      filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(
        minimumSize: const Size(80, 46), backgroundColor: PremiumWorkspacePalette.mint,
        foregroundColor: PremiumWorkspacePalette.onMint)),
      textTheme: const TextTheme(bodyMedium: TextStyle(fontSize: 14, height: 1.4)),
    );
    final result = ivoryWorkspaceTheme(base);
    expect(result.filledButtonTheme.style!.minimumSize!.resolve({}), const Size(80, 46));
    expect(result.filledButtonTheme.style!.foregroundColor!.resolve({}), IvoryWorkspacePalette.onMint);
    expect(result.textTheme.bodyMedium!.fontSize, 14);
    expect(result.textTheme.bodyMedium!.height, 1.4);
    expect(result.colorScheme.error, isNot(result.colorScheme.primary));
    expect(result.inputDecorationTheme.focusedBorder!.borderSide.width, 2);
  });

  for (final width in [320.0, 390.0, 768.0, 1440.0, 1920.0]) {
    testWidgets('appearance toggle retains mounted workspace and draft at $width', (tester) async {
      viewport(tester, width);
      var mounts = 0, opened = 0;
      await tester.pumpWidget(_Host(child: GlobalNavigationShell(
        scaffoldKey: _shell, available: true, canNavigate: () => true,
        identityEpoch: 'synthetic-scope', role: 'doctor', clinicId: 3,
        entries: [GlobalNavEntry(id: 'patients', label: 'Patient directory',
          icon: const Icon(Icons.person_outline), group: GlobalNavGroup.clinical,
          onOpen: () => opened++)],
        accountAction: const IconButton(onPressed: null, icon: Icon(Icons.person)),
        sessionAction: const IconButton(onPressed: null, icon: Icon(Icons.logout)),
        child: _Probe(onMount: () => mounts++),
      )));
      await tester.pumpAndSettle();
      expect(tester.widget<Scaffold>(find.byKey(_shell)).backgroundColor, PremiumWorkspacePalette.canvas);
      expect(find.byKey(_toggle), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('theme-draft')), 'Synthetic unsaved draft');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_toggle));
      await tester.pumpAndSettle();
      expect(tester.widget<Scaffold>(find.byKey(_shell)).backgroundColor, IvoryWorkspacePalette.canvas);
      final field = tester.element(find.byKey(const ValueKey('theme-draft')));
      expect(Theme.of(field).brightness, Brightness.light);
      expect(find.text('Synthetic unsaved draft'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
      expect(mounts, 1);
      await tester.tap(find.byKey(_launcher));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('csp-global-dest-patients')), findsOneWidget);
      expect(tester.widget<Material>(find.byKey(const ValueKey('csp-global-launcher-panel'))).color,
        IvoryWorkspacePalette.panel);
      await tester.tap(find.byKey(const ValueKey('csp-global-dest-patients')));
      await tester.pumpAndSettle();
      expect(opened, 1);
      await tester.tap(find.byKey(_toggle));
      await tester.pumpAndSettle();
      expect(tester.widget<Scaffold>(find.byKey(_shell)).backgroundColor, PremiumWorkspacePalette.canvas);
      expect(find.text('Synthetic unsaved draft'), findsOneWidget);
      expect(mounts, 1);
      expect(tester.takeException(), isNull);
    });
  }

  final boundaries = <String,Widget Function(Widget)>{
    'patient': patientWorkspaceTheme,
    'consultation': (child) => consultationScaffold(Scaffold(body: child)),
    'clinical orders': clinicalOrdersTheme,
    'clinical safety': clinicalSafetyTheme,
    'reconciliation': reconciliationTheme,
    'finance': financeTheme,
    'surgery and blood bank': specialtyTheme,
  };
  for (final entry in boundaries.entries) {
    testWidgets('${entry.key} forced-dark boundary follows explicit ivory selection', (tester) async {
      viewport(tester, 1440);
      expect(patientWorkspaceUiStaged && consultationWorkspaceUiStaged &&
        clinicalOrdersWorkspaceStaged && clinicalSafetyWorkspaceStaged &&
        medicationReconciliationWorkspaceStaged && financeWorkspaceStaged &&
        specialtyWorkspaceStaged, isTrue);
      await tester.pumpWidget(_Host(initialIvory: true, child: entry.value(
        const Material(child: Text('Verified workspace', key: _probe)),
      )));
      await tester.pumpAndSettle();
      final theme = Theme.of(tester.element(find.byKey(_probe)));
      expect(theme.brightness, Brightness.light);
      expect(theme.colorScheme.surface, IvoryWorkspacePalette.panel);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('status colors keep meaning and contrast in ivory', (tester) async {
    await tester.pumpWidget(const _Host(initialIvory: true, child: Scaffold(body: Column(children: [
      SpecialtyTag('stat'), SpecialtyTag('quarantined'), SpecialtyTag('verified'),
      InventoryStatus('quarantined'),
      SafetyNotice(text: 'Critical review required', critical: true),
    ]))));
    await tester.pumpAndSettle();
    for (final text in ['stat', 'quarantined', 'Quarantined', 'verified', 'Critical review required']) {
      final labels = tester.widgetList<Text>(find.text(text));
      expect(labels, isNotEmpty);
      for (final label in labels) {
        expect(contrast(label.style!.color!, IvoryWorkspacePalette.panel), greaterThanOrEqualTo(4.5));
      }
    }
    expect(tester.widget<Text>(find.text('stat')).style!.color, isNot(
      tester.widget<Text>(find.text('verified')).style!.color));
    expect(tester.takeException(), isNull);
  });

  for (final width in [390.0, 1440.0]) {
    testWidgets('radiology viewport remains black and empty in ivory at $width', (tester) async {
      viewport(tester, width);
      await tester.pumpWidget(const _Host(initialIvory: true, child: Rad01AcquisitionShell(
        operation: null, busy: false, writesHeld: false, notice: null,
        onRefresh: null, operations: [], reporting: [], image: null, study: null,
        slice: 0, onOpen: null, onPrevious: null, onNext: null, onClose: null,
      )));
      await tester.pumpAndSettle();
      final preview = find.byKey(const ValueKey('rad01-ui02b-viewport'));
      if (preview.evaluate().isEmpty) {
        // Acquisition uses one vertical scroll region on narrow screens.
        await tester.scrollUntilVisible(preview, 350, scrollable: find.byType(Scrollable).first);
        await tester.pumpAndSettle();
      }
      final box = tester.widget<Container>(preview);
      expect((box.decoration! as BoxDecoration).color, Colors.black);
      expect(Theme.of(tester.element(preview)).brightness, Brightness.light);
      expect(find.byKey(const ValueKey('rad01-ui02b-pixels')), findsNothing);
      expect(find.byKey(const ValueKey('rad01-ui02b-open')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
