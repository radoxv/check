// Module fault provides simulation-independent named-point fault injection
// (FaultPlan, FaultInjector, owner-bound PointId, explicit TriggerCap,
// Failure, FaultReport) with exact seeded replay and monotonic virtual-clock
// trace recording.
module fault

import base.context as bctx
import base.errors
import check
import kernels.random
import memory
import sync
import sync.stdatomic

pub const max_point_name_len = 64

// Local stable error codes for module check.fault (40200..40299).
pub const err_invalid_config = 40201 // .invalid_input
pub const err_uninitialized = 40202 // .invalid_input
pub const err_invalid_point = 40203 // .invalid_input
pub const err_invalid_rule = 40204 // .invalid_input
pub const err_point_limit_exceeded = 40205 // .limit_exceeded
pub const err_rule_limit_exceeded = 40206 // .limit_exceeded
pub const err_unknown_point = 40207 // .not_found
pub const err_buffer_too_small = 40208 // .invalid_input
pub const err_invalid_failure = 40209 // .invalid_input

struct OwnerIdCounter {
mut:
	next u64 = 1
}

const owner_id_counter = OwnerIdCounter{}

fn next_owner_id() !u64 {
	ptr := unsafe { &u64(&owner_id_counter.next) }
	for {
		cur := stdatomic.load_u64(ptr)
		if cur == max_u64 {
			return errors.new_literal(err_invalid_config, .limit_exceeded, 'fault owner id overflow')
		}
		if stdatomic.compare_and_swap_u64(ptr, cur, cur + 1) {
			return cur
		}
	}
	return 0
}

fn is_valid_point_byte(b u8) bool {
	return (b >= `a` && b <= `z`) || (b >= `A` && b <= `Z`) || (b >= `0` && b <= `9`)
		|| b == `.` || b == `_` || b == `:` || b == `-`
}

// PointName stores a validated 1..64 ASCII point identifier inline (0 heap allocations).
pub struct PointName {
	buf [64]u8
	n   u8
}

// new_point_name validates name (1..64 ASCII bytes in [a-zA-Z0-9._:-]) and returns a PointName.
pub fn new_point_name(name string) !PointName {
	if name == '' || name.len > max_point_name_len {
		return errors.new_literal(err_invalid_point, .invalid_input, 'invalid point name length')
	}
	mut buf := [64]u8{}
	for i in 0 .. name.len {
		b := name[i]
		if !is_valid_point_byte(b) {
			return errors.new_literal(err_invalid_point, .invalid_input, 'invalid point name character')
		}
		buf[i] = b
	}
	return PointName{
		buf: buf
		n:   u8(name.len)
	}
}

// is_valid reports whether p holds a valid non-empty point name.
pub fn (p PointName) is_valid() bool {
	if p.n == 0 || int(p.n) > max_point_name_len {
		return false
	}
	for i in 0 .. int(p.n) {
		if !is_valid_point_byte(p.buf[i]) {
			return false
		}
	}
	return true
}

// len returns the byte length of p (0 if invalid).
pub fn (p PointName) len() int {
	if !p.is_valid() {
		return 0
	}
	return int(p.n)
}

// equals_str compares p to s without allocating.
pub fn (p PointName) equals_str(s string) bool {
	if !p.is_valid() || s.len != int(p.n) {
		return false
	}
	for i in 0 .. int(p.n) {
		if p.buf[i] != s[i] {
			return false
		}
	}
	return true
}

fn (p PointName) equals_point(other PointName) bool {
	if p.n != other.n {
		return false
	}
	for i in 0 .. int(p.n) {
		if p.buf[i] != other.buf[i] {
			return false
		}
	}
	return true
}

// copy_into copies p's bytes into dst and returns the number of bytes written.
pub fn (p PointName) copy_into(mut dst []u8) !int {
	if !p.is_valid() {
		return errors.new_literal(err_invalid_point, .invalid_input, 'invalid point name')
	}
	n := int(p.n)
	if dst.len < n {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination buffer too small for point name')
	}
	for i in 0 .. n {
		dst[i] = p.buf[i]
	}
	return n
}

// PointId is an owner-bound handle to a registered fault point.
pub struct PointId {
	owner_id u64
	idx      u32
	valid    bool
}

