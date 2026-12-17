// Module fuzz provides bounded feedback-guided and mutational fuzzing:
// target-bound deduplicated Corpus, deterministic zero-alloc byte Mutator,
// CRC32C-framed Case persistence and version-checked replay, and deterministic
// ddmin crash minimization.
module fuzz

import base.errors
import check
import kernels.bits
import kernels.random
import memory

// Local stable error codes for module check.fuzz (40100..40199).
pub const err_invalid_config = 40101
pub const err_uninitialized = 40102
pub const err_invalid_input = 40103
pub const err_input_too_large = 40104
pub const err_corpus_full = 40105
pub const err_empty_corpus = 40106
pub const err_index_out_of_bounds = 40107
pub const err_buffer_too_small = 40108
pub const err_corrupt_case = 40109
pub const err_target_version_mismatch = 40110
pub const err_limit_exceeded = 40111
pub const err_replay_non_reproducible = 40112

const case_frame_header_len = 52
const case_frame_crc_len = 4
const case_frame_min_len = 56
const case_frame_version = u16(1)
// Kept strictly below V 0.5.3's max_i32 array.slice sentinel even after adding
// case_frame_header_len + case_frame_crc_len so full encoded frame lengths and
// caller dst[..written] slices never hit max_i32.
const max_safe_input_bytes = int(max_i32) - case_frame_min_len - 1

pub enum TargetStatus {
	unset
	ok
	interesting
	crash
	invalid_rejected
}

pub struct TargetOutcome {
pub:
	status        TargetStatus
	coverage_hash u64
	error_code    int
}

pub type TargetFn = fn (input []u8, user_data voidptr) TargetOutcome

pub struct TargetConfig {
pub:
	target_id       u64
	target_version  u32
	max_input_bytes int
	func            TargetFn = unsafe { nil }
	user_data       voidptr
}

pub struct Target {
	id          u64
	ver         u32
	max_bytes   int
	func        TargetFn = unsafe { nil }
	user_data   voidptr
	initialized bool
}

// new_target validates cfg and constructs a pure-value Target handle.
pub fn new_target(cfg TargetConfig) !Target {
	if cfg.target_id == 0 || cfg.target_version == 0 || cfg.max_input_bytes <= 0
		|| cfg.max_input_bytes > max_safe_input_bytes || cfg.func == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid target configuration')
	}
	return Target{
		id:          cfg.target_id
		ver:         cfg.target_version
		max_bytes:   cfg.max_input_bytes
		func:        cfg.func
		user_data:   cfg.user_data
		initialized: true
	}
}

// is_valid reports whether t is initialized with valid target metadata and callback.
pub fn (t Target) is_valid() bool {
	return t.initialized && t.id != 0 && t.ver != 0 && t.max_bytes > 0
		&& t.max_bytes <= max_safe_input_bytes && t.func != unsafe { nil }
}

// target_id returns the target identifier bound to t.
pub fn (t Target) target_id() u64 {
	return t.id
}

// target_version returns the target version bound to t.
pub fn (t Target) target_version() u32 {
	return t.ver
}

// max_input_bytes returns the maximum input byte length accepted by t.
pub fn (t Target) max_input_bytes() int {
	return t.max_bytes
}

pub enum CrashMatchPolicy {
	unset
	any_crash
	exact_error_code
}

pub struct MinimizeConfig {
pub:
	max_steps    int
	max_attempts int
	crash_match  CrashMatchPolicy
}

pub struct MinimizeStats {
pub:
	original_len     int
	minimized_len    int
	steps_succeeded  int
	attempts_run     int
	budget_exhausted bool
}

pub struct Case {
mut:
	data        []u8
	seed_val    check.Seed
	t_id        u64
	t_ver       u32
	cov_hash    u64
	cont_hash   u64
	crash_code  int
	initialized bool
}

fn clone_bytes(src []u8) []u8 {
	if src.len == 0 {
		return []u8{}
	}
	mut out := []u8{len: src.len}
	for i := 0; i < src.len; i++ {
		out[i] = src[i]
	}
	return out
}

fn bytes_equal(a []u8, b []u8) bool {
	if a.len != b.len {
		return false
	}
	for i := 0; i < a.len; i++ {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

fn hash_bytes_64(data []u8) u64 {
	mut h := u64(0xcbf29ce484222325)
	for b in data {
		h ^= u64(b)
		h *= u64(0x100000001b3)
	}
	h ^= h >> 30
	h *= u64(0xbf58476d1ce4e5b9)
	h ^= h >> 27
	h *= u64(0x94d049bb133111eb)
	return h ^ (h >> 31)
}

fn write_le_u16(mut dst []u8, off int, v u16) {
	dst[off] = u8(v & 0xff)
	dst[off + 1] = u8((v >> 8) & 0xff)
}

fn write_le_u32(mut dst []u8, off int, v u32) {
	dst[off] = u8(v & 0xff)
	dst[off + 1] = u8((v >> 8) & 0xff)
	dst[off + 2] = u8((v >> 16) & 0xff)
	dst[off + 3] = u8((v >> 24) & 0xff)
}

fn write_le_u64(mut dst []u8, off int, v u64) {
	for i := 0; i < 8; i++ {
		dst[off + i] = u8((v >> u64(i * 8)) & u64(0xff))
	}
}

fn read_le_u16(src []u8, off int) u16 {
	return u16(src[off]) | (u16(src[off + 1]) << 8)
}

fn read_le_u32(src []u8, off int) u32 {
	return u32(src[off]) | (u32(src[off + 1]) << 8) | (u32(src[off + 2]) << 16) | (u32(src[off + 3]) << 24)
}

fn read_le_u64(src []u8, off int) u64 {
	mut v := u64(0)
	for i := 0; i < 8; i++ {
		v |= u64(src[off + i]) << u64(i * 8)
	}
	return v
}

// new_case constructs a single-owner Case owning a private copy of input.
pub fn new_case(input []u8, max_input_bytes int, seed check.Seed, target_id u64, target_version u32, coverage_hash u64, crash_error_code int) !Case {
	if max_input_bytes <= 0 || !seed.is_valid() || target_id == 0 || target_version == 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid case configuration')
	}
	if i64(crash_error_code) < i64(min_i32) || i64(crash_error_code) > i64(max_i32) {
		return errors.new_literal(err_invalid_input, .invalid_input, 'crash_error_code out of i32 range')
	}
	if input.len > max_safe_input_bytes {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'case input exceeds max safe input length')
	}
	if input.len > max_input_bytes {
		return errors.new_literal(err_input_too_large, .limit_exceeded, 'case input exceeds max_input_bytes')
	}
	owned := clone_bytes(input)
	return Case{
		data:        owned
		seed_val:    seed
		t_id:        target_id
		t_ver:       target_version
		cov_hash:    coverage_hash
		cont_hash:   hash_bytes_64(owned)
		crash_code:  crash_error_code
		initialized: true
	}
}

