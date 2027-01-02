// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::domain::ids::{DoctorProfileId, UserId};
use crate::domain::models::{
    DoctorProfile, ProfessionalVerificationStatus, ScheduleSlot, SlotStatus,
};
use crate::repository::directory_search;
use sqlx::PgExecutor;
use uuid::Uuid;

#[derive(Debug, serde::Serialize, sqlx::FromRow)]
pub struct PublicDoctorProfile {
    pub id: DoctorProfileId,
    pub full_name: String,
    pub license_number: String,
    pub license_authority: String,
    pub license_country: String,
    pub primary_specialty: String,
    pub experience_years: i16,
    pub current_hospital: String,
    pub qualifications: Vec<String>,
    pub is_on_duty: bool,
    pub is_verified: bool,
    pub professional_verification_status: ProfessionalVerificationStatus,
    pub created_at: chrono::DateTime<chrono::Utc>,
    pub updated_at: chrono::DateTime<chrono::Utc>,
    /// Non-sensitive directory-visible signal that a profile picture exists
    /// (and when it last changed, for client-side cache-busting) — the raw
    /// storage key is never exposed here or anywhere else; the photo bytes
    /// are fetched through `GET /doctors/:id/photo`.
    pub profile_picture_size_bytes: Option<i32>,
    pub profile_picture_updated_at: Option<chrono::DateTime<chrono::Utc>>,
    /// Google Play review account (services::play_review); never sent to clients.
    #[serde(skip)]
    pub review_account: bool,
}

/// Private object-storage reference for a profile picture — the raw
/// `object_key`/`bucket`/`content_hash`/`mime_type` are internal only and
/// never serialized to a client; `size_bytes`/`updated_at` may be surfaced
/// as a "does a photo exist" / cache-busting signal. Deliberately a separate,
/// narrowly-queried struct rather than new fields on `DoctorProfile`/
/// `PatientProfile` themselves, which are constructed as Rust struct
/// literals in several unrelated places (seed.rs, auth_service.rs, tests,
/// ...) that a required new field would otherwise force changes to.
#[derive(Debug, Clone, sqlx::FromRow)]
pub struct ProfilePictureMeta {
    pub object_key: Option<String>,
    pub bucket: Option<String>,
    pub content_hash: Option<String>,
    pub mime_type: Option<String>,
    pub size_bytes: Option<i32>,
    pub updated_at: Option<chrono::DateTime<chrono::Utc>>,
}

const PROFILE_PICTURE_META_COLUMNS: &str = "profile_picture_object_key AS object_key, profile_picture_bucket AS bucket, profile_picture_content_hash AS content_hash, profile_picture_mime_type AS mime_type, profile_picture_size_bytes AS size_bytes, profile_picture_updated_at AS updated_at";

pub async fn find_profile_picture<'e, E: PgExecutor<'e>>(
    executor: E,
    id: DoctorProfileId,
) -> Result<Option<ProfilePictureMeta>, sqlx::Error> {
    sqlx::query_as::<_, ProfilePictureMeta>(&format!(
        "SELECT {PROFILE_PICTURE_META_COLUMNS} FROM doctor_profiles WHERE id=$1 AND deleted_at IS NULL"
    ))
    .bind(id)
    .fetch_optional(executor)
    .await
}

/// Overwrites (never `COALESCE`s) every photo column, so passing `None` for
/// all of them — the "remove photo" path — genuinely clears the row rather
/// than leaving the previous value in place. Returns the number of rows
/// updated (0 means no such doctor profile exists), matching this
/// repository's existing `rows_affected()` contract.
#[allow(clippy::too_many_arguments)]
pub async fn update_profile_picture<'e, E: PgExecutor<'e>>(
    executor: E,
    id: DoctorProfileId,
    object_key: Option<&str>,
    bucket: Option<&str>,
    content_hash: Option<&str>,
    mime_type: Option<&str>,
    size_bytes: Option<i32>,
    updated_at: chrono::DateTime<chrono::Utc>,
) -> Result<u64, sqlx::Error> {
    let result = sqlx::query(
        "UPDATE doctor_profiles SET profile_picture_object_key=$2, profile_picture_bucket=$3, \
         profile_picture_content_hash=$4, profile_picture_mime_type=$5, \
         profile_picture_size_bytes=$6, profile_picture_updated_at=$7 \
         WHERE id=$1 AND deleted_at IS NULL",
    )
    .bind(id)
    .bind(object_key)
    .bind(bucket)
    .bind(content_hash)
    .bind(mime_type)
    .bind(size_bytes)
    .bind(updated_at)
    .execute(executor)
    .await?;
    Ok(result.rows_affected())
}

