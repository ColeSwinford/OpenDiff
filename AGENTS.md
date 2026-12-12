# OpenDiff — Agent Instructions

## Project Overview
OpenDiff is an offline-first, open-source iOS vehicle maintenance and fuel logbook with a pure Rust core (`crates/opendiff-core`), a Windows CLI test harness (`crates/opendiff-cli`), a UniFFI bridge (`crates/opendiff-ffi`), and a thin SwiftUI iOS client (`ios/OpenDiff`).

## Hard Architectural Constraints
1. **iCloud-Safe SQLite Mode:** Every SQLite connection MUST immediately execute:
   - `PRAGMA journal_mode = DELETE;`
   - `PRAGMA synchronous = FULL;`
   - `PRAGMA foreign_keys = ON;`
   Never enable `WAL` mode (`-wal`/`-shm` sidecar files corrupt under iOS iCloud Documents sync).
2. **Strict Layer Separation:**
   - All SQL queries, schema migrations (`PRAGMA user_version`), CSV parsing, and maintenance interval math live in `opendiff-core`.
   - `opendiff-ffi` only exposes UniFFI types/functions wrapping `opendiff-core`.
   - `opendiff-cli` is used to test real workflows and LubeLogger imports locally on Windows.
3. **Data Types:** Store currency as integer `cost_cents: i64` (never floats), odometer readings as `i64`, and dates as ISO-8601 `YYYY-MM-DD` strings.
4. **Error Handling:** Use `thiserror` in `opendiff-core`; never `.unwrap()`, `.expect()`, or `panic!()` in library code outside `#[cfg(test)]` modules and `tests/`.
5. **No Git Commands:** Never execute `git commit`, `git push`, or any history-modifying Git commands; leave all Git operations to the user.
6. **Roadmap Scope Guard (`docs/ROADMAP.md`):** `docs/ROADMAP.md` tracks phased post-MVP features (scanner framing modes, on-device AI/voice/Siri, onboarding & Liquid Glass polish, and App Store positioning). Do not implement roadmap phases unless explicitly requested in the prompt.

## Testing Pyramid & Verification Standards
Every feature, query, migration, or parser change MUST include tests across both tiers:
1. **Unit Tests (`src/**`):** Fast in-memory tests (`Connection::open_in_memory()`) covering domain logic, interval calculations, validation failures (bad dates, negative costs/odometer), and `NotFound` errors.
2. **File-Backed Integration Tests (`crates/opendiff-core/tests/**`):** End-to-end data pipeline tests using `tempfile::tempdir()` against real `.sqlite` files on disk. Must verify `journal_mode == "delete"`, `synchronous == 2` (`FULL`), `foreign_keys == 1`, zero `-wal`/`-shm` sidecar files after writes, and migration idempotency.

## Mandatory Change Loop Protocol
Before concluding any implementation task, you MUST execute and pass all checks:
1. `cargo fmt --all -- --check` (run `cargo fmt --all` if needed)
2. `cargo clippy --workspace --all-targets -- -D warnings`
3. `cargo test --workspace`
4. Update `docs/PROGRESS.md` with what changed, current schema version, test count, and the next concrete task.
5. Append a concise ADR to `docs/DECISIONS.md` whenever a schema or structural choice is made.