// is_valid reports whether c is an initialized Case.
pub fn (c &Case) is_valid() bool {
	return c.initialized && c.t_id != 0 && c.t_ver != 0 && c.seed_val.is_valid()
}

// len returns the byte length of c's payload.
pub fn (c &Case) len() int {
	if !c.is_valid() {
		return 0
	}
	return c.data.len
}

// bytes returns a borrowed non-owning view of c's payload while c is live.
pub fn (c &Case) bytes() []u8 {
	if !c.is_valid() {
		return []u8{}
	}
	return c.data
}

// content_hash returns the 64-bit content hash of c's payload.
pub fn (c &Case) content_hash() u64 {
	if !c.is_valid() {
		return 0
	}
	return c.cont_hash
}

// coverage_hash returns the coverage hash recorded on c.
pub fn (c &Case) coverage_hash() u64 {
	if !c.is_valid() {
		return 0
	}
	return c.cov_hash
}

// crash_error_code returns the crash error code recorded on c.
pub fn (c &Case) crash_error_code() int {
	if !c.is_valid() {
		return 0
	}
	return c.crash_code
}

// seed returns the Seed recorded on c.
pub fn (c &Case) seed() check.Seed {
	if !c.is_valid() {
		return check.Seed{}
	}
	return c.seed_val
}

// target_id returns the target identifier bound to c.
pub fn (c &Case) target_id() u64 {
	if !c.is_valid() {
		return 0
	}
	return c.t_id
}

// target_version returns the target version bound to c.
pub fn (c &Case) target_version() u32 {
	if !c.is_valid() {
		return 0
	}
	return c.t_ver
}

// destroy releases heap memory owned by c idempotently.
pub fn (mut c Case) destroy() {
	if c.data.cap > 0 {
		unsafe {
			c.data.free()
		}
	}
	c.data = []u8{}
	c.seed_val = check.Seed{}
	c.t_id = 0
	c.t_ver = 0
	c.cov_hash = 0
	c.cont_hash = 0
	c.crash_code = 0
	c.initialized = false
}

// replay executes c against target after verifying target identity, version, and size bounds.
pub fn (c &Case) replay(target Target) !TargetOutcome {
	if !c.is_valid() || !target.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized case or target')
	}
	if c.t_id != target.id || c.t_ver != target.ver {
		return errors.new_literal(err_target_version_mismatch, .conflict, 'case target id or version mismatch')
	}
	if c.data.len > target.max_bytes {
		return errors.new_literal(err_input_too_large, .limit_exceeded, 'case input exceeds target max_input_bytes')
	}
	outcome := target.func(c.data, target.user_data)
	if outcome.status == .unset {
		return errors.new_literal(err_invalid_input, .invalid_input, 'target returned unset status')
	}
	return outcome
}

fn outcome_matches_crash(outcome TargetOutcome, expected_code int, policy CrashMatchPolicy) !bool {
	if outcome.status == .unset {
		return errors.new_literal(err_invalid_input, .invalid_input, 'target returned unset status')
	}
	if outcome.status != .crash {
		return false
	}
	if policy == .exact_error_code {
		return outcome.error_code == expected_code
	}
	return true
}

fn copy_slice_into(mut dst []u8, dst_off int, src []u8) {
	for i := 0; i < src.len; i++ {
		dst[dst_off + i] = src[i]
	}
}

fn copy_range_into(mut dst []u8, dst_off int, src []u8, src_off int, count int) {
	for i := 0; i < count; i++ {
		dst[dst_off + i] = src[src_off + i]
	}
}

