// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! The programme's results for the Admins (product owner, 2027-01-02). One
//! count per period serves every Admin, both counties, and every page, search
//! and order of "all Peer Navigators" (`shared_answers.rs`), so that all of
//! them always agree. The definitions are in
//! docs/admin-ui/PROGRAMME_INDICATORS.md, the counting itself in migration
//! 20270102000002.
use super::admin_handlers::directory_part;
use crate::abac::{self, Action};
use crate::auth_context::AuthContext;
use crate::domain::kenya_time::{kenya_midnight, kenya_today};
use crate::error::AppError;
use crate::repository::directory_search::People;
use crate::repository::AppState;
use crate::shared_answers::{Answer, Area};
use axum::extract::{Query, State};
use axum::response::IntoResponse;
use axum::Json;
use chrono::{DateTime, Datelike, Days, Months, NaiveDate, Utc};
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::cmp::Reverse;
use std::collections::HashMap;
use std::sync::Arc;
use uuid::Uuid;

/// Ages are never shown for fewer people than this (the cell size of the US
/// health programmes): with the age and the sex, somebody could be recognised.
const SMALL_GROUP: i64 = 11;

/// No percentage of fewer than this: 1 of 1 would read "100 %".
const SMALL_BASE: i64 = 10;

/// How many Peer Navigators the dashboard names.
const TOP_PEERS: usize = 5;

/// How many months the dashboard and the report show at most.
const MONTHS: u32 = 6;
const MOST_MONTHS: u32 = 120;

// --- What the database counts ----------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Service {
    Doctor,
    Peer,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Outcome {
    Held,
    Open,
    Cancelled,
    Unanswered,
    Missed,
}

#[derive(Debug, Deserialize)]
struct VisitCount {
    county: Option<String>,
    service: Service,
    outcome: Outcome,
    n: i64,
}

#[derive(Debug, Deserialize)]
struct PeopleCount {
    county: Option<String>,
    reached: i64,
    by_doctor: i64,
    by_peer: i64,
    by_both: i64,
    came_back: i64,
}

#[derive(Debug, Deserialize)]
struct NewPatients {
    county: Option<String>,
    n: i64,
}

/// Half of the visits had to wait less than this, in hours.
#[derive(Debug, Deserialize)]
struct Waits {
    everywhere: bool,
    county: Option<String>,
    hours: Option<f64>,
    doctor: Option<f64>,
    peer: Option<f64>,
}

#[derive(Debug, Deserialize)]
struct AgeCount {
    county: Option<String>,
    band: String,
    sex: String,
    n: i64,
}

#[derive(Debug, Deserialize)]
struct ReferralCount {
    peer_id: Uuid,
    county: Option<String>,
    n: i64,
    held: i64,
    booked: i64,
    has_time: i64,
}

#[derive(Debug, Deserialize)]
struct Peer {
    id: Uuid,
    name: String,
    county: String,
}

/// `fn_admin_programme_results` of one period, by the patients' county.
#[derive(Debug, Deserialize)]
struct Counted {
    visits: Vec<VisitCount>,
    people: Vec<PeopleCount>,
    new_patients: Vec<NewPatients>,
    waits: Vec<Waits>,
    ages: Vec<AgeCount>,
    referrals: Vec<ReferralCount>,
    peers: Vec<Peer>,
}

#[derive(Debug)]
struct Periods {
    now: Counted,
    before: Option<Counted>,
}

#[derive(Debug, sqlx::FromRow)]
struct MonthCount {
    month: String,
    county: Option<String>,
    reached: i64,
    held: i64,
    new_patients: i64,
}

// --- What the Admins see ----------------------------------------------------

/// Whose results: everybody's, or those of one county (`None`: not chosen yet).
#[derive(Debug, Clone, PartialEq, Eq)]
enum Place {
    Everywhere,
    County(Option<&'static str>),
}

const PLACES: [Option<&str>; 3] = [Some("Kisumu"), Some("Nairobi"), None];

impl Place {
    fn asked(county: Option<&str>) -> Result<Self, AppError> {
        match county {
            None | Some("") => Ok(Place::Everywhere),
            Some(name) => PLACES
                .into_iter()
                .find(|place| *place == Some(name))
                .map(Place::County)
                .ok_or_else(|| AppError::Validation("Choose Kisumu or Nairobi.".into())),
        }
    }

