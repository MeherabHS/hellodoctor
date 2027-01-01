// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! What the server remembers for minutes: how often something was tried, who
//! is locked out, which one-time tickets are open. Redis keeps it, and this
//! process keeps the same all the time. When Redis does not answer, the
//! server goes on, and no limit starts again from zero.
//!
//! While Redis answers, it decides: it also knows what happened before this
//! process started. Once it has failed, some things are known only here, so
//! from then on the stricter of the two answers counts.
//!
//! One backend process serves everyone, so it sees all that Redis sees. With
//! more of them each would know only its own part.

use crate::error::AppError;
use deadpool_redis::redis::{cmd, Cmd, FromRedisValue};
use deadpool_redis::Pool;
use parking_lot::Mutex;
use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use std::time::{Duration, Instant};

/// Sign-ins are judged by the last half hour, the longest that an address
/// stays slowed (`ip_jail`). A process that has not run that long may have
/// missed something: until then it lets nobody sign in without Redis.
pub const SIGN_IN_MEMORY: Duration = Duration::from_secs(1800);

/// For limits that only stop one person from using too much. After a restart
/// without Redis they may start again from zero.
pub const ANY_MEMORY: Duration = Duration::ZERO;

/// How long Redis may take to answer.
const DEADLINE: Duration = Duration::from_millis(250);
/// After a failure nobody waits for Redis for this long.
const REST: Duration = Duration::from_secs(2);
/// One incident per outage and half minute, not one per request.
const REPORT_EVERY: Duration = Duration::from_secs(30);

/// Entries kept here at most, in about 30 MB.
const ROOM: usize = 100_000;
/// Ended entries are cleared out from this many on.
const SWEEP_FROM: usize = 1_000;

/// Counted and given its end in one step, so an interruption can never leave
/// a counter that lasts for ever.
const COUNT: &str = "\
local n = redis.call('INCR', KEYS[1]) \
if redis.call('TTL', KEYS[1]) < 0 then redis.call('EXPIRE', KEYS[1], ARGV[1]) end \
return n";

const COUNT_NAMES: &str = "\
redis.call('SADD', KEYS[1], ARGV[1]) \
if redis.call('TTL', KEYS[1]) < 0 then redis.call('EXPIRE', KEYS[1], ARGV[2]) end \
return redis.call('SCARD', KEYS[1])";

/// All budgets or none: a refused use spends nothing. Answers 0, or the
/// seconds until the last of the spent budgets ends.
const RESERVE: &str = "\
local n = #KEYS \
local wait = 0 \
for i = 1, n do \
  local count = tonumber(redis.call('GET', KEYS[i]) or '0') \
  if not count or count < 0 or count ~= math.floor(count) then \
    return redis.error_reply('Invalid budget counter') \
  end \
  if count >= tonumber(ARGV[i]) then \
    local left = redis.call('PTTL', KEYS[i]) \
    if left < 0 then left = tonumber(ARGV[n + i]) * 1000 end \
    wait = math.max(wait, math.ceil(left / 1000), 1) \
  end \
end \
if wait > 0 then return wait end \
for i = 1, n do \
  local count = redis.call('INCR', KEYS[i]) \
  if count == 1 then redis.call('EXPIRE', KEYS[i], tonumber(ARGV[n + i])) end \
end \
return 0";

/// Every begin moves the end, so the count outlives the longest single use.
const BEGIN: &str = "\
local n = redis.call('INCR', KEYS[1]) \
redis.call('EXPIRE', KEYS[1], ARGV[1]) \
return n";

/// Never below zero, and no new counter when the old one has ended.
const END: &str = "\
if tonumber(redis.call('GET', KEYS[1]) or '0') > 0 then return redis.call('DECR', KEYS[1]) end \
return 0";

/// A counter's name, its limit, and its window in seconds.
pub type Budget = (String, u32, u64);

#[derive(Clone)]
pub struct ShortMemory {
    pub pool: Pool,
    pub here: Arc<Here>,
}

