//! Count once, show to all (product owner, 2027-01-02): what many Admins,
//! patients and Peer Navigators look at together is read from the database
//! once, and is cut into searches and pages in memory.
use super::heavy_pages::{add_staff, names, shown};
use super::peer_navigators::approved_peer_with_slots;
use super::qna_audit::answered_question;
use super::*;
use hellodoctor_backend::shared_answers::SharedAnswers;
use serde_json::json;

/// The app as it runs for real: answers are kept.
async fn real_app(pool: PgPool) -> (axum::Router, PgPool) {
    let mut config = test_config();
    config.global_ip_rate_limit_per_min = 100_000;
    let (_, pool, mut state) = test_app_and_state_with_config(pool, config).await;
    state.shared_answers = Arc::new(SharedAnswers::default());
    (create_router(state), pool)
}

/// A Peer Navigator waits for approval, without the server knowing of it.
async fn waits_again(pool: &PgPool, name: &str) {
    let mut tx = pool.begin().await.unwrap();
    sqlx::query("SELECT set_config('app.current_role', 'ADMIN', true)")
        .execute(&mut *tx)
        .await
        .unwrap();
    let changed =
        sqlx::query("UPDATE peer_profiles SET approval_status='PENDING' WHERE full_name LIKE $1")
            .bind(name)
            .execute(&mut *tx)
            .await
            .unwrap();
    assert_eq!(changed.rows_affected(), 1);
    tx.commit().await.unwrap();
}

/// Twenty Admins ask for the same at the same moment.
async fn twenty(app: &axum::Router, asked: &str) -> Vec<Value> {
    futures_util::future::join_all((0..20).map(|_| shown(app, asked))).await
}

#[sqlx::test(migrations = "./migrations")]
async fn twenty_admins_get_one_count_until_something_changes(pool: PgPool) {
    let (app, pool) = real_app(pool).await;
    add_staff(&pool, "PEER", 45).await;
    waits_again(&pool, "%12 Zed").await;

    let answers = twenty(&app, "programme-results?days=30").await;
    let counted = &answers[0]["counted_at"];
    assert!(counted.is_string());
    assert!(answers.iter().all(|a| a["counted_at"] == *counted));
    // A county, all peers, a search and another order come from that count.
    for asked in [
        "programme-results?days=30&county=Kisumu",
        "programme-peers?days=30",
        "programme-peers?days=30&q=zed&sort=name&limit=20&offset=20",
    ] {
        assert_eq!(shown(&app, asked).await["counted_at"], *counted, "{asked}");
    }
    // Another period is another count.
    let week = shown(&app, "programme-results?days=7").await;
    assert_ne!(week["counted_at"], *counted);

    // The lists: who joins by another way is there half a minute later, and
    // at once when an Admin has changed something.
    let waiting = "peers/page?status=PENDING";
    assert_eq!(shown(&app, waiting).await["totals"]["pending"], 1);
    waits_again(&pool, "%13 Zed").await;
    assert_eq!(shown(&app, waiting).await["totals"]["pending"], 1);
    let peer: Uuid =
        sqlx::query_scalar("SELECT id FROM peer_profiles WHERE full_name LIKE '%12 Zed'")
            .fetch_one(&pool)
            .await
            .unwrap();
    // Opening somebody is written down, but changes nothing in the lists.
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let opened = json!({"resource_type": "PEER_NAVIGATOR", "resource_id": peer});
    let opened = post(&app, "/api/v1/admin/audit/views", Some(&admin), &opened).await;
    assert!(opened.status().is_success());
    assert_eq!(shown(&app, waiting).await["totals"]["pending"], 1);
    let approve = format!("/api/v1/admin/peers/{peer}/approve");
    let approved = post(&app, &approve, Some(&admin), &json!({})).await;
    assert_eq!(approved.status(), StatusCode::OK);
    let now = shown(&app, waiting).await;
    assert_eq!(names(&now), ["Staff 13 Zed"]);
    // The results of a period stay for their minute; they say when they were
    // counted.
    let results = shown(&app, "programme-results?days=30").await;
    assert_eq!(results["counted_at"], *counted);

    // Kept answers are for those who may see them, each time.
    let content = "UPDATE users SET admin_level='CONTENT' WHERE id=$1";
    let content = sqlx::query(content).bind(uid(ADMIN_USER_ID));
    content.execute(&pool).await.unwrap();
    let refused = get(&app, &format!("/api/v1/admin/{waiting}"), Some(&admin)).await;
    assert_eq!(refused.status(), StatusCode::FORBIDDEN);
    let numbers = shown(&app, "programme-results?days=30").await;
    assert_eq!(numbers["counted_at"], results["counted_at"]);
    assert!(numbers.get("peers").is_none());
}

