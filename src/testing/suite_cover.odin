// The tests of src/cover. Markers are read from sources written here; the
// report is made from a line table built here; the debugger runs
// tests/fixtures/cover/known, whose lines say whether they run; and the
// command runs as `aasm cover` runs it, on this repository and on small
// repositories made under build/cover-roots.
package testing

import "core:fmt"
import "core:slice"
import "core:os"
import "core:strings"

import "../cover"
import "../debug/pdb"
import "../process"
import "../toolchain"

add_cover_tests :: proc(suite: ^Suite) {
	add(suite, "cover.markers.line-and-block", test_markers_scope)
	add(suite, "cover.markers.alone", test_markers_alone)
	add(suite, "cover.markers.literals-and-comments", test_markers_literals)
	add(suite, "cover.markers.wrong", test_markers_wrong)
	add(suite, "cover.report.choose", test_report_choose)
	add(suite, "cover.report.collect", test_report_collect)
	add(suite, "cover.report.text", test_report_text)
	add(suite, "cover.report.json", test_report_json)
	add(suite, "cover.report.exit-status", test_report_exit_status)
	add(suite, "cover.trace.known-lines", test_trace_known)
	add(suite, "cover.trace.no-breakpoints", test_trace_no_breakpoints)
	add(suite, "cover.trace.crash-access", test_trace_crash_access)
	add(suite, "cover.trace.crash-trap", test_trace_crash_trap)
	add(suite, "cover.trace.time-limit", test_trace_time_limit)
	add(suite, "cover.trace.time-limit-busy", test_trace_time_limit_busy)
	add(suite, "cover.trace.cannot-start", test_trace_cannot_start)
	add(suite, "cover.trace.bad-breakpoint", test_trace_bad_breakpoint)
	add(suite, "cover.trace.faults", test_trace_faults)
	add(suite, "cover.command.arguments", test_command_arguments)
	add(suite, "cover.command.wrong-use", test_command_wrong_use)
	add(suite, "cover.command.wrong-marker", test_command_wrong_marker)
	add(suite, "cover.command.no-compiler", test_command_no_compiler)
	add(suite, "cover.command.build-folder", test_command_build_folder)
	add(suite, "cover.command.build-fails", test_command_build_fails)
	add(suite, "cover.command.nothing-counted", test_command_nothing_counted)
	add(suite, "cover.command.unreadable", test_command_unreadable)
	add(suite, "cover.command.this-repository", test_command_this_repository)
	add(suite, "toolchain.compiler.refused", test_compiler_refused)
	add(suite, "toolchain.build.refused", test_build_refused)
	add(suite, "toolchain.pin.refused", test_pin_refused)
	add(suite, "process.command-line", test_command_line)
	add(suite, "process.run.time-limit", test_run_time_limit)
	add(suite, "process.run.no-capture", test_run_no_capture)
	add(suite, "process.run.output-unread", test_run_output_unread)
}

// Markers.

@(private = "file")
exclusions_are :: proc(t: ^T, source: string, want: []cover.Exclusion) {
	got, problem := cover.scan_markers(source, context.temp_allocator)
	if !expect(t, problem.message == "", "%q: line %d: %s", source, problem.line, problem.message) { return }
	expect(t, slice.equal(got, want), "%q: excludes %v, not %v", source, got, want)
}

@(private = "file")
test_markers_scope :: proc(t: ^T) {
	exclusions_are(t, "a := 1\nb := 2 // cover: off (other platform)\nc := 3\n", {{2, 2}})
	block := "x :: proc() {\n\tif a { // cover: off (hardware fault)\n\t\tb()\n\t\t{\n\t\t}\n\t}\n\tc()\n}\n"
	exclusions_are(t, block, {{2, 6}})
	// A block that closes on its own line excludes only that line.
	exclusions_are(t, "if a { b() } // cover: off (allocation failure)\nc()\n", {{1, 1}})
	exclusions_are(t, "a()\n", {})
	got, _ := cover.scan_markers(block, context.temp_allocator)
	expect(t, cover.excluded(got, 2) && cover.excluded(got, 6) && !cover.excluded(got, 1) && !cover.excluded(got, 7), "lines 2 to 6, not %v", got)
}

@(private = "file")
test_markers_alone :: proc(t: ^T) {
	exclusions_are(t, "a()\n// cover: off (other platform)\n\n// why\n/* more */\nb()\nc()\n", {{6, 6}})
	exclusions_are(t, "\t// cover: off (other platform)\n\twhen X {\n\t\tb()\n\t}\nc()", {{2, 4}})
}

@(private = "file")
test_markers_literals :: proc(t: ^T) {
	// Braces and "//" in literals and comments neither open blocks nor make markers.
	source := strings.concatenate({
		"s := \"{ // cover: off (nothing)\" // cover: off (other platform)\n", // 1
		"r := '{'; e := \"\\\"{\" /* { /* } */ { */\n", // 2
		"raw := `{\n// cover: off (in a raw string)\n}`\n", // 3 to 5
		"if a { // cover: off (hardware fault)\n", // 6
		"\tb := \"}\"\n", // 7
		"}\n", // 8
		"}\n", // 9: a brace with nothing open
		"/* a comment\n{ on two lines */\n", // 10 and 11
	}, context.temp_allocator)
	exclusions_are(t, source, {{1, 1}, {6, 8}})
}