// minimize deterministically shrinks a reproducible crashing Case via ddmin and byte reduction.
// Always returns a freshly owned, independently destroyable Case.
pub fn (c &Case) minimize(target Target, cfg MinimizeConfig) !(Case, MinimizeStats) {
	if !c.is_valid() || !target.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized case or target')
	}
	if cfg.crash_match == .unset || cfg.max_steps <= 0 || cfg.max_attempts <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid minimize configuration')
	}
	baseline := c.replay(target)!
	if baseline.status != .crash
		|| (cfg.crash_match == .exact_error_code && baseline.error_code != c.crash_code) {
		return errors.new_literal(err_replay_non_reproducible, .conflict, 'baseline case does not reproduce expected crash')
	}

	mut best_buf := clone_bytes(c.data)
	mut cand_buf := if c.data.len > 0 { []u8{len: c.data.len} } else { []u8{} }
	defer {
		if best_buf.cap > 0 {
			unsafe {
				best_buf.free()
			}
		}
		if cand_buf.cap > 0 {
			unsafe {
				cand_buf.free()
			}
		}
	}

	mut best_len := c.data.len
	mut best_code := baseline.error_code
	mut best_cov := baseline.coverage_hash
	mut steps_succeeded := 0
	mut attempts_run := 0
	mut budget_exhausted := false

	// Phase 0: check empty input immediately so empty-crashing cases shrink in 1 attempt.
	mut empty_tested_non_matching := false
	if best_len > 0 && !budget_exhausted {
		if attempts_run >= cfg.max_attempts || steps_succeeded >= cfg.max_steps {
			budget_exhausted = true
		} else {
			attempts_run++
			empty_out := target.func([]u8{}, target.user_data)
			if outcome_matches_crash(empty_out, c.crash_code, cfg.crash_match)! {
				best_len = 0
				best_code = empty_out.error_code
				best_cov = empty_out.coverage_hash
				steps_succeeded++
			} else {
				empty_tested_non_matching = true
			}
		}
	}

	// Phase 1: Zeller ddmin chunk deletion (complement-first with circular resume + subset-on-stall).
	mut n := 2
	mut comp_start := 0
	mut one_minimal_deleted := best_len == 0 || (best_len == 1 && empty_tested_non_matching)
	for best_len >= 2 && !budget_exhausted {
		mut made_progress := false
		if comp_start >= n {
			comp_start = 0
		}
		mut all_complements_checked := true
		for off := 0; off < n; off++ {
			if attempts_run >= cfg.max_attempts || steps_succeeded >= cfg.max_steps {
				budget_exhausted = true
				all_complements_checked = false
				break
			}
			chunk_idx := (comp_start + off) % n
			start := int((u64(chunk_idx) * u64(best_len)) / u64(n))
			end := int((u64(chunk_idx + 1) * u64(best_len)) / u64(n))
			if end <= start {
				continue
			}
			cand_len := best_len - (end - start)
			copy_slice_into(mut cand_buf, 0, best_buf[..start])
			copy_slice_into(mut cand_buf, start, best_buf[end..best_len])
			attempts_run++
			outcome := target.func(cand_buf[..cand_len], target.user_data)
			if outcome_matches_crash(outcome, c.crash_code, cfg.crash_match)! {
				copy_slice_into(mut best_buf, 0, cand_buf[..cand_len])
				best_len = cand_len
				best_code = outcome.error_code
				best_cov = outcome.coverage_hash
				steps_succeeded++
				made_progress = true
				all_complements_checked = false
				new_n := if n > 2 { n - 1 } else { 2 }
				n = if new_n > best_len { best_len } else { new_n }
				comp_start = if n > 0 { chunk_idx % n } else { 0 }
				break
			}
		}
		if budget_exhausted {
			break
		}
		if !made_progress && n >= 3 {
			for chunk_idx := 0; chunk_idx < n; chunk_idx++ {
				if attempts_run >= cfg.max_attempts || steps_succeeded >= cfg.max_steps {
					budget_exhausted = true
					break
				}
				start := int((u64(chunk_idx) * u64(best_len)) / u64(n))
				end := int((u64(chunk_idx + 1) * u64(best_len)) / u64(n))
				cand_len := end - start
				if cand_len <= 0 || cand_len == best_len {
					continue
				}
				copy_slice_into(mut cand_buf, 0, best_buf[start..end])
				attempts_run++
				outcome := target.func(cand_buf[..cand_len], target.user_data)
				if outcome_matches_crash(outcome, c.crash_code, cfg.crash_match)! {
					copy_slice_into(mut best_buf, 0, cand_buf[..cand_len])
					best_len = cand_len
					best_code = outcome.error_code
					best_cov = outcome.coverage_hash
					steps_succeeded++
					made_progress = true
					n = 2
					comp_start = 0
					break
				}
			}
			if budget_exhausted {
				break
			}
		}
		if !made_progress {
			if n >= best_len {
				if all_complements_checked {
					one_minimal_deleted = true
				}
				break
			}
			next_n := if n > best_len / 2 { best_len } else { n * 2 }
			n = if next_n > best_len { best_len } else { next_n }
			comp_start = 0
		}
	}
	if !budget_exhausted && best_len <= 1 && empty_tested_non_matching {
		one_minimal_deleted = true
	}

	// Phase 2: single-byte deletion fallback (skipped when Phase 1 already proved 1-minimality).
	for best_len > 0 && !budget_exhausted && !one_minimal_deleted {
		mut deleted_any := false
		for idx := 0; idx < best_len; idx++ {
			if attempts_run >= cfg.max_attempts || steps_succeeded >= cfg.max_steps {
				budget_exhausted = true
				break
			}
			cand_len := best_len - 1
			copy_slice_into(mut cand_buf, 0, best_buf[..idx])
			copy_slice_into(mut cand_buf, idx, best_buf[idx + 1..best_len])
			attempts_run++
			outcome := target.func(cand_buf[..cand_len], target.user_data)
			if outcome_matches_crash(outcome, c.crash_code, cfg.crash_match)! {
				copy_slice_into(mut best_buf, 0, cand_buf[..cand_len])
				best_len = cand_len
				best_code = outcome.error_code
				best_cov = outcome.coverage_hash
				steps_succeeded++
				deleted_any = true
				break
			}
		}
		if !deleted_any {
			break
		}
	}

	// Phase 3: byte reduction toward 0.
	if best_len > 0 && !budget_exhausted {
		copy_slice_into(mut cand_buf, 0, best_buf[..best_len])
		for idx := 0; idx < best_len && !budget_exhausted; idx++ {
			if best_buf[idx] == 0 {
				continue
			}
			if attempts_run >= cfg.max_attempts || steps_succeeded >= cfg.max_steps {
				budget_exhausted = true
				break
			}
			// Try 0 first.
			cand_buf[idx] = 0
			attempts_run++
			zero_out := target.func(cand_buf[..best_len], target.user_data)
			if outcome_matches_crash(zero_out, c.crash_code, cfg.crash_match)! {
				best_buf[idx] = 0
				best_code = zero_out.error_code
				best_cov = zero_out.coverage_hash
				steps_succeeded++
				continue
			}
			// Halve toward 0 while it continues to match.
			for best_buf[idx] > 1 {
				if attempts_run >= cfg.max_attempts || steps_succeeded >= cfg.max_steps {
					budget_exhausted = true
					break
				}
				next_val := best_buf[idx] / 2
				cand_buf[idx] = next_val
				attempts_run++
				half_out := target.func(cand_buf[..best_len], target.user_data)
				if outcome_matches_crash(half_out, c.crash_code, cfg.crash_match)! {
					best_buf[idx] = next_val
					best_code = half_out.error_code
					best_cov = half_out.coverage_hash
					steps_succeeded++
				} else {
					cand_buf[idx] = best_buf[idx]
					break
				}
			}
			cand_buf[idx] = best_buf[idx]
		}
	}

	out_case := new_case(best_buf[..best_len], target.max_bytes, c.seed_val, c.t_id, c.t_ver,
		best_cov, best_code)!
	stats := MinimizeStats{
		original_len:     c.data.len
		minimized_len:    best_len
		steps_succeeded:  steps_succeeded
		attempts_run:     attempts_run
		budget_exhausted: budget_exhausted
	}
	return out_case, stats
}

