// Line coverage (docs/QUALITY.md): which lines of chosen files have code in a
// PDB's line table, which of them ran, and the report `aasm cover` answers
// with, in text or JSON, within a response budget.
package cover

import "core:fmt"
import "core:io"
import "core:slice"
import "core:strings"

import "../debug/pdb"

// An exception the program did not handle.
Crash :: struct {
	code:     u32,
	address:  u64,
	rva:      u32, // from the image's base, when in_image
	in_image: bool,
}

// What a program did under the debugger.
Trace :: struct {
	exit_code: u32,
	output:    string, // stdout and stderr
	timed_out: bool,
	crashed:   bool,
	crash:     Crash,
	hit:       []bool, // per breakpoint
	trap:      []bool, // per breakpoint: its run is a lone UD2
}

// Where a run of code starts, from the image's base, and its bytes.
Breakpoint :: struct {
	rva, size: u32,
}

// Calls of the debugger a test makes fail, to see that what follows is right,
// as SQLite's tests do with its file system calls. They cannot fail on their
// own while the program runs under the debugger.
Fault :: enum u8 {
	Write_Code, // putting the breakpoints in
	Restore_Code, // putting a byte back under a breakpoint reached
	Read_Registers, // of the thread stopped there
	Write_Registers, // moving that thread back onto the byte
}
Faults :: bit_set[Fault;u8]

Trace_Error :: enum u8 {
	None,
	Cannot_Start,
	Cannot_Set_Breakpoints,
	Cannot_Resume,
	Cannot_Read_Output,
	Out_Of_Memory,
	Unsupported,
}

TRACE_ERROR_TEXT := [Trace_Error]string {
	.None                   = "no error",
	.Cannot_Start           = "the program cannot be started under the debugger",
	.Cannot_Set_Breakpoints = "the breakpoints cannot be set in the program's code",
	.Cannot_Resume          = "a thread cannot go on after its breakpoint",
	.Cannot_Read_Output     = "what the program wrote cannot be read",
	.Out_Of_Memory          = "there is no memory for the breakpoints",
	.Unsupported            = "line coverage runs on Windows x64; Linux and macOS come with their ports",
}

// A line with code in a counted file, and whether all of its code ran.
Line_State :: struct {
	line: u32,
	hit:  bool,
}

// Lines first to last, both included, that did not run; the lines between
// them that have no code are in the range too.
Line_Range :: struct {
	first, last: u32,
}

File_Report :: struct {
	path:      string, // from the root, with forward slashes
	lines:     int, // lines with code that count
	hit:       int,
	excluded:  int, // lines with code under a marker
	missed:    []Line_Range,
	not_gated: bool, // measured, but a missed line does not fail the run
}

Report :: struct {
	files:                        []File_Report, // the gated ones first, each group by path
	lines, hit:                   int, // of the gated files
	excluded:                     int,
	not_gated_lines, not_gated_hit: int,
	changed:                      bool, // only the lines a change adds or touches count
	measured:                     bool, // the table had lines with code in a chosen file
	exit_code:                    u32,
	timed_out:                    bool,
	summary:                      string, // the last line the tests wrote
	crashed:                      bool,
	crash_code:                   u32,
	crash_at:                     string, // FILE:LINE, or the address
}

// The test suites' assertion messages run only when a test fails, so the
// suites' files are measured and not gated (docs/DECISIONS.md D18).
NOT_GATED :: "src/testing/suite_"

// What follows allocates in the temp allocator: a report lives as long as the
// command that makes it.

// The path from root of each of table's files that counts, or "": those under
// one of prefixes, which are paths from root with forward slashes.
choose :: proc(files: []string, root: string, prefixes: []string) -> []string {
	context.allocator = context.temp_allocator
	chosen := make([]string, len(files))
	base := strings.concatenate({forward(root), "/"})
	for file, i in files {
		path := forward(file)
		if len(path) <= len(base) || !strings.equal_fold(path[:len(base)], base) { continue }
		relative := path[len(base):]
		for prefix in prefixes {
			if relative == prefix || strings.has_prefix(relative, strings.concatenate({prefix, "/"})) { chosen[i] = relative }
		}
	}
	return chosen
}

// Forward slashes.
forward :: proc(path: string) -> string {
	result, _ := strings.replace_all(path, "\\", "/", context.temp_allocator)
	return result
}

// Where the chosen files' runs of code start, by rva, each once, with the
// longest run that starts there.
breakpoints :: proc(table: pdb.Table, chosen: []string) -> []Breakpoint {
	points := make([dynamic]Breakpoint, context.temp_allocator)
	for line in table.lines {
		if chosen[line.file] == "" { continue }
		if n := len(points); n > 0 && points[n - 1].rva == line.rva {
			points[n - 1].size = max(points[n - 1].size, line.size)
		} else {
			append(&points, Breakpoint{line.rva, line.size})
		}
	}
	return points[:]
}

// The breakpoint at rva in points.
find :: proc(points: []Breakpoint, rva: u32) -> (index: int, found: bool) {
	return slice.binary_search_by(points, rva, proc(point: Breakpoint, rva: u32) -> slice.Ordering {
		return slice.cmp(point.rva, rva)
	})
}

