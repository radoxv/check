module check

import base.errors
import memory

// Maximum alphabet cardinality accepted by exhaustive sequence and pair combinators.
pub const max_exhaustive_alphabet_len = 4096

// Maximum sequence length accepted by ExhaustiveSeqConfig and ExhaustivePairConfig.
// Kept strictly below V's max_i32 slice sentinel and bounded for in-memory scratch allocation.
pub const max_exhaustive_seq_len = 65536

// Maximum number of chunk cut boundaries accepted by exhaustive chunk-split combinators.
pub const max_exhaustive_cuts = 4096

// ExhaustiveBudgetPolicy controls how exhaustive combinators handle domains larger than max_cases.
pub enum ExhaustiveBudgetPolicy {
	unset
	require_complete
	stop_at_budget
}

// PairOrder selects the deterministic enumeration order for run_exhaustive_pairs.
pub enum PairOrder {
	unset
	by_total_len
	by_first_then_second
}

// ChunkSplitPolicy controls whether chunk-split enumeration allows empty chunks.
pub enum ChunkSplitPolicy {
	unset
	non_empty_chunks
	allow_empty_chunks
}

// ExhaustiveStatus reports the terminal outcome of an exhaustive enumeration run.
pub enum ExhaustiveStatus {
	unset
	passed
	falsified
	budget_exhausted
	all_discarded
}

// ExhaustiveSeqFn evaluates one borrowed sequence slice against an oracle or invariant.
// Callers must not retain or free the borrowed slice after the callback returns.
pub type ExhaustiveSeqFn[T] = fn (seq []T, user_data voidptr) Verdict

// ExhaustivePairFn evaluates one borrowed pair of sequence slices against an oracle or invariant.
// Callers must not retain or free either borrowed slice after the callback returns.
pub type ExhaustivePairFn[T] = fn (a []T, b []T, user_data voidptr) Verdict

// ExhaustiveChunkSplitFn evaluates one deterministic chunk split of input.
// cuts holds sorted split offsets into input (empty for a single unsplit chunk).
// Callers must not retain or free cuts after the callback returns.
pub type ExhaustiveChunkSplitFn[T] = fn (input []T, cuts []int, user_data voidptr) Verdict

// PairLengths holds the decoded lengths returned by decode_exhaustive_pair_into.
pub struct PairLengths {
pub:
	len_a int
	len_b int
}

// ExhaustiveSeqConfig configures exhaustive single-sequence enumeration over lengths min_len..max_len.
pub struct ExhaustiveSeqConfig {
pub:
	min_len       int
	max_len       int
	max_cases     u64
	budget_policy ExhaustiveBudgetPolicy
}

// validate checks that c has an explicit budget policy, non-zero max_cases, and valid length bounds.
pub fn (c ExhaustiveSeqConfig) validate() ! {
	if c.budget_policy == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'unset exhaustive budget_policy')
	}
	if c.max_cases == 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_cases must be > 0')
	}
	if c.min_len < 0 || c.max_len < c.min_len {
		return errors.new_literal(err_invalid_range, .invalid_input, 'invalid exhaustive sequence length bounds')
	}
	if c.max_len > max_exhaustive_seq_len {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'max_len exceeds max_exhaustive_seq_len')
	}
}

// ExhaustivePairConfig configures exhaustive pair enumeration over min_len_a..max_len_a and min_len_b..max_len_b.
pub struct ExhaustivePairConfig {
pub:
	min_len_a     int
	max_len_a     int
	min_len_b     int
	max_len_b     int
	max_cases     u64
	budget_policy ExhaustiveBudgetPolicy
	order         PairOrder
}

// validate checks that c has explicit policies, non-zero max_cases, and valid pair length bounds.
pub fn (c ExhaustivePairConfig) validate() ! {
	if c.budget_policy == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'unset exhaustive budget_policy')
	}
	if c.order == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'unset exhaustive pair order')
	}
	if c.max_cases == 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_cases must be > 0')
	}
	if c.min_len_a < 0 || c.max_len_a < c.min_len_a || c.min_len_b < 0 || c.max_len_b < c.min_len_b {
		return errors.new_literal(err_invalid_range, .invalid_input, 'invalid exhaustive pair length bounds')
	}
	if c.max_len_a > max_exhaustive_seq_len || c.max_len_b > max_exhaustive_seq_len {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'pair max_len exceeds max_exhaustive_seq_len')
	}
}

// ExhaustiveChunkSplitConfig configures exhaustive chunk-cut enumeration over min_cuts..max_cuts cuts.
pub struct ExhaustiveChunkSplitConfig {
pub:
	min_cuts      int
	max_cuts      int
	max_cases     u64
	budget_policy ExhaustiveBudgetPolicy
	split_policy  ChunkSplitPolicy
}

// validate checks that c has explicit policies, non-zero max_cases, and valid cut bounds.
pub fn (c ExhaustiveChunkSplitConfig) validate() ! {
	if c.budget_policy == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'unset exhaustive budget_policy')
	}
	if c.split_policy == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'unset chunk split_policy')
	}
	if c.max_cases == 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_cases must be > 0')
	}
	if c.min_cuts < 0 || c.max_cuts < c.min_cuts {
		return errors.new_literal(err_invalid_range, .invalid_input, 'invalid chunk cut bounds')
	}
	if c.max_cuts > max_exhaustive_cuts {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'max_cuts exceeds max_exhaustive_cuts')
	}
}

// ExhaustiveSeqReport holds the outcome and optional minimal counterexample of run_exhaustive_seq.
// T must be a POD value type; counterexample stores shallow copies of alphabet elements.
pub struct ExhaustiveSeqReport[T] {
pub:
	status             ExhaustiveStatus
	passed             bool
	total_cases        u64
	cases_run          u64
	discards           u64
	failing_case_index u64
	failure_code       int
	has_counterexample bool
pub mut:
	counterexample []T
}

