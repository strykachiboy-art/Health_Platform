import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../chat/data/chat_f_scoped_client.dart';
import '../../chat/data/clinic_chat_read_remote_data_source.dart';
import '../../chat/presentation/chat_f_screen_protection.dart';
import '../../notifications/data/notification_models.dart';
import '../../notifications/data/notification_remote_data_source.dart';
import '../data/ambulance_read_remote_data_source.dart';
import '../data/ambulance_selection.dart';
import '../data/operational_ambulance_client.dart';
import 'operational_ambulance_workspace.dart';

bool operationalNotificationReference(ClinicNotification row) {
  if (row.type != 'ambulance' || row.channel != 'in_app' || row.referenceId == null || row.referenceId! < 1 || row.referenceId! > 2147483647) return false;
  return const {'ambulance_requested','ambulance_dispatched','ambulance_en_route_to_pickup','ambulance_at_pickup','ambulance_patient_on_board','ambulance_en_route_to_destination','ambulance_approaching','ambulance_arrived','ambulance_handed_over'}.contains(row.referenceType) || RegExp(r'^ambulance_(?:operational_assigned|team)_v[1-9][0-9]{0,9}$').hasMatch(row.referenceType ?? '');
}

ClinicChatReadRemoteDataSource _reader(NotificationRemoteDataSource source) => ClinicChatReadRemoteDataSource(apiClient: source.apiClient, loadSession: source.loadSession, sessionNavigationGuard: source.sessionNavigationGuard);

Future<bool> openOperationalAmbulance(BuildContext context, NotificationRemoteDataSource source, {int? notificationId}) async {
  if (!ambulanceOperationalStaged) return false;
  final read = _reader(source);
  final api = ChatFScopedClient(read);
  try {
    final actor = await api.check();
    if (!operationalRoles.contains(actor.role) || !await ChatFScreenProtection.verified()) return false;
    await api.check();
    int? trip;
    bool requested = false;
    if (notificationId != null) {
      final row = await source.detail(notificationId);
      await api.check();
      if (row.userId != actor.userId || row.clinicId != actor.clinicContextId || !operationalNotificationReference(row)) return false;
      trip = row.referenceId!;
      requested = row.referenceType == 'ambulance_requested';
      if (requested) {
        if (!operationalManagers.contains(actor.role)) return false;
        final selector = AmbulanceSelectionSource(AmbulanceReadRemoteDataSource(apiClient: source.apiClient, loadSession: source.loadSession, sessionNavigationGuard: source.sessionNavigationGuard));
        final result = await selector.search('requested_trip', q: '#$trip', page: 1);
        if (!result.items.any((item) => item.id == trip)) return false;
      } else {
        await OperationalAmbulanceClient(api).read(trip);
      }
    }
    await api.check();
    if (!context.mounted || !api.current) return false;
    if (requested) {
      // Existing dispatch workspace; the notification does not authorize a mutation.
      await context.push<void>('/ambulance');
    } else {
      await Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: (_) => OperationalAmbulanceWorkspace(read: read, tripId: trip)));
    }
    return true;
  } on Object { return false; }
  finally { api.dispose(); }
}
