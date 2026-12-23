// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use super::consultation_trace::{self, Event};
use crate::auth_context::AuthContext;
use crate::domain::ids::{DoctorProfileId, PatientProfileId};
use crate::domain::models::*;
use crate::error::AppError;
use crate::repository::{
    appointment_repo, chat_repo, consultation_repo, doctor_repo, email_outbox_repo, AppState,
    DbRole,
};
use chrono::Utc;
use uuid::Uuid;

/// A booking is confirmed at once: consultations are free and the platform
/// has no payment integration (product owner, 2026-12-04).
pub struct AppointmentBookingResult {
    pub appointment_id: Uuid,
    pub appointment_number: String,
    pub status: AppointmentStatus,
    pub server_time: chrono::DateTime<Utc>,
}

pub struct AppointmentService;

impl AppointmentService {
    /// Books a slot and confirms it in the same transaction: ownership,
    /// verification, the patient's booking lock and the slot lock, then the
    /// CONFIRMED appointment, its intake, notifications and emails. Runs on
    /// the booking-worker pool, the role allowed to write appointments and
    /// doctor_schedule_slots.
    /// The caller's own live booking of this slot made with this idempotency
    /// key, if there is one: the answer to a retried booking whose first
    /// answer was lost (bug audit backend 4). Another key never matches, so
    /// a second booking attempt for the slot is still a conflict.
    pub async fn own_booking(
        state: &AppState,
        ctx: &AuthContext,
        patient_id: PatientProfileId,
        slot_id: Uuid,
        booking_key: &str,
    ) -> Result<Option<AppointmentBookingResult>, AppError> {
        let mut tx = state.begin_authed(ctx).await?;
        let row: Option<(Uuid, String, AppointmentStatus)> = sqlx::query_as(
            "SELECT id, appointment_number, status FROM appointments \
             WHERE slot_id = $1 AND patient_id = $2 AND status <> 'CANCELLED' \
               AND booking_key_hash = $3 \
             ORDER BY created_at DESC LIMIT 1",
        )
        .bind(slot_id)
        .bind(patient_id)
        .bind(booking_key)
        .fetch_optional(&mut *tx)
        .await?;
        tx.commit().await?;
        let Some((appointment_id, appointment_number, status)) = row else {
            return Ok(None);
        };
        Ok(Some(AppointmentBookingResult {
            appointment_id,
            appointment_number,
            status,
            server_time: Utc::now(),
        }))
    }

