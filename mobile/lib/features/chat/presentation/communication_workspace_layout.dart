import 'package:flutter/material.dart';

import '../../../presentation/theme/premium_workspace_theme.dart';

/// Presentation only. No new route, session, transport or mutation authority.
const communicationWorkspaceStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_COMMUNICATION_WORKSPACE_UI_STAGED');

Widget communicationWorkspaceFrame(BuildContext context, Widget child) {
  if (!communicationWorkspaceStaged) return child;
  final theme = workspaceThemeFor(context, applyPremiumWorkspaceTheme(Theme.of(context)));
  final colors = theme.colorScheme;
  return Theme(
    data: theme.copyWith(
      scaffoldBackgroundColor: theme.scaffoldBackgroundColor,
      appBarTheme: theme.appBarTheme.copyWith(
        backgroundColor: colors.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      listTileTheme: theme.listTileTheme.copyWith(
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        selectedColor: colors.onPrimaryContainer,
        selectedTileColor: colors.primaryContainer,
      ),
    ),
    child: child,
  );
}

/// Lightweight framed section, with no fake status or new navigation.
class CommunicationSectionTitle extends StatelessWidget {
  const CommunicationSectionTitle(this.title, {super.key, this.subtitle});
  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          )),
          if (subtitle != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(subtitle!, style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              )),
            ),
        ],
      ),
    );
  }
}

class CommunicationContextField extends StatelessWidget {
  const CommunicationContextField(this.label, this.value, {super.key});
  final String label, value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          )),
          const SizedBox(height: 4),
          Text(value, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }
}
