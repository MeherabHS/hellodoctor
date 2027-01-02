// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Peer Navigator endpoints, Phase 1 (docs/peer-navigator/PEER_NAVIGATOR_PLAN.md):
//! sign-up and sign-in (Care app), the peer's own profile and support slots,
//! the approved-peer list patients choose from, and Admin approval.

use crate::abac::{self, Action};
use crate::api::json::Json;
use crate::api::middleware::idempotency::Idempotency;
use crate::api::v1::admin_handlers::{self, DirectoryOnly, DirectoryOrder};
use crate::auth_context::AuthContext;
use crate::domain::ids::UserId;
use crate::domain::models::{User, UserRole};
use crate::domain::validation;
use crate::error::AppError;
use crate::repository::{
    directory_search::Part, idempotency_repo, peer_repo, user_repo, AppState, DbRole,
};
use crate::services::audit_service::{AuditLogEntry, AuditService};
use crate::services::auth_service::AuthService;
use crate::services::email_templates::AlreadyTaken;
use crate::services::name_change::{self, Person};
use crate::services::qna::{self, QnaChannel};
use crate::services::shared_lists;
use crate::services::unconfirmed_sign_up;
use crate::{crypto, ip_jail, rate_limit};
use axum::{
    extract::{ConnectInfo, OriginalUri, Path, Query, State},
    http::{HeaderMap, Method, StatusCode},
    response::IntoResponse,
};
use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::collections::BTreeSet;
use std::net::SocketAddr;
use uuid::Uuid;

/// Peer support slots are 10 minutes, like the doctor schedule.
pub const PEER_SLOT_MINUTES: i64 = 10;

fn ok<T: serde::Serialize>(data: T) -> Json<serde_json::Value> {
    Json(json!({ "success": true, "data": data }))
}

fn text_field(value: &str, min: usize, max: usize, label: &str) -> Result<String, AppError> {
    let clean = value.trim();
    let count = clean.chars().count();
    // Control characters and bidirectional overrides ("Trojan source"
    // spoofing) are refused, as in `validation::validate_text_field`.
    let unsafe_char =
        |c: char| c.is_control() || matches!(c, '\u{202A}'..='\u{202E}' | '\u{2066}'..='\u{2069}');
    if count < min || count > max || clean.chars().any(unsafe_char) {
        return Err(AppError::Validation(format!(
            "{label} must contain {min}-{max} characters."
        )));
    }
    Ok(clean.to_owned())
}

/// `text_field` for a box with several lines: Enter is part of the text. The
/// one-line check refused it with a wrong reason ("must contain 3-300
/// characters"; edge cases 2027-01-01, EC-15).
fn lines_field(value: &str, min: usize, max: usize, label: &str) -> Result<String, AppError> {
    let clean = validation::validate_text_field(value, label, max)?;
    let clean = clean.trim();
    if clean.chars().count() < min {
        return Err(AppError::Validation(format!(
            "{label} must contain {min}-{max} characters."
        )));
    }
    Ok(clean.to_owned())
}

fn optional_text(value: Option<&str>, max: usize, label: &str) -> Result<Option<String>, AppError> {
    match value.map(str::trim).filter(|v| !v.is_empty()) {
        None => Ok(None),
        Some(v) => lines_field(v, 1, max, label).map(Some),
    }
}

// ---------------------------------------------------------------------------
// Sign-up and sign-in (Care app)
// ---------------------------------------------------------------------------

#[derive(Deserialize)]
pub struct PeerRegistrationRequest {
    pub full_name: String,
    pub email: String,
    pub phone_number: String,
    pub password: String,
    pub county: String,
    pub organization: Option<String>,
    /// Asked by the Care app since 2026-12-26; earlier versions send none.
    pub date_of_birth: Option<chrono::NaiveDate>,
    /// The three current Peer documents (`PEER_TERMS`, `PEER_PRIVACY_NOTICE`,
    /// `PEER_CONDUCT_SAFEGUARDING`), each with its current version.
    #[serde(default)]
    pub accepted_documents: Vec<crate::api::v1::auth_handlers::AcceptedDocument>,
}

/// Every Peer must accept all three current Peer documents at sign-up.
pub const PEER_DOCUMENT_TYPES: [&str; 3] = [
    "PEER_TERMS",
    "PEER_PRIVACY_NOTICE",
    "PEER_CONDUCT_SAFEGUARDING",
];

impl std::fmt::Debug for PeerRegistrationRequest {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PeerRegistrationRequest")
            .field("email", &self.email)
            .field("password", &"[REDACTED]")
            .finish()
    }
}

