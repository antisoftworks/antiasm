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
	add(suite, "cover.report.trace-problem", test_report_trace_problem)
	add(suite, "cover.branch.conditions", test_branch_conditions)
	add(suite, "cover.branch.find", test_branch_find)
	add(suite, "cover.trace.known-lines", test_trace_known)
	add(suite, "cover.trace.no-breakpoints", test_trace_no_breakpoints)
	add(suite, "cover.trace.crash-access", test_trace_crash_access)
	add(suite, "cover.trace.crash-trap", test_trace_crash_trap)
	add(suite, "cover.trace.time-limit", test_trace_time_limit)
	add(suite, "cover.trace.time-limit-busy", test_trace_time_limit_busy)
	add(suite, "cover.trace.time-limit-no-end", test_trace_time_limit_no_end)
	add(suite, "cover.trace.trap-unwatched", test_trace_trap_unwatched)
	add(suite, "cover.trace.crash-outside", test_trace_crash_outside)
	add(suite, "cover.trace.child-crash", test_trace_child_crash)
	add(suite, "cover.trace.cannot-start", test_trace_cannot_start)
	add(suite, "cover.trace.bad-breakpoint", test_trace_bad_breakpoint)
	add(suite, "cover.trace.undecoded", test_trace_undecoded)
	add(suite, "cover.trace.stubs", test_trace_stubs)
	add(suite, "cover.trace.child-stubs", test_trace_child_stubs)
	add(suite, "cover.trace.unwind", test_trace_unwind)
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
	add(suite, "toolchain.compiler.found", test_compiler_found)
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

	// A "{" with code after it on its line opens no block of that line.
	exclusions_are(t, "s := S{a, // cover: off (other platform)\n\tb,\n}\n", {{1, 1}})
	// A "/" that starts no comment, also as the last byte, is code.
	exclusions_are(t, "a := b / c // cover: off (other platform)\nd := e /", {{1, 1}})
	// A literal or a block comment that does not end runs to the end.
	exclusions_are(t, "a() // cover: off (other platform)\ns := \"{ // cover: off (nothing)", {{1, 1}})
	exclusions_are(t, "a() // cover: off (other platform)\n/* { // cover: off (nothing)", {{1, 1}})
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
	// The conditional jumps: 0x11 is in both runs of line 1 and jumps to the
	// trap, so only its other way counts; 0x2A falls into the trap; 0x20 is
	// on the excluded line 8, and 0x39 in a file that does not count.
	both := cover.Ways{.Jumped, .Fell}
	branches := []cover.Branch {
		{rva = 0x11, length = 2, offset = 0x2E - 0x13, went = {.Fell}},
		{rva = 0x16, length = 2, offset = 1, went = {.Jumped}},
		{rva = 0x1A, length = 2, offset = -8, went = {.Fell}},
		{rva = 0x1D, length = 2, offset = 1},
		{rva = 0x20, length = 2, offset = 1},
		{rva = 0x2A, length = 4, offset = 4},
		{rva = 0x31, length = 2, offset = 1, went = both},
		{rva = 0x39, length = 2, offset = 1, went = both},
	}
	states := cover.line_states(table, chosen, points, {hit = hit, trap = trap, branches = branches})
	a := []cover.Line_State {
		{1, true, {{0x11, {.Fell}, {.Fell}}}},
		{2, false, {{0x16, both, {.Jumped}}}},
		{4, false, {{0x1A, both, {.Fell}}}},
		{6, false, {{0x1D, both, {}}}},
		{8, false, {{0x20, both, {}}}},
		{9, true, nil},
		{10, false, {{0x2A, {.Jumped}, {}}}},
	}
	b := []cover.Line_State{{1, true, {{0x31, both, both}}}, {3, true, nil}}
	expect(t, len(states) == 2 && same_states(states["src/a.odin"], a) && same_states(states["src/b.odin"], b), "states %v", states)

	exclusions := make(map[string][]cover.Exclusion, context.temp_allocator)
	exclusions["src/a.odin"] = {{8, 8}}
	trace := cover.Trace{exit_code = 0, output = "pass x\n2 tests: 2 passed\n\n", crashed = true, crash = {0xC0000005, 0x7FF0_0000_0018, 0x18, true}}
	report := cover.collect(states, exclusions, trace, table, chosen)
	expect(t, report.lines == 8 && report.hit == 4 && report.excluded == 1 && len(report.files) == 2, "report %v", report)
	expect(t, report.branches == 10 && report.branches_hit == 5, "branches: %d of %d", report.branches_hit, report.branches)
	// 2, 4 and 6 are one range, with no line of code between them; 8 is excluded.
	missed_branches := []cover.Missed_Branch{{2, .Always_Jumped}, {4, .Never_Jumped}, {6, .Never_Reached}, {10, .Never_Reached}}
	expect(t, report.files[0].path == "src/a.odin" && slice.equal(report.files[0].missed, []cover.Line_Range{{2, 6}, {10, 10}}) && slice.equal(report.files[0].missed_branches, missed_branches), "a: %v", report.files[0])
	expect(t, report.files[1].path == "src/b.odin" && len(report.files[1].missed) == 0 && len(report.files[1].missed_branches) == 0, "b: %v", report.files[1])

	// A range ends at an excluded line: with 9 not run as well, 6 and 10 are
	// still two ranges around 8.
	not_9 := make(map[string][]cover.Line_State, context.temp_allocator)
	not_9["src/a.odin"] = {{1, true, nil}, {2, false, nil}, {4, false, nil}, {6, false, nil}, {8, false, nil}, {9, false, nil}, {10, false, nil}}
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

	// Owed branches: b's, which all ran, then a's, which did not. Its lines
	// still count. With only changed lines, nothing is owed.
	owed := cover.collect(states, exclusions, trace, table, chosen, {}, {"src/b.odin"})
	expect(t, owed.branches == 8 && owed.owed_files == 1 && owed.owed_branches == 2 && owed.owed_branches_hit == 2 && owed.paid == 1 && owed.files[1].owed, "owed b: %v", owed)
	owed = cover.collect(states, exclusions, trace, table, chosen, {}, {"src/a.odin"})
	expect(t, owed.lines == 8 && owed.branches == 2 && owed.owed_branches == 8 && owed.owed_branches_hit == 3 && owed.paid == 0 && owed.files[0].owed, "owed a: %v", owed)
	every := make([]bool, 12, context.temp_allocator)
	slice.fill(every, true)
	changed := cover.Changed{only = true, lines = make(map[string][]bool, context.temp_allocator)}
	changed.lines["src/a.odin"], changed.lines["src/b.odin"] = every, every
	owed = cover.collect(states, exclusions, trace, table, chosen, changed, {"src/a.odin"})
	expect(t, owed.branches == 10 && owed.owed_files == 0 && !owed.files[0].owed, "changed: %v", owed)
}

// d owes branches and missed one; e and f took all theirs, f missing a line.
@(private = "file")
owing_report :: proc() -> cover.Report {
	context.allocator = context.temp_allocator
	return cover.Report {
		files = slice.clone([]cover.File_Report {
			{path = "src/d.odin", lines = 3, hit = 3, branches = 2, branches_hit = 1, missed_branches = slice.clone([]cover.Missed_Branch{{4, .Never_Jumped}}), owed = true},
			{path = "src/e.odin", lines = 2, hit = 2, branches = 2, branches_hit = 2, owed = true},
			{path = "src/f.odin", lines = 4, hit = 3, missed = slice.clone([]cover.Line_Range{{2, 2}}), branches = 2, branches_hit = 2, owed = true},
		}),
		lines = 9, hit = 8,
		owed_files = 3, owed_branches = 6, owed_branches_hit = 5, paid = 2,
		summary = "1 tests: 1 passed",
	}
}

@(private = "file")
same_states :: proc(got, want: []cover.Line_State) -> bool {
	if len(got) != len(want) { return false }
	for state, i in got {
		if state.line != want[i].line || state.hit != want[i].hit || !slice.equal(state.jumps, want[i].jumps) { return false }
	}
	return true
}


