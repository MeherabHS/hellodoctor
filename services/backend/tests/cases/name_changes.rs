//! A checked person's new name waits for an Admin (2026-12-28; migration
//! `20261228000004_additive_name_change_requests`). Patients see the name
//! that was compared with the register until a new one was, too.
use super::peer_navigators::approved_peer_with_slots;
use super::*;
use serde_json::json;

const DOCTOR: &str = "/api/v1/doctor/profile";
const PEER: &str = "/api/v1/peer/profile";
const WAITING: &str = "/api/v1/admin/name-changes";

async fn rename(app: &axum::Router, token: &str, uri: &str, name: &str) -> (StatusCode, Value) {
    let body = json!({ "full_name": name });
    let res = send(app, "PATCH", uri, Some(token), Some(&body), None).await;
    (res.status(), json_body(res).await)
}

async fn own(app: &axum::Router, token: &str, uri: &str) -> Value {
    json_body(get(app, uri, Some(token)).await).await["data"].clone()
}

async fn waiting(app: &axum::Router, admin: &str) -> Vec<Value> {
    let res = get(app, WAITING, Some(admin)).await;
    assert_eq!(res.status(), StatusCode::OK);
    json_body(res).await["data"].as_array().unwrap().clone()
}

async fn decide(app: &axum::Router, token: &str, id: &str, body: Value) -> StatusCode {
    let uri = format!("{WAITING}/{id}/decide");
    post(app, &uri, Some(token), &body).await.status()
}

/// What the person was told, and what the log keeps.
async fn traces(pool: &PgPool, user: Uuid) -> (Vec<String>, Vec<String>) {
    let told = sqlx::query_scalar(
        "SELECT body FROM notifications WHERE user_id=$1 AND type='ACCOUNT_UPDATED' ORDER BY created_at",
    )
    .bind(user)
    .fetch_all(pool)
    .await
    .unwrap();
    let logged = sqlx::query_scalar(
        "SELECT action || ' ' || COALESCE(reason,'') || COALESCE(before_data::text,'') \
                || COALESCE(after_data::text,'') \
           FROM audit_events WHERE action LIKE 'NAME_CHANGE%' ORDER BY created_at",
    )
    .fetch_all(pool)
    .await
    .unwrap();
    (told, logged)
}

/// The longest name the database holds is accepted, one letter more is a
/// message to the person and not a server fault.
#[sqlx::test(migrations = "./migrations")]
async fn a_name_longer_than_the_column_is_refused_with_a_message(pool: PgPool) {
    const PATIENT: &str = "/api/v1/patients/me";
    let (app, pool) = test_app(pool).await;
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    // Not checked yet, so the name is saved and does not wait.
    sqlx::query(
        "UPDATE doctor_profiles SET professional_verification_status='PENDING' WHERE user_id=$1",
    )
    .bind(uid(DOCTOR1_USER_ID))
    .execute(&pool)
    .await
    .unwrap();
    for (token, uri) in [(&doctor, DOCTOR), (&patient, PATIENT)] {
        let (status, body) = rename(&app, token, uri, &"é".repeat(121)).await;
        assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY, "{uri}: {body}");
        let (status, body) = rename(&app, token, uri, &"é".repeat(120)).await;
        assert_eq!(status, StatusCode::OK, "{uri}: {body}");
    }
    for (group, expected) in [
        ("O+ pos", StatusCode::UNPROCESSABLE_ENTITY),
        ("AB+", StatusCode::OK),
    ] {
        let body = json!({ "blood_group": group });
        let res = send(&app, "PATCH", PATIENT, Some(&patient), Some(&body), None).await;
        assert_eq!(res.status(), expected, "{group}");
    }
}

async fn is_bad_name(answer: axum::http::Response<Body>) -> bool {
    let status = answer.status();
    let body = json_body(answer).await.to_string();
    status == StatusCode::UNPROCESSABLE_ENTITY && body.contains("INVALID_NAME")
}

async fn cannot_become(app: &axum::Router, token: &str, uri: &str, name: &str) -> bool {
    let body = json!({ "full_name": name });
    let answer = send(app, "PATCH", uri, Some(token), Some(&body), None).await;
    is_bad_name(answer).await
}

