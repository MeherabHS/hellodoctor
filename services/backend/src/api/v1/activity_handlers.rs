// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Activity Log (product owner, 2026-11-14): every Admin can see who did what
//! and when, newest first, read live from `audit_events`.
//!
//! Privacy: Admins are named by email; patient and doctor actors appear only
//! by role. `before_data`, `after_data`, `reason`, IP hashes and request ids
//! are never returned, since they can hold clinical or personal detail; only a
//! saved file tells what it covers (number of rows, letters, period, county).
//! Every filter is bound as a query parameter (no SQL is built from input).
use crate::abac::{self, Action};
use crate::auth_context::AuthContext;
use crate::error::AppError;
use crate::repository::AppState;
use crate::shared_answers::Area;
use axum::{
    extract::{Query, State},
    response::IntoResponse,
    Json,
};
use chrono::{DateTime, NaiveDate, Utc};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use uuid::Uuid;

#[derive(Debug, Serialize)]
struct ApiResponse<T> {
    success: bool,
    data: T,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ActivityQuery {
    pub limit: Option<i64>,
    /// Cursor: only events strictly older than this instant.
    pub before: Option<DateTime<Utc>>,
    /// content, people, operations, campaigns, security, team; absent = all.
    pub area: Option<String>,
    /// Case-insensitive match on the action name, e.g. "publish".
    pub search: Option<String>,
    /// Only actions by this user (an Admin's id from the team list).
    pub actor_id: Option<Uuid>,
    /// Only the caller's own actions (takes precedence over `actor_id`).
    pub mine: Option<bool>,
}

/// Resource types per area. Unknown resource types still appear under "all".
fn area_resources(area: &str) -> Result<&'static [&'static str], AppError> {
    Ok(match area {
        "content" => &[
            "ADMIN_ARTICLE",
            "ARTICLE_QUIZ",
            "ARTICLE_CATEGORY",
            "HEALTH_FACILITY",
            "DOCTOR_ARTICLE",
            "HEALTH_ANSWER",
        ],
        "people" => &[
            "USER",
            "DOCTOR_PROFILE",
            "PATIENT_PROFILE",
            "PATIENT_HISTORY",
            "DATA_RIGHTS_REQUEST",
            "PATIENT_DATA_REQUEST",
            "PATIENT",
            "ERASURE_JOB",
            "IDENTITY_TRACE",
            "PEER_NAVIGATOR",
            "PEER_REQUEST",
        ],
        "operations" => &[
            "SCHEDULE_SLOT",
            "APPOINTMENT",
            "CONSULTATION_SESSION",
            "GRIEVANCE_REPORT",
            "SYSTEM_ERROR",
            "SYSTEM_ERROR_LOG",
            "PRESCRIPTION",
            "PROGRAMME_REPORT",
        ],
        "campaigns" => &["CAMPAIGN", "NOTIFICATION_CAMPAIGN"],
        "security" => &["AUTH_SESSION", "ADMIN_SIGN_IN"],
        "team" => &["ADMIN_INVITATION", "ADMIN_PROFILE"],
        _ => {
            return Err(AppError::Validation(
                "area must be content, people, operations, campaigns, security or team.".into(),
            ))
        }
    })
}

type EventRow = (
    Uuid,
    DateTime<Utc>,
    Option<Uuid>,
    String,
    String,
    String,
    Option<Uuid>,
    String,
    Option<serde_json::Value>,
);