pub async fn find_public<'e, E: PgExecutor<'e>>(
    executor: E,
    id: DoctorProfileId,
) -> Result<Option<PublicDoctorProfile>, sqlx::Error> {
    sqlx::query_as("SELECT * FROM doctor_public_directory WHERE id=$1")
        .bind(id)
        .fetch_optional(executor)
        .await
}

pub async fn list_public<'e, E: PgExecutor<'e>>(
    executor: E,
) -> Result<Vec<PublicDoctorProfile>, sqlx::Error> {
    sqlx::query_as("SELECT * FROM doctor_public_directory ORDER BY full_name")
        .fetch_all(executor)
        .await
}

pub async fn list<'e, E: PgExecutor<'e>>(executor: E) -> Result<Vec<DoctorProfile>, sqlx::Error> {
    sqlx::query_as::<_, DoctorProfile>(
        "SELECT id, user_id, full_name, license_number, license_authority, license_country, primary_specialty, experience_years, current_hospital, qualifications, residential_address, verified_phone, is_on_duty, is_verified, professional_verification_status, professional_verification_reviewed_at, professional_verification_reviewed_by, professional_verification_note, created_at, updated_at, deleted_at \
         FROM doctor_profiles WHERE deleted_at IS NULL ORDER BY full_name",
    )
    .fetch_all(executor)
    .await
}

/// The search of the Admin's doctors directory: name, registration number,
/// specialty and hospital.
fn directory_filter() -> String {
    directory_search::matches(&[
        "full_name",
        "license_number",
        "primary_specialty",
        "current_hospital",
    ])
}

/// How many doctors there are, and how many the search leaves.
pub async fn directory_totals<'e, E: PgExecutor<'e>>(
    executor: E,
    search: &str,
) -> Result<(i64, i64), sqlx::Error> {
    sqlx::query_as(&format!(
        "WITH {} SELECT COUNT(*), COUNT(*) FILTER(WHERE {}) \
           FROM doctor_profiles WHERE deleted_at IS NULL",
        directory_search::asked(),
        directory_filter()
    ))
    .bind(search)
    .fetch_one(executor)
    .await
}

/// How many of the doctors a search leaves are listed under each letter.
pub async fn directory_letters<'e, E: PgExecutor<'e>>(
    executor: E,
    search: &str,
) -> Result<Vec<(String, i64)>, sqlx::Error> {
    sqlx::query_as(&format!(
        "WITH {} SELECT {}, COUNT(*) \
           FROM doctor_profiles WHERE deleted_at IS NULL AND {} GROUP BY 1",
        directory_search::asked(),
        directory_search::letter("full_name"),
        directory_filter()
    ))
    .bind(search)
    .fetch_all(executor)
    .await
}

/// One part of the doctors that [`list`] lists.
pub async fn directory_page<'e, E: PgExecutor<'e>>(
    executor: E,
    search: &str,
    part: &directory_search::Part,
) -> Result<Vec<DoctorProfile>, sqlx::Error> {
    let order = if part.by_name {
        directory_search::by_name("full_name")
    } else {
        "full_name, id".into()
    };
    sqlx::query_as(&format!(
        "WITH {} SELECT id, user_id, full_name, license_number, license_authority, license_country, primary_specialty, experience_years, current_hospital, qualifications, residential_address, verified_phone, is_on_duty, is_verified, professional_verification_status, professional_verification_reviewed_at, professional_verification_reviewed_by, professional_verification_note, created_at, updated_at, deleted_at \
           FROM doctor_profiles WHERE deleted_at IS NULL AND {} AND {} \
          ORDER BY {order} LIMIT $2 OFFSET $3",
        directory_search::asked(),
        directory_filter(),
        directory_search::under_letters("full_name", 4)
    ))
    .bind(search)
    .bind(part.limit)
    .bind(part.offset)
    .bind(part.names.as_ref().map(|(from, _)| from))
    .bind(part.names.as_ref().map(|(_, to)| to))
    .fetch_all(executor)
    .await
}

