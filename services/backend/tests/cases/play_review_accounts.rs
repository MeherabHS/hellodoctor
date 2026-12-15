//! Google Play review accounts (docs/PLAY_REVIEW_ACCESS.md; migration
//! `20261222000027_play_review_accounts`): a flagged and listed account signs
//! in with a fixed code and no email, every such step is audited, and review
//! accounts and real users never see or reach each other.

use super::peer_navigators::approved_peer_with_slots;
use super::*;
use hellodoctor_backend::config::PlayReviewLogin;

const REVIEW_CODE: &str = "730418";
const REVIEW_PASSWORD: &str = "Play-Review-2026!";

fn unique_email(label: &str) -> String {
    format!("{label}.{}@example.test", Uuid::new_v4().simple())
}

fn review_config(emails: &[&str], until: DateTime<Utc>) -> AppConfig {
    let mut config = test_config();
    // No debug code in responses: the fixed code must be the only way in.
    config.dev_auth_otp_enabled = false;
    config.play_review = Some(PlayReviewLogin {
        emails: emails.iter().map(|e| e.to_lowercase()).collect(),
        code: REVIEW_CODE.into(),
        until,
    });
    config
}

async fn app_with(
    pool: PgPool,
    config: AppConfig,
) -> (axum::Router, PgPool, Arc<CaptureTransport>) {
    let (_, pool, mut state) = test_app_and_state_with_config(pool, config).await;
    let transport = capture_transport();
    state.email_transport = transport.clone();
    (
        hellodoctor_backend::api::create_router(state),
        pool,
        transport,
    )
}

async fn set_credentials(pool: &PgPool, user_id: &str, email: &str) {
    let hash = hellodoctor_backend::crypto::hash_password(REVIEW_PASSWORD).unwrap();
    sqlx::query("UPDATE users SET email=$1, password_hash=$2 WHERE id=$3")
        .bind(email)
        .bind(hash)
        .bind(uid(user_id))
        .execute(pool)
        .await
        .unwrap();
}

async fn flag(pool: &PgPool, user_id: Uuid) {
    sqlx::query("UPDATE users SET is_play_review = true WHERE id = $1")
        .bind(user_id)
        .execute(pool)
        .await
        .unwrap();
}

async fn fixed_code_audits(pool: &PgPool, user_id: &str) -> i64 {
    sqlx::query_scalar(
        "SELECT count(*) FROM audit_events WHERE action = 'PLAY_REVIEW_FIXED_CODE' AND actor_id = $1",
    )
    .bind(uid(user_id))
    .fetch_one(pool)
    .await
    .unwrap()
}

fn emails_to(transport: &CaptureTransport, email: &str) -> usize {
    transport
        .sent
        .lock()
        .unwrap()
        .iter()
        .filter(|(to, ..)| to == email)
        .count()
}

/// Patient password step; returns the challenge response body.
async fn patient_login(
    app: &axum::Router,
    email: &str,
    password: &str,
) -> axum::http::Response<Body> {
    post(
        app,
        "/api/v1/auth/patient/login",
        None,
        &serde_json::json!({"email": email, "password": password}),
    )
    .await
}

async fn patient_verify(
    app: &axum::Router,
    challenge: &Value,
    code: &str,
) -> axum::http::Response<Body> {
    post(
        app,
        "/api/v1/auth/patient/verify-otp",
        None,
        &serde_json::json!({"challenge_token": challenge, "otp_code": code}),
    )
    .await
}

fn ids(body: &Value) -> Vec<String> {
    body["data"]
        .as_array()
        .unwrap_or_else(|| panic!("expected a list in `data`, got: {body}"))
        .iter()
        .map(|d| d["id"].as_str().unwrap().to_string())
        .collect()
}