/// `POST /auth/peer/register` — creates a PEER account whose profile waits
/// for Admin approval. Patients cannot see or book the peer until then.
pub async fn register(
    State(state): State<AppState>,
    ConnectInfo(addr): ConnectInfo<SocketAddr>,
    Json(payload): Json<PeerRegistrationRequest>,
) -> Result<impl IntoResponse, AppError> {
    let ip = addr.ip().to_string();
    rate_limit::check_and_increment(
        &state.redis,
        &format!("ratelimit:peer-registration:{ip}"),
        5,
        900,
    )
    .await?;
    let full_name = text_field(&payload.full_name, 2, 120, "Full name")?;
    validation::validate_person_name(&full_name)?;
    let county = validation::programme_county(&payload.county)?.to_owned();
    // Required at sign-up (product-owner decision, 2026-12-05).
    let organization = text_field(
        payload.organization.as_deref().unwrap_or(""),
        2,
        150,
        "Facility / Organization",
    )?;
    let date_of_birth =
        validation::validate_staff_date_of_birth(payload.date_of_birth, Utc::now())?;
    let phone = validation::normalize_new_account_phone(&payload.phone_number, true)?;
    validation::validate_email(&payload.email)?;
    validation::validate_password_strength(&payload.password)?;
    let email = validation::normalize_email(&payload.email);

    let mut email_taken = user_repo::find_by_email(&state.auth_db, &email)
        .await?
        .is_some();
    let mut phone_taken = user_repo::find_by_phone(&state.auth_db, &phone)
        .await?
        .is_some();
    // The current version of each Peer document must be accepted; the hash is
    // taken from the server's own registry, never from the request.
    let current_documents: Vec<_> = crate::repository::legal_repo::list_current(&state.auth_db)
        .await?
        .into_iter()
        .filter(|d| PEER_DOCUMENT_TYPES.contains(&d.document_type.as_str()))
        .collect();
    if current_documents.len() != PEER_DOCUMENT_TYPES.len() {
        return Err(AppError::internal(
            "Peer Navigator documents are not configured.".into(),
        ));
    }
    let all_accepted = current_documents.iter().all(|doc| {
        payload
            .accepted_documents
            .iter()
            .any(|a| a.document_type == doc.document_type.as_str() && a.version == doc.version)
    });
    if !all_accepted {
        return Err(AppError::Validation(
            "Read and accept the current Peer Navigator Terms, Privacy Notice and Confidentiality, Conduct & Safeguarding Agreement.".into(),
        ));
    }
    if user_repo::count_active(&state.auth_db).await? as u32 >= state.config.max_active_users {
        return Err(AppError::CapacityLimitReached(
            "AfyaMkononi is at its current controlled pilot capacity.".into(),
        ));
    }

    if (email_taken || phone_taken)
        && unconfirmed_sign_up::give_way(&state, &email, Some(&phone)).await?
    {
        email_taken = false;
        phone_taken = false;
    }

    let user_id = UserId::new();
    let peer_id = Uuid::new_v4();
    let now = Utc::now();
    let password_hash = crypto::hash_password_async(payload.password.clone()).await?;
    let registered = (
        StatusCode::CREATED,
        ok(json!({ "peer_id": peer_id, "approval_status": "PENDING" })),
    );
    // The same answer, after the same slow step, as for a new account: an
    // outsider must not learn who has one. Only the email says it.
    if email_taken || phone_taken {
        let taken = if email_taken {
            AlreadyTaken::Email
        } else {
            AlreadyTaken::Phone
        };
        crate::email_delivery::tell_sign_up_not_finished(
            &state,
            email,
            taken,
            crate::email_delivery::TransactionalEmailKind::PeerApplicationReceived,
        );
        return Ok(registered);
    }
    let user = User {
        id: user_id,
        phone_number: phone,
        email: Some(email),
        password_hash: Some(password_hash),
        role: UserRole::Peer,
        preferred_language: "en".into(),
        is_active: true,
        is_verified: false,
        created_at: now,
        updated_at: now,
        deleted_at: None,
    };
    let mut tx = state
        .begin_authed_as(
            &AuthContext {
                user_id,
                role: UserRole::Peer,
                permissions: vec![],
                session_id: None,
                request_id: None,
            },
            DbRole::AuthWorker,
        )
        .await?;
    user_repo::insert_user(&mut *tx, &user).await?;
    if let Some(date) = date_of_birth {
        user_repo::set_date_of_birth(&mut *tx, user_id, date).await?;
    }
    peer_repo::insert(
        &mut *tx,
        peer_id,
        user_id,
        &full_name,
        &county,
        Some(organization.as_str()),
        now,
    )
    .await?;
    for doc in &current_documents {
        crate::repository::legal_repo::insert(
            &mut *tx,
            &crate::domain::models::LegalAcceptance {
                id: Uuid::new_v4(),
                user_id,
                document_type: doc.document_type,
                document_version: doc.version.clone(),
                document_hash: doc.document_hash.clone(),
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
    // Tells Admins a new application is waiting (Admin notifications).
    // County only: no name, contact details or documents in the audit row.
    AuditService::log_in_tx(
        &mut *tx,
        AuditLogEntry::new(
            Some(user_id),
            UserRole::Peer,
            "PEER_NAVIGATOR_CREATED",
            "PEER_NAVIGATOR",
            Some(peer_id),
            "SUCCESS",
        )
        .with_after(json!({ "county": county, "approval_status": "PENDING" })),
    )
    .await?;
    // "Application received" email, queued on this transaction like the
    // doctor one and rendered by the dispatch worker after commit.
    let outbox_id = Uuid::new_v4();
    crate::repository::email_outbox_repo::enqueue_transactional(
        &mut *tx,
        outbox_id,
        "PEER_APPLICATION_RECEIVED",
        user.email.as_deref().unwrap_or_default(),
        &format!("peer-application-received:{peer_id}"),
        "PEER_NAVIGATOR",
        peer_id,
        crate::repository::email_outbox_repo::transactional_email_expiry(),
    )
    .await?;
    tx.commit().await?;
    {
        let state = state.clone();
        tokio::spawn(async move {
            crate::services::email_dispatch_worker::dispatch_now(&state, outbox_id).await;
        });
    }
    Ok(registered)
}

#[derive(Deserialize)]
pub struct PeerLoginRequest {
    pub email: String,
    pub password: String,
}

/// `POST /auth/peer/login` — password step; an emailed code follows.
pub async fn login(
    State(state): State<AppState>,
    ConnectInfo(addr): ConnectInfo<SocketAddr>,
    Json(payload): Json<PeerLoginRequest>,
) -> Result<impl IntoResponse, AppError> {
    let ip = addr.ip().to_string();
    let email = validation::normalize_email(&payload.email);
    let account_key = format!("peer:{email}");
    ip_jail::check_account(&state.redis, &account_key).await?;
    ip_jail::check_network(&state.redis, &ip).await?;
    rate_limit::check_login_attempt_limit(&state.redis, &ip).await?;
    match AuthService::peer_login_step1(&state, &email, &payload.password).await {
        Ok((session_token, debug_code)) => {
            ip_jail::record_success(&state.redis, &account_key).await?;
            Ok(ok(json!({
                "session_token": session_token,
                "requires_otp": true,
                "debug_otp_code": debug_code
            })))
        }
        Err(e) => {
            if crate::services::auth_service::abuse::credential_failure(&e) {
                ip_jail::record_failure(&state.redis, &ip, &account_key).await?;
            }
            Err(e)
        }
    }
}

#[derive(Deserialize)]
pub struct PeerVerifyOtpRequest {
    pub session_token: String,
    pub otp_code: String,
}

/// `POST /auth/peer/verify-otp` — emailed-code step; issues the session.
pub async fn verify_otp(
    State(state): State<AppState>,
    ConnectInfo(addr): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    method: Method,
    OriginalUri(uri): OriginalUri,
    Json(payload): Json<PeerVerifyOtpRequest>,
) -> Result<impl IntoResponse, AppError> {
    let device_key = crate::services::auth_service::device_proof::establishment_proof(
        &state,
        &headers,
        &method,
        &uri,
        &payload.session_token,
    )
    .await?;
    let ip = addr.ip().to_string();
    let response = AuthService::peer_verify_otp_with_device(
        &state,
        &ip,
        &payload.session_token,
        &payload.otp_code,
        device_key,
    )
    .await?;
    Ok(ok(response))
}

// ---------------------------------------------------------------------------
// The peer's own profile and slots
// ---------------------------------------------------------------------------

async fn own_profile(
    state: &AppState,
    ctx: &AuthContext,
) -> Result<peer_repo::PeerProfile, AppError> {
    let mut tx = state.begin_authed(ctx).await?;
    let profile = peer_repo::find_by_user_id(&mut *tx, ctx.user_id)
        .await?
        .ok_or_else(|| AppError::NotFound("Peer profile not found.".into()))?;
    tx.commit().await?;
    Ok(profile)
}

/// Refuses a Peer Navigator whose account is not approved (pending, rejected
/// or suspended): what patients asked and wrote is not theirs to read or to
/// answer. Their own profile stays open to them, it says why. Other roles pass.
pub(crate) async fn require_active_peer(
    state: &AppState,
    ctx: &AuthContext,
) -> Result<(), AppError> {
    if ctx.role != UserRole::Peer {
        return Ok(());
    }
    if own_profile(state, ctx).await?.approval_status != "APPROVED" {
        return Err(AppError::Forbidden(
            "Your Peer Navigator account is not active.".into(),
        ));
    }
    Ok(())
}

/// `GET /peer/profile` — includes the approval status, so the Care app can
/// show the "waiting for approval" gate.
pub async fn get_profile(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PeerSelf)?;
    let profile = own_profile(&state, &ctx).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    let pending_name = name_change::waiting(&mut tx, &ctx).await?;
    tx.commit().await?;
    Ok(ok(OwnProfile {
        profile,
        pending_name,
    }))
}

#[derive(Serialize)]
struct OwnProfile {
    #[serde(flatten)]
    profile: peer_repo::PeerProfile,
    /// The new name that waits for an Admin; `full_name` is what Patients see.
    pending_name: Option<String>,
}

#[derive(Deserialize)]
pub struct PeerProfileUpdate {
    pub full_name: Option<String>,
    pub county: Option<String>,
    pub organization: Option<String>,
    pub bio: Option<String>,
}

/// `PATCH /peer/profile` — own display details. Approval is Admin-only.
pub async fn update_profile(
    State(state): State<AppState>,
    ctx: AuthContext,
    Json(body): Json<PeerProfileUpdate>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PeerSelf)?;
    let full_name = body
        .full_name
        .as_deref()
        .map(|v| text_field(v, 2, 120, "Full name"))
        .transpose()?;
    // The facility is required, so it can be changed but not cleared.
    let organization = body
        .organization
        .as_deref()
        .map(|v| text_field(v, 2, 150, "Facility / Organization"))
        .transpose()?;
    // An empty string clears the optional bio.
    let bio = match body.bio.as_deref() {
        None => None,
        Some(v) if v.trim().is_empty() => Some(String::new()),
        Some(v) => Some(lines_field(v, 1, 500, "About you")?),
    };
    let profile = own_profile(&state, &ctx).await?;
    // The form sends the county with every change, and one from before
    // Nairobi replaced Siaya stays until it is changed.
    let county = match body.county.as_deref() {
        Some(county) if !county.trim().eq_ignore_ascii_case(&profile.county) => {
            Some(validation::programme_county(county)?)
        }
        _ => None,
    };
    let mut tx = state.begin_authed(&ctx).await?;
    // An approved Peer Navigator's new name waits for an Admin.
    let pending_name = match &full_name {
        Some(name) => name_change::save(&mut tx, &ctx, Person::Peer, name).await?,
        None => name_change::waiting(&mut tx, &ctx).await?,
    };
    peer_repo::update_own(
        &mut *tx,
        profile.id,
        county,
        organization.as_deref(),
        bio.as_deref(),
    )
    .await?;
    let updated = peer_repo::find_by_id(&mut *tx, profile.id)
        .await?
        .ok_or_else(|| AppError::NotFound("Peer profile not found.".into()))?;
    tx.commit().await?;
    Ok(ok(OwnProfile {
        profile: updated,
        pending_name,
    }))
}

#[derive(Deserialize)]
pub struct SlotRange {
    pub from: Option<DateTime<Utc>>,
    pub to: Option<DateTime<Utc>>,
}

/// `GET /peer/slots?from&to` — own slots (default: today onwards, 14 days).
pub async fn list_slots(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(range): Query<SlotRange>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PeerSelf)?;
    let from = range
        .from
        .unwrap_or_else(|| Utc::now() - Duration::hours(12));
    let to = range.to.unwrap_or(from + Duration::days(14));
    if to <= from || to - from > Duration::days(62) {
        return Err(AppError::Validation(
            "Choose a range of up to 62 days.".into(),
        ));
    }
    let profile = own_profile(&state, &ctx).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    let slots = peer_repo::list_own_slots(&mut *tx, profile.id, from, to).await?;
    tx.commit().await?;
    Ok(ok(slots))
}

