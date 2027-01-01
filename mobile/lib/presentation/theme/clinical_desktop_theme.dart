import 'dart:ui' as ui show FontFeature;
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

/// An opt-in visual candidate, not a new clinical or navigation capability.
const clinicalDesktopStaged = ivoryWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_ELITE_DESKTOP_UI_STAGED');

/// Keep touch layouts and enlarged accessibility text on the existing layout.
bool clinicalDesktop(BuildContext context) => clinicalDesktopStaged &&
    MediaQuery.sizeOf(context).width >= 900 &&
    MediaQuery.textScalerOf(context).scale(14) <= 17;

ThemeData clinicalDesktopTheme(ThemeData base) {
  final t = base.textTheme;
  TextStyle? style(TextStyle? original, double size, FontWeight weight) =>
      original?.copyWith(fontSize: size, fontWeight: weight, letterSpacing: 0,
          height: 1.3);
  final text = t.copyWith(
    headlineLarge: style(t.headlineLarge, 28, FontWeight.w600),
    headlineMedium: style(t.headlineMedium, 24, FontWeight.w600),
    headlineSmall: style(t.headlineSmall, 21, FontWeight.w600),
    titleLarge: style(t.titleLarge, 18, FontWeight.w600),
    titleMedium: style(t.titleMedium, 15, FontWeight.w600),
    titleSmall: style(t.titleSmall, 13, FontWeight.w600),
    bodyLarge: style(t.bodyLarge, 14, FontWeight.w400),
    bodyMedium: style(t.bodyMedium, 13, FontWeight.w400),
    bodySmall: style(t.bodySmall, 12, FontWeight.w400),
    labelLarge: style(t.labelLarge, 13, FontWeight.w400),
    labelMedium: style(t.labelMedium, 12, FontWeight.w400),
    labelSmall: style(t.labelSmall, 11, FontWeight.w400),
  );
  ButtonStyle controls(ButtonStyle? original) => (original ?? const ButtonStyle()).copyWith(
    shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(7))),
    minimumSize: const WidgetStatePropertyAll(Size(0, 36)),
    padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 12, vertical: 8)),
    textStyle: WidgetStatePropertyAll(text.labelLarge),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );
  return base.copyWith(
    textTheme: text,
    appBarTheme: base.appBarTheme.copyWith(
      toolbarHeight: 48, titleTextStyle: text.titleLarge?.copyWith(color: base.colorScheme.onSurface),
      scrolledUnderElevation: 0,
      iconTheme: IconThemeData(size: 20, color: base.colorScheme.onSurfaceVariant),
    ),
    filledButtonTheme: FilledButtonThemeData(style: controls(base.filledButtonTheme.style)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: controls(base.outlinedButtonTheme.style)),
    textButtonTheme: TextButtonThemeData(style: controls(base.textButtonTheme.style)),
    elevatedButtonTheme: ElevatedButtonThemeData(style: controls(base.elevatedButtonTheme.style)),
    inputDecorationTheme: base.inputDecorationTheme.copyWith(
      isDense: true, contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
    ),
    chipTheme: base.chipTheme.copyWith(
      labelStyle: text.labelMedium, padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      side: BorderSide(color: base.colorScheme.outlineVariant),
    ),
    iconTheme: base.iconTheme.copyWith(size: 19),
    dividerTheme: base.dividerTheme.copyWith(space: 16, thickness: 1),
  );
}

