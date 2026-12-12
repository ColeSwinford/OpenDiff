# OpenDiff Product & UX Roadmap

This document tracks planned post-MVP enhancements after the core Rust engine, deterministic spatial OCR, and iOS CRUD/portability workflows are verified on hardware.

---

## Phase 1: Live Pump & Receipt Framing Toggle (`ReceiptScannerSheet`)

- **Goal:** Make pump and receipt camera scanning equally reliable for wide horizontal pump LCDs and tall vertical thermal paper receipts without sacrificing crop/framing noise isolation.
- **UI & Geometry:**
  - Add a compact segmented toggle (`Pump` / `Receipt`) above the scanner shutter controls.
  - **Pump mode:** Wide landscape framing rectangle tuned for pump total/gallons registers.
  - **Receipt mode:** Tall portrait framing rectangle tuned for vertical station receipts (date, station header, gallons, and post-tax total).
  - Bind both `LiveFramingGuideOverlay` and cropped still-capture bounds dynamically to the active mode.

---

## Phase 2: Dynamic On-Device Intelligence (Fuel OCR, Voice Dictation & Siri)

### 2A. Apple-Intelligence-Gated Fuel & Receipt OCR + Deterministic Rust Guardrail
- **Goal:** Combine multimodal on-device Apple Intelligence (`FoundationModels`) with zero binary bloat, while keeping the camera scanner strictly gated to Apple Intelligence-capable devices so unsupported hardware never sees a degraded scanning workflow.
- **Strict Capability Gating (`SmartFuelOcrSolver.isAppleIntelligenceAvailable`):**
  1. **Apple Intelligence Required for Camera Scanner (`FoundationModels`, 0 MB binary overhead):** Only render the **Scan Pump or Receipt** button in `FuelView` and present the active still-photo camera/OCR flow in `ReceiptScannerSheet` when `SystemLanguageModel.default.availability == .available` (iOS 27+ Apple Intelligence). Pass the cropped `CGImage` (`Attachment(image)`) plus `.accurate` `Vision` `OcrTextBlock` spatial lines into mode-specific `@Generable` schemas (`SmartPumpScanGenerable` / `SmartReceiptScanGenerable`).
  2. **Clean Unsupported-Device UX:** Devices without Apple Intelligence omit the camera scan action in entry forms and render a defensive `ContentUnavailableView` with a one-tap manual-entry dismissal if `ReceiptScannerSheet` is ever presented directly.
- **Deterministic Rust Spatial Solver & Integer Invariant Guardrail:** Keep `opendiff-core::ocr` (`parse_fuel_receipt_blocks`, `effective_unit_price_milliunits`, and cash-tendered vs. purchase-total integer reconciliation) as the cross-platform CLI/XCTest deterministic solver and math guardrail. Route all AI-extracted strings (`totalDollars`, `gallons`, and receipt `isoDate`/`stationName`—never odometer or raw `$/gal`) through `OpenDiffKit` float-free integer parsers, decimal-point recovery, and Rust cash-tender/total reconciliation before populating `ScannedFuelDraft`.

### 2B. Hands-Free Voice Dictation (`SpeechAnalyzer`) & Siri (`AppIntents`)
- **Natural-Language Event Parsing (`@Generable`):**
  - Define a discriminated `@Generable` `LoggedVehicleEvent` enum covering `.fuel`, `.service`, and `.modification` (`title`, `costDollars`, `gallons`, `odometer`, `brand`, `category`, `relativeDate`) so utterances like *"I just replaced my passenger front brake rotor for $100"* or *"Just bought 10 gallons of gas for $20"* pre-fill the appropriate editable entry sheet.
  - Fall back to deterministic Rust regex/token extraction when Apple Intelligence is unavailable.
- **In-App Quick-Log Microphone (`SpeechAnalyzer`):**
  - Add a quick-log mic button powered by `SpeechAnalyzer` and `DictationTranscriber` for low-latency on-device transcription directly into the structured draft sheet.