impl From<Pool> for ShortMemory {
    fn from(pool: Pool) -> Self {
        Self {
            pool,
            here: Arc::new(Here::since(Instant::now())),
        }
    }
}

/// For the few that talk to Redis alone, because they can do without it.
impl std::ops::Deref for ShortMemory {
    type Target = Pool;

    fn deref(&self) -> &Pool {
        &self.pool
    }
}

/// The part in this process.
pub struct Here {
    kept: Mutex<Kept>,
    outage: Mutex<Outage>,
}

#[derive(Default)]
struct Outage {
    /// Set by the first failure and never cleared.
    rests_until: Option<Instant>,
    reported: Option<Instant>,
}

impl Here {
    /// Remembers everything from `started` on.
    pub fn since(started: Instant) -> Self {
        Self {
            kept: Mutex::new(Kept::since(started)),
            outage: Mutex::default(),
        }
    }
}

struct Kept {
    entries: HashMap<String, Entry>,
    /// Nothing that happened after this moment is missing.
    complete_since: Instant,
    sweep_at: usize,
    next_sweep: Instant,
}

struct Entry {
    ends: Instant,
    count: u32,
    names: HashSet<String>,
    /// What [`Kept::keep`] stored; `None` once it was taken.
    text: Option<String>,
}

impl Kept {
    fn since(started: Instant) -> Self {
        Self {
            entries: HashMap::new(),
            complete_since: started,
            sweep_at: SWEEP_FROM,
            next_sweep: started,
        }
    }

    fn complete_for(&self, now: Instant, needs: Duration) -> bool {
        now.saturating_duration_since(self.complete_since) >= needs
    }

    fn has_room(&mut self, now: Instant) -> bool {
        if self.entries.len() >= self.sweep_at && now >= self.next_sweep {
            self.entries.retain(|_, entry| entry.ends > now);
            self.sweep_at = (self.entries.len() * 2).clamp(SWEEP_FROM, ROOM);
            self.next_sweep = now + Duration::from_secs(1);
        }
        self.entries.len() < ROOM
    }

    /// The entry of `key`, a new one if there is none or it has ended. `None`
    /// without room for it: then something is missing from now on.
    fn entry(&mut self, now: Instant, key: &str, secs: u64) -> Option<&mut Entry> {
        if self.live(now, key).is_none() {
            self.entries.remove(key);
            if !self.has_room(now) {
                self.complete_since = now;
                return None;
            }
        }
        let fresh = || Entry {
            ends: now + Duration::from_secs(secs),
            count: 0,
            names: HashSet::new(),
            text: None,
        };
        Some(self.entries.entry(key.to_owned()).or_insert_with(fresh))
    }

    fn live(&self, now: Instant, key: &str) -> Option<&Entry> {
        self.entries.get(key).filter(|entry| entry.ends > now)
    }

    fn count(&mut self, now: Instant, key: &str, secs: u64) -> Option<u32> {
        let entry = self.entry(now, key, secs)?;
        entry.count = entry.count.saturating_add(1);
        Some(entry.count)
    }

    fn counted(&self, now: Instant, key: &str) -> u32 {
        self.live(now, key).map_or(0, |entry| entry.count)
    }

    fn count_names(&mut self, now: Instant, key: &str, name: &str, secs: u64) -> Option<u32> {
        let entry = self.entry(now, key, secs)?;
        entry.names.insert(name.to_owned());
        Some(entry.names.len() as u32)
    }

    /// Seconds until `key` ends, rounded up.
    fn left(&self, now: Instant, key: &str) -> u64 {
        self.live(now, key)
            .map_or(0, |entry| (entry.ends - now).as_secs_f64().ceil() as u64)
    }

