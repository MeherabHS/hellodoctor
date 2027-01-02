// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::abac::{self, Action};
use crate::api::middleware::idempotency::Idempotency;
use crate::auth_context::AuthContext;
use crate::domain::ids::{DoctorProfileId, PatientProfileId};
use crate::domain::models::*;
use crate::error::AppError;
use crate::rate_limit;
use crate::repository::{appointment_repo, chat_repo, consultation_repo, AppState};
use crate::services::appointment_service::AppointmentBookingResult;
use crate::services::slot_hold;
use crate::services::AppointmentService;
use axum::{
    extract::{Path, State},
    response::{IntoResponse, Response},
    Json,
};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

#[derive(Debug, Deserialize)]
pub struct BookAppointmentRequest {
    pub doctor_id: DoctorProfileId,
    pub slot_id: Uuid,
    pub modality: Modality,
    pub chief_complaint: Option<String>,
    /// Which of the caller's profiles (self or a guardianed dependent) this
    /// consultation is for — the caller's own self profile when omitted. See
    /// `AuthContext::acting_patient_profile_id`.
    pub profile_id: Option<PatientProfileId>,
}

#[derive(Debug, Serialize)]
pub struct ApiResponse<T> {
    pub success: bool,
    pub data: T,
}

/// Tries at one booking when PostgreSQL breaks a deadlock by undoing it.
const BOOKING_ATTEMPTS: u32 = 3;

pub async fn book_appointment(
    State(state): State<AppState>,
    ctx: AuthContext,
    idempotency: Idempotency,
    Json(payload): Json<BookAppointmentRequest>,
) -> Result<Response, AppError> {
    abac::authorize(&ctx, Action::BookAppointment)?;

    let chief_complaint = payload
        .chief_complaint
        .map(|c| crate::domain::validation::validate_text_field(&c, "Chief complaint", 1000))
        .transpose()?;

    let patient_id = ctx
        .acting_patient_profile_id(&state, payload.profile_id)
        .await?;

    if let Some(response) = idempotency.replay(&state, &ctx, None).await? {
        return Ok(response);
    }
    // After the repeat: sending the same one again uses up no further try.
    rate_limit::check_booking_limit(&state.redis, &ctx.user_id.to_string()).await?;
    let slot_id = payload.slot_id;
    if !slot_hold::held_by_others(&state.redis, ctx.user_id, &[slot_id])
        .await
        .is_empty()
    {
        return Err(AppError::Conflict(
            "Someone else is confirming this time right now. Please choose another time, or try this one again in a minute or two.".into(),
        ));
    }
    let booking_key = idempotency.key().map(|key| key.key_hash);
    let mut attempt = 1;
    let booked = loop {
        let result = AppointmentService::book_appointment(
            &state,
            &ctx,
            patient_id,
            payload.doctor_id,
            slot_id,
            payload.modality,
            chief_complaint.clone(),
            booking_key.as_deref(),
        )
        .await;
        match result {
            // Nothing of this try was saved, so it can run again.
            Err(error) if error.is_deadlock() && attempt < BOOKING_ATTEMPTS => {
                attempt += 1;
                tracing::warn!(attempt, "booking deadlocked, trying again");
            }
            result => break result,
        }
    };
    let res = match booked {
        Ok(res) => res,
        Err(error) => {
            // A retried booking (same key) whose first attempt committed: its
            // recorded answer, allowing a concurrent first attempt a moment to
            // record it; or, when that answer was lost, the booking this same
            // key made (bug audit backend 4).
            let Some(key_hash) = booking_key.as_deref() else {
                return Err(error);
            };
            if !matches!(error, AppError::Conflict(_)) {
                return Err(error);
            }
            for _ in 0..10 {
                if let Ok(Some(response)) = idempotency.replay(&state, &ctx, None).await {
                    return Ok(response);
                }
                tokio::time::sleep(std::time::Duration::from_millis(50)).await;
            }
            let own = AppointmentService::own_booking(&state, &ctx, patient_id, slot_id, key_hash);
            if let Some(own) = own.await? {
                return Ok(booking_created(&own));
            }
            return Err(error);
        }
    };

    slot_hold::release(&state.redis, ctx.user_id, slot_id).await;
    Ok(idempotency.finish(res.appointment_id, booking_created(&res)))
}

/// The 201 answer to a booking.
fn booking_created(res: &AppointmentBookingResult) -> Response {
    (
        axum::http::StatusCode::CREATED,
        Json(ApiResponse {
            success: true,
            data: serde_json::json!({
                "appointment_id": res.appointment_id,
                "appointment_number": res.appointment_number,
                "status": res.status,
                "server_time": res.server_time
            }),
        }),
    )
        .into_response()
}

