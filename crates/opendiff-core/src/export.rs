use std::fmt::Write as _;

use serde::{Deserialize, Serialize};

use crate::db::Database;
use crate::error::{OpenDiffError, Result};
use crate::fuel::FuelEconomyStats;
use crate::maintenance::{DueStatus, MaintenanceEvaluation, today_iso_date};
use crate::models::{
    BuildCostSummary, FuelEntry, MaintenanceRule, Modification, OdometerEntry, ServiceKind,
    ServiceRecord, Vehicle,
};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VehicleExportBundle {
    pub schema_version: u32,
    pub vehicle: Vehicle,
    pub current_odometer: Option<i64>,
    pub service_records: Vec<ServiceRecord>,
    pub odometer_entries: Vec<OdometerEntry>,
    pub fuel_entries: Vec<FuelEntry>,
    pub fuel_economy_stats: FuelEconomyStats,
    pub maintenance_rules: Vec<MaintenanceRule>,
    pub modifications: Vec<Modification>,
    pub build_cost_summary: BuildCostSummary,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LubeLoggerCsvExports {
    pub fuel_csv: String,
    pub service_csv: String,
    pub repairs_csv: String,
    pub upgrades_csv: String,
    pub odometer_csv: String,
}

struct VehicleDossier {
    vehicle: Vehicle,
    current_odometer: Option<i64>,
    evaluations: Vec<MaintenanceEvaluation>,
    fuel_stats: FuelEconomyStats,
    service_records: Vec<ServiceRecord>,
    modifications: Vec<Modification>,
    build_summary: BuildCostSummary,
}

fn collect_vehicle_dossier(
    db: &Database,
    vehicle_id: i64,
    reference_date: &str,
) -> Result<VehicleDossier> {
    let vehicle = db.get_vehicle(vehicle_id)?;
    let current_odometer = db.current_odometer(vehicle_id)?;
    let evaluations = db.evaluate_maintenance(vehicle_id, reference_date, None)?;
    let fuel_stats = db.fuel_economy_stats(vehicle_id)?;
    let mut service_records = db.list_service_records(vehicle_id)?;
    let mut modifications = db.list_modifications(vehicle_id)?;
    let build_summary = db.build_cost_summary(vehicle_id)?;

    // Ensure chronological ascending presentation for history and build logs.
    service_records.sort_by(|a, b| a.date.cmp(&b.date).then_with(|| a.id.cmp(&b.id)));
    modifications.sort_by(|a, b| {
        a.install_date
            .cmp(&b.install_date)
            .then_with(|| a.id.cmp(&b.id))
    });

    Ok(VehicleDossier {
        vehicle,
        current_odometer,
        evaluations,
        fuel_stats,
        service_records,
        modifications,
        build_summary,
    })
}

/// Collects a vehicle and all of its persisted records and rollups into a deterministic bundle.
pub fn build_vehicle_export_bundle(db: &Database, vehicle_id: i64) -> Result<VehicleExportBundle> {
    let vehicle = db.get_vehicle(vehicle_id)?;
    let schema_version = db.schema_version()?;
    let current_odometer = db.current_odometer(vehicle_id)?;
    let service_records = db.list_service_records(vehicle_id)?;
    let odometer_entries = db.list_odometer_entries(vehicle_id)?;
    let fuel_entries = db.list_fuel_entries(vehicle_id)?;
    let fuel_economy_stats = db.fuel_economy_stats(vehicle_id)?;
    let maintenance_rules = db.list_maintenance_rules(vehicle_id)?;
    let modifications = db.list_modifications(vehicle_id)?;
    let build_cost_summary = db.build_cost_summary(vehicle_id)?;

    Ok(VehicleExportBundle {
        schema_version,
        vehicle,
        current_odometer,
        service_records,
        odometer_entries,
        fuel_entries,
        fuel_economy_stats,
        maintenance_rules,
        modifications,
        build_cost_summary,
    })
}

/// Exports a complete structured JSON backup of `vehicle_id` and all child records.
pub fn export_vehicle_json(db: &Database, vehicle_id: i64) -> Result<String> {
    let bundle = build_vehicle_export_bundle(db, vehicle_id)?;
    Ok(serde_json::to_string_pretty(&bundle)?)
}

/// Exports a single chronological unified CSV ledger across odometer, fuel, service, and
/// modification records for `vehicle_id` (pure integer currency/volume formatting).
pub fn export_vehicle_unified_csv(db: &Database, vehicle_id: i64) -> Result<String> {
    let _ = db.get_vehicle(vehicle_id)?;
    let odometer_entries = db.list_odometer_entries(vehicle_id)?;
    let fuel_entries = db.list_fuel_entries(vehicle_id)?;
    let service_records = db.list_service_records(vehicle_id)?;
    let modifications = db.list_modifications(vehicle_id)?;

    struct UnifiedRow {
        date: String,
        type_order: u8,
        id: i64,
        record_type: &'static str,
        odometer: String,
        title_or_description: String,
        brand: String,
        category: String,
        cost_usd: String,
        cost_cents: String,
        fuel_units: String,
        fuel_milliunits: String,
        is_full_tank: String,
        missed_fill_up: String,
        maintenance_rule_id: String,
        notes: String,
    }

    let mut rows: Vec<UnifiedRow> = Vec::with_capacity(
        odometer_entries.len() + fuel_entries.len() + service_records.len() + modifications.len(),
    );

    for o in odometer_entries {
        rows.push(UnifiedRow {
            date: o.date,
            type_order: 0,
            id: o.id,
            record_type: "odometer",
            odometer: o.odometer.to_string(),
            title_or_description: "Odometer Reading".to_owned(),
            brand: String::new(),
            category: String::new(),
            cost_usd: String::new(),
            cost_cents: String::new(),
            fuel_units: String::new(),
            fuel_milliunits: String::new(),
            is_full_tank: String::new(),
            missed_fill_up: String::new(),
            maintenance_rule_id: String::new(),
            notes: o.notes.unwrap_or_default(),
        });
    }

    for f in fuel_entries {
        rows.push(UnifiedRow {
            date: f.date,
            type_order: 1,
            id: f.id,
            record_type: "fuel",
            odometer: f.odometer.map(|v| v.to_string()).unwrap_or_default(),
            title_or_description: "Fuel Fill-Up".to_owned(),
            brand: String::new(),
            category: String::new(),
            cost_usd: format_plain_dollars(f.cost_cents),
            cost_cents: f.cost_cents.to_string(),
            fuel_units: format_milliunits(f.fuel_milliunits),
            fuel_milliunits: f.fuel_milliunits.to_string(),
            is_full_tank: f.is_full_tank.to_string(),
            missed_fill_up: f.missed_fill_up.to_string(),
            maintenance_rule_id: String::new(),
            notes: f.notes.unwrap_or_default(),
        });
    }

    for s in service_records {
        let record_type = match s.kind {
            ServiceKind::Service => "Service",
            ServiceKind::Repair => "Repair",
        };
        rows.push(UnifiedRow {
            date: s.date,
            type_order: 2,
            id: s.id,
            record_type,
            odometer: s.odometer.to_string(),
            title_or_description: s.description,
            brand: String::new(),
            category: s.category.unwrap_or_default(),
            cost_usd: format_plain_dollars(s.cost_cents),
            cost_cents: s.cost_cents.to_string(),
            fuel_units: String::new(),
            fuel_milliunits: String::new(),
            is_full_tank: String::new(),
            missed_fill_up: String::new(),
            maintenance_rule_id: String::new(),
            notes: s.notes.unwrap_or_default(),
        });
    }

    for m in modifications {
        rows.push(UnifiedRow {
            date: m.install_date,
            type_order: 3,
            id: m.id,
            record_type: "mod",
            odometer: m
                .install_odometer
                .map(|v| v.to_string())
                .unwrap_or_default(),
            title_or_description: m.part_name,
            brand: m.brand.unwrap_or_default(),
            category: m.category,
            cost_usd: format_plain_dollars(m.cost_cents),
            cost_cents: m.cost_cents.to_string(),
            fuel_units: String::new(),
            fuel_milliunits: String::new(),
            is_full_tank: String::new(),
            missed_fill_up: String::new(),
            maintenance_rule_id: m
                .maintenance_rule_id
                .map(|v| v.to_string())
                .unwrap_or_default(),
            notes: m.notes.unwrap_or_default(),
        });
    }

    rows.sort_by(|a, b| {
        a.date
            .cmp(&b.date)
            .then_with(|| a.type_order.cmp(&b.type_order))
            .then_with(|| a.id.cmp(&b.id))
    });

    let mut writer = csv::WriterBuilder::new().from_writer(Vec::new());
    writer.write_record([
        "record_type",
        "id",
        "date",
        "odometer",
        "title_or_description",
        "brand",
        "category",
        "cost_usd",
        "cost_cents",
        "fuel_units",
        "fuel_milliunits",
        "is_full_tank",
        "missed_fill_up",
        "maintenance_rule_id",
        "notes",
    ])?;

    for row in rows {
        let id_str = row.id.to_string();
        writer.write_record([
            row.record_type,
            id_str.as_str(),
            row.date.as_str(),
            row.odometer.as_str(),
            row.title_or_description.as_str(),
            row.brand.as_str(),
            row.category.as_str(),
            row.cost_usd.as_str(),
            row.cost_cents.as_str(),
            row.fuel_units.as_str(),
            row.fuel_milliunits.as_str(),
            row.is_full_tank.as_str(),
            row.missed_fill_up.as_str(),
            row.maintenance_rule_id.as_str(),
            row.notes.as_str(),
        ])?;
    }

    csv_writer_into_string(writer)
}

/// Exports 5 LubeLogger-compatible CSV strings (`fuel.csv`, `service.csv`, `repairs.csv`,
/// `upgrades.csv`, `odometer.csv`) that round-trip cleanly through `import_lubelogger_csv`.
pub fn export_lubelogger_csvs(db: &Database, vehicle_id: i64) -> Result<LubeLoggerCsvExports> {
    let _ = db.get_vehicle(vehicle_id)?;

    let mut fuel_entries = db.list_fuel_entries(vehicle_id)?;
    fuel_entries.sort_by(|a, b| a.date.cmp(&b.date).then_with(|| a.id.cmp(&b.id)));
    let mut fuel_writer = csv::WriterBuilder::new().from_writer(Vec::new());
    fuel_writer.write_record([
        "Date",
        "Odometer",
        "FuelConsumed",
        "Cost",
        "IsFillToFull",
        "MissedFuelUp",
        "Notes",
    ])?;
    for entry in fuel_entries {
        let odom = entry.odometer.map(|v| v.to_string()).unwrap_or_default();
        let volume = format_milliunits(entry.fuel_milliunits);
        let cost = format_plain_dollars(entry.cost_cents);
        let is_full = if entry.is_full_tank { "True" } else { "False" };
        let missed = if entry.missed_fill_up {
            "True"
        } else {
            "False"
        };
        let notes = entry.notes.unwrap_or_default();
        fuel_writer.write_record([
            entry.date.as_str(),
            odom.as_str(),
            volume.as_str(),
            cost.as_str(),
            is_full,
            missed,
            notes.as_str(),
        ])?;
    }
    let fuel_csv = csv_writer_into_string(fuel_writer)?;

    let mut service_records = db.list_service_records(vehicle_id)?;
    service_records.sort_by(|a, b| a.date.cmp(&b.date).then_with(|| a.id.cmp(&b.id)));
    let mut service_writer = csv::WriterBuilder::new().from_writer(Vec::new());
    service_writer.write_record([
        "Date",
        "Odometer",
        "Description",
        "Cost",
        "Category",
        "Notes",
    ])?;
    let mut repairs_writer = csv::WriterBuilder::new().from_writer(Vec::new());
    repairs_writer.write_record([
        "Date",
        "Odometer",
        "Description",
        "Cost",
        "Category",
        "Notes",
    ])?;
    for record in service_records {
        let odom = record.odometer.to_string();
        let cost = format_plain_dollars(record.cost_cents);
        let category = record.category.unwrap_or_default();
        let notes = record.notes.unwrap_or_default();
        let writer = match record.kind {
            ServiceKind::Service => &mut service_writer,
            ServiceKind::Repair => &mut repairs_writer,
        };
        writer.write_record([
            record.date.as_str(),
            odom.as_str(),
            record.description.as_str(),
            cost.as_str(),
            category.as_str(),
            notes.as_str(),
        ])?;
    }
    let service_csv = csv_writer_into_string(service_writer)?;
    let repairs_csv = csv_writer_into_string(repairs_writer)?;

    let mut modifications = db.list_modifications(vehicle_id)?;
    modifications.sort_by(|a, b| {
        a.install_date
            .cmp(&b.install_date)
            .then_with(|| a.id.cmp(&b.id))
    });
    let mut upgrades_writer = csv::WriterBuilder::new().from_writer(Vec::new());
    upgrades_writer.write_record([
        "Date",
        "Odometer",
        "Description",
        "Brand",
        "Category",
        "Cost",
        "Notes",
    ])?;
    for m in modifications {
        let odom = m
            .install_odometer
            .map(|v| v.to_string())
            .unwrap_or_default();
        let brand = m.brand.unwrap_or_default();
        let cost = format_plain_dollars(m.cost_cents);
        let notes = m.notes.unwrap_or_default();
        upgrades_writer.write_record([
            m.install_date.as_str(),
            odom.as_str(),
            m.part_name.as_str(),
            brand.as_str(),
            m.category.as_str(),
            cost.as_str(),
            notes.as_str(),
        ])?;
    }
    let upgrades_csv = csv_writer_into_string(upgrades_writer)?;

    let mut odometer_entries = db.list_odometer_entries(vehicle_id)?;
    odometer_entries.sort_by(|a, b| a.date.cmp(&b.date).then_with(|| a.id.cmp(&b.id)));
    let mut odom_writer = csv::WriterBuilder::new().from_writer(Vec::new());
    odom_writer.write_record(["Date", "Odometer", "Notes"])?;
    for entry in odometer_entries {
        let odom = entry.odometer.to_string();
        let notes = entry.notes.unwrap_or_default();
        odom_writer.write_record([entry.date.as_str(), odom.as_str(), notes.as_str()])?;
    }
    let odometer_csv = csv_writer_into_string(odom_writer)?;

    Ok(LubeLoggerCsvExports {
        fuel_csv,
        service_csv,
        repairs_csv,
        upgrades_csv,
        odometer_csv,
    })
}

fn csv_writer_into_string(mut writer: csv::Writer<Vec<u8>>) -> Result<String> {
    writer.flush()?;
    let bytes = writer.into_inner().map_err(|err| {
        OpenDiffError::Io(std::io::Error::other(format!(
            "csv writer finalize error: {err}"
        )))
    })?;
    String::from_utf8(bytes).map_err(|err| OpenDiffError::Validation {
        field: "csv_utf8",
        message: err.to_string(),
    })
}

/// Exports a clean, deterministic Markdown Build & Service Sheet for `vehicle_id`
/// evaluated against today's local calendar date.
pub fn export_vehicle_markdown(db: &Database, vehicle_id: i64) -> Result<String> {
    let reference_date = today_iso_date();
    export_vehicle_markdown_as_of(db, vehicle_id, &reference_date)
}

/// Exports a deterministic Markdown Build & Service Sheet evaluated against an explicit
/// `YYYY-MM-DD` `reference_date`.
pub fn export_vehicle_markdown_as_of(
    db: &Database,
    vehicle_id: i64,
    reference_date: &str,
) -> Result<String> {
    let dossier = collect_vehicle_dossier(db, vehicle_id, reference_date)?;
    let vehicle = &dossier.vehicle;
    let evaluations = &dossier.evaluations;
    let fuel_stats = &dossier.fuel_stats;
    let service_records = &dossier.service_records;
    let modifications = &dossier.modifications;
    let build_summary = &dossier.build_summary;

    let mut md = String::new();
    let title = format_vehicle_title(vehicle);
    let _ = writeln!(md, "# Vehicle Build & Service Sheet: {title}\n");

    // -------------------------------------------------------------------------
    // Vehicle Overview
    // -------------------------------------------------------------------------
    let _ = writeln!(md, "## Vehicle Overview\n");
    let _ = writeln!(md, "- **Vehicle ID:** {}", vehicle.id);
    match vehicle.year {
        Some(year) => {
            let _ = writeln!(md, "- **Year:** {year}");
        }
        None => {
            let _ = writeln!(md, "- **Year:** N/A (Equipment)");
        }
    }
    let _ = writeln!(md, "- **Make:** {}", vehicle.make);
    let _ = writeln!(md, "- **Model:** {}", vehicle.model);
    if let Some(plate) = non_empty_opt(vehicle.license_plate.as_deref()) {
        let _ = writeln!(md, "- **License Plate:** {plate}");
    }
    if let Some(vin) = non_empty_opt(vehicle.vin.as_deref()) {
        let _ = writeln!(md, "- **VIN / Serial:** {vin}");
    }
    match dossier.current_odometer {
        Some(odom) => {
            let _ = writeln!(md, "- **Latest Odometer:** {}", format_odometer(odom));
        }
        None => {
            let _ = writeln!(md, "- **Latest Odometer:** Not recorded");
        }
    }
    let _ = writeln!(md, "- **Maintenance Evaluation Date:** {reference_date}");
    if let Some(notes) = non_empty_opt(vehicle.notes.as_deref()) {
        let _ = writeln!(md, "- **Notes:** {}", escape_inline(notes));
    }

    // -------------------------------------------------------------------------
    // Fuel Economy Summary
    // -------------------------------------------------------------------------
    let _ = writeln!(md, "\n## Fuel Economy Summary\n");
    let _ = writeln!(md, "- **Logged Fill-Ups:** {}", fuel_stats.entry_count);
    match fuel_stats.overall_economy_hundredths {
        Some(econ) => {
            let _ = writeln!(md, "- **Overall Economy:** {} MPG", format_hundredths(econ));
        }
        None => {
            let _ = writeln!(md, "- **Overall Economy:** Not enough full-tank data");
        }
    }
    let _ = writeln!(
        md,
        "- **Tracked Full-to-Full Distance:** {}",
        format_odometer(fuel_stats.tracked_distance)
    );
    let _ = writeln!(
        md,
        "- **Tracked Full-to-Full Fuel:** {} gal",
        format_milliunits(fuel_stats.tracked_fuel_milliunits)
    );
    let _ = writeln!(
        md,
        "- **Total Fuel Logged:** {} gal",
        format_milliunits(fuel_stats.total_fuel_milliunits)
    );
    let _ = writeln!(
        md,
        "- **Total Fuel Spend:** {}",
        format_cents(fuel_stats.total_cost_cents)
    );

    // -------------------------------------------------------------------------
    // Maintenance Schedule & Due Status
    // -------------------------------------------------------------------------
    let _ = writeln!(md, "\n## Maintenance Schedule & Status\n");
    if evaluations.is_empty() {
        let _ = writeln!(md, "_No maintenance rules configured._");
    } else {
        let _ = writeln!(
            md,
            "| Rule | Status | Interval | Last Completed | Due Target | Remaining |"
        );
        let _ = writeln!(md, "| --- | --- | --- | --- | --- | --- |");
        for eval in evaluations {
            let _ = writeln!(
                md,
                "| {} | {} | {} | {} | {} | {} |",
                escape_table_cell(&eval.rule.name),
                format_due_status(eval.status),
                format_rule_interval(&eval.rule),
                format_rule_last_completed(&eval.rule),
                format_eval_due_target(eval),
                format_eval_remaining(eval),
            );
        }
    }

    // -------------------------------------------------------------------------
    // Chronological Service History
    // -------------------------------------------------------------------------
    let _ = writeln!(md, "\n## Service History\n");
    let service_count = service_records
        .iter()
        .filter(|r| r.kind == ServiceKind::Service)
        .count();
    let repair_count = service_records
        .iter()
        .filter(|r| r.kind == ServiceKind::Repair)
        .count();
    let service_spend = service_records
        .iter()
        .filter(|r| r.kind == ServiceKind::Service)
        .fold(0_i64, |acc, r| acc.saturating_add(r.cost_cents));
    let repair_spend = service_records
        .iter()
        .filter(|r| r.kind == ServiceKind::Repair)
        .fold(0_i64, |acc, r| acc.saturating_add(r.cost_cents));
    let total_service_spend = service_spend.saturating_add(repair_spend);
    let _ = writeln!(
        md,
        "- **Total Service & Repair Records:** {} ({} Service, {} Repair)\n- **Service Spend:** {}\n- **Repair Spend:** {}\n- **Total Service Spend:** {}\n",
        service_records.len(),
        service_count,
        repair_count,
        format_cents(service_spend),
        format_cents(repair_spend),
        format_cents(total_service_spend)
    );
    if service_records.is_empty() {
        let _ = writeln!(md, "_No service records logged._");
    } else {
        let _ = writeln!(
            md,
            "| Date | Type | Odometer | Category | Description | Cost | Notes |"
        );
        let _ = writeln!(md, "| --- | --- | ---: | --- | --- | ---: | --- |");
        for record in service_records {
            let kind_label = match record.kind {
                ServiceKind::Service => "Service",
                ServiceKind::Repair => "Repair",
            };
            let _ = writeln!(
                md,
                "| {} | {} | {} | {} | {} | {} | {} |",
                record.date,
                kind_label,
                format_odometer(record.odometer),
                escape_table_cell(non_empty_opt(record.category.as_deref()).unwrap_or("-")),
                escape_table_cell(&record.description),
                format_cents(record.cost_cents),
                escape_table_cell(non_empty_opt(record.notes.as_deref()).unwrap_or("-")),
            );
        }
    }

    // -------------------------------------------------------------------------
    // Modifications & Build Log
    // -------------------------------------------------------------------------
    let _ = writeln!(md, "\n## Modifications & Build Log\n");
    let _ = writeln!(
        md,
        "- **Total Modifications:** {}\n- **Total Build Spend:** {}\n",
        build_summary.mod_count,
        format_cents(build_summary.total_cost_cents)
    );

    if !build_summary.by_category.is_empty() {
        let _ = writeln!(md, "### Build Spend by Category\n");
        let _ = writeln!(md, "| Category | Count | Spend |");
        let _ = writeln!(md, "| --- | ---: | ---: |");
        for cat in &build_summary.by_category {
            let _ = writeln!(
                md,
                "| {} | {} | {} |",
                escape_table_cell(&cat.category),
                cat.mod_count,
                format_cents(cat.total_cost_cents),
            );
        }
        let _ = writeln!(md);
    }

    if modifications.is_empty() {
        let _ = writeln!(md, "_No modifications recorded._");
    } else {
        let _ = writeln!(md, "### Installed Parts Log\n");
        let _ = writeln!(
            md,
            "| Install Date | Category | Part | Brand | Odometer | Cost | Notes |"
        );
        let _ = writeln!(md, "| --- | --- | --- | --- | ---: | ---: | --- |");
        for m in modifications {
            let odom_str = m
                .install_odometer
                .map(format_odometer)
                .unwrap_or_else(|| "-".to_owned());
            let _ = writeln!(
                md,
                "| {} | {} | {} | {} | {} | {} | {} |",
                m.install_date,
                escape_table_cell(&m.category),
                escape_table_cell(&m.part_name),
                escape_table_cell(non_empty_opt(m.brand.as_deref()).unwrap_or("-")),
                odom_str,
                format_cents(m.cost_cents),
                escape_table_cell(non_empty_opt(m.notes.as_deref()).unwrap_or("-")),
            );
        }
    }

    Ok(md)
}

/// Exports a deterministic, multi-page PDF 1.4 Build & Service Sheet for `vehicle_id`
/// evaluated against today's local calendar date.
pub fn export_vehicle_pdf(db: &Database, vehicle_id: i64) -> Result<Vec<u8>> {
    let reference_date = today_iso_date();
    export_vehicle_pdf_as_of(db, vehicle_id, &reference_date)
}

/// Exports a deterministic, multi-page PDF 1.4 Build & Service Sheet for `vehicle_id`
/// evaluated against an explicit `YYYY-MM-DD` `as_of_date`.
pub fn export_vehicle_pdf_as_of(
    db: &Database,
    vehicle_id: i64,
    as_of_date: &str,
) -> Result<Vec<u8>> {
    let dossier = collect_vehicle_dossier(db, vehicle_id, as_of_date)?;
    let vehicle = &dossier.vehicle;
    let title = format_vehicle_title(vehicle);

    let mut pdf = PdfBuilder::new(format!("{title} - Build & Service Sheet"));
    pdf.draw_title_banner(
        &format!("Vehicle Build & Service Sheet: {title}"),
        &format!("Vehicle #{} | As of {as_of_date}", vehicle.id),
    );

    // -------------------------------------------------------------------------
    // Vehicle Overview
    // -------------------------------------------------------------------------
    pdf.draw_section_header("Vehicle Overview");
    let year_display = match vehicle.year {
        Some(year) => year.to_string(),
        None => "N/A (Equipment)".to_owned(),
    };
    pdf.draw_kv_line(
        "Year / Make / Model:",
        &format!("{year_display} {} {}", vehicle.make, vehicle.model),
    );
    if let Some(plate) = non_empty_opt(vehicle.license_plate.as_deref()) {
        pdf.draw_kv_line("License Plate:", plate);
    }
    if let Some(vin) = non_empty_opt(vehicle.vin.as_deref()) {
        pdf.draw_kv_line("VIN / Serial:", vin);
    }
    let odom_display = dossier
        .current_odometer
        .map(format_odometer)
        .unwrap_or_else(|| "Not recorded".to_owned());
    pdf.draw_kv_line("Latest Odometer:", &odom_display);
    pdf.draw_kv_line("Evaluation Date:", as_of_date);
    if let Some(notes) = non_empty_opt(vehicle.notes.as_deref()) {
        pdf.draw_kv_line("Notes:", &escape_inline(notes));
    }
    pdf.add_vertical_gap(8);

    // -------------------------------------------------------------------------
    // Fuel Economy Summary
    // -------------------------------------------------------------------------
    pdf.draw_section_header("Fuel Economy Summary");
    let stats = &dossier.fuel_stats;
    let econ_display = stats
        .overall_economy_hundredths
        .map(|e| format!("{} MPG", format_hundredths(e)))
        .unwrap_or_else(|| "Not enough full-tank data".to_owned());
    pdf.draw_kv_line("Logged Fill-Ups:", &stats.entry_count.to_string());
    pdf.draw_kv_line("Overall Economy:", &econ_display);
    pdf.draw_kv_line(
        "Tracked Distance:",
        &format_odometer(stats.tracked_distance),
    );
    pdf.draw_kv_line(
        "Tracked Fuel:",
        &format!("{} gal", format_milliunits(stats.tracked_fuel_milliunits)),
    );
    pdf.draw_kv_line(
        "Total Fuel Logged:",
        &format!("{} gal", format_milliunits(stats.total_fuel_milliunits)),
    );
    pdf.draw_kv_line("Total Fuel Spend:", &format_cents(stats.total_cost_cents));
    pdf.add_vertical_gap(8);

    // -------------------------------------------------------------------------
    // Maintenance Schedule & Due Status
    // -------------------------------------------------------------------------
    pdf.draw_section_header("Maintenance Schedule & Due Status");
    if dossier.evaluations.is_empty() {
        pdf.draw_note_line("No maintenance rules configured.");
    } else {
        let headers = [
            PdfCol {
                label: "Rule",
                x: 50,
                max_chars: 22,
            },
            PdfCol {
                label: "Status",
                x: 168,
                max_chars: 10,
            },
            PdfCol {
                label: "Interval",
                x: 222,
                max_chars: 18,
            },
            PdfCol {
                label: "Last Completed",
                x: 314,
                max_chars: 18,
            },
            PdfCol {
                label: "Due / Remaining",
                x: 408,
                max_chars: 28,
            },
        ];
        pdf.draw_table_header(&headers);
        for eval in &dossier.evaluations {
            let interval = format_rule_interval(&eval.rule);
            let last_done = format_rule_last_completed(&eval.rule);
            let due_target = format_eval_due_target(eval);
            let remaining = format_eval_remaining(eval);
            let due_summary = format!("{due_target} ({remaining})");
            let status_label = format_due_status(eval.status);
            let cells = [
                eval.rule.name.as_str(),
                status_label,
                interval.as_str(),
                last_done.as_str(),
                due_summary.as_str(),
            ];
            pdf.draw_table_row(&headers, &cells);
        }
    }
    pdf.add_vertical_gap(8);

    // -------------------------------------------------------------------------
    // Chronological Service History
    // -------------------------------------------------------------------------
    pdf.draw_section_header("Service History");
    let service_count = dossier
        .service_records
        .iter()
        .filter(|r| r.kind == ServiceKind::Service)
        .count();
    let repair_count = dossier
        .service_records
        .iter()
        .filter(|r| r.kind == ServiceKind::Repair)
        .count();
    let service_spend = dossier
        .service_records
        .iter()
        .filter(|r| r.kind == ServiceKind::Service)
        .fold(0_i64, |acc, r| acc.saturating_add(r.cost_cents));
    let repair_spend = dossier
        .service_records
        .iter()
        .filter(|r| r.kind == ServiceKind::Repair)
        .fold(0_i64, |acc, r| acc.saturating_add(r.cost_cents));
    let total_service_spend = service_spend.saturating_add(repair_spend);
    pdf.draw_kv_line(
        "Summary:",
        &format!(
            "{} Service ({}) | {} Repair ({}) | Combined: {}",
            service_count,
            format_cents(service_spend),
            repair_count,
            format_cents(repair_spend),
            format_cents(total_service_spend)
        ),
    );
    if dossier.service_records.is_empty() {
        pdf.draw_note_line("No service records logged.");
    } else {
        pdf.add_vertical_gap(4);
        let headers = [
            PdfCol {
                label: "Date",
                x: 50,
                max_chars: 11,
            },
            PdfCol {
                label: "Type",
                x: 108,
                max_chars: 8,
            },
            PdfCol {
                label: "Odometer",
                x: 152,
                max_chars: 11,
            },
            PdfCol {
                label: "Category",
                x: 212,
                max_chars: 12,
            },
            PdfCol {
                label: "Description & Notes",
                x: 274,
                max_chars: 36,
            },
            PdfCol {
                label: "Cost",
                x: 492,
                max_chars: 14,
            },
        ];
        pdf.draw_table_header(&headers);
        for record in &dossier.service_records {
            let kind_str = match record.kind {
                ServiceKind::Service => "Service",
                ServiceKind::Repair => "Repair",
            };
            let odom_str = format_odometer(record.odometer);
            let cat_str = non_empty_opt(record.category.as_deref()).unwrap_or("-");
            let desc_notes = match non_empty_opt(record.notes.as_deref()) {
                Some(notes) => format!("{} - {}", record.description, escape_inline(notes)),
                None => record.description.clone(),
            };
            let cost_str = format_cents(record.cost_cents);
            let cells = [
                record.date.as_str(),
                kind_str,
                odom_str.as_str(),
                cat_str,
                desc_notes.as_str(),
                cost_str.as_str(),
            ];
            pdf.draw_table_row(&headers, &cells);
        }
    }
    pdf.add_vertical_gap(8);

    // -------------------------------------------------------------------------
    // Modifications & Build Log
    // -------------------------------------------------------------------------
    pdf.draw_section_header("Modifications & Build Log");
    pdf.draw_kv_line(
        "Build Summary:",
        &format!(
            "{} modification(s) | Total Build Spend: {}",
            dossier.build_summary.mod_count,
            format_cents(dossier.build_summary.total_cost_cents)
        ),
    );
    if !dossier.build_summary.by_category.is_empty() {
        pdf.add_vertical_gap(4);
        let cat_headers = [
            PdfCol {
                label: "Category",
                x: 50,
                max_chars: 28,
            },
            PdfCol {
                label: "Mod Count",
                x: 240,
                max_chars: 12,
            },
            PdfCol {
                label: "Category Spend",
                x: 340,
                max_chars: 20,
            },
        ];
        pdf.draw_table_header(&cat_headers);
        for cat in &dossier.build_summary.by_category {
            let count_str = cat.mod_count.to_string();
            let spend_str = format_cents(cat.total_cost_cents);
            let cells = [
                cat.category.as_str(),
                count_str.as_str(),
                spend_str.as_str(),
            ];
            pdf.draw_table_row(&cat_headers, &cells);
        }
    }

    if dossier.modifications.is_empty() {
        pdf.draw_note_line("No modifications recorded.");
    } else {
        pdf.add_vertical_gap(6);
        let mod_headers = [
            PdfCol {
                label: "Install Date",
                x: 50,
                max_chars: 11,
            },
            PdfCol {
                label: "Category",
                x: 110,
                max_chars: 13,
            },
            PdfCol {
                label: "Part & Brand",
                x: 180,
                max_chars: 32,
            },
            PdfCol {
                label: "Odometer",
                x: 358,
                max_chars: 12,
            },
            PdfCol {
                label: "Cost",
                x: 422,
                max_chars: 12,
            },
            PdfCol {
                label: "Notes",
                x: 486,
                max_chars: 16,
            },
        ];
        pdf.draw_table_header(&mod_headers);
        for m in &dossier.modifications {
            let part_display = match non_empty_opt(m.brand.as_deref()) {
                Some(brand) => format!("{} ({brand})", m.part_name),
                None => m.part_name.clone(),
            };
            let odom_str = m
                .install_odometer
                .map(format_odometer)
                .unwrap_or_else(|| "-".to_owned());
            let cost_str = format_cents(m.cost_cents);
            let notes_str = non_empty_opt(m.notes.as_deref())
                .map(escape_inline)
                .unwrap_or_else(|| "-".to_owned());
            let cells = [
                m.install_date.as_str(),
                m.category.as_str(),
                part_display.as_str(),
                odom_str.as_str(),
                cost_str.as_str(),
                notes_str.as_str(),
            ];
            pdf.draw_table_row(&mod_headers, &cells);
        }
    }

    pdf.finish_and_serialize()
}

// -----------------------------------------------------------------------------
// Zero-Dependency Integer PDF 1.4 Engine
// -----------------------------------------------------------------------------

const PDF_MARGIN_LEFT: i64 = 48;
const PDF_CONTENT_WIDTH: i64 = 516;
const PDF_TOP_Y: i64 = 748;
const PDF_BOTTOM_Y: i64 = 58;
const PDF_FOOTER_RULE_Y: i64 = 44;
const PDF_FOOTER_TEXT_Y: i64 = 32;

#[derive(Clone, Copy)]
struct PdfCol<'a> {
    label: &'a str,
    x: i64,
    max_chars: usize,
}

