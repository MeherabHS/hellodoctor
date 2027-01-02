// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

pub mod admin_article_repo;
pub mod article_quiz_repo;
pub mod article_repo;
use crate::auth_context::AuthContext;
use crate::config::{AppConfig, StorageProvider};
use crate::error::AppError;
use crate::services::auth_service::device_proof::UsedProofs;
use sqlx::postgres::PgConnectOptions;
use sqlx::{PgPool, Postgres, Transaction};
use std::sync::Arc;
use std::time::Duration;

pub mod appointment_repo;
pub mod audit_repo;
pub mod campaign_repo;
pub mod chat_repo;
pub mod consultation_repo;
pub mod directory_search;
pub mod doctor_repo;
pub mod email_outbox_repo;
pub mod grievance_repo;
pub mod idempotency_repo;
pub mod legal_repo;
pub mod notification_repo;
pub mod password_reset_repo;
pub mod patient_auth_repo;
pub mod patient_repo;
pub mod peer_repo;
pub mod prescription_repo;
pub mod session_repo;
pub mod system_error_repo;
pub mod user_repo;

/// Connections to Redis for this process. Set here because the library's own
/// choice is twice the processors it sees, which is two inside a small
/// container: too few when each request asks Redis several things.
pub const REDIS_CONNECTIONS: usize = 16;

/// How long to wait for a free Redis connection, or for a new one, before the
/// request is refused instead of held.
const REDIS_CONNECTION_WAIT: Duration = Duration::from_secs(2);

pub fn redis_pool(url: &str) -> Result<deadpool_redis::Pool, deadpool_redis::CreatePoolError> {
    let mut config = deadpool_redis::Config::from_url(url);
    let mut pool = deadpool_redis::PoolConfig::new(REDIS_CONNECTIONS);
    pool.timeouts.wait = Some(REDIS_CONNECTION_WAIT);
    pool.timeouts.create = Some(REDIS_CONNECTION_WAIT);
    config.pool = Some(pool);
    config.create_pool(Some(deadpool_redis::Runtime::Tokio1))
}

/// Bounds every lock wait (row, table, advisory and
/// unique-index waits), so one stuck transaction cannot hold up others without
/// end. A wait that passes it is answered 503 "try again" (`error.rs`): well
/// before the 10-second request limit, which would answer a bare 408.
/// A migration that passes it is rolled back, and the server starts again.
pub fn with_lock_timeout(options: PgConnectOptions) -> PgConnectOptions {
    options.options([("lock_timeout", "5s")])
}

/// Lets PostgreSQL end a statement that outlives the background job it
/// belongs to. Stopping to wait for it on our side is not enough: sqlx keeps
/// the connection until the statement has ended, so each round could lose one.
pub fn with_statement_timeout(options: PgConnectOptions, limit: Duration) -> PgConnectOptions {
    options.options([("statement_timeout", limit.as_millis().to_string())])
}

/// The limits of the pools that answer requests. A request ends after 10
/// seconds (`router.rs`), so a statement still running then only keeps a
/// connection from the next person; two seconds earlier the answer is still a
/// clear "try again" (`error.rs`). A transaction nobody continues is closed.
pub fn with_request_limits(options: PgConnectOptions) -> PgConnectOptions {
    with_statement_timeout(options, Duration::from_secs(8))
        .options([("idle_in_transaction_session_timeout", "30s")])
}

/// Which of the five least-privilege capability-role pools a transaction should
/// run against. Chosen by the service/handler code based on *what operation is
/// being performed*, never by the caller's JWT role — an ADMIN's request
/// does not get to pick the finance-worker connection just by asserting that
/// role; the service function for that specific lifecycle transition does.
/// See migrations/20261003000001_rls_hardening for the exact per-role grants.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DbRole {
    /// Ordinary reads and patient/doctor-authored content writes.
    Api,
    /// auth_sessions / OTP / login bootstrap, including the one patient
    /// self-registration insert at the end of first-time OTP verify.
    AuthWorker,
    /// Booking + payment-state transitions (appointments, slots, transactions).
    PaymentWorker,
    /// Background lifecycle jobs: slot/chat/consultation-session expiry.
    SystemWorker,
    /// Grievance adjudication, wallet settlement, disbursement batches.
    FinanceWorker,
}

