// `aasm build`, `aasm run` and `aasm query` (docs/protocol.md): their options
// and their answers, as text or with --json as one object a line.
package engine

import "base:runtime"
import "core:bufio"
import "core:fmt"
import "core:io"
import "core:strconv"
import "core:strings"

import "../syntax"

@(private = "file")
Options :: struct {
	path, file: string, // as given, and with / for diagnostics
	symbol:     string, // query
	output:     string, // build
	timeout_ms: u32, // run
	budget:     int, // run
	json:       bool,
}

// Runs the command verb ("build", "run" or "query") with args, and gives the
// exit status: for a program run, its own.
command :: proc(verb: string, args: []string, out, errors: io.Writer, allocator: runtime.Allocator) -> int {
	context.allocator = allocator
	out_buffer, error_buffer: bufio.Writer
	bufio.writer_init(&out_buffer, out, 1 << 16)
	bufio.writer_init(&error_buffer, errors, 1 << 16)
	defer bufio.writer_destroy(&out_buffer)
	defer bufio.writer_destroy(&error_buffer)
	answer := bufio.writer_to_writer(&out_buffer)
	report := bufio.writer_to_writer(&error_buffer)

	status: int
	options, problem := parse(verb, args)
	switch {
	case problem != "":
		status = complain(report, problem)
	case verb == "build":
		status = build_command(options, answer, report)
	case verb == "run":
		ran := run(options.path, options.file, options.timeout_ms, options.budget)
		status = run_report(options.file, ran, options.json, answer, report)
	case:
		status = query_command(options, answer, report)
	}
	bufio.writer_flush(&error_buffer)
	bufio.writer_flush(&out_buffer)
	return status
}

@(private = "file")
parse :: proc(verb: string, args: []string) -> (options: Options, problem: string) {
	options = {timeout_ms = DEFAULT_TIMEOUT_MS, budget = DEFAULT_BUDGET}
	positional := make([dynamic]string)
	for i := 0; i < len(args); i += 1 {
		a := args[i]
		takes_value := verb == "build" && a == "-o" || verb == "run" && (a == "--timeout" || a == "--budget")
		switch {
		case a == "--json":
			options.json = true
		case takes_value:
			if i + 1 >= len(args) { return options, fmt.aprintf("%s needs a value", a) }
			i += 1
			if a == "-o" {
				options.output = args[i]
				continue
			}
			n, ok := strconv.parse_u64_of_base(args[i], 10)
			if !ok || n > u64(max(i32)) { return options, fmt.aprintf("%s takes a number from 0 to %d, not %q", a, max(i32), args[i]) }
			if a == "--timeout" {
				options.timeout_ms = u32(n)
			} else {
				options.budget = int(n)
			}
		case strings.has_prefix(a, "-"):
			return options, fmt.aprintf("unknown option %q (aasm help)", a)
		case:
			append(&positional, a)
		}
	}
	if verb == "query" {
		if len(positional) != 2 { return options, "aasm query takes a file and a symbol (aasm help)" }
		options.symbol = positional[1]
	} else if len(positional) != 1 {
		return options, fmt.aprintf("aasm %s takes one file (aasm help)", verb)
	}
	options.path = positional[0]
	options.file, _ = strings.replace_all(options.path, "\\", "/")
	return
}

@(private = "file")
complain :: proc(report: io.Writer, message: string) -> int {
	fmt.wprintfln(report, "aasm: %s", message)
	return syntax.EXIT_TOOL
}

// A file's diagnostics, as text on standard error or as JSON on standard
// output, and the exit status they give.
@(private = "file")
diagnostics_report :: proc(file: string, source: string, diagnostics: []syntax.Diagnostic, json: bool, answer, report: io.Writer) -> int {
	if json {
		syntax.render_json(answer, file, source, diagnostics)
	} else {
		syntax.render(report, file, source, diagnostics)
	}
	// E09xx: the tool could not do its work (docs/diagnostics.md, Order).
	for d in diagnostics {
		if strings.has_prefix(fmt.tprint(d.code), "E09") { return syntax.EXIT_TOOL }
	}
	return syntax.EXIT_ERRORS
}

