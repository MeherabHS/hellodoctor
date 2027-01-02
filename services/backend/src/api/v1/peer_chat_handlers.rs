// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Peer Navigator chat, Phase 3a (migration `20261222000006_peer_chat`).
//! Same message rules as doctor chat — 2,000 characters, `Idempotency-Key`
//! duplicate protection, the chat rate limit, image attachments compressed
//! and stored encrypted — but the conversation never locks. Both the patient
//! and the peer use these endpoints; row-level security limits every query
//! to the conversation's two parties.

use crate::abac::{self, Action};
use crate::api::v1::peer_handlers::require_active_peer;
use crate::auth_context::AuthContext;
use crate::domain::ids::UserId;
use crate::domain::models::UserRole;
use crate::error::AppError;
use crate::rate_limit;
use crate::repository::AppState;
use crate::services::document_storage_service::DocumentStorageService;
use crate::services::upload_security_service::UploadSecurityService;
use axum::{
    extract::{Path, Query, State},
    http::{HeaderMap, StatusCode},
    response::{IntoResponse, Response},
    Json,
};
use base64::{engine::general_purpose::STANDARD, Engine as _};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::json;
use sha2::{Digest, Sha256};
use uuid::Uuid;

fn ok<T: Serialize>(data: T) -> Json<serde_json::Value> {
    Json(json!({ "success": true, "data": data }))
}

/// The patient, or the Peer Navigator while their account is approved. Reading
/// needs it as much as writing: a chat holds what a patient told someone the
/// team trusted.
async fn require_party(state: &AppState, ctx: &AuthContext) -> Result<(), AppError> {
    abac::authorize(ctx, Action::AnyAuthenticated)?;
    if !matches!(ctx.role, UserRole::Patient | UserRole::Peer) {
        return Err(AppError::Forbidden(
            "Peer support chat is for the patient and their peer navigator.".into(),
        ));
    }
    require_active_peer(state, ctx).await
}

#[derive(Debug, Clone, Serialize, sqlx::FromRow)]
pub struct PeerChatSummary {
    pub id: Uuid,
    pub request_id: Uuid,
    /// Patient side: the peer's name. Peer side: "Amina O."
    pub counterpart_name: Option<String>,
    pub support_type: String,
    pub request_status: String,
    pub start_time: DateTime<Utc>,
    pub end_time: DateTime<Utc>,
    pub last_message_at: Option<DateTime<Utc>>,
    pub last_message: Option<String>,
    pub unread_count: i64,
    #[serde(skip)]
    pub call_ended: bool,
    #[sqlx(default)]
    pub call_closed: bool,
}

impl crate::repository::peer_repo::PeerCallWindow for PeerChatSummary {
    fn call_window(&self) -> (&str, DateTime<Utc>, bool) {
        (&self.request_status, self.end_time, self.call_ended)
    }
    fn set_call_closed(&mut self, closed: bool) {
        self.call_closed = closed;
    }
}

#[derive(Debug, Clone, sqlx::FromRow)]
struct PeerMessageRow {
    id: Uuid,
    conversation_id: Uuid,
    sender_id: UserId,
    content: String,
    attachment_object_key: Option<String>,
    attachment_mime: Option<String>,
    attachment_size: Option<i64>,
    attachment_hash: Option<String>,
    is_read: bool,
    sent_at: DateTime<Utc>,
    referral_id: Option<Uuid>,
}

const MESSAGE_COLUMNS: &str = "id, conversation_id, sender_id, content, attachment_object_key, \
    attachment_mime, attachment_size, attachment_hash, is_read, sent_at, referral_id";

/// Same public shape as doctor chat messages, so the Flutter chat screens can
/// render both.
fn public_message(m: &PeerMessageRow) -> serde_json::Value {
    public_message_with(m, None)
}

/// A message as both parties see it; a referral message also carries its
/// referral card (`referral`).
fn public_message_with(
    m: &PeerMessageRow,
    referral: Option<&serde_json::Value>,
) -> serde_json::Value {
    json!({
        "referral": referral,
        "id": m.id, "conversation_id": m.conversation_id, "sender_id": m.sender_id,
        "content": m.content, "is_read": m.is_read, "sent_at": m.sent_at,
        "attachment_id": m.attachment_object_key.as_ref().map(|_| m.id),
        "attachment": m.attachment_object_key.as_ref().map(|_| json!({
            "id": m.id, "display_name": "Image", "mime_type": m.attachment_mime,
            "size_bytes": m.attachment_size
        }))
    })
}

