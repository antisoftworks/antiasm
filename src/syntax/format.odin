// `aasm fmt`: the one canonical layout of docs/language.md, The canonical
// layout. The formatter reads the file by the grammar, writing each line in
// its canonical form as it goes. It works on the syntax alone, with no name
// resolution. Comments are kept: a comment at the end of a line stays at the
// end of the line its code ends up on (when two would share one line, the
// earlier one goes above it), and a comment line stays above the line that
// follows it, at that line's indentation.
package syntax

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

// The canonical text of source, or the diagnostics that stop it: the lexical
// ones, or else those of the grammar. Everything is allocated in allocator.
format :: proc(source: string, allocator := context.allocator) -> (text: string, diagnostics: []Diagnostic) {
	context.allocator = allocator
	all, lexical := lex(source)
	if len(lexical) > 0 { return "", lexical }
	f := Formatter{source = source, fresh = true, header_end = -1}
	split(&f, all)
	read_file(&f)
	if len(f.diagnostics) > 0 {
		sort_diagnostics(f.diagnostics[:])
		return "", f.diagnostics[:]
	}
	return assemble(&f), nil
}

// What a code token carries of the lines and comments before and after it.
@(private = "file")
Around :: struct {
	line_break: bool, // a line ends between the code before it and this token
	blank:      bool, // a blank line stands right before it
	comments:   []Comment, // the comment lines before it
	trailing:   Span, // a comment after it on its line; empty when none
}

@(private = "file")
Comment :: struct {
	span:  Span,
	blank: bool, // a blank line stands before it
}

// One line of the output, with the comment lines that go above it.
@(private = "file")
Line :: struct {
	indent:     int,
	blank:      bool, // a blank line before it, or before the first comment above it
	tight:      bool, // no blank lines among its comments
	above:      [dynamic]Comment_Line,
	code_blank: bool, // a blank line between the comments above and the code
	taken:      bool, // a token was read into it
	text:       strings.Builder,
	comment:    string, // at the end of the line
}

@(private = "file")
Comment_Line :: struct {
	text:  string,
	blank: bool,
}

@(private = "file")
Formatter :: struct {
	source:         string,
	tokens:         []Token, // the code: no newlines or comments; the last is End
	around:         []Around,
	pos:            int,
	fresh:          bool, // at the start of a source line
	breaks_ignored: int, // above 0 where a newline is whitespace
	opens:          [dynamic]Token, // the brackets open now, innermost last
	lines:          [dynamic]Line,
	line:           Line,
	diagnostics:    [dynamic]Diagnostic,
	decl:           Token, // the name of the declaration being read (End when none)
	header_end:     int, // the byte after the module and use lines; -1 with no module line
}

@(private = "file")
Item :: enum u8 {
	Header, // the module and use lines
	Single, // a constant or a data declaration, one line
	Multi,
}

// The words that are never names (language.md, Reserved words).
@(private = "file")
RESERVED := [?]string {
	"module", "use", "import", "fn", "layout", "nil", "call",
	"u8", "u16", "u32", "u64", "i8", "i16", "i32", "i64", "f32", "f64", "ptr", "v128", "v256", "v512",
	"x64", "a64",
}

// The x64 registers with names of their own; r8..r15, xmm, ymm, zmm and k are
// numbered (is_register).
@(private = "file")
REGISTERS := [?]string {
	"rax", "rbx", "rcx", "rdx", "rsi", "rdi", "rbp", "rsp",
	"eax", "ebx", "ecx", "edx", "esi", "edi", "ebp", "esp",
	"ax", "bx", "cx", "dx", "si", "di", "bp", "sp",
	"al", "bl", "cl", "dl", "sil", "dil", "bpl", "spl", "ah", "bh", "ch", "dh", "rip",
}

@(private = "file")
SCALAR_TYPES := [?]string{"u8", "u16", "u32", "u64", "i8", "i16", "i32", "i64", "f32", "f64", "ptr"}

@(private = "file")
KEPT := [?]string{"template", "if", "else", "while", "struct", "union", "enum", "true", "false"}

@(private = "file")
REG_TYPES := [?]string{"u8", "u16", "u32", "u64", "i8", "i16", "i32", "i64", "f32", "f64", "ptr", "v128", "v256", "v512"}

// The contract attributes in their canonical order (rule 9).
@(private = "file")
CONTRACT := [?]string{"entry", "export", "reads", "writes", "align", "cpu", "fp", "clobber"}

// Every attribute of the grammar.
@(private = "file")
ATTRIBUTES := [?]string{"entry", "export", "reads", "writes", "align", "cpu", "fp", "clobber", "size"}

@(private = "file")
CLAUSES := [?]string{"in", "out", "scratch", "clobber"}

