// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::abac::{self, Action};
use crate::api::middleware::idempotency::Idempotency;
use crate::auth_context::AuthContext;
use crate::domain::ids::UserId;
use crate::domain::models::UserRole;
use crate::error::AppError;
use crate::rate_limit;
use crate::repository::{appointment_repo, prescription_repo, AppState};
use crate::services::{
    document_storage_service::DocumentStorageService, prescription_service, PrescriptionService,
};
use crate::short_memory::ANY_MEMORY;
use axum::{
    extract::{Path, Query, State},
    response::{IntoResponse, Response},
    Json,
};
use base64::{engine::general_purpose::STANDARD, Engine as _};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use uuid::Uuid;

#[derive(Debug, Deserialize)]
pub struct PatientIntakeUploadRequest {
    pub files: Vec<FileData>,
}

#[derive(Debug, Deserialize)]
pub struct FileData {
    pub mime_type: String,
    pub base64_content: String,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct DoctorRxPhotoUploadRequest {
    pub base64_photo: String,
    pub doctor_notes: Option<String>,
    pub mime_type: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct CompleteNoRxRequest {
    pub reason: String,
}

#[derive(Debug, Serialize)]
pub struct ApiResponse<T> {
    pub success: bool,
    pub data: T,
}

fn decode_base64_payload(raw: &str) -> Result<Vec<u8>, AppError> {
    let stripped = raw.split(',').next_back().unwrap_or(raw);
    STANDARD
        .decode(stripped)
        .map_err(|_| AppError::UnprocessableEntity("File content is not valid base64.".into()))
}

pub async fn upload_patient_intake(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
    idempotency: Idempotency,
    Json(payload): Json<PatientIntakeUploadRequest>,
) -> Result<Response, AppError> {
    abac::authorize(&ctx, Action::UploadPatientIntake)?;
    rate_limit::check_upload_limit(&state.redis, &ctx.user_id.to_string()).await?;
    // Held for the whole handler: bounds how many of THIS account's own
    // upload requests can run concurrently, independent of the count-based
    // limiter above (h03-upload-tx-lock-held-across-semaphore-throttled-sanitize).
    let _upload_concurrency_guard =
        rate_limit::acquire_upload_concurrency(&state.redis, &ctx.user_id.to_string(), 2).await?;

    // The appointment itself already pins down which profile (self or a
    // guardianed dependent) it belongs to — resolved from the appointment
    // rather than a client-supplied field, so the caller never needs to
    // re-assert what booking already established. `acting_patient_profile_id`
    // is the actual authorization: a mismatched appointment's `patient_id`
    // simply isn't the caller's own or a dependent's, so this 404s.
    let appointment_patient_id = {
        let mut lookup_tx = state.begin_authed(&ctx).await?;
        let appointment = appointment_repo::find_by_id(&mut *lookup_tx, id)
            .await?
            .ok_or_else(|| AppError::NotFound("Appointment not found.".into()))?;
        lookup_tx.commit().await?;
        appointment.patient_id
    };
    let patient_id = ctx
        .acting_patient_profile_id(&state, Some(appointment_patient_id))
        .await?;
    if payload.files.len() > prescription_service::PATIENT_MAX_IMAGES_PER_CONSULTATION {
        return Err(AppError::UnprocessableEntity(format!(
            "Maximum {} prescription photos allowed per appointment.",
            prescription_service::PATIENT_MAX_IMAGES_PER_CONSULTATION
        )));
    }
    if let Some(response) = idempotency.replay(&state, &ctx, Some(id)).await? {
        return Ok(response);
    }
    let mut files = Vec::new();

    for f in payload.files {
        let bytes = decode_base64_payload(&f.base64_content)?;
        files.push((f.mime_type, bytes));
    }

    let uploaded = match PrescriptionService::upload_patient_intake_documents(
        &state,
        &ctx,
        id,
        patient_id,
        files,
        idempotency.key().as_ref(),
    )
    .await
    {
        Ok(uploaded) => uploaded,
        // A request with the same key that committed first is answered with
        // its result (bug audit backend 4).
        Err(error) => return idempotency.replay_or(&state, &ctx, Some(id), error).await,
    };

    Ok((
        axum::http::StatusCode::CREATED,
        Json(ApiResponse {
            success: true,
            data: prescription_service::intake_response(id, &uploaded),
        }),
    )
        .into_response())
}

/// Resolves the patient profile an appointment belongs to, authorised as the
/// caller's own or a guardianed dependent's (same rule as intake upload).
async fn intake_patient_for(
    state: &AppState,
    ctx: &AuthContext,
    appointment_id: Uuid,
) -> Result<crate::domain::ids::PatientProfileId, AppError> {
    let appointment_patient_id = {
        let mut lookup_tx = state.begin_authed(ctx).await?;
        let appointment = appointment_repo::find_by_id(&mut *lookup_tx, appointment_id)
            .await?
            .ok_or_else(|| AppError::NotFound("Appointment not found.".into()))?;
        lookup_tx.commit().await?;
        appointment.patient_id
    };
    ctx.acting_patient_profile_id(state, Some(appointment_patient_id))
        .await
}

/// `GET /appointments/:id/prescriptions` — the patient's own uploads for this
/// consultation (metadata only) and whether they can still be changed.
pub async fn list_patient_intake(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::UploadPatientIntake)?;
    let patient_id = intake_patient_for(&state, &ctx, id).await?;
    let (documents, editable) =
        PrescriptionService::list_patient_intake_documents(&state, &ctx, id, patient_id).await?;
    let documents: Vec<serde_json::Value> = documents
        .into_iter()
        .map(|d| {
            serde_json::json!({
                "id": d.id,
                "page_number": d.page_number,
                "mime_type": d.mime_type,
                "created_at": d.created_at,
            })
        })
        .collect();
    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({
            "appointment_id": id,
            "editable": editable,
            "max_documents": prescription_service::PATIENT_MAX_IMAGES_PER_CONSULTATION,
            "documents": documents,
        }),
    }))
}