// is_valid reports whether id was constructed for a live owner.
pub fn (id PointId) is_valid() bool {
	return id.valid && id.owner_id != 0
}

// index returns the 0-based point slot index, or -1 if invalid.
pub fn (id PointId) index() int {
	if !id.is_valid() {
		return -1
	}
	return int(id.idx)
}

// TriggerCapKind distinguishes unset, finite, and unlimited trigger caps.
pub enum TriggerCapKind {
	unset
	finite
	unlimited
}

// TriggerCap bounds how many times a rule may trigger. Zero value .unset fails closed.
pub struct TriggerCap {
	k   TriggerCapKind
	max u64
}

// cap_times constructs a finite TriggerCap allowing max_triggers >= 1 activations.
pub fn cap_times(max_triggers u64) !TriggerCap {
	if max_triggers < 1 {
		return errors.new_literal(err_invalid_rule, .invalid_input, 'trigger cap must be >= 1')
	}
	return TriggerCap{
		k:   .finite
		max: max_triggers
	}
}

// cap_unlimited constructs an explicit unlimited TriggerCap.
pub fn cap_unlimited() TriggerCap {
	return TriggerCap{
		k:   .unlimited
		max: 0
	}
}

// validate checks that c is initialized and has valid bounds.
pub fn (c TriggerCap) validate() ! {
	match c.k {
		.unset {
			return errors.new_literal(err_invalid_rule, .invalid_input, 'unset trigger cap')
		}
		.finite {
			if c.max < 1 {
				return errors.new_literal(err_invalid_rule, .invalid_input, 'finite trigger cap must be >= 1')
			}
		}
		.unlimited {
			if c.max != 0 {
				return errors.new_literal(err_invalid_rule, .invalid_input, 'unlimited trigger cap must have max 0')
			}
		}
	}
}

// FailureKind enumerates modeled fault outcomes. Zero value .unset fails closed.
pub enum FailureKind {
	unset
	error_code
	timeout
	partial_io
	corrupt_bytes
	delay_ns
	oom
}

// Failure describes an injected fault outcome.
pub struct Failure {
pub:
	kind          FailureKind
	error_code    int
	category      errors.Code
	partial_bytes int
	delay_ns      u64
	corrupt_xor   u8
}

// fail_error constructs an error-code Failure with an explicit category.
pub fn fail_error(error_code int, category errors.Code) !Failure {
	if error_code == 0 || error_code == err_invalid_failure || category == .unknown {
		return errors.new_literal(err_invalid_failure, .invalid_input, 'invalid failure error code or category')
	}
	return Failure{
		kind:       .error_code
		error_code: error_code
		category:   category
	}
}

// fail_timeout constructs a timeout Failure with category .timeout.
pub fn fail_timeout(error_code int) !Failure {
	if error_code == 0 || error_code == err_invalid_failure {
		return errors.new_literal(err_invalid_failure, .invalid_input, 'invalid timeout failure error code')
	}
	return Failure{
		kind:       .timeout
		error_code: error_code
		category:   .timeout
	}
}

// fail_partial_io constructs a partial I/O Failure with partial_bytes >= 0.
pub fn fail_partial_io(partial_bytes int) !Failure {
	if partial_bytes < 0 {
		return errors.new_literal(err_invalid_failure, .invalid_input, 'partial_bytes must be >= 0')
	}
	return Failure{
		kind:          .partial_io
		partial_bytes: partial_bytes
	}
}

// fail_corrupt constructs a byte-corruption Failure with non-zero XOR mask.
pub fn fail_corrupt(corrupt_xor u8) !Failure {
	if corrupt_xor == 0 {
		return errors.new_literal(err_invalid_failure, .invalid_input, 'corrupt_xor must be non-zero')
	}
	return Failure{
		kind:        .corrupt_bytes
		corrupt_xor: corrupt_xor
	}
}

// fail_delay constructs a virtual-clock delay Failure with delay_ns > 0.
pub fn fail_delay(delay_ns u64) !Failure {
	if delay_ns == 0 {
		return errors.new_literal(err_invalid_failure, .invalid_input, 'delay_ns must be > 0')
	}
	return Failure{
		kind:     .delay_ns
		delay_ns: delay_ns
	}
}

