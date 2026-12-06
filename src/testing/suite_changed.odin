// The tests of `aasm cover --changed` and of what is measured but not gated:
// the changed lines of two texts, the report on them, and the command on
// small repositories made under build/cover-roots, as CI runs it.
package testing

import "core:slice"
import "core:strings"

import "../cover"

add_changed_tests :: proc(suite: ^Suite) {
	add(suite, "cover.changed.lines", test_changed_lines)
	add(suite, "cover.changed.shortest", test_changed_shortest)
	add(suite, "cover.changed.report", test_changed_report)
	add(suite, "cover.changed.not-gated", test_not_gated)
	add(suite, "cover.changed.command", test_changed_command)
	add(suite, "cover.changed.one-way", test_changed_one_way)
	add(suite, "cover.changed.wrong-base", test_changed_wrong_base)
	add(suite, "cover.changed.unreadable", test_changed_unreadable)
}

// The numbers of the lines of new marked as changed from old.
@(private = "file")
numbers :: proc(old, new: string) -> []int {
	found := make([dynamic]int, context.temp_allocator)
	for changed, line in cover.changed_lines(old, new, context.temp_allocator) {
		if changed { append(&found, line) }
	}
	return found[:]
}

@(private = "file")
test_changed_lines :: proc(t: ^T) {
	Case :: struct {
		name, old, new: string,
		want:           []int,
	}
	cases := []Case {
		{"same", "a\nb\nc\n", "a\nb\nc\n", {}},
		{"added", "a\nc\n", "a\nb\nc\n", {2}},
		{"added at the start", "b\n", "a\nb\n", {1}},
		{"added at the end", "a\n", "a\nb\n", {2}},
		{"touched", "a\nb\nc\n", "a\nB\nc\n", {2}},
		{"indented", "a\nb\nc\n", "a\n\tb\nc\n", {2}},
		{"removed only", "a\nb\nc\n", "a\nc\n", {}},
		{"a new file", "", "a\nb\n", {1, 2}},
		{"emptied", "a\nb\n", "", {}},
		{"two places", "a\nb\nc\nd\ne\n", "a\nx\nc\nd\ny\ne\n", {2, 5}},
		// Of two lines swapped, one stays and the other has moved.
		{"moved", "a\nb\nc\n", "b\na\nc\n", {2}},
		{"CRLF against LF", "a\r\nb\r\n", "a\nb\n", {}},
		{"repeated lines", "}\n}\n", "}\nx\n}\n}\n", {2, 3}},
	}
	for c in cases {
		got := numbers(c.old, c.new)
		expect(t, slice.equal(got, c.want), "%s: %v, not %v", c.name, got, c.want)
	}
}

// Every pair of texts of up to five lines from three: the lines kept are in
// the old one in order, and as many as the longest common subsequence has.
@(private = "file")
test_changed_shortest :: proc(t: ^T) {
	texts := make([dynamic]string, context.temp_allocator)
	append(&texts, "")
	for first := 0; first < len(texts); first += 1 {
		if len(texts[first]) >= 10 { continue }
		for line in ([]string{"a\n", "b\n", "c\n"}) {
			append(&texts, strings.concatenate({texts[first], line}, context.temp_allocator))
		}
	}
	expect(t, len(texts) == 364, "%d texts", len(texts))
	for old in texts {
		for new in texts {
			if !shortest(t, old, new) { return }
		}
	}
}

