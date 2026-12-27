import 'dart:async';

import 'package:clinic_system_pro/features/shared_application/presentation/shared_application_layout.dart';
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:flutter/foundation.dart' as platform show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:go_router/go_router.dart';

import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_remote_data_source.dart';
import 'package:clinic_system_pro/features/auth/data/google_desktop_identity.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_mfa_challenge.dart';

/// Mobile Google login and local session-status screen.
///
/// Google account acquisition, backend verification, and app session
/// persistence remain separate steps. A session is shown as ready only after
/// the backend exchange succeeds and the coordinator saves the token pair.
class GoogleLoginScreen extends StatefulWidget {
  const GoogleLoginScreen({
    super.key,
    required this.acquireGoogleIdToken,
    required this.authRemoteDataSource,
    required this.sessionCoordinator,
    this.enableNativeGoogleSignIn = true,
    this.enableDesktopGoogleSignIn = false,
    this.acquireDesktopGoogleIdToken,
    this.sessionNavigationGuard,
    this.onSessionEnding,
    this.onSessionChanged,
  });

  final Future<String?> Function() acquireGoogleIdToken;
  final AuthRemoteDataSource authRemoteDataSource;
  final AuthSessionCoordinator sessionCoordinator;

  /// Native Google SDK is restricted to Android/iOS. Desktop uses backend password auth.
  final bool enableNativeGoogleSignIn;

  /// Browser-based Google login is available only when explicitly wired.
  final bool enableDesktopGoogleSignIn;
  final Future<DesktopGoogleIdentity?> Function()? acquireDesktopGoogleIdToken;
  final SessionNavigationGuard? sessionNavigationGuard;
  final FutureOr<void> Function()? onSessionEnding;
  final VoidCallback? onSessionChanged;

  @override
  State<GoogleLoginScreen> createState() => _GoogleLoginScreenState();
}

class _GoogleLoginScreenState extends State<GoogleLoginScreen> {
  AuthSessionState? _sessionState;
  bool _restoring = true;
  bool _busy = false;
  String? _errorMessage;
  String? _statusMessage;
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _showEmailPassword = false;
  AuthMfaChallenge? _pendingMfa;
  int? _pendingMfaRevision;
  final _mfaFactorController = TextEditingController();

  @override
  void initState() {
    super.initState();
    widget.sessionNavigationGuard?.addListener(_handleNavigationStatusChanged);
    unawaited(_restoreSession());
  }

  @override
  void dispose() {
    widget.sessionNavigationGuard?.removeListener(
      _handleNavigationStatusChanged,
    );
    _emailController.dispose();
    _passwordController.dispose();
    _mfaFactorController.dispose();
    _pendingMfa = null;
    super.dispose();
  }

  void _handleNavigationStatusChanged() {
    if (!mounted) return;
    final status = widget.sessionNavigationGuard?.status;
    if (status == SessionNavigationStatus.invalidated) {
      setState(() {
        _pendingMfa = null;
        _mfaFactorController.clear();
        _sessionState = const AuthSessionState.recoveryRequired();
        _restoring = false;
        _errorMessage = 'Your session is no longer valid. Clear local session data before signing in.';
        _statusMessage = null;
      });
    } else if (status == SessionNavigationStatus.signedOut) {
      setState(() {
        _pendingMfa = null;
        _mfaFactorController.clear();
        _sessionState = const AuthSessionState.signedOut();
        _restoring = false;
        _errorMessage = null;
        _statusMessage = null;
      });
    }
  }

  void _applyNavigationState(AuthSessionState state) {
    final guard = widget.sessionNavigationGuard;
    if (guard == null) return;
    if (state.disposition == AuthSessionDisposition.ready) {
      guard.markSessionAvailable();
    } else if (state.disposition == AuthSessionDisposition.signedOut) {
      guard.markSignedOut();
    } else {
      guard.invalidate();
    }
  }

