// The lexer of docs/language.md, Lexical grammar: every token with its exact
// span, and the lexical diagnostics (01xx) of docs/diagnostics.md. It never
// stops at an error: each bad byte or literal gets its diagnostic and the
// lexing goes on, so one run reports every lexical error of the file.
package syntax

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"

Token_Kind :: enum u8 {
	End, // the end of the file, a point
	Newline,
	Comment,
	Ident,
	Int,
	Float,
	String,
	Attr, // #name
	Label, // .name
	Double_Colon,
	Colon,
	Comma,
	Semicolon,
	Open_Paren,
	Close_Paren,
	Open_Bracket,
	Close_Bracket,
	Open_Brace,
	Close_Brace,
	Arrow,
	Dashes,
	At,
	Plus,
	Minus,
	Star,
	Amp,
	Dot, // a . that joins two names
	Equals,
}

Token :: struct {
	kind:       Token_Kind,
	start, end: int, // bytes, the end not included
}

// The longest file v0 reads (E0902).
MAX_SOURCE :: 16 * 1024 * 1024

BOM :: "\xEF\xBB\xBF"

@(private = "file")
Lexer :: struct {
	source:      string,
	pos:         int,
	tokens:      [dynamic]Token,
	diagnostics: [dynamic]Diagnostic,
}

// Every token of source, ending with one End token, and the lexical
// diagnostics sorted. Everything is allocated in allocator.
lex :: proc(source: string, allocator := context.allocator) -> (tokens: []Token, diagnostics: []Diagnostic) {
	context.allocator = allocator
	l := Lexer{source = source, tokens = make([dynamic]Token), diagnostics = make([dynamic]Diagnostic)}
	check_bytes(&l)
	for l.pos < len(source) { lex_one(&l) }
	append(&l.tokens, Token{.End, len(source), len(source)})
	sort_diagnostics(l.diagnostics[:])
	return l.tokens[:], l.diagnostics[:]
}

// The checks of the file as bytes: a byte-order mark, invalid UTF-8 (once,
// at the first bad sequence), NUL bytes and carriage returns (once, with a
// fix that deletes them all). The lexer then passes over these bytes
// silently, so each mistake is said once.
@(private = "file")
check_bytes :: proc(l: ^Lexer) {
	s := l.source
	if strings.has_prefix(s, BOM) {
		report(l, .E0102, {0, 3}, {}, Fix{true, edits({{{0, 3}, ""}})})
		l.pos = 3
	}
	carriage_returns := make([dynamic]Edit)
	invalid := false
	for i := l.pos; i < len(s); {
		switch c := s[i]; {
		case c == 0:
			report(l, .E0104, {i, i + 1}, {})
			i += 1
		case c == '\r':
			append(&carriage_returns, Edit{{i, i + 1}, ""})
			i += 1
		case c < 0x80:
			i += 1
		case:
			_, size := utf8.decode_rune_in_string(s[i:])
			if size == 1 && !invalid {
				report(l, .E0101, {i, i + 1}, {})
				invalid = true
			}
			i += size
		}
	}
	if len(carriage_returns) > 0 {
		count := fmt.aprintf("%d", len(carriage_returns))
		report(l, .E0103, carriage_returns[0].span, {{"count", count}}, Fix{true, carriage_returns[:]})
	}
}

@(private = "file")
lex_one :: proc(l: ^Lexer) {
	s := l.source
	start := l.pos
	switch c := s[start]; c {
	case ' ', '\t', '\r', 0:
		l.pos += 1
	case '\n':
		token(l, .Newline, start + 1)
	case '"':
		lex_string(l)
	case '#':
		lex_marked(l, .Attr, "an attribute")
	case '.':
		if joins(l) {
			token(l, .Dot, start + 1)
		} else {
			lex_marked(l, .Label, "a label")
		}
	case ':':
		if at(s, start + 1, ':') {
			token(l, .Double_Colon, start + 2)
		} else {
			token(l, .Colon, start + 1)
		}
	case '-':
		switch {
		case strings.has_prefix(s[start:], "---"):
			token(l, .Dashes, start + 3)
		case at(s, start + 1, '>'):
			token(l, .Arrow, start + 2)
		case:
			token(l, .Minus, start + 1)
		}
	case '/':
		if at(s, start + 1, '/') {
			end := strings.index_byte(s[start:], '\n')
			token(l, .Comment, len(s) if end < 0 else start + end)
		} else {
			not_in_language(l, start)
		}
	case ',':
		token(l, .Comma, start + 1)
	case ';':
		token(l, .Semicolon, start + 1)
	case '(':
		token(l, .Open_Paren, start + 1)
	case ')':
		token(l, .Close_Paren, start + 1)
	case '[':
		token(l, .Open_Bracket, start + 1)
	case ']':
		token(l, .Close_Bracket, start + 1)
	case '{':
		token(l, .Open_Brace, start + 1)
	case '}':
		token(l, .Close_Brace, start + 1)
	case '@':
		token(l, .At, start + 1)
	case '+':
		token(l, .Plus, start + 1)
	case '*':
		token(l, .Star, start + 1)
	case '&':
		token(l, .Amp, start + 1)
	case '=':
		token(l, .Equals, start + 1)
	case '0' ..= '9':
		lex_number(l)
	case 'a' ..= 'z', 'A' ..= 'Z', '_':
		token(l, .Ident, ident_end(s, start))
	case 0x80 ..= 0xFF:
		r, size := utf8.decode_rune_in_string(s[start:])
		if size > 1 {
			report(l, .E0105, {start, start + size}, {{"char", fmt.aprintf("U+%04X", r)}})
		}
		l.pos += size
	case:
		not_in_language(l, start)
	}
}

