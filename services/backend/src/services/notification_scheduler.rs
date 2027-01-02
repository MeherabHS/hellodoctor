// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! DB-backed due-notification worker for the Doctor Engagement extension.
//! Deliberately not a new broker/queue (Redis or otherwise) — per the
//! approved spec, "a simple DB-backed due-notification worker is acceptable
//! at this scale," and this project already has one Redis instance used for
//! rate-limiting/sessions, not a job queue; adding a second responsibility to
//! it (or a third broker entirely) for two low-volume, low-latency-tolerance
//! notification types would be more infrastructure than the problem needs.
//!
//! Each notification pass is idempotent via `notifications.dedup_key`
//! (`notification_repo::insert_if_new`'s `ON CONFLICT DO NOTHING`), so a
//! crashed/restarted worker or two overlapping ticks can never double-create:
//! - Daily consultation-count summary, once per Doctor per Kenya-local
//!   calendar day, at a configurable local time (`AppConfig::
//!   doctor_daily_summary_time_local`).
//! - T-15-minute pre-consultation reminders, created the moment an eligible
//!   appointment enters its `[start - 15m, start)` window (including
//!   immediately, for a booking made with less than 15 minutes' notice —
//!   never a past-dated job, never a duplicate).

use crate::domain::ids::UserId;
use crate::domain::models::Notification;
use crate::repository::notification_repo::{self, PUSH_MAX_ATTEMPTS};
use crate::repository::{campaign_repo, AppState};
use crate::services::background::{JOBS, JOB_LIMIT};
use crate::services::document_storage_service::DocumentStorageService;
use crate::services::notification_service::{nairobi_local_date, nairobi_offset};
use crate::services::notification_transport::{default_push_ttl_seconds, PushOptions, PushOutcome};
use chrono::{DateTime, Datelike, Duration as ChronoDuration, Timelike, Utc};
use std::time::Duration;
use uuid::Uuid;

/// Starts the background scheduler loop. Call once at startup (see
/// `main.rs`), mirroring `system_error::init`'s pattern of a single
/// `tokio::spawn`'d task driven off `AppState`'s existing `system_db` pool —
/// no new connection pool or role is introduced.
pub fn start(state: AppState) {
    if state.config.recovery_mode {
        tracing::warn!(
            "RECOVERY_MODE=true: notification, campaign and reminder scheduler is disabled"
        );
        return;
    }
    for _ in 0..PUSH_WORKERS {
        let state = state.clone();
        tokio::spawn(async move {
            loop {
                let work = run_push_delivery_pass(&state);
                let sent = JOBS.run("push_delivery", JOB_LIMIT, work).await;
                // After a failure (database away) once a minute is enough.
                tokio::time::sleep(if sent { PUSH_PAUSE } else { ROUND }).await;
            }
        });
    }
    let emails = state.clone();
    tokio::spawn(async move {
        let mut interval = tokio::time::interval(ROUND);
        loop {
            interval.tick().await;
            // Phase 1B: durable fallback for transactional email — anything the
            // post-commit `email_dispatch_worker::dispatch_now` fast path missed
            // (process restart, transient failure now past its backoff, a stale
            // lease recovered from a crashed attempt).
            let work = super::email_dispatch_worker::run_transactional_email_dispatch_pass(&emails);
            JOBS.run("email_delivery", EMAIL_JOB_LIMIT, work).await;
        }
    });
    tokio::spawn(async move {
        let mut interval = tokio::time::interval(ROUND);
        loop {
            interval.tick().await;
            run_round(&state).await;
        }
    });
}

/// Time between two rounds of the ordinary jobs.
const ROUND: Duration = Duration::from_secs(60);
/// How long a sender rests when nothing is waiting. A message leaves the phone
/// queue within this time of being saved.
const PUSH_PAUSE: Duration = Duration::from_secs(2);
/// Two, so that one slow answer from the provider does not hold everyone up.
/// Each uses one connection of the system pool while it sends.
const PUSH_WORKERS: usize = 2;

/// Budget of the small jobs that must not hold back the notification passes.
const SMALL_JOB_LIMIT: Duration = Duration::from_secs(5);
/// One email round: up to 50 emails of up to 8 s each when the provider is slow.
const EMAIL_JOB_LIMIT: Duration = Duration::from_secs(450);

/// Every ordinary background job once, one after another, each with its own
/// time limit (`super::background`). Pushes and emails have loops of their own
/// (`start`), so neither waits for the other or for these. A job cut off at
/// its limit is taken up again next round: its open transaction rolls back,
/// and claimed rows come free when their lease ends. `true` when all of them
/// finished.
pub async fn run_round(state: &AppState) -> bool {
    let now = Utc::now();
    let finished = [
        // Isolated CMS pass: slow content storage must not delay the rest.
        JOBS.run(
            "article_media",
            SMALL_JOB_LIMIT,
            super::article_media_service::maintenance(state),
        )
        .await,
        // Account-erasure recovery only; delivery and notification state are unchanged.
        JOBS.run(
            "account_erasure",
            SMALL_JOB_LIMIT,
            super::data_rights_service::retry_pending_erasures(state),
        )
        .await,
        // Remediation E1: copy completed-erasure intent into the
        // externally-custodied journal. Never runs while RECOVERY_MODE is true
        // (`start` returns early), which is correct: no new erasures can be
        // requested in recovery mode either (see global_guard's recovery
        // allowlist).
        JOBS.run(
            "erasure_journal",
            SMALL_JOB_LIMIT,
            super::dr_reconciliation::sync_outbox_to_journal(state),
        )
        .await,
        JOBS.run(
            "consultation_trace",
            JOB_LIMIT,
            super::consultation_trace::maintenance(state),
        )
        .await,
        JOBS.run(
            "expired_uploads",
            JOB_LIMIT,
            run_expired_upload_cleanup(state),
        )
        .await,
        JOBS.run(
            "removed_intake",
            JOB_LIMIT,
            run_intake_removal_cleanup(state),
        )
        .await,
        // Approved security-data retention (expired codes, ended sessions).
        JOBS.run(
            "security_retention",
            JOB_LIMIT,
            super::security_retention::run_if_due(state),
        )
        .await,
        JOBS.run(
            "consultation_presence",
            JOB_LIMIT,
            run_consultation_presence_sweep(state),
        )
        .await,
        JOBS.run("missed_sessions", JOB_LIMIT, run_missed_session_pass(state))
            .await,
        JOBS.run(
            "unanswered_peer_requests",
            JOB_LIMIT,
            run_unanswered_peer_request_pass(state, now),
        )
        .await,
        JOBS.run(
            "daily_summary",
            JOB_LIMIT,
            run_daily_summary_pass(state, now),
        )
        .await,
        JOBS.run("t15_reminder", JOB_LIMIT, run_t15_reminder_pass(state, now))
            .await,
        JOBS.run(
            "consultation_ready",
            JOB_LIMIT,
            run_consultation_ready_pass(state, now),
        )
        .await,
        JOBS.run(
            "rx_window_closing",
            JOB_LIMIT,
            run_rx_window_closing_pass(state, now),
        )
        .await,
        JOBS.run("greeting", JOB_LIMIT, run_greeting_pass(state, now))
            .await,
        JOBS.run(
            "positive_message",
            JOB_LIMIT,
            run_positive_message_pass(state, now),
        )
        .await,
        JOBS.run(
            "health_education",
            JOB_LIMIT,
            run_health_education_pass(state, now),
        )
        .await,
        JOBS.run("birthday", JOB_LIMIT, run_birthday_pass(state, now))
            .await,
        JOBS.run("holiday", JOB_LIMIT, run_holiday_pass(state, now))
            .await,
        JOBS.run("new_article", JOB_LIMIT, run_new_article_pass(state))
            .await,
        JOBS.run("campaigns", JOB_LIMIT, run_campaign_dispatch_pass(state))
            .await,
        JOBS.run("push_queue", JOB_LIMIT, record_push_queue(state))
            .await,
        JOBS.run(
            "redis_memory",
            SMALL_JOB_LIMIT,
            crate::rate_limit::watch_memory(&state.redis),
        )
        .await,
        // Phase 0 email integration: reconciliation only, never a resend —
        // see `email_delivery::run_email_outbox_expiry_sweep`'s doc comment
        // for why OTP email delivery is never retried from here.
        JOBS.run(
            "email_expiry",
            JOB_LIMIT,
            crate::email_delivery::run_email_outbox_expiry_sweep(state),
        )
        .await,
    ];
    finished.into_iter().all(|done| done)
}

const CAMPAIGN_FANOUT_BATCH: i64 = 200;
const CAMPAIGN_FANOUT_MAX_BATCHES_PER_TICK: usize = 10;

/// Milestone 6C — Admin campaign scheduling and dispatch. Promotes due
/// `SCHEDULED` campaigns to `SENDING`, then resumably fans each `SENDING`
/// campaign's eligible audience out into the existing `notifications` outbox
/// — never a second send path, never a direct FCM call from here. Each
/// campaign's own work is claimed via `SELECT ... FOR UPDATE SKIP LOCKED` on
/// its single row (`campaign_repo::lock_sending`), so two overlapping ticks
/// or two backend instances can never fan the same campaign out at once; the
/// per-recipient `dedup_key` (`campaign:{id}:{user_id}`, enforced by
/// `notifications`' own unique index via `notification_repo::insert_if_new`)
/// makes a restart or an overlapping run safe even if it somehow raced
/// anyway. Progress is a keyset cursor over `user_id` (never `OFFSET`), so a
/// row inserted or deleted elsewhere in `patient_profiles`/`doctor_profiles`
/// during a long fan-out cannot cause an eligible recipient to be silently
/// skipped or reprocessed. A campaign is marked `COMPLETED` the instant a
/// batch returns fewer candidates than requested — fan-out completion, which
/// is NOT the same thing as FCM delivery (tracked separately, see
/// `campaign_repo::delivery_stats`).
pub async fn run_campaign_dispatch_pass(state: &AppState) -> Result<(), crate::error::AppError> {
    let ctx = crate::auth_context::AuthContext::system();

    // Promotion: a plain conditional UPDATE is race-safe on its own — a
    // second concurrent promotion attempt for the same row simply matches
    // zero rows once the first has committed.
    {
        let mut tx = state
            .begin_authed_as(&ctx, crate::repository::DbRole::SystemWorker)
            .await?;
        sqlx::query(
            "UPDATE campaigns SET status='SENDING',sending_started_at=COALESCE(sending_started_at,NOW()),version=version+1,updated_at=NOW() \
             WHERE status='SCHEDULED' AND scheduled_for<=NOW()",
        )
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
    }

    let sending_ids: Vec<Uuid> = {
        let mut tx = state
            .begin_authed_as(&ctx, crate::repository::DbRole::SystemWorker)
            .await?;
        let ids = sqlx::query_scalar("SELECT id FROM campaigns WHERE status='SENDING'")
            .fetch_all(&mut *tx)
            .await?;
        tx.commit().await?;
        ids
    };

    let mut outcome = Ok(());
    for campaign_id in sending_ids {
        if let Err(error) = run_one_campaign_fanout(state, &ctx, campaign_id).await {
            tracing::error!(error = ?error, campaign_id = %campaign_id, "campaign fan-out failed");
            outcome = Err(error);
        }
    }
    outcome
}

