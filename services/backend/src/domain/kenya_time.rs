// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Kenyan calendar dates. Kenya is UTC+3 all year (no daylight saving), so a
//! Kenyan day starts at 21:00 UTC the day before. Dates people see or enter
//! (birthdays, "today") follow Kenya, never the server's UTC date.

use chrono::{DateTime, Duration, NaiveDate, Utc};

/// The date in Kenya at `now`.
pub fn kenya_today(now: DateTime<Utc>) -> NaiveDate {
    (now + Duration::hours(3)).date_naive()
}

/// The UTC instant at which `day` begins in Kenya.
pub fn kenya_midnight(day: NaiveDate) -> DateTime<Utc> {
    day.and_hms_opt(0, 0, 0).expect("midnight exists").and_utc() - Duration::hours(3)
}

#[cfg(test)]
mod tests {
    use super::*;

    // Bug audit backend 14 (2026-12-23): between 00:00 and 03:00 in Kenya the
    // server's UTC date is still yesterday.
    #[test]
    fn the_kenyan_day_starts_at_21_utc() {
        let evening = "2026-12-23T21:30:00Z".parse::<DateTime<Utc>>().unwrap();
        assert_eq!(
            kenya_today(evening),
            NaiveDate::from_ymd_opt(2026, 12, 24).unwrap()
        );
        let afternoon = "2026-12-23T20:59:00Z".parse::<DateTime<Utc>>().unwrap();
        assert_eq!(
            kenya_today(afternoon),
            NaiveDate::from_ymd_opt(2026, 12, 23).unwrap()
        );
        let day = NaiveDate::from_ymd_opt(2026, 12, 24).unwrap();
        assert_eq!(
            kenya_midnight(day),
            "2026-12-23T21:00:00Z".parse::<DateTime<Utc>>().unwrap()
        );
    }
}
