// The lexer and the formatter (src/syntax): the examples of docs/language.md
// as fixtures, the canonical layout and its idempotence, every token with its
// span, every diagnostic the two give in its text form, the catalogue against
// docs/diagnostics.md, and input that is cut or damaged.
package testing

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"

import "../syntax"

add_syntax_tests :: proc(suite: ^Suite) {
	add(suite, "syntax.examples", test_syntax_examples)
	add(suite, "syntax.fmt.examples", test_fmt_examples)
	add(suite, "syntax.fmt.cli", test_fmt_cli)
	add(suite, "syntax.diagnostics", test_syntax_diagnostics)
	add(suite, "syntax.tokens", test_syntax_tokens)
	add(suite, "syntax.catalogue", test_syntax_catalogue)
	add(suite, "syntax.fixes", test_syntax_fixes)
	add(suite, "syntax.damaged", test_syntax_damaged)
	add(suite, "syntax.render", test_syntax_render)
	add(suite, "syntax.fmt.files", test_fmt_files)
	add(suite, "syntax.fmt.layout", test_fmt_layout)
}

// Layout the examples do not show: an export name, a scale of 0x1 and of
// 0b01, two comments that would share a line, comment lines in groups, and a
// string with UTF-8 in it; and the \x escape for a byte that is not UTF-8.
@(private = "file")
test_fmt_layout :: proc(t: ^T) {
	formats_to(t, "export", "module m\n\nf :: fn() #export \"f2\" ---\n", "module m\n\nf :: fn()\n\t#export \"f2\"\n\t---\n")
	formats_to(t, "scale", "module m\n\nf :: fn(b: ptr, i: u64) -> (r: u8) {\n\tmov r, [b + i*0x1]\n\tret\n}\n", "module m\n\nf :: fn(b: ptr, i: u64) -> (r: u8) {\n\tmov r, [b + i]\n\tret\n}\n")
	formats_to(t, "scale-binary", "module m\n\nf :: fn(b: ptr, i: u64) -> (r: u8) {\n\tmov r, [b + i*0b01]\n\tret\n}\n", "module m\n\nf :: fn(b: ptr, i: u64) -> (r: u8) {\n\tmov r, [b + i]\n\tret\n}\n")
	formats_to(t, "comments", "module m\n\nf :: fn(a: u8, // one\n\tb: u8) --- // two\n", "module m\n\n// one\nf :: fn(a: u8, b: u8) --- // two\n")
	// Comment lines in groups: above the module line they close up; above a
	// declaration a blank line between two groups stays.
	formats_to(t, "comment-groups", "// a\n\n// b\nmodule m\n\n// c\n\n// d\n// e\nX :: u64 5\n", "// a\n// b\nmodule m\n\n// c\n\n// d\n// e\nX :: u64 5\n")
	formats_to(t, "utf-8", "module m\n\ns :: rodata \"café\"\n", "module m\n\ns :: rodata \"café\"\n")
	quoted := syntax.quote({'a', 0xFF, '"'}, context.temp_allocator)
	expect(t, quoted == `"a\xFF\""`, "quoted as %s", quoted)
}