#[sqlx::test(migrations = "./migrations")]
async fn review_patient_signs_in_with_the_fixed_code_without_an_email(pool: PgPool) {
    let email = unique_email("review.patient");
    let (app, pool, transport) = app_with(
        pool,
        review_config(&[email.as_str()], Utc::now() + Duration::days(30)),
    )
    .await;
    set_credentials(&pool, PATIENT_USER_ID, &email).await;
    flag(&pool, uid(PATIENT_USER_ID)).await;

    // The password is still checked first.
    let wrong = patient_login(&app, &email, "Wrong-Password-2026!").await;
    assert!(wrong.status().is_client_error());
    assert_eq!(fixed_code_audits(&pool, PATIENT_USER_ID).await, 0);

    let started = patient_login(&app, &email, REVIEW_PASSWORD).await;
    assert_eq!(started.status(), StatusCode::OK);
    let started = json_body(started).await;
    assert!(started["data"]["debug_otp_code"].is_null());
    let challenge = started["data"]["challenge_token"].clone();
    assert_eq!(emails_to(&transport, &email), 0, "no email is sent");
    assert_eq!(fixed_code_audits(&pool, PATIENT_USER_ID).await, 1);

    // A wrong code is still a failed attempt.
    assert!(patient_verify(&app, &challenge, "284913")
        .await
        .status()
        .is_client_error());
    let signed_in = patient_verify(&app, &challenge, REVIEW_CODE).await;
    assert_eq!(signed_in.status(), StatusCode::OK);
    let signed_in = json_body(signed_in).await;
    assert_eq!(signed_in["data"]["user"]["role"], "PATIENT");
    assert!(signed_in["data"]["access_token"].is_string());

    // Audited, but not an Admin incident: the sign-in is expected.
    tokio::time::sleep(std::time::Duration::from_millis(400)).await;
    let incidents: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM system_error_logs \
         WHERE error_message LIKE '%Google Play review account sign-in%'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(incidents, 0, "review sign-ins must not become incidents");

    // The challenge is single use.
    assert!(patient_verify(&app, &challenge, REVIEW_CODE)
        .await
        .status()
        .is_client_error());
}

#[sqlx::test(migrations = "./migrations")]
async fn review_challenge_keeps_the_attempt_limit(pool: PgPool) {
    let email = unique_email("review.limit");
    let (app, pool, _) = app_with(
        pool,
        review_config(&[email.as_str()], Utc::now() + Duration::days(30)),
    )
    .await;
    set_credentials(&pool, PATIENT_USER_ID, &email).await;
    flag(&pool, uid(PATIENT_USER_ID)).await;
    let started = json_body(patient_login(&app, &email, REVIEW_PASSWORD).await).await;
    let challenge = started["data"]["challenge_token"].clone();
    for wrong in ["284913", "591027", "640218"] {
        assert!(patient_verify(&app, &challenge, wrong)
            .await
            .status()
            .is_client_error());
    }
    assert!(
        patient_verify(&app, &challenge, REVIEW_CODE)
            .await
            .status()
            .is_client_error(),
        "after three wrong codes even the right one is refused"
    );
}

#[sqlx::test(migrations = "./migrations")]
async fn listed_but_unflagged_account_gets_a_normal_email_code(pool: PgPool) {
    let email = unique_email("listed.only");
    let (app, pool, transport) = app_with(
        pool,
        review_config(&[email.as_str()], Utc::now() + Duration::days(30)),
    )
    .await;
    set_credentials(&pool, PATIENT_USER_ID, &email).await;
    let started = patient_login(&app, &email, REVIEW_PASSWORD).await;
    assert_eq!(started.status(), StatusCode::OK);
    let challenge = json_body(started).await["data"]["challenge_token"].clone();
    assert_eq!(emails_to(&transport, &email), 1, "a real code is emailed");
    assert_eq!(fixed_code_audits(&pool, PATIENT_USER_ID).await, 0);
    assert!(patient_verify(&app, &challenge, REVIEW_CODE)
        .await
        .status()
        .is_client_error());
}

#[sqlx::test(migrations = "./migrations")]
async fn flagged_but_unlisted_account_gets_a_normal_email_code(pool: PgPool) {
    let email = unique_email("flagged.only");
    let listed = unique_email("someone.else");
    let (app, pool, transport) = app_with(
        pool,
        review_config(&[listed.as_str()], Utc::now() + Duration::days(30)),
    )
    .await;
    set_credentials(&pool, PATIENT_USER_ID, &email).await;
    flag(&pool, uid(PATIENT_USER_ID)).await;
    let started = patient_login(&app, &email, REVIEW_PASSWORD).await;
    assert_eq!(started.status(), StatusCode::OK);
    let challenge = json_body(started).await["data"]["challenge_token"].clone();
    assert_eq!(emails_to(&transport, &email), 1);
    assert_eq!(fixed_code_audits(&pool, PATIENT_USER_ID).await, 0);
    assert!(patient_verify(&app, &challenge, REVIEW_CODE)
        .await
        .status()
        .is_client_error());
}

