// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

use crate::crypto;
use crate::domain::ids::{DoctorProfileId, PatientProfileId, UserId};
use crate::domain::models::*;
use crate::repository::{doctor_repo, patient_repo, user_repo};
use chrono::{Duration, Utc};
use sqlx::PgPool;
use uuid::Uuid;

/// Synthetic fixtures, never real practitioner/registration identities.
/// Demo credentials, intentionally fixed so documentation/tests can reference them.
/// Only ever called when `ENVIRONMENT=development`.
pub const SEED_ADMIN_EMAIL: &str = "admin@hellodoctor.health";
pub const SEED_ADMIN_PASSWORD: &str = "AdminPass123!";
pub const SEED_DOCTOR1_LICENSE: &str = "SYNTH-KE-0001";
pub const SEED_DOCTOR1_EMAIL: &str = "sabrina.akter@hellodoctor.health";
pub const SEED_DOCTOR1_PASSWORD: &str = "Password123!";
pub const SEED_DOCTOR2_EMAIL: &str = "anika.rahman@hellodoctor.health";
pub const SEED_PATIENT_PHONE: &str = "+254700000002";

pub const ADMIN_USER_ID: &str = "a0000001-0000-0000-0000-000000000001";
pub const PATIENT_USER_ID: &str = "b0000001-0000-0000-0000-000000000001";
pub const PATIENT_PROFILE_ID: &str = "ba000001-0000-0000-0000-000000000001";
pub const DOCTOR1_USER_ID: &str = "10000001-0000-0000-0000-000000000001";
pub const DOCTOR1_PROFILE_ID: &str = "da000001-0000-0000-0000-000000000001";
pub const DOCTOR2_USER_ID: &str = "10000002-0000-0000-0000-000000000002";
pub const DOCTOR2_PROFILE_ID: &str = "da000002-0000-0000-0000-000000000002";

fn uid(s: &str) -> Uuid {
    Uuid::parse_str(s).unwrap()
}

