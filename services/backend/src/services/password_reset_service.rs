// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Phase 2: Secure Email OTP Password Recovery — self-service password reset
//! for Patient, Doctor and (since 2026-11-14, product owner) Admin accounts.
//! Every response is identical whether or not the email belongs to an
//! eligible account, so the flow cannot be used to discover accounts.
//!
//! Three-step state machine, state derived from column presence rather than
//! a stored status (see `domain::models::PasswordResetRequest`'s doc
//! comment and `migrations/20261207000001_password_reset`):
//!
//!   REQUESTED --(correct OTP)--> OTP_VERIFIED --(new password)--> COMPLETED
//!
//! `request_reset` never reveals whether the submitted email corresponds to
//! an eligible account (anti-enumeration): the only secret in this flow is
//! the emailed OTP code itself, so `request_reset` returns the same
//! response regardless of outcome. `verify_otp` and `complete_reset` are
//! only reachable by someone who already holds a secret delivered out of
//! band (the emailed code, then the post-verification authorization value),
//! so neither needs — or attempts — anti-enumeration framing; both return
//! the same generic "invalid or expired" error for every failure mode,
//! exactly like the existing MFA challenge endpoints.
use crate::api::middleware::request_context::{self, REQUEST_CONTEXT};
use crate::crypto;
use crate::domain::ids::UserId;
use crate::domain::models::UserRole;
use crate::domain::validation;
use crate::email_delivery::{self, OtpEmailKind, TransactionalEmailKind};
use crate::error::{AppError, Refusal};
use crate::ip_jail;
use crate::repository::{
    doctor_repo, notification_repo, password_reset_repo, patient_repo, session_repo, user_repo,
    AppState,
};
use crate::short_memory::ANY_MEMORY;
use chrono::{Duration, Utc};
use uuid::Uuid;

/// 5 minutes, matching the approved copy's own wording
/// ("This code expires in **5 minutes**" — AFYAMKONONI_EMAIL_CONTENT_V1.md
/// "reset mail") and the brief's own default. The email template still takes
/// this as an explicit parameter rather than hardcoding "5 minutes" as text,
/// so the two can never silently drift apart.
pub const PASSWORD_RESET_OTP_TTL_SECONDS: i64 = 300;

/// A deliberately separate, shorter-lived window for the *second* secret
/// (the post-OTP-verification authorization) — long enough to fill in a new
/// password on a slow connection, short enough that an authorization a user
/// abandons mid-flow doesn't stay valid indefinitely.
const PASSWORD_RESET_AUTHORIZATION_TTL_SECONDS: i64 = 600;

/// How long the same completion may be sent again after its answer got lost.
const REPEAT_ANSWER_SECS: u64 = 600;

fn completed_key(authorization_hash: &str) -> String {
    format!("password-reset-done:{authorization_hash}")
}

/// `attempt` is the secret the app makes up for one check of one code, and
/// sends again with the same check (its `Idempotency-Key`).
fn verified_key(request: &str, otp_code: &str, attempt: &str) -> String {
    let all = format!("{request}:{otp_code}:{attempt}");
    format!("password-reset-verified:{}", crypto::hash_code(&all))
}

pub struct PasswordResetService;

impl PasswordResetService {
    fn feature_gate(state: &AppState) -> Result<(), AppError> {
        if !state.config.password_reset_enabled {
            return Err(AppError::NotFound(
                "Password reset is not available.".into(),
            ));
        }
        Ok(())
    }