- **System-Wide Siri & Shortcuts (`AppIntents`):**
  - Implement `LogFuelIntent` and `LogMaintenanceIntent` (`AppIntent`), `VehicleEntity` (`AppEntity` + `EntityQuery`), and `AppShortcutsProvider` so entries can be logged hands-free via Siri, the Action Button, or CarPlay.

---

## Phase 3: Design-Award-Caliber Onboarding & Tactile Craft

- **Goal:** Deliver a tactile, precision-instrument feel worthy of an Apple Design Award without turning the interface into an over-decorated dashboard.
- **Liquid Glass Control Layer & Concentric Geometry:**
  - Keep Liquid Glass strictly in floating chrome (`TabView`, toolbars, floating scan/mic pills, and `GlassEffectContainer` with `.glassEffect(.regular.interactive())`) while keeping log cards, data tables, and charts crisp and high-contrast.
  - Enforce matched concentric corner radii (`ConcentricRectangle`) across sheets, cards, and scanner overlays.
- **Native Input Ergonomics (Keyboards & Date Pickers):**
  - Apply `.keyboardType(.decimalPad)` to all currency (`$`) and fuel volume (`gal`) fields, and `.keyboardType(.numberPad)` to all integer fields (odometer, interval miles, interval days, and model year).
  - Add a `@FocusState`-driven `ToolbarItemGroup(placement: .keyboard)` **Done** button on every form containing numeric keypads so focus can always be dismissed cleanly.
  - Replace all raw `YYYY-MM-DD` text inputs (across entry/edit forms, `ReceiptScannerSheet`, and `VoiceEntrySheet`) with native SwiftUI `DatePicker(..., displayedComponents: .date)` controls bridged strictly to `YYYY-MM-DD` strings via `Formatting`.
- **20-Second "Cold Start to First Win" Onboarding:**
  - **Screen 1 (Kinetic Welcome):** Subtle mechanical differential/gauge motion over a low-contrast `MeshGradient`, paired with one clear value proposition and a single primary CTA.
  - **Screen 2 (Zero-Friction Setup or Migration):** Add Year, Make, Model, and current odometer in three taps—or import an existing LubeLogger CSV bundle or OpenDiff JSON backup immediately so migrating users land directly in populated history.
  - **Smart Baseline Maintenance Seeding:** Offer one-tap baseline interval templates (Engine Oil & Filter, Brake Fluid, Gear/Differential Oil, Tire Rotation) anchored to the entered odometer so the **Maintenance** tab immediately shows live status rings.
  - **Contextual Permission Timing:** Surface `SiriTipView` only after the first vehicle is saved—never as a launch wall of dialogs.
- **Signature Tactile Details:**
  - Animate odometer rollups and stat counters with `.contentTransition(.numericText())` paired with `CoreHaptics` / `UIImpactFeedbackGenerator` detents on scanner auto-lock and interval resets.
  - Support interactive touch scrubbing (`chartXSelection`) with haptic ticks across `Swift Charts` MPG trendlines and build-category cost breakdowns.
  - Use `TipKit` popovers to surface power features (long-pressing `+` to dictate, exporting 4-file LubeLogger CSVs) only after a user logs their first real entry.

---

## Phase 4: App Store Positioning & Launch Ethos

- **Tagline:** *"Tracking your car has never been simpler."*
- **Broad-Appeal Hierarchy:**
  - Lead the App Store description, screenshots, and onboarding copy with clear, everyday driver benefits (effortless fill-up logging, maintenance reminders before things break, receipt/pump scanning, and clean PDF/CSV exports for resale records).
  - Place technical craftsmanship details at the bottom under a dedicated **`! nerd alert !`** section highlighting open-source transparency, the compiled Rust core, deterministic integer math, local-first SQLite storage, and zero telemetry/subscriptions.