/// Product owner, 2027-01-02: no numbers in names, wherever one is typed. A
/// name from before stays, also when something else is saved with it.
#[sqlx::test(migrations = "./migrations")]
async fn a_new_name_has_letters_only_and_an_old_one_stays(pool: PgPool) {
    const PATIENT: &str = "/api/v1/patients/me";
    const FAMILY: &str = "/api/v1/patients/me/profiles";
    let (app, pool) = test_app(pool).await;
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");

    sqlx::query("UPDATE patient_profiles SET full_name='coolboy76' WHERE user_id=$1")
        .bind(uid(PATIENT_USER_ID))
        .execute(&pool)
        .await
        .unwrap();
    let same = json!({ "full_name": "coolboy76", "blood_group": "O+" });
    let saved = send(&app, "PATCH", PATIENT, Some(&patient), Some(&same), None).await;
    assert_eq!(saved.status(), StatusCode::OK);
    assert!(cannot_become(&app, &patient, PATIENT, "coolboy77").await);
    let kept = own(&app, &patient, PATIENT).await;
    assert_eq!(kept["full_name"], "coolboy76");
    let (status, _) = rename(&app, &patient, PATIENT, "Amina Ng'ang'a").await;
    assert_eq!(status, StatusCode::OK);

    // A family member.
    let mut child = json!({
        "full_name": "7Junior",
        "date_of_birth": "2018-01-01",
        "gender": "MALE",
        "relationship": "Child"
    });
    let refused = post(&app, FAMILY, Some(&patient), &child).await;
    assert!(is_bad_name(refused).await);
    child["full_name"] = "Junior".into();
    let added = post(&app, FAMILY, Some(&patient), &child).await;
    assert_eq!(added.status(), StatusCode::CREATED);
    let added = json_body(added).await;
    let uri = format!("{FAMILY}/{}", added["data"]["id"].as_str().unwrap());
    assert!(cannot_become(&app, &patient, &uri, "Junior2").await);

    // A doctor's wish for such a name does not reach an Admin.
    assert!(cannot_become(&app, &doctor, DOCTOR, "Dr. Otieno 2").await);
    let open: i64 = sqlx::query_scalar("SELECT count(*) FROM name_change_requests")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(open, 0);

    // The three sign-ups.
    let users = "SELECT count(*) FROM users";
    let before: i64 = sqlx::query_scalar(users).fetch_one(&pool).await.unwrap();
    let person = json!({
        "full_name": "coolboy76",
        "email": "coolboy@example.test",
        "phone_number": "+254711239076",
        "password": "Synthetic-Pass-2026!"
    });
    let patient = json!({
        "date_of_birth": "1990-05-01",
        "gender": "MALE",
        "residential_address": "Kilimani, Nairobi"
    });
    let peer = json!({
        "county": "Kisumu",
        "organization": "Kenyatta Youth Centre",
        "accepted_documents": []
    });
    let doctor = json!({
        "license_number": "KMPDC-NAME-7601",
        "primary_specialty": "Internal Medicine",
        "experience_years": 3,
        "current_hospital": "Nairobi Hospital",
        "qualifications": ["MBBS"],
        "residential_address": "Nairobi",
        "accepted_documents": []
    });
    for (who, more) in [("patient", patient), ("peer", peer), ("doctor", doctor)] {
        let mut form = person.clone();
        let more = more.as_object().unwrap().clone();
        form.as_object_mut().unwrap().extend(more);
        let uri = format!("/api/v1/auth/{who}/register");
        let answer = post(&app, &uri, None, &form).await;
        assert!(is_bad_name(answer).await, "{who}");
    }
    let after: i64 = sqlx::query_scalar(users).fetch_one(&pool).await.unwrap();
    assert_eq!(after, before);
}

