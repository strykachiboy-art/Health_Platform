import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

/// Presentation-only, opt-in refinement. Each bounded worklist retains its
/// existing scroll region, paging, selected identity and action authority.
const finalWorkspacePolishStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_FINAL_WORKSPACE_POLISH_STAGED');

/// A lane still occupies the allocated width. Its decorated surface grows
/// only to its content, bounded by the available height. Callers must provide
/// a shrink-wrapping scroll body for content which can exceed that height.
Widget workspaceContentPanel(Widget child) => finalWorkspacePolishStaged
    ? Align(
        alignment: Alignment.topCenter,
        child: SizedBox(width: double.infinity, child: child),
      )
    : child;

MainAxisSize workspacePanelAxis(bool bounded) =>
    bounded && !finalWorkspacePolishStaged ? MainAxisSize.max : MainAxisSize.min;

FlexFit get workspacePanelFit =>
    finalWorkspacePolishStaged ? FlexFit.loose : FlexFit.tight;