// encoded_size returns the exact binary frame length in bytes for c.
pub fn (c &Case) encoded_size() !int {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized case')
	}
	if c.data.len > max_safe_input_bytes {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'case input exceeds max safe input length')
	}
	total_u64 := u64(case_frame_header_len) + u64(c.data.len) + u64(case_frame_crc_len)
	if total_u64 > u64(max_int) {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'encoded case size overflows int')
	}
	return int(total_u64)
}

// encode_into serializes c into dst as a CRC32C-framed little-endian record.
pub fn (c &Case) encode_into(mut dst []u8) !int {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized case')
	}
	if i64(c.crash_code) < i64(min_i32) || i64(c.crash_code) > i64(max_i32) {
		return errors.new_literal(err_invalid_input, .invalid_input, 'crash_error_code out of i32 range')
	}
	if c.data.len > max_safe_input_bytes {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'case input exceeds max safe input length')
	}
	need := c.encoded_size()!
	if dst.len < need {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination buffer too small for case')
	}
	algo_u16 := if c.seed_val.algorithm() == .pcg32_v1 { u16(1) } else { u16(2) }
	dst[0] = `C`
	dst[1] = `K`
	dst[2] = `F`
	dst[3] = `Z`
	write_le_u16(mut dst, 4, case_frame_version)
	write_le_u16(mut dst, 6, algo_u16)
	write_le_u64(mut dst, 8, c.t_id)
	write_le_u32(mut dst, 16, c.t_ver)
	write_le_u32(mut dst, 20, u32(c.data.len))
	write_le_u32(mut dst, 24, u32(i32(c.crash_code)))
	write_le_u64(mut dst, 28, c.seed_val.lo())
	write_le_u64(mut dst, 36, c.seed_val.hi())
	write_le_u64(mut dst, 44, c.cov_hash)
	copy_slice_into(mut dst, case_frame_header_len, c.data)
	payload_end := case_frame_header_len + c.data.len
	crc := bits.crc32c(dst[..payload_end])
	write_le_u32(mut dst, payload_end, crc)
	return need
}

// decode_case validates framing and CRC32C of src and returns a newly owned Case.
pub fn decode_case(src []u8, max_input_bytes int) !Case {
	if max_input_bytes <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_input_bytes must be positive')
	}
	if src.len < case_frame_min_len {
		return errors.new_literal(err_corrupt_case, .corrupt, 'truncated case frame')
	}
	if src[0] != `C` || src[1] != `K` || src[2] != `F` || src[3] != `Z` {
		return errors.new_literal(err_corrupt_case, .corrupt, 'invalid case frame magic')
	}
	ver := read_le_u16(src, 4)
	if ver != case_frame_version {
		return errors.new_literal(err_corrupt_case, .corrupt, 'unsupported case frame version')
	}
	algo_raw := read_le_u16(src, 6)
	algo := if algo_raw == 1 {
		random.Algorithm.pcg32_v1
	} else if algo_raw == 2 {
		random.Algorithm.xoshiro256ss_v1
	} else {
		return errors.new_literal(err_corrupt_case, .corrupt, 'invalid seed algorithm in case frame')
	}
	t_id := read_le_u64(src, 8)
	t_ver := read_le_u32(src, 16)
	if t_id == 0 || t_ver == 0 {
		return errors.new_literal(err_corrupt_case, .corrupt, 'zero target metadata in case frame')
	}
	payload_len := read_le_u32(src, 20)
	expected_total := u64(case_frame_header_len) + u64(payload_len) + u64(case_frame_crc_len)
	if expected_total != u64(src.len) {
		return errors.new_literal(err_corrupt_case, .corrupt, 'case frame length mismatch')
	}
	if u64(payload_len) > u64(max_safe_input_bytes) {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'decoded case exceeds max safe input length')
	}
	if u64(payload_len) > u64(max_input_bytes) {
		return errors.new_literal(err_input_too_large, .limit_exceeded, 'decoded case exceeds max_input_bytes')
	}
	payload_end := case_frame_header_len + int(payload_len)
	expected_crc := bits.crc32c(src[..payload_end])
	actual_crc := read_le_u32(src, payload_end)
	if expected_crc != actual_crc {
		return errors.new_literal(err_corrupt_case, .corrupt, 'case frame crc32c mismatch')
	}
	crash_code := int(i32(read_le_u32(src, 24)))
	seed_lo := read_le_u64(src, 28)
	seed_hi := read_le_u64(src, 36)
	cov_hash := read_le_u64(src, 44)
	seed := check.new_seed(seed_lo, seed_hi, algo)!
	return new_case(src[case_frame_header_len..payload_end], max_input_bytes, seed, t_id,
		t_ver, cov_hash, crash_code)
}

pub enum DedupPolicy {
	unset
	by_content
	by_coverage_and_content
}

pub struct CorpusConfig {
pub:
	target_id       u64
	target_version  u32
	max_entries     int
	max_input_bytes int
	max_total_bytes int
	dedup_policy    DedupPolicy
}

struct CorpusEntry {
mut:
	data          []u8
	content_hash  u64
	coverage_hash u64
	seed_val      check.Seed
}