/// `GET /peer-chats` — the caller's peer conversations, most recent first.
pub async fn list(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    require_party(&state, &ctx).await?;
    let counterpart = if ctx.role == UserRole::Peer {
        "r.patient_display_name"
    } else {
        "p.full_name"
    };
    let mut tx = state.begin_authed(&ctx).await?;
    let mut rows = sqlx::query_as::<_, PeerChatSummary>(&format!(
        "SELECT c.id, c.request_id, {counterpart} AS counterpart_name, r.support_type, \
                r.status AS request_status, s.start_time, s.end_time, c.last_message_at, \
                (SELECT CASE WHEN m.content <> '' THEN left(m.content, 120) ELSE '[Image]' END \
                   FROM peer_messages m WHERE m.conversation_id = c.id \
                   ORDER BY m.sent_at DESC, m.id DESC LIMIT 1) AS last_message, \
                (SELECT count(*) FROM peer_messages m WHERE m.conversation_id = c.id \
                   AND NOT m.is_read AND m.sender_id <> $1) AS unread_count, \
                EXISTS (SELECT 1 FROM peer_call_sessions pc WHERE pc.request_id = r.id \
                   AND pc.status = 'ENDED') AS call_ended \
         FROM peer_conversations c \
         JOIN peer_requests r ON r.id = c.request_id \
         JOIN peer_slots s ON s.id = r.slot_id \
         LEFT JOIN peer_profiles p ON p.id = r.peer_id \
         ORDER BY COALESCE(c.last_message_at, c.created_at) DESC LIMIT 200"
    ))
    .bind(ctx.user_id)
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;
    crate::repository::peer_repo::mark_call_closed(
        &mut rows,
        state.config.agora_token_window_after_mins,
        chrono::Utc::now(),
    );
    Ok(ok(rows))
}

async fn find_conversation(
    tx: &mut sqlx::PgConnection,
    id: Uuid,
) -> Result<(UserId, UserId), AppError> {
    sqlx::query_as::<_, (UserId, UserId)>(
        "SELECT patient_user_id, peer_user_id FROM peer_conversations WHERE id = $1",
    )
    .bind(id)
    .fetch_optional(tx)
    .await?
    .ok_or_else(|| AppError::NotFound("Chat not found.".into()))
}

#[derive(Default, Deserialize)]
pub struct MessagePage {
    pub before_time: Option<DateTime<Utc>>,
    pub before_id: Option<Uuid>,
}

/// `GET /peer-chats/:id/messages` — up to 50 messages, oldest first; page
/// back with `before_time` and `before_id` from the oldest one shown.
pub async fn messages(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    Query(page): Query<MessagePage>,
) -> Result<impl IntoResponse, AppError> {
    require_party(&state, &ctx).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    find_conversation(&mut tx, id).await?;
    let mut rows = sqlx::query_as::<_, PeerMessageRow>(&format!(
        "SELECT {MESSAGE_COLUMNS} FROM peer_messages WHERE conversation_id = $1 \
         AND ($2::timestamptz IS NULL OR (sent_at, id) < ($2, COALESCE($3, '00000000-0000-0000-0000-000000000000'::uuid))) \
         ORDER BY sent_at DESC, id DESC LIMIT 50"
    ))
    .bind(id)
    .bind(page.before_time)
    .bind(page.before_id)
    .fetch_all(&mut *tx)
    .await?;
    let referral_ids: Vec<Uuid> = rows.iter().filter_map(|m| m.referral_id).collect();
    let cards = referral_cards(&mut tx, &referral_ids).await?;
    tx.commit().await?;
    rows.reverse();
    Ok(ok(rows
        .iter()
        .map(|m| public_message_with(m, m.referral_id.and_then(|r| cards.get(&r))))
        .collect::<Vec<_>>()))
}

/// How soon the Peer Navigator recommends seeing the doctor (product owner
/// board: "Recommended: Within 7 days").
const REFERRAL_RECOMMENDED_DAYS: i64 = 7;

#[derive(sqlx::FromRow)]
struct ReferralCardRow {
    id: Uuid,
    doctor_id: Uuid,
    reason: String,
    created_at: DateTime<Utc>,
    doctor_name: String,
    primary_specialty: String,
    profile_picture_updated_at: Option<DateTime<Utc>>,
    peer_name: Option<String>,
}