    /// Step 1 (public, unauthenticated). Always returns `Ok` for a
    /// syntactically valid email — whether or not an eligible account was
    /// found, whether or not an email was actually sent — except for
    /// rate-limit/feature-availability rejections, which come before the
    /// account is looked up. Looking it up and sending the code happen after
    /// the answer, so neither the time it takes nor a failing email service
    /// tells the two apart; an undelivered code is reported to the Admins.
    ///
    /// The `Option<String>` is a development-only convenience, never an
    /// enumeration-safe value: it is `Some(code)` only when
    /// `ENVIRONMENT=development` and `DEV_AUTH_OTP_ENABLED=true` bypass real
    /// email delivery — the exact same narrow, already-established
    /// precedent `request_patient_email_otp`/`doctor_login_step1` use for
    /// their own `debug_otp_code`. This genuinely does distinguish an
    /// eligible account from an ineligible one, but only under a condition
    /// this codebase already treats as "local development only, never
    /// production" (and `validate_password_reset_policy` refuses to enable
    /// this feature at all outside development/test), so it is not a new
    /// real-world enumeration surface.
    pub async fn request_reset(state: &AppState, email: &str) -> Result<Option<String>, AppError> {
        Self::feature_gate(state)?;
        validation::validate_email(email)?;
        let email = crate::domain::validation::normalize_email(email);

        crate::services::auth_service::abuse::target_attempt(state, "password-reset", &email)
            .await?;

        // Spent for every address, with or without an account.
        crate::services::auth_service::abuse::otp_delivery(state, &email).await?;

        if state.config.environment == "development" && state.config.dev_auth_otp_enabled {
            return Self::issue_code(state, &email).await;
        }
        if !state.email_transport.is_configured() {
            return Err(AppError::Conflict(
                "Email OTP delivery is not configured.".into(),
            ));
        }
        let state = state.clone();
        let issuing = async move {
            if let Err(error) = Self::issue_code(&state, &email).await {
                tracing::error!(error = ?error, "The password reset code was not sent");
            }
        };
        // An incident it reports still carries this request's id.
        match request_context::current() {
            Some(context) => tokio::spawn(REQUEST_CONTEXT.scope(context, issuing)),
            None => tokio::spawn(issuing),
        };
        Ok(None)
    }

    /// Makes and sends the code, if `email` has an eligible account. The code
    /// itself is returned only under the development bypass.
    async fn issue_code(state: &AppState, email: &str) -> Result<Option<String>, AppError> {
        let Some(user) = Self::eligible_user(state, email).await? else {
            return Ok(None);
        };
        let code = crypto::generate_numeric_code(6);
        let token = Uuid::new_v4().to_string();
        let otp_expires_at = Utc::now() + Duration::seconds(PASSWORD_RESET_OTP_TTL_SECONDS);
        // Single atomic upsert, not a separate invalidate-then-insert: the
        // `password_reset_requests_user_id_unique` constraint
        // (migrations/20261208000001) makes this race-safe against a second,
        // concurrent `request_reset` call for the same account — see
        // `password_reset_repo::upsert_for_user`'s own doc comment.
        password_reset_repo::upsert_for_user(
            &state.auth_db,
            &token,
            user.id,
            &crypto::hash_code(&code),
            otp_expires_at,
        )
        .await?;

        let first_name = Self::first_name_for(state, &user).await;
        let rendered = crate::services::email_templates::render_password_reset_otp(
            &first_name,
            &code,
            PASSWORD_RESET_OTP_TTL_SECONDS / 60,
            &state.email_assets,
        );
        if let Err(error) = email_delivery::send_rendered_otp_email_tracked(
            state,
            email,
            &rendered,
            OtpEmailKind::PasswordReset,
            &token,
            otp_expires_at,
        )
        .await
        {
            password_reset_repo::delete(&state.auth_db, &token).await?;
            return Err(error);
        }

        let debug_code = (state.config.environment == "development"
            && state.config.dev_auth_otp_enabled)
            .then_some(code);
        Ok(debug_code)
    }

