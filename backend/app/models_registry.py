# Core
from app.core.auth.user.models.user_model import User
from app.core.audit.models.audit_model import AuditLog
from app.core.idempotency.models.idempotency_model import IdempotencyRecord
from app.core.offline_operations.models.offline_operation_disposition_model import (
    OfflineOperationDisposition,
)


# Clinic
from app.modules.clinic.models.clinic_model import Clinic

from app.modules.clinic.models.organization_model import HospitalOrganization, TenantMembership, ClinicMembership
from app.modules.clinic.models.branding_model import OrganizationBranding, ClinicBranding

# Patient
from app.modules.patient.models.patient_model import (
    Patient,
    PatientFamilyMember,
    PatientInsurance,
    PatientVitals,
)

from app.modules.patient.problems.model import PatientProblem

# Staff
from app.modules.staff.models.staff_model import (
    Staff,
    PayrollRecord,
    LeaveRequest,
)

from app.modules.staff.models.excuse_model import Excuse

from app.modules.staff.models.staff_department_model import (
    StaffDepartment,
)

# Appointment
from app.modules.appointment.models.appointment_model import Appointment

# Consultation
from app.modules.consultation.models.consultation_model import (
    Consultation,
    ConsultationTemplate,
)

# Prescription
from app.modules.prescription.models.prescription_model import (
    Prescription,
    PrescriptionItem,
    DrugInteraction,
)

# Lab
from app.modules.lab.models.lab_model import (
    LabTest,
    LabOrder,
    LabOrderItem,
    LabReportPublication,
    LabReportCorrectionRejection,
)

# Pharmacy
from app.modules.pharmacy.models.pharmacy_model import (
    Drug,
    DrugBatch,
    DispenseRecord,
    DispenseItem,
)

# Billing
from app.modules.billing.models.billing_model import (
    Invoice,
    InvoiceItem,
    Payment,
    PaymentWebhookEvent,
)

# Ward
from app.modules.ward.models.ward_model import (
    Ward,
    Bed,
    Admission,
    WardTransfer,
)

# eMAR
from app.modules.emar.models.emar_model import (
    MedicationAdministration,
    MedicationAdministrationEvent,
)


# Nursing
from app.modules.nursing.models.nursing_model import (
    NursingCarePlan,
    NursingCareTask,
    NursingNote,
    NursingHandoff,
)
from app.modules.nursing.models.admission_care_assignment_model import AdmissionCareAssignment

# Clinical Orders
from app.modules.clinical_orders.models.imaging_order_model import (
    ImagingOrder,
)
from app.modules.clinical_orders.models.procedure_order_model import (
    ProcedureOrder,
)
from app.modules.clinical_orders.models.blood_product_order_model import (
    BloodProductOrder,
)
from app.modules.clinical_orders.models.diet_order_model import (
    DietOrder,
)
from app.modules.clinical_orders.models.nursing_order_model import (
    NursingOrder,
    NursingOrderExecution,
)

# Radiology RIS - inert domain records (no final signing or PACS)
from app.modules.radiology.models.ris_model import (
    RadiologyExam, RadiologyScheduledStep, RadiologyReport,
    RadiologyReportVersion, RadiologyStudyAssociation,
    RadiologyDicomIdentity, RadiologyWorklistPublication, RadiologyInterpretationGrant,
    RadiologyWorklistDelivery, RadiologyStagedAcquisition, RadiologyStagedCTStudy,
    RadiologyStagedReport, RadiologyStagedReportRelease,
)

# Surgery
from app.modules.surgery.models.surgical_case_model import SurgicalCase
from app.modules.surgery.models.theatre_model import (
    OperatingTheatre,
    TheatreBooking,
)
from app.modules.surgery.models.surgical_authorization_model import (
    SurgicalProfessionalPrivilege,
    SurgicalConsentEvidence,
)

from app.modules.surgery.models.surgical_checklist_model import SurgicalSafetyChecklistAttestation

from app.modules.surgery.models.anesthesia_model import (
    AnesthesiaPreoperativeAssessment,
    AnesthesiaBaselineObservation,
)

from app.modules.surgery.models.intraoperative_evidence_model import (
    SurgicalEvidenceJournal,
    SurgicalEvidenceEvent,
    SurgicalInstrumentCount,
)

from app.modules.surgery.models.surgical_material_trace_model import (
    SurgicalMaterialTrace,
)

from app.modules.surgery.models.pacu_preparation_model import (
    SurgicalPacuPreparation,
    SurgicalPacuObservation,
)

