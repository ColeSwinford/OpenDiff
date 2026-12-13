# OpenDiff

OpenDiff is an offline-first, open-source iOS vehicle maintenance, fuel economy, service/repair history, and modification build logbook powered by a shared Rust core and thin SwiftUI iOS client.

## Architecture

- **`crates/opendiff-core`**: Pure Rust domain models, integer-safe currency/odometer/date math, maintenance interval evaluation, LubeLogger CSV & JSON import/export, spatial fuel receipt OCR parsing, and SQLite persistence (`rusqlite` with `bundled`). See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md).
- **`crates/opendiff-cli`**: Local CLI test harness for inspecting workflows and LubeLogger imports on desktop.
- **`crates/opendiff-ffi`**: UniFFI proc-macro bridge compiling into `OpenDiffFFI.xcframework` for Apple platforms and shared library targets for Linux CI tests.
- **`ios/OpenDiffKit`**: Swift Package wrapping `OpenDiffFFI`, serializing SQLite/FFI work onto the `OpenDiffBackgroundWorker` actor, precomputing `PreparedVehicleState` presentation models off `@MainActor`, and providing pure-integer display formatters.
- **`ios/OpenDiff`**: Thin SwiftUI iOS client built with XcodeGen (`ios/OpenDiff/project.yml`).

### iCloud-Safe Single-File Storage

Every SQLite connection enforces `PRAGMA journal_mode = DELETE`, `PRAGMA synchronous = FULL`, and `PRAGMA foreign_keys = ON`—eliminating `-wal`/`-shm` sidecar files that corrupt under iOS iCloud Documents sync—paired with non-persistent read/cache tuning (`mmap_size = 33554432`, `temp_store = MEMORY`, `cache_size = -8000`).

## Performance & Benchmarks

OpenDiff pairs SQLite `prepare_cached` statement caching, composite `vehicle_id` indexes, and `[profile.release]` thin LTO with off-`@MainActor` `PreparedVehicleState` precomputation so 1,000-entry tabs prepare frame data in `291 µs` (`3.5%` of an `8.33 ms` 120Hz frame budget):

- **Swift 1,000-entry frame data prep (`ubuntu-latest` CI Run #12):** `13.61 ms` baseline → `0.291 ms` (`-97.9%`, `46.8×` speedup)
- **Rust LubeLogger CSV round-trip (1,625 records, Windows `--release`):** `37.587 ms` → `20.185 ms` (`-46.3%`)
- **Rust JSON backup export + restore (1,625 records, Windows `--release`):** `27.812 ms` → `13.056 ms` (`-53.1%`)

Full methodology, hardware/CI environments, binary size deltas, and reproduction commands are documented in [`docs/PERFORMANCE.md`](docs/PERFORMANCE.md).

## Verification

```bash
# Rust formatting, lints, workspace unit + integration tests, and release benchmarks
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
cargo test --release --test perf_bench -- --nocapture

# Swift package tests + XCTestCase.measure benchmarks (Linux / macOS)
cargo build -p opendiff-ffi
swift test --package-path ios/OpenDiffKit
```
