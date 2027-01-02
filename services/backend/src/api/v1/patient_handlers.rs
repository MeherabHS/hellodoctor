// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Patient-facing profile and appointment-list endpoints.
//!
//! Added for the Patient Flutter client build: confirmed by direct router
//! inspection that no `/patients/*` route existed before this file — the
//! former phone-OTP login (removed 2026-11-14) auto-created a
//! placeholder `patient_profiles` row (`full_name: "Patient User"`,
//! `date_of_birth: 1995-01-01`, `gender: Other`) with no prior way for a
//! patient to read or correct it, and no prior way for a patient to list
//! their own appointments (`/doctor/appointments` is doctor-scoped only).

use crate::abac::{self, Action};
use crate::api::json::Json;
use crate::api::middleware::idempotency::Idempotency;
use crate::auth_context::AuthContext;
use crate::domain::ids::PatientProfileId;
use crate::domain::models::{Gender, PatientProfile};
use crate::domain::validation::{
    normalize_kenya_phone_number, validate_person_name, validate_published_text,
};
use crate::error::AppError;
use crate::rate_limit;
use crate::repository::{idempotency_repo, patient_repo, AppState};
use crate::services::qna::QnaChannel;
use axum::{
    extract::{Path, Query, State},
    response::IntoResponse,
};
use bigdecimal::BigDecimal;
use chrono::{NaiveDate, Utc};
use serde::{Deserialize, Serialize};
use serde_json::json;
use sqlx::Row;

#[derive(Debug, Serialize)]
pub struct ApiResponse<T> {
    pub success: bool,
    pub data: T,
}

pub async fn get_own_profile(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PatientRead)?;
    let id = ctx.patient_profile_id(&state).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    let profile = patient_repo::find_by_id(&mut *tx, id)
        .await?
        .ok_or_else(|| AppError::NotFound("Patient profile not found.".into()))?;
    let (address, county) = patient_repo::find_home(&mut *tx, id).await?;
    tx.commit().await?;
    let mut data = serde_json::to_value(profile)
        .map_err(|_| AppError::internal("Patient profile could not be read.".into()))?;
    data["residential_address"] = json!(address);
    data["county"] = json!(county);
    Ok(Json(ApiResponse {
        success: true,
        data,
    }))
}

#[derive(Debug, Deserialize)]
pub struct PatientProfileUpdate {
    pub full_name: Option<String>,
    pub date_of_birth: Option<NaiveDate>,
    pub gender: Option<Gender>,
    pub blood_group: Option<String>,
    pub weight_kg: Option<BigDecimal>,
    pub emergency_contact_phone: Option<String>,
    pub emergency_contact_relation: Option<String>,
    /// Only meaningful for a dependent profile — ignored (harmlessly
    /// written, but never read by anything) if sent against the caller's
    /// own self profile via `PATCH /patients/me`.
    pub relationship: Option<String>,
    /// Self profile only (`PATCH /patients/me`); ignored for dependents.
    pub residential_address: Option<String>,
    /// Kisumu or Nairobi. Self profile only, like the address: dependents
    /// count where their guardian lives.
    pub county: Option<String>,
    /// Optional fields the patient emptied on the form, set to NULL. Only
    /// [`CLEARABLE_PROFILE_FIELDS`] can be cleared (bug audit F9: emptying
    /// one was silently ignored, because a missing value means "keep").
    #[serde(default)]
    pub clear: Vec<String>,
}

/// The optional profile fields a patient may empty. Name, date of birth,
/// gender, relationship and address are required and cannot be cleared.
const CLEARABLE_PROFILE_FIELDS: [&str; 4] = [
    "blood_group",
    "weight_kg",
    "emergency_contact_phone",
    "emergency_contact_relation",
];

/// Checks `clear`: only [`CLEARABLE_PROFILE_FIELDS`], and never a field the
/// same request also sets.
fn validate_clear(body: &PatientProfileUpdate) -> Result<(), AppError> {
    for field in &body.clear {
        let also_set = match field.as_str() {
            "blood_group" => body.blood_group.is_some(),
            "weight_kg" => body.weight_kg.is_some(),
            "emergency_contact_phone" => body.emergency_contact_phone.is_some(),
            "emergency_contact_relation" => body.emergency_contact_relation.is_some(),
            _ => {
                return Err(AppError::Validation(format!(
                    "clear accepts only {}.",
                    CLEARABLE_PROFILE_FIELDS.join(", ")
                )));
            }
        };
        if also_set {
            return Err(AppError::Validation(format!(
                "{field} cannot be set and cleared in one request."
            )));
        }
    }
    Ok(())
}

