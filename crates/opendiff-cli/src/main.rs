use std::env;
use std::fmt;
use std::fs;
use std::io::{self, IsTerminal, Write};
use std::process::ExitCode;

use std::path::Path;

use opendiff_core::{
    CountdownDisplay, DEFAULT_VEHICLE_COLOR_HEX, DEFAULT_VEHICLE_ICON, Database, DueStatus,
    ImportKind, NewFuelEntry, NewLinkedMaintenanceRule, NewMaintenanceRule, NewModification,
    NewOdometerEntry, NewServiceRecord, NewVehicle, OpenDiffError, ServiceKind, UpdateModification,
    Vehicle, effective_unit_price_milliunits, parse_fuel_receipt, parse_fuel_receipt_blocks_json,
    today_iso_date, validate_iso_date,
};

const DEFAULT_DB_PATH: &str = "dev.sqlite";

#[derive(Debug)]
enum CliError {
    Core(OpenDiffError),
    Io(io::Error),
    Usage(String),
}

impl fmt::Display for CliError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Core(err) => write!(f, "{err}"),
            Self::Io(err) => write!(f, "I/O error: {err}"),
            Self::Usage(msg) => write!(f, "{msg}"),
        }
    }
}

impl From<OpenDiffError> for CliError {
    fn from(value: OpenDiffError) -> Self {
        Self::Core(value)
    }
}

impl From<io::Error> for CliError {
    fn from(value: io::Error) -> Self {
        Self::Io(value)
    }
}