@(private = "file")
test_markers_wrong :: proc(t: ^T) {
	Case :: struct {
		source:  string,
		line:    int,
		message: string,
	}
	shape :: `a marker reads "// cover: off (REASON)"`
	cases := []Case {
		{"a()\nb() // cover: off (slow)\n", 2, `unknown reason "slow"; the reasons are other platform, allocation failure and hardware fault`},
		{"a() // cover: off ()\n", 1, `unknown reason ""; the reasons are other platform, allocation failure and hardware fault`},
		{"a() // cover: on\n", 1, shape},
		{"a() // cover: off other platform\n", 1, shape},
		{"a() // cover: off (other platform\n", 1, shape},
		{"a()\n\n// cover: off (other platform)\n// the end\n", 3, "the marker has no code after it"},
	}
	for c in cases {
		got, problem := cover.scan_markers(c.source, context.temp_allocator)
		expect(t, got == nil && problem.line == c.line && problem.message == c.message, "%q: line %d %q, not line %d %q", c.source, problem.line, problem.message, c.line, c.message)
	}
}

// The report, from a line table written here.

@(private = "file")
test_report_choose :: proc(t: ^T) {
	files := []string {
		`C:\Repo\src\cover\a.odin`,
		`c:/repo/src/coverage/b.odin`,
		`C:\Repo\cmd\aasm\main.odin`,
		`C:\Repo\src\cover`,
		`C:\Other\src\cover\c.odin`,
		`C:\Repo`,
	}
	got := cover.choose(files, `C:\Repo`, {"src/cover", "cmd/aasm/main.odin"})
	want := []string{"src/cover/a.odin", "", "cmd/aasm/main.odin", "src/cover", "", ""}
	expect(t, slice.equal(got, want), "chose %v, not %v", got, want)
}

// Two files that count, each with a line that has two runs of code, and a
// file that does not. Two entries share 0x10, as folded code does; 0x2E is
// a trap's run of line 9.
@(private = "file")
report_table :: proc() -> (table: pdb.Table, chosen: []string) {
	table.files = slice.clone([]string{`C:\r\src\a.odin`, `C:\r\src\b.odin`, `C:\core\fmt.odin`}, context.temp_allocator)
	table.lines = slice.clone([]pdb.Line {
		{0x10, 4, 0, 1}, {0x10, 6, 0, 1}, {0x14, 4, 0, 2}, {0x18, 4, 0, 4}, {0x1C, 4, 0, 6}, {0x20, 4, 0, 8},
		{0x24, 4, 0, 9}, {0x28, 4, 0, 10}, {0x2C, 2, 0, 2}, {0x2E, 2, 0, 9},
		{0x30, 4, 1, 1}, {0x34, 4, 1, 3}, {0x38, 4, 2, 5}, {0x3C, 4, 1, 3},
	}, context.temp_allocator)
	return table, cover.choose(table.files, `C:\r`, {"src"})
}

@(private = "file")
test_report_collect :: proc(t: ^T) {
	table, chosen := report_table()
	points := cover.breakpoints(table, chosen)
	want := []cover.Breakpoint{{0x10, 6}, {0x14, 4}, {0x18, 4}, {0x1C, 4}, {0x20, 4}, {0x24, 4}, {0x28, 4}, {0x2C, 2}, {0x2E, 2}, {0x30, 4}, {0x34, 4}, {0x3C, 4}}
	expect(t, slice.equal(points, want), "breakpoints %v", points)
	// Line 2 of a ran in one of its runs, line 3 of b in both; line 9 of a ran
	// but its trap did not, and line 8 is under a marker.
	hit := []bool{true, false, false, false, false, true, false, true, false, true, true, true}
	trap := []bool{false, false, false, false, false, false, false, false, true, false, false, false}
	states := cover.line_states(table, chosen, points, {hit = hit, trap = trap})
	a := []cover.Line_State{{1, true}, {2, false}, {4, false}, {6, false}, {8, false}, {9, true}, {10, false}}
	b := []cover.Line_State{{1, true}, {3, true}}
	expect(t, len(states) == 2 && slice.equal(states["src/a.odin"], a) && slice.equal(states["src/b.odin"], b), "states %v", states)

	exclusions := make(map[string][]cover.Exclusion, context.temp_allocator)
	exclusions["src/a.odin"] = {{8, 8}}
	trace := cover.Trace{exit_code = 0, output = "pass x\n2 tests: 2 passed\n\n", crashed = true, crash = {0xC0000005, 0x7FF0_0000_0018, 0x18, true}}
	report := cover.collect(states, exclusions, trace, table, chosen)
	expect(t, report.lines == 8 && report.hit == 4 && report.excluded == 1 && len(report.files) == 2, "report %v", report)
	// 2, 4 and 6 are one range, with no line of code between them; 8 is excluded.
	expect(t, report.files[0].path == "src/a.odin" && slice.equal(report.files[0].missed, []cover.Line_Range{{2, 6}, {10, 10}}), "a: %v", report.files[0])
	expect(t, report.files[1].path == "src/b.odin" && len(report.files[1].missed) == 0, "b: %v", report.files[1])

	// A range ends at an excluded line: with 9 not run as well, 6 and 10 are
	// still two ranges around 8.
	not_9 := make(map[string][]cover.Line_State, context.temp_allocator)
	not_9["src/a.odin"] = {{1, true}, {2, false}, {4, false}, {6, false}, {8, false}, {9, false}, {10, false}}
	across := cover.collect(not_9, exclusions, trace, table, chosen)
	expect(t, slice.equal(across.files[0].missed, []cover.Line_Range{{2, 6}, {9, 10}}), "across 8: %v", across.files[0].missed)
	expect(t, report.summary == "2 tests: 2 passed" && report.crash_at == "src/a.odin:4", "summary %q, crash at %q", report.summary, report.crash_at)

	// A crash in a file that does not count, and one outside the image.
	trace.crash = {0xC0000005, 0x7FF0_0000_0039, 0x39, true}
	report = cover.collect(states, exclusions, trace, table, chosen)
	expect(t, report.crash_at == "C:/core/fmt.odin:5", "crash at %q", report.crash_at)
	trace.crash = {0xC0000005, 0x1234, 0, false}
	report = cover.collect(states, exclusions, trace, table, chosen)
	expect(t, report.crash_at == "0x1234", "crash at %q", report.crash_at)
}

