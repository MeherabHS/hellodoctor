//! Patients give a residential address at registration (product-owner
//! instruction 2026-11-14; migration `20261221000004`). It is required,
//! shown only on the patient's own profile, editable there, and cleared by
//! account erasure.

use super::*;

#[sqlx::test(migrations = "./migrations")]
async fn patient_registration_requires_and_stores_residential_address(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let base = serde_json::json!({
        "full_name": "Address Patient",
        "date_of_birth": "1990-05-01",
        "gender": "FEMALE",
        "email": "address.patient@example.test",
        "phone_number": "+254700009971",
        "password": "Synthetic-Pass-2026!"
    });
    for bad in [
        serde_json::Value::Null,
        serde_json::json!(""),
        serde_json::json!("  ab "),
    ] {
        let mut payload = base.clone();
        if !bad.is_null() {
            payload["residential_address"] = bad.clone();
        }
        let response = post(&app, "/api/v1/auth/patient/register", None, &payload).await;
        assert_eq!(
            response.status(),
            StatusCode::UNPROCESSABLE_ENTITY,
            "address {bad} must be rejected"
        );
    }

    let started = json_body(
        patient_email_registration(&app, "address.patient@example.test", "+254700009971").await,
    )
    .await;
    let created = post(
        &app,
        "/api/v1/auth/patient/verify-otp",
        None,
        &serde_json::json!({
            "challenge_token": started["data"]["challenge_token"],
            "otp_code": started["data"]["debug_otp_code"],
            "accepted_documents": current_patient_acceptances(&pool).await
        }),
    )
    .await;
    assert_eq!(created.status(), StatusCode::OK);
    let token = json_body(created).await["data"]["access_token"]
        .as_str()
        .unwrap()
        .to_string();

    let me = json_body(get(&app, "/api/v1/patients/me", Some(&token)).await).await;
    assert_eq!(me["data"]["residential_address"], "Kilimani, Nairobi");
    assert!(
        me["data"]["county"].is_null(),
        "an app that does not ask yet"
    );

    let updated = send(
        &app,
        "PATCH",
        "/api/v1/patients/me",
        Some(&token),
        Some(&serde_json::json!({"residential_address": "  Westlands, Nairobi  "})),
        None,
    )
    .await;
    assert_eq!(updated.status(), StatusCode::OK);
    let me = json_body(get(&app, "/api/v1/patients/me", Some(&token)).await).await;
    assert_eq!(me["data"]["residential_address"], "Westlands, Nairobi");

    let too_short = send(
        &app,
        "PATCH",
        "/api/v1/patients/me",
        Some(&token),
        Some(&serde_json::json!({"residential_address": "x"})),
        None,
    )
    .await;
    assert_eq!(too_short.status(), StatusCode::UNPROCESSABLE_ENTITY);
}

/// The county is chosen at sign-up (product owner, 2027-01-02) and is gone
/// after an erasure, like the address.
#[sqlx::test(migrations = "./migrations")]
async fn a_new_patient_chooses_kisumu_or_nairobi(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let mut form = serde_json::json!({
        "full_name": "County Patient",
        "date_of_birth": "1990-05-01",
        "gender": "FEMALE",
        "email": "county.patient@example.test",
        "phone_number": "+254700009972",
        "password": "Synthetic-Pass-2026!",
        "residential_address": "Nyalenda, Kisumu",
        "county": "Siaya"
    });
    let register = "/api/v1/auth/patient/register";
    let refused = post(&app, register, None, &form).await;
    assert_eq!(refused.status(), StatusCode::UNPROCESSABLE_ENTITY);
    form["county"] = serde_json::json!("Kisumu");
    let started = json_body(post(&app, register, None, &form).await).await;
    let created = post(
        &app,
        "/api/v1/auth/patient/verify-otp",
        None,
        &serde_json::json!({
            "challenge_token": started["data"]["challenge_token"],
            "otp_code": started["data"]["debug_otp_code"],
            "accepted_documents": current_patient_acceptances(&pool).await
        }),
    )
    .await;
    assert_eq!(created.status(), StatusCode::OK);
    let created = json_body(created).await;
    let token = created["data"]["access_token"].as_str().unwrap();
    let me = json_body(get(&app, "/api/v1/patients/me", Some(token)).await).await;
    assert_eq!(me["data"]["county"], "Kisumu");
    assert_eq!(me["data"]["residential_address"], "Nyalenda, Kisumu");
}