  Future<void> _restoreSession() async {
    if (widget.sessionNavigationGuard?.requiresLocalRecovery ?? false) {
      if (!mounted) return;
      setState(() {
        _sessionState = const AuthSessionState.recoveryRequired();
        _restoring = false;
        _errorMessage =
            'Your session requires local recovery before signing in.';
      });
      return;
    }
    try {
      final restored = await widget.sessionCoordinator.restoreSession();
      if (!mounted) return;
      if (widget.sessionNavigationGuard?.requiresLocalRecovery ?? false) {
        setState(() {
          _sessionState = const AuthSessionState.recoveryRequired();
          _restoring = false;
          _errorMessage =
              'Your session requires local recovery before signing in.';
        });
        return;
      }
      _applyNavigationState(restored);
      setState(() {
        _sessionState = restored;
        _restoring = false;
      });
    } catch (_) {
      if (!mounted) return;
      widget.sessionNavigationGuard?.invalidate();
      setState(() {
        _sessionState = const AuthSessionState.recoveryRequired();
        _restoring = false;
        _errorMessage =
            'We could not safely read your saved session. '
            'Clear local session data before signing in.';
      });
    }
  }

  Future<AuthSessionState> _restoreOrRequireRecovery() async {
    if (widget.sessionNavigationGuard?.requiresLocalRecovery ?? false) {
      return const AuthSessionState.recoveryRequired();
    }
    try {
      final restored = await widget.sessionCoordinator.restoreSession();
      // Invalidation may happen while secure storage/session restoration is
      // pending. Never let that stale completion reopen protected navigation.
      if (widget.sessionNavigationGuard?.requiresLocalRecovery ?? false) {
        return const AuthSessionState.recoveryRequired();
      }
      return restored;
    } catch (_) {
      return const AuthSessionState.recoveryRequired();
    }
  }