#[derive(Deserialize)]
pub struct CreateSlot {
    pub start_time: DateTime<Utc>,
}

/// `POST /peer/slots` — one 10-minute support slot. Only an approved peer may
/// open slots; overlapping and past slots are refused.
pub async fn create_slot(
    State(state): State<AppState>,
    ctx: AuthContext,
    Json(body): Json<CreateSlot>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PeerSelf)?;
    let profile = own_profile(&state, &ctx).await?;
    if profile.approval_status != "APPROVED" {
        return Err(AppError::Forbidden(
            "Your Peer Navigator account must be approved before you can add slots.".into(),
        ));
    }
    if body.start_time <= Utc::now() {
        return Err(AppError::Validation("Choose a future start time.".into()));
    }
    if body.start_time > Utc::now() + Duration::days(62) {
        return Err(AppError::Validation(
            "Slots can be added up to 62 days ahead.".into(),
        ));
    }
    let end = body.start_time + Duration::minutes(PEER_SLOT_MINUTES);
    let mut tx = state.begin_authed(&ctx).await?;
    if peer_repo::slot_overlaps(&mut *tx, profile.id, body.start_time, end).await? {
        return Err(AppError::Conflict(
            "This time overlaps one of your existing slots.".into(),
        ));
    }
    let id = Uuid::new_v4();
    peer_repo::insert_slot(&mut *tx, id, profile.id, body.start_time, end).await?;
    tx.commit().await?;
    Ok((
        StatusCode::CREATED,
        ok(json!({
            "id": id, "peer_id": profile.id, "start_time": body.start_time,
            "end_time": end, "status": "AVAILABLE"
        })),
    ))
}

/// `DELETE /peer/slots/:slot_id` — removes an open slot. A slot a patient has
/// already requested cannot be removed here.
pub async fn cancel_slot(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(slot_id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PeerSelf)?;
    let profile = own_profile(&state, &ctx).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    if !peer_repo::cancel_open_slot(&mut *tx, profile.id, slot_id).await? {
        return Err(AppError::Conflict(
            "Only an open slot that nobody has requested can be removed.".into(),
        ));
    }
    tx.commit().await?;
    Ok(ok(json!({ "id": slot_id, "status": "CANCELLED" })))
}

// ---------------------------------------------------------------------------
// Patients choosing a peer
// ---------------------------------------------------------------------------

/// Which part of a list an app asks for.
fn app_part(limit: i64, offset: Option<i64>) -> Result<Part, AppError> {
    let offset = offset.unwrap_or(0);
    if !(1..=100).contains(&limit) || offset < 0 {
        return Err(admin_handlers::no_such_part());
    }
    Ok(Part {
        limit: limit as usize,
        offset: offset as usize,
        ..Default::default()
    })
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PeerListQuery {
    pub search: Option<String>,
    pub limit: Option<i64>,
    pub offset: Option<i64>,
}

/// `GET /peers?limit=&offset=&search=` — approved peers with their next open
/// slot, those of the patient's own county first. Without `limit`, for an app
/// from before the parts: the first 200 as one plain list.
pub async fn directory(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<PeerListQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PatientRead)?;
    let search = optional_text(q.search.as_deref(), 80, "Search")?.unwrap_or_default();
    let part = q.limit.map(|limit| app_part(limit, q.offset)).transpose()?;
    // Before the list, so that nobody who waited for it has to wait again.
    let mut tx = state.begin_authed(&ctx).await?;
    let (review, home): (bool, Option<String>) = sqlx::query_as(
        "SELECT is_play_review_user($1), \
                (SELECT county FROM patient_profiles WHERE user_id = $1)",
    )
    .bind(ctx.user_id)
    .fetch_one(&mut *tx)
    .await?;
    tx.commit().await?;
    let peers = shared_lists::peers_to_choose(&state, &ctx, review).await?;
    let Some(part) = part else {
        return Ok(ok(json!(peers.all().take(200).collect::<Vec<_>>())));
    };
    let found = peers.find(&search, |_| true);
    let total = found.matching();
    let found = match &home {
        Some(home) => found.sorted_by(|p| (p.county != *home, p.county.clone())),
        None => found,
    };
    Ok(ok(
        json!({ "peers": found.part(&part), "total": total, "county": home }),
    ))
}

/// `GET /peers/:peer_id/slots` — that peer's open, future slots.
pub async fn peer_open_slots(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(peer_id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PatientRead)?;
    let review = crate::services::play_review::is_review_user(&state, ctx.user_id).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    let slots = peer_repo::open_slots(&mut *tx, peer_id, review).await?;
    tx.commit().await?;
    Ok(ok(slots))
}

// ---------------------------------------------------------------------------
// Admin approval
// ---------------------------------------------------------------------------

#[derive(Deserialize)]
pub struct AdminPeerQuery {
    pub status: Option<String>,
}

/// `GET /admin/peers?status=PENDING` — Peer Navigators for review.
pub async fn admin_list(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<AdminPeerQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ManagePeerNavigators)?;
    let status = match q.status.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        None => None,
        Some(s @ ("PENDING" | "APPROVED" | "REJECTED" | "SUSPENDED")) => Some(s.to_owned()),
        Some(_) => return Err(AppError::Validation("Unknown peer status filter.".into())),
    };
    let mut tx = state.begin_authed(&ctx).await?;
    let peers = peer_repo::admin_list(&mut *tx, status.as_deref()).await?;
    tx.commit().await?;
    Ok(ok(peers))
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PeerApplicationsQuery {
    #[serde(default)]
    pub q: String,
    pub status: Option<String>,
    pub limit: Option<i64>,
    pub offset: Option<i64>,
}

/// `GET /admin/peers/page?status=PENDING` — one page of the Peer Navigators
/// to decide on. Who waits longest is first; the decided ones, newest first.
/// The decision itself reads the database, never this list.
pub async fn admin_list_page(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<PeerApplicationsQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ManagePeerNavigators)?;
    let part = admin_handlers::directory_part(&q.q, (q.limit, q.offset), (None, None), None)?;
    let status = known_status(q.status.as_deref())?;
    let peers = shared_lists::peers(&state, &ctx).await?;
    let with = |status: &str| {
        let mine = |p: &&peer_repo::PeerDirectoryRow| p.peer.approval_status == status;
        peers.all().filter(mine).count()
    };
    let found = peers.find(&q.q, |p| status.is_none_or(|s| p.peer.approval_status == s));
    let found = found.sorted_by(|p| {
        let waits = p.peer.approval_status == "PENDING";
        let since = p.peer.created_at.timestamp_micros();
        (!waits, if waits { since } else { -since })
    });
    let totals = json!({
        "all": peers.all().count(), "pending": with("PENDING"), "approved": with("APPROVED"),
        "rejected": with("REJECTED"), "suspended": with("SUSPENDED"),
        "matching": found.matching(),
    });
    let people: Vec<_> = found.part(&part).into_iter().map(|p| &p.peer).collect();
    Ok(ok(json!({ "totals": totals, "people": people })))
}

/// A status to filter by; none is everybody.
fn known_status(status: Option<&str>) -> Result<Option<&str>, AppError> {
    match status.filter(|status| !status.is_empty()) {
        None => Ok(None),
        Some(s @ ("PENDING" | "APPROVED" | "REJECTED" | "SUSPENDED")) => Ok(Some(s)),
        Some(_) => Err(admin_handlers::no_such_part()),
    }
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PeerQuestionQuery {
    pub status: Option<String>,
    pub limit: Option<i64>,
    pub offset: Option<i64>,
}

/// `GET /peer/qna/questions` — the open questions patients asked the Peer
/// Navigators, under the same rules as the doctors' list. The patient who
/// asked is never returned.
pub async fn list_questions(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<PeerQuestionQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PeerSelf)?;
    approved_profile_id(&state, &ctx).await?;
    let limit = q.limit.unwrap_or(25).clamp(1, 100);
    let offset = q.offset.unwrap_or(0).max(0);
    let data =
        qna::list_for_answering(&state, &ctx, QnaChannel::Peer, q.status, limit, offset).await?;
    Ok(ok(data))
}