/// The bell: one reading for all Admins, each without what they did
/// themselves, and nothing is lost between two checks.
#[sqlx::test(migrations = "./migrations")]
async fn the_bell_is_read_once_for_all_admins(pool: PgPool) {
    let (app, pool) = real_app(pool).await;
    let (me, other) = (uid(ADMIN_USER_ID), Uuid::new_v4());
    sqlx::query(
        "INSERT INTO users(id,phone_number,email,role,admin_level,is_active,is_verified) \
         VALUES($1,'+254711220399','second.admin@example.test','ADMIN','FOUNDING',true,true)",
    )
    .bind(other)
    .execute(&pool)
    .await
    .unwrap();
    fixture_session(&pool, other).await;
    let did = |who: Uuid, hours: i32| {
        sqlx::query(
            "INSERT INTO audit_events(actor_id,actor_role,action,resource_type,result,created_at) \
             VALUES($1,'ADMIN','PEER_NAVIGATOR_APPROVED','PEER_NAVIGATOR','SUCCESS', \
                    now()-$2*interval '1 hour')",
        )
        .bind(who)
        .bind(hours)
    };
    for (who, hours) in [(me, 1), (me, 2), (other, 3), (other, 60)] {
        did(who, hours).execute(&pool).await.unwrap();
    }
    let bell = |who: Uuid, since: Option<DateTime<Utc>>| {
        let (app, token) = (app.clone(), make_token(who, "ADMIN"));
        async move {
            let mut path = "/api/v1/admin/notifications".to_string();
            if let Some(since) = since {
                let since = since.to_rfc3339_opts(chrono::SecondsFormat::Micros, true);
                path += &format!("?since={since}");
            }
            let answer = get(&app, &path, Some(&token)).await;
            assert_eq!(answer.status(), StatusCode::OK);
            json_body(answer).await["data"].clone()
        }
    };
    let many = |answer: &Value| answer["items"].as_array().unwrap().len();
    let (mine, theirs) = (bell(me, None).await, bell(other, None).await);
    assert_eq!((many(&mine), many(&theirs)), (1, 2));
    assert_eq!(mine["server_time"], theirs["server_time"], "one reading");
    // Somebody who was away for three days is told of those days too.
    let away = Utc::now() - chrono::Duration::days(3);
    assert_eq!(many(&bell(me, Some(away)).await), 2);

    // What happens after the reading is not in the kept answer, which says
    // from when to ask again; so the next reading has it.
    did(other, 0).execute(&pool).await.unwrap();
    let read_at: DateTime<Utc> = mine["server_time"].as_str().unwrap().parse().unwrap();
    let kept = bell(me, Some(read_at)).await;
    assert_eq!(
        (many(&kept), &kept["server_time"]),
        (0, &mine["server_time"])
    );
    assert_eq!(many(&bell(me, Some(Utc::now())).await), 0);
    let change = json!({"note": "Not complete"});
    let token = make_token(me, "ADMIN");
    add_staff(&pool, "PEER", 1).await;
    let peer: Uuid = sqlx::query_scalar("SELECT id FROM peer_profiles WHERE full_name LIKE '%Zed'")
        .fetch_one(&pool)
        .await
        .unwrap();
    let suspend = format!("/api/v1/admin/peers/{peer}/suspend");
    let suspended = post(&app, &suspend, Some(&token), &change).await;
    assert_eq!(suspended.status(), StatusCode::OK);
    let next = bell(me, Some(read_at)).await;
    assert_eq!(many(&next), 1, "{next}");
}

