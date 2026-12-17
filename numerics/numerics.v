// Module numerics provides explicit-policy floating-point comparisons, exact IEEE 754
// ULP distance, overflow-safe slice and oracle error diagnostics, compensated
// reference oracles, ill-conditioned stress corpora, and metamorphic verification.
// All public types are pure value structs; 0 heap allocations.
module numerics

import base.errors
import kernels
import kernels.numeric
import math

pub const max_backend_label_len = 48

// Local stable error codes for module check.numerics (40400..40499).
pub const err_invalid_config = 40401
pub const err_uninitialized = 40402
pub const err_invalid_tolerance = 40403
pub const err_invalid_mode = 40404
pub const err_length_mismatch = 40405
pub const err_empty_input = 40406
pub const err_non_finite_rejected = 40407
pub const err_invalid_oracle = 40408
pub const err_buffer_too_small = 40409

const f64_sign_mask = u64(0x8000_0000_0000_0000)
const f64_exp_mask = u64(0x7ff0_0000_0000_0000)
const f64_mant_mask = u64(0x000f_ffff_ffff_ffff)
const f64_mag_mask = u64(0x7fff_ffff_ffff_ffff)
const f64_min_normal_bits = u64(0x0010_0000_0000_0000)

const f32_sign_mask = u32(0x8000_0000)
const f32_exp_mask = u32(0x7f80_0000)
const f32_mant_mask = u32(0x007f_ffff)
const f32_mag_mask = u32(0x7fff_ffff)
const f32_min_normal_bits = u32(0x0080_0000)

// NanMatchPolicy controls NaN handling. Zero value .unset fails closed.
pub enum NanMatchPolicy {
	unset
	reject
	never_equal
	equal_any_nan
}

// InfMatchPolicy controls +-Inf handling. Zero value .unset fails closed.
pub enum InfMatchPolicy {
	unset
	reject
	exact_signed_inf
}

// SignedZeroPolicy controls +0.0 vs -0.0 handling. Zero value .unset fails closed.
pub enum SignedZeroPolicy {
	unset
	ignore_sign
	strict_sign
}

// SubnormalPolicy controls subnormal handling. Zero value .unset fails closed.
pub enum SubnormalPolicy {
	unset
	ieee_exact
	flush_to_zero
}

// NumericMode configures explicit IEEE 754 special-value and subnormal policies.
pub struct NumericMode {
pub:
	nan_policy       NanMatchPolicy
	inf_policy       InfMatchPolicy
	signed_zero      SignedZeroPolicy
	subnormal_policy SubnormalPolicy
}

// strict_ieee_mode returns strict IEEE 754 semantics: NaNs never equal, signed Inf exact,
// signed zero strict, subnormals exact.
pub fn strict_ieee_mode() NumericMode {
	return NumericMode{
		nan_policy:       .never_equal
		inf_policy:       .exact_signed_inf
		signed_zero:      .strict_sign
		subnormal_policy: .ieee_exact
	}
}

// allow_nan_equal_mode returns a mode where any two NaNs match, signed zeros match,
// signed Inf must match sign, and subnormals are exact.
pub fn allow_nan_equal_mode() NumericMode {
	return NumericMode{
		nan_policy:       .equal_any_nan
		inf_policy:       .exact_signed_inf
		signed_zero:      .ignore_sign
		subnormal_policy: .ieee_exact
	}
}

// reject_non_finite_mode returns a mode that rejects any NaN or +-Inf with err_non_finite_rejected.
pub fn reject_non_finite_mode() NumericMode {
	return NumericMode{
		nan_policy:       .reject
		inf_policy:       .reject
		signed_zero:      .ignore_sign
		subnormal_policy: .ieee_exact
	}
}

// validate verifies that all four policy fields of m are explicitly set.
pub fn (m NumericMode) validate() ! {
	if m.nan_policy == .unset || m.inf_policy == .unset || m.signed_zero == .unset
		|| m.subnormal_policy == .unset {
		return errors.new_literal(err_invalid_mode, .invalid_input, 'unset numeric mode policy')
	}
}

// ToleranceRule selects the finite numeric comparison rule. Zero value .unset fails closed.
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

// RelScale selects the denominator scale for relative tolerances.
pub enum RelScale {
	unset
	reference_abs
	max_abs
}

// Tolerance configures explicit finite comparison tolerances (0 heap allocations).
pub struct Tolerance {
pub:
	rule      ToleranceRule
	rel_scale RelScale
	abs_tol   f64
	rel_tol   f64
	max_ulps  u64
}

// tol_exact returns an exact-bits tolerance.
pub fn tol_exact() Tolerance {
	return Tolerance{
		rule: .exact_bits
	}
}

// tol_abs constructs an absolute-tolerance rule.
pub fn tol_abs(abs_tol f64) !Tolerance {
	t := Tolerance{
		rule:    .abs_only
		abs_tol: abs_tol
	}
	t.validate()!
	return t
}

// tol_rel constructs a relative-tolerance rule with explicit RelScale.
pub fn tol_rel(rel_tol f64, scale RelScale) !Tolerance {
	t := Tolerance{
		rule:      .rel_only
		rel_scale: scale
		rel_tol:   rel_tol
	}
	t.validate()!
	return t
}

// tol_abs_or_rel constructs an abs-or-rel tolerance rule with explicit RelScale.
pub fn tol_abs_or_rel(abs_tol f64, rel_tol f64, scale RelScale) !Tolerance {
	t := Tolerance{
		rule:      .abs_or_rel
		rel_scale: scale
		abs_tol:   abs_tol
		rel_tol:   rel_tol
	}
	t.validate()!
	return t
}

// tol_abs_plus_rel constructs an abs-plus-rel tolerance rule with explicit RelScale.
pub fn tol_abs_plus_rel(abs_tol f64, rel_tol f64, scale RelScale) !Tolerance {
	t := Tolerance{
		rule:      .abs_plus_rel
		rel_scale: scale
		abs_tol:   abs_tol
		rel_tol:   rel_tol
	}
	t.validate()!
	return t
}

// tol_ulp constructs a ULP-distance tolerance rule.
pub fn tol_ulp(max_ulps u64) !Tolerance {
	t := Tolerance{
		rule:     .ulp_only
		max_ulps: max_ulps
	}
	t.validate()!
	return t
}

// tol_abs_or_ulp constructs an abs-or-ULP tolerance rule.
pub fn tol_abs_or_ulp(abs_tol f64, max_ulps u64) !Tolerance {
	t := Tolerance{
		rule:     .abs_or_ulp
		abs_tol:  abs_tol
		max_ulps: max_ulps
	}
	t.validate()!
	return t
}

