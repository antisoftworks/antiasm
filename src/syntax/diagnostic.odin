// Diagnostics as docs/diagnostics.md describes them: a code from the
// catalogue, an exact span, the values that fill the code's template, an
// optional fix of exact edits, and notes. Every diagnostic so far is an
// error. The codes of every stage are here, so that one renderer serves all.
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
	Resolve,
	Check,
	Verify,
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
	code:  Code,
	span:  Span,
	args:  []Arg,
	fix:   Maybe(Fix),
	notes: []Note,
}

// The codes aasm gives: this package's (lex, parse, and the tool's reading of
// files) and src/ir's (resolve, check, verify).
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
	E0301,
	E0302,
	E0303,
	E0304,
	E0305,
	E0309,
	E0310,
	E0311,
	E0312,
	E0501,
	E0502,
	E0503,
	E0504,
	E0505,
	E0506,
	E0508,
	E0510,
	E0511,
	E0517,
	E0518,
	E0519,
	E0524,
	E0525,
	E0526,
	E0528,
	E0529,
	E0601,
	E0602,
	E0603,
	E0604,
	E0605,
	E0701,
	E0702,
	E0703,
	E0704,
	E0705,
	E0706,
	E0707,
	E0708,
	E0709,
	E0714,
	E0901,
	E0902,
	E0905,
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
	.E0108 = {.Lex, "number literal {text} has a _ separator, not in v0"},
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
	.E0301 = {.Resolve, "unknown name {name}"},
	.E0302 = {.Resolve, "{name} is declared twice in module {module}"},
	.E0303 = {.Resolve, "{name} in {fn} repeats a top-level name of the module"},
	.E0304 = {.Resolve, "label {label} is declared twice in {fn}"},
	.E0305 = {.Resolve, "unknown label {label}"},
	.E0309 = {.Resolve, "unknown calling convention {conv}; it is win64, c or vectorcall"},
	.E0310 = {.Resolve, "#entry is on both {fn} and {other}"},
	.E0311 = {.Resolve, "the program has no #entry function"},
	.E0312 = {.Resolve, "{name} is declared twice in {fn}"},
	.E0501 = {.Check, "{op} needs one type: {a} is {ta}, {b} is {tb}"},
	.E0502 = {.Check, "{op} does not take {type}"},
	.E0503 = {.Check, "{cc} compares {kind} values, but {a} is {type}"},
	.E0504 = {.Check, "{value} does not fit {type}"},
	.E0505 = {.Check, "the destination of {op} must be a register"},
	.E0506 = {.Check, "{op} needs .wrap or .trap"},
	.E0508 = {.Check, "suffix {suffix} says nothing here"},
	.E0510 = {.Check, "unknown operation {op}"},
	.E0511 = {.Check, "{op} takes {expected} operands, {found} given"},
	.E0517 = {.Check, "{op} needs {dest} wider than {src}"},
	.E0518 = {.Check, "trunc needs {dest} narrower than {src}"},
	.E0519 = {.Check, "bitcast needs one width: {dest} is {td}, {src} is {ts}"},
	.E0524 = {.Verify, "{name} is read before it is written on some path"},
	.E0525 = {.Check, "{op} needs a u8 destination, {dest} is {type}"},
	.E0526 = {.Check, "the first operand of {op} must be a register"},
	.E0528 = {.Check, "shift count {count} is not below {width}, the width of {type}"},
	.E0529 = {.Check, "{op} by the constant 0 always traps"},
	.E0601 = {.Check, "{name} is {value}, which does not fit {type}"},
	.E0602 = {.Check, "{name} is not a constant and cannot be used in a constant expression"},
	.E0603 = {.Check, "constant cycle: {cycle}"},
	.E0604 = {.Check, "{name} is {type}, but {expected} is needed here"},
	.E0605 = {.Check, "{kind} literal where {type} is needed"},
	.E0701 = {.Verify, "result {name} is not written on every path to ret"},
	.E0702 = {.Check, "{fn} takes {expected} arguments, {found} given"},
	.E0703 = {.Check, "argument {index} of {fn} is {type}; parameter {param} is {ptype}"},
	.E0704 = {.Check, "{fn} gives {expected} results, {found} destinations given"},
	.E0705 = {.Check, "result {index} of {fn} is {type}; destination {dest} is {dtype}"},
	.E0706 = {.Check, "#entry function {fn} must take no parameters and return one u32"},
	.E0707 = {.Verify, "the body of {fn} can reach its end without ret"},
	.E0708 = {.Verify, "{fn} reads {region}, outside its #reads"},
	.E0709 = {.Verify, "{fn} writes {region}, outside its #writes"},
	.E0714 = {.Check, "region {name} is not a ptr parameter or a data name"},
	.E0901 = {.Lex, "cannot read {path}: {reason}"},
	.E0902 = {.Lex, "{path} is {size} bytes; v0 reads files up to 16 MiB"},
	.E0905 = {.Check, "{construct} is not supported by this aasm yet"},
}

// The diagnostic of code at span with args. Everything
// is allocated in allocator.
diagnostic :: proc(code: Code, span: Span, args: []Arg, allocator := context.allocator) -> Diagnostic {
	return {code = code, span = span, args = slice.clone(args, allocator)}
}

// The placeholder budget of the text form (docs/diagnostics.md): a value
// longer than PLACEHOLDER_LIMIT bytes keeps its first PLACEHOLDER_KEPT.
PLACEHOLDER_LIMIT :: 64
PLACEHOLDER_KEPT :: 48

// The template with each {name} replaced by the value of that arg. A value
// longer than PLACEHOLDER_LIMIT bytes is cut to its first
// PLACEHOLDER_KEPT bytes and marked, as the text form's budget asks.
fill :: proc(template: string, args: []Arg, allocator := context.allocator) -> string {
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
			if len(arg.value) > PLACEHOLDER_LIMIT {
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
