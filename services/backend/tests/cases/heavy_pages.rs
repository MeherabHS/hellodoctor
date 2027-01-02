//! Admin pages whose lists grow for years, and queries that take too long
//! (2026-12-28).
use super::*;
use hellodoctor_backend::repository::with_request_limits;
use serde_json::json;

/// A hundred slots of a quarter of an hour, one after the other.
async fn add_slots(pool: &PgPool, first: &str) {
    sqlx::query(
        "INSERT INTO doctor_schedule_slots(id, doctor_id, start_time, end_time, status) \
         SELECT gen_random_uuid(), $1, t, t + interval '15 minutes', 'AVAILABLE' \
         FROM generate_series($2::timestamptz, $2::timestamptz + interval '1485 minutes', \
                              interval '15 minutes') t",
    )
    .bind(uid(DOCTOR2_PROFILE_ID))
    .bind(first.parse::<DateTime<Utc>>().unwrap())
    .execute(pool)
    .await
    .unwrap();
}

async fn slots(app: &axum::Router, query: &str) -> Vec<Value> {
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    let page = get(app, &format!("/api/v1/admin/slots{query}"), Some(&admin)).await;
    assert_eq!(page.status(), StatusCode::OK);
    json_body(page).await["data"].as_array().unwrap().clone()
}

#[sqlx::test(migrations = "./migrations")]
async fn the_slot_page_reads_one_kenyan_day(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let everything = slots(&app, "").await.len();
    add_slots(&pool, "2025-03-04T00:00:00Z").await;
    add_slots(&pool, "2035-03-04T00:00:00Z").await;

    // Midnight in Nairobi is 21:00 UTC: 84 slots before it, 16 after.
    let day = slots(&app, "?date=2025-03-04").await;
    assert_eq!(day.len(), 84);
    assert_eq!(slots(&app, "?date=2025-03-05").await.len(), 16);
    assert!(slots(&app, "?date=2025-03-06").await.is_empty());
    let name: String = sqlx::query_scalar("SELECT full_name FROM doctor_profiles WHERE id=$1")
        .bind(uid(DOCTOR2_PROFILE_ID))
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(day[0]["doctor_name"], name);
    assert_eq!(day[0]["status"], "AVAILABLE");
    // Without a day: nothing older than a month, and all that is to come.
    assert_eq!(slots(&app, "").await.len(), everything + 100);
}

/// Family profiles of the seeded Patient, so they need no accounts.
async fn add_patient(pool: &PgPool, name: &str, gender: &str, born: &str) -> Uuid {
    sqlx::query_scalar(
        "INSERT INTO patient_profiles(id,user_id,guardian_patient_id,full_name,date_of_birth,gender,relationship) \
         VALUES(gen_random_uuid(),NULL,$1,$2,$3::date,$4::gender_enum,'Child') RETURNING id",
    )
    .bind(uid(PATIENT_PROFILE_ID))
    .bind(name)
    .bind(born)
    .bind(gender)
    .fetch_one(pool)
    .await
    .unwrap()
}

/// A visit made that many days ago.
async fn add_visit(pool: &PgPool, patient: Uuid, days_ago: i32, modality: &str) {
    sqlx::query(
        "INSERT INTO appointments(appointment_number,patient_id,doctor_id,slot_id,modality,status,created_at) \
         SELECT gen_random_uuid()::text,$1,doctor_id,id,$3::modality_enum,'COMPLETED',now()-$2*interval '1 day' \
           FROM doctor_schedule_slots ORDER BY start_time LIMIT 1",
    )
    .bind(patient)
    .bind(days_ago)
    .bind(modality)
    .execute(pool)
    .await
    .unwrap();
}

/// An Admin asks for a part of `patient-directory`, `doctor-directory` or
/// `peer-directory/page`.
async fn part(app: &axum::Router, asked: &str) -> axum::response::Response {
    let admin = make_token(uid(ADMIN_USER_ID), "ADMIN");
    get(app, &format!("/api/v1/admin/{asked}"), Some(&admin)).await
}

pub(super) async fn shown(app: &axum::Router, asked: &str) -> Value {
    let answer = part(app, asked).await;
    assert_eq!(answer.status(), StatusCode::OK, "{asked}");
    json_body(answer).await["data"].clone()
}

async fn directory(app: &axum::Router, query: &str) -> Value {
    shown(app, &format!("patient-directory{query}")).await
}