#[sqlx::test(migrations = "./migrations")]
async fn a_verified_doctors_new_name_waits_for_an_admin(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let old = own(&app, &doctor, DOCTOR).await["full_name"].clone();
    assert!(own(&app, &doctor, DOCTOR).await["pending_name"].is_null());

    let (status, body) = rename(&app, &doctor, DOCTOR, "  Dr. Grace Otieno ").await;
    assert_eq!(status, StatusCode::OK);
    let answer = json!({"updated": false, "pending_name": "Dr. Grace Otieno"});
    assert_eq!(body["data"], answer);
    let profile = own(&app, &doctor, DOCTOR).await;
    assert_eq!(profile["full_name"], old);
    assert_eq!(profile["pending_name"], "Dr. Grace Otieno");
    // A repeat after a lost answer is the same request; another name waits
    // its turn; the name of today asks for nothing.
    let (status, body) = rename(&app, &doctor, DOCTOR, "Dr. Grace Otieno").await;
    assert_eq!((status, &body["data"]), (StatusCode::OK, &answer));
    let (status, _) = rename(&app, &doctor, DOCTOR, "Dr. Someone Else").await;
    assert_eq!(status, StatusCode::CONFLICT);
    let (status, _) = rename(&app, &doctor, DOCTOR, old.as_str().unwrap()).await;
    assert_eq!(status, StatusCode::OK);
    let open = waiting(&app, &admin).await;
    assert_eq!(open.len(), 1);
    assert_eq!(open[0]["role"], "DOCTOR");
    assert_eq!(open[0]["profile_id"], DOCTOR1_PROFILE_ID);
    assert_eq!(open[0]["old_name"], old);
    assert_eq!(open[0]["new_name"], "Dr. Grace Otieno");
    let id = open[0]["id"].as_str().unwrap();

    // Every Admin hears of it, without the name.
    let bell = get(&app, "/api/v1/admin/notifications", Some(&admin)).await;
    let bell = json_body(bell).await.to_string();
    assert!(bell.contains("NAME_CHANGE_REQUESTED"));
    assert!(!bell.contains("Otieno"));

    // Only an Admin decides, once, with a known answer.
    for token in [&doctor, &patient] {
        assert_eq!(
            decide(&app, token, id, json!({"decision": "APPROVE"})).await,
            StatusCode::FORBIDDEN
        );
        let list = get(&app, WAITING, Some(token)).await;
        assert_eq!(list.status(), StatusCode::FORBIDDEN);
    }
    for bad in [
        json!({"decision": "MAYBE"}),
        json!({"decision": "REJECT"}),
        json!({"decision": "REJECT", "note": "   "}),
        json!({"decision": "APPROVE", "new_name": "Dr. Nobody"}),
    ] {
        let status = decide(&app, &admin, id, bad.clone()).await;
        assert!(status.is_client_error(), "{bad}");
    }
    assert_eq!(own(&app, &doctor, DOCTOR).await["full_name"], old);
    let approve = || decide(&app, &admin, id, json!({"decision": "APPROVE"}));
    let (a, b) = tokio::join!(approve(), approve());
    let mut answers = [a, b];
    answers.sort();
    assert_eq!(answers, [StatusCode::OK, StatusCode::CONFLICT]);

    let profile = own(&app, &doctor, DOCTOR).await;
    assert_eq!(profile["full_name"], "Dr. Grace Otieno");
    assert!(profile["pending_name"].is_null());
    let listed = get(&app, "/api/v1/doctors", Some(&patient)).await;
    let listed = json_body(listed).await.to_string();
    assert!(listed.contains("Dr. Grace Otieno"));
    assert!(waiting(&app, &admin).await.is_empty());
    let (told, logged) = traces(&pool, uid(DOCTOR1_USER_ID)).await;
    assert_eq!(told, ["Your new name was checked. Patients see it now."]);
    assert_eq!(logged, ["NAME_CHANGE_REQUESTED ", "NAME_CHANGE_APPROVED "]);
}

#[sqlx::test(migrations = "./migrations")]
async fn a_refused_name_never_shows_and_another_can_be_asked_for(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let (peer, peer_id, _) =
        approved_peer_with_slots(&app, &pool, "peer.name@example.test", "+254711230010", 0).await;
    let user: Uuid = sqlx::query_scalar("SELECT user_id FROM peer_profiles WHERE id=$1")
        .bind(uid(&peer_id))
        .fetch_one(&pool)
        .await
        .unwrap();
    // The other details are saved at once; only the name waits.
    let body = json!({"full_name": "Dr. Neema Kamau", "bio": "I listen.\nIn Dholuo too."});
    let res = send(&app, "PATCH", PEER, Some(&peer), Some(&body), None).await;
    assert_eq!(res.status(), StatusCode::OK);
    let saved = json_body(res).await["data"].clone();
    assert_eq!(saved["bio"], "I listen.\nIn Dholuo too.");
    assert_eq!(saved["full_name"], "Neema Kamau");
    assert_eq!(saved["pending_name"], "Dr. Neema Kamau");

    let open = waiting(&app, &admin).await;
    assert_eq!(open[0]["role"], "PEER");
    assert_eq!(open[0]["profile_id"], peer_id.as_str());
    let id = open[0]["id"].as_str().unwrap();
    let refuse = json!({"decision": "REJECT", "note": "You are not a doctor."});
    assert_eq!(decide(&app, &admin, id, refuse).await, StatusCode::OK);
    let profile = own(&app, &peer, PEER).await;
    assert_eq!(profile["full_name"], "Neema Kamau");
    assert!(profile["pending_name"].is_null());
    let (told, logged) = traces(&pool, user).await;
    assert_eq!(
        told,
        ["Your earlier name stays. Reason: You are not a doctor."]
    );
    // The reason can hold a name, so it stays out of the log.
    assert_eq!(logged, ["NAME_CHANGE_REQUESTED ", "NAME_CHANGE_REJECTED "]);
    let (status, body) = rename(&app, &peer, PEER, "Neema W. Kamau").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["data"]["pending_name"], "Neema W. Kamau");
}

