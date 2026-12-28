// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::domain::ids::{DoctorProfileId, PatientProfileId};
use crate::domain::models::{Appointment, AppointmentClinicalIntake, AppointmentStatus, Modality};
use chrono::{DateTime, Utc};
use sqlx::PgExecutor;
use uuid::Uuid;

pub async fn insert<'e, E: PgExecutor<'e>>(
    executor: E,
    apt: &Appointment,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO appointments (id, appointment_number, patient_id, doctor_id, slot_id, modality, status, clinical_outcome, completed_at, created_at, updated_at) \
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)",
    )
    .bind(apt.id)
    .bind(&apt.appointment_number)
    .bind(apt.patient_id)
    .bind(apt.doctor_id)
    .bind(apt.slot_id)
    .bind(apt.modality)
    .bind(apt.status)
    .bind(&apt.clinical_outcome)
    .bind(apt.completed_at)
    .bind(apt.created_at)
    .bind(apt.updated_at)
    .execute(executor)
    .await?;
    Ok(())
}

/// Inserts an appointment that is `CONFIRMED` at booking (consultations are
/// free; there is no checkout hold). Returns the database clock as
/// `server_time`, like every other authoritative timestamp in this module.
pub async fn insert_confirmed<'e, E: PgExecutor<'e>>(
    executor: E,
    apt: &Appointment,
) -> Result<chrono::DateTime<Utc>, sqlx::Error> {
    sqlx::query_scalar(
        "INSERT INTO appointments (id, appointment_number, patient_id, doctor_id, slot_id, modality, status, clinical_outcome, completed_at, created_at, updated_at) \
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11) \
         RETURNING clock_timestamp()",
    )
    .bind(apt.id)
    .bind(&apt.appointment_number)
    .bind(apt.patient_id)
    .bind(apt.doctor_id)
    .bind(apt.slot_id)
    .bind(apt.modality)
    .bind(apt.status)
    .bind(&apt.clinical_outcome)
    .bind(apt.completed_at)
    .bind(apt.created_at)
    .bind(apt.updated_at)
    .fetch_one(executor)
    .await
}

pub async fn find_by_id<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
) -> Result<Option<Appointment>, sqlx::Error> {
    sqlx::query_as::<_, Appointment>(
        "SELECT id, appointment_number, patient_id, doctor_id, slot_id, modality, status, clinical_outcome, completed_at, created_at, updated_at \
         FROM appointments WHERE id = $1",
    )
    .bind(id)
    .fetch_optional(executor)
    .await
}

/// Serializes concurrent callers on one appointment via a Postgres advisory
/// lock, scoped to the current transaction (auto-released at commit/
/// rollback) — the fix for a real race: two concurrent prescription-intake
/// uploads for the same appointment could each individually read a document
/// count under the 5-photo cap and both proceed to insert, together
/// exceeding it (see `PrescriptionService::upload_patient_intake_documents`,
/// the only caller).
///
/// Deliberately **not** `SELECT ... FOR UPDATE` on the `appointments` row:
/// that requires the `UPDATE` privilege in Postgres, which
/// `hellodoctor_api` intentionally does not have on this table (see
/// migrations/20261003000001_rls_hardening's own comment — appointment
/// lifecycle state is payment-worker-only). Confirmed by actually hitting
/// `permission denied for table appointments` when first tried, not
/// assumed. An advisory lock needs no table grant at all and is the
/// correct tool for "serialize on this logical key" regardless.
pub async fn lock_for_document_upload<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
) -> Result<(), sqlx::Error> {
    sqlx::query("SELECT pg_advisory_xact_lock(hashtextextended($1::text,0))")
        .bind(id.to_string())
        .execute(executor)
        .await?;
    Ok(())
}

/// The last trusted lifecycle gate for patient clinical intake: only a
/// booked consultation that has not finished accepts uploads.
pub async fn intake_upload_allowed<'e, E: PgExecutor<'e>>(
    executor: E,
    appointment_id: Uuid,
) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT status IN ('CONFIRMED','WAITING','IN_CONSULTATION') \
         FROM appointments WHERE id=$1",
    )
    .bind(appointment_id)
    .fetch_one(executor)
    .await
}

/// One consultation in the record of a patient or a doctor.
#[derive(Debug, sqlx::FromRow)]
pub struct Encounter {
    pub id: Uuid,
    pub appointment_number: String,
    /// The other person: the doctor in a patient's record, and the reverse.
    pub with_name: Option<String>,
    pub modality: Modality,
    pub status: AppointmentStatus,
    pub created_at: DateTime<Utc>,
    pub clinical_outcome: Option<String>,
}

pub async fn list_of_patient<'e, E: PgExecutor<'e>>(
    executor: E,
    patient: PatientProfileId,
) -> Result<Vec<Encounter>, sqlx::Error> {
    sqlx::query_as(
        "SELECT a.id, a.appointment_number, d.full_name AS with_name, a.modality, a.status, \
                a.created_at, a.clinical_outcome \
         FROM appointments a \
         LEFT JOIN doctor_profiles d ON d.id = a.doctor_id AND d.deleted_at IS NULL \
         WHERE a.patient_id = $1 ORDER BY a.created_at DESC",
    )
    .bind(patient)
    .fetch_all(executor)
    .await
}

pub async fn list_of_doctor<'e, E: PgExecutor<'e>>(
    executor: E,
    doctor: DoctorProfileId,
) -> Result<Vec<Encounter>, sqlx::Error> {
    sqlx::query_as(
        "SELECT a.id, a.appointment_number, p.full_name AS with_name, a.modality, a.status, \
                a.created_at, a.clinical_outcome \
         FROM appointments a LEFT JOIN patient_profiles p ON p.id = a.patient_id \
         WHERE a.doctor_id = $1 ORDER BY a.created_at DESC",
    )
    .bind(doctor)
    .fetch_all(executor)
    .await
}

