use std::ops::{Range, RangeInclusive};

use ente_exif::DateTime;

const DAY_MICROS: i64 = 86_400_000_000;

#[derive(Debug, Clone, Copy)]
pub struct CalendarDate {
    pub year: Option<u16>,
    pub month: Option<u8>,
    pub day: Option<u8>,
}

impl CalendarDate {
    pub fn ranges(self, library_years: RangeInclusive<u16>) -> Vec<Range<i64>> {
        let years = match (self.year, self.month, self.day) {
            (Some(year), _, _) => year..=year,
            (None, None, None) => return Vec::new(),
            _ => library_years,
        };
        if self.month.is_none() && self.day.is_some() {
            let mut ranges = Vec::new();
            for year in years {
                for month in 1..=12 {
                    let date = Self {
                        month: Some(month),
                        ..self
                    };
                    ranges.extend(date.range_in(year));
                }
            }
            return ranges;
        }
        years.filter_map(|year| self.range_in(year)).collect()
    }

    fn start_in(self, year: u16) -> Option<i64> {
        midnight(year, self.month.unwrap_or(1), self.day.unwrap_or(1))
    }

    fn range_in(self, year: u16) -> Option<Range<i64>> {
        let start = self.start_in(year)?;
        let end = match (self.month, self.day) {
            (_, Some(_)) => start + DAY_MICROS,
            (None | Some(12), None) => midnight(year, 12, 31)? + DAY_MICROS,
            (Some(month), None) => midnight(year, month + 1, 1)?,
        };
        Some(start..end)
    }
}

fn midnight(year: u16, month: u8, day: u8) -> Option<i64> {
    DateTime {
        year,
        month,
        day,
        hour: 0,
        minute: 0,
        second: 0,
        nanosecond: 0,
        offset_minutes: Some(0),
    }
    .unix_micros()
}

#[cfg(test)]
mod tests {
    use super::{CalendarDate, DAY_MICROS};

    #[test]
    fn leap_days_include_the_oldest_and_newest_years() {
        let leap_day = CalendarDate {
            year: None,
            month: Some(2),
            day: Some(29),
        };
        assert_eq!(
            leap_day.ranges(1968..=1972),
            [
                -672 * DAY_MICROS..-671 * DAY_MICROS,
                789 * DAY_MICROS..790 * DAY_MICROS,
            ]
        );
    }

    #[test]
    fn year_month_and_day_searches_include_the_last_day_of_1969() {
        let mut date = CalendarDate {
            year: Some(1969),
            month: None,
            day: None,
        };
        assert_eq!(
            date.ranges(1969..=2024).first(),
            Some(&(-365 * DAY_MICROS..0))
        );
        date.month = Some(12);
        assert_eq!(
            date.ranges(1969..=2024).first(),
            Some(&(-31 * DAY_MICROS..0))
        );
        date.day = Some(31);
        assert_eq!(date.ranges(1969..=2024).first(), Some(&(-DAY_MICROS..0)));
    }
}
