// The parser of docs/language.md: the syntax tree of a file (tree.odin) and
// the syntax diagnostics (02xx) of docs/diagnostics.md. After an error it
// goes on at the next top-level declaration, reporting nothing in the text it
// skips and naming the declaration it left in a note, so one file gives every
// error of its declarations and one mistake gives one diagnostic.
package syntax

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"

// The tree of source and its diagnostics: the lexical ones, or else those of
// the grammar, sorted. The tree holds the declarations that parsed.
// Everything is allocated in allocator.
parse :: proc(source: string, allocator := context.allocator) -> (file: File, diagnostics: []Diagnostic) {
	context.allocator = allocator
	all, lexical := lex(source)
	if len(lexical) > 0 { return {}, lexical }
	tokens, around := split(all)
	return parse_tokens(source, tokens, around)
}

// What a code token carries of the lines and comments before and after it.
@(private)
Around :: struct {
	line_break: bool, // a line ends between the code before it and this token
	blank:      bool, // a blank line stands right before it
	comments:   []Comment, // the comment lines before it
	trailing:   Span, // a comment after it on its line; empty when none
}

@(private)
Comment :: struct {
	span:  Span,
	blank: bool, // a blank line stands before it
}

// The code tokens, each with the newlines and comments around it.
@(private)
split :: proc(all: []Token) -> (tokens: []Token, around: []Around) {
	code := make([dynamic]Token)
	arounds := make([dynamic]Around)
	comments := make([dynamic]Comment)
	newlines := 0
	broke := false
	for t in all {
		#partial switch t.kind {
		case .Newline:
			newlines += 1
			broke = true
		case .Comment:
			if newlines == 0 && len(code) > 0 {
				arounds[len(arounds) - 1].trailing = {t.start, t.end}
			} else {
				append(&comments, Comment{{t.start, t.end}, newlines >= 2})
			}
			newlines = 0
		case:
			append(&code, t)
			append(&arounds, Around{line_break = broke, blank = newlines >= 2, comments = slice.clone(comments[:])})
			clear(&comments)
			newlines = 0
			broke = false
		}
	}
	return code[:], arounds[:]
}

@(private)
parse_tokens :: proc(source: string, tokens: []Token, around: []Around) -> (file: File, diagnostics: []Diagnostic) {
	p := Parser{source = source, tokens = tokens, around = around, fresh = true, header_end = -1}
	file = read_file(&p)
	sort_diagnostics(p.diagnostics[:])
	return file, p.diagnostics[:]
}

