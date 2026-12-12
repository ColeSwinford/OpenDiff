use chrono::NaiveDate;

use crate::models::{OcrTextBlock, ParsedFuelReceipt};

const MATH_TOLERANCE_CENTS: i128 = 2;
const GRADE_MATCH_TOLERANCE_CENTS: i128 = 5;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum FieldRole {
    TotalCost,
    Volume,
    UnitPrice,
    CashTender,
    Change,
}

#[derive(Debug, Clone, Copy)]
struct DecimalCandidate {
    cents: i64,
    milliunits: i64,
    frac_digits: u8,
    has_dollar: bool,
    has_nine_tenths: bool,
    unit_hint: Option<FieldRole>,
}

#[derive(Debug, Clone, Copy)]
struct ScoredValue {
    value: i64,
    score: i32,
}

#[derive(Debug, Clone, Copy)]
struct UnlabeledCandidate {
    cents: i64,
    milliunits: i64,
    frac_digits: u8,
    has_dollar: bool,
    has_nine_tenths: bool,
}

#[derive(Debug, Clone, Copy)]
struct SpatialCandidate {
    row_idx: usize,
    cents: i64,
    milliunits: i64,
    frac_digits: u8,
    has_nine_tenths: bool,
    score: i32,
    is_subtotal: bool,
    is_post_tax_total: bool,
    is_grade_price: bool,
    is_explicit_price_label: bool,
}

#[derive(Debug, Clone)]
struct PreparedBlock {
    text: String,
    upper: String,
    x_min: i32,
    x_max: i32,
    y_min: i32,
    y_max: i32,
    y_center: i32,
    height: i32,
    confidence: i32,
}

#[derive(Debug, Clone)]
struct SpatialCell {
    row_idx: usize,
    block: PreparedBlock,
    row_upper: String,
    row_cell_count: usize,
    tokens: Vec<String>,
    decimals: Vec<(usize, DecimalCandidate)>,
    standalone_label: Option<(FieldRole, i32, bool)>,
    is_explicit_total_row: bool,
    paired_role: Option<(FieldRole, i32, bool)>,
    is_grade_cell: bool,
}

#[derive(Debug, Clone, Copy)]
struct DirectionalClaim {
    score: i32,
    role_score: i32,
    label_idx: usize,
    num_idx: usize,
    role: FieldRole,
    is_subtotal: bool,
    is_bare_dollar: bool,
}

/// Computes effective price per gallon in milliunits (`round((total_cost_cents * 10_000) / volume_milliunits)`)
/// using pure integer half-up rounding, or `None` if inputs are non-positive or overflow.
pub fn effective_unit_price_milliunits(
    total_cost_cents: i64,
    volume_milliunits: i64,
) -> Option<i64> {
    if total_cost_cents <= 0 || volume_milliunits <= 0 {
        return None;
    }
    let divisor = i128::from(volume_milliunits);
    let price = (i128::from(total_cost_cents) * 10_000 + divisor / 2) / divisor;
    i64::try_from(price).ok()
}

/// Parses raw OCR text from a gas pump LCD display or station thermal receipt
/// using deterministic integer-only string parsing (zero floats, zero panics).
pub fn parse_fuel_receipt(raw_text: &str) -> ParsedFuelReceipt {
    let lines: Vec<String> = raw_text
        .replace("\r\n", "\n")
        .lines()
        .map(preprocess_line)
        .filter(|l| !l.trim().is_empty())
        .collect();

    let date = extract_date(&lines);
    let odometer = extract_odometer(&lines);

    let mut best_total: Option<ScoredValue> = None;
    let mut total_candidates: Vec<(i64, i32, bool)> = Vec::new();
    let mut best_subtotal: Option<ScoredValue> = None;
    let mut best_tax: Option<ScoredValue> = None;
    let mut best_cash_tender: Option<ScoredValue> = None;
    let mut best_change: Option<ScoredValue> = None;
    let mut best_volume: Option<ScoredValue> = None;
    let mut best_price: Option<ScoredValue> = None;
    let mut unlabeled: Vec<UnlabeledCandidate> = Vec::new();
    let mut pending_role: Option<(FieldRole, i32, bool)> = None;

    for line in &lines {
        let upper = line.to_ascii_uppercase();
        if contains_ad_promo_keyword(&upper) {
            pending_role = None;
            continue;
        }
        let line_has_date_only_hint = line_is_primarily_date_or_metadata(&upper);

        // Try inline `qty @ price` or `qty x price` first since it explicitly links both operands.
        let mut line_handled_inline = false;
        if let Some((vol_cand, price_cand)) = extract_inline_qty_at_price(&upper) {
            record_best(&mut best_volume, vol_cand.milliunits, 98);
            record_best(
                &mut best_price,
                price_cand.milliunits,
                if price_cand.has_nine_tenths { 105 } else { 98 },
            );
            line_handled_inline = true;
            // Inline pre-tax line total gets lower priority so final post-tax TOTAL always wins.
            if let Some(total_cand) = extract_trailing_total_on_qty_price_line(&upper) {
                record_best(&mut best_total, total_cand.cents, 72);
                total_candidates.push((total_cand.cents, 72, false));
            }
            pending_role = None;
        }

        if line_handled_inline {
            continue;
        }

        let tokens: Vec<String> = split_ocr_tokens(&upper);
        let parsed_tokens = extract_line_decimals(&tokens, &upper);

        if parsed_tokens.is_empty() {
            pending_role = detect_standalone_label(&upper);
            continue;
        }

        // Capture explicit TAX line value separately for post-tax receipt reconciliation.
        if is_tax_line(&upper) && !contains_total_after_tax_keyword(&upper) {
            if let Some((_, tax_cand)) = parsed_tokens.last() {
                record_best(&mut best_tax, tax_cand.cents, 90);
            }
            pending_role = None;
            continue;
        }

        // Ignore numeric extraction on metadata/discount lines unless explicit total phrase overrides.
        if line_has_date_only_hint && !line_mentions_total_or_fuel(&upper) {
            pending_role = None;
            continue;
        }

        let mut assigned_any_role = false;
        for (tok_idx, cand) in &parsed_tokens {
            if let Some((role, score, is_subtotal)) =
                score_token_role(&tokens, *tok_idx, &upper, cand, pending_role)
            {
                assigned_any_role = true;
                match role {
                    FieldRole::TotalCost => {
                        if is_subtotal {
                            record_best(&mut best_subtotal, cand.cents, 90);
                        }
                        record_best(&mut best_total, cand.cents, score);
                        total_candidates.push((cand.cents, score, is_subtotal));
                    }
                    FieldRole::Volume => {
                        record_best(&mut best_volume, cand.milliunits, score);
                    }
                    FieldRole::UnitPrice => {
                        record_best(&mut best_price, cand.milliunits, score);
                    }
                    FieldRole::CashTender => {
                        record_best(&mut best_cash_tender, cand.cents, score);
                    }
                    FieldRole::Change => {
                        record_best(&mut best_change, cand.cents, score);
                    }
                }
            } else {
                unlabeled.push(UnlabeledCandidate {
                    cents: cand.cents,
                    milliunits: cand.milliunits,
                    frac_digits: cand.frac_digits,
                    has_dollar: cand.has_dollar,
                    has_nine_tenths: cand.has_nine_tenths,
                });
            }
        }

        if assigned_any_role || !parsed_tokens.is_empty() {
            pending_role = None;
        }
    }

    let mut total_cost_cents = best_total.map(|s| s.value);
    let mut volume_milliunits = best_volume.map(|s| s.value);
    let mut unit_price_milliunits = best_price.map(|s| s.value);

    resolve_unlabeled_candidates(
        &unlabeled,
        &mut total_cost_cents,
        &mut volume_milliunits,
        &mut unit_price_milliunits,
    );

    reconcile_cash_tender_and_change(
        &total_candidates,
        best_cash_tender.map(|s| s.value),
        best_change.map(|s| s.value),
        &mut total_cost_cents,
    );

    let extracted_count = usize::from(total_cost_cents.is_some())
        + usize::from(volume_milliunits.is_some())
        + usize::from(unit_price_milliunits.is_some());

    let math_consistent = if extracted_count == 3 {
        if let (Some(total), Some(vol), Some(price)) =
            (total_cost_cents, volume_milliunits, unit_price_milliunits)
        {
            let consistent = reconcile_math_consistency(
                vol,
                price,
                total,
                best_subtotal.map(|s| s.value),
                best_tax.map(|s| s.value),
            );
            if consistent {
                Some(true)
            } else if let Some((repaired_total, repaired_vol)) =
                try_repair_seven_segment_single_digit(total, vol, price)
            {
                total_cost_cents = Some(repaired_total);
                volume_milliunits = Some(repaired_vol);
                Some(true)
            } else {
                Some(false)
            }
        } else {
            None
        }
    } else {
        infer_missing_field(
            &mut total_cost_cents,
            &mut volume_milliunits,
            &mut unit_price_milliunits,
        );
        None
    };

    ParsedFuelReceipt {
        total_cost_cents,
        volume_milliunits,
        unit_price_milliunits,
        odometer,
        date,
        math_consistent,
    }
}

/// Parses bounding-box-annotated Vision OCR blocks using spatial prominence (`height_milli`,
/// `y_milli`), 4-direction label-to-number pairing, dual-register LCD stacking, and pump integer
/// arithmetic verification so primary active sale digits beat smaller grade-selector buttons and
/// surrounding ad promos.
/// Deserializes a JSON array of [`OcrTextBlock`]s (matching the iOS debug layout export)
/// and parses it with [`parse_fuel_receipt_blocks`].
pub fn parse_fuel_receipt_blocks_json(raw_json: &str) -> crate::Result<ParsedFuelReceipt> {
    let blocks: Vec<OcrTextBlock> = serde_json::from_str(raw_json)?;
    Ok(parse_fuel_receipt_blocks(&blocks))
}