    /// Step 2 (public, unauthenticated). On success, returns a fresh,
    /// high-entropy, single-use authorization value the client must present
    /// to `complete_reset` — never the OTP code itself a second time.
    pub async fn verify_otp(
        state: &AppState,
        ip: &str,
        email: &str,
        otp_code: &str,
        attempt: Option<&str>,
    ) -> Result<(String, i64), AppError> {
        Self::feature_gate(state)?;
        let email = crate::domain::validation::normalize_email(email);
        let account_key = format!("password-reset:{email}");
        let invalid = || {
            AppError::refused(
                Refusal::InvalidVerificationCode,
                "Invalid or expired verification code.",
            )
        };

        ip_jail::check_network(&state.redis, ip).await?;
        ip_jail::check_account(&state.redis, &account_key).await?;

        let mut tx = state.auth_db.begin().await?;

        let Some(user) = Self::eligible_user_tx(&mut tx, &email).await? else {
            tx.commit().await?;
            ip_jail::record_failure(&state.redis, ip, &account_key).await?;
            return Err(invalid());
        };

        let Some(request) =
            password_reset_repo::find_active_for_user_for_update(&mut tx, user.id).await?
        else {
            tx.commit().await?;
            ip_jail::record_failure(&state.redis, ip, &account_key).await?;
            return Err(invalid());
        };

        let answered = attempt.map(|secret| verified_key(&request.token, otp_code, secret));
        let repeated = match &answered {
            Some(key) if request.authorization_hash.is_some() => {
                state.redis.take(key).await?.is_some()
            }
            _ => false,
        };
        if request.authorization_hash.is_some() && !repeated {
            // Already verified once (OTP_VERIFIED) — the OTP itself must
            // never be checked again from this state; treat exactly like an
            // unknown/expired request rather than re-validating a consumed
            // secret. Except for the very same check sent again because its
            // answer got lost (edge cases 2027-01-01, EC-22): the limits
            // below still apply, and the new authorization replaces the one
            // nobody received.
            tx.commit().await?;
            ip_jail::record_failure(&state.redis, ip, &account_key).await?;
            return Err(invalid());
        }

        // Whatever is wrong gets the one answer an unknown address gets too.
        let used_up = request.attempt_count >= request.max_attempts;
        if used_up || Utc::now() > request.otp_expires_at {
            password_reset_repo::delete(&mut *tx, &request.token).await?;
            tx.commit().await?;
            ip_jail::record_failure(&state.redis, ip, &account_key).await?;
            return Err(invalid());
        }
        if !crypto::verify_code(otp_code, &request.code_hash) {
            password_reset_repo::increment_attempts(&mut tx, &request.token).await?;
            tx.commit().await?;
            ip_jail::record_failure(&state.redis, ip, &account_key).await?;
            return Err(invalid());
        }

        let authorization = Uuid::new_v4().to_string();
        let authorization_hash = crypto::hash_code(&authorization);
        let authorization_expires_at =
            Utc::now() + Duration::seconds(PASSWORD_RESET_AUTHORIZATION_TTL_SECONDS);
        password_reset_repo::mark_verified(
            &mut tx,
            &request.token,
            &authorization_hash,
            authorization_expires_at,
        )
        .await?;
        tx.commit().await?;
        ip_jail::record_success(&state.redis, &account_key).await?;
        if let Some(key) = answered {
            let noted = state
                .redis
                .keep(&key, "1", REPEAT_ANSWER_SECS, ANY_MEMORY)
                .await;
            if let Err(error) = noted {
                tracing::warn!(%error, "A verified reset code could not be noted");
            }
        }

        Ok((authorization, PASSWORD_RESET_AUTHORIZATION_TTL_SECONDS))
    }

