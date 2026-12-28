// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! A photo from a phone on a slow connection must still arrive (2026-12-28).
use super::*;
use std::time::Duration;

/// The whole request, body included, used to have 10 seconds. This one takes
/// longer than that to arrive and is stored like any other. It runs in real
/// time, against the real limits.
#[sqlx::test(migrations = "./migrations")]
async fn a_photo_that_takes_longer_than_the_request_limit_to_arrive_is_stored(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let patient = make_token(uid(PATIENT_USER_ID), "PATIENT");
    let (appointment, _) = book_and_confirm(&app, &patient).await;
    let body = serde_json::json!({
        "files": [{"mime_type": "image/jpeg", "base64_content": minimal_jpeg_base64()}]
    });
    // Spaces after the JSON make it as long as a real photo.
    let body = format!("{body}{}", " ".repeat(64 * 1024));
    let length = body.len();
    let start = body.as_bytes()[..1024].to_vec();
    let rest = body.as_bytes()[1024..].to_vec();
    let slow = futures_util::stream::unfold(0, move |part| {
        let (start, rest) = (start.clone(), rest.clone());
        async move {
            let bytes = match part {
                0 => start,
                1 => {
                    tokio::time::sleep(Duration::from_secs(11)).await;
                    rest
                }
                _ => return None,
            };
            Some((Ok::<_, std::io::Error>(bytes), part + 1))
        }
    });
    let mut request = Request::builder()
        .method("POST")
        .uri(format!("/api/v1/appointments/{appointment}/prescriptions"))
        .header("Authorization", format!("Bearer {patient}"))
        .header("Content-Type", "application/json")
        .header("Content-Length", length)
        .header("Idempotency-Key", Uuid::new_v4().to_string())
        .body(Body::from_stream(slow))
        .unwrap();
    request.extensions_mut().insert(random_peer());
    let answer = app.clone().oneshot(request).await.unwrap();
    assert_eq!(answer.status(), StatusCode::CREATED);
    assert_eq!(intake_page_count(&pool, appointment).await, 1);
}