#[sqlx::test(migrations = "./migrations")]
async fn before_the_first_check_the_name_is_ones_own(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    for (standing, waits) in [("PENDING", false), ("REJECTED", false), ("REVOKED", true)] {
        sqlx::query(
            "UPDATE doctor_profiles SET professional_verification_status=\
             $2::professional_verification_status_enum WHERE id=$1",
        )
        .bind(uid(DOCTOR1_PROFILE_ID))
        .bind(standing)
        .execute(&pool)
        .await
        .unwrap();
        let name = format!("Dr. {standing}");
        let (status, body) = rename(&app, &doctor, DOCTOR, &name).await;
        assert_eq!(status, StatusCode::OK, "{standing}");
        assert_eq!(body["data"]["updated"], !waits, "{standing}");
        let shown = own(&app, &doctor, DOCTOR).await["full_name"].clone();
        assert_eq!(shown == name.as_str(), !waits, "{standing}");
    }
}

/// The database keeps the name and the requests, whatever the server asks.
#[sqlx::test(migrations = "./migrations")]
async fn the_database_refuses_every_shortcut_to_a_new_name(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    rename(&app, &doctor, DOCTOR, "Dr. Grace Otieno").await;
    let api = role_pool(&pool, "hellodoctor_api").await;
    let (me, other) = (DOCTOR1_USER_ID, DOCTOR2_USER_ID);
    // (role, signed-in user, statement, rows it may change)
    let rename = "UPDATE doctor_profiles SET full_name='Dr. X' WHERE user_id=$1";
    let approve = "UPDATE name_change_requests SET status='APPROVED', \
                   decided_at=now() WHERE user_id=$1";
    let ask = "INSERT INTO name_change_requests(user_id,old_name,new_name) \
               VALUES($1,'Dr. A','Dr. B')";
    let edit = "UPDATE name_change_requests SET new_name='Dr. X' WHERE user_id=$1";
    let drop = "DELETE FROM name_change_requests WHERE user_id=$1";
    let read = "SELECT 1 FROM name_change_requests WHERE user_id=$1";
    for (role, user, sql, subject, rows) in [
        ("DOCTOR", me, rename, me, 0),
        ("DOCTOR", me, approve, me, 0),
        ("DOCTOR", me, drop, me, 0),
        ("DOCTOR", me, ask, other, 0),
        ("DOCTOR", me, ask, me, 0),
        ("DOCTOR", other, read, me, 0),
        ("PATIENT", PATIENT_USER_ID, read, me, 0),
        ("ADMIN", ADMIN_USER_ID, edit, me, 0),
        ("DOCTOR", me, read, me, 1),
        ("ADMIN", ADMIN_USER_ID, read, me, 1),
        ("ADMIN", ADMIN_USER_ID, approve, me, 1),
        ("ADMIN", ADMIN_USER_ID, rename, me, 1),
        ("DOCTOR", other, ask, other, 1),
    ] {
        let mut tx = api.begin().await.unwrap();
        sqlx::query(
            "SELECT set_config('app.current_role',$1,true), \
                    set_config('app.current_user_id',$2,true)",
        )
        .bind(role)
        .bind(user)
        .execute(&mut *tx)
        .await
        .unwrap();
        let result = sqlx::query(sql).bind(uid(subject)).execute(&mut *tx).await;
        let changed = result.map(|r| r.rows_affected()).unwrap_or(0);
        assert_eq!(changed, rows, "{role} {user}: {sql}");
        tx.rollback().await.unwrap();
    }
}
