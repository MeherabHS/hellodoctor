//! Open questions on the PEER channel (migration
//! `20261224000002_peer_open_questions`): the same rules as the doctors'
//! questions, but a question asked of Peer Navigators only ever reaches them
//! and only ever gets their answer, and the other way round.

use super::peer_navigators::approved_peer_with_slots;
use super::*;
use serde_json::json;

const ASK: &str = "/api/v1/patients/me/qna/questions";
const PEER_LIST: &str = "/api/v1/peer/qna/questions";
const DOCTOR_LIST: &str = "/api/v1/doctor/qna/questions";

async fn ask(app: &axum::Router, patient: &str, body: Value) -> String {
    let asked = post(app, ASK, Some(patient), &body).await;
    assert_eq!(asked.status(), StatusCode::CREATED);
    json_body(asked).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string()
}

async fn ask_peers(app: &axum::Router, patient: &str) -> String {
    let body = json!({"question_text": "How do you remember your medicine?", "channel": "PEER"});
    ask(app, patient, body).await
}

/// The question as listed at `uri`, if it is there.
async fn listed(app: &axum::Router, token: &str, uri: &str, question: &str) -> Option<Value> {
    let response = get(app, uri, Some(token)).await;
    assert_eq!(response.status(), StatusCode::OK, "{uri}");
    json_body(response).await["data"]
        .as_array()
        .unwrap()
        .iter()
        .find(|q| q["id"] == question)
        .cloned()
}

async fn reply(app: &axum::Router, token: &str, list: &str, question: &str) -> StatusCode {
    let uri = format!("{list}/{question}/answers");
    let body = json!({"answer_text": "I set an alarm and tell a friend."});
    post(app, &uri, Some(token), &body).await.status()
}

async fn stored_answers(pool: &PgPool, question: &str) -> (i64, String) {
    sqlx::query_as(
        "SELECT (SELECT count(*) FROM health_answers a WHERE a.question_id = q.id), q.status \
         FROM health_questions q WHERE q.id = $1",
    )
    .bind(uid(question))
    .fetch_one(pool)
    .await
    .unwrap()
}

/// A transaction as the API opens it for a signed-in user.
async fn as_caller(
    api: &PgPool,
    role: &str,
    user: Uuid,
) -> sqlx::Transaction<'static, sqlx::Postgres> {
    let mut tx = api.begin().await.unwrap();
    sqlx::query(
        "SELECT set_config('app.current_role',$1,true), set_config('app.current_user_id',$2,true)",
    )
    .bind(role)
    .bind(user.to_string())
    .execute(&mut *tx)
    .await
    .unwrap();
    tx
}

