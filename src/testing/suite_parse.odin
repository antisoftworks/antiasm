// The parser (src/syntax/parse.odin): the tree of every example of
// docs/language.md against its byte-exact dump in tests/fixtures/syntax,
// the spans of its nodes, the constructs no example shows, and the recovery
// after errors: every error of a file, each said once, and the declarations
// around them kept.
package testing

import "core:fmt"
import "core:slice"
import "core:strings"

import "../syntax"

add_parse_tests :: proc(suite: ^Suite) {
	add(suite, "syntax.parse.examples", test_parse_examples)
	add(suite, "syntax.parse.spans", test_parse_spans)
	add(suite, "syntax.parse.constructs", test_parse_constructs)
	add(suite, "syntax.parse.recovery", test_parse_recovery)
}

// Each example parses with no diagnostic to the tree in NAME.tree, and the
// text aasm fmt makes of it parses to the same tree.
@(private = "file")
test_parse_examples :: proc(t: ^T) {
	for name in EXAMPLES {
		source, ok := read_file(t, "tests", "fixtures", "syntax", strings.concatenate({name, ".aasm"}, context.temp_allocator))
		if !ok { continue }
		file, diagnostics := syntax.parse(source, context.temp_allocator)
		if !expect(t, len(diagnostics) == 0, "%s: %s", name, rendered(name, source, diagnostics)) { continue }
		expect(t, keeps_tree(source), "%s: aasm fmt changes its tree", name)
		// fmt-in is fmt-out's tree in other spellings, which keeps_tree holds.
		if name == "fmt-in" { continue }
		got := dump(file)
		want, read := read_file(t, "tests", "fixtures", "syntax", strings.concatenate({name, ".tree"}, context.temp_allocator))
		if read { expect(t, got == want, "%s parses to:\n%s\nexpected (%s.tree):\n%s", name, got, name, want) }
	}
}

// The text aasm fmt makes of source has the tree of source. True also when
// source does not parse: there is no text then.
keeps_tree :: proc(source: string) -> bool {
	text, diagnostics := syntax.format(source, context.temp_allocator)
	if len(diagnostics) > 0 { return true }
	before, _ := syntax.parse(source, context.temp_allocator)
	after, _ := syntax.parse(text, context.temp_allocator)
	return dump(canonical(before)) == dump(canonical(after))
}

// file with the spellings aasm fmt changes written its way, as two trees of
// one meaning: attributes in their order, the default convention "c" left
// out, and in a memory operand a factor *1 dropped and + -x written - x
// (language.md, rules 9, 12 and 19). The dump writes hexadecimal digits upper
// case (rule 18) itself.
@(private = "file")
canonical :: proc(file: syntax.File) -> syntax.File {
	for &d in file.decls {
		fn, is_fn := &d.kind.(syntax.Function)
		if !is_fn { continue }
		slice.sort_by(fn.attributes, proc(a, b: syntax.Attribute) -> bool { return a.kind < b.kind })
		if convention, has := fn.convention.?; has && convention.value == "c" { fn.convention = nil }
		if body, has := fn.body.?; has { canonical_lines(body) }
	}
	return file
}

@(private = "file")
canonical_lines :: proc(lines: []syntax.Body_Line) {
	for &line in lines {
		#partial switch &l in line {
		case syntax.Instruction:
			canonical_operands(l.operands)
		case syntax.Call:
			canonical_operands(l.args)
		case syntax.L0_Block:
			canonical_lines(l.lines)
		}
	}
}

@(private = "file")
canonical_operands :: proc(operands: []syntax.Operand) {
	for &o in operands {
		if m, is_memory := &o.(syntax.Memory); is_memory { canonical_address(&m.address) }
	}
}

