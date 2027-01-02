// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::crypto;
use crate::domain::ids::{PatientProfileId, UserId};
use crate::domain::models::*;
use crate::domain::validation;
use crate::error::{AppError, Refusal};
use crate::ip_jail;
use crate::repository::{
    doctor_repo, email_outbox_repo, legal_repo, notification_repo, patient_auth_repo, patient_repo,
    session_repo, user_repo, AppState,
};
use crate::services::email_templates::{render_sign_up_not_finished, AlreadyTaken};
use crate::services::unconfirmed_sign_up;
use crate::short_memory::ANY_MEMORY;
use chrono::{Duration, Utc};
use rand::RngCore;
use serde::Serialize;
use uuid::Uuid;

/// Signing in is the only moment the password itself is here, so a hash made
/// with older settings is replaced then. It never stands in the way of
/// signing in: a busy server or a failed write leaves it for the next time.
async fn renew_password_hash(state: &AppState, user_id: UserId, password: &str, hash: &str) {
    if !crypto::hash_is_outdated(hash) {
        return;
    }
    let Ok(new_hash) = crypto::hash_password_async(password.to_owned()).await else {
        return;
    };
    if let Err(error) =
        user_repo::renew_password_hash(&state.auth_db, user_id, hash, &new_hash).await
    {
        tracing::warn!(%user_id, %error, "Password hash not renewed");
    }
}

const OTP_MAX_ATTEMPTS: i16 = 3;
const REFRESH_TOKEN_TTL_DAYS: i64 = 7;
/// A website session (every Admin, and doctors on Doctor Web) is over after
/// this time, however active it is (product owner, 2026-12-27).
const WEB_SESSION_TTL_HOURS: i64 = 6;
const MFA_CHALLENGE_TTL_SECONDS: i64 = 300;

#[path = "auth_abuse.rs"]
pub mod abuse;
#[path = "device_proof.rs"]
pub mod device_proof;

#[derive(Debug, Serialize)]
pub struct LoginUserDto {
    pub id: UserId,
    pub role: UserRole,
    pub phone_number: String,
}

#[derive(Debug, Serialize)]
pub struct LoginResponseDto {
    pub access_token: String,
    pub refresh_token: String,
    pub device_bound: bool,
    pub user: LoginUserDto,
}

/// The two Care-app roles that sign in with email + password + emailed code.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CareRole {
    Doctor,
    Peer,
}

impl CareRole {
    pub fn user_role(self) -> UserRole {
        match self {
            CareRole::Doctor => UserRole::Doctor,
            CareRole::Peer => UserRole::Peer,
        }
    }

    /// Abuse-control and account-jail namespace (`doctor:` keeps its
    /// existing keys, so live jails are unaffected).
    pub fn scope(self) -> &'static str {
        match self {
            CareRole::Doctor => "doctor",
            CareRole::Peer => "peer",
        }
    }

    fn email_kind(self) -> crate::email_delivery::OtpEmailKind {
        match self {
            CareRole::Doctor => crate::email_delivery::OtpEmailKind::Doctor,
            CareRole::Peer => crate::email_delivery::OtpEmailKind::Peer,
        }
    }
}

pub struct AuthService;