@(private = "file")
Parser :: struct {
	source:         string,
	tokens:         []Token, // the code: no newlines or comments; the last is End
	around:         []Around,
	pos:            int,
	fresh:          bool, // at the start of a source line
	breaks_ignored: int, // above 0 where a newline is whitespace
	opens:          [dynamic]Token, // the brackets open now, innermost last
	diagnostics:    [dynamic]Diagnostic,
	decl:           Token, // the name of the declaration being read (End when none)
	header_end:     int, // the byte after the module and use lines; -1 with no module line
	start:          int, // the token where the declaration or line being read starts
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

// Every attribute of the grammar: those of a function, and #size.
@(private = "file")
ATTRIBUTES := [?]string{"entry", "export", "reads", "writes", "align", "cpu", "fp", "clobber", "size"}

@(private = "file")
read_file :: proc(p: ^Parser) -> (file: File) {
	uses := make([dynamic]Use)
	decls := make([dynamic]Decl)
	moduled := false
	if word(p) == "module" {
		p.start = p.pos
		module, ok := module_line(p)
		if ok {
			file.module = module
			moduled = true
		} else {
			recover(p)
		}
	} else {
		fail(p, .E0202, token_span(p), {})
	}
	// The use lines at the head of the file are in their place, after the
	// module line or where it is missing: its error is said once, above.
	for word(p) == "use" {
		p.start = p.pos
		u, read := use_line(p)
		if read { append(&uses, u) } else { recover(p) }
	}
	// A misplaced use line moves up to here, below the module line.
	if moduled {
		last := p.tokens[p.pos - 1].end
		newline := strings.index_byte(p.source[last:], '\n')
		p.header_end = len(p.source) if newline < 0 else last + newline + 1
	}

	for kind(p) != .End {
		if word(p) == "use" {
			misplaced_use(p)
			continue
		}
		p.decl = {}
		p.start = p.pos
		d, ok := top_decl(p)
		if ok { append(&decls, d) } else { recover(p) }
	}
	file.uses = uses[:]
	file.decls = decls[:]
	return
}

@(private = "file")
module_line :: proc(p: ^Parser) -> (module: Name, ok: bool) {
	take(p)
	module = name(p, true) or_return
	end_of_line(p) or_return
	return module, true
}

@(private = "file")
use_line :: proc(p: ^Parser) -> (u: Use, ok: bool) {
	start := p.pos
	take(p)
	u.name = name(p, true) or_return
	u.path = string_literal(p, "a path") or_return
	end_of_line(p) or_return
	u.span = since(p, start)
	return u, true
}

// A use line after a declaration: E0203, with the fix that moves it up.
@(private = "file")
misplaced_use :: proc(p: ^Parser) {
	first := p.tokens[p.pos]
	// A declaration ended its line before it: there is a LF to stop at.
	line_start := first.start
	for p.source[line_start - 1] != '\n' { line_start -= 1 }
	// The declaration before it was read whole: an error here is not in it.
	p.decl = {}
	p.start = p.pos
	if _, ok := use_line(p); !ok {
		recover(p)
		return
	}
	last := p.tokens[p.pos - 1].end
	newline := strings.index_byte(p.source[last:], '\n')
	next_line := len(p.source) if newline < 0 else last + newline + 1
	moved := p.source[line_start:next_line]
	if newline < 0 { moved = strings.concatenate({moved, "\n"}) }
	fix: Maybe(Fix)
	if p.header_end >= 0 {
		fix = Fix{true, edits({{{p.header_end, p.header_end}, moved}, {{line_start, next_line}, ""}})}
	}
	fail(p, .E0203, {first.start, last}, {}, fix)
}

@(private = "file")
top_decl :: proc(p: ^Parser) -> (d: Decl, ok: bool) {
	start := p.pos
	if word(p) == "import" {
		take(p)
		// The import is named by its NAME, for the note an error in it gets.
		if kind(p) == .Ident { p.decl = p.tokens[p.pos] }
		d.name = name(p, true) or_return
		d.kind = import_decl(p) or_return
		d.span = since(p, start)
		return d, true
	}
	if kind(p) != .Ident || kind_after(p) != .Double_Colon { return d, unexpected(p, "a declaration") }
	p.decl = p.tokens[p.pos]
	d.name = name(p, true) or_return
	take(p)
	switch w := word(p); {
	case w == "layout":
		d.kind = layout_decl(p) or_return
	case w == "fn":
		d.kind = fn_decl(p, start) or_return
	case w == "rodata" || w == "data":
		d.kind = data_decl(p) or_return
	case slice.contains(SCALAR_TYPES[:], w):
		c := Constant{type = take_name(p)}
		c.value = expression(p) or_return
		end_of_line(p) or_return
		d.kind = c
	case:
		return d, unexpected(p, "a declaration")
	}
	d.span = since(p, start)
	return d, true
}

@(private = "file")
import_decl :: proc(p: ^Parser) -> (imp: Import, ok: bool) {
	imp.library = string_literal(p, "a library") or_return
	open_brace(p) or_return
	imp.functions = lines_until_close(p, Import_Fn, import_fn) or_return
	close_brace(p) or_return
	return imp, true
}

@(private = "file")
import_fn :: proc(p: ^Parser) -> (entry: Import_Fn, ok: bool) {
	start := p.pos
	entry.name = name(p, true) or_return
	expect(p, .Double_Colon, "::") or_return
	if word(p) != "fn" { return entry, unexpected(p, "fn") }
	take(p)
	entry.convention = string_literal(p, "a calling convention") or_return
	entry.params = params(p) or_return
	if kind(p) == .Arrow {
		take(p)
		entry.result = reg_type(p) or_return
	}
	end_of_line(p) or_return
	entry.span = since(p, start)
	return entry, true
}

@(private = "file")
layout_decl :: proc(p: ^Parser) -> (l: Layout, ok: bool) {
	take(p)
	attribute_named(p, "#size") or_return
	l.size = expression(p) or_return
	attribute_named(p, "#align") or_return
	l.align = expression(p) or_return
	open_brace(p) or_return
	l.fields = lines_until_close(p, Field, field) or_return
	close_brace(p) or_return
	return l, true
}

@(private = "file")
field :: proc(p: ^Parser) -> (fd: Field, ok: bool) {
	start := p.pos
	fd.name = name(p, true) or_return
	expect(p, .Colon, ":") or_return
	fd.type = mem_type(p) or_return
	expect(p, .At, "@") or_return
	fd.offset = expression(p) or_return
	expect(p, .Comma, ",") or_return
	end_of_line(p) or_return
	fd.span = since(p, start)
	return fd, true
}

@(private = "file")
data_decl :: proc(p: ^Parser) -> (data: Data, ok: bool) {
	data.writable = text(p, take(p)) == "data"
	if kind(p) == .Attr {
		if text(p, p.tokens[p.pos]) != "#align" { return data, wrong_attribute(p, "data") }
		take(p)
		data.align = expression(p) or_return
	}
	switch w := word(p); {
	case kind(p) == .String:
		data.value = take_string(p)
	case w == "zero":
		take(p)
		count := expression(p) or_return
		data.value = Data_Zero{count}
	case slice.contains(SCALAR_TYPES[:], w):
		type := take_name(p)
		if kind(p) == .Open_Bracket {
			open_seen(p)
			values := list(p, Expr, expression) or_return
			close_group(p, .Close_Bracket, ", or ]") or_return
			data.value = Data_Array{type, values}
		} else {
			value := expression(p) or_return
			data.value = Data_Scalar{type, value}
		}
	case:
		return data, unexpected(p, "a data value")
	}
	end_of_line(p) or_return
	return data, true
}

// A function from `fn`; start is the token of its name, where its header
// starts.
@(private = "file")
fn_decl :: proc(p: ^Parser, start: int) -> (fn: Function, ok: bool) {
	take(p)
	p.breaks_ignored += 1
	if kind(p) == .String { fn.convention = take_string(p) }
	fn.params = params(p) or_return
	if kind(p) == .Arrow {
		take(p)
		open_group(p, .Open_Paren, "(") or_return
		fn.results = list(p, Param, param) or_return
		close_group(p, .Close_Paren, ", or )") or_return
	}
	fn.header = since(p, start)
	fn.attributes = attributes(p) or_return
	opening := p.pos
	#partial switch kind(p) {
	case .Dashes:
		take(p)
		p.breaks_ignored -= 1
		fn.opening = since(p, opening)
		end_of_line(p) or_return
		return fn, true
	case .Open_Bracket, .Open_Brace:
		if kind(p) == .Open_Bracket {
			open_seen(p)
			fn.locals = list(p, Local, local) or_return
			close_group(p, .Close_Bracket, ", or ]") or_return
		}
		open_brace(p) or_return
		fn.opening = since(p, opening)
		fn.body = lines_until_close(p, Body_Line, l1_line) or_return
		close_brace(p) or_return
		return fn, true
	}
	return fn, unexpected(p, "--- or {")
}