pub fn parse_fuel_receipt_blocks(blocks: &[OcrTextBlock]) -> ParsedFuelReceipt {
    let mut prepared = prepare_spatial_blocks(blocks);
    if prepared.is_empty() {
        return ParsedFuelReceipt {
            total_cost_cents: None,
            volume_milliunits: None,
            unit_price_milliunits: None,
            odometer: None,
            date: None,
            math_consistent: None,
        };
    }

    let max_height = prepared.iter().map(|b| b.height).max().unwrap_or(1).max(1);

    let rows = cluster_blocks_into_rows(&mut prepared);
    let row_strings: Vec<String> = rows
        .iter()
        .map(|row| {
            row.iter()
                .map(|b| b.text.as_str())
                .collect::<Vec<&str>>()
                .join(" ")
        })
        .map(|line| preprocess_line(&line))
        .filter(|l| !l.trim().is_empty())
        .collect();

    let date = extract_date(&row_strings);
    let odometer = extract_odometer(&row_strings);

    let mut total_cands: Vec<SpatialCandidate> = Vec::new();
    let mut volume_cands: Vec<SpatialCandidate> = Vec::new();
    let mut price_cands: Vec<SpatialCandidate> = Vec::new();
    let mut best_subtotal: Option<ScoredValue> = None;
    let mut best_tax: Option<ScoredValue> = None;
    let mut best_cash_tender: Option<ScoredValue> = None;
    let mut best_change: Option<ScoredValue> = None;
    let mut cells: Vec<SpatialCell> = Vec::new();

    for (row_idx, row) in rows.iter().enumerate() {
        let joined_row = preprocess_line(
            &row.iter()
                .map(|b| b.text.as_str())
                .collect::<Vec<&str>>()
                .join(" "),
        );
        let row_upper = joined_row.to_ascii_uppercase();
        if row_upper.trim().is_empty() {
            continue;
        }

        if contains_ad_promo_keyword(&row_upper) {
            continue;
        }

        let row_tokens = split_ocr_tokens(&row_upper);
        let row_decimals = extract_line_decimals(&row_tokens, &row_upper);

        if is_tax_line(&row_upper) && !contains_total_after_tax_keyword(&row_upper) {
            if let Some((_, tax_cand)) = row_decimals.last() {
                record_best(&mut best_tax, tax_cand.cents, 95);
            }
            continue;
        }

        // Inline `qty @ price [$total]` on a reconstructed spatial row.
        if !row_decimals.is_empty()
            && let Some((vol_cand, price_cand)) = extract_inline_qty_at_price(&row_upper)
        {
            let max_row_h = row.iter().map(|b| b.height).max().unwrap_or(max_height);
            let max_row_conf = row.iter().map(|b| b.confidence).max().unwrap_or(500);
            let avg_y = row.iter().map(|b| b.y_center).sum::<i32>()
                / i32::try_from(row.len()).unwrap_or(1).max(1);
            let spatial_bonus = compute_spatial_bonus(max_row_h, max_height, avg_y, max_row_conf);

            volume_cands.push(SpatialCandidate {
                row_idx,
                cents: vol_cand.cents,
                milliunits: vol_cand.milliunits,
                frac_digits: vol_cand.frac_digits,
                has_nine_tenths: vol_cand.has_nine_tenths,
                score: 98 + spatial_bonus,
                is_subtotal: false,
                is_post_tax_total: false,
                is_grade_price: false,
                is_explicit_price_label: false,
            });
            price_cands.push(SpatialCandidate {
                row_idx,
                cents: price_cand.cents,
                milliunits: price_cand.milliunits,
                frac_digits: price_cand.frac_digits,
                has_nine_tenths: price_cand.has_nine_tenths,
                score: (if price_cand.has_nine_tenths { 105 } else { 98 }) + spatial_bonus,
                is_subtotal: false,
                is_post_tax_total: false,
                is_grade_price: false,
                is_explicit_price_label: true,
            });
            if let Some(total_cand) = extract_trailing_total_on_qty_price_line(&row_upper) {
                total_cands.push(SpatialCandidate {
                    row_idx,
                    cents: total_cand.cents,
                    milliunits: total_cand.milliunits,
                    frac_digits: total_cand.frac_digits,
                    has_nine_tenths: total_cand.has_nine_tenths,
                    score: 72 + spatial_bonus / 2,
                    is_subtotal: false,
                    is_post_tax_total: false,
                    is_grade_price: false,
                    is_explicit_price_label: false,
                });
            }
            continue;
        }

        // Ignore metadata rows without explicit fuel/total context.
        if !row_decimals.is_empty()
            && line_is_primarily_date_or_metadata(&row_upper)
            && !line_mentions_total_or_fuel(&row_upper)
        {
            continue;
        }

        let merged_cells = merge_row_blocks(row);
        let row_cell_count = merged_cells.len();
        let is_explicit_total_row =
            contains_strong_total_keyword(&row_upper) || row_upper.contains("SUBTOTAL");

        for cell in merged_cells {
            if contains_ad_promo_keyword(&cell.upper) {
                continue;
            }
            let tokens = split_ocr_tokens(&cell.upper);
            let decimals = extract_line_decimals(&tokens, &cell.upper);
            let standalone_label = if decimals.is_empty() {
                detect_standalone_label(&cell.upper)
            } else {
                None
            };
            let above_context = find_above_column_context(&rows, row_idx, &cell);
            let is_grade_cell = !decimals.is_empty()
                && !is_explicit_total_row
                && (is_grade_selector_context(&cell.upper)
                    || above_context
                        .as_deref()
                        .is_some_and(is_grade_selector_context));

            cells.push(SpatialCell {
                row_idx,
                block: cell,
                row_upper: row_upper.clone(),
                row_cell_count,
                tokens,
                decimals,
                standalone_label,
                is_explicit_total_row,
                paired_role: None,
                is_grade_cell,
            });
        }
    }

    // Step 1: 4-direction label pairing (left, right, below, above).
    assign_4dir_labels(&mut cells);

    // Step 2: Detect unlabeled multi-grade price rows (e.g., 3.799 / 4.099 / 4.299 or 4.899 / 5.099 / 5.259)
    // so competing grade buttons never masquerade as fuel volume.
    mark_unlabeled_grade_rows(&mut cells, max_height);

    // Step 3: Emit numeric candidates from all cells.
    for cell in &cells {
        if cell.decimals.is_empty() {
            continue;
        }
        let spatial_bonus = compute_spatial_bonus(
            cell.block.height,
            max_height,
            cell.block.y_center,
            cell.block.confidence,
        );

        if cell.is_grade_cell {
            for (_, cand) in &cell.decimals {
                if cand.frac_digits >= 3 || cand.has_nine_tenths || cand.has_dollar {
                    let base = if cand.has_nine_tenths { 72 } else { 62 };
                    price_cands.push(SpatialCandidate {
                        row_idx: cell.row_idx,
                        cents: cand.cents,
                        milliunits: cand.milliunits,
                        frac_digits: cand.frac_digits,
                        has_nine_tenths: cand.has_nine_tenths,
                        score: base + spatial_bonus / 2,
                        is_subtotal: false,
                        is_post_tax_total: false,
                        is_grade_price: true,
                        is_explicit_price_label: false,
                    });
                }
            }
            continue;
        }

        let context_upper = if cell.row_cell_count <= 2 && cell.paired_role.is_none() {
            &cell.row_upper
        } else {
            &cell.block.upper
        };

        for (tok_idx, cand) in &cell.decimals {
            if let Some((role, role_score, is_subtotal)) = score_token_role(
                &cell.tokens,
                *tok_idx,
                context_upper,
                cand,
                cell.paired_role,
            ) {
                let is_post_tax = !is_subtotal
                    && role == FieldRole::TotalCost
                    && (contains_strong_total_keyword(context_upper)
                        || contains_total_keyword(context_upper)
                        || cell.paired_role.is_some_and(|(r, s, sub)| {
                            r == FieldRole::TotalCost && !sub && s >= 95
                        }));
                let is_explicit_price_label = role == FieldRole::UnitPrice
                    && (cand.has_nine_tenths
                        || cand.unit_hint == Some(FieldRole::UnitPrice)
                        || contains_strong_price_keyword(context_upper)
                        || cell
                            .paired_role
                            .is_some_and(|(r, _, _)| r == FieldRole::UnitPrice));
                let total_score = role_score + spatial_bonus;
                match role {
                    FieldRole::TotalCost => {
                        if is_subtotal {
                            record_best(&mut best_subtotal, cand.cents, total_score);
                        }
                        total_cands.push(SpatialCandidate {
                            row_idx: cell.row_idx,
                            cents: cand.cents,
                            milliunits: cand.milliunits,
                            frac_digits: cand.frac_digits,
                            has_nine_tenths: cand.has_nine_tenths,
                            score: total_score,
                            is_subtotal,
                            is_post_tax_total: is_post_tax,
                            is_grade_price: false,
                            is_explicit_price_label: false,
                        });
                    }
                    FieldRole::Volume => {
                        volume_cands.push(SpatialCandidate {
                            row_idx: cell.row_idx,
                            cents: cand.cents,
                            milliunits: cand.milliunits,
                            frac_digits: cand.frac_digits,
                            has_nine_tenths: cand.has_nine_tenths,
                            score: total_score,
                            is_subtotal: false,
                            is_post_tax_total: false,
                            is_grade_price: false,
                            is_explicit_price_label: false,
                        });
                    }
                    FieldRole::UnitPrice => {
                        price_cands.push(SpatialCandidate {
                            row_idx: cell.row_idx,
                            cents: cand.cents,
                            milliunits: cand.milliunits,
                            frac_digits: cand.frac_digits,
                            has_nine_tenths: cand.has_nine_tenths,
                            score: total_score,
                            is_subtotal: false,
                            is_post_tax_total: false,
                            is_grade_price: false,
                            is_explicit_price_label,
                        });
                    }
                    FieldRole::CashTender => {
                        record_best(&mut best_cash_tender, cand.cents, total_score);
                    }
                    FieldRole::Change => {
                        record_best(&mut best_change, cand.cents, total_score);
                    }
                }
            } else {
                let row_has_change = !contains_strong_total_keyword(&cell.row_upper)
                    && !contains_total_keyword(&cell.row_upper)
                    && contains_change_keyword(&cell.row_upper);
                let row_has_tender = !contains_strong_total_keyword(&cell.row_upper)
                    && !contains_total_keyword(&cell.row_upper)
                    && contains_cash_tender_keyword(&cell.row_upper);

                if row_has_change
                    && !cand.has_nine_tenths
                    && (cand.frac_digits == 2 || cand.has_dollar)
                {
                    record_best(&mut best_change, cand.cents, 90 + spatial_bonus);
                    continue;
                }
                if row_has_tender
                    && !cand.has_nine_tenths
                    && (cand.frac_digits == 2 || cand.has_dollar)
                {
                    record_best(&mut best_cash_tender, cand.cents, 90 + spatial_bonus);
                    continue;
                }

                // Prominent unlabeled LCD numbers.
                if !cand.has_nine_tenths && (cand.frac_digits == 2 || cand.has_dollar) {
                    let base = 42 + i32::from(cand.has_dollar) * 14;
                    total_cands.push(SpatialCandidate {
                        row_idx: cell.row_idx,
                        cents: cand.cents,
                        milliunits: cand.milliunits,
                        frac_digits: cand.frac_digits,
                        has_nine_tenths: cand.has_nine_tenths,
                        score: base + spatial_bonus,
                        is_subtotal: false,
                        is_post_tax_total: false,
                        is_grade_price: false,
                        is_explicit_price_label: false,
                    });
                }
                if cand.frac_digits >= 3 {
                    let looks_like_price =
                        cand.has_nine_tenths || (cand.has_dollar && cand.milliunits < 15_000);
                    if !looks_like_price {
                        volume_cands.push(SpatialCandidate {
                            row_idx: cell.row_idx,
                            cents: cand.cents,
                            milliunits: cand.milliunits,
                            frac_digits: cand.frac_digits,
                            has_nine_tenths: cand.has_nine_tenths,
                            score: 45 + spatial_bonus,
                            is_subtotal: false,
                            is_post_tax_total: false,
                            is_grade_price: false,
                            is_explicit_price_label: false,
                        });
                    }
                    price_cands.push(SpatialCandidate {
                        row_idx: cell.row_idx,
                        cents: cand.cents,
                        milliunits: cand.milliunits,
                        frac_digits: cand.frac_digits,
                        has_nine_tenths: cand.has_nine_tenths,
                        score: (if cand.has_nine_tenths { 78 } else { 40 })
                            + i32::from(cand.has_dollar) * 8
                            + spatial_bonus / 2,
                        is_subtotal: false,
                        is_post_tax_total: false,
                        is_grade_price: false,
                        is_explicit_price_label: false,
                    });
                }
            }
        }
    }

    // Step 4: Dual-register LCD heuristic for stacked prominent Currency ($1.00-$999.99)
    // above Volume (0.500-150.000) when implied $/gal is within $1.00-$12.00/gal.
    apply_dual_register_lcd_heuristic(&cells, max_height, &mut total_cands, &mut volume_cands);

    solve_spatial_candidates(
        &total_cands,
        &volume_cands,
        &price_cands,
        best_subtotal.map(|s| s.value),
        best_tax.map(|s| s.value),
        best_cash_tender.map(|s| s.value),
        best_change.map(|s| s.value),
        odometer,
        date,
    )
}

fn reconcile_cash_tender_and_change(
    total_candidates: &[(i64, i32, bool)],
    cash_cents: Option<i64>,
    change_cents: Option<i64>,
    total_cost_cents: &mut Option<i64>,
) {
    let (Some(cash), Some(change)) = (cash_cents, change_cents) else {
        return;
    };
    if cash <= change {
        return;
    }
    let expected_total = cash - change;
    if expected_total <= 0 {
        return;
    }

    if total_cost_cents.is_none()
        || *total_cost_cents == Some(cash)
        || total_candidates
            .iter()
            .any(|&(cents, _, is_subtotal)| !is_subtotal && cents == expected_total)
    {
        *total_cost_cents = Some(expected_total);
    }
}

fn assign_4dir_labels(cells: &mut [SpatialCell]) {
    let mut claims: Vec<DirectionalClaim> = Vec::new();

    for (label_idx, label_cell) in cells.iter().enumerate() {
        let Some((role, role_score, is_subtotal)) = label_cell.standalone_label else {
            continue;
        };
        let is_bare_dollar = label_cell.block.upper.trim() == "$";

        for (num_idx, num_cell) in cells.iter().enumerate() {
            if label_idx == num_idx || num_cell.decimals.is_empty() || num_cell.is_grade_cell {
                continue;
            }
            let Some(best_format_bonus) = num_cell
                .decimals
                .iter()
                .filter_map(|(_, cand)| pairing_format_bonus(role, cand))
                .max()
            else {
                continue;
            };

            let lb = &label_cell.block;
            let nb = &num_cell.block;
            let max_h = lb.height.max(nb.height).max(1);
            let v_overlap = (lb.y_max.min(nb.y_max) - lb.y_min.max(nb.y_min)).max(0);
            let same_band =
                v_overlap > 0 || (lb.y_center - nb.y_center).abs() <= max_h * 3 / 5 + 25;

            let label_cx = (lb.x_min + lb.x_max) / 2;
            let num_cx = (nb.x_min + nb.x_max) / 2;
            let label_w = (lb.x_max - lb.x_min).max(1);
            let h_overlap = (lb.x_max.min(nb.x_max) - lb.x_min.max(nb.x_min)).max(0);
            let padded_overlap = (lb.x_max.min(nb.x_max + 80) - lb.x_min.max(nb.x_min - 80)).max(0);
            let same_col = h_overlap > 0
                || (label_cx - num_cx).abs() <= 140
                || padded_overlap * 100 >= label_w * 55;

            let max_gap_left = if is_bare_dollar { 380 } else { 650 };
            let max_gap_right = if is_bare_dollar { 90 } else { 650 };
            let max_gap_v = if is_bare_dollar { 90 } else { 220 };

            let mut dir_score: Option<i32> = None;

            // Direction 1: Label LEFT of number.
            if same_band && lb.x_max <= nb.x_min + 25 {
                let dx = (nb.x_min - lb.x_max).max(0);
                if dx <= max_gap_left && !has_intervening_horizontal(cells, label_idx, num_idx) {
                    dir_score = Some(35 + (v_overlap / 12) - dx / 20);
                }
            }

            // Direction 2: Label RIGHT of number.
            if dir_score.is_none() && same_band && lb.x_min >= nb.x_max - 25 {
                let dx = (lb.x_min - nb.x_max).max(0);
                if dx <= max_gap_right && !has_intervening_horizontal(cells, num_idx, label_idx) {
                    dir_score = Some(33 + (v_overlap / 12) - dx / 20);
                }
            }

            // Direction 3: Label DIRECTLY BELOW number (`label.y_center < num.y_center`).
            if dir_score.is_none() && same_col && lb.y_center < nb.y_center && nb.y_min >= lb.y_min
            {
                let dy = (nb.y_min - lb.y_max).max(0);
                if dy <= max_gap_v && !has_intervening_vertical(cells, label_idx, num_idx) {
                    dir_score = Some(26 + (h_overlap / 12) - dy / 10);
                }
            }

            // Direction 4: Label DIRECTLY ABOVE number (`label.y_center > num.y_center`).
            if dir_score.is_none() && same_col && lb.y_center > nb.y_center && lb.y_max >= nb.y_max
            {
                let dy = (lb.y_min - nb.y_max).max(0);
                if dy <= max_gap_v && !has_intervening_vertical(cells, num_idx, label_idx) {
                    dir_score = Some(28 + (h_overlap / 12) - dy / 10);
                }
            }

            if let Some(d_score) = dir_score {
                claims.push(DirectionalClaim {
                    score: d_score + best_format_bonus,
                    role_score,
                    label_idx,
                    num_idx,
                    role,
                    is_subtotal,
                    is_bare_dollar,
                });
            }
        }
    }

    claims.sort_by(|a, b| {
        a.is_bare_dollar
            .cmp(&b.is_bare_dollar)
            .then_with(|| b.score.cmp(&a.score))
            .then_with(|| b.role_score.cmp(&a.role_score))
            .then_with(|| a.label_idx.cmp(&b.label_idx))
            .then_with(|| a.num_idx.cmp(&b.num_idx))
    });

    let mut claimed_labels = vec![false; cells.len()];
    for claim in claims {
        if claimed_labels[claim.label_idx] || cells[claim.num_idx].paired_role.is_some() {
            continue;
        }
        claimed_labels[claim.label_idx] = true;
        cells[claim.num_idx].paired_role = Some((claim.role, claim.role_score, claim.is_subtotal));
    }
}

