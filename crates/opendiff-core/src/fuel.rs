use serde::{Deserialize, Serialize};

use crate::models::FuelEntry;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FuelSegment {
    pub start_date: String,
    pub end_date: String,
    pub start_odometer: i64,
    pub end_odometer: i64,
    pub distance: i64,
    pub fuel_milliunits: i64,
    pub cost_cents: i64,
    pub fill_count: usize,
    /// Fuel economy in hundredths of distance-units per fuel-unit
    /// (e.g., `2850` represents `28.50` MPG or km/L).
    pub economy_hundredths: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FuelEconomyStats {
    pub entry_count: usize,
    pub total_fuel_milliunits: i64,
    pub total_cost_cents: i64,
    pub tracked_distance: i64,
    pub tracked_fuel_milliunits: i64,
    /// Overall weighted fuel economy across valid full-tank-to-full-tank segments, in hundredths.
    pub overall_economy_hundredths: Option<i64>,
    pub segments: Vec<FuelSegment>,
}

/// Computes deterministic integer fuel economy in hundredths (`distance * 100_000 / fuel_milliunits`
/// with half-up rounding), returning `None` if distance or fuel is non-positive.
fn compute_economy_hundredths(distance: i64, fuel_milliunits: i64) -> Option<i64> {
    if distance <= 0 || fuel_milliunits <= 0 {
        return None;
    }
    let numerator = i128::from(distance).checked_mul(100_000)?;
    let denom = i128::from(fuel_milliunits);
    let rounded = (numerator + (denom / 2)) / denom;
    i64::try_from(rounded).ok()
}

/// Calculates per-segment and overall fuel economy across `FuelEntry` records.
///
/// Entries are sorted chronologically (`date`, `odometer`, `id` ascending). Partial fill-ups
/// (`is_full_tank == false`) accumulate fuel until the next full tank. Entries missing an
/// odometer reading still count toward total fuel and total spend, while `missed_fill_up == true`
/// or `odometer == None` breaks and resets any active MPG baseline chain.
pub fn calculate_fuel_economy(entries: &[FuelEntry]) -> FuelEconomyStats {
    if entries.is_empty() {
        return FuelEconomyStats {
            entry_count: 0,
            total_fuel_milliunits: 0,
            total_cost_cents: 0,
            tracked_distance: 0,
            tracked_fuel_milliunits: 0,
            overall_economy_hundredths: None,
            segments: Vec::new(),
        };
    }

    let mut ordered: Vec<&FuelEntry> = entries.iter().collect();
    ordered.sort_by(|a, b| {
        a.date
            .cmp(&b.date)
            .then_with(|| {
                a.odometer
                    .unwrap_or(i64::MAX)
                    .cmp(&b.odometer.unwrap_or(i64::MAX))
            })
            .then_with(|| a.id.cmp(&b.id))
    });

    let mut total_fuel_milliunits: i64 = 0;
    let mut total_cost_cents: i64 = 0;
    let mut tracked_distance: i64 = 0;
    let mut tracked_fuel_milliunits: i64 = 0;

    let mut baseline: Option<(i64, String)> = None;
    let mut pending_fuel: i64 = 0;
    let mut pending_cost: i64 = 0;
    let mut pending_count: usize = 0;
    let mut segments = Vec::new();

    for entry in ordered {
        total_fuel_milliunits += entry.fuel_milliunits;
        total_cost_cents += entry.cost_cents;

        let Some(entry_odom) = entry.odometer else {
            baseline = None;
            pending_fuel = 0;
            pending_cost = 0;
            pending_count = 0;
            continue;
        };

        if entry.missed_fill_up {
            pending_fuel = 0;
            pending_cost = 0;
            pending_count = 0;
            baseline = if entry.is_full_tank {
                Some((entry_odom, entry.date.clone()))
            } else {
                None
            };
            continue;
        }

        let Some((start_odom, start_date)) = baseline.as_ref() else {
            if entry.is_full_tank {
                baseline = Some((entry_odom, entry.date.clone()));
            }
            continue;
        };

        pending_fuel += entry.fuel_milliunits;
        pending_cost += entry.cost_cents;
        pending_count += 1;

        if entry.is_full_tank {
            let distance = entry_odom - *start_odom;
            let economy_hundredths = compute_economy_hundredths(distance, pending_fuel);
            if economy_hundredths.is_some() {
                tracked_distance += distance;
                tracked_fuel_milliunits += pending_fuel;
            }

            segments.push(FuelSegment {
                start_date: start_date.clone(),
                end_date: entry.date.clone(),
                start_odometer: *start_odom,
                end_odometer: entry_odom,
                distance,
                fuel_milliunits: pending_fuel,
                cost_cents: pending_cost,
                fill_count: pending_count,
                economy_hundredths,
            });

            baseline = Some((entry_odom, entry.date.clone()));
            pending_fuel = 0;
            pending_cost = 0;
            pending_count = 0;
        }
    }

    let overall_economy_hundredths =
        compute_economy_hundredths(tracked_distance, tracked_fuel_milliunits);

    FuelEconomyStats {
        entry_count: entries.len(),
        total_fuel_milliunits,
        total_cost_cents,
        tracked_distance,
        tracked_fuel_milliunits,
        overall_economy_hundredths,
        segments,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn make_entry(
        id: i64,
        date: &str,
        odometer: Option<i64>,
        fuel_milliunits: i64,
        cost_cents: i64,
        is_full_tank: bool,
        missed_fill_up: bool,
    ) -> FuelEntry {
        FuelEntry {
            id,
            vehicle_id: 1,
            date: date.to_owned(),
            odometer,
            fuel_milliunits,
            cost_cents,
            is_full_tank,
            missed_fill_up,
            notes: None,
        }
    }

    #[test]
    fn handles_empty_and_single_baseline_entry() {
        let empty = calculate_fuel_economy(&[]);
        assert_eq!(empty.entry_count, 0);
        assert_eq!(empty.overall_economy_hundredths, None);
        assert!(empty.segments.is_empty());

        let single = calculate_fuel_economy(&[make_entry(
            1,
            "2026-01-01",
            Some(10_000),
            12_000,
            4000,
            true,
            false,
        )]);
        assert_eq!(single.entry_count, 1);
        assert_eq!(single.total_fuel_milliunits, 12_000);
        assert_eq!(single.total_cost_cents, 4000);
        assert_eq!(single.overall_economy_hundredths, None);
        assert!(single.segments.is_empty());
    }

    #[test]
    fn accumulates_partial_fill_ups_until_next_full_tank() {
        // Deliberately pass entries out of chronological order to verify sorting.
        let entries = vec![
            make_entry(3, "2026-01-15", Some(10_400), 10_000, 3600, true, false),
            make_entry(1, "2026-01-01", Some(10_000), 11_000, 3900, true, false),
            make_entry(2, "2026-01-08", Some(10_150), 5_000, 1800, false, false),
        ];

        let stats = calculate_fuel_economy(&entries);
        assert_eq!(stats.segments.len(), 1);
        let seg = &stats.segments[0];
        assert_eq!(seg.start_odometer, 10_000);
        assert_eq!(seg.end_odometer, 10_400);
        assert_eq!(seg.distance, 400);
        assert_eq!(seg.fuel_milliunits, 15_000);
        assert_eq!(seg.cost_cents, 5400);
        assert_eq!(seg.fill_count, 2);
        // 400 / 15.000 = 26.6666... -> 2667 hundredths
        assert_eq!(seg.economy_hundredths, Some(2667));
        assert_eq!(stats.overall_economy_hundredths, Some(2667));
    }

    #[test]
    fn missed_fill_up_resets_baseline_chain_and_discards_pending_partials() {
        let entries = vec![
            make_entry(1, "2026-01-01", Some(10_000), 10_000, 3500, true, false),
            // Partial fill that gets orphaned by a subsequent missed_fill_up
            make_entry(2, "2026-01-05", Some(10_120), 4_000, 1400, false, false),
            // Missed fill-up resets chain and sets new full-tank baseline at 10_500
            make_entry(3, "2026-01-10", Some(10_500), 12_000, 4200, true, true),
            // Valid full tank after reset: 300 distance / 10.000 fuel = 30.00
            make_entry(4, "2026-01-17", Some(10_800), 10_000, 3500, true, false),
        ];

        let stats = calculate_fuel_economy(&entries);
        assert_eq!(stats.segments.len(), 1);
        assert_eq!(stats.segments[0].start_odometer, 10_500);
        assert_eq!(stats.segments[0].end_odometer, 10_800);
        assert_eq!(stats.segments[0].economy_hundredths, Some(3000));
        assert_eq!(stats.tracked_distance, 300);
        assert_eq!(stats.tracked_fuel_milliunits, 10_000);
        assert_eq!(stats.overall_economy_hundredths, Some(3000));
        // Total sums still reflect all logged entries
        assert_eq!(stats.total_fuel_milliunits, 36_000);
        assert_eq!(stats.total_cost_cents, 12_600);
    }

    #[test]
    fn missed_fill_up_on_partial_requires_new_full_tank_baseline() {
        let entries = vec![
            make_entry(1, "2026-01-01", Some(10_000), 10_000, 3500, true, false),
            make_entry(2, "2026-01-05", Some(10_200), 6_000, 2100, false, true),
            make_entry(3, "2026-01-10", Some(10_400), 8_000, 2800, true, false),
            make_entry(4, "2026-01-15", Some(10_700), 10_000, 3500, true, false),
        ];

        let stats = calculate_fuel_economy(&entries);
        assert_eq!(stats.segments.len(), 1);
        assert_eq!(stats.segments[0].start_odometer, 10_400);
        assert_eq!(stats.segments[0].end_odometer, 10_700);
        assert_eq!(stats.overall_economy_hundredths, Some(3000));
    }

    #[test]
    fn none_odometer_entries_count_totals_and_reset_mpg_segments() {
        let entries = vec![
            make_entry(1, "2026-01-01", Some(10_000), 11_000, 3800, true, false),
            // Entry logged from gas pump camera OCR without odometer breaks prior baseline:
            make_entry(2, "2026-01-08", None, 12_000, 4200, true, false),
            // New baseline + segment after gap (200 / 8.000 = 25.00 MPG):
            make_entry(3, "2026-01-15", Some(10_600), 10_000, 3500, true, false),
            make_entry(4, "2026-01-22", Some(10_800), 8_000, 2800, true, false),
        ];

        let stats = calculate_fuel_economy(&entries);
        assert_eq!(stats.entry_count, 4);
        assert_eq!(stats.total_fuel_milliunits, 41_000);
        assert_eq!(stats.total_cost_cents, 14_300);
        assert_eq!(stats.segments.len(), 1);
        assert_eq!(stats.segments[0].start_odometer, 10_600);
        assert_eq!(stats.segments[0].end_odometer, 10_800);
        assert_eq!(stats.segments[0].economy_hundredths, Some(2500));
        assert_eq!(stats.tracked_distance, 200);
        assert_eq!(stats.tracked_fuel_milliunits, 8_000);
        assert_eq!(stats.overall_economy_hundredths, Some(2500));
    }

    #[test]
    fn zero_distance_and_zero_fuel_segments_do_not_panic_or_skew_overall() {
        let entries = vec![
            make_entry(1, "2026-02-01", Some(20_000), 10_000, 3500, true, false),
            // Zero-distance top-off at same odometer
            make_entry(2, "2026-02-01", Some(20_000), 1_500, 525, true, false),
            // Zero-fuel full log edge case
            make_entry(3, "2026-02-05", Some(20_100), 0, 0, true, false),
            // Valid segment after zero-fuel entry: 20_100 -> 20_400 (300 / 10.000 = 30.00)
            make_entry(4, "2026-02-12", Some(20_400), 10_000, 3600, true, false),
        ];

        let stats = calculate_fuel_economy(&entries);
        assert_eq!(stats.segments.len(), 3);
        assert_eq!(stats.segments[0].distance, 0);
        assert_eq!(stats.segments[0].economy_hundredths, None);
        assert_eq!(stats.segments[1].fuel_milliunits, 0);
        assert_eq!(stats.segments[1].economy_hundredths, None);
        assert_eq!(stats.segments[2].economy_hundredths, Some(3000));
        assert_eq!(stats.overall_economy_hundredths, Some(3000));
    }
}
