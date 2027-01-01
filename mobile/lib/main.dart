import 'dart:async';
import 'package:clinic_system_pro/features/shared_application/presentation/shared_application_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/clinical_desktop_theme.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform, kIsWeb;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:clinic_system_pro/firebase_options.dart';
import 'package:clinic_system_pro/features/devices/data/device_token_provider.dart';
import 'package:clinic_system_pro/features/devices/data/firebase_installation_token_provider.dart';
import 'package:clinic_system_pro/features/notifications/data/fcm_notification_receiver.dart';
import 'package:clinic_system_pro/features/notifications/data/notification_remote_data_source.dart';
import 'package:clinic_system_pro/features/notifications/presentation/staged_notification_panel.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/presentation/chat_f_live_room.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/networking/device_connectivity_banner.dart';
import 'package:clinic_system_pro/core/networking/device_connectivity_cubit.dart';
import 'package:clinic_system_pro/core/networking/device_connectivity_source.dart';
import 'package:clinic_system_pro/core/routing/app_router.dart';
import 'package:clinic_system_pro/core/session/session_invalidation_coordinator.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/core/session/system_roles.dart';
import 'package:clinic_system_pro/core/storage/app_database.dart';
import 'package:clinic_system_pro/core/sync/operation_payload_crypto.dart';
import 'package:clinic_system_pro/core/sync/tenant_operation_scope.dart';
import 'package:clinic_system_pro/core/sync/run2_workspace.dart';
import 'package:clinic_system_pro/core/sync/run2_module_transport.dart';
import 'package:clinic_system_pro/core/sync/run2_policy.dart';
import 'package:clinic_system_pro/core/sync/run2_transport.dart';
import 'package:clinic_system_pro/core/sync/run2_blood_bank_fence.dart';
import 'package:clinic_system_pro/features/pending_work/presentation/run2_workspace_screen.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/core/sync/operation_queue_store.dart';
import 'package:clinic_system_pro/core/sync/operation_replay_worker.dart';
import 'package:clinic_system_pro/core/sync/operation_discard_service.dart';
import 'package:clinic_system_pro/features/pending_work/data/pending_work_source.dart';
import 'package:clinic_system_pro/core/sync/operation_replay_scheduler.dart';
import 'package:clinic_system_pro/core/sync/appointment_create_queue_producer.dart';
import 'package:clinic_system_pro/features/appointments/data/appointment_create_queue_state_read_model.dart';
import 'package:clinic_system_pro/features/appointments/presentation/appointment_create_sync_status_panel.dart';
import 'package:clinic_system_pro/core/security/secure_key_value_storage.dart';
import 'package:clinic_system_pro/features/auth/data/auth_remote_data_source.dart';
import 'package:clinic_system_pro/features/auth/data/login_installation.dart';
import 'package:clinic_system_pro/features/auth/data/clinic_context_switch_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/authenticated_sign_out_coordinator.dart';
import 'package:clinic_system_pro/features/profile/data/profile_remote_data_source.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/coordinator_authenticated_session_access.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_store.dart';
import 'package:clinic_system_pro/core/networking/local_debug_tls_client.dart';
import 'package:clinic_system_pro/core/networking/windows_wd07b_tls_client.dart';
import 'package:clinic_system_pro/features/auth/data/google_sign_in_provider.dart';
import 'package:clinic_system_pro/features/auth/data/google_desktop_oauth.dart';
import 'package:clinic_system_pro/features/auth/presentation/google_login_screen.dart';
import 'package:clinic_system_pro/features/backend_health/data/backend_health_remote_data_source.dart';
import 'package:clinic_system_pro/features/clinical_safety/data/clinical_safety_remote_data_source.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/status/data/scoped_sync_status_source.dart';
import 'package:clinic_system_pro/features/status/presentation/authenticated_status_strip.dart';
import 'package:clinic_system_pro/features/status/presentation/authenticated_clinical_emergency_indicators.dart';
import 'package:clinic_system_pro/features/clinical_safety/data/clinical_safety_session_scope.dart';
import 'package:clinic_system_pro/features/emergency_access/data/emergency_access_context.dart';
import 'package:clinic_system_pro/features/emergency_access/data/emergency_access_remote_data_source.dart';
import 'package:clinic_system_pro/features/appointments/data/appointment_remote_data_source.dart';
import 'package:clinic_system_pro/features/consultations/data/consultation_remote_data_source.dart';
import 'package:clinic_system_pro/features/clinical_orders/data/clinical_orders_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_allergy_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_vitals_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_admission_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_consultation_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_prescription_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_clinical_alert_remote_data_source.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // P24D: Android Firebase bootstrap only. Other targets remain disabled.
  final firebaseReady =
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  if (firebaseReady) {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    FirebaseMessaging.onBackgroundMessage(clinicFcmBackgroundHandler);
  }
  final FirebaseMessaging? messaging = firebaseReady
      ? FirebaseMessaging.instance
      : null;
  final DeviceTokenProvider? tokenProvider = messaging == null
      ? null
      : FirebaseInstallationTokenProvider(messaging);
  final FcmNotificationReceiver? pushReceiver = messaging == null
      ? null
      : FcmNotificationReceiver(messaging);
  final backendConfig = BackendConfig.fromEnvironment();
  final wd07bWindowsClient = await createWd07bWindowsTlsClient(backendConfig);
  final apiClient = ApiClient(
    config: backendConfig,
    client: wd07bWindowsClient ?? createLocalDebugTlsClient(backendConfig),
  );
  final connectivitySource = ConnectivityPlusDeviceConnectivitySource();

  final healthDataSource = BackendHealthRemoteDataSource(apiClient: apiClient);
  final secureStorage = FlutterSecureKeyValueStorage();
  final authRemoteDataSource = AuthRemoteDataSource(
    apiClient: apiClient,
    installation: chatFStaged ? LoginInstallation(secureStorage) : null,
  );
  final sessionStore = AuthSessionStore(storage: secureStorage);
  final sessionCoordinator = AuthSessionCoordinator(
    sessionStore: sessionStore,
    remoteDataSource: authRemoteDataSource,
  );

  final authenticatedSessionAccess = CoordinatorAuthenticatedSessionAccess(
    sessionCoordinator: sessionCoordinator,
  );

  final emergencyAccessDataSource = EmergencyAccessRemoteDataSource(
    apiClient: apiClient,
    loadAccessToken: authenticatedSessionAccess.requireAccessToken,
  );

  final sessionNavigationGuard = SessionNavigationGuard(
    protectedRoutePrefixes: const <String>[
      '/patients',
      '/appointments',
      '/consultations',
      '/clinical-orders',
      '/home',
      '/devices',
      '/account',
      '/emergency-access',
      '/clinical-safety',
    ],
  );
  // WD03: bind patient reads to both the authenticated session and its clinic
  // at request start AND after every awaited HTTP response.
  final patientDataSource = PatientRemoteDataSource(
    apiClient: apiClient,
    loadAccessToken: authenticatedSessionAccess.requireAccessToken,
    loadSession: sessionCoordinator.restoreSession,
    sessionNavigationGuard: sessionNavigationGuard,
  );
  final appointmentDataSource = AppointmentRemoteDataSource(
    apiClient: apiClient,
    loadSession: sessionCoordinator.restoreSession,
    sessionNavigationGuard: sessionNavigationGuard,
  );
  final consultationDataSource = ConsultationRemoteDataSource(
    apiClient: apiClient,
    loadSession: sessionCoordinator.restoreSession,
    sessionNavigationGuard: sessionNavigationGuard,
  );
  final clinicalOrdersDataSource = ClinicalOrdersRemoteDataSource(
    apiClient: apiClient,
    loadSession: sessionCoordinator.restoreSession,
    sessionNavigationGuard: sessionNavigationGuard,
  );
  final patientAllergyDataSource = PatientAllergyRemoteDataSource(
    apiClient: apiClient,
    loadSession: sessionCoordinator.restoreSession,
    sessionNavigationGuard: sessionNavigationGuard,
  );

  final patientVitalsDataSource = PatientVitalsRemoteDataSource(
    apiClient: apiClient,
    loadSession: sessionCoordinator.restoreSession,
    sessionNavigationGuard: sessionNavigationGuard,
  );
  final patientAdmissionDataSource = PatientAdmissionRemoteDataSource(
    apiClient: apiClient,
    loadSession: sessionCoordinator.restoreSession,
    sessionNavigationGuard: sessionNavigationGuard,
  );
  final patientConsultationDataSource = PatientConsultationRemoteDataSource(
    apiClient: apiClient,
    loadSession: sessionCoordinator.restoreSession,
    sessionNavigationGuard: sessionNavigationGuard,
  );
  final patientPrescriptionDataSource = PatientPrescriptionRemoteDataSource(
    apiClient: apiClient,
    loadSession: sessionCoordinator.restoreSession,
    sessionNavigationGuard: sessionNavigationGuard,
  );
  final patientClinicalAlertDataSource = PatientClinicalAlertRemoteDataSource(
    apiClient: apiClient,
    loadSession: sessionCoordinator.restoreSession,
    sessionNavigationGuard: sessionNavigationGuard,
  );
  final profileDataSource = ProfileRemoteDataSource(
    apiClient: apiClient,
    loadSession: sessionCoordinator.restoreSession,
    sessionNavigationGuard: sessionNavigationGuard,
  );
  final dashboardDataSource = DashboardRemoteDataSource(
    apiClient: apiClient,
    loadSession: sessionCoordinator.restoreSession,
    sessionNavigationGuard: sessionNavigationGuard,
  );
  final clinicalSafetySessionScope = ClinicalSafetySessionScope(
    restoreSession: sessionCoordinator.restoreSession,
    navigationGuard: sessionNavigationGuard,
  );
  final clinicalSafetyDataSource = ClinicalSafetyRemoteDataSource(
    apiClient: apiClient,
    loadAccessToken: authenticatedSessionAccess.requireAccessToken,
    loadSessionStamp: clinicalSafetySessionScope.snapshot,
    deviceConnectivitySource: connectivitySource,
  );
  final emergencyAccessContext = EmergencyAccessContext(
    sessionNavigationGuard: sessionNavigationGuard,
  );
  final googleSignInProvider = GoogleSignInProvider(
    configuration: GoogleSignInConfiguration.fromEnvironment(),
  );

  final localDatabase = AppDatabase();
  final syncStatusSource = ScopedSyncStatusSource(database: localDatabase);
  final queueStore = OperationQueueStore(
    localDatabase,
    payloadCrypto: OperationPayloadCrypto(secureStorage: secureStorage),
  );

  Future<AuthTokenResponse?> loadOfflineSession() async {
    final revision = sessionNavigationGuard.revision;
    if (!sessionNavigationGuard.canAccessProtectedRoutes) {
      return null;
    }
    final state = await sessionCoordinator.restoreSession();
    if (state.disposition != AuthSessionDisposition.ready ||
        !sessionNavigationGuard.canAccessProtectedRoutes ||
        revision != sessionNavigationGuard.revision) {
      return null;
    }
    final session = state.session;
    if (session == null || isRetiredSystemRole(session.role) || session.role.trim().toLowerCase() == 'support_staff') return null;
    return session;
  }

  final replayWorker = OperationReplayWorker.withApiClient(
    queueStore: queueStore,
    apiClient: apiClient,
    loadSession: loadOfflineSession,
  );

  late final OperationReplayScheduler replayScheduler;
  final offlineWorkspace = Run2Workspace(
    store: queueStore,
    guard: sessionNavigationGuard,
    loadSession: loadOfflineSession,
    transport: ApiRun2Transport(apiClient),
    moduleTransport: Run2ModuleTransport(apiClient),
    notifyQueued: () => replayScheduler.notifyOperationQueued(),
  );
  final bloodBankFence = Run2BloodBankFence(queueStore);
  replayScheduler = OperationReplayScheduler(
    connectivitySource: connectivitySource,
    runReplay: () => runCombinedOfflineDelivery(replayWorker, offlineWorkspace),
    runMaintenance: () async {
      final now = DateTime.now().toUtc();
      await queueStore.purgeTerminalOperationsPastRetention(now: now);
      await queueStore.purgeRun2ExpiredModuleRecords(now: now);
    },
  );
  final sessionInvalidationCoordinator = SessionInvalidationCoordinator(
    sessionCoordinator: sessionCoordinator,
    sessionNavigationGuard: sessionNavigationGuard,
    replayScheduler: replayScheduler,
  );
  apiClient.onAuthenticationRejected = () {
    unawaited(
      sessionInvalidationCoordinator.handleDefinitiveAuthenticationRejection(),
    );
  };

  final appointmentCreateQueueProducer = AppointmentCreateQueueProducer(
    queueStore: queueStore,
    replayScheduler: replayScheduler,
    loadContext: () async {
      final revision = sessionNavigationGuard.revision;
      try {
        final session = await loadOfflineSession();
        if (session == null || session.userId <= 0) return null;

        final clinicContextId = session.clinicContextId;
        if (clinicContextId == null || clinicContextId <= 0) return null;

        final context = TenantOperationScope.appointmentContext(session);
        if (context == null ||
            await queueStore.hasUnresolvedLegacyScope(
              userId: session.userId,
              clinicId: clinicContextId,
            )) {
          return null;
        }
        final current = await loadOfflineSession();
        if (revision != sessionNavigationGuard.revision ||
            !TenantOperationScope.matchesAppointment(current, context) ||
            current?.accessToken != session.accessToken ||
            current?.refreshToken != session.refreshToken ||
            current?.role != session.role) {
          return null;
        }
        return context;
      } catch (_) {
        return null;
      }
    },
  );

  // Reuse the existing encrypted create queue, never a parallel queue.
  // Every read revalidates the active authenticated clinic and guard revision.
  final appointmentCreateSyncReadModel = AppointmentCreateQueueStateReadModel(
    queueStore: queueStore,
    loadSession: () async {
      final revision = sessionNavigationGuard.revision;
      if (!sessionNavigationGuard.canAccessProtectedRoutes) return null;
      try {
        final state = await sessionCoordinator.restoreSession();
        if (state.disposition != AuthSessionDisposition.ready) return null;
        final session = state.session;
        if (session == null ||
            session.userId <= 0 ||
            session.clinicContextId == null ||
            session.clinicContextId! <= 0 ||
            session.accessToken.trim().isEmpty) {
          return null;
        }
        const allowedRoles = <String>{
          'admin',
          'doctor',
          'nurse',
          'receptionist',
        };
        if (!allowedRoles.contains(session.role.trim().toLowerCase()) ||
            !sessionNavigationGuard.canAccessProtectedRoutes ||
            sessionNavigationGuard.revision != revision) {
          return null;
        }
        final context = TenantOperationScope.appointmentContext(session);
        if (context == null ||
            await queueStore.hasUnresolvedLegacyScope(
              userId: session.userId,
              clinicId: session.clinicContextId!,
            )) {
          return null;
        }
        if (!sessionNavigationGuard.canAccessProtectedRoutes ||
            sessionNavigationGuard.revision != revision) {
          return null;
        }
        return AppointmentCreateQueueReadSession(
          context: context,
          revision: revision,
        );
      } catch (_) {
        // Auth/storage errors cannot expose cross-session queue metadata.
        return null;
      }
    },
  );
  // P25: existing appointment-create queue/worker + server-disposition policy.
  // One adapter survives route revisits and blocks uncertain duplicate actions.
  final pendingWorkDiscard = OperationDiscardService.withApiClient(
    queueStore: queueStore,
    apiClient: apiClient,
    loadSession: loadOfflineSession,
  );
  final pendingWorkSource = PendingWorkSource(
    guard: sessionNavigationGuard,
    loadSession: sessionCoordinator.restoreSession,
    readPage: appointmentCreateSyncReadModel.loadPage,
    reconcileAppointment: replayWorker.reconcileAppointmentCreate,
    discardAppointment: pendingWorkDiscard.discard,
  );
  final clinicContextSwitcher = ClinicContextSwitchCoordinator(
    sessionCoordinator: sessionCoordinator,
    sessionNavigationGuard: sessionNavigationGuard,
    replayScheduler: replayScheduler,
  );

  final signOutCoordinator = AuthenticatedSignOutCoordinator(
    sessionCoordinator: sessionCoordinator,
    sessionNavigationGuard: sessionNavigationGuard,
    replayScheduler: replayScheduler,
  );

  const googleWindowsClientId = String.fromEnvironment(
    'GOOGLE_WINDOWS_CLIENT_ID',
  );
  final windowsGoogleEnabled =
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.windows &&
      googleWindowsClientId.isNotEmpty;
  final loginScreen = GoogleLoginScreen(
    enableDesktopGoogleSignIn: windowsGoogleEnabled,
    acquireDesktopGoogleIdToken: windowsGoogleEnabled
        ? () => acquireDesktopGoogleIdentity(clientId: googleWindowsClientId)
        : null,
    enableNativeGoogleSignIn:
        !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS),
    acquireGoogleIdToken: googleSignInProvider.signInForIdToken,
    authRemoteDataSource: authRemoteDataSource,
    sessionCoordinator: sessionCoordinator,
    sessionNavigationGuard: sessionNavigationGuard,
    onSessionEnding: replayScheduler.pauseAndWait,
    onSessionChanged: replayScheduler.notifySessionChanged,
  );

  runApp(
    AppointmentCreateQueueScope(
      producer: appointmentCreateQueueProducer,
      reconcileOperation: replayWorker.reconcileAppointmentCreate,
      child: ClinicSystemProApp(
        healthDataSource: healthDataSource,
        appointmentDataSource: appointmentDataSource,
        consultationDataSource: consultationDataSource,
        clinicalOrdersDataSource: clinicalOrdersDataSource,
        patientDataSource: patientDataSource,
        patientAllergyDataSource: patientAllergyDataSource,
        patientVitalsDataSource: patientVitalsDataSource,
        patientAdmissionDataSource: patientAdmissionDataSource,
        patientConsultationDataSource: patientConsultationDataSource,
        patientPrescriptionDataSource: patientPrescriptionDataSource,
        patientClinicalAlertDataSource: patientClinicalAlertDataSource,
        emergencyAccessDataSource: emergencyAccessDataSource,
        clinicalSafetyDataSource: clinicalSafetyDataSource,
        emergencyAccessContext: emergencyAccessContext,
        loginScreen: loginScreen,
        loadHomeSession: sessionCoordinator.restoreSession,
        dashboardDataSource: dashboardDataSource,
        profileDataSource: profileDataSource,
        authRemoteDataSource: authRemoteDataSource,
        clinicContextSwitcher: clinicContextSwitcher,
        signOutCoordinator: signOutCoordinator,
        statusStripBuilder: () => ClinicalStatusBand(
          children: [
            AuthenticatedStatusStrip(
              loadSession: sessionCoordinator.restoreSession,
              loadSyncCounts: ({
                required int userId,
                required int clinicContextId,
                required String? tenantId,
              }) async {
                final current = await loadOfflineSession();
                final context = TenantOperationScope.fromSession(current);
                if (context == null || current == null ||
                    current.userId != userId ||
                    current.clinicContextId != clinicContextId ||
                    current.tenantId != tenantId ||
                    await queueStore.hasUnresolvedLegacyScope(
                      userId: userId,
                      clinicId: clinicContextId,
                    )) {
                  throw StateError('Offline status unavailable.');
                }
                final baseCounts = await syncStatusSource.loadForContext(context);
                final roleScope = Run2Policy.context(current);
                if (roleScope == null) {
                  return baseCounts;
                }
                final presets = await syncStatusSource.loadForContext(
                  roleScope, operationTypes: Run2Policy.replayTypes,
                );
                return ScopedSyncCounts(
                  pending: baseCounts.pending + presets.pending,
                  needsReview: baseCounts.needsReview + presets.needsReview,
                );
              },
              sessionNavigationGuard: sessionNavigationGuard,
            ),
            Run2OfflineButton(workspace: offlineWorkspace),
            AuthenticatedClinicalEmergencyIndicators(
              loadSession: sessionCoordinator.restoreSession,
              loadOpenAlertCount: clinicalSafetyDataSource.fetchOpenAlertCount,
              loadEmergencyRequest: emergencyAccessDataSource.fetchRequest,
              emergencyAccessContext: emergencyAccessContext,
              sessionNavigationGuard: sessionNavigationGuard,
            ),
          ],
        ),
        sessionNavigationGuard: sessionNavigationGuard,
        deviceTokenProvider: tokenProvider,
        pushReceiver: pushReceiver,
        deviceConnectivitySource: connectivitySource,
        operationReplayScheduler: replayScheduler,
        appointmentCreateSyncPageLoader:
            appointmentCreateSyncReadModel.loadPage,
        pendingWorkSource: pendingWorkSource,
        bloodBankFence: bloodBankFence,
        localDatabase: localDatabase,
      ),
    ),
  );
}

