// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Count once, show to all (product owner, 2027-01-02). Ten or twenty Admins
//! who look at the same figures or lists get one answer: the first question
//! counts, everybody who asks meanwhile waits for that same count, and the
//! answer is kept for a short time ([`Area::keep`]).
//!
//! - Nothing is counted when nobody asks: there is no timer.
//! - There are three lines: the programme's results, the Admins' lists, and the
//!   apps' lists. In each, one count runs at a time, so many different
//!   questions cannot fill the database, and a quick list does not wait for a
//!   long count.
//! - A count whose turn comes when nobody waits for it any more is left out.
//! - When many wait for results, each count is followed by a rest as long as
//!   the count itself, so that patients and doctors find the database free at
//!   least half of the time. The Admin website shows that it is counting.
//! - A change by an Admin to people, visits, complaints or incidents
//!   ([`changes_the_lists`]) calls [`SharedAnswers::renew_lists`]; the results
//!   of a period stay for their minute. An erasure calls
//!   [`SharedAnswers::clear`]. A count that began before it is given to those
//!   who waited for it, but not kept.
//! - A count that failed is not kept either.
//! - The caller checks the person's rights before asking. Whatever makes an
//!   answer different for somebody has to be part of the question.
//! - For reading only. What is booked, approved or changed always reads the
//!   database itself.
//!
//! Kept in the memory of the one server process, like `content_cache.rs`.
use crate::error::AppError;
use chrono::{DateTime, Utc};
use futures_util::future::{BoxFuture, FutureExt, Shared};
use parking_lot::Mutex;
use std::any::Any;
use std::collections::HashMap;
use std::future::Future;
use std::sync::{Arc, Weak};
use std::time::{Duration, Instant};
use tokio::sync::Semaphore;

/// More questions than this are not kept or waited for at the same time.
const MOST: usize = 64;

/// Its statements end after 8 seconds each (`repository::with_request_limits`).
const LONGEST_COUNT: Duration = Duration::from_secs(25);

/// From so many counts of results in the line on, each is followed by a rest.
/// One Admin who opens the dashboard never has to wait for one.
const MANY: usize = 4;

/// The rest is as long as the count, but not longer than this.
const LONGEST_REST: Duration = Duration::from_millis(500);

/// What is asked about.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Area {
    /// The programme's results of a period, and its months.
    Programme,
    /// What the Admin website asks for again and again while it is open.
    Now,
    /// What happened lately, for the Admins' bell.
    Notices,
    /// Everybody in one of the Admin's directories.
    Directory,
    /// The apps' lists: Peer Navigators for patients, doctors for peers.
    AppList,
}

impl Area {
    fn keep(self) -> Duration {
        Duration::from_secs(match self {
            Area::Programme => 60,
            Area::Now => 15,
            Area::Notices => 10,
            Area::Directory | Area::AppList => 30,
        })
    }
}

/// What an Admin does that no shared list shows: looking at a person (which
/// writes to the audit log), signing in again, texts, campaigns, the team.
const NOT_IN_THE_LISTS: [&str; 12] = [
    "notifications",
    "reauth",
    "audit/",
    "me/",
    "articles",
    "article-categories",
    "facilities",
    "facility-services",
    "campaigns",
    "qna/",
    "team/",
    "compliance/",
];

/// Whether the lists have to be read anew after this request, which an Admin
/// used to write something. `path` is what follows `/api/v1`.
pub fn changes_the_lists(path: &str) -> bool {
    let what = path.strip_prefix("/admin/");
    what.is_some_and(|what| !NOT_IN_THE_LISTS.iter().any(|no| what.starts_with(no)))
}

/// What was counted, and when.
#[derive(Debug)]
pub struct Answer<T> {
    pub counted_at: DateTime<Utc>,
    pub value: T,
}

impl<T> std::ops::Deref for Answer<T> {
    type Target = T;
    fn deref(&self) -> &T {
        &self.value
    }
}

type Key = (Area, String);
/// An `Answer<T>`; the question decides which `T`.
type AnyAnswer = Arc<dyn Any + Send + Sync>;
type Turn = Shared<BoxFuture<'static, Result<AnyAnswer, Arc<AppError>>>>;

struct Kept {
    counted: Instant,
    answer: AnyAnswer,
}

#[derive(Default)]
struct Inner {
    kept: HashMap<Key, Kept>,
    running: HashMap<Key, Underway>,
    last: u64,
}

