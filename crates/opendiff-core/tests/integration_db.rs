use std::fs;
use std::path::Path;

use opendiff_core::{
    BuildCategoryCost, BuildCostSummary, CURRENT_SCHEMA_VERSION, CountdownDisplay,
    DEFAULT_VEHICLE_COLOR_HEX, DEFAULT_VEHICLE_ICON, Database, DueStatus, ImportKind,
    ImportSummary, NewFuelEntry, NewLinkedMaintenanceRule, NewMaintenanceRule, NewModification,
    NewOdometerEntry, NewServiceRecord, NewVehicle, OpenDiffError, ServiceKind, UpdateFuelEntry,
    UpdateMaintenanceRule, UpdateModification, UpdateOdometerEntry, UpdateServiceRecord,
    UpdateVehicle,
};
use rusqlite::Connection;
use tempfile::tempdir;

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
fn file_backed_enforces_icloud_safe_pragmas_and_zero_sidecars() {
    let dir = tempdir().expect("create tempdir");
    let db_path = dir.path().join("opendiff.sqlite");

    let db = Database::open(&db_path).expect("open file-backed db");
    let status = db.pragma_status().expect("query pragmas");

    assert_eq!(status.journal_mode.to_lowercase(), "delete");
    assert_eq!(status.synchronous, 2);
    assert!(status.foreign_keys);
    assert_eq!(status.user_version, CURRENT_SCHEMA_VERSION);
    assert_eq!(db.mmap_size().expect("mmap size"), Some(33_554_432));
    assert_eq!(db.temp_store().expect("temp store"), 2);
    assert_eq!(db.cache_size().expect("cache size"), -8000);

    let vehicle = db
        .create_vehicle(&NewVehicle {
            year: Some(2020),
            make: "Toyota".to_owned(),
            model: "RAV4".to_owned(),
            license_plate: Some("XYZ-789".to_owned()),
            vin: None,
            notes: None,
            icon: DEFAULT_VEHICLE_ICON.to_owned(),
            color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
        })
        .expect("insert vehicle");

    db.create_fuel_entry(&NewFuelEntry {
        vehicle_id: vehicle.id,
        date: "2026-06-01".to_owned(),
        odometer: Some(60_000),
        fuel_milliunits: 11_500,
        cost_cents: 4250,
        is_full_tank: true,
        missed_fill_up: false,
        notes: None,
    })
    .expect("insert fuel entry");

    assert_no_sidecars(&db_path);
    drop(db);
    assert_no_sidecars(&db_path);
}

#[test]
fn migration_is_idempotent_across_reopens() {
    let dir = tempdir().expect("create tempdir");
    let db_path = dir.path().join("idempotent.sqlite");

    let vehicle_id = {
        let db = Database::open(&db_path).expect("first open");
        assert_eq!(
            db.schema_version().expect("schema version"),
            CURRENT_SCHEMA_VERSION
        );
        assert_eq!(
            db.schema_version().expect("schema version"),
            CURRENT_SCHEMA_VERSION
        );

        let v = db
            .create_vehicle(&NewVehicle {
                year: Some(2019),
                make: "Honda".to_owned(),
                model: "CR-V".to_owned(),
                license_plate: None,
                vin: None,
                notes: Some("Persisted across reopen".to_owned()),
                icon: "suv".to_owned(),
                color_hex: "#2563EB".to_owned(),
            })
            .expect("create vehicle");
        v.id
    };

    // Re-open the existing database multiple times; migration must remain idempotent.
    for _ in 0..3 {
        let db = Database::open(&db_path).expect("reopen db");
        let status = db.pragma_status().expect("pragmas");
        assert_eq!(status.journal_mode.to_lowercase(), "delete");
        assert_eq!(status.synchronous, 2);
        assert!(status.foreign_keys);
        assert_eq!(status.user_version, CURRENT_SCHEMA_VERSION);

        let fetched = db.get_vehicle(vehicle_id).expect("vehicle persisted");
        assert_eq!(fetched.year, Some(2019));
        assert_eq!(fetched.make, "Honda");
        assert_eq!(fetched.model, "CR-V");
        assert_eq!(fetched.icon, "suv");
        assert_eq!(fetched.color_hex, "#2563EB");
        assert_no_sidecars(&db_path);
    }
}