// The parts of the text form no case file reaches: the window on a long line
// (at its start, middle and end), a span over lines, more notes than are
// shown, a value cut to the placeholder limit, and a file never read.
@(private = "file")
test_syntax_render :: proc(t: ^T) {
	context.allocator = context.temp_allocator
	a :: proc(n: int) -> string { return strings.repeat("a", n) }
	pad :: proc(n: int) -> string { return strings.repeat(" ", n) }
	long := strings.concatenate({"x :: rodata \"", a(280), "\"\n"})
	notes := []syntax.Note{{{0, 1}, "one"}, {{2, 3}, "two"}, {{4, 5}, "three"}, {{6, 7}, "four"}}
	closes :: "error E0205: a closes nothing\n"
	cases := [?]struct {
		source: string,
		d:      syntax.Diagnostic,
		want:   string,
	} {
		// The window: 97 columns and ... at the end cut, 94 and ... at both,
		// 97 and ... at the start.
		{long, syntax.diagnostic(.E0205, {20, 21}, {{"close", "a"}}), fmt.tprint("f.aasm:1:21: ", closes, "1 | x :: rodata \"", a(84), "...\n  | ", pad(20), "^\n", sep = "")},
		{long, syntax.diagnostic(.E0205, {150, 152}, {{"close", "a"}}), fmt.tprint("f.aasm:1:151: ", closes, "1 | ...", a(94), "...\n  |    ", pad(30), "^^\n", sep = "")},
		{long, syntax.diagnostic(.E0205, {280, 290}, {{"close", "a"}}), fmt.tprint("f.aasm:1:281: ", closes, "1 | ...", a(96), "\"\n  |    ", pad(83), "^^^^^^^^^^\n", sep = "")},
		// Two bytes a character: the clip around the mark keeps whole ones.
		{strings.concatenate({strings.repeat("é", 300), "\n"}), syntax.diagnostic(.E0205, {300, 302}, {{"close", "a"}}), fmt.tprint("f.aasm:1:301: ", closes, "1 | ...", strings.repeat("é", 94), "...\n  |    ", pad(30), "^\n", sep = "")},
		// Over four lines, and over two.
		{"ab\ncd\nef\ngh\n", syntax.diagnostic(.E0205, {1, 10}, {{"close", "a"}}), fmt.tprint("f.aasm:1:2: ", closes, "1 | ab\n  |  ^\n  | ... 2 lines ...\n4 | gh\n  | ^\n", sep = "")},
		{"ab\ncd\n", syntax.diagnostic(.E0205, {1, 5}, {{"close", "a"}}), fmt.tprint("f.aasm:1:2: ", closes, "1 | ab\n  |  ^\n2 | cd\n  | ^^\n", sep = "")},
		{"abcdefgh\n", {code = .E0205, span = {0, 1}, args = {{"close", "a"}}, notes = notes}, fmt.tprint("f.aasm:1:1: ", closes, "1 | abcdefgh\n  | ^\nnote: f.aasm:1:1: one\nnote: f.aasm:1:3: two\nnote: +2 more (aasm explain E0205 --at f.aasm:1:1)\n", sep = "")},
		{"x\n", syntax.diagnostic(.E0201, {0, 1}, {{"expected", "a name"}, {"found", strings.repeat("y", 70)}}), fmt.tprint("f.aasm:1:1: error E0201: expected a name, found ", strings.repeat("y", 48), "...(+22 bytes)\n1 | x\n  | ^\n", sep = "")},
		{"", syntax.diagnostic(.E0901, {}, {{"path", "f.aasm"}, {"reason", "no such file"}}), "f.aasm:1:1: error E0901: cannot read f.aasm: no such file\n"},
	}
	for c in cases {
		got := rendered("f.aasm", c.source, {c.d})
		expect(t, got == c.want, "%v renders as:\n%s", c.d.code, got)
	}
}

// aasm fmt on what is not a file it can read, and used wrongly: exit 2.
@(private = "file")
test_fmt_files :: proc(t: ^T) {
	if !needs_processes(t) { return }
	temp, err := os.make_directory_temp("", "aasm-fmt-*", context.temp_allocator)
	if !expect(t, err == nil, "no temporary folder: %v", err) { return }
	defer os.remove_all(temp)
	big, _ := os.join_path({temp, "big.aasm"}, context.temp_allocator)
	data := make([]byte, syntax.MAX_SOURCE + 1, context.temp_allocator)
	if !expect(t, os.write_entire_file(big, data) == nil, "cannot write %s", big) { return }

	exits(t, aasm_in(t, temp, "fmt", "big.aasm"), syntax.EXIT_TOOL, "big.aasm:1:1: error E0902: big.aasm is 16777217 bytes; v0 reads files up to 16 MiB\n")
	exits(t, aasm_in(t, temp, "fmt", "none\\gone.aasm"), syntax.EXIT_TOOL, "none/gone.aasm:1:1: error E0901: cannot read none/gone.aasm: ")
	exits(t, aasm_in(t, temp, "fmt", "."), syntax.EXIT_TOOL, ".:1:1: error E0901: cannot read .: ")
	exits(t, aasm(t, "fmt"), syntax.EXIT_TOOL,"aasm: aasm fmt takes one file (aasm help)")
	exits(t, aasm(t, "fmt", "a.aasm", "b.aasm"), syntax.EXIT_TOOL, "aasm fmt takes one file")
	exits(t, aasm(t, "fmt", "--write"), syntax.EXIT_TOOL, "aasm fmt takes one file")
}

