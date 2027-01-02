// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Durable, capability-separated erasure. Completion means the login is disabled,
//! sessions revoked, profile scrubbed, device registrations disabled and personal
//! avatar deletion confirmed. Clinical/financial history is retained by its FKs.
//!
//! Everything that belongs to the account goes with it (2026-12-28): the family
//! members a Patient looks after each get a job of their own, and the address
//! leaves the record of sent emails. A Peer Navigator's profile is kept without
//! the person, because Patients' sessions point to it.
use crate::abac::{self, Action};
use crate::auth_context::AuthContext;
use crate::domain::ids::{DoctorProfileId, PatientProfileId, UserId};
use crate::error::AppError;
use crate::repository::{user_repo, AppState, DbRole};
use crate::services::document_storage_service::DocumentStorageService;
use crate::services::{AuditLogEntry, AuditService};
use sqlx::{Acquire, PgConnection, Postgres, Transaction};
use uuid::Uuid;

pub struct DataRightsOutcome {
    pub outcome: &'static str,
    pub job_id: Uuid,
    /// Profiles deleted with this one: a Patient's family members.
    pub family_members: usize,
}
#[derive(sqlx::FromRow)]
struct Job {
    id: Uuid,
    profile_kind: String,
    profile_id: Uuid,
    user_id: Option<UserId>,
    requested_by: UserId,
    state: String,
    outcome: Option<String>,
    photo_key: Option<String>,
    photo_bucket: Option<String>,
}
/// The account is done when each of its profiles is, and only gone without a
/// trace when each of them is.
fn outcome(job_id: Uuid, jobs: &[Job]) -> DataRightsOutcome {
    let all = |wanted: &str| jobs.iter().all(|j| j.outcome.as_deref() == Some(wanted));
    DataRightsOutcome {
        job_id,
        family_members: jobs.len().saturating_sub(1),
        outcome: if jobs.is_empty() || jobs.iter().any(|j| j.state != "COMPLETED") {
            "PENDING"
        } else if all("HARD_DELETED") {
            "HARD_DELETED"
        } else {
            "ANONYMIZED"
        },
    }
}
fn table(kind: &str) -> Result<&'static str, AppError> {
    match kind {
        "PATIENT" => Ok("patient_profiles"),
        "DOCTOR" => Ok("doctor_profiles"),
        "PEER" => Ok("peer_profiles"),
        _ => Err(AppError::Conflict("Invalid erasure subject.".into())),
    }
}
pub(crate) fn short_suffix(id: Uuid) -> String {
    id.simple().to_string()[..12].to_string()
}

/// The login goes: no address, no password, no session. The address also
/// leaves the record of sent emails, and what was not sent yet is not sent.
async fn remove_login(conn: &mut PgConnection, user: UserId) -> Result<(), AppError> {
    let email: Option<Option<String>> = sqlx::query_scalar("SELECT email FROM users WHERE id=$1")
        .bind(user)
        .fetch_optional(&mut *conn)
        .await?;
    if let Some(email) = email.flatten() {
        sqlx::query(
            "UPDATE email_outbox SET recipient_email='', updated_at=now(), \
                    delivery_status=CASE WHEN delivery_status='CREATED' \
                                         THEN 'SUPERSEDED' ELSE delivery_status END \
              WHERE lower(recipient_email)=lower($1)",
        )
        .bind(email)
        .execute(&mut *conn)
        .await?;
    }
    let phone = format!("ERASED{}", short_suffix(user.into_inner()));
    user_repo::anonymize_and_deactivate(&mut *conn, user, &phone).await?;
    sqlx::query(
        "UPDATE auth_sessions SET revoked_at=COALESCE(revoked_at,clock_timestamp()) WHERE user_id=$1",
    )
    .bind(user)
    .execute(&mut *conn)
    .await?;
    Ok(())
}