#[derive(Clone)]
pub struct AppState {
    /// Ordinary request-serving pool, connected as `hellodoctor_api`.
    pub db: PgPool,
    pub auth_db: PgPool,
    pub payment_db: PgPool,
    pub system_db: PgPool,
    pub finance_db: PgPool,
    pub redis: crate::short_memory::ShortMemory,
    pub config: Arc<AppConfig>,
    /// Clinical/private storage handle. The selected container is fixed by
    /// server configuration and is never supplied by a client.
    pub object_storage: Option<Arc<dyn object_store::ObjectStore>>,
    /// Separate article-media handle. Azure deployments use a distinct
    /// private container so article media can never address clinical blobs.
    pub article_media_storage: Option<Arc<dyn object_store::ObjectStore>>,
    pub admission: Arc<crate::admission::Admission>,
    pub used_proofs: Arc<UsedProofs>,
    pub web_auth: Arc<crate::api::middleware::web_auth::WebAuthGate>,
    /// Soft cache for published, non-personal content (`content_cache.rs`).
    pub content_cache: Arc<crate::content_cache::ContentCache>,
    /// Figures and lists counted once for everybody who asks (`shared_answers.rs`).
    pub shared_answers: Arc<crate::shared_answers::SharedAnswers>,
    pub notification_transport:
        Arc<dyn crate::services::notification_transport::NotificationTransport>,
    pub email_transport: Arc<dyn crate::services::email_transport::EmailTransport>,
    /// Phase 2: shared presentation config for every transactional email
    /// template — constructed once from `AppConfig` so call sites never
    /// hand-roll a placeholder URL. `EmailAssets::none()`/`EmailLinks::none()`
    /// (no hero images, no CTA buttons) is what every environment gets
    /// until these env vars are deliberately set.
    pub email_assets: crate::services::email_templates::EmailAssets,
    pub email_links: crate::services::email_templates::EmailLinks,
}

impl AppState {
    fn build_storage(
        config: &AppConfig,
        container: &str,
    ) -> Option<Arc<dyn object_store::ObjectStore>> {
        let client_options = object_store::ClientOptions::new()
            .with_allow_http(config.is_development_or_test())
            .with_timeout(std::time::Duration::from_secs(6));
        match config.storage_provider {
            StorageProvider::Disabled => None,
            // The clinical store; article media gets its own sibling root in
            // `new` below, never a prefix of this one.
            StorageProvider::Local => {
                Self::build_local_storage(config, crate::config::LOCAL_STORAGE_CLINICAL_DIR)
            }
            StorageProvider::LegacyS3 => Some(Arc::new(
                object_store::aws::AmazonS3Builder::new()
                    .with_bucket_name(container)
                    .with_region("us-east-1")
                    .with_endpoint(&config.storage_endpoint)
                    .with_access_key_id(&config.storage_access_key)
                    .with_secret_access_key(&config.storage_secret_key)
                    .with_allow_http(config.is_development_or_test())
                    .with_client_options(client_options)
                    .build()
                    .unwrap_or_else(|_| {
                        panic!("Invalid private legacy object-storage configuration")
                    }),
            ) as Arc<dyn object_store::ObjectStore>),
            StorageProvider::Azure => {
                let account = config
                    .azure_storage_account_name
                    .as_deref()
                    .expect("FATAL: Azure storage account configuration is missing");
                let mut builder = object_store::azure::MicrosoftAzureBuilder::new()
                    .with_account(account)
                    .with_container_name(container)
                    .with_allow_http(config.is_development_or_test())
                    .with_client_options(client_options);
                if let Some(endpoint) = config.azure_storage_endpoint.as_deref() {
                    builder = builder.with_endpoint(endpoint.to_owned());
                }
                match config
                    .azure_storage_auth_mode
                    .trim()
                    .to_ascii_lowercase()
                    .as_str()
                {
                    "managed_identity" => {
                        builder = builder.with_credential_type("managed_identity");
                        if let Some(client_id) = config.azure_storage_client_id.as_deref() {
                            builder = builder.with_client_id(client_id);
                        }
                    }
                    "account_key" => {
                        builder = builder.with_credential_type("access_key").with_access_key(
                            config
                                .azure_storage_account_key
                                .as_deref()
                                .expect("FATAL: Azure account key configuration is missing"),
                        );
                    }
                    "azurite" => {
                        builder = builder.with_use_emulator(true);
                        if let Some(account_key) = config.azure_storage_account_key.as_deref() {
                            builder = builder.with_access_key(account_key);
                        }
                    }
                    _ => panic!("FATAL: invalid Azure storage authentication mode"),
                }
                Some(Arc::new(
                    builder.build().unwrap_or_else(|_| {
                        panic!("Invalid private Azure Blob Storage configuration")
                    }),
                ) as Arc<dyn object_store::ObjectStore>)
            }
        }
    }

