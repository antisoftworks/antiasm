// Diagnostics as docs/diagnostics.md describes them: a code from the
// catalogue, an exact span, a message filled from the code's template, the
// values that filled it, an optional fix of exact edits, and notes. Every
// diagnostic of this package is an error.
package syntax

import "core:fmt"
import "core:slice"
import "core:strings"

// A range of bytes of the source, the end not included. start == end marks a
// point.
Span :: struct {
	start, end: int,
}

Stage :: enum u8 {
	Lex,
	Parse,
}

Arg :: struct {
	name, value: string,
}

Edit :: struct {
	span: Span,
	text: string,
}

Fix :: struct {
	certain: bool,
	edits:   []Edit,
}

Note :: struct {
	span:    Span,
	message: string,
}

Diagnostic :: struct {
	code:    Code,
	span:    Span,
	message: string,
	args:    []Arg,
	fix:     Maybe(Fix),
	notes:   []Note,
}

// The codes this package gives.
Code :: enum u8 {
	E0101,
	E0102,
	E0103,
	E0104,
	E0105,
	E0106,
	E0107,
	E0108,
	E0109,
	E0110,
	E0111,
	E0112,
	E0113,
	E0114,
	E0201,
	E0202,
	E0203,
	E0204,
	E0205,
	E0206,
	E0207,
	E0208,
	E0209,
	E0210,
	E0211,
	E0212,
	E0901,
	E0902,
}

Entry :: struct {
	stage:    Stage,
	template: string,
}

// Each code's stage and template, word for word as docs/diagnostics.md has
// them (the test syntax.catalogue holds the two to each other).
CATALOGUE := [Code]Entry {
	.E0101 = {.Lex, "file is not valid UTF-8"},
	.E0102 = {.Lex, "file starts with a byte-order mark"},
	.E0103 = {.Lex, "file has {count} carriage returns; lines end in LF"},
	.E0104 = {.Lex, "NUL byte in file"},
	.E0105 = {.Lex, "non-ASCII character {char} outside a string or comment"},
	.E0106 = {.Lex, "character {char} is not part of the language"},
	.E0107 = {.Lex, "decimal literal {text} has a leading zero"},
	.E0108 = {.Lex, "integer literal {text} has a _ separator, not in v0"},
	.E0109 = {.Lex, "{prefix} literal has no digits"},
	.E0110 = {.Lex, "float literal {text} needs a digit after the point"},
	.E0111 = {.Lex, "string is not closed before the end of the line"},
	.E0112 = {.Lex, "unknown escape {escape} in a string"},
	.E0113 = {.Lex, "control byte {hex} in a string"},
	.E0114 = {.Lex, "space after {mark} in {kind}"},
	.E0201 = {.Parse, "expected {expected}, found {found}"},
	.E0202 = {.Parse, "file must start with a module line"},
	.E0203 = {.Parse, "use line after a declaration; use lines follow the module line"},
	.E0204 = {.Parse, "{open} is not closed"},
	.E0205 = {.Parse, "{close} closes nothing"},
	.E0206 = {.Parse, "attribute {attr} is written twice"},
	.E0207 = {.Parse, "unknown attribute {attr}"},
	.E0208 = {.Parse, "attribute {attr} is not allowed on {kind}"},
	.E0209 = {.Parse, "L0 clause {clause} is out of order or repeated; order: in, out, scratch, clobber"},
	.E0210 = {.Parse, "{word} is a reserved word and cannot be a name"},
	.E0211 = {.Parse, "{word} is kept for a later version and is not in v0"},
	.E0212 = {.Parse, "call is not allowed in an L0 block in v0"},
	.E0901 = {.Lex, "cannot read {path}: {reason}"},
	.E0902 = {.Lex, "{path} is {size} bytes; v0 reads files up to 16 MiB"},
}

// The diagnostic of code at span, its message filled from args. Everything
// is allocated in allocator.
diagnostic :: proc(code: Code, span: Span, args: []Arg, allocator := context.allocator) -> Diagnostic {
	return {code = code, span = span, message = fill(CATALOGUE[code].template, args, false, allocator), args = slice.clone(args, allocator)}
}

// The placeholder budget of the text form (docs/diagnostics.md): a value
// longer than PLACEHOLDER_LIMIT bytes keeps its first PLACEHOLDER_KEPT.
PLACEHOLDER_LIMIT :: 64
PLACEHOLDER_KEPT :: 48

// The template with each {name} replaced by the value of that arg. A value
// longer than PLACEHOLDER_LIMIT bytes, when shorten, is cut to its first
// PLACEHOLDER_KEPT bytes and marked, as the text form's budget asks.
fill :: proc(template: string, args: []Arg, shorten: bool, allocator := context.allocator) -> string {
	out := strings.builder_make(allocator)
	rest := template
	for {
		open := strings.index_byte(rest, '{')
		if open < 0 { break }
		close := open + strings.index_byte(rest[open:], '}')
		strings.write_string(&out, rest[:open])
		name := rest[open + 1:close]
		for arg in args {
			if arg.name != name { continue }
			if shorten && len(arg.value) > PLACEHOLDER_LIMIT {
				fmt.sbprintf(&out, "%s...(+%d bytes)", arg.value[:PLACEHOLDER_KEPT], len(arg.value) - PLACEHOLDER_KEPT)
			} else {
				strings.write_string(&out, arg.value)
			}
		}
		rest = rest[close + 1:]
	}
	strings.write_string(&out, rest)
	return strings.to_string(out)
}

// Sorted by span start, then by code (docs/diagnostics.md, Order).
sort_diagnostics :: proc(list: []Diagnostic) {
	slice.stable_sort_by(list, proc(a, b: Diagnostic) -> bool {
		if a.span.start != b.span.start { return a.span.start < b.span.start }
		return a.code < b.code
	})
}