/// M8-G-20: scoped alternative to `list` for handlers that only need the
/// doctors actually referenced by an already-fetched, typically-small set of
/// rows (e.g. the grievances or transactions currently being displayed) —
/// mirrors the exact rationale and shape of `appointment_repo::find_by_ids`/
/// `patient_repo::find_by_ids`, which already exist for this reason.
pub async fn find_by_ids<'e, E: PgExecutor<'e>>(
    executor: E,
    ids: &[DoctorProfileId],
) -> Result<Vec<DoctorProfile>, sqlx::Error> {
    if ids.is_empty() {
        return Ok(Vec::new());
    }
    sqlx::query_as::<_, DoctorProfile>(
        "SELECT id, user_id, full_name, license_number, license_authority, license_country, primary_specialty, experience_years, current_hospital, qualifications, residential_address, verified_phone, is_on_duty, is_verified, professional_verification_status, professional_verification_reviewed_at, professional_verification_reviewed_by, professional_verification_note, created_at, updated_at, deleted_at \
         FROM doctor_profiles WHERE id = ANY($1) AND deleted_at IS NULL",
    )
    .bind(ids)
    .fetch_all(executor)
    .await
}

/// M8-G-20: scoped aggregate replacing the previous pattern in
/// `list_admin_doctors` — fetching every appointment ever created
/// (`appointment_repo::list_all`) just to count, per doctor, how many were
/// completed/video/chat via three separate `Vec::iter().filter()` passes in
/// Rust. Measured under a 10,000-appointment fixture: the old path cost
/// ~147ms just to deserialize the full table into `Appointment` structs
/// before any counting began; this single `GROUP BY` aggregate measured
/// ~2.6ms for the equivalent result (one row per doctor, not one row per
/// appointment). Lives here rather than in `appointment_repo` only because
/// `doctor_repo` already owns the doctor-keyed result shape used elsewhere
/// in this file — logically it is still a query over `appointments`.
pub async fn count_appointments_by_doctor<'e, E: PgExecutor<'e>>(
    executor: E,
    doctors: &[DoctorProfileId],
) -> Result<std::collections::HashMap<DoctorProfileId, (i64, i64, i64)>, sqlx::Error> {
    let rows: Vec<(DoctorProfileId, i64, i64, i64)> = sqlx::query_as(
        "SELECT doctor_id, \
                COUNT(*) FILTER (WHERE status = 'COMPLETED') AS completed, \
                COUNT(*) FILTER (WHERE modality = 'VIDEO') AS video, \
                COUNT(*) FILTER (WHERE modality = 'CHAT') AS chat \
           FROM appointments WHERE doctor_id = ANY($1) GROUP BY doctor_id",
    )
    .bind(doctors)
    .fetch_all(executor)
    .await?;
    Ok(rows
        .into_iter()
        .map(|(id, c, v, ch)| (id, (c, v, ch)))
        .collect())
}

pub async fn find_by_id<'e, E: PgExecutor<'e>>(
    executor: E,
    id: DoctorProfileId,
) -> Result<Option<DoctorProfile>, sqlx::Error> {
    sqlx::query_as::<_, DoctorProfile>(
        "SELECT id, user_id, full_name, license_number, license_authority, license_country, primary_specialty, experience_years, current_hospital, qualifications, residential_address, verified_phone, is_on_duty, is_verified, professional_verification_status, professional_verification_reviewed_at, professional_verification_reviewed_by, professional_verification_note, created_at, updated_at, deleted_at \
         FROM doctor_profiles WHERE id = $1 AND deleted_at IS NULL",
    )
    .bind(id)
    .fetch_optional(executor)
    .await
}

pub async fn find_by_user_id<'e, E: PgExecutor<'e>>(
    executor: E,
    user_id: UserId,
) -> Result<Option<DoctorProfile>, sqlx::Error> {
    sqlx::query_as::<_, DoctorProfile>(
        "SELECT id, user_id, full_name, license_number, license_authority, license_country, primary_specialty, experience_years, current_hospital, qualifications, residential_address, verified_phone, is_on_duty, is_verified, professional_verification_status, professional_verification_reviewed_at, professional_verification_reviewed_by, professional_verification_note, created_at, updated_at, deleted_at \
         FROM doctor_profiles WHERE user_id = $1 AND deleted_at IS NULL",
    )
    .bind(user_id)
    .fetch_optional(executor)
    .await
}