    fn has(&self, county: &Option<String>) -> bool {
        match self {
            Place::Everywhere => true,
            Place::County(name) => county.as_deref() == *name,
        }
    }
}

/// Every visit is in exactly one of the groups, so they add up to `all`.
#[derive(Debug, Default, PartialEq, Eq, Serialize)]
struct Groups {
    held: i64,
    open: i64,
    cancelled: i64,
    unanswered: i64,
    missed: i64,
    all: i64,
}

#[derive(Debug, Serialize)]
struct Visits {
    doctor: Groups,
    peer: Groups,
}

#[derive(Debug, Serialize)]
struct Results {
    reached: i64,
    by_doctor: i64,
    by_peer: i64,
    by_both: i64,
    came_back: i64,
    first_time: i64,
    came_back_rate: Option<i64>,
    new_patients: i64,
    visits: Visits,
    held: i64,
    missed: i64,
    attendance: Option<i64>,
    referrals: i64,
    referrals_held: i64,
    referrals_open: i64,
    referrals_not: i64,
    /// Of `referrals_not`: made less than 30 days ago, so there is still time.
    referrals_has_time: i64,
    referral_rate: Option<i64>,
    wait_hours: Option<f64>,
    wait_doctor: Option<f64>,
    wait_peer: Option<f64>,
}

fn rate(part: i64, whole: i64) -> Option<i64> {
    (whole >= SMALL_BASE).then(|| (100.0 * part as f64 / whole as f64).round() as i64)
}

impl Counted {
    fn groups(&self, place: &Place, service: Service) -> Groups {
        let mut groups = Groups::default();
        let mine = |v: &&VisitCount| v.service == service && place.has(&v.county);
        for visits in self.visits.iter().filter(mine) {
            *match visits.outcome {
                Outcome::Held => &mut groups.held,
                Outcome::Open => &mut groups.open,
                Outcome::Cancelled => &mut groups.cancelled,
                Outcome::Unanswered => &mut groups.unanswered,
                Outcome::Missed => &mut groups.missed,
            } += visits.n;
            groups.all += visits.n;
        }
        groups
    }

    fn results(&self, place: &Place) -> Results {
        let people = |n: fn(&PeopleCount) -> i64| -> i64 {
            let mine = self.people.iter().filter(|p| place.has(&p.county));
            mine.map(n).sum()
        };
        let referrals = |n: fn(&ReferralCount) -> i64| -> i64 {
            let mine = self.referrals.iter().filter(|r| place.has(&r.county));
            mine.map(n).sum()
        };
        let new_patients = self.new_patients.iter().filter(|p| place.has(&p.county));
        let waits = self.waits.iter().find(|w| match place {
            Place::Everywhere => w.everywhere,
            place => !w.everywhere && place.has(&w.county),
        });
        let wait = |hours: fn(&Waits) -> Option<f64>| {
            let hours = waits.and_then(hours)?;
            Some((hours * 10.0).round() / 10.0)
        };
        let visits = Visits {
            doctor: self.groups(place, Service::Doctor),
            peer: self.groups(place, Service::Peer),
        };
        let held = visits.doctor.held + visits.peer.held;
        let missed = visits.doctor.missed + visits.peer.missed;
        let (reached, came_back) = (people(|p| p.reached), people(|p| p.came_back));
        let (sent, led) = (referrals(|r| r.n), referrals(|r| r.held));
        let booked = referrals(|r| r.booked);
        Results {
            reached,
            by_doctor: people(|p| p.by_doctor),
            by_peer: people(|p| p.by_peer),
            by_both: people(|p| p.by_both),
            came_back,
            first_time: reached - came_back,
            came_back_rate: rate(came_back, reached),
            new_patients: new_patients.map(|p| p.n).sum(),
            visits,
            held,
            missed,
            attendance: rate(held, held + missed),
            referrals: sent,
            referrals_held: led,
            referrals_open: booked,
            referrals_not: sent - led - booked,
            referrals_has_time: referrals(|r| r.has_time),
            referral_rate: rate(led, sent),
            wait_hours: wait(|w| w.hours),
            wait_doctor: wait(|w| w.doctor),
            wait_peer: wait(|w| w.peer),
        }
    }