#[sqlx::test(migrations = "./migrations")]
async fn every_peer_navigator_is_on_one_page_of_the_results(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    add_staff(&pool, "PEER", 45).await;
    sqlx::query("UPDATE peer_profiles SET county='Nairobi' WHERE full_name LIKE '%4_ Zed'")
        .execute(&pool)
        .await
        .unwrap();
    let names = |answer: &Value| -> Vec<String> {
        let people = answer["people"].as_array().unwrap().iter();
        people
            .map(|p| p["peer_name"].as_str().unwrap().into())
            .collect()
    };
    let mut seen = Vec::new();
    for offset in [0, 20, 40] {
        let asked = format!("programme-peers?sort=name&limit=20&offset={offset}");
        let page = shown(&app, &asked).await;
        assert_eq!(page["totals"]["matching"], 44, "number 7 is suspended");
        seen.extend(names(&page));
    }
    seen.dedup();
    assert_eq!(seen.len(), 44);
    for (asked, people) in [
        ("works_in=Nairobi", 6),
        ("works_in=Kisumu", 38),
        ("q=staff%2012", 1),
        ("q=nobody", 0),
    ] {
        let page = shown(&app, &format!("programme-peers?{asked}")).await;
        assert_eq!(page["totals"]["matching"], people, "{asked}");
        assert_eq!(page["totals"]["peers"], 44, "{asked}");
    }
    let results = shown(&app, "programme-results").await;
    assert_eq!(results["peers"]["all"], 44);
    assert_eq!(results["peers"]["others"]["count"], 44);
}

