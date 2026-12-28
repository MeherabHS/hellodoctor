//! Product-owner instructions of 2026-11-14:
//! - a patient can remove their own wrongly uploaded intake page and upload
//!   the right one, while the consultation still accepts uploads;
//! - a doctor's access to their own consultation's prescriptions and patient
//!   uploads lasts 20 days after the consultation ended (was: forever).
//!
//! Migrations `20261221000001_patient_intake_removal` and
//! `20261221000002_doctor_document_20_day_window`.

use super::*;

fn one_page() -> serde_json::Value {
    serde_json::json!({ "files": [{ "mime_type": "image/jpeg", "base64_content": minimal_jpeg_base64() }] })
}

async fn upload_pages(app: &axum::Router, token: &str, appointment: Uuid, n: usize) {
    let files: Vec<_> = (0..n)
        .map(|_| serde_json::json!({ "mime_type": "image/jpeg", "base64_content": minimal_jpeg_base64() }))
        .collect();
    let response = post(
        app,
        &format!("/api/v1/appointments/{appointment}/prescriptions"),
        Some(token),
        &serde_json::json!({ "files": files }),
    )
    .await;
    assert_eq!(response.status(), StatusCode::CREATED);
}

async fn listed(app: &axum::Router, token: &str, appointment: Uuid) -> serde_json::Value {
    let response = get(
        app,
        &format!("/api/v1/appointments/{appointment}/prescriptions"),
        Some(token),
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    json_body(response).await["data"].clone()
}

#[sqlx::test(migrations = "./migrations")]
async fn patient_removes_wrong_intake_page_and_reuploads(pool: PgPool) {
    let (app, pool, state) = test_app_and_state(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let (appointment, _) = book_and_confirm(&app, &patient).await;
    upload_pages(&app, &patient, appointment, 3).await;

    let before = listed(&app, &patient, appointment).await;
    assert_eq!(before["editable"], true);
    let docs = before["documents"].as_array().unwrap();
    assert_eq!(docs.len(), 3);
    let page_two = docs.iter().find(|d| d["page_number"] == 2).unwrap()["id"]
        .as_str()
        .unwrap()
        .to_string();
    let page_two_id = Uuid::parse_str(&page_two).unwrap();
    let object_key: String =
        sqlx::query_scalar("SELECT object_key FROM prescription_intake_documents WHERE id=$1")
            .bind(page_two_id)
            .fetch_one(&pool)
            .await
            .unwrap();

    // Another patient and the doctor cannot remove it.
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let remove_uri = format!("/api/v1/appointments/{appointment}/prescriptions/{page_two}");
    assert_eq!(
        delete(&app, &remove_uri, Some(&doctor)).await.status(),
        StatusCode::FORBIDDEN
    );

    let removed = delete(&app, &remove_uri, Some(&patient)).await;
    assert_eq!(removed.status(), StatusCode::OK);
    assert_eq!(
        delete(&app, &remove_uri, Some(&patient)).await.status(),
        StatusCode::NOT_FOUND,
        "a removed page is gone"
    );

    let after = listed(&app, &patient, appointment).await;
    let pages: Vec<i64> = after["documents"]
        .as_array()
        .unwrap()
        .iter()
        .map(|d| d["page_number"].as_i64().unwrap())
        .collect();
    assert_eq!(pages, vec![1, 3]);

    // The stored object is queued for durable deletion and is deleted.
    let queued: String = sqlx::query_scalar(
        "SELECT object_key FROM intake_document_removal_jobs WHERE document_id=$1",
    )
    .bind(page_two_id)
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(queued, object_key);
    hellodoctor_backend::services::notification_scheduler::run_intake_removal_cleanup(&state)
        .await
        .unwrap();
    let job_state: String =
        sqlx::query_scalar("SELECT state FROM intake_document_removal_jobs WHERE document_id=$1")
            .bind(page_two_id)
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(job_state, "COMPLETED");
    assert!(matches!(
        test_object_storage()
            .get(&object_store::path::Path::from(object_key))
            .await,
        Err(object_store::Error::NotFound { .. })
    ));

    // Re-upload fills the freed page number, and the cap still counts pages.
    upload_pages(&app, &patient, appointment, 1).await;
    let refilled = listed(&app, &patient, appointment).await;
    let mut pages: Vec<i64> = refilled["documents"]
        .as_array()
        .unwrap()
        .iter()
        .map(|d| d["page_number"].as_i64().unwrap())
        .collect();
    pages.sort();
    assert_eq!(pages, vec![1, 2, 3]);
    upload_pages(&app, &patient, appointment, 17).await;
    let over = post(
        &app,
        &format!("/api/v1/appointments/{appointment}/prescriptions"),
        Some(&patient),
        &one_page(),
    )
    .await;
    assert_eq!(over.status(), StatusCode::UNPROCESSABLE_ENTITY);
}

#[sqlx::test(migrations = "./migrations")]
async fn patient_cannot_remove_intake_after_consultation_completed(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let (appointment, _) = book_and_confirm(&app, &patient).await;
    upload_pages(&app, &patient, appointment, 1).await;
    let id: Uuid =
        sqlx::query_scalar("SELECT id FROM prescription_intake_documents WHERE appointment_id=$1")
            .bind(appointment)
            .fetch_one(&pool)
            .await
            .unwrap();
    sqlx::query("UPDATE appointments SET status='COMPLETED' WHERE id=$1")
        .bind(appointment)
        .execute(&pool)
        .await
        .unwrap();

    assert_eq!(listed(&app, &patient, appointment).await["editable"], false);
    let response = delete(
        &app,
        &format!("/api/v1/appointments/{appointment}/prescriptions/{id}"),
        Some(&patient),
    )
    .await;
    assert_eq!(response.status(), StatusCode::CONFLICT);
    let still: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM prescription_intake_documents WHERE appointment_id=$1",
    )
    .bind(appointment)
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(
        still, 1,
        "a completed consultation's upload stays in the record"
    );
}

#[sqlx::test(migrations = "./migrations")]
async fn doctor_document_access_ends_20_days_after_consultation(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let (appointment, _) = book_and_confirm(&app, &patient).await;
    upload_pages(&app, &patient, appointment, 1).await;
    open_clinical_window(&pool, appointment).await;
    sqlx::query("INSERT INTO consultation_sessions(appointment_id,agora_channel_name) VALUES($1,$1::text) ON CONFLICT(appointment_id) DO NOTHING")
        .bind(appointment)
        .execute(&pool)
        .await
        .unwrap();
    // A prescription needs a started consultation (2026-11-24).
    start_consultation(&pool, appointment).await;
    let rx = post(
        &app,
        &format!("/api/v1/consultations/{appointment}/prescription"),
        Some(&doctor),
        &serde_json::json!({"base64_photo":minimal_jpeg_base64(),"mime_type":"image/jpeg"}),
    )
    .await;
    assert_eq!(rx.status(), StatusCode::CREATED);
    let rx_id = json_body(rx).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    let intake_id: Uuid =
        sqlx::query_scalar("SELECT id FROM prescription_intake_documents WHERE appointment_id=$1")
            .bind(appointment)
            .fetch_one(&pool)
            .await
            .unwrap();
    let rx_uri = format!("/api/v1/appointments/{appointment}/documents/{rx_id}");
    let intake_uri = format!("/api/v1/appointments/{appointment}/documents/{intake_id}");
    let summary_uri = format!("/api/v1/doctor/consultations/{appointment}/summary");

    let end = |days: i32| {
        let pool = pool.clone();
        async move {
            sqlx::query("UPDATE appointments SET status='COMPLETED', completed_at=NOW()-make_interval(days=>$2) WHERE id=$1")
                .bind(appointment).bind(days).execute(&pool).await.unwrap();
            sqlx::query("UPDATE consultation_sessions SET ended_at=NOW()-make_interval(days=>$2) WHERE appointment_id=$1")
                .bind(appointment).bind(days).execute(&pool).await.unwrap();
        }
    };

    // Day 19 after the consultation: still open.
    end(19).await;
    assert_eq!(
        get(&app, &rx_uri, Some(&doctor)).await.status(),
        StatusCode::OK
    );
    assert_eq!(
        get(&app, &intake_uri, Some(&doctor)).await.status(),
        StatusCode::OK
    );
    let summary = json_body(get(&app, &summary_uri, Some(&doctor)).await).await;
    assert_eq!(
        summary["data"]["prescriptions"].as_array().unwrap().len(),
        1
    );
    assert_eq!(summary["data"]["documents"].as_array().unwrap().len(), 1);
    assert_eq!(summary["data"]["files_access_ended"], false);

    // Day 21: closed for the doctor, files and listing alike.
    end(21).await;
    assert_eq!(
        get(&app, &rx_uri, Some(&doctor)).await.status(),
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        get(&app, &intake_uri, Some(&doctor)).await.status(),
        StatusCode::NOT_FOUND
    );
    let summary = json_body(get(&app, &summary_uri, Some(&doctor)).await).await;
    assert_eq!(
        summary["data"]["prescriptions"].as_array().unwrap().len(),
        0
    );
    assert_eq!(summary["data"]["documents"].as_array().unwrap().len(), 0);
    assert_eq!(
        summary["data"]["files_access_ended"], true,
        "the client must say access ended, not that there were no files"
    );

    // The patient keeps access; Admin never opens clinical documents, inside
    // or outside the doctor's window (dd43bd7).
    assert_eq!(
        get(&app, &rx_uri, Some(&patient)).await.status(),
        StatusCode::OK
    );
    assert_eq!(
        get(
            &app,
            &rx_uri,
            Some(&token_for_real_role(&pool, "ADMIN").await)
        )
        .await
        .status(),
        StatusCode::FORBIDDEN
    );
}

#[sqlx::test(migrations = "./migrations")]
async fn a_clean_up_that_was_cut_off_does_not_use_up_a_try(pool: PgPool) {
    use hellodoctor_backend::repository::{appointment_repo, prescription_repo};
    let (app, pool) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let (appointment, _) = book_and_confirm(&app, &patient).await;
    let document = Uuid::new_v4();
    sqlx::query(
        "INSERT INTO intake_document_removal_jobs \
           (document_id, appointment_id, object_bucket, object_key) VALUES ($1,$2,'b','k')",
    )
    .bind(document)
    .bind(appointment)
    .execute(&pool)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO appointment_expiry_cleanup_jobs (appointment_id, object_bucket) \
         VALUES ($1,'b')",
    )
    .bind(appointment)
    .execute(&pool)
    .await
    .unwrap();
    let jobs = [
        "intake_document_removal_jobs",
        "appointment_expiry_cleanup_jobs",
    ];

    // Taken and cut off again and again, as with very slow storage.
    for _ in 0..=prescription_repo::MAX_INTAKE_REMOVAL_ATTEMPTS {
        let removals = prescription_repo::claim_intake_removal_jobs(&pool, 5)
            .await
            .unwrap();
        assert_eq!((removals.len(), removals[0].attempts), (1, 0));
        let expiries = appointment_repo::claim_expiry_cleanup_jobs(&pool, 5)
            .await
            .unwrap();
        assert_eq!((expiries.len(), expiries[0].attempts), (1, 0));
        for table in jobs {
            sqlx::query(&format!("UPDATE {table} SET lease_until=clock_timestamp()"))
                .execute(&pool)
                .await
                .unwrap();
        }
    }

    // One real failure is one try; the last one ends it.
    for (tries, over) in [(0, false), (1000, true)] {
        for table in jobs {
            sqlx::query(&format!("UPDATE {table} SET state='RUNNING', attempts=$1"))
                .bind(tries)
                .execute(&pool)
                .await
                .unwrap();
        }
        let error = "storage away";
        let removal = prescription_repo::finish_intake_removal_job(&pool, document, Some(error))
            .await
            .unwrap();
        let expiry = appointment_repo::mark_expiry_cleanup_retry(&pool, appointment, error)
            .await
            .unwrap();
        assert_eq!((removal, expiry), (over, over));
        for table in jobs {
            let (attempts, waits): (i32, bool) = sqlx::query_as(&format!(
                "SELECT attempts, next_attempt_at > clock_timestamp() FROM {table}"
            ))
            .fetch_one(&pool)
            .await
            .unwrap();
            assert_eq!((attempts, waits), (tries + 1, true), "{table}");
        }
    }
}