/// Used in the actual application AND the visual fixture. Keeps the same
/// navigation/session subtree during resize and theme switches.
class ClinicalDesktopBoundary extends StatelessWidget {
  const ClinicalDesktopBoundary({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Theme(
    data: clinicalDesktop(context) ? clinicalDesktopTheme(Theme.of(context)) : Theme.of(context),
    child: child,
  );
}

/// Compact safety/transport band, with natural wrap at limited width. No
/// indicator is hidden or interpreted as clinical/session authority.
class ClinicalStatusBand extends StatelessWidget {
  const ClinicalStatusBand({super.key, required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) {
    if (!clinicalDesktop(context)) {
      return Column(mainAxisSize: MainAxisSize.min, children: children);
    }
    final colors = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('elite-status-band'),
      width: double.infinity,
      decoration: BoxDecoration(
        color: DeskInk(context).rail,
        border: Border(top: BorderSide(color: colors.outlineVariant)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 1),
      child: DefaultTextStyle.merge(
        style: Theme.of(context).textTheme.labelMedium,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 8, runSpacing: 3,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: children,
        ),
      ),
    );
  }
}

/// Workstation palette. Clinical status is always conveyed in text as well.
class DeskInk {
  DeskInk(BuildContext context) :
    dark = Theme.of(context).brightness == Brightness.dark,
    fontFamily = Theme.of(context).textTheme.bodyMedium?.fontFamily,
    fontFallback = Theme.of(context).textTheme.bodyMedium?.fontFamilyFallback;
  final bool dark;
  final String? fontFamily;
  final List<String>? fontFallback;
  Color get canvas => dark ? const Color(0xff111b1e) : const Color(0xfff3f2ed);
  Color get rail => dark ? const Color(0xff101f22) : const Color(0xffecece5);
  Color get paper => dark ? const Color(0xff17262a) : const Color(0xfffffefa);
  Color get soft => dark ? const Color(0xff203035) : const Color(0xfff3f3ed);
  Color get ink => dark ? const Color(0xffe9f2ef) : const Color(0xff1c302c);
  Color get secondary => dark ? const Color(0xffb9ccc8) : const Color(0xff475e58);
  Color get muted => dark ? const Color(0xffa1b8b4) : const Color(0xff536761);
  Color get line => dark ? const Color(0xff34474a) : const Color(0xffd6dbd2);
  Color get accent => dark ? const Color(0xff82ddc8) : const Color(0xff116653);
  Color get selected => dark ? const Color(0xff1b3b3b) : const Color(0xffdff0e8);
  Color get onAccent => dark ? const Color(0xff07201e) : Colors.white;
  Color get amber => dark ? const Color(0xffffce79) : const Color(0xff805006);
  Color get blue => dark ? const Color(0xff91cbff) : const Color(0xff295e97);
  Color get rose => dark ? const Color(0xffffacaa) : const Color(0xff9a3c46);
  Color wash(Color c, [double opacity = .12]) =>
      Color.alphaBlend(c.withValues(alpha: opacity), paper);
  TextStyle type(double size, {Color? color, FontWeight weight = FontWeight.w400,
      double spacing = 0, double height = 1.3, bool numeric = false}) =>
      TextStyle(fontFamily: fontFamily, fontFamilyFallback: fontFallback,
        fontSize: size, fontWeight: weight, color: color ?? ink,
        letterSpacing: spacing, height: height,
        fontFeatures: numeric ? const [ui.FontFeature.tabularFigures()] : null);
  TextStyle get label => type(11.5, weight: FontWeight.w600, color: muted, spacing: .65);
  TextStyle get title => type(17, weight: FontWeight.w600, spacing: -.2);
  TextStyle get meta => type(13, color: muted);
  Widget eyebrow(String text) => Text(text.toUpperCase(), style: label,
    maxLines: 1, overflow: TextOverflow.ellipsis);
  Widget rule() => Divider(height: 1, thickness: 1, color: line);
  Widget panel(Widget child, {Color? fill, double radius = 8}) => Material(
    color: fill ?? paper, clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius),
      side: BorderSide(color: line)), child: child);
  Widget primary(String label, IconData icon, VoidCallback? onTap, {Key? key}) =>
      FilledButton.icon(key: key, onPressed: onTap,
        style: FilledButton.styleFrom(
          foregroundColor: onAccent, backgroundColor: accent,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          textStyle: type(14, weight: FontWeight.w600),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
        ), icon: Icon(icon, size: 17),
          label: Text(label, style: TextStyle(fontFamily: fontFamily,
            fontFamilyFallback: fontFallback)));
  Widget iconTile(IconData icon, {Color? color, double size = 35}) {
    final tone = color ?? accent;
    return Container(width: size, height: size, alignment: Alignment.center,
      decoration: BoxDecoration(color: wash(tone), borderRadius: BorderRadius.circular(9)),
      child: Icon(icon, size: size * .52, color: tone));
  }
}