    fn reserve(&mut self, now: Instant, budgets: &[Budget]) -> Option<u64> {
        let spent = budgets
            .iter()
            .filter(|(key, limit, _)| self.counted(now, key) >= *limit);
        if let Some(wait) = spent.map(|(key, _, _)| self.left(now, key)).max() {
            return Some(wait.max(1));
        }
        for (key, _, secs) in budgets {
            self.count(now, key, *secs)?;
        }
        Some(0)
    }

    fn begin(&mut self, now: Instant, key: &str, secs: u64) -> Option<u32> {
        let count = self.count(now, key, secs);
        if let Some(entry) = self.entries.get_mut(key) {
            entry.ends = now + Duration::from_secs(secs);
        }
        count
    }

    fn end(&mut self, key: &str) {
        if let Some(entry) = self.entries.get_mut(key) {
            entry.count = entry.count.saturating_sub(1);
        }
    }

    fn keep(&mut self, now: Instant, key: &str, text: &str, secs: u64) -> Option<()> {
        self.entries.remove(key);
        self.entry(now, key, secs)?.text = Some(text.to_owned());
        Some(())
    }

    fn has(&self, now: Instant, key: &str) -> bool {
        self.live(now, key)
            .is_some_and(|entry| entry.text.is_some())
    }

    fn first(&mut self, now: Instant, key: &str, secs: u64) -> Option<bool> {
        if self.has(now, key) {
            return Some(false);
        }
        self.keep(now, key, "", secs).map(|()| true)
    }

    /// What `key` holds. `Some(None)`: it was taken before.
    fn take(&mut self, now: Instant, key: &str) -> Option<Option<String>> {
        self.entries
            .get_mut(key)
            .filter(|entry| entry.ends > now)
            .map(|entry| entry.text.take())
    }
}

fn no_room() -> AppError {
    AppError::rate_limit_service_unavailable("Too much to remember without Redis.".into())
}

impl ShortMemory {
    /// Whether to spare a request the wait for Redis.
    pub fn redis_rests(&self) -> bool {
        let until = self.here.outage.lock().rests_until;
        until.is_some_and(|until| Instant::now() < until)
    }

    fn redis_failed_before(&self) -> bool {
        self.here.outage.lock().rests_until.is_some()
    }

    fn redis_failed(&self) {
        let now = Instant::now();
        let mut outage = self.here.outage.lock();
        outage.rests_until = Some(now + REST);
        if outage
            .reported
            .is_some_and(|last| now.saturating_duration_since(last) < REPORT_EVERY)
        {
            return;
        }
        outage.reported = Some(now);
        drop(outage);
        // ERROR: the server goes on, but after a restart nobody could sign in
        // for half an hour. That needs an operator.
        crate::system_error::report(crate::system_error::ErrorEvent::new(
            crate::domain::models::ErrorSeverity::Error,
            "REDIS",
            "Admission::RateLimitStore",
            "RATE_LIMIT_SERVICE_UNAVAILABLE",
            "The memory service (Redis) does not answer; the server counts its limits itself.",
            crate::api::middleware::request_context::request_id(),
        ));
    }

    /// Asks Redis alone.
    pub async fn ask<T: FromRedisValue>(&self, command: &Cmd) -> Result<T, AppError> {
        let asked = async {
            let mut conn = self.pool.get().await.map_err(|e| e.to_string())?;
            command
                .query_async::<T>(&mut conn)
                .await
                .map_err(|e| e.to_string())
        };
        let answer = tokio::time::timeout(DEADLINE, asked)
            .await
            .unwrap_or_else(|_| Err("deadline exceeded".into()));
        answer.map_err(|why| {
            self.redis_failed();
            AppError::rate_limit_service_unavailable(format!("Redis did not answer: {why}"))
        })
    }