/// `POST /peer/qna/questions/:question_id/answers` — the one answer to a
/// question asked on the PEER channel.
pub async fn answer_question(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(question_id): Path<Uuid>,
    Json(body): Json<crate::api::v1::doctor_handlers::AnswerRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PeerSelf)?;
    let peer_id = approved_profile_id(&state, &ctx).await?;
    let data = qna::answer(
        &state,
        &ctx,
        QnaChannel::Peer,
        peer_id,
        question_id,
        &body.answer_text,
    )
    .await?;
    Ok((StatusCode::CREATED, ok(data)))
}

/// The caller's own peer profile, refused unless an Admin has approved it.
async fn approved_profile_id(state: &AppState, ctx: &AuthContext) -> Result<Uuid, AppError> {
    let profile = own_profile(state, ctx).await?;
    if profile.approval_status != "APPROVED" {
        return Err(AppError::Forbidden(
            "Your Peer Navigator account is not active.".into(),
        ));
    }
    Ok(profile.id)
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ReferralDoctorQuery {
    pub search: Option<String>,
    pub specialty: Option<String>,
    pub limit: Option<i64>,
    pub offset: Option<i64>,
}

/// `GET /peer/referral-doctors` — the doctors a Peer Navigator can refer a
/// patient to (product owner board "Select a doctor"): verified, active, who
/// is free first. Public directory details only. Without `limit`, for an app
/// from before the parts: the first 100 as one plain list.
pub async fn referral_doctors(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<ReferralDoctorQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PeerSelf)?;
    approved_profile_id(&state, &ctx).await?;
    let search = optional_text(q.search.as_deref(), 80, "Search")?.unwrap_or_default();
    let specialty = optional_text(q.specialty.as_deref(), 80, "Specialty")?;
    let part = q.limit.map(|limit| app_part(limit, q.offset)).transpose()?;
    // Only doctors in the Peer Navigator's own group (services::play_review).
    let review = crate::services::play_review::is_review_user(&state, ctx.user_id).await?;
    let doctors = shared_lists::doctors_to_refer_to(&state, &ctx, review).await?;
    let wanted = specialty.map(|name| name.to_lowercase());
    let found = doctors.find(&search, |d| {
        let wanted = wanted.as_ref();
        wanted.is_none_or(|name| d.primary_specialty.to_lowercase() == *name)
    });
    let Some(part) = part else {
        return Ok(ok(json!(found.rows().take(100).collect::<Vec<_>>())));
    };
    // Of all doctors, not only of those on this page.
    let specialties: BTreeSet<&str> = doctors.all().map(|d| &*d.primary_specialty).collect();
    Ok(ok(json!({
        "specialties": specialties, "total": found.matching(), "doctors": found.part(&part),
    })))
}

/// `GET /admin/peer-directory` — Peer Navigators with activity counts, for an
/// Admin website from before [`admin_directory_page`]. Can go one release later.
pub async fn admin_directory(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ManagePeerNavigators)?;
    let peers = shared_lists::peers(&state, &ctx).await?;
    Ok(ok(peers.all().take(500).collect::<Vec<_>>()))
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PeerDirectoryQuery {
    #[serde(default)]
    pub q: String,
    pub status: Option<String>,
    pub limit: Option<i64>,
    pub offset: Option<i64>,
    pub names_from: Option<char>,
    pub names_to: Option<char>,
    pub order: Option<DirectoryOrder>,
    pub only: Option<DirectoryOnly>,
}

/// `GET /admin/peer-directory/page` — one page of the Peer Navigators with
/// activity counts, searched and filtered by the server, or what the PDF needs. Counts only: no
/// topics, no chat content.
pub async fn admin_directory_page(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<PeerDirectoryQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ManagePeerNavigators)?;
    let part = admin_handlers::directory_part(
        &q.q,
        (q.limit, q.offset),
        (q.names_from, q.names_to),
        q.order,
    )?;
    let status = known_status(q.status.as_deref())?;
    let peers = shared_lists::peers(&state, &ctx).await?;
    let found = peers.find(&q.q, |p| status.is_none_or(|s| p.peer.approval_status == s));
    let data = match q.only {
        Some(DirectoryOnly::Letters) => json!({ "letters": found.letters() }),
        Some(DirectoryOnly::People) => json!({ "peers": found.part(&part) }),
        // The numbers above the list count everybody, whatever is searched for.
        None => json!({
            "totals": {
                "peers": peers.all().count(),
                "approved": peers.all().filter(|p| p.peer.approval_status == "APPROVED").count(),
                "sessions_completed": peers.all().map(|p| p.activity.sessions_completed).sum::<i64>(),
                "patients_supported": peers.all().map(|p| p.activity.patients_supported).sum::<i64>(),
                "matching": found.matching(),
            },
            "peers": found.part(&part),
        }),
    };
    Ok(ok(data))
}

#[derive(serde::Serialize, sqlx::FromRow)]
struct PeerHistoryRow {
    request_id: Uuid,
    patient_id: Uuid,
    patient_name: String,
    support_type: String,
    status: String,
    start_time: DateTime<Utc>,
    end_time: DateTime<Utc>,
    requested_at: DateTime<Utc>,
    decided_at: Option<DateTime<Utc>>,
    completed_at: Option<DateTime<Utc>>,
    cancelled_at: Option<DateTime<Utc>>,
    messages: i64,
    call_started_at: Option<DateTime<Utc>>,
    call_ended_at: Option<DateTime<Utc>>,
}

/// `GET /admin/peers/:peer_id/history` — the peer's sessions with the
/// patients they supported, plus their account status history and date of
/// birth. Never the topic a patient wrote or any message. Viewing is audited.
pub async fn admin_history(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(peer_id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ManagePeerNavigators)?;
    let mut tx = state.begin_authed(&ctx).await?;
    let peer = peer_repo::find_by_id(&mut *tx, peer_id)
        .await?
        .ok_or_else(|| AppError::NotFound("Peer Navigator not found.".into()))?;
    let date_of_birth = user_repo::admin_staff_date_of_birth(&mut *tx, peer.user_id).await?;
    let sessions: Vec<PeerHistoryRow> = sqlx::query_as("SELECT * FROM fn_admin_peer_history($1)")
        .bind(peer_id)
        .fetch_all(&mut *tx)
        .await?;
    let status_history: Vec<(String, DateTime<Utc>, Option<String>)> = sqlx::query_as(
        "SELECT action, created_at, actor_role::text FROM audit_events          WHERE resource_type = 'PEER_NAVIGATOR' AND resource_id = $1            AND action LIKE 'PEER_NAVIGATOR_%' AND action <> 'PEER_NAVIGATOR_HISTORY_VIEWED'          ORDER BY created_at",
    )
    .bind(peer_id)
    .fetch_all(&mut *tx)
    .await?;
    AuditService::log_in_tx(
        &mut *tx,
        AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            "PEER_NAVIGATOR_HISTORY_VIEWED",
            "PEER_NAVIGATOR",
            Some(peer_id),
            "SUCCESS",
        ),
    )
    .await?;
    tx.commit().await?;
    Ok(ok(json!({
        "date_of_birth": date_of_birth,
        "sessions": sessions,
        "status_history": status_history
            .into_iter()
            .map(|(action, at, actor)| json!({
                "event": action.trim_start_matches("PEER_NAVIGATOR_"),
                "at": at,
                "by": actor,
            }))
            .collect::<Vec<_>>(),
    })))
}

#[derive(serde::Serialize, sqlx::FromRow)]
struct PatientPeerSessionRow {
    request_id: Uuid,
    peer_id: Uuid,
    peer_name: String,
    support_type: String,
    status: String,
    start_time: DateTime<Utc>,
    requested_at: DateTime<Utc>,
    completed_at: Option<DateTime<Utc>>,
    messages: i64,
}

/// `GET /admin/patients/:id/peer-sessions` — the patient's Peer Navigator
/// sessions for their Admin record. Never the topic or any message. Admin Web
/// records the opening of the record (`POST /admin/audit/views`); a request
/// without that leaves its own row here.
pub async fn admin_patient_sessions(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(patient_id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ManagePeerNavigators)?;
    let mut tx = state.begin_authed(&ctx).await?;
    let rows: Vec<PatientPeerSessionRow> =
        sqlx::query_as("SELECT * FROM fn_admin_patient_peer_sessions($1)")
            .bind(patient_id)
            .fetch_all(&mut *tx)
            .await?;
    let viewed = "PATIENT_RECORD_VIEWED";
    if !crate::repository::audit_repo::done_recently(&mut *tx, ctx.user_id, viewed, patient_id)
        .await?
    {
        AuditService::log_in_tx(
            &mut *tx,
            AuditLogEntry::new(
                Some(ctx.user_id),
                ctx.role,
                viewed,
                "PATIENT",
                Some(patient_id),
                "SUCCESS",
            ),
        )
        .await?;
    }
    tx.commit().await?;
    Ok(ok(rows))
}

