use std::hint::black_box;
use std::time::{Duration, Instant};

use opendiff_core::{
    BuildCostSummary, CURRENT_SCHEMA_VERSION, CountdownDisplay, DEFAULT_VEHICLE_COLOR_HEX,
    DEFAULT_VEHICLE_ICON, Database, FuelEconomyStats, FuelEntry, ImportKind, MaintenanceRule,
    Modification, NewVehicle, OcrTextBlock, ServiceKind, ServiceRecord, Vehicle,
    VehicleExportBundle, parse_fuel_receipt_blocks,
};
use tempfile::tempdir;

const FUEL_COUNT: usize = 1_000;
const SERVICE_COUNT: usize = 500;
const MOD_COUNT: usize = 100;
const RULE_COUNT: usize = 25;
const REFERENCE_DATE: &str = "2026-12-15";

fn synthetic_date(day_index: usize) -> String {
    let year = 2020 + (day_index / 336);
    let month = ((day_index % 336) / 28) + 1;
    let day = (day_index % 28) + 1;
    format!("{year:04}-{month:02}-{day:02}")
}

fn build_heavy_seed_bundle() -> VehicleExportBundle {
    let vehicle = Vehicle {
        id: 1,
        year: Some(2022),
        make: "Subaru".to_owned(),
        model: "Outback Wilderness".to_owned(),
        license_plate: Some("BENCH-01".to_owned()),
        vin: Some("4S4BTANC0N3123456".to_owned()),
        notes: Some("Synthetic 1,625-record performance dataset".to_owned()),
        icon: DEFAULT_VEHICLE_ICON.to_owned(),
        color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
    };

    let fuel_entries: Vec<FuelEntry> = (0..FUEL_COUNT)
        .map(|i| FuelEntry {
            id: (i + 1) as i64,
            vehicle_id: 1,
            date: synthetic_date(i),
            odometer: Some(10_000 + (i as i64) * 315),
            fuel_milliunits: 11_500 + ((i % 9) as i64) * 250,
            cost_cents: 4_100 + ((i % 13) as i64) * 145,
            is_full_tank: i % 10 != 0,
            missed_fill_up: i % 97 == 0 && i > 0,
            notes: Some(format!("Station fill-up #{i}")),
        })
        .collect();

    let service_records: Vec<ServiceRecord> = (0..SERVICE_COUNT)
        .map(|i| ServiceRecord {
            id: (i + 1) as i64,
            vehicle_id: 1,
            date: synthetic_date(i * 2),
            odometer: 10_000 + (i as i64) * 620,
            description: if i % 4 == 0 {
                format!("Repair work #{i}")
            } else {
                format!("Scheduled service #{i}")
            },
            cost_cents: 8_500 + ((i % 15) as i64) * 500,
            category: Some(if i % 4 == 0 { "Repair" } else { "Maintenance" }.to_owned()),
            notes: Some(format!("Shop invoice #{i}")),
            kind: if i % 4 == 0 {
                ServiceKind::Repair
            } else {
                ServiceKind::Service
            },
        })
        .collect();

    let mod_categories = ["Suspension", "Engine", "Drivetrain", "Brakes", "Exterior"];
    let modifications: Vec<Modification> = (0..MOD_COUNT)
        .map(|i| Modification {
            id: (i + 1) as i64,
            vehicle_id: 1,
            part_name: format!("Performance Part #{i}"),
            brand: Some(format!("Brand {}", i % 8)),
            category: mod_categories[i % mod_categories.len()].to_owned(),
            install_date: synthetic_date(i * 9),
            install_odometer: Some(10_000 + (i as i64) * 3_100),
            cost_cents: 25_000 + ((i % 7) as i64) * 5_000,
            notes: Some(format!("Mod install #{i}")),
            maintenance_rule_id: None,
            created_at: "2026-01-01T00:00:00Z".to_owned(),
            updated_at: "2026-01-01T00:00:00Z".to_owned(),
        })
        .collect();

    let maintenance_rules: Vec<MaintenanceRule> = (0..RULE_COUNT)
        .map(|i| MaintenanceRule {
            id: (i + 1) as i64,
            vehicle_id: 1,
            name: format!("Maintenance Interval #{i}"),
            interval_odometer: Some(5_000 + ((i % 5) as i64) * 2_500),
            interval_days: Some(180 + ((i % 4) as i64) * 90),
            last_completed_date: Some(synthetic_date(950 + i)),
            last_completed_odometer: Some(315_000 + (i as i64) * 400),
            notes: Some(format!("Rule note #{i}")),
            notifications_enabled: i % 2 == 0,
            countdown_display: match i % 3 {
                0 => CountdownDisplay::Both,
                1 => CountdownDisplay::Miles,
                _ => CountdownDisplay::Days,
            },
            calendar_interval_value: None,
            calendar_interval_unit: None,
            calendar_anchor_date: None,
            reminder_lead_days: None,
        })
        .collect();

    VehicleExportBundle {
        schema_version: CURRENT_SCHEMA_VERSION,
        vehicle,
        current_odometer: None,
        service_records,
        odometer_entries: Vec::new(),
        fuel_entries,
        fuel_economy_stats: FuelEconomyStats {
            entry_count: 0,
            total_fuel_milliunits: 0,
            total_cost_cents: 0,
            tracked_distance: 0,
            tracked_fuel_milliunits: 0,
            overall_economy_hundredths: None,
            segments: Vec::new(),
        },
        maintenance_rules,
        modifications,
        build_cost_summary: BuildCostSummary {
            total_cost_cents: 0,
            mod_count: 0,
            by_category: Vec::new(),
        },
    }
}