#[sqlx::test(migrations = "./migrations")]
async fn a_patient_finds_every_peer_their_own_county_first(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    add_staff(&pool, "PEER", 45).await;
    sqlx::query("UPDATE peer_profiles SET county='Nairobi' WHERE full_name LIKE '%4_ Zed'")
        .execute(&pool)
        .await
        .unwrap();
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let peers = |query: &str| {
        let (app, patient) = (app.clone(), patient.clone());
        let uri = format!("/api/v1/peers{query}");
        async move {
            let answer = get(&app, &uri, Some(&patient)).await;
            assert_eq!(answer.status(), StatusCode::OK, "{uri}");
            json_body(answer).await["data"].clone()
        }
    };
    // An app from before the parts gets one plain list.
    assert_eq!(peers("").await.as_array().unwrap().len(), 44);
    assert!(peers("?limit=25").await["county"].is_null());

    let choose = |county: &str| {
        let (app, patient, body) = (app.clone(), patient.clone(), json!({ "county": county }));
        async move {
            let me = "/api/v1/patients/me";
            let answer = send(&app, "PATCH", me, Some(&patient), Some(&body), None).await;
            (answer.status(), get(&app, me, Some(&patient)).await)
        }
    };
    assert_eq!(choose("Siaya").await.0, StatusCode::UNPROCESSABLE_ENTITY);
    let (status, me) = choose(" nairobi").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(json_body(me).await["data"]["county"], "Nairobi");

    let first = peers("?limit=25&offset=0").await;
    assert_eq!(
        (&first["total"], &first["county"]),
        (&json!(44), &json!("Nairobi"))
    );
    let second = peers("?limit=25&offset=25").await;
    let mut counties = Vec::new();
    for page in [&first, &second] {
        for peer in page["peers"].as_array().unwrap() {
            counties.push(peer["county"].as_str().unwrap().to_owned());
        }
    }
    assert_eq!(counties.len(), 44);
    assert!(counties[..6].iter().all(|county| county == "Nairobi"));
    assert!(counties[6..].iter().all(|county| county == "Kisumu"));
    let found = peers("?limit=25&search=zed%2012").await;
    assert_eq!(names(&found), ["Staff 12 Zed"]);
    for bad in [
        "?limit=0",
        "?limit=101",
        "?limit=5&offset=-1",
        "?county=Kisumu",
    ] {
        let answer = get(&app, &format!("/api/v1/peers{bad}"), Some(&patient)).await;
        assert!(answer.status().is_client_error(), "{bad}");
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn a_peer_can_reach_every_doctor(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let (peer, _, _) =
        approved_peer_with_slots(&app, &pool, "reach.peer@example.test", "+254711220045", 0).await;
    add_staff(&pool, "DOCTOR", 120).await;
    let doctors = |query: &str| {
        let (app, peer) = (app.clone(), peer.clone());
        let uri = format!("/api/v1/peer/referral-doctors{query}");
        async move {
            let answer = get(&app, &uri, Some(&peer)).await;
            assert_eq!(answer.status(), StatusCode::OK, "{uri}");
            json_body(answer).await["data"].clone()
        }
    };
    // An app from before the parts gets one plain list.
    assert_eq!(doctors("").await.as_array().unwrap().len(), 100);
    let mut seen = std::collections::HashSet::new();
    let total = doctors("?limit=50").await["total"].as_u64().unwrap() as usize;
    assert!(total >= 120);
    for offset in (0..total).step_by(50) {
        let page = doctors(&format!("?limit=50&offset={offset}")).await;
        for doctor in page["doctors"].as_array().unwrap() {
            assert!(seen.insert(doctor["id"].to_string()), "twice");
        }
        // Of all doctors, not only of those on the page.
        assert!(page["specialties"].as_array().unwrap().len() > 1);
    }
    assert_eq!(seen.len(), total);
    let family = doctors("?limit=50&specialty=family%20medicine&search=zed").await;
    assert_eq!(family["total"], 120);
}

/// What an Admin decides is in the shared lists at once: a reviewed answer no
/// longer waits, and patients no longer find a withdrawn doctor.
#[sqlx::test(migrations = "./migrations")]
async fn a_review_and_a_withdrawal_are_seen_at_once(pool: PgPool) {
    let (app, pool) = real_app(pool).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");

    let (_, answer) = answered_question(&app, &pool, "What helps in the heat?").await;
    let waiting = "qna/answers?status=UNREVIEWED&search=HEAT";
    let found = shown(&app, waiting).await;
    assert_eq!(found["total"], 1);
    assert_eq!(found["items"][0]["answer_id"], json!(answer));
    // A second one is there half a minute later; the page past the end is empty.
    answered_question(&app, &pool, "Is the heat dangerous?").await;
    assert_eq!(shown(&app, waiting).await["total"], 1);
    let past = shown(&app, &format!("{waiting}&offset=20")).await;
    assert!(past["items"].as_array().unwrap().is_empty());
    let review = format!("/api/v1/admin/qna/answers/{answer}/reviews");
    let approve = json!({"decision": "APPROVED", "note": "Read."});
    let reviewed = post(&app, &review, Some(&admin), &approve).await;
    assert_eq!(reviewed.status(), StatusCode::OK);
    let left = shown(&app, waiting).await;
    assert_eq!(
        (&left["total"], &left["counts"]["APPROVED"]),
        (&json!(1), &json!(1))
    );
    assert_ne!(left["items"][0]["answer_id"], json!(answer));

    let listed = || async {
        let list = get(&app, "/api/v1/doctors", Some(&patient)).await;
        json_body(list)
            .await
            .to_string()
            .contains(DOCTOR1_PROFILE_ID)
    };
    assert!(listed().await);
    let revoke = format!("/api/v1/admin/doctors/{DOCTOR1_PROFILE_ID}/revoke");
    let reason = json!({"reason": "KMPDC licence expired."});
    let revoked = post(&app, &revoke, Some(&admin), &reason).await;
    assert_eq!(revoked.status(), StatusCode::OK);
    assert!(!listed().await);
}