// validate enforces rule, rel_scale, non-negative finite tolerances, and zero unused fields.
pub fn (t Tolerance) validate() ! {
	if t.rule == .unset {
		return errors.new_literal(err_invalid_tolerance, .invalid_input, 'unset tolerance rule')
	}
	if !math.is_finite(t.abs_tol) || t.abs_tol < 0.0 || !math.is_finite(t.rel_tol)
		|| t.rel_tol < 0.0 {
		return errors.new_literal(err_invalid_tolerance, .invalid_input, 'negative or non-finite tolerance')
	}
	is_rel_rule := t.rule in [.rel_only, .abs_or_rel, .abs_plus_rel]
	if is_rel_rule {
		if t.rel_scale == .unset {
			return errors.new_literal(err_invalid_tolerance, .invalid_input, 'relative tolerance requires rel_scale')
		}
	} else {
		if t.rel_scale != .unset {
			return errors.new_literal(err_invalid_tolerance, .invalid_input, 'non-relative tolerance forbids rel_scale')
		}
	}
	match t.rule {
		.unset {
			return errors.new_literal(err_invalid_tolerance, .invalid_input, 'unset tolerance rule')
		}
		.exact_bits {
			if t.abs_tol != 0.0 || t.rel_tol != 0.0 || t.max_ulps != 0 {
				return errors.new_literal(err_invalid_tolerance, .invalid_input, 'unused fields must be zero for exact_bits')
			}
		}
		.abs_only {
			if t.rel_tol != 0.0 || t.max_ulps != 0 {
				return errors.new_literal(err_invalid_tolerance, .invalid_input, 'unused fields must be zero for abs_only')
			}
		}
		.rel_only {
			if t.abs_tol != 0.0 || t.max_ulps != 0 {
				return errors.new_literal(err_invalid_tolerance, .invalid_input, 'unused fields must be zero for rel_only')
			}
		}
		.abs_or_rel, .abs_plus_rel {
			if t.max_ulps != 0 {
				return errors.new_literal(err_invalid_tolerance, .invalid_input, 'unused max_ulps must be zero')
			}
		}
		.ulp_only {
			if t.abs_tol != 0.0 || t.rel_tol != 0.0 {
				return errors.new_literal(err_invalid_tolerance, .invalid_input, 'unused fields must be zero for ulp_only')
			}
		}
		.abs_or_ulp {
			if t.rel_tol != 0.0 {
				return errors.new_literal(err_invalid_tolerance, .invalid_input, 'unused rel_tol must be zero for abs_or_ulp')
			}
		}
	}
}

// UlpDomain classifies the IEEE 754 ULP distance domain.
pub enum UlpDomain {
	unset
	same_sign_finite
	cross_zero_finite
	non_finite
	nan
}

// UlpDistance holds exact IEEE 754 ULP spacing and domain metadata.
pub struct UlpDistance {
pub:
	distance         u64
	domain           UlpDomain
	crosses_zero     bool
	signed_zero_diff bool
	valid            bool
}

fn f64_is_nan_bits(b u64) bool {
	return (b & f64_exp_mask) == f64_exp_mask && (b & f64_mant_mask) != 0
}

fn f64_is_inf_bits(b u64) bool {
	return (b & f64_mag_mask) == f64_exp_mask
}

fn f64_is_subnormal_bits(b u64) bool {
	mag := b & f64_mag_mask
	return mag > 0 && mag < f64_min_normal_bits
}

fn f64_ftz_bits(b u64, pol SubnormalPolicy) u64 {
	if pol == .flush_to_zero && f64_is_subnormal_bits(b) {
		return b & f64_sign_mask
	}
	return b
}

fn f32_is_nan_bits(b u32) bool {
	return (b & f32_exp_mask) == f32_exp_mask && (b & f32_mant_mask) != 0
}

fn f32_is_inf_bits(b u32) bool {
	return (b & f32_mag_mask) == f32_exp_mask
}

fn f32_is_subnormal_bits(b u32) bool {
	mag := b & f32_mag_mask
	return mag > 0 && mag < f32_min_normal_bits
}

fn f32_ftz_bits(b u32, pol SubnormalPolicy) u32 {
	if pol == .flush_to_zero && f32_is_subnormal_bits(b) {
		return b & f32_sign_mask
	}
	return b
}

// ulp_distance_f64 computes the exact IEEE 754 64-bit ULP distance under mode.
pub fn ulp_distance_f64(a f64, b f64, mode NumericMode) !UlpDistance {
	mode.validate()!
	a_raw := math.f64_bits(a)
	b_raw := math.f64_bits(b)
	a_nan := f64_is_nan_bits(a_raw)
	b_nan := f64_is_nan_bits(b_raw)
	a_inf := f64_is_inf_bits(a_raw)
	b_inf := f64_is_inf_bits(b_raw)
	if mode.nan_policy == .reject && (a_nan || b_nan) {
		return errors.new_literal(err_non_finite_rejected, .invalid_input, 'nan input rejected by numeric mode')
	}
	if mode.inf_policy == .reject && (a_inf || b_inf) {
		return errors.new_literal(err_non_finite_rejected, .invalid_input, 'inf input rejected by numeric mode')
	}
	if a_nan || b_nan {
		return UlpDistance{
			domain: .nan
		}
	}
	if a_inf || b_inf {
		return UlpDistance{
			domain: .non_finite
		}
	}
	a_bits := f64_ftz_bits(a_raw, mode.subnormal_policy)
	b_bits := f64_ftz_bits(b_raw, mode.subnormal_policy)
	a_mag := a_bits & f64_mag_mask
	b_mag := b_bits & f64_mag_mask
	a_neg := (a_bits & f64_sign_mask) != 0
	b_neg := (b_bits & f64_sign_mask) != 0
	if a_mag == 0 && b_mag == 0 {
		return UlpDistance{
			distance:         0
			domain:           .same_sign_finite
			crosses_zero:     false
			signed_zero_diff: a_neg != b_neg
			valid:            true
		}
	}
	if a_neg == b_neg {
		dist := if a_mag >= b_mag { a_mag - b_mag } else { b_mag - a_mag }
		return UlpDistance{
			distance:         dist
			domain:           .same_sign_finite
			crosses_zero:     false
			signed_zero_diff: false
			valid:            true
		}
	}
	crosses := a_mag > 0 && b_mag > 0
	return UlpDistance{
		distance:         a_mag + b_mag
		domain:           if crosses { .cross_zero_finite } else { .same_sign_finite }
		crosses_zero:     crosses
		signed_zero_diff: false
		valid:            true
	}
}