/// Shared by `update_own_profile`, `create_dependent_profile`, and
/// `update_dependent_profile` — the same field-shape validation applies to
/// a self profile and a dependent profile alike. Returns the
/// Kenya-phone-normalized `emergency_contact_phone`, since that one field's
/// validation also transforms the value, not just checks it.
fn validate_profile_fields(
    full_name: Option<&str>,
    blood_group: Option<&str>,
    emergency_contact_relation: Option<&str>,
    emergency_contact_phone: Option<&str>,
    date_of_birth: Option<NaiveDate>,
    weight_kg: Option<&BigDecimal>,
    relationship: Option<&str>,
) -> Result<Option<String>, AppError> {
    // The lengths are those of the columns in `patient_profiles`.
    if let Some(name) = full_name {
        if name.trim().is_empty() || name.chars().count() > 120 {
            return Err(AppError::Validation(
                "full_name must contain 1-120 characters.".into(),
            ));
        }
    }
    if let Some(bg) = blood_group {
        if bg.chars().count() > 5 {
            return Err(AppError::Validation(
                "blood_group must be at most 5 characters.".into(),
            ));
        }
    }
    if let Some(rel) = emergency_contact_relation {
        if rel.chars().count() > 50 {
            return Err(AppError::Validation(
                "emergency_contact_relation must be at most 50 characters.".into(),
            ));
        }
    }
    if let Some(rel) = relationship {
        if rel.trim().is_empty() || rel.chars().count() > 30 {
            return Err(AppError::Validation(
                "relationship must contain 1-30 characters.".into(),
            ));
        }
    }
    if let Some(dob) = date_of_birth {
        // Kenya's date: between 00:00 and 03:00 the UTC date is still
        // yesterday (bug audit backend 14).
        if dob > crate::domain::kenya_time::kenya_today(Utc::now()) {
            return Err(AppError::Validation(
                "date_of_birth cannot be in the future.".into(),
            ));
        }
    }
    if let Some(weight) = weight_kg {
        // The two bounds are only ever constructed once each, here — not a
        // hot path — so comparing against freshly-built `BigDecimal`s is
        // clearer than a `Signed`/`Zero`-trait workaround.
        #[allow(clippy::cmp_owned)]
        let out_of_range = *weight <= BigDecimal::from(0) || *weight > BigDecimal::from(500);
        if out_of_range {
            return Err(AppError::Validation(
                "weight_kg must be between 0 and 500.".into(),
            ));
        }
    }
    // Re-normalized (not just validated) so the stored value always matches
    // the canonical `+254XXXXXXXXX` shape every other phone column in this
    // schema uses, regardless of which tolerated input form the client sent.
    emergency_contact_phone
        .map(normalize_kenya_phone_number)
        .transpose()
}

/// The forms send the name with every change, and one from before the rule
/// stays until it is changed.
fn validate_changed_name(name: Option<&str>, current: &str) -> Result<(), AppError> {
    match name {
        Some(name) if name.trim() != current.trim() => validate_person_name(name),
        _ => Ok(()),
    }
}

pub async fn update_own_profile(
    State(state): State<AppState>,
    ctx: AuthContext,
    Json(body): Json<PatientProfileUpdate>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PatientManageProfile)?;
    let normalized_emergency_phone = validate_profile_fields(
        body.full_name.as_deref(),
        body.blood_group.as_deref(),
        body.emergency_contact_relation.as_deref(),
        body.emergency_contact_phone.as_deref(),
        body.date_of_birth,
        body.weight_kg.as_ref(),
        body.relationship.as_deref(),
    )?;
    validate_clear(&body)?;

    let address = body
        .residential_address
        .as_deref()
        .map(crate::domain::validation::validate_residential_address)
        .transpose()?;
    let county = body.county.as_deref();
    let county = county
        .map(crate::domain::validation::programme_county)
        .transpose()?;
    let id = ctx.patient_profile_id(&state).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    // `WELCOME_GREETING` fires on the genuine "account activation" event for
    // a Patient: the first time this profile actually leaves the OTP-login
    // placeholder state (the former phone-OTP login's seeded
    // `full_name: "Patient User"`, `date_of_birth: 1995-01-01`,
    // `gender: OTHER` — the exact triple `PatientProfileDto.isPlaceholder`
    // already checks client-side). Computed from the row as it stands
    // immediately before this update, compared against what it will become
    // after applying `patient_repo::update`'s own `COALESCE(new, existing)`
    // semantics — so this never fires for a dependent profile edit (a
    // dependent's row was never a login placeholder to begin with) or for
    // an already-completed profile being edited again.
    let before = patient_repo::find_by_id(&mut *tx, id).await?;
    if let Some(profile) = &before {
        validate_changed_name(body.full_name.as_deref(), &profile.full_name)?;
    }
    let was_placeholder = before.as_ref().is_some_and(|p| {
        p.full_name == "Patient User"
            && p.date_of_birth == NaiveDate::from_ymd_opt(1995, 1, 1).unwrap()
            && p.gender == Gender::Other
    });
    let will_still_be_placeholder = before.as_ref().is_some_and(|p| {
        body.full_name.as_deref().unwrap_or(&p.full_name) == "Patient User"
            && body.date_of_birth.unwrap_or(p.date_of_birth)
                == NaiveDate::from_ymd_opt(1995, 1, 1).unwrap()
            && body.gender.unwrap_or(p.gender) == Gender::Other
    });

    let rows = patient_repo::update(
        &mut *tx,
        id,
        body.full_name,
        body.date_of_birth,
        body.gender,
        body.blood_group,
        body.weight_kg,
        normalized_emergency_phone,
        body.emergency_contact_relation,
        body.relationship,
        &body.clear,
        Utc::now(),
    )
    .await?;
    if rows != 1 {
        return Err(AppError::NotFound("Patient profile not found.".into()));
    }
    if address.is_some() || county.is_some() {
        patient_repo::update_home(&mut *tx, id, address.as_deref(), county).await?;
    }
    if was_placeholder && !will_still_be_placeholder {
        crate::services::NotificationService::notify_welcome_greeting(&mut tx, id).await?;
    }
    tx.commit().await?;
    Ok(Json(ApiResponse {
        success: true,
        data: json!({"updated": true}),
    }))
}