// What stopped a build, when something did: the status to exit with.
build_stopped :: proc(file: string, built: Built, json: bool, answer, report: io.Writer) -> (status: int, stopped: bool) {
	if len(built.source.diagnostics) > 0 { return diagnostics_report(file, built.source.text, built.source.diagnostics, json, answer, report), true }
	if len(built.image.diagnostics) > 0 { return diagnostics_report(file, built.source.text, built.image.diagnostics, json, answer, report), true }
	if fault, failed := built.image.fault.?; failed {
		if json {
			args := make([]syntax.Arg, len(fault.args))
			for a, i in fault.args { args[i] = {a.name, a.value} }
			syntax.render_json_one(answer, file, built.source.text, {code = fault.code, stage = "emit", message = fault.message, span = built.source.module.span, args = args})
			syntax.json_summary(answer, 1)
		} else {
			syntax.render_header(report, file, built.source.text, fault.code, fault.message, built.source.module.span)
		}
		// E0801 is the program's; E09xx the tool's.
		return syntax.EXIT_TOOL if strings.has_prefix(fault.code, "E09") else syntax.EXIT_ERRORS, true
	}
	if built.problem != "" { return complain(report, built.problem), true }
	return
}

@(private = "file")
build_command :: proc(options: Options, answer, report: io.Writer) -> int {
	output := options.output if options.output != "" else default_output(options.path)
	built := build(options.path, options.file, output)
	if status, stopped := build_stopped(options.file, built, options.json, answer, report); stopped { return status }
	shown, _ := strings.replace_all(output, "\\", "/")
	if options.json {
		io.write_string(answer, `{"build":{"path":`)
		syntax.json_string(answer, shown)
		fmt.wprintf(answer, `,"bytes":%d,"sha256":"%s"`, len(built.image.bytes), built.sha256)
		io.write_string(answer, "}}\n")
		syntax.json_summary(answer, 0)
	} else {
		fmt.wprintfln(answer, "built %s (%d bytes)", shown, len(built.image.bytes))
	}
	return syntax.EXIT_OK
}

// The answer of a run, and the status aasm exits with: the program's own exit
// code, as the system gave it.
run_report :: proc(file: string, ran: Ran, json: bool, answer, report: io.Writer) -> int {
	if ran.problem != "" { return complain(report, ran.problem) }
	// Said whatever else there is to say; the status stays that of the run.
	if ran.left != "" { fmt.wprintfln(report, "aasm: %s", ran.left) }
	if status, stopped := build_stopped(file, ran.built, json, answer, report); stopped { return status }
	if !ran.result.started { return complain(report, "the program could not be started") }
	if !ran.read { return complain(report, fmt.aprintf("the program ended with %d, but what it wrote cannot be read", u32(ran.result.code))) }
	result := ran.result
	if json {
		fmt.wprintf(answer, `{{"run":{{"exit_code":%d,"timed_out":%v,"output":`, u32(result.code), result.timed_out)
		syntax.json_string(answer, result.output)
		fmt.wprintf(answer, `,"omitted_bytes":%d`, result.omitted)
		io.write_string(answer, "}}\n")
		syntax.json_summary(answer, 0)
	} else {
		io.write_string(answer, result.output)
		if result.omitted > 0 { fmt.wprintfln(report, "aasm: output cut, %d more bytes (--budget 0 for all)", result.omitted) }
		if result.timed_out { fmt.wprintln(report, "aasm: the program ran past its time and was stopped (--timeout MS)") }
	}
	return syntax.EXIT_TOOL if result.timed_out else result.code
}

@(private = "file")
query_command :: proc(options: Options, answer, report: io.Writer) -> int {
	checked := check(options.path, options.file)
	if len(checked.diagnostics) > 0 { return diagnostics_report(options.file, checked.text, checked.diagnostics, options.json, answer, report) }
	symbol, found := query(checked.module, options.symbol)
	if !found {
		return complain(report, fmt.aprintf("%s declares no %s; it declares: %s", options.file, options.symbol, names(checked.module)))
	}
	if options.json {
		query_json(answer, options.file, checked.text, symbol)
		syntax.json_summary(answer, 0)
	} else {
		query_text(answer, options.file, checked.text, symbol)
	}
	return syntax.EXIT_OK
}

