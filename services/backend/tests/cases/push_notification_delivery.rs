//! Stage D (FCM) regression coverage not already exercised by
//! `test_push_token_ownership_and_logout_disable` in `api_tests.rs`:
//! the `/notifications/devices/revoke` endpoint itself, and the
//! scheduler's claim/send/retry/permanent-failure state machine against a
//! scripted provider transport (never a real network call to FCM).
use super::*;
use async_trait::async_trait;
use hellodoctor_backend::repository::notification_repo;
use hellodoctor_backend::services::notification_scheduler;
use hellodoctor_backend::services::notification_transport::{
    NotificationTransport, PushOptions, PushOutcome,
};
use std::collections::HashMap;

/// Revoking by `push_token` must only ever disable rows owned by the
/// authenticated caller — the handler never accepts a client-supplied
/// recipient, and `device_tokens::disable_device` scopes its `UPDATE` by
/// `user_id` from `AuthContext`, not from the request body.
#[sqlx::test(migrations = "./migrations")]
async fn test_revoke_device_endpoint_is_owner_scoped(pool: PgPool) {
    let (app, pool, _state) = test_app_and_state(pool).await;
    let doctor1 = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let doctor2 = make_token(uid(DOCTOR2_USER_ID), "DOCTOR");

    let register = post(
        &app,
        "/api/v1/notifications/devices",
        Some(&doctor1),
        &serde_json::json!({"platform": "android", "push_token": "revoke-test-token-1"}),
    )
    .await;
    assert_eq!(register.status(), StatusCode::CREATED);

    // Doctor 2 tries to revoke doctor 1's token by push_token — must be a
    // no-op (0 rows disabled), never an error that would disclose the
    // token's existence or ownership.
    let cross_account_attempt = post(
        &app,
        "/api/v1/notifications/devices/revoke",
        Some(&doctor2),
        &serde_json::json!({"push_token": "revoke-test-token-1"}),
    )
    .await;
    assert_eq!(cross_account_attempt.status(), StatusCode::OK);
    let cross_body = json_body(cross_account_attempt).await;
    assert_eq!(cross_body["data"]["disabled_count"], 0);

    let (still_enabled,): (bool,) =
        sqlx::query_as("SELECT enabled FROM notification_device_tokens WHERE push_token = $1")
            .bind("revoke-test-token-1")
            .fetch_one(&pool)
            .await
            .unwrap();
    assert!(
        still_enabled,
        "a different account's revoke request must never disable this token"
    );

    // Doctor 1 revoking their own token must succeed and actually disable it.
    let own_revoke = post(
        &app,
        "/api/v1/notifications/devices/revoke",
        Some(&doctor1),
        &serde_json::json!({"push_token": "revoke-test-token-1"}),
    )
    .await;
    assert_eq!(own_revoke.status(), StatusCode::OK);
    let own_body = json_body(own_revoke).await;
    assert_eq!(own_body["data"]["disabled_count"], 1);

    let (enabled_after,): (bool,) =
        sqlx::query_as("SELECT enabled FROM notification_device_tokens WHERE push_token = $1")
            .bind("revoke-test-token-1")
            .fetch_one(&pool)
            .await
            .unwrap();
    assert!(!enabled_after);
}

/// Deterministic, non-network stand-in for the real FCM transport. Each
/// push_token is scripted to a fixed outcome so the scheduler's three state
/// transitions (sent / permanently rejected / transiently retried) can be
/// exercised without ever calling the real `fcm.googleapis.com` endpoint.
struct ScriptedTransport {
    outcomes: HashMap<String, PushOutcome>,
}

#[async_trait]
impl NotificationTransport for ScriptedTransport {
    fn is_configured(&self) -> bool {
        true
    }

    async fn send_push(
        &self,
        push_token: &str,
        _title: &str,
        _body: &str,
        _options: &PushOptions,
    ) -> PushOutcome {
        self.outcomes
            .get(push_token)
            .cloned()
            .unwrap_or(PushOutcome::Retryable {
                reason: "unscripted token in test".into(),
            })
    }
}

