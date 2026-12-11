module concurrent

import base.context as bctx
import base.errors
import memory
import sync
import sync.stdatomic

pub const max_linearizability_ops = 64

pub const err_invalid_config = 40301
pub const err_uninitialized = 40302
pub const err_invalid_operation = 40303
pub const err_history_full = 40304
pub const err_invalid_interval = 40305
pub const err_limit_exceeded = 40306
pub const err_invalid_actor = 40307
pub const err_invalid_spec = 40308
pub const err_incomplete_operation = 40309
pub const err_replay_divergence = 40310
pub const err_stress_failed = 40311

struct HistoryOwnerCounter {
mut:
	next u64 = 1
}

const history_owner_counter = HistoryOwnerCounter{}

fn next_history_owner_id() !u64 {
	ptr := unsafe { &u64(&history_owner_counter.next) }
	for {
		cur := stdatomic.load_u64(ptr)
		if cur == max_u64 {
			return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'history owner id overflow')
		}
		if stdatomic.compare_and_swap_u64(ptr, cur, cur + 1) {
			return cur
		}
	}
	return 0
}

pub enum TimestampMode {
	unset
	sequence_counter
	clock_ns
}

pub enum BoundaryOrder {
	unset
	strict_before_only
	non_strict_before
}

pub enum PendingPolicy {
	unset
	reject_incomplete
	allow_omit_or_linearize
}

pub enum MemoPolicy {
	unset
	disabled
	exact_hash_and_eq
}

pub struct HistoryConfig {
pub:
	max_ops        int
	clock          bctx.MonotonicClockRef
	timestamp_mode TimestampMode
}

pub struct OpHandle {
	owner_id u64
	gen      u64
	id       int
	valid    bool
}

// is_valid reports whether h is a valid operation handle.
pub fn (h OpHandle) is_valid() bool {
	return h.valid
}

// op_id returns the zero-based operation index associated with h.
pub fn (h OpHandle) op_id() int {
	return h.id
}

pub struct Operation[I, O] {
pub:
	id        int
	actor_id  int
	invoke_ts u64
	return_ts u64
	completed bool
	input     I
	output    O
}

struct HistoryState[I, O] {
mut:
	mtx      &sync.Mutex = unsafe { nil }
	owner_id u64
	gen      u64
	seq      u64
	cfg      HistoryConfig
	ops      []Operation[I, O]
}

pub struct History[I, O] {
mut:
	state &HistoryState[I, O] = unsafe { nil }
}

// new_history constructs a thread-safe bounded History with pre-allocated capacity.
pub fn new_history[I, O](cfg HistoryConfig) !History[I, O] {
	if cfg.max_ops <= 0 || cfg.timestamp_mode == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid history configuration')
	}
	if cfg.timestamp_mode == .clock_ns && !cfg.clock.is_valid() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'clock_ns mode requires a valid monotonic clock')
	}
	if !memory.check_array_metadata_cap(cfg.max_ops, u64(sizeof(Operation[I, O]))) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'history max_ops capacity overflow')
	}
	owner_id := next_history_owner_id()!
	mut st := &HistoryState[I, O]{
		mtx:      sync.new_mutex()
		owner_id: owner_id
		gen:      1
		seq:      1
		cfg:      cfg
		ops:      []Operation[I, O]{cap: cfg.max_ops}
	}
	return History[I, O]{
		state: st
	}
}

