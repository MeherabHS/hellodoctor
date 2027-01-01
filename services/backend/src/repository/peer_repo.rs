// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Peer Navigator profiles and support slots (migration
//! `20261222000002_peer_navigators`). Peers are their own role and tables;
//! see docs/peer-navigator/PEER_NAVIGATOR_PLAN.md.

use crate::domain::ids::UserId;
use crate::repository::directory_search;
use chrono::{DateTime, Utc};
use serde::Serialize;
use sqlx::PgExecutor;
use uuid::Uuid;

/// One peer's full profile (own view and Admin view).
#[derive(Debug, Clone, Serialize, sqlx::FromRow)]
pub struct PeerProfile {
    pub id: Uuid,
    pub user_id: UserId,
    pub full_name: String,
    pub county: String,
    pub organization: Option<String>,
    pub bio: Option<String>,
    pub approval_status: String,
    pub approval_note: Option<String>,
    pub reviewed_at: Option<DateTime<Utc>>,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
}

const PROFILE_COLUMNS: &str = "id, user_id, full_name, county, organization, bio, approval_status, approval_note, reviewed_at, created_at, updated_at";

#[derive(Debug, Clone, Serialize, sqlx::FromRow)]
pub struct PeerSlot {
    pub id: Uuid,
    pub peer_id: Uuid,
    pub start_time: DateTime<Utc>,
    pub end_time: DateTime<Utc>,
    pub status: String,
}

/// What a patient sees when choosing a peer: display fields only.
#[derive(Debug, Clone, Serialize, sqlx::FromRow)]
pub struct PeerDirectoryEntry {
    pub id: Uuid,
    pub full_name: String,
    pub county: String,
    pub organization: Option<String>,
    pub bio: Option<String>,
    pub next_available: Option<DateTime<Utc>>,
}

/// A peer as listed for Admin review.
#[derive(Debug, Clone, Serialize, sqlx::FromRow)]
pub struct PeerAdminEntry {
    pub id: Uuid,
    pub full_name: String,
    pub email: Option<String>,
    pub phone_number: String,
    pub county: String,
    pub organization: Option<String>,
    pub approval_status: String,
    pub approval_note: Option<String>,
    pub reviewed_at: Option<DateTime<Utc>>,
    pub created_at: DateTime<Utc>,
}

#[allow(clippy::too_many_arguments)]
pub async fn insert<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
    user_id: UserId,
    full_name: &str,
    county: &str,
    organization: Option<&str>,
    now: DateTime<Utc>,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO peer_profiles (id, user_id, full_name, county, organization, created_at, updated_at) \
         VALUES ($1,$2,$3,$4,$5,$6,$6)",
    )
    .bind(id)
    .bind(user_id)
    .bind(full_name)
    .bind(county)
    .bind(organization)
    .bind(now)
    .execute(executor)
    .await?;
    Ok(())
}

pub async fn find_by_user_id<'e, E: PgExecutor<'e>>(
    executor: E,
    user_id: UserId,
) -> Result<Option<PeerProfile>, sqlx::Error> {
    sqlx::query_as::<_, PeerProfile>(&format!(
        "SELECT {PROFILE_COLUMNS} FROM peer_profiles WHERE user_id = $1"
    ))
    .bind(user_id)
    .fetch_optional(executor)
    .await
}

pub async fn find_by_id<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
) -> Result<Option<PeerProfile>, sqlx::Error> {
    sqlx::query_as::<_, PeerProfile>(&format!(
        "SELECT {PROFILE_COLUMNS} FROM peer_profiles WHERE id = $1"
    ))
    .bind(id)
    .fetch_optional(executor)
    .await
}

/// Same shape as the patient and doctor photo metadata
/// (migration `20261222000014_counterpart_photos`).
pub type ProfilePictureMeta = crate::repository::doctor_repo::ProfilePictureMeta;