    /// Redis's answer, or `None` when it gives none and this process has
    /// remembered for long enough to decide alone.
    async fn answer<T: FromRedisValue>(
        &self,
        command: &Cmd,
        needs: Duration,
    ) -> Result<Option<T>, AppError> {
        let enough = self.here.kept.lock().complete_for(Instant::now(), needs);
        if !(enough && self.redis_rests()) {
            match self.ask(command).await {
                Ok(answer) => return Ok(Some(answer)),
                Err(error) if !enough => return Err(error),
                Err(_) => {}
            }
        }
        metrics::counter!("questions_answered_without_redis_total").increment(1);
        Ok(None)
    }

    fn stricter(&self, there: Option<u32>, here: Option<u32>) -> Result<u32, AppError> {
        match there {
            Some(there) if self.redis_failed_before() => Ok(there.max(here.unwrap_or(0))),
            Some(there) => Ok(there),
            None => here.ok_or_else(no_room),
        }
    }

    /// Counts one use; the window starts with the first.
    pub async fn count(&self, key: &str, secs: u64, needs: Duration) -> Result<u32, AppError> {
        let here = self.here.kept.lock().count(Instant::now(), key, secs);
        let mut command = cmd("EVAL");
        command.arg(COUNT).arg(1).arg(key).arg(secs);
        self.stricter(self.answer(&command, needs).await?, here)
    }

    /// How often [`Self::count`] was called in the window.
    pub async fn counted(&self, key: &str, needs: Duration) -> Result<u32, AppError> {
        let here = self.here.kept.lock().counted(Instant::now(), key);
        let there: Option<Option<u32>> = self.answer(cmd("GET").arg(key), needs).await?;
        self.stricter(there.map(|count| count.unwrap_or(0)), Some(here))
    }

    /// Seconds until the window of `key` ends, at least one. Only to tell
    /// somebody who was refused already, so it never fails.
    pub async fn left(&self, key: &str) -> u64 {
        let here = self.here.kept.lock().left(Instant::now(), key);
        let there: Option<i64> = self
            .answer(cmd("PTTL").arg(key), ANY_MEMORY)
            .await
            .unwrap_or_default();
        let there = there.and_then(|ms| Some(u64::try_from(ms).ok()?.div_ceil(1000)));
        match there {
            Some(there) if !self.redis_failed_before() => there.max(1),
            there => there.unwrap_or(0).max(here).max(1),
        }
    }

    /// Adds a name and says how many different ones there are in the window.
    pub async fn count_names(
        &self,
        key: &str,
        name: &str,
        secs: u64,
        needs: Duration,
    ) -> Result<u32, AppError> {
        let now = Instant::now();
        let here = self.here.kept.lock().count_names(now, key, name, secs);
        let mut command = cmd("EVAL");
        command.arg(COUNT_NAMES).arg(1).arg(key).arg(name).arg(secs);
        self.stricter(self.answer(&command, needs).await?, here)
    }

    /// One use of every budget, or of none if one of them is spent: then it
    /// says for how many seconds, otherwise 0.
    pub async fn reserve(&self, budgets: &[Budget], needs: Duration) -> Result<u64, AppError> {
        let mut command = cmd("EVAL");
        command.arg(RESERVE).arg(budgets.len());
        for (key, _, _) in budgets {
            command.arg(key);
        }
        for (_, limit, _) in budgets {
            command.arg(*limit);
        }
        for (_, _, secs) in budgets {
            command.arg(*secs);
        }
        let there: Option<u64> = self.answer(&command, needs).await?;
        if let Some(wait @ 1..) = there {
            return Ok(wait);
        }
        let here = self.here.kept.lock().reserve(Instant::now(), budgets);
        match (there, here) {
            (Some(_), Some(wait)) if self.redis_failed_before() => Ok(wait),
            (Some(_), _) => Ok(0),
            (None, here) => here.ok_or_else(no_room),
        }
    }

