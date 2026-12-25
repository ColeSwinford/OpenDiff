use chrono::NaiveDate;
use serde::{Deserialize, Serialize};

use crate::error::{OpenDiffError, Result};
use crate::fuel::FuelEconomyStats;
use crate::maintenance::MaintenanceStatus;

const MIN_VEHICLE_YEAR: i32 = 1886;
const MAX_VEHICLE_YEAR: i32 = 2100;

pub const DEFAULT_VEHICLE_ICON: &str = "sedan";
pub const DEFAULT_VEHICLE_COLOR_HEX: &str = "#1C1C1E";

fn default_vehicle_icon() -> String {
    DEFAULT_VEHICLE_ICON.to_owned()
}

fn default_vehicle_color_hex() -> String {
    DEFAULT_VEHICLE_COLOR_HEX.to_owned()
}

fn default_true() -> bool {
    true
}

/// Validates and normalizes a `#RRGGBB` hexadecimal color string (returned uppercase).
pub fn normalize_color_hex(value: &str) -> Result<String> {
    let trimmed = value.trim();
    let bytes = trimmed.as_bytes();
    let valid =
        bytes.len() == 7 && bytes[0] == b'#' && bytes[1..].iter().all(u8::is_ascii_hexdigit);
    if !valid {
        return Err(OpenDiffError::Validation {
            field: "color_hex",
            message: "must be a #RRGGBB hex color".to_owned(),
        });
    }
    Ok(trimmed.to_ascii_uppercase())
}

/// Validates an ISO-8601 `YYYY-MM-DD` date string strictly.
pub fn validate_iso_date(value: &str) -> Result<NaiveDate> {
    let bytes = value.as_bytes();
    let valid_shape = bytes.len() == 10
        && bytes[4] == b'-'
        && bytes[7] == b'-'
        && bytes[..4].iter().all(u8::is_ascii_digit)
        && bytes[5..7].iter().all(u8::is_ascii_digit)
        && bytes[8..10].iter().all(u8::is_ascii_digit);

    if !valid_shape {
        return Err(OpenDiffError::InvalidDate {
            value: value.to_owned(),
        });
    }

    NaiveDate::parse_from_str(value, "%Y-%m-%d").map_err(|_| OpenDiffError::InvalidDate {
        value: value.to_owned(),
    })
}

fn validate_non_negative(field: &'static str, value: i64) -> Result<()> {
    if value < 0 {
        return Err(OpenDiffError::NegativeValue { field, value });
    }
    Ok(())
}

fn validate_positive(field: &'static str, value: i64) -> Result<()> {
    if value < 0 {
        return Err(OpenDiffError::NegativeValue { field, value });
    }
    if value == 0 {
        return Err(OpenDiffError::Validation {
            field,
            message: "must be greater than zero".to_owned(),
        });
    }
    Ok(())
}

fn validate_non_empty(field: &'static str, value: &str) -> Result<()> {
    if value.trim().is_empty() {
        return Err(OpenDiffError::Validation {
            field,
            message: "must not be empty".to_owned(),
        });
    }
    Ok(())
}