async fn run_one_campaign_fanout(
    state: &AppState,
    ctx: &crate::auth_context::AuthContext,
    campaign_id: Uuid,
) -> Result<(), crate::error::AppError> {
    let mut tx = state
        .begin_authed_as(ctx, crate::repository::DbRole::SystemWorker)
        .await?;
    // Revalidates campaign state before any dispatch work: if it was paused
    // or cancelled since the caller listed `SENDING` ids, or another worker
    // already holds it, this returns no row and nothing further happens.
    let Some(campaign) = campaign_repo::lock_sending(&mut *tx, campaign_id).await? else {
        tx.rollback().await?;
        return Ok(());
    };
    let (title_en, title_sw, body_en, body_sw) = (
        campaign.title_en.clone(),
        campaign.title_sw.clone(),
        campaign.body_en.clone(),
        campaign.body_sw.clone(),
    );
    let mut cursor = campaign.fanout_cursor;

    for _ in 0..CAMPAIGN_FANOUT_MAX_BATCHES_PER_TICK {
        let candidates = campaign_repo::fanout_candidates(
            &mut *tx,
            campaign.audience,
            cursor,
            CAMPAIGN_FANOUT_BATCH,
        )
        .await?;
        if candidates.is_empty() {
            campaign_repo::complete_fanout(&mut *tx, campaign_id).await?;
            break;
        }
        for candidate in &candidates {
            let (title, body) = if candidate.preferred_language == "sw" {
                (title_sw.as_str(), body_sw.as_str())
            } else {
                (title_en.as_str(), body_en.as_str())
            };
            let dedup_key = format!("campaign:{campaign_id}:{}", candidate.user_id);
            notification_repo::insert_if_new(
                &mut *tx,
                Uuid::new_v4(),
                candidate.user_id,
                "ADMIN_CAMPAIGN",
                title,
                body,
                Some("CAMPAIGN"),
                Some(campaign_id),
                None,
                &dedup_key,
                None,
            )
            .await?;
        }
        let last = candidates.last().expect("checked non-empty above").user_id;
        cursor = Some(last.into_inner());
        campaign_repo::advance_fanout_cursor(&mut *tx, campaign_id, last.into_inner()).await?;
        if (candidates.len() as i64) < CAMPAIGN_FANOUT_BATCH {
            campaign_repo::complete_fanout(&mut *tx, campaign_id).await?;
            break;
        }
    }
    tx.commit().await?;
    Ok(())
}

/// Re-validates a claimed notification against the LIVE authoritative state
/// immediately before dispatch — see the call site's own doc comment for why
/// TTL alone is not sufficient. Every type other than the two time-sensitive
/// ones below is unconditionally eligible: once a `BOOKING_CONFIRMED`
/// happened, it stays a true historical fact forever, so
/// there is nothing to re-check.
async fn is_still_eligible_for_dispatch(
    state: &AppState,
    connection: &mut sqlx::PgConnection,
    row: &notification_repo::DueNotification,
) -> Result<bool, crate::error::AppError> {
    let Some(appointment_id) = row.related_entity_id else {
        return Ok(true);
    };
    match row.notification_type.as_str() {
        "CONSULTATION_READY" => {
            let before_mins = state.config.agora_token_window_before_mins as i32;
            let after_mins = state.config.agora_token_window_after_mins as i32;
            let (eligible,): (bool,) = sqlx::query_as(
                "SELECT EXISTS( \
                   SELECT 1 FROM appointments a \
                     JOIN doctor_schedule_slots s ON s.id = a.slot_id \
                    WHERE a.id = $1 AND a.status = 'CONFIRMED' \
                      AND clock_timestamp() >= s.start_time - make_interval(mins => $2) \
                      AND clock_timestamp() <= s.end_time + make_interval(mins => $3))",
            )
            .bind(appointment_id)
            .bind(before_mins)
            .bind(after_mins)
            .fetch_one(&mut *connection)
            .await?;
            Ok(eligible)
        }
        "CONSULTATION_REJOIN" => {
            let (eligible,): (bool,) = sqlx::query_as(
                "SELECT EXISTS( \
                   SELECT 1 FROM consultation_sessions \
                    WHERE appointment_id = $1 AND recovery_state = 'GRACE_PERIOD' \
                      AND empty_room_deadline > clock_timestamp())",
            )
            .bind(appointment_id)
            .fetch_one(&mut *connection)
            .await?;
            Ok(eligible)
        }
        _ => Ok(true),
    }
}

/// Milestone 3 delivery-time gating outcome. Deliberately computed only at
/// delivery time, never at creation — the in-app inbox row is always
/// created regardless (requirement: "retaining appropriate in-app
/// notification history"), so none of this can ever make a notification
/// vanish from a user's own history, only decide whether/when a push goes
/// out. Only ever reached for `OPERATIONAL`/`ENGAGEMENT` categories —
/// `notification_delivery_gate` returns `Allow` unconditionally for
/// SECURITY/TRANSACTIONAL/CLINICAL, by construction, so essential records
/// can never be suppressed by a marketing opt-out (requirement 9).
enum DeliveryGate {
    Allow,
    SuppressPermanently(&'static str),
    Defer(DateTime<Utc>, &'static str),
    LostClaim,
}

/// The recurring "greeting"-style types, gated by the separate
/// `greeting_notifications_enabled` preference instead of the general
/// `operational_enabled`/`engagement_enabled` toggle those types would
/// otherwise fall under by category — see that preference's own doc comment
/// in `notification_repo`. The daily uplifting message goes with them, so
/// one switch turns all of them off.
const GREETING_TYPES: [&str; 6] = [
    "PATIENT_GREETING",
    "DOCTOR_GREETING",
    "PEER_GREETING",
    "BIRTHDAY_GREETING",
    "HOLIDAY_GREETING",
    "POSITIVE_MESSAGE",
];

/// Decides whether a claimed `OPERATIONAL`/`ENGAGEMENT` row should actually
/// be pushed right now: category/greeting opt-out (and, for a religious
/// holiday, the separate `religious_greetings_enabled` opt-in), then an
/// atomic per-type daily frequency-cap claim, then quiet hours (only for
/// types the registry itself allows to be deferred — `quiet_hours_allowed`;
/// see that column's own seeded values for why T-15 reminders/MAINTENANCE
/// are exempt, satisfying requirement 13).
async fn notification_delivery_gate(
    state: &AppState,
    connection: &mut sqlx::PgConnection,
    row: &notification_repo::DueNotification,
) -> Result<DeliveryGate, crate::error::AppError> {
    if !is_still_eligible_for_dispatch(state, connection, row).await? {
        return Ok(DeliveryGate::SuppressPermanently(
            "Suppressed: no longer eligible at dispatch time",
        ));
    }
    if row.related_entity_type.as_deref() == Some("CAMPAIGN") {
        let status: Option<String> =
            sqlx::query_scalar("SELECT status::text FROM campaigns WHERE id=$1")
                .bind(row.related_entity_id)
                .fetch_optional(&mut *connection)
                .await?;
        match status.as_deref() {
            Some("PAUSED" | "SCHEDULED") => {
                return Ok(DeliveryGate::Defer(
                    Utc::now() + ChronoDuration::seconds(60),
                    "Deferred: campaign delivery paused",
                ))
            }
            Some("SENDING" | "COMPLETED") => {}
            _ => {
                return Ok(DeliveryGate::SuppressPermanently(
                    "Suppressed: campaign is no longer eligible",
                ))
            }
        }
    }
    let type_gate =
        notification_repo::notification_type_gate(&mut *connection, &row.notification_type).await?;
    if type_gate.category != "OPERATIONAL" && type_gate.category != "ENGAGEMENT" {
        return Ok(DeliveryGate::Allow);
    }
    let prefs =
        notification_repo::user_notification_preferences(&mut *connection, row.user_id).await?;
    let now = Utc::now();

    if GREETING_TYPES.contains(&row.notification_type.as_str()) {
        if !prefs.greeting_notifications_enabled {
            return Ok(DeliveryGate::SuppressPermanently(
                "Suppressed: greeting notifications disabled by user preference",
            ));
        }
        if row.notification_type == "HOLIDAY_GREETING" {
            // Religious-origin holidays (Good Friday, Easter Monday,
            // Christmas, Eid al-Fitr, Eid al-Adha) need a second, explicit
            // opt-in — applied identically to every user regardless of role,
            // name or any other signal, never inferred.
            let is_religious = match row.related_entity_id {
                Some(holiday_id) => {
                    notification_repo::holiday_is_religious(&mut *connection, holiday_id)
                        .await?
                        .unwrap_or(false)
                }
                None => false,
            };
            if is_religious && !prefs.religious_greetings_enabled {
                return Ok(DeliveryGate::SuppressPermanently(
                    "Suppressed: religious holiday greetings disabled by user preference",
                ));
            }
        }
    } else if type_gate.category == "OPERATIONAL" && !prefs.operational_enabled {
        return Ok(DeliveryGate::SuppressPermanently(
            "Suppressed: operational notifications disabled by user preference",
        ));
    } else if type_gate.category == "ENGAGEMENT" && !prefs.engagement_enabled {
        return Ok(DeliveryGate::SuppressPermanently(
            "Suppressed: engagement notifications disabled by user preference",
        ));
    }

    if type_gate.quiet_hours_allowed && prefs.quiet_hours_enabled {
        let local_now = now.with_timezone(&nairobi_offset());
        let local_time = local_now.time();
        let start = prefs.quiet_hours_start_local;
        let end = prefs.quiet_hours_end_local;
        let in_quiet_hours = if start <= end {
            local_time >= start && local_time < end
        } else {
            // Overnight range (e.g. 22:00 -> 07:00): "in quiet hours" means
            // on either side of midnight.
            local_time >= start || local_time < end
        };
        if in_quiet_hours {
            let local_today = local_now.date_naive();
            let end_date = if start > end && local_time >= start {
                local_today + chrono::Duration::days(1)
            } else {
                local_today
            };
            let end_utc = end_date
                .and_time(end)
                .and_local_timezone(nairobi_offset())
                .unwrap()
                .with_timezone(&Utc);
            return Ok(DeliveryGate::Defer(
                end_utc,
                "Deferred: recipient quiet hours in effect",
            ));
        }
    }

    // Claim only after quiet-hours evaluation. A deferred row must consume a
    // daily slot on the day it is actually eligible for delivery, rather than
    // reserving yesterday's slot while it waits overnight.
    if !row.frequency_claimed {
        let local_today = nairobi_local_date(now);
        let mut tx = sqlx::Connection::begin(&mut *connection).await?;
        if !notification_repo::renew_delivery_claim(&mut *tx, row.id, row.delivery_claim_token)
            .await?
        {
            return Ok(DeliveryGate::LostClaim);
        }
        let claimed = notification_repo::claim_frequency_slot(
            &mut *tx,
            row.user_id,
            &row.notification_type,
            local_today,
            type_gate.max_per_day,
        )
        .await?;
        if claimed {
            notification_repo::mark_frequency_claimed(&mut *tx, row.id, row.delivery_claim_token)
                .await?;
        }
        tx.commit().await?;
        if !claimed {
            return Ok(DeliveryGate::SuppressPermanently(
                "Suppressed: daily frequency limit reached",
            ));
        }
    }
    Ok(DeliveryGate::Allow)
}

const PUSH_MAX_ROWS: usize = 200;
const PUSH_SEND_TIMEOUT: Duration = Duration::from_secs(45);
const PUSH_HEARTBEAT: Duration = Duration::from_secs(10);

enum DispatchResult {
    Outcome(PushOutcome),
    Blocked(DeliveryGate),
    TokenRevoked,
}

/// Seconds this message is still worth sending; `None` when it never expires.
/// The wait in the queue counts, so a reminder never arrives after its time.
fn useful_for(row: &notification_repo::DueNotification) -> Option<i64> {
    let whole = row.ttl_seconds.or_else(|| {
        let reminder = row.notification_type == "CONSULTATION_REMINDER_15M";
        reminder.then(|| default_push_ttl_seconds(&row.notification_type))
    })?;
    Some(i64::from(whole) - (Utc::now() - row.useful_from).num_seconds())
}

async fn token_still_enabled(
    connection: &mut sqlx::PgConnection,
    row: &notification_repo::DueNotification,
    device_id: Uuid,
    token: &str,
) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM notification_device_tokens WHERE user_id=$1 AND device_id=$2 AND push_token=$3 AND enabled)")
        .bind(row.user_id).bind(device_id).bind(token).fetch_one(connection).await
}