    /// One sub-root of `STORAGE_LOCAL_ROOT` as its own `LocalFileSystem`.
    /// Each store is jailed to its directory (object paths cannot contain
    /// `..`), so the clinical and article-media stores cannot address each
    /// other's objects. Directories are created owner-only (0700); a root
    /// that is missing or not writable by the backend user fails startup
    /// instead of failing the first prescription upload.
    pub(crate) fn build_local_storage(
        config: &AppConfig,
        sub_dir: &str,
    ) -> Option<Arc<dyn object_store::ObjectStore>> {
        let root = config
            .storage_local_root
            .as_deref()
            .expect("FATAL: STORAGE_LOCAL_ROOT configuration is missing");
        let dir = std::path::Path::new(root).join(sub_dir);
        std::fs::create_dir_all(&dir).unwrap_or_else(|error| {
            panic!(
                "FATAL: cannot create local storage directory {}: {error}",
                dir.display()
            )
        });
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700)).unwrap_or_else(
                |error| {
                    panic!(
                        "FATAL: cannot restrict local storage directory {}: {error}",
                        dir.display()
                    )
                },
            );
        }
        // Write probe: an unwritable volume (wrong owner, read-only mount)
        // must stop startup, not surface later as an upload 500.
        let probe = dir.join(".startup-write-probe");
        std::fs::write(&probe, b"ok")
            .and_then(|()| std::fs::remove_file(&probe))
            .unwrap_or_else(|error| {
                panic!(
                    "FATAL: local storage directory {} is not writable: {error}",
                    dir.display()
                )
            });
        let store = object_store::local::LocalFileSystem::new_with_prefix(&dir)
            .unwrap_or_else(|_| panic!("Invalid local storage directory {}", dir.display()));
        Some(Arc::new(store) as Arc<dyn object_store::ObjectStore>)
    }

    /// Resend, or Noop when its settings are absent (development/test;
    /// startup validation requires them everywhere else).
    fn build_email_transport(
        config: &AppConfig,
    ) -> Arc<dyn crate::services::email_transport::EmailTransport> {
        use crate::services::email_transport::{NoopEmailTransport, ResendEmailTransport};
        match ResendEmailTransport::from_config(config) {
            Ok(Some(transport)) => Arc::new(transport),
            Ok(None) => Arc::new(NoopEmailTransport),
            Err(error) => panic!("FATAL: invalid Resend email configuration: {error}"),
        }
    }

    #[allow(clippy::too_many_arguments)]
    pub fn new(
        db: PgPool,
        auth_db: PgPool,
        payment_db: PgPool,
        system_db: PgPool,
        finance_db: PgPool,
        redis: deadpool_redis::Pool,
        config: Arc<AppConfig>,
    ) -> Self {
        let object_storage = Self::build_storage(config.as_ref(), &config.storage_bucket);
        let article_media_storage = match config.storage_provider {
            StorageProvider::Azure => Self::build_storage(
                config.as_ref(),
                config
                    .azure_storage_article_container
                    .as_deref()
                    .expect("FATAL: Azure article-media container configuration is missing"),
            ),
            StorageProvider::LegacyS3 => object_storage.clone(),
            StorageProvider::Local => Self::build_local_storage(
                config.as_ref(),
                crate::config::LOCAL_STORAGE_ARTICLE_MEDIA_DIR,
            ),
            StorageProvider::Disabled => None,
        };
        // Five independent per-role pools (see `DbRole`) each hold
        // `db_pool_max_connections_per_role` connections, so the combined
        // real DB capacity behind admission is five times that value, not
        // one role's share of it. Passing just the per-role number here
        // under-admits concurrent traffic ~5x relative to what the pools
        // can actually serve.
        let admission = Arc::new(crate::admission::Admission::new(
            config.db_pool_max_connections_per_role.saturating_mul(5),
        ));
        let web_auth = Arc::new(crate::api::middleware::web_auth::WebAuthGate::new(
            !config.is_development_or_test(),
        ));
        let notification_transport: Arc<
            dyn crate::services::notification_transport::NotificationTransport,
        > = if config.recovery_mode {
            // A restored system must not send recovered outbox rows while an
            // operator is reconciling provider state. This is deliberately
            // enforced at construction time, rather than relying on an
            // operator to remember a second feature flag.
            tracing::warn!("FCM push transport: Noop (RECOVERY_MODE) — every notification row will be created but never pushed, by design, until recovery ends.");
            Arc::new(crate::services::notification_transport::NoopTransport)
        } else {
            match crate::services::notification_transport::FcmTransport::from_config(&config) {
                Ok(Some(transport)) => {
                    tracing::info!("FCM push transport: configured — notifications will be pushed to device tokens.");
                    Arc::new(transport)
                }
                Ok(None) => {
                    // Never logs the credential values themselves, only that
                    // they're absent — this silent fallback (an in-app
                    // notification row is still created; the push to the
                    // device is simply never attempted) was previously
                    // invisible in production logs, indistinguishable from a
                    // real delivery failure further down the pipeline.
                    tracing::warn!("FCM push transport: Noop — FCM_PROJECT_ID/FCM_CLIENT_EMAIL/FCM_PRIVATE_KEY_B64 are not all set, so no push notification will ever reach a device even though in-app notification rows are created normally.");
                    Arc::new(crate::services::notification_transport::NoopTransport)
                }
                Err(error) => panic!("FATAL: invalid FCM configuration: {error}"),
            }
        };
        let email_transport: Arc<dyn crate::services::email_transport::EmailTransport> =
            if config.recovery_mode {
                // Same safety posture as `notification_transport` above: a
                // restored system must not send email while an operator is
                // reconciling provider state. In practice this is moot for
                // ordinary login OTP email specifically, since RECOVERY_MODE
                // already disables ordinary authentication entirely
                // (see docs/RECOVERY_SECURITY_MODEL.md) — kept for
                // consistency and so any future, non-auth email trigger
                // inherits the same guarantee automatically.
                Arc::new(crate::services::email_transport::NoopEmailTransport)
            } else {
                Self::build_email_transport(config.as_ref())
            };
        let email_assets = match config.email_asset_base_url.as_deref() {
            Some(base_url) => {
                crate::services::email_templates::EmailAssets::with_base_url(base_url)
            }
            None => crate::services::email_templates::EmailAssets::none(),
        };
        let email_links = crate::services::email_templates::EmailLinks::new(
            config.email_patient_app_url.as_deref(),
            config.email_doctor_portal_url.as_deref(),
        );
        Self {
            db,
            auth_db,
            payment_db,
            system_db,
            finance_db,
            redis: redis.into(),
            config,
            object_storage,
            article_media_storage,
            admission,
            used_proofs: Arc::new(UsedProofs::since(chrono::Utc::now().timestamp())),
            web_auth,
            content_cache: Arc::new(crate::content_cache::ContentCache::default()),
            shared_answers: Arc::default(),
            notification_transport,
            email_assets,
            email_links,
            email_transport,
        }
    }

    fn pool_for(&self, role: DbRole) -> &PgPool {
        match role {
            DbRole::Api => &self.db,
            DbRole::AuthWorker => &self.auth_db,
            DbRole::PaymentWorker => &self.payment_db,
            DbRole::SystemWorker => &self.system_db,
            DbRole::FinanceWorker => &self.finance_db,
        }
    }

    /// Begins a transaction on the given capability-role pool with the caller's
    /// identity bound to it via `set_config`, so every Row-Level Security policy
    /// evaluated inside this transaction sees `current_setting('app.current_user_id')`
    /// / `current_setting('app.current_role')`.
    ///
    /// `set_config(..., true)` is transaction-scoped (the `is_local` flag), not
    /// session-scoped, so it can never leak into a later request that reuses this
    /// same physical pooled connection — it is reset automatically on commit/rollback.
    /// This is why every protected handler must do its DB work inside this transaction
    /// rather than issuing ad-hoc queries against a pool directly.
    pub async fn begin_authed_as(
        &self,
        ctx: &AuthContext,
        role: DbRole,
    ) -> Result<Transaction<'_, Postgres>, AppError> {
        crate::api::middleware::request_context::bind_actor(
            ctx,
            self.config.consultation_trace_retention_days,
        );
        let started = std::time::Instant::now();
        let mut tx = tokio::time::timeout(
            std::time::Duration::from_millis(250),
            self.pool_for(role).begin(),
        )
        .await
        .map_err(|_| {
            metrics::counter!("db_acquire_deadline_total").increment(1);
            AppError::database_busy()
        })??;
        metrics::histogram!("db_acquire_seconds").record(started.elapsed().as_secs_f64());
        sqlx::query("SELECT set_config('app.current_user_id', $1, true), set_config('app.current_role', $2, true)")
            .bind(ctx.user_id.to_string())
            .bind(ctx.role.as_str())
            .execute(&mut *tx)
            .await?;
        if matches!(role, DbRole::Api | DbRole::AuthWorker) {
            sqlx::query("SELECT set_config('app.current_patient_id',COALESCE((SELECT id::text FROM patient_profiles WHERE user_id=$1 AND $2='PATIENT'),''),true), set_config('app.current_doctor_id',COALESCE((SELECT id::text FROM doctor_profiles WHERE user_id=$1 AND $2='DOCTOR'),''),true), set_config('app.current_session_id',$3,true),set_config('app.current_request_id',$4,true)")
            .bind(ctx.user_id).bind(ctx.role.as_str())
            .bind(ctx.session_id.map(|id| id.to_string()).unwrap_or_default())
            .bind(ctx.request_id.as_deref().unwrap_or_default())
            .execute(&mut *tx).await?;
        } else {
            sqlx::query("SELECT set_config('app.current_patient_id','',true),set_config('app.current_doctor_id','',true),set_config('app.current_session_id',$1,true),set_config('app.current_request_id',$2,true)")
                .bind(ctx.session_id.map(|id| id.to_string()).unwrap_or_default()).bind(ctx.request_id.as_deref().unwrap_or_default()).execute(&mut *tx).await?;
        }
        sqlx::query("SELECT set_config('app.trace_retention_days',$1,true)")
            .bind(self.config.consultation_trace_retention_days.to_string())
            .execute(&mut *tx)
            .await?;
        Ok(tx)
    }

    /// Shorthand for `begin_authed_as(ctx, DbRole::Api)` — the common case for
    /// ordinary reads and patient/doctor-authored content writes.
    pub async fn begin_authed(
        &self,
        ctx: &AuthContext,
    ) -> Result<Transaction<'_, Postgres>, AppError> {
        self.begin_authed_as(ctx, DbRole::Api).await
    }
}

