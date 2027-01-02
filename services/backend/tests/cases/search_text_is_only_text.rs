//! Whatever is typed into a search field is text to look for, never a command
//! and never a pattern (product owner, 2027-01-02).
use super::admin_access_sweep::{clear_rate_limits, settled};
use super::peer_navigators::approved_peer_with_slots;
use super::*;

/// What somebody could type to make the database, a web page or a spreadsheet
/// obey. The sleep would outlast the request's own time limit.
const HOSTILE: [&str; 13] = [
    "' OR '1'='1",
    "'; DROP TABLE peer_referrals; --",
    "') UNION SELECT password_hash FROM users --",
    "'||(SELECT pg_sleep(30))||'",
    "\" OR \"\"=\"",
    "%",
    "_",
    "\\",
    "$1",
    "<script>alert(1)</script>",
    "{{7*7}}${7*7}",
    "=1+1",
    "\u{0}",
];

fn is_refused(status: StatusCode) -> bool {
    [StatusCode::BAD_REQUEST, StatusCode::UNPROCESSABLE_ENTITY].contains(&status)
}

/// Every byte as %XX, as a hostile client may send it.
fn encoded(text: &str) -> String {
    text.bytes().map(|byte| format!("%{byte:02X}")).collect()
}

#[sqlx::test(migrations = "./migrations")]
async fn no_search_field_obeys_what_is_typed(pool: PgPool) {
    let mut config = test_config();
    config.global_ip_rate_limit_per_min = 100_000;
    let (app, pool, state) = test_app_and_state_with_config(pool, config).await;
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let (peer, _, _) =
        approved_peer_with_slots(&app, &pool, "text.peer@example.test", "+254711220046", 0).await;
    let users = "SELECT count(*) FROM users";
    let before: i64 = sqlx::query_scalar(users).fetch_one(&pool).await.unwrap();

    for (who, field) in [
        (&admin, "admin/activity?search="),
        (&admin, "admin/qna/answers?search="),
        (&admin, "admin/articles?search="),
        (&admin, "admin/facilities?search="),
        (&admin, "admin/patient-directory?limit=20&offset=0&q="),
        (&admin, "admin/doctor-directory?limit=20&offset=0&q="),
        (&admin, "admin/peers/page?limit=20&offset=0&q="),
        (&admin, "admin/peer-directory/page?limit=20&offset=0&q="),
        (&admin, "admin/programme-peers?days=30&q="),
        (&patient, "doctors?search="),
        (&patient, "doctors?specialty="),
        (&patient, "peers?limit=25&search="),
        (&patient, "facilities?search="),
        (&patient, "articles?search="),
        (&peer, "peer/referral-doctors?limit=25&search="),
        (&peer, "peer/referral-doctors?limit=25&specialty="),
    ] {
        // One account may ask 120 times a minute, and this asks more often and
        // faster than any person: where the server says "slow down", it waits.
        clear_rate_limits(&state.redis.pool).await;
        let status = |text: String| {
            let (app, uri) = (&app, format!("/api/v1/{field}{}", encoded(&text)));
            async move { settled(|| get(app, &uri, Some(who))).await }
        };
        assert_eq!(status("a".into()).await, StatusCode::OK, "{field}");
        for text in HOSTILE {
            let answer = status(text.into()).await;
            let refused = is_refused(answer);
            assert!(
                answer == StatusCode::OK || refused,
                "{field}{text}: {answer}"
            );
        }
        // Nobody types this much; it is refused before any list is looked at.
        let long = status("a".repeat(2000)).await;
        assert!(is_refused(long), "{field}: {long}");
    }

    let after: i64 = sqlx::query_scalar(users).fetch_one(&pool).await.unwrap();
    assert_eq!(before, after);
    let referrals = sqlx::query("SELECT 1 FROM peer_referrals").execute(&pool);
    assert!(referrals.await.is_ok());
}

#[sqlx::test(migrations = "./migrations")]
async fn the_doctor_search_looks_for_the_signs_themselves(pool: PgPool) {
    let (app, _) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let found = |text: String| {
        let (app, patient) = (&app, &patient);
        let uri = format!("/api/v1/doctors?search={}", encoded(&text));
        async move {
            let body = json_body(get(app, &uri, Some(patient)).await).await;
            body["data"].as_array().unwrap().clone()
        }
    };
    let everybody = found(String::new()).await;
    let name = everybody[0]["full_name"].as_str().unwrap().to_owned();
    assert!(found(name.to_uppercase()).await.contains(&everybody[0]));
    // These used to stand for "anything".
    for sign in ["%", "_", "%%%", "a%a"] {
        assert!(found(sign.into()).await.is_empty(), "{sign}");
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn the_activity_log_finds_an_action_by_any_part_of_its_name(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    sqlx::query(
        "INSERT INTO audit_events (actor_role, action, resource_type, created_at) \
         SELECT 'ADMIN', a, 'TEST_LOG', clock_timestamp() - n * interval '1 minute' \
         FROM unnest(ARRAY['ZEBRA_SEEN','ZEBRA_FED','OKAPI_SEEN']) a, generate_series(1, 30) n",
    )
    .execute(&pool)
    .await
    .unwrap();
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let found = |query: &str| {
        let (app, admin) = (&app, &admin);
        let uri = format!("/api/v1/admin/activity?{query}");
        async move {
            let body = json_body(get(app, &uri, Some(admin)).await).await;
            let action = |e: &Value| e["action"].as_str().unwrap().to_owned();
            let items = body["data"]["items"].as_array().unwrap();
            items.iter().map(action).collect::<Vec<_>>()
        }
    };
    let zebras = found("search=zebra&limit=100").await;
    assert_eq!(zebras.len(), 60);
    assert!(zebras.iter().all(|action| action.starts_with("ZEBRA_")));
    // Newest first, across the actions found.
    assert_ne!(zebras[0], zebras[1]);
    assert_eq!(found("search=okapi%20seen&limit=100").await.len(), 30);
    assert!(found("search=giraffe").await.is_empty());
    assert_eq!(found("limit=10").await.len(), 10);
}