impl AuthService {
    pub async fn request_patient_email_otp(
        state: &AppState,
        email: &str,
        password: &str,
        phone: Option<&str>,
        register: bool,
        profile: Option<&patient_auth_repo::PatientRegistrationProfile>,
    ) -> Result<(String, i64, Option<String>), AppError> {
        validation::validate_email(email)?;
        abuse::target_attempt(
            state,
            if register {
                "patient-register"
            } else {
                "patient"
            },
            email,
        )
        .await?;
        if register {
            validation::validate_password_strength(password)?;
            let profile = profile
                .ok_or_else(|| AppError::Validation("Registration profile is required.".into()))?;
            // Kenya's date, and the birthday counted by month and day (bug
            // audit backend services S-12: the day of the year is off by one
            // after 28 February in a leap year, and the UTC date is still
            // yesterday until 03:00 in Kenya).
            let today = crate::domain::kenya_time::kenya_today(Utc::now());
            let age = crate::domain::kenya_time::age_on(profile.date_of_birth, today);
            if profile.full_name.trim().chars().count() < 2
                || profile.full_name.trim().chars().count() > 120
                || profile.full_name.chars().any(char::is_control)
            {
                return Err(AppError::Validation(
                    "Enter your full name (2 to 120 characters).".into(),
                ));
            }
            validation::validate_person_name(&profile.full_name)?;
            if !(18..=120).contains(&age) || profile.date_of_birth > today {
                return Err(AppError::Validation("Self-registration requires age 18 to 120. Use an adult guardian's family profile for a child.".into()));
            }
            validation::validate_residential_address(&profile.residential_address)?;
            let county = profile.county.as_deref();
            county.map(validation::programme_county).transpose()?;
            let active_count = user_repo::count_active(&state.auth_db).await?;
            if active_count as u32 >= state.config.max_active_users {
                return Err(AppError::CapacityLimitReached(
                    "Pilot capacity reached. Please try again later.".into(),
                ));
            }
        } else if password.is_empty() || password.len() > 1024 {
            return Err(AppError::refused(
                Refusal::InvalidCredentials,
                "Invalid email or password.",
            ));
        }
        if let Some(phone) = phone {
            validation::validate_phone_number(phone)?;
        }
        let email = crate::domain::validation::normalize_email(email);
        let existing = user_repo::find_by_email(&state.auth_db, &email).await?;
        let existing_id = existing.as_ref().map(|u| u.id).filter(|_| !register);
        // A sign-up with an email or phone number that already has an account
        // is answered, step by step, like any other: an outsider must not
        // learn who has an account here. Its code can never match, and the
        // email to that address says why instead.
        let mut taken = None;
        if register {
            let phone_taken = match phone {
                Some(phone) => user_repo::find_by_phone(&state.auth_db, phone)
                    .await?
                    .is_some(),
                None => false,
            };
            if existing.is_some() {
                taken = Some(AlreadyTaken::Email);
            } else if phone_taken {
                taken = Some(AlreadyTaken::Phone);
            }
        } else {
            // Each fast-exit path below runs a dummy Argon2id verification
            // before returning, so "account doesn't exist / wrong role /
            // inactive / no password set" costs comparable CPU time to a
            // genuine wrong-password check instead of returning instantly —
            // closing the timing gap that would otherwise let a caller infer
            // account existence/state from response latency alone.
            match existing.filter(|u| u.role == UserRole::Patient && u.is_active) {
                Some(user) => match user.password_hash.as_deref() {
                    Some(hash) => {
                        if !crypto::verify_password_async(password.to_owned(), hash.to_owned())
                            .await?
                        {
                            return Err(AppError::refused(
                                Refusal::InvalidCredentials,
                                "Invalid email or password.",
                            ));
                        }
                        renew_password_hash(state, user.id, password, hash).await;
                    }
                    None => {
                        crypto::verify_password_dummy_async().await?;
                        return Err(AppError::refused(
                            Refusal::InvalidCredentials,
                            "Invalid email or password.",
                        ));
                    }
                },
                None => {
                    crypto::verify_password_dummy_async().await?;
                    return Err(AppError::refused(
                        Refusal::InvalidCredentials,
                        "Invalid email or password.",
                    ));
                }
            }
        }
        // Google Play review accounts sign in with a fixed code and no email
        // (services::play_review); only after the password matched.
        let review_code = match (register, existing_id) {
            (false, Some(user_id)) => {
                crate::services::play_review::fixed_code(state, user_id, &email).await?
            }
            _ => None,
        };
        if review_code.is_none()
            && state.config.environment != "development"
            && !state.config.email_configured()
        {
            return Err(AppError::Conflict(
                "Email OTP delivery is not configured.".into(),
            ));
        }
        if register {
            abuse::registration_otp_delivery(state, &email).await?;
            if taken.is_some() && unconfirmed_sign_up::give_way(state, &email, phone).await? {
                taken = None;
            }
        } else {
            abuse::otp_delivery(state, &email).await?;
        }
        let code = review_code
            .clone()
            .unwrap_or_else(|| crypto::generate_numeric_code(6));
        let token = Uuid::new_v4().to_string();
        let password_hash = if register {
            Some(crypto::hash_password_async(password.to_owned()).await?)
        } else {
            None
        };
        let expires_at = Utc::now() + Duration::seconds(MFA_CHALLENGE_TTL_SECONDS);
        let code_hash = match taken {
            Some(_) => crypto::hash_code(&Uuid::new_v4().to_string()),
            None => crypto::hash_code(&code),
        };
        patient_auth_repo::insert(
            &state.auth_db,
            &token,
            &email,
            phone,
            password_hash.as_deref(),
            existing_id,
            if register { "REGISTER" } else { "LOGIN" },
            &code_hash,
            expires_at,
            profile,
        )
        .await?;
        if let (Some(_), Some(user_id)) = (&review_code, existing_id) {
            if let Err(error) =
                crate::services::play_review::audit_fixed_code(state, user_id, UserRole::Patient)
                    .await
            {
                patient_auth_repo::delete(&state.auth_db, &token).await?;
                return Err(error);
            }
            let debug_code = (state.config.environment == "development"
                && state.config.dev_auth_otp_enabled)
                .then_some(code);
            return Ok((token, MFA_CHALLENGE_TTL_SECONDS, debug_code));
        }
        let first_name = if register {
            profile
                .map(|p| p.full_name.as_str())
                .and_then(|n| n.split_whitespace().next())
                .unwrap_or_default()
                .to_string()
        } else {
            // The system-worker pool: the API pool runs under row-level
            // security with no caller here and sees no profile, so this email
            // always said "Hello there" (bug audit backend services S-15).
            match existing_id {
                Some(uid) => patient_repo::find_by_user_id(&state.system_db, uid)
                    .await
                    .ok()
                    .flatten()
                    .map(|p| p.full_name)
                    .unwrap_or_default()
                    .split_whitespace()
                    .next()
                    .unwrap_or_default()
                    .to_string(),
                None => String::new(),
            }
        };
        let rendered = match taken {
            Some(taken) => render_sign_up_not_finished(taken, &state.email_assets),
            None => crate::services::email_templates::render_patient_login_otp(
                &first_name,
                &code,
                MFA_CHALLENGE_TTL_SECONDS / 60,
                &state.email_assets,
            ),
        };
        if let Err(error) = crate::email_delivery::send_rendered_otp_email_tracked(
            state,
            &email,
            &rendered,
            crate::email_delivery::OtpEmailKind::Patient,
            &token,
            expires_at,
        )
        .await
        {
            patient_auth_repo::delete(&state.auth_db, &token).await?;
            return Err(error);
        }
        let debug_code = (state.config.environment == "development"
            && state.config.dev_auth_otp_enabled)
            .then_some(code);
        Ok((token, MFA_CHALLENGE_TTL_SECONDS, debug_code))
    }

    pub async fn verify_patient_email_otp(
        state: &AppState,
        token: &str,
        otp_code: &str,
        accepted_documents: &[crate::api::v1::auth_handlers::AcceptedDocument],
    ) -> Result<LoginResponseDto, AppError> {
        Self::verify_patient_email_otp_with_device(state, token, otp_code, accepted_documents, None)
            .await
    }