#[cfg(test)]
mod storage_tests {
    use object_store::{path::Path, ObjectStore, PutMode, PutOptions};

    #[test]
    fn azure_builder_supports_explicit_account_key_and_managed_identity_modes() {
        let account_key = "Eby8vdM02xNOcqFlqUwJPLlmEtlCDXJ1OUzFT50uSRZ6IFsuFq2UVErCz4I6tq/K1SZFPTOtr/KBHBeksoGMGw==";
        object_store::azure::MicrosoftAzureBuilder::new()
            .with_account("hellodoctor")
            .with_container_name("clinical-private")
            .with_credential_type("access_key")
            .with_access_key(account_key)
            .build()
            .expect("account-key Azure builder should validate without network access");
        object_store::azure::MicrosoftAzureBuilder::new()
            .with_account("hellodoctor")
            .with_container_name("article-media")
            .with_credential_type("managed_identity")
            .build()
            .expect("managed-identity Azure builder should validate without network access");
    }

    #[tokio::test]
    async fn create_only_contract_rejects_overwrite() {
        let store = object_store::memory::InMemory::new();
        store
            .put_opts(
                &Path::from("clinical/test.bin"),
                vec![1_u8].into(),
                PutOptions {
                    mode: PutMode::Create,
                    ..Default::default()
                },
            )
            .await
            .unwrap();
        let error = store
            .put_opts(
                &Path::from("clinical/test.bin"),
                vec![2_u8].into(),
                PutOptions {
                    mode: PutMode::Create,
                    ..Default::default()
                },
            )
            .await
            .expect_err("create-only writes must reject an existing object");
        assert!(matches!(error, object_store::Error::AlreadyExists { .. }));
    }