struct CorpusState {
mut:
	cfg              CorpusConfig
	entries          []CorpusEntry
	cov_hashes       []u64
	total_byte_count int
}

pub struct Corpus {
mut:
	state       &CorpusState = unsafe { nil }
	initialized bool
}

// new_corpus constructs a target-bound, pre-allocated Corpus.
pub fn new_corpus(cfg CorpusConfig) !Corpus {
	if cfg.target_id == 0 || cfg.target_version == 0 || cfg.max_entries <= 0
		|| cfg.max_input_bytes <= 0 || cfg.max_input_bytes > max_safe_input_bytes
		|| cfg.max_total_bytes < cfg.max_input_bytes || cfg.dedup_policy == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid corpus configuration')
	}
	if !memory.check_array_metadata_cap(cfg.max_entries, u64(sizeof(CorpusEntry)))
		|| !memory.check_array_metadata_cap(cfg.max_entries, u64(sizeof(u64))) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'corpus max_entries exceeds metadata limit')
	}
	entries := []CorpusEntry{cap: cfg.max_entries}
	cov_hashes := []u64{cap: cfg.max_entries}
	st := &CorpusState{
		cfg:              cfg
		entries:          entries
		cov_hashes:       cov_hashes
		total_byte_count: 0
	}
	return Corpus{
		state:       st
		initialized: true
	}
}

// is_valid reports whether c is initialized.
pub fn (c &Corpus) is_valid() bool {
	return c.initialized && c.state != unsafe { nil } && c.state.cfg.target_id != 0
		&& c.state.cfg.target_version != 0
}

// target_id returns the target identifier bound to c.
pub fn (c &Corpus) target_id() u64 {
	if !c.is_valid() {
		return 0
	}
	return c.state.cfg.target_id
}

// target_version returns the target version bound to c.
pub fn (c &Corpus) target_version() u32 {
	if !c.is_valid() {
		return 0
	}
	return c.state.cfg.target_version
}

// max_input_bytes returns the maximum input byte length accepted by c.
pub fn (c &Corpus) max_input_bytes() int {
	if !c.is_valid() {
		return 0
	}
	return c.state.cfg.max_input_bytes
}

// len returns the number of entries stored in c.
pub fn (c &Corpus) len() int {
	if !c.is_valid() {
		return 0
	}
	return c.state.entries.len
}

// cap returns the maximum entry capacity of c.
pub fn (c &Corpus) cap() int {
	if !c.is_valid() {
		return 0
	}
	return c.state.cfg.max_entries
}

// total_bytes returns the sum of payload byte lengths stored in c.
pub fn (c &Corpus) total_bytes() int {
	if !c.is_valid() {
		return 0
	}
	return c.state.total_byte_count
}

// unique_coverage_count returns the number of distinct non-zero coverage hashes in c.
pub fn (c &Corpus) unique_coverage_count() int {
	if !c.is_valid() {
		return 0
	}
	return c.state.cov_hashes.len
}

fn (c &Corpus) has_coverage(cov_hash u64) bool {
	if !c.is_valid() || cov_hash == 0 {
		return false
	}
	for h in c.state.cov_hashes {
		if h == cov_hash {
			return true
		}
	}
	return false
}

// add inserts input into c if novel per dedup_policy; returns false for duplicates without error.
// Deduplication runs before capacity checks so duplicates on a full corpus return (false, no error).
pub fn (mut c Corpus) add(input []u8, coverage_hash u64, seed check.Seed) !bool {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized corpus')
	}
	if !seed.is_valid() {
		return errors.new_literal(err_invalid_input, .invalid_input, 'invalid seed')
	}
	mut st := c.state
	if input.len > st.cfg.max_input_bytes {
		return errors.new_literal(err_input_too_large, .limit_exceeded, 'input exceeds corpus max_input_bytes')
	}
	ch := hash_bytes_64(input)
	for i := 0; i < st.entries.len; i++ {
		if st.entries[i].content_hash == ch && bytes_equal(st.entries[i].data, input) {
			if st.cfg.dedup_policy == .by_content {
				return false
			}
			if st.entries[i].coverage_hash == coverage_hash {
				return false
			}
		}
	}
	if st.entries.len >= st.cfg.max_entries {
		return errors.new_literal(err_corpus_full, .limit_exceeded, 'corpus is full')
	}
	if input.len > st.cfg.max_total_bytes
		|| st.total_byte_count > st.cfg.max_total_bytes - input.len {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'corpus byte budget exceeded')
	}
	owned := clone_bytes(input)
	st.entries << CorpusEntry{
		data:          owned
		content_hash:  ch
		coverage_hash: coverage_hash
		seed_val:      seed
	}
	st.total_byte_count += input.len
	if coverage_hash != 0 && !c.has_coverage(coverage_hash) {
		st.cov_hashes << coverage_hash
	}
	return true
}

// at returns a borrowed non-owning slice view of entry index while c is live and unmutated.
pub fn (c &Corpus) at(index int) ![]u8 {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized corpus')
	}
	if index < 0 || index >= c.state.entries.len {
		return errors.new_literal(err_index_out_of_bounds, .invalid_input, 'corpus index out of bounds')
	}
	return c.state.entries[index].data
}

// case_at returns a freshly owned Case copied from entry index.
pub fn (c &Corpus) case_at(index int) !Case {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized corpus')
	}
	if index < 0 || index >= c.state.entries.len {
		return errors.new_literal(err_index_out_of_bounds, .invalid_input, 'corpus index out of bounds')
	}
	e := c.state.entries[index]
	return new_case(e.data, c.state.cfg.max_input_bytes, e.seed_val, c.state.cfg.target_id,
		c.state.cfg.target_version, e.coverage_hash, 0)
}