// ulp_distance_f32 computes the exact IEEE 754 32-bit ULP distance on native f32 bits under mode.
pub fn ulp_distance_f32(a f32, b f32, mode NumericMode) !UlpDistance {
	mode.validate()!
	a_raw := math.f32_bits(a)
	b_raw := math.f32_bits(b)
	a_nan := f32_is_nan_bits(a_raw)
	b_nan := f32_is_nan_bits(b_raw)
	a_inf := f32_is_inf_bits(a_raw)
	b_inf := f32_is_inf_bits(b_raw)
	if mode.nan_policy == .reject && (a_nan || b_nan) {
		return errors.new_literal(err_non_finite_rejected, .invalid_input, 'nan input rejected by numeric mode')
	}
	if mode.inf_policy == .reject && (a_inf || b_inf) {
		return errors.new_literal(err_non_finite_rejected, .invalid_input, 'inf input rejected by numeric mode')
	}
	if a_nan || b_nan {
		return UlpDistance{
			domain: .nan
		}
	}
	if a_inf || b_inf {
		return UlpDistance{
			domain: .non_finite
		}
	}
	a_bits := f32_ftz_bits(a_raw, mode.subnormal_policy)
	b_bits := f32_ftz_bits(b_raw, mode.subnormal_policy)
	a_mag := a_bits & f32_mag_mask
	b_mag := b_bits & f32_mag_mask
	a_neg := (a_bits & f32_sign_mask) != 0
	b_neg := (b_bits & f32_sign_mask) != 0
	if a_mag == 0 && b_mag == 0 {
		return UlpDistance{
			distance:         0
			domain:           .same_sign_finite
			crosses_zero:     false
			signed_zero_diff: a_neg != b_neg
			valid:            true
		}
	}
	if a_neg == b_neg {
		dist := if a_mag >= b_mag { a_mag - b_mag } else { b_mag - a_mag }
		return UlpDistance{
			distance:         u64(dist)
			domain:           .same_sign_finite
			crosses_zero:     false
			signed_zero_diff: false
			valid:            true
		}
	}
	crosses := a_mag > 0 && b_mag > 0
	return UlpDistance{
		distance:         u64(a_mag) + u64(b_mag)
		domain:           if crosses { .cross_zero_finite } else { .same_sign_finite }
		crosses_zero:     crosses
		signed_zero_diff: false
		valid:            true
	}
}

// MismatchReason identifies why a numeric or metamorphic comparison failed.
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

// CompareReport holds the scalar comparison verdict and diagnostics.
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

fn eval_finite_scaled(a_val f64, r_val f64, exact_bits_match bool, tol Tolerance, ulp UlpDistance, orig_actual f64, orig_ref f64) CompareReport {
	abs_err := math.abs(a_val - r_val)
	_, ea := math.frexp(a_val)
	_, er := math.frexp(r_val)
	max_exp := if a_val == 0.0 {
		er
	} else if r_val == 0.0 {
		ea
	} else if ea > er {
		ea
	} else {
		er
	}
	sa := math.ldexp(a_val, -max_exp)
	sr := math.ldexp(r_val, -max_exp)
	s_diff := math.abs(sa - sr)
	s_abs_a := math.abs(sa)
	s_abs_r := math.abs(sr)
	s_max := if s_abs_a > s_abs_r { s_abs_a } else { s_abs_r }
	s_scale := if tol.rel_scale == .max_abs { s_max } else { s_abs_r }
	rel_err := if s_scale == 0.0 { math.inf(1) } else { s_diff / s_scale }

	mut passed := false
	mut reason := MismatchReason.unset
	match tol.rule {
		.unset {
			passed = false
			reason = .abs_exceeded
		}
		.exact_bits {
			passed = exact_bits_match
			reason = if passed { .none_ok } else { .exact_bits_mismatch }
		}
		.abs_only {
			passed = abs_err <= tol.abs_tol
			reason = if passed { .none_ok } else { .abs_exceeded }
		}
		.rel_only {
			if s_scale == 0.0 {
				passed = false
				reason = .rel_exceeded
			} else {
				passed = s_diff <= tol.rel_tol * s_scale
				reason = if passed { .none_ok } else { .rel_exceeded }
			}
		}
		.abs_or_rel {
			abs_ok := abs_err <= tol.abs_tol
			rel_ok := s_scale > 0.0 && s_diff <= tol.rel_tol * s_scale
			passed = abs_ok || rel_ok
			if passed {
				reason = .none_ok
			} else if tol.abs_tol == 0.0 {
				reason = .rel_exceeded
			} else {
				reason = .abs_exceeded
			}
		}
		.abs_plus_rel {
			s_abs_tol := math.ldexp(tol.abs_tol, -max_exp)
			s_rel_budget := tol.rel_tol * s_scale
			passed = s_diff <= s_abs_tol + s_rel_budget
			if passed {
				reason = .none_ok
			} else if tol.rel_tol == 0.0 {
				reason = .abs_exceeded
			} else {
				reason = .rel_exceeded
			}
		}
		.ulp_only {
			passed = ulp.valid && ulp.distance <= tol.max_ulps
			reason = if passed { .none_ok } else { .ulp_exceeded }
		}
		.abs_or_ulp {
			abs_ok := abs_err <= tol.abs_tol
			ulp_ok := ulp.valid && ulp.distance <= tol.max_ulps
			passed = abs_ok || ulp_ok
			if passed {
				reason = .none_ok
			} else if tol.abs_tol == 0.0 {
				reason = .ulp_exceeded
			} else {
				reason = .abs_exceeded
			}
		}
	}
	return CompareReport{
		passed:    passed
		reason:    reason
		actual:    orig_actual
		reference: orig_ref
		abs_err:   abs_err
		rel_err:   rel_err
		ulp:       ulp
	}
}

// compare evaluates actual against reference under explicit Tolerance and NumericMode
// following the normative 4-step IEEE 754 precedence.
pub fn compare(actual f64, reference f64, tol Tolerance, mode NumericMode) !CompareReport {
	mode.validate()!
	tol.validate()!
	a_raw := math.f64_bits(actual)
	r_raw := math.f64_bits(reference)
	a_nan := f64_is_nan_bits(a_raw)
	r_nan := f64_is_nan_bits(r_raw)
	a_inf := f64_is_inf_bits(a_raw)
	r_inf := f64_is_inf_bits(r_raw)

	ulp := ulp_distance_f64(actual, reference, mode)!
	a_bits := f64_ftz_bits(a_raw, mode.subnormal_policy)
	r_bits := f64_ftz_bits(r_raw, mode.subnormal_policy)

	if a_nan || r_nan {
		ok := a_nan && r_nan && mode.nan_policy == .equal_any_nan
		return CompareReport{
			passed:    ok
			reason:    if ok { .none_ok } else { .nan_mismatch }
			actual:    actual
			reference: reference
			abs_err:   math.nan()
			rel_err:   math.nan()
			ulp:       ulp
		}
	}
	if a_inf || r_inf {
		same_signed_inf := a_inf && r_inf && ((a_bits & f64_sign_mask) == (r_bits & f64_sign_mask))
		return CompareReport{
			passed:    same_signed_inf
			reason:    if same_signed_inf { .none_ok } else { .inf_mismatch }
			actual:    actual
			reference: reference
			abs_err:   if same_signed_inf { 0.0 } else { math.inf(1) }
			rel_err:   if same_signed_inf { 0.0 } else { math.inf(1) }
			ulp:       ulp
		}
	}
	if (a_bits & f64_mag_mask) == 0 && (r_bits & f64_mag_mask) == 0 {
		diff_sign := (a_bits & f64_sign_mask) != (r_bits & f64_sign_mask)
		if diff_sign && mode.signed_zero == .strict_sign {
			return CompareReport{
				passed:    false
				reason:    .signed_zero_mismatch
				actual:    actual
				reference: reference
				abs_err:   0.0
				rel_err:   0.0
				ulp:       ulp
			}
		}
		return CompareReport{
			passed:    true
			reason:    .none_ok
			actual:    actual
			reference: reference
			abs_err:   0.0
			rel_err:   0.0
			ulp:       ulp
		}
	}
	a_val := math.f64_from_bits(a_bits)
	r_val := math.f64_from_bits(r_bits)
	return eval_finite_scaled(a_val, r_val, a_bits == r_bits, tol, ulp, actual, reference)
}