/// The referral cards for `ids`, as both chat parties see them: the referred
/// doctor's public directory details, the reason the peer wrote, and who
/// referred. Read under the caller's RLS (only the two parties see a row).
async fn referral_cards(
    tx: &mut sqlx::PgConnection,
    ids: &[Uuid],
) -> Result<std::collections::HashMap<Uuid, serde_json::Value>, AppError> {
    if ids.is_empty() {
        return Ok(Default::default());
    }
    let rows: Vec<ReferralCardRow> = sqlx::query_as(
        "SELECT f.id, f.doctor_id, f.reason, f.created_at, d.full_name AS doctor_name, \
                d.primary_specialty, \
                d.profile_picture_updated_at, p.full_name AS peer_name \
         FROM peer_referrals f \
         JOIN LATERAL (SELECT * FROM doctor_public_directory x \
                        WHERE x.id = f.doctor_id LIMIT 1) d ON true \
         LEFT JOIN peer_profiles p ON p.id = f.peer_id \
         WHERE f.id = ANY($1)",
    )
    .bind(ids)
    .fetch_all(&mut *tx)
    .await?;
    Ok(rows
        .into_iter()
        .map(|r| {
            (
                r.id,
                json!({
                    "id": r.id,
                    "doctor_id": r.doctor_id,
                    "doctor_name": r.doctor_name,
                    "doctor_specialty": r.primary_specialty,
                    "doctor_has_photo": r.profile_picture_updated_at.is_some(),
                    "doctor_photo_updated_at": r.profile_picture_updated_at,
                    "reason": r.reason,
                    "peer_name": r.peer_name,
                    "recommended_within_days": REFERRAL_RECOMMENDED_DAYS,
                    "created_at": r.created_at,
                }),
            )
        })
        .collect())
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SendReferral {
    pub doctor_id: Uuid,
    pub reason: String,
}

/// `POST /peer-chats/:id/referrals` — the Peer Navigator refers the patient
/// to a doctor from the chat (product owner boards, 2026-12-04). Only the
/// chat's own peer, for an accepted or completed session, to a verified
/// active doctor, once per doctor per session. The referral is a chat
/// message both sides see as a card; the patient is notified once (a
/// referral notice, not a generic "new message").
pub async fn refer(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    Json(body): Json<SendReferral>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PeerSelf)?;
    require_active_peer(&state, &ctx).await?;
    crate::rate_limit::check_chat_message_limit(&state, &ctx.user_id.to_string()).await?;
    let reason =
        crate::domain::validation::validate_text_field(&body.reason, "Referral reason", 250)?;
    if reason.chars().count() < 10 {
        return Err(AppError::Validation(
            "Write a short reason for the referral (at least 10 characters).".into(),
        ));
    }
    let review = crate::services::play_review::is_review_user(&state, ctx.user_id).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    let (request_id, patient, peer, status): (Uuid, UserId, UserId, String) = sqlx::query_as(
        "SELECT r.id, c.patient_user_id, c.peer_user_id, r.status \
         FROM peer_conversations c JOIN peer_requests r ON r.id = c.request_id WHERE c.id = $1",
    )
    .bind(id)
    .fetch_optional(&mut *tx)
    .await?
    .ok_or_else(|| AppError::NotFound("Chat not found.".into()))?;
    if peer != ctx.user_id {
        return Err(AppError::NotFound("Chat not found.".into()));
    }
    if !matches!(status.as_str(), "ACCEPTED" | "COMPLETED") {
        return Err(AppError::Conflict(
            "Only an accepted or completed session can be referred.".into(),
        ));
    }
    let doctor_name: String = sqlx::query_scalar(
        "SELECT full_name FROM doctor_public_directory \
         WHERE id = $1 AND professional_verification_status = 'VERIFIED' AND account_active \
           AND review_account = $2",
    )
    .bind(body.doctor_id)
    .bind(review)
    .fetch_optional(&mut *tx)
    .await?
    .ok_or_else(|| AppError::NotFound("Doctor not found.".into()))?;
    let referral_id: Option<Uuid> = sqlx::query_scalar(
        "INSERT INTO peer_referrals (request_id, peer_id, peer_user_id, patient_id, patient_user_id, doctor_id, reason) \
         SELECT r.id, r.peer_id, r.peer_user_id, r.patient_id, r.patient_user_id, $2, $3 \
         FROM peer_requests r WHERE r.id = $1 \
         ON CONFLICT (request_id, doctor_id) DO NOTHING RETURNING id",
    )
    .bind(request_id)
    .bind(body.doctor_id)
    .bind(&reason)
    .fetch_optional(&mut *tx)
    .await?;
    let referral_id = referral_id.ok_or_else(|| {
        AppError::Conflict("You already referred them to this doctor in this session.".into())
    })?;
    let row = sqlx::query_as::<_, PeerMessageRow>(&format!(
        "INSERT INTO peer_messages (conversation_id, sender_id, content, referral_id) \
         VALUES ($1,$2,$3,$4) RETURNING {MESSAGE_COLUMNS}"
    ))
    .bind(id)
    .bind(ctx.user_id)
    .bind(format!("Doctor referral: {doctor_name}"))
    .bind(referral_id)
    .fetch_one(&mut *tx)
    .await?;
    sqlx::query("UPDATE peer_conversations SET last_message_at = $2 WHERE id = $1")
        .bind(id)
        .bind(row.sent_at)
        .execute(&mut *tx)
        .await?;
    let sw = crate::services::NotificationService::user_language(&state.system_db, patient)
        .await
        .unwrap_or_else(|_| "en".into())
        == "sw";
    let (title, body_text) = crate::services::NotificationService::render(
        &mut *tx,
        "peer_referral",
        if sw { "sw" } else { "en" },
        &[],
        if sw {
            "Umepewa rufaa kwa daktari"
        } else {
            "You've been referred to a doctor"
        },
        if sw {
            "Mwelekezi rika wako amekupa rufaa kwa daktari. Fungua mazungumzo uone rufaa na uweke miadi."
        } else {
            "Your peer navigator referred you to a doctor. Open the chat to see the referral and book a consultation."
        },
    )
    .await?;
    crate::repository::notification_repo::insert_if_new(
        &mut *tx,
        Uuid::new_v4(),
        patient,
        "PEER_REFERRAL",
        &title,
        &body_text,
        Some("PEER_CHAT"),
        Some(id),
        None,
        &format!("peer-referral:{referral_id}"),
        None,
    )
    .await?;
    let cards = referral_cards(&mut tx, &[referral_id]).await?;
    tx.commit().await?;
    Ok((
        StatusCode::CREATED,
        ok(public_message_with(&row, cards.get(&referral_id))),
    ))
}