/// Whether the doctor's own app last said it is in the call of appointment
/// `a`: what the waiting room shows as "Your doctor has joined" (product
/// owner, 2026-12-28). Display only. Nothing is decided from it, unlike
/// `doctor_present`, which only Agora's signed callback sets and which starts
/// the recovery rules. A report older than 30 minutes (an app that was closed
/// without leaving), or from before the doctor's End call, no longer counts.
/// Doctor Web reports joining as `CALL_INITIATED` and leaving as `CALL_ENDED`.
/// A page that says "still here" and then stops is noticed within minutes
/// (`doctor_page_went_quiet`).
const DOCTOR_IN_CALL_SQL: &str = "COALESCE((\
    SELECT e.event_type IN ('DOCTOR_JOINED','DOCTOR_RECONNECTED','CALL_INITIATED') \
           AND e.created_at > clock_timestamp() - interval '30 minutes' \
           AND (cs.call_ended_at IS NULL OR e.created_at > cs.call_ended_at) \
      FROM consultation_sessions cs \
      JOIN consultation_telemetry_events e ON e.session_id = cs.id \
     WHERE cs.appointment_id = a.id AND e.actor_perspective = 'DOCTOR' \
       AND e.event_type IN ('DOCTOR_JOINED','DOCTOR_RECONNECTING',\
                            'DOCTOR_RECONNECTED','DOCTOR_DISCONNECTED',\
                            'CALL_INITIATED','CALL_ENDED') \
     ORDER BY e.ingest_seq DESC LIMIT 1), FALSE)";

pub async fn get_appointment(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::AnyAuthenticated)?;

    let mut tx = state.begin_authed(&ctx).await?;
    let apt = appointment_repo::find_by_id(&mut *tx, id)
        .await?
        .ok_or_else(|| AppError::NotFound("Appointment not found.".into()))?;
    crate::api::middleware::request_context::bind_consultation(id, None);
    let consultation = consultation_repo::find_by_appointment(&mut *tx, id).await?;
    let server_time: chrono::DateTime<chrono::Utc> = sqlx::query_scalar("SELECT clock_timestamp()")
        .fetch_one(&mut *tx)
        .await?;
    // Display and routing fields, so a notification or history entry can be
    // resolved from the appointment id alone. Read in the same caller-RLS
    // transaction, after the appointment itself was found visible to the
    // caller; the same columns `GET /patients/me/appointments` already
    // returns to its owner (public directory projection, never doctor_profiles).
    #[allow(clippy::type_complexity)]
    let summary: Option<(
        chrono::DateTime<chrono::Utc>,
        chrono::DateTime<chrono::Utc>,
        String,
        String,
        Option<i32>,
        Option<chrono::DateTime<chrono::Utc>>,
        bool,
        bool,
    )> = sqlx::query_as(&format!(
        "SELECT s.start_time, s.end_time, d.full_name, d.primary_specialty, \
                d.profile_picture_size_bytes, d.profile_picture_updated_at, \
                {} AS lapsed, {DOCTOR_IN_CALL_SQL} AS doctor_in_call \
           FROM appointments a \
           JOIN doctor_schedule_slots s ON s.id = a.slot_id \
           JOIN LATERAL (SELECT * FROM doctor_public_directory x \
                          WHERE x.id = a.doctor_id LIMIT 1) d ON true \
           LEFT JOIN chat_conversations c ON c.appointment_id = a.id \
          WHERE a.id = $1",
        crate::domain::join_window::lapsed_sql("$2")
    ))
    .bind(id)
    .bind(state.config.agora_token_window_after_mins)
    .fetch_optional(&mut *tx)
    .await?;
    tx.commit().await?;
    let mut data = serde_json::to_value(apt).map_err(|e| AppError::internal(e.to_string()))?;
    if let Some((
        start_time,
        end_time,
        doctor_name,
        specialty,
        photo_size,
        photo_updated,
        lapsed,
        doctor_in_call,
    )) = summary
    {
        data["lapsed"] = serde_json::json!(lapsed);
        let doctor_in_call = doctor_in_call
            && !crate::services::consultation_service::doctor_page_went_quiet(&state, id).await;
        data["doctor_in_call"] = serde_json::json!(doctor_in_call);
        let status = data["status"].as_str().unwrap_or_default().to_string();
        let modality = data["modality"].as_str().unwrap_or_default().to_string();
        data["start_time"] = serde_json::json!(start_time);
        data["end_time"] = serde_json::json!(end_time);
        data["doctor_display_name"] = serde_json::json!(doctor_name);
        data["primary_specialty"] = serde_json::json!(specialty);
        data["profile_picture_size_bytes"] = serde_json::json!(photo_size);
        data["profile_picture_updated_at"] = serde_json::json!(photo_updated);
        data["join"] = crate::domain::join_window::evaluate(
            &status,
            &modality,
            start_time,
            end_time,
            server_time,
            state.config.agora_token_window_before_mins,
            state.config.agora_token_window_after_mins,
        )
        .with_recovery_state(consultation.as_ref().map(|s| s.recovery_state.as_str()))
        .to_json();
    }
    data["server_time"] = serde_json::json!(server_time);
    data["consultation_recovery_state"] =
        serde_json::json!(consultation.as_ref().map(|s| s.recovery_state.clone()));
    data["empty_room_deadline"] =
        serde_json::json!(consultation.as_ref().and_then(|s| s.empty_room_deadline));
    data["patient_present"] = serde_json::json!(consultation.as_ref().map(|s| s.patient_present));
    data["doctor_present"] = serde_json::json!(consultation.as_ref().map(|s| s.doctor_present));
    Ok(Json(ApiResponse {
        success: true,
        data,
    }))
}