// compare_f32 evaluates actual against reference on native 32-bit IEEE 754 bits under
// explicit Tolerance and NumericMode.
pub fn compare_f32(actual f32, reference f32, tol Tolerance, mode NumericMode) !CompareReport {
	mode.validate()!
	tol.validate()!
	a_raw := math.f32_bits(actual)
	r_raw := math.f32_bits(reference)
	a_nan := f32_is_nan_bits(a_raw)
	r_nan := f32_is_nan_bits(r_raw)
	a_inf := f32_is_inf_bits(a_raw)
	r_inf := f32_is_inf_bits(r_raw)

	ulp := ulp_distance_f32(actual, reference, mode)!
	a_bits := f32_ftz_bits(a_raw, mode.subnormal_policy)
	r_bits := f32_ftz_bits(r_raw, mode.subnormal_policy)

	if a_nan || r_nan {
		ok := a_nan && r_nan && mode.nan_policy == .equal_any_nan
		return CompareReport{
			passed:    ok
			reason:    if ok { .none_ok } else { .nan_mismatch }
			actual:    f64(actual)
			reference: f64(reference)
			abs_err:   math.nan()
			rel_err:   math.nan()
			ulp:       ulp
		}
	}
	if a_inf || r_inf {
		same_signed_inf := a_inf && r_inf && ((a_bits & f32_sign_mask) == (r_bits & f32_sign_mask))
		return CompareReport{
			passed:    same_signed_inf
			reason:    if same_signed_inf { .none_ok } else { .inf_mismatch }
			actual:    f64(actual)
			reference: f64(reference)
			abs_err:   if same_signed_inf { 0.0 } else { math.inf(1) }
			rel_err:   if same_signed_inf { 0.0 } else { math.inf(1) }
			ulp:       ulp
		}
	}
	if (a_bits & f32_mag_mask) == 0 && (r_bits & f32_mag_mask) == 0 {
		diff_sign := (a_bits & f32_sign_mask) != (r_bits & f32_sign_mask)
		if diff_sign && mode.signed_zero == .strict_sign {
			return CompareReport{
				passed:    false
				reason:    .signed_zero_mismatch
				actual:    f64(actual)
				reference: f64(reference)
				abs_err:   0.0
				rel_err:   0.0
				ulp:       ulp
			}
		}
		return CompareReport{
			passed:    true
			reason:    .none_ok
			actual:    f64(actual)
			reference: f64(reference)
			abs_err:   0.0
			rel_err:   0.0
			ulp:       ulp
		}
	}
	a_val := f64(math.f32_from_bits(a_bits))
	r_val := f64(math.f32_from_bits(r_bits))
	return eval_finite_scaled(a_val, r_val, a_bits == r_bits, tol, ulp, f64(actual), f64(reference))
}

// BackendLabel is a pure value inline ASCII identifier (max 48 bytes, 0 heap allocations).
pub struct BackendLabel {
	buf [48]u8
	n   u8
}

// new_backend_label validates name (1..48 printable ASCII bytes) and returns a BackendLabel.
pub fn new_backend_label(name string) !BackendLabel {
	if name == '' || name.len > max_backend_label_len {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid backend label length')
	}
	mut buf := [48]u8{}
	for i := 0; i < name.len; i++ {
		b := name[i]
		if b < 0x20 || b > 0x7e {
			return errors.new_literal(err_invalid_config, .invalid_input, 'backend label must be printable ASCII')
		}
		buf[i] = b
	}
	return BackendLabel{
		buf: buf
		n:   u8(name.len)
	}
}

// is_valid reports whether b was constructed with a valid non-empty label.
pub fn (b BackendLabel) is_valid() bool {
	return b.n > 0 && int(b.n) <= max_backend_label_len
}

// len returns the byte length of b (0 if invalid).
pub fn (b BackendLabel) len() int {
	if !b.is_valid() {
		return 0
	}
	return int(b.n)
}

// equals_str reports whether b matches s byte-for-byte without heap allocation.
pub fn (b BackendLabel) equals_str(s string) bool {
	if !b.is_valid() || s.len != int(b.n) {
		return false
	}
	for i := 0; i < s.len; i++ {
		if b.buf[i] != s[i] {
			return false
		}
	}
	return true
}

// copy_into writes b's ASCII bytes into dst without modifying dst on error.
pub fn (b BackendLabel) copy_into(mut dst []u8) !int {
	if !b.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized backend label')
	}
	n := int(b.n)
	if dst.len < n {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination buffer too small')
	}
	for i := 0; i < n; i++ {
		dst[i] = b.buf[i]
	}
	return n
}

// ErrorReport summarizes slice or oracle comparison diagnostics.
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

struct SliceScanState {
mut:
	passed_count             int
	failed_count             int
	worst_index              int
	worst_actual             f64
	worst_reference          f64
	worst_reason             MismatchReason
	worst_score              f64
	worst_ulp                u64
	worst_is_fail            bool
	max_abs_err              f64
	max_rel_err              f64
	has_rel                  bool
	max_ulp                  u64
	overflowed_abs_err_count int
	non_finite_mismatches    int
	signed_zero_mismatches   int
}

