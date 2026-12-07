// The text form of a diagnostic (docs/diagnostics.md, The text form): the
// header, the source line with marks under the span, the fix with the line as
// it reads after it, and the notes, within the budget and with a mark wherever
// something is left out.
package syntax

import "base:runtime"
import "core:fmt"
import "core:io"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"

// The widest echoed line, in display columns, ... marks included.
ECHO_WIDTH :: 100

// The most edits the text form shows, one line each, and the most bytes of
// edit text a fix may have in either form (docs/diagnostics.md, budgets).
FIX_EDITS :: 8
FIX_BYTES :: 512

// The most notes shown before the rest are counted.
NOTES_SHOWN :: 2

// The header and the marked source line of a diagnostic whose code is not one
// of this catalogue (the emit stage), its span on one line.
render_header :: proc(out: io.Writer, file, source, code, message: string, span: Span) {
	lines := index_lines(source)
	defer delete(lines.starts)
	line, col := position(lines, span.start)
	fmt.wprintf(out, "%s:%d:%d: error %s: %s\n", file, line, col, code, message)
	echo(out, len(fmt.tprint(line)), line, line_text(lines, line), col - 1, col - 1 + span.end - span.start, '^')
}

// Every diagnostic of a file in the text form, written to out as it is made.
// file is shown as the command line named it, with / on every system. A
// diagnostic's scratch memory goes once it is written, so a run of millions
// of them takes the memory of one.
render :: proc(out: io.Writer, file, source: string, diagnostics: []Diagnostic) {
	lines := index_lines(source)
	defer delete(lines.starts)
	scratch: runtime.Arena
	defer runtime.arena_destroy(&scratch)
	context.temp_allocator = runtime.arena_allocator(&scratch)
	for d in diagnostics {
		kept := runtime.arena_temp_begin(&scratch)
		text := strings.builder_make(context.temp_allocator)
		render_one(strings.to_writer(&text), file, lines, d)
		io.write_string(out, strings.to_string(text))
		runtime.arena_temp_end(kept)
	}
}

@(private = "file")
render_one :: proc(out: io.Writer, file: string, lines: Lines, d: Diagnostic) {
	line, col := position(lines, d.span.start)
	fmt.wprintf(out, "%s:%d:%d: error %v: %s\n", file, line, col, d.code, fill(CATALOGUE[d.code].template, d.args, context.temp_allocator))
	// A file the tool could not read has no lines to show.
	if d.code == .E0901 || d.code == .E0902 { return }

	last, last_col := position(lines, max(d.span.start, d.span.end - 1))
	shown := last
	fix, has_fix := d.fix.?
	if has_fix && len(fix.edits) == 1 && !over_budget(fix) {
		edit_line, _ := position(lines, fix.edits[0].span.start)
		shown = max(shown, edit_line)
	}
	gutter := len(fmt.tprint(shown))

	if last == line {
		echo(out, gutter, line, line_text(lines, line), col - 1, col - 1 + d.span.end - d.span.start, '^')
	} else {
		first := line_text(lines, line)
		echo(out, gutter, line, first, col - 1, len(first), '^')
		if last - line > 1 { fmt.wprintf(out, "%*s | ... %d lines ...\n", gutter, "", last - line - 1) }
		echo(out, gutter, last, line_text(lines, last), 0, last_col, '^')
	}

	if has_fix { render_fix(out, file, lines, d, fix, gutter) }

	for note, i in d.notes {
		if i == NOTES_SHOWN {
			fmt.wprintf(out, "note: +%d more (aasm explain %v --at %s:%d:%d)\n", len(d.notes) - NOTES_SHOWN, d.code, file, line, col)
			break
		}
		note_line, note_col := position(lines, note.span.start)
		fmt.wprintf(out, "note: %s:%d:%d: %s\n", file, note_line, note_col, note.message)
	}
}

@(private = "file")
over_budget :: proc(fix: Fix) -> bool {
	return len(fix.edits) > FIX_EDITS || edit_bytes(fix) > FIX_BYTES
}

@(private)
edit_bytes :: proc(fix: Fix) -> int {
	total := 0
	for e in fix.edits { total += len(e.text) }
	return total
}

@(private = "file")
render_fix :: proc(out: io.Writer, file: string, lines: Lines, d: Diagnostic, fix: Fix, gutter: int) {
	label := "fix" if fix.certain else "maybe"
	if over_budget(fix) {
		line, col := position(lines, d.span.start)
		fmt.wprintf(out, "%s: %d edits, %d bytes, not shown: aasm fix %s --code %v --at %d:%d\n", label, len(fix.edits), edit_bytes(fix), file, d.code, line, col)
		return
	}
	if len(fix.edits) > 1 {
		fmt.wprintf(out, "%s: %d edits\n", label, len(fix.edits))
		for e in fix.edits { fmt.wprintf(out, "  %s\n", describe(lines, e)) }
		return
	}
	e := fix.edits[0]
	fmt.wprintf(out, "%s: %s\n", label, describe(lines, e))
	line, col := position(lines, e.span.start)
	before := line_text(lines, line)
	if e.text == "" {
		// A delete: the line before it, - under the bytes that go.
		echo(out, gutter, line, before, col - 1, min(len(before), e.span.end - (e.span.start - (col - 1))), '-')
		return
	}
	// One edit alone stays on its line: what spans lines is a fix of several.
	end_line, end_col := position(lines, e.span.end)
	rest := line_text(lines, end_line)[end_col - 1:]
	after := strings.concatenate({before[:col - 1], e.text, rest}, context.temp_allocator)
	echo(out, gutter, line, after, col - 1, min(len(after), col - 1 + len(e.text)), '+')
}

