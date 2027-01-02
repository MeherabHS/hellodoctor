// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::domain::ids::{PatientProfileId, UserId};
use crate::domain::models::{Gender, PatientProfile};
use bigdecimal::BigDecimal;
use chrono::{DateTime, NaiveDate, Utc};
use sqlx::PgExecutor;

const PATIENT_PROFILE_COLUMNS: &str = "id, user_id, full_name, date_of_birth, gender, blood_group, weight_kg, emergency_contact_phone, emergency_contact_relation, guardian_patient_id, relationship, created_at, updated_at";

/// See `doctor_repo::ProfilePictureMeta`'s doc comment — same rationale for
/// keeping this a separate, narrowly-queried struct rather than new fields
/// on `PatientProfile` itself.
pub type ProfilePictureMeta = crate::repository::doctor_repo::ProfilePictureMeta;

const PROFILE_PICTURE_META_COLUMNS: &str = "profile_picture_object_key AS object_key, profile_picture_bucket AS bucket, profile_picture_content_hash AS content_hash, profile_picture_mime_type AS mime_type, profile_picture_size_bytes AS size_bytes, profile_picture_updated_at AS updated_at";

pub async fn find_profile_picture<'e, E: PgExecutor<'e>>(
    executor: E,
    id: PatientProfileId,
) -> Result<Option<ProfilePictureMeta>, sqlx::Error> {
    sqlx::query_as::<_, ProfilePictureMeta>(&format!(
        "SELECT {PROFILE_PICTURE_META_COLUMNS} FROM patient_profiles WHERE id=$1"
    ))
    .bind(id)
    .fetch_optional(executor)
    .await
}

/// Overwrites (never `COALESCE`s) every photo column — see
/// `doctor_repo::update_profile_picture`'s identical rationale.
#[allow(clippy::too_many_arguments)]
pub async fn update_profile_picture<'e, E: PgExecutor<'e>>(
    executor: E,
    id: PatientProfileId,
    object_key: Option<&str>,
    bucket: Option<&str>,
    content_hash: Option<&str>,
    mime_type: Option<&str>,
    size_bytes: Option<i32>,
    updated_at: DateTime<Utc>,
) -> Result<u64, sqlx::Error> {
    let result = sqlx::query(
        "UPDATE patient_profiles SET profile_picture_object_key=$2, profile_picture_bucket=$3, \
         profile_picture_content_hash=$4, profile_picture_mime_type=$5, \
         profile_picture_size_bytes=$6, profile_picture_updated_at=$7 \
         WHERE id=$1",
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

/// Every patient with their visits, the newest visit first. Read once for all
/// Admins who look (`shared_lists::patients`).
pub async fn directory<'e, E: PgExecutor<'e>>(
    executor: E,
) -> Result<Vec<AdminPatient>, sqlx::Error> {
    sqlx::query_as(
        "SELECT p.id, p.user_id, p.full_name, p.date_of_birth, p.gender, p.created_at, \
                COALESCE(a.total, 0) AS consultations_count, \
                COALESCE(a.video, 0) AS video_count, COALESCE(a.chat, 0) AS chat_count, \
                a.newest AS last_consult_at \
           FROM patient_profiles p \
           LEFT JOIN (SELECT patient_id, COUNT(*) AS total, \
                             COUNT(*) FILTER(WHERE modality='VIDEO') AS video, \
                             COUNT(*) FILTER(WHERE modality='CHAT') AS chat, \
                             MAX(created_at) AS newest \
                        FROM appointments GROUP BY patient_id) a ON a.patient_id = p.id \
          ORDER BY a.newest DESC NULLS LAST, lower(p.full_name), p.id",
    )
    .fetch_all(executor)
    .await
}

/// One row of the Admin's patient directory. Admins see no medical facts, so
/// none are read here; the phone and the rest of the profile are not either.
#[derive(Debug, serde::Serialize, sqlx::FromRow)]
pub struct AdminPatient {
    pub id: PatientProfileId,
    pub user_id: Option<UserId>,
    pub full_name: String,
    pub date_of_birth: NaiveDate,
    pub gender: Gender,
    pub consultations_count: i64,
    pub video_count: i64,
    pub chat_count: i64,
    pub last_consult_at: Option<DateTime<Utc>>,
    pub created_at: DateTime<Utc>,
}

pub async fn find_by_id<'e, E: PgExecutor<'e>>(
    executor: E,
    id: PatientProfileId,
) -> Result<Option<PatientProfile>, sqlx::Error> {
    sqlx::query_as::<_, PatientProfile>(&format!(
        "SELECT {PATIENT_PROFILE_COLUMNS} FROM patient_profiles WHERE id = $1"
    ))
    .bind(id)
    .fetch_optional(executor)
    .await
}

/// Scoped alternative to `list` — see appointment_repo::find_by_ids's doc
/// comment for why an unconditional whole-table fetch is the wrong default
/// for a handler that only needs a small, known set of patients.
pub async fn find_by_ids<'e, E: PgExecutor<'e>>(
    executor: E,
    ids: &[PatientProfileId],
) -> Result<Vec<PatientProfile>, sqlx::Error> {
    if ids.is_empty() {
        return Ok(Vec::new());
    }
    sqlx::query_as::<_, PatientProfile>(&format!(
        "SELECT {PATIENT_PROFILE_COLUMNS} FROM patient_profiles WHERE id = ANY($1)"
    ))
    .bind(ids)
    .fetch_all(executor)
    .await
}

pub async fn find_by_user_id<'e, E: PgExecutor<'e>>(
    executor: E,
    user_id: UserId,
) -> Result<Option<PatientProfile>, sqlx::Error> {
    sqlx::query_as::<_, PatientProfile>(&format!(
        "SELECT {PATIENT_PROFILE_COLUMNS} FROM patient_profiles WHERE user_id = $1"
    ))
    .bind(user_id)
    .fetch_optional(executor)
    .await
}

/// Existence-only check — deliberately queries only `user_id` (present since
/// the very first migration, `20261001000001_initial_schema`), never the
/// full column set. `auth_service::verify_otp_and_login`'s existing-user
/// branch only ever needs a yes/no answer here (to decide whether to insert
/// the first-login placeholder row), so this stays correct regardless of
/// which later columns a future migration adds to `patient_profiles` —
/// unlike `find_by_user_id`, which intentionally reads the full current
/// shape and is right to break loudly if that shape and the running
/// binary's expectations ever disagree.
pub async fn exists_for_user_id<'e, E: PgExecutor<'e>>(
    executor: E,
    user_id: UserId,
) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM patient_profiles WHERE user_id = $1)")
        .bind(user_id)
        .fetch_one(executor)
        .await
}