    pub async fn verify_patient_email_otp_with_device(
        state: &AppState,
        token: &str,
        otp_code: &str,
        accepted_documents: &[crate::api::v1::auth_handlers::AcceptedDocument],
        device_key: Option<String>,
    ) -> Result<LoginResponseDto, AppError> {
        let mut tx = state.auth_db.begin().await?;
        let Some(challenge) = patient_auth_repo::find_for_update(&mut tx, token).await? else {
            drop(tx);
            return Self::repeat_sign_in(state, token, otp_code, device_key).await;
        };
        let documents = if challenge.flow == "REGISTER" {
            let documents = legal_repo::list_current(&mut *tx).await?;
            // PATIENT_DATA_RIGHTS stopped being offered in migration
            // 20261222000025: its content is in the Privacy Policy.
            let types = [
                "PATIENT_DATA_SHARING_CONSENT",
                "PATIENT_TERMS",
                "PATIENT_PRIVACY_NOTICE",
            ];
            let required: Vec<_> = documents
                .into_iter()
                .filter(|d| types.contains(&d.document_type.as_str()))
                .collect();
            if required.len() != types.len() {
                return Err(AppError::internal(
                    "Patient legal documents are not configured.".into(),
                ));
            }
            if required.iter().any(|doc| {
                !accepted_documents.iter().any(|a| {
                    a.document_type == doc.document_type.as_str() && a.version == doc.version
                })
            }) {
                return Err(AppError::Validation("Read and accept the current Terms of Service, Privacy Policy and Patient Consent before registration.".into()));
            }
            required
        } else {
            Vec::new()
        };
        if Utc::now() >= challenge.expires_at {
            patient_auth_repo::delete(&mut *tx, token).await?;
            tx.commit().await?;
            return Err(AppError::refused(
                Refusal::InvalidVerificationCode,
                "Verification session expired. Please try again.",
            ));
        }
        if challenge.attempts >= OTP_MAX_ATTEMPTS {
            return Err(AppError::RateLimitExceeded(
                "Too many incorrect attempts. Please request a new code.".into(),
            ));
        }
        if !crypto::verify_code(otp_code, &challenge.code_hash) {
            patient_auth_repo::increment_attempts(&mut tx, token).await?;
            tx.commit().await?;
            return Err(AppError::refused(
                Refusal::InvalidVerificationCode,
                "Incorrect verification code.",
            ));
        }
        patient_auth_repo::delete(&mut *tx, token).await?;
        let (user, new_patient) = if challenge.flow == "REGISTER" {
            let phone = challenge.phone_number.as_deref().ok_or_else(|| {
                AppError::Validation("A phone number is required for registration.".into())
            })?;
            let password_hash = challenge.password_hash.as_deref().ok_or_else(|| {
                AppError::internal("Registration challenge is incomplete.".into())
            })?;
            // One email is one account and one role: the address may have
            // been taken (e.g. by a Doctor or Peer registration) after this
            // challenge was issued, so the unique index decides here.
            let user = user_repo::create_patient_user_with_credentials(
                &mut *tx,
                &challenge.email,
                phone,
                password_hash,
            )
            .await
            .map_err(|error| match &error {
                sqlx::Error::Database(db) if db.code().as_deref() == Some("23505") => {
                    AppError::Conflict("Registration details are already in use.".into())
                }
                _ => AppError::from(error),
            })?;
            (user, true)
        } else {
            let user_id = challenge
                .user_id
                .ok_or_else(|| AppError::internal("Login challenge is incomplete.".into()))?;
            let user = user_repo::find_by_id(&mut *tx, user_id)
                .await?
                .ok_or_else(|| AppError::Unauthorized("Patient account unavailable.".into()))?;
            (user, false)
        };
        if user.role != UserRole::Patient || !user.is_active {
            return Err(AppError::Unauthorized(
                "Patient account unavailable.".into(),
            ));
        }
        sqlx::query("SELECT set_config('app.current_user_id',$1,true),set_config('app.current_role','PATIENT',true),set_config('app.current_doctor_id','',true),set_config('app.current_session_id','',true),set_config('app.current_request_id','',true)").bind(user.id.to_string()).execute(&mut *tx).await?;
        sqlx::query("SELECT set_config('app.current_patient_id',COALESCE((SELECT id::text FROM patient_profiles WHERE user_id=$1),''),true)").bind(user.id).execute(&mut *tx).await?;
        let mut new_patient_full_name: Option<String> = None;
        if !patient_repo::exists_for_user_id(&mut *tx, user.id).await? {
            let details: patient_auth_repo::PatientRegistrationProfile =
                serde_json::from_value(challenge.registration_profile.ok_or_else(|| {
                    AppError::Validation(
                        "Registration details expired. Please register again.".into(),
                    )
                })?)
                .map_err(|_| AppError::internal("Invalid registration profile.".into()))?;
            let now = Utc::now();
            let profile = PatientProfile {
                id: PatientProfileId::new(),
                user_id: Some(user.id),
                full_name: details.full_name.trim().to_owned(),
                date_of_birth: details.date_of_birth,
                gender: details.gender,
                blood_group: None,
                weight_kg: None,
                emergency_contact_phone: None,
                emergency_contact_relation: None,
                guardian_patient_id: None,
                relationship: None,
                created_at: now,
                updated_at: now,
            };
            new_patient_full_name = Some(profile.full_name.clone());
            let address = validation::validate_residential_address(&details.residential_address)?;
            let county = details.county.as_deref();
            let county = county.map(validation::programme_county).transpose()?;
            patient_repo::insert_with_home(&mut *tx, &profile, &address, county).await?;
        }
        if new_patient {
            for consent in documents {
                let now = Utc::now();
                legal_repo::insert(
                    &mut *tx,
                    &LegalAcceptance {
                        id: Uuid::new_v4(),
                        user_id: user.id,
                        document_type: consent.document_type,
                        document_version: consent.version.clone(),
                        document_hash: consent.document_hash.clone(),
                        accepted_at: now,
                        request_id: None,
                        session_id: None,
                        ip_hash: None,
                        app_version: None,
                        platform: None,
                        locale: None,
                        created_at: now,
                    },
                )
                .await?;
            }
        }

        // Phase 1B: atomic creation of the email intent alongside the
        // business event, on this same transaction — only sent when a real
        // name was actually captured at registration (this function is the
        // email+password path, where it always is for a genuinely new
        // account); never guessed or defaulted. Content is rendered later,
        // at dispatch time, by `services::email_dispatch_worker` — see
        // `email_outbox_repo::enqueue_transactional`'s own doc comment.
        let welcome_outbox_id = if new_patient && new_patient_full_name.is_some() {
            let id = Uuid::new_v4();
            let dedup_key = format!("patient-welcome:{}", user.id);
            email_outbox_repo::enqueue_transactional(
                &mut *tx,
                id,
                "PATIENT_WELCOME",
                &challenge.email,
                &dedup_key,
                "USER",
                user.id.into_inner(),
                email_outbox_repo::transactional_email_expiry(),
            )
            .await?;
            Some(id)
        } else {
            None
        };
        tx.commit().await?;

        // Fire-and-forget, after commit (never awaited — must not delay this
        // already-committed registration's response): a best-effort
        // immediate send attempt. The durable fallback is the periodic
        // scheduler pass, which will pick this row up regardless even if
        // the process restarts before this spawned task ever runs.
        if let Some(outbox_id) = welcome_outbox_id {
            let state = state.clone();
            tokio::spawn(async move {
                crate::services::email_dispatch_worker::dispatch_now(&state, outbox_id).await;
            });
        }

        Self::finish_sign_in(state, &user, token, otp_code, device_key).await
    }

    /// Doctor step 1: real Argon2id password verification, issues a second-factor challenge.
    /// In `development`, the plaintext second-factor code is also returned.
    pub async fn doctor_login_step1(
        state: &AppState,
        email: &str,
        password: &str,
    ) -> Result<(String, Option<String>), AppError> {
        Self::care_login_step1(state, email, password, CareRole::Doctor).await
    }

    /// Peer Navigator step 1: same password + emailed-code sign-in as a doctor.
    pub async fn peer_login_step1(
        state: &AppState,
        email: &str,
        password: &str,
    ) -> Result<(String, Option<String>), AppError> {
        Self::care_login_step1(state, email, password, CareRole::Peer).await
    }

