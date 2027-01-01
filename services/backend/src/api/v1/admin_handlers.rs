// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::abac::{self, Action};
use crate::auth_context::AuthContext;
use crate::domain::ids::{DoctorProfileId, PatientProfileId, UserId};
use crate::domain::models::*;
use crate::error::AppError;
use crate::repository::{
    audit_repo, consultation_repo, directory_search, doctor_repo, grievance_repo, patient_repo,
    prescription_repo, system_error_repo, AppState, DbRole,
};
use crate::services::{data_rights_service, AuditLogEntry, AuditService, ConsultationService};
use axum::{
    extract::{Path, Query, State},
    response::IntoResponse,
    Json,
};
use chrono::{DateTime, Datelike, NaiveDate, Utc};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use uuid::Uuid;

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct IdentityTraceRequest {
    pub target_type: String,
    pub target_id: Uuid,
    pub reason: String,
}

/// IDs-only, scoped internal investigation. The database primitive authorizes
/// independently and records access atomically with retrieval.
pub async fn trace_identity(
    State(state): State<AppState>,
    ctx: AuthContext,
    Json(body): Json<IdentityTraceRequest>,
) -> Result<impl IntoResponse, AppError> {
    if let Err(error) = abac::authorize(&ctx, Action::InvestigateIdentity) {
        AuditService::log(
            &state,
            &ctx,
            AuditLogEntry::new(
                Some(ctx.user_id),
                ctx.role,
                "COMPLIANCE_TRACE_DENIED",
                "IDENTITY_TRACE",
                Some(body.target_id),
                "DENIED",
            ),
        )
        .await?;
        return Err(error);
    }
    crate::services::admin_step_up::require(&state, &ctx).await?;
    if !["USER", "PATIENT", "DOCTOR", "APPOINTMENT", "CONSULTATION"]
        .contains(&body.target_type.as_str())
        || !(8..=300).contains(&body.reason.trim().chars().count())
    {
        return Err(AppError::Validation(
            "Use an internal UUID target and an investigation reason of 8–300 characters.".into(),
        ));
    }
    let mut tx = state.begin_authed(&ctx).await?;
    let data: serde_json::Value = sqlx::query_scalar("SELECT compliance_trace($1,$2,$3)")
        .bind(body.target_type)
        .bind(body.target_id)
        .bind(body.reason.trim())
        .fetch_one(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(Json(ApiResponse {
        success: true,
        data,
    }))
}

#[derive(Debug, Serialize)]
pub struct ApiResponse<T> {
    pub success: bool,
    pub data: T,
}

#[derive(Debug, Deserialize)]
pub struct CreateDoctorRequest {
    pub email: String,
    pub full_name: String,
    pub license_number: String,
    pub primary_specialty: String,
    pub experience_years: i16,
    pub current_hospital: String,
    pub verified_phone: String,
    pub residential_address: Option<String>,
    pub qualifications: Option<Vec<String>>,
}

#[derive(Debug, Deserialize)]
pub struct SlotToggleRequest {
    pub slot_id: Option<Uuid>,
    pub doctor_id: Option<Uuid>,
    pub start_time: Option<DateTime<Utc>>,
    pub end_time: Option<DateTime<Utc>>,
    pub action: Option<String>, // "BLOCK", "UNBLOCK", "CREATE"
}

#[derive(Debug, Deserialize)]
pub struct SimulateLogRequest {
    pub action: String,
    pub subsystem: String,
    pub severity: String,
    pub error_summary: String,
    pub stack_trace: Option<String>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ProfessionalReviewRequest {
    pub note: Option<String>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct StandingChangeRequest {
    pub reason: String,
}

/// POST /api/v1/admin/doctors/:id/revoke
///
/// h22 remediation: the only code path that can ever move a VERIFIED Doctor
/// out of VERIFIED. Booked consultations stay as they are; the answer and the
/// dossier list them as `open_bookings` so an Admin can contact the patients.
pub async fn revoke_doctor_professional_registration(
    state: State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    Json(payload): Json<StandingChangeRequest>,
) -> Result<Json<ApiResponse<serde_json::Value>>, AppError> {
    let to = ProfessionalVerificationStatus::Revoked;
    change_doctor_standing(state, ctx, DoctorProfileId::from(id), payload, to).await
}

/// POST /api/v1/admin/doctors/:id/reinstate
///
/// Puts a withdrawn Doctor back (product owner, 2026-12-27). They stay off
/// duty until they turn it on themselves.
pub async fn reinstate_doctor_professional_registration(
    state: State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    Json(payload): Json<StandingChangeRequest>,
) -> Result<Json<ApiResponse<serde_json::Value>>, AppError> {
    let to = ProfessionalVerificationStatus::Verified;
    change_doctor_standing(state, ctx, DoctorProfileId::from(id), payload, to).await
}

/// VERIFIED -> REVOKED and back: password, required reason, the decision, the
/// Doctor's notification and the audit entry, in one transaction. The DB
/// trigger (guard_professional_verification) independently re-enforces these
/// two transitions, so no other target status can be reached from here.
async fn change_doctor_standing(
    State(state): State<AppState>,
    ctx: AuthContext,
    id: DoctorProfileId,
    payload: StandingChangeRequest,
    to: ProfessionalVerificationStatus,
) -> Result<Json<ApiResponse<serde_json::Value>>, AppError> {
    abac::authorize(&ctx, Action::ManageProfessionalVerification)?;
    crate::services::admin_step_up::require(&state, &ctx).await?;
    let revoking = to == ProfessionalVerificationStatus::Revoked;
    let (field, wrong_state) = if revoking {
        (
            "Revocation reason",
            "Only a currently verified Doctor can be revoked.",
        )
    } else {
        (
            "Reinstatement reason",
            "Only a Doctor whose verification was revoked can be reinstated.",
        )
    };
    let reason =
        crate::domain::validation::validate_admin_text_field(&payload.reason, field, 1000)?;
    if reason.trim().is_empty() {
        return Err(AppError::Validation(format!("{field} is required.")));
    }
    let mut tx = state.begin_authed(&ctx).await?;
    let doc = doctor_repo::find_by_id(&mut *tx, id)
        .await?
        .ok_or_else(|| AppError::NotFound("Doctor profile not found.".into()))?;
    let changed = if revoking {
        doctor_repo::revoke_professional_registration(&mut *tx, id, ctx.user_id, &reason).await?
    } else {
        doctor_repo::reinstate_professional_registration(&mut *tx, id, ctx.user_id, &reason).await?
    };
    if !changed {
        return Err(AppError::Conflict(wrong_state.into()));
    }
    let decision_id = Uuid::new_v4();
    let profile_id = id.into_inner();
    let action = if revoking {
        crate::services::NotificationService::notify_professional_verification_revoked(
            &mut tx,
            doc.user_id,
            profile_id,
            decision_id,
        )
        .await?;
        "DOCTOR_PROFESSIONAL_REVOKE"
    } else {
        crate::services::NotificationService::notify_professional_verification_restored(
            &mut tx,
            doc.user_id,
            profile_id,
            decision_id,
        )
        .await?;
        "DOCTOR_PROFESSIONAL_REINSTATE"
    };
    let open_bookings =
        doctor_repo::list_open_bookings(&mut *tx, id, state.config.agora_token_window_after_mins)
            .await?;
    AuditService::log_in_tx(
        &mut *tx,
        AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            action,
            "DOCTOR_PROFILE",
            Some(profile_id),
            "SUCCESS",
        )
        .with_reason(Some(reason))
        .with_before(serde_json::json!({"professional_verification_status": doc.professional_verification_status}))
        .with_after(serde_json::json!({"professional_verification_status": to})),
    )
    .await?;
    tx.commit().await?;
    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({"doctor_id": id, "professional_verification_status": to, "is_verified": !revoking, "open_bookings": open_bookings}),
    }))
}

/// GET /api/v1/admin/overview
pub async fn get_admin_overview(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewAdminOverview)?;
    let mut tx = state.begin_authed(&ctx).await?;

    // Counted by the database: these lists grow with every patient and visit.
    let (total_doctors, on_duty_doctors, pending_professional_verification): (i64, i64, i64) =
        sqlx::query_as(
            "SELECT COUNT(*), COUNT(*) FILTER(WHERE is_on_duty), \
                    COUNT(*) FILTER(WHERE professional_verification_status='PENDING') \
             FROM doctor_public_directory",
        )
        .fetch_one(&mut *tx)
        .await?;
    let (active_consultations, pending_grievances, total_patients): (i64, i64, i64) =
        sqlx::query_as(
            "SELECT (SELECT COUNT(*) FROM consultation_sessions \
                      WHERE status IN ('ACTIVE','INITIALIZED')), \
                    (SELECT COUNT(*) FROM grievance_reports WHERE status='PENDING_REVIEW'), \
                    (SELECT COUNT(*) FROM patient_profiles)",
        )
        .fetch_one(&mut *tx)
        .await?;
    let unresolved_traces = audit_repo::count_unresolved(&mut *tx).await?;
    let active_users = crate::repository::user_repo::count_active(&mut *tx).await?;
    // Booking counts by modality (consultations are free: no revenue).
    let (video_count, chat_count): (i64, i64) = sqlx::query_as(
        "SELECT COUNT(*) FILTER(WHERE a.modality='VIDEO'),COUNT(*) FILTER(WHERE a.modality='CHAT')
         FROM appointments a JOIN doctor_profiles d ON d.id=a.doctor_id WHERE d.deleted_at IS NULL",
    )
    .fetch_one(&mut *tx)
    .await?;
    tx.commit().await?;

    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({
            "modality_split":{"videoCount":video_count,"chatCount":chat_count},
            "total_doctors": total_doctors,
            "on_duty_doctors": on_duty_doctors,
            "pending_professional_verification": pending_professional_verification,
            "active_consultations": active_consultations,
            "total_patients": total_patients,
            "pending_grievances": pending_grievances,
            "unresolved_traces": unresolved_traces,
            "system_health": if unresolved_traces > 5 { "DEGRADED" } else { "OPTIMAL" },
            "active_users": active_users,
            "max_active_users": state.config.max_active_users,
            "capacity_used_percent": (active_users as f64 / state.config.max_active_users as f64 * 100.0).round(),
        }),
    }))
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ProgrammeKpiQuery {
    pub days: Option<i64>,
    /// `all`: from the first recorded programme activity until now.
    pub period: Option<String>,
    /// A custom range of Kenya (EAT) calendar days, both inclusive.
    pub from: Option<NaiveDate>,
    pub to: Option<NaiveDate>,
}

/// Which period the GHI dashboard shows (product owner, 2026-12-04: the last
/// N days, all history from the first record onwards, or any date range).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ProgrammePeriod {
    Days(i64),
    All,
    /// Inclusive Kenya calendar days.
    Range(NaiveDate, NaiveDate),
}

/// The longest custom range: ten years.
const PROGRAMME_MAX_RANGE_DAYS: i64 = 3660;