#[sqlx::test(migrations = "./migrations")]
async fn fixed_code_stops_when_the_review_window_closes(pool: PgPool) {
    let email = unique_email("review.closed");
    let (app, pool, transport) = app_with(
        pool,
        review_config(&[email.as_str()], Utc::now() - Duration::minutes(1)),
    )
    .await;
    set_credentials(&pool, PATIENT_USER_ID, &email).await;
    flag(&pool, uid(PATIENT_USER_ID)).await;
    let started = patient_login(&app, &email, REVIEW_PASSWORD).await;
    assert_eq!(started.status(), StatusCode::OK);
    let challenge = json_body(started).await["data"]["challenge_token"].clone();
    assert_eq!(emails_to(&transport, &email), 1);
    assert_eq!(fixed_code_audits(&pool, PATIENT_USER_ID).await, 0);
    assert!(patient_verify(&app, &challenge, REVIEW_CODE)
        .await
        .status()
        .is_client_error());
}

#[sqlx::test(migrations = "./migrations")]
async fn review_doctor_signs_in_to_the_care_app_with_the_fixed_code(pool: PgPool) {
    let email = unique_email("review.doctor");
    let (app, pool, transport) = app_with(
        pool,
        review_config(&[email.as_str()], Utc::now() + Duration::days(30)),
    )
    .await;
    set_credentials(&pool, DOCTOR2_USER_ID, &email).await;
    flag(&pool, uid(DOCTOR2_USER_ID)).await;
    let started = post(
        &app,
        "/api/v1/auth/care/login",
        None,
        &serde_json::json!({"email": email, "password": REVIEW_PASSWORD}),
    )
    .await;
    assert_eq!(started.status(), StatusCode::OK);
    let started = json_body(started).await;
    assert!(started["data"]["debug_otp_code"].is_null());
    assert_eq!(emails_to(&transport, &email), 0);
    let verified = post(
        &app,
        "/api/v1/auth/care/verify-otp",
        None,
        &serde_json::json!({
            "session_token": started["data"]["session_token"],
            "otp_code": REVIEW_CODE
        }),
    )
    .await;
    assert_eq!(verified.status(), StatusCode::OK);
    assert_eq!(json_body(verified).await["data"]["user"]["role"], "DOCTOR");
    let role: String = sqlx::query_scalar(
        "SELECT actor_role::text FROM audit_events WHERE action = 'PLAY_REVIEW_FIXED_CODE' AND actor_id = $1",
    )
    .bind(uid(DOCTOR2_USER_ID))
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(role, "DOCTOR");
}