    /// Care-app sign-in for either role: the account's own role decides
    /// whether the doctor or the peer flow runs. An unknown email or any
    /// other role fails exactly like a wrong password (the doctor path's
    /// dummy verification), so the endpoint reveals nothing about accounts.
    pub async fn care_any_login_step1(
        state: &AppState,
        email: &str,
        password: &str,
    ) -> Result<(String, Option<String>), AppError> {
        validation::validate_email(email)?;
        let role = user_repo::find_by_email(&state.auth_db, email)
            .await?
            .map(|u| u.role);
        let care = if role == Some(UserRole::Peer) {
            CareRole::Peer
        } else {
            CareRole::Doctor
        };
        Self::care_login_step1(state, email, password, care).await
    }

    /// Verifies the emailed code for either Care-app role; the challenge's
    /// account decides which role's checks apply.
    pub async fn care_any_verify_otp_with_device(
        state: &AppState,
        ip: &str,
        session_token: &str,
        otp_code: &str,
        device_key: Option<String>,
    ) -> Result<LoginResponseDto, AppError> {
        let challenge_user: Option<UserId> =
            sqlx::query_scalar("SELECT user_id FROM pending_mfa_challenges WHERE token = $1")
                .bind(session_token)
                .fetch_optional(&state.auth_db)
                .await
                .ok()
                .flatten();
        let role = match challenge_user {
            Some(id) => user_repo::find_by_id(&state.auth_db, id)
                .await?
                .map(|u| u.role),
            None => None,
        };
        let care = if role == Some(UserRole::Peer) {
            CareRole::Peer
        } else {
            CareRole::Doctor
        };
        Self::care_verify_otp_with_device(state, ip, session_token, otp_code, device_key, care)
            .await
    }

    /// Care-app (Doctor or Peer Navigator) step 1: real Argon2id password
    /// verification, then an emailed second-factor challenge. Shared so the
    /// two roles cannot drift apart in their brute-force protections.
    async fn care_login_step1(
        state: &AppState,
        email: &str,
        password: &str,
        care: CareRole,
    ) -> Result<(String, Option<String>), AppError> {
        let invalid_credentials =
            || AppError::refused(Refusal::InvalidCredentials, "Invalid email or password.");
        validation::validate_email(email)?;
        if password.is_empty() || password.len() > 1024 {
            return Err(invalid_credentials());
        }
        abuse::target_attempt(state, care.scope(), email).await?;

        // Each fast-exit path runs a dummy Argon2id verification before
        // returning — see `request_patient_email_otp`'s matching comment.
        let user = match user_repo::find_by_email(&state.auth_db, email).await? {
            Some(u) if u.role == care.user_role() && u.is_active => u,
            _ => {
                crypto::verify_password_dummy_async().await?;
                return Err(invalid_credentials());
            }
        };
        // Confirms a doctor_profiles row actually exists for this user (and
        // not e.g. a deleted/orphaned account) — the profile itself isn't
        // otherwise needed here; downstream steps resolve doctor context
        // from the user id in the issued claims.
        let display_name = match care {
            CareRole::Doctor => doctor_repo::find_by_user_id(&state.auth_db, user.id)
                .await?
                .map(|d| d.full_name),
            CareRole::Peer => {
                crate::repository::peer_repo::find_by_user_id(&state.auth_db, user.id)
                    .await?
                    .map(|p| p.full_name)
            }
        };
        let Some(display_name) = display_name else {
            crypto::verify_password_dummy_async().await?;
            return Err(invalid_credentials());
        };
        let Some(hash) = user.password_hash.as_deref() else {
            crypto::verify_password_dummy_async().await?;
            return Err(invalid_credentials());
        };

        if !crypto::verify_password_async(password.to_owned(), hash.to_owned()).await? {
            return Err(invalid_credentials());
        }
        renew_password_hash(state, user.id, password, hash).await;

        // Google Play review accounts (services::play_review).
        let review_code = crate::services::play_review::fixed_code(state, user.id, email).await?;
        if review_code.is_none()
            && state.config.environment != "development"
            && !state.config.email_configured()
        {
            return Err(AppError::Conflict(
                "Email verification is temporarily unavailable.".into(),
            ));
        }

        abuse::otp_delivery(state, email).await?;
        let code = review_code
            .clone()
            .unwrap_or_else(|| crypto::generate_numeric_code(6));
        let code_hash = crypto::hash_code(&code);
        let token = Uuid::new_v4().to_string();
        let expires_at = Utc::now() + Duration::seconds(MFA_CHALLENGE_TTL_SECONDS);
        session_repo::insert_pending_challenge(
            &state.auth_db,
            &token,
            user.id,
            &code_hash,
            expires_at,
        )
        .await?;

        if review_code.is_some() {
            if let Err(error) =
                crate::services::play_review::audit_fixed_code(state, user.id, care.user_role())
                    .await
            {
                session_repo::delete_pending_challenge(&state.auth_db, &token).await?;
                return Err(error);
            }
            let debug_code = (state.config.environment == "development"
                && state.config.dev_auth_otp_enabled)
                .then_some(code);
            return Ok((token, debug_code));
        }

        let first_name = display_name
            .split_whitespace()
            .next()
            .unwrap_or_default()
            .to_string();
        let rendered = match care {
            // Doctors are greeted by their full name ("Dear Dr. Jane Mwangi"),
            // like the application and approval emails; the template drops
            // any stored "Dr." title.
            CareRole::Doctor => crate::services::email_templates::render_doctor_login_otp(
                &display_name,
                &code,
                MFA_CHALLENGE_TTL_SECONDS / 60,
                &state.email_assets,
            ),
            CareRole::Peer => crate::services::email_templates::render_peer_login_otp(
                &first_name,
                &code,
                MFA_CHALLENGE_TTL_SECONDS / 60,
                &state.email_assets,
            ),
        };
        if let Err(error) = crate::email_delivery::send_rendered_otp_email_tracked(
            state,
            email,
            &rendered,
            care.email_kind(),
            &token,
            expires_at,
        )
        .await
        {
            session_repo::delete_pending_challenge(&state.auth_db, &token).await?;
            return Err(error);
        }

        let debug_code = (state.config.environment == "development"
            && state.config.dev_auth_otp_enabled)
            .then_some(code);
        Ok((token, debug_code))
    }