// destroy idempotently releases any owned counterexample slice in r.
pub fn (mut r ExhaustiveSeqReport[T]) destroy() {
	if r.counterexample.cap > 0 {
		unsafe { r.counterexample.free() }
	}
	r = ExhaustiveSeqReport[T]{}
}

// ExhaustivePairReport holds the outcome and optional first counterexample pair of run_exhaustive_pairs.
// T must be a POD value type; counterexample_a and counterexample_b store shallow copies of alphabet elements.
pub struct ExhaustivePairReport[T] {
pub:
	status             ExhaustiveStatus
	passed             bool
	total_cases        u64
	cases_run          u64
	discards           u64
	failing_case_index u64
	failure_code       int
	has_counterexample bool
pub mut:
	counterexample_a []T
	counterexample_b []T
}

// destroy idempotently releases any owned counterexample slices in r.
pub fn (mut r ExhaustivePairReport[T]) destroy() {
	if r.counterexample_a.cap > 0 {
		unsafe { r.counterexample_a.free() }
	}
	if r.counterexample_b.cap > 0 {
		unsafe { r.counterexample_b.free() }
	}
	r = ExhaustivePairReport[T]{}
}

// ExhaustiveChunkSplitReport holds the outcome and optional minimal failing cut offsets of run_exhaustive_chunk_splits.
pub struct ExhaustiveChunkSplitReport {
pub:
	status             ExhaustiveStatus
	passed             bool
	total_cases        u64
	cases_run          u64
	discards           u64
	failing_case_index u64
	failure_code       int
	has_counterexample bool
pub mut:
	failing_cuts []int
}

// destroy idempotently releases any owned failing_cuts slice in r.
pub fn (mut r ExhaustiveChunkSplitReport) destroy() {
	if r.failing_cuts.cap > 0 {
		unsafe { r.failing_cuts.free() }
	}
	r = ExhaustiveChunkSplitReport{}
}

fn checked_add_count(a u64, b u64) !u64 {
	return memory.checked_add_u64(a, b) or {
		errors.destroy_error(err)
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'exhaustive combinatorial count overflow')
	}
}

fn checked_mul_count(a u64, b u64) !u64 {
	return memory.checked_mul_u64(a, b) or {
		errors.destroy_error(err)
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'exhaustive combinatorial count overflow')
	}
}

fn checked_pow_u64(base u64, exp int) !u64 {
	if exp < 0 {
		return errors.new_literal(err_invalid_range, .invalid_input, 'negative exponent')
	}
	if exp == 0 || base == 1 {
		return u64(1)
	}
	if base == 0 {
		return u64(0)
	}
	mut result := u64(1)
	mut factor := base
	mut e := exp
	for e > 0 {
		if (e & 1) != 0 {
			result = checked_mul_count(result, factor)!
		}
		e >>= 1
		if e > 0 {
			factor = checked_mul_count(factor, factor)!
		}
	}
	return result
}

fn gcd_u64(a u64, b u64) u64 {
	mut x := a
	mut y := b
	for y != 0 {
		rem := x % y
		x = y
		y = rem
	}
	return x
}

fn checked_binomial_u64(n u64, k u64) !u64 {
	if k > n {
		return u64(0)
	}
	if k == 0 || k == n {
		return u64(1)
	}
	k_eff := if k < n - k { k } else { n - k }
	mut res := u64(1)
	base := n - k_eff
	for i := u64(1); i <= k_eff; i++ {
		num := checked_add_count(base, i)!
		g := gcd_u64(res, i)
		res_part := res / g
		den_part := i / g
		num_part := num / den_part
		res = checked_mul_count(res_part, num_part)!
	}
	return res
}

fn validate_alphabet[T](alphabet []T) ! {
	if alphabet.len == 0 {
		return errors.new_literal(err_empty_domain, .invalid_input, 'alphabet must not be empty')
	}
	if alphabet.len > max_exhaustive_alphabet_len {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'alphabet exceeds max_exhaustive_alphabet_len')
	}
	for i := 0; i < alphabet.len; i++ {
		// Non-reflexive values (such as IEEE NaN) cannot be checked for uniqueness.
		if alphabet[i] != alphabet[i] {
			return errors.new_literal(err_invalid_input, .invalid_input, 'alphabet contains non-reflexive symbol')
		}
		for j := i + 1; j < alphabet.len; j++ {
			if alphabet[i] == alphabet[j] {
				return errors.new_literal(err_invalid_input, .invalid_input, 'alphabet contains duplicate symbols')
			}
		}
	}
}

fn count_splits_for_k(input_len int, k int, split_policy ChunkSplitPolicy) !u64 {
	if k == 0 {
		return u64(1)
	}
	match split_policy {
		.unset {
			return errors.new_literal(err_invalid_config, .invalid_input, 'unset chunk split_policy')
		}
		.non_empty_chunks {
			if input_len < 2 || k > input_len - 1 {
				return u64(0)
			}
			return checked_binomial_u64(u64(input_len - 1), u64(k))
		}
		.allow_empty_chunks {
			n_plus_k := checked_add_count(u64(input_len), u64(k))!
			return checked_binomial_u64(n_plus_k, u64(k))
		}
	}
}

