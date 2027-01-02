// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Lists of people that many look at together. Each is read from the database
//! once for all of them (`shared_answers.rs`); searches, filters and pages are
//! cut from it in memory (`directory_search.rs`), so that typing a name costs
//! the database nothing. The caller checks the person's rights first.
use crate::auth_context::AuthContext;
use crate::domain::ids::{DoctorProfileId, UserId};
use crate::domain::models::{DoctorProfile, ProfessionalVerificationStatus};
use crate::error::AppError;
use crate::repository::directory_search::People;
use crate::repository::doctor_repo::PublicDoctorProfile;
use crate::repository::patient_repo::{self, AdminPatient};
use crate::repository::peer_repo::{self, PeerDirectoryEntry, PeerDirectoryRow};
use crate::repository::{doctor_repo, AppState};
use crate::shared_answers::{Answer, Area};
use chrono::{DateTime, Utc};
use serde::Serialize;
use std::sync::Arc;
use uuid::Uuid;

type Everybody<T> = Result<Arc<Answer<People<T>>>, AppError>;

/// The Admin's patients, the newest visit first. An ID is found as it is
/// shown on the page ("#PT-1A2B3").
pub async fn patients(state: &AppState, ctx: &AuthContext) -> Everybody<AdminPatient> {
    let (db, ctx) = (state.clone(), ctx.clone());
    let read = move || async move {
        let mut tx = db.begin_authed(&ctx).await?;
        let rows = patient_repo::directory(&mut *tx).await?;
        tx.commit().await?;
        People::prepared(rows, |p: &AdminPatient| {
            let id = p.id.into_inner();
            let texts = vec![p.full_name.clone(), format!("pt{id}")];
            (id, p.full_name.clone(), texts)
        })
        .await
    };
    let shared = &state.shared_answers;
    shared.get(Area::Directory, "patients", read).await
}

/// A doctor as the Admin's lists show them, with their visits counted.
#[derive(Debug, Serialize)]
pub struct AdminDoctor {
    id: DoctorProfileId,
    user_id: UserId,
    full_name: String,
    license_number: String,
    license_authority: String,
    license_country: String,
    primary_specialty: String,
    experience_years: i16,
    current_hospital: String,
    residential_address: String,
    verified_phone: String,
    qualifications: Vec<String>,
    is_on_duty: bool,
    is_verified: bool,
    professional_verification_status: ProfessionalVerificationStatus,
    consultations_count: i64,
    video_count: i64,
    chat_count: i64,
}

/// The Admin's doctors by name, found by name, registration number, specialty
/// and hospital.
pub async fn doctors(state: &AppState, ctx: &AuthContext) -> Everybody<AdminDoctor> {
    let (db, ctx) = (state.clone(), ctx.clone());
    let read = move || async move {
        let mut tx = db.begin_authed(&ctx).await?;
        let doctors = doctor_repo::list(&mut *tx).await?;
        let ids: Vec<DoctorProfileId> = doctors.iter().map(|d| d.id).collect();
        let visits = doctor_repo::count_appointments_by_doctor(&mut *tx, &ids).await?;
        tx.commit().await?;
        let row = |d: DoctorProfile| {
            let counts = visits.get(&d.id).copied().unwrap_or_default();
            AdminDoctor {
                is_verified: d.is_professionally_verified(),
                id: d.id,
                user_id: d.user_id,
                full_name: d.full_name,
                license_number: d.license_number,
                license_authority: d.license_authority,
                license_country: d.license_country,
                primary_specialty: d.primary_specialty,
                experience_years: d.experience_years,
                current_hospital: d.current_hospital,
                residential_address: d.residential_address,
                verified_phone: d.verified_phone,
                qualifications: d.qualifications,
                is_on_duty: d.is_on_duty,
                professional_verification_status: d.professional_verification_status,
                consultations_count: counts.0,
                video_count: counts.1,
                chat_count: counts.2,
            }
        };
        let rows = doctors.into_iter().map(row).collect();
        People::prepared(rows, |d: &AdminDoctor| {
            let texts = vec![
                d.full_name.clone(),
                d.license_number.clone(),
                d.primary_specialty.clone(),
                d.current_hospital.clone(),
            ];
            (d.id.into_inner(), d.full_name.clone(), texts)
        })
        .await
    };
    let shared = &state.shared_answers;
    shared.get(Area::Directory, "doctors", read).await
}