// The attributes of a function, in source order; each kind at most once.
@(private = "file")
attributes :: proc(p: ^Parser) -> (found: []Attribute, ok: bool) {
	out := make([dynamic]Attribute)
	seen: [Attribute_Kind]int // its place in out, plus one
	for kind(p) == .Attr {
		first := p.tokens[p.pos]
		k, known := attribute_kind(text(p, first)[1:])
		if !known { return nil, wrong_attribute(p, "a function") }
		before := p.tokens[p.pos - 1].end
		starts_line := p.around[p.pos].line_break
		a := attribute(p, k) or_return
		if seen[k] > 0 {
			last := p.tokens[p.pos - 1].end
			fix: Maybe(Fix)
			if attribute_text(out[seen[k] - 1]) == attribute_text(a) {
				// On a line of its own the whole line goes, its LF too.
				from, to := before, last
				if starts_line {
					from = first.start
					for p.source[from - 1] != '\n' { from -= 1 }
					if to < len(p.source) && p.source[to] == '\n' { to += 1 }
				}
				fix = Fix{true, edits({{{from, to}, ""}})}
			}
			return nil, fail(p, .E0206, {first.start, last}, {{"attr", text(p, first)}}, fix)
		}
		append(&out, a)
		seen[k] = len(out)
	}
	return out[:], true
}

@(private = "file")
attribute_kind :: proc(written: string) -> (k: Attribute_Kind, known: bool) {
	for name, kind in ATTRIBUTE_NAMES {
		if name[1:] == written { return kind, true }
	}
	return
}

@(private = "file")
attribute :: proc(p: ^Parser, k: Attribute_Kind) -> (a: Attribute, ok: bool) {
	start := p.pos
	a.kind = k
	take(p)
	switch k {
	case .Entry:
	case .Export:
		if kind(p) == .String { a.symbol = take_string(p) }
	case .Reads, .Writes:
		if w := word(p); w == "none" || w == "any" {
			a.word = take_name(p)
		} else {
			a.regions = list(p, Region, region) or_return
		}
	case .Align:
		a.aligns = list(p, Align_Item, align_item) or_return
	case .Cpu:
		a.features = list(p, Name, any_name) or_return
	case .Fp:
		if w := word(p); w != "strict" && w != "reassociate" { return a, unexpected(p, "strict or reassociate") }
		a.word = take_name(p)
	case .Clobber:
		a.clobbers = list(p, Qualified, qualified) or_return
	}
	a.span = since(p, start)
	return a, true
}

