// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use serde_json::Value;
use sqlx::PgExecutor;
use uuid::Uuid;

// Do not serialize media storage keys, hashes or private user identifiers into the Patient projection.
pub const ADMIN_SELECT: &str = "SELECT to_jsonb(a) || jsonb_build_object('author_name','AfyaMkononi Editorial','category_name_en',c.name_en,'category_name_sw',c.name_sw,'requires_independent_review',false,'can_approve',a.status='PENDING_REVIEW' AND current_setting('app.current_role',true)='ADMIN','approval_block_reason',NULL::text) FROM admin_articles a JOIN article_categories c ON c.id=a.category_id";
pub async fn find<'e, E: PgExecutor<'e>>(db: E, id: Uuid) -> Result<Option<Value>, sqlx::Error> {
    sqlx::query_scalar(&format!("{ADMIN_SELECT} WHERE a.id=$1"))
        .bind(id)
        .fetch_optional(db)
        .await
}

// Same timestamp/id ordering and single limit/offset over the combined feed.
// Doctor projection keeps every existing field and adds only type/format metadata.
const FEED: &str = "SELECT to_jsonb(d) || jsonb_build_object('article_type','DOCTOR','content_format','plain') AS article, COALESCE(d.published_at,d.created_at) AS sort_at,d.id FROM (SELECT a.id,a.author_id,p.full_name AS author_name,p.primary_specialty AS specialty,a.title,a.summary,a.body,a.references_list,a.status,a.version,a.created_at,a.updated_at,a.published_at,a.topic_key,a.title_sw,a.summary_sw,a.body_sw,a.cover_image_id,CASE WHEN a.cover_image_id IS NOT NULL THEN '/articles/'||a.id::text||'/cover' END AS cover_url FROM doctor_articles a JOIN doctor_public_directory p ON p.id=a.author_id WHERE a.status='PUBLISHED') d UNION ALL SELECT jsonb_build_object('id',a.id,'author_id',a.author_id,'author_name','AfyaMkononi Editorial','specialty','Editorial','title',a.title_en,'summary',left(a.body_en,300),'body',a.body_en,'title_sw',a.title_sw,'body_sw',a.body_sw,'references_list','[]'::jsonb,'status',a.status,'version',a.version,'created_at',a.created_at,'updated_at',a.updated_at,'published_at',a.published_at,'article_type','ADMIN','content_format','markdown','category_id',c.id,'category_name_en',c.name_en,'category_name_sw',c.name_sw,'topic_key',c.topic_key,'video_url',a.video_url,'standalone_quiz',a.standalone_quiz,'featured',a.featured,'tags',a.tags,'cover_image_id',a.cover_image_id,'quiz',COALESCE((SELECT to_jsonb(qp)-'article_id'-'article_content_version' FROM article_quiz_publications qp WHERE qp.article_id=a.id AND qp.article_content_version=a.content_version),jsonb_build_object('schema_version',1,'included',false,'question_count',0,'revision_id',NULL)),'cover_url',CASE WHEN a.cover_image_id IS NOT NULL THEN '/articles/'||a.id::text||'/cover' END),a.published_at,a.id FROM admin_articles a JOIN article_categories c ON c.id=a.category_id WHERE a.status='PUBLISHED' AND a.approved_version=a.content_version";
pub async fn feed<'e, E: PgExecutor<'e>>(
    db: E,
    limit: i64,
    offset: i64,
) -> Result<Vec<Value>, sqlx::Error> {
    sqlx::query_scalar(&format!(
        "SELECT article FROM ({FEED}) f ORDER BY sort_at DESC,id LIMIT $1 OFFSET $2"
    ))
    .bind(limit)
    .bind(offset)
    .fetch_all(db)
    .await
}
pub async fn published<'e, E: PgExecutor<'e>>(
    db: E,
    id: Uuid,
) -> Result<Option<Value>, sqlx::Error> {
    sqlx::query_scalar(&format!("SELECT article FROM ({FEED}) f WHERE id=$1"))
        .bind(id)
        .fetch_optional(db)
        .await
}

/// Which published entries a feed request wants.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FeedKind {
    /// Written articles (Doctor and Admin), never videos or standalone quizzes.
    Article,
    /// Admin entries with a YouTube link.
    Video,
    /// Standalone quizzes whose quiz is published.
    Quiz,
}
impl FeedKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Article => "article",
            Self::Video => "video",
            Self::Quiz => "quiz",
        }
    }
}

#[derive(sqlx::FromRow)]
pub struct PublishedFeedRow {
    pub article: Value,
    pub sort_at: chrono::DateTime<chrono::Utc>,
    pub id: Uuid,
}

/// Search only the existing RLS-filtered published projection. Cursor ordering
/// exactly matches the legacy feed (timestamp DESC, UUID ASC); offset clients
/// retain their existing contract. Bound parameters implement literal substring
/// search, including '%'/'_', with whole-article English fallback for SW.
#[allow(clippy::too_many_arguments)]
pub async fn published_page<'e, E: PgExecutor<'e>>(
    db: E,
    limit: i64,
    offset: i64,
    search: &str,
    language: &str,
    before_time: Option<chrono::DateTime<chrono::Utc>>,
    before_id: Option<Uuid>,
    topic: Option<&str>,
    kind: FeedKind,
) -> Result<Vec<PublishedFeedRow>, sqlx::Error> {
    // `videos` selects Admin entries that carry a YouTube link; otherwise only
    // written articles (Doctor articles never carry one). `topic` keeps Admin
    // entries whose category is linked to that topic key and Doctor articles
    // tagged with it (Doctor Web redesign, 2026-11-14).
    sqlx::query_as(&format!(
        "SELECT article,sort_at,id FROM ({FEED}) f \
         WHERE ($5::timestamptz IS NULL OR sort_at<$5 OR sort_at=$5 AND id>$6) \
           AND ($7::text IS NULL OR article->>'topic_key'=$7) \
           AND CASE $8 \
             WHEN 'video' THEN (article->>'video_url') IS NOT NULL \
             WHEN 'quiz' THEN COALESCE((article->>'standalone_quiz')::boolean,false) \
               AND COALESCE((article->'quiz'->>'included')::boolean,false) \
             ELSE (article->>'video_url') IS NULL \
               AND NOT COALESCE((article->>'standalone_quiz')::boolean,false) END \
           AND ($3='' OR strpos(lower(CASE \
             WHEN $4='sw' \
               AND btrim(COALESCE(article->>'title_sw',''))<>'' \
               AND btrim(COALESCE(article->>'body_sw',''))<>'' \
             THEN concat_ws(' ',article->>'title_sw',article->>'body_sw') \
             ELSE concat_ws(' ',article->>'title',article->>'summary',article->>'body') END),lower($3))>0) \
         ORDER BY sort_at DESC,id LIMIT $1 OFFSET $2"
    )).bind(limit).bind(offset).bind(search).bind(language).bind(before_time).bind(before_id).bind(topic).bind(kind.as_str()).fetch_all(db).await
}