fn (mut st SliceScanState) record(i int, a f64, r f64, rep CompareReport) {
	if rep.passed {
		st.passed_count++
	} else {
		st.failed_count++
		if rep.reason == .nan_mismatch || rep.reason == .inf_mismatch {
			st.non_finite_mismatches++
		} else if rep.reason == .signed_zero_mismatch {
			st.signed_zero_mismatches++
		}
	}
	if math.is_finite(a) && math.is_finite(r) && !math.is_finite(rep.abs_err) {
		st.overflowed_abs_err_count++
	}
	if !math.is_nan(rep.abs_err) {
		if math.is_nan(st.max_abs_err) || rep.abs_err > st.max_abs_err {
			st.max_abs_err = rep.abs_err
		}
	}
	if !math.is_nan(rep.rel_err) {
		if !st.has_rel || rep.rel_err > st.max_rel_err {
			st.max_rel_err = rep.rel_err
			st.has_rel = true
		}
	}
	if rep.ulp.valid && rep.ulp.distance > st.max_ulp {
		st.max_ulp = rep.ulp.distance
	}
	is_fail := !rep.passed
	score := if math.is_nan(rep.abs_err) {
		math.inf(1)
	} else {
		rep.abs_err
	}
	ulp_d := if rep.ulp.valid { rep.ulp.distance } else { u64(0) }
	mut take := false
	if i == 0 {
		take = true
	} else if is_fail && !st.worst_is_fail {
		take = true
	} else if is_fail == st.worst_is_fail {
		if score > st.worst_score || (score == st.worst_score && ulp_d > st.worst_ulp) {
			take = true
		}
	}
	if take {
		st.worst_index = i
		st.worst_actual = a
		st.worst_reference = r
		st.worst_reason = rep.reason
		st.worst_score = score
		st.worst_ulp = ulp_d
		st.worst_is_fail = is_fail
	}
}

fn (st SliceScanState) finalize(total int, mean_abs f64, rms f64, actual_backend BackendLabel, reference_backend BackendLabel) ErrorReport {
	return ErrorReport{
		total_count:              total
		passed_count:             st.passed_count
		failed_count:             st.failed_count
		passed:                   st.failed_count == 0
		worst_index:              st.worst_index
		worst_actual:             st.worst_actual
		worst_reference:          st.worst_reference
		worst_reason:             if st.failed_count == 0 { .none_ok } else { st.worst_reason }
		max_abs_err:              st.max_abs_err
		max_rel_err:              st.max_rel_err
		max_ulp:                  st.max_ulp
		mean_abs_err:             mean_abs
		rms_err:                  rms
		overflowed_abs_err_count: st.overflowed_abs_err_count
		non_finite_mismatches:    st.non_finite_mismatches
		signed_zero_mismatches:   st.signed_zero_mismatches
		actual_backend:           actual_backend
		reference_backend:        reference_backend
	}
}

// Fixed-width Kulisch integer superaccumulators (0 heap allocations):
// - sum_abs: 36 x u64 = 2304 bits in units of 2^-1074 (covers sum of up to 2^63 finite |a-r| < 2^2162)
// - sum_sq:  70 x u64 = 4480 bits in units of 2^-2148 (covers sum of up to 2^63 finite (a-r)^2 < 2^4261)
const kulisch_abs_limbs = 36
const kulisch_sq_limbs = 70

struct ScaledErrAgg {
mut:
	count   u64
	sum_abs [kulisch_abs_limbs]u64
	sum_sq  [kulisch_sq_limbs]u64
}

@[inline]
fn decode_f64_mag(b u64) (u64, int) {
	exp_raw := int((b >> 52) & u64(0x7ff))
	mant := b & f64_mant_mask
	if exp_raw == 0 {
		return mant, 0
	}
	return (u64(1) << 52) | mant, exp_raw - 1
}

@[inline]
fn mul_u64_wide(a u64, b u64) (u64, u64) {
	a_lo := a & u64(0xffffffff)
	a_hi := a >> 32
	b_lo := b & u64(0xffffffff)
	b_hi := b >> 32
	p0 := a_lo * b_lo
	p1 := a_lo * b_hi
	p2 := a_hi * b_lo
	p3 := a_hi * b_hi
	mid := (p0 >> 32) + (p1 & u64(0xffffffff)) + (p2 & u64(0xffffffff))
	lo := (mid << 32) | (p0 & u64(0xffffffff))
	hi := p3 + (p1 >> 32) + (p2 >> 32) + (mid >> 32)
	return hi, lo
}

fn (mut agg ScaledErrAgg) add_abs_u64_at(val u64, bit_off int) {
	if val == 0 {
		return
	}
	w := bit_off >> 6
	s := bit_off & 63
	lo := val << u64(s)
	hi := if s == 0 { u64(0) } else { val >> u64(64 - s) }
	cur0 := agg.sum_abs[w] + lo
	mut carry := if cur0 < lo { u64(1) } else { u64(0) }
	agg.sum_abs[w] = cur0
	mut idx := w + 1
	if (hi != 0 || carry != 0) && idx < kulisch_abs_limbs {
		add1 := hi + carry
		cur1 := agg.sum_abs[idx] + add1
		carry = if cur1 < add1 { u64(1) } else { u64(0) }
		agg.sum_abs[idx] = cur1
		idx++
		for carry != 0 && idx < kulisch_abs_limbs {
			cur := agg.sum_abs[idx] + 1
			carry = if cur == 0 { u64(1) } else { u64(0) }
			agg.sum_abs[idx] = cur
			idx++
		}
	}
}

fn (mut agg ScaledErrAgg) sub_abs_u64_at(val u64, bit_off int) {
	if val == 0 {
		return
	}
	w := bit_off >> 6
	s := bit_off & 63
	lo := val << u64(s)
	hi := if s == 0 { u64(0) } else { val >> u64(64 - s) }
	mut borrow := if agg.sum_abs[w] < lo { u64(1) } else { u64(0) }
	agg.sum_abs[w] -= lo
	mut idx := w + 1
	if (hi != 0 || borrow != 0) && idx < kulisch_abs_limbs {
		sub1 := hi + borrow
		next_borrow := if agg.sum_abs[idx] < sub1 { u64(1) } else { u64(0) }
		agg.sum_abs[idx] -= sub1
		borrow = next_borrow
		idx++
		for borrow != 0 && idx < kulisch_abs_limbs {
			if agg.sum_abs[idx] == 0 {
				agg.sum_abs[idx] = max_u64
				idx++
			} else {
				agg.sum_abs[idx]--
				borrow = 0
			}
		}
	}
}

fn (mut agg ScaledErrAgg) add_sq_u64_at(val u64, bit_off int) {
	if val == 0 {
		return
	}
	w := bit_off >> 6
	s := bit_off & 63
	lo := val << u64(s)
	hi := if s == 0 { u64(0) } else { val >> u64(64 - s) }
	cur0 := agg.sum_sq[w] + lo
	mut carry := if cur0 < lo { u64(1) } else { u64(0) }
	agg.sum_sq[w] = cur0
	mut idx := w + 1
	if (hi != 0 || carry != 0) && idx < kulisch_sq_limbs {
		add1 := hi + carry
		cur1 := agg.sum_sq[idx] + add1
		carry = if cur1 < add1 { u64(1) } else { u64(0) }
		agg.sum_sq[idx] = cur1
		idx++
		for carry != 0 && idx < kulisch_sq_limbs {
			cur := agg.sum_sq[idx] + 1
			carry = if cur == 0 { u64(1) } else { u64(0) }
			agg.sum_sq[idx] = cur
			idx++
		}
	}
}

