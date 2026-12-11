module check

import base.errors
import math

pub enum ShrinkPolicy {
	unset
	disabled
	enabled
}

pub enum ShrinkMatchPolicy {
	unset
	any_fail
	same_failure_code
}

pub type ShrinkFn[T] = fn (current T, attempt int, user_data voidptr) ?T

pub struct Shrinker[T] {
	shrink_fn   ShrinkFn[T] = unsafe { nil }
	user_data   voidptr
	initialized bool
}

// new_shrinker constructs a Shrinker[T] from a non-nil shrink_fn and opaque user_data.
pub fn new_shrinker[T](shrink_fn ShrinkFn[T], user_data voidptr) !Shrinker[T] {
	if shrink_fn == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'shrink_fn must not be nil')
	}
	return Shrinker[T]{
		shrink_fn:   shrink_fn
		user_data:   user_data
		initialized: true
	}
}

// is_valid reports whether s is initialized.
pub fn (s Shrinker[T]) is_valid() bool {
	return s.initialized && s.shrink_fn != unsafe { nil }
}

// candidate returns the shrink candidate at attempt, or none if invalid or exhausted.
pub fn (s Shrinker[T]) candidate(current T, attempt int) ?T {
	if !s.is_valid() || attempt < 0 {
		return none
	}
	return s.shrink_fn(current, attempt, s.user_data)
}

// shrink_u64_toward generates shrink candidates strictly closer to target in u64 distance.
pub fn shrink_u64_toward(current u64, target u64, attempt int) ?u64 {
	if attempt < 0 || current == target {
		return none
	}
	if attempt == 0 {
		return target
	}
	if attempt >= 64 {
		return none
	}
	dist := if current > target { current - target } else { target - current }
	step := dist >> u64(attempt)
	if step == 0 {
		return none
	}
	if current > target {
		cand := current - step
		if cand == target {
			return none
		}
		return cand
	}
	cand := current + step
	if cand == target {
		return none
	}
	return cand
}

// shrink_i64_toward generates shrink candidates strictly closer to target in u64 distance.
pub fn shrink_i64_toward(current i64, target i64, attempt int) ?i64 {
	if attempt < 0 || current == target {
		return none
	}
	if attempt == 0 {
		return target
	}
	if attempt >= 64 {
		return none
	}
	dist := if current > target { u64(current) - u64(target) } else { u64(target) - u64(current) }
	step := dist >> u64(attempt)
	if step == 0 {
		return none
	}
	if current > target {
		cand := i64(u64(current) - step)
		if cand == target {
			return none
		}
		return cand
	}
	cand := i64(u64(current) + step)
	if cand == target {
		return none
	}
	return cand
}

fn f64_ordered_pos(x f64) u64 {
	bits := math.f64_bits(x)
	if (bits & u64(0x8000000000000000)) != 0 {
		return ~bits
	}
	return bits | u64(0x8000000000000000)
}

fn f64_from_ordered_pos(pos u64) f64 {
	if (pos & u64(0x8000000000000000)) != 0 {
		return math.f64_from_bits(pos & u64(0x7fffffffffffffff))
	}
	return math.f64_from_bits(~pos)
}

fn f64_special_rank(x f64, target f64) int {
	if math.is_nan(x) {
		return 3
	}
	if math.is_inf(x, 0) {
		return 2
	}
	if x == 0.0 && math.signbit(x) && target == 0.0 && !math.signbit(target) {
		return 1
	}
	return 0
}

fn f64_ulp_dist(a f64, b f64) u64 {
	pa := f64_ordered_pos(a)
	pb := f64_ordered_pos(b)
	return if pa > pb { pa - pb } else { pb - pa }
}

fn f64_strictly_closer(cand f64, current f64, target f64) bool {
	if math.f64_bits(cand) == math.f64_bits(current) {
		return false
	}
	rc := f64_special_rank(cand, target)
	ro := f64_special_rank(current, target)
	if rc < ro {
		return true
	}
	if rc > ro {
		return false
	}
	if rc != 0 {
		return false
	}
	return f64_ulp_dist(cand, target) < f64_ulp_dist(current, target)
}