  Future<void> _signIn() async {
    if ((!widget.enableNativeGoogleSignIn &&
            !widget.enableDesktopGoogleSignIn) ||
        _busy ||
        _restoring) {
      return;
    }

    final navigationGuard = widget.sessionNavigationGuard;
    if (navigationGuard?.requiresLocalRecovery ?? false) return;
    final navigationRevision = navigationGuard?.revision;

    setState(() {
      _busy = true;
      _errorMessage = null;
      _statusMessage = null;
    });

    String wd01AuthStage = 'google_browser_callback_or_token';
    try {
      final AuthTokenResponse tokens;
      if (widget.enableDesktopGoogleSignIn) {
        final identity = await widget.acquireDesktopGoogleIdToken?.call();
        if (identity == null) {
          if (!mounted) return;
          setState(() {
            _busy = false;
            _statusMessage = 'Sign-in cancelled.';
          });
          return;
        }
        wd01AuthStage = 'flask_desktop_auth_exchange';
        if (identity.authorizationCode != null) {
          tokens = await widget.authRemoteDataSource
              .loginWithDesktopGoogleAuthorizationCode(
                code: identity.authorizationCode!,
                codeVerifier: identity.codeVerifier!,
                redirectUri: identity.redirectUri!,
                nonce: identity.nonce,
              );
        } else {
          tokens = await widget.authRemoteDataSource
              .loginWithDesktopGoogleIdToken(
                idToken: identity.idToken,
                nonce: identity.nonce,
              );
        }
      } else {
        final idToken = await widget.acquireGoogleIdToken();
        if (idToken == null) {
          if (!mounted) return;
          setState(() {
            _busy = false;
            _statusMessage = 'Sign-in cancelled.';
          });
          return;
        }
        tokens = await widget.authRemoteDataSource.loginWithGoogleIdToken(
          idToken: idToken,
        );
      }

      wd01AuthStage = 'secure_session_persistence';
      final authenticated = await widget.sessionCoordinator
          .persistAuthenticatedSession(tokens);

      if (navigationGuard != null &&
          navigationGuard.revision != navigationRevision) {
        final currentState =
            navigationGuard.status == SessionNavigationStatus.signedOut
            ? const AuthSessionState.signedOut()
            : const AuthSessionState.recoveryRequired();
        if (!mounted) return;
        setState(() {
          _sessionState = currentState;
          _busy = false;
          _errorMessage =
              currentState.disposition ==
                  AuthSessionDisposition.recoveryRequired
              ? 'Session state changed during sign-in. Clear local session data before continuing.'
              : null;
          _statusMessage = null;
        });
        return;
      }

      navigationGuard?.markSessionAvailable();
      widget.onSessionChanged?.call();

      if (!mounted) return;
      setState(() {
        _sessionState = authenticated;
        _busy = false;
        _statusMessage = 'Signed in securely.';
      });
    } on AuthMfaChallenge catch (challenge) {
      if (!mounted) return;
      setState(() {
        _pendingMfa = challenge;
        _pendingMfaRevision = navigationRevision;
        _busy = false;
        _errorMessage = null;
        _statusMessage = 'Verify your authenticator to continue.';
      });
    } catch (error) {
      // Only static, allowlisted diagnostics. Never render raw exceptions,
      // browser callback URLs, Google tokens, or backend response bodies.
      final wd01Diagnostic = switch (error.toString()) {
        'Bad state: Google token exchange failed.' =>
          'google_token_exchange_rejected',
        'Bad state: WD01 Google token error: google_token_invalid_client' =>
          'google_token_invalid_client',
        'Bad state: WD01 Google token error: google_token_invalid_grant' =>
          'google_token_invalid_grant',
        'Bad state: WD01 Google token error: google_token_invalid_request' =>
          'google_token_invalid_request',
        'Bad state: WD01 Google token error: google_token_unauthorized_client' =>
          'google_token_unauthorized_client',
        'Bad state: WD01 Google token error: google_token_redirect_uri_mismatch' =>
          'google_token_redirect_uri_mismatch',
        'Bad state: WD01 Google token error: google_token_unsupported_grant_type' =>
          'google_token_unsupported_grant_type',
        'Bad state: WD01 Google token error: google_token_access_denied' =>
          'google_token_access_denied',
        'Bad state: WD01 Google token error: google_token_temporarily_unavailable' =>
          'google_token_temporarily_unavailable',
        'Bad state: WD01 Google token error: google_token_invalid_scope' =>
          'google_token_invalid_scope',
        'Bad state: WD01 Google token error: google_token_error_unclassified' =>
          'google_token_error_unclassified',
        'Bad state: Google returned no valid ID token.' =>
          'google_id_token_missing',
        'Bad state: Unexpected Google token response.' =>
          'google_token_response_invalid',
        'Bad state: Google returned no valid authorization code.' =>
          'google_auth_code_missing',
        'Bad state: Google authorization was not completed.' =>
          'google_authorization_error',
        'Bad state: Google sign-in timed out. Try again.' =>
          'google_oauth_timeout',
        _ => wd01AuthStage,
      };
      final restored = await _restoreOrRequireRecovery();
      _applyNavigationState(restored);
      if (!mounted) return;

      setState(() {
        _sessionState = restored;
        _busy = false;
        _errorMessage =
            const bool.fromEnvironment('WD01_AUTH_DIAGNOSTICS') &&
                widget.enableDesktopGoogleSignIn
            ? 'WD01 sign-in diagnostic: $wd01Diagnostic.'
            : error is ApiException && error.statusCode == 409
            ? 'An account already exists or its Google identity differs. Sign in with the existing method, then link Google in Profile and clinic.'
            : error is ApiException && error.statusCode == 429
            ? 'Too many sign-in attempts. Wait before trying again.'
            : 'Google sign-in could not be completed. '
                  'Check your connection or configuration and try again.';
      });
    }
  }