fn pairing_format_bonus(role: FieldRole, cand: &DecimalCandidate) -> Option<i32> {
    match role {
        FieldRole::TotalCost | FieldRole::CashTender | FieldRole::Change => {
            if !cand.has_nine_tenths
                && (cand.frac_digits == 2 || (cand.has_dollar && cand.frac_digits <= 2))
            {
                Some(20 + i32::from(cand.has_dollar) * 5)
            } else {
                None
            }
        }
        FieldRole::Volume => {
            if !cand.has_dollar && !cand.has_nine_tenths && cand.frac_digits >= 2 {
                Some(if cand.frac_digits >= 3 { 45 } else { 5 })
            } else {
                None
            }
        }
        FieldRole::UnitPrice => {
            if (cand.frac_digits >= 3 || cand.has_nine_tenths || cand.has_dollar)
                && cand.milliunits <= 25_000
            {
                Some(if cand.frac_digits >= 3 || cand.has_nine_tenths {
                    35
                } else {
                    10
                })
            } else {
                None
            }
        }
    }
}

fn has_intervening_horizontal(cells: &[SpatialCell], left_idx: usize, right_idx: usize) -> bool {
    let left = &cells[left_idx].block;
    let right = &cells[right_idx].block;
    let band_min_y = left.y_min.min(right.y_min);
    let band_max_y = left.y_max.max(right.y_max);

    for (idx, mid) in cells.iter().enumerate() {
        if idx == left_idx || idx == right_idx || mid.decimals.is_empty() {
            continue;
        }
        let mb = &mid.block;
        let v_overlap = (mb.y_max.min(band_max_y) - mb.y_min.max(band_min_y)).max(0);
        if v_overlap == 0 {
            continue;
        }
        let mid_cx = (mb.x_min + mb.x_max) / 2;
        if mid_cx > left.x_max - 5 && mid_cx < right.x_min + 5 {
            return true;
        }
    }
    false
}

fn has_intervening_vertical(cells: &[SpatialCell], lower_idx: usize, upper_idx: usize) -> bool {
    let lower = &cells[lower_idx].block;
    let upper = &cells[upper_idx].block;
    let col_min_x = lower.x_min.min(upper.x_min);
    let col_max_x = lower.x_max.max(upper.x_max);

    for (idx, mid) in cells.iter().enumerate() {
        if idx == lower_idx || idx == upper_idx || mid.decimals.is_empty() {
            continue;
        }
        let mb = &mid.block;
        let h_overlap = (mb.x_max.min(col_max_x) - mb.x_min.max(col_min_x)).max(0);
        let col_cx = ((lower.x_min + lower.x_max) / 2 + (upper.x_min + upper.x_max) / 2) / 2;
        let mid_cx = (mb.x_min + mb.x_max) / 2;
        if h_overlap == 0 && (mid_cx - col_cx).abs() > 120 {
            continue;
        }
        if mb.y_center > lower.y_max - 5 && mb.y_center < upper.y_min + 5 {
            return true;
        }
    }
    false
}

fn mark_unlabeled_grade_rows(cells: &mut [SpatialCell], max_height: i32) {
    let max_row = cells.iter().map(|c| c.row_idx).max().unwrap_or(0);
    for row_idx in 0..=max_row {
        let mut candidate_indices: Vec<usize> = Vec::new();
        let mut row_blocked = false;

        for (idx, cell) in cells.iter().enumerate() {
            if cell.row_idx != row_idx {
                continue;
            }
            if cell.is_explicit_total_row
                || contains_volume_keyword(&cell.row_upper)
                || contains_strong_total_keyword(&cell.row_upper)
            {
                row_blocked = true;
                break;
            }
            if cell.is_grade_cell {
                continue;
            }
            if cell.paired_role.is_some() || cell.decimals.is_empty() {
                continue;
            }
            let has_grade_price = cell.decimals.iter().any(|(_, cand)| {
                (cand.frac_digits >= 3 || cand.has_nine_tenths)
                    && (1_000..=15_000).contains(&cand.milliunits)
            });
            if has_grade_price {
                candidate_indices.push(idx);
            }
        }

        if row_blocked || candidate_indices.len() < 2 {
            continue;
        }

        let is_lower_or_compact_row = candidate_indices.iter().all(|&idx| {
            let b = &cells[idx].block;
            b.height * 5 <= max_height * 4 || b.y_center <= 450
        });
        if candidate_indices.len() >= 3 || is_lower_or_compact_row {
            for idx in candidate_indices {
                cells[idx].is_grade_cell = true;
            }
        }
    }
}