/// Provider IO owns no database transaction. Heartbeats renew the fenced
/// claim and recheck live controls; cancellation drops the provider future.
/// A remote acceptance before cancellation remains fundamentally ambiguous.
async fn send_with_lease(
    state: &AppState,
    connection: &mut sqlx::PgConnection,
    row: &notification_repo::DueNotification,
    device_id: Uuid,
    token: &str,
) -> Result<DispatchResult, crate::error::AppError> {
    // M8-G-13: the Doctor and Patient apps register different Android
    // notification channel sets, so the correct `channel_id` depends on
    // which app will actually receive this push — resolved from the
    // recipient's own role, never trusted from anywhere else.
    let recipient_role: String = sqlx::query_scalar("SELECT role::text FROM users WHERE id=$1")
        .bind(row.user_id)
        .fetch_one(&mut *connection)
        .await?;
    let options = PushOptions {
        notification_id: row.id.to_string(),
        notification_type: row.notification_type.clone(),
        related_entity_type: row.related_entity_type.clone(),
        related_entity_id: row.related_entity_id.map(|id| id.to_string()),
        collapse_key: row.collapse_key.clone(),
        ttl_seconds: useful_for(row).map(|left| left.max(0) as i32),
        recipient_role,
    };
    let send = state
        .notification_transport
        .send_push(token, &row.title, &row.body, &options);
    tokio::pin!(send);
    let deadline = tokio::time::sleep(PUSH_SEND_TIMEOUT);
    tokio::pin!(deadline);
    let mut heartbeat = tokio::time::interval(PUSH_HEARTBEAT);
    heartbeat.tick().await;
    loop {
        tokio::select! {
            biased;
            _ = heartbeat.tick() => {
                if !notification_repo::renew_delivery_claim(&mut *connection,row.id,row.delivery_claim_token).await? {
                    return Ok(DispatchResult::Blocked(DeliveryGate::LostClaim));
                }
                let gate = notification_delivery_gate(state,connection,row).await?;
                if !matches!(gate, DeliveryGate::Allow) { return Ok(DispatchResult::Blocked(gate)); }
                if !token_still_enabled(connection,row,device_id,token).await? { return Ok(DispatchResult::TokenRevoked); }
            }
            _ = &mut deadline => return Ok(DispatchResult::Outcome(PushOutcome::Retryable {
                reason: "Provider acknowledgment timed out; outcome is uncertain".into(),
            })),
            outcome = &mut send => return Ok(DispatchResult::Outcome(outcome)),
        }
    }
}

async fn finish_gate(
    connection: &mut sqlx::PgConnection,
    row: &notification_repo::DueNotification,
    gate: DeliveryGate,
    provider_started: bool,
) -> Result<(), sqlx::Error> {
    let exhausted_deferral = provider_started
        && row.delivery_attempts >= PUSH_MAX_ATTEMPTS
        && matches!(gate, DeliveryGate::Defer(_, _));
    let outcome_metric = match &gate {
        DeliveryGate::Defer(_, _) if exhausted_deferral => {
            "notification_push_permanent_failure_total"
        }
        DeliveryGate::SuppressPermanently(reason) if reason.contains("dispatch time") => {
            "notification_push_stale_suppressed_total"
        }
        DeliveryGate::SuppressPermanently(reason) if reason.contains("campaign") => {
            "notification_push_campaign_suppressed_total"
        }
        DeliveryGate::SuppressPermanently(_) => "notification_push_preference_suppressed_total",
        DeliveryGate::Defer(_, reason) if reason.contains("quiet hours") => {
            "notification_push_quiet_hours_deferred_total"
        }
        DeliveryGate::Defer(_, _) => "notification_push_campaign_deferred_total",
        _ => "notification_push_stale_completion_total",
    };
    let changed = match gate {
        DeliveryGate::SuppressPermanently(reason) => {
            notification_repo::mark_delivery_suppressed(
                connection,
                row.id,
                row.delivery_claim_token,
                reason,
            )
            .await?
        }
        DeliveryGate::Defer(_, _) if exhausted_deferral => {
            notification_repo::mark_delivery_permanent(
                connection,
                row.id,
                row.delivery_claim_token,
                "Delivery retry budget exhausted while deferring an uncertain provider call",
            )
            .await?
        }
        DeliveryGate::Defer(next, reason) => {
            notification_repo::mark_delivery_deferred(
                connection,
                row.id,
                row.delivery_claim_token,
                next,
                reason,
                provider_started,
            )
            .await?
        }
        DeliveryGate::LostClaim => false,
        DeliveryGate::Allow => return Ok(()),
    };
    if changed {
        metrics::counter!(outcome_metric).increment(1);
    } else {
        metrics::counter!("notification_push_stale_completion_total").increment(1);
    }
    Ok(())
}

/// `provider_wait` is raised when the provider asks for a pause.
async fn deliver_claimed(
    state: &AppState,
    claim: &mut notification_repo::DeliveryClaim,
    provider_wait: &mut Option<i64>,
) -> Result<(), crate::error::AppError> {
    let mut row = claim.row.clone();
    let connection = claim.connection();
    if !notification_repo::renew_delivery_claim(&mut *connection, row.id, row.delivery_claim_token)
        .await?
    {
        return Ok(());
    }
    if row.delivery_attempts > PUSH_MAX_ATTEMPTS {
        notification_repo::mark_delivery_permanent(
            connection,
            row.id,
            row.delivery_claim_token,
            "Delivery retry budget exhausted after abandoned claim; inspect uncertain outcome flag",
        )
        .await?;
        return Ok(());
    }
    let gate = if useful_for(&row).is_some_and(|left| left <= 0) {
        DeliveryGate::SuppressPermanently("Suppressed: too late to be useful at dispatch time")
    } else {
        notification_delivery_gate(state, connection, &row).await?
    };
    if !matches!(gate, DeliveryGate::Allow) {
        return Ok(finish_gate(connection, &row, gate, false).await?);
    }
    // The first gate has atomically reserved the frequency slot, if applicable.
    row.frequency_claimed = true;
    let tokens =
        notification_repo::device_tokens::find_enabled_for_user(&mut *connection, row.user_id)
            .await?;
    let mut sent = false;
    let mut retryable = tokens.is_empty();
    let mut provider_message_id = None;
    let mut uncertain = row.delivery_uncertain;
    let mut provider_started = false;
    for (device_id, token) in tokens {
        if !notification_repo::renew_delivery_claim(
            &mut *connection,
            row.id,
            row.delivery_claim_token,
        )
        .await?
        {
            return Ok(());
        }
        let gate = notification_delivery_gate(state, connection, &row).await?;
        if !matches!(gate, DeliveryGate::Allow) {
            if sent {
                break;
            }
            return Ok(finish_gate(connection, &row, gate, provider_started).await?);
        }
        if !token_still_enabled(connection, &row, device_id, &token).await? {
            continue;
        }
        if !notification_repo::begin_provider_send(
            &mut *connection,
            row.id,
            row.delivery_claim_token,
        )
        .await?
        {
            return Ok(());
        }
        provider_started = true;
        let result = send_with_lease(state, connection, &row, device_id, &token).await?;
        if !notification_repo::renew_delivery_claim(
            &mut *connection,
            row.id,
            row.delivery_claim_token,
        )
        .await?
        {
            metrics::counter!("notification_push_stale_completion_total").increment(1);
            return Ok(());
        }
        match result {
            DispatchResult::Blocked(gate) => {
                if sent && !matches!(gate, DeliveryGate::LostClaim) {
                    break;
                }
                return Ok(finish_gate(connection, &row, gate, provider_started).await?);
            }
            DispatchResult::TokenRevoked => {
                uncertain = true;
            }
            DispatchResult::Outcome(PushOutcome::SentToProvider {
                provider_message_id: id,
            }) => {
                sent = true;
                metrics::counter!("notification_push_sent_total").increment(1);
                provider_message_id = provider_message_id.or(id);
            }
            DispatchResult::Outcome(PushOutcome::Permanent { .. }) => {
                let mut tx = sqlx::Connection::begin(&mut *connection).await?;
                // The row lock from renewal fences BOTH token invalidation and
                // uncertainty accounting from cancellation/ownership changes.
                if !notification_repo::renew_delivery_claim(
                    &mut *tx,
                    row.id,
                    row.delivery_claim_token,
                )
                .await?
                {
                    return Ok(());
                }
                notification_repo::record_definite_rejection(
                    &mut *tx,
                    row.id,
                    row.delivery_claim_token,
                    uncertain,
                )
                .await?;
                let disabled = notification_repo::device_tokens::disable_device(
                    &mut *tx,
                    row.user_id,
                    Some(device_id),
                    Some(&token),
                )
                .await?;
                tx.commit().await?;
                metrics::counter!("notification_push_invalid_token_total").increment(disabled);
            }
            DispatchResult::Outcome(PushOutcome::Retryable { .. }) => {
                retryable = true;
                uncertain = true;
            }
            DispatchResult::Outcome(PushOutcome::Busy { wait_seconds, .. }) => {
                retryable = true;
                uncertain = true;
                *provider_wait = Some(provider_wait.unwrap_or(0).max(wait_seconds));
            }
            DispatchResult::Outcome(PushOutcome::NoProviderConfigured) => {
                notification_repo::record_definite_rejection(
                    &mut *connection,
                    row.id,
                    row.delivery_claim_token,
                    uncertain,
                )
                .await?;
                retryable = true;
            }
        }
    }
    let outcome = if sent {
        "sent_to_provider"
    } else if retryable && row.delivery_attempts < PUSH_MAX_ATTEMPTS {
        "retry"
    } else {
        "permanent_failure"
    };
    let changed = if sent {
        notification_repo::mark_delivery_sent(
            connection,
            row.id,
            row.delivery_claim_token,
            provider_message_id.as_deref(),
        )
        .await?
    } else if retryable && row.delivery_attempts < PUSH_MAX_ATTEMPTS {
        let growing = super::email_dispatch_worker::retry_delay_secs(
            row.delivery_attempts,
            &mut rand::thread_rng(),
        );
        let delay = growing.max(provider_wait.unwrap_or(0));
        notification_repo::mark_delivery_retry(
            connection,
            row.id,
            row.delivery_claim_token,
            "FCM provider delivery was temporarily unavailable; inspect uncertain outcome flag",
            Utc::now() + ChronoDuration::seconds(delay),
        )
        .await?
    } else {
        notification_repo::mark_delivery_permanent(
            connection,
            row.id,
            row.delivery_claim_token,
            if retryable {
                "FCM delivery retry budget exhausted"
            } else {
                "No enabled device token accepted the notification"
            },
        )
        .await?
    };
    if changed {
        match outcome {
            "sent_to_provider" => {
                metrics::counter!("notification_push_acknowledged_rows_total").increment(1)
            }
            "retry" => metrics::counter!("notification_push_retry_total").increment(1),
            _ => metrics::counter!("notification_push_permanent_failure_total").increment(1),
        }
    } else {
        metrics::counter!("notification_push_stale_completion_total").increment(1);
    }
    Ok(())
}

