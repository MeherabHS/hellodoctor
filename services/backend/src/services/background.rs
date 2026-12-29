// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Runs each background job with a time limit and remembers when it last
//! finished, so that a stopped job is seen from outside.
//!
//! All jobs share one loop (`notification_scheduler::start`). Without this, a
//! query that never answered held back every job behind it and a panic ended
//! the loop, while `/healthz` stayed green. The five-minute uptime check reads
//! `GET /api/v1/health/background` and tells the operator on Telegram.
//!
//! One round missed because no database connection came free in time is only
//! kept in the server log: the job runs again a minute later. Missed again in
//! the next round, it is an error like any other failure.

use crate::error::AppError;
use crate::system_error::log_class;
use futures_util::FutureExt;
use std::collections::BTreeMap;
use std::fmt::Debug;
use std::future::Future;
use std::panic::AssertUnwindSafe;
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant};

/// More than any ordinary job needs. The longest is a push round: it takes no
/// new message after 60 s, and its last one may wait 45 s for an answer.
pub const JOB_LIMIT: Duration = Duration::from_secs(150);
/// A job that has not finished for this long counts as late.
pub const LATE_AFTER: Duration = Duration::from_secs(15 * 60);

/// Every job of this process, with the time it last finished.
pub static JOBS: Jobs = Jobs::new();

/// The error a job ends with.
pub trait JobError: Debug {
    /// `true` when the job only waited too long for a database connection.
    fn is_database_busy(&self) -> bool {
        false
    }
}

impl JobError for AppError {
    fn is_database_busy(&self) -> bool {
        AppError::is_database_busy(self)
    }
}

impl JobError for sqlx::Error {}

struct Seen {
    /// When the job last finished, or was first tried.
    finished: Instant,
    /// The first time since then that it got no database connection.
    missed: Option<Instant>,
}

impl Seen {
    fn now() -> Self {
        Self {
            finished: Instant::now(),
            missed: None,
        }
    }
}

#[derive(Default)]
pub struct Jobs(Mutex<BTreeMap<&'static str, Seen>>);

impl Jobs {
    pub const fn new() -> Self {
        Self(Mutex::new(BTreeMap::new()))
    }

    fn seen(&self) -> MutexGuard<'_, BTreeMap<&'static str, Seen>> {
        self.0.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Notes that the run begun at `started` got no database connection.
    /// `false` when an earlier run had missed too and none finished since. Two
    /// workers that miss at the same moment are one miss, not two rounds.
    fn first_miss(&self, name: &'static str, started: Instant) -> bool {
        let mut seen = self.seen();
        let job = seen.entry(name).or_insert_with(Seen::now);
        *job.missed.get_or_insert_with(Instant::now) >= started
    }

    /// Runs one job. An error, a panic or a job that takes too long is logged
    /// and never reaches the caller, so the next job always gets its turn.
    /// `true` when the job finished.
    pub async fn run<T, E: JobError>(
        &self,
        name: &'static str,
        limit: Duration,
        work: impl Future<Output = Result<T, E>>,
    ) -> bool {
        // A job that never finishes once is late too, counted from its first try.
        self.seen().entry(name).or_insert_with(Seen::now);
        let started = Instant::now();
        let outcome = AssertUnwindSafe(tokio::time::timeout(limit, work))
            .catch_unwind()
            .await;
        match outcome {
            Ok(Ok(Ok(_))) => {
                self.seen().insert(name, Seen::now());
                return true;
            }
            Ok(Ok(Err(error))) if error.is_database_busy() && self.first_miss(name, started) => {
                tracing::warn!(
                    incident = log_class::EXPECTED,
                    job = name,
                    "background job got no database connection in time; it runs again next round"
                );
            }
            Ok(Ok(Err(error))) => tracing::error!(job = name, ?error, "background job failed"),
            Ok(Err(_)) => tracing::warn!(
                job = name,
                limit_seconds = limit.as_secs(),
                "background job stopped at its time limit; it continues in the next round"
            ),
            Err(_) => tracing::error!(job = name, "background job panicked"),
        }
        false
    }

    /// The jobs that have not finished for `limit`.
    pub fn late(&self, limit: Duration) -> Vec<&'static str> {
        self.seen()
            .iter()
            .filter(|(_, job)| job.finished.elapsed() > limit)
            .map(|(name, _)| *name)
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    impl JobError for String {}
    impl JobError for &str {}

    async fn ok() -> Result<(), String> {
        Ok(())
    }

    #[tokio::test]
    async fn only_a_miss_in_a_later_round_is_a_repeated_one() {
        let jobs = Jobs::new();
        let limit = Duration::from_secs(1);
        let began = Instant::now();
        let busy = || async { Err::<(), _>(AppError::database_busy()) };
        assert!(!jobs.run("push", limit, busy()).await);
        assert!(jobs.first_miss("push", began), "two workers, one moment");
        tokio::time::sleep(Duration::from_millis(5)).await;
        assert!(!jobs.first_miss("push", Instant::now()), "the next round");
        assert!(!jobs.first_miss("push", Instant::now()), "and later");
        assert!(jobs.first_miss("email", Instant::now()), "another job");

        assert!(jobs.run("push", limit, ok()).await);
        assert!(jobs.first_miss("push", Instant::now()), "it had finished");
    }

    #[test]
    fn only_the_wait_for_a_connection_counts_as_busy() {
        let other = AppError::service_unavailable("another service is away".into());
        assert!(JobError::is_database_busy(&AppError::database_busy()));
        assert!(!JobError::is_database_busy(&other));
        assert!(!JobError::is_database_busy(&sqlx::Error::PoolTimedOut));
    }

    #[tokio::test]
    async fn a_hung_or_panicking_job_does_not_stop_the_next_one() {
        let jobs = Jobs::new();
        let short = Duration::from_millis(20);
        let hung = std::future::pending::<Result<(), String>>();
        assert!(!jobs.run("hung", short, hung).await);
        let panicking = async {
            if short > Duration::ZERO {
                panic!("synthetic");
            }
            ok().await
        };
        assert!(!jobs.run("panicking", short, panicking).await);
        let failing = async { Err::<(), _>("synthetic") };
        assert!(!jobs.run("failing", short, failing).await);
        assert!(jobs.run("healthy", short, ok()).await);
    }

    #[tokio::test]
    async fn a_job_is_late_until_it_finishes_again() {
        let jobs = Jobs::new();
        let limit = Duration::from_millis(250);
        assert!(jobs.late(limit).is_empty(), "nothing has started");
        jobs.run("push", limit, ok()).await;
        jobs.run("email", limit, async { Err::<(), _>("synthetic") })
            .await;
        assert!(jobs.late(limit).is_empty(), "both only just ran");

        tokio::time::sleep(limit * 2).await;
        assert_eq!(jobs.late(limit), ["email", "push"], "the loop has stopped");

        jobs.run("push", limit, ok()).await;
        jobs.run("email", limit, async { Err::<(), _>("synthetic") })
            .await;
        assert_eq!(jobs.late(limit), ["email"], "it runs but never finishes");
    }
}