from app.modules.surgery.models.operative_report_model import (
    SurgicalOperativeReport,
    SurgicalOperativeSignature,
)

from app.modules.surgery.models.surgical_clinical_reference_model import (
    SurgicalClinicalReference,
)

# Medication Reconciliation
from app.modules.medication_reconciliation.models.medication_reconciliation_model import (
    MedicationReconciliation,
    MedicationReconciliationItem,
)

# Discharge Summary
from app.modules.ward.models.discharge_summary_model import (
    DischargeSummary,
)

# Clinical Records
from app.modules.clinical_records.models.clinical_record_amendment_model import (
    ClinicalRecordAmendment,
)

# Inventory
from app.modules.inventory.models.inventory_model import (
    InventoryItem,
    InventorySupplier,
    StockMovement,
)

# Reports
from app.modules.reports.models.reports_model import GeneratedReport

# AI
from app.modules.ai.models.ai_model import AILog

# Ambulance
from app.modules.ambulance.models.ambulance_model import (
    AmbulanceVehicle,
    AmbulanceTrip,
)

# HIE
from app.modules.hie.models.hie_model import (
    HIEIntegration,
    HIESubmission,
)

# Notifications
from app.core.notifications.models.notification_models import Notification

# Clinic Settings
from app.modules.settings.models.clinic_settings import ClinicSettings

# Integration
from app.modules.settings.models.integration_config import IntegrationConfig

# Google Auth
from app.core.auth.user.models.user_auth_identity_model import UserAuthIdentity

# SA-SEC-01: inert MFA schema; no provider registration or migration
from app.core.auth.user.models.super_admin_mfa_model import (
    SuperAdminMfaEnrollment,
    SuperAdminMfaRecoveryCode,
)

# User Device
from app.core.auth.user.models.user_device_model import UserDevice

# Asset Control
from app.modules.asset_control.models.asset_model import Asset
from app.modules.asset_control.models.asset_history_model import AssetHistory
from app.modules.asset_control.models.asset_assignment_model import AssetAssignment
from app.modules.asset_control.models.asset_maintenance_model import AssetMaintenance

# Chat
from app.modules.chat.models.conversation_model import Conversation
from app.modules.chat.models.admission_case_conversation_model import AdmissionCaseConversation
from app.modules.chat.models.admission_case_chat_sync_request_model import AdmissionCaseChatSyncRequest
from app.modules.chat.models.conversation_participant_model import (
    ConversationParticipant,
)

# Emergency Access
from app.core.emergency_access.models.emergency_access_model import (
    EmergencyAccessGrant,
)
from app.core.emergency_access.models.consent_guard_model import (
    ConsentGuardEvaluation,
)

# Clinical Safety
from app.core.clinical_safety.models.clinical_rule_model import (
    ClinicalRule,
)
from app.core.clinical_safety.models.clinical_alert_model import (
    ClinicalAlert,
)
from app.core.clinical_safety.models.alert_acknowledgement_model import (
    AlertAcknowledgement,
)

from app.modules.chat.models.message_model import Message
from app.modules.chat.models.message_attachment_model import MessageAttachment
from app.modules.chat.models.message_mention_model import MessageMention
from app.modules.chat.models.message_pin_model import MessagePin
from app.modules.chat.models.message_read_receipt_model import MessageReadReceipt
from app.modules.chat.models.message_reaction_model import MessageReaction
from app.modules.chat.models.message_revision_model import MessageRevision
from app.modules.chat.models.chat_outbox_model import ChatOutbox
from app.modules.chat.models.chat_usage_model import ChatUsage

# Feedback
from app.modules.feedback.models.feedback_model import Feedback
from app.modules.feedback.models.feedback_comment_model import FeedbackComment
from app.modules.feedback.models.feedback_reaction_model import FeedbackReaction

# Department
from app.modules.department.models.department_model import Department

from app.modules.clinical_orders.models.blood_product_issued_unit_model import BloodProductIssuedUnit
from app.modules.clinical_orders.models.blood_product_lab_followup_model import BloodProductLabFollowup
from app.modules.blood_bank.models.blood_bank_model import BloodDonor, BloodDonation, BloodUnit, BloodStockThreshold, BloodTransfusionBarcodeEvent, BloodTransfusion
from app.modules.blood_bank.models_extra import BloodSupplier, BloodReleaseEvidence, BloodCompatibilityEvidence, BloodReactionEvidence, BloodRecallEvidence, BloodReturnEvidence

from app.modules.blood_bank.models_acceptance import BloodLabArtifact, BloodLabVerification, BloodInvestigationEvent, BloodSafetyInbox, BloodPatientRelease