@(private = "file")
sample_report :: proc() -> cover.Report {
	context.allocator = context.temp_allocator
	a := slice.clone([]cover.Line_Range{{4, 6}, {9, 9}})
	c := slice.clone([]cover.Line_Range{{2, 2}})
	return cover.Report {
		files = slice.clone([]cover.File_Report {
			{path = "src/a.odin", lines = 10, hit = 7, missed = a},
			{path = "src/b.odin", lines = 3, hit = 3, excluded = 2},
			{path = "src/c \"quoted\", with a name long enough to be cut.odin", lines = 2, hit = 1, missed = c},
		}),
		lines = 15, hit = 11, excluded = 2,
		summary = "3 tests: 3 passed, 0 failed, 0 skipped",
	}
}

@(private = "file")
written :: proc(report: cover.Report, budget: int, json: bool) -> string {
	b := strings.builder_make(context.temp_allocator)
	if json {
		cover.write_json(strings.to_writer(&b), report, budget)
	} else {
		cover.write_text(strings.to_writer(&b), report, budget)
	}
	return strings.to_string(b)
}

@(private = "file")
test_report_text :: proc(t: ^T) {
	report := sample_report()
	head := "cover: 11 of 15 lines (73.3%) in 3 files, 2 excluded\ntests: exit 0: 3 tests: 3 passed, 0 failed, 0 skipped\n"
	whole := strings.concatenate({head, "src/a.odin: 3 of 10 missed: 4-6, 9\nsrc/c \"quoted\", with a name long enough to be cut.odin: 1 of 2 missed: 2\n"}, context.temp_allocator)
	same(t, written(report, 0, false), whole)
	same(t, written(report, len(whole), false), whole)
	// Short of the whole: files go, and the line that counts them fits.
	a := "src/a.odin: 3 of 10 missed: 4-6, 9\n"
	one_more := "... 1 more files with missed lines (--budget 0 shows them all)\n"
	budget := len(head) + len(a) + len(one_more)
	same(t, written(report, budget, false), strings.concatenate({head, a, one_more}, context.temp_allocator))
	none := strings.concatenate({head, "... 2 more files with missed lines (--budget 0 shows them all)\n"}, context.temp_allocator)
	same(t, written(report, budget - 1, false), none)
	// The head is always whole.
	same(t, written(report, 1, false), none)

	report.timed_out = true
	report.crashed, report.crash_code, report.crash_at = true, 0x80000003, "src/a.odin:4"
	report.exit_code = 0x80000003
	report.files, report.lines, report.hit, report.excluded = nil, 0, 0, 0
	same(t, written(report, 0, false), "cover: no lines with code in 0 files, 0 excluded\ntests: stopped at the time limit\ncrash: exception 0x80000003 at src/a.odin:4\n")
}

@(private = "file")
test_report_json :: proc(t: ^T) {
	report := sample_report()
	head := `{"changed":false,"lines":15,"hit":11,"excluded":2,"files":3,"not_gated":{"lines":0,"hit":0},"tests":{"exit":0,"timed_out":false,"summary":"3 tests: 3 passed, 0 failed, 0 skipped"},"crash":null,"missed":[`
	a := `{"file":"src/a.odin","gated":true,"lines":10,"hit":7,"missed":[[4,6],[9,9]]}`
	c := `{"file":"src/c \"quoted\", with a name long enough to be cut.odin","gated":true,"lines":2,"hit":1,"missed":[[2,2]]}`
	whole := strings.concatenate({head, a, ",", c, `],"omitted":{"files":0}}`, "\n"}, context.temp_allocator)
	same(t, written(report, 0, true), whole)
	same(t, written(report, len(whole), true), whole)
	same(t, written(report, len(whole) - 1, true),strings.concatenate({head, a, `],"omitted":{"files":1}}`, "\n"}, context.temp_allocator))

	report.crashed, report.crash_code, report.crash_at = true, 0xC0000005, "0x12"
	report.summary = "tab\there\x01"
	report.exit_code = 0xC0000005
	got := written(report, 1, true)
	want := `{"changed":false,"lines":15,"hit":11,"excluded":2,"files":3,"not_gated":{"lines":0,"hit":0},"tests":{"exit":-1073741819,"timed_out":false,"summary":"tab\u0009here\u0001"},"crash":{"code":3221225477,"at":"0x12"},"missed":[],"omitted":{"files":2}}` + "\n"
	same(t, got, want)
}