// The lines with code of each chosen file, by line. A line ran when the
// breakpoint of each run of its code was reached: the compiler gives a line
// code that is not its own (a switch's comparisons go to the case before), and
// one run reached does not mean the line's statement ran. A run that is a
// lone UD2 is the trap a check the compiler adds (division by zero) jumps to,
// which no test reaches without a crash, so it does not count.
line_states :: proc(table: pdb.Table, chosen: []string, points: []Breakpoint, trace: Trace) -> map[string][]Line_State {
	context.allocator = context.temp_allocator
	ran := make(map[string]map[u32]bool)
	for line in table.lines {
		path := chosen[line.file]
		if path == "" { continue }
		index, _ := find(points, line.rva)
		if trace.trap[index] { continue }
		lines := ran[path] or_else make(map[u32]bool)
		lines[line.line] = (lines[line.line] or_else true) && trace.hit[index]
		ran[path] = lines
	}
	states := make(map[string][]Line_State)
	for path, lines in ran {
		list := make([dynamic]Line_State, 0, len(lines))
		for line, was_hit in lines { append(&list, Line_State{line, was_hit}) }
		slice.sort_by(list[:], proc(a, b: Line_State) -> bool { return a.line < b.line })
		states[path] = list[:]
	}
	return states
}

// The report on the states, with each file's exclusions, and on the trace.
// With changed.only, lines the change did not make are left out, and a file
// with none left is not listed.
collect :: proc(states: map[string][]Line_State, exclusions: map[string][]Exclusion, trace: Trace, table: pdb.Table, chosen: []string, changed := Changed{}) -> Report {
	context.allocator = context.temp_allocator
	report := Report {
		changed    = changed.only,
		measured   = len(states) > 0,
		exit_code  = trace.exit_code,
		timed_out  = trace.timed_out,
		summary    = last_line(trace.output),
		crashed    = trace.crashed,
		crash_code = trace.crash.code,
		crash_at   = crash_location(trace.crash, table, chosen),
	}
	files := make([dynamic]File_Report)
	for path, lines in states {
		file := File_Report{path = path, not_gated = strings.has_prefix(path, NOT_GATED)}
		missed := make([dynamic]Line_Range)
		last_counted: u32 // the line before this one with code, 0 when it does not count
		for state in lines {
			if changed.only && !changed.lines[path][state.line] {
				last_counted = 0 // a range does not run across it
				continue
			}
			if excluded(exclusions[path], int(state.line)) {
				file.excluded += 1
				last_counted = 0 // a range does not run across it
				continue
			}
			file.lines += 1
			switch {
			case state.hit:
				file.hit += 1
			case len(missed) > 0 && missed[len(missed) - 1].last == last_counted:
				missed[len(missed) - 1].last = state.line
			case:
				append(&missed, Line_Range{state.line, state.line})
			}
			last_counted = state.line
		}
		file.missed = missed[:]
		if changed.only && file.lines + file.excluded == 0 { continue }
		if file.not_gated {
			report.not_gated_lines += file.lines
			report.not_gated_hit += file.hit
		} else {
			report.lines += file.lines
			report.hit += file.hit
		}
		report.excluded += file.excluded
		append(&files, file)
	}
	slice.sort_by(files[:], proc(a, b: File_Report) -> bool {
		if a.not_gated != b.not_gated { return b.not_gated }
		return a.path < b.path
	})
	report.files = files[:]
	return report
}

@(private = "file")
last_line :: proc(text: string) -> string {
	trimmed := strings.trim_right_space(text)
	return trimmed[strings.last_index_byte(trimmed, '\n') + 1:]
}

@(private = "file")
crash_location :: proc(crash: Crash, table: pdb.Table, chosen: []string) -> string {
	if line, found := pdb.lookup(table, crash.rva); found && crash.in_image {
		file := chosen[line.file]
		if file == "" { file = forward(table.files[line.file]) }
		return fmt.tprintf("%s:%d", file, line.line)
	}
	return fmt.tprintf("0x%X", crash.address)
}

// 0 when the tests passed, nothing crashed and every gated line that counts
// ran; else 1. Nothing measured does not pass: with every line counted, one
// gated line must have been; with only the changed ones, a change may have
// none, but the chosen files must have code.
exit_status :: proc(report: Report) -> int {
	counted := report.measured if report.changed else report.lines > 0
	return 0 if report.exit_code == 0 && !report.timed_out && !report.crashed && counted && report.hit == report.lines else 1
}

DEFAULT_BUDGET :: 1024

@(private = "file")
gated_files :: proc(report: Report) -> (count: int) {
	for file in report.files {
		if !file.not_gated { count += 1 }
	}
	return
}