class ClinicSystemProApp extends StatefulWidget {
  const ClinicSystemProApp({
    super.key,
    required this.healthDataSource,
    required this.loginScreen,
    this.loadHomeSession,
    this.dashboardDataSource,
    this.profileDataSource,
    this.authRemoteDataSource,
    this.clinicContextSwitcher,
    this.signOutCoordinator,
    this.statusStripBuilder,
    this.appointmentDataSource,
    this.consultationDataSource,
    this.clinicalOrdersDataSource,
    this.patientDataSource,
    this.patientAllergyDataSource,
    this.patientVitalsDataSource,
    this.patientAdmissionDataSource,
    this.patientConsultationDataSource,
    this.patientPrescriptionDataSource,
    this.patientClinicalAlertDataSource,
    this.emergencyAccessDataSource,
    this.clinicalSafetyDataSource,
    this.emergencyAccessContext,
    this.sessionNavigationGuard,
    this.deviceTokenProvider,
    this.pushReceiver,
    this.deviceConnectivitySource,
    this.operationReplayScheduler,
    this.appointmentCreateSyncPageLoader,
    this.pendingWorkSource,
    this.bloodBankFence,
    this.localDatabase,
  });

  final BackendHealthRemoteDataSource healthDataSource;
  final Widget loginScreen;
  final Future<AuthSessionState> Function()? loadHomeSession;
  final DashboardRemoteDataSource? dashboardDataSource;
  final ProfileRemoteDataSource? profileDataSource;
  final AuthRemoteDataSource? authRemoteDataSource;
  final ClinicContextSwitchCoordinator? clinicContextSwitcher;
  final AuthenticatedSignOutCoordinator? signOutCoordinator;
  final Widget Function()? statusStripBuilder;
  final AppointmentRemoteDataSource? appointmentDataSource;
  final ConsultationRemoteDataSource? consultationDataSource;
  final ClinicalOrdersRemoteDataSource? clinicalOrdersDataSource;
  final PatientRemoteDataSource? patientDataSource;
  final PatientAllergyRemoteDataSource? patientAllergyDataSource;
  final PatientVitalsRemoteDataSource? patientVitalsDataSource;
  final PatientAdmissionRemoteDataSource? patientAdmissionDataSource;
  final PatientConsultationRemoteDataSource? patientConsultationDataSource;
  final PatientPrescriptionRemoteDataSource? patientPrescriptionDataSource;
  final PatientClinicalAlertRemoteDataSource? patientClinicalAlertDataSource;
  final EmergencyAccessRemoteDataSource? emergencyAccessDataSource;
  final ClinicalSafetyRemoteDataSource? clinicalSafetyDataSource;
  final EmergencyAccessContext? emergencyAccessContext;
  final SessionNavigationGuard? sessionNavigationGuard;
  final DeviceTokenProvider? deviceTokenProvider;
  final FcmNotificationReceiver? pushReceiver;
  final DeviceConnectivitySource? deviceConnectivitySource;
  final OperationReplayScheduler? operationReplayScheduler;
  final AppointmentCreateSyncPageLoader? appointmentCreateSyncPageLoader;
  final PendingWorkAccess? pendingWorkSource;
  final Run2BloodBankFence? bloodBankFence;
  final AppDatabase? localDatabase;