struct PdfBuilder {
    header_subtitle: String,
    pages: Vec<String>,
    current: String,
    cursor_y: i64,
}

impl PdfBuilder {
    fn new(header_subtitle: String) -> Self {
        Self {
            header_subtitle,
            pages: Vec::new(),
            current: String::new(),
            cursor_y: PDF_TOP_Y,
        }
    }

    fn start_new_page(&mut self) {
        let finished = std::mem::take(&mut self.current);
        self.pages.push(finished);
        self.cursor_y = PDF_TOP_Y;

        let escaped =
            pdf_escape_literal(&format!("OpenDiff | {} (continued)", self.header_subtitle));
        let _ = writeln!(
            self.current,
            "0.45 g\nBT /F2 8 Tf {PDF_MARGIN_LEFT} {} Td ({escaped}) Tj ET\n0 g",
            self.cursor_y
        );
        let rule_y = self.cursor_y - 6;
        let _ = writeln!(
            self.current,
            "0.82 G\n0.5 w\n{PDF_MARGIN_LEFT} {rule_y} m {} {rule_y} l S\n0 G",
            PDF_MARGIN_LEFT + PDF_CONTENT_WIDTH
        );
        self.cursor_y -= 20;
    }

    fn ensure_space(&mut self, needed_height: i64) -> bool {
        if self.cursor_y - needed_height < PDF_BOTTOM_Y {
            self.start_new_page();
            true
        } else {
            false
        }
    }