/// Exercises `notification_scheduler::run_push_delivery_pass` directly
/// (not through the 60-second background loop) against a scripted
/// transport covering all three provider outcomes in one pass: a
/// provider-accepted send marks the row `SENT_TO_PROVIDER`; an
/// `UNREGISTERED`-style permanent rejection disables that device token but
/// leaves the row retryable-exhausted as `FAILED`; a transient failure
/// leaves the row `FAILED` with a future `next_delivery_at` rather than
/// disabling anything.
#[sqlx::test(migrations = "./migrations")]
async fn test_push_delivery_pass_sent_permanent_and_retry_paths(pool: PgPool) {
    let (app, pool, mut state) = test_app_and_state(pool).await;

    let sent_user = UserId::from(uid(DOCTOR1_USER_ID));
    let permanent_user = UserId::from(uid(DOCTOR2_USER_ID));
    let retry_user = UserId::from(uid(PATIENT_USER_ID));

    // Registered through the real HTTP endpoint (as the registration test
    // suite already does) rather than by calling the repo layer directly
    // against `system_db` — that pool authenticates as
    // `hellodoctor_system_worker`, which only has UPDATE/SELECT on
    // `notification_device_tokens` (the delivery pass's own job), never
    // INSERT; only `hellodoctor_api`, via a user's own authenticated
    // transaction, may create a new device-token row.
    for (token_owner, push_token) in [
        (make_token(uid(DOCTOR1_USER_ID), "DOCTOR"), "token-sent"),
        (
            make_token(uid(DOCTOR2_USER_ID), "DOCTOR"),
            "token-permanent",
        ),
        (make_token(uid(PATIENT_USER_ID), "PATIENT"), "token-retry"),
    ] {
        let register = post(
            &app,
            "/api/v1/notifications/devices",
            Some(&token_owner),
            &serde_json::json!({"platform": "android", "push_token": push_token}),
        )
        .await;
        assert_eq!(register.status(), StatusCode::CREATED);
    }

    let sent_id = Uuid::new_v4();
    let permanent_id = Uuid::new_v4();
    let retry_id = Uuid::new_v4();
    for (id, user, key) in [
        (sent_id, sent_user, "scripted-sent"),
        (permanent_id, permanent_user, "scripted-permanent"),
        (retry_id, retry_user, "scripted-retry"),
    ] {
        assert!(notification_repo::insert_if_new(
            &pool,
            id,
            user,
            "SERVICE_ANNOUNCEMENT",
            "Test",
            "Test body",
            None,
            None,
            None,
            key,
            None,
        )
        .await
        .unwrap());
    }

    let mut outcomes = HashMap::new();
    outcomes.insert(
        "token-sent".to_string(),
        PushOutcome::SentToProvider {
            provider_message_id: Some("projects/x/messages/1".into()),
        },
    );
    outcomes.insert(
        "token-permanent".to_string(),
        PushOutcome::Permanent {
            reason: "FCM rejected the registration token (HTTP 404)".into(),
        },
    );
    outcomes.insert(
        "token-retry".to_string(),
        PushOutcome::Retryable {
            reason: "FCM transport is unavailable".into(),
        },
    );
    state.notification_transport = std::sync::Arc::new(ScriptedTransport { outcomes });

    notification_scheduler::run_push_delivery_pass(&state)
        .await
        .unwrap();

    let (sent_status,): (String,) =
        sqlx::query_as("SELECT delivery_status FROM notifications WHERE id = $1")
            .bind(sent_id)
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(sent_status, "SENT_TO_PROVIDER");

    let (permanent_status, permanent_token_enabled): (String, bool) = sqlx::query_as(
        "SELECT n.delivery_status, t.enabled FROM notifications n \
         JOIN notification_device_tokens t ON t.push_token = 'token-permanent' \
         WHERE n.id = $1",
    )
    .bind(permanent_id)
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(permanent_status, "FAILED");
    assert!(
        !permanent_token_enabled,
        "a provider-confirmed UNREGISTERED token must be disabled"
    );

    let (retry_status, retry_next_delivery): (String, Option<DateTime<Utc>>) =
        sqlx::query_as("SELECT delivery_status, next_delivery_at FROM notifications WHERE id = $1")
            .bind(retry_id)
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(retry_status, "FAILED");
    assert!(
        retry_next_delivery.is_some() && retry_next_delivery.unwrap() > Utc::now(),
        "a transient failure must be rescheduled, not treated as permanent"
    );
    let (retry_token_enabled,): (bool,) =
        sqlx::query_as("SELECT enabled FROM notification_device_tokens WHERE push_token = $1")
            .bind("token-retry")
            .fetch_one(&pool)
            .await
            .unwrap();
    assert!(
        retry_token_enabled,
        "a transient provider failure must never disable the device token"
    );
}