// Every kind of token, each with its exact span.
@(private = "file")
test_syntax_tokens :: proc(t: ^T) {
	source := "a :: b: , ; ( ) [ ] { } -> --- @ + - * & x.y = #cpu .l 0xFF 0b1 1.5e-3 \"s\\n\" // c\n"
	want := [?]syntax.Token {
		{.Ident, 0, 1}, {.Double_Colon, 2, 4}, {.Ident, 5, 6}, {.Colon, 6, 7}, {.Comma, 8, 9},
		{.Semicolon, 10, 11}, {.Open_Paren, 12, 13}, {.Close_Paren, 14, 15}, {.Open_Bracket, 16, 17},
		{.Close_Bracket, 18, 19}, {.Open_Brace, 20, 21}, {.Close_Brace, 22, 23}, {.Arrow, 24, 26},
		{.Dashes, 27, 30}, {.At, 31, 32}, {.Plus, 33, 34}, {.Minus, 35, 36}, {.Star, 37, 38},
		{.Amp, 39, 40}, {.Ident, 41, 42}, {.Dot, 42, 43}, {.Ident, 43, 44}, {.Equals, 45, 46},
		{.Attr, 47, 51}, {.Label, 52, 54}, {.Int, 55, 59}, {.Int, 60, 63}, {.Float, 64, 70},
		{.String, 71, 76}, {.Comment, 77, 81}, {.Newline, 81, 82}, {.End, 82, 82},
	}
	tokens, diagnostics := syntax.lex(source, context.temp_allocator)
	if !expect(t, len(diagnostics) == 0, "%s", rendered("tokens", source, diagnostics)) { return }
	if !expect(t, len(tokens) == len(want), "%d tokens, expected %d: %v", len(tokens), len(want), tokens) { return }
	for token, i in tokens {
		expect(t, token == want[i], "token %d is %v %q, expected %v", i, token, source[token.start:token.end], want[i])
	}
}

// The catalogue of src/syntax is the table of docs/diagnostics.md, row for
// row: each code's stage and its template.
@(private = "file")
test_syntax_catalogue :: proc(t: ^T) {
	doc, ok := read_file(t, "docs", "diagnostics.md")
	if !ok { return }
	for code in syntax.Code {
		entry := syntax.CATALOGUE[code]
		stage := STAGE_NAMES[entry.stage]
		row := fmt.tprintf("\n| %v | %s | `%s` |", code, stage, entry.template)
		expect(t, strings.contains(doc, row), "docs/diagnostics.md has no row%s", row)
	}
}

// Every certain fix, applied, takes its diagnostic away and brings no code
// that was not there.
@(private = "file")
test_syntax_fixes :: proc(t: ^T) {
	folder, _ := os.join_path({t.root, "tests", "fixtures", "syntax", "errors"}, context.temp_allocator)
	entries, err := os.read_all_directory_by_path(folder, context.temp_allocator)
	if !expect(t, err == nil, "cannot list %s: %v", folder, err) { return }
	applied := 0
	for entry in entries {
		if !strings.has_suffix(entry.name, ".aasm") { continue }
		source, _ := read_file(t, "tests", "fixtures", "syntax", "errors", entry.name)
		_, before := syntax.format(source, context.temp_allocator)
		for d in before {
			fix, has := d.fix.?
			if !has || !fix.certain { continue }
			fixed := apply(source, fix.edits)
			_, after := syntax.format(fixed, context.temp_allocator)
			expect(t, count(after, d.code) < count(before, d.code), "%s: the fix of %v at %d leaves it:\n%s", entry.name, d.code, d.span.start, fixed)
			for a in after {
				expect(t, count(before, a.code) > 0, "%s: the fix of %v brings %v:\n%s", entry.name, d.code, a.code, fixed)
			}
			applied += 1
		}
	}
	expect(t, applied >= 10, "only %d certain fixes in the cases", applied)
}

