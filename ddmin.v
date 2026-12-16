module check

import base.errors
import memory

// Maximum input length accepted by ddmin_bytes and ddmin_indices.
// Bounded so u64 chunk arithmetic (u64(chunk) * u64(len) / u64(n)) and
// metadata capacity checks never overflow on 32-bit or 64-bit platforms.
pub const max_ddmin_input_len = 16777216

// Maximum number of entries allowed in DdminConfig.max_cache_entries.
pub const max_ddmin_cache_entries = 1048576

// Maximum cumulative cached payload bytes allowed in DdminConfig.max_cache_bytes.
pub const max_ddmin_cache_bytes = 268435456

// DdminDedupPolicy controls candidate deduplication during ddmin shrinking.
pub enum DdminDedupPolicy {
	unset
	disabled
	// Bounded open-addressing exact content cache comparing full elements on hash
	// match (zero hash-collision false hits; preserves exact 1-minimality).
	exact_bounded
}

// DdminStatus reports the terminal outcome of ddmin_bytes or ddmin_indices.
pub enum DdminStatus {
	unset
	minimized_one_minimal
	budget_exhausted
}

// DdminConfig configures bounded deterministic Zeller ddmin minimization.
pub struct DdminConfig {
pub:
	max_evals         int
	max_steps         int
	match_policy      ShrinkMatchPolicy
	dedup_policy      DdminDedupPolicy
	max_cache_entries int
	max_cache_bytes   int
}

// validate checks that c specifies explicit non-unset policies and bounded positive limits.
pub fn (c DdminConfig) validate() ! {
	if c.max_evals <= 0 || c.max_steps <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'ddmin max_evals and max_steps must be positive')
	}
	if c.match_policy == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'unset ddmin match_policy')
	}
	if c.dedup_policy == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'unset ddmin dedup_policy')
	}
	if c.dedup_policy == .disabled {
		if c.max_cache_entries != 0 || c.max_cache_bytes != 0 {
			return errors.new_literal(err_invalid_config, .invalid_input, 'ddmin cache limits must be 0 when dedup_policy is disabled')
		}
		return
	}
	if c.max_cache_entries <= 0 || c.max_cache_bytes <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'ddmin exact_bounded cache limits must be positive')
	}
	if c.max_cache_entries > max_ddmin_cache_entries || c.max_cache_bytes > max_ddmin_cache_bytes {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'ddmin cache limits exceed maximum bounds')
	}
}

// DdminBytesFn evaluates a borrowed byte slice candidate; must be pure, deterministic,
// and extensional (verdict depends solely on candidate byte contents and immutable user_data,
// never on slice pointer, capacity, or ownership flags).
// Callbacks must not retain or free cand after returning.
pub type DdminBytesFn = fn (cand []u8, user_data voidptr) Verdict

// DdminIndicesFn evaluates a borrowed sorted slice of active element indices in [0, item_count);
// must be pure, deterministic, and extensional (verdict depends solely on index contents and
// immutable user_data, never on slice pointer, capacity, or ownership flags).
// Callbacks must not retain or free indices after returning.
pub type DdminIndicesFn = fn (indices []int, user_data voidptr) Verdict

// DdminBytesReport holds the owned minimized byte witness and evaluation statistics.
pub struct DdminBytesReport {
pub:
	status           DdminStatus
	is_one_minimal   bool
	budget_exhausted bool
	original_len     int
	minimized_len    int
	evals_run        int
	cache_hits       int
	steps_succeeded  int
	failure_code     int
pub mut:
	witness []u8
}

// destroy frees the owned witness slice idempotently.
pub fn (mut r DdminBytesReport) destroy() {
	if r.witness.cap > 0 {
		unsafe {
			r.witness.free()
		}
	}
	r = DdminBytesReport{}
}

// DdminIndicesReport holds the owned minimized ascending index witness and evaluation statistics.
pub struct DdminIndicesReport {
pub:
	status           DdminStatus
	is_one_minimal   bool
	budget_exhausted bool
	original_len     int
	minimized_len    int
	evals_run        int
	cache_hits       int
	steps_succeeded  int
	failure_code     int
pub mut:
	witness []int
}

// destroy frees the owned witness slice idempotently.
pub fn (mut r DdminIndicesReport) destroy() {
	if r.witness.cap > 0 {
		unsafe {
			r.witness.free()
		}
	}
	r = DdminIndicesReport{}
}

struct DdminEvalOutcome {
	matched      bool
	failure_code int
	budget_hit   bool
}