pub async fn find_profile_picture<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
) -> Result<Option<ProfilePictureMeta>, sqlx::Error> {
    sqlx::query_as::<_, ProfilePictureMeta>(
        "SELECT profile_picture_object_key AS object_key, profile_picture_bucket AS bucket, \
         profile_picture_content_hash AS content_hash, profile_picture_mime_type AS mime_type, \
         profile_picture_size_bytes AS size_bytes, profile_picture_updated_at AS updated_at \
         FROM peer_profiles WHERE id = $1",
    )
    .bind(id)
    .fetch_optional(executor)
    .await
}

/// Overwrites every photo column (`None` everywhere removes the photo).
/// Returns the number of rows updated.
#[allow(clippy::too_many_arguments)]
pub async fn update_profile_picture<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
    object_key: Option<&str>,
    bucket: Option<&str>,
    content_hash: Option<&str>,
    mime_type: Option<&str>,
    size_bytes: Option<i32>,
    updated_at: DateTime<Utc>,
) -> Result<u64, sqlx::Error> {
    let result = sqlx::query(
        "UPDATE peer_profiles SET profile_picture_object_key=$2, profile_picture_bucket=$3, \
         profile_picture_content_hash=$4, profile_picture_mime_type=$5, \
         profile_picture_size_bytes=$6, profile_picture_updated_at=$7 WHERE id=$1",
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

/// Partial update of the peer's own profile text; `None` keeps the value.
/// The name has its own way (`services::name_change`).
pub async fn update_own<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
    county: Option<&str>,
    organization: Option<&str>,
    bio: Option<&str>,
) -> Result<u64, sqlx::Error> {
    Ok(sqlx::query(
        "UPDATE peer_profiles SET county = COALESCE($2, county), \
         organization = CASE WHEN $3::text IS NULL THEN organization ELSE NULLIF($3, '') END, \
         bio = CASE WHEN $4::text IS NULL THEN bio ELSE NULLIF($4, '') END, \
         updated_at = clock_timestamp() WHERE id = $1",
    )
    .bind(id)
    .bind(county)
    .bind(organization)
    .bind(bio)
    .execute(executor)
    .await?
    .rows_affected())
}

pub async fn admin_list<'e, E: PgExecutor<'e>>(
    executor: E,
    status: Option<&str>,
) -> Result<Vec<PeerAdminEntry>, sqlx::Error> {
    sqlx::query_as::<_, PeerAdminEntry>(
        "SELECT p.id, p.full_name, u.email, u.phone_number, p.county, p.organization, \
                p.approval_status, p.approval_note, p.reviewed_at, p.created_at \
         FROM peer_profiles p JOIN users u ON u.id = p.user_id \
         WHERE ($1::text IS NULL OR p.approval_status = $1) \
         ORDER BY (p.approval_status = 'PENDING') DESC, p.created_at DESC LIMIT 500",
    )
    .bind(status)
    .fetch_all(executor)
    .await
}

/// What a Peer Navigator did (`fn_admin_peer_directory`).
#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct PeerActivity {
    #[serde(skip_serializing)]
    pub peer_id: Uuid,
    pub requests: i64,
    pub sessions_completed: i64,
    pub sessions_upcoming: i64,
    pub patients_supported: i64,
    pub chat_sessions: i64,
    pub call_sessions: i64,
    pub messages: i64,
    pub last_session_at: Option<DateTime<Utc>>,
}

/// One row of the Admin's Peer Navigator directory.
#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct PeerDirectoryRow {
    #[sqlx(flatten)]
    #[serde(flatten)]
    pub peer: PeerAdminEntry,
    #[sqlx(flatten)]
    #[serde(flatten)]
    pub activity: PeerActivity,
}

/// The numbers above the directory (every Peer Navigator, whatever is
/// searched for) and how many the search and the status leave.
#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct PeerDirectoryTotals {
    pub peers: i64,
    pub approved: i64,
    pub sessions_completed: i64,
    pub patients_supported: i64,
    pub matching: i64,
}