// The code tokens, each with the newlines and comments around it.
@(private = "file")
split :: proc(f: ^Formatter, all: []Token) {
	tokens := make([dynamic]Token)
	around := make([dynamic]Around)
	comments := make([dynamic]Comment)
	newlines := 0
	broke := false
	for t in all {
		#partial switch t.kind {
		case .Newline:
			newlines += 1
			broke = true
		case .Comment:
			if newlines == 0 && len(tokens) > 0 {
				around[len(around) - 1].trailing = {t.start, t.end}
			} else {
				append(&comments, Comment{{t.start, t.end}, newlines >= 2})
			}
			newlines = 0
		case:
			append(&tokens, t)
			append(&around, Around{line_break = broke, blank = newlines >= 2, comments = slice.clone(comments[:])})
			clear(&comments)
			newlines = 0
			broke = false
		}
	}
	f.tokens = tokens[:]
	f.around = around[:]
}

@(private = "file")
read_file :: proc(f: ^Formatter) {
	if word(f) == "module" {
		open_line(f, 0, false, true)
		if module_line(f) {
			for word(f) == "use" {
				open_line(f, 0, false, true)
				if !use_line(f) { recover(f) }
			}
			last := f.tokens[f.pos - 1].end
			newline := strings.index_byte(f.source[last:], '\n')
			f.header_end = len(f.source) if newline < 0 else last + newline + 1
		} else {
			recover(f)
		}
	} else {
		fail(f, .E0202, token_span(f), {})
	}

	previous := Item.Header
	for kind(f) != .End {
		if word(f) == "use" {
			misplaced_use(f)
			continue
		}
		item := item_kind(f)
		blank := previous != .Single || item != .Single || blank_before(f)
		f.decl = {}
		open_line(f, 0, blank, false)
		if !top_decl(f) { recover(f) }
		previous = item
	}

	// The comments after the last declaration.
	open_line(f, 0, blank_before(f), false)
	take(f)
	if len(f.line.above) > 0 { append(&f.lines, f.line) }
}

@(private = "file")
module_line :: proc(f: ^Formatter) -> bool {
	take(f)
	put(f, "module ")
	name(f, true) or_return
	return end_of_line(f)
}

@(private = "file")
use_line :: proc(f: ^Formatter) -> bool {
	take(f)
	put(f, "use ")
	name(f, true) or_return
	put(f, " ")
	string_literal(f, "a path") or_return
	return end_of_line(f)
}

// A use line after a declaration: E0203, with the fix that moves it up.
@(private = "file")
misplaced_use :: proc(f: ^Formatter) {
	first := f.tokens[f.pos]
	line_start := first.start
	for line_start > 0 && f.source[line_start - 1] != '\n' { line_start -= 1 }
	open_line(f, 0, false, true)
	// The declaration before it was read whole: an error here is not in it.
	f.decl = {}
	if !use_line(f) {
		recover(f)
		return
	}
	last := f.tokens[f.pos - 1].end
	newline := strings.index_byte(f.source[last:], '\n')
	next_line := len(f.source) if newline < 0 else last + newline + 1
	moved := f.source[line_start:next_line]
	if newline < 0 { moved = strings.concatenate({moved, "\n"}) }
	fix: Maybe(Fix)
	if f.header_end >= 0 {
		fix = Fix{true, edits({{{f.header_end, f.header_end}, moved}, {{line_start, next_line}, ""}})}
	}
	fail(f, .E0203, {first.start, last}, {}, fix)
}

@(private = "file")
item_kind :: proc(f: ^Formatter) -> Item {
	if f.tokens[f.pos].kind != .Ident || f.tokens[f.pos + 1].kind != .Double_Colon { return .Multi }
	third := f.tokens[f.pos + 2]
	if third.kind != .Ident { return .Multi }
	w := text(f, third)
	return .Single if w == "rodata" || w == "data" || is_scalar_type(w) else .Multi
}

@(private = "file")
top_decl :: proc(f: ^Formatter) -> bool {
	if word(f) == "import" { return import_decl(f) }
	if kind(f) != .Ident || kind_after(f) != .Double_Colon { return unexpected(f, "a declaration") }
	f.decl = f.tokens[f.pos]
	name(f, true) or_return
	take(f)
	put(f, " :: ")
	switch w := word(f); {
	case w == "layout":
		return layout_decl(f)
	case w == "fn":
		return fn_decl(f)
	case w == "rodata" || w == "data":
		return data_decl(f)
	case is_scalar_type(w):
		take(f)
		put(f, w)
		put(f, " ")
		value(f) or_return
		return end_of_line(f)
	}
	return unexpected(f, "a declaration")
}

@(private = "file")
import_decl :: proc(f: ^Formatter) -> bool {
	take(f)
	// The import is named by its NAME, for the note an error in it gets.
	if kind(f) == .Ident { f.decl = f.tokens[f.pos] }
	put(f, "import ")
	name(f, true) or_return
	put(f, " ")
	string_literal(f, "a library") or_return
	put(f, " ")
	open_brace(f) or_return
	lines_until_close(f, 1, import_entry) or_return
	return close_brace(f, 0)
}

@(private = "file")
import_entry :: proc(f: ^Formatter) -> bool {
	name(f, true) or_return
	expect(f, .Double_Colon, "::") or_return
	put(f, " :: ")
	if word(f) != "fn" { return unexpected(f, "fn") }
	take(f)
	put(f, "fn ")
	string_literal(f, "a calling convention") or_return
	put(f, " ")
	params(f) or_return
	if kind(f) == .Arrow {
		take(f)
		put(f, " -> ")
		reg_type(f) or_return
	}
	return end_of_line(f)
}