/// `DELETE /appointments/:id/prescriptions/:document_id` — the patient removes
/// one of their own uploads while the consultation can still take uploads.
pub async fn remove_patient_intake(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path((id, document_id)): Path<(Uuid, Uuid)>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::UploadPatientIntake)?;
    let patient_id = intake_patient_for(&state, &ctx, id).await?;
    PrescriptionService::remove_patient_intake_document(&state, &ctx, id, patient_id, document_id)
        .await?;
    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({ "appointment_id": id, "document_id": document_id, "removed": true }),
    }))
}

pub async fn upload_doctor_prescription(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(appointment_id): Path<Uuid>,
    idempotency: Idempotency,
    Json(payload): Json<DoctorRxPhotoUploadRequest>,
) -> Result<Response, AppError> {
    abac::authorize(&ctx, Action::UploadDoctorPrescription)?;
    rate_limit::check_upload_limit(&state.redis, &ctx.user_id.to_string()).await?;
    let _upload_concurrency_guard =
        rate_limit::acquire_upload_concurrency(&state.redis, &ctx.user_id.to_string(), 2).await?;
    if payload
        .doctor_notes
        .as_ref()
        .is_some_and(|notes| notes.chars().count() > 4000)
    {
        return Err(AppError::UnprocessableEntity(
            "Prescription notes must be at most 4000 characters.".into(),
        ));
    }
    let doctor_id = ctx.doctor_profile_id(&state).await?;
    if let Some(response) = idempotency
        .replay(&state, &ctx, Some(appointment_id))
        .await?
    {
        return Ok(response);
    }
    let bytes = decode_base64_payload(&payload.base64_photo)?;

    let rx = PrescriptionService::upload_doctor_prescription_photo(
        &state,
        &ctx,
        appointment_id,
        doctor_id,
        bytes,
        payload.mime_type,
        payload.doctor_notes,
    )
    .await?;

    Ok(idempotency.finish(
        appointment_id,
        (
            axum::http::StatusCode::CREATED,
            Json(ApiResponse {
                success: true,
                data: rx,
            }),
        )
            .into_response(),
    ))
}

pub async fn complete_no_rx(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(appointment_id): Path<Uuid>,
    Json(payload): Json<CompleteNoRxRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::UploadDoctorPrescription)?;
    let reason = crate::domain::validation::validate_text_field(&payload.reason, "Reason", 1000)?;
    if reason.is_empty() {
        return Err(AppError::Validation(
            "A reason is required to complete without a prescription.".into(),
        ));
    }
    let doctor_id = ctx.doctor_profile_id(&state).await?;
    let rx = PrescriptionService::complete_without_prescription(
        &state,
        &ctx,
        appointment_id,
        doctor_id,
        reason,
    )
    .await?;

    Ok(Json(ApiResponse {
        success: true,
        data: rx,
    }))
}