/// Every Peer Navigator with their activity. A Kenyan number is also found
/// as it is dialled in Kenya (0712 ...).
const DIRECTORY_PEOPLE: &str = "people AS ( \
         SELECT p.id, p.full_name, u.email, u.phone_number, p.county, p.organization, \
                p.approval_status, p.approval_note, p.reviewed_at, p.created_at, a.*, \
                regexp_replace(u.phone_number, '^[+]?254', '0') AS local_phone \
           FROM peer_profiles p JOIN users u ON u.id = p.user_id \
           JOIN fn_admin_peer_directory() a ON a.peer_id = p.id)";

fn directory_filter() -> String {
    format!(
        "($2::text IS NULL OR approval_status = $2) AND {}",
        directory_search::matches(&[
            "full_name",
            "county",
            "organization",
            "email",
            "phone_number",
            "local_phone",
        ])
    )
}

pub async fn directory_totals<'e, E: PgExecutor<'e>>(
    executor: E,
    search: &str,
    status: Option<&str>,
) -> Result<PeerDirectoryTotals, sqlx::Error> {
    sqlx::query_as(&format!(
        "WITH {}, {DIRECTORY_PEOPLE} \
         SELECT COUNT(*) AS peers, \
                COUNT(*) FILTER(WHERE approval_status = 'APPROVED') AS approved, \
                COALESCE(SUM(sessions_completed), 0)::bigint AS sessions_completed, \
                COALESCE(SUM(patients_supported), 0)::bigint AS patients_supported, \
                COUNT(*) FILTER(WHERE {}) AS matching \
           FROM people",
        directory_search::asked(),
        directory_filter()
    ))
    .bind(search)
    .bind(status)
    .fetch_one(executor)
    .await
}

/// How many of the Peer Navigators a filter leaves are listed under each letter.
pub async fn directory_letters<'e, E: PgExecutor<'e>>(
    executor: E,
    search: &str,
    status: Option<&str>,
) -> Result<Vec<(String, i64)>, sqlx::Error> {
    sqlx::query_as(&format!(
        "WITH {}, {DIRECTORY_PEOPLE} SELECT {}, COUNT(*) FROM people WHERE {} GROUP BY 1",
        directory_search::asked(),
        directory_search::letter("full_name"),
        directory_filter()
    ))
    .bind(search)
    .bind(status)
    .fetch_all(executor)
    .await
}

/// One part, the Peer Navigators with the newest session first or from A to Z.
pub async fn directory_page<'e, E: PgExecutor<'e>>(
    executor: E,
    search: &str,
    status: Option<&str>,
    part: &directory_search::Part,
) -> Result<Vec<PeerDirectoryRow>, sqlx::Error> {
    let order = if part.by_name {
        directory_search::by_name("full_name")
    } else {
        "last_session_at DESC NULLS LAST, lower(full_name), id".into()
    };
    sqlx::query_as(&format!(
        "WITH {}, {DIRECTORY_PEOPLE} \
         SELECT * FROM people WHERE {} AND {} ORDER BY {order} LIMIT $3 OFFSET $4",
        directory_search::asked(),
        directory_filter(),
        directory_search::under_letters("full_name", 5)
    ))
    .bind(search)
    .bind(status)
    .bind(part.limit)
    .bind(part.offset)
    .bind(part.names.as_ref().map(|(from, _)| from))
    .bind(part.names.as_ref().map(|(_, to)| to))
    .fetch_all(executor)
    .await
}

/// Admin decision about a Peer Navigator whose status is still `from`.
/// Returns whether it was made.
pub async fn set_approval<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
    from: &str,
    status: &str,
    note: Option<&str>,
    reviewer: UserId,
) -> Result<bool, sqlx::Error> {
    Ok(sqlx::query(
        "UPDATE peer_profiles SET approval_status = $2, approval_note = $3, reviewed_by = $4, \
                reviewed_at = clock_timestamp(), updated_at = clock_timestamp() \
         WHERE id = $1 AND approval_status = $5",
    )
    .bind(id)
    .bind(status)
    .bind(note)
    .bind(reviewer)
    .bind(from)
    .execute(executor)
    .await?
    .rows_affected()
        == 1)
}