/// Remediation E1: re-applies the exact same login-deactivation and
/// session-revocation mutations as `deactivate_step` (`remove_login`, never a
/// second hand-rolled delete path), for a user whose `account_erasure_jobs`
/// row does not exist in a restored database because the restore predates the
/// original erasure.
/// Device-token disabling is a separate call (`disable_device_tokens_for`
/// below) mirroring `disable_devices_step`'s own separate transaction — this
/// function makes no atomicity claim beyond its own single update statement.
/// Called only from `dr_reconciliation`, itself only ever invoked by the
/// operator-run `dr_reconcile` tool, never from an HTTP handler.
pub(crate) async fn reapply_erasure_deactivation_for_resurrected_account(
    state: &AppState,
    user: UserId,
) -> Result<(), AppError> {
    let ctx = AuthContext::system();
    let mut tx = state.begin_authed_as(&ctx, DbRole::AuthWorker).await?;
    remove_login(&mut tx, user).await?;
    AuditService::log_in_tx(
        &mut *tx,
        AuditLogEntry::new(
            None,
            ctx.role,
            "DR_RECONCILIATION_REAPPLIED_ERASURE",
            "USER",
            Some(user.into_inner()),
            "SUCCESS",
        )
        .with_reason(Some(
            "Disaster-recovery reconciliation found this account active in a restored \
             database despite a prior completed erasure recorded in the external journal."
                .into(),
        )),
    )
    .await?;
    tx.commit().await?;
    Ok(())
}

/// Queues the rest of the erasure (profile and photo) of an account a restore
/// brought back: its original job is newer than the restored database. Who
/// asked for it is not known here, so the person counts as the requester. The
/// family members follow from the Patient's own job (`family_step`).
pub(crate) async fn queue_erasure_of_resurrected_account(
    state: &AppState,
    user: UserId,
) -> Result<(), AppError> {
    let mut tx = state.begin_authed(&AuthContext::system()).await?;
    queue_profiles_of(&mut tx, user).await?;
    tx.commit().await?;
    Ok(())
}

/// One job for the profile of this account; the person counts as the requester.
async fn queue_profiles_of(conn: &mut PgConnection, user: UserId) -> Result<Vec<Uuid>, AppError> {
    let mut jobs = Vec::new();
    for kind in ["PATIENT", "DOCTOR", "PEER"] {
        let sql = format!(
            "INSERT INTO account_erasure_jobs(id,profile_kind,profile_id,user_id,requested_by,photo_key,photo_bucket) \
             SELECT gen_random_uuid(),$2,id,user_id,user_id,profile_picture_object_key,profile_picture_bucket \
               FROM {} WHERE user_id=$1 ON CONFLICT (profile_kind,profile_id) DO NOTHING RETURNING id",
            table(kind)?
        );
        let queued: Vec<Uuid> = sqlx::query_scalar(&sql)
            .bind(user)
            .bind(kind)
            .fetch_all(&mut *conn)
            .await?;
        jobs.extend(queued);
    }
    Ok(jobs)
}

/// Queues the deletion of a sign-up that nobody ever confirmed; see
/// [`super::unconfirmed_sign_up`]. The caller commits, then runs the jobs.
/// `accounts` belongs to the sign-in worker: the API's own role may write an
/// audit row only for somebody who is signed in, and here nobody is.
pub(crate) async fn queue_abandoned_sign_up(
    conn: &mut PgConnection,
    accounts: &mut PgConnection,
    user: UserId,
) -> Result<Vec<Uuid>, AppError> {
    lock_account_registration(conn, user).await?;
    let jobs = queue_profiles_of(conn, user).await?;
    for job in &jobs {
        AuditService::log_in_tx(
            &mut *accounts,
            AuditLogEntry::new(
                None,
                AuthContext::system().role,
                "DATA_RIGHTS_ERASURE_REQUESTED",
                "ERASURE_JOB",
                Some(*job),
                "SUCCESS",
            )
            .with_reason(Some(
                "A sign-up that was never confirmed made room for a new one.".into(),
            )),
        )
        .await?;
    }
    Ok(jobs)
}

/// Runs a queued deletion now. What fails is tried again by the scheduler.
pub(crate) async fn run_job(state: &AppState, id: Uuid) {
    match claim_job(state, Some(id)).await {
        Ok(Some(claim)) => process_claim(state, id, claim).await,
        Ok(None) => {}
        Err(_) => {
            metrics::counter!("account_erasure_retry_total").increment(1);
        }
    }
}