/// `document_id` may refer to either a patient-uploaded intake document
/// (`prescription_intake_documents`) or a doctor-issued prescription image
/// (`prescriptions`) — both are checked, scoped by *both* `document_id` and
/// `appointment_id`. Real authorization happens twice, redundantly on
/// purpose: RLS on both tables already restricts visible rows to the owning
/// patient, the assigned doctor, or an admin role (a non-participant's query
/// returns no row at all, surfacing as 404 — the same "don't disclose
/// resource existence" property already established elsewhere in this
/// codebase), and the query is additionally scoped by `appointment_id` in
/// the handler itself as a second, independent check.
#[derive(Debug, Deserialize, Default)]
pub struct DocumentContextQuery {
    pub current_appointment_id: Option<Uuid>,
    /// The patient's app fetches a copy to keep on the phone; nobody is
    /// looking at it. Ignored for every other role.
    #[serde(default)]
    pub offline_copy: bool,
}

#[derive(Serialize, Deserialize)]
struct DocumentGrant {
    user_id: UserId,
    role: UserRole,
    current_appointment_id: Uuid,
    appointment_id: Uuid,
    document_id: Uuid,
    #[serde(default)]
    session_id: Option<Uuid>,
    #[serde(default)]
    offline_copy: bool,
}

#[derive(Deserialize)]
pub struct DownloadQuery {
    pub token: String,
}

#[derive(Deserialize)]
struct DocumentLocation {
    bucket: String,
    key: String,
    hash: Option<String>,
    mime: Option<String>,
    security_status: String,
}

async fn authorized_document(
    state: &AppState,
    ctx: &AuthContext,
    current_appointment_id: Uuid,
    appointment_id: Uuid,
    document_id: Uuid,
) -> Result<DocumentLocation, AppError> {
    // The consultation's doctor and patient only. Admin may see that a
    // document exists (Patient record lists date, size and status) but never
    // its contents: no grant, no download, no preview (product owner,
    // 2026-11-24; found in the local pentest).
    if !matches!(ctx.role, UserRole::Doctor | UserRole::Patient) {
        return Err(AppError::Forbidden(
            "This role cannot access clinical documents.".into(),
        ));
    }
    let mut tx = state.begin_authed(ctx).await?;
    let found = if ctx.role == UserRole::Doctor {
        let location: Option<serde_json::Value> = sqlx::query_scalar(
            "SELECT CASE WHEN doctor_missed_files_open($2) \
                         THEN doctor_authorized_document($1,$2,$3,$4) END",
        )
        .bind(current_appointment_id)
        .bind(appointment_id)
        .bind(document_id)
        .bind(ctx.user_id)
        .fetch_one(&mut *tx)
        .await?;
        location
            .map(serde_json::from_value::<DocumentLocation>)
            .transpose()
            .map_err(|_| AppError::internal("Document metadata is invalid.".into()))?
    } else if let Some(doc) =
        prescription_repo::find_intake_document(&mut *tx, document_id, appointment_id).await?
    {
        Some(DocumentLocation {
            bucket: doc.object_bucket,
            key: doc.object_key,
            hash: doc.content_hash,
            mime: Some(doc.mime_type),
            security_status: doc.security_status,
        })
    } else {
        prescription_repo::find_prescription_by_id(&mut *tx, document_id, appointment_id)
            .await?
            .and_then(|rx| {
                Some(DocumentLocation {
                    bucket: rx.rx_image_object_bucket?,
                    key: rx.rx_image_object_key?,
                    hash: rx.integrity_verification_hash,
                    mime: rx.mime_type,
                    security_status: rx.security_status,
                })
            })
    };
    tx.commit().await?;
    let location = found
        .ok_or_else(|| AppError::NotFound("Document not found or authorization expired.".into()))?;
    if location.security_status != "CLEAN" {
        return Err(AppError::Conflict(
            "Document has not cleared security validation.".into(),
        ));
    }
    if location.bucket != state.config.storage_bucket || location.hash.is_none() {
        return Err(AppError::Conflict(
            "The document file is unavailable; it must be uploaded again.".into(),
        ));
    }
    Ok(location)
}