pub async fn list_own_slots<'e, E: PgExecutor<'e>>(
    executor: E,
    peer_id: Uuid,
    from: DateTime<Utc>,
    to: DateTime<Utc>,
) -> Result<Vec<PeerSlot>, sqlx::Error> {
    sqlx::query_as::<_, PeerSlot>(
        "SELECT id, peer_id, start_time, end_time, status FROM peer_slots \
         WHERE peer_id = $1 AND status <> 'CANCELLED' AND start_time >= $2 AND start_time < $3 \
         ORDER BY start_time",
    )
    .bind(peer_id)
    .bind(from)
    .bind(to)
    .fetch_all(executor)
    .await
}

pub async fn slot_overlaps<'e, E: PgExecutor<'e>>(
    executor: E,
    peer_id: Uuid,
    start: DateTime<Utc>,
    end: DateTime<Utc>,
) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM peer_slots WHERE peer_id = $1 AND status <> 'CANCELLED' \
         AND start_time < $3 AND end_time > $2)",
    )
    .bind(peer_id)
    .bind(start)
    .bind(end)
    .fetch_one(executor)
    .await
}

pub async fn insert_slot<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
    peer_id: Uuid,
    start: DateTime<Utc>,
    end: DateTime<Utc>,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO peer_slots (id, peer_id, start_time, end_time, status) VALUES ($1,$2,$3,$4,'AVAILABLE')",
    )
    .bind(id)
    .bind(peer_id)
    .bind(start)
    .bind(end)
    .execute(executor)
    .await?;
    Ok(())
}

/// Cancels one of the peer's own slots; only an open (AVAILABLE) slot can be
/// removed. Returns false when there is no such open slot.
pub async fn cancel_open_slot<'e, E: PgExecutor<'e>>(
    executor: E,
    peer_id: Uuid,
    slot_id: Uuid,
) -> Result<bool, sqlx::Error> {
    Ok(sqlx::query(
        "UPDATE peer_slots SET status = 'CANCELLED' WHERE id = $1 AND peer_id = $2 AND status = 'AVAILABLE'",
    )
    .bind(slot_id)
    .bind(peer_id)
    .execute(executor)
    .await?
    .rows_affected()
        == 1)
}

/// Approved peers with their next open slot, for patients.
/// `review` is the caller's group (services::play_review): only Peer
/// Navigators in the same group are listed.
pub async fn directory<'e, E: PgExecutor<'e>>(
    executor: E,
    review: bool,
) -> Result<Vec<PeerDirectoryEntry>, sqlx::Error> {
    sqlx::query_as::<_, PeerDirectoryEntry>(
        "SELECT p.id, p.full_name, p.county, p.organization, p.bio, \
                (SELECT min(s.start_time) FROM peer_slots s \
                  WHERE s.peer_id = p.id AND s.status = 'AVAILABLE' AND s.start_time > clock_timestamp()) AS next_available \
         FROM peer_profiles p WHERE p.approval_status = 'APPROVED' \
           AND is_play_review_user(p.user_id) = $1 \
         ORDER BY next_available NULLS LAST, p.full_name LIMIT 200",
    )
    .bind(review)
    .fetch_all(executor)
    .await
}

/// A peer's open, future slots, for patients in the same group
/// (services::play_review).
pub async fn open_slots<'e, E: PgExecutor<'e>>(
    executor: E,
    peer_id: Uuid,
    review: bool,
) -> Result<Vec<PeerSlot>, sqlx::Error> {
    sqlx::query_as::<_, PeerSlot>(
        "SELECT s.id, s.peer_id, s.start_time, s.end_time, s.status FROM peer_slots s \
         JOIN peer_profiles p ON p.id = s.peer_id AND p.approval_status = 'APPROVED' \
         WHERE s.peer_id = $1 AND s.status = 'AVAILABLE' AND s.start_time > clock_timestamp() \
           AND is_play_review_user(p.user_id) = $2 \
         ORDER BY s.start_time LIMIT 300",
    )
    .bind(peer_id)
    .bind(review)
    .fetch_all(executor)
    .await
}