/// Existing outbox, system-role pool and provider abstraction. Only one row is
/// leased per worker at a time; no row waits in a preclaimed sequential batch.
/// SENT_TO_PROVIDER means provider acceptance, never confirmed device delivery.
pub async fn run_push_delivery_pass(state: &AppState) -> Result<u64, crate::error::AppError> {
    if !state.notification_transport.is_configured() {
        return Ok(0);
    }
    let started = std::time::Instant::now();
    let mut claimed_total = 0;
    for _ in 0..PUSH_MAX_ROWS {
        if started.elapsed() > Duration::from_secs(60) {
            break;
        }
        let Some(mut claim) = notification_repo::claim_next_notification(&state.system_db).await?
        else {
            break;
        };
        claimed_total += 1;
        let mut provider_wait = None;
        deliver_claimed(state, &mut claim, &mut provider_wait).await?;
        claim.release().await?;
        if provider_wait.is_some() {
            break; // Everything else would only add to its load.
        }
    }
    Ok(claimed_total)
}

/// Sizes of the push queue for the metrics.
async fn record_push_queue(state: &AppState) -> Result<(), sqlx::Error> {
    let stats = notification_repo::delivery_queue_stats(&state.system_db).await?;
    for (status, count) in [
        ("pending", stats.pending),
        ("processing", stats.processing),
        ("retrying", stats.retrying),
        ("deferred", stats.deferred),
        ("suppressed", stats.suppressed),
        ("sent_to_provider", stats.sent_to_provider),
        ("permanently_failed", stats.permanently_failed),
        ("uncertain", stats.uncertain),
        ("confirmed_delivered", stats.confirmed_delivered),
        ("legacy_read", stats.legacy_read),
    ] {
        metrics::gauge!("notification_outbox_rows","status"=>status).set(count as f64);
    }
    Ok(())
}

/// Expires empty-room grace periods without completing the appointment. The database deadline survives process restarts and
/// `SKIP LOCKED` makes concurrent backend instances safe.
pub async fn run_consultation_presence_sweep(
    state: &AppState,
) -> Result<u64, crate::error::AppError> {
    let doctor_rooms = super::consultation_presence_service::expire_empty_rooms(state).await?;
    // Peer support calls use the same empty-room grace.
    let peer_rooms = super::peer_call_service::PeerCallService::expire_empty_rooms(state).await?;
    Ok(doctor_rooms + peer_rooms)
}

/// Records doctor appointments and peer sessions that were missed: their
/// joining window (slot end + `AGORA_TOKEN_WINDOW_AFTER_MINS`) closed and the
/// session never took place (`fn_mark_missed_sessions`). Only sets the
/// `missed_at` marker: the appointment status is untouched. Idempotent; returns (appointments, peer sessions) marked.
pub async fn run_missed_session_pass(
    state: &AppState,
) -> Result<(i64, i64), crate::error::AppError> {
    let ctx = crate::auth_context::AuthContext::system();
    let grace_minutes = state.config.agora_token_window_after_mins.clamp(0, 24 * 60) as i32;
    let mut tx = state
        .begin_authed_as(&ctx, crate::repository::DbRole::SystemWorker)
        .await?;
    let marked: (i64, i64) =
        sqlx::query_as("SELECT * FROM fn_mark_missed_sessions(make_interval(mins => $1))")
            .bind(grace_minutes)
            .fetch_one(&mut *tx)
            .await?;
    tx.commit().await?;
    if marked.0 + marked.1 > 0 {
        tracing::info!(
            appointments = marked.0,
            peer_sessions = marked.1,
            "recorded missed sessions"
        );
    }
    Ok(marked)
}

/// Tells patients, once, that nobody answered their peer support request
/// before its start time (product owner, 2026-12-28). The request has expired
/// by the clock already (`peer_repo::request_status!`); this only sends the
/// message. The 30 seconds let an answer given at the last moment commit
/// first, and requests from before yesterday are left in peace.
///
/// Sent as `PEER_REQUEST_DECLINED`, the type every installed app already
/// opens on the patient's own requests.
pub async fn run_unanswered_peer_request_pass(
    state: &AppState,
    now: DateTime<Utc>,
) -> Result<u64, sqlx::Error> {
    let unanswered: Vec<(Uuid, UserId, String)> = sqlx::query_as(
        "SELECT r.id, r.patient_user_id, u.preferred_language \
           FROM peer_requests r \
           JOIN peer_slots s ON s.id = r.slot_id \
           JOIN users u ON u.id = r.patient_user_id \
          WHERE r.status = 'PENDING' \
            AND s.start_time <= $1 - INTERVAL '30 seconds' \
            AND s.start_time > $1 - INTERVAL '1 day' \
            AND u.is_active = TRUE AND u.deleted_at IS NULL \
            AND NOT EXISTS (SELECT 1 FROM notifications n \
                             WHERE n.dedup_key = 'peer_request_expired:' || r.id::text) \
          ORDER BY s.start_time LIMIT 200",
    )
    .bind(now)
    .fetch_all(&state.system_db)
    .await?;
    let mut told = 0;
    for (request_id, patient, language) in unanswered {
        let (title, body) = if language == "sw" {
            (
                "Hujapata jibu kwa wakati",
                "Samahani, mwelekezi rika hakuweza kujibu kabla ya muda uliochagua, kwa hiyo ombi limefungwa. Chagua muda mwingine wakati wowote ukiwa tayari.",
            )
        } else {
            (
                "No reply in time",
                "Sorry, your peer navigator couldn't reply before the time you chose, so the request has closed. Pick another time whenever you're ready.",
            )
        };
        let mut conn = state.system_db.acquire().await?;
        let new = notification_repo::insert_if_new(
            &mut *conn,
            Uuid::new_v4(),
            patient,
            "PEER_REQUEST_DECLINED",
            title,
            body,
            Some("PEER_REQUEST"),
            Some(request_id),
            None,
            &format!("peer_request_expired:{request_id}"),
            None,
        )
        .await?;
        told += u64::from(new);
    }
    Ok(told)
}

/// Retries physical deletion after the expiry transaction has removed all
/// clinical metadata. Access is denied immediately by the EXPIRED appointment
/// state; this job only closes the storage half of the same invariant.
pub async fn run_expired_upload_cleanup(state: &AppState) -> Result<u64, crate::error::AppError> {
    const BATCH: i64 = 50;
    let ctx = crate::auth_context::AuthContext::system();
    let mut completed = 0u64;
    for _ in 0..4 {
        let mut claim_tx = state
            .begin_authed_as(&ctx, crate::repository::DbRole::SystemWorker)
            .await?;
        let jobs =
            crate::repository::appointment_repo::claim_expiry_cleanup_jobs(&mut *claim_tx, BATCH)
                .await?;
        claim_tx.commit().await?;
        if jobs.is_empty() {
            break;
        }
        for job in jobs {
            let mut failure = None;
            for key in &job.object_keys {
                let expected_prefix = format!("intake/{}/", job.appointment_id);
                if !key.starts_with(&expected_prefix) {
                    failure = Some(
                        "Refusing to delete an object outside the appointment namespace.".into(),
                    );
                    break;
                }
                let referenced_elsewhere: bool = sqlx::query_scalar(
                    "SELECT EXISTS(SELECT 1 FROM prescription_intake_documents WHERE object_key=$1)",
                )
                .bind(key)
                .fetch_one(&state.system_db)
                .await?;
                if referenced_elsewhere {
                    failure = Some(
                        "Refusing to delete an object still referenced by another intake record."
                            .into(),
                    );
                    break;
                }
                if let Err(error) = DocumentStorageService::delete_strict(state, key).await {
                    failure = Some(error.to_string());
                    break;
                }
            }
            let mut update_tx = state
                .begin_authed_as(&ctx, crate::repository::DbRole::SystemWorker)
                .await?;
            if let Some(error) = failure {
                let exhausted = crate::repository::appointment_repo::mark_expiry_cleanup_retry(
                    &mut *update_tx,
                    job.appointment_id,
                    &error,
                )
                .await?;
                if exhausted {
                    metrics::counter!("expired_clinical_cleanup_exhausted_total").increment(1);
                    tracing::error!(
                        appointment_id = %job.appointment_id,
                        attempts = job.attempts + 1,
                        error = %error,
                        "expired clinical-record cleanup exhausted its retry budget; operator intervention required"
                    );
                }
            } else {
                crate::repository::appointment_repo::mark_expiry_cleanup_complete(
                    &mut *update_tx,
                    job.appointment_id,
                )
                .await?;
                completed += 1;
            }
            update_tx.commit().await?;
        }
        if completed < BATCH as u64 {
            break;
        }
    }
    Ok(completed)
}

/// Deletes the stored objects of intake photos a patient removed. The row is
/// already gone (nobody can open the file); this closes the storage half.
/// Missing objects count as deleted, so the API's own best-effort delete
/// after commit simply makes this a no-op.
pub async fn run_intake_removal_cleanup(state: &AppState) -> Result<u64, crate::error::AppError> {
    use crate::repository::prescription_repo;
    const BATCH: i64 = 50;
    let ctx = crate::auth_context::AuthContext::system();
    let mut completed = 0u64;
    for _ in 0..4 {
        let mut claim_tx = state
            .begin_authed_as(&ctx, crate::repository::DbRole::SystemWorker)
            .await?;
        let jobs = prescription_repo::claim_intake_removal_jobs(&mut *claim_tx, BATCH).await?;
        claim_tx.commit().await?;
        if jobs.is_empty() {
            break;
        }
        let claimed = jobs.len();
        for job in jobs {
            let expected_prefix = format!("intake/{}/", job.appointment_id);
            let failure = if !job.object_key.starts_with(&expected_prefix) {
                Some("Refusing to delete an object outside the appointment namespace.".to_string())
            } else {
                let referenced: bool = sqlx::query_scalar(
                    "SELECT EXISTS(SELECT 1 FROM prescription_intake_documents WHERE object_key=$1)",
                )
                .bind(&job.object_key)
                .fetch_one(&state.system_db)
                .await?;
                if referenced {
                    Some(
                        "Refusing to delete an object still referenced by an intake record."
                            .to_string(),
                    )
                } else {
                    DocumentStorageService::delete_strict(state, &job.object_key)
                        .await
                        .err()
                        .map(|error| error.to_string())
                }
            };
            let mut update_tx = state
                .begin_authed_as(&ctx, crate::repository::DbRole::SystemWorker)
                .await?;
            let exhausted = prescription_repo::finish_intake_removal_job(
                &mut *update_tx,
                job.document_id,
                failure.as_deref(),
            )
            .await?;
            update_tx.commit().await?;
            if failure.is_none() {
                completed += 1;
            } else if exhausted {
                metrics::counter!("intake_removal_cleanup_exhausted_total").increment(1);
                tracing::error!(
                    document_id = %job.document_id,
                    attempts = job.attempts + 1,
                    "removed intake-upload cleanup exhausted its retry budget; operator intervention required"
                );
            }
        }
        if (claimed as i64) < BATCH {
            break;
        }
    }
    Ok(completed)
}

