// Byte fixtures: machine code written as hex bytes, with the source of each
// encoding in comments.
//
//   # comment to the end of the line
//   B8 2A 00 00 00   # mov eax, 42
//   C3               # ret
package testing

import "core:strings"

// ok is false on anything that is not pairs of hex digits, and on a file with
// no bytes; line is then the 1-based line at fault.
parse_hex :: proc(text: string, allocator := context.allocator) -> (bytes: []byte, line: int, ok: bool) {
	out := make([dynamic]byte, allocator)
	rest := text
	for full in strings.split_lines_iterator(&rest) {
		line += 1
		code, _, _ := strings.partition(full, "#")
		for field in strings.fields_iterator(&code) {
			high, low: byte
			good := len(field) == 2
			if good {
				high, good = nibble(field[0])
			}
			if good {
				low, good = nibble(field[1])
			}
			if !good {
				delete(out)
				return nil, line, false
			}
			append(&out, high << 4 | low)
		}
	}
	if len(out) == 0 {
		delete(out)
		return nil, line, false
	}
	return out[:], 0, true
}

@(private = "file")
nibble :: proc(c: byte) -> (value: byte, ok: bool) {
	switch c {
	case '0' ..= '9':
		return c - '0', true
	case 'a' ..= 'f':
		return c - 'a' + 10, true
	case 'A' ..= 'F':
		return c - 'A' + 10, true
	}
	return 0, false
}

// An address that call_at writes into code before it runs it: the 8 bytes
// at place become where code is, plus offset.
Address :: struct {
	place:  int,
	offset: int,
}
