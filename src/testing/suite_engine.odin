// `aasm build`, `run` and `query` as a person runs them, and the engine's
// failures no command line reaches.
package testing

import "core:os"
import "core:strings"

import "../engine"
import "../format/pe"
import "../process"
import "../syntax"

add_engine_tests :: proc(suite: ^Suite) {
	add(suite, "cli.build", test_cli_build)
	add(suite, "cli.build-refuses-errors", test_cli_build_refuses)
	add(suite, "cli.run", test_cli_run)
	add(suite, "cli.query", test_cli_query)
	add(suite, "engine.faults", test_engine_faults)
	add(suite, "engine.run-report", test_engine_run_report)
	add(suite, "engine.json", test_engine_json)
	add(suite, "engine.remove-folder", test_remove_folder)
	add(suite, "process.output-limit", test_output_limit)
}

@(private = "file")
SUMMARY_OK :: `{"summary":{"errors":0,"warnings":0,"shown":0,"omitted":0}}` + "\n"

// The fixture folders, and a temporary one the caller removes.
@(private = "file")
folders :: proc(t: ^T) -> (ir_folder, engine_folder, temp: string, ok: bool) {
	if !needs_processes(t) { return }
	ir_folder, _ = os.join_path({t.root, "tests", "fixtures", "ir"}, context.temp_allocator)
	engine_folder, _ = os.join_path({t.root, "tests", "fixtures", "engine"}, context.temp_allocator)
	made, err := os.make_directory_temp("", "aasm-test-*", context.temp_allocator)
	if !expect(t, err == nil, "no temporary folder: %v", err) { return }
	temp, _ = strings.replace_all(made, "\\", "/", context.temp_allocator)
	temp = strings.concatenate({temp, "/"}, context.temp_allocator)
	return ir_folder, engine_folder, temp, true
}

@(private = "file")
joined :: proc(parts: ..string) -> string {
	return strings.concatenate(parts, context.temp_allocator)
}

// The program is written where -o says, or beside its source, the same bytes
// each time, and Windows runs it to the sum the source asks for.
@(private = "file")
test_cli_build :: proc(t: ^T) {
	ir_folder, _, temp, ok := folders(t)
	if !ok { return }
	defer os.remove_all(temp)

	exe := joined(temp, "add.exe")
	built := aasm_in(t, ir_folder, "build", "fn-add.aasm", "-o", exe)
	exits(t, built, syntax.EXIT_OK, joined("built ", exe, " (1536 bytes)"))
	result, started := process.run({exe}, 30_000, context.temp_allocator)
	expect(t, started && result.code == 5, "the program: started %v, exit %d, not 2+3", started, result.code)

	// With no -o the program is named after the source, beside it.
	source, _ := read_file(t, "tests", "fixtures", "ir", "fn-add.aasm")
	if !expect(t, os.write_entire_file(joined(temp, "sum.aasm"), source) == nil, "cannot write the source") { return }
	exits(t, aasm_in(t, temp, "build", "sum.aasm"), syntax.EXIT_OK, "built sum.exe (1536 bytes)")
	first, _ := os.read_entire_file(exe, context.temp_allocator)
	second, _ := os.read_entire_file(joined(temp, "sum.exe"), context.temp_allocator)
	expect(t, len(first) == 1536 && string(first) == string(second), "two builds differ: %d and %d bytes", len(first), len(second))
	expect(t, engine.default_output("a/b.s", context.temp_allocator) == "a/b.s.exe", "a name without .aasm keeps its own")

	json := aasm_in(t, ir_folder, "build", "fn-add.aasm", "-o", exe, "--json")
	expect(t, json.code == syntax.EXIT_OK, "exit %d", json.code)
	has(t, json.output, joined(`{"build":{"path":"`, exe, `","bytes":1536,"sha256":"`), `"}}` + "\n" + SUMMARY_OK)

	// The source is never written over, and a place that cannot be written is
	// said.
	exits(t, aasm_in(t, temp, "build", "sum.aasm", "-o", "SUM.aasm"), syntax.EXIT_TOOL, "SUM.aasm is the source file")
	kept, _ := os.read_entire_file(joined(temp, "sum.aasm"), context.temp_allocator)
	expect(t, string(kept) == source, "the source changed")
	exits(t, aasm_in(t, temp, "build", "sum.aasm", "-o", "none/there.exe"), syntax.EXIT_TOOL, "aasm: cannot write none/there.exe: ")

	exits(t, aasm(t, "build"), syntax.EXIT_TOOL, "aasm build takes one file")
	exits(t, aasm(t, "build", "a", "b"), syntax.EXIT_TOOL, "aasm build takes one file")
	exits(t, aasm(t, "build", "a", "-o"), syntax.EXIT_TOOL, "-o needs a value")
	exits(t, aasm(t, "build", "a", "--budget", "1"), syntax.EXIT_TOOL, `unknown option "--budget"`)
}