    // -----------------------------------------------------------------
    // STORAGE_PROVIDER=local (DigitalOcean single-disk deployment)
    // -----------------------------------------------------------------

    use crate::config::{AppConfig, StorageProvider};
    use crate::repository::AppState;
    use object_store::ObjectStoreExt;
    use std::sync::Arc;

    fn temp_root() -> std::path::PathBuf {
        std::env::temp_dir().join(format!("hellodoctor-local-store-{}", uuid::Uuid::new_v4()))
    }

    fn local_config(root: &std::path::Path) -> AppConfig {
        AppConfig {
            storage_provider: StorageProvider::Local,
            storage_local_root: Some(root.to_string_lossy().into_owned()),
            ..crate::config::remediation_e3_tests::synthetic_config()
        }
    }

    fn stores(config: &AppConfig) -> (Arc<dyn ObjectStore>, Arc<dyn ObjectStore>) {
        (
            AppState::build_local_storage(config, crate::config::LOCAL_STORAGE_CLINICAL_DIR)
                .unwrap(),
            AppState::build_local_storage(config, crate::config::LOCAL_STORAGE_ARTICLE_MEDIA_DIR)
                .unwrap(),
        )
    }

    fn create_only() -> PutOptions {
        PutOptions {
            mode: PutMode::Create,
            ..Default::default()
        }
    }