    /// Every Peer Navigator with the referrals of the patients in `place`, by name.
    fn peers(&self, place: &Place) -> Vec<PeerReferrals> {
        let mut made: HashMap<Uuid, [i64; 3]> = HashMap::new();
        for r in self.referrals.iter().filter(|r| place.has(&r.county)) {
            let sums = made.entry(r.peer_id).or_default();
            for (sum, n) in sums.iter_mut().zip([r.n, r.held, r.booked]) {
                *sum += n;
            }
        }
        let row = |p: &Peer| {
            let [referrals, held, open] = made.get(&p.id).copied().unwrap_or_default();
            PeerReferrals {
                id: p.id,
                peer_name: p.name.clone(),
                county: p.county.clone(),
                referrals,
                held,
                open,
                not: referrals - held - open,
            }
        };
        let mut rows: Vec<_> = self.peers.iter().map(row).collect();
        rows.sort_by(|a, b| (&a.peer_name, a.id).cmp(&(&b.peer_name, b.id)));
        rows
    }
}

// --- Ages -------------------------------------------------------------------

const BANDS: [&str; 5] = ["0-17", "18-19", "20-24", "25-29", "30+"];
/// Women and men of every band, then everybody else.
const CELLS: usize = 2 * BANDS.len() + 1;
type Cells = [i64; CELLS];

fn age_cells(counted: &Counted, place: &Place) -> Cells {
    let mut cells = [0; CELLS];
    for group in counted.ages.iter().filter(|a| place.has(&a.county)) {
        let band = BANDS.iter().position(|band| *band == group.band);
        let cell = match (band, group.sex.as_str()) {
            (Some(band), "FEMALE") => 2 * band,
            (Some(band), "MALE") => 2 * band + 1,
            _ => CELLS - 1,
        };
        cells[cell] += group.n;
    }
    cells
}

/// Hides every small group, and as many others as it takes that no table and
/// no comparison of the tables gives a small group away.
fn hide(hidden: &mut [bool; CELLS], tables: &[Cells]) {
    for table in tables {
        for (cell, n) in table.iter().enumerate() {
            hidden[cell] |= (1..SMALL_GROUP).contains(n);
        }
    }
    loop {
        let mut more = None;
        for table in tables {
            let together: i64 = (0..CELLS).filter(|c| hidden[*c]).map(|c| table[c]).sum();
            if (1..SMALL_GROUP).contains(&together) {
                let shown = (0..CELLS).filter(|c| !hidden[*c] && table[*c] > 0);
                more = more.or(shown.min_by_key(|c| table[*c]));
            }
        }
        match more {
            Some(cell) => hidden[cell] = true,
            None => return,
        }
    }
}

fn ages(counted: &Counted, place: &Place) -> serde_json::Value {
    let everybody = age_cells(counted, &Place::Everywhere);
    let mut hidden = [false; CELLS];
    hide(&mut hidden, &[everybody]);
    if *place != Place::Everywhere {
        // The counties and everybody together would give a hidden group away.
        let counties = PLACES.map(|county| age_cells(counted, &Place::County(county)));
        hide(&mut hidden, &counties);
    }
    let cells = age_cells(counted, place);
    let shown = |cell: usize| (!hidden[cell]).then_some(cells[cell]);
    let bands = BANDS.iter().enumerate();
    let bands = bands.filter(|(n, _)| *n > 0 || everybody[0] + everybody[1] > 0);
    json!({
        "bands": bands.map(|(n, band)| json!({
            "band": band, "female": shown(2 * n), "male": shown(2 * n + 1),
        })).collect::<Vec<_>>(),
        "other": shown(CELLS - 1),
        "small_groups": (0..CELLS).filter(|c| hidden[*c]).map(|c| cells[c]).sum::<i64>(),
        "fewer_than": SMALL_GROUP,
        "total": cells.iter().sum::<i64>(),
    })
}

// --- Referrals by Peer Navigator ---------------------------------------------

#[derive(Debug, Serialize)]
struct PeerReferrals {
    id: Uuid,
    peer_name: String,
    county: String,
    referrals: i64,
    held: i64,
    open: i64,
    not: i64,
}

#[derive(Debug, Default, Serialize)]
struct ReferralSums {
    referrals: i64,
    held: i64,
    open: i64,
    not: i64,
}

fn sums<'a>(rows: impl Iterator<Item = &'a PeerReferrals>) -> ReferralSums {
    rows.fold(ReferralSums::default(), |sum, row| ReferralSums {
        referrals: sum.referrals + row.referrals,
        held: sum.held + row.held,
        open: sum.open + row.open,
        not: sum.not + row.not,
    })
}