// semantics.md ERR-6: a program with any error is not built, whether the
// error is the source's, the target's or the tool's.
@(private = "file")
test_cli_build_refuses :: proc(t: ^T) {
	_, engine_folder, temp, ok := folders(t)
	if !ok { return }
	defer os.remove_all(temp)
	exe := joined(temp, "no.exe")

	typo := aasm_in(t, engine_folder, "build", "typo.aasm", "-o", exe)
	exits(t, typo, syntax.EXIT_ERRORS, "typo.aasm:7:14: error E0301: unknown name STPE")
	// The JSON of docs/diagnostics.md, fixture diag-E0301, byte for byte.
	json := aasm_in(t, engine_folder, "build", "typo.aasm", "-o", exe, "--json")
	doc, _ := read_file(t, "docs", "diagnostics.md")
	line := `{"code":"E0301","severity":"error","stage":"resolve","span":{"file":"typo.aasm","start":{"line":7,"col":14,"byte":84},"end":{"line":7,"col":18,"byte":88}},"message":"unknown name STPE","args":{"name":"STPE"},"fix":{"certain":false,"edits":[{"span":{"file":"typo.aasm","start":{"line":7,"col":14,"byte":84},"end":{"line":7,"col":18,"byte":88}},"text":"STEP"}]},"notes":[]}` + "\n" + `{"summary":{"errors":1,"warnings":0,"shown":1,"omitted":0}}` + "\n"
	expect(t, strings.contains(doc, line), "the line is no longer the one of docs/diagnostics.md")
	expect(t, json.code == syntax.EXIT_ERRORS && json.output == line, "exit %d:\n%s", json.code, json.output)

	// The target's limits, found past the check.
	exits(t, aasm_in(t, engine_folder, "build", "nobody.aasm", "-o", exe), syntax.EXIT_TOOL, "nobody.aasm:5:1: error E0905: an #entry function with no body", "nobody.aasm:10:2: error E0905: a call to a function with no body (outer)")
	library, _ := os.join_path({t.root, "tests", "fixtures", "diagnostics", "E0311"}, context.temp_allocator)
	exits(t, aasm_in(t, library, "build", "library.aasm", "-o", exe, "--json"), syntax.EXIT_ERRORS, `{"code":"E0311","severity":"error","stage":"resolve"`)
	exits(t, aasm_in(t, engine_folder, "build", "missing.aasm", "-o", exe), syntax.EXIT_TOOL, "error E0901: cannot read missing.aasm")
	expect(t, !os.exists(exe), "a program with errors was written")
}

@(private = "file")
test_cli_run :: proc(t: ^T) {
	ir_folder, engine_folder, temp, ok := folders(t)
	if !ok { return }
	defer os.remove_all(temp)

	ran := aasm_in(t, ir_folder, "run", "fn-add.aasm")
	expect(t, ran.code == 5 && ran.output == "", "exit %d: %q", ran.code, ran.output)
	json := aasm_in(t, ir_folder, "run", "fn-add.aasm", "--json", "--timeout", "20000", "--budget", "0")
	expect(t, json.code == 5 && json.output == `{"run":{"exit_code":5,"timed_out":false,"output":"","omitted_bytes":0}}` + "\n" + SUMMARY_OK, "exit %d:\n%s", json.code, json.output)

	// A .trap check stops the program on its UD2 (docs/targets/win64.md), with
	// no error box.
	trapped := aasm_in(t, engine_folder, "run", "trap.aasm", "--json")
	exits(t, trapped, transmute(int)u64(0xFFFF_FFFF_C000_001D), `"exit_code":3221225501,"timed_out":false`)
	// The program is made with no error box, and its starter keeps its mode.
	quiet, kept := started_error_mode(t.exe)
	expect(t, quiet && kept, "a program may put up an error box (quiet %v), or aasm's own mode changed (kept %v)", quiet, kept)

	exits(t, aasm_in(t, ir_folder, "run", "fn-add.aasm", "--timeout", "0"), syntax.EXIT_TOOL, "ran past its time")
	exits(t, aasm_in(t, engine_folder, "run", "typo.aasm"), syntax.EXIT_ERRORS, "error E0301")
	exits(t, aasm(t, "run"), syntax.EXIT_TOOL, "aasm run takes one file")
	exits(t, aasm(t, "run", "x", "--timeout"), syntax.EXIT_TOOL, "--timeout needs a value")
	exits(t, aasm(t, "run", "x", "--timeout", "soon"), syntax.EXIT_TOOL, `--timeout takes a number from 0 to 2147483647, not "soon"`)
	exits(t, aasm(t, "run", "x", "--budget", "2147483648"), syntax.EXIT_TOOL, "--budget takes a number")
	exits(t, aasm(t, "run", "x", "-o", "y"), syntax.EXIT_TOOL, `unknown option "-o"`)
}