fn (mut agg ScaledErrAgg) sub_sq_u64_at(val u64, bit_off int) {
	if val == 0 {
		return
	}
	w := bit_off >> 6
	s := bit_off & 63
	lo := val << u64(s)
	hi := if s == 0 { u64(0) } else { val >> u64(64 - s) }
	mut borrow := if agg.sum_sq[w] < lo { u64(1) } else { u64(0) }
	agg.sum_sq[w] -= lo
	mut idx := w + 1
	if (hi != 0 || borrow != 0) && idx < kulisch_sq_limbs {
		sub1 := hi + borrow
		next_borrow := if agg.sum_sq[idx] < sub1 { u64(1) } else { u64(0) }
		agg.sum_sq[idx] -= sub1
		borrow = next_borrow
		idx++
		for borrow != 0 && idx < kulisch_sq_limbs {
			if agg.sum_sq[idx] == 0 {
				agg.sum_sq[idx] = max_u64
				idx++
			} else {
				agg.sum_sq[idx]--
				borrow = 0
			}
		}
	}
}

fn (mut agg ScaledErrAgg) add_sq_u128_at(hi u64, lo u64, bit_off int) {
	agg.add_sq_u64_at(lo, bit_off)
	if hi != 0 {
		agg.add_sq_u64_at(hi, bit_off + 64)
	}
}

fn (mut agg ScaledErrAgg) sub_sq_u128_at(hi u64, lo u64, bit_off int) {
	agg.sub_sq_u64_at(lo, bit_off)
	if hi != 0 {
		agg.sub_sq_u64_at(hi, bit_off + 64)
	}
}

fn (agg &ScaledErrAgg) cmp_abs_lsh1_vs_u128_at(w0 u64, w1 u64, right_bit_off int) int {
	rw := right_bit_off >> 6
	rs := right_bit_off & 63
	r0 := w0 << u64(rs)
	r1 := if rs == 0 { w1 } else { (w0 >> u64(64 - rs)) | (w1 << u64(rs)) }
	r2 := if rs == 0 { u64(0) } else { w1 >> u64(64 - rs) }
	for idx := kulisch_abs_limbs - 1; idx >= 0; idx-- {
		mut lv := agg.sum_abs[idx] << 1
		if idx > 0 {
			lv |= agg.sum_abs[idx - 1] >> 63
		}
		rv := if idx == rw {
			r0
		} else if idx == rw + 1 {
			r1
		} else if idx == rw + 2 {
			r2
		} else {
			u64(0)
		}
		if lv > rv {
			return 1
		}
		if lv < rv {
			return -1
		}
	}
	return 0
}

fn (agg &ScaledErrAgg) cmp_sq_lsh2_vs_u192_at(w0 u64, w1 u64, w2 u64, right_bit_off int) int {
	rw := right_bit_off >> 6
	rs := right_bit_off & 63
	r0 := w0 << u64(rs)
	r1 := if rs == 0 { w1 } else { (w0 >> u64(64 - rs)) | (w1 << u64(rs)) }
	r2 := if rs == 0 { w2 } else { (w1 >> u64(64 - rs)) | (w2 << u64(rs)) }
	r3 := if rs == 0 { u64(0) } else { w2 >> u64(64 - rs) }
	for idx := kulisch_sq_limbs - 1; idx >= 0; idx-- {
		mut lv := agg.sum_sq[idx] << 2
		if idx > 0 {
			lv |= agg.sum_sq[idx - 1] >> 62
		}
		rv := if idx == rw {
			r0
		} else if idx == rw + 1 {
			r1
		} else if idx == rw + 2 {
			r2
		} else if idx == rw + 3 {
			r3
		} else {
			u64(0)
		}
		if lv > rv {
			return 1
		}
		if lv < rv {
			return -1
		}
	}
	return 0
}

fn (mut agg ScaledErrAgg) add_finite_diff(a_raw f64, r_raw f64, sub_pol SubnormalPolicy) {
	a_b0 := math.f64_bits(a_raw)
	r_b0 := math.f64_bits(r_raw)
	if f64_is_nan_bits(a_b0) || f64_is_nan_bits(r_b0) {
		return
	}
	a_inf := f64_is_inf_bits(a_b0)
	r_inf := f64_is_inf_bits(r_b0)
	if a_inf || r_inf {
		if a_inf && r_inf && (a_b0 & f64_sign_mask) == (r_b0 & f64_sign_mask) {
			agg.count++
		}
		return
	}
	a_bits := f64_ftz_bits(a_b0, sub_pol)
	r_bits := f64_ftz_bits(r_b0, sub_pol)
	agg.count++
	a_mag := a_bits & f64_mag_mask
	r_mag := r_bits & f64_mag_mask
	if a_mag == 0 && r_mag == 0 {
		return
	}
	a_neg := (a_bits & f64_sign_mask) != 0
	r_neg := (r_bits & f64_sign_mask) != 0
	if a_neg == r_neg && a_mag == r_mag {
		return
	}
	a_sig, a_sh := decode_f64_mag(a_bits)
	r_sig, r_sh := decode_f64_mag(r_bits)

	// Exact |a - r| in units of 2^-1074.
	if a_neg != r_neg {
		agg.add_abs_u64_at(a_sig, a_sh)
		agg.add_abs_u64_at(r_sig, r_sh)
	} else if a_mag >= r_mag {
		agg.add_abs_u64_at(a_sig, a_sh)
		agg.sub_abs_u64_at(r_sig, r_sh)
	} else {
		agg.add_abs_u64_at(r_sig, r_sh)
		agg.sub_abs_u64_at(a_sig, a_sh)
	}

	// Exact (a - r)^2 = a^2 + r^2 - 2*a*r in units of 2^-2148.
	if a_sig != 0 {
		ah, al := mul_u64_wide(a_sig, a_sig)
		agg.add_sq_u128_at(ah, al, 2 * a_sh)
	}
	if r_sig != 0 {
		rh, rl := mul_u64_wide(r_sig, r_sig)
		agg.add_sq_u128_at(rh, rl, 2 * r_sh)
	}
	if a_sig != 0 && r_sig != 0 {
		ch, cl := mul_u64_wide(a_sig, r_sig)
		if a_neg != r_neg {
			agg.add_sq_u128_at(ch, cl, a_sh + r_sh + 1)
		} else {
			agg.sub_sq_u128_at(ch, cl, a_sh + r_sh + 1)
		}
	}
}

fn (agg &ScaledErrAgg) is_zero() bool {
	for i := 0; i < kulisch_abs_limbs; i++ {
		if agg.sum_abs[i] != 0 {
			return false
		}
	}
	return true
}

