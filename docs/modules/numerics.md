# Module `check.numerics` (`import check.numerics`)

**Priority:** P2 · **Layer:** 1 · **Error codes:** `40400..40499`

Explicit-policy floating-point comparison (`NumericMode`, `Tolerance`,
`UlpDistance`), overflow-safe scalar and slice error diagnostics
(`CompareReport`, `ErrorReport`), independent high-precision compensated
reference `Oracle` adapters (`kernels.numeric` + `kernels.stats`),
ill-conditioned stress corpora, and metamorphic numerical verification.

## Imports

`base.errors`, `kernels`, `kernels.numeric`, `math`.

## Constants & Error Codes (`40400..40499`)

```v
pub const max_backend_label_len = 48

pub const err_invalid_config = 40401       // .invalid_input
pub const err_uninitialized = 40402        // .invalid_input
pub const err_invalid_tolerance = 40403    // .invalid_input
pub const err_invalid_mode = 40404         // .invalid_input
pub const err_length_mismatch = 40405      // .invalid_input
pub const err_empty_input = 40406          // .invalid_input
pub const err_non_finite_rejected = 40407  // .invalid_input
pub const err_invalid_oracle = 40408       // .invalid_input
pub const err_buffer_too_small = 40409     // .invalid_input
```

## Public API

### 1. Explicit `NumericMode` & `Tolerance` (Value Types, 0 Heap Allocations)

Zero values (`NumericMode{}`, `Tolerance{}`) have `.unset` policies and fail
closed (`err_invalid_mode` / `err_invalid_tolerance`). No global epsilon exists.

```v
pub enum NanMatchPolicy {
	unset
	reject
	never_equal
	equal_any_nan
}

pub enum InfMatchPolicy {
	unset
	reject
	exact_signed_inf
}

pub enum SignedZeroPolicy {
	unset
	ignore_sign
	strict_sign
}

pub enum SubnormalPolicy {
	unset
	ieee_exact
	flush_to_zero
}

pub struct NumericMode {
pub:
	nan_policy       NanMatchPolicy
	inf_policy       InfMatchPolicy
	signed_zero      SignedZeroPolicy
	subnormal_policy SubnormalPolicy
}

pub fn strict_ieee_mode() NumericMode
pub fn allow_nan_equal_mode() NumericMode
pub fn reject_non_finite_mode() NumericMode
pub fn (m NumericMode) validate() !

pub enum ToleranceRule {
	unset
	exact_bits
	abs_only
	rel_only
	abs_or_rel
	abs_plus_rel
	ulp_only
	abs_or_ulp
}

pub enum RelScale {
	unset
	reference_abs
	max_abs
}

pub struct Tolerance {
pub:
	rule      ToleranceRule
	rel_scale RelScale
	abs_tol   f64
	rel_tol   f64
	max_ulps  u64
}

pub fn tol_exact() Tolerance
pub fn tol_abs(abs_tol f64) !Tolerance
pub fn tol_rel(rel_tol f64, scale RelScale) !Tolerance
pub fn tol_abs_or_rel(abs_tol f64, rel_tol f64, scale RelScale) !Tolerance
pub fn tol_abs_plus_rel(abs_tol f64, rel_tol f64, scale RelScale) !Tolerance
pub fn tol_ulp(max_ulps u64) !Tolerance
pub fn tol_abs_or_ulp(abs_tol f64, max_ulps u64) !Tolerance
pub fn (t Tolerance) validate() !
```

- **Convenience presets:**
  - `strict_ieee_mode()`: `.never_equal`, `.exact_signed_inf`, `.strict_sign`, `.ieee_exact`.
  - `allow_nan_equal_mode()`: `.equal_any_nan`, `.exact_signed_inf`, `.ignore_sign`, `.ieee_exact`.
  - `reject_non_finite_mode()`: `.reject`, `.reject`, `.ignore_sign`, `.ieee_exact`.
- **Tolerance validation (`err_invalid_tolerance` `40403`):**
  - Rejects `rule == .unset`, negative or non-finite `abs_tol`/`rel_tol`.
  - Requires `rel_scale != .unset` iff `rule in [.rel_only, .abs_or_rel, .abs_plus_rel]`,
    and requires `rel_scale == .unset` for all non-relative rules (`exact_bits`,
    `abs_only`, `ulp_only`, `abs_or_ulp`).
  - Rejects non-zero unused parameters (e.g. `abs_tol != 0` on `.exact_bits` or
    `.ulp_only`, `max_ulps != 0` on `.abs_only`).

### 2. Normative 4-Step IEEE 754 Evaluation Precedence

Both `compare` (`f64`) and `compare_f32` (`f32`, operating on native 32-bit
IEEE 754 bits before formatting diagnostics!) evaluate in strict order:

1. **Raw classification:** Classify `NaN` (exponent all 1s, mantissa != 0) and
   `+-Inf` (exponent all 1s, mantissa == 0) on raw IEEE bits.
2. **Rejection / FTZ normalization:** If either operand is `NaN` under `.reject`
   or `Inf` under `.reject`, fail closed with `err_non_finite_rejected`
   (`40407`). Otherwise, if `subnormal_policy == .flush_to_zero`, flush any
   subnormal (`0 < mag < min_normal_bits`) to signed zero preserving its sign
   bit (`-min_subnormal -> -0.0`, `+min_subnormal -> +0.0`).
3. **Special-value resolution:**
   - **Any `NaN`:** `.never_equal` -> `failed(.nan_mismatch)`; `.equal_any_nan`
     -> `passed(.none_ok)` iff both operands are `NaN` (any sign/payload,
     including under `.exact_bits`), else `failed(.nan_mismatch)`.
   - **Any `Inf`:** `.exact_signed_inf` -> `passed(.none_ok)` iff both are `+Inf`
     or both are `-Inf`, else `failed(.inf_mismatch)`.
   - **Both zero (`+0.0` / `-0.0` after FTZ):** If signs differ and
     `signed_zero == .strict_sign`, ALWAYS `failed(.signed_zero_mismatch)`
     (regardless of `abs_tol` or `max_ulps`); under `.ignore_sign`,
     `passed(.none_ok)` with `ulp.distance == 0` and `ulp.signed_zero_diff == true`.
4. **Finite real-number rule evaluation (zero-overflow common scaling):**
   - `.exact_bits`: passes iff normalized bits are identical (with `+-0.0`
     already settled in Step 3).
   - Relative/absolute rules (`abs_only`, `rel_only`, `abs_or_rel`,
     `abs_plus_rel`, `abs_or_ulp`): scale both sides by a common exact power of
     two `2^-shift` via `math.ldexp` before subtracting or multiplying by
     `rel_tol`, so extreme finite values (e.g. `+1.5e308` vs `-1.5e308`,
     `rel_tol = 1.5`) NEVER overflow to `Inf <= Inf`! Under `.rel_only` with
     `reference == 0.0` and `actual != 0.0` under `.reference_abs`, comparison
     fails cleanly with `.rel_exceeded` and `rel_err = +Inf`.

### 3. IEEE 754 `UlpDistance` & Scalar Comparison

```v
pub enum UlpDomain {
	unset
	same_sign_finite
	cross_zero_finite
	non_finite
	nan
}

pub struct UlpDistance {
pub:
	distance         u64
	domain           UlpDomain
	crosses_zero     bool
	signed_zero_diff bool
	valid            bool
}

pub fn ulp_distance_f64(a f64, b f64, mode NumericMode) !UlpDistance
pub fn ulp_distance_f32(a f32, b f32, mode NumericMode) !UlpDistance

pub enum MismatchReason {
	unset
	none_ok
	abs_exceeded
	rel_exceeded
	ulp_exceeded
	nan_mismatch
	inf_mismatch
	signed_zero_mismatch
	exact_bits_mismatch
	order_violated
}

pub struct CompareReport {
pub:
	passed    bool
	reason    MismatchReason
	actual    f64
	reference f64
	abs_err   f64
	rel_err   f64
	ulp       UlpDistance
}

pub fn compare(actual f64, reference f64, tol Tolerance, mode NumericMode) !CompareReport
pub fn compare_f32(actual f32, reference f32, tol Tolerance, mode NumericMode) !CompareReport
```

- Zero value `CompareReport{}` has `passed == false` and `reason == .unset`.

### 4. Backends, Slice Diagnostics, Oracles, and Metamorphic Testing