/// Idempotent: safe to call on every startup. Seeds the fixed demo accounts the
/// handlers' hardcoded "current actor" placeholders (patient/doctor/admin) resolve to,
/// plus a second on-duty doctor and open schedule slots.
pub async fn seed_dev_data(pool: &PgPool) -> Result<(), sqlx::Error> {
    let now = Utc::now();

    // ---- Admin ----
    if user_repo::find_by_id(pool, UserId::from(uid(ADMIN_USER_ID)))
        .await?
        .is_none()
    {
        let password_hash =
            crypto::hash_password(SEED_ADMIN_PASSWORD).expect("seed admin password hash");
        let admin_user = User {
            id: UserId::from(uid(ADMIN_USER_ID)),
            phone_number: "+254700000001".into(),
            email: Some(SEED_ADMIN_EMAIL.into()),
            password_hash: Some(password_hash),
            role: UserRole::Admin,
            preferred_language: "en".into(),
            is_active: true,
            is_verified: true,
            created_at: now,
            updated_at: now,
            deleted_at: None,
        };
        user_repo::insert_user(pool, &admin_user).await?;
        // The upgrade test also fills the schema production runs, which may
        // not have the column yet.
        let has_level: bool = sqlx::query_scalar(
            "SELECT EXISTS(SELECT 1 FROM information_schema.columns \
              WHERE table_name='users' AND column_name='admin_level')",
        )
        .fetch_one(pool)
        .await?;
        if has_level {
            user_repo::set_admin_level(pool, admin_user.id, AdminLevel::Founding).await?;
        }
    }

    // ---- Demo patient (the fixed id every patient-facing handler currently assumes) ----
    if user_repo::find_by_id(pool, UserId::from(uid(PATIENT_USER_ID)))
        .await?
        .is_none()
    {
        let patient_user = User {
            id: UserId::from(uid(PATIENT_USER_ID)),
            phone_number: SEED_PATIENT_PHONE.into(),
            email: None,
            password_hash: None,
            role: UserRole::Patient,
            preferred_language: "en".into(),
            is_active: true,
            is_verified: true,
            created_at: now,
            updated_at: now,
            deleted_at: None,
        };
        user_repo::insert_user(pool, &patient_user).await?;

        patient_repo::insert(
            pool,
            &PatientProfile {
                id: PatientProfileId::from(uid(PATIENT_PROFILE_ID)),
                user_id: Some(UserId::from(uid(PATIENT_USER_ID))),
                full_name: "Patient User".into(),
                date_of_birth: chrono::NaiveDate::from_ymd_opt(1995, 1, 1).unwrap(),
                gender: Gender::Other,
                blood_group: None,
                weight_kg: None,
                emergency_contact_phone: None,
                emergency_contact_relation: None,
                guardian_patient_id: None,
                relationship: None,
                created_at: now,
                updated_at: now,
            },
        )
        .await?;
    }

    // ---- Doctor 1 (synthetic fixture: Dr. Synthetic Doctor One) ----
    if doctor_repo::find_by_id(pool, DoctorProfileId::from(uid(DOCTOR1_PROFILE_ID)))
        .await?
        .is_none()
    {
        let password_hash =
            crypto::hash_password(SEED_DOCTOR1_PASSWORD).expect("seed doctor password hash");
        let doc1_user = User {
            id: UserId::from(uid(DOCTOR1_USER_ID)),
            phone_number: "+254700000101".into(),
            email: Some(SEED_DOCTOR1_EMAIL.into()),
            password_hash: Some(password_hash),
            role: UserRole::Doctor,
            preferred_language: "en".into(),
            is_active: true,
            is_verified: true,
            created_at: now,
            updated_at: now,
            deleted_at: None,
        };
        user_repo::insert_user(pool, &doc1_user).await?;

        doctor_repo::insert(
            pool,
            &DoctorProfile {
                id: DoctorProfileId::from(uid(DOCTOR1_PROFILE_ID)),
                user_id: UserId::from(uid(DOCTOR1_USER_ID)),
                full_name: "Dr. Synthetic Doctor One".into(),
                license_number: SEED_DOCTOR1_LICENSE.into(),
                license_authority: "KMPDC".into(),
                license_country: "KE".into(),
                primary_specialty: "Internal Medicine".into(),
                experience_years: 12,
                current_hospital: "Synthetic Nairobi Clinic One".into(),
                qualifications: vec!["MBBS".into(), "FCPS".into(), "MD".into()],
                residential_address: "Nairobi, Kenya".into(),
                verified_phone: "+254700000101".into(),
                is_on_duty: true,
                is_verified: true,
                professional_verification_status: ProfessionalVerificationStatus::Verified,
                professional_verification_reviewed_at: None,
                professional_verification_reviewed_by: None,
                professional_verification_note: None,
                created_at: now,
                updated_at: now,
                deleted_at: None,
            },
        )
        .await?;

        for i in 1..=5 {
            let start = now + Duration::hours(i);
            let end = start + Duration::minutes(15);
            doctor_repo::insert_slot(
                pool,
                &ScheduleSlot {
                    id: Uuid::new_v4(),
                    doctor_id: DoctorProfileId::from(uid(DOCTOR1_PROFILE_ID)),
                    start_time: start,
                    end_time: end,
                    status: SlotStatus::Available,
                    created_at: now,
                },
            )
            .await?;
        }
    }

    // ---- Doctor 2 (synthetic fixture: Dr. Synthetic Doctor Two) ----
    if doctor_repo::find_by_id(pool, DoctorProfileId::from(uid(DOCTOR2_PROFILE_ID)))
        .await?
        .is_none()
    {
        let doc2_user = User {
            id: UserId::from(uid(DOCTOR2_USER_ID)),
            phone_number: "+254700000102".into(),
            email: Some(SEED_DOCTOR2_EMAIL.into()),
            password_hash: None,
            role: UserRole::Doctor,
            preferred_language: "en".into(),
            is_active: true,
            is_verified: true,
            created_at: now,
            updated_at: now,
            deleted_at: None,
        };
        user_repo::insert_user(pool, &doc2_user).await?;

        doctor_repo::insert(
            pool,
            &DoctorProfile {
                id: DoctorProfileId::from(uid(DOCTOR2_PROFILE_ID)),
                user_id: UserId::from(uid(DOCTOR2_USER_ID)),
                full_name: "Dr. Synthetic Doctor Two".into(),
                license_number: "SYNTH-KE-0002".into(),
                license_authority: "KMPDC".into(),
                license_country: "KE".into(),
                primary_specialty: "Cardiology".into(),
                experience_years: 9,
                current_hospital: "Synthetic Nairobi Clinic Two".into(),
                qualifications: vec!["MBBS".into(), "MD (Cardiology)".into()],
                residential_address: "Nairobi, Kenya".into(),
                verified_phone: "+254700000102".into(),
                is_on_duty: true,
                is_verified: true,
                professional_verification_status: ProfessionalVerificationStatus::Verified,
                professional_verification_reviewed_at: None,
                professional_verification_reviewed_by: None,
                professional_verification_note: None,
                created_at: now,
                updated_at: now,
                deleted_at: None,
            },
        )
        .await?;
    }

    Ok(())
}

/// Stable development-only identities must never authenticate in deployed modes,
/// even if a development database was accidentally copied into production.
pub fn is_fixture_user(user: Uuid) -> bool {
    [
        ADMIN_USER_ID,
        PATIENT_USER_ID,
        DOCTOR1_USER_ID,
        DOCTOR2_USER_ID,
    ]
    .iter()
    .any(|value| user.to_string() == *value)
}