/// `GET /patients/me/profiles` — the caller's own self profile plus every
/// dependent they guardian, backing the Flutter profile-switcher list.
pub async fn list_profiles(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PatientRead)?;
    let self_id = ctx.patient_profile_id(&state).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    let profiles = patient_repo::list_for_guardian(&mut *tx, self_id).await?;
    tx.commit().await?;
    Ok(Json(ApiResponse {
        success: true,
        data: profiles,
    }))
}

#[derive(Debug, Deserialize)]
pub struct DependentProfileCreate {
    pub full_name: String,
    pub date_of_birth: NaiveDate,
    pub gender: Gender,
    pub relationship: String,
    pub blood_group: Option<String>,
    pub weight_kg: Option<BigDecimal>,
    pub emergency_contact_phone: Option<String>,
    pub emergency_contact_relation: Option<String>,
}

/// `POST /patients/me/profiles` — create a dependent under the caller's own
/// account. No separate "is the caller themself a dependent" application
/// check is needed here: `ctx.patient_profile_id` resolves strictly via
/// `find_by_user_id`, and a dependent row always has `user_id = NULL` (see
/// `patient_profiles_self_xor_dependent`), so `self_id` below can
/// structurally never itself be a dependent — nested dependents are
/// impossible to reach through any authenticated request, not just guarded
/// against. The DB trigger `patient_profiles_single_level_dependents` and
/// RLS policy `dependent_profile_author_guard` remain as the real backstops
/// against any non-API write path.
pub async fn create_dependent_profile(
    State(state): State<AppState>,
    ctx: AuthContext,
    idempotency: Idempotency,
    Json(body): Json<DependentProfileCreate>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PatientManageProfile)?;
    let normalized_emergency_phone = validate_profile_fields(
        Some(&body.full_name),
        body.blood_group.as_deref(),
        body.emergency_contact_relation.as_deref(),
        body.emergency_contact_phone.as_deref(),
        Some(body.date_of_birth),
        body.weight_kg.as_ref(),
        Some(&body.relationship),
    )?;
    validate_person_name(&body.full_name)?;

    let self_id = ctx.patient_profile_id(&state).await?;
    let now = Utc::now();
    let dependent = PatientProfile {
        id: PatientProfileId::new(),
        user_id: None,
        full_name: body.full_name,
        date_of_birth: body.date_of_birth,
        gender: body.gender,
        blood_group: body.blood_group,
        weight_kg: body.weight_kg,
        emergency_contact_phone: normalized_emergency_phone,
        emergency_contact_relation: body.emergency_contact_relation,
        guardian_patient_id: Some(self_id),
        relationship: Some(body.relationship),
        created_at: now,
        updated_at: now,
    };
    let dependent = match idempotency.created(&state, &ctx).await? {
        Some(id) => added_dependent(&state, &ctx, id).await?,
        None => {
            rate_limit::check_dependent_creation_limit(&state.redis, &ctx.user_id.to_string())
                .await?;
            match insert_dependent(&state, &ctx, &idempotency, &dependent).await {
                Ok(()) => dependent,
                Err(error) => {
                    let id = idempotency.created_or(&state, &ctx, error).await?;
                    added_dependent(&state, &ctx, id).await?
                }
            }
        }
    };
    Ok((
        axum::http::StatusCode::CREATED,
        Json(ApiResponse {
            success: true,
            data: dependent,
        }),
    ))
}

async fn insert_dependent(
    state: &AppState,
    ctx: &AuthContext,
    idempotency: &Idempotency,
    dependent: &PatientProfile,
) -> Result<(), AppError> {
    let mut tx = state.begin_authed(ctx).await?;
    idempotency_repo::record_created(
        &mut *tx,
        idempotency.key().as_ref(),
        ctx.user_id,
        dependent.id.into(),
    )
    .await?;
    patient_repo::insert(&mut *tx, dependent).await?;
    crate::services::data_rights_service::guard_family_member(&mut tx, ctx.user_id).await?;
    tx.commit().await?;
    Ok(())
}

/// The answer to a repeated request: the profile its first attempt added.
async fn added_dependent(
    state: &AppState,
    ctx: &AuthContext,
    id: uuid::Uuid,
) -> Result<PatientProfile, AppError> {
    let mut tx = state.begin_authed(ctx).await?;
    let dependent = patient_repo::find_by_id(&mut *tx, id.into())
        .await?
        .ok_or_else(|| AppError::NotFound("Patient profile not found.".into()))?;
    tx.commit().await?;
    Ok(dependent)
}