/// A short TTL alone would not have caught this: a `CONSULTATION_READY` row
/// that was fine when queued but whose appointment has since actually moved
/// to `IN_CONSULTATION` (someone already joined) must be suppressed at
/// dispatch time, never sent, and never retried — while the in-app inbox
/// row itself must still exist (history is retained).
#[sqlx::test(migrations = "./migrations")]
async fn test_push_delivery_pass_suppresses_stale_consultation_ready(pool: PgPool) {
    let (app, pool, mut state) = test_app_and_state(pool).await;
    let doctor_token = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let register = post(
        &app,
        "/api/v1/notifications/devices",
        Some(&doctor_token),
        &serde_json::json!({"platform": "android", "push_token": "ready-stale-token"}),
    )
    .await;
    assert_eq!(register.status(), StatusCode::CREATED);

    let (_slot, appointment_id) =
        insert_confirmed_appointment(&pool, Utc::now() + chrono::Duration::minutes(5)).await;
    let notification_id = Uuid::new_v4();
    assert!(notification_repo::insert_if_new(
        &pool,
        notification_id,
        UserId::from(uid(DOCTOR1_USER_ID)),
        "CONSULTATION_READY",
        "Consultation ready",
        "Your consultation is ready to join.",
        Some("APPOINTMENT"),
        Some(appointment_id),
        None,
        "stale-ready-test",
        None,
    )
    .await
    .unwrap());

    // The authoritative state changed after this was queued: someone already
    // joined, exactly the race the dispatch-time recheck exists to catch.
    sqlx::query("UPDATE appointments SET status='IN_CONSULTATION' WHERE id=$1")
        .bind(appointment_id)
        .execute(&pool)
        .await
        .unwrap();

    let mut outcomes = HashMap::new();
    outcomes.insert(
        "ready-stale-token".to_string(),
        PushOutcome::SentToProvider {
            provider_message_id: Some("should-never-be-used".into()),
        },
    );
    state.notification_transport = std::sync::Arc::new(ScriptedTransport { outcomes });
    notification_scheduler::run_push_delivery_pass(&state)
        .await
        .unwrap();

    let (status, error): (String, Option<String>) = sqlx::query_as(
        "SELECT delivery_status, last_delivery_error FROM notifications WHERE id = $1",
    )
    .bind(notification_id)
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(status, "SUPPRESSED");
    assert!(error.unwrap().contains("Suppressed"));
    // The row must still exist for in-app history — it was never deleted.
    let exists: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM notifications WHERE id=$1)")
        .bind(notification_id)
        .fetch_one(&pool)
        .await
        .unwrap();
    assert!(exists, "a suppressed dispatch must retain the inbox row");
}

