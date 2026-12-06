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
	branches:  []Branch, // the conditional jumps in the runs, by rva
	landings:  []Landing, // of their ways, by rva
	undecoded: u32, // with Cannot_Decode, the rva of the code our decoder cannot read
	stops:     int, // at breakpoints of ours
}

// Where a run of code starts, from the image's base, and its bytes.
Breakpoint :: struct {
	rva, size: u32,
}

// Calls of the debugger a test makes fail, to see that what follows is right,
// as SQLite's tests do with its file system calls. Most cannot fail on their
// own while the program runs under the debugger; placing the stubs can, where
// the address space beside the image is full.
Fault :: enum u8 {
	Write_Code, // putting the breakpoints in
	Write_Stubs, // putting the moved jumps in the stubs
	Restore_Code, // putting a byte back under a breakpoint reached
	Read_Registers, // of the thread stopped there
	Write_Registers, // moving that thread back onto the byte
	Place_Stubs, // reserving the stubs beside the traced program's image
	Place_Child_Stubs, // reserving them beside the image of a program it starts
	Read_Child_Code, // reading the code of a program it starts, which fails when its image is smaller
	Put_Back_Code, // putting a moved jump's instructions back in the image, after a fault in the stubs
	Put_Back_Registers, // moving the thread that faulted there back onto the instruction in the image
}
Faults :: bit_set[Fault;u16]

Trace_Error :: enum u8 {
	None,
	Cannot_Start,
	Cannot_Set_Breakpoints,
	Cannot_Resume,
	Cannot_Read_Output,
	Out_Of_Memory,
	Cannot_Decode,
	Unsupported,
}

TRACE_ERROR_TEXT := [Trace_Error]string {
	.None                   = "no error",
	.Cannot_Start           = "the program cannot be started under the debugger",
	.Cannot_Set_Breakpoints = "the breakpoints cannot be set in the program's code",
	.Cannot_Resume          = "a thread cannot go on after its breakpoint",
	.Cannot_Read_Output     = "what the program wrote cannot be read",
	.Out_Of_Memory          = "there is no memory for the breakpoints",
	.Cannot_Decode          = "the counted code holds bytes our decoder does not read as whole instructions",
	.Unsupported            = "line coverage runs on Windows x64; Linux and macOS come with their ports",
}

// A line with code in a counted file, whether all of its code ran, and its
// conditional jumps.
Line_State :: struct {
	line:  u32,
	hit:   bool,
	jumps: []Jump_State,
}

// A conditional jump that did not go every way that counts: it was never
// reached, or it went only one way.
Missed_Branch :: struct {
	line: u32,
	how:  Missed_How,
}

Missed_How :: enum u8 {
	Never_Reached,
	Never_Jumped,
	Always_Jumped,
}

MISSED_HOW_TEXT := [Missed_How]string {
	.Never_Reached = "never reached",
	.Never_Jumped  = "never jumped",
	.Always_Jumped = "always jumped",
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
	branches:  int, // ways of the conditional jumps of those lines that count
	branches_hit: int,
	missed_branches: []Missed_Branch, // by line
	not_gated: bool, // measured, but a missed line or branch does not fail the run
	owed:      bool, // its branches are owed (BRANCHES_OWED): when every line counts, a missed one does not fail the run, and none missed does
}