fn programme_period(q: &ProgrammeKpiQuery, today: NaiveDate) -> Result<ProgrammePeriod, AppError> {
    let invalid = |m: &str| Err(AppError::Validation(m.into()));
    match (q.days, q.period.as_deref(), q.from, q.to) {
        (None, Some("all"), None, None) => Ok(ProgrammePeriod::All),
        (None, Some(_), _, _) => invalid("period must be \"all\"."),
        (None, None, Some(from), Some(to)) => {
            if from > to {
                return invalid("from must be on or before to.");
            }
            if to > today {
                return invalid("to cannot be in the future.");
            }
            if (to - from).num_days() + 1 > PROGRAMME_MAX_RANGE_DAYS {
                return invalid("A custom range can be at most ten years.");
            }
            Ok(ProgrammePeriod::Range(from, to))
        }
        (None, None, None, None) => Ok(ProgrammePeriod::Days(30)),
        (Some(d @ 1..=365), None, None, None) => Ok(ProgrammePeriod::Days(d)),
        (Some(_), None, None, None) => invalid("days must be between 1 and 365."),
        _ => invalid("Use one of: days, period=all, or from and to."),
    }
}

/// Kenya is UTC+3 all year (no daylight saving).
fn kenya_midnight(day: NaiveDate) -> DateTime<Utc> {
    day.and_hms_opt(0, 0, 0).expect("midnight exists").and_utc() - chrono::Duration::hours(3)
}

fn kenya_today(now: DateTime<Utc>) -> NaiveDate {
    (now + chrono::Duration::hours(3)).date_naive()
}

#[derive(Debug, Serialize, sqlx::FromRow)]
struct ProgrammeKpiRow {
    peer_contacts: i64,
    peer_sessions_held: i64,
    peer_sessions_missed: i64,
    peer_patients_reached: i64,
    peer_referrals: i64,
    peer_referrals_booked: i64,
    peer_referrals_held: i64,
    peer_retention_cohort: i64,
    peer_retention_returned: i64,
    doctor_consultations_booked: i64,
    doctor_consultations_attended: i64,
    doctor_consultations_missed: i64,
    doctor_consultations_cancelled: i64,
    doctor_patients_reached: i64,
    doctor_retention_cohort: i64,
    doctor_retention_returned: i64,
    doctors_active: i64,
}

/// Share of `part` in `whole` as a whole percentage; `None` when there is
/// nothing to divide (shown as "—", never as a misleading 0 %).
fn percent(part: i64, whole: i64) -> Option<i64> {
    (whole > 0).then(|| ((part as f64 / whole as f64) * 100.0).round() as i64)
}

async fn programme_kpis(
    tx: &mut sqlx::PgConnection,
    from: DateTime<Utc>,
    to: DateTime<Utc>,
) -> Result<ProgrammeKpiRow, AppError> {
    // Missed sessions are the ones the scheduler recorded (missed_at).
    Ok(
        sqlx::query_as("SELECT * FROM fn_admin_programme_kpis($1, $2)")
            .bind(from)
            .bind(to)
            .fetch_one(tx)
            .await?,
    )
}

async fn programme_first_activity(
    tx: &mut sqlx::PgConnection,
) -> Result<Option<DateTime<Utc>>, AppError> {
    Ok(
        sqlx::query_scalar("SELECT fn_admin_programme_first_activity()")
            .fetch_one(tx)
            .await?,
    )
}

fn peer_kpi_json(k: &ProgrammeKpiRow) -> serde_json::Value {
    serde_json::json!({
        "contacts": k.peer_contacts,
        "sessions_held": k.peer_sessions_held,
        "missed": k.peer_sessions_missed,
        "attendance_percent": percent(k.peer_sessions_held, k.peer_sessions_held + k.peer_sessions_missed),
        "patients_reached": k.peer_patients_reached,
        "referrals": k.peer_referrals,
        "referrals_booked": k.peer_referrals_booked,
        "referrals_held": k.peer_referrals_held,
        "referrals_held_percent": percent(k.peer_referrals_held, k.peer_referrals),
        "retention_cohort": k.peer_retention_cohort,
        "retention_returned": k.peer_retention_returned,
        "retention_percent": percent(k.peer_retention_returned, k.peer_retention_cohort),
    })
}

fn doctor_kpi_json(k: &ProgrammeKpiRow) -> serde_json::Value {
    serde_json::json!({
        "booked": k.doctor_consultations_booked,
        "attended": k.doctor_consultations_attended,
        "missed": k.doctor_consultations_missed,
        "cancelled": k.doctor_consultations_cancelled,
        "attendance_percent": percent(
            k.doctor_consultations_attended,
            k.doctor_consultations_attended + k.doctor_consultations_missed),
        "patients_reached": k.doctor_patients_reached,
        "doctors_active": k.doctors_active,
        "retention_cohort": k.doctor_retention_cohort,
        "retention_returned": k.doctor_retention_returned,
        "retention_percent": percent(k.doctor_retention_returned, k.doctor_retention_cohort),
    })
}

/// GET /api/v1/admin/programme-kpis?days=30 | ?period=all |
/// ?from=YYYY-MM-DD&to=YYYY-MM-DD — GHI Programme Dashboard. Anonymised: the
/// database functions return counts only (Peer Navigators, who are staff,
/// are named in the referral table).
pub async fn get_programme_kpis(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(query): Query<ProgrammeKpiQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewAdminOverview)?;
    let now = Utc::now();
    let period = programme_period(&query, kenya_today(now))?;
    let mut tx = state.begin_authed(&ctx).await?;
    let (from, to, first_activity) = match period {
        ProgrammePeriod::Days(d) => (now - chrono::Duration::days(d), now, None),
        ProgrammePeriod::Range(a, b) => (
            kenya_midnight(a),
            kenya_midnight(b + chrono::Duration::days(1)).min(now),
            None,
        ),
        ProgrammePeriod::All => {
            let first = programme_first_activity(&mut tx).await?;
            // Nothing recorded yet: an empty day ending now.
            (
                first
                    .unwrap_or(now - chrono::Duration::days(1))
                    .min(now - chrono::Duration::minutes(1)),
                now,
                first,
            )
        }
    };
    let k = programme_kpis(&mut tx, from, to).await?;
    // Referrals per Peer Navigator: staff names and counts only. A Content
    // Admin sees the numbers, not the people.
    let by_peer: Vec<(Uuid, String, i64, i64, i64)> = if ctx.is_founding_admin() {
        sqlx::query_as("SELECT * FROM fn_admin_peer_referrals($1, $2)")
            .bind(from)
            .bind(to)
            .fetch_all(&mut *tx)
            .await?
    } else {
        Vec::new()
    };
    tx.commit().await?;
    let referrals_by_peer: Vec<serde_json::Value> = by_peer
        .into_iter()
        .map(|(peer_id, peer_name, referrals, booked, held)| {
            serde_json::json!({
                "peer_id": peer_id, "peer_name": peer_name, "referrals": referrals,
                "booked": booked, "held": held, "held_percent": percent(held, referrals),
            })
        })
        .collect();
    let mut peer = peer_kpi_json(&k);
    peer["referrals_by_peer"] = serde_json::Value::Array(referrals_by_peer);
    let kind = match period {
        ProgrammePeriod::Days(_) => "days",
        ProgrammePeriod::All => "all",
        ProgrammePeriod::Range(..) => "range",
    };
    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({
            "period": {
                "kind": kind,
                "days": if let ProgrammePeriod::Days(d) = period { Some(d) } else { None },
                "from": from, "to": to,
                "first_activity": first_activity,
            },
            "peer": peer,
            "doctor": doctor_kpi_json(&k),
        }),
    }))
}

/// At most ten years of months in one history.
const PROGRAMME_MAX_MONTHS: usize = 120;

/// The first day of each Kenya calendar month from `first`'s month to
/// `today`'s month, inclusive, newest last.
fn programme_months(first: NaiveDate, today: NaiveDate) -> Vec<NaiveDate> {
    let mut month = NaiveDate::from_ymd_opt(first.year(), first.month(), 1).expect("valid month");
    let last = NaiveDate::from_ymd_opt(today.year(), today.month(), 1).expect("valid month");
    let mut months = Vec::new();
    while month <= last {
        months.push(month);
        month = month
            .checked_add_months(chrono::Months::new(1))
            .expect("month in range");
    }
    // Keep the most recent months if the programme is older than the cap.
    let skip = months.len().saturating_sub(PROGRAMME_MAX_MONTHS);
    months.split_off(skip)
}

/// GET /api/v1/admin/programme-kpis/history — one row per Kenya calendar
/// month, from the month of the first recorded programme activity to the
/// current month (which grows until it ends). Counts only, like the
/// dashboard; retention compares each month with the one before.
pub async fn get_programme_history(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ExportProgrammeReport)?;
    let now = Utc::now();
    let today = kenya_today(now);
    let mut tx = state.begin_authed(&ctx).await?;
    let first = programme_first_activity(&mut tx).await?;
    let mut rows = Vec::new();
    if let Some(first) = first {
        for month in programme_months(kenya_today(first), today) {
            let next = month
                .checked_add_months(chrono::Months::new(1))
                .expect("month in range");
            let (from, to) = (kenya_midnight(month), kenya_midnight(next).min(now));
            let k = programme_kpis(&mut tx, from, to).await?;
            rows.push(serde_json::json!({
                "month": month.format("%Y-%m").to_string(),
                "from": from, "to": to,
                "in_progress": kenya_midnight(next) > now,
                "peer": peer_kpi_json(&k),
                "doctor": doctor_kpi_json(&k),
            }));
        }
    }
    tx.commit().await?;
    rows.reverse(); // newest first
    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({ "first_activity": first, "months": rows }),
    }))
}

#[cfg(test)]
mod programme_kpi_tests {
    use super::*;

    fn q(
        days: Option<i64>,
        period: Option<&str>,
        from: Option<&str>,
        to: Option<&str>,
    ) -> ProgrammeKpiQuery {
        ProgrammeKpiQuery {
            days,
            period: period.map(str::to_owned),
            from: from.map(|d| d.parse().unwrap()),
            to: to.map(|d| d.parse().unwrap()),
        }
    }

    #[test]
    fn period_is_days_all_or_a_valid_range() {
        let today: NaiveDate = "2026-12-04".parse().unwrap();
        let p = |query: ProgrammeKpiQuery| programme_period(&query, today);
        assert_eq!(
            p(q(None, None, None, None)).unwrap(),
            ProgrammePeriod::Days(30)
        );
        assert_eq!(
            p(q(Some(7), None, None, None)).unwrap(),
            ProgrammePeriod::Days(7)
        );
        assert_eq!(
            p(q(Some(365), None, None, None)).unwrap(),
            ProgrammePeriod::Days(365)
        );
        assert_eq!(
            p(q(None, Some("all"), None, None)).unwrap(),
            ProgrammePeriod::All
        );
        assert_eq!(
            p(q(None, None, Some("2026-01-01"), Some("2026-12-04"))).unwrap(),
            ProgrammePeriod::Range("2026-01-01".parse().unwrap(), "2026-12-04".parse().unwrap())
        );
        for bad in [
            q(Some(0), None, None, None),
            q(Some(366), None, None, None),
            q(None, Some("ever"), None, None),
            q(Some(7), Some("all"), None, None),
            q(None, None, Some("2026-12-04"), None),
            q(None, None, Some("2026-12-05"), Some("2026-12-04")),
            q(None, None, Some("2026-12-01"), Some("2026-12-05")),
            q(None, None, Some("2010-01-01"), Some("2026-12-04")),
            q(Some(7), None, Some("2026-12-01"), Some("2026-12-04")),
        ] {
            assert!(p(bad).is_err());
        }
    }