#[derive(Debug, PartialEq, Eq)]
struct ParsedArgs {
    db_path: Option<String>,
    command: Command,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ExportFormat {
    Markdown,
    Json,
    Pdf,
    Csv,
    LubeLogger,
}

#[derive(Debug, PartialEq, Eq)]
enum Command {
    Export {
        vehicle_id: i64,
        format: ExportFormat,
        out_path: Option<String>,
    },
    Help,
    Status,
    Seed,
    Ocr {
        raw_text: Option<String>,
        file_path: Option<String>,
        blocks_json_path: Option<String>,
    },
    Import {
        vehicle_id: i64,
        csv_path: String,
        kind: Option<ImportKind>,
    },
    ImportJson {
        json_path: String,
    },
    Due {
        vehicle_id: Option<i64>,
        reference_date: Option<String>,
        odometer_override: Option<i64>,
    },
    Stats {
        vehicle_id: Option<i64>,
    },
    VehicleAdd(NewVehicle),
    VehicleList,
    VehicleShow {
        id: i64,
    },
    VehicleDelete {
        id: i64,
    },
    ServiceAdd(NewServiceRecord),
    ServiceList {
        vehicle_id: i64,
    },
    OdometerAdd(NewOdometerEntry),
    OdometerList {
        vehicle_id: i64,
    },
    FuelAdd(NewFuelEntry),
    FuelList {
        vehicle_id: i64,
    },
    RuleAdd(NewMaintenanceRule),
    RuleList {
        vehicle_id: i64,
    },
    ModAdd {
        input: NewModification,
        linked_rule: Option<NewLinkedMaintenanceRule>,
    },
    ModList {
        vehicle_id: i64,
        category: Option<String>,
    },
    ModShow {
        id: i64,
    },
    ModUpdate {
        id: i64,
        input: UpdateModification,
    },
    ModDelete {
        id: i64,
    },
    ModSummary {
        vehicle_id: i64,
    },
}

fn main() -> ExitCode {
    let raw_args: Vec<String> = env::args().skip(1).collect();
    let mut stdout = io::stdout().lock();
    let stdout_is_terminal = stdout.is_terminal();
    let mut stderr = io::stderr().lock();

    match run_cli_with_tty(&raw_args, &mut stdout, stdout_is_terminal) {
        Ok(()) => ExitCode::SUCCESS,
        Err(err) => {
            let _ = writeln!(stderr, "Error: {err}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
fn run_cli(raw_args: &[String], out: &mut dyn Write) -> Result<(), CliError> {
    run_cli_with_tty(raw_args, out, false)
}

fn run_cli_with_tty(
    raw_args: &[String],
    out: &mut dyn Write,
    stdout_is_terminal: bool,
) -> Result<(), CliError> {
    let parsed = parse_args(raw_args)?;
    if stdout_is_terminal
        && matches!(
            parsed.command,
            Command::Export {
                format: ExportFormat::Pdf,
                out_path: None,
                ..
            }
        )
    {
        return Err(CliError::Usage(
            "refusing to write binary PDF bytes to a terminal; pass --out <PATH> or redirect stdout"
                .to_owned(),
        ));
    }
    match parsed.command {
        Command::Help => {
            print_help(out)?;
            Ok(())
        }
        Command::Ocr {
            raw_text,
            file_path,
            blocks_json_path,
        } => execute_ocr_command(raw_text, file_path, blocks_json_path, out),
        other => {
            let db_path = parsed
                .db_path
                .or_else(|| env::var("OPENDIFF_DB").ok())
                .unwrap_or_else(|| DEFAULT_DB_PATH.to_owned());

            let mut db = Database::open(&db_path)?;
            execute_command(&mut db, &db_path, other, out)
        }
    }
}

fn execute_ocr_command(
    raw_text: Option<String>,
    file_path: Option<String>,
    blocks_json_path: Option<String>,
    out: &mut dyn Write,
) -> Result<(), CliError> {
    let parsed = match (raw_text, file_path, blocks_json_path) {
        (Some(t), None, None) => parse_fuel_receipt(&t),
        (None, Some(path), None) => {
            let text = fs::read_to_string(&path)?;
            parse_fuel_receipt(&text)
        }
        (None, None, Some(path)) => {
            let raw_json = fs::read_to_string(&path)?;
            parse_fuel_receipt_blocks_json(&raw_json)?
        }
        _ => {
            return Err(CliError::Usage(
                "usage: ocr (--text <RAW_TEXT> | --file <PATH> | --blocks-json <PATH>)".to_owned(),
            ));
        }
    };

    let total_str = parsed
        .total_cost_cents
        .map(|c| format!("{} ({c} cents)", format_cents(c)))
        .unwrap_or_else(|| "none".to_owned());
    let vol_str = parsed
        .volume_milliunits
        .map(|v| format!("{} ({v} milliunits)", format_milliunits(v)))
        .unwrap_or_else(|| "none".to_owned());
    let price_str = parsed
        .unit_price_milliunits
        .map(|p| format!("${} ({p} milliunits)", format_milliunits(p)))
        .unwrap_or_else(|| "none".to_owned());
    let effective_str = match (parsed.total_cost_cents, parsed.volume_milliunits) {
        (Some(total), Some(vol)) => effective_unit_price_milliunits(total, vol)
            .map(|p| format!("${} ({p} milliunits)", format_milliunits(p)))
            .unwrap_or_else(|| "none".to_owned()),
        _ => "none".to_owned(),
    };
    let odom_str = parsed
        .odometer
        .map(|o| o.to_string())
        .unwrap_or_else(|| "none".to_owned());
    let date_str = parsed.date.as_deref().unwrap_or("none");
    let math_str = match parsed.math_consistent {
        Some(true) => "CONSISTENT",
        Some(false) => "MISMATCH",
        None => "n/a",
    };

    writeln!(out, "OCR Fuel Receipt Parse:")?;
    writeln!(out, "  Total Cost:     {total_str}")?;
    writeln!(out, "  Volume:         {vol_str}")?;
    writeln!(out, "  Unit Price:     {price_str}")?;
    writeln!(out, "  Effective $/Gal: {effective_str}")?;
    writeln!(out, "  Odometer:       {odom_str}")?;
    writeln!(out, "  Date:           {date_str}")?;
    writeln!(out, "  Math Check:     {math_str}")?;
    Ok(())
}

fn execute_command(
    db: &mut Database,
    db_label: &str,
    command: Command,
    out: &mut dyn Write,
) -> Result<(), CliError> {
    match command {
        Command::Help => print_help(out)?,
        Command::Ocr {
            raw_text,
            file_path,
            blocks_json_path,
        } => execute_ocr_command(raw_text, file_path, blocks_json_path, out)?,
        Command::Status => {
            let status = db.pragma_status()?;
            let vehicles = db.list_vehicles()?;
            let mut service_count = 0usize;
            let mut odometer_count = 0usize;
            let mut fuel_count = 0usize;
            let mut rule_count = 0usize;
            let mut mod_count = 0usize;

            for vehicle in &vehicles {
                service_count += db.list_service_records(vehicle.id)?.len();
                odometer_count += db.list_odometer_entries(vehicle.id)?.len();
                fuel_count += db.list_fuel_entries(vehicle.id)?.len();
                rule_count += db.list_maintenance_rules(vehicle.id)?.len();
                mod_count += db.list_modifications(vehicle.id)?.len();
            }

            writeln!(out, "Database:          {db_label}")?;
            writeln!(out, "Schema Version:    {}", status.user_version)?;
            writeln!(out, "Journal Mode:      {}", status.journal_mode)?;
            writeln!(out, "Synchronous:       {}", status.synchronous)?;
            writeln!(out, "Foreign Keys:      {}", status.foreign_keys)?;
            writeln!(out, "Vehicles:          {}", vehicles.len())?;
            writeln!(out, "Service Records:   {service_count}")?;
            writeln!(out, "Odometer Entries:  {odometer_count}")?;
            writeln!(out, "Fuel Entries:      {fuel_count}")?;
            writeln!(out, "Maintenance Rules: {rule_count}")?;
            writeln!(out, "Modifications:     {mod_count}")?;
        }
        Command::Seed => {
            let car = db.create_vehicle(&NewVehicle {
                year: Some(2021),
                make: "Subaru".to_owned(),
                model: "Outback".to_owned(),
                license_plate: Some("OPN-2021".to_owned()),
                vin: Some("4S4BTANC0M3123456".to_owned()),
                notes: Some("Seeded sample vehicle".to_owned()),
                icon: DEFAULT_VEHICLE_ICON.to_owned(),
                color_hex: "#15803D".to_owned(),
            })?;
            let mower = db.create_vehicle(&NewVehicle {
                year: None,
                make: "Honda".to_owned(),
                model: "HRX217".to_owned(),
                license_plate: None,
                vin: None,
                notes: Some("Seeded sample equipment".to_owned()),
                icon: "push_mower".to_owned(),
                color_hex: "#DC2626".to_owned(),
            })?;
            let sr = db.create_service_record(&NewServiceRecord {
                vehicle_id: car.id,
                date: "2026-03-01".to_owned(),
                odometer: 45_000,
                description: "Synthetic oil and filter change".to_owned(),
                cost_cents: 8995,
                category: Some("Maintenance".to_owned()),
                notes: Some("0W-20".to_owned()),
                kind: ServiceKind::Service,
            })?;
            let odom = db.create_odometer_entry(&NewOdometerEntry {
                vehicle_id: car.id,
                date: "2026-03-10".to_owned(),
                odometer: 45_320,
                notes: None,
            })?;
            let fuel_base = db.create_fuel_entry(&NewFuelEntry {
                vehicle_id: car.id,
                date: "2026-03-01".to_owned(),
                odometer: Some(45_000),
                fuel_milliunits: 14_000,
                cost_cents: 4900,
                is_full_tank: true,
                missed_fill_up: false,
                notes: Some("Baseline fill".to_owned()),
            })?;
            let fuel = db.create_fuel_entry(&NewFuelEntry {
                vehicle_id: car.id,
                date: "2026-03-12".to_owned(),
                odometer: Some(45_360),
                fuel_milliunits: 12_000,
                cost_cents: 4320,
                is_full_tank: true,
                missed_fill_up: false,
                notes: None,
            })?;
            let rule = db.create_maintenance_rule(&NewMaintenanceRule {
                vehicle_id: car.id,
                name: "Engine Oil Change".to_owned(),
                interval_odometer: Some(5000),
                interval_days: Some(180),
                last_completed_date: Some("2026-03-01".to_owned()),
                last_completed_odometer: Some(45_000),
                notes: None,
                notifications_enabled: true,
                countdown_display: CountdownDisplay::Both,
                calendar_interval_value: None,
                calendar_interval_unit: None,
                calendar_anchor_date: None,
                reminder_lead_days: None,
            })?;
            let modification = db.create_modification(&NewModification {
                vehicle_id: car.id,
                part_name: "Bilstein B6 Struts".to_owned(),
                brand: Some("Bilstein".to_owned()),
                category: "Suspension".to_owned(),
                install_date: "2026-03-05".to_owned(),
                install_odometer: Some(45_120),
                cost_cents: 65_000,
                notes: Some("Front & rear set".to_owned()),
                maintenance_rule_id: None,
            })?;

            writeln!(out, "Seeded database '{db_label}':")?;
            writeln!(out, "  Vehicle #{}: {}", car.id, format_vehicle(&car))?;
            writeln!(out, "  Vehicle #{}: {}", mower.id, format_vehicle(&mower))?;
            writeln!(out, "  Service Record #{}: {}", sr.id, sr.description)?;
            writeln!(out, "  Odometer Entry #{}: {}", odom.id, odom.odometer)?;
            writeln!(
                out,
                "  Fuel Entry #{}: {} units ({})",
                fuel_base.id,
                format_milliunits(fuel_base.fuel_milliunits),
                format_cents(fuel_base.cost_cents)
            )?;
            writeln!(
                out,
                "  Fuel Entry #{}: {} units ({})",
                fuel.id,
                format_milliunits(fuel.fuel_milliunits),
                format_cents(fuel.cost_cents)
            )?;
            writeln!(out, "  Maintenance Rule #{}: {}", rule.id, rule.name)?;
            writeln!(
                out,
                "  Modification #{}: {} [{}] ({})",
                modification.id,
                modification.part_name,
                modification.category,
                format_cents(modification.cost_cents)
            )?;
        }
        Command::Import {
            vehicle_id,
            csv_path,
            kind,
        } => {
            let summary = db.import_lubelogger_csv_file(vehicle_id, &csv_path, kind)?;
            writeln!(
                out,
                "Imported {} {} record(s) for vehicle #{vehicle_id} (skipped {} duplicate(s)).",
                summary.imported_count,
                format_import_kind(summary.kind),
                summary.skipped_duplicates
            )?;
        }
        Command::ImportJson { json_path } => {
            let json_data = fs::read_to_string(&json_path)?;
            let summary = db.import_vehicle_json(&json_data)?;
            let mode = if summary.created_vehicle {
                "created"
            } else {
                "matched"
            };
            writeln!(
                out,
                "Restored JSON backup into vehicle #{} ({mode}): service={}, odometer={}, fuel={}, rules={}, mods={}, skipped_duplicates={}.",
                summary.vehicle_id,
                summary.imported_service_records,
                summary.imported_odometer_entries,
                summary.imported_fuel_entries,
                summary.imported_maintenance_rules,
                summary.imported_modifications,
                summary.skipped_duplicates
            )?;
        }
        Command::Due {
            vehicle_id,
            reference_date,
            odometer_override,
        } => {
            let ref_date = match reference_date {
                Some(d) => {
                    validate_iso_date(&d)?;
                    d
                }
                None => today_iso_date(),
            };
            let vehicles = match vehicle_id {
                Some(id) => vec![db.get_vehicle(id)?],
                None => db.list_vehicles()?,
            };
            if vehicles.is_empty() {
                writeln!(out, "No vehicles found.")?;
                return Ok(());
            }

            for v in vehicles {
                let effective_odom = match odometer_override {
                    Some(o) => Some(o),
                    None => db.current_odometer(v.id)?,
                };
                let odom_label = effective_odom
                    .map(|o| o.to_string())
                    .unwrap_or_else(|| "none".to_owned());
                writeln!(
                    out,
                    "Maintenance due for #{} {} (ref_date={}, odometer={odom_label}):",
                    v.id,
                    format_vehicle(&v),
                    ref_date
                )?;

                let evals = db.evaluate_maintenance(v.id, &ref_date, odometer_override)?;
                if evals.is_empty() {
                    writeln!(out, "  No maintenance rules configured.")?;
                } else {
                    for eval in evals {
                        let odom_rem = eval
                            .odometer_remaining
                            .map(|r| format!("{r}"))
                            .unwrap_or_else(|| "n/a".to_owned());
                        let days_rem = eval
                            .days_remaining
                            .map(|d| format!("{d}"))
                            .unwrap_or_else(|| "n/a".to_owned());
                        writeln!(
                            out,
                            "  [{}] {}  odom_rem={}  days_rem={}",
                            format_due_status(eval.status),
                            eval.rule.name,
                            odom_rem,
                            days_rem
                        )?;
                    }
                }
            }
        }
        Command::Stats { vehicle_id } => {
            let vehicles = match vehicle_id {
                Some(id) => vec![db.get_vehicle(id)?],
                None => db.list_vehicles()?,
            };
            if vehicles.is_empty() {
                writeln!(out, "No vehicles found.")?;
                return Ok(());
            }

            for v in vehicles {
                let stats = db.fuel_economy_stats(v.id)?;
                let overall = stats
                    .overall_economy_hundredths
                    .map(format_hundredths)
                    .unwrap_or_else(|| "n/a".to_owned());
                writeln!(out, "Fuel stats for #{} {}:", v.id, format_vehicle(&v))?;
                writeln!(
                    out,
                    "  Entries: {} | Total Fuel: {} units | Total Cost: {} | Tracked Distance: {} | Overall Economy: {}",
                    stats.entry_count,
                    format_milliunits(stats.total_fuel_milliunits),
                    format_cents(stats.total_cost_cents),
                    stats.tracked_distance,
                    overall
                )?;
                if stats.segments.is_empty() {
                    writeln!(out, "  No completed full-tank segments.")?;
                } else {
                    for seg in &stats.segments {
                        let econ = seg
                            .economy_hundredths
                            .map(format_hundredths)
                            .unwrap_or_else(|| "n/a".to_owned());
                        writeln!(
                            out,
                            "  Segment {}..{}  odom={}..{}  dist={}  fuel={}  cost={}  fills={}  econ={}",
                            seg.start_date,
                            seg.end_date,
                            seg.start_odometer,
                            seg.end_odometer,
                            seg.distance,
                            format_milliunits(seg.fuel_milliunits),
                            format_cents(seg.cost_cents),
                            seg.fill_count,
                            econ
                        )?;
                    }
                }
            }
        }
        Command::VehicleAdd(input) => {
            let v = db.create_vehicle(&input)?;
            writeln!(out, "Created vehicle #{}: {}", v.id, format_vehicle(&v))?;
        }
        Command::VehicleList => {
            let vehicles = db.list_vehicles()?;
            if vehicles.is_empty() {
                writeln!(out, "No vehicles found.")?;
            } else {
                for v in vehicles {
                    writeln!(out, "#{}  {}", v.id, format_vehicle(&v))?;
                }
            }
        }
        Command::VehicleShow { id } => {
            let v = db.get_vehicle(id)?;
            let sr_count = db.list_service_records(v.id)?.len();
            let odom_count = db.list_odometer_entries(v.id)?.len();
            let fuel_count = db.list_fuel_entries(v.id)?.len();
            let rule_count = db.list_maintenance_rules(v.id)?.len();
            let mod_count = db.list_modifications(v.id)?.len();

            writeln!(out, "Vehicle #{}: {}", v.id, format_vehicle(&v))?;
            writeln!(out, "  Badge:   {} ({})", v.icon, v.color_hex)?;
            if let Some(plate) = &v.license_plate {
                writeln!(out, "  Plate:   {plate}")?;
            }
            if let Some(vin) = &v.vin {
                writeln!(out, "  VIN:     {vin}")?;
            }
            if let Some(notes) = &v.notes {
                writeln!(out, "  Notes:   {notes}")?;
            }
            writeln!(
                out,
                "  Records: {sr_count} service, {odom_count} odometer, {fuel_count} fuel, {rule_count} rules, {mod_count} mods"
            )?;
        }
        Command::VehicleDelete { id } => {
            db.delete_vehicle(id)?;
            writeln!(out, "Deleted vehicle #{id}.")?;
        }
        Command::ServiceAdd(input) => {
            let sr = db.create_service_record(&input)?;
            writeln!(
                out,
                "Created service record #{} [{}] for vehicle #{}: {} | {} | odom {} | {}",
                sr.id,
                sr.kind.as_str(),
                sr.vehicle_id,
                sr.date,
                sr.description,
                sr.odometer,
                format_cents(sr.cost_cents)
            )?;
        }
        Command::ServiceList { vehicle_id } => {
            let _ = db.get_vehicle(vehicle_id)?;
            let records = db.list_service_records(vehicle_id)?;
            if records.is_empty() {
                writeln!(out, "No service records for vehicle #{vehicle_id}.")?;
            } else {
                for sr in records {
                    writeln!(
                        out,
                        "#{}  {}  [{}]  odom={}  {}  {}",
                        sr.id,
                        sr.date,
                        sr.kind.as_str(),
                        sr.odometer,
                        format_cents(sr.cost_cents),
                        sr.description
                    )?;
                }
            }
        }
        Command::OdometerAdd(input) => {
            let entry = db.create_odometer_entry(&input)?;
            writeln!(
                out,
                "Created odometer entry #{} for vehicle #{}: {} | odom {}",
                entry.id, entry.vehicle_id, entry.date, entry.odometer
            )?;
        }
        Command::OdometerList { vehicle_id } => {
            let _ = db.get_vehicle(vehicle_id)?;
            let entries = db.list_odometer_entries(vehicle_id)?;
            if entries.is_empty() {
                writeln!(out, "No odometer entries for vehicle #{vehicle_id}.")?;
            } else {
                for entry in entries {
                    writeln!(
                        out,
                        "#{}  {}  odom={}",
                        entry.id, entry.date, entry.odometer
                    )?;
                }
            }
        }
        Command::FuelAdd(input) => {
            let entry = db.create_fuel_entry(&input)?;
            writeln!(
                out,
                "Created fuel entry #{} for vehicle #{}: {} | odom {} | {} units | {}",
                entry.id,
                entry.vehicle_id,
                entry.date,
                entry
                    .odometer
                    .map(|v| v.to_string())
                    .unwrap_or_else(|| "none".to_owned()),
                format_milliunits(entry.fuel_milliunits),
                format_cents(entry.cost_cents)
            )?;
        }
        Command::FuelList { vehicle_id } => {
            let _ = db.get_vehicle(vehicle_id)?;
            let entries = db.list_fuel_entries(vehicle_id)?;
            if entries.is_empty() {
                writeln!(out, "No fuel entries for vehicle #{vehicle_id}.")?;
            } else {
                for entry in entries {
                    writeln!(
                        out,
                        "#{}  {}  odom={}  units={}  {}  full={}",
                        entry.id,
                        entry.date,
                        entry
                            .odometer
                            .map(|v| v.to_string())
                            .unwrap_or_else(|| "-".to_owned()),
                        format_milliunits(entry.fuel_milliunits),
                        format_cents(entry.cost_cents),
                        entry.is_full_tank
                    )?;
                }
            }
        }
        Command::RuleAdd(input) => {
            let rule = db.create_maintenance_rule(&input)?;
            writeln!(
                out,
                "Created maintenance rule #{} for vehicle #{}: {}",
                rule.id, rule.vehicle_id, rule.name
            )?;
        }
        Command::RuleList { vehicle_id } => {
            let _ = db.get_vehicle(vehicle_id)?;
            let rules = db.list_maintenance_rules(vehicle_id)?;
            if rules.is_empty() {
                writeln!(out, "No maintenance rules for vehicle #{vehicle_id}.")?;
            } else {
                for rule in rules {
                    writeln!(
                        out,
                        "#{}  {}  interval_odom={:?}  interval_days={:?}",
                        rule.id, rule.name, rule.interval_odometer, rule.interval_days
                    )?;
                }
            }
        }
        Command::ModAdd { input, linked_rule } => {
            let (m, rule) = db.create_modification_with_rule(input, linked_rule)?;
            writeln!(
                out,
                "Created modification #{} for vehicle #{}: {} [{}] | {} | {}",
                m.id,
                m.vehicle_id,
                m.part_name,
                m.category,
                m.install_date,
                format_cents(m.cost_cents)
            )?;
            if let Some(r) = rule {
                writeln!(
                    out,
                    "  Linked maintenance rule #{}: {} (odom={:?}, days={:?})",
                    r.id, r.name, r.interval_odometer, r.interval_days
                )?;
            }
        }
        Command::ModList {
            vehicle_id,
            category,
        } => {
            let _ = db.get_vehicle(vehicle_id)?;
            let mods = match category {
                Some(ref cat) => db.list_modifications_by_category(vehicle_id, cat)?,
                None => db.list_modifications(vehicle_id)?,
            };
            if mods.is_empty() {
                writeln!(out, "No modifications for vehicle #{vehicle_id}.")?;
            } else {
                for m in mods {
                    let brand = m.brand.as_deref().unwrap_or("-");
                    let odom = m
                        .install_odometer
                        .map(|o| format!("odom={o}"))
                        .unwrap_or_else(|| "odom=n/a".to_owned());
                    writeln!(
                        out,
                        "#{}  {}  [{}]  {} ({})  {}  {}",
                        m.id,
                        m.install_date,
                        m.category,
                        m.part_name,
                        brand,
                        odom,
                        format_cents(m.cost_cents)
                    )?;
                }
            }
        }
        Command::ModShow { id } => {
            let m = db.get_modification(id)?;
            writeln!(out, "Modification #{}: {}", m.id, m.part_name)?;
            writeln!(out, "  Vehicle:  #{}", m.vehicle_id)?;
            writeln!(out, "  Category: {}", m.category)?;
            if let Some(brand) = &m.brand {
                writeln!(out, "  Brand:    {brand}")?;
            }
            writeln!(out, "  Date:     {}", m.install_date)?;
            if let Some(odom) = m.install_odometer {
                writeln!(out, "  Odometer: {odom}")?;
            }
            writeln!(out, "  Cost:     {}", format_cents(m.cost_cents))?;
            if let Some(rule_id) = m.maintenance_rule_id {
                writeln!(out, "  Rule ID:  #{rule_id}")?;
            }
            if let Some(notes) = &m.notes {
                writeln!(out, "  Notes:    {notes}")?;
            }
        }
        Command::ModUpdate { id, input } => {
            let updated = db.update_modification(id, &input)?;
            writeln!(
                out,
                "Updated modification #{}: {} [{}] | {}",
                updated.id,
                updated.part_name,
                updated.category,
                format_cents(updated.cost_cents)
            )?;
        }
        Command::ModDelete { id } => {
            db.delete_modification(id)?;
            writeln!(out, "Deleted modification #{id}.")?;
        }
        Command::Export {
            vehicle_id,
            format,
            out_path,
        } => match format {
            ExportFormat::LubeLogger => {
                let dir_path = out_path.ok_or_else(|| {
                    CliError::Usage(
                        "--out <DIR> (or --out-dir <DIR>) is required for --format lubelogger"
                            .to_owned(),
                    )
                })?;
                let exports = db.export_lubelogger_csvs(vehicle_id)?;
                let dir = Path::new(&dir_path);
                fs::create_dir_all(dir)?;
                fs::write(dir.join("fuel.csv"), exports.fuel_csv)?;
                fs::write(dir.join("service.csv"), exports.service_csv)?;
                fs::write(dir.join("repairs.csv"), exports.repairs_csv)?;
                fs::write(dir.join("upgrades.csv"), exports.upgrades_csv)?;
                fs::write(dir.join("odometer.csv"), exports.odometer_csv)?;
                writeln!(
                    out,
                    "Exported LubeLogger CSV bundle (fuel.csv, service.csv, repairs.csv, upgrades.csv, odometer.csv) for vehicle #{vehicle_id} to {dir_path}."
                )?;
            }
            _ => {
                let (payload, fmt_label, is_binary): (Vec<u8>, &str, bool) = match format {
                    ExportFormat::Markdown => (
                        db.export_vehicle_markdown(vehicle_id)?.into_bytes(),
                        "markdown",
                        false,
                    ),
                    ExportFormat::Json => (
                        db.export_vehicle_json(vehicle_id)?.into_bytes(),
                        "json",
                        false,
                    ),
                    ExportFormat::Pdf => (db.export_vehicle_pdf(vehicle_id)?, "pdf", true),
                    ExportFormat::Csv => (
                        db.export_vehicle_unified_csv(vehicle_id)?.into_bytes(),
                        "csv",
                        false,
                    ),
                    ExportFormat::LubeLogger => unreachable!(),
                };
                if let Some(path) = out_path {
                    fs::write(&path, &payload)?;
                    writeln!(
                        out,
                        "Exported vehicle #{vehicle_id} ({fmt_label}) to {path}."
                    )?;
                } else {
                    out.write_all(&payload)?;
                    if !is_binary {
                        out.write_all(b"\n")?;
                    }
                }
            }
        },
        Command::ModSummary { vehicle_id } => {
            let v = db.get_vehicle(vehicle_id)?;
            let summary = db.build_cost_summary(vehicle_id)?;
            writeln!(
                out,
                "Build cost summary for #{} {}:",
                v.id,
                format_vehicle(&v)
            )?;
            writeln!(
                out,
                "  Mods: {} | Total Spend: {}",
                summary.mod_count,
                format_cents(summary.total_cost_cents)
            )?;
            if summary.by_category.is_empty() {
                writeln!(out, "  No modifications recorded.")?;
            } else {
                for cat in &summary.by_category {
                    writeln!(
                        out,
                        "  {}  mods={}  spend={}",
                        cat.category,
                        cat.mod_count,
                        format_cents(cat.total_cost_cents)
                    )?;
                }
            }
        }
    }
    Ok(())
}

fn format_vehicle(v: &Vehicle) -> String {
    match v.year {
        Some(year) => format!("{year} {} {}", v.make, v.model),
        None => format!("{} {}", v.make, v.model),
    }
}

fn format_due_status(status: DueStatus) -> &'static str {
    match status {
        DueStatus::Ok => "OK",
        DueStatus::DueSoon => "DUE SOON",
        DueStatus::Overdue => "OVERDUE",
        DueStatus::Unknown => "UNKNOWN",
    }
}

fn format_import_kind(kind: ImportKind) -> &'static str {
    match kind {
        ImportKind::Service => "service",
        ImportKind::Repair => "repair",
        ImportKind::Odometer => "odometer",
        ImportKind::Fuel => "fuel",
        ImportKind::Rule => "rule",
        ImportKind::Upgrade => "upgrade",
    }
}

fn format_cents(cents: i64) -> String {
    let sign = if cents < 0 { "-" } else { "" };
    let abs = cents.unsigned_abs();
    format!("{sign}${}.{:02}", abs / 100, abs % 100)
}

fn format_milliunits(milli: i64) -> String {
    let sign = if milli < 0 { "-" } else { "" };
    let abs = milli.unsigned_abs();
    format!("{sign}{}.{:03}", abs / 1000, abs % 1000)
}

fn format_hundredths(hundredths: i64) -> String {
    let sign = if hundredths < 0 { "-" } else { "" };
    let abs = hundredths.unsigned_abs();
    format!("{sign}{}.{:02}", abs / 100, abs % 100)
}

fn print_help(out: &mut dyn Write) -> io::Result<()> {
    writeln!(
        out,
        "OpenDiff CLI — local SQLite verification harness\n\
         \n\
         USAGE:\n\
         \topendiff-cli [--db <PATH>] <COMMAND>\n\
         \n\
         GLOBAL OPTIONS:\n\
         \t--db <PATH>   Path to SQLite file (default: OPENDIFF_DB or dev.sqlite)\n\
         \n\
         COMMANDS:\n\
         \tstatus                                     Show pragma status and record counts\n\
         \tseed                                       Insert sample vehicle, equipment, and logs\n\
         \tocr (--text <TEXT> | --file <PATH> | --blocks-json <PATH>) Parse gas pump / receipt OCR cleanly\n\
         \texport --vehicle <ID> --format markdown|json|pdf|csv|lubelogger [--out <PATH_OR_DIR>] Export vehicle data\n\
         \timport <VID> <CSV_PATH> [--kind K]         Import LubeLogger CSV (service|repair|odometer|fuel|rule|upgrade)\n\
         \timport-json <JSON_PATH>                    Restore vehicle & records from exported JSON backup\n\
         \tdue [<VID>] [--date D] [--odometer N]      Evaluate maintenance rules\n\
         \tstats [<VID>]                              Show fuel economy segments and overall stats\n\
         \tvehicle add --make M --model M [opts]      Create a vehicle (--year, --plate, --vin, --notes, --icon, --color-hex)\n\
         \tvehicle list                               List all vehicles\n\
         \tvehicle show <ID>                          Show vehicle details\n\
         \tvehicle delete <ID>                        Delete a vehicle (cascades child records)\n\
         \tservice add <VID> [opts]                   --date YYYY-MM-DD --odometer N --description D --cost-cents C [--kind service|repair]\n\
         \tservice list <VID>                         List service records for a vehicle\n\
         \todometer add <VID> [opts]                  --date YYYY-MM-DD --odometer N [--notes N]\n\
         \todometer list <VID>                        List odometer entries for a vehicle\n\
         \tfuel add <VID> [opts]                      --date YYYY-MM-DD [--odometer N] --fuel-milliunits N --cost-cents C [--partial] [--missed]\n\
         \tfuel list <VID>                            List fuel entries for a vehicle\n\
         \trule add <VID> [opts]                      --name N [--interval-odometer N] [--interval-days N] [--last-date YYYY-MM-DD] [--last-odometer N] [--no-notifications]\n\
         \trule list <VID>                            List maintenance rules for a vehicle\n\
         \tmod add <VID> [opts]                       --part-name P --category C --install-date YYYY-MM-DD [--brand B] [--install-odometer N] [--cost-cents C] [--notes N] [--interval-miles M] [--interval-months M]\n\
         \tmod list <VID> [--category C]              List modifications for a vehicle\n\
         \tmod show <MOD_ID>                          Show modification details\n\
         \tmod update <MOD_ID> [opts]                 Update a modification\n\
         \tmod delete <MOD_ID>                        Delete a modification\n\
         \tmod summary <VID>                          Show total build spend and per-category breakdown"
    )
}

fn parse_args(raw_args: &[String]) -> Result<ParsedArgs, CliError> {
    let mut db_path: Option<String> = None;
    let mut rest: Vec<&str> = Vec::with_capacity(raw_args.len());
    let mut idx = 0;

    while idx < raw_args.len() {
        let arg = raw_args[idx].as_str();
        if arg == "--db" {
            idx += 1;
            let val = raw_args
                .get(idx)
                .ok_or_else(|| CliError::Usage("missing value for --db".to_owned()))?;
            db_path = Some(val.clone());
        } else if let Some(val) = arg.strip_prefix("--db=") {
            if val.is_empty() {
                return Err(CliError::Usage("missing value for --db=".to_owned()));
            }
            db_path = Some(val.to_owned());
        } else {
            rest.push(arg);
        }
        idx += 1;
    }

    if rest.is_empty() || matches!(rest[0], "help" | "--help" | "-h") {
        return Ok(ParsedArgs {
            db_path,
            command: Command::Help,
        });
    }

    let command = match rest[0] {
        "status" => {
            ensure_no_extra_args(&rest[1..], "status")?;
            Command::Status
        }
        "seed" => {
            ensure_no_extra_args(&rest[1..], "seed")?;
            Command::Seed
        }
        "ocr" => parse_ocr_command(&rest[1..])?,
        "export" => parse_export_command(&rest[1..])?,
        "import" => parse_import_command(&rest[1..])?,
        "import-json" => parse_import_json_command(&rest[1..])?,
        "due" => parse_due_command(&rest[1..])?,
        "stats" => parse_stats_command(&rest[1..])?,
        "vehicle" => parse_vehicle_command(&rest[1..])?,
        "service" => parse_service_command(&rest[1..])?,
        "odometer" => parse_odometer_command(&rest[1..])?,
        "fuel" => parse_fuel_command(&rest[1..])?,
        "rule" => parse_rule_command(&rest[1..])?,
        "mod" => parse_mod_command(&rest[1..])?,
        other => {
            return Err(CliError::Usage(format!(
                "unknown command '{other}'. Run with --help for usage."
            )));
        }
    };

    Ok(ParsedArgs { db_path, command })
}

fn ensure_no_extra_args(args: &[&str], cmd: &str) -> Result<(), CliError> {
    if !args.is_empty() {
        return Err(CliError::Usage(format!(
            "unexpected arguments for '{cmd}': {}",
            args.join(" ")
        )));
    }
    Ok(())
}

fn parse_i64_arg(val: &str, name: &str) -> Result<i64, CliError> {
    val.parse::<i64>()
        .map_err(|_| CliError::Usage(format!("invalid integer for {name}: '{val}'")))
}

fn parse_i32_arg(val: &str, name: &str) -> Result<i32, CliError> {
    val.parse::<i32>()
        .map_err(|_| CliError::Usage(format!("invalid integer for {name}: '{val}'")))
}

fn next_flag_value<'a>(args: &[&'a str], idx: &mut usize, flag: &str) -> Result<&'a str, CliError> {
    *idx += 1;
    args.get(*idx)
        .copied()
        .ok_or_else(|| CliError::Usage(format!("missing value for {flag}")))
}

