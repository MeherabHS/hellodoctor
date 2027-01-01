// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Open health questions, on two channels with the same rules: verified
//! doctors answer DOCTOR questions and approved Peer Navigators answer PEER
//! questions (product owner, 2026-12-24). A question keeps the channel it was
//! asked on and takes one answer. The database refuses an answer from the
//! other kind of author (migration `20261224000002_peer_open_questions`).

use crate::auth_context::AuthContext;
use crate::domain::validation::validate_published_text;
use crate::error::AppError;
use crate::repository::AppState;
use crate::services::play_review;
use chrono::{DateTime, Utc};
use serde::Deserialize;
use serde_json::{json, Value};
use sqlx::Row;
use uuid::Uuid;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "UPPERCASE")]
pub enum QnaChannel {
    /// Also what every app version from before the PEER channel asks for.
    #[default]
    Doctor,
    Peer,
}

impl QnaChannel {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Doctor => "DOCTOR",
            Self::Peer => "PEER",
        }
    }
}

/// Questions of one channel for the people who answer it: the waiting ones
/// first, then newest first. Newer answered questions used to push a waiting
/// one off the page (edge cases 2027-01-01, EC-10).
/// `status` is ALL, OPEN (default) or ANSWERED. A Peer Navigator gets their
/// own name on their own answers and no name on another's
/// (`peer_profiles_read`).
pub async fn list_for_answering(
    state: &AppState,
    ctx: &AuthContext,
    channel: QnaChannel,
    status: Option<String>,
    limit: i64,
    offset: i64,
) -> Result<Vec<Value>, AppError> {
    let status = status.unwrap_or_else(|| "OPEN".into()).to_uppercase();
    if !matches!(status.as_str(), "ALL" | "OPEN" | "ANSWERED") {
        return Err(AppError::Validation(
            "Question status must be ALL, OPEN or ANSWERED.".into(),
        ));
    }
    // Only questions from the caller's own group (services::play_review).
    let review = play_review::is_review_user(state, ctx.user_id).await?;
    let mut tx = state.begin_authed(ctx).await?;
    let rows = sqlx::query(
        "SELECT q.id, q.question_text, q.category, q.status, q.created_at, q.updated_at, \
                a.answer_text, a.created_at AS answered_at, \
                COALESCE(d.full_name, p.full_name) AS answered_by \
         FROM health_questions q \
         LEFT JOIN health_answers a ON a.question_id = q.id \
         LEFT JOIN doctor_public_directory d ON d.id = a.doctor_id \
         LEFT JOIN peer_profiles p ON p.id = a.peer_id \
         WHERE (($3 = 'ALL' AND q.status IN ('OPEN','ANSWERED')) OR q.status = $3) \
           AND q.review_cohort = $4 AND q.channel = $5 \
         ORDER BY (q.status = 'OPEN') DESC, q.created_at DESC, q.id LIMIT $1 OFFSET $2",
    )
    .bind(limit)
    .bind(offset)
    .bind(status)
    .bind(review)
    .bind(channel.as_str())
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;
    let answered_by = match channel {
        QnaChannel::Doctor => "answering_doctor",
        QnaChannel::Peer => "answering_peer",
    };
    Ok(rows
        .into_iter()
        .map(|r| {
            json!({
                "id": r.get::<Uuid, _>("id"),
                "question_text": r.get::<String, _>("question_text"),
                "category": r.get::<Option<String>, _>("category"),
                "status": r.get::<String, _>("status"),
                "created_at": r.get::<DateTime<Utc>, _>("created_at"),
                "updated_at": r.get::<DateTime<Utc>, _>("updated_at"),
                "answer_text": r.get::<Option<String>, _>("answer_text"),
                "answered_at": r.get::<Option<DateTime<Utc>>, _>("answered_at"),
                answered_by: r.get::<Option<String>, _>("answered_by"),
            })
        })
        .collect())
}

/// Publishes the one answer to an open question of `channel`. `author` is the
/// caller's own profile on that channel: a verified doctor's or an approved
/// Peer Navigator's, which the caller has checked and the row policies check
/// again.
pub async fn answer(
    state: &AppState,
    ctx: &AuthContext,
    channel: QnaChannel,
    author: Uuid,
    question_id: Uuid,
    answer_text: &str,
) -> Result<Value, AppError> {
    let text = validate_published_text(answer_text, "Your answer", 4000)?;
    let (doctor_id, peer_id) = match channel {
        QnaChannel::Doctor => (Some(author), None),
        QnaChannel::Peer => (None, Some(author)),
    };
    let review = play_review::is_review_user(state, ctx.user_id).await?;
    let now = Utc::now();
    let mut tx = state.begin_authed(ctx).await?;
    let inserted = sqlx::query(
        "INSERT INTO health_answers (id, question_id, doctor_id, peer_id, answer_text, created_at, updated_at) \
         SELECT $1, id, $2, $3, $4, $5, $5 FROM health_questions \
         WHERE id = $6 AND status = 'OPEN' AND channel = $7 AND review_cohort = $8 \
         ON CONFLICT (question_id) DO NOTHING",
    )
    .bind(Uuid::new_v4())
    .bind(doctor_id)
    .bind(peer_id)
    .bind(text)
    .bind(now)
    .bind(question_id)
    .bind(channel.as_str())
    .bind(review)
    .execute(&mut *tx)
    .await?;
    if inserted.rows_affected() != 1 {
        return Err(AppError::Conflict(
            "Question is unavailable or already answered.".into(),
        ));
    }
    let closed = sqlx::query(
        "UPDATE health_questions SET status = 'ANSWERED', updated_at = $2 WHERE id = $1 AND status = 'OPEN'",
    )
    .bind(question_id)
    .bind(now)
    .execute(&mut *tx)
    .await?;
    // An answer on a question that still reads OPEN must never be saved.
    if closed.rows_affected() != 1 {
        return Err(AppError::internal(
            "The answered question could not be closed.".into(),
        ));
    }
    tx.commit().await?;
    Ok(json!({ "question_id": question_id, "status": "ANSWERED" }))
}
