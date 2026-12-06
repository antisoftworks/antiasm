// AntiASM's own test runner (DECISIONS.md D5): tests are registered in a
// Suite and run by `aasm test [filter]`. Every test runs under a tracking
// allocator, so a leak or a bad free fails it.
package testing

import "base:runtime"
import "core:fmt"
import "core:io"
import "core:mem"
import "core:strings"
import "core:time"

import "../toolchain"

// The exit codes of `aasm test`.
EXIT_OK :: 0
EXIT_FAILED :: 1
EXIT_USAGE :: 2

// What one test sees.
T :: struct {
	name:     string, // the test's own name, for a procedure that serves several
	root:     string, // the repository's root
	exe:      string, // the running aasm, for tests that run it
	version:  string, // its version
	pin:      toolchain.Pin, // the toolchain aasm was built for
	skipped:  string,
	failures: [dynamic]string,
}

Test :: struct {
	name: string,
	run:  proc(t: ^T),
}

Suite :: struct {
	tests: [dynamic]Test,
}

add :: proc(suite: ^Suite, name: string, run: proc(t: ^T)) {
	append(&suite.tests, Test{name, run})
}

destroy :: proc(suite: ^Suite) {
	delete(suite.tests)
}

fail :: proc(t: ^T, format: string, args: ..any) {
	// The default allocator: a failure outlives the test's tracked one.
	append(&t.failures, fmt.aprintf(format, ..args, allocator = t.failures.allocator))
}

expect :: proc(t: ^T, ok: bool, format: string, args: ..any) -> bool {
	if !ok { fail(t, format, ..args) }
	return ok
}

skip :: proc(t: ^T, reason: string) {
	t.skipped = reason
}

matches :: proc(name, filter: string) -> bool {
	return filter == "" || strings.contains(name, filter)
}

// Runs the tests whose names contain filter, writing one line per test (a
// failure's further lines are indented below it) and a total. Returns the exit
// code: EXIT_USAGE when no test matches.
run :: proc(suite: Suite, filter: string, base: T, out: io.Writer) -> int {
	ran, failed, skipped: int
	for test in suite.tests {
		if !matches(test.name, filter) { continue }
		ran += 1

		t := base
		t.name = test.name
		t.skipped = ""
		t.failures = make([dynamic]string, context.allocator)
		defer {
			for f in t.failures { delete(f, t.failures.allocator) }
			delete(t.failures)
		}

		start := time.tick_now()
		run_tracked(test, &t)
		ms := int(time.duration_milliseconds(time.tick_since(start)))

		switch {
		case len(t.failures) > 0:
			failed += 1
			first, _, rest := strings.partition(strings.trim_right_space(t.failures[0]), "\n")
			fmt.wprintfln(out, "FAIL  %s (%d ms): %s", test.name, ms, first)
			write_indented(out, rest)
			for more in t.failures[1:] { write_indented(out, more) }
		case t.skipped != "":
			skipped += 1
			fmt.wprintfln(out, "skip  %s: %s", test.name, t.skipped)
		case:
			fmt.wprintfln(out, "pass  %s (%d ms)", test.name, ms)
		}
	}

	if ran == 0 {
		fmt.wprintfln(out, "no test matches %q", filter)
		return EXIT_USAGE
	}
	fmt.wprintfln(out, "%d tests: %d passed, %d failed, %d skipped", ran, ran - failed - skipped, failed, skipped)
	return EXIT_FAILED if failed > 0 else EXIT_OK
}

@(private)
write_indented :: proc(out: io.Writer, text: string) {
	rest := strings.trim_right_space(text)
	for line in strings.split_lines_iterator(&rest) {
		fmt.wprintfln(out, "      %s", line)
	}
}

// One test under its own tracking allocator.
@(private)
run_tracked :: proc(test: Test, t: ^T) {
	backing := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, backing)
	defer mem.tracking_allocator_destroy(&track)
	// Record a bad free and report it, in place of the default panic.
	track.bad_free_callback = mem.tracking_allocator_bad_free_callback_add_to_array

	{
		context.allocator = mem.tracking_allocator(&track)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		test.run(t)
	}

	for _, leak in track.allocation_map {
		fail(t, "leak of %d bytes allocated at %v", leak.size, leak.location)
	}
	for bad in track.bad_free_array {
		fail(t, "bad free at %v", bad.location)
	}
}