struct DdminByteCacheSlot {
mut:
	hash         u64
	used         bool
	matched      bool
	failure_code int
	data         []u8
}

struct DdminByteCache {
mut:
	slots      []DdminByteCacheSlot
	mask       u64
	count      int
	max_count  int
	used_bytes u64
	max_bytes  u64
}

fn ddmin_pow2_table_cap(max_entries int) !int {
	mut cap := 16
	target := u64(max_entries) * u64(2)
	for u64(cap) < target {
		if cap > max_ddmin_cache_entries * 2 {
			return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'ddmin cache table capacity overflow')
		}
		cap <<= 1
	}
	return cap
}

fn new_ddmin_byte_cache(max_entries int, max_bytes int) !DdminByteCache {
	cap := ddmin_pow2_table_cap(max_entries)!
	if !memory.check_array_metadata_cap(cap, u64(sizeof(DdminByteCacheSlot))) {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'ddmin byte cache allocation overflow')
	}
	return DdminByteCache{
		slots:     []DdminByteCacheSlot{len: cap}
		mask:      u64(cap - 1)
		max_count: max_entries
		max_bytes: u64(max_bytes)
	}
}

fn (mut c DdminByteCache) destroy() {
	for i := 0; i < c.slots.len; i++ {
		if c.slots[i].used && c.slots[i].data.cap > 0 {
			unsafe {
				c.slots[i].data.free()
			}
		}
	}
	if c.slots.cap > 0 {
		unsafe {
			c.slots.free()
		}
	}
	c = DdminByteCache{}
}