@(private = "file")
test_cli_query :: proc(t: ^T) {
	ir_folder, engine_folder, temp, ok := folders(t)
	if !ok { return }
	defer os.remove_all(temp)

	answers :: proc(t: ^T, folder, file, symbol, want: string) {
		got := aasm_in(t, folder, "query", file, symbol)
		expect(t, got.code == syntax.EXIT_OK && got.output == want, "%s %s: exit %d:\n%s", file, symbol, got.code, got.output)
	}
	answers(t, ir_folder, "fn-add.aasm", "add", "fn-add.aasm:3:1: function add.add\nsignature: fn(a: u32, b: u32) -> (r: u32)\nconvention: c\nfp: strict\nreads: none (worked out)\nwrites: none (worked out)\ninstructions: 3\n")
	answers(t, ir_folder, "fn-add.aasm", "add.main", "fn-add.aasm:9:1: function add.main\nsignature: fn() -> (code: u32)\nconvention: c\nentry: yes\nfp: strict\nreads: none (worked out)\nwrites: none (worked out)\ninstructions: 2\ncalls: add\n")
	answers(t, engine_folder, "shapes.aasm", "SMALL", "shapes.aasm:3:1: constant shapes.SMALL\ntype: u8\nvalue: 7\n")
	answers(t, ir_folder, "slice.aasm", "MINUS_ONE", "slice.aasm:5:1: constant slice.MINUS_ONE\ntype: i32\nvalue: -1\n")
	answers(t, engine_folder, "shapes.aasm", "sink", "shapes.aasm:5:1: function shapes.sink\nsignature: fn(p: ptr)\nconvention: win64\nfp: strict\nreads: any\nwrites: p\nbody: none here\n")
	answers(t, engine_folder, "shapes.aasm", "hidden", "shapes.aasm:10:1: function shapes.hidden\nsignature: fn(q: ptr)\nconvention: c\nfp: strict\nreads: any (worked out)\nwrites: memory through a local (worked out)\ninstructions: 4\ncalls: sink\n")
	answers(t, engine_folder, "shapes.aasm", "named", "shapes.aasm:17:1: function shapes.named\nsignature: fn()\nconvention: c\nexport: named_x\nfp: reassociate\nreads: none\nwrites: none\ninstructions: 1\n")
	answers(t, ir_folder, "slice.aasm", "pair", "slice.aasm:19:1: function slice.pair\nsignature: fn(a: i32, b: i32) -> (lo: i32, hi: i32)\nconvention: vectorcall\nexport: pair_i32\nfp: reassociate\nreads: none\nwrites: none\ninstructions: 5\n")

	relay := aasm_in(t, ir_folder, "query", "slice.aasm", "slice.relay", "--json")
	want := `{"query":{"id":"slice.relay","kind":"function","name":"relay","span":{"file":"slice.aasm","start":{"line":43,"col":1,"byte":591},"end":{"line":43,"col":6,"byte":596}},"convention":"c","params":[{"name":"d","type":"ptr"},{"name":"s","type":"ptr"}],"results":[],"entry":false,"export":null,"fp":"strict","reads":{"declared":false,"any":false,"params":["s"],"local":false},"writes":{"declared":false,"any":false,"params":["d"],"local":false},"defined":true,"instructions":5,"calls":["copy","relay"]}}` + "\n" + SUMMARY_OK
	expect(t, relay.code == syntax.EXIT_OK && relay.output == want, "exit %d:\n%s", relay.code, relay.output)
	exits(t, aasm_in(t, engine_folder, "query", "shapes.aasm", "named", "--json"), syntax.EXIT_OK, `"export":"named_x","fp":"reassociate"`, `"reads":{"declared":true,"any":false,"params":[],"local":false}`, `"calls":[]`)
	constant := aasm_in(t, ir_folder, "query", "slice.aasm", "LOW", "--json")
	expect(t, constant.output == `{"query":{"id":"slice.LOW","kind":"constant","name":"LOW","span":{"file":"slice.aasm","start":{"line":6,"col":1,"byte":80},"end":{"line":6,"col":4,"byte":83}},"type":"i8","value":"-128"}}` + "\n" + SUMMARY_OK, "%s", constant.output)

	exits(t, aasm_in(t, engine_folder, "query", "shapes.aasm", "nothing"), syntax.EXIT_TOOL, "aasm: shapes.aasm declares no nothing; it declares: SMALL, sink, hidden, named")
	// The module's name is taken off only with its point.
	exits(t, aasm_in(t, engine_folder, "query", "shapes.aasm", "shapes_sink"), syntax.EXIT_TOOL, "declares no shapes_sink")
	exits(t, aasm_in(t, engine_folder, "query", "typo.aasm", "next"), syntax.EXIT_ERRORS, "error E0301")
	exits(t, aasm(t, "query", "x"), syntax.EXIT_TOOL, "aasm query takes a file and a symbol")
}