/// `PATCH /patients/me/profiles/:id` — update one dependent's own fields.
/// `/patients/me` (unchanged) stays the dedicated self-profile endpoint;
/// this route is dependents only — attempting to use it on the caller's own
/// self-profile id is rejected rather than silently redirected, so the two
/// endpoints' purposes stay unambiguous.
pub async fn update_dependent_profile(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<PatientProfileId>,
    Json(body): Json<PatientProfileUpdate>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PatientManageProfile)?;
    let self_id = ctx.patient_profile_id(&state).await?;
    if id == self_id {
        return Err(AppError::Validation(
            "Use PATCH /patients/me to update your own profile.".into(),
        ));
    }
    let normalized_emergency_phone = validate_profile_fields(
        body.full_name.as_deref(),
        body.blood_group.as_deref(),
        body.emergency_contact_relation.as_deref(),
        body.emergency_contact_phone.as_deref(),
        body.date_of_birth,
        body.weight_kg.as_ref(),
        body.relationship.as_deref(),
    )?;
    validate_clear(&body)?;

    let mut tx = state.begin_authed(&ctx).await?;
    let dependent = patient_repo::find_by_id(&mut *tx, id)
        .await?
        .ok_or_else(|| AppError::NotFound("Patient profile not found.".into()))?;
    if dependent.guardian_patient_id != Some(self_id) {
        return Err(AppError::NotFound("Patient profile not found.".into()));
    }
    validate_changed_name(body.full_name.as_deref(), &dependent.full_name)?;
    let rows = patient_repo::update(
        &mut *tx,
        id,
        body.full_name,
        body.date_of_birth,
        body.gender,
        body.blood_group,
        body.weight_kg,
        normalized_emergency_phone,
        body.emergency_contact_relation,
        body.relationship,
        &body.clear,
        Utc::now(),
    )
    .await?;
    tx.commit().await?;
    if rows != 1 {
        return Err(AppError::NotFound("Patient profile not found.".into()));
    }
    Ok(Json(ApiResponse {
        success: true,
        data: json!({"updated": true}),
    }))
}

#[derive(Debug, Deserialize)]
pub struct AppointmentListQuery {
    /// Friendly filter for the Flutter client's Home/history screens —
    /// deliberately NOT the raw per-status string filter
    /// `doctor_handlers::list_own_appointments` takes, since a patient has
    /// no use case needing one exact status at a time. `"upcoming"` maps to
    /// every pre-completion/pre-terminal status; `"past"` to every
    /// completed/terminal one; omitted returns everything, upcoming-first.
    pub status: Option<String>,
    pub limit: Option<i64>,
    pub offset: Option<i64>,
    /// Which profile's appointments to list — the caller's own self profile
    /// when omitted, or a dependent they guardian (see
    /// `AuthContext::acting_patient_profile_id`).
    pub profile_id: Option<PatientProfileId>,
}

const UPCOMING_STATUSES: [&str; 3] = ["CONFIRMED", "WAITING", "IN_CONSULTATION"];
const PAST_STATUSES: [&str; 5] = [
    "COMPLETED",
    "CANCELLED",
    "EXPIRED",
    "PREMATURE_TERMINATION",
    "DISPUTED",
];