fn apply_dual_register_lcd_heuristic(
    cells: &[SpatialCell],
    max_height: i32,
    total_cands: &mut Vec<SpatialCandidate>,
    volume_cands: &mut Vec<SpatialCandidate>,
) {
    let mut best_pair: Option<(i32, usize, i64, usize, i64)> = None;

    for (top_idx, top) in cells.iter().enumerate() {
        if top.is_grade_cell
            || (top.is_explicit_total_row && top.row_upper.contains("SUBTOTAL"))
            || (!contains_strong_total_keyword(&top.row_upper)
                && (contains_cash_tender_keyword(&top.row_upper)
                    || contains_change_keyword(&top.row_upper)))
        {
            continue;
        }
        if top
            .paired_role
            .is_some_and(|(r, _, is_sub)| r != FieldRole::TotalCost || is_sub)
        {
            continue;
        }
        if top.block.y_center < 350 || top.block.height * 10 < max_height * 4 {
            continue;
        }
        let Some((_, top_cand)) = top.decimals.iter().find(|(_, c)| {
            !c.has_nine_tenths && c.frac_digits == 2 && (100..=99_999).contains(&c.cents)
        }) else {
            continue;
        };

        for (bot_idx, bot) in cells.iter().enumerate() {
            if top_idx == bot_idx || bot.is_grade_cell {
                continue;
            }
            if bot
                .paired_role
                .is_some_and(|(r, _, _)| r != FieldRole::Volume)
            {
                continue;
            }
            if bot.block.y_center >= top.block.y_center
                || bot.block.y_center < 250
                || bot.block.height * 10 < max_height * 4
            {
                continue;
            }
            let h_overlap = (top.block.x_max.min(bot.block.x_max)
                - top.block.x_min.max(bot.block.x_min))
            .max(0);
            let top_cx = (top.block.x_min + top.block.x_max) / 2;
            let bot_cx = (bot.block.x_min + bot.block.x_max) / 2;
            if h_overlap == 0 && (top_cx - bot_cx).abs() > 260 {
                continue;
            }
            if has_intervening_vertical(cells, bot_idx, top_idx) {
                continue;
            }

            let Some((_, bot_cand)) = bot.decimals.iter().find(|(_, c)| {
                !c.has_nine_tenths
                    && !c.has_dollar
                    && c.frac_digits == 3
                    && (500..=150_000).contains(&c.milliunits)
            }) else {
                continue;
            };

            let Some(implied_ppg) =
                effective_unit_price_milliunits(top_cand.cents, bot_cand.milliunits)
            else {
                continue;
            };
            if !(800..=15_000).contains(&implied_ppg) {
                continue;
            }

            let pair_score = (top.block.height + bot.block.height) * 10
                - (top.block.y_center - bot.block.y_center) / 10;
            if best_pair.is_none_or(|(best_s, _, _, _, _)| pair_score > best_s) {
                best_pair = Some((
                    pair_score,
                    top_idx,
                    top_cand.cents,
                    bot_idx,
                    bot_cand.milliunits,
                ));
            }
        }
    }

    if let Some((_, top_idx, total_cents, bot_idx, vol_milli)) = best_pair {
        let top = &cells[top_idx];
        let bot = &cells[bot_idx];
        let top_bonus = compute_spatial_bonus(
            top.block.height,
            max_height,
            top.block.y_center,
            top.block.confidence,
        );
        let bot_bonus = compute_spatial_bonus(
            bot.block.height,
            max_height,
            bot.block.y_center,
            bot.block.confidence,
        );
        let boosted_total = 94 + top_bonus;
        let boosted_vol = 94 + bot_bonus;

        if let Some(existing) = total_cands
            .iter_mut()
            .find(|c| c.row_idx == top.row_idx && c.cents == total_cents && !c.is_subtotal)
        {
            existing.score = existing.score.max(boosted_total);
        } else {
            total_cands.push(SpatialCandidate {
                row_idx: top.row_idx,
                cents: total_cents,
                milliunits: total_cents * 10,
                frac_digits: 2,
                has_nine_tenths: false,
                score: boosted_total,
                is_subtotal: false,
                is_post_tax_total: false,
                is_grade_price: false,
                is_explicit_price_label: false,
            });
        }

        if let Some(existing) = volume_cands
            .iter_mut()
            .find(|c| c.row_idx == bot.row_idx && c.milliunits == vol_milli)
        {
            existing.score = existing.score.max(boosted_vol);
        } else {
            volume_cands.push(SpatialCandidate {
                row_idx: bot.row_idx,
                cents: (vol_milli + 5) / 10,
                milliunits: vol_milli,
                frac_digits: 3,
                has_nine_tenths: false,
                score: boosted_vol,
                is_subtotal: false,
                is_post_tax_total: false,
                is_grade_price: false,
                is_explicit_price_label: false,
            });
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn solve_spatial_candidates(
    total_cands: &[SpatialCandidate],
    volume_cands: &[SpatialCandidate],
    price_cands: &[SpatialCandidate],
    subtotal_cents: Option<i64>,
    tax_cents: Option<i64>,
    cash_tender_cents: Option<i64>,
    change_cents: Option<i64>,
    odometer: Option<i64>,
    date: Option<String>,
) -> ParsedFuelReceipt {
    let expected_cash_total = match (cash_tender_cents, change_cents) {
        (Some(cash), Some(change)) if cash > change && cash - change > 0 => Some(cash - change),
        _ => None,
    };

    let adjusted_totals: Vec<SpatialCandidate> = total_cands
        .iter()
        .filter(|c| {
            if let (Some(cash), Some(change)) = (cash_tender_cents, change_cents)
                && change > 0
                && !c.is_post_tax_total
                && c.cents == cash
            {
                return false;
            }
            true
        })
        .map(|c| {
            let mut copy = *c;
            if let Some(expected) = expected_cash_total
                && !copy.is_subtotal
                && copy.cents == expected
            {
                copy.score += 60;
            }
            copy
        })
        .collect();

    let has_post_tax_anchor = adjusted_totals.iter().any(|c| c.is_post_tax_total)
        && (subtotal_cents.is_some() || tax_cents.is_some_and(|t| t > 0));

    let best_total_single = adjusted_totals.iter().max_by_key(|c| (c.score, c.cents));
    let best_vol_single = volume_cands.iter().max_by_key(|c| (c.score, c.milliunits));

    let mut chosen_total = best_total_single.map(|c| c.cents);
    let mut chosen_volume = best_vol_single.map(|c| c.milliunits);
    let mut chosen_price: Option<i64> = None;
    let mut reconcile_tolerance = MATH_TOLERANCE_CENTS;

    // Search for an arithmetically consistent `(total, volume, price)` triple (resolving
    // multi-grade gas pump displays within ±5 cents vs competing grade buttons below).
    let mut best_triple: Option<(i32, i64, i64, i64, bool)> = None;
    if !adjusted_totals.is_empty() && !volume_cands.is_empty() && !price_cands.is_empty() {
        for t in &adjusted_totals {
            if has_post_tax_anchor && !t.is_post_tax_total {
                continue;
            }
            if t.is_subtotal && adjusted_totals.iter().any(|other| other.is_post_tax_total) {
                continue;
            }
            for v in volume_cands {
                if v.row_idx == t.row_idx && v.milliunits == t.cents * 10 {
                    continue;
                }
                for p in price_cands {
                    if p.row_idx == v.row_idx && p.milliunits == v.milliunits && !v.has_nine_tenths
                    {
                        continue;
                    }
                    let tol = if p.is_grade_price {
                        GRADE_MATCH_TOLERANCE_CENTS
                    } else {
                        MATH_TOLERANCE_CENTS
                    };
                    let expected =
                        (i128::from(v.milliunits) * i128::from(p.milliunits) + 5_000) / 10_000;
                    let diff = (expected - i128::from(t.cents)).abs();
                    if diff <= tol {
                        let exact_bonus = if diff <= 1 {
                            120
                        } else if diff <= 2 {
                            100
                        } else {
                            70
                        };
                        let grade_tiebreak = if p.is_grade_price { 10 } else { 20 };
                        let combined = t.score + v.score + p.score + exact_bonus + grade_tiebreak;
                        if best_triple.is_none_or(|(best_s, _, _, _, _)| combined > best_s) {
                            best_triple = Some((
                                combined,
                                t.cents,
                                v.milliunits,
                                p.milliunits,
                                p.is_grade_price,
                            ));
                        }
                    }
                }
            }
        }
    }

    if let Some((_, t_val, v_val, p_val, used_grade_price)) = best_triple {
        chosen_total = Some(t_val);
        chosen_volume = Some(v_val);
        chosen_price = Some(p_val);
        if used_grade_price {
            reconcile_tolerance = GRADE_MATCH_TOLERANCE_CENTS;
        }
    } else {
        let current_is_stacked_valid = match (best_total_single, best_vol_single) {
            (Some(t), Some(v)) => {
                t.row_idx < v.row_idx
                    && t.frac_digits == 2
                    && !t.is_subtotal
                    && !t.has_nine_tenths
                    && (100..=99_999).contains(&t.cents)
                    && v.frac_digits == 3
                    && !v.has_nine_tenths
                    && (500..=150_000).contains(&v.milliunits)
                    && effective_unit_price_milliunits(t.cents, v.milliunits)
                        .is_some_and(|ppg| (800..=15_000).contains(&ppg))
            }
            _ => false,
        };
        if !current_is_stacked_valid {
            let mut best_stacked: Option<(i32, i64, i64)> = None;
            for t in &adjusted_totals {
                if has_post_tax_anchor && !t.is_post_tax_total {
                    continue;
                }
                if t.frac_digits != 2
                    || t.is_subtotal
                    || t.has_nine_tenths
                    || !(100..=99_999).contains(&t.cents)
                {
                    continue;
                }
                for v in volume_cands {
                    if t.row_idx >= v.row_idx
                        || v.frac_digits != 3
                        || v.has_nine_tenths
                        || !(500..=150_000).contains(&v.milliunits)
                    {
                        continue;
                    }
                    let Some(ppg) = effective_unit_price_milliunits(t.cents, v.milliunits) else {
                        continue;
                    };
                    if !(800..=15_000).contains(&ppg) {
                        continue;
                    }
                    let candidate = (t.score + v.score, t.cents, v.milliunits);
                    if best_stacked.is_none_or(|best| candidate > best) {
                        best_stacked = Some(candidate);
                    }
                }
            }
            if let Some((_, t_val, v_val)) = best_stacked {
                chosen_total = Some(t_val);
                chosen_volume = Some(v_val);
            }
        }

        if let (Some(_total), Some(vol)) = (chosen_total, chosen_volume) {
            if let Some(sub) = subtotal_cents
                && let Some(matching_price) = price_cands
                    .iter()
                    .filter(|p| is_math_consistent(vol, p.milliunits, sub))
                    .max_by_key(|p| p.score)
            {
                chosen_price = Some(matching_price.milliunits);
            } else {
                // Preserve a single explicit PRICE/GAL / @ label when present without competing
                // grade buttons so mismatch receipts flag `Some(false)`, while pumps with no $/Gal
                // or unmatched multi-grade buttons leave `unit_price_milliunits` as `None`.
                let explicit_prices: Vec<&SpatialCandidate> = price_cands
                    .iter()
                    .filter(|p| p.is_explicit_price_label && !p.is_grade_price)
                    .collect();
                if explicit_prices.len() == 1
                    && !price_cands.iter().any(|p| p.is_grade_price)
                    && let Some(p) = explicit_prices.first()
                {
                    chosen_price = Some(p.milliunits);
                }
            }
        } else {
            let explicit_prices: Vec<&SpatialCandidate> = price_cands
                .iter()
                .filter(|p| p.is_explicit_price_label && !p.is_grade_price)
                .collect();
            if let Some(p) = explicit_prices.into_iter().max_by_key(|c| c.score) {
                chosen_price = Some(p.milliunits);
            }
        }
    }

    if let Some(expected_total) = expected_cash_total
        && (chosen_total.is_none()
            || chosen_total == cash_tender_cents
            || adjusted_totals
                .iter()
                .any(|c| !c.is_subtotal && c.cents == expected_total))
    {
        chosen_total = Some(expected_total);
    }

    let extracted_count = usize::from(chosen_total.is_some())
        + usize::from(chosen_volume.is_some())
        + usize::from(chosen_price.is_some());

    let math_consistent = if extracted_count == 3 {
        if let (Some(total), Some(vol), Some(price)) = (chosen_total, chosen_volume, chosen_price) {
            let consistent = reconcile_math_consistency_tol(
                vol,
                price,
                total,
                subtotal_cents,
                tax_cents,
                reconcile_tolerance,
            );
            if consistent {
                Some(true)
            } else if let Some((repaired_total, repaired_vol)) =
                try_repair_seven_segment_single_digit(total, vol, price)
            {
                chosen_total = Some(repaired_total);
                chosen_volume = Some(repaired_vol);
                Some(true)
            } else {
                Some(false)
            }
        } else {
            None
        }
    } else {
        None
    };

    ParsedFuelReceipt {
        total_cost_cents: chosen_total,
        volume_milliunits: chosen_volume,
        unit_price_milliunits: chosen_price,
        odometer,
        date,
        math_consistent,
    }
}

fn prepare_spatial_blocks(blocks: &[OcrTextBlock]) -> Vec<PreparedBlock> {
    let mut out = Vec::with_capacity(blocks.len());
    for block in blocks {
        let preprocessed = preprocess_line(&block.text);
        let trimmed = preprocessed.trim();
        if trimmed.is_empty() {
            continue;
        }
        let x_min = block.x_milli.clamp(0, 1000);
        let width = block.width_milli.max(0);
        let x_max = (x_min + width).clamp(x_min, 1000);
        let y_min = block.y_milli.clamp(0, 1000);
        let height = block.height_milli.max(1);
        let y_max = (y_min + height).clamp(y_min, 1000);
        let y_center = (y_min + height / 2).clamp(0, 1000);
        out.push(PreparedBlock {
            upper: trimmed.to_ascii_uppercase(),
            text: trimmed.to_owned(),
            x_min,
            x_max,
            y_min,
            y_max,
            y_center,
            height,
            confidence: block.confidence_milli.clamp(0, 1000),
        });
    }
    out
}

fn cluster_blocks_into_rows(blocks: &mut [PreparedBlock]) -> Vec<Vec<PreparedBlock>> {
    // Vision uses bottom-left origin (`y_milli = 1000` is top), so sort descending by `y_center`.
    blocks.sort_by(|a, b| {
        b.y_center
            .cmp(&a.y_center)
            .then_with(|| a.x_min.cmp(&b.x_min))
    });

    let mut rows: Vec<Vec<PreparedBlock>> = Vec::new();
    for block in blocks.iter() {
        if let Some(last_row) = rows.last_mut() {
            let row_y = last_row.iter().map(|b| b.y_center).sum::<i32>()
                / i32::try_from(last_row.len()).unwrap_or(1).max(1);
            let min_h = last_row
                .iter()
                .map(|b| b.height)
                .min()
                .unwrap_or(block.height)
                .min(block.height);
            let tol = (min_h * 3 / 5).max(18);
            let v_overlap = last_row
                .iter()
                .map(|b| b.y_max.min(block.y_max) - b.y_min.max(block.y_min))
                .max()
                .unwrap_or(0);
            if (row_y - block.y_center).abs() <= tol || v_overlap >= min_h / 2 {
                last_row.push(block.clone());
                continue;
            }
        }
        rows.push(vec![block.clone()]);
    }

    for row in &mut rows {
        row.sort_by(|a, b| a.x_min.cmp(&b.x_min).then_with(|| b.height.cmp(&a.height)));
    }
    rows
}

fn block_has_decimal(upper: &str) -> bool {
    let tokens = split_ocr_tokens(upper);
    !extract_line_decimals(&tokens, upper).is_empty()
}

fn merge_row_blocks(row: &[PreparedBlock]) -> Vec<PreparedBlock> {
    if row.is_empty() {
        return Vec::new();
    }
    let mut merged: Vec<PreparedBlock> = Vec::with_capacity(row.len());
    for block in row {
        if let Some(prev) = merged.last_mut() {
            let gap = block.x_min - prev.x_max;
            let avg_h = (prev.height + block.height) / 2;
            let gap_limit = (avg_h * 2).max(45);
            let both_decimals = block_has_decimal(&prev.upper) && block_has_decimal(&block.upper);
            let complementary = is_complementary_horizontal_pair(&prev.upper, &block.upper);
            if !both_decimals && gap <= gap_limit && (complementary || gap <= (avg_h / 2).max(20)) {
                let combined_raw = format!("{} {}", prev.text, block.text);
                let combined_clean = preprocess_line(&combined_raw);
                prev.text = combined_clean.clone();
                prev.upper = combined_clean.to_ascii_uppercase();
                prev.x_max = prev.x_max.max(block.x_max);
                prev.y_min = prev.y_min.min(block.y_min);
                prev.y_max = prev.y_max.max(block.y_max);
                prev.height = prev.height.max(block.height);
                prev.y_center = (prev.y_center + block.y_center) / 2;
                prev.confidence = prev.confidence.min(block.confidence);
                continue;
            }
        }
        merged.push(block.clone());
    }
    merged
}

fn is_complementary_horizontal_pair(left_upper: &str, right_upper: &str) -> bool {
    let left_is_unit_or_label = left_upper == "$"
        || detect_standalone_label(left_upper).is_some()
        || is_grade_selector_context(left_upper);
    let right_is_suffix = right_upper == "9/10"
        || token_unit_hint(right_upper.trim()).is_some()
        || contains_volume_keyword(right_upper);
    let right_has_digit = right_upper.bytes().any(|b| b.is_ascii_digit());
    let left_has_digit = left_upper.bytes().any(|b| b.is_ascii_digit());

    (left_is_unit_or_label && right_has_digit) || (left_has_digit && right_is_suffix)
}

fn find_above_column_context(
    rows: &[Vec<PreparedBlock>],
    row_idx: usize,
    cell: &PreparedBlock,
) -> Option<String> {
    let prev_idx = row_idx.checked_sub(1)?;
    let prev_row = rows.get(prev_idx)?;
    let cell_center = (cell.x_min + cell.x_max) / 2;

    let mut best: Option<(i32, &str)> = None;
    for candidate in prev_row {
        let overlap = (candidate.x_max.min(cell.x_max) - candidate.x_min.max(cell.x_min)).max(0);
        let cand_center = (candidate.x_min + candidate.x_max) / 2;
        let center_dist = (cand_center - cell_center).abs();
        if overlap > 0 || center_dist <= 95 {
            let match_score = overlap * 2 - center_dist;
            if best.is_none_or(|(s, _)| match_score > s) {
                best = Some((match_score, candidate.upper.as_str()));
            }
        }
    }
    best.map(|(_, s)| s.to_owned())
}

fn compute_spatial_bonus(height: i32, max_height: i32, y_center: i32, confidence: i32) -> i32 {
    let height_score = (height.max(1) * 45) / max_height.max(1);
    let vertical_bonus = if y_center >= 450 {
        12
    } else if y_center >= 350 {
        5
    } else {
        0
    };
    let conf_bonus = confidence.clamp(0, 1000) / 125;
    height_score.clamp(0, 45) + vertical_bonus + conf_bonus
}

fn is_grade_selector_context(upper: &str) -> bool {
    const GRADE_TOKENS: &[&str] = &[
        "87", "88", "89", "90", "91", "92", "93", "94", "REGULAR", "PLUS", "MIDGRADE", "PREMIUM",
        "SUPREME", "SUPER", "VPOWER", "V-POWER", "DIESEL", "E85", "OCTANE", "UNLEADED",
    ];
    // Preserve `.` inside tokens so fractional currency/prices like `$3.90` never masquerade as `90` octane.
    upper
        .split(|c: char| !c.is_ascii_alphanumeric() && c != '.' && c != '-')
        .map(|tok| tok.trim_matches(|c: char| c == '.' || c == '-'))
        .any(|tok| GRADE_TOKENS.contains(&tok))
}

fn contains_ad_promo_keyword(upper: &str) -> bool {
    let has_promo_phrase = [
        "CAR WASH", "BUY 2", "BUY TWO", "REWARD", "REWARDS", "LOYALTY", "COFFEE", "DRINK",
        "DRINKS", "SNACK", "SNACKS", "COUPON", "OFFER", "SPECIAL", "PROMO", "SIGN UP",
    ]
    .iter()
    .any(|kw| upper.contains(kw));
    if !has_promo_phrase {
        return false;
    }
    // Never discard an actual sale total/gallon line even if promo text shares the line.
    !contains_strong_total_keyword(upper) && !contains_volume_keyword(upper)
}

fn is_tax_line(upper: &str) -> bool {
    has_any_word(upper, &["TAX", "TAXES", "GST", "HST", "PST", "VAT"])
        && !contains_strong_total_keyword(upper)
}

fn contains_total_after_tax_keyword(upper: &str) -> bool {
    ["INCL TAX", "INC TAX", "TAX INCLUDED", "AFTER TAX", "W/ TAX"]
        .iter()
        .any(|kw| upper.contains(kw))
}

fn is_math_consistent(
    volume_milliunits: i64,
    unit_price_milliunits: i64,
    total_cents: i64,
) -> bool {
    is_math_consistent_tol(
        volume_milliunits,
        unit_price_milliunits,
        total_cents,
        MATH_TOLERANCE_CENTS,
    )
}

fn is_math_consistent_tol(
    volume_milliunits: i64,
    unit_price_milliunits: i64,
    total_cents: i64,
    tolerance: i128,
) -> bool {
    if volume_milliunits < 0 || unit_price_milliunits < 0 || total_cents < 0 {
        return false;
    }
    let expected =
        (i128::from(volume_milliunits) * i128::from(unit_price_milliunits) + 5_000) / 10_000;
    (expected - i128::from(total_cents)).abs() <= tolerance
}

fn reconcile_math_consistency(
    volume_milliunits: i64,
    unit_price_milliunits: i64,
    total_cents: i64,
    subtotal_cents: Option<i64>,
    tax_cents: Option<i64>,
) -> bool {
    reconcile_math_consistency_tol(
        volume_milliunits,
        unit_price_milliunits,
        total_cents,
        subtotal_cents,
        tax_cents,
        MATH_TOLERANCE_CENTS,
    )
}

fn reconcile_math_consistency_tol(
    volume_milliunits: i64,
    unit_price_milliunits: i64,
    total_cents: i64,
    subtotal_cents: Option<i64>,
    tax_cents: Option<i64>,
    tolerance: i128,
) -> bool {
    if is_math_consistent_tol(
        volume_milliunits,
        unit_price_milliunits,
        total_cents,
        tolerance,
    ) {
        return true;
    }
    if let Some(sub) = subtotal_cents
        && sub < total_cents
        && is_math_consistent(volume_milliunits, unit_price_milliunits, sub)
    {
        if let Some(tax) = tax_cents {
            return (i128::from(sub) + i128::from(tax) - i128::from(total_cents)).abs()
                <= MATH_TOLERANCE_CENTS;
        }
        return true;
    }
    false
}

fn seven_segment_swap_digits(ch: char) -> &'static [char] {
    match ch {
        '4' => &['0'],
        '0' => &['4', '8'],
        '8' => &['0'],
        '6' => &['5'],
        '5' => &['6'],
        '7' => &['1'],
        '1' => &['7'],
        _ => &[],
    }
}

fn try_repair_seven_segment_single_digit(
    total_cents: i64,
    volume_milliunits: i64,
    unit_price_milliunits: i64,
) -> Option<(i64, i64)> {
    if total_cents <= 0 || volume_milliunits <= 0 || unit_price_milliunits <= 0 {
        return None;
    }

    let mut matches: Vec<(i64, i64)> = Vec::new();
    let total_str = format!("{}.{:02}", total_cents / 100, total_cents % 100);
    let vol_str = format!(
        "{}.{:03}",
        volume_milliunits / 1000,
        volume_milliunits % 1000
    );

    for (idx, ch) in total_str.char_indices() {
        for &replacement in seven_segment_swap_digits(ch) {
            let mut candidate_str = total_str.clone();
            candidate_str.replace_range(idx..idx + ch.len_utf8(), &replacement.to_string());
            if let Some(cand) = parse_decimal_core(&candidate_str, false, None)
                && cand.cents > 0
                && is_math_consistent_tol(
                    volume_milliunits,
                    unit_price_milliunits,
                    cand.cents,
                    MATH_TOLERANCE_CENTS,
                )
            {
                let pair = (cand.cents, volume_milliunits);
                if !matches.contains(&pair) {
                    matches.push(pair);
                }
            }
        }
    }

    for (idx, ch) in vol_str.char_indices() {
        for &replacement in seven_segment_swap_digits(ch) {
            let mut candidate_str = vol_str.clone();
            candidate_str.replace_range(idx..idx + ch.len_utf8(), &replacement.to_string());
            if let Some(cand) = parse_decimal_core(&candidate_str, false, None)
                && cand.milliunits > 0
                && is_math_consistent_tol(
                    cand.milliunits,
                    unit_price_milliunits,
                    total_cents,
                    MATH_TOLERANCE_CENTS,
                )
            {
                let pair = (total_cents, cand.milliunits);
                if !matches.contains(&pair) {
                    matches.push(pair);
                }
            }
        }
    }

    if matches.len() == 1 {
        matches.first().copied()
    } else {
        None
    }
}

fn infer_missing_field(
    total_cost_cents: &mut Option<i64>,
    volume_milliunits: &mut Option<i64>,
    unit_price_milliunits: &mut Option<i64>,
) {
    match (
        *total_cost_cents,
        *volume_milliunits,
        *unit_price_milliunits,
    ) {
        (None, Some(vol), Some(price)) if vol > 0 && price > 0 => {
            let expected = (i128::from(vol) * i128::from(price) + 5_000) / 10_000;
            if let Ok(val) = i64::try_from(expected) {
                *total_cost_cents = Some(val);
            }
        }
        (Some(total), None, Some(price)) if total > 0 && price > 0 => {
            let divisor = i128::from(price);
            let vol = (i128::from(total) * 10_000 + divisor / 2) / divisor;
            if let Ok(val) = i64::try_from(vol) {
                *volume_milliunits = Some(val);
            }
        }
        (Some(total), Some(vol), None) if total > 0 && vol > 0 => {
            if let Some(price) = effective_unit_price_milliunits(total, vol) {
                *unit_price_milliunits = Some(price);
            }
        }
        _ => {}
    }
}

fn resolve_unlabeled_candidates(
    unlabeled: &[UnlabeledCandidate],
    total_cost_cents: &mut Option<i64>,
    volume_milliunits: &mut Option<i64>,
    unit_price_milliunits: &mut Option<i64>,
) {
    if unlabeled.is_empty() {
        return;
    }

    if total_cost_cents.is_none()
        && let Some(cand) = unlabeled
            .iter()
            .filter(|c| !c.has_nine_tenths && (c.has_dollar || c.frac_digits == 2))
            .max_by_key(|c| (i32::from(c.has_dollar), c.cents))
    {
        *total_cost_cents = Some(cand.cents);
    }

    let remaining_3dec: Vec<&UnlabeledCandidate> = unlabeled
        .iter()
        .filter(|c| {
            c.frac_digits >= 3
                && total_cost_cents
                    .is_none_or(|t| !c.has_dollar || c.cents != t || c.has_nine_tenths)
        })
        .collect();

    if volume_milliunits.is_none()
        && unit_price_milliunits.is_none()
        && remaining_3dec.len() >= 2
        && let Some(total) = *total_cost_cents
    {
        'pair_search: for i in 0..remaining_3dec.len() {
            for j in (i + 1)..remaining_3dec.len() {
                let a = remaining_3dec[i];
                let b = remaining_3dec[j];
                if is_math_consistent(a.milliunits, b.milliunits, total) {
                    let (vol, price) = classify_pair_as_volume_and_price(a, b);
                    *volume_milliunits = Some(vol);
                    *unit_price_milliunits = Some(price);
                    break 'pair_search;
                }
            }
        }
    }

    if unit_price_milliunits.is_none()
        && let Some(price_cand) = unlabeled.iter().find(|c| {
            c.has_nine_tenths
                || (c.frac_digits == 3
                    && (c.milliunits % 10 == 9 || c.has_dollar)
                    && volume_milliunits.is_none_or(|v| v != c.milliunits))
        })
    {
        *unit_price_milliunits = Some(price_cand.milliunits);
    }

    if volume_milliunits.is_none()
        && let Some(vol_cand) = unlabeled.iter().find(|c| {
            c.frac_digits == 3
                && !c.has_nine_tenths
                && unit_price_milliunits.is_none_or(|p| p != c.milliunits)
                && total_cost_cents.is_none_or(|t| !c.has_dollar || c.cents != t)
        })
    {
        *volume_milliunits = Some(vol_cand.milliunits);
    }
}

fn classify_pair_as_volume_and_price(a: &UnlabeledCandidate, b: &UnlabeledCandidate) -> (i64, i64) {
    let a_price_score = i32::from(a.has_nine_tenths) * 4
        + i32::from(a.milliunits % 10 == 9) * 2
        + i32::from(a.has_dollar);
    let b_price_score = i32::from(b.has_nine_tenths) * 4
        + i32::from(b.milliunits % 10 == 9) * 2
        + i32::from(b.has_dollar);

    if b_price_score > a_price_score {
        (a.milliunits, b.milliunits)
    } else if a_price_score > b_price_score {
        (b.milliunits, a.milliunits)
    } else if a.milliunits <= b.milliunits {
        if b.milliunits > 1_000 {
            (b.milliunits, a.milliunits)
        } else {
            (a.milliunits, b.milliunits)
        }
    } else {
        (a.milliunits, b.milliunits)
    }
}

fn record_best(slot: &mut Option<ScoredValue>, value: i64, score: i32) {
    match slot {
        Some(existing) if existing.score >= score => {}
        _ => *slot = Some(ScoredValue { value, score }),
    }
}

fn preprocess_line(raw: &str) -> String {
    let replaced = raw
        .replace('⁹', "9")
        .replace('⁄', "/")
        .replace("₁₀", "10")
        .replace('\t', " ");

    // Fold `$ 48.72` -> `$48.72` and collapse stray spaces around `.` between digits.
    let chars: Vec<char> = replaced.chars().collect();
    let mut out = String::with_capacity(replaced.len());
    let mut i = 0;

    while i < chars.len() {
        let ch = chars[i];
        if ch == '$' {
            out.push('$');
            i += 1;
            if i < chars.len() && chars[i] == ' ' {
                let mut j = i;
                while j < chars.len() && chars[j] == ' ' {
                    j += 1;
                }
                if j < chars.len() && chars[j].is_ascii_digit() {
                    i = j;
                }
            }
            continue;
        }

        if ch == ' ' {
            let prev = out.chars().last();
            let mut next_idx = i;
            while next_idx < chars.len() && chars[next_idx] == ' ' {
                next_idx += 1;
            }
            if next_idx < chars.len() && chars[next_idx] == '.' && prev.is_some_and(is_ocr_digit) {
                let mut after_dot = next_idx + 1;
                while after_dot < chars.len() && chars[after_dot] == ' ' {
                    after_dot += 1;
                }
                if after_dot < chars.len() && is_ocr_digit(chars[after_dot]) {
                    out.push('.');
                    i = after_dot;
                    continue;
                }
            }
        }

        if ch == '.' && out.chars().last().is_some_and(is_ocr_digit) {
            out.push('.');
            i += 1;
            let mut j = i;
            while j < chars.len() && chars[j] == ' ' {
                j += 1;
            }
            if j > i && j < chars.len() && is_ocr_digit(chars[j]) {
                i = j;
            }
            continue;
        }

        out.push(ch);
        i += 1;
    }

    fold_nine_tenths_notation(&out)
}

/// Converts pump `3.49 9/10` or `3.499/10` into a tagged marker `3.499#9T`
/// so downstream parsing knows it represents 9/10ths of a cent pricing.
fn fold_nine_tenths_notation(line: &str) -> String {
    let bytes = line.as_bytes();
    let mut out = String::with_capacity(line.len() + 16);
    let mut i = 0;

    while i < bytes.len() {
        if let Some((end_idx, folded_token)) = try_match_nine_tenths_at(line, i) {
            out.push_str(&folded_token);
            i = end_idx;
            continue;
        }
        if let Some(ch) = line[i..].chars().next() {
            out.push(ch);
            i += ch.len_utf8();
        } else {
            break;
        }
    }
    out
}

fn try_match_nine_tenths_at(line: &str, start: usize) -> Option<(usize, String)> {
    let slice = &line[start..];
    if start > 0 {
        let prev = line[..start].chars().next_back()?;
        if prev.is_ascii_alphanumeric() || prev == '.' {
            return None;
        }
    }

    let mut idx = 0;
    let bytes = slice.as_bytes();
    let has_dollar = bytes.first() == Some(&b'$');
    if has_dollar {
        idx += 1;
    }

    let whole_start = idx;
    while idx < bytes.len() && bytes[idx].is_ascii_digit() {
        idx += 1;
    }
    if idx == whole_start || idx - whole_start > 2 {
        return None;
    }

    if idx >= bytes.len() || bytes[idx] != b'.' {
        return None;
    }
    idx += 1;

    if idx + 2 > bytes.len() || !bytes[idx].is_ascii_digit() || !bytes[idx + 1].is_ascii_digit() {
        return None;
    }
    let two_dec_end = idx + 2;
    idx = two_dec_end;

    while idx < bytes.len() && bytes[idx] == b' ' {
        idx += 1;
    }
    if idx >= bytes.len() || bytes[idx] != b'9' {
        return None;
    }
    idx += 1;
    while idx < bytes.len() && bytes[idx] == b' ' {
        idx += 1;
    }
    if idx >= bytes.len() || bytes[idx] != b'/' {
        return None;
    }
    idx += 1;
    while idx < bytes.len() && bytes[idx] == b' ' {
        idx += 1;
    }
    if idx + 2 > bytes.len() || &bytes[idx..idx + 2] != b"10" {
        return None;
    }
    idx += 2;
    if idx < bytes.len() && bytes[idx].is_ascii_digit() {
        return None;
    }

    let base = &slice[..two_dec_end];
    Some((start + idx, format!("{base}9#9T")))
}

fn is_ocr_digit(ch: char) -> bool {
    ch.is_ascii_digit() || matches!(ch, 'O' | 'o' | 'I' | 'l')
}

fn split_ocr_tokens(upper_line: &str) -> Vec<String> {
    upper_line
        .split(|c: char| c.is_whitespace() || matches!(c, '|' | ';' | '[' | ']' | '(' | ')'))
        .filter(|s| !s.is_empty())
        .map(|s| {
            s.trim_matches(|c: char| matches!(c, ':' | ',' | '!' | '*'))
                .to_owned()
        })
        .filter(|s| !s.is_empty())
        .collect()
}

fn detect_standalone_label(upper_line: &str) -> Option<(FieldRole, i32, bool)> {
    if contains_strong_price_keyword(upper_line) {
        return Some((FieldRole::UnitPrice, 90, false));
    }
    if contains_change_keyword(upper_line) {
        return Some((FieldRole::Change, 95, false));
    }
    if contains_cash_tender_keyword(upper_line) {
        return Some((FieldRole::CashTender, 95, false));
    }
    if contains_ignore_total_keyword(upper_line) && !upper_line.contains("SUBTOTAL") {
        return None;
    }
    if contains_volume_keyword(upper_line) {
        return Some((FieldRole::Volume, 90, false));
    }
    if contains_strong_total_keyword(upper_line)
        || contains_total_keyword(upper_line)
        || contains_secondary_paid_total(upper_line)
    {
        if upper_line.contains("SUBTOTAL") {
            return Some((FieldRole::TotalCost, 25, true));
        }
        let score = if contains_strong_total_keyword(upper_line) {
            115
        } else if contains_secondary_paid_total(upper_line) {
            85
        } else {
            95
        };
        return Some((FieldRole::TotalCost, score, false));
    }
    if upper_line.trim() == "$" {
        return Some((FieldRole::TotalCost, 80, false));
    }
    None
}

fn extract_inline_qty_at_price(upper_line: &str) -> Option<(DecimalCandidate, DecimalCandidate)> {
    let sep_pos = upper_line
        .find('@')
        .map(|pos| (pos, 1usize))
        .or_else(|| upper_line.find(" X ").map(|pos| (pos, 3usize)))
        .or_else(|| upper_line.find(" * ").map(|pos| (pos, 3usize)))?;

    let (left, right) = (
        &upper_line[..sep_pos.0],
        &upper_line[sep_pos.0 + sep_pos.1..],
    );
    let left_tokens = split_ocr_tokens(left);
    let right_tokens = split_ocr_tokens(right);

    let vol_cand = left_tokens
        .iter()
        .rev()
        .find_map(|tok| parse_decimal_token(tok))?;
    let price_cand = right_tokens
        .iter()
        .find_map(|tok| parse_decimal_token(tok))?;

    Some((vol_cand, price_cand))
}

fn extract_trailing_total_on_qty_price_line(upper_line: &str) -> Option<DecimalCandidate> {
    let sep_pos = upper_line
        .find('@')
        .map(|pos| pos + 1)
        .or_else(|| upper_line.find(" X ").map(|pos| pos + 3))
        .or_else(|| upper_line.find(" * ").map(|pos| pos + 3))?;

    let right_tokens = split_ocr_tokens(&upper_line[sep_pos..]);
    let decimals: Vec<DecimalCandidate> = right_tokens
        .iter()
        .filter_map(|tok| parse_decimal_token(tok))
        .collect();

    if decimals.len() >= 2 {
        return decimals
            .into_iter()
            .skip(1)
            .find(|c| c.frac_digits == 2 || (c.has_dollar && !c.has_nine_tenths));
    }
    None
}

fn extract_line_decimals(tokens: &[String], upper_line: &str) -> Vec<(usize, DecimalCandidate)> {
    let mut results = Vec::new();
    let price_line = contains_strong_price_keyword(upper_line);

    let mut i = 0;
    while i < tokens.len() {
        let tok = &tokens[i];

        if tok.starts_with('#')
            || tok.contains('/')
                && !tok.ends_with("/GAL")
                && !tok.ends_with("/GALS")
                && !tok.ends_with("/G")
                && !tok.ends_with("/L")
                && !tok.ends_with("#9T")
        {
            i += 1;
            continue;
        }
        if tok.contains(':') || tok.contains('-') && !tok.starts_with('-') {
            i += 1;
            continue;
        }

        if let Some(mut cand) = parse_decimal_token(tok) {
            if price_line
                && cand.frac_digits == 2
                && let Some(next_tok) = tokens.get(i + 1)
                && (next_tok == "9" || next_tok == "9/GAL" || next_tok == "9/G")
            {
                cand.milliunits += 9;
                cand.frac_digits = 3;
                cand.has_nine_tenths = true;
                if next_tok.ends_with("/GAL") || next_tok.ends_with("/G") {
                    cand.unit_hint = Some(FieldRole::UnitPrice);
                }
                i += 1;
            }
            if cand.unit_hint.is_none()
                && let Some(next_tok) = tokens.get(i + 1)
            {
                cand.unit_hint = token_unit_hint(next_tok);
            }
            results.push((i, cand));
        }
        i += 1;
    }

    results
}

fn token_unit_hint(token: &str) -> Option<FieldRole> {
    match token {
        "/GAL" | "/GALS" | "/GALLON" | "/G" | "/L" | "/LTR" | "$/GAL" | "$/G" | "$/L" => {
            Some(FieldRole::UnitPrice)
        }
        "GAL" | "GALS" | "GALLON" | "GALLONS" | "L" | "LTR" | "LITERS" | "LITRES" | "G" => {
            Some(FieldRole::Volume)
        }
        _ => None,
    }
}

fn score_token_role(
    tokens: &[String],
    tok_idx: usize,
    upper_line: &str,
    cand: &DecimalCandidate,
    pending_role: Option<(FieldRole, i32, bool)>,
) -> Option<(FieldRole, i32, bool)> {
    if cand.has_nine_tenths {
        return Some((FieldRole::UnitPrice, 108, false));
    }
    if let Some(unit_role) = cand.unit_hint {
        return Some((unit_role, 98, false));
    }

    let prev_window_start = tok_idx.saturating_sub(3);
    let prev_context = tokens[prev_window_start..tok_idx].join(" ");
    let prev_is_price = contains_strong_price_keyword(&prev_context);
    let prev_is_vol = contains_volume_keyword(&prev_context);
    let prev_is_change = contains_change_keyword(&prev_context);
    let prev_is_cash_tender = contains_cash_tender_keyword(&prev_context);
    let prev_is_ignore_total = contains_ignore_total_keyword(&prev_context);
    let prev_is_total = !prev_is_ignore_total
        && (contains_strong_total_keyword(&prev_context)
            || contains_total_keyword(&prev_context)
            || contains_secondary_paid_total(&prev_context));

    if prev_is_price {
        return Some((FieldRole::UnitPrice, 95, false));
    }
    if prev_is_vol {
        return Some((FieldRole::Volume, 95, false));
    }
    if prev_is_change {
        return Some((FieldRole::Change, 95, false));
    }
    if prev_is_cash_tender {
        return Some((FieldRole::CashTender, 95, false));
    }
    if prev_is_ignore_total && !prev_context.contains("SUBTOTAL") {
        return None;
    }
    if prev_context.contains("SUBTOTAL") {
        return Some((FieldRole::TotalCost, 25, true));
    }
    if prev_is_total {
        let score = if contains_strong_total_keyword(&prev_context) {
            115
        } else if contains_secondary_paid_total(&prev_context) {
            85
        } else {
            96
        };
        return Some((FieldRole::TotalCost, score, false));
    }

    if contains_strong_price_keyword(upper_line)
        && !contains_total_keyword(upper_line)
        && !contains_volume_keyword(upper_line)
    {
        return Some((FieldRole::UnitPrice, 92, false));
    }
    if contains_change_keyword(upper_line) && !contains_strong_total_keyword(upper_line) {
        return Some((FieldRole::Change, 95, false));
    }
    if contains_cash_tender_keyword(upper_line) && !contains_strong_total_keyword(upper_line) {
        return Some((FieldRole::CashTender, 95, false));
    }

    let line_has_ignore = contains_ignore_total_keyword(upper_line);
    if line_has_ignore
        && !upper_line.contains("SUBTOTAL")
        && !contains_strong_total_keyword(upper_line)
    {
        return None;
    }

    if contains_volume_keyword(upper_line)
        && !contains_total_keyword(upper_line)
        && !contains_strong_price_keyword(upper_line)
    {
        return Some((FieldRole::Volume, 92, false));
    }
    if upper_line.contains("SUBTOTAL") {
        return Some((FieldRole::TotalCost, 25, true));
    }
    if !line_has_ignore
        && (contains_strong_total_keyword(upper_line)
            || contains_total_keyword(upper_line)
            || contains_secondary_paid_total(upper_line))
    {
        if contains_strong_total_keyword(upper_line) {
            return Some((FieldRole::TotalCost, 115, false));
        }
        if contains_secondary_paid_total(upper_line) {
            return Some((FieldRole::TotalCost, 85, false));
        }
        return Some((FieldRole::TotalCost, 95, false));
    }
    if contains_payment_tender_keyword(upper_line) && cand.frac_digits == 2 {
        return Some((FieldRole::TotalCost, 52, false));
    }

    if let Some((role, score, is_sub)) = pending_role {
        return Some((role, score, is_sub));
    }

    None
}

fn contains_strong_total_keyword(text: &str) -> bool {
    [
        "FUEL TOTAL",
        "GRAND TOTAL",
        "TOTAL SALE",
        "SALE TOTAL",
        "AMOUNT DUE",
        "AMOUNT CHARGED",
        "TOTAL CHARGED",
        "BALANCE DUE",
        "NET TOTAL",
        "THIS SALE",
        "SALE AMT",
        "TOTAL DUE",
    ]
    .iter()
    .any(|kw| text.contains(kw))
}

fn contains_secondary_paid_total(text: &str) -> bool {
    (text.contains("TOTAL PAID") || text.contains("AMOUNT PAID"))
        && !has_any_word(text, &["CASH", "TEND", "TENDER", "TENDERED", "CHANGE"])
}

fn contains_total_keyword(text: &str) -> bool {
    has_any_word(
        text,
        &["TOTAL", "SALE", "AMOUNT", "AMT", "CHARGED", "PURCHASE"],
    )
}

fn contains_change_keyword(text: &str) -> bool {
    text.contains("CHANGE DUE") || has_any_word(text, &["CHANGE"])
}

fn contains_cash_tender_keyword(text: &str) -> bool {
    if contains_strong_price_keyword(text) || contains_change_keyword(text) {
        return false;
    }
    if text.contains("CASH TENDERED") {
        return true;
    }
    if has_any_word(text, &["CASH", "TEND", "TENDER", "TENDERED"]) {
        return true;
    }
    has_any_word(text, &["PAID"]) && !contains_secondary_paid_total(text)
}

fn contains_ignore_total_keyword(text: &str) -> bool {
    if has_any_word(
        text,
        &[
            "SUBTOTAL", "TAX", "TAXES", "SAVINGS", "DISCOUNT", "REWARD", "REWARDS", "CHANGE",
            "FEE", "CASHBACK", "CASH", "TEND", "TENDER", "TENDERED",
        ],
    ) {
        return true;
    }
    if has_any_word(text, &["BALANCE"]) && !text.contains("BALANCE DUE") {
        return true;
    }
    has_any_word(text, &["PAID"]) && !contains_secondary_paid_total(text)
}

fn contains_payment_tender_keyword(text: &str) -> bool {
    has_any_word(
        text,
        &["VISA", "MASTERCARD", "AMEX", "DISCOVER", "DEBIT", "CREDIT"],
    )
}

fn contains_volume_keyword(text: &str) -> bool {
    has_any_word(
        text,
        &[
            "GALLONS", "GALLON", "GALS", "GAL", "LITERS", "LITRES", "LTR", "QTY", "VOLUME", "VOL",
        ],
    )
}

fn contains_strong_price_keyword(text: &str) -> bool {
    if [
        "PRICE/GAL",
        "PRICE/G",
        "PRICE PER GAL",
        "PRICE PER GALLON",
        "$/GAL",
        "$/G",
        "$/L",
        "UNIT PRICE",
        "PPG",
        "PPU",
    ]
    .iter()
    .any(|kw| text.contains(kw))
    {
        return true;
    }
    has_any_word(text, &["PRICE", "RATE"])
}

fn has_any_word(text: &str, words: &[&str]) -> bool {
    text.split(|c: char| !c.is_ascii_alphanumeric())
        .any(|w| words.contains(&w))
}

fn line_is_primarily_date_or_metadata(upper_line: &str) -> bool {
    has_any_word(
        upper_line,
        &[
            "TEL", "PHONE", "FAX", "STORE", "STATION", "INVOICE", "TRAN", "TRANS", "SEQ", "AUTH",
            "APPROVAL", "TRACE", "BATCH", "CARD", "ACCT", "ZIP", "PUMP", "POS",
        ],
    )
}

fn line_mentions_total_or_fuel(upper_line: &str) -> bool {
    contains_total_keyword(upper_line)
        || contains_volume_keyword(upper_line)
        || contains_strong_price_keyword(upper_line)
}

fn parse_decimal_token(raw_tok: &str) -> Option<DecimalCandidate> {
    let mut tok = raw_tok.trim();
    if tok.is_empty() {
        return None;
    }

    if let Some(stripped) = tok.strip_suffix("#9T/GAL") {
        return parse_decimal_core(stripped, true, Some(FieldRole::UnitPrice));
    }

    let mut has_nine_tenths = false;
    if let Some(stripped) = tok.strip_suffix("#9T") {
        has_nine_tenths = true;
        tok = stripped;
    }

    let mut unit_hint = None;
    for (suffix, role) in [
        ("/GALLONS", FieldRole::UnitPrice),
        ("/GALLON", FieldRole::UnitPrice),
        ("/GALS", FieldRole::UnitPrice),
        ("/GAL", FieldRole::UnitPrice),
        ("/LTR", FieldRole::UnitPrice),
        ("/G", FieldRole::UnitPrice),
        ("/L", FieldRole::UnitPrice),
        ("GALLONS", FieldRole::Volume),
        ("GALLON", FieldRole::Volume),
        ("GALS", FieldRole::Volume),
        ("GAL", FieldRole::Volume),
        ("LITERS", FieldRole::Volume),
        ("LITRES", FieldRole::Volume),
        ("LTR", FieldRole::Volume),
        ("G", FieldRole::Volume),
        ("L", FieldRole::Volume),
    ] {
        if let Some(stripped) = tok.strip_suffix(suffix)
            && !stripped.is_empty()
        {
            tok = stripped.trim_end_matches('/');
            unit_hint = Some(role);
            break;
        }
    }

    if let Some(stripped) = tok.strip_suffix("#9T") {
        has_nine_tenths = true;
        tok = stripped;
    }

    parse_decimal_core(tok, has_nine_tenths, unit_hint)
}

fn parse_decimal_core(
    raw: &str,
    has_nine_tenths: bool,
    unit_hint: Option<FieldRole>,
) -> Option<DecimalCandidate> {
    let mut s = raw.trim();
    let has_dollar = s.starts_with('$');
    if has_dollar {
        s = s[1..].trim_start();
    }

    if !s.contains('.') || !s.bytes().any(|b| b.is_ascii_digit()) {
        return None;
    }

    let normalized: String = s
        .chars()
        .map(|c| match c {
            'O' | 'o' => '0',
            'I' | 'l' => '1',
            other => other,
        })
        .collect();

    let (whole_raw, frac_raw) = normalized.split_once('.')?;
    if frac_raw.is_empty() || frac_raw.contains('.') {
        return None;
    }
    if !frac_raw.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }

    let whole_clean = if whole_raw.contains(',') {
        let groups: Vec<&str> = whole_raw.split(',').collect();
        if groups.first().is_none_or(|g| g.is_empty() || g.len() > 3)
            || groups.iter().skip(1).any(|g| g.len() != 3)
        {
            return None;
        }
        groups.concat()
    } else {
        whole_raw.to_owned()
    };

    if whole_clean.is_empty() || !whole_clean.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    if whole_clean.len() > 6 || frac_raw.len() > 4 {
        return None;
    }

    let whole_val = whole_clean.parse::<i64>().ok()?;
    let cents = scale_decimal(whole_val, frac_raw, 2)?;
    let milliunits = scale_decimal(whole_val, frac_raw, 3)?;
    let frac_digits = u8::try_from(frac_raw.len()).unwrap_or(4);

    Some(DecimalCandidate {
        cents,
        milliunits,
        frac_digits,
        has_dollar,
        has_nine_tenths,
        unit_hint,
    })
}