// shrink_f64_toward generates shrink candidates strictly lowering (special_rank, ulp_dist).
pub fn shrink_f64_toward(current f64, target f64, attempt int) ?f64 {
	if attempt < 0 || !math.is_finite(target) {
		return none
	}
	if math.f64_bits(current) == math.f64_bits(target) {
		return none
	}
	if attempt == 0 {
		return target
	}
	if math.is_nan(current) {
		if attempt == 1 {
			return math.inf(1)
		}
		if attempt == 2 {
			return math.inf(-1)
		}
		return none
	}
	if math.is_inf(current, 0) {
		if attempt == 1 {
			edge := if current > 0 { math.max_f64 } else { -math.max_f64 }
			if math.f64_bits(edge) != math.f64_bits(target) {
				return edge
			}
		}
		return none
	}
	if f64_special_rank(current, target) == 1 {
		return none
	}
	// Finite current with special_rank == 0
	tr := math.trunc(current)
	has_trunc := math.is_finite(tr) && f64_strictly_closer(tr, current, target)
		&& math.f64_bits(tr) != math.f64_bits(target)
	if has_trunc && attempt == 1 {
		return tr
	}
	shift := if has_trunc { attempt - 1 } else { attempt }
	if shift <= 0 || shift >= 64 {
		return none
	}
	pos_cur := f64_ordered_pos(current)
	pos_tgt := f64_ordered_pos(target)
	ulp_dist := if pos_cur > pos_tgt { pos_cur - pos_tgt } else { pos_tgt - pos_cur }
	step := ulp_dist >> u64(shift)
	if step == 0 {
		return none
	}
	pos_cand := if pos_cur > pos_tgt { pos_cur - step } else { pos_cur + step }
	cand := f64_from_ordered_pos(pos_cand)
	if f64_strictly_closer(cand, current, target) {
		return cand
	}
	return none
}

// shrink_bytes_into writes the attempt-th shrunk byte slice into out and returns (len, true) or (0, false).
pub fn shrink_bytes_into(current []u8, attempt int, mut out []u8) !(int, bool) {
	if attempt < 0 || current.len == 0 {
		return 0, false
	}
	if attempt == 0 {
		return 0, true
	}
	mut idx := 1
	if current.len > 1 {
		half := current.len / 2
		if attempt == idx {
			if out.len < half {
				return errors.new_literal(err_buffer_too_small, .invalid_input, 'output buffer too small')
			}
			for i in 0 .. half {
				out[i] = current[i]
			}
			return half, true
		}
		idx++
		second_len := current.len - half
		if attempt == idx {
			if out.len < second_len {
				return errors.new_literal(err_buffer_too_small, .invalid_input, 'output buffer too small')
			}
			for i in 0 .. second_len {
				out[i] = current[half + i]
			}
			return second_len, true
		}
		idx++
		// Single-byte deletions
		del_end := idx + current.len
		if attempt < del_end {
			skip := attempt - idx
			cand_len := current.len - 1
			if out.len < cand_len {
				return errors.new_literal(err_buffer_too_small, .invalid_input, 'output buffer too small')
			}
			mut pos := 0
			for i in 0 .. current.len {
				if i != skip {
					out[pos] = current[i]
					pos++
				}
			}
			return cand_len, true
		}
		idx = del_end
	}
	// Simplify non-zero bytes toward 0
	for i in 0 .. current.len {
		if current[i] > 0 {
			if attempt == idx {
				if out.len < current.len {
					return errors.new_literal(err_buffer_too_small, .invalid_input, 'output buffer too small')
				}
				for j in 0 .. current.len {
					out[j] = if j == i { u8(0) } else { current[j] }
				}
				return current.len, true
			}
			idx++
		}
	}
	return 0, false
}