// fail_oom constructs an out-of-memory Failure with category .limit_exceeded.
pub fn fail_oom(error_code int) !Failure {
	if error_code == 0 || error_code == err_invalid_failure {
		return errors.new_literal(err_invalid_failure, .invalid_input, 'invalid oom failure error code')
	}
	return Failure{
		kind:       .oom
		error_code: error_code
		category:   .limit_exceeded
	}
}

// validate verifies that f is a well-formed Failure.
pub fn (f Failure) validate() ! {
	match f.kind {
		.unset {
			return errors.new_literal(err_invalid_failure, .invalid_input, 'unset failure kind')
		}
		.error_code, .timeout, .oom {
			if f.error_code == 0 || f.error_code == err_invalid_failure || f.category == .unknown {
				return errors.new_literal(err_invalid_failure, .invalid_input, 'invalid error failure fields')
			}
		}
		.partial_io {
			if f.partial_bytes < 0 {
				return errors.new_literal(err_invalid_failure, .invalid_input, 'negative partial_bytes')
			}
		}
		.corrupt_bytes {
			if f.corrupt_xor == 0 {
				return errors.new_literal(err_invalid_failure, .invalid_input, 'zero corrupt_xor')
			}
		}
		.delay_ns {
			if f.delay_ns == 0 {
				return errors.new_literal(err_invalid_failure, .invalid_input, 'zero delay_ns')
			}
		}
	}
}

// is_error_kind reports whether f represents an error-returning failure (.error_code, .timeout, .oom).
pub fn (f Failure) is_error_kind() bool {
	return f.kind == .error_code || f.kind == .timeout || f.kind == .oom
}

// raise always returns an error: the injected error for error kinds, or err_invalid_failure otherwise.
pub fn (f Failure) raise() ! {
	f.validate()!
	if !f.is_error_kind() {
		return errors.new_literal(err_invalid_failure, .invalid_input, 'failure kind is not an error kind')
	}
	msg := match f.kind {
		.timeout { 'injected timeout failure' }
		.oom { 'injected oom failure' }
		else { 'injected error failure' }
	}
	return errors.new_literal(f.error_code, f.category, msg)
}

// TriggerKind identifies a fault rule's activation schedule.
pub enum TriggerKind {
	unset
	always
	once_next
	after_n_hits
	every_n_hits
	probabilistic
}

// UnknownPointPolicy controls check() on unregistered point names. Zero value .unset fails closed.
pub enum UnknownPointPolicy {
	unset
	pass_through
	reject_unknown
}

// PlanConfig configures a FaultPlan or FaultInjector with explicit positive bounds.
pub struct PlanConfig {
pub:
	seed                 check.Seed
	max_points           int
	max_rules            int
	max_trace            int
	unknown_point_policy UnknownPointPolicy
	clock                bctx.MonotonicClockRef
}

fn validate_plan_config(cfg PlanConfig) ! {
	if !cfg.seed.is_valid() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'uninitialized seed in PlanConfig')
	}
	if cfg.max_points <= 0 || !memory.check_array_metadata_cap(cfg.max_points, sizeof(PointSlot)) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid max_points in PlanConfig')
	}
	if cfg.max_rules <= 0 || !memory.check_array_metadata_cap(cfg.max_rules, sizeof(FaultRule)) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid max_rules in PlanConfig')
	}
	if cfg.max_trace < 0 || !memory.check_array_metadata_cap(cfg.max_trace, sizeof(TraceEntry)) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid max_trace in PlanConfig')
	}
	if cfg.unknown_point_policy == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'unset unknown_point_policy in PlanConfig')
	}
	if !cfg.clock.is_valid() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid clock in PlanConfig')
	}
}

// TraceEntry records a single committed fault check and its monotonic timestamp.
pub struct TraceEntry {
pub:
	seq          u64
	timestamp_ns u64
	point        PointName
	hit_index    u64
	injected     bool
	rule_index   int
	failure      Failure
}

// FaultReport summarizes checks, injections, trace capacity, and registered points/rules.
pub struct FaultReport {
pub:
	seed           check.Seed
	total_checks   u64
	total_injected u64
	unknown_hits   u64
	trace_recorded int
	trace_dropped  u64
	point_count    int
	rule_count     int
}

struct PointSlot {
mut:
	name PointName
	hits u64
}

