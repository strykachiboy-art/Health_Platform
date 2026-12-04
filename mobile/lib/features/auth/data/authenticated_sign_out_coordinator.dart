import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/core/sync/operation_replay_scheduler.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/auth_remote_data_source.dart';

/// App-wide sign-out transaction. It never deletes the durable offline queue
/// or its encryption keys. Remote revocation can remain uncertain.
class AuthenticatedSignOutCoordinator {
  const AuthenticatedSignOutCoordinator({
    required this.sessionCoordinator,
    required this.sessionNavigationGuard,
    required this.replayScheduler,
  });

  final AuthSessionCoordinator sessionCoordinator;
  final SessionNavigationGuard sessionNavigationGuard;
  final OperationReplayScheduler replayScheduler;

  /// The caller supplies the reviewed screen identity and revision. Never
  /// dispatch for a different session or while replay is still active.
  Future<AuthSessionState> changePassword(
    int userId, int revision, String current, String next, String confirm,
  ) async {
    if (!AuthRemoteDataSource.validPasswordChange(current, next, confirm) ||
        !sessionNavigationGuard.canAccessProtectedRoutes ||
        sessionNavigationGuard.revision != revision) {
      return const AuthSessionState.recoveryRequired();
    }
    try {
      final restored = await sessionCoordinator.restoreSession();
      final actor = restored.session;
      if (restored.disposition != AuthSessionDisposition.ready ||
          actor == null || actor.userId != userId ||
          !sessionNavigationGuard.canAccessProtectedRoutes ||
          sessionNavigationGuard.revision != revision) {
        return const AuthSessionState.recoveryRequired();
      }
      sessionNavigationGuard.invalidate();
      final lockedRevision = sessionNavigationGuard.revision;
      replayScheduler.pause();
      bool active() => sessionNavigationGuard.revision == lockedRevision &&
          sessionNavigationGuard.status == SessionNavigationStatus.invalidated;
      await replayScheduler.pauseAndWait();
      if (!active()) {
        return const AuthSessionState.recoveryRequired();
      }
      final result = await sessionCoordinator.changePassword(
        expected: actor, currentPassword: current, newPassword: next,
        confirmPassword: confirm, active: active,
      );
      if (active() && result.disposition == AuthSessionDisposition.signedOut) {
        sessionNavigationGuard.markSignedOut();
      }
      return result;
    } on Object {
      return const AuthSessionState.recoveryRequired();
    }
  }

  /// Invalidates all protected routes synchronously, before any asynchronous
  /// replay drain, local token deletion or best-effort remote revocation.
  Future<AuthLogoutResult> signOut() async {
    sessionNavigationGuard.invalidate();
    replayScheduler.pause();
    try {
      await replayScheduler.pauseAndWait();
      final result = await sessionCoordinator.logoutSession();
      final after = await sessionCoordinator.restoreSession();
      if (after.disposition != AuthSessionDisposition.signedOut) {
        throw StateError('Local sign-out was not confirmed.');
      }
      sessionNavigationGuard.markSignedOut();
      return result;
    } on Object {
      // No recovery path is allowed to expose old-clinic views or restart
      // replay until secure session cleanup has been completed.
      sessionNavigationGuard.invalidate();
      rethrow;
    }
  }
}