    fn add_vertical_gap(&mut self, gap: i64) {
        self.cursor_y = self.cursor_y.saturating_sub(gap);
    }

    fn draw_title_banner(&mut self, title: &str, subtitle: &str) {
        let banner_y = 706;
        let banner_h = 46;
        let _ = writeln!(
            self.current,
            "0.13 0.17 0.24 rg\n{PDF_MARGIN_LEFT} {banner_y} {PDF_CONTENT_WIDTH} {banner_h} re f\n1 1 1 rg"
        );
        let title_lines = wrap_text_ascii(title, 62);
        let primary_title = title_lines.first().map(String::as_str).unwrap_or(title);
        let escaped_title = pdf_escape_literal(primary_title);
        let escaped_sub = pdf_escape_literal(subtitle);
        let _ = writeln!(
            self.current,
            "BT /F2 14 Tf 58 732 Td ({escaped_title}) Tj ET"
        );
        let _ = writeln!(
            self.current,
            "BT /F1 9 Tf 58 716 Td ({escaped_sub}) Tj ET\n0 g"
        );
        self.cursor_y = 688;
    }

    fn draw_section_header(&mut self, title: &str) {
        self.ensure_space(40);
        let bar_y = self.cursor_y - 4;
        let escaped = pdf_escape_literal(title);
        let _ = writeln!(
            self.current,
            "0.93 g\n{PDF_MARGIN_LEFT} {bar_y} {PDF_CONTENT_WIDTH} 16 re f\n0 g"
        );
        let _ = writeln!(
            self.current,
            "BT /F2 10 Tf 54 {} Td ({escaped}) Tj ET",
            self.cursor_y
        );
        self.cursor_y -= 20;
    }