  @override
  State<ClinicSystemProApp> createState() => _ClinicSystemProAppState();
}

class _ClinicSystemProAppState extends State<ClinicSystemProApp> {
  late final GoRouter _router;
  bool _ivory = false;

  void _toggleAppearance() {
    if (ivoryWorkspaceThemeStaged && mounted) setState(() => _ivory = !_ivory);
  }
  NotificationRemoteDataSource? _notifications;
  ClinicChatReadRemoteDataSource? _chat;
  final _notificationHints = ValueNotifier<int>(0);
  final _inboxHints = ValueNotifier<int>(0);

  void _refreshOpenInbox() {
    if (mounted) _inboxHints.value++;
  }

  void _refreshNotifications() {
    if (!mounted) return;
    if (chatFStaged || sharedApplicationStaged) _notificationHints.value++;
    _refreshOpenInbox();
  }

  @override
  void initState() {
    super.initState();
    _router = createAppRouter(
      healthDataSource: widget.healthDataSource,
      loginScreen: widget.loginScreen,
      loadHomeSession: widget.loadHomeSession,
      dashboardDataSource: widget.dashboardDataSource,
      profileDataSource: widget.profileDataSource,
      authRemoteDataSource: widget.authRemoteDataSource,
      clinicContextSwitcher: widget.clinicContextSwitcher,
      signOutCoordinator: widget.signOutCoordinator,
      statusStripBuilder: widget.statusStripBuilder,
      appointmentDataSource: widget.appointmentDataSource,
      consultationDataSource: widget.consultationDataSource,
      clinicalOrdersDataSource: widget.clinicalOrdersDataSource,
      patientDataSource: widget.patientDataSource,
      patientAllergyDataSource: widget.patientAllergyDataSource,
      patientVitalsDataSource: widget.patientVitalsDataSource,
      patientAdmissionDataSource: widget.patientAdmissionDataSource,
      patientConsultationDataSource: widget.patientConsultationDataSource,
      patientPrescriptionDataSource: widget.patientPrescriptionDataSource,
      patientClinicalAlertDataSource: widget.patientClinicalAlertDataSource,
      emergencyAccessDataSource: widget.emergencyAccessDataSource,
      clinicalSafetyDataSource: widget.clinicalSafetyDataSource,
      emergencyAccessContext: widget.emergencyAccessContext,
      sessionNavigationGuard: widget.sessionNavigationGuard,
      deviceTokenProvider: widget.deviceTokenProvider,
      deviceRegistrationConnectivitySource: widget.deviceConnectivitySource,
      appointmentCreateSyncPageLoader: widget.appointmentCreateSyncPageLoader,
      pendingWorkSource: widget.pendingWorkSource,
      bloodBankFence: widget.bloodBankFence,
      onNotificationRead: _refreshNotifications,
      notificationInboxHints: _inboxHints,
    );

    final guard = widget.sessionNavigationGuard;
    final loader = widget.loadHomeSession;
    if (chatFStaged && guard != null && loader != null) {
      final api = widget.healthDataSource.apiClient;
      _notifications = NotificationRemoteDataSource(apiClient: api, loadSession: loader, sessionNavigationGuard: guard);
      _chat = ClinicChatReadRemoteDataSource(apiClient: api, loadSession: loader, sessionNavigationGuard: guard);
    }
    if (sharedApplicationStaged && _notifications == null &&
        guard != null && widget.patientAdmissionDataSource != null) {
      final admissions = widget.patientAdmissionDataSource!;
      if (identical(admissions.sessionNavigationGuard, guard)) {
        _notifications = NotificationRemoteDataSource(
          apiClient: admissions.apiClient,
          loadSession: admissions.loadSession,
          sessionNavigationGuard: guard,
        );
      }
    }
    widget.pushReceiver?.start(
      router: _router,
      guard: widget.sessionNavigationGuard,
      onForegroundHint: _refreshNotifications,
    );
    unawaited(widget.operationReplayScheduler?.start());
  }