/// GET /api/v1/admin/activity
pub async fn list_activity(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<ActivityQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewLogs)?;
    let limit = q.limit.unwrap_or(50).clamp(1, 100);
    let resources: Vec<String> = match q.area.as_deref().filter(|a| !a.is_empty() && *a != "all") {
        Some(area) => area_resources(area)?
            .iter()
            .map(|s| s.to_string())
            .collect(),
        None => Vec::new(),
    };
    let search = q.search.as_deref().map(str::trim).unwrap_or("");
    if search.chars().count() > 80
        || !search
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '_' || c == ' ')
    {
        return Err(AppError::Validation(
            "Search by action name: letters, digits, spaces and _ only.".into(),
        ));
    }
    // The Admin screens call system errors "incidents"; searching for that
    // word finds their resolve/acknowledge entries too.
    let searched = search.to_ascii_lowercase();
    let incidents = searched.contains("incident");
    // "download" and "pdf" find every saved file, whatever its action is called.
    let name = if searched.contains("downl") || searched.contains("pdf") {
        "_exported".to_string()
    } else {
        search.replace(' ', "_")
    };

    let mut tx = state.begin_authed(&ctx).await?;
    // The word is looked up among the names of the actions first, one step in
    // the index for each name. So a word that is nowhere, or only far back,
    // does not read the whole log.
    let mut actions: Vec<String> = Vec::new();
    if !search.is_empty() {
        actions = sqlx::query_scalar(
            "WITH RECURSIVE names AS ( \
                 (SELECT action::text FROM audit_events ORDER BY action LIMIT 1) \
                 UNION ALL \
                 SELECT (SELECT e.action::text FROM audit_events e \
                          WHERE e.action > names.action ORDER BY e.action LIMIT 1) \
                   FROM names WHERE names.action IS NOT NULL) \
             SELECT action FROM names WHERE strpos(lower(action), lower($1)) > 0",
        )
        .bind(&name)
        .fetch_all(&mut *tx)
        .await?;
        // They say a doctor's verification was "withdrawn", not revoked.
        if searched.contains("withdr") {
            actions.push("DOCTOR_PROFESSIONAL_REVOKE".into());
        }
    }
    let mut rows: Vec<EventRow> = sqlx::query_as(
        "SELECT id, created_at, actor_id, actor_role::text, action, resource_type, resource_id, result, \
                CASE WHEN action LIKE '%\\_EXPORTED' THEN after_data END \
         FROM audit_events \
         WHERE ($1::timestamptz IS NULL OR created_at < $1) \
           AND (cardinality($2::text[]) = 0 OR resource_type = ANY($2)) \
           AND ($3 OR action = ANY($6) \
                OR ($7 AND resource_type IN ('SYSTEM_ERROR', 'SYSTEM_ERROR_LOG'))) \
           AND ($4::uuid IS NULL OR actor_id = $4) \
         ORDER BY created_at DESC, id DESC LIMIT $5",
    )
    .bind(q.before)
    .bind(&resources)
    .bind(search.is_empty())
    .bind(if q.mine == Some(true) {
        Some(ctx.user_id.into_inner())
    } else {
        q.actor_id
    })
    .bind(limit + 1)
    .bind(&actions)
    .bind(incidents)
    // Planned for these very values: a rare action is best read by its name,
    // everything else by time.
    .persistent(false)
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;

    // One more was read than asked for: there is an older part. It begins before
    // an instant, so what happened at the same instant stays in one part.
    let older = rows.get(limit as usize).map(|r| r.1);
    if let Some(at) = older {
        let newer = rows.iter().take_while(|r| r.1 > at).count();
        rows.truncate(if newer == 0 { limit as usize } else { newer });
    }

    // Admin actors are named by email; everyone else only by role.
    let admin_ids: Vec<Uuid> = rows
        .iter()
        .filter(|r| r.3 == "ADMIN")
        .filter_map(|r| r.2)
        .collect();
    let emails: HashMap<Uuid, String> = if admin_ids.is_empty() {
        HashMap::new()
    } else {
        sqlx::query_as::<_, (Uuid, Option<String>)>(
            "SELECT id, email FROM users WHERE id = ANY($1) AND role='ADMIN'",
        )
        .bind(&admin_ids)
        .fetch_all(&state.auth_db)
        .await?
        .into_iter()
        .filter_map(|(id, email)| email.map(|e| (id, e)))
        .collect()
    };
    let next_before = older.and(rows.last().map(|r| r.1));
    let items: Vec<_> = rows
        .into_iter()
        .map(
            |(id, at, actor, role, action, resource_type, resource_id, result, file)| {
                serde_json::json!({
                    "id": id,
                    "at": at,
                    "actor_role": role,
                    "actor_email": actor.and_then(|a| emails.get(&a).cloned()),
                    "is_you": actor == Some(ctx.user_id.into_inner()),
                    "action": action,
                    "resource_type": resource_type,
                    "resource_id": resource_id,
                    "result": result,
                    "file": file,
                })
            },
        )
        .collect();
    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({ "items": items, "next_before": next_before }),
    }))
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct NotificationQuery {
    /// Server time from the previous response; absent = the last 24 hours.
    pub since: Option<DateTime<Utc>>,
}