pub async fn get_document_download_url(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path((appointment_id, document_id)): Path<(Uuid, Uuid)>,
    Query(query): Query<DocumentContextQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::AnyAuthenticated)?;
    let current_appointment_id = query.current_appointment_id.unwrap_or(appointment_id);
    authorized_document(
        &state,
        &ctx,
        current_appointment_id,
        appointment_id,
        document_id,
    )
    .await?;
    let token = format!("{}{}", Uuid::new_v4().simple(), Uuid::new_v4().simple());
    let offline_copy = query.offline_copy && ctx.role == UserRole::Patient;
    let grant = DocumentGrant {
        user_id: ctx.user_id,
        role: ctx.role,
        current_appointment_id,
        appointment_id,
        document_id,
        session_id: ctx.session_id,
        offline_copy,
    };
    if !offline_copy {
        trace_document_access(
            &state,
            &ctx,
            appointment_id,
            document_id,
            DocumentAccess::Authorized,
        )
        .await?;
    }
    let key = format!(
        "document-grant:{}",
        hex::encode(Sha256::digest(token.as_bytes()))
    );
    let grant = serde_json::to_string(&grant)
        .map_err(|_| AppError::internal("Document grant failed.".into()))?;
    state.redis.keep(&key, &grant, 300, ANY_MEMORY).await?;
    let pre_signed_url = format!("/api/v1/documents/download?token={token}");

    Ok(Json(ApiResponse {
        success: true,
        data: serde_json::json!({
            "document_id": document_id,
            "download_url": pre_signed_url,
            "expires_in": 300
        }),
    }))
}

/// This public route is authenticated by a short-lived server-issued grant,
/// never by client-supplied ownership. RLS/time-window checks run again here.
pub async fn download_document(
    State(state): State<AppState>,
    Query(query): Query<DownloadQuery>,
) -> Result<impl IntoResponse, AppError> {
    if query.token.len() != 64 || !query.token.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(AppError::NotFound(
            "Document access expired or invalid.".into(),
        ));
    }
    let key = format!(
        "document-grant:{}",
        hex::encode(Sha256::digest(query.token.as_bytes()))
    );
    // Atomic get-and-delete: the grant is consumed on its first successful
    // redemption attempt, never left reusable for the rest of its TTL. A
    // plain GET here previously let the same token authorize repeated
    // downloads for up to 300s (h02-document-grant-reusable-not-onetime).
    let raw = state.redis.take(&key).await?;
    let grant: DocumentGrant = serde_json::from_str(
        &raw.ok_or_else(|| AppError::NotFound("Document access expired or invalid.".into()))?,
    )
    .map_err(|_| AppError::internal("Document grant is invalid.".into()))?;
    let ctx = AuthContext {
        user_id: grant.user_id,
        role: grant.role,
        permissions: vec![],
        session_id: grant.session_id,
        request_id: Some(crate::api::middleware::request_context::request_id()),
    };
    // Legacy grants without an authenticated session cannot prove revocation
    // state. Require a fresh grant rather than silently bypassing this check.
    if ctx.session_id.is_none() {
        return Err(AppError::NotFound(
            "Document access expired or invalid.".into(),
        ));
    }
    if let Some(session) = ctx.session_id {
        let valid:bool=sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM auth_sessions s JOIN users u ON u.id=s.user_id WHERE s.id=$1 AND s.user_id=$2 AND s.revoked_at IS NULL AND s.expires_at>clock_timestamp() AND u.is_active AND u.deleted_at IS NULL AND u.role::text=$3)").bind(session).bind(ctx.user_id).bind(ctx.role.as_str()).fetch_one(&state.auth_db).await?;
        if !valid {
            return Err(AppError::Forbidden("Document access session ended.".into()));
        }
    }
    let location = authorized_document(
        &state,
        &ctx,
        grant.current_appointment_id,
        grant.appointment_id,
        grant.document_id,
    )
    .await?;
    let bytes =
        DocumentStorageService::get(&state, &location.key, location.hash.as_deref().unwrap())
            .await?;
    let access = if grant.offline_copy {
        DocumentAccess::SavedOnPhone
    } else {
        DocumentAccess::Retrieved
    };
    trace_document_access(
        &state,
        &ctx,
        grant.appointment_id,
        grant.document_id,
        access,
    )
    .await?;
    let mime = location
        .mime
        .unwrap_or_else(|| "application/octet-stream".into());
    Ok((
        [
            (axum::http::header::CONTENT_TYPE, mime),
            (
                axum::http::header::CACHE_CONTROL,
                "private, no-store".into(),
            ),
            (axum::http::header::X_CONTENT_TYPE_OPTIONS, "nosniff".into()),
            (axum::http::header::CONTENT_DISPOSITION, "attachment".into()),
            (
                axum::http::header::CONTENT_SECURITY_POLICY,
                "sandbox; default-src 'none'".into(),
            ),
        ],
        bytes,
    ))
}

#[derive(Deserialize)]
pub struct DocumentViewedRequest {
    /// When the patient opened it, by the app's clock.
    pub opened_at: DateTime<Utc>,
}