struct FaultRule {
	point_idx     int
	kind          TriggerKind
	skip_hits     u64
	trigger_count u64
	period        u64
	offset        u64
	prob_permille u16
	cap           TriggerCap
	failure       Failure
mut:
	fired_count u64
	active      bool = true
}

struct PlanState {
mut:
	cfg      PlanConfig
	owner_id u64
	points   []PointSlot
	rules    []FaultRule
}

// FaultPlan is a single-owner reusable fault schedule blueprint. Call destroy() under -gc none.
pub struct FaultPlan {
mut:
	state &PlanState = unsafe { nil }
}

// new_plan constructs a validated FaultPlan.
pub fn new_plan(cfg PlanConfig) !FaultPlan {
	validate_plan_config(cfg)!
	owner_id := next_owner_id()!
	mut points := []PointSlot{cap: cfg.max_points}
	mut rules := []FaultRule{cap: cfg.max_rules}
	mut ok := false
	defer {
		if !ok {
			unsafe {
				points.free()
				rules.free()
			}
		}
	}
	st := &PlanState{
		cfg:      cfg
		owner_id: owner_id
		points:   points
		rules:    rules
	}
	ok = true
	return FaultPlan{
		state: st
	}
}

fn find_point_idx(points []PointSlot, pname PointName) int {
	for i in 0 .. points.len {
		if points[i].name.equals_point(pname) {
			return i
		}
	}
	return -1
}

fn register_point_in(mut points []PointSlot, owner_id u64, max_points int, name string) !PointId {
	pname := new_point_name(name)!
	existing := find_point_idx(points, pname)
	if existing >= 0 {
		return PointId{
			owner_id: owner_id
			idx:      u32(existing)
			valid:    true
		}
	}
	if points.len >= max_points {
		return errors.new_literal(err_point_limit_exceeded, .limit_exceeded, 'point limit exceeded')
	}
	idx := points.len
	points << PointSlot{
		name: pname
		hits: 0
	}
	return PointId{
		owner_id: owner_id
		idx:      u32(idx)
		valid:    true
	}
}

fn add_rule_atomic(mut points []PointSlot, mut rules []FaultRule, max_points int, max_rules int, point string, rule FaultRule) ! {
	pname := new_point_name(point)!
	rule.failure.validate()!
	if rules.len >= max_rules {
		return errors.new_literal(err_rule_limit_exceeded, .limit_exceeded, 'rule limit exceeded')
	}
	mut pidx := find_point_idx(points, pname)
	if pidx < 0 {
		if points.len >= max_points {
			return errors.new_literal(err_point_limit_exceeded, .limit_exceeded, 'point limit exceeded')
		}
		pidx = points.len
		points << PointSlot{
			name: pname
			hits: 0
		}
	}
	rules << FaultRule{
		point_idx:     pidx
		kind:          rule.kind
		skip_hits:     rule.skip_hits
		trigger_count: rule.trigger_count
		period:        rule.period
		offset:        rule.offset
		prob_permille: rule.prob_permille
		cap:           rule.cap
		failure:       rule.failure
		fired_count:   0
		active:        true
	}
}

// register_point registers name on p (idempotent) and returns an owner-bound PointId.
pub fn (mut p FaultPlan) register_point(name string) !PointId {
	if p.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault plan')
	}
	return register_point_in(mut p.state.points, p.state.owner_id, p.state.cfg.max_points,
		name)
}

// fail_next schedules failure on the next hit to point.
pub fn (mut p FaultPlan) fail_next(point string, failure Failure) ! {
	if p.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault plan')
	}
	add_rule_atomic(mut p.state.points, mut p.state.rules, p.state.cfg.max_points, p.state.cfg.max_rules,
		point, FaultRule{
			kind:    .once_next
			failure: failure
		})!
}

// fail_after schedules failure for trigger_count hits after skip_hits initial hits.
pub fn (mut p FaultPlan) fail_after(point string, skip_hits u64, trigger_count u64, failure Failure) ! {
	if p.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault plan')
	}
	if trigger_count < 1 {
		return errors.new_literal(err_invalid_rule, .invalid_input, 'trigger_count must be >= 1')
	}
	add_rule_atomic(mut p.state.points, mut p.state.rules, p.state.cfg.max_points, p.state.cfg.max_rules,
		point, FaultRule{
			kind:          .after_n_hits
			skip_hits:     skip_hits
			trigger_count: trigger_count
			failure:       failure
		})!
}