#[derive(Debug, sqlx::FromRow)]
struct VerifiedDoctor {
    profile_id: Uuid,
    user_id: UserId,
}

/// For each verified, active Doctor whose Kenya-local time has reached or
/// passed the configured daily-summary time today, and who doesn't already
/// have one for today (the dedup key, not a separate pre-check, is the real
/// guarantee — this query is just to avoid pointless re-attempts every
/// tick), creates exactly one `DAILY_CONSULTATION_SUMMARY` notification
/// counting today's (Kenya-local calendar day) scheduled/eligible — i.e. not
/// cancelled — appointments for that Doctor.
pub async fn run_daily_summary_pass(
    state: &AppState,
    now: DateTime<Utc>,
) -> Result<(), sqlx::Error> {
    let configured = parse_hhmm(&state.config.doctor_daily_summary_time_local).unwrap_or((7, 0));
    let local_now = now.with_timezone(&nairobi_offset());
    let today = nairobi_local_date(now);

    if (local_now.hour(), local_now.minute()) < configured {
        return Ok(());
    }

    let doctors: Vec<VerifiedDoctor> = sqlx::query_as(
        "SELECT d.id AS profile_id, d.user_id FROM doctor_profiles d \
         JOIN users u ON u.id = d.user_id \
         WHERE d.professional_verification_status = 'VERIFIED' AND u.is_active = TRUE AND u.deleted_at IS NULL \
           AND NOT EXISTS (SELECT 1 FROM notifications n \
                            WHERE n.dedup_key = 'daily-consultation-summary:' || d.id::text || ':' || $1)",
    )
    .bind(today.to_string())
    .fetch_all(&state.system_db)
    .await?;

    // Kenya-local calendar day, expressed back in UTC instants, for the
    // `start_time` range comparison below (`doctor_schedule_slots.start_time`
    // is stored in UTC like every other timestamp in this codebase).
    let day_start_utc = today
        .and_hms_opt(0, 0, 0)
        .unwrap()
        .and_local_timezone(nairobi_offset())
        .unwrap()
        .with_timezone(&Utc);
    let day_end_utc = day_start_utc + chrono::Duration::days(1);

    for doctor in doctors {
        let dedup_key = format!("daily-consultation-summary:{}:{today}", doctor.profile_id);
        let (count,): (i64,) = sqlx::query_as(
            "SELECT COUNT(*) FROM appointments a JOIN doctor_schedule_slots s ON s.id = a.slot_id \
             WHERE a.doctor_id = $1 AND s.start_time >= $2 AND s.start_time < $3 \
             AND a.status NOT IN ('CANCELLED', 'EXPIRED')",
        )
        .bind(doctor.profile_id)
        .bind(day_start_utc)
        .bind(day_end_utc)
        .fetch_one(&state.system_db)
        .await?;

        let fallback_body = if count == 0 {
            "You have no consultations scheduled today.".to_string()
        } else if count == 1 {
            "You have 1 consultation scheduled today.".to_string()
        } else {
            format!("You have {count} consultations scheduled today.")
        };
        let language =
            crate::services::NotificationService::user_language(&state.system_db, doctor.user_id)
                .await?;
        let count_str = count.to_string();
        let (title, body) = crate::services::NotificationService::render(
            &state.system_db,
            "daily_consultation_summary",
            &language,
            &[("count", &count_str)],
            "Today's consultations",
            &fallback_body,
        )
        .await?;

        notification_repo::insert_if_new(
            &state.system_db,
            Uuid::new_v4(),
            doctor.user_id,
            "DAILY_CONSULTATION_SUMMARY",
            &title,
            &body,
            Some("DOCTOR_PROFILE"),
            Some(doctor.profile_id),
            None,
            &dedup_key,
            Some(serde_json::json!({ "count": count, "local_date": today.to_string() })),
        )
        .await?;
    }
    Ok(())
}

#[derive(Debug, sqlx::FromRow)]
struct DueConsultation {
    appointment_id: Uuid,
    doctor_user_id: UserId,
    doctor_language: String,
    /// The patient-side recipient: the patient's own `user_id`, or their
    /// guardian's when this appointment is for a dependent profile (mirrors
    /// `run_hold_notification_pass`'s identical `COALESCE(p.user_id,
    /// g.user_id)` pattern). `None` only in the pathological case where
    /// neither resolves to a real account — never skips the doctor's own
    /// reminder for that.
    patient_user_id: Option<UserId>,
    patient_language: Option<String>,
    start_time: DateTime<Utc>,
    modality: String,
}

/// Creates a `CONSULTATION_REMINDER_15M` for every eligible (`CONFIRMED`/
/// `WAITING`, not yet started) appointment whose reminder window has opened
/// (`start_time - 15m <= now < start_time`) and doesn't already have one —
/// including an appointment booked with under 15 minutes' notice, for which
/// the window opens immediately rather than being scheduled in the past.
/// Notifies both the Doctor and the Patient (or their guardian, for a
/// dependent's appointment) — this is the sole T-15 reminder mechanism for
/// either role; no client app schedules its own local equivalent.
pub async fn run_t15_reminder_pass(
    state: &AppState,
    now: DateTime<Utc>,
) -> Result<(), sqlx::Error> {
    let window_opens_before = now + chrono::Duration::minutes(15);
    let due: Vec<DueConsultation> = sqlx::query_as(
        "SELECT a.id AS appointment_id, d.user_id AS doctor_user_id, du.preferred_language AS doctor_language, \
                COALESCE(p.user_id, g.user_id) AS patient_user_id, \
                COALESCE(pu.preferred_language, gu.preferred_language) AS patient_language, s.start_time, \
                a.modality::text AS modality \
         FROM appointments a \
         JOIN doctor_schedule_slots s ON s.id = a.slot_id \
         JOIN doctor_profiles d ON d.id = a.doctor_id \
         JOIN users du ON du.id = d.user_id \
         JOIN patient_profiles p ON p.id = a.patient_id \
         LEFT JOIN patient_profiles g ON g.id = p.guardian_patient_id \
         LEFT JOIN users pu ON pu.id = p.user_id \
         LEFT JOIN users gu ON gu.id = g.user_id \
         WHERE a.status IN ('CONFIRMED', 'WAITING') \
           AND s.start_time > $1 AND s.start_time <= $2",
    )
    .bind(now)
    .bind(window_opens_before)
    .fetch_all(&state.system_db)
    .await?;

    for c in due {
        let scheduled_for = Some(c.start_time - chrono::Duration::minutes(15));
        let doctor_key = format!(
            "consultation-reminder-15m:{}:{}:doctor",
            c.appointment_id,
            c.start_time.to_rfc3339()
        );
        let late = t15_reminder_is_late(c.start_time, now);
        let (template_key, fallback_title, fallback_body) =
            t15_reminder_text(late, &c.doctor_language);
        let (title, body) = crate::services::NotificationService::render(
            &state.system_db,
            template_key,
            &c.doctor_language,
            &[],
            fallback_title,
            fallback_body,
        )
        .await?;
        // As for the patient, of no use once the visit has started: kept for a
        // week, it told a doctor "starts in 15 minutes" days later (edge cases
        // 2027-01-01, EC-19).
        notification_repo::insert_if_new(
            &state.system_db,
            Uuid::new_v4(),
            c.doctor_user_id,
            "CONSULTATION_REMINDER_15M",
            &title,
            &body,
            Some("APPOINTMENT"),
            Some(c.appointment_id),
            scheduled_for,
            &doctor_key,
            None,
        )
        .await?;

        if let Some(patient_user_id) = c.patient_user_id {
            let patient_key = format!(
                "consultation-reminder-15m:{}:{}:patient",
                c.appointment_id,
                c.start_time.to_rfc3339()
            );
            let patient_language = c.patient_language.as_deref().unwrap_or("en");
            let (template_key, fallback_title, fallback_body) = if c.modality == "CHAT" {
                chat_open_text(late, patient_language)
            } else {
                t15_reminder_text(late, patient_language)
            };
            let (title, body) = crate::services::NotificationService::render(
                &state.system_db,
                template_key,
                patient_language,
                &[],
                fallback_title,
                fallback_body,
            )
            .await?;
            notification_repo::insert_if_new(
                &state.system_db,
                Uuid::new_v4(),
                patient_user_id,
                "CONSULTATION_REMINDER_15M",
                &title,
                &body,
                Some("APPOINTMENT"),
                Some(c.appointment_id),
                scheduled_for,
                &patient_key,
                None,
            )
            .await?;
        }
    }
    Ok(())
}

/// True when fewer than 14 whole minutes remain before the start, i.e. the
/// appointment was booked inside the 15-minute window or the scheduler tick
/// ran late. "Starts in 15 minutes" would then be untrue.
pub(crate) fn t15_reminder_is_late(start_time: DateTime<Utc>, now: DateTime<Utc>) -> bool {
    start_time - now < chrono::Duration::minutes(14)
}

/// Template key and per-language fallback text for the T-15 reminder. The
/// late variant never states a number of minutes. Same notification type and
/// idempotency key either way, so a consultation still gets exactly one.
pub(crate) fn t15_reminder_text(
    late: bool,
    language: &str,
) -> (&'static str, &'static str, &'static str) {
    match (late, language) {
        (false, "sw") => (
            "consultation_reminder_15m",
            "Mashauriano yanaanza hivi karibuni",
            "Mashauriano yako yanaanza baada ya dakika 15.",
        ),
        (false, _) => (
            "consultation_reminder_15m",
            "Consultation starting soon",
            "Your consultation starts in 15 minutes.",
        ),
        (true, "sw") => (
            "consultation_reminder_soon",
            "Mashauriano yanaanza hivi karibuni",
            "Mashauriano yako yanaanza hivi karibuni. Fungua programu ili ujiunge.",
        ),
        (true, _) => (
            "consultation_reminder_soon",
            "Consultation starting soon",
            "Your consultation is starting soon. Open the app to join.",
        ),
    }
}

/// The patient's reminder of a chat consultation. The Patient app keeps a
/// chat booked for later locked until this moment (product owner,
/// 2026-12-26), so the reminder says that it is open.
fn chat_open_text(late: bool, language: &str) -> (&'static str, &'static str, &'static str) {
    match (late, language) {
        (false, "sw") => (
            "chat_open_15m",
            "Gumzo lako limefunguliwa",
            "Mashauriano yako yanaanza baada ya dakika 15. Gusa hapa uanze kuandika.",
        ),
        (false, _) => (
            "chat_open_15m",
            "Your chat is open",
            "Your consultation starts in 15 minutes. Tap to start writing.",
        ),
        (true, "sw") => (
            "chat_open_soon",
            "Gumzo lako limefunguliwa",
            "Mashauriano yako yanaanza hivi karibuni. Gusa hapa uanze kuandika.",
        ),
        (true, _) => (
            "chat_open_soon",
            "Your chat is open",
            "Your consultation is starting soon. Tap to start writing.",
        ),
    }
}