// ---------------------------------------------------------------------------
// Requests (Phase 2, migration 20261222000005_peer_requests)
// ---------------------------------------------------------------------------

/// A request nobody answered before its start time has expired (product
/// owner, 2026-12-28). Read from the clock, so it is true to the second even
/// when no background job runs; the stored row stays PENDING. Needs
/// `peer_requests r` and `peer_slots s`.
macro_rules! request_status {
    () => {
        "CASE WHEN r.status = 'PENDING' AND s.start_time <= clock_timestamp() THEN 'EXPIRED' \
         ELSE r.status END"
    };
}

/// The parties and state of one request, for authorization and transitions.
#[derive(Debug, Clone, sqlx::FromRow)]
pub struct PeerRequestCore {
    pub id: Uuid,
    pub patient_user_id: UserId,
    pub peer_user_id: UserId,
    pub peer_id: Uuid,
    pub slot_id: Uuid,
    pub status: String,
}

/// A request as the patient sees it.
#[derive(Debug, Clone, Serialize, sqlx::FromRow)]
pub struct PatientPeerRequest {
    pub id: Uuid,
    pub peer_id: Uuid,
    pub peer_name: Option<String>,
    pub start_time: DateTime<Utc>,
    pub end_time: DateTime<Utc>,
    pub support_type: String,
    pub topic: String,
    pub status: String,
    pub decline_note: Option<String>,
    pub created_at: DateTime<Utc>,
    pub decided_at: Option<DateTime<Utc>>,
    /// Set once the peer accepts: the chat opens.
    pub conversation_id: Option<Uuid>,
    /// The call room ended (hung up), from `peer_call_sessions`.
    #[serde(skip)]
    pub call_ended: bool,
    /// Set by [`mark_call_closed`]: the call can no longer be joined.
    #[sqlx(default)]
    pub call_closed: bool,
    /// Recorded once the joining window closed and the session never took
    /// place (scheduler, `fn_mark_missed_sessions`); cleared if held later.
    pub missed_at: Option<DateTime<Utc>>,
    /// When the Peer Navigator referred the patient to a doctor from this
    /// session, if they did.
    pub referred_at: Option<DateTime<Utc>>,
}

/// A request as the peer sees it: no patient identity beyond the snapshot.
#[derive(Debug, Clone, Serialize, sqlx::FromRow)]
pub struct PeerInboxRequest {
    pub id: Uuid,
    pub patient_display_name: String,
    pub patient_age_range: Option<String>,
    pub start_time: DateTime<Utc>,
    pub end_time: DateTime<Utc>,
    pub support_type: String,
    pub topic: String,
    pub status: String,
    pub created_at: DateTime<Utc>,
    pub decided_at: Option<DateTime<Utc>>,
    pub conversation_id: Option<Uuid>,
    /// The call room ended (hung up), from `peer_call_sessions`.
    #[serde(skip)]
    pub call_ended: bool,
    /// Set by [`mark_call_closed`]: the call can no longer be joined.
    #[sqlx(default)]
    pub call_closed: bool,
    /// Recorded once the joining window closed and the session never took
    /// place (scheduler, `fn_mark_missed_sessions`); cleared if held later.
    pub missed_at: Option<DateTime<Utc>>,
    /// When the Peer Navigator referred the patient to a doctor from this
    /// session, if they did.
    pub referred_at: Option<DateTime<Utc>>,
}

/// The peer behind a slot that is still open and in the future, locking it.
pub async fn open_slot_peer(
    conn: &mut sqlx::PgConnection,
    slot_id: Uuid,
) -> Result<Option<Uuid>, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT peer_id FROM peer_slots \
         WHERE id = $1 AND status = 'AVAILABLE' AND start_time > clock_timestamp() FOR UPDATE",
    )
    .bind(slot_id)
    .fetch_optional(conn)
    .await
}