// The text form of diagnostics, as aasm fmt writes it.
rendered :: proc(file, source: string, diagnostics: []syntax.Diagnostic) -> string {
	out := strings.builder_make(context.temp_allocator)
	syntax.render(strings.to_writer(&out), file, source, diagnostics)
	return strings.to_string(out)
}

// source with edits made, each span read against source as it was.
apply :: proc(source: string, edits: []syntax.Edit) -> string {
	out := strings.builder_make(context.temp_allocator)
	at := 0
	for e in edits {
		strings.write_string(&out, source[at:e.span.start])
		strings.write_string(&out, e.text)
		at = e.span.end
	}
	strings.write_string(&out, source[at:])
	return strings.to_string(out)
}

count :: proc(diagnostics: []syntax.Diagnostic, code: syntax.Code) -> int {
	n := 0
	for d in diagnostics { n += int(d.code == code) }
	return n
}

// Every example cut at every byte, and with every byte replaced by a few
// others: formatting gives text or diagnostics (whose text form is made too),
// never a crash, and text it gives formats to itself.
@(private = "file")
test_syntax_damaged :: proc(t: ^T) {
	runs := 0
	for name in EXAMPLES {
		source, ok := read_file(t, "tests", "fixtures", "syntax", strings.concatenate({name, ".aasm"}, context.temp_allocator))
		if !ok { continue }
		damaged := make([]byte, len(source), context.temp_allocator)
		for i in 0 ..< len(source) {
			survives(t, name, source[:i])
			copy(damaged, source)
			for b in ([?]byte{0x00, '\n', '"', '\\', '{', '}', '(', '[', ':', '#', '.', 0xC3, 0xFF}) {
				damaged[i] = b
				survives(t, name, string(damaged))
				runs += 1
			}
		}
	}
	expect(t, runs > 10_000, "only %d damaged inputs", runs)
}

@(private = "file")
survives :: proc(t: ^T, name, source: string) {
	// Each run in an arena of its own, so the thousands of them stay small.
	arena: virtual.Arena
	if !expect(t, virtual.arena_init_growing(&arena) == nil, "no arena") { return }
	defer virtual.arena_destroy(&arena)
	context.temp_allocator = virtual.arena_allocator(&arena)
	text, diagnostics := syntax.format(source, context.temp_allocator)
	if len(diagnostics) > 0 {
		rendered(name, source, diagnostics)
		return
	}
	again, more := syntax.format(text, context.temp_allocator)
	expect(t, len(more) == 0 && again == text, "%s: damaged input formats to text that does not format to itself:\n%q\n%q", name, source, text)
	expect(t, keeps_tree(source), "%s: aasm fmt changes the tree of damaged input:\n%q", name, source)
}

// aasm fmt run, as a person runs it, on each NAME.aasm of
// tests/fixtures/syntax/errors: exit 1 and NAME.stderr on standard error,
// byte for byte. Together they give every lex and parse code.
@(private = "file")
test_syntax_diagnostics :: proc(t: ^T) {
	if !needs_processes(t) { return }
	folder, _ := os.join_path({t.root, "tests", "fixtures", "syntax", "errors"}, context.temp_allocator)
	entries, err := os.read_all_directory_by_path(folder, context.temp_allocator)
	if !expect(t, err == nil, "cannot list %s: %v", folder, err) { return }
	given: [syntax.Code]bool
	for entry in entries {
		name, is_case := strings.substring_to(entry.name, len(entry.name) - len(".aasm"))
		if !is_case || !strings.has_suffix(entry.name, ".aasm") { continue }
		want, ok := read_file(t, "tests", "fixtures", "syntax", "errors", strings.concatenate({name, ".stderr"}, context.temp_allocator))
		if !ok { continue }
		result := aasm_in(t, folder, "fmt", entry.name)
		expect(t, result.code == syntax.EXIT_ERRORS && result.output == want, "%s: exit %d, standard error:\n%s", entry.name, result.code, result.output)
		for code in syntax.Code {
			given[code] ||= strings.contains(want, fmt.tprintf(" error %v: ", code))
		}
	}
	for code in syntax.Code {
		if syntax.CATALOGUE[code].stage <= .Parse && code < .E0901 { expect(t, given[code], "no case in %s gives %v", folder, code) }
	}
}

