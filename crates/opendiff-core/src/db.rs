use std::fs::File;
use std::io::{BufReader, Read};
use std::path::Path;

use rusqlite::{Connection, OptionalExtension, Row, Transaction, TransactionBehavior, params};

use crate::error::{OpenDiffError, Result};
use crate::fuel::{FuelEconomyStats, calculate_fuel_economy};
use crate::import::{
    ImportKind, ImportSummary, JsonImportSummary, run_lubelogger_import, run_vehicle_json_import,
};
use crate::maintenance::{
    DueThresholds, MaintenanceEvaluation, derive_current_odometer,
    evaluate_maintenance_rule_with_thresholds, today_iso_date,
};
use crate::models::{
    AppBootstrapSnapshot, BuildCategoryCost, BuildCostSummary, CalendarIntervalUnit,
    CountdownDisplay, FuelEntry, MaintenanceRule, Modification, NewFuelEntry,
    NewLinkedMaintenanceRule, NewMaintenanceRule, NewModification, NewOdometerEntry,
    NewServiceRecord, NewVehicle, OdometerEntry, ServiceKind, ServiceRecord, UpdateFuelEntry,
    UpdateMaintenanceRule, UpdateModification, UpdateOdometerEntry, UpdateServiceRecord,
    UpdateVehicle, Vehicle, VehicleDashboardSnapshot, normalize_color_hex, validate_iso_date,
};

pub const CURRENT_SCHEMA_VERSION: u32 = 9;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PragmaStatus {
    pub journal_mode: String,
    pub synchronous: i64,
    pub foreign_keys: bool,
    pub user_version: u32,
}

#[derive(Debug)]
pub struct Database {
    conn: Connection,
}

impl Database {
    /// Opens (or creates) a file-backed SQLite database with iCloud-safe pragmas
    /// and migrates it to the latest schema version.
    pub fn open<P: AsRef<Path>>(path: P) -> Result<Self> {
        let conn = Connection::open(path)?;
        Self::initialize(conn)
    }

    /// Opens an in-memory SQLite database with iCloud-safe pragmas
    /// and migrates it to the latest schema version.
    pub fn open_in_memory() -> Result<Self> {
        let conn = Connection::open_in_memory()?;
        Self::initialize(conn)
    }

    fn initialize(mut conn: Connection) -> Result<Self> {
        Self::apply_pragmas(&conn)?;
        Self::migrate(&mut conn)?;
        Ok(Self { conn })
    }

    fn apply_pragmas(conn: &Connection) -> Result<()> {
        conn.execute_batch(
            "PRAGMA journal_mode = DELETE;
             PRAGMA synchronous = FULL;
             PRAGMA foreign_keys = ON;
             PRAGMA mmap_size = 33554432;
             PRAGMA temp_store = MEMORY;
             PRAGMA cache_size = -8000;",
        )?;
        Ok(())
    }