    #[allow(clippy::too_many_arguments)]
    pub async fn book_appointment(
        state: &AppState,
        ctx: &AuthContext,
        patient_id: PatientProfileId,
        doctor_id: DoctorProfileId,
        slot_id: Uuid,
        modality: Modality,
        chief_complaint: Option<String>,
        booking_key: Option<&str>,
    ) -> Result<AppointmentBookingResult, AppError> {
        let doctor = doctor_repo::find_public(&state.db, doctor_id)
            .await?
            .ok_or_else(|| AppError::NotFound("Doctor profile not found.".into()))?;
        if doctor.professional_verification_status != ProfessionalVerificationStatus::Verified {
            return Err(AppError::Forbidden(
                "This Doctor is awaiting professional verification.".into(),
            ));
        }
        // Google Play review accounts and real users never book each other
        // (services::play_review); the doctor is reported as missing.
        if doctor.review_account
            != crate::services::play_review::is_review_user(state, ctx.user_id).await?
        {
            return Err(AppError::NotFound("Doctor profile not found.".into()));
        }

        let mut tx = state.begin_authed_as(ctx, DbRole::PaymentWorker).await?;

        // INV-BOOK-02: serialize this Patient's concurrent bookings. Without
        // it, two bookings for overlapping slots with different Doctors each
        // hold their own slot lock and then wait on the other's uncommitted
        // exclusion-constraint tuple - a deadlock PostgreSQL resolves by
        // aborting one with a 500. Taken first, before any row lock.
        sqlx::query("SELECT pg_advisory_xact_lock(hashtextextended($1,0))")
            .bind(format!("patient-booking:{}", uuid::Uuid::from(patient_id)))
            .execute(&mut *tx)
            .await?;

        let locked = doctor_repo::try_lock_slot(&mut tx, slot_id, doctor_id).await?;
        if !locked {
            return Err(AppError::Conflict(
                "Selected time slot is already locked or booked, or does not belong to the specified doctor.".into(),
            ));
        }

        let apt_id = Uuid::new_v4();
        let apt_num = format!(
            "APT-{}-{}",
            Utc::now().format("%Y%m%d"),
            apt_id.to_string()[0..8].to_uppercase()
        );

        let appointment = Appointment {
            id: apt_id,
            appointment_number: apt_num.clone(),
            patient_id,
            doctor_id,
            slot_id,
            modality,
            status: AppointmentStatus::Confirmed,
            clinical_outcome: None,
            completed_at: None,
            created_at: Utc::now(),
            updated_at: Utc::now(),
        };
        let server_time = appointment_repo::insert_confirmed(&mut *tx, &appointment).await?;
        // The idempotency key this booking was made with, so a retry with the
        // same key whose answer was lost finds it (bug audit backend 4).
        if let Some(key) = booking_key {
            sqlx::query("UPDATE appointments SET booking_key_hash = $2 WHERE id = $1")
                .bind(apt_id)
                .bind(key)
                .execute(&mut *tx)
                .await?;
        }

        appointment_repo::insert_clinical_intake(
            &mut *tx,
            &AppointmentClinicalIntake {
                appointment_id: apt_id,
                patient_id,
                chief_complaint,
                clinical_notes: None,
                created_at: Utc::now(),
                updated_at: Utc::now(),
            },
        )
        .await?;

        consultation_trace::record(
            &mut tx,
            apt_id,
            None,
            Event::accepted("APPOINTMENT_CREATED", Some(("APPOINTMENT", apt_id))),
        )
        .await?;
        consultation_trace::record(
            &mut tx,
            apt_id,
            None,
            Event::accepted("BOOKING_CONFIRMED", Some(("APPOINTMENT", apt_id))),
        )
        .await?;

        // Fired from inside this same CONFIRMED-creating transaction, never
        // a speculative client-side state.
        crate::services::NotificationService::notify_booking_confirmed(&mut tx, apt_id).await?;

        // Booking emails: the patient's confirmation and the Doctor's
        // "new consultation".
        let mut booking_emails = Vec::new();
        if let Some(email) = Self::patient_booking_email(state, patient_id).await? {
            let id = Uuid::new_v4();
            email_outbox_repo::enqueue_transactional(
                &mut *tx,
                id,
                "CONSULTATION_CONFIRMED",
                &email,
                &format!("consultation-confirmed:{apt_id}"),
                "APPOINTMENT",
                apt_id,
                email_outbox_repo::transactional_email_expiry(),
            )
            .await?;
            booking_emails.push(id);
        }
        booking_emails
            .extend(Self::queue_doctor_booking_email(state, &mut tx, apt_id, doctor_id).await?);

        tx.commit().await?;
        Self::send_booking_emails(state, booking_emails);

        // The booking-worker role cannot write chat_conversations (RLS), so
        // activation runs in its own transactions right after the confirmed
        // booking commits. The booking is already final here; if activation fails it
        // is completed by the participant-authorized, idempotent activation in
        // `GET /appointments/:id/conversation`, so the error is logged rather
        // than reported as a failed booking the patient would retry.
        if let Err(error) = Self::ensure_consultation_activated(state, apt_id).await {
            tracing::warn!(
                event = "CONSULTATION_ACTIVATION_DEFERRED",
                appointment_id = %apt_id,
                error = %error,
                "Consultation activation failed after booking; it will be completed on first access"
            );
        }

        Ok(AppointmentBookingResult {
            appointment_id: apt_id,
            appointment_number: apt_num,
            status: AppointmentStatus::Confirmed,
            server_time,
        })
    }

    async fn patient_booking_email(
        state: &AppState,
        patient_id: PatientProfileId,
    ) -> Result<Option<String>, AppError> {
        let email: Option<Option<String>> = sqlx::query_scalar(
            "SELECT COALESCE(pu.email, gu.email) \
               FROM patient_profiles p \
               LEFT JOIN patient_profiles g ON g.id = p.guardian_patient_id \
               LEFT JOIN users pu ON pu.id = p.user_id \
               LEFT JOIN users gu ON gu.id = g.user_id \
              WHERE p.id = $1",
        )
        .bind(Uuid::from(patient_id))
        .fetch_optional(&state.system_db)
        .await?;
        Ok(email.flatten().filter(|e| !e.is_empty()))
    }