  @override
  void dispose() {
    unawaited(widget.pushReceiver?.dispose());
    if (widget.deviceTokenProvider is FirebaseInstallationTokenProvider) {
      unawaited(
        (widget.deviceTokenProvider! as FirebaseInstallationTokenProvider)
            .dispose(),
      );
    }
    _router.dispose();
    _notificationHints.dispose();
    _inboxHints.dispose();
    unawaited(_disposeReplayResources());
    super.dispose();
  }

  Future<void> _disposeReplayResources() async {
    final scheduler = widget.operationReplayScheduler;
    if (scheduler != null) {
      await scheduler.dispose();
    }

    final database = widget.localDatabase;
    if (database != null) {
      await database.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final legacyTheme = ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
    );
    final graphite = ivoryWorkspaceThemeStaged
        ? applyPremiumWorkspaceTheme(ThemeData.dark(useMaterial3: true))
        : legacyTheme;
    final selectedTheme = ivoryWorkspaceThemeStaged && _ivory
        ? ivoryWorkspaceTheme(graphite) : graphite;
    return WorkspaceAppearanceScope(ivory: _ivory, onToggle: _toggleAppearance,
      child: BlocProvider<DeviceConnectivityCubit>(
      create: (_) => DeviceConnectivityCubit(
        source:
            widget.deviceConnectivitySource ??
            ConnectivityPlusDeviceConnectivitySource(),
      )..start(),
      child: MaterialApp.router(
        title: 'Clinic System Pro',
        theme: selectedTheme,
        themeAnimationDuration: ivoryWorkspaceThemeStaged
            ? Duration.zero : const Duration(milliseconds: 200),
        routerConfig: _router,
        builder: (context, child) => ClinicalDesktopBoundary(child: DeviceConnectivityBanner(
          apiClient: widget.healthDataSource.apiClient,
          onReconnected: _refreshNotifications,
          child: _notifications == null || (!sharedApplicationStaged && _chat == null)
              ? child ?? const SizedBox.shrink()
              : StagedNotificationPanel(
                  source: _notifications!, chat: _chat,
                  openInbox: () => _router.go('/notifications'),
                  refreshHints: _notificationHints,
                  onInboxChanged: _refreshOpenInbox,
                  openCall: (id, video) {
                    final navigator = _router.routerDelegate.navigatorKey.currentState;
                    if (_chat != null && navigator != null && widget.sessionNavigationGuard?.canAccessProtectedRoutes == true) {
                      unawaited(navigator.push<void>(MaterialPageRoute<void>(builder: (_) => ChatFLiveRoom(read: _chat!, kind: 'staff', sessionId: id, video: video))));
                    }
                  },
                  child: child ?? const SizedBox.shrink(),
                ),
        )),
      ),
      ),
    );
  }
}