/// Holds the slot for a request just inserted (AVAILABLE -> REQUESTED). Run
/// after the request row exists: a patient can only see a REQUESTED slot
/// through their own request, and PostgreSQL checks the updated row against
/// the read policy.
pub async fn hold_slot(conn: &mut sqlx::PgConnection, slot_id: Uuid) -> Result<bool, sqlx::Error> {
    Ok(sqlx::query(
        "UPDATE peer_slots SET status = 'REQUESTED' WHERE id = $1 AND status = 'AVAILABLE'",
    )
    .bind(slot_id)
    .execute(conn)
    .await?
    .rows_affected()
        == 1)
}

pub async fn slot_start<'e, E: PgExecutor<'e>>(
    executor: E,
    slot_id: Uuid,
) -> Result<DateTime<Utc>, sqlx::Error> {
    sqlx::query_scalar("SELECT start_time FROM peer_slots WHERE id = $1")
        .bind(slot_id)
        .fetch_one(executor)
        .await
}

pub async fn set_slot_status<'e, E: PgExecutor<'e>>(
    executor: E,
    slot_id: Uuid,
    from: &str,
    to: &str,
) -> Result<bool, sqlx::Error> {
    Ok(
        sqlx::query("UPDATE peer_slots SET status = $3 WHERE id = $1 AND status = $2")
            .bind(slot_id)
            .bind(from)
            .bind(to)
            .execute(executor)
            .await?
            .rows_affected()
            == 1,
    )
}

/// The approved peer's user id, as visible to the requesting patient.
pub async fn approved_peer_user<'e, E: PgExecutor<'e>>(
    executor: E,
    peer_id: Uuid,
) -> Result<Option<UserId>, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT user_id FROM peer_profiles WHERE id = $1 AND approval_status = 'APPROVED'",
    )
    .bind(peer_id)
    .fetch_optional(executor)
    .await
}

#[allow(clippy::too_many_arguments)]
pub async fn insert_request<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
    patient_id: crate::domain::ids::PatientProfileId,
    patient_user_id: UserId,
    peer_id: Uuid,
    peer_user_id: UserId,
    slot_id: Uuid,
    support_type: &str,
    topic: &str,
    patient_display_name: &str,
    patient_age_range: Option<&str>,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO peer_requests (id, patient_id, patient_user_id, peer_id, peer_user_id, slot_id, \
         support_type, topic, patient_display_name, patient_age_range) \
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)",
    )
    .bind(id)
    .bind(patient_id)
    .bind(patient_user_id)
    .bind(peer_id)
    .bind(peer_user_id)
    .bind(slot_id)
    .bind(support_type)
    .bind(topic)
    .bind(patient_display_name)
    .bind(patient_age_range)
    .execute(executor)
    .await?;
    Ok(())
}

/// Requests of one patient are counted one after another, so several sent at
/// the same moment cannot all pass the limit.
pub async fn lock_patient_requests<'e, E: PgExecutor<'e>>(
    executor: E,
    patient_user_id: UserId,
) -> Result<(), sqlx::Error> {
    sqlx::query("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))")
        .bind(format!("peer-request:{patient_user_id}"))
        .execute(executor)
        .await?;
    Ok(())
}

pub async fn pending_count_for_patient<'e, E: PgExecutor<'e>>(
    executor: E,
    patient_user_id: UserId,
) -> Result<i64, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT count(*) FROM peer_requests r JOIN peer_slots s ON s.id = r.slot_id \
         WHERE r.patient_user_id = $1 AND r.status = 'PENDING' AND s.start_time > clock_timestamp()",
    )
    .bind(patient_user_id)
    .fetch_one(executor)
    .await
}