pub async fn find_by_license<'e, E: PgExecutor<'e>>(
    executor: E,
    license_number: &str,
) -> Result<Option<DoctorProfile>, sqlx::Error> {
    sqlx::query_as::<_, DoctorProfile>(
        "SELECT id, user_id, full_name, license_number, license_authority, license_country, primary_specialty, experience_years, current_hospital, qualifications, residential_address, verified_phone, is_on_duty, is_verified, professional_verification_status, professional_verification_reviewed_at, professional_verification_reviewed_by, professional_verification_note, created_at, updated_at, deleted_at \
         FROM doctor_profiles WHERE license_number = $1 AND deleted_at IS NULL",
    )
    .bind(license_number)
    .fetch_optional(executor)
    .await
}

pub async fn insert<'e, E: PgExecutor<'e>>(
    executor: E,
    doc: &DoctorProfile,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO doctor_profiles (id, user_id, full_name, license_number, license_authority, license_country, primary_specialty, experience_years, current_hospital, qualifications, residential_address, verified_phone, is_on_duty, is_verified, professional_verification_status, professional_verification_reviewed_at, professional_verification_reviewed_by, professional_verification_note, created_at, updated_at, deleted_at) \
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18,$19,$20,$21)",
    )
    .bind(doc.id)
    .bind(doc.user_id)
    .bind(&doc.full_name)
    .bind(&doc.license_number)
    .bind(&doc.license_authority)
    .bind(&doc.license_country)
    .bind(&doc.primary_specialty)
    .bind(doc.experience_years)
    .bind(&doc.current_hospital)
    .bind(&doc.qualifications)
    .bind(&doc.residential_address)
    .bind(&doc.verified_phone)
    .bind(doc.is_on_duty)
    .bind(doc.is_professionally_verified())
    .bind(doc.professional_verification_status)
    .bind(doc.professional_verification_reviewed_at)
    .bind(doc.professional_verification_reviewed_by)
    .bind(&doc.professional_verification_note)
    .bind(doc.created_at)
    .bind(doc.updated_at)
    .bind(doc.deleted_at)
    .execute(executor)
    .await?;
    Ok(())
}

/// The database condition serializes competing reviews: exactly one request
/// consumes PENDING, and no repeated/opposite terminal review can mutate it.
pub async fn review_professional_registration<'e, E: PgExecutor<'e>>(
    executor: E,
    id: DoctorProfileId,
    status: ProfessionalVerificationStatus,
    reviewer: UserId,
    note: Option<&str>,
) -> Result<bool, sqlx::Error> {
    let result = sqlx::query(
        "UPDATE doctor_profiles SET professional_verification_status=$2, professional_verification_reviewed_at=NOW(), professional_verification_reviewed_by=$3, professional_verification_note=$4, updated_at=NOW() WHERE id=$1 AND deleted_at IS NULL AND professional_verification_status='PENDING' AND $2 IN ('VERIFIED','REJECTED')",
    )
    .bind(id).bind(status).bind(reviewer).bind(note).execute(executor).await?;
    Ok(result.rows_affected() == 1)
}

/// h22 remediation: the only reachable VERIFIED->REVOKED transition. Reuses
/// reviewed_at/reviewed_by/note for the revocation actor/timestamp/reason,
/// mirroring review_professional_registration's shape. The database
/// condition serializes competing revocations the same way: exactly one
/// request consumes VERIFIED.
pub async fn revoke_professional_registration<'e, E: PgExecutor<'e>>(
    executor: E,
    id: DoctorProfileId,
    reviewer: UserId,
    reason: &str,
) -> Result<bool, sqlx::Error> {
    let result = sqlx::query(
        "UPDATE doctor_profiles SET professional_verification_status='REVOKED', professional_verification_reviewed_at=NOW(), professional_verification_reviewed_by=$2, professional_verification_note=$3, updated_at=NOW() WHERE id=$1 AND deleted_at IS NULL AND professional_verification_status='VERIFIED'",
    )
    .bind(id).bind(reviewer).bind(reason).execute(executor).await?;
    Ok(result.rows_affected() == 1)
}