// record_invoke records an operation invocation for actor_id and returns a generational OpHandle.
pub fn (mut h History[I, O]) record_invoke(actor_id int, input I) !OpHandle {
	if h.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized history')
	}
	if actor_id < 0 {
		return errors.new_literal(err_invalid_actor, .invalid_input, 'negative actor_id')
	}
	mut st := h.state
	mut sampled_ts := u64(0)
	if st.cfg.timestamp_mode == .clock_ns {
		clk := st.cfg.clock
		sampled_ts = clk.now_ns()
	}
	st.mtx.lock()
	if st.ops.len >= st.cfg.max_ops {
		st.mtx.unlock()
		return errors.new_literal(err_history_full, .limit_exceeded, 'history is full')
	}
	mut ts := u64(0)
	if st.cfg.timestamp_mode == .sequence_counter {
		ts = st.seq
		st.seq++
	} else {
		ts = sampled_ts
	}
	id := st.ops.len
	st.ops << Operation[I, O]{
		id:        id
		actor_id:  actor_id
		invoke_ts: ts
		return_ts: 0
		completed: false
		input:     input
	}
	handle := OpHandle{
		owner_id: st.owner_id
		gen:      st.gen
		id:       id
		valid:    true
	}
	st.mtx.unlock()
	return handle
}

// record_return completes the operation referenced by handle with output.
pub fn (mut h History[I, O]) record_return(handle OpHandle, output O) ! {
	if h.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized history')
	}
	if !handle.valid {
		return errors.new_literal(err_invalid_operation, .invalid_input, 'invalid operation handle')
	}
	mut st := h.state
	mut sampled_ts := u64(0)
	if st.cfg.timestamp_mode == .clock_ns {
		clk := st.cfg.clock
		sampled_ts = clk.now_ns()
	}
	st.mtx.lock()
	if handle.owner_id != st.owner_id || handle.gen != st.gen || handle.id < 0
		|| handle.id >= st.ops.len {
		st.mtx.unlock()
		return errors.new_literal(err_invalid_operation, .invalid_input, 'stale or foreign operation handle')
	}
	if st.ops[handle.id].completed {
		st.mtx.unlock()
		return errors.new_literal(err_invalid_operation, .invalid_input, 'operation already completed')
	}
	mut ts := u64(0)
	if st.cfg.timestamp_mode == .sequence_counter {
		ts = st.seq
		st.seq++
	} else {
		ts = sampled_ts
	}
	prev := st.ops[handle.id]
	if ts < prev.invoke_ts {
		st.mtx.unlock()
		return errors.new_literal(err_invalid_interval, .invalid_input, 'return timestamp precedes invoke timestamp')
	}
	st.ops[handle.id] = Operation[I, O]{
		id:        prev.id
		actor_id:  prev.actor_id
		invoke_ts: prev.invoke_ts
		return_ts: ts
		completed: true
		input:     prev.input
		output:    output
	}
	st.mtx.unlock()
}

// add_operation appends a pre-constructed Operation interval to h.
pub fn (mut h History[I, O]) add_operation(op Operation[I, O]) ! {
	if h.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized history')
	}
	if op.actor_id < 0 {
		return errors.new_literal(err_invalid_actor, .invalid_input, 'negative actor_id')
	}
	if op.completed && op.return_ts < op.invoke_ts {
		return errors.new_literal(err_invalid_interval, .invalid_input, 'return timestamp precedes invoke timestamp')
	}
	mut st := h.state
	st.mtx.lock()
	if st.ops.len >= st.cfg.max_ops {
		st.mtx.unlock()
		return errors.new_literal(err_history_full, .limit_exceeded, 'history is full')
	}
	id := st.ops.len
	st.ops << Operation[I, O]{
		id:        id
		actor_id:  op.actor_id
		invoke_ts: op.invoke_ts
		return_ts: op.return_ts
		completed: op.completed
		input:     op.input
		output:    op.output
	}
	st.mtx.unlock()
}

// is_valid reports whether h is initialized and not destroyed.
pub fn (h &History[I, O]) is_valid() bool {
	return h.state != unsafe { nil }
}

// len returns the current number of recorded operations in h.
pub fn (h &History[I, O]) len() int {
	if h.state == unsafe { nil } {
		return 0
	}
	mut st := unsafe { &HistoryState[I, O](h.state) }
	st.mtx.lock()
	n := st.ops.len
	st.mtx.unlock()
	return n
}