    /// Counts what goes on under `key` at the same time, until the returned
    /// value is dropped. `secs` is longer than any single one takes.
    pub async fn begin(&self, key: String, secs: u64) -> Result<(u32, Underway), AppError> {
        let here = self.here.kept.lock().begin(Instant::now(), &key, secs);
        // Before Redis is asked: a request that ends early gives it back.
        let mut underway = Underway {
            memory: self.clone(),
            key,
            in_redis: false,
        };
        let mut command = cmd("EVAL");
        command.arg(BEGIN).arg(1).arg(&underway.key).arg(secs);
        let there: Option<u32> = self.answer(&command, ANY_MEMORY).await?;
        underway.in_redis = there.is_some();
        Ok((self.stricter(there, here)?, underway))
    }

    /// Keeps `text` until it ends or is taken.
    pub async fn keep(
        &self,
        key: &str,
        text: &str,
        secs: u64,
        needs: Duration,
    ) -> Result<(), AppError> {
        let here = self.here.kept.lock().keep(Instant::now(), key, text, secs);
        let mut command = cmd("SET");
        command.arg(key).arg(text).arg("EX").arg(secs);
        let there: Option<()> = self.answer(&command, needs).await?;
        there.or(here).ok_or_else(no_room)
    }

    /// Whether something is kept under `key`.
    pub async fn has(&self, key: &str, needs: Duration) -> Result<bool, AppError> {
        let here = self.here.kept.lock().has(Instant::now(), key);
        let there: Option<bool> = self.answer(cmd("EXISTS").arg(key), needs).await?;
        Ok(match there {
            Some(there) => there || (here && self.redis_failed_before()),
            None => here,
        })
    }

    /// Keeps `key` and says whether it was not kept before.
    pub async fn first(&self, key: &str, secs: u64, needs: Duration) -> Result<bool, AppError> {
        let here = self.here.kept.lock().first(Instant::now(), key, secs);
        let mut command = cmd("SET");
        command.arg(key).arg("1").arg("NX").arg("EX").arg(secs);
        let there: Option<Option<String>> = self.answer(&command, needs).await?;
        match there {
            Some(None) => Ok(false),
            Some(_) => Ok(here.unwrap_or(true) || !self.redis_failed_before()),
            None => here.ok_or_else(no_room),
        }
    }

    /// What is kept under `key`. Only the first call gets it, whether Redis
    /// answered that one or not.
    pub async fn take(&self, key: &str) -> Result<Option<String>, AppError> {
        let here = self.here.kept.lock().take(Instant::now(), key);
        if here == Some(None) {
            return Ok(None);
        }
        let mut command = cmd("GETDEL");
        command.arg(key);
        let there: Option<Option<String>> = self.answer(&command, ANY_MEMORY).await?;
        Ok(match there {
            Some(there) if !self.redis_failed_before() => there,
            there => there.flatten().or(here.flatten()),
        })
    }

    pub async fn forget(&self, key: &str, needs: Duration) -> Result<(), AppError> {
        self.here.kept.lock().entries.remove(key);
        let there: Result<Option<()>, _> = self.answer(cmd("DEL").arg(key), needs).await;
        there.map(drop)
    }
}

/// One of those counted by [`ShortMemory::begin`]. If Redis misses the end of
/// it, its counter ends by itself.
pub struct Underway {
    memory: ShortMemory,
    key: String,
    in_redis: bool,
}

