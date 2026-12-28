// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::{crypto, error::AppError, repository::AppState};
use object_store::path::Path;
use object_store::{ObjectStore, ObjectStoreExt, PutMode, PutOptions};
use sha2::{Digest, Sha256};

/// Private provider objects contain authenticated ciphertext, never clinical plaintext.
/// Database metadata remains the authorization authority on every download.
pub struct DocumentStorageService;

impl DocumentStorageService {
    pub async fn put(state: &AppState, key: &str, sanitized: &[u8]) -> Result<(), AppError> {
        let storage = state.object_storage.as_ref().ok_or_else(|| {
            AppError::Conflict("Document storage is not configured. Upload is unavailable.".into())
        })?;
        let encrypted = crypto::encrypt_bytes(sanitized, &state.config.storage_encryption_key_b64)?;
        storage
            .put_opts(
                &Path::from(key),
                encrypted.into(),
                PutOptions {
                    mode: PutMode::Create,
                    ..Default::default()
                },
            )
            .await
            .map_err(|error| match error {
                object_store::Error::AlreadyExists { .. }
                | object_store::Error::Precondition { .. } => AppError::Conflict(
                    "Private document already exists; the upload was not overwritten.".into(),
                ),
                _ => AppError::internal(
                    "Private document storage is unavailable; the upload was not confirmed.".into(),
                ),
            })?;
        Ok(())
    }

    pub async fn get(
        state: &AppState,
        key: &str,
        expected_hash: &str,
    ) -> Result<Vec<u8>, AppError> {
        let storage = state.object_storage.as_ref().ok_or_else(|| {
            AppError::Conflict(
                "Document storage is not configured. Download is unavailable.".into(),
            )
        })?;
        let object = storage
            .get(&Path::from(key))
            .await
            .map_err(|error| match error {
                object_store::Error::NotFound { .. } => {
                    AppError::NotFound("Document file is unavailable.".into())
                }
                _ => AppError::internal("Private document storage is unavailable.".into()),
            })?;
        if object.meta.size > (10 * 1024 * 1024 + 28) {
            return Err(AppError::internal(
                "Document size validation failed.".into(),
            ));
        }
        let encrypted = object
            .bytes()
            .await
            .map_err(|_| AppError::internal("Document download failed.".into()))?;
        let plaintext =
            crypto::decrypt_bytes(&encrypted, &state.config.storage_encryption_key_b64)?;
        let actual_hash = hex::encode(Sha256::digest(&plaintext));
        if actual_hash != expected_hash {
            return Err(AppError::internal(
                "Document integrity validation failed.".into(),
            ));
        }
        Ok(plaintext)
    }

    pub async fn delete(state: &AppState, key: &str) {
        let _ = Self::delete_strict(state, key).await;
    }

    /// Deletes files just stored for a change that then failed. When the
    /// answer to the COMMIT was lost the change may have been kept, so the
    /// files stay: a record without its file is a lost document, a file
    /// without a record is unused space that nobody can open.
    pub async fn discard_after_failure<'a>(
        state: &AppState,
        keys: impl IntoIterator<Item = &'a str>,
        error: &AppError,
    ) {
        if error.outcome_unknown() {
            tracing::warn!("a stored file was kept: the outcome of its change is unknown");
            return;
        }
        for key in keys {
            Self::delete(state, key).await;
        }
    }

    /// Deletes one private object and reports failures so durable cleanup jobs
    /// can retry. Missing objects are already in the desired state and count
    /// as success; callers never receive a key that was not persisted for the
    /// same appointment.
    pub async fn delete_strict(state: &AppState, key: &str) -> Result<(), AppError> {
        let Some(storage) = state.object_storage.as_ref() else {
            return Err(AppError::Conflict(
                "Document storage is not configured.".into(),
            ));
        };
        match storage.delete(&Path::from(key)).await {
            Ok(()) | Err(object_store::Error::NotFound { .. }) => Ok(()),
            Err(_) => Err(AppError::internal(
                "Private document cleanup is temporarily unavailable.".into(),
            )),
        }
    }
}