/// Edge cases 2027-01-01, EC-10: newer answered questions pushed a waiting one
/// off the first page, for doctors and for the patient who asked.
#[sqlx::test(migrations = "./migrations")]
async fn a_waiting_question_stays_first(pool: PgPool) {
    let (app, _pool) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let waiting = ask(&app, &patient, json!({"question_text": "Is PrEP safe?"})).await;
    for n in 0..3 {
        let text = format!("Newer question {n}?");
        let newer = ask(&app, &patient, json!({"question_text": text})).await;
        assert_eq!(
            reply(&app, &doctor, DOCTOR_LIST, &newer).await,
            StatusCode::CREATED
        );
    }
    let all = format!("{DOCTOR_LIST}?status=ALL&limit=2");
    let own = format!("{ASK}?include_own_open=true&limit=2");
    assert!(listed(&app, &doctor, &all, &waiting).await.is_some());
    assert!(listed(&app, &patient, &own, &waiting).await.is_some());
    // The next page goes on where the first one ended.
    for uri in [format!("{all}&offset=2"), format!("{own}&offset=2")] {
        let token = if uri.contains("doctor") {
            &doctor
        } else {
            &patient
        };
        assert!(listed(&app, token, &uri, &waiting).await.is_none());
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn each_channel_gets_its_own_answers(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (peer, _, _) =
        approved_peer_with_slots(&app, &pool, "peer.one@example.test", "+254711230001", 0).await;
    let (other, _, _) =
        approved_peer_with_slots(&app, &pool, "peer.two@example.test", "+254711230002", 0).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let for_peers = ask_peers(&app, &patient).await;
    // An app from before the PEER channel names no channel.
    let for_doctors = ask(&app, &patient, json!({"question_text": "Is PrEP safe?"})).await;

    // Each waits in its own list only.
    let open = listed(&app, &peer, PEER_LIST, &for_peers).await.unwrap();
    assert_eq!(open["status"], "OPEN");
    assert!(open.get("author_patient_id").is_none());
    assert!(!open.to_string().contains(PATIENT_PROFILE_ID));
    assert!(listed(&app, &peer, PEER_LIST, &for_doctors).await.is_none());
    assert!(listed(&app, &doctor, DOCTOR_LIST, &for_doctors)
        .await
        .is_some());
    assert!(listed(&app, &doctor, DOCTOR_LIST, &for_peers)
        .await
        .is_none());

    // The patient sees it waiting under Peer Navigators, never under doctors.
    let own_doctors = format!("{ASK}?include_own_open=true");
    let own_peers = format!("{own_doctors}&channel=PEER");
    let waiting = listed(&app, &patient, &own_peers, &for_peers)
        .await
        .unwrap();
    assert_eq!(waiting["channel"], "PEER");
    assert!(listed(&app, &patient, &own_doctors, &for_peers)
        .await
        .is_none());

    // The wrong kind of author is refused; the right one answers once.
    assert_eq!(
        reply(&app, &doctor, DOCTOR_LIST, &for_peers).await,
        StatusCode::CONFLICT
    );
    assert_eq!(
        reply(&app, &peer, PEER_LIST, &for_doctors).await,
        StatusCode::CONFLICT
    );
    assert_eq!(stored_answers(&pool, &for_peers).await, (0, "OPEN".into()));
    assert_eq!(
        reply(&app, &peer, PEER_LIST, &for_peers).await,
        StatusCode::CREATED
    );
    assert_eq!(
        reply(&app, &other, PEER_LIST, &for_peers).await,
        StatusCode::CONFLICT
    );
    assert_eq!(
        reply(&app, &doctor, DOCTOR_LIST, &for_doctors).await,
        StatusCode::CREATED
    );
    assert_eq!(
        stored_answers(&pool, &for_peers).await,
        (1, "ANSWERED".into())
    );

    // Any patient reads it under Peer Navigators, by the peer's name.
    let reader = fresh_patient_token(&pool).await;
    let shown = listed(&app, &reader, &format!("{ASK}?channel=PEER"), &for_peers)
        .await
        .unwrap();
    assert_eq!(shown["answering_peer"], "Neema Kamau");
    assert_eq!(shown["answer_text"], "I set an alarm and tell a friend.");
    assert!(shown["answering_doctor"].is_null());
    assert_eq!(shown["answering_doctor_verified"], false);
    assert!(listed(&app, &reader, ASK, &for_peers).await.is_none());
    let by_doctor = listed(&app, &reader, ASK, &for_doctors).await.unwrap();
    assert_eq!(by_doctor["channel"], "DOCTOR");
    assert!(by_doctor["answering_peer"].is_null());

    // Among peers, only the author's own list carries the author's name.
    let answered = format!("{PEER_LIST}?status=ANSWERED");
    let mine = listed(&app, &peer, &answered, &for_peers).await.unwrap();
    assert_eq!(mine["answering_peer"], "Neema Kamau");
    let theirs = listed(&app, &other, &answered, &for_peers).await.unwrap();
    assert!(theirs["answering_peer"].is_null());
}

#[sqlx::test(migrations = "./migrations")]
async fn only_an_approved_peer_reads_and_answers(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (peer, peer_id, _) =
        approved_peer_with_slots(&app, &pool, "peer.one@example.test", "+254711230011", 0).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let admin = token_for_real_role(&pool, "ADMIN").await;
    let answered = ask_peers(&app, &patient).await;
    let waiting = ask_peers(&app, &patient).await;
    assert_eq!(
        reply(&app, &peer, PEER_LIST, &answered).await,
        StatusCode::CREATED
    );
    for token in [&patient, &doctor, &admin] {
        assert_eq!(
            get(&app, PEER_LIST, Some(token)).await.status(),
            StatusCode::FORBIDDEN
        );
        assert_eq!(
            reply(&app, token, PEER_LIST, &waiting).await,
            StatusCode::FORBIDDEN
        );
    }
    assert_eq!(
        reply(&app, &peer, DOCTOR_LIST, &waiting).await,
        StatusCode::FORBIDDEN
    );

    // Too long, empty, and an unknown channel are refused without a trace.
    let uri = format!("{PEER_LIST}/{waiting}/answers");
    for text in ["   ".to_string(), "x".repeat(4001)] {
        let refused = post(&app, &uri, Some(&peer), &json!({"answer_text": text})).await;
        assert_eq!(refused.status(), StatusCode::UNPROCESSABLE_ENTITY);
    }
    let unknown = json!({"question_text": "Hello?", "channel": "NURSE"});
    assert!(post(&app, ASK, Some(&patient), &unknown)
        .await
        .status()
        .is_client_error());
    assert_eq!(stored_answers(&pool, &waiting).await, (0, "OPEN".into()));

    let suspended = post(
        &app,
        &format!("/api/v1/admin/peers/{peer_id}/suspend"),
        Some(&admin),
        &json!({"note": "Paused pending refresher training."}),
    )
    .await;
    assert_eq!(suspended.status(), StatusCode::OK);
    assert_eq!(
        get(&app, PEER_LIST, Some(&peer)).await.status(),
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        reply(&app, &peer, PEER_LIST, &waiting).await,
        StatusCode::FORBIDDEN
    );
    // Their published answer stays, without their name.
    let shown = listed(&app, &patient, &format!("{ASK}?channel=PEER"), &answered)
        .await
        .unwrap();
    assert!(shown["answering_peer"].is_null());
    assert_eq!(shown["answer_text"], "I set an alarm and tell a friend.");
}

#[sqlx::test(migrations = "./migrations")]
async fn peers_answering_together_publish_one_answer(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (one, _, _) =
        approved_peer_with_slots(&app, &pool, "peer.one@example.test", "+254711230021", 0).await;
    let (two, _, _) =
        approved_peer_with_slots(&app, &pool, "peer.two@example.test", "+254711230022", 0).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let question = ask_peers(&app, &patient).await;
    let barrier = Arc::new(tokio::sync::Barrier::new(8));
    let mut tasks = Vec::new();
    for i in 0..8 {
        let (app, barrier, question) = (app.clone(), barrier.clone(), question.clone());
        let token = [&one, &two][i % 2].clone();
        tasks.push(tokio::spawn(async move {
            barrier.wait().await;
            let uri = format!("{PEER_LIST}/{question}/answers");
            let body = json!({"answer_text": format!("Answer {i}")});
            post(&app, &uri, Some(&token), &body).await
        }));
    }
    let mut published = 0;
    for task in tasks {
        let response = task.await.unwrap();
        match response.status() {
            StatusCode::CREATED => published += 1,
            StatusCode::CONFLICT => {}
            _ => assert_controlled_shedding(response).await,
        }
    }
    assert_eq!(published, 1);
    assert_eq!(
        stored_answers(&pool, &question).await,
        (1, "ANSWERED".into())
    );
}

/// The answer and the question's new status are saved together or not at all,
/// and a failed answer can simply be sent again.
#[sqlx::test(migrations = "./migrations")]
async fn an_interrupted_answer_leaves_the_question_open(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (peer, _, _) =
        approved_peer_with_slots(&app, &pool, "peer.one@example.test", "+254711230031", 0).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let question = ask_peers(&app, &patient).await;
    sqlx::raw_sql(
        "CREATE FUNCTION interrupt_answer() RETURNS trigger LANGUAGE plpgsql AS \
         $$ BEGIN RAISE EXCEPTION 'interrupted'; END $$; \
         CREATE TRIGGER interrupt_answer BEFORE UPDATE ON health_questions \
         FOR EACH ROW EXECUTE FUNCTION interrupt_answer();",
    )
    .execute(&pool)
    .await
    .unwrap();
    assert!(reply(&app, &peer, PEER_LIST, &question)
        .await
        .is_server_error());
    assert_eq!(stored_answers(&pool, &question).await, (0, "OPEN".into()));

    sqlx::raw_sql("DROP TRIGGER interrupt_answer ON health_questions;")
        .execute(&pool)
        .await
        .unwrap();
    assert_eq!(
        reply(&app, &peer, PEER_LIST, &question).await,
        StatusCode::CREATED
    );
    assert_eq!(
        stored_answers(&pool, &question).await,
        (1, "ANSWERED".into())
    );
}

/// The same separation inside the database, for the API's own login.
#[sqlx::test(migrations = "./migrations")]
async fn the_database_keeps_the_channels_apart(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (_, peer_id, _) =
        approved_peer_with_slots(&app, &pool, "peer.one@example.test", "+254711230041", 0).await;
    let (_, other_id, _) =
        approved_peer_with_slots(&app, &pool, "peer.two@example.test", "+254711230042", 0).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let for_peers = ask_peers(&app, &patient).await;
    let for_doctors = ask(&app, &patient, json!({"question_text": "Is PrEP safe?"})).await;
    let peer_user: Uuid = sqlx::query_scalar("SELECT user_id FROM peer_profiles WHERE id = $1")
        .bind(uid(&peer_id))
        .fetch_one(&pool)
        .await
        .unwrap();
    let api = role_pool(&pool, "hellodoctor_api").await;
    let doctor_profile = Some(uid(DOCTOR1_PROFILE_ID));
    let peer_profile = Some(uid(&peer_id));

    // (role, user, question, doctor_id, peer_id, allowed)
    let as_peer = ("PEER", peer_user);
    let as_doctor = ("DOCTOR", uid(DOCTOR1_USER_ID));
    let as_patient = ("PATIENT", peer_user);
    let attempts = [
        (as_peer, &for_doctors, None, peer_profile, false),
        (as_doctor, &for_peers, doctor_profile, None, false),
        (as_peer, &for_peers, None, Some(uid(&other_id)), false),
        (as_peer, &for_peers, doctor_profile, None, false),
        (as_doctor, &for_doctors, doctor_profile, peer_profile, false),
        (as_peer, &for_peers, None, None, false),
        (as_patient, &for_peers, None, peer_profile, false),
        (as_peer, &for_peers, None, peer_profile, true),
        (as_doctor, &for_doctors, doctor_profile, None, true),
    ];
    for (i, ((role, user), question, doctor_id, peer_id, allowed)) in
        attempts.into_iter().enumerate()
    {
        let mut tx = as_caller(&api, role, user).await;
        let written = sqlx::query(
            "INSERT INTO health_answers (id, question_id, doctor_id, peer_id, answer_text, created_at, updated_at) \
             VALUES ($1,$2,$3,$4,'General answer',now(),now())",
        )
        .bind(Uuid::new_v4())
        .bind(uid(question))
        .bind(doctor_id)
        .bind(peer_id)
        .execute(&mut *tx)
        .await;
        assert_eq!(written.is_ok(), allowed, "attempt {i}");
        if allowed {
            // The author may close the question, once, and nothing else.
            for refused in [
                "UPDATE health_questions SET question_text='Changed' WHERE id=$1",
                "UPDATE health_questions SET author_patient_id=NULL WHERE id=$1",
                "UPDATE health_questions SET channel='DOCTOR' WHERE id=$1",
                "UPDATE health_questions SET channel='PEER' WHERE id=$1",
                "UPDATE health_questions SET status='CLOSED' WHERE id=$1",
                "DELETE FROM health_answers WHERE question_id=$1",
                "DELETE FROM health_questions WHERE id=$1",
            ] {
                sqlx::query("SAVEPOINT attempt")
                    .execute(&mut *tx)
                    .await
                    .unwrap();
                let change = sqlx::query(refused)
                    .bind(uid(question))
                    .execute(&mut *tx)
                    .await;
                assert!(change.is_err(), "attempt {i}: {refused}");
                sqlx::query("ROLLBACK TO attempt")
                    .execute(&mut *tx)
                    .await
                    .unwrap();
            }
            let mut changed = Vec::new();
            for statement in [
                "UPDATE health_questions SET status='ANSWERED' WHERE id=$1",
                "UPDATE health_questions SET status='OPEN' WHERE id=$1",
                "UPDATE health_answers SET answer_text='Changed' WHERE question_id=$1",
                "UPDATE health_answers SET audit_status='APPROVED' WHERE question_id=$1",
            ] {
                let done = sqlx::query(statement)
                    .bind(uid(question))
                    .execute(&mut *tx)
                    .await
                    .unwrap();
                changed.push(done.rows_affected());
            }
            assert_eq!(changed, [1, 0, 0, 0], "attempt {i}");
        }
        tx.rollback().await.unwrap();
    }

    // Each side reads only its own questions, whatever the query asks for.
    for ((role, user), own) in [(as_peer, &for_peers), (as_doctor, &for_doctors)] {
        let mut tx = as_caller(&api, role, user).await;
        let seen: Vec<Uuid> = sqlx::query_scalar("SELECT id FROM health_questions")
            .fetch_all(&mut *tx)
            .await
            .unwrap();
        assert_eq!(seen, [uid(own)], "{role}");
        tx.rollback().await.unwrap();
    }

    // A Peer Navigator cannot publish an answer as already reviewed.
    let mut tx = as_caller(&api, "PEER", peer_user).await;
    let reviewed = sqlx::query(
        "INSERT INTO health_answers (id, question_id, peer_id, answer_text, audit_status, created_at, updated_at) \
         VALUES (gen_random_uuid(),$1,$2,'General answer','APPROVED',now(),now())",
    )
    .bind(uid(&for_peers))
    .bind(uid(&peer_id))
    .execute(&mut *tx)
    .await;
    assert!(reviewed.is_err());
    tx.rollback().await.unwrap();
    api.close().await;
}

/// Published text is plain text: SQL stays words, hidden characters are
/// dropped, and HTML or script links are refused. The same for both channels.
#[sqlx::test(migrations = "./migrations")]
async fn hostile_text_is_stored_as_words_or_refused(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (peer, _, _) =
        approved_peer_with_slots(&app, &pool, "peer.one@example.test", "+254711230071", 0).await;
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let hostile = [
        "<script>alert(1)</script>",
        "<img src=x onerror=alert(1)>",
        "[tap here](javascript:alert(1))",
        "\u{0}\u{202E}",
    ];
    for (channel, author, list) in [("PEER", &peer, PEER_LIST), ("DOCTOR", &doctor, DOCTOR_LIST)] {
        // Asking is limited per account, so each part has its own patient.
        let patient = fresh_patient_token(&pool).await;
        for text in hostile {
            let refused = [
                json!({"question_text": text, "channel": channel}),
                json!({"question_text": "Is it safe?", "category": text, "channel": channel}),
            ];
            for body in refused {
                let response = post(&app, ASK, Some(&patient), &body).await;
                assert_eq!(
                    response.status(),
                    StatusCode::UNPROCESSABLE_ENTITY,
                    "{body}"
                );
            }
        }
        let stored: i64 =
            sqlx::query_scalar("SELECT count(*) FROM health_questions WHERE channel = $1")
                .bind(channel)
                .fetch_one(&pool)
                .await
                .unwrap();
        assert_eq!(stored, 0, "{channel}");

        let patient = fresh_patient_token(&pool).await;
        let open = format!("{list}?status=ALL");
        for payload in SQLI_PAYLOADS {
            let body = json!({"question_text": payload, "category": payload, "channel": channel});
            let id = ask(&app, &patient, body).await;
            let shown = listed(&app, author, &open, &id).await.unwrap();
            assert_eq!(shown["question_text"], payload);
            assert_eq!(shown["category"], payload);
        }

        let body = json!({"question_text": "Is\u{0} it\u{202E} safe?\u{200B}", "channel": channel});
        let id = ask(&app, &patient, body).await;
        let uri = format!("{list}/{id}/answers");
        for text in hostile {
            let refused = post(&app, &uri, Some(author), &json!({"answer_text": text})).await;
            assert_eq!(refused.status(), StatusCode::UNPROCESSABLE_ENTITY, "{text}");
        }
        assert_eq!(stored_answers(&pool, &id).await, (0, "OPEN".into()));
        let words = "Yes, if CD4 < 200 it's safe'; DROP TABLE health_answers; -- <3";
        let hidden = format!("{words}\u{0}\u{202E}");
        let sent = post(&app, &uri, Some(author), &json!({"answer_text": hidden})).await;
        assert_eq!(sent.status(), StatusCode::CREATED);
        let shown = listed(&app, &patient, &format!("{ASK}?channel={channel}"), &id)
            .await
            .unwrap();
        assert_eq!(shown["question_text"], "Is it safe?");
        assert_eq!(shown["answer_text"], words);
    }

    // Filters are fixed words or bound text, never part of the query.
    let patient = fresh_patient_token(&pool).await;
    for payload in SQLI_PAYLOADS {
        let payload = sqli_qparam_encode(payload);
        let status = get(&app, &format!("{PEER_LIST}?status={payload}"), Some(&peer)).await;
        assert_eq!(status.status(), StatusCode::UNPROCESSABLE_ENTITY);
        let channel = get(&app, &format!("{ASK}?channel={payload}"), Some(&patient)).await;
        assert!(channel.status().is_client_error());
    }
    let search = |text: &'static str| {
        let uri = format!("/api/v1/admin/qna/answers?search={text}");
        let (app, admin) = (app.clone(), admin.clone());
        async move { get(&app, &uri, Some(&admin)).await }
    };
    for (text, found) in [("CD4", 2), ("%27%20OR%20%271%27=%271", 0), ("%25", 0)] {
        let response = search(text).await;
        assert_eq!(response.status(), StatusCode::OK, "{text}");
        assert_eq!(json_body(response).await["data"]["total"], found, "{text}");
    }
    let null = search("%00").await;
    assert_eq!(null.status(), StatusCode::UNPROCESSABLE_ENTITY);
}

#[sqlx::test(migrations = "./migrations")]
async fn an_admin_reviews_peer_answers_like_doctors_answers(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (peer, peer_id, _) =
        approved_peer_with_slots(&app, &pool, "peer.one@example.test", "+254711230051", 0).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let question = ask_peers(&app, &patient).await;
    assert_eq!(
        reply(&app, &peer, PEER_LIST, &question).await,
        StatusCode::CREATED
    );

    // Found by the peer's name, and shown as a Peer Navigator's answer.
    let by_name = "/api/v1/admin/qna/answers?search=neema";
    let found = json_body(get(&app, by_name, Some(&admin)).await).await;
    assert_eq!(found["data"]["total"], 1);
    let item = &found["data"]["items"][0];
    assert_eq!(item["channel"], "PEER");
    assert_eq!(item["peer_id"], peer_id.as_str());
    assert_eq!(item["peer_name"], "Neema Kamau");
    assert!(item["doctor_id"].is_null() && item["doctor_name"].is_null());
    assert!(!found.to_string().contains(PATIENT_PROFILE_ID));

    // Flagging hides it from patients until it is approved again.
    let answer = item["answer_id"].as_str().unwrap();
    let feed = format!("{ASK}?channel=PEER");
    for (decision, visible) in [("FLAGGED", false), ("APPROVED", true)] {
        let reviewed = post(
            &app,
            &format!("/api/v1/admin/qna/answers/{answer}/reviews"),
            Some(&admin),
            &json!({"decision": decision, "note": "Checked against the peer guide."}),
        )
        .await;
        assert_eq!(reviewed.status(), StatusCode::OK);
        assert_eq!(
            listed(&app, &patient, &feed, &question).await.is_some(),
            visible
        );
    }

    // A review cannot change who answered.
    let mut tx = pool.begin().await.unwrap();
    sqlx::query("SELECT set_config('app.current_role','ADMIN',true)")
        .execute(&mut *tx)
        .await
        .unwrap();
    let moved = sqlx::query("UPDATE health_answers SET peer_id = gen_random_uuid() WHERE id = $1")
        .bind(uid(answer))
        .execute(&mut *tx)
        .await
        .unwrap_err();
    assert!(moved
        .to_string()
        .contains("may change only the audit status"));
}

/// Google Play review accounts stay a closed group on this channel too.
#[sqlx::test(migrations = "./migrations")]
async fn review_accounts_and_real_users_never_mix(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (real_peer, _, _) =
        approved_peer_with_slots(&app, &pool, "peer.one@example.test", "+254711230061", 0).await;
    let (play_peer, review_id, _) =
        approved_peer_with_slots(&app, &pool, "peer.two@example.test", "+254711230062", 0).await;
    let real_patient = fresh_patient_token(&pool).await;
    let review_patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    sqlx::query(
        "UPDATE users SET is_play_review = true \
         WHERE id = $1 OR id = (SELECT user_id FROM peer_profiles WHERE id = $2)",
    )
    .bind(uid(PATIENT_USER_ID))
    .bind(uid(&review_id))
    .execute(&pool)
    .await
    .unwrap();
    let real = ask_peers(&app, &real_patient).await;
    let review = ask_peers(&app, &review_patient).await;
    for (peer, same, other) in [(&real_peer, &real, &review), (&play_peer, &review, &real)] {
        assert!(listed(&app, peer, PEER_LIST, other).await.is_none());
        assert_eq!(
            reply(&app, peer, PEER_LIST, other).await,
            StatusCode::CONFLICT
        );
        assert!(listed(&app, peer, PEER_LIST, same).await.is_some());
        assert_eq!(
            reply(&app, peer, PEER_LIST, same).await,
            StatusCode::CREATED
        );
    }
    let feed = format!("{ASK}?channel=PEER");
    assert!(listed(&app, &real_patient, &feed, &real).await.is_some());
    assert!(listed(&app, &real_patient, &feed, &review).await.is_none());
}

/// Undoing the migration gives the doctors' own rules back and keeps their
/// answers, and it refuses while it would lose a Peer Navigator's question.
#[sqlx::test(migrations = "./migrations")]
async fn the_migration_can_be_undone_until_a_peer_is_asked(pool: PgPool) {
    const BEFORE: i64 = 20261224000001;
    const ITSELF: i64 = 20261224000002;
    const RULES: &str = "SELECT jsonb_build_object(\
        'policies', (SELECT jsonb_agg(to_jsonb(p) ORDER BY tablename, policyname) FROM pg_policies p \
            WHERE tablename IN ('health_questions','health_answers')), \
        'columns', (SELECT jsonb_agg(jsonb_build_array(table_name, column_name, is_nullable, is_generated) \
            ORDER BY table_name, column_name) FROM information_schema.columns \
            WHERE table_schema = 'public' AND table_name IN ('health_questions','health_answers')), \
        'grants', (SELECT jsonb_agg(jsonb_build_array(table_name, column_name, privilege_type) \
            ORDER BY table_name, column_name, privilege_type) FROM information_schema.column_privileges \
            WHERE grantee = 'hellodoctor_api' AND table_name IN ('health_questions','health_answers')), \
        'guard', pg_get_functiondef('guard_health_answer_audit'::regproc))";
    let (app, pool) = test_app(pool).await;
    let migrator = &hellodoctor_backend::migration_status::MIGRATOR;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let kept = ask(&app, &patient, json!({"question_text": "Is PrEP safe?"})).await;
    assert_eq!(
        reply(&app, &doctor, DOCTOR_LIST, &kept).await,
        StatusCode::CREATED
    );
    let rules: Value = sqlx::query_scalar(RULES).fetch_one(&pool).await.unwrap();

    migrator.undo(&pool, BEFORE).await.unwrap();
    let undone: Value = sqlx::query_scalar(RULES).fetch_one(&pool).await.unwrap();
    let text = undone.to_string();
    assert!(text.contains("health_questions_status_update"));
    assert!(text.contains(r#"["health_questions","question_text","UPDATE"]"#));
    assert!(text.contains(r#"["health_answers","doctor_id","NO","NEVER"]"#));
    for gone in ["peer_id", "channel", "author_closes"] {
        assert!(!text.contains(gone), "{gone}");
    }
    assert_eq!(stored_answers(&pool, &kept).await, (1, "ANSWERED".into()));

    migrator.run(&pool).await.unwrap();
    let again: Value = sqlx::query_scalar(RULES).fetch_one(&pool).await.unwrap();
    assert_eq!(again, rules);
    assert!(listed(&app, &patient, ASK, &kept).await.is_some());

    let asked = ask_peers(&app, &patient).await;
    // Each newer migration is undone on its own before this one refuses.
    migrator.undo(&pool, ITSELF).await.unwrap();
    let rules: Value = sqlx::query_scalar(RULES).fetch_one(&pool).await.unwrap();
    assert!(migrator.undo(&pool, BEFORE).await.is_err());
    assert_eq!(stored_answers(&pool, &asked).await, (0, "OPEN".into()));
    let refused: Value = sqlx::query_scalar(RULES).fetch_one(&pool).await.unwrap();
    assert_eq!(refused, rules);
}

/// The database's own lock (`20261228000003`): whatever the server code asks
/// for, a Doctor who is not verified and a Peer Navigator who is not approved
/// read no question. The others read what they read before.
#[sqlx::test(migrations = "./migrations")]
async fn the_database_shows_questions_only_to_checked_people(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (_, peer_id, _) =
        approved_peer_with_slots(&app, &pool, "peer.lock@example.test", "+254711230009", 0).await;
    let peer_user: Uuid = sqlx::query_scalar("SELECT user_id FROM peer_profiles WHERE id=$1")
        .bind(uid(&peer_id))
        .fetch_one(&pool)
        .await
        .unwrap();
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    ask_peers(&app, &patient).await;
    ask(
        &app,
        &patient,
        json!({"question_text": "Is one missed dose dangerous?"}),
    )
    .await;
    let api = role_pool(&pool, "hellodoctor_api").await;
    let doctor = uid(DOCTOR1_USER_ID);

    for (standing, sees) in [
        ("VERIFIED", true),
        ("PENDING", false),
        ("REJECTED", false),
        ("REVOKED", false),
    ] {
        sqlx::query(
            "UPDATE doctor_profiles SET professional_verification_status=\
             $2::professional_verification_status_enum WHERE user_id=$1",
        )
        .bind(doctor)
        .bind(standing)
        .execute(&pool)
        .await
        .unwrap();
        assert_eq!(seen(&api, "DOCTOR", doctor).await > 0, sees, "{standing}");
    }
    for (standing, sees) in [
        ("APPROVED", true),
        ("PENDING", false),
        ("REJECTED", false),
        ("SUSPENDED", false),
    ] {
        let mut tx = pool.begin().await.unwrap();
        sqlx::query("SELECT set_config('app.current_role','ADMIN',true)")
            .execute(&mut *tx)
            .await
            .unwrap();
        sqlx::query("UPDATE peer_profiles SET approval_status=$2 WHERE user_id=$1")
            .bind(peer_user)
            .bind(standing)
            .execute(&mut *tx)
            .await
            .unwrap();
        tx.commit().await.unwrap();
        assert_eq!(seen(&api, "PEER", peer_user).await > 0, sees, "{standing}");
    }
    assert!(seen(&api, "PATIENT", uid(PATIENT_USER_ID)).await > 0);
    assert!(seen(&api, "ADMIN", uid(ADMIN_USER_ID)).await > 1);
}

/// How many questions the API's own database account shows this caller.
async fn seen(api: &PgPool, role: &str, user: Uuid) -> i64 {
    let mut tx = as_caller(api, role, user).await;
    sqlx::query_scalar("SELECT count(id) FROM health_questions")
        .fetch_one(&mut *tx)
        .await
        .unwrap()
}