    /// Doctor step 2: verify the real second-factor code for the pending challenge session.
    ///
    /// Brute-force protection (previously entirely absent on this endpoint —
    /// only `doctor_login`'s password step was jailed/rate-limited, leaving
    /// the actual second factor guessable without limit): a per-challenge
    /// `attempt_count`/`max_attempts` pair, checked and incremented
    /// atomically via `SELECT ... FOR UPDATE` so concurrent guesses against
    /// the same challenge can't race past the limit, plus the *same*
    /// account-level jail `doctor_login` already uses (keyed on license
    /// number, carrier-NAT-safe) — a run of wrong MFA codes locks the whole
    /// account, not just this one challenge, exactly like a run of wrong
    /// passwords does.
    pub async fn doctor_verify_otp(
        state: &AppState,
        ip: &str,
        session_token: &str,
        otp_code: &str,
    ) -> Result<LoginResponseDto, AppError> {
        Self::doctor_verify_otp_with_device(state, ip, session_token, otp_code, None).await
    }

    pub async fn doctor_verify_otp_with_device(
        state: &AppState,
        ip: &str,
        session_token: &str,
        otp_code: &str,
        device_key: Option<String>,
    ) -> Result<LoginResponseDto, AppError> {
        Self::care_verify_otp_with_device(
            state,
            ip,
            session_token,
            otp_code,
            device_key,
            CareRole::Doctor,
        )
        .await
    }

    pub async fn peer_verify_otp_with_device(
        state: &AppState,
        ip: &str,
        session_token: &str,
        otp_code: &str,
        device_key: Option<String>,
    ) -> Result<LoginResponseDto, AppError> {
        Self::care_verify_otp_with_device(
            state,
            ip,
            session_token,
            otp_code,
            device_key,
            CareRole::Peer,
        )
        .await
    }

    async fn care_verify_otp_with_device(
        state: &AppState,
        ip: &str,
        session_token: &str,
        otp_code: &str,
        device_key: Option<String>,
        care: CareRole,
    ) -> Result<LoginResponseDto, AppError> {
        ip_jail::check_network(&state.redis, ip).await?;

        let mut tx = state.auth_db.begin().await?;

        let Some(challenge) =
            session_repo::find_pending_challenge_for_update(&mut tx, session_token).await?
        else {
            drop(tx);
            return Self::repeat_sign_in(state, session_token, otp_code, device_key).await;
        };

        // Fetched once and reused below for the final login response too —
        // must be the *same* key `doctor_login`'s password step jails
        // (email-based), or a repeated-MFA-failure jail would never block a
        // fresh login attempt on the same account (confirmed by
        // test_doctor_mfa_brute_force_is_blocked).
        let user = user_repo::find_by_id(&mut *tx, challenge.user_id)
            .await?
            .ok_or_else(|| {
                AppError::internal("User record for a pending MFA challenge is missing.".into())
            })?;
        if !user.is_active || user.role != care.user_role() {
            session_repo::delete_pending_challenge(&mut *tx, session_token).await?;
            tx.commit().await?;
            return Err(AppError::Unauthorized(
                "This login session is no longer available.".into(),
            ));
        }
        let account_key = format!(
            "{}:{}",
            care.scope(),
            user.email
                .as_deref()
                .unwrap_or(&challenge.user_id.to_string())
        );

        ip_jail::check_account(&state.redis, &account_key).await?;

        if Utc::now() > challenge.expires_at {
            session_repo::delete_pending_challenge(&mut *tx, session_token).await?;
            tx.commit().await?;
            return Err(AppError::refused(
                Refusal::InvalidVerificationCode,
                "Verification session expired. Please log in again.",
            ));
        }

        if challenge.attempt_count >= challenge.max_attempts {
            session_repo::delete_pending_challenge(&mut *tx, session_token).await?;
            tx.commit().await?;
            return Err(AppError::refused(
                Refusal::InvalidVerificationCode,
                "Too many incorrect attempts for this verification session. Please log in again.",
            ));
        }

        if !crypto::verify_code(otp_code, &challenge.code_hash) {
            session_repo::increment_challenge_attempts(&mut tx, session_token).await?;
            tx.commit().await?;
            ip_jail::record_failure(&state.redis, ip, &account_key).await?;
            return Err(AppError::refused(
                Refusal::InvalidVerificationCode,
                "Incorrect verification code.",
            ));
        }

        session_repo::delete_pending_challenge(&mut *tx, session_token).await?;
        user_repo::confirm_email(&mut *tx, user.id).await?;
        tx.commit().await?;
        ip_jail::record_success(&state.redis, &account_key).await?;

        Self::finish_sign_in(state, &user, session_token, otp_code, device_key).await
    }

    /// Admin password verification issues an emailed OTP challenge, exactly
    /// like `doctor_login_step1`. Admin previously also required an
    /// enrolled authenticator TOTP as a mandatory second factor on top of
    /// this OTP; that was removed (no self-service enrollment endpoint ever
    /// existed, so it could only ever be provisioned out-of-band, and it
    /// duplicated protection the OTP challenge/attempt-count/ip_jail stack
    /// already provides) so Admin, Doctor, and Patient now share one MFA
    /// shape.
    pub async fn admin_login_step1(
        state: &AppState,
        email: &str,
        password: &str,
    ) -> Result<(String, Option<String>), AppError> {
        let invalid_credentials =
            || AppError::refused(Refusal::InvalidCredentials, "Invalid credentials.");
        validation::validate_email(email)?;
        if password.is_empty() || password.len() > 1024 {
            return Err(invalid_credentials());
        }
        abuse::target_attempt(state, "admin", email).await?;

        // Defense-in-depth: explicitly require the ADMIN role here rather
        // than relying solely on downstream JWT/ABAC authorization to reject
        // a non-admin session later. Folded into the same fast-exit dummy-hash
        // path as a missing/wrong-role account so this check creates no
        // additional timing or error-shape oracle versus a bad password.
        let user = match user_repo::find_by_email(&state.auth_db, email).await? {
            Some(u) if u.role == UserRole::Admin && u.is_active => u,
            _ => {
                crypto::verify_password_dummy_async().await?;
                return Err(invalid_credentials());
            }
        };
        let Some(hash) = user.password_hash.as_deref() else {
            crypto::verify_password_dummy_async().await?;
            return Err(invalid_credentials());
        };

        if !crypto::verify_password_async(password.to_owned(), hash.to_owned()).await? {
            return Err(invalid_credentials());
        }
        renew_password_hash(state, user.id, password, hash).await;
        let Some(recipient) = user.email.clone() else {
            return Err(AppError::internal(
                "Admin account has no email on file to send a verification code to.".into(),
            ));
        };

        if state.config.environment != "development" && !state.config.email_configured() {
            return Err(AppError::Conflict(
                "Email OTP delivery is not configured.".into(),
            ));
        }

        abuse::otp_delivery(state, &recipient).await?;
        let code = crypto::generate_numeric_code(6);
        let token = Uuid::new_v4().to_string();
        let expires_at = Utc::now() + Duration::seconds(MFA_CHALLENGE_TTL_SECONDS);
        session_repo::insert_pending_challenge(
            &state.auth_db,
            &token,
            user.id,
            &crypto::hash_code(&code),
            expires_at,
        )
        .await?;
        // Admin has no profile table to source a display name from (no
        // self-service enrollment, per this function's own doc comment
        // above); `render_admin_login_otp`'s `fallback_name` renders an
        // empty name as "there", matching the same fallback already used
        // for password-reset/password-changed emails.
        let rendered = crate::services::email_templates::render_admin_login_otp(
            "",
            &code,
            MFA_CHALLENGE_TTL_SECONDS / 60,
            &state.email_assets,
        );
        if let Err(error) = crate::email_delivery::send_rendered_otp_email_tracked(
            state,
            &recipient,
            &rendered,
            crate::email_delivery::OtpEmailKind::Admin,
            &token,
            expires_at,
        )
        .await
        {
            session_repo::delete_pending_challenge(&state.auth_db, &token).await?;
            return Err(error);
        }

        let debug_code = (state.config.environment == "development"
            && state.config.dev_auth_otp_enabled)
            .then_some(code);
        Ok((token, debug_code))
    }