#[derive(Deserialize)]
pub struct SendPeerMessage {
    pub content: String,
}

fn message_key(headers: &HeaderMap) -> Result<Option<String>, AppError> {
    let key = headers.get("Idempotency-Key").and_then(|v| v.to_str().ok());
    if key.is_some_and(|k| k.is_empty() || k.len() > 128) {
        return Err(AppError::Validation("Invalid message request key.".into()));
    }
    Ok(key.map(|k| hex::encode(Sha256::digest(k.as_bytes()))))
}

/// Inserts a message (or replays the same keyed one), bumps the
/// conversation and notifies the other party without message content.
async fn store_message(
    state: &AppState,
    ctx: &AuthContext,
    conversation_id: Uuid,
    content: &str,
    attachment: Option<(&str, &str, i64, &str)>,
    key_hash: Option<&str>,
    message_id: Uuid,
) -> Result<PeerMessageRow, AppError> {
    let mut tx = state.begin_authed(ctx).await?;
    let (patient, peer) = find_conversation(&mut tx, conversation_id).await?;
    sqlx::query("SELECT pg_advisory_xact_lock(hashtextextended($1,0))")
        .bind(format!("peer-chat-send:{conversation_id}"))
        .execute(&mut *tx)
        .await?;
    if let Some(hash) = key_hash {
        let existing = sqlx::query_as::<_, PeerMessageRow>(&format!(
            "SELECT {MESSAGE_COLUMNS} FROM peer_messages \
             WHERE conversation_id = $1 AND sender_id = $2 AND idempotency_key_hash = $3"
        ))
        .bind(conversation_id)
        .bind(ctx.user_id)
        .bind(hash)
        .fetch_optional(&mut *tx)
        .await?;
        if let Some(existing) = existing {
            if existing.content != content {
                return Err(AppError::Conflict(
                    "This message key was used for different content.".into(),
                ));
            }
            tx.commit().await?;
            return Ok(existing);
        }
    }
    let (key, mime, size, hash) = match attachment {
        Some((k, m, s, h)) => (Some(k), Some(m), Some(s), Some(h)),
        None => (None, None, None, None),
    };
    let row = sqlx::query_as::<_, PeerMessageRow>(&format!(
        "INSERT INTO peer_messages (id, conversation_id, sender_id, content, attachment_object_key, \
         attachment_mime, attachment_size, attachment_hash, idempotency_key_hash) \
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9) RETURNING {MESSAGE_COLUMNS}"
    ))
    .bind(message_id)
    .bind(conversation_id)
    .bind(ctx.user_id)
    .bind(content)
    .bind(key)
    .bind(mime)
    .bind(size)
    .bind(hash)
    .bind(key_hash)
    .fetch_one(&mut *tx)
    .await?;
    sqlx::query("UPDATE peer_conversations SET last_message_at = $2 WHERE id = $1")
        .bind(conversation_id)
        .bind(row.sent_at)
        .execute(&mut *tx)
        .await?;
    let recipient = if ctx.user_id == patient {
        peer
    } else {
        patient
    };
    let language = crate::services::NotificationService::user_language(&state.system_db, recipient)
        .await
        .unwrap_or_else(|_| "en".into());
    let sw = language == "sw";
    let (title, body) = crate::services::NotificationService::render(
        &mut *tx,
        "new_peer_chat_message",
        if sw { "sw" } else { "en" },
        &[],
        if sw { "Ujumbe mpya" } else { "New message" },
        if sw {
            "Una ujumbe mpya kwenye mazungumzo ya msaada rika."
        } else {
            "You have a new message in your peer support chat."
        },
    )
    .await?;
    crate::repository::notification_repo::insert_if_new(
        &mut *tx,
        Uuid::new_v4(),
        recipient,
        "NEW_CHAT_MESSAGE",
        &title,
        &body,
        Some("PEER_CHAT"),
        Some(conversation_id),
        None,
        &format!("peer-chat-message:{}", row.id),
        None,
    )
    .await?;
    tx.commit().await?;
    Ok(row)
}