// The faults of the emit stage, which no source can bring about: an assembly
// past its limit, and no memory for the image.
@(private = "file")
test_engine_faults :: proc(t: ^T) {
	path, _ := os.join_path({t.root, "tests", "fixtures", "ir", "fn-add.aasm"}, context.temp_allocator)
	checked := engine.check(path, "fn-add.aasm", context.temp_allocator)
	if !expect(t, len(checked.diagnostics) == 0, "fn-add.aasm: %v", checked.diagnostics) { return }

	failing := Failing_Allocator{backing = context.temp_allocator}
	cases := [?]struct {
		image: engine.Image,
		code:  string,
		text:  string,
		exit:  int,
	} {
		{engine.image(checked.module, context.temp_allocator, limit = 0), "E0999", "internal error in the x64 assembly: Too_Large; this is a bug in aasm", syntax.EXIT_TOOL},
		{engine.image(checked.module, context.temp_allocator, image_allocator = failing_allocator(&failing)), "E0904", "out of memory while writing the PE image", syntax.EXIT_TOOL},
		// A fixup out of range is the program's error, not the tool's.
		{{fault = pe.Diagnostic{"E0801", {}, "far"}}, "E0801", "far", syntax.EXIT_ERRORS},
	}
	for c in cases {
		for json in ([?]bool{false, true}) {
			out := strings.builder_make(context.temp_allocator)
			errors := strings.builder_make(context.temp_allocator)
			built := engine.Built{source = checked, image = c.image}
			context.allocator = context.temp_allocator
			status, stopped := engine.build_stopped("fn-add.aasm", built, json, strings.to_writer(&out), strings.to_writer(&errors))
			expect(t, stopped && status == c.exit && c.image.bytes == nil, "%s: stopped %v with %d", c.code, stopped, status)
			if json {
				has(t, strings.to_string(out), joined(`{"code":"`, c.code, `","severity":"error","stage":"emit","span":{"file":"fn-add.aasm"`), joined(`"message":"`, c.text, `"`), `{"summary":{"errors":1,`)
			} else {
				want := joined("fn-add.aasm:1:8: error ", c.code, ": ", c.text, "\n1 | module add\n  |        ^^^\n")
				expect(t, strings.to_string(errors) == want, "%q", strings.to_string(errors))
			}
		}
	}
}

@(private = "file")
test_engine_run_report :: proc(t: ^T) {
	said :: proc(t: ^T, ran: engine.Ran, json: bool, status: int, out_want, errors_want: string) {
		context.allocator = context.temp_allocator
		out := strings.builder_make()
		errors := strings.builder_make()
		got := engine.run_report("f.aasm", ran, json, strings.to_writer(&out), strings.to_writer(&errors))
		expect(t, got == status && strings.to_string(out) == out_want && strings.to_string(errors) == errors_want, "status %d, %q, %q", got, strings.to_string(out), strings.to_string(errors))
	}
	said(t, {problem = "no folder"}, false, syntax.EXIT_TOOL, "", "aasm: no folder\n")
	said(t, {}, false, syntax.EXIT_TOOL, "", "aasm: the program could not be started\n")
	said(t, {result = {started = true, code = 5}}, false, syntax.EXIT_TOOL, "", "aasm: the program ended with 5, but what it wrote cannot be read\n")
	said(t, {read = true, left = "cannot remove x", result = {started = true, code = 7}}, false, 7, "", "aasm: cannot remove x\n")
	cut := engine.Ran{read = true, result = {started = true, code = 3, output = "ab\"\\\n\x01", omitted = 9}}
	said(t, cut, false, 3, "ab\"\\\n\x01", "aasm: output cut, 9 more bytes (--budget 0 for all)\n")
	said(t, cut, true, 3, `{"run":{"exit_code":3,"timed_out":false,"output":"ab\"\\\n\u0001","omitted_bytes":9}}` + "\n" + SUMMARY_OK, "")

	path, _ := os.join_path({t.root, "tests", "fixtures", "ir", "fn-add.aasm"}, context.temp_allocator)
	nowhere, _ := os.join_path({t.root, "build", "no-such-folder"}, context.temp_allocator)
	ran := engine.run(path, "fn-add.aasm", 1000, 0, nowhere, context.temp_allocator)
	expect(t, strings.has_prefix(ran.problem, "cannot make a folder to build in: ") && !ran.result.started, "%v", ran.problem)
}