    /// Queues the Doctor's "new consultation booked" email on the booking
    /// transaction. The address is read with the worker role.
    async fn queue_doctor_booking_email(
        state: &AppState,
        conn: &mut sqlx::PgConnection,
        appointment_id: Uuid,
        doctor_id: DoctorProfileId,
    ) -> Result<Option<Uuid>, AppError> {
        let email: Option<Option<String>> = sqlx::query_scalar(
            "SELECT u.email FROM doctor_profiles d \
               JOIN users u ON u.id = d.user_id \
              WHERE d.id = $1",
        )
        .bind(Uuid::from(doctor_id))
        .fetch_optional(&state.system_db)
        .await?;
        let Some(email) = email.flatten().filter(|e| !e.is_empty()) else {
            return Ok(None);
        };
        let id = Uuid::new_v4();
        email_outbox_repo::enqueue_transactional(
            &mut *conn,
            id,
            "CONSULTATION_BOOKED_DOCTOR",
            &email,
            &format!("consultation-booked-doctor:{appointment_id}"),
            "APPOINTMENT",
            appointment_id,
            email_outbox_repo::transactional_email_expiry(),
        )
        .await?;
        Ok(Some(id))
    }

    fn send_booking_emails(state: &AppState, ids: Vec<Uuid>) {
        if ids.is_empty() {
            return;
        }
        let state = state.clone();
        tokio::spawn(async move {
            for id in ids {
                crate::services::email_dispatch_worker::dispatch_now(&state, id).await;
            }
        });
    }

    /// Idempotently gives a confirmed appointment its consultation session
    /// and its chat conversation. Shared by every path that confirms an
    /// appointment (payment webhook, payment-free booking) and by the
    /// participant-authorized repair in `GET /appointments/:id/conversation`.
    ///
    /// Runs as the trusted system identity across the same capability pools
    /// the webhook always used (consultation_sessions on the API role,
    /// chat_conversations on the system-worker role). Every step is
    /// find-or-create under the `activate-chat:<id>` advisory lock plus the
    /// `chat_conversations.appointment_id` unique constraint, so retries and
    /// concurrent callers converge on one session and one conversation.
    /// Does nothing for an appointment that is not confirmed or later.
    ///
    /// The conversation's messaging window ([`chat_window_end`]):
    /// (product owner, 2026-11-21) afterwards the history stays readable to
    /// both parties but nobody can send:
    /// - a chat consultation can be messaged for 24 hours after its booked
    ///   slot ends (or after activation, if that is later);
    /// - a video consultation's chat closes 1 hour after its booked slot
    ///   ends, and once the Doctor completes it, 1 hour after completion
    ///   (`finish_video_chat_window`, called from completion).
    pub async fn ensure_consultation_activated(
        state: &AppState,
        appointment_id: Uuid,
    ) -> Result<(), AppError> {
        let ctx = AuthContext::system();

        // These existence checks must run under `begin_authed` (not the raw
        // pool) — both tables are FORCE RLS, and `ctx` here is the system
        // pseudo-identity (Admin), which every policy's admin branch
        // allows through. A raw-pool query would see zero rows unconditionally
        // and every retry would attempt (and fail on the unique constraint) a
        // duplicate insert instead of recognizing the existing row.
        let mut check_tx = state.begin_authed(&ctx).await?;
        let Some(apt) = appointment_repo::find_by_id(&mut *check_tx, appointment_id).await? else {
            check_tx.commit().await?;
            return Ok(());
        };
        if !matches!(
            apt.status,
            AppointmentStatus::Confirmed
                | AppointmentStatus::Waiting
                | AppointmentStatus::InConsultation
                | AppointmentStatus::Completed
        ) {
            check_tx.commit().await?;
            return Ok(());
        }
        let slot_end: chrono::DateTime<Utc> =
            sqlx::query_scalar("SELECT end_time FROM doctor_schedule_slots WHERE id = $1")
                .bind(apt.slot_id)
                .fetch_one(&mut *check_tx)
                .await?;
        let session_exists = consultation_repo::find_by_appointment(&mut *check_tx, apt.id)
            .await?
            .is_some();
        let conversation =
            chat_repo::find_conversation_by_appointment(&mut *check_tx, apt.id).await?;
        let conversation_exists = conversation.is_some();
        check_tx.commit().await?;

        if !session_exists {
            let mut api_tx = state.begin_authed(&ctx).await?;
            let channel_name = format!("rtc_{}", Uuid::new_v4().to_string().replace('-', ""));
            consultation_repo::insert_session(
                &mut *api_tx,
                &ConsultationSession {
                    id: Uuid::new_v4(),
                    appointment_id: apt.id,
                    agora_channel_name: channel_name,
                    started_at: None,
                    ended_at: None,
                    status: SessionStatus::Initialized,
                    created_at: Utc::now(),
                    recovery_state: "NONE".into(),
                    empty_room_deadline: None,
                    patient_present: false,
                    doctor_present: false,
                    patient_presence_sequence: 0,
                    doctor_presence_sequence: 0,
                },
            )
            .await?;
            api_tx.commit().await?;
        }

        if !conversation_exists {
            let mut system_tx = state.begin_authed_as(&ctx, DbRole::SystemWorker).await?;
            sqlx::query("SELECT pg_advisory_xact_lock(hashtextextended($1,0))")
                .bind(format!("activate-chat:{}", apt.id))
                .execute(&mut *system_tx)
                .await?;
            let already_active =
                chat_repo::find_conversation_by_appointment(&mut *system_tx, apt.id)
                    .await?
                    .is_some();
            chat_repo::insert_conversation(
                &mut *system_tx,
                &ChatConversation {
                    id: Uuid::new_v4(),
                    appointment_id: apt.id,
                    patient_id: apt.patient_id,
                    doctor_id: apt.doctor_id,
                    expires_at: chat_window_end(apt.modality, slot_end, Utc::now()),
                    is_locked: false,
                    created_at: Utc::now(),
                },
            )
            .await?;
            let persisted = chat_repo::find_conversation_by_appointment(&mut *system_tx, apt.id)
                .await?
                .ok_or_else(|| AppError::internal("Conversation activation missing".into()))?;
            if !already_active {
                consultation_trace::record(
                    &mut system_tx,
                    apt.id,
                    Some(persisted.id),
                    Event::accepted("CONSULTATION_ACTIVATED", Some(("CHAT", persisted.id))),
                )
                .await?;
            }
            system_tx.commit().await?;
        }

        // A rescheduled consultation's chat window follows its slot; this also
        // repairs a move that did not run after the reschedule (bug audit
        // backend services S-4).
        let now = Utc::now();
        let wanted = chat_window_end(apt.modality, slot_end, now);
        if conversation.is_some_and(|c| c.expires_at != wanted) && slot_end > now {
            Self::move_chat_window(state, apt.id).await?;
        }

        Ok(())
    }

