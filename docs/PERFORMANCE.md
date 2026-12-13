# OpenDiff Performance & 120Hz UI Architecture

OpenDiff is engineered to keep database reads deterministic across iCloud-synced single-file SQLite databases while keeping SwiftUI `List` scrolling within an `8.33 ms` 120Hz ProMotion frame budget on large single-vehicle histories.

---

## Architecture Overview

### 1. Rust Core & SQLite Storage (`Cargo.toml`, `crates/opendiff-core`)

- **Release Codegen (`Cargo.toml`):** `[profile.release]` uses `opt-level = 3`, `lto = "thin"`, `codegen-units = 1`, and `strip = "symbols"` to maximize cross-crate inlining across `opendiff-core` and `opendiff-ffi` while shrinking release binary size.
- **iCloud-Safe + Tuned Pragmas (`crates/opendiff-core/src/db.rs`):** Every SQLite connection enforces iCloud Documents compatibility (`PRAGMA journal_mode = DELETE`, `PRAGMA synchronous = FULL`, `PRAGMA foreign_keys = ON`) paired with non-persistent performance pragmas (`PRAGMA mmap_size = 33554432`, `PRAGMA temp_store = MEMORY`, `PRAGMA cache_size = -8000`).
- **Single-Transaction Snapshot Reads:** `Database::app_bootstrap_snapshot_as_of` and `Database::vehicle_dashboard_snapshot_as_of` execute inside a single SQLite `TransactionBehavior::Deferred` read transaction so vehicles, logs, maintenance status evaluations, fuel economy segments, and build cost rollups are returned in one consistent pass.
- **Prepared Statement Caching (`prepare_cached`):** Hot queries in `db.rs` and per-row CSV/JSON duplicate checks and inserts in `import.rs` use `conn.prepare_cached(...)` / `tx.prepare_cached(...)` to avoid re-compiling SQL statements inside tight loops and snapshot refreshes.
- **Composite `vehicle_id` Indexes:** `Database::ensure_composite_indexes` creates idempotent indexes (`CREATE INDEX IF NOT EXISTS`) on `vehicle_id` + `date`, `odometer`, `install_date`, and `last_completed_odometer` across `service_records`, `odometer_entries`, `fuel_entries`, `modifications`, and `maintenance_rules`, verified via `EXPLAIN QUERY PLAN` (`hot_queries_use_composite_indexes_in_explain_query_plan`).

### 2. Swift Data Layer & 120Hz UI (`ios/OpenDiffKit`, `ios/OpenDiff`)

- **Off-`@MainActor` Presentation Pipeline (`OpenDiffBackgroundWorker` & `PreparedVehicleState`):**
  Every snapshot load, vehicle switch, CRUD mutation, and import computes `PreparedVehicleState` and `[PreparedGarageVehicleRow]` once on the `OpenDiffBackgroundWorker` `actor` before publishing to `@MainActor` (`OpenDiffStore`):
  - **Maintenance (`MaintenanceView`):** Pre-groups rules into `dueMaintenanceRows` (`.overdue` before `.dueSoon`) and `upcomingMaintenanceRows` (`.ok` / `.unknown`) with preformatted countdowns and status badges.
  - **Logs (`LogsView`):** Pre-sorts service/repair and odometer entries reverse-chronologically and pre-filters `serviceRows`, `serviceOnlyRows`, and `repairOnlyRows` with preformatted cost, odometer, date metadata, and SF Symbol names.
  - **Fuel (`FuelView`):** Pre-reverses `fuelSegmentRows` and precomputes all `fuelRows` display strings—including `Formatting.effectiveUnitPriceDisplay`—once per snapshot so rendering `List` rows never crosses UniFFI.
  - **Mods (`ModsView`):** Indexes maintenance evaluations in an $O(1)$ `[Int64: MaintenanceEvaluation]` dictionary (`evaluationsByRuleId`) instead of repeating $O(M \times R)$ linear scans, pre-groups `modRowsByCategory`, and stores $O(1)$ raw-record lookup maps for opening editor sheets.
