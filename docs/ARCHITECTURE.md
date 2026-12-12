# Architecture

## Crate Layout
- `crates/opendiff-core`: Pure Rust domain models, SQLite repository (`rusqlite` with `bundled`), migrations, LubeLogger CSV importer, and service interval calculations.
- `crates/opendiff-cli`: Local Windows binary for fast testing against a `dev.sqlite` database.
- `crates/opendiff-ffi`: UniFFI proc-macro wrapper compiled into an `.xcframework` for iOS via GitHub Actions.

## Persistence Strategy
- Single-file SQLite database stored in the app's local `Documents/` directory (Phase 1) and iOS iCloud Ubiquity Container (Phase 2).
- `journal_mode = DELETE` ensures atomic single-file writes compatible with iCloud file coordination.