/// The way back from a withdrawal: REVOKED->VERIFIED, with the Admin and the
/// reason in the same columns as every other decision. Two Admins at once:
/// exactly one request consumes REVOKED.
pub async fn reinstate_professional_registration<'e, E: PgExecutor<'e>>(
    executor: E,
    id: DoctorProfileId,
    reviewer: UserId,
    reason: &str,
) -> Result<bool, sqlx::Error> {
    let result = sqlx::query(
        "UPDATE doctor_profiles SET professional_verification_status='VERIFIED', professional_verification_reviewed_at=NOW(), professional_verification_reviewed_by=$2, professional_verification_note=$3, updated_at=NOW() WHERE id=$1 AND deleted_at IS NULL AND professional_verification_status='REVOKED'",
    )
    .bind(id).bind(reviewer).bind(reason).execute(executor).await?;
    Ok(result.rows_affected() == 1)
}

/// A booked consultation that has not happened yet.
#[derive(Debug, serde::Serialize, sqlx::FromRow)]
pub struct OpenBooking {
    pub appointment_id: Uuid,
    pub appointment_number: String,
    pub patient_id: Uuid,
    pub patient_name: String,
    pub doctor_name: String,
    pub modality: String,
    pub status: String,
    pub start_time: chrono::DateTime<chrono::Utc>,
    pub end_time: chrono::DateTime<chrono::Utc>,
}

/// The patients still waiting for this doctor, soonest first. A withdrawal
/// leaves their bookings as they are (product owner, 2026-12-27), so an Admin
/// needs to see who to contact.
pub async fn list_open_bookings<'e, E: PgExecutor<'e>>(
    executor: E,
    id: DoctorProfileId,
    after_mins: i64,
) -> Result<Vec<OpenBooking>, sqlx::Error> {
    open_bookings(executor, "a.doctor_id", id.into_inner(), after_mins).await
}

/// The bookings of an account and its family, soonest first: the Doctors who
/// would wait for someone whose account is switched off.
pub async fn list_open_bookings_of_account<'e, E: PgExecutor<'e>>(
    executor: E,
    id: UserId,
    after_mins: i64,
) -> Result<Vec<OpenBooking>, sqlx::Error> {
    let owner = "COALESCE(p.user_id, g.user_id)";
    open_bookings(executor, owner, id.into_inner(), after_mins).await
}

/// `whose` is the column that must equal `id`. A booking whose time passed is
/// not open (`join_window::lapsed_sql`); `after_mins` is that window.
async fn open_bookings<'e, E: PgExecutor<'e>>(
    executor: E,
    whose: &'static str,
    id: Uuid,
    after_mins: i64,
) -> Result<Vec<OpenBooking>, sqlx::Error> {
    let lapsed = crate::domain::join_window::lapsed_sql("$2");
    sqlx::query_as::<_, OpenBooking>(&format!(
        "SELECT a.id AS appointment_id, a.appointment_number, a.patient_id, \
                p.full_name AS patient_name, d.full_name AS doctor_name, \
                a.modality::text AS modality, a.status::text AS status, \
                s.start_time, s.end_time \
           FROM appointments a \
           JOIN doctor_schedule_slots s ON s.id = a.slot_id \
           JOIN doctor_profiles d ON d.id = a.doctor_id \
           JOIN patient_profiles p ON p.id = a.patient_id \
           LEFT JOIN patient_profiles g ON g.id = p.guardian_patient_id \
           LEFT JOIN chat_conversations c ON c.appointment_id = a.id \
          WHERE {whose} = $1 \
            AND a.status::text IN ('CONFIRMED','WAITING','IN_CONSULTATION') \
            AND NOT {lapsed} \
          ORDER BY s.start_time, a.id"
    ))
    .bind(id)
    .bind(after_mins)
    .fetch_all(executor)
    .await
}

