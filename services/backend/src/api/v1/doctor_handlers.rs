// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::abac::{self, Action};
use crate::auth_context::AuthContext;
use crate::domain::ids::DoctorProfileId;
use crate::domain::models::DoctorProfile;
use crate::domain::validation::validate_text_field;
use crate::error::AppError;
use crate::rate_limit;
use crate::repository::{doctor_repo, prescription_repo, AppState};
use crate::services::audit_service::{AuditLogEntry, AuditService};
use crate::services::name_change::{self, Person};
use crate::services::qna::{self, QnaChannel};
use crate::services::shared_lists;
use crate::services::slot_hold::{self, Hold};
use axum::{
    extract::{Path, Query, State},
    response::IntoResponse,
    Json,
};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::json;
use sqlx::Row;
use uuid::Uuid;

#[derive(Debug, Deserialize)]
pub struct DoctorQuery {
    pub modality: Option<String>,
    pub specialty: Option<String>,
    pub search: Option<String>,
}

#[derive(Debug, Serialize)]
pub struct ApiResponse<T> {
    pub success: bool,
    pub data: T,
}

pub async fn list_doctors(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(query): Query<DoctorQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::AnyAuthenticated)?;
    if let Some(ref modality) = query.modality {
        if modality != "VIDEO" && modality != "CHAT" {
            return Err(AppError::Validation(
                "modality must be VIDEO or CHAT.".into(),
            ));
        }
    }
    let too_long = |text: &Option<String>| text.as_ref().is_some_and(|t| t.chars().count() > 80);
    if too_long(&query.search) || too_long(&query.specialty) {
        return Err(AppError::Validation(
            "Search is limited to 80 characters.".into(),
        ));
    }
    // Consultations are free: every verified doctor offers both VIDEO and
    // CHAT, so `modality` is validated but never filters the directory.
    // Google Play review accounts and real users only see their own group.
    let review = crate::services::play_review::is_review_user(&state, ctx.user_id).await?;
    let doctors = shared_lists::doctors_to_book(&state, review).await?;
    let specialty = query.specialty.map(|s| s.to_lowercase());
    let search = query.search.unwrap_or_default().to_lowercase();
    let has = |text: &str| text.to_lowercase().contains(&search);
    let list = doctors.iter().filter(|d| {
        let other = |s: &String| d.primary_specialty.to_lowercase() != *s;
        !specialty.as_ref().is_some_and(other) && (has(&d.full_name) || has(&d.current_hospital))
    });
    let list: Vec<&doctor_repo::PublicDoctorProfile> = list.collect();

    Ok(Json(ApiResponse {
        success: true,
        data: list,
    }))
}

pub async fn get_doctor(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::AnyAuthenticated)?;
    let id = DoctorProfileId::from(id);
    let doc = doctor_repo::find_public(&state.db, id)
        .await?
        .ok_or_else(|| AppError::NotFound("Doctor profile not found.".into()))?;
    if doc.review_account
        != crate::services::play_review::is_review_user(&state, ctx.user_id).await?
    {
        return Err(AppError::NotFound("Doctor profile not found.".into()));
    }

    Ok(Json(ApiResponse {
        success: true,
        data: doc,
    }))
}

pub async fn get_doctor_slots(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::AnyAuthenticated)?;
    let review = crate::services::play_review::is_review_user(&state, ctx.user_id).await?;
    let mut slots =
        doctor_repo::list_slots_for_doctor(&state.db, DoctorProfileId::from(id), review).await?;
    let ids: Vec<Uuid> = slots.iter().map(|slot| slot.id).collect();
    let held = slot_hold::held_by_others(&state.redis, ctx.user_id, &ids).await;
    slots.retain(|slot| !held.contains(&slot.id));
    Ok(Json(ApiResponse {
        success: true,
        data: slots,
    }))
}