#[sqlx::test(migrations = "./migrations")]
async fn review_doctors_and_real_patients_never_meet(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    flag(&pool, uid(DOCTOR2_USER_ID)).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let real_doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let review_doctor = make_token(uid(DOCTOR2_USER_ID), "DOCTOR");

    let start = Utc::now() + Duration::days(30) + Duration::minutes(60);
    let made = post(
        &app,
        "/api/v1/doctor/slots",
        Some(&review_doctor),
        &serde_json::json!({"start_time": start, "end_time": start + Duration::minutes(10)}),
    )
    .await;
    assert_eq!(made.status(), StatusCode::CREATED);
    let review_slot = json_body(made).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    let real_slot = schedule_slot_fixture(&app, &pool, "AVAILABLE", 0).await;

    // A real patient never sees or books the review doctor.
    let listed = ids(&json_body(get(&app, "/api/v1/doctors", Some(&patient)).await).await);
    assert!(listed.contains(&DOCTOR1_PROFILE_ID.to_string()));
    assert!(!listed.contains(&DOCTOR2_PROFILE_ID.to_string()));
    assert_eq!(
        get(
            &app,
            &format!("/api/v1/doctors/{DOCTOR2_PROFILE_ID}"),
            Some(&patient)
        )
        .await
        .status(),
        StatusCode::NOT_FOUND
    );
    let slots = json_body(
        get(
            &app,
            &format!("/api/v1/doctors/{DOCTOR2_PROFILE_ID}/slots"),
            Some(&patient),
        )
        .await,
    )
    .await;
    assert!(slots["data"].as_array().unwrap().is_empty());
    let booking = |doctor: &str, slot: &str| serde_json::json!({"doctor_id": doctor, "slot_id": slot, "modality": "VIDEO"});
    assert_eq!(
        post_idem(
            &app,
            "/api/v1/appointments/book",
            Some(&patient),
            &booking(DOCTOR2_PROFILE_ID, &review_slot),
            &Uuid::new_v4().to_string()
        )
        .await
        .status(),
        StatusCode::NOT_FOUND
    );

    // A real patient's question is invisible to the review doctor, who cannot answer it.
    let asked = post(
        &app,
        "/api/v1/patients/me/qna/questions",
        Some(&patient),
        &serde_json::json!({"question_text": "How long should I wait between doses?"}),
    )
    .await;
    assert_eq!(asked.status(), StatusCode::CREATED);
    let real_question = json_body(asked).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    let seen_by = |token: String| {
        let app = app.clone();
        async move {
            ids(&json_body(get(&app, "/api/v1/doctor/qna/questions", Some(&token)).await).await)
        }
    };
    assert!(seen_by(real_doctor.clone()).await.contains(&real_question));
    assert!(!seen_by(review_doctor.clone())
        .await
        .contains(&real_question));
    let answer =
        serde_json::json!({"answer_text": "Follow the schedule on your prescription label."});
    assert_eq!(
        post(
            &app,
            &format!("/api/v1/doctor/qna/questions/{real_question}/answers"),
            Some(&review_doctor),
            &answer
        )
        .await
        .status(),
        StatusCode::CONFLICT
    );

    // The review doctor cannot publish an article to real patients.
    let draft = post(
        &app,
        "/api/v1/doctor/articles",
        Some(&review_doctor),
        &serde_json::json!({"creation_key": Uuid::new_v4().to_string(), "content": {
            "title": "Synthetic review article", "summary": "Synthetic summary",
            "body": "Synthetic educational body text.", "references_list": ["Synthetic reference"]}}),
    )
    .await;
    assert_eq!(draft.status(), StatusCode::OK);
    let draft_id = json_body(draft).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    assert_eq!(
        post(
            &app,
            &format!("/api/v1/doctor/articles/{draft_id}/publish"),
            Some(&review_doctor),
            &serde_json::json!({"version": 1})
        )
        .await
        .status(),
        StatusCode::FORBIDDEN
    );
    let status: String =
        sqlx::query_scalar("SELECT status::text FROM doctor_articles WHERE id = $1")
            .bind(uid(&draft_id))
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(status, "DRAFT");

    // Once the patient is a review account, only the review doctor is there.
    flag(&pool, uid(PATIENT_USER_ID)).await;
    let listed = ids(&json_body(get(&app, "/api/v1/doctors", Some(&patient)).await).await);
    assert_eq!(listed, vec![DOCTOR2_PROFILE_ID.to_string()]);
    assert_eq!(
        post_idem(
            &app,
            "/api/v1/appointments/book",
            Some(&patient),
            &booking(DOCTOR1_PROFILE_ID, &real_slot.to_string()),
            &Uuid::new_v4().to_string()
        )
        .await
        .status(),
        StatusCode::NOT_FOUND
    );
    let real_slot_status: String =
        sqlx::query_scalar("SELECT status::text FROM doctor_schedule_slots WHERE id = $1")
            .bind(real_slot)
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(
        real_slot_status, "AVAILABLE",
        "the real doctor's slot is untouched"
    );
    assert_eq!(
        post_idem(
            &app,
            "/api/v1/appointments/book",
            Some(&patient),
            &booking(DOCTOR2_PROFILE_ID, &review_slot),
            &Uuid::new_v4().to_string()
        )
        .await
        .status(),
        StatusCode::CREATED
    );

    // A review patient's question only reaches the review doctor, and its
    // answer never reaches real patients.
    let asked = post(
        &app,
        "/api/v1/patients/me/qna/questions",
        Some(&patient),
        &serde_json::json!({"question_text": "Is this app working for the reviewer?"}),
    )
    .await;
    assert_eq!(asked.status(), StatusCode::CREATED);
    let review_question = json_body(asked).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    let cohort: bool =
        sqlx::query_scalar("SELECT review_cohort FROM health_questions WHERE id = $1")
            .bind(uid(&review_question))
            .fetch_one(&pool)
            .await
            .unwrap();
    assert!(cohort);
    assert!(!seen_by(real_doctor.clone())
        .await
        .contains(&review_question));
    assert_eq!(
        post(
            &app,
            &format!("/api/v1/doctor/qna/questions/{review_question}/answers"),
            Some(&real_doctor),
            &answer
        )
        .await
        .status(),
        StatusCode::CONFLICT
    );
    assert!(seen_by(review_doctor.clone())
        .await
        .contains(&review_question));
    assert_eq!(
        post(
            &app,
            &format!("/api/v1/doctor/qna/questions/{review_question}/answers"),
            Some(&review_doctor),
            &answer
        )
        .await
        .status(),
        StatusCode::CREATED
    );
    let real_patient = token_for_real_role(&pool, "PATIENT").await;
    let feed = |token: String| {
        let app = app.clone();
        async move {
            ids(
                &json_body(get(&app, "/api/v1/patients/me/qna/questions", Some(&token)).await)
                    .await,
            )
        }
    };
    assert!(!feed(real_patient).await.contains(&review_question));
    assert!(feed(patient.clone()).await.contains(&review_question));
}