```v
pub struct BackendLabel {
	buf [48]u8
	n   u8
}

pub fn new_backend_label(name string) !BackendLabel
pub fn (b BackendLabel) is_valid() bool
pub fn (b BackendLabel) len() int
pub fn (b BackendLabel) equals_str(s string) bool
pub fn (b BackendLabel) copy_into(mut dst []u8) !int

pub struct ErrorReport {
pub:
	total_count              int
	passed_count             int
	failed_count             int
	passed                   bool
	worst_index              int
	worst_actual             f64
	worst_reference          f64
	worst_reason             MismatchReason
	max_abs_err              f64
	max_rel_err              f64
	max_ulp                  u64
	mean_abs_err             f64
	rms_err                  f64
	overflowed_abs_err_count int
	non_finite_mismatches    int
	signed_zero_mismatches   int
	actual_backend           BackendLabel
	reference_backend        BackendLabel
}

pub fn compare_slices(actual []f64, reference []f64, tol Tolerance, mode NumericMode, actual_backend BackendLabel, reference_backend BackendLabel) !ErrorReport

pub type ScalarOracleFn = fn (x f64, user_data voidptr) !f64

pub struct Oracle {
	lbl         BackendLabel
	eval_fn     ScalarOracleFn = unsafe { nil }
	user_data   voidptr
	initialized bool
}

pub fn new_oracle(label BackendLabel, eval_fn ScalarOracleFn, user_data voidptr) !Oracle
pub fn (o Oracle) is_valid() bool
pub fn (o Oracle) backend() BackendLabel
pub fn compare_with_oracle(inputs []f64, actual_fn ScalarOracleFn, actual_ud voidptr, actual_backend BackendLabel, oracle Oracle, tol Tolerance, mode NumericMode) !ErrorReport

pub fn oracle_sum_f64(values []f64, policy kernels.NanPolicy) !f64
pub fn oracle_dot_f64(a []f64, b []f64, policy kernels.NanPolicy) !f64

pub enum IllConditionedKind {
	unset
	catastrophic_cancellation
	subnormal_ladder
	special_values
	ulp_neighborhood
}

pub fn ill_conditioned_corpus_into(kind IllConditionedKind, mut dst []f64) !int

pub enum MetamorphicRelation {
	unset
	equal
	negated
	monotone_non_decreasing_strict
	monotone_non_decreasing_tol
}

pub struct MetamorphicReport {
pub:
	total_cases       int
	passed_cases      int
	failed_cases      int
	passed            bool
	worst_index       int
	worst_base        f64
	worst_transformed f64
	worst_reason      MismatchReason
	max_abs_err       f64
	max_ulp           u64
}

pub fn check_metamorphic_f64(inputs []f64, transform ScalarOracleFn, eval ScalarOracleFn, relation MetamorphicRelation, tol Tolerance, mode NumericMode, user_data voidptr) !MetamorphicReport
```

- **Overflow-safe single-pass exact aggregates:** `compare_slices` and
  `compare_with_oracle` evaluate each input in a single pass (invoking
  `actual_fn` and `oracle.eval_fn` exactly once per input) and accumulate
  finite FTZ-normalized `|a - r|` and `(a - r)^2` directly into fixed-width
  stack Kulisch integer superaccumulators (`[36]u64` in units of `2^-1074` and
  `[70]u64` in units of `2^-2148`, 0 heap allocations) finalized by exact
  binary search over the 63-bit IEEE-754 binary64 lattice. Both `mean_abs_err`
  and `rms_err` are **order-independent and 0-ULP correctly rounded**
  (round-to-nearest ties-to-even) across the entire finite binary64 domain —
  including extreme opposite-sign pairs whose raw subtraction overflows `f64`
  (e.g. `[1e308, 0, 0, 0]` vs `[-1e308, 0, 0, 0]` yielding `mean_abs_err ==
  5e307` and `rms_err == 1e308`, while per-element `CompareReport.abs_err` and
  `ErrorReport.max_abs_err` still saturate to `+Inf`, signaled by
  `overflowed_abs_err_count`), exact `DBL_MAX` / `+Inf` overflow-midpoint
  classification (`T_ovf = (1 - 2^-54) * 2^1024`; finite slices whose true
  aggregate reaches `>= T_ovf`, such as a single `[DBL_MAX]` vs `[-DBL_MAX]`
  pair, round to `+Inf`), subnormal midpoints, and FTZ normalization.
- **Metamorphic rules:**
  - Rejects empty `inputs` with `err_empty_input` (`40406`).
  - Finite order comparisons under `.monotone_non_decreasing_strict` and
    `.monotone_non_decreasing_tol` evaluate outputs after applying
    `mode.subnormal_policy` (`flush_to_zero` flushes subnormals to signed zero
    before testing `transformed_eff >= base_eff`).
  - `.monotone_non_decreasing_strict` requires `tol.rule == .exact_bits`
    (no hidden slack!), fails on `NaN` with `.nan_mismatch` (or
    `err_non_finite_rejected` under `.reject`), and fails whenever
    `transformed_eff < base_eff` with `.order_violated`.
  - `.monotone_non_decreasing_tol` explicitly opts into tolerance slack when
    `transformed_eff < base_eff` (passes only if `compare(transformed_out,
    base_out, tol, mode)` passes; `NaN` never satisfies an order).

## Epistemic Limits

- Compensated `f64` oracles (`Neumaier`, `Dot2`) offer roughly double working
  precision (~106 bits) on standard condition numbers, not arbitrary-precision
  rational arithmetic or certified interval enclosures.
- Passing a finite set of ULP, oracle, or metamorphic checks falsifies
  numerical regressions on tested inputs and backends; it does not prove
  global IEEE 754 accuracy across the entire 64-bit floating-point domain.