/// `POST /doctors/:id/slots/:slot_id/hold` — keeps this time for the patient
/// for two minutes while they confirm (`services::slot_hold`). `status` is
/// `HELD`, `BUSY` (another patient is confirming it) or `TAKEN` (no longer
/// open); `seconds_left` is how long the hold still lasts. Booking works
/// without a hold too, as in older app versions.
pub async fn hold_slot(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path((id, slot_id)): Path<(Uuid, Uuid)>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::BookAppointment)?;
    rate_limit::check_slot_hold_limit(&state.redis, &ctx.user_id.to_string()).await?;
    let review = crate::services::play_review::is_review_user(&state, ctx.user_id).await?;
    let open = doctor_repo::list_slots_for_doctor(&state.db, DoctorProfileId::from(id), review)
        .await?
        .iter()
        .any(|slot| slot.id == slot_id);
    let data = if !open {
        json!({ "status": "TAKEN", "seconds_left": 0 })
    } else {
        match slot_hold::take(&state.redis, ctx.user_id, slot_id).await? {
            Hold::Yours(left) => json!({ "status": "HELD", "seconds_left": left }),
            Hold::Theirs(left) => json!({ "status": "BUSY", "seconds_left": left }),
        }
    };
    Ok(Json(ApiResponse {
        success: true,
        data,
    }))
}

/// `DELETE /doctors/:id/slots/:slot_id/hold` — the patient left without
/// booking: the time is open to everyone again at once.
pub async fn release_slot(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path((_, slot_id)): Path<(Uuid, Uuid)>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::BookAppointment)?;
    slot_hold::release(&state.redis, ctx.user_id, slot_id).await;
    Ok(Json(ApiResponse {
        success: true,
        data: json!({ "released": true }),
    }))
}

#[derive(Debug, Deserialize)]
pub struct PageQuery {
    pub day: Option<chrono::NaiveDate>,
    pub view: Option<String>,
    pub limit: Option<i64>,
    pub offset: Option<i64>,
    pub status: Option<String>,
}

fn page(q: &PageQuery) -> (i64, i64) {
    (
        q.limit.unwrap_or(25).clamp(1, 100),
        q.offset.unwrap_or(0).max(0),
    )
}

pub async fn get_own_profile(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::DoctorRead)?;
    let id = ctx.doctor_profile_id(&state).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    let profile = doctor_repo::find_by_id(&mut *tx, id)
        .await?
        .ok_or_else(|| AppError::NotFound("Doctor profile not found.".into()))?;
    let pending_name = name_change::waiting(&mut tx, &ctx).await?;
    tx.commit().await?;
    Ok(Json(ApiResponse {
        success: true,
        data: OwnProfile {
            profile,
            pending_name,
        },
    }))
}

#[derive(Serialize)]
struct OwnProfile {
    #[serde(flatten)]
    profile: DoctorProfile,
    /// The new name that waits for an Admin; `full_name` is what Patients see.
    pending_name: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct DutyRequest {
    pub is_on_duty: bool,
}

#[derive(Debug, Serialize)]
pub struct DutyStatus {
    pub is_on_duty: bool,
}

pub async fn get_own_duty(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::DoctorRead)?;
    let id = ctx.doctor_profile_id(&state).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    let doc = doctor_repo::find_by_id(&mut *tx, id)
        .await?
        .ok_or_else(|| AppError::NotFound("Doctor profile not found.".into()))?;
    tx.commit().await?;
    Ok(Json(ApiResponse {
        success: true,
        data: DutyStatus {
            is_on_duty: doc.is_on_duty,
        },
    }))
}

pub async fn update_own_duty(
    State(state): State<AppState>,
    ctx: AuthContext,
    Json(body): Json<DutyRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::DoctorManageOwnSchedule)?;
    let id = if body.is_on_duty {
        ctx.verified_doctor_profile_id(&state).await?
    } else {
        ctx.doctor_profile_id(&state).await?
    };
    let mut tx = state.begin_authed(&ctx).await?;
    let result = sqlx::query("UPDATE doctor_profiles SET is_on_duty = $2, updated_at = $3 WHERE id = $1 AND deleted_at IS NULL")
        .bind(id).bind(body.is_on_duty).bind(Utc::now()).execute(&mut *tx).await?;
    tx.commit().await?;
    if result.rows_affected() != 1 {
        return Err(AppError::NotFound("Doctor profile not found.".into()));
    }
    Ok(Json(ApiResponse {
        success: true,
        data: DutyStatus {
            is_on_duty: body.is_on_duty,
        },
    }))
}