    #[test]
    fn kenya_days_start_at_21_00_utc() {
        let day: NaiveDate = "2026-12-04".parse().unwrap();
        assert_eq!(
            kenya_midnight(day).to_rfc3339(),
            "2026-12-03T21:00:00+00:00"
        );
        let late_utc: DateTime<Utc> = "2026-12-04T22:30:00Z".parse().unwrap();
        assert_eq!(kenya_today(late_utc).to_string(), "2026-12-05");
    }

    #[test]
    fn months_run_from_the_first_activity_to_this_month() {
        let d = |s: &str| s.parse::<NaiveDate>().unwrap();
        let months = programme_months(d("2026-10-17"), d("2026-12-04"));
        assert_eq!(months, [d("2026-10-01"), d("2026-11-01"), d("2026-12-01")]);
        assert_eq!(programme_months(d("2026-12-01"), d("2026-12-04")).len(), 1);
        let long = programme_months(d("2000-01-15"), d("2026-12-04"));
        assert_eq!(long.len(), PROGRAMME_MAX_MONTHS);
        assert_eq!(*long.last().unwrap(), d("2026-12-01"));
    }

    #[test]
    fn percent_is_absent_without_a_denominator() {
        assert_eq!(percent(0, 0), None);
        assert_eq!(percent(3, 4), Some(75));
        assert_eq!(percent(2, 3), Some(67));
        assert_eq!(percent(0, 5), Some(0));
    }
}

/// GET /api/v1/admin/doctors
pub async fn list_admin_doctors(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ManageDoctorCredentialing)?;

    let mut tx = state.begin_authed(&ctx).await?;

    let docs = doctor_repo::list(&mut *tx).await?;
    let list = admin_doctor_rows(&mut tx, docs).await?;
    tx.commit().await?;

    Ok(Json(ApiResponse {
        success: true,
        data: list,
    }))
}

/// Doctors as the Admin's lists show them, each with their visits counted.
async fn admin_doctor_rows(
    conn: &mut sqlx::PgConnection,
    docs: Vec<DoctorProfile>,
) -> Result<Vec<serde_json::Value>, sqlx::Error> {
    // M8-G-20: was `appointment_repo::list_all()` + three
    // `Vec::iter().filter().count()` passes per doctor — measured at ~147ms
    // just to deserialize 10,000 appointment rows before any counting began.
    // A single `GROUP BY doctor_id` aggregate (one row per doctor) measured
    // ~2.6ms for the identical result. See
    // docs/archive/MILESTONE_8_G20_ADMIN_QUERY_VERIFICATION.md.
    let ids: Vec<DoctorProfileId> = docs.iter().map(|d| d.id).collect();
    let appt_counts_by_doctor = doctor_repo::count_appointments_by_doctor(conn, &ids).await?;
    let mut list = Vec::new();
    for doc in docs {
        let (completed_count, video_count, chat_count) = appt_counts_by_doctor
            .get(&doc.id)
            .copied()
            .unwrap_or((0, 0, 0));

        list.push(serde_json::json!({
            "id": doc.id,
            "user_id": doc.user_id,
            "full_name": doc.full_name,
            "license_number": doc.license_number,
            "license_authority": doc.license_authority,
            "license_country": doc.license_country,
            "primary_specialty": doc.primary_specialty,
            "experience_years": doc.experience_years,
            "current_hospital": doc.current_hospital,
            "residential_address": doc.residential_address,
            "verified_phone": doc.verified_phone,
            "qualifications": doc.qualifications,
            "is_on_duty": doc.is_on_duty,
            "is_verified": doc.is_professionally_verified(),
            "professional_verification_status": doc.professional_verification_status,
            "consultations_count": completed_count,
            "video_count": video_count,
            "chat_count": chat_count,
        }));
    }
    Ok(list)
}

/// Which part of a directory is asked for: at most 1,000 people at a time.
pub(super) fn directory_part(
    search: &str,
    (limit, offset): (Option<i64>, Option<i64>),
    (names_from, names_to): (Option<char>, Option<char>),
    order: Option<DirectoryOrder>,
) -> Result<directory_search::Part, AppError> {
    let (limit, offset) = (limit.unwrap_or(20), offset.unwrap_or(0));
    // The search at the top of the website and the page's own, 150 letters each.
    // One PDF holds 5,000 people; one more shows that there are too many.
    if !(1..=5001).contains(&limit) || offset < 0 || search.chars().count() > 320 {
        return Err(no_such_part());
    }
    Ok(directory_search::Part {
        names: letters_asked(names_from, names_to)?,
        by_name: order == Some(DirectoryOrder::Name),
        limit,
        offset,
    })
}

/// The first and the last letter of the names, when not everybody is asked for.
pub(super) fn letters_asked(
    from: Option<char>,
    to: Option<char>,
) -> Result<Option<(String, String)>, AppError> {
    match (from, to) {
        (None, None) => Ok(None),
        (Some(from @ 'A'..='Z'), Some(to @ 'A'..='Z')) if from <= to => {
            Ok(Some((from.into(), to.into())))
        }
        _ => Err(no_such_part()),
    }
}

/// Another order than the directory's own.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum DirectoryOrder {
    Name,
}

/// Less than a page: what a PDF needs. How many people are listed under each
/// letter, or the people without the totals.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum DirectoryOnly {
    Letters,
    People,
}

pub(super) fn letters(counts: Vec<(String, i64)>) -> serde_json::Value {
    let counts: std::collections::BTreeMap<String, i64> = counts.into_iter().collect();
    serde_json::json!({ "letters": counts })
}

pub(super) fn no_such_part() -> AppError {
    AppError::Validation("This part of the directory does not exist.".into())
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct DoctorDirectoryQuery {
    #[serde(default)]
    pub q: String,
    pub limit: Option<i64>,
    pub offset: Option<i64>,
    pub names_from: Option<char>,
    pub names_to: Option<char>,
    pub order: Option<DirectoryOrder>,
    pub only: Option<DirectoryOnly>,
}

/// GET /api/v1/admin/doctor-directory
///
/// One page of the doctors directory, searched by the server, or what its PDF needs.
pub async fn get_doctor_directory(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<DoctorDirectoryQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ManageDoctorCredentialing)?;
    let part = directory_part(
        &q.q,
        (q.limit, q.offset),
        (q.names_from, q.names_to),
        q.order,
    )?;
    let mut tx = state.begin_authed(&ctx).await?;
    let data = if q.only == Some(DirectoryOnly::Letters) {
        letters(doctor_repo::directory_letters(&mut *tx, &q.q).await?)
    } else {
        let docs = doctor_repo::directory_page(&mut *tx, &q.q, &part).await?;
        let mut data = serde_json::json!({ "doctors": admin_doctor_rows(&mut tx, docs).await? });
        if q.only.is_none() {
            let (all, matching) = doctor_repo::directory_totals(&mut *tx, &q.q).await?;
            data["totals"] = serde_json::json!({ "doctors": all, "matching": matching });
        }
        data
    };
    tx.commit().await?;

    Ok(Json(ApiResponse {
        success: true,
        data,
    }))
}

/// POST /api/v1/admin/doctors
pub async fn create_doctor(
    State(state): State<AppState>,
    ctx: AuthContext,
    Json(payload): Json<CreateDoctorRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ManageDoctorCredentialing)?;
    crate::services::admin_step_up::require(&state, &ctx).await?;
    if payload.current_hospital.trim().is_empty()
        || payload.current_hospital.chars().count() > 200
        || payload.qualifications.as_ref().is_some_and(|entries| {
            entries.is_empty()
                || entries.len() > 10
                || entries
                    .iter()
                    .any(|v| v.trim().is_empty() || v.chars().count() > 150)
        })
    {
        return Err(AppError::Validation("Hospital must contain 1-200 characters; qualifications must contain 1-10 entries of 1-150 characters.".into()));
    }
    // `doctor_register` (self-service, auth_handlers.rs) already enforces
    // these same limits on the same conceptual fields — this admin-created
    // path previously accepted full_name/primary_specialty/
    // residential_address with zero length validation at all. Matching the
    // self-service path's own numbers rather than inventing different ones,
    // so the two doctor-creation paths stay consistent with each other.
    if payload.full_name.trim().is_empty() || payload.full_name.chars().count() > 120 {
        return Err(AppError::Validation(
            "Full name must contain 1-120 characters.".into(),
        ));
    }
    crate::domain::validation::validate_person_name(&payload.full_name)?;
    if payload.primary_specialty.trim().is_empty() || payload.primary_specialty.chars().count() > 80
    {
        return Err(AppError::Validation(
            "Primary specialty must contain 1-80 characters.".into(),
        ));
    }
    if let Some(ref address) = payload.residential_address {
        if address.trim().is_empty() || address.chars().count() > 500 {
            return Err(AppError::Validation(
                "Residential address must contain 1-500 characters.".into(),
            ));
        }
    }
    crate::domain::validation::validate_email(&payload.email)?;
    let phone = crate::domain::validation::normalize_kenya_phone_number(&payload.verified_phone)?;

    // The same duplicate checks as self-service sign-up, so an email, phone
    // or licence already in use is a clear 409 rather than a 500 from the
    // unique index (bug audit backend 12).
    let license = payload.license_number.trim().to_string();
    let email = crate::domain::validation::normalize_email(&payload.email);
    let duplicate_email = crate::repository::user_repo::find_by_email(&state.auth_db, &email)
        .await?
        .is_some();
    if duplicate_email {
        return Err(AppError::Conflict(
            "An account with this email already exists.".into(),
        ));
    }
    let duplicate_phone = crate::repository::user_repo::find_by_phone(&state.auth_db, &phone)
        .await?
        .is_some();
    if duplicate_phone {
        return Err(AppError::Conflict(
            "An account with this phone number already exists.".into(),
        ));
    }
    let duplicate_license = doctor_repo::find_by_license(&state.auth_db, &license)
        .await?
        .is_some();
    if duplicate_license {
        return Err(AppError::Conflict(
            "A doctor with this KMPDC licence number already exists.".into(),
        ));
    }

    let active_count = crate::repository::user_repo::count_active(&state.auth_db).await?;
    if active_count as u32 >= state.config.max_active_users {
        return Err(AppError::CapacityLimitReached(
            "AfyaMkononi is at its current controlled pilot capacity. Raise MAX_ACTIVE_USERS only after an evidence-gated capacity review.".into(),
        ));
    }

    let user_id = UserId::new();
    let doc_id = DoctorProfileId::new();
    let now = Utc::now();

    // Admin-created doctors get a random temporary password (Argon2id-hashed at rest);
    // returned once here so the admin can relay it for the doctor's first login.
    let temporary_password = Uuid::new_v4().to_string();
    let password_hash = crate::crypto::hash_password_async(temporary_password.clone()).await?;

    let user = User {
        id: user_id,
        phone_number: phone.clone(),
        email: Some(crate::domain::validation::normalize_email(&payload.email)),
        password_hash: Some(password_hash),
        role: UserRole::Doctor,
        preferred_language: "en".into(),
        is_active: true,
        is_verified: true,
        created_at: now,
        updated_at: now,
        deleted_at: None,
    };
    // `users` is auth-worker-exclusive (see migrations/20261003000001_rls_hardening)
    // even when the row is created by an admin action rather than self-registration.
    let mut auth_tx = state.begin_authed_as(&ctx, DbRole::AuthWorker).await?;
    crate::repository::user_repo::insert_user(&mut *auth_tx, &user).await?;

    let doc = DoctorProfile {
        id: doc_id,
        user_id,
        full_name: payload.full_name,
        license_number: payload.license_number,
        license_authority: "KMPDC".into(),
        license_country: "KE".into(),
        primary_specialty: payload.primary_specialty,
        experience_years: payload.experience_years,
        current_hospital: payload.current_hospital,
        qualifications: payload
            .qualifications
            .unwrap_or_else(|| vec!["MBBS".into()]),
        residential_address: payload
            .residential_address
            .unwrap_or_else(|| "Kenya".into()),
        verified_phone: phone,
        is_on_duty: false,
        is_verified: false,
        professional_verification_status: ProfessionalVerificationStatus::Pending,
        professional_verification_reviewed_at: None,
        professional_verification_reviewed_by: None,
        professional_verification_note: None,
        created_at: now,
        updated_at: now,
        deleted_at: None,
    };
    let mut tx = auth_tx;
    doctor_repo::insert(&mut *tx, &doc).await?;

    // Same transaction as the business mutation above, not a separate
    // post-commit write (Pass 2 fix, docs/CHECKPOINT.md §10).
    AuditService::log_in_tx(
        &mut *tx,
        AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            "DOCTOR_PROFILE_CREATED",
            "DOCTOR_PROFILE",
            Some(doc_id.into_inner()),
            "SUCCESS",
        )
        // Never the temporary_password — that's a secret, not an audit fact.
        .with_after(serde_json::json!({
            "full_name": doc.full_name,
            "license_number": doc.license_number,
            "primary_specialty": doc.primary_specialty,
            "current_hospital": doc.current_hospital,
            "is_verified": doc.is_professionally_verified(),
            "professional_verification_status": doc.professional_verification_status,
            "is_on_duty": doc.is_on_duty,
        })),
    )
    .await?;

    tx.commit().await?;

    Ok((
        axum::http::StatusCode::CREATED,
        Json(ApiResponse {
            success: true,
            data: serde_json::json!({
                "doctor": doc,
                "temporary_password": temporary_password,
            }),
        }),
    ))
}

