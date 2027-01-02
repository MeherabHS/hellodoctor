//! A deletion takes everything that belongs to the account (2026-12-28):
//! family members, the address in the record of sent emails, a requested name;
//! and a Peer Navigator's account can be deleted, too (migration
//! `20261228000005_additive_peer_erasure`).
use super::peer_navigators::approved_peer_with_slots;
use super::*;
use hellodoctor_backend::services::data_rights_service::retry_pending_erasures;
use hellodoctor_backend::services::document_storage_service::DocumentStorageService;
use serde_json::json;

const ADDRESS: &str = "whole.account@example.test";

async fn erase(app: &axum::Router, token: &str, kind: &str, id: Uuid) -> (StatusCode, Value) {
    let uri = format!("/api/v1/admin/{kind}/{id}/data-rights/erase");
    let reason = json!({"reason": "Synthetic whole-account request"});
    let res = post(app, &uri, Some(token), &reason).await;
    (res.status(), json_body(res).await["data"].clone())
}

/// A family member of the seeded Patient, with a stored photo.
async fn family_member(pool: &PgPool, state: &AppState, name: &str) -> (Uuid, String) {
    let id = Uuid::new_v4();
    let photo = format!("avatars/patient/{id}/{}.bin", Uuid::new_v4());
    DocumentStorageService::put(state, &photo, b"synthetic family photo")
        .await
        .unwrap();
    sqlx::query(
        "INSERT INTO patient_profiles(id,user_id,guardian_patient_id,full_name,date_of_birth, \
                gender,relationship,profile_picture_object_key,profile_picture_bucket) \
         VALUES($1,NULL,$2,$3,'2016-01-01','OTHER','Child',$4,$5)",
    )
    .bind(id)
    .bind(uid(PATIENT_PROFILE_ID))
    .bind(name)
    .bind(&photo)
    .bind(&state.config.storage_bucket)
    .execute(pool)
    .await
    .unwrap();
    (id, photo)
}

async fn photo_exists(state: &AppState, key: &str) -> bool {
    let store = state.object_storage.as_ref().unwrap();
    store
        .get(&object_store::path::Path::from(key))
        .await
        .is_ok()
}

async fn sent_email(pool: &PgPool, address: &str, status: &str) -> Uuid {
    sqlx::query_scalar(
        "INSERT INTO email_outbox(email_type,recipient_email,dedup_key,delivery_status,expires_at) \
         VALUES('PATIENT_OTP',$1,gen_random_uuid()::text,$2,now()+interval '1 day') RETURNING id",
    )
    .bind(address)
    .bind(status)
    .fetch_one(pool)
    .await
    .unwrap()
}

/// Address and state of one email in the record.
async fn email(pool: &PgPool, id: Uuid) -> (String, String) {
    sqlx::query_as("SELECT recipient_email, delivery_status FROM email_outbox WHERE id=$1")
        .bind(id)
        .fetch_one(pool)
        .await
        .unwrap()
}

/// Name and date of birth of a profile that is still there.
async fn person(pool: &PgPool, id: Uuid) -> Option<(String, String)> {
    sqlx::query_as("SELECT full_name, date_of_birth::text FROM patient_profiles WHERE id=$1")
        .bind(id)
        .fetch_optional(pool)
        .await
        .unwrap()
}

async fn count(pool: &PgPool, sql: &str) -> i64 {
    sqlx::query_scalar(sql).fetch_one(pool).await.unwrap()
}

