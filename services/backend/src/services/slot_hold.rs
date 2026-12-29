// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Keeps a doctor's time for the patient who tapped it while they confirm
//! (product owner, 2026-12-28): two minutes, then it is open to everyone
//! again by itself.
//!
//! A hold is a courtesy, not the booking guarantee: only the row lock and the
//! constraints in PostgreSQL decide who gets a time. It lives in Redis with
//! an expiry, so nothing can stay held after a crash. After a restart of
//! Redis nothing is held, and while Redis is away nobody can hold a time:
//! booking goes on, and the first to confirm gets it.
//!
//! A patient holds one time at most. Tapping the held time again does not
//! make the two minutes longer.

use crate::domain::ids::UserId;
use crate::error::AppError;
use deadpool_redis::redis::cmd;
use deadpool_redis::Pool;
use std::collections::HashSet;
use std::future::Future;
use std::time::Duration;
use uuid::Uuid;

pub const HOLD_SECONDS: i64 = 120;

const SLOT_PREFIX: &str = "slothold:slot:";

fn slot_key(slot: Uuid) -> String {
    format!("{SLOT_PREFIX}{slot}")
}

/// Which time this patient is holding.
fn holder_key(user: UserId) -> String {
    format!("slothold:user:{user}")
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Hold {
    /// Kept for the caller for this many seconds more.
    Yours(i64),
    /// Another patient is confirming it; open again within these seconds.
    Theirs(i64),
}

/// Lets go of another time this patient held before, then takes this one if
/// nobody else holds it. One script, so two patients can never both hold it.
const TAKE: &str = "\
local before = redis.call('GET', KEYS[2]) \
if before and before ~= ARGV[2] then \
  if redis.call('GET', ARGV[4] .. before) == ARGV[1] then redis.call('DEL', ARGV[4] .. before) end \
  redis.call('DEL', KEYS[2]) \
end \
local owner = redis.call('GET', KEYS[1]) \
if owner and owner ~= ARGV[1] then return {0, math.max(redis.call('TTL', KEYS[1]), 1)} end \
if not owner then redis.call('SET', KEYS[1], ARGV[1], 'EX', ARGV[3]) end \
local left = math.max(redis.call('TTL', KEYS[1]), 1) \
redis.call('SET', KEYS[2], ARGV[2], 'EX', left) \
return {1, left}";

const RELEASE: &str = "\
if redis.call('GET', KEYS[1]) == ARGV[1] then redis.call('DEL', KEYS[1]) end \
if redis.call('GET', KEYS[2]) == ARGV[2] then redis.call('DEL', KEYS[2]) end \
return 1";

/// A slow Redis must not slow down booking.
async fn quickly<T>(work: impl Future<Output = Result<T, String>>) -> Result<T, String> {
    tokio::time::timeout(Duration::from_millis(250), work)
        .await
        .unwrap_or_else(|_| Err("deadline exceeded".into()))
}

/// The caller has checked that the time is open and may be booked by them.
pub async fn take(pool: &Pool, user: UserId, slot: Uuid) -> Result<Hold, AppError> {
    let taken = quickly(async {
        let mut conn = pool.get().await.map_err(|e| e.to_string())?;
        let answer: (i64, i64) = cmd("EVAL")
            .arg(TAKE)
            .arg(2)
            .arg(slot_key(slot))
            .arg(holder_key(user))
            .arg(user.to_string())
            .arg(slot.to_string())
            .arg(HOLD_SECONDS)
            .arg(SLOT_PREFIX)
            .query_async(&mut conn)
            .await
            .map_err(|e| e.to_string())?;
        Ok(answer)
    })
    .await;
    match taken {
        Ok((1, left)) => Ok(Hold::Yours(left)),
        Ok((_, left)) => Ok(Hold::Theirs(left)),
        Err(error) => Err(AppError::rate_limit_service_unavailable(format!(
            "Slot hold unavailable: {error}"
        ))),
    }
}

/// Opens the time to everyone again, if this patient holds it. A failure
/// only means that it opens when the two minutes are over.
pub async fn release(pool: &Pool, user: UserId, slot: Uuid) {
    let released = quickly(async {
        let mut conn = pool.get().await.map_err(|e| e.to_string())?;
        let _: i64 = cmd("EVAL")
            .arg(RELEASE)
            .arg(2)
            .arg(slot_key(slot))
            .arg(holder_key(user))
            .arg(user.to_string())
            .arg(slot.to_string())
            .query_async(&mut conn)
            .await
            .map_err(|e| e.to_string())?;
        Ok(())
    })
    .await;
    if let Err(error) = released {
        tracing::warn!(%error, "slot hold not released; it expires by itself");
    }
}

/// Those of `slots` that another patient is confirming right now. Empty when
/// Redis cannot say: better to show a time than to hide a free one.
pub async fn held_by_others(pool: &Pool, user: UserId, slots: &[Uuid]) -> HashSet<Uuid> {
    if slots.is_empty() {
        return HashSet::new();
    }
    let owners = quickly(async {
        let mut conn = pool.get().await.map_err(|e| e.to_string())?;
        let keys: Vec<String> = slots.iter().map(|slot| slot_key(*slot)).collect();
        let owners: Vec<Option<String>> = cmd("MGET")
            .arg(keys)
            .query_async(&mut conn)
            .await
            .map_err(|e| e.to_string())?;
        Ok(owners)
    })
    .await;
    let own = user.to_string();
    match owners {
        Ok(owners) => slots
            .iter()
            .zip(owners)
            .filter(|(_, owner)| owner.as_ref().is_some_and(|owner| *owner != own))
            .map(|(slot, _)| *slot)
            .collect(),
        Err(error) => {
            tracing::warn!(%error, "slot holds unavailable; showing every open time");
            HashSet::new()
        }
    }
}