@(private = "file")
test_report_exit_status :: proc(t: ^T) {
	report := cover.Report{lines = 3, hit = 3}
	expect(t, cover.exit_status(report) == 0, "every line ran and the tests passed")
	cases := [?]cover.Report {
		{lines = 3, hit = 2},
		{lines = 3, hit = 3, exit_code = 1},
		{lines = 3, hit = 3, timed_out = true},
		{lines = 3, hit = 3, crashed = true},
		{lines = 0, hit = 0},
	}
	for c in cases {
		expect(t, cover.exit_status(c) == 1, "%v exits with 0", c)
	}
}

@(private = "file")
same :: proc(t: ^T, got, want: string) {
	expect(t, got == want, "got:\n%s\nwant:\n%s", got, want)
}

// The debugger, on tests/fixtures/cover/known.

KNOWN :: "tests/fixtures/cover/known"

@(private = "file")
Known :: struct {
	exe:     string,
	table:   pdb.Table,
	chosen:  []string,
	points:  []cover.Breakpoint,
	source:  []string, // its lines
	path:    string, // its path from the root
}

@(private = "file")
known :: proc(t: ^T) -> (k: Known, ok: bool) {
	if ODIN_OS != .Windows || ODIN_ARCH != .amd64 {
		skip(t, "line coverage runs on Windows x64")
		return
	}
	compiler := locked_compiler(t) or_return
	os.unset_env("ODIN_ROOT") // the compiler reads base and core from its own folder
	folder := build_folder(t, "cover-fixture") or_return
	source := path_of(t.root, KNOWN)
	k.exe = path_of(folder, "known.exe")
	key := fmt.tprintf("%s -debug -o:minimal", t.pin.platforms["windows-amd64"].exe_sha256)
	command := []string{compiler, "build", source, "-debug", "-o:minimal", "-vet", "-strict-style", fmt.tprintf("-out:%s", k.exe)}
	build_once(t, command, k.exe, toolchain.digest(key, {source})) or_return

	err: pdb.Error
	k.table, err = pdb.read_file(path_of(folder, "known.pdb"), context.temp_allocator)
	if !expect(t, err.kind == .None, "%s", pdb.describe(err, context.temp_allocator)) { return }
	k.chosen = cover.choose(k.table.files, t.root, {KNOWN})
	k.points = cover.breakpoints(k.table, k.chosen)
	k.path = KNOWN + "/known.odin"
	text, read_err := os.read_entire_file(path_of(t.root, k.path), context.temp_allocator)
	if !expect(t, read_err == nil, "cannot read %s", k.path) { return }
	k.source = strings.split_lines(string(text), context.temp_allocator)
	return k, expect(t, len(k.points) > 0, "%s has no lines in its PDB", k.path)
}

// The 1-based line whose comment is mark.
@(private = "file")
marked :: proc(k: Known, mark: string) -> int {
	for text, i in k.source {
		if strings.has_suffix(text, mark) { return i + 1 }
	}
	return 0
}

@(private = "file")
run_known :: proc(t: ^T, k: Known, mode: string, points: []cover.Breakpoint, timeout_ms: u32 = 30_000) -> (result: cover.Trace, ok: bool) {
	command := make([dynamic]string, context.temp_allocator)
	append(&command, k.exe)
	if mode != "" { append(&command, mode) }
	err: cover.Trace_Error
	result, err = cover.trace(command[:], points, timeout_ms, context.temp_allocator)
	return result, expect(t, err == .None, "%s %s: %s", k.exe, mode, cover.TRACE_ERROR_TEXT[err])
}