@(private = "file")
canonical_address :: proc(e: ^syntax.Expr) {
	for &t, i in e.terms {
		if i > 0 && !t.minus && t.factors[0].negative {
			t.minus = true
			t.factors[0].negative = false
		}
		kept := make([dynamic]syntax.Factor, context.temp_allocator)
		for &f, j in t.factors {
			if f.kind == .Group { canonical_address(f.group) }
			if j > 0 && f.kind == .Int && !f.negative && syntax.is_one(f.text) { continue }
			append(&kept, f)
		}
		t.factors = kept[:]
	}
}

// Spans of every kind of node, each the exact bytes of its construct.
@(private = "file")
test_parse_spans :: proc(t: ^T) {
	source := "module m\nuse u \"u.aasm\"\n\nL :: layout #size 8 #align 8 {\n\ta: [2]u32 @0,\n}\n\nimport k \"k.dll\" {\n\tF :: fn \"win64\" (x: u32) -> u32\n}\n\nC :: u32 1\nd :: rodata u8 [1, 2]\n\nf :: fn(p: ptr) -> (r: u32)\n\t#reads p[0 : 4]\n\t#cpu avx2\n\t[s: slot u64] {\n.top:\n\tmov r, [p + 4*2]\n\tcall r, k.F(&s, nil)\n\tx64 [in p; out r] {\n\t\tmov r, 0\n\t}\n\tret\n}\n"
	file, diagnostics := syntax.parse(source, context.temp_allocator)
	if !expect(t, len(diagnostics) == 0, "%s", rendered("spans", source, diagnostics)) { return }
	of :: proc(source: string, span: syntax.Span) -> string { return source[span.start:span.end] }
	layout := file.decls[0].kind.(syntax.Layout)
	imp := file.decls[1].kind.(syntax.Import)
	fn := file.decls[4].kind.(syntax.Function)
	locals := fn.locals.?
	body := fn.body.?
	load := body[1].(syntax.Instruction)
	memory := load.operands[1].(syntax.Memory)
	call := body[2].(syntax.Call)
	block := body[3].(syntax.L0_Block)
	cases := [?]struct {
		span: syntax.Span,
		want: string,
	} {
		{file.module.span, "m"},
		{file.uses[0].span, "use u \"u.aasm\""},
		{file.uses[0].path.span, "\"u.aasm\""},
		{file.decls[0].span, "L :: layout #size 8 #align 8 {\n\ta: [2]u32 @0,\n}"},
		{layout.fields[0].span, "a: [2]u32 @0,"},
		{layout.fields[0].type.span, "[2]u32"},
		{file.decls[1].span, "import k \"k.dll\" {\n\tF :: fn \"win64\" (x: u32) -> u32\n}"},
		{imp.functions[0].span, "F :: fn \"win64\" (x: u32) -> u32"},
		{fn.header, "f :: fn(p: ptr) -> (r: u32)"},
		{fn.attributes[0].span, "#reads p[0 : 4]"},
		{fn.opening, "[s: slot u64] {"},
		{locals[0].type.span, "u64"},
		{body[0].(syntax.Label_Line).span, ".top:"},
		{load.span, "mov r, [p + 4*2]"},
		{memory.span, "[p + 4*2]"},
		{memory.address.span, "p + 4*2"},
		{memory.address.terms[1].factors[1].span, "2"},
		{call.span, "call r, k.F(&s, nil)"},
		{call.args[0].(syntax.Address).span, "&s"},
		{call.args[1].(syntax.Nil).span, "nil"},
		{fn.attributes[1].span, "#cpu avx2"},
		{file.decls[2].span, "C :: u32 1"},
		{file.decls[3].span, "d :: rodata u8 [1, 2]"},
		{block.header, "x64 [in p; out r] {"},
		{block.clauses[1].span, "out r"},
		{block.lines[0].(syntax.Instruction).span, "mov r, 0"},
		{file.decls[4].span, source[strings.index(source, "f ::"):len(source) - 1]},
	}
	for c in cases {
		expect(t, of(source, c.span) == c.want, "span %v is %q, expected %q", c.span, of(source, c.span), c.want)
	}
}