pub async fn list_pending_verifications<'e, E: PgExecutor<'e>>(
    executor: E,
) -> Result<Vec<DoctorProfile>, sqlx::Error> {
    sqlx::query_as::<_, DoctorProfile>(
        "SELECT * FROM doctor_profiles WHERE professional_verification_status='PENDING' AND deleted_at IS NULL ORDER BY created_at, id",
    ).fetch_all(executor).await
}

// ---- Schedule slots ----

/// `review` is the caller's group (services::play_review): a doctor in the
/// other group has no open slots for them.
pub async fn list_slots_for_doctor<'e, E: PgExecutor<'e>>(
    executor: E,
    doctor_id: DoctorProfileId,
    review: bool,
) -> Result<Vec<ScheduleSlot>, sqlx::Error> {
    sqlx::query_as::<_, ScheduleSlot>(
        "SELECT id, doctor_id, start_time, end_time, status, created_at FROM doctor_schedule_slots WHERE doctor_id = $1 AND status = 'AVAILABLE' AND start_time > clock_timestamp() AND EXISTS (SELECT 1 FROM doctor_public_directory d WHERE d.id=$1 AND d.professional_verification_status='VERIFIED' AND d.review_account=$2) ORDER BY start_time",
    )
    .bind(doctor_id)
    .bind(review)
    .fetch_all(executor)
    .await
}

/// One slot as the Admin's schedule shows it.
#[derive(Debug, serde::Serialize, sqlx::FromRow)]
pub struct AdminSlot {
    pub id: Uuid,
    pub doctor_id: DoctorProfileId,
    pub doctor_name: String,
    pub start_time: chrono::DateTime<chrono::Utc>,
    pub end_time: chrono::DateTime<chrono::Utc>,
    pub status: SlotStatus,
    pub created_at: chrono::DateTime<chrono::Utc>,
}

/// More slots than this do not fit one page of the Admin's schedule.
const ADMIN_SLOTS_MAX: i64 = 20_000;

/// Slots starting at or after `from` and before `to` (`None`: without end).
pub async fn list_admin_slots<'e, E: PgExecutor<'e>>(
    executor: E,
    from: chrono::DateTime<chrono::Utc>,
    to: Option<chrono::DateTime<chrono::Utc>>,
) -> Result<Vec<AdminSlot>, sqlx::Error> {
    sqlx::query_as(
        "SELECT s.id, s.doctor_id, COALESCE(d.full_name, 'Doctor') AS doctor_name, \
                s.start_time, s.end_time, s.status, s.created_at \
         FROM doctor_schedule_slots s \
         LEFT JOIN doctor_profiles d ON d.id = s.doctor_id AND d.deleted_at IS NULL \
         WHERE s.start_time >= $1 AND ($2::timestamptz IS NULL OR s.start_time < $2) \
         ORDER BY s.start_time LIMIT $3",
    )
    .bind(from)
    .bind(to)
    .bind(ADMIN_SLOTS_MAX)
    .fetch_all(executor)
    .await
}

pub async fn find_slot<'e, E: PgExecutor<'e>>(
    executor: E,
    slot_id: Uuid,
) -> Result<Option<ScheduleSlot>, sqlx::Error> {
    sqlx::query_as::<_, ScheduleSlot>(
        "SELECT id, doctor_id, start_time, end_time, status, created_at FROM doctor_schedule_slots WHERE id = $1",
    )
    .bind(slot_id)
    .fetch_optional(executor)
    .await
}

/// Locks the row (`FOR UPDATE`) and atomically books it (AVAILABLE -> BOOKED)
/// if it still starts in the future. Must be called within a transaction.
/// Returns whether this caller got the slot.
pub async fn try_lock_slot(
    tx: &mut sqlx::Transaction<'_, sqlx::Postgres>,
    slot_id: Uuid,
    doctor_id: DoctorProfileId,
) -> Result<bool, sqlx::Error> {
    let row = sqlx::query_as::<_, ScheduleSlot>(
        "SELECT id, doctor_id, start_time, end_time, status, created_at FROM doctor_schedule_slots WHERE id = $1 FOR UPDATE",
    )
    .bind(slot_id)
    .fetch_optional(&mut **tx)
    .await?;

    let Some(slot) = row else { return Ok(false) };
    if slot.doctor_id != doctor_id || slot.status != SlotStatus::Available {
        return Ok(false);
    }

    // Check the wall clock after acquiring the row lock: a transaction may have
    // waited across the start time, so its transaction-start NOW() is stale.
    let result = sqlx::query("UPDATE doctor_schedule_slots SET status = 'BOOKED' WHERE id = $1 AND start_time > clock_timestamp()")
        .bind(slot_id)
        .execute(&mut **tx)
        .await?;
    Ok(result.rows_affected() == 1)
}