    fn migrate(conn: &mut Connection) -> Result<()> {
        let version: u32 = conn.query_row("PRAGMA user_version;", [], |row| row.get(0))?;
        if version > CURRENT_SCHEMA_VERSION {
            return Err(OpenDiffError::UnsupportedSchemaVersion {
                version,
                max_supported: CURRENT_SCHEMA_VERSION,
            });
        }

        if version < 1 {
            let tx = conn.transaction()?;
            tx.execute_batch(
                "CREATE TABLE IF NOT EXISTS vehicles (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    year INTEGER,
                    make TEXT NOT NULL,
                    model TEXT NOT NULL,
                    license_plate TEXT,
                    vin TEXT,
                    notes TEXT
                );

                CREATE TABLE IF NOT EXISTS service_records (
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

                CREATE INDEX IF NOT EXISTS idx_service_records_vehicle_date
                    ON service_records(vehicle_id, date DESC, id DESC);

                CREATE TABLE IF NOT EXISTS odometer_entries (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    vehicle_id INTEGER NOT NULL,
                    date TEXT NOT NULL,
                    odometer INTEGER NOT NULL CHECK (odometer >= 0),
                    notes TEXT,
                    FOREIGN KEY (vehicle_id) REFERENCES vehicles(id) ON DELETE CASCADE
                );

                CREATE INDEX IF NOT EXISTS idx_odometer_entries_vehicle_date
                    ON odometer_entries(vehicle_id, date DESC, id DESC);

                CREATE TABLE IF NOT EXISTS fuel_entries (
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

                CREATE INDEX IF NOT EXISTS idx_fuel_entries_vehicle_date
                    ON fuel_entries(vehicle_id, date DESC, id DESC);

                CREATE TABLE IF NOT EXISTS maintenance_rules (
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

                CREATE INDEX IF NOT EXISTS idx_maintenance_rules_vehicle
                    ON maintenance_rules(vehicle_id, id ASC);

                PRAGMA user_version = 1;",
            )?;
            tx.commit()?;
        }

        if version < 2 {
            let tx = conn.transaction()?;
            tx.execute_batch(
                "CREATE TABLE IF NOT EXISTS modifications (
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

                CREATE INDEX IF NOT EXISTS idx_modifications_vehicle_install_date
                    ON modifications(vehicle_id, install_date DESC);

                PRAGMA user_version = 2;",
            )?;
            tx.commit()?;
        }

        if version < 3 {
            let tx = conn.transaction()?;
            let mut has_rule_column = false;
            {
                let mut stmt = tx.prepare("PRAGMA table_info(modifications);")?;
                let columns = stmt.query_map([], |row| row.get::<_, String>(1))?;
                for col in columns {
                    if col? == "maintenance_rule_id" {
                        has_rule_column = true;
                        break;
                    }
                }
            }
            if !has_rule_column {
                tx.execute_batch(
                    "ALTER TABLE modifications
                        ADD COLUMN maintenance_rule_id INTEGER REFERENCES maintenance_rules(id) ON DELETE SET NULL;",
                )?;
            }
            tx.execute_batch(
                "CREATE INDEX IF NOT EXISTS idx_modifications_maintenance_rule_id
                    ON modifications(maintenance_rule_id);

                 PRAGMA user_version = 3;",
            )?;
            tx.commit()?;
        }

        if version < 4 {
            let tx = conn.transaction()?;
            let mut odometer_is_notnull = false;
            {
                let mut stmt = tx.prepare("PRAGMA table_info(fuel_entries);")?;
                let columns = stmt.query_map([], |row| {
                    let name: String = row.get(1)?;
                    let notnull: i64 = row.get(3)?;
                    Ok((name, notnull))
                })?;
                for col in columns {
                    let (name, notnull) = col?;
                    if name == "odometer" && notnull != 0 {
                        odometer_is_notnull = true;
                        break;
                    }
                }
            }
            if odometer_is_notnull {
                tx.execute_batch(
                    "CREATE TABLE fuel_entries_v4 (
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

                    INSERT INTO fuel_entries_v4
                        (id, vehicle_id, date, odometer, fuel_milliunits, cost_cents, is_full_tank, missed_fill_up, notes)
                    SELECT
                        id, vehicle_id, date, odometer, fuel_milliunits, cost_cents, is_full_tank, missed_fill_up, notes
                    FROM fuel_entries;

                    DROP TABLE fuel_entries;
                    ALTER TABLE fuel_entries_v4 RENAME TO fuel_entries;

                    CREATE INDEX IF NOT EXISTS idx_fuel_entries_vehicle_date
                        ON fuel_entries(vehicle_id, date DESC, id DESC);",
                )?;
            }
            tx.execute_batch("PRAGMA user_version = 4;")?;
            tx.commit()?;
        }

        if version < 5 {
            let tx = conn.transaction()?;
            let mut has_icon = false;
            let mut has_color_hex = false;
            {
                let mut stmt = tx.prepare("PRAGMA table_info(vehicles);")?;
                let columns = stmt.query_map([], |row| row.get::<_, String>(1))?;
                for col in columns {
                    match col?.as_str() {
                        "icon" => has_icon = true,
                        "color_hex" => has_color_hex = true,
                        _ => {}
                    }
                }
            }
            if !has_icon {
                tx.execute_batch(
                    "ALTER TABLE vehicles ADD COLUMN icon TEXT NOT NULL DEFAULT 'sedan';",
                )?;
            }
            if !has_color_hex {
                tx.execute_batch(
                    "ALTER TABLE vehicles ADD COLUMN color_hex TEXT NOT NULL DEFAULT '#1C1C1E';",
                )?;
            }
            tx.execute_batch("PRAGMA user_version = 5;")?;
            tx.commit()?;
        }

        if version < 6 {
            let tx = conn.transaction()?;
            let mut has_notifications_enabled = false;
            {
                let mut stmt = tx.prepare("PRAGMA table_info(maintenance_rules);")?;
                let columns = stmt.query_map([], |row| row.get::<_, String>(1))?;
                for col in columns {
                    if col? == "notifications_enabled" {
                        has_notifications_enabled = true;
                        break;
                    }
                }
            }
            if !has_notifications_enabled {
                tx.execute_batch(
                    "ALTER TABLE maintenance_rules
                        ADD COLUMN notifications_enabled INTEGER NOT NULL DEFAULT 1;",
                )?;
            }
            tx.execute_batch("PRAGMA user_version = 6;")?;
            tx.commit()?;
        }

        if version < 7 {
            let tx = conn.transaction()?;
            let mut has_kind = false;
            {
                let mut stmt = tx.prepare("PRAGMA table_info(service_records);")?;
                let columns = stmt.query_map([], |row| row.get::<_, String>(1))?;
                for col in columns {
                    if col? == "kind" {
                        has_kind = true;
                        break;
                    }
                }
            }
            if !has_kind {
                tx.execute_batch(
                    "ALTER TABLE service_records
                        ADD COLUMN kind TEXT NOT NULL DEFAULT 'service';",
                )?;
            }
            tx.execute_batch("PRAGMA user_version = 7;")?;
            tx.commit()?;
        }

        if version < 8 {
            let tx = conn.transaction()?;
            let mut has_countdown_display = false;
            {
                let mut stmt = tx.prepare("PRAGMA table_info(maintenance_rules);")?;
                let columns = stmt.query_map([], |row| row.get::<_, String>(1))?;
                for col in columns {
                    if col? == "countdown_display" {
                        has_countdown_display = true;
                        break;
                    }
                }
            }
            if !has_countdown_display {
                tx.execute_batch(
                    "ALTER TABLE maintenance_rules
                        ADD COLUMN countdown_display TEXT NOT NULL DEFAULT 'both';",
                )?;
            }
            tx.execute_batch("PRAGMA user_version = 8;")?;
            tx.commit()?;
        }

        if version < 9 {
            let tx = conn.transaction()?;
            let mut has_calendar_interval_value = false;
            let mut has_calendar_interval_unit = false;
            let mut has_calendar_anchor_date = false;
            let mut has_reminder_lead_days = false;
            {
                let mut stmt = tx.prepare("PRAGMA table_info(maintenance_rules);")?;
                let columns = stmt.query_map([], |row| row.get::<_, String>(1))?;
                for col in columns {
                    match col?.as_str() {
                        "calendar_interval_value" => has_calendar_interval_value = true,
                        "calendar_interval_unit" => has_calendar_interval_unit = true,
                        "calendar_anchor_date" => has_calendar_anchor_date = true,
                        "reminder_lead_days" => has_reminder_lead_days = true,
                        _ => {}
                    }
                }
            }
            if !has_calendar_interval_value {
                tx.execute_batch(
                    "ALTER TABLE maintenance_rules
                        ADD COLUMN calendar_interval_value INTEGER;",
                )?;
            }
            if !has_calendar_interval_unit {
                tx.execute_batch(
                    "ALTER TABLE maintenance_rules
                        ADD COLUMN calendar_interval_unit TEXT;",
                )?;
            }
            if !has_calendar_anchor_date {
                tx.execute_batch(
                    "ALTER TABLE maintenance_rules
                        ADD COLUMN calendar_anchor_date TEXT;",
                )?;
            }
            if !has_reminder_lead_days {
                tx.execute_batch(
                    "ALTER TABLE maintenance_rules
                        ADD COLUMN reminder_lead_days INTEGER;",
                )?;
            }
            tx.execute_batch("PRAGMA user_version = 9;")?;
            tx.commit()?;
        }

        Self::ensure_composite_indexes(conn)?;

        Ok(())
    }

    fn ensure_composite_indexes(conn: &Connection) -> Result<()> {
        conn.execute_batch(
            "CREATE INDEX IF NOT EXISTS idx_service_records_vehicle_date
                ON service_records(vehicle_id, date DESC, id DESC);
             CREATE INDEX IF NOT EXISTS idx_service_records_vehicle_odometer
                ON service_records(vehicle_id, odometer DESC);
             CREATE INDEX IF NOT EXISTS idx_odometer_entries_vehicle_date
                ON odometer_entries(vehicle_id, date DESC, id DESC);
             CREATE INDEX IF NOT EXISTS idx_odometer_entries_vehicle_odometer
                ON odometer_entries(vehicle_id, odometer DESC);
             CREATE INDEX IF NOT EXISTS idx_fuel_entries_vehicle_date
                ON fuel_entries(vehicle_id, date DESC, id DESC);
             CREATE INDEX IF NOT EXISTS idx_fuel_entries_vehicle_odometer
                ON fuel_entries(vehicle_id, odometer DESC);
             CREATE INDEX IF NOT EXISTS idx_modifications_vehicle_install_date_id
                ON modifications(vehicle_id, install_date DESC, id DESC);
             CREATE INDEX IF NOT EXISTS idx_modifications_vehicle_odometer
                ON modifications(vehicle_id, install_odometer DESC);
             CREATE INDEX IF NOT EXISTS idx_maintenance_rules_vehicle_last_completed
                ON maintenance_rules(vehicle_id, last_completed_date DESC, last_completed_odometer DESC);",
        )?;
        Ok(())
    }

    /// Returns the current `PRAGMA user_version` of the database.
    pub fn schema_version(&self) -> Result<u32> {
        let version: u32 = self
            .conn
            .query_row("PRAGMA user_version;", [], |row| row.get(0))?;
        Ok(version)
    }

    /// Queries the active SQLite pragma configuration for diagnostics and verification.
    pub fn pragma_status(&self) -> Result<PragmaStatus> {
        let journal_mode: String = self
            .conn
            .query_row("PRAGMA journal_mode;", [], |row| row.get(0))?;
        let synchronous: i64 = self
            .conn
            .query_row("PRAGMA synchronous;", [], |row| row.get(0))?;
        let foreign_keys: i64 = self
            .conn
            .query_row("PRAGMA foreign_keys;", [], |row| row.get(0))?;
        let user_version = self.schema_version()?;

        Ok(PragmaStatus {
            journal_mode,
            synchronous,
            foreign_keys: foreign_keys == 1,
            user_version,
        })
    }

    /// Queries the active `PRAGMA mmap_size` in bytes (`None` for in-memory connections).
    pub fn mmap_size(&self) -> Result<Option<i64>> {
        let size: Option<i64> = self
            .conn
            .query_row("PRAGMA mmap_size;", [], |row| row.get(0))
            .optional()?;
        Ok(size)
    }

    /// Queries the active `PRAGMA temp_store` mode (`2` = `MEMORY`).
    pub fn temp_store(&self) -> Result<i64> {
        let mode: i64 = self
            .conn
            .query_row("PRAGMA temp_store;", [], |row| row.get(0))?;
        Ok(mode)
    }

    /// Queries the active `PRAGMA cache_size` setting (e.g. `-8000` KiB).
    pub fn cache_size(&self) -> Result<i64> {
        let size: i64 = self
            .conn
            .query_row("PRAGMA cache_size;", [], |row| row.get(0))?;
        Ok(size)
    }

    fn ensure_vehicle_exists(&self, vehicle_id: i64) -> Result<()> {
        Self::ensure_vehicle_exists_on(&self.conn, vehicle_id)
    }

    fn ensure_vehicle_exists_on(conn: &Connection, vehicle_id: i64) -> Result<()> {
        let mut stmt = conn.prepare_cached("SELECT 1 FROM vehicles WHERE id = ?1")?;
        let exists: Option<i64> = stmt
            .query_row(params![vehicle_id], |row| row.get(0))
            .optional()?;

        if exists.is_none() {
            return Err(OpenDiffError::NotFound {
                entity: "Vehicle",
                id: vehicle_id,
            });
        }
        Ok(())
    }

    // -------------------------------------------------------------------------
    // Vehicles
    // -------------------------------------------------------------------------

    pub fn create_vehicle(&self, input: &NewVehicle) -> Result<Vehicle> {
        input.validate()?;
        let icon = input.icon.trim();
        let color_hex = normalize_color_hex(&input.color_hex)?;
        self.conn.execute(
            "INSERT INTO vehicles (year, make, model, license_plate, vin, notes, icon, color_hex)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
            params![
                input.year,
                input.make,
                input.model,
                input.license_plate,
                input.vin,
                input.notes,
                icon,
                color_hex,
            ],
        )?;
        let id = self.conn.last_insert_rowid();
        self.get_vehicle(id)
    }

    pub fn get_vehicle(&self, id: i64) -> Result<Vehicle> {
        Self::get_vehicle_on(&self.conn, id)
    }

    fn get_vehicle_on(conn: &Connection, id: i64) -> Result<Vehicle> {
        let mut stmt = conn.prepare_cached(
            "SELECT id, year, make, model, license_plate, vin, notes, icon, color_hex
             FROM vehicles
             WHERE id = ?1",
        )?;
        stmt.query_row(params![id], row_to_vehicle)
            .optional()?
            .ok_or(OpenDiffError::NotFound {
                entity: "Vehicle",
                id,
            })
    }

    pub fn list_vehicles(&self) -> Result<Vec<Vehicle>> {
        Self::list_vehicles_on(&self.conn)
    }

    fn list_vehicles_on(conn: &Connection) -> Result<Vec<Vehicle>> {
        let mut stmt = conn.prepare_cached(
            "SELECT id, year, make, model, license_plate, vin, notes, icon, color_hex
             FROM vehicles
             ORDER BY id ASC",
        )?;
        let rows = stmt.query_map([], row_to_vehicle)?;
        let mut vehicles = Vec::new();
        for row in rows {
            vehicles.push(row?);
        }
        Ok(vehicles)
    }

    pub fn update_vehicle(&self, id: i64, input: &UpdateVehicle) -> Result<Vehicle> {
        input.validate()?;
        let icon = input.icon.trim();
        let color_hex = normalize_color_hex(&input.color_hex)?;
        let affected = self.conn.execute(
            "UPDATE vehicles
             SET year = ?1, make = ?2, model = ?3, license_plate = ?4, vin = ?5, notes = ?6,
                 icon = ?7, color_hex = ?8
             WHERE id = ?9",
            params![
                input.year,
                input.make,
                input.model,
                input.license_plate,
                input.vin,
                input.notes,
                icon,
                color_hex,
                id,
            ],
        )?;
        if affected == 0 {
            return Err(OpenDiffError::NotFound {
                entity: "Vehicle",
                id,
            });
        }
        self.get_vehicle(id)
    }

    pub fn delete_vehicle(&self, id: i64) -> Result<()> {
        let affected = self
            .conn
            .execute("DELETE FROM vehicles WHERE id = ?1", params![id])?;
        if affected == 0 {
            return Err(OpenDiffError::NotFound {
                entity: "Vehicle",
                id,
            });
        }
        Ok(())
    }

    // -------------------------------------------------------------------------
    // Service Records
    // -------------------------------------------------------------------------

    pub fn create_service_record(&self, input: &NewServiceRecord) -> Result<ServiceRecord> {
        input.validate()?;
        self.ensure_vehicle_exists(input.vehicle_id)?;
        let tx = self.conn.unchecked_transaction()?;
        tx.execute(
            "INSERT INTO service_records
             (vehicle_id, date, odometer, description, cost_cents, category, notes, kind)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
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
        )?;
        let id = tx.last_insert_rowid();
        Self::anchor_uninitialized_mileage_rules_on(&tx, input.vehicle_id)?;
        tx.commit()?;
        self.get_service_record(id)
    }

    pub fn get_service_record(&self, id: i64) -> Result<ServiceRecord> {
        let mut stmt = self.conn.prepare_cached(
            "SELECT id, vehicle_id, date, odometer, description, cost_cents, category, notes, kind
             FROM service_records
             WHERE id = ?1",
        )?;
        stmt.query_row(params![id], row_to_service_record)
            .optional()?
            .ok_or(OpenDiffError::NotFound {
                entity: "ServiceRecord",
                id,
            })
    }

    pub fn list_service_records(&self, vehicle_id: i64) -> Result<Vec<ServiceRecord>> {
        Self::list_service_records_on(&self.conn, vehicle_id)
    }

    fn list_service_records_on(conn: &Connection, vehicle_id: i64) -> Result<Vec<ServiceRecord>> {
        let mut stmt = conn.prepare_cached(
            "SELECT id, vehicle_id, date, odometer, description, cost_cents, category, notes, kind
             FROM service_records
             WHERE vehicle_id = ?1
             ORDER BY date DESC, id DESC",
        )?;
        let rows = stmt.query_map(params![vehicle_id], row_to_service_record)?;
        let mut records = Vec::new();
        for row in rows {
            records.push(row?);
        }
        Ok(records)
    }

    pub fn update_service_record(
        &self,
        id: i64,
        input: &UpdateServiceRecord,
    ) -> Result<ServiceRecord> {
        input.validate()?;
        let tx = self.conn.unchecked_transaction()?;
        let vehicle_id = Self::lookup_vehicle_id_on(
            &tx,
            "SELECT vehicle_id FROM service_records WHERE id = ?1",
            "ServiceRecord",
            id,
        )?;
        tx.execute(
            "UPDATE service_records
             SET date = ?1, odometer = ?2, description = ?3, cost_cents = ?4, category = ?5, notes = ?6, kind = ?7
             WHERE id = ?8",
            params![
                input.date,
                input.odometer,
                input.description,
                input.cost_cents,
                input.category,
                input.notes,
                input.kind.as_str(),
                id,
            ],
        )?;
        Self::anchor_uninitialized_mileage_rules_on(&tx, vehicle_id)?;
        tx.commit()?;
        self.get_service_record(id)
    }

    pub fn delete_service_record(&self, id: i64) -> Result<()> {
        let affected = self
            .conn
            .execute("DELETE FROM service_records WHERE id = ?1", params![id])?;
        if affected == 0 {
            return Err(OpenDiffError::NotFound {
                entity: "ServiceRecord",
                id,
            });
        }
        Ok(())
    }

    // -------------------------------------------------------------------------
    // Odometer Entries
    // -------------------------------------------------------------------------

    pub fn create_odometer_entry(&self, input: &NewOdometerEntry) -> Result<OdometerEntry> {
        input.validate()?;
        self.ensure_vehicle_exists(input.vehicle_id)?;
        let tx = self.conn.unchecked_transaction()?;
        tx.execute(
            "INSERT INTO odometer_entries (vehicle_id, date, odometer, notes)
             VALUES (?1, ?2, ?3, ?4)",
            params![input.vehicle_id, input.date, input.odometer, input.notes],
        )?;
        let id = tx.last_insert_rowid();
        Self::anchor_uninitialized_mileage_rules_on(&tx, input.vehicle_id)?;
        tx.commit()?;
        self.get_odometer_entry(id)
    }

    pub fn get_odometer_entry(&self, id: i64) -> Result<OdometerEntry> {
        let mut stmt = self.conn.prepare_cached(
            "SELECT id, vehicle_id, date, odometer, notes
             FROM odometer_entries
             WHERE id = ?1",
        )?;
        stmt.query_row(params![id], row_to_odometer_entry)
            .optional()?
            .ok_or(OpenDiffError::NotFound {
                entity: "OdometerEntry",
                id,
            })
    }

    pub fn list_odometer_entries(&self, vehicle_id: i64) -> Result<Vec<OdometerEntry>> {
        Self::list_odometer_entries_on(&self.conn, vehicle_id)
    }

    fn list_odometer_entries_on(conn: &Connection, vehicle_id: i64) -> Result<Vec<OdometerEntry>> {
        let mut stmt = conn.prepare_cached(
            "SELECT id, vehicle_id, date, odometer, notes
             FROM odometer_entries
             WHERE vehicle_id = ?1
             ORDER BY date DESC, id DESC",
        )?;
        let rows = stmt.query_map(params![vehicle_id], row_to_odometer_entry)?;
        let mut entries = Vec::new();
        for row in rows {
            entries.push(row?);
        }
        Ok(entries)
    }

    pub fn update_odometer_entry(
        &self,
        id: i64,
        input: &UpdateOdometerEntry,
    ) -> Result<OdometerEntry> {
        input.validate()?;
        let tx = self.conn.unchecked_transaction()?;
        let vehicle_id = Self::lookup_vehicle_id_on(
            &tx,
            "SELECT vehicle_id FROM odometer_entries WHERE id = ?1",
            "OdometerEntry",
            id,
        )?;
        tx.execute(
            "UPDATE odometer_entries
             SET date = ?1, odometer = ?2, notes = ?3
             WHERE id = ?4",
            params![input.date, input.odometer, input.notes, id],
        )?;
        Self::anchor_uninitialized_mileage_rules_on(&tx, vehicle_id)?;
        tx.commit()?;
        self.get_odometer_entry(id)
    }

    pub fn delete_odometer_entry(&self, id: i64) -> Result<()> {
        let affected = self
            .conn
            .execute("DELETE FROM odometer_entries WHERE id = ?1", params![id])?;
        if affected == 0 {
            return Err(OpenDiffError::NotFound {
                entity: "OdometerEntry",
                id,
            });
        }
        Ok(())
    }

    // -------------------------------------------------------------------------
    // Fuel Entries
    // -------------------------------------------------------------------------

    pub fn create_fuel_entry(&self, input: &NewFuelEntry) -> Result<FuelEntry> {
        input.validate()?;
        self.ensure_vehicle_exists(input.vehicle_id)?;
        let tx = self.conn.unchecked_transaction()?;
        tx.execute(
            "INSERT INTO fuel_entries
             (vehicle_id, date, odometer, fuel_milliunits, cost_cents, is_full_tank, missed_fill_up, notes)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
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
        )?;
        let id = tx.last_insert_rowid();
        if input.odometer.is_some() {
            Self::anchor_uninitialized_mileage_rules_on(&tx, input.vehicle_id)?;
        }
        tx.commit()?;
        self.get_fuel_entry(id)
    }

    pub fn get_fuel_entry(&self, id: i64) -> Result<FuelEntry> {
        let mut stmt = self.conn.prepare_cached(
            "SELECT id, vehicle_id, date, odometer, fuel_milliunits, cost_cents, is_full_tank, missed_fill_up, notes
             FROM fuel_entries
             WHERE id = ?1",
        )?;
        stmt.query_row(params![id], row_to_fuel_entry)
            .optional()?
            .ok_or(OpenDiffError::NotFound {
                entity: "FuelEntry",
                id,
            })
    }

    pub fn list_fuel_entries(&self, vehicle_id: i64) -> Result<Vec<FuelEntry>> {
        Self::list_fuel_entries_on(&self.conn, vehicle_id)
    }

    fn list_fuel_entries_on(conn: &Connection, vehicle_id: i64) -> Result<Vec<FuelEntry>> {
        let mut stmt = conn.prepare_cached(
            "SELECT id, vehicle_id, date, odometer, fuel_milliunits, cost_cents, is_full_tank, missed_fill_up, notes
             FROM fuel_entries
             WHERE vehicle_id = ?1
             ORDER BY date DESC, id DESC",
        )?;
        let rows = stmt.query_map(params![vehicle_id], row_to_fuel_entry)?;
        let mut entries = Vec::new();
        for row in rows {
            entries.push(row?);
        }
        Ok(entries)
    }

    pub fn update_fuel_entry(&self, id: i64, input: &UpdateFuelEntry) -> Result<FuelEntry> {
        input.validate()?;
        let tx = self.conn.unchecked_transaction()?;
        let vehicle_id = Self::lookup_vehicle_id_on(
            &tx,
            "SELECT vehicle_id FROM fuel_entries WHERE id = ?1",
            "FuelEntry",
            id,
        )?;
        tx.execute(
            "UPDATE fuel_entries
             SET date = ?1, odometer = ?2, fuel_milliunits = ?3, cost_cents = ?4,
                 is_full_tank = ?5, missed_fill_up = ?6, notes = ?7
             WHERE id = ?8",
            params![
                input.date,
                input.odometer,
                input.fuel_milliunits,
                input.cost_cents,
                input.is_full_tank,
                input.missed_fill_up,
                input.notes,
                id,
            ],
        )?;
        if input.odometer.is_some() {
            Self::anchor_uninitialized_mileage_rules_on(&tx, vehicle_id)?;
        }
        tx.commit()?;
        self.get_fuel_entry(id)
    }

    pub fn delete_fuel_entry(&self, id: i64) -> Result<()> {
        let affected = self
            .conn
            .execute("DELETE FROM fuel_entries WHERE id = ?1", params![id])?;
        if affected == 0 {
            return Err(OpenDiffError::NotFound {
                entity: "FuelEntry",
                id,
            });
        }
        Ok(())
    }

    // -------------------------------------------------------------------------
    // Maintenance Rules
    // -------------------------------------------------------------------------

    fn lookup_vehicle_id_on(
        conn: &Connection,
        sql: &str,
        entity: &'static str,
        id: i64,
    ) -> Result<i64> {
        let mut stmt = conn.prepare_cached(sql)?;
        stmt.query_row(params![id], |row| row.get(0))
            .optional()?
            .ok_or(OpenDiffError::NotFound { entity, id })
    }

    fn resolve_last_completed_odometer_on(
        conn: &Connection,
        vehicle_id: i64,
        interval_odometer: Option<i64>,
        last_completed_odometer: Option<i64>,
    ) -> Result<Option<i64>> {
        if interval_odometer.is_some() && last_completed_odometer.is_none() {
            Self::current_odometer_on(conn, vehicle_id)
        } else {
            Ok(last_completed_odometer)
        }
    }

    fn anchor_uninitialized_mileage_rules_on(conn: &Connection, vehicle_id: i64) -> Result<()> {
        if let Some(current_odom) = Self::current_odometer_on(conn, vehicle_id)? {
            let mut stmt = conn.prepare_cached(
                "UPDATE maintenance_rules
                 SET last_completed_odometer = ?1
                 WHERE vehicle_id = ?2
                   AND interval_odometer IS NOT NULL
                   AND last_completed_odometer IS NULL",
            )?;
            stmt.execute(params![current_odom, vehicle_id])?;
        }
        Ok(())
    }

    pub fn create_maintenance_rule(&self, input: &NewMaintenanceRule) -> Result<MaintenanceRule> {
        input.validate()?;
        self.ensure_vehicle_exists(input.vehicle_id)?;
        Self::insert_maintenance_rule_on(&self.conn, input)
    }

    fn get_maintenance_rule_on(conn: &Connection, id: i64) -> Result<MaintenanceRule> {
        let mut stmt = conn.prepare_cached(
            "SELECT id, vehicle_id, name, interval_odometer, interval_days,
                    last_completed_date, last_completed_odometer, notes, notifications_enabled,
                    countdown_display, calendar_interval_value, calendar_interval_unit,
                    calendar_anchor_date, reminder_lead_days
             FROM maintenance_rules
             WHERE id = ?1",
        )?;
        stmt.query_row(params![id], row_to_maintenance_rule)
            .optional()?
            .ok_or(OpenDiffError::NotFound {
                entity: "MaintenanceRule",
                id,
            })
    }

    pub fn get_maintenance_rule(&self, id: i64) -> Result<MaintenanceRule> {
        Self::get_maintenance_rule_on(&self.conn, id)
    }

    pub fn list_maintenance_rules(&self, vehicle_id: i64) -> Result<Vec<MaintenanceRule>> {
        Self::list_maintenance_rules_on(&self.conn, vehicle_id)
    }

    fn list_maintenance_rules_on(
        conn: &Connection,
        vehicle_id: i64,
    ) -> Result<Vec<MaintenanceRule>> {
        let mut stmt = conn.prepare_cached(
            "SELECT id, vehicle_id, name, interval_odometer, interval_days,
                    last_completed_date, last_completed_odometer, notes, notifications_enabled,
                    countdown_display, calendar_interval_value, calendar_interval_unit,
                    calendar_anchor_date, reminder_lead_days
             FROM maintenance_rules
             WHERE vehicle_id = ?1
             ORDER BY id ASC",
        )?;
        let rows = stmt.query_map(params![vehicle_id], row_to_maintenance_rule)?;
        let mut rules = Vec::new();
        for row in rows {
            rules.push(row?);
        }
        Ok(rules)
    }

    pub fn update_maintenance_rule(
        &self,
        id: i64,
        input: &UpdateMaintenanceRule,
    ) -> Result<MaintenanceRule> {
        input.validate()?;
        let tx = self.conn.unchecked_transaction()?;
        let vehicle_id = Self::lookup_vehicle_id_on(
            &tx,
            "SELECT vehicle_id FROM maintenance_rules WHERE id = ?1",
            "MaintenanceRule",
            id,
        )?;
        let resolved_last_odom = Self::resolve_last_completed_odometer_on(
            &tx,
            vehicle_id,
            input.interval_odometer,
            input.last_completed_odometer,
        )?;
        tx.execute(
            "UPDATE maintenance_rules
             SET name = ?1, interval_odometer = ?2, interval_days = ?3,
                 last_completed_date = ?4, last_completed_odometer = ?5, notes = ?6,
                 notifications_enabled = ?7, countdown_display = ?8,
                 calendar_interval_value = ?9, calendar_interval_unit = ?10,
                 calendar_anchor_date = ?11, reminder_lead_days = ?12
             WHERE id = ?13",
            params![
                input.name,
                input.interval_odometer,
                input.interval_days,
                input.last_completed_date,
                resolved_last_odom,
                input.notes,
                input.notifications_enabled,
                input.countdown_display.as_str(),
                input.calendar_interval_value,
                input
                    .calendar_interval_unit
                    .map(CalendarIntervalUnit::as_str),
                input.calendar_anchor_date,
                input.reminder_lead_days,
                id,
            ],
        )?;
        let updated = Self::get_maintenance_rule_on(&tx, id)?;
        tx.commit()?;
        Ok(updated)
    }

    pub fn delete_maintenance_rule(&self, id: i64) -> Result<()> {
        let affected = self
            .conn
            .execute("DELETE FROM maintenance_rules WHERE id = ?1", params![id])?;
        if affected == 0 {
            return Err(OpenDiffError::NotFound {
                entity: "MaintenanceRule",
                id,
            });
        }
        Ok(())
    }

    // -------------------------------------------------------------------------
    // Modifications & Build Log
    // -------------------------------------------------------------------------

    fn ensure_maintenance_rule_for_vehicle(
        conn: &Connection,
        vehicle_id: i64,
        rule_id: i64,
    ) -> Result<()> {
        let mut stmt =
            conn.prepare_cached("SELECT vehicle_id FROM maintenance_rules WHERE id = ?1")?;
        let owner: Option<i64> = stmt
            .query_row(params![rule_id], |row| row.get(0))
            .optional()?;
        match owner {
            None => Err(OpenDiffError::NotFound {
                entity: "MaintenanceRule",
                id: rule_id,
            }),
            Some(owner_id) if owner_id != vehicle_id => Err(OpenDiffError::Validation {
                field: "maintenance_rule_id",
                message: format!(
                    "maintenance rule #{rule_id} belongs to vehicle #{owner_id}, not #{vehicle_id}"
                ),
            }),
            Some(_) => Ok(()),
        }
    }

    fn insert_maintenance_rule_on(
        conn: &Connection,
        input: &NewMaintenanceRule,
    ) -> Result<MaintenanceRule> {
        input.validate()?;
        let resolved_last_odom = Self::resolve_last_completed_odometer_on(
            conn,
            input.vehicle_id,
            input.interval_odometer,
            input.last_completed_odometer,
        )?;
        {
            let mut stmt = conn.prepare_cached(
                "INSERT INTO maintenance_rules
                 (vehicle_id, name, interval_odometer, interval_days, last_completed_date,
                  last_completed_odometer, notes, notifications_enabled, countdown_display,
                  calendar_interval_value, calendar_interval_unit, calendar_anchor_date,
                  reminder_lead_days)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)",
            )?;
            stmt.execute(params![
                input.vehicle_id,
                input.name,
                input.interval_odometer,
                input.interval_days,
                input.last_completed_date,
                resolved_last_odom,
                input.notes,
                input.notifications_enabled,
                input.countdown_display.as_str(),
                input.calendar_interval_value,
                input
                    .calendar_interval_unit
                    .map(CalendarIntervalUnit::as_str),
                input.calendar_anchor_date,
                input.reminder_lead_days,
            ])?;
        }
        let id = conn.last_insert_rowid();
        Self::get_maintenance_rule_on(conn, id)
    }

    fn insert_modification_on(
        conn: &Connection,
        input: &NewModification,
        rule_id: Option<i64>,
    ) -> Result<Modification> {
        {
            let mut stmt = conn.prepare_cached(
                "INSERT INTO modifications
                 (vehicle_id, part_name, brand, category, install_date, install_odometer, cost_cents, notes, maintenance_rule_id, created_at, updated_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'), strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))",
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
                rule_id,
            ])?;
        }
        let id = conn.last_insert_rowid();
        Self::get_modification_on(conn, id)
    }

    fn get_modification_on(conn: &Connection, id: i64) -> Result<Modification> {
        let mut stmt = conn.prepare_cached(
            "SELECT id, vehicle_id, part_name, brand, category, install_date,
                    install_odometer, cost_cents, notes, maintenance_rule_id, created_at, updated_at
             FROM modifications
             WHERE id = ?1",
        )?;
        stmt.query_row(params![id], row_to_modification)
            .optional()?
            .ok_or(OpenDiffError::NotFound {
                entity: "Modification",
                id,
            })
    }

    pub fn create_modification(&self, input: &NewModification) -> Result<Modification> {
        input.validate()?;
        self.ensure_vehicle_exists(input.vehicle_id)?;
        let tx = self.conn.unchecked_transaction()?;
        if let Some(rule_id) = input.maintenance_rule_id {
            Self::ensure_maintenance_rule_for_vehicle(&tx, input.vehicle_id, rule_id)?;
        }
        let created = Self::insert_modification_on(&tx, input, input.maintenance_rule_id)?;
        if input.install_odometer.is_some() {
            Self::anchor_uninitialized_mileage_rules_on(&tx, input.vehicle_id)?;
        }
        tx.commit()?;
        Ok(created)
    }

    /// Atomically creates a [`Modification`] and optionally an associated [`MaintenanceRule`]
    /// seeded with the install date and odometer inside a single SQLite transaction.
    pub fn create_modification_with_rule(
        &self,
        new_mod: NewModification,
        linked_rule: Option<NewLinkedMaintenanceRule>,
    ) -> Result<(Modification, Option<MaintenanceRule>)> {
        new_mod.validate()?;
        if let Some(ref lr) = linked_rule {
            lr.validate()?;
        }
        if new_mod.maintenance_rule_id.is_some() && linked_rule.is_some() {
            return Err(OpenDiffError::Validation {
                field: "maintenance_rule_id",
                message: "cannot specify both maintenance_rule_id and linked_rule".to_owned(),
            });
        }
        self.ensure_vehicle_exists(new_mod.vehicle_id)?;

        let tx = self.conn.unchecked_transaction()?;
        let (created_mod, created_rule) = if let Some(lr) = linked_rule {
            let service_name = lr
                .service_type
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| new_mod.part_name.trim())
                .to_owned();
            let interval_days = match lr.interval_months {
                Some(months) => {
                    let days = i64::from(months).checked_mul(30).ok_or_else(|| {
                        OpenDiffError::Validation {
                            field: "interval_months",
                            message: "interval_months overflowed".to_owned(),
                        }
                    })?;
                    Some(days)
                }
                None => None,
            };
            let rule_input = NewMaintenanceRule {
                vehicle_id: new_mod.vehicle_id,
                name: service_name,
                interval_odometer: lr.interval_miles,
                interval_days,
                last_completed_date: Some(new_mod.install_date.clone()),
                last_completed_odometer: new_mod.install_odometer,
                notes: lr.notes,
                notifications_enabled: true,
                countdown_display: lr.countdown_display,
                calendar_interval_value: None,
                calendar_interval_unit: None,
                calendar_anchor_date: None,
                reminder_lead_days: None,
            };
            let rule = Self::insert_maintenance_rule_on(&tx, &rule_input)?;
            let modification = Self::insert_modification_on(&tx, &new_mod, Some(rule.id))?;
            if new_mod.install_odometer.is_some() {
                Self::anchor_uninitialized_mileage_rules_on(&tx, new_mod.vehicle_id)?;
            }
            (modification, Some(rule))
        } else {
            if let Some(rule_id) = new_mod.maintenance_rule_id {
                Self::ensure_maintenance_rule_for_vehicle(&tx, new_mod.vehicle_id, rule_id)?;
            }
            let modification =
                Self::insert_modification_on(&tx, &new_mod, new_mod.maintenance_rule_id)?;
            if new_mod.install_odometer.is_some() {
                Self::anchor_uninitialized_mileage_rules_on(&tx, new_mod.vehicle_id)?;
            }
            (modification, None)
        };
        tx.commit()?;
        Ok((created_mod, created_rule))
    }