fn require_flag<T>(value: Option<T>, flag: &str) -> Result<T, CliError> {
    value.ok_or_else(|| CliError::Usage(format!("missing required option {flag}")))
}

fn parse_ocr_command(args: &[&str]) -> Result<Command, CliError> {
    let mut raw_text: Option<String> = None;
    let mut file_path: Option<String> = None;
    let mut blocks_json_path: Option<String> = None;

    let mut idx = 0;
    while idx < args.len() {
        let arg = args[idx];
        if arg == "--text" {
            raw_text = Some(next_flag_value(args, &mut idx, "--text")?.to_owned());
        } else if let Some(val) = arg.strip_prefix("--text=") {
            raw_text = Some(val.to_owned());
        } else if arg == "--file" {
            file_path = Some(next_flag_value(args, &mut idx, "--file")?.to_owned());
        } else if let Some(val) = arg.strip_prefix("--file=") {
            if val.is_empty() {
                return Err(CliError::Usage("missing value for --file=".to_owned()));
            }
            file_path = Some(val.to_owned());
        } else if arg == "--blocks-json" {
            blocks_json_path = Some(next_flag_value(args, &mut idx, "--blocks-json")?.to_owned());
        } else if let Some(val) = arg.strip_prefix("--blocks-json=") {
            if val.is_empty() {
                return Err(CliError::Usage(
                    "missing value for --blocks-json=".to_owned(),
                ));
            }
            blocks_json_path = Some(val.to_owned());
        } else {
            return Err(CliError::Usage(format!("unknown option '{arg}' for 'ocr'")));
        }
        idx += 1;
    }

    let provided = usize::from(raw_text.is_some())
        + usize::from(file_path.is_some())
        + usize::from(blocks_json_path.is_some());
    if provided != 1 {
        return Err(CliError::Usage(
            "usage: ocr (--text <RAW_TEXT> | --file <PATH> | --blocks-json <PATH>)".to_owned(),
        ));
    }

    Ok(Command::Ocr {
        raw_text,
        file_path,
        blocks_json_path,
    })
}