pub(super) fn names(answer: &Value) -> Vec<&str> {
    let list = ["patients", "doctors", "peers", "people"]
        .iter()
        .find_map(|people| answer[people].as_array());
    let people = list.unwrap();
    people
        .iter()
        .map(|p| p["full_name"].as_str().unwrap())
        .collect()
}

#[sqlx::test(migrations = "./migrations")]
async fn the_patient_directory_is_searched_and_filtered_by_the_server(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let before = directory(&app, "").await["totals"].clone();
    let neema = add_patient(&pool, "Neema Wanjik\u{fa} Zed", "FEMALE", "2004-05-06").await;
    let juma = add_patient(&pool, "Juma O'Brien Zed", "MALE", "1990-05-06").await;
    let asha = add_patient(&pool, "Asha Zed", "FEMALE", "1950-05-06").await;
    add_visit(&pool, juma, 3, "VIDEO").await;
    add_visit(&pool, juma, 90, "CHAT").await;
    add_visit(&pool, asha, 60, "CHAT").await;

    // The newest visit first, then those without one.
    let zed = directory(&app, "?q=zed").await;
    assert_eq!(
        names(&zed),
        ["Juma O'Brien Zed", "Asha Zed", "Neema Wanjik\u{fa} Zed"]
    );
    assert_eq!(zed["patients"][0]["consultations_count"], 2);
    assert_eq!(zed["patients"][0]["video_count"], 1);

    // Words in any order, without case, accents or punctuation; IDs as shown.
    let id = neema.simple().to_string();
    let id = format!("?q=%23PT-{}", id[..12].to_uppercase());
    for (query, found) in [
        ("?q=ZED%20wanjiku", "Neema Wanjik\u{fa} Zed"),
        ("?q=neemawanjiku", "Neema Wanjik\u{fa} Zed"),
        (id.as_str(), "Neema Wanjik\u{fa} Zed"),
        ("?q=obrien", "Juma O'Brien Zed"),
        ("?q=o'brien", "Juma O'Brien Zed"),
        ("?q=zed&gender=MALE", "Juma O'Brien Zed"),
        ("?q=zed&activity=active", "Juma O'Brien Zed"),
        ("?q=zed&activity=inactive", "Asha Zed"),
        ("?q=zed&activity=none", "Neema Wanjik\u{fa} Zed"),
        ("?q=zed&age_from=50", "Asha Zed"),
        ("?q=zed&age_from=18&age_to=24", "Neema Wanjik\u{fa} Zed"),
    ] {
        let answer = directory(&app, query).await;
        assert_eq!(names(&answer), [found], "{query}");
        assert_eq!(answer["totals"]["matching"], 1, "{query}");
    }
    for query in ["?q=zed%20nobody", "?q=zed&gender=OTHER"] {
        assert!(names(&directory(&app, query).await).is_empty(), "{query}");
    }
    // Signs that mean something to a database mean nothing here.
    let signs = directory(&app, "?q=%25_%27--").await["totals"].clone();
    assert_eq!(signs["matching"], signs["patients"]);

    // The numbers above the list count everybody, whatever is searched for.
    let now = &zed["totals"];
    for (number, more) in [("patients", 3), ("active", 1), ("video", 1), ("chat", 2)] {
        let was = before[number].as_i64().unwrap();
        assert_eq!(now[number], was + more, "{number}");
    }
    assert_eq!(now["matching"], 3);

    // The server takes 20 requests of all Admins together in one second.
    tokio::time::sleep(std::time::Duration::from_millis(1100)).await;

    // An Admin website from before the pages still gets everybody.
    let old = shown(&app, "patients").await;
    assert_eq!(old.as_array().unwrap().len(), now["patients"]);

    let long = format!("doctor-directory?q={}", "a".repeat(321));
    for asked in [
        "patient-directory?limit=0",
        "patient-directory?limit=5002",
        "patient-directory?names_from=A",
        "patient-directory?names_from=B&names_to=A",
        "doctor-directory?names_from=a&names_to=b",
        "patient-directory?offset=-1",
        "patient-directory?activity=ill",
        "peer-directory/page?status=ILL",
        long.as_str(),
    ] {
        let status = part(&app, asked).await.status();
        assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY, "{asked}");
    }
}

