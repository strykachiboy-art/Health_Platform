import 'package:flutter/material.dart';

/// Existing Graphite/Ivory semantic status pair values from the premium
/// palette mapping. Use both foreground and background for compact badges.
enum WorkspaceStatusTone { error, warning }

({Color foreground, Color background}) workspaceStatusColors(
  BuildContext context, WorkspaceStatusTone tone,
) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return switch (tone) {
    WorkspaceStatusTone.error => dark
        ? (foreground: const Color(0xFFF3A5A5), background: const Color(0xFF35272B))
        : (foreground: const Color(0xFF9C353A), background: const Color(0xFFF8E8E7)),
    WorkspaceStatusTone.warning => dark
        ? (foreground: const Color(0xFFF3C080), background: const Color(0xFF302B24))
        : (foreground: const Color(0xFF79500F), background: const Color(0xFFF7EEDB)),
  };
}
