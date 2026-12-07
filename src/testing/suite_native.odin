// The M2 slice end to end (semantics.md G-3): programs built with `aasm build`,
// run by Windows, and compared with the interpreter on the same file. The
// expected values are worked out here from the numbers, so that a mistake the
// interpreter and the lowering shared would show too.
package testing

import "core:fmt"
import "core:os"
import "core:strings"

import "../engine"
import "../ir/interp"
import "../process"
import "../syntax"

add_native_tests :: proc(suite: ^Suite) {
	add(suite, "native.slice.constant-return", test_native_constant_return)
	add(suite, "native.slice.add-boundaries", test_native_add_boundaries)
	add(suite, "native.slice.invalid-inputs", test_native_invalid_inputs)
}

// 0, 1, the signed limits as bits, and the unsigned maximum with the one
// below it: their sums reach, miss and pass the maximum.
@(private = "file")
BOUNDARIES := [?]u32{0, 1, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFE, 0xFFFF_FFFF}

// The exit code of a program stopped on a .trap check's UD2
// (docs/targets/win64.md, STATUS_ILLEGAL_INSTRUCTION).
@(private = "file")
TRAPPED :: u32(0xC000_001D)

@(private = "file")
native_folder :: proc(t: ^T) -> (folder: string, ok: bool) {
	if ODIN_OS != .Windows || ODIN_ARCH != .amd64 {
		skip(t, "the slice builds Windows x64 programs")
		return
	}
	made, err := os.make_directory_temp("", "aasm-native-*", context.temp_allocator)
	if !expect(t, err == nil, "no temporary folder: %v", err) { return }
	return made, true
}

// Writes source as slice.aasm in folder, builds it with `aasm build`, and
// gives what the interpreter does with its #entry function and the exit code
// Windows gives for the program.
@(private = "file")
both :: proc(t: ^T, folder, what, source: string) -> (outcome: interp.Outcome, exit: u32, ok: bool) {
	path := path_of(folder, "slice.aasm")
	exe := path_of(folder, "slice.exe")
	// A program left by the case before must not answer for this one.
	os.remove(exe)
	if !expect(t, os.write_entire_file(path, source) == nil, "%s: cannot write the source", what) { return }

	checked := engine.check(path, "slice.aasm", context.temp_allocator)
	if !expect(t, len(checked.diagnostics) == 0, "%s:\n%s", what, rendered("slice.aasm", source, checked.diagnostics)) { return }
	entry := -1
	for f, i in checked.module.functions {
		if f.entry { entry = i }
	}
	if !expect(t, entry >= 0, "%s has no #entry function", what) { return }
	outcome = interp.run(checked.module, entry, nil, allocator = context.temp_allocator)

	built := aasm_in(t, folder, "build", "slice.aasm", "-o", "slice.exe")
	if !expect(t, built.code == syntax.EXIT_OK, "%s: aasm build exits %d:\n%s", what, built.code, built.output) { return }
	result, started := process.run({exe}, 30_000, context.temp_allocator)
	if !expect(t, started && !result.timed_out, "%s: the program started %v, timed out %v", what, started, result.timed_out) { return }
	return outcome, u32(result.code), true
}

// The interpreter returns want and so does the program, as its exit code.
@(private = "file")
same_result :: proc(t: ^T, what: string, outcome: interp.Outcome, exit, want: u32) {
	results, ok := outcome.(interp.Results)
	if !expect(t, ok && len(results.values) == 1, "%s: the interpreter gives %v, want 0x%X", what, outcome, want) { return }
	expect(t, results.values[0] == u64(want) && exit == want, "%s: the interpreter gives 0x%X, the program exits 0x%X, want 0x%X", what, results.values[0], exit, want)
}

@(private = "file")
test_native_constant_return :: proc(t: ^T) {
	folder, ok := native_folder(t)
	if !ok { return }
	defer os.remove_all(folder)

	// 259 is what Windows says of a program still running, and 0xC000001D what
	// it says of one stopped on a trap: returned, each is only a number.
	extra := [?]u32{42, 259, TRAPPED}
	for values in ([?][]u32{BOUNDARIES[:], extra[:]}) {
		for value in values {
			source := fmt.tprintf("module slice\n\nmain :: fn() -> (code: u32)\n\t#entry\n\t{{\n\tmov code, 0x%X\n\tret\n}}\n", value)
			what := fmt.tprintf("return 0x%X", value)
			outcome, exit := both(t, folder, what, source) or_continue
			same_result(t, what, outcome, exit, value)
		}
	}
}

