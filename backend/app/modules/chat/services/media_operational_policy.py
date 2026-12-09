"""Explicit media deployment boundary. No process, DB, network or config mutation.

An operational request is not operational approval. The single-process staged
native owner cannot yet safely be installed into a multi-worker deployment.
Keep the experimental gates independent until a reviewed supervisor exists.
"""
from __future__ import annotations

STAGED_FLAGS = frozenset({
    'CHAT_MEDIA_STAGED_ENABLED', 'CHAT_MEDIA_LAN_STAGED_ENABLED',
    'CHAT_LIVE_STAGED_ENABLED', 'CHAT_PATIENT_COMMUNICATION_STAGED_ENABLED',
    'CHAT_MEDIA_ENABLED', 'CHAT_CAPTURE_STAGED_ENABLED',
    'WIN09_CHAT_IMAGE_IMPORT_ENABLED', 'CHAT_G_NOTIFICATIONS_STAGED_ENABLED',
    'CHAT_G_LONG_STAFF_SESSIONS_ENABLED',
})

# These are engineering holds, not client-configurable approvals.
OPERATIONAL_HOLDS = (
    'SUPERVISOR_SINGLE_OWNER_AND_WORKER_CONTROL',
    'DATABASE_SCOPED_ATTENDANCE_RECOVERY',
    'REMOTE_TRANSPORT_AND_RELAY_VERIFICATION',
    'NATIVE_DEVICE_AND_CONSENT_ACCEPTANCE',
    'OPERATIONAL_POLICY_AND_RELEASE_REVIEW',
)


def staged_enabled(app, flag):
    """Strict booleans and a closed flag vocabulary; never infer production access."""
    return (flag in STAGED_FLAGS and app.testing is True
            and app.config.get(flag) is True)


def deployment_status(app):
    """Operator-side diagnostic only; never serialize as a client entitlement.

    No keys, paths, addresses, URLs or provider secrets are returned. No active
    provider health or live participant permission is claimed by this snapshot.
    """
    requested = app.config.get('CHAT_MEDIA_OPERATIONAL_ENABLED') is True
    return {
        'mode': 'synthetic_staged' if app.testing is True else 'operational_held',
        'operational_requested': requested,
        'operational_activation_allowed': False,
        'operational_holds': OPERATIONAL_HOLDS,
        'staged_features': {flag: staged_enabled(app, flag) for flag in sorted(STAGED_FLAGS)},
        'provider_health_verified': False,
        'remote_turn_verified': False,
    }