Report :: struct {
	files:                        []File_Report, // the gated ones first, each group by path
	lines, hit:                   int, // of the gated files
	branches, branches_hit:       int, // of the gated files
	excluded:                     int,
	not_gated_lines, not_gated_hit: int,
	not_gated_branches, not_gated_branches_hit: int,
	owed_files, owed_branches, owed_branches_hit: int, // of the gated files whose branches are owed, not in branches
	paid:                         int, // files whose branches are owed and all ran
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

// The files whose branches were not all taken when branches began to count,
// as their tests were written for lines: until their stories take each way,
// a run of every line reports their missed branches without failing, and
// fails once all ran, until the file is taken off (docs/DECISIONS.md D21).
// The lines a change makes count all their branches, here too.
BRANCHES_OWED := [?]string {
	"src/cover/changed.odin",
	"src/cover/command.odin",
	"src/cover/marker.odin",
	"src/cover/report.odin",
	"src/cover/trace_windows.odin",
	"src/debug/pdb/lines.odin",
	"src/debug/pdb/msf.odin",
	"src/format/pe/pe.odin",
	"src/ir/command.odin",
	"src/ir/interp/interp.odin",
	"src/ir/lower.odin",
	"src/ir/verify.odin",
	"src/process/process_windows.odin",
	"src/syntax/format.odin",
	"src/syntax/lexer.odin",
	"src/syntax/parse.odin",
	"src/syntax/render.odin",
	"src/target/x64/decode/decode.odin",
	"src/target/x64/encode.odin",
	"src/target/x64/win64/lower.odin",
	"src/testing/build.odin",
	"src/toolchain/build.odin",
	"src/toolchain/pin.odin",
}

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

// The procedures, the ranges of the line table, that hold code at points,
// each once, by rva.
procedures_of :: proc(ranges: []pdb.Range, points: []Breakpoint) -> []pdb.Range {
	held := make([dynamic]pdb.Range, context.temp_allocator)
	at := 0
	for range in ranges {
		for at < len(points) && points[at].rva < range.rva { at += 1 }
		// No point is at or past this range: none holds one past it either.
		if at == len(points) { break }
		holds := points[at].rva - range.rva < range.size
		if holds && (len(held) == 0 || held[len(held) - 1] != range) { append(&held, range) }
	}
	return held[:]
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
// which no test reaches without a crash, so it does not count. A line's
// conditional jumps are those in its code: where the linker folded the same
// code of two procedures into one, both lines hold the jumps in it.
line_states :: proc(table: pdb.Table, chosen: []string, points: []Breakpoint, trace: Trace) -> map[string][]Line_State {
	context.allocator = context.temp_allocator
	ran := make(map[string]map[u32]^Line_Code)
	for line in table.lines {
		path := chosen[line.file]
		if path == "" { continue }
		index, _ := find(points, line.rva)
		if trace.trap[index] { continue }
		lines := ran[path] or_else make(map[u32]^Line_Code)
		code := lines[line.line] or_else new_clone(Line_Code{hit = true})
		code.hit &&= trace.hit[index]
		// Two runs of one line can be the same code, folded.
		add: for branch in branches_in(trace.branches, line.rva, line.size) {
			for jump in code.jumps {
				if jump.rva == branch.rva { continue add }
			}
			append(&code.jumps, jump_state(branch, points, trace))
		}
		lines[line.line] = code
		ran[path] = lines
	}
	states := make(map[string][]Line_State)
	for path, lines in ran {
		list := make([dynamic]Line_State, 0, len(lines))
		for line, code in lines { append(&list, Line_State{line, code.hit, code.jumps[:]}) }
		slice.sort_by(list[:], proc(a, b: Line_State) -> bool { return a.line < b.line })
		states[path] = list[:]
	}
	return states
}

@(private = "file")
Line_Code :: struct {
	hit:   bool,
	jumps: [dynamic]Jump_State,
}

// The report on the states, with each file's exclusions, and on the trace.
// With changed.only, lines the change did not make are left out, and a file
// with none left is not listed.
//
// The branches of the files owed lists are owed (BRANCHES_OWED), unless only
// changed lines count.
collect :: proc(states: map[string][]Line_State, exclusions: map[string][]Exclusion, trace: Trace, table: pdb.Table, chosen: []string, changed := Changed{}, owed: []string = nil) -> Report {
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
		file := File_Report{path = path, not_gated = strings.has_prefix(path, NOT_GATED), owed = !changed.only && slice.contains(owed, path)}
		missed := make([dynamic]Line_Range)
		missed_branches := make([dynamic]Missed_Branch)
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
			for jump in state.jumps {
				file.branches += card(jump.counts)
				file.branches_hit += card(jump.ran)
				switch {
				case jump.ran == jump.counts:
				case jump.ran == {}:
					append(&missed_branches, Missed_Branch{state.line, .Never_Reached})
				case .Jumped in jump.ran:
					append(&missed_branches, Missed_Branch{state.line, .Always_Jumped})
				case:
					append(&missed_branches, Missed_Branch{state.line, .Never_Jumped})
				}
			}
		}
		file.missed = missed[:]
		file.missed_branches = missed_branches[:]
		if changed.only && file.lines + file.excluded == 0 { continue }
		if file.not_gated {
			report.not_gated_lines += file.lines
			report.not_gated_hit += file.hit
			report.not_gated_branches += file.branches
			report.not_gated_branches_hit += file.branches_hit
		} else if file.owed {
			report.lines += file.lines
			report.hit += file.hit
			report.owed_files += 1
			report.owed_branches += file.branches
			report.owed_branches_hit += file.branches_hit
			if paid_off(file) { report.paid += 1 }
		} else {
			report.lines += file.lines
			report.hit += file.hit
			report.branches += file.branches
			report.branches_hit += file.branches_hit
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
	return location(table, chosen, crash.rva, crash.in_image, crash.address)
}

// FILE:LINE of the line whose code holds rva, when the address is in the
// image; else the address.
@(private = "file")
location :: proc(table: pdb.Table, chosen: []string, rva: u32, in_image: bool, address: u64) -> string {
	if line, found := pdb.lookup(table, rva); found && in_image {
		file := chosen[line.file]
		if file == "" { file = forward(table.files[line.file]) }
		return fmt.tprintf("%s:%d", file, line.line)
	}
	return fmt.tprintf("0x%X", address)
}

// What a trace's error says; for code our decoder cannot read, where it is.
trace_problem :: proc(err: Trace_Error, trace: Trace, table: pdb.Table, chosen: []string) -> string {
	if err != .Cannot_Decode { return TRACE_ERROR_TEXT[err] }
	return fmt.tprintf("%s, at %s (rva 0x%X)", TRACE_ERROR_TEXT[err], location(table, chosen, trace.undecoded, true, u64(trace.undecoded)), trace.undecoded)
}

// 0 when the tests passed, nothing crashed, every gated line and branch that
// counts ran, and no file still owes branches that all ran; else 1. Nothing
// measured does not pass: with every line counted, one gated line must have
// been; with only the changed ones, a change may have none, but the chosen
// files must have code.
exit_status :: proc(report: Report) -> int {
	counted := report.measured if report.changed else report.lines > 0
	all_ran := report.hit == report.lines && report.branches_hit == report.branches && report.paid == 0
	return 0 if report.exit_code == 0 && !report.timed_out && !report.crashed && counted && all_ran else 1
}

// file owes branches and took them all: it is to come off BRANCHES_OWED.
@(private = "file")
paid_off :: proc(file: File_Report) -> bool {
	return file.owed && file.branches_hit == file.branches
}

DEFAULT_BUDGET :: 1024

@(private = "file")
gated_files :: proc(report: Report) -> (count: int) {
	for file in report.files {
		if !file.not_gated { count += 1 }
	}
	return
}

// "HIT of TOTAL WHAT (PERCENT)", TOTAL not 0.
@(private = "file")
share :: proc(hit, total: int, what: string) -> string {
	tenths := hit * 1000 / total
	return fmt.tprintf("%d of %d %s (%d.%d%%)", hit, total, what, tenths / 10, tenths % 10)
}

// The report as text: what was counted, how the tests went, a crash, what was
// measured but not gated, the branches owed, then each file with missed lines
// or branches: the ranges of lines it missed, and the line of each conditional
// jump that did not go every way; and each file that owes branches and took
// them all. Within budget bytes (0 for no limit), files that do not fit are
// counted on a last line.
write_text :: proc(out: io.Writer, report: Report, budget: int) {
	head := strings.builder_make(context.temp_allocator)
	kind := "changed lines" if report.changed else "lines"
	if report.lines > 0 {
		branches := share(report.branches_hit, report.branches, "branches") if report.branches > 0 else "no branches"
		fmt.sbprintfln(&head, "cover: %s, %s in %d files, %d excluded", share(report.hit, report.lines, kind), branches, gated_files(report), report.excluded)
	} else {
		fmt.sbprintfln(&head, "cover: no %s with code in %d files, %d excluded", kind, gated_files(report), report.excluded)
	}
	if report.timed_out {
		fmt.sbprintln(&head, "tests: stopped at the time limit")
	} else {
		fmt.sbprintfln(&head, "tests: exit %d: %s", i32(report.exit_code), report.summary)
	}
	if report.crashed { fmt.sbprintfln(&head, "crash: exception 0x%08X at %s", report.crash_code, report.crash_at) }
	if report.not_gated_lines > 0 { fmt.sbprintfln(&head, "not gated: %d of %d %s and %d of %d branches of the test suites ran", report.not_gated_hit, report.not_gated_lines, kind, report.not_gated_branches_hit, report.not_gated_branches) }
	if report.owed_files > 0 { fmt.sbprintfln(&head, "owed: %d of %d branches of %d files ran (BRANCHES_OWED)", report.owed_branches_hit, report.owed_branches, report.owed_files) }

	entries := make([dynamic]string, context.temp_allocator)
	for file in report.files {
		paid := paid_off(file)
		if len(file.missed) == 0 && len(file.missed_branches) == 0 && !paid { continue }
		entry := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&entry, "%s:", file.path)
		if len(file.missed) > 0 { fmt.sbprintf(&entry, " %d of %d missed:", file.lines - file.hit, file.lines) }
		for missed, i in file.missed {
			fmt.sbprint(&entry, ", " if i > 0 else " ", missed.first, sep = "")
			if missed.last != missed.first { fmt.sbprintf(&entry, "-%d", missed.last) }
		}
		if len(file.missed) > 0 && len(file.missed_branches) > 0 { strings.write_byte(&entry, ';') }
		if len(file.missed_branches) > 0 { fmt.sbprintf(&entry, " %d of %d branches missed:", file.branches - file.branches_hit, file.branches) }
		for missed, i in file.missed_branches {
			fmt.sbprintf(&entry, "%s%d %s", ", " if i > 0 else " ", missed.line, MISSED_HOW_TEXT[missed.how])
		}
		if file.not_gated { strings.write_string(&entry, " (not gated)") }
		if paid {
			strings.write_string(&entry, "; every branch ran: take it off BRANCHES_OWED" if len(file.missed) > 0 else " every branch ran: take it off BRANCHES_OWED")
		} else if file.owed {
			strings.write_string(&entry, " (branches owed)")
		}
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
MORE :: "... %d more files with missed lines or branches (--budget 0 shows them all)"

// The report as one JSON object, cut as the text is: "omitted" counts the
// files with missed lines that did not fit. A file that owes branches and
// took them all is listed too.
write_json :: proc(out: io.Writer, report: Report, budget: int) {
	head := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&head, `{{"changed":%v,"lines":%d,"hit":%d,"branches":%d,"branches_hit":%d,"excluded":%d,"files":%d,`, report.changed, report.lines, report.hit, report.branches, report.branches_hit, report.excluded, gated_files(report))
	fmt.sbprintf(&head, `"not_gated":{{"lines":%d,"hit":%d,"branches":%d,"branches_hit":%d}},`, report.not_gated_lines, report.not_gated_hit, report.not_gated_branches, report.not_gated_branches_hit)
	fmt.sbprintf(&head, `"owed":{{"files":%d,"branches":%d,"branches_hit":%d,"paid":%d}},`, report.owed_files, report.owed_branches, report.owed_branches_hit, report.paid)
	fmt.sbprintf(&head, `"tests":{{"exit":%d,"timed_out":%v,"summary":%s}},"crash":`, i32(report.exit_code), report.timed_out, quoted(report.summary))
	if report.crashed {
		fmt.sbprintf(&head, `{{"code":%d,"at":%s}}`, report.crash_code, quoted(report.crash_at))
	} else {
		strings.write_string(&head, "null")
	}
	strings.write_string(&head, `,"missed":[`)

	entries := make([dynamic]string, context.temp_allocator)
	for file in report.files {
		if len(file.missed) == 0 && len(file.missed_branches) == 0 && !paid_off(file) { continue }
		entry := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&entry, `{{"file":%s,"gated":%v,"owed":%v,"lines":%d,"hit":%d,"branches":%d,"branches_hit":%d,"missed":[`, quoted(file.path), !file.not_gated, file.owed, file.lines, file.hit, file.branches, file.branches_hit)
		for missed, i in file.missed {
			fmt.sbprintf(&entry, "%s[%d,%d]", "," if i > 0 else "", missed.first, missed.last)
		}
		strings.write_string(&entry, `],"missed_branches":[`)
		for missed, i in file.missed_branches {
			fmt.sbprintf(&entry, `%s[%d,"%s"]`, "," if i > 0 else "", missed.line, MISSED_HOW_TEXT[missed.how])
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