@(private = "file")
layout_decl :: proc(f: ^Formatter) -> bool {
	take(f)
	put(f, "layout ")
	attribute_named(f, "#size") or_return
	value(f) or_return
	put(f, " ")
	attribute_named(f, "#align") or_return
	value(f) or_return
	put(f, " ")
	open_brace(f) or_return
	lines_until_close(f, 1, field) or_return
	return close_brace(f, 0)
}

@(private = "file")
field :: proc(f: ^Formatter) -> bool {
	name(f, true) or_return
	expect(f, .Colon, ":") or_return
	put(f, ": ")
	mem_type(f) or_return
	expect(f, .At, "@") or_return
	put(f, " @")
	value(f) or_return
	expect(f, .Comma, ",") or_return
	put(f, ",")
	return end_of_line(f)
}

@(private = "file")
data_decl :: proc(f: ^Formatter) -> bool {
	put(f, text(f, take(f)))
	if kind(f) == .Attr {
		if text(f, f.tokens[f.pos]) != "#align" { return wrong_attribute(f, "data") }
		take(f)
		put(f, " #align ")
		value(f) or_return
	}
	put(f, " ")
	switch w := word(f); {
	case kind(f) == .String:
		string_literal(f, "") or_return
	case w == "zero":
		take(f)
		put(f, "zero ")
		value(f) or_return
	case is_scalar_type(w):
		take(f)
		put(f, w)
		put(f, " ")
		if kind(f) == .Open_Bracket {
			open_group(f, .Open_Bracket, "[") or_return
			list(f, value) or_return
			close_group(f, .Close_Bracket, ", or ]", "]") or_return
		} else {
			value(f) or_return
		}
	case:
		return unexpected(f, "a data value")
	}
	return end_of_line(f)
}

@(private = "file")
fn_decl :: proc(f: ^Formatter) -> bool {
	take(f)
	put(f, "fn")
	f.breaks_ignored += 1
	if kind(f) == .String {
		convention := quote(unquote(f, take(f)))
		if convention != `"c"` {
			put(f, " ")
			put(f, convention)
			put(f, " ")
		}
	}
	params(f) or_return
	if kind(f) == .Arrow {
		take(f)
		put(f, " -> ")
		open_group(f, .Open_Paren, "(") or_return
		list(f, param) or_return
		close_group(f, .Close_Paren, ", or )", ")") or_return
	}
	own_line := kind(f) == .Attr
	if own_line {
		append(&f.lines, f.line)
		attributes(f) or_return
		open_line(f, 1, false, true)
	}
	#partial switch kind(f) {
	case .Dashes:
		take(f)
		put(f, "---" if own_line else " ---")
		f.breaks_ignored -= 1
		return end_of_line(f)
	case .Open_Bracket, .Open_Brace:
		if !own_line { put(f, " ") }
		if kind(f) == .Open_Bracket {
			open_group(f, .Open_Bracket, "[") or_return
			list(f, local) or_return
			close_group(f, .Close_Bracket, ", or ]", "]") or_return
			put(f, " ")
		}
		open_brace(f) or_return
		lines_until_close(f, 1, l1_line) or_return
		return close_brace(f, 0)
	}
	return unexpected(f, "--- or {")
}

// The attributes of a function, each on its own line, in canonical order.
@(private = "file")
attributes :: proc(f: ^Formatter) -> bool {
	found: [len(CONTRACT)]Line
	has: [len(CONTRACT)]bool
	for kind(f) == .Attr {
		first := f.tokens[f.pos]
		index, known := slice.linear_search(CONTRACT[:], text(f, first)[1:])
		if !known { return wrong_attribute(f, "a function") }
		before := f.tokens[f.pos - 1].end
		starts_line := f.around[f.pos].line_break
		open_line(f, 1, false, true)
		attribute(f, index) or_return
		if has[index] {
			last := f.tokens[f.pos - 1].end
			fix: Maybe(Fix)
			if strings.to_string(found[index].text) == strings.to_string(f.line.text) {
				// On a line of its own the whole line goes, its LF too.
				from, to := before, last
				if starts_line {
					from = first.start
					for f.source[from - 1] != '\n' { from -= 1 }
					if to < len(f.source) && f.source[to] == '\n' { to += 1 }
				}
				fix = Fix{true, edits({{{from, to}, ""}})}
			}
			return fail(f, .E0206, {first.start, last}, {{"attr", text(f, first)}}, fix)
		}
		found[index] = f.line
		has[index] = true
	}
	for line, i in found {
		if has[i] { append(&f.lines, line) }
	}
	return true
}