    /// Moves a consultation's chat window to its current slot while the
    /// consultation is still ahead (bug audit backend services S-4: the
    /// window was set from the booked slot and never moved, so a consultation
    /// rescheduled later had a chat that closed before it began). A chat that
    /// closed on the old time reopens. Only the system worker may change a
    /// conversation's window.
    pub async fn move_chat_window(state: &AppState, appointment_id: Uuid) -> Result<(), AppError> {
        let ctx = AuthContext::system();
        let mut check_tx = state.begin_authed(&ctx).await?;
        let Some(apt) = appointment_repo::find_by_id(&mut *check_tx, appointment_id).await? else {
            check_tx.commit().await?;
            return Ok(());
        };
        let slot_end: chrono::DateTime<Utc> =
            sqlx::query_scalar("SELECT end_time FROM doctor_schedule_slots WHERE id = $1")
                .bind(apt.slot_id)
                .fetch_one(&mut *check_tx)
                .await?;
        check_tx.commit().await?;
        let now = Utc::now();
        let pending = matches!(
            apt.status,
            AppointmentStatus::Confirmed | AppointmentStatus::Waiting
        );
        if !pending || slot_end <= now {
            return Ok(());
        }
        let mut system_tx = state.begin_authed_as(&ctx, DbRole::SystemWorker).await?;
        sqlx::query(
            "UPDATE chat_conversations \
                SET expires_at = $2, \
                    is_locked = CASE WHEN lock_reason = 'WINDOW_EXPIRED' THEN FALSE ELSE is_locked END, \
                    locked_at = CASE WHEN lock_reason = 'WINDOW_EXPIRED' THEN NULL ELSE locked_at END, \
                    lock_reason = CASE WHEN lock_reason = 'WINDOW_EXPIRED' THEN NULL ELSE lock_reason END \
              WHERE appointment_id = $1",
        )
        .bind(appointment_id)
        .bind(chat_window_end(apt.modality, slot_end, now))
        .execute(&mut *system_tx)
        .await?;
        system_tx.commit().await?;
        Ok(())
    }