fn validate_vehicle_fields(
    year: Option<i32>,
    make: &str,
    model: &str,
    icon: &str,
    color_hex: &str,
) -> Result<()> {
    if let Some(y) = year
        && !(MIN_VEHICLE_YEAR..=MAX_VEHICLE_YEAR).contains(&y)
    {
        return Err(OpenDiffError::Validation {
            field: "year",
            message: format!("must be between {MIN_VEHICLE_YEAR} and {MAX_VEHICLE_YEAR}"),
        });
    }
    validate_non_empty("make", make)?;
    validate_non_empty("model", model)?;
    validate_non_empty("icon", icon)?;
    normalize_color_hex(color_hex)?;
    Ok(())
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Vehicle {
    pub id: i64,
    pub year: Option<i32>,
    pub make: String,
    pub model: String,
    pub license_plate: Option<String>,
    pub vin: Option<String>,
    pub notes: Option<String>,
    #[serde(default = "default_vehicle_icon")]
    pub icon: String,
    #[serde(default = "default_vehicle_color_hex")]
    pub color_hex: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NewVehicle {
    pub year: Option<i32>,
    pub make: String,
    pub model: String,
    pub license_plate: Option<String>,
    pub vin: Option<String>,
    pub notes: Option<String>,
    #[serde(default = "default_vehicle_icon")]
    pub icon: String,
    #[serde(default = "default_vehicle_color_hex")]
    pub color_hex: String,
}

impl NewVehicle {
    pub fn validate(&self) -> Result<()> {
        validate_vehicle_fields(
            self.year,
            &self.make,
            &self.model,
            &self.icon,
            &self.color_hex,
        )
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UpdateVehicle {
    pub year: Option<i32>,
    pub make: String,
    pub model: String,
    pub license_plate: Option<String>,
    pub vin: Option<String>,
    pub notes: Option<String>,
    #[serde(default = "default_vehicle_icon")]
    pub icon: String,
    #[serde(default = "default_vehicle_color_hex")]
    pub color_hex: String,
}

impl UpdateVehicle {
    pub fn validate(&self) -> Result<()> {
        validate_vehicle_fields(
            self.year,
            &self.make,
            &self.model,
            &self.icon,
            &self.color_hex,
        )
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ServiceKind {
    #[default]
    Service,
    Repair,
}

impl ServiceKind {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Service => "service",
            Self::Repair => "repair",
        }
    }

    pub fn parse(value: &str) -> Result<Self> {
        match value.trim().to_ascii_lowercase().as_str() {
            "service" => Ok(Self::Service),
            "repair" | "repairs" => Ok(Self::Repair),
            _ => Err(OpenDiffError::Validation {
                field: "kind",
                message: "must be 'service' or 'repair'".to_owned(),
            }),
        }
    }
}

impl std::str::FromStr for ServiceKind {
    type Err = OpenDiffError;

    fn from_str(s: &str) -> Result<Self> {
        Self::parse(s)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ServiceRecord {
    pub id: i64,
    pub vehicle_id: i64,
    pub date: String,
    pub odometer: i64,
    pub description: String,
    pub cost_cents: i64,
    pub category: Option<String>,
    pub notes: Option<String>,
    #[serde(default)]
    pub kind: ServiceKind,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NewServiceRecord {
    pub vehicle_id: i64,
    pub date: String,
    pub odometer: i64,
    pub description: String,
    pub cost_cents: i64,
    pub category: Option<String>,
    pub notes: Option<String>,
    #[serde(default)]
    pub kind: ServiceKind,
}

impl NewServiceRecord {
    pub fn validate(&self) -> Result<()> {
        validate_iso_date(&self.date)?;
        validate_non_negative("odometer", self.odometer)?;
        validate_non_empty("description", &self.description)?;
        validate_non_negative("cost_cents", self.cost_cents)?;
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UpdateServiceRecord {
    pub date: String,
    pub odometer: i64,
    pub description: String,
    pub cost_cents: i64,
    pub category: Option<String>,
    pub notes: Option<String>,
    #[serde(default)]
    pub kind: ServiceKind,
}

impl UpdateServiceRecord {
    pub fn validate(&self) -> Result<()> {
        validate_iso_date(&self.date)?;
        validate_non_negative("odometer", self.odometer)?;
        validate_non_empty("description", &self.description)?;
        validate_non_negative("cost_cents", self.cost_cents)?;
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct OdometerEntry {
    pub id: i64,
    pub vehicle_id: i64,
    pub date: String,
    pub odometer: i64,
    pub notes: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NewOdometerEntry {
    pub vehicle_id: i64,
    pub date: String,
    pub odometer: i64,
    pub notes: Option<String>,
}

impl NewOdometerEntry {
    pub fn validate(&self) -> Result<()> {
        validate_iso_date(&self.date)?;
        validate_non_negative("odometer", self.odometer)?;
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UpdateOdometerEntry {
    pub date: String,
    pub odometer: i64,
    pub notes: Option<String>,
}

impl UpdateOdometerEntry {
    pub fn validate(&self) -> Result<()> {
        validate_iso_date(&self.date)?;
        validate_non_negative("odometer", self.odometer)?;
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FuelEntry {
    pub id: i64,
    pub vehicle_id: i64,
    pub date: String,
    pub odometer: Option<i64>,
    pub fuel_milliunits: i64,
    pub cost_cents: i64,
    pub is_full_tank: bool,
    pub missed_fill_up: bool,
    pub notes: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NewFuelEntry {
    pub vehicle_id: i64,
    pub date: String,
    pub odometer: Option<i64>,
    pub fuel_milliunits: i64,
    pub cost_cents: i64,
    pub is_full_tank: bool,
    pub missed_fill_up: bool,
    pub notes: Option<String>,
}

impl NewFuelEntry {
    pub fn validate(&self) -> Result<()> {
        validate_iso_date(&self.date)?;
        if let Some(odom) = self.odometer {
            validate_non_negative("odometer", odom)?;
        }
        validate_non_negative("fuel_milliunits", self.fuel_milliunits)?;
        validate_non_negative("cost_cents", self.cost_cents)?;
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UpdateFuelEntry {
    pub date: String,
    pub odometer: Option<i64>,
    pub fuel_milliunits: i64,
    pub cost_cents: i64,
    pub is_full_tank: bool,
    pub missed_fill_up: bool,
    pub notes: Option<String>,
}

impl UpdateFuelEntry {
    pub fn validate(&self) -> Result<()> {
        validate_iso_date(&self.date)?;
        if let Some(odom) = self.odometer {
            validate_non_negative("odometer", odom)?;
        }
        validate_non_negative("fuel_milliunits", self.fuel_milliunits)?;
        validate_non_negative("cost_cents", self.cost_cents)?;
        Ok(())
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CountdownDisplay {
    #[default]
    Both,
    Miles,
    Days,
}

impl CountdownDisplay {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Both => "both",
            Self::Miles => "miles",
            Self::Days => "days",
        }
    }

    pub fn parse(value: &str) -> Result<Self> {
        match value.trim().to_ascii_lowercase().as_str() {
            "both" => Ok(Self::Both),
            "miles" => Ok(Self::Miles),
            "days" => Ok(Self::Days),
            _ => Err(OpenDiffError::Validation {
                field: "countdown_display",
                message: "must be 'both', 'miles', or 'days'".to_owned(),
            }),
        }
    }
}

impl std::str::FromStr for CountdownDisplay {
    type Err = OpenDiffError;

    fn from_str(s: &str) -> Result<Self> {
        Self::parse(s)
    }
}

pub const ALLOWED_REMINDER_LEAD_DAYS: [i64; 6] = [0, 1, 3, 7, 14, 30];

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CalendarIntervalUnit {
    Days,
    Weeks,
    Months,
    Years,
}

impl CalendarIntervalUnit {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Days => "days",
            Self::Weeks => "weeks",
            Self::Months => "months",
            Self::Years => "years",
        }
    }

    pub fn parse(value: &str) -> Result<Self> {
        match value.trim().to_ascii_lowercase().as_str() {
            "day" | "days" => Ok(Self::Days),
            "week" | "weeks" => Ok(Self::Weeks),
            "month" | "months" => Ok(Self::Months),
            "year" | "years" => Ok(Self::Years),
            _ => Err(OpenDiffError::Validation {
                field: "calendar_interval_unit",
                message: "must be 'days', 'weeks', 'months', or 'years'".to_owned(),
            }),
        }
    }
}

impl std::str::FromStr for CalendarIntervalUnit {
    type Err = OpenDiffError;

    fn from_str(s: &str) -> Result<Self> {
        Self::parse(s)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MaintenanceRule {
    pub id: i64,
    pub vehicle_id: i64,
    pub name: String,
    pub interval_odometer: Option<i64>,
    pub interval_days: Option<i64>,
    pub last_completed_date: Option<String>,
    pub last_completed_odometer: Option<i64>,
    pub notes: Option<String>,
    #[serde(default = "default_true")]
    pub notifications_enabled: bool,
    #[serde(default)]
    pub countdown_display: CountdownDisplay,
    #[serde(default)]
    pub calendar_interval_value: Option<i64>,
    #[serde(default)]
    pub calendar_interval_unit: Option<CalendarIntervalUnit>,
    #[serde(default)]
    pub calendar_anchor_date: Option<String>,
    #[serde(default)]
    pub reminder_lead_days: Option<i64>,
}

impl MaintenanceRule {
    pub fn has_calendar_schedule(&self) -> bool {
        self.calendar_interval_value.is_some()
            && self.calendar_interval_unit.is_some()
            && self.calendar_anchor_date.is_some()
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NewMaintenanceRule {
    pub vehicle_id: i64,
    pub name: String,
    pub interval_odometer: Option<i64>,
    pub interval_days: Option<i64>,
    pub last_completed_date: Option<String>,
    pub last_completed_odometer: Option<i64>,
    pub notes: Option<String>,
    #[serde(default = "default_true")]
    pub notifications_enabled: bool,
    #[serde(default)]
    pub countdown_display: CountdownDisplay,
    #[serde(default)]
    pub calendar_interval_value: Option<i64>,
    #[serde(default)]
    pub calendar_interval_unit: Option<CalendarIntervalUnit>,
    #[serde(default)]
    pub calendar_anchor_date: Option<String>,
    #[serde(default)]
    pub reminder_lead_days: Option<i64>,
}

impl NewMaintenanceRule {
    pub fn validate(&self) -> Result<()> {
        validate_maintenance_rule_fields(
            &self.name,
            self.interval_odometer,
            self.interval_days,
            self.last_completed_date.as_deref(),
            self.last_completed_odometer,
            self.calendar_interval_value,
            self.calendar_interval_unit,
            self.calendar_anchor_date.as_deref(),
            self.reminder_lead_days,
        )
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UpdateMaintenanceRule {
    pub name: String,
    pub interval_odometer: Option<i64>,
    pub interval_days: Option<i64>,
    pub last_completed_date: Option<String>,
    pub last_completed_odometer: Option<i64>,
    pub notes: Option<String>,
    #[serde(default = "default_true")]
    pub notifications_enabled: bool,
    #[serde(default)]
    pub countdown_display: CountdownDisplay,
    #[serde(default)]
    pub calendar_interval_value: Option<i64>,
    #[serde(default)]
    pub calendar_interval_unit: Option<CalendarIntervalUnit>,
    #[serde(default)]
    pub calendar_anchor_date: Option<String>,
    #[serde(default)]
    pub reminder_lead_days: Option<i64>,
}

impl UpdateMaintenanceRule {
    pub fn validate(&self) -> Result<()> {
        validate_maintenance_rule_fields(
            &self.name,
            self.interval_odometer,
            self.interval_days,
            self.last_completed_date.as_deref(),
            self.last_completed_odometer,
            self.calendar_interval_value,
            self.calendar_interval_unit,
            self.calendar_anchor_date.as_deref(),
            self.reminder_lead_days,
        )
    }
}

#[allow(clippy::too_many_arguments)]
fn validate_maintenance_rule_fields(
    name: &str,
    interval_odometer: Option<i64>,
    interval_days: Option<i64>,
    last_completed_date: Option<&str>,
    last_completed_odometer: Option<i64>,
    calendar_interval_value: Option<i64>,
    calendar_interval_unit: Option<CalendarIntervalUnit>,
    calendar_anchor_date: Option<&str>,
    reminder_lead_days: Option<i64>,
) -> Result<()> {
    validate_non_empty("name", name)?;
    let has_calendar_schedule = match (
        calendar_interval_value,
        calendar_interval_unit,
        calendar_anchor_date,
    ) {
        (None, None, None) => false,
        (Some(val), Some(_unit), Some(anchor)) => {
            validate_positive("calendar_interval_value", val)?;
            validate_iso_date(anchor)?;
            true
        }
        _ => {
            return Err(OpenDiffError::Validation {
                field: "calendar_anchor_date",
                message: "calendar_interval_value, calendar_interval_unit, and calendar_anchor_date must all be set together".to_owned(),
            });
        }
    };

    if interval_days.is_some() && has_calendar_schedule {
        return Err(OpenDiffError::Validation {
            field: "calendar_interval_value",
            message: "cannot combine rolling interval_days with a calendar recurrence schedule"
                .to_owned(),
        });
    }

    if interval_odometer.is_none() && interval_days.is_none() && !has_calendar_schedule {
        return Err(OpenDiffError::Validation {
            field: "interval_odometer",
            message:
                "at least one of interval_odometer, interval_days, or calendar schedule must be set"
                    .to_owned(),
        });
    }
    if let Some(odom) = interval_odometer {
        validate_positive("interval_odometer", odom)?;
    }
    if let Some(days) = interval_days {
        validate_positive("interval_days", days)?;
    }
    if let Some(date) = last_completed_date {
        validate_iso_date(date)?;
    }
    if let Some(last_odom) = last_completed_odometer {
        validate_non_negative("last_completed_odometer", last_odom)?;
    }
    if let Some(lead_days) = reminder_lead_days
        && !ALLOWED_REMINDER_LEAD_DAYS.contains(&lead_days)
    {
        return Err(OpenDiffError::Validation {
            field: "reminder_lead_days",
            message: "must be one of 0, 1, 3, 7, 14, or 30".to_owned(),
        });
    }
    Ok(())
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Modification {
    pub id: i64,
    pub vehicle_id: i64,
    pub part_name: String,
    pub brand: Option<String>,
    pub category: String,
    pub install_date: String,
    pub install_odometer: Option<i64>,
    pub cost_cents: i64,
    pub notes: Option<String>,
    #[serde(default)]
    pub maintenance_rule_id: Option<i64>,
    pub created_at: String,
    pub updated_at: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NewModification {
    pub vehicle_id: i64,
    pub part_name: String,
    pub brand: Option<String>,
    pub category: String,
    pub install_date: String,
    pub install_odometer: Option<i64>,
    pub cost_cents: i64,
    pub notes: Option<String>,
    #[serde(default)]
    pub maintenance_rule_id: Option<i64>,
}

impl NewModification {
    pub fn validate(&self) -> Result<()> {
        validate_modification_fields(
            &self.part_name,
            &self.category,
            &self.install_date,
            self.install_odometer,
            self.cost_cents,
        )
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UpdateModification {
    pub part_name: String,
    pub brand: Option<String>,
    pub category: String,
    pub install_date: String,
    pub install_odometer: Option<i64>,
    pub cost_cents: i64,
    pub notes: Option<String>,
    #[serde(default)]
    pub maintenance_rule_id: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NewLinkedMaintenanceRule {
    pub service_type: Option<String>,
    pub interval_miles: Option<i64>,
    pub interval_months: Option<i32>,
    pub notes: Option<String>,
    #[serde(default)]
    pub countdown_display: CountdownDisplay,
}

impl NewLinkedMaintenanceRule {
    pub fn validate(&self) -> Result<()> {
        if self.interval_miles.is_none() && self.interval_months.is_none() {
            return Err(OpenDiffError::Validation {
                field: "interval_miles",
                message: "at least one of interval_miles or interval_months must be set".to_owned(),
            });
        }
        if let Some(miles) = self.interval_miles {
            validate_positive("interval_miles", miles)?;
        }
        if let Some(months) = self.interval_months {
            let months_i64 = i64::from(months);
            validate_positive("interval_months", months_i64)?;
            if months_i64.checked_mul(30).is_none() {
                return Err(OpenDiffError::Validation {
                    field: "interval_months",
                    message: "interval_months overflowed".to_owned(),
                });
            }
        }
        Ok(())
    }
}

impl UpdateModification {
    pub fn validate(&self) -> Result<()> {
        validate_modification_fields(
            &self.part_name,
            &self.category,
            &self.install_date,
            self.install_odometer,
            self.cost_cents,
        )
    }
}

fn validate_modification_fields(
    part_name: &str,
    category: &str,
    install_date: &str,
    install_odometer: Option<i64>,
    cost_cents: i64,
) -> Result<()> {
    validate_non_empty("part_name", part_name)?;
    validate_non_empty("category", category)?;
    validate_iso_date(install_date)?;
    if let Some(odom) = install_odometer {
        validate_non_negative("install_odometer", odom)?;
    }
    validate_non_negative("cost_cents", cost_cents)?;
    Ok(())
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BuildCategoryCost {
    pub category: String,
    pub total_cost_cents: i64,
    pub mod_count: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BuildCostSummary {
    pub total_cost_cents: i64,
    pub mod_count: usize,
    pub by_category: Vec<BuildCategoryCost>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VehicleDashboardSnapshot {
    pub vehicle: Vehicle,
    pub current_odometer: Option<i64>,
    pub maintenance_statuses: Vec<MaintenanceStatus>,
    pub fuel_stats: FuelEconomyStats,
    pub fuel_entries: Vec<FuelEntry>,
    pub service_records: Vec<ServiceRecord>,
    pub odometer_entries: Vec<OdometerEntry>,
    pub modifications: Vec<Modification>,
    pub build_cost_summary: BuildCostSummary,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AppBootstrapSnapshot {
    pub vehicles: Vec<Vehicle>,
    pub active_snapshot: Option<VehicleDashboardSnapshot>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct OcrTextBlock {
    pub text: String,
    pub x_milli: i32,
    pub y_milli: i32,
    pub width_milli: i32,
    pub height_milli: i32,
    pub confidence_milli: i32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ParsedFuelReceipt {
    pub total_cost_cents: Option<i64>,
    pub volume_milliunits: Option<i64>,
    pub unit_price_milliunits: Option<i64>,
    pub odometer: Option<i64>,
    pub date: Option<String>,
    pub math_consistent: Option<bool>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn valid_iso_dates_succeed() {
        assert!(validate_iso_date("2024-02-29").is_ok());
        assert!(validate_iso_date("2026-12-01").is_ok());
        assert!(validate_iso_date("1999-01-05").is_ok());
    }

    #[test]
    fn invalid_iso_dates_fail() {
        for bad in [
            "",
            "2024-2-9",
            "2023-02-29",
            "2024-13-01",
            "2024-00-10",
            "2024/01/01",
            "2024-01-01T00:00:00Z",
            "abcd-ef-gh",
        ] {
            let err = validate_iso_date(bad).expect_err("date should fail validation");
            assert!(matches!(err, OpenDiffError::InvalidDate { .. }));
        }
    }

    #[test]
    fn vehicle_validation_accepts_none_and_valid_years_and_rejects_bad_inputs() {
        let omitted_year = NewVehicle {
            year: None,
            make: "Honda".to_owned(),
            model: "HRX217".to_owned(),
            license_plate: None,
            vin: None,
            notes: Some("Lawn mower".to_owned()),
            icon: "push_mower".to_owned(),
            color_hex: "#dc2626".to_owned(),
        };
        assert!(omitted_year.validate().is_ok());
        assert_eq!(
            normalize_color_hex(&omitted_year.color_hex).expect("valid hex"),
            "#DC2626"
        );

        let valid_year = UpdateVehicle {
            year: Some(2024),
            make: "Honda".to_owned(),
            model: "Civic".to_owned(),
            license_plate: None,
            vin: None,
            notes: None,
            icon: "🚜".to_owned(),
            color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
        };
        assert!(valid_year.validate().is_ok());

        let bad_low_year = NewVehicle {
            year: Some(1800),
            make: "Honda".to_owned(),
            model: "Civic".to_owned(),
            license_plate: None,
            vin: None,
            notes: None,
            icon: DEFAULT_VEHICLE_ICON.to_owned(),
            color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
        };
        assert!(matches!(
            bad_low_year.validate(),
            Err(OpenDiffError::Validation { field: "year", .. })
        ));

        let bad_high_year = UpdateVehicle {
            year: Some(2101),
            make: "Honda".to_owned(),
            model: "Civic".to_owned(),
            license_plate: None,
            vin: None,
            notes: None,
            icon: DEFAULT_VEHICLE_ICON.to_owned(),
            color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
        };
        assert!(matches!(
            bad_high_year.validate(),
            Err(OpenDiffError::Validation { field: "year", .. })
        ));

        let blank_make = NewVehicle {
            year: Some(2020),
            make: "   ".to_owned(),
            model: "Civic".to_owned(),
            license_plate: None,
            vin: None,
            notes: None,
            icon: DEFAULT_VEHICLE_ICON.to_owned(),
            color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
        };
        assert!(matches!(
            blank_make.validate(),
            Err(OpenDiffError::Validation { field: "make", .. })
        ));

        let blank_model = UpdateVehicle {
            year: None,
            make: "Honda".to_owned(),
            model: "".to_owned(),
            license_plate: None,
            vin: None,
            notes: None,
            icon: DEFAULT_VEHICLE_ICON.to_owned(),
            color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
        };
        assert!(matches!(
            blank_model.validate(),
            Err(OpenDiffError::Validation { field: "model", .. })
        ));

        let blank_icon = NewVehicle {
            year: Some(2021),
            make: "Subaru".to_owned(),
            model: "Outback".to_owned(),
            license_plate: None,
            vin: None,
            notes: None,
            icon: "   ".to_owned(),
            color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
        };
        assert!(matches!(
            blank_icon.validate(),
            Err(OpenDiffError::Validation { field: "icon", .. })
        ));

        for bad_hex in ["", "1C1C1E", "#123", "#12345G", "red"] {
            let bad_color = UpdateVehicle {
                year: Some(2021),
                make: "Subaru".to_owned(),
                model: "Outback".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: DEFAULT_VEHICLE_ICON.to_owned(),
                color_hex: bad_hex.to_owned(),
            };
            assert!(matches!(
                bad_color.validate(),
                Err(OpenDiffError::Validation {
                    field: "color_hex",
                    ..
                })
            ));
        }
    }

    #[test]
    fn v4_vehicle_json_deserializes_with_default_appearance() {
        let legacy_json = r#"{
            "id": 7,
            "year": 2019,
            "make": "Toyota",
            "model": "Tacoma",
            "license_plate": null,
            "vin": null,
            "notes": null
        }"#;
        let vehicle: Vehicle =
            serde_json::from_str(legacy_json).expect("deserialize legacy vehicle");
        assert_eq!(vehicle.icon, DEFAULT_VEHICLE_ICON);
        assert_eq!(vehicle.color_hex, DEFAULT_VEHICLE_COLOR_HEX);
    }

    #[test]
    fn pre_v6_maintenance_rule_json_deserializes_with_notifications_enabled_true() {
        let legacy_rule_json = r#"{
            "id": 11,
            "vehicle_id": 2,
            "name": "Engine Oil",
            "interval_odometer": 5000,
            "interval_days": 180,
            "last_completed_date": "2026-01-01",
            "last_completed_odometer": 40000,
            "notes": null
        }"#;
        let rule: MaintenanceRule =
            serde_json::from_str(legacy_rule_json).expect("deserialize pre-v6 rule");
        assert!(rule.notifications_enabled);
        assert_eq!(rule.countdown_display, CountdownDisplay::Both);
    }

    #[test]
    fn countdown_display_parses_serializes_and_defaults_legacy_json() {
        assert_eq!(
            CountdownDisplay::parse("both").expect("both"),
            CountdownDisplay::Both
        );
        assert_eq!(
            CountdownDisplay::parse("MILES").expect("miles"),
            CountdownDisplay::Miles
        );
        assert_eq!(
            CountdownDisplay::parse(" days ").expect("days"),
            CountdownDisplay::Days
        );
        assert!(CountdownDisplay::parse("hours").is_err());

        assert_eq!(
            serde_json::to_string(&CountdownDisplay::Both).expect("serialize both"),
            "\"both\""
        );
        assert_eq!(
            serde_json::to_string(&CountdownDisplay::Miles).expect("serialize miles"),
            "\"miles\""
        );
        assert_eq!(
            serde_json::to_string(&CountdownDisplay::Days).expect("serialize days"),
            "\"days\""
        );

        let pre_v8_json = r#"{
            "id": 15,
            "vehicle_id": 3,
            "name": "Tire Rotation",
            "interval_odometer": 6000,
            "interval_days": 180,
            "last_completed_date": "2026-01-15",
            "last_completed_odometer": 12000,
            "notes": null,
            "notifications_enabled": false
        }"#;
        let rule: MaintenanceRule =
            serde_json::from_str(pre_v8_json).expect("deserialize pre-v8 rule");
        assert!(!rule.notifications_enabled);
        assert_eq!(rule.countdown_display, CountdownDisplay::Both);
    }

    #[test]
    fn service_record_validation_rejects_negative_blank_and_bad_date() {
        let neg_cost = NewServiceRecord {
            vehicle_id: 1,
            date: "2026-01-15".to_owned(),
            odometer: 50_000,
            description: "Oil change".to_owned(),
            cost_cents: -1,
            category: None,
            notes: None,
            kind: ServiceKind::Service,
        };
        assert!(matches!(
            neg_cost.validate(),
            Err(OpenDiffError::NegativeValue {
                field: "cost_cents",
                value: -1
            })
        ));

        let neg_odom = NewServiceRecord {
            vehicle_id: 1,
            date: "2026-01-15".to_owned(),
            odometer: -10,
            description: "Oil change".to_owned(),
            cost_cents: 5000,
            category: None,
            notes: None,
            kind: ServiceKind::Service,
        };
        assert!(matches!(
            neg_odom.validate(),
            Err(OpenDiffError::NegativeValue {
                field: "odometer",
                value: -10
            })
        ));

        let blank_desc = NewServiceRecord {
            vehicle_id: 1,
            date: "2026-01-15".to_owned(),
            odometer: 50_000,
            description: "   ".to_owned(),
            cost_cents: 5000,
            category: None,
            notes: None,
            kind: ServiceKind::Service,
        };
        assert!(matches!(
            blank_desc.validate(),
            Err(OpenDiffError::Validation {
                field: "description",
                ..
            })
        ));

        let bad_date = UpdateServiceRecord {
            date: "01-15-2026".to_owned(),
            odometer: 50_000,
            description: "Oil change".to_owned(),
            cost_cents: 5000,
            category: None,
            notes: None,
            kind: ServiceKind::Repair,
        };
        assert!(matches!(
            bad_date.validate(),
            Err(OpenDiffError::InvalidDate { .. })
        ));
    }

    #[test]
    fn service_kind_parses_and_defaults_legacy_json() {
        assert_eq!(
            ServiceKind::parse("service").expect("service"),
            ServiceKind::Service
        );
        assert_eq!(
            ServiceKind::parse("REPAIR").expect("repair"),
            ServiceKind::Repair
        );
        assert_eq!(
            ServiceKind::parse("repairs").expect("repairs"),
            ServiceKind::Repair
        );
        assert!(ServiceKind::parse("upgrade").is_err());

        let legacy_json = r#"{
            "id": 4,
            "vehicle_id": 1,
            "date": "2026-01-15",
            "odometer": 50000,
            "description": "Oil change",
            "cost_cents": 8500,
            "category": "Maintenance",
            "notes": null
        }"#;
        let rec: ServiceRecord = serde_json::from_str(legacy_json).expect("legacy service json");
        assert_eq!(rec.kind, ServiceKind::Service);
    }

    #[test]
    fn fuel_entry_validation_allows_none_odometer_and_rejects_negative_values() {
        let no_odom = NewFuelEntry {
            vehicle_id: 1,
            date: "2026-05-01".to_owned(),
            odometer: None,
            fuel_milliunits: 10_000,
            cost_cents: 3500,
            is_full_tank: true,
            missed_fill_up: false,
            notes: None,
        };
        assert!(no_odom.validate().is_ok());

        let neg_odom = NewFuelEntry {
            vehicle_id: 1,
            date: "2026-05-01".to_owned(),
            odometer: Some(-10),
            fuel_milliunits: 10_000,
            cost_cents: 3500,
            is_full_tank: true,
            missed_fill_up: false,
            notes: None,
        };
        assert!(matches!(
            neg_odom.validate(),
            Err(OpenDiffError::NegativeValue {
                field: "odometer",
                value: -10
            })
        ));

        let neg_fuel = NewFuelEntry {
            vehicle_id: 1,
            date: "2026-05-01".to_owned(),
            odometer: Some(1000),
            fuel_milliunits: -500,
            cost_cents: 4500,
            is_full_tank: true,
            missed_fill_up: false,
            notes: None,
        };
        assert!(matches!(
            neg_fuel.validate(),
            Err(OpenDiffError::NegativeValue {
                field: "fuel_milliunits",
                value: -500
            })
        ));

        let neg_cost = UpdateFuelEntry {
            date: "2026-05-01".to_owned(),
            odometer: None,
            fuel_milliunits: 10_000,
            cost_cents: -1,
            is_full_tank: true,
            missed_fill_up: false,
            notes: None,
        };
        assert!(matches!(
            neg_cost.validate(),
            Err(OpenDiffError::NegativeValue {
                field: "cost_cents",
                value: -1
            })
        ));
    }

    #[test]
    fn maintenance_rule_validation_requires_interval_and_valid_fields() {
        let missing_interval = NewMaintenanceRule {
            vehicle_id: 1,
            name: "Oil Change".to_owned(),
            interval_odometer: None,
            interval_days: None,
            last_completed_date: None,
            last_completed_odometer: None,
            notes: None,
            notifications_enabled: true,
            countdown_display: CountdownDisplay::Both,
            calendar_interval_value: None,
            calendar_interval_unit: None,
            calendar_anchor_date: None,
            reminder_lead_days: None,
        };
        assert!(matches!(
            missing_interval.validate(),
            Err(OpenDiffError::Validation {
                field: "interval_odometer",
                ..
            })
        ));

        let zero_days = NewMaintenanceRule {
            vehicle_id: 1,
            name: "Oil Change".to_owned(),
            interval_odometer: None,
            interval_days: Some(0),
            last_completed_date: None,
            last_completed_odometer: None,
            notes: None,
            notifications_enabled: true,
            countdown_display: CountdownDisplay::Days,
            calendar_interval_value: None,
            calendar_interval_unit: None,
            calendar_anchor_date: None,
            reminder_lead_days: None,
        };
        assert!(matches!(
            zero_days.validate(),
            Err(OpenDiffError::Validation {
                field: "interval_days",
                ..
            })
        ));

        let neg_interval_odom = NewMaintenanceRule {
            vehicle_id: 1,
            name: "Oil Change".to_owned(),
            interval_odometer: Some(-100),
            interval_days: None,
            last_completed_date: None,
            last_completed_odometer: None,
            notes: None,
            notifications_enabled: false,
            countdown_display: CountdownDisplay::Miles,
            calendar_interval_value: None,
            calendar_interval_unit: None,
            calendar_anchor_date: None,
            reminder_lead_days: None,
        };
        assert!(matches!(
            neg_interval_odom.validate(),
            Err(OpenDiffError::NegativeValue {
                field: "interval_odometer",
                value: -100
            })
        ));

        let neg_last_odom = UpdateMaintenanceRule {
            name: "Tire Rotation".to_owned(),
            interval_odometer: Some(7500),
            interval_days: Some(180),
            last_completed_date: Some("2026-03-01".to_owned()),
            last_completed_odometer: Some(-1),
            notes: None,
            notifications_enabled: true,
            countdown_display: CountdownDisplay::Both,
            calendar_interval_value: None,
            calendar_interval_unit: None,
            calendar_anchor_date: None,
            reminder_lead_days: None,
        };
        assert!(matches!(
            neg_last_odom.validate(),
            Err(OpenDiffError::NegativeValue {
                field: "last_completed_odometer",
                value: -1
            })
        ));

        let bad_last_date = UpdateMaintenanceRule {
            name: "Tire Rotation".to_owned(),
            interval_odometer: Some(7500),
            interval_days: Some(180),
            last_completed_date: Some("2026-99-01".to_owned()),
            last_completed_odometer: Some(25_000),
            notes: None,
            notifications_enabled: false,
            countdown_display: CountdownDisplay::Both,
            calendar_interval_value: None,
            calendar_interval_unit: None,
            calendar_anchor_date: None,
            reminder_lead_days: None,
        };
        assert!(matches!(
            bad_last_date.validate(),
            Err(OpenDiffError::InvalidDate { .. })
        ));
    }

    #[test]
    fn modification_validation_enforces_required_fields_and_bounds() {
        let valid = NewModification {
            vehicle_id: 1,
            part_name: "Bilstein B6 Struts".to_owned(),
            brand: Some("Bilstein".to_owned()),
            category: "Suspension".to_owned(),
            install_date: "2026-04-15".to_owned(),
            install_odometer: Some(42_000),
            cost_cents: 65_000,
            notes: Some("Front and rear".to_owned()),
            maintenance_rule_id: None,
        };
        assert!(valid.validate().is_ok());

        let valid_minimal = UpdateModification {
            part_name: "DIY Catch Can Bracket".to_owned(),
            brand: None,
            category: "Engine".to_owned(),
            install_date: "2026-04-16".to_owned(),
            install_odometer: None,
            cost_cents: 0,
            notes: None,
            maintenance_rule_id: None,
        };
        assert!(valid_minimal.validate().is_ok());

        let blank_part = NewModification {
            vehicle_id: 1,
            part_name: "   ".to_owned(),
            brand: None,
            category: "Suspension".to_owned(),
            install_date: "2026-04-15".to_owned(),
            install_odometer: None,
            cost_cents: 1000,
            notes: None,
            maintenance_rule_id: None,
        };
        assert!(matches!(
            blank_part.validate(),
            Err(OpenDiffError::Validation {
                field: "part_name",
                ..
            })
        ));

        let blank_category = UpdateModification {
            part_name: "Sway Bar".to_owned(),
            brand: None,
            category: "".to_owned(),
            install_date: "2026-04-15".to_owned(),
            install_odometer: None,
            cost_cents: 1000,
            notes: None,
            maintenance_rule_id: None,
        };
        assert!(matches!(
            blank_category.validate(),
            Err(OpenDiffError::Validation {
                field: "category",
                ..
            })
        ));

        let bad_date = NewModification {
            vehicle_id: 1,
            part_name: "Sway Bar".to_owned(),
            brand: None,
            category: "Suspension".to_owned(),
            install_date: "04/15/2026".to_owned(),
            install_odometer: None,
            cost_cents: 1000,
            notes: None,
            maintenance_rule_id: None,
        };
        assert!(matches!(
            bad_date.validate(),
            Err(OpenDiffError::InvalidDate { .. })
        ));

        let neg_odom = NewModification {
            vehicle_id: 1,
            part_name: "Sway Bar".to_owned(),
            brand: None,
            category: "Suspension".to_owned(),
            install_date: "2026-04-15".to_owned(),
            install_odometer: Some(-1),
            cost_cents: 1000,
            notes: None,
            maintenance_rule_id: None,
        };
        assert!(matches!(
            neg_odom.validate(),
            Err(OpenDiffError::NegativeValue {
                field: "install_odometer",
                value: -1
            })
        ));

        let neg_cost = UpdateModification {
            part_name: "Sway Bar".to_owned(),
            brand: None,
            category: "Suspension".to_owned(),
            install_date: "2026-04-15".to_owned(),
            install_odometer: Some(42_000),
            cost_cents: -50,
            notes: None,
            maintenance_rule_id: None,
        };
        assert!(matches!(
            neg_cost.validate(),
            Err(OpenDiffError::NegativeValue {
                field: "cost_cents",
                value: -50
            })
        ));
    }

    #[test]
    fn linked_maintenance_rule_validation_enforces_positive_intervals() {
        let miles_only = NewLinkedMaintenanceRule {
            service_type: Some("Diff Fluid".to_owned()),
            interval_miles: Some(30_000),
            interval_months: None,
            notes: None,
            countdown_display: CountdownDisplay::Miles,
        };
        assert!(miles_only.validate().is_ok());

        let months_only = NewLinkedMaintenanceRule {
            service_type: None,
            interval_miles: None,
            interval_months: Some(24),
            notes: Some("2 year check".to_owned()),
            countdown_display: CountdownDisplay::Days,
        };
        assert!(months_only.validate().is_ok());

        let missing = NewLinkedMaintenanceRule {
            service_type: Some("Inspection".to_owned()),
            interval_miles: None,
            interval_months: None,
            notes: None,
            countdown_display: CountdownDisplay::Both,
        };
        assert!(matches!(
            missing.validate(),
            Err(OpenDiffError::Validation {
                field: "interval_miles",
                ..
            })
        ));

        let zero_months = NewLinkedMaintenanceRule {
            service_type: None,
            interval_miles: None,
            interval_months: Some(0),
            notes: None,
            countdown_display: CountdownDisplay::Both,
        };
        assert!(matches!(
            zero_months.validate(),
            Err(OpenDiffError::Validation {
                field: "interval_months",
                ..
            })
        ));

        let neg_miles = NewLinkedMaintenanceRule {
            service_type: None,
            interval_miles: Some(-500),
            interval_months: None,
            notes: None,
            countdown_display: CountdownDisplay::Both,
        };
        assert!(matches!(
            neg_miles.validate(),
            Err(OpenDiffError::NegativeValue {
                field: "interval_miles",
                value: -500
            })
        ));
    }

    #[test]
    fn maintenance_rule_calendar_and_lead_days_validation() {
        let valid_calendar = NewMaintenanceRule {
            vehicle_id: 1,
            name: "Annual State Inspection".to_owned(),
            interval_odometer: None,
            interval_days: None,
            last_completed_date: None,
            last_completed_odometer: None,
            notes: None,
            notifications_enabled: true,
            countdown_display: CountdownDisplay::Days,
            calendar_interval_value: Some(1),
            calendar_interval_unit: Some(CalendarIntervalUnit::Years),
            calendar_anchor_date: Some("2027-01-01".to_owned()),
            reminder_lead_days: Some(30),
        };
        assert!(valid_calendar.validate().is_ok());

        let mut partial_calendar = valid_calendar.clone();
        partial_calendar.calendar_anchor_date = None;
        assert!(matches!(
            partial_calendar.validate(),
            Err(OpenDiffError::Validation {
                field: "calendar_anchor_date",
                ..
            })
        ));

        let mut conflicting_rolling_and_calendar = valid_calendar.clone();
        conflicting_rolling_and_calendar.interval_days = Some(365);
        assert!(matches!(
            conflicting_rolling_and_calendar.validate(),
            Err(OpenDiffError::Validation {
                field: "calendar_interval_value",
                ..
            })
        ));

        let mut bad_lead = valid_calendar.clone();
        bad_lead.reminder_lead_days = Some(5);
        assert!(matches!(
            bad_lead.validate(),
            Err(OpenDiffError::Validation {
                field: "reminder_lead_days",
                ..
            })
        ));

        for allowed in ALLOWED_REMINDER_LEAD_DAYS {
            let mut ok = valid_calendar.clone();
            ok.reminder_lead_days = Some(allowed);
            assert!(ok.validate().is_ok());
        }
    }
}