pub async fn find_request_for_update<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
) -> Result<Option<PeerRequestCore>, sqlx::Error> {
    sqlx::query_as::<_, PeerRequestCore>(concat!(
        "SELECT r.id, r.patient_user_id, r.peer_user_id, r.peer_id, r.slot_id, ",
        request_status!(),
        " AS status FROM peer_requests r JOIN peer_slots s ON s.id = r.slot_id \
         WHERE r.id = $1 FOR UPDATE OF r",
    ))
    .bind(id)
    .fetch_optional(executor)
    .await
}

pub async fn set_request_status<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
    to: &str,
    decline_note: Option<&str>,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE peer_requests SET status = $2, decline_note = COALESCE($3, decline_note), \
         decided_at = CASE WHEN $2 IN ('ACCEPTED', 'DECLINED') THEN clock_timestamp() ELSE decided_at END, \
         cancelled_at = CASE WHEN $2 = 'CANCELLED' THEN clock_timestamp() ELSE cancelled_at END, \
         completed_at = CASE WHEN $2 = 'COMPLETED' THEN clock_timestamp() ELSE completed_at END \
         WHERE id = $1",
    )
    .bind(id)
    .bind(to)
    .bind(decline_note)
    .execute(executor)
    .await?;
    Ok(())
}

const PATIENT_REQUEST_SELECT: &str = concat!(
    "SELECT r.id, r.peer_id, p.full_name AS peer_name, s.start_time, s.end_time, \
     r.support_type, r.topic, ",
    request_status!(),
    " AS status, r.decline_note, r.created_at, r.decided_at, \
     cv.id AS conversation_id, r.missed_at, \
     (SELECT max(rf.created_at) FROM peer_referrals rf WHERE rf.request_id = r.id) AS referred_at, \
     EXISTS (SELECT 1 FROM peer_call_sessions pc WHERE pc.request_id = r.id AND pc.status = 'ENDED') AS call_ended \
     FROM peer_requests r JOIN peer_slots s ON s.id = r.slot_id \
     LEFT JOIN peer_profiles p ON p.id = r.peer_id \
     LEFT JOIN peer_conversations cv ON cv.request_id = r.id"
);

pub async fn patient_requests<'e, E: PgExecutor<'e>>(
    executor: E,
    patient_user_id: UserId,
) -> Result<Vec<PatientPeerRequest>, sqlx::Error> {
    sqlx::query_as::<_, PatientPeerRequest>(&format!(
        "{PATIENT_REQUEST_SELECT} WHERE r.patient_user_id = $1 ORDER BY r.created_at DESC LIMIT 200"
    ))
    .bind(patient_user_id)
    .fetch_all(executor)
    .await
}

pub async fn patient_request<'e, E: PgExecutor<'e>>(
    executor: E,
    patient_user_id: UserId,
    id: Uuid,
) -> Result<Option<PatientPeerRequest>, sqlx::Error> {
    sqlx::query_as::<_, PatientPeerRequest>(&format!(
        "{PATIENT_REQUEST_SELECT} WHERE r.patient_user_id = $1 AND r.id = $2"
    ))
    .bind(patient_user_id)
    .bind(id)
    .fetch_optional(executor)
    .await
}

const PEER_REQUEST_SELECT: &str = concat!(
    "SELECT r.id, r.patient_display_name, r.patient_age_range, s.start_time, s.end_time, \
     r.support_type, r.topic, ",
    request_status!(),
    " AS status, r.created_at, r.decided_at, cv.id AS conversation_id, \
     r.missed_at, (SELECT max(rf.created_at) FROM peer_referrals rf WHERE rf.request_id = r.id) AS referred_at, \
     EXISTS (SELECT 1 FROM peer_call_sessions pc WHERE pc.request_id = r.id AND pc.status = 'ENDED') AS call_ended \
     FROM peer_requests r JOIN peer_slots s ON s.id = r.slot_id \
     LEFT JOIN peer_conversations cv ON cv.request_id = r.id"
);