    pub fn get_modification(&self, id: i64) -> Result<Modification> {
        Self::get_modification_on(&self.conn, id)
    }

    pub fn list_modifications(&self, vehicle_id: i64) -> Result<Vec<Modification>> {
        Self::list_modifications_on(&self.conn, vehicle_id)
    }

    fn list_modifications_on(conn: &Connection, vehicle_id: i64) -> Result<Vec<Modification>> {
        let mut stmt = conn.prepare_cached(
            "SELECT id, vehicle_id, part_name, brand, category, install_date,
                    install_odometer, cost_cents, notes, maintenance_rule_id, created_at, updated_at
             FROM modifications
             WHERE vehicle_id = ?1
             ORDER BY install_date DESC, id DESC",
        )?;
        let rows = stmt.query_map(params![vehicle_id], row_to_modification)?;
        let mut mods = Vec::new();
        for row in rows {
            mods.push(row?);
        }
        Ok(mods)
    }

    pub fn list_modifications_by_category(
        &self,
        vehicle_id: i64,
        category: &str,
    ) -> Result<Vec<Modification>> {
        let mut stmt = self.conn.prepare_cached(
            "SELECT id, vehicle_id, part_name, brand, category, install_date,
                    install_odometer, cost_cents, notes, maintenance_rule_id, created_at, updated_at
             FROM modifications
             WHERE vehicle_id = ?1 AND category = ?2
             ORDER BY install_date DESC, id DESC",
        )?;
        let rows = stmt.query_map(params![vehicle_id, category], row_to_modification)?;
        let mut mods = Vec::new();
        for row in rows {
            mods.push(row?);
        }
        Ok(mods)
    }