/// Resolves the `conversation_id` for an appointment's 24-hour clinical chat
/// (plan's gap #3 — "no way to resolve this" for a patient, confirmed by
/// direct router grep before this was added; `GET /doctor/chats` already
/// gave doctors a list, but a patient had no equivalent lookup at all).
/// `chat_repo::find_conversation_by_appointment` already existed — this is
/// purely a missing read endpoint, not new persistence. Authorization is
/// entirely RLS (`chat_conversations_access`, already extended for
/// guardian/dependent in the §5b migration): a caller who cannot see the
/// conversation under RLS gets a 404, the same non-leaky shape as
/// `get_appointment`, not a specially-worded "forbidden".
pub async fn get_conversation_for_appointment(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::AnyAuthenticated)?;

    let mut tx = state.begin_authed(&ctx).await?;
    let appointment = appointment_repo::find_by_id(&mut *tx, id)
        .await?
        .ok_or_else(|| AppError::NotFound("Appointment not found.".into()))?;
    let existing = chat_repo::find_conversation_by_appointment(&mut *tx, id).await?;
    // The clock that decides whether a message is accepted, so an app on a
    // phone with a wrong clock closes the chat at the right moment.
    let server_time: chrono::DateTime<chrono::Utc> = sqlx::query_scalar("SELECT clock_timestamp()")
        .fetch_one(&mut *tx)
        .await?;
    tx.commit().await?;

    // Repair path for a confirmed appointment that has no conversation yet
    // (confirmed before booking-time activation existed, or a failed
    // post-commit activation). Only reached after the appointment was read
    // under the caller's own RLS, i.e. by one of its participants; the
    // activation itself is idempotent and does nothing for unconfirmed
    // appointments. The conversation is then re-read under the caller's RLS.
    let conversation = match existing {
        Some(conversation) => Some(conversation),
        None => {
            crate::services::AppointmentService::ensure_consultation_activated(&state, id).await?;
            let mut tx = state.begin_authed(&ctx).await?;
            let conversation = chat_repo::find_conversation_by_appointment(&mut *tx, id).await?;
            tx.commit().await?;
            conversation
        }
    };
    let mut conversation = conversation.ok_or_else(|| {
        AppError::NotFound("No chat conversation exists for this appointment.".into())
    })?;

    // Read-only history remains accessible to authorized participants. A closed
    // appointment must not present an editable thread, even before lazy locking.
    if !matches!(
        appointment.status,
        crate::domain::models::AppointmentStatus::Confirmed
            | crate::domain::models::AppointmentStatus::Waiting
            | crate::domain::models::AppointmentStatus::InConsultation
            | crate::domain::models::AppointmentStatus::Completed
    ) || conversation.expires_at <= server_time
    {
        conversation.is_locked = true;
    }
    let mut data =
        serde_json::to_value(conversation).map_err(|e| AppError::internal(e.to_string()))?;
    data["server_time"] = serde_json::json!(server_time);

    Ok(Json(ApiResponse {
        success: true,
        data,
    }))
}

/// Resolves the `consultation_id` a patient needs to file a grievance
/// (`POST /grievances`'s `consultation_id` field) — no prior endpoint exposed
/// this to a patient at all, the same shape of gap as #3's conversation
/// lookup. `consultation_repo::find_by_appointment` already existed.
/// Deliberately returns a filtered projection, not the raw
/// `ConsultationSession` row: `agora_channel_name` is internal RTC-session
/// detail with no reason to reach a patient-facing response. A session only
/// exists once either participant has minted an RTC token at least once
/// (`ConsultationService::mint_agora_token` creates it on first use) — a 404
/// here is real and expected before that, surfaced by the Flutter Grievance
/// entry point as "nothing to report yet," not a generic error.
pub async fn get_consultation_for_appointment(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::AnyAuthenticated)?;

    let mut tx = state.begin_authed(&ctx).await?;
    appointment_repo::find_by_id(&mut *tx, id)
        .await?
        .ok_or_else(|| AppError::NotFound("Appointment not found.".into()))?;
    let session = consultation_repo::find_by_appointment(&mut *tx, id)
        .await?
        .ok_or_else(|| {
            AppError::NotFound("No consultation session exists for this appointment.".into())
        })?;
    tx.commit().await?;

    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({
            "id": session.id,
            "appointment_id": session.appointment_id,
            "status": session.status,
            "started_at": session.started_at,
            "ended_at": session.ended_at,
            "recovery_state": session.recovery_state,
            "empty_room_deadline": session.empty_room_deadline,
            "patient_present": session.patient_present,
            "doctor_present": session.doctor_present,
        }),
    }))
}