// A # or a . and the name after it. A space between them is E0114, with the
// token still made, so the lexing goes on.
@(private = "file")
lex_marked :: proc(l: ^Lexer, kind: Token_Kind, what: string) {
	s := l.source
	start := l.pos
	name := start + 1
	for name < len(s) && (s[name] == ' ' || s[name] == '\t') { name += 1 }
	if name == len(s) || !is_ident_start(s[name]) {
		not_in_language(l, start)
		return
	}
	if name > start + 1 {
		report(l, .E0114, {start + 1, name}, {{"mark", s[start:start + 1]}, {"kind", what}}, Fix{true, edits({{{start + 1, name}, ""}})})
	}
	token(l, kind, ident_end(s, name))
}

// A number: decimal, 0x hexadecimal or 0b binary integers, and floats.
@(private = "file")
lex_number :: proc(l: ^Lexer) {
	s := l.source
	start := l.pos
	if s[start] == '0' && (at(s, start + 1, 'x') || at(s, start + 1, 'b')) {
		base := 16 if s[start + 1] == 'x' else 2
		end, separators := scan_digits(s, start + 2, base)
		if end == start + 2 {
			report(l, .E0109, {start, end}, {{"prefix", s[start:end]}})
		} else {
			check_separators(l, start, end, separators)
		}
		token(l, .Int, end)
		return
	}
	end, separators := scan_digits(s, start, 10)
	if !at(s, end, '.') {
		check_separators(l, start, end, separators)
		// The leading zero is judged on the digits alone, so that the fix that
		// deletes the separators does not bring it to light afterwards.
		digits, _ := strings.remove_all(s[start:end], "_")
		if len(digits) > 1 && digits[0] == '0' { leading_zero(l, start, end, digits) }
		token(l, .Int, end)
		return
	}
	// A float: the point, its digits, and an exponent when digits follow it.
	// A _ anywhere in it is a separator like an integer's, said once for all.
	end += 1
	fraction, more := scan_digits(s, end, 10)
	if fraction == end {
		report(l, .E0110, {start, end}, {{"text", s[start:end]}}, Fix{true, edits({{{end, end}, "0"}})})
	}
	end = fraction
	separators += more
	if at(s, end, 'e') || at(s, end, 'E') {
		digits := end + 1
		if at(s, digits, '+') || at(s, digits, '-') { digits += 1 }
		if digits < len(s) && is_digit(s[digits], 10) {
			end, more = scan_digits(s, digits, 10)
			separators += more
		}
	}
	check_separators(l, start, end, separators)
	token(l, .Float, end)
}

// The digits of base from i, with each _ that stands before a digit counted
// as a separator (E0108).
@(private = "file")
scan_digits :: proc(s: string, i: int, base: int) -> (end, separators: int) {
	end = i
	for end < len(s) {
		if is_digit(s[end], base) {
			end += 1
		} else if s[end] == '_' && end + 1 < len(s) && is_digit(s[end + 1], base) {
			separators += 1
			end += 1
		} else {
			break
		}
	}
	return
}

@(private = "file")
check_separators :: proc(l: ^Lexer, start, end, separators: int) {
	if separators == 0 { return }
	deletes := make([dynamic]Edit)
	for i in start ..< end {
		if l.source[i] == '_' { append(&deletes, Edit{{i, i + 1}, ""}) }
	}
	report(l, .E0108, {start, end}, {{"text", l.source[start:end]}}, Fix{true, deletes[:]})
}