// What no example of language.md writes: each source parses to its dump.
@(private = "file")
test_parse_constructs :: proc(t: ^T) {
	cases := [?]struct {
		what, source, want: string,
	} {
		{"groups and builtins", "module m\n\nX :: u64 -(1 + 2)*size_of(L) - align_of(L) + len(d)\n", "module m\nconst X u64 (+ (- (* (neg (group (+ 1 2))) (size_of L)) (align_of L)) (len d))\n"},
		{"floats and names", "module m\n\nX :: f64 -0.5\nY :: u64 L.f\nZ :: u64 len\n", "module m\nconst X f64 (neg 0.5)\nconst Y u64 L.f\nconst Z u64 len\n"},
		{"memory", "module m\n\nf :: fn(p: ptr) {\n\tlea p, [p + -8*1]\n\tmov.u8 [p - -1], 0\n}\n", "module m\nfn f\n  params p:ptr\n  body\n    lea p [(+ p (* (neg 8) 1))]\n    mov.u8 [(- p (neg 1))] 0\n"},
		{"calls", "module m\n\nf :: fn() {\n\tcall (a), g()\n\tcall g(nil, .l)\n}\n", "module m\nfn f\n  body\n    call (a) <- g\n    call <- g nil .l\n"},
		{"export and convention", "module m\n\nf :: fn \"vectorcall\" () #export \"sym\" #writes any #fp strict ---\n", "module m\nfn f \"vectorcall\"\n  #export \"sym\"\n  #writes any\n  #fp strict\n"},
		{"zero data", "module m\n\nz :: data zero 8\n", "module m\ndata z writable (zero 8)\n"},
		{"a header over lines", "module m\n\nf :: fn(a: u8,\n\tb: u8) -> (\n\tr: u8) ---\n", "module m\nfn f\n  params a:u8 b:u8\n  results r:u8\n"},
	}
	for c in cases {
		file, diagnostics := syntax.parse(c.source, context.temp_allocator)
		if !expect(t, len(diagnostics) == 0, "%s: %s", c.what, rendered(c.what, c.source, diagnostics)) { continue }
		got := dump(file)
		expect(t, got == c.want, "%s parses to:\n%s\nexpected:\n%s", c.what, got, c.want)
		expect(t, keeps_tree(c.source), "%s: aasm fmt changes its tree", c.what)
	}
	// 0x0b1 is 0xB1, not 1: the factor stays, and aasm fmt writes it 0x0B1.
	expect(t, keeps_tree("module m\n\nf :: fn(p: ptr, x: u64) {\n\tlea p, [p + x*0x0b1]\n}\n"), "0x0b1 in memory: aasm fmt changes its tree")
}