#[derive(Deserialize)]
pub struct AdminPeerDecision {
    pub note: Option<String>,
}

/// `POST /admin/peers/:peer_id/:action` with action `approve`, `reject`,
/// `suspend` or `reinstate`. Rejecting or suspending needs a note.
pub async fn admin_decide(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path((peer_id, action)): Path<(Uuid, String)>,
    Json(body): Json<AdminPeerDecision>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ManagePeerNavigators)?;
    crate::services::admin_step_up::require(&state, &ctx).await?;
    let (target, allowed_from, needs_note): (&str, &[&str], bool) = match action.as_str() {
        "approve" => ("APPROVED", &["PENDING", "REJECTED"], false),
        "reject" => ("REJECTED", &["PENDING"], true),
        "suspend" => ("SUSPENDED", &["APPROVED"], true),
        "reinstate" => ("APPROVED", &["SUSPENDED"], false),
        _ => return Err(AppError::NotFound("Unknown peer action.".into())),
    };
    let note = optional_text(body.note.as_deref(), 500, "Note")?;
    if needs_note && note.is_none() {
        return Err(AppError::Validation(
            "Add a short note explaining this decision.".into(),
        ));
    }
    let mut tx = state.begin_authed(&ctx).await?;
    let current = peer_repo::find_by_id(&mut *tx, peer_id)
        .await?
        .ok_or_else(|| AppError::NotFound("Peer Navigator not found.".into()))?;
    crate::services::data_rights_service::guard_peer_decision(&mut tx, peer_id).await?;
    if !allowed_from.contains(&current.approval_status.as_str()) {
        return Err(AppError::Conflict(format!(
            "A {} Peer Navigator cannot be {}.",
            current.approval_status.to_lowercase(),
            match action.as_str() {
                "approve" | "reinstate" => "approved",
                "reject" => "rejected",
                _ => "suspended",
            }
        )));
    }
    // Another Admin may have decided since the status was read: the change
    // itself applies to that status only.
    let decided = peer_repo::set_approval(
        &mut *tx,
        peer_id,
        &current.approval_status,
        target,
        note.as_deref(),
        ctx.user_id,
    )
    .await?;
    if !decided {
        return Err(AppError::Conflict(
            "Another Admin has just decided about this Peer Navigator. Refresh to see it.".into(),
        ));
    }
    // The decision email (never the note). `find_email_by_id`: the Admin
    // role has no grant on `users.password_hash`.
    let email_type = match action.as_str() {
        "approve" => "PEER_APPROVED",
        "reject" => "PEER_REJECTED",
        "suspend" => "PEER_SUSPENDED",
        _ => "PEER_REINSTATED",
    };
    let outbox_id =
        match crate::repository::user_repo::find_email_by_id(&mut *tx, current.user_id).await? {
            Some(email) => {
                let id = Uuid::new_v4();
                crate::repository::email_outbox_repo::enqueue_transactional(
                    &mut *tx,
                    id,
                    email_type,
                    &email,
                    // One email per decision: a later decision is a new event.
                    &format!("peer-decision:{peer_id}:{}", Uuid::new_v4()),
                    "PEER_NAVIGATOR",
                    peer_id,
                    crate::repository::email_outbox_repo::transactional_email_expiry(),
                )
                .await?;
                Some(id)
            }
            None => None,
        };
    AuditService::log_in_tx(
        &mut *tx,
        AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            format!("PEER_NAVIGATOR_{}", target),
            "PEER_NAVIGATOR",
            Some(peer_id),
            "SUCCESS",
        )
        .with_before(json!({ "approval_status": current.approval_status }))
        .with_after(json!({ "approval_status": target })),
    )
    .await?;
    let updated = peer_repo::find_by_id(&mut *tx, peer_id)
        .await?
        .ok_or_else(|| AppError::NotFound("Peer Navigator not found.".into()))?;
    tx.commit().await?;
    if let Some(outbox_id) = outbox_id {
        let state = state.clone();
        tokio::spawn(async move {
            crate::services::email_dispatch_worker::dispatch_now(&state, outbox_id).await;
        });
    }
    Ok(ok(updated))
}

// ---------------------------------------------------------------------------
// Requests (Phase 2): patient requests a slot, peer accepts or declines
// ---------------------------------------------------------------------------

/// A patient may have at most this many requests waiting at once.
pub const MAX_PENDING_PEER_REQUESTS: i64 = 3;

/// "Amina Otieno" -> "Amina O." — all a peer ever sees of the patient's name.
pub fn peer_display_name(full_name: &str) -> String {
    let mut parts = full_name.split_whitespace();
    let first: String = parts.next().unwrap_or("Patient").chars().take(30).collect();
    match parts.last().and_then(|last| last.chars().next()) {
        Some(initial) => format!("{first} {}.", initial.to_uppercase()),
        None => first,
    }
}

/// An age band rather than a birth date.
pub fn peer_age_range(
    date_of_birth: chrono::NaiveDate,
    today: chrono::NaiveDate,
) -> Option<String> {
    use chrono::Datelike;
    let mut age = today.year() - date_of_birth.year();
    if (today.month(), today.day()) < (date_of_birth.month(), date_of_birth.day()) {
        age -= 1;
    }
    let band = match age {
        a if a < 10 => return None,
        10..=14 => "10-14",
        15..=19 => "15-19",
        20..=24 => "20-24",
        25..=29 => "25-29",
        30..=39 => "30-39",
        _ => "40+",
    };
    Some(band.to_owned())
}

/// In-app notification without topic text or health detail. Fallback text
/// is used when no template row exists; English and Swahili.
async fn notify_peer_event(
    state: &AppState,
    conn: &mut sqlx::PgConnection,
    recipient: UserId,
    kind: &str,
    request_id: Uuid,
) -> Result<(), AppError> {
    let language = crate::services::NotificationService::user_language(&state.system_db, recipient)
        .await
        .unwrap_or_else(|_| "en".into());
    let sw = language == "sw";
    let (key, title, body) = match kind {
        "PEER_REQUEST_NEW" => (
            "peer_request_new",
            if sw {
                "Ombi jipya la msaada"
            } else {
                "New support request"
            },
            if sw {
                "Mtu ameomba kipindi cha msaada nawe. Kifungue ukubali au ukatae."
            } else {
                "Someone has requested a support session with you. Open it to accept or decline."
            },
        ),
        "PEER_REQUEST_ACCEPTED" => (
            "peer_request_accepted",
            if sw {
                "Ombi lako limekubaliwa"
            } else {
                "Your request was accepted"
            },
            if sw {
                "Mwelekezi rika amekubali ombi lako. Unaweza kuanza kuzungumza."
            } else {
                "Your peer navigator accepted your request. You can start chatting."
            },
        ),
        "PEER_REQUEST_DECLINED" => (
            "peer_request_declined",
            if sw {
                "Ombi lako halikukubaliwa"
            } else {
                "Your request was not accepted"
            },
            if sw {
                "Mwelekezi rika hakuweza kukubali ombi hili. Tafadhali chagua muda au mwelekezi mwingine."
            } else {
                "Your peer navigator couldn't take this request. Please choose another time or peer."
            },
        ),
        "PEER_SESSION_CANCELLED" => (
            "peer_session_cancelled",
            if sw {
                "Kipindi cha msaada kimeghairiwa"
            } else {
                "Support session cancelled"
            },
            if sw {
                "Kipindi chako cha msaada kimeghairiwa. Unaweza kuchagua muda au mwelekezi rika mwingine katika programu."
            } else {
                "Your support session has been cancelled. You can choose another time or peer navigator in the app."
            },
        ),
        _ => (
            "peer_request_cancelled",
            if sw {
                "Ombi limeghairiwa"
            } else {
                "Request cancelled"
            },
            if sw {
                "Ombi la msaada limeghairiwa na muda wako uko wazi tena."
            } else {
                "A support request was cancelled and your slot is open again."
            },
        ),
    };
    let (title, body) = crate::services::NotificationService::render(
        &mut *conn,
        key,
        if sw { "sw" } else { "en" },
        &[],
        title,
        body,
    )
    .await?;
    crate::repository::notification_repo::insert_if_new(
        &mut *conn,
        Uuid::new_v4(),
        recipient,
        // One kind of notice for the apps, whoever cancelled.
        if kind == "PEER_SESSION_CANCELLED" {
            "PEER_REQUEST_CANCELLED"
        } else {
            kind
        },
        &title,
        &body,
        Some("PEER_REQUEST"),
        Some(request_id),
        None,
        &format!("{}:{request_id}", kind.to_lowercase()),
        None,
    )
    .await?;
    Ok(())
}