    /// Admin login step 2: verify the emailed code for the pending challenge
    /// session. Identical in shape to `doctor_verify_otp_with_device`
    /// (per-challenge `attempt_count`/`max_attempts` under a row lock, plus
    /// the same account-level jail `admin_login_step1`'s caller uses) —
    /// Admin no longer has a second, TOTP-based factor on top of this.
    pub async fn admin_verify_otp(
        state: &AppState,
        ip: &str,
        session_token: &str,
        otp_code: &str,
    ) -> Result<LoginResponseDto, AppError> {
        ip_jail::check_network(&state.redis, ip).await?;

        let mut tx = state.auth_db.begin().await?;

        let challenge = session_repo::find_pending_challenge_for_update(&mut tx, session_token)
            .await?
            .ok_or_else(|| {
                AppError::refused(
                    Refusal::InvalidVerificationCode,
                    "Invalid or expired verification session.",
                )
            })?;

        let user = user_repo::find_by_id(&mut *tx, challenge.user_id)
            .await?
            .ok_or_else(|| {
                AppError::internal("User record for a pending MFA challenge is missing.".into())
            })?;
        if !user.is_active || user.role != UserRole::Admin {
            session_repo::delete_pending_challenge(&mut *tx, session_token).await?;
            tx.commit().await?;
            return Err(AppError::Unauthorized(
                "This login session is no longer available.".into(),
            ));
        }
        let account_key = format!(
            "admin:{}",
            user.email
                .as_deref()
                .unwrap_or(&challenge.user_id.to_string())
        );

        ip_jail::check_account(&state.redis, &account_key).await?;

        if Utc::now() > challenge.expires_at {
            session_repo::delete_pending_challenge(&mut *tx, session_token).await?;
            tx.commit().await?;
            return Err(AppError::refused(
                Refusal::InvalidVerificationCode,
                "Verification session expired. Please log in again.",
            ));
        }

        if challenge.attempt_count >= challenge.max_attempts {
            session_repo::delete_pending_challenge(&mut *tx, session_token).await?;
            tx.commit().await?;
            return Err(AppError::refused(
                Refusal::InvalidVerificationCode,
                "Too many incorrect attempts for this verification session. Please log in again.",
            ));
        }

        if !crypto::verify_code(otp_code, &challenge.code_hash) {
            session_repo::increment_challenge_attempts(&mut tx, session_token).await?;
            tx.commit().await?;
            ip_jail::record_failure(&state.redis, ip, &account_key).await?;
            return Err(AppError::refused(
                Refusal::InvalidVerificationCode,
                "Incorrect verification code.",
            ));
        }

        session_repo::delete_pending_challenge(&mut *tx, session_token).await?;
        tx.commit().await?;
        ip_jail::record_success(&state.redis, &account_key).await?;

        let response = Self::issue_login_response(state, &user).await?;
        // Activity Log: every Admin sign-in (product owner, 2026-11-14). The
        // session already exists, so a failed audit write is logged, not
        // turned into a failed sign-in.
        if let Err(error) = crate::services::AuditService::log_in_tx(
            &state.auth_db,
            crate::services::AuditLogEntry::new(
                Some(user.id),
                UserRole::Admin,
                "ADMIN_SIGNED_IN",
                "ADMIN_SIGN_IN",
                Some(user.id.into_inner()),
                "SUCCESS",
            ),
        )
        .await
        {
            // Actionable: an Admin sign-in without its audit row is a gap in
            // the accountability trail, so it is recorded at ERROR.
            tracing::warn!(
                incident = crate::system_error::log_class::FAILURE,
                error = ?error,
                "Admin sign-in audit write failed"
            );
        }
        Ok(response)
    }

    /// Consumes one refresh identity and inserts its successor atomically.
    /// All generations share a family lock with reuse detection and logout.
    pub async fn refresh_session(
        state: &AppState,
        presented_refresh_token: &str,
    ) -> Result<(String, String), AppError> {
        Self::refresh_session_with_proof(state, presented_refresh_token, None).await
    }