// A file with an error in several declarations: one diagnostic each, in
// order, and the declarations without one are in the tree. A body whose }
// is missing ends where the next declaration starts, which parses.
@(private = "file")
test_parse_recovery :: proc(t: ^T) {
	source, ok := read_file(t, "tests", "fixtures", "syntax", "errors", "recovery.aasm")
	if !ok { return }
	file, diagnostics := syntax.parse(source, context.temp_allocator)
	codes := make([dynamic]syntax.Code, context.temp_allocator)
	for d in diagnostics { append(&codes, d.code) }
	want_codes := []syntax.Code{.E0201, .E0204, .E0206, .E0204, .E0210, .E0201}
	expect(t, slice_equal(codes[:], want_codes), "diagnostics %v, expected %v", codes, want_codes)
	names := make([dynamic]string, context.temp_allocator)
	for d in file.decls { append(&names, d.name.text) }
	want_names := []string{"A", "good_one", "B", "after_open", "Buf", "C", "last"}
	expect(t, slice_equal(names[:], want_names), "declarations kept %v, expected %v", names, want_names)

	// A function with a convention after an import whose } is missing ends
	// the import and parses, whatever follows its params.
	imports, ok_imports := read_file(t, "tests", "fixtures", "syntax", "errors", "e0204-import-fn.aasm")
	if !ok_imports { return }
	after_import, _ := syntax.parse(imports, context.temp_allocator)
	kept := make([dynamic]string, context.temp_allocator)
	for d in after_import.decls { append(&kept, d.name.text) }
	want_kept := []string{"G", "H", "I", "J", "K"}
	expect(t, slice_equal(kept[:], want_kept), "declarations kept after unclosed imports %v, expected %v", kept, want_kept)

	// A line cut short is still read as an import's line, so the error is
	// where it is cut: at x where ( should be, or at the end of the file.
	Cut :: struct { source: string, code: syntax.Code, at: int }
	cuts := []Cut{
		{"module m\n\nimport k \"k.dll\" {\nX :: fn \"c\" x\n}\n", .E0201, 41},
		{"module m\n\nimport k \"k.dll\" {\nX :: fn \"c\" (a: u32", .E0204, 48},
		{"module m\n\nimport k \"k.dll\" {\nX :: fn \"c\" () ->", .E0204, 46},
	}
	for c in cuts {
		_, found := syntax.parse(c.source, context.temp_allocator)
		expect(t, len(found) == 1 && found[0].code == c.code && found[0].span.start == c.at, "%q gives %v, expected %v at %d", c.source, found, c.code, c.at)
	}

	// A repeated attribute on the last line, with no LF after it: the fix
	// takes its line up to the end of the file.
	at_end := "module m\n\nf :: fn()\n\t#cpu avx2\n\t#cpu avx2"
	_, twice := syntax.parse(at_end, context.temp_allocator)
	line := syntax.Span{strings.last_index_byte(at_end, '\n') + 1, len(at_end)}
	removed := false
	if len(twice) == 1 && twice[0].code == .E0206 {
		if fix, has := twice[0].fix.?; has && fix.certain && len(fix.edits) == 1 {
			removed = fix.edits[0].span == line && fix.edits[0].text == ""
		}
	}
	expect(t, removed, "a repeated attribute at the end of the file gives %v, expected E0206 with a fix that deletes %v", twice, line)

	// A lexical error stops the file before the parser: its diagnostics only.
	lexed, lexical := syntax.parse("module m\n\nX :: u8 010\nY :: u8 +\n", context.temp_allocator)
	expect(t, len(lexical) == 1 && lexical[0].code == .E0107 && len(lexed.decls) == 0, "a lexical error gives %v and %d declarations", lexical, len(lexed.decls))
}

@(private = "file")
slice_equal :: proc(a, b: $S/[]$E) -> bool {
	if len(a) != len(b) { return false }
	for x, i in a {
		if x != b[i] { return false }
	}
	return true
}

// The tree as text: one line a declaration and a body line, its parts
// indented below it, expressions in prefix form with every operator written,
// so the shape of the tree shows and nothing is printed as the source had it.
dump :: proc(file: syntax.File) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintln(&b, "module", file.module.text)
	for u in file.uses { fmt.sbprintfln(&b, "use %s %s", u.name.text, quoted(u.path)) }
	for d in file.decls {
		switch k in d.kind {
		case syntax.Constant:
			fmt.sbprintfln(&b, "const %s %s %s", d.name.text, k.type.text, expr(k.value))
		case syntax.Data:
			fmt.sbprintf(&b, "data %s %s", d.name.text, "writable" if k.writable else "readonly")
			if align, has := k.align.?; has { fmt.sbprintf(&b, " (align %s)", expr(align)) }
			switch v in k.value {
			case syntax.String_Literal:
				fmt.sbprintln(&b, "", quoted(v))
			case syntax.Data_Scalar:
				fmt.sbprintln(&b, "", v.type.text, expr(v.value))
			case syntax.Data_Array:
				fmt.sbprintf(&b, " %s (array", v.type.text)
				for e in v.values { fmt.sbprint(&b, "", expr(e)) }
				fmt.sbprintln(&b, ")")
			case syntax.Data_Zero:
				fmt.sbprintfln(&b, " (zero %s)", expr(v.count))
			}
		case syntax.Layout:
			fmt.sbprintfln(&b, "layout %s (size %s) (align %s)", d.name.text, expr(k.size), expr(k.align))
			for field in k.fields { fmt.sbprintfln(&b, "  field %s %s @%s", field.name.text, mem_type(field.type), expr(field.offset)) }
		case syntax.Import:
			fmt.sbprintfln(&b, "import %s %s", d.name.text, quoted(k.library))
			for entry in k.functions {
				fmt.sbprintf(&b, "  fn %s %s", entry.name.text, quoted(entry.convention))
				for pm in entry.params { fmt.sbprintf(&b, " %s:%s", pm.name.text, pm.type.text) }
				if result, has := entry.result.?; has { fmt.sbprint(&b, " ->", result.text) }
				fmt.sbprintln(&b)
			}
		case syntax.Function:
			dump_function(&b, d.name.text, k)
		}
	}
	return strings.to_string(b)
}