/// What an Admin does that no other Admin needs a notice of, besides record
/// views. The Activity Log still shows all of it.
const QUIET_ACTIONS: &[&str] = &[
    "ADMIN_SIGNED_IN",
    "SESSION_REVOKED",
    "ADMIN_PHOTO_CHANGED",
    "ADMIN_PHOTO_REMOVED",
    "PROGRAMME_RESULTS_EXPORTED",
    "REFERRALS_BY_PEER_EXPORTED",
];

/// Non-Admin events every Admin should hear about. Admin actions by other
/// Admins are always included (except [`QUIET_ACTIONS`] and record views).
const ATTENTION_ACTIONS: &[&str] = &[
    "DOCTOR_PROFILE_CREATED",
    "PEER_NAVIGATOR_CREATED",
    // A checked Doctor or Peer Navigator asked for a new name.
    "NAME_CHANGE_REQUESTED",
    "DATA_RIGHTS_ERASURE_REQUESTED",
    // Written by the patient's own request (data_rights_handlers::submit).
    "ACCOUNT_DELETION_REQUESTED",
    "PATIENT_DATA_REQUESTED",
    "AUTH_ROLE_MISMATCH",
    "CONCURRENT_LIVE_PARTICIPATION_DETECTED",
];

#[derive(sqlx::FromRow)]
struct EventNotice {
    id: Uuid,
    created_at: DateTime<Utc>,
    actor_role: String,
    action: String,
    resource_type: String,
    result: String,
    actor_id: Option<Uuid>,
}

/// A notice, when it happened, and the Admin whose own action it is.
struct Notice {
    at: DateTime<Utc>,
    by: Option<Uuid>,
    shown: serde_json::Value,
}

/// The notices of the last day, or of the last 7 for somebody who was away
/// longer, read once for every Admin.
struct Notices {
    /// Taken before reading: whoever asks again from here misses nothing.
    read_at: DateTime<Utc>,
    items: Vec<Notice>,
    open_data_requests: i64,
}

/// GET /api/v1/admin/notifications — pop-up notifications for every Admin
/// (product owner, 2026-11-14): other Admins' actions, new doctor
/// applications, new grievances, patients' account and data requests, new app
/// incidents and security events since `since`, and how many of those
/// requests still wait for an answer, however old they are. Carries no patient names, complaint text or error details; the
/// grievance is identified by its number and the incident by severity and
/// component only.
pub async fn notifications(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<NotificationQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewLogs)?;
    let day = chrono::Duration::days(1);
    let asked = q.since.filter(|s| *s <= Utc::now());
    let long_away = asked.is_some_and(|s| s < Utc::now() - day);
    let (span, question) = if long_away {
        (day * 7, "week")
    } else {
        (day, "day")
    };
    let (db, me) = (state.clone(), ctx.clone());
    let read = move || read_notices(db, me, span);
    let shared = &state.shared_answers;
    let notices = shared.get(Area::Notices, question, read).await?;
    let first = notices.read_at - span;
    let since = asked.map_or(first, |s| s.max(first));
    // Nobody is told of what they did themselves.
    let me = Some(ctx.user_id.into_inner());
    let new = notices.items.iter().filter(|n| n.at > since && n.by != me);
    let items: Vec<&serde_json::Value> = new.take(60).map(|n| &n.shown).collect();
    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({
            "items": items,
            "open_data_requests": notices.open_data_requests,
            "server_time": notices.read_at,
        }),
    }))
}