// cap returns the maximum operation capacity of h.
pub fn (h &History[I, O]) cap() int {
	if h.state == unsafe { nil } {
		return 0
	}
	mut st := unsafe { &HistoryState[I, O](h.state) }
	st.mtx.lock()
	c := st.cfg.max_ops
	st.mtx.unlock()
	return c
}

// at returns a copy of the recorded Operation at index.
pub fn (h &History[I, O]) at(index int) !Operation[I, O] {
	if h.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized history')
	}
	if index < 0 {
		return errors.new_literal(err_invalid_operation, .invalid_input, 'negative operation index')
	}
	mut st := unsafe { &HistoryState[I, O](h.state) }
	st.mtx.lock()
	if index >= st.ops.len {
		st.mtx.unlock()
		return errors.new_literal(err_invalid_operation, .invalid_input, 'operation index out of range')
	}
	op := st.ops[index]
	st.mtx.unlock()
	return op
}

// reset clears all operations and increments the history generation, invalidating prior handles.
pub fn (mut h History[I, O]) reset() {
	if h.state == unsafe { nil } {
		return
	}
	mut st := h.state
	st.mtx.lock()
	st.gen++
	st.seq = 1
	unsafe {
		st.ops.len = 0
	}
	st.mtx.unlock()
}

// destroy releases all heap storage owned by h idempotently.
pub fn (mut h History[I, O]) destroy() {
	if h.state == unsafe { nil } {
		return
	}
	mut st := h.state
	h.state = unsafe { nil }
	unsafe {
		st.ops.free()
	}
	if st.mtx != unsafe { nil } {
		st.mtx.destroy()
		unsafe { free(st.mtx) }
		st.mtx = unsafe { nil }
	}
	unsafe { free(st) }
}

pub type InitStateFn[S] = fn (voidptr) S

pub type StepFn[S, I, O] = fn (S, I, voidptr) (S, O, bool)

pub type OutputEqFn[O] = fn (O, O, voidptr) bool

pub type StateHashFn[S] = fn (S, voidptr) u64

pub type StateEqFn[S] = fn (S, S, voidptr) bool

pub struct Model[S, I, O] {
pub:
	init_fn    InitStateFn[S]  = unsafe { nil }
	step_fn    StepFn[S, I, O] = unsafe { nil }
	output_eq  OutputEqFn[O]   = unsafe { nil }
	state_hash StateHashFn[S]  = unsafe { nil }
	state_eq   StateEqFn[S]    = unsafe { nil }
	user_data  voidptr
}

pub struct CheckConfig {
pub:
	max_search_steps u64
	boundary_order   BoundaryOrder
	pending_policy   PendingPolicy
	memo_policy      MemoPolicy
	max_memo_entries int
}

pub enum LinearizabilityStatus {
	unset
	linearizable
	non_linearizable
	budget_exhausted
}

pub struct Counterexample {
pub mut:
	deepest_valid_prefix []int
	blocking_op_ids      []int
pub:
	max_prefix_len int
	history_len    int
}

// destroy frees slices owned by c idempotently.
pub fn (mut c Counterexample) destroy() {
	if c.deepest_valid_prefix.len > 0 || c.deepest_valid_prefix.cap > 0 {
		unsafe { c.deepest_valid_prefix.free() }
	}
	if c.blocking_op_ids.len > 0 || c.blocking_op_ids.cap > 0 {
		unsafe { c.blocking_op_ids.free() }
	}
	c = Counterexample{}
}

pub struct LinearizabilityReport {
pub:
	status         LinearizabilityStatus
	linearizable   bool
	steps_explored u64
	memo_hits      u64
pub mut:
	linearization_order []int
	counterexample      Counterexample
}

// destroy frees all heap slices owned by r idempotently.
pub fn (mut r LinearizabilityReport) destroy() {
	if r.linearization_order.len > 0 || r.linearization_order.cap > 0 {
		unsafe { r.linearization_order.free() }
	}
	r.counterexample.destroy()
	r = LinearizabilityReport{}
}