/// A count that runs, or stands in the line.
struct Underway {
    number: u64,
    turn: Turn,
    /// Held by everybody who waits for it, and by the count once it runs.
    wanted: Weak<()>,
}

pub struct SharedAnswers {
    inner: Arc<Mutex<Inner>>,
    for_results: Arc<Semaphore>,
    for_admins: Arc<Semaphore>,
    for_apps: Arc<Semaphore>,
    longest: Duration,
}

impl Default for SharedAnswers {
    fn default() -> Self {
        Self::kept_at_most(Duration::MAX)
    }
}

/// A count under way. However it ends, the next question finds it gone.
struct Running {
    inner: Arc<Mutex<Inner>>,
    key: Key,
    number: u64,
}

impl Running {
    /// Keeps the answer, unless something was changed after the count began.
    fn keep(&self, began: Instant, keep: Duration, answer: AnyAnswer) {
        let mut inner = self.inner.lock();
        let current = inner.running.get(&self.key).map(|count| count.number);
        if keep.is_zero() || current != Some(self.number) {
            return;
        }
        if inner.kept.len() >= MOST {
            let oldest = inner.kept.iter().min_by_key(|(_, kept)| kept.counted);
            if let Some(oldest) = oldest.map(|(key, _)| key.clone()) {
                inner.kept.remove(&oldest);
            }
        }
        inner.kept.insert(
            self.key.clone(),
            Kept {
                counted: began,
                answer,
            },
        );
        drop(inner);
        // People's names do not stay in memory when nobody asks any more.
        let (all, key) = (self.inner.clone(), self.key.clone());
        tokio::spawn(async move {
            tokio::time::sleep(keep * 2).await;
            let mut inner = all.lock();
            if inner.kept.get(&key).is_some_and(|k| k.counted == began) {
                inner.kept.remove(&key);
            }
        });
    }
}

impl Running {
    /// How long the line stays closed after a count that took so long.
    fn rest_after(&self, took: Duration) -> Duration {
        if self.key.0 != Area::Programme {
            return Duration::ZERO;
        }
        let inner = self.inner.lock();
        let line = inner.running.keys();
        if line.filter(|(area, _)| *area == Area::Programme).count() < MANY {
            return Duration::ZERO;
        }
        took.min(LONGEST_REST)
    }
}

impl Drop for Running {
    fn drop(&mut self) {
        let mut inner = self.inner.lock();
        if inner.running.get(&self.key).map(|count| count.number) == Some(self.number) {
            inner.running.remove(&self.key);
        }
    }
}

impl SharedAnswers {
    /// With zero nothing is kept: for tests that write to the database
    /// themselves and read at once.
    pub fn kept_at_most(longest: Duration) -> Self {
        Self {
            inner: Arc::default(),
            for_results: Arc::new(Semaphore::new(1)),
            for_admins: Arc::new(Semaphore::new(1)),
            for_apps: Arc::new(Semaphore::new(1)),
            longest,
        }
    }

