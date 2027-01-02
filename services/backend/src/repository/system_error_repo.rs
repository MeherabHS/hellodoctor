// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::domain::models::SystemErrorLog;
use chrono::{DateTime, Utc};
use sqlx::PgExecutor;
use uuid::Uuid;

/// Find an existing unresolved row (OPEN, or ACKNOWLEDGED: an Admin is
/// investigating it) with the same fingerprint seen within the dedup window,
/// so a recurring failure increments one counter instead of flooding the
/// admin list with one row per occurrence. Recurrences of an acknowledged
/// incident used to open a duplicate OPEN row. A RESOLVED or IGNORED
/// incident that recurs opens a new row, so a regression stays visible.
pub async fn find_open_by_fingerprint<'e, E: PgExecutor<'e>>(
    executor: E,
    fingerprint: &str,
    since: DateTime<Utc>,
) -> Result<Option<SystemErrorLog>, sqlx::Error> {
    sqlx::query_as::<_, SystemErrorLog>(
        "SELECT * FROM system_error_logs \
         WHERE fingerprint = $1 AND status IN ('OPEN', 'ACKNOWLEDGED') AND last_seen_at > $2 \
         ORDER BY last_seen_at DESC LIMIT 1",
    )
    .bind(fingerprint)
    .bind(since)
    .fetch_optional(executor)
    .await
}

/// Whether Google refused this app on another account's phone within the last
/// day. What an Admin set aside as IGNORED does not count.
pub async fn push_refused_elsewhere<'e, E: PgExecutor<'e>>(
    executor: E,
    subsystem: &str,
    user: Uuid,
) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM system_error_logs \
         WHERE subsystem = $1 AND impacted_user_id <> $2 AND status <> 'IGNORED' \
           AND last_seen_at > now() - interval '24 hours' \
           AND client_context->>'error_type' = 'PUSH_REFUSED')",
    )
    .bind(subsystem)
    .bind(user)
    .fetch_one(executor)
    .await
}

pub async fn bump_occurrence<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
    occurred_at: DateTime<Utc>,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE system_error_logs SET occurrence_count = occurrence_count + 1, last_seen_at = $2 \
         WHERE id = $1",
    )
    .bind(id)
    .bind(occurred_at)
    .execute(executor)
    .await?;
    Ok(())
}

/// Stores one incident. Its trace id is the request id, which a client
/// chooses (`X-Request-Id`) and can send on every request; when that trace id
/// is already taken the incident is still stored, under a trace id that keeps
/// the request id as its prefix (bug audit backend 6).
#[allow(clippy::too_many_arguments)]
pub async fn insert(
    conn: &mut sqlx::PgConnection,
    id: Uuid,
    trace_id: &str,
    subsystem: &str,
    component: &str,
    severity: &str,
    action_attempted: &str,
    error_message: &str,
    stack_trace: Option<&str>,
    impacted_user_id: Option<Uuid>,
    error_code: Option<&str>,
    fingerprint: &str,
    http_status: Option<i16>,
    endpoint: Option<&str>,
    client_context: Option<&serde_json::Value>,
    occurred_at: DateTime<Utc>,
) -> Result<(), sqlx::Error> {
    let mut trace = trace_id.to_owned();
    for _ in 0..3 {
        let stored = sqlx::query(
            "INSERT INTO system_error_logs \
             (id, trace_id, subsystem, component, severity, action_attempted, error_message, \
              stack_trace, impacted_user_id, error_code, fingerprint, http_status, endpoint, \
              occurrence_count, first_seen_at, last_seen_at, status, logged_at, client_context) \
             VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,1,$14,$14,'OPEN',$14,$15) \
             ON CONFLICT (trace_id) DO NOTHING",
        )
        .bind(id)
        .bind(&trace)
        .bind(subsystem)
        .bind(component)
        .bind(severity)
        .bind(action_attempted)
        .bind(error_message)
        .bind(stack_trace)
        .bind(impacted_user_id)
        .bind(error_code)
        .bind(fingerprint)
        .bind(http_status)
        .bind(endpoint)
        .bind(occurred_at)
        .bind(client_context)
        .execute(&mut *conn)
        .await?;
        if stored.rows_affected() == 1 {
            return Ok(());
        }
        // trace_id is VARCHAR(64): prefix, "~" and 8 hex characters.
        let prefix: String = trace_id.chars().take(55).collect();
        let suffix = Uuid::new_v4().simple().to_string();
        trace = format!("{prefix}~{}", &suffix[..8]);
    }
    Err(sqlx::Error::Protocol(
        "no free trace id for the incident".into(),
    ))
}

pub struct SystemErrorFilter {
    pub severity: Option<String>,
    pub status: Option<String>,
    pub subsystem: Option<String>,
    /// A word in the incident or in the name of the account it was for.
    pub search: Option<String>,
}