// Every line marked "ran" ran, every line marked "not run", "faults" or
// "traps" did not, and no other line has code but those under the marker.
@(private = "file")
test_trace_known :: proc(t: ^T) {
	k, built := known(t)
	if !built { return }
	result, traced := run_known(t, k, "", k.points)
	if !traced { return }
	expect(t, result.exit_code == 0 && !result.crashed && !result.timed_out, "exit %d, crashed %v, timed out %v\n%s", result.exit_code, result.crashed, result.timed_out, result.output)
	expect(t, strings.trim_space(result.output) == "mean 2", "the program wrote %q", result.output)
	traps := slice.count(result.trap, true)
	expect(t, traps > 0, "the division's check has no trap run")

	exclusions, problem := cover.scan_markers(strings.join(k.source, "\n", context.temp_allocator), context.temp_allocator)
	if !expect(t, problem.message == "", "line %d: %s", problem.line, problem.message) { return }
	states := cover.line_states(k.table, k.chosen, k.points, result)
	expect(t, len(states) == 1, "lines in %d files, not 1: %v", len(states), states)
	ran, not_run, under_marker: int
	for state in states[k.path] {
		text := k.source[state.line - 1]
		switch {
		case cover.excluded(exclusions, int(state.line)):
			under_marker += 1
		case strings.has_suffix(text, "// ran"):
			ran += 1
			expect(t, state.hit, "line %d did not run: %s", state.line, text)
		case strings.has_suffix(text, "// not run") || strings.has_suffix(text, "// faults") || strings.has_suffix(text, "// traps"):
			not_run += 1
			expect(t, !state.hit, "line %d ran: %s", state.line, text)
		case:
			fail(t, "line %d has code but no mark: %s", state.line, text)
		}
	}
	// Every marked line has code.
	marks := 0
	for text in k.source {
		if strings.has_suffix(text, "// ran") || strings.has_suffix(text, "// not run") || strings.has_suffix(text, "// faults") || strings.has_suffix(text, "// traps") { marks += 1 }
	}
	expect(t, ran + not_run == marks, "%d marked lines, %d of them with code", marks, ran + not_run)
	expect(t, under_marker > 0, "no line with code under the marker")

	by_file := make(map[string][]cover.Exclusion, context.temp_allocator)
	by_file[k.path] = exclusions
	report := cover.collect(states, by_file, result, k.table, k.chosen)
	expect(t, report.lines == ran + not_run && report.hit == ran && report.excluded == under_marker, "report: %d of %d, %d excluded", report.hit, report.lines, report.excluded)
}

@(private = "file")
test_trace_no_breakpoints :: proc(t: ^T) {
	k, built := known(t)
	if !built { return }
	result, ran := run_known(t, k, "", {})
	if !ran { return }
	expect(t, result.exit_code == 0 && len(result.hit) == 0 && strings.trim_space(result.output) == "mean 2", "exit %d\n%s", result.exit_code, result.output)
}

@(private = "file")
expect_crash :: proc(t: ^T, mode, mark: string, code: u32) {
	k, built := known(t)
	if !built { return }
	result, ran := run_known(t, k, mode, k.points)
	if !ran { return }
	expect(t, result.crashed && result.crash.code == code && result.exit_code == code, "crashed %v with %x, exit %x; not %x", result.crashed, result.crash.code, result.exit_code, code)
	report := cover.collect({}, {}, result, k.table, k.chosen)
	want := fmt.tprintf("%s:%d", k.path, marked(k, mark))
	expect(t, report.crash_at == want, "crashed at %s, not %s", report.crash_at, want)
}

@(private = "file")
test_trace_crash_access :: proc(t: ^T) {
	expect_crash(t, "access", "// faults", 0xC0000005)
}

// The program's own INT3 is under a breakpoint of ours: it still stops there.
@(private = "file")
test_trace_crash_trap :: proc(t: ^T) {
	expect_crash(t, "trap", "// traps", 0x80000003)
}

// The time limit itself is what is tested: the program waits for ever.
@(private = "file")
test_trace_time_limit :: proc(t: ^T) {
	k, built := known(t)
	if !built { return }
	result, ran := run_known(t, k, "hang", k.points, 1000)
	if !ran { return }
	expect(t, result.timed_out && !result.crashed, "timed out %v, crashed %v", result.timed_out, result.crashed)
}

// A program that never stops making debug events is stopped at the limit too.
@(private = "file")
test_trace_time_limit_busy :: proc(t: ^T) {
	k, built := known(t)
	if !built { return }
	result, ran := run_known(t, k, "busy", k.points, 1000)
	if !ran { return }
	expect(t, result.timed_out && !result.crashed, "timed out %v, crashed %v", result.timed_out, result.crashed)
}

@(private = "file")
test_trace_cannot_start :: proc(t: ^T) {
	if ODIN_OS != .Windows {
		skip(t, "line coverage runs on Windows x64")
		return
	}
	_, err := cover.trace({path_of(t.root, "build", "no-such-program.exe")}, {}, 30_000, context.temp_allocator)
	expect(t, err == .Cannot_Start, "error %v", err)
}

@(private = "file")
test_trace_bad_breakpoint :: proc(t: ^T) {
	k, built := known(t)
	if !built { return }
	_, err := cover.trace({k.exe}, {{0x7FFF_0000, 1}}, 30_000, context.temp_allocator)
	expect(t, err == .Cannot_Set_Breakpoints, "error %v", err)
}

// Each call of the debugger that fails gives its error, and the program is
// stopped.
@(private = "file")
test_trace_faults :: proc(t: ^T) {
	k, built := known(t)
	if !built { return }
	cases := [?]struct {
		fault: cover.Fault,
		want:  cover.Trace_Error,
	}{{.Write_Code, .Cannot_Set_Breakpoints}, {.Restore_Code, .Cannot_Resume}, {.Read_Registers, .Cannot_Resume}, {.Write_Registers, .Cannot_Resume}}
	for c in cases {
		_, err := cover.trace({k.exe}, k.points, 30_000, context.temp_allocator, {c.fault})
		expect(t, err == c.want, "%v: error %v, not %v", c.fault, err, c.want)
	}
}

// The command.

@(private = "file")
Ran :: struct {
	code:        int,
	out, errors: string,
}