  /// Password sign-in reuses the same session coordinator, revision gate and
  /// post-authentication navigation as Google sign-in. No parallel token store.
  Future<void> _signInWithEmail() async {
    if (_busy || _restoring) return;
    final guard = widget.sessionNavigationGuard;
    if (guard?.requiresLocalRecovery ?? false) return;
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    if (!email.contains('@') || email.length > 254 || password.isEmpty) {
      setState(() {
        _errorMessage = 'Enter your email and password.';
      });
      return;
    }
    final revision = guard?.revision;
    setState(() {
      _busy = true;
      _errorMessage = null;
      _statusMessage = null;
    });
    try {
      final tokens = await widget.authRemoteDataSource.login(
        email: email,
        password: password,
      );
      final authenticated = await widget.sessionCoordinator
          .persistAuthenticatedSession(tokens);
      if (guard != null && guard.revision != revision) {
        final currentState = guard.status == SessionNavigationStatus.signedOut
            ? const AuthSessionState.signedOut()
            : const AuthSessionState.recoveryRequired();
        if (!mounted) return;
        setState(() {
          _sessionState = currentState;
          _busy = false;
          _errorMessage =
              currentState.disposition ==
                  AuthSessionDisposition.recoveryRequired
              ? 'Session state changed during sign-in. Clear local session data before continuing.'
              : null;
          _statusMessage = null;
        });
        return;
      }
      guard?.markSessionAvailable();
      widget.onSessionChanged?.call();
      if (!mounted) return;
      setState(() {
        _sessionState = authenticated;
        _busy = false;
        _statusMessage = 'Signed in securely.';
      });
    } on AuthMfaChallenge catch (challenge) {
      if (!mounted) return;
      setState(() {
        _pendingMfa = challenge;
        _pendingMfaRevision = revision;
        _busy = false;
        _errorMessage = null;
        _statusMessage = 'Verify your authenticator to continue.';
      });
    } catch (error) {
      final restored = await _restoreOrRequireRecovery();
      _applyNavigationState(restored);
      if (!mounted) return;
      setState(() {
        _sessionState = restored;
        _busy = false;
        _errorMessage = error is ApiException ? switch(error.statusCode) {
          401 => 'Email or password not accepted. Check your credentials.',
          429 => 'Too many sign-in attempts. Wait before trying again.',
          _ => error.kind == ApiFailureKind.connection || error.kind == ApiFailureKind.timeout
            ? 'Connection could not be verified. Check the configured HTTPS endpoint and certificate.'
            : 'Email sign-in could not be completed. Check your credentials or connection.',
        } : 'Email sign-in could not be completed. Check your credentials or connection.';
      });
    } finally {
      if (mounted) _passwordController.clear();
    }
  }

  Future<void> _completeMfa() async {
    final pending = _pendingMfa;
    if (pending == null || _busy || _restoring) return;
    final factor = _mfaFactorController.text.trim().toUpperCase();
    if (!RegExp(r'^(?:[0-9]{6}|[A-Z2-7]{32})$').hasMatch(factor)) {
      setState(() => _errorMessage = 'Enter a valid authenticator or recovery code.');
      return;
    }
    final guard = widget.sessionNavigationGuard;
    final revision = _pendingMfaRevision;
    setState(() {
      _busy = true;
      _errorMessage = null;
    });
    try {
      if (guard != null && guard.revision != revision) {
        throw StateError('Session changed during MFA.');
      }
      final tokens = await widget.authRemoteDataSource.completeMfa(
        challengeToken: pending.challengeToken,
        factor: factor,
      );
      if (guard != null && guard.revision != revision) {
        throw StateError('Session changed during MFA.');
      }
      final authenticated = await widget.sessionCoordinator
          .persistAuthenticatedSession(tokens);
      if (guard != null && guard.revision != revision) {
        _applyNavigationState(const AuthSessionState.recoveryRequired());
        return;
      }
      guard?.markSessionAvailable();
      widget.onSessionChanged?.call();
      if (!mounted) return;
      setState(() {
        _pendingMfa = null;
        _pendingMfaRevision = null;
        _sessionState = authenticated;
        _statusMessage = 'Signed in securely.';
        _busy = false;
      });
    } catch (_) {
      // Backend consumes the challenge even for invalid factors; no automatic
      // retry or secret-bearing diagnostics are allowed.
      if (!mounted) return;
      setState(() {
        _pendingMfa = null;
        _pendingMfaRevision = null;
        _errorMessage = 'MFA verification was not confirmed. Sign in again.';
        _busy = false;
      });
    } finally {
      _mfaFactorController.clear();
    }
  }

