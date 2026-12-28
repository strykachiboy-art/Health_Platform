import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_f1_source.dart';
import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';

const supportAssignedRadiologyStaged =
    finalWorkspacePolishStaged && rad01F1Staged;
const supportAssignedRadiologyPath = '/rad01-f1';

/// A navigation exception, never an acquisition grant. The existing RAD01
/// source checks station, clinic, staff assignment, capability and receipts.
bool supportAssignedRadiologyAllowed({
  required AuthTokenResponse actor,
  required Uri uri,
  required bool sessionReady,
}) =>
    supportAssignedRadiologyStaged &&
    sessionReady &&
    uri.path == supportAssignedRadiologyPath &&
    !uri.hasQuery &&
    !uri.hasFragment &&
    actor.role == 'support_staff' &&
    actor.userId > 0 &&
    (actor.clinicContextId ?? 0) > 0 &&
    actor.tenantId?.isNotEmpty == true &&
    actor.accessToken.isNotEmpty &&
    actor.accessToken == actor.accessToken.trim();