/// Bug audit F9 (2026-12-22): emptying an optional field on the profile form
/// was ignored, so a blood group, weight or emergency contact could never be
/// removed. `clear` names the optional fields to empty; nothing else can be
/// cleared, and a rejected request changes nothing.
#[sqlx::test(migrations = "./migrations")]
async fn patient_can_clear_optional_profile_fields(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let login = seed_patient_email_login(&app, &pool).await;
    let token = login["access_token"].as_str().unwrap().to_string();
    let patch = |body: serde_json::Value| {
        let app = app.clone();
        let token = token.clone();
        async move {
            send(
                &app,
                "PATCH",
                "/api/v1/patients/me",
                Some(&token),
                Some(&body),
                None,
            )
            .await
            .status()
        }
    };

    let filled = serde_json::json!({
        "blood_group": "O+",
        "weight_kg": "61.5",
        "emergency_contact_phone": "+254711223344",
        "emergency_contact_relation": "Sister"
    });
    assert_eq!(patch(filled).await, StatusCode::OK);
    let me = json_body(get(&app, "/api/v1/patients/me", Some(&token)).await).await;
    assert_eq!(me["data"]["blood_group"], "O+");
    assert_eq!(me["data"]["emergency_contact_phone"], "+254711223344");
    let name = me["data"]["full_name"].clone();
    let profile_id = me["data"]["id"].as_str().unwrap().parse::<Uuid>().unwrap();

    for bad in [
        serde_json::json!({"clear": ["full_name"]}),
        serde_json::json!({"clear": ["residential_address"]}),
        serde_json::json!({"clear": ["date_of_birth"]}),
        serde_json::json!({"blood_group": "A+", "clear": ["blood_group"]}),
        serde_json::json!({"emergency_contact_relation": "Aunt", "clear": ["nonsense"]}),
    ] {
        assert_eq!(
            patch(bad.clone()).await,
            StatusCode::UNPROCESSABLE_ENTITY,
            "{bad} must be rejected"
        );
    }
    let me = json_body(get(&app, "/api/v1/patients/me", Some(&token)).await).await;
    assert_eq!(
        me["data"]["blood_group"], "O+",
        "a rejected request changes nothing"
    );
    assert_eq!(me["data"]["emergency_contact_relation"], "Sister");

    let cleared = serde_json::json!({
        "emergency_contact_relation": "Brother",
        "clear": ["blood_group", "weight_kg", "emergency_contact_phone"]
    });
    assert_eq!(patch(cleared.clone()).await, StatusCode::OK);
    // Sending the same request again is harmless.
    assert_eq!(patch(cleared).await, StatusCode::OK);
    let me = json_body(get(&app, "/api/v1/patients/me", Some(&token)).await).await;
    assert!(me["data"]["blood_group"].is_null());
    assert!(me["data"]["weight_kg"].is_null());
    assert!(me["data"]["emergency_contact_phone"].is_null());
    assert_eq!(me["data"]["emergency_contact_relation"], "Brother");
    assert_eq!(
        me["data"]["full_name"], name,
        "required fields are untouched"
    );

    // The stored row agrees with what the API reports.
    let stored: String = sqlx::query_scalar(
        "SELECT concat_ws('|', COALESCE(blood_group, '-'), COALESCE(weight_kg::text, '-'), \
         COALESCE(emergency_contact_phone, '-'), emergency_contact_relation) \
         FROM patient_profiles WHERE id = $1",
    )
    .bind(profile_id)
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(stored, "-|-|-|Brother");

    // A patch without `clear` (every app released before this fix) still
    // leaves missing fields as they are.
    let only_blood_group = serde_json::json!({"blood_group": "B-"});
    assert_eq!(patch(only_blood_group).await, StatusCode::OK);
    let me = json_body(get(&app, "/api/v1/patients/me", Some(&token)).await).await;
    assert_eq!(me["data"]["blood_group"], "B-");
    assert_eq!(me["data"]["emergency_contact_relation"], "Brother");
}

/// EC-30 (edge cases 2027-01-01): a weight typed as "62,5" was refused in
/// axum's plain text, which the apps showed as a lost internet connection.
#[sqlx::test(migrations = "./migrations")]
async fn a_weight_that_is_no_number_is_refused_in_our_own_words(pool: PgPool) {
    let (app, pool) = test_app(pool).await;
    let login = seed_patient_email_login(&app, &pool).await;
    let token = login["access_token"].as_str().unwrap();
    let before = json_body(get(&app, "/api/v1/patients/me", Some(token)).await).await;
    let refused = send(
        &app,
        "PATCH",
        "/api/v1/patients/me",
        Some(token),
        Some(&serde_json::json!({"blood_group": "AB-", "weight_kg": "62,5"})),
        None,
    )
    .await;
    assert_eq!(refused.status(), StatusCode::UNPROCESSABLE_ENTITY);
    let body = json_body(refused).await;
    assert_eq!(body["success"], false);
    assert!(!body["error"]["message"].as_str().unwrap().is_empty());
    let after = json_body(get(&app, "/api/v1/patients/me", Some(token)).await).await;
    assert_eq!(before["data"], after["data"], "nothing is half saved");
}