    fn draw_kv_line(&mut self, label: &str, value: &str) {
        let lines = wrap_text_ascii(value, 66);
        let line_count = i64::try_from(lines.len().max(1)).unwrap_or(1);
        self.ensure_space(line_count * 13 + 2);

        let escaped_label = pdf_escape_literal(label);
        let _ = writeln!(
            self.current,
            "BT /F2 9 Tf 52 {} Td ({escaped_label}) Tj ET",
            self.cursor_y
        );

        for (idx, line) in lines.iter().enumerate() {
            let escaped_val = pdf_escape_literal(line);
            let y = self.cursor_y - i64::try_from(idx).unwrap_or(0) * 13;
            let _ = writeln!(self.current, "BT /F1 9 Tf 178 {y} Td ({escaped_val}) Tj ET");
        }
        self.cursor_y -= line_count * 13;
    }

    fn draw_note_line(&mut self, text: &str) {
        let lines = wrap_text_ascii(text, 88);
        let line_count = i64::try_from(lines.len().max(1)).unwrap_or(1);
        self.ensure_space(line_count * 12 + 2);
        for (idx, line) in lines.iter().enumerate() {
            let escaped = pdf_escape_literal(line);
            let y = self.cursor_y - i64::try_from(idx).unwrap_or(0) * 12;
            let _ = writeln!(
                self.current,
                "0.35 g\nBT /F1 9 Tf 52 {y} Td ({escaped}) Tj ET\n0 g"
            );
        }
        self.cursor_y -= line_count * 12;
    }