    /// Step 3 (public, unauthenticated). Consumes the authorization value
    /// exactly once (the row is deleted inside the same transaction that
    /// updates the password), sets the new password, and revokes every
    /// existing session for the account — whoever held the old password's
    /// live tokens is signed out everywhere, exactly like the authenticated
    /// change-password flow, except here there is no "current session" to
    /// exempt.
    pub async fn complete_reset(
        state: &AppState,
        reset_authorization: &str,
        new_password: &str,
    ) -> Result<(), AppError> {
        Self::feature_gate(state)?;
        let invalid = || AppError::Unauthorized("Invalid or expired reset authorization.".into());
        if reset_authorization.is_empty() || reset_authorization.len() > 256 {
            return Err(invalid());
        }
        validation::validate_password_strength(new_password)?;

        let authorization_hash = crypto::hash_code(reset_authorization);

        let mut tx = state.auth_db.begin().await?;
        let Some(request) = password_reset_repo::find_by_authorization_hash_for_update(
            &mut tx,
            &authorization_hash,
        )
        .await?
        else {
            tx.commit().await?;
            if Self::completed_before(state, &authorization_hash, new_password).await? {
                return Ok(());
            }
            return Err(invalid());
        };
        let Some(authorization_expires_at) = request.authorization_expires_at else {
            // Unreachable in practice (authorization_hash and
            // authorization_expires_at are only ever written together by
            // `mark_verified`), but fail closed rather than trust that
            // column coupling implicitly.
            tx.commit().await?;
            return Err(invalid());
        };
        if Utc::now() > authorization_expires_at {
            password_reset_repo::delete(&mut *tx, &request.token).await?;
            tx.commit().await?;
            return Err(AppError::Unauthorized(
                "This reset session has expired. Please start again.".into(),
            ));
        }

        let Some(user) = user_repo::find_by_id(&mut *tx, request.user_id)
            .await?
            .filter(|u| Self::is_reset_eligible_role(u.role) && u.is_active)
        else {
            // The account was deactivated/changed role between steps 2 and
            // 3 — fail closed, same generic message as any other failure
            // here (no new oracle).
            password_reset_repo::delete(&mut *tx, &request.token).await?;
            tx.commit().await?;
            return Err(invalid());
        };

        let new_hash = crypto::hash_password_async(new_password.to_owned()).await?;
        user_repo::update_password_hash(&mut *tx, user.id, &new_hash).await?;
        // Invalidates every outstanding recovery challenge for this account
        // (not just the one matched by this authorization), not merely the
        // single row looked up above: a second, concurrently-requested reset
        // flow for the same account (`request_reset`'s own
        // `invalidate_all_for_user` call races against this one outside any
        // shared lock) could otherwise leave a second, still-live row behind
        // after this one completes. Scoped by `user.id`, so this never
        // touches another account's reset state. Password update, challenge
        // invalidation, and session revocation all happen under the same
        // `tx`, committed or rolled back together.
        password_reset_repo::invalidate_all_for_user(&mut *tx, user.id).await?;
        session_repo::delete_pending_sign_ins(&mut tx, user.id).await?;
        let revoked = session_repo::revoke_all_sessions_for_user(&mut *tx, user.id).await?;
        // Every phone is signed out now, so none may keep showing this
        // account's messages. Row security needs the account named first.
        sqlx::query("SELECT set_config('app.current_user_id', $1, true)")
            .bind(user.id.to_string())
            .execute(&mut *tx)
            .await?;
        notification_repo::device_tokens::disable_all_but(&mut *tx, user.id, None).await?;
        crate::services::AuditService::log_in_tx(
            &mut *tx,
            crate::services::AuditLogEntry::new(
                Some(user.id),
                user.role,
                "PASSWORD_RESET",
                "USER",
                Some(user.id.into_inner()),
                "SUCCESS",
            )
            .with_after(serde_json::json!({ "sessions_revoked": revoked })),
        )
        .await?;
        // Before the commit, so that a repeat which waited for it finds this.
        // If the commit fails, the password does not match and nothing is said.
        Self::remember_completed(state, &authorization_hash, user.id).await;
        tx.commit().await?;

        tracing::info!(
            revoked_sessions = revoked,
            "Password reset completed via email OTP; all sessions revoked"
        );

        if let Some(recipient) = user.email.clone() {
            Self::lift_sign_in_lock(state, user.role, &recipient).await;
            let first_name = Self::first_name_for(state, &user).await;
            let rendered = crate::services::email_templates::render_password_changed(
                &first_name,
                &state.email_assets,
            );
            // Bounded wait: the reset has committed (bug audit backend 5).
            email_delivery::send_templated_email_within(
                state,
                recipient,
                rendered,
                TransactionalEmailKind::PasswordChanged,
                format!("password-reset-completed:{}", Uuid::new_v4()),
                email_delivery::BEST_EFFORT_EMAIL_WAIT,
            )
            .await;
        }
        Ok(())
    }

    /// Whoever set a new password with an emailed code is the owner: wrong
    /// tries with the old one no longer hold the account back. They used to
    /// wait up to 15 minutes with the right password (2027-01-01). Best
    /// effort: the lock also ends by itself.
    async fn lift_sign_in_lock(state: &AppState, role: UserRole, email: &str) {
        let email = validation::normalize_email(email);
        let surfaces: &[&str] = match role {
            UserRole::Patient => &["patient"],
            UserRole::Doctor => &["care", "doctor"],
            UserRole::Peer => &["care", "peer"],
            _ => &["admin"],
        };
        for surface in surfaces {
            let account = format!("{surface}:{email}");
            let lock = ip_jail::lift_lock(&state.redis, &account).await;
            let tries =
                crate::services::auth_service::abuse::forget_target(state, surface, &email).await;
            if let Err(error) = lock.and(tries) {
                tracing::warn!(%error, "A sign-in lock could not be lifted after a new password");
            }
        }
    }

    /// Notes that this authorization set a password, for a repeat whose first
    /// answer got lost. Without Redis the repeat is refused, as it used to be.
    async fn remember_completed(state: &AppState, authorization_hash: &str, user: UserId) {
        let mut command = deadpool_redis::redis::cmd("SET");
        command
            .arg(completed_key(authorization_hash))
            .arg(user.to_string())
            .arg("EX")
            .arg(REPEAT_ANSWER_SECS);
        let noted: Result<(), _> = state.redis.ask(&command).await;
        if let Err(error) = noted {
            tracing::warn!(%error, "A completed password reset could not be noted");
        }
    }