fn parse_export_format(raw: &str) -> Result<ExportFormat, CliError> {
    match raw.to_ascii_lowercase().as_str() {
        "markdown" | "md" => Ok(ExportFormat::Markdown),
        "json" => Ok(ExportFormat::Json),
        "pdf" => Ok(ExportFormat::Pdf),
        "csv" => Ok(ExportFormat::Csv),
        "lubelogger" | "lube-logger" => Ok(ExportFormat::LubeLogger),
        _ => Err(CliError::Usage(format!(
            "invalid --format '{raw}'. Expected markdown, json, pdf, csv, or lubelogger."
        ))),
    }
}

fn parse_export_command(args: &[&str]) -> Result<Command, CliError> {
    let mut vehicle_id: Option<i64> = None;
    let mut format: Option<ExportFormat> = None;
    let mut out_path: Option<String> = None;

    let mut idx = 0;
    while idx < args.len() {
        let arg = args[idx];
        if arg == "--vehicle" {
            let v = next_flag_value(args, &mut idx, "--vehicle")?;
            vehicle_id = Some(parse_i64_arg(v, "--vehicle")?);
        } else if let Some(v) = arg.strip_prefix("--vehicle=") {
            vehicle_id = Some(parse_i64_arg(v, "--vehicle")?);
        } else if arg == "--format" {
            let v = next_flag_value(args, &mut idx, "--format")?;
            format = Some(parse_export_format(v)?);
        } else if let Some(v) = arg.strip_prefix("--format=") {
            format = Some(parse_export_format(v)?);
        } else if arg == "--out" || arg == "--out-dir" {
            let v = next_flag_value(args, &mut idx, arg)?;
            if v.is_empty() {
                return Err(CliError::Usage("missing value for --out".to_owned()));
            }
            out_path = Some(v.to_owned());
        } else if let Some(v) = arg
            .strip_prefix("--out=")
            .or_else(|| arg.strip_prefix("--out-dir="))
        {
            if v.is_empty() {
                return Err(CliError::Usage("missing value for --out=".to_owned()));
            }
            out_path = Some(v.to_owned());
        } else {
            return Err(CliError::Usage(format!(
                "unknown option '{arg}' for 'export'"
            )));
        }
        idx += 1;
    }

    Ok(Command::Export {
        vehicle_id: require_flag(vehicle_id, "--vehicle")?,
        format: require_flag(format, "--format")?,
        out_path,
    })
}

fn parse_import_kind(raw: &str) -> Result<ImportKind, CliError> {
    match raw.to_ascii_lowercase().as_str() {
        "service" => Ok(ImportKind::Service),
        "repair" | "repairs" => Ok(ImportKind::Repair),
        "odometer" => Ok(ImportKind::Odometer),
        "fuel" => Ok(ImportKind::Fuel),
        "rule" => Ok(ImportKind::Rule),
        "upgrade" | "upgrades" | "mod" | "mods" | "modification" | "modifications" => {
            Ok(ImportKind::Upgrade)
        }
        _ => Err(CliError::Usage(format!(
            "invalid --kind '{raw}'. Expected service, repair, odometer, fuel, rule, or upgrade."
        ))),
    }
}

fn parse_import_command(args: &[&str]) -> Result<Command, CliError> {
    let mut positional: Vec<&str> = Vec::new();
    let mut kind: Option<ImportKind> = None;

    let mut idx = 0;
    while idx < args.len() {
        let arg = args[idx];
        if arg == "--kind" {
            let v = next_flag_value(args, &mut idx, "--kind")?;
            kind = Some(parse_import_kind(v)?);
        } else if let Some(v) = arg.strip_prefix("--kind=") {
            if v.is_empty() {
                return Err(CliError::Usage("missing value for --kind=".to_owned()));
            }
            kind = Some(parse_import_kind(v)?);
        } else if arg.starts_with("--") {
            return Err(CliError::Usage(format!(
                "unknown option '{arg}' for 'import'"
            )));
        } else {
            positional.push(arg);
        }
        idx += 1;
    }

    if positional.len() != 2 {
        return Err(CliError::Usage(
            "usage: import <VID> <CSV_PATH> [--kind service|repair|odometer|fuel|rule|upgrade]"
                .to_owned(),
        ));
    }

    Ok(Command::Import {
        vehicle_id: parse_i64_arg(positional[0], "vehicle id")?,
        csv_path: positional[1].to_owned(),
        kind,
    })
}

fn parse_import_json_command(args: &[&str]) -> Result<Command, CliError> {
    if args.len() != 1 || args[0].starts_with("--") {
        return Err(CliError::Usage("usage: import-json <JSON_PATH>".to_owned()));
    }
    Ok(Command::ImportJson {
        json_path: args[0].to_owned(),
    })
}

fn parse_due_command(args: &[&str]) -> Result<Command, CliError> {
    let mut vehicle_id = None;
    let mut reference_date = None;
    let mut odometer_override = None;

    let mut idx = 0;
    if let Some(first) = args.first()
        && !first.starts_with("--")
    {
        vehicle_id = Some(parse_i64_arg(first, "vehicle id")?);
        idx = 1;
    }

    while idx < args.len() {
        match args[idx] {
            "--date" => {
                reference_date = Some(next_flag_value(args, &mut idx, "--date")?.to_owned());
            }
            "--odometer" => {
                let v = next_flag_value(args, &mut idx, "--odometer")?;
                odometer_override = Some(parse_i64_arg(v, "--odometer")?);
            }
            other => {
                return Err(CliError::Usage(format!(
                    "unknown option '{other}' for 'due'"
                )));
            }
        }
        idx += 1;
    }

    if odometer_override.is_some() && vehicle_id.is_none() {
        return Err(CliError::Usage(
            "--odometer requires a specific <VEHICLE_ID>".to_owned(),
        ));
    }

    Ok(Command::Due {
        vehicle_id,
        reference_date,
        odometer_override,
    })
}

fn parse_stats_command(args: &[&str]) -> Result<Command, CliError> {
    match args {
        [] => Ok(Command::Stats { vehicle_id: None }),
        [id_raw] => Ok(Command::Stats {
            vehicle_id: Some(parse_i64_arg(id_raw, "vehicle id")?),
        }),
        _ => Err(CliError::Usage("usage: stats [<VEHICLE_ID>]".to_owned())),
    }
}

fn parse_vehicle_command(args: &[&str]) -> Result<Command, CliError> {
    let sub = *args
        .first()
        .ok_or_else(|| CliError::Usage("missing subcommand for 'vehicle'".to_owned()))?;
    match sub {
        "list" => {
            ensure_no_extra_args(&args[1..], "vehicle list")?;
            Ok(Command::VehicleList)
        }
        "show" => {
            if args.len() != 2 {
                return Err(CliError::Usage("usage: vehicle show <ID>".to_owned()));
            }
            Ok(Command::VehicleShow {
                id: parse_i64_arg(args[1], "vehicle id")?,
            })
        }
        "delete" => {
            if args.len() != 2 {
                return Err(CliError::Usage("usage: vehicle delete <ID>".to_owned()));
            }
            Ok(Command::VehicleDelete {
                id: parse_i64_arg(args[1], "vehicle id")?,
            })
        }
        "add" => {
            let mut year = None;
            let mut make = None;
            let mut model = None;
            let mut license_plate = None;
            let mut vin = None;
            let mut notes = None;
            let mut icon = None;
            let mut color_hex = None;

            let mut idx = 1;
            while idx < args.len() {
                match args[idx] {
                    "--year" => {
                        let v = next_flag_value(args, &mut idx, "--year")?;
                        year = Some(parse_i32_arg(v, "--year")?);
                    }
                    "--make" => {
                        make = Some(next_flag_value(args, &mut idx, "--make")?.to_owned());
                    }
                    "--model" => {
                        model = Some(next_flag_value(args, &mut idx, "--model")?.to_owned());
                    }
                    "--plate" => {
                        license_plate =
                            Some(next_flag_value(args, &mut idx, "--plate")?.to_owned());
                    }
                    "--vin" => {
                        vin = Some(next_flag_value(args, &mut idx, "--vin")?.to_owned());
                    }
                    "--notes" => {
                        notes = Some(next_flag_value(args, &mut idx, "--notes")?.to_owned());
                    }
                    "--icon" => {
                        icon = Some(next_flag_value(args, &mut idx, "--icon")?.to_owned());
                    }
                    "--color-hex" => {
                        color_hex =
                            Some(next_flag_value(args, &mut idx, "--color-hex")?.to_owned());
                    }
                    other => {
                        return Err(CliError::Usage(format!(
                            "unknown option '{other}' for 'vehicle add'"
                        )));
                    }
                }
                idx += 1;
            }

            Ok(Command::VehicleAdd(NewVehicle {
                year,
                make: require_flag(make, "--make")?,
                model: require_flag(model, "--model")?,
                license_plate,
                vin,
                notes,
                icon: icon.unwrap_or_else(|| DEFAULT_VEHICLE_ICON.to_owned()),
                color_hex: color_hex.unwrap_or_else(|| DEFAULT_VEHICLE_COLOR_HEX.to_owned()),
            }))
        }
        other => Err(CliError::Usage(format!(
            "unknown 'vehicle' subcommand '{other}'"
        ))),
    }
}