fn scale_decimal(whole: i64, frac: &str, scale: u32) -> Option<i64> {
    let factor = 10_i64.checked_pow(scale)?;
    let bytes = frac.as_bytes();
    let mut frac_val: i64 = 0;

    for idx in 0..(scale as usize) {
        let digit = bytes.get(idx).map_or(0, |b| i64::from(b - b'0'));
        frac_val = frac_val.checked_mul(10)?.checked_add(digit)?;
    }

    if let Some(&round_byte) = bytes.get(scale as usize)
        && round_byte >= b'5'
    {
        frac_val = frac_val.checked_add(1)?;
    }

    whole.checked_mul(factor)?.checked_add(frac_val)
}

fn extract_odometer(lines: &[String]) -> Option<i64> {
    for (idx, line) in lines.iter().enumerate() {
        let upper = line.to_ascii_uppercase();
        if !line_has_odometer_keyword(&upper) {
            continue;
        }

        if let Some(odo) = find_odometer_integer_in_line(&upper) {
            return Some(odo);
        }

        if let Some(next_line) = lines.get(idx + 1)
            && let Some(odo) = find_odometer_integer_in_line(&next_line.to_ascii_uppercase())
        {
            return Some(odo);
        }
    }
    None
}

fn line_has_odometer_keyword(upper: &str) -> bool {
    if upper.contains("PER MILE") || upper.contains("MILES/GAL") {
        return false;
    }
    has_any_word(upper, &["ODO", "ODOMETER", "MILEAGE", "MILES"])
}