from app.modules.chat.models.live_session_model import LiveSession, LiveSessionParticipant

__all__ = [
    "LiveSession",
    "LiveSessionParticipant",
    "BloodLabArtifact",
    "BloodLabVerification",
    "BloodInvestigationEvent",
    "BloodSafetyInbox",
    "BloodPatientRelease",
    'BloodDonor',
    'BloodDonation',
    'BloodUnit',
    'BloodStockThreshold',
    'BloodTransfusionBarcodeEvent',
    'BloodTransfusion',
    'BloodSupplier',
    'BloodReleaseEvidence',
    'BloodCompatibilityEvidence',
    'BloodReactionEvidence',
    'BloodRecallEvidence',
    'BloodReturnEvidence',
    'BloodProductIssuedUnit',
    'BloodProductLabFollowup',

    # Core
    "User",
    "AuditLog",
    "IdempotencyRecord",
    "OfflineOperationDisposition",


    # Clinic
    "Clinic",
    "OrganizationBranding",
    "ClinicBranding",
    "HospitalOrganization",
    "TenantMembership",
    "ClinicMembership",

    # Patient
    "Patient",
    "PatientProblem",
    "PatientFamilyMember",
    "PatientInsurance",
    "PatientVitals",

    # Staff
    "Staff",
    "StaffDepartment",
    "PayrollRecord",
    "LeaveRequest",
    "Excuse",

    # Appointment
    "Appointment",

    # Consultation
    "Consultation",
    "ConsultationTemplate",

    # Prescription
    "Prescription",
    "PrescriptionItem",
    "DrugInteraction",

    # Lab
    "LabTest",
    "LabOrder",
    "LabOrderItem",
    "LabReportPublication",
    "LabReportCorrectionRejection",

    # Pharmacy
    "Drug",
    "DrugBatch",
    "DispenseRecord",
    "DispenseItem",

    # Billing
    "Invoice",
    "InvoiceItem",
    "Payment",
    "PaymentWebhookEvent",

    # Ward
    "Ward",
    "Bed",
    "Admission",
    "WardTransfer",

    # eMAR
    "MedicationAdministration",
    "MedicationAdministrationEvent",


    # Nursing
    "NursingCarePlan",
    "NursingCareTask",
    "NursingNote",
    "NursingHandoff",
    "AdmissionCareAssignment",

    # Clinical Orders
    "ImagingOrder",
    "ProcedureOrder",
    "BloodProductOrder",
    "DietOrder",
    "NursingOrder",
    "NursingOrderExecution",

    # Surgery
    "SurgicalCase",
    "OperatingTheatre",
    "TheatreBooking",
    "SurgicalProfessionalPrivilege",
    "SurgicalConsentEvidence",

    "SurgicalSafetyChecklistAttestation",
    "AnesthesiaPreoperativeAssessment",
    "AnesthesiaBaselineObservation",
    "SurgicalEvidenceJournal",
    "SurgicalEvidenceEvent",
    "SurgicalInstrumentCount",
    "SurgicalMaterialTrace",
    "SurgicalPacuPreparation",
    "SurgicalPacuObservation",
    "SurgicalOperativeReport",
    "SurgicalOperativeSignature",
    "SurgicalClinicalReference",
    # Medication Reconciliation
    "MedicationReconciliation",
    "MedicationReconciliationItem",

    # Discharge Summary
    "DischargeSummary",

    # Clinical Records
    "ClinicalRecordAmendment",

    # Inventory
    "InventoryItem",
    "InventorySupplier",
    "StockMovement",

    # Reports
    "GeneratedReport",

    # AI
    "AILog",

    # Ambulance
    "AmbulanceVehicle",
    "AmbulanceTrip",

    # HIE
    "HIEIntegration",
    "HIESubmission",

    # Notifications
    "Notification",

    # Settings
    "ClinicSettings",
    "IntegrationConfig",

    # Authentication
    "UserAuthIdentity",
    "SuperAdminMfaEnrollment",
    "SuperAdminMfaRecoveryCode",

    # User Devices
    "UserDevice",

    # Asset Control
    "Asset",
    "AssetHistory",
    "AssetAssignment",
    "AssetMaintenance",
    
    # Emergency Access
    "EmergencyAccessGrant",
    "ConsentGuardEvaluation",
    
    # Clinical Safety
    "ClinicalRule",
    "ClinicalAlert",
    "AlertAcknowledgement",

    # Chat
    "Conversation",
    "AdmissionCaseConversation",
    "AdmissionCaseChatSyncRequest",
    "ConversationParticipant",
    "Message",
    "MessageAttachment",
    "MessageMention",
    "MessagePin",
    "MessageReadReceipt",
    "MessageReaction",
    "MessageRevision",
    "ChatOutbox",
    "ChatUsage",
    
    # Feedback
    "Feedback",
    "FeedbackComment",
    "FeedbackReaction",
    
    # Department
    "Department",
]