/// A guardian's own self profile plus every dependent profile they guardian
/// — the "family of 10, one device" profile-switcher list
/// (`GET /patients/me/profiles`). `self_id` is the caller's own already-
/// resolved self-profile id; RLS independently re-enforces this same scope,
/// this query is just the efficient shape (one role, ordered self-first).
pub async fn list_for_guardian<'e, E: PgExecutor<'e>>(
    executor: E,
    self_id: PatientProfileId,
) -> Result<Vec<PatientProfile>, sqlx::Error> {
    sqlx::query_as::<_, PatientProfile>(&format!(
        "SELECT {PATIENT_PROFILE_COLUMNS} FROM patient_profiles \
         WHERE id = $1 OR guardian_patient_id = $1 \
         ORDER BY (guardian_patient_id IS NOT NULL), created_at"
    ))
    .bind(self_id)
    .fetch_all(executor)
    .await
}

pub async fn insert<'e, E: PgExecutor<'e>>(
    executor: E,
    p: &PatientProfile,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO patient_profiles (id, user_id, full_name, date_of_birth, gender, blood_group, weight_kg, emergency_contact_phone, emergency_contact_relation, guardian_patient_id, relationship, created_at, updated_at) \
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13)",
    )
    .bind(p.id)
    .bind(p.user_id)
    .bind(&p.full_name)
    .bind(p.date_of_birth)
    .bind(p.gender)
    .bind(&p.blood_group)
    .bind(&p.weight_kg)
    .bind(&p.emergency_contact_phone)
    .bind(&p.emergency_contact_relation)
    .bind(p.guardian_patient_id)
    .bind(&p.relationship)
    .bind(p.created_at)
    .bind(p.updated_at)
    .execute(executor)
    .await?;
    Ok(())
}