@(private = "file")
query_text :: proc(out: io.Writer, file, source: string, s: Symbol) {
	line, col := syntax.line_and_column(source, s.span.start)
	fmt.wprintfln(out, "%s:%d:%d: %s %s", file, line, col, "constant" if s.constant else "function", s.id)
	if s.constant {
		fmt.wprintfln(out, "type: %s\nvalue: %s", s.type, s.value)
		return
	}
	io.write_string(out, "signature: fn(")
	text_values(out, s.params)
	io.write_byte(out, ')')
	if len(s.results) > 0 {
		io.write_string(out, " -> (")
		text_values(out, s.results)
		io.write_byte(out, ')')
	}
	fmt.wprintfln(out, "\nconvention: %s", s.convention)
	if s.entry { fmt.wprintln(out, "entry: yes") }
	if symbol, exported := s.export.?; exported { fmt.wprintfln(out, "export: %s", symbol) }
	fmt.wprintfln(out, "fp: %s", s.fp)
	text_reach(out, "reads", s.reads)
	text_reach(out, "writes", s.writes)
	if s.defined {
		fmt.wprintfln(out, "instructions: %d", s.instructions)
	} else {
		fmt.wprintln(out, "body: none here")
	}
	if len(s.calls) > 0 { fmt.wprintfln(out, "calls: %s", strings.join(s.calls, ", ")) }
}

@(private = "file")
text_values :: proc(out: io.Writer, values: []Value) {
	for v, i in values {
		if i > 0 { io.write_string(out, ", ") }
		fmt.wprintf(out, "%s: %s", v.name, v.type)
	}
}

@(private = "file")
text_reach :: proc(out: io.Writer, what: string, r: Reach) {
	parts := make([dynamic]string)
	if r.any {
		append(&parts, "any")
	} else {
		append(&parts, ..r.params)
		if r.local { append(&parts, "memory through a local") }
		if len(parts) == 0 { append(&parts, "none") }
	}
	fmt.wprintfln(out, "%s: %s%s", what, strings.join(parts[:], ", "), "" if r.declared else " (worked out)")
}

@(private = "file")
query_json :: proc(out: io.Writer, file, source: string, s: Symbol) {
	io.write_string(out, `{"query":{"id":`)
	syntax.json_string(out, s.id)
	fmt.wprintf(out, `,"kind":"%s","name":`, "constant" if s.constant else "function")
	syntax.json_string(out, s.name)
	io.write_string(out, `,"span":`)
	syntax.json_span(out, file, source, s.span)
	if s.constant {
		fmt.wprintf(out, `,"type":"%s","value":"%s"`, s.type, s.value)
		io.write_string(out, "}}\n")
		return
	}
	fmt.wprintf(out, `,"convention":"%s"`, s.convention)
	json_values(out, "params", s.params)
	json_values(out, "results", s.results)
	fmt.wprintf(out, `,"entry":%v,"export":`, s.entry)
	if symbol, exported := s.export.?; exported {
		syntax.json_string(out, symbol)
	} else {
		io.write_string(out, "null")
	}
	fmt.wprintf(out, `,"fp":"%s"`, s.fp)
	json_reach(out, "reads", s.reads)
	json_reach(out, "writes", s.writes)
	fmt.wprintf(out, `,"defined":%v,"instructions":%d,"calls":`, s.defined, s.instructions)
	json_strings(out, s.calls)
	io.write_string(out, "}}\n")
}

@(private = "file")
json_values :: proc(out: io.Writer, key: string, values: []Value) {
	fmt.wprintf(out, `,"%s":[`, key)
	for v, i in values {
		if i > 0 { io.write_byte(out, ',') }
		io.write_string(out, `{"name":`)
		syntax.json_string(out, v.name)
		fmt.wprintf(out, `,"type":"%s"`, v.type)
		io.write_byte(out, '}')
	}
	io.write_byte(out, ']')
}

@(private = "file")
json_reach :: proc(out: io.Writer, key: string, r: Reach) {
	fmt.wprintf(out, `,"%s":{{"declared":%v,"any":%v,"params":`, key, r.declared, r.any)
	json_strings(out, r.params)
	fmt.wprintf(out, `,"local":%v`, r.local)
	io.write_byte(out, '}')
}

@(private = "file")
json_strings :: proc(out: io.Writer, list: []string) {
	io.write_byte(out, '[')
	for s, i in list {
		if i > 0 { io.write_byte(out, ',') }
		syntax.json_string(out, s)
	}
	io.write_byte(out, ']')
}