/// Same concern for `CONSULTATION_REJOIN`: if the session has already
/// recovered (the participant rejoined) by the time a queued push is about
/// to go out, it must be suppressed rather than misleadingly inviting a
/// rejoin that already happened.
#[sqlx::test(migrations = "./migrations")]
async fn test_push_delivery_pass_suppresses_stale_consultation_rejoin(pool: PgPool) {
    let (app, pool, mut state) = test_app_and_state(pool).await;
    let patient_token = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let register = post(
        &app,
        "/api/v1/notifications/devices",
        Some(&patient_token),
        &serde_json::json!({"platform": "android", "push_token": "rejoin-stale-token"}),
    )
    .await;
    assert_eq!(register.status(), StatusCode::CREATED);

    let (appointment_id, _) = book_and_confirm(&app, &patient_token).await;
    let notification_id = Uuid::new_v4();
    assert!(notification_repo::insert_if_new(
        &pool,
        notification_id,
        UserId::from(uid(PATIENT_USER_ID)),
        "CONSULTATION_REJOIN",
        "Rejoin available",
        "Both participants have left the consultation room. Rejoin before the grace period ends to continue, or it will be marked interrupted.",
        Some("APPOINTMENT"),
        Some(appointment_id),
        None,
        "stale-rejoin-test",
        None,
    )
    .await
    .unwrap());

    // The session was never actually in GRACE_PERIOD here (recovery_state
    // defaults to 'NONE') — simulating "already recovered by dispatch time."

    let mut outcomes = HashMap::new();
    outcomes.insert(
        "rejoin-stale-token".to_string(),
        PushOutcome::SentToProvider {
            provider_message_id: Some("should-never-be-used".into()),
        },
    );
    state.notification_transport = std::sync::Arc::new(ScriptedTransport { outcomes });
    notification_scheduler::run_push_delivery_pass(&state)
        .await
        .unwrap();

    let (status, error): (String, Option<String>) = sqlx::query_as(
        "SELECT delivery_status, last_delivery_error FROM notifications WHERE id = $1",
    )
    .bind(notification_id)
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(status, "SUPPRESSED");
    assert!(error.unwrap().contains("Suppressed"));
}

/// Positive control: a `CONSULTATION_READY` notification whose appointment
/// is still genuinely eligible at dispatch time must still be sent normally
/// — the recheck must not false-positive-block the ordinary case.
#[sqlx::test(migrations = "./migrations")]
async fn test_push_delivery_pass_still_sends_genuinely_eligible_ready(pool: PgPool) {
    let (app, pool, mut state) = test_app_and_state(pool).await;
    let doctor_token = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let register = post(
        &app,
        "/api/v1/notifications/devices",
        Some(&doctor_token),
        &serde_json::json!({"platform": "android", "push_token": "ready-live-token"}),
    )
    .await;
    assert_eq!(register.status(), StatusCode::CREATED);

    let (_slot, appointment_id) =
        insert_confirmed_appointment(&pool, Utc::now() + chrono::Duration::minutes(5)).await;
    let notification_id = Uuid::new_v4();
    assert!(notification_repo::insert_if_new(
        &pool,
        notification_id,
        UserId::from(uid(DOCTOR1_USER_ID)),
        "CONSULTATION_READY",
        "Consultation ready",
        "Your consultation is ready to join.",
        Some("APPOINTMENT"),
        Some(appointment_id),
        None,
        "live-ready-test",
        None,
    )
    .await
    .unwrap());

    let mut outcomes = HashMap::new();
    outcomes.insert(
        "ready-live-token".to_string(),
        PushOutcome::SentToProvider {
            provider_message_id: Some("projects/x/messages/live".into()),
        },
    );
    state.notification_transport = std::sync::Arc::new(ScriptedTransport { outcomes });
    notification_scheduler::run_push_delivery_pass(&state)
        .await
        .unwrap();

    let (status,): (String,) =
        sqlx::query_as("SELECT delivery_status FROM notifications WHERE id = $1")
            .bind(notification_id)
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(status, "SENT_TO_PROVIDER");
}