// fail_every schedules failure whenever hit % period == offset, bounded by cap.
pub fn (mut p FaultPlan) fail_every(point string, period u64, offset u64, cap TriggerCap, failure Failure) ! {
	if p.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault plan')
	}
	if period < 1 || offset >= period {
		return errors.new_literal(err_invalid_rule, .invalid_input, 'invalid period or offset')
	}
	cap.validate()!
	add_rule_atomic(mut p.state.points, mut p.state.rules, p.state.cfg.max_points, p.state.cfg.max_rules,
		point, FaultRule{
			kind:    .every_n_hits
			period:  period
			offset:  offset
			cap:     cap
			failure: failure
		})!
}

// fail_probabilistic schedules failure with prob_permille/1000 probability, bounded by cap.
pub fn (mut p FaultPlan) fail_probabilistic(point string, prob_permille u16, cap TriggerCap, failure Failure) ! {
	if p.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault plan')
	}
	if prob_permille < 1 || prob_permille > 1000 {
		return errors.new_literal(err_invalid_rule, .invalid_input, 'prob_permille must be in 1..1000')
	}
	cap.validate()!
	add_rule_atomic(mut p.state.points, mut p.state.rules, p.state.cfg.max_points, p.state.cfg.max_rules,
		point, FaultRule{
			kind:          .probabilistic
			prob_permille: prob_permille
			cap:           cap
			failure:       failure
		})!
}

// fail_always schedules failure on every hit to point, bounded by cap.
pub fn (mut p FaultPlan) fail_always(point string, cap TriggerCap, failure Failure) ! {
	if p.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault plan')
	}
	cap.validate()!
	add_rule_atomic(mut p.state.points, mut p.state.rules, p.state.cfg.max_points, p.state.cfg.max_rules,
		point, FaultRule{
			kind:    .always
			cap:     cap
			failure: failure
		})!
}

// destroy releases p's heap storage idempotently.
pub fn (mut p FaultPlan) destroy() {
	if p.state == unsafe { nil } {
		return
	}
	mut st := p.state
	p.state = unsafe { nil }
	unsafe {
		st.points.free()
		st.rules.free()
		free(st)
	}
}

struct InjectorState {
mut:
	mtx            &sync.Mutex = unsafe { nil }
	cfg            PlanConfig
	owner_id       u64
	rng            random.Rng
	points         []PointSlot
	rules          []FaultRule
	trace          []TraceEntry
	total_checks   u64
	total_injected u64
	unknown_hits   u64
	trace_dropped  u64
	next_seq       u64 = 1
}

// FaultInjector is a thread-safe, heap-backed fault injector. Call destroy() after workers join.
pub struct FaultInjector {
mut:
	state &InjectorState = unsafe { nil }
}

// new_injector deep-copies plan into an independent FaultInjector with its own owner_id.
pub fn new_injector(plan &FaultPlan) !FaultInjector {
	if plan.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault plan')
	}
	cfg := plan.state.cfg
	validate_plan_config(cfg)!
	owner_id := next_owner_id()!
	rng := cfg.seed.rng()!

	mut points := []PointSlot{cap: cfg.max_points}
	mut rules := []FaultRule{cap: cfg.max_rules}
	mut trace := []TraceEntry{cap: cfg.max_trace}
	mut mtx := unsafe { &sync.Mutex(nil) }
	mut ok := false
	defer {
		if !ok {
			if mtx != unsafe { nil } {
				mtx.destroy()
				unsafe { free(mtx) }
			}
			unsafe {
				points.free()
				rules.free()
				trace.free()
			}
		}
	}

	for i in 0 .. plan.state.points.len {
		points << PointSlot{
			name: plan.state.points[i].name
			hits: 0
		}
	}
	for i in 0 .. plan.state.rules.len {
		r := plan.state.rules[i]
		rules << FaultRule{
			point_idx:     r.point_idx
			kind:          r.kind
			skip_hits:     r.skip_hits
			trigger_count: r.trigger_count
			period:        r.period
			offset:        r.offset
			prob_permille: r.prob_permille
			cap:           r.cap
			failure:       r.failure
			fired_count:   0
			active:        r.active
		}
	}
	mtx = sync.new_mutex()
	st := &InjectorState{
		mtx:      mtx
		cfg:      cfg
		owner_id: owner_id
		rng:      rng
		points:   points
		rules:    rules
		trace:    trace
		next_seq: 1
	}
	ok = true
	return FaultInjector{
		state: st
	}
}