pub async fn list_own_slots(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<PageQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::DoctorRead)?;
    let id = ctx.doctor_profile_id(&state).await?;
    let (limit, offset) = page(&q);
    let mut tx = state.begin_authed(&ctx).await?;
    let rows = sqlx::query("SELECT (s.status='AVAILABLE' AND s.start_time > clock_timestamp()) AS bookable, s.id, s.doctor_id, s.start_time, s.end_time, s.status::text AS status, s.created_at, a.id AS appointment_id, a.patient_id, COALESCE(p.full_name,doctor_encounter_patient_name(a.id)) AS patient_display_name FROM doctor_schedule_slots s LEFT JOIN appointments a ON a.slot_id = s.id AND a.status <> 'CANCELLED' LEFT JOIN patient_profiles p ON p.id = a.patient_id WHERE s.doctor_id = $1 AND ($4::DATE IS NULL OR (s.start_time >= ($4::DATE::TIMESTAMP AT TIME ZONE 'Africa/Nairobi') AND s.start_time < (($4::DATE+1)::TIMESTAMP AT TIME ZONE 'Africa/Nairobi'))) ORDER BY s.start_time,s.id LIMIT $2 OFFSET $3")
        .bind(id).bind(limit).bind(offset).bind(q.day).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    let data: Vec<_> = rows.into_iter().map(|r| json!({"bookable":r.get::<bool,_>("bookable"), "id": r.get::<Uuid,_>("id"), "doctor_id": r.get::<Uuid,_>("doctor_id"), "start_time": r.get::<DateTime<Utc>,_>("start_time"), "end_time": r.get::<DateTime<Utc>,_>("end_time"), "status": r.get::<String,_>("status"), "created_at": r.get::<DateTime<Utc>,_>("created_at"), "appointment_id": r.get::<Option<Uuid>,_>("appointment_id"), "patient_id": r.get::<Option<Uuid>,_>("patient_id"), "patient_display_name": r.get::<Option<String>,_>("patient_display_name")})).collect();
    Ok(Json(ApiResponse {
        success: true,
        data,
    }))
}

#[derive(Debug, Deserialize)]
pub struct CreateSlotRequest {
    pub start_time: DateTime<Utc>,
    pub end_time: DateTime<Utc>,
}

pub async fn create_own_slot(
    State(state): State<AppState>,
    ctx: AuthContext,
    Json(body): Json<CreateSlotRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::DoctorManageOwnSchedule)?;
    if body.end_time <= body.start_time {
        return Err(AppError::Validation(
            "end_time must be after start_time.".into(),
        ));
    }
    if body.start_time <= Utc::now() {
        return Err(AppError::Validation("Choose a future start time.".into()));
    }
    let id = ctx.verified_doctor_profile_id(&state).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    sqlx::query("SELECT id FROM doctor_profiles WHERE id=$1 FOR UPDATE")
        .bind(id)
        .fetch_one(&mut *tx)
        .await?;
    let overlap = sqlx::query_scalar::<_, bool>("SELECT EXISTS(SELECT 1 FROM doctor_schedule_slots WHERE doctor_id=$1 AND status <> 'CANCELLED' AND start_time < $3 AND end_time > $2)")
        .bind(id).bind(body.start_time).bind(body.end_time).fetch_one(&mut *tx).await?;
    if overlap {
        return Err(AppError::Conflict(
            "Schedule slot overlaps an existing slot.".into(),
        ));
    }
    let slot_id = Uuid::new_v4();
    sqlx::query("INSERT INTO doctor_schedule_slots (id, doctor_id, start_time, end_time, status, created_at) VALUES ($1,$2,$3,$4,'AVAILABLE',$5)")
        .bind(slot_id).bind(id).bind(body.start_time).bind(body.end_time).bind(Utc::now()).execute(&mut *tx).await?;
    AuditService::log_in_tx(
        &mut *tx,
        AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            "SLOT_CREATED",
            "SCHEDULE_SLOT",
            Some(slot_id),
            "SUCCESS",
        )
        .with_after(json!({"doctor_id": id, "start_time": body.start_time,
            "end_time": body.end_time, "status": "AVAILABLE", "source": "doctor_schedule"})),
    )
    .await?;
    tx.commit().await?;
    Ok((
        axum::http::StatusCode::CREATED,
        Json(ApiResponse {
            success: true,
            data: json!({"id": slot_id, "doctor_id": id, "start_time": body.start_time, "end_time": body.end_time, "status": "AVAILABLE"}),
        }),
    ))
}