// count_exhaustive_seqs returns the exact sum of |alphabet|^L for L in min_len..max_len,
// failing closed with err_limit_exceeded on u64 overflow.
pub fn count_exhaustive_seqs(alphabet_len int, min_len int, max_len int) !u64 {
	if alphabet_len <= 0 {
		return errors.new_literal(err_empty_domain, .invalid_input, 'alphabet_len must be > 0')
	}
	if alphabet_len > max_exhaustive_alphabet_len {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'alphabet_len exceeds max_exhaustive_alphabet_len')
	}
	if min_len < 0 || max_len < min_len {
		return errors.new_literal(err_invalid_range, .invalid_input, 'invalid exhaustive sequence length bounds')
	}
	if alphabet_len == 1 {
		span := u64(max_len) - u64(min_len)
		return checked_add_count(span, u64(1))
	}
	base := u64(alphabet_len)
	mut pow := checked_pow_u64(base, min_len)!
	mut total := pow
	for l := min_len; l < max_len; l++ {
		pow = checked_mul_count(pow, base)!
		total = checked_add_count(total, pow)!
	}
	return total
}

// count_exhaustive_pairs returns the exact Cartesian cardinality of all sequence pairs
// over min_len_a..max_len_a and min_len_b..max_len_b, failing closed on u64 overflow.
pub fn count_exhaustive_pairs(alphabet_len int, min_len_a int, max_len_a int, min_len_b int, max_len_b int) !u64 {
	if alphabet_len <= 0 {
		return errors.new_literal(err_empty_domain, .invalid_input, 'alphabet_len must be > 0')
	}
	if alphabet_len > max_exhaustive_alphabet_len {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'alphabet_len exceeds max_exhaustive_alphabet_len')
	}
	if min_len_a < 0 || max_len_a < min_len_a || min_len_b < 0 || max_len_b < min_len_b {
		return errors.new_literal(err_invalid_range, .invalid_input, 'invalid exhaustive pair length bounds')
	}
	total_a := count_exhaustive_seqs(alphabet_len, min_len_a, max_len_a)!
	total_b := count_exhaustive_seqs(alphabet_len, min_len_b, max_len_b)!
	return checked_mul_count(total_a, total_b)
}

// count_exhaustive_chunk_splits returns the exact number of deterministic chunk splits
// over an input of length input_len for min_cuts..max_cuts under split_policy.
pub fn count_exhaustive_chunk_splits(input_len int, min_cuts int, max_cuts int, split_policy ChunkSplitPolicy) !u64 {
	if split_policy == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'unset chunk split_policy')
	}
	if input_len < 0 {
		return errors.new_literal(err_invalid_input, .invalid_input, 'input_len must be >= 0')
	}
	if min_cuts < 0 || max_cuts < min_cuts {
		return errors.new_literal(err_invalid_range, .invalid_input, 'invalid chunk cut bounds')
	}
	if max_cuts > max_exhaustive_cuts {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'max_cuts exceeds max_exhaustive_cuts')
	}
	mut total := u64(0)
	for k := min_cuts; k <= max_cuts; k++ {
		cnt := count_splits_for_k(input_len, k, split_policy)!
		if split_policy == .non_empty_chunks && k > 0 && cnt == 0 {
			break
		}
		total = checked_add_count(total, cnt)!
	}
	if total == 0 {
		return errors.new_literal(err_empty_domain, .invalid_input, 'no valid chunk splits for input_len and cut bounds')
	}
	return total
}

@[inline]
fn init_seq_buf[T](mut buf []T, mut digits []int, seq_len int, first_sym T) {
	for i := 0; i < seq_len; i++ {
		digits[i] = 0
		buf[i] = first_sym
	}
}

@[inline]
fn advance_odometer[T](mut buf []T, mut digits []int, seq_len int, alphabet []T) bool {
	alpha_len := alphabet.len
	first_sym := alphabet[0]
	mut pos := seq_len - 1
	for pos >= 0 {
		next_d := digits[pos] + 1
		if next_d < alpha_len {
			digits[pos] = next_d
			buf[pos] = alphabet[next_d]
			return true
		}
		digits[pos] = 0
		buf[pos] = first_sym
		pos--
	}
	return false
}

fn write_base_digits[T](alphabet []T, seq_len int, offset u64, mut out []T) {
	base := u64(alphabet.len)
	mut rem := offset
	for pos := seq_len - 1; pos >= 0; pos-- {
		digit := int(rem % base)
		out[pos] = alphabet[digit]
		rem /= base
	}
}

fn decode_seq_length_and_offset(alphabet_len int, min_len int, max_len int, case_index u64) !(int, u64) {
	if alphabet_len == 1 {
		return min_len + int(case_index), u64(0)
	}
	base := u64(alphabet_len)
	mut rem := case_index
	mut pow := checked_pow_u64(base, min_len)!
	for l := min_len; l <= max_len; l++ {
		if rem < pow {
			return l, rem
		}
		rem -= pow
		if l < max_len {
			pow = checked_mul_count(pow, base)!
		}
	}
	return errors.new_literal(err_invalid_range, .invalid_input, 'case_index out of range')
}

fn slices_overlap(ptr_a voidptr, len_a int, ptr_b voidptr, len_b int, elem_size u64) bool {
	if len_a <= 0 || len_b <= 0 || elem_size == 0 || ptr_a == unsafe { nil }
		|| ptr_b == unsafe { nil } {
		return false
	}
	bytes_a := memory.checked_mul_u64(u64(len_a), elem_size) or {
		errors.destroy_error(err)
		return true
	}
	bytes_b := memory.checked_mul_u64(u64(len_b), elem_size) or {
		errors.destroy_error(err)
		return true
	}
	a0 := u64(uint(ptr_a))
	b0 := u64(uint(ptr_b))
	a1 := memory.checked_add_u64(a0, bytes_a) or {
		errors.destroy_error(err)
		return true
	}
	b1 := memory.checked_add_u64(b0, bytes_b) or {
		errors.destroy_error(err)
		return true
	}
	return a0 < b1 && b0 < a1
}

