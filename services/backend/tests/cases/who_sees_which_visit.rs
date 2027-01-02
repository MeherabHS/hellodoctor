//! The access rules of visits, chats, messages and call sessions ask once per
//! statement who the caller is, instead of once per row (migration
//! `20270102000004`, 2027-01-02). Who sees what has to be the same as before.
use super::*;

/// The rules as they were before, asked row by row for a given person.
const BEFORE: &str = "SELECT a.id AS visit, c.id AS chat, m.id AS message, s.id AS session, \
        $1 = 'ADMIN' \
        OR fn_patient_profile_owned_by_caller(a.patient_id, NULLIF($2, '')::uuid) \
        OR EXISTS (SELECT 1 FROM doctor_profiles d \
                    WHERE d.id = a.doctor_id AND d.user_id = NULLIF($2, '')::uuid) AS seen \
   FROM appointments a \
   JOIN chat_conversations c ON c.appointment_id = a.id \
   JOIN chat_messages m ON m.conversation_id = c.id \
   JOIN consultation_sessions s ON s.appointment_id = a.id";

/// Everything of the four tables that the person is given by the database.
async fn seen_by(pool: &PgPool, role: &str, user: &str) -> Vec<Vec<Uuid>> {
    let mut tx = pool.begin().await.unwrap();
    sqlx::query("SET LOCAL ROLE hellodoctor_api")
        .execute(&mut *tx)
        .await
        .unwrap();
    sqlx::query(
        "SELECT set_config('app.current_role', $1, true), \
                set_config('app.current_user_id', $2, true)",
    )
    .bind(role)
    .bind(user)
    .execute(&mut *tx)
    .await
    .unwrap();
    let mut seen = Vec::new();
    for table in [
        "appointments",
        "chat_conversations",
        "chat_messages",
        "consultation_sessions",
    ] {
        let ids = format!("SELECT id FROM {table} ORDER BY id");
        seen.push(sqlx::query_scalar(&ids).fetch_all(&mut *tx).await.unwrap());
    }
    tx.rollback().await.unwrap();
    seen
}

#[sqlx::test(migrations = "./migrations")]
async fn who_sees_which_visit_has_not_changed(pool: PgPool) {
    let (_app, pool) = test_app(pool).await;
    let owner = uid(PATIENT_PROFILE_ID);
    let stranger = fresh_patient_profile_id(&pool).await;
    let stranger_user: Uuid =
        sqlx::query_scalar("SELECT user_id FROM patient_profiles WHERE id=$1")
            .bind(stranger)
            .fetch_one(&pool)
            .await
            .unwrap();
    // A family member of each of the two.
    let mut people = vec![owner, stranger];
    for guardian in [owner, stranger] {
        let member = Uuid::new_v4();
        sqlx::query(
            "INSERT INTO patient_profiles \
                 (id, user_id, guardian_patient_id, full_name, date_of_birth, gender) \
             VALUES ($1, NULL, $2, 'Family Member', '2015-01-01', 'OTHER')",
        )
        .bind(member)
        .bind(guardian)
        .execute(&pool)
        .await
        .unwrap();
        people.push(member);
    }
    // Everybody has a visit with both doctors, with a chat and a call.
    let start = Utc::now() + chrono::Duration::days(3);
    for (i, patient) in people.iter().enumerate() {
        for (j, doctor) in [DOCTOR1_PROFILE_ID, DOCTOR2_PROFILE_ID].iter().enumerate() {
            let at = start + chrono::Duration::hours((i * 2 + j) as i64);
            let (_, visit) =
                insert_confirmed_appointment_for(&pool, uid(doctor), *patient, at).await;
            for made in [
                "INSERT INTO chat_conversations (appointment_id, patient_id, doctor_id, expires_at) \
                 SELECT id, patient_id, doctor_id, now() + interval '9 days' FROM appointments \
                  WHERE id = $1 ON CONFLICT (appointment_id) DO NOTHING",
                "INSERT INTO consultation_sessions (appointment_id, agora_channel_name) \
                 VALUES ($1, $1::text) ON CONFLICT (appointment_id) DO NOTHING",
                "INSERT INTO chat_messages (conversation_id, sender_id, content) \
                 SELECT c.id, d.user_id, 'Hello' FROM chat_conversations c \
                   JOIN doctor_profiles d ON d.id = c.doctor_id WHERE c.appointment_id = $1",
            ] {
                sqlx::query(made).bind(visit).execute(&pool).await.unwrap();
            }
        }
    }

    let (first, second) = (uid(DOCTOR1_USER_ID), uid(DOCTOR2_USER_ID));
    let (patient, other) = (uid(PATIENT_USER_ID), stranger_user);
    for (role, user, visits) in [
        ("PATIENT", patient.to_string(), 4),
        ("PATIENT", other.to_string(), 4),
        ("DOCTOR", first.to_string(), 4),
        ("DOCTOR", second.to_string(), 4),
        ("ADMIN", uid(ADMIN_USER_ID).to_string(), 8),
        ("PATIENT", Uuid::new_v4().to_string(), 0),
        ("PEER", String::new(), 0),
        ("", String::new(), 0),
    ] {
        let rows: Vec<(Uuid, Uuid, Uuid, Uuid, Option<bool>)> = sqlx::query_as(BEFORE)
            .bind(role)
            .bind(&user)
            .fetch_all(&pool)
            .await
            .unwrap();
        assert_eq!(rows.len(), 8);
        let mut expected = vec![Vec::new(); 4];
        for (visit, chat, message, session, seen) in rows {
            if seen == Some(true) {
                for (ids, id) in expected.iter_mut().zip([visit, chat, message, session]) {
                    ids.push(id);
                }
            }
        }
        expected.iter_mut().for_each(|ids| ids.sort());
        assert_eq!(expected[0].len(), visits, "{role} {user}");
        assert_eq!(seen_by(&pool, role, &user).await, expected, "{role} {user}");
    }
}