@(private = "file")
shortest :: proc(t: ^T, old, new: string) -> bool {
	changed := cover.changed_lines(old, new, context.allocator)
	defer delete(changed)
	a: [8]u8
	b: [8]u8
	n, m := letters(old, &a), letters(new, &b)
	// longest[i][j]: of the first i letters of a and the first j of b.
	longest: [9][9]int
	for i in 1 ..= n {
		for j in 1 ..= m {
			longest[i][j] = longest[i - 1][j - 1] + 1 if a[i - 1] == b[j - 1] else max(longest[i - 1][j], longest[i][j - 1])
		}
	}
	kept, at := 0, 0
	for j in 0 ..< m {
		if changed[j + 1] { continue }
		for at < n && a[at] != b[j] { at += 1 }
		if !expect(t, at < n, "%q to %q: kept line %d is not in the old text in order: %v", old, new, j + 1, changed) { return false }
		at += 1
		kept += 1
	}
	return expect(t, kept == longest[n][m], "%q to %q: kept %d lines, the longest common subsequence has %d", old, new, kept, longest[n][m])
}

// The letter of each of the text's lines.
@(private = "file")
letters :: proc(text: string, into: ^[8]u8) -> (count: int) {
	for i := 0; i < len(text); i += 2 {
		into[count] = text[i]
		count += 1
	}
	return
}

// Of each path, lines 1 to len(hit), each run as hit says.
@(private = "file")
states_of :: proc(paths: []string, hit: []bool) -> map[string][]cover.Line_State {
	context.allocator = context.temp_allocator
	states := make(map[string][]cover.Line_State)
	for path in paths {
		list := make([]cover.Line_State, len(hit))
		for was_hit, i in hit { list[i] = {u32(i + 1), was_hit, nil} }
		states[path] = list
	}
	return states
}

@(private = "file")
marks :: proc(count: int, lines: ..int) -> []bool {
	marked := make([]bool, count + 1, context.temp_allocator)
	for line in lines { marked[line] = true }
	return marked
}

@(private = "file")
written_as :: proc(report: cover.Report, json: bool) -> string {
	b := strings.builder_make(context.temp_allocator)
	if json {
		cover.write_json(strings.to_writer(&b), report, 0)
	} else {
		cover.write_text(strings.to_writer(&b), report, 0)
	}
	return strings.to_string(b)
}

@(private = "file")
test_changed_report :: proc(t: ^T) {
	// Lines 1 to 9, of which 1 and 9 ran.
	states := states_of({"src/a.odin", "src/untouched.odin"}, {true, false, false, false, false, false, false, false, true})
	changed := cover.Changed{only = true, lines = make(map[string][]bool, context.temp_allocator)}
	changed.lines["src/a.odin"] = marks(9, 1, 2, 3, 6, 8, 9)
	changed.lines["src/untouched.odin"] = marks(9)
	exclusions := make(map[string][]cover.Exclusion, context.temp_allocator)
	exclusions["src/a.odin"] = {{8, 8}}

	report := cover.collect(states, exclusions, {output = "1 tests: 1 passed"}, {}, {}, changed)
	// 2 and 3 are one range; 6 is its own, with unchanged lines between.
	text := written_as(report, false)
	want := "cover: 2 of 5 changed lines (40.0%), no branches in 1 files, 1 excluded\ntests: exit 0: 1 tests: 1 passed\nsrc/a.odin: 3 of 5 missed: 2-3, 6\n"
	expect(t, text == want, "got:\n%s\nwant:\n%s", text, want)
	json := written_as(report, true)
	expect(t, strings.has_prefix(json, `{"changed":true,"lines":5,"hit":2,"branches":0,"branches_hit":0,"excluded":1,"files":1,"not_gated":{"lines":0,"hit":0,"branches":0,"branches_hit":0},`) && strings.contains(json, `{"file":"src/a.odin","gated":true,"owed":false,"lines":5,"hit":2,"branches":0,"branches_hit":0,"missed":[[2,3],[6,6]],"missed_branches":[]}`), "%s", json)
	expect(t, cover.exit_status(report) == 1, "a changed line that did not run passes")

	// Every changed line ran, whatever the others did.
	changed.lines["src/a.odin"] = marks(9, 1, 9)
	report = cover.collect(states, exclusions, {}, {}, {}, changed)
	expect(t, report.lines == 2 && report.hit == 2 && cover.exit_status(report) == 0, "%v", report)

	// A change with no line of code passes; a failing test does not, and
	// neither does a run that measured nothing at all.
	changed.lines["src/a.odin"] = marks(9)
	report = cover.collect(states, exclusions, {output = "ok"}, {}, {}, changed)
	text = written_as(report, false)
	want = "cover: no changed lines with code in 0 files, 0 excluded\ntests: exit 0: ok\n"
	expect(t, text == want && cover.exit_status(report) == 0, "%d\n%s", cover.exit_status(report), text)
	report.exit_code = 1
	expect(t, cover.exit_status(report) == 1, "failing tests pass")
	report = cover.collect({}, {}, {}, {}, {}, changed)
	expect(t, cover.exit_status(report) == 1, "nothing measured passes")

	// A change that is all under a marker is listed, and passes.
	changed.lines["src/a.odin"] = marks(9, 8)
	report = cover.collect(states, exclusions, {}, {}, {}, changed)
	expect(t, report.lines == 0 && report.excluded == 1 && len(report.files) == 1 && cover.exit_status(report) == 0, "%v", report)
}