struct SearchFrame[S] {
	state        S
	visited_mask u64
	chosen_op    int
mut:
	next_idx int
}

struct MemoEntry[S] {
	visited_mask u64
	hash         u64
	state        S
}

// check_linearizability runs exact iterative Wing-Gong-Lowe linearizability checking on history.
pub fn check_linearizability[S, I, O](history &History[I, O], model Model[S, I, O], cfg CheckConfig) !LinearizabilityReport {
	if !history.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized history')
	}
	if model.init_fn == unsafe { nil } || model.step_fn == unsafe { nil }
		|| model.output_eq == unsafe { nil } {
		return errors.new_literal(err_invalid_spec, .invalid_input, 'model callbacks must be non-nil')
	}
	if cfg.max_search_steps == 0 || cfg.boundary_order == .unset || cfg.pending_policy == .unset
		|| cfg.memo_policy == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid linearizability check config')
	}
	if cfg.memo_policy == .disabled && cfg.max_memo_entries != 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_memo_entries must be 0 when memoization is disabled')
	}
	if cfg.memo_policy == .exact_hash_and_eq {
		if cfg.max_memo_entries <= 0 {
			return errors.new_literal(err_invalid_config, .invalid_input, 'max_memo_entries must be positive when memoization is enabled')
		}
		if model.state_hash == unsafe { nil } || model.state_eq == unsafe { nil } {
			return errors.new_literal(err_invalid_spec, .invalid_input, 'state_hash and state_eq are required for exact_hash_and_eq')
		}
		if !memory.check_array_metadata_cap(cfg.max_memo_entries, u64(sizeof(MemoEntry[S]))) {
			return errors.new_literal(err_invalid_config, .invalid_input, 'max_memo_entries capacity overflow')
		}
	}

	mut st := unsafe { &HistoryState[I, O](history.state) }
	st.mtx.lock()
	n := st.ops.len
	if n > max_linearizability_ops {
		st.mtx.unlock()
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'history exceeds max_linearizability_ops')
	}
	mut ops := []Operation[I, O]{cap: n}
	defer {
		unsafe { ops.free() }
	}
	for i := 0; i < n; i++ {
		ops << st.ops[i]
	}
	st.mtx.unlock()

	if cfg.pending_policy == .reject_incomplete {
		for i := 0; i < n; i++ {
			if !ops[i].completed {
				return errors.new_literal(err_incomplete_operation, .invalid_input, 'incomplete operation rejected by policy')
			}
		}
	}

	if n == 0 {
		return LinearizabilityReport{
			status:       .linearizable
			linearizable: true
		}
	}

	mut prereq_mask := [max_linearizability_ops]u64{}
	mut completed_mask := u64(0)
	for i := 0; i < n; i++ {
		if ops[i].completed {
			completed_mask |= (u64(1) << u64(i))
		}
		mut mask := u64(0)
		for j := 0; j < n; j++ {
			if i == j || !ops[j].completed {
				continue
			}
			precedes := if cfg.boundary_order == .strict_before_only {
				ops[j].return_ts < ops[i].invoke_ts
			} else {
				ops[j].return_ts <= ops[i].invoke_ts
			}
			if precedes {
				mask |= (u64(1) << u64(j))
			}
		}
		prereq_mask[i] = mask
	}

	mut stack := []SearchFrame[S]{cap: n + 1}
	defer {
		unsafe { stack.free() }
	}
	memo_cap := if cfg.memo_policy == .exact_hash_and_eq { cfg.max_memo_entries } else { 0 }
	mut memo := []MemoEntry[S]{cap: memo_cap}
	defer {
		unsafe { memo.free() }
	}
	mut best_prefix := []int{cap: n}
	defer {
		unsafe { best_prefix.free() }
	}
	mut best_blocking := []int{cap: n}
	defer {
		unsafe { best_blocking.free() }
	}
	mut has_best_blocking := false

	init_state := model.init_fn(model.user_data)
	stack << SearchFrame[S]{
		state:        init_state
		visited_mask: 0
		chosen_op:    -1
		next_idx:     0
	}

	mut steps := u64(0)
	mut memo_hits := u64(0)

	for stack.len > 0 {
		top_idx := stack.len - 1
		cur_mask := stack[top_idx].visited_mask
		if (cur_mask & completed_mask) == completed_mask {
			mut witness := []int{cap: top_idx}
			for k := 1; k < stack.len; k++ {
				witness << stack[k].chosen_op
			}
			return LinearizabilityReport{
				status:              .linearizable
				linearizable:        true
				steps_explored:      steps
				memo_hits:           memo_hits
				linearization_order: witness
			}
		}

		mut advanced := false
		mut i := stack[top_idx].next_idx
		for i < n {
			bit := u64(1) << u64(i)
			if (cur_mask & bit) != 0 || (cur_mask & prereq_mask[i]) != prereq_mask[i] {
				i++
				continue
			}
			if steps >= cfg.max_search_steps {
				return LinearizabilityReport{
					status:         .budget_exhausted
					linearizable:   false
					steps_explored: steps
					memo_hits:      memo_hits
				}
			}
			steps++
			next_state, expected_out, allowed := model.step_fn(stack[top_idx].state,
				ops[i].input, model.user_data)
			mut valid_step := allowed
			if valid_step && ops[i].completed {
				valid_step = model.output_eq(ops[i].output, expected_out, model.user_data)
			}
			if !valid_step {
				i++
				continue
			}

			next_mask := cur_mask | bit
			if cfg.memo_policy == .exact_hash_and_eq {
				h_val := model.state_hash(next_state, model.user_data)
				mut seen := false
				for m := 0; m < memo.len; m++ {
					if memo[m].visited_mask == next_mask && memo[m].hash == h_val
						&& model.state_eq(memo[m].state, next_state, model.user_data) {
						seen = true
						break
					}
				}
				if seen {
					memo_hits++
					i++
					continue
				}
				if memo.len < cfg.max_memo_entries {
					memo << MemoEntry[S]{
						visited_mask: next_mask
						hash:         h_val
						state:        next_state
					}
				}
			}

			stack[top_idx].next_idx = i + 1
			stack << SearchFrame[S]{
				state:        next_state
				visited_mask: next_mask
				chosen_op:    i
				next_idx:     0
			}
			if stack.len - 1 > best_prefix.len {
				unsafe {
					best_prefix.len = 0
				}
				for k := 1; k < stack.len; k++ {
					best_prefix << stack[k].chosen_op
				}
				has_best_blocking = false
			}
			advanced = true
			break
		}

		if !advanced {
			if top_idx == best_prefix.len && !has_best_blocking {
				unsafe {
					best_blocking.len = 0
				}
				for j := 0; j < n; j++ {
					bit_j := u64(1) << u64(j)
					if (cur_mask & bit_j) == 0 && (cur_mask & prereq_mask[j]) == prereq_mask[j] {
						best_blocking << j
					}
				}
				has_best_blocking = true
			}
			unsafe {
				stack.len--
			}
		}
	}

	mut out_prefix := []int{cap: best_prefix.len}
	for v in best_prefix {
		out_prefix << v
	}
	mut out_blocking := []int{cap: best_blocking.len}
	for v in best_blocking {
		out_blocking << v
	}
	return LinearizabilityReport{
		status:         .non_linearizable
		linearizable:   false
		steps_explored: steps
		memo_hits:      memo_hits
		counterexample: Counterexample{
			deepest_valid_prefix: out_prefix
			blocking_op_ids:      out_blocking
			max_prefix_len:       out_prefix.len
			history_len:          n
		}
	}
}