/// The Admin's Peer Navigators with what they did, the newest session first.
/// A Kenyan number is also found as it is dialled in Kenya (0712 ...).
pub async fn peers(state: &AppState, ctx: &AuthContext) -> Everybody<PeerDirectoryRow> {
    let (db, ctx) = (state.clone(), ctx.clone());
    let read = move || async move {
        let mut tx = db.begin_authed(&ctx).await?;
        let rows = peer_repo::admin_directory(&mut *tx).await?;
        tx.commit().await?;
        People::prepared(rows, |row: &PeerDirectoryRow| {
            let p = &row.peer;
            let dialled = p.phone_number.strip_prefix("+254");
            let texts = vec![
                p.full_name.clone(),
                p.county.clone(),
                p.organization.clone().unwrap_or_default(),
                p.email.clone().unwrap_or_default(),
                p.phone_number.clone(),
                dialled.map(|rest| format!("0{rest}")).unwrap_or_default(),
            ];
            (p.id, p.full_name.clone(), texts)
        })
        .await
    };
    let shared = &state.shared_answers;
    shared.get(Area::Directory, "peers", read).await
}

/// The approved Peer Navigators a patient can choose from, who is free first.
/// `review`: the app store's reviewers and everybody else never see each
/// other (`services::play_review`), so each group has its own list.
pub async fn peers_to_choose(
    state: &AppState,
    ctx: &AuthContext,
    review: bool,
) -> Everybody<PeerDirectoryEntry> {
    let (db, ctx) = (state.clone(), ctx.clone());
    let read = move || async move {
        let mut tx = db.begin_authed(&ctx).await?;
        let rows = peer_repo::directory(&mut *tx, review).await?;
        tx.commit().await?;
        People::prepared(rows, |p: &PeerDirectoryEntry| {
            (p.id, p.full_name.clone(), vec![p.full_name.clone()])
        })
        .await
    };
    let question = format!("peers, review {review}");
    let shared = &state.shared_answers;
    shared.get(Area::AppList, question, read).await
}

/// A doctor a Peer Navigator can refer a patient to. Public details only.
#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct ReferralDoctor {
    id: Uuid,
    pub full_name: String,
    pub primary_specialty: String,
    current_hospital: String,
    profile_picture_updated_at: Option<DateTime<Utc>>,
    /// Earliest open slot from now, if any.
    next_available: Option<DateTime<Utc>>,
}

/// The verified, active doctors for a referral, who is free first. `review`
/// as in [`peers_to_choose`].
pub async fn doctors_to_refer_to(
    state: &AppState,
    ctx: &AuthContext,
    review: bool,
) -> Everybody<ReferralDoctor> {
    let (db, ctx) = (state.clone(), ctx.clone());
    let read = move || async move {
        let mut tx = db.begin_authed(&ctx).await?;
        let rows: Vec<ReferralDoctor> = sqlx::query_as(
            "SELECT d.id, d.full_name, d.primary_specialty, d.current_hospital, \
                    d.profile_picture_updated_at, \
                    (SELECT min(s.start_time) FROM doctor_schedule_slots s \
                      WHERE s.doctor_id = d.id AND s.status = 'AVAILABLE' \
                        AND s.start_time > now()) AS next_available \
               FROM doctor_public_directory d \
              WHERE d.professional_verification_status = 'VERIFIED' AND d.account_active \
                AND d.review_account = $1 \
              ORDER BY next_available NULLS LAST, d.full_name, d.id",
        )
        .bind(review)
        .fetch_all(&mut *tx)
        .await?;
        tx.commit().await?;
        People::prepared(rows, |d: &ReferralDoctor| {
            let texts = vec![d.full_name.clone(), d.primary_specialty.clone()];
            (d.id, d.full_name.clone(), texts)
        })
        .await
    };
    let question = format!("doctors, review {review}");
    let shared = &state.shared_answers;
    shared.get(Area::AppList, question, read).await
}

/// The verified doctors a patient can choose from, by name. `review` as in
/// [`peers_to_choose`]. Booking reads the doctor and the time itself.
pub async fn doctors_to_book(
    state: &AppState,
    review: bool,
) -> Result<Arc<Answer<Vec<PublicDoctorProfile>>>, AppError> {
    let db = state.db.clone();
    let read = move || async move {
        let rows = sqlx::query_as::<_, PublicDoctorProfile>(
            "SELECT * FROM doctor_public_directory \
              WHERE professional_verification_status = 'VERIFIED' AND review_account = $1 \
              ORDER BY full_name",
        );
        Ok::<_, AppError>(rows.bind(review).fetch_all(&db).await?)
    };
    let question = format!("doctors to book, review {review}");
    let shared = &state.shared_answers;
    shared.get(Area::AppList, question, read).await
}