fn sample_ocr_blocks() -> Vec<OcrTextBlock> {
    vec![
        OcrTextBlock {
            text: "CAR WASH $9.99 BUY 2 COFFEE DEALS".to_owned(),
            x_milli: 80,
            y_milli: 910,
            width_milli: 840,
            height_milli: 22,
            confidence_milli: 920,
        },
        OcrTextBlock {
            text: "THIS SALE".to_owned(),
            x_milli: 140,
            y_milli: 790,
            width_milli: 240,
            height_milli: 28,
            confidence_milli: 970,
        },
        OcrTextBlock {
            text: "$".to_owned(),
            x_milli: 140,
            y_milli: 680,
            width_milli: 45,
            height_milli: 95,
            confidence_milli: 990,
        },
        OcrTextBlock {
            text: "48.72".to_owned(),
            x_milli: 195,
            y_milli: 680,
            width_milli: 280,
            height_milli: 95,
            confidence_milli: 990,
        },
        OcrTextBlock {
            text: "GALLONS".to_owned(),
            x_milli: 140,
            y_milli: 615,
            width_milli: 220,
            height_milli: 26,
            confidence_milli: 970,
        },
        OcrTextBlock {
            text: "13.924".to_owned(),
            x_milli: 140,
            y_milli: 510,
            width_milli: 320,
            height_milli: 95,
            confidence_milli: 990,
        },
        OcrTextBlock {
            text: "87 $3.19 9/10".to_owned(),
            x_milli: 60,
            y_milli: 220,
            width_milli: 180,
            height_milli: 32,
            confidence_milli: 950,
        },
        OcrTextBlock {
            text: "89 $3.49 9/10".to_owned(),
            x_milli: 280,
            y_milli: 220,
            width_milli: 180,
            height_milli: 32,
            confidence_milli: 950,
        },
        OcrTextBlock {
            text: "93 $3.89 9/10".to_owned(),
            x_milli: 500,
            y_milli: 220,
            width_milli: 180,
            height_milli: 32,
            confidence_milli: 950,
        },
        OcrTextBlock {
            text: "DIESEL $3.99 9/10".to_owned(),
            x_milli: 720,
            y_milli: 220,
            width_milli: 210,
            height_milli: 32,
            confidence_milli: 950,
        },
    ]
}