// ---------------------------------------------------------------------------
// A campaign reached 2 of 7 accounts (production, 2026-12-23).
// ---------------------------------------------------------------------------

/// Signs `user` in on one more phone: a live sign-in of its own. Returns its
/// session family, access token and refresh token.
async fn sign_in_phone(pool: &PgPool, user: Uuid, role: &str) -> (Uuid, String, String) {
    let (family, refresh) = (Uuid::new_v4(), Uuid::new_v4().to_string());
    add_session(pool, user, family, &refresh).await;
    let access = hellodoctor_backend::crypto::create_access_token(
        user,
        role,
        family,
        TEST_JWT_PRIVATE_KEY_B64,
    )
    .unwrap();
    (family, access, refresh)
}

async fn add_session(pool: &PgPool, user: Uuid, family: Uuid, refresh: &str) {
    sqlx::query("INSERT INTO auth_sessions(id,user_id,token_family_id,refresh_token_hash,created_at,last_used_at,expires_at) VALUES(gen_random_uuid(),$1,$2,$3,NOW(),NOW(),NOW()+INTERVAL '7 days')")
        .bind(user)
        .bind(family)
        .bind(hellodoctor_backend::crypto::hash_code(refresh))
        .execute(pool)
        .await
        .unwrap();
}

async fn register_phone(app: &axum::Router, access: &str, device: Uuid, push_token: &str) {
    let response = post(
        app,
        "/api/v1/notifications/devices",
        Some(access),
        &serde_json::json!({"platform": "android", "device_id": device, "push_token": push_token}),
    )
    .await;
    assert_eq!(response.status(), StatusCode::CREATED, "{push_token}");
}

/// Every registered phone as (push token, account, gets pushes).
async fn phones(pool: &PgPool) -> Vec<(String, Uuid, bool)> {
    sqlx::query_as(
        "SELECT push_token,user_id,enabled FROM notification_device_tokens ORDER BY push_token",
    )
    .fetch_all(pool)
    .await
    .unwrap()
}

/// The phone's push token stays the same when another account signs in on it.
/// That registration used to be refused, so the phone got no pushes at all.
#[sqlx::test(migrations = "./migrations")]
async fn test_phone_moves_to_the_account_signed_in_on_it(pool: PgPool) {
    let (app, pool, _state) = test_app_and_state(pool).await;
    let (doctor, patient) = (uid(DOCTOR1_USER_ID), uid(PATIENT_USER_ID));
    let doctor_access = make_token(doctor, "DOCTOR");
    let patient_access = make_token(patient, "PATIENT");
    register_phone(&app, &doctor_access, Uuid::new_v4(), "a-other-phone").await;
    register_phone(&app, &doctor_access, Uuid::new_v4(), "b-shared-phone").await;

    // The apps forget the device id at sign-out: same push token, new id.
    let shared = Uuid::new_v4();
    register_phone(&app, &patient_access, shared, "b-shared-phone").await;
    assert_eq!(
        phones(&pool).await,
        [
            ("a-other-phone".to_string(), doctor, true),
            ("b-shared-phone".to_string(), patient, true),
        ],
        "the phone moves; the first account's other phone stays"
    );

    // Same device id, new push token, back to the first account.
    register_phone(&app, &doctor_access, shared, "c-shared-phone").await;
    // The same account again: an ordinary app restart.
    register_phone(&app, &doctor_access, shared, "c-shared-phone").await;
    assert_eq!(
        phones(&pool).await,
        [
            ("a-other-phone".to_string(), doctor, true),
            ("c-shared-phone".to_string(), doctor, true),
        ]
    );
}