// decode_exhaustive_seq_into writes the exact case_index-th sequence in shortlex order into out
// without heap allocation and returns its length. Leaves out unchanged on error.
// Rejects destination slices overlapping alphabet.
pub fn decode_exhaustive_seq_into[T](cfg ExhaustiveSeqConfig, alphabet []T, case_index u64, mut out []T) !int {
	cfg.validate()!
	validate_alphabet[T](alphabet)!
	total := count_exhaustive_seqs(alphabet.len, cfg.min_len, cfg.max_len)!
	if cfg.budget_policy == .require_complete && total > cfg.max_cases {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'exhaustive sequence domain exceeds max_cases')
	}
	if case_index >= total {
		return errors.new_literal(err_invalid_range, .invalid_input, 'case_index out of range')
	}
	seq_len, offset := decode_seq_length_and_offset(alphabet.len, cfg.min_len, cfg.max_len,
		case_index)!
	if out.len < seq_len {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination buffer too small for decoded sequence')
	}
	if slices_overlap(alphabet.data, alphabet.len, out.data, seq_len, u64(sizeof(T))) {
		return errors.new_literal(err_invalid_input, .invalid_input, 'destination buffer must not overlap alphabet')
	}
	write_base_digits[T](alphabet, seq_len, offset, mut out)
	return seq_len
}

// decode_exhaustive_pair_into writes the exact case_index-th pair (a, b) for cfg.order into
// out_a and out_b without heap allocation and returns their lengths. Leaves outputs unchanged on error.
// Rejects overlapping alphabet, out_a, or out_b slices.
pub fn decode_exhaustive_pair_into[T](cfg ExhaustivePairConfig, alphabet []T, case_index u64, mut out_a []T, mut out_b []T) !PairLengths {
	cfg.validate()!
	validate_alphabet[T](alphabet)!
	total := count_exhaustive_pairs(alphabet.len, cfg.min_len_a, cfg.max_len_a, cfg.min_len_b,
		cfg.max_len_b)!
	if cfg.budget_policy == .require_complete && total > cfg.max_cases {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'exhaustive pair domain exceeds max_cases')
	}
	if case_index >= total {
		return errors.new_literal(err_invalid_range, .invalid_input, 'case_index out of range')
	}
	mut len_a := 0
	mut len_b := 0
	mut off_a := u64(0)
	mut off_b := u64(0)
	if cfg.order == .by_first_then_second {
		total_b := count_exhaustive_seqs(alphabet.len, cfg.min_len_b, cfg.max_len_b)!
		idx_a := case_index / total_b
		idx_b := case_index % total_b
		len_a, off_a = decode_seq_length_and_offset(alphabet.len, cfg.min_len_a, cfg.max_len_a,
			idx_a)!
		len_b, off_b = decode_seq_length_and_offset(alphabet.len, cfg.min_len_b, cfg.max_len_b,
			idx_b)!
	} else {
		min_total := checked_add_count(u64(cfg.min_len_a), u64(cfg.min_len_b))!
		max_total := checked_add_count(u64(cfg.max_len_a), u64(cfg.max_len_b))!
		base := u64(alphabet.len)
		mut rem := case_index
		mut block_size := u64(1)
		if base > 1 {
			if min_total > u64(63) {
				return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'exhaustive combinatorial count overflow')
			}
			block_size = checked_pow_u64(base, int(min_total))!
		}
		mut found := false
		for total_len := min_total; total_len <= max_total; total_len++ {
			lo_from_b := if total_len > u64(cfg.max_len_b) {
				total_len - u64(cfg.max_len_b)
			} else {
				u64(0)
			}
			lo_a := if u64(cfg.min_len_a) > lo_from_b { u64(cfg.min_len_a) } else { lo_from_b }
			hi_from_b := total_len - u64(cfg.min_len_b)
			hi_a := if u64(cfg.max_len_a) < hi_from_b { u64(cfg.max_len_a) } else { hi_from_b }
			n_splits := (hi_a - lo_a) + u64(1)
			level_count := checked_mul_count(n_splits, block_size)!
			if rem < level_count {
				split_idx := rem / block_size
				pair_off := rem % block_size
				len_a = int(lo_a + split_idx)
				len_b = int(total_len - u64(len_a))
				count_b := checked_pow_u64(base, len_b)!
				off_a = pair_off / count_b
				off_b = pair_off % count_b
				found = true
				break
			}
			rem -= level_count
			if total_len < max_total && base > 1 {
				block_size = checked_mul_count(block_size, base)!
			}
		}
		if !found {
			return errors.new_literal(err_invalid_range, .invalid_input, 'case_index out of range')
		}
	}
	if out_a.len < len_a || out_b.len < len_b {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination buffer too small for decoded pair')
	}
	elem_sz := u64(sizeof(T))
	if slices_overlap(alphabet.data, alphabet.len, out_a.data, len_a, elem_sz)
		|| slices_overlap(alphabet.data, alphabet.len, out_b.data, len_b, elem_sz)
		|| slices_overlap(out_a.data, len_a, out_b.data, len_b, elem_sz) {
		return errors.new_literal(err_invalid_input, .invalid_input, 'decoded pair destination buffers must not overlap alphabet or each other')
	}
	write_base_digits[T](alphabet, len_a, off_a, mut out_a)
	write_base_digits[T](alphabet, len_b, off_b, mut out_b)
	return PairLengths{
		len_a: len_a
		len_b: len_b
	}
}