    fn draw_table_header(&mut self, cols: &[PdfCol<'_>]) {
        self.ensure_space(32);
        self.emit_table_header_unchecked(cols);
    }

    fn emit_table_header_unchecked(&mut self, cols: &[PdfCol<'_>]) {
        for col in cols {
            let escaped = pdf_escape_literal(col.label);
            let _ = writeln!(
                self.current,
                "BT /F2 8 Tf {} {} Td ({escaped}) Tj ET",
                col.x, self.cursor_y
            );
        }
        let rule_y = self.cursor_y - 4;
        let _ = writeln!(
            self.current,
            "0.68 G\n0.6 w\n{PDF_MARGIN_LEFT} {rule_y} m {} {rule_y} l S\n0 G",
            PDF_MARGIN_LEFT + PDF_CONTENT_WIDTH
        );
        self.cursor_y -= 14;
    }

    fn draw_table_row(&mut self, cols: &[PdfCol<'_>], values: &[&str]) {
        let mut wrapped_cols: Vec<Vec<String>> = Vec::with_capacity(cols.len());
        let mut max_lines: usize = 1;
        for (col, val) in cols.iter().zip(values.iter()) {
            let wrapped = wrap_text_ascii(val, col.max_chars);
            max_lines = max_lines.max(wrapped.len());
            wrapped_cols.push(wrapped);
        }

        let line_count = i64::try_from(max_lines).unwrap_or(1);
        let row_height = line_count * 11 + 5;
        if self.ensure_space(row_height) {
            self.emit_table_header_unchecked(cols);
        }

        for (col, wrapped) in cols.iter().zip(wrapped_cols.iter()) {
            for (line_idx, line) in wrapped.iter().enumerate() {
                let y = self.cursor_y - i64::try_from(line_idx).unwrap_or(0) * 11;
                let escaped = pdf_escape_literal(line);
                let _ = writeln!(
                    self.current,
                    "BT /F1 8 Tf {} {y} Td ({escaped}) Tj ET",
                    col.x
                );
            }
        }

        let rule_y = self.cursor_y - (line_count - 1) * 11 - 4;
        let _ = writeln!(
            self.current,
            "0.88 G\n0.4 w\n{PDF_MARGIN_LEFT} {rule_y} m {} {rule_y} l S\n0 G",
            PDF_MARGIN_LEFT + PDF_CONTENT_WIDTH
        );
        self.cursor_y -= row_height;
    }

    fn finish_and_serialize(mut self) -> Result<Vec<u8>> {
        if !self.current.is_empty() || self.pages.is_empty() {
            let final_page = std::mem::take(&mut self.current);
            self.pages.push(final_page);
        }

        let total_pages = self.pages.len();
        for (idx, stream) in self.pages.iter_mut().enumerate() {
            let page_label = format!("Page {} of {total_pages}", idx + 1);
            let _ = writeln!(
                stream,
                "0.78 G\n0.5 w\n{PDF_MARGIN_LEFT} {PDF_FOOTER_RULE_Y} m {} {PDF_FOOTER_RULE_Y} l S\n0 G",
                PDF_MARGIN_LEFT + PDF_CONTENT_WIDTH
            );
            let _ = writeln!(
                stream,
                "0.45 g\nBT /F1 8 Tf {PDF_MARGIN_LEFT} {PDF_FOOTER_TEXT_Y} Td (Generated by OpenDiff \\(Deterministic Integer Engine\\)) Tj ET"
            );
            let _ = writeln!(
                stream,
                "BT /F1 8 Tf 504 {PDF_FOOTER_TEXT_Y} Td ({}) Tj ET\n0 g",
                pdf_escape_literal(&page_label)
            );
        }

        serialize_pdf_document(&self.pages)
    }
}

fn serialize_pdf_document(page_streams: &[String]) -> Result<Vec<u8>> {
    // Object layout:
    // 1: Catalog
    // 2: Pages
    // 3: Font Helvetica (/F1)
    // 4: Font Helvetica-Bold (/F2)
    // 5 + 2*i: Page i
    // 6 + 2*i: Content stream i
    let page_count = page_streams.len();
    let total_objects = 4usize
        .checked_add(
            page_count
                .checked_mul(2)
                .ok_or_else(|| OpenDiffError::Validation {
                    field: "pdf_pages",
                    message: "page count overflow".to_owned(),
                })?,
        )
        .ok_or_else(|| OpenDiffError::Validation {
            field: "pdf_objects",
            message: "object count overflow".to_owned(),
        })?;

    let mut out = Vec::new();
    out.extend_from_slice(b"%PDF-1.4\n");

    let mut offsets: Vec<usize> = vec![0; total_objects];

    // 1: Catalog
    offsets[0] = out.len();
    out.extend_from_slice(b"1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n");

    // 2: Pages root
    offsets[1] = out.len();
    let mut kids = String::new();
    for idx in 0..page_count {
        if idx > 0 {
            kids.push(' ');
        }
        let page_obj_id = 5 + idx * 2;
        let _ = write!(kids, "{page_obj_id} 0 R");
    }
    let pages_obj =
        format!("2 0 obj\n<< /Type /Pages /Kids [{kids}] /Count {page_count} >>\nendobj\n");
    out.extend_from_slice(pages_obj.as_bytes());

    // 3: Helvetica
    offsets[2] = out.len();
    out.extend_from_slice(
        b"3 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>\nendobj\n",
    );

    // 4: Helvetica-Bold
    offsets[3] = out.len();
    out.extend_from_slice(
        b"4 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>\nendobj\n",
    );

    // Pages and Content Streams
    for (idx, stream) in page_streams.iter().enumerate() {
        let page_obj_id = 5 + idx * 2;
        let content_obj_id = page_obj_id + 1;

        offsets[page_obj_id - 1] = out.len();
        let page_obj = format!(
            "{page_obj_id} 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {PDF_PAGE_WIDTH} {PDF_PAGE_HEIGHT}] /Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> /Contents {content_obj_id} 0 R >>\nendobj\n",
            PDF_PAGE_WIDTH = 612,
            PDF_PAGE_HEIGHT = 792,
        );
        out.extend_from_slice(page_obj.as_bytes());

        offsets[content_obj_id - 1] = out.len();
        let stream_bytes = stream.as_bytes();
        let header = format!(
            "{content_obj_id} 0 obj\n<< /Length {} >>\nstream\n",
            stream_bytes.len()
        );
        out.extend_from_slice(header.as_bytes());
        out.extend_from_slice(stream_bytes);
        if !stream_bytes.ends_with(b"\n") {
            out.push(b'\n');
        }
        out.extend_from_slice(b"endstream\nendobj\n");
    }

    let xref_offset = out.len();
    let xref_header = format!("xref\n0 {}\n0000000000 65535 f \n", total_objects + 1);
    out.extend_from_slice(xref_header.as_bytes());
    for offset in &offsets {
        let entry = format!("{offset:010} 00000 n \n");
        out.extend_from_slice(entry.as_bytes());
    }

    let trailer = format!(
        "trailer\n<< /Size {} /Root 1 0 R >>\nstartxref\n{xref_offset}\n%%EOF\n",
        total_objects + 1
    );
    out.extend_from_slice(trailer.as_bytes());

    Ok(out)
}

fn sanitize_pdf_ascii(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    for ch in raw.chars() {
        match ch {
            '\r' | '\n' | '\t' => out.push(' '),
            '—' => out.push_str("--"),
            '–' => out.push('-'),
            '“' | '”' => out.push('"'),
            '‘' | '’' => out.push('\''),
            '•' => out.push('*'),
            '°' => out.push_str(" deg"),
            '±' => out.push_str("+/-"),
            c if c.is_ascii() && (0x20..=0x7E).contains(&(c as u32)) => out.push(c),
            _ => out.push('?'),
        }
    }
    out.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn wrap_text_ascii(raw: &str, max_chars: usize) -> Vec<String> {
    let clean = sanitize_pdf_ascii(raw);
    if clean.is_empty() {
        return vec![String::new()];
    }
    let limit = max_chars.max(4);
    let mut lines = Vec::new();
    let mut current = String::new();

    for word in clean.split_whitespace() {
        if word.len() > limit {
            if !current.is_empty() {
                lines.push(std::mem::take(&mut current));
            }
            let mut idx = 0;
            while idx < word.len() {
                let end = (idx + limit).min(word.len());
                lines.push(word[idx..end].to_owned());
                idx = end;
            }
        } else if current.is_empty() {
            current.push_str(word);
        } else if current.len() + 1 + word.len() <= limit {
            current.push(' ');
            current.push_str(word);
        } else {
            lines.push(std::mem::take(&mut current));
            current.push_str(word);
        }
    }

    if !current.is_empty() {
        lines.push(current);
    }
    if lines.is_empty() {
        lines.push(String::new());
    }
    lines
}

fn pdf_escape_literal(raw: &str) -> String {
    let clean = sanitize_pdf_ascii(raw);
    let mut escaped = String::with_capacity(clean.len() + 8);
    for ch in clean.chars() {
        match ch {
            '\\' => escaped.push_str("\\\\"),
            '(' => escaped.push_str("\\("),
            ')' => escaped.push_str("\\)"),
            c => escaped.push(c),
        }
    }
    escaped
}

fn non_empty_opt(value: Option<&str>) -> Option<&str> {
    value.map(str::trim).filter(|s| !s.is_empty())
}

fn format_vehicle_title(v: &Vehicle) -> String {
    match v.year {
        Some(year) => format!("{year} {} {}", v.make, v.model),
        None => format!("{} {}", v.make, v.model),
    }
}

fn format_due_status(status: DueStatus) -> &'static str {
    match status {
        DueStatus::Ok => "OK",
        DueStatus::DueSoon => "Due Soon",
        DueStatus::Overdue => "Overdue",
        DueStatus::Unknown => "Unknown",
    }
}

fn format_rule_interval(rule: &MaintenanceRule) -> String {
    let mut parts = Vec::new();
    if let Some(odom) = rule.interval_odometer {
        parts.push(format_odometer(odom));
    }
    if let (Some(val), Some(unit)) = (rule.calendar_interval_value, rule.calendar_interval_unit) {
        let unit_label = match (val, unit) {
            (1, crate::models::CalendarIntervalUnit::Days) => "Daily".to_owned(),
            (1, crate::models::CalendarIntervalUnit::Weeks) => "Weekly".to_owned(),
            (1, crate::models::CalendarIntervalUnit::Months) => "Monthly".to_owned(),
            (1, crate::models::CalendarIntervalUnit::Years) => "Yearly".to_owned(),
            (n, crate::models::CalendarIntervalUnit::Days) => format!("Every {n} days"),
            (n, crate::models::CalendarIntervalUnit::Weeks) => format!("Every {n} weeks"),
            (n, crate::models::CalendarIntervalUnit::Months) => format!("Every {n} months"),
            (n, crate::models::CalendarIntervalUnit::Years) => format!("Every {n} years"),
        };
        parts.push(unit_label);
    } else if let Some(days) = rule.interval_days {
        parts.push(format!("{days} days"));
    }
    if parts.is_empty() {
        "-".to_owned()
    } else {
        parts.join(" / ")
    }
}

fn format_rule_last_completed(rule: &MaintenanceRule) -> String {
    let mut parts = Vec::new();
    if let Some(date) = non_empty_opt(rule.last_completed_date.as_deref()) {
        parts.push(date.to_owned());
    }
    if let Some(odom) = rule.last_completed_odometer {
        parts.push(format_odometer(odom));
    }
    if parts.is_empty() {
        "Never".to_owned()
    } else {
        parts.join(" @ ")
    }
}

fn format_eval_due_target(eval: &MaintenanceEvaluation) -> String {
    let mut parts = Vec::new();
    if let Some(due_odom) = eval.due_odometer {
        parts.push(format_odometer(due_odom));
    }
    if let Some(due_date) = &eval.due_date {
        parts.push(due_date.clone());
    }
    if parts.is_empty() {
        "-".to_owned()
    } else {
        parts.join(" / ")
    }
}

fn format_eval_remaining(eval: &MaintenanceEvaluation) -> String {
    let mut parts = Vec::new();
    if let Some(rem_odom) = eval.odometer_remaining {
        if rem_odom < 0 {
            parts.push(format!(
                "-{} (overdue)",
                format_odometer(rem_odom.saturating_neg())
            ));
        } else {
            parts.push(format_odometer(rem_odom));
        }
    }
    if let Some(rem_days) = eval.days_remaining {
        if rem_days < 0 {
            parts.push(format!("-{} days (overdue)", rem_days.unsigned_abs()));
        } else {
            parts.push(format!("{rem_days} days"));
        }
    }
    if parts.is_empty() {
        "-".to_owned()
    } else {
        parts.join(" / ")
    }
}

fn format_grouped_u64(value: u64) -> String {
    let raw = value.to_string();
    let bytes = raw.as_bytes();
    let mut out = String::with_capacity(bytes.len() + (bytes.len() / 3));
    for (idx, &ch) in bytes.iter().enumerate() {
        if idx > 0 && (bytes.len() - idx).is_multiple_of(3) {
            out.push(',');
        }
        out.push(ch as char);
    }
    out
}

fn format_cents(cents: i64) -> String {
    let sign = if cents < 0 { "-" } else { "" };
    let abs = cents.unsigned_abs();
    let whole = format_grouped_u64(abs / 100);
    let frac = abs % 100;
    format!("{sign}${whole}.{frac:02}")
}

fn format_plain_dollars(cents: i64) -> String {
    let sign = if cents < 0 { "-" } else { "" };
    let abs = cents.unsigned_abs();
    format!("{sign}{}.{:02}", abs / 100, abs % 100)
}

fn format_odometer(odom: i64) -> String {
    let sign = if odom < 0 { "-" } else { "" };
    let grouped = format_grouped_u64(odom.unsigned_abs());
    format!("{sign}{grouped} mi")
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

fn escape_inline(raw: &str) -> String {
    raw.replace(['\r', '\n'], " ").trim().to_owned()
}

fn escape_table_cell(raw: &str) -> String {
    raw.replace(['\r', '\n'], " ")
        .replace('|', "\\|")
        .trim()
        .to_owned()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::error::OpenDiffError;
    use crate::models::{
        CountdownDisplay, DEFAULT_VEHICLE_COLOR_HEX, DEFAULT_VEHICLE_ICON, NewFuelEntry,
        NewMaintenanceRule, NewModification, NewOdometerEntry, NewServiceRecord, NewVehicle,
        ServiceKind,
    };

    fn assert_valid_pdf_structure(pdf: &[u8]) {
        assert!(pdf.starts_with(b"%PDF-1.4\n"), "missing %PDF-1.4 header");
        assert!(pdf.ends_with(b"%%EOF\n"), "missing %%EOF trailer");

        let text = String::from_utf8_lossy(pdf);
        let startxref_pos = text.rfind("startxref\n").expect("startxref present");
        let after_startxref = &text[startxref_pos + "startxref\n".len()..];
        let xref_offset_str = after_startxref
            .lines()
            .next()
            .expect("xref offset line")
            .trim();
        let xref_offset: usize = xref_offset_str.parse().expect("numeric xref offset");
        assert!(
            pdf[xref_offset..].starts_with(b"xref\n"),
            "startxref does not point to xref table"
        );

        let xref_section = &text[xref_offset..startxref_pos];
        let mut lines = xref_section.lines();
        assert_eq!(lines.next(), Some("xref"));
        let count_line = lines.next().expect("xref range line");
        let total_entries: usize = count_line
            .split_whitespace()
            .nth(1)
            .expect("entry count")
            .parse()
            .expect("numeric count");
        assert!(total_entries >= 7);

        let free_line = lines.next().expect("obj 0 free entry");
        assert_eq!(free_line, "0000000000 65535 f ");

        for obj_id in 1..total_entries {
            let entry_line = lines.next().expect("xref object entry");
            let offset_part = entry_line.split_whitespace().next().expect("offset digits");
            let obj_offset: usize = offset_part.parse().expect("valid offset");
            let expected_prefix = format!("{obj_id} 0 obj\n");
            assert!(
                pdf[obj_offset..].starts_with(expected_prefix.as_bytes()),
                "xref offset for object {obj_id} ({obj_offset}) does not point to '{expected_prefix}'"
            );
        }
    }

    #[test]
    fn export_rejects_missing_vehicle_with_not_found() {
        let db = Database::open_in_memory().expect("open in memory");

        let md_err = export_vehicle_markdown(&db, 999).expect_err("missing vehicle md");
        assert!(matches!(
            md_err,
            OpenDiffError::NotFound {
                entity: "Vehicle",
                id: 999
            }
        ));

        let json_err = export_vehicle_json(&db, 999).expect_err("missing vehicle json");
        assert!(matches!(
            json_err,
            OpenDiffError::NotFound {
                entity: "Vehicle",
                id: 999
            }
        ));

        let pdf_err = export_vehicle_pdf(&db, 999).expect_err("missing vehicle pdf");
        assert!(matches!(
            pdf_err,
            OpenDiffError::NotFound {
                entity: "Vehicle",
                id: 999
            }
        ));

        let car = db
            .create_vehicle(&NewVehicle {
                year: Some(2020),
                make: "Subaru".to_owned(),
                model: "Outback".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: DEFAULT_VEHICLE_ICON.to_owned(),
                color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
            })
            .expect("create vehicle");
        let bad_date = export_vehicle_pdf_as_of(&db, car.id, "03/15/2026")
            .expect_err("invalid as_of_date should fail");
        assert!(matches!(bad_date, OpenDiffError::InvalidDate { .. }));
    }

    #[test]
    fn export_empty_vehicle_produces_clean_markdown_and_valid_json() {
        let db = Database::open_in_memory().expect("open in memory");
        let equipment = db
            .create_vehicle(&NewVehicle {
                year: None,
                make: "Honda".to_owned(),
                model: "HRX217".to_owned(),
                license_plate: None,
                vin: None,
                notes: Some("Lawn mower".to_owned()),
                icon: "push_mower".to_owned(),
                color_hex: "#DC2626".to_owned(),
            })
            .expect("create equipment");

        let md = export_vehicle_markdown_as_of(&db, equipment.id, "2026-04-01").expect("export md");
        assert!(md.contains("# Vehicle Build & Service Sheet: Honda HRX217"));
        assert!(md.contains("- **Year:** N/A (Equipment)"));
        assert!(md.contains("- **Latest Odometer:** Not recorded"));
        assert!(md.contains("- **Overall Economy:** Not enough full-tank data"));
        assert!(md.contains("_No maintenance rules configured._"));
        assert!(md.contains("_No service records logged._"));
        assert!(md.contains("- **Total Build Spend:** $0.00"));
        assert!(md.contains("_No modifications recorded._"));

        let json_str = export_vehicle_json(&db, equipment.id).expect("export json");
        let bundle: VehicleExportBundle =
            serde_json::from_str(&json_str).expect("deserialize empty bundle");
        assert_eq!(bundle.schema_version, db.schema_version().expect("version"));
        assert_eq!(bundle.vehicle, equipment);
        assert_eq!(bundle.current_odometer, None);
        assert!(bundle.service_records.is_empty());
        assert!(bundle.odometer_entries.is_empty());
        assert!(bundle.fuel_entries.is_empty());
        assert!(bundle.maintenance_rules.is_empty());
        assert!(bundle.modifications.is_empty());
        assert_eq!(bundle.build_cost_summary.total_cost_cents, 0);
        assert_eq!(bundle.build_cost_summary.mod_count, 0);

        let pdf = export_vehicle_pdf_as_of(&db, equipment.id, "2026-04-01").expect("export pdf");
        assert_valid_pdf_structure(&pdf);
        let pdf_text = String::from_utf8_lossy(&pdf);
        assert!(pdf_text.contains("Honda HRX217"));
        assert!(pdf_text.contains("Page 1 of 1"));
    }

    #[test]
    fn export_populated_vehicle_includes_chronological_history_rollups_and_roundtrip_json() {
        let db = Database::open_in_memory().expect("open in memory");
        let car = db
            .create_vehicle(&NewVehicle {
                year: Some(2022),
                make: "Subaru".to_owned(),
                model: "WRX".to_owned(),
                license_plate: Some("WRX-22".to_owned()),
                vin: Some("JF1VBAB64N0000001".to_owned()),
                notes: Some("Daily & canyon\nbuild (Stage 1) \\ track".to_owned()),
                icon: DEFAULT_VEHICLE_ICON.to_owned(),
                color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
            })
            .expect("create vehicle");

        // Insert service & repair records out of chronological order to test ascending sort.
        db.create_service_record(&NewServiceRecord {
            vehicle_id: car.id,
            date: "2026-03-10".to_owned(),
            odometer: 19_200,
            description: "Brake Fluid | Motul RBF600 (DOT4)".to_owned(),
            cost_cents: 12_550,
            category: Some("Brakes".to_owned()),
            notes: Some("Flushed\\all 4 corners".to_owned()),
            kind: ServiceKind::Repair,
        })
        .expect("repair 2");
        db.create_service_record(&NewServiceRecord {
            vehicle_id: car.id,
            date: "2026-01-05".to_owned(),
            odometer: 18_000,
            description: "Synthetic Oil & Filter".to_owned(),
            cost_cents: 8_995,
            category: Some("Maintenance".to_owned()),
            notes: None,
            kind: ServiceKind::Service,
        })
        .expect("service 1");

        db.create_odometer_entry(&NewOdometerEntry {
            vehicle_id: car.id,
            date: "2026-03-25".to_owned(),
            odometer: 19_650,
            notes: Some("Before dyno".to_owned()),
        })
        .expect("odom");

        // Two full fill-ups: 300 miles / 10.000 gal = 30.00 MPG
        db.create_fuel_entry(&NewFuelEntry {
            vehicle_id: car.id,
            date: "2026-02-01".to_owned(),
            odometer: Some(18_500),
            fuel_milliunits: 12_500,
            cost_cents: 5_000,
            is_full_tank: true,
            missed_fill_up: false,
            notes: None,
        })
        .expect("fuel 1");
        db.create_fuel_entry(&NewFuelEntry {
            vehicle_id: car.id,
            date: "2026-02-15".to_owned(),
            odometer: Some(18_800),
            fuel_milliunits: 10_000,
            cost_cents: 4_120,
            is_full_tank: true,
            missed_fill_up: false,
            notes: None,
        })
        .expect("fuel 2");

        db.create_maintenance_rule(&NewMaintenanceRule {
            vehicle_id: car.id,
            name: "Engine Oil Change".to_owned(),
            interval_odometer: Some(3_000),
            interval_days: Some(180),
            last_completed_date: Some("2026-01-05".to_owned()),
            last_completed_odometer: Some(18_000),
            notes: None,
            notifications_enabled: true,
            countdown_display: CountdownDisplay::Both,
            calendar_interval_value: None,
            calendar_interval_unit: None,
            calendar_anchor_date: None,
            reminder_lead_days: None,
        })
        .expect("rule");

        // Modifications across multiple categories, inserted out of chronological order
        db.create_modification(&NewModification {
            vehicle_id: car.id,
            part_name: "22mm Rear Sway Bar".to_owned(),
            brand: Some("Whiteline".to_owned()),
            category: "Suspension".to_owned(),
            install_date: "2026-03-15".to_owned(),
            install_odometer: Some(19_300),
            cost_cents: 28_500,
            notes: None,
            maintenance_rule_id: None,
        })
        .expect("mod swaybar");
        db.create_modification(&NewModification {
            vehicle_id: car.id,
            part_name: "GTWORX Bilstein Cup Kit".to_owned(),
            brand: Some("Racecomp Engineering".to_owned()),
            category: "Suspension".to_owned(),
            install_date: "2026-02-10".to_owned(),
            install_odometer: Some(18_600),
            cost_cents: 145_000,
            notes: Some("Aligned -1.8 deg".to_owned()),
            maintenance_rule_id: None,
        })
        .expect("mod coilovers");
        db.create_modification(&NewModification {
            vehicle_id: car.id,
            part_name: "StealthBox Intake".to_owned(),
            brand: Some("GrimmSpeed".to_owned()),
            category: "Engine".to_owned(),
            install_date: "2026-01-20".to_owned(),
            install_odometer: Some(18_200),
            cost_cents: 37_900,
            notes: None,
            maintenance_rule_id: None,
        })
        .expect("mod intake");

        let md = export_vehicle_markdown_as_of(&db, car.id, "2026-03-26").expect("export md");
        let md_repeat =
            export_vehicle_markdown_as_of(&db, car.id, "2026-03-26").expect("repeat export md");
        assert_eq!(md, md_repeat, "markdown export must be deterministic");

        assert!(md.contains("# Vehicle Build & Service Sheet: 2022 Subaru WRX"));
        assert!(md.contains("- **Latest Odometer:** 19,650 mi"));
        assert!(md.contains("- **Overall Economy:** 30.00 MPG"));
        assert!(md.contains("- **Total Service & Repair Records:** 2 (1 Service, 1 Repair)"));
        assert!(md.contains("- **Service Spend:** $89.95"));
        assert!(md.contains("- **Repair Spend:** $125.50"));
        assert!(md.contains("- **Total Service Spend:** $215.45"));
        assert!(md.contains("| 2026-01-05 | Service |"));
        assert!(md.contains("| 2026-03-10 | Repair |"));
        assert!(md.contains("Brake Fluid \\| Motul RBF600 (DOT4)"));
        assert!(md.contains("- **Total Modifications:** 3"));
        assert!(md.contains("- **Total Build Spend:** $2,114.00"));
        assert!(md.contains("| Suspension | 2 | $1,735.00 |"));
        assert!(md.contains("| Engine | 1 | $379.00 |"));
        assert!(md.contains("| Engine Oil Change | OK | 3,000 mi / 180 days |"));

        // Verify chronological ordering in Service History (2026-01-05 before 2026-03-10)
        let sr1_pos = md
            .find("Synthetic Oil & Filter")
            .expect("service 1 in markdown");
        let sr2_pos = md
            .find("Brake Fluid \\| Motul RBF600")
            .expect("service 2 in markdown");
        assert!(sr1_pos < sr2_pos);

        // Verify chronological ordering in Installed Parts Log (2026-01-20 < 2026-02-10 < 2026-03-15)
        let mod1_pos = md.find("StealthBox Intake").expect("intake in markdown");
        let mod2_pos = md
            .find("GTWORX Bilstein Cup Kit")
            .expect("coilovers in markdown");
        let mod3_pos = md.find("22mm Rear Sway Bar").expect("sway bar in markdown");
        assert!(mod1_pos < mod2_pos && mod2_pos < mod3_pos);

        // Verify PDF export determinism, literal escaping, and content
        let pdf = export_vehicle_pdf_as_of(&db, car.id, "2026-03-26").expect("export pdf");
        let pdf_repeat =
            export_vehicle_pdf_as_of(&db, car.id, "2026-03-26").expect("repeat export pdf");
        assert_eq!(pdf, pdf_repeat, "pdf export must be deterministic");
        assert_valid_pdf_structure(&pdf);

        let pdf_text = String::from_utf8_lossy(&pdf);
        assert!(pdf_text.contains("Vehicle Build & Service Sheet: 2022 Subaru WRX"));
        assert!(pdf_text.contains("19,650 mi"));
        assert!(pdf_text.contains("30.00 MPG"));
        assert!(pdf_text.contains("$2,114.00"));
        assert!(pdf_text.contains(r"\(Stage 1\) \\ track"));
        assert!(pdf_text.contains(r"Motul RBF600 \(DOT4\)"));
        assert!(pdf_text.contains(r"Flushed\\all 4 corners"));

        // Verify JSON backup structure and round-trip fidelity
        let json_str = export_vehicle_json(&db, car.id).expect("export json");
        let bundle: VehicleExportBundle =
            serde_json::from_str(&json_str).expect("parse export bundle");
        assert_eq!(bundle.vehicle, car);
        assert_eq!(bundle.current_odometer, Some(19_650));
        assert_eq!(bundle.service_records.len(), 2);
        assert_eq!(bundle.odometer_entries.len(), 1);
        assert_eq!(bundle.fuel_entries.len(), 2);
        assert_eq!(
            bundle.fuel_economy_stats.overall_economy_hundredths,
            Some(3_000)
        );
        assert_eq!(bundle.maintenance_rules.len(), 1);
        assert_eq!(bundle.modifications.len(), 3);
        assert_eq!(bundle.build_cost_summary.total_cost_cents, 211_400);
        assert_eq!(bundle.build_cost_summary.mod_count, 3);
    }

    #[test]
    fn export_pdf_paginates_large_histories_with_valid_xref() {
        let db = Database::open_in_memory().expect("open in memory");
        let car = db
            .create_vehicle(&NewVehicle {
                year: Some(2018),
                make: "Porsche".to_owned(),
                model: "911 Carrera T".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: "coupe".to_owned(),
                color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
            })
            .expect("create vehicle");

        for i in 0..70 {
            db.create_service_record(&NewServiceRecord {
                vehicle_id: car.id,
                date: "2026-01-15".to_owned(),
                odometer: 10_000 + i * 500,
                description: format!(
                    "Inspection & Fluid Service #{i} (detailed multi-point check)"
                ),
                cost_cents: 15_000 + i * 100,
                category: Some("Maintenance".to_owned()),
                notes: Some("Torque checked cleanly to factory spec".to_owned()),
                kind: ServiceKind::Service,
            })
            .expect("insert service record");
        }
        for i in 0..45 {
            db.create_modification(&NewModification {
                vehicle_id: car.id,
                part_name: format!("Track Upgrade Part #{i}"),
                brand: Some("OEM+".to_owned()),
                category: if i % 2 == 0 {
                    "Suspension".to_owned()
                } else {
                    "Brakes".to_owned()
                },
                install_date: "2026-02-10".to_owned(),
                install_odometer: Some(45_000 + i * 10),
                cost_cents: 25_000,
                notes: Some("Installed before PCA event".to_owned()),
                maintenance_rule_id: None,
            })
            .expect("insert mod");
        }

        let pdf =
            export_vehicle_pdf_as_of(&db, car.id, "2026-04-01").expect("export multi-page pdf");
        assert_valid_pdf_structure(&pdf);

        let pdf_text = String::from_utf8_lossy(&pdf);
        assert!(!pdf_text.contains("Page 1 of 1"), "expected multi-page PDF");
        assert!(pdf_text.contains("Page 1 of "));
        assert!(pdf_text.contains("Page 2 of "));
        assert!(pdf_text.contains(r"\(continued\)"));
        assert!(!pdf_text.contains("/Count 1 >>"));
    }

    #[test]
    fn integer_markdown_formatters_handle_negative_and_grouped_values() {
        assert_eq!(format_cents(0), "$0.00");
        assert_eq!(format_cents(123_456), "$1,234.56");
        assert_eq!(format_cents(-4_209), "-$42.09");
        assert_eq!(format_cents(i64::MIN), "-$92,233,720,368,547,758.08");
        assert_eq!(format_odometer(45_120), "45,120 mi");
        assert_eq!(format_milliunits(13_924), "13.924");
        assert_eq!(format_hundredths(3_000), "30.00");
        assert_eq!(format_plain_dollars(0), "0.00");
        assert_eq!(format_plain_dollars(123_456), "1234.56");
        assert_eq!(format_plain_dollars(-4209), "-42.09");
    }

    #[test]
    fn export_unified_csv_and_lubelogger_csvs_round_trip_cleanly() {
        let mut db = Database::open_in_memory().expect("open in memory");
        let car = db
            .create_vehicle(&NewVehicle {
                year: Some(2022),
                make: "Subaru".to_owned(),
                model: "WRX".to_owned(),
                license_plate: Some("WRX-22".to_owned()),
                vin: None,
                notes: None,
                icon: DEFAULT_VEHICLE_ICON.to_owned(),
                color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
            })
            .expect("create vehicle");

        db.create_odometer_entry(&NewOdometerEntry {
            vehicle_id: car.id,
            date: "2026-01-01".to_owned(),
            odometer: 18_000,
            notes: Some("Baseline, odometer".to_owned()),
        })
        .expect("odom");
        db.create_service_record(&NewServiceRecord {
            vehicle_id: car.id,
            date: "2026-02-10".to_owned(),
            odometer: 18_500,
            description: "Oil \"Special\" Change".to_owned(),
            cost_cents: 12_345,
            category: Some("Maintenance".to_owned()),
            notes: Some("Motul 5W-30".to_owned()),
            kind: ServiceKind::Service,
        })
        .expect("service");
        db.create_service_record(&NewServiceRecord {
            vehicle_id: car.id,
            date: "2026-02-12".to_owned(),
            odometer: 18_600,
            description: "Alternator Replacement".to_owned(),
            cost_cents: 45_000,
            category: Some("Electrical".to_owned()),
            notes: Some("OEM remanufactured".to_owned()),
            kind: ServiceKind::Repair,
        })
        .expect("repair");
        db.create_fuel_entry(&NewFuelEntry {
            vehicle_id: car.id,
            date: "2026-02-01".to_owned(),
            odometer: Some(18_250),
            fuel_milliunits: 12_345,
            cost_cents: 4_872,
            is_full_tank: true,
            missed_fill_up: false,
            notes: Some("Shell 93".to_owned()),
        })
        .expect("fuel 1");
        db.create_fuel_entry(&NewFuelEntry {
            vehicle_id: car.id,
            date: "2026-02-05".to_owned(),
            odometer: None,
            fuel_milliunits: 9_800,
            cost_cents: 3_724,
            is_full_tank: true,
            missed_fill_up: false,
            notes: Some("Pump scan".to_owned()),
        })
        .expect("fuel 2");
        db.create_modification(&NewModification {
            vehicle_id: car.id,
            part_name: "Coilover Kit".to_owned(),
            brand: Some("Racecomp".to_owned()),
            category: "Suspension".to_owned(),
            install_date: "2026-03-01".to_owned(),
            install_odometer: None,
            cost_cents: 145_000,
            notes: Some("Track alignment".to_owned()),
            maintenance_rule_id: None,
        })
        .expect("mod");

        let unified = export_vehicle_unified_csv(&db, car.id).expect("unified csv");
        let mut rdr = csv::Reader::from_reader(unified.as_bytes());
        let rows: Vec<csv::StringRecord> = rdr
            .records()
            .collect::<std::result::Result<_, _>>()
            .expect("csv rows");
        assert_eq!(rows.len(), 6);
        assert_eq!(&rows[0][0], "odometer");
        assert_eq!(&rows[1][0], "fuel");
        assert_eq!(&rows[1][3], "18250");
        assert_eq!(&rows[1][7], "48.72");
        assert_eq!(&rows[1][9], "12.345");
        assert_eq!(&rows[2][0], "fuel");
        assert_eq!(&rows[2][3], "");
        assert_eq!(&rows[2][7], "37.24");
        assert_eq!(&rows[2][9], "9.800");
        assert_eq!(&rows[3][0], "Service");
        assert_eq!(&rows[3][4], "Oil \"Special\" Change");
        assert_eq!(&rows[3][7], "123.45");
        assert_eq!(&rows[4][0], "Repair");
        assert_eq!(&rows[4][4], "Alternator Replacement");
        assert_eq!(&rows[4][7], "450.00");
        assert_eq!(&rows[5][0], "mod");
        assert_eq!(&rows[5][3], "");
        assert_eq!(&rows[5][5], "Racecomp");
        assert_eq!(&rows[5][7], "1450.00");

        let ll = export_lubelogger_csvs(&db, car.id).expect("lubelogger exports");
        assert!(
            ll.fuel_csv
                .contains("Date,Odometer,FuelConsumed,Cost,IsFillToFull,MissedFuelUp,Notes")
        );
        assert!(
            ll.service_csv
                .contains("Date,Odometer,Description,Cost,Category,Notes")
        );
        assert!(ll.service_csv.contains("Oil \"\"Special\"\" Change"));
        assert!(!ll.service_csv.contains("Alternator Replacement"));
        assert!(
            ll.repairs_csv
                .contains("Date,Odometer,Description,Cost,Category,Notes")
        );
        assert!(ll.repairs_csv.contains("Alternator Replacement"));
        assert!(!ll.repairs_csv.contains("Oil \"\"Special\"\" Change"));
        assert!(
            ll.upgrades_csv
                .contains("Date,Odometer,Description,Brand,Category,Cost,Notes")
        );
        assert!(ll.odometer_csv.contains("Date,Odometer,Notes"));

        // Lossless round-trip into a second vehicle
        let target = db
            .create_vehicle(&NewVehicle {
                year: Some(2022),
                make: "Subaru".to_owned(),
                model: "WRX Copy".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: DEFAULT_VEHICLE_ICON.to_owned(),
                color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
            })
            .expect("create target");

        let f_sum = db
            .import_lubelogger_csv(target.id, ll.fuel_csv.as_bytes(), None)
            .expect("round-trip fuel");
        assert_eq!(f_sum.kind, crate::import::ImportKind::Fuel);
        assert_eq!(f_sum.imported_count, 2);

        let restored_fuel = db.list_fuel_entries(target.id).expect("restored fuel");
        assert_eq!(restored_fuel.len(), 2);
        assert_eq!(restored_fuel[0].odometer, None);
        assert_eq!(restored_fuel[1].odometer, Some(18_250));

        let s_sum = db
            .import_lubelogger_csv(target.id, ll.service_csv.as_bytes(), None)
            .expect("round-trip service");
        assert_eq!(s_sum.kind, crate::import::ImportKind::Service);
        assert_eq!(s_sum.imported_count, 1);

        let r_sum = db
            .import_lubelogger_csv(
                target.id,
                ll.repairs_csv.as_bytes(),
                Some(crate::import::ImportKind::Repair),
            )
            .expect("round-trip repair");
        assert_eq!(r_sum.kind, crate::import::ImportKind::Repair);
        assert_eq!(r_sum.imported_count, 1);

        let restored_services = db
            .list_service_records(target.id)
            .expect("restored services");
        assert_eq!(restored_services.len(), 2);
        assert_eq!(restored_services[0].kind, ServiceKind::Repair);
        assert_eq!(restored_services[1].kind, ServiceKind::Service);

        let u_sum = db
            .import_lubelogger_csv(target.id, ll.upgrades_csv.as_bytes(), None)
            .expect("round-trip upgrades");
        assert_eq!(u_sum.kind, crate::import::ImportKind::Upgrade);
        assert_eq!(u_sum.imported_count, 1);

        let o_sum = db
            .import_lubelogger_csv(target.id, ll.odometer_csv.as_bytes(), None)
            .expect("round-trip odometer");
        assert_eq!(o_sum.kind, crate::import::ImportKind::Odometer);
        assert_eq!(o_sum.imported_count, 1);

        let restored_mods = db.list_modifications(target.id).expect("restored mods");
        assert_eq!(restored_mods.len(), 1);
        assert_eq!(restored_mods[0].part_name, "Coilover Kit");
        assert_eq!(restored_mods[0].brand.as_deref(), Some("Racecomp"));
        assert_eq!(restored_mods[0].install_odometer, None);
        assert_eq!(restored_mods[0].cost_cents, 145_000);
    }
}
