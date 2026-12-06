// `aasm fmt`: the one canonical layout of docs/language.md, The canonical
// layout. The formatter prints the parser's tree, line by line, and takes the
// source's tokens along as it goes, so the comments stay with their code. It
// works on the syntax alone, with no name resolution. A comment at the end of
// a line stays at the end of the line its code ends up on (when two would
// share one line, the earlier one goes above it), and a comment line stays
// above the line that follows it, at that line's indentation.
package syntax

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"

// The canonical text of source, or the diagnostics that stop it: the lexical
// ones, or else those of the grammar. Everything is allocated in allocator.
format :: proc(source: string, allocator := context.allocator) -> (text: string, diagnostics: []Diagnostic) {
	context.allocator = allocator
	all, lexical := lex(source)
	if len(lexical) > 0 { return "", lexical }
	tokens, around := split(all)
	file, problems := parse_tokens(source, tokens, around)
	if len(problems) > 0 { return "", problems }
	f := Formatter{source = source, tokens = tokens, around = around}
	print_file(&f, file)
	return assemble(&f), nil
}

// The spelling of each attribute, in the canonical order (rule 9).
ATTRIBUTE_NAMES := [Attribute_Kind]string {
	.Entry   = "#entry",
	.Export  = "#export",
	.Reads   = "#reads",
	.Writes  = "#writes",
	.Align   = "#align",
	.Cpu     = "#cpu",
	.Fp      = "#fp",
	.Clobber = "#clobber",
}

// The L0 clauses, in their order.
CLAUSE_NAMES := [Clause_Kind]string {
	.In      = "in",
	.Out     = "out",
	.Scratch = "scratch",
	.Clobber = "clobber",
}

// An attribute in its canonical spelling.
attribute_text :: proc(a: Attribute) -> string {
	b := strings.builder_make()
	write_attribute(&b, a)
	return strings.to_string(b)
}

// An L0 clause in its canonical spelling.
clause_text :: proc(c: Clause) -> string {
	b := strings.builder_make()
	write_clause(&b, c)
	return strings.to_string(b)
}

// One line of the output, with the comment lines that go above it.
@(private = "file")
Line :: struct {
	indent:     int,
	blank:      bool, // a blank line before it, or before the first comment above it
	tight:      bool, // no blank lines among its comments
	above:      [dynamic]Comment_Line,
	code_blank: bool, // a blank line between the comments above and the code
	taken:      bool, // a token was taken into it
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
	source: string,
	tokens: []Token, // the code: no newlines or comments; the last is End
	around: []Around,
	pos:    int, // the next token to take
	lines:  [dynamic]Line,
	line:   Line,
}

@(private = "file")
Item :: enum u8 {
	Header, // the module and use lines
	Single, // a constant or a data declaration, one line
	Multi,
}

@(private = "file")
print_file :: proc(f: ^Formatter, file: File) {
	open_line(f, 0, false, true)
	put(f, "module ", file.module.text)
	take_line(f, file.module.span.end)
	for u in file.uses {
		open_line(f, 0, false, true)
		put(f, "use ", u.name.text, " ", quote(transmute([]byte)u.path.value))
		take_line(f, u.span.end)
	}

	previous := Item.Header
	for d in file.decls {
		item := Item.Multi
		#partial switch _ in d.kind {
		case Constant, Data:
			item = .Single
		}
		open_line(f, 0, previous != .Single || item != .Single || blank_before(f), false)
		print_decl(f, d)
		previous = item
	}

	// The comments after the last declaration.
	open_line(f, 0, blank_before(f), false)
	take(f)
	if len(f.line.above) > 0 { append(&f.lines, f.line) }
}