@(private = "file")
attribute :: proc(f: ^Formatter, index: int) -> bool {
	put(f, text(f, take(f)))
	switch CONTRACT[index] {
	case "export":
		if kind(f) == .String {
			put(f, " ")
			string_literal(f, "") or_return
		}
	case "reads", "writes":
		put(f, " ")
		if w := word(f); w == "none" || w == "any" {
			put(f, text(f, take(f)))
			return true
		}
		return list(f, region)
	case "align":
		put(f, " ")
		return list(f, align_item)
	case "cpu":
		put(f, " ")
		return list(f, any_name)
	case "fp":
		put(f, " ")
		if w := word(f); w != "strict" && w != "reassociate" { return unexpected(f, "strict or reassociate") }
		put(f, text(f, take(f)))
	case "clobber":
		put(f, " ")
		return list(f, clobber)
	}
	return true
}

// A region: a name, and the bytes of it in [ ] when the [ is written
// straight after the name.
@(private = "file")
region :: proc(f: ^Formatter) -> bool {
	any_name(f) or_return
	if kind(f) != .Open_Bracket || f.tokens[f.pos].start != f.tokens[f.pos - 1].end { return true }
	open_group(f, .Open_Bracket, "[") or_return
	value(f) or_return
	expect(f, .Colon, ":") or_return
	put(f, " : ")
	value(f) or_return
	return close_group(f, .Close_Bracket, "]", "]")
}

@(private = "file")
align_item :: proc(f: ^Formatter) -> bool {
	any_name(f) or_return
	put(f, " ")
	return value(f)
}

@(private = "file")
clobber :: proc(f: ^Formatter) -> bool {
	any_name(f) or_return
	if kind(f) == .Dot {
		take(f)
		put(f, ".")
		return any_name(f)
	}
	return true
}

@(private = "file")
params :: proc(f: ^Formatter) -> bool {
	open_group(f, .Open_Paren, "(") or_return
	if kind(f) != .Close_Paren { list(f, param) or_return }
	return close_group(f, .Close_Paren, ", or )", ")")
}

@(private = "file")
param :: proc(f: ^Formatter) -> bool {
	name(f, true) or_return
	expect(f, .Colon, ":") or_return
	put(f, ": ")
	return reg_type(f)
}

@(private = "file")
local :: proc(f: ^Formatter) -> bool {
	name(f, true) or_return
	expect(f, .Colon, ":") or_return
	put(f, ": ")
	if word(f) == "slot" {
		take(f)
		put(f, "slot ")
		return mem_type(f)
	}
	return reg_type(f)
}

@(private = "file")
reg_type :: proc(f: ^Formatter) -> bool {
	w := word(f)
	if !slice.contains(REG_TYPES[:], w) { return unexpected(f, "a register type") }
	put(f, text(f, take(f)))
	return true
}

@(private = "file")
mem_type :: proc(f: ^Formatter) -> bool {
	if kind(f) == .Open_Bracket {
		open_group(f, .Open_Bracket, "[") or_return
		value(f) or_return
		close_group(f, .Close_Bracket, "]", "]") or_return
		return mem_type(f)
	}
	if kind(f) != .Ident { return unexpected(f, "a type") }
	put(f, text(f, take(f)))
	return true
}

@(private = "file")
l1_line :: proc(f: ^Formatter) -> bool {
	return body_line(f, false)
}

@(private = "file")
l0_line :: proc(f: ^Formatter) -> bool {
	return body_line(f, true)
}

// A label line, an L0 block, or an instruction.
@(private = "file")
body_line :: proc(f: ^Formatter, in_l0: bool) -> bool {
	if kind(f) == .Label {
		f.line.indent -= 1
		put(f, text(f, take(f)))
		expect(f, .Colon, ":") or_return
		put(f, ":")
		return end_of_line(f)
	}
	if !in_l0 && word(f) == "x64" { return l0_block(f) }
	if word(f) == "call" {
		if in_l0 { return fail(f, .E0212, token_span(f), {}) }
		return call(f)
	}
	if kind(f) != .Ident { return unexpected(f, "an operation") }
	put(f, text(f, take(f)))
	for kind(f) == .Dot {
		take(f)
		put(f, ".")
		any_name(f) or_return
	}
	if !at_line_end(f) {
		put(f, " ")
		list(f, operand) or_return
	}
	return end_of_line(f)
}

@(private = "file")
call :: proc(f: ^Formatter) -> bool {
	take(f)
	put(f, "call ")
	if kind(f) == .Open_Paren {
		open_group(f, .Open_Paren, "(") or_return
		list(f, any_name) or_return
		close_group(f, .Close_Paren, ", or )", ")") or_return
		expect(f, .Comma, ",") or_return
		put(f, ", ")
	} else if kind(f) == .Ident && kind_after(f) == .Comma {
		any_name(f) or_return
		take(f)
		put(f, ", ")
	}
	any_name(f) or_return
	if kind(f) == .Dot {
		take(f)
		put(f, ".")
		any_name(f) or_return
	}
	open_group(f, .Open_Paren, "(") or_return
	if kind(f) != .Close_Paren { list(f, operand) or_return }
	close_group(f, .Close_Paren, ", or )", ")") or_return
	return end_of_line(f)
}

@(private = "file")
Clause :: struct {
	token:      Token,
	order:      int,
	start, end: int, // its text in the line
}