/// A campaign that failed because the account had no phone registered goes out
/// once when one registers. Nothing else is sent again.
#[sqlx::test(migrations = "./migrations")]
async fn test_missed_campaign_goes_out_when_a_phone_registers(pool: PgPool) {
    let (app, pool, mut state) = test_app_and_state(pool).await;
    let (patient, doctor) = (uid(PATIENT_USER_ID), uid(DOCTOR1_USER_ID));
    for (key, owner, kind, change) in [
        ("missed", patient, "ADMIN_CAMPAIGN", "read_at=NULL"),
        ("read-in-app", patient, "ADMIN_CAMPAIGN", "read_at=NOW()"),
        (
            "maybe-sent",
            patient,
            "ADMIN_CAMPAIGN",
            "delivery_uncertain=TRUE",
        ),
        (
            "still-retrying",
            patient,
            "ADMIN_CAMPAIGN",
            "next_delivery_at=NOW()+INTERVAL '1 hour'",
        ),
        (
            "too-old",
            patient,
            "ADMIN_CAMPAIGN",
            "created_at=NOW()-INTERVAL '4 days'",
        ),
        (
            "other-type",
            patient,
            "SERVICE_ANNOUNCEMENT",
            "read_at=NULL",
        ),
        ("other-account", doctor, "ADMIN_CAMPAIGN", "read_at=NULL"),
    ] {
        assert!(notification_repo::insert_if_new(
            &pool,
            Uuid::new_v4(),
            UserId::from(owner),
            kind,
            "Test",
            "Test body",
            None,
            None,
            None,
            key,
            None,
        )
        .await
        .unwrap());
        sqlx::query(&format!(
            "UPDATE notifications SET delivery_status='FAILED',delivery_attempts=5,\
             last_delivery_error='FCM delivery retry budget exhausted',{change} WHERE dedup_key='{key}'"
        ))
        .execute(&pool)
        .await
        .unwrap();
    }
    state.notification_transport = std::sync::Arc::new(ScriptedTransport {
        outcomes: HashMap::from([(
            "patient-phone".to_string(),
            PushOutcome::SentToProvider {
                provider_message_id: None,
            },
        )]),
    });
    let sent = || async {
        sqlx::query_scalar::<_, String>(
            "SELECT dedup_key FROM notifications WHERE delivery_status='SENT_TO_PROVIDER' ORDER BY 1",
        )
        .fetch_all(&pool)
        .await
        .unwrap()
    };

    notification_scheduler::run_push_delivery_pass(&state)
        .await
        .unwrap();
    assert!(sent().await.is_empty(), "no phone is registered yet");

    let access = make_token(patient, "PATIENT");
    let device = Uuid::new_v4();
    register_phone(&app, &access, device, "patient-phone").await;
    notification_scheduler::run_push_delivery_pass(&state)
        .await
        .unwrap();
    assert_eq!(sent().await, ["missed"]);

    // An app restart registers again and must not send it a second time.
    register_phone(&app, &access, device, "patient-phone").await;
    let waiting: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM notifications WHERE delivery_status='CREATED'")
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(waiting, 0);
}