    /// The kept answer to `question`, or the one that is being counted, or a
    /// new one from `count`. A count that has begun goes on when the person who
    /// asked first leaves, as others may be waiting for it.
    pub async fn get<T, C, F>(
        &self,
        area: Area,
        question: impl Into<String>,
        count: C,
    ) -> Result<Arc<Answer<T>>, AppError>
    where
        T: Send + Sync + 'static,
        C: FnOnce() -> F + Send + 'static,
        F: Future<Output = Result<T, AppError>> + Send + 'static,
    {
        let key = (area, question.into());
        let keep = area.keep().min(self.longest);
        let seen = |how: &'static str| {
            metrics::counter!("shared_answers_total", "how" => how).increment(1);
        };
        let (turn, _wanted) = {
            let mut inner = self.inner.lock();
            let kept = inner.kept.get(&key);
            let kept = kept.map(|kept| (kept.counted.elapsed(), kept.answer.clone()));
            let running = inner.running.get(&key);
            let running = running.and_then(|c| Some((c.turn.clone(), c.wanted.upgrade()?)));
            match (kept, running) {
                (Some((age, answer)), _) if age < keep => {
                    seen("kept");
                    return typed(answer);
                }
                // Somebody's question is already bringing the new numbers.
                (Some((age, answer)), Some(_)) if age < keep * 2 => {
                    seen("last");
                    return typed(answer);
                }
                (_, Some(running)) => {
                    seen("waited");
                    running
                }
                (_, None) if inner.running.len() >= MOST => {
                    seen("refused");
                    return Err(AppError::database_busy());
                }
                (_, None) => {
                    seen("counted");
                    self.begin(&mut inner, key, keep, count)
                }
            }
        };
        turn.await.map_err(|e| same_kind(&e)).and_then(typed)
    }

    fn begin<T, C, F>(
        &self,
        inner: &mut Inner,
        key: Key,
        keep: Duration,
        count: C,
    ) -> (Turn, Arc<()>)
    where
        T: Send + Sync + 'static,
        C: FnOnce() -> F + Send + 'static,
        F: Future<Output = Result<T, AppError>> + Send + 'static,
    {
        inner.last += 1;
        let running = Running {
            inner: self.inner.clone(),
            key: key.clone(),
            number: inner.last,
        };
        let line = match key.0 {
            Area::Programme => self.for_results.clone(),
            Area::Now | Area::Notices | Area::Directory => self.for_admins.clone(),
            Area::AppList => self.for_apps.clone(),
        };
        let wanted = Arc::new(());
        let someone = Arc::downgrade(&wanted);
        let task = tokio::spawn(async move {
            let one_at_a_time = line.acquire_owned().await;
            let Some(_wanted) = someone.upgrade() else {
                return Err(AppError::database_busy());
            };
            let (began, counted_at) = (Instant::now(), Utc::now());
            let value = tokio::time::timeout(LONGEST_COUNT, count()).await;
            let rest = running.rest_after(began.elapsed());
            if !rest.is_zero() {
                // Who waited for this count has it at once; the next one rests.
                tokio::spawn(async move {
                    tokio::time::sleep(rest).await;
                    drop(one_at_a_time);
                });
            }
            let value = value.map_err(|_| AppError::database_busy())??;
            metrics::histogram!("shared_answers_count_seconds")
                .record(began.elapsed().as_secs_f64());
            let answer: AnyAnswer = Arc::new(Answer { counted_at, value });
            running.keep(began, keep, answer.clone());
            Ok::<_, AppError>(answer)
        });
        let turn = task
            .map(|ended| match ended {
                Ok(answer) => answer.map_err(Arc::new),
                Err(e) => Err(Arc::new(AppError::internal(format!(
                    "A shared count stopped: {e}"
                )))),
            })
            .boxed()
            .shared();
        let underway = Underway {
            number: inner.last,
            turn: turn.clone(),
            wanted: Arc::downgrade(&wanted),
        };
        inner.running.insert(key, underway);
        (turn, wanted)
    }

    /// After a change: who asks next for a list, or for what goes on now, gets
    /// it read anew.
    pub fn renew_lists(&self) {
        let mut inner = self.inner.lock();
        inner.kept.retain(|(area, _), _| *area == Area::Programme);
        inner
            .running
            .retain(|(area, _), _| *area == Area::Programme);
    }

    /// After an erasure: every question is counted anew.
    pub fn clear(&self) {
        let mut inner = self.inner.lock();
        inner.kept.clear();
        inner.running.clear();
    }
}

fn typed<T: Send + Sync + 'static>(answer: AnyAnswer) -> Result<Arc<Answer<T>>, AppError> {
    answer
        .downcast()
        .map_err(|_| AppError::internal("Two shared answers have the same question.".into()))
}