/// The dashboard names a few and adds up all the others, so the answer is as
/// small for 600 Peer Navigators as for 6.
fn peer_summary(mut rows: Vec<PeerReferrals>) -> serde_json::Value {
    rows.sort_by_key(|p| (Reverse(p.referrals), Reverse(p.held)));
    let without = rows.iter().filter(|p| p.referrals == 0).count();
    let named = TOP_PEERS.min(rows.len() - without);
    let (top, others) = rows.split_at(named);
    let mut rest = json!(sums(others.iter()));
    rest["count"] = json!(others.len());
    json!({ "all": rows.len(), "without": without, "top": top, "others": rest })
}

// --- Counting ----------------------------------------------------------------

/// The last N days, everything, or any days (product owner, 2026-12-04).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Period {
    Days(i64),
    All,
    /// Kenyan calendar days, both included.
    Range(NaiveDate, NaiveDate),
}

/// Ten years.
const LONGEST_RANGE: i64 = 3660;

fn period(
    days: Option<i64>,
    period: Option<&str>,
    (from, to): (Option<NaiveDate>, Option<NaiveDate>),
    today: NaiveDate,
) -> Result<Period, AppError> {
    let invalid = |m: &str| Err(AppError::Validation(m.into()));
    match (days, period, from, to) {
        (None, None, None, None) => Ok(Period::Days(30)),
        (Some(days @ 1..=365), None, None, None) => Ok(Period::Days(days)),
        (Some(_), None, None, None) => invalid("days must be between 1 and 365."),
        (None, Some("all"), None, None) => Ok(Period::All),
        (None, None, Some(from), Some(to)) if from > to => invalid("from must be on or before to."),
        (None, None, Some(_), Some(to)) if to > today => invalid("to cannot be in the future."),
        (None, None, Some(from), Some(to)) if (to - from).num_days() >= LONGEST_RANGE => {
            invalid("A custom range can be at most ten years.")
        }
        (None, None, Some(from), Some(to)) => Ok(Period::Range(from, to)),
        _ => invalid("Use one of: days, period=all, or from and to."),
    }
}

/// The period and the county of a saved file, checked like the dashboard's own
/// question, as the Activity Log keeps them.
pub(super) fn covered(
    days: Option<i64>,
    named: Option<&str>,
    dates: (Option<NaiveDate>, Option<NaiveDate>),
    county: Option<&str>,
) -> Result<serde_json::Value, AppError> {
    let mut file = match period(days, named, dates, kenya_today(Utc::now()))? {
        Period::Days(days) => json!({ "days": days }),
        Period::All => json!({ "period": "all" }),
        Period::Range(from, to) => json!({ "from": from, "to": to }),
    };
    if let Place::County(name) = Place::asked(county)? {
        file["county"] = json!(name);
    }
    Ok(file)
}

type Span = (DateTime<Utc>, DateTime<Utc>);

/// Whole Kenyan days up to now, and as many days right before them up to the
/// same time of day, so that half a day is not compared with a whole one.
fn spans(period: Period, now: DateTime<Utc>) -> (Span, Option<Span>) {
    let today = kenya_today(now);
    let (first, last) = match period {
        Period::Days(days) => (today - Days::new(days as u64 - 1), today),
        Period::Range(first, last) => (first, last),
        Period::All => {
            let long_ago = NaiveDate::from_ymd_opt(2020, 1, 1).expect("a date");
            return ((kenya_midnight(long_ago), now), None);
        }
    };
    let span = (
        kenya_midnight(first),
        kenya_midnight(last + Days::new(1)).min(now),
    );
    let days = chrono::Duration::days((last - first).num_days() + 1);
    (span, Some((span.0 - days, span.1 - days)))
}

