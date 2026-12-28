// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::domain::ids::UserId;
use crate::domain::models::AuditEvent;
use sqlx::PgExecutor;
use uuid::Uuid;

pub async fn insert<'e, E: PgExecutor<'e>>(
    executor: E,
    event: &AuditEvent,
) -> Result<(), sqlx::Error> {
    // Tells the Admin audit layer this request wrote its own audit row.
    crate::api::middleware::admin_audit::mark_audited();
    sqlx::query(
        "INSERT INTO audit_events (id, actor_id, actor_role, action, resource_type, resource_id, session_id, request_id, ip_hash, result, reason, before_data, after_data, changed_fields, created_at) \
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15)",
    )
    .bind(event.id)
    .bind(event.actor_id)
    .bind(event.actor_role)
    .bind(&event.action)
    .bind(&event.resource_type)
    .bind(event.resource_id)
    .bind(event.session_id)
    .bind(&event.request_id)
    .bind(&event.ip_hash)
    .bind(&event.result)
    .bind(&event.reason)
    .bind(&event.before_data)
    .bind(&event.after_data)
    .bind(&event.changed_fields)
    .bind(event.created_at)
    .execute(executor)
    .await?;
    Ok(())
}

/// Whether this person already left the same trace on this record in the last
/// five minutes: one opened record loads several parts.
pub async fn done_recently<'e, E: PgExecutor<'e>>(
    executor: E,
    actor: UserId,
    action: &str,
    resource: Uuid,
) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM audit_events WHERE actor_id = $1 AND action = $2 \
         AND resource_id = $3 AND created_at > now() - interval '5 minutes')",
    )
    .bind(actor)
    .bind(action)
    .bind(resource)
    .fetch_one(executor)
    .await
}

pub async fn list_recent<'e, E: PgExecutor<'e>>(
    executor: E,
    limit: i64,
) -> Result<Vec<AuditEvent>, sqlx::Error> {
    sqlx::query_as::<_, AuditEvent>(
        "SELECT id, actor_id, actor_role, action, resource_type, resource_id, session_id, request_id, ip_hash, result, reason, before_data, after_data, changed_fields, created_at \
         FROM audit_events ORDER BY created_at DESC LIMIT $1",
    )
    .bind(limit)
    .fetch_all(executor)
    .await
}

pub async fn count_unresolved<'e, E: PgExecutor<'e>>(executor: E) -> Result<i64, sqlx::Error> {
    let (count,): (i64,) =
        sqlx::query_as("SELECT COUNT(*) FROM audit_events WHERE result IN ('FAILURE', 'ERROR')")
            .fetch_one(executor)
            .await?;
    Ok(count)
}