/// Compare-and-set under PostgreSQL's row lock: races with patient booking
/// have exactly one winner. Explicit ownership complements the existing RLS.
pub async fn set_own_slot_blocked<'e, E: PgExecutor<'e>>(
    executor: E,
    slot_id: Uuid,
    doctor_id: DoctorProfileId,
    blocked: bool,
) -> Result<bool, sqlx::Error> {
    let (from, to) = if blocked {
        (SlotStatus::Available, SlotStatus::Blocked)
    } else {
        (SlotStatus::Blocked, SlotStatus::Available)
    };
    let result = sqlx::query(
        "UPDATE doctor_schedule_slots SET status=$3 WHERE id=$1 AND doctor_id=$2 AND status=$4",
    )
    .bind(slot_id)
    .bind(doctor_id)
    .bind(to)
    .bind(from)
    .execute(executor)
    .await?;
    Ok(result.rows_affected() == 1)
}

pub async fn set_slot_status<'e, E: PgExecutor<'e>>(
    executor: E,
    slot_id: Uuid,
    status: SlotStatus,
) -> Result<(), sqlx::Error> {
    sqlx::query("UPDATE doctor_schedule_slots SET status = $2 WHERE id = $1")
        .bind(slot_id)
        .bind(status)
        .execute(executor)
        .await?;
    Ok(())
}

pub async fn insert_slot<'e, E: PgExecutor<'e>>(
    executor: E,
    slot: &ScheduleSlot,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO doctor_schedule_slots (id, doctor_id, start_time, end_time, status, created_at) VALUES ($1,$2,$3,$4,$5,$6)",
    )
    .bind(slot.id)
    .bind(slot.doctor_id)
    .bind(slot.start_time)
    .bind(slot.end_time)
    .bind(slot.status)
    .bind(slot.created_at)
    .execute(executor)
    .await?;
    Ok(())
}