pub async fn list_own_appointments(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<AppointmentListQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PatientRead)?;
    let id = ctx.acting_patient_profile_id(&state, q.profile_id).await?;
    let limit = q.limit.unwrap_or(25).clamp(1, 100);
    let offset = q.offset.unwrap_or(0).max(0);
    let statuses: Option<&[&str]> = match q.status.as_deref() {
        Some("upcoming") => Some(&UPCOMING_STATUSES),
        Some("past") => Some(&PAST_STATUSES),
        Some(other) => {
            return Err(AppError::Validation(format!(
                "status must be \"upcoming\" or \"past\", got \"{other}\"."
            )))
        }
        None => None,
    };
    let status_filter: Option<Vec<&str>> = statuses.map(|s| s.to_vec());

    let mut tx = state.begin_authed(&ctx).await?;
    // Same upcoming-first / nearest-start-time-first ordering rule as
    // `doctor_handlers::list_own_appointments` (an approved product rule,
    // not just a convenient sort) — a patient's own Home/history screens
    // should show the same temporal logic a doctor's Queue does.
    //
    // Joins `doctor_public_directory` (the RLS-safe projection), NOT the
    // raw `doctor_profiles` table — confirmed directly against the RLS
    // policy (`doctor_private_read`, `migrations/20261026000001_...`),
    // which restricts `doctor_profiles` SELECT to the doctor's own row or an
    // admin role. A patient session joining `doctor_profiles` directly
    // silently loses every row (RLS, not an error) rather than failing
    // loudly — caught by this endpoint's own integration test asserting a
    // booked appointment is actually returned, not just by code review.
    //
    // `LATERAL ... LIMIT 1`: that projection is a security barrier, so a plain
    // join reads the whole directory, and every user, to name a few doctors.
    //
    // A booking whose time passed unstarted stays CONFIRMED in the database
    // but is past, not upcoming: it must never reappear as "Upcoming".
    let lapsed = crate::domain::join_window::lapsed_sql("$5");
    let rows = sqlx::query(&format!(
        "SELECT a.id, a.appointment_number, a.doctor_id, a.modality::text AS modality, \
                a.status::text AS status, a.clinical_outcome, \
                a.completed_at, a.missed_at, s.start_time, s.end_time, \
                d.full_name AS doctor_display_name, d.primary_specialty, \
                d.profile_picture_size_bytes, d.profile_picture_updated_at, \
                c.expires_at AS chat_expires_at, c.is_locked AS chat_locked, \
                c.last_message_at IS NOT NULL AS chat_has_messages, \
                cs.status::text AS consultation_session_status, cs.recovery_state AS consultation_recovery_state, \
                cs.empty_room_deadline, cs.patient_present, cs.doctor_present, \
                {lapsed} AS lapsed \
         FROM appointments a \
         JOIN doctor_schedule_slots s ON s.id = a.slot_id \
         JOIN LATERAL (SELECT * FROM doctor_public_directory x \
                        WHERE x.id = a.doctor_id LIMIT 1) d ON true \
         LEFT JOIN chat_conversations c ON c.appointment_id = a.id \
         LEFT JOIN consultation_sessions cs ON cs.appointment_id = a.id \
         WHERE a.patient_id = $1 \
           AND ($6::text IS NULL \
             OR ($6 = 'upcoming' AND a.status::text = ANY($4) AND NOT {lapsed}) \
             OR ($6 = 'past' AND (a.status::text = ANY($4) OR {lapsed}))) \
         ORDER BY \
           CASE WHEN (a.status::text IN ('CONFIRMED','WAITING','IN_CONSULTATION') AND NOT {lapsed}) THEN 0 ELSE 1 END ASC, \
           CASE WHEN (a.status::text IN ('CONFIRMED','WAITING','IN_CONSULTATION') AND NOT {lapsed}) THEN s.start_time END ASC, \
           CASE WHEN NOT (a.status::text IN ('CONFIRMED','WAITING','IN_CONSULTATION') AND NOT {lapsed}) THEN s.start_time END DESC, \
           a.id ASC \
         LIMIT $2 OFFSET $3"
    ))
    .bind(id)
    .bind(limit)
    .bind(offset)
    .bind(status_filter)
    .bind(state.config.agora_token_window_after_mins)
    .bind(q.status.as_deref())
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;

    let data: Vec<_> = rows
        .into_iter()
        .map(|r| {
            json!({
                "id": r.get::<uuid::Uuid, _>("id"),
                "appointment_number": r.get::<String, _>("appointment_number"),
                "doctor_id": r.get::<uuid::Uuid, _>("doctor_id"),
                "doctor_display_name": r.get::<String, _>("doctor_display_name"),
                "primary_specialty": r.get::<String, _>("primary_specialty"),
                "profile_picture_size_bytes": r.get::<Option<i32>, _>("profile_picture_size_bytes"),
                "profile_picture_updated_at": r.get::<Option<chrono::DateTime<chrono::Utc>>, _>("profile_picture_updated_at"),
                "modality": r.get::<String, _>("modality"),
                "status": r.get::<String, _>("status"),
                "chat_expires_at": r.get::<Option<chrono::DateTime<chrono::Utc>>, _>("chat_expires_at"),
                "chat_locked": r.get::<Option<bool>, _>("chat_locked"),
                // A finished video consultation stays in Messages while there
                // is something to read (product owner, 2026-12-28).
                "chat_has_messages": r.get::<bool, _>("chat_has_messages"),
                "clinical_outcome": r.get::<Option<String>, _>("clinical_outcome"),
                "completed_at": r.get::<Option<chrono::DateTime<chrono::Utc>>, _>("completed_at"),
                "missed_at": r.get::<Option<chrono::DateTime<chrono::Utc>>, _>("missed_at"),
                "start_time": r.get::<chrono::DateTime<chrono::Utc>, _>("start_time"),
                "end_time": r.get::<chrono::DateTime<chrono::Utc>, _>("end_time"),
                "consultation_session_status": r.get::<Option<String>, _>("consultation_session_status"),
                "consultation_recovery_state": r.get::<Option<String>, _>("consultation_recovery_state"),
                "empty_room_deadline": r.get::<Option<chrono::DateTime<chrono::Utc>>, _>("empty_room_deadline"),
                "patient_present": r.get::<Option<bool>, _>("patient_present"),
                "doctor_present": r.get::<Option<bool>, _>("doctor_present"),
                "lapsed": r.get::<bool, _>("lapsed"),
                // Server-derived join eligibility (single authoritative policy).
                "join": crate::domain::join_window::evaluate(
                    &r.get::<String, _>("status"),
                    &r.get::<String, _>("modality"),
                    r.get::<chrono::DateTime<chrono::Utc>, _>("start_time"),
                    r.get::<chrono::DateTime<chrono::Utc>, _>("end_time"),
                    chrono::Utc::now(),
                    state.config.agora_token_window_before_mins,
                    state.config.agora_token_window_after_mins,
                )
                .with_recovery_state(r.get::<Option<String>, _>("consultation_recovery_state").as_deref())
                .to_json(),
            })
        })
        .collect();
    Ok(Json(ApiResponse {
        success: true,
        data,
    }))
}