/// The waiting requests first, then the others by their time. Of a peer's many
/// requests the latest 300 count: the oldest 300 hid every session accepted
/// after them (edge cases 2027-01-01, EC-13).
pub async fn peer_inbox<'e, E: PgExecutor<'e>>(
    executor: E,
    peer_user_id: UserId,
    status: Option<&str>,
) -> Result<Vec<PeerInboxRequest>, sqlx::Error> {
    sqlx::query_as::<_, PeerInboxRequest>(&format!(
        "SELECT * FROM (SELECT * FROM ({PEER_REQUEST_SELECT} WHERE r.peer_user_id = $1) q \
           WHERE $2::text IS NULL OR q.status = $2 \
           ORDER BY (q.status = 'PENDING') DESC, q.start_time DESC LIMIT 300) latest \
         ORDER BY (status = 'PENDING') DESC, start_time"
    ))
    .bind(peer_user_id)
    .bind(status)
    .fetch_all(executor)
    .await
}

pub async fn peer_request<'e, E: PgExecutor<'e>>(
    executor: E,
    peer_user_id: UserId,
    id: Uuid,
) -> Result<Option<PeerInboxRequest>, sqlx::Error> {
    sqlx::query_as::<_, PeerInboxRequest>(&format!(
        "{PEER_REQUEST_SELECT} WHERE r.peer_user_id = $1 AND r.id = $2"
    ))
    .bind(peer_user_id)
    .bind(id)
    .fetch_optional(executor)
    .await
}

/// A peer session whose call window can be checked: the same window as a
/// consultation (`join_window`), closed once it has passed or the call ended.
pub trait PeerCallWindow {
    fn call_window(&self) -> (&str, DateTime<Utc>, bool);
    fn set_call_closed(&mut self, closed: bool);
}

impl PeerCallWindow for PatientPeerRequest {
    fn call_window(&self) -> (&str, DateTime<Utc>, bool) {
        (&self.status, self.end_time, self.call_ended)
    }
    fn set_call_closed(&mut self, closed: bool) {
        self.call_closed = closed;
    }
}

impl PeerCallWindow for PeerInboxRequest {
    fn call_window(&self) -> (&str, DateTime<Utc>, bool) {
        (&self.status, self.end_time, self.call_ended)
    }
    fn set_call_closed(&mut self, closed: bool) {
        self.call_closed = closed;
    }
}

/// Marks each accepted session whose call can no longer be joined, so the
/// apps hide "Start call" instead of opening a room that will refuse them.
pub fn mark_call_closed<T: PeerCallWindow>(items: &mut [T], after_mins: i64, now: DateTime<Utc>) {
    for item in items {
        let (status, end_time, ended) = item.call_window();
        let closed = status == "ACCEPTED"
            && (ended || now > end_time + chrono::Duration::minutes(after_mins));
        item.set_call_closed(closed);
    }
}

#[cfg(test)]
mod call_window_tests {
    use super::*;

    fn session(status: &str, end_time: DateTime<Utc>, call_ended: bool) -> PeerInboxRequest {
        PeerInboxRequest {
            id: Uuid::nil(),
            patient_display_name: "A.".into(),
            patient_age_range: None,
            start_time: end_time - chrono::Duration::minutes(30),
            end_time,
            support_type: "CALL".into(),
            topic: String::new(),
            status: status.into(),
            created_at: end_time,
            decided_at: None,
            conversation_id: None,
            call_ended,
            call_closed: false,
            missed_at: None,
            referred_at: None,
        }
    }

    #[test]
    fn an_accepted_call_closes_after_the_grace_or_once_hung_up() {
        let now = Utc::now();
        let mut items = [
            session("ACCEPTED", now - chrono::Duration::minutes(30), false),
            session("ACCEPTED", now - chrono::Duration::minutes(90), false),
            session("ACCEPTED", now + chrono::Duration::minutes(30), true),
            session("DECLINED", now - chrono::Duration::days(3), false),
        ];
        mark_call_closed(&mut items, 60, now);
        let closed: Vec<bool> = items.iter().map(|i| i.call_closed).collect();
        assert_eq!(closed, [false, true, true, false]);
    }
}