// A decimal literal with a leading zero: octal or decimal is not known, so the
// note shows both spellings (the octal one as binary, which v0 has).
@(private = "file")
leading_zero :: proc(l: ^Lexer, start, end: int, digits: string) {
	text := l.source[start:end]
	decimal := strings.trim_left(digits, "0")
	if decimal == "" { decimal = "0" }
	note: string
	if strings.contains_any(digits, "89") {
		note = fmt.aprintf("as decimal, write %s", decimal)
	} else {
		bits := strings.builder_make()
		for digit in transmute([]byte)decimal {
			v := digit - '0'
			fmt.sbprintf(&bits, "%d%d%d", v >> 2, v >> 1 & 1, v & 1)
		}
		binary := strings.trim_left(strings.to_string(bits), "0")
		if binary == "" { binary = "0" }
		note = fmt.aprintf("as decimal, write %s; as octal, write 0b%s", decimal, binary)
	}
	report(l, .E0107, {start, end}, {{"text", text}})
	notes := make([]Note, 1)
	notes[0] = {{start, end}, note}
	l.diagnostics[len(l.diagnostics) - 1].notes = notes
}

// A string to its closing quote, checking escapes and control bytes. A string
// not closed on its line ends at the line's end (E0111).
@(private = "file")
lex_string :: proc(l: ^Lexer) {
	s := l.source
	start := l.pos
	i := start + 1
	for {
		if i >= len(s) || s[i] == '\n' {
			report(l, .E0111, {start, i}, {})
			break
		}
		c := s[i]
		if c == '"' {
			i += 1
			break
		}
		switch {
		case c == '\\':
			i = lex_escape(l, i)
		case c == '\r' || c == 0:
			// Said once for the file.
			i += 1
		case c < 0x20 || c == 0x7F:
			report(l, .E0113, {i, i + 1}, {{"hex", fmt.aprintf("0x%02X", c)}}, Fix{true, edits({{{i, i + 1}, fmt.aprintf("\\x%02X", c)}})})
			i += 1
		case:
			i += 1
		}
	}
	token(l, .String, i)
}

// The escape at i, a backslash; returns the byte after it.
@(private = "file")
lex_escape :: proc(l: ^Lexer, i: int) -> int {
	s := l.source
	if i + 1 >= len(s) || s[i + 1] < 0x20 || s[i + 1] == 0x7F {
		report(l, .E0112, {i, i + 1}, {{"escape", "\\"}})
		// A control byte after it is part of the bad escape; an LF ends the string.
		return i + 1 if i + 1 >= len(s) || s[i + 1] == '\n' else i + 2
	}
	switch s[i + 1] {
	case 'n', 't', 'r', '0', '\\', '"':
		return i + 2
	case 'x':
		end := i + 2
		for end < i + 4 && end < len(s) && is_digit(s[end], 16) { end += 1 }
		if end == i + 4 { return end }
		report(l, .E0112, {i, end}, {{"escape", s[i:end]}})
		return end
	}
	_, size := utf8.decode_rune_in_string(s[i + 1:])
	report(l, .E0112, {i, i + 1 + size}, {{"escape", s[i:i + 1 + size]}})
	return i + 1 + size
}

// E0106 for the byte at start: printable ones quoted, others as U+XXXX.
@(private = "file")
not_in_language :: proc(l: ^Lexer, start: int) {
	c := l.source[start]
	shown := fmt.aprintf("'%c'", c) if c > 0x20 && c < 0x7F else fmt.aprintf("U+%04X", c)
	report(l, .E0106, {start, start + 1}, {{"char", shown}})
	l.pos = start + 1
}

// A . joins two names when it stands straight after a name, a ) or a ].
@(private = "file")
joins :: proc(l: ^Lexer) -> bool {
	if len(l.tokens) == 0 { return false }
	last := l.tokens[len(l.tokens) - 1]
	return last.end == l.pos && (last.kind == .Ident || last.kind == .Close_Paren || last.kind == .Close_Bracket)
}

@(private = "file")
token :: proc(l: ^Lexer, kind: Token_Kind, end: int) {
	append(&l.tokens, Token{kind, l.pos, end})
	l.pos = end
}

@(private = "file")
report :: proc(l: ^Lexer, code: Code, span: Span, args: []Arg, fix: Maybe(Fix) = nil) {
	d := diagnostic(code, span, args)
	d.fix = fix
	append(&l.diagnostics, d)
}

edits :: proc(list: []Edit) -> []Edit {
	out := make([]Edit, len(list))
	copy(out, list)
	return out
}

@(private = "file")
at :: proc(s: string, i: int, c: byte) -> bool {
	return i < len(s) && s[i] == c
}

is_ident_start :: proc(c: byte) -> bool {
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c == '_'
}

ident_end :: proc(s: string, i: int) -> int {
	end := i
	for end < len(s) && (is_ident_start(s[end]) || is_digit(s[end], 10)) { end += 1 }
	return end
}

is_digit :: proc(c: byte, base: int) -> bool {
	switch base {
	case 2:
		return c == '0' || c == '1'
	case 10:
		return c >= '0' && c <= '9'
	}
	return c >= '0' && c <= '9' || c >= 'a' && c <= 'f' || c >= 'A' && c <= 'F'
}