// destroy releases all heap storage owned by c idempotently.
pub fn (mut c Corpus) destroy() {
	if c.state != unsafe { nil } {
		mut st := c.state
		for i := 0; i < st.entries.len; i++ {
			if st.entries[i].data.cap > 0 {
				unsafe {
					st.entries[i].data.free()
				}
			}
			st.entries[i].data = []u8{}
		}
		if st.entries.cap > 0 {
			unsafe {
				st.entries.free()
			}
		}
		if st.cov_hashes.cap > 0 {
			unsafe {
				st.cov_hashes.free()
			}
		}
		st.entries = []CorpusEntry{}
		st.cov_hashes = []u64{}
		st.total_byte_count = 0
		st.cfg = CorpusConfig{}
		unsafe {
			free(c.state)
		}
		c.state = unsafe { nil }
	}
	c.initialized = false
}

pub enum MutationOp {
	unset
	bit_flip
	byte_flip
	interesting_int
	insert_bytes
	delete_bytes
	overwrite_splice
	swap_chunk
}

pub struct MutatorConfig {
pub:
	seed                   check.Seed
	max_input_bytes        int
	max_mutations_per_step int
}

pub struct MutationResult {
pub:
	out_len           int
	last_op           MutationOp
	mutations_applied int
}

pub struct Mutator {
mut:
	rng                    random.Rng
	max_input_bytes        int
	max_mutations_per_step int
	initialized            bool
}

// new_mutator constructs a deterministic zero-allocation byte Mutator.
pub fn new_mutator(cfg MutatorConfig) !Mutator {
	if !cfg.seed.is_valid() || cfg.max_input_bytes <= 0
		|| cfg.max_input_bytes > max_safe_input_bytes || cfg.max_mutations_per_step <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid mutator configuration')
	}
	rng := cfg.seed.rng()!
	return Mutator{
		rng:                    rng
		max_input_bytes:        cfg.max_input_bytes
		max_mutations_per_step: cfg.max_mutations_per_step
		initialized:            true
	}
}

// is_valid reports whether m is initialized.
pub fn (m Mutator) is_valid() bool {
	return m.initialized && m.rng.is_valid() && m.max_input_bytes > 0
		&& m.max_input_bytes <= max_safe_input_bytes && m.max_mutations_per_step > 0
}

struct InsertStepResult {
	out_len int
	op      MutationOp
}

fn (mut m Mutator) op_byte_flip(mut dst []u8, cur_len int) ! {
	if cur_len <= 0 {
		return
	}
	pos := int(m.rng.next_u64_bounded(u64(cur_len))!)
	delta := u8(1 + m.rng.next_u64_bounded(255)!)
	dst[pos] ^= delta
}

fn (mut m Mutator) op_insert_bytes(mut dst []u8, cur_len int) !InsertStepResult {
	if cur_len >= m.max_input_bytes {
		m.op_byte_flip(mut dst, cur_len)!
		return InsertStepResult{
			out_len: cur_len
			op:      .byte_flip
		}
	}
	avail := m.max_input_bytes - cur_len
	ins_max := if avail < 8 { avail } else { 8 }
	ins_len := 1 + int(m.rng.next_u64_bounded(u64(ins_max))!)
	pos := int(m.rng.next_u64_bounded(u64(cur_len + 1))!)
	for i := cur_len - 1; i >= pos; i-- {
		dst[i + ins_len] = dst[i]
	}
	for i := 0; i < ins_len; i++ {
		dst[pos + i] = u8(m.rng.next_u64_bounded(256)!)
	}
	return InsertStepResult{
		out_len: cur_len + ins_len
		op:      .insert_bytes
	}
}