// decode_exhaustive_chunk_split_into writes the exact case_index-th cut offset list into out_cuts
// without heap allocation and returns the number of cuts. Uses O(1) final-slot arithmetic and
// O(log input_len) binomial binary search per earlier slot. Leaves out_cuts unchanged on error.
pub fn decode_exhaustive_chunk_split_into(cfg ExhaustiveChunkSplitConfig, input_len int, case_index u64, mut out_cuts []int) !int {
	cfg.validate()!
	if input_len < 0 {
		return errors.new_literal(err_invalid_input, .invalid_input, 'input_len must be >= 0')
	}
	total := count_exhaustive_chunk_splits(input_len, cfg.min_cuts, cfg.max_cuts, cfg.split_policy)!
	if cfg.budget_policy == .require_complete && total > cfg.max_cases {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'exhaustive chunk-split domain exceeds max_cases')
	}
	if case_index >= total {
		return errors.new_literal(err_invalid_range, .invalid_input, 'case_index out of range')
	}
	mut rem := case_index
	mut target_k := -1
	for k := cfg.min_cuts; k <= cfg.max_cuts; k++ {
		cnt := count_splits_for_k(input_len, k, cfg.split_policy)!
		if rem < cnt {
			target_k = k
			break
		}
		rem -= cnt
	}
	if target_k < 0 {
		return errors.new_literal(err_invalid_range, .invalid_input, 'case_index out of range')
	}
	if out_cuts.len < target_k {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination cuts buffer too small')
	}
	if target_k == 0 {
		return 0
	}
	if cfg.split_policy == .non_empty_chunks {
		mut next_pos := 1
		for slot := 0; slot < target_k; slot++ {
			rem_slots := target_k - 1 - slot
			if rem_slots == 0 {
				out_cuts[slot] = next_pos + int(rem)
				break
			}
			max_pos := input_len - 1 - rem_slots
			choose_r := u64(rem_slots + 1)
			total_here := checked_binomial_u64(u64(input_len - next_pos), choose_r)!
			mut lo := next_pos
			mut hi := max_pos
			for lo < hi {
				mid := lo + (hi - lo) / 2
				tail_after := checked_binomial_u64(u64(input_len - (mid + 1)), choose_r)!
				up_to_mid := total_here - tail_after
				if rem < up_to_mid {
					hi = mid
				} else {
					lo = mid + 1
				}
			}
			pos := lo
			before_pos := total_here - checked_binomial_u64(u64(input_len - pos), choose_r)!
			rem -= before_pos
			out_cuts[slot] = pos
			next_pos = pos + 1
		}
	} else {
		mut next_pos := 0
		for slot := 0; slot < target_k; slot++ {
			rem_slots := target_k - 1 - slot
			if rem_slots == 0 {
				out_cuts[slot] = next_pos + int(rem)
				break
			}
			choose_r := u64(rem_slots + 1)
			here_n := checked_add_count(u64(input_len - next_pos), choose_r)!
			total_here := checked_binomial_u64(here_n, choose_r)!
			mut lo := next_pos
			mut hi := input_len
			for lo < hi {
				mid := lo + (hi - lo) / 2
				next_n := checked_add_count(u64(input_len - (mid + 1)), choose_r)!
				tail_after := checked_binomial_u64(next_n, choose_r)!
				up_to_mid := total_here - tail_after
				if rem < up_to_mid {
					hi = mid
				} else {
					lo = mid + 1
				}
			}
			pos := lo
			pos_n := checked_add_count(u64(input_len - pos), choose_r)!
			before_pos := total_here - checked_binomial_u64(pos_n, choose_r)!
			rem -= before_pos
			out_cuts[slot] = pos
			next_pos = pos
		}
	}
	return target_k
}

// run_exhaustive_seq deterministically enumerates all POD-symbol sequences over alphabet of lengths
// min_len..max_len in shortlex order with zero per-iteration heap allocations, stopping
// immediately on the shortest, lexicographically earliest counterexample.
pub fn run_exhaustive_seq[T](cfg ExhaustiveSeqConfig, alphabet []T, prop ExhaustiveSeqFn[T], user_data voidptr) !ExhaustiveSeqReport[T] {
	cfg.validate()!
	if prop == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'property function must not be nil')
	}
	validate_alphabet[T](alphabet)!
	total := count_exhaustive_seqs(alphabet.len, cfg.min_len, cfg.max_len)!
	if cfg.budget_policy == .require_complete && total > cfg.max_cases {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'exhaustive sequence domain exceeds max_cases')
	}
	case_limit := if total < cfg.max_cases { total } else { cfg.max_cases }
	mut eff_max_len := cfg.max_len
	if case_limit < total {
		eff_max_len, _ = decode_seq_length_and_offset(alphabet.len, cfg.min_len, cfg.max_len,
			case_limit - u64(1))!
	}
	if eff_max_len > 0
		&& (!memory.check_array_metadata_cap(eff_max_len, u64(sizeof(T)))
			|| !memory.check_array_metadata_cap(eff_max_len, u64(sizeof(int)))) {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'max_len exceeds array capacity limit')
	}

	mut buf := if eff_max_len > 0 { []T{len: eff_max_len} } else { []T{} }
	mut digits := if eff_max_len > 0 { []int{len: eff_max_len} } else { []int{} }
	defer {
		if buf.cap > 0 {
			unsafe { buf.free() }
		}
		if digits.cap > 0 {
			unsafe { digits.free() }
		}
	}

	first_sym := alphabet[0]
	mut cases_run := u64(0)
	mut discards := u64(0)
	mut found_fail := false
	mut hit_unset := false
	mut fail_len := 0
	mut fail_index := u64(0)
	mut fail_code := 0

	for seq_len := cfg.min_len; seq_len <= eff_max_len; seq_len++ {
		if found_fail || hit_unset || cases_run >= case_limit {
			break
		}
		init_seq_buf[T](mut buf, mut digits, seq_len, first_sym)
		for {
			cur_index := cases_run
			view := if seq_len == 0 { []T{} } else { buf[..seq_len] }
			v := prop(view, user_data)
			if v.status == .unset {
				hit_unset = true
				break
			}
			cases_run++
			if v.status == .fail {
				found_fail = true
				fail_len = seq_len
				fail_index = cur_index
				fail_code = v.failure_code
				break
			}
			if v.status == .discard {
				discards++
			}
			if cases_run >= case_limit {
				break
			}
			if !advance_odometer[T](mut buf, mut digits, seq_len, alphabet) {
				break
			}
		}
	}

	if hit_unset {
		return errors.new_literal(err_invalid_verdict, .invalid_input, 'exhaustive property returned unset verdict')
	}
	if found_fail {
		mut ce := []T{}
		if fail_len > 0 {
			ce = []T{len: fail_len}
			for i := 0; i < fail_len; i++ {
				ce[i] = buf[i]
			}
		}
		return ExhaustiveSeqReport[T]{
			status:             .falsified
			passed:             false
			total_cases:        total
			cases_run:          cases_run
			discards:           discards
			failing_case_index: fail_index
			failure_code:       fail_code
			has_counterexample: true
			counterexample:     ce
		}
	}
	if cases_run < total {
		return ExhaustiveSeqReport[T]{
			status:      .budget_exhausted
			passed:      false
			total_cases: total
			cases_run:   cases_run
			discards:    discards
		}
	}
	if discards == cases_run {
		return ExhaustiveSeqReport[T]{
			status:      .all_discarded
			passed:      false
			total_cases: total
			cases_run:   cases_run
			discards:    discards
		}
	}
	return ExhaustiveSeqReport[T]{
		status:      .passed
		passed:      true
		total_cases: total
		cases_run:   cases_run
		discards:    discards
	}
}