    pub async fn refresh_session_with_proof(
        state: &AppState,
        presented_refresh_token: &str,
        request: Option<(
            &axum::http::HeaderMap,
            &axum::http::Method,
            &axum::http::Uri,
        )>,
    ) -> Result<(String, String), AppError> {
        if presented_refresh_token.len() > 256 {
            return Err(AppError::Unauthorized("Refresh token is invalid.".into()));
        }
        let presented_hash = crypto::hash_code(presented_refresh_token);
        let identity = session_repo::find_by_token_hash(&state.auth_db, &presented_hash)
            .await?
            .ok_or_else(|| {
                AppError::refused(
                    Refusal::SessionUnknown,
                    "Refresh token is invalid, expired, or has been revoked.",
                )
            })?;
        // A stolen credential cannot rotate OR revoke a bound family through
        // reuse detection without first proving possession of its device key.
        let device_key = device_proof::family_thumbprint(state, identity.token_family_id).await?;
        if let Some(key) = &device_key {
            let (headers, method, uri) = request
                .ok_or_else(|| AppError::Unauthorized("Session proof is required.".into()))?;
            device_proof::verify(
                state,
                headers,
                method,
                uri,
                presented_refresh_token,
                Some(key),
            )
            .await?;
        }
        let mut tx = state.auth_db.begin().await?;
        session_repo::lock_family(&mut tx, identity.token_family_id).await?;
        // Re-read after locking: a rotation/reuse/logout may have committed
        // while we waited. Consumed hashes are never overwritten.
        let session = session_repo::find_by_token_hash(&mut *tx, &presented_hash)
            .await?
            .ok_or_else(|| AppError::Unauthorized("Refresh token is invalid.".into()))?;
        if session.revoked_at.is_some() {
            return Err(AppError::refused(
                Refusal::SessionEnded,
                "Refresh token has been revoked.",
            ));
        }
        let now = Utc::now();
        // On a weak network the renewal can succeed and its reply get lost;
        // the app then asks again with the token it still has (2026-12-28:
        // that signed people out and told Admins of a theft). When this phone
        // has just proven its key and nothing issued since was ever used, the
        // undelivered token is retired and a new one issued. Anything else,
        // and every session without a device key, stays reuse.
        let recovered = session.rotated_at.is_some()
            && device_key.is_some()
            && session_repo::retire_undelivered_successor(&mut tx, &session, now).await?;
        if session.rotated_at.is_some() && !recovered {
            session_repo::revoke_family(&mut *tx, session.token_family_id).await?;
            tx.commit().await?;
            // A rotated refresh token presented again means it was copied:
            // the family is revoked above, and every Admin is alerted (ERROR
            // under SECURITY). This row is the request's incident; the 401
            // below adds no second, generic one.
            tracing::warn!(
                incident = crate::system_error::log_class::SECURITY_ALERT,
                event = "SESSION_REFRESH_REUSE_DETECTED",
                family_id = %session.token_family_id,
                "Refresh family revoked"
            );
            return Err(AppError::Unauthorized(
                "Refresh token reuse detected; all sessions in this family have been revoked."
                    .into(),
            ));
        }
        if now >= session.expires_at {
            return Err(AppError::refused(
                Refusal::RefreshTokenExpired,
                "Refresh token has expired.",
            ));
        }
        let user = user_repo::find_by_id(&mut *tx, session.user_id)
            .await?
            .ok_or_else(|| AppError::Unauthorized("This account is no longer available.".into()))?;
        if !user.is_active || user.deleted_at.is_some() {
            session_repo::revoke_family(&mut *tx, session.token_family_id).await?;
            tx.commit().await?;
            return Err(AppError::Unauthorized(
                "This account is no longer available.".into(),
            ));
        }
        let new_refresh_raw = generate_opaque_token();
        let access_token = crypto::create_access_token(
            user.id.into_inner(),
            user.role.as_str(),
            session.token_family_id,
            &state.config.jwt_ed25519_private_key_b64,
        )?;
        if !recovered && !session_repo::consume_refresh_token(&mut tx, session.id, now).await? {
            return Err(AppError::Unauthorized(
                "Refresh token is no longer usable.".into(),
            ));
        }
        let successor = AuthSession {
            id: Uuid::new_v4(),
            refresh_token_hash: crypto::hash_code(&new_refresh_raw),
            created_at: now,
            last_used_at: now,
            rotated_at: None,
            revoked_at: None,
            // Preserve the family expiry: consumed identities outlive every
            // usable descendant and remain available for reuse detection.
            ..session
        };
        session_repo::insert_session(&mut *tx, &successor).await?;
        tx.commit().await?;
        tracing::info!(event = "SESSION_REFRESHED", session_id = %successor.id, after_lost_reply = recovered, "Session refreshed");
        Ok((access_token, new_refresh_raw))
    }

    /// A consumed ancestor still identifies its family. Serialize logout with
    /// every generation's rotation so no live successor can escape revocation.
    /// Protected requests check the authoritative family on every request, so
    /// logout also invalidates every access JWT from this family immediately.
    pub async fn logout(state: &AppState, presented_refresh_token: &str) -> Result<(), AppError> {
        Self::logout_with_proof(state, presented_refresh_token, None).await
    }

    pub async fn logout_with_proof(
        state: &AppState,
        presented_refresh_token: &str,
        request: Option<(
            &axum::http::HeaderMap,
            &axum::http::Method,
            &axum::http::Uri,
        )>,
    ) -> Result<(), AppError> {
        if presented_refresh_token.len() > 256 {
            return Ok(());
        }
        let presented_hash = crypto::hash_code(presented_refresh_token);
        let Some(identity) =
            session_repo::find_by_token_hash(&state.auth_db, &presented_hash).await?
        else {
            return Ok(());
        };
        if let Some(key) = device_proof::family_thumbprint(state, identity.token_family_id).await? {
            let (headers, method, uri) = request
                .ok_or_else(|| AppError::Unauthorized("Session proof is required.".into()))?;
            device_proof::verify(
                state,
                headers,
                method,
                uri,
                presented_refresh_token,
                Some(&key),
            )
            .await?;
        }
        let mut tx = state.auth_db.begin().await?;
        session_repo::lock_family(&mut tx, identity.token_family_id).await?;
        let user_id = session_repo::find_by_token_hash(&mut *tx, &presented_hash)
            .await?
            .filter(|session| session.revoked_at.is_none())
            .map(|session| session.user_id);
        session_repo::revoke_family(&mut *tx, identity.token_family_id).await?;
        if let Some(user_id) = user_id {
            // Refresh-token possession resolved the canonical subject. Keep
            // logout and device disabling atomic under this narrow auth role;
            // ordinary API connections need no cross-account token exception.
            sqlx::query("SELECT set_config('app.current_user_id',$1,true),set_config('app.current_role',COALESCE((SELECT role::text FROM users WHERE id=$2),''),true),set_config('app.current_patient_id','',true),set_config('app.current_doctor_id','',true),set_config('app.current_session_id',$3,true),set_config('app.current_request_id',$4,true)")
                .bind(user_id.to_string()).bind(user_id).bind(identity.id.to_string()).bind(crate::api::middleware::request_context::request_id()).execute(&mut *tx).await?;
            notification_repo::device_tokens::disable_sign_in(
                &mut *tx,
                user_id,
                identity.token_family_id,
            )
            .await?;
            let role: String = sqlx::query_scalar("SELECT role::text FROM users WHERE id=$1")
                .bind(user_id)
                .fetch_one(&mut *tx)
                .await?;
            let role = UserRole::parse(&role)
                .ok_or_else(|| AppError::internal("Invalid account role".into()))?;
            crate::services::audit_service::AuditService::log_in_tx(
                &mut *tx,
                crate::services::audit_service::AuditLogEntry::new(
                    Some(user_id),
                    role,
                    "SESSION_REVOKED",
                    "AUTH_SESSION",
                    Some(identity.id),
                    "SUCCESS",
                ),
            )
            .await?;
        }
        tx.commit().await?;
        Ok(())
    }

