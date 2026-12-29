// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! HelloDoctor path-bound proof of possession (DPoP-inspired, not RFC 9449).
//! P-256 private keys stay in Android Keystore. No positive auth cache is added.
use crate::{error::AppError, repository::AppState};
use axum::http::{HeaderMap, Method, Uri};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use jsonwebtoken::{decode, decode_header, Algorithm, DecodingKey, Validation};
use parking_lot::Mutex;
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::collections::HashSet;
use uuid::Uuid;

#[derive(Deserialize)]
struct PublicKey {
    kty: String,
    crv: String,
    x: String,
    y: String,
}
#[derive(Deserialize)]
struct Proof {
    htm: String,
    htu: String,
    iat: i64,
    jti: String,
    binding: String,
}

/// Longer than any proof can still be accepted: 65 s of validity and the
/// 75 s an upload may take to arrive.
const REPLAY_KEPT_SECS: i64 = 180;

/// How far a phone may sign ahead of the server's clock.
const CLOCK_AHEAD_SECS: i64 = 5;

/// Proofs kept in one of the two sets of [`UsedProofs`]: far more than one
/// server answers in three minutes, in about 10 MB for both.
const USED_PROOFS: usize = 100_000;

/// The proofs used in the last minutes, also kept in this process: with them
/// a signed-in phone goes on while Redis does not answer, and a copied proof
/// still opens nothing. Written all the time, so that a proof used just
/// before an outage is known during it. One backend process serves everyone;
/// with more of them each would know only its own.
pub struct UsedProofs(Mutex<Kept>);

struct Kept {
    /// Every proof signed after this moment is here once it was used.
    complete_since: i64,
    /// When `newer` was begun. After `REPLAY_KEPT_SECS` it becomes `older`.
    turned_at: i64,
    newer: HashSet<[u8; 32]>,
    older: HashSet<[u8; 32]>,
}

#[derive(Debug, PartialEq, Eq)]
enum Use {
    First,
    Again,
    /// Signed before this process began to remember, or no room for it.
    CannotTell,
}

impl UsedProofs {
    /// Remembers from `started` (Unix seconds) on.
    pub fn since(started: i64) -> Self {
        Self(Mutex::new(Kept {
            complete_since: started,
            turned_at: started,
            newer: HashSet::new(),
            older: HashSet::new(),
        }))
    }

    fn take(&self, thumbprint: &str, proof: &Proof, now: i64) -> Use {
        let id: [u8; 32] = Sha256::digest(format!("{thumbprint}:{}", proof.jti)).into();
        let mut kept = self.0.lock();
        if now - kept.turned_at >= REPLAY_KEPT_SECS {
            kept.older = std::mem::take(&mut kept.newer);
            kept.turned_at = now;
        }
        if kept.newer.contains(&id) || kept.older.contains(&id) {
            return Use::Again;
        }
        if kept.newer.len() >= USED_PROOFS {
            kept.complete_since = now;
            return Use::CannotTell;
        }
        kept.newer.insert(id);
        if proof.iat <= kept.complete_since + CLOCK_AHEAD_SECS {
            return Use::CannotTell;
        }
        Use::First
    }
}

/// The apps recognise this wording: they correct their time from the `Date`
/// of this answer, sign again and send the request once more.
fn denied() -> AppError {
    metrics::counter!("device_proof_denied_total").increment(1);
    AppError::Unauthorized("Session proof is invalid. Please sign in again.".into())
}

pub fn token_binding(token: &str) -> String {
    URL_SAFE_NO_PAD.encode(Sha256::digest(token.as_bytes()))
}

fn replayed() -> AppError {
    tracing::warn!(
        incident = crate::system_error::log_class::SECURITY,
        event = "DEVICE_PROOF_REPLAY",
        "Session proof denied"
    );
    denied()
}