    pub fn update_modification(&self, id: i64, input: &UpdateModification) -> Result<Modification> {
        input.validate()?;
        let tx = self.conn.unchecked_transaction()?;
        let existing = Self::get_modification_on(&tx, id)?;
        if let Some(rule_id) = input.maintenance_rule_id {
            Self::ensure_maintenance_rule_for_vehicle(&tx, existing.vehicle_id, rule_id)?;
        }
        tx.execute(
            "UPDATE modifications
             SET part_name = ?1, brand = ?2, category = ?3, install_date = ?4,
                 install_odometer = ?5, cost_cents = ?6, notes = ?7, maintenance_rule_id = ?8,
                 updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
             WHERE id = ?9",
            params![
                input.part_name,
                input.brand,
                input.category,
                input.install_date,
                input.install_odometer,
                input.cost_cents,
                input.notes,
                input.maintenance_rule_id,
                id,
            ],
        )?;
        if input.install_odometer.is_some() {
            Self::anchor_uninitialized_mileage_rules_on(&tx, existing.vehicle_id)?;
        }
        let updated = Self::get_modification_on(&tx, id)?;
        tx.commit()?;
        Ok(updated)
    }

    pub fn delete_modification(&self, id: i64) -> Result<()> {
        let affected = self
            .conn
            .execute("DELETE FROM modifications WHERE id = ?1", params![id])?;
        if affected == 0 {
            return Err(OpenDiffError::NotFound {
                entity: "Modification",
                id,
            });
        }
        Ok(())
    }

    /// Computes total build spend, modification count, and per-category breakdown for `vehicle_id`.
    pub fn build_cost_summary(&self, vehicle_id: i64) -> Result<BuildCostSummary> {
        Self::ensure_vehicle_exists_on(&self.conn, vehicle_id)?;
        Self::build_cost_summary_on(&self.conn, vehicle_id)
    }

    fn build_cost_summary_on(conn: &Connection, vehicle_id: i64) -> Result<BuildCostSummary> {
        let mut stmt = conn.prepare_cached(
            "SELECT category, COALESCE(SUM(cost_cents), 0) AS total_cost_cents, COUNT(*) AS mod_count
             FROM modifications
             WHERE vehicle_id = ?1
             GROUP BY category
             ORDER BY total_cost_cents DESC, category ASC",
        )?;
        let rows = stmt.query_map(params![vehicle_id], |row| {
            let category: String = row.get(0)?;
            let total_cost_cents: i64 = row.get(1)?;
            let mod_count_raw: i64 = row.get(2)?;
            let mod_count = usize::try_from(mod_count_raw).unwrap_or(0);
            Ok(BuildCategoryCost {
                category,
                total_cost_cents,
                mod_count,
            })
        })?;

        let mut by_category = Vec::new();
        let mut total_cost_cents: i64 = 0;
        let mut mod_count: usize = 0;
        for row in rows {
            let entry = row?;
            total_cost_cents = total_cost_cents.saturating_add(entry.total_cost_cents);
            mod_count = mod_count.saturating_add(entry.mod_count);
            by_category.push(entry);
        }

        Ok(BuildCostSummary {
            total_cost_cents,
            mod_count,
            by_category,
        })
    }

    // -------------------------------------------------------------------------
    // Domain Evaluations, Snapshots & Analytics
    // -------------------------------------------------------------------------

    /// Returns the highest recorded odometer reading across odometer entries,
    /// service records, fuel entries, and modifications for `vehicle_id`.
    pub fn current_odometer(&self, vehicle_id: i64) -> Result<Option<i64>> {
        Self::ensure_vehicle_exists_on(&self.conn, vehicle_id)?;
        Self::current_odometer_on(&self.conn, vehicle_id)
    }

    fn current_odometer_on(conn: &Connection, vehicle_id: i64) -> Result<Option<i64>> {
        let mut stmt = conn.prepare_cached(
            "SELECT MAX(odometer) FROM (
                SELECT odometer FROM odometer_entries WHERE vehicle_id = ?1
                UNION ALL
                SELECT odometer FROM service_records WHERE vehicle_id = ?1
                UNION ALL
                SELECT odometer FROM fuel_entries WHERE vehicle_id = ?1 AND odometer IS NOT NULL
                UNION ALL
                SELECT install_odometer AS odometer
                FROM modifications
                WHERE vehicle_id = ?1 AND install_odometer IS NOT NULL
            )",
        )?;
        let max_odom: Option<i64> = stmt.query_row(params![vehicle_id], |row| row.get(0))?;
        Ok(max_odom)
    }

    /// Evaluates all maintenance rules for `vehicle_id` using [`DueThresholds::default()`].
    pub fn evaluate_maintenance(
        &self,
        vehicle_id: i64,
        reference_date: &str,
        odometer_override: Option<i64>,
    ) -> Result<Vec<MaintenanceEvaluation>> {
        self.evaluate_maintenance_with_thresholds(
            vehicle_id,
            reference_date,
            odometer_override,
            DueThresholds::default(),
        )
    }

    /// Evaluates all maintenance rules for `vehicle_id` with custom due-soon thresholds.
    pub fn evaluate_maintenance_with_thresholds(
        &self,
        vehicle_id: i64,
        reference_date: &str,
        odometer_override: Option<i64>,
        thresholds: DueThresholds,
    ) -> Result<Vec<MaintenanceEvaluation>> {
        Self::ensure_vehicle_exists_on(&self.conn, vehicle_id)?;
        validate_iso_date(reference_date)?;
        if let Some(odom) = odometer_override
            && odom < 0
        {
            return Err(OpenDiffError::NegativeValue {
                field: "odometer",
                value: odom,
            });
        }
        thresholds.validate()?;

        let current_odom = match odometer_override {
            Some(odom) => Some(odom),
            None => Self::current_odometer_on(&self.conn, vehicle_id)?,
        };

        let rules = Self::list_maintenance_rules_on(&self.conn, vehicle_id)?;
        let mut evaluations = Vec::with_capacity(rules.len());
        for rule in &rules {
            evaluations.push(evaluate_maintenance_rule_with_thresholds(
                rule,
                current_odom,
                reference_date,
                thresholds,
            )?);
        }
        Ok(evaluations)
    }

    /// Computes per-segment and overall fuel economy statistics for `vehicle_id`.
    pub fn fuel_economy_stats(&self, vehicle_id: i64) -> Result<FuelEconomyStats> {
        Self::ensure_vehicle_exists_on(&self.conn, vehicle_id)?;
        let entries = Self::list_fuel_entries_on(&self.conn, vehicle_id)?;
        Ok(calculate_fuel_economy(&entries))
    }

    fn vehicle_dashboard_snapshot_on(
        conn: &Connection,
        vehicle: Vehicle,
        reference_date: &str,
    ) -> Result<VehicleDashboardSnapshot> {
        let vehicle_id = vehicle.id;
        let fuel_entries = Self::list_fuel_entries_on(conn, vehicle_id)?;
        let service_records = Self::list_service_records_on(conn, vehicle_id)?;
        let odometer_entries = Self::list_odometer_entries_on(conn, vehicle_id)?;
        let modifications = Self::list_modifications_on(conn, vehicle_id)?;
        let maintenance_rules = Self::list_maintenance_rules_on(conn, vehicle_id)?;
        let build_cost_summary = Self::build_cost_summary_on(conn, vehicle_id)?;

        let current_odometer = derive_current_odometer(
            &odometer_entries,
            &service_records,
            &fuel_entries,
            &modifications,
        );
        let fuel_stats = calculate_fuel_economy(&fuel_entries);
        let thresholds = DueThresholds::default();
        let mut maintenance_statuses = Vec::with_capacity(maintenance_rules.len());
        for rule in &maintenance_rules {
            maintenance_statuses.push(evaluate_maintenance_rule_with_thresholds(
                rule,
                current_odometer,
                reference_date,
                thresholds,
            )?);
        }

        Ok(VehicleDashboardSnapshot {
            vehicle,
            current_odometer,
            maintenance_statuses,
            fuel_stats,
            fuel_entries,
            service_records,
            odometer_entries,
            modifications,
            build_cost_summary,
        })
    }

    /// Fetches the complete dashboard snapshot for `vehicle_id` using today's local date
    /// inside a single deferred SQLite read transaction.
    pub fn vehicle_dashboard_snapshot(&self, vehicle_id: i64) -> Result<VehicleDashboardSnapshot> {
        let today = today_iso_date();
        self.vehicle_dashboard_snapshot_as_of(vehicle_id, &today)
    }

    /// Fetches the complete dashboard snapshot for `vehicle_id` evaluated against
    /// `reference_date` inside a single deferred SQLite read transaction.
    pub fn vehicle_dashboard_snapshot_as_of(
        &self,
        vehicle_id: i64,
        reference_date: &str,
    ) -> Result<VehicleDashboardSnapshot> {
        validate_iso_date(reference_date)?;
        let tx = Transaction::new_unchecked(&self.conn, TransactionBehavior::Deferred)?;
        let vehicle = Self::get_vehicle_on(&tx, vehicle_id)?;
        let snapshot = Self::vehicle_dashboard_snapshot_on(&tx, vehicle, reference_date)?;
        tx.commit()?;
        Ok(snapshot)
    }

    /// Fetches all vehicles and the active vehicle's dashboard snapshot using today's local date
    /// inside a single deferred SQLite read transaction.
    pub fn app_bootstrap_snapshot(
        &self,
        active_vehicle_id: Option<i64>,
    ) -> Result<AppBootstrapSnapshot> {
        let today = today_iso_date();
        self.app_bootstrap_snapshot_as_of(active_vehicle_id, &today)
    }

    /// Fetches all vehicles and the active vehicle's dashboard snapshot evaluated against
    /// `reference_date` inside a single deferred SQLite read transaction.
    ///
    /// Falls back to the first vehicle when `active_vehicle_id` is `None` or missing.
    pub fn app_bootstrap_snapshot_as_of(
        &self,
        active_vehicle_id: Option<i64>,
        reference_date: &str,
    ) -> Result<AppBootstrapSnapshot> {
        validate_iso_date(reference_date)?;
        let tx = Transaction::new_unchecked(&self.conn, TransactionBehavior::Deferred)?;
        let vehicles = Self::list_vehicles_on(&tx)?;
        let selected_vehicle = active_vehicle_id
            .and_then(|id| vehicles.iter().find(|v| v.id == id).cloned())
            .or_else(|| vehicles.first().cloned());

        let active_snapshot = match selected_vehicle {
            Some(vehicle) => Some(Self::vehicle_dashboard_snapshot_on(
                &tx,
                vehicle,
                reference_date,
            )?),
            None => None,
        };
        tx.commit()?;

        Ok(AppBootstrapSnapshot {
            vehicles,
            active_snapshot,
        })
    }

    // -------------------------------------------------------------------------
    // LubeLogger CSV Import
    // -------------------------------------------------------------------------

    /// Imports LubeLogger CSV records for `vehicle_id` inside a single SQLite
    /// transaction, skipping exact duplicate rows on re-import.
    pub fn import_lubelogger_csv<R: Read>(
        &mut self,
        vehicle_id: i64,
        reader: R,
        kind_override: Option<ImportKind>,
    ) -> Result<ImportSummary> {
        self.ensure_vehicle_exists(vehicle_id)?;
        let tx = self.conn.transaction()?;
        let summary = run_lubelogger_import(&tx, vehicle_id, reader, kind_override)?;
        if summary.kind != ImportKind::Rule && summary.imported_count > 0 {
            Self::anchor_uninitialized_mileage_rules_on(&tx, vehicle_id)?;
        }
        tx.commit()?;
        Ok(summary)
    }

    /// Imports a LubeLogger CSV file on disk for `vehicle_id` inside a single
    /// SQLite transaction, skipping exact duplicate rows on re-import.
    pub fn import_lubelogger_csv_file<P: AsRef<Path>>(
        &mut self,
        vehicle_id: i64,
        path: P,
        kind_override: Option<ImportKind>,
    ) -> Result<ImportSummary> {
        let path_ref = path.as_ref();
        let file_name = path_ref
            .file_name()
            .and_then(|name| name.to_str())
            .map(str::to_owned);
        let file = File::open(path_ref)?;
        let reader = BufReader::new(file);
        self.ensure_vehicle_exists(vehicle_id)?;
        let tx = self.conn.transaction()?;
        let summary = crate::import::run_lubelogger_import_with_filename(
            &tx,
            vehicle_id,
            reader,
            kind_override,
            file_name.as_deref(),
        )?;
        if summary.kind != ImportKind::Rule && summary.imported_count > 0 {
            Self::anchor_uninitialized_mileage_rules_on(&tx, vehicle_id)?;
        }
        tx.commit()?;
        Ok(summary)
    }

    // -------------------------------------------------------------------------
    // Build & Service Sheet Export
    // -------------------------------------------------------------------------

    /// Exports a clean, deterministic Markdown Build & Service Sheet for `vehicle_id`.
    pub fn export_vehicle_markdown(&self, vehicle_id: i64) -> Result<String> {
        crate::export::export_vehicle_markdown(self, vehicle_id)
    }

    /// Exports a deterministic Markdown Build & Service Sheet evaluated against `reference_date`.
    pub fn export_vehicle_markdown_as_of(
        &self,
        vehicle_id: i64,
        reference_date: &str,
    ) -> Result<String> {
        crate::export::export_vehicle_markdown_as_of(self, vehicle_id, reference_date)
    }

    /// Exports a structured JSON backup of `vehicle_id` and all child records.
    pub fn export_vehicle_json(&self, vehicle_id: i64) -> Result<String> {
        crate::export::export_vehicle_json(self, vehicle_id)
    }

    /// Exports a deterministic PDF 1.4 Build & Service Sheet for `vehicle_id`.
    pub fn export_vehicle_pdf(&self, vehicle_id: i64) -> Result<Vec<u8>> {
        crate::export::export_vehicle_pdf(self, vehicle_id)
    }

    /// Exports a deterministic PDF 1.4 Build & Service Sheet evaluated against `as_of_date`.
    pub fn export_vehicle_pdf_as_of(&self, vehicle_id: i64, as_of_date: &str) -> Result<Vec<u8>> {
        crate::export::export_vehicle_pdf_as_of(self, vehicle_id, as_of_date)
    }

    /// Exports a single chronological unified CSV ledger for `vehicle_id`.
    pub fn export_vehicle_unified_csv(&self, vehicle_id: i64) -> Result<String> {
        crate::export::export_vehicle_unified_csv(self, vehicle_id)
    }

    /// Exports 4 LubeLogger-compatible CSV strings (`fuel`, `service`, `upgrades`, `odometer`).
    pub fn export_lubelogger_csvs(
        &self,
        vehicle_id: i64,
    ) -> Result<crate::export::LubeLoggerCsvExports> {
        crate::export::export_lubelogger_csvs(self, vehicle_id)
    }

    /// Imports a structured `VehicleExportBundle` JSON backup inside a single transaction,
    /// matching existing vehicles by VIN or identity metadata and deduplicating child rows.
    pub fn import_vehicle_json(&mut self, json_data: &str) -> Result<JsonImportSummary> {
        let tx = self.conn.transaction()?;
        let summary = run_vehicle_json_import(&tx, json_data)?;
        tx.commit()?;
        Ok(summary)
    }
}