/// What the PDF of a directory asks for: the letters first, then the people
/// of the chosen ones, without counting anything a second time.
#[sqlx::test(migrations = "./migrations")]
async fn a_directory_is_read_by_letters_for_its_pdf(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    for (name, gender) in [
        ("Brian Zed", "MALE"),
        ("1st Baby Zed", "OTHER"),
        ("Amina Zed", "FEMALE"),
        ("dr. Cyrus Zed", "MALE"),
        ("\u{c1}bel Zed", "MALE"),
    ] {
        add_patient(&pool, name, gender, "2000-01-01").await;
    }
    // Titles and accents do not count; what starts with no letter comes last.
    let found = directory(&app, "?q=zed&only=letters").await;
    assert_eq!(found, json!({"letters": {"A": 2, "B": 1, "C": 1, "Z": 1}}));
    let men = directory(&app, "?q=zed&gender=MALE&only=letters").await;
    assert_eq!(men, json!({"letters": {"A": 1, "B": 1, "C": 1}}));

    let sorted = [
        "\u{c1}bel Zed",
        "Amina Zed",
        "Brian Zed",
        "dr. Cyrus Zed",
        "1st Baby Zed",
    ];
    let all = directory(&app, "?q=zed&only=people&order=name&limit=5001").await;
    assert_eq!(names(&all), sorted);
    assert!(all.get("totals").is_none());
    let some = "?q=zed&only=people&order=name&limit=5001&names_from=B&names_to=C";
    assert_eq!(names(&directory(&app, some).await), sorted[2..4]);
}

/// Accounts with a doctor or Peer Navigator profile each: "Staff 01 Zed" ...
pub(super) async fn add_staff(pool: &PgPool, role: &str, number: i32) {
    let profile = if role == "DOCTOR" {
        "INSERT INTO doctor_profiles(user_id,full_name,license_number,license_authority, \
                license_country,primary_specialty,experience_years,current_hospital, \
                residential_address,verified_phone,is_verified, \
                professional_verification_status) \
         SELECT id,'Staff '||right(phone_number,2)||' Zed','ZD/'||right(phone_number,4),'KMPDC','KE', \
                'Family Medicine',5,'Lakeside Hospital','Plot 1','+254700000000',true,'VERIFIED' \
           FROM users WHERE phone_number LIKE '+2547650%'"
    } else {
        "INSERT INTO peer_profiles(user_id,full_name,county,organization,approval_status) \
         SELECT id,'Staff '||right(phone_number,2)||' Zed','Kisumu','Youth Centre', \
                CASE WHEN right(phone_number,2)='07' THEN 'SUSPENDED' ELSE 'APPROVED' END \
           FROM users WHERE phone_number LIKE '+2547650%'"
    };
    sqlx::query(
        "INSERT INTO users(phone_number,email,role,is_active,is_verified) \
         SELECT '+2547650'||lpad(n::text,5,'0'),'staff'||n||'@example.test', \
                $1::user_role_enum,true,true \
           FROM generate_series(1,$2) n",
    )
    .bind(role)
    .bind(number)
    .execute(pool)
    .await
    .unwrap();
    sqlx::query(profile).execute(pool).await.unwrap();
}

/// Every page of 20 together shows everybody once.
async fn everybody_once(app: &axum::Router, asked: &str, people: usize) {
    let mut seen = std::collections::HashSet::new();
    for offset in (0..people).step_by(20) {
        let page = shown(app, &format!("{asked}&offset={offset}")).await;
        assert_eq!(page["totals"]["matching"], people);
        assert_eq!(names(&page).len(), (people - offset).min(20));
        for name in names(&page) {
            assert!(seen.insert(name.to_owned()), "{name} twice");
        }
    }
    assert_eq!(seen.len(), people);
}

/// The 45 of [`add_staff`] by letters, and from A to Z in one answer.
async fn for_its_pdf(app: &axum::Router, directory: &str) {
    let letters = shown(app, &format!("{directory}?q=zed&only=letters")).await;
    assert_eq!(letters, json!({"letters": {"S": 45}}));
    let file = format!("{directory}?q=zed&only=people&order=name&limit=5001");
    let people = shown(app, &format!("{file}&names_from=S&names_to=T")).await;
    let sorted: Vec<String> = (1..=45).map(|n| format!("Staff {n:02} Zed")).collect();
    assert_eq!(names(&people), sorted);
    let others = shown(app, &format!("{file}&names_from=A&names_to=R")).await;
    assert!(names(&others).is_empty());
}