- **Coalesced Bootstrap & Formatting:** Startup database bootstrap runs via a single `OpenDiffBackgroundWorker.openBootstrap` hop, external Darwin notification reloads are coalesced, notification rescheduling is deferred onto a `.utility`-priority task, views allocate zero `DateFormatter`/`NumberFormatter`/`ISO8601DateFormatter` instances, and `Formatting` caches the current Gregorian `Calendar`.
- **Flat 120Hz Scrolling Cells & Resource Cleanup:**
  - Scrolling `List` rows across `MaintenanceView`, `LogsView`, `FuelView`, `ModsView`, and `GarageView` use flat vector/capsule fills without `.shadow(...)`, `.blur(...)`, or `.glassEffect(...)` modifiers (Liquid Glass remains scoped to floating camera HUD overlays and system navigation/toolbar chrome).
  - `ReceiptScannerSheet` tears down `AVCaptureSession` inputs/outputs and releases captured image/OCR buffers immediately in `.onDisappear`.
  - iPhone orientation is locked to `UIInterfaceOrientationPortrait` (`ios/OpenDiff/project.yml` & `Info.plist`) while preserving all four orientations on `UISupportedInterfaceOrientations~ipad`.

---

## Benchmarks

### Rust & SQLite (`--release`, Windows)

- **Dataset:** Single file-backed vehicle with **1,000 fuel entries**, **500 service records**, **100 modifications**, and **25 maintenance rules**.
- **Environment:** Local Windows (`--release`, `crates/opendiff-core/tests/perf_bench.rs`).
- **Reproduction Commands:**

```pwsh
cargo build --release -p opendiff-ffi
cargo test --release --test perf_bench -- --nocapture
```

| Benchmark | Before | After | Change |
|---|---:|---:|---:|
| `target/release/opendiff_ffi.dll` | `3,281,920 B` (`3.13 MiB`) | `3,231,232 B` (`3.08 MiB`) | `-1.54%` |
| `1. snapshot_app_and_vehicle` | `2.931 ms` | `2.719 ms` | `-7.2%` |
| `2. evaluate_maintenance_25_rules` | `0.487 ms` | `0.387 ms` | `-20.5%` |
| `3. lubelogger_csv_roundtrip` | `37.587 ms` | `20.185 ms` | `-46.3%` |
| `4. json_backup_export_and_restore` | `27.812 ms` | `13.056 ms` | `-53.1%` |
| `5. spatial_ocr_100_iterations` | `4.084 ms` | `3.954 ms` | `-3.2%` |

### Swift 120Hz Frame Data Prep (`XCTestCase.measure`, Linux CI)

- **Dataset:** Single in-memory vehicle with **1,000 items** (**500 fuel entries**, **350 service/repair records**, **125 modifications**, and **25 maintenance rules**).
- **Environment:** GitHub Actions `ubuntu-latest` Run #12 (`ios/OpenDiffKit/Tests/OpenDiffKitTests/OpenDiffClientTests.swift`).
- **Reproduction Command:**

```bash
cargo build -p opendiff-ffi
swift test --package-path ios/OpenDiffKit
```

| Test (`XCTestCase.measure`) | Average Time | Notes |
|---|---:|---|
| `testMeasureBaselineThousandEntryFrameDataPrepPerformance` | `13.61 ms` (`0.014s`) | Exceeds `8.33 ms` 120Hz budget (`163%` of frame) due to per-render sorting/filtering, $O(M \times R)$ rule scans, and per-row FFI unit-price calls |
| `testMeasureOptimizedThousandEntryFrameDataPrepPerformance` | `0.291 ms` (`291 µs`) | `-97.9%` (`46.8×` speedup, `3.5%` of an `8.33 ms` 120Hz frame budget) reading precomputed `PreparedVehicleState` |