/// `POST /appointments/:id/documents/:document_id/viewed`: the patient opened
/// the copy kept on the phone, so no download tells the server.
pub async fn document_viewed(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path((appointment_id, document_id)): Path<(Uuid, Uuid)>,
    Json(payload): Json<DocumentViewedRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::PatientRead)?;
    authorized_document(&state, &ctx, appointment_id, appointment_id, document_id).await?;
    let access = DocumentAccess::OpenedCopy(payload.opened_at);
    trace_document_access(&state, &ctx, appointment_id, document_id, access).await?;
    Ok(Json(serde_json::json!({ "success": true, "data": {} })))
}

/// What happened to a document. Only a real opening counts as viewed: the
/// patient's app saves every document for offline use as soon as the list
/// opens, and in a complaint that read as if the patient had seen them all
/// (edge cases 2027-01-01, EC-28).
enum DocumentAccess {
    Authorized,
    Retrieved,
    SavedOnPhone,
    OpenedCopy(DateTime<Utc>),
}

async fn trace_document_access(
    state: &AppState,
    ctx: &AuthContext,
    appointment: Uuid,
    document: Uuid,
    access: DocumentAccess,
) -> Result<(), AppError> {
    use crate::services::consultation_trace::{self, Event};
    let mut tx = state.begin_authed(ctx).await?;
    let is_rx: bool = sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM prescriptions WHERE id=$1 AND appointment_id=$2)",
    )
    .bind(document)
    .bind(appointment)
    .fetch_one(&mut *tx)
    .await?;
    let what = match access {
        DocumentAccess::Authorized => "VIEW_AUTHORIZED",
        DocumentAccess::SavedOnPhone => "SAVED_ON_PHONE",
        DocumentAccess::Retrieved | DocumentAccess::OpenedCopy(_) => "VIEWED",
    };
    let name = format!("{}_{what}", if is_rx { "RX" } else { "ATTACHMENT" });
    let mut event = Event::accepted(
        &name,
        Some((if is_rx { "RX" } else { "DOCUMENT" }, document)),
    );
    if let DocumentAccess::OpenedCopy(opened_at) = access {
        // Told later when the phone was offline: the app's own time beside ours.
        event.metadata = serde_json::json!({
            "client_reported": true,
            "client_occurred_at": opened_at,
        });
    }
    consultation_trace::record(&mut tx, appointment, None, event).await?;
    consultation_trace::admin_read(
        &mut tx,
        ctx,
        if is_rx {
            "ADMIN_RX_VIEWED"
        } else {
            "ADMIN_ATTACHMENT_VIEWED"
        },
        if is_rx { "RX" } else { "DOCUMENT" },
        document,
    )
    .await?;
    tx.commit().await?;
    Ok(())
}

#[derive(Debug, Deserialize)]
pub struct PrescriptionCorrectionRequest {
    pub note: String,
}

/// POST /consultations/:appointment_id/prescription/corrections — the
/// doctor adds a correction note to a dispatched prescription.
pub async fn add_prescription_correction(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(appointment_id): Path<Uuid>,
    Json(payload): Json<PrescriptionCorrectionRequest>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::UploadDoctorPrescription)?;
    let doctor_id = ctx.doctor_profile_id(&state).await?;
    let data = PrescriptionService::add_prescription_correction(
        &state,
        &ctx,
        appointment_id,
        doctor_id,
        payload.note,
    )
    .await?;
    Ok((
        axum::http::StatusCode::CREATED,
        Json(serde_json::json!({"success": true, "data": data})),
    ))
}

/// GET /consultations/:appointment_id/prescription/corrections — the notes,
/// for the consultation's doctor or patient (row-level security decides).
/// `GET /consultations/:appointment_id/prescription`: the pages the
/// consultation's own doctor already uploaded (metadata only; bug audit
/// Care H2). Anyone else gets 404, like every consultation route.
pub async fn list_doctor_prescription_pages(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(appointment_id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::UploadDoctorPrescription)?;
    let doctor_id = ctx.doctor_profile_id(&state).await?;
    let data = PrescriptionService::list_doctor_prescription_pages(
        &state,
        &ctx,
        appointment_id,
        doctor_id,
    )
    .await?;
    Ok(Json(serde_json::json!({"success": true, "data": data})))
}

pub async fn list_prescription_corrections(
    State(state): State<AppState>,
    ctx: AuthContext,
    Path(appointment_id): Path<Uuid>,
) -> Result<impl IntoResponse, AppError> {
    if !matches!(ctx.role, UserRole::Doctor | UserRole::Patient) {
        return Err(AppError::Forbidden(
            "Only the consultation's doctor or patient can read prescription notes.".into(),
        ));
    }
    let data =
        PrescriptionService::list_prescription_corrections(&state, &ctx, appointment_id).await?;
    Ok(Json(serde_json::json!({"success": true, "data": data})))
}