async fn count(tx: &mut sqlx::PgConnection, span: Span) -> Result<Counted, AppError> {
    let counted: sqlx::types::Json<Counted> =
        sqlx::query_scalar("SELECT fn_admin_programme_results($1, $2)")
            .bind(span.0)
            .bind(span.1)
            .fetch_one(tx)
            .await?;
    Ok(counted.0)
}

async fn periods(
    state: &AppState,
    ctx: &AuthContext,
    period: Period,
    today: NaiveDate,
) -> Result<Arc<Answer<Periods>>, AppError> {
    let (db, ctx) = (state.clone(), ctx.clone());
    let read = move || async move {
        let (now, before) = spans(period, Utc::now());
        let mut tx = db.begin_authed(&ctx).await?;
        let now = count(&mut tx, now).await?;
        let before = match before {
            Some(span) => Some(count(&mut tx, span).await?),
            None => None,
        };
        tx.commit().await?;
        Ok::<_, AppError>(Periods { now, before })
    };
    // A new day is a new question, also for a page that is left open.
    let question = format!("results {period:?} on {today}");
    let shared = &state.shared_answers;
    shared.get(Area::Programme, question, read).await
}

fn first_of_month(day: NaiveDate) -> NaiveDate {
    day.with_day(1).expect("every month has a first day")
}

/// The last months, the newest first, whatever period is looked at.
async fn months(
    state: &AppState,
    ctx: &AuthContext,
    place: &Place,
    how_many: u32,
) -> Result<Vec<serde_json::Value>, AppError> {
    let today = kenya_today(Utc::now());
    let this_month = first_of_month(today);
    let (db, ctx) = (state.clone(), ctx.clone());
    let read = move || async move {
        let first = kenya_midnight(this_month - Months::new(how_many - 1));
        let mut tx = db.begin_authed(&ctx).await?;
        let rows: Vec<MonthCount> =
            sqlx::query_as("SELECT * FROM fn_admin_programme_months($1, $2)")
                .bind(first)
                .bind(Utc::now())
                .fetch_all(&mut *tx)
                .await?;
        tx.commit().await?;
        Ok::<_, AppError>(rows)
    };
    let shared = &state.shared_answers;
    let question = format!("{how_many} months on {today}");
    let counted = shared.get(Area::Programme, question, read).await?;
    let month = |ago: u32| {
        let name = (this_month - Months::new(ago)).format("%Y-%m").to_string();
        let sum = |n: fn(&MonthCount) -> i64| -> i64 {
            let mine = counted.iter().filter(|m| m.month == name);
            mine.filter(|m| place.has(&m.county)).map(n).sum()
        };
        json!({
            "month": name, "so_far": ago == 0, "reached": sum(|m| m.reached),
            "held": sum(|m| m.held), "new_patients": sum(|m| m.new_patients),
        })
    };
    Ok((0..how_many).map(month).collect())
}

// --- Endpoints ----------------------------------------------------------------

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ResultsQuery {
    pub days: Option<i64>,
    pub period: Option<String>,
    pub from: Option<NaiveDate>,
    pub to: Option<NaiveDate>,
    /// Where the patients live: Kisumu or Nairobi.
    pub county: Option<String>,
}