#[test]
fn heavy_single_vehicle_performance_benchmarks() {
    let dir = tempdir().expect("create tempdir");
    let db_path = dir.path().join("perf_bench.sqlite");
    let mut db = Database::open(&db_path).expect("open file-backed db");

    let seed_json =
        serde_json::to_string(&build_heavy_seed_bundle()).expect("serialize seed bundle");
    let seeded = db
        .import_vehicle_json(&seed_json)
        .expect("seed heavy vehicle");
    let vehicle_id = seeded.vehicle_id;
    assert_eq!(seeded.imported_fuel_entries, FUEL_COUNT);
    assert_eq!(seeded.imported_service_records, SERVICE_COUNT);
    assert_eq!(seeded.imported_modifications, MOD_COUNT);
    assert_eq!(seeded.imported_maintenance_rules, RULE_COUNT);

    // 1. Full app and vehicle snapshot load (get_app_snapshot + get_vehicle_snapshot)
    let t_snapshot = Instant::now();
    let app_snapshot = db
        .app_bootstrap_snapshot_as_of(Some(vehicle_id), REFERENCE_DATE)
        .expect("app bootstrap snapshot");
    let vehicle_snapshot = db
        .vehicle_dashboard_snapshot_as_of(vehicle_id, REFERENCE_DATE)
        .expect("vehicle dashboard snapshot");
    let d_snapshot = t_snapshot.elapsed();
    assert_eq!(app_snapshot.vehicles.len(), 1);
    assert_eq!(vehicle_snapshot.fuel_entries.len(), FUEL_COUNT);
    assert_eq!(vehicle_snapshot.service_records.len(), SERVICE_COUNT);
    assert_eq!(vehicle_snapshot.modifications.len(), MOD_COUNT);
    assert_eq!(vehicle_snapshot.maintenance_statuses.len(), RULE_COUNT);
    black_box((&app_snapshot, &vehicle_snapshot));

    // 2. Maintenance rule evaluation across all 25 rules
    let t_eval = Instant::now();
    let evaluations = db
        .evaluate_maintenance(vehicle_id, REFERENCE_DATE, None)
        .expect("evaluate maintenance");
    let d_eval = t_eval.elapsed();
    assert_eq!(evaluations.len(), RULE_COUNT);
    black_box(&evaluations);

    // 3. LubeLogger CSV export and re-import round trip
    let clone = db
        .create_vehicle(&NewVehicle {
            year: Some(2022),
            make: "Subaru".to_owned(),
            model: "Outback Clone".to_owned(),
            license_plate: None,
            vin: None,
            notes: None,
            icon: DEFAULT_VEHICLE_ICON.to_owned(),
            color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
        })
        .expect("create clone vehicle");
    let t_csv = Instant::now();
    let csv_bundle = db
        .export_lubelogger_csvs(vehicle_id)
        .expect("export lubelogger csvs");
    let s_fuel = db
        .import_lubelogger_csv(
            clone.id,
            csv_bundle.fuel_csv.as_bytes(),
            Some(ImportKind::Fuel),
        )
        .expect("import fuel csv");
    let s_service = db
        .import_lubelogger_csv(
            clone.id,
            csv_bundle.service_csv.as_bytes(),
            Some(ImportKind::Service),
        )
        .expect("import service csv");
    let s_repair = db
        .import_lubelogger_csv(
            clone.id,
            csv_bundle.repairs_csv.as_bytes(),
            Some(ImportKind::Repair),
        )
        .expect("import repairs csv");
    let s_upgrade = db
        .import_lubelogger_csv(
            clone.id,
            csv_bundle.upgrades_csv.as_bytes(),
            Some(ImportKind::Upgrade),
        )
        .expect("import upgrades csv");
    let d_csv = t_csv.elapsed();
    assert_eq!(s_fuel.imported_count, FUEL_COUNT);
    assert_eq!(
        s_service.imported_count + s_repair.imported_count,
        SERVICE_COUNT
    );
    assert_eq!(s_upgrade.imported_count, MOD_COUNT);

    // 4. Full JSON backup export and restore
    let restore_dir = tempdir().expect("create restore tempdir");
    let restore_path = restore_dir.path().join("restore_bench.sqlite");
    let mut restore_db = Database::open(&restore_path).expect("open restore db");
    let t_json = Instant::now();
    let exported_json = db.export_vehicle_json(vehicle_id).expect("export json");
    let restored = restore_db
        .import_vehicle_json(&exported_json)
        .expect("restore json");
    let d_json = t_json.elapsed();
    assert_eq!(restored.imported_fuel_entries, FUEL_COUNT);
    assert_eq!(restored.imported_service_records, SERVICE_COUNT);
    assert_eq!(restored.imported_modifications, MOD_COUNT);
    assert_eq!(restored.imported_maintenance_rules, RULE_COUNT);

    // 5. Spatial fuel receipt OCR parsing across 100 iterations
    let blocks = sample_ocr_blocks();
    let t_ocr = Instant::now();
    for _ in 0..100 {
        let parsed = parse_fuel_receipt_blocks(black_box(&blocks));
        assert_eq!(parsed.total_cost_cents, Some(4_872));
        black_box(parsed);
    }
    let d_ocr = t_ocr.elapsed();

    println!(
        "PERF_BENCH_RESULTS:
  1. snapshot_app_and_vehicle: {:.3} ms
  2. evaluate_maintenance_25_rules: {:.3} ms
  3. lubelogger_csv_roundtrip: {:.3} ms
  4. json_backup_export_and_restore: {:.3} ms
  5. spatial_ocr_100_iterations: {:.3} ms",
        d_snapshot.as_secs_f64() * 1000.0,
        d_eval.as_secs_f64() * 1000.0,
        d_csv.as_secs_f64() * 1000.0,
        d_json.as_secs_f64() * 1000.0,
        d_ocr.as_secs_f64() * 1000.0,
    );

    // Generous upper bounds safe for debug CI runners while catching accidental O(n^2) regressions
    assert!(
        d_snapshot < Duration::from_secs(5),
        "snapshot load exceeded upper bound: {d_snapshot:?}"
    );
    assert!(
        d_eval < Duration::from_secs(2),
        "maintenance evaluation exceeded upper bound: {d_eval:?}"
    );
    assert!(
        d_csv < Duration::from_secs(15),
        "CSV round-trip exceeded upper bound: {d_csv:?}"
    );
    assert!(
        d_json < Duration::from_secs(15),
        "JSON export/restore exceeded upper bound: {d_json:?}"
    );
    assert!(
        d_ocr < Duration::from_secs(2),
        "OCR 100 iterations exceeded upper bound: {d_ocr:?}"
    );
}