// A region: a name, and the bytes of it in [ ] when the [ is written
// straight after the name.
@(private = "file")
region :: proc(p: ^Parser) -> (r: Region, ok: bool) {
	r.name = any_name(p) or_return
	if kind(p) != .Open_Bracket || p.tokens[p.pos].start != p.tokens[p.pos - 1].end { return r, true }
	open_seen(p)
	from := expression(p) or_return
	expect(p, .Colon, ":") or_return
	to := expression(p) or_return
	close_group(p, .Close_Bracket, "]") or_return
	r.range = [2]Expr{from, to}
	return r, true
}

@(private = "file")
align_item :: proc(p: ^Parser) -> (item: Align_Item, ok: bool) {
	item.name = any_name(p) or_return
	item.value = expression(p) or_return
	return item, true
}

// A name, or two joined by a dot.
@(private = "file")
qualified :: proc(p: ^Parser) -> (q: Qualified, ok: bool) {
	q.first = any_name(p) or_return
	if kind(p) == .Dot {
		take(p)
		q.second = any_name(p) or_return
	}
	return q, true
}

@(private = "file")
params :: proc(p: ^Parser) -> (list_of: []Param, ok: bool) {
	open_group(p, .Open_Paren, "(") or_return
	if kind(p) != .Close_Paren { list_of = list(p, Param, param) or_return }
	close_group(p, .Close_Paren, ", or )") or_return
	return list_of, true
}

@(private = "file")
param :: proc(p: ^Parser) -> (pm: Param, ok: bool) {
	pm.name = name(p, true) or_return
	expect(p, .Colon, ":") or_return
	pm.type = reg_type(p) or_return
	return pm, true
}

@(private = "file")
local :: proc(p: ^Parser) -> (l: Local, ok: bool) {
	l.name = name(p, true) or_return
	expect(p, .Colon, ":") or_return
	if word(p) == "slot" {
		take(p)
		l.slot = true
		l.type = mem_type(p) or_return
		return l, true
	}
	type := reg_type(p) or_return
	l.type = Mem_Type{element = type, span = type.span}
	return l, true
}

@(private = "file")
reg_type :: proc(p: ^Parser) -> (type: Name, ok: bool) {
	if !slice.contains(REG_TYPES[:], word(p)) { return type, unexpected(p, "a register type") }
	return take_name(p), true
}

@(private = "file")
mem_type :: proc(p: ^Parser) -> (m: Mem_Type, ok: bool) {
	start := p.pos
	counts := make([dynamic]Expr)
	for kind(p) == .Open_Bracket {
		open_seen(p)
		count := expression(p) or_return
		append(&counts, count)
		close_group(p, .Close_Bracket, "]") or_return
	}
	if kind(p) != .Ident { return m, unexpected(p, "a type") }
	m.element = take_name(p)
	m.counts = counts[:]
	m.span = since(p, start)
	return m, true
}

@(private = "file")
l1_line :: proc(p: ^Parser) -> (line: Body_Line, ok: bool) {
	return body_line(p, false)
}

@(private = "file")
l0_line :: proc(p: ^Parser) -> (line: Body_Line, ok: bool) {
	return body_line(p, true)
}

// A label line, an L0 block, a call or an instruction.
@(private = "file")
body_line :: proc(p: ^Parser, in_l0: bool) -> (line: Body_Line, ok: bool) {
	start := p.pos
	if kind(p) == .Label {
		label := take_name(p)
		expect(p, .Colon, ":") or_return
		end_of_line(p) or_return
		return Label_Line{label, since(p, start)}, true
	}
	if !in_l0 && word(p) == "x64" {
		block := l0_block(p) or_return
		return block, true
	}
	if word(p) == "call" {
		if in_l0 { return line, fail(p, .E0212, token_span(p), {}) }
		c := call(p) or_return
		return c, true
	}
	if kind(p) != .Ident { return line, unexpected(p, "an operation") }
	ins := Instruction{mnemonic = take_name(p)}
	suffixes := make([dynamic]Name)
	for kind(p) == .Dot {
		take(p)
		suffix := any_name(p) or_return
		append(&suffixes, suffix)
	}
	ins.suffixes = suffixes[:]
	if !at_line_end(p) { ins.operands = list(p, Operand, operand) or_return }
	end_of_line(p) or_return
	ins.span = since(p, start)
	return ins, true
}