/// `GET /admin/programme-results?days=30 | ?period=all | ?from=&to=`, with
/// `&county=`. Counts only. A Content Admin gets the numbers at the top.
pub async fn results(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<ResultsQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ViewAdminOverview)?;
    let place = Place::asked(q.county.as_deref())?;
    let today = kenya_today(Utc::now());
    let period = period(q.days, q.period.as_deref(), (q.from, q.to), today)?;
    let counted = periods(&state, &ctx, period, today).await?;
    let mut data = json!({
        "counted_at": counted.counted_at,
        "now": counted.now.results(&place),
        "before": counted.before.as_ref().map(|before| before.results(&place)),
    });
    if ctx.is_founding_admin() {
        let county = |name| {
            let r = counted.now.results(&Place::County(name));
            json!({
                "county": name, "reached": r.reached, "new_patients": r.new_patients,
                "held": r.held, "missed": r.missed, "attendance": r.attendance,
            })
        };
        data["counties"] = PLACES.into_iter().map(county).collect();
        data["ages"] = ages(&counted.now, &place);
        data["peers"] = peer_summary(counted.now.peers(&place));
        data["months"] = json!(months(&state, &ctx, &place, MONTHS).await?);
    }
    Ok(Json(json!({ "success": true, "data": data })))
}

/// `GET /admin/programme-months` — every month since the first visit or
/// patient, for the report.
pub async fn all_months(
    State(state): State<AppState>,
    ctx: AuthContext,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ExportProgrammeReport)?;
    let mut all = months(&state, &ctx, &Place::Everywhere, MOST_MONTHS).await?;
    let is_empty = |month: &serde_json::Value| month["held"] == 0 && month["new_patients"] == 0;
    while all.len() > 1 && all.last().is_some_and(is_empty) {
        all.pop();
    }
    Ok(Json(json!({ "success": true, "data": all })))
}

#[derive(Debug, Clone, Copy, Default, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum PeerOrder {
    #[default]
    Referrals,
    Held,
    Not,
    Fewest,
    Name,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PeersQuery {
    pub days: Option<i64>,
    pub period: Option<String>,
    pub from: Option<NaiveDate>,
    pub to: Option<NaiveDate>,
    pub county: Option<String>,
    #[serde(default)]
    pub q: String,
    /// Where the Peer Navigator works.
    pub works_in: Option<String>,
    #[serde(default)]
    pub sort: PeerOrder,
    pub limit: Option<i64>,
    pub offset: Option<i64>,
}