fn (agg &ScaledErrAgg) finalize() (f64, f64) {
	if agg.count == 0 || agg.is_zero() {
		return 0.0, 0.0
	}
	n := agg.count

	// Exact 0-ULP IEEE-754 round-to-nearest-even mean via binary search over 63-bit float lattice:
	// 2 * sum_abs <>= n * (2*sig + 1) * 2^sh.
	mut lo := u64(0)
	mut hi := f64_exp_mask
	for lo < hi {
		mid := lo + ((hi - lo) >> 1)
		sig, sh := decode_f64_mag(mid)
		two_sig_p1 := (sig << 1) | u64(1)
		ph, pl := mul_u64_wide(n, two_sig_p1)
		c := agg.cmp_abs_lsh1_vs_u128_at(pl, ph, sh)
		if c > 0 || (c == 0 && (mid & u64(1)) != 0) {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	mean_abs := math.f64_from_bits(lo)

	// Exact 0-ULP IEEE-754 round-to-nearest-even RMS via binary search over 63-bit float lattice:
	// 4 * sum_sq <>= n * (2*sig + 1)^2 * 2^(2*sh).
	lo = 0
	hi = f64_exp_mask
	for lo < hi {
		mid := lo + ((hi - lo) >> 1)
		sig, sh := decode_f64_mag(mid)
		two_sig_p1 := (sig << 1) | u64(1)
		sq_h, sq_l := mul_u64_wide(two_sig_p1, two_sig_p1)
		p0_h, p0_l := mul_u64_wide(sq_l, n)
		p1_h, p1_l := mul_u64_wide(sq_h, n)
		w0 := p0_l
		w1 := p0_h + p1_l
		c1 := if w1 < p0_h { u64(1) } else { u64(0) }
		w2 := p1_h + c1
		c := agg.cmp_sq_lsh2_vs_u192_at(w0, w1, w2, 2 * sh)
		if c > 0 || (c == 0 && (mid & u64(1)) != 0) {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	rms := math.f64_from_bits(lo)
	return mean_abs, rms
}

// compare_slices compares actual and reference element-wise with overflow-safe scaled aggregates.
pub fn compare_slices(actual []f64, reference []f64, tol Tolerance, mode NumericMode, actual_backend BackendLabel, reference_backend BackendLabel) !ErrorReport {
	tol.validate()!
	mode.validate()!
	if !actual_backend.is_valid() || !reference_backend.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized backend label')
	}
	if actual.len != reference.len {
		return errors.new_literal(err_length_mismatch, .invalid_input, 'slice length mismatch')
	}
	if actual.len == 0 {
		return errors.new_literal(err_empty_input, .invalid_input, 'empty slice input')
	}
	mut st := SliceScanState{}
	mut agg := ScaledErrAgg{}
	for i := 0; i < actual.len; i++ {
		rep := compare(actual[i], reference[i], tol, mode)!
		st.record(i, actual[i], reference[i], rep)
		agg.add_finite_diff(actual[i], reference[i], mode.subnormal_policy)
	}
	mean_abs, rms := agg.finalize()
	return st.finalize(actual.len, mean_abs, rms, actual_backend, reference_backend)
}

// ScalarOracleFn evaluates a scalar reference or candidate function without closure heap allocs.
pub type ScalarOracleFn = fn (x f64, user_data voidptr) !f64

// Oracle binds a validated BackendLabel to a ScalarOracleFn.
pub struct Oracle {
	lbl         BackendLabel
	eval_fn     ScalarOracleFn = unsafe { nil }
	user_data   voidptr
	initialized bool
}

// new_oracle constructs a validated Oracle adapter.
pub fn new_oracle(label BackendLabel, eval_fn ScalarOracleFn, user_data voidptr) !Oracle {
	if !label.is_valid() || eval_fn == unsafe { nil } {
		return errors.new_literal(err_invalid_oracle, .invalid_input, 'invalid oracle label or callback')
	}
	return Oracle{
		lbl:         label
		eval_fn:     eval_fn
		user_data:   user_data
		initialized: true
	}
}

// is_valid reports whether o was constructed via new_oracle.
pub fn (o Oracle) is_valid() bool {
	return o.initialized && o.lbl.is_valid() && o.eval_fn != unsafe { nil }
}

// backend returns the BackendLabel bound to o.
pub fn (o Oracle) backend() BackendLabel {
	return o.lbl
}

// compare_with_oracle evaluates actual_fn against oracle over inputs with 0 heap allocations.
pub fn compare_with_oracle(inputs []f64, actual_fn ScalarOracleFn, actual_ud voidptr, actual_backend BackendLabel, oracle Oracle, tol Tolerance, mode NumericMode) !ErrorReport {
	tol.validate()!
	mode.validate()!
	if !actual_backend.is_valid() || actual_fn == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid actual callback or backend label')
	}
	if !oracle.is_valid() {
		return errors.new_literal(err_invalid_oracle, .invalid_input, 'uninitialized oracle')
	}
	if inputs.len == 0 {
		return errors.new_literal(err_empty_input, .invalid_input, 'empty oracle input slice')
	}
	mut st := SliceScanState{}
	mut agg := ScaledErrAgg{}
	for i := 0; i < inputs.len; i++ {
		x := inputs[i]
		a := actual_fn(x, actual_ud)!
		r := oracle.eval_fn(x, oracle.user_data)!
		rep := compare(a, r, tol, mode)!
		st.record(i, a, r, rep)
		agg.add_finite_diff(a, r, mode.subnormal_policy)
	}
	mean_abs, rms := agg.finalize()
	return st.finalize(inputs.len, mean_abs, rms, actual_backend, oracle.lbl)
}

// oracle_sum_f64 computes a compensated Neumaier sum via kernels.numeric.sum_compensated.
pub fn oracle_sum_f64(values []f64, policy kernels.NanPolicy) !f64 {
	return numeric.sum_compensated(values, policy)
}

// oracle_dot_f64 computes a compensated Ogita-Rump-Oishi Dot2 inner product via kernels.numeric.
pub fn oracle_dot_f64(a []f64, b []f64, policy kernels.NanPolicy) !f64 {
	return numeric.dot_compensated(a, b, policy)
}

// IllConditionedKind selects a deterministic numerical stress corpus.
pub enum IllConditionedKind {
	unset
	catastrophic_cancellation
	subnormal_ladder
	special_values
	ulp_neighborhood
}

// ill_conditioned_corpus_into writes a deterministic stress corpus into dst atomically.
pub fn ill_conditioned_corpus_into(kind IllConditionedKind, mut dst []f64) !int {
	if kind == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'unset ill-conditioned corpus kind')
	}
	corpus := match kind {
		.unset {
			[8]f64{}
		}
		.catastrophic_cancellation {
			[
				1.0e16,
				1.0,
				-1.0e16,
				1.0e15,
				-1.0e15,
				1.0e-16,
				1.0e308,
				-1.0e308,
			]!
		}
		.subnormal_ladder {
			[
				math.f64_from_bits(0x0000_0000_0000_0001),
				math.f64_from_bits(0x8000_0000_0000_0001),
				math.f64_from_bits(0x0000_0000_0000_0002),
				math.f64_from_bits(0x000f_ffff_ffff_ffff),
				math.f64_from_bits(0x800f_ffff_ffff_ffff),
				math.f64_from_bits(0x0010_0000_0000_0000),
				math.f64_from_bits(0x8010_0000_0000_0000),
				0.0,
			]!
		}
		.special_values {
			[
				0.0,
				math.f64_from_bits(f64_sign_mask),
				math.inf(1),
				math.inf(-1),
				math.f64_from_bits(0x7ff8_0000_0000_0001),
				math.f64_from_bits(0xfff8_0000_0000_0002),
				1.0,
				-1.0,
			]!
		}
		.ulp_neighborhood {
			[
				1.0,
				math.nextafter(1.0, math.inf(1)),
				math.nextafter(1.0, math.inf(-1)),
				-1.0,
				math.nextafter(-1.0, math.inf(-1)),
				math.nextafter(-1.0, math.inf(1)),
				0.5,
				math.nextafter(0.5, math.inf(1)),
			]!
		}
	}
	if dst.len < corpus.len {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination buffer too small for corpus')
	}
	for i := 0; i < corpus.len; i++ {
		dst[i] = corpus[i]
	}
	return corpus.len
}

