// Tests of src/ir/interp, the interpreter, against docs/semantics.md: each
// rule AA-2.4 names, run on every integer type at its limits and the values
// next to them, with expected values worked out here from the bits, apart
// from the interpreter's own arithmetic; and the calls of v0 of the IR, the
// depth limit and a call it has no model of.
package testing

import "core:fmt"
import "core:strings"

import "../ir"
import "../ir/interp"
import "../syntax"

add_interp_tests :: proc(suite: ^Suite) {
	add(suite, "interp.val.width-held", test_interp_width_held)
	add(suite, "interp.val.literal-bits", test_interp_literal_bits)
	add(suite, "interp.int.add-wrap", test_interp_arithmetic)
	add(suite, "interp.int.sub-wrap", test_interp_arithmetic)
	add(suite, "interp.int.add-trap", test_interp_arithmetic)
	add(suite, "interp.int.sub-trap", test_interp_arithmetic)
	add(suite, "interp.call.results", test_interp_call_results)
	add(suite, "interp.call.unmodelled", test_interp_unmodelled)
	add(suite, "interp.err.stack-depth", test_interp_stack_depth)
	add(suite, "interp.m3-ops-unmodelled", test_interp_m3_ops)
}

// Until AA-3.9 runs them, a run that reaches an operation M3 added to the IR
// ends as unmodelled at that operation, with no callee: never a wrong
// result. The operations before it have run.
@(private = "file")
test_interp_m3_ops :: proc(t: ^T) {
	m, source, ok := checked(t, "ir", "flow.aasm")
	if !ok { return }
	for name in ([]string{"sign", "every_op", "spin"}) {
		f := function(m, name)
		outcome := interp.run(m, f, {1, 2, 3})
		defer interp.destroy(outcome)
		u, is_unmodelled := outcome.(interp.Unmodelled)
		if !expect(t, is_unmodelled, "%s: %v, want unmodelled", name, outcome) { continue }
		at := m.functions[f].body[u.instruction]
		expect(t, u.callee == -1 && u.function == f && at.op not_in bit_set[ir.Op]{.Mov, .Add, .Sub, .Call, .Ret}, "%s is unmodelled at %v", name, u)
		for ins in m.functions[f].body[:u.instruction] {
			expect(t, ins.op in bit_set[ir.Op]{.Mov, .Add, .Sub}, "%s ran %v before it", name, ins.op)
		}
		expect(t, source[u.span.start:u.span.end] == source[at.span.start:at.span.end], "%s: unmodelled at %q", name, source[u.span.start:u.span.end])
	}
}

// The module of a fixture, which must check with no diagnostic.
@(private = "file")
checked :: proc(t: ^T, folder, name: string) -> (module: ir.Module, source: string, ok: bool) {
	source = read_file(t, "tests", "fixtures", folder, name) or_return
	diagnostics: []syntax.Diagnostic
	module, diagnostics = ir.check(source, context.temp_allocator)
	ok = expect(t, len(diagnostics) == 0, "%s:\n%s", name, rendered(name, source, diagnostics))
	return
}

@(private = "file")
function :: proc(m: ir.Module, name: string) -> int {
	for f, i in m.functions {
		if f.name == name { return i }
	}
	return -1
}

// The outcome is exactly these results.
@(private = "file")
gives :: proc(t: ^T, what: string, outcome: interp.Outcome, want: ..u64) {
	results, ok := outcome.(interp.Results)
	if !expect(t, ok, "%s: %v, want the results %v", what, outcome, want) { return }
	expect(t, slice_equal(results.values, want), "%s gives %v, want %v", what, results.values, want)
}

@(private = "file")
slice_equal :: proc(a, b: []u64) -> bool {
	if len(a) != len(b) { return false }
	for v, i in a {
		if v != b[i] { return false }
	}
	return true
}