pub async fn cancel_own_slot(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(slot_id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::DoctorManageOwnSchedule)?;
    let id = ctx.doctor_profile_id(&state).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    let result = sqlx::query("UPDATE doctor_schedule_slots SET status='CANCELLED' WHERE id=$1 AND doctor_id=$2 AND status IN ('AVAILABLE','BLOCKED')")
        .bind(slot_id).bind(id).execute(&mut *tx).await?;
    tx.commit().await?;
    if result.rows_affected() != 1 {
        return Err(AppError::Conflict(
            "Only an own, unbooked available or blocked slot can be cancelled.".into(),
        ));
    }
    Ok(Json(ApiResponse {
        success: true,
        data: json!({"slot_id": slot_id, "status": "CANCELLED"}),
    }))
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum OwnSlotAvailability {
    Available,
    Blocked,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct UpdateOwnSlotRequest {
    pub status: OwnSlotAvailability,
}

pub async fn update_own_slot(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(slot_id): Path<Uuid>,
    Json(body): Json<UpdateOwnSlotRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::DoctorManageOwnSchedule)?;
    let id = ctx.verified_doctor_profile_id(&state).await?;
    let blocked = matches!(body.status, OwnSlotAvailability::Blocked);
    let mut tx = state.begin_authed(&ctx).await?;
    let changed = doctor_repo::set_own_slot_blocked(&mut *tx, slot_id, id, blocked).await?;
    if !changed {
        return Err(AppError::Conflict(
            "This slot cannot change availability. Refresh your schedule.".into(),
        ));
    }
    tx.commit().await?;
    Ok(Json(ApiResponse {
        success: true,
        data: json!({"slot_id": slot_id, "status": if blocked {"BLOCKED"} else {"AVAILABLE"}}),
    }))
}

pub async fn list_own_appointments(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<PageQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::DoctorRead)?;
    let id = ctx.verified_doctor_profile_id(&state).await?;
    let (limit, offset) = page(&q);
    let mut tx = state.begin_authed(&ctx).await?;
    // PostgreSQL evaluates current work independently of device clocks. The
    // complete list remains available for history; view=upcoming selects only
    // actionable work. Active clinical chats retain their real server window.
    if q.view
        .as_deref()
        .is_some_and(|v| !matches!(v, "all" | "upcoming" | "history" | "schedule"))
    {
        return Err(AppError::Validation("Unknown consultation view.".into()));
    }
    // Milestone 8 Phase 3 performance remediation (2026-11-02): this used to
    // compute doctor_history_context_allowed(a.id,...) -- a non-trivial
    // per-row function call (its own joins across appointments,
    // doctor_profiles, users, doctor_schedule_slots, consultation_sessions)
    // -- and LEFT JOIN patient_profiles (itself RLS-protected via
    // fn_doctor_treats_patient, a richer verification/active-account/
    // consultation-state check that is NOT simplified here) for every row
    // matching a.doctor_id, BEFORE the final WHERE/ORDER/LIMIT narrowed that
    // down to at most `limit` rows. For a doctor with ~1,600 appointments
    // (realistic after months of real use; exactly what the seeded
    // six-service benchmark dataset represents), that meant ~1,600 calls to
    // both of those expensive checks to ultimately return 20 rows. Measured
    // live via EXPLAIN (ANALYZE, BUFFERS) against the real hellodoctor_api
    // role and real RLS context: 3,196ms before this change. Restructured so
    // `encounters` computes only what's needed to FILTER/SORT/PAGINATE
    // (never patient_display_name or history_access_active, neither of which
    // affects which rows are selected or their order), then the outer query
    // joins patient_profiles and calls doctor_history_context_allowed only
    // for the at-most-`limit` rows that survive pagination -- same two
    // checks, same semantics, just evaluated for ~20 rows instead of ~1,600.
    // Combined with this migration's companion RLS policy performance fix
    // (20261204000001_doctor_rls_identity_lookup_performance, which
    // addresses a separate, unrelated per-row cost in the
    // appointments/chat_conversations/consultation_sessions RLS policies
    // themselves), measured at 838ms in an isolated clone database -- a 3.8x
    // reduction -- with row-set equality confirmed identical to the original
    // query for every tested doctor, patient, ADMIN, and unauthenticated
    // scenario. See docs/archive/MILESTONE_8_SIX_SERVICE_PERFORMANCE_REMEDIATION.md
    // Phase 3 for the full evidence; neither fn_doctor_treats_patient nor
    // doctor_history_context_allowed's own internal logic was touched.
    // "Now" is a bound parameter (as_of) so the Nairobi-day logic can be exercised at any
    // instant in tests; production always passes the real request time.
    let rows = doctor_repo::list_appointments_as_of(
        &mut *tx,
        id,
        ctx.user_id,
        q.status,
        q.view.unwrap_or_else(|| "upcoming".into()),
        limit,
        offset,
        Utc::now(),
        state.config.agora_token_window_after_mins,
    )
    .await?;
    tx.commit().await?;
    let now = Utc::now();
    let data: Vec<_> = rows.into_iter().map(|r| json!({"rx": crate::services::prescription_service::rx_json_for_queue_row(&r, state.config.agora_token_window_before_mins, now), "server_now": now, "join": crate::domain::join_window::evaluate(&r.get::<String,_>("status"), &r.get::<String,_>("modality"), r.get::<DateTime<Utc>,_>("start_time"), r.get::<DateTime<Utc>,_>("end_time"), Utc::now(), state.config.agora_token_window_before_mins, state.config.agora_token_window_after_mins).with_recovery_state(r.get::<Option<String>,_>("consultation_recovery_state").as_deref()).to_json(), "queue_actionable":r.get::<bool,_>("queue_actionable"), "id": r.get::<Uuid,_>("id"), "appointment_number": r.get::<String,_>("appointment_number"), "patient_id": r.get::<Uuid,_>("patient_id"), "patient_display_name": r.get::<String,_>("patient_display_name"), "patient_age": r.get::<Option<i32>,_>("patient_age"), "patient_sex": r.get::<Option<String>,_>("patient_sex"), "conversation_id":r.get::<Option<Uuid>,_>("conversation_id"), "chat_locked":r.get::<Option<bool>,_>("chat_locked"), "chat_expires_at":r.get::<Option<DateTime<Utc>>,_>("chat_expires_at"), "modality": r.get::<String,_>("modality"), "status": r.get::<String,_>("status"), "doctor_lifecycle": r.get::<String,_>("doctor_lifecycle"), "history_access_from": r.get::<DateTime<Utc>,_>("history_access_from"), "history_access_until": r.get::<Option<DateTime<Utc>>,_>("history_access_until"), "history_access_active": r.get::<bool,_>("history_access_active"), "clinical_outcome": r.get::<Option<String>,_>("clinical_outcome"), "completed_at": r.get::<Option<DateTime<Utc>>,_>("completed_at"), "missed_at": r.get::<Option<DateTime<Utc>>,_>("missed_at"), "start_time": r.get::<DateTime<Utc>,_>("start_time"), "end_time": r.get::<DateTime<Utc>,_>("end_time"), "consultation_session_status": r.get::<Option<String>,_>("consultation_session_status"), "consultation_recovery_state": r.get::<Option<String>,_>("consultation_recovery_state"), "empty_room_deadline": r.get::<Option<DateTime<Utc>>,_>("empty_room_deadline"), "patient_present": r.get::<Option<bool>,_>("patient_present"), "doctor_present": r.get::<Option<bool>,_>("doctor_present")})).collect();
    Ok(Json(ApiResponse {
        success: true,
        data,
    }))
}