async fn read_notices(
    state: AppState,
    ctx: AuthContext,
    span: chrono::Duration,
) -> Result<Notices, AppError> {
    let read_at = Utc::now();
    let since = read_at - span;
    let attention: Vec<String> = ATTENTION_ACTIONS.iter().map(|s| s.to_string()).collect();
    let quiet: Vec<String> = QUIET_ACTIONS.iter().map(|s| s.to_string()).collect();

    let mut tx = state.begin_authed(&ctx).await?;
    // The newest of each person: whoever asks does not see their own, and
    // still gets the newest of everybody else.
    let events: Vec<EventNotice> = sqlx::query_as(
        "SELECT id, created_at, actor_role, action, resource_type, result, actor_id \
         FROM (SELECT id, created_at, actor_role::text, action, resource_type, result, actor_id, \
                      row_number() OVER (PARTITION BY actor_id ORDER BY created_at DESC, id DESC) AS nth \
                 FROM audit_events \
                WHERE created_at > $1 \
                  AND ((actor_role = 'ADMIN' AND actor_id IS NOT NULL \
                        AND action <> ALL($3) AND right(action, 7) <> '_VIEWED' \
                        AND result = 'SUCCESS') \
                       OR action = ANY($2))) e \
         WHERE nth <= 50 ORDER BY created_at DESC, id DESC LIMIT 1000",
    )
    .bind(since)
    .bind(&attention)
    .bind(&quiet)
    .fetch_all(&mut *tx)
    .await?;
    let grievances: Vec<(Uuid, DateTime<Utc>, String)> = sqlx::query_as(
        "SELECT id, created_at, grievance_number FROM grievance_reports \
         WHERE created_at > $1 ORDER BY created_at DESC LIMIT 20",
    )
    .bind(since)
    .fetch_all(&mut *tx)
    .await?;
    let incidents: Vec<(Uuid, DateTime<Utc>, String, String)> = sqlx::query_as(
        // Only incidents that need someone pop up; WARNING/INFO stay on the
        // incident log (refusals and load shedding are context). An incident
        // already resolved or ignored before this poll needs no one. A
        // recurrence that escalates gets a new row (system_error::persist),
        // so it is new here and alerts; plain recurrences only raise the
        // count on the row already notified, which never alerts again.
        "SELECT id, logged_at, severity::text, COALESCE(component, subsystem::text, 'app') FROM system_error_logs \
         WHERE logged_at > $1 AND severity IN ('ERROR', 'CRITICAL') \
           AND status IN ('OPEN', 'ACKNOWLEDGED') ORDER BY logged_at DESC LIMIT 20",
    )
    .bind(since)
    .fetch_all(&mut *tx)
    .await?;
    let open_data_requests: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM patient_data_requests WHERE status IN ('SUBMITTED', 'IN_REVIEW')",
    )
    .fetch_one(&mut *tx)
    .await?;
    tx.commit().await?;

    let admin_ids: Vec<Uuid> = events.iter().filter_map(|e| e.actor_id).collect();
    let emails: HashMap<Uuid, String> = if admin_ids.is_empty() {
        HashMap::new()
    } else {
        sqlx::query_as::<_, (Uuid, Option<String>)>(
            "SELECT id, email FROM users WHERE id = ANY($1) AND role='ADMIN'",
        )
        .bind(&admin_ids)
        .fetch_all(&state.auth_db)
        .await?
        .into_iter()
        .filter_map(|(id, email)| email.map(|e| (id, e)))
        .collect()
    };

    let mut items: Vec<Notice> = Vec::new();
    for e in events {
        items.push(Notice {
            at: e.created_at,
            by: e.actor_id,
            shown: serde_json::json!({
                "id": e.id, "kind": "activity", "at": e.created_at, "action": e.action,
                "resource_type": e.resource_type, "result": e.result, "actor_role": e.actor_role,
                "actor_email": e.actor_id.and_then(|a| emails.get(&a).cloned()),
            }),
        });
    }
    for (id, at, number) in grievances {
        let shown = serde_json::json!({
            "id": id, "kind": "grievance", "at": at, "grievance_number": number,
        });
        items.push(Notice {
            at,
            by: None,
            shown,
        });
    }
    for (id, at, severity, component) in incidents {
        let shown = serde_json::json!({
            "id": id, "kind": "incident", "at": at, "severity": severity, "component": component,
        });
        items.push(Notice {
            at,
            by: None,
            shown,
        });
    }
    items.sort_by_key(|notice| std::cmp::Reverse(notice.at));
    Ok(Notices {
        read_at,
        items,
        open_data_requests,
    })
}

/// Records that an Admin opened a record the console already had loaded
/// (a patient, a doctor, a Peer Navigator), so viewing leaves an audit row
/// even when no detail request reaches the server.
#[derive(Deserialize)]
pub struct RecordViewRequest {
    pub resource_type: String,
    pub resource_id: Uuid,
}