// VAL-1: a u8 add wraps at 8 bits, and the 8 bits are all a u8 register
// holds, through a call and back: 200 + 100 is 44, and 44 + 100 is 144.
@(private = "file")
test_interp_width_held :: proc(t: ^T) {
	m, _, ok := checked(t, "interp", "calls.aasm")
	if !ok { return }
	cases := [][2]u64{{200, 144}, {0, 200}, {156, 100}, {255, 199}}
	for c in cases {
		outcome := interp.run(m, function(m, "twice"), {c[0]})
		defer interp.destroy(outcome)
		gives(t, fmt.tprintf("twice(%d)", c[0]), outcome, c[1])
	}
	outcome := interp.run(m, function(m, "bump"), {200})
	defer interp.destroy(outcome)
	gives(t, "bump(200)", outcome, 44)
}

// VAL-4: a hexadecimal literal in a signed type is the bit pattern, a
// negative one is two's complement in its width, and a constant expression
// is exact.
@(private = "file")
test_interp_literal_bits :: proc(t: ^T) {
	m, _, ok := checked(t, "interp", "literal-bits.aasm")
	if !ok { return }
	outcome := interp.run(m, function(m, "literals"), {})
	defer interp.destroy(outcome)
	gives(t, "literals()", outcome, 0xFFFFFFFF, 0x80, 14, 0xFFFF, 0b1010, 0x7FFF)
}

// The values each type is run at: 0, 1, 2, the signed limits as bits and the
// values next to them, and the unsigned maximum and the one below it. As
// signed numbers these are 0, 1, 2, MAX-1, MAX, MIN, MIN+1, -2 and -1.
@(private = "file")
boundary_values :: proc(n: uint) -> [9]u64 {
	mask := ~u64(0) >> (64 - n)
	half := u64(1) << (n - 1)
	return {0, 1, 2, half - 2, half - 1, half, half + 1, mask - 1, mask}
}

// INT-1 and INT-2 for add or sub, .wrap or .trap, by the test's name: every
// pair of boundary values of every integer type. .wrap gives the result mod
// 2^N; .trap gives it when it fits and otherwise traps with kind overflow at
// that instruction, the destination as it was.
@(private = "file")
test_interp_arithmetic :: proc(t: ^T) {
	op := "add" if strings.contains(t.name, "add") else "sub"
	policy := "trap" if strings.has_suffix(t.name, "trap") else "wrap"
	for type in ir.Type {
		if !ir.is_integer(type) { continue }
		name := ir.TYPE_NAMES[type]
		source := fmt.tprintf("module arithmetic\n\nf :: fn(a: %s, b: %s) -> (r: %s) {{\n\tmov r, a\n\t%s.%s r, b\n\tret\n}}\n", name, name, name, op, policy)
		m, diagnostics := ir.check(source, context.temp_allocator)
		if !expect(t, len(diagnostics) == 0, "%s:\n%s", name, rendered("arithmetic.aasm", source, diagnostics)) { continue }
		n := ir.TYPE_BITS[type]
		mask := ~u64(0) >> (64 - n)
		top := u64(1) << (n - 1)
		values := boundary_values(n)
		for a in values {
			for b in values {
				wrapped := (a + b if op == "add" else a - b) & mask
				overflows: bool
				switch {
				case op == "add" && ir.is_signed(type):
					overflows = (a ~ wrapped) & (b ~ wrapped) & top != 0
				case op == "add":
					overflows = wrapped < a
				case ir.is_signed(type):
					overflows = (a ~ b) & (a ~ wrapped) & top != 0
				case:
					overflows = a < b
				}
				what := fmt.tprintf("%s.%s of %s 0x%X, 0x%X", op, policy, name, a, b)
				outcome := interp.run(m, 0, {a, b})
				defer interp.destroy(outcome)
				if policy == "wrap" || !overflows {
					gives(t, what, outcome, wrapped)
					continue
				}
				trap, trapped := outcome.(interp.Trap)
				if !expect(t, trapped, "%s: %v, want a trap", what, outcome) { continue }
				line := source[trap.span.start:trap.span.end]
				expect(t, trap.kind == .Overflow && trap.function == 0 && trap.instruction == 1, "%s traps %v at %d of function %d", what, trap.kind, trap.instruction, trap.function)
				expect(t, line == fmt.tprintf("%s.%s r, b", op, policy), "%s traps at %q", what, line)
				expect(t, slice_equal(trap.registers, {a, b, a}), "%s leaves the registers %v, want a, b and r unchanged", what, trap.registers)
			}
		}
	}
}