/// The proof of a phone that is signed in, for its access token or, to renew
/// that, its refresh token. As [`verify`], but a request that goes on without
/// Redis (`admission::WithoutRedis`) does so here too, with the proofs this
/// process remembers.
pub async fn verify_signed_in(
    state: &AppState,
    headers: &HeaderMap,
    method: &Method,
    uri: &Uri,
    token: &str,
    expected_thumbprint: &str,
) -> Result<(), AppError> {
    let (thumbprint, proof) = validate(
        headers,
        method,
        uri,
        token,
        Some(expected_thumbprint),
        crate::admission::head_arrived(),
    )?;
    // A proof counts for one method and path only, so the proofs of all other
    // requests need no place here.
    let goes_on = crate::admission::WithoutRedis::signed_in(method, uri.path()).goes_on();
    let here = if goes_on {
        let now = chrono::Utc::now().timestamp();
        state.used_proofs.take(&thumbprint, &proof, now)
    } else {
        Use::CannotTell
    };
    if here == Use::Again {
        return Err(replayed());
    }
    if here != Use::First || !state.admission.redis_rests() {
        match first_use_in_redis(state, &thumbprint, &proof.jti).await {
            Ok(true) => return Ok(()),
            Ok(false) => return Err(replayed()),
            Err(error) if here != Use::First => return Err(error),
            Err(_) => state.admission.redis_failed(),
        }
    }
    metrics::counter!("device_proofs_checked_without_redis_total").increment(1);
    Ok(())
}

/// Verify all cryptographic/request claims before reserving a bounded replay key.
/// `binding` is SHA-256 of access token, refresh token or OTP challenge, encoded
/// base64url. The JWK thumbprint uses RFC 7638 canonical member ordering.
/// A proof is as old as it was when the request reached the server: the phone
/// signs before it sends, and a photo may take longer than the proof is valid.
pub async fn verify(
    state: &AppState,
    headers: &HeaderMap,
    method: &Method,
    uri: &Uri,
    binding: &str,
    expected_thumbprint: Option<&str>,
) -> Result<String, AppError> {
    let (thumbprint, proof) = validate(
        headers,
        method,
        uri,
        binding,
        expected_thumbprint,
        crate::admission::head_arrived(),
    )?;
    if !first_use_in_redis(state, &thumbprint, &proof.jti).await? {
        return Err(replayed());
    }
    Ok(thumbprint)
}

async fn first_use_in_redis(
    state: &AppState,
    thumbprint: &str,
    jti: &str,
) -> Result<bool, AppError> {
    let replay_claim = async {
        let mut conn = state.redis.get().await.map_err(|_| {
            AppError::service_unavailable("Session proof store unavailable.".into())
        })?;
        let accepted: Option<String> = deadpool_redis::redis::cmd("SET")
            .arg(format!("device-proof:{thumbprint}:{jti}"))
            .arg("1")
            .arg("NX")
            .arg("EX")
            .arg(REPLAY_KEPT_SECS)
            .query_async(&mut conn)
            .await
            .map_err(|_| {
                AppError::service_unavailable("Session proof store unavailable.".into())
            })?;
        Ok::<_, AppError>(accepted)
    };
    let accepted = tokio::time::timeout(std::time::Duration::from_millis(250), replay_claim)
        .await
        .map_err(|_| AppError::service_unavailable("Session proof store unavailable.".into()))??;
    Ok(accepted.is_some())
}

fn validate(
    headers: &HeaderMap,
    method: &Method,
    uri: &Uri,
    binding: &str,
    expected_thumbprint: Option<&str>,
    now: i64,
) -> Result<(String, Proof), AppError> {
    let raw = headers
        .get("x-device-proof")
        .and_then(|v| v.to_str().ok())
        .ok_or_else(denied)?;
    if raw.len() > 4096 {
        return Err(denied());
    }
    let header = decode_header(raw).map_err(|_| denied())?;
    if header.alg != Algorithm::ES256 || header.typ.as_deref() != Some("hd-device+jwt") {
        return Err(denied());
    }
    let jwk = header.jwk.ok_or_else(denied)?;
    let key: PublicKey = serde_json::from_value(serde_json::to_value(jwk).map_err(|_| denied())?)
        .map_err(|_| denied())?;
    if key.kty != "EC" || key.crv != "P-256" || key.x.len() != 43 || key.y.len() != 43 {
        return Err(denied());
    }
    let canonical = format!(
        "{{\"crv\":\"P-256\",\"kty\":\"EC\",\"x\":\"{}\",\"y\":\"{}\"}}",
        key.x, key.y
    );
    let thumbprint = token_binding(&canonical);
    if expected_thumbprint.is_some_and(|expected| expected != thumbprint) {
        return Err(denied());
    }
    let decoding_key = DecodingKey::from_ec_components(&key.x, &key.y).map_err(|_| denied())?;
    let mut validation = Validation::new(Algorithm::ES256);
    validation.required_spec_claims.clear();
    validation.validate_exp = false;
    validation.validate_aud = false;
    let proof = decode::<Proof>(raw, &decoding_key, &validation)
        .map_err(|_| denied())?
        .claims;
    if proof.htm != method.as_str()
        || proof.htu != uri.path()
        || proof.iat < now - 60
        || proof.iat > now + CLOCK_AHEAD_SECS
        || proof.binding != token_binding(binding)
        || Uuid::parse_str(&proof.jti).is_err()
    {
        return Err(denied());
    }
    Ok((thumbprint, proof))
}

