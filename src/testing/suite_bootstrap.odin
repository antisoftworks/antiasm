// The tests of the bootstrap: the runner, the command line, the toolchain pin
// and the first fixture.
package testing

import "core:fmt"
import "core:os"
import "core:strings"

import "../process"
import "../toolchain"

FIXTURE_RETURN_CONSTANT :: "tests/fixtures/x64/return-constant.hex"

add_bootstrap_tests :: proc(suite: ^Suite) {
	add(suite, "runner.filter-and-summary", test_runner_filter)
	add(suite, "runner.failure-exit-code", test_runner_failure)
	add(suite, "runner.memory-errors-fail", test_runner_memory)
	add(suite, "runner.no-match", test_runner_no_match)
	add(suite, "runner.finds-root", test_runner_root)
	add(suite, "runner.failing-suite", test_failing_suite)

	add(suite, "cli.no-own-path", test_cli_no_own_path)
	add(suite, "cli.version", test_cli_version)
	add(suite, "cli.usage", test_cli_usage)
	add(suite, "cli.test-filter", test_cli_filter)
	add(suite, "cli.test-list", test_cli_list)
	add(suite, "cli.test-failure", test_cli_failure)

	add(suite, "toolchain.pin", test_toolchain_pin)

	add(suite, "fixture.parse-hex", test_parse_hex)
	add(suite, "fixture.x64.return-constant", test_return_constant)
	add(suite, "fixture.native.refused", test_native_refused)
}

// No code to call, and more of it than any address space holds.
@(private = "file")
test_native_refused :: proc(t: ^T) {
	_, called := call_returning_u32({})
	expect(t, !called, "no code was called")
	code: [1]byte
	_, called = call_returning_u32((cast([^]byte)&code)[:1 << 62])
	expect(t, !called, "4 EiB of code were called")
}

// The runner, run on a suite of its own.

@(private = "file")
sample_passes :: proc(t: ^T) {}
@(private = "file")
sample_fails :: proc(t: ^T) { fail(t, "first line %d\nsecond line", 1) }
@(private = "file")
sample_skips :: proc(t: ^T) { skip(t, "not here") }
@(private = "file")
leaked: rawptr
@(private = "file")
sample_leaks :: proc(t: ^T) { leaked = new(u64) }
@(private = "file")
sample_bad_free :: proc(t: ^T) {
	local: u64
	free(&local)
}

@(private = "file")
run_sample :: proc(t: ^T, tests: []Test, filter: string) -> (code: int, output: string) {
	suite: Suite
	suite.tests.allocator = context.temp_allocator
	for test in tests { add(&suite, test.name, test.run) }
	b := strings.builder_make(context.temp_allocator)
	code = run(suite, filter, T{root = t.root}, strings.to_writer(&b))
	return code, strings.to_string(b)
}

has :: proc(t: ^T, output: string, parts: ..string) {
	for part in parts {
		expect(t, strings.contains(output, part), "output lacks %q:\n%s", part, output)
	}
}

@(private = "file")
test_runner_filter :: proc(t: ^T) {
	code, output := run_sample(t, {{"a.one", sample_passes}, {"a.skip", sample_skips}, {"b.two", sample_fails}}, "a.")
	expect(t, code == EXIT_OK, "exit code %d", code)
	has(t, output, "pass  a.one (", "skip  a.skip: not here", "2 tests: 1 passed, 0 failed, 1 skipped")
	expect(t, !strings.contains(output, "b.two"), "a test outside the filter ran:\n%s", output)
}

@(private = "file")
test_runner_failure :: proc(t: ^T) {
	code, output := run_sample(t, {{"a.one", sample_passes}, {"b.two", sample_fails}}, "")
	expect(t, code == EXIT_FAILED, "exit code %d", code)
	has(t, output, "FAIL  b.two (", "): first line 1\n      second line\n", "2 tests: 1 passed, 1 failed, 0 skipped")
}