/// GET /api/v1/admin/doctors/:id/dossier
pub async fn get_doctor_dossier(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewDoctorDossier)?;
    let id = DoctorProfileId::from(id);
    let mut tx = state.begin_authed(&ctx).await?;

    let doc = doctor_repo::find_by_id(&mut *tx, id)
        .await?
        .ok_or_else(|| AppError::NotFound("Doctor profile not found.".into()))?;
    let date_of_birth =
        crate::repository::user_repo::admin_staff_date_of_birth(&mut *tx, doc.user_id).await?;

    let doctor_appts: Vec<_> = crate::repository::appointment_repo::list_of_doctor(&mut *tx, id)
        .await?
        .into_iter()
        .map(|a| {
            serde_json::json!({
                "appointment_id": a.id,
                "appointment_number": a.appointment_number,
                "patient_name": a.with_name.as_deref().unwrap_or("Patient"),
                "modality": a.modality,
                "status": a.status,
                "created_at": a.created_at,
                "clinical_outcome": a.clinical_outcome,
            })
        })
        .collect();

    let open_bookings =
        doctor_repo::list_open_bookings(&mut *tx, id, state.config.agora_token_window_after_mins)
            .await?;

    tx.commit().await?;

    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({
            "id": doc.id,
            "full_name": doc.full_name,
            "date_of_birth": date_of_birth,
            "license_number": doc.license_number,
            "license_authority": doc.license_authority,
            "license_country": doc.license_country,
            "primary_specialty": doc.primary_specialty,
            "experience_years": doc.experience_years,
            "current_hospital": doc.current_hospital,
            "residential_address": doc.residential_address,
            "verified_phone": doc.verified_phone,
            "qualifications": doc.qualifications,
            "is_on_duty": doc.is_on_duty,
            "is_verified": doc.is_professionally_verified(),
            "professional_verification_status": doc.professional_verification_status,
            "encounters": doctor_appts,
            "open_bookings": open_bookings,
            "disciplinary_warnings": []
        }),
    }))
}

/// GET /api/v1/admin/command/telemetry
pub async fn get_command_telemetry(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewCommandTelemetry)?;
    let mut tx = state.begin_authed(&ctx).await?;

    let docs = doctor_repo::list_public(&mut *tx).await?;
    let active_specialists = docs.iter().filter(|d| d.is_on_duty).count();
    let doc_name_by_id: HashMap<DoctorProfileId, String> =
        docs.iter().map(|d| (d.id, d.full_name.clone())).collect();

    let sessions = consultation_repo::list_monitoring(
        &mut *tx,
        state.config.consultation_trace_retention_days as i32,
    )
    .await?;
    // Scoped to just the (typically small) set of appointments/patients/
    // telemetry rows behind *active* sessions, not a whole-table fetch —
    // this is an "active now" dashboard, and its cost must scale with how
    // much is active, not with total appointment history. A whole-table
    // version of this was measured adding seconds of latency per call under
    // a production-scale seeded dataset (docs/archive/CONSTRAINED_CAPACITY_TEST.md);
    // it was "fine" only because the dev dataset it was written against was
    // tiny enough to hide the problem.
    let session_appointment_ids: Vec<Uuid> = sessions.iter().map(|s| s.appointment_id).collect();
    let session_ids: Vec<Uuid> = sessions.iter().map(|s| s.id).collect();
    let appts =
        crate::repository::appointment_repo::find_by_ids(&mut *tx, &session_appointment_ids)
            .await?;
    let appt_by_id: HashMap<Uuid, Appointment> = appts.iter().cloned().map(|a| (a.id, a)).collect();
    let patient_ids: Vec<PatientProfileId> = appts.iter().map(|a| a.patient_id).collect();
    let patient_name_by_id: HashMap<PatientProfileId, String> =
        patient_repo::find_by_ids(&mut *tx, &patient_ids)
            .await?
            .into_iter()
            .map(|p| (p.id, p.full_name))
            .collect();
    let telemetry_by_session: HashMap<Uuid, ConsultationTelemetry> =
        consultation_repo::list_telemetry_by_session_ids(&mut *tx, &session_ids)
            .await?
            .into_iter()
            .map(|t| (t.session_id, t))
            .collect();
    // Per appointment: when its join window closes (slot end + the token
    // window after it), and the consultation trace's retention clock. Trace
    // events are deleted `consultation_trace_retention_days` after they are
    // written unless a grievance holds them.
    #[allow(clippy::type_complexity)]
    let room_facts: HashMap<Uuid, (DateTime<Utc>, i64, Option<DateTime<Utc>>, bool)> =
        if session_appointment_ids.is_empty() {
            HashMap::new()
        } else {
            sqlx::query_as::<_, (Uuid, DateTime<Utc>, i64, Option<DateTime<Utc>>, bool)>(
                "SELECT a.id, s.end_time,
                        (SELECT count(*) FROM consultation_trace_events t WHERE t.appointment_id=a.id),
                        (SELECT max(t.expires_at) FROM consultation_trace_events t WHERE t.appointment_id=a.id),
                        EXISTS(SELECT 1 FROM consultation_trace_holds h WHERE h.appointment_id=a.id AND h.release_at IS NULL)
                   FROM appointments a JOIN doctor_schedule_slots s ON s.id=a.slot_id
                  WHERE a.id = ANY($1)",
            )
            .bind(&session_appointment_ids)
            .fetch_all(&mut *tx)
            .await?
            .into_iter()
            .map(|(id, end, count, expires, held)| (id, (end, count, expires, held)))
            .collect()
        };
    let now = Utc::now();
    let retention_days = i64::from(state.config.consultation_trace_retention_days);
    let window_after = chrono::Duration::minutes(state.config.agora_token_window_after_mins);

    let mut active_streams = Vec::new();
    for session in &sessions {
        let appt = appt_by_id.get(&session.appointment_id);
        let doc_name = appt
            .and_then(|a| doc_name_by_id.get(&a.doctor_id))
            .cloned()
            .unwrap_or_else(|| "Doctor".into());
        let patient_name = appt
            .and_then(|a| patient_name_by_id.get(&a.patient_id))
            .cloned()
            .unwrap_or_else(|| "Patient".into());
        let telemetry = telemetry_by_session.get(&session.id);
        let needs_review = session.recovery_state == "NEEDS_REVIEW"
            || matches!(session.status, SessionStatus::PrematureTermination);
        let facts = room_facts.get(&session.appointment_id);
        let join_window_closes_at = facts.map(|f| f.0 + window_after);
        // Nobody can join once the join window has closed, so a session still
        // marked open with nobody in the room is not live: the room was left
        // unclosed (for example the doctor never completed it, or Agora's
        // join/leave callbacks never arrived). Shown as such, never counted
        // as a live session.
        let still_open = matches!(
            session.status,
            SessionStatus::Active | SessionStatus::Initialized
        );
        let room_closed = !needs_review
            && still_open
            && !session.patient_present
            && !session.doctor_present
            && join_window_closes_at.is_some_and(|closes| closes <= now);
        let trace_events = facts.map(|f| f.1).unwrap_or(0);
        let trace_on_hold = facts.is_some_and(|f| f.3);
        // With events: the last one's expiry. Without: when events written at
        // the session's start would have expired, so an old session reads as
        // "trace deleted", not "nothing happened".
        let trace_expires_at = facts.and_then(|f| f.2).unwrap_or_else(|| {
            session.started_at.unwrap_or(session.created_at)
                + chrono::Duration::days(retention_days)
        });

        active_streams.push(serde_json::json!({
            "room_closed": room_closed,
            "ongoing": still_open && !needs_review && !room_closed,
            "join_window_closes_at": join_window_closes_at,
            "trace_retention_days": retention_days,
            "trace_event_count": trace_events,
            "trace_expires_at": trace_expires_at,
            "trace_on_hold": trace_on_hold,
            "session_id": session.id,
            "appointment_id": session.appointment_id,
            "channel_name": session.agora_channel_name,
            "doctor_name": doc_name,
            "patient_name": patient_name,
            "started_at": session.started_at,
            "packet_loss_percent": telemetry.as_ref().and_then(|t| t.packet_loss_percent.as_ref().map(|p| p.to_string())),
            "rtt_ms": telemetry.as_ref().and_then(|t| t.round_trip_time_ms),
            "connection_state": telemetry.as_ref().map(|t| t.connection_state.clone()).unwrap_or_else(|| "Unmeasured".into()),
            "session_status": session.status,
            "recovery_state": session.recovery_state,
            "empty_room_deadline": session.empty_room_deadline,
            "interruption_time": session.ended_at,
            "interruption_reason": if needs_review { Some("EMPTY_ROOM_GRACE_EXPIRED") } else { None::<&str> },
            "patient_present": session.patient_present,
            "doctor_present": session.doctor_present,
            "patient_presence_sequence": session.patient_presence_sequence,
            "doctor_presence_sequence": session.doctor_presence_sequence,
            "needs_review": needs_review,
            "timeline_url": format!("/admin/consultations/{}/timeline", session.id),
            "provider_presence_summary": {
                "source": "AGORA_PROVIDER_CALLBACK",
                "patient_present": session.patient_present,
                "doctor_present": session.doctor_present,
                "patient_sequence": session.patient_presence_sequence,
                "doctor_sequence": session.doctor_presence_sequence,
            },
        }));
    }

    // Every consultation completed today (Nairobi calendar day), not only the
    // ones behind still-open sessions: a completed consultation's session is
    // no longer open, so the old count was almost always 0.
    let completed_today: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM appointments
          WHERE status = 'COMPLETED'::appointment_status_enum
            AND (completed_at AT TIME ZONE 'Africa/Nairobi')::date
                = (clock_timestamp() AT TIME ZONE 'Africa/Nairobi')::date",
    )
    .fetch_one(&mut *tx)
    .await?;
    let active_count = active_streams
        .iter()
        .filter(|stream| stream["ongoing"] == true)
        .count();
    // Peer chat and call sessions over the same window (times, statuses and
    // counts only; never the topic or message text).
    let peer_sessions = crate::api::v1::peer_handlers::admin_peer_tracking(
        &mut tx,
        state.config.consultation_trace_retention_days as i32,
        now,
    )
    .await?;
    let peer_ongoing = peer_sessions
        .iter()
        .filter(|row| row["ongoing"] == true)
        .count();
    // Prescriptions to follow up (no clinical content): windows that closed
    // with no decision, and video consultations both apps joined that the
    // provider callback never marked started.
    let rx_follow_ups: Vec<RxFollowUpRow> =
        sqlx::query_as("SELECT * FROM fn_admin_rx_follow_ups($1)")
            .bind(7_i32)
            .fetch_all(&mut *tx)
            .await?;
    tx.commit().await?;
    let rx_follow_ups: Vec<_> = rx_follow_ups
        .into_iter()
        .map(
            |(
                kind,
                appointment_id,
                number,
                doctor_name,
                modality,
                ended_at,
                closed_at,
                slot_start,
            )| {
                serde_json::json!({
                    "kind": kind,
                    "appointment_id": appointment_id,
                    "appointment_number": number,
                    "doctor_name": doctor_name,
                    "modality": modality,
                    "ended_at": ended_at,
                    "closed_at": closed_at,
                    "slot_start": slot_start,
                })
            },
        )
        .collect();

    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({
            "active_specialists": active_specialists,
            "completed_today": completed_today,
            "active_sessions_count": active_count,
            "needs_review_count": active_streams.iter().filter(|s| s["needs_review"] == true).count(),
            "active_streams": active_streams,
            "peer_ongoing_count": peer_ongoing,
            "peer_sessions": peer_sessions,
            "rx_follow_ups": rx_follow_ups,
        }),
    }))
}