/// `GET /admin/programme-peers` — every Peer Navigator's referrals, one page
/// at a time, from the same count as the dashboard.
pub async fn peers(
    State(state): State<AppState>,
    ctx: AuthContext,
    Query(q): Query<PeersQuery>,
) -> Result<impl IntoResponse, AppError> {
    abac::authorize(&ctx, Action::ExportProgrammeReport)?;
    let place = Place::asked(q.county.as_deref())?;
    let part = directory_part(&q.q, (q.limit, q.offset), (None, None), None)?;
    let today = kenya_today(Utc::now());
    let period = period(q.days, q.period.as_deref(), (q.from, q.to), today)?;
    let counted = periods(&state, &ctx, period, today).await?;
    let rows = counted.now.peers(&place);
    let all = rows.len();
    let people = People::new(rows, |p| {
        (p.id, p.peer_name.clone(), vec![p.peer_name.clone()])
    });
    let works_in = q.works_in.as_deref().filter(|county| !county.is_empty());
    let found = people.find(&q.q, |p| works_in.is_none_or(|county| p.county == county));
    let found = found.sorted_by(|p| match q.sort {
        PeerOrder::Referrals => (-p.referrals, -p.held),
        PeerOrder::Held => (-p.held, -p.referrals),
        PeerOrder::Not => (-p.not, -p.referrals),
        PeerOrder::Fewest => (p.referrals, 0),
        PeerOrder::Name => (0, 0),
    });
    let mut totals = json!(sums(found.rows()));
    totals["matching"] = json!(found.matching());
    totals["peers"] = json!(all);
    Ok(Json(json!({
        "success": true,
        "data": {
            "counted_at": counted.counted_at, "totals": totals, "people": found.part(&part),
        },
    })))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn counted(ages: &[(&str, &str, &str, i64)]) -> Counted {
        let ages = ages.iter().map(
            |(county, band, sex, n)| json!({ "county": county, "band": band, "sex": sex, "n": n }),
        );
        serde_json::from_value(json!({
            "visits": [
                { "county": "Kisumu", "service": "doctor", "outcome": "held", "n": 30 },
                { "county": "Kisumu", "service": "doctor", "outcome": "missed", "n": 10 },
                { "county": "Kisumu", "service": "doctor", "outcome": "cancelled", "n": 7 },
                { "county": null, "service": "peer", "outcome": "held", "n": 5 },
                { "county": null, "service": "peer", "outcome": "unanswered", "n": 2 },
            ],
            "people": [
                { "county": "Kisumu", "reached": 25, "by_doctor": 25, "by_peer": 0, "by_both": 0, "came_back": 10 },
                { "county": null, "reached": 5, "by_doctor": 0, "by_peer": 5, "by_both": 0, "came_back": 1 },
            ],
            "new_patients": [{ "county": "Nairobi", "n": 3 }],
            "waits": [
                { "everywhere": true, "county": null, "hours": 20.04, "doctor": 21.0, "peer": 4.0 },
                { "everywhere": false, "county": null, "hours": 4.0, "doctor": null, "peer": 4.0 },
            ],
            "ages": ages.collect::<Vec<_>>(),
            "referrals": [
                { "peer_id": Uuid::from_u128(1), "county": "Kisumu", "n": 9, "held": 4, "booked": 2, "has_time": 1 },
                { "peer_id": Uuid::from_u128(1), "county": null, "n": 3, "held": 1, "booked": 0, "has_time": 2 },
                { "peer_id": Uuid::from_u128(2), "county": "Kisumu", "n": 1, "held": 1, "booked": 0, "has_time": 0 },
            ],
            "peers": (1..=9).map(|n| json!({
                "id": Uuid::from_u128(n), "name": format!("Peer {n}"), "county": "Kisumu",
            })).collect::<Vec<_>>(),
        }))
        .unwrap()
    }

    #[test]
    fn the_parts_add_up_everywhere_and_in_each_county() {
        let counted = counted(&[]);
        let all = counted.results(&Place::Everywhere);
        assert_eq!((all.held, all.missed, all.attendance), (35, 10, Some(78)));
        let doctor = &all.visits.doctor;
        assert_eq!(
            doctor.all,
            doctor.held + doctor.open + doctor.cancelled + doctor.unanswered + doctor.missed
        );
        assert_eq!(all.reached, all.by_doctor + all.by_peer - all.by_both);
        assert_eq!(all.reached, all.came_back + all.first_time);
        assert_eq!((all.referrals, all.referrals_held), (13, 6));
        assert_eq!((all.referrals_open, all.referrals_not), (2, 5));
        assert_eq!(all.referrals_has_time, 3);
        assert_eq!((all.wait_hours, all.new_patients), (Some(20.0), 3));
        let places = PLACES.map(|county| counted.results(&Place::County(county)));
        assert_eq!(places.iter().map(|p| p.reached).sum::<i64>(), all.reached);
        assert_eq!(places.iter().map(|p| p.held).sum::<i64>(), all.held);
        // Five visits are too few for a percentage; nobody was seen in Nairobi.
        assert_eq!(
            (places[2].attendance, places[2].wait_peer),
            (None, Some(4.0))
        );
        assert_eq!((places[1].reached, places[1].wait_hours), (0, None));
    }

    #[test]
    fn the_dashboard_names_who_made_referrals_and_adds_up_the_others() {
        let summary = peer_summary(counted(&[]).peers(&Place::Everywhere));
        assert_eq!(
            (&summary["all"], &summary["without"]),
            (&json!(9), &json!(7))
        );
        let top = summary["top"].as_array().unwrap();
        assert_eq!(top.len(), 2);
        assert_eq!(top[0]["peer_name"], "Peer 1");
        assert_eq!(
            (&top[0]["referrals"], &top[0]["not"]),
            (&json!(12), &json!(5))
        );
        assert_eq!(summary["others"]["count"], 7);
        assert_eq!(summary["others"]["referrals"], 0);
        let kisumu = counted(&[]).peers(&Place::County(Some("Kisumu")));
        assert_eq!(kisumu[0].referrals, 9);
    }

    #[test]
    fn a_small_group_cannot_be_worked_out() {
        let counted = counted(&[
            ("Kisumu", "18-19", "FEMALE", 4),
            ("Kisumu", "20-24", "FEMALE", 40),
            ("Kisumu", "20-24", "MALE", 12),
            ("Nairobi", "18-19", "FEMALE", 30),
            ("Nairobi", "20-24", "FEMALE", 50),
            ("Nairobi", "20-24", "MALE", 15),
            ("Nairobi", "", "OTHER", 20),
        ]);
        let band = |table: &serde_json::Value, band: &str| {
            let bands = table["bands"].as_array().unwrap();
            bands.iter().find(|b| b["band"] == band).unwrap().clone()
        };
        // Everybody together: no group is small, and nobody under 18 was seen.
        let all = ages(&counted, &Place::Everywhere);
        assert_eq!(band(&all, "18-19")["female"], 34);
        assert_eq!(all["small_groups"], 0);
        assert_eq!(all["bands"].as_array().unwrap().len(), 4);
        for (place, hidden) in [("Kisumu", 4 + 12), ("Nairobi", 30 + 15)] {
            let table = ages(&counted, &Place::County(Some(place)));
            // The group of 4, and the next smallest: alone, it would be known.
            assert!(band(&table, "18-19")["female"].is_null(), "{place}");
            assert!(band(&table, "20-24")["male"].is_null(), "{place}");
            assert!(!band(&table, "20-24")["female"].is_null(), "{place}");
            assert_eq!(table["small_groups"], hidden);
        }
        // Too few people for any table.
        let few = counted_few();
        let table = ages(&few, &Place::Everywhere);
        assert_eq!(
            (&table["small_groups"], &table["total"]),
            (&json!(6), &json!(6))
        );
        assert!(band(&table, "20-24")["male"].is_null());
    }

    fn counted_few() -> Counted {
        counted(&[
            ("Kisumu", "20-24", "MALE", 1),
            ("Kisumu", "25-29", "MALE", 5),
        ])
    }

    #[test]
    fn a_period_is_days_everything_or_a_valid_range() {
        let day = |day: &str| day.parse::<NaiveDate>().unwrap();
        let (today, none) = (day("2026-12-04"), (None, None));
        let range = |from, to| (Some(day(from)), Some(day(to)));
        for (asked, expected) in [
            (period(None, None, none, today), Period::Days(30)),
            (period(Some(365), None, none, today), Period::Days(365)),
            (period(None, Some("all"), none, today), Period::All),
            (
                period(None, None, range("2026-01-01", "2026-12-04"), today),
                Period::Range(day("2026-01-01"), today),
            ),
        ] {
            assert_eq!(asked.unwrap(), expected);
        }
        for bad in [
            period(Some(0), None, none, today),
            period(Some(366), None, none, today),
            period(None, Some("ever"), none, today),
            period(Some(7), Some("all"), none, today),
            period(None, None, (Some(today), None), today),
            period(None, None, range("2026-12-04", "2026-12-03"), today),
            period(None, None, range("2026-12-01", "2026-12-05"), today),
            period(None, None, range("2010-01-01", "2026-12-04"), today),
            period(Some(7), None, range("2026-12-01", "2026-12-04"), today),
        ] {
            assert!(bad.is_err());
        }
    }

    #[test]
    fn a_period_is_whole_kenyan_days_and_the_one_before_is_as_long() {
        let now: DateTime<Utc> = "2027-01-02T09:30:00Z".parse().unwrap();
        let at = |time: &str| time.parse::<DateTime<Utc>>().unwrap();
        let (span, before) = spans(Period::Days(7), now);
        assert_eq!(span, (at("2026-12-26T21:00:00Z"), now));
        let week = chrono::Duration::days(7);
        assert_eq!(before, Some((span.0 - week, now - week)));
        let day = |day: &str| day.parse::<NaiveDate>().unwrap();
        let december = Period::Range(day("2026-12-01"), day("2026-12-31"));
        let (span, before) = spans(december, now);
        let end = at("2026-12-31T21:00:00Z");
        assert_eq!(span, (at("2026-11-30T21:00:00Z"), end));
        assert_eq!(before.unwrap().1, span.0);
        assert_eq!(spans(Period::All, now).1, None);
    }
}
