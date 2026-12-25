#![cfg_attr(
    not(test),
    deny(clippy::unwrap_used, clippy::expect_used, clippy::panic)
)]

use std::sync::{Mutex, MutexGuard};

use opendiff_core as core;

uniffi::setup_scaffolding!();

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum FfiError {
    #[error("database error: {message}")]
    Database { message: String },

    #[error("i/o error: {message}")]
    Io { message: String },

    #[error("csv error: {message}")]
    Csv { message: String },

    #[error("json serialization error: {message}")]
    Json { message: String },

    #[error("csv import error at row {row}: {message}")]
    CsvImport { row: u32, message: String },

    #[error("invalid date '{value}': expected YYYY-MM-DD format")]
    InvalidDate { value: String },

    #[error("negative {field} is not allowed: {value}")]
    NegativeValue { field: String, value: i64 },

    #[error("invalid field '{field}': {message}")]
    Validation { field: String, message: String },

    #[error("{entity} with id {id} not found")]
    NotFound { entity: String, id: i64 },

    #[error("unsupported database schema version {version} (max supported: {max_supported})")]
    UnsupportedSchemaVersion { version: u32, max_supported: u32 },

    #[error("internal database lock error: {message}")]
    LockPoisoned { message: String },
}

impl From<core::OpenDiffError> for FfiError {
    fn from(err: core::OpenDiffError) -> Self {
        match err {
            core::OpenDiffError::Database(e) => Self::Database {
                message: e.to_string(),
            },
            core::OpenDiffError::Io(e) => Self::Io {
                message: e.to_string(),
            },
            core::OpenDiffError::Csv(e) => Self::Csv {
                message: e.to_string(),
            },
            core::OpenDiffError::Json(e) => Self::Json {
                message: e.to_string(),
            },
            core::OpenDiffError::CsvImport { row, message } => Self::CsvImport {
                row: u32::try_from(row).unwrap_or(u32::MAX),
                message,
            },
            core::OpenDiffError::InvalidDate { value } => Self::InvalidDate { value },
            core::OpenDiffError::NegativeValue { field, value } => Self::NegativeValue {
                field: field.to_owned(),
                value,
            },
            core::OpenDiffError::Validation { field, message } => Self::Validation {
                field: field.to_owned(),
                message,
            },
            core::OpenDiffError::NotFound { entity, id } => Self::NotFound {
                entity: entity.to_owned(),
                id,
            },
            core::OpenDiffError::UnsupportedSchemaVersion {
                version,
                max_supported,
            } => Self::UnsupportedSchemaVersion {
                version,
                max_supported,
            },
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PragmaStatus {
    pub journal_mode: String,
    pub synchronous: i64,
    pub foreign_keys: bool,
    pub user_version: u32,
}

impl From<core::PragmaStatus> for PragmaStatus {
    fn from(s: core::PragmaStatus) -> Self {
        Self {
            journal_mode: s.journal_mode,
            synchronous: s.synchronous,
            foreign_keys: s.foreign_keys,
            user_version: s.user_version,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct Vehicle {
    pub id: i64,
    pub year: Option<i32>,
    pub make: String,
    pub model: String,
    pub license_plate: Option<String>,
    pub vin: Option<String>,
    pub notes: Option<String>,
    pub icon: String,
    pub color_hex: String,
}

impl From<core::Vehicle> for Vehicle {
    fn from(v: core::Vehicle) -> Self {
        Self {
            id: v.id,
            year: v.year,
            make: v.make,
            model: v.model,
            license_plate: v.license_plate,
            vin: v.vin,
            notes: v.notes,
            icon: v.icon,
            color_hex: v.color_hex,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NewVehicle {
    pub year: Option<i32>,
    pub make: String,
    pub model: String,
    pub license_plate: Option<String>,
    pub vin: Option<String>,
    pub notes: Option<String>,
    pub icon: String,
    pub color_hex: String,
}

impl From<NewVehicle> for core::NewVehicle {
    fn from(v: NewVehicle) -> Self {
        Self {
            year: v.year,
            make: v.make,
            model: v.model,
            license_plate: v.license_plate,
            vin: v.vin,
            notes: v.notes,
            icon: v.icon,
            color_hex: v.color_hex,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct UpdateVehicle {
    pub year: Option<i32>,
    pub make: String,
    pub model: String,
    pub license_plate: Option<String>,
    pub vin: Option<String>,
    pub notes: Option<String>,
    pub icon: String,
    pub color_hex: String,
}

impl From<UpdateVehicle> for core::UpdateVehicle {
    fn from(v: UpdateVehicle) -> Self {
        Self {
            year: v.year,
            make: v.make,
            model: v.model,
            license_plate: v.license_plate,
            vin: v.vin,
            notes: v.notes,
            icon: v.icon,
            color_hex: v.color_hex,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ServiceKind {
    Service,
    Repair,
}

impl From<ServiceKind> for core::ServiceKind {
    fn from(k: ServiceKind) -> Self {
        match k {
            ServiceKind::Service => Self::Service,
            ServiceKind::Repair => Self::Repair,
        }
    }
}

impl From<core::ServiceKind> for ServiceKind {
    fn from(k: core::ServiceKind) -> Self {
        match k {
            core::ServiceKind::Service => Self::Service,
            core::ServiceKind::Repair => Self::Repair,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ServiceRecord {
    pub id: i64,
    pub vehicle_id: i64,
    pub date: String,
    pub odometer: i64,
    pub description: String,
    pub cost_cents: i64,
    pub category: Option<String>,
    pub notes: Option<String>,
    pub kind: ServiceKind,
}

impl From<core::ServiceRecord> for ServiceRecord {
    fn from(r: core::ServiceRecord) -> Self {
        Self {
            id: r.id,
            vehicle_id: r.vehicle_id,
            date: r.date,
            odometer: r.odometer,
            description: r.description,
            cost_cents: r.cost_cents,
            category: r.category,
            notes: r.notes,
            kind: r.kind.into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NewServiceRecord {
    pub vehicle_id: i64,
    pub date: String,
    pub odometer: i64,
    pub description: String,
    pub cost_cents: i64,
    pub category: Option<String>,
    pub notes: Option<String>,
    pub kind: ServiceKind,
}

impl From<NewServiceRecord> for core::NewServiceRecord {
    fn from(r: NewServiceRecord) -> Self {
        Self {
            vehicle_id: r.vehicle_id,
            date: r.date,
            odometer: r.odometer,
            description: r.description,
            cost_cents: r.cost_cents,
            category: r.category,
            notes: r.notes,
            kind: r.kind.into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct UpdateServiceRecord {
    pub date: String,
    pub odometer: i64,
    pub description: String,
    pub cost_cents: i64,
    pub category: Option<String>,
    pub notes: Option<String>,
    pub kind: ServiceKind,
}

impl From<UpdateServiceRecord> for core::UpdateServiceRecord {
    fn from(r: UpdateServiceRecord) -> Self {
        Self {
            date: r.date,
            odometer: r.odometer,
            description: r.description,
            cost_cents: r.cost_cents,
            category: r.category,
            notes: r.notes,
            kind: r.kind.into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OdometerEntry {
    pub id: i64,
    pub vehicle_id: i64,
    pub date: String,
    pub odometer: i64,
    pub notes: Option<String>,
}

impl From<core::OdometerEntry> for OdometerEntry {
    fn from(e: core::OdometerEntry) -> Self {
        Self {
            id: e.id,
            vehicle_id: e.vehicle_id,
            date: e.date,
            odometer: e.odometer,
            notes: e.notes,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NewOdometerEntry {
    pub vehicle_id: i64,
    pub date: String,
    pub odometer: i64,
    pub notes: Option<String>,
}

impl From<NewOdometerEntry> for core::NewOdometerEntry {
    fn from(e: NewOdometerEntry) -> Self {
        Self {
            vehicle_id: e.vehicle_id,
            date: e.date,
            odometer: e.odometer,
            notes: e.notes,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct UpdateOdometerEntry {
    pub date: String,
    pub odometer: i64,
    pub notes: Option<String>,
}

impl From<UpdateOdometerEntry> for core::UpdateOdometerEntry {
    fn from(e: UpdateOdometerEntry) -> Self {
        Self {
            date: e.date,
            odometer: e.odometer,
            notes: e.notes,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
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

impl From<core::FuelEntry> for FuelEntry {
    fn from(e: core::FuelEntry) -> Self {
        Self {
            id: e.id,
            vehicle_id: e.vehicle_id,
            date: e.date,
            odometer: e.odometer,
            fuel_milliunits: e.fuel_milliunits,
            cost_cents: e.cost_cents,
            is_full_tank: e.is_full_tank,
            missed_fill_up: e.missed_fill_up,
            notes: e.notes,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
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

impl From<NewFuelEntry> for core::NewFuelEntry {
    fn from(e: NewFuelEntry) -> Self {
        Self {
            vehicle_id: e.vehicle_id,
            date: e.date,
            odometer: e.odometer,
            fuel_milliunits: e.fuel_milliunits,
            cost_cents: e.cost_cents,
            is_full_tank: e.is_full_tank,
            missed_fill_up: e.missed_fill_up,
            notes: e.notes,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct UpdateFuelEntry {
    pub date: String,
    pub odometer: Option<i64>,
    pub fuel_milliunits: i64,
    pub cost_cents: i64,
    pub is_full_tank: bool,
    pub missed_fill_up: bool,
    pub notes: Option<String>,
}

impl From<UpdateFuelEntry> for core::UpdateFuelEntry {
    fn from(e: UpdateFuelEntry) -> Self {
        Self {
            date: e.date,
            odometer: e.odometer,
            fuel_milliunits: e.fuel_milliunits,
            cost_cents: e.cost_cents,
            is_full_tank: e.is_full_tank,
            missed_fill_up: e.missed_fill_up,
            notes: e.notes,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum CountdownDisplay {
    Both,
    Miles,
    Days,
}

impl From<CountdownDisplay> for core::CountdownDisplay {
    fn from(d: CountdownDisplay) -> Self {
        match d {
            CountdownDisplay::Both => Self::Both,
            CountdownDisplay::Miles => Self::Miles,
            CountdownDisplay::Days => Self::Days,
        }
    }
}

impl From<core::CountdownDisplay> for CountdownDisplay {
    fn from(d: core::CountdownDisplay) -> Self {
        match d {
            core::CountdownDisplay::Both => Self::Both,
            core::CountdownDisplay::Miles => Self::Miles,
            core::CountdownDisplay::Days => Self::Days,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum CalendarIntervalUnit {
    Days,
    Weeks,
    Months,
    Years,
}

impl From<core::CalendarIntervalUnit> for CalendarIntervalUnit {
    fn from(value: core::CalendarIntervalUnit) -> Self {
        match value {
            core::CalendarIntervalUnit::Days => Self::Days,
            core::CalendarIntervalUnit::Weeks => Self::Weeks,
            core::CalendarIntervalUnit::Months => Self::Months,
            core::CalendarIntervalUnit::Years => Self::Years,
        }
    }
}

impl From<CalendarIntervalUnit> for core::CalendarIntervalUnit {
    fn from(value: CalendarIntervalUnit) -> Self {
        match value {
            CalendarIntervalUnit::Days => Self::Days,
            CalendarIntervalUnit::Weeks => Self::Weeks,
            CalendarIntervalUnit::Months => Self::Months,
            CalendarIntervalUnit::Years => Self::Years,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MaintenanceRule {
    pub id: i64,
    pub vehicle_id: i64,
    pub name: String,
    pub interval_odometer: Option<i64>,
    pub interval_days: Option<i64>,
    pub last_completed_date: Option<String>,
    pub last_completed_odometer: Option<i64>,
    pub notes: Option<String>,
    pub notifications_enabled: bool,
    pub countdown_display: CountdownDisplay,
    #[uniffi(default = None)]
    pub calendar_interval_value: Option<i64>,
    #[uniffi(default = None)]
    pub calendar_interval_unit: Option<CalendarIntervalUnit>,
    #[uniffi(default = None)]
    pub calendar_anchor_date: Option<String>,
    #[uniffi(default = None)]
    pub reminder_lead_days: Option<i64>,
}

impl From<core::MaintenanceRule> for MaintenanceRule {
    fn from(r: core::MaintenanceRule) -> Self {
        Self {
            id: r.id,
            vehicle_id: r.vehicle_id,
            name: r.name,
            interval_odometer: r.interval_odometer,
            interval_days: r.interval_days,
            last_completed_date: r.last_completed_date,
            last_completed_odometer: r.last_completed_odometer,
            notes: r.notes,
            notifications_enabled: r.notifications_enabled,
            countdown_display: r.countdown_display.into(),
            calendar_interval_value: r.calendar_interval_value,
            calendar_interval_unit: r.calendar_interval_unit.map(Into::into),
            calendar_anchor_date: r.calendar_anchor_date,
            reminder_lead_days: r.reminder_lead_days,
        }
    }
}

impl From<MaintenanceRule> for core::MaintenanceRule {
    fn from(r: MaintenanceRule) -> Self {
        Self {
            id: r.id,
            vehicle_id: r.vehicle_id,
            name: r.name,
            interval_odometer: r.interval_odometer,
            interval_days: r.interval_days,
            last_completed_date: r.last_completed_date,
            last_completed_odometer: r.last_completed_odometer,
            notes: r.notes,
            notifications_enabled: r.notifications_enabled,
            countdown_display: r.countdown_display.into(),
            calendar_interval_value: r.calendar_interval_value,
            calendar_interval_unit: r.calendar_interval_unit.map(Into::into),
            calendar_anchor_date: r.calendar_anchor_date,
            reminder_lead_days: r.reminder_lead_days,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NewMaintenanceRule {
    pub vehicle_id: i64,
    pub name: String,
    pub interval_odometer: Option<i64>,
    pub interval_days: Option<i64>,
    pub last_completed_date: Option<String>,
    pub last_completed_odometer: Option<i64>,
    pub notes: Option<String>,
    pub notifications_enabled: bool,
    pub countdown_display: CountdownDisplay,
    #[uniffi(default = None)]
    pub calendar_interval_value: Option<i64>,
    #[uniffi(default = None)]
    pub calendar_interval_unit: Option<CalendarIntervalUnit>,
    #[uniffi(default = None)]
    pub calendar_anchor_date: Option<String>,
    #[uniffi(default = None)]
    pub reminder_lead_days: Option<i64>,
}

impl From<NewMaintenanceRule> for core::NewMaintenanceRule {
    fn from(r: NewMaintenanceRule) -> Self {
        Self {
            vehicle_id: r.vehicle_id,
            name: r.name,
            interval_odometer: r.interval_odometer,
            interval_days: r.interval_days,
            last_completed_date: r.last_completed_date,
            last_completed_odometer: r.last_completed_odometer,
            notes: r.notes,
            notifications_enabled: r.notifications_enabled,
            countdown_display: r.countdown_display.into(),
            calendar_interval_value: r.calendar_interval_value,
            calendar_interval_unit: r.calendar_interval_unit.map(Into::into),
            calendar_anchor_date: r.calendar_anchor_date,
            reminder_lead_days: r.reminder_lead_days,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct UpdateMaintenanceRule {
    pub name: String,
    pub interval_odometer: Option<i64>,
    pub interval_days: Option<i64>,
    pub last_completed_date: Option<String>,
    pub last_completed_odometer: Option<i64>,
    pub notes: Option<String>,
    pub notifications_enabled: bool,
    pub countdown_display: CountdownDisplay,
    #[uniffi(default = None)]
    pub calendar_interval_value: Option<i64>,
    #[uniffi(default = None)]
    pub calendar_interval_unit: Option<CalendarIntervalUnit>,
    #[uniffi(default = None)]
    pub calendar_anchor_date: Option<String>,
    #[uniffi(default = None)]
    pub reminder_lead_days: Option<i64>,
}

impl From<UpdateMaintenanceRule> for core::UpdateMaintenanceRule {
    fn from(r: UpdateMaintenanceRule) -> Self {
        Self {
            name: r.name,
            interval_odometer: r.interval_odometer,
            interval_days: r.interval_days,
            last_completed_date: r.last_completed_date,
            last_completed_odometer: r.last_completed_odometer,
            notes: r.notes,
            notifications_enabled: r.notifications_enabled,
            countdown_display: r.countdown_display.into(),
            calendar_interval_value: r.calendar_interval_value,
            calendar_interval_unit: r.calendar_interval_unit.map(Into::into),
            calendar_anchor_date: r.calendar_anchor_date,
            reminder_lead_days: r.reminder_lead_days,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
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
    pub maintenance_rule_id: Option<i64>,
    pub created_at: String,
    pub updated_at: String,
}

impl From<core::Modification> for Modification {
    fn from(m: core::Modification) -> Self {
        Self {
            id: m.id,
            vehicle_id: m.vehicle_id,
            part_name: m.part_name,
            brand: m.brand,
            category: m.category,
            install_date: m.install_date,
            install_odometer: m.install_odometer,
            cost_cents: m.cost_cents,
            notes: m.notes,
            maintenance_rule_id: m.maintenance_rule_id,
            created_at: m.created_at,
            updated_at: m.updated_at,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NewModification {
    pub vehicle_id: i64,
    pub part_name: String,
    pub brand: Option<String>,
    pub category: String,
    pub install_date: String,
    pub install_odometer: Option<i64>,
    pub cost_cents: i64,
    pub notes: Option<String>,
    pub maintenance_rule_id: Option<i64>,
}

impl From<NewModification> for core::NewModification {
    fn from(m: NewModification) -> Self {
        Self {
            vehicle_id: m.vehicle_id,
            part_name: m.part_name,
            brand: m.brand,
            category: m.category,
            install_date: m.install_date,
            install_odometer: m.install_odometer,
            cost_cents: m.cost_cents,
            notes: m.notes,
            maintenance_rule_id: m.maintenance_rule_id,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct UpdateModification {
    pub part_name: String,
    pub brand: Option<String>,
    pub category: String,
    pub install_date: String,
    pub install_odometer: Option<i64>,
    pub cost_cents: i64,
    pub notes: Option<String>,
    pub maintenance_rule_id: Option<i64>,
}

impl From<UpdateModification> for core::UpdateModification {
    fn from(m: UpdateModification) -> Self {
        Self {
            part_name: m.part_name,
            brand: m.brand,
            category: m.category,
            install_date: m.install_date,
            install_odometer: m.install_odometer,
            cost_cents: m.cost_cents,
            notes: m.notes,
            maintenance_rule_id: m.maintenance_rule_id,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NewLinkedMaintenanceRule {
    pub service_type: Option<String>,
    pub interval_miles: Option<i64>,
    pub interval_months: Option<i32>,
    pub notes: Option<String>,
    pub countdown_display: CountdownDisplay,
}

impl From<NewLinkedMaintenanceRule> for core::NewLinkedMaintenanceRule {
    fn from(r: NewLinkedMaintenanceRule) -> Self {
        Self {
            service_type: r.service_type,
            interval_miles: r.interval_miles,
            interval_months: r.interval_months,
            notes: r.notes,
            countdown_display: r.countdown_display.into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LinkedModificationResult {
    pub modification: Modification,
    pub maintenance_rule: Option<MaintenanceRule>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BuildCategoryCost {
    pub category: String,
    pub total_cost_cents: i64,
    pub mod_count: u32,
}

impl From<core::BuildCategoryCost> for BuildCategoryCost {
    fn from(c: core::BuildCategoryCost) -> Self {
        Self {
            category: c.category,
            total_cost_cents: c.total_cost_cents,
            mod_count: u32::try_from(c.mod_count).unwrap_or(u32::MAX),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BuildCostSummary {
    pub total_cost_cents: i64,
    pub mod_count: u32,
    pub by_category: Vec<BuildCategoryCost>,
}

impl From<core::BuildCostSummary> for BuildCostSummary {
    fn from(s: core::BuildCostSummary) -> Self {
        Self {
            total_cost_cents: s.total_cost_cents,
            mod_count: u32::try_from(s.mod_count).unwrap_or(u32::MAX),
            by_category: s.by_category.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum DueStatus {
    Ok,
    DueSoon,
    Overdue,
    Unknown,
}

impl From<core::DueStatus> for DueStatus {
    fn from(s: core::DueStatus) -> Self {
        match s {
            core::DueStatus::Ok => Self::Ok,
            core::DueStatus::DueSoon => Self::DueSoon,
            core::DueStatus::Overdue => Self::Overdue,
            core::DueStatus::Unknown => Self::Unknown,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct DueThresholds {
    pub odometer_units: i64,
    pub days: i64,
}

impl From<DueThresholds> for core::DueThresholds {
    fn from(t: DueThresholds) -> Self {
        Self {
            odometer_units: t.odometer_units,
            days: t.days,
        }
    }
}

impl From<core::DueThresholds> for DueThresholds {
    fn from(t: core::DueThresholds) -> Self {
        Self {
            odometer_units: t.odometer_units,
            days: t.days,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MaintenanceEvaluation {
    pub rule: MaintenanceRule,
    pub status: DueStatus,
    pub due_odometer: Option<i64>,
    pub odometer_remaining: Option<i64>,
    pub due_date: Option<String>,
    pub days_remaining: Option<i64>,
}

impl From<core::MaintenanceEvaluation> for MaintenanceEvaluation {
    fn from(e: core::MaintenanceEvaluation) -> Self {
        Self {
            rule: e.rule.into(),
            status: e.status.into(),
            due_odometer: e.due_odometer,
            odometer_remaining: e.odometer_remaining,
            due_date: e.due_date,
            days_remaining: e.days_remaining,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FuelSegment {
    pub start_date: String,
    pub end_date: String,
    pub start_odometer: i64,
    pub end_odometer: i64,
    pub distance: i64,
    pub fuel_milliunits: i64,
    pub cost_cents: i64,
    pub fill_count: u32,
    pub economy_hundredths: Option<i64>,
}

impl From<core::FuelSegment> for FuelSegment {
    fn from(s: core::FuelSegment) -> Self {
        Self {
            start_date: s.start_date,
            end_date: s.end_date,
            start_odometer: s.start_odometer,
            end_odometer: s.end_odometer,
            distance: s.distance,
            fuel_milliunits: s.fuel_milliunits,
            cost_cents: s.cost_cents,
            fill_count: u32::try_from(s.fill_count).unwrap_or(u32::MAX),
            economy_hundredths: s.economy_hundredths,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FuelEconomyStats {
    pub entry_count: u32,
    pub total_fuel_milliunits: i64,
    pub total_cost_cents: i64,
    pub tracked_distance: i64,
    pub tracked_fuel_milliunits: i64,
    pub overall_economy_hundredths: Option<i64>,
    pub segments: Vec<FuelSegment>,
}

impl From<core::FuelEconomyStats> for FuelEconomyStats {
    fn from(s: core::FuelEconomyStats) -> Self {
        Self {
            entry_count: u32::try_from(s.entry_count).unwrap_or(u32::MAX),
            total_fuel_milliunits: s.total_fuel_milliunits,
            total_cost_cents: s.total_cost_cents,
            tracked_distance: s.tracked_distance,
            tracked_fuel_milliunits: s.tracked_fuel_milliunits,
            overall_economy_hundredths: s.overall_economy_hundredths,
            segments: s.segments.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct VehicleDashboardSnapshot {
    pub vehicle: Vehicle,
    pub current_odometer: Option<i64>,
    pub maintenance_statuses: Vec<MaintenanceEvaluation>,
    pub fuel_stats: FuelEconomyStats,
    pub fuel_entries: Vec<FuelEntry>,
    pub service_records: Vec<ServiceRecord>,
    pub odometer_entries: Vec<OdometerEntry>,
    pub modifications: Vec<Modification>,
    pub build_cost_summary: BuildCostSummary,
}

impl From<core::VehicleDashboardSnapshot> for VehicleDashboardSnapshot {
    fn from(s: core::VehicleDashboardSnapshot) -> Self {
        Self {
            vehicle: s.vehicle.into(),
            current_odometer: s.current_odometer,
            maintenance_statuses: s.maintenance_statuses.into_iter().map(Into::into).collect(),
            fuel_stats: s.fuel_stats.into(),
            fuel_entries: s.fuel_entries.into_iter().map(Into::into).collect(),
            service_records: s.service_records.into_iter().map(Into::into).collect(),
            odometer_entries: s.odometer_entries.into_iter().map(Into::into).collect(),
            modifications: s.modifications.into_iter().map(Into::into).collect(),
            build_cost_summary: s.build_cost_summary.into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AppBootstrapSnapshot {
    pub vehicles: Vec<Vehicle>,
    pub active_snapshot: Option<VehicleDashboardSnapshot>,
}

impl From<core::AppBootstrapSnapshot> for AppBootstrapSnapshot {
    fn from(s: core::AppBootstrapSnapshot) -> Self {
        Self {
            vehicles: s.vehicles.into_iter().map(Into::into).collect(),
            active_snapshot: s.active_snapshot.map(Into::into),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ImportKind {
    Service,
    Repair,
    Odometer,
    Fuel,
    Rule,
    Upgrade,
}

impl From<ImportKind> for core::ImportKind {
    fn from(k: ImportKind) -> Self {
        match k {
            ImportKind::Service => Self::Service,
            ImportKind::Repair => Self::Repair,
            ImportKind::Odometer => Self::Odometer,
            ImportKind::Fuel => Self::Fuel,
            ImportKind::Rule => Self::Rule,
            ImportKind::Upgrade => Self::Upgrade,
        }
    }
}

impl From<core::ImportKind> for ImportKind {
    fn from(k: core::ImportKind) -> Self {
        match k {
            core::ImportKind::Service => Self::Service,
            core::ImportKind::Repair => Self::Repair,
            core::ImportKind::Odometer => Self::Odometer,
            core::ImportKind::Fuel => Self::Fuel,
            core::ImportKind::Rule => Self::Rule,
            core::ImportKind::Upgrade => Self::Upgrade,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ImportSummary {
    pub kind: ImportKind,
    pub imported_count: u32,
    pub skipped_duplicates: u32,
}

impl From<core::ImportSummary> for ImportSummary {
    fn from(s: core::ImportSummary) -> Self {
        Self {
            kind: s.kind.into(),
            imported_count: u32::try_from(s.imported_count).unwrap_or(u32::MAX),
            skipped_duplicates: u32::try_from(s.skipped_duplicates).unwrap_or(u32::MAX),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OcrTextBlock {
    pub text: String,
    pub x_milli: i32,
    pub y_milli: i32,
    pub width_milli: i32,
    pub height_milli: i32,
    pub confidence_milli: i32,
}

impl From<OcrTextBlock> for core::OcrTextBlock {
    fn from(b: OcrTextBlock) -> Self {
        Self {
            text: b.text,
            x_milli: b.x_milli,
            y_milli: b.y_milli,
            width_milli: b.width_milli,
            height_milli: b.height_milli,
            confidence_milli: b.confidence_milli,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LubeLoggerCsvExports {
    pub fuel_csv: String,
    pub service_csv: String,
    pub repairs_csv: String,
    pub upgrades_csv: String,
    pub odometer_csv: String,
}

impl From<core::LubeLoggerCsvExports> for LubeLoggerCsvExports {
    fn from(e: core::LubeLoggerCsvExports) -> Self {
        Self {
            fuel_csv: e.fuel_csv,
            service_csv: e.service_csv,
            repairs_csv: e.repairs_csv,
            upgrades_csv: e.upgrades_csv,
            odometer_csv: e.odometer_csv,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct JsonImportSummary {
    pub vehicle_id: i64,
    pub created_vehicle: bool,
    pub imported_service_records: u32,
    pub imported_odometer_entries: u32,
    pub imported_fuel_entries: u32,
    pub imported_maintenance_rules: u32,
    pub imported_modifications: u32,
    pub skipped_duplicates: u32,
}

impl From<core::JsonImportSummary> for JsonImportSummary {
    fn from(s: core::JsonImportSummary) -> Self {
        Self {
            vehicle_id: s.vehicle_id,
            created_vehicle: s.created_vehicle,
            imported_service_records: u32::try_from(s.imported_service_records).unwrap_or(u32::MAX),
            imported_odometer_entries: u32::try_from(s.imported_odometer_entries)
                .unwrap_or(u32::MAX),
            imported_fuel_entries: u32::try_from(s.imported_fuel_entries).unwrap_or(u32::MAX),
            imported_maintenance_rules: u32::try_from(s.imported_maintenance_rules)
                .unwrap_or(u32::MAX),
            imported_modifications: u32::try_from(s.imported_modifications).unwrap_or(u32::MAX),
            skipped_duplicates: u32::try_from(s.skipped_duplicates).unwrap_or(u32::MAX),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ParsedFuelReceipt {
    pub total_cost_cents: Option<i64>,
    pub volume_milliunits: Option<i64>,
    pub unit_price_milliunits: Option<i64>,
    pub odometer: Option<i64>,
    pub date: Option<String>,
    pub math_consistent: Option<bool>,
}

impl From<core::ParsedFuelReceipt> for ParsedFuelReceipt {
    fn from(r: core::ParsedFuelReceipt) -> Self {
        Self {
            total_cost_cents: r.total_cost_cents,
            volume_milliunits: r.volume_milliunits,
            unit_price_milliunits: r.unit_price_milliunits,
            odometer: r.odometer,
            date: r.date,
            math_consistent: r.math_consistent,
        }
    }
}

#[uniffi::export]
pub fn today_iso_date() -> String {
    core::today_iso_date()
}

#[uniffi::export]
pub fn default_due_thresholds() -> DueThresholds {
    core::DueThresholds::default().into()
}

#[uniffi::export]
pub fn current_schema_version() -> u32 {
    core::CURRENT_SCHEMA_VERSION
}

#[uniffi::export]
pub fn parse_fuel_receipt(raw_text: String) -> ParsedFuelReceipt {
    core::parse_fuel_receipt(&raw_text).into()
}

#[uniffi::export]
pub fn parse_fuel_receipt_blocks(blocks: Vec<OcrTextBlock>) -> ParsedFuelReceipt {
    let core_blocks: Vec<core::OcrTextBlock> = blocks.into_iter().map(Into::into).collect();
    core::parse_fuel_receipt_blocks(&core_blocks).into()
}

#[uniffi::export]
pub fn effective_unit_price_milliunits(
    total_cost_cents: i64,
    volume_milliunits: i64,
) -> Option<i64> {
    core::effective_unit_price_milliunits(total_cost_cents, volume_milliunits)
}

#[uniffi::export]
pub fn preview_calendar_occurrences(
    anchor_date: String,
    value: i64,
    unit: CalendarIntervalUnit,
    count: u32,
) -> Result<Vec<String>, FfiError> {
    Ok(core::preview_calendar_occurrences(
        &anchor_date,
        value,
        unit.into(),
        count,
    )?)
}

#[uniffi::export]
pub fn advance_calendar_anchor_on_completion(
    anchor_date: String,
    value: i64,
    unit: CalendarIntervalUnit,
    completed_date: String,
) -> Result<String, FfiError> {
    Ok(core::advance_calendar_anchor_on_completion(
        &anchor_date,
        value,
        unit.into(),
        &completed_date,
    )?)
}

#[uniffi::export]
pub fn effective_reminder_lead_days(
    rule: MaintenanceRule,
    default_lead_days: i64,
) -> Result<Option<i64>, FfiError> {
    let core_rule: core::MaintenanceRule = rule.into();
    Ok(core::effective_reminder_lead_days(
        &core_rule,
        default_lead_days,
    )?)
}

#[derive(Debug, uniffi::Object)]
pub struct OpenDiffDatabase {
    inner: Mutex<core::Database>,
}

impl OpenDiffDatabase {
    fn lock_db(&self) -> Result<MutexGuard<'_, core::Database>, FfiError> {
        self.inner.lock().map_err(|err| FfiError::LockPoisoned {
            message: err.to_string(),
        })
    }
}

#[uniffi::export]
impl OpenDiffDatabase {
    #[uniffi::constructor]
    pub fn open(path: String) -> Result<Self, FfiError> {
        let db = core::Database::open(path)?;
        Ok(Self {
            inner: Mutex::new(db),
        })
    }

    #[uniffi::constructor]
    pub fn open_in_memory() -> Result<Self, FfiError> {
        let db = core::Database::open_in_memory()?;
        Ok(Self {
            inner: Mutex::new(db),
        })
    }

    pub fn schema_version(&self) -> Result<u32, FfiError> {
        let db = self.lock_db()?;
        Ok(db.schema_version()?)
    }

    pub fn pragma_status(&self) -> Result<PragmaStatus, FfiError> {
        let db = self.lock_db()?;
        Ok(db.pragma_status()?.into())
    }

    // -------------------------------------------------------------------------
    // Vehicles
    // -------------------------------------------------------------------------

    pub fn create_vehicle(&self, input: NewVehicle) -> Result<Vehicle, FfiError> {
        let db = self.lock_db()?;
        let core_input: core::NewVehicle = input.into();
        Ok(db.create_vehicle(&core_input)?.into())
    }

    pub fn get_vehicle(&self, id: i64) -> Result<Vehicle, FfiError> {
        let db = self.lock_db()?;
        Ok(db.get_vehicle(id)?.into())
    }

    pub fn list_vehicles(&self) -> Result<Vec<Vehicle>, FfiError> {
        let db = self.lock_db()?;
        Ok(db.list_vehicles()?.into_iter().map(Into::into).collect())
    }

    pub fn update_vehicle(&self, id: i64, input: UpdateVehicle) -> Result<Vehicle, FfiError> {
        let db = self.lock_db()?;
        let core_input: core::UpdateVehicle = input.into();
        Ok(db.update_vehicle(id, &core_input)?.into())
    }

    pub fn delete_vehicle(&self, id: i64) -> Result<(), FfiError> {
        let db = self.lock_db()?;
        Ok(db.delete_vehicle(id)?)
    }

    // -------------------------------------------------------------------------
    // Service Records
    // -------------------------------------------------------------------------

    pub fn create_service_record(
        &self,
        input: NewServiceRecord,
    ) -> Result<ServiceRecord, FfiError> {
        let db = self.lock_db()?;
        let core_input: core::NewServiceRecord = input.into();
        Ok(db.create_service_record(&core_input)?.into())
    }

    pub fn get_service_record(&self, id: i64) -> Result<ServiceRecord, FfiError> {
        let db = self.lock_db()?;
        Ok(db.get_service_record(id)?.into())
    }

    pub fn list_service_records(&self, vehicle_id: i64) -> Result<Vec<ServiceRecord>, FfiError> {
        let db = self.lock_db()?;
        Ok(db
            .list_service_records(vehicle_id)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn update_service_record(
        &self,
        id: i64,
        input: UpdateServiceRecord,
    ) -> Result<ServiceRecord, FfiError> {
        let db = self.lock_db()?;
        let core_input: core::UpdateServiceRecord = input.into();
        Ok(db.update_service_record(id, &core_input)?.into())
    }

    pub fn delete_service_record(&self, id: i64) -> Result<(), FfiError> {
        let db = self.lock_db()?;
        Ok(db.delete_service_record(id)?)
    }

    // -------------------------------------------------------------------------
    // Odometer Entries
    // -------------------------------------------------------------------------

    pub fn create_odometer_entry(
        &self,
        input: NewOdometerEntry,
    ) -> Result<OdometerEntry, FfiError> {
        let db = self.lock_db()?;
        let core_input: core::NewOdometerEntry = input.into();
        Ok(db.create_odometer_entry(&core_input)?.into())
    }

    pub fn get_odometer_entry(&self, id: i64) -> Result<OdometerEntry, FfiError> {
        let db = self.lock_db()?;
        Ok(db.get_odometer_entry(id)?.into())
    }

    pub fn list_odometer_entries(&self, vehicle_id: i64) -> Result<Vec<OdometerEntry>, FfiError> {
        let db = self.lock_db()?;
        Ok(db
            .list_odometer_entries(vehicle_id)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn update_odometer_entry(
        &self,
        id: i64,
        input: UpdateOdometerEntry,
    ) -> Result<OdometerEntry, FfiError> {
        let db = self.lock_db()?;
        let core_input: core::UpdateOdometerEntry = input.into();
        Ok(db.update_odometer_entry(id, &core_input)?.into())
    }

    pub fn delete_odometer_entry(&self, id: i64) -> Result<(), FfiError> {
        let db = self.lock_db()?;
        Ok(db.delete_odometer_entry(id)?)
    }

    // -------------------------------------------------------------------------
    // Fuel Entries
    // -------------------------------------------------------------------------

    pub fn create_fuel_entry(&self, input: NewFuelEntry) -> Result<FuelEntry, FfiError> {
        let db = self.lock_db()?;
        let core_input: core::NewFuelEntry = input.into();
        Ok(db.create_fuel_entry(&core_input)?.into())
    }

    pub fn get_fuel_entry(&self, id: i64) -> Result<FuelEntry, FfiError> {
        let db = self.lock_db()?;
        Ok(db.get_fuel_entry(id)?.into())
    }

    pub fn list_fuel_entries(&self, vehicle_id: i64) -> Result<Vec<FuelEntry>, FfiError> {
        let db = self.lock_db()?;
        Ok(db
            .list_fuel_entries(vehicle_id)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn update_fuel_entry(
        &self,
        id: i64,
        input: UpdateFuelEntry,
    ) -> Result<FuelEntry, FfiError> {
        let db = self.lock_db()?;
        let core_input: core::UpdateFuelEntry = input.into();
        Ok(db.update_fuel_entry(id, &core_input)?.into())
    }

    pub fn delete_fuel_entry(&self, id: i64) -> Result<(), FfiError> {
        let db = self.lock_db()?;
        Ok(db.delete_fuel_entry(id)?)
    }

    // -------------------------------------------------------------------------
    // Maintenance Rules
    // -------------------------------------------------------------------------

    pub fn create_maintenance_rule(
        &self,
        input: NewMaintenanceRule,
    ) -> Result<MaintenanceRule, FfiError> {
        let db = self.lock_db()?;
        let core_input: core::NewMaintenanceRule = input.into();
        Ok(db.create_maintenance_rule(&core_input)?.into())
    }

    pub fn get_maintenance_rule(&self, id: i64) -> Result<MaintenanceRule, FfiError> {
        let db = self.lock_db()?;
        Ok(db.get_maintenance_rule(id)?.into())
    }

    pub fn list_maintenance_rules(
        &self,
        vehicle_id: i64,
    ) -> Result<Vec<MaintenanceRule>, FfiError> {
        let db = self.lock_db()?;
        Ok(db
            .list_maintenance_rules(vehicle_id)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn update_maintenance_rule(
        &self,
        id: i64,
        input: UpdateMaintenanceRule,
    ) -> Result<MaintenanceRule, FfiError> {
        let db = self.lock_db()?;
        let core_input: core::UpdateMaintenanceRule = input.into();
        Ok(db.update_maintenance_rule(id, &core_input)?.into())
    }

    pub fn delete_maintenance_rule(&self, id: i64) -> Result<(), FfiError> {
        let db = self.lock_db()?;
        Ok(db.delete_maintenance_rule(id)?)
    }

    // -------------------------------------------------------------------------
    // Modifications & Build Log
    // -------------------------------------------------------------------------

    pub fn create_modification(&self, input: NewModification) -> Result<Modification, FfiError> {
        let db = self.lock_db()?;
        let core_input: core::NewModification = input.into();
        Ok(db.create_modification(&core_input)?.into())
    }

    pub fn create_modification_with_rule(
        &self,
        input: NewModification,
        linked_rule: Option<NewLinkedMaintenanceRule>,
    ) -> Result<LinkedModificationResult, FfiError> {
        let db = self.lock_db()?;
        let (modification, maintenance_rule) =
            db.create_modification_with_rule(input.into(), linked_rule.map(Into::into))?;
        Ok(LinkedModificationResult {
            modification: modification.into(),
            maintenance_rule: maintenance_rule.map(Into::into),
        })
    }

    pub fn get_modification(&self, id: i64) -> Result<Modification, FfiError> {
        let db = self.lock_db()?;
        Ok(db.get_modification(id)?.into())
    }

    pub fn list_modifications(&self, vehicle_id: i64) -> Result<Vec<Modification>, FfiError> {
        let db = self.lock_db()?;
        Ok(db
            .list_modifications(vehicle_id)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn list_modifications_by_category(
        &self,
        vehicle_id: i64,
        category: String,
    ) -> Result<Vec<Modification>, FfiError> {
        let db = self.lock_db()?;
        Ok(db
            .list_modifications_by_category(vehicle_id, &category)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn update_modification(
        &self,
        id: i64,
        input: UpdateModification,
    ) -> Result<Modification, FfiError> {
        let db = self.lock_db()?;
        let core_input: core::UpdateModification = input.into();
        Ok(db.update_modification(id, &core_input)?.into())
    }

    pub fn delete_modification(&self, id: i64) -> Result<(), FfiError> {
        let db = self.lock_db()?;
        Ok(db.delete_modification(id)?)
    }

    pub fn build_cost_summary(&self, vehicle_id: i64) -> Result<BuildCostSummary, FfiError> {
        let db = self.lock_db()?;
        Ok(db.build_cost_summary(vehicle_id)?.into())
    }

    // -------------------------------------------------------------------------
    // Domain Evaluations, Analytics & CSV Import
    // -------------------------------------------------------------------------

    pub fn current_odometer(&self, vehicle_id: i64) -> Result<Option<i64>, FfiError> {
        let db = self.lock_db()?;
        Ok(db.current_odometer(vehicle_id)?)
    }

    pub fn evaluate_maintenance(
        &self,
        vehicle_id: i64,
        reference_date: String,
        odometer_override: Option<i64>,
    ) -> Result<Vec<MaintenanceEvaluation>, FfiError> {
        let db = self.lock_db()?;
        Ok(db
            .evaluate_maintenance(vehicle_id, &reference_date, odometer_override)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn evaluate_maintenance_with_thresholds(
        &self,
        vehicle_id: i64,
        reference_date: String,
        odometer_override: Option<i64>,
        thresholds: DueThresholds,
    ) -> Result<Vec<MaintenanceEvaluation>, FfiError> {
        let db = self.lock_db()?;
        Ok(db
            .evaluate_maintenance_with_thresholds(
                vehicle_id,
                &reference_date,
                odometer_override,
                thresholds.into(),
            )?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn fuel_economy_stats(&self, vehicle_id: i64) -> Result<FuelEconomyStats, FfiError> {
        let db = self.lock_db()?;
        Ok(db.fuel_economy_stats(vehicle_id)?.into())
    }

    pub fn get_vehicle_snapshot(
        &self,
        vehicle_id: i64,
    ) -> Result<VehicleDashboardSnapshot, FfiError> {
        let db = self.lock_db()?;
        Ok(db.vehicle_dashboard_snapshot(vehicle_id)?.into())
    }

    pub fn get_vehicle_snapshot_as_of(
        &self,
        vehicle_id: i64,
        reference_date: String,
    ) -> Result<VehicleDashboardSnapshot, FfiError> {
        let db = self.lock_db()?;
        Ok(db
            .vehicle_dashboard_snapshot_as_of(vehicle_id, &reference_date)?
            .into())
    }

    pub fn get_app_snapshot(
        &self,
        active_vehicle_id: Option<i64>,
    ) -> Result<AppBootstrapSnapshot, FfiError> {
        let db = self.lock_db()?;
        Ok(db.app_bootstrap_snapshot(active_vehicle_id)?.into())
    }

    pub fn get_app_snapshot_as_of(
        &self,
        active_vehicle_id: Option<i64>,
        reference_date: String,
    ) -> Result<AppBootstrapSnapshot, FfiError> {
        let db = self.lock_db()?;
        Ok(db
            .app_bootstrap_snapshot_as_of(active_vehicle_id, &reference_date)?
            .into())
    }

    pub fn import_lubelogger_csv(
        &self,
        vehicle_id: i64,
        csv_data: Vec<u8>,
        kind_override: Option<ImportKind>,
    ) -> Result<ImportSummary, FfiError> {
        let mut db = self.lock_db()?;
        Ok(db
            .import_lubelogger_csv(
                vehicle_id,
                csv_data.as_slice(),
                kind_override.map(Into::into),
            )?
            .into())
    }

    pub fn import_lubelogger_csv_file(
        &self,
        vehicle_id: i64,
        path: String,
        kind_override: Option<ImportKind>,
    ) -> Result<ImportSummary, FfiError> {
        let mut db = self.lock_db()?;
        Ok(db
            .import_lubelogger_csv_file(vehicle_id, path, kind_override.map(Into::into))?
            .into())
    }

    // -------------------------------------------------------------------------
    // Build & Service Sheet Export
    // -------------------------------------------------------------------------

    pub fn export_vehicle_markdown(&self, vehicle_id: i64) -> Result<String, FfiError> {
        let db = self.lock_db()?;
        Ok(db.export_vehicle_markdown(vehicle_id)?)
    }

    pub fn export_vehicle_json(&self, vehicle_id: i64) -> Result<String, FfiError> {
        let db = self.lock_db()?;
        Ok(db.export_vehicle_json(vehicle_id)?)
    }

    pub fn export_vehicle_pdf(&self, vehicle_id: i64) -> Result<Vec<u8>, FfiError> {
        let db = self.lock_db()?;
        Ok(db.export_vehicle_pdf(vehicle_id)?)
    }

    pub fn export_vehicle_unified_csv(&self, vehicle_id: i64) -> Result<String, FfiError> {
        let db = self.lock_db()?;
        Ok(db.export_vehicle_unified_csv(vehicle_id)?)
    }

    pub fn export_lubelogger_csvs(
        &self,
        vehicle_id: i64,
    ) -> Result<LubeLoggerCsvExports, FfiError> {
        let db = self.lock_db()?;
        Ok(db.export_lubelogger_csvs(vehicle_id)?.into())
    }

    pub fn import_vehicle_json(&self, json_data: String) -> Result<JsonImportSummary, FfiError> {
        let mut db = self.lock_db()?;
        Ok(db.import_vehicle_json(&json_data)?.into())
    }
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::panic::{AssertUnwindSafe, catch_unwind};
    use std::path::Path;

    use tempfile::tempdir;

    use super::*;

    fn assert_no_sidecars(db_path: &Path) {
        for suffix in ["-wal", "-shm", "-journal"] {
            let sidecar = format!("{}{suffix}", db_path.display());
            assert!(
                !Path::new(&sidecar).exists(),
                "unexpected SQLite sidecar file found at {sidecar}"
            );
        }
    }

    #[test]
    fn ffi_end_to_end_crud_maintenance_fuel_and_import_against_tempfile() {
        let dir = tempdir().expect("create tempdir");
        let db_path = dir.path().join("ffi_test.sqlite");
        let csv_path = dir.path().join("lubelogger_fuel.csv");

        let (car_id, sr_id, odom_id, f1_id, rule_id, mod_id) = {
            let db =
                OpenDiffDatabase::open(db_path.to_string_lossy().into_owned()).expect("open db");
            assert_eq!(
                db.schema_version().expect("schema version"),
                current_schema_version()
            );
            let status = db.pragma_status().expect("pragma status");
            assert_eq!(status.journal_mode.to_lowercase(), "delete");
            assert_eq!(status.synchronous, 2);
            assert!(status.foreign_keys);
            assert_eq!(status.user_version, current_schema_version());

            // Vehicle CRUD (including nullable year for equipment & appearance badge)
            let car = db
                .create_vehicle(NewVehicle {
                    year: Some(2021),
                    make: "Subaru".to_owned(),
                    model: "Outback".to_owned(),
                    license_plate: Some("FFI-001".to_owned()),
                    vin: Some("4S4BTANC0M3123456".to_owned()),
                    notes: Some("Primary car".to_owned()),
                    icon: "suv".to_owned(),
                    color_hex: "#15803d".to_owned(),
                })
                .expect("create vehicle");
            assert_eq!(car.icon, "suv");
            assert_eq!(car.color_hex, "#15803D");

            let mower = db
                .create_vehicle(NewVehicle {
                    year: None,
                    make: "Honda".to_owned(),
                    model: "HRX217".to_owned(),
                    license_plate: None,
                    vin: None,
                    notes: None,
                    icon: "push_mower".to_owned(),
                    color_hex: "#DC2626".to_owned(),
                })
                .expect("create equipment");
            assert_eq!(db.list_vehicles().expect("list vehicles").len(), 2);

            let fetched_car = db.get_vehicle(car.id).expect("get car");
            assert_eq!(fetched_car, car);

            let updated_car = db
                .update_vehicle(
                    car.id,
                    UpdateVehicle {
                        year: Some(2022),
                        make: "Subaru".to_owned(),
                        model: "Outback Wilderness".to_owned(),
                        license_plate: Some("FFI-002".to_owned()),
                        vin: car.vin.clone(),
                        notes: None,
                        icon: "🚙".to_owned(),
                        color_hex: "#2563eb".to_owned(),
                    },
                )
                .expect("update car");
            assert_eq!(updated_car.year, Some(2022));
            assert_eq!(updated_car.model, "Outback Wilderness");
            assert_eq!(updated_car.icon, "🚙");
            assert_eq!(updated_car.color_hex, "#2563EB");

            db.delete_vehicle(mower.id).expect("delete mower");
            assert_eq!(db.list_vehicles().expect("list vehicles").len(), 1);

            // ServiceRecord CRUD
            let sr = db
                .create_service_record(NewServiceRecord {
                    vehicle_id: car.id,
                    date: "2026-01-01".to_owned(),
                    odometer: 40_000,
                    description: "Oil change".to_owned(),
                    cost_cents: 8500,
                    category: Some("Maintenance".to_owned()),
                    notes: None,
                    kind: ServiceKind::Service,
                })
                .expect("create sr");
            assert_eq!(sr.kind, ServiceKind::Service);
            let sr_updated = db
                .update_service_record(
                    sr.id,
                    UpdateServiceRecord {
                        date: "2026-01-01".to_owned(),
                        odometer: 40_000,
                        description: "Synthetic oil change".to_owned(),
                        cost_cents: 9000,
                        category: Some("Maintenance".to_owned()),
                        notes: Some("0W-20".to_owned()),
                        kind: ServiceKind::Repair,
                    },
                )
                .expect("update sr");
            assert_eq!(sr_updated.cost_cents, 9000);
            assert_eq!(sr_updated.kind, ServiceKind::Repair);
            assert_eq!(db.get_service_record(sr.id).expect("get sr"), sr_updated);
            assert_eq!(db.list_service_records(car.id).expect("list sr").len(), 1);

            // OdometerEntry CRUD
            let odom = db
                .create_odometer_entry(NewOdometerEntry {
                    vehicle_id: car.id,
                    date: "2026-03-01".to_owned(),
                    odometer: 44_650,
                    notes: None,
                })
                .expect("create odom");
            let odom_updated = db
                .update_odometer_entry(
                    odom.id,
                    UpdateOdometerEntry {
                        date: "2026-03-01".to_owned(),
                        odometer: 44_700,
                        notes: Some("Corrected".to_owned()),
                    },
                )
                .expect("update odom");
            assert_eq!(odom_updated.odometer, 44_700);
            assert_eq!(
                db.get_odometer_entry(odom.id).expect("get odom"),
                odom_updated
            );
            assert_eq!(
                db.list_odometer_entries(car.id).expect("list odom").len(),
                1
            );

            // FuelEntry CRUD (plus economy calculation: 300 / 10.000 = 30.00)
            let f1 = db
                .create_fuel_entry(NewFuelEntry {
                    vehicle_id: car.id,
                    date: "2026-01-01".to_owned(),
                    odometer: Some(40_000),
                    fuel_milliunits: 12_000,
                    cost_cents: 4200,
                    is_full_tank: true,
                    missed_fill_up: false,
                    notes: None,
                })
                .expect("create f1");
            let f2 = db
                .create_fuel_entry(NewFuelEntry {
                    vehicle_id: car.id,
                    date: "2026-02-01".to_owned(),
                    odometer: Some(40_300),
                    fuel_milliunits: 10_000,
                    cost_cents: 3600,
                    is_full_tank: true,
                    missed_fill_up: false,
                    notes: None,
                })
                .expect("create f2");
            let f2_updated = db
                .update_fuel_entry(
                    f2.id,
                    UpdateFuelEntry {
                        date: "2026-02-01".to_owned(),
                        odometer: Some(40_300),
                        fuel_milliunits: 10_000,
                        cost_cents: 3650,
                        is_full_tank: true,
                        missed_fill_up: false,
                        notes: Some("Shell".to_owned()),
                    },
                )
                .expect("update f2");
            assert_eq!(db.get_fuel_entry(f2.id).expect("get f2"), f2_updated);
            assert_eq!(db.list_fuel_entries(car.id).expect("list fuel").len(), 2);

            let stats = db.fuel_economy_stats(car.id).expect("fuel stats");
            assert_eq!(stats.entry_count, 2);
            assert_eq!(stats.overall_economy_hundredths, Some(3000));
            assert_eq!(stats.segments.len(), 1);
            assert_eq!(stats.segments[0].fill_count, 1);

            // MaintenanceRule CRUD & evaluation
            let rule = db
                .create_maintenance_rule(NewMaintenanceRule {
                    vehicle_id: car.id,
                    name: "Oil Change".to_owned(),
                    interval_odometer: Some(5000),
                    interval_days: Some(180),
                    last_completed_date: Some("2026-01-01".to_owned()),
                    last_completed_odometer: Some(40_000),
                    notes: None,
                    notifications_enabled: true,
                    countdown_display: CountdownDisplay::Miles,
                    calendar_interval_value: None,
                    calendar_interval_unit: None,
                    calendar_anchor_date: None,
                    reminder_lead_days: None,
                })
                .expect("create rule");
            assert!(rule.notifications_enabled);
            assert_eq!(rule.countdown_display, CountdownDisplay::Miles);
            let rule_updated = db
                .update_maintenance_rule(
                    rule.id,
                    UpdateMaintenanceRule {
                        name: "Synthetic Oil Change".to_owned(),
                        interval_odometer: Some(5000),
                        interval_days: Some(180),
                        last_completed_date: Some("2026-01-01".to_owned()),
                        last_completed_odometer: Some(40_000),
                        notes: Some("Every 5k".to_owned()),
                        notifications_enabled: false,
                        countdown_display: CountdownDisplay::Days,
                        calendar_interval_value: None,
                        calendar_interval_unit: None,
                        calendar_anchor_date: None,
                        reminder_lead_days: None,
                    },
                )
                .expect("update rule");
            assert!(!rule_updated.notifications_enabled);
            assert_eq!(rule_updated.countdown_display, CountdownDisplay::Days);
            assert_eq!(
                db.get_maintenance_rule(rule.id).expect("get rule"),
                rule_updated
            );
            assert_eq!(
                db.list_maintenance_rules(car.id).expect("list rules").len(),
                1
            );

            // Modification CRUD & BuildCostSummary
            let modification = db
                .create_modification(NewModification {
                    vehicle_id: car.id,
                    part_name: "All-Terrain Tires".to_owned(),
                    brand: Some("Falken".to_owned()),
                    category: "Wheels & Tires".to_owned(),
                    install_date: "2026-02-20".to_owned(),
                    install_odometer: Some(44_200),
                    cost_cents: 82_000,
                    notes: Some("Wildpeak A/T Trail".to_owned()),
                    maintenance_rule_id: None,
                })
                .expect("create mod");
            let mod_updated = db
                .update_modification(
                    modification.id,
                    UpdateModification {
                        part_name: "Wildpeak A/T Trail Set".to_owned(),
                        brand: Some("Falken".to_owned()),
                        category: "Wheels & Tires".to_owned(),
                        install_date: "2026-02-20".to_owned(),
                        install_odometer: Some(44_200),
                        cost_cents: 85_000,
                        notes: Some("Includes alignment".to_owned()),
                        maintenance_rule_id: None,
                    },
                )
                .expect("update mod");
            assert_eq!(
                db.get_modification(modification.id).expect("get mod"),
                mod_updated
            );
            assert_eq!(
                db.list_modifications_by_category(car.id, "Wheels & Tires".to_owned())
                    .expect("list mods by category")
                    .len(),
                1
            );
            let build_summary = db.build_cost_summary(car.id).expect("build summary");
            assert_eq!(build_summary.total_cost_cents, 85_000);
            assert_eq!(build_summary.mod_count, 1);
            assert_eq!(
                build_summary.by_category,
                vec![BuildCategoryCost {
                    category: "Wheels & Tires".to_owned(),
                    total_cost_cents: 85_000,
                    mod_count: 1,
                }]
            );

            assert_eq!(
                db.current_odometer(car.id).expect("current odom"),
                Some(44_700)
            );
            let due_soon = db
                .evaluate_maintenance(car.id, "2026-03-01".to_owned(), None)
                .expect("evaluate default");
            assert_eq!(due_soon.len(), 1);
            assert_eq!(due_soon[0].status, DueStatus::DueSoon);
            assert_eq!(due_soon[0].odometer_remaining, Some(300));

            let custom_ok = db
                .evaluate_maintenance_with_thresholds(
                    car.id,
                    "2026-03-01".to_owned(),
                    None,
                    DueThresholds {
                        odometer_units: 200,
                        days: 14,
                    },
                )
                .expect("evaluate custom");
            assert_eq!(custom_ok[0].status, DueStatus::Ok);

            // CSV import (bytes + file + idempotent re-import)
            let inline_csv = b"Date,Odometer,Notes\n03/05/2026,\"44,800\",Quick check\n".to_vec();
            let bytes_import = db
                .import_lubelogger_csv(car.id, inline_csv, None)
                .expect("import csv bytes");
            assert_eq!(bytes_import.kind, ImportKind::Odometer);
            assert_eq!(bytes_import.imported_count, 1);
            assert_eq!(bytes_import.skipped_duplicates, 0);

            fs::write(
                &csv_path,
                "Date,Odometer,FuelConsumed,Cost,IsFillToFull,MissedFuelUp,Notes\n\
                 03/10/2026,40600,10.00,$35.00,True,False,Imported fill\n",
            )
            .expect("write csv file");
            let file_import = db
                .import_lubelogger_csv_file(
                    car.id,
                    csv_path.to_string_lossy().into_owned(),
                    Some(ImportKind::Fuel),
                )
                .expect("import csv file");
            assert_eq!(file_import.kind, ImportKind::Fuel);
            assert_eq!(file_import.imported_count, 1);
            assert_eq!(file_import.skipped_duplicates, 0);

            let file_reimport = db
                .import_lubelogger_csv_file(car.id, csv_path.to_string_lossy().into_owned(), None)
                .expect("reimport csv file");
            assert_eq!(file_reimport.imported_count, 0);
            assert_eq!(file_reimport.skipped_duplicates, 1);

            let repairs_csv = b"Date,Odometer,Description,Cost,Notes\n03/08/2026,44900,Wheel Bearing,$310.00,Front left\n".to_vec();
            let repairs_import = db
                .import_lubelogger_csv(car.id, repairs_csv, Some(ImportKind::Repair))
                .expect("import repairs csv");
            assert_eq!(repairs_import.kind, ImportKind::Repair);
            assert_eq!(repairs_import.imported_count, 1);
            let ll = db
                .export_lubelogger_csvs(car.id)
                .expect("export lubelogger");
            assert!(ll.repairs_csv.contains("Wheel Bearing"));

            assert_no_sidecars(&db_path);
            (car.id, sr.id, odom.id, f1.id, rule.id, modification.id)
        };

        // Reopen from disk to confirm persistence, test individual deletes & FK cascade.
        let reopened =
            OpenDiffDatabase::open(db_path.to_string_lossy().into_owned()).expect("reopen db");
        let reopened_vehicles = reopened.list_vehicles().expect("vehicles");
        assert_eq!(reopened_vehicles.len(), 1);
        assert_eq!(reopened_vehicles[0].icon, "🚙");
        assert_eq!(reopened_vehicles[0].color_hex, "#2563EB");
        assert_eq!(
            reopened
                .list_service_records(car_id)
                .expect("services")
                .len(),
            2
        );
        assert_eq!(
            reopened.list_odometer_entries(car_id).expect("odoms").len(),
            2
        );
        assert_eq!(reopened.list_fuel_entries(car_id).expect("fuels").len(), 3);
        let reopened_rules = reopened.list_maintenance_rules(car_id).expect("rules");
        assert_eq!(reopened_rules.len(), 1);
        assert!(!reopened_rules[0].notifications_enabled);
        assert_eq!(reopened_rules[0].countdown_display, CountdownDisplay::Days);
        assert_eq!(reopened.list_modifications(car_id).expect("mods").len(), 1);

        reopened.delete_service_record(sr_id).expect("delete sr");
        reopened
            .delete_odometer_entry(odom_id)
            .expect("delete odom");
        reopened.delete_fuel_entry(f1_id).expect("delete f1");
        reopened
            .delete_maintenance_rule(rule_id)
            .expect("delete rule");
        reopened.delete_modification(mod_id).expect("delete mod");

        // Deleting remaining parent vehicle cascades remaining imported entries.
        reopened.delete_vehicle(car_id).expect("cascade delete");
        assert!(reopened.list_vehicles().expect("vehicles").is_empty());
        assert!(matches!(
            reopened.current_odometer(car_id),
            Err(FfiError::NotFound { entity, .. }) if entity == "Vehicle"
        ));

        assert_no_sidecars(&db_path);
    }

    #[test]
    fn ffi_propagates_typed_errors_and_handles_lock_poisoning() {
        assert_eq!(current_schema_version(), 9);
        assert_eq!(
            default_due_thresholds(),
            DueThresholds {
                odometer_units: 500,
                days: 14,
            }
        );
        assert_eq!(today_iso_date().len(), 10);

        let db = OpenDiffDatabase::open_in_memory().expect("open in memory");

        let not_found = db.get_vehicle(999).expect_err("missing vehicle");
        assert_eq!(
            not_found,
            FfiError::NotFound {
                entity: "Vehicle".to_owned(),
                id: 999,
            }
        );

        let bad_year = db
            .create_vehicle(NewVehicle {
                year: Some(1800),
                make: "Ford".to_owned(),
                model: "Model A".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: core::DEFAULT_VEHICLE_ICON.to_owned(),
                color_hex: core::DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
            })
            .expect_err("invalid year");
        assert!(matches!(bad_year, FfiError::Validation { field, .. } if field == "year"));

        let bad_color = db
            .create_vehicle(NewVehicle {
                year: Some(2020),
                make: "Ford".to_owned(),
                model: "Mustang".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: "coupe".to_owned(),
                color_hex: "not-hex".to_owned(),
            })
            .expect_err("invalid color hex");
        assert!(matches!(bad_color, FfiError::Validation { field, .. } if field == "color_hex"));

        let car = db
            .create_vehicle(NewVehicle {
                year: None,
                make: "Honda".to_owned(),
                model: "EU2200i".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: core::DEFAULT_VEHICLE_ICON.to_owned(),
                color_hex: core::DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
            })
            .expect("create equipment");

        let bad_date = db
            .create_service_record(NewServiceRecord {
                vehicle_id: car.id,
                date: "03/15/2026".to_owned(),
                odometer: 100,
                description: "Oil change".to_owned(),
                cost_cents: 1500,
                category: None,
                notes: None,
                kind: ServiceKind::Service,
            })
            .expect_err("bad date");
        assert_eq!(
            bad_date,
            FfiError::InvalidDate {
                value: "03/15/2026".to_owned()
            }
        );

        let neg_cost = db
            .create_fuel_entry(NewFuelEntry {
                vehicle_id: car.id,
                date: "2026-03-15".to_owned(),
                odometer: Some(100),
                fuel_milliunits: 1000,
                cost_cents: -50,
                is_full_tank: true,
                missed_fill_up: false,
                notes: None,
            })
            .expect_err("negative cost");
        assert_eq!(
            neg_cost,
            FfiError::NegativeValue {
                field: "cost_cents".to_owned(),
                value: -50,
            }
        );

        let bad_csv = db
            .import_lubelogger_csv(
                car.id,
                b"Date,Odometer,Notes\n2026-03-15,not-a-number,bad\n".to_vec(),
                None,
            )
            .expect_err("bad csv row");
        assert!(matches!(bad_csv, FfiError::CsvImport { row: 2, .. }));

        // Verify Mutex poisoning returns FfiError::LockPoisoned instead of panicking.
        let _ = catch_unwind(AssertUnwindSafe(|| {
            let _guard = db.inner.lock().expect("lock mutex");
            panic!("simulated panic while holding mutex");
        }));
        let poisoned = db.list_vehicles().expect_err("poisoned lock error");
        assert!(matches!(poisoned, FfiError::LockPoisoned { .. }));
    }

    #[test]
    fn ffi_parses_fuel_receipt_with_cross_validation() {
        let consistent = parse_fuel_receipt(
            "SALE $ 48.72\nGALLONS 13.924\nPRICE/GAL $3.49 9/10\nDATE 03/15/2026\nODO 45,120"
                .to_owned(),
        );
        assert_eq!(
            consistent,
            ParsedFuelReceipt {
                total_cost_cents: Some(4872),
                volume_milliunits: Some(13924),
                unit_price_milliunits: Some(3499),
                odometer: Some(45120),
                date: Some("2026-03-15".to_owned()),
                math_consistent: Some(true),
            }
        );

        let mismatch = parse_fuel_receipt("TOTAL $55.00\nGAL 12.000\nPRICE/GAL $3.500".to_owned());
        assert_eq!(mismatch.total_cost_cents, Some(5500));
        assert_eq!(mismatch.volume_milliunits, Some(12000));
        assert_eq!(mismatch.unit_price_milliunits, Some(3500));
        assert_eq!(mismatch.math_consistent, Some(false));

        let inferred = parse_fuel_receipt("SALE $35.00\nPRICE/GAL $3.500".to_owned());
        assert_eq!(inferred.volume_milliunits, Some(10000));
        assert_eq!(inferred.math_consistent, None);
    }

    #[test]
    fn ffi_exports_vehicle_markdown_and_json() {
        let db = OpenDiffDatabase::open_in_memory().expect("open db");
        assert!(matches!(
            db.export_vehicle_markdown(999),
            Err(FfiError::NotFound { entity, id: 999 }) if entity == "Vehicle"
        ));
        assert!(matches!(
            db.export_vehicle_json(999),
            Err(FfiError::NotFound { entity, id: 999 }) if entity == "Vehicle"
        ));

        let car = db
            .create_vehicle(NewVehicle {
                year: Some(2022),
                make: "Subaru".to_owned(),
                model: "WRX".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: "coupe".to_owned(),
                color_hex: "#2563EB".to_owned(),
            })
            .expect("create vehicle");
        db.create_service_record(NewServiceRecord {
            vehicle_id: car.id,
            date: "2026-03-01".to_owned(),
            odometer: 12_000,
            description: "Oil change".to_owned(),
            cost_cents: 8_500,
            category: Some("Maintenance".to_owned()),
            notes: None,
            kind: ServiceKind::Service,
        })
        .expect("service");
        db.create_modification(NewModification {
            vehicle_id: car.id,
            part_name: "Sway Bar".to_owned(),
            brand: Some("Whiteline".to_owned()),
            category: "Suspension".to_owned(),
            install_date: "2026-03-10".to_owned(),
            install_odometer: Some(12_100),
            cost_cents: 25_000,
            notes: None,
            maintenance_rule_id: None,
        })
        .expect("mod");

        let md = db.export_vehicle_markdown(car.id).expect("export md");
        assert!(md.contains("# Vehicle Build & Service Sheet: 2022 Subaru WRX"));
        assert!(md.contains("Oil change"));
        assert!(md.contains("Sway Bar"));
        assert!(md.contains(".00"));

        let json = db.export_vehicle_json(car.id).expect("export json");
        assert!(json.contains("\"make\": \"Subaru\""));
        assert!(json.contains("\"part_name\": \"Sway Bar\""));

        assert!(matches!(
            db.export_vehicle_pdf(999),
            Err(FfiError::NotFound { entity, id: 999 }) if entity == "Vehicle"
        ));
        let pdf = db.export_vehicle_pdf(car.id).expect("export pdf");
        assert!(pdf.starts_with(b"%PDF-1.4\n"));
        assert!(pdf.ends_with(b"%%EOF\n"));
    }

    #[test]
    fn ffi_creates_modification_with_linked_maintenance_rule() {
        let db = OpenDiffDatabase::open_in_memory().expect("open db");
        let car = db
            .create_vehicle(NewVehicle {
                year: Some(2022),
                make: "Subaru".to_owned(),
                model: "WRX".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: core::DEFAULT_VEHICLE_ICON.to_owned(),
                color_hex: core::DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
            })
            .expect("create vehicle");

        let linked = db
            .create_modification_with_rule(
                NewModification {
                    vehicle_id: car.id,
                    part_name: "Steel Braided Brake Lines".to_owned(),
                    brand: Some("Goodridge".to_owned()),
                    category: "Brakes".to_owned(),
                    install_date: "2026-03-01".to_owned(),
                    install_odometer: Some(20_000),
                    cost_cents: 16_500,
                    notes: None,
                    maintenance_rule_id: None,
                },
                Some(NewLinkedMaintenanceRule {
                    service_type: None,
                    interval_miles: Some(20_000),
                    interval_months: Some(24),
                    notes: Some("Motul RBF600 flush".to_owned()),
                    countdown_display: CountdownDisplay::Miles,
                }),
            )
            .expect("create linked modification");

        let rule = linked.maintenance_rule.expect("linked rule created");
        assert_eq!(linked.modification.maintenance_rule_id, Some(rule.id));
        assert_eq!(rule.name, "Steel Braided Brake Lines");
        assert_eq!(rule.interval_odometer, Some(20_000));
        assert_eq!(rule.interval_days, Some(720));
        assert_eq!(rule.last_completed_date.as_deref(), Some("2026-03-01"));
        assert_eq!(rule.last_completed_odometer, Some(20_000));
        assert!(rule.notifications_enabled);
        assert_eq!(rule.countdown_display, CountdownDisplay::Miles);

        // Rollback check on validation failure
        let err = db
            .create_modification_with_rule(
                NewModification {
                    vehicle_id: car.id,
                    part_name: "Oil Cooler".to_owned(),
                    brand: None,
                    category: "Engine".to_owned(),
                    install_date: "2026-03-05".to_owned(),
                    install_odometer: Some(20_100),
                    cost_cents: 45_000,
                    notes: None,
                    maintenance_rule_id: None,
                },
                Some(NewLinkedMaintenanceRule {
                    service_type: None,
                    interval_miles: None,
                    interval_months: None,
                    notes: None,
                    countdown_display: CountdownDisplay::Both,
                }),
            )
            .expect_err("empty intervals should fail");
        assert!(matches!(err, FfiError::Validation { .. }));
        assert_eq!(db.list_modifications(car.id).expect("mods").len(), 1);
        assert_eq!(db.list_maintenance_rules(car.id).expect("rules").len(), 1);
    }

    #[test]
    fn ffi_parses_spatial_ocr_blocks_computes_effective_price_and_portability() {
        let parsed = parse_fuel_receipt_blocks(vec![
            OcrTextBlock {
                text: "$48.74".to_owned(),
                x_milli: 600,
                y_milli: 480,
                width_milli: 200,
                height_milli: 40,
                confidence_milli: 990,
            },
            OcrTextBlock {
                text: "AMOUNT CHARGED".to_owned(),
                x_milli: 120,
                y_milli: 480,
                width_milli: 340,
                height_milli: 40,
                confidence_milli: 990,
            },
            OcrTextBlock {
                text: "12.500 GAL @ $3.587".to_owned(),
                x_milli: 120,
                y_milli: 680,
                width_milli: 500,
                height_milli: 30,
                confidence_milli: 980,
            },
            OcrTextBlock {
                text: "SUBTOTAL $44.84".to_owned(),
                x_milli: 120,
                y_milli: 580,
                width_milli: 400,
                height_milli: 25,
                confidence_milli: 980,
            },
        ]);
        assert_eq!(parsed.total_cost_cents, Some(4874));
        assert_eq!(parsed.volume_milliunits, Some(12500));
        assert_eq!(effective_unit_price_milliunits(4874, 12500), Some(3899));

        let src_db = OpenDiffDatabase::open_in_memory().expect("open src");
        let car = src_db
            .create_vehicle(NewVehicle {
                year: Some(2022),
                make: "Subaru".to_owned(),
                model: "WRX".to_owned(),
                license_plate: None,
                vin: Some("JF1VBAB64N0000001".to_owned()),
                notes: None,
                icon: "motorcycle".to_owned(),
                color_hex: "#DC2626".to_owned(),
            })
            .expect("create");
        src_db
            .create_modification(NewModification {
                vehicle_id: car.id,
                part_name: "Short Shifter".to_owned(),
                brand: Some("Kartboy".to_owned()),
                category: "Drivetrain".to_owned(),
                install_date: "2026-03-01".to_owned(),
                install_odometer: Some(22_500),
                cost_cents: 18_500,
                notes: None,
                maintenance_rule_id: None,
            })
            .expect("mod");

        let unified = src_db
            .export_vehicle_unified_csv(car.id)
            .expect("unified csv");
        assert!(unified.contains("Short Shifter"));

        let ll = src_db
            .export_lubelogger_csvs(car.id)
            .expect("lubelogger csvs");
        assert!(ll.upgrades_csv.contains("Short Shifter"));

        let json_backup = src_db.export_vehicle_json(car.id).expect("json");
        let dst_db = OpenDiffDatabase::open_in_memory().expect("open dst");
        let restored = dst_db.import_vehicle_json(json_backup).expect("restore");
        assert!(restored.created_vehicle);
        assert_eq!(restored.imported_modifications, 1);
        assert_eq!(
            dst_db.current_odometer(restored.vehicle_id).expect("odom"),
            Some(22_500)
        );
        let restored_car = dst_db
            .get_vehicle(restored.vehicle_id)
            .expect("restored vehicle");
        assert_eq!(restored_car.icon, "motorcycle");
        assert_eq!(restored_car.color_hex, "#DC2626");
    }

    #[test]
    fn ffi_returns_vehicle_and_app_snapshots_and_not_found() {
        let db = OpenDiffDatabase::open_in_memory().expect("open db");

        let empty_app = db
            .get_app_snapshot_as_of(None, "2026-04-01".to_owned())
            .expect("empty app snapshot");
        assert!(empty_app.vehicles.is_empty());
        assert!(empty_app.active_snapshot.is_none());

        assert!(matches!(
            db.get_vehicle_snapshot_as_of(999, "2026-04-01".to_owned()),
            Err(FfiError::NotFound { entity, id: 999 }) if entity == "Vehicle"
        ));

        let car1 = db
            .create_vehicle(NewVehicle {
                year: Some(2022),
                make: "Subaru".to_owned(),
                model: "WRX".to_owned(),
                license_plate: Some("WRX-22".to_owned()),
                vin: None,
                notes: None,
                icon: "sedan".to_owned(),
                color_hex: "#2563EB".to_owned(),
            })
            .expect("create car1");
        let car2 = db
            .create_vehicle(NewVehicle {
                year: Some(2020),
                make: "Toyota".to_owned(),
                model: "Tacoma".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: "truck".to_owned(),
                color_hex: "#15803D".to_owned(),
            })
            .expect("create car2");

        db.create_service_record(NewServiceRecord {
            vehicle_id: car1.id,
            date: "2026-03-01".to_owned(),
            odometer: 20_000,
            description: "Oil change".to_owned(),
            cost_cents: 8_500,
            category: Some("Maintenance".to_owned()),
            notes: None,
            kind: ServiceKind::Service,
        })
        .expect("service");
        db.create_fuel_entry(NewFuelEntry {
            vehicle_id: car1.id,
            date: "2026-03-10".to_owned(),
            odometer: Some(20_300),
            fuel_milliunits: 10_000,
            cost_cents: 4_000,
            is_full_tank: true,
            missed_fill_up: false,
            notes: None,
        })
        .expect("fuel");
        db.create_odometer_entry(NewOdometerEntry {
            vehicle_id: car1.id,
            date: "2026-03-20".to_owned(),
            odometer: 24_700,
            notes: None,
        })
        .expect("odom");
        db.create_maintenance_rule(NewMaintenanceRule {
            vehicle_id: car1.id,
            name: "Oil Change".to_owned(),
            interval_odometer: Some(5_000),
            interval_days: Some(180),
            last_completed_date: Some("2026-03-01".to_owned()),
            last_completed_odometer: Some(20_000),
            notes: None,
            notifications_enabled: true,
            countdown_display: CountdownDisplay::Days,
            calendar_interval_value: None,
            calendar_interval_unit: None,
            calendar_anchor_date: None,
            reminder_lead_days: None,
        })
        .expect("rule");
        db.create_modification(NewModification {
            vehicle_id: car1.id,
            part_name: "Rear Sway Bar".to_owned(),
            brand: Some("Whiteline".to_owned()),
            category: "Suspension".to_owned(),
            install_date: "2026-03-15".to_owned(),
            install_odometer: Some(20_500),
            cost_cents: 25_000,
            notes: None,
            maintenance_rule_id: None,
        })
        .expect("mod");

        db.create_odometer_entry(NewOdometerEntry {
            vehicle_id: car2.id,
            date: "2026-03-25".to_owned(),
            odometer: 55_000,
            notes: None,
        })
        .expect("car2 odom");

        let car1_snap = db
            .get_vehicle_snapshot_as_of(car1.id, "2026-04-01".to_owned())
            .expect("car1 snap");
        assert_eq!(car1_snap.vehicle, car1);
        assert_eq!(car1_snap.current_odometer, Some(24_700));
        assert_eq!(car1_snap.maintenance_statuses.len(), 1);
        assert_eq!(car1_snap.maintenance_statuses[0].status, DueStatus::DueSoon);
        assert_eq!(
            car1_snap.maintenance_statuses[0].rule.countdown_display,
            CountdownDisplay::Days
        );
        assert_eq!(car1_snap.fuel_stats.entry_count, 1);
        assert_eq!(car1_snap.fuel_entries.len(), 1);
        assert_eq!(car1_snap.service_records.len(), 1);
        assert_eq!(car1_snap.odometer_entries.len(), 1);
        assert_eq!(car1_snap.modifications.len(), 1);
        assert_eq!(car1_snap.build_cost_summary.total_cost_cents, 25_000);

        let app_car2 = db
            .get_app_snapshot_as_of(Some(car2.id), "2026-04-01".to_owned())
            .expect("app car2 snap");
        assert_eq!(app_car2.vehicles.len(), 2);
        let active_car2 = app_car2.active_snapshot.expect("active car2");
        assert_eq!(active_car2.vehicle, car2);
        assert_eq!(active_car2.current_odometer, Some(55_000));

        // Missing active_vehicle_id falls back to first vehicle
        let fallback_app = db
            .get_app_snapshot_as_of(Some(999), "2026-04-01".to_owned())
            .expect("fallback app snap");
        assert_eq!(
            fallback_app
                .active_snapshot
                .expect("fallback active")
                .vehicle,
            car1
        );

        // Today-based helpers succeed cleanly
        assert_eq!(
            db.get_vehicle_snapshot(car1.id)
                .expect("today vehicle snap")
                .vehicle,
            car1
        );
        assert_eq!(
            db.get_app_snapshot(Some(car1.id))
                .expect("today app snap")
                .vehicles
                .len(),
            2
        );
    }

    #[test]
    fn ffi_calendar_recurrence_and_lead_time_helpers_roundtrip() {
        let db = OpenDiffDatabase::open_in_memory().expect("open in memory");
        let car = db
            .create_vehicle(NewVehicle {
                year: Some(2024),
                make: "Mazda".to_owned(),
                model: "MX-5".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: "convertible".to_owned(),
                color_hex: "#DC2626".to_owned(),
            })
            .expect("create car");

        let rule = db
            .create_maintenance_rule(NewMaintenanceRule {
                vehicle_id: car.id,
                name: "Biweekly Wash".to_owned(),
                interval_odometer: None,
                interval_days: None,
                last_completed_date: None,
                last_completed_odometer: None,
                notes: None,
                notifications_enabled: true,
                countdown_display: CountdownDisplay::Days,
                calendar_interval_value: Some(2),
                calendar_interval_unit: Some(CalendarIntervalUnit::Weeks),
                calendar_anchor_date: Some("2026-05-04".to_owned()),
                reminder_lead_days: Some(3),
            })
            .expect("create calendar rule");

        assert_eq!(rule.calendar_interval_value, Some(2));
        assert_eq!(
            rule.calendar_interval_unit,
            Some(CalendarIntervalUnit::Weeks)
        );
        assert_eq!(rule.calendar_anchor_date.as_deref(), Some("2026-05-04"));
        assert_eq!(rule.reminder_lead_days, Some(3));

        let preview = preview_calendar_occurrences(
            "2026-05-04".to_owned(),
            2,
            CalendarIntervalUnit::Weeks,
            2,
        )
        .expect("preview");
        assert_eq!(preview, vec!["2026-05-04", "2026-05-18"]);

        let advanced = advance_calendar_anchor_on_completion(
            "2026-05-04".to_owned(),
            2,
            CalendarIntervalUnit::Weeks,
            "2026-05-20".to_owned(),
        )
        .expect("advance");
        assert_eq!(advanced, "2026-06-01");

        let lead = effective_reminder_lead_days(rule, 14).expect("effective lead");
        assert_eq!(lead, Some(3));
    }
}