// run_exhaustive_pairs deterministically enumerates all POD-symbol sequence pairs (a, b) over
// alphabet according to cfg.order with zero per-iteration heap allocations, stopping immediately
// on the first counterexample in cfg.order (shortest combined length len(a) + len(b) under
// .by_total_len; shortest a then b under .by_first_then_second).
pub fn run_exhaustive_pairs[T](cfg ExhaustivePairConfig, alphabet []T, prop ExhaustivePairFn[T], user_data voidptr) !ExhaustivePairReport[T] {
	cfg.validate()!
	if prop == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'property function must not be nil')
	}
	validate_alphabet[T](alphabet)!
	total := count_exhaustive_pairs(alphabet.len, cfg.min_len_a, cfg.max_len_a, cfg.min_len_b,
		cfg.max_len_b)!
	if cfg.budget_policy == .require_complete && total > cfg.max_cases {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'exhaustive pair domain exceeds max_cases')
	}
	case_limit := if total < cfg.max_cases { total } else { cfg.max_cases }
	mut eff_max_a := cfg.max_len_a
	mut eff_max_b := cfg.max_len_b
	if case_limit < total {
		last_idx := case_limit - u64(1)
		if cfg.order == .by_first_then_second {
			total_b := count_exhaustive_seqs(alphabet.len, cfg.min_len_b, cfg.max_len_b)!
			last_a_idx := last_idx / total_b
			eff_max_a, _ = decode_seq_length_and_offset(alphabet.len, cfg.min_len_a, cfg.max_len_a,
				last_a_idx)!
			if last_a_idx == 0 {
				eff_max_b, _ = decode_seq_length_and_offset(alphabet.len, cfg.min_len_b,
					cfg.max_len_b, last_idx)!
			}
		} else {
			min_total := checked_add_count(u64(cfg.min_len_a), u64(cfg.min_len_b))!
			max_total := checked_add_count(u64(cfg.max_len_a), u64(cfg.max_len_b))!
			base := u64(alphabet.len)
			mut rem := last_idx
			mut block_size := u64(1)
			if base > 1 {
				if min_total > u64(63) {
					return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'exhaustive combinatorial count overflow')
				}
				block_size = checked_pow_u64(base, int(min_total))!
			}
			mut reached_a := cfg.min_len_a
			mut reached_b := cfg.min_len_b
			for total_len := min_total; total_len <= max_total; total_len++ {
				lo_from_b := if total_len > u64(cfg.max_len_b) {
					total_len - u64(cfg.max_len_b)
				} else {
					u64(0)
				}
				lo_a := if u64(cfg.min_len_a) > lo_from_b { u64(cfg.min_len_a) } else { lo_from_b }
				hi_from_b := total_len - u64(cfg.min_len_b)
				hi_a := if u64(cfg.max_len_a) < hi_from_b { u64(cfg.max_len_a) } else { hi_from_b }
				n_splits := (hi_a - lo_a) + u64(1)
				level_count := checked_mul_count(n_splits, block_size)!
				max_b_here := int(total_len - lo_a)
				if max_b_here > reached_b {
					reached_b = max_b_here
				}
				if rem < level_count {
					last_a := int(lo_a + (rem / block_size))
					if last_a > reached_a {
						reached_a = last_a
					}
					break
				}
				if int(hi_a) > reached_a {
					reached_a = int(hi_a)
				}
				rem -= level_count
				if total_len < max_total && base > 1 {
					block_size = checked_mul_count(block_size, base)!
				}
			}
			eff_max_a = reached_a
			eff_max_b = reached_b
		}
	}
	if eff_max_a > 0
		&& (!memory.check_array_metadata_cap(eff_max_a, u64(sizeof(T)))
			|| !memory.check_array_metadata_cap(eff_max_a, u64(sizeof(int)))) {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'max_len_a exceeds array capacity limit')
	}
	if eff_max_b > 0
		&& (!memory.check_array_metadata_cap(eff_max_b, u64(sizeof(T)))
			|| !memory.check_array_metadata_cap(eff_max_b, u64(sizeof(int)))) {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'max_len_b exceeds array capacity limit')
	}

	mut buf_a := if eff_max_a > 0 { []T{len: eff_max_a} } else { []T{} }
	mut digits_a := if eff_max_a > 0 { []int{len: eff_max_a} } else { []int{} }
	mut buf_b := if eff_max_b > 0 { []T{len: eff_max_b} } else { []T{} }
	mut digits_b := if eff_max_b > 0 { []int{len: eff_max_b} } else { []int{} }
	defer {
		if buf_a.cap > 0 {
			unsafe { buf_a.free() }
		}
		if digits_a.cap > 0 {
			unsafe { digits_a.free() }
		}
		if buf_b.cap > 0 {
			unsafe { buf_b.free() }
		}
		if digits_b.cap > 0 {
			unsafe { digits_b.free() }
		}
	}

	first_sym := alphabet[0]
	mut cases_run := u64(0)
	mut discards := u64(0)
	mut found_fail := false
	mut hit_unset := false
	mut fail_len_a := 0
	mut fail_len_b := 0
	mut fail_index := u64(0)
	mut fail_code := 0

	if cfg.order == .by_first_then_second {
		for len_a := cfg.min_len_a; len_a <= cfg.max_len_a; len_a++ {
			if found_fail || hit_unset || cases_run >= case_limit {
				break
			}
			init_seq_buf[T](mut buf_a, mut digits_a, len_a, first_sym)
			for {
				view_a := if len_a == 0 { []T{} } else { buf_a[..len_a] }
				for len_b := cfg.min_len_b; len_b <= cfg.max_len_b; len_b++ {
					if found_fail || hit_unset || cases_run >= case_limit {
						break
					}
					init_seq_buf[T](mut buf_b, mut digits_b, len_b, first_sym)
					for {
						cur_index := cases_run
						view_b := if len_b == 0 { []T{} } else { buf_b[..len_b] }
						v := prop(view_a, view_b, user_data)
						if v.status == .unset {
							hit_unset = true
							break
						}
						cases_run++
						if v.status == .fail {
							found_fail = true
							fail_len_a = len_a
							fail_len_b = len_b
							fail_index = cur_index
							fail_code = v.failure_code
							break
						}
						if v.status == .discard {
							discards++
						}
						if cases_run >= case_limit {
							break
						}
						if !advance_odometer[T](mut buf_b, mut digits_b, len_b, alphabet) {
							break
						}
					}
				}
				if found_fail || hit_unset || cases_run >= case_limit {
					break
				}
				if !advance_odometer[T](mut buf_a, mut digits_a, len_a, alphabet) {
					break
				}
			}
		}
	} else {
		min_total := checked_add_count(u64(cfg.min_len_a), u64(cfg.min_len_b))!
		max_total := checked_add_count(u64(cfg.max_len_a), u64(cfg.max_len_b))!
		for total_len := min_total; total_len <= max_total; total_len++ {
			if found_fail || hit_unset || cases_run >= case_limit {
				break
			}
			lo_from_b := if total_len > u64(cfg.max_len_b) {
				total_len - u64(cfg.max_len_b)
			} else {
				u64(0)
			}
			lo_a := if u64(cfg.min_len_a) > lo_from_b { u64(cfg.min_len_a) } else { lo_from_b }
			hi_from_b := total_len - u64(cfg.min_len_b)
			hi_a := if u64(cfg.max_len_a) < hi_from_b { u64(cfg.max_len_a) } else { hi_from_b }
			for len_a := int(lo_a); len_a <= int(hi_a); len_a++ {
				if found_fail || hit_unset || cases_run >= case_limit {
					break
				}
				len_b := int(total_len - u64(len_a))
				init_seq_buf[T](mut buf_a, mut digits_a, len_a, first_sym)
				for {
					view_a := if len_a == 0 { []T{} } else { buf_a[..len_a] }
					init_seq_buf[T](mut buf_b, mut digits_b, len_b, first_sym)
					for {
						cur_index := cases_run
						view_b := if len_b == 0 { []T{} } else { buf_b[..len_b] }
						v := prop(view_a, view_b, user_data)
						if v.status == .unset {
							hit_unset = true
							break
						}
						cases_run++
						if v.status == .fail {
							found_fail = true
							fail_len_a = len_a
							fail_len_b = len_b
							fail_index = cur_index
							fail_code = v.failure_code
							break
						}
						if v.status == .discard {
							discards++
						}
						if cases_run >= case_limit {
							break
						}
						if !advance_odometer[T](mut buf_b, mut digits_b, len_b, alphabet) {
							break
						}
					}
					if found_fail || hit_unset || cases_run >= case_limit {
						break
					}
					if !advance_odometer[T](mut buf_a, mut digits_a, len_a, alphabet) {
						break
					}
				}
			}
		}
	}

	if hit_unset {
		return errors.new_literal(err_invalid_verdict, .invalid_input, 'exhaustive pair property returned unset verdict')
	}
	if found_fail {
		mut ce_a := []T{}
		if fail_len_a > 0 {
			ce_a = []T{len: fail_len_a}
			for i := 0; i < fail_len_a; i++ {
				ce_a[i] = buf_a[i]
			}
		}
		mut ce_b := []T{}
		if fail_len_b > 0 {
			ce_b = []T{len: fail_len_b}
			for i := 0; i < fail_len_b; i++ {
				ce_b[i] = buf_b[i]
			}
		}
		return ExhaustivePairReport[T]{
			status:             .falsified
			passed:             false
			total_cases:        total
			cases_run:          cases_run
			discards:           discards
			failing_case_index: fail_index
			failure_code:       fail_code
			has_counterexample: true
			counterexample_a:   ce_a
			counterexample_b:   ce_b
		}
	}
	if cases_run < total {
		return ExhaustivePairReport[T]{
			status:      .budget_exhausted
			passed:      false
			total_cases: total
			cases_run:   cases_run
			discards:    discards
		}
	}
	if discards == cases_run {
		return ExhaustivePairReport[T]{
			status:      .all_discarded
			passed:      false
			total_cases: total
			cases_run:   cases_run
			discards:    discards
		}
	}
	return ExhaustivePairReport[T]{
		status:      .passed
		passed:      true
		total_cases: total
		cases_run:   cases_run
		discards:    discards
	}
}