/// One `fn_admin_rx_follow_ups` row: kind, appointment id and number, doctor,
/// modality, ended at, window closed at, slot start.
type RxFollowUpRow = (
    String,
    Uuid,
    String,
    String,
    String,
    Option<chrono::DateTime<chrono::Utc>>,
    Option<chrono::DateTime<chrono::Utc>>,
    chrono::DateTime<chrono::Utc>,
);

#[derive(Debug, Deserialize)]
pub struct AdminSlotQuery {
    /// One Kenya calendar day. Without it: the last 30 days and everything
    /// after; an older day has to be asked for by its date.
    pub date: Option<NaiveDate>,
}

/// GET /api/v1/admin/slots
pub async fn list_admin_slots(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<AdminSlotQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ManageSlots)?;
    let (from, to) = match q.date {
        Some(day) => {
            let start = kenya_midnight(day);
            (start, Some(start + chrono::Duration::days(1)))
        }
        None => (Utc::now() - chrono::Duration::days(30), None),
    };
    let mut tx = state.begin_authed(&ctx).await?;
    let list = doctor_repo::list_admin_slots(&mut *tx, from, to).await?;
    tx.commit().await?;

    Ok(Json(ApiResponse {
        success: true,
        data: list,
    }))
}

/// POST /api/v1/admin/slots
pub async fn create_or_toggle_slot(
    State(state): State<AppState>,
    ctx: AuthContext,
    Json(payload): Json<SlotToggleRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ManageSlots)?;
    let mut tx = state.begin_authed(&ctx).await?;

    if let Some(slot_id) = payload.slot_id {
        let slot = doctor_repo::find_slot(&mut *tx, slot_id)
            .await?
            .ok_or_else(|| AppError::NotFound("Slot not found.".into()))?;

        let blocked = match payload.action.as_deref() {
            Some("BLOCK") => true,
            Some("UNBLOCK") => false,
            _ => return Err(AppError::Validation("Unsupported slot action.".into())),
        };
        let old_status = slot.status;
        let new_status = if blocked {
            SlotStatus::Blocked
        } else {
            SlotStatus::Available
        };
        if !doctor_repo::set_own_slot_blocked(&mut *tx, slot_id, slot.doctor_id, blocked).await? {
            return Err(AppError::Conflict(
                "Slot availability changed. Refresh the schedule before retrying.".into(),
            ));
        }

        AuditService::log_in_tx(
            &mut *tx,
            AuditLogEntry::new(
                Some(ctx.user_id),
                ctx.role,
                "SLOT_STATUS_TOGGLED",
                "SCHEDULE_SLOT",
                Some(slot_id),
                "SUCCESS",
            )
            .with_before(serde_json::json!({ "status": old_status }))
            .with_after(serde_json::json!({ "status": new_status })),
        )
        .await?;

        tx.commit().await?;

        return Ok(Json(ApiResponse {
            success: true,
            data: serde_json::json!({ "slot_id": slot_id, "status": new_status }),
        }));
    }

    if let (Some(doctor_id), Some(start), Some(end)) =
        (payload.doctor_id, payload.start_time, payload.end_time)
    {
        crate::domain::validation::validate_slot_times(start, end)?;

        let slot = ScheduleSlot {
            id: Uuid::new_v4(),
            doctor_id: DoctorProfileId::from(doctor_id),
            start_time: start,
            end_time: end,
            status: SlotStatus::Available,
            created_at: Utc::now(),
        };
        doctor_repo::insert_slot(&mut *tx, &slot).await?;

        AuditService::log_in_tx(
            &mut *tx,
            AuditLogEntry::new(
                Some(ctx.user_id),
                ctx.role,
                "SLOT_CREATED",
                "SCHEDULE_SLOT",
                Some(slot.id),
                "SUCCESS",
            )
            .with_after(serde_json::json!({
                "doctor_id": slot.doctor_id,
                "start_time": slot.start_time,
                "end_time": slot.end_time,
                "status": slot.status,
            })),
        )
        .await?;

        tx.commit().await?;

        return Ok(Json(ApiResponse {
            success: true,
            data: serde_json::json!(slot),
        }));
    }

    Err(AppError::Validation("Invalid slot parameters.".into()))
}

/// GET /api/v1/admin/patients
///
/// Every patient at once, for an Admin website from before
/// [`get_patient_directory`]. Can go one release later.
pub async fn list_admin_patients(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewPatientDirectory)?;
    let mut tx = state.begin_authed(&ctx).await?;

    let everyone = patient_repo::PatientDirectoryFilter::default();
    let part = directory_search::Part {
        limit: i64::MAX,
        ..Default::default()
    };
    let list = patient_repo::directory_page(&mut *tx, &everyone, &part).await?;
    tx.commit().await?;

    Ok(Json(ApiResponse {
        success: true,
        data: list,
    }))
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PatientDirectoryQuery {
    #[serde(default)]
    pub q: String,
    pub gender: Option<Gender>,
    pub age_from: Option<i32>,
    pub age_to: Option<i32>,
    pub activity: Option<String>,
    pub limit: Option<i64>,
    pub offset: Option<i64>,
    pub names_from: Option<char>,
    pub names_to: Option<char>,
    pub order: Option<DirectoryOrder>,
    pub only: Option<DirectoryOnly>,
}

/// GET /api/v1/admin/patient-directory
///
/// One page of the patient directory: the server searches, filters and sorts,
/// so the browser never holds the whole list. For the PDF it can also send
/// the letters or the people alone, up to 5,000 for one file.
pub async fn get_patient_directory(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<PatientDirectoryQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewPatientDirectory)?;
    let part = directory_part(
        &q.q,
        (q.limit, q.offset),
        (q.names_from, q.names_to),
        q.order,
    )?;
    if !matches!(
        q.activity.as_deref(),
        None | Some("active" | "inactive" | "none")
    ) {
        return Err(no_such_part());
    }
    let filter = patient_repo::PatientDirectoryFilter {
        search: q.q,
        gender: q.gender,
        age_from: q.age_from,
        age_to: q.age_to,
        activity: q.activity,
    };
    let mut tx = state.begin_authed(&ctx).await?;
    let data = if q.only == Some(DirectoryOnly::Letters) {
        letters(patient_repo::directory_letters(&mut *tx, &filter).await?)
    } else {
        let patients = patient_repo::directory_page(&mut *tx, &filter, &part).await?;
        let mut data = serde_json::json!({ "patients": patients });
        if q.only.is_none() {
            let totals = patient_repo::directory_totals(&mut *tx, &filter).await?;
            data["totals"] = serde_json::json!(totals);
        }
        data
    };
    tx.commit().await?;

    Ok(Json(ApiResponse {
        success: true,
        data,
    }))
}

/// GET /api/v1/admin/patients/:id/dossier
pub async fn get_patient_dossier(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewPatientDossier)?;
    let id = PatientProfileId::from(id);
    let mut tx = state.begin_authed(&ctx).await?;

    let patient = patient_repo::find_by_id(&mut *tx, id)
        .await?
        .ok_or_else(|| AppError::NotFound("Patient profile not found.".into()))?;

    let encounters: Vec<_> = crate::repository::appointment_repo::list_of_patient(&mut *tx, id)
        .await?
        .into_iter()
        .map(|a| {
            serde_json::json!({
                "appointment_id": a.id,
                "appointment_number": a.appointment_number,
                "doctor_name": a.with_name.as_deref().unwrap_or("Physician"),
                "modality": a.modality,
                "status": a.status,
                "created_at": a.created_at,
                "clinical_outcome": a.clinical_outcome,
            })
        })
        .collect();

    // That documents exist, never what is in them or where they are kept.
    let vault_records: Vec<_> = prescription_repo::list_intake_documents_for_patient(&mut *tx, id)
        .await?
        .into_iter()
        .map(|d| {
            serde_json::json!({
                "id": d.id,
                "appointment_id": d.appointment_id,
                "page_number": d.page_number,
                "mime_type": d.mime_type,
                "file_size_bytes": d.file_size_bytes,
                "security_status": d.security_status,
                "created_at": d.created_at,
            })
        })
        .collect();
    // For switching the account off: a family member has none of their own, and
    // a deleted account cannot be switched on again.
    let account_active: Option<bool> =
        sqlx::query_scalar("SELECT is_active FROM users WHERE id=$1 AND deleted_at IS NULL")
            .bind(patient.user_id)
            .fetch_optional(&mut *tx)
            .await?;
    tx.commit().await?;
    let open_bookings = match patient.user_id {
        Some(user) => super::account_access_handlers::open_bookings(&state, &ctx, user).await?,
        None => Vec::new(),
    };

    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({
            // Without the medical fields of the profile.
            "patient": {
                "id": patient.id,
                "user_id": patient.user_id,
                "full_name": patient.full_name,
                "date_of_birth": patient.date_of_birth,
                "gender": patient.gender,
                "guardian_patient_id": patient.guardian_patient_id,
                "relationship": patient.relationship,
                "created_at": patient.created_at,
            },
            "encounters": encounters,
            "vault_records": vault_records,
            "account_active": account_active,
            "open_bookings_count": open_bookings.len(),
            "open_bookings": open_bookings,
        }),
    }))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct DataRightsExecutionRequest {
    pub reason: String,
    /// The Admin's own password; needed every time for a patient.
    #[serde(default)]
    pub current_password: String,
}