macro_rules! incidents_matching {
    ($select:literal, $rest:literal) => {
        concat!(
            $select,
            " FROM system_error_logs l \
              WHERE ($1::text IS NULL OR l.severity = $1) \
                AND ($2::text IS NULL OR l.status = $2) \
                AND ($3::text IS NULL OR l.subsystem = $3) \
                AND ($4::text IS NULL \
                     OR strpos(lower(concat_ws(' ', l.trace_id, l.error_message, l.subsystem, \
                                               l.error_code)), lower($4)) > 0 \
                     OR EXISTS (SELECT 1 FROM patient_profiles p \
                                 WHERE p.user_id = l.impacted_user_id \
                                   AND p.guardian_patient_id IS NULL \
                                   AND strpos(lower(p.full_name), lower($4)) > 0) \
                     OR EXISTS (SELECT 1 FROM doctor_profiles d \
                                 WHERE d.user_id = l.impacted_user_id \
                                   AND strpos(lower(d.full_name), lower($4)) > 0) \
                     OR EXISTS (SELECT 1 FROM peer_profiles n \
                                 WHERE n.user_id = l.impacted_user_id \
                                   AND strpos(lower(n.full_name), lower($4)) > 0)) ",
            $rest
        )
    };
}

pub async fn list<'e, E: PgExecutor<'e>>(
    executor: E,
    filter: &SystemErrorFilter,
    limit: i64,
    offset: i64,
) -> Result<Vec<SystemErrorLog>, sqlx::Error> {
    sqlx::query_as::<_, SystemErrorLog>(incidents_matching!(
        "SELECT l.*",
        "ORDER BY l.last_seen_at DESC, l.id LIMIT $5 OFFSET $6"
    ))
    .bind(&filter.severity)
    .bind(&filter.status)
    .bind(&filter.subsystem)
    .bind(&filter.search)
    .bind(limit)
    .bind(offset)
    .fetch_all(executor)
    .await
}

pub async fn count<'e, E: PgExecutor<'e>>(
    executor: E,
    filter: &SystemErrorFilter,
) -> Result<i64, sqlx::Error> {
    let (count,): (i64,) = sqlx::query_as(incidents_matching!("SELECT COUNT(*)", ""))
        .bind(&filter.severity)
        .bind(&filter.status)
        .bind(&filter.subsystem)
        .bind(&filter.search)
        .fetch_one(executor)
        .await?;
    Ok(count)
}

pub async fn find_by_id<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
) -> Result<Option<SystemErrorLog>, sqlx::Error> {
    sqlx::query_as::<_, SystemErrorLog>("SELECT * FROM system_error_logs WHERE id = $1")
        .bind(id)
        .fetch_optional(executor)
        .await
}

pub async fn acknowledge<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
    admin_id: crate::domain::ids::UserId,
) -> Result<bool, sqlx::Error> {
    Ok(sqlx::query(
        "UPDATE system_error_logs SET status = 'ACKNOWLEDGED', acknowledged_by = $2, acknowledged_at = now() \
         WHERE id = $1 AND status = 'OPEN'",
    )
    .bind(id)
    .bind(admin_id)
    .execute(executor)
    .await?
    .rows_affected()
        == 1)
}

/// The accounts behind `user_ids`, named the way the Admin console already
/// shows them (role and profile name), read under the caller's own row
/// security: an account it may not see is left out (product owner,
/// 2026-12-23: the incident log shows which account a request was for).
pub async fn impacted_accounts<'e, E: PgExecutor<'e>>(
    executor: E,
    user_ids: &[Uuid],
) -> Result<serde_json::Map<String, serde_json::Value>, sqlx::Error> {
    let rows: Vec<(Uuid, String, String)> = sqlx::query_as(
        "SELECT user_id, 'PATIENT', full_name FROM patient_profiles \
         WHERE user_id = ANY($1) AND guardian_patient_id IS NULL \
         UNION ALL SELECT user_id, 'DOCTOR', full_name FROM doctor_profiles \
         WHERE user_id = ANY($1) \
         UNION ALL SELECT user_id, 'PEER', full_name FROM peer_profiles \
         WHERE user_id = ANY($1)",
    )
    .bind(user_ids)
    .fetch_all(executor)
    .await?;
    let mut accounts = serde_json::Map::new();
    for (user_id, role, name) in rows {
        let account = serde_json::json!({ "role": role, "name": name });
        accounts.insert(user_id.to_string(), account);
    }
    Ok(accounts)
}