#[cfg(test)]
mod t15_reminder_text_tests {
    use super::*;
    use chrono::TimeZone;

    #[test]
    fn on_time_reminder_states_fifteen_minutes_late_one_does_not() {
        let start = Utc.with_ymd_and_hms(2026, 11, 13, 6, 0, 0).unwrap();
        assert!(!t15_reminder_is_late(
            start,
            start - chrono::Duration::minutes(15)
        ));
        assert!(!t15_reminder_is_late(
            start,
            start - chrono::Duration::seconds(14 * 60)
        ));
        assert!(t15_reminder_is_late(
            start,
            start - chrono::Duration::minutes(4)
        ));
        for lang in ["en", "sw"] {
            assert!(t15_reminder_text(false, lang).2.contains("15"));
            assert!(!t15_reminder_text(true, lang)
                .2
                .chars()
                .any(|c| c.is_ascii_digit()));
            assert!(chat_open_text(false, lang).2.contains("15"));
            assert!(!chat_open_text(true, lang)
                .2
                .chars()
                .any(|c| c.is_ascii_digit()));
        }
    }
}

/// Creates a `CONSULTATION_READY` the moment an eligible (`CONFIRMED`,
/// video — the only modality the Agora join window applies to; a chat
/// consultation's conversation is already available from the moment
/// it is booked, with no window to wait for) appointment's own
/// authorized join window opens — the SAME window
/// `ConsultationService::mint_agora_token` already enforces
/// (`AGORA_TOKEN_WINDOW_BEFORE_MINS`/`_AFTER_MINS`), never a new clinical
/// state. Notifies both the Doctor and the Patient (or their guardian).
/// `ttl_seconds` is bounded to what remains of that same window, so a
/// delayed push never invites joining a window that has already closed.
pub async fn run_consultation_ready_pass(
    state: &AppState,
    now: DateTime<Utc>,
) -> Result<(), sqlx::Error> {
    let before_mins = state.config.agora_token_window_before_mins as i32;
    let after_mins = state.config.agora_token_window_after_mins as i32;
    let due: Vec<(Uuid, DateTime<Utc>)> = sqlx::query_as(
        "SELECT a.id, s.end_time \
           FROM appointments a \
           JOIN doctor_schedule_slots s ON s.id = a.slot_id \
          WHERE a.status = 'CONFIRMED' AND a.modality = 'VIDEO' \
            AND clock_timestamp() >= s.start_time - make_interval(mins => $1) \
            AND clock_timestamp() <= s.end_time + make_interval(mins => $2)",
    )
    .bind(before_mins)
    .bind(after_mins)
    .fetch_all(&state.system_db)
    .await?;

    for (appointment_id, end_time) in due {
        let window_end = end_time + chrono::Duration::minutes(after_mins.into());
        let ttl_seconds = (window_end - now).num_seconds().clamp(1, 3600) as i32;
        let mut conn = state.system_db.acquire().await?;
        crate::services::NotificationService::notify_consultation_ready(
            &mut conn,
            appointment_id,
            end_time,
            ttl_seconds,
        )
        .await?;
    }
    Ok(())
}

/// Reminds the doctor once, 4 hours before a completed consultation's
/// 24-hour prescription window closes while no decision is recorded
/// (product owner, 2026-11-24). The window counts from the same instant as
/// `prescription_service::doctor_rx_decision`.
pub async fn run_rx_window_closing_pass(
    state: &AppState,
    now: DateTime<Utc>,
) -> Result<(), sqlx::Error> {
    let due: Vec<(Uuid, String, DateTime<Utc>)> = sqlx::query_as(
        "SELECT a.id, a.appointment_number, COALESCE(cs.ended_at, a.completed_at) + INTERVAL '24 hours' \
           FROM appointments a \
           LEFT JOIN consultation_sessions cs ON cs.appointment_id = a.id \
          WHERE a.status = 'COMPLETED' \
            AND a.clinical_outcome IS DISTINCT FROM 'COMPLETED_WITH_RX' \
            AND a.clinical_outcome IS DISTINCT FROM 'COMPLETED_NO_RX' \
            AND a.completed_at > $1 - INTERVAL '2 days' \
            AND COALESCE(cs.ended_at, a.completed_at) + INTERVAL '20 hours' <= $1 \
            AND COALESCE(cs.ended_at, a.completed_at) + INTERVAL '24 hours' > $1",
    )
    .bind(now)
    .fetch_all(&state.system_db)
    .await?;
    for (appointment_id, number, closes_at) in due {
        let ttl_seconds = (closes_at - now).num_seconds().clamp(1, 4 * 3600) as i32;
        let mut conn = state.system_db.acquire().await?;
        crate::services::NotificationService::notify_rx_window_closing(
            &mut conn,
            appointment_id,
            &number,
            ttl_seconds,
        )
        .await?;
    }
    Ok(())
}

#[derive(Debug, sqlx::FromRow)]
struct GreetingRecipient {
    user_id: UserId,
    language: String,
}

/// A daily greeting's recipient, with the name the greeting uses. Kept apart
/// from [`GreetingRecipient`], which the holiday, new-article and
/// health-education passes read without a `name` column.
#[derive(Debug, sqlx::FromRow)]
struct NamedRecipient {
    user_id: UserId,
    language: String,
    name: String,
}

/// Recipients handled per tick by each greeting query. Measured live at
/// ~3.5 s per 1,000 recipients; a larger backlog is picked up on the
/// following ticks, because each query's `NOT EXISTS` dedup filter already
/// is the resume position (no cursor needed).
const GREETING_PASS_BATCH: i64 = 1000;

/// Good-morning greeting (product owner, 2026-12-23): every Nairobi-local
/// morning at/after `AppConfig::engagement_greeting_time_local`, by name, to
/// Patients (first name), Doctors (Dr. + surname) and Peer Navigators (first
/// name). On Mondays it wishes a good week instead. At most one per person
/// per day (`greeting:{user_id}:{YYYY-MM-DD}`) however many ticks run.
/// Gated at delivery time by `greeting_notifications_enabled` (on by default
/// for every role since migration 20261223000001), not here: this pass
/// always creates the inbox row; only the push is gated later.
pub async fn run_greeting_pass(state: &AppState, now: DateTime<Utc>) -> Result<(), sqlx::Error> {
    let configured = parse_hhmm(&state.config.engagement_greeting_time_local).unwrap_or((8, 0));
    let local_now = now.with_timezone(&nairobi_offset());
    if (local_now.hour(), local_now.minute()) < configured {
        return Ok(());
    }
    let day_key = local_now.date_naive().format("%Y-%m-%d").to_string();
    let week_start = local_now.weekday() == chrono::Weekday::Mon;

    // A blank name never happens for these profiles (all require one), but
    // a greeting must never read "Good morning, !": a friendly word instead.
    let doctors: Vec<NamedRecipient> = sqlx::query_as(
        "SELECT d.user_id, u.preferred_language AS language, \
                COALESCE(NULLIF(regexp_replace(btrim(d.full_name), '^.*\\s', ''), ''), \
                         CASE WHEN u.preferred_language = 'sw' THEN 'rafiki' ELSE 'friend' END) AS name \
           FROM doctor_profiles d \
           JOIN users u ON u.id = d.user_id \
          WHERE d.professional_verification_status = 'VERIFIED' \
            AND u.is_active = TRUE AND u.deleted_at IS NULL \
            AND NOT EXISTS (SELECT 1 FROM notifications n WHERE n.dedup_key = 'greeting:' || d.user_id::text || ':' || $1) \
          LIMIT $2",
    )
    .bind(&day_key)
    .bind(GREETING_PASS_BATCH)
    .fetch_all(&state.system_db)
    .await?;
    let (key, title, body) = if week_start {
        (
            "doctor_week_greeting",
            "Happy new week, Dr. {name}",
            "Good morning, Dr. {name}! Wishing you a productive week ahead.",
        )
    } else {
        (
            "doctor_greeting",
            "Good morning, Dr. {name}",
            "Good morning, Dr. {name}! Wishing you a good day.",
        )
    };
    send_greetings(
        state,
        doctors,
        key,
        "DOCTOR_GREETING",
        title,
        body,
        &day_key,
    )
    .await?;

    // Self-profile, non-placeholder patients only — a dependent has no
    // login of their own to greet, and a still-placeholder profile belongs
    // to an account that never finished even the basic onboarding step.
    let patients: Vec<NamedRecipient> = sqlx::query_as(
        "SELECT p.user_id, u.preferred_language AS language, \
                COALESCE(NULLIF(split_part(btrim(p.full_name), ' ', 1), ''), \
                         CASE WHEN u.preferred_language = 'sw' THEN 'rafiki' ELSE 'friend' END) AS name \
           FROM patient_profiles p \
           JOIN users u ON u.id = p.user_id \
          WHERE p.user_id IS NOT NULL AND u.is_active = TRUE AND u.deleted_at IS NULL \
            AND NOT (p.full_name = 'Patient User' AND p.date_of_birth = DATE '1995-01-01' \
                     AND p.gender = 'OTHER') \
            AND NOT EXISTS (SELECT 1 FROM notifications n WHERE n.dedup_key = 'greeting:' || p.user_id::text || ':' || $1) \
          LIMIT $2",
    )
    .bind(&day_key)
    .bind(GREETING_PASS_BATCH)
    .fetch_all(&state.system_db)
    .await?;
    let (key, title, body) = if week_start {
        (
            "patient_week_greeting",
            "Happy new week, {name}",
            "Good morning, {name}! Wishing you a wonderful week ahead.",
        )
    } else {
        (
            "patient_greeting",
            "Good morning, {name}",
            "Good morning, {name}! Wishing you a lovely day.",
        )
    };
    send_greetings(
        state,
        patients,
        key,
        "PATIENT_GREETING",
        title,
        body,
        &day_key,
    )
    .await?;

    let peers: Vec<NamedRecipient> = sqlx::query_as(
        "SELECT r.user_id, u.preferred_language AS language, \
                COALESCE(NULLIF(split_part(btrim(r.full_name), ' ', 1), ''), \
                         CASE WHEN u.preferred_language = 'sw' THEN 'rafiki' ELSE 'friend' END) AS name \
           FROM peer_profiles r \
           JOIN users u ON u.id = r.user_id \
          WHERE r.approval_status = 'APPROVED' \
            AND u.is_active = TRUE AND u.deleted_at IS NULL \
            AND NOT EXISTS (SELECT 1 FROM notifications n WHERE n.dedup_key = 'greeting:' || r.user_id::text || ':' || $1) \
          LIMIT $2",
    )
    .bind(&day_key)
    .bind(GREETING_PASS_BATCH)
    .fetch_all(&state.system_db)
    .await?;
    let (key, title, body) = if week_start {
        (
            "peer_week_greeting",
            "Happy new week, {name}",
            "Good morning, {name}! Wishing you a wonderful week ahead.",
        )
    } else {
        (
            "peer_greeting",
            "Good morning, {name}",
            "Good morning, {name}! Thank you for the support you give others.",
        )
    };
    send_greetings(state, peers, key, "PEER_GREETING", title, body, &day_key).await?;
    Ok(())
}