// Arguments go to the callee's parameters, its results to the call's
// destinations, and an entry function gives its result: the slice of
// tests/fixtures/ir run, answer and wide, whose call of pair gives 3 and -2.
@(private = "file")
test_interp_call_results :: proc(t: ^T) {
	m, _, ok := checked(t, "ir", "slice.aasm")
	if !ok { return }
	answer := interp.run(m, function(m, "answer"), {})
	defer interp.destroy(answer)
	gives(t, "answer()", answer, 42)
	pair := interp.run(m, function(m, "pair"), {1, 0xFFFFFFFE})
	defer interp.destroy(pair)
	gives(t, "pair(1, -2)", pair, 3, 0xFFFFFFFE)
	wide := interp.run(m, function(m, "wide"), {7, 0xFFFB})
	defer interp.destroy(wide)
	gives(t, "wide(7, 0xFFFB)", wide, 1, 9, 5)
}

// ERR-5: a call of a function written with ---, or a run of one, ends the
// run as unmodelled, naming the callee and the call, if there is one.
@(private = "file")
test_interp_unmodelled :: proc(t: ^T) {
	m, source, ok := checked(t, "interp", "calls.aasm")
	if !ok { return }
	reach := function(m, "reach")
	outcome := interp.run(m, reach, {0x1000})
	defer interp.destroy(outcome)
	u, is_unmodelled := outcome.(interp.Unmodelled)
	if !expect(t, is_unmodelled, "reach: %v, want unmodelled", outcome) { return }
	expect(t, u.callee == function(m, "outside") && u.function == reach && u.instruction == 0, "reach is unmodelled at %v", u)
	expect(t, source[u.span.start:u.span.end] == "call outside(p)", "unmodelled at %q", source[u.span.start:u.span.end])

	// Run directly, a function written with --- is unmodelled with no call.
	outside := function(m, "outside")
	direct := interp.run(m, outside, {0x1000})
	defer interp.destroy(direct)
	d, is_direct := direct.(interp.Unmodelled)
	if !expect(t, is_direct, "outside: %v, want unmodelled", direct) { return }
	expect(t, d.callee == outside && d.function == -1 && d.instruction == -1 && source[d.span.start:d.span.end] == "outside", "outside is unmodelled at %v", d)
}

// ERR-7: calls nest to 100,000 frames by default, and to the depth given;
// the call past it traps with kind stack.
@(private = "file")
test_interp_stack_depth :: proc(t: ^T) {
	m, _, ok := checked(t, "interp", "calls.aasm")
	if !ok { return }
	forever := function(m, "forever")
	for depth in ([]int{interp.MAX_DEPTH, 1, 50}) {
		outcome := interp.run(m, forever, {}, depth)
		defer interp.destroy(outcome)
		trap, trapped := outcome.(interp.Trap)
		if !expect(t, trapped, "depth %d: %v, want a trap", depth, outcome) { continue }
		expect(t, trap.kind == .Stack && trap.function == forever && trap.instruction == 0, "depth %d traps %v", depth, trap)
	}
	// twice calls bump: two frames. A limit of 2 lets the call run; a limit
	// of 1, or one below 1, which counts as 1, traps at it.
	twice := function(m, "twice")
	for depth in ([]int{1, 0, -5}) {
		outcome := interp.run(m, twice, {200}, depth)
		defer interp.destroy(outcome)
		trap, trapped := outcome.(interp.Trap)
		expect(t, trapped && trap.kind == .Stack && trap.function == twice && trap.instruction == 0, "twice at depth %d: %v, want a stack trap at its first call", depth, outcome)
	}
	fits := interp.run(m, twice, {200}, 2)
	defer interp.destroy(fits)
	gives(t, "twice(200) at depth 2", fits, 144)
	expect(t, interp.MAX_DEPTH == 100_000, "the default depth is %d", interp.MAX_DEPTH)
	expect(t, interp.TRAP_NAMES[.Stack] == "stack" && interp.TRAP_NAMES[.Overflow] == "overflow", "the kinds are spelled %v", interp.TRAP_NAMES)
}