@(private = "file")
dump_function :: proc(b: ^strings.Builder, name: string, fn: syntax.Function) {
	fmt.sbprint(b, "fn", name)
	if convention, has := fn.convention.?; has { fmt.sbprint(b, "", quoted(convention)) }
	fmt.sbprintln(b)
	params :: proc(b: ^strings.Builder, what: string, list: []syntax.Param) {
		if len(list) == 0 { return }
		fmt.sbprint(b, " ", what, sep = "")
		for pm in list { fmt.sbprintf(b, " %s:%s", pm.name.text, pm.type.text) }
		fmt.sbprintln(b)
	}
	params(b, " params", fn.params)
	params(b, " results", fn.results)
	for a in fn.attributes { fmt.sbprintln(b, "  ", attribute(a), sep = "") }
	if locals, has := fn.locals.?; has {
		fmt.sbprint(b, "  locals")
		for l in locals { fmt.sbprintf(b, " %s:%s%s", l.name.text, "slot " if l.slot else "", mem_type(l.type)) }
		fmt.sbprintln(b)
	}
	if body, has := fn.body.?; has {
		fmt.sbprintln(b, "  body")
		dump_lines(b, body, "    ")
	}
}

@(private = "file")
dump_lines :: proc(b: ^strings.Builder, lines: []syntax.Body_Line, indent: string) {
	for line in lines {
		strings.write_string(b, indent)
		switch l in line {
		case syntax.Label_Line:
			fmt.sbprintln(b, "label", l.label.text)
		case syntax.Instruction:
			strings.write_string(b, l.mnemonic.text)
			for s in l.suffixes { fmt.sbprint(b, ".", s.text, sep = "") }
			operands(b, l.operands)
		case syntax.Call:
			strings.write_string(b, "call")
			if l.grouped { strings.write_string(b, " (") }
			for d, i in l.dests { fmt.sbprint(b, "" if l.grouped && i == 0 else " ", d.text, sep = "") }
			if l.grouped { strings.write_string(b, ")") }
			fmt.sbprint(b, " <-", qualified(l.callee))
			operands(b, l.args)
		case syntax.L0_Block:
			fmt.sbprint(b, l.target.text)
			for c in l.clauses {
				fmt.sbprint(b, " (", syntax.CLAUSE_NAMES[c.kind], sep = "")
				for bind in c.binds {
					fmt.sbprint(b, "", bind.name.text)
					if pin, has := bind.pin.?; has { fmt.sbprint(b, "=", pin.text, sep = "") }
				}
				for q in c.clobbers { fmt.sbprint(b, "", qualified(q)) }
				strings.write_string(b, ")")
			}
			fmt.sbprintln(b)
			dump_lines(b, l.lines, strings.concatenate({indent, "  "}, context.temp_allocator))
		}
	}
}