// The report as text: what was counted, how the tests went, a crash, what was
// measured but not gated, then each file with missed lines and the ranges it
// missed. Within budget bytes (0 for no limit), files that do not fit are
// counted on a last line.
write_text :: proc(out: io.Writer, report: Report, budget: int) {
	head := strings.builder_make(context.temp_allocator)
	kind := "changed lines" if report.changed else "lines"
	if report.lines > 0 {
		tenths := report.hit * 1000 / report.lines
		fmt.sbprintfln(&head, "cover: %d of %d %s (%d.%d%%) in %d files, %d excluded", report.hit, report.lines, kind, tenths / 10, tenths % 10, gated_files(report), report.excluded)
	} else {
		fmt.sbprintfln(&head, "cover: no %s with code in %d files, %d excluded", kind, gated_files(report), report.excluded)
	}
	if report.timed_out {
		fmt.sbprintln(&head, "tests: stopped at the time limit")
	} else {
		fmt.sbprintfln(&head, "tests: exit %d: %s", i32(report.exit_code), report.summary)
	}
	if report.crashed { fmt.sbprintfln(&head, "crash: exception 0x%08X at %s", report.crash_code, report.crash_at) }
	if report.not_gated_lines > 0 { fmt.sbprintfln(&head, "not gated: %d of %d %s of the test suites ran", report.not_gated_hit, report.not_gated_lines, kind) }

	entries := make([dynamic]string, context.temp_allocator)
	for file in report.files {
		if len(file.missed) == 0 { continue }
		entry := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&entry, "%s: %d of %d missed:", file.path, file.lines - file.hit, file.lines)
		for missed, i in file.missed {
			fmt.sbprint(&entry, ", " if i > 0 else " ", missed.first, sep = "")
			if missed.last != missed.first { fmt.sbprintf(&entry, "-%d", missed.last) }
		}
		if file.not_gated { strings.write_string(&entry, " (not gated)") }
		fmt.sbprintln(&entry)
		append(&entries, strings.to_string(entry))
	}
	more := fmt.tprintfln(MORE, len(entries))
	shown := fit(entries[:], len(head.buf), 0, len(more), budget)
	io.write_string(out, strings.to_string(head))
	for entry in entries[:shown] { io.write_string(out, entry) }
	if shown < len(entries) { fmt.wprintfln(out, MORE, len(entries) - shown) }
}

@(private = "file")
MORE :: "... %d more files with missed lines (--budget 0 shows them all)"

// The report as one JSON object, cut as the text is: "omitted" counts the
// files with missed lines that did not fit.
write_json :: proc(out: io.Writer, report: Report, budget: int) {
	head := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&head, `{{"changed":%v,"lines":%d,"hit":%d,"excluded":%d,"files":%d,`, report.changed, report.lines, report.hit, report.excluded, gated_files(report))
	fmt.sbprintf(&head, `"not_gated":{{"lines":%d,"hit":%d}},`, report.not_gated_lines, report.not_gated_hit)
	fmt.sbprintf(&head, `"tests":{{"exit":%d,"timed_out":%v,"summary":%s}},"crash":`, i32(report.exit_code), report.timed_out, quoted(report.summary))
	if report.crashed {
		fmt.sbprintf(&head, `{{"code":%d,"at":%s}}`, report.crash_code, quoted(report.crash_at))
	} else {
		strings.write_string(&head, "null")
	}
	strings.write_string(&head, `,"missed":[`)

	entries := make([dynamic]string, context.temp_allocator)
	for file in report.files {
		if len(file.missed) == 0 { continue }
		entry := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&entry, `{{"file":%s,"gated":%v,"lines":%d,"hit":%d,"missed":[`, quoted(file.path), !file.not_gated, file.lines, file.hit)
		for missed, i in file.missed {
			fmt.sbprintf(&entry, "%s[%d,%d]", "," if i > 0 else "", missed.first, missed.last)
		}
		strings.write_string(&entry, "]}")
		append(&entries, strings.to_string(entry))
	}
	// The tail with the most digits it can have.
	tail := fmt.tprintfln(TAIL, len(entries))
	shown := fit(entries[:], len(head.buf) + len(tail), 1, 0, budget)
	io.write_string(out, strings.to_string(head))
	for entry, i in entries[:shown] {
		if i > 0 { io.write_byte(out, ',') }
		io.write_string(out, entry)
	}
	fmt.wprintfln(out, TAIL, len(entries) - shown)
}

@(private = "file")
TAIL :: `],"omitted":{{"files":%d}}}}`

// How many entries fit in budget bytes (0 for no limit) after used, with
// separator bytes between two, leaving reserve bytes when not all of them fit.
@(private = "file")
fit :: proc(entries: []string, used, separator, reserve, budget: int) -> int {
	all := used
	for entry, i in entries { all += len(entry) + (separator if i > 0 else 0) }
	if budget == 0 || all <= budget { return len(entries) }
	room := budget - used - reserve
	shown := 0
	for entry, i in entries {
		room -= len(entry) + (separator if i > 0 else 0)
		if room < 0 { break }
		shown += 1
	}
	return shown
}

@(private = "file")
quoted :: proc(text: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '"')
	for c in transmute([]byte)text {
		switch c {
		case '"', '\\':
			strings.write_byte(&b, '\\')
			strings.write_byte(&b, c)
		case 0 ..< 0x20:
			fmt.sbprintf(&b, "\\u%04x", c)
		case:
			strings.write_byte(&b, c)
		}
	}
	strings.write_byte(&b, '"')
	return strings.to_string(b)
}