fn ddmin_hash_bytes(data []u8) u64 {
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

fn ddmin_bytes_eq(a []u8, b []u8) bool {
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

fn (c &DdminByteCache) lookup(data []u8, h u64) (bool, int, bool) {
	if c.slots.len == 0 {
		return false, 0, false
	}
	mut idx := int(h & c.mask)
	for _ in 0 .. c.slots.len {
		slot := c.slots[idx]
		if !slot.used {
			return false, 0, false
		}
		if slot.hash == h && ddmin_bytes_eq(slot.data, data) {
			return slot.matched, slot.failure_code, true
		}
		idx = (idx + 1) & int(c.mask)
	}
	return false, 0, false
}

fn (mut c DdminByteCache) insert(data []u8, h u64, matched bool, failure_code int) {
	if c.slots.len == 0 || c.count >= c.max_count {
		return
	}
	need := u64(data.len)
	if need > c.max_bytes - c.used_bytes {
		return
	}
	mut idx := int(h & c.mask)
	for _ in 0 .. c.slots.len {
		if !c.slots[idx].used {
			mut copied := if data.len > 0 { []u8{len: data.len} } else { []u8{} }
			for i := 0; i < data.len; i++ {
				copied[i] = data[i]
			}
			c.slots[idx] = DdminByteCacheSlot{
				hash:         h
				used:         true
				matched:      matched
				failure_code: failure_code
				data:         copied
			}
			c.count++
			c.used_bytes += need
			return
		}
		if c.slots[idx].hash == h && ddmin_bytes_eq(c.slots[idx].data, data) {
			return
		}
		idx = (idx + 1) & int(c.mask)
	}
}

struct DdminIndexCacheSlot {
mut:
	hash         u64
	used         bool
	matched      bool
	failure_code int
	data         []int
}

struct DdminIndexCache {
mut:
	slots      []DdminIndexCacheSlot
	mask       u64
	count      int
	max_count  int
	used_bytes u64
	max_bytes  u64
}

fn new_ddmin_index_cache(max_entries int, max_bytes int) !DdminIndexCache {
	cap := ddmin_pow2_table_cap(max_entries)!
	if !memory.check_array_metadata_cap(cap, u64(sizeof(DdminIndexCacheSlot))) {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'ddmin index cache allocation overflow')
	}
	return DdminIndexCache{
		slots:     []DdminIndexCacheSlot{len: cap}
		mask:      u64(cap - 1)
		max_count: max_entries
		max_bytes: u64(max_bytes)
	}
}

fn (mut c DdminIndexCache) destroy() {
	for i := 0; i < c.slots.len; i++ {
		if c.slots[i].used && c.slots[i].data.cap > 0 {
			unsafe {
				c.slots[i].data.free()
			}
		}
	}
	if c.slots.cap > 0 {
		unsafe {
			c.slots.free()
		}
	}
	c = DdminIndexCache{}
}

fn ddmin_hash_indices(data []int) u64 {
	mut h := u64(0xcbf29ce484222325)
	for v in data {
		h ^= u64(v)
		h *= u64(0x100000001b3)
	}
	h ^= h >> 30
	h *= u64(0xbf58476d1ce4e5b9)
	h ^= h >> 27
	h *= u64(0x94d049bb133111eb)
	return h ^ (h >> 31)
}

fn ddmin_indices_eq(a []int, b []int) bool {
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

fn (c &DdminIndexCache) lookup(data []int, h u64) (bool, int, bool) {
	if c.slots.len == 0 {
		return false, 0, false
	}
	mut idx := int(h & c.mask)
	for _ in 0 .. c.slots.len {
		slot := c.slots[idx]
		if !slot.used {
			return false, 0, false
		}
		if slot.hash == h && ddmin_indices_eq(slot.data, data) {
			return slot.matched, slot.failure_code, true
		}
		idx = (idx + 1) & int(c.mask)
	}
	return false, 0, false
}

fn (mut c DdminIndexCache) insert(data []int, h u64, matched bool, failure_code int) {
	if c.slots.len == 0 || c.count >= c.max_count {
		return
	}
	need := u64(data.len) * u64(sizeof(int))
	if need > c.max_bytes - c.used_bytes {
		return
	}
	mut idx := int(h & c.mask)
	for _ in 0 .. c.slots.len {
		if !c.slots[idx].used {
			mut copied := if data.len > 0 { []int{len: data.len} } else { []int{} }
			for i := 0; i < data.len; i++ {
				copied[i] = data[i]
			}
			c.slots[idx] = DdminIndexCacheSlot{
				hash:         h
				used:         true
				matched:      matched
				failure_code: failure_code
				data:         copied
			}
			c.count++
			c.used_bytes += need
			return
		}
		if c.slots[idx].hash == h && ddmin_indices_eq(c.slots[idx].data, data) {
			return
		}
		idx = (idx + 1) & int(c.mask)
	}
}

fn ddmin_verdict_matches(v Verdict, expected_code int, policy ShrinkMatchPolicy) !bool {
	if v.status == .unset {
		return errors.new_literal(err_invalid_verdict, .invalid_input, 'ddmin predicate returned unset verdict')
	}
	if v.status != .fail {
		return false
	}
	if policy == .same_failure_code {
		return v.failure_code == expected_code
	}
	return true
}

fn ddmin_eval_bytes(cand []u8, cfg DdminConfig, expected_code int, pred_fn DdminBytesFn, user_data voidptr, mut cache DdminByteCache, mut evals_run &int, mut cache_hits &int, steps_succeeded int) !DdminEvalOutcome {
	if steps_succeeded >= cfg.max_steps {
		return DdminEvalOutcome{
			budget_hit: true
		}
	}
	use_cache := cfg.dedup_policy == .exact_bounded
	mut h := u64(0)
	if use_cache {
		h = ddmin_hash_bytes(cand)
		cached_match, cached_code, found := cache.lookup(cand, h)
		if found {
			unsafe {
				*cache_hits += 1
			}
			return DdminEvalOutcome{
				matched:      cached_match
				failure_code: cached_code
			}
		}
	}
	if unsafe { *evals_run } >= cfg.max_evals {
		return DdminEvalOutcome{
			budget_hit: true
		}
	}
	unsafe {
		*evals_run += 1
	}
	v := pred_fn(cand, user_data)
	matched := ddmin_verdict_matches(v, expected_code, cfg.match_policy)!
	if use_cache {
		cache.insert(cand, h, matched, v.failure_code)
	}
	return DdminEvalOutcome{
		matched:      matched
		failure_code: v.failure_code
	}
}

fn ddmin_eval_indices(cand []int, cfg DdminConfig, expected_code int, pred_fn DdminIndicesFn, user_data voidptr, mut cache DdminIndexCache, mut evals_run &int, mut cache_hits &int, steps_succeeded int) !DdminEvalOutcome {
	if steps_succeeded >= cfg.max_steps {
		return DdminEvalOutcome{
			budget_hit: true
		}
	}
	use_cache := cfg.dedup_policy == .exact_bounded
	mut h := u64(0)
	if use_cache {
		h = ddmin_hash_indices(cand)
		cached_match, cached_code, found := cache.lookup(cand, h)
		if found {
			unsafe {
				*cache_hits += 1
			}
			return DdminEvalOutcome{
				matched:      cached_match
				failure_code: cached_code
			}
		}
	}
	if unsafe { *evals_run } >= cfg.max_evals {
		return DdminEvalOutcome{
			budget_hit: true
		}
	}
	unsafe {
		*evals_run += 1
	}
	v := pred_fn(cand, user_data)
	matched := ddmin_verdict_matches(v, expected_code, cfg.match_policy)!
	if use_cache {
		cache.insert(cand, h, matched, v.failure_code)
	}
	return DdminEvalOutcome{
		matched:      matched
		failure_code: v.failure_code
	}
}

// ddmin_bytes deterministically minimizes a failing byte slice via bounded Zeller ddmin
// (complement-first with circular resume, subset-on-stall for non-monotonic predicates,
// and optional exact content-verified deduplication cache).
// When status == .minimized_one_minimal, removing any single byte from witness is verified
// not to reproduce the failure under cfg.match_policy (for deterministic pure pred_fn).
pub fn ddmin_bytes(input []u8, cfg DdminConfig, pred_fn DdminBytesFn, user_data voidptr) !DdminBytesReport {
	cfg.validate()!
	if pred_fn == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'ddmin pred_fn must not be nil')
	}
	if input.len > max_ddmin_input_len {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'ddmin input exceeds max_ddmin_input_len')
	}
	if input.len > 0 && !memory.check_array_metadata_cap(input.len, u64(sizeof(u8))) {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'ddmin byte buffer capacity overflow')
	}

	mut best := if input.len > 0 { []u8{len: input.len} } else { []u8{} }
	for i := 0; i < input.len; i++ {
		best[i] = input[i]
	}
	mut cand := if input.len > 0 { []u8{len: input.len} } else { []u8{} }
	mut cache := if cfg.dedup_policy == .exact_bounded {
		new_ddmin_byte_cache(cfg.max_cache_entries, cfg.max_cache_bytes) or {
			if best.cap > 0 {
				unsafe { best.free() }
			}
			if cand.cap > 0 {
				unsafe { cand.free() }
			}
			return err
		}
	} else {
		DdminByteCache{}
	}
	defer {
		if best.cap > 0 {
			unsafe { best.free() }
		}
		if cand.cap > 0 {
			unsafe { cand.free() }
		}
		cache.destroy()
	}

	// Baseline evaluation counts against cfg.max_evals so total callback invocations never exceed max_evals.
	mut evals_run := 1
	mut cache_hits := 0
	mut steps_succeeded := 0
	baseline := pred_fn(best, user_data)
	if baseline.status == .unset {
		return errors.new_literal(err_invalid_verdict, .invalid_input, 'ddmin baseline predicate returned unset verdict')
	}
	if baseline.status != .fail {
		return errors.new_literal(err_invalid_input, .invalid_input, 'ddmin baseline input does not fail predicate')
	}

	expected_code := baseline.failure_code
	mut current_code := baseline.failure_code
	mut best_len := input.len
	mut budget_exhausted := false
	mut one_minimal_verified := false

	if best_len == 0 {
		one_minimal_verified = true
	} else {
		empty_out := ddmin_eval_bytes([]u8{}, cfg, expected_code, pred_fn, user_data, mut
			cache, mut &evals_run, mut &cache_hits, steps_succeeded)!
		if empty_out.budget_hit {
			budget_exhausted = true
		} else if empty_out.matched {
			best_len = 0
			current_code = empty_out.failure_code
			steps_succeeded++
			one_minimal_verified = true
		} else if best_len == 1 {
			one_minimal_verified = true
		}
	}

	mut n := 2
	mut comp_start := 0
	for best_len >= 2 && !budget_exhausted {
		mut progressed := false
		if comp_start >= n {
			comp_start = 0
		}
		mut all_complements_checked := true
		for off := 0; off < n; off++ {
			chunk := (comp_start + off) % n
			s := int((u64(chunk) * u64(best_len)) / u64(n))
			e := int((u64(chunk + 1) * u64(best_len)) / u64(n))
			if e <= s {
				continue
			}
			clen := best_len - (e - s)
			for i := 0; i < s; i++ {
				cand[i] = best[i]
			}
			for i := e; i < best_len; i++ {
				cand[s + (i - e)] = best[i]
			}
			ev := ddmin_eval_bytes(cand[..clen], cfg, expected_code, pred_fn, user_data, mut
				cache, mut &evals_run, mut &cache_hits, steps_succeeded)!
			if ev.budget_hit {
				budget_exhausted = true
				all_complements_checked = false
				break
			}
			if ev.matched {
				for i := 0; i < clen; i++ {
					best[i] = cand[i]
				}
				best_len = clen
				current_code = ev.failure_code
				steps_succeeded++
				new_n := if n > 2 { n - 1 } else { 2 }
				n = if new_n > best_len { best_len } else { new_n }
				comp_start = if n > 0 { chunk % n } else { 0 }
				progressed = true
				all_complements_checked = false
				break
			}
		}
		if budget_exhausted {
			break
		}
		if !progressed && n >= 3 {
			// Subset-on-stall handles non-monotonic interference predicates (e.g. [C1, A, C2] -> [A]).
			for chunk := 0; chunk < n; chunk++ {
				s := int((u64(chunk) * u64(best_len)) / u64(n))
				e := int((u64(chunk + 1) * u64(best_len)) / u64(n))
				clen := e - s
				if clen <= 0 || clen == best_len {
					continue
				}
				for i := 0; i < clen; i++ {
					cand[i] = best[s + i]
				}
				ev := ddmin_eval_bytes(cand[..clen], cfg, expected_code, pred_fn, user_data, mut
					cache, mut &evals_run, mut &cache_hits, steps_succeeded)!
				if ev.budget_hit {
					budget_exhausted = true
					break
				}
				if ev.matched {
					for i := 0; i < clen; i++ {
						best[i] = cand[i]
					}
					best_len = clen
					current_code = ev.failure_code
					steps_succeeded++
					n = 2
					comp_start = 0
					progressed = true
					break
				}
			}
			if budget_exhausted {
				break
			}
		}
		if !progressed {
			if n >= best_len {
				if all_complements_checked {
					one_minimal_verified = true
				}
				break
			}
			next_n := if n > best_len / 2 { best_len } else { n * 2 }
			n = if next_n > best_len { best_len } else { next_n }
			comp_start = 0
		}
	}
	if !budget_exhausted && best_len <= 1 {
		one_minimal_verified = true
	}

	mut witness := if best_len > 0 { []u8{len: best_len} } else { []u8{} }
	for i := 0; i < best_len; i++ {
		witness[i] = best[i]
	}
	status := if one_minimal_verified && !budget_exhausted {
		DdminStatus.minimized_one_minimal
	} else {
		DdminStatus.budget_exhausted
	}
	return DdminBytesReport{
		status:           status
		is_one_minimal:   status == .minimized_one_minimal
		budget_exhausted: budget_exhausted
		original_len:     input.len
		minimized_len:    best_len
		evals_run:        evals_run
		cache_hits:       cache_hits
		steps_succeeded:  steps_succeeded
		failure_code:     current_code
		witness:          witness
	}
}