// MetamorphicRelation selects the algebraic or order invariant to check.
pub enum MetamorphicRelation {
	unset
	equal
	negated
	monotone_non_decreasing_strict
	monotone_non_decreasing_tol
}

// MetamorphicReport summarizes metamorphic verification results.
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

// check_metamorphic_f64 verifies eval(transform(x)) vs eval(x) under relation, tol, and mode.
pub fn check_metamorphic_f64(inputs []f64, transform ScalarOracleFn, eval ScalarOracleFn, relation MetamorphicRelation, tol Tolerance, mode NumericMode, user_data voidptr) !MetamorphicReport {
	if relation == .unset || transform == unsafe { nil } || eval == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid metamorphic relation or callbacks')
	}
	tol.validate()!
	mode.validate()!
	if relation == .monotone_non_decreasing_strict && tol.rule != .exact_bits {
		return errors.new_literal(err_invalid_tolerance, .invalid_input, 'strict monotonicity requires exact_bits tolerance')
	}
	if inputs.len == 0 {
		return errors.new_literal(err_empty_input, .invalid_input, 'empty metamorphic input slice')
	}
	mut passed_cases := 0
	mut failed_cases := 0
	mut worst_index := 0
	mut worst_base := 0.0
	mut worst_transformed := 0.0
	mut worst_reason := MismatchReason.none_ok
	mut worst_score := -1.0
	mut worst_is_fail := false
	mut max_abs_err := 0.0
	mut max_ulp := u64(0)

	for i := 0; i < inputs.len; i++ {
		x := inputs[i]
		tx := transform(x, user_data)!
		base_out := eval(x, user_data)!
		trans_out := eval(tx, user_data)!
		mut rep := CompareReport{}
		match relation {
			.unset {
				return errors.new_literal(err_invalid_config, .invalid_input, 'unset metamorphic relation')
			}
			.equal {
				rep = compare(trans_out, base_out, tol, mode)!
			}
			.negated {
				rep = compare(trans_out, -base_out, tol, mode)!
			}
			.monotone_non_decreasing_strict, .monotone_non_decreasing_tol {
				if math.is_nan(base_out) || math.is_nan(trans_out) {
					if mode.nan_policy == .reject {
						return errors.new_literal(err_non_finite_rejected, .invalid_input, 'nan output rejected in metamorphic check')
					}
					ulp := ulp_distance_f64(trans_out, base_out, mode)!
					rep = CompareReport{
						passed:    false
						reason:    .nan_mismatch
						actual:    trans_out
						reference: base_out
						abs_err:   math.nan()
						rel_err:   math.nan()
						ulp:       ulp
					}
				} else if math.is_inf(base_out, 0) || math.is_inf(trans_out, 0) {
					if mode.inf_policy == .reject {
						return errors.new_literal(err_non_finite_rejected, .invalid_input, 'inf output rejected in metamorphic check')
					}
					ulp := ulp_distance_f64(trans_out, base_out, mode)!
					ok := trans_out >= base_out
					rep = CompareReport{
						passed:    ok
						reason:    if ok { .none_ok } else { .order_violated }
						actual:    trans_out
						reference: base_out
						abs_err:   if ok { 0.0 } else { math.inf(1) }
						rel_err:   if ok { 0.0 } else { math.inf(1) }
						ulp:       ulp
					}
				} else {
					base_eff := math.f64_from_bits(f64_ftz_bits(math.f64_bits(base_out),
						mode.subnormal_policy))
					trans_eff := math.f64_from_bits(f64_ftz_bits(math.f64_bits(trans_out),
						mode.subnormal_policy))
					if trans_eff >= base_eff {
						ulp := ulp_distance_f64(trans_out, base_out, mode)!
						rep = CompareReport{
							passed:    true
							reason:    .none_ok
							actual:    trans_out
							reference: base_out
							abs_err:   0.0
							rel_err:   0.0
							ulp:       ulp
						}
					} else if relation == .monotone_non_decreasing_strict {
						tmp := compare(trans_out, base_out, tol_exact(), mode)!
						rep = CompareReport{
							passed:    false
							reason:    .order_violated
							actual:    trans_out
							reference: base_out
							abs_err:   tmp.abs_err
							rel_err:   tmp.rel_err
							ulp:       tmp.ulp
						}
					} else {
						tmp := compare(trans_out, base_out, tol, mode)!
						rep = CompareReport{
							passed:    tmp.passed
							reason:    if tmp.passed { .none_ok } else { .order_violated }
							actual:    trans_out
							reference: base_out
							abs_err:   tmp.abs_err
							rel_err:   tmp.rel_err
							ulp:       tmp.ulp
						}
					}
				}
			}
		}
		if rep.passed {
			passed_cases++
		} else {
			failed_cases++
		}
		if !math.is_nan(rep.abs_err) && rep.abs_err > max_abs_err {
			max_abs_err = rep.abs_err
		}
		if rep.ulp.valid && rep.ulp.distance > max_ulp {
			max_ulp = rep.ulp.distance
		}
		is_fail := !rep.passed
		score := if math.is_nan(rep.abs_err) { math.inf(1) } else { rep.abs_err }
		if i == 0 || (is_fail && !worst_is_fail)
			|| (is_fail == worst_is_fail && score > worst_score) {
			worst_index = i
			worst_base = base_out
			worst_transformed = trans_out
			worst_reason = rep.reason
			worst_score = score
			worst_is_fail = is_fail
		}
	}
	return MetamorphicReport{
		total_cases:       inputs.len
		passed_cases:      passed_cases
		failed_cases:      failed_cases
		passed:            failed_cases == 0
		worst_index:       worst_index
		worst_base:        worst_base
		worst_transformed: worst_transformed
		worst_reason:      if failed_cases == 0 { .none_ok } else { worst_reason }
		max_abs_err:       max_abs_err
		max_ulp:           max_ulp
	}
}