/// Queues one peer-session email on the caller's transaction (sent after
/// commit by `send_queued_emails`). The recipient's address is read with the
/// worker role, since a patient's session can't read the peer's account and
/// the reverse. No address on file means no email.
async fn queue_session_email(
    state: &AppState,
    conn: &mut sqlx::PgConnection,
    recipient: UserId,
    email_type: &str,
    request_id: Uuid,
) -> Result<Option<Uuid>, AppError> {
    // `users.email` is nullable (phone-registered accounts).
    let email: Option<Option<String>> =
        sqlx::query_scalar("SELECT email FROM users WHERE id = $1 AND deleted_at IS NULL")
            .bind(recipient)
            .fetch_optional(&state.system_db)
            .await?;
    let Some(email) = email.flatten().filter(|e| !e.is_empty()) else {
        return Ok(None);
    };
    let id = Uuid::new_v4();
    crate::repository::email_outbox_repo::enqueue_transactional(
        &mut *conn,
        id,
        email_type,
        &email,
        &format!("{}:{request_id}", email_type.to_lowercase()),
        "PEER_REQUEST",
        request_id,
        crate::repository::email_outbox_repo::transactional_email_expiry(),
    )
    .await?;
    Ok(Some(id))
}

fn send_queued_emails(state: &AppState, ids: Vec<Uuid>) {
    if ids.is_empty() {
        return;
    }
    let state = state.clone();
    tokio::spawn(async move {
        for id in ids {
            crate::services::email_dispatch_worker::dispatch_now(&state, id).await;
        }
    });
}

#[derive(Deserialize)]
pub struct CreatePeerRequest {
    pub slot_id: Uuid,
    pub support_type: String,
    pub topic: String,
}

/// `POST /peer-requests` — the patient asks for one of a peer's open slots.
/// The slot is held (REQUESTED) until the peer accepts or declines, or the
/// patient cancels. A request nobody answered expires at its start time
/// (`peer_repo::request_status!`), and the scheduler tells the patient.
pub async fn create_request(
    State(state): State<AppState>,
    ctx: AuthContext,
    idempotency: Idempotency,
    Json(body): Json<CreatePeerRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::BookAppointment)?;
    let support_type = match body.support_type.as_str() {
        "CHAT" | "CALL" => body.support_type.clone(),
        _ => {
            return Err(AppError::Validation(
                "Choose Chat or Voice/Video support.".into(),
            ))
        }
    };
    let topic = lines_field(&body.topic, 3, 300, "Topic")?;
    let created = match idempotency.created(&state, &ctx).await? {
        Some(id) => sent_request(&state, &ctx, id).await?,
        None => {
            rate_limit::check_booking_limit(&state.redis, &ctx.user_id.to_string()).await?;
            let key = idempotency.key();
            match insert_request(&state, &ctx, key, body.slot_id, support_type, topic).await {
                Ok(created) => created,
                Err(error) => {
                    let id = idempotency.created_or(&state, &ctx, error).await?;
                    sent_request(&state, &ctx, id).await?
                }
            }
        }
    };
    Ok((StatusCode::CREATED, ok(created)))
}

/// The answer to a repeated request: the one its first attempt made.
async fn sent_request(
    state: &AppState,
    ctx: &AuthContext,
    id: Uuid,
) -> Result<peer_repo::PatientPeerRequest, AppError> {
    let mut tx = state.begin_authed(ctx).await?;
    let mut request = peer_repo::patient_request(&mut *tx, ctx.user_id, id)
        .await?
        .ok_or_else(|| AppError::NotFound("Request not found.".into()))?;
    tx.commit().await?;
    peer_repo::mark_call_closed(
        std::slice::from_mut(&mut request),
        state.config.agora_token_window_after_mins,
        Utc::now(),
    );
    Ok(request)
}

async fn insert_request(
    state: &AppState,
    ctx: &AuthContext,
    key: Option<idempotency_repo::RequestKey>,
    slot_id: Uuid,
    support_type: String,
    topic: String,
) -> Result<peer_repo::PatientPeerRequest, AppError> {
    let id = Uuid::new_v4();
    let patient_id = ctx.patient_profile_id(state).await?;
    let review = crate::services::play_review::is_review_user(state, ctx.user_id).await?;
    let mut tx = state.begin_authed(ctx).await?;
    idempotency_repo::record_created(&mut *tx, key.as_ref(), ctx.user_id, id).await?;
    let profile = crate::repository::patient_repo::find_by_id(&mut *tx, patient_id)
        .await?
        .ok_or_else(|| AppError::NotFound("Patient profile not found.".into()))?;
    peer_repo::lock_patient_requests(&mut *tx, ctx.user_id).await?;
    if peer_repo::pending_count_for_patient(&mut *tx, ctx.user_id).await?
        >= MAX_PENDING_PEER_REQUESTS
    {
        return Err(AppError::Conflict(format!(
            "You already have {MAX_PENDING_PEER_REQUESTS} requests waiting. Wait for a reply or cancel one first."
        )));
    }
    let taken =
        || AppError::Conflict("This time is no longer available. Please choose another.".into());
    let peer_id = peer_repo::open_slot_peer(&mut tx, slot_id)
        .await?
        .ok_or_else(taken)?;
    let peer_user = peer_repo::approved_peer_user(&mut *tx, peer_id)
        .await?
        .ok_or_else(|| AppError::Conflict("This Peer Navigator is not available.".into()))?;
    // Google Play review accounts and real users never meet
    // (services::play_review). Checked on this transaction's connection, and
    // the transaction is rolled back before refusing.
    if crate::services::play_review::is_review_user_in(&mut *tx, peer_user).await? != review {
        tx.rollback().await?;
        return Err(AppError::Conflict(
            "This Peer Navigator is not available.".into(),
        ));
    }
    let display = peer_display_name(&profile.full_name);
    // The age band on Kenya's date (bug audit backend 14).
    let today = crate::domain::kenya_time::kenya_today(Utc::now());
    let age = peer_age_range(profile.date_of_birth, today);
    peer_repo::insert_request(
        &mut *tx,
        id,
        patient_id,
        ctx.user_id,
        peer_id,
        peer_user,
        slot_id,
        &support_type,
        &topic,
        &display,
        age.as_deref(),
    )
    .await
    .map_err(
        |e| match e.as_database_error().and_then(|d| d.code()).as_deref() {
            // Another request already holds this slot.
            Some("23505") => taken(),
            // The database takes no request of an account that is being deleted.
            Some("42501") => AppError::Forbidden("This account is being deleted.".into()),
            _ => e.into(),
        },
    )?;
    if !peer_repo::hold_slot(&mut tx, slot_id).await? {
        return Err(taken());
    }
    notify_peer_event(state, &mut tx, peer_user, "PEER_REQUEST_NEW", id).await?;
    let email_id =
        queue_session_email(state, &mut tx, peer_user, "PEER_SESSION_REQUESTED", id).await?;
    let mut created = peer_repo::patient_request(&mut *tx, ctx.user_id, id)
        .await?
        .ok_or_else(|| AppError::internal("Peer request could not be read back.".into()))?;
    tx.commit().await?;
    peer_repo::mark_call_closed(
        std::slice::from_mut(&mut created),
        state.config.agora_token_window_after_mins,
        Utc::now(),
    );
    send_queued_emails(state, email_id.into_iter().collect());
    Ok(created)
}

/// `GET /peer-requests` — the patient's own requests, newest first.
pub async fn list_my_requests(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PatientRead)?;
    let mut tx = state.begin_authed(&ctx).await?;
    let mut requests = peer_repo::patient_requests(&mut *tx, ctx.user_id).await?;
    tx.commit().await?;
    peer_repo::mark_call_closed(
        &mut requests,
        state.config.agora_token_window_after_mins,
        Utc::now(),
    );
    Ok(ok(requests))
}