impl Drop for Underway {
    fn drop(&mut self) {
        self.memory.here.kept.lock().end(&self.key);
        if self.in_redis {
            let (memory, key) = (self.memory.clone(), std::mem::take(&mut self.key));
            tokio::spawn(async move {
                let mut command = cmd("EVAL");
                command.arg(END).arg(1).arg(key);
                let _: Result<i64, _> = memory.ask(&command).await;
            });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn secs(n: u64) -> Duration {
        Duration::from_secs(n)
    }

    #[test]
    fn a_window_starts_with_the_first_use_and_ends_by_itself() {
        let start = Instant::now();
        let mut kept = Kept::since(start);
        for n in 1..=3 {
            assert_eq!(kept.count(start + secs(n), "one", 60), Some(n as u32));
        }
        assert_eq!(kept.counted(start + secs(60), "one"), 3);
        assert_eq!(kept.counted(start + secs(60), "another"), 0);
        assert_eq!(kept.counted(start + secs(61), "one"), 0);
        assert_eq!(kept.count(start + secs(61), "one", 60), Some(1));
    }

    #[test]
    fn it_needs_a_fixed_amount_of_memory_and_says_when_something_is_missing() {
        let start = Instant::now();
        let mut kept = Kept::since(start);
        for n in 0..ROOM {
            assert_eq!(kept.count(start, &n.to_string(), 60), Some(1));
        }
        let soon = start + secs(40);
        assert!(kept.complete_for(soon, secs(40)));
        assert_eq!(kept.count(soon, "one more", 60), None);
        assert!(!kept.complete_for(soon + secs(39), secs(40)));
        assert!(kept.complete_for(soon + secs(40), secs(40)));
        // Those it knows are counted on.
        assert_eq!(kept.count(soon, "0", 60), Some(2));
        let later = start + secs(61);
        assert_eq!(kept.count(later, "one more", 60), Some(1));
        assert_eq!(kept.entries.len(), 1);
    }

    #[test]
    fn a_refused_reservation_spends_nothing() {
        let start = Instant::now();
        let mut kept = Kept::since(start);
        let budgets =
            |who: &str| -> [Budget; 2] { [("all".to_owned(), 2, 60), (who.to_owned(), 1, 900)] };
        assert_eq!(kept.reserve(start, &budgets("a")), Some(0));
        assert_eq!(kept.reserve(start, &budgets("a")), Some(900));
        assert_eq!(kept.counted(start, "all"), 1);
        assert_eq!(kept.reserve(start, &budgets("b")), Some(0));
        assert_eq!(kept.reserve(start, &budgets("c")), Some(60));
        // Both are spent: the later end counts.
        assert_eq!(kept.reserve(start, &budgets("b")), Some(900));
        assert_eq!(kept.counted(start, "c"), 0);
        let later = start + secs(60);
        assert_eq!(kept.reserve(later, &budgets("a")), Some(840));
        assert_eq!(kept.reserve(later, &budgets("c")), Some(0));
        assert_eq!(kept.left(later + Duration::from_millis(1), "c"), 900);
        assert_eq!(kept.left(later, "nobody"), 0);
    }

    #[test]
    fn a_ticket_opens_once_and_a_name_counts_once() {
        let start = Instant::now();
        let mut kept = Kept::since(start);
        kept.keep(start, "ticket", "file", 300).unwrap();
        assert!(kept.has(start, "ticket"));
        assert_eq!(kept.take(start, "ticket"), Some(Some("file".into())));
        assert_eq!(kept.take(start, "ticket"), Some(None));
        assert_eq!(kept.take(start, "unknown"), None);
        assert_eq!(kept.take(start + secs(300), "ticket"), None);

        assert_eq!(kept.first(start, "nonce", 90), Some(true));
        assert_eq!(kept.first(start + secs(89), "nonce", 90), Some(false));
        assert_eq!(kept.first(start + secs(90), "nonce", 90), Some(true));

        assert_eq!(kept.count_names(start, "address", "ann", 900), Some(1));
        assert_eq!(kept.count_names(start, "address", "ann", 900), Some(1));
        assert_eq!(kept.count_names(start, "address", "ben", 900), Some(2));
    }

    #[test]
    fn what_goes_on_at_once_is_given_back_and_never_below_zero() {
        let start = Instant::now();
        let mut kept = Kept::since(start);
        assert_eq!(kept.begin(start, "uploads", 120), Some(1));
        assert_eq!(kept.begin(start + secs(110), "uploads", 120), Some(2));
        // The second one moved the end.
        assert_eq!(kept.counted(start + secs(130), "uploads"), 2);
        for _ in 0..3 {
            kept.end("uploads");
        }
        assert_eq!(kept.counted(start + secs(130), "uploads"), 0);
    }
}