    /// Whether this very completion was done already: the same authorization
    /// and the password the account has now. Nothing happens a second time.
    async fn completed_before(
        state: &AppState,
        authorization_hash: &str,
        new_password: &str,
    ) -> Result<bool, AppError> {
        let mut command = deadpool_redis::redis::cmd("GET");
        command.arg(completed_key(authorization_hash));
        let noted: Option<String> = state.redis.ask(&command).await.unwrap_or(None);
        let Some(user) = noted.and_then(|id| id.parse::<Uuid>().ok()) else {
            return Ok(false);
        };
        let password_hash = user_repo::find_by_id(&state.auth_db, UserId::from(user))
            .await?
            .filter(|u| u.is_active)
            .and_then(|u| u.password_hash);
        match password_hash {
            Some(hash) => crypto::verify_password_async(new_password.to_owned(), hash).await,
            None => Ok(false),
        }
    }

    /// Admins were excluded until the product owner asked for Admin Web
    /// forgot-password (2026-11-14). The flow's anti-enumeration, OTP limits,
    /// IP jail, single-use authorization and full session revocation apply to
    /// every role alike.
    fn is_reset_eligible_role(role: UserRole) -> bool {
        matches!(
            role,
            UserRole::Patient | UserRole::Doctor | UserRole::Admin | UserRole::Peer
        )
    }

    /// `None` covers every ineligible case uniformly (no account, wrong
    /// role — including Admin — inactive, deleted, or no password set), so
    /// `request_reset` cannot distinguish any of them from the outside.
    async fn eligible_user(
        state: &AppState,
        email: &str,
    ) -> Result<Option<crate::domain::models::User>, AppError> {
        Ok(user_repo::find_by_email(&state.auth_db, email)
            .await?
            .filter(|u| {
                Self::is_reset_eligible_role(u.role) && u.is_active && u.password_hash.is_some()
            }))
    }

    async fn eligible_user_tx(
        tx: &mut sqlx::Transaction<'_, sqlx::Postgres>,
        email: &str,
    ) -> Result<Option<crate::domain::models::User>, AppError> {
        Ok(user_repo::find_by_email(&mut **tx, email)
            .await?
            .filter(|u| {
                Self::is_reset_eligible_role(u.role) && u.is_active && u.password_hash.is_some()
            }))
    }

    /// Role-aware display name lookup, mirroring
    /// `auth_handlers::resolve_display_name_for_email` — duplicated rather
    /// than shared because that helper lives in the handler layer and is
    /// private to it; both independently fall back to an empty string
    /// (`fallback_name` in `email_templates` renders that as "there").
    /// Deliberately queried via `state.db` (`hellodoctor_api`), never
    /// `state.auth_db`: `doctor_profiles`/`patient_profiles` are ordinary
    /// content tables outside the auth worker's grant, exactly as the
    /// existing change-password flow already established.
    async fn first_name_for(state: &AppState, user: &crate::domain::models::User) -> String {
        account_first_name(state, user).await
    }
}

/// First name for an account email greeting, or "" (the templates then say
/// "Hello there"). Read on the system-worker pool: the ordinary API pool
/// runs under row-level security with no caller context here and sees no
/// profile rows, which is how these emails used to lose the name.
pub async fn account_first_name(state: &AppState, user: &crate::domain::models::User) -> String {
    let full_name = match user.role {
        UserRole::Doctor => doctor_repo::find_by_user_id(&state.system_db, user.id)
            .await
            .ok()
            .flatten()
            .map(|d| d.full_name),
        UserRole::Patient => patient_repo::find_by_user_id(&state.system_db, user.id)
            .await
            .ok()
            .flatten()
            .map(|p| p.full_name),
        UserRole::Peer => crate::repository::peer_repo::find_by_user_id(&state.system_db, user.id)
            .await
            .ok()
            .flatten()
            .map(|p| p.full_name),
        _ => None,
    };
    let name = full_name.unwrap_or_default();
    let mut words = name.split_whitespace();
    let first = words.next().unwrap_or_default();
    // A doctor stored as "Dr. Jane Mwangi" is greeted "Jane", not "Dr.".
    if user.role == UserRole::Doctor
        && matches!(first.to_ascii_lowercase().as_str(), "dr" | "dr." | "doctor")
    {
        return words.next().unwrap_or_default().to_string();
    }
    first.to_string()
}