// The test suites are measured and listed after the rest, and their missed
// lines fail nothing; the runner beside them does.
@(private = "file")
test_not_gated :: proc(t: ^T) {
	states := states_of({"src/testing/suite_a.odin", "src/testing/runner.odin", "src/zzz.odin"}, {true, false})
	report := cover.collect(states, {}, {output = "ok"}, {}, {})
	text := written_as(report, false)
	want := "cover: 2 of 4 lines (50.0%), no branches in 2 files, 0 excluded\ntests: exit 0: ok\nnot gated: 1 of 2 lines and 0 of 0 branches of the test suites ran\nsrc/testing/runner.odin: 1 of 2 missed: 2\nsrc/zzz.odin: 1 of 2 missed: 2\nsrc/testing/suite_a.odin: 1 of 2 missed: 2 (not gated)\n"
	expect(t, text == want, "got:\n%s\nwant:\n%s", text, want)
	json := written_as(report, true)
	expect(t, strings.has_prefix(json, `{"changed":false,"lines":4,"hit":2,"branches":0,"branches_hit":0,"excluded":0,"files":2,"not_gated":{"lines":2,"hit":1,"branches":0,"branches_hit":0},`) && strings.contains(json, `{"file":"src/testing/suite_a.odin","gated":false,`), "%s", json)

	only := states_of({"src/testing/runner.odin"}, {true})
	only["src/testing/suite_a.odin"] = states_of({"x"}, {false})["x"]
	report = cover.collect(only, {}, {}, {}, {})
	expect(t, cover.exit_status(report) == 0, "a missed line of a suite fails: %v", report)
	report = cover.collect(states_of({"src/testing/suite_a.odin"}, {true}), {}, {}, {}, {})
	expect(t, cover.exit_status(report) == 1, "nothing gated was measured, and it passes")
}

// A program whose one procedure has a branch for a negative number. BEFORE
// has it already, never run; main's argument says which branches run.
@(private = "file")
PROGRAM :: `package main

import "core:fmt"
import "core:os"

sign :: proc(n: int) -> int {
	if n < 0 {
		fmt.println("negative")
		return -1
	}
	return 1
}

`

@(private = "file")
DOUBLE :: `double :: proc(n: int) -> int {
	if n > 100 {
		fmt.println("large")
		return n
	}
	return n * 2
}

`

// PROGRAM, then extra, then a main that prints call: its path and its text.
@(private = "file")
program :: proc(extra, call: string) -> [2]string {
	return {"cmd/aasm/main.odin", strings.concatenate({PROGRAM, extra, "main :: proc() {\n\tfmt.println(", call, ")\n}\n"}, context.temp_allocator)}
}

@(private = "file")
run_cover :: proc(t: ^T, args: ..string) -> (code: int, out, errors: string) {
	o := strings.builder_make(context.temp_allocator)
	e := strings.builder_make(context.temp_allocator)
	code = cover.command(args, t.pin, strings.to_writer(&o), strings.to_writer(&e))
	return code, strings.to_string(o), strings.to_string(e)
}