// seeded constructs an empty FaultInjector directly from cfg.
pub fn seeded(cfg PlanConfig) !FaultInjector {
	validate_plan_config(cfg)!
	owner_id := next_owner_id()!
	rng := cfg.seed.rng()!

	mut points := []PointSlot{cap: cfg.max_points}
	mut rules := []FaultRule{cap: cfg.max_rules}
	mut trace := []TraceEntry{cap: cfg.max_trace}
	mut mtx := unsafe { &sync.Mutex(nil) }
	mut ok := false
	defer {
		if !ok {
			if mtx != unsafe { nil } {
				mtx.destroy()
				unsafe { free(mtx) }
			}
			unsafe {
				points.free()
				rules.free()
				trace.free()
			}
		}
	}

	mtx = sync.new_mutex()
	st := &InjectorState{
		mtx:      mtx
		cfg:      cfg
		owner_id: owner_id
		rng:      rng
		points:   points
		rules:    rules
		trace:    trace
		next_seq: 1
	}
	ok = true
	return FaultInjector{
		state: st
	}
}

// register_point registers name on fi (idempotent) and returns an owner-bound PointId.
pub fn (mut fi FaultInjector) register_point(name string) !PointId {
	if fi.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault injector')
	}
	mut st := fi.state
	st.mtx.lock()
	defer {
		st.mtx.unlock()
	}
	return register_point_in(mut st.points, st.owner_id, st.cfg.max_points, name)
}

// point_id looks up an existing registered point on fi and returns its PointId.
pub fn (fi &FaultInjector) point_id(name string) !PointId {
	if fi.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault injector')
	}
	pname := new_point_name(name)!
	mut st := fi.state
	st.mtx.lock()
	defer {
		st.mtx.unlock()
	}
	idx := find_point_idx(st.points, pname)
	if idx < 0 {
		return errors.new_literal(err_unknown_point, .not_found, 'unknown fault point')
	}
	return PointId{
		owner_id: st.owner_id
		idx:      u32(idx)
		valid:    true
	}
}

// fail_next schedules failure on the next hit to point (auto-registering point if absent).
pub fn (mut fi FaultInjector) fail_next(point string, failure Failure) ! {
	if fi.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault injector')
	}
	mut st := fi.state
	st.mtx.lock()
	defer {
		st.mtx.unlock()
	}
	add_rule_atomic(mut st.points, mut st.rules, st.cfg.max_points, st.cfg.max_rules, point,
		FaultRule{
			kind:    .once_next
			failure: failure
		})!
}

// fail_after schedules failure for trigger_count hits after skip_hits initial hits.
pub fn (mut fi FaultInjector) fail_after(point string, skip_hits u64, trigger_count u64, failure Failure) ! {
	if fi.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault injector')
	}
	if trigger_count < 1 {
		return errors.new_literal(err_invalid_rule, .invalid_input, 'trigger_count must be >= 1')
	}
	mut st := fi.state
	st.mtx.lock()
	defer {
		st.mtx.unlock()
	}
	add_rule_atomic(mut st.points, mut st.rules, st.cfg.max_points, st.cfg.max_rules, point,
		FaultRule{
			kind:          .after_n_hits
			skip_hits:     skip_hits
			trigger_count: trigger_count
			failure:       failure
		})!
}

// fail_every schedules failure whenever hit % period == offset, bounded by cap.
pub fn (mut fi FaultInjector) fail_every(point string, period u64, offset u64, cap TriggerCap, failure Failure) ! {
	if fi.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault injector')
	}
	if period < 1 || offset >= period {
		return errors.new_literal(err_invalid_rule, .invalid_input, 'invalid period or offset')
	}
	cap.validate()!
	mut st := fi.state
	st.mtx.lock()
	defer {
		st.mtx.unlock()
	}
	add_rule_atomic(mut st.points, mut st.rules, st.cfg.max_points, st.cfg.max_rules, point,
		FaultRule{
			kind:    .every_n_hits
			period:  period
			offset:  offset
			cap:     cap
			failure: failure
		})!
}