#[derive(Debug, Deserialize)]
pub struct DocumentListQuery {
    pub limit: Option<i64>,
    pub offset: Option<i64>,
    /// Which profile's documents to list — the caller's own self profile
    /// when omitted, or a dependent they guardian (see
    /// `AuthContext::acting_patient_profile_id`).
    pub profile_id: Option<PatientProfileId>,
}

/// `GET /patients/me/documents` — Health Vault (plan's gap #2, M7): merges
/// doctor-issued e-Prescriptions (`prescriptions`, excluding no-Rx decision
/// rows, which carry `rx_image_object_key IS NULL`) and patient-uploaded
/// intake documents (`prescription_intake_documents`) into one chronological
/// list. `prescription_intake_documents` already had a `list_*_for_patient`
/// repo query; `prescriptions` did not, so this queries it directly here —
/// the same precedent `list_own_appointments` above already set for a
/// patient-facing joined read, rather than adding a thin repo wrapper that
/// would only ever have this one caller. Neither table needed a migration.
///
/// `security_status != 'CLEAN'` rows are excluded — the same gate
/// `prescription_handlers::authorized_document` enforces at download time,
/// so nothing in this list can ever 409 when the patient actually opens it.
/// Each entry carries enough for the Flutter client to request a real
/// download URL via the already-existing `GET
/// /appointments/:id/documents/:document_id` (confirmed directly in
/// `authorized_document`: it already tries intake documents, then falls back
/// to prescriptions, by the same `document_id` path — this endpoint needed
/// no changes there).
pub async fn list_own_documents(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<DocumentListQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PatientRead)?;
    let id = ctx.acting_patient_profile_id(&state, q.profile_id).await?;
    let limit = q.limit.unwrap_or(50).clamp(1, 100) as usize;
    let offset = q.offset.unwrap_or(0).max(0) as usize;
    // Whatever this page shows is among this many of each kind.
    let newest = offset.saturating_add(limit) as i64;

    let mut tx = state.begin_authed(&ctx).await?;
    let prescription_rows = sqlx::query(
        "SELECT p.id, p.appointment_id, p.rx_number, p.page_number, p.mime_type, p.created_at, \
                d.full_name AS doctor_display_name, d.primary_specialty, \
                a.appointment_number, a.modality::text AS modality, s.start_time AS consultation_start, \
                COALESCE((SELECT jsonb_agg(jsonb_build_object('note', c.note, 'created_at', c.created_at) ORDER BY c.created_at) \
                            FROM prescription_corrections c WHERE c.appointment_id = p.appointment_id), '[]'::jsonb) AS corrections, \
                (SELECT string_agg(w.words, E'\\n\\n' ORDER BY w.page) \
                   FROM (SELECT btrim(q.doctor_notes) AS words, MIN(q.page_number) AS page FROM prescriptions q \
                          WHERE q.appointment_id = p.appointment_id AND q.patient_id = p.patient_id \
                            AND q.security_status = 'CLEAN' AND q.rx_image_object_key IS NOT NULL \
                            AND btrim(q.doctor_notes) <> '' GROUP BY 1) w) AS advice \
         FROM prescriptions p \
         JOIN LATERAL (SELECT * FROM doctor_public_directory x \
                        WHERE x.id = p.doctor_id LIMIT 1) d ON true \
         JOIN appointments a ON a.id = p.appointment_id \
         JOIN doctor_schedule_slots s ON s.id = a.slot_id \
         WHERE p.patient_id = $1 AND p.security_status = 'CLEAN' \
           AND p.rx_image_object_key IS NOT NULL \
         ORDER BY p.created_at DESC LIMIT $2",
    )
    .bind(id)
    .bind(newest)
    .fetch_all(&mut *tx)
    .await?;
    let intake_rows = sqlx::query(
        "SELECT i.id, i.appointment_id, i.page_number, i.mime_type, i.created_at, \
                a.appointment_number, a.modality::text AS modality, s.start_time AS consultation_start, \
                d.full_name AS doctor_display_name, d.primary_specialty \
         FROM prescription_intake_documents i \
         JOIN appointments a ON a.id = i.appointment_id \
         JOIN doctor_schedule_slots s ON s.id = a.slot_id \
         JOIN LATERAL (SELECT * FROM doctor_public_directory x \
                        WHERE x.id = a.doctor_id LIMIT 1) d ON true \
         WHERE i.patient_id = $1 AND i.security_status = 'CLEAN' \
         ORDER BY i.created_at DESC LIMIT $2",
    )
    .bind(id)
    .bind(newest)
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;

    let mut documents: Vec<(chrono::DateTime<Utc>, serde_json::Value)> = Vec::new();
    for r in prescription_rows {
        let created_at: chrono::DateTime<Utc> = r.get("created_at");
        documents.push((
            created_at,
            json!({
                "kind": "PRESCRIPTION",
                // The doctor's correction notes on this prescription.
                "corrections": r.get::<serde_json::Value, _>("corrections"),
                // What the doctor typed under "Advice for the patient", once
                // although it is stored with every page. It was never sent
                // to the patient (2027-01-01).
                "advice": r.get::<Option<String>, _>("advice"),
                "id": r.get::<uuid::Uuid, _>("id"),
                "appointment_id": r.get::<uuid::Uuid, _>("appointment_id"),
                "rx_number": r.get::<String, _>("rx_number"),
                "page_number": r.get::<i16, _>("page_number"),
                "mime_type": r.get::<Option<String>, _>("mime_type"),
                "doctor_display_name": r.get::<String, _>("doctor_display_name"),
                "primary_specialty": r.get::<String, _>("primary_specialty"),
                "appointment_number": r.get::<String, _>("appointment_number"),
                "modality": r.get::<String, _>("modality"),
                "consultation_start": r.get::<chrono::DateTime<Utc>, _>("consultation_start"),
                "created_at": created_at,
            }),
        ));
    }
    for r in intake_rows {
        let created_at: chrono::DateTime<Utc> = r.get("created_at");
        documents.push((
            created_at,
            json!({
                "kind": "INTAKE",
                "id": r.get::<uuid::Uuid, _>("id"),
                "appointment_id": r.get::<uuid::Uuid, _>("appointment_id"),
                "page_number": r.get::<i16, _>("page_number"),
                "mime_type": r.get::<String, _>("mime_type"),
                "doctor_display_name": r.get::<String, _>("doctor_display_name"),
                "primary_specialty": r.get::<String, _>("primary_specialty"),
                "appointment_number": r.get::<String, _>("appointment_number"),
                "modality": r.get::<String, _>("modality"),
                "consultation_start": r.get::<chrono::DateTime<Utc>, _>("consultation_start"),
                "created_at": created_at,
            }),
        ));
    }
    documents.sort_by_key(|d| std::cmp::Reverse(d.0));
    let data: Vec<_> = documents
        .into_iter()
        .skip(offset)
        .take(limit)
        .map(|(_, v)| v)
        .collect();

    Ok(Json(ApiResponse {
        success: true,
        data,
    }))
}