fn parse_service_command(args: &[&str]) -> Result<Command, CliError> {
    let sub = *args
        .first()
        .ok_or_else(|| CliError::Usage("missing subcommand for 'service'".to_owned()))?;
    match sub {
        "list" => {
            if args.len() != 2 {
                return Err(CliError::Usage(
                    "usage: service list <VEHICLE_ID>".to_owned(),
                ));
            }
            Ok(Command::ServiceList {
                vehicle_id: parse_i64_arg(args[1], "vehicle id")?,
            })
        }
        "add" => {
            let vehicle_id_raw = args.get(1).ok_or_else(|| {
                CliError::Usage("usage: service add <VEHICLE_ID> [options]".to_owned())
            })?;
            let vehicle_id = parse_i64_arg(vehicle_id_raw, "vehicle id")?;

            let mut date = None;
            let mut odometer = None;
            let mut description = None;
            let mut cost_cents = None;
            let mut category = None;
            let mut notes = None;
            let mut kind = ServiceKind::Service;

            let mut idx = 2;
            while idx < args.len() {
                match args[idx] {
                    "--date" => {
                        date = Some(next_flag_value(args, &mut idx, "--date")?.to_owned());
                    }
                    "--odometer" => {
                        let v = next_flag_value(args, &mut idx, "--odometer")?;
                        odometer = Some(parse_i64_arg(v, "--odometer")?);
                    }
                    "--description" => {
                        description =
                            Some(next_flag_value(args, &mut idx, "--description")?.to_owned());
                    }
                    "--cost-cents" => {
                        let v = next_flag_value(args, &mut idx, "--cost-cents")?;
                        cost_cents = Some(parse_i64_arg(v, "--cost-cents")?);
                    }
                    "--category" => {
                        category = Some(next_flag_value(args, &mut idx, "--category")?.to_owned());
                    }
                    "--notes" => {
                        notes = Some(next_flag_value(args, &mut idx, "--notes")?.to_owned());
                    }
                    "--kind" => {
                        let v = next_flag_value(args, &mut idx, "--kind")?;
                        kind = ServiceKind::parse(v).map_err(CliError::Core)?;
                    }
                    other => {
                        return Err(CliError::Usage(format!(
                            "unknown option '{other}' for 'service add'"
                        )));
                    }
                }
                idx += 1;
            }

            Ok(Command::ServiceAdd(NewServiceRecord {
                vehicle_id,
                date: require_flag(date, "--date")?,
                odometer: require_flag(odometer, "--odometer")?,
                description: require_flag(description, "--description")?,
                cost_cents: require_flag(cost_cents, "--cost-cents")?,
                category,
                notes,
                kind,
            }))
        }
        other => Err(CliError::Usage(format!(
            "unknown 'service' subcommand '{other}'"
        ))),
    }
}

fn parse_odometer_command(args: &[&str]) -> Result<Command, CliError> {
    let sub = *args
        .first()
        .ok_or_else(|| CliError::Usage("missing subcommand for 'odometer'".to_owned()))?;
    match sub {
        "list" => {
            if args.len() != 2 {
                return Err(CliError::Usage(
                    "usage: odometer list <VEHICLE_ID>".to_owned(),
                ));
            }
            Ok(Command::OdometerList {
                vehicle_id: parse_i64_arg(args[1], "vehicle id")?,
            })
        }
        "add" => {
            let vehicle_id_raw = args.get(1).ok_or_else(|| {
                CliError::Usage("usage: odometer add <VEHICLE_ID> [options]".to_owned())
            })?;
            let vehicle_id = parse_i64_arg(vehicle_id_raw, "vehicle id")?;

            let mut date = None;
            let mut odometer = None;
            let mut notes = None;

            let mut idx = 2;
            while idx < args.len() {
                match args[idx] {
                    "--date" => {
                        date = Some(next_flag_value(args, &mut idx, "--date")?.to_owned());
                    }
                    "--odometer" => {
                        let v = next_flag_value(args, &mut idx, "--odometer")?;
                        odometer = Some(parse_i64_arg(v, "--odometer")?);
                    }
                    "--notes" => {
                        notes = Some(next_flag_value(args, &mut idx, "--notes")?.to_owned());
                    }
                    other => {
                        return Err(CliError::Usage(format!(
                            "unknown option '{other}' for 'odometer add'"
                        )));
                    }
                }
                idx += 1;
            }

            Ok(Command::OdometerAdd(NewOdometerEntry {
                vehicle_id,
                date: require_flag(date, "--date")?,
                odometer: require_flag(odometer, "--odometer")?,
                notes,
            }))
        }
        other => Err(CliError::Usage(format!(
            "unknown 'odometer' subcommand '{other}'"
        ))),
    }
}

fn parse_fuel_command(args: &[&str]) -> Result<Command, CliError> {
    let sub = *args
        .first()
        .ok_or_else(|| CliError::Usage("missing subcommand for 'fuel'".to_owned()))?;
    match sub {
        "list" => {
            if args.len() != 2 {
                return Err(CliError::Usage("usage: fuel list <VEHICLE_ID>".to_owned()));
            }
            Ok(Command::FuelList {
                vehicle_id: parse_i64_arg(args[1], "vehicle id")?,
            })
        }
        "add" => {
            let vehicle_id_raw = args.get(1).ok_or_else(|| {
                CliError::Usage("usage: fuel add <VEHICLE_ID> [options]".to_owned())
            })?;
            let vehicle_id = parse_i64_arg(vehicle_id_raw, "vehicle id")?;

            let mut date = None;
            let mut odometer = None;
            let mut fuel_milliunits = None;
            let mut cost_cents = None;
            let mut is_full_tank = true;
            let mut missed_fill_up = false;
            let mut notes = None;

            let mut idx = 2;
            while idx < args.len() {
                match args[idx] {
                    "--date" => {
                        date = Some(next_flag_value(args, &mut idx, "--date")?.to_owned());
                    }
                    "--odometer" => {
                        let v = next_flag_value(args, &mut idx, "--odometer")?;
                        odometer = Some(parse_i64_arg(v, "--odometer")?);
                    }
                    "--fuel-milliunits" => {
                        let v = next_flag_value(args, &mut idx, "--fuel-milliunits")?;
                        fuel_milliunits = Some(parse_i64_arg(v, "--fuel-milliunits")?);
                    }
                    "--cost-cents" => {
                        let v = next_flag_value(args, &mut idx, "--cost-cents")?;
                        cost_cents = Some(parse_i64_arg(v, "--cost-cents")?);
                    }
                    "--partial" => {
                        is_full_tank = false;
                    }
                    "--missed" => {
                        missed_fill_up = true;
                    }
                    "--notes" => {
                        notes = Some(next_flag_value(args, &mut idx, "--notes")?.to_owned());
                    }
                    other => {
                        return Err(CliError::Usage(format!(
                            "unknown option '{other}' for 'fuel add'"
                        )));
                    }
                }
                idx += 1;
            }

            Ok(Command::FuelAdd(NewFuelEntry {
                vehicle_id,
                date: require_flag(date, "--date")?,
                odometer,
                fuel_milliunits: require_flag(fuel_milliunits, "--fuel-milliunits")?,
                cost_cents: require_flag(cost_cents, "--cost-cents")?,
                is_full_tank,
                missed_fill_up,
                notes,
            }))
        }
        other => Err(CliError::Usage(format!(
            "unknown 'fuel' subcommand '{other}'"
        ))),
    }
}

fn parse_rule_command(args: &[&str]) -> Result<Command, CliError> {
    let sub = *args
        .first()
        .ok_or_else(|| CliError::Usage("missing subcommand for 'rule'".to_owned()))?;
    match sub {
        "list" => {
            if args.len() != 2 {
                return Err(CliError::Usage("usage: rule list <VEHICLE_ID>".to_owned()));
            }
            Ok(Command::RuleList {
                vehicle_id: parse_i64_arg(args[1], "vehicle id")?,
            })
        }
        "add" => {
            let vehicle_id_raw = args.get(1).ok_or_else(|| {
                CliError::Usage("usage: rule add <VEHICLE_ID> [options]".to_owned())
            })?;
            let vehicle_id = parse_i64_arg(vehicle_id_raw, "vehicle id")?;

            let mut name = None;
            let mut interval_odometer = None;
            let mut interval_days = None;
            let mut last_completed_date = None;
            let mut last_completed_odometer = None;
            let mut notes = None;
            let mut notifications_enabled = true;
            let mut countdown_display = CountdownDisplay::Both;

            let mut idx = 2;
            while idx < args.len() {
                match args[idx] {
                    "--name" => {
                        name = Some(next_flag_value(args, &mut idx, "--name")?.to_owned());
                    }
                    "--interval-odometer" => {
                        let v = next_flag_value(args, &mut idx, "--interval-odometer")?;
                        interval_odometer = Some(parse_i64_arg(v, "--interval-odometer")?);
                    }
                    "--interval-days" => {
                        let v = next_flag_value(args, &mut idx, "--interval-days")?;
                        interval_days = Some(parse_i64_arg(v, "--interval-days")?);
                    }
                    "--last-date" => {
                        last_completed_date =
                            Some(next_flag_value(args, &mut idx, "--last-date")?.to_owned());
                    }
                    "--last-odometer" => {
                        let v = next_flag_value(args, &mut idx, "--last-odometer")?;
                        last_completed_odometer = Some(parse_i64_arg(v, "--last-odometer")?);
                    }
                    "--notes" => {
                        notes = Some(next_flag_value(args, &mut idx, "--notes")?.to_owned());
                    }
                    "--no-notifications" => {
                        notifications_enabled = false;
                    }
                    "--countdown" => {
                        let v = next_flag_value(args, &mut idx, "--countdown")?;
                        countdown_display = CountdownDisplay::parse(v)?;
                    }
                    other => {
                        return Err(CliError::Usage(format!(
                            "unknown option '{other}' for 'rule add'"
                        )));
                    }
                }
                idx += 1;
            }

            Ok(Command::RuleAdd(NewMaintenanceRule {
                vehicle_id,
                name: require_flag(name, "--name")?,
                interval_odometer,
                interval_days,
                last_completed_date,
                last_completed_odometer,
                notes,
                notifications_enabled,
                countdown_display,
                calendar_interval_value: None,
                calendar_interval_unit: None,
                calendar_anchor_date: None,
                reminder_lead_days: None,
            }))
        }
        other => Err(CliError::Usage(format!(
            "unknown 'rule' subcommand '{other}'"
        ))),
    }
}