from app.modules.chat.models.case_meeting_model import CaseMeetingGrant, MeetingEntry
__all__ += ["CaseMeetingGrant", "MeetingEntry"]

from app.modules.chat.models.patient_consultation_session_model import PatientCommunicationSession, PatientCommunicationClinician
__all__ += ["PatientCommunicationSession", "PatientCommunicationClinician"]

from app.modules.chat.models.media_attendance_model import MediaAttendance
__all__ += ["MediaAttendance"]

from app.modules.printing.services.verification import PrintIssuance
__all__.append("PrintIssuance")


# RBAC-PROFILE-01 B1: inert evidence schema, no grant consumer.
from app.modules.access_control.support_profile_foundation import register_review_table
from app.extensions import db as _rbac_profile_db
register_review_table(_rbac_profile_db.metadata)

# RBAC-PROFILE-01 B2: staged policy schema, no role conversion.
from app.modules.access_control.support_profile_policy import register_policy_tables
register_policy_tables(_rbac_profile_db.metadata)

# RBAC-PROFILE-01 B3: reviewed conversion receipt.
from app.modules.access_control.support_role_transition import register_conversion_table
register_conversion_table(_rbac_profile_db.metadata)

# RBAC-PROFILE-01 B4: reviewed new-account receipts.
from app.modules.access_control.support_onboarding import register_onboarding_table
register_onboarding_table(_rbac_profile_db.metadata)

# S1-B staged, independent control-plane schema.
from app.modules.saas_control.schema import register_tables as _register_saas_s1b
_register_saas_s1b(_rbac_profile_db.metadata)

# S2A staged append-only commercial policy.
from app.modules.saas_catalog.schema import register_tables as _register_saas_s2a
_register_saas_s2a(_rbac_profile_db.metadata)

from app.modules.saas_commitments.schema import register_tables as _register_saas_s2b
_register_saas_s2b(_rbac_profile_db.metadata)

from app.modules.saas_usage.schema import register_tables as _register_saas_s2c
_register_saas_s2c(_rbac_profile_db.metadata)

from app.modules.saas_support.schema import register_tables as _register_saas_s3a
_register_saas_s3a(_rbac_profile_db.metadata)

from app.modules.saas_support.media_schema import register_tables as _register_saas_s3b
_register_saas_s3b(_rbac_profile_db.metadata)

from app.modules.saas_success.schema import register_tables as _register_saas_s3c
_register_saas_s3c(_rbac_profile_db.metadata)

from app.modules.saas_management.schema import register_tables as _register_saas_s3d
_register_saas_s3d(_rbac_profile_db.metadata)

from app.modules.saas_governance.schema import register_tables as _register_saas_s3e
_register_saas_s3e(_rbac_profile_db.metadata)

from app.modules.saas_lifecycle.schema import register_tables as _register_saas_s3f
_register_saas_s3f(_rbac_profile_db.metadata)

# WG-E1 staged synthetic import receipts; no clinical route activation.
from app.modules.white_glove_migration.import_schema import register_tables as _register_wg_e1
_register_wg_e1(_rbac_profile_db.metadata)

from app.modules.white_glove_migration.authority_schema import register_tables as _register_wg_e2
_register_wg_e2(_rbac_profile_db.metadata)

# WG-E3A staged independent allergy review and durable receipt.
from app.modules.white_glove_migration.allergy_schema import register_tables as _register_wg_e3a
_register_wg_e3a(_rbac_profile_db.metadata)

from app.modules.white_glove_migration.encounter_schema import register_tables as _register_wg_e3b
_register_wg_e3b(_rbac_profile_db.metadata)

from app.modules.white_glove_migration.prescription_history_schema import register_tables as _register_wg_e3c
_register_wg_e3c(_rbac_profile_db.metadata)

from app.modules.white_glove_migration.lab_history_schema import register_tables as _register_wg_e3d
_register_wg_e3d(_rbac_profile_db.metadata)

from app.modules.white_glove_migration.invoice_history_schema import register_tables as _register_wg_e3e
_register_wg_e3e(_rbac_profile_db.metadata)