@(private = "file")
print_decl :: proc(f: ^Formatter, d: Decl) {
	if _, is_import := d.kind.(Import); !is_import { put(f, d.name.text, " :: ") }
	switch k in d.kind {
	case Import:
		put(f, "import ", d.name.text, " ", quote(transmute([]byte)k.library.value), " {")
		take_opening(f)
		for entry, i in k.functions {
			open_line(f, 1, i > 0 && blank_before(f), false)
			put(f, entry.name.text, " :: fn ", quote(transmute([]byte)entry.convention.value), " ")
			write_params(&f.line.text, entry.params)
			if result, has := entry.result.?; has { put(f, " -> ", result.text) }
			take_line(f, entry.span.end)
		}
		close_brace(f, 0)
	case Constant:
		put(f, k.type.text, " ")
		write_expr(&f.line.text, k.value, false)
		take_line(f, d.span.end)
	case Data:
		put(f, "data" if k.writable else "rodata")
		if align, has := k.align.?; has {
			put(f, " #align ")
			write_expr(&f.line.text, align, false)
		}
		put(f, " ")
		write_data_value(&f.line.text, k.value)
		take_line(f, d.span.end)
	case Layout:
		put(f, "layout #size ")
		write_expr(&f.line.text, k.size, false)
		put(f, " #align ")
		write_expr(&f.line.text, k.align, false)
		put(f, " {")
		take_opening(f)
		for field, i in k.fields {
			open_line(f, 1, i > 0 && blank_before(f), false)
			put(f, field.name.text, ": ")
			write_mem_type(&f.line.text, field.type)
			put(f, " @")
			write_expr(&f.line.text, field.offset, false)
			put(f, ",")
			take_line(f, field.span.end)
		}
		close_brace(f, 0)
	case Function:
		print_function(f, k)
	}
}

@(private = "file")
print_function :: proc(f: ^Formatter, fn: Function) {
	put(f, "fn")
	if convention, has := fn.convention.?; has && convention.value != "c" {
		put(f, " ", quote(transmute([]byte)convention.value), " ")
	}
	write_params(&f.line.text, fn.params)
	if len(fn.results) > 0 {
		put(f, " -> ")
		write_params(&f.line.text, fn.results)
	}
	own_line := len(fn.attributes) > 0
	if own_line {
		take_line(f, fn.header.end)
		// Each attribute takes its own tokens and comments, in source order;
		// the lines go out in the canonical order.
		found: [Attribute_Kind]Maybe(Line)
		for a in fn.attributes {
			open_line(f, 1, false, true)
			write_attribute(&f.line.text, a)
			take_through(f, a.span.end)
			found[a.kind] = f.line
		}
		for line in found {
			if l, has := line.?; has { append(&f.lines, l) }
		}
		open_line(f, 1, false, true)
	}
	body, has_body := fn.body.?
	if !has_body {
		put(f, "---" if own_line else " ---")
		take_line(f, fn.opening.end)
		return
	}
	if !own_line { put(f, " ") }
	if locals, has := fn.locals.?; has {
		put(f, "[")
		for l, i in locals {
			if i > 0 { put(f, ", ") }
			put(f, l.name.text, ": ")
			if l.slot { put(f, "slot ") }
			write_mem_type(&f.line.text, l.type)
		}
		put(f, "] ")
	}
	put(f, "{")
	take_line(f, fn.opening.end)
	print_lines(f, body, 1)
}

// Lines at indent, a run of blank lines kept as one and none first, then
// their } one level left.
@(private = "file")
print_lines :: proc(f: ^Formatter, lines: []Body_Line, indent: int) {
	for line, i in lines {
		open_line(f, indent, i > 0 && blank_before(f), false)
		switch l in line {
		case Label_Line:
			f.line.indent -= 1
			put(f, l.label.text, ":")
			take_line(f, l.span.end)
		case Instruction:
			put(f, l.mnemonic.text)
			for s in l.suffixes { put(f, ".", s.text) }
			if len(l.operands) > 0 { put(f, " ") }
			write_operands(&f.line.text, l.operands)
			take_line(f, l.span.end)
		case Call:
			put(f, "call ")
			if l.grouped { put(f, "(") }
			for d, j in l.dests {
				if j > 0 { put(f, ", ") }
				put(f, d.text)
			}
			if l.grouped { put(f, ")") }
			if len(l.dests) > 0 { put(f, ", ") }
			write_qualified(&f.line.text, l.callee)
			put(f, "(")
			write_operands(&f.line.text, l.args)
			put(f, ")")
			take_line(f, l.span.end)
		case L0_Block:
			put(f, l.target.text, " [")
			for c, j in l.clauses {
				if j > 0 { put(f, "; ") }
				write_clause(&f.line.text, c)
			}
			put(f, "] {")
			take_line(f, l.header.end)
			print_lines(f, l.lines, indent + 1)
		}
	}
	close_brace(f, indent - 1)
}