// ddmin_indices deterministically minimizes a failing ascending index set 0..item_count-1
// via bounded Zeller ddmin without copying domain elements.
// When status == .minimized_one_minimal, removing any single index from witness is verified
// not to reproduce the failure under cfg.match_policy (for deterministic pure pred_fn).
pub fn ddmin_indices(item_count int, cfg DdminConfig, pred_fn DdminIndicesFn, user_data voidptr) !DdminIndicesReport {
	cfg.validate()!
	if pred_fn == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'ddmin pred_fn must not be nil')
	}
	if item_count < 0 {
		return errors.new_literal(err_invalid_range, .invalid_input, 'ddmin item_count must be non-negative')
	}
	if item_count > max_ddmin_input_len {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'ddmin item_count exceeds max_ddmin_input_len')
	}
	if item_count > 0 && !memory.check_array_metadata_cap(item_count, u64(sizeof(int))) {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'ddmin index buffer capacity overflow')
	}

	mut best := if item_count > 0 { []int{len: item_count} } else { []int{} }
	for i := 0; i < item_count; i++ {
		best[i] = i
	}
	mut cand := if item_count > 0 { []int{len: item_count} } else { []int{} }
	mut cache := if cfg.dedup_policy == .exact_bounded {
		new_ddmin_index_cache(cfg.max_cache_entries, cfg.max_cache_bytes) or {
			if best.cap > 0 {
				unsafe { best.free() }
			}
			if cand.cap > 0 {
				unsafe { cand.free() }
			}
			return err
		}
	} else {
		DdminIndexCache{}
	}
	defer {
		if best.cap > 0 {
			unsafe { best.free() }
		}
		if cand.cap > 0 {
			unsafe { cand.free() }
		}
		cache.destroy()
	}

	mut evals_run := 1
	mut cache_hits := 0
	mut steps_succeeded := 0
	baseline := pred_fn(best, user_data)
	if baseline.status == .unset {
		return errors.new_literal(err_invalid_verdict, .invalid_input, 'ddmin baseline predicate returned unset verdict')
	}
	if baseline.status != .fail {
		return errors.new_literal(err_invalid_input, .invalid_input, 'ddmin baseline input does not fail predicate')
	}

	expected_code := baseline.failure_code
	mut current_code := baseline.failure_code
	mut best_len := item_count
	mut budget_exhausted := false
	mut one_minimal_verified := false

	if best_len == 0 {
		one_minimal_verified = true
	} else {
		empty_out := ddmin_eval_indices([]int{}, cfg, expected_code, pred_fn, user_data, mut
			cache, mut &evals_run, mut &cache_hits, steps_succeeded)!
		if empty_out.budget_hit {
			budget_exhausted = true
		} else if empty_out.matched {
			best_len = 0
			current_code = empty_out.failure_code
			steps_succeeded++
			one_minimal_verified = true
		} else if best_len == 1 {
			one_minimal_verified = true
		}
	}

	mut n := 2
	mut comp_start := 0
	for best_len >= 2 && !budget_exhausted {
		mut progressed := false
		if comp_start >= n {
			comp_start = 0
		}
		mut all_complements_checked := true
		for off := 0; off < n; off++ {
			chunk := (comp_start + off) % n
			s := int((u64(chunk) * u64(best_len)) / u64(n))
			e := int((u64(chunk + 1) * u64(best_len)) / u64(n))
			if e <= s {
				continue
			}
			clen := best_len - (e - s)
			for i := 0; i < s; i++ {
				cand[i] = best[i]
			}
			for i := e; i < best_len; i++ {
				cand[s + (i - e)] = best[i]
			}
			ev := ddmin_eval_indices(cand[..clen], cfg, expected_code, pred_fn, user_data, mut
				cache, mut &evals_run, mut &cache_hits, steps_succeeded)!
			if ev.budget_hit {
				budget_exhausted = true
				all_complements_checked = false
				break
			}
			if ev.matched {
				for i := 0; i < clen; i++ {
					best[i] = cand[i]
				}
				best_len = clen
				current_code = ev.failure_code
				steps_succeeded++
				new_n := if n > 2 { n - 1 } else { 2 }
				n = if new_n > best_len { best_len } else { new_n }
				comp_start = if n > 0 { chunk % n } else { 0 }
				progressed = true
				all_complements_checked = false
				break
			}
		}
		if budget_exhausted {
			break
		}
		if !progressed && n >= 3 {
			for chunk := 0; chunk < n; chunk++ {
				s := int((u64(chunk) * u64(best_len)) / u64(n))
				e := int((u64(chunk + 1) * u64(best_len)) / u64(n))
				clen := e - s
				if clen <= 0 || clen == best_len {
					continue
				}
				for i := 0; i < clen; i++ {
					cand[i] = best[s + i]
				}
				ev := ddmin_eval_indices(cand[..clen], cfg, expected_code, pred_fn, user_data, mut
					cache, mut &evals_run, mut &cache_hits, steps_succeeded)!
				if ev.budget_hit {
					budget_exhausted = true
					break
				}
				if ev.matched {
					for i := 0; i < clen; i++ {
						best[i] = cand[i]
					}
					best_len = clen
					current_code = ev.failure_code
					steps_succeeded++
					n = 2
					comp_start = 0
					progressed = true
					break
				}
			}
			if budget_exhausted {
				break
			}
		}
		if !progressed {
			if n >= best_len {
				if all_complements_checked {
					one_minimal_verified = true
				}
				break
			}
			next_n := if n > best_len / 2 { best_len } else { n * 2 }
			n = if next_n > best_len { best_len } else { next_n }
			comp_start = 0
		}
	}
	if !budget_exhausted && best_len <= 1 {
		one_minimal_verified = true
	}

	mut witness := if best_len > 0 { []int{len: best_len} } else { []int{} }
	for i := 0; i < best_len; i++ {
		witness[i] = best[i]
	}
	status := if one_minimal_verified && !budget_exhausted {
		DdminStatus.minimized_one_minimal
	} else {
		DdminStatus.budget_exhausted
	}
	return DdminIndicesReport{
		status:           status
		is_one_minimal:   status == .minimized_one_minimal
		budget_exhausted: budget_exhausted
		original_len:     item_count
		minimized_len:    best_len
		evals_run:        evals_run
		cache_hits:       cache_hits
		steps_succeeded:  steps_succeeded
		failure_code:     current_code
		witness:          witness
	}
}