fn find_odometer_integer_in_line(upper: &str) -> Option<i64> {
    for tok in split_ocr_tokens(upper) {
        if tok.starts_with('$') || tok.contains('/') || tok.contains(':') || tok.starts_with('#') {
            continue;
        }
        let cleaned_unit = tok
            .trim_end_matches("MILES")
            .trim_end_matches("MILE")
            .trim_end_matches("MI");
        if cleaned_unit.is_empty() || !cleaned_unit.bytes().any(|b| b.is_ascii_digit()) {
            continue;
        }

        let whole_slice = if let Some((w, f)) = cleaned_unit.split_once('.') {
            if f.bytes().all(|b| b == b'0') && !f.is_empty() {
                w
            } else {
                continue;
            }
        } else {
            cleaned_unit
        };

        let normalized: String = whole_slice
            .chars()
            .filter(|c| *c != ',')
            .map(|c| match c {
                'O' => '0',
                'I' | 'L' => '1',
                other => other,
            })
            .collect();

        if normalized.is_empty() || !normalized.bytes().all(|b| b.is_ascii_digit()) {
            continue;
        }
        if let Ok(val) = normalized.parse::<i64>()
            && (0..=99_999_999).contains(&val)
        {
            return Some(val);
        }
    }
    None
}

fn extract_date(lines: &[String]) -> Option<String> {
    let mut best_priority = -1;
    let mut best_date: Option<String> = None;

    for line in lines {
        let upper = line.to_ascii_uppercase();
        let priority = if has_any_word(&upper, &["DATE", "TIME", "DATETIME"]) {
            2
        } else {
            1
        };

        if let Some(found) = find_date_in_line(&upper)
            && priority > best_priority
        {
            best_priority = priority;
            best_date = Some(found);
        }
    }

    best_date
}