    /// Phase 2 email support only — names/dates for a confirmed consultation,
    /// something `NotificationService`'s existing recipient-resolution SQL
    /// deliberately never carries (it only needs user ids for push routing).
    /// Reads on the system-worker pool, outside any transaction, strictly
    /// after the triggering payment transaction has already committed.
    /// Returns `None` only if the appointment/slot/profiles can't be found
    /// at all (should not happen for an appointment that was just
    /// confirmed) — never an error for "patient has no email," which is
    /// instead reflected by an empty `recipient_email` the caller checks.
    pub async fn consultation_email_details(
        state: &AppState,
        appointment_id: Uuid,
    ) -> Result<Option<ConsultationEmailDetails>, AppError> {
        #[derive(sqlx::FromRow)]
        struct Row {
            patient_name: String,
            recipient_name: String,
            recipient_email: Option<String>,
            doctor_name: String,
            start_time: chrono::DateTime<Utc>,
            appointment_number: String,
        }
        let row: Option<Row> = sqlx::query_as(
            "SELECT p.full_name AS patient_name, \
                    CASE WHEN p.user_id IS NULL AND g.id IS NOT NULL \
                         THEN g.full_name ELSE p.full_name END AS recipient_name, \
                    COALESCE(pu.email, gu.email) AS recipient_email, \
                    d.full_name AS doctor_name, \
                    s.start_time AS start_time, \
                    a.appointment_number AS appointment_number \
               FROM appointments a \
               JOIN doctor_schedule_slots s ON s.id = a.slot_id \
               JOIN doctor_profiles d ON d.id = a.doctor_id \
               JOIN patient_profiles p ON p.id = a.patient_id \
               LEFT JOIN patient_profiles g ON g.id = p.guardian_patient_id \
               LEFT JOIN users pu ON pu.id = p.user_id \
               LEFT JOIN users gu ON gu.id = g.user_id \
              WHERE a.id = $1",
        )
        .bind(appointment_id)
        .fetch_optional(&state.system_db)
        .await?;
        Ok(row.map(|row| {
            let local = row
                .start_time
                .with_timezone(&crate::services::notification_service::nairobi_offset());
            ConsultationEmailDetails {
                patient_name: row.patient_name,
                recipient_name: row.recipient_name,
                recipient_email: row.recipient_email.unwrap_or_default(),
                doctor_name: row.doctor_name,
                appointment_number: row.appointment_number,
                date_label: local.format("%A, %d %B %Y").to_string(),
                time_label: local.format("%-I:%M %p").to_string(),
            }
        }))
    }
}

pub struct ConsultationEmailDetails {
    pub patient_name: String,
    /// Who the email greets: the guardian, who receives it, for a dependent
    /// without an account of their own (bug audit backend services S-16: the
    /// email went to the guardian but greeted the child).
    pub recipient_name: String,
    pub recipient_email: String,
    pub doctor_name: String,
    pub appointment_number: String,
    pub date_label: String,
    pub time_label: String,
}

/// When a consultation's chat stops accepting messages. See
/// [`AppointmentService::ensure_consultation_activated`].
pub fn chat_window_end(
    modality: Modality,
    slot_end: chrono::DateTime<Utc>,
    now: chrono::DateTime<Utc>,
) -> chrono::DateTime<Utc> {
    // Activated late (repair path): counted from activation instead, so the
    // window is never already over when it is created.
    let from = std::cmp::max(now, slot_end);
    match modality {
        Modality::Chat => from + chrono::Duration::hours(24),
        // Moved to 1 hour after completion by `finish_video_chat_window`.
        Modality::Video => from + chrono::Duration::hours(1),
    }
}

#[cfg(test)]
mod chat_window_tests {
    use super::*;
    use chrono::TimeZone;

    #[test]
    fn a_chat_consultation_stays_open_24_hours_after_its_slot() {
        let slot_end = Utc.with_ymd_and_hms(2026, 11, 20, 10, 10, 0).unwrap();
        let booked_earlier = slot_end - chrono::Duration::days(2);
        assert_eq!(
            chat_window_end(Modality::Chat, slot_end, booked_earlier),
            slot_end + chrono::Duration::hours(24)
        );
        // Activated late (repair path): 24 hours from activation.
        let late = slot_end + chrono::Duration::hours(3);
        assert_eq!(
            chat_window_end(Modality::Chat, slot_end, late),
            late + chrono::Duration::hours(24)
        );
    }

    #[test]
    fn a_video_consultation_chat_closes_1_hour_after_its_slot() {
        let slot_end = Utc.with_ymd_and_hms(2026, 11, 20, 10, 10, 0).unwrap();
        let before = slot_end - chrono::Duration::days(2);
        assert_eq!(
            chat_window_end(Modality::Video, slot_end, before),
            slot_end + chrono::Duration::hours(1)
        );
        let late = slot_end + chrono::Duration::hours(3);
        assert_eq!(
            chat_window_end(Modality::Video, slot_end, late),
            late + chrono::Duration::hours(1)
        );
    }
}