struct ParsedModFields {
    fields: UpdateModification,
    interval_miles: Option<i64>,
    interval_months: Option<i32>,
}

fn parse_mod_fields(
    args: &[&str],
    start_idx: usize,
    sub: &str,
    allow_intervals: bool,
) -> Result<ParsedModFields, CliError> {
    let mut part_name = None;
    let mut brand = None;
    let mut category = None;
    let mut install_date = None;
    let mut install_odometer = None;
    let mut cost_cents = 0i64;
    let mut notes = None;
    let mut maintenance_rule_id = None;
    let mut interval_miles = None;
    let mut interval_months = None;

    let mut idx = start_idx;
    while idx < args.len() {
        match args[idx] {
            "--part-name" => {
                part_name = Some(next_flag_value(args, &mut idx, "--part-name")?.to_owned());
            }
            "--brand" => {
                brand = Some(next_flag_value(args, &mut idx, "--brand")?.to_owned());
            }
            "--category" => {
                category = Some(next_flag_value(args, &mut idx, "--category")?.to_owned());
            }
            "--install-date" => {
                install_date = Some(next_flag_value(args, &mut idx, "--install-date")?.to_owned());
            }
            "--install-odometer" => {
                let v = next_flag_value(args, &mut idx, "--install-odometer")?;
                install_odometer = Some(parse_i64_arg(v, "--install-odometer")?);
            }
            "--cost-cents" => {
                let v = next_flag_value(args, &mut idx, "--cost-cents")?;
                cost_cents = parse_i64_arg(v, "--cost-cents")?;
            }
            "--notes" => {
                notes = Some(next_flag_value(args, &mut idx, "--notes")?.to_owned());
            }
            "--maintenance-rule-id" => {
                let v = next_flag_value(args, &mut idx, "--maintenance-rule-id")?;
                maintenance_rule_id = Some(parse_i64_arg(v, "--maintenance-rule-id")?);
            }
            "--interval-miles" if allow_intervals => {
                let v = next_flag_value(args, &mut idx, "--interval-miles")?;
                interval_miles = Some(parse_i64_arg(v, "--interval-miles")?);
            }
            "--interval-months" if allow_intervals => {
                let v = next_flag_value(args, &mut idx, "--interval-months")?;
                interval_months = Some(parse_i32_arg(v, "--interval-months")?);
            }
            other => {
                return Err(CliError::Usage(format!(
                    "unknown option '{other}' for 'mod {sub}'"
                )));
            }
        }
        idx += 1;
    }

    Ok(ParsedModFields {
        fields: UpdateModification {
            part_name: require_flag(part_name, "--part-name")?,
            brand,
            category: require_flag(category, "--category")?,
            install_date: require_flag(install_date, "--install-date")?,
            install_odometer,
            cost_cents,
            notes,
            maintenance_rule_id,
        },
        interval_miles,
        interval_months,
    })
}