@(private = "file")
l0_block :: proc(f: ^Formatter) -> bool {
	take(f)
	put(f, "x64 ")
	open_group(f, .Open_Bracket, "[") or_return
	clauses := make([dynamic]Clause)
	for {
		order, known := slice.linear_search(CLAUSES[:], word(f))
		if !known { return unexpected(f, "in, out, scratch or clobber") }
		first := take(f)
		start := strings.builder_len(f.line.text)
		put(f, CLAUSES[order])
		put(f, " ")
		list(f, clobber if order == 3 else bind) or_return
		append(&clauses, Clause{first, order, start, strings.builder_len(f.line.text)})
		if kind(f) != .Semicolon { break }
		take(f)
		put(f, "; ")
	}
	last := f.tokens[f.pos - 1].end
	close_group(f, .Close_Bracket, "; or ]", "]") or_return

	for i in 1 ..< len(clauses) {
		if clauses[i].order > clauses[i - 1].order { continue }
		bad := clauses[i].token
		seen: [len(CLAUSES)]bool
		repeated := false
		for c in clauses {
			repeated ||= seen[c.order]
			seen[c.order] = true
		}
		fix: Maybe(Fix)
		// No fix when a comment stands among the clauses: it would be lost.
		if !repeated && !strings.contains(f.source[clauses[0].token.start:last], "//") {
			from := clauses[0].token.start
			slice.sort_by(clauses[:], proc(a, b: Clause) -> bool { return a.order < b.order })
			line := strings.to_string(f.line.text)
			parts := make([]string, len(clauses))
			for c, j in clauses { parts[j] = line[c.start:c.end] }
			fix = Fix{true, edits({{{from, last},strings.join(parts, "; ")}})}
		}
		return fail(f, .E0209, {bad.start, bad.end}, {{"clause", text(f, bad)}}, fix)
	}
	put(f, " ")
	open_brace(f) or_return
	lines_until_close(f, 2, l0_line) or_return
	return close_brace(f, 1)
}

@(private = "file")
bind :: proc(f: ^Formatter) -> bool {
	any_name(f) or_return
	if kind(f) == .Equals {
		take(f)
		put(f, " = ")
		return any_name(f)
	}
	return true
}

@(private = "file")
operand :: proc(f: ^Formatter) -> bool {
	#partial switch kind(f) {
	case .Open_Bracket:
		open_group(f, .Open_Bracket, "[") or_return
		expression(f, true) or_return
		return close_group(f, .Close_Bracket, "]", "]")
	case .Amp:
		take(f)
		put(f, "&")
		return any_name(f)
	case .Label:
		put(f, text(f, take(f)))
		return true
	}
	return value(f)
}

@(private = "file")
value :: proc(f: ^Formatter) -> bool {
	return expression(f, false)
}

// An expression; in a memory operand (rule 19) a written *1 is dropped and
// + - is written -.
@(private = "file")
expression :: proc(f: ^Formatter, memory: bool) -> bool {
	term(f, memory) or_return
	for {
		#partial switch kind(f) {
		case .Plus:
			take(f)
			if memory && kind(f) == .Minus {
				take(f)
				put(f, " - ")
			} else {
				put(f, " + ")
			}
		case .Minus:
			take(f)
			put(f, " - ")
		case:
			return true
		}
		term(f, memory) or_return
	}
}

@(private = "file")
term :: proc(f: ^Formatter, memory: bool) -> bool {
	unary(f, memory) or_return
	for kind(f) == .Star {
		take(f)
		if memory && kind(f) == .Int && is_one(text(f, f.tokens[f.pos])) {
			take(f)
			continue
		}
		put(f, "*")
		unary(f, memory) or_return
	}
	return true
}

@(private = "file")
unary :: proc(f: ^Formatter, memory: bool) -> bool {
	if kind(f) == .Minus {
		take(f)
		put(f, "-")
	}
	#partial switch kind(f) {
	case .Int:
		put(f, canonical_int(text(f, take(f))))
	case .Float:
		put(f, text(f, take(f)))
	case .Ident:
		w := text(f, take(f))
		put(f, w)
		if (w == "len" || w == "size_of" || w == "align_of") && kind(f) == .Open_Paren {
			open_group(f, .Open_Paren, "(") or_return
			any_name(f) or_return
			return close_group(f, .Close_Paren, ")", ")")
		}
		if kind(f) == .Dot {
			take(f)
			put(f, ".")
			return any_name(f)
		}
	case .Open_Paren:
		open_group(f, .Open_Paren, "(") or_return
		expression(f, memory) or_return
		return close_group(f, .Close_Paren, ")", ")")
	case:
		return unexpected(f, "a value")
	}
	return true
}

// A name; declared ones are checked against the reserved words.
@(private = "file")
name :: proc(f: ^Formatter, declared: bool) -> bool {
	if kind(f) != .Ident { return unexpected(f, "a name") }
	t := f.tokens[f.pos]
	w := text(f, t)
	if declared && (slice.contains(RESERVED[:], w) || is_register(w)) {
		return fail(f, .E0210, {t.start, t.end}, {{"word", w}})
	}
	if declared && slice.contains(KEPT[:], w) {
		return fail(f, .E0211, {t.start, t.end}, {{"word", w}})
	}
	put(f, text(f, take(f)))
	return true
}

