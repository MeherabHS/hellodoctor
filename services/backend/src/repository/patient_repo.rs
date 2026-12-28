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

/// What the Admin's patient directory is asked for.
#[derive(Debug, Default)]
pub struct PatientDirectoryFilter {
    /// Words of a name or a patient ID, in any order; every one has to match.
    pub search: String,
    pub gender: Option<Gender>,
    pub age_from: Option<i32>,
    pub age_to: Option<i32>,
    /// `active` (a visit in the last 30 days), `inactive` or `none` (no visit yet).
    pub activity: Option<String>,
}

/// The numbers above the directory (all patients, whatever is searched for)
/// and how many patients the search and the filters leave.
#[derive(Debug, serde::Serialize, sqlx::FromRow)]
pub struct PatientDirectoryTotals {
    pub patients: i64,
    pub active: i64,
    pub video: i64,
    pub chat: i64,
    pub genders: Vec<String>,
    pub matching: i64,
}

/// `people`: every patient with their visits. `asked`: the words searched for.
/// Letters are compared without case and accents; a name also without its
/// spaces, an ID also as shown on the page ("#PT-1A2B3").
const PATIENT_DIRECTORY: &str = "WITH asked AS ( \
         SELECT regexp_split_to_array(btrim(regexp_replace(lower(regexp_replace( \
                    normalize($1::text, NFKD), '[\\u0300-\\u036f]', '', 'g')), '[^a-z0-9]+', ' ', 'g')), ' ') AS words), \
     people AS ( \
         SELECT p.id, p.user_id, p.full_name, p.date_of_birth, p.gender, p.created_at, \
                COALESCE(a.total, 0) AS consultations_count, \
                COALESCE(a.video, 0) AS video_count, COALESCE(a.chat, 0) AS chat_count, \
                a.newest AS last_consult_at, \
                CASE WHEN a.newest IS NULL THEN 'none' \
                     WHEN a.newest >= now() - INTERVAL '30 days' THEN 'active' \
                     ELSE 'inactive' END AS activity \
           FROM patient_profiles p \
           LEFT JOIN (SELECT patient_id, COUNT(*) AS total, \
                             COUNT(*) FILTER(WHERE modality='VIDEO') AS video, \
                             COUNT(*) FILTER(WHERE modality='CHAT') AS chat, \
                             MAX(created_at) AS newest \
                        FROM appointments GROUP BY patient_id) a ON a.patient_id = p.id)";

const PATIENT_DIRECTORY_FILTER: &str = "($2::gender_enum IS NULL OR gender = $2) \
     AND ($3::int IS NULL OR date_part('year', age(CURRENT_DATE, date_of_birth)) >= $3) \
     AND ($4::int IS NULL OR date_part('year', age(CURRENT_DATE, date_of_birth)) <= $4) \
     AND ($5::text IS NULL OR activity = $5) \
     AND (btrim($1::text) = '' OR NOT EXISTS ( \
         SELECT 1 \
           FROM (SELECT regexp_replace(lower(regexp_replace( \
                            normalize(full_name, NFKD), '[\\u0300-\\u036f]', '', 'g')), '[^a-z0-9]+', ' ', 'g') AS name, \
                        replace(id::text, '-', '') AS plain_id) t, \
                unnest((SELECT words FROM asked)) w \
          WHERE strpos(concat_ws(' ', t.name, replace(t.name, ' ', ''), 'pt' || t.plain_id), w) = 0))";

pub async fn directory_totals<'e, E: PgExecutor<'e>>(
    executor: E,
    filter: &PatientDirectoryFilter,
) -> Result<PatientDirectoryTotals, sqlx::Error> {
    sqlx::query_as(&format!(
        "{PATIENT_DIRECTORY} \
         SELECT COUNT(*) AS patients, COUNT(*) FILTER(WHERE activity = 'active') AS active, \
                COALESCE(SUM(video_count), 0)::bigint AS video, \
                COALESCE(SUM(chat_count), 0)::bigint AS chat, \
                COALESCE(ARRAY_AGG(DISTINCT gender::text), '{{}}') AS genders, \
                COUNT(*) FILTER(WHERE {PATIENT_DIRECTORY_FILTER}) AS matching \
           FROM people"
    ))
    .bind(&filter.search)
    .bind(filter.gender)
    .bind(filter.age_from)
    .bind(filter.age_to)
    .bind(filter.activity.as_deref())
    .fetch_one(executor)
    .await
}

/// One page, the patients with the newest visit first.
pub async fn directory_page<'e, E: PgExecutor<'e>>(
    executor: E,
    filter: &PatientDirectoryFilter,
    limit: i64,
    offset: i64,
) -> Result<Vec<AdminPatient>, sqlx::Error> {
    sqlx::query_as(&format!(
        "{PATIENT_DIRECTORY} \
         SELECT id, user_id, full_name, date_of_birth, gender, consultations_count, video_count, \
                chat_count, last_consult_at, created_at \
           FROM people WHERE {PATIENT_DIRECTORY_FILTER} \
          ORDER BY last_consult_at DESC NULLS LAST, lower(full_name), id LIMIT $6 OFFSET $7"
    ))
    .bind(&filter.search)
    .bind(filter.gender)
    .bind(filter.age_from)
    .bind(filter.age_to)
    .bind(filter.activity.as_deref())
    .bind(limit)
    .bind(offset)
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

/// Every patient at once: only for an Admin website from before
/// [`directory_page`]. Can go one release later.
pub async fn list_for_admin<'e, E: PgExecutor<'e>>(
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
         ORDER BY p.created_at DESC",
    )
    .fetch_all(executor)
    .await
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

/// Self-registration insert: the profile plus the residential address the
/// patient gave at sign-up. A single INSERT, because the auth worker that
/// runs registration may insert patient profiles but not update them.
pub async fn insert_with_address<'e, E: PgExecutor<'e>>(
    executor: E,
    p: &PatientProfile,
    residential_address: &str,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO patient_profiles (id, user_id, full_name, date_of_birth, gender, blood_group, weight_kg, emergency_contact_phone, emergency_contact_relation, guardian_patient_id, relationship, created_at, updated_at, residential_address) \
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14)",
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
    .execute(executor)
    .await?;
    Ok(())
}

/// The patient's own residential address (sensitive; self and own data
/// export only). `None` for accounts created before it was collected.
pub async fn find_residential_address<'e, E: PgExecutor<'e>>(
    executor: E,
    id: PatientProfileId,
) -> Result<Option<String>, sqlx::Error> {
    let row: Option<Option<String>> =
        sqlx::query_scalar("SELECT residential_address FROM patient_profiles WHERE id = $1")
            .bind(id)
            .fetch_optional(executor)
            .await?;
    Ok(row.flatten())
}

pub async fn update_residential_address<'e, E: PgExecutor<'e>>(
    executor: E,
    id: PatientProfileId,
    residential_address: &str,
) -> Result<u64, sqlx::Error> {
    Ok(sqlx::query(
        "UPDATE patient_profiles SET residential_address = $2, updated_at = clock_timestamp() WHERE id = $1",
    )
    .bind(id)
    .bind(residential_address)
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