// An edit on one line: insert "TEXT" at L:C, delete L:C-L:C, or replace
// L:C-L:C with "TEXT".
@(private = "file")
describe :: proc(lines: Lines, e: Edit) -> string {
	line, col := position(lines, e.span.start)
	end_line, end_col := position(lines, e.span.end)
	text := quote(transmute([]byte)e.text, context.temp_allocator)
	switch {
	case e.span.start == e.span.end:
		return fmt.tprintf("insert %s at %d:%d", text, line, col)
	case e.text == "":
		return fmt.tprintf("delete %d:%d-%d:%d", line, col, end_line, end_col)
	}
	return fmt.tprintf("replace %d:%d-%d:%d with %s", line, col, end_line, end_col, text)
}

// One cell of an echoed line: what it shows and the byte it comes from.
@(private = "file")
Cell :: struct {
	shown: string,
	from:  int,
}

// "N | TEXT" and "  | MARKS" with mark under the bytes from..to of text (one
// mark at from when they are equal). A tab is four columns, and a byte that
// would not show (a control, invalid UTF-8) shows as U+FFFD. A line wider
// than ECHO_WIDTH is cut to a window around from, with ... at each end cut.
@(private = "file")
echo :: proc(out: io.Writer, gutter, number: int, text: string, from, to: int, mark: byte) {
	// Only characters near from can show, so a long line costs no more than a
	// short one: ECHO_WIDTH characters each side are at least as many cells as
	// the window holds, so a side clipped here is a side the window cuts.
	lo, hi := from, from
	for _ in 0 ..< ECHO_WIDTH {
		if lo > 0 { lo -= 1 }
		for lo > 0 && text[lo] & 0xC0 == 0x80 { lo -= 1 }
		if hi < len(text) { hi += 1 }
		for hi < len(text) && text[hi] & 0xC0 == 0x80 { hi += 1 }
	}
	cells := make([dynamic]Cell, context.temp_allocator)
	for i := lo; i < hi; {
		c := text[i]
		size := 1
		shown := "�"
		switch {
		case c == '\t':
			for _ in 0 ..< 4 { append(&cells, Cell{" ", i}) }
			i += 1
			continue
		case c >= 0x80:
			r: rune
			r, size = utf8.decode_rune_in_string(text[i:hi])
			// The C1 controls and the byte-order mark show nothing of their own.
			if size > 1 && r > 0x9F && r != 0xFEFF { shown = text[i:i + size] }
		case c >= 0x20 && c != 0x7F:
			shown = text[i:i + 1]
		}
		append(&cells, Cell{shown, i})
		i += size
	}

	// The cells marked: first up to, not including, past.
	first := len(cells)
	past := len(cells)
	for cell, i in cells {
		if cell.from >= from && first == len(cells) { first = i }
		if cell.from >= to && past == len(cells) { past = i }
	}
	past = max(past, first + 1)

	window_start, window_end := 0, len(cells)
	if len(cells) > ECHO_WIDTH {
		window_start = max(0, first - 30)
		if window_start == 0 {
			window_end = ECHO_WIDTH - 3
		} else if len(cells) - window_start <= ECHO_WIDTH - 3 {
			window_start = len(cells) - (ECHO_WIDTH - 3)
		} else {
			window_end = window_start + ECHO_WIDTH - 6
		}
	}

	fmt.wprintf(out, "%*d | ", gutter, number)
	if window_start > 0 { io.write_string(out, "...") }
	for cell in cells[window_start:window_end] { io.write_string(out, cell.shown) }
	if window_end < len(cells) { io.write_string(out, "...") }
	io.write_byte(out, '\n')

	fmt.wprintf(out, "%*s | ", gutter, "")
	if window_start > 0 { io.write_string(out, "   ") }
	for i in window_start ..< min(past, window_end + 1) {
		io.write_byte(out, mark if i >= first else ' ')
	}
	io.write_byte(out, '\n')
}

// The source and where each of its lines starts, found once, so that the
// work of a position is a binary search, not a walk from the first byte:
// a file with millions of diagnostics renders in time that grows with them.
@(private)
Lines :: struct {
	source: string,
	starts: []int,
}

@(private)
index_lines :: proc(source: string) -> Lines {
	starts := make([dynamic]int, 0, 64)
	append(&starts, 0)
	for c, i in transmute([]byte)source {
		if c == '\n' { append(&starts, i + 1) }
	}
	return {source, starts[:]}
}

// The line and column, both from 1, of the byte at offset.
@(private)
position :: proc(lines: Lines, offset: int) -> (line, col: int) {
	// The last line that starts at or before offset.
	i, found := slice.binary_search(lines.starts, offset)
	if !found { i -= 1 }
	return i + 1, offset - lines.starts[i] + 1
}

// Line number, without its LF.
@(private = "file")
line_text :: proc(lines: Lines, number: int) -> string {
	end := len(lines.source) if number == len(lines.starts) else lines.starts[number] - 1
	return lines.source[lines.starts[number - 1]:end]
}