// next_into applies 1..max_mutations_per_step deterministic mutations from input into dst.
// Atomic on error: validates bounds before mutating m or dst.
pub fn (mut m Mutator) next_into(input []u8, splice []u8, mut dst []u8) !MutationResult {
	if !m.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized mutator')
	}
	if input.len > m.max_input_bytes {
		return errors.new_literal(err_input_too_large, .limit_exceeded, 'input exceeds mutator max_input_bytes')
	}
	if dst.len < m.max_input_bytes {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination buffer smaller than max_input_bytes')
	}
	copy_slice_into(mut dst, 0, input)
	mut cur_len := input.len
	count := 1 + int(m.rng.next_u64_bounded(u64(m.max_mutations_per_step))!)
	mut last_op := MutationOp.unset

	interesting_u8 := [u8(0), 1, 0x7f, 0x80, 0xff]!
	interesting_u16 := [u16(0), 1, 0x7fff, 0x8000, 0xffff]!
	interesting_u32 := [u32(0), 1, 0x7fffffff, 0x80000000, 0xffffffff]!

	for _ in 0 .. count {
		op_idx := int(m.rng.next_u64_bounded(7)!)
		match op_idx {
			0 {
				if cur_len > 0 {
					pos := int(m.rng.next_u64_bounded(u64(cur_len))!)
					bit := u8(1) << u8(m.rng.next_u64_bounded(8)!)
					dst[pos] ^= bit
					last_op = .bit_flip
				} else {
					ins := m.op_insert_bytes(mut dst, cur_len)!
					cur_len = ins.out_len
					last_op = ins.op
				}
			}
			1 {
				if cur_len > 0 {
					m.op_byte_flip(mut dst, cur_len)!
					last_op = .byte_flip
				} else {
					ins := m.op_insert_bytes(mut dst, cur_len)!
					cur_len = ins.out_len
					last_op = ins.op
				}
			}
			2 {
				if cur_len >= 4 && m.rng.next_u64_bounded(3)! == 0 {
					pos := int(m.rng.next_u64_bounded(u64(cur_len - 3))!)
					val := interesting_u32[int(m.rng.next_u64_bounded(5)!)]
					write_le_u32(mut dst, pos, val)
					last_op = .interesting_int
				} else if cur_len >= 2 && m.rng.next_u64_bounded(2)! == 0 {
					pos := int(m.rng.next_u64_bounded(u64(cur_len - 1))!)
					val := interesting_u16[int(m.rng.next_u64_bounded(5)!)]
					write_le_u16(mut dst, pos, val)
					last_op = .interesting_int
				} else if cur_len > 0 {
					pos := int(m.rng.next_u64_bounded(u64(cur_len))!)
					dst[pos] = interesting_u8[int(m.rng.next_u64_bounded(5)!)]
					last_op = .interesting_int
				} else {
					ins := m.op_insert_bytes(mut dst, cur_len)!
					cur_len = ins.out_len
					last_op = ins.op
				}
			}
			3 {
				ins := m.op_insert_bytes(mut dst, cur_len)!
				cur_len = ins.out_len
				last_op = ins.op
			}
			4 {
				if cur_len > 0 {
					del_max := if cur_len < 8 { cur_len } else { 8 }
					del_len := 1 + int(m.rng.next_u64_bounded(u64(del_max))!)
					pos := int(m.rng.next_u64_bounded(u64(cur_len - del_len + 1))!)
					for i := pos; i + del_len < cur_len; i++ {
						dst[i] = dst[i + del_len]
					}
					cur_len -= del_len
					last_op = .delete_bytes
				} else {
					ins := m.op_insert_bytes(mut dst, cur_len)!
					cur_len = ins.out_len
					last_op = ins.op
				}
			}
			5 {
				if splice.len > 0 && cur_len > 0 {
					src_pos := int(m.rng.next_u64_bounded(u64(splice.len))!)
					avail := splice.len - src_pos
					max_copy := if avail < cur_len { avail } else { cur_len }
					copy_len := 1 + int(m.rng.next_u64_bounded(u64(max_copy))!)
					dst_pos := int(m.rng.next_u64_bounded(u64(cur_len - copy_len + 1))!)
					copy_range_into(mut dst, dst_pos, splice, src_pos, copy_len)
					last_op = .overwrite_splice
				} else if splice.len > 0 {
					max_copy := if splice.len < m.max_input_bytes {
						splice.len
					} else {
						m.max_input_bytes
					}
					copy_len := 1 + int(m.rng.next_u64_bounded(u64(max_copy))!)
					copy_range_into(mut dst, 0, splice, 0, copy_len)
					cur_len = copy_len
					last_op = .overwrite_splice
				} else if cur_len > 0 {
					m.op_byte_flip(mut dst, cur_len)!
					last_op = .byte_flip
				} else {
					ins := m.op_insert_bytes(mut dst, cur_len)!
					cur_len = ins.out_len
					last_op = ins.op
				}
			}
			else {
				if cur_len >= 2 {
					half := cur_len / 2
					max_chunk := if half < 8 { half } else { 8 }
					chunk_len := 1 + int(m.rng.next_u64_bounded(u64(max_chunk))!)
					// Choose two strictly disjoint chunks [p1, p1 + chunk_len) and [p2, p2 + chunk_len).
					slack := cur_len - 2 * chunk_len
					r1 := int(m.rng.next_u64_bounded(u64(slack + 1))!)
					r2 := int(m.rng.next_u64_bounded(u64(slack + 1))!)
					p1 := if r1 <= r2 { r1 } else { r2 }
					p2 := (if r1 <= r2 { r2 } else { r1 }) + chunk_len
					for i := 0; i < chunk_len; i++ {
						tmp := dst[p1 + i]
						dst[p1 + i] = dst[p2 + i]
						dst[p2 + i] = tmp
					}
					last_op = .swap_chunk
				} else if cur_len > 0 {
					m.op_byte_flip(mut dst, cur_len)!
					last_op = .byte_flip
				} else {
					ins := m.op_insert_bytes(mut dst, cur_len)!
					cur_len = ins.out_len
					last_op = ins.op
				}
			}
		}
	}
	return MutationResult{
		out_len:           cur_len
		last_op:           last_op
		mutations_applied: count
	}
}

pub enum MinimizePolicy {
	unset
	disabled
	enabled
}

pub enum CrashStopPolicy {
	unset
	stop_on_first
	continue_keep_first
}

pub struct RunConfig {
pub:
	seed                   check.Seed
	max_iterations         int
	max_mutations_per_step int
	minimize_policy        MinimizePolicy
	minimize               MinimizeConfig
	crash_stop_policy      CrashStopPolicy
}

pub struct FuzzReport {
pub:
	iterations_run            int
	corpus_added              int
	dropped_interesting       int
	crashes_found             int
	invalid_rejected          int
	has_crash                 bool
	crash_iteration           int
	crash_seed                check.Seed
	crash_error_code          int
	original_crash_len        int
	minimized_crash_len       int
	minimize_budget_exhausted bool
pub mut:
	crash_case Case
}

// destroy releases heap resources owned by r idempotently.
pub fn (mut r FuzzReport) destroy() {
	if r.crash_case.data.cap > 0 {
		unsafe {
			r.crash_case.data.free()
		}
	}
	r.crash_case = Case{}
}

fn minimize_owned_case(mut raw Case, target Target, cfg MinimizeConfig) !(Case, MinimizeStats) {
	if res_case, res_stats := raw.minimize(target, cfg) {
		raw.destroy()
		return res_case, res_stats
	} else {
		raw.destroy()
		return err
	}
}