@(private = "file")
operands :: proc(b: ^strings.Builder, list: []syntax.Operand) {
	for o in list {
		switch v in o {
		case syntax.Expr:
			fmt.sbprint(b, "", expr(v))
		case syntax.Memory:
			fmt.sbprintf(b, " [%s]", expr(v.address))
		case syntax.Address:
			fmt.sbprint(b, " &", v.name.text, sep = "")
		case syntax.Nil:
			strings.write_string(b, " nil")
		case syntax.Name:
			fmt.sbprint(b, "", v.text)
		}
	}
	fmt.sbprintln(b)
}

@(private = "file")
attribute :: proc(a: syntax.Attribute) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, syntax.ATTRIBUTE_NAMES[a.kind])
	if symbol, has := a.symbol.?; has { fmt.sbprint(&b, "", quoted(symbol)) }
	if w, has := a.word.?; has { fmt.sbprint(&b, "", w.text) }
	for r in a.regions {
		fmt.sbprint(&b, "", r.name.text)
		if range, has := r.range.?; has { fmt.sbprintf(&b, "[%s..%s]", expr(range[0]), expr(range[1])) }
	}
	for item in a.aligns { fmt.sbprintf(&b, " %s=%s", item.name.text, expr(item.value)) }
	for feature in a.features { fmt.sbprint(&b, "", feature.text) }
	for q in a.clobbers { fmt.sbprint(&b, "", qualified(q)) }
	return strings.to_string(b)
}

@(private = "file")
mem_type :: proc(m: syntax.Mem_Type) -> string {
	b := strings.builder_make(context.temp_allocator)
	for count in m.counts { fmt.sbprintf(&b, "[%s]", expr(count)) }
	strings.write_string(&b, m.element.text)
	return strings.to_string(b)
}

@(private = "file")
qualified :: proc(q: syntax.Qualified) -> string {
	if second, has := q.second.?; has { return fmt.tprintf("%s.%s", q.first.text, second.text) }
	return q.first.text
}

@(private = "file")
quoted :: proc(s: syntax.String_Literal) -> string {
	return syntax.quote(transmute([]byte)s.value, context.temp_allocator)
}

// (+ a b), (- a b) for a subtracted term, (* a b), (neg a), (group a), and
// (len d), (size_of L), (align_of L); a lone factor is itself.
@(private = "file")
expr :: proc(e: syntax.Expr) -> string {
	if len(e.terms) == 1 && !e.terms[0].minus { return term(e.terms[0]) }
	// Left to right: the last term's operator is the outermost.
	b := strings.builder_make(context.temp_allocator)
	#reverse for t, i in e.terms {
		if i == 0 { continue }
		strings.write_string(&b, "(- " if t.minus else "(+ ")
	}
	strings.write_string(&b, term(e.terms[0]))
	for t, i in e.terms {
		if i == 0 { continue }
		fmt.sbprintf(&b, " %s)", term(t))
	}
	return strings.to_string(b)
}

@(private = "file")
term :: proc(t: syntax.Term) -> string {
	if len(t.factors) == 1 { return factor(t.factors[0]) }
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "(*")
	for f in t.factors { fmt.sbprint(&b, "", factor(f)) }
	strings.write_string(&b, ")")
	return strings.to_string(b)
}

@(private = "file")
factor :: proc(f: syntax.Factor) -> string {
	s: string
	switch f.kind {
	case .Int:
		s = f.text
		if strings.has_prefix(s, "0x") { s = strings.concatenate({"0x", strings.to_upper(s[2:], context.temp_allocator)}, context.temp_allocator) }
	case .Float:
		s = f.text
	case .Name:
		s = qualified(f.name)
	case .Len, .Size_Of, .Align_Of:
		s = fmt.tprintf("(%s %s)", syntax.BUILTINS[f.kind], f.name.first.text)
	case .Group:
		s = fmt.tprintf("(group %s)", expr(f.group^))
	}
	return fmt.tprintf("(neg %s)", s) if f.negative else s
}
