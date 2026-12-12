use std::fs;
use std::path::PathBuf;

use opendiff_core::{
    OcrTextBlock, ParsedFuelReceipt, effective_unit_price_milliunits, parse_fuel_receipt_blocks,
};

fn fixtures_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests")
        .join("fixtures")
        .join("ocr")
}

fn load_fixture(filename: &str) -> Vec<OcrTextBlock> {
    let path = fixtures_dir().join(filename);
    let raw = fs::read_to_string(&path).expect("read ocr fixture");
    serde_json::from_str(&raw).expect("parse ocr fixture json")
}

#[test]
fn golden_ocr_fixture_directory_parses_all_json_snapshots_without_panics() {
    let dir = fixtures_dir();
    let mut json_files: Vec<PathBuf> = fs::read_dir(&dir)
        .expect("read fixtures/ocr directory")
        .filter_map(|entry| entry.ok().map(|e| e.path()))
        .filter(|path| path.extension().and_then(|e| e.to_str()) == Some("json"))
        .collect();
    json_files.sort();
    assert!(
        json_files.len() >= 8,
        "expected at least 8 golden OCR fixture JSON files"
    );

    for path in json_files {
        let raw = fs::read_to_string(&path).expect("read fixture");
        let blocks: Vec<OcrTextBlock> =
            serde_json::from_str(&raw).expect("deserialize OcrTextBlock fixture");
        assert!(!blocks.is_empty(), "fixture {:?} must not be empty", path);
        let parsed = parse_fuel_receipt_blocks(&blocks);
        assert!(
            parsed.total_cost_cents.is_some() || parsed.volume_milliunits.is_some(),
            "fixture {:?} yielded no fuel values: {:?}",
            path,
            parsed
        );
    }
}

#[test]
fn golden_pump_multigrade_ads_prefers_active_sale_and_matching_grade() {
    let blocks = load_fixture("pump_multigrade_ads.json");
    let parsed = parse_fuel_receipt_blocks(&blocks);
    assert_eq!(
        parsed,
        ParsedFuelReceipt {
            total_cost_cents: Some(4_872),
            volume_milliunits: Some(13_924),
            unit_price_milliunits: Some(3_499),
            odometer: None,
            date: None,
            math_consistent: Some(true),
        }
    );
    assert_eq!(effective_unit_price_milliunits(4_872, 13_924), Some(3_499));
}

#[test]
fn golden_receipt_post_tax_prefers_amount_charged_over_subtotal() {
    let blocks = load_fixture("receipt_post_tax.json");
    let parsed = parse_fuel_receipt_blocks(&blocks);
    assert_eq!(
        parsed,
        ParsedFuelReceipt {
            total_cost_cents: Some(4_874),
            volume_milliunits: Some(12_500),
            unit_price_milliunits: Some(3_587),
            odometer: Some(64_210),
            date: Some("2026-04-12".to_owned()),
            math_consistent: Some(true),
        }
    );
    assert_eq!(effective_unit_price_milliunits(4_874, 12_500), Some(3_899));
}

#[test]
fn golden_receipt_cash_tender_change_prefers_total_over_cash_tender() {
    let blocks = load_fixture("receipt_cash_tender_change.json");
    let parsed = parse_fuel_receipt_blocks(&blocks);
    assert_eq!(
        parsed,
        ParsedFuelReceipt {
            total_cost_cents: Some(1_975),
            volume_milliunits: Some(6_585),
            unit_price_milliunits: Some(2_999),
            odometer: None,
            date: Some("2026-05-18".to_owned()),
            math_consistent: Some(true),
        }
    );
    assert_eq!(effective_unit_price_milliunits(1_975, 6_585), Some(2_999));
}

#[test]
fn golden_pump_split_columns_merges_fragments_and_nine_tenths() {
    let blocks = load_fixture("pump_split_columns_nine_tenths.json");
    let parsed = parse_fuel_receipt_blocks(&blocks);
    assert_eq!(
        parsed,
        ParsedFuelReceipt {
            total_cost_cents: Some(5_240),
            volume_milliunits: Some(13_439),
            unit_price_milliunits: Some(3_899),
            odometer: None,
            date: None,
            math_consistent: Some(true),
        }
    );
    assert_eq!(effective_unit_price_milliunits(5_240, 13_439), Some(3_899));
}

#[test]
fn golden_pump_side_labeled_selects_matching_grade_within_tolerance() {
    let blocks = load_fixture("pump_side_labeled_matched_grade.json");
    let parsed = parse_fuel_receipt_blocks(&blocks);
    assert_eq!(
        parsed,
        ParsedFuelReceipt {
            total_cost_cents: Some(4_000),
            volume_milliunits: Some(10_529),
            unit_price_milliunits: Some(3_799),
            odometer: None,
            date: None,
            math_consistent: Some(true),
        }
    );
    assert_eq!(effective_unit_price_milliunits(4_000, 10_529), Some(3_799));
}

#[test]
fn golden_pump_bottom_labeled_without_ppg_leaves_unit_price_none() {
    let blocks = load_fixture("pump_bottom_labeled_no_ppg.json");
    let parsed = parse_fuel_receipt_blocks(&blocks);
    assert_eq!(
        parsed,
        ParsedFuelReceipt {
            total_cost_cents: Some(4_000),
            volume_milliunits: Some(23_683),
            unit_price_milliunits: None,
            odometer: None,
            date: None,
            math_consistent: None,
        }
    );
    assert_eq!(effective_unit_price_milliunits(4_000, 23_683), Some(1_689));
}

#[test]
fn golden_pump_side_labeled_with_unmatched_grades_uses_effective_price_in_ui() {
    let blocks = load_fixture("pump_side_labeled_unmatched_grades.json");
    let parsed = parse_fuel_receipt_blocks(&blocks);
    assert_eq!(
        parsed,
        ParsedFuelReceipt {
            total_cost_cents: Some(11_950),
            volume_milliunits: Some(24_098),
            unit_price_milliunits: None,
            odometer: None,
            date: None,
            math_consistent: None,
        }
    );
    assert_eq!(effective_unit_price_milliunits(11_950, 24_098), Some(4_959));
}

#[test]
fn golden_pump_bezel_dollar_stacked_without_ppg_extracts_total_and_gallons() {
    let blocks = load_fixture("pump_bezel_dollar_stacked_no_ppg.json");
    let parsed = parse_fuel_receipt_blocks(&blocks);
    assert_eq!(
        parsed,
        ParsedFuelReceipt {
            total_cost_cents: Some(4_000),
            volume_milliunits: Some(23_683),
            unit_price_milliunits: None,
            odometer: None,
            date: None,
            math_consistent: None,
        }
    );
    assert_eq!(effective_unit_price_milliunits(4_000, 23_683), Some(1_689));
}