/// The failure of a count, for each of those who waited for it.
fn same_kind(e: &AppError) -> AppError {
    match e {
        AppError::ServiceUnavailable(message) => AppError::service_unavailable(message.clone()),
        e if e.is_too_slow() => AppError::database_busy(),
        e => AppError::internal(format!("A shared count failed: {e}")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering::SeqCst};

    /// Counts for 20 ms and answers how often that has happened.
    #[derive(Clone, Default)]
    struct Counter {
        counts: Arc<AtomicUsize>,
        now: Arc<AtomicUsize>,
        most: Arc<AtomicUsize>,
    }

    impl Counter {
        async fn count(self) -> Result<usize, AppError> {
            self.most
                .fetch_max(self.now.fetch_add(1, SeqCst) + 1, SeqCst);
            tokio::time::sleep(Duration::from_millis(20)).await;
            self.now.fetch_sub(1, SeqCst);
            Ok(self.counts.fetch_add(1, SeqCst) + 1)
        }

        async fn ask(&self, shared: &SharedAnswers, question: &str) -> usize {
            self.about(Area::Now, shared, question).await
        }

        async fn about(&self, area: Area, shared: &SharedAnswers, question: &str) -> usize {
            let me = self.clone();
            let answer = shared.get(area, question, move || me.count()).await;
            answer.unwrap().value
        }
    }

    #[tokio::test]
    async fn twenty_at_once_are_one_count_and_later_ones_none() {
        let (shared, counter) = (SharedAnswers::default(), Counter::default());
        let all = (0..20).map(|_| counter.ask(&shared, "today"));
        assert_eq!(futures_util::future::join_all(all).await, [1; 20]);
        assert_eq!(counter.ask(&shared, "today").await, 1);
        assert_eq!(counter.ask(&shared, "yesterday").await, 2);
    }

    #[tokio::test]
    async fn different_questions_stand_in_a_line() {
        let (shared, counter) = (SharedAnswers::default(), Counter::default());
        let days: Vec<String> = (0..10).map(|n| n.to_string()).collect();
        let all = days.iter().map(|day| counter.ask(&shared, day));
        futures_util::future::join_all(all).await;
        assert_eq!(counter.counts.load(SeqCst), 10);
        assert_eq!(counter.most.load(SeqCst), 1);
    }

    #[tokio::test]
    async fn many_different_results_leave_the_database_time_to_breathe() {
        let (shared, counter) = (SharedAnswers::default(), Counter::default());
        let days: Vec<String> = (0..10).map(|n| n.to_string()).collect();
        let began = Instant::now();
        let all = days
            .iter()
            .map(|day| counter.about(Area::Programme, &shared, day));
        futures_util::future::join_all(all).await;
        // 10 counts of 20 ms; while 4 or more are in the line, 20 ms of rest.
        assert!(began.elapsed() >= Duration::from_millis(330));
        assert_eq!(counter.most.load(SeqCst), 1);
        // Who opens the dashboard alone, and the lists, never wait for a rest.
        let rests = |area: Area, others: usize| {
            let mut inner = shared.inner.lock();
            inner.running.clear();
            for n in 0..others {
                let underway = Underway {
                    number: 0,
                    turn: futures_util::future::pending().boxed().shared(),
                    wanted: Weak::new(),
                };
                inner.running.insert((area, n.to_string()), underway);
            }
            drop(inner);
            let inner = shared.inner.clone();
            let key = (area, "0".to_string());
            let running = Running {
                inner,
                key,
                number: 1,
            };
            running.rest_after(Duration::from_secs(8))
        };
        assert_eq!(rests(Area::Programme, 3), Duration::ZERO);
        assert_eq!(rests(Area::Programme, 4), LONGEST_REST);
        assert_eq!(rests(Area::Directory, 20), Duration::ZERO);
        shared.clear();
    }

    #[tokio::test]
    async fn a_change_is_seen_by_the_next_question() {
        let (shared, counter) = (SharedAnswers::default(), Counter::default());
        assert_eq!(counter.ask(&shared, "q").await, 1);
        shared.clear();
        assert_eq!(counter.ask(&shared, "q").await, 2);
        // Changed while it is being counted: not kept for those who come later.
        shared.clear();
        let change = async {
            tokio::time::sleep(Duration::from_millis(5)).await;
            shared.clear();
        };
        let (before, ()) = tokio::join!(counter.ask(&shared, "q"), change);
        assert_eq!(before, 3);
        assert_eq!(counter.ask(&shared, "q").await, 4);
        assert_eq!(counter.ask(&shared, "q").await, 4);
    }

    #[tokio::test]
    async fn a_change_renews_the_lists_and_an_erasure_everything() {
        let (shared, counter) = (SharedAnswers::default(), Counter::default());
        let (list, results) = (Area::Directory, Area::Programme);
        assert_eq!(counter.about(list, &shared, "q").await, 1);
        assert_eq!(counter.about(results, &shared, "q").await, 2);
        shared.renew_lists();
        assert_eq!(counter.about(list, &shared, "q").await, 3);
        assert_eq!(counter.about(results, &shared, "q").await, 2);
        shared.clear();
        assert_eq!(counter.about(list, &shared, "q").await, 4);
        assert_eq!(counter.about(results, &shared, "q").await, 5);
    }

    #[test]
    fn only_what_the_lists_show_renews_them() {
        for path in [
            "peers/x/approve",
            "accounts/x/deactivate",
            "doctors",
            "grievances/x/warn",
            "appointments/x/cancel",
            "system-errors/x/resolve",
        ] {
            let path = format!("/admin/{path}");
            assert!(changes_the_lists(&path), "{path}");
        }
        for path in [
            "audit/views",
            "audit/exports",
            "reauth",
            "me/photo",
            "campaigns/x/approve",
            "articles/x/publish",
        ] {
            let path = format!("/admin/{path}");
            assert!(!changes_the_lists(&path), "{path}");
        }
        assert!(!changes_the_lists("/appointments/book"));
    }

    #[tokio::test]
    async fn an_old_answer_is_shown_only_while_a_new_one_is_counted() {
        let shared = SharedAnswers::kept_at_most(Duration::from_millis(60));
        let counter = Counter::default();
        assert_eq!(counter.ask(&shared, "q").await, 1);
        tokio::time::sleep(Duration::from_millis(50)).await;
        let (first, second) = tokio::join!(counter.ask(&shared, "q"), counter.ask(&shared, "q"));
        assert_eq!((first, second), (2, 1));
        // Nobody asked for a long time: nothing old is shown or stays in memory.
        tokio::time::sleep(Duration::from_millis(200)).await;
        assert!(shared.inner.lock().kept.is_empty());
        assert_eq!(counter.ask(&shared, "q").await, 3);
    }

    #[tokio::test]
    async fn with_zero_nothing_is_kept() {
        let shared = SharedAnswers::kept_at_most(Duration::ZERO);
        let counter = Counter::default();
        assert_eq!(counter.ask(&shared, "q").await, 1);
        assert_eq!(counter.ask(&shared, "q").await, 2);
    }

    async fn stops() -> Result<usize, AppError> {
        panic!("a count that stops")
    }

    #[tokio::test]
    async fn a_failed_count_is_not_kept() {
        let shared = SharedAnswers::default();
        let busy = || async { Err::<usize, _>(AppError::database_busy()) };
        let broken = || async { Err::<usize, _>(AppError::Internal("no".into())) };
        let (a, b) = tokio::join!(
            shared.get(Area::Now, "q", busy),
            shared.get(Area::Now, "q", busy)
        );
        assert!(a.unwrap_err().is_database_busy() && b.unwrap_err().is_database_busy());
        let failed = shared.get(Area::Now, "q", broken).await.unwrap_err();
        assert!(matches!(failed, AppError::Internal(_)));
        let failed = shared.get(Area::Now, "q", stops).await.unwrap_err();
        assert!(matches!(failed, AppError::Internal(_)));
        assert_eq!(Counter::default().ask(&shared, "q").await, 1);
    }

    #[tokio::test]
    async fn the_count_goes_on_when_the_first_person_leaves() {
        let (shared, counter) = (SharedAnswers::default(), Counter::default());
        let hurried = Duration::from_millis(5);
        let left = tokio::time::timeout(hurried, counter.ask(&shared, "q")).await;
        assert!(left.is_err());
        assert_eq!(counter.ask(&shared, "q").await, 1);
        assert_eq!(counter.counts.load(SeqCst), 1);
    }

    #[tokio::test]
    async fn a_count_nobody_waits_for_any_more_is_left_out() {
        let (shared, counter) = (SharedAnswers::default(), Counter::default());
        let hurried = Duration::from_millis(5);
        let (first, left) = tokio::join!(
            counter.ask(&shared, "first"),
            tokio::time::timeout(hurried, counter.ask(&shared, "left"))
        );
        assert!(first == 1 && left.is_err());
        assert_eq!(counter.ask(&shared, "next").await, 2);
        assert_eq!(counter.ask(&shared, "left").await, 3);
    }

    #[tokio::test]
    async fn a_list_does_not_wait_for_the_results() {
        let (shared, counter) = (SharedAnswers::default(), Counter::default());
        let long = || async {
            tokio::time::sleep(Duration::from_secs(2)).await;
            Ok(0)
        };
        let soon = Duration::from_secs(1);
        let (results, list) = tokio::join!(
            tokio::time::timeout(soon, shared.get(Area::Programme, "q", long)),
            tokio::time::timeout(soon, counter.ask(&shared, "q"))
        );
        assert!(results.is_err() && list.is_ok());
    }

    #[tokio::test]
    async fn there_is_a_most_of_what_is_kept() {
        let shared = SharedAnswers::default();
        for n in 0..MOST + 10 {
            let answer = shared.get(Area::Programme, n.to_string(), move || async move { Ok(n) });
            assert_eq!(answer.await.unwrap().value, n);
        }
        assert_eq!(shared.inner.lock().kept.len(), MOST);
    }
}
