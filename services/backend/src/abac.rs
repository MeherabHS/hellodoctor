// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Attribute-Based Access Control.
//!
//! Role-level gating uses the canonical human ADMIN product role. Historical
//! legacy role values remain parseable but do not grant active capabilities.
//! A Content Admin (`domain::models::AdminLevel`) has only the actions listed
//! for one; every other Admin action, and every action open to any signed-in
//! account, needs a Founding Admin.
//! Resource-level ownership (a doctor reading only their own schedule, a patient reading
//! only their own appointment) is NOT expressed here — it is checked in the handler
//! after the resource is loaded, since it depends on data this function doesn't have.
//! Call `authorize()` as the first line of every protected handler.

use crate::auth_context::AuthContext;
use crate::domain::models::UserRole;
use crate::error::AppError;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Action {
    /// Any authenticated role (patient, doctor, or any admin) may browse/read — these
    /// still require a valid token, just not a specific role. Narrower per-resource
    /// ownership (e.g. "this appointment belongs to you") is enforced in the handler.
    AnyAuthenticated,

    BookAppointment,
    UploadPatientIntake,
    SubmitGrievance,
    SubmitHealthQuestion,
    PatientRead,
    PatientManageProfile,

    CompleteConsultation,
    UploadDoctorPrescription,
    DoctorRead,
    DoctorManageOwnSchedule,
    DoctorManageProfile,
    DoctorQna,
    DoctorArticles,

    ViewGrievanceQueue,
    AdjudicateGrievance,

    ViewAdminOverview,
    ManageDoctorCredentialing,
    ViewDoctorDossier,
    ViewCommandTelemetry,
    ManageSlots,
    ViewPatientDirectory,
    ViewPatientDossier,
    ManageProfessionalVerification,
    /// Compliance evidence: who accepted which Doctor Terms/Privacy/
    /// Professional Verification/Telemedicine document version, and when.
    /// A Doctor reading their own acceptance history is not this action —
    /// that's gated by `ctx.role == Doctor` plus ownership in the handler.
    ViewLegalAcceptances,
    ViewComplianceAlerts,
    InvestigateIdentity,
    ViewLogs,
    SimulateLog,

    /// Operational System Errors surface — a distinct area from `ViewLogs`
    /// (the existing generic `audit_events`-backed "Logs" screen): genuine
    /// backend technical failures, never clinical/service grievances. See
    /// docs/CHECKPOINT.md §8.
    ViewSystemErrors,
    AcknowledgeSystemError,
    ResolveSystemError,

    /// Detailed per-session call event timeline (reconnect/disconnect
    /// reconstruction, correlated grievances/system errors) — same role set
    /// as the grievance queue it's built to support investigating. See
    /// docs/CHECKPOINT.md §8.2.
    ViewConsultationTimeline,

    ExecuteDataRightsAction,

    /// Admin notification campaign authoring and lifecycle (create/edit/list/
    /// get/submit/approve/cancel) and the PII-safe audience-size preview.
    /// Dispatch itself is a separate, not-yet-built capability — see
    /// Milestone 6B/6C.
    ManageCampaigns,
    ManageArticles,
    /// Facilities & Services directory: create, edit, photos, publish, archive.
    ManageFacilities,
    /// Review (approve or flag) doctors' answers to patient questions.
    ReviewQnaAnswers,
    /// List Admins and invite, resend or revoke Admin invitations.
    ManageAdminTeam,
    /// Switch an Admin's or a Patient's account off, and on again.
    ManageAccountAccess,
    /// The month-by-month programme report that Admin Web saves as a file.
    ExportProgrammeReport,
    /// An Admin's own profile page: their account details and profile photo.
    AdminSelf,

    /// A Peer Navigator's own profile, slots and (later) requests and chats.
    PeerSelf,
    /// Admin review of Peer Navigators (approve, reject, suspend).
    ManagePeerNavigators,
}