@(private = "file")
call :: proc(p: ^Parser) -> (c: Call, ok: bool) {
	start := p.pos
	take(p)
	if kind(p) == .Open_Paren {
		open_seen(p)
		c.dests = list(p, Name, any_name) or_return
		close_group(p, .Close_Paren, ", or )") or_return
		expect(p, .Comma, ",") or_return
		c.grouped = true
	} else if kind(p) == .Ident && kind_after(p) == .Comma {
		dests := make([]Name, 1)
		dests[0] = take_name(p)
		take(p)
		c.dests = dests
	}
	c.callee = qualified(p) or_return
	open_group(p, .Open_Paren, "(") or_return
	if kind(p) != .Close_Paren { c.args = list(p, Operand, operand) or_return }
	close_group(p, .Close_Paren, ", or )") or_return
	end_of_line(p) or_return
	c.span = since(p, start)
	return c, true
}

@(private = "file")
l0_block :: proc(p: ^Parser) -> (block: L0_Block, ok: bool) {
	start := p.pos
	block.target = take_name(p)
	open_group(p, .Open_Bracket, "[") or_return
	clauses := make([dynamic]Clause)
	for {
		order, known := slice.linear_search(slice.enumerated_array(&CLAUSE_NAMES), word(p))
		if !known { return block, unexpected(p, "in, out, scratch or clobber") }
		first := p.pos
		take(p)
		c := Clause{kind = Clause_Kind(order)}
		if c.kind == .Clobber {
			c.clobbers = list(p, Qualified, qualified) or_return
		} else {
			c.binds = list(p, Bind, bind) or_return
		}
		c.span = since(p, first)
		append(&clauses, c)
		if kind(p) != .Semicolon { break }
		take(p)
	}
	close_group(p, .Close_Bracket, "; or ]") or_return
	clauses_in_order(p, clauses[:]) or_return
	block.clauses = clauses[:]
	open_brace(p) or_return
	block.header = since(p, start)
	block.lines = lines_until_close(p, Body_Line, l0_line) or_return
	close_brace(p) or_return
	return block, true
}

// E0209 for the first clause out of order or repeated; when only the order is
// wrong, with the fix that puts the clauses in order.
@(private = "file")
clauses_in_order :: proc(p: ^Parser, clauses: []Clause) -> bool {
	for i in 1 ..< len(clauses) {
		if clauses[i].kind > clauses[i - 1].kind { continue }
		bad := clauses[i].span.start
		seen: [Clause_Kind]bool
		repeated := false
		for c in clauses {
			repeated ||= seen[c.kind]
			seen[c.kind] = true
		}
		fix: Maybe(Fix)
		from, to := clauses[0].span.start, clauses[len(clauses) - 1].span.end
		// No fix when a comment stands among the clauses: it would be lost.
		if !repeated && !strings.contains(p.source[from:to], "//") {
			sorted := slice.clone(clauses)
			slice.sort_by(sorted, proc(a, b: Clause) -> bool { return a.kind < b.kind })
			parts := make([]string, len(sorted))
			for c, j in sorted { parts[j] = clause_text(c) }
			fix = Fix{true, edits({{{from, to}, strings.join(parts, "; ")}})}
		}
		word := CLAUSE_NAMES[clauses[i].kind]
		return fail(p, .E0209, {bad, bad + len(word)}, {{"clause", word}}, fix)
	}
	return true
}

@(private = "file")
bind :: proc(p: ^Parser) -> (b: Bind, ok: bool) {
	b.name = any_name(p) or_return
	if kind(p) == .Equals {
		take(p)
		b.pin = any_name(p) or_return
	}
	return b, true
}

@(private = "file")
operand :: proc(p: ^Parser) -> (o: Operand, ok: bool) {
	start := p.pos
	#partial switch kind(p) {
	case .Open_Bracket:
		open_seen(p)
		address := expression(p) or_return
		close_group(p, .Close_Bracket, "]") or_return
		return Memory{address, since(p, start)}, true
	case .Amp:
		take(p)
		n := any_name(p) or_return
		return Address{n, since(p, start)}, true
	case .Label:
		return take_name(p), true
	}
	if word(p) == "nil" {
		take(p)
		return Nil{since(p, start)}, true
	}
	e := expression(p) or_return
	return e, true
}

@(private = "file")
expression :: proc(p: ^Parser) -> (e: Expr, ok: bool) {
	start := p.pos
	terms := make([dynamic]Term)
	first := term(p) or_return
	append(&terms, first)
	for kind(p) == .Plus || kind(p) == .Minus {
		minus := kind(p) == .Minus
		take(p)
		next := term(p) or_return
		next.minus = minus
		append(&terms, next)
	}
	return Expr{terms[:], since(p, start)}, true
}