// run executes bounded feedback-guided fuzzing against target using corpus and cfg.
pub fn run(target Target, mut corpus Corpus, cfg RunConfig) !FuzzReport {
	if !target.is_valid() || !corpus.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized target or corpus')
	}
	if corpus.target_id() != target.target_id() || corpus.target_version() != target.target_version() {
		return errors.new_literal(err_target_version_mismatch, .conflict, 'corpus target id or version mismatch')
	}
	if corpus.max_input_bytes() > target.max_input_bytes() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'corpus max_input_bytes exceeds target limit')
	}
	if corpus.len() == 0 {
		return errors.new_literal(err_empty_corpus, .invalid_input, 'corpus must not be empty')
	}
	if !cfg.seed.is_valid() || cfg.max_iterations <= 0 || cfg.max_mutations_per_step <= 0
		|| cfg.minimize_policy == .unset || cfg.crash_stop_policy == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid fuzz run configuration')
	}
	if cfg.minimize_policy == .disabled {
		if cfg.minimize.max_steps != 0 || cfg.minimize.max_attempts != 0
			|| cfg.minimize.crash_match != .unset {
			return errors.new_literal(err_invalid_config, .invalid_input, 'minimize config must be zeroed when disabled')
		}
	} else {
		if cfg.minimize.max_steps <= 0 || cfg.minimize.max_attempts <= 0
			|| cfg.minimize.crash_match == .unset {
			return errors.new_literal(err_invalid_config, .invalid_input, 'invalid minimize config when enabled')
		}
	}

	op_max_bytes := corpus.max_input_bytes()
	mut cand_buf := []u8{len: op_max_bytes}
	mut input_buf := []u8{len: op_max_bytes}
	mut first_crash := Case{}
	defer {
		if cand_buf.cap > 0 {
			unsafe {
				cand_buf.free()
			}
		}
		if input_buf.cap > 0 {
			unsafe {
				input_buf.free()
			}
		}
	}

	mut iterations_run := 0
	mut corpus_added := 0
	mut dropped_interesting := 0
	mut crashes_found := 0
	mut invalid_rejected := 0
	mut has_crash := false
	mut crash_iteration := 0
	mut crash_seed := check.Seed{}
	mut crash_error_code := 0
	mut original_crash_len := 0
	mut minimized_crash_len := 0
	mut minimize_budget_exhausted := false

	for iter := 0; iter < cfg.max_iterations; iter++ {
		mut iter_seed := check.Seed{}
		if s_res := cfg.seed.derive(u64(iter)) {
			iter_seed = s_res
		} else {
			first_crash.destroy()
			return err
		}
		mut mut_seed := check.Seed{}
		mut pick_seed := check.Seed{}
		if ms, ps := iter_seed.split() {
			mut_seed = ms
			pick_seed = ps
		} else {
			first_crash.destroy()
			return err
		}
		mut mutator := Mutator{}
		if m_res := new_mutator(MutatorConfig{
			seed:                   mut_seed
			max_input_bytes:        op_max_bytes
			max_mutations_per_step: cfg.max_mutations_per_step
		})
		{
			mutator = m_res
		} else {
			first_crash.destroy()
			return err
		}
		mut pick_rng := random.Rng{}
		if pr_res := pick_seed.rng() {
			pick_rng = pr_res
		} else {
			first_crash.destroy()
			return err
		}
		mut idx := 0
		if idx_res := pick_rng.next_u64_bounded(u64(corpus.len())) {
			idx = int(idx_res)
		} else {
			first_crash.destroy()
			return err
		}
		mut splice_idx := 0
		if sidx_res := pick_rng.next_u64_bounded(u64(corpus.len())) {
			splice_idx = int(sidx_res)
		} else {
			first_crash.destroy()
			return err
		}
		mut src_len := 0
		if sb_res := corpus.at(idx) {
			copy_slice_into(mut input_buf, 0, sb_res)
			src_len = sb_res.len
		} else {
			first_crash.destroy()
			return err
		}
		if sp_res := corpus.at(splice_idx) {
			if mr_res := mutator.next_into(unsafe { input_buf[..src_len] }, sp_res, mut cand_buf) {
				candidate_len := mr_res.out_len
				candidate := unsafe { cand_buf[..candidate_len] }
				outcome := target.func(candidate, target.user_data)
				if outcome.status == .unset {
					first_crash.destroy()
					return errors.new_literal(err_invalid_input, .invalid_input, 'target returned unset status')
				}
				iterations_run++

				match outcome.status {
					.invalid_rejected {
						invalid_rejected++
					}
					.crash {
						crashes_found++
						if !has_crash {
							has_crash = true
							crash_iteration = iter
							crash_seed = iter_seed
							crash_error_code = outcome.error_code
							original_crash_len = candidate.len
							mut raw_case := new_case(candidate, target.max_input_bytes(), iter_seed,
								target.target_id(), target.target_version(), outcome.coverage_hash,
								outcome.error_code) or {
								first_crash.destroy()
								return err
							}
							if cfg.minimize_policy == .enabled {
								min_case, min_stats := minimize_owned_case(mut raw_case,
									target, cfg.minimize) or {
									first_crash.destroy()
									return err
								}
								first_crash = min_case
								crash_error_code = first_crash.crash_code
								minimized_crash_len = min_stats.minimized_len
								minimize_budget_exhausted = min_stats.budget_exhausted
							} else {
								first_crash = raw_case
								minimized_crash_len = original_crash_len
							}
							if cfg.crash_stop_policy == .stop_on_first {
								break
							}
						}
					}
					.interesting, .ok {
						if outcome.status == .interesting
							|| (outcome.coverage_hash != 0
								&& !corpus.has_coverage(outcome.coverage_hash)) {
							if added := corpus.add(candidate, outcome.coverage_hash, iter_seed) {
								if added {
									corpus_added++
								}
							} else {
								code := err.code()
								errors.destroy_error(err)
								if code == err_corpus_full || code == err_limit_exceeded {
									dropped_interesting++
								} else {
									first_crash.destroy()
									return errors.new_literal(code, .invalid_input, 'corpus add failed during fuzz run')
								}
							}
						}
					}
					.unset {
						first_crash.destroy()
						return errors.new_literal(err_invalid_input, .invalid_input, 'target returned unset status')
					}
				}
			} else {
				first_crash.destroy()
				return err
			}
		} else {
			first_crash.destroy()
			return err
		}
	}

	return FuzzReport{
		iterations_run:            iterations_run
		corpus_added:              corpus_added
		dropped_interesting:       dropped_interesting
		crashes_found:             crashes_found
		invalid_rejected:          invalid_rejected
		has_crash:                 has_crash
		crash_iteration:           crash_iteration
		crash_seed:                crash_seed
		crash_error_code:          crash_error_code
		original_crash_len:        original_crash_len
		minimized_crash_len:       minimized_crash_len
		minimize_budget_exhausted: minimize_budget_exhausted
		crash_case:                first_crash
	}
}