@[inline]
fn advance_cuts_non_empty(mut cuts []int, k int, input_len int) bool {
	mut pos := k - 1
	for pos >= 0 && cuts[pos] == input_len - k + pos {
		pos--
	}
	if pos < 0 {
		return false
	}
	cuts[pos]++
	for j := pos + 1; j < k; j++ {
		cuts[j] = cuts[j - 1] + 1
	}
	return true
}

@[inline]
fn advance_cuts_allow_empty(mut cuts []int, k int, input_len int) bool {
	mut pos := k - 1
	for pos >= 0 && cuts[pos] == input_len {
		pos--
	}
	if pos < 0 {
		return false
	}
	val := cuts[pos] + 1
	for j := pos; j < k; j++ {
		cuts[j] = val
	}
	return true
}

// run_exhaustive_chunk_splits deterministically enumerates all chunk cut boundary lists over input
// for min_cuts..max_cuts in ascending cut-count, lexicographic offset order with zero per-iteration
// heap allocations, stopping immediately on the minimal failing split.
pub fn run_exhaustive_chunk_splits[T](cfg ExhaustiveChunkSplitConfig, input []T, prop ExhaustiveChunkSplitFn[T], user_data voidptr) !ExhaustiveChunkSplitReport {
	cfg.validate()!
	if prop == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'property function must not be nil')
	}
	total := count_exhaustive_chunk_splits(input.len, cfg.min_cuts, cfg.max_cuts, cfg.split_policy)!
	if cfg.budget_policy == .require_complete && total > cfg.max_cases {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'exhaustive chunk-split domain exceeds max_cases')
	}
	case_limit := if total < cfg.max_cases { total } else { cfg.max_cases }
	mut eff_max_cuts := if cfg.split_policy == .non_empty_chunks {
		if input.len < 2 {
			0
		} else if cfg.max_cuts < input.len - 1 {
			cfg.max_cuts
		} else {
			input.len - 1
		}
	} else {
		cfg.max_cuts
	}
	if case_limit < total {
		mut rem := case_limit - u64(1)
		for k := cfg.min_cuts; k <= eff_max_cuts; k++ {
			cnt := count_splits_for_k(input.len, k, cfg.split_policy)!
			if rem < cnt {
				eff_max_cuts = k
				break
			}
			rem -= cnt
		}
	}
	if eff_max_cuts > 0 && !memory.check_array_metadata_cap(eff_max_cuts, u64(sizeof(int))) {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'max_cuts exceeds array capacity limit')
	}

	mut cuts := if eff_max_cuts > 0 { []int{len: eff_max_cuts} } else { []int{} }
	defer {
		if cuts.cap > 0 {
			unsafe { cuts.free() }
		}
	}

	mut cases_run := u64(0)
	mut discards := u64(0)
	mut found_fail := false
	mut hit_unset := false
	mut fail_k := 0
	mut fail_index := u64(0)
	mut fail_code := 0

	for k := cfg.min_cuts; k <= eff_max_cuts; k++ {
		if found_fail || hit_unset || cases_run >= case_limit {
			break
		}
		if k == 0 {
			cur_index := cases_run
			empty_cuts := []int{}
			v := prop(input, empty_cuts, user_data)
			if v.status == .unset {
				hit_unset = true
				break
			}
			cases_run++
			if v.status == .fail {
				found_fail = true
				fail_k = 0
				fail_index = cur_index
				fail_code = v.failure_code
				break
			}
			if v.status == .discard {
				discards++
			}
			continue
		}
		if cfg.split_policy == .non_empty_chunks {
			for i := 0; i < k; i++ {
				cuts[i] = i + 1
			}
		} else {
			for i := 0; i < k; i++ {
				cuts[i] = 0
			}
		}
		for {
			cur_index := cases_run
			view_cuts := cuts[..k]
			v := prop(input, view_cuts, user_data)
			if v.status == .unset {
				hit_unset = true
				break
			}
			cases_run++
			if v.status == .fail {
				found_fail = true
				fail_k = k
				fail_index = cur_index
				fail_code = v.failure_code
				break
			}
			if v.status == .discard {
				discards++
			}
			if cases_run >= case_limit {
				break
			}
			has_next := if cfg.split_policy == .non_empty_chunks {
				advance_cuts_non_empty(mut cuts, k, input.len)
			} else {
				advance_cuts_allow_empty(mut cuts, k, input.len)
			}
			if !has_next {
				break
			}
		}
	}

	if hit_unset {
		return errors.new_literal(err_invalid_verdict, .invalid_input, 'exhaustive chunk-split property returned unset verdict')
	}
	if found_fail {
		mut failing := []int{}
		if fail_k > 0 {
			failing = []int{len: fail_k}
			for i := 0; i < fail_k; i++ {
				failing[i] = cuts[i]
			}
		}
		return ExhaustiveChunkSplitReport{
			status:             .falsified
			passed:             false
			total_cases:        total
			cases_run:          cases_run
			discards:           discards
			failing_case_index: fail_index
			failure_code:       fail_code
			has_counterexample: true
			failing_cuts:       failing
		}
	}
	if cases_run < total {
		return ExhaustiveChunkSplitReport{
			status:      .budget_exhausted
			passed:      false
			total_cases: total
			cases_run:   cases_run
			discards:    discards
		}
	}
	if discards == cases_run {
		return ExhaustiveChunkSplitReport{
			status:      .all_discarded
			passed:      false
			total_cases: total
			cases_run:   cases_run
			discards:    discards
		}
	}
	return ExhaustiveChunkSplitReport{
		status:      .passed
		passed:      true
		total_cases: total
		cases_run:   cases_run
		discards:    discards
	}
}