#[derive(Debug, Deserialize)]
pub struct QnaListQuery {
    pub limit: Option<i64>,
    pub offset: Option<i64>,
    /// Add only this account's own/guardian OPEN questions. Default preserves
    /// the existing public answered-feed contract and anonymous author grants.
    pub include_own_open: Option<bool>,
    /// DOCTOR (default, so an older app never shows a Peer Navigator's answer
    /// as a doctor's) or PEER.
    #[serde(default)]
    pub channel: QnaChannel,
}

/// Public answered feed, optionally including only the caller's own/guardian
/// OPEN submissions, which come first: 30 newer answers used to push them off
/// the page (edge cases 2027-01-01, EC-10). Anonymous author linkage remains inaccessible to the API
/// role; a context-bound ID-only function implements the optional owner read.
pub async fn list_answered_questions(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<QnaListQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PatientRead)?;
    let limit = q.limit.unwrap_or(30).clamp(1, 100);
    let offset = q.offset.unwrap_or(0).max(0);
    // Questions from Google Play review accounts never reach real patients
    // (services::play_review); review accounts also read the public feed.
    let review = crate::services::play_review::is_review_user(&state, ctx.user_id).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    let rows = sqlx::query(
        "SELECT q.id, q.question_text, q.category, q.status, q.created_at, a.answer_text, \
                a.created_at AS answered_at, d.full_name AS answering_doctor, \
                d.primary_specialty AS answering_doctor_specialty, (d.professional_verification_status='VERIFIED') AS answering_doctor_verified, \
                p.full_name AS answering_peer \
         FROM health_questions q \
         LEFT JOIN health_answers a ON a.question_id = q.id \
         LEFT JOIN doctor_public_directory d ON d.id = a.doctor_id \
         LEFT JOIN peer_profiles p ON p.id = a.peer_id \
         WHERE ((q.status = 'ANSWERED' AND COALESCE(a.audit_status, 'UNREVIEWED') <> 'FLAGGED') \
            OR ($3 AND q.id IN (SELECT id FROM patient_owned_open_question_ids()))) \
           AND (NOT q.review_cohort OR $4) AND q.channel = $5 \
         ORDER BY (q.status = 'OPEN') DESC, COALESCE(a.created_at,q.created_at) DESC, q.id LIMIT $1 OFFSET $2",
    )
    .bind(limit)
    .bind(offset)
    .bind(q.include_own_open.unwrap_or(false))
    .bind(review)
    .bind(q.channel.as_str())
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;
    let data: Vec<_> = rows
        .into_iter()
        .map(|r| {
            json!({
                "id": r.get::<uuid::Uuid, _>("id"),
                "question_text": r.get::<String, _>("question_text"),
                "status": r.get::<String, _>("status"),
                "category": r.get::<Option<String>, _>("category"),
                "created_at": r.get::<chrono::DateTime<Utc>, _>("created_at"),
                "answer_text": r.get::<Option<String>, _>("answer_text"),
                "answered_at": r.get::<Option<chrono::DateTime<Utc>>, _>("answered_at"),
                "answering_doctor": r.get::<Option<String>, _>("answering_doctor"),
                "answering_doctor_specialty": r.get::<Option<String>, _>("answering_doctor_specialty"),
                "answering_doctor_verified": r.get::<Option<bool>, _>("answering_doctor_verified").unwrap_or(false),
                "channel": q.channel.as_str(),
                // Empty once the Peer Navigator is no longer active.
                "answering_peer": r.get::<Option<String>, _>("answering_peer"),
            })
        })
        .collect();
    Ok(Json(ApiResponse {
        success: true,
        data,
    }))
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SubmitQuestionRequest {
    pub question_text: String,
    pub category: Option<String>,
    /// Ask on behalf of a dependent profile (see
    /// `AuthContext::acting_patient_profile_id`); the caller's own self
    /// profile when omitted.
    pub profile_id: Option<PatientProfileId>,
    /// Who should answer: DOCTOR (default) or PEER.
    #[serde(default)]
    pub channel: QnaChannel,
}