pub async fn list_own_chats(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<PageQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::DoctorRead)?;
    let id = ctx.verified_doctor_profile_id(&state).await?;
    let (limit, offset) = page(&q);
    let mut tx = state.begin_authed(&ctx).await?;
    // Milestone 8 Phase 3 performance remediation (2026-11-02): patient_display_name
    // (via patient_profiles, itself RLS-protected by fn_doctor_treats_patient
    // -- a richer verification/active-account/consultation-state check, NOT
    // simplified here) used to be joined and grouped BEFORE the LIMIT, so it
    // was evaluated once per conversation (up to ~1,300 for a doctor with a
    // realistic history) instead of once per returned row. It plays no part
    // in which conversations are selected or their order (sorted purely by
    // last-message/created-at), so it's deferred to an outer join over only
    // the already-paginated rows.
    //
    // Milestone 8 Phase 5 (2026-11-02): the MAX(m.sent_at) aggregate over
    // chat_messages flagged above as "cannot be deferred past LIMIT" turned
    // out to be the dominant remaining cost -- chat_messages has FORCE RLS,
    // so scanning it for the aggregate re-evaluated chat_messages_access's
    // correlated EXISTS back into chat_conversations once per raw message row
    // (3,591 executions for one doctor's 2,026 conversations in the seeded
    // benchmark), measured at ~930ms of the endpoint's ~1,672ms
    // (post-index-fix) execution time -- not fn_doctor_treats_patient or
    // doctor_history_context_allowed, which this same investigation confirmed
    // are NOT the bottleneck here. Fixed by denormalizing the latest message
    // timestamp onto chat_conversations.last_message_at (maintained by a
    // trigger on chat_messages INSERT -- see migration
    // 20261204000003_chat_conversation_last_message_denorm), so this query
    // never touches chat_messages at all. The appointments join (needed only
    // for display fields, not for sorting or pagination) is deferred to the
    // same already-paginated rows for the same reason patient_profiles
    // already was. Combined with 20261204000002's missing
    // chat_conversations(doctor_id) index: measured 1,849ms -> 369ms (5.0x)
    // in an isolated clone database; row-set equality and cross-doctor
    // isolation confirmed identical to the original query. See
    // docs/archive/MILESTONE_8_PHASE5_EFFICIENCY_INVESTIGATION.md for full evidence.
    let rows = sqlx::query("
      WITH base AS (
        SELECT c.id, c.appointment_id, c.patient_id, c.doctor_id, c.expires_at, c.is_locked, c.created_at,
               c.last_message_at
        FROM chat_conversations c
        WHERE c.doctor_id=$1
        ORDER BY COALESCE(c.last_message_at, c.created_at) DESC
        LIMIT $2 OFFSET $3
      )
      SELECT base.*, a.modality::text AS modality, a.status::text AS appointment_status,
             COALESCE(p.full_name, doctor_encounter_patient_name(base.appointment_id), 'Patient') AS patient_display_name
      FROM base JOIN appointments a ON a.id = base.appointment_id
      LEFT JOIN patient_profiles p ON p.id = base.patient_id
    ")
        .bind(id).bind(limit).bind(offset).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    let data: Vec<_> = rows.into_iter().map(|r| json!({"id": r.get::<Uuid,_>("id"), "appointment_id": r.get::<Uuid,_>("appointment_id"), "patient_id": r.get::<Uuid,_>("patient_id"), "patient_display_name": r.get::<String,_>("patient_display_name"), "expires_at": r.get::<DateTime<Utc>,_>("expires_at"), "is_locked": r.get::<bool,_>("is_locked"), "created_at": r.get::<DateTime<Utc>,_>("created_at"), "last_message_at": r.get::<Option<DateTime<Utc>>,_>("last_message_at"), "modality":r.get::<String,_>("modality"), "appointment_status":r.get::<String,_>("appointment_status")})).collect();
    Ok(Json(ApiResponse {
        success: true,
        data,
    }))
}