pub async fn family_thumbprint(state: &AppState, family: Uuid) -> Result<Option<String>, AppError> {
    Ok(sqlx::query_scalar(
        "SELECT key_thumbprint FROM auth_session_device_keys WHERE token_family_id=$1",
    )
    .bind(family)
    .fetch_optional(&state.auth_db)
    .await?)
}

pub async fn establishment_proof(
    state: &AppState,
    headers: &HeaderMap,
    method: &Method,
    uri: &Uri,
    challenge: &str,
) -> Result<Option<String>, AppError> {
    if headers.contains_key("x-device-proof") {
        Ok(Some(
            verify(state, headers, method, uri, challenge, None).await?,
        ))
    } else if headers
        .get("x-device-proof-required")
        .and_then(|v| v.to_str().ok())
        == Some("1")
    {
        Err(denied())
    } else {
        Ok(None)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use jsonwebtoken::{encode, EncodingKey, Header};

    // Public synthetic fixture from jsonwebtoken 9.3.1's ECDSA tests. This is
    // deliberately not a device or production private key.
    const TEST_KEY: &str = "-----BEGIN PRIVATE KEY-----\nMIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgWTFfCGljY6aw3Hrt\nkHmPRiazukxPLb6ilpRAewjW8nihRANCAATDskChT+Altkm9X7MI69T3IUmrQU0L\n950IxEzvw/x5BMEINRMrXLBJhqzO9Bm+d6JbqA21YQmd1Kt4RzLJR1W+\n-----END PRIVATE KEY-----";

    fn signed(now: i64) -> HeaderMap {
        let mut header = Header::new(Algorithm::ES256);
        header.typ = Some("hd-device+jwt".into());
        header.jwk = Some(
            serde_json::from_value(serde_json::json!({
                "kty":"EC", "crv":"P-256",
                "x":"w7JAoU_gJbZJvV-zCOvU9yFJq0FNC_edCMRM78P8eQQ",
                "y":"wQg1EytcsEmGrM70Gb53oluoDbVhCZ3Uq3hHMslHVb4"
            }))
            .unwrap(),
        );
        let proof = serde_json::json!({"htm":"GET", "htu":"/api/v1/patient/me",
            "iat":now, "jti":Uuid::new_v4().to_string(), "binding":token_binding("synthetic-access")});
        let token = encode(
            &header,
            &proof,
            &EncodingKey::from_ec_pem(TEST_KEY.as_bytes()).unwrap(),
        )
        .unwrap();
        let mut headers = HeaderMap::new();
        headers.insert("x-device-proof", token.parse().unwrap());
        headers
    }

    fn used(iat: i64, jti: impl ToString) -> Proof {
        Proof {
            htm: "GET".into(),
            htu: "/api/v1/patient/me".into(),
            iat,
            jti: jti.to_string(),
            binding: String::new(),
        }
    }

    #[test]
    fn a_used_proof_is_known_here_for_as_long_as_it_could_be_accepted() {
        let start = 1_800_000_000;
        let proofs = UsedProofs::since(start - 60);
        let take = |phone, after| proofs.take(phone, &used(start, "one"), start + after);
        assert_eq!(take("phone", 0), Use::First);
        assert_eq!(take("another phone", 0), Use::First);
        for after in [0, 1, 60, 140, REPLAY_KEPT_SECS] {
            assert_eq!(take("phone", after), Use::Again, "after {after} s");
        }
        // Forgotten once nobody could use it any more.
        let end = start + 2 * REPLAY_KEPT_SECS;
        proofs.take("phone", &used(end, "two"), end);
        let kept = proofs.0.lock();
        assert_eq!((kept.newer.len(), kept.older.len()), (1, 0));
    }

    #[test]
    fn a_restarted_server_does_not_vouch_for_what_was_signed_before() {
        let start = 1_800_000_000;
        let proofs = UsedProofs::since(start);
        for signed in [start - 30, start, start + CLOCK_AHEAD_SECS] {
            let proof = used(signed, signed);
            assert_eq!(proofs.take("phone", &proof, start), Use::CannotTell);
            assert_eq!(proofs.take("phone", &proof, start), Use::Again);
        }
        let later = used(start + 6, "later");
        assert_eq!(proofs.take("phone", &later, start + 6), Use::First);
    }

    #[test]
    fn remembering_proofs_needs_a_fixed_amount_of_memory() {
        let start = 1_800_000_000;
        let proofs = UsedProofs::since(start - 60);
        for n in 0..USED_PROOFS {
            assert_eq!(proofs.take("phone", &used(start, n), start), Use::First);
        }
        let lost = used(start, "no room");
        assert_eq!(proofs.take("phone", &lost, start), Use::CannotTell);
        assert_eq!(proofs.0.lock().newer.len(), USED_PROOFS);
        // There is room again, but this one may have been used meanwhile.
        let later = start + REPLAY_KEPT_SECS;
        assert_eq!(proofs.take("phone", &lost, later), Use::CannotTell);
        let new = used(later, "new");
        assert_eq!(proofs.take("phone", &new, later), Use::First);
    }

    #[test]
    fn the_apps_recognise_a_refused_signature() {
        let AppError::Unauthorized(message) = denied() else {
            panic!("a refused signature is a 401");
        };
        assert!(message.starts_with("Session proof is invalid"));
    }

    #[test]
    fn stolen_token_needs_signature_key_request_and_freshness() {
        let now = 1_800_000_000;
        let uri: Uri = "/api/v1/patient/me".parse().unwrap();
        let headers = signed(now);
        let (key, _) =
            validate(&headers, &Method::GET, &uri, "synthetic-access", None, now).unwrap();
        assert!(validate(
            &headers,
            &Method::GET,
            &uri,
            "synthetic-access",
            Some(&key),
            now
        )
        .is_ok());
        assert!(validate(
            &HeaderMap::new(),
            &Method::GET,
            &uri,
            "synthetic-access",
            Some(&key),
            now
        )
        .is_err());
        assert!(validate(
            &headers,
            &Method::GET,
            &uri,
            "synthetic-access",
            Some("different-key"),
            now
        )
        .is_err());
        assert!(validate(
            &headers,
            &Method::POST,
            &uri,
            "synthetic-access",
            Some(&key),
            now
        )
        .is_err());
        assert!(validate(
            &headers,
            &Method::GET,
            &"/api/v1/admin/users".parse().unwrap(),
            "synthetic-access",
            Some(&key),
            now
        )
        .is_err());
        assert!(validate(&headers, &Method::GET, &uri, "other-token", Some(&key), now).is_err());
        assert!(validate(
            &headers,
            &Method::GET,
            &uri,
            "synthetic-access",
            Some(&key),
            now + 61
        )
        .is_err());
        assert!(validate(
            &headers,
            &Method::GET,
            &uri,
            "synthetic-access",
            Some(&key),
            now - 6
        )
        .is_err());
        let original = headers.get("x-device-proof").unwrap().to_str().unwrap();
        let pieces: Vec<_> = original.split('.').collect();
        let mut claims: serde_json::Value =
            serde_json::from_slice(&URL_SAFE_NO_PAD.decode(pieces[1]).unwrap()).unwrap();
        claims["iat"] = serde_json::json!(now + 1);
        let forged = format!(
            "{}.{}.{}",
            pieces[0],
            URL_SAFE_NO_PAD.encode(serde_json::to_vec(&claims).unwrap()),
            pieces[2]
        );
        let mut tampered = HeaderMap::new();
        tampered.insert("x-device-proof", forged.parse().unwrap());
        assert!(validate(
            &tampered,
            &Method::GET,
            &uri,
            "synthetic-access",
            Some(&key),
            now
        )
        .is_err());
    }
}
