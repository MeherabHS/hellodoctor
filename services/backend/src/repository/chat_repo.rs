// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::domain::{
    ids::{DoctorProfileId, PatientProfileId, UserId},
    models::{ChatConversation, ChatMessage},
};
use sqlx::PgExecutor;
use uuid::Uuid;

pub async fn insert_conversation<'e, E: PgExecutor<'e>>(
    executor: E,
    conv: &ChatConversation,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO chat_conversations (id, appointment_id, patient_id, doctor_id, expires_at, is_locked, created_at) VALUES ($1,$2,$3,$4,$5,$6,$7) ON CONFLICT (appointment_id) DO NOTHING",
    )
    .bind(conv.id)
    .bind(conv.appointment_id)
    .bind(conv.patient_id)
    .bind(conv.doctor_id)
    .bind(conv.expires_at)
    .bind(conv.is_locked)
    .bind(conv.created_at)
    .execute(executor)
    .await?;
    Ok(())
}

pub async fn find_conversation<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
) -> Result<Option<ChatConversation>, sqlx::Error> {
    sqlx::query_as::<_, ChatConversation>(
        "SELECT id, appointment_id, patient_id, doctor_id, expires_at, is_locked, created_at FROM chat_conversations WHERE id = $1",
    )
    .bind(id)
    .fetch_optional(executor)
    .await
}

pub async fn find_conversation_by_appointment<'e, E: PgExecutor<'e>>(
    executor: E,
    appointment_id: Uuid,
) -> Result<Option<ChatConversation>, sqlx::Error> {
    sqlx::query_as::<_, ChatConversation>(
        "SELECT id, appointment_id, patient_id, doctor_id, expires_at, is_locked, created_at FROM chat_conversations WHERE appointment_id = $1",
    )
    .bind(appointment_id)
    .fetch_optional(executor)
    .await
}

pub async fn lock_conversation<'e, E: PgExecutor<'e>>(
    executor: E,
    id: Uuid,
) -> Result<(), sqlx::Error> {
    sqlx::query("UPDATE chat_conversations SET is_locked = TRUE WHERE id = $1")
        .bind(id)
        .execute(executor)
        .await?;
    Ok(())
}

pub async fn insert_message<'e, E: PgExecutor<'e>>(
    executor: E,
    msg: &ChatMessage,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO chat_messages (id, conversation_id, sender_id, content, attachment_bucket, attachment_object_key, attachment_mime, attachment_size, attachment_hash, is_read, sent_at) \
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)",
    )
    .bind(msg.id)
    .bind(msg.conversation_id)
    .bind(msg.sender_id)
    .bind(&msg.content)
    .bind(&msg.attachment_bucket)
    .bind(&msg.attachment_object_key)
    .bind(&msg.attachment_mime)
    .bind(msg.attachment_size)
    .bind(&msg.attachment_hash)
    .bind(msg.is_read)
    .bind(msg.sent_at)
    .execute(executor)
    .await?;
    Ok(())
}

pub async fn list_messages<'e, E: PgExecutor<'e>>(
    executor: E,
    conversation_id: Uuid,
    before: Option<(chrono::DateTime<chrono::Utc>, Uuid)>,
    after: Option<(chrono::DateTime<chrono::Utc>, Uuid)>,
) -> Result<Vec<ChatMessage>, sqlx::Error> {
    let (before_time, before_id) = before.map_or((None, None), |(t, id)| (Some(t), Some(id)));
    let (after_time, after_id) = after.map_or((None, None), |(t, id)| (Some(t), Some(id)));
    // Ordering direction is a server-chosen constant; all cursor values are bound.
    let direction = if after_time.is_some() { "ASC" } else { "DESC" };
    sqlx::query_as::<_,ChatMessage>(&format!("SELECT id,conversation_id,sender_id,content,attachment_bucket,attachment_object_key,attachment_mime,attachment_size,attachment_hash,is_read,sent_at FROM chat_messages WHERE conversation_id=$1 AND ($2::timestamptz IS NULL OR (sent_at,id)<($2,$3)) AND ($4::timestamptz IS NULL OR (sent_at,id)>($4,$5)) ORDER BY sent_at {direction},id {direction} LIMIT 50"))
        .bind(conversation_id).bind(before_time).bind(before_id).bind(after_time).bind(after_id).fetch_all(executor).await
}

/// Whose conversations [`unread_by_conversation`] looks through.
pub enum ChatOwner {
    Doctor(DoctorProfileId),
    Patient(PatientProfileId),
}

/// The owner's conversations that hold messages `reader` has not read, as
/// (conversation, appointment, number of messages). A message counts when
/// somebody else sent it after the reader's own marker.
///
/// `last_message_at` leaves out every conversation that is read to its end
/// before `chat_messages` is touched: that table's row-level security is
/// checked per message (see `doctor_handlers::list_own_chats`). Conversations
/// quiet for 30 days are left out too, so an old one nobody will open again
/// neither costs a scan nor keeps a number on screen for good.
pub async fn unread_by_conversation<'e, E: PgExecutor<'e>>(
    executor: E,
    reader: UserId,
    owner: ChatOwner,
) -> Result<Vec<(Uuid, Uuid, i64)>, sqlx::Error> {
    // A patient's conversations are found through their appointments, which
    // have an index for it. Both texts are constants; every value is bound.
    let (mine, owner): (&str, Uuid) = match owner {
        ChatOwner::Doctor(id) => ("c.doctor_id = $2", id.into()),
        ChatOwner::Patient(id) => (
            "c.appointment_id IN (SELECT a.id FROM appointments a WHERE a.patient_id = $2)",
            id.into(),
        ),
    };
    sqlx::query_as(&format!(
        "SELECT c.id, c.appointment_id, count(*) \
         FROM chat_conversations c \
         LEFT JOIN chat_read_markers r ON r.conversation_id = c.id AND r.user_id = $1 \
         JOIN chat_messages m ON m.conversation_id = c.id AND m.sender_id <> $1 \
              AND m.sent_at > COALESCE(r.last_read_at, '-infinity'::timestamptz) \
         WHERE {mine} \
           AND c.last_message_at > clock_timestamp() - interval '30 days' \
           AND c.last_message_at > COALESCE(r.last_read_at, '-infinity'::timestamptz) \
         GROUP BY c.id, c.appointment_id"
    ))
    .bind(reader)
    .bind(owner)
    .fetch_all(executor)
    .await
}

pub async fn find_message<'e, E: PgExecutor<'e>>(
    executor: E,
    conversation_id: Uuid,
    id: Uuid,
) -> Result<Option<ChatMessage>, sqlx::Error> {
    sqlx::query_as::<_,ChatMessage>("SELECT id, conversation_id, sender_id, content, attachment_bucket, attachment_object_key, attachment_mime, attachment_size, attachment_hash, is_read, sent_at FROM chat_messages WHERE conversation_id=$1 AND id=$2")
        .bind(conversation_id).bind(id).fetch_optional(executor).await
}