// a misses lines and branches, b only branches, c only lines.
@(private = "file")
sample_report :: proc() -> cover.Report {
	context.allocator = context.temp_allocator
	a := slice.clone([]cover.Line_Range{{4, 6}, {9, 9}})
	a_branches := slice.clone([]cover.Missed_Branch{{5, .Never_Jumped}, {7, .Never_Reached}})
	b_branches := slice.clone([]cover.Missed_Branch{{2, .Always_Jumped}})
	c := slice.clone([]cover.Line_Range{{2, 2}})
	return cover.Report {
		files = slice.clone([]cover.File_Report {
			{path = "src/a.odin", lines = 10, hit = 7, missed = a, branches = 6, branches_hit = 3, missed_branches = a_branches},
			{path = "src/b.odin", lines = 3, hit = 3, excluded = 2, branches = 2, branches_hit = 1, missed_branches = b_branches},
			{path = "src/c \"quoted\", with a name long enough to be cut.odin", lines = 2, hit = 1, missed = c},
		}),
		lines = 15, hit = 11, excluded = 2,
		branches = 8, branches_hit = 4,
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
	head := "cover: 11 of 15 lines (73.3%), 4 of 8 branches (50.0%) in 3 files, 2 excluded\ntests: exit 0: 3 tests: 3 passed, 0 failed, 0 skipped\n"
	a := "src/a.odin: 3 of 10 missed: 4-6, 9; 3 of 6 branches missed: 5 never jumped, 7 never reached\n"
	b := "src/b.odin: 1 of 2 branches missed: 2 always jumped\n"
	c := "src/c \"quoted\", with a name long enough to be cut.odin: 1 of 2 missed: 2\n"
	whole := strings.concatenate({head, a, b, c}, context.temp_allocator)
	same(t, written(report, 0, false), whole)
	same(t, written(report, len(whole), false), whole)
	// Short of the whole: files go, and the line that counts them fits.
	two_more := "... 2 more files with missed lines or branches (--budget 0 shows them all)\n"
	budget := len(head) + len(a) + len(two_more)
	same(t, written(report, budget, false), strings.concatenate({head, a, two_more}, context.temp_allocator))
	none := strings.concatenate({head, "... 3 more files with missed lines or branches (--budget 0 shows them all)\n"}, context.temp_allocator)
	same(t, written(report, budget - 1, false), none)
	// The head is always whole.
	same(t, written(report, 1, false), none)

	report.branches, report.branches_hit = 0, 0
	report.files = report.files[2:]
	same(t, written(report, 0, false), strings.concatenate({"cover: 11 of 15 lines (73.3%), no branches in 1 files, 2 excluded\ntests: exit 0: 3 tests: 3 passed, 0 failed, 0 skipped\n", c}, context.temp_allocator))
	// Nothing to list, with a head over the budget: the head alone, whole.
	report.files = report.files[:0]
	alone := "cover: 11 of 15 lines (73.3%), no branches in 0 files, 2 excluded\ntests: exit 0: 3 tests: 3 passed, 0 failed, 0 skipped\n"
	same(t, written(report, 1, false), alone)
	same(t, written(report, 1, true), written(report, 0, true))

	owing := strings.concatenate({
		"cover: 8 of 9 lines (88.8%), no branches in 3 files, 0 excluded\ntests: exit 0: 1 tests: 1 passed\n",
		"owed: 5 of 6 branches of 3 files ran (BRANCHES_OWED)\n",
		"src/d.odin: 1 of 2 branches missed: 4 never jumped (branches owed)\n",
		"src/e.odin: every branch ran: take it off BRANCHES_OWED\n",
		"src/f.odin: 1 of 4 missed: 2; every branch ran: take it off BRANCHES_OWED\n",
	}, context.temp_allocator)
	same(t, written(owing_report(), 0, false), owing)

	report.timed_out = true
	report.crashed, report.crash_code, report.crash_at = true, 0x80000003, "src/a.odin:4"
	report.exit_code = 0x80000003
	report.files, report.lines, report.hit, report.excluded = nil, 0, 0, 0
	same(t, written(report, 0, false), "cover: no lines with code in 0 files, 0 excluded\ntests: stopped at the time limit\ncrash: exception 0x80000003 at src/a.odin:4\n")
}

@(private = "file")
test_report_json :: proc(t: ^T) {
	report := sample_report()
	head := `{"changed":false,"lines":15,"hit":11,"branches":8,"branches_hit":4,"excluded":2,"files":3,"not_gated":{"lines":0,"hit":0,"branches":0,"branches_hit":0},"owed":{"files":0,"branches":0,"branches_hit":0,"paid":0},"tests":{"exit":0,"timed_out":false,"summary":"3 tests: 3 passed, 0 failed, 0 skipped"},"crash":null,"missed":[`
	a := `{"file":"src/a.odin","gated":true,"owed":false,"lines":10,"hit":7,"branches":6,"branches_hit":3,"missed":[[4,6],[9,9]],"missed_branches":[[5,"never jumped"],[7,"never reached"]]}`
	b := `{"file":"src/b.odin","gated":true,"owed":false,"lines":3,"hit":3,"branches":2,"branches_hit":1,"missed":[],"missed_branches":[[2,"always jumped"]]}`
	c := `{"file":"src/c \"quoted\", with a name long enough to be cut.odin","gated":true,"owed":false,"lines":2,"hit":1,"branches":0,"branches_hit":0,"missed":[[2,2]],"missed_branches":[]}`
	whole := strings.concatenate({head, a, ",", b, ",", c, `],"omitted":{"files":0}}`, "\n"}, context.temp_allocator)
	same(t, written(report, 0, true), whole)
	same(t, written(report, len(whole), true), whole)
	same(t, written(report, len(whole) - 1, true), strings.concatenate({head, a, ",", b, `],"omitted":{"files":1}}`, "\n"}, context.temp_allocator))

	owing := strings.concatenate({
		`{"changed":false,"lines":9,"hit":8,"branches":0,"branches_hit":0,"excluded":0,"files":3,"not_gated":{"lines":0,"hit":0,"branches":0,"branches_hit":0},`,
		`"owed":{"files":3,"branches":6,"branches_hit":5,"paid":2},"tests":{"exit":0,"timed_out":false,"summary":"1 tests: 1 passed"},"crash":null,"missed":[`,
		`{"file":"src/d.odin","gated":true,"owed":true,"lines":3,"hit":3,"branches":2,"branches_hit":1,"missed":[],"missed_branches":[[4,"never jumped"]]},`,
		`{"file":"src/e.odin","gated":true,"owed":true,"lines":2,"hit":2,"branches":2,"branches_hit":2,"missed":[],"missed_branches":[]},`,
		`{"file":"src/f.odin","gated":true,"owed":true,"lines":4,"hit":3,"branches":2,"branches_hit":2,"missed":[[2,2]],"missed_branches":[]}`,
		`],"omitted":{"files":0}}`, "\n",
	}, context.temp_allocator)
	same(t, written(owing_report(), 0, true), owing)

	report.crashed, report.crash_code, report.crash_at = true, 0xC0000005, "0x12"
	report.summary = "tab\there\x01 in C:\\x"
	report.exit_code = 0xC0000005
	got := written(report, 1, true)
	want := `{"changed":false,"lines":15,"hit":11,"branches":8,"branches_hit":4,"excluded":2,"files":3,"not_gated":{"lines":0,"hit":0,"branches":0,"branches_hit":0},"owed":{"files":0,"branches":0,"branches_hit":0,"paid":0},"tests":{"exit":-1073741819,"timed_out":false,"summary":"tab\u0009here\u0001 in C:\\x"},"crash":{"code":3221225477,"at":"0x12"},"missed":[],"omitted":{"files":3}}` + "\n"
	same(t, got, want)
}

@(private = "file")
test_report_exit_status :: proc(t: ^T) {
	report := cover.Report{lines = 3, hit = 3, branches = 2, branches_hit = 2}
	expect(t, cover.exit_status(report) == 0, "every line and branch ran and the tests passed")
	owing := cover.Report{lines = 3, hit = 3, owed_files = 1, owed_branches = 2, owed_branches_hit = 1}
	expect(t, cover.exit_status(owing) == 0, "an owed branch that did not run fails")
	cases := [?]cover.Report {
		{lines = 3, hit = 2},
		{lines = 3, hit = 3, branches = 2, branches_hit = 1},
		{lines = 3, hit = 3, exit_code = 1},
		{lines = 3, hit = 3, timed_out = true},
		{lines = 3, hit = 3, crashed = true},
		{lines = 0, hit = 0},
		{lines = 3, hit = 3, owed_files = 1, owed_branches = 2, owed_branches_hit = 2, paid = 1},
	}
	for c in cases {
		expect(t, cover.exit_status(c) == 1, "%v exits with 0", c)
	}
}

// Code our decoder cannot read is named by its line; other errors by their text.
@(private = "file")
test_report_trace_problem :: proc(t: ^T) {
	table, chosen := report_table()
	same(t, cover.trace_problem(.Cannot_Resume, {}, table, chosen), cover.TRACE_ERROR_TEXT[.Cannot_Resume])
	want := "the counted code holds bytes our decoder does not read as whole instructions, at src/a.odin:6 (rva 0x1D)"
	same(t, cover.trace_problem(.Cannot_Decode, {undecoded = 0x1D}, table, chosen), want)
}

// Each condition of Jcc (SDM vol. 2, B.1.4.7) under every value of the five
// status flags it reads, against what this processor's Jcc does: PUSH imm32
// of the flags, POPF, MOV EAX, 1, the Jcc over MOV EAX, 0, RET.
@(private = "file")
test_branch_conditions :: proc(t: ^T) {
	if ODIN_ARCH != .amd64 {
		skip(t, "the conditions are checked against an x64 processor")
		return
	}
	BITS :: [5]u32{1 << 0, 1 << 2, 1 << 6, 1 << 7, 1 << 11} // CF, PF, ZF, SF, OF
	checked := 0
	for condition in u8(0) ..< 16 {
		for combination in u32(0) ..< 32 {
			flags: u32 = 0x202 // IF and the bit that is always 1
			for bit, i in BITS {
				if combination & (1 << uint(i)) != 0 { flags |= bit }
			}
			code := []byte{0x68, u8(flags), u8(flags >> 8), 0, 0, 0x9D, 0xB8, 1, 0, 0, 0, 0x70 | condition, 5, 0xB8, 0, 0, 0, 0, 0xC3}
			jumped, ran := call_returning_u32(code)
			if !expect(t, ran, "the code did not run") { return }
			expect(t, cover.jumps(condition, u64(flags)) == (jumped == 1), "condition %X with flags %X: the processor jumps %v", condition, flags, jumped == 1)
			checked += 1
		}
	}
	expect(t, checked == 16 * 32, "%d cases", checked)
}

// The jumps of runs read from code, the landings of their ways that no other
// instruction goes to, and runs that are not whole instructions.
@(private = "file")
test_branch_find :: proc(t: ^T) {
	code := []byte {
		// 0x100, one procedure: JE +3; ADD EAX, 1; JNE +6; CALL +0; RET; JMP -15
		// (to 0x100); RET. Only the JE goes to 0x102, and the ADD falls into
		// 0x105, where the JE also goes; only the JNE goes to 0x107 and 0x10D.
		0x74, 0x03, 0x83, 0xC0, 0x01, 0x75, 0x06, 0xE8, 0x00, 0x00, 0x00, 0x00, 0xC3, 0xEB, 0xF1, 0xC3,
		// 0x110, with a jump to an address it reads: JE +2; JMP RAX; RET; RET.
		0x74, 0x02, 0xFF, 0xE0, 0xC3, 0xC3,
		// 0x116: JE +0, both ways to one place; JE +127, beyond the code, and
		// on into the next procedure.
		0x74, 0x00, 0x74, 0x7F,
		// 0x11A, which ends in PUSH CS, not in 64-bit mode: JE +1; RET.
		0x74, 0x01, 0xC3, 0x0E,
		// 0x11E, what moves with a jump: MOV EAX, [RIP + 0x10]; JE +11 (to
		// 0x131), with the MOV before it; CALL RAX; JNE -24 (to 0x112, in the
		// procedure with JMP RAX), which a CALL leads into, with the MOV after
		// it, MOV EAX, [RIP + 8]; INT3; JE rel32 -71 (to 0xF0, before the
		// code), long enough alone; RET. The JE at 0x100 moves with the ADD
		// after it, which only it leads into.
		0x8B, 0x05, 0x10, 0x00, 0x00, 0x00, 0x74, 0x0B, 0xFF, 0xD0, 0x75, 0xE8,
		0x8B, 0x05, 0x08, 0x00, 0x00, 0x00, 0xCC, 0x0F, 0x84, 0xB9, 0xFF, 0xFF, 0xFF, 0xC3,
	}
	points := []cover.Breakpoint{{0x100, 0x10}, {0x110, 6}, {0x116, 4}, {0x11A, 3}, {0x11E, 0x1A}}
	procedures := []pdb.Range{{0x100, 0x10}, {0x110, 6}, {0x116, 4}, {0x11A, 4}, {0x11E, 0x1A}}
	found, landings, bad, whole := cover.find_branches(points, procedures, code, 0x100, context.temp_allocator)
	want := []cover.Branch {
		{rva = 0x100, length = 2, condition = 4, offset = 3, alone = {.Fell}, moving = {0x100, 0x105}},
		{rva = 0x105, length = 2, condition = 5, offset = 6, alone = {.Jumped, .Fell}},
		{rva = 0x110, length = 2, condition = 4, offset = 2},
		{rva = 0x116, length = 2, condition = 4, offset = 0},
		{rva = 0x118, length = 2, condition = 4, offset = 127},
		{rva = 0x11A, length = 2, condition = 4, offset = 1},
		{rva = 0x124, length = 2, condition = 4, offset = 0x0B, alone = {.Fell}, moving = {0x11E, 0x126}},
		{rva = 0x128, length = 2, condition = 5, offset = -0x18, alone = {.Fell}, moving = {0x128, 0x130}},
		{rva = 0x131, length = 6, condition = 4, offset = -0x47, alone = {.Fell}, moving = {0x131, 0x137}},
	}
	expect(t, whole && bad == 0 && slice.equal(found, want), "%v %X %v", found, bad, whole)
	want_landings := []cover.Landing{{0x102, 0, .Fell}, {0x107, 1, .Fell}, {0x10D, 1, .Jumped}, {0x126, 6, .Fell}, {0x12A, 7, .Fell}, {0x137, 8, .Fell}}
	expect(t, slice.equal(landings, want_landings), "%v", landings)
	index, at := cover.landing_at(landings, 0x107)
	_, at_jump := cover.landing_at(landings, 0x105)
	expect(t, at && index == 1 && !at_jump, "%d %v %v", index, at, at_jump)

	// Without the procedures, no way has a landing.
	found, landings, _, _ = cover.find_branches(points, nil, code, 0x100, context.temp_allocator)
	expect(t, len(found) == 9 && found[1].alone == {} && found[6].moving == {} && found[8].moving == {0x131, 0x137} && len(landings) == 0, "%v %v", found, landings)

	// The MOV after a JE is also the only way into a JNE: it moves with the JE,
	// and the JNE, which cannot reach back past it, does not move. 0x200: JE +9
	// (to 0x20B); MOV EAX, [RIP + 0]; JNE +1 (to 0x20B); RET; RET.
	{
		shared := []byte{0x74, 0x09, 0x8B, 0x05, 0x00, 0x00, 0x00, 0x00, 0x75, 0x01, 0xC3, 0xC3}
		got, _, _, _ := cover.find_branches({{0x200, 0xC}}, {{0x200, 0xC}}, shared, 0x200, context.temp_allocator)
		expect(t, len(got) == 2 && got[0].moving == {0x200, 0x208} && got[1].moving == {}, "%v", got)
	}

	// The jumps the compiler adds on its own: before a jump table, and after a
	// shift by CL. Each case is one run at 0x300 + from, its last jump the one
	// asked about; with whole, all of code is a procedure read whole.
	Guard :: struct {
		code:  string,
		run:   u32, // its length; 0 for the rest of code
		from:  u32,
		whole: bool,
		guard: bool,
	}
	guards := []Guard {
		// JA; LEA RCX, [RIP + 0]; ADD RAX, RCX; JMP RAX
		{code = "77 0C 48 8D 0D 00 00 00 00 48 01 C8 FF E0", guard = true},
		// JA; LEA RAX, [RAX + RCX]; JMP RAX: no table loaded RIP-relative
		{code = "77 06 48 8D 04 08 FF E0", guard = false},
		// JAE; JMP RCX, with no table loaded
		{code = "73 02 FF E1", guard = false},
		// JBE, not a bound
		{code = "76 09 48 8D 0D 00 00 00 00 FF E1", guard = false},
		// JA; JMP +0; JMP RCX: a jump on the way
		{code = "77 04 EB 00 FF E1", guard = false},
		// JA at the end of the code
		{code = "77 00", guard = false},
		// JA; seven NOPs: no table jump within reach
		{code = "77 07 90 90 90 90 90 90 90", guard = false},
		// JA; a VEX instruction the decoder does not read, past the run
		{code = "77 00 C5 F8 77", run = 2, guard = false}, // VZEROUPPER
		// What Odin gives for `{way}`: MOV CL, [RSP + 0x1A4]; MOV [RSP + 0x75], CL;
		// MOV AL, 1; SHL AL, CL; MOV CL, [RSP + 0x75]; XOR EDX, EDX;
		// MOV [RSP + 0x76], DL; CMP CL, 8; MOV [RSP + 0x77], AL; JB. The count is
		// stored in its slot and loaded from there again.
		{code = "8A 8C 24 A4 01 00 00 88 4C 24 75 B0 01 D2 E0 8A 4C 24 75 31 D2 88 54 24 76 80 F9 08 88 44 24 77 72 00", guard = true},
		// and for a `{way}` whose count is loaded and loaded again, past an
		// IMUL, an ADD and a store to another slot: MOV CL, [RSP + 0xA5];
		// IMUL RDX, RDX, 0x1C; ADD RAX, RDX; MOV [RSP + 0x98], RAX; MOV AL, 1;
		// SHL AL, CL; MOV CL, [RSP + 0xA5]; XOR EDX, EDX; MOV [RSP + 0xA6], DL;
		// CMP CL, 8; MOV [RSP + 0xA7], AL; JB
		{code = "8A 8C 24 A5 00 00 00 48 6B D2 1C 48 01 D0 48 89 84 24 98 00 00 00 B0 01 D2 E0 8A 8C 24 A5 00 00 00 31 D2 88 94 24 A6 00 00 00 80 F9 08 88 84 24 A7 00 00 00 72 00", guard = true},
		// and for `x >> n` with n a number: MOV [RSP + 0x80], RCX; SHR AL, CL;
		// MOV RCX, [RSP + 0x80]; XOR EDX, EDX; MOV [RSP + 0x8E], DL; CMP RCX, 8;
		// MOV [RSP + 0x8F], AL; JB
		{code = "48 89 8C 24 80 00 00 00 D2 E8 48 8B 8C 24 80 00 00 00 31 D2 88 94 24 8E 00 00 00 48 83 F9 08 88 84 24 8F 00 00 00 72 00", guard = true},
		// A count loaded from [RBP - 0x10] (MOV ECX), then CMP DL, AL; IMUL EDX,
		// EDX, 0x1C; MOV EDX, 1; MOV R9B, 3; MOV EDX, EAX; SHL EAX, CL;
		// XOR R9D, R9D; stores just below and above the slot; MOV EDX, EAX; and
		// loaded again for CMP ECX, 32
		{code = "8B 4D F0 38 C2 69 D2 1C 00 00 00 BA 01 00 00 00 41 B1 03 89 C2 D3 E0 45 31 C9 88 55 EF 89 55 F4 8B D0 8B 4D F0 83 F9 20 72 00", guard = true},
		// A user's `c < 32` after `x := a << b` on one line: the count came from
		// [RBP - 0xC], the CMP reads [RBP - 0x10]
		{code = "8B 4D F4 D3 E0 89 45 F8 8B 4D F0 83 F9 20 73 00", guard = false},
		// MOV ECX, EDX (8B and 89) between the shift and the CMP
		{code = "D3 E0 8B CA 83 F9 20 72 00", guard = false},
		{code = "D3 E0 89 D1 83 F9 20 72 00", guard = false},
		// MOV CH, [RSP + 0x75]: not CL
		{code = "88 4C 24 75 D2 E0 8A 6C 24 75 80 F9 08 72 00", guard = false},
		// XOR ECX, ECX; and XOR R9D, ECX, which does not zero
		{code = "D3 E0 31 C9 83 F9 20 72 00", guard = false},
		{code = "D3 E0 41 31 C9 83 F9 20 72 00", guard = false},
		// CL loaded again twice
		{code = "88 4C 24 75 D2 E0 8A 4C 24 75 8A 4C 24 75 80 F9 08 72 00", guard = false},
		// a byte loaded again where the CMP reads ECX
		{code = "88 4C 24 75 D3 E0 8A 4C 24 75 83 F9 20 72 00", guard = false},
		// loaded again with no slot before the shift
		{code = "D2 E0 8A 4C 24 75 80 F9 08 72 00", guard = false},
		// stores between the shift and the load, to the slot, through RAX,
		// through RBP, to [RSP + 0x70] and [RSP + 0x7A] (these two do not touch it)
		{code = "88 4C 24 75 D2 E0 88 54 24 75 8A 4C 24 75 80 F9 08 72 00", guard = false},
		{code = "88 4C 24 75 D2 E0 89 10 8A 4C 24 75 80 F9 08 72 00", guard = false},
		{code = "88 4C 24 75 D2 E0 88 55 75 8A 4C 24 75 80 F9 08 72 00", guard = false},
		{code = "88 4C 24 75 D2 E0 88 54 24 70 88 54 24 7A 8A 4C 24 75 80 F9 08 72 00", guard = true},
		// between the store of the count and the shift: a store to the slot, of
		// R9B to it, through [RAX], [R12 + 0x70], [RAX + 0x10],
		// [RSP + RAX + 0x70] and [RSP + R12 + 0x70]; a NOP; MOV CL, 3
		{code = "88 4C 24 75 88 54 24 75 D2 E0 8A 4C 24 75 80 F9 08 72 00", guard = false},
		{code = "88 4C 24 75 44 88 4C 24 75 D2 E0 8A 4C 24 75 80 F9 08 72 00", guard = false},
		{code = "88 4C 24 75 88 10 D2 E0 8A 4C 24 75 80 F9 08 72 00", guard = false},
		{code = "88 4C 24 75 41 88 54 24 70 D2 E0 8A 4C 24 75 80 F9 08 72 00", guard = false},
		{code = "88 4C 24 75 88 50 10 D2 E0 8A 4C 24 75 80 F9 08 72 00", guard = false},
		{code = "88 4C 24 75 88 54 04 70 D2 E0 8A 4C 24 75 80 F9 08 72 00", guard = false},
		{code = "88 4C 24 75 42 88 54 24 70 D2 E0 8A 4C 24 75 80 F9 08 72 00", guard = false},
		{code = "88 4C 24 75 90 D2 E0 8A 4C 24 75 80 F9 08 72 00", guard = false},
		{code = "88 4C 24 75 B1 03 D2 E0 8A 4C 24 75 80 F9 08 72 00", guard = false},
		// What Odin gives for `way in branch.watch` in a loop over ways: the
		// line before ends in MOV CL, [RSP + RAX + 0x160]; MOV [RSP + 0x55], CL;
		// the line's run is MOV AL, 1; SHL AL, CL; MOV CL, [RSP + 0x55]; ...; JB.
		// The count is found before the run in a procedure read whole.
		{code = "8A 8C 04 60 01 00 00 88 4C 24 55 B0 01 D2 E0 8A 4C 24 55 31 D2 88 54 24 56 80 F9 08 88 44 24 57 72 00 C3", from = 11, whole = true, guard = true},
		// and not when a JE leads into the run's first instruction too, before
		// the run or in it
		{code = "74 04 88 4C 24 55 B0 01 D2 E0 8A 4C 24 55 80 F9 08 72 00 C3", from = 6, whole = true, guard = false},
		{code = "74 04 88 4C 24 55 B0 01 D2 E0 8A 4C 24 55 80 F9 08 72 00 C3", whole = true, guard = false},
		// nor when the procedure is not read whole
		{code = "8A 8C 04 60 01 00 00 88 4C 24 55 B0 01 D2 E0 8A 4C 24 55 80 F9 08 72 00 C3", from = 11, guard = false},
		// SHL AX, CL; CMP CL, 16; MOV DX, AX; JB
		{code = "66 D3 E0 80 F9 10 66 89 C2 72 00", guard = true},
		// SHL RAX, CL; XOR EAX, EAX; CMP RCX, 64; JAE
		{code = "48 D3 E0 33 C0 48 83 F9 40 73 00", guard = true},
		// SAR EAX, CL; CMP ECX, 32; JAE
		{code = "D3 F8 83 F9 20 73 00", guard = true},
		// CMP CL, 8; JB, with no shift before
		{code = "80 F9 08 72 00", guard = false},
		// SHL EAX, CL; CMP CL, 32; ADD EAX, ECX; JB: the flags are not the CMP's
		{code = "D3 E0 80 F9 20 01 C8 72 00", guard = false},
		// SHL EAX, CL; CMP DL, 32; JB
		{code = "D3 E0 80 FA 20 72 00", guard = false},
		// SHL EAX, CL; CMP CL, 32; JE
		{code = "D3 E0 80 F9 20 74 00", guard = false},
		// SHL EAX, CL; CMP R9B, 32; JB, and CMP R9, 32: R9, not RCX
		{code = "D3 E0 41 80 F9 20 72 00", guard = false},
		{code = "D3 E0 49 83 F9 20 72 00", guard = false},
		// SHL EAX, CL; CMP CL, 8; JB: a user's `n < 8`, not the width
		{code = "D3 E0 80 F9 08 72 00", guard = false},
		// SHL AL, CL; INC ECX; CMP ECX, 8; JB: a loop's counter
		{code = "D2 E0 FF C1 83 F9 08 72 00", guard = false},
		// ROL AL, CL; CMP CL, 8; JB: a rotation has no guard
		{code = "D2 C0 80 F9 08 72 00", guard = false},
		// SHL AL, CL; XOR EDX, ECX; CMP CL, 8; JB: not a zero
		{code = "D2 E0 31 CA 80 F9 08 72 00", guard = false},
		// SHL AL, CL; XOR [RAX], EDX; CMP CL, 8; JB
		{code = "D2 E0 31 10 80 F9 08 72 00", guard = false},
		// SHL AL, CL; NOP; CMP CL, 8; JB
		{code = "D2 E0 90 80 F9 08 72 00", guard = false},
	}
	for c in guards {
		bytes, _, _ := parse_hex(c.code, context.temp_allocator)
		run := c.run if c.run != 0 else u32(len(bytes)) - c.from
		read_whole := []pdb.Range{{0x300, u32(len(bytes))}} if c.whole else nil
		got, _, _, read := cover.find_branches({{0x300 + c.from, run}}, read_whole, bytes, 0x300, context.temp_allocator)
		expect(t, read && len(got) > 0 && got[len(got) - 1].guard == c.guard, "%s: %v", c.code, got)
	}
	guard := cover.jump_state(cover.Branch{rva = 0x300, length = 2, guard = true}, nil, {})
	expect(t, guard.counts == {}, "%v", guard)

	// A run that ends inside the JNE, and one that cannot be read.
	_, _, bad, whole = cover.find_branches({{0x100, 6}}, nil, code, 0x100, context.temp_allocator)
	expect(t, !whole && bad == 0x105, "%X %v", bad, whole)
	_, _, bad, whole = cover.find_branches({{0x100, 2}, {0x11D, 1}}, nil, code, 0x100, context.temp_allocator)
	expect(t, !whole && bad == 0x11D, "%X %v", bad, whole)

	// A run's branches by rva.
	found, _, _, _ = cover.find_branches({{0x100, 0x10}}, nil, code, 0x100, context.temp_allocator)
	expect(t, len(cover.branches_in(found, 0x101, 4)) == 0 && len(cover.branches_in(found, 0x100, 6)) == 2 && cover.branches_in(found, 0x105, 1)[0].rva == 0x105, "%v", found)

	test_branch_move(t, code, want)

	// The procedures holding points, each once.
	ranges := []pdb.Range{{0x80, 0x10}, {0x100, 0x10}, {0x100, 0x10}, {0x104, 2}, {0x110, 6}, {0x200, 4}}
	held := cover.procedures_of(ranges, {{0x104, 1}, {0x112, 2}})
	expect(t, slice.equal(held, []pdb.Range{{0x100, 0x10}, {0x104, 2}, {0x110, 6}}), "%v", held)
	// Points past the last range.
	held = cover.procedures_of(ranges[:2], {{0x104, 1}, {0x300, 1}})
	expect(t, slice.equal(held, []pdb.Range{{0x100, 0x10}}), "%v", held)
}

// The jumps of test_branch_find's code at 0x11E moved into stubs at 0x1000:
// the JE at 0x124 with the MOV before it, whose [rip + 0x10] still names
// 0x134; the JNE at 0x128 with the MOV after it, whose [rip + 8] still names
// 0x138; the JE rel32 at 0x131 alone. The JNE at 0x105 cannot move, and the
// JE at 0x100 watches no way. In their place go JMPs to their copies, and
// INT3s.
@(private = "file")
test_branch_move :: proc(t: ^T, code: []byte, found: []cover.Branch) {
	branches := slice.clone(found, context.temp_allocator)
	branches[1].watch = {.Jumped}
	branches[6].watch = {.Jumped}
	branches[7].watch = {.Jumped}
	branches[8].watch = {.Jumped, .Fell} // as if 0x137 had another way in
	expect(t, cover.stubs_size(branches) == 60, "%d bytes of stubs", cover.stubs_size(branches))
	moves, stubs, moved, ok := cover.move_branches(branches, code, 0x100, 0x1000, context.temp_allocator)
	want_moves := []cover.Move {
		{branch = 6, from = 0x11E, at = 0x1000, ways = {.Jumped = 0x1011, .Fell = 0x100C}, jump = {0xE9, 0xDD, 0x0E, 0x00, 0x00}},
		{branch = 7, from = 0x128, at = 0x1016, ways = {.Jumped = 0x1027, .Fell = 0x101C}, jump = {0xE9, 0xE9, 0x0E, 0x00, 0x00}},
		{branch = 8, from = 0x131, at = 0x102C, ways = {.Jumped = 0x1037, .Fell = 0x1032}, jump = {0xE9, 0xF6, 0x0E, 0x00, 0x00}},
	}
	want_stubs := []byte {
		0x8B, 0x05, 0x2E, 0xF1, 0xFF, 0xFF, // 0x1000: mov eax, [rip - 0xED2], 0x134
		0x0F, 0x84, 0x05, 0x00, 0x00, 0x00, // je 0x1011
		0xE9, 0x15, 0xF1, 0xFF, 0xFF, // 0x100C: jmp 0x126, where it falls
		0xE9, 0x1B, 0xF1, 0xFF, 0xFF, // 0x1011: jmp 0x131, its target
		0x0F, 0x85, 0x0B, 0x00, 0x00, 0x00, // 0x1016: jne 0x1027
		0x8B, 0x05, 0x16, 0xF1, 0xFF, 0xFF, // 0x101C: mov eax, [rip - 0xEEA], 0x138
		0xE9, 0x09, 0xF1, 0xFF, 0xFF, // jmp 0x130, after that MOV
		0xE9, 0xE6, 0xF0, 0xFF, 0xFF, // 0x1027: jmp 0x112
		0x0F, 0x84, 0x05, 0x00, 0x00, 0x00, // 0x102C: je 0x1037
		0xE9, 0x00, 0xF1, 0xFF, 0xFF, // 0x1032: jmp 0x137
		0xE9, 0xB4, 0xF0, 0xFF, 0xFF, // 0x1037: jmp 0xF0
	}
	expect(t, ok && slice.equal(moves, want_moves), "%v %v", moves, ok)
	// In the order of the stubs: the JMP of a way that falls comes before the JMP of the one that jumps.
	want_moved := []cover.Landing{{0x1011, 6, .Jumped}, {0x1027, 7, .Jumped}, {0x1032, 8, .Fell}, {0x1037, 8, .Jumped}}
	expect(t, slice.equal(moved, want_moved), "landings %v", moved)
	expect(t, slice.equal(stubs, want_stubs), "stubs % X", stubs)

	patched := slice.clone(code, context.temp_allocator)
	cover.patch_moves(moves, branches, patched, 0x100)
	want_patched := slice.clone(code, context.temp_allocator)
	copy(want_patched[0x1E:], []byte{0xE9, 0xDD, 0x0E, 0x00, 0x00, 0xCC, 0xCC, 0xCC})
	copy(want_patched[0x28:], []byte{0xE9, 0xE9, 0x0E, 0x00, 0x00, 0xCC, 0xCC, 0xCC})
	copy(want_patched[0x31:], []byte{0xE9, 0xF6, 0x0E, 0x00, 0x00, 0xCC})
	expect(t, slice.equal(patched, want_patched), "patched % X", patched[0x1E:])

	// What goes back in the image for the move of jump 6 (0x11E to 0x126:
	// the load at 0x11E, the JE at 0x124) after a fault in its stubs: its
	// bytes as they were, with an INT3 at the run not reached (0x11E, not at
	// 0x124's, reached), at the landing whose way has not gone (0x120, not at
	// 0x11F's, gone), and at the jump while its watched way has not gone.
	points := []cover.Breakpoint{{0x11E, 6}, {0x124, 2}}
	hit := []bool{false, true}
	landings := []cover.Landing{{0x11F, 7, .Jumped}, {0x120, 8, .Fell}}
	branches[7].went = {.Jumped}
	back := cover.put_back(moves[0], branches, points, hit, landings, code, 0x100, context.temp_allocator)
	want_back := slice.clone(code[0x1E:0x26], context.temp_allocator)
	want_back[0], want_back[2], want_back[6] = 0xCC, 0xCC, 0xCC
	expect(t, slice.equal(back, want_back), "put back % X, not % X", back, want_back)
	branches[6].went = {.Jumped}
	back = cover.put_back(moves[0], branches, points, hit, landings, code, 0x100, context.temp_allocator)
	want_back[6] = code[0x24]
	expect(t, slice.equal(back, want_back), "put back % X, not % X", back, want_back)
	expect(t, cover.move_holding(moves, 0x1016) == 1 && cover.move_holding(moves, 0x1015) == 0 && cover.move_holding(moves, 0x1040) == 2, "moves holding")

	// Where the copies are, and what the stubs stand for.
	To :: struct {
		rva, copy_rva: u32,
		moved:         bool,
	}
	tos := []To{{0x11E, 0x1000, true}, {0x124, 0x1006, true}, {0x128, 0x1016, true}, {0x12A, 0x101C, true}, {0x131, 0x102C, true}, {0x126, 0, false}, {0x130, 0, false}, {0x100, 0, false}}
	for c in tos {
		copy_rva, moved := cover.to_stubs(moves, branches, c.rva)
		expect(t, copy_rva == c.copy_rva && moved == c.moved, "to_stubs %X: %X %v", c.rva, copy_rva, moved)
	}
	froms := [][2]u32{{0x1000, 0x11E}, {0x1006, 0x124}, {0x100C, 0x100C}, {0x1011, 0x1011}, {0x1016, 0x128}, {0x101C, 0x12A}, {0x1022, 0x1022}, {0x1037, 0x1037}}
	for c in froms {
		expect(t, cover.from_stubs(moves, branches, c[0]) == c[1], "from_stubs %X: %X", c[0], cover.from_stubs(moves, branches, c[0]))
	}
	// Stubs too far away for a rel32.
	moves, stubs, moved, ok = cover.move_branches(branches, code, 0x100, 0x9000_0000, context.temp_allocator)
	expect(t, !ok && moves == nil && stubs == nil && moved == nil, "%v %v", moves, ok)

	// The first free place above the image, at 64 KiB, within reach.
	base: u64 = 0x1_4000_0000
	regions := []cover.Region{{base, 0x8000, false}, {base + 0x8000, 0x4000, true}, {base + 0xC000, 0x14000, true}}
	expect(t, cover.pick_place(regions, base, 48) == 0x10000, "%X", cover.pick_place(regions, base, 48))
	expect(t, cover.pick_place(regions[:2], base, 48) == 0, "%X", cover.pick_place(regions[:2], base, 48))
	far := []cover.Region{{base + cover.STUBS_REACH, 0x10_0000, true}}
	expect(t, cover.pick_place(far, base, 48) == 0, "%X", cover.pick_place(far, base, 48))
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

// A line's mark and how its jumps went, from its comment "// MARK" or
// "// MARK, jumps HOW"; "" for a line with no such comment.
@(private = "file")
mark_of :: proc(text: string) -> (mark, jumps: string) {
	at := strings.last_index(text, "// ")
	if at < 0 { return }
	mark, _, jumps = strings.partition(text[at + 3:], ", jumps ")
	return
}

// The 1-based line whose mark is mark.
@(private = "file")
marked :: proc(k: Known, mark: string) -> int {
	for text, i in k.source {
		if m, _ := mark_of(text); m == mark { return i + 1 }
	}
	return 0
}

@(private = "file")
run_known :: proc(t: ^T, k: Known, mode: string, points: []cover.Breakpoint, timeout_ms: u32 = 30_000) -> (result: cover.Trace, ok: bool) {
	command := make([dynamic]string, context.temp_allocator)
	append(&command, k.exe)
	if mode != "" { append(&command, mode) }
	err: cover.Trace_Error
	result, err = cover.trace(command[:], points, cover.procedures_of(k.table.ranges, points), timeout_ms, context.temp_allocator)
	return result, expect(t, err == .None, "%s %s: %s", k.exe, mode, cover.TRACE_ERROR_TEXT[err])
}

// How a line's jumps went, as its mark says it: "both ways", "never", "one
// way", or "over a trap"; "" when it has none.
@(private = "file")
jumps_went :: proc(jumps: []cover.Jump_State) -> string {
	both := cover.Ways{.Jumped, .Fell}
	how := ""
	for jump in jumps {
		this: string
		switch {
		case jump.ran == {}:
			this = "never"
		case jump.counts != both && jump.ran == jump.counts:
			this = "over a trap"
		case jump.ran == both:
			this = "both ways"
		case:
			this = "one way"
		}
		if how != "" && how != this { return fmt.tprintf("%s and %s", how, this) }
		how = this
	}
	return how
}

// Every line marked "ran" ran, every line marked "not run", "faults" or
// "traps" did not, and no other line has code but those under the marker.
// Each line's conditional jumps went as its mark says, and the lines with no
// such mark have none.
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
	ran, not_run, under_marker, branches, branches_hit: int
	for state in states[k.path] {
		text := k.source[state.line - 1]
		mark, jumps := mark_of(text)
		switch {
		case cover.excluded(exclusions, int(state.line)):
			under_marker += 1
			continue
		case mark == "ran":
			ran += 1
			expect(t, state.hit, "line %d did not run: %s", state.line, text)
		case mark == "not run" || mark == "faults" || mark == "traps":
			not_run += 1
			expect(t, !state.hit, "line %d ran: %s", state.line, text)
		case:
			fail(t, "line %d has code but no mark: %s", state.line, text)
		}
		went := jumps_went(state.jumps)
		expect(t, went == jumps, "line %d: its jumps went %q, not %q: %s", state.line, went, jumps, text)
		for jump in state.jumps {
			branches += card(jump.counts)
			branches_hit += card(jump.ran)
		}
	}
	// Every marked line has code.
	marks := 0
	for text in k.source {
		if mark, _ := mark_of(text); mark == "ran" || mark == "not run" || mark == "faults" || mark == "traps" { marks += 1 }
	}
	expect(t, ran + not_run == marks, "%d marked lines, %d of them with code", marks, ran + not_run)
	expect(t, under_marker > 0, "no line with code under the marker")
	expect(t, branches > branches_hit && branches_hit > 0, "%d of %d branches", branches_hit, branches)

	by_file := make(map[string][]cover.Exclusion, context.temp_allocator)
	by_file[k.path] = exclusions
	report := cover.collect(states, by_file, result, k.table, k.chosen)
	expect(t, report.lines == ran + not_run && report.hit == ran && report.excluded == under_marker, "report: %d of %d, %d excluded", report.hit, report.lines, report.excluded)
	expect(t, report.branches == branches && report.branches_hit == branches_hit, "report: %d of %d branches, not %d of %d", report.branches_hit, report.branches, branches_hit, branches)
}

// The jump in known's spin that never jumps over its body is moved into the
// stubs: the program stops for it once, however often it runs. Without the
// stubs, the jump keeps a breakpoint and stops the program on every pass.
// The lines and branches come out the same either way.
@(private = "file")
test_trace_stubs :: proc(t: ^T) {
	k, built := known(t)
	if !built { return }
	procedures := cover.procedures_of(k.table.ranges, k.points)
	moved, err := cover.trace({k.exe}, k.points, procedures, 30_000, context.temp_allocator)
	kept, kept_err := cover.trace({k.exe}, k.points, procedures, 30_000, context.temp_allocator, {.Place_Stubs})
	if !expect(t, err == .None && kept_err == .None, "errors %v, %v", err, kept_err) { return }
	expect(t, moved.stops < SPINS / 10 && kept.stops > SPINS, "%d stops with the stubs, %d without", moved.stops, kept.stops)
	expect_same_coverage(t, k, moved, kept)
	// They are found by rva, the JMPs of the moved jumps' ways too.
	by_rva :: proc(a, b: cover.Landing) -> bool { return a.rva < b.rva }
	expect(t, len(moved.landings) > len(kept.landings) && slice.is_sorted_by(moved.landings, by_rva), "landings %v", moved.landings)
}

// A program the traced one starts gets the stubs too, at the same place; when
// they cannot go there, its jumps keep breakpoints of their own.
@(private = "file")
test_trace_child_stubs :: proc(t: ^T) {
	k, built := known(t)
	if !built { return }
	procedures := cover.procedures_of(k.table.ranges, k.points)
	moved, err := cover.trace({k.exe, "child"}, k.points, procedures, 30_000, context.temp_allocator)
	kept, kept_err := cover.trace({k.exe, "child"}, k.points, procedures, 30_000, context.temp_allocator, {.Place_Child_Stubs})
	if !expect(t, err == .None && kept_err == .None, "errors %v, %v", err, kept_err) { return }
	// The second program runs spin, as the program does with no argument.
	expect(t, strings.trim_space(moved.output) == "mean 2" && strings.trim_space(kept.output) == "mean 2", "the programs wrote %q and %q", moved.output, kept.output)
	expect(t, moved.stops < SPINS / 10 && kept.stops > SPINS, "%d stops with the stubs, %d without", moved.stops, kept.stops)
	expect_same_coverage(t, k, moved, kept)

	// A program it starts that runs another image, this test's own, gets no
	// breakpoints and runs as it would.
	other, other_err := cover.trace({k.exe, "child", os.args[0]}, k.points, procedures, 30_000, context.temp_allocator)
	expect(t, other_err == .None && strings.has_prefix(other.output, "aasm "), "%v: %q", other_err, other.output)

	// Nor does one whose code cannot be read, as when its image is smaller:
	// its spin's lines do not count.
	unread, unread_err := cover.trace({k.exe, "child"}, k.points, procedures, 30_000, context.temp_allocator, {.Read_Child_Code})
	expect(t, unread_err == .None && strings.trim_space(unread.output) == "mean 2", "%v: %q", unread_err, unread.output)
	ran := [2]int{}
	for trace, i in ([]cover.Trace{moved, unread}) {
		for state in cover.line_states(k.table, k.chosen, k.points, trace)[k.path] { ran[i] += int(state.hit) }
	}
	expect(t, ran[1] < ran[0], "%d lines ran with the second program's, %d without", ran[0], ran[1])
}

// A fault in an instruction moved into the stubs is dispatched from that
// instruction in the image, as without the stubs: known's handler finds unwind
// data where it faulted and exits with 3. The read that faults is moved with
// read_flag's jump. When the move cannot be put back, the trace says so.
@(private = "file")
test_trace_unwind :: proc(t: ^T) {
	k, built := known(t)
	if !built { return }
	procedures := cover.procedures_of(k.table.ranges, k.points)
	moved, err := cover.trace({k.exe, "unwind"}, k.points, procedures, 30_000, context.temp_allocator)
	kept, kept_err := cover.trace({k.exe, "unwind"}, k.points, procedures, 30_000, context.temp_allocator, {.Place_Stubs})
	if !expect(t, err == .None && kept_err == .None, "errors %v, %v", err, kept_err) { return }
	expect(t, moved.exit_code == 3 && !moved.crashed && kept.exit_code == 3 && !kept.crashed, "exit %d and %d, crashed %v and %v", moved.exit_code, kept.exit_code, moved.crashed, kept.crashed)
	// read_flag's jump moved with instructions before it, the read among them.
	line := marked_line(k, "if intrinsics.volatile_load(flag)")
	with_read := false
	for branch in moved.branches {
		at, found := pdb.lookup(k.table, branch.rva)
		with_read ||= found && int(at.line) == line && branch.moving != {} && branch.moving[0] < branch.rva
	}
	expect(t, line > 0 && with_read, "read_flag's jump (line %d) did not move with the read: %v", line, moved.branches)
	expect_same_coverage(t, k, moved, kept)

	for fault in ([]cover.Fault{.Put_Back_Code, .Put_Back_Registers}) {
		_, fault_err := cover.trace({k.exe, "unwind"}, k.points, procedures, 30_000, context.temp_allocator, {fault})
		expect(t, fault_err == .Cannot_Resume, "%v: %v", fault, fault_err)
	}
}

// The 1-based line of known that holds text.
@(private = "file")
marked_line :: proc(k: Known, text: string) -> int {
	for source, i in k.source {
		if strings.contains(source, text) { return i + 1 }
	}
	return 0
}

// known's SPINS.
SPINS :: 5000

// a and b ran the same lines, and their jumps went the same ways.
@(private = "file")
expect_same_coverage :: proc(t: ^T, k: Known, a, b: cover.Trace) {
	a_states := cover.line_states(k.table, k.chosen, k.points, a)[k.path]
	b_states := cover.line_states(k.table, k.chosen, k.points, b)[k.path]
	if !expect(t, len(a_states) == len(b_states), "%d lines, %d lines", len(a_states), len(b_states)) { return }
	for state, i in a_states {
		other := b_states[i]
		expect(t, state.hit == other.hit && slice.equal(state.jumps, other.jumps), "line %d: %v, %v", state.line, state, other)
	}
}

// The DOS stub at 0x40 of the image starts with PUSH CS (0E), which 64-bit
// mode does not have: a run there is not read, and the trace stops at once.
@(private = "file")
test_trace_undecoded :: proc(t: ^T) {
	k, built := known(t)
	if !built { return }
	image, err := os.read_entire_file(k.exe, context.temp_allocator)
	if !expect(t, err == nil && len(image) > 0x40 && image[0x40] == 0x0E, "%s has no DOS stub at 0x40", k.exe) { return }
	result, trace_err := cover.trace({k.exe}, {{0x40, 1}}, nil, 30_000, context.temp_allocator)
	expect(t, trace_err == .Cannot_Decode && result.undecoded == 0x40, "error %v at %X", trace_err, result.undecoded)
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
	expect_crash(t, "access", "faults", 0xC0000005)
}

// The program's own INT3 is under a breakpoint of ours: it still stops there.
@(private = "file")
test_trace_crash_trap :: proc(t: ^T) {
	expect_crash(t, "trap", "traps", 0x80000003)
}

// With no breakpoint of ours, the INT3 after the loader's is the program's own,
// and its crash.
@(private = "file")
test_trace_trap_unwatched :: proc(t: ^T) {
	k, built := known(t)
	if !built { return }
	result, ran := run_known(t, k, "trap", {})
	if !ran { return }
	expect(t, result.crashed && result.crash.code == 0x80000003 && result.exit_code == 0x80000003, "crashed %v with %x, exit %x", result.crashed, result.crash.code, result.exit_code)
	report := cover.collect({}, {}, result, k.table, k.chosen)
	want := fmt.tprintf("%s:%d", k.path, marked(k, "traps"))
	expect(t, report.crash_at == want, "crashed at %s, not %s", report.crash_at, want)
}

// A call where there is no code faults outside the image, below it at 0 and
// far above it in the kernel's half: the crash is at that address.
@(private = "file")
test_trace_crash_outside :: proc(t: ^T) {
	k, built := known(t)
	if !built { return }
	for address in ([]u64{0, 0xFFFF_8000_0000_0000}) {
		result, err := cover.trace({k.exe, "call", fmt.tprintf("%x", address)}, k.points, cover.procedures_of(k.table.ranges, k.points), 30_000, context.temp_allocator)
		if !expect(t, err == .None, "%x: %s", address, cover.TRACE_ERROR_TEXT[err]) { continue }
		crash := result.crash
		expect(t, result.crashed && crash.code == 0xC0000005 && crash.address == address && !crash.in_image, "%x: crashed %v at %x, in the image %v, with %x", address, result.crashed, crash.address, crash.in_image, crash.code)
		report := cover.collect({}, {}, result, k.table, k.chosen)
		want := fmt.tprintf("0x%X", address)
		expect(t, report.crash_at == want, "crashed at %s, not %s", report.crash_at, want)
	}
}

// A program it starts that crashes is for it to see: the traced program waits
// for it and ends well.
@(private = "file")
test_trace_child_crash :: proc(t: ^T) {
	k, built := known(t)
	if !built { return }
	result, err := cover.trace({k.exe, "child", k.exe, "access"}, k.points, cover.procedures_of(k.table.ranges, k.points), 30_000, context.temp_allocator)
	expect(t, err == .None && !result.crashed && result.exit_code == 0, "error %v, crashed %v at %x, exit %x", err, result.crashed, result.crash.address, result.exit_code)
}

// A program that does not end when it is stopped at the time limit is left
// after the grace, and closing its job ends it.
@(private = "file")
test_trace_time_limit_no_end :: proc(t: ^T) {
	k, built := known(t)
	if !built { return }
	result, err := cover.trace({k.exe, "hang"}, k.points, cover.procedures_of(k.table.ranges, k.points), 1000, context.temp_allocator, {.Terminate})
	expect(t, err == .None && result.timed_out && !result.crashed, "error %v, timed out %v, crashed %v", err, result.timed_out, result.crashed)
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
	_, err := cover.trace({path_of(t.root, "build", "no-such-program.exe")}, {}, nil, 30_000, context.temp_allocator)
	expect(t, err == .Cannot_Start, "error %v", err)
}

@(private = "file")
test_trace_bad_breakpoint :: proc(t: ^T) {
	k, built := known(t)
	if !built { return }
	_, err := cover.trace({k.exe}, {{0x7FFF_0000, 1}}, nil, 30_000, context.temp_allocator)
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
	}{{.Write_Code, .Cannot_Set_Breakpoints}, {.Write_Stubs, .Cannot_Set_Breakpoints}, {.Restore_Code, .Cannot_Resume}, {.Read_Registers, .Cannot_Resume}, {.Write_Registers, .Cannot_Resume}}
	for c in cases {
		_, err := cover.trace({k.exe}, k.points, cover.procedures_of(k.table.ranges, k.points), 30_000, context.temp_allocator, {c.fault})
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
		{"--files ..", `--files takes a file or folder under the root, such as src/cover, not ".."`},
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

	// Again, into the build folder the first run made, with aasm as it was
	// built: nothing changed, so it is not built again.
	exe := path_of(root, "build", "cover", "aasm.exe")
	before, err := os.stat(exe, context.temp_allocator)
	if !expect(t, err == nil, "%s: %v", exe, err) { return }
	again := cover_command(t, "--root", root, "--files", "docs")
	after, _ := os.stat(exe, context.temp_allocator)
	expect(t, again == ran && after.modification_time == before.modification_time, "exit %d\n%s%s; built %v, then %v", again.code, again.out, again.errors, before.modification_time, after.modification_time)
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
	expect(t, strings.has_prefix(text, "cover: ") && strings.contains(text, " in 1 files, 0 excluded\ntests: exit 0: 1 tests: 1 passed, 0 failed, 0 skipped\n") && strings.contains(text, "\nsrc/toolchain/pin.odin: "), "%s", text)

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

	// Built already only with its stamp, the same key and the product: each
	// way of that, whatever build/ held before. The compiler is missing, so a
	// build that is not skipped says so.
	folder := path_of(t.root, "build", "build-refused")
	os.remove_all(folder)
	defer os.remove_all(folder)
	if !expect(t, os.make_directory(folder) == nil, "cannot make %s", folder) { return }
	built := path_of(folder, "x.exe")
	stamp := fmt.tprintf("%s.stamp", built)
	States :: struct {
		stamp:   string, // "" for none
		product: bool,
		skipped: bool,
	}
	for s in ([]States{{"key", true, true}, {"other", true, false}, {"key", false, false}, {"", true, false}}) {
		os.remove(stamp)
		os.remove(built)
		if s.stamp != "" { expect(t, os.write_entire_file(stamp, transmute([]byte)s.stamp) == nil, "cannot write %s", stamp) }
		if s.product { expect(t, os.write_entire_file(built, []byte{0}) == nil, "cannot write %s", built) }
		problem = toolchain.build({missing}, built, "key")
		expect(t, problem == ("" if s.skipped else fmt.tprintf("could not run %s", missing)), "%v: %q", s, problem)
	}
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

	_, err := cover.trace({k.exe}, {}, nil, 30_000, failing_allocator(&failing))
	expect(t, err == .Cannot_Read_Output, "error %v", err)
	_, err = cover.trace({k.exe}, {{0x1000, 1}}, nil, 30_000, failing_allocator(&failing))
	expect(t, err == .Out_Of_Memory, "error %v", err)
}

// The compiler's checks, from toolchain.lock to the file's hash.
@(private = "file")
test_compiler_refused :: proc(t: ^T) {
	pin := toolchain.Pin{tag = "x", commit = "0000000"}
	_, _, problem := toolchain.compiler(pin)
	expect(t, problem == "toolchain.lock has no compiler for windows-amd64", "%q", problem)

	root, made := small_root(t, "fake-compiler", {"odin.exe", "not a compiler"})
	if !made { return }
	old := os.get_env("ANTIASM_TOOLCHAIN", context.temp_allocator)
	os.set_env("ANTIASM_TOOLCHAIN", root)
	defer restore_env("ANTIASM_TOOLCHAIN", old)
	pin.platforms = make(map[string]toolchain.Platform_Pin, context.temp_allocator)
	pin.platforms["windows-amd64"] = {exe = "odin.exe", exe_sha256 = "00"}
	_, _, problem = toolchain.compiler(pin)
	expect(t, strings.contains(problem, "odin.exe is not the locked compiler\nexpected: 00\nactual:   "), "%q", problem)
}

// The locked compiler is found with the hash it was checked against.
@(private = "file")
test_compiler_found :: proc(t: ^T) {
	if ODIN_OS != .Windows {
		skip(t, "the locked compiler is checked on Windows x64")
		return
	}
	path, sha256, problem := toolchain.compiler(t.pin)
	want := t.pin.platforms["windows-amd64"].exe_sha256
	expect(t, problem == "" && strings.has_suffix(path, "odin.exe") && sha256 == want, "%q %q, not %q: %q", path, sha256, want, problem)
}