/// Renders and stores one greeting per recipient, at most one per person per
/// Nairobi day. The fallback texts are used only if a template row is missing.
async fn send_greetings(
    state: &AppState,
    recipients: Vec<NamedRecipient>,
    template_key: &str,
    notification_type: &str,
    fallback_title: &str,
    fallback_body: &str,
    day_key: &str,
) -> Result<(), sqlx::Error> {
    for person in recipients {
        let (title, body) = crate::services::NotificationService::render(
            &state.system_db,
            template_key,
            &person.language,
            &[("name", person.name.as_str())],
            &fallback_title.replace("{name}", &person.name),
            &fallback_body.replace("{name}", &person.name),
        )
        .await?;
        notification_repo::insert_if_new_with_ttl(
            &state.system_db,
            Uuid::new_v4(),
            person.user_id,
            notification_type,
            &title,
            &body,
            None,
            None,
            None,
            &format!("greeting:{}:{day_key}", person.user_id),
            None,
            Some(86_400),
        )
        .await?;
    }
    Ok(())
}

#[derive(Debug, sqlx::FromRow)]
struct PositiveRecipient {
    user_id: UserId,
    language: String,
    pick: i32,
}

/// Uplifting messages go out from 09:00 up to, not including, 23:00 Nairobi
/// time, so one never arrives after 11 pm (product owner, 2026-12-23).
const POSITIVE_FROM_MINUTE: i32 = 9 * 60;
const POSITIVE_UNTIL_MINUTE: i32 = 23 * 60;

/// English fallback texts for the `positive_message_NN` templates (migration
/// 20261223000001), used only if a template row is missing. Mood lifters,
/// motivation and Kenyan sayings; never health content.
pub const POSITIVE_MESSAGES_EN: [&str; 64] = [
    "You are capable of more than you know.",
    "Small steps every day add up to big things.",
    "Your kindness makes a difference to someone today.",
    "Be proud of how far you have come.",
    "Today is a good day to start something new.",
    "Your smile can brighten someone's day.",
    "Believe in yourself. You have got this.",
    "Every day brings a fresh chance to shine.",
    "You matter, and your story matters.",
    "Take a moment to enjoy something you love today.",
    "Good things are on their way to you.",
    "Your effort today builds your tomorrow.",
    "Keep going. You are doing better than you think.",
    "A kind word to yourself goes a long way.",
    "You bring something special to the world.",
    "Dream big and take one small step today.",
    "Laughter is a gift. Share some today.",
    "You are stronger than the challenges in front of you.",
    "Celebrate the small wins. They count.",
    "The best is yet to come.",
    "Sending you a big smile today.",
    "You make the world a little brighter.",
    "Someone is grateful you are in their life.",
    "Today, choose joy in the little things.",
    "You have a good heart. Never let anyone change that.",
    "Enjoy the sunshine and the good people around you.",
    "A little music and a little dancing can make any day better.",
    "Your presence is a gift to the people who know you.",
    "Start where you are. Use what you have. Do what you can.",
    "It always seems impossible until it is done.",
    "Do not watch the clock. Keep going.",
    "Great things take time. Keep building.",
    "Every expert was once a beginner.",
    "Mistakes are proof that you are trying.",
    "Your only limit is the one you set for yourself.",
    "Focus on progress, not perfection.",
    "Hard work beats talent when talent does not work hard.",
    "Be the energy you want to attract.",
    "Today's effort is tomorrow's success.",
    "You do not have to be great to start, but you have to start to be great.",
    "Courage is taking one more step.",
    "Your dreams are worth your effort.",
    "Turn your 'I wish' into 'I will'.",
    "One good decision today can change your whole week.",
    "Haba na haba hujaza kibaba: little by little, the measure fills up. Keep at it!",
    "Pole pole ndio mwendo: steady steps get you there.",
    "Penye nia pana njia: where there is a will, there is a way.",
    "Mvumilivu hula mbivu: the patient one enjoys the ripe fruit.",
    "Umoja ni nguvu: together we are strong.",
    "Kidole kimoja hakivunji chawa: we go further together.",
    "Ukiona vyaelea, vimeundwa: great things are built with effort.",
    "Bandu bandu huisha gogo: bit by bit, the big task gets done.",
    "Mchumia juani hulia kivulini: work hard in the sun, enjoy the shade later.",
    "Usipoziba ufa utajenga ukuta: small efforts today save big work tomorrow.",
    "Dalili ya mvua ni mawingu: good signs are showing. Keep going!",
    "Kawia ufike: arriving late is better than not arriving at all.",
    "Harambee! Let us pull together and make today great.",
    "Hakuna matata! Smile, today is yours.",
    "Mambo ni mazuri! Have a great one.",
    "Sawa sawa! You are doing great.",
    "Tuko pamoja! We are in this together.",
    "Poa sana! Keep shining.",
    "Kila la heri! Wishing you all the best today.",
    "Asante kwa kuwa wewe: thank you for being you.",
];

/// One short uplifting message a day per person (product owner,
/// 2026-12-23): positive and general, never health content, for Patients,
/// Doctors and Peer Navigators. Each person's time and message come from a
/// hash of who they are and the Nairobi date, so times spread across
/// 09:00-22:59, differ from day to day and stay the same across ticks and
/// restarts. At most one per person per day (`positive:{user_id}:{date}`).
/// Its push expires at 23:00, so even a delayed push never arrives after
/// 11 pm. Delivery is gated like the greetings (`GREETING_TYPES`).
pub async fn run_positive_message_pass(
    state: &AppState,
    now: DateTime<Utc>,
) -> Result<(), sqlx::Error> {
    let local_now = now.with_timezone(&nairobi_offset());
    let minute = (local_now.hour() * 60 + local_now.minute()) as i32;
    if !(POSITIVE_FROM_MINUTE..POSITIVE_UNTIL_MINUTE).contains(&minute) {
        return Ok(());
    }
    let day_key = local_now.date_naive().format("%Y-%m-%d").to_string();
    let pool = POSITIVE_MESSAGES_EN.len() as i32;
    let recipients: Vec<PositiveRecipient> = sqlx::query_as(
        "WITH people AS ( \
             SELECT p.user_id FROM patient_profiles p JOIN users u ON u.id = p.user_id \
              WHERE p.user_id IS NOT NULL AND u.is_active = TRUE AND u.deleted_at IS NULL \
                AND NOT (p.full_name = 'Patient User' AND p.date_of_birth = DATE '1995-01-01' \
                         AND p.gender = 'OTHER') \
             UNION \
             SELECT d.user_id FROM doctor_profiles d JOIN users u ON u.id = d.user_id \
              WHERE d.professional_verification_status = 'VERIFIED' \
                AND u.is_active = TRUE AND u.deleted_at IS NULL \
             UNION \
             SELECT r.user_id FROM peer_profiles r JOIN users u ON u.id = r.user_id \
              WHERE r.approval_status = 'APPROVED' \
                AND u.is_active = TRUE AND u.deleted_at IS NULL) \
         SELECT people.user_id, u.preferred_language AS language, \
                (((hashtext(people.user_id::text || ':' || $1 || ':m')::bigint % $5) + $5) % $5)::int4 AS pick \
           FROM people \
           JOIN users u ON u.id = people.user_id \
          WHERE $3 + (((hashtext(people.user_id::text || ':' || $1 || ':t')::bigint % ($4 - $3)) + ($4 - $3)) % ($4 - $3)) <= $2 \
            AND NOT EXISTS (SELECT 1 FROM notifications n WHERE n.dedup_key = 'positive:' || people.user_id::text || ':' || $1) \
          LIMIT $6",
    )
    .bind(&day_key)
    .bind(minute)
    .bind(POSITIVE_FROM_MINUTE)
    .bind(POSITIVE_UNTIL_MINUTE)
    .bind(pool)
    .bind(GREETING_PASS_BATCH)
    .fetch_all(&state.system_db)
    .await?;
    let until_eleven = (POSITIVE_UNTIL_MINUTE - minute) * 60;
    for person in recipients {
        let index = person.pick.rem_euclid(pool) as usize;
        let (title, body) = crate::services::NotificationService::render(
            &state.system_db,
            &format!("positive_message_{:02}", index + 1),
            &person.language,
            &[],
            "A little something for you",
            POSITIVE_MESSAGES_EN[index],
        )
        .await?;
        notification_repo::insert_if_new_with_ttl(
            &state.system_db,
            Uuid::new_v4(),
            person.user_id,
            "POSITIVE_MESSAGE",
            &title,
            &body,
            None,
            None,
            None,
            &format!("positive:{}:{day_key}", person.user_id),
            None,
            Some(until_eleven),
        )
        .await?;
    }
    Ok(())
}

/// Milestone 4 `HEALTH_EDUCATION` — a once-per-Nairobi-local-ISO-week,
/// Patient-only nudge pointing at the existing Articles feed. Deliberately
/// generic, navigational copy only (never a specific authored health claim
/// this backend would be originating itself) — the one feature in this
/// milestone that could otherwise risk fabricating medical content; see
/// `run_new_article_pass` below for the event-driven companion that DOES
/// reference a specific, genuinely-published, Doctor-authored article.
pub async fn run_health_education_pass(
    state: &AppState,
    now: DateTime<Utc>,
) -> Result<(), sqlx::Error> {
    let configured = parse_hhmm(&state.config.engagement_greeting_time_local).unwrap_or((8, 0));
    let local_now = now.with_timezone(&nairobi_offset());
    if local_now.weekday() != chrono::Weekday::Mon
        || (local_now.hour(), local_now.minute()) < configured
    {
        return Ok(());
    }
    let iso_week = local_now.date_naive().iso_week();
    let week_key = format!("{}-W{:02}", iso_week.year(), iso_week.week());

    // Milestone 8 Phase 6: same bug, same fix shape as run_greeting_pass
    // immediately above (this pass has the identical "Monday, past a
    // configured hour" gate that stays open all day) -- an index-backed
    // NOT EXISTS against this week's dedup key.
    let patients: Vec<GreetingRecipient> = sqlx::query_as(
        "SELECT p.user_id, u.preferred_language AS language FROM patient_profiles p \
         JOIN users u ON u.id = p.user_id \
         WHERE p.user_id IS NOT NULL AND u.is_active = TRUE AND u.deleted_at IS NULL \
           AND NOT (p.full_name = 'Patient User' AND p.date_of_birth = DATE '1995-01-01' \
                    AND p.gender = 'OTHER') \
           AND NOT EXISTS (SELECT 1 FROM notifications n WHERE n.dedup_key = 'health-education:' || p.user_id::text || ':' || $1)",
    )
    .bind(&week_key)
    .fetch_all(&state.system_db)
    .await?;
    for patient in patients {
        let (title, body) = crate::services::NotificationService::render(
            &state.system_db,
            "health_education",
            &patient.language,
            &[],
            "This week's health tips",
            "New health tips and educational articles are available in AfyaMkononi. Open the app to read them.",
        )
        .await?;
        notification_repo::insert_if_new_with_ttl(
            &state.system_db,
            Uuid::new_v4(),
            patient.user_id,
            "HEALTH_EDUCATION",
            &title,
            &body,
            None,
            None,
            None,
            &format!("health-education:{}:{week_key}", patient.user_id),
            None,
            Some(604_800),
        )
        .await?;
    }
    Ok(())
}