@(private = "file")
term :: proc(p: ^Parser) -> (t: Term, ok: bool) {
	factors := make([dynamic]Factor)
	first := factor(p) or_return
	append(&factors, first)
	for kind(p) == .Star {
		take(p)
		next := factor(p) or_return
		append(&factors, next)
	}
	return Term{factors = factors[:]}, true
}

@(private = "file")
factor :: proc(p: ^Parser) -> (fa: Factor, ok: bool) {
	start := p.pos
	if kind(p) == .Minus {
		take(p)
		fa.negative = true
	}
	#partial switch kind(p) {
	case .Int, .Float:
		fa.kind = .Int if kind(p) == .Int else .Float
		fa.text = text(p, take(p))
	case .Ident:
		n := take_name(p)
		builtin := builtin_kind(n.text)
		if builtin != .Name && kind(p) == .Open_Paren {
			open_seen(p)
			fa.name.first = any_name(p) or_return
			close_group(p, .Close_Paren, ")") or_return
			fa.kind = builtin
		} else {
			fa.kind = .Name
			fa.name.first = n
			if kind(p) == .Dot {
				take(p)
				fa.name.second = any_name(p) or_return
			}
		}
	case .Open_Paren:
		open_seen(p)
		fa.group = new(Expr)
		fa.group^ = expression(p) or_return
		close_group(p, .Close_Paren, ")") or_return
		fa.kind = .Group
	case:
		return fa, unexpected(p, "a value")
	}
	fa.span = since(p, start)
	return fa, true
}

// The words that are a factor of their own when ( follows.
BUILTINS := #partial [Factor_Kind]string {
	.Len      = "len",
	.Size_Of  = "size_of",
	.Align_Of = "align_of",
}

// The factor w is when ( follows it: Len, Size_Of or Align_Of, else Name.
@(private = "file")
builtin_kind :: proc(w: string) -> Factor_Kind {
	for word, k in BUILTINS {
		if word == w { return k }
	}
	return .Name
}

// A name; declared ones are checked against the reserved words.
@(private = "file")
name :: proc(p: ^Parser, declared: bool) -> (n: Name, ok: bool) {
	if kind(p) != .Ident { return n, unexpected(p, "a name") }
	t := p.tokens[p.pos]
	w := text(p, t)
	if declared {
		if slice.contains(RESERVED[:], w) || is_register(w) { return n, fail(p, .E0210, {t.start, t.end}, {{"word", w}}) }
		if slice.contains(KEPT[:], w) { return n, fail(p, .E0211, {t.start, t.end}, {{"word", w}}) }
	}
	return take_name(p), true
}

@(private = "file")
any_name :: proc(p: ^Parser) -> (n: Name, ok: bool) {
	return name(p, false)
}

// The next token, taken as a name.
@(private = "file")
take_name :: proc(p: ^Parser) -> Name {
	t := take(p)
	return {text(p, t), {t.start, t.end}}
}

@(private = "file")
string_literal :: proc(p: ^Parser, expected: string) -> (s: String_Literal, ok: bool) {
	if kind(p) != .String { return s, unexpected(p, expected) }
	return take_string(p), true
}

// The string literal the caller has seen is next.
@(private = "file")
take_string :: proc(p: ^Parser) -> String_Literal {
	t := take(p)
	return {unquote(p.source[t.start + 1:t.end - 1]), {t.start, t.end}}
}