fn validated_data_rights_reason(reason: &str) -> Result<&str, AppError> {
    let trimmed = reason.trim();
    if !(8..=300).contains(&trimmed.chars().count()) {
        return Err(AppError::Validation(
            "Provide an erasure justification of 8–300 characters.".into(),
        ));
    }
    Ok(trimmed)
}

/// POST /api/v1/admin/patients/:id/data-rights/erase — Data Protection Act
/// 2019 (Kenya) §40 erasure. See `data_rights_service` for the hard-delete
/// vs. anonymize decision and why it is Postgres's FK constraints, not this
/// handler, that make that call.
pub async fn execute_patient_data_rights(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    Json(body): Json<DataRightsExecutionRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ExecuteDataRightsAction)?;
    let reason = validated_data_rights_reason(&body.reason)?;
    crate::services::admin_step_up::require_password(
        &state,
        &ctx,
        &body.current_password,
        "PATIENT_DATA_ERASURE",
    )
    .await?;
    let outcome = data_rights_service::execute_patient_erasure(
        &state,
        &ctx,
        PatientProfileId::from(id),
        reason,
    )
    .await?;
    Ok(data_rights_answer(outcome))
}

/// 202 while something is still to do, 200 when the whole account is done.
fn data_rights_answer(
    outcome: data_rights_service::DataRightsOutcome,
) -> (axum::http::StatusCode, Json<ApiResponse<serde_json::Value>>) {
    (
        if outcome.outcome == "PENDING" {
            axum::http::StatusCode::ACCEPTED
        } else {
            axum::http::StatusCode::OK
        },
        Json(ApiResponse {
            success: true,
            data: serde_json::json!({
                "outcome": outcome.outcome,
                "job_id": outcome.job_id,
                "family_members": outcome.family_members,
            }),
        }),
    )
}

/// POST /api/v1/admin/peers/:peer_id/data-rights/erase — the same for a Peer
/// Navigator. The profile stays without the person, and no Patient can find or
/// book it.
pub async fn execute_peer_data_rights(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    Json(body): Json<DataRightsExecutionRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ExecuteDataRightsAction)?;
    crate::services::admin_step_up::require(&state, &ctx).await?;
    let reason = validated_data_rights_reason(&body.reason)?;
    let outcome = data_rights_service::execute_peer_erasure(&state, &ctx, id, reason).await?;
    Ok(data_rights_answer(outcome))
}

/// POST /api/v1/admin/doctors/:id/data-rights/erase — doctor-side mirror of
/// `execute_patient_data_rights`.
pub async fn execute_doctor_data_rights(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    Json(body): Json<DataRightsExecutionRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ExecuteDataRightsAction)?;
    crate::services::admin_step_up::require(&state, &ctx).await?;
    let reason = validated_data_rights_reason(&body.reason)?;
    let outcome = data_rights_service::execute_doctor_erasure(
        &state,
        &ctx,
        DoctorProfileId::from(id),
        reason,
    )
    .await?;
    Ok(data_rights_answer(outcome))
}

/// GET /api/v1/admin/doctors/pending-verification
pub async fn list_pending_doctor_verifications(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ManageProfessionalVerification)?;
    let mut tx = state.begin_authed(&ctx).await?;
    let queue = doctor_repo::list_pending_verifications(&mut *tx).await?;
    tx.commit().await?;
    Ok(Json(ApiResponse {
        success: true,
        data: queue,
    }))
}

/// POST /api/v1/admin/doctors/:id/verify
pub async fn verify_doctor_professional_registration(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    Json(payload): Json<ProfessionalReviewRequest>,
) -> Result<impl IntoResponse, AppError> {
    crate::services::admin_step_up::require(&state, &ctx).await?;
    review_doctor_professional_registration(
        state,
        ctx,
        DoctorProfileId::from(id),
        payload,
        ProfessionalVerificationStatus::Verified,
    )
    .await
}

/// POST /api/v1/admin/doctors/:id/reject
pub async fn reject_doctor_professional_registration(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    Json(payload): Json<ProfessionalReviewRequest>,
) -> Result<impl IntoResponse, AppError> {
    review_doctor_professional_registration(
        state,
        ctx,
        DoctorProfileId::from(id),
        payload,
        ProfessionalVerificationStatus::Rejected,
    )
    .await
}

async fn review_doctor_professional_registration(
    state: AppState,
    ctx: AuthContext,
    id: DoctorProfileId,
    payload: ProfessionalReviewRequest,
    status: ProfessionalVerificationStatus,
) -> Result<Json<ApiResponse<serde_json::Value>>, AppError> {
    abac::authorize(&ctx, Action::ManageProfessionalVerification)?;
    crate::services::admin_step_up::require(&state, &ctx).await?;
    let note = payload
        .note
        .map(|n| crate::domain::validation::validate_admin_text_field(&n, "Review note", 1000))
        .transpose()?;
    let mut tx = state.begin_authed(&ctx).await?;
    let doc = doctor_repo::find_by_id(&mut *tx, id)
        .await?
        .ok_or_else(|| AppError::NotFound("Doctor profile not found.".into()))?;
    // `DoctorProfile` carries no email column; only `users` does. Read
    // while the transaction is open (cheap, no network I/O) so the value is
    // ready for the post-commit, fire-and-forget email send below.
    // `find_email_by_id`, never `find_by_id` — this transaction runs under
    // the ordinary Admin/Api role, which has no column grant on
    // `password_hash` at all; `find_by_id` selects it unconditionally and
    // fails the whole query with "permission denied for table users".
    let doctor_email =
        crate::repository::user_repo::find_email_by_id(&mut *tx, doc.user_id).await?;
    if !doctor_repo::review_professional_registration(
        &mut *tx,
        id,
        status,
        ctx.user_id,
        note.as_deref(),
    )
    .await?
    {
        return Err(AppError::Conflict(
            "Only pending professional registrations can be reviewed.".into(),
        ));
    }
    let verified = status == ProfessionalVerificationStatus::Verified;
    // This review's own id, in its notification and email keys: a doctor can
    // be rejected again after resubmitting (bug audit backend services S-7).
    let review_id = Uuid::new_v4();
    if verified {
        crate::services::NotificationService::notify_registration_verified(
            &mut tx,
            doc.user_id,
            id.into_inner(),
        )
        .await?;
        crate::services::NotificationService::notify_doctor_welcome_greeting(
            &mut tx,
            doc.user_id,
            id.into_inner(),
        )
        .await?;
    } else {
        crate::services::NotificationService::notify_registration_rejected(
            &mut tx,
            doc.user_id,
            id.into_inner(),
            review_id,
        )
        .await?;
    }
    AuditService::log_in_tx(
        &mut *tx,
        AuditLogEntry::new(Some(ctx.user_id), ctx.role,
            if verified { "DOCTOR_PROFESSIONAL_VERIFY" } else { "DOCTOR_PROFESSIONAL_REJECT" },
            "DOCTOR_PROFILE", Some(id.into_inner()), if verified { "SUCCESS" } else { "REJECTED" })
            .with_reason(note)
            .with_before(serde_json::json!({"professional_verification_status": doc.professional_verification_status}))
            .with_after(serde_json::json!({"professional_verification_status": status})),
    ).await?;

    // Phase 1B: atomic creation of the email intent alongside the business
    // event, on this same transaction — see
    // `email_outbox_repo::enqueue_transactional`'s doc comment. Content is
    // rendered later, at dispatch time, from the doctor_profiles row just
    // updated above.
    let review_outbox_id = if let Some(email) = doctor_email.as_deref() {
        let (email_type, dedup_key) = if verified {
            (
                "DOCTOR_APPROVED",
                format!("doctor-approved:{}", id.into_inner()),
            )
        } else {
            (
                "DOCTOR_REJECTED",
                format!("doctor-rejected:{}:{review_id}", id.into_inner()),
            )
        };
        let outbox_id = Uuid::new_v4();
        crate::repository::email_outbox_repo::enqueue_transactional(
            &mut *tx,
            outbox_id,
            email_type,
            email,
            &dedup_key,
            "DOCTOR_PROFILE",
            id.into_inner(),
            crate::repository::email_outbox_repo::transactional_email_expiry(),
        )
        .await?;
        Some(outbox_id)
    } else {
        None
    };
    tx.commit().await?;

    // Fire-and-forget, after commit (never awaited — must not delay this
    // already-committed response). The durable fallback is the periodic
    // scheduler pass.
    if let Some(outbox_id) = review_outbox_id {
        let state = state.clone();
        tokio::spawn(async move {
            crate::services::email_dispatch_worker::dispatch_now(&state, outbox_id).await;
        });
    }

    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({"doctor_id": id, "professional_verification_status": status, "is_verified": verified, "status": status}),
    }))
}

/// GET /api/v1/admin/compliance/alerts
pub async fn get_compliance_alerts(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewComplianceAlerts)?;
    let mut tx = state.begin_authed(&ctx).await?;

    let prescriptions = prescription_repo::list_all_prescriptions(&mut *tx).await?;

    let mut alerts = Vec::new();
    for rx in &prescriptions {
        if let Some(notes) = &rx.doctor_notes {
            let lower = notes.to_lowercase();
            if lower.contains("morphine")
                || lower.contains("pethidine")
                || lower.contains("schedule h")
            {
                let doc_name = doctor_repo::find_by_id(&mut *tx, rx.doctor_id)
                    .await?
                    .map(|d| d.full_name)
                    .unwrap_or_else(|| "Doctor".into());

                // Never the patient's name or the doctor's clinical notes:
                // Admin sees that a prescription was flagged, not its
                // content (bug audit backend 1).
                alerts.push(serde_json::json!({
                    "id": rx.id,
                    "rx_number": rx.rx_number,
                    "doctor_name": doc_name,
                    "category": "Schedule H / Narcotics Dispensation",
                    "flag_reason": "Contains controlled substance keywords requiring DGDA counter-signature",
                    "created_at": rx.created_at,
                    "status": "FLAGGED",
                }));
            }
        }
    }
    tx.commit().await?;

    Ok(Json(ApiResponse {
        success: true,
        data: alerts,
    }))
}

/// GET /api/v1/admin/logs
pub async fn list_admin_logs(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewLogs)?;
    let mut tx = state.begin_authed(&ctx).await?;
    let logs = audit_repo::list_recent(&mut *tx, 500).await?;
    tx.commit().await?;
    Ok(Json(ApiResponse {
        success: true,
        data: logs,
    }))
}

/// POST /api/v1/admin/logs/simulate
pub async fn simulate_admin_log(
    State(state): State<AppState>,
    ctx: AuthContext,
    Json(payload): Json<SimulateLogRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::SimulateLog)?;
    if !state.config.simulations_allowed() {
        return Err(AppError::Forbidden(
            "Simulation is unavailable in this environment.".into(),
        ));
    }

    let action =
        crate::domain::validation::validate_admin_text_field(&payload.action, "Action", 150)?;
    let subsystem =
        crate::domain::validation::validate_admin_text_field(&payload.subsystem, "Subsystem", 150)?;
    let severity =
        crate::domain::validation::validate_admin_text_field(&payload.severity, "Severity", 150)?;
    let error_summary = crate::domain::validation::validate_admin_text_field(
        &payload.error_summary,
        "Error summary",
        1000,
    )?;
    let event = AuditService::log(
        &state,
        &ctx,
        AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            action,
            subsystem,
            Some(Uuid::new_v4()),
            severity.to_uppercase(),
        )
        .with_reason(Some(error_summary)),
    )
    .await?;

    let _ = payload.stack_trace;

    Ok((
        axum::http::StatusCode::CREATED,
        Json(ApiResponse {
            success: true,
            data: event,
        }),
    ))
}