pub async fn list_patient_history(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(current_appointment_id): Path<Uuid>,
    Query(q): Query<PageQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::DoctorRead)?;
    let (limit, offset) = page(&q);
    let mut tx = state.begin_authed(&ctx).await?;
    let allowed = sqlx::query_scalar::<_, bool>("SELECT doctor_own_encounter_allowed($1,$2)")
        .bind(current_appointment_id)
        .bind(ctx.user_id)
        .fetch_one(&mut *tx)
        .await?;
    if !allowed {
        return Err(AppError::NotFound(
            "Authorized current appointment not found.".into(),
        ));
    }
    // A missed visit never ended, so the function itself does not close it.
    let rows = sqlx::query_scalar::<_, serde_json::Value>(
        "SELECT CASE WHEN doctor_missed_files_open((h->>'historical_appointment_id')::uuid) \
                     THEN h ELSE h || '{\"files_access_ended\":true}'::jsonb END \
           FROM doctor_patient_history($1,$2,$3,$4) h",
    )
    .bind(current_appointment_id)
    .bind(ctx.user_id)
    .bind(limit)
    .bind(offset)
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;
    AuditService::log(
        &state,
        &ctx,
        AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            "PATIENT_HISTORY_VIEWED",
            "PATIENT_HISTORY",
            Some(current_appointment_id),
            "SUCCESS",
        ),
    )
    .await?;
    Ok(Json(ApiResponse {
        success: true,
        data: rows,
    }))
}

