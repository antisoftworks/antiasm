// Exclusion markers (docs/QUALITY.md). A line comment whose text starts with
// "cover:" is a marker, and it must read exactly
//
//     // cover: off (REASON)
//
// with one of the accepted reasons. After code, it excludes that line; alone
// on its line, the next line with code. When that line's code ends with "{",
// the whole block to its closing "}" is excluded with it.
package cover

import "core:fmt"
import "core:strings"

// The only accepted reasons, as written in a marker.
REASONS := [?]string{"other platform", "allocation failure", "hardware fault"}

// Lines first to last, 1-based, both included.
Exclusion :: struct {
	first, last: int,
}

// A marker that is not right: its line and what is wrong, in the temp allocator.
Marker_Problem :: struct {
	line:    int,
	message: string,
}

@(private = "file")
Brace :: struct {
	line, offset: int,
}

@(private = "file")
Marker :: struct {
	line:      int,
	text:      string, // the comment's text after "//", trimmed
	after_code: bool,
}

// The lines source excludes, in the order of their markers, or the first
// marker that is wrong.
scan_markers :: proc(source: string, allocator := context.allocator) -> (exclusions: []Exclusion, problem: Marker_Problem) {
	context.allocator = context.temp_allocator
	// Per line, 1-based: where its last byte of code is (-1 for none), and
	// where the block its last "{" opens ends.
	last_code := make([dynamic]int)
	block_end := make([dynamic]int)
	append(&last_code, -1, -1)
	append(&block_end, 0, 0)
	open := make([dynamic]Brace)
	markers := make([dynamic]Marker)

	line := 1
	for i := 0; i < len(source); i += 1 {
		c := source[i]
		switch {
		case c == '\n':
			new_line(&line, &last_code, &block_end)
		case c == ' ' || c == '\t' || c == '\r':
		case c == '/' && i + 1 < len(source) && source[i + 1] == '/':
			end := strings.index_byte(source[i:], '\n')
			if end < 0 { end = len(source) - i }
			text := strings.trim_space(source[i + 2:i + end])
			if strings.has_prefix(text, "cover:") { append(&markers, Marker{line, text, last_code[line] >= 0}) }
			i += end - 1
		case c == '/' && i + 1 < len(source) && source[i + 1] == '*':
			i = skip_block_comment(source, i, &line, &last_code, &block_end)
		case:
			last_code[line] = i
			switch c {
			case '"', '\'', '`':
				i = skip_literal(source, i, &line, &last_code, &block_end)
			case '{':
				append(&open, Brace{line, i})
			case '}':
				brace, opened := pop_safe(&open)
				if opened && brace.line < line && last_code[brace.line] == brace.offset { block_end[brace.line] = line }
			}
		}
	}

	found := make([dynamic]Exclusion, allocator)
	for marker in markers {
		if message := check_marker(marker.text); message != "" {
			delete(found)
			return nil, {marker.line, message}
		}
		target := marker.line
		if !marker.after_code {
			target += 1
			for target < len(last_code) && last_code[target] < 0 { target += 1 }
			if target == len(last_code) {
				delete(found)
				return nil, {marker.line, "the marker has no code after it"}
			}
		}
		append(&found, Exclusion{target, max(target, block_end[target])})
	}
	return found[:], {}
}

// Whether a line is excluded.
excluded :: proc(exclusions: []Exclusion, line: int) -> bool {
	for e in exclusions {
		if line >= e.first && line <= e.last { return true }
	}
	return false
}

// What is wrong with a marker's text, or "".
@(private = "file")
check_marker :: proc(text: string) -> string {
	if !strings.has_prefix(text, "cover: off (") || !strings.has_suffix(text, ")") { return `a marker reads "// cover: off (REASON)"` }
	reason := text[len("cover: off ("):len(text) - 1]
	for known in REASONS {
		if reason == known { return "" }
	}
	return fmt.tprintf("unknown reason %q; the reasons are other platform, allocation failure and hardware fault", reason)
}

// Past a block comment, which may hold others; returns its last byte.
@(private = "file")
skip_block_comment :: proc(source: string, start: int, line: ^int, last_code, block_end: ^[dynamic]int) -> int {
	depth := 0
	i := start
	for ; i < len(source); i += 1 {
		switch {
		case source[i] == '\n':
			new_line(line, last_code, block_end)
		case strings.has_prefix(source[i:], "/*"):
			depth += 1
			i += 1
		case strings.has_prefix(source[i:], "*/"):
			depth -= 1
			i += 1
			if depth == 0 { return i }
		}
	}
	return i
}

// Past a string, raw string or rune literal; returns its closing quote. A
// raw string may span lines, and each line it spans holds code.
@(private = "file")
skip_literal :: proc(source: string, start: int, line: ^int, last_code, block_end: ^[dynamic]int) -> int {
	quote := source[start]
	i := start + 1
	for ; i < len(source) && source[i] != quote; i += 1 {
		switch {
		case source[i] == '\\' && quote != '`':
			i += 1
		case source[i] == '\n':
			new_line(line, last_code, block_end)
		}
		last_code[line^] = i
	}
	last_code[line^] = i
	return i
}

@(private = "file")
new_line :: proc(line: ^int, last_code, block_end: ^[dynamic]int) {
	line^ += 1
	append(last_code, -1)
	append(block_end, 0)
}