/// `POST /admin/audit/views`
pub async fn record_view(
    State(state): State<AppState>,
    ctx: AuthContext,
    Json(body): Json<RecordViewRequest>,
) -> Result<impl IntoResponse, AppError> {
    if !ctx.is_founding_admin() {
        return Err(AppError::Forbidden("Admins only.".into()));
    }
    let action = match body.resource_type.as_str() {
        "PATIENT" => "PATIENT_RECORD_VIEWED",
        "DOCTOR_PROFILE" => "DOCTOR_RECORD_VIEWED",
        "PEER_NAVIGATOR" => "PEER_NAVIGATOR_RECORD_VIEWED",
        _ => return Err(AppError::Validation("Unknown record type.".into())),
    };
    crate::services::audit_service::AuditService::log(
        &state,
        &ctx,
        crate::services::audit_service::AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            action,
            body.resource_type.as_str(),
            Some(body.resource_id),
            "SUCCESS",
        ),
    )
    .await?;
    Ok(Json(
        serde_json::json!({ "success": true, "data": { "recorded": true } }),
    ))
}

/// A directory of people that Admin Web can save as a PDF.
#[derive(Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum ExportedDirectory {
    Patients,
    Doctors,
    PeerNavigators,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RecordExportRequest {
    pub directory: ExportedDirectory,
    /// People in the file.
    pub rows: u32,
    /// First and last letter of their names, when not everybody is in it.
    pub names_from: Option<char>,
    pub names_to: Option<char>,
    pub current_password: String,
}

/// `POST /admin/audit/exports`: an Admin is about to save a directory as a
/// PDF. The file takes people's details out of the system, so each one needs
/// the Admin's password, whatever was confirmed before, and leaves an audit
/// row. Admin Web makes the file only after this succeeds.
pub async fn record_export(
    State(state): State<AppState>,
    ctx: AuthContext,
    Json(body): Json<RecordExportRequest>,
) -> Result<impl IntoResponse, AppError> {
    let (allowed, action, resource) = match body.directory {
        ExportedDirectory::Patients => (
            Action::ViewPatientDirectory,
            "PATIENT_DIRECTORY_EXPORTED",
            "PATIENT",
        ),
        ExportedDirectory::Doctors => (
            Action::ViewDoctorDossier,
            "DOCTOR_DIRECTORY_EXPORTED",
            "DOCTOR_PROFILE",
        ),
        ExportedDirectory::PeerNavigators => (
            Action::ManagePeerNavigators,
            "PEER_DIRECTORY_EXPORTED",
            "PEER_NAVIGATOR",
        ),
    };
    abac::authorize(&ctx, allowed)?;
    if !(1..=100_000).contains(&body.rows) {
        return Err(AppError::Validation(
            "There is nothing to download in this directory.".into(),
        ));
    }
    let mut file = serde_json::json!({ "rows": body.rows });
    if let Some(names) = super::admin_handlers::letters_asked(body.names_from, body.names_to)? {
        file["names"] = serde_json::json!(names);
    }
    crate::services::admin_step_up::confirm_password(
        &state,
        &ctx,
        &body.current_password,
        "DIRECTORY_EXPORT",
    )
    .await?;
    crate::services::audit_service::AuditService::log(
        &state,
        &ctx,
        crate::services::audit_service::AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            action,
            resource,
            None,
            "SUCCESS",
        )
        .with_after(file),
    )
    .await?;
    Ok(Json(
        serde_json::json!({ "success": true, "data": { "recorded": true } }),
    ))
}

/// A file Admin Web makes of what a page shows.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum ExportedReport {
    /// The dashboard.
    ProgrammeResults,
    /// "All peers", opened from the dashboard.
    ReferralsByPeer,
    /// App Errors & Incidents.
    IncidentLog,
}