pub async fn get_patient_history_detail(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path((current_appointment_id, historical_consultation_id)): Path<(Uuid, Uuid)>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::DoctorRead)?;
    let mut tx = state.begin_authed(&ctx).await?;
    let row = sqlx::query_scalar::<_, Option<serde_json::Value>>(
        "SELECT CASE WHEN doctor_missed_files_open((h->>'historical_appointment_id')::uuid) \
                     THEN h ELSE h || '{\"files_access_ended\":true}'::jsonb END \
           FROM doctor_patient_history_detail($1,$2,$3) h",
    )
    .bind(current_appointment_id)
    .bind(ctx.user_id)
    .bind(historical_consultation_id)
    .fetch_one(&mut *tx)
    .await?;
    tx.commit().await?;
    let data = row.ok_or_else(|| {
        AppError::NotFound("Historical consultation not found or not authorized.".into())
    })?;
    AuditService::log(
        &state,
        &ctx,
        AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            "PATIENT_HISTORY_EPISODE_VIEWED",
            "PATIENT_HISTORY",
            Some(historical_consultation_id),
            "SUCCESS",
        ),
    )
    .await?;
    Ok(Json(ApiResponse {
        success: true,
        data,
    }))
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AnswerRequest {
    pub answer_text: String,
}

pub async fn list_open_questions(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<PageQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::DoctorQna)?;
    ctx.verified_doctor_profile_id(&state).await?;
    let (limit, offset) = page(&q);
    let data =
        qna::list_for_answering(&state, &ctx, QnaChannel::Doctor, q.status, limit, offset).await?;
    Ok(Json(ApiResponse {
        success: true,
        data,
    }))
}

pub async fn answer_question(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(question_id): Path<Uuid>,
    Json(body): Json<AnswerRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::DoctorQna)?;
    let doctor_id = ctx.verified_doctor_profile_id(&state).await?.into_inner();
    let data = qna::answer(
        &state,
        &ctx,
        QnaChannel::Doctor,
        doctor_id,
        question_id,
        &body.answer_text,
    )
    .await?;
    Ok((
        axum::http::StatusCode::CREATED,
        Json(ApiResponse {
            success: true,
            data,
        }),
    ))
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct DoctorProfileUpdate {
    pub full_name: Option<String>,
}