// fail_probabilistic schedules failure with prob_permille/1000 probability, bounded by cap.
pub fn (mut fi FaultInjector) fail_probabilistic(point string, prob_permille u16, cap TriggerCap, failure Failure) ! {
	if fi.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault injector')
	}
	if prob_permille < 1 || prob_permille > 1000 {
		return errors.new_literal(err_invalid_rule, .invalid_input, 'prob_permille must be in 1..1000')
	}
	cap.validate()!
	mut st := fi.state
	st.mtx.lock()
	defer {
		st.mtx.unlock()
	}
	add_rule_atomic(mut st.points, mut st.rules, st.cfg.max_points, st.cfg.max_rules, point,
		FaultRule{
			kind:          .probabilistic
			prob_permille: prob_permille
			cap:           cap
			failure:       failure
		})!
}

// fail_always schedules failure on every hit to point, bounded by cap.
pub fn (mut fi FaultInjector) fail_always(point string, cap TriggerCap, failure Failure) ! {
	if fi.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault injector')
	}
	cap.validate()!
	mut st := fi.state
	st.mtx.lock()
	defer {
		st.mtx.unlock()
	}
	add_rule_atomic(mut st.points, mut st.rules, st.cfg.max_points, st.cfg.max_rules, point,
		FaultRule{
			kind:    .always
			cap:     cap
			failure: failure
		})!
}

// clear_rules removes all rules attached to point.
pub fn (mut fi FaultInjector) clear_rules(point string) ! {
	if fi.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault injector')
	}
	pname := new_point_name(point)!
	mut st := fi.state
	st.mtx.lock()
	defer {
		st.mtx.unlock()
	}
	pidx := find_point_idx(st.points, pname)
	if pidx < 0 {
		return errors.new_literal(err_unknown_point, .not_found, 'unknown fault point')
	}
	mut write_idx := 0
	for i in 0 .. st.rules.len {
		if st.rules[i].point_idx != pidx {
			st.rules[write_idx] = st.rules[i]
			write_idx++
		}
	}
	st.rules.trim(write_idx)
}

fn rule_cap_exhausted(r FaultRule) bool {
	return r.cap.k == .finite && r.fired_count >= r.cap.max
}

fn eval_rule_locked(mut st InjectorState, idx int, hit u64) !bool {
	r := st.rules[idx]
	match r.kind {
		.unset {
			return false
		}
		.always {
			return !rule_cap_exhausted(r)
		}
		.once_next {
			return r.fired_count == 0
		}
		.after_n_hits {
			return hit >= r.skip_hits && (hit - r.skip_hits) < r.trigger_count
		}
		.every_n_hits {
			if rule_cap_exhausted(r) {
				return false
			}
			return hit % r.period == r.offset
		}
		.probabilistic {
			if rule_cap_exhausted(r) {
				return false
			}
			draw := st.rng.next_u64_bounded(1000)!
			return draw < u64(r.prob_permille)
		}
	}
}

fn eval_point_locked(mut st InjectorState, pidx int, ts u64) !(Failure, bool) {
	hit := st.points[pidx].hits
	st.points[pidx].hits++

	mut injected := false
	mut matched_idx := -1
	mut matched_failure := Failure{}
	for i in 0 .. st.rules.len {
		if st.rules[i].point_idx != pidx || !st.rules[i].active {
			continue
		}
		if eval_rule_locked(mut st, i, hit)! {
			st.rules[i].fired_count++
			injected = true
			matched_idx = i
			matched_failure = st.rules[i].failure
			break
		}
	}

	seq := st.next_seq
	st.next_seq++
	st.total_checks++
	if injected {
		st.total_injected++
	}
	if st.trace.len < st.cfg.max_trace {
		st.trace << TraceEntry{
			seq:          seq
			timestamp_ns: ts
			point:        st.points[pidx].name
			hit_index:    hit
			injected:     injected
			rule_index:   matched_idx
			failure:      matched_failure
		}
	} else {
		st.trace_dropped++
	}
	return matched_failure, injected
}