/// Disables any still-enabled device/push tokens of an account that is
/// switched off, or erased and brought back by a restore, mirroring
/// `disable_devices_step` exactly.
pub(crate) async fn disable_device_tokens(state: &AppState, user: UserId) -> Result<(), AppError> {
    let ctx = AuthContext::system();
    let mut tx = state.begin_authed_as(&ctx, DbRole::SystemWorker).await?;
    sqlx::query(
        "UPDATE notification_device_tokens SET enabled=false,updated_at=clock_timestamp() WHERE user_id=$1 AND enabled",
    )
    .bind(user)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(())
}

// Registration and durable erasure intent serialize on the account identity.
// A request authenticated earlier must not re-enable devices after intent.
async fn lock_account_registration(conn: &mut PgConnection, user: UserId) -> Result<(), AppError> {
    sqlx::query("SELECT pg_advisory_xact_lock(62031,hashtext($1::uuid::text))")
        .bind(user)
        .execute(conn)
        .await?;
    Ok(())
}
pub(crate) async fn guard_device_registration(
    conn: &mut PgConnection,
    user: UserId,
) -> Result<(), AppError> {
    lock_account_registration(conn, user).await?;
    if is_being_erased(conn, user).await? {
        return Err(AppError::Forbidden(
            "Device registration is unavailable for this account.".into(),
        ));
    }
    Ok(())
}
async fn is_being_erased(conn: &mut PgConnection, user: UserId) -> Result<bool, AppError> {
    let erasing =
        sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM account_erasure_jobs WHERE user_id=$1)")
            .bind(user)
            .fetch_one(conn)
            .await?;
    Ok(erasing)
}
/// Asked after a family member was added, in the same transaction: the new row
/// holds the Patient's profile, which a deletion request locks. So either the
/// deletion finds the family member, or the family member is refused here.
pub(crate) async fn guard_family_member(
    conn: &mut PgConnection,
    user: UserId,
) -> Result<(), AppError> {
    if is_being_erased(conn, user).await? {
        return Err(AppError::Forbidden("This account is being deleted.".into()));
    }
    Ok(())
}
/// A deleted Peer Navigator's profile never goes before Patients again.
pub(crate) async fn guard_peer_decision(
    conn: &mut PgConnection,
    peer: Uuid,
) -> Result<(), AppError> {
    let erased: bool = sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM account_erasure_jobs WHERE profile_kind='PEER' AND profile_id=$1)",
    )
    .bind(peer)
    .fetch_one(conn)
    .await?;
    if erased {
        return Err(AppError::Conflict("This account was deleted.".into()));
    }
    Ok(())
}

