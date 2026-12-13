use chrono::{Local, TimeDelta};
use serde::{Deserialize, Serialize};

use crate::error::{OpenDiffError, Result};
use crate::models::{
    FuelEntry, MaintenanceRule, Modification, OdometerEntry, ServiceRecord, validate_iso_date,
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

    let (due_date, days_remaining, date_status) =
        match (rule.interval_days, rule.last_completed_date.as_deref()) {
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
                let window = effective_window(interval_days, thresholds.days);
                let status = classify_remaining(remaining, window);
                (
                    Some(due.format("%Y-%m-%d").to_string()),
                    Some(remaining),
                    Some(status),
                )
            }
            _ => (None, None, None),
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
}