#[sqlx::test(migrations = "./migrations")]
async fn review_peer_navigators_and_real_patients_never_meet(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let email = unique_email("review.peer");
    let (peer, peer_id, slots) =
        approved_peer_with_slots(&app, &pool, &email, "+254711220091", 2).await;
    let peer_user: Uuid = sqlx::query_scalar("SELECT user_id FROM peer_profiles WHERE id = $1")
        .bind(uid(&peer_id))
        .fetch_one(&pool)
        .await
        .unwrap();
    flag(&pool, peer_user).await;
    flag(&pool, uid(DOCTOR2_USER_ID)).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let request = |slot: &str| serde_json::json!({"slot_id": slot, "support_type": "CHAT", "topic": "Staying on track with my PrEP"});

    assert!(
        !ids(&json_body(get(&app, "/api/v1/peers", Some(&patient)).await).await).contains(&peer_id)
    );
    let open = json_body(
        get(
            &app,
            &format!("/api/v1/peers/{peer_id}/slots"),
            Some(&patient),
        )
        .await,
    )
    .await;
    assert!(open["data"].as_array().unwrap().is_empty());
    assert_eq!(
        post(
            &app,
            "/api/v1/peer-requests",
            Some(&patient),
            &request(&slots[0])
        )
        .await
        .status(),
        StatusCode::CONFLICT
    );

    // The review Peer Navigator can only refer to review doctors.
    let referral = get(&app, "/api/v1/peer/referral-doctors", Some(&peer)).await;
    let status = referral.status();
    let referral = json_body(referral).await;
    assert_eq!(status, StatusCode::OK, "referral list: {referral}");
    let referral = ids(&referral);
    assert_eq!(referral, vec![DOCTOR2_PROFILE_ID.to_string()]);

    flag(&pool, uid(PATIENT_USER_ID)).await;
    assert_eq!(
        ids(&json_body(get(&app, "/api/v1/peers", Some(&patient)).await).await),
        vec![peer_id.clone()]
    );
    assert_eq!(
        post(
            &app,
            "/api/v1/peer-requests",
            Some(&patient),
            &request(&slots[0])
        )
        .await
        .status(),
        StatusCode::CREATED
    );
}

#[sqlx::test(migrations = "./migrations")]
async fn review_flag_is_out_of_the_api_roles_reach_and_cohorts_are_fixed(pool: PgPool) {
    let (_app, pool) = test_app(pool).await;
    let privileges: (bool, bool) = sqlx::query_as(
        "SELECT has_column_privilege('hellodoctor_api','users','is_play_review','SELECT'), \
                has_column_privilege('hellodoctor_api','users','is_play_review','UPDATE')",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(privileges, (false, false));

    // A question records its author's group, and that never changes.
    flag(&pool, uid(PATIENT_USER_ID)).await;
    let id = Uuid::new_v4();
    sqlx::query(
        "INSERT INTO health_questions (id, author_patient_id, question_text, status, created_at, updated_at, review_cohort) \
         VALUES ($1, $2, 'Synthetic question', 'OPEN', now(), now(), false)",
    )
    .bind(id)
    .bind(uid(PATIENT_PROFILE_ID))
    .execute(&pool)
    .await
    .unwrap();
    let cohort = |pool: PgPool| async move {
        sqlx::query_scalar::<_, bool>("SELECT review_cohort FROM health_questions WHERE id = $1")
            .bind(id)
            .fetch_one(&pool)
            .await
            .unwrap()
    };
    assert!(
        cohort(pool.clone()).await,
        "set from the author, not the insert"
    );
    sqlx::query("UPDATE health_questions SET review_cohort = false WHERE id = $1")
        .bind(id)
        .execute(&pool)
        .await
        .unwrap();
    assert!(cohort(pool.clone()).await, "never changes after insert");
}