@(private = "file")
any_name :: proc(f: ^Formatter) -> bool {
	return name(f, false)
}

@(private = "file")
string_literal :: proc(f: ^Formatter, expected: string) -> bool {
	if kind(f) != .String { return unexpected(f, expected) }
	put(f, quote(unquote(f, take(f))))
	return true
}

// An attribute the declaration does not take: E0208 when the grammar knows it,
// else E0207, with the one known attribute one letter away as a likely fix.
@(private = "file")
wrong_attribute :: proc(f: ^Formatter, on: string) -> bool {
	t := f.tokens[f.pos]
	written := text(f, t)
	if slice.contains(ATTRIBUTES[:], written[1:]) {
		return fail(f, .E0208, {t.start, t.end}, {{"attr", written}, {"kind", on}})
	}
	near := ""
	count := 0
	for known in ATTRIBUTES {
		if one_edit(written[1:], known) {
			near = known
			count += 1
		}
	}
	fix: Maybe(Fix)
	if count == 1 { fix = Fix{false, edits({{{t.start, t.end}, strings.concatenate({"#", near})}})} }
	return fail(f, .E0207, {t.start, t.end}, {{"attr", written}}, fix)
}

@(private = "file")
attribute_named :: proc(f: ^Formatter, written: string) -> bool {
	if kind(f) != .Attr || text(f, f.tokens[f.pos]) != written { return unexpected(f, written) }
	take(f)
	put(f, written)
	put(f, " ")
	return true
}

@(private = "file")
list :: proc(f: ^Formatter, item: proc(f: ^Formatter) -> bool) -> bool {
	item(f) or_return
	for kind(f) == .Comma {
		take(f)
		put(f, ", ")
		item(f) or_return
	}
	return true
}

@(private = "file")
open_group :: proc(f: ^Formatter, open: Token_Kind, written: string) -> bool {
	if kind(f) != open { return unexpected(f, written) }
	append(&f.opens, take(f))
	f.breaks_ignored += 1
	put(f, written)
	return true
}

@(private = "file")
close_group :: proc(f: ^Formatter, close: Token_Kind, expected, written: string) -> bool {
	if kind(f) != close { return unexpected(f, expected) }
	take(f)
	pop(&f.opens)
	f.breaks_ignored -= 1
	put(f, written)
	return true
}

// A { that opens lines: it ends its own line, and a function's header.
@(private = "file")
open_brace :: proc(f: ^Formatter) -> bool {
	if kind(f) != .Open_Brace { return unexpected(f, "{") }
	append(&f.opens, take(f))
	f.breaks_ignored = 0
	put(f, "{")
	return end_of_line(f)
}

@(private = "file")
close_brace :: proc(f: ^Formatter, indent: int) -> bool {
	open_line(f, indent, false, true)
	take(f)
	pop(&f.opens)
	put(f, "}")
	return end_of_line(f)
}

// Lines read by read until the }, which stays unread. A run of blank lines
// becomes one, and none starts the lines.
@(private = "file")
lines_until_close :: proc(f: ^Formatter, indent: int, read: proc(f: ^Formatter) -> bool) -> bool {
	first := true
	for kind(f) != .Close_Brace {
		if kind(f) == .End { return unexpected(f, "}") }
		open_line(f, indent, !first && blank_before(f), false)
		read(f) or_return
		first = false
	}
	return true
}

@(private = "file")
expect :: proc(f: ^Formatter, want: Token_Kind, expected: string) -> bool {
	if kind(f) != want { return unexpected(f, expected) }
	take(f)
	return true
}

// The diagnostic for what stands where expected should: E0205 for a closing
// bracket with nothing open to close, E0204 when an open bracket cannot be
// closed any more, else E0201.
@(private = "file")
unexpected :: proc(f: ^Formatter, expected: string) -> bool {
	t := f.tokens[f.pos]
	k := kind(f)
	found := text(f, t)
	span := Span{t.start, t.end}
	// The end of a line or of the file is shown just after the last token.
	if k == .End || k == .Newline {
		found = "the end of the file" if k == .End else "the end of the line"
		after := f.tokens[max(f.pos - 1, 0)].end
		span = {after, after}
	}
	closes := k == .Close_Paren || k == .Close_Bracket || k == .Close_Brace
	if closes {
		matched := false
		for open in f.opens {
			matched ||= opener(k) == open.kind
		}
		if !matched { return fail(f, .E0205, span, {{"close", found}}) }
	}
	if len(f.opens) > 0 {
		inner := f.opens[len(f.opens) - 1]
		mismatch := closes && opener(k) != inner.kind
		cut := (k == .Open_Brace || k == .Dashes) && inner.kind != .Open_Brace
		if k == .End || mismatch || cut {
			note := make([]Note, 1)
			note[0] = {{inner.start, inner.end}, "opened here"}
			fail(f, .E0204, span, {{"open", text(f, inner)}})
			f.diagnostics[len(f.diagnostics) - 1].notes = note
			return false
		}
	}
	return fail(f, .E0201, span, {{"expected", expected}, {"found", found}})
}