  Widget _buildMfaChallenge() => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const Text('Additional authentication required',
          key: ValueKey('g05-mfa-challenge-title')),
      const SizedBox(height: 16),
      TextField(
        key: const ValueKey('g05-mfa-factor'),
        controller: _mfaFactorController,
        enabled: !_busy,
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        decoration: const InputDecoration(
            labelText: 'Authenticator or recovery code'),
      ),
      const SizedBox(height: 12),
      FilledButton(
        key: const ValueKey('g05-mfa-submit'),
        onPressed: _busy ? null : _completeMfa,
        child: Text(_busy ? 'Verifying...' : 'Verify'),
      ),
      TextButton(
        key: const ValueKey('g05-mfa-cancel'),
        onPressed: _busy ? null : () => setState(() {
          _pendingMfa = null;
          _pendingMfaRevision = null;
          _mfaFactorController.clear();
          _statusMessage = 'MFA challenge cancelled. Sign in again.';
        }),
        child: const Text('Cancel and sign in again'),
      ),
    ],
  );

  Future<void> _signOut() async {
    if (_busy || _restoring) return;

    setState(() {
      _busy = true;
      _errorMessage = null;
      _statusMessage = null;
    });

    // Close protected navigation immediately, before waiting for replay to stop.
    widget.sessionNavigationGuard?.invalidate();

    try {
      await widget.onSessionEnding?.call();
      final result = await widget.sessionCoordinator.logoutSession();
      final restored = await widget.sessionCoordinator.restoreSession();
      _applyNavigationState(restored);

      if (!mounted) return;

      final message = switch (result.remoteStatus) {
        AuthLogoutRemoteStatus.confirmed =>
          'Signed out. The server confirmed logout.',
        AuthLogoutRemoteStatus.uncertain => 'Signed out on this device. Server revocation could not be confirmed.',
        AuthLogoutRemoteStatus.notAttempted =>
          'Local session cleared. Server logout was not attempted.',
      };

      setState(() {
        _sessionState = restored;
        _busy = false;
        _statusMessage = message;
      });
    } catch (_) {
      widget.sessionNavigationGuard?.invalidate();
      if (!mounted) return;
      setState(() {
        _sessionState = const AuthSessionState.recoveryRequired();
        _busy = false;
        _errorMessage =
            'We could not safely clear local session data. '
            'Sign-in remains disabled until storage recovery succeeds.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    final form = Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Icon(
                      Icons.local_hospital_outlined,
                      size: sharedApplicationStaged ? 30 : 48,
                      color: colors.primary,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Clinic System Pro',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    SizedBox(height: sharedApplicationStaged ? 14 : 24),
                    _buildSessionContent(context),
                    if (_errorMessage != null) ...[
                      const SizedBox(height: 16),
                      Text(
                        _errorMessage!,
                        key: const ValueKey('auth-error-message'),
                        textAlign: TextAlign.center,
                        style: TextStyle(color: colors.error),
                      ),
                    ],
                    if (_statusMessage != null) ...[
                      const SizedBox(height: 16),
                      Text(
                        _statusMessage!,
                        key: const ValueKey('auth-status-message'),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ],
                ),
              ),
            );
    return Scaffold(
      appBar: AppBar(
        title: const Text('Sign in'),
        actions: [
          if (sharedApplicationStaged) const WorkspaceAppearanceButton(),
        ],
      ),
      body: sharedApplicationStaged
          ? SharedSignInLayout(form: form)
          : Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: form,
                ),
              ),
            ),
    );
  }

  Widget _buildSessionContent(BuildContext context) {
    if (_restoring) {
      return const Column(
        children: [
          CircularProgressIndicator(key: ValueKey('auth-session-loading')),
          SizedBox(height: 12),
          Text('Checking saved session...'),
        ],
      );
    }

    final state = _sessionState;
    if (state == null) {
      return const Text('Session status is unavailable.');
    }

    switch (state.disposition) {
      case AuthSessionDisposition.signedOut:
        return _buildSignedOut();
      case AuthSessionDisposition.ready:
        return _buildReady(state.session!);
      case AuthSessionDisposition.recoveryRequired:
        return _buildRecoveryRequired();
    }
  }

  Widget _buildSignedOut() {
    if (_pendingMfa != null) return _buildMfaChallenge();
    final showEmail = !widget.enableNativeGoogleSignIn || _showEmailPassword;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text(
          'Sign in securely to continue.',
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 20),
        if (widget.enableNativeGoogleSignIn)
          OutlinedButton(
            key: const ValueKey('auth-r01-email-toggle'),
            onPressed: _busy
                ? null
                : () {
                    setState(() => _showEmailPassword = !_showEmailPassword);
                  },
            child: Text(
              _showEmailPassword
                  ? 'Hide email sign-in'
                  : 'Sign in with email and password',
            ),
          ),
        if (showEmail) ...[
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('auth-r01-login-email'),
            controller: _emailController,
            enabled: !_busy,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const [AutofillHints.email],
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'Email address'),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('auth-r01-login-password'),
            controller: _passwordController,
            enabled: !_busy,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(labelText: 'Password'),
            onSubmitted: (_) => _signInWithEmail(),
          ),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('auth-r01-email-sign-in'),
            onPressed: _busy ? null : _signInWithEmail,
            child: Text(_busy ? 'Signing in...' : 'Sign in with password'),
          ),
          TextButton(
            key: const ValueKey('auth-r01-forgot-link'),
            onPressed: _busy
                ? null
                : () => context.push<void>('/forgot-password'),
            child: const Text('Set or reset password'),
          ),
          if (widget.enableNativeGoogleSignIn ||
              widget.enableDesktopGoogleSignIn) ...[
            const SizedBox(height: 12),
            const Text('Or continue with Google', textAlign: TextAlign.center),
            const SizedBox(height: 12),
          ],
        ],
        if (!platform.kIsWeb && platform.defaultTargetPlatform == platform.TargetPlatform.windows &&
            !widget.enableDesktopGoogleSignIn)
          const Text('Google sign-in is not configured in this Windows build.'),
        if (widget.enableNativeGoogleSignIn || widget.enableDesktopGoogleSignIn)
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              key: const ValueKey('google-sign-in-button'),
              onPressed: _busy ? null : _signIn,
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.login),
              label: Text(_busy ? 'Signing in...' : 'Continue with Google'),
            ),
          ),
      ],
    );
  }

  Widget _buildReady(AuthTokenResponse session) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.check_circle_outline, size: 40, color: Colors.green),
        const SizedBox(height: 12),
        Text(
          'You are signed in',
          key: const ValueKey('authenticated-session'),
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        Text('Role: ${session.role}'),
        const SizedBox(height: 20),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            key: const ValueKey('p22-open-home-button'),
            onPressed: _busy ? null : () => context.push<void>('/home'),
            icon: const Icon(Icons.home_outlined),
            label: const Text('Open home'),
          ),
        ),
        if (const bool.fromEnvironment('CSP_WIN09_ACCOUNT_ENABLED') &&
            session.role.toUpperCase() == 'PATIENT')
          OutlinedButton.icon(onPressed: _busy ? null : () => context.push<void>('/account'),
            icon: const Icon(Icons.person_outline), label: const Text('Profile and patient enrollment')),
        const SizedBox(height: 12),
        if (const {
          'ADMIN',
          'DOCTOR',
          'NURSE',
          'RECEPTIONIST',
          'PHARMACIST',
          'LAB_TECHNICIAN',
          'PARAMEDIC',
          'EMT',
        }.contains(session.role.toUpperCase()))
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              key: const ValueKey('open-patient-directory-button'),
              onPressed: _busy ? null : () => context.push<void>('/patients'),
              icon: const Icon(Icons.people_outline),
              label: const Text('Open patient directory'),
            ),
          )
        else
          Text(
            session.role.toUpperCase() == 'PATIENT'
                ? 'Your account is registered as a patient. '
                      'A super administrator must assign an eligible staff '
                      'role before you can access staff workflows.'
                : 'The patient directory is not available for this role.',
            key: const ValueKey('directory-access-not-available'),
            textAlign: TextAlign.center,
          ),
        if (const <String>{
          'ADMIN',
          'SUPER_ADMIN',
          'DOCTOR',
          'NURSE',
          'PHARMACIST',
          'LAB_TECHNICIAN',
          'PARAMEDIC',
          'EMT',
        }.contains(session.role.toUpperCase())) ...[
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              key: const ValueKey('open-clinical-alerts-button'),
              onPressed: _busy
                  ? null
                  : () => context.push<void>('/clinical-safety'),
              icon: const Icon(Icons.notification_important_outlined),
              label: const Text('Open clinical alerts'),
            ),
          ),
        ],
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            key: const ValueKey('sign-out-button'),
            onPressed: _busy ? null : _signOut,
            icon: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.logout),
            label: Text(_busy ? 'Signing out...' : 'Sign out'),
          ),
        ),
      ],
    );
  }

  Widget _buildRecoveryRequired() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.warning_amber_rounded, size: 40, color: Colors.orange),
        const SizedBox(height: 12),
        Text(
          'Session recovery required',
          key: const ValueKey('session-recovery-required'),
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        const Text(
          'For your security, signing in is disabled until the local session '
          'state has been cleared.',
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 20),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            key: const ValueKey('clear-local-session-button'),
            onPressed: _busy ? null : _signOut,
            icon: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.cleaning_services_outlined),
            label: Text(_busy ? 'Clearing session...' : 'Clear local session'),
          ),
        ),
      ],
    );
  }
}