#[sqlx::test(migrations = "./migrations")]
async fn the_doctors_directory_is_searched_page_by_page(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let before = shown(&app, "doctors").await.as_array().unwrap().len();
    add_staff(&pool, "DOCTOR", 45).await;
    // The oldest slot of all, which is the one that `add_visit` takes.
    sqlx::query(
        "INSERT INTO doctor_schedule_slots(doctor_id,start_time,end_time,status) \
         SELECT id,'2020-01-06T08:00Z','2020-01-06T08:15Z','AVAILABLE' \
           FROM doctor_profiles WHERE full_name='Staff 03 Zed'",
    )
    .execute(&pool)
    .await
    .unwrap();
    for modality in ["VIDEO", "CHAT", "CHAT"] {
        add_visit(&pool, uid(PATIENT_PROFILE_ID), 1, modality).await;
    }

    everybody_once(&app, "doctor-directory?q=zed", 45).await;
    let first = shown(&app, "doctor-directory?q=zed").await;
    assert_eq!(first["totals"]["doctors"], before + 45);
    assert_eq!(names(&first)[..2], ["Staff 01 Zed", "Staff 02 Zed"]);
    let third = &first["doctors"][2];
    assert_eq!(third["video_count"], 1);
    assert_eq!(third["chat_count"], 2);
    // The rows are the ones of the whole list.
    let whole = shown(&app, "doctors").await;
    let whole = whole.as_array().unwrap();
    assert_eq!(whole.iter().find(|d| d["id"] == third["id"]), Some(third));

    for_its_pdf(&app, "doctor-directory").await;
    // Name, registration number, specialty and hospital.
    for query in [
        "zed%20staff03",
        "ZD%2F0003",
        "zd0003",
        "staff03%20family%20lakeside",
    ] {
        let found = shown(&app, &format!("doctor-directory?q={query}")).await;
        assert_eq!(names(&found), ["Staff 03 Zed"], "{query}");
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn the_peer_directory_is_searched_and_filtered_by_the_server(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let before = shown(&app, "peer-directory/page").await["totals"].clone();
    add_staff(&pool, "PEER", 45).await;
    // Two of them have helped the seeded Patient, number 9 last.
    for (name, days_ago) in [("Staff 05 Zed", 2), ("Staff 09 Zed", 1)] {
        let slot: Uuid = sqlx::query_scalar(
            "INSERT INTO peer_slots(peer_id,start_time,end_time,status) \
             SELECT id,t,t+interval '10 minutes','BOOKED' \
               FROM peer_profiles, LATERAL (SELECT now()-$2*interval '1 day' AS t) day \
              WHERE full_name=$1 RETURNING id",
        )
        .bind(name)
        .bind(days_ago)
        .fetch_one(&pool)
        .await
        .unwrap();
        sqlx::query(
            "INSERT INTO peer_requests(patient_id,patient_user_id,peer_id,peer_user_id,slot_id, \
                    support_type,topic,patient_display_name,status,decided_at,completed_at) \
             SELECT $1,$2,p.id,p.user_id,$3,'CHAT','A topic','A.','COMPLETED',now(),now() \
               FROM peer_profiles p WHERE p.full_name=$4",
        )
        .bind(uid(PATIENT_PROFILE_ID))
        .bind(uid(PATIENT_USER_ID))
        .bind(slot)
        .bind(name)
        .execute(&pool)
        .await
        .unwrap();
    }

    everybody_once(&app, "peer-directory/page?q=zed", 45).await;
    let first = shown(&app, "peer-directory/page?q=zed").await;
    let newest = ["Staff 09 Zed", "Staff 05 Zed", "Staff 01 Zed"];
    assert_eq!(names(&first)[..3], newest);
    for (number, more) in [
        ("peers", 45),
        ("approved", 44),
        ("sessions_completed", 2),
        ("patients_supported", 2),
    ] {
        let was = before[number].as_i64().unwrap();
        assert_eq!(first["totals"][number], was + more, "{number}");
    }
    // Counts only: nothing a patient wrote.
    assert_eq!(first["peers"][0]["chat_sessions"], 1);
    assert!(!first.to_string().contains("topic"));
    // The whole list, for an older Admin website, has the same rows.
    let whole = shown(&app, "peer-directory").await;
    let whole = whole.as_array().unwrap();
    assert!(whole.contains(&first["peers"][0]));

    for_its_pdf(&app, "peer-directory/page").await;
    // Name, county, organisation, email and phone, as it is written or dialled.
    for (query, name) in [
        ("?q=zed%2012", "Staff 12 Zed"),
        ("?q=staff12%40example.test", "Staff 12 Zed"),
        ("?q=0765%20000%20012", "Staff 12 Zed"),
        ("?q=%2B254765000012", "Staff 12 Zed"),
        ("?q=kisumu%20youth%2012", "Staff 12 Zed"),
        ("?q=zed&status=SUSPENDED", "Staff 07 Zed"),
    ] {
        let found = shown(&app, &format!("peer-directory/page{query}")).await;
        assert_eq!(names(&found), [name], "{query}");
        assert_eq!(found["totals"]["matching"], 1, "{query}");
    }
}

/// Tens of thousands of patients: still one small answer, and nobody is left
/// out or shown twice from page to page.
#[sqlx::test(migrations = "./migrations")]
async fn a_directory_of_many_patients_is_read_page_by_page(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    sqlx::query(
        "INSERT INTO patient_profiles(id,user_id,guardian_patient_id,full_name,date_of_birth,gender,relationship) \
         SELECT gen_random_uuid(),NULL,$1,'Many '||(n%7)||CASE WHEN n<=45 THEN ' Few' ELSE '' END,'2000-01-01','OTHER','Child' \
           FROM generate_series(1,30000) n",
    )
    .bind(uid(PATIENT_PROFILE_ID))
    .execute(&pool)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO appointments(appointment_number,patient_id,doctor_id,slot_id,modality,status) \
         SELECT gen_random_uuid()::text,p.id,s.doctor_id,s.id,'CHAT','COMPLETED' FROM patient_profiles p, \
                (SELECT id,doctor_id FROM doctor_schedule_slots ORDER BY start_time LIMIT 1) s, generate_series(1,2)",
    )
    .execute(&pool)
    .await
    .unwrap();
    sqlx::query("VACUUM ANALYZE appointments, patient_profiles")
        .execute(&pool)
        .await
        .unwrap();

    let started = std::time::Instant::now();
    let first = directory(&app, "?q=many").await;
    let took = started.elapsed();
    eprintln!("one page of 30,000 patients: {took:?}");
    assert!(took.as_secs() < 4, "one page took {took:?}");
    assert_eq!(first["totals"]["matching"], 30_000);
    assert_eq!(names(&first).len(), 20);
    assert!(first.to_string().len() < 10_000);

    let started = std::time::Instant::now();
    let file = directory(&app, "?q=many&only=people&order=name&limit=5001").await;
    let took = started.elapsed();
    eprintln!("5,001 of 30,000 patients for a PDF: {took:?}");
    assert!(took.as_secs() < 4, "one file took {took:?}");
    assert_eq!(names(&file).len(), 5001);

    let mut seen = std::collections::HashSet::new();
    for (offset, rows) in [(0, 20), (20, 20), (40, 5), (60, 0)] {
        let page = directory(&app, &format!("?q=few&offset={offset}")).await;
        assert_eq!(page["totals"]["matching"], 45);
        let people = page["patients"].as_array().unwrap();
        assert_eq!(people.len(), rows);
        assert!(people.iter().all(|p| seen.insert(p["id"].to_string())));
    }

    let plan: Vec<String> = sqlx::query_scalar(
        "EXPLAIN SELECT patient_id, COUNT(*) FILTER(WHERE modality='CHAT'), MAX(created_at) \
           FROM appointments GROUP BY patient_id",
    )
    .fetch_all(&pool)
    .await
    .unwrap();
    eprintln!("{}", plan.join("\n"));
}

#[sqlx::test(migrations = "./migrations")]
async fn a_query_that_takes_too_long_is_ended_and_answered(pool: PgPool) {
    let limits = with_request_limits(pool.connect_options().as_ref().clone());
    let mut conn = sqlx::ConnectOptions::connect(&limits).await.unwrap();
    for (setting, value) in [
        ("statement_timeout", "8s"),
        ("idle_in_transaction_session_timeout", "30s"),
    ] {
        let now: String = sqlx::query_scalar("SELECT current_setting($1)")
            .bind(setting)
            .fetch_one(&mut conn)
            .await
            .unwrap();
        assert_eq!(now, value, "{setting}");
    }
    sqlx::query("SET statement_timeout = '50ms'")
        .execute(&mut conn)
        .await
        .unwrap();
    let error = sqlx::query("SELECT pg_sleep(5)")
        .execute(&mut conn)
        .await
        .unwrap_err();
    let answer = hellodoctor_backend::error::AppError::from(error);
    let answer = axum::response::IntoResponse::into_response(answer);
    assert_eq!(answer.status(), StatusCode::SERVICE_UNAVAILABLE);
    // The connection is free for the next request.
    let next: i32 = sqlx::query_scalar("SELECT 1")
        .fetch_one(&mut conn)
        .await
        .unwrap();
    assert_eq!(next, 1);
}