pub async fn execute_patient_erasure(
    state: &AppState,
    ctx: &AuthContext,
    id: PatientProfileId,
    _reason: &str,
) -> Result<DataRightsOutcome, AppError> {
    request(state, ctx, id.into_inner(), "PATIENT").await
}
pub async fn execute_doctor_erasure(
    state: &AppState,
    ctx: &AuthContext,
    id: DoctorProfileId,
    _reason: &str,
) -> Result<DataRightsOutcome, AppError> {
    request(state, ctx, id.into_inner(), "DOCTOR").await
}
pub async fn execute_peer_erasure(
    state: &AppState,
    ctx: &AuthContext,
    id: Uuid,
    _reason: &str,
) -> Result<DataRightsOutcome, AppError> {
    request(state, ctx, id, "PEER").await
}
async fn request(
    state: &AppState,
    ctx: &AuthContext,
    profile: Uuid,
    kind: &str,
) -> Result<DataRightsOutcome, AppError> {
    abac::authorize(ctx, Action::ExecuteDataRightsAction)?;
    let mut tx = state.begin_authed(ctx).await?;
    super::profile_picture_service::lock_profile_picture(&mut *tx, profile).await?;
    let existing: Option<Job> = sqlx::query_as(
        "SELECT * FROM account_erasure_jobs WHERE profile_kind=$1 AND profile_id=$2",
    )
    .bind(kind)
    .bind(profile)
    .fetch_optional(&mut *tx)
    .await?;
    let id = if let Some(existing) = existing {
        existing.id
    } else {
        let sql = format!("SELECT user_id,profile_picture_object_key,profile_picture_bucket FROM {} WHERE id=$1 FOR UPDATE",table(kind)?);
        let row: Option<(Option<UserId>, Option<String>, Option<String>)> = sqlx::query_as(&sql)
            .bind(profile)
            .fetch_optional(&mut *tx)
            .await?;
        let (user, key, bucket) =
            row.ok_or_else(|| AppError::NotFound("Profile not found.".into()))?;
        if let Some(user) = user {
            lock_account_registration(&mut tx, user).await?;
        }
        let id = Uuid::new_v4();
        sqlx::query("INSERT INTO account_erasure_jobs(id,profile_kind,profile_id,user_id,requested_by,photo_key,photo_bucket) VALUES($1,$2,$3,$4,$5,$6,$7)")
            .bind(id).bind(kind).bind(profile).bind(user).bind(ctx.user_id).bind(key).bind(bucket).execute(&mut *tx).await?;
        AuditService::log_in_tx(
            &mut *tx,
            AuditLogEntry::new(
                Some(ctx.user_id),
                ctx.role,
                "DATA_RIGHTS_ERASURE_REQUESTED",
                "ERASURE_JOB",
                Some(id),
                "SUCCESS",
            )
            .with_reason(Some("Authorized account erasure request".into())),
        )
        .await?;
        id
    };
    tx.commit().await?;
    run_job(state, id).await;
    let mut tx = state.begin_authed(ctx).await?;
    // The family's jobs carry the same account.
    let jobs: Vec<Job> = sqlx::query_as(
        "SELECT j.* FROM account_erasure_jobs j JOIN account_erasure_jobs asked ON asked.id=$1 \
          WHERE j.id=asked.id OR j.user_id=asked.user_id",
    )
    .bind(id)
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(outcome(id, &jobs))
}
async fn claim_job(state: &AppState, only: Option<Uuid>) -> Result<Option<Uuid>, AppError> {
    let ctx = AuthContext::system();
    let mut tx = state.begin_authed_as(&ctx, DbRole::SystemWorker).await?;
    let token = Uuid::new_v4();
    let claimed: Option<Uuid> = sqlx::query_scalar("WITH candidate AS (SELECT id FROM account_erasure_jobs WHERE state<>'COMPLETED' AND ($1::uuid IS NULL OR id=$1) AND next_attempt_at<=clock_timestamp() AND (lease_until IS NULL OR lease_until<=clock_timestamp()) ORDER BY next_attempt_at,id LIMIT 1 FOR UPDATE SKIP LOCKED) UPDATE account_erasure_jobs j SET claim_id=$2,lease_until=clock_timestamp()+interval '30 seconds',attempts=LEAST(attempts+1,1000000),updated_at=clock_timestamp() FROM candidate c WHERE j.id=c.id RETURNING j.id")
        .bind(only).bind(token).fetch_optional(&mut *tx).await?;
    tx.commit().await?;
    // The worker also needs the selected id when not processing a specific job.
    Ok(claimed.map(|_| token))
}
async fn locked_job(
    tx: &mut Transaction<'_, Postgres>,
    id: Uuid,
    claim: Uuid,
) -> Result<Job, AppError> {
    sqlx::query_as("SELECT * FROM account_erasure_jobs WHERE id=$1 AND claim_id=$2 FOR UPDATE")
        .bind(id)
        .bind(claim)
        .fetch_optional(&mut **tx)
        .await?
        .ok_or_else(|| AppError::Conflict("Erasure claim changed; recovery will retry.".into()))
}
async fn deactivate_step(state: &AppState, id: Uuid, claim: Uuid) -> Result<(), AppError> {
    let ctx = AuthContext::system();
    let mut tx = state.begin_authed_as(&ctx, DbRole::AuthWorker).await?;
    let job = locked_job(&mut tx, id, claim).await?;
    if job.state == "PENDING_LOGIN" {
        if let Some(user) = job.user_id {
            remove_login(&mut tx, user).await?;
        }
        sqlx::query("UPDATE account_erasure_jobs SET state='PENDING_PROFILE',updated_at=clock_timestamp() WHERE id=$1")
            .bind(id).execute(&mut *tx).await?;
    }
    tx.commit().await?;
    Ok(())
}
/// The family members a Patient looks after have no account of their own, so
/// nobody could ask for them later. Each gets a job, once the login is gone and
/// no more can be added. Answers the jobs that are still to do.
async fn family_step(state: &AppState, id: Uuid, claim: Uuid) -> Result<Vec<Uuid>, AppError> {
    let ctx = AuthContext::system();
    let mut tx = state.begin_authed(&ctx).await?;
    let job = locked_job(&mut tx, id, claim).await?;
    let mut open = Vec::new();
    if job.profile_kind == "PATIENT" && job.state == "PENDING_PROFILE" && job.user_id.is_some() {
        let family: Vec<Uuid> = sqlx::query_scalar(
            "SELECT id FROM patient_profiles WHERE guardian_patient_id=$1 ORDER BY id",
        )
        .bind(job.profile_id)
        .fetch_all(&mut *tx)
        .await?;
        for member in &family {
            super::profile_picture_service::lock_profile_picture(&mut *tx, *member).await?;
            sqlx::query(
                "INSERT INTO account_erasure_jobs(id,profile_kind,profile_id,user_id,requested_by,photo_key,photo_bucket) \
                 SELECT gen_random_uuid(),'PATIENT',id,$2,$3,profile_picture_object_key,profile_picture_bucket \
                   FROM patient_profiles WHERE id=$1 ON CONFLICT (profile_kind,profile_id) DO NOTHING",
            )
            .bind(member)
            .bind(job.user_id)
            .bind(job.requested_by)
            .execute(&mut *tx)
            .await?;
        }
        open = sqlx::query_scalar(
            "SELECT id FROM account_erasure_jobs \
              WHERE profile_kind='PATIENT' AND profile_id=ANY($1) AND state<>'COMPLETED' \
              ORDER BY id",
        )
        .bind(&family)
        .fetch_all(&mut *tx)
        .await?;
    }
    tx.commit().await?;
    Ok(open)
}
/// `false` if clinical history still points to the profile.
async fn delete_profile(tx: &mut Transaction<'_, Postgres>, job: &Job) -> Result<bool, AppError> {
    let mut savepoint = tx.begin().await?;
    let sql = format!("DELETE FROM {} WHERE id=$1", table(&job.profile_kind)?);
    match sqlx::query(&sql)
        .bind(job.profile_id)
        .execute(&mut *savepoint)
        .await
    {
        Ok(_) => {
            savepoint.commit().await?;
            Ok(true)
        }
        Err(e) if e.as_database_error().and_then(|e| e.code()).as_deref() == Some("23503") => {
            savepoint.rollback().await?;
            Ok(false)
        }
        Err(e) => Err(e.into()),
    }
}
async fn scrub_step(state: &AppState, id: Uuid, claim: Uuid) -> Result<(), AppError> {
    let ctx = AuthContext::system();
    let mut tx = state.begin_authed(&ctx).await?;
    let job = locked_job(&mut tx, id, claim).await?;
    if job.state == "PENDING_PROFILE" {
        super::profile_picture_service::lock_profile_picture(&mut *tx, job.profile_id).await?;
        let deleted = job.profile_kind != "PEER" && delete_profile(&mut tx, &job).await?;
        if !deleted {
            let suffix = short_suffix(job.profile_id);
            if job.profile_kind == "PEER" {
                // Suspended: no Patient sees the profile or can book it.
                sqlx::query("UPDATE peer_profiles SET full_name=$2,organization=NULL,bio=NULL,approval_status='SUSPENDED',approval_note=NULL,profile_picture_object_key=NULL,profile_picture_bucket=NULL,profile_picture_content_hash=NULL,profile_picture_mime_type=NULL,profile_picture_size_bytes=NULL,profile_picture_updated_at=NULL,updated_at=clock_timestamp() WHERE id=$1")
                    .bind(job.profile_id).bind(format!("Deleted Peer {suffix}")).execute(&mut *tx).await?;
            } else if job.profile_kind == "PATIENT" {
                sqlx::query("UPDATE patient_profiles SET full_name=$2,date_of_birth=DATE '1900-01-01',residential_address=NULL,county=NULL,blood_group=NULL,weight_kg=NULL,emergency_contact_phone=NULL,emergency_contact_relation=NULL,profile_picture_object_key=NULL,profile_picture_bucket=NULL,profile_picture_content_hash=NULL,profile_picture_mime_type=NULL,profile_picture_size_bytes=NULL,profile_picture_updated_at=NULL,updated_at=clock_timestamp() WHERE id=$1")
                    .bind(job.profile_id).bind(format!("Deleted Patient {suffix}")).execute(&mut *tx).await?;
            } else {
                sqlx::query("UPDATE doctor_profiles SET full_name=$2,residential_address='[ERASED]',verified_phone=$3,is_on_duty=false,profile_picture_object_key=NULL,profile_picture_bucket=NULL,profile_picture_content_hash=NULL,profile_picture_mime_type=NULL,profile_picture_size_bytes=NULL,profile_picture_updated_at=NULL,updated_at=clock_timestamp() WHERE id=$1")
                    .bind(job.profile_id).bind(format!("Deleted Doctor {suffix}")).bind(format!("ERASED{suffix}")).execute(&mut *tx).await?;
            }
        }
        if job.profile_kind == "PATIENT" {
            // The first name, initial and age range a Peer Navigator was shown.
            sqlx::query("SELECT fn_admin_forget_peer_request_names($1)")
                .bind(job.profile_id)
                .execute(&mut *tx)
                .await?;
        }
        // Both names of a requested name change belong to the person, too. After
        // the profile, so one that was being saved meanwhile is found.
        sqlx::query("DELETE FROM name_change_requests WHERE user_id=$1")
            .bind(job.user_id)
            .execute(&mut *tx)
            .await?;
        sqlx::query("UPDATE account_erasure_jobs SET state='PENDING_MEDIA',outcome=$2,updated_at=clock_timestamp() WHERE id=$1")
            .bind(id).bind(if deleted {"HARD_DELETED"} else {"ANONYMIZED"}).execute(&mut *tx).await?;
    }
    tx.commit().await?;
    // No list kept in memory still has the person's name.
    state.shared_answers.clear();
    Ok(())
}
async fn disable_devices_step(state: &AppState, id: Uuid, claim: Uuid) -> Result<(), AppError> {
    let ctx = AuthContext::system();
    let mut tx = state.begin_authed_as(&ctx, DbRole::SystemWorker).await?;
    let job = locked_job(&mut tx, id, claim).await?;
    if let Some(user) = job.user_id {
        sqlx::query("UPDATE notification_device_tokens SET enabled=false,updated_at=clock_timestamp() WHERE user_id=$1 AND enabled")
            .bind(user).execute(&mut *tx).await?;
    }
    tx.commit().await?;
    Ok(())
}
async fn finish_step(state: &AppState, id: Uuid, claim: Uuid) -> Result<(), AppError> {
    let ctx = AuthContext::system();
    let mut tx = state.begin_authed_as(&ctx, DbRole::SystemWorker).await?;
    let job = locked_job(&mut tx, id, claim).await?;
    if job.state == "PENDING_MEDIA" {
        if let Some(key) = &job.photo_key {
            let prefix = format!(
                "avatars/{}/{}/",
                job.profile_kind.to_lowercase(),
                job.profile_id
            );
            let valid = key
                .strip_prefix(&prefix)
                .and_then(|s| s.strip_suffix(".bin"))
                .is_some_and(|s| Uuid::parse_str(s).is_ok());
            if !valid || job.photo_bucket.as_deref() != Some(state.config.storage_bucket.as_str()) {
                return Err(AppError::Conflict(
                    "Erasure media ownership requires review.".into(),
                ));
            }
            DocumentStorageService::delete_strict(state, key).await?;
        }
        sqlx::query("UPDATE account_erasure_jobs SET state='COMPLETED',claim_id=NULL,lease_until=NULL,last_error_code=NULL,updated_at=clock_timestamp() WHERE id=$1")
            .bind(id).execute(&mut *tx).await?;
        // Remediation E1: durably record erasure *intent* in the same
        // transaction as the completion itself, so a crash between this
        // commit and the external-journal sync never loses the obligation —
        // the outbox row is retried by `dr_reconciliation::sync_outbox_to_journal`
        // until the external, independently-custodied journal confirms it.
        // Only accounts with a login identity are DR-resurrection-relevant;
        // a profile-only erasure with no linked user has nothing to protect.
        if let Some(user) = job.user_id {
            let subject_ref = crate::services::dr_erasure_journal::pseudonymous_subject_ref(
                &user.into_inner().to_string(),
                "hellodoctor-user",
            );
            sqlx::query(
                "INSERT INTO durable_erasure_journal_outbox(erasure_job_id,event_id,subject_ref,state,retention_class) \
                 VALUES ($1,$2,$3,'COMPLETED','clinical-retention') ON CONFLICT (event_id) DO NOTHING",
            )
            .bind(id)
            .bind(format!("erasure:{id}"))
            .bind(subject_ref)
            .execute(&mut *tx)
            .await?;
        }
        let action = match (job.profile_kind.as_str(), job.outcome.as_deref()) {
            ("PATIENT", Some("HARD_DELETED")) => "DATA_RIGHTS_PATIENT_ERASED",
            ("PATIENT", _) => "DATA_RIGHTS_PATIENT_ANONYMIZED",
            ("PEER", _) => "DATA_RIGHTS_PEER_ANONYMIZED",
            ("DOCTOR", Some("HARD_DELETED")) => "DATA_RIGHTS_DOCTOR_ERASED",
            _ => "DATA_RIGHTS_DOCTOR_ANONYMIZED",
        };
        let resource = match job.profile_kind.as_str() {
            "PATIENT" => "PATIENT_PROFILE",
            "PEER" => "PEER_NAVIGATOR",
            _ => "DOCTOR_PROFILE",
        };
        AuditService::log_in_tx(&mut *tx,AuditLogEntry::new(Some(job.requested_by),ctx.role,action,
            resource,Some(job.profile_id),"SUCCESS")
            .with_after(serde_json::json!({"outcome":job.outcome,"login_deactivated":job.user_id.is_some(),"media_cleanup":"CONFIRMED"}))).await?;
    }
    tx.commit().await?;
    Ok(())
}
async fn process_claim(state: &AppState, id: Uuid, claim: Uuid) {
    let result = async {
        deactivate_step(state, id, claim).await?;
        disable_devices_step(state, id, claim).await?;
        // The family first: a profile that others point to cannot go.
        for member in family_step(state, id, claim).await? {
            if let Some(claim) = claim_job(state, Some(member)).await? {
                let result = async {
                    deactivate_step(state, member, claim).await?;
                    scrub_step(state, member, claim).await?;
                    finish_step(state, member, claim).await
                }
                .await;
                settle_claim(state, member, claim, result).await;
            }
        }
        scrub_step(state, id, claim).await?;
        finish_step(state, id, claim).await
    }
    .await;
    settle_claim(state, id, claim, result).await;
}
/// A step that failed leaves its job for the next pass.
async fn settle_claim(state: &AppState, id: Uuid, claim: Uuid, result: Result<(), AppError>) {
    if result.is_err() {
        // Fixed diagnostic code, never raw SQL/storage errors, object keys or PII.
        metrics::counter!("account_erasure_retry_total").increment(1);
        if let Ok(mut tx) = state
            .begin_authed_as(&AuthContext::system(), DbRole::SystemWorker)
            .await
        {
            let _ = sqlx::query("UPDATE account_erasure_jobs SET claim_id=NULL,lease_until=NULL,next_attempt_at=clock_timestamp()+interval '1 minute',last_error_code='ERASURE_STEP_FAILED',updated_at=clock_timestamp() WHERE id=$1 AND claim_id=$2 AND state<>'COMPLETED'")
                .bind(id).bind(claim).execute(&mut *tx).await;
            let _ = tx.commit().await;
        }
    }
}
/// Small recovery pass called by the existing lifecycle scheduler, no new queue.
pub async fn retry_pending_erasures(state: &AppState) -> Result<u64, AppError> {
    let ctx = AuthContext::system();
    let mut tx = state.begin_authed_as(&ctx, DbRole::SystemWorker).await?;
    let ids: Vec<Uuid>=sqlx::query_scalar("SELECT id FROM account_erasure_jobs WHERE state<>'COMPLETED' AND next_attempt_at<=clock_timestamp() AND (lease_until IS NULL OR lease_until<=clock_timestamp()) ORDER BY next_attempt_at,id LIMIT 10")
        .fetch_all(&mut *tx).await?;
    tx.commit().await?;
    let mut attempted = 0;
    for id in ids {
        if let Some(claim) = claim_job(state, Some(id)).await? {
            process_claim(state, id, claim).await;
            attempted += 1;
        }
    }
    Ok(attempted)
}