@(private = "file")
opener :: proc(close: Token_Kind) -> Token_Kind {
	#partial switch close {
	case .Close_Paren:
		return .Open_Paren
	case .Close_Bracket:
		return .Open_Bracket
	}
	return .Open_Brace
}

// After an error, the reading goes on at the next declaration: a line that
// starts with a name and ::, or with import or use. The declaration left is
// said once, as a note.
@(private = "file")
recover :: proc(f: ^Formatter) {
	if f.decl.kind == .Ident {
		d := &f.diagnostics[len(f.diagnostics) - 1]
		notes := make([dynamic]Note)
		append(&notes, ..d.notes)
		append(&notes, Note{{f.decl.start, f.decl.end}, fmt.aprintf("rest of %s not checked", text(f, f.decl))})
		d.notes = notes[:]
	}
	start := f.pos
	for f.tokens[f.pos].kind != .End {
		if f.pos > start && starts_declaration(f) { break }
		f.pos += 1
	}
	clear(&f.opens)
	f.breaks_ignored = 0
	f.fresh = true
}

@(private = "file")
starts_declaration :: proc(f: ^Formatter) -> bool {
	t := f.tokens[f.pos]
	if t.kind != .Ident || t.start > 0 && f.source[t.start - 1] != '\n' { return false }
	w := text(f, t)
	return f.tokens[f.pos + 1].kind == .Double_Colon || w == "import" || w == "use"
}

@(private = "file")
fail :: proc(f: ^Formatter, code: Code, span: Span, args: []Arg, fix: Maybe(Fix) = nil) -> bool {
	d := diagnostic(code, span, args)
	d.fix = fix
	append(&f.diagnostics, d)
	return false
}

// The kind of the next token, or Newline where a line ends and that counts.
@(private = "file")
kind :: proc(f: ^Formatter) -> Token_Kind {
	k := f.tokens[f.pos].kind
	if k != .End && !f.fresh && f.breaks_ignored == 0 && f.around[f.pos].line_break { return .Newline }
	return k
}

// The kind of the token after the next, both on one line.
@(private = "file")
kind_after :: proc(f: ^Formatter) -> Token_Kind {
	if f.around[f.pos + 1].line_break { return .Newline }
	return f.tokens[f.pos + 1].kind
}

@(private = "file")
at_line_end :: proc(f: ^Formatter) -> bool {
	k := kind(f)
	return k == .Newline || k == .End
}

@(private = "file")
end_of_line :: proc(f: ^Formatter) -> bool {
	if !at_line_end(f) { return unexpected(f, "the end of the line") }
	append(&f.lines, f.line)
	f.fresh = true
	return true
}

@(private = "file")
word :: proc(f: ^Formatter) -> string {
	if kind(f) != .Ident { return "" }
	return text(f, f.tokens[f.pos])
}

@(private = "file")
text :: proc(f: ^Formatter, t: Token) -> string {
	return f.source[t.start:t.end]
}

@(private = "file")
token_span :: proc(f: ^Formatter) -> Span {
	t := f.tokens[f.pos]
	return {t.start, t.end}
}

@(private = "file")
blank_before :: proc(f: ^Formatter) -> bool {
	a := f.around[f.pos]
	return a.comments[0].blank if len(a.comments) > 0 else a.blank
}

@(private = "file")
open_line :: proc(f: ^Formatter, indent: int, blank, tight: bool) {
	f.line = Line{indent = indent, blank = blank, tight = tight, above = make([dynamic]Comment_Line), text = strings.builder_make()}
}

// Takes the next token into the line, with its comments.
@(private = "file")
take :: proc(f: ^Formatter) -> Token {
	t := f.tokens[f.pos]
	a := f.around[f.pos]
	if t.kind != .End { f.pos += 1 }
	f.fresh = false
	leading := !f.line.taken
	f.line.taken = true
	for c, i in a.comments {
		append(&f.line.above, Comment_Line{comment_text(f, c.span), leading && i > 0 && !f.line.tight && c.blank})
	}
	if leading && len(a.comments) > 0 { f.line.code_blank = !f.line.tight && a.blank }
	if a.trailing.end > a.trailing.start {
		if f.line.comment != "" { append(&f.line.above, Comment_Line{f.line.comment, false}) }
		f.line.comment = comment_text(f, a.trailing)
	}
	return t
}

@(private = "file")
comment_text :: proc(f: ^Formatter, span: Span) -> string {
	return strings.trim_right(f.source[span.start:span.end], " \t")
}

@(private = "file")
put :: proc(f: ^Formatter, s: string) {
	strings.write_string(&f.line.text, s)
}

@(private = "file")
assemble :: proc(f: ^Formatter) -> string {
	out := strings.builder_make()
	for line in f.lines {
		for c, i in line.above {
			write_line(&out, line.blank if i == 0 else c.blank, line.indent, c.text, "")
		}
		if strings.builder_len(line.text) > 0 {
			write_line(&out, line.code_blank if len(line.above) > 0 else line.blank, line.indent, strings.to_string(line.text), line.comment)
		}
	}
	return strings.to_string(out)
}