#[test]
fn file_backed_v1_to_v2_migration_preserves_data_and_is_idempotent() {
    let dir = tempdir().expect("create tempdir");
    let db_path = dir.path().join("v1_to_v2.sqlite");

    // Seed an authentic schema v1 SQLite database file on disk.
    let vehicle_id = {
        let conn = Connection::open(&db_path).expect("open raw v1 sqlite");
        conn.execute_batch(
            "PRAGMA journal_mode = DELETE;
             PRAGMA synchronous = FULL;
             PRAGMA foreign_keys = ON;

             CREATE TABLE vehicles (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 year INTEGER,
                 make TEXT NOT NULL,
                 model TEXT NOT NULL,
                 license_plate TEXT,
                 vin TEXT,
                 notes TEXT
             );
             CREATE TABLE service_records (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 description TEXT NOT NULL,
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 category TEXT,
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE odometer_entries (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE fuel_entries (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 fuel_milliunits INTEGER NOT NULL CHECK (fuel_milliunits >= 0),
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 is_full_tank INTEGER NOT NULL CHECK (is_full_tank IN (0, 1)),
                 missed_fill_up INTEGER NOT NULL DEFAULT 0 CHECK (missed_fill_up IN (0, 1)),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE maintenance_rules (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 name TEXT NOT NULL,
                 interval_odometer INTEGER CHECK (interval_odometer IS NULL OR interval_odometer > 0),
                 interval_days INTEGER CHECK (interval_days IS NULL OR interval_days > 0),
                 last_completed_date TEXT,
                 last_completed_odometer INTEGER CHECK (last_completed_odometer IS NULL OR last_completed_odometer >= 0),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             PRAGMA user_version = 1;",
        )
        .expect("create v1 schema");

        conn.execute(
            "INSERT INTO vehicles (id, year, make, model, license_plate, vin, notes)
             VALUES (1, 2021, 'Subaru', 'WRX', 'WRX-21', NULL, 'Existing v1 build')",
            [],
        )
        .expect("insert v1 vehicle");
        conn.execute(
            "INSERT INTO service_records (vehicle_id, date, odometer, description, cost_cents, category, notes)
             VALUES (1, '2026-01-10', 30000, 'Oil change', 8500, 'Maintenance', NULL)",
            [],
        )
        .expect("insert v1 service");
        conn.execute(
            "INSERT INTO odometer_entries (vehicle_id, date, odometer, notes)
             VALUES (1, '2026-01-20', 30500, 'Baseline')",
            [],
        )
        .expect("insert v1 odometer");
        conn.execute(
            "INSERT INTO fuel_entries (vehicle_id, date, odometer, fuel_milliunits, cost_cents, is_full_tank, missed_fill_up, notes)
             VALUES (1, '2026-01-20', 30500, 13000, 5200, 1, 0, NULL)",
            [],
        )
        .expect("insert v1 fuel");
        conn.execute(
            "INSERT INTO maintenance_rules (vehicle_id, name, interval_odometer, interval_days, last_completed_date, last_completed_odometer, notes)
             VALUES (1, 'Engine Oil', 5000, 180, '2026-01-10', 30000, NULL)",
            [],
        )
        .expect("insert v1 rule");

        let v1_version: u32 = conn
            .query_row("PRAGMA user_version;", [], |row| row.get(0))
            .expect("v1 user_version");
        assert_eq!(v1_version, 1);
        1i64
    };
    assert_no_sidecars(&db_path);

    // Open with latest Database: should migrate 1 -> latest transactionally and preserve v1 rows.
    let (mod1_id, mod2_id) = {
        let db = Database::open(&db_path).expect("open migrated db");
        let status = db.pragma_status().expect("pragmas");
        assert_eq!(status.user_version, CURRENT_SCHEMA_VERSION);
        assert_eq!(status.journal_mode.to_lowercase(), "delete");
        assert_eq!(status.synchronous, 2);
        assert!(status.foreign_keys);

        let v = db.get_vehicle(vehicle_id).expect("preserved v1 vehicle");
        assert_eq!(v.model, "WRX");
        assert_eq!(v.icon, DEFAULT_VEHICLE_ICON);
        assert_eq!(v.color_hex, DEFAULT_VEHICLE_COLOR_HEX);
        assert_eq!(
            db.list_service_records(vehicle_id)
                .expect("preserved services")
                .len(),
            1
        );
        assert_eq!(
            db.list_odometer_entries(vehicle_id)
                .expect("preserved odometer")
                .len(),
            1
        );
        assert_eq!(
            db.list_fuel_entries(vehicle_id)
                .expect("preserved fuel")
                .len(),
            1
        );
        let rules = db
            .list_maintenance_rules(vehicle_id)
            .expect("preserved rules");
        assert_eq!(rules.len(), 1);
        assert!(rules[0].notifications_enabled);

        let m1 = db
            .create_modification(&NewModification {
                vehicle_id,
                part_name: "Coilovers".to_owned(),
                brand: Some("Fortune Auto".to_owned()),
                category: "Suspension".to_owned(),
                install_date: "2026-02-01".to_owned(),
                install_odometer: Some(30_600),
                cost_cents: 179_900,
                notes: Some("500 Series".to_owned()),
                maintenance_rule_id: None,
            })
            .expect("create mod 1");
        let m2 = db
            .create_modification(&NewModification {
                vehicle_id,
                part_name: "Cat-Back Exhaust".to_owned(),
                brand: Some("Invidia".to_owned()),
                category: "Exhaust".to_owned(),
                install_date: "2026-02-15".to_owned(),
                install_odometer: Some(30_900),
                cost_cents: 105_000,
                notes: None,
                maintenance_rule_id: None,
            })
            .expect("create mod 2");

        assert_no_sidecars(&db_path);
        (m1.id, m2.id)
    };

    // Reopen again to confirm migration is idempotent and mods + rollup persisted.
    for _ in 0..2 {
        let db = Database::open(&db_path).expect("reopen migrated db");
        assert_eq!(
            db.schema_version().expect("schema version"),
            CURRENT_SCHEMA_VERSION
        );
        let mods = db.list_modifications(vehicle_id).expect("list mods");
        assert_eq!(mods.len(), 2);
        assert_eq!(mods[0].id, mod2_id);
        assert_eq!(mods[1].id, mod1_id);

        let summary = db.build_cost_summary(vehicle_id).expect("summary");
        assert_eq!(
            summary,
            BuildCostSummary {
                total_cost_cents: 284_900,
                mod_count: 2,
                by_category: vec![
                    BuildCategoryCost {
                        category: "Suspension".to_owned(),
                        total_cost_cents: 179_900,
                        mod_count: 1,
                    },
                    BuildCategoryCost {
                        category: "Exhaust".to_owned(),
                        total_cost_cents: 105_000,
                        mod_count: 1,
                    },
                ],
            }
        );
        assert_no_sidecars(&db_path);
    }
}

#[test]
fn full_crud_round_trips_persisted_on_disk() {
    let dir = tempdir().expect("create tempdir");
    let db_path = dir.path().join("crud.sqlite");

    let (vehicle_id, equipment_id, sr_id, odom_id, fuel_id, rule_id, mod_id) = {
        let db = Database::open(&db_path).expect("open db");

        let v = db
            .create_vehicle(&NewVehicle {
                year: Some(2023),
                make: "Mazda".to_owned(),
                model: "CX-5".to_owned(),
                license_plate: Some("MZD-23".to_owned()),
                vin: Some("JM3KFBCM0P0123456".to_owned()),
                notes: Some("Turbo".to_owned()),
                icon: "suv".to_owned(),
                color_hex: "#DC2626".to_owned(),
            })
            .expect("create vehicle");

        let equipment = db
            .create_vehicle(&NewVehicle {
                year: None,
                make: "Honda".to_owned(),
                model: "HRX217".to_owned(),
                license_plate: None,
                vin: None,
                notes: Some("Lawn mower without year".to_owned()),
                icon: "push_mower".to_owned(),
                color_hex: "#DC2626".to_owned(),
            })
            .expect("create equipment without year");
        assert_eq!(equipment.year, None);

        let sr = db
            .create_service_record(&NewServiceRecord {
                vehicle_id: v.id,
                date: "2026-04-01".to_owned(),
                odometer: 15_000,
                description: "Oil and filter".to_owned(),
                cost_cents: 8500,
                category: Some("Maintenance".to_owned()),
                notes: Some("0W-20".to_owned()),
                kind: ServiceKind::Service,
            })
            .expect("create service record");

        let odom = db
            .create_odometer_entry(&NewOdometerEntry {
                vehicle_id: v.id,
                date: "2026-04-05".to_owned(),
                odometer: 15_250,
                notes: Some("Weekend trip".to_owned()),
            })
            .expect("create odometer entry");

        let fuel = db
            .create_fuel_entry(&NewFuelEntry {
                vehicle_id: v.id,
                date: "2026-04-06".to_owned(),
                odometer: Some(15_400),
                fuel_milliunits: 12_345,
                cost_cents: 4680,
                is_full_tank: true,
                missed_fill_up: false,
                notes: Some("Regular 87".to_owned()),
            })
            .expect("create fuel entry");

        let rule = db
            .create_maintenance_rule(&NewMaintenanceRule {
                vehicle_id: v.id,
                name: "Engine Oil".to_owned(),
                interval_odometer: Some(5000),
                interval_days: Some(180),
                last_completed_date: Some("2026-04-01".to_owned()),
                last_completed_odometer: Some(15_000),
                notes: None,
                notifications_enabled: true,
                countdown_display: CountdownDisplay::Miles,
                calendar_interval_value: None,
                calendar_interval_unit: None,
                calendar_anchor_date: None,
                reminder_lead_days: None,
            })
            .expect("create rule");

        let modification = db
            .create_modification(&NewModification {
                vehicle_id: v.id,
                part_name: "Crossbars".to_owned(),
                brand: Some("Thule".to_owned()),
                category: "Exterior".to_owned(),
                install_date: "2026-04-07".to_owned(),
                install_odometer: Some(15_420),
                cost_cents: 42_500,
                notes: Some("WingBar Evo".to_owned()),
                maintenance_rule_id: None,
            })
            .expect("create modification");

        (
            v.id,
            equipment.id,
            sr.id,
            odom.id,
            fuel.id,
            rule.id,
            modification.id,
        )
    };

    // Reopen from disk and perform updates, lists, and deletes.
    let db = Database::open(&db_path).expect("reopen db");

    assert_eq!(db.list_vehicles().expect("list vehicles").len(), 2);
    assert_eq!(
        db.get_vehicle(equipment_id).expect("get equipment").year,
        None
    );
    assert_eq!(
        db.list_service_records(vehicle_id).expect("list sr").len(),
        1
    );
    assert_eq!(
        db.list_odometer_entries(vehicle_id)
            .expect("list odom")
            .len(),
        1
    );
    assert_eq!(
        db.list_fuel_entries(vehicle_id).expect("list fuel").len(),
        1
    );
    assert_eq!(
        db.list_maintenance_rules(vehicle_id)
            .expect("list rules")
            .len(),
        1
    );
    assert_eq!(
        db.list_modifications(vehicle_id).expect("list mods").len(),
        1
    );

    let updated_v = db
        .update_vehicle(
            vehicle_id,
            &UpdateVehicle {
                year: Some(2023),
                make: "Mazda".to_owned(),
                model: "CX-5 Signature".to_owned(),
                license_plate: Some("MZD-2023".to_owned()),
                vin: None,
                notes: None,
                icon: "suv".to_owned(),
                color_hex: "#1C1C1E".to_owned(),
            },
        )
        .expect("update vehicle");
    assert_eq!(updated_v.year, Some(2023));
    assert_eq!(updated_v.model, "CX-5 Signature");

    let updated_equipment = db
        .update_vehicle(
            equipment_id,
            &UpdateVehicle {
                year: None,
                make: "Honda".to_owned(),
                model: "HRX217VKA".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: "push_mower".to_owned(),
                color_hex: "#DC2626".to_owned(),
            },
        )
        .expect("update equipment without year");
    assert_eq!(updated_equipment.year, None);
    assert_eq!(updated_equipment.model, "HRX217VKA");

    let updated_sr = db
        .update_service_record(
            sr_id,
            &UpdateServiceRecord {
                date: "2026-04-02".to_owned(),
                odometer: 15_010,
                description: "Oil, filter, and cabin air filter".to_owned(),
                cost_cents: 12_500,
                category: Some("Maintenance".to_owned()),
                notes: None,
                kind: ServiceKind::Repair,
            },
        )
        .expect("update sr");
    assert_eq!(updated_sr.cost_cents, 12_500);

    let updated_odom = db
        .update_odometer_entry(
            odom_id,
            &UpdateOdometerEntry {
                date: "2026-04-05".to_owned(),
                odometer: 15_260,
                notes: None,
            },
        )
        .expect("update odom");
    assert_eq!(updated_odom.odometer, 15_260);

    let updated_fuel = db
        .update_fuel_entry(
            fuel_id,
            &UpdateFuelEntry {
                date: "2026-04-06".to_owned(),
                odometer: Some(15_410),
                fuel_milliunits: 12_500,
                cost_cents: 4750,
                is_full_tank: false,
                missed_fill_up: true,
                notes: Some("Partial fill".to_owned()),
            },
        )
        .expect("update fuel");
    assert!(!updated_fuel.is_full_tank);
    assert!(updated_fuel.missed_fill_up);

    let updated_rule = db
        .update_maintenance_rule(
            rule_id,
            &UpdateMaintenanceRule {
                name: "Full Synthetic Oil".to_owned(),
                interval_odometer: Some(7500),
                interval_days: Some(365),
                last_completed_date: Some("2026-04-02".to_owned()),
                last_completed_odometer: Some(15_010),
                notes: Some("Updated interval".to_owned()),
                notifications_enabled: false,
                countdown_display: CountdownDisplay::Days,
                calendar_interval_value: None,
                calendar_interval_unit: None,
                calendar_anchor_date: None,
                reminder_lead_days: None,
            },
        )
        .expect("update rule");
    assert_eq!(updated_rule.interval_odometer, Some(7500));
    assert!(!updated_rule.notifications_enabled);
    assert_eq!(updated_rule.countdown_display, CountdownDisplay::Days);

    let updated_mod = db
        .update_modification(
            mod_id,
            &UpdateModification {
                part_name: "Crossbars + Wind Fairing".to_owned(),
                brand: Some("Thule".to_owned()),
                category: "Exterior".to_owned(),
                install_date: "2026-04-07".to_owned(),
                install_odometer: Some(15_425),
                cost_cents: 51_000,
                notes: Some("Installed wind fairing".to_owned()),
                maintenance_rule_id: None,
            },
        )
        .expect("update mod");
    assert_eq!(updated_mod.cost_cents, 51_000);
    assert_eq!(
        db.build_cost_summary(vehicle_id)
            .expect("build cost summary")
            .total_cost_cents,
        51_000
    );

    db.delete_service_record(sr_id).expect("delete sr");
    db.delete_odometer_entry(odom_id).expect("delete odom");
    db.delete_fuel_entry(fuel_id).expect("delete fuel");
    db.delete_maintenance_rule(rule_id).expect("delete rule");
    db.delete_modification(mod_id).expect("delete mod");
    db.delete_vehicle(equipment_id).expect("delete equipment");
    db.delete_vehicle(vehicle_id).expect("delete vehicle");

    assert!(db.list_vehicles().expect("list vehicles").is_empty());
    assert!(matches!(
        db.get_vehicle(vehicle_id),
        Err(OpenDiffError::NotFound {
            entity: "Vehicle",
            ..
        })
    ));
    assert_no_sidecars(&db_path);
}

#[test]
fn file_backed_foreign_key_cascade_and_validation_rejections() {
    let dir = tempdir().expect("create tempdir");
    let db_path = dir.path().join("fk_and_validation.sqlite");
    let db = Database::open(&db_path).expect("open db");

    // Out-of-range Some(year) should fail validation without persisting.
    let bad_year = db.create_vehicle(&NewVehicle {
        year: Some(1800),
        make: "Ford".to_owned(),
        model: "Model T".to_owned(),
        license_plate: None,
        vin: None,
        notes: None,
        icon: DEFAULT_VEHICLE_ICON.to_owned(),
        color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
    });
    assert!(matches!(
        bad_year,
        Err(OpenDiffError::Validation { field: "year", .. })
    ));
    assert!(db.list_vehicles().expect("list vehicles").is_empty());

    let v = db
        .create_vehicle(&NewVehicle {
            year: Some(2022),
            make: "Ford".to_owned(),
            model: "Maverick".to_owned(),
            license_plate: None,
            vin: None,
            notes: None,
            icon: "truck".to_owned(),
            color_hex: "#2563EB".to_owned(),
        })
        .expect("create vehicle");

    // Validation rejections should fail without writing rows.
    let bad_date = db.create_service_record(&NewServiceRecord {
        vehicle_id: v.id,
        date: "2026-02-30".to_owned(),
        odometer: 10_000,
        description: "Brake inspection".to_owned(),
        cost_cents: 2500,
        category: None,
        notes: None,
        kind: ServiceKind::Service,
    });
    assert!(matches!(bad_date, Err(OpenDiffError::InvalidDate { .. })));

    let neg_cost = db.create_fuel_entry(&NewFuelEntry {
        vehicle_id: v.id,
        date: "2026-05-10".to_owned(),
        odometer: Some(10_200),
        fuel_milliunits: 10_000,
        cost_cents: -100,
        is_full_tank: true,
        missed_fill_up: false,
        notes: None,
    });
    assert!(matches!(
        neg_cost,
        Err(OpenDiffError::NegativeValue {
            field: "cost_cents",
            ..
        })
    ));

    let neg_odom = db.create_odometer_entry(&NewOdometerEntry {
        vehicle_id: v.id,
        date: "2026-05-11".to_owned(),
        odometer: -5,
        notes: None,
    });
    assert!(matches!(
        neg_odom,
        Err(OpenDiffError::NegativeValue {
            field: "odometer",
            ..
        })
    ));

    let bad_mod = db.create_modification(&NewModification {
        vehicle_id: v.id,
        part_name: "Tonneau Cover".to_owned(),
        brand: Some("BakFlip".to_owned()),
        category: "Exterior".to_owned(),
        install_date: "05/11/2026".to_owned(),
        install_odometer: None,
        cost_cents: 95_000,
        notes: None,
        maintenance_rule_id: None,
    });
    assert!(matches!(bad_mod, Err(OpenDiffError::InvalidDate { .. })));

    assert!(db.list_service_records(v.id).expect("list sr").is_empty());
    assert!(db.list_fuel_entries(v.id).expect("list fuel").is_empty());
    assert!(
        db.list_odometer_entries(v.id)
            .expect("list odom")
            .is_empty()
    );
    assert!(db.list_modifications(v.id).expect("list mods").is_empty());

    // Insert valid children, then delete vehicle and verify cascade.
    let sr = db
        .create_service_record(&NewServiceRecord {
            vehicle_id: v.id,
            date: "2026-05-12".to_owned(),
            odometer: 10_500,
            description: "Tire rotation".to_owned(),
            cost_cents: 0,
            category: None,
            notes: None,
            kind: ServiceKind::Service,
        })
        .expect("create sr");
    let odom = db
        .create_odometer_entry(&NewOdometerEntry {
            vehicle_id: v.id,
            date: "2026-05-12".to_owned(),
            odometer: 10_500,
            notes: None,
        })
        .expect("create odom");
    let fuel = db
        .create_fuel_entry(&NewFuelEntry {
            vehicle_id: v.id,
            date: "2026-05-12".to_owned(),
            odometer: Some(10_500),
            fuel_milliunits: 11_000,
            cost_cents: 3800,
            is_full_tank: true,
            missed_fill_up: false,
            notes: None,
        })
        .expect("create fuel");
    let rule = db
        .create_maintenance_rule(&NewMaintenanceRule {
            vehicle_id: v.id,
            name: "Air Filter".to_owned(),
            interval_odometer: Some(15_000),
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
        })
        .expect("create rule");
    let modification = db
        .create_modification(&NewModification {
            vehicle_id: v.id,
            part_name: "All-Weather Floor Mats".to_owned(),
            brand: Some("TuxMat".to_owned()),
            category: "Interior".to_owned(),
            install_date: "2026-05-12".to_owned(),
            install_odometer: Some(10_500),
            cost_cents: 21_500,
            notes: None,
            maintenance_rule_id: None,
        })
        .expect("create modification");

    db.delete_vehicle(v.id).expect("cascade delete vehicle");

    assert!(matches!(
        db.get_service_record(sr.id),
        Err(OpenDiffError::NotFound {
            entity: "ServiceRecord",
            ..
        })
    ));
    assert!(matches!(
        db.get_odometer_entry(odom.id),
        Err(OpenDiffError::NotFound {
            entity: "OdometerEntry",
            ..
        })
    ));
    assert!(matches!(
        db.get_fuel_entry(fuel.id),
        Err(OpenDiffError::NotFound {
            entity: "FuelEntry",
            ..
        })
    ));
    assert!(matches!(
        db.get_maintenance_rule(rule.id),
        Err(OpenDiffError::NotFound {
            entity: "MaintenanceRule",
            ..
        })
    ));
    assert!(matches!(
        db.get_modification(modification.id),
        Err(OpenDiffError::NotFound {
            entity: "Modification",
            ..
        })
    ));
    assert_no_sidecars(&db_path);
}

#[test]
fn file_backed_maintenance_evaluation_and_fuel_economy_pipeline() {
    let dir = tempdir().expect("create tempdir");
    let db_path = dir.path().join("analytics.sqlite");

    let vehicle_id = {
        let db = Database::open(&db_path).expect("open db");
        let v = db
            .create_vehicle(&NewVehicle {
                year: Some(2022),
                make: "Toyota".to_owned(),
                model: "Camry".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: DEFAULT_VEHICLE_ICON.to_owned(),
                color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
            })
            .expect("create vehicle");

        // Service at 20_000
        db.create_service_record(&NewServiceRecord {
            vehicle_id: v.id,
            date: "2026-01-01".to_owned(),
            odometer: 20_000,
            description: "20k service".to_owned(),
            cost_cents: 15_000,
            category: None,
            notes: None,
            kind: ServiceKind::Service,
        })
        .expect("sr");

        // Fuel logs: baseline full -> partial -> full (400 mi / 15 gal = 26.67) -> missed full -> full (300 mi / 10 gal = 30.00)
        db.create_fuel_entry(&NewFuelEntry {
            vehicle_id: v.id,
            date: "2026-01-01".to_owned(),
            odometer: Some(20_000),
            fuel_milliunits: 10_000,
            cost_cents: 3500,
            is_full_tank: true,
            missed_fill_up: false,
            notes: None,
        })
        .expect("f1");
        db.create_fuel_entry(&NewFuelEntry {
            vehicle_id: v.id,
            date: "2026-01-10".to_owned(),
            odometer: Some(20_180),
            fuel_milliunits: 5_000,
            cost_cents: 1800,
            is_full_tank: false,
            missed_fill_up: false,
            notes: None,
        })
        .expect("f2");
        db.create_fuel_entry(&NewFuelEntry {
            vehicle_id: v.id,
            date: "2026-01-20".to_owned(),
            odometer: Some(20_400),
            fuel_milliunits: 10_000,
            cost_cents: 3600,
            is_full_tank: true,
            missed_fill_up: false,
            notes: None,
        })
        .expect("f3");
        db.create_fuel_entry(&NewFuelEntry {
            vehicle_id: v.id,
            date: "2026-02-05".to_owned(),
            odometer: Some(21_000),
            fuel_milliunits: 12_000,
            cost_cents: 4200,
            is_full_tank: true,
            missed_fill_up: true,
            notes: None,
        })
        .expect("f4");
        db.create_fuel_entry(&NewFuelEntry {
            vehicle_id: v.id,
            date: "2026-02-15".to_owned(),
            odometer: Some(21_300),
            fuel_milliunits: 10_000,
            cost_cents: 3500,
            is_full_tank: true,
            missed_fill_up: false,
            notes: None,
        })
        .expect("f5");

        // Odometer entry higher than fuel/service -> 24_700
        db.create_odometer_entry(&NewOdometerEntry {
            vehicle_id: v.id,
            date: "2026-05-01".to_owned(),
            odometer: 24_700,
            notes: None,
        })
        .expect("odom");

        // Rules: DueSoon, Overdue, Ok, Unknown
        db.create_maintenance_rule(&NewMaintenanceRule {
            vehicle_id: v.id,
            name: "Oil Change".to_owned(),
            interval_odometer: Some(5000),
            interval_days: Some(180),
            last_completed_date: Some("2026-01-01".to_owned()),
            last_completed_odometer: Some(20_000),
            notes: None,
            notifications_enabled: true,
            countdown_display: CountdownDisplay::Both,
            calendar_interval_value: None,
            calendar_interval_unit: None,
            calendar_anchor_date: None,
            reminder_lead_days: None,
        })
        .expect("rule 1");
        db.create_maintenance_rule(&NewMaintenanceRule {
            vehicle_id: v.id,
            name: "Wiper Blades".to_owned(),
            interval_odometer: None,
            interval_days: Some(90),
            last_completed_date: Some("2026-01-01".to_owned()),
            last_completed_odometer: None,
            notes: None,
            notifications_enabled: true,
            countdown_display: CountdownDisplay::Days,
            calendar_interval_value: None,
            calendar_interval_unit: None,
            calendar_anchor_date: None,
            reminder_lead_days: None,
        })
        .expect("rule 2");
        db.create_maintenance_rule(&NewMaintenanceRule {
            vehicle_id: v.id,
            name: "Transmission Fluid".to_owned(),
            interval_odometer: Some(60_000),
            interval_days: None,
            last_completed_date: None,
            last_completed_odometer: None,
            notes: None,
            notifications_enabled: true,
            countdown_display: CountdownDisplay::Miles,
            calendar_interval_value: None,
            calendar_interval_unit: None,
            calendar_anchor_date: None,
            reminder_lead_days: None,
        })
        .expect("rule 3");

        v.id
    };

    // Reopen from disk and evaluate
    let db = Database::open(&db_path).expect("reopen db");
    assert_eq!(db.current_odometer(vehicle_id).expect("odom"), Some(24_700));

    let evals = db
        .evaluate_maintenance(vehicle_id, "2026-05-01", None)
        .expect("evaluate");
    assert_eq!(evals.len(), 3);
    assert_eq!(evals[0].status, DueStatus::DueSoon);
    assert_eq!(evals[0].odometer_remaining, Some(300));
    assert_eq!(evals[1].status, DueStatus::Overdue);
    assert!(evals[1].days_remaining.expect("days") < 0);
    // Rule 3 was created with last_completed_odometer = None on a vehicle with current_odometer 24_700,
    // so it auto-anchored to 24_700 and starts counting down from 60_000 mi.
    assert_eq!(evals[2].status, DueStatus::Ok);
    assert_eq!(evals[2].rule.last_completed_odometer, Some(24_700));
    assert_eq!(evals[2].odometer_remaining, Some(60_000));

    // Verify a mileage rule on a vehicle with no odometer remains Unknown until an odometer is logged.
    let no_odom_vehicle = db
        .create_vehicle(&NewVehicle {
            year: Some(2025),
            make: "Honda".to_owned(),
            model: "Civic".to_owned(),
            license_plate: None,
            vin: None,
            notes: None,
            icon: DEFAULT_VEHICLE_ICON.to_owned(),
            color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
        })
        .expect("create no-odom vehicle");
    db.create_maintenance_rule(&NewMaintenanceRule {
        vehicle_id: no_odom_vehicle.id,
        name: "Spark Plugs".to_owned(),
        interval_odometer: Some(60_000),
        interval_days: None,
        last_completed_date: None,
        last_completed_odometer: None,
        notes: None,
        notifications_enabled: true,
        countdown_display: CountdownDisplay::Miles,
        calendar_interval_value: None,
        calendar_interval_unit: None,
        calendar_anchor_date: None,
        reminder_lead_days: None,
    })
    .expect("create unanchored rule");
    let unanchored_evals = db
        .evaluate_maintenance(no_odom_vehicle.id, "2026-05-01", None)
        .expect("eval unanchored");
    assert_eq!(unanchored_evals[0].status, DueStatus::Unknown);
    assert_eq!(unanchored_evals[0].odometer_remaining, None);

    // Logging first odometer anchors the rule to 10_000; logging a second counts down to 57_750.
    db.create_odometer_entry(&NewOdometerEntry {
        vehicle_id: no_odom_vehicle.id,
        date: "2026-05-02".to_owned(),
        odometer: 10_000,
        notes: None,
    })
    .expect("first no-odom odometer");
    let after_first = db
        .evaluate_maintenance(no_odom_vehicle.id, "2026-05-02", None)
        .expect("eval first");
    assert_eq!(after_first[0].rule.last_completed_odometer, Some(10_000));
    assert_eq!(after_first[0].odometer_remaining, Some(60_000));

    db.create_odometer_entry(&NewOdometerEntry {
        vehicle_id: no_odom_vehicle.id,
        date: "2026-05-10".to_owned(),
        odometer: 12_250,
        notes: None,
    })
    .expect("second no-odom odometer");
    let after_second = db
        .evaluate_maintenance(no_odom_vehicle.id, "2026-05-10", None)
        .expect("eval second");
    assert_eq!(after_second[0].rule.last_completed_odometer, Some(10_000));
    assert_eq!(after_second[0].odometer_remaining, Some(57_750));

    db.delete_vehicle(no_odom_vehicle.id)
        .expect("cleanup no-odom vehicle");

    let stats = db.fuel_economy_stats(vehicle_id).expect("fuel stats");
    assert_eq!(stats.entry_count, 5);
    assert_eq!(stats.segments.len(), 2);
    assert_eq!(stats.segments[0].economy_hundredths, Some(2667));
    assert_eq!(stats.segments[1].economy_hundredths, Some(3000));
    // Overall: (400 + 300) / (15.000 + 10.000) = 700 / 25.000 = 28.00 -> 2800
    assert_eq!(stats.overall_economy_hundredths, Some(2800));

    let bootstrap = db
        .app_bootstrap_snapshot_as_of(Some(vehicle_id), "2026-05-01")
        .expect("bootstrap snapshot");
    assert_eq!(bootstrap.vehicles.len(), 1);
    let active = bootstrap
        .active_snapshot
        .expect("active dashboard snapshot");
    assert_eq!(active.vehicle.id, vehicle_id);
    assert_eq!(active.current_odometer, Some(24_700));
    assert_eq!(active.maintenance_statuses, evals);
    assert_eq!(active.fuel_stats, stats);
    assert_eq!(active.fuel_entries.len(), 5);
    assert_eq!(active.service_records.len(), 1);
    assert_eq!(active.odometer_entries.len(), 1);

    assert_no_sidecars(&db_path);
}

#[test]
fn file_backed_lubelogger_csv_import_transactional_and_idempotent() {
    let dir = tempdir().expect("create tempdir");
    let db_path = dir.path().join("import.sqlite");
    let service_csv_path = dir.path().join("service.csv");
    let fuel_csv_path = dir.path().join("fuel.csv");
    let bad_fuel_csv_path = dir.path().join("bad_fuel.csv");

    fs::write(
        &service_csv_path,
        "\u{feff}Date,Odometer,Description,Cost,Tags,Notes\n\
         3/1/2026,\"45,000\",Oil Change,\"$1,234.56\",Maintenance,Full synthetic\n\
         2026-03-15,45200,Air Filter,,Maintenance,\n",
    )
    .expect("write service csv");

    fs::write(
        &fuel_csv_path,
        "Date,Odometer,FuelConsumed,Cost,IsFillToFull,MissedFuelUp,Notes\n\
         03/01/2026,45000,13.45,$47.25,True,False,Shell\n\
         03/10/2026,45350,12.50,$44.00,1,0,\n",
    )
    .expect("write fuel csv");

    fs::write(
        &bad_fuel_csv_path,
        "Date,Odometer,FuelConsumed,Cost,IsFillToFull,MissedFuelUp,Notes\n\
         03/20/2026,45700,11.00,$39.60,True,False,Valid row before failure\n\
         03/25/2026,46000,10.00,not-a-cost,True,False,Malformed row\n",
    )
    .expect("write bad fuel csv");

    let vehicle_id = {
        let mut db = Database::open(&db_path).expect("open db");
        let v = db
            .create_vehicle(&NewVehicle {
                year: Some(2021),
                make: "Subaru".to_owned(),
                model: "Outback".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: DEFAULT_VEHICLE_ICON.to_owned(),
                color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
            })
            .expect("create vehicle");

        let sr_summary = db
            .import_lubelogger_csv_file(v.id, &service_csv_path, None)
            .expect("import service csv");
        assert_eq!(
            sr_summary,
            ImportSummary {
                kind: ImportKind::Service,
                imported_count: 2,
                skipped_duplicates: 0,
            }
        );

        let fuel_summary = db
            .import_lubelogger_csv_file(v.id, &fuel_csv_path, Some(ImportKind::Fuel))
            .expect("import fuel csv");
        assert_eq!(
            fuel_summary,
            ImportSummary {
                kind: ImportKind::Fuel,
                imported_count: 2,
                skipped_duplicates: 0,
            }
        );

        // Re-importing the exact same files skips all existing rows.
        let sr_reimport = db
            .import_lubelogger_csv_file(v.id, &service_csv_path, None)
            .expect("reimport service csv");
        assert_eq!(
            sr_reimport,
            ImportSummary {
                kind: ImportKind::Service,
                imported_count: 0,
                skipped_duplicates: 2,
            }
        );

        let fuel_reimport = db
            .import_lubelogger_csv_file(v.id, &fuel_csv_path, None)
            .expect("reimport fuel csv");
        assert_eq!(
            fuel_reimport,
            ImportSummary {
                kind: ImportKind::Fuel,
                imported_count: 0,
                skipped_duplicates: 2,
            }
        );

        // A CSV containing a malformed row rolls back the entire transaction,
        // leaving previously persisted rows intact and inserting none from the bad file.
        let err = db
            .import_lubelogger_csv_file(v.id, &bad_fuel_csv_path, None)
            .expect_err("malformed row should roll back import");
        assert!(matches!(err, OpenDiffError::CsvImport { row: 3, .. }));
        assert_no_sidecars(&db_path);

        v.id
    };

    // Reopen from disk and confirm counts, values, and zero sidecars.
    let db = Database::open(&db_path).expect("reopen db");
    let services = db.list_service_records(vehicle_id).expect("list services");
    assert_eq!(services.len(), 2);
    assert_eq!(services[1].date, "2026-03-01");
    assert_eq!(services[1].cost_cents, 123_456);
    assert_eq!(services[0].cost_cents, 0);

    let fuels = db.list_fuel_entries(vehicle_id).expect("list fuel");
    assert_eq!(fuels.len(), 2);
    assert_eq!(fuels[0].odometer, Some(45_350));
    assert_eq!(fuels[1].fuel_milliunits, 13_450);

    let md_export = db
        .export_vehicle_markdown_as_of(vehicle_id, "2026-03-20")
        .expect("export markdown on disk db");
    assert!(md_export.contains("# Vehicle Build & Service Sheet:"));
    assert!(md_export.contains(",234.56"));

    let json_export = db
        .export_vehicle_json(vehicle_id)
        .expect("export json on disk db");
    let bundle: opendiff_core::VehicleExportBundle =
        serde_json::from_str(&json_export).expect("parse exported json bundle");
    assert_eq!(bundle.service_records.len(), 2);
    assert_eq!(bundle.fuel_entries.len(), 2);

    let pdf_export = db
        .export_vehicle_pdf_as_of(vehicle_id, "2026-03-20")
        .expect("export pdf on disk db");
    assert!(pdf_export.starts_with(b"%PDF-1.4\n"));
    assert!(pdf_export.ends_with(b"%%EOF\n"));

    assert_no_sidecars(&db_path);
}

#[test]
fn file_backed_v2_to_v3_migration_preserves_data_and_links_rules() {
    let dir = tempdir().expect("create tempdir");
    let db_path = dir.path().join("v2_to_v3.sqlite");

    let (vehicle_id, existing_mod_id) = {
        let conn = Connection::open(&db_path).expect("open raw v2 sqlite");
        conn.execute_batch(
            "PRAGMA journal_mode = DELETE;
             PRAGMA synchronous = FULL;
             PRAGMA foreign_keys = ON;

             CREATE TABLE vehicles (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 year INTEGER,
                 make TEXT NOT NULL,
                 model TEXT NOT NULL,
                 license_plate TEXT,
                 vin TEXT,
                 notes TEXT
             );
             CREATE TABLE service_records (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 description TEXT NOT NULL,
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 category TEXT,
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE odometer_entries (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE fuel_entries (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 fuel_milliunits INTEGER NOT NULL CHECK (fuel_milliunits >= 0),
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 is_full_tank INTEGER NOT NULL CHECK (is_full_tank IN (0, 1)),
                 missed_fill_up INTEGER NOT NULL DEFAULT 0 CHECK (missed_fill_up IN (0, 1)),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE maintenance_rules (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 name TEXT NOT NULL,
                 interval_odometer INTEGER CHECK (interval_odometer IS NULL OR interval_odometer > 0),
                 interval_days INTEGER CHECK (interval_days IS NULL OR interval_days > 0),
                 last_completed_date TEXT,
                 last_completed_odometer INTEGER CHECK (last_completed_odometer IS NULL OR last_completed_odometer >= 0),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE modifications (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 part_name TEXT NOT NULL,
                 brand TEXT,
                 category TEXT NOT NULL,
                 install_date TEXT NOT NULL,
                 install_odometer INTEGER CHECK (install_odometer IS NULL OR install_odometer >= 0),
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 notes TEXT,
                 created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
                 updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE INDEX idx_modifications_vehicle_install_date
                 ON modifications(vehicle_id, install_date DESC);
             PRAGMA user_version = 2;",
        )
        .expect("create v2 schema");

        conn.execute(
            "INSERT INTO vehicles (id, year, make, model) VALUES (1, 2022, 'Subaru', 'WRX')",
            [],
        )
        .expect("insert vehicle");
        conn.execute(
            "INSERT INTO modifications (id, vehicle_id, part_name, brand, category, install_date, install_odometer, cost_cents, notes)
             VALUES (10, 1, 'Brake Lines', 'StopTech', 'Brakes', '2026-01-15', 18000, 14500, 'Stainless')",
            [],
        )
        .expect("insert v2 mod");
        assert_eq!(
            conn.query_row("PRAGMA user_version;", [], |r| r.get::<_, u32>(0))
                .expect("v2 version"),
            2
        );
        (1i64, 10i64)
    };
    assert_no_sidecars(&db_path);

    let (linked_mod_id, linked_rule_id) = {
        let db = Database::open(&db_path).expect("open and migrate v2->latest");
        let status = db.pragma_status().expect("pragmas");
        assert_eq!(status.user_version, CURRENT_SCHEMA_VERSION);
        assert_eq!(status.journal_mode.to_lowercase(), "delete");
        assert_eq!(status.synchronous, 2);
        assert!(status.foreign_keys);

        let preserved = db
            .get_modification(existing_mod_id)
            .expect("preserved v2 mod");
        assert_eq!(preserved.part_name, "Brake Lines");
        assert_eq!(preserved.maintenance_rule_id, None);

        let (created_mod, created_rule) = db
            .create_modification_with_rule(
                NewModification {
                    vehicle_id,
                    part_name: "Cobb Accessport Intake".to_owned(),
                    brand: Some("Cobb".to_owned()),
                    category: "Engine".to_owned(),
                    install_date: "2026-02-01".to_owned(),
                    install_odometer: Some(18_500),
                    cost_cents: 42_000,
                    notes: Some("Clean cone filter".to_owned()),
                    maintenance_rule_id: None,
                },
                Some(NewLinkedMaintenanceRule {
                    service_type: Some("Clean Intake Filter".to_owned()),
                    interval_miles: Some(15_000),
                    interval_months: Some(12),
                    notes: Some("Re-oil filter".to_owned()),
                    countdown_display: CountdownDisplay::Both,
                }),
            )
            .expect("create linked modification on migrated db");

        let rule = created_rule.expect("linked rule created");
        assert_eq!(created_mod.maintenance_rule_id, Some(rule.id));
        assert_eq!(rule.interval_days, Some(360));
        assert_no_sidecars(&db_path);
        (created_mod.id, rule.id)
    };

    // Reopen repeatedly to verify migration idempotency and ON DELETE SET NULL on disk.
    for _ in 0..2 {
        let db = Database::open(&db_path).expect("reopen migrated db");
        assert_eq!(
            db.schema_version().expect("version"),
            CURRENT_SCHEMA_VERSION
        );
        let linked = db.get_modification(linked_mod_id).expect("get linked mod");
        assert_eq!(linked.maintenance_rule_id, Some(linked_rule_id));
        assert_no_sidecars(&db_path);
    }

    let db = Database::open(&db_path).expect("open to delete rule");
    db.delete_maintenance_rule(linked_rule_id)
        .expect("delete rule");
    let unlinked = db.get_modification(linked_mod_id).expect("mod remains");
    assert_eq!(unlinked.maintenance_rule_id, None);
    assert_no_sidecars(&db_path);
}

#[test]
fn mod_odometer_propagates_to_current_odometer_and_maintenance_on_create_edit_delete() {
    let dir = tempdir().expect("create tempdir");
    let db_path = dir.path().join("mod_odometer.sqlite");

    let db = Database::open(&db_path).expect("open db");
    let v = db
        .create_vehicle(&NewVehicle {
            year: Some(2019),
            make: "Honda".to_owned(),
            model: "Civic Si".to_owned(),
            license_plate: None,
            vin: None,
            notes: None,
            icon: "coupe".to_owned(),
            color_hex: "#DC2626".to_owned(),
        })
        .expect("create vehicle");

    db.create_odometer_entry(&NewOdometerEntry {
        vehicle_id: v.id,
        date: "2026-01-01".to_owned(),
        odometer: 45_000,
        notes: None,
    })
    .expect("baseline odometer");

    db.create_maintenance_rule(&NewMaintenanceRule {
        vehicle_id: v.id,
        name: "Spark Plugs".to_owned(),
        interval_odometer: Some(50_000),
        interval_days: None,
        last_completed_date: Some("2026-01-01".to_owned()),
        last_completed_odometer: Some(45_000),
        notes: None,
        notifications_enabled: true,
        countdown_display: CountdownDisplay::Both,
        calendar_interval_value: None,
        calendar_interval_unit: None,
        calendar_anchor_date: None,
        reminder_lead_days: None,
    })
    .expect("create rule");

    assert_eq!(db.current_odometer(v.id).expect("curr"), Some(45_000));
    let before = db
        .evaluate_maintenance(v.id, "2026-02-01", None)
        .expect("eval before");
    assert_eq!(before[0].status, DueStatus::Ok);
    assert_eq!(before[0].odometer_remaining, Some(50_000));

    // Logging a 100,000 mi Modification immediately advances current_odometer and flips maintenance Overdue.
    let mod_100k = db
        .create_modification(&NewModification {
            vehicle_id: v.id,
            part_name: "Timing Chain Kit".to_owned(),
            brand: Some("Honda OEM".to_owned()),
            category: "Engine".to_owned(),
            install_date: "2026-03-01".to_owned(),
            install_odometer: Some(100_000),
            cost_cents: 62_000,
            notes: None,
            maintenance_rule_id: None,
        })
        .expect("create 100k mod");

    assert_eq!(
        db.current_odometer(v.id).expect("curr after mod"),
        Some(100_000)
    );
    let after_create = db
        .evaluate_maintenance(v.id, "2026-03-01", None)
        .expect("eval after create");
    assert_eq!(after_create[0].status, DueStatus::Overdue);
    assert_eq!(after_create[0].odometer_remaining, Some(-5_000));

    // Updating the modification's odometer recalculates immediately.
    db.update_modification(
        mod_100k.id,
        &UpdateModification {
            part_name: mod_100k.part_name.clone(),
            brand: mod_100k.brand.clone(),
            category: mod_100k.category.clone(),
            install_date: mod_100k.install_date.clone(),
            install_odometer: Some(94_800),
            cost_cents: mod_100k.cost_cents,
            notes: mod_100k.notes.clone(),
            maintenance_rule_id: mod_100k.maintenance_rule_id,
        },
    )
    .expect("update mod odom");
    assert_eq!(
        db.current_odometer(v.id).expect("curr after update"),
        Some(94_800)
    );
    let after_update = db
        .evaluate_maintenance(v.id, "2026-03-01", None)
        .expect("eval after update");
    assert_eq!(after_update[0].status, DueStatus::DueSoon);
    assert_eq!(after_update[0].odometer_remaining, Some(200));

    // Deleting the modification falls back to the 45,000 mi baseline.
    db.delete_modification(mod_100k.id).expect("delete mod");
    assert_eq!(
        db.current_odometer(v.id).expect("curr after delete"),
        Some(45_000)
    );
    let after_delete = db
        .evaluate_maintenance(v.id, "2026-03-01", None)
        .expect("eval after delete");
    assert_eq!(after_delete[0].status, DueStatus::Ok);
    assert_no_sidecars(&db_path);
}

#[test]
fn file_backed_portability_unified_csv_lubelogger_roundtrip_and_json_restore() {
    let dir = tempdir().expect("create tempdir");
    let src_path = dir.path().join("source.sqlite");
    let dst_path = dir.path().join("dest.sqlite");

    let (unified_csv, ll_exports, json_backup) = {
        let src = Database::open(&src_path).expect("open source");
        let car = src
            .create_vehicle(&NewVehicle {
                year: Some(2022),
                make: "Subaru".to_owned(),
                model: "WRX".to_owned(),
                license_plate: Some("WRX-22".to_owned()),
                vin: Some("JF1VBAB64N0000001".to_owned()),
                notes: Some("Daily & track".to_owned()),
                icon: "coupe".to_owned(),
                color_hex: "#2563eb".to_owned(),
            })
            .expect("create vehicle");

        src.create_odometer_entry(&NewOdometerEntry {
            vehicle_id: car.id,
            date: "2026-01-01".to_owned(),
            odometer: 18_000,
            notes: Some("Delivery".to_owned()),
        })
        .expect("odom");
        src.create_fuel_entry(&NewFuelEntry {
            vehicle_id: car.id,
            date: "2026-01-15".to_owned(),
            odometer: Some(18_300),
            fuel_milliunits: 12_500,
            cost_cents: 4_875,
            is_full_tank: true,
            missed_fill_up: false,
            notes: Some("93 octane".to_owned()),
        })
        .expect("fuel");
        src.create_service_record(&NewServiceRecord {
            vehicle_id: car.id,
            date: "2026-02-01".to_owned(),
            odometer: 18_500,
            description: "Oil & Filter".to_owned(),
            cost_cents: 9_500,
            category: Some("Maintenance".to_owned()),
            notes: None,
            kind: ServiceKind::Service,
        })
        .expect("service");
        src.create_service_record(&NewServiceRecord {
            vehicle_id: car.id,
            date: "2026-02-05".to_owned(),
            odometer: 18_700,
            description: "Wheel Bearing".to_owned(),
            cost_cents: 32_500,
            category: Some("Drivetrain".to_owned()),
            notes: None,
            kind: ServiceKind::Repair,
        })
        .expect("repair");
        src.create_modification_with_rule(
            NewModification {
                vehicle_id: car.id,
                part_name: "Brake Pad Kit".to_owned(),
                brand: Some("Ferodo".to_owned()),
                category: "Brakes".to_owned(),
                install_date: "2026-02-15".to_owned(),
                install_odometer: Some(19_000),
                cost_cents: 32_000,
                notes: None,
                maintenance_rule_id: None,
            },
            Some(NewLinkedMaintenanceRule {
                service_type: Some("Pad Inspection".to_owned()),
                interval_miles: Some(10_000),
                interval_months: None,
                notes: None,
                countdown_display: CountdownDisplay::Miles,
            }),
        )
        .expect("mod with rule");

        let unified = src.export_vehicle_unified_csv(car.id).expect("unified csv");
        let ll = src.export_lubelogger_csvs(car.id).expect("lubelogger csvs");
        let json = src.export_vehicle_json(car.id).expect("json backup");
        assert_no_sidecars(&src_path);
        (unified, ll, json)
    };

    assert!(unified_csv.contains("record_type,id,date,odometer,title_or_description"));
    assert!(unified_csv.contains("Brake Pad Kit"));
    assert!(unified_csv.contains("320.00"));

    {
        let mut dst = Database::open(&dst_path).expect("open dest");
        let restored = dst.import_vehicle_json(&json_backup).expect("restore json");
        assert!(restored.created_vehicle);
        assert_eq!(restored.imported_service_records, 2);
        assert_eq!(restored.imported_odometer_entries, 1);
        assert_eq!(restored.imported_fuel_entries, 1);
        assert_eq!(restored.imported_maintenance_rules, 1);
        assert_eq!(restored.imported_modifications, 1);

        let restored_car = dst.get_vehicle(restored.vehicle_id).expect("restored car");
        assert_eq!(restored_car.icon, "coupe");
        assert_eq!(restored_car.color_hex, "#2563EB");

        let rules = dst
            .list_maintenance_rules(restored.vehicle_id)
            .expect("restored rules");
        let mods = dst
            .list_modifications(restored.vehicle_id)
            .expect("restored mods");
        assert_eq!(mods[0].maintenance_rule_id, Some(rules[0].id));
        assert_eq!(
            dst.current_odometer(restored.vehicle_id).expect("odom"),
            Some(19_000)
        );

        let reimported = dst
            .import_vehicle_json(&json_backup)
            .expect("reimport json");
        assert!(!reimported.created_vehicle);
        assert_eq!(reimported.skipped_duplicates, 6);

        let second = dst
            .create_vehicle(&NewVehicle {
                year: Some(2022),
                make: "Subaru".to_owned(),
                model: "WRX CSV".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: DEFAULT_VEHICLE_ICON.to_owned(),
                color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
            })
            .expect("second vehicle");
        assert_eq!(
            dst.import_lubelogger_csv(second.id, ll_exports.fuel_csv.as_bytes(), None)
                .expect("csv fuel")
                .imported_count,
            1
        );
        assert_eq!(
            dst.import_lubelogger_csv(second.id, ll_exports.service_csv.as_bytes(), None)
                .expect("csv service")
                .imported_count,
            1
        );
        assert_eq!(
            dst.import_lubelogger_csv(
                second.id,
                ll_exports.repairs_csv.as_bytes(),
                Some(ImportKind::Repair)
            )
            .expect("csv repairs")
            .imported_count,
            1
        );
        assert_eq!(
            dst.import_lubelogger_csv(second.id, ll_exports.upgrades_csv.as_bytes(), None)
                .expect("csv upgrades")
                .imported_count,
            1
        );
        assert_eq!(
            dst.import_lubelogger_csv(second.id, ll_exports.odometer_csv.as_bytes(), None)
                .expect("csv odometer")
                .imported_count,
            1
        );
        assert_no_sidecars(&dst_path);
    }
    assert_no_sidecars(&dst_path);
}

#[test]
fn file_backed_v3_to_v4_migration_and_optional_fuel_odometer() {
    let dir = tempfile::tempdir().expect("tempdir");
    let db_path = dir.path().join("v3_upgrade.sqlite");

    let vehicle_id = {
        let conn = rusqlite::Connection::open(&db_path).expect("open raw v3 sqlite");
        conn.execute_batch(
            "PRAGMA journal_mode = DELETE;
             PRAGMA synchronous = FULL;
             PRAGMA foreign_keys = ON;
             CREATE TABLE vehicles (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 year INTEGER,
                 make TEXT NOT NULL,
                 model TEXT NOT NULL,
                 license_plate TEXT,
                 vin TEXT,
                 notes TEXT
             );
             CREATE TABLE service_records (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 description TEXT NOT NULL,
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 category TEXT,
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE odometer_entries (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE fuel_entries (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 fuel_milliunits INTEGER NOT NULL CHECK (fuel_milliunits >= 0),
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 is_full_tank INTEGER NOT NULL CHECK (is_full_tank IN (0, 1)),
                 missed_fill_up INTEGER NOT NULL DEFAULT 0 CHECK (missed_fill_up IN (0, 1)),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE maintenance_rules (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 name TEXT NOT NULL,
                 interval_odometer INTEGER CHECK (interval_odometer IS NULL OR interval_odometer > 0),
                 interval_days INTEGER CHECK (interval_days IS NULL OR interval_days > 0),
                 last_completed_date TEXT,
                 last_completed_odometer INTEGER CHECK (last_completed_odometer IS NULL OR last_completed_odometer >= 0),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE modifications (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 part_name TEXT NOT NULL,
                 brand TEXT,
                 category TEXT NOT NULL,
                 install_date TEXT NOT NULL,
                 install_odometer INTEGER CHECK (install_odometer IS NULL OR install_odometer >= 0),
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 notes TEXT,
                 created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
                 updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
                 maintenance_rule_id INTEGER NULL REFERENCES maintenance_rules(id) ON DELETE SET NULL,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             PRAGMA user_version = 3;",
        )
        .expect("create v3 schema");

        conn.execute(
            "INSERT INTO vehicles (id, year, make, model) VALUES (1, 2022, 'Subaru', 'WRX')",
            [],
        )
        .expect("insert v3 vehicle");
        conn.execute(
            "INSERT INTO fuel_entries (id, vehicle_id, date, odometer, fuel_milliunits, cost_cents, is_full_tank, missed_fill_up, notes)
             VALUES (1, 1, '2026-03-01', 35000, 11000, 4200, 1, 0, 'Existing v3 fill')",
            [],
        )
        .expect("insert v3 fuel");
        1i64
    };
    assert_no_sidecars(&db_path);

    let db = Database::open(&db_path).expect("migrate v3->latest");
    let status = db.pragma_status().expect("pragmas");
    assert_eq!(status.user_version, CURRENT_SCHEMA_VERSION);
    assert_eq!(status.journal_mode.to_lowercase(), "delete");
    assert_eq!(status.synchronous, 2);
    assert!(status.foreign_keys);

    let no_odom = db
        .create_fuel_entry(&NewFuelEntry {
            vehicle_id,
            date: "2026-03-10".to_owned(),
            odometer: None,
            fuel_milliunits: 12_500,
            cost_cents: 4_875,
            is_full_tank: true,
            missed_fill_up: false,
            notes: Some("Pump scan without odo".to_owned()),
        })
        .expect("create fuel without odom");
    assert_eq!(no_odom.odometer, None);
    assert_eq!(
        db.current_odometer(vehicle_id).expect("cur odom"),
        Some(35_000)
    );

    let fuels = db.list_fuel_entries(vehicle_id).expect("list fuels");
    assert_eq!(fuels.len(), 2);
    assert_eq!(fuels[0].odometer, None);
    assert_eq!(fuels[1].odometer, Some(35_000));

    // Reopen idempotency
    drop(db);
    let reopened = Database::open(&db_path).expect("reopen migrated db");
    assert_eq!(
        reopened.pragma_status().expect("pragmas").user_version,
        CURRENT_SCHEMA_VERSION
    );
    assert_eq!(
        reopened
            .list_fuel_entries(vehicle_id)
            .expect("list fuels")
            .len(),
        2
    );
    assert_no_sidecars(&db_path);
}

#[test]
fn file_backed_v4_to_v5_migration_preserves_vehicles_and_defaults_appearance() {
    let dir = tempdir().expect("create tempdir");
    let db_path = dir.path().join("v4_upgrade.sqlite");

    let vehicle_id = {
        let conn = Connection::open(&db_path).expect("open raw v4 sqlite");
        conn.execute_batch(
            "PRAGMA journal_mode = DELETE;
             PRAGMA synchronous = FULL;
             PRAGMA foreign_keys = ON;
             CREATE TABLE vehicles (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 year INTEGER,
                 make TEXT NOT NULL,
                 model TEXT NOT NULL,
                 license_plate TEXT,
                 vin TEXT,
                 notes TEXT
             );
             CREATE TABLE service_records (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 description TEXT NOT NULL,
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 category TEXT,
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE odometer_entries (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE fuel_entries (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER CHECK (odometer IS NULL OR odometer >= 0),
                 fuel_milliunits INTEGER NOT NULL CHECK (fuel_milliunits >= 0),
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 is_full_tank INTEGER NOT NULL CHECK (is_full_tank IN (0, 1)),
                 missed_fill_up INTEGER NOT NULL DEFAULT 0 CHECK (missed_fill_up IN (0, 1)),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE maintenance_rules (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 name TEXT NOT NULL,
                 interval_odometer INTEGER CHECK (interval_odometer IS NULL OR interval_odometer > 0),
                 interval_days INTEGER CHECK (interval_days IS NULL OR interval_days > 0),
                 last_completed_date TEXT,
                 last_completed_odometer INTEGER CHECK (last_completed_odometer IS NULL OR last_completed_odometer >= 0),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE modifications (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 part_name TEXT NOT NULL,
                 brand TEXT,
                 category TEXT NOT NULL,
                 install_date TEXT NOT NULL,
                 install_odometer INTEGER CHECK (install_odometer IS NULL OR install_odometer >= 0),
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 notes TEXT,
                 created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
                 updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
                 maintenance_rule_id INTEGER NULL REFERENCES maintenance_rules(id) ON DELETE SET NULL,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             PRAGMA user_version = 4;",
        )
        .expect("create v4 schema");

        conn.execute(
            "INSERT INTO vehicles (id, year, make, model, license_plate, vin, notes)
             VALUES (1, 2020, 'Toyota', 'Tacoma', 'TRD-20', NULL, 'V4 daily truck')",
            [],
        )
        .expect("insert v4 vehicle");
        1i64
    };
    assert_no_sidecars(&db_path);

    {
        let db = Database::open(&db_path).expect("migrate v4->latest");
        let status = db.pragma_status().expect("pragmas");
        assert_eq!(status.user_version, CURRENT_SCHEMA_VERSION);
        assert_eq!(status.journal_mode.to_lowercase(), "delete");
        assert_eq!(status.synchronous, 2);
        assert!(status.foreign_keys);

        let migrated = db.get_vehicle(vehicle_id).expect("get migrated v4 vehicle");
        assert_eq!(migrated.make, "Toyota");
        assert_eq!(migrated.model, "Tacoma");
        assert_eq!(migrated.icon, DEFAULT_VEHICLE_ICON);
        assert_eq!(migrated.color_hex, DEFAULT_VEHICLE_COLOR_HEX);

        let updated = db
            .update_vehicle(
                vehicle_id,
                &UpdateVehicle {
                    year: Some(2020),
                    make: "Toyota".to_owned(),
                    model: "Tacoma".to_owned(),
                    license_plate: Some("TRD-20".to_owned()),
                    vin: None,
                    notes: Some("V4 daily truck".to_owned()),
                    icon: "push_mower".to_owned(),
                    color_hex: "#dc2626".to_owned(),
                },
            )
            .expect("update icon and color_hex");
        assert_eq!(updated.icon, "push_mower");
        assert_eq!(updated.color_hex, "#DC2626");
        assert_no_sidecars(&db_path);
    }

    // Reopen repeatedly to verify migration idempotency and persistence on disk.
    for _ in 0..2 {
        let reopened = Database::open(&db_path).expect("reopen migrated db");
        let status = reopened.pragma_status().expect("pragmas");
        assert_eq!(status.user_version, CURRENT_SCHEMA_VERSION);
        assert_eq!(status.journal_mode.to_lowercase(), "delete");
        assert_eq!(status.synchronous, 2);
        assert!(status.foreign_keys);

        let persisted = reopened
            .get_vehicle(vehicle_id)
            .expect("persisted v5+ vehicle");
        assert_eq!(persisted.icon, "push_mower");
        assert_eq!(persisted.color_hex, "#DC2626");
        assert_no_sidecars(&db_path);
    }
}

#[test]
fn file_backed_v5_to_v6_migration_preserves_rules_and_defaults_notifications_enabled() {
    let dir = tempdir().expect("create tempdir");
    let db_path = dir.path().join("v5_upgrade.sqlite");

    let (vehicle_id, rule_id) = {
        let conn = Connection::open(&db_path).expect("open raw v5 sqlite");
        conn.execute_batch(
            "PRAGMA journal_mode = DELETE;
             PRAGMA synchronous = FULL;
             PRAGMA foreign_keys = ON;
             CREATE TABLE vehicles (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 year INTEGER,
                 make TEXT NOT NULL,
                 model TEXT NOT NULL,
                 license_plate TEXT,
                 vin TEXT,
                 notes TEXT,
                 icon TEXT NOT NULL DEFAULT 'car',
                 color_hex TEXT NOT NULL DEFAULT '#1C1C1E'
             );
             CREATE TABLE service_records (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 description TEXT NOT NULL,
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 category TEXT,
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE odometer_entries (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE fuel_entries (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER CHECK (odometer IS NULL OR odometer >= 0),
                 fuel_milliunits INTEGER NOT NULL CHECK (fuel_milliunits >= 0),
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 is_full_tank INTEGER NOT NULL CHECK (is_full_tank IN (0, 1)),
                 missed_fill_up INTEGER NOT NULL DEFAULT 0 CHECK (missed_fill_up IN (0, 1)),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE maintenance_rules (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 name TEXT NOT NULL,
                 interval_odometer INTEGER CHECK (interval_odometer IS NULL OR interval_odometer > 0),
                 interval_days INTEGER CHECK (interval_days IS NULL OR interval_days > 0),
                 last_completed_date TEXT,
                 last_completed_odometer INTEGER CHECK (last_completed_odometer IS NULL OR last_completed_odometer >= 0),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE modifications (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 part_name TEXT NOT NULL,
                 brand TEXT,
                 category TEXT NOT NULL,
                 install_date TEXT NOT NULL,
                 install_odometer INTEGER CHECK (install_odometer IS NULL OR install_odometer >= 0),
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 notes TEXT,
                 created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
                 updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
                 maintenance_rule_id INTEGER NULL REFERENCES maintenance_rules(id) ON DELETE SET NULL,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             PRAGMA user_version = 5;",
        )
        .expect("create v5 schema");

        conn.execute(
            "INSERT INTO vehicles (id, year, make, model, license_plate, vin, notes, icon, color_hex)
             VALUES (1, 2021, 'Subaru', 'Outback', 'OB-21', NULL, 'V5 wagon', 'suv', '#16A34A')",
            [],
        )
        .expect("insert v5 vehicle");
        conn.execute(
            "INSERT INTO maintenance_rules (id, vehicle_id, name, interval_odometer, interval_days, last_completed_date, last_completed_odometer, notes)
             VALUES (7, 1, 'Oil Change', 5000, 180, '2026-01-01', 40000, '0W-20')",
            [],
        )
        .expect("insert v5 rule");
        (1i64, 7i64)
    };
    assert_no_sidecars(&db_path);

    {
        let db = Database::open(&db_path).expect("migrate v5->latest");
        let status = db.pragma_status().expect("pragmas");
        assert_eq!(status.user_version, CURRENT_SCHEMA_VERSION);
        assert_eq!(status.journal_mode.to_lowercase(), "delete");
        assert_eq!(status.synchronous, 2);
        assert!(status.foreign_keys);

        let migrated_rule = db
            .get_maintenance_rule(rule_id)
            .expect("get migrated v5 rule");
        assert_eq!(migrated_rule.vehicle_id, vehicle_id);
        assert_eq!(migrated_rule.name, "Oil Change");
        assert!(migrated_rule.notifications_enabled);

        let updated_rule = db
            .update_maintenance_rule(
                rule_id,
                &UpdateMaintenanceRule {
                    name: migrated_rule.name,
                    interval_odometer: migrated_rule.interval_odometer,
                    interval_days: migrated_rule.interval_days,
                    last_completed_date: migrated_rule.last_completed_date,
                    last_completed_odometer: migrated_rule.last_completed_odometer,
                    notes: migrated_rule.notes,
                    notifications_enabled: false,
                    countdown_display: migrated_rule.countdown_display,
                    calendar_interval_value: None,
                    calendar_interval_unit: None,
                    calendar_anchor_date: None,
                    reminder_lead_days: None,
                },
            )
            .expect("disable notifications on rule");
        assert!(!updated_rule.notifications_enabled);
        assert_no_sidecars(&db_path);
    }

    // Reopen repeatedly to verify v6 migration idempotency and persistence on disk.
    for _ in 0..2 {
        let reopened = Database::open(&db_path).expect("reopen v6 db");
        let status = reopened.pragma_status().expect("pragmas");
        assert_eq!(status.user_version, CURRENT_SCHEMA_VERSION);
        assert_eq!(status.journal_mode.to_lowercase(), "delete");
        assert_eq!(status.synchronous, 2);
        assert!(status.foreign_keys);

        let persisted = reopened
            .get_maintenance_rule(rule_id)
            .expect("persisted v6 rule");
        assert!(!persisted.notifications_enabled);
        assert_no_sidecars(&db_path);
    }
}

#[test]
fn file_backed_v6_to_v7_migration_preserves_service_records_and_defaults_kind() {
    let dir = tempdir().expect("create tempdir");
    let db_path = dir.path().join("v6_upgrade.sqlite");

    let (vehicle_id, record_id) = {
        let conn = Connection::open(&db_path).expect("open raw v6 sqlite");
        conn.execute_batch(
            "PRAGMA journal_mode = DELETE;
             PRAGMA synchronous = FULL;
             PRAGMA foreign_keys = ON;
             CREATE TABLE vehicles (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 year INTEGER,
                 make TEXT NOT NULL,
                 model TEXT NOT NULL,
                 license_plate TEXT,
                 vin TEXT,
                 notes TEXT,
                 icon TEXT NOT NULL DEFAULT 'sedan',
                 color_hex TEXT NOT NULL DEFAULT '#1C1C1E'
             );
             CREATE TABLE service_records (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 description TEXT NOT NULL,
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 category TEXT,
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE odometer_entries (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE fuel_entries (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER CHECK (odometer IS NULL OR odometer >= 0),
                 fuel_milliunits INTEGER NOT NULL CHECK (fuel_milliunits >= 0),
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 is_full_tank INTEGER NOT NULL CHECK (is_full_tank IN (0, 1)),
                 missed_fill_up INTEGER NOT NULL DEFAULT 0 CHECK (missed_fill_up IN (0, 1)),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE maintenance_rules (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 name TEXT NOT NULL,
                 interval_odometer INTEGER CHECK (interval_odometer IS NULL OR interval_odometer > 0),
                 interval_days INTEGER CHECK (interval_days IS NULL OR interval_days > 0),
                 last_completed_date TEXT,
                 last_completed_odometer INTEGER CHECK (last_completed_odometer IS NULL OR last_completed_odometer >= 0),
                 notes TEXT,
                 notifications_enabled INTEGER NOT NULL DEFAULT 1,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE modifications (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 part_name TEXT NOT NULL,
                 brand TEXT,
                 category TEXT NOT NULL,
                 install_date TEXT NOT NULL,
                 install_odometer INTEGER CHECK (install_odometer IS NULL OR install_odometer >= 0),
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 notes TEXT,
                 created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
                 updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
                 maintenance_rule_id INTEGER NULL REFERENCES maintenance_rules(id) ON DELETE SET NULL,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             PRAGMA user_version = 6;",
        )
        .expect("create v6 schema");

        conn.execute(
            "INSERT INTO vehicles (id, year, make, model, license_plate, vin, notes, icon, color_hex)
             VALUES (1, 2021, 'Subaru', 'Outback', 'OB-21', NULL, 'V6 wagon', 'suv', '#16A34A')",
            [],
        )
        .expect("insert v6 vehicle");
        conn.execute(
            "INSERT INTO service_records (id, vehicle_id, date, odometer, description, cost_cents, category, notes)
             VALUES (9, 1, '2026-02-01', 41200, 'Transmission Flush', 24000, 'Drivetrain', 'Legacy v6 row')",
            [],
        )
        .expect("insert v6 service record");
        (1i64, 9i64)
    };
    assert_no_sidecars(&db_path);

    {
        let db = Database::open(&db_path).expect("migrate v6->latest");
        let status = db.pragma_status().expect("pragmas");
        assert_eq!(status.user_version, CURRENT_SCHEMA_VERSION);
        assert_eq!(status.journal_mode.to_lowercase(), "delete");
        assert_eq!(status.synchronous, 2);
        assert!(status.foreign_keys);

        let migrated = db
            .get_service_record(record_id)
            .expect("get migrated v6 service record");
        assert_eq!(migrated.vehicle_id, vehicle_id);
        assert_eq!(migrated.description, "Transmission Flush");
        assert_eq!(migrated.kind, ServiceKind::Service);

        let updated = db
            .update_service_record(
                record_id,
                &UpdateServiceRecord {
                    date: migrated.date,
                    odometer: migrated.odometer,
                    description: migrated.description,
                    cost_cents: migrated.cost_cents,
                    category: migrated.category,
                    notes: migrated.notes,
                    kind: ServiceKind::Repair,
                },
            )
            .expect("reclassify to repair");
        assert_eq!(updated.kind, ServiceKind::Repair);
        assert_no_sidecars(&db_path);
    }

    for _ in 0..2 {
        let reopened = Database::open(&db_path).expect("reopen v7 db");
        let status = reopened.pragma_status().expect("pragmas");
        assert_eq!(status.user_version, CURRENT_SCHEMA_VERSION);
        assert_eq!(status.journal_mode.to_lowercase(), "delete");
        assert_eq!(status.synchronous, 2);
        assert!(status.foreign_keys);

        let persisted = reopened
            .get_service_record(record_id)
            .expect("persisted v7 record");
        assert_eq!(persisted.kind, ServiceKind::Repair);
        assert_no_sidecars(&db_path);
    }
}

#[test]
fn file_backed_v7_to_v8_migration_preserves_rules_and_defaults_countdown_display() {
    let dir = tempdir().expect("create tempdir");
    let db_path = dir.path().join("v7_upgrade.sqlite");

    let (vehicle_id, rule_id) = {
        let conn = Connection::open(&db_path).expect("open raw v7 sqlite");
        conn.execute_batch(
            "PRAGMA journal_mode = DELETE;
             PRAGMA synchronous = FULL;
             PRAGMA foreign_keys = ON;
             CREATE TABLE vehicles (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 year INTEGER,
                 make TEXT NOT NULL,
                 model TEXT NOT NULL,
                 license_plate TEXT,
                 vin TEXT,
                 notes TEXT,
                 icon TEXT NOT NULL DEFAULT 'sedan',
                 color_hex TEXT NOT NULL DEFAULT '#1C1C1E'
             );
             CREATE TABLE service_records (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 description TEXT NOT NULL,
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 category TEXT,
                 notes TEXT,
                 kind TEXT NOT NULL DEFAULT 'service',
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE odometer_entries (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE fuel_entries (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER CHECK (odometer IS NULL OR odometer >= 0),
                 fuel_milliunits INTEGER NOT NULL CHECK (fuel_milliunits >= 0),
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 is_full_tank INTEGER NOT NULL CHECK (is_full_tank IN (0, 1)),
                 missed_fill_up INTEGER NOT NULL DEFAULT 0 CHECK (missed_fill_up IN (0, 1)),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE maintenance_rules (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 name TEXT NOT NULL,
                 interval_odometer INTEGER CHECK (interval_odometer IS NULL OR interval_odometer > 0),
                 interval_days INTEGER CHECK (interval_days IS NULL OR interval_days > 0),
                 last_completed_date TEXT,
                 last_completed_odometer INTEGER CHECK (last_completed_odometer IS NULL OR last_completed_odometer >= 0),
                 notes TEXT,
                 notifications_enabled INTEGER NOT NULL DEFAULT 1,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE modifications (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 part_name TEXT NOT NULL,
                 brand TEXT,
                 category TEXT NOT NULL,
                 install_date TEXT NOT NULL,
                 install_odometer INTEGER CHECK (install_odometer IS NULL OR install_odometer >= 0),
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 notes TEXT,
                 created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
                 updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
                 maintenance_rule_id INTEGER NULL REFERENCES maintenance_rules(id) ON DELETE SET NULL,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             PRAGMA user_version = 7;",
        )
        .expect("create v7 schema");

        conn.execute(
            "INSERT INTO vehicles (id, year, make, model, license_plate, vin, notes, icon, color_hex)
             VALUES (1, 2022, 'Subaru', 'WRX', 'WRX-22', NULL, 'V7 sedan', 'sedan', '#2563EB')",
            [],
        )
        .expect("insert v7 vehicle");
        conn.execute(
            "INSERT INTO maintenance_rules (id, vehicle_id, name, interval_odometer, interval_days, last_completed_date, last_completed_odometer, notes, notifications_enabled)
             VALUES (14, 1, 'Engine Oil & Filter', 5000, 180, '2026-02-01', 25000, '5W-30 synthetic', 1)",
            [],
        )
        .expect("insert v7 maintenance rule");
        (1i64, 14i64)
    };
    assert_no_sidecars(&db_path);

    {
        let db = Database::open(&db_path).expect("migrate v7->v8");
        let status = db.pragma_status().expect("pragmas");
        assert_eq!(status.user_version, CURRENT_SCHEMA_VERSION);
        assert_eq!(status.user_version, 9);
        assert_eq!(status.journal_mode.to_lowercase(), "delete");
        assert_eq!(status.synchronous, 2);
        assert!(status.foreign_keys);

        let migrated = db
            .get_maintenance_rule(rule_id)
            .expect("get migrated v7 rule");
        assert_eq!(migrated.vehicle_id, vehicle_id);
        assert_eq!(migrated.name, "Engine Oil & Filter");
        assert!(migrated.notifications_enabled);
        assert_eq!(migrated.countdown_display, CountdownDisplay::Both);

        let updated = db
            .update_maintenance_rule(
                rule_id,
                &UpdateMaintenanceRule {
                    name: migrated.name,
                    interval_odometer: migrated.interval_odometer,
                    interval_days: migrated.interval_days,
                    last_completed_date: migrated.last_completed_date,
                    last_completed_odometer: migrated.last_completed_odometer,
                    notes: migrated.notes,
                    notifications_enabled: migrated.notifications_enabled,
                    countdown_display: CountdownDisplay::Miles,
                    calendar_interval_value: None,
                    calendar_interval_unit: None,
                    calendar_anchor_date: None,
                    reminder_lead_days: None,
                },
            )
            .expect("update countdown_display to miles");
        assert_eq!(updated.countdown_display, CountdownDisplay::Miles);
        assert_no_sidecars(&db_path);
    }

    for _ in 0..2 {
        let reopened = Database::open(&db_path).expect("reopen v8 db");
        let status = reopened.pragma_status().expect("pragmas");
        assert_eq!(status.user_version, CURRENT_SCHEMA_VERSION);
        assert_eq!(status.journal_mode.to_lowercase(), "delete");
        assert_eq!(status.synchronous, 2);
        assert!(status.foreign_keys);

        let persisted = reopened
            .get_maintenance_rule(rule_id)
            .expect("persisted v8 rule");
        assert_eq!(persisted.countdown_display, CountdownDisplay::Miles);
        assert_no_sidecars(&db_path);
    }
}

#[test]
fn file_backed_v8_to_v9_migration_and_calendar_json_backup_roundtrip() {
    let dir = tempfile::tempdir().expect("tempdir");
    let db_path = dir.path().join("legacy_v8.sqlite");

    let (vehicle_id, legacy_rule_id) = {
        let conn = rusqlite::Connection::open(&db_path).expect("open raw v8 sqlite");
        conn.execute_batch(
            "PRAGMA journal_mode = DELETE;
             PRAGMA synchronous = FULL;
             PRAGMA foreign_keys = ON;
             CREATE TABLE vehicles (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 year INTEGER,
                 make TEXT NOT NULL,
                 model TEXT NOT NULL,
                 license_plate TEXT,
                 vin TEXT,
                 notes TEXT,
                 icon TEXT NOT NULL DEFAULT 'sedan',
                 color_hex TEXT NOT NULL DEFAULT '#2563EB'
             );
             CREATE TABLE service_records (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 description TEXT NOT NULL,
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 category TEXT,
                 notes TEXT,
                 kind TEXT NOT NULL DEFAULT 'service',
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE odometer_entries (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER NOT NULL CHECK (odometer >= 0),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE fuel_entries (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 date TEXT NOT NULL,
                 odometer INTEGER CHECK (odometer IS NULL OR odometer >= 0),
                 fuel_milliunits INTEGER NOT NULL CHECK (fuel_milliunits >= 0),
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 is_full_tank INTEGER NOT NULL CHECK (is_full_tank IN (0, 1)),
                 missed_fill_up INTEGER NOT NULL DEFAULT 0 CHECK (missed_fill_up IN (0, 1)),
                 notes TEXT,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE maintenance_rules (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 name TEXT NOT NULL,
                 interval_odometer INTEGER CHECK (interval_odometer IS NULL OR interval_odometer > 0),
                 interval_days INTEGER CHECK (interval_days IS NULL OR interval_days > 0),
                 last_completed_date TEXT,
                 last_completed_odometer INTEGER CHECK (last_completed_odometer IS NULL OR last_completed_odometer >= 0),
                 notes TEXT,
                 notifications_enabled INTEGER NOT NULL DEFAULT 1,
                 countdown_display TEXT NOT NULL DEFAULT 'both',
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             CREATE TABLE modifications (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 vehicle_id INTEGER NOT NULL,
                 part_name TEXT NOT NULL,
                 brand TEXT,
                 category TEXT NOT NULL,
                 install_date TEXT NOT NULL,
                 install_odometer INTEGER CHECK (install_odometer IS NULL OR install_odometer >= 0),
                 cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
                 notes TEXT,
                 created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
                 updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
                 maintenance_rule_id INTEGER NULL REFERENCES maintenance_rules(id) ON DELETE SET NULL,
                 FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
             );
             PRAGMA user_version = 8;",
        )
        .expect("create v8 schema");

        conn.execute(
            "INSERT INTO vehicles (id, year, make, model, license_plate, vin, notes, icon, color_hex)
             VALUES (1, 2023, 'Toyota', 'GR86', 'GR86-23', NULL, 'V8 coupe', 'coupe', '#DC2626')",
            [],
        )
        .expect("insert v8 vehicle");
        conn.execute(
            "INSERT INTO maintenance_rules
             (id, vehicle_id, name, interval_odometer, interval_days, last_completed_date,
              last_completed_odometer, notes, notifications_enabled, countdown_display)
             VALUES (21, 1, 'Engine Oil', 5000, 180, '2026-01-15', 12000, '0W-20', 1, 'both')",
            [],
        )
        .expect("insert v8 rule");
        (1i64, 21i64)
    };
    assert_no_sidecars(&db_path);

    let v9_backup_json = {
        let db = Database::open(&db_path).expect("migrate v8->v9");
        let status = db.pragma_status().expect("pragmas");
        assert_eq!(status.user_version, CURRENT_SCHEMA_VERSION);
        assert_eq!(status.user_version, 9);
        assert_eq!(status.journal_mode.to_lowercase(), "delete");
        assert_eq!(status.synchronous, 2);
        assert!(status.foreign_keys);

        let migrated = db
            .get_maintenance_rule(legacy_rule_id)
            .expect("get migrated v8 rule");
        assert_eq!(migrated.interval_days, Some(180));
        assert_eq!(migrated.calendar_interval_value, None);
        assert_eq!(migrated.calendar_interval_unit, None);
        assert_eq!(migrated.calendar_anchor_date, None);
        assert_eq!(migrated.reminder_lead_days, None);

        let cal_rule = db
            .create_maintenance_rule(&NewMaintenanceRule {
                vehicle_id,
                name: "Annual Registration".to_owned(),
                interval_odometer: None,
                interval_days: None,
                last_completed_date: None,
                last_completed_odometer: None,
                notes: Some("Every Jan 1".to_owned()),
                notifications_enabled: true,
                countdown_display: CountdownDisplay::Days,
                calendar_interval_value: Some(1),
                calendar_interval_unit: Some(opendiff_core::CalendarIntervalUnit::Years),
                calendar_anchor_date: Some("2027-01-01".to_owned()),
                reminder_lead_days: Some(30),
            })
            .expect("create calendar rule");
        assert_eq!(cal_rule.calendar_interval_value, Some(1));
        assert_eq!(
            cal_rule.calendar_interval_unit,
            Some(opendiff_core::CalendarIntervalUnit::Years)
        );
        assert_eq!(cal_rule.calendar_anchor_date.as_deref(), Some("2027-01-01"));
        assert_eq!(cal_rule.reminder_lead_days, Some(30));

        assert_no_sidecars(&db_path);
        db.export_vehicle_json(vehicle_id).expect("export v9 json")
    };

    // Reopen to verify idempotency and persistence on disk
    {
        let reopened = Database::open(&db_path).expect("reopen v9 db");
        let rules = reopened
            .list_maintenance_rules(vehicle_id)
            .expect("list rules");
        assert_eq!(rules.len(), 2);
        assert_eq!(rules[1].calendar_anchor_date.as_deref(), Some("2027-01-01"));
        assert_eq!(rules[1].reminder_lead_days, Some(30));
        assert_no_sidecars(&db_path);
    }

    // Restore v9 JSON backup into a fresh file-backed database
    let restore_path = dir.path().join("restored_v9.sqlite");
    {
        let mut restored_db = Database::open(&restore_path).expect("open restore db");
        let summary = restored_db
            .import_vehicle_json(&v9_backup_json)
            .expect("import v9 json");
        assert_eq!(summary.imported_maintenance_rules, 2);
        let restored_rules = restored_db
            .list_maintenance_rules(summary.vehicle_id)
            .expect("restored rules");
        assert_eq!(restored_rules.len(), 2);
        let restored_cal = restored_rules
            .iter()
            .find(|r| r.name == "Annual Registration")
            .expect("restored calendar rule");
        assert_eq!(restored_cal.calendar_interval_value, Some(1));
        assert_eq!(
            restored_cal.calendar_interval_unit,
            Some(opendiff_core::CalendarIntervalUnit::Years)
        );
        assert_eq!(
            restored_cal.calendar_anchor_date.as_deref(),
            Some("2027-01-01")
        );
        assert_eq!(restored_cal.reminder_lead_days, Some(30));
        assert_no_sidecars(&restore_path);
    }

    // Verify pre-v9 legacy JSON backup (missing v9 calendar/lead keys) restores cleanly
    let legacy_json = r##"{
        "schema_version": 8,
        "vehicle": {
            "id": 9,
            "year": 2019,
            "make": "Honda",
            "model": "Civic",
            "license_plate": "CIVIC-19",
            "vin": null,
            "notes": null,
            "icon": "sedan",
            "color_hex": "#2563EB"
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
                "id": 77,
                "vehicle_id": 9,
                "name": "Oil Change",
                "interval_odometer": 5000,
                "interval_days": 180,
                "last_completed_date": "2026-01-01",
                "last_completed_odometer": 40000,
                "notes": null,
                "notifications_enabled": true,
                "countdown_display": "both"
            }
        ],
        "modifications": [],
        "build_cost_summary": {
            "mod_count": 0,
            "total_cost_cents": 0,
            "by_category": []
        }
    }"##;
    let legacy_restore_path = dir.path().join("restored_pre_v9.sqlite");
    {
        let mut legacy_db = Database::open(&legacy_restore_path).expect("open legacy restore db");
        let summary = legacy_db
            .import_vehicle_json(legacy_json)
            .expect("import pre-v9 json");
        assert_eq!(summary.imported_maintenance_rules, 1);
        let rules = legacy_db
            .list_maintenance_rules(summary.vehicle_id)
            .expect("legacy restored rules");
        assert_eq!(rules.len(), 1);
        assert_eq!(rules[0].calendar_interval_value, None);
        assert_eq!(rules[0].calendar_interval_unit, None);
        assert_eq!(rules[0].calendar_anchor_date, None);
        assert_eq!(rules[0].reminder_lead_days, None);
        assert_no_sidecars(&legacy_restore_path);
    }
}