/// Doctor encounter queue/schedule/history rows (`GET /doctor/appointments`).
///
/// Moved here verbatim from the handler with ONE change: every `clock_timestamp()` is
/// now the bound `$7` (`as_of`), so "today in Africa/Nairobi" can be evaluated at a
/// chosen instant. Production passes `Utc::now()`; semantics are unchanged:
/// * `view=upcoming`  — IN_CONSULTATION work, then *today's* (Nairobi calendar day)
///   remaining actionable consultations; terminal records and tomorrow's are absent.
///   A video visit stays until its room closes, `$8` minutes after the slot ends
///   (`domain::join_window`), so a doctor who is late can still start it, also past
///   midnight. Visits still on time come before those (2027-01-01).
/// * `view=schedule`  — CONFIRMED/WAITING on a later Nairobi calendar day.
/// * `view=history`   — terminal/elapsed encounters.
/// * `view=all`       — everything (the master Schedule data source).
///
/// See docs/archive/DOCTOR_QUEUE_AND_HISTORY_VERIFICATION.md.
#[allow(clippy::too_many_arguments)]
pub async fn list_appointments_as_of<'e, E: PgExecutor<'e>>(
    executor: E,
    doctor_profile_id: DoctorProfileId,
    user_id: UserId,
    status: Option<String>,
    view: String,
    limit: i64,
    offset: i64,
    as_of: chrono::DateTime<chrono::Utc>,
    window_after_mins: i64,
) -> Result<Vec<sqlx::postgres::PgRow>, sqlx::Error> {
    sqlx::query(&format!(r#"
      WITH encounters AS (
        SELECT a.id,a.appointment_number,a.patient_id,a.doctor_id,a.slot_id,
          a.modality::text AS modality,a.status::text AS status,
          a.clinical_outcome,a.completed_at,a.created_at,a.updated_at,a.missed_at,
          s.start_time,s.end_time,c.id AS conversation_id,c.is_locked AS chat_locked,c.expires_at AS chat_expires_at,
          cs.status::text AS consultation_session_status,cs.recovery_state AS consultation_recovery_state,
          cs.empty_room_deadline,cs.patient_present,cs.doctor_present,cs.ended_at AS session_ended_at,
          s.start_time-INTERVAL '15 minutes' AS history_access_from,
          CASE WHEN a.status='COMPLETED' THEN COALESCE(cs.ended_at,a.completed_at)+INTERVAL '24 hours' END AS history_access_until,
          CASE WHEN a.status='COMPLETED' AND (COALESCE(cs.ended_at,a.completed_at) IS NULL OR $7::timestamptz>=COALESCE(cs.ended_at,a.completed_at)+INTERVAL '24 hours') THEN 'DONE' ELSE a.status::text END AS doctor_lifecycle,
          (a.status='IN_CONSULTATION' OR (
            a.status IN ('CONFIRMED','WAITING')
            AND (s.start_time AT TIME ZONE 'Africa/Nairobi')::date<=($7::timestamptz AT TIME ZONE 'Africa/Nairobi')::date
            AND ((a.modality='VIDEO' AND s.end_time+make_interval(mins => $8::int)>=$7::timestamptz) OR
              (a.modality='CHAT' AND COALESCE(NOT c.is_locked AND c.expires_at>$7::timestamptz,false)))
          )) AS queue_actionable
        FROM appointments a JOIN doctor_schedule_slots s ON s.id=a.slot_id
        LEFT JOIN consultation_sessions cs ON cs.appointment_id=a.id
        LEFT JOIN chat_conversations c ON c.appointment_id=a.id
        WHERE a.doctor_id=$1 AND ($4::text IS NULL OR a.status::text=$4)
      ),
      paginated AS (
        SELECT * FROM encounters WHERE
          ($6::text<>'upcoming' OR queue_actionable)
          AND ($6::text<>'schedule' OR (status IN ('CONFIRMED','WAITING') AND
            (start_time AT TIME ZONE 'Africa/Nairobi')::date>($7::timestamptz AT TIME ZONE 'Africa/Nairobi')::date))
          AND ($6::text<>'history' OR status IN ('COMPLETED','CANCELLED','EXPIRED','PREMATURE_TERMINATION','DISPUTED') OR
            (NOT queue_actionable AND (end_time<=$7::timestamptz OR (modality='CHAT' AND (chat_locked OR chat_expires_at<=$7::timestamptz)))))
        ORDER BY CASE WHEN status='IN_CONSULTATION' THEN 0 WHEN queue_actionable AND end_time>$7::timestamptz THEN 1
            WHEN queue_actionable THEN 2
            WHEN status IN ('CONFIRMED','WAITING') AND start_time>$7::timestamptz THEN 3 ELSE 4 END,
          CASE WHEN queue_actionable OR (status IN ('CONFIRMED','WAITING') AND start_time>$7::timestamptz) THEN start_time END ASC,
          CASE WHEN NOT queue_actionable AND NOT(status IN ('CONFIRMED','WAITING') AND start_time>$7::timestamptz) THEN start_time END DESC,id ASC
        LIMIT $2 OFFSET $3
      )
      SELECT paginated.*,
        doctor_history_context_allowed(paginated.id,$5) AS history_access_active,
        COALESCE(p.full_name,doctor_encounter_patient_name(paginated.id),'Patient') AS patient_display_name,
        -- Age and sex come only from the RLS-visible patient row (the same row that
        -- supplies the name); outside that visibility they are NULL, never inferred.
        date_part('year',age(($7::timestamptz AT TIME ZONE 'Africa/Nairobi')::date,p.date_of_birth))::int AS patient_age,
        p.gender::text AS patient_sex,
        -- Prescription rule facts (prescription_service::rx_facts_columns).
        {rx_facts}
      FROM paginated LEFT JOIN patient_profiles p ON p.id=paginated.patient_id
    "#, rx_facts = crate::services::prescription_service::rx_facts_columns("paginated.id", "$5")))
        .bind(doctor_profile_id)
        .bind(limit)
        .bind(offset)
        .bind(status)
        .bind(user_id)
        .bind(view)
        .bind(as_of)
        .bind(window_after_mins)
        .fetch_all(executor)
        .await
}