// A folder that cannot be removed is said.
@(private = "file")
test_remove_folder :: proc(t: ^T) {
	if !needs_processes(t) { return }
	folder, err := os.make_directory_temp("", "aasm-test-*", context.temp_allocator)
	if !expect(t, err == nil, "no temporary folder: %v", err) { return }
	held, _ := os.join_path({folder, "held"}, context.temp_allocator)
	if write_err := os.write_entire_file(held, "x"); !expect(t, write_err == nil, "cannot write %s: %v", held, write_err) { return }
	handle, opened := open_exclusive(held)
	if !expect(t, opened, "cannot hold %s", held) { return }
	said := engine.remove_folder(folder, context.temp_allocator)
	expect(t, strings.has_prefix(said, joined("cannot remove ", folder, ": ")), "%q", said)
	close_exclusive(handle)
	gone := engine.remove_folder(folder, context.temp_allocator)
	expect(t, gone == "" && !os.exists(folder), "%q", gone)
}

// What a JSON diagnostic leaves out, it says (docs/diagnostics.md, Never
// shortened silently).
@(private = "file")
test_engine_json :: proc(t: ^T) {
	context.allocator = context.temp_allocator
	line :: proc(d: syntax.Json_Diagnostic) -> string {
		out := strings.builder_make()
		syntax.render_json_one(strings.to_writer(&out), "f", "abc", d)
		return strings.to_string(out)
	}
	notes := make([]syntax.Note, 10)
	for &n in notes { n = {{0, 1}, "n"} }
	edits := make([]syntax.Edit, 17)
	for &e in edits { e = {{0, 1}, "x"} }
	base := syntax.Json_Diagnostic{code = "E1", stage = "check", message = "tab\there \x80", args = {{"a", "1"}, {"b", "2"}}}

	plain := line(base)
	has(t, plain, `"message":"tab\u0009here ` + "\uFFFD" + `"`, `"args":{"a":"1","b":"2"},"fix":null,"notes":[]}`)

	many := base
	many.notes = notes
	has(t, line(many), `],"omitted":{"notes":2}}`)
	expect(t, strings.count(line(many), `"message":"n"`) == 8, "not 8 notes")

	wide := base
	wide.fix = syntax.Fix{true, edits}
	has(t, line(wide), `"fix":{"certain":true,"edits":null},"notes":[],"omitted":{"edits":17,"edit_bytes":17}}`)

	both := many
	both.fix = syntax.Fix{false, {{{0, 1}, strings.repeat("y", 513)}}}
	has(t, line(both), `"fix":{"certain":false,"edits":null}`, `"omitted":{"notes":2,"edits":1,"edit_bytes":513}}`)

	shown := base
	shown.fix = syntax.Fix{true, edits[:2]}
	has(t, line(shown), `"fix":{"certain":true,"edits":[{"span":{"file":"f","start":{"line":1,"col":1,"byte":0},"end":{"line":1,"col":2,"byte":1}},"text":"x"},{"span":`)
}

// A run keeps at most the bytes asked for and counts the rest.
@(private = "file")
test_output_limit :: proc(t: ^T) {
	if !needs_processes(t) { return }
	whole, _ := process.run({t.exe, "version"}, 30_000, context.temp_allocator)
	some, ok := process.run({t.exe, "version"}, 30_000, context.temp_allocator, "", 4)
	expect(t, ok && some.output == "aasm" && some.omitted == len(whole.output) - 4 && whole.omitted == 0, "%q, %d of %d", some.output, some.omitted, len(whole.output))
	none, _ := process.run({t.exe, "version"}, 30_000, context.temp_allocator, "", 0)
	expect(t, none.output == "" && none.omitted == len(whole.output), "%q, %d", none.output, none.omitted)
}