fn find_date_in_line(upper_line: &str) -> Option<String> {
    let tokens = split_ocr_tokens(upper_line);

    for tok in &tokens {
        let normalized = normalize_ocr_date_token(tok);
        if let Some(date_str) = parse_numeric_date_token(&normalized) {
            return Some(date_str);
        }
    }

    for window in tokens.windows(3) {
        if let Some(date_str) = parse_named_month_triplet(&window[0], &window[1], &window[2]) {
            return Some(date_str);
        }
    }

    None
}

fn normalize_ocr_date_token(raw: &str) -> String {
    let mut s = raw.trim();
    if let Some((date_part, _time_part)) = s.split_once('T') {
        s = date_part;
    }
    if !s.bytes().any(|b| b.is_ascii_digit()) {
        return s.to_owned();
    }
    s.chars()
        .map(|c| match c {
            'O' => '0',
            'I' | 'L' => '1',
            other => other,
        })
        .collect()
}

fn parse_numeric_date_token(tok: &str) -> Option<String> {
    let sep = if tok.contains('/') {
        '/'
    } else if tok.contains('-') {
        '-'
    } else {
        return None;
    };

    let parts: Vec<&str> = tok.split(sep).collect();
    if parts.len() != 3
        || !parts
            .iter()
            .all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()))
    {
        return None;
    }

    let (y, m, d) = if parts[0].len() == 4 && parts[1].len() <= 2 && parts[2].len() <= 2 {
        (
            parts[0].parse::<i32>().ok()?,
            parts[1].parse::<u32>().ok()?,
            parts[2].parse::<u32>().ok()?,
        )
    } else if (1..=2).contains(&parts[0].len()) && (1..=2).contains(&parts[1].len()) {
        let year = match parts[2].len() {
            4 => parts[2].parse::<i32>().ok()?,
            2 => {
                let yy = parts[2].parse::<i32>().ok()?;
                if yy <= 69 { 2000 + yy } else { 1900 + yy }
            }
            _ => return None,
        };
        (
            year,
            parts[0].parse::<u32>().ok()?,
            parts[1].parse::<u32>().ok()?,
        )
    } else {
        return None;
    };

    if !(1990..=2100).contains(&y) {
        return None;
    }

    let date = NaiveDate::from_ymd_opt(y, m, d)?;
    Some(date.format("%Y-%m-%d").to_string())
}

fn parse_named_month_triplet(a: &str, b: &str, c: &str) -> Option<String> {
    if let Some(month) = parse_month_name(a)
        && let (Ok(day), Ok(year)) = (b.trim_end_matches(',').parse::<u32>(), c.parse::<i32>())
        && (1990..=2100).contains(&year)
        && let Some(date) = NaiveDate::from_ymd_opt(year, month, day)
    {
        return Some(date.format("%Y-%m-%d").to_string());
    }

    if let Some(month) = parse_month_name(b)
        && let (Ok(day), Ok(year)) = (a.parse::<u32>(), c.parse::<i32>())
        && (1990..=2100).contains(&year)
        && let Some(date) = NaiveDate::from_ymd_opt(year, month, day)
    {
        return Some(date.format("%Y-%m-%d").to_string());
    }

    None
}

