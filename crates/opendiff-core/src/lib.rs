#![cfg_attr(
    not(test),
    deny(clippy::unwrap_used, clippy::expect_used, clippy::panic)
)]

pub mod db;
pub mod error;
pub mod export;
pub mod fuel;
pub mod import;
pub mod maintenance;
pub mod models;
pub mod ocr;

pub use db::{CURRENT_SCHEMA_VERSION, Database, PragmaStatus};
pub use error::{OpenDiffError, Result};
pub use export::{
    LubeLoggerCsvExports, VehicleExportBundle, build_vehicle_export_bundle, export_lubelogger_csvs,
    export_vehicle_json, export_vehicle_markdown, export_vehicle_markdown_as_of,
    export_vehicle_pdf, export_vehicle_pdf_as_of, export_vehicle_unified_csv,
};
pub use fuel::{FuelEconomyStats, FuelSegment, calculate_fuel_economy};
pub use import::{
    ImportKind, ImportSummary, JsonImportSummary, detect_import_kind,
    detect_import_kind_for_filename, normalize_lubelogger_date, parse_bool_tolerant,
    parse_cost_cents, parse_fuel_milliunits, parse_odometer,
};
pub use maintenance::{
    DEFAULT_DUE_SOON_DAYS, DEFAULT_DUE_SOON_ODOMETER, DueStatus, DueThresholds,
    MaintenanceEvaluation, MaintenanceStatus, add_calendar_interval_steps,
    advance_calendar_anchor_on_completion, derive_current_odometer, effective_reminder_lead_days,
    evaluate_maintenance_rule, evaluate_maintenance_rule_with_thresholds,
    preview_calendar_occurrences, today_iso_date,
};
pub use models::{
    ALLOWED_REMINDER_LEAD_DAYS, AppBootstrapSnapshot, BuildCategoryCost, BuildCostSummary,
    CalendarIntervalUnit, CountdownDisplay, DEFAULT_VEHICLE_COLOR_HEX, DEFAULT_VEHICLE_ICON,
    FuelEntry, MaintenanceRule, Modification, NewFuelEntry, NewLinkedMaintenanceRule,
    NewMaintenanceRule, NewModification, NewOdometerEntry, NewServiceRecord, NewVehicle,
    OcrTextBlock, OdometerEntry, ParsedFuelReceipt, ServiceKind, ServiceRecord, UpdateFuelEntry,
    UpdateMaintenanceRule, UpdateModification, UpdateOdometerEntry, UpdateServiceRecord,
    UpdateVehicle, Vehicle, VehicleDashboardSnapshot, normalize_color_hex, validate_iso_date,
};
pub use ocr::{
    effective_unit_price_milliunits, parse_fuel_receipt, parse_fuel_receipt_blocks,
    parse_fuel_receipt_blocks_json,
};
