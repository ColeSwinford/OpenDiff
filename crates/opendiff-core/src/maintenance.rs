use chrono::{Datelike, Local, NaiveDate, TimeDelta};
use serde::{Deserialize, Serialize};

use crate::error::{OpenDiffError, Result};
use crate::models::{
    CalendarIntervalUnit, FuelEntry, MaintenanceRule, Modification, OdometerEntry, ServiceRecord,
    validate_iso_date,
};

pub const DEFAULT_DUE_SOON_ODOMETER: i64 = 500;
pub const DEFAULT_DUE_SOON_DAYS: i64 = 14;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
pub enum DueStatus {
    Ok,
    DueSoon,
    Overdue,
    Unknown,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct DueThresholds {
    pub odometer_units: i64,
    pub days: i64,
}

impl Default for DueThresholds {
    fn default() -> Self {
        Self {
            odometer_units: DEFAULT_DUE_SOON_ODOMETER,
            days: DEFAULT_DUE_SOON_DAYS,
        }
    }
}

impl DueThresholds {
    pub fn validate(&self) -> Result<()> {
        if self.odometer_units < 0 {
            return Err(OpenDiffError::NegativeValue {
                field: "odometer_units",
                value: self.odometer_units,
            });
        }
        if self.days < 0 {
            return Err(OpenDiffError::NegativeValue {
                field: "days",
                value: self.days,
            });
        }
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MaintenanceEvaluation {
    pub rule: MaintenanceRule,
    pub status: DueStatus,
    pub due_odometer: Option<i64>,
    pub odometer_remaining: Option<i64>,
    pub due_date: Option<String>,
    pub days_remaining: Option<i64>,
}

pub type MaintenanceStatus = MaintenanceEvaluation;

/// Returns today's local calendar date formatted as `YYYY-MM-DD`.
pub fn today_iso_date() -> String {
    Local::now().date_naive().format("%Y-%m-%d").to_string()
}

/// Derives the highest recorded odometer reading across odometer logs, service records,
/// fuel entries, and modification installs.
pub fn derive_current_odometer(
    odometer_entries: &[OdometerEntry],
    service_records: &[ServiceRecord],
    fuel_entries: &[FuelEntry],
    modifications: &[Modification],
) -> Option<i64> {
    odometer_entries
        .iter()
        .map(|e| e.odometer)
        .chain(service_records.iter().map(|s| s.odometer))
        .chain(fuel_entries.iter().filter_map(|f| f.odometer))
        .chain(modifications.iter().filter_map(|m| m.install_odometer))
        .max()
}

/// Evaluates a [`MaintenanceRule`] using [`DueThresholds::default()`].
pub fn evaluate_maintenance_rule(
    rule: &MaintenanceRule,
    current_odometer: Option<i64>,
    reference_date: &str,
) -> Result<MaintenanceEvaluation> {
    evaluate_maintenance_rule_with_thresholds(
        rule,
        current_odometer,
        reference_date,
        DueThresholds::default(),
    )
}

/// Evaluates a [`MaintenanceRule`] against a current odometer reading and reference `YYYY-MM-DD`
/// date using explicit due-soon thresholds.
pub fn evaluate_maintenance_rule_with_thresholds(
    rule: &MaintenanceRule,
    current_odometer: Option<i64>,
    reference_date: &str,
    thresholds: DueThresholds,
) -> Result<MaintenanceEvaluation> {
    thresholds.validate()?;
    let ref_date = validate_iso_date(reference_date)?;
    if let Some(odom) = current_odometer
        && odom < 0
    {
        return Err(OpenDiffError::NegativeValue {
            field: "odometer",
            value: odom,
        });
    }

    let (due_odometer, odometer_remaining, odom_status) = match (
        rule.interval_odometer,
        rule.last_completed_odometer,
        current_odometer,
    ) {
        (Some(interval), Some(last_odom), Some(curr_odom)) => {
            let due = last_odom
                .checked_add(interval)
                .ok_or_else(|| OpenDiffError::Validation {
                    field: "interval_odometer",
                    message: "odometer due calculation overflowed".to_owned(),
                })?;
            let remaining = due - curr_odom;
            let window = effective_window(interval, thresholds.odometer_units);
            let status = classify_remaining(remaining, window);
            (Some(due), Some(remaining), Some(status))
        }
        _ => (None, None, None),
    };

    let (due_date, days_remaining, date_status) = match (
        rule.calendar_interval_value,
        rule.calendar_interval_unit,
        rule.calendar_anchor_date.as_deref(),
    ) {
        (Some(cal_value), Some(cal_unit), Some(anchor_str)) => {
            let due = validate_iso_date(anchor_str)?;
            let next_due = add_calendar_interval_steps(due, cal_value, cal_unit, 1)?;
            let cycle_days = (next_due - due).num_days().max(1);
            let remaining = (due - ref_date).num_days();
            let window =
                resolve_date_due_soon_window(cycle_days, rule.reminder_lead_days, thresholds.days);
            let status = classify_remaining(remaining, window);
            (
                Some(due.format("%Y-%m-%d").to_string()),
                Some(remaining),
                Some(status),
            )
        }
        _ => match (rule.interval_days, rule.last_completed_date.as_deref()) {
            (Some(interval_days), Some(last_date_str)) => {
                let last_date = validate_iso_date(last_date_str)?;
                let delta = TimeDelta::try_days(interval_days).ok_or_else(|| {
                    OpenDiffError::Validation {
                        field: "interval_days",
                        message: "interval_days out of range".to_owned(),
                    }
                })?;
                let due = last_date.checked_add_signed(delta).ok_or_else(|| {
                    OpenDiffError::Validation {
                        field: "interval_days",
                        message: "date due calculation overflowed".to_owned(),
                    }
                })?;
                let remaining = (due - ref_date).num_days();
                let window = resolve_date_due_soon_window(
                    interval_days,
                    rule.reminder_lead_days,
                    thresholds.days,
                );
                let status = classify_remaining(remaining, window);
                (
                    Some(due.format("%Y-%m-%d").to_string()),
                    Some(remaining),
                    Some(status),
                )
            }
            _ => (None, None, None),
        },
    };

    let status = combine_statuses(odom_status, date_status);

    Ok(MaintenanceEvaluation {
        rule: rule.clone(),
        status,
        due_odometer,
        odometer_remaining,
        due_date,
        days_remaining,
    })
}

/// Returns the number of calendar days in `(year, month)` under the Gregorian calendar.
fn days_in_month(year: i32, month: u32) -> u32 {
    match month {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        2 => {
            if (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0) {
                29
            } else {
                28
            }
        }
        _ => 30,
    }
}

/// Pure, drift-free Gregorian calendar advancement: computes `anchor + steps * (value unit)`.
///
/// - `Days`: adds `steps * value` exact days.
/// - `Weeks`: adds `steps * value * 7` exact days.
/// - `Months`: adds `steps * value` calendar months while preserving `anchor.day()`, clamping to
///   the target month's last valid day (e.g. `Jan 31 + 1m = Feb 28`, `Jan 31 + 2m = Mar 31`).
/// - `Years`: adds `steps * value` calendar years while preserving `anchor.month()` / `anchor.day()`,
///   clamping `Feb 29 -> Feb 28` in non-leap years and returning to `Feb 29` in leap years.
pub fn add_calendar_interval_steps(
    anchor: NaiveDate,
    value: i64,
    unit: CalendarIntervalUnit,
    steps: i64,
) -> Result<NaiveDate> {
    if value <= 0 {
        return Err(OpenDiffError::Validation {
            field: "calendar_interval_value",
            message: "must be positive".to_owned(),
        });
    }
    if steps < 0 {
        return Err(OpenDiffError::Validation {
            field: "steps",
            message: "must be non-negative".to_owned(),
        });
    }
    if steps == 0 {
        return Ok(anchor);
    }

    let total = value
        .checked_mul(steps)
        .ok_or_else(|| OpenDiffError::Validation {
            field: "calendar_interval_value",
            message: "calendar recurrence step calculation overflowed".to_owned(),
        })?;

    match unit {
        CalendarIntervalUnit::Days => {
            let delta = TimeDelta::try_days(total).ok_or_else(|| OpenDiffError::Validation {
                field: "calendar_interval_value",
                message: "calendar days interval out of range".to_owned(),
            })?;
            anchor
                .checked_add_signed(delta)
                .ok_or_else(|| OpenDiffError::Validation {
                    field: "calendar_anchor_date",
                    message: "calendar due date calculation overflowed".to_owned(),
                })
        }
        CalendarIntervalUnit::Weeks => {
            let total_days = total
                .checked_mul(7)
                .ok_or_else(|| OpenDiffError::Validation {
                    field: "calendar_interval_value",
                    message: "calendar weeks interval overflowed".to_owned(),
                })?;
            let delta =
                TimeDelta::try_days(total_days).ok_or_else(|| OpenDiffError::Validation {
                    field: "calendar_interval_value",
                    message: "calendar weeks interval out of range".to_owned(),
                })?;
            anchor
                .checked_add_signed(delta)
                .ok_or_else(|| OpenDiffError::Validation {
                    field: "calendar_anchor_date",
                    message: "calendar due date calculation overflowed".to_owned(),
                })
        }
        CalendarIntervalUnit::Months => {
            let anchor_months = i64::from(anchor.year()) * 12 + i64::from(anchor.month() - 1);
            let target_months =
                anchor_months
                    .checked_add(total)
                    .ok_or_else(|| OpenDiffError::Validation {
                        field: "calendar_anchor_date",
                        message: "calendar months calculation overflowed".to_owned(),
                    })?;
            let target_year = i32::try_from(target_months.div_euclid(12)).map_err(|_| {
                OpenDiffError::Validation {
                    field: "calendar_anchor_date",
                    message: "calendar target year out of range".to_owned(),
                }
            })?;
            let target_month = u32::try_from(target_months.rem_euclid(12) + 1).map_err(|_| {
                OpenDiffError::Validation {
                    field: "calendar_anchor_date",
                    message: "calendar target month out of range".to_owned(),
                }
            })?;
            let clamped_day = anchor.day().min(days_in_month(target_year, target_month));
            NaiveDate::from_ymd_opt(target_year, target_month, clamped_day).ok_or_else(|| {
                OpenDiffError::Validation {
                    field: "calendar_anchor_date",
                    message: "computed calendar date is out of range".to_owned(),
                }
            })
        }
        CalendarIntervalUnit::Years => {
            let years_delta = i32::try_from(total).map_err(|_| OpenDiffError::Validation {
                field: "calendar_interval_value",
                message: "calendar years interval out of range".to_owned(),
            })?;
            let target_year = anchor.year().checked_add(years_delta).ok_or_else(|| {
                OpenDiffError::Validation {
                    field: "calendar_anchor_date",
                    message: "calendar target year overflowed".to_owned(),
                }
            })?;
            let target_month = anchor.month();
            let clamped_day = anchor.day().min(days_in_month(target_year, target_month));
            NaiveDate::from_ymd_opt(target_year, target_month, clamped_day).ok_or_else(|| {
                OpenDiffError::Validation {
                    field: "calendar_anchor_date",
                    message: "computed calendar date is out of range".to_owned(),
                }
            })
        }
    }
}

/// Computes `count` consecutive scheduled occurrences starting from `anchor_date` (`k = 0..count`).
pub fn preview_calendar_occurrences(
    anchor_date: &str,
    value: i64,
    unit: CalendarIntervalUnit,
    count: u32,
) -> Result<Vec<String>> {
    let anchor = validate_iso_date(anchor_date)?;
    if value <= 0 {
        return Err(OpenDiffError::Validation {
            field: "calendar_interval_value",
            message: "must be positive".to_owned(),
        });
    }
    let capped = count.min(24);
    let mut results = Vec::with_capacity(usize::try_from(capped).unwrap_or(0));
    for step in 0..i64::from(capped) {
        let next = add_calendar_interval_steps(anchor, value, unit, step)?;
        results.push(next.format("%Y-%m-%d").to_string());
    }
    Ok(results)
}

/// Advances a calendar-mode rule's `anchor_date` to the first scheduled occurrence
/// (`anchor + k * interval`, `k >= 1`) strictly after `max(anchor_date, completed_date)`.
///
/// Early completions advance to the next cycle (`k = 1`); late completions stay aligned
/// to the original calendar grid/weekday.
pub fn advance_calendar_anchor_on_completion(
    anchor_date: &str,
    value: i64,
    unit: CalendarIntervalUnit,
    completed_date: &str,
) -> Result<String> {
    let anchor = validate_iso_date(anchor_date)?;
    let completed = validate_iso_date(completed_date)?;
    if value <= 0 {
        return Err(OpenDiffError::Validation {
            field: "calendar_interval_value",
            message: "must be positive".to_owned(),
        });
    }

    let cutoff = anchor.max(completed);
    let mut k: i64 = match unit {
        CalendarIntervalUnit::Days => {
            let diff_days = (cutoff - anchor).num_days();
            (diff_days / value).saturating_add(1).max(1)
        }
        CalendarIntervalUnit::Weeks => {
            let step_days = value
                .checked_mul(7)
                .ok_or_else(|| OpenDiffError::Validation {
                    field: "calendar_interval_value",
                    message: "calendar weeks interval overflowed".to_owned(),
                })?;
            let diff_days = (cutoff - anchor).num_days();
            (diff_days / step_days).saturating_add(1).max(1)
        }
        CalendarIntervalUnit::Months => {
            let month_diff = i64::from(cutoff.year() - anchor.year()) * 12
                + (i64::from(cutoff.month()) - i64::from(anchor.month()));
            (month_diff / value).max(1)
        }
        CalendarIntervalUnit::Years => {
            let year_diff = i64::from(cutoff.year() - anchor.year());
            (year_diff / value).max(1)
        }
    };

    loop {
        let candidate = add_calendar_interval_steps(anchor, value, unit, k)?;
        if candidate > cutoff {
            return Ok(candidate.format("%Y-%m-%d").to_string());
        }
        k = k.checked_add(1).ok_or_else(|| OpenDiffError::Validation {
            field: "calendar_anchor_date",
            message: "calendar advancement step overflowed".to_owned(),
        })?;
    }
}

/// Computes the effective clamped notification/due-soon lead time in days for a rule's date schedule,
/// returning `None` if the rule has no time-based schedule.
pub fn effective_reminder_lead_days(
    rule: &MaintenanceRule,
    default_lead_days: i64,
) -> Result<Option<i64>> {
    let cycle_days = match (
        rule.calendar_interval_value,
        rule.calendar_interval_unit,
        rule.calendar_anchor_date.as_deref(),
    ) {
        (Some(val), Some(unit), Some(anchor_str)) => {
            let due = validate_iso_date(anchor_str)?;
            let next_due = add_calendar_interval_steps(due, val, unit, 1)?;
            Some((next_due - due).num_days().max(1))
        }
        _ => rule.interval_days,
    };

    Ok(cycle_days.map(|days| {
        resolve_date_due_soon_window(days, rule.reminder_lead_days, default_lead_days.max(0))
    }))
}

fn resolve_date_due_soon_window(
    cycle_days: i64,
    configured_lead_days: Option<i64>,
    default_lead_days: i64,
) -> i64 {
    match configured_lead_days {
        Some(0) => 0,
        Some(lead) if lead > 0 => {
            if cycle_days <= 1 {
                0
            } else {
                lead.min(cycle_days - 1)
            }
        }
        Some(_) => 0,
        None => effective_window(cycle_days, default_lead_days),
    }
}

fn effective_window(interval: i64, configured_window: i64) -> i64 {
    if configured_window == 0 || interval <= 0 {
        return 0;
    }
    configured_window.min((interval / 2).max(1))
}

fn classify_remaining(remaining: i64, due_soon_window: i64) -> DueStatus {
    if remaining <= 0 {
        DueStatus::Overdue
    } else if remaining <= due_soon_window {
        DueStatus::DueSoon
    } else {
        DueStatus::Ok
    }
}

fn combine_statuses(a: Option<DueStatus>, b: Option<DueStatus>) -> DueStatus {
    match (a, b) {
        (None, None) => DueStatus::Unknown,
        (Some(s), None) | (None, Some(s)) => s,
        (Some(s1), Some(s2)) => {
            if s1 == DueStatus::Overdue || s2 == DueStatus::Overdue {
                DueStatus::Overdue
            } else if s1 == DueStatus::DueSoon || s2 == DueStatus::DueSoon {
                DueStatus::DueSoon
            } else {
                DueStatus::Ok
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn base_rule() -> MaintenanceRule {
        MaintenanceRule {
            id: 1,
            vehicle_id: 1,
            name: "Oil Change".to_owned(),
            interval_odometer: Some(5000),
            interval_days: Some(180),
            last_completed_date: Some("2026-01-01".to_owned()),
            last_completed_odometer: Some(40_000),
            notes: None,
            notifications_enabled: true,
            countdown_display: crate::models::CountdownDisplay::Both,
            calendar_interval_value: None,
            calendar_interval_unit: None,
            calendar_anchor_date: None,
            reminder_lead_days: None,
        }
    }

    #[test]
    fn evaluates_ok_due_soon_and_overdue_odometer_thresholds() {
        let rule = base_rule();

        // 44_000 -> 1000 remaining (> 500), date 2026-03-01 (121 days remaining > 14) => Ok
        let ok = evaluate_maintenance_rule(&rule, Some(44_000), "2026-03-01").expect("eval ok");
        assert_eq!(ok.status, DueStatus::Ok);
        assert_eq!(ok.due_odometer, Some(45_000));
        assert_eq!(ok.odometer_remaining, Some(1000));
        assert_eq!(ok.due_date.as_deref(), Some("2026-06-30"));
        assert_eq!(ok.days_remaining, Some(121));

        // 44_500 -> exactly 500 remaining => DueSoon
        let boundary_soon =
            evaluate_maintenance_rule(&rule, Some(44_500), "2026-03-01").expect("eval due soon");
        assert_eq!(boundary_soon.status, DueStatus::DueSoon);
        assert_eq!(boundary_soon.odometer_remaining, Some(500));

        // 45_000 -> 0 remaining => Overdue
        let at_due =
            evaluate_maintenance_rule(&rule, Some(45_000), "2026-03-01").expect("eval at due");
        assert_eq!(at_due.status, DueStatus::Overdue);
        assert_eq!(at_due.odometer_remaining, Some(0));

        // 45_350 -> -350 remaining => Overdue
        let past_due =
            evaluate_maintenance_rule(&rule, Some(45_350), "2026-03-01").expect("eval past due");
        assert_eq!(past_due.status, DueStatus::Overdue);
        assert_eq!(past_due.odometer_remaining, Some(-350));
    }

    #[test]
    fn evaluates_date_thresholds_and_worst_case_combination() {
        let rule = base_rule();

        // Odometer is Ok (41_000 -> 4000 remaining), date is DueSoon (2026-06-20 -> 10 days remaining)
        let date_soon =
            evaluate_maintenance_rule(&rule, Some(41_000), "2026-06-20").expect("date due soon");
        assert_eq!(date_soon.status, DueStatus::DueSoon);
        assert_eq!(date_soon.days_remaining, Some(10));
        assert_eq!(date_soon.odometer_remaining, Some(4000));

        // Odometer is DueSoon (44_700 -> 300 remaining), date is Overdue (2026-07-05 -> -5 days)
        let date_overdue =
            evaluate_maintenance_rule(&rule, Some(44_700), "2026-07-05").expect("date overdue");
        assert_eq!(date_overdue.status, DueStatus::Overdue);
        assert_eq!(date_overdue.days_remaining, Some(-5));
    }

    #[test]
    fn returns_unknown_when_no_baseline_exists() {
        let no_baseline_rule = MaintenanceRule {
            id: 2,
            vehicle_id: 1,
            name: "Spark Plugs".to_owned(),
            interval_odometer: Some(60_000),
            interval_days: Some(365),
            last_completed_date: None,
            last_completed_odometer: None,
            notes: None,
            notifications_enabled: true,
            countdown_display: crate::models::CountdownDisplay::Both,
            calendar_interval_value: None,
            calendar_interval_unit: None,
            calendar_anchor_date: None,
            reminder_lead_days: None,
        };
        let eval = evaluate_maintenance_rule(&no_baseline_rule, Some(50_000), "2026-06-01")
            .expect("eval unknown");
        assert_eq!(eval.status, DueStatus::Unknown);
        assert_eq!(eval.due_odometer, None);
        assert_eq!(eval.odometer_remaining, None);
        assert_eq!(eval.due_date, None);
        assert_eq!(eval.days_remaining, None);

        // Rule has baseline odometer, but vehicle has no recorded odometer yet and no date interval
        let odom_only_rule = MaintenanceRule {
            id: 3,
            vehicle_id: 1,
            name: "Tire Rotation".to_owned(),
            interval_odometer: Some(7500),
            interval_days: None,
            last_completed_date: None,
            last_completed_odometer: Some(10_000),
            notes: None,
            notifications_enabled: true,
            countdown_display: crate::models::CountdownDisplay::Miles,
            calendar_interval_value: None,
            calendar_interval_unit: None,
            calendar_anchor_date: None,
            reminder_lead_days: None,
        };
        let eval_no_odom =
            evaluate_maintenance_rule(&odom_only_rule, None, "2026-06-01").expect("no curr odom");
        assert_eq!(eval_no_odom.status, DueStatus::Unknown);
    }

    #[test]
    fn rejects_invalid_reference_date_and_negative_inputs() {
        let rule = base_rule();
        assert!(matches!(
            evaluate_maintenance_rule(&rule, Some(42_000), "bad-date"),
            Err(OpenDiffError::InvalidDate { .. })
        ));
        assert!(matches!(
            evaluate_maintenance_rule(&rule, Some(-1), "2026-03-01"),
            Err(OpenDiffError::NegativeValue {
                field: "odometer",
                ..
            })
        ));
        assert!(matches!(
            evaluate_maintenance_rule_with_thresholds(
                &rule,
                Some(42_000),
                "2026-03-01",
                DueThresholds {
                    odometer_units: -5,
                    days: 14
                }
            ),
            Err(OpenDiffError::NegativeValue {
                field: "odometer_units",
                ..
            })
        ));
    }

    #[test]
    fn derives_highest_odometer_across_all_entry_sources() {
        let odom = vec![OdometerEntry {
            id: 1,
            vehicle_id: 1,
            date: "2026-01-01".to_owned(),
            odometer: 10_000,
            notes: None,
        }];
        let service = vec![ServiceRecord {
            id: 1,
            vehicle_id: 1,
            date: "2026-02-01".to_owned(),
            odometer: 12_500,
            description: "Oil".to_owned(),
            cost_cents: 5000,
            category: None,
            notes: None,
            kind: crate::models::ServiceKind::Service,
        }];
        let fuel = vec![
            FuelEntry {
                id: 1,
                vehicle_id: 1,
                date: "2026-02-10".to_owned(),
                odometer: Some(12_900),
                fuel_milliunits: 10_000,
                cost_cents: 3500,
                is_full_tank: true,
                missed_fill_up: false,
                notes: None,
            },
            FuelEntry {
                id: 2,
                vehicle_id: 1,
                date: "2026-02-11".to_owned(),
                odometer: None,
                fuel_milliunits: 9_500,
                cost_cents: 3300,
                is_full_tank: true,
                missed_fill_up: false,
                notes: None,
            },
        ];

        let mods_none = vec![Modification {
            id: 1,
            vehicle_id: 1,
            part_name: "Shift Knob".to_owned(),
            brand: None,
            category: "Interior".to_owned(),
            install_date: "2026-02-12".to_owned(),
            install_odometer: None,
            cost_cents: 5000,
            notes: None,
            maintenance_rule_id: None,
            created_at: "2026-02-12T00:00:00Z".to_owned(),
            updated_at: "2026-02-12T00:00:00Z".to_owned(),
        }];
        let mods_high = vec![Modification {
            id: 2,
            vehicle_id: 1,
            part_name: "Coilovers".to_owned(),
            brand: Some("Ohlins".to_owned()),
            category: "Suspension".to_owned(),
            install_date: "2026-02-15".to_owned(),
            install_odometer: Some(15_200),
            cost_cents: 250_000,
            notes: None,
            maintenance_rule_id: None,
            created_at: "2026-02-15T00:00:00Z".to_owned(),
            updated_at: "2026-02-15T00:00:00Z".to_owned(),
        }];

        assert_eq!(derive_current_odometer(&[], &[], &[], &[]), None);
        assert_eq!(
            derive_current_odometer(&odom, &service, &fuel, &mods_none),
            Some(12_900)
        );
        assert_eq!(
            derive_current_odometer(&odom, &service, &fuel, &mods_high),
            Some(15_200)
        );
    }

    #[test]
    fn calendar_biweekly_due_date_early_and_late_completion_preserve_weekday() {
        // 2026-05-04 is a Monday. Every 2 weeks -> 2026-05-18, 2026-06-01, 2026-06-15.
        let occurrences =
            preview_calendar_occurrences("2026-05-04", 2, CalendarIntervalUnit::Weeks, 4)
                .expect("preview");
        assert_eq!(
            occurrences,
            vec!["2026-05-04", "2026-05-18", "2026-06-01", "2026-06-15"]
        );

        let rule = MaintenanceRule {
            id: 10,
            vehicle_id: 1,
            name: "Wash & Inspect".to_owned(),
            interval_odometer: None,
            interval_days: None,
            last_completed_date: None,
            last_completed_odometer: None,
            notes: None,
            notifications_enabled: true,
            countdown_display: crate::models::CountdownDisplay::Days,
            calendar_interval_value: Some(2),
            calendar_interval_unit: Some(CalendarIntervalUnit::Weeks),
            calendar_anchor_date: Some("2026-05-04".to_owned()),
            reminder_lead_days: Some(3),
        };

        // 5 days before anchor -> Ok (lead = 3 days)
        let ok = evaluate_maintenance_rule(&rule, None, "2026-04-29").expect("eval ok");
        assert_eq!(ok.due_date.as_deref(), Some("2026-05-04"));
        assert_eq!(ok.days_remaining, Some(5));
        assert_eq!(ok.status, DueStatus::Ok);

        // 3 days before anchor -> DueSoon
        let soon = evaluate_maintenance_rule(&rule, None, "2026-05-01").expect("eval soon");
        assert_eq!(soon.days_remaining, Some(3));
        assert_eq!(soon.status, DueStatus::DueSoon);

        // Early completion (2026-05-02) advances past 2026-05-04 to 2026-05-18
        let after_early = advance_calendar_anchor_on_completion(
            "2026-05-04",
            2,
            CalendarIntervalUnit::Weeks,
            "2026-05-02",
        )
        .expect("early completion");
        assert_eq!(after_early, "2026-05-18");

        // On-time completion (2026-05-04) advances to 2026-05-18
        let after_ontime = advance_calendar_anchor_on_completion(
            "2026-05-04",
            2,
            CalendarIntervalUnit::Weeks,
            "2026-05-04",
        )
        .expect("on-time completion");
        assert_eq!(after_ontime, "2026-05-18");

        // Late completion (2026-05-20, Wednesday after second Monday) aligns to Monday 2026-06-01
        let after_late = advance_calendar_anchor_on_completion(
            "2026-05-04",
            2,
            CalendarIntervalUnit::Weeks,
            "2026-05-20",
        )
        .expect("late completion");
        assert_eq!(after_late, "2026-06-01");
        let parsed = validate_iso_date(&after_late).expect("valid iso");
        assert_eq!(parsed.weekday(), chrono::Weekday::Mon);
    }

    #[test]
    fn calendar_yearly_jan_1_across_leap_year_has_zero_drift() {
        let occurrences =
            preview_calendar_occurrences("2024-01-01", 1, CalendarIntervalUnit::Years, 4)
                .expect("preview yearly");
        assert_eq!(
            occurrences,
            vec!["2024-01-01", "2025-01-01", "2026-01-01", "2027-01-01"]
        );

        let next = advance_calendar_anchor_on_completion(
            "2024-01-01",
            1,
            CalendarIntervalUnit::Years,
            "2024-01-01",
        )
        .expect("advance across leap year");
        assert_eq!(next, "2025-01-01");
    }

    #[test]
    fn calendar_month_end_and_leap_day_clamping_preserve_anchor_day() {
        // Jan 31 -> Feb 28 -> Mar 31 -> Apr 30
        let jan31 = validate_iso_date("2026-01-31").expect("jan31");
        assert_eq!(
            add_calendar_interval_steps(jan31, 1, CalendarIntervalUnit::Months, 1)
                .expect("feb")
                .format("%Y-%m-%d")
                .to_string(),
            "2026-02-28"
        );
        assert_eq!(
            add_calendar_interval_steps(jan31, 1, CalendarIntervalUnit::Months, 2)
                .expect("mar")
                .format("%Y-%m-%d")
                .to_string(),
            "2026-03-31"
        );
        assert_eq!(
            add_calendar_interval_steps(jan31, 1, CalendarIntervalUnit::Months, 3)
                .expect("apr")
                .format("%Y-%m-%d")
                .to_string(),
            "2026-04-30"
        );

        // Late completion of Jan 31 rule on Mar 5 snaps to Mar 31
        let late_mar = advance_calendar_anchor_on_completion(
            "2026-01-31",
            1,
            CalendarIntervalUnit::Months,
            "2026-03-05",
        )
        .expect("late mar");
        assert_eq!(late_mar, "2026-03-31");

        // Feb 29 (leap year) -> Feb 28 (non-leap) -> Feb 29 (next leap year)
        let feb29 = validate_iso_date("2024-02-29").expect("feb29");
        assert_eq!(
            add_calendar_interval_steps(feb29, 1, CalendarIntervalUnit::Years, 1)
                .expect("2025")
                .format("%Y-%m-%d")
                .to_string(),
            "2025-02-28"
        );
        assert_eq!(
            add_calendar_interval_steps(feb29, 1, CalendarIntervalUnit::Years, 4)
                .expect("2028")
                .format("%Y-%m-%d")
                .to_string(),
            "2028-02-29"
        );
    }

    #[test]
    fn reminder_lead_days_clamps_safely_for_short_cycles_and_zero_lead() {
        let mut daily_rule = base_rule();
        daily_rule.interval_odometer = None;
        daily_rule.interval_days = None;
        daily_rule.calendar_interval_value = Some(1);
        daily_rule.calendar_interval_unit = Some(CalendarIntervalUnit::Days);
        daily_rule.calendar_anchor_date = Some("2026-05-10".to_owned());
        daily_rule.reminder_lead_days = Some(14);
        assert_eq!(
            effective_reminder_lead_days(&daily_rule, DEFAULT_DUE_SOON_DAYS).expect("daily clamp"),
            Some(0)
        );

        let mut weekly_rule = daily_rule.clone();
        weekly_rule.calendar_interval_unit = Some(CalendarIntervalUnit::Weeks);
        weekly_rule.reminder_lead_days = Some(14);
        assert_eq!(
            effective_reminder_lead_days(&weekly_rule, DEFAULT_DUE_SOON_DAYS)
                .expect("weekly clamp"),
            Some(6)
        );

        weekly_rule.reminder_lead_days = Some(0);
        let on_due_only =
            evaluate_maintenance_rule(&weekly_rule, None, "2026-05-09").expect("eval 1 day before");
        assert_eq!(on_due_only.status, DueStatus::Ok);
        let at_due =
            evaluate_maintenance_rule(&weekly_rule, None, "2026-05-10").expect("eval due day");
        assert_eq!(at_due.status, DueStatus::Overdue);
    }
}