/// `POST /peer-chats/:id/messages` — never locked; only the two parties.
pub async fn send(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    headers: HeaderMap,
    Json(body): Json<SendPeerMessage>,
) -> Result<impl IntoResponse, AppError> {
    require_party(&state, &ctx).await?;
    crate::rate_limit::check_chat_message_limit(&state, &ctx.user_id.to_string()).await?;
    let content = crate::domain::validation::validate_text_field(&body.content, "Message", 2000)?;
    if content.is_empty() {
        return Err(AppError::Validation("Message must not be empty.".into()));
    }
    let key = message_key(&headers)?;
    let row = store_message(
        &state,
        &ctx,
        id,
        &content,
        None,
        key.as_deref(),
        Uuid::new_v4(),
    )
    .await?;
    Ok((StatusCode::CREATED, ok(public_message(&row))))
}

#[derive(Deserialize)]
pub struct PeerImage {
    pub mime_type: String,
    pub base64_content: String,
}

/// `POST /peer-chats/:id/attachments` — one image, compressed and stored
/// encrypted exactly like doctor chat images.
pub async fn upload_image(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    headers: HeaderMap,
    Json(body): Json<PeerImage>,
) -> Result<impl IntoResponse, AppError> {
    require_party(&state, &ctx).await?;
    // Checked before anything is stored: an invalid key used to leave the
    // stored photo behind (bug audit backend 13).
    let key = message_key(&headers)?;
    // Photos only: no PDFs or other files between a patient and a peer.
    if !matches!(body.mime_type.as_str(), "image/jpeg" | "image/png") {
        return Err(AppError::UnprocessableEntity(
            "Select a JPEG or PNG photo.".into(),
        ));
    }
    if body.base64_content.len() > 14 * 1024 * 1024 {
        return Err(AppError::PayloadTooLarge(
            "The selected photo exceeds the upload limit.".into(),
        ));
    }
    crate::rate_limit::check_upload_limit(&state.redis, &ctx.user_id.to_string()).await?;
    // Held for the whole upload: bounds how many of this account's uploads run
    // at once, as intake and prescription uploads do (bug audit backend 10).
    let _upload_concurrency_guard =
        rate_limit::acquire_upload_concurrency(&state.redis, &ctx.user_id.to_string(), 2).await?;
    {
        let mut tx = state.begin_authed(&ctx).await?;
        find_conversation(&mut tx, id).await?;
        tx.commit().await?;
    }
    let raw = STANDARD
        .decode(
            body.base64_content
                .split(',')
                .next_back()
                .unwrap_or(&body.base64_content),
        )
        .map_err(|_| AppError::UnprocessableEntity("Image content is not valid base64.".into()))?;
    let sanitized = UploadSecurityService::sanitize_async(raw, body.mime_type).await?;
    let mime = UploadSecurityService::stored_type(&sanitized);
    let hash = hex::encode(Sha256::digest(&sanitized));
    let message_id = Uuid::new_v4();
    let object_key = format!("peer-chat/{id}/{message_id}");
    DocumentStorageService::put(&state, &object_key, &sanitized).await?;
    match store_message(
        &state,
        &ctx,
        id,
        "",
        Some((&object_key, mime, sanitized.len() as i64, &hash)),
        key.as_deref(),
        message_id,
    )
    .await
    {
        Ok(row) => {
            if row.id != message_id {
                // A replayed key returned the earlier message; drop this copy.
                DocumentStorageService::delete(&state, &object_key).await;
            }
            Ok((StatusCode::CREATED, ok(public_message(&row))))
        }
        Err(error) => {
            let keys = [object_key.as_str()];
            DocumentStorageService::discard_after_failure(&state, &keys, &error).await;
            Err(error)
        }
    }
}