// A change that adds a procedure with a branch no run takes fails, naming the
// line; the old uncovered line is not its business. With the call that takes
// the branch, the same change passes. A file the base does not have counts
// whole.
@(private = "file")
test_changed_command :: proc(t: ^T) {
	if ODIN_OS != .Windows || ODIN_ARCH != .amd64 {
		skip(t, "line coverage runs on Windows x64")
		return
	}
	base := small_root(t, "changed-base", program("", "sign(len(os.args))")) or_else ""
	uncovered := small_root(t, "changed-uncovered", program(DOUBLE, "sign(len(os.args)), double(len(os.args))")) or_else ""
	covered := small_root(t, "changed-covered", program(DOUBLE, "sign(len(os.args)), double(len(os.args)), double(101)")) or_else ""
	if base == "" || uncovered == "" || covered == "" { return }

	code, out, errors := run_cover(t, "--root", uncovered, "--changed", base, "--budget", "0")
	expect(t, code == cover.EXIT_FAILED && errors == "", "exit %d\n%s%s", code, out, errors)
	expect(t, strings.contains(out, " changed lines (") && strings.contains(out, "cmd/aasm/main.odin: 2 of 6 missed: 16-17; 1 of 2 branches missed: 15 never jumped\n"), "%s", out)

	code, out, errors = run_cover(t, "--root", covered, "--changed", base)
	expect(t, code == cover.EXIT_OK && strings.has_prefix(out, "cover: 6 of 6 changed lines (100.0%), 2 of 2 branches (100.0%) in 1 files, 0 excluded\n"), "exit %d\n%s%s", code, out, errors)
	// Without --changed the branch the base already had fails it.
	code, out, errors = run_cover(t, "--root", covered, "--budget", "0")
	expect(t, code == cover.EXIT_FAILED && strings.contains(out, "2 of 12 missed: 8-9; 1 of 4 branches missed: 7 never jumped\n"), "exit %d\n%s%s", code, out, errors)

	// The same sources against themselves: no changed line, and it passes.
	same := small_root(t, "changed-same", program("", "sign(len(os.args))")) or_else ""
	code, out, errors = run_cover(t, "--root", same, "--changed", base)
	expect(t, code == cover.EXIT_OK && strings.has_prefix(out, "cover: no changed lines with code in 0 files, 0 excluded\n"), "exit %d\n%s%s", code, out, errors)

	added := small_root(t, "changed-added", program("", "sign(len(os.args)), half(8)"), {"cmd/aasm/half.odin", "package main\n\nhalf :: proc(n: int) -> int {\n\treturn n / 2\n}\n"}) or_else ""
	code, out, errors = run_cover(t, "--root", added, "--changed", base, "--files", "cmd/aasm/half.odin")
	expect(t, code == cover.EXIT_OK && strings.contains(out, " changed lines (100.0%), no branches in 1 files"), "exit %d\n%s%s", code, out, errors)
}

// A return of a constant has no code of its own at -o:minimal: when the `if`
// of CAPPED runs, its return has run too as far as lines go, whichever way
// the `if` went. Only its branch tells.
@(private = "file")
CAPPED :: `capped :: proc(n: int) -> int {
	if n > 100 {
		return 100
	}
	fmt.println("small")
	return n
}

`