fn row_to_vehicle(row: &Row<'_>) -> rusqlite::Result<Vehicle> {
    Ok(Vehicle {
        id: row.get(0)?,
        year: row.get(1)?,
        make: row.get(2)?,
        model: row.get(3)?,
        license_plate: row.get(4)?,
        vin: row.get(5)?,
        notes: row.get(6)?,
        icon: row.get(7)?,
        color_hex: row.get(8)?,
    })
}

fn row_to_service_record(row: &Row<'_>) -> rusqlite::Result<ServiceRecord> {
    let kind_raw: String = row.get(8)?;
    let kind = ServiceKind::parse(&kind_raw).map_err(|err| {
        rusqlite::Error::FromSqlConversionFailure(8, rusqlite::types::Type::Text, Box::new(err))
    })?;
    Ok(ServiceRecord {
        id: row.get(0)?,
        vehicle_id: row.get(1)?,
        date: row.get(2)?,
        odometer: row.get(3)?,
        description: row.get(4)?,
        cost_cents: row.get(5)?,
        category: row.get(6)?,
        notes: row.get(7)?,
        kind,
    })
}

fn row_to_odometer_entry(row: &Row<'_>) -> rusqlite::Result<OdometerEntry> {
    Ok(OdometerEntry {
        id: row.get(0)?,
        vehicle_id: row.get(1)?,
        date: row.get(2)?,
        odometer: row.get(3)?,
        notes: row.get(4)?,
    })
}

fn row_to_fuel_entry(row: &Row<'_>) -> rusqlite::Result<FuelEntry> {
    Ok(FuelEntry {
        id: row.get(0)?,
        vehicle_id: row.get(1)?,
        date: row.get(2)?,
        odometer: row.get(3)?,
        fuel_milliunits: row.get(4)?,
        cost_cents: row.get(5)?,
        is_full_tank: row.get(6)?,
        missed_fill_up: row.get(7)?,
        notes: row.get(8)?,
    })
}

fn row_to_maintenance_rule(row: &Row<'_>) -> rusqlite::Result<MaintenanceRule> {
    let countdown_raw: String = row.get(9)?;
    let countdown_display = CountdownDisplay::parse(&countdown_raw).map_err(|err| {
        rusqlite::Error::FromSqlConversionFailure(9, rusqlite::types::Type::Text, Box::new(err))
    })?;
    let calendar_unit_raw: Option<String> = row.get(11)?;
    let calendar_interval_unit = match calendar_unit_raw {
        Some(raw) => Some(CalendarIntervalUnit::parse(&raw).map_err(|err| {
            rusqlite::Error::FromSqlConversionFailure(
                11,
                rusqlite::types::Type::Text,
                Box::new(err),
            )
        })?),
        None => None,
    };
    Ok(MaintenanceRule {
        id: row.get(0)?,
        vehicle_id: row.get(1)?,
        name: row.get(2)?,
        interval_odometer: row.get(3)?,
        interval_days: row.get(4)?,
        last_completed_date: row.get(5)?,
        last_completed_odometer: row.get(6)?,
        notes: row.get(7)?,
        notifications_enabled: row.get(8)?,
        countdown_display,
        calendar_interval_value: row.get(10)?,
        calendar_interval_unit,
        calendar_anchor_date: row.get(12)?,
        reminder_lead_days: row.get(13)?,
    })
}