@(private = "file")
write_line :: proc(out: ^strings.Builder, blank: bool, indent: int, text, comment: string) {
	if blank && strings.builder_len(out^) > 0 { strings.write_byte(out, '\n') }
	for _ in 0 ..< indent { strings.write_byte(out, '\t') }
	strings.write_string(out, text)
	if comment != "" {
		strings.write_byte(out, ' ')
		strings.write_string(out, comment)
	}
	strings.write_byte(out, '\n')
}

// The bytes a string literal stands for; the lexer has checked its escapes.
@(private = "file")
unquote :: proc(f: ^Formatter, t: Token) -> []byte {
	s := f.source[t.start + 1:t.end - 1]
	out := make([dynamic]byte)
	for i := 0; i < len(s); i += 1 {
		if s[i] != '\\' {
			append(&out, s[i])
			continue
		}
		i += 1
		switch s[i] {
		case 'n':
			append(&out, '\n')
		case 't':
			append(&out, '\t')
		case 'r':
			append(&out, '\r')
		case '0':
			append(&out, 0)
		case 'x':
			value, _ := strconv.parse_uint(s[i + 1:i + 3], 16)
			append(&out, byte(value))
			i += 2
		case:
			append(&out, s[i])
		}
	}
	return out[:]
}

// bytes as a string literal in canonical spelling (rule 20), with its quotes.
quote :: proc(bytes: []byte, allocator := context.allocator) -> string {
	out := strings.builder_make(allocator)
	strings.write_byte(&out, '"')
	strings.write_string(&out, escape(bytes, allocator))
	strings.write_byte(&out, '"')
	return strings.to_string(out)
}

// bytes with the escapes of the language's strings: printable ASCII and valid
// UTF-8 as they are, \n \t \r \0 \\ \" for those, \xHH for any other byte.
escape :: proc(bytes: []byte, allocator := context.allocator) -> string {
	out := strings.builder_make(allocator)
	for i := 0; i < len(bytes); {
		c := bytes[i]
		switch {
		case c == '\n':
			strings.write_string(&out, `\n`)
		case c == '\t':
			strings.write_string(&out, `\t`)
		case c == '\r':
			strings.write_string(&out, `\r`)
		case c == 0:
			strings.write_string(&out, `\0`)
		case c == '\\':
			strings.write_string(&out, `\\`)
		case c == '"':
			strings.write_string(&out, `\"`)
		case c >= 0x80:
			_, size := utf8.decode_rune(bytes[i:])
			if size > 1 {
				strings.write_bytes(&out, bytes[i:i + size])
				i += size
				continue
			}
			fmt.sbprintf(&out, `\x%02X`, c)
		case c < 0x20 || c == 0x7F:
			fmt.sbprintf(&out, `\x%02X`, c)
		case:
			strings.write_byte(&out, c)
		}
		i += 1
	}
	return strings.to_string(out)
}

// Hexadecimal digits upper case after 0x (rule 18); other integers as written.
@(private = "file")
canonical_int :: proc(written: string) -> string {
	if !strings.has_prefix(written, "0x") { return written }
	return strings.concatenate({"0x", strings.to_upper(written[2:])})
}

@(private = "file")
is_one :: proc(written: string) -> bool {
	digits := written
	if strings.has_prefix(written, "0x") || strings.has_prefix(written, "0b") { digits = written[2:] }
	return strings.trim_left(digits, "0") == "1"
}

@(private = "file")
is_scalar_type :: proc(w: string) -> bool {
	return slice.contains(SCALAR_TYPES[:], w)
}

// The x64 register names of language.md, Reserved words.
is_register :: proc(w: string) -> bool {
	if slice.contains(REGISTERS[:], w) { return true }
	if rest, ok := numbered(w, "r", 8, 15); ok && (rest == "" || rest == "d" || rest == "w" || rest == "b") { return true }
	for prefix in ([?]string{"xmm", "ymm", "zmm"}) {
		if rest, ok := numbered(w, prefix, 0, 31); ok && rest == "" { return true }
	}
	rest, ok := numbered(w, "k", 0, 7)
	return ok && rest == ""
}

// w as prefix, a number from low to high written without a leading zero, and
// the rest.
@(private = "file")
numbered :: proc(w, prefix: string, low, high: int) -> (rest: string, ok: bool) {
	if !strings.has_prefix(w, prefix) { return }
	digits := w[len(prefix):]
	n := 0
	for n < len(digits) && is_digit(digits[n], 10) { n += 1 }
	if n == 0 || n > 2 || n == 2 && digits[0] == '0' { return }
	number, _ := strconv.parse_int(digits[:n])
	return digits[n:], number >= low && number <= high
}

// a and b differ by one letter: one changed, added or removed.
@(private = "file")
one_edit :: proc(a, b: string) -> bool {
	if len(a) == len(b) {
		differ := 0
		for i in 0 ..< len(a) {
			if a[i] != b[i] { differ += 1 }
		}
		return differ == 1
	}
	short, long := a, b
	if len(short) > len(long) { short, long = long, short }
	if len(long) - len(short) != 1 { return false }
	for i in 0 ..< len(long) {
		if long[:i] == short[:i] && long[i + 1:] == short[i:] { return true }
	}
	return false
}