@(private = "file")
test_runner_memory :: proc(t: ^T) {
	code, output := run_sample(t, {{"leak", sample_leaks}}, "")
	free(leaked) // the sample's allocation came from this test's allocator
	expect(t, code == EXIT_FAILED, "a leak passed: %d", code)
	has(t, output, "leak of 8 bytes", "suite_bootstrap.odin")

	code, output = run_sample(t, {{"bad", sample_bad_free}}, "")
	expect(t, code == EXIT_FAILED, "a bad free passed: %d", code)
	has(t, output, "bad free at")
}

@(private = "file")
test_runner_no_match :: proc(t: ^T) {
	code, output := run_sample(t, {{"a.one", sample_passes}}, "zzz")
	expect(t, code == EXIT_USAGE, "exit code %d", code)
	has(t, output, `no test matches "zzz"`)
}

@(private = "file")
test_runner_root :: proc(t: ^T) {
	below, _ := os.join_path({t.root, "src", "testing"}, context.temp_allocator)
	root, ok := toolchain.find_root(below, context.temp_allocator)
	expect(t, ok && root == t.root, "from %s the root is %q, not %q", below, root, t.root)
	// Longer than any path Windows makes whole: no root, and no error past it.
	too_long := strings.repeat("a", 40_000, context.temp_allocator)
	_, absolute_err := os.get_absolute_path(too_long, context.temp_allocator)
	expect(t, absolute_err != nil, "Windows makes a path of 40000 letters whole: the test does not reach the error")
	root, ok = toolchain.find_root(too_long, context.temp_allocator)
	expect(t, !ok, "a path of 40000 letters has the root %q", root)
	// A device's path is all volume, with no parent: no root.
	when ODIN_OS == .Windows {
		root, ok = toolchain.find_root(`\\.\aasm-no-such-device`, context.temp_allocator)
		expect(t, !ok, "a device has the root %q", root)
	}
}

// The runner's failure reporting, proven from outside: the suite that fails on
// purpose runs in a child aasm, in a repository whose "build" is a file, and
// its report and exit code are read.
@(private = "file")
test_failing_suite :: proc(t: ^T) {
	if ODIN_OS != .Windows || ODIN_ARCH != .amd64 {
		skip(t, "the failing suite makes Windows x64 calls")
		return
	}
	root, made := small_root(t, "failing-suite", {"build", "a file where the build folder goes"})
	if !made { return }
	result := aasm(t, "test", "--failing-suite", "--root", root)
	expect(t, result.code == EXIT_FAILED, "exit code %d, not %d", result.code, EXIT_FAILED)

	output, _ := strings.replace_all(result.output, "\r\n", "\n", context.temp_allocator)
	lines := strings.split_lines(strings.trim_right_space(output), context.temp_allocator)
	if !expect(t, len(lines) == 6, "the report has %d lines, not 6:\n%s", len(lines), output) { return }
	line_is(t, lines[0], "FAIL  failing.two-failures (", " ms): the first failure")
	line_is(t, lines[1], "      its second line", "")
	line_is(t, lines[2], "      the second failure", "")
	line_is(t, lines[3], "FAIL  failing.build-folder (", fmt.tprintf(" ms): cannot make %s: Exist", path_of(root, "build", "never")))
	line_is(t, lines[4], "FAIL  failing.no-dynamic-code (", " ms): the fixture could not be loaded")
	line_is(t, lines[5], "3 tests: 0 passed, 3 failed, 0 skipped", "")
}

@(private = "file")
line_is :: proc(t: ^T, line, start, end: string) {
	expect(t, strings.has_prefix(line, start) && strings.has_suffix(line, end), "the line %q does not start with %q and end with %q", line, start, end)
}

// With no memory for this program's path, `aasm test` says so and runs nothing.
@(private = "file")
test_cli_no_own_path :: proc(t: ^T) {
	if !needs_processes(t) { return }
	failing := Failing_Allocator{backing = context.temp_allocator}
	out := strings.builder_make(context.temp_allocator)
	errors := strings.builder_make(context.temp_allocator)
	code := command({"--root", t.root}, t.pin, t.version, strings.to_writer(&out), strings.to_writer(&errors), failing_allocator(&failing))
	expect(t, code == EXIT_USAGE && strings.to_string(out) == "" && strings.has_prefix(strings.to_string(errors), "aasm: cannot find this program: "), "exit %d: %q %q", code, strings.to_string(out), strings.to_string(errors))
}

