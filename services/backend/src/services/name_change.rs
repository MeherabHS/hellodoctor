// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! A new name of a Doctor or Peer Navigator who was already checked waits for
//! an Admin (2026-12-28; migration
//! `20261228000004_additive_name_change_requests`). Patients go on seeing the
//! name that was compared with the register. Before the first check the name
//! is the person's own to correct.

use crate::auth_context::AuthContext;
use crate::error::AppError;
use crate::services::{AuditLogEntry, AuditService};
use sqlx::PgConnection;
use uuid::Uuid;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Person {
    Doctor,
    Peer,
}

impl Person {
    fn table(self) -> &'static str {
        match self {
            Self::Doctor => "doctor_profiles",
            Self::Peer => "peer_profiles",
        }
    }
    fn status(self) -> &'static str {
        match self {
            Self::Doctor => "professional_verification_status",
            Self::Peer => "approval_status",
        }
    }
    pub fn resource(self) -> &'static str {
        match self {
            Self::Doctor => "DOCTOR_PROFILE",
            Self::Peer => "PEER_NAVIGATOR",
        }
    }
}

/// Saves the caller's own new name, or puts it before an Admin. Answers the
/// name that now waits, if any. Sending the same name again changes nothing.
pub async fn save(
    tx: &mut PgConnection,
    ctx: &AuthContext,
    person: Person,
    name: &str,
) -> Result<Option<String>, AppError> {
    let (table, status) = (person.table(), person.status());
    // Locked, so a check that ends at the same moment counts.
    let row: Option<(Uuid, String, String)> = sqlx::query_as(&format!(
        "SELECT id, full_name, {status}::text FROM {table} WHERE user_id=$1 FOR UPDATE"
    ))
    .bind(ctx.user_id)
    .fetch_optional(&mut *tx)
    .await?;
    let (id, old_name, status) =
        row.ok_or_else(|| AppError::NotFound("Profile not found.".into()))?;
    if name == old_name {
        return waiting(tx, ctx).await;
    }
    crate::domain::validation::validate_person_name(name)?;
    // Withdrawn and suspended people were checked too, and may come back.
    if !["VERIFIED", "REVOKED", "APPROVED", "SUSPENDED"].contains(&status.as_str()) {
        sqlx::query(&format!(
            "UPDATE {table} SET full_name=$2, updated_at=clock_timestamp() WHERE id=$1"
        ))
        .bind(id)
        .bind(name)
        .execute(&mut *tx)
        .await?;
        return Ok(None);
    }
    match waiting(tx, ctx).await? {
        Some(earlier) if earlier == name => return Ok(Some(earlier)),
        Some(_) => {
            return Err(AppError::Conflict(
                "Your earlier name change is still being checked.".into(),
            ))
        }
        None => {}
    }
    if !(2..=120).contains(&name.chars().count()) {
        return Err(AppError::Validation(
            "Full name must contain 2-120 characters.".into(),
        ));
    }
    sqlx::query("INSERT INTO name_change_requests(user_id,old_name,new_name) VALUES($1,$2,$3)")
        .bind(ctx.user_id)
        .bind(old_name)
        .bind(name)
        .execute(&mut *tx)
        .await?;
    // Tells every Admin (`activity_handlers::ATTENTION_ACTIONS`). The names
    // stay out of the log, which outlives a deleted account.
    AuditService::log_in_tx(
        &mut *tx,
        AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            "NAME_CHANGE_REQUESTED",
            person.resource(),
            Some(id),
            "SUCCESS",
        ),
    )
    .await?;
    Ok(Some(name.to_owned()))
}

/// The caller's own new name that still waits for an Admin.
pub async fn waiting(
    conn: &mut PgConnection,
    ctx: &AuthContext,
) -> Result<Option<String>, AppError> {
    let name = sqlx::query_scalar(
        "SELECT new_name FROM name_change_requests WHERE user_id=$1 AND status='PENDING'",
    )
    .bind(ctx.user_id)
    .fetch_optional(conn)
    .await?;
    Ok(name)
}

/// An Admin's decision. Answers whose name it was: kind of person, profile
/// and account.
pub async fn decide(
    tx: &mut PgConnection,
    ctx: &AuthContext,
    request: Uuid,
    approve: bool,
    note: Option<&str>,
) -> Result<(Person, Uuid), AppError> {
    let row: Option<(crate::domain::ids::UserId, String)> = sqlx::query_as(
        "SELECT user_id, new_name FROM name_change_requests \
          WHERE id=$1 AND status='PENDING' FOR UPDATE",
    )
    .bind(request)
    .fetch_optional(&mut *tx)
    .await?;
    let (user, name) = row.ok_or_else(|| {
        AppError::Conflict("This name change is no longer waiting for a decision.".into())
    })?;
    let mut found = None;
    for person in [Person::Doctor, Person::Peer] {
        let table = person.table();
        // Without an approval the profile is only looked up.
        let sql = if approve {
            format!(
                "UPDATE {table} SET full_name=$2, updated_at=clock_timestamp() \
                  WHERE user_id=$1 RETURNING id"
            )
        } else {
            format!("SELECT id FROM {table} WHERE user_id=$1 AND $2::text IS NOT NULL")
        };
        let id: Option<Uuid> = sqlx::query_scalar(&sql)
            .bind(user)
            .bind(&name)
            .fetch_optional(&mut *tx)
            .await?;
        if let Some(id) = id {
            found = Some((person, id));
            break;
        }
    }
    let (person, profile) = found.ok_or_else(|| AppError::NotFound("Profile not found.".into()))?;
    sqlx::query(
        "UPDATE name_change_requests SET status=$2, decided_by=$3, \
                decided_at=clock_timestamp(), note=$4 WHERE id=$1",
    )
    .bind(request)
    .bind(if approve { "APPROVED" } else { "REJECTED" })
    .bind(ctx.user_id)
    .bind(note)
    .execute(&mut *tx)
    .await?;
    crate::services::NotificationService::notify_name_change_decided(
        &mut *tx, user, request, approve, note,
    )
    .await?;
    AuditService::log_in_tx(
        &mut *tx,
        AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            if approve {
                "NAME_CHANGE_APPROVED"
            } else {
                "NAME_CHANGE_REJECTED"
            },
            person.resource(),
            Some(profile),
            "SUCCESS",
        ),
    )
    .await?;
    Ok((person, profile))
}