pub fn authorize(ctx: &AuthContext, action: Action) -> Result<(), AppError> {
    use Action::*;
    use UserRole::*;

    let allowed = match action {
        AnyAuthenticated => ctx.role != Admin || ctx.is_founding_admin(),

        BookAppointment | UploadPatientIntake | SubmitGrievance | SubmitHealthQuestion
        | PatientRead | PatientManageProfile => {
            matches!(ctx.role, Patient)
        }

        CompleteConsultation | UploadDoctorPrescription => {
            matches!(ctx.role, Doctor)
        }

        DoctorRead | DoctorManageOwnSchedule | DoctorManageProfile | DoctorQna | DoctorArticles => {
            matches!(ctx.role, Doctor)
        }

        // All a Content Admin has.
        ViewAdminOverview | ManageArticles | ManageFacilities | AdminSelf => {
            matches!(ctx.role, Admin)
        }

        ViewGrievanceQueue
        | AdjudicateGrievance
        | ManageDoctorCredentialing
        | ManageProfessionalVerification
        | ViewDoctorDossier
        | ViewLegalAcceptances
        | ViewCommandTelemetry
        | ManageSlots
        | ViewPatientDirectory
        | ViewPatientDossier
        | ViewComplianceAlerts
        | InvestigateIdentity
        | ViewLogs
        | SimulateLog
        | ViewSystemErrors
        | AcknowledgeSystemError
        | ResolveSystemError
        | ViewConsultationTimeline
        | ExecuteDataRightsAction
        | ManageCampaigns
        | ReviewQnaAnswers
        | ManageAdminTeam
        | ManageAccountAccess
        | ExportProgrammeReport
        | ManagePeerNavigators => ctx.is_founding_admin(),

        PeerSelf => matches!(ctx.role, Peer),
    };

    if allowed {
        Ok(())
    } else if ctx.role == Admin {
        Err(AppError::Forbidden(
            "Only a Founding Admin can open this.".into(),
        ))
    } else {
        Err(AppError::Forbidden(format!(
            "Role {} is not permitted to perform this action.",
            ctx.role.as_str()
        )))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn admin(permissions: Vec<String>) -> AuthContext {
        AuthContext {
            user_id: crate::domain::ids::UserId::new(),
            role: UserRole::Admin,
            permissions,
            session_id: None,
            request_id: None,
        }
    }

    #[test]
    fn a_content_admin_has_the_numbers_and_the_content_only() {
        use Action::*;
        let founding = admin(vec!["admin:*".into()]);
        let content = admin(vec![]);
        for action in [
            ViewAdminOverview,
            ManageArticles,
            ManageFacilities,
            AdminSelf,
        ] {
            assert!(authorize(&founding, action).is_ok(), "{action:?}");
            assert!(authorize(&content, action).is_ok(), "{action:?}");
        }
        for action in [
            AnyAuthenticated,
            ViewGrievanceQueue,
            AdjudicateGrievance,
            ManageDoctorCredentialing,
            ManageProfessionalVerification,
            ViewDoctorDossier,
            ViewLegalAcceptances,
            ViewCommandTelemetry,
            ManageSlots,
            ViewPatientDirectory,
            ViewPatientDossier,
            ViewComplianceAlerts,
            InvestigateIdentity,
            ViewLogs,
            SimulateLog,
            ViewSystemErrors,
            AcknowledgeSystemError,
            ResolveSystemError,
            ViewConsultationTimeline,
            ExecuteDataRightsAction,
            ManageCampaigns,
            ReviewQnaAnswers,
            ManageAdminTeam,
            ManageAccountAccess,
            ExportProgrammeReport,
            ManagePeerNavigators,
        ] {
            assert!(authorize(&founding, action).is_ok(), "{action:?}");
            assert!(authorize(&content, action).is_err(), "{action:?}");
        }
        for action in [BookAppointment, DoctorRead, PeerSelf] {
            assert!(authorize(&founding, action).is_err(), "{action:?}");
        }
    }
}