/// `POST /patients/me/qna/questions` — the write half of gap #6. Closed by
/// `20261101000002_patient_qna_submission`, which granted INSERT and added
/// the first-ever INSERT policy on `health_questions` (confirmed by direct
/// read of `20261005000001_doctor_contract_qna`: it granted `UPDATE` only).
/// Deliberately returns only the column-scoped-granted columns in `RETURNING`
/// — `author_patient_id` has no SELECT grant for `hellodoctor_api`
/// (`20261026000001_canonical_user_isolation`), and Postgres checks SELECT
/// privilege on every column named in a `RETURNING` list, so naming it here
/// would fail the insert outright, not just omit it from the response.
pub async fn submit_question(
    State(state): State<AppState>,
    ctx: AuthContext,
    idempotency: Idempotency,
    Json(body): Json<SubmitQuestionRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::SubmitHealthQuestion)?;
    let text = validate_published_text(&body.question_text, "Your question", 4000)?;
    let category = body
        .category
        .as_deref()
        .filter(|c| !c.trim().is_empty())
        .map(|c| validate_published_text(c, "The topic", 80))
        .transpose()?;
    let author_id = ctx
        .acting_patient_profile_id(&state, body.profile_id)
        .await?;
    let channel = body.channel.as_str();
    let row = match idempotency.created(&state, &ctx).await? {
        Some(id) => asked_question(&state, &ctx, id).await?,
        None => {
            rate_limit::check_question_submission_limit(&state.redis, &ctx.user_id.to_string())
                .await?;
            match insert_question(
                &state,
                &ctx,
                &idempotency,
                author_id,
                text,
                category,
                channel,
            )
            .await
            {
                Ok(row) => row,
                Err(error) => {
                    let id = idempotency.created_or(&state, &ctx, error).await?;
                    asked_question(&state, &ctx, id).await?
                }
            }
        }
    };
    Ok((
        axum::http::StatusCode::CREATED,
        Json(ApiResponse {
            success: true,
            data: json!({
                "id": row.get::<uuid::Uuid, _>("id"),
                "question_text": row.get::<String, _>("question_text"),
                "category": row.get::<Option<String>, _>("category"),
                "channel": row.get::<String, _>("channel"),
                "status": row.get::<String, _>("status"),
                "created_at": row.get::<chrono::DateTime<Utc>, _>("created_at"),
                "updated_at": row.get::<chrono::DateTime<Utc>, _>("updated_at"),
            }),
        }),
    ))
}

async fn insert_question(
    state: &AppState,
    ctx: &AuthContext,
    idempotency: &Idempotency,
    author_id: PatientProfileId,
    text: String,
    category: Option<String>,
    channel: &str,
) -> Result<sqlx::postgres::PgRow, AppError> {
    let id = uuid::Uuid::new_v4();
    let mut tx = state.begin_authed(ctx).await?;
    idempotency_repo::record_created(&mut *tx, idempotency.key().as_ref(), ctx.user_id, id).await?;
    let row = sqlx::query(
        "INSERT INTO health_questions (id, author_patient_id, question_text, category, channel, status, created_at, updated_at) \
         VALUES ($1, $2, $3, $4, $6, 'OPEN', $5, $5) \
         RETURNING id, question_text, category, channel, status, created_at, updated_at",
    )
    .bind(id)
    .bind(author_id)
    .bind(text)
    .bind(category)
    .bind(Utc::now())
    .bind(channel)
    .fetch_one(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(row)
}

/// The answer to a repeated request: the question its first attempt asked.
async fn asked_question(
    state: &AppState,
    ctx: &AuthContext,
    id: uuid::Uuid,
) -> Result<sqlx::postgres::PgRow, AppError> {
    let mut tx = state.begin_authed(ctx).await?;
    let row = sqlx::query(
        "SELECT id, question_text, category, channel, status, created_at, updated_at \
         FROM health_questions WHERE id = $1",
    )
    .bind(id)
    .fetch_optional(&mut *tx)
    .await?
    .ok_or_else(|| AppError::NotFound("Question not found.".into()))?;
    tx.commit().await?;
    Ok(row)
}