// A branch that goes one way only fails the change, though every line ran;
// the call that takes the other way passes it.
@(private = "file")
test_changed_one_way :: proc(t: ^T) {
	if ODIN_OS != .Windows || ODIN_ARCH != .amd64 {
		skip(t, "branch coverage runs on Windows x64")
		return
	}
	base := small_root(t, "changed-base", program("", "sign(len(os.args))")) or_else ""
	one_way := small_root(t, "changed-one-way", program(CAPPED, "sign(len(os.args)), capped(len(os.args))")) or_else ""
	both_ways := small_root(t, "changed-both-ways", program(CAPPED, "sign(len(os.args)), capped(len(os.args)), capped(101)")) or_else ""
	if base == "" || one_way == "" || both_ways == "" { return }

	code, out, errors := run_cover(t, "--root", one_way, "--changed", base, "--budget", "0")
	expect(t, code == cover.EXIT_FAILED && errors == "", "exit %d\n%s%s", code, out, errors)
	expect(t, strings.has_prefix(out, "cover: 5 of 5 changed lines (100.0%), 1 of 2 branches (50.0%) in 1 files, 0 excluded\n"), "%s", out)
	expect(t, strings.contains(out, "\ncmd/aasm/main.odin: 1 of 2 branches missed: 15 always jumped\n"), "%s", out)

	code, out, errors = run_cover(t, "--root", both_ways, "--changed", base, "--json")
	expect(t, code == cover.EXIT_OK && strings.has_prefix(out, `{"changed":true,"lines":5,"hit":5,"branches":2,"branches_hit":2,`), "exit %d\n%s%s", code, out, errors)
}

@(private = "file")
test_changed_wrong_base :: proc(t: ^T) {
	root, made := small_root(t, "changed-wrong-base", program("", "sign(1)"))
	if !made { return }
	no_lock := path_of(root, "src")
	code, out, errors := run_cover(t, "--root", root, "--changed", no_lock)
	expect(t, code == cover.EXIT_USAGE && out == "" && strings.contains(errors, "there is no toolchain.lock in "), "exit %d: %q %q", code, out, errors)
	// A path longer than Windows takes has no absolute form.
	long := strings.repeat("a", 40_000, context.temp_allocator)
	code, out, errors = run_cover(t, "--root", root, "--changed", long)
	expect(t, code == cover.EXIT_USAGE && out == "" && strings.contains(errors, "there is no toolchain.lock in \"aaaa"), "exit %d: %q", code, out)
	code, out, errors = run_cover(t, "--root", root, "--changed", root)
	expect(t, code == cover.EXIT_USAGE && out == "" && strings.contains(errors, "is this repository, not a copy from before the change"), "exit %d: %q %q", code, out, errors)
	code, out, errors = run_cover(t, "--root", root, "--changed")
	expect(t, code == cover.EXIT_USAGE && strings.contains(errors, "--changed needs a value"), "exit %d: %q %q", code, out, errors)
}

// A source of either copy that is there and cannot be read is an error, never
// an empty file whose lines are all new, or all unchanged. The command stops
// with it.
@(private = "file")
test_changed_unreadable :: proc(t: ^T) {
	if ODIN_OS != .Windows || ODIN_ARCH != .amd64 {
		skip(t, "line coverage runs on Windows x64")
		return
	}
	base := small_root(t, "changed-held-base", program("", "sign(len(os.args))")) or_else ""
	root := small_root(t, "changed-held", program("", "sign(len(os.args))")) or_else ""
	if base == "" || root == "" { return }
	chosen := []string{"", "cmd/aasm/main.odin", "cmd/aasm/main.odin"}
	changed, problem := cover.read_changes(root, base, chosen)
	expect(t, problem == "" && changed.only && len(changed.lines) == 1, "%q: %v", problem, changed)

	for folder in ([]string{root, base}) {
		path := path_of(folder, "cmd/aasm/main.odin")
		handle, opened := open_exclusive(path)
		if !expect(t, opened, "cannot hold %s open", path) { continue }
		_, problem = cover.read_changes(root, base, chosen)
		expect(t, strings.has_prefix(problem, "cannot read ") && strings.contains(problem, "main.odin"), "%q", problem)
		if folder == base {
			code, out, errors := run_cover(t, "--root", root, "--changed", base)
			expect(t, code == cover.EXIT_FAILED && out == "" && strings.contains(errors, "cannot read "), "exit %d: %q %q", code, out, errors)
		}
		close_exclusive(handle)
	}
}