/// Signing out used to mute every phone of the account.
#[sqlx::test(migrations = "./migrations")]
async fn test_signing_out_mutes_only_the_phones_signed_out(pool: PgPool) {
    let (app, pool, _state) = test_app_and_state(pool).await;
    let user = uid(DOCTOR1_USER_ID);
    let (_, access_a, refresh_a) = sign_in_phone(&pool, user, "DOCTOR").await;
    let (family_b, access_b, _) = sign_in_phone(&pool, user, "DOCTOR").await;
    let (family_c, access_c, _) = sign_in_phone(&pool, user, "DOCTOR").await;
    register_phone(&app, &access_a, Uuid::new_v4(), "phone-a").await;
    register_phone(&app, &access_b, Uuid::new_v4(), "phone-b").await;
    register_phone(&app, &access_c, Uuid::new_v4(), "phone-c").await;
    // Registered before the sign-in was recorded.
    sqlx::query("INSERT INTO notification_device_tokens(user_id,platform,push_token) VALUES($1,'ANDROID','phone-old')")
        .bind(user)
        .execute(&pool)
        .await
        .unwrap();
    // Nobody has opened phone C since its session expired.
    sqlx::query("UPDATE auth_sessions SET created_at=NOW()-INTERVAL '9 days',expires_at=NOW()-INTERVAL '2 days' WHERE token_family_id=$1")
        .bind(family_c)
        .execute(&pool)
        .await
        .unwrap();
    // Phone B's session has rotated since it registered.
    sqlx::query("UPDATE auth_sessions SET rotated_at=NOW() WHERE token_family_id=$1")
        .bind(family_b)
        .execute(&pool)
        .await
        .unwrap();
    add_session(&pool, user, family_b, "phone-b-rotated").await;
    let muted = || async {
        phones(&pool)
            .await
            .into_iter()
            .filter(|(_, _, enabled)| !enabled)
            .map(|(phone, _, _)| phone)
            .collect::<Vec<_>>()
    };

    let logout = post(
        &app,
        "/api/v1/auth/logout",
        None,
        &serde_json::json!({ "refresh_token": refresh_a }),
    )
    .await;
    assert_eq!(logout.status(), StatusCode::OK);
    assert_eq!(muted().await, ["phone-a"]);

    // A password change on phone B signs every other phone out.
    let change = post(
        &app,
        "/api/v1/auth/change-password",
        Some(&access_b),
        &serde_json::json!({
            "current_password": SEED_DOCTOR1_PASSWORD,
            "new_password": "Str0ng!NewPassw0rd",
        }),
    )
    .await;
    assert_eq!(change.status(), StatusCode::OK);
    assert_eq!(muted().await, ["phone-a", "phone-c", "phone-old"]);
}

/// A registration still on its way when the phone signs out must not switch
/// that phone's pushes back on.
#[sqlx::test(migrations = "./migrations")]
async fn test_registration_that_overlaps_a_sign_out_stays_muted(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    let user = uid(DOCTOR1_USER_ID);
    let (family, _, refresh) = sign_in_phone(&pool, user, "DOCTOR").await;
    let session: Uuid = sqlx::query_scalar("SELECT id FROM auth_sessions WHERE token_family_id=$1")
        .bind(family)
        .fetch_one(&pool)
        .await
        .unwrap();
    // The request passed the session check, then the sign-out finished first.
    let ctx = hellodoctor_backend::auth_context::AuthContext {
        user_id: user.into(),
        role: UserRole::Doctor,
        permissions: vec![],
        session_id: Some(session),
        request_id: None,
    };
    let logout = post(
        &app,
        "/api/v1/auth/logout",
        None,
        &serde_json::json!({ "refresh_token": refresh }),
    )
    .await;
    assert_eq!(logout.status(), StatusCode::OK);
    let late = hellodoctor_backend::services::NotificationService::register_device(
        &state,
        &ctx,
        Uuid::new_v4(),
        "ANDROID",
        "late-phone",
    )
    .await;
    assert!(late.is_err());
    assert_eq!(
        phones(&pool).await,
        [("late-phone".to_string(), user, false)]
    );
}

/// Production got the triggers by hand before this migration existed, so it
/// must run on a database that already has them, or the backend cannot start.
#[sqlx::test(migrations = "./migrations")]
async fn test_campaign_push_migration_runs_on_an_already_patched_database(pool: PgPool) {
    sqlx::raw_sql(include_str!(
        "../../migrations/20261224000001_campaign_push_every_phone.up.sql"
    ))
    .execute(&pool)
    .await
    .unwrap();
    let triggers: Vec<String> = sqlx::query_scalar(
        "SELECT tgname::text FROM pg_trigger \
          WHERE tgrelid='notification_device_tokens'::regclass AND NOT tgisinternal ORDER BY 1",
    )
    .fetch_all(&pool)
    .await
    .unwrap();
    assert_eq!(
        triggers,
        ["notification_device_claim", "notification_device_requeue"]
    );
}