/// Milestone 4 `BIRTHDAY_GREETING` — Patient-only, once per Nairobi-local
/// calendar year, on the Nairobi-local calendar day whose month/day matches
/// `patient_profiles.date_of_birth` exactly (strict equality, never a
/// `<=` catch-up range, so a scheduler outage never sends this late — the
/// same reasoning `kenyan_holidays` lookups use). Routes to the guardian's
/// own account for a dependent profile, exactly like every other
/// guardian-routed notification in this codebase. Excludes the OTP-login
/// placeholder profile shape — a birthdate of `1995-01-01` there is a
/// fabricated default, never a genuinely provided one.
pub async fn run_birthday_pass(state: &AppState, now: DateTime<Utc>) -> Result<(), sqlx::Error> {
    let today = nairobi_local_date(now);
    // A 29 February birthday is greeted on 28 February in a year without that
    // date; before, it was never greeted then (bug audit backend services S-13).
    let leap_day_today = today.month() == 2
        && today.day() == 28
        && chrono::NaiveDate::from_ymd_opt(today.year(), 2, 29).is_none();
    #[derive(Debug, sqlx::FromRow)]
    struct BirthdayRecipient {
        patient_id: Uuid,
        user_id: UserId,
        language: String,
        /// The first name of a family member, whose wish the guardian gets.
        family_member: Option<String>,
    }
    let recipients: Vec<BirthdayRecipient> = sqlx::query_as(
        "SELECT p.id AS patient_id, COALESCE(p.user_id, g.user_id) AS user_id, \
                CASE WHEN p.user_id IS NULL THEN split_part(btrim(p.full_name), ' ', 1) END \
                    AS family_member, \
                COALESCE(pu.preferred_language, gu.preferred_language) AS language \
           FROM patient_profiles p \
           LEFT JOIN patient_profiles g ON g.id = p.guardian_patient_id \
           LEFT JOIN users pu ON pu.id = p.user_id AND pu.is_active = TRUE AND pu.deleted_at IS NULL \
           LEFT JOIN users gu ON gu.id = g.user_id AND gu.is_active = TRUE AND gu.deleted_at IS NULL \
          WHERE (EXTRACT(MONTH FROM p.date_of_birth) = $1 AND EXTRACT(DAY FROM p.date_of_birth) = $2 \
                 OR $3 AND EXTRACT(MONTH FROM p.date_of_birth) = 2 \
                       AND EXTRACT(DAY FROM p.date_of_birth) = 29) \
            AND NOT (p.full_name = 'Patient User' AND p.date_of_birth = DATE '1995-01-01' \
                     AND p.gender = 'OTHER') \
            AND COALESCE(p.user_id, g.user_id) IS NOT NULL \
            AND COALESCE(pu.id, gu.id) IS NOT NULL \
            AND NOT EXISTS (SELECT 1 FROM notifications n \
                             WHERE n.dedup_key = 'birthday:' || p.id::text || ':' || $4)",
    )
    .bind(today.month() as i32)
    .bind(today.day() as i32)
    .bind(leap_day_today)
    // Once greeted, they are not looked at again every minute of the day.
    .bind(today.year().to_string())
    .fetch_all(&state.system_db)
    .await?;

    for recipient in recipients {
        // Without a name, a guardian took a family member's wish for their
        // own (product owner, 2026-12-27).
        let (template, name) = match &recipient.family_member {
            Some(name) => ("family_birthday_greeting", name.as_str()),
            None => ("birthday_greeting", ""),
        };
        let (title, body) = crate::services::NotificationService::render(
            &state.system_db,
            template,
            &recipient.language,
            &[("name", name)],
            "Happy Birthday!",
            "Happy Birthday from everyone at AfyaMkononi! We wish you good health in the year ahead.",
        )
        .await?;
        notification_repo::insert_if_new_with_ttl(
            &state.system_db,
            Uuid::new_v4(),
            recipient.user_id,
            "BIRTHDAY_GREETING",
            &title,
            &body,
            Some("PATIENT_PROFILE"),
            Some(recipient.patient_id),
            None,
            &format!("birthday:{}:{}", recipient.patient_id, today.year()),
            None,
            Some(86_400),
        )
        .await?;
    }
    Ok(())
}

/// Milestone 5 `HOLIDAY_GREETING` — every active Patient/Doctor account, for
/// every `kenyan_holidays` row observed on this EXACT Nairobi-local date
/// (strict equality — a scheduler outage on the real day is never caught up
/// later; see that table's own doc comment). `related_entity_id` carries
/// the `kenyan_holidays.id`, which the delivery gate
/// (`notification_delivery_gate`) reads back to decide whether a
/// religious-origin holiday additionally needs `religious_greetings_enabled`.
pub async fn run_holiday_pass(state: &AppState, now: DateTime<Utc>) -> Result<(), sqlx::Error> {
    let today = nairobi_local_date(now);
    let holidays = notification_repo::holidays_observed_on(&state.system_db, today).await?;
    if holidays.is_empty() {
        return Ok(());
    }
    // Milestone 8 Phase 6: same bug shape as run_greeting_pass/
    // run_health_education_pass -- while `today` remains an observed
    // holiday, this pass's outer gate (`holidays.is_empty()`) stays open for
    // the whole day, so recipients were re-fetched and re-rendered on every
    // tick regardless of whether they already had this exact holiday's
    // notification. Each holiday has its own dedup-key namespace
    // (`holiday:{holiday_key}:{year}:{user_id}`), so the filter is applied
    // per holiday inside the loop rather than once outside it -- multiple
    // holidays observed on the same calendar day is rare, so this adds at
    // most one extra indexed query per holiday, not per recipient.
    for holiday in &holidays {
        let recipients: Vec<GreetingRecipient> = sqlx::query_as(
            "SELECT id AS user_id, preferred_language AS language FROM users \
              WHERE role IN ('PATIENT', 'DOCTOR') AND is_active = TRUE AND deleted_at IS NULL \
                AND NOT EXISTS (SELECT 1 FROM notifications n WHERE n.dedup_key = $1 || ':' || id::text)",
        )
        .bind(format!("holiday:{}:{}", holiday.holiday_key, today.year()))
        .fetch_all(&state.system_db)
        .await?;
        for recipient in &recipients {
            let (title, body) = crate::services::NotificationService::render(
                &state.system_db,
                &holiday.holiday_key,
                &recipient.language,
                &[],
                "Happy holiday",
                "Wishing you a wonderful day from everyone at AfyaMkononi.",
            )
            .await?;
            notification_repo::insert_if_new_with_ttl(
                &state.system_db,
                Uuid::new_v4(),
                recipient.user_id,
                "HOLIDAY_GREETING",
                &title,
                &body,
                Some("KENYAN_HOLIDAY"),
                Some(holiday.id),
                None,
                &format!(
                    "holiday:{}:{}:{}",
                    holiday.holiday_key,
                    today.year(),
                    recipient.user_id
                ),
                None,
                Some(86_400),
            )
            .await?;
        }
    }
    Ok(())
}

/// Milestone 4 `NEW_ARTICLE_PUBLISHED` — fans out once per newly-published
/// Doctor article to every active Patient, then marks the article processed
/// (`engagement_notified_at`) so it is never rescanned — a Patient who
/// registers long after an article was published is never retroactively
/// notified about it ("prevent historical events from being sent late").
/// `{article_title}` is the one and only dynamic value in this template —
/// genuine, already Doctor-authored and already-published content, never
/// text this backend originates itself.
pub async fn run_new_article_pass(state: &AppState) -> Result<(), sqlx::Error> {
    // One transaction per article: a round cut off at its time limit keeps
    // the articles it has finished.
    for _ in 0..20 {
        if !notify_one_new_article(state).await? {
            break;
        }
    }
    Ok(())
}

/// `false` when no article is waiting.
async fn notify_one_new_article(state: &AppState) -> Result<bool, sqlx::Error> {
    #[derive(Debug, sqlx::FromRow)]
    struct PendingArticle {
        id: Uuid,
        title: String,
        version: i32,
        published_at: DateTime<Utc>,
    }
    // Keep the row lock until fan-out and the processed marker commit. This
    // makes overlapping scheduler instances partition articles instead of
    // both rendering and attempting the same fan-out concurrently.
    let mut tx = state.system_db.begin().await?;
    let articles: Vec<PendingArticle> = sqlx::query_as(
        "SELECT id, title, version, published_at FROM doctor_articles \
          WHERE status = 'PUBLISHED' AND engagement_notified_at IS NULL \
          ORDER BY published_at ASC LIMIT 1 FOR UPDATE SKIP LOCKED",
    )
    .fetch_all(&mut *tx)
    .await?;
    if articles.is_empty() {
        tx.commit().await?;
        return Ok(false);
    }

    let patients: Vec<GreetingRecipient> = sqlx::query_as(
        "SELECT p.user_id, u.preferred_language AS language FROM patient_profiles p \
         JOIN users u ON u.id = p.user_id \
         WHERE p.user_id IS NOT NULL AND u.is_active = TRUE AND u.deleted_at IS NULL",
    )
    .fetch_all(&mut *tx)
    .await?;

    for article in articles {
        if article.published_at < Utc::now() - ChronoDuration::days(7) {
            sqlx::query(
                "UPDATE doctor_articles SET engagement_notified_at = clock_timestamp(), version = $2 \
                  WHERE id = $1 AND status = 'PUBLISHED' AND engagement_notified_at IS NULL",
            )
            .bind(article.id)
            .bind(article.version + 1)
            .execute(&mut *tx)
            .await?;
            continue;
        }
        for patient in &patients {
            let (title, body) = crate::services::NotificationService::render(
                &mut *tx,
                "new_article_published",
                &patient.language,
                &[],
                "New health article available",
                "A new health article is available in AfyaMkononi. Open the app to read it.",
            )
            .await?;
            notification_repo::insert_if_new_with_ttl(
                &mut *tx,
                Uuid::new_v4(),
                patient.user_id,
                "NEW_ARTICLE_PUBLISHED",
                &title,
                &body,
                Some("DOCTOR_ARTICLE"),
                Some(article.id),
                None,
                &format!("new-article:{}:{}", article.id, patient.user_id),
                Some(serde_json::json!({"article_title": article.title.clone()})),
                Some(604_800),
            )
            .await?;
        }
        // Matches `guard_doctor_article_update`'s requirement that every
        // update bump `version` by exactly one; the `status = 'PUBLISHED'`
        // guard means this silently no-ops (0 rows) if the article was
        // archived between the SELECT above and this UPDATE, rather than
        // tripping that trigger's own `OLD.status = 'ARCHIVED'` rejection.
        sqlx::query(
            "UPDATE doctor_articles SET engagement_notified_at = clock_timestamp(), version = $2 \
              WHERE id = $1 AND status = 'PUBLISHED' AND engagement_notified_at IS NULL",
        )
        .bind(article.id)
        .bind(article.version + 1)
        .execute(&mut *tx)
        .await?;
    }
    tx.commit().await?;
    Ok(true)
}

fn parse_hhmm(s: &str) -> Option<(u32, u32)> {
    let (h, m) = s.split_once(':')?;
    Some((h.parse().ok()?, m.parse().ok()?))
}

/// Exposed for the admin "mark all read"/listing-adjacent timeline, and for
/// tests that want to assert on a raw row's `metadata` without re-deriving
/// the whole `Notification` struct shape.
pub async fn find_by_dedup_key(
    state: &AppState,
    dedup_key: &str,
) -> Result<Option<Notification>, sqlx::Error> {
    sqlx::query_as::<_, Notification>("SELECT * FROM notifications WHERE dedup_key = $1")
        .bind(dedup_key)
        .fetch_optional(&state.system_db)
        .await
}