// An attribute the declaration does not take: E0208 when the grammar knows it,
// else E0207, with the one known attribute one letter away as a likely fix.
@(private = "file")
wrong_attribute :: proc(p: ^Parser, on: string) -> bool {
	t := p.tokens[p.pos]
	written := text(p, t)
	if slice.contains(ATTRIBUTES[:], written[1:]) {
		return fail(p, .E0208, {t.start, t.end}, {{"attr", written}, {"kind", on}})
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
	return fail(p, .E0207, {t.start, t.end}, {{"attr", written}}, fix)
}

@(private = "file")
attribute_named :: proc(p: ^Parser, written: string) -> bool {
	if kind(p) != .Attr || text(p, p.tokens[p.pos]) != written { return unexpected(p, written) }
	take(p)
	return true
}

// item, then more of it after each comma.
@(private = "file")
list :: proc(p: ^Parser, $T: typeid, item: proc(p: ^Parser) -> (T, bool)) -> (items: []T, ok: bool) {
	out := make([dynamic]T)
	first := item(p) or_return
	append(&out, first)
	for kind(p) == .Comma {
		take(p)
		next := item(p) or_return
		append(&out, next)
	}
	return out[:], true
}

@(private = "file")
open_group :: proc(p: ^Parser, open: Token_Kind, written: string) -> bool {
	if kind(p) != open { return unexpected(p, written) }
	open_seen(p)
	return true
}

// The ( or [ the caller has seen is next: it opens a group.
@(private = "file")
open_seen :: proc(p: ^Parser) {
	append(&p.opens, take(p))
	p.breaks_ignored += 1
}

@(private = "file")
close_group :: proc(p: ^Parser, close: Token_Kind, expected: string) -> bool {
	if kind(p) != close { return unexpected(p, expected) }
	take(p)
	pop(&p.opens)
	p.breaks_ignored -= 1
	return true
}

// A { that opens lines: it ends its own line, and a function's header.
@(private = "file")
open_brace :: proc(p: ^Parser) -> bool {
	if kind(p) != .Open_Brace { return unexpected(p, "{") }
	append(&p.opens, take(p))
	p.breaks_ignored = 0
	return end_of_line(p)
}

// The }, which lines_until_close has found; its line ends there.
@(private = "file")
close_brace :: proc(p: ^Parser) -> bool {
	take(p)
	pop(&p.opens)
	return end_of_line(p)
}

// Lines read by read until the }, which stays unread. A line that starts the
// next top-level declaration means the } is missing: E0204, and the reading
// goes on with that declaration. In an import, `NAME :: fn "conv"` is one
// of its lines.
@(private = "file")
lines_until_close :: proc(p: ^Parser, $T: typeid, read: proc(p: ^Parser) -> (T, bool)) -> (lines: []T, ok: bool) {
	out := make([dynamic]T)
	for kind(p) != .Close_Brace {
		if kind(p) == .End { return nil, unexpected(p, "}") }
		ends := next_declaration(p)
		// Decided for each T when it is compiled, so no reading of a body or
		// a layout has a way of an import's.
		when T == Import_Fn { ends = ends && !import_entry_shape(p) }
		if ends { return nil, not_closed(p, after_previous(p)) }
		line := read(p) or_return
		append(&out, line)
	}
	return out[:], true
}

@(private = "file")
expect :: proc(p: ^Parser, want: Token_Kind, expected: string) -> bool {
	if kind(p) != want { return unexpected(p, expected) }
	take(p)
	return true
}

// The diagnostic for what stands where expected should: E0205 for a closing
// bracket with nothing open to close, E0204 when an open bracket cannot be
// closed any more, else E0201.
@(private = "file")
unexpected :: proc(p: ^Parser, expected: string) -> bool {
	t := p.tokens[p.pos]
	k := kind(p)
	found := text(p, t)
	span := Span{t.start, t.end}
	// The end of a line or of the file is shown just after the last token.
	if k == .End || k == .Newline {
		found = "the end of the file" if k == .End else "the end of the line"
		span = after_previous(p)
	}
	closes := k == .Close_Paren || k == .Close_Bracket || k == .Close_Brace
	if closes {
		matched := false
		for open in p.opens {
			matched ||= opener(k) == open.kind
		}
		if !matched { return fail(p, .E0205, span, {{"close", found}}) }
	}
	if len(p.opens) > 0 {
		inner := p.opens[len(p.opens) - 1]
		mismatch := closes && opener(k) != inner.kind
		cut := (k == .Open_Brace || k == .Dashes) && inner.kind != .Open_Brace
		if k == .End || mismatch || cut { return not_closed(p, span) }
	}
	return fail(p, .E0201, span, {{"expected", expected}, {"found", found}})
}

// E0204 for the innermost open bracket, at span, with a note where it opened.
@(private = "file")
not_closed :: proc(p: ^Parser, span: Span) -> bool {
	inner := p.opens[len(p.opens) - 1]
	fail(p, .E0204, span, {{"open", text(p, inner)}})
	note := make([]Note, 1)
	note[0] = {{inner.start, inner.end}, "opened here"}
	p.diagnostics[len(p.diagnostics) - 1].notes = note
	return false
}

// The point just after the last token read.
@(private = "file")
after_previous :: proc(p: ^Parser) -> Span {
	after := p.tokens[max(p.pos - 1, 0)].end
	return {after, after}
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
// starts with a name and ::, or with import or use, after the start of the
// one that failed (the error may stand at the next one's first token, as when
// a line ended too soon). The declaration left is said once, as a note.
@(private = "file")
recover :: proc(p: ^Parser) {
	if p.decl.kind == .Ident {
		d := &p.diagnostics[len(p.diagnostics) - 1]
		notes := make([dynamic]Note)
		append(&notes, ..d.notes)
		append(&notes, Note{{p.decl.start, p.decl.end}, fmt.aprintf("rest of %s not checked", text(p, p.decl))})
		d.notes = notes[:]
	}
	for p.tokens[p.pos].kind != .End {
		if p.pos > p.start && starts_declaration(p) { break }
		p.pos += 1
	}
	clear(&p.opens)
	p.breaks_ignored = 0
	p.fresh = true
}

// Never asked of the first token: recover asks after the token where the
// failed declaration starts, lines_until_close after a {. So a byte is before.
@(private = "file")
starts_declaration :: proc(p: ^Parser) -> bool {
	t := p.tokens[p.pos]
	if t.kind != .Ident || p.source[t.start - 1] != '\n' { return false }
	w := text(p, t)
	return p.tokens[p.pos + 1].kind == .Double_Colon || w == "import" || w == "use"
}

// A line inside { } that starts as a top-level declaration does: at the
// start of the line, a name and ::, or `import` or `use` and a name. No line
// of a body or a layout starts so; an import's own lines do.
@(private = "file")
next_declaration :: proc(p: ^Parser) -> bool {
	if !starts_declaration(p) { return false }
	second := p.tokens[p.pos + 1]
	return second.kind == .Double_Colon || second.kind == .Ident
}

// `NAME :: fn "conv" (params)`, an import's line, and not a function with a
// convention: after the params and a `-> type`, a function goes on with
// `-> (`, an attribute, `[`, `{` or `---`; an entry does not.
@(private = "file")
import_entry_shape :: proc(p: ^Parser) -> bool {
	if p.tokens[p.pos + 1].kind != .Double_Colon { return false }
	third := p.tokens[p.pos + 2]
	if third.kind != .Ident || text(p, third) != "fn" { return false }
	if p.tokens[p.pos + 3].kind != .String { return false }
	i := p.pos + 4
	if p.tokens[i].kind != .Open_Paren { return true }
	for p.tokens[i].kind != .Close_Paren && p.tokens[i].kind != .End { i += 1 }
	if p.tokens[i].kind == .End { return true }
	i += 1
	if p.tokens[i].kind == .Arrow {
		if p.tokens[i + 1].kind == .Open_Paren { return false }
		i += 2
		if p.tokens[i - 1].kind == .End { return true }
	}
	#partial switch p.tokens[i].kind {
	case .Attr, .Open_Bracket, .Open_Brace, .Dashes:
		return false
	}
	return true
}

@(private = "file")
fail :: proc(p: ^Parser, code: Code, span: Span, args: []Arg, fix: Maybe(Fix) = nil) -> bool {
	d := diagnostic(code, span, args)
	d.fix = fix
	append(&p.diagnostics, d)
	return false
}

// The kind of the next token, or Newline where a line ends and that counts.
@(private = "file")
kind :: proc(p: ^Parser) -> Token_Kind {
	k := p.tokens[p.pos].kind
	if k != .End && !p.fresh && p.breaks_ignored == 0 && p.around[p.pos].line_break { return .Newline }
	return k
}

// The kind of the token after the next, both on one line.
@(private = "file")
kind_after :: proc(p: ^Parser) -> Token_Kind {
	if p.around[p.pos + 1].line_break { return .Newline }
	return p.tokens[p.pos + 1].kind
}

@(private = "file")
at_line_end :: proc(p: ^Parser) -> bool {
	k := kind(p)
	return k == .Newline || k == .End
}

@(private = "file")
end_of_line :: proc(p: ^Parser) -> bool {
	if !at_line_end(p) { return unexpected(p, "the end of the line") }
	p.fresh = true
	return true
}

@(private = "file")
word :: proc(p: ^Parser) -> string {
	if kind(p) != .Ident { return "" }
	return text(p, p.tokens[p.pos])
}

@(private = "file")
text :: proc(p: ^Parser, t: Token) -> string {
	return p.source[t.start:t.end]
}

@(private = "file")
token_span :: proc(p: ^Parser) -> Span {
	t := p.tokens[p.pos]
	return {t.start, t.end}
}

// The span from the token at start up to the last token read.
@(private = "file")
since :: proc(p: ^Parser, start: int) -> Span {
	return {p.tokens[start].start, p.tokens[p.pos - 1].end}
}

@(private = "file")
take :: proc(p: ^Parser) -> Token {
	t := p.tokens[p.pos]
	p.pos += 1
	p.fresh = false
	return t
}

// The bytes a string literal's text stands for; the lexer has checked its
// escapes.
@(private = "file")
unquote :: proc(s: string) -> string {
	out := make([dynamic]byte, 0, len(s))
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
	return string(out[:])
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