// The command line, run as a person runs it.

aasm :: proc(t: ^T, args: ..string) -> process.Result {
	return aasm_in(t, "", ..args)
}

// The same, run in directory.
aasm_in :: proc(t: ^T, directory: string, args: ..string) -> process.Result {
	command := make([dynamic]string, context.temp_allocator)
	append(&command, t.exe)
	append(&command, ..args)
	result, ok := process.run(command[:], 30_000, context.temp_allocator, directory)
	expect(t, ok, "could not start %s", t.exe)
	expect(t, !result.timed_out, "aasm ran past 30 s")
	return result
}

exits :: proc(t: ^T, result: process.Result, code: int, parts: ..string) {
	expect(t, result.code == code, "exit code: expected %d, got %d\n%s", code, result.code, result.output)
	has(t, result.output, ..parts)
}

needs_processes :: proc(t: ^T) -> bool {
	if ODIN_OS != .Windows {
		skip(t, "running programs comes with this target's qualification")
		return false
	}
	return true
}

@(private = "file")
test_cli_version :: proc(t: ^T) {
	if !needs_processes(t) { return }
	short := t.pin.commit[:7]
	pin := strings.concatenate({"toolchain: Odin ", t.pin.tag, " (", short, ")"}, context.temp_allocator)
	first := strings.concatenate({"aasm ", t.version}, context.temp_allocator)
	exits(t, aasm(t, "version"), EXIT_OK, first, pin)
	exits(t, aasm(t, "--version"), EXIT_OK, first, pin)
}

@(private = "file")
test_cli_usage :: proc(t: ^T) {
	if !needs_processes(t) { return }
	for word in ([]string{"help", "--help", "-h"}) { exits(t, aasm(t, word), EXIT_OK, "aasm test [FILTER]", "aasm version") }
	exits(t, aasm(t), EXIT_USAGE, "aasm test [FILTER]")
	exits(t, aasm(t, "frobnicate"), EXIT_USAGE, `unknown command "frobnicate"`)
	exits(t, aasm(t, "cover", "--bogus"), EXIT_USAGE, `unknown option "--bogus" (aasm help)`)
	exits(t, aasm(t, "test", "--root"), EXIT_USAGE, "--root needs a folder")
	exits(t, aasm(t, "test", "--bogus"), EXIT_USAGE, `unknown option "--bogus"`)
	exits(t, aasm(t, "test", "one", "two"), EXIT_USAGE, "one filter")

	elsewhere, err := os.make_directory_temp("", "aasm-test-*", context.temp_allocator)
	if !expect(t, err == nil, "no temporary folder: %v", err) { return }
	defer os.remove_all(elsewhere)
	exits(t, aasm(t, "test", "--root", elsewhere), EXIT_USAGE, "no toolchain.lock")
}

@(private = "file")
test_cli_filter :: proc(t: ^T) {
	if !needs_processes(t) { return }
	result := aasm(t, "test", "fixture.parse", "--root", t.root)
	exits(t, result, EXIT_OK, "pass  fixture.parse-hex (", "1 tests: 1 passed")
	exits(t, aasm(t, "test", "no-such-test", "--root", t.root), EXIT_USAGE, `no test matches "no-such-test"`)

	// With no --root, the repository is found from the folder it runs in, upwards.
	below, _ := os.join_path({t.root, "src", "testing"}, context.temp_allocator)
	exits(t, aasm_in(t, below, "test", "fixture.parse"), EXIT_OK, "1 tests: 1 passed")
}

@(private = "file")
test_cli_list :: proc(t: ^T) {
	if !needs_processes(t) { return }
	result := aasm(t, "test", "fixture.", "--list", "--root", t.root)
	exits(t, result, EXIT_OK, "fixture.parse-hex", "fixture.x64.return-constant")
	expect(t, !strings.contains(result.output, "pass") && !strings.contains(result.output, "cli."), "--list ran or listed too much:\n%s", result.output)
	exits(t, aasm(t, "test", "no-such-test", "--list", "--root", t.root), EXIT_USAGE, `no test matches "no-such-test"`)
}