    async fn issue_login_response(
        state: &AppState,
        user: &User,
    ) -> Result<LoginResponseDto, AppError> {
        Ok(Self::open_session(state, user, None).await?.0)
    }

    /// Opens the session a right code was sent for, and notes it for
    /// [`Self::repeat_sign_in`].
    async fn finish_sign_in(
        state: &AppState,
        user: &User,
        challenge: &str,
        otp_code: &str,
        device_key: Option<String>,
    ) -> Result<LoginResponseDto, AppError> {
        let answered = device_key
            .as_deref()
            .map(|key| answered_key(challenge, otp_code, key));
        let (response, family) = Self::open_session(state, user, device_key).await?;
        if let Some(answered) = answered {
            let session = format!("{} {family}", user.id);
            if let Err(error) = state
                .redis
                .keep(&answered, &session, REPEAT_SIGN_IN_SECS, ANY_MEMORY)
                .await
            {
                tracing::warn!(%error, "A sign-in could not be noted for a repeat");
            }
        }
        Ok(response)
    }

    /// The right code once more, because the answer to it got lost on the way:
    /// the phone was told "wrong code" although it was right (edge cases
    /// 2027-01-01, EC-22). A code stays good for one session only: this needs
    /// the same challenge, code and device key as the first time, and the
    /// session opened then, which nobody received, ends here. Without a device
    /// key (the websites) a used code is simply refused.
    async fn repeat_sign_in(
        state: &AppState,
        challenge: &str,
        otp_code: &str,
        device_key: Option<String>,
    ) -> Result<LoginResponseDto, AppError> {
        let used = || {
            AppError::refused(
                Refusal::InvalidVerificationCode,
                "Invalid or expired verification session.",
            )
        };
        let key = device_key.ok_or_else(used)?;
        let noted = state
            .redis
            .take(&answered_key(challenge, otp_code, &key))
            .await?
            .ok_or_else(used)?;
        let (user, family) = noted
            .split_once(' ')
            .and_then(|(user, family)| {
                Some((user.parse::<Uuid>().ok()?, family.parse::<Uuid>().ok()?))
            })
            .ok_or_else(used)?;

        let mut tx = state.auth_db.begin().await?;
        session_repo::lock_family(&mut tx, family).await?;
        // Ended meanwhile, by a new password for instance: so is this code.
        if !session_repo::revoke_family(&mut *tx, family).await? {
            return Err(used());
        }
        let user = user_repo::find_by_id(&mut *tx, UserId::from(user))
            .await?
            .ok_or_else(used)?;
        tx.commit().await?;
        Self::finish_sign_in(state, &user, challenge, otp_code, Some(key)).await
    }

    /// The new session's tokens, and its family.
    async fn open_session(
        state: &AppState,
        user: &User,
        device_key: Option<String>,
    ) -> Result<(LoginResponseDto, Uuid), AppError> {
        if !state.config.is_development_or_test()
            && crate::seed::is_fixture_user(user.id.into_inner())
        {
            return Err(AppError::Unauthorized(
                "Development fixtures are unavailable.".into(),
            ));
        }
        if !user.is_active || user.deleted_at.is_some() {
            return Err(AppError::Unauthorized(
                "This account is no longer available.".into(),
            ));
        }
        let refresh_raw = generate_opaque_token();
        let refresh_hash = crypto::hash_code(&refresh_raw);
        let now = Utc::now();

        let session = AuthSession {
            id: Uuid::new_v4(),
            user_id: user.id,
            token_family_id: Uuid::new_v4(),
            refresh_token_hash: refresh_hash,
            device_fingerprint: None,
            ip_hash: None,
            user_agent: None,
            created_at: now,
            last_used_at: now,
            rotated_at: None,
            revoked_at: None,
            expires_at: now + session_lifetime(user.role),
        };
        let access_token = crypto::create_access_token(
            user.id.into_inner(),
            user.role.as_str(),
            session.token_family_id,
            &state.config.jwt_ed25519_private_key_b64,
        )?;
        let mut tx = state.auth_db.begin().await?;
        session_repo::insert_session(&mut *tx, &session).await?;
        if let Some(key) = &device_key {
            sqlx::query("INSERT INTO auth_session_device_keys(token_family_id,key_thumbprint) VALUES($1,$2)")
                .bind(session.token_family_id).bind(key).execute(&mut *tx).await?;
        }
        tx.commit().await?;
        tracing::info!(event = "SESSION_CREATED", session_id = %session.id, user_id = %user.id, device_bound = device_key.is_some(), "Session created");

        let response = LoginResponseDto {
            device_bound: device_key.is_some(),
            access_token,
            refresh_token: refresh_raw,
            user: LoginUserDto {
                id: user.id,
                role: user.role,
                phone_number: user.phone_number.clone(),
            },
        };
        Ok((response, session.token_family_id))
    }
}

/// How long the same phone may send the same right code again.
const REPEAT_SIGN_IN_SECS: u64 = 120;

/// The challenge is a random secret, so this cannot be guessed from a code.
fn answered_key(challenge: &str, otp_code: &str, device_key: &str) -> String {
    let all = format!("{challenge}:{otp_code}:{device_key}");
    format!("sign-in-answered:{}", crypto::hash_code(&all))
}

/// How long a new session may last. Renewing it keeps the end that was set at
/// sign-in, so nothing can stretch it. Admins only ever sign in on the website.
fn session_lifetime(role: UserRole) -> Duration {
    let doctor_web = crate::api::middleware::request_context::current()
        .is_some_and(|request| request.client_type.as_deref() == Some("DOCTOR_WEB"));
    if role == UserRole::Admin || doctor_web {
        Duration::hours(WEB_SESSION_TTL_HOURS)
    } else {
        Duration::days(REFRESH_TOKEN_TTL_DAYS)
    }
}

fn generate_opaque_token() -> String {
    let mut bytes = [0u8; 48];
    rand::thread_rng().fill_bytes(&mut bytes);
    hex::encode(bytes)
}