// The fixtures of docs/language.md, in its order.
EXAMPLES := [?]string {
	"lex-literals",
	"module-use",
	"registers",
	"const",
	"data",
	"layout",
	"import",
	"fn-add",
	"fn-results",
	"contract",
	"sum-loop",
	"memory",
	"ops-m3",
	"branches",
	"loops",
	"addressing",
	"calls",
	"clobbers",
	"l0-x64",
	"fmt-in",
	"fmt-out",
}

// A file of the repository, by its path from the root.
read_file :: proc(t: ^T, path: ..string) -> (text: string, ok: bool) {
	parts := make([dynamic]string, context.temp_allocator)
	append(&parts, t.root)
	append(&parts, ..path)
	full, _ := os.join_path(parts[:], context.temp_allocator)
	data, err := os.read_entire_file(full, context.temp_allocator)
	if !expect(t, err == nil, "cannot read %s: %v", full, err) { return }
	return string(data), true
}

@(private = "file")
fixture_path :: proc(t: ^T, name: string) -> string {
	path, _ := os.join_path({t.root, "tests", "fixtures", "syntax", name}, context.temp_allocator)
	return path
}

// Each example of language.md is its fixture file, byte for byte, and every
// fixture named there is one of EXAMPLES.
@(private = "file")
test_syntax_examples :: proc(t: ^T) {
	language, ok := read_file(t, "docs", "language.md")
	if !ok { return }
	MARK :: "\n<!-- fixture: "
	found := 0
	rest := language
	for {
		at := strings.index(rest, MARK)
		if at < 0 { break }
		rest = rest[at + len(MARK):]
		name := rest[:strings.index(rest, " -->")]
		open := strings.index(rest, "```aasm\n") + len("```aasm\n")
		body := rest[open:]
		body = body[:strings.index(body, "```\n")]
		if !expect(t, found < len(EXAMPLES) && EXAMPLES[found] == name, "language.md names fixture %q, the test expects %q", name, EXAMPLES[min(found, len(EXAMPLES) - 1)]) { return }
		fixture, read := read_file(t, "tests", "fixtures", "syntax", strings.concatenate({name, ".aasm"}, context.temp_allocator))
		if read { expect(t, fixture == body, "tests/fixtures/syntax/%s.aasm differs from its example in language.md", name) }
		found += 1
	}
	expect(t, found == len(EXAMPLES), "language.md has %d fixtures, the test expects %d", found, len(EXAMPLES))
}

// Every example formats to itself (fmt-in to fmt-out), and formatting again
// changes nothing.
@(private = "file")
test_fmt_examples :: proc(t: ^T) {
	for name in EXAMPLES {
		source, ok := read_file(t, "tests", "fixtures", "syntax", strings.concatenate({name, ".aasm"}, context.temp_allocator))
		if !ok { continue }
		want := source
		if name == "fmt-in" { want, ok = read_file(t, "tests", "fixtures", "syntax", "fmt-out.aasm") }
		formats_to(t, name, source, want)
	}
}

// source formats to want with no diagnostic, and want to itself.
@(private = "file")
formats_to :: proc(t: ^T, name, source, want: string) {
	text, diagnostics := syntax.format(source, context.temp_allocator)
	if !expect(t, len(diagnostics) == 0, "%s: %s", name, rendered(name, source, diagnostics)) { return }
	if !expect(t, text == want, "%s formats to:\n%s\nexpected:\n%s", name, text, want) { return }
	again, more := syntax.format(text, context.temp_allocator)
	expect(t, len(more) == 0 && again == text, "%s: formatting twice gives:\n%s", name, again)
}

// aasm fmt FILE, as a person runs it.
@(private = "file")
test_fmt_cli :: proc(t: ^T) {
	if !needs_processes(t) { return }
	want, ok := read_file(t, "tests", "fixtures", "syntax", "fmt-out.aasm")
	if !ok { return }
	result := aasm(t, "fmt", fixture_path(t, "fmt-in.aasm"))
	expect(t, result.code == syntax.EXIT_OK && result.output == want, "exit %d:\n%s", result.code, result.output)
}