fn parse_mod_command(args: &[&str]) -> Result<Command, CliError> {
    let sub = *args
        .first()
        .ok_or_else(|| CliError::Usage("missing subcommand for 'mod'".to_owned()))?;
    match sub {
        "add" => {
            let vehicle_id_raw = args.get(1).ok_or_else(|| {
                CliError::Usage("usage: mod add <VEHICLE_ID> [options]".to_owned())
            })?;
            let vehicle_id = parse_i64_arg(vehicle_id_raw, "vehicle id")?;
            let parsed = parse_mod_fields(args, 2, "add", true)?;
            let linked_rule = if parsed.interval_miles.is_some() || parsed.interval_months.is_some()
            {
                Some(NewLinkedMaintenanceRule {
                    service_type: None,
                    interval_miles: parsed.interval_miles,
                    interval_months: parsed.interval_months,
                    notes: None,
                    countdown_display: CountdownDisplay::Both,
                })
            } else {
                None
            };
            Ok(Command::ModAdd {
                input: NewModification {
                    vehicle_id,
                    part_name: parsed.fields.part_name,
                    brand: parsed.fields.brand,
                    category: parsed.fields.category,
                    install_date: parsed.fields.install_date,
                    install_odometer: parsed.fields.install_odometer,
                    cost_cents: parsed.fields.cost_cents,
                    notes: parsed.fields.notes,
                    maintenance_rule_id: parsed.fields.maintenance_rule_id,
                },
                linked_rule,
            })
        }
        "list" => {
            let vehicle_id_raw = args.get(1).ok_or_else(|| {
                CliError::Usage("usage: mod list <VEHICLE_ID> [--category C]".to_owned())
            })?;
            let vehicle_id = parse_i64_arg(vehicle_id_raw, "vehicle id")?;
            let mut category = None;
            let mut idx = 2;
            while idx < args.len() {
                match args[idx] {
                    "--category" => {
                        category = Some(next_flag_value(args, &mut idx, "--category")?.to_owned());
                    }
                    other => {
                        return Err(CliError::Usage(format!(
                            "unknown option '{other}' for 'mod list'"
                        )));
                    }
                }
                idx += 1;
            }
            Ok(Command::ModList {
                vehicle_id,
                category,
            })
        }
        "show" => {
            if args.len() != 2 {
                return Err(CliError::Usage("usage: mod show <MOD_ID>".to_owned()));
            }
            Ok(Command::ModShow {
                id: parse_i64_arg(args[1], "modification id")?,
            })
        }
        "update" => {
            let id_raw = args.get(1).ok_or_else(|| {
                CliError::Usage("usage: mod update <MOD_ID> [options]".to_owned())
            })?;
            let id = parse_i64_arg(id_raw, "modification id")?;
            let input = parse_mod_fields(args, 2, "update", false)?.fields;
            Ok(Command::ModUpdate { id, input })
        }
        "delete" => {
            if args.len() != 2 {
                return Err(CliError::Usage("usage: mod delete <MOD_ID>".to_owned()));
            }
            Ok(Command::ModDelete {
                id: parse_i64_arg(args[1], "modification id")?,
            })
        }
        "summary" => {
            if args.len() != 2 {
                return Err(CliError::Usage(
                    "usage: mod summary <VEHICLE_ID>".to_owned(),
                ));
            }
            Ok(Command::ModSummary {
                vehicle_id: parse_i64_arg(args[1], "vehicle id")?,
            })
        }
        other => Err(CliError::Usage(format!(
            "unknown 'mod' subcommand '{other}'"
        ))),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn s(args: &[&str]) -> Vec<String> {
        args.iter().map(|a| (*a).to_owned()).collect()
    }

    #[test]
    fn parses_global_db_flag_and_vehicle_commands() {
        let parsed = parse_args(&s(&[
            "--db",
            "custom.sqlite",
            "vehicle",
            "add",
            "--make",
            "Honda",
            "--model",
            "HRX217",
        ]))
        .expect("parse vehicle add without year");

        assert_eq!(parsed.db_path.as_deref(), Some("custom.sqlite"));
        assert_eq!(
            parsed.command,
            Command::VehicleAdd(NewVehicle {
                year: None,
                make: "Honda".to_owned(),
                model: "HRX217".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: DEFAULT_VEHICLE_ICON.to_owned(),
                color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
            })
        );

        let with_badge = parse_args(&s(&[
            "vehicle",
            "add",
            "--make",
            "Honda",
            "--model",
            "HRX217",
            "--icon",
            "push_mower",
            "--color-hex",
            "#dc2626",
        ]))
        .expect("parse vehicle add with badge flags");
        assert_eq!(
            with_badge.command,
            Command::VehicleAdd(NewVehicle {
                year: None,
                make: "Honda".to_owned(),
                model: "HRX217".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: "push_mower".to_owned(),
                color_hex: "#dc2626".to_owned(),
            })
        );

        let with_year = parse_args(&s(&[
            "--db=my.sqlite",
            "vehicle",
            "add",
            "--year",
            "2021",
            "--make",
            "Subaru",
            "--model",
            "Outback",
        ]))
        .expect("parse vehicle add with year");
        assert_eq!(with_year.db_path.as_deref(), Some("my.sqlite"));
        assert!(matches!(
            with_year.command,
            Command::VehicleAdd(NewVehicle {
                year: Some(2021),
                ..
            })
        ));

        let due_cmd = parse_args(&s(&[
            "due",
            "1",
            "--date",
            "2026-08-20",
            "--odometer",
            "49600",
        ]))
        .expect("parse due");
        assert_eq!(
            due_cmd.command,
            Command::Due {
                vehicle_id: Some(1),
                reference_date: Some("2026-08-20".to_owned()),
                odometer_override: Some(49_600),
            }
        );

        let stats_all = parse_args(&s(&["stats"])).expect("parse stats");
        assert_eq!(stats_all.command, Command::Stats { vehicle_id: None });

        assert!(parse_args(&s(&["due", "--odometer", "50000"])).is_err());
    }

    #[test]
    fn parses_ocr_command_and_executes_text_and_file_workflows() {
        let text_cmd = parse_args(&s(&[
            "ocr",
            "--text",
            "TOTAL $48.72\nGALLONS 13.924\n$/G 3.499",
        ]))
        .expect("parse ocr --text");
        assert_eq!(
            text_cmd.command,
            Command::Ocr {
                raw_text: Some("TOTAL $48.72\nGALLONS 13.924\n$/G 3.499".to_owned()),
                file_path: None,
                blocks_json_path: None,
            }
        );

        let file_cmd = parse_args(&s(&["ocr", "--file=receipt.txt"])).expect("parse ocr --file=");
        assert_eq!(
            file_cmd.command,
            Command::Ocr {
                raw_text: None,
                file_path: Some("receipt.txt".to_owned()),
                blocks_json_path: None,
            }
        );

        assert!(parse_args(&s(&["ocr"])).is_err());
        assert!(parse_args(&s(&["ocr", "--text", "a", "--file", "b"])).is_err());
        assert!(parse_args(&s(&["ocr", "--bogus", "x"])).is_err());

        let mut out = Vec::new();
        run_cli(
            &s(&[
                "ocr",
                "--text",
                "DATE 03/15/2026\nTOTAL $48.72\n13.924 GAL @ $3.49 9/10\nODO: 45,120",
            ]),
            &mut out,
        )
        .expect("run ocr text");
        let text_output = String::from_utf8(out).expect("utf8");
        assert!(text_output.contains("Total Cost:     $48.72 (4872 cents)"));
        assert!(text_output.contains("Volume:         13.924 (13924 milliunits)"));
        assert!(text_output.contains("Unit Price:     $3.499 (3499 milliunits)"));
        assert!(text_output.contains("Effective $/Gal: $3.499 (3499 milliunits)"));
        assert!(text_output.contains("Odometer:       45120"));
        assert!(text_output.contains("Date:           2026-03-15"));
        assert!(text_output.contains("Math Check:     CONSISTENT"));

        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .expect("time")
            .as_nanos();
        let ocr_path = env::temp_dir().join(format!(
            "opendiff_cli_ocr_{}_{}.txt",
            std::process::id(),
            nanos
        ));
        let ocr_str = ocr_path.to_string_lossy().into_owned();
        std::fs::write(
            &ocr_path,
            "TOTAL $48.72\nGALLONS 18.924\nPRICE/GAL $3.499\n",
        )
        .expect("write temp ocr");

        let mut file_out = Vec::new();
        run_cli(&s(&["ocr", "--file", &ocr_str]), &mut file_out).expect("run ocr file");
        let file_output = String::from_utf8(file_out).expect("utf8");
        assert!(file_output.contains("Math Check:     MISMATCH"));
        let _ = std::fs::remove_file(&ocr_path);
    }

    #[test]
    fn parses_import_command_with_and_without_kind() {
        let auto = parse_args(&s(&["import", "2", "exports/fuel.csv"])).expect("parse import");
        assert_eq!(
            auto.command,
            Command::Import {
                vehicle_id: 2,
                csv_path: "exports/fuel.csv".to_owned(),
                kind: None,
            }
        );

        let explicit = parse_args(&s(&["import", "2", "service.csv", "--kind", "service"]))
            .expect("parse import with kind");
        assert_eq!(
            explicit.command,
            Command::Import {
                vehicle_id: 2,
                csv_path: "service.csv".to_owned(),
                kind: Some(ImportKind::Service),
            }
        );

        let equals_kind = parse_args(&s(&["import", "3", "rules.csv", "--kind=rule"]))
            .expect("parse import with --kind=");
        assert_eq!(
            equals_kind.command,
            Command::Import {
                vehicle_id: 3,
                csv_path: "rules.csv".to_owned(),
                kind: Some(ImportKind::Rule),
            }
        );

        assert!(parse_args(&s(&["import", "1", "a.csv", "--kind", "bogus"])).is_err());
        assert!(parse_args(&s(&["import", "1"])).is_err());
    }

    #[test]
    fn parses_mod_commands_and_executes_build_log_workflow() {
        let add = parse_args(&s(&[
            "mod",
            "add",
            "1",
            "--part-name",
            "Cat-Back Exhaust",
            "--brand",
            "Borla",
            "--category",
            "Exhaust",
            "--install-date",
            "2026-04-01",
            "--install-odometer",
            "45500",
            "--cost-cents",
            "95000",
            "--notes",
            "S-Type",
        ]))
        .expect("parse mod add");
        assert_eq!(
            add.command,
            Command::ModAdd {
                input: NewModification {
                    vehicle_id: 1,
                    part_name: "Cat-Back Exhaust".to_owned(),
                    brand: Some("Borla".to_owned()),
                    category: "Exhaust".to_owned(),
                    install_date: "2026-04-01".to_owned(),
                    install_odometer: Some(45_500),
                    cost_cents: 95_000,
                    notes: Some("S-Type".to_owned()),
                    maintenance_rule_id: None,
                },
                linked_rule: None,
            }
        );

        let linked_add = parse_args(&s(&[
            "mod",
            "add",
            "1",
            "--part-name",
            "Rear Differential Fluid",
            "--category",
            "Drivetrain",
            "--install-date",
            "2026-04-05",
            "--install-odometer",
            "45800",
            "--cost-cents",
            "12000",
            "--interval-miles",
            "30000",
            "--interval-months",
            "24",
        ]))
        .expect("parse mod add with interval flags");
        assert_eq!(
            linked_add.command,
            Command::ModAdd {
                input: NewModification {
                    vehicle_id: 1,
                    part_name: "Rear Differential Fluid".to_owned(),
                    brand: None,
                    category: "Drivetrain".to_owned(),
                    install_date: "2026-04-05".to_owned(),
                    install_odometer: Some(45_800),
                    cost_cents: 12_000,
                    notes: None,
                    maintenance_rule_id: None,
                },
                linked_rule: Some(NewLinkedMaintenanceRule {
                    service_type: None,
                    interval_miles: Some(30_000),
                    interval_months: Some(24),
                    notes: None,
                    countdown_display: CountdownDisplay::Both,
                }),
            }
        );

        let list =
            parse_args(&s(&["mod", "list", "1", "--category", "Exhaust"])).expect("parse mod list");
        assert_eq!(
            list.command,
            Command::ModList {
                vehicle_id: 1,
                category: Some("Exhaust".to_owned()),
            }
        );

        let summary = parse_args(&s(&["mod", "summary", "1"])).expect("parse mod summary");
        assert_eq!(summary.command, Command::ModSummary { vehicle_id: 1 });

        let mut db = Database::open_in_memory().expect("open in-memory");
        let mut out = Vec::new();
        execute_command(&mut db, ":memory:", Command::Seed, &mut out).expect("seed");

        out.clear();
        execute_command(&mut db, ":memory:", add.command, &mut out).expect("mod add");
        let add_text = String::from_utf8(out.clone()).expect("utf8");
        assert!(add_text.contains("Created modification #2"));

        out.clear();
        execute_command(&mut db, ":memory:", summary.command, &mut out).expect("mod summary");
        let summary_text = String::from_utf8(out.clone()).expect("utf8");
        assert!(summary_text.contains("Mods: 2 | Total Spend: $1600.00"));
        assert!(summary_text.contains("Exhaust  mods=1  spend=$950.00"));
        assert!(summary_text.contains("Suspension  mods=1  spend=$650.00"));

        let update = parse_args(&s(&[
            "mod",
            "update",
            "2",
            "--part-name",
            "Touring Cat-Back",
            "--category",
            "Exhaust",
            "--install-date",
            "2026-04-02",
            "--cost-cents",
            "98000",
        ]))
        .expect("parse mod update");
        out.clear();
        execute_command(&mut db, ":memory:", update.command, &mut out).expect("mod update");
        assert!(
            String::from_utf8(out.clone())
                .expect("utf8")
                .contains("$980.00")
        );

        out.clear();
        execute_command(&mut db, ":memory:", Command::ModShow { id: 2 }, &mut out)
            .expect("mod show");
        assert!(
            String::from_utf8(out.clone())
                .expect("utf8")
                .contains("Touring Cat-Back")
        );

        out.clear();
        execute_command(&mut db, ":memory:", Command::ModDelete { id: 2 }, &mut out)
            .expect("mod delete");
        assert_eq!(db.list_modifications(1).expect("mods").len(), 1);

        out.clear();
        execute_command(&mut db, ":memory:", linked_add.command, &mut out)
            .expect("mod add with linked maintenance interval");
        let linked_out = String::from_utf8(out.clone()).expect("utf8");
        assert!(linked_out.contains("Linked maintenance rule #2: Rear Differential Fluid"));
        let mods_after = db.list_modifications(1).expect("mods after linked add");
        assert_eq!(mods_after[0].maintenance_rule_id, Some(2));
        let linked_rule = db.get_maintenance_rule(2).expect("linked rule persisted");
        assert_eq!(linked_rule.interval_odometer, Some(30_000));
        assert_eq!(linked_rule.interval_days, Some(720));
        assert_eq!(
            linked_rule.last_completed_date.as_deref(),
            Some("2026-04-05")
        );
        assert_eq!(linked_rule.last_completed_odometer, Some(45_800));
    }

    #[test]
    fn seed_status_due_stats_and_full_cli_workflow_in_memory() {
        let mut db = Database::open_in_memory().expect("open in-memory");
        let mut out = Vec::new();

        execute_command(&mut db, ":memory:", Command::Seed, &mut out).expect("seed");
        let seed_text = String::from_utf8(out.clone()).expect("utf8");
        assert!(seed_text.contains("2021 Subaru Outback"));
        assert!(seed_text.contains("Honda HRX217"));
        assert!(seed_text.contains("Bilstein B6 Struts"));

        out.clear();
        execute_command(&mut db, ":memory:", Command::Status, &mut out).expect("status");
        let status_text = String::from_utf8(out.clone()).expect("utf8");
        assert!(status_text.contains("Schema Version:    9"));
        let fuel_no_odom = parse_args(&s(&[
            "fuel",
            "add",
            "1",
            "--date",
            "2026-04-01",
            "--fuel-milliunits",
            "11500",
            "--cost-cents",
            "4100",
        ]))
        .expect("parse fuel add without odometer");
        assert!(matches!(
            fuel_no_odom.command,
            Command::FuelAdd(NewFuelEntry { odometer: None, .. })
        ));
        assert!(status_text.contains("Vehicles:          2"));
        assert!(status_text.contains("Service Records:   1"));
        assert!(status_text.contains("Odometer Entries:  1"));
        assert!(status_text.contains("Fuel Entries:      2"));
        assert!(status_text.contains("Maintenance Rules: 1"));
        assert!(status_text.contains("Modifications:     1"));

        out.clear();
        execute_command(
            &mut db,
            ":memory:",
            Command::Due {
                vehicle_id: Some(1),
                reference_date: Some("2026-08-20".to_owned()),
                odometer_override: None,
            },
            &mut out,
        )
        .expect("due");
        let due_text = String::from_utf8(out.clone()).expect("utf8");
        assert!(due_text.contains("[DUE SOON] Engine Oil Change"));
        assert!(due_text.contains("odom_rem=4640"));
        assert!(due_text.contains("days_rem=8"));

        out.clear();
        execute_command(
            &mut db,
            ":memory:",
            Command::Stats {
                vehicle_id: Some(1),
            },
            &mut out,
        )
        .expect("stats");
        let stats_text = String::from_utf8(out.clone()).expect("utf8");
        assert!(stats_text.contains("Overall Economy: 30.00"));
        assert!(stats_text.contains("dist=360"));

        out.clear();
        execute_command(
            &mut db,
            ":memory:",
            Command::VehicleShow { id: 1 },
            &mut out,
        )
        .expect("show");
        let show_text = String::from_utf8(out.clone()).expect("utf8");
        assert!(show_text.contains("2021 Subaru Outback"));
        assert!(show_text.contains("Badge:   sedan (#15803D)"));
        assert!(show_text.contains("1 mods"));

        out.clear();
        execute_command(
            &mut db,
            ":memory:",
            Command::ServiceList { vehicle_id: 1 },
            &mut out,
        )
        .expect("service list");
        assert!(
            String::from_utf8(out.clone())
                .expect("utf8")
                .contains("$89.95")
        );

        out.clear();
        execute_command(
            &mut db,
            ":memory:",
            Command::FuelList { vehicle_id: 1 },
            &mut out,
        )
        .expect("fuel list");
        assert!(
            String::from_utf8(out.clone())
                .expect("utf8")
                .contains("12.000")
        );

        out.clear();
        execute_command(
            &mut db,
            ":memory:",
            Command::VehicleDelete { id: 2 },
            &mut out,
        )
        .expect("delete mower");
        assert_eq!(db.list_vehicles().expect("list").len(), 1);
    }

    #[test]
    fn cli_rejects_invalid_args_and_propagates_core_validation_errors() {
        assert!(parse_args(&s(&["unknown"])).is_err());
        assert!(parse_args(&s(&["vehicle", "add", "--make", "Honda"])).is_err());
        assert!(parse_args(&s(&["--db"])).is_err());
        assert!(parse_args(&s(&["mod", "add", "1", "--part-name", "Wing"])).is_err());

        let mut db = Database::open_in_memory().expect("open db");
        let mut out = Vec::new();
        let v = db
            .create_vehicle(&NewVehicle {
                year: None,
                make: "Honda".to_owned(),
                model: "HRX217".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: DEFAULT_VEHICLE_ICON.to_owned(),
                color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
            })
            .expect("create vehicle");

        let parsed = parse_args(&s(&[
            "service",
            "add",
            &v.id.to_string(),
            "--date",
            "bad-date",
            "--odometer",
            "10",
            "--description",
            "Blade sharpen",
            "--cost-cents",
            "2500",
        ]))
        .expect("parse service add");

        let err = execute_command(&mut db, ":memory:", parsed.command, &mut out)
            .expect_err("bad date should fail");
        assert!(matches!(
            err,
            CliError::Core(OpenDiffError::InvalidDate { .. })
        ));
    }

    #[test]
    fn run_cli_end_to_end_against_temp_sqlite_file() {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .expect("time")
            .as_nanos();
        let db_path = env::temp_dir().join(format!(
            "opendiff_cli_test_{}_{}.sqlite",
            std::process::id(),
            nanos
        ));
        let csv_path = env::temp_dir().join(format!(
            "opendiff_cli_import_{}_{}.csv",
            std::process::id(),
            nanos
        ));
        let db_str = db_path.to_string_lossy().into_owned();
        let csv_str = csv_path.to_string_lossy().into_owned();

        std::fs::write(
            &csv_path,
            "Date,Odometer,Description,Cost,Notes\n\
             3/20/2026,\"45,500\",Cabin air filter,$32.50,OEM part\n",
        )
        .expect("write temp csv");

        let mut out = Vec::new();
        run_cli(&s(&["--db", &db_str, "seed"]), &mut out).expect("cli seed");

        out.clear();
        run_cli(
            &s(&[
                "--db", &db_str, "import", "1", &csv_str, "--kind", "service",
            ]),
            &mut out,
        )
        .expect("cli import");
        let import_text = String::from_utf8(out.clone()).expect("utf8");
        assert!(
            import_text
                .contains("Imported 1 service record(s) for vehicle #1 (skipped 0 duplicate(s)).")
        );

        out.clear();
        run_cli(&s(&["--db", &db_str, "import", "1", &csv_str]), &mut out).expect("cli re-import");
        let reimport_text = String::from_utf8(out.clone()).expect("utf8");
        assert!(
            reimport_text
                .contains("Imported 0 service record(s) for vehicle #1 (skipped 1 duplicate(s)).")
        );

        out.clear();
        run_cli(&s(&["--db", &db_str, "status"]), &mut out).expect("cli status");
        let status_text = String::from_utf8(out.clone()).expect("utf8");
        assert!(status_text.contains("Journal Mode:      delete"));
        assert!(status_text.contains("Schema Version:    9"));
        assert!(status_text.contains("Vehicles:          2"));
        assert!(status_text.contains("Service Records:   2"));
        assert!(status_text.contains("Modifications:     1"));

        out.clear();
        run_cli(
            &s(&["--db", &db_str, "due", "--date", "2026-09-01"]),
            &mut out,
        )
        .expect("cli due");
        let due_text = String::from_utf8(out.clone()).expect("utf8");
        assert!(due_text.contains("[OVERDUE] Engine Oil Change"));

        out.clear();
        run_cli(&s(&["--db", &db_str, "stats"]), &mut out).expect("cli stats");
        let stats_text = String::from_utf8(out).expect("utf8");
        assert!(stats_text.contains("Overall Economy: 30.00"));

        let _ = std::fs::remove_file(&db_path);
        let _ = std::fs::remove_file(&csv_path);
    }

    #[test]
    fn parses_export_command_and_writes_markdown_and_json_outputs() {
        let parsed_md = parse_args(&s(&["export", "--vehicle", "1", "--format", "markdown"]))
            .expect("parse export md");
        assert_eq!(
            parsed_md.command,
            Command::Export {
                vehicle_id: 1,
                format: ExportFormat::Markdown,
                out_path: None,
            }
        );

        let parsed_json = parse_args(&s(&[
            "export",
            "--vehicle=2",
            "--format=json",
            "--out=sheet.json",
        ]))
        .expect("parse export json");
        assert_eq!(
            parsed_json.command,
            Command::Export {
                vehicle_id: 2,
                format: ExportFormat::Json,
                out_path: Some("sheet.json".to_owned()),
            }
        );

        assert!(parse_args(&s(&["export", "--vehicle", "1"])).is_err());
        assert!(parse_args(&s(&["export", "--format", "json"])).is_err());
        assert!(parse_args(&s(&["export", "--vehicle", "1", "--format", "xml"])).is_err());
        let parsed_pdf = parse_args(&s(&["export", "--vehicle", "1", "--format", "pdf"]))
            .expect("parse export pdf");
        assert_eq!(
            parsed_pdf.command,
            Command::Export {
                vehicle_id: 1,
                format: ExportFormat::Pdf,
                out_path: None,
            }
        );

        let mut db = Database::open_in_memory().expect("open db");
        let mut out = Vec::new();
        execute_command(&mut db, ":memory:", Command::Seed, &mut out).expect("seed");

        out.clear();
        execute_command(&mut db, ":memory:", parsed_md.command, &mut out)
            .expect("execute export md");
        let md = String::from_utf8(out.clone()).expect("utf8");
        assert!(md.contains("# Vehicle Build & Service Sheet: 2021 Subaru Outback"));
        assert!(md.contains("Synthetic oil and filter change"));
        assert!(md.contains("Modifications & Build Log"));

        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .expect("time")
            .as_nanos();
        let json_path = env::temp_dir().join(format!(
            "opendiff_cli_export_{}_{}.json",
            std::process::id(),
            nanos
        ));
        let json_path_str = json_path.to_string_lossy().into_owned();
        out.clear();
        execute_command(
            &mut db,
            ":memory:",
            Command::Export {
                vehicle_id: 1,
                format: ExportFormat::Json,
                out_path: Some(json_path_str.clone()),
            },
            &mut out,
        )
        .expect("execute export json file");
        let confirm = String::from_utf8(out).expect("utf8");
        assert!(confirm.contains(&json_path_str));

        let written = std::fs::read_to_string(&json_path).expect("read exported json");
        assert!(written.contains("\"make\": \"Subaru\""));
        assert!(written.contains("\"service_records\":"));
        assert!(written.contains("\"modifications\":"));
        let _ = std::fs::remove_file(&json_path);

        // PDF export: reject stdout when TTY, allow piped stdout, and write binary file via --out.
        let mut tty_out = Vec::new();
        let tty_err = run_cli_with_tty(
            &s(&["export", "--vehicle", "1", "--format", "pdf"]),
            &mut tty_out,
            true,
        )
        .expect_err("tty stdout pdf should be rejected");
        assert!(matches!(tty_err, CliError::Usage(_)));

        let mut pdf_stdout = Vec::new();
        execute_command(
            &mut db,
            ":memory:",
            Command::Export {
                vehicle_id: 1,
                format: ExportFormat::Pdf,
                out_path: None,
            },
            &mut pdf_stdout,
        )
        .expect("execute export pdf to stdout");
        assert!(pdf_stdout.starts_with(b"%PDF-1.4\n"));
        assert!(pdf_stdout.ends_with(b"%%EOF\n"));

        let pdf_path = env::temp_dir().join(format!(
            "opendiff_cli_export_{}_{}.pdf",
            std::process::id(),
            nanos
        ));
        let pdf_path_str = pdf_path.to_string_lossy().into_owned();
        let mut confirm_pdf = Vec::new();
        execute_command(
            &mut db,
            ":memory:",
            Command::Export {
                vehicle_id: 1,
                format: ExportFormat::Pdf,
                out_path: Some(pdf_path_str.clone()),
            },
            &mut confirm_pdf,
        )
        .expect("execute export pdf file");
        assert!(
            String::from_utf8(confirm_pdf)
                .expect("utf8")
                .contains(&pdf_path_str)
        );
        let pdf_bytes = std::fs::read(&pdf_path).expect("read exported pdf");
        assert!(pdf_bytes.starts_with(b"%PDF-1.4\n"));
        assert!(pdf_bytes.ends_with(b"%%EOF\n"));
        let _ = std::fs::remove_file(&pdf_path);
    }

    #[test]
    fn parses_csv_lubelogger_export_import_json_and_ocr_blocks_json() {
        let mut db = Database::open_in_memory().expect("open db");
        let mut out = Vec::new();
        execute_command(&mut db, ":memory:", Command::Seed, &mut out).expect("seed");

        // Export unified CSV to stdout
        out.clear();
        let csv_cmd = parse_args(&s(&["export", "--vehicle", "1", "--format", "csv"]))
            .expect("parse export csv");
        execute_command(&mut db, ":memory:", csv_cmd.command, &mut out).expect("export csv");
        let csv_text = String::from_utf8(out.clone()).expect("utf8");
        assert!(csv_text.contains("record_type,id,date,odometer,title_or_description"));
        assert!(csv_text.contains("Bilstein B6 Struts"));

        // Export LubeLogger 4-CSV bundle to temp directory and verify files
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .expect("time")
            .as_nanos();
        let dir_path =
            env::temp_dir().join(format!("opendiff_cli_ll_{}_{}", std::process::id(), nanos));
        let dir_str = dir_path.to_string_lossy().into_owned();
        let ll_cmd = parse_args(&s(&[
            "export",
            "--vehicle",
            "1",
            "--format",
            "lubelogger",
            "--out-dir",
            &dir_str,
        ]))
        .expect("parse export lubelogger");
        let repair_cmd = parse_args(&s(&[
            "service",
            "add",
            "1",
            "--date",
            "2026-03-20",
            "--odometer",
            "45500",
            "--description",
            "Starter Motor",
            "--cost-cents",
            "35000",
            "--kind",
            "repair",
        ]))
        .expect("parse repair add");
        out.clear();
        execute_command(&mut db, ":memory:", repair_cmd.command, &mut out)
            .expect("execute repair add");
        assert!(
            String::from_utf8(out.clone())
                .expect("utf8")
                .contains("[repair]")
        );

        let rep_import_cmd = parse_args(&s(&["import", "1", "repairs.csv", "--kind", "repair"]))
            .expect("parse import repair");
        assert!(matches!(
            rep_import_cmd.command,
            Command::Import {
                kind: Some(ImportKind::Repair),
                ..
            }
        ));

        out.clear();
        execute_command(&mut db, ":memory:", ll_cmd.command, &mut out).expect("export lubelogger");
        assert!(dir_path.join("fuel.csv").exists());
        assert!(dir_path.join("service.csv").exists());
        assert!(dir_path.join("repairs.csv").exists());
        assert!(dir_path.join("upgrades.csv").exists());
        assert!(dir_path.join("odometer.csv").exists());
        assert!(
            std::fs::read_to_string(dir_path.join("repairs.csv"))
                .expect("read repairs.csv")
                .contains("Starter Motor")
        );

        // Export JSON backup and restore into a brand new DB via import-json
        let json_path = env::temp_dir().join(format!(
            "opendiff_cli_restore_{}_{}.json",
            std::process::id(),
            nanos
        ));
        let json_str = json_path.to_string_lossy().into_owned();
        execute_command(
            &mut db,
            ":memory:",
            Command::Export {
                vehicle_id: 1,
                format: ExportFormat::Json,
                out_path: Some(json_str.clone()),
            },
            &mut out,
        )
        .expect("export json");

        let mut restored_db = Database::open_in_memory().expect("open target db");
        let import_json_cmd =
            parse_args(&s(&["import-json", &json_str])).expect("parse import-json");
        out.clear();
        execute_command(
            &mut restored_db,
            ":memory:",
            import_json_cmd.command,
            &mut out,
        )
        .expect("execute import-json");
        let restore_out = String::from_utf8(out.clone()).expect("utf8");
        assert!(restore_out.contains("Restored JSON backup into vehicle #1 (created)"));
        assert!(restore_out.contains("mods=1"));

        // Verify ocr --blocks-json on fixture JSON
        let blocks_path = env::temp_dir().join(format!(
            "opendiff_cli_blocks_{}_{}.json",
            std::process::id(),
            nanos
        ));
        let blocks_str = blocks_path.to_string_lossy().into_owned();
        std::fs::write(
            &blocks_path,
            r#"[{"text":"TOTAL $48.74","x_milli":100,"y_milli":500,"width_milli":200,"height_milli":40,"confidence_milli":990},{"text":"12.500 GAL","x_milli":100,"y_milli":420,"width_milli":200,"height_milli":40,"confidence_milli":990}]"#,
        )
        .expect("write blocks json");
        let ocr_blocks_cmd =
            parse_args(&s(&["ocr", "--blocks-json", &blocks_str])).expect("parse ocr blocks");
        out.clear();
        execute_command(&mut db, ":memory:", ocr_blocks_cmd.command, &mut out)
            .expect("execute ocr blocks");
        let ocr_blocks_out = String::from_utf8(out).expect("utf8");
        assert!(ocr_blocks_out.contains("Total Cost:     $48.74 (4874 cents)"));
        assert!(ocr_blocks_out.contains("Effective $/Gal: $3.899 (3899 milliunits)"));

        let _ = std::fs::remove_dir_all(&dir_path);
        let _ = std::fs::remove_file(&json_path);
        let _ = std::fs::remove_file(&blocks_path);
    }
}