#[sqlx::test(migrations = "./migrations")]
async fn a_patients_family_and_address_go_with_the_account(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let guardian = uid(PATIENT_PROFILE_ID);
    let (child, child_photo) = family_member(&pool, &state, "Synthetic Child").await;
    let (parent, parent_photo) = family_member(&pool, &state, "Synthetic Parent").await;
    // The parent has been to a consultation, which is kept.
    sqlx::query(
        "INSERT INTO appointments(id,appointment_number,patient_id,doctor_id,slot_id,modality,status) \
         SELECT gen_random_uuid(),'WHOLE-ACCOUNT',$1,$2,id,'CHAT','COMPLETED' \
           FROM doctor_schedule_slots WHERE doctor_id=$2 ORDER BY start_time LIMIT 1",
    )
    .bind(parent)
    .bind(uid(DOCTOR1_PROFILE_ID))
    .execute(&pool)
    .await
    .unwrap();
    sqlx::query("UPDATE patient_profiles SET county='Kisumu' WHERE id=$1")
        .bind(guardian)
        .execute(&pool)
        .await
        .unwrap();
    sqlx::query("UPDATE users SET email=$2 WHERE id=$1")
        .bind(uid(PATIENT_USER_ID))
        .bind(ADDRESS)
        .execute(&pool)
        .await
        .unwrap();
    let sent = sent_email(&pool, "Whole.Account@example.test", "SENT_TO_PROVIDER").await;
    let unsent = sent_email(&pool, ADDRESS, "CREATED").await;
    let other = sent_email(&pool, "someone.else@example.test", "CREATED").await;

    let (status, answer) = erase(&app, &admin, "patients", guardian).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(answer["outcome"], "ANONYMIZED");
    assert_eq!(answer["family_members"], 2);

    assert_eq!(person(&pool, child).await, None);
    for kept in [parent, guardian] {
        let (name, born) = person(&pool, kept).await.unwrap();
        assert!(name.starts_with("Deleted Patient "), "{name}");
        assert_eq!(born, "1900-01-01");
    }
    let county = "SELECT count(*) FROM patient_profiles WHERE county IS NOT NULL";
    assert_eq!(count(&pool, county).await, 0);
    for photo in [child_photo, parent_photo] {
        assert!(!photo_exists(&state, &photo).await);
    }
    let emptied = |status: &str| (String::new(), status.to_string());
    assert_eq!(email(&pool, sent).await, emptied("SENT_TO_PROVIDER"));
    assert_eq!(email(&pool, unsent).await, emptied("SUPERSEDED"));
    let (address, status) = email(&pool, other).await;
    assert_eq!(address, "someone.else@example.test");
    assert_eq!(status, "CREATED");
    let visits = "SELECT count(*) FROM appointments WHERE appointment_number='WHOLE-ACCOUNT'";
    assert_eq!(count(&pool, visits).await, 1);
    let open = "SELECT count(*) FROM account_erasure_jobs WHERE state<>'COMPLETED'";
    assert_eq!(count(&pool, open).await, 0);

    // Asking again changes nothing and logs nothing.
    let logged = "SELECT count(*) FROM audit_events WHERE action LIKE 'DATA_RIGHTS_PATIENT%'";
    assert_eq!(count(&pool, logged).await, 3);
    let again = erase(&app, &admin, "patients", guardian).await;
    assert_eq!(again, (StatusCode::OK, answer));
    assert_eq!(count(&pool, logged).await, 3);
}