fn parse_month_name(raw: &str) -> Option<u32> {
    match raw.trim_matches(',').trim_matches('.') {
        "JAN" | "JANUARY" => Some(1),
        "FEB" | "FEBRUARY" => Some(2),
        "MAR" | "MARCH" => Some(3),
        "APR" | "APRIL" => Some(4),
        "MAY" => Some(5),
        "JUN" | "JUNE" => Some(6),
        "JUL" | "JULY" => Some(7),
        "AUG" | "AUGUST" => Some(8),
        "SEP" | "SEPT" | "SEPTEMBER" => Some(9),
        "OCT" | "OCTOBER" => Some(10),
        "NOV" | "NOVEMBER" => Some(11),
        "DEC" | "DECEMBER" => Some(12),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn block(
        text: &str,
        x_milli: i32,
        y_milli: i32,
        width_milli: i32,
        height_milli: i32,
    ) -> OcrTextBlock {
        OcrTextBlock {
            text: text.to_owned(),
            x_milli,
            y_milli,
            width_milli,
            height_milli,
            confidence_milli: 950,
        }
    }

    #[test]
    fn parses_gas_pump_lcd_with_nine_tenths_pricing_and_consistent_math() {
        let pump_text = "\
            THIS SALE\n\
            $ 48.72\n\
            GALLONS\n\
            13.924\n\
            PRICE PER GALLON\n\
            $3.49 9/10\n\
        ";

        let parsed = parse_fuel_receipt(pump_text);
        assert_eq!(parsed.total_cost_cents, Some(4_872));
        assert_eq!(parsed.volume_milliunits, Some(13_924));
        assert_eq!(parsed.unit_price_milliunits, Some(3_499));
        assert_eq!(parsed.math_consistent, Some(true));
        assert_eq!(parsed.odometer, None);
        assert_eq!(parsed.date, None);
    }

    #[test]
    fn parses_thermal_station_receipt_with_date_odometer_tax_and_subtotal() {
        let receipt = "\
            EXXON #4102\n\
            1234 MAIN ST\n\
            TEL 555-867-5309\n\
            DATE: 03/15/2026 14:22\n\
            PUMP #04\n\
            REG UNL  12.500 GAL @ $3.599/GAL  $44.99\n\
            SUBTOTAL  $44.99\n\
            TAX       $0.00\n\
            TOTAL SALE $44.99\n\
            VISA ****4242\n\
            ODO: 45,120 MI\n\
        ";

        let parsed = parse_fuel_receipt(receipt);
        assert_eq!(parsed.total_cost_cents, Some(4_499));
        assert_eq!(parsed.volume_milliunits, Some(12_500));
        assert_eq!(parsed.unit_price_milliunits, Some(3_599));
        assert_eq!(parsed.odometer, Some(45_120));
        assert_eq!(parsed.date.as_deref(), Some("2026-03-15"));
        assert_eq!(parsed.math_consistent, Some(true));
    }

    #[test]
    fn prefers_post_tax_total_charged_over_subtotal_and_computes_effective_price() {
        let post_tax_receipt = "\
            COSTCO GAS #481\n\
            DATE 04/12/2026\n\
            REG UNL 12.500 GAL @ $3.600/GAL $45.00\n\
            SUBTOTAL $45.00\n\
            TAX $3.75\n\
            AMOUNT CHARGED $48.75\n\
            ODO 64,210\n\
        ";

        let parsed = parse_fuel_receipt(post_tax_receipt);
        assert_eq!(parsed.total_cost_cents, Some(4_875));
        assert_eq!(parsed.volume_milliunits, Some(12_500));
        assert_eq!(parsed.odometer, Some(64_210));
        assert_eq!(parsed.date.as_deref(), Some("2026-04-12"));
        assert_eq!(parsed.math_consistent, Some(true));
        assert_eq!(
            effective_unit_price_milliunits(
                parsed.total_cost_cents.expect("total"),
                parsed.volume_milliunits.expect("volume")
            ),
            Some(3_900)
        );
    }

    #[test]
    fn parses_ocr_noise_spacing_and_digit_lookalikes() {
        let noisy_consistent = "\
            DATE O3/O8/26\n\
            SALE AMT $ 42 . 01\n\
            GALLONS: 11.OO0 GAL\n\
            $/G: 3.81 9/10\n\
            ODOMETER 102,45O\n\
        ";

        let parsed = parse_fuel_receipt(noisy_consistent);
        assert_eq!(parsed.total_cost_cents, Some(4_201));
        assert_eq!(parsed.volume_milliunits, Some(11_000));
        assert_eq!(parsed.unit_price_milliunits, Some(3_819));
        assert_eq!(parsed.odometer, Some(102_450));
        assert_eq!(parsed.date.as_deref(), Some("2026-03-08"));
        assert_eq!(parsed.math_consistent, Some(true));
    }

    #[test]
    fn detects_math_mismatch_when_extracted_fields_disagree_by_more_than_two_cents() {
        let mismatch = "\
            TOTAL $48.72\n\
            GALLONS 18.924\n\
            PRICE/GAL $3.499\n\
        ";

        let parsed = parse_fuel_receipt(mismatch);
        assert_eq!(parsed.total_cost_cents, Some(4_872));
        assert_eq!(parsed.volume_milliunits, Some(18_924));
        assert_eq!(parsed.unit_price_milliunits, Some(3_499));
        assert_eq!(parsed.math_consistent, Some(false));
    }

    #[test]
    fn accepts_rounding_within_two_cent_tolerance() {
        let text = "\
            TOTAL $35.01\n\
            10.000 GAL @ $3.499/GAL\n\
        ";
        let parsed = parse_fuel_receipt(text);
        assert_eq!(parsed.math_consistent, Some(true));
    }

    #[test]
    fn infers_missing_third_field_when_two_present_and_leaves_math_consistent_none() {
        let total_and_vol = "TOTAL $45.00\nGALLONS 12.500\n";
        let p1 = parse_fuel_receipt(total_and_vol);
        assert_eq!(p1.total_cost_cents, Some(4_500));
        assert_eq!(p1.volume_milliunits, Some(12_500));
        assert_eq!(p1.unit_price_milliunits, Some(3_600));
        assert_eq!(p1.math_consistent, None);

        let vol_and_price = "12.500 GAL @ $3.600/GAL\n";
        let p2 = parse_fuel_receipt(vol_and_price);
        assert_eq!(p2.total_cost_cents, Some(4_500));
        assert_eq!(p2.volume_milliunits, Some(12_500));
        assert_eq!(p2.unit_price_milliunits, Some(3_600));
        assert_eq!(p2.math_consistent, None);

        let total_and_price = "SALE $45.00\nPRICE/G $3.600\n";
        let p3 = parse_fuel_receipt(total_and_price);
        assert_eq!(p3.total_cost_cents, Some(4_500));
        assert_eq!(p3.volume_milliunits, Some(12_500));
        assert_eq!(p3.unit_price_milliunits, Some(3_600));
        assert_eq!(p3.math_consistent, None);
    }

    #[test]
    fn parses_bare_unlabeled_pump_lcd_numbers_and_named_dates() {
        let bare_lcd = "\
            48.72\n\
            13.924\n\
            3.499\n\
            MAR 15, 2026\n\
        ";
        let parsed = parse_fuel_receipt(bare_lcd);
        assert_eq!(parsed.total_cost_cents, Some(4_872));
        assert_eq!(parsed.volume_milliunits, Some(13_924));
        assert_eq!(parsed.unit_price_milliunits, Some(3_499));
        assert_eq!(parsed.date.as_deref(), Some("2026-03-15"));
        assert_eq!(parsed.math_consistent, Some(true));
    }

    #[test]
    fn handles_single_field_or_empty_input_gracefully() {
        let empty = parse_fuel_receipt("   \n  ");
        assert_eq!(
            empty,
            ParsedFuelReceipt {
                total_cost_cents: None,
                volume_milliunits: None,
                unit_price_milliunits: None,
                odometer: None,
                date: None,
                math_consistent: None,
            }
        );
        assert_eq!(parse_fuel_receipt_blocks(&[]), empty);

        let total_only = parse_fuel_receipt("AMOUNT $52.40\n2026-04-01");
        assert_eq!(total_only.total_cost_cents, Some(5_240));
        assert_eq!(total_only.volume_milliunits, None);
        assert_eq!(total_only.unit_price_milliunits, None);
        assert_eq!(total_only.date.as_deref(), Some("2026-04-01"));
        assert_eq!(total_only.math_consistent, None);
    }

    #[test]
    fn spatial_solver_isolates_primary_sale_and_matching_grade_from_pump_noise() {
        // Large primary display above, small promo banner, 4 grade buttons below where 89 ($3.899)
        // satisfies 13.439 * 3.899 = 52.3986 -> $52.40.
        let blocks = vec![
            block("EXXON REWARDS SAVE $0.10/GAL", 120, 910, 620, 28),
            block("BUY 2 DRINKS FOR $4.00", 140, 870, 480, 24),
            block("THIS SALE", 180, 795, 210, 34),
            block("$", 190, 675, 40, 95),
            block("52.40", 240, 665, 310, 125),
            block("GALLONS", 180, 590, 200, 32),
            block("13.439", 240, 495, 300, 108),
            block("87 REGULAR", 60, 315, 160, 28),
            block("$3.59", 60, 250, 110, 42),
            block("9/10", 175, 260, 45, 22),
            block("89 PLUS", 290, 315, 140, 28),
            block("$3.89", 290, 250, 110, 42),
            block("9/10", 405, 260, 45, 22),
            block("93 SUPREME", 520, 315, 170, 28),
            block("$4.19 9/10", 520, 250, 165, 42),
            block("DIESEL", 750, 315, 130, 28),
            block("$3.99 9/10", 750, 250, 165, 42),
        ];

        let parsed = parse_fuel_receipt_blocks(&blocks);
        assert_eq!(parsed.total_cost_cents, Some(5_240));
        assert_eq!(parsed.volume_milliunits, Some(13_439));
        assert_eq!(parsed.unit_price_milliunits, Some(3_899));
        assert_eq!(parsed.math_consistent, Some(true));
        assert_eq!(effective_unit_price_milliunits(5_240, 13_439), Some(3_899));
    }

    #[test]
    fn spatial_solver_pairs_labels_in_all_four_cardinal_directions() {
        // Left label (`Purchase $`), Right label (`GAL`), Below label (`GALLONS`), Above label (`PRICE/GAL`).
        let blocks = vec![
            block("Purchase $", 80, 740, 220, 36),
            block("40.00", 520, 725, 290, 96),
            block("10.529", 220, 560, 300, 96),
            block("GAL", 600, 580, 110, 36),
            block("PRICE/GAL", 220, 390, 240, 32),
            block("3.799", 220, 310, 220, 64),
        ];
        let parsed = parse_fuel_receipt_blocks(&blocks);
        assert_eq!(parsed.total_cost_cents, Some(4_000));
        assert_eq!(parsed.volume_milliunits, Some(10_529));
        assert_eq!(parsed.unit_price_milliunits, Some(3_799));
        assert_eq!(parsed.math_consistent, Some(true));

        // Bottom-labeled numbers (`40.00` above `THIS SALE $`, `23.683` above `GALLONS`).
        let bottom_labeled = vec![
            block("40.00", 240, 720, 420, 120),
            block("THIS SALE $", 240, 655, 310, 36),
            block("23.683", 240, 470, 440, 115),
            block("GALLONS", 240, 405, 240, 34),
        ];
        let parsed_bottom = parse_fuel_receipt_blocks(&bottom_labeled);
        assert_eq!(parsed_bottom.total_cost_cents, Some(4_000));
        assert_eq!(parsed_bottom.volume_milliunits, Some(23_683));
        assert_eq!(parsed_bottom.unit_price_milliunits, None);
        assert_eq!(parsed_bottom.math_consistent, None);
        assert_eq!(effective_unit_price_milliunits(4_000, 23_683), Some(1_689));
    }

    #[test]
    fn dual_register_lcd_heuristic_pairs_unlabeled_stacked_totals_when_implied_price_plausible() {
        // Washed-out labels: only prominent 2-decimal total stacked over 3-decimal gallons.
        let blocks = vec![
            block("40.00", 250, 700, 390, 118),
            block("23.683", 250, 500, 420, 118),
        ];
        let parsed = parse_fuel_receipt_blocks(&blocks);
        assert_eq!(parsed.total_cost_cents, Some(4_000));
        assert_eq!(parsed.volume_milliunits, Some(23_683));
        assert_eq!(parsed.unit_price_milliunits, None);
        assert_eq!(parsed.math_consistent, None);
    }

    #[test]
    fn spatial_solver_accepts_grade_within_five_cents_and_leaves_unmatched_grades_none() {
        // 10.540 * 3.799 = $40.041 -> diff 4 cents <= 5 cent grade tolerance.
        let within_five_cents = vec![
            block("Purchase $", 90, 715, 230, 36),
            block("40.00", 560, 690, 290, 98),
            block("Gallons", 90, 545, 195, 36),
            block("10.540", 530, 520, 320, 98),
            block("3.799", 95, 240, 170, 42),
            block("4.099", 415, 240, 170, 42),
            block("4.299", 735, 240, 170, 42),
        ];
        let matched = parse_fuel_receipt_blocks(&within_five_cents);
        assert_eq!(matched.total_cost_cents, Some(4_000));
        assert_eq!(matched.volume_milliunits, Some(10_540));
        assert_eq!(matched.unit_price_milliunits, Some(3_799));
        assert_eq!(matched.math_consistent, Some(true));

        // 24.098 gal @ none of {4.899, 5.099, 5.259} -> leave unit price None.
        let unmatched = vec![
            block("Sale $", 100, 710, 185, 38),
            block("119.50", 520, 685, 350, 102),
            block("Gallons", 100, 540, 205, 38),
            block("24.098", 520, 515, 350, 102),
            block("4.899", 95, 235, 175, 42),
            block("5.099", 410, 235, 175, 42),
            block("5.259", 725, 235, 175, 42),
        ];
        let no_ppg = parse_fuel_receipt_blocks(&unmatched);
        assert_eq!(no_ppg.total_cost_cents, Some(11_950));
        assert_eq!(no_ppg.volume_milliunits, Some(24_098));
        assert_eq!(no_ppg.unit_price_milliunits, None);
        assert_eq!(no_ppg.math_consistent, None);
        assert_eq!(effective_unit_price_milliunits(11_950, 24_098), Some(4_959));
    }

    #[test]
    fn effective_unit_price_uses_half_up_integer_rounding() {
        // 4875 * 10000 / 12500 = 3900 exact
        assert_eq!(effective_unit_price_milliunits(4_875, 12_500), Some(3_900));
        // 5000 * 10000 / 13000 = 3846.1538... -> 3846
        assert_eq!(effective_unit_price_milliunits(5_000, 13_000), Some(3_846));
        // 1000 * 10000 / 3000 = 3333.333... -> 3333; 2000 / 3000 -> 6666.66... -> 6667
        assert_eq!(effective_unit_price_milliunits(2_000, 3_000), Some(6_667));
        assert_eq!(effective_unit_price_milliunits(0, 10_000), None);
        assert_eq!(effective_unit_price_milliunits(4_500, 0), None);
    }

    #[test]
    fn spatial_solver_pairs_wide_bezel_dollar_without_stealing_explicit_labels() {
        let blocks = vec![
            block("$", 65, 760, 40, 120),
            block("40.00", 420, 745, 360, 130),
            block("THIS SALE", 180, 665, 220, 32),
            block("GALLONS", 180, 560, 200, 32),
            block("23.683", 380, 480, 380, 120),
        ];
        let parsed = parse_fuel_receipt_blocks(&blocks);
        assert_eq!(parsed.total_cost_cents, Some(4_000));
        assert_eq!(parsed.volume_milliunits, Some(23_683));
        assert_eq!(parsed.unit_price_milliunits, None);

        // Even with wide label `THIS SALE` spanning left of `40.00`, padded overlap pairs it cleanly.
        let wide_label = vec![
            block("40.00", 450, 740, 310, 118),
            block("THIS SALE", 150, 675, 450, 32),
            block("23.683", 430, 500, 340, 118),
            block("GALLONS", 170, 435, 320, 32),
        ];
        let parsed_wide = parse_fuel_receipt_blocks(&wide_label);
        assert_eq!(parsed_wide.total_cost_cents, Some(4_000));
        assert_eq!(parsed_wide.volume_milliunits, Some(23_683));
    }

    #[test]
    fn stacked_dual_register_fallback_recovers_stacked_pair_across_wide_ppg_band() {
        // Unlabeled dual registers where implied PPG is $0.95/gal (950)
        let low_ppg = vec![
            block("19.00", 250, 720, 360, 115),
            block("20.000", 250, 520, 380, 115),
        ];
        let parsed_low = parse_fuel_receipt_blocks(&low_ppg);
        assert_eq!(parsed_low.total_cost_cents, Some(1_900));
        assert_eq!(parsed_low.volume_milliunits, Some(20_000));
        assert_eq!(effective_unit_price_milliunits(1_900, 20_000), Some(950));

        // Even if a lower noise block exists, fallback recovers stacked `t.row_idx < v.row_idx`.
        let stacked_with_noise = vec![
            block("50.00", 260, 760, 340, 115),
            block("12.500", 260, 580, 360, 115),
            block("CASH PRICE $99.99", 100, 220, 420, 45),
        ];
        let parsed_noise = parse_fuel_receipt_blocks(&stacked_with_noise);
        assert_eq!(parsed_noise.total_cost_cents, Some(5_000));
        assert_eq!(parsed_noise.volume_milliunits, Some(12_500));
    }

    #[test]
    fn seven_segment_single_digit_repair_fixes_unique_lookalike_and_keeps_ambiguous() {
        // 13.439 * 3.899 = 52.3986 -> 52.40; LCD misreads '4' as '0' (`52.00`)
        let raw_misread = "THIS SALE $52.00\nGALLONS 13.439\nPRICE/GAL $3.899";
        let repaired = parse_fuel_receipt(raw_misread);
        assert_eq!(repaired.total_cost_cents, Some(5_240));
        assert_eq!(repaired.volume_milliunits, Some(13_439));
        assert_eq!(repaired.unit_price_milliunits, Some(3_899));
        assert_eq!(repaired.math_consistent, Some(true));

        // Same repair via spatial blocks
        let blocks = vec![
            block("THIS SALE", 180, 780, 200, 32),
            block("$52.00", 220, 680, 320, 110),
            block("GALLONS", 180, 560, 200, 32),
            block("13.439", 220, 470, 320, 110),
            block("PRICE/GAL", 180, 350, 220, 32),
            block("3.899", 220, 270, 200, 55),
        ];
        let repaired_blocks = parse_fuel_receipt_blocks(&blocks);
        assert_eq!(repaired_blocks.total_cost_cents, Some(5_240));
        assert_eq!(repaired_blocks.volume_milliunits, Some(13_439));
        assert_eq!(repaired_blocks.math_consistent, Some(true));

        // Genuine mismatch that cannot be fixed by a single 7-segment lookalike stays false.
        let unfixable = "THIS SALE $61.23\nGALLONS 10.000\nPRICE/GAL $3.899";
        let kept = parse_fuel_receipt(unfixable);
        assert_eq!(kept.total_cost_cents, Some(6_123));
        assert_eq!(kept.volume_milliunits, Some(10_000));
        assert_eq!(kept.unit_price_milliunits, Some(3_899));
        assert_eq!(kept.math_consistent, Some(false));
    }

    #[test]
    fn cash_tender_and_change_never_override_purchase_total() {
        let receipt = "\
            SHELL #401\n\
            6.585 GAL @ $2.999/GAL\n\
            TOTAL 19.75\n\
            CASH 20.00\n\
            CHANGE 0.25\n\
        ";
        let parsed = parse_fuel_receipt(receipt);
        assert_eq!(parsed.total_cost_cents, Some(1_975));
        assert_eq!(parsed.volume_milliunits, Some(6_585));

        let cash_tendered = "\
            FUEL TOTAL $19.75\n\
            CASH TENDERED $20.00\n\
            CHANGE DUE $0.25\n\
        ";
        assert_eq!(
            parse_fuel_receipt(cash_tendered).total_cost_cents,
            Some(1_975)
        );

        let balance_due = "\
            BALANCE DUE $19.75\n\
            TENDER $20.00\n\
            PAID $20.00\n\
            CHANGE $0.25\n\
        ";
        assert_eq!(
            parse_fuel_receipt(balance_due).total_cost_cents,
            Some(1_975)
        );

        // Even when TOTAL label is unreadable/missing, cash - change derives exact total.
        let missing_total_label = "\
            GALLONS 6.585\n\
            CASH TENDERED $20.00\n\
            CHANGE DUE $0.25\n\
        ";
        let derived = parse_fuel_receipt(missing_total_label);
        assert_eq!(derived.total_cost_cents, Some(1_975));
        assert_eq!(derived.volume_milliunits, Some(6_585));

        // Spatial block layout with stacked/two-column cash & change.
        let blocks = vec![
            block("TOTAL", 120, 560, 180, 30),
            block("19.75", 700, 560, 160, 30),
            block("CASH", 120, 490, 160, 36),
            block("20.00", 700, 490, 160, 36),
            block("CHANGE", 120, 430, 180, 28),
            block("0.25", 720, 430, 140, 28),
            block("6.585 GAL", 120, 640, 260, 30),
        ];
        let parsed_blocks = parse_fuel_receipt_blocks(&blocks);
        assert_eq!(parsed_blocks.total_cost_cents, Some(1_975));
        assert_eq!(parsed_blocks.volume_milliunits, Some(6_585));
    }
}