/// Self-registration insert: the profile plus the residential address and the
/// county the patient gave at sign-up. A single INSERT, because the auth worker that
/// runs registration may insert patient profiles but not update them.
pub async fn insert_with_home<'e, E: PgExecutor<'e>>(
    executor: E,
    p: &PatientProfile,
    residential_address: &str,
    county: Option<&str>,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO patient_profiles (id, user_id, full_name, date_of_birth, gender, blood_group, weight_kg, emergency_contact_phone, emergency_contact_relation, guardian_patient_id, relationship, created_at, updated_at, residential_address, county) \
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15)",
    )
    .bind(p.id)
    .bind(p.user_id)
    .bind(&p.full_name)
    .bind(p.date_of_birth)
    .bind(p.gender)
    .bind(&p.blood_group)
    .bind(&p.weight_kg)
    .bind(&p.emergency_contact_phone)
    .bind(&p.emergency_contact_relation)
    .bind(p.guardian_patient_id)
    .bind(&p.relationship)
    .bind(p.created_at)
    .bind(p.updated_at)
    .bind(residential_address)
    .bind(county)
    .execute(executor)
    .await?;
    Ok(())
}

/// The patient's own residential address and county (sensitive; self and own
/// data export only). `None` for accounts created before they were collected.
pub async fn find_home<'e, E: PgExecutor<'e>>(
    executor: E,
    id: PatientProfileId,
) -> Result<(Option<String>, Option<String>), sqlx::Error> {
    sqlx::query_as("SELECT residential_address, county FROM patient_profiles WHERE id = $1")
        .bind(id)
        .fetch_one(executor)
        .await
}

/// What is `None` stays as it is.
pub async fn update_home<'e, E: PgExecutor<'e>>(
    executor: E,
    id: PatientProfileId,
    residential_address: Option<&str>,
    county: Option<&str>,
) -> Result<u64, sqlx::Error> {
    Ok(sqlx::query(
        "UPDATE patient_profiles SET residential_address = COALESCE($2, residential_address), \
                county = COALESCE($3, county), updated_at = clock_timestamp() WHERE id = $1",
    )
    .bind(id)
    .bind(residential_address)
    .bind(county)
    .execute(executor)
    .await?
    .rows_affected())
}

/// Partial update — every field is `Option`; `None` leaves the existing
/// column value unchanged (`COALESCE`), unless its column is named in
/// `clear`, which sets it to NULL (bug audit F9; the handler allows only the
/// optional columns). Matching
/// `doctor_handlers::update_own_profile`'s single-field precedent, extended
/// to this profile's full set of patient-editable columns. Returns the
/// number of rows actually updated (0 means no profile with this `id`
/// exists), the same "let the caller turn a non-1 count into 404" contract
/// `doctor_repo`'s own profile update follows.
#[allow(clippy::too_many_arguments)]
pub async fn update<'e, E: PgExecutor<'e>>(
    executor: E,
    id: PatientProfileId,
    full_name: Option<String>,
    date_of_birth: Option<NaiveDate>,
    gender: Option<Gender>,
    blood_group: Option<String>,
    weight_kg: Option<BigDecimal>,
    emergency_contact_phone: Option<String>,
    emergency_contact_relation: Option<String>,
    relationship: Option<String>,
    clear: &[String],
    updated_at: DateTime<Utc>,
) -> Result<u64, sqlx::Error> {
    let result = sqlx::query(
        "UPDATE patient_profiles SET \
         full_name = COALESCE($2, full_name), \
         date_of_birth = COALESCE($3, date_of_birth), \
         gender = COALESCE($4, gender), \
         blood_group = CASE WHEN 'blood_group' = ANY($11) THEN NULL \
         ELSE COALESCE($5, blood_group) END, \
         weight_kg = CASE WHEN 'weight_kg' = ANY($11) THEN NULL \
         ELSE COALESCE($6, weight_kg) END, \
         emergency_contact_phone = CASE WHEN 'emergency_contact_phone' = ANY($11) THEN NULL \
         ELSE COALESCE($7, emergency_contact_phone) END, \
         emergency_contact_relation = \
         CASE WHEN 'emergency_contact_relation' = ANY($11) THEN NULL \
         ELSE COALESCE($8, emergency_contact_relation) END, \
         relationship = COALESCE($9, relationship), \
         updated_at = $10 \
         WHERE id = $1",
    )
    .bind(id)
    .bind(full_name)
    .bind(date_of_birth)
    .bind(gender)
    .bind(blood_group)
    .bind(weight_kg)
    .bind(emergency_contact_phone)
    .bind(emergency_contact_relation)
    .bind(relationship)
    .bind(updated_at)
    .bind(clear)
    .execute(executor)
    .await?;
    Ok(result.rows_affected())
}