// add(a, b) over every pair of boundary values: .wrap gives the sum mod 2^32,
// .trap gives it when it fits, and otherwise the interpreter traps with kind
// overflow in add and the program stops on its UD2.
@(private = "file")
test_native_add_boundaries :: proc(t: ^T) {
	folder, ok := native_folder(t)
	if !ok { return }
	defer os.remove_all(folder)

	for policy in ([?]string{"wrap", "trap"}) {
		for a in BOUNDARIES {
			for b in BOUNDARIES {
				source := fmt.tprintf("module slice\n\nadd :: fn(a: u32, b: u32) -> (r: u32) {{\n\tmov r, a\n\tadd.%s r, b\n\tret\n}}\n\nmain :: fn() -> (code: u32)\n\t#entry\n\t{{\n\tcall code, add(0x%X, 0x%X)\n\tret\n}}\n", policy, a, b)
				what := fmt.tprintf("add.%s(0x%X, 0x%X)", policy, a, b)
				outcome, exit := both(t, folder, what, source) or_continue
				sum := u64(a) + u64(b)
				if policy == "wrap" || sum <= u64(max(u32)) {
					same_result(t, what, outcome, exit, u32(sum))
					continue
				}
				// add is the first function, and its add the second instruction.
				trap, trapped := outcome.(interp.Trap)
				expect(t, trapped && trap.kind == .Overflow && trap.function == 0 && trap.instruction == 1, "%s: the interpreter gives %v, want an overflow in add", what, outcome)
				expect(t, exit == TRAPPED, "%s: the program exits 0x%X, want 0x%X", what, exit, TRAPPED)
			}
		}
	}
}

// One wrong program: what it is, and the diagnostic `aasm build` and `aasm
// run` give for it.
@(private = "file")
Invalid :: struct {
	what:   string,
	source: string,
	says:   string,
}

@(private = "file")
ADD :: "module slice\n\nadd :: fn(a: u32, b: u32) -> (r: u32) {\n\tmov r, a\n\tadd.wrap r, b\n\tret\n}\n"

@(private = "file")
MAIN :: "\nmain :: fn() -> (code: u32)\n\t#entry\n\t{\n"

@(private = "file")
INVALID := [?]Invalid {
	{"a value past the maximum", ADD + MAIN + "\tcall code, add(0x100000000, 1)\n\tret\n}\n", "slice.aasm:12:17: error E0504: 4294967296 does not fit u32"},
	{"a value below the minimum", ADD + MAIN + "\tcall code, add(1, -2147483649)\n\tret\n}\n", "slice.aasm:12:20: error E0504: -2147483649 does not fit u32"},
	{"an argument of another type", "module slice\n\nadd :: fn(a: u32, b: u64) -> (r: u32) {\n\tmov r, a\n\tadd.wrap r, b\n\tret\n}\n" + MAIN + "\tcall code, add(1, 2)\n\tret\n}\n", "slice.aasm:5:11: error E0501: add needs one type: r is u32, b is u64"},
	{"an argument missing", ADD + MAIN + "\tcall code, add(1)\n\tret\n}\n", "slice.aasm:12:2: error E0702: add takes 2 arguments, 1 given"},
	{"an unknown name", ADD + MAIN + "\tcall code, ad(1, 2)\n\tret\n}\n", "slice.aasm:12:13: error E0301: unknown name ad"},
	{"a result never written", ADD + MAIN + "\tret\n}\n", "slice.aasm:9:18: error E0701: result code is not written on every path to ret"},
	{"an entry that does not return a u32", "module slice\n\nmain :: fn() -> (code: u64)\n\t#entry\n\t{\n\tmov code, 1\n\tret\n}\n", "slice.aasm:3:1: error E0706: #entry function main must take no parameters and return one u32"},
	{"no entry", ADD, "error E0311: the program has no #entry function"},
}

// semantics.md ERR-6 for the slice: each wrong program gives its diagnostic,
// from `aasm build` and from `aasm run`, and no program is written.
@(private = "file")
test_native_invalid_inputs :: proc(t: ^T) {
	folder, ok := native_folder(t)
	if !ok { return }
	defer os.remove_all(folder)
	path := path_of(folder, "slice.aasm")

	for c in INVALID {
		if !expect(t, os.write_entire_file(path, c.source) == nil, "%s: cannot write the source", c.what) { return }
		built := aasm_in(t, folder, "build", "slice.aasm", "-o", "slice.exe")
		ran := aasm_in(t, folder, "run", "slice.aasm")
		for result, i in ([?]process.Result{built, ran}) {
			command := "build" if i == 0 else "run"
			expect(t, result.code == syntax.EXIT_ERRORS && strings.contains(result.output, c.says), "%s: aasm %s exits %d, want %d with %q:\n%s", c.what, command, result.code, syntax.EXIT_ERRORS, c.says, result.output)
		}
		expect(t, !os.exists(path_of(folder, "slice.exe")), "%s: a program was written", c.what)
	}
}