// The } of a block that opens lines, on its own line at indent.
@(private = "file")
close_brace :: proc(f: ^Formatter, indent: int) {
	open_line(f, indent, false, true)
	put(f, "}")
	take_line(f, f.tokens[f.pos].end)
}

@(private = "file")
write_params :: proc(b: ^strings.Builder, params: []Param) {
	strings.write_byte(b, '(')
	for pm, i in params {
		if i > 0 { strings.write_string(b, ", ") }
		fmt.sbprint(b, pm.name.text, ": ", pm.type.text, sep = "")
	}
	strings.write_byte(b, ')')
}

@(private = "file")
write_data_value :: proc(b: ^strings.Builder, value: Data_Value) {
	switch v in value {
	case String_Literal:
		strings.write_string(b, quote(transmute([]byte)v.value))
	case Data_Scalar:
		fmt.sbprint(b, v.type.text, "")
		write_expr(b, v.value, false)
	case Data_Array:
		fmt.sbprint(b, v.type.text, "[", sep = " ")
		for e, i in v.values {
			if i > 0 { strings.write_string(b, ", ") }
			write_expr(b, e, false)
		}
		strings.write_byte(b, ']')
	case Data_Zero:
		strings.write_string(b, "zero ")
		write_expr(b, v.count, false)
	}
}

@(private = "file")
write_mem_type :: proc(b: ^strings.Builder, m: Mem_Type) {
	for count in m.counts {
		strings.write_byte(b, '[')
		write_expr(b, count, false)
		strings.write_byte(b, ']')
	}
	strings.write_string(b, m.element.text)
}

@(private = "file")
write_attribute :: proc(b: ^strings.Builder, a: Attribute) {
	strings.write_string(b, ATTRIBUTE_NAMES[a.kind])
	switch a.kind {
	case .Entry:
	case .Export:
		if symbol, has := a.symbol.?; has {
			strings.write_byte(b, ' ')
			strings.write_string(b, quote(transmute([]byte)symbol.value))
		}
	case .Reads, .Writes, .Fp:
		strings.write_byte(b, ' ')
		// #fp always has its word; #reads and #writes have none or any, or regions.
		if w, has := a.word.?; has {
			strings.write_string(b, w.text)
			return
		}
		for r, i in a.regions {
			if i > 0 { strings.write_string(b, ", ") }
			strings.write_string(b, r.name.text)
			if range, has := r.range.?; has {
				strings.write_byte(b, '[')
				write_expr(b, range[0], false)
				strings.write_string(b, " : ")
				write_expr(b, range[1], false)
				strings.write_byte(b, ']')
			}
		}
	case .Align:
		for item, i in a.aligns {
			strings.write_string(b, ", " if i > 0 else " ")
			fmt.sbprint(b, item.name.text, "")
			write_expr(b, item.value, false)
		}
	case .Cpu:
		for feature, i in a.features {
			strings.write_string(b, ", " if i > 0 else " ")
			strings.write_string(b, feature.text)
		}
	case .Clobber:
		write_clobbers(b, a.clobbers, " ")
	}
}

@(private = "file")
write_clause :: proc(b: ^strings.Builder, c: Clause) {
	strings.write_string(b, CLAUSE_NAMES[c.kind])
	if c.kind == .Clobber {
		write_clobbers(b, c.clobbers, " ")
		return
	}
	for bind, i in c.binds {
		strings.write_string(b, ", " if i > 0 else " ")
		strings.write_string(b, bind.name.text)
		if pin, has := bind.pin.?; has { fmt.sbprint(b, " =", pin.text) }
	}
}

// The clobbers, the first after first.
@(private = "file")
write_clobbers :: proc(b: ^strings.Builder, clobbers: []Qualified, first: string) {
	for q, i in clobbers {
		strings.write_string(b, ", " if i > 0 else first)
		write_qualified(b, q)
	}
}