// A broken fixture fails the run: a tree of its own whose fixture returns 41.
@(private = "file")
test_cli_failure :: proc(t: ^T) {
	if !needs_processes(t) { return }
	if ODIN_ARCH != .amd64 {
		skip(t, "the fixture is x64 code")
		return
	}
	temp, temp_err := os.make_directory_temp("", "aasm-test-*", context.temp_allocator)
	if !expect(t, temp_err == nil, "no temporary folder: %v", temp_err) { return }
	defer os.remove_all(temp)

	folder, _ := os.join_path({temp, "tests", "fixtures", "x64"}, context.temp_allocator)
	os.make_directory_all(folder)
	lock, _ := os.join_path({t.root, "toolchain.lock"}, context.temp_allocator)
	lock_copy, _ := os.join_path({temp, "toolchain.lock"}, context.temp_allocator)
	os.copy_file(lock_copy, lock)
	fixture, _ := os.join_path({temp, FIXTURE_RETURN_CONSTANT}, context.temp_allocator)
	if !expect(t, os.write_entire_file(fixture, "B8 29 00 00 00 C3\n") == nil, "cannot write %s", fixture) { return }

	exits(t, aasm(t, "test", "fixture.x64", "--root", temp), EXIT_FAILED, "FAIL  fixture.x64.return-constant", "returned 41, not 42")
}

// The compiler that built this aasm is the one toolchain.lock names.
@(private = "file")
test_toolchain_pin :: proc(t: ^T) {
	expect(t, strings.has_prefix(ODIN_VERSION, t.pin.tag), "built with Odin %s, the lock has %s", ODIN_VERSION, t.pin.tag)
	hash := ODIN_VERSION_HASH
	expect(t, len(hash) >= 7 && strings.has_prefix(t.pin.commit, hash), "built with commit %q, the lock has %s", hash, t.pin.commit)

	path, _ := os.join_path({t.root, "toolchain.lock"}, context.temp_allocator)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if !expect(t, err == nil, "cannot read %s: %v", path, err) { return }
	pin, ok := toolchain.parse_pin(data, context.temp_allocator)
	expect(t, ok && pin.commit == t.pin.commit, "aasm was built for %s; the lock now has %s (build it again)", t.pin.commit, pin.commit)
}

@(private = "file")
test_parse_hex :: proc(t: ^T) {
	bytes, _, ok := parse_hex("# a comment\nB8 2a 00 00 00  # mov eax, 42\n\n\tC3\r\n", context.temp_allocator)
	expect(t, ok && string(bytes) == "\xB8\x2A\x00\x00\x00\xC3", "parsed %v (ok %v)", bytes, ok)

	for bad in ([]string{"C3\nG0", "C3\nC", "C3\n0C3", "C3\n+1", "C3\n_1"}) {
		_, line, parsed := parse_hex(bad, context.temp_allocator)
		expect(t, !parsed && line == 2, "%q: ok %v, line %d", bad, parsed, line)
	}
	_, _, empty := parse_hex("# nothing here\n", context.temp_allocator)
	expect(t, !empty, "a fixture with no bytes parsed")
}

// The first fixture: x64 code that returns a constant to its caller.
@(private = "file")
test_return_constant :: proc(t: ^T) {
	if ODIN_OS != .Windows || ODIN_ARCH != .amd64 {
		skip(t, "the fixture is Windows x64 code")
		return
	}
	path, _ := os.join_path({t.root, FIXTURE_RETURN_CONSTANT}, context.temp_allocator)
	text, err := os.read_entire_file(path, context.temp_allocator)
	if !expect(t, err == nil, "cannot read %s: %v", path, err) { return }
	code, line, ok := parse_hex(string(text), context.temp_allocator)
	if !expect(t, ok, "%s: bad bytes at line %d", path, line) { return }
	value, called := call_returning_u32(code)
	if !expect(t, called, "the fixture could not be loaded") { return }
	expect(t, value == 42, "returned %d, not 42", value)
}