#[sqlx::test(migrations = "./migrations")]
async fn a_family_that_is_half_deleted_is_not_reported_done(pool: PgPool) {
    let (_, pool, mut state) = test_app_and_state(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let (child, photo) = family_member(&pool, &state, "Synthetic Child").await;
    // The photo store is away: the names go at once, the photo later.
    let store = state.object_storage.take();
    let app = create_router(state.clone());
    let (status, answer) = erase(&app, &admin, "patients", uid(PATIENT_PROFILE_ID)).await;
    assert_eq!(status, StatusCode::ACCEPTED);
    assert_eq!(answer["outcome"], "PENDING");
    assert_eq!(person(&pool, child).await, None);

    state.object_storage = store;
    assert!(photo_exists(&state, &photo).await);
    sqlx::query("UPDATE account_erasure_jobs SET next_attempt_at=clock_timestamp()")
        .execute(&pool)
        .await
        .unwrap();
    retry_pending_erasures(&state).await.unwrap();
    assert!(!photo_exists(&state, &photo).await);
    let app = create_router(state.clone());
    let (status, answer) = erase(&app, &admin, "patients", uid(PATIENT_PROFILE_ID)).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(answer["outcome"], "HARD_DELETED");
    assert_eq!(answer["family_members"], 1);
}

/// A Peer Navigator was shown a first name, an initial and an age range.
#[sqlx::test(migrations = "./migrations")]
async fn a_deleted_patients_name_leaves_their_peer_requests(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let someone = fresh_patient_token(&pool).await;
    let address = "names.peer@example.test";
    let (peer, _, slots) = approved_peer_with_slots(&app, &pool, address, "+254712000913", 3).await;
    let ask = |slot: &str| json!({"slot_id": slot, "support_type": "CHAT", "topic": "Synthetic"});
    let uri = "/api/v1/peer-requests";
    for (token, slot) in [(&patient, &slots[0]), (&someone, &slots[1])] {
        let res = post(&app, uri, Some(token), &ask(slot)).await;
        assert_eq!(res.status(), StatusCode::CREATED);
    }
    let shown = "SELECT count(*) FROM peer_requests WHERE patient_display_name='Deleted patient' \
                 AND patient_age_range IS NULL AND topic='Synthetic'";
    assert_eq!(count(&pool, shown).await, 0);

    let (status, answer) = erase(&app, &admin, "patients", uid(PATIENT_PROFILE_ID)).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(answer["outcome"], "ANONYMIZED");
    assert_eq!(count(&pool, shown).await, 1);
    let kept = "SELECT count(*) FROM peer_requests WHERE patient_display_name<>'Deleted patient'";
    assert_eq!(count(&pool, kept).await, 1, "the other patient's stays");
    let inbox = json_body(get(&app, "/api/v1/peer/requests", Some(&peer)).await).await;
    assert!(inbox.to_string().contains("Deleted patient"));

    // A request that was let in before the deletion does not bring it back.
    let id: Uuid = sqlx::query_scalar(
        "SELECT patient_id FROM peer_requests WHERE patient_display_name<>'Deleted patient'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO account_erasure_jobs(id,profile_kind,profile_id,user_id,requested_by) \
         SELECT gen_random_uuid(),'PATIENT',id,user_id,$2 FROM patient_profiles WHERE id=$1",
    )
    .bind(id)
    .bind(uid(ADMIN_USER_ID))
    .execute(&pool)
    .await
    .unwrap();
    let res = post(&app, uri, Some(&someone), &ask(&slots[2])).await;
    assert_eq!(res.status(), StatusCode::FORBIDDEN);
    assert_eq!(count(&pool, "SELECT count(*) FROM peer_requests").await, 2);
}

/// `scripts/old_deletions_finish.sql`, for Patients deleted before the names
/// in support requests and the family members went with the account.
#[sqlx::test(migrations = "./migrations")]
async fn older_deletions_are_finished_like_new_ones(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let someone = fresh_patient_token(&pool).await;
    let address = "older.peer@example.test";
    let (_, _, slots) = approved_peer_with_slots(&app, &pool, address, "+254712000914", 2).await;
    for (token, slot) in [(&patient, &slots[0]), (&someone, &slots[1])] {
        let ask = json!({"slot_id": slot, "support_type": "CHAT", "topic": "Synthetic"});
        let res = post(&app, "/api/v1/peer-requests", Some(token), &ask).await;
        assert_eq!(res.status(), StatusCode::CREATED);
    }
    let (child, photo) = family_member(&pool, &state, "Synthetic Child").await;
    // What the older version left: the Patient's own profile was done.
    sqlx::query(
        "INSERT INTO account_erasure_jobs(id,profile_kind,profile_id,user_id,requested_by,state,outcome) \
         VALUES(gen_random_uuid(),'PATIENT',$1,$2,$3,'COMPLETED','ANONYMIZED')",
    )
    .bind(uid(PATIENT_PROFILE_ID))
    .bind(uid(PATIENT_USER_ID))
    .bind(uid(ADMIN_USER_ID))
    .execute(&pool)
    .await
    .unwrap();
    let look = || async {
        let sql = include_str!("../../scripts/old_deletions_look.sql");
        let found: (i64, i64, i64, i64) = sqlx::query_as(sql).fetch_one(&pool).await.unwrap();
        (found.0, found.1, found.2)
    };
    let finish = || async {
        let sql = include_str!("../../scripts/old_deletions_finish.sql");
        sqlx::raw_sql(sql).execute(&pool).await.unwrap();
        retry_pending_erasures(&state).await.unwrap();
    };
    assert_eq!(look().await, (1, 1, 1));

    finish().await;
    assert_eq!(look().await, (2, 0, 0));
    assert_eq!(person(&pool, child).await, None);
    assert!(!photo_exists(&state, &photo).await);
    let names = "SELECT count(*) FROM peer_requests WHERE patient_display_name<>'Deleted patient'";
    assert_eq!(count(&pool, names).await, 1, "the other patient's stays");
    let logged = "SELECT count(*) FROM audit_events WHERE action IN \
                  ('DATA_RIGHTS_OLD_NAMES_REMOVED','DATA_RIGHTS_PATIENT_ERASED')";
    assert_eq!(count(&pool, logged).await, 2);

    // A second run finds nothing left to do.
    finish().await;
    assert_eq!(look().await, (2, 0, 0));
    assert_eq!(count(&pool, logged).await, 2);
}

/// The request was checked before the deletion began and writes after it.
#[sqlx::test(migrations = "./migrations")]
async fn no_family_member_is_added_to_an_account_that_is_being_deleted(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let body = json!({
        "full_name": "Synthetic Late Child", "date_of_birth": "2016-01-01",
        "gender": "OTHER", "relationship": "Child"
    });
    let added = "SELECT count(*) FROM patient_profiles WHERE guardian_patient_id IS NOT NULL";
    let uri = "/api/v1/patients/me/profiles";
    let res = post(&app, uri, Some(&patient), &body).await;
    assert_eq!(res.status(), StatusCode::CREATED);
    assert_eq!(count(&pool, added).await, 1);

    sqlx::query(
        "INSERT INTO account_erasure_jobs(id,profile_kind,profile_id,user_id,requested_by,lease_until) \
         VALUES(gen_random_uuid(),'PATIENT',$1,$2,$3,clock_timestamp()+interval '1 minute')",
    )
    .bind(uid(PATIENT_PROFILE_ID))
    .bind(uid(PATIENT_USER_ID))
    .bind(uid(ADMIN_USER_ID))
    .execute(&pool)
    .await
    .unwrap();
    let res = post(&app, uri, Some(&patient), &body).await;
    assert_eq!(res.status(), StatusCode::FORBIDDEN);
    assert_eq!(count(&pool, added).await, 1);
}

#[sqlx::test(migrations = "./migrations")]
async fn a_peer_navigators_account_is_deleted_and_stays_deleted(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let address = "whole.peer@example.test";
    let (peer, id, _) = approved_peer_with_slots(&app, &pool, address, "+254712000911", 1).await;
    let id = uid(&id);
    let photo = format!("avatars/peer/{id}/{}.bin", Uuid::new_v4());
    DocumentStorageService::put(&state, &photo, b"synthetic peer photo")
        .await
        .unwrap();
    sqlx::query(
        "UPDATE peer_profiles SET bio='Synthetic words about me', \
                profile_picture_object_key=$2, profile_picture_bucket=$3 WHERE id=$1",
    )
    .bind(id)
    .bind(&photo)
    .bind(&state.config.storage_bucket)
    .execute(&pool)
    .await
    .unwrap();
    let new_name = json!({"full_name": "Neema Wanjiru"});
    let uri = "/api/v1/peer/profile";
    let res = send(&app, "PATCH", uri, Some(&peer), Some(&new_name), None).await;
    assert_eq!(res.status(), StatusCode::OK);

    for token in [&patient, &peer] {
        let (status, _) = erase(&app, token, "peers", id).await;
        assert_eq!(status, StatusCode::FORBIDDEN);
    }
    let (status, answer) = erase(&app, &admin, "peers", id).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(answer["outcome"], "ANONYMIZED");
    assert_eq!(answer["family_members"], 0);

    let row: Value = sqlx::query_scalar("SELECT to_jsonb(p) FROM peer_profiles p WHERE id=$1")
        .bind(id)
        .fetch_one(&pool)
        .await
        .unwrap();
    let name = row["full_name"].as_str().unwrap();
    assert!(name.starts_with("Deleted Peer "), "{name}");
    assert_eq!(row["approval_status"], "SUSPENDED");
    for gone in ["organization", "bio", "profile_picture_object_key"] {
        assert!(row[gone].is_null(), "{gone}");
    }
    assert!(!photo_exists(&state, &photo).await);
    let names = "SELECT count(*) FROM name_change_requests";
    assert_eq!(count(&pool, names).await, 0);
    let written = "SELECT count(*) FROM email_outbox WHERE recipient_email LIKE 'whole.peer%'";
    assert_eq!(count(&pool, written).await, 0);
    let accounts = "SELECT count(*) FROM users WHERE email='whole.peer@example.test' OR \
                    (role='PEER' AND (is_active OR password_hash IS NOT NULL))";
    assert_eq!(count(&pool, accounts).await, 0);

    // Signed out, out of sight, and no decision brings the profile back.
    let res = get(&app, uri, Some(&peer)).await;
    assert_eq!(res.status(), StatusCode::UNAUTHORIZED);
    let listed = json_body(get(&app, "/api/v1/peers", Some(&patient)).await).await;
    assert!(!listed.to_string().contains(&id.to_string()));
    let back = format!("/api/v1/admin/peers/{id}/reinstate");
    let res = post(&app, &back, Some(&admin), &json!({})).await;
    assert_eq!(res.status(), StatusCode::CONFLICT);
    let logged = "SELECT count(*) FROM audit_events WHERE action='DATA_RIGHTS_PEER_ANONYMIZED'";
    assert_eq!(count(&pool, logged).await, 1);
}

/// A request that was let in before the deletion writes after it.
#[sqlx::test(migrations = "./migrations")]
async fn the_database_freezes_a_peers_profile_from_the_request_on(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    let address = "frozen.peer@example.test";
    let (_, id, _) = approved_peer_with_slots(&app, &pool, address, "+254712000912", 0).await;
    let user: Uuid = sqlx::query_scalar("SELECT user_id FROM peer_profiles WHERE id=$1")
        .bind(uid(&id))
        .fetch_one(&pool)
        .await
        .unwrap();
    let ctx = isolation_ctx(UserId::from(user), UserRole::Peer);
    for (asked, changed) in [(false, 1), (true, 0)] {
        if asked {
            sqlx::query(
                "INSERT INTO account_erasure_jobs(id,profile_kind,profile_id,user_id,requested_by) \
                 VALUES(gen_random_uuid(),'PEER',$1,$2,$3)",
            )
            .bind(uid(&id))
            .bind(user)
            .bind(uid(ADMIN_USER_ID))
            .execute(&pool)
            .await
            .unwrap();
        }
        let mut tx = state.begin_authed(&ctx).await.unwrap();
        let written = sqlx::query("UPDATE peer_profiles SET bio='Written late' WHERE id=$1")
            .bind(uid(&id))
            .execute(&mut *tx)
            .await
            .unwrap();
        assert_eq!(written.rows_affected(), changed);
        tx.commit().await.unwrap();
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn an_admin_sees_if_an_account_is_on_and_what_is_still_booked(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let (child, _) = family_member(&pool, &state, "Synthetic Child").await;
    let own = json_body(get(&app, &dossier(PATIENT_PROFILE_ID), Some(&admin)).await).await;
    assert_eq!(own["data"]["account_active"], true);
    assert_eq!(own["data"]["open_bookings_count"], 0);
    // A family member has no account to switch off.
    let uri = dossier(&child.to_string());
    let family = json_body(get(&app, &uri, Some(&admin)).await).await;
    assert!(family["data"]["account_active"].is_null());
    assert_eq!(family["data"]["open_bookings_count"], 0);

    // Nor is a deleted account there to be switched on.
    sqlx::query("UPDATE users SET is_active=FALSE, deleted_at=now() WHERE id=$1")
        .bind(uid(PATIENT_USER_ID))
        .execute(&pool)
        .await
        .unwrap();
    let gone = json_body(get(&app, &dossier(PATIENT_PROFILE_ID), Some(&admin)).await).await;
    assert_eq!(gone["success"], true);
    assert!(gone["data"]["account_active"].is_null());
}

fn dossier(id: &str) -> String {
    format!("/api/v1/admin/patients/{id}/dossier")
}