pub async fn resolve<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
    admin_id: crate::domain::ids::UserId,
    note: Option<&str>,
) -> Result<bool, sqlx::Error> {
    Ok(sqlx::query(
        "UPDATE system_error_logs SET status = 'RESOLVED', resolved_by = $2, resolved_at = now(), resolution_note = $3 \
         WHERE id = $1 AND status <> 'RESOLVED'",
    )
    .bind(id)
    .bind(admin_id)
    .bind(note)
    .execute(executor)
    .await?
    .rows_affected()
        == 1)
}

pub async fn count_open_critical<'e, E: PgExecutor<'e>>(executor: E) -> Result<i64, sqlx::Error> {
    let (count,): (i64,) = sqlx::query_as(
        "SELECT COUNT(*) FROM system_error_logs WHERE status = 'OPEN' AND severity = 'CRITICAL'",
    )
    .fetch_one(executor)
    .await?;
    Ok(count)
}

/// Best-effort "system error traceability" correlation for the admin
/// consultation-timeline endpoint — **not** a hard foreign-key link.
/// `system_error_logs` has no `consultation_session_id` column (adding one
/// would require threading session context through the generic
/// `AppError`-driven reporting pipeline in `error.rs`, which is out of scope
/// for this pass), so this surfaces errors that merely *overlap* a session's
/// time window and impacted one of its two participants. Documented to the
/// admin caller as a heuristic, not asserted as exact.
pub async fn find_related<'e, E: PgExecutor<'e>>(
    executor: E,
    user_ids: &[crate::domain::ids::UserId],
    since: DateTime<Utc>,
    until: DateTime<Utc>,
) -> Result<Vec<SystemErrorLog>, sqlx::Error> {
    if user_ids.is_empty() {
        return Ok(Vec::new());
    }
    sqlx::query_as::<_, SystemErrorLog>(
        "SELECT * FROM system_error_logs \
         WHERE impacted_user_id = ANY($1) AND logged_at BETWEEN $2 AND $3 \
         ORDER BY logged_at ASC",
    )
    .bind(user_ids)
    .bind(since)
    .bind(until)
    .fetch_all(executor)
    .await
}

/// Whole-table counts for the Admin incident page, computed in one pass so
/// the page never derives totals from the page of rows it happened to load.
/// IGNORED rows are counted only as `ignored` and in `total`; they never
/// raise the unresolved, actionable or resolved figures. "Actionable" means
/// unresolved (OPEN or ACKNOWLEDGED) at ERROR or CRITICAL, the severities
/// that alert Admins.
#[derive(Debug, Clone, Copy, Default, serde::Serialize, sqlx::FromRow)]
pub struct IncidentSummary {
    pub total: i64,
    pub open: i64,
    pub acknowledged: i64,
    pub resolved: i64,
    pub ignored: i64,
    pub unresolved: i64,
    pub actionable_unresolved: i64,
    pub critical_unresolved: i64,
    pub severity_critical: i64,
    pub severity_error: i64,
    pub severity_warning: i64,
    pub severity_info: i64,
}

pub async fn summary<'e, E: PgExecutor<'e>>(executor: E) -> Result<IncidentSummary, sqlx::Error> {
    sqlx::query_as::<_, IncidentSummary>(
        "SELECT COUNT(*) AS total, \
           COUNT(*) FILTER (WHERE status = 'OPEN') AS open, \
           COUNT(*) FILTER (WHERE status = 'ACKNOWLEDGED') AS acknowledged, \
           COUNT(*) FILTER (WHERE status = 'RESOLVED') AS resolved, \
           COUNT(*) FILTER (WHERE status = 'IGNORED') AS ignored, \
           COUNT(*) FILTER (WHERE status IN ('OPEN', 'ACKNOWLEDGED')) AS unresolved, \
           COUNT(*) FILTER (WHERE status IN ('OPEN', 'ACKNOWLEDGED') \
                              AND severity IN ('ERROR', 'CRITICAL')) AS actionable_unresolved, \
           COUNT(*) FILTER (WHERE status IN ('OPEN', 'ACKNOWLEDGED') \
                              AND severity = 'CRITICAL') AS critical_unresolved, \
           COUNT(*) FILTER (WHERE severity = 'CRITICAL') AS severity_critical, \
           COUNT(*) FILTER (WHERE severity = 'ERROR') AS severity_error, \
           COUNT(*) FILTER (WHERE severity = 'WARNING') AS severity_warning, \
           COUNT(*) FILTER (WHERE severity = 'INFO') AS severity_info \
         FROM system_error_logs",
    )
    .fetch_one(executor)
    .await
}

pub async fn count_open<'e, E: PgExecutor<'e>>(executor: E) -> Result<i64, sqlx::Error> {
    let (count,): (i64,) =
        sqlx::query_as("SELECT COUNT(*) FROM system_error_logs WHERE status = 'OPEN'")
            .fetch_one(executor)
            .await?;
    Ok(count)
}