    /// The disk holds exactly the AES-256-GCM ciphertext the cloud store
    /// held: never plaintext, decryptable only with STORAGE_ENCRYPTION_KEY_B64,
    /// create-only (a second upload to the same key is refused and the
    /// original bytes survive), and deletes are idempotent.
    #[tokio::test]
    async fn local_store_keeps_ciphertext_create_only_and_idempotent_delete() {
        let root = temp_root();
        let config = local_config(&root);
        let (clinical, _) = stores(&config);
        let key = "rx/00000000-0000-0000-0000-000000000001/0190-test.jpg";
        let plaintext = b"synthetic prescription image bytes".to_vec();
        let encrypted =
            crate::crypto::encrypt_bytes(&plaintext, &config.storage_encryption_key_b64).unwrap();

        clinical
            .put_opts(&Path::from(key), encrypted.clone().into(), create_only())
            .await
            .unwrap();

        let on_disk = std::fs::read(root.join("clinical").join(key)).unwrap();
        assert_eq!(
            on_disk, encrypted,
            "disk must hold the ciphertext byte for byte"
        );
        assert!(
            !on_disk
                .windows(plaintext.len())
                .any(|w| w == plaintext.as_slice()),
            "plaintext must never reach the disk"
        );

        let error = clinical
            .put_opts(&Path::from(key), vec![9_u8; 64].into(), create_only())
            .await
            .expect_err("create-only writes must reject an existing object");
        assert!(matches!(error, object_store::Error::AlreadyExists { .. }));

        let fetched = clinical
            .get(&Path::from(key))
            .await
            .unwrap()
            .bytes()
            .await
            .unwrap();
        assert_eq!(
            fetched.as_ref(),
            encrypted.as_slice(),
            "the original object must survive"
        );
        assert_eq!(
            crate::crypto::decrypt_bytes(&fetched, &config.storage_encryption_key_b64).unwrap(),
            plaintext
        );

        clinical.delete(&Path::from(key)).await.unwrap();
        assert!(matches!(
            clinical.get(&Path::from(key)).await,
            Err(object_store::Error::NotFound { .. })
        ));
        // A repeated delete is reported NotFound, which
        // DocumentStorageService::delete_strict treats as success.
        match clinical.delete(&Path::from(key)).await {
            Ok(()) | Err(object_store::Error::NotFound { .. }) => {}
            Err(other) => panic!("unexpected repeated-delete error: {other}"),
        }
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Concurrent uploads racing for one key (a retried request, two
    /// devices): exactly one wins, every other attempt gets AlreadyExists,
    /// and no half-written object is ever visible.
    #[tokio::test]
    async fn local_store_concurrent_create_has_exactly_one_winner() {
        let root = temp_root();
        let (clinical, _) = stores(&local_config(&root));
        let key = Path::from("chat/race/one");
        let mut tasks = Vec::new();
        for i in 0..16_u8 {
            let store = clinical.clone();
            let key = key.clone();
            tasks.push(tokio::spawn(async move {
                store
                    .put_opts(&key, vec![i; 4096].into(), create_only())
                    .await
            }));
        }
        let mut winners = 0;
        for task in tasks {
            match task.await.unwrap() {
                Ok(_) => winners += 1,
                Err(object_store::Error::AlreadyExists { .. }) => {}
                Err(other) => panic!("unexpected concurrent-create error: {other}"),
            }
        }
        assert_eq!(winners, 1);
        let body = clinical.get(&key).await.unwrap().bytes().await.unwrap();
        assert_eq!(body.len(), 4096);
        assert!(
            body.iter().all(|b| *b == body[0]),
            "object must be one writer's complete bytes"
        );
        // No staging/temporary files are left next to the object.
        let leftovers: Vec<_> = std::fs::read_dir(root.join("clinical/chat/race"))
            .unwrap()
            .map(|e| e.unwrap().file_name())
            .collect();
        assert_eq!(leftovers.len(), 1, "unexpected files: {leftovers:?}");
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Article/facility media is a sibling root: it can never read, list or
    /// write a clinical object, including through `..` in a key.
    #[tokio::test]
    async fn local_article_media_store_cannot_address_clinical_objects() {
        let root = temp_root();
        let (clinical, media) = stores(&local_config(&root));
        clinical
            .put_opts(&Path::from("rx/a/b.jpg"), vec![1_u8].into(), create_only())
            .await
            .unwrap();
        assert!(matches!(
            media.get(&Path::from("rx/a/b.jpg")).await,
            Err(object_store::Error::NotFound { .. })
        ));
        assert!(Path::parse("../clinical/rx/a/b.jpg").is_err());
        // `Path::from` percent-encodes a `..` segment instead of traversing.
        assert!(media
            .get(&Path::from("../clinical/rx/a/b.jpg"))
            .await
            .is_err());
        // Whether the store accepts (as a literal "%2E%2E" directory) or
        // rejects this key, it must never land in the clinical root.
        let _ = media
            .put_opts(
                &Path::from("../clinical/rx/a/evil.jpg"),
                vec![2_u8].into(),
                create_only(),
            )
            .await;
        assert!(!root.join("clinical/rx/a/evil.jpg").exists());
        assert!(root.join("article-media").exists());
        let _ = std::fs::remove_dir_all(&root);
    }

    /// A root the backend cannot create/write (here: an existing regular
    /// file) stops startup instead of failing the first upload.
    #[test]
    #[should_panic(expected = "FATAL")]
    fn local_store_refuses_to_start_on_an_unusable_root() {
        let root = temp_root();
        std::fs::write(&root, b"not a directory").unwrap();
        let _ = stores(&local_config(&root));
    }
}