@(private = "file")
cover_command :: proc(t: ^T, args: ..string) -> Ran {
	out := strings.builder_make(context.temp_allocator)
	errors := strings.builder_make(context.temp_allocator)
	code := cover.command(args, t.pin, strings.to_writer(&out), strings.to_writer(&errors))
	return {code, strings.to_string(out), strings.to_string(errors)}
}

@(private = "file")
refused :: proc(t: ^T, ran: Ran, code: int, message: string) {
	expect(t, ran.code == code && ran.out == "" && strings.contains(ran.errors, message), "exit %d, not %d; errors %q, not with %q", ran.code, code, ran.errors, message)
}

@(private = "file")
test_command_arguments :: proc(t: ^T) {
	options, problem := cover.parse_arguments({"cover.", "--json", "--budget", "0", "--files", `src\cover\`, "--files", "cmd/aasm", "--files", "./src", "--files", "src/../cmd", "--root", "x"})
	expect(t, problem == "" && options.filter == "cover." && options.json && options.budget == 0 && options.root == "x", "%v %q", options, problem)
	expect(t, slice.equal(options.files, []string{"src/cover", "cmd/aasm", "src", "cmd"}), "files %v", options.files)
	expect(t, options.changed == "", "changed %q", options.changed)
	options, problem = cover.parse_arguments({"--changed", "build/base"})
	expect(t, problem == "" && options.changed == "build/base", "%q %q", options.changed, problem)
	options, problem = cover.parse_arguments({})
	expect(t, problem == "" && options.filter == "" && !options.json && options.budget == cover.DEFAULT_BUDGET && options.root == ".", "%v %q", options, problem)
	expect(t, slice.equal(options.files, []string{"src", "cmd"}), "files %v", options.files)

	wrong := [?][2]string {
		{"--budget", "--budget needs a value"},
		{"--files", "--files needs a value"},
		{"--root", "--root needs a value"},
		{"--changed", "--changed needs a value"},
		{"--budget x", `--budget takes a number of bytes, not "x"`},
		{"--budget -1", `--budget takes a number of bytes, not "-1"`},
		{"--fast", `unknown option "--fast" (aasm help)`},
		{"a b", "aasm cover takes one filter"},
		{"--files .", `--files takes a file or folder under the root, such as src/cover, not "."`},
		{"--files src/..", `--files takes a file or folder under the root, such as src/cover, not "src/.."`},
		{"--files ../antiasm", `--files takes a file or folder under the root, such as src/cover, not "../antiasm"`},
		{"--files /src", `--files takes a file or folder under the root, such as src/cover, not "/src"`},
		{`--files C:\src`, `--files takes a file or folder under the root, such as src/cover, not "C:\\src"`},
	}
	for w in wrong {
		args := strings.fields(w[0], context.temp_allocator)
		_, problem = cover.parse_arguments(args)
		expect(t, problem == w[1], "%v: %q, not %q", args, problem, w[1])
		refused(t, cover_command(t, ..args), cover.EXIT_USAGE, w[1])
	}
}

@(private = "file")
test_command_wrong_use :: proc(t: ^T) {
	temp := os.temp_dir(context.temp_allocator) or_else "."
	refused(t, cover_command(t, "--root", temp), cover.EXIT_USAGE, "no toolchain.lock in ")
	refused(t, cover_command(t, "--root", t.root, "--files", "no/such"), cover.EXIT_USAGE, "--files no/such: there is no such file or folder in ")
}

// A repository under build/cover-roots with this one's toolchain.lock, a
// package in src and cmd/aasm, and the files given as path and text, which
// may replace those; made again each time.
@(private)
small_root :: proc(t: ^T, name: string, files: ..[2]string) -> (root: string, ok: bool) {
	folder := build_folder(t, "cover-roots") or_return
	root = path_of(folder, name)
	os.remove_all(root)
	lock, err := os.read_entire_file(path_of(t.root, "toolchain.lock"), context.temp_allocator)
	if !expect(t, err == nil, "cannot read toolchain.lock: %v", err) { return }
	all := make([dynamic][2]string, context.temp_allocator)
	append(&all, [2]string{"toolchain.lock", string(lock)}, {"src/a.odin", "package a\n"}, {"cmd/aasm/main.odin", "package main\n\nmain :: proc() {}\n"})
	append(&all, ..files)
	for file in all {
		path := path_of(root, file[0])
		parent, _ := os.split_path(path)
		os.make_directory_all(parent)
		if !expect(t, os.write_entire_file(path, file[1]) == nil, "cannot write %s", path) { return }
	}
	return root, true
}

@(private = "file")
test_command_wrong_marker :: proc(t: ^T) {
	root, made := small_root(t, "wrong-marker", {"src/b/b.odin","package b\nx := 1 // cover: off (too hard)\n"})
	if !made { return }
	refused(t, cover_command(t, "--root", root), cover.EXIT_FAILED, `src/b/b.odin:2: unknown reason "too hard"`)
}

// An environment variable as it was before a test set it.
@(private = "file")
restore_env :: proc(name, old: string) {
	if old == "" {
		os.unset_env(name)
	} else {
		os.set_env(name, old)
	}
}

// With no locked compiler the command stops before building, and a file that
// is not Odin is not read for markers on the way there.
@(private = "file")
test_command_no_compiler :: proc(t: ^T) {
	root, made := small_root(t, "no-compiler", {"src/notes.txt", "// cover: off (not source)\n"})
	if !made { return }
	old := os.get_env("ANTIASM_TOOLCHAIN", context.temp_allocator)
	os.set_env("ANTIASM_TOOLCHAIN", path_of(root, "no-toolchain"))
	defer restore_env("ANTIASM_TOOLCHAIN", old)
	refused(t, cover_command(t, "--root", root), cover.EXIT_FAILED, "the locked compiler is missing: ")
}

@(private = "file")
test_command_build_folder :: proc(t: ^T) {
	if ODIN_OS != .Windows {
		skip(t, "the locked compiler is checked on Windows x64")
		return
	}
	root, made := small_root(t, "build-folder", {"build","a file where the build folder goes"})
	if !made { return }
	refused(t, cover_command(t, "--root", root), cover.EXIT_FAILED, "cannot make ")
}

@(private = "file")
test_command_build_fails :: proc(t: ^T) {
	if ODIN_OS != .Windows {
		skip(t, "the locked compiler is checked on Windows x64")
		return
	}
	root, made := small_root(t, "build-fails", {"cmd/aasm/main.odin", "package main\n\nmain :: proc() { not_declared() }\n"})
	if !made { return }
	refused(t, cover_command(t, "--root", root), cover.EXIT_FAILED, "failed with")
}

// A folder with no code in the image counts nothing, and that does not pass.
@(private = "file")
test_command_nothing_counted :: proc(t: ^T) {
	if ODIN_OS != .Windows {
		skip(t, "the locked compiler is checked on Windows x64")
		return
	}
	root, made := small_root(t, "nothing-counted", {"docs/notes.md", "notes\n"})
	if !made { return }
	ran := cover_command(t, "--root", root, "--files", "docs")
	expect(t, ran.code == cover.EXIT_FAILED && strings.has_prefix(ran.out, "cover: no lines with code in 0 files, 0 excluded\n"), "exit %d\n%s%s", ran.code, ran.out, ran.errors)
}

// A folder, a source and toolchain.lock that cannot be read, each in turn.
@(private = "file")
test_command_unreadable :: proc(t: ^T) {
	if ODIN_OS != .Windows {
		skip(t, "the locked compiler is checked on Windows x64")
		return
	}
	root, made := small_root(t, "unreadable", {"src/held/c.odin", "package c\n"}, {"src/b.odin", "package b\n"})
	if !made { return }
	for held in ([]string{"src/held", "src/b.odin", "toolchain.lock"}) {
		path := path_of(root, held)
		handle, opened := open_exclusive(path)
		if !expect(t, opened, "cannot hold %s open", path) { continue }
		refused(t, cover_command(t, "--root", root), cover.EXIT_FAILED, fmt.tprintf("cannot read %s: ", path))
		close_exclusive(handle)
	}
}

// This repository's aasm, built in build/cover-test, runs one test of
// src/toolchain under the debugger; then its PDB is taken away, and then
// the program is one that cannot run.
@(private = "file")
test_command_this_repository :: proc(t: ^T) {
	if ODIN_OS != .Windows || ODIN_ARCH != .amd64 {
		skip(t, "line coverage runs on Windows x64")
		return
	}
	options, _ := cover.parse_arguments({"runner.finds-root", "--files", "src/toolchain/pin.odin"})
	options.root = t.root
	options.build = path_of(t.root, "build", "cover-test")

	out := strings.builder_make(context.temp_allocator)
	errors := strings.builder_make(context.temp_allocator)
	code := cover.measure(options, t.pin, strings.to_writer(&out), strings.to_writer(&errors))
	text := strings.to_string(out)
	expect(t, code == cover.EXIT_FAILED && strings.to_string(errors) == "", "exit %d\n%s", code, strings.to_string(errors))
	expect(t, strings.has_prefix(text, "cover: ") && strings.contains(text, " in 1 files, 0 excluded\ntests: exit 0: 1 tests: 1 passed, 0 failed, 0 skipped\nsrc/toolchain/pin.odin: "), "%s", text)

	options.json = true
	strings.builder_reset(&out)
	code = cover.measure(options, t.pin, strings.to_writer(&out), strings.to_writer(&errors))
	expect(t, code == cover.EXIT_FAILED && strings.contains(strings.to_string(out), `"missed":[{"file":"src/toolchain/pin.odin",`), "exit %d\n%s", code, strings.to_string(out))

	pdb_path := path_of(options.build, "aasm.pdb")
	kept := path_of(options.build, "aasm.pdb.kept")
	if !expect(t, os.rename(pdb_path, kept) == nil, "cannot move %s", pdb_path) { return }
	strings.builder_reset(&out)
	code = cover.measure(options, t.pin, strings.to_writer(&out), strings.to_writer(&errors))
	expect(t, code == cover.EXIT_FAILED && strings.contains(strings.to_string(errors), "aasm.pdb (byte 0) cannot be read"), "exit %d\n%s", code, strings.to_string(errors))
	if !expect(t, os.rename(kept, pdb_path) == nil, "cannot move %s back", kept) { return }

	exe := path_of(options.build, "aasm.exe")
	kept = path_of(options.build, "aasm.exe.kept")
	if !expect(t, os.rename(exe, kept) == nil, "cannot move %s", exe) { return }
	defer os.rename(kept, exe)
	if !expect(t, os.write_entire_file(exe, "not a program") == nil, "cannot write %s", exe) { return }
	defer os.remove(exe)
	strings.builder_reset(&errors)
	code = cover.measure(options, t.pin, strings.to_writer(&out), strings.to_writer(&errors))
	expect(t, code == cover.EXIT_FAILED && strings.to_string(errors) == "aasm: the program cannot be started under the debugger\n", "exit %d\n%s", code, strings.to_string(errors))
}

@(private = "file")
test_build_refused :: proc(t: ^T) {
	if ODIN_OS != .Windows {
		skip(t, "running programs comes with this target's qualification")
		return
	}
	missing := path_of(t.root, "build", "no-such-compiler.exe")
	problem := toolchain.build({missing}, path_of(t.root, "build", "never.exe"), "key")
	expect(t, problem == fmt.tprintf("could not run %s", missing), "%q", problem)

	// A build that succeeds into a folder that is not there leaves no stamp.
	product := path_of(t.root, "build", "no-such-folder", "x.exe")
	problem = toolchain.build({t.exe, "version"}, product, "key")
	expect(t, problem == fmt.tprintf("cannot write %s.stamp", product), "%q", problem)
}

@(private = "file")
test_pin_refused :: proc(t: ^T) {
	for bad in ([]string{"{", `{"tag":"","commit":"0000000"}`, `{"tag":"x","commit":"abc"}`}) {
		_, ok := toolchain.parse_pin(transmute([]byte)bad, context.temp_allocator)
		expect(t, !ok, "%q was read as a pin", bad)
	}
}

// Quotes and backslashes as the C runtime splits them again.
@(private = "file")
test_command_line :: proc(t: ^T) {
	when ODIN_OS == .Windows {
		got := process.command_line({`a b`, `say "hi"`, `back\slash\`, `q\"x`}, context.temp_allocator)
		same(t, got, `"a b" "say \"hi\"" "back\slash\\" "q\\\"x"`)
	} else {
		skip(t, "running programs comes with this target's qualification")
	}
}

// The time limit itself is what is tested: the program waits for ever.
@(private = "file")
test_run_time_limit :: proc(t: ^T) {
	k, built := known(t)
	if !built { return }
	result, started := process.run({k.exe, "hang"}, 300, context.temp_allocator)
	expect(t, started && result.timed_out, "started %v, timed out %v", started, result.timed_out)
}

// With no folder for what it writes, a program is not started.
@(private = "file")
test_run_no_capture :: proc(t: ^T) {
	k, built := known(t)
	if !built { return }
	old := os.get_env("TMP", context.temp_allocator)
	os.set_env("TMP", path_of(t.root, "build", "no-such-folder"))
	_, started := process.run({k.exe}, 30_000, context.temp_allocator)
	restore_env("TMP", old)
	expect(t, !started, "started with no folder for its output")

	// With no memory to name the folder, the same.
	failing := Failing_Allocator{backing = context.temp_allocator}
	run_allocator := context.temp_allocator
	context.temp_allocator = failing_allocator(&failing)
	_, started = process.run({k.exe}, 30_000, run_allocator)
	context.temp_allocator = run_allocator
	expect(t, !started, "started with no memory to name the folder for its output")
}

// What a program wrote, which cannot be read with no memory, is an error,
// never an empty output.
@(private = "file")
test_run_output_unread :: proc(t: ^T) {
	k, built := known(t)
	if !built { return }
	failing := Failing_Allocator{backing = context.temp_allocator}
	_, ok := process.run({k.exe}, 30_000, failing_allocator(&failing))
	expect(t, !ok, "its output was read with no memory")

	_, err := cover.trace({k.exe}, {}, 30_000, failing_allocator(&failing))
	expect(t, err == .Cannot_Read_Output, "error %v", err)
	_, err = cover.trace({k.exe}, {{0x1000, 1}}, 30_000, failing_allocator(&failing))
	expect(t, err == .Out_Of_Memory, "error %v", err)
}

// The compiler's checks, from toolchain.lock to the file's hash.
@(private = "file")
test_compiler_refused :: proc(t: ^T) {
	pin := toolchain.Pin{tag = "x", commit = "0000000"}
	_, problem := toolchain.compiler(pin)
	expect(t, problem == "toolchain.lock has no compiler for windows-amd64", "%q", problem)

	root, made := small_root(t, "fake-compiler", {"odin.exe", "not a compiler"})
	if !made { return }
	old := os.get_env("ANTIASM_TOOLCHAIN", context.temp_allocator)
	os.set_env("ANTIASM_TOOLCHAIN", root)
	defer restore_env("ANTIASM_TOOLCHAIN", old)
	pin.platforms = make(map[string]toolchain.Platform_Pin, context.temp_allocator)
	pin.platforms["windows-amd64"] = {exe = "odin.exe", exe_sha256 = "00"}
	_, problem = toolchain.compiler(pin)
	expect(t, strings.contains(problem, "odin.exe is not the locked compiler\nexpected: 00\nactual:   "), "%q", problem)
}