pub async fn update_own_profile(
    State(state): State<AppState>,
    ctx: AuthContext,
    Json(body): Json<DoctorProfileUpdate>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::DoctorManageProfile)?;
    let name = match &body.full_name {
        Some(name) => Some(validate_text_field(name, "full_name", 120)?),
        None => None,
    };
    if name.as_deref() == Some("") {
        return Err(AppError::Validation(
            "full_name must contain 1-120 characters.".into(),
        ));
    }
    ctx.doctor_profile_id(&state).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    // A checked Doctor's new name waits for an Admin.
    let pending = match &name {
        Some(name) => name_change::save(&mut tx, &ctx, Person::Doctor, name).await?,
        None => name_change::waiting(&mut tx, &ctx).await?,
    };
    tx.commit().await?;
    Ok(Json(ApiResponse {
        success: true,
        data: json!({"updated": pending.is_none(), "pending_name": pending}),
    }))
}

pub async fn consultation_summary(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(appointment_id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::DoctorRead)?;
    let doctor_id = ctx.verified_doctor_profile_id(&state).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    let allowed: bool = sqlx::query_scalar("SELECT doctor_own_encounter_allowed($1,$2)")
        .bind(appointment_id)
        .bind(ctx.user_id)
        .fetch_one(&mut *tx)
        .await?;
    if !allowed {
        return Err(AppError::Forbidden(
            "This encounter is not available to this account.".into(),
        ));
    }
    // Files stay listed only inside the doctor's 20-day window (migrations
    // 20261221000002 and 20261228000008); after it the client says access ended
    // instead of implying the consultation never had files.
    let files_access_ended =
        !prescription_repo::doctor_files_open(&mut *tx, appointment_id, ctx.user_id).await?;
    crate::api::middleware::request_context::bind_consultation(appointment_id, None);
    let row = sqlx::query("SELECT a.id, a.patient_id, a.status::text AS status, a.clinical_outcome, a.completed_at, i.chief_complaint, i.clinical_notes, cs.id AS consultation_id, cs.started_at, cs.ended_at FROM appointments a LEFT JOIN appointment_clinical_intake i ON i.appointment_id=a.id LEFT JOIN consultation_sessions cs ON cs.appointment_id=a.id WHERE a.id=$1 AND a.doctor_id=$2")
        .bind(appointment_id).bind(doctor_id).fetch_optional(&mut *tx).await?;
    let documents:Vec<serde_json::Value>=sqlx::query_scalar("SELECT jsonb_build_object('id',id,'mime_type',mime_type,'security_status',security_status,'created_at',created_at) FROM prescription_intake_documents WHERE appointment_id=$1 ORDER BY created_at,id").bind(appointment_id).fetch_all(&mut *tx).await?;
    let prescriptions:Vec<serde_json::Value>=sqlx::query_scalar("SELECT jsonb_build_object('id',id,'mime_type',mime_type,'security_status',security_status,'is_no_rx_required',is_no_rx_required,'page_number',page_number,'created_at',created_at) FROM prescriptions WHERE appointment_id=$1 ORDER BY page_number").bind(appointment_id).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    let r = row.ok_or_else(|| AppError::NotFound("Consultation not found.".into()))?;
    let data = json!({
        "appointment_id": r.get::<Uuid, _>("id"),
        "documents":documents,"prescriptions":prescriptions,
        "files_access_ended": files_access_ended,
        "patient_id": r.get::<Uuid, _>("patient_id"),
        "status": r.get::<String, _>("status"),
        "clinical_outcome": r.get::<Option<String>, _>("clinical_outcome"),
        "completed_at": r.get::<Option<DateTime<Utc>>, _>("completed_at"),
        "chief_complaint": r.get::<Option<String>, _>("chief_complaint"),
        "clinical_notes": r.get::<Option<String>, _>("clinical_notes"),
        "consultation_id": r.get::<Option<Uuid>, _>("consultation_id"),
        "started_at": r.get::<Option<DateTime<Utc>>, _>("started_at"),
        "ended_at": r.get::<Option<DateTime<Utc>>, _>("ended_at")
    });
    Ok(Json(ApiResponse {
        success: true,
        data,
    }))
}