/// GET /api/v1/admin/system-errors — the Operations/System Errors surface
/// (distinct from `/admin/logs`'s `audit_events`-backed Logs screen). Genuine
/// backend technical failures only — see `system_error.rs` module docs and
/// `docs/CHECKPOINT.md` §8 for why these are never merged with grievances.
#[derive(Debug, Deserialize)]
pub struct ListSystemErrorsQuery {
    pub severity: Option<String>,
    pub status: Option<String>,
    pub subsystem: Option<String>,
    pub page: Option<i64>,
    pub page_size: Option<i64>,
}

pub async fn list_system_errors(
    State(state): State<AppState>,
    ctx: AuthContext,
    axum::extract::Query(q): axum::extract::Query<ListSystemErrorsQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewSystemErrors)?;
    let mut tx = state.begin_authed(&ctx).await?;

    let page_size = q.page_size.unwrap_or(50).clamp(1, 200);
    let page = q.page.unwrap_or(1).max(1);
    let offset = (page - 1) * page_size;

    let filter = system_error_repo::SystemErrorFilter {
        severity: q.severity,
        status: q.status,
        subsystem: q.subsystem,
    };
    let items = system_error_repo::list(&mut *tx, &filter, page_size, offset).await?;
    // Which account each incident was for (product owner, 2026-12-23).
    let impacted: Vec<Uuid> = items
        .iter()
        .filter_map(|item| item.impacted_user_id.map(|id| id.into_inner()))
        .collect();
    let accounts = system_error_repo::impacted_accounts(&mut *tx, &impacted).await?;
    let total = system_error_repo::count(&mut *tx, &filter).await?;
    let open_count = system_error_repo::count_open(&mut *tx).await?;
    let open_critical_count = system_error_repo::count_open_critical(&mut *tx).await?;
    // Additive: whole-table counts for the page's tiles, tabs and badges, so
    // they no longer depend on which page of rows was loaded.
    let summary = system_error_repo::summary(&mut *tx).await?;
    tx.commit().await?;

    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({
            "items": items,
            "page": page,
            "page_size": page_size,
            "total": total,
            "open_count": open_count,
            "open_critical_count": open_critical_count,
            "summary": summary,
            "impacted_accounts": accounts,
        }),
    }))
}

/// GET /api/v1/admin/system-errors/:id
pub async fn get_system_error(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewSystemErrors)?;
    let mut tx = state.begin_authed(&ctx).await?;
    let item = system_error_repo::find_by_id(&mut *tx, id)
        .await?
        .ok_or_else(|| AppError::NotFound("System error log not found.".into()))?;
    tx.commit().await?;
    Ok(Json(ApiResponse {
        success: true,
        data: item,
    }))
}

/// POST /api/v1/admin/system-errors/:id/acknowledge
pub async fn acknowledge_system_error(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::AcknowledgeSystemError)?;
    let mut tx = state.begin_authed(&ctx).await?;
    let item = system_error_repo::find_by_id(&mut *tx, id)
        .await?
        .ok_or_else(|| AppError::NotFound("System error log not found.".into()))?;
    if !system_error_repo::acknowledge(&mut *tx, id, ctx.user_id).await? {
        // Read again: another Admin may have been faster.
        let now = system_error_repo::find_by_id(&mut *tx, id).await?;
        if now.is_some_and(|e| e.status == "ACKNOWLEDGED") {
            return Ok(Json(ApiResponse {
                success: true,
                data: serde_json::json!({ "id": id, "status": "ACKNOWLEDGED" }),
            }));
        }
        return Err(already_resolved());
    }

    AuditService::log_in_tx(
        &mut *tx,
        AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            "SYSTEM_ERROR_ACKNOWLEDGED",
            "SYSTEM_ERROR_LOG",
            Some(id),
            "SUCCESS",
        )
        .with_before(serde_json::json!({ "status": item.status }))
        .with_after(serde_json::json!({ "status": "ACKNOWLEDGED" })),
    )
    .await?;

    tx.commit().await?;

    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({ "id": id, "status": "ACKNOWLEDGED" }),
    }))
}

fn already_resolved() -> AppError {
    AppError::Conflict("This problem was already resolved. Refresh to see by whom.".into())
}

#[derive(Debug, Deserialize)]
pub struct ResolveSystemErrorRequest {
    pub resolution_note: Option<String>,
}

/// POST /api/v1/admin/system-errors/:id/resolve
pub async fn resolve_system_error(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    Json(payload): Json<ResolveSystemErrorRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ResolveSystemError)?;
    let payload = ResolveSystemErrorRequest {
        resolution_note: payload
            .resolution_note
            .map(|n| {
                crate::domain::validation::validate_admin_text_field(&n, "Resolution note", 1000)
            })
            .transpose()?,
    };
    let mut tx = state.begin_authed(&ctx).await?;
    let item = system_error_repo::find_by_id(&mut *tx, id)
        .await?
        .ok_or_else(|| AppError::NotFound("System error log not found.".into()))?;
    let resolved = system_error_repo::resolve(
        &mut *tx,
        id,
        ctx.user_id,
        payload.resolution_note.as_deref(),
    )
    .await?;
    if !resolved {
        let now = system_error_repo::find_by_id(&mut *tx, id).await?;
        if now.is_some_and(|e| e.resolved_by == Some(ctx.user_id)) {
            return Ok(Json(ApiResponse {
                success: true,
                data: serde_json::json!({ "id": id, "status": "RESOLVED" }),
            }));
        }
        return Err(already_resolved());
    }

    AuditService::log_in_tx(
        &mut *tx,
        AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            "SYSTEM_ERROR_RESOLVED",
            "SYSTEM_ERROR_LOG",
            Some(id),
            "SUCCESS",
        )
        .with_before(serde_json::json!({ "status": item.status }))
        .with_after(
            serde_json::json!({ "status": "RESOLVED", "resolution_note": payload.resolution_note }),
        ),
    )
    .await?;

    tx.commit().await?;

    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({ "id": id, "status": "RESOLVED" }),
    }))
}

#[derive(Debug, Deserialize)]
pub struct SimulateSystemErrorRequest {
    pub scenario: String,
    pub severity: String,
    pub custom_note: Option<String>,
    pub impacted_user_id: Option<Uuid>,
}

/// Fixed, named failure presets mirroring `docs/design/prototype/index.html`'s
/// "Simulate App Failure" scenario dropdown — kept as `&'static str` tuples
/// (not admin-supplied free text) because `system_error::ErrorEvent`'s
/// `subsystem`/`component`/`error_code` fields are deliberately `&'static
/// str`: a stable, finite vocabulary is what makes the fingerprint/dedup
/// mechanism in `system_error.rs` meaningful in the first place.
fn system_error_scenario_preset(
    scenario: &str,
) -> Option<(
    &'static str,
    &'static str,
    &'static str,
    &'static str,
    &'static str,
)> {
    match scenario {
        "webrtc_ice" => Some((
            "AGORA_RTC",
            "AgoraIceNegotiation",
            "ICE_NEGOTIATION_FAILED",
            "Agora WebRTC ICE candidate relay failed during channel join.",
            "services/backend/src/services/agora_token_service.rs:1 (simulated — no real RTC session occurred)",
        )),
        "clinical_triage" => Some((
            "CLINICAL_RX_ENGINE",
            "PrescriptionTriageValidator",
            "SCHEDULE_VIOLATION",
            "Prescription triage flagged a controlled-substance keyword requiring counter-signature.",
            "services/backend/src/api/v1/prescription_handlers.rs:1 (simulated — no real prescription was touched)",
        )),
        "offline_sync" => Some((
            "SYNC_OFFLINE_CACHE",
            "MutationSyncResolver",
            "SYNC_CONFLICT",
            "Offline mutation queue produced a conflicting write on reconnect.",
            "services/backend/src/services/document_storage_service.rs:1 (simulated — no real document was touched)",
        )),
        "kyc_hub_down" => Some((
            "PROFESSIONAL_KYC_HUB",
            "CredentialRegistryClient",
            "REGISTRY_UNAVAILABLE",
            "Professional registry verification service returned a maintenance response.",
            "services/backend/src/api/v1/admin_handlers.rs:1 (simulated — no real registry call occurred)",
        )),
        "sms_otp" => Some((
            "AUTH_OTP_GATEWAY",
            "SmsOtpDispatcher",
            "TELCO_RATE_LIMIT",
            "SMS OTP delivery was throttled by the telecom carrier gateway.",
            "services/backend/src/services/auth_service.rs:1 (simulated — no real OTP was sent)",
        )),
        _ => None,
    }
}

/// POST /api/v1/admin/system-errors/simulate — dev/staging only (per
/// `docs/ERROR_HANDLING.md` §3: "Failure simulation is available only in
/// development and staging environments. It is stripped from production
/// builds."). Writes a real row into `system_error_logs` via the same
/// `system_error::report_sync` path a genuine backend failure would use —
/// deliberately *not* the `/admin/logs/simulate` endpoint above, which
/// writes to the separate `audit_events` trail. Gated by the same
/// `Action::SimulateLog` ABAC rule as that endpoint (SecurityAdmin |
/// PlatformAdmin).
pub async fn simulate_system_error(
    State(state): State<AppState>,
    ctx: AuthContext,
    Json(payload): Json<SimulateSystemErrorRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::SimulateLog)?;

    if !state.config.simulations_allowed() {
        return Err(AppError::Forbidden(
            "Failure simulation is disabled in production.".into(),
        ));
    }

    let (subsystem, component, error_code, default_message, stack_trace) =
        system_error_scenario_preset(&payload.scenario).ok_or_else(|| {
            AppError::Validation(format!(
                "Unknown simulation scenario '{}'.",
                payload.scenario
            ))
        })?;

    let severity = match payload.severity.to_uppercase().as_str() {
        "CRITICAL" => ErrorSeverity::Critical,
        "ERROR" => ErrorSeverity::Error,
        "WARNING" => ErrorSeverity::Warning,
        other => {
            return Err(AppError::Validation(format!(
                "Unknown severity '{other}'. Expected CRITICAL, ERROR, or WARNING."
            )))
        }
    };

    let custom_note = payload
        .custom_note
        .map(|n| crate::domain::validation::validate_admin_text_field(&n, "Custom note", 300))
        .transpose()?;
    let message = match custom_note.as_deref() {
        Some(note) if !note.is_empty() => format!("{default_message} [{note}]"),
        _ => default_message.to_string(),
    };

    let request_id = format!("SIM-{}", Uuid::new_v4());
    let mut event = crate::system_error::ErrorEvent::new(
        severity, subsystem, component, error_code, message, request_id,
    )
    .with_stack_trace(stack_trace);
    if let Some(user_id) = payload.impacted_user_id {
        event = event.with_user(user_id);
    }

    let id = crate::system_error::report_sync(&state.system_db, event)
        .await
        .map_err(AppError::Database)?;

    let mut tx = state.begin_authed(&ctx).await?;
    let item = system_error_repo::find_by_id(&mut *tx, id)
        .await?
        .ok_or_else(|| {
            AppError::internal("Simulated system error row vanished after insert.".into())
        })?;
    tx.commit().await?;

    Ok((
        axum::http::StatusCode::CREATED,
        Json(ApiResponse {
            success: true,
            data: item,
        }),
    ))
}

