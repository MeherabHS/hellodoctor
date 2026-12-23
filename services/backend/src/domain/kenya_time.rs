// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Kenyan calendar dates. Kenya is UTC+3 all year (no daylight saving), so a
//! Kenyan day starts at 21:00 UTC the day before. Dates people see or enter
//! (birthdays, "today") follow Kenya, never the server's UTC date.

use chrono::{DateTime, Datelike, Duration, NaiveDate, Utc};

/// The date in Kenya at `now`.
pub fn kenya_today(now: DateTime<Utc>) -> NaiveDate {
    (now + Duration::hours(3)).date_naive()
}

/// The UTC instant at which `day` begins in Kenya.
pub fn kenya_midnight(day: NaiveDate) -> DateTime<Utc> {
    day.and_hms_opt(0, 0, 0).expect("midnight exists").and_utc() - Duration::hours(3)
}

/// Whole years from `date_of_birth` to `today`, the birthday counted by month
/// and day (bug audit backend services S-12: the day of the year is off by
/// one after 28 February when one of the two years is a leap year).
pub fn age_on(date_of_birth: NaiveDate, today: NaiveDate) -> i32 {
    let birthday = (date_of_birth.month(), date_of_birth.day());
    let had_birthday = (today.month(), today.day()) >= birthday;
    today.year() - date_of_birth.year() - i32::from(!had_birthday)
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

    // Bug audit backend services S-12 (2026-12-23): born 1 March 2008 (a leap
    // year, day 61), the old day-of-year check made them 17 on their 18th
    // birthday (day 60 of 2026).
    #[test]
    fn age_counts_the_birthday_by_month_and_day() {
        let born = NaiveDate::from_ymd_opt(2008, 3, 1).unwrap();
        let birthday = NaiveDate::from_ymd_opt(2026, 3, 1).unwrap();
        assert_eq!(age_on(born, birthday), 18);
        let day_before = NaiveDate::from_ymd_opt(2026, 2, 28).unwrap();
        assert_eq!(age_on(born, day_before), 17);
    }
}