/// A missed visit never ends, so its 20 days count from the end of the booked
/// time (20261228000008). The pictures of a chat follow the same rule; what was
/// written stays readable, and the patient keeps everything.
#[sqlx::test(migrations = "./migrations")]
async fn files_of_a_missed_visit_close_20_days_after_the_booked_time(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let doctor = make_token(uid(DOCTOR1_USER_ID), "DOCTOR");
    let (appointment, _) = book_and_confirm(&app, &patient).await;
    upload_pages(&app, &patient, appointment, 1).await;
    open_clinical_window(&pool, appointment).await;
    let conversation_uri = format!("/api/v1/appointments/{appointment}/conversation");
    let conversation = json_body(get(&app, &conversation_uri, Some(&patient)).await).await;
    let chat = conversation["data"]["id"].as_str().unwrap().to_string();
    let sent = post_idem(
        &app,
        &format!("/api/v1/chat/{chat}/attachments"),
        Some(&patient),
        &serde_json::json!({"mime_type":"image/jpeg","base64_content":minimal_jpeg_base64()}),
        &Uuid::new_v4().to_string(),
    )
    .await;
    assert_eq!(sent.status(), StatusCode::CREATED);
    let message = json_body(sent).await["data"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    let intake: Uuid =
        sqlx::query_scalar("SELECT id FROM prescription_intake_documents WHERE appointment_id=$1")
            .bind(appointment)
            .fetch_one(&pool)
            .await
            .unwrap();
    let file_uri = format!("/api/v1/appointments/{appointment}/documents/{intake}");
    let picture_uri = format!("/api/v1/chat/{chat}/messages/{message}/attachment");
    let messages_uri = format!("/api/v1/chat/{chat}/messages");
    let summary_uri = format!("/api/v1/doctor/consultations/{appointment}/summary");

    let booked_time_ended = |days: i32| {
        let pool = pool.clone();
        async move {
            sqlx::query("UPDATE doctor_schedule_slots SET start_time=NOW()-make_interval(days=>$2,mins=>10), end_time=NOW()-make_interval(days=>$2) WHERE id=(SELECT slot_id FROM appointments WHERE id=$1)")
                .bind(appointment).bind(days).execute(&pool).await.unwrap();
        }
    };
    let status = |uri: String, token: String| {
        let app = app.clone();
        async move { get(&app, &uri, Some(&token)).await.status() }
    };

    // Not marked as missed: as before, a visit that is still open.
    booked_time_ended(21).await;
    assert_eq!(
        status(file_uri.clone(), doctor.clone()).await,
        StatusCode::OK
    );

    // Missed, day 19 after the booked time: still open.
    sqlx::query("UPDATE appointments SET missed_at=NOW() WHERE id=$1")
        .bind(appointment)
        .execute(&pool)
        .await
        .unwrap();
    booked_time_ended(19).await;
    for uri in [&file_uri, &picture_uri, &messages_uri] {
        let seen = status(uri.clone(), doctor.clone()).await;
        assert_eq!(seen, StatusCode::OK, "{uri}");
    }
    let summary = json_body(get(&app, &summary_uri, Some(&doctor)).await).await;
    assert_eq!(summary["data"]["documents"].as_array().unwrap().len(), 1);
    assert_eq!(summary["data"]["files_access_ended"], false);

    // Day 21: closed for the doctor, who still reads what was written.
    booked_time_ended(21).await;
    assert_eq!(
        status(file_uri.clone(), doctor.clone()).await,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        status(picture_uri.clone(), doctor.clone()).await,
        StatusCode::FORBIDDEN
    );
    let written = json_body(get(&app, &messages_uri, Some(&doctor)).await).await;
    assert_eq!(written["data"].as_array().unwrap().len(), 1);
    let summary = json_body(get(&app, &summary_uri, Some(&doctor)).await).await;
    assert_eq!(summary["data"]["documents"].as_array().unwrap().len(), 0);
    assert_eq!(summary["data"]["files_access_ended"], true);
    for uri in [&file_uri, &picture_uri] {
        let seen = status(uri.clone(), patient.clone()).await;
        assert_eq!(seen, StatusCode::OK, "{uri}");
    }

    // The patient's next visit shows the old one, and says the same.
    let (next, _) = book_and_confirm(&app, &patient).await;
    open_clinical_window(&pool, next).await;
    let history_uri = format!("/api/v1/doctor/appointments/{next}/patient-history");
    let history = json_body(get(&app, &history_uri, Some(&doctor)).await).await;
    let row = &history["data"][0];
    assert_eq!(
        row["historical_appointment_id"].as_str(),
        Some(appointment.to_string().as_str())
    );
    assert_eq!(row["files_access_ended"], true);
    let from_next = format!("{file_uri}?current_appointment_id={next}");
    assert_eq!(
        status(from_next, doctor.clone()).await,
        StatusCode::NOT_FOUND
    );

    // A visit that was held: its chat pictures close with its files.
    for (days, expected) in [(19, StatusCode::OK), (21, StatusCode::FORBIDDEN)] {
        sqlx::query("UPDATE appointments SET status='COMPLETED', completed_at=NOW()-make_interval(days=>$2) WHERE id=$1")
            .bind(appointment)
            .bind(days)
            .execute(&pool)
            .await
            .unwrap();
        let seen = status(picture_uri.clone(), doctor.clone()).await;
        assert_eq!(seen, expected, "day {days}");
    }
}