/// `POST /peer-requests/:id/cancel` — the patient withdraws a request the
/// peer has not answered yet; the slot opens again.
pub async fn cancel_request(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PatientRead)?;
    let mut tx = state.begin_authed(&ctx).await?;
    let core = peer_repo::find_request_for_update(&mut *tx, id)
        .await?
        .filter(|r| r.patient_user_id == ctx.user_id)
        .ok_or_else(|| AppError::NotFound("Request not found.".into()))?;
    if core.status == "EXPIRED" {
        return Err(AppError::Conflict(
            "This request has already closed because its time came without a reply.".into(),
        ));
    }
    if core.status != "PENDING" {
        return Err(AppError::Conflict(
            "Only a request that is still waiting can be cancelled.".into(),
        ));
    }
    peer_repo::set_request_status(&mut *tx, id, "CANCELLED", None).await?;
    peer_repo::set_slot_status(&mut *tx, core.slot_id, "REQUESTED", "AVAILABLE").await?;
    notify_peer_event(
        &state,
        &mut tx,
        core.peer_user_id,
        "PEER_REQUEST_CANCELLED",
        id,
    )
    .await?;
    let email = queue_session_email(
        &state,
        &mut tx,
        core.peer_user_id,
        "PEER_SESSION_CANCELLED",
        id,
    )
    .await?;
    let mut updated = peer_repo::patient_request(&mut *tx, ctx.user_id, id)
        .await?
        .ok_or_else(|| AppError::NotFound("Request not found.".into()))?;
    tx.commit().await?;
    peer_repo::mark_call_closed(
        std::slice::from_mut(&mut updated),
        state.config.agora_token_window_after_mins,
        Utc::now(),
    );
    send_queued_emails(&state, email.into_iter().collect());
    Ok(ok(updated))
}

const REQUEST_STATUSES: [&str; 6] = [
    "PENDING",
    "ACCEPTED",
    "DECLINED",
    "CANCELLED",
    "COMPLETED",
    "EXPIRED",
];

#[derive(Deserialize)]
pub struct PeerInboxQuery {
    pub status: Option<String>,
}

/// `GET /peer/requests?status=PENDING` — the peer's requests, waiting first.
pub async fn list_inbox(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<PeerInboxQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PeerSelf)?;
    let status = match q.status.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        None => None,
        Some(s) if REQUEST_STATUSES.contains(&s) => Some(s.to_owned()),
        Some(_) => return Err(AppError::Validation("Unknown request status.".into())),
    };
    require_active_peer(&state, &ctx).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    let mut requests = peer_repo::peer_inbox(&mut *tx, ctx.user_id, status.as_deref()).await?;
    peer_repo::mark_call_closed(
        &mut requests,
        state.config.agora_token_window_after_mins,
        Utc::now(),
    );
    tx.commit().await?;
    Ok(ok(requests))
}

#[derive(Deserialize, Default)]
pub struct PeerDecision {
    pub note: Option<String>,
}

/// `POST /peer/requests/:id/accept` or `/decline` — the peer answers a
/// waiting request. Accepting books the slot; declining frees it.
pub async fn decide_request(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path((id, action)): Path<(Uuid, String)>,
    body: Option<Json<PeerDecision>>,
) -> Result<axum::response::Response, AppError> {
    abac::authorize(&ctx, Action::PeerSelf)?;
    if action == "complete" {
        require_active_peer(&state, &ctx).await?;
        return complete_request(&state, &ctx, id)
            .await
            .map(IntoResponse::into_response);
    }
    let (status, slot_to, kind) = match action.as_str() {
        "accept" => ("ACCEPTED", "BOOKED", "PEER_REQUEST_ACCEPTED"),
        "decline" => ("DECLINED", "AVAILABLE", "PEER_REQUEST_DECLINED"),
        _ => return Err(AppError::NotFound("Unknown request action.".into())),
    };
    let note = optional_text(body.as_ref().and_then(|b| b.note.as_deref()), 300, "Note")?;
    let profile = own_profile(&state, &ctx).await?;
    if profile.approval_status != "APPROVED" {
        return Err(AppError::Forbidden(
            "Your Peer Navigator account is not active.".into(),
        ));
    }
    let mut tx = state.begin_authed(&ctx).await?;
    let core = peer_repo::find_request_for_update(&mut *tx, id)
        .await?
        .filter(|r| r.peer_user_id == ctx.user_id)
        .ok_or_else(|| AppError::NotFound("Request not found.".into()))?;
    if core.status == "EXPIRED" {
        return Err(AppError::Conflict(
            "This request has closed: its start time passed before it was answered.".into(),
        ));
    }
    if core.status == status {
        // The same answer again: the first one arrived, its reply did not.
        return answered_request(&state, &ctx, tx, id)
            .await
            .map(IntoResponse::into_response);
    }
    if core.status != "PENDING" {
        return Err(AppError::Conflict(
            "This request has already been answered or cancelled.".into(),
        ));
    }
    peer_repo::set_request_status(
        &mut *tx,
        id,
        status,
        if status == "DECLINED" {
            note.as_deref()
        } else {
            None
        },
    )
    .await?;
    peer_repo::set_slot_status(&mut *tx, core.slot_id, "REQUESTED", slot_to).await?;
    if status == "ACCEPTED" {
        // The chat opens on acceptance and never locks.
        sqlx::query(
            "INSERT INTO peer_conversations (request_id, patient_user_id, peer_user_id) VALUES ($1,$2,$3)",
        )
        .bind(id)
        .bind(core.patient_user_id)
        .bind(core.peer_user_id)
        .execute(&mut *tx)
        .await?;
    }
    notify_peer_event(&state, &mut tx, core.patient_user_id, kind, id).await?;
    // Accepted: the patient's confirmation and the peer's own booking
    // record. Declined: the patient is told to choose another time.
    let mut emails = Vec::new();
    if status == "ACCEPTED" {
        emails.extend(
            queue_session_email(
                &state,
                &mut tx,
                core.patient_user_id,
                "PEER_SESSION_CONFIRMED",
                id,
            )
            .await?,
        );
        emails.extend(
            queue_session_email(
                &state,
                &mut tx,
                core.peer_user_id,
                "PEER_SESSION_BOOKED",
                id,
            )
            .await?,
        );
    } else {
        emails.extend(
            queue_session_email(
                &state,
                &mut tx,
                core.patient_user_id,
                "PEER_SESSION_DECLINED",
                id,
            )
            .await?,
        );
    }
    let mut updated = peer_repo::peer_request(&mut *tx, ctx.user_id, id)
        .await?
        .ok_or_else(|| AppError::NotFound("Request not found.".into()))?;
    tx.commit().await?;
    peer_repo::mark_call_closed(
        std::slice::from_mut(&mut updated),
        state.config.agora_token_window_after_mins,
        Utc::now(),
    );
    send_queued_emails(&state, emails);
    Ok(ok(updated).into_response())
}

/// "Mark session complete": an accepted request becomes COMPLETED. The chat
/// stays open (it never closes); this records that the session took place.
async fn complete_request(
    state: &AppState,
    ctx: &AuthContext,
    id: Uuid,
) -> Result<Json<serde_json::Value>, AppError> {
    let mut tx = state.begin_authed(ctx).await?;
    let core = peer_repo::find_request_for_update(&mut *tx, id)
        .await?
        .filter(|r| r.peer_user_id == ctx.user_id)
        .ok_or_else(|| AppError::NotFound("Request not found.".into()))?;
    if core.status == "COMPLETED" {
        return answered_request(state, ctx, tx, id).await;
    }
    if core.status != "ACCEPTED" {
        return Err(AppError::Conflict(
            "Only an accepted session can be marked complete.".into(),
        ));
    }
    // Completing closes the call for both, so not before it can open.
    let opens = peer_repo::slot_start(&mut *tx, core.slot_id).await?
        - Duration::minutes(state.config.agora_token_window_before_mins);
    if Utc::now() < opens {
        return Err(AppError::Conflict(
            "This session has not started yet, so it cannot be marked complete.".into(),
        ));
    }
    peer_repo::set_request_status(&mut *tx, id, "COMPLETED", None).await?;
    answered_request(state, ctx, tx, id).await
}

/// The peer's own view of a request as it stands now; ends the transaction.
async fn answered_request(
    state: &AppState,
    ctx: &AuthContext,
    mut tx: sqlx::Transaction<'_, sqlx::Postgres>,
    id: Uuid,
) -> Result<Json<serde_json::Value>, AppError> {
    let mut updated = peer_repo::peer_request(&mut *tx, ctx.user_id, id)
        .await?
        .ok_or_else(|| AppError::NotFound("Request not found.".into()))?;
    tx.commit().await?;
    peer_repo::mark_call_closed(
        std::slice::from_mut(&mut updated),
        state.config.agora_token_window_after_mins,
        Utc::now(),
    );
    Ok(ok(updated))
}

