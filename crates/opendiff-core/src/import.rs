use std::collections::HashMap;
use std::io::Read;
use std::path::Path;

use chrono::{DateTime, NaiveDate, NaiveDateTime};
use csv::{ReaderBuilder, StringRecord, Trim};
use rusqlite::{OptionalExtension, Transaction, params};
use serde::{Deserialize, Serialize};

use crate::error::{OpenDiffError, Result};
use crate::export::VehicleExportBundle;
use crate::models::{
    CountdownDisplay, NewFuelEntry, NewMaintenanceRule, NewModification, NewOdometerEntry,
    NewServiceRecord, NewVehicle, ServiceKind, normalize_color_hex, validate_iso_date,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ImportKind {
    Service,
    Repair,
    Odometer,
    Fuel,
    Rule,
    Upgrade,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ImportSummary {
    pub kind: ImportKind,
    pub imported_count: usize,
    pub skipped_duplicates: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct JsonImportSummary {
    pub vehicle_id: i64,
    pub created_vehicle: bool,
    pub imported_service_records: usize,
    pub imported_odometer_entries: usize,
    pub imported_fuel_entries: usize,
    pub imported_maintenance_rules: usize,
    pub imported_modifications: usize,
    pub skipped_duplicates: usize,
}

/// Normalizes a CSV header name by stripping UTF-8 BOM, lowercasing, and removing
/// spaces, underscores, and hyphens.
fn normalize_header(raw: &str) -> String {
    raw.trim_start_matches('\u{feff}')
        .trim()
        .chars()
        .filter(|c| !matches!(c, ' ' | '_' | '-'))
        .flat_map(char::to_lowercase)
        .collect()
}

fn build_header_map(headers: &StringRecord) -> HashMap<String, usize> {
    let mut map = HashMap::with_capacity(headers.len());
    for (idx, h) in headers.iter().enumerate() {
        let norm = normalize_header(h);
        if !norm.is_empty() {
            map.entry(norm).or_insert(idx);
        }
    }
    map
}

fn find_col(map: &HashMap<String, usize>, aliases: &[&str]) -> Option<usize> {
    aliases.iter().find_map(|alias| map.get(*alias).copied())
}

fn require_col(map: &HashMap<String, usize>, aliases: &[&str], label: &str) -> Result<usize> {
    find_col(map, aliases).ok_or_else(|| OpenDiffError::CsvImport {
        row: 0,
        message: format!("missing required column '{label}'"),
    })
}

fn cell(record: &StringRecord, idx: usize) -> &str {
    record.get(idx).map_or("", str::trim)
}

fn optional_text(record: &StringRecord, idx: Option<usize>) -> Option<String> {
    idx.and_then(|i| {
        let s = cell(record, i);
        if s.is_empty() {
            None
        } else {
            Some(s.to_owned())
        }
    })
}

/// Auto-detects the [`ImportKind`] from normalized LubeLogger CSV headers.
pub fn detect_import_kind(headers: &StringRecord) -> Result<ImportKind> {
    let map = build_header_map(headers);
    if map.is_empty() {
        return Err(OpenDiffError::CsvImport {
            row: 0,
            message: "CSV header row is empty".to_owned(),
        });
    }

    let has_fuel = find_col(
        &map,
        &[
            "fuelconsumed",
            "gallons",
            "liters",
            "fuel",
            "volume",
            "quantity",
            "isfilltofull",
            "isfulltank",
        ],
    )
    .is_some();
    if has_fuel {
        return Ok(ImportKind::Fuel);
    }

    let has_rule = find_col(
        &map,
        &[
            "intervalodometer",
            "odometerinterval",
            "mileageinterval",
            "intervaldays",
            "daysinterval",
            "dayinterval",
            "lastcompleteddate",
            "lastcompletedodometer",
        ],
    )
    .is_some();
    if has_rule {
        return Ok(ImportKind::Rule);
    }

    let has_upgrade = find_col(
        &map,
        &[
            "brand",
            "manufacturer",
            "partname",
            "installdate",
            "installodometer",
        ],
    )
    .is_some();
    if has_upgrade {
        return Ok(ImportKind::Upgrade);
    }

    let has_service = find_col(
        &map,
        &[
            "description",
            "service",
            "title",
            "item",
            "cost",
            "price",
            "amount",
            "totalcost",
        ],
    )
    .is_some();
    if has_service {
        return Ok(ImportKind::Service);
    }

    let has_odometer = find_col(&map, &["date"]).is_some()
        && find_col(&map, &["odometer", "mileage", "initialodometer"]).is_some();
    if has_odometer {
        return Ok(ImportKind::Odometer);
    }

    Err(OpenDiffError::CsvImport {
        row: 0,
        message: "unable to auto-detect LubeLogger CSV type from headers".to_owned(),
    })
}

/// Auto-detects the [`ImportKind`] from normalized LubeLogger CSV headers and an optional
/// source filename.
///
/// When headers match the LubeLogger service/repair schema and the filename (basename)
/// contains `"repair"` (case-insensitive, e.g. `repairs.csv` or `repairrecords.csv`),
/// returns [`ImportKind::Repair`].
pub fn detect_import_kind_for_filename(
    headers: &StringRecord,
    filename: Option<&str>,
) -> Result<ImportKind> {
    let detected = detect_import_kind(headers)?;
    if detected == ImportKind::Service
        && let Some(raw_name) = filename
    {
        let base_name = Path::new(raw_name)
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or(raw_name);
        if base_name.to_ascii_lowercase().contains("repair") {
            return Ok(ImportKind::Repair);
        }
    }
    Ok(detected)
}

/// Normalizes LubeLogger dates (`YYYY-MM-DD`, `M/D/YYYY`, `MM/DD/YYYY`, or ISO timestamps)
/// into strict `YYYY-MM-DD` format.
pub fn normalize_lubelogger_date(raw: &str) -> Result<String> {
    let s = raw.trim();
    if s.is_empty() {
        return Err(OpenDiffError::InvalidDate {
            value: raw.to_owned(),
        });
    }

    if let Ok(date) = validate_iso_date(s) {
        return Ok(date.format("%Y-%m-%d").to_string());
    }

    if let Ok(dt) = DateTime::parse_from_rfc3339(s) {
        return Ok(dt.date_naive().format("%Y-%m-%d").to_string());
    }

    for fmt in [
        "%Y-%m-%dT%H:%M:%S%.f",
        "%Y-%m-%dT%H:%M:%S",
        "%Y-%m-%d %H:%M:%S%.f",
        "%Y-%m-%d %H:%M:%S",
    ] {
        if let Ok(dt) = NaiveDateTime::parse_from_str(s, fmt) {
            return Ok(dt.date().format("%Y-%m-%d").to_string());
        }
    }

    // Support M/D/YYYY and MM/DD/YYYY
    let parts: Vec<&str> = s.split('/').collect();
    if parts.len() == 3 {
        let (m_str, d_str, y_str) = (parts[0], parts[1], parts[2]);
        let valid_parts = (1..=2).contains(&m_str.len())
            && (1..=2).contains(&d_str.len())
            && y_str.len() == 4
            && m_str.bytes().all(|b| b.is_ascii_digit())
            && d_str.bytes().all(|b| b.is_ascii_digit())
            && y_str.bytes().all(|b| b.is_ascii_digit());

        if valid_parts
            && let (Ok(y), Ok(m), Ok(d)) = (
                y_str.parse::<i32>(),
                m_str.parse::<u32>(),
                d_str.parse::<u32>(),
            )
            && let Some(date) = NaiveDate::from_ymd_opt(y, m, d)
        {
            return Ok(date.format("%Y-%m-%d").to_string());
        }
    }

    Err(OpenDiffError::InvalidDate {
        value: raw.to_owned(),
    })
}

/// Parses a currency string (e.g., `"$1,234.56"`, `"47.25"`, or blank `""`) into
/// integer `cost_cents: i64` without using floating-point arithmetic.
pub fn parse_cost_cents(raw: &str, row: usize) -> Result<i64> {
    parse_decimal_scaled(raw, 2, "cost_cents", true, row)
}

/// Parses a fuel volume decimal string (e.g., `"13.45"`, `"1,000.1235"`) into
/// integer `fuel_milliunits: i64` with half-up rounding at the 4th decimal place,
/// without using floating-point arithmetic.
pub fn parse_fuel_milliunits(raw: &str, row: usize) -> Result<i64> {
    parse_decimal_scaled(raw, 3, "fuel_milliunits", false, row)
}

fn parse_decimal_scaled(
    raw: &str,
    scale: u32,
    field: &'static str,
    allow_blank_zero: bool,
    row: usize,
) -> Result<i64> {
    let mut s = raw.trim();
    if s.is_empty() {
        if allow_blank_zero {
            return Ok(0);
        }
        return Err(OpenDiffError::CsvImport {
            row,
            message: format!("missing required numeric value for '{field}'"),
        });
    }

    let mut negative = false;
    if let Some(rest) = s.strip_prefix('-') {
        negative = true;
        s = rest.trim_start();
    }
    if field == "cost_cents"
        && let Some(rest) = s.strip_prefix('$')
    {
        s = rest.trim_start();
        if !negative && let Some(rest2) = s.strip_prefix('-') {
            negative = true;
            s = rest2.trim_start();
        }
    }

    if s.is_empty() || s.starts_with(',') || s.ends_with(',') {
        return Err(OpenDiffError::CsvImport {
            row,
            message: format!("invalid {field} value '{raw}'"),
        });
    }

    let cleaned: String = s.chars().filter(|&c| c != ',').collect();
    let (whole_str, frac_str) = match cleaned.split_once('.') {
        Some((w, f)) => {
            if f.contains('.') {
                return Err(OpenDiffError::CsvImport {
                    row,
                    message: format!("invalid {field} value '{raw}'"),
                });
            }
            (w, f)
        }
        None => (cleaned.as_str(), ""),
    };

    if (whole_str.is_empty() && frac_str.is_empty())
        || !whole_str.bytes().all(|b| b.is_ascii_digit())
        || !frac_str.bytes().all(|b| b.is_ascii_digit())
    {
        return Err(OpenDiffError::CsvImport {
            row,
            message: format!("invalid {field} value '{raw}'"),
        });
    }

    let whole: i64 = if whole_str.is_empty() {
        0
    } else {
        whole_str
            .parse::<i64>()
            .map_err(|_| OpenDiffError::CsvImport {
                row,
                message: format!("{field} value '{raw}' overflows i64"),
            })?
    };

    let scale_usize = scale as usize;
    let mut frac_val: i64 = 0;
    let frac_bytes = frac_str.as_bytes();
    for i in 0..scale_usize {
        let digit = frac_bytes.get(i).map_or(0_i64, |b| i64::from(b - b'0'));
        frac_val = frac_val
            .checked_mul(10)
            .and_then(|v| v.checked_add(digit))
            .ok_or_else(|| OpenDiffError::CsvImport {
                row,
                message: format!("{field} value '{raw}' overflows i64"),
            })?;
    }

    // Half-up rounding using the first truncated fractional digit.
    if let Some(&next_digit) = frac_bytes.get(scale_usize)
        && next_digit >= b'5'
    {
        frac_val = frac_val
            .checked_add(1)
            .ok_or_else(|| OpenDiffError::CsvImport {
                row,
                message: format!("{field} value '{raw}' overflows i64"),
            })?;
    }

    let scale_factor = 10_i64.pow(scale);
    let magnitude = whole
        .checked_mul(scale_factor)
        .and_then(|v| v.checked_add(frac_val))
        .ok_or_else(|| OpenDiffError::CsvImport {
            row,
            message: format!("{field} value '{raw}' overflows i64"),
        })?;

    if negative && magnitude > 0 {
        let signed = magnitude
            .checked_neg()
            .ok_or_else(|| OpenDiffError::CsvImport {
                row,
                message: format!("{field} value '{raw}' overflows i64"),
            })?;
        return Err(OpenDiffError::NegativeValue {
            field,
            value: signed,
        });
    }

    Ok(magnitude)
}

/// Parses an integer odometer reading (tolerating comma separators and trailing `.0+`).
pub fn parse_odometer(raw: &str, field: &'static str, row: usize) -> Result<i64> {
    let s = raw.trim();
    if s.is_empty() {
        return Err(OpenDiffError::CsvImport {
            row,
            message: format!("missing required '{field}' value"),
        });
    }

    let cleaned: String = s.chars().filter(|&c| c != ',').collect();
    let int_part = match cleaned.split_once('.') {
        Some((w, f)) => {
            if f.is_empty() || !f.bytes().all(|b| b == b'0') {
                return Err(OpenDiffError::CsvImport {
                    row,
                    message: format!("invalid integer odometer '{raw}'"),
                });
            }
            w
        }
        None => cleaned.as_str(),
    };

    let val = int_part
        .parse::<i64>()
        .map_err(|_| OpenDiffError::CsvImport {
            row,
            message: format!("invalid integer odometer '{raw}'"),
        })?;
    if val < 0 {
        return Err(OpenDiffError::NegativeValue { field, value: val });
    }
    Ok(val)
}

/// Parses tolerant booleans (`True`/`False`, `1`/`0`, `Yes`/`No`, `Y`/`N`), using
/// `default_if_empty` when blank.
pub fn parse_bool_tolerant(raw: &str, default_if_empty: bool, row: usize) -> Result<bool> {
    let s = raw.trim();
    if s.is_empty() {
        return Ok(default_if_empty);
    }
    match s.to_ascii_lowercase().as_str() {
        "true" | "1" | "yes" | "y" => Ok(true),
        "false" | "0" | "no" | "n" => Ok(false),
        _ => Err(OpenDiffError::CsvImport {
            row,
            message: format!("invalid boolean value '{raw}'"),
        }),
    }
}

pub(crate) fn run_lubelogger_import<R: Read>(
    tx: &Transaction<'_>,
    vehicle_id: i64,
    reader: R,
    kind_override: Option<ImportKind>,
) -> Result<ImportSummary> {
    run_lubelogger_import_with_filename(tx, vehicle_id, reader, kind_override, None)
}

pub(crate) fn run_lubelogger_import_with_filename<R: Read>(
    tx: &Transaction<'_>,
    vehicle_id: i64,
    reader: R,
    kind_override: Option<ImportKind>,
    filename: Option<&str>,
) -> Result<ImportSummary> {
    let mut csv_reader = ReaderBuilder::new()
        .trim(Trim::All)
        .flexible(false)
        .from_reader(reader);

    let headers = csv_reader.headers()?.clone();
    if headers.is_empty() {
        return Err(OpenDiffError::CsvImport {
            row: 0,
            message: "CSV file has no headers".to_owned(),
        });
    }

    let kind = match kind_override {
        Some(k) => k,
        None => detect_import_kind_for_filename(&headers, filename)?,
    };
    let map = build_header_map(&headers);

    let (imported_count, skipped_duplicates) = match kind {
        ImportKind::Service => {
            import_service_rows(tx, vehicle_id, ServiceKind::Service, &map, &mut csv_reader)?
        }
        ImportKind::Repair => {
            import_service_rows(tx, vehicle_id, ServiceKind::Repair, &map, &mut csv_reader)?
        }
        ImportKind::Odometer => import_odometer_rows(tx, vehicle_id, &map, &mut csv_reader)?,
        ImportKind::Fuel => import_fuel_rows(tx, vehicle_id, &map, &mut csv_reader)?,
        ImportKind::Rule => import_rule_rows(tx, vehicle_id, &map, &mut csv_reader)?,
        ImportKind::Upgrade => import_upgrade_rows(tx, vehicle_id, &map, &mut csv_reader)?,
    };

    Ok(ImportSummary {
        kind,
        imported_count,
        skipped_duplicates,
    })
}

fn import_service_rows<R: Read>(
    tx: &Transaction<'_>,
    vehicle_id: i64,
    kind: ServiceKind,
    map: &HashMap<String, usize>,
    reader: &mut csv::Reader<R>,
) -> Result<(usize, usize)> {
    let date_col = require_col(map, &["date"], "Date")?;
    let odom_col = require_col(map, &["odometer", "mileage"], "Odometer")?;
    let desc_col = require_col(
        map,
        &["description", "service", "title", "item"],
        "Description",
    )?;
    let cost_col = find_col(map, &["cost", "price", "amount", "totalcost"]);
    let category_col = find_col(map, &["category", "type", "tags"]);
    let notes_col = find_col(map, &["notes", "note", "comments"]);

    let mut imported = 0usize;
    let mut skipped = 0usize;

    for (idx, result) in reader.records().enumerate() {
        let row_num = idx + 2;
        let record = result?;
        let date = normalize_lubelogger_date(cell(&record, date_col))?;
        let odometer = parse_odometer(cell(&record, odom_col), "odometer", row_num)?;
        let description = cell(&record, desc_col).to_owned();
        let cost_cents = match cost_col {
            Some(c) => parse_cost_cents(cell(&record, c), row_num)?,
            None => 0,
        };
        let category = optional_text(&record, category_col);
        let notes = optional_text(&record, notes_col);

        let input = NewServiceRecord {
            vehicle_id,
            date,
            odometer,
            description,
            cost_cents,
            category,
            notes,
            kind,
        };
        input.validate()?;

        let exists: Option<i64> = {
            let mut stmt = tx.prepare_cached(
                "SELECT 1 FROM service_records
                 WHERE vehicle_id = ?1 AND date = ?2 AND odometer = ?3
                   AND description = ?4 AND cost_cents = ?5
                   AND category IS ?6 AND notes IS ?7
                   AND kind = ?8
                 LIMIT 1",
            )?;
            stmt.query_row(
                params![
                    input.vehicle_id,
                    input.date,
                    input.odometer,
                    input.description,
                    input.cost_cents,
                    input.category,
                    input.notes,
                    input.kind.as_str(),
                ],
                |r| r.get(0),
            )
            .optional()?
        };

        if exists.is_some() {
            skipped += 1;
        } else {
            let mut stmt = tx.prepare_cached(
                "INSERT INTO service_records
                 (vehicle_id, date, odometer, description, cost_cents, category, notes, kind)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
            )?;
            stmt.execute(params![
                input.vehicle_id,
                input.date,
                input.odometer,
                input.description,
                input.cost_cents,
                input.category,
                input.notes,
                input.kind.as_str(),
            ])?;
            imported += 1;
        }
    }

    Ok((imported, skipped))
}

fn import_odometer_rows<R: Read>(
    tx: &Transaction<'_>,
    vehicle_id: i64,
    map: &HashMap<String, usize>,
    reader: &mut csv::Reader<R>,
) -> Result<(usize, usize)> {
    let date_col = require_col(map, &["date"], "Date")?;
    let odom_col = require_col(map, &["odometer", "mileage", "initialodometer"], "Odometer")?;
    let notes_col = find_col(map, &["notes", "note", "comments"]);

    let mut imported = 0usize;
    let mut skipped = 0usize;

    for (idx, result) in reader.records().enumerate() {
        let row_num = idx + 2;
        let record = result?;
        let date = normalize_lubelogger_date(cell(&record, date_col))?;
        let odometer = parse_odometer(cell(&record, odom_col), "odometer", row_num)?;
        let notes = optional_text(&record, notes_col);

        let input = NewOdometerEntry {
            vehicle_id,
            date,
            odometer,
            notes,
        };
        input.validate()?;

        let exists: Option<i64> = {
            let mut stmt = tx.prepare_cached(
                "SELECT 1 FROM odometer_entries
                 WHERE vehicle_id = ?1 AND date = ?2 AND odometer = ?3 AND notes IS ?4
                 LIMIT 1",
            )?;
            stmt.query_row(
                params![input.vehicle_id, input.date, input.odometer, input.notes],
                |r| r.get(0),
            )
            .optional()?
        };

        if exists.is_some() {
            skipped += 1;
        } else {
            let mut stmt = tx.prepare_cached(
                "INSERT INTO odometer_entries (vehicle_id, date, odometer, notes)
                 VALUES (?1, ?2, ?3, ?4)",
            )?;
            stmt.execute(params![
                input.vehicle_id,
                input.date,
                input.odometer,
                input.notes
            ])?;
            imported += 1;
        }
    }

    Ok((imported, skipped))
}

fn import_fuel_rows<R: Read>(
    tx: &Transaction<'_>,
    vehicle_id: i64,
    map: &HashMap<String, usize>,
    reader: &mut csv::Reader<R>,
) -> Result<(usize, usize)> {
    let date_col = require_col(map, &["date"], "Date")?;
    let odom_col = find_col(map, &["odometer", "mileage"]);
    let fuel_col = require_col(
        map,
        &[
            "fuelconsumed",
            "gallons",
            "liters",
            "fuel",
            "volume",
            "quantity",
        ],
        "FuelConsumed",
    )?;
    let cost_col = find_col(map, &["cost", "totalcost", "price", "amount"]);
    let full_col = find_col(map, &["isfilltofull", "isfulltank", "fulltank", "full"]);
    let missed_col = find_col(map, &["missedfuelup", "missedfillup", "missed"]);
    let notes_col = find_col(map, &["notes", "note", "comments"]);

    let mut imported = 0usize;
    let mut skipped = 0usize;

    for (idx, result) in reader.records().enumerate() {
        let row_num = idx + 2;
        let record = result?;
        let date = normalize_lubelogger_date(cell(&record, date_col))?;
        let odometer = match odom_col {
            Some(c) => {
                let raw = cell(&record, c);
                if raw.is_empty() {
                    None
                } else {
                    Some(parse_odometer(raw, "odometer", row_num)?)
                }
            }
            None => None,
        };
        let fuel_milliunits = parse_fuel_milliunits(cell(&record, fuel_col), row_num)?;
        let cost_cents = match cost_col {
            Some(c) => parse_cost_cents(cell(&record, c), row_num)?,
            None => 0,
        };
        let is_full_tank = match full_col {
            Some(c) => parse_bool_tolerant(cell(&record, c), true, row_num)?,
            None => true,
        };
        let missed_fill_up = match missed_col {
            Some(c) => parse_bool_tolerant(cell(&record, c), false, row_num)?,
            None => false,
        };
        let notes = optional_text(&record, notes_col);

        let input = NewFuelEntry {
            vehicle_id,
            date,
            odometer,
            fuel_milliunits,
            cost_cents,
            is_full_tank,
            missed_fill_up,
            notes,
        };
        input.validate()?;

        let exists: Option<i64> = {
            let mut stmt = tx.prepare_cached(
                "SELECT 1 FROM fuel_entries
                 WHERE vehicle_id = ?1 AND date = ?2 AND odometer IS ?3
                   AND fuel_milliunits = ?4 AND cost_cents = ?5
                   AND is_full_tank = ?6 AND missed_fill_up = ?7 AND notes IS ?8
                 LIMIT 1",
            )?;
            stmt.query_row(
                params![
                    input.vehicle_id,
                    input.date,
                    input.odometer,
                    input.fuel_milliunits,
                    input.cost_cents,
                    input.is_full_tank,
                    input.missed_fill_up,
                    input.notes,
                ],
                |r| r.get(0),
            )
            .optional()?
        };

        if exists.is_some() {
            skipped += 1;
        } else {
            let mut stmt = tx.prepare_cached(
                "INSERT INTO fuel_entries
                 (vehicle_id, date, odometer, fuel_milliunits, cost_cents, is_full_tank, missed_fill_up, notes)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
            )?;
            stmt.execute(params![
                input.vehicle_id,
                input.date,
                input.odometer,
                input.fuel_milliunits,
                input.cost_cents,
                input.is_full_tank,
                input.missed_fill_up,
                input.notes,
            ])?;
            imported += 1;
        }
    }

    Ok((imported, skipped))
}

fn import_rule_rows<R: Read>(
    tx: &Transaction<'_>,
    vehicle_id: i64,
    map: &HashMap<String, usize>,
    reader: &mut csv::Reader<R>,
) -> Result<(usize, usize)> {
    let name_col = require_col(map, &["name", "description", "title", "reminder"], "Name")?;
    let interval_odom_col = find_col(
        map,
        &["intervalodometer", "odometerinterval", "mileageinterval"],
    );
    let interval_days_col = find_col(map, &["intervaldays", "daysinterval", "dayinterval"]);
    if interval_odom_col.is_none() && interval_days_col.is_none() {
        return Err(OpenDiffError::CsvImport {
            row: 0,
            message: "missing required interval column ('IntervalOdometer' or 'IntervalDays')"
                .to_owned(),
        });
    }
    let last_date_col = find_col(map, &["lastcompleteddate", "lastdate", "date"]);
    let last_odom_col = find_col(map, &["lastcompletedodometer", "lastodometer", "odometer"]);
    let notes_col = find_col(map, &["notes", "note", "comments"]);

    let mut imported = 0usize;
    let mut skipped = 0usize;

    for (idx, result) in reader.records().enumerate() {
        let row_num = idx + 2;
        let record = result?;
        let name = cell(&record, name_col).to_owned();

        let interval_odometer = match interval_odom_col {
            Some(c) => {
                let s = cell(&record, c);
                if s.is_empty() {
                    None
                } else {
                    Some(parse_odometer(s, "interval_odometer", row_num)?)
                }
            }
            None => None,
        };

        let interval_days = match interval_days_col {
            Some(c) => {
                let s = cell(&record, c);
                if s.is_empty() {
                    None
                } else {
                    Some(parse_odometer(s, "interval_days", row_num)?)
                }
            }
            None => None,
        };

        let last_completed_date = match last_date_col {
            Some(c) => {
                let s = cell(&record, c);
                if s.is_empty() {
                    None
                } else {
                    Some(normalize_lubelogger_date(s)?)
                }
            }
            None => None,
        };

        let last_completed_odometer = match last_odom_col {
            Some(c) => {
                let s = cell(&record, c);
                if s.is_empty() {
                    None
                } else {
                    Some(parse_odometer(s, "last_completed_odometer", row_num)?)
                }
            }
            None => None,
        };

        let notes = optional_text(&record, notes_col);

        let input = NewMaintenanceRule {
            vehicle_id,
            name,
            interval_odometer,
            interval_days,
            last_completed_date,
            last_completed_odometer,
            notes,
            notifications_enabled: true,
            countdown_display: CountdownDisplay::Both,
            calendar_interval_value: None,
            calendar_interval_unit: None,
            calendar_anchor_date: None,
            reminder_lead_days: None,
        };
        input.validate()?;

        let exists: Option<i64> = {
            let mut stmt = tx.prepare_cached(
                "SELECT 1 FROM maintenance_rules
                 WHERE vehicle_id = ?1 AND name = ?2
                   AND interval_odometer IS ?3 AND interval_days IS ?4
                   AND last_completed_date IS ?5 AND last_completed_odometer IS ?6
                   AND notes IS ?7
                 LIMIT 1",
            )?;
            stmt.query_row(
                params![
                    input.vehicle_id,
                    input.name,
                    input.interval_odometer,
                    input.interval_days,
                    input.last_completed_date,
                    input.last_completed_odometer,
                    input.notes,
                ],
                |r| r.get(0),
            )
            .optional()?
        };

        if exists.is_some() {
            skipped += 1;
        } else {
            let mut stmt = tx.prepare_cached(
                "INSERT INTO maintenance_rules
                 (vehicle_id, name, interval_odometer, interval_days, last_completed_date, last_completed_odometer, notes, notifications_enabled, countdown_display)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            )?;
            stmt.execute(params![
                input.vehicle_id,
                input.name,
                input.interval_odometer,
                input.interval_days,
                input.last_completed_date,
                input.last_completed_odometer,
                input.notes,
                input.notifications_enabled,
                input.countdown_display.as_str(),
            ])?;
            imported += 1;
        }
    }

    Ok((imported, skipped))
}

fn import_upgrade_rows<R: Read>(
    tx: &Transaction<'_>,
    vehicle_id: i64,
    map: &HashMap<String, usize>,
    reader: &mut csv::Reader<R>,
) -> Result<(usize, usize)> {
    let date_col = require_col(map, &["installdate", "date"], "Date")?;
    let part_col = require_col(
        map,
        &[
            "partname",
            "description",
            "part",
            "upgrade",
            "title",
            "item",
        ],
        "Description",
    )?;
    let odom_col = find_col(map, &["installodometer", "odometer", "mileage"]);
    let brand_col = find_col(map, &["brand", "manufacturer", "make"]);
    let category_col = find_col(map, &["category", "type", "tags"]);
    let cost_col = find_col(map, &["cost", "price", "amount", "totalcost"]);
    let notes_col = find_col(map, &["notes", "note", "comments"]);

    let mut imported = 0usize;
    let mut skipped = 0usize;

    for (idx, result) in reader.records().enumerate() {
        let row_num = idx + 2;
        let record = result?;
        let install_date = normalize_lubelogger_date(cell(&record, date_col))?;
        let part_name = cell(&record, part_col).to_owned();
        let install_odometer = match odom_col {
            Some(c) => {
                let s = cell(&record, c);
                if s.is_empty() {
                    None
                } else {
                    Some(parse_odometer(s, "install_odometer", row_num)?)
                }
            }
            None => None,
        };
        let brand = optional_text(&record, brand_col);
        let category = optional_text(&record, category_col).unwrap_or_else(|| "General".to_owned());
        let cost_cents = match cost_col {
            Some(c) => parse_cost_cents(cell(&record, c), row_num)?,
            None => 0,
        };
        let notes = optional_text(&record, notes_col);

        let input = NewModification {
            vehicle_id,
            part_name,
            brand,
            category,
            install_date,
            install_odometer,
            cost_cents,
            notes,
            maintenance_rule_id: None,
        };
        input.validate()?;

        let exists: Option<i64> = {
            let mut stmt = tx.prepare_cached(
                "SELECT 1 FROM modifications
                 WHERE vehicle_id = ?1
                   AND part_name = ?2
                   AND brand IS ?3
                   AND category = ?4
                   AND install_date = ?5
                   AND install_odometer IS ?6
                   AND cost_cents = ?7
                   AND notes IS ?8
                 LIMIT 1",
            )?;
            stmt.query_row(
                params![
                    input.vehicle_id,
                    input.part_name,
                    input.brand,
                    input.category,
                    input.install_date,
                    input.install_odometer,
                    input.cost_cents,
                    input.notes,
                ],
                |r| r.get(0),
            )
            .optional()?
        };

        if exists.is_some() {
            skipped += 1;
        } else {
            let mut stmt = tx.prepare_cached(
                "INSERT INTO modifications
                 (vehicle_id, part_name, brand, category, install_date, install_odometer, cost_cents, notes, maintenance_rule_id)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            )?;
            stmt.execute(params![
                input.vehicle_id,
                input.part_name,
                input.brand,
                input.category,
                input.install_date,
                input.install_odometer,
                input.cost_cents,
                input.notes,
                input.maintenance_rule_id,
            ])?;
            imported += 1;
        }
    }

    Ok((imported, skipped))
}

pub(crate) fn run_vehicle_json_import(
    tx: &Transaction<'_>,
    json_data: &str,
) -> Result<JsonImportSummary> {
    let bundle: VehicleExportBundle = serde_json::from_str(json_data)?;

    let vehicle_input = NewVehicle {
        year: bundle.vehicle.year,
        make: bundle.vehicle.make.clone(),
        model: bundle.vehicle.model.clone(),
        license_plate: bundle.vehicle.license_plate.clone(),
        vin: bundle.vehicle.vin.clone(),
        notes: bundle.vehicle.notes.clone(),
        icon: bundle.vehicle.icon.clone(),
        color_hex: bundle.vehicle.color_hex.clone(),
    };
    vehicle_input.validate()?;
    let vehicle_icon = vehicle_input.icon.trim();
    let vehicle_color_hex = normalize_color_hex(&vehicle_input.color_hex)?;

    // Validate every child entity upfront inside the transaction so malformed backups abort cleanly.
    for sr in &bundle.service_records {
        NewServiceRecord {
            vehicle_id: 0,
            date: sr.date.clone(),
            odometer: sr.odometer,
            description: sr.description.clone(),
            cost_cents: sr.cost_cents,
            category: sr.category.clone(),
            notes: sr.notes.clone(),
            kind: sr.kind,
        }
        .validate()?;
    }
    for oe in &bundle.odometer_entries {
        NewOdometerEntry {
            vehicle_id: 0,
            date: oe.date.clone(),
            odometer: oe.odometer,
            notes: oe.notes.clone(),
        }
        .validate()?;
    }
    for fe in &bundle.fuel_entries {
        NewFuelEntry {
            vehicle_id: 0,
            date: fe.date.clone(),
            odometer: fe.odometer,
            fuel_milliunits: fe.fuel_milliunits,
            cost_cents: fe.cost_cents,
            is_full_tank: fe.is_full_tank,
            missed_fill_up: fe.missed_fill_up,
            notes: fe.notes.clone(),
        }
        .validate()?;
    }
    for rule in &bundle.maintenance_rules {
        NewMaintenanceRule {
            vehicle_id: 0,
            name: rule.name.clone(),
            interval_odometer: rule.interval_odometer,
            interval_days: rule.interval_days,
            last_completed_date: rule.last_completed_date.clone(),
            last_completed_odometer: rule.last_completed_odometer,
            notes: rule.notes.clone(),
            notifications_enabled: rule.notifications_enabled,
            countdown_display: rule.countdown_display,
            calendar_interval_value: rule.calendar_interval_value,
            calendar_interval_unit: rule.calendar_interval_unit,
            calendar_anchor_date: rule.calendar_anchor_date.clone(),
            reminder_lead_days: rule.reminder_lead_days,
        }
        .validate()?;
    }
    for m in &bundle.modifications {
        NewModification {
            vehicle_id: 0,
            part_name: m.part_name.clone(),
            brand: m.brand.clone(),
            category: m.category.clone(),
            install_date: m.install_date.clone(),
            install_odometer: m.install_odometer,
            cost_cents: m.cost_cents,
            notes: m.notes.clone(),
            maintenance_rule_id: None,
        }
        .validate()?;
    }

    // Match an existing vehicle cleanly without trusting source DB autoincrement IDs.
    let mut matched_id: Option<i64> = None;
    if let Some(vin) = vehicle_input
        .vin
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        matched_id = tx
            .query_row(
                "SELECT id FROM vehicles WHERE TRIM(COALESCE(vin, '')) = ?1 ORDER BY id ASC LIMIT 1",
                params![vin],
                |r| r.get(0),
            )
            .optional()?;
    }
    if matched_id.is_none() {
        matched_id = tx
            .query_row(
                "SELECT id FROM vehicles
                 WHERE year IS ?1 AND make = ?2 AND model = ?3 AND license_plate IS ?4
                 ORDER BY id ASC LIMIT 1",
                params![
                    vehicle_input.year,
                    vehicle_input.make,
                    vehicle_input.model,
                    vehicle_input.license_plate,
                ],
                |r| r.get(0),
            )
            .optional()?;
    }

    let (vehicle_id, created_vehicle) = match matched_id {
        Some(id) => (id, false),
        None => {
            tx.execute(
                "INSERT INTO vehicles (year, make, model, license_plate, vin, notes, icon, color_hex)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
                params![
                    vehicle_input.year,
                    vehicle_input.make,
                    vehicle_input.model,
                    vehicle_input.license_plate,
                    vehicle_input.vin,
                    vehicle_input.notes,
                    vehicle_icon,
                    vehicle_color_hex,
                ],
            )?;
            (tx.last_insert_rowid(), true)
        }
    };

    let mut summary = JsonImportSummary {
        vehicle_id,
        created_vehicle,
        imported_service_records: 0,
        imported_odometer_entries: 0,
        imported_fuel_entries: 0,
        imported_maintenance_rules: 0,
        imported_modifications: 0,
        skipped_duplicates: 0,
    };

    for sr in &bundle.service_records {
        let exists: Option<i64> = {
            let mut stmt = tx.prepare_cached(
                "SELECT 1 FROM service_records
                 WHERE vehicle_id = ?1 AND date = ?2 AND odometer = ?3
                   AND description = ?4 AND cost_cents = ?5
                   AND category IS ?6 AND notes IS ?7
                   AND kind = ?8
                 LIMIT 1",
            )?;
            stmt.query_row(
                params![
                    vehicle_id,
                    sr.date,
                    sr.odometer,
                    sr.description,
                    sr.cost_cents,
                    sr.category,
                    sr.notes,
                    sr.kind.as_str(),
                ],
                |r| r.get(0),
            )
            .optional()?
        };
        if exists.is_some() {
            summary.skipped_duplicates += 1;
        } else {
            let mut stmt = tx.prepare_cached(
                "INSERT INTO service_records
                 (vehicle_id, date, odometer, description, cost_cents, category, notes, kind)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
            )?;
            stmt.execute(params![
                vehicle_id,
                sr.date,
                sr.odometer,
                sr.description,
                sr.cost_cents,
                sr.category,
                sr.notes,
                sr.kind.as_str(),
            ])?;
            summary.imported_service_records += 1;
        }
    }

    for oe in &bundle.odometer_entries {
        let exists: Option<i64> = {
            let mut stmt = tx.prepare_cached(
                "SELECT 1 FROM odometer_entries
                 WHERE vehicle_id = ?1 AND date = ?2 AND odometer = ?3 AND notes IS ?4
                 LIMIT 1",
            )?;
            stmt.query_row(params![vehicle_id, oe.date, oe.odometer, oe.notes], |r| {
                r.get(0)
            })
            .optional()?
        };
        if exists.is_some() {
            summary.skipped_duplicates += 1;
        } else {
            let mut stmt = tx.prepare_cached(
                "INSERT INTO odometer_entries (vehicle_id, date, odometer, notes)
                 VALUES (?1, ?2, ?3, ?4)",
            )?;
            stmt.execute(params![vehicle_id, oe.date, oe.odometer, oe.notes])?;
            summary.imported_odometer_entries += 1;
        }
    }

    for fe in &bundle.fuel_entries {
        let exists: Option<i64> = {
            let mut stmt = tx.prepare_cached(
                "SELECT 1 FROM fuel_entries
                 WHERE vehicle_id = ?1 AND date = ?2 AND odometer IS ?3
                   AND fuel_milliunits = ?4 AND cost_cents = ?5
                   AND is_full_tank = ?6 AND missed_fill_up = ?7 AND notes IS ?8
                 LIMIT 1",
            )?;
            stmt.query_row(
                params![
                    vehicle_id,
                    fe.date,
                    fe.odometer,
                    fe.fuel_milliunits,
                    fe.cost_cents,
                    fe.is_full_tank,
                    fe.missed_fill_up,
                    fe.notes,
                ],
                |r| r.get(0),
            )
            .optional()?
        };
        if exists.is_some() {
            summary.skipped_duplicates += 1;
        } else {
            let mut stmt = tx.prepare_cached(
                "INSERT INTO fuel_entries
                 (vehicle_id, date, odometer, fuel_milliunits, cost_cents, is_full_tank, missed_fill_up, notes)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
            )?;
            stmt.execute(params![
                vehicle_id,
                fe.date,
                fe.odometer,
                fe.fuel_milliunits,
                fe.cost_cents,
                fe.is_full_tank,
                fe.missed_fill_up,
                fe.notes,
            ])?;
            summary.imported_fuel_entries += 1;
        }
    }

    // Restore maintenance_rules before modifications and remap rule IDs cleanly.
    let mut rule_id_map: HashMap<i64, i64> = HashMap::with_capacity(bundle.maintenance_rules.len());
    for rule in &bundle.maintenance_rules {
        let cal_unit_str = rule
            .calendar_interval_unit
            .map(crate::models::CalendarIntervalUnit::as_str);
        let existing_id: Option<i64> = {
            let mut stmt = tx.prepare_cached(
                "SELECT id FROM maintenance_rules
                 WHERE vehicle_id = ?1 AND name = ?2
                   AND interval_odometer IS ?3 AND interval_days IS ?4
                   AND last_completed_date IS ?5 AND last_completed_odometer IS ?6
                   AND notes IS ?7 AND notifications_enabled = ?8
                   AND countdown_display = ?9
                   AND calendar_interval_value IS ?10
                   AND calendar_interval_unit IS ?11
                   AND calendar_anchor_date IS ?12
                   AND reminder_lead_days IS ?13
                 ORDER BY id ASC LIMIT 1",
            )?;
            stmt.query_row(
                params![
                    vehicle_id,
                    rule.name,
                    rule.interval_odometer,
                    rule.interval_days,
                    rule.last_completed_date,
                    rule.last_completed_odometer,
                    rule.notes,
                    rule.notifications_enabled,
                    rule.countdown_display.as_str(),
                    rule.calendar_interval_value,
                    cal_unit_str,
                    rule.calendar_anchor_date,
                    rule.reminder_lead_days,
                ],
                |r| r.get(0),
            )
            .optional()?
        };
        if let Some(target_id) = existing_id {
            rule_id_map.insert(rule.id, target_id);
            summary.skipped_duplicates += 1;
        } else {
            let mut stmt = tx.prepare_cached(
                "INSERT INTO maintenance_rules
                 (vehicle_id, name, interval_odometer, interval_days, last_completed_date,
                  last_completed_odometer, notes, notifications_enabled, countdown_display,
                  calendar_interval_value, calendar_interval_unit, calendar_anchor_date,
                  reminder_lead_days)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)",
            )?;
            stmt.execute(params![
                vehicle_id,
                rule.name,
                rule.interval_odometer,
                rule.interval_days,
                rule.last_completed_date,
                rule.last_completed_odometer,
                rule.notes,
                rule.notifications_enabled,
                rule.countdown_display.as_str(),
                rule.calendar_interval_value,
                cal_unit_str,
                rule.calendar_anchor_date,
                rule.reminder_lead_days,
            ])?;
            let new_rule_id = tx.last_insert_rowid();
            rule_id_map.insert(rule.id, new_rule_id);
            summary.imported_maintenance_rules += 1;
        }
    }

    for m in &bundle.modifications {
        let mapped_rule_id = m
            .maintenance_rule_id
            .and_then(|old_id| rule_id_map.get(&old_id).copied());
        let exists: Option<i64> = {
            let mut stmt = tx.prepare_cached(
                "SELECT 1 FROM modifications
                 WHERE vehicle_id = ?1
                   AND part_name = ?2
                   AND brand IS ?3
                   AND category = ?4
                   AND install_date = ?5
                   AND install_odometer IS ?6
                   AND cost_cents = ?7
                   AND notes IS ?8
                   AND maintenance_rule_id IS ?9
                 LIMIT 1",
            )?;
            stmt.query_row(
                params![
                    vehicle_id,
                    m.part_name,
                    m.brand,
                    m.category,
                    m.install_date,
                    m.install_odometer,
                    m.cost_cents,
                    m.notes,
                    mapped_rule_id,
                ],
                |r| r.get(0),
            )
            .optional()?
        };
        if exists.is_some() {
            summary.skipped_duplicates += 1;
        } else {
            let mut stmt = tx.prepare_cached(
                "INSERT INTO modifications
                 (vehicle_id, part_name, brand, category, install_date, install_odometer, cost_cents, notes, maintenance_rule_id)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            )?;
            stmt.execute(params![
                vehicle_id,
                m.part_name,
                m.brand,
                m.category,
                m.install_date,
                m.install_odometer,
                m.cost_cents,
                m.notes,
                mapped_rule_id,
            ])?;
            summary.imported_modifications += 1;
        }
    }

    Ok(summary)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::Database;
    use crate::models::{DEFAULT_VEHICLE_COLOR_HEX, DEFAULT_VEHICLE_ICON, NewVehicle};

    fn sample_vehicle(db: &Database) -> i64 {
        db.create_vehicle(&NewVehicle {
            year: Some(2021),
            make: "Subaru".to_owned(),
            model: "Outback".to_owned(),
            license_plate: None,
            vin: None,
            notes: None,
            icon: DEFAULT_VEHICLE_ICON.to_owned(),
            color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
        })
        .expect("create vehicle")
        .id
    }

    #[test]
    fn detects_lubelogger_headers_with_bom_and_spacing() {
        let fuel = StringRecord::from(vec![
            "\u{feff}Date",
            "Odometer",
            "FuelConsumed",
            "Cost",
            "IsFillToFull",
            "MissedFuelUp",
            "Notes",
        ]);
        assert_eq!(detect_import_kind(&fuel).expect("fuel"), ImportKind::Fuel);

        let service = StringRecord::from(vec!["Date", "Odometer", "Description", "Cost", "Notes"]);
        assert_eq!(
            detect_import_kind(&service).expect("service"),
            ImportKind::Service
        );

        let odometer = StringRecord::from(vec!["Date", "Odometer", "Notes"]);
        assert_eq!(
            detect_import_kind(&odometer).expect("odometer"),
            ImportKind::Odometer
        );

        let rule = StringRecord::from(vec![
            "Description",
            "Mileage Interval",
            "Day Interval",
            "Last Completed Date",
            "Last Completed Odometer",
        ]);
        assert_eq!(detect_import_kind(&rule).expect("rule"), ImportKind::Rule);

        let unknown = StringRecord::from(vec!["Foo", "Bar"]);
        assert!(matches!(
            detect_import_kind(&unknown),
            Err(OpenDiffError::CsvImport { row: 0, .. })
        ));
    }

    #[test]
    fn parses_currency_strings_without_floats() {
        assert_eq!(parse_cost_cents("", 2).expect("blank"), 0);
        assert_eq!(parse_cost_cents("  ", 2).expect("spaces"), 0);
        assert_eq!(parse_cost_cents("$0.00", 2).expect("zero"), 0);
        assert_eq!(parse_cost_cents("$1,234.56", 2).expect("comma"), 123_456);
        assert_eq!(parse_cost_cents("47.25", 2).expect("plain"), 4725);
        assert_eq!(parse_cost_cents("$50", 2).expect("whole"), 5000);
        assert_eq!(parse_cost_cents("12.5", 2).expect("one decimal"), 1250);
        assert_eq!(parse_cost_cents("12.345", 2).expect("round up"), 1235);
        assert_eq!(parse_cost_cents("12.344", 2).expect("round down"), 1234);

        assert!(matches!(
            parse_cost_cents("-$12.34", 2),
            Err(OpenDiffError::NegativeValue {
                field: "cost_cents",
                value: -1234
            })
        ));
        assert!(matches!(
            parse_cost_cents("$abc", 2),
            Err(OpenDiffError::CsvImport { row: 2, .. })
        ));
    }

    #[test]
    fn parses_milliunits_with_half_up_rounding_and_rejects_bad_inputs() {
        assert_eq!(parse_fuel_milliunits("13.45", 2).expect("2 dec"), 13_450);
        assert_eq!(parse_fuel_milliunits("13.4", 2).expect("1 dec"), 13_400);
        assert_eq!(parse_fuel_milliunits("13", 2).expect("0 dec"), 13_000);
        assert_eq!(parse_fuel_milliunits("13.456", 2).expect("3 dec"), 13_456);
        assert_eq!(
            parse_fuel_milliunits("13.4564", 2).expect("truncate down"),
            13_456
        );
        assert_eq!(
            parse_fuel_milliunits("13.4565", 2).expect("round up"),
            13_457
        );
        assert_eq!(
            parse_fuel_milliunits("13.9995", 2).expect("carry round up"),
            14_000
        );
        assert_eq!(
            parse_fuel_milliunits("1,000.5", 2).expect("comma"),
            1_000_500
        );

        assert!(matches!(
            parse_fuel_milliunits("", 2),
            Err(OpenDiffError::CsvImport { row: 2, .. })
        ));
        assert!(matches!(
            parse_fuel_milliunits("-1.25", 2),
            Err(OpenDiffError::NegativeValue {
                field: "fuel_milliunits",
                value: -1250
            })
        ));
    }

    #[test]
    fn normalizes_lubelogger_dates_and_booleans() {
        assert_eq!(
            normalize_lubelogger_date("2026-03-15").expect("iso"),
            "2026-03-15"
        );
        assert_eq!(
            normalize_lubelogger_date("3/5/2026").expect("m/d/yyyy"),
            "2026-03-05"
        );
        assert_eq!(
            normalize_lubelogger_date("12/01/2026").expect("mm/dd/yyyy"),
            "2026-12-01"
        );
        assert_eq!(
            normalize_lubelogger_date("2026-03-15T14:30:00Z").expect("rfc3339"),
            "2026-03-15"
        );
        assert_eq!(
            normalize_lubelogger_date("2026-03-15 08:15:00").expect("space ts"),
            "2026-03-15"
        );

        assert!(matches!(
            normalize_lubelogger_date("02/30/2026"),
            Err(OpenDiffError::InvalidDate { .. })
        ));
        assert!(matches!(
            normalize_lubelogger_date(""),
            Err(OpenDiffError::InvalidDate { .. })
        ));

        assert!(parse_bool_tolerant("True", false, 2).expect("true"));
        assert!(parse_bool_tolerant("1", false, 2).expect("1"));
        assert!(parse_bool_tolerant("Yes", false, 2).expect("yes"));
        assert!(!parse_bool_tolerant("False", true, 2).expect("false"));
        assert!(!parse_bool_tolerant("0", true, 2).expect("0"));
        assert!(!parse_bool_tolerant("No", true, 2).expect("no"));
        assert!(parse_bool_tolerant("", true, 2).expect("default true"));
        assert!(matches!(
            parse_bool_tolerant("maybe", true, 2),
            Err(OpenDiffError::CsvImport { row: 2, .. })
        ));
    }

    #[test]
    fn imports_all_four_lubelogger_csv_types_and_skips_duplicates() {
        let mut db = Database::open_in_memory().expect("open db");
        let vid = sample_vehicle(&db);

        let service_csv = "\
Date,Odometer,Description,Cost,Category,Notes
3/1/2026,\"45,000\",Oil Change,\"$1,234.56\",Maintenance,Full synthetic
2026-03-15T10:00:00Z,45200,Wiper Blades,,Maintenance,
";
        let s_summary = db
            .import_lubelogger_csv(vid, service_csv.as_bytes(), None)
            .expect("import service");
        assert_eq!(
            s_summary,
            ImportSummary {
                kind: ImportKind::Service,
                imported_count: 2,
                skipped_duplicates: 0,
            }
        );

        // Re-importing skips both rows
        let s_reimport = db
            .import_lubelogger_csv(vid, service_csv.as_bytes(), Some(ImportKind::Service))
            .expect("reimport service");
        assert_eq!(
            s_reimport,
            ImportSummary {
                kind: ImportKind::Service,
                imported_count: 0,
                skipped_duplicates: 2,
            }
        );

        let odom_csv = "\
Date,Odometer,Notes
03/20/2026,\"45,500\",Highway check
";
        let o_summary = db
            .import_lubelogger_csv(vid, odom_csv.as_bytes(), None)
            .expect("import odom");
        assert_eq!(o_summary.kind, ImportKind::Odometer);
        assert_eq!(o_summary.imported_count, 1);

        let fuel_csv = "\
Date,Odometer,FuelConsumed,Cost,IsFillToFull,MissedFuelUp,Notes
3/1/2026,45000,13.45,$47.25,True,False,Shell
3/10/2026,45320,10.1235,$36.10,Yes,No,
3/18/2026,45600,8.5,30.00,0,1,Partial after missed
";
        let f_summary = db
            .import_lubelogger_csv(vid, fuel_csv.as_bytes(), None)
            .expect("import fuel");
        assert_eq!(f_summary.kind, ImportKind::Fuel);
        assert_eq!(f_summary.imported_count, 3);

        let fuel_entries = db.list_fuel_entries(vid).expect("list fuel");
        assert_eq!(fuel_entries.len(), 3);
        // Ordered DESC by date
        assert!(!fuel_entries[0].is_full_tank);
        assert!(fuel_entries[0].missed_fill_up);
        assert_eq!(fuel_entries[1].fuel_milliunits, 10_124);
        assert_eq!(fuel_entries[2].fuel_milliunits, 13_450);
        assert_eq!(fuel_entries[2].cost_cents, 4725);

        let rule_csv = "\
Name,IntervalOdometer,IntervalDays,LastCompletedDate,LastCompletedOdometer,Notes
Oil Change,5000,180,3/1/2026,\"45,000\",0W-20
";
        let r_summary = db
            .import_lubelogger_csv(vid, rule_csv.as_bytes(), None)
            .expect("import rule");
        assert_eq!(r_summary.kind, ImportKind::Rule);
        assert_eq!(r_summary.imported_count, 1);
        let rules = db.list_maintenance_rules(vid).expect("list rules");
        assert_eq!(rules.len(), 1);
        assert!(rules[0].notifications_enabled);
    }

    #[test]
    fn imports_fuel_csv_with_blank_or_missing_odometer_and_skips_duplicates() {
        let mut db = Database::open_in_memory().expect("open db");
        let vid = sample_vehicle(&db);

        let csv_blank_cell = "\
Date,Odometer,FuelConsumed,Cost,IsFillToFull,MissedFuelUp,Notes
2026-03-01,,12.345,$42.00,True,False,Pump scan without odometer
2026-03-05,45100,11.000,$39.00,True,False,
";
        let first = db
            .import_lubelogger_csv(vid, csv_blank_cell.as_bytes(), None)
            .expect("import blank odometer cell");
        assert_eq!(first.kind, ImportKind::Fuel);
        assert_eq!(first.imported_count, 2);
        assert_eq!(first.skipped_duplicates, 0);

        let entries = db.list_fuel_entries(vid).expect("list fuel");
        assert_eq!(entries.len(), 2);
        assert_eq!(entries[0].odometer, Some(45_100));
        assert_eq!(entries[1].odometer, None);

        // Re-importing with NULL odometer uses `odometer IS ?3` and skips duplicates cleanly.
        let second = db
            .import_lubelogger_csv(vid, csv_blank_cell.as_bytes(), None)
            .expect("reimport blank odometer cell");
        assert_eq!(second.imported_count, 0);
        assert_eq!(second.skipped_duplicates, 2);

        // Also support fuel CSV with no Odometer column at all.
        let csv_no_col = "\
Date,FuelConsumed,Cost,IsFillToFull
2026-03-10,9.500,$33.25,True
";
        let third = db
            .import_lubelogger_csv(vid, csv_no_col.as_bytes(), None)
            .expect("import fuel without odometer column");
        assert_eq!(third.kind, ImportKind::Fuel);
        assert_eq!(third.imported_count, 1);
        assert_eq!(
            db.list_fuel_entries(vid).expect("list fuel")[0].odometer,
            None
        );
    }

    #[test]
    fn malformed_row_rolls_back_entire_import_transaction() {
        let mut db = Database::open_in_memory().expect("open db");
        let vid = sample_vehicle(&db);

        let bad_csv = "\
Date,Odometer,FuelConsumed,Cost,IsFillToFull,MissedFuelUp
2026-03-01,45000,12.00,$40.00,True,False
2026-03-05,not_an_odometer,10.00,$35.00,True,False
";
        let err = db
            .import_lubelogger_csv(vid, bad_csv.as_bytes(), None)
            .expect_err("malformed row must fail");
        assert!(matches!(err, OpenDiffError::CsvImport { row: 3, .. }));
        assert!(db.list_fuel_entries(vid).expect("list").is_empty());
    }

    #[test]
    fn imports_upgrades_csv_and_skips_duplicates() {
        let mut db = Database::open_in_memory().expect("open db");
        let vid = sample_vehicle(&db);

        let upgrades_csv = "\
Date,Odometer,Description,Brand,Category,Cost,Notes
2026-02-01,42000,Rear Sway Bar,Whiteline,Suspension,$285.00,22mm solid
2026-02-15,,Shift Knob,Billetworkz,Interior,85.50,Weighted
";
        let summary = db
            .import_lubelogger_csv(vid, upgrades_csv.as_bytes(), None)
            .expect("import upgrades");
        assert_eq!(
            summary,
            ImportSummary {
                kind: ImportKind::Upgrade,
                imported_count: 2,
                skipped_duplicates: 0,
            }
        );

        let reimport = db
            .import_lubelogger_csv(vid, upgrades_csv.as_bytes(), Some(ImportKind::Upgrade))
            .expect("reimport upgrades");
        assert_eq!(reimport.imported_count, 0);
        assert_eq!(reimport.skipped_duplicates, 2);

        let mods = db.list_modifications(vid).expect("list mods");
        assert_eq!(mods.len(), 2);
        assert_eq!(mods[0].part_name, "Shift Knob");
        assert_eq!(mods[0].install_odometer, None);
        assert_eq!(mods[0].cost_cents, 8_550);
        assert_eq!(mods[1].part_name, "Rear Sway Bar");
        assert_eq!(mods[1].install_odometer, Some(42_000));
        assert_eq!(mods[1].cost_cents, 28_500);
    }

    #[test]
    fn json_backup_restore_remaps_rules_is_duplicate_safe_and_atomic() {
        let source = Database::open_in_memory().expect("source db");
        let v = source
            .create_vehicle(&NewVehicle {
                year: Some(2022),
                make: "Subaru".to_owned(),
                model: "WRX".to_owned(),
                license_plate: Some("WRX-22".to_owned()),
                vin: Some("JF1VBAB64N0000001".to_owned()),
                notes: Some("Track build".to_owned()),
                icon: "sedan".to_owned(),
                color_hex: "#2563eb".to_owned(),
            })
            .expect("create vehicle");

        source
            .create_service_record(&NewServiceRecord {
                vehicle_id: v.id,
                date: "2026-01-10".to_owned(),
                odometer: 18_000,
                description: "Synthetic Oil".to_owned(),
                cost_cents: 8_500,
                category: Some("Maintenance".to_owned()),
                notes: None,
                kind: ServiceKind::Service,
            })
            .expect("sr");
        source
            .create_odometer_entry(&NewOdometerEntry {
                vehicle_id: v.id,
                date: "2026-01-15".to_owned(),
                odometer: 18_200,
                notes: None,
            })
            .expect("odom");
        source
            .create_fuel_entry(&NewFuelEntry {
                vehicle_id: v.id,
                date: "2026-01-20".to_owned(),
                odometer: Some(18_400),
                fuel_milliunits: 12_500,
                cost_cents: 4_875,
                is_full_tank: true,
                missed_fill_up: false,
                notes: None,
            })
            .expect("fuel 1");
        source
            .create_fuel_entry(&NewFuelEntry {
                vehicle_id: v.id,
                date: "2026-01-25".to_owned(),
                odometer: None,
                fuel_milliunits: 11_000,
                cost_cents: 4_180,
                is_full_tank: true,
                missed_fill_up: false,
                notes: Some("No odom scan".to_owned()),
            })
            .expect("fuel 2");
        let (linked_mod, linked_rule) = source
            .create_modification_with_rule(
                NewModification {
                    vehicle_id: v.id,
                    part_name: "Coilover Kit".to_owned(),
                    brand: Some("RCE".to_owned()),
                    category: "Suspension".to_owned(),
                    install_date: "2026-02-01".to_owned(),
                    install_odometer: Some(19_000),
                    cost_cents: 150_000,
                    notes: None,
                    maintenance_rule_id: None,
                },
                Some(crate::models::NewLinkedMaintenanceRule {
                    service_type: Some("Damper Rebuild".to_owned()),
                    interval_miles: Some(30_000),
                    interval_months: None,
                    notes: None,
                    countdown_display: CountdownDisplay::Miles,
                }),
            )
            .expect("mod with rule");
        let orig_rule = linked_rule.expect("orig rule");
        assert_eq!(linked_mod.maintenance_rule_id, Some(orig_rule.id));
        source
            .create_maintenance_rule(&NewMaintenanceRule {
                vehicle_id: v.id,
                name: "Silent Check".to_owned(),
                interval_odometer: None,
                interval_days: Some(365),
                last_completed_date: Some("2026-01-01".to_owned()),
                last_completed_odometer: None,
                notes: None,
                notifications_enabled: false,
                countdown_display: CountdownDisplay::Days,
                calendar_interval_value: None,
                calendar_interval_unit: None,
                calendar_anchor_date: None,
                reminder_lead_days: None,
            })
            .expect("muted rule");

        let backup_json = source.export_vehicle_json(v.id).expect("export json");

        // Restore into a second DB that already has another vehicle so IDs differ cleanly
        let mut target = Database::open_in_memory().expect("target db");
        target
            .create_vehicle(&NewVehicle {
                year: Some(1999),
                make: "Mazda".to_owned(),
                model: "MX-5".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: DEFAULT_VEHICLE_ICON.to_owned(),
                color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
            })
            .expect("existing vehicle");

        let first = target
            .import_vehicle_json(&backup_json)
            .expect("first json restore");
        assert!(first.created_vehicle);
        assert_eq!(first.vehicle_id, 2);
        assert_eq!(first.imported_service_records, 1);
        assert_eq!(first.imported_odometer_entries, 1);
        assert_eq!(first.imported_fuel_entries, 2);
        assert_eq!(first.imported_maintenance_rules, 2);
        assert_eq!(first.imported_modifications, 1);
        assert_eq!(first.skipped_duplicates, 0);

        let restored_vehicle = target
            .get_vehicle(first.vehicle_id)
            .expect("restored vehicle");
        assert_eq!(restored_vehicle.icon, "sedan");
        assert_eq!(restored_vehicle.color_hex, "#2563EB");

        let restored_rules = target
            .list_maintenance_rules(first.vehicle_id)
            .expect("restored rules");
        let restored_damper = restored_rules
            .iter()
            .find(|r| r.name == "Damper Rebuild")
            .expect("damper rule");
        assert!(restored_damper.notifications_enabled);
        assert_eq!(restored_damper.countdown_display, CountdownDisplay::Miles);
        let restored_silent = restored_rules
            .iter()
            .find(|r| r.name == "Silent Check")
            .expect("silent rule");
        assert!(!restored_silent.notifications_enabled);
        assert_eq!(restored_silent.countdown_display, CountdownDisplay::Days);

        let restored_mods = target
            .list_modifications(first.vehicle_id)
            .expect("restored mods");
        assert_eq!(
            restored_mods[0].maintenance_rule_id,
            Some(restored_damper.id)
        );
        let restored_fuel = target
            .list_fuel_entries(first.vehicle_id)
            .expect("restored fuel");
        assert_eq!(restored_fuel[0].odometer, None);
        assert_eq!(restored_fuel[1].odometer, Some(18_400));

        // Second import matches same vehicle and skips all duplicates
        let second = target
            .import_vehicle_json(&backup_json)
            .expect("second json restore");
        assert!(!second.created_vehicle);
        assert_eq!(second.vehicle_id, first.vehicle_id);
        assert_eq!(second.imported_service_records, 0);
        assert_eq!(second.imported_fuel_entries, 0);
        assert_eq!(second.imported_modifications, 0);
        assert_eq!(second.skipped_duplicates, 7);

        // Malformed backup rolls back atomically
        let bad_json = backup_json.replace("2026-01-10", "not-a-date");
        assert!(target.import_vehicle_json(&bad_json).is_err());
        assert_eq!(target.list_vehicles().expect("vehicles").len(), 2);
    }

    #[test]
    fn json_backup_restore_supports_pre_v5_vehicles_without_appearance_fields() {
        let mut target = Database::open_in_memory().expect("target db");
        let pre_v5_json = r#"{
            "schema_version": 4,
            "vehicle": {
                "id": 99,
                "year": 2018,
                "make": "Toyota",
                "model": "Tacoma",
                "license_plate": null,
                "vin": null,
                "notes": "Pre-v5 backup"
            },
            "current_odometer": null,
            "service_records": [
                {
                    "id": 5,
                    "vehicle_id": 99,
                    "date": "2026-01-01",
                    "odometer": 50000,
                    "description": "Legacy Oil Change",
                    "cost_cents": 8500,
                    "category": "Maintenance",
                    "notes": null
                }
            ],
            "odometer_entries": [],
            "fuel_entries": [],
            "fuel_economy_stats": {
                "entry_count": 0,
                "total_fuel_milliunits": 0,
                "total_cost_cents": 0,
                "tracked_distance": 0,
                "tracked_fuel_milliunits": 0,
                "overall_economy_hundredths": null,
                "segments": []
            },
            "maintenance_rules": [
                {
                    "id": 12,
                    "vehicle_id": 99,
                    "name": "Oil Change",
                    "interval_odometer": 5000,
                    "interval_days": 180,
                    "last_completed_date": "2026-01-01",
                    "last_completed_odometer": 50000,
                    "notes": null
                }
            ],
            "modifications": [],
            "build_cost_summary": {
                "total_cost_cents": 0,
                "mod_count": 0,
                "by_category": []
            }
        }"#;

        let summary = target
            .import_vehicle_json(pre_v5_json)
            .expect("restore pre-v5 json");
        assert!(summary.created_vehicle);
        let restored = target
            .get_vehicle(summary.vehicle_id)
            .expect("fetch restored");
        assert_eq!(restored.icon, DEFAULT_VEHICLE_ICON);
        assert_eq!(restored.color_hex, DEFAULT_VEHICLE_COLOR_HEX);
        let records = target
            .list_service_records(summary.vehicle_id)
            .expect("fetch restored service records");
        assert_eq!(records.len(), 1);
        assert_eq!(records[0].kind, ServiceKind::Service);
        let rules = target
            .list_maintenance_rules(summary.vehicle_id)
            .expect("fetch restored rules");
        assert_eq!(rules.len(), 1);
        assert!(rules[0].notifications_enabled);
        assert_eq!(rules[0].countdown_display, CountdownDisplay::Both);
    }

    #[test]
    fn json_backup_restore_supports_pre_v8_rules_without_countdown_display() {
        let mut target = Database::open_in_memory().expect("target db");
        let pre_v8_json = r##"{
            "schema_version": 7,
            "vehicle": {
                "id": 77,
                "year": 2021,
                "make": "Subaru",
                "model": "Outback",
                "license_plate": "V7-TEST",
                "vin": null,
                "notes": "Pre-v8 backup",
                "icon": "suv",
                "color_hex": "#15803D"
            },
            "current_odometer": 42000,
            "service_records": [],
            "odometer_entries": [],
            "fuel_entries": [],
            "fuel_economy_stats": {
                "entry_count": 0,
                "total_fuel_milliunits": 0,
                "total_cost_cents": 0,
                "tracked_distance": 0,
                "tracked_fuel_milliunits": 0,
                "overall_economy_hundredths": null,
                "segments": []
            },
            "maintenance_rules": [
                {
                    "id": 21,
                    "vehicle_id": 77,
                    "name": "Brake Fluid",
                    "interval_odometer": 30000,
                    "interval_days": 730,
                    "last_completed_date": "2026-01-01",
                    "last_completed_odometer": 30000,
                    "notes": "DOT4",
                    "notifications_enabled": false
                }
            ],
            "modifications": [],
            "build_cost_summary": {
                "total_cost_cents": 0,
                "mod_count": 0,
                "by_category": []
            }
        }"##;

        let summary = target
            .import_vehicle_json(pre_v8_json)
            .expect("restore pre-v8 json");
        assert!(summary.created_vehicle);
        assert_eq!(summary.imported_maintenance_rules, 1);

        let rules = target
            .list_maintenance_rules(summary.vehicle_id)
            .expect("list restored pre-v8 rules");
        assert_eq!(rules.len(), 1);
        assert_eq!(rules[0].name, "Brake Fluid");
        assert!(!rules[0].notifications_enabled);
        assert_eq!(rules[0].countdown_display, CountdownDisplay::Both);
    }

    #[test]
    fn imports_lubelogger_repairs_csv_as_repair_kind_distinct_from_service() {
        let mut db = Database::open_in_memory().expect("open db");
        let vid = sample_vehicle(&db);

        let repairs_csv = "\
Date,Odometer,Description,Cost,Notes
2026-04-01,51200,Alternator Replacement,$420.00,OEM reman
";
        let r_summary = db
            .import_lubelogger_csv(vid, repairs_csv.as_bytes(), Some(ImportKind::Repair))
            .expect("import repair");
        assert_eq!(
            r_summary,
            ImportSummary {
                kind: ImportKind::Repair,
                imported_count: 1,
                skipped_duplicates: 0,
            }
        );

        let r_reimport = db
            .import_lubelogger_csv(vid, repairs_csv.as_bytes(), Some(ImportKind::Repair))
            .expect("reimport repair");
        assert_eq!(r_reimport.imported_count, 0);
        assert_eq!(r_reimport.skipped_duplicates, 1);

        let records = db.list_service_records(vid).expect("list records");
        assert_eq!(records.len(), 1);
        assert_eq!(records[0].kind, ServiceKind::Repair);
        assert_eq!(records[0].description, "Alternator Replacement");
    }

    #[test]
    fn detects_repairs_from_filename_and_respects_explicit_override() {
        let headers = StringRecord::from(vec!["Date", "Odometer", "Description", "Cost", "Notes"]);
        assert_eq!(
            detect_import_kind_for_filename(&headers, Some("repairs.csv")).expect("repairs.csv"),
            ImportKind::Repair
        );
        assert_eq!(
            detect_import_kind_for_filename(&headers, Some("RepairRecords.CSV"))
                .expect("RepairRecords.CSV"),
            ImportKind::Repair
        );
        assert_eq!(
            detect_import_kind_for_filename(&headers, Some("service.csv")).expect("service.csv"),
            ImportKind::Service
        );
        // Folder containing "repair" must not misclassify a basename like service.csv.
        assert_eq!(
            detect_import_kind_for_filename(&headers, Some("repairs_backup/service.csv"))
                .expect("folder named repair with service.csv"),
            ImportKind::Service
        );

        let dir = tempfile::tempdir().expect("tempdir");
        let repairs_path = dir.path().join("repairrecords.csv");
        let service_path = dir.path().join("service.csv");
        let csv_body = "\
Date,Odometer,Description,Cost,Notes
2026-04-02,51500,Starter Motor,$385.00,Bosch
";
        std::fs::write(&repairs_path, csv_body).expect("write repairs csv");
        std::fs::write(
            &service_path,
            "\
Date,Odometer,Description,Cost,Notes
2026-04-03,51600,Brake Fluid Flush,$120.00,DOT4
",
        )
        .expect("write service csv");

        let mut db = Database::open_in_memory().expect("open db");
        let vid = sample_vehicle(&db);

        // Filename auto-detection picks ImportKind::Repair when kind_override is None.
        let auto_repair = db
            .import_lubelogger_csv_file(vid, &repairs_path, None)
            .expect("auto-detect repairs file");
        assert_eq!(auto_repair.kind, ImportKind::Repair);
        assert_eq!(auto_repair.imported_count, 1);

        // Explicit Some(ImportKind::Service) overrides a filename containing "repair".
        let forced_service = db
            .import_lubelogger_csv_file(vid, &repairs_path, Some(ImportKind::Service))
            .expect("explicit service override");
        assert_eq!(forced_service.kind, ImportKind::Service);
        assert_eq!(forced_service.imported_count, 1);

        // Explicit Some(ImportKind::Repair) overrides a generic service.csv filename.
        let forced_repair = db
            .import_lubelogger_csv_file(vid, &service_path, Some(ImportKind::Repair))
            .expect("explicit repair override");
        assert_eq!(forced_repair.kind, ImportKind::Repair);
        assert_eq!(forced_repair.imported_count, 1);

        let all_records = db.list_service_records(vid).expect("list all");
        assert_eq!(all_records.len(), 3);
        let brake = all_records
            .iter()
            .find(|r| r.description == "Brake Fluid Flush")
            .expect("brake record");
        assert_eq!(brake.kind, ServiceKind::Repair);
    }
}