// check evaluates fault rules for point and records a trace entry.
pub fn (mut fi FaultInjector) check(point string) !(Failure, bool) {
	if fi.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault injector')
	}
	pname := new_point_name(point)!
	mut st := fi.state
	clk := st.cfg.clock
	ts := clk.now_ns()
	st.mtx.lock()
	defer {
		st.mtx.unlock()
	}
	pidx := find_point_idx(st.points, pname)
	if pidx < 0 {
		if st.cfg.unknown_point_policy == .reject_unknown {
			return errors.new_literal(err_unknown_point, .not_found, 'unknown fault point')
		}
		seq := st.next_seq
		st.next_seq++
		st.total_checks++
		st.unknown_hits++
		if st.trace.len < st.cfg.max_trace {
			st.trace << TraceEntry{
				seq:          seq
				timestamp_ns: ts
				point:        pname
				hit_index:    0
				injected:     false
				rule_index:   -1
				failure:      Failure{}
			}
		} else {
			st.trace_dropped++
		}
		return Failure{}, false
	}
	return eval_point_locked(mut st, pidx, ts)
}

// check_id evaluates fault rules for an owner-bound PointId.
pub fn (mut fi FaultInjector) check_id(id PointId) !(Failure, bool) {
	if fi.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault injector')
	}
	if !id.is_valid() {
		return errors.new_literal(err_invalid_point, .invalid_input, 'invalid point id')
	}
	mut st := fi.state
	clk := st.cfg.clock
	ts := clk.now_ns()
	st.mtx.lock()
	defer {
		st.mtx.unlock()
	}
	idx := int(id.idx)
	if id.owner_id != st.owner_id || idx < 0 || idx >= st.points.len {
		return errors.new_literal(err_invalid_point, .invalid_input, 'foreign or out-of-range point id')
	}
	return eval_point_locked(mut st, idx, ts)
}

// reset rewinds hit counters, rule fire counts, trace, and RNG back to the initial seed.
pub fn (mut fi FaultInjector) reset() ! {
	if fi.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault injector')
	}
	mut st := fi.state
	st.mtx.lock()
	defer {
		st.mtx.unlock()
	}
	st.rng = st.cfg.seed.rng()!
	for i in 0 .. st.points.len {
		st.points[i].hits = 0
	}
	for i in 0 .. st.rules.len {
		st.rules[i].fired_count = 0
	}
	st.trace.trim(0)
	st.total_checks = 0
	st.total_injected = 0
	st.unknown_hits = 0
	st.trace_dropped = 0
	st.next_seq = 1
}

// report returns a snapshot of counters and registered points/rules.
pub fn (fi &FaultInjector) report() !FaultReport {
	if fi.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault injector')
	}
	mut st := fi.state
	st.mtx.lock()
	defer {
		st.mtx.unlock()
	}
	return FaultReport{
		seed:           st.cfg.seed
		total_checks:   st.total_checks
		total_injected: st.total_injected
		unknown_hits:   st.unknown_hits
		trace_recorded: st.trace.len
		trace_dropped:  st.trace_dropped
		point_count:    st.points.len
		rule_count:     st.rules.len
	}
}

// copy_trace_into copies recorded TraceEntry items into dst and returns the count copied.
pub fn (fi &FaultInjector) copy_trace_into(mut dst []TraceEntry) !int {
	if fi.state == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized fault injector')
	}
	mut st := fi.state
	st.mtx.lock()
	defer {
		st.mtx.unlock()
	}
	n := st.trace.len
	if dst.len < n {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination buffer too small for trace')
	}
	for i in 0 .. n {
		dst[i] = st.trace[i]
	}
	return n
}

// destroy releases fi's heap storage and mutex idempotently after workers join.
pub fn (mut fi FaultInjector) destroy() {
	if fi.state == unsafe { nil } {
		return
	}
	mut st := fi.state
	fi.state = unsafe { nil }
	if st.mtx != unsafe { nil } {
		st.mtx.destroy()
		unsafe { free(st.mtx) }
		st.mtx = unsafe { nil }
	}
	unsafe {
		st.points.free()
		st.rules.free()
		st.trace.free()
		free(st)
	}
}