#[derive(Debug, Clone, Copy, Deserialize, Serialize)]
#[serde(rename_all = "UPPERCASE")]
pub enum FileKind {
    Pdf,
    Xlsx,
    Csv,
    Json,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RecordReportRequest {
    pub report: ExportedReport,
    pub kind: FileKind,
    /// Peer Navigators or incidents in the file.
    pub rows: Option<u32>,
    /// The period and the county on the dashboard, as it asked for them.
    pub days: Option<i64>,
    pub period: Option<String>,
    pub from: Option<NaiveDate>,
    pub to: Option<NaiveDate>,
    pub county: Option<String>,
}

/// `POST /admin/audit/report-exports`: an Admin is about to save a page as a
/// file. No password, since no patient is named in it, but an audit row that
/// says which page, which kind of file and what it covers. Admin Web makes the
/// file only after this succeeds.
pub async fn record_report_export(
    State(state): State<AppState>,
    ctx: AuthContext,
    Json(body): Json<RecordReportRequest>,
) -> Result<impl IntoResponse, AppError> {
    let (allowed, action, resource) = match body.report {
        ExportedReport::ProgrammeResults => (
            Action::ExportProgrammeReport,
            "PROGRAMME_RESULTS_EXPORTED",
            "PROGRAMME_REPORT",
        ),
        ExportedReport::ReferralsByPeer => (
            Action::ExportProgrammeReport,
            "REFERRALS_BY_PEER_EXPORTED",
            "PROGRAMME_REPORT",
        ),
        ExportedReport::IncidentLog => (
            Action::ViewSystemErrors,
            "INCIDENT_LOG_EXPORTED",
            "SYSTEM_ERROR_LOG",
        ),
    };
    abac::authorize(&ctx, allowed)?;
    let mut file = if body.report == ExportedReport::IncidentLog {
        serde_json::json!({})
    } else {
        super::programme_handlers::covered(
            body.days,
            body.period.as_deref(),
            (body.from, body.to),
            body.county.as_deref(),
        )?
    };
    file["kind"] = serde_json::json!(body.kind);
    if let Some(rows) = body.rows {
        file["rows"] = serde_json::json!(rows);
    }
    crate::services::audit_service::AuditService::log(
        &state,
        &ctx,
        crate::services::audit_service::AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            action,
            resource,
            None,
            "SUCCESS",
        )
        .with_after(file),
    )
    .await?;
    Ok(Json(
        serde_json::json!({ "success": true, "data": { "recorded": true } }),
    ))
}

/// A person whose full record Admin Web can save as a file.
#[derive(Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum ExportedRecord {
    Patient,
    DoctorProfile,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RecordFileRequest {
    pub resource_type: ExportedRecord,
    pub resource_id: Uuid,
    pub current_password: String,
}

/// `POST /admin/audit/record-exports`: an Admin is about to save one person's
/// full record ("Export data"). Same rule as [`record_export`]: the password
/// every time, and an audit row that names the record.
pub async fn record_file_export(
    State(state): State<AppState>,
    ctx: AuthContext,
    Json(body): Json<RecordFileRequest>,
) -> Result<impl IntoResponse, AppError> {
    let (allowed, action, resource) = match body.resource_type {
        ExportedRecord::Patient => (
            Action::ViewPatientDossier,
            "PATIENT_RECORD_EXPORTED",
            "PATIENT",
        ),
        ExportedRecord::DoctorProfile => (
            Action::ViewDoctorDossier,
            "DOCTOR_RECORD_EXPORTED",
            "DOCTOR_PROFILE",
        ),
    };
    abac::authorize(&ctx, allowed)?;
    let mut tx = state.begin_authed(&ctx).await?;
    let known = match body.resource_type {
        ExportedRecord::Patient => {
            crate::repository::patient_repo::find_by_id(&mut *tx, body.resource_id.into())
                .await?
                .is_some()
        }
        ExportedRecord::DoctorProfile => {
            crate::repository::doctor_repo::find_by_id(&mut *tx, body.resource_id.into())
                .await?
                .is_some()
        }
    };
    tx.commit().await?;
    if !known {
        return Err(AppError::NotFound("This record no longer exists.".into()));
    }
    crate::services::admin_step_up::confirm_password(
        &state,
        &ctx,
        &body.current_password,
        "RECORD_EXPORT",
    )
    .await?;
    crate::services::audit_service::AuditService::log(
        &state,
        &ctx,
        crate::services::audit_service::AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            action,
            resource,
            Some(body.resource_id),
            "SUCCESS",
        ),
    )
    .await?;
    Ok(Json(
        serde_json::json!({ "success": true, "data": { "recorded": true } }),
    ))
}