/// `GET /peer-chats/:id/messages/:message_id/attachment` — the image bytes,
/// never cached.
pub async fn view_image(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path((id, message_id)): Path<(Uuid, Uuid)>,
) -> Result<Response, AppError> {
    require_party(&state, &ctx).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    find_conversation(&mut tx, id).await?;
    let message = sqlx::query_as::<_, PeerMessageRow>(&format!(
        "SELECT {MESSAGE_COLUMNS} FROM peer_messages WHERE conversation_id = $1 AND id = $2"
    ))
    .bind(id)
    .bind(message_id)
    .fetch_optional(&mut *tx)
    .await?
    .ok_or_else(|| AppError::NotFound("Image not found.".into()))?;
    tx.commit().await?;
    let (Some(key), Some(hash)) = (message.attachment_object_key, message.attachment_hash) else {
        return Err(AppError::NotFound("Image not found.".into()));
    };
    let bytes = DocumentStorageService::get(&state, &key, &hash).await?;
    Ok((
        [
            ("Cache-Control", "no-store, private"),
            ("Pragma", "no-cache"),
            ("X-Content-Type-Options", "nosniff"),
        ],
        Json(json!({"success": true, "data": {
            "mime_type": message.attachment_mime, "base64_content": STANDARD.encode(bytes)
        }})),
    )
        .into_response())
}

/// `POST /peer-chats/:id/read` — marks the other party's messages read.
pub async fn mark_read(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    require_party(&state, &ctx).await?;
    let mut tx = state.begin_authed(&ctx).await?;
    find_conversation(&mut tx, id).await?;
    let updated = sqlx::query(
        "UPDATE peer_messages SET is_read = true \
         WHERE conversation_id = $1 AND sender_id <> $2 AND NOT is_read",
    )
    .bind(id)
    .bind(ctx.user_id)
    .execute(&mut *tx)
    .await?
    .rows_affected();
    tx.commit().await?;
    Ok(ok(json!({ "marked_read": updated })))
}

/// `GET /peer-requests/:id/call` — whether the caller can join the support
/// call now (same join window as doctor video), and the room's state.
pub async fn call_state(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    require_party(&state, &ctx).await?;
    let call = crate::services::peer_call_service::PeerCallService::state(&state, &ctx, id).await?;
    Ok(ok(call))
}

/// `POST /peer-requests/:id/rtc-token` — an Agora token for the support
/// call (voice or video), only inside the join window.
pub async fn call_token(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    require_party(&state, &ctx).await?;
    let token =
        crate::services::peer_call_service::PeerCallService::mint_token(&state, &ctx, id).await?;
    // Same response shape as the doctor consultation token.
    Ok(ok(json!({
        "channel_name": token.channel_name,
        "token": token.token,
        "uid": token.uid,
        "app_id": token.app_id,
        "expires_in": token.expires_in
    })))
}