fn row_to_modification(row: &Row<'_>) -> rusqlite::Result<Modification> {
    Ok(Modification {
        id: row.get(0)?,
        vehicle_id: row.get(1)?,
        part_name: row.get(2)?,
        brand: row.get(3)?,
        category: row.get(4)?,
        install_date: row.get(5)?,
        install_odometer: row.get(6)?,
        cost_cents: row.get(7)?,
        notes: row.get(8)?,
        maintenance_rule_id: row.get(9)?,
        created_at: row.get(10)?,
        updated_at: row.get(11)?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::maintenance::DueStatus;
    use crate::models::{DEFAULT_VEHICLE_COLOR_HEX, DEFAULT_VEHICLE_ICON};

    fn sample_vehicle(db: &Database) -> Vehicle {
        db.create_vehicle(&NewVehicle {
            year: Some(2021),
            make: "Subaru".to_owned(),
            model: "Outback".to_owned(),
            license_plate: Some("ABC-123".to_owned()),
            vin: Some("4S4BTANC0M3123456".to_owned()),
            notes: Some("Daily driver".to_owned()),
            icon: DEFAULT_VEHICLE_ICON.to_owned(),
            color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
        })
        .expect("create sample vehicle")
    }

    #[test]
    fn in_memory_enforces_pragmas_and_latest_schema() {
        let db = Database::open_in_memory().expect("open in-memory db");
        let status = db.pragma_status().expect("pragma status");
        assert_ne!(status.journal_mode.to_lowercase(), "wal");
        assert_eq!(status.synchronous, 2);
        assert!(status.foreign_keys);
        assert_eq!(status.user_version, CURRENT_SCHEMA_VERSION);
        assert_eq!(status.user_version, 9);
        assert_eq!(db.temp_store().expect("temp store"), 2);
        assert_eq!(db.cache_size().expect("cache size"), -8000);
        assert_eq!(db.mmap_size().expect("mmap size"), None);
    }

    #[test]
    fn hot_queries_use_composite_indexes_in_explain_query_plan() {
        let db = Database::open_in_memory().expect("open db");
        let v = sample_vehicle(&db);

        let explain = |sql: &str| -> String {
            let mut stmt = db
                .conn
                .prepare(&format!("EXPLAIN QUERY PLAN {sql}"))
                .expect("prepare explain");
            let details: Vec<String> = stmt
                .query_map(params![v.id], |row| row.get::<_, String>(3))
                .expect("query explain")
                .map(|r| r.expect("explain detail"))
                .collect();
            details.join(" | ")
        };

        let service_plan = explain(
            "SELECT id, vehicle_id, date, odometer, description, cost_cents, category, notes, kind
             FROM service_records
             WHERE vehicle_id = ?1
             ORDER BY date DESC, id DESC",
        );
        assert!(
            service_plan.contains("USING INDEX idx_service_records_vehicle_date"),
            "unexpected service plan: {service_plan}"
        );
        assert!(
            !service_plan.contains("USE TEMP B-TREE"),
            "service plan required temp b-tree sort: {service_plan}"
        );

        let fuel_plan = explain(
            "SELECT id, vehicle_id, date, odometer, fuel_milliunits, cost_cents, is_full_tank, missed_fill_up, notes
             FROM fuel_entries
             WHERE vehicle_id = ?1
             ORDER BY date DESC, id DESC",
        );
        assert!(
            fuel_plan.contains("USING INDEX idx_fuel_entries_vehicle_date"),
            "unexpected fuel plan: {fuel_plan}"
        );
        assert!(
            !fuel_plan.contains("USE TEMP B-TREE"),
            "fuel plan required temp b-tree sort: {fuel_plan}"
        );

        let odometer_plan = explain(
            "SELECT id, vehicle_id, date, odometer, notes
             FROM odometer_entries
             WHERE vehicle_id = ?1
             ORDER BY date DESC, id DESC",
        );
        assert!(
            odometer_plan.contains("USING INDEX idx_odometer_entries_vehicle_date"),
            "unexpected odometer plan: {odometer_plan}"
        );

        let mod_plan = explain(
            "SELECT id, vehicle_id, part_name, brand, category, install_date,
                    install_odometer, cost_cents, notes, maintenance_rule_id, created_at, updated_at
             FROM modifications
             WHERE vehicle_id = ?1
             ORDER BY install_date DESC, id DESC",
        );
        assert!(
            mod_plan.contains("USING INDEX idx_modifications_vehicle_install_date_id"),
            "unexpected mod plan: {mod_plan}"
        );
        assert!(
            !mod_plan.contains("USE TEMP B-TREE"),
            "mod plan required temp b-tree sort: {mod_plan}"
        );

        let rules_plan = explain(
            "SELECT id, vehicle_id, name, interval_odometer, interval_days,
                    last_completed_date, last_completed_odometer, notes, notifications_enabled, countdown_display
             FROM maintenance_rules
             WHERE vehicle_id = ?1
             ORDER BY id ASC",
        );
        assert!(
            rules_plan.contains("USING INDEX idx_maintenance_rules_vehicle"),
            "unexpected rules plan: {rules_plan}"
        );

        let service_odom_plan =
            explain("SELECT MAX(odometer) FROM service_records WHERE vehicle_id = ?1");
        assert!(
            service_odom_plan.contains("USING COVERING INDEX idx_service_records_vehicle_odometer"),
            "unexpected service odometer plan: {service_odom_plan}"
        );

        let fuel_odom_plan = explain(
            "SELECT MAX(odometer) FROM fuel_entries WHERE vehicle_id = ?1 AND odometer IS NOT NULL",
        );
        assert!(
            fuel_odom_plan.contains("USING COVERING INDEX idx_fuel_entries_vehicle_odometer"),
            "unexpected fuel odometer plan: {fuel_odom_plan}"
        );
    }

    #[test]
    fn unsupported_future_schema_version_is_rejected() {
        let mut conn = Connection::open_in_memory().expect("open memory");
        conn.execute_batch("PRAGMA user_version = 99;")
            .expect("set version 99");
        let err = Database::migrate(&mut conn).expect_err("future schema should fail");
        assert!(matches!(
            err,
            OpenDiffError::UnsupportedSchemaVersion {
                version: 99,
                max_supported: 9
            }
        ));
    }

    #[test]
    fn vehicle_crud_with_some_and_none_year_and_not_found() {
        let db = Database::open_in_memory().expect("open db");
        let v = sample_vehicle(&db);
        assert_eq!(v.year, Some(2021));
        assert_eq!(v.make, "Subaru");
        assert_eq!(v.icon, DEFAULT_VEHICLE_ICON);
        assert_eq!(v.color_hex, DEFAULT_VEHICLE_COLOR_HEX);

        let mower = db
            .create_vehicle(&NewVehicle {
                year: None,
                make: "Honda".to_owned(),
                model: "HRX217".to_owned(),
                license_plate: None,
                vin: None,
                notes: Some("Lawn mower".to_owned()),
                icon: "push_mower".to_owned(),
                color_hex: "#dc2626".to_owned(),
            })
            .expect("create vehicle without year");
        assert_eq!(mower.year, None);
        assert_eq!(mower.icon, "push_mower");
        assert_eq!(mower.color_hex, "#DC2626");

        let bad_color = db.create_vehicle(&NewVehicle {
            year: Some(2020),
            make: "Bad".to_owned(),
            model: "Color".to_owned(),
            license_plate: None,
            vin: None,
            notes: None,
            icon: "sedan".to_owned(),
            color_hex: "red".to_owned(),
        });
        assert!(matches!(
            bad_color,
            Err(OpenDiffError::Validation {
                field: "color_hex",
                ..
            })
        ));

        let fetched = db.get_vehicle(v.id).expect("get vehicle");
        assert_eq!(fetched, v);
        assert_eq!(db.get_vehicle(mower.id).expect("get mower"), mower);

        let list = db.list_vehicles().expect("list vehicles");
        assert_eq!(list, vec![v.clone(), mower.clone()]);

        let updated = db
            .update_vehicle(
                v.id,
                &UpdateVehicle {
                    year: Some(2022),
                    make: "Subaru".to_owned(),
                    model: "Outback Wilderness".to_owned(),
                    license_plate: None,
                    vin: v.vin.clone(),
                    notes: None,
                    icon: "suv".to_owned(),
                    color_hex: "#15803d".to_owned(),
                },
            )
            .expect("update vehicle");
        assert_eq!(updated.year, Some(2022));
        assert_eq!(updated.model, "Outback Wilderness");
        assert_eq!(updated.license_plate, None);
        assert_eq!(updated.icon, "suv");
        assert_eq!(updated.color_hex, "#15803D");

        let cleared_year = db
            .update_vehicle(
                v.id,
                &UpdateVehicle {
                    year: None,
                    make: "Subaru".to_owned(),
                    model: "Outback Wilderness".to_owned(),
                    license_plate: None,
                    vin: v.vin.clone(),
                    notes: None,
                    icon: "🚜".to_owned(),
                    color_hex: "#2563EB".to_owned(),
                },
            )
            .expect("clear vehicle year");
        assert_eq!(cleared_year.year, None);
        assert_eq!(cleared_year.icon, "🚜");
        assert_eq!(cleared_year.color_hex, "#2563EB");

        let added_year = db
            .update_vehicle(
                mower.id,
                &UpdateVehicle {
                    year: Some(2023),
                    make: "Honda".to_owned(),
                    model: "HRX217".to_owned(),
                    license_plate: None,
                    vin: None,
                    notes: Some("Lawn mower".to_owned()),
                    icon: "push_mower".to_owned(),
                    color_hex: "#DC2626".to_owned(),
                },
            )
            .expect("set vehicle year");
        assert_eq!(added_year.year, Some(2023));

        db.delete_vehicle(v.id).expect("delete vehicle");
        assert!(matches!(
            db.get_vehicle(v.id),
            Err(OpenDiffError::NotFound {
                entity: "Vehicle",
                ..
            })
        ));
        assert!(matches!(
            db.delete_vehicle(v.id),
            Err(OpenDiffError::NotFound {
                entity: "Vehicle",
                ..
            })
        ));
        assert!(matches!(
            db.update_vehicle(
                v.id,
                &UpdateVehicle {
                    year: Some(2022),
                    make: "Subaru".to_owned(),
                    model: "Outback".to_owned(),
                    license_plate: None,
                    vin: None,
                    notes: None,
                    icon: DEFAULT_VEHICLE_ICON.to_owned(),
                    color_hex: DEFAULT_VEHICLE_COLOR_HEX.to_owned(),
                }
            ),
            Err(OpenDiffError::NotFound {
                entity: "Vehicle",
                ..
            })
        ));
    }

    #[test]
    fn child_records_crud_and_not_found_errors() {
        let db = Database::open_in_memory().expect("open db");
        let v = sample_vehicle(&db);

        // ServiceRecord CRUD
        let sr = db
            .create_service_record(&NewServiceRecord {
                vehicle_id: v.id,
                date: "2026-03-10".to_owned(),
                odometer: 45_000,
                description: "Synthetic oil change".to_owned(),
                cost_cents: 8999,
                category: Some("Maintenance".to_owned()),
                notes: None,
                kind: ServiceKind::Service,
            })
            .expect("create service record");
        assert_eq!(sr.cost_cents, 8999);
        assert_eq!(sr.kind, ServiceKind::Service);
        assert_eq!(db.list_service_records(v.id).expect("list sr").len(), 1);

        let sr_updated = db
            .update_service_record(
                sr.id,
                &UpdateServiceRecord {
                    date: "2026-03-11".to_owned(),
                    odometer: 45_050,
                    description: "Oil + filter".to_owned(),
                    cost_cents: 9500,
                    category: None,
                    notes: Some("Done at dealer".to_owned()),
                    kind: ServiceKind::Repair,
                },
            )
            .expect("update sr");
        assert_eq!(sr_updated.odometer, 45_050);
        assert_eq!(sr_updated.kind, ServiceKind::Repair);

        // OdometerEntry CRUD
        let odom = db
            .create_odometer_entry(&NewOdometerEntry {
                vehicle_id: v.id,
                date: "2026-03-12".to_owned(),
                odometer: 45_100,
                notes: None,
            })
            .expect("create odometer");
        assert_eq!(db.list_odometer_entries(v.id).expect("list odom").len(), 1);
        let odom_updated = db
            .update_odometer_entry(
                odom.id,
                &UpdateOdometerEntry {
                    date: "2026-03-13".to_owned(),
                    odometer: 45_200,
                    notes: Some("Trip".to_owned()),
                },
            )
            .expect("update odom");
        assert_eq!(odom_updated.odometer, 45_200);

        // FuelEntry CRUD
        let fuel = db
            .create_fuel_entry(&NewFuelEntry {
                vehicle_id: v.id,
                date: "2026-03-14".to_owned(),
                odometer: Some(45_300),
                fuel_milliunits: 14_250,
                cost_cents: 5120,
                is_full_tank: true,
                missed_fill_up: false,
                notes: None,
            })
            .expect("create fuel");
        assert!(fuel.is_full_tank);
        assert!(!fuel.missed_fill_up);
        assert_eq!(fuel.odometer, Some(45_300));
        assert_eq!(db.list_fuel_entries(v.id).expect("list fuel").len(), 1);

        // MaintenanceRule CRUD
        let rule = db
            .create_maintenance_rule(&NewMaintenanceRule {
                vehicle_id: v.id,
                name: "Oil Change".to_owned(),
                interval_odometer: Some(5000),
                interval_days: Some(180),
                last_completed_date: Some("2026-03-10".to_owned()),
                last_completed_odometer: Some(45_000),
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
                &UpdateMaintenanceRule {
                    name: "Oil Change".to_owned(),
                    interval_odometer: Some(5000),
                    interval_days: Some(180),
                    last_completed_date: Some("2026-03-10".to_owned()),
                    last_completed_odometer: Some(45_000),
                    notes: None,
                    notifications_enabled: false,
                    countdown_display: CountdownDisplay::Days,
                    calendar_interval_value: None,
                    calendar_interval_unit: None,
                    calendar_anchor_date: None,
                    reminder_lead_days: None,
                },
            )
            .expect("update rule notifications_enabled and countdown_display");
        assert!(!rule_updated.notifications_enabled);
        assert_eq!(rule_updated.countdown_display, CountdownDisplay::Days);
        assert_eq!(
            db.list_maintenance_rules(v.id).expect("list rules")[0].countdown_display,
            CountdownDisplay::Days
        );

        // Modification CRUD
        let modification = db
            .create_modification(&NewModification {
                vehicle_id: v.id,
                part_name: "Bilstein B6 Struts".to_owned(),
                brand: Some("Bilstein".to_owned()),
                category: "Suspension".to_owned(),
                install_date: "2026-03-15".to_owned(),
                install_odometer: Some(45_350),
                cost_cents: 65_000,
                notes: Some("Front pair".to_owned()),
                maintenance_rule_id: None,
            })
            .expect("create modification");
        assert!(!modification.created_at.is_empty());
        assert_eq!(modification.created_at, modification.updated_at);
        assert_eq!(db.list_modifications(v.id).expect("list mods").len(), 1);

        let mod_updated = db
            .update_modification(
                modification.id,
                &UpdateModification {
                    part_name: "Bilstein B6 Strut Set".to_owned(),
                    brand: Some("Bilstein".to_owned()),
                    category: "Suspension".to_owned(),
                    install_date: "2026-03-16".to_owned(),
                    install_odometer: Some(45_360),
                    cost_cents: 120_000,
                    notes: Some("Full set".to_owned()),
                    maintenance_rule_id: None,
                },
            )
            .expect("update modification");
        assert_eq!(mod_updated.cost_cents, 120_000);
        assert_eq!(mod_updated.created_at, modification.created_at);

        // Missing vehicle returns NotFound for all child create operations
        assert!(matches!(
            db.create_service_record(&NewServiceRecord {
                vehicle_id: 9999,
                date: "2026-03-10".to_owned(),
                odometer: 100,
                description: "Test".to_owned(),
                cost_cents: 100,
                category: None,
                notes: None,
                kind: ServiceKind::Service,
            }),
            Err(OpenDiffError::NotFound {
                entity: "Vehicle",
                id: 9999
            })
        ));
        assert!(matches!(
            db.create_odometer_entry(&NewOdometerEntry {
                vehicle_id: 9999,
                date: "2026-03-10".to_owned(),
                odometer: 100,
                notes: None,
            }),
            Err(OpenDiffError::NotFound {
                entity: "Vehicle",
                id: 9999
            })
        ));
        assert!(matches!(
            db.create_fuel_entry(&NewFuelEntry {
                vehicle_id: 9999,
                date: "2026-03-10".to_owned(),
                odometer: Some(100),
                fuel_milliunits: 1000,
                cost_cents: 100,
                is_full_tank: true,
                missed_fill_up: false,
                notes: None,
            }),
            Err(OpenDiffError::NotFound {
                entity: "Vehicle",
                id: 9999
            })
        ));
        assert!(matches!(
            db.create_maintenance_rule(&NewMaintenanceRule {
                vehicle_id: 9999,
                name: "Oil".to_owned(),
                interval_odometer: Some(5000),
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
            }),
            Err(OpenDiffError::NotFound {
                entity: "Vehicle",
                id: 9999
            })
        ));
        assert!(matches!(
            db.create_modification(&NewModification {
                vehicle_id: 9999,
                part_name: "Sway Bar".to_owned(),
                brand: None,
                category: "Suspension".to_owned(),
                install_date: "2026-03-10".to_owned(),
                install_odometer: None,
                cost_cents: 25_000,
                notes: None,
                maintenance_rule_id: None,
            }),
            Err(OpenDiffError::NotFound {
                entity: "Vehicle",
                id: 9999
            })
        ));

        // Deletes work and subsequent gets/updates/deletes return NotFound
        db.delete_service_record(sr.id).expect("delete sr");
        assert!(matches!(
            db.get_service_record(sr.id),
            Err(OpenDiffError::NotFound {
                entity: "ServiceRecord",
                ..
            })
        ));
        assert!(matches!(
            db.delete_service_record(sr.id),
            Err(OpenDiffError::NotFound {
                entity: "ServiceRecord",
                ..
            })
        ));

        db.delete_odometer_entry(odom.id).expect("delete odom");
        assert!(matches!(
            db.delete_odometer_entry(odom.id),
            Err(OpenDiffError::NotFound {
                entity: "OdometerEntry",
                ..
            })
        ));

        db.delete_fuel_entry(fuel.id).expect("delete fuel");
        assert!(matches!(
            db.delete_fuel_entry(fuel.id),
            Err(OpenDiffError::NotFound {
                entity: "FuelEntry",
                ..
            })
        ));

        db.delete_maintenance_rule(rule.id).expect("delete rule");
        assert!(matches!(
            db.delete_maintenance_rule(rule.id),
            Err(OpenDiffError::NotFound {
                entity: "MaintenanceRule",
                ..
            })
        ));

        db.delete_modification(modification.id).expect("delete mod");
        assert!(matches!(
            db.get_modification(modification.id),
            Err(OpenDiffError::NotFound {
                entity: "Modification",
                ..
            })
        ));
        assert!(matches!(
            db.update_modification(
                modification.id,
                &UpdateModification {
                    part_name: "Sway Bar".to_owned(),
                    brand: None,
                    category: "Suspension".to_owned(),
                    install_date: "2026-03-16".to_owned(),
                    install_odometer: None,
                    cost_cents: 25_000,
                    notes: None,
                    maintenance_rule_id: None,
                }
            ),
            Err(OpenDiffError::NotFound {
                entity: "Modification",
                ..
            })
        ));
        assert!(matches!(
            db.delete_modification(modification.id),
            Err(OpenDiffError::NotFound {
                entity: "Modification",
                ..
            })
        ));
    }

    #[test]
    fn fuel_entry_crud_allows_none_odometer_and_ignores_in_current_odometer() {
        let db = Database::open_in_memory().expect("open db");
        let v = sample_vehicle(&db);

        let no_odom = db
            .create_fuel_entry(&NewFuelEntry {
                vehicle_id: v.id,
                date: "2026-03-01".to_owned(),
                odometer: None,
                fuel_milliunits: 12_000,
                cost_cents: 4_200,
                is_full_tank: true,
                missed_fill_up: false,
                notes: Some("Receipt scan without odometer".to_owned()),
            })
            .expect("create fuel without odometer");
        assert_eq!(no_odom.odometer, None);
        assert_eq!(db.current_odometer(v.id).expect("curr odom"), None);

        let with_odom = db
            .update_fuel_entry(
                no_odom.id,
                &UpdateFuelEntry {
                    date: "2026-03-01".to_owned(),
                    odometer: Some(45_100),
                    fuel_milliunits: 12_000,
                    cost_cents: 4_200,
                    is_full_tank: true,
                    missed_fill_up: false,
                    notes: Some("Added odometer".to_owned()),
                },
            )
            .expect("update fuel adding odometer");
        assert_eq!(with_odom.odometer, Some(45_100));
        assert_eq!(db.current_odometer(v.id).expect("curr odom"), Some(45_100));

        let cleared = db
            .update_fuel_entry(
                no_odom.id,
                &UpdateFuelEntry {
                    date: "2026-03-01".to_owned(),
                    odometer: None,
                    fuel_milliunits: 12_000,
                    cost_cents: 4_200,
                    is_full_tank: true,
                    missed_fill_up: false,
                    notes: None,
                },
            )
            .expect("update fuel clearing odometer");
        assert_eq!(cleared.odometer, None);
        assert_eq!(db.current_odometer(v.id).expect("curr odom"), None);

        let neg_err = db.create_fuel_entry(&NewFuelEntry {
            vehicle_id: v.id,
            date: "2026-03-02".to_owned(),
            odometer: Some(-1),
            fuel_milliunits: 10_000,
            cost_cents: 3_500,
            is_full_tank: true,
            missed_fill_up: false,
            notes: None,
        });
        assert!(matches!(
            neg_err,
            Err(OpenDiffError::NegativeValue {
                field: "odometer",
                value: -1
            })
        ));
    }

    #[test]
    fn failed_validation_on_update_preserves_existing_row() {
        let db = Database::open_in_memory().expect("open db");
        let v = sample_vehicle(&db);
        let sr = db
            .create_service_record(&NewServiceRecord {
                vehicle_id: v.id,
                date: "2026-04-01".to_owned(),
                odometer: 10_000,
                description: "Brake fluid flush".to_owned(),
                cost_cents: 12_000,
                category: None,
                notes: None,
                kind: ServiceKind::Service,
            })
            .expect("create sr");

        let err = db.update_service_record(
            sr.id,
            &UpdateServiceRecord {
                date: "invalid-date".to_owned(),
                odometer: 10_100,
                description: "Updated".to_owned(),
                cost_cents: 15_000,
                category: None,
                notes: None,
                kind: ServiceKind::Service,
            },
        );
        assert!(matches!(err, Err(OpenDiffError::InvalidDate { .. })));

        let persisted = db.get_service_record(sr.id).expect("get sr");
        assert_eq!(persisted, sr);

        let modification = db
            .create_modification(&NewModification {
                vehicle_id: v.id,
                part_name: "Roof Rack".to_owned(),
                brand: Some("Prinsu".to_owned()),
                category: "Exterior".to_owned(),
                install_date: "2026-04-02".to_owned(),
                install_odometer: None,
                cost_cents: 75_000,
                notes: None,
                maintenance_rule_id: None,
            })
            .expect("create modification");
        let mod_err = db.update_modification(
            modification.id,
            &UpdateModification {
                part_name: "Roof Rack".to_owned(),
                brand: Some("Prinsu".to_owned()),
                category: "Exterior".to_owned(),
                install_date: "2026-04-02".to_owned(),
                install_odometer: None,
                cost_cents: -10,
                notes: None,
                maintenance_rule_id: None,
            },
        );
        assert!(matches!(
            mod_err,
            Err(OpenDiffError::NegativeValue {
                field: "cost_cents",
                value: -10
            })
        ));
        assert_eq!(
            db.get_modification(modification.id).expect("get mod"),
            modification
        );
    }

    #[test]
    fn foreign_key_cascade_deletes_all_children() {
        let db = Database::open_in_memory().expect("open db");
        let v = sample_vehicle(&db);

        let sr = db
            .create_service_record(&NewServiceRecord {
                vehicle_id: v.id,
                date: "2026-01-01".to_owned(),
                odometer: 1000,
                description: "Inspection".to_owned(),
                cost_cents: 3500,
                category: None,
                notes: None,
                kind: ServiceKind::Service,
            })
            .expect("sr");
        let odom = db
            .create_odometer_entry(&NewOdometerEntry {
                vehicle_id: v.id,
                date: "2026-01-02".to_owned(),
                odometer: 1100,
                notes: None,
            })
            .expect("odom");
        let fuel = db
            .create_fuel_entry(&NewFuelEntry {
                vehicle_id: v.id,
                date: "2026-01-03".to_owned(),
                odometer: Some(1200),
                fuel_milliunits: 10_000,
                cost_cents: 3500,
                is_full_tank: true,
                missed_fill_up: false,
                notes: None,
            })
            .expect("fuel");
        let rule = db
            .create_maintenance_rule(&NewMaintenanceRule {
                vehicle_id: v.id,
                name: "Tire Rotation".to_owned(),
                interval_odometer: Some(7500),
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
            .expect("rule");
        let modification = db
            .create_modification(&NewModification {
                vehicle_id: v.id,
                part_name: "Cat-Back Exhaust".to_owned(),
                brand: Some("Nameless".to_owned()),
                category: "Exhaust".to_owned(),
                install_date: "2026-01-04".to_owned(),
                install_odometer: Some(1250),
                cost_cents: 89_500,
                notes: None,
                maintenance_rule_id: None,
            })
            .expect("modification");

        db.delete_vehicle(v.id).expect("delete vehicle");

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
    }

    #[test]
    fn modifications_ordering_filtering_and_build_cost_summary_rollups() {
        let db = Database::open_in_memory().expect("open db");
        let v = sample_vehicle(&db);

        let empty_summary = db.build_cost_summary(v.id).expect("empty summary");
        assert_eq!(
            empty_summary,
            BuildCostSummary {
                total_cost_cents: 0,
                mod_count: 0,
                by_category: vec![],
            }
        );

        let sway = db
            .create_modification(&NewModification {
                vehicle_id: v.id,
                part_name: "Rear Sway Bar".to_owned(),
                brand: Some("Whiteline".to_owned()),
                category: "Suspension".to_owned(),
                install_date: "2026-02-01".to_owned(),
                install_odometer: Some(41_000),
                cost_cents: 25_000,
                notes: None,
                maintenance_rule_id: None,
            })
            .expect("create sway bar");
        let intake = db
            .create_modification(&NewModification {
                vehicle_id: v.id,
                part_name: "Cold Air Intake".to_owned(),
                brand: Some("aFe".to_owned()),
                category: "Engine".to_owned(),
                install_date: "2026-03-10".to_owned(),
                install_odometer: Some(42_500),
                cost_cents: 35_000,
                notes: None,
                maintenance_rule_id: None,
            })
            .expect("create intake");
        let coilovers = db
            .create_modification(&NewModification {
                vehicle_id: v.id,
                part_name: "Lift Springs".to_owned(),
                brand: Some("RalliTEK".to_owned()),
                category: "Suspension".to_owned(),
                install_date: "2026-03-10".to_owned(),
                install_odometer: Some(42_500),
                cost_cents: 40_000,
                notes: Some("1.5 inch lift".to_owned()),
                maintenance_rule_id: None,
            })
            .expect("create lift springs");
        let badge = db
            .create_modification(&NewModification {
                vehicle_id: v.id,
                part_name: "Custom Grill Badge".to_owned(),
                brand: None,
                category: "Exterior".to_owned(),
                install_date: "2026-01-15".to_owned(),
                install_odometer: None,
                cost_cents: 0,
                notes: Some("3D printed".to_owned()),
                maintenance_rule_id: None,
            })
            .expect("create badge");

        // Ordered by install_date DESC, id DESC
        let all = db.list_modifications(v.id).expect("list all mods");
        assert_eq!(all, vec![coilovers.clone(), intake.clone(), sway, badge]);

        let suspension = db
            .list_modifications_by_category(v.id, "Suspension")
            .expect("filter by category");
        assert_eq!(suspension.len(), 2);
        assert_eq!(suspension[0].id, coilovers.id);

        let summary = db.build_cost_summary(v.id).expect("build cost summary");
        assert_eq!(summary.total_cost_cents, 100_000);
        assert_eq!(summary.mod_count, 4);
        assert_eq!(
            summary.by_category,
            vec![
                BuildCategoryCost {
                    category: "Suspension".to_owned(),
                    total_cost_cents: 65_000,
                    mod_count: 2,
                },
                BuildCategoryCost {
                    category: "Engine".to_owned(),
                    total_cost_cents: 35_000,
                    mod_count: 1,
                },
                BuildCategoryCost {
                    category: "Exterior".to_owned(),
                    total_cost_cents: 0,
                    mod_count: 1,
                },
            ]
        );

        assert!(matches!(
            db.build_cost_summary(9999),
            Err(OpenDiffError::NotFound {
                entity: "Vehicle",
                id: 9999
            })
        ));
    }

    #[test]
    fn maintenance_evaluation_and_fuel_economy_via_database() {
        let db = Database::open_in_memory().expect("open db");
        let v = sample_vehicle(&db);
        assert_eq!(db.current_odometer(v.id).expect("curr odom"), None);

        db.create_service_record(&NewServiceRecord {
            vehicle_id: v.id,
            date: "2026-01-01".to_owned(),
            odometer: 40_000,
            description: "Oil change".to_owned(),
            cost_cents: 8000,
            category: None,
            notes: None,
            kind: ServiceKind::Service,
        })
        .expect("sr");
        db.create_fuel_entry(&NewFuelEntry {
            vehicle_id: v.id,
            date: "2026-01-01".to_owned(),
            odometer: Some(40_000),
            fuel_milliunits: 12_000,
            cost_cents: 4200,
            is_full_tank: true,
            missed_fill_up: false,
            notes: None,
        })
        .expect("fuel 1");
        db.create_fuel_entry(&NewFuelEntry {
            vehicle_id: v.id,
            date: "2026-02-01".to_owned(),
            odometer: Some(40_300),
            fuel_milliunits: 10_000,
            cost_cents: 3600,
            is_full_tank: true,
            missed_fill_up: false,
            notes: None,
        })
        .expect("fuel 2");
        db.create_odometer_entry(&NewOdometerEntry {
            vehicle_id: v.id,
            date: "2026-03-01".to_owned(),
            odometer: 44_700,
            notes: None,
        })
        .expect("odom");

        assert_eq!(db.current_odometer(v.id).expect("curr odom"), Some(44_700));

        db.create_maintenance_rule(&NewMaintenanceRule {
            vehicle_id: v.id,
            name: "Oil Change".to_owned(),
            interval_odometer: Some(5000),
            interval_days: Some(180),
            last_completed_date: Some("2026-01-01".to_owned()),
            last_completed_odometer: Some(40_000),
            notes: None,
            notifications_enabled: true,
            countdown_display: CountdownDisplay::Both,
            calendar_interval_value: None,
            calendar_interval_unit: None,
            calendar_anchor_date: None,
            reminder_lead_days: None,
        })
        .expect("rule");

        let evals = db
            .evaluate_maintenance(v.id, "2026-03-01", None)
            .expect("eval");
        assert_eq!(evals.len(), 1);
        assert_eq!(evals[0].status, DueStatus::DueSoon);
        assert_eq!(evals[0].odometer_remaining, Some(300));

        let overdue_evals = db
            .evaluate_maintenance(v.id, "2026-03-01", Some(45_200))
            .expect("eval override");
        assert_eq!(overdue_evals[0].status, DueStatus::Overdue);
        assert_eq!(overdue_evals[0].odometer_remaining, Some(-200));

        let stats = db.fuel_economy_stats(v.id).expect("fuel stats");
        assert_eq!(stats.overall_economy_hundredths, Some(3000));
        assert_eq!(stats.segments.len(), 1);

        assert!(matches!(
            db.current_odometer(9999),
            Err(OpenDiffError::NotFound {
                entity: "Vehicle",
                id: 9999
            })
        ));
        assert!(matches!(
            db.fuel_economy_stats(9999),
            Err(OpenDiffError::NotFound {
                entity: "Vehicle",
                id: 9999
            })
        ));
    }

    #[test]
    fn import_lubelogger_csv_rejects_missing_vehicle() {
        let mut db = Database::open_in_memory().expect("open db");
        let csv = "Date,Odometer,Notes\n2026-03-01,1000,Test\n";
        let err = db
            .import_lubelogger_csv(9999, csv.as_bytes(), None)
            .expect_err("missing vehicle should fail");
        assert!(matches!(
            err,
            OpenDiffError::NotFound {
                entity: "Vehicle",
                id: 9999
            }
        ));
    }

    #[test]
    fn create_modification_with_rule_atomically_links_evaluates_and_unlinks_on_delete() {
        let db = Database::open_in_memory().expect("open db");
        let v = sample_vehicle(&db);

        // Linked rule with None service_type defaults to part_name and seeds install baseline.
        let (diff_mod, linked_rule) = db
            .create_modification_with_rule(
                NewModification {
                    vehicle_id: v.id,
                    part_name: "Rear LSD".to_owned(),
                    brand: Some("Cusco".to_owned()),
                    category: "Drivetrain".to_owned(),
                    install_date: "2026-01-15".to_owned(),
                    install_odometer: Some(40_000),
                    cost_cents: 120_000,
                    notes: Some("1.5-way".to_owned()),
                    maintenance_rule_id: None,
                },
                Some(NewLinkedMaintenanceRule {
                    service_type: None,
                    interval_miles: Some(15_000),
                    interval_months: Some(12),
                    notes: Some("75W-90 GL-5 gear oil".to_owned()),
                    countdown_display: CountdownDisplay::Miles,
                }),
            )
            .expect("create mod with rule");

        let rule = linked_rule.expect("rule should be created");
        assert_eq!(diff_mod.maintenance_rule_id, Some(rule.id));
        assert_eq!(rule.vehicle_id, v.id);
        assert_eq!(rule.name, "Rear LSD");
        assert_eq!(rule.interval_odometer, Some(15_000));
        assert_eq!(rule.interval_days, Some(360));
        assert_eq!(rule.last_completed_date.as_deref(), Some("2026-01-15"));
        assert_eq!(rule.last_completed_odometer, Some(40_000));
        assert_eq!(rule.notes.as_deref(), Some("75W-90 GL-5 gear oil"));
        assert!(rule.notifications_enabled);
        assert_eq!(rule.countdown_display, CountdownDisplay::Miles);

        // Evaluate maintenance against an odometer within DueSoon window (40,000 + 15,000 - 54,700 = 300).
        let evals = db
            .evaluate_maintenance(v.id, "2026-03-01", Some(54_700))
            .expect("evaluate linked rule");
        assert_eq!(evals.len(), 1);
        assert_eq!(evals[0].rule.id, rule.id);
        assert_eq!(evals[0].status, DueStatus::DueSoon);
        assert_eq!(evals[0].odometer_remaining, Some(300));

        // Explicit service_type overrides part_name, and None linked_rule inserts an unlinked mod.
        let (coilovers, coilover_rule) = db
            .create_modification_with_rule(
                NewModification {
                    vehicle_id: v.id,
                    part_name: "Coilover Kit".to_owned(),
                    brand: None,
                    category: "Suspension".to_owned(),
                    install_date: "2026-02-01".to_owned(),
                    install_odometer: Some(41_000),
                    cost_cents: 150_000,
                    notes: None,
                    maintenance_rule_id: None,
                },
                Some(NewLinkedMaintenanceRule {
                    service_type: Some("Damper Rebuild".to_owned()),
                    interval_miles: Some(30_000),
                    interval_months: None,
                    notes: None,
                    countdown_display: CountdownDisplay::Both,
                }),
            )
            .expect("create coilovers with custom service_type");
        assert_eq!(coilover_rule.expect("coilover rule").name, "Damper Rebuild");
        assert!(coilovers.maintenance_rule_id.is_some());

        let (badge, badge_rule) = db
            .create_modification_with_rule(
                NewModification {
                    vehicle_id: v.id,
                    part_name: "Shift Knob".to_owned(),
                    brand: None,
                    category: "Interior".to_owned(),
                    install_date: "2026-02-05".to_owned(),
                    install_odometer: None,
                    cost_cents: 8_500,
                    notes: None,
                    maintenance_rule_id: None,
                },
                None,
            )
            .expect("create unlinked mod");
        assert!(badge_rule.is_none());
        assert_eq!(badge.maintenance_rule_id, None);

        // Deleting a linked rule sets maintenance_rule_id = NULL without deleting the modification.
        db.delete_maintenance_rule(rule.id)
            .expect("delete linked rule");
        let after_delete = db.get_modification(diff_mod.id).expect("mod remains");
        assert_eq!(after_delete.maintenance_rule_id, None);
    }

    #[test]
    fn create_modification_with_rule_rolls_back_and_rejects_invalid_links() {
        let db = Database::open_in_memory().expect("open db");
        let v1 = sample_vehicle(&db);
        let v2 = db
            .create_vehicle(&NewVehicle {
                year: Some(1999),
                make: "Mazda".to_owned(),
                model: "MX-5".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: "coupe".to_owned(),
                color_hex: "#DC2626".to_owned(),
            })
            .expect("create v2");

        // Invalid linked rule leaves both tables untouched.
        let bad_rule = db.create_modification_with_rule(
            NewModification {
                vehicle_id: v1.id,
                part_name: "Oil Cooler".to_owned(),
                brand: None,
                category: "Engine".to_owned(),
                install_date: "2026-03-01".to_owned(),
                install_odometer: Some(42_000),
                cost_cents: 55_000,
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
        );
        assert!(matches!(
            bad_rule,
            Err(OpenDiffError::Validation {
                field: "interval_miles",
                ..
            })
        ));
        assert!(db.list_modifications(v1.id).expect("mods").is_empty());
        assert!(db.list_maintenance_rules(v1.id).expect("rules").is_empty());

        // Cross-vehicle maintenance_rule_id is rejected.
        let v2_rule = db
            .create_maintenance_rule(&NewMaintenanceRule {
                vehicle_id: v2.id,
                name: "Diff Service".to_owned(),
                interval_odometer: Some(30_000),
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
            .expect("create v2 rule");
        let cross_err = db.create_modification(&NewModification {
            vehicle_id: v1.id,
            part_name: "LSD".to_owned(),
            brand: None,
            category: "Drivetrain".to_owned(),
            install_date: "2026-03-01".to_owned(),
            install_odometer: None,
            cost_cents: 100_000,
            notes: None,
            maintenance_rule_id: Some(v2_rule.id),
        });
        assert!(matches!(
            cross_err,
            Err(OpenDiffError::Validation {
                field: "maintenance_rule_id",
                ..
            })
        ));

        // Ambiguous both maintenance_rule_id and linked_rule is rejected.
        let v1_rule = db
            .create_maintenance_rule(&NewMaintenanceRule {
                vehicle_id: v1.id,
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
            .expect("create v1 rule");
        let both_err = db.create_modification_with_rule(
            NewModification {
                vehicle_id: v1.id,
                part_name: "Intake".to_owned(),
                brand: None,
                category: "Engine".to_owned(),
                install_date: "2026-03-01".to_owned(),
                install_odometer: None,
                cost_cents: 30_000,
                notes: None,
                maintenance_rule_id: Some(v1_rule.id),
            },
            Some(NewLinkedMaintenanceRule {
                service_type: None,
                interval_miles: Some(15_000),
                interval_months: None,
                notes: None,
                countdown_display: CountdownDisplay::Both,
            }),
        );
        assert!(matches!(
            both_err,
            Err(OpenDiffError::Validation {
                field: "maintenance_rule_id",
                ..
            })
        ));
    }

    #[test]
    fn snapshots_match_individual_queries_and_handle_empty_or_missing_vehicles() {
        let db = Database::open_in_memory().expect("open db");
        let ref_date = "2026-04-01";

        let empty_bootstrap = db
            .app_bootstrap_snapshot_as_of(None, ref_date)
            .expect("empty bootstrap");
        assert!(empty_bootstrap.vehicles.is_empty());
        assert!(empty_bootstrap.active_snapshot.is_none());

        let missing_dashboard = db.vehicle_dashboard_snapshot_as_of(999, ref_date);
        assert!(matches!(
            missing_dashboard,
            Err(OpenDiffError::NotFound {
                entity: "Vehicle",
                id: 999
            })
        ));

        let v1 = sample_vehicle(&db);
        let v2 = db
            .create_vehicle(&NewVehicle {
                year: Some(2023),
                make: "Toyota".to_owned(),
                model: "GR86".to_owned(),
                license_plate: None,
                vin: None,
                notes: None,
                icon: "coupe".to_owned(),
                color_hex: "#DC2626".to_owned(),
            })
            .expect("create v2");

        db.create_service_record(&NewServiceRecord {
            vehicle_id: v2.id,
            date: "2026-02-01".to_owned(),
            odometer: 10_000,
            description: "Break-in Oil".to_owned(),
            cost_cents: 8_500,
            category: Some("Maintenance".to_owned()),
            notes: None,
            kind: ServiceKind::Service,
        })
        .expect("sr");
        db.create_fuel_entry(&NewFuelEntry {
            vehicle_id: v2.id,
            date: "2026-02-10".to_owned(),
            odometer: Some(10_200),
            fuel_milliunits: 10_000,
            cost_cents: 4_100,
            is_full_tank: true,
            missed_fill_up: false,
            notes: None,
        })
        .expect("fuel 1");
        db.create_fuel_entry(&NewFuelEntry {
            vehicle_id: v2.id,
            date: "2026-02-20".to_owned(),
            odometer: Some(10_500),
            fuel_milliunits: 10_000,
            cost_cents: 4_200,
            is_full_tank: true,
            missed_fill_up: false,
            notes: None,
        })
        .expect("fuel 2");
        db.create_odometer_entry(&NewOdometerEntry {
            vehicle_id: v2.id,
            date: "2026-03-10".to_owned(),
            odometer: 11_100,
            notes: None,
        })
        .expect("odom");
        db.create_maintenance_rule(&NewMaintenanceRule {
            vehicle_id: v2.id,
            name: "Oil Change".to_owned(),
            interval_odometer: Some(5000),
            interval_days: Some(180),
            last_completed_date: Some("2026-02-01".to_owned()),
            last_completed_odometer: Some(10_000),
            notes: None,
            notifications_enabled: true,
            countdown_display: CountdownDisplay::Days,
            calendar_interval_value: None,
            calendar_interval_unit: None,
            calendar_anchor_date: None,
            reminder_lead_days: None,
        })
        .expect("rule");
        db.create_modification(&NewModification {
            vehicle_id: v2.id,
            part_name: "Catback".to_owned(),
            brand: Some("HKS".to_owned()),
            category: "Exhaust".to_owned(),
            install_date: "2026-03-15".to_owned(),
            install_odometer: Some(11_250),
            cost_cents: 120_000,
            notes: None,
            maintenance_rule_id: None,
        })
        .expect("mod");

        let snap = db
            .vehicle_dashboard_snapshot_as_of(v2.id, ref_date)
            .expect("v2 snapshot");
        assert_eq!(snap.vehicle, v2);
        assert_eq!(snap.current_odometer, Some(11_250));
        assert_eq!(
            snap.current_odometer,
            db.current_odometer(v2.id).expect("curr odom")
        );
        assert_eq!(
            snap.maintenance_statuses,
            db.evaluate_maintenance(v2.id, ref_date, None)
                .expect("evals")
        );
        assert_eq!(
            snap.fuel_stats,
            db.fuel_economy_stats(v2.id).expect("fuel stats")
        );
        assert_eq!(
            snap.fuel_entries,
            db.list_fuel_entries(v2.id).expect("fuel entries")
        );
        assert_eq!(
            snap.service_records,
            db.list_service_records(v2.id).expect("service records")
        );
        assert_eq!(
            snap.odometer_entries,
            db.list_odometer_entries(v2.id).expect("odometer entries")
        );
        assert_eq!(
            snap.modifications,
            db.list_modifications(v2.id).expect("modifications")
        );
        assert_eq!(
            snap.build_cost_summary,
            db.build_cost_summary(v2.id).expect("build summary")
        );

        let bootstrap_v2 = db
            .app_bootstrap_snapshot_as_of(Some(v2.id), ref_date)
            .expect("bootstrap v2");
        assert_eq!(bootstrap_v2.vehicles, vec![v1.clone(), v2]);
        assert_eq!(bootstrap_v2.active_snapshot, Some(snap));

        // Missing requested ID falls back to the first vehicle
        let fallback_bootstrap = db
            .app_bootstrap_snapshot_as_of(Some(999_999), ref_date)
            .expect("fallback bootstrap");
        assert_eq!(
            fallback_bootstrap
                .active_snapshot
                .as_ref()
                .map(|s| &s.vehicle),
            Some(&v1)
        );
    }

    #[test]
    fn mileage_rules_auto_anchor_on_existing_or_subsequent_odometer() {
        let db = Database::open_in_memory().expect("open db");

        // (a) Vehicle already has an odometer before rules are created/updated:
        // rules created with last_completed_odometer = None auto-anchor to current_odometer.
        let v_anchored = sample_vehicle(&db);
        db.create_odometer_entry(&NewOdometerEntry {
            vehicle_id: v_anchored.id,
            date: "2026-01-10".to_owned(),
            odometer: 42_000,
            notes: Some("Initial odometer".to_owned()),
        })
        .expect("initial odometer");

        let created_with_odom = db
            .create_maintenance_rule(&NewMaintenanceRule {
                vehicle_id: v_anchored.id,
                name: "Engine Oil & Filter".to_owned(),
                interval_odometer: Some(5_000),
                interval_days: Some(180),
                last_completed_date: Some("2026-01-10".to_owned()),
                last_completed_odometer: None,
                notes: None,
                notifications_enabled: true,
                countdown_display: CountdownDisplay::Both,
                calendar_interval_value: None,
                calendar_interval_unit: None,
                calendar_anchor_date: None,
                reminder_lead_days: None,
            })
            .expect("rule with existing odom");
        assert_eq!(created_with_odom.last_completed_odometer, Some(42_000));

        let eval_initial = db
            .evaluate_maintenance(v_anchored.id, "2026-01-10", None)
            .expect("evaluate anchored");
        assert_eq!(eval_initial[0].odometer_remaining, Some(5_000));
        assert_eq!(eval_initial[0].due_odometer, Some(47_000));

        // Explicit update clearing last_completed_odometer also re-anchors to current_odometer.
        let updated_rule = db
            .update_maintenance_rule(
                created_with_odom.id,
                &UpdateMaintenanceRule {
                    name: created_with_odom.name.clone(),
                    interval_odometer: Some(7_500),
                    interval_days: Some(180),
                    last_completed_date: Some("2026-01-10".to_owned()),
                    last_completed_odometer: None,
                    notes: None,
                    notifications_enabled: true,
                    countdown_display: CountdownDisplay::Both,
                    calendar_interval_value: None,
                    calendar_interval_unit: None,
                    calendar_anchor_date: None,
                    reminder_lead_days: None,
                },
            )
            .expect("update rule");
        assert_eq!(updated_rule.last_completed_odometer, Some(42_000));

        // (b) Rule created BEFORE any odometer reading stays NULL until the first odometer reading,
        // anchors once to that first reading, and counts down accurately on subsequent readings.
        let v_deferred = sample_vehicle(&db);
        let unanchored_rule = db
            .create_maintenance_rule(&NewMaintenanceRule {
                vehicle_id: v_deferred.id,
                name: "Tire Rotation".to_owned(),
                interval_odometer: Some(6_000),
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
            .expect("rule before odometer");
        assert_eq!(unanchored_rule.last_completed_odometer, None);
        let eval_before = db
            .evaluate_maintenance(v_deferred.id, "2026-01-10", None)
            .expect("eval before odom");
        assert_eq!(eval_before[0].odometer_remaining, None);
        assert_eq!(eval_before[0].status, DueStatus::Unknown);

        // First odometer reading anchors last_completed_odometer = 10_000.
        db.create_odometer_entry(&NewOdometerEntry {
            vehicle_id: v_deferred.id,
            date: "2026-02-01".to_owned(),
            odometer: 10_000,
            notes: None,
        })
        .expect("first odometer");
        let eval_first = db
            .evaluate_maintenance(v_deferred.id, "2026-02-01", None)
            .expect("eval first odom");
        assert_eq!(eval_first[0].rule.last_completed_odometer, Some(10_000));
        assert_eq!(eval_first[0].due_odometer, Some(16_000));
        assert_eq!(eval_first[0].odometer_remaining, Some(6_000));
        assert_eq!(eval_first[0].status, DueStatus::Ok);

        // Second odometer reading leaves anchor at 10_000 and counts down remaining miles to 4_250.
        db.create_odometer_entry(&NewOdometerEntry {
            vehicle_id: v_deferred.id,
            date: "2026-03-01".to_owned(),
            odometer: 11_750,
            notes: None,
        })
        .expect("second odometer");
        let eval_second = db
            .evaluate_maintenance(v_deferred.id, "2026-03-01", None)
            .expect("eval second odom");
        assert_eq!(eval_second[0].rule.last_completed_odometer, Some(10_000));
        assert_eq!(eval_second[0].odometer_remaining, Some(4_250));
        assert_eq!(eval_second[0].status, DueStatus::Ok);

        // Also verify fuel entry with Some(odometer) anchors uninitialized mileage rules.
        let v_fuel = sample_vehicle(&db);
        let fuel_rule = db
            .create_maintenance_rule(&NewMaintenanceRule {
                vehicle_id: v_fuel.id,
                name: "Air Filter".to_owned(),
                interval_odometer: Some(15_000),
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
            .expect("fuel rule before odometer");
        assert_eq!(fuel_rule.last_completed_odometer, None);

        db.create_fuel_entry(&NewFuelEntry {
            vehicle_id: v_fuel.id,
            date: "2026-02-10".to_owned(),
            odometer: Some(30_000),
            fuel_milliunits: 12_000,
            cost_cents: 4_200,
            is_full_tank: true,
            missed_fill_up: false,
            notes: None,
        })
        .expect("odometer-bearing fuel entry");
        let eval_fuel = db
            .evaluate_maintenance(v_fuel.id, "2026-02-10", None)
            .expect("eval fuel rule");
        assert_eq!(eval_fuel[0].rule.last_completed_odometer, Some(30_000));
        assert_eq!(eval_fuel[0].odometer_remaining, Some(15_000));
    }
}