/// For handlers that only need a known,
/// typically-small set of appointments (e.g. the ones behind a handful of
/// *active* consultation sessions) — a whole-table fetch here scales with
/// total appointment history, not with the small amount of data actually
/// used, which is exactly backwards for an "active now" admin dashboard.
/// Confirmed as a real latency problem under a production-scale seeded
/// dataset (docs/archive/CONSTRAINED_CAPACITY_TEST.md), not a hypothetical one.
pub async fn find_by_ids<'e, E: PgExecutor<'e>>(
    executor: E,
    ids: &[Uuid],
) -> Result<Vec<Appointment>, sqlx::Error> {
    if ids.is_empty() {
        return Ok(Vec::new());
    }
    sqlx::query_as::<_, Appointment>(
        "SELECT id, appointment_number, patient_id, doctor_id, slot_id, modality, status, clinical_outcome, completed_at, created_at, updated_at \
         FROM appointments WHERE id = ANY($1)",
    )
    .bind(ids)
    .fetch_all(executor)
    .await
}

pub async fn set_status<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
    status: AppointmentStatus,
) -> Result<(), sqlx::Error> {
    sqlx::query("UPDATE appointments SET status = $2, updated_at = $3 WHERE id = $1")
        .bind(id)
        .bind(status)
        .bind(Utc::now())
        .execute(executor)
        .await?;
    Ok(())
}

#[derive(Debug, Clone, sqlx::FromRow)]
pub struct ExpiryCleanupJob {
    pub appointment_id: Uuid,
    pub object_bucket: String,
    pub object_keys: Vec<String>,
    pub attempts: i32,
}

pub const MAX_EXPIRY_CLEANUP_ATTEMPTS: i32 = 12;

/// Claims cleanup jobs with a short lease. A crashed worker leaves the row in
/// RUNNING; the lease predicate makes it eligible again without requiring a
/// second queue or a destructive reconciliation pass.
/// Only a deletion that failed counts as a try, not one that was cut off.
pub async fn claim_expiry_cleanup_jobs<'e, E: PgExecutor<'e>>(
    executor: E,
    limit: i64,
) -> Result<Vec<ExpiryCleanupJob>, sqlx::Error> {
    sqlx::query_as(
        "WITH candidates AS ( \
             SELECT appointment_id FROM appointment_expiry_cleanup_jobs \
             WHERE (state='PENDING' AND next_attempt_at <= clock_timestamp()) \
                OR (state='RUNNING' AND lease_until <= clock_timestamp()) \
             ORDER BY next_attempt_at, appointment_id \
             LIMIT $1 FOR UPDATE SKIP LOCKED \
         ) \
         UPDATE appointment_expiry_cleanup_jobs j \
            SET state='RUNNING', last_error=NULL, \
                lease_until=clock_timestamp()+interval '2 minutes' \
           FROM candidates c WHERE j.appointment_id=c.appointment_id \
         RETURNING j.appointment_id, j.object_bucket, j.object_keys, j.attempts",
    )
    .bind(limit)
    .fetch_all(executor)
    .await
}

pub async fn mark_expiry_cleanup_complete<'e, E: PgExecutor<'e>>(
    executor: E,
    appointment_id: Uuid,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE appointment_expiry_cleanup_jobs \
            SET state='COMPLETED', completed_at=clock_timestamp(), lease_until=NULL \
          WHERE appointment_id=$1 AND state='RUNNING'",
    )
    .bind(appointment_id)
    .execute(executor)
    .await?;
    Ok(())
}

pub async fn mark_expiry_cleanup_retry<'e, E: PgExecutor<'e>>(
    executor: E,
    appointment_id: Uuid,
    error: &str,
) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar(
        "UPDATE appointment_expiry_cleanup_jobs \
            SET state=CASE WHEN attempts+1 >= $3 THEN 'FAILED' ELSE 'PENDING' END, \
                attempts=attempts+1, \
                next_attempt_at=clock_timestamp()+ \
                    make_interval(secs => LEAST(300, (attempts+1) * 5)), \
                lease_until=NULL, last_error=$2 \
          WHERE appointment_id=$1 AND state='RUNNING' \
        RETURNING state='FAILED'",
    )
    .bind(appointment_id)
    .bind(error.chars().take(500).collect::<String>())
    .bind(MAX_EXPIRY_CLEANUP_ATTEMPTS)
    .fetch_one(executor)
    .await
}

pub async fn complete<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
    outcome: &str,
) -> Result<(), sqlx::Error> {
    let now = Utc::now();
    sqlx::query(
        "UPDATE appointments SET status = 'COMPLETED', clinical_outcome = $2, completed_at = COALESCE(completed_at, $3), updated_at = $3 WHERE id = $1",
    )
    .bind(id)
    .bind(outcome)
    .bind(now)
    .execute(executor)
    .await?;
    Ok(())
}

pub async fn insert_clinical_intake<'e, E: PgExecutor<'e>>(
    executor: E,
    intake: &AppointmentClinicalIntake,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO appointment_clinical_intake (appointment_id, patient_id, chief_complaint, clinical_notes, created_at, updated_at) \
         VALUES ($1,$2,$3,$4,$5,$6)",
    )
    .bind(intake.appointment_id)
    .bind(intake.patient_id)
    .bind(&intake.chief_complaint)
    .bind(&intake.clinical_notes)
    .bind(intake.created_at)
    .bind(intake.updated_at)
    .execute(executor)
    .await?;
    Ok(())
}