/// `POST /auth/care/login` — one Care-app sign-in for doctors and peer
/// navigators; the account's role decides which flow runs.
pub async fn care_login(
    State(state): State<AppState>,
    ConnectInfo(addr): ConnectInfo<SocketAddr>,
    Json(payload): Json<PeerLoginRequest>,
) -> Result<impl IntoResponse, AppError> {
    let ip = addr.ip().to_string();
    let email = validation::normalize_email(&payload.email);
    let account_key = format!("care:{email}");
    ip_jail::check_account(&state.redis, &account_key).await?;
    ip_jail::check_network(&state.redis, &ip).await?;
    rate_limit::check_login_attempt_limit(&state.redis, &ip).await?;
    match AuthService::care_any_login_step1(&state, &email, &payload.password).await {
        Ok((session_token, debug_code)) => {
            ip_jail::record_success(&state.redis, &account_key).await?;
            Ok(ok(json!({
                "session_token": session_token,
                "requires_otp": true,
                "debug_otp_code": debug_code
            })))
        }
        Err(e) => {
            if crate::services::auth_service::abuse::credential_failure(&e) {
                ip_jail::record_failure(&state.redis, &ip, &account_key).await?;
            }
            Err(e)
        }
    }
}

/// `POST /auth/care/verify-otp` — emailed-code step for either role.
pub async fn care_verify_otp(
    State(state): State<AppState>,
    ConnectInfo(addr): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    method: Method,
    OriginalUri(uri): OriginalUri,
    Json(payload): Json<PeerVerifyOtpRequest>,
) -> Result<impl IntoResponse, AppError> {
    let device_key = crate::services::auth_service::device_proof::establishment_proof(
        &state,
        &headers,
        &method,
        &uri,
        &payload.session_token,
    )
    .await?;
    let ip = addr.ip().to_string();
    let response = AuthService::care_any_verify_otp_with_device(
        &state,
        &ip,
        &payload.session_token,
        &payload.otp_code,
        device_key,
    )
    .await?;
    Ok(ok(response))
}

#[derive(sqlx::FromRow)]
struct PeerTrackingRow {
    request_id: Uuid,
    peer_id: Uuid,
    peer_name: String,
    patient_name: String,
    support_type: String,
    status: String,
    start_time: DateTime<Utc>,
    end_time: DateTime<Utc>,
    requested_at: DateTime<Utc>,
    decided_at: Option<DateTime<Utc>>,
    completed_at: Option<DateTime<Utc>>,
    cancelled_at: Option<DateTime<Utc>>,
    messages: i64,
    last_message_at: Option<DateTime<Utc>>,
    call_status: Option<String>,
    call_started_at: Option<DateTime<Utc>>,
    call_ended_at: Option<DateTime<Utc>>,
    patient_present: bool,
    peer_present: bool,
    last_activity_at: DateTime<Utc>,
}

/// Peer sessions for the Admin dashboard's tracking list: every session with
/// activity in the last `days` days. A row is tracked until `days` after its
/// last activity (the same window as the consultation trace).
pub async fn admin_peer_tracking(
    tx: &mut sqlx::Transaction<'_, sqlx::Postgres>,
    days: i32,
    now: DateTime<Utc>,
) -> Result<Vec<serde_json::Value>, AppError> {
    let rows: Vec<PeerTrackingRow> = sqlx::query_as("SELECT * FROM fn_admin_peer_tracking($1)")
        .bind(days)
        .fetch_all(&mut **tx)
        .await?;
    Ok(rows
        .into_iter()
        .map(|r| {
            let in_slot = r.start_time <= now && now < r.end_time;
            let ongoing =
                r.call_status.as_deref() == Some("ACTIVE") || (r.status == "ACCEPTED" && in_slot);
            json!({
                "request_id": r.request_id,
                "peer_id": r.peer_id,
                "peer_name": r.peer_name,
                "patient_name": r.patient_name,
                "support_type": r.support_type,
                "status": r.status,
                "start_time": r.start_time,
                "end_time": r.end_time,
                "requested_at": r.requested_at,
                "decided_at": r.decided_at,
                "completed_at": r.completed_at,
                "cancelled_at": r.cancelled_at,
                "messages": r.messages,
                "last_message_at": r.last_message_at,
                "call_status": r.call_status,
                "call_started_at": r.call_started_at,
                "call_ended_at": r.call_ended_at,
                "patient_present": r.patient_present,
                "peer_present": r.peer_present,
                "ongoing": ongoing,
                "last_activity_at": r.last_activity_at,
                "tracked_until": r.last_activity_at + chrono::Duration::days(i64::from(days)),
                "timeline_url": format!("/admin/peer-sessions/{}/timeline", r.request_id),
            })
        })
        .collect())
}

/// `GET /admin/peer-sessions/:request_id/timeline` — one peer session's
/// events: who acted (patient, peer or system) and when. Never the topic or
/// any message text. Viewing is audited.
pub async fn admin_peer_session_timeline(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(request_id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ManagePeerNavigators)?;
    let mut tx = state.begin_authed(&ctx).await?;
    let mut events: Vec<(DateTime<Utc>, String, String)> =
        sqlx::query_as("SELECT at, event, actor FROM fn_admin_peer_session_timeline($1)")
            .bind(request_id)
            .fetch_all(&mut *tx)
            .await?;
    if events.is_empty() {
        return Err(AppError::NotFound("Peer session not found.".into()));
    }
    // A patient can only cancel before the answer, an Admin only after it.
    if events.iter().any(|(_, event, _)| event == "ACCEPTED") {
        for (_, _, actor) in events
            .iter_mut()
            .filter(|(_, event, _)| event == "CANCELLED")
        {
            *actor = "ADMIN".into();
        }
    }
    AuditService::log_in_tx(
        &mut *tx,
        AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            "ADMIN_PEER_SESSION_VIEWED",
            "PEER_REQUEST",
            Some(request_id),
            "SUCCESS",
        ),
    )
    .await?;
    tx.commit().await?;
    Ok(ok(json!({
        "request_id": request_id,
        "retention_days": state.config.consultation_trace_retention_days,
        "events": events
            .into_iter()
            .map(|(at, event, actor)| json!({"at": at, "event": event, "actor": actor}))
            .collect::<Vec<_>>(),
    })))
}

/// `POST /admin/peer-sessions/:request_id/cancel` (2026-12-28): what
/// `trace_handlers::cancel` is for a Doctor's booking. Only for an accepted
/// session that has not ended and cannot take place: the Peer Navigator was
/// suspended or deleted, or the patient's account is off. The rule itself is in
/// the database (`fn_admin_cancel_peer_session`).
pub async fn admin_cancel_session(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(request_id): Path<Uuid>,
    Json(body): Json<crate::api::v1::trace_handlers::Cancel>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ManagePeerNavigators)?;
    let reason = body.checked_reason()?;
    let mut tx = state.begin_authed(&ctx).await?;
    let (outcome, patient, peer, patient_here, peer_here): (String, UserId, UserId, bool, bool) =
        sqlx::query_as("SELECT * FROM fn_admin_cancel_peer_session($1)")
            .bind(request_id)
            .fetch_optional(&mut *tx)
            .await?
            .ok_or_else(|| AppError::NotFound("Peer session not found.".into()))?;
    match outcome.as_str() {
        "CANCELLED" => {}
        "BOTH_CAN_ATTEND" => {
            return Err(AppError::Conflict(
                "Both people can still attend this session.".into(),
            ))
        }
        _ => {
            return Err(AppError::Conflict(
                "Only an accepted session that has not ended yet can be cancelled.".into(),
            ))
        }
    }
    let told = "PEER_SESSION_CANCELLED";
    notify_peer_event(&state, &mut tx, patient, told, request_id).await?;
    if peer_here {
        notify_peer_event(&state, &mut tx, peer, "PEER_REQUEST_CANCELLED", request_id).await?;
    }
    let email = queue_session_email(&state, &mut tx, patient, told, request_id).await?;
    AuditService::log_in_tx(
        &mut *tx,
        AuditLogEntry::new(
            Some(ctx.user_id),
            ctx.role,
            "ADMIN_CANCELLED_PEER_SESSION",
            "PEER_REQUEST",
            Some(request_id),
            "SUCCESS",
        )
        .with_reason(Some(reason))
        .with_before(json!({ "status": "ACCEPTED" }))
        .with_after(json!({
            "status": "CANCELLED",
            "peer_navigator_suspended": !peer_here,
            "patient_switched_off": !patient_here,
        })),
    )
    .await?;
    tx.commit().await?;
    send_queued_emails(&state, email.into_iter().collect());
    Ok(ok(json!({"request_id": request_id, "status": "CANCELLED"})))
}