@(private = "file")
write_qualified :: proc(b: ^strings.Builder, q: Qualified) {
	strings.write_string(b, q.first.text)
	if second, has := q.second.?; has {
		strings.write_byte(b, '.')
		strings.write_string(b, second.text)
	}
}

@(private = "file")
write_operands :: proc(b: ^strings.Builder, operands: []Operand) {
	for o, i in operands {
		if i > 0 { strings.write_string(b, ", ") }
		switch v in o {
		case Expr:
			write_expr(b, v, false)
		case Memory:
			strings.write_byte(b, '[')
			write_expr(b, v.address, true)
			strings.write_byte(b, ']')
		case Address:
			strings.write_byte(b, '&')
			strings.write_string(b, v.name.text)
		case Nil:
			strings.write_string(b, "nil")
		case Name:
			strings.write_string(b, v.text)
		}
	}
}

// An expression; in a memory operand (rule 19) a written *1 is dropped and
// + - is written -.
@(private = "file")
write_expr :: proc(b: ^strings.Builder, e: Expr, memory: bool) {
	for t, i in e.terms {
		minus_written := false
		switch {
		case i == 0:
		case t.minus:
			strings.write_string(b, " - ")
		case memory && t.factors[0].negative:
			strings.write_string(b, " - ")
			minus_written = true
		case:
			strings.write_string(b, " + ")
		}
		for fa, j in t.factors {
			if j > 0 {
				if memory && fa.kind == .Int && !fa.negative && is_one(fa.text) { continue }
				strings.write_byte(b, '*')
			}
			if fa.negative && !(j == 0 && minus_written) { strings.write_byte(b, '-') }
			switch fa.kind {
			case .Int:
				strings.write_string(b, canonical_int(fa.text))
			case .Float:
				strings.write_string(b, fa.text)
			case .Name:
				write_qualified(b, fa.name)
			case .Len, .Size_Of, .Align_Of:
				fmt.sbprint(b, BUILTINS[fa.kind], "(", fa.name.first.text, ")", sep = "")
			case .Group:
				strings.write_byte(b, '(')
				write_expr(b, fa.group^, memory)
				strings.write_byte(b, ')')
			}
		}
	}
}

@(private = "file")
put :: proc(f: ^Formatter, parts: ..string) {
	for s in parts { strings.write_string(&f.line.text, s) }
}

// The tokens up to the next { taken into the line, which then ends: the
// header of a layout or an import.
@(private = "file")
take_opening :: proc(f: ^Formatter) {
	for f.tokens[f.pos].kind != .Open_Brace { take(f) }
	take(f)
	append(&f.lines, f.line)
}

// The tokens before end taken into the line, which then ends.
@(private = "file")
take_line :: proc(f: ^Formatter, end: int) {
	take_through(f, end)
	append(&f.lines, f.line)
}

// The tokens that start before end taken into the line.
@(private = "file")
take_through :: proc(f: ^Formatter, end: int) {
	for f.tokens[f.pos].start < end { take(f) }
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
take :: proc(f: ^Formatter) {
	t := f.tokens[f.pos]
	a := f.around[f.pos]
	if t.kind != .End { f.pos += 1 }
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
}

@(private = "file")
comment_text :: proc(f: ^Formatter, span: Span) -> string {
	return strings.trim_right(f.source[span.start:span.end], " \t")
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

// The first line written, the module line or a comment above it, never has a
// blank line before it: print_file opens the module line tight and not blank.
@(private = "file")
write_line :: proc(out: ^strings.Builder, blank: bool, indent: int, text, comment: string) {
	if blank { strings.write_byte(out, '\n') }
	for _ in 0 ..< indent { strings.write_byte(out, '\t') }
	strings.write_string(out, text)
	if comment != "" {
		strings.write_byte(out, ' ')
		strings.write_string(out, comment)
	}
	strings.write_byte(out, '\n')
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

// Whether an integer as written is 1, in any base and with any leading zeros.
is_one :: proc(written: string) -> bool {
	digits := written
	if strings.has_prefix(written, "0x") || strings.has_prefix(written, "0b") { digits = written[2:] }
	return strings.trim_left(digits, "0") == "1"
}