/// GET /api/v1/admin/grievances
pub async fn list_admin_grievances(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewGrievanceQueue)?;
    let mut tx = state.begin_authed(&ctx).await?;

    let grievances = grievance_repo::list_all(&mut *tx).await?;
    // M8-G-20: every one of the four lookups below previously whole-table-
    // fetched (`patient_repo::list`/`consultation_repo::list_all`/
    // `appointment_repo::list_all`/`doctor_repo::list`) just to resolve
    // evidence for the (typically far smaller) set of grievances actually
    // being displayed — measured at well over 100ms combined under a
    // 10,000-appointment/10,000-session fixture. Each is now scoped to only
    // the ids this grievance list actually references, via the already-
    // established `find_by_ids` pattern (three of the four functions already
    // existed for exactly this reason; `doctor_repo`/`consultation_repo`
    // gained the same scoped function here). Batch related evidence; never
    // perform an evidence query per grievance.
    let patient_ids: Vec<PatientProfileId> = grievances.iter().map(|g| g.patient_id).collect();
    let patient_name_by_id: HashMap<PatientProfileId, String> =
        patient_repo::find_by_ids(&mut *tx, &patient_ids)
            .await?
            .into_iter()
            .map(|p| (p.id, p.full_name))
            .collect();
    let session_ids: Vec<Uuid> = grievances.iter().map(|g| g.consultation_id).collect();
    let session_by_id: HashMap<Uuid, ConsultationSession> =
        consultation_repo::find_by_ids(&mut *tx, &session_ids)
            .await?
            .into_iter()
            .map(|s| (s.id, s))
            .collect();
    let appointment_ids: Vec<Uuid> = session_by_id.values().map(|s| s.appointment_id).collect();
    let appt_by_id: HashMap<Uuid, Appointment> =
        crate::repository::appointment_repo::find_by_ids(&mut *tx, &appointment_ids)
            .await?
            .into_iter()
            .map(|a| (a.id, a))
            .collect();
    let doctor_ids: Vec<DoctorProfileId> = appt_by_id.values().map(|a| a.doctor_id).collect();
    let doctor_by_id: HashMap<DoctorProfileId, DoctorProfile> =
        doctor_repo::find_by_ids(&mut *tx, &doctor_ids)
            .await?
            .into_iter()
            .map(|d| (d.id, d))
            .collect();
    let telemetry_by_session: HashMap<Uuid, ConsultationTelemetry> =
        consultation_repo::list_telemetry_by_session_ids(&mut *tx, &session_ids)
            .await?
            .into_iter()
            .map(|t| (t.session_id, t))
            .collect();

    let decisions: HashMap<Uuid,serde_json::Value> = sqlx::query_as("SELECT DISTINCT ON(grievance_id) grievance_id,jsonb_build_object('action',action_type,'date',adjudicated_at,'admin',adjudicated_by_admin_id,'notes',audit_notes) FROM grievance_adjudications WHERE superseded_at IS NULL ORDER BY grievance_id,adjudicated_at DESC,id DESC").fetch_all(&mut *tx).await?.into_iter().collect();
    let mut list = Vec::new();
    for g in &grievances {
        let patient_name = patient_name_by_id
            .get(&g.patient_id)
            .cloned()
            .unwrap_or_else(|| "Patient".into());

        let session = session_by_id.get(&g.consultation_id);
        let doctor = session
            .and_then(|s| appt_by_id.get(&s.appointment_id))
            .and_then(|a| doctor_by_id.get(&a.doctor_id));

        let telemetry = telemetry_by_session.get(&g.consultation_id);
        let appointment = session.and_then(|s| appt_by_id.get(&s.appointment_id));

        list.push(serde_json::json!({
            "id": g.id,
            "grievance_number": g.grievance_number,
            "patient_id": g.patient_id,
            "patient_name": patient_name,
            "consultation_id": g.consultation_id,
            "doctor_name": doctor.map(|d|&d.full_name),
            "doctor_license": doctor.map(|d|&d.license_number),
            "doctor_specialty": doctor.map(|d|&d.primary_specialty),
            "doctor_hospital": doctor.map(|d|&d.current_hospital),
            "adjudication": decisions.get(&g.id),
            "doctor_id": appointment.map(|a|a.doctor_id),
            "appointment_id": appointment.map(|a|a.id),
            "modality": appointment.map(|a|a.modality),
            "target_type": g.target_type,
            "category": g.category,
            "claim_summary": g.claim_summary,
            "status": g.status,
            "created_at": g.created_at,
            "telemetry": telemetry.map(|t| serde_json::json!({
                "duration_seconds": t.call_duration_seconds,
                "packet_loss_percent": t.packet_loss_percent.as_ref().map(|p| p.to_string()),
                "rtt_ms": t.round_trip_time_ms,
                "connection_state": t.connection_state,
                "premature_end": t.premature_end,
                "prescription_issued": t.prescription_issued,
            })),
        }));
    }
    tx.commit().await?;

    Ok(Json(ApiResponse {
        success: true,
        data: list,
    }))
}

/// GET /api/v1/admin/consultations/:session_id/timeline — detailed call
/// event timeline + reconnect reconstruction + correlated grievances/system
/// errors for one consultation session. See
/// `ConsultationService::get_session_timeline`.
pub async fn get_consultation_timeline(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(session_id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewConsultationTimeline)?;
    let data = ConsultationService::get_session_timeline(&state, &ctx, session_id).await?;
    Ok(Json(ApiResponse {
        success: true,
        data,
    }))
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ConsultationRecoveryResolutionRequest {
    pub outcome: String,
    pub reason: String,
}

/// POST /api/v1/admin/consultations/:session_id/recovery-resolution
///
/// This is an adjudication record, not a completion/refund operation. The
/// database function locks the session at the same boundary as the B4 expiry
/// worker and leaves appointment, session and payment state untouched.
pub async fn resolve_consultation_recovery(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(session_id): Path<Uuid>,
    Json(body): Json<ConsultationRecoveryResolutionRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewConsultationTimeline)?;
    let reason =
        crate::domain::validation::validate_admin_text_field(&body.reason, "Reason", 1000)?;
    if reason.chars().count() < 8 {
        return Err(AppError::Validation(
            "A resolution reason of at least 8 characters is required.".into(),
        ));
    }
    // Consultations are free, so no recovery can leave a finance action
    // open; PENDING_FINANCE_ACTION survives only on historical rows.
    if body.outcome != "RESOLVED_NO_SETTLEMENT" {
        return Err(AppError::Validation(
            "Unsupported recovery resolution outcome.".into(),
        ));
    }
    let mut tx = state.begin_authed(&ctx).await?;
    let result = sqlx::query_as::<_, (Uuid, String)>(
        "SELECT resolution_id, result FROM admin_resolve_consultation_recovery($1,$2,$3,$4)",
    )
    .bind(session_id)
    .bind(&body.outcome)
    .bind(&reason)
    .bind(ctx.user_id)
    .fetch_one(&mut *tx)
    .await
    .map_err(|error| {
        let code = error
            .as_database_error()
            .and_then(|database| database.code())
            .map(|value| value.to_string());
        match code.as_deref() {
            Some("42501") => AppError::Forbidden("Admin role required.".into()),
            Some("P0002") => AppError::NotFound("Consultation session not found.".into()),
            Some("40001") => {
                AppError::Conflict("A different resolution is already recorded.".into())
            }
            Some("55000") => AppError::Conflict("The consultation is not awaiting review.".into()),
            _ => AppError::Database(error),
        }
    })?;
    if result.1 == "RESOLVED" {
        let resolved_appointment_id: Uuid =
            sqlx::query_scalar("SELECT appointment_id FROM consultation_sessions WHERE id=$1")
                .bind(session_id)
                .fetch_one(&mut *tx)
                .await?;
        crate::services::NotificationService::notify_consultation_recovery_resolved(
            &mut tx,
            resolved_appointment_id,
            session_id,
            &body.outcome,
        )
        .await?;
    }
    AuditService::log_in_tx(
        &mut *tx,
        AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            "CONSULTATION_RECOVERY_RESOLVED",
            "CONSULTATION_SESSION",
            Some(session_id),
            "SUCCESS",
        )
        .with_reason(Some(reason))
        .with_after(serde_json::json!({
            "outcome": body.outcome,
            "resolution_id": result.0,
            "financial_state_unchanged": true,
        })),
    )
    .await?;
    tx.commit().await?;
    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({"resolution_id": result.0, "result": result.1}),
    }))
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ReleaseLiveReservationRequest {
    pub user_id: Uuid,
    pub reason: String,
}

/// POST /api/v1/admin/consultations/live-reservations/release
///
/// M8-G-30 manual recovery path: deletes one user's stuck
/// `consultation_live_reservations` row (e.g. after a lost Agora Left
/// webhook left it CONFIRMED with no further event before the emergency
/// backstop). This never touches appointment, consultation session, or
/// financial state — see docs/archive/MILESTONE_8_SINGLE_LIVE_CONSULTATION_DESIGN.md
/// §7.3. Releasing a reservation is not, and must never be read as, proof
/// that the user actually disconnected from Agora.
pub async fn release_live_reservation(
    State(state): State<AppState>,
    ctx: AuthContext,
    Json(body): Json<ReleaseLiveReservationRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewConsultationTimeline)?;
    let reason =
        crate::domain::validation::validate_admin_text_field(&body.reason, "Reason", 1000)?;
    if reason.chars().count() < 8 {
        return Err(AppError::Validation(
            "A release reason of at least 8 characters is required.".into(),
        ));
    }
    let mut tx = state.begin_authed(&ctx).await?;
    let result = sqlx::query_as::<_, (bool, String, Option<Uuid>, Option<Uuid>)>(
        "SELECT released, result, released_appointment_id, released_session_id \
         FROM admin_release_live_reservation($1,$2,$3)",
    )
    .bind(body.user_id)
    .bind(&reason)
    .bind(ctx.user_id)
    .fetch_one(&mut *tx)
    .await
    .map_err(|error| {
        let code = error
            .as_database_error()
            .and_then(|database| database.code())
            .map(|value| value.to_string());
        match code.as_deref() {
            Some("42501") => AppError::Forbidden("Admin role required.".into()),
            Some("22023") => {
                AppError::Validation("A release reason of 8-1000 characters is required.".into())
            }
            _ => AppError::Database(error),
        }
    })?;
    let (released, outcome, released_appointment_id, released_session_id) = result;
    AuditService::log_in_tx(
        &mut *tx,
        AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            "LIVE_RESERVATION_MANUALLY_RELEASED",
            "CONSULTATION_SESSION",
            released_session_id,
            if released {
                "SUCCESS"
            } else {
                "NO_RESERVATION"
            },
        )
        .with_reason(Some(reason))
        .with_after(serde_json::json!({
            "target_user_id": body.user_id,
            "released": released,
            "released_appointment_id": released_appointment_id,
            "consultation_or_financial_state_unchanged": true,
        })),
    )
    .await?;
    tx.commit().await?;
    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({"released": released, "result": outcome}),
    }))
}
