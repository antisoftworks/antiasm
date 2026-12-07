// Tests of src/ir: the tree lowered to the IR (each case of tests/fixtures/ir
// against its dump), every code of resolve, check and verify through
// `aasm check` (a diag-Ennnn test per code, the fixtures of
// docs/semantics.md), the fixtures docs/diagnostics.md shows, certain fixes,
// and the command line of aasm check.
package testing

import "core:fmt"
import "core:os"
import "core:strings"

import "../ir"
import "../syntax"

// The name of each stage, as docs/diagnostics.md writes it.
STAGE_NAMES := [syntax.Stage]string {
	.Lex     = "lex",
	.Parse   = "parse",
	.Resolve = "resolve",
	.Check   = "check",
	.Verify  = "verify",
}

add_ir_tests :: proc(suite: ^Suite) {
	add(suite, "ir.lower", test_ir_lower)
	add(suite, "ir.fixes", test_ir_fixes)
	add(suite, "ir.docs", test_ir_docs)
	add(suite, "ir.cli", test_ir_cli)
	add(suite, "ir.cfg", test_ir_cfg)
	add(suite, "ir.unreachable-checked", test_ir_unreachable_checked)
	add(suite, "ir.examples", test_ir_examples)
	add(suite, "ir.mnemonic", test_ir_mnemonic)
	for code in syntax.Code {
		if given_by_ir(code) { add(suite, fmt.aprintf("diag-%v", code), test_diagnostic_cases) }
	}
}

// The codes src/ir gives: those of its stages, and E0905.
@(private = "file")
given_by_ir :: proc(code: syntax.Code) -> bool {
	return syntax.CATALOGUE[code].stage > .Parse || code == .E0905
}

// Each case of tests/fixtures/diagnostics/Ennnn, the code in the test's name,
// gives through aasm check exactly its NAME.stderr (E0311, which only a
// build can find, through aasm build), and one case at least
// gives the code (a case beside it may show that a mistake gives no other).
@(private = "file")
test_diagnostic_cases :: proc(t: ^T) {
	if !needs_processes(t) { return }
	code := t.name[len("diag-"):]
	folder, _ := os.join_path({t.root, "tests", "fixtures", "diagnostics", code}, context.temp_allocator)
	entries, err := os.read_all_directory_by_path(folder, context.temp_allocator)
	if !expect(t, err == nil, "cannot list %s: %v", folder, err) { return }
	given := false
	for entry in entries {
		name, is_case := strings.substring_to(entry.name, len(entry.name) - len(".aasm"))
		if !is_case || !strings.has_suffix(entry.name, ".aasm") { continue }
		want, ok := read_file(t, "tests", "fixtures", "diagnostics", code, strings.concatenate({name, ".stderr"}, context.temp_allocator))
		if !ok { continue }
		result := aasm_in(t, folder, "build" if code == "E0311" else "check", entry.name)
		exit := syntax.EXIT_TOOL if strings.contains(want, " error E09") else syntax.EXIT_ERRORS
		expect(t, result.code == exit && result.output == want, "%s: exit %d (want %d), standard error:\n%s", entry.name, result.code, exit, result.output)
		given ||= strings.contains(want, fmt.tprintf(" error %s: ", code))
	}
	expect(t, given, "no case in %s gives %s", folder, code)
}

// Each case of tests/fixtures/ir checks with no diagnostic, and its module
// is NAME.ir.
@(private = "file")
test_ir_lower :: proc(t: ^T) {
	folder, _ := os.join_path({t.root, "tests", "fixtures", "ir"}, context.temp_allocator)
	entries, err := os.read_all_directory_by_path(folder, context.temp_allocator)
	if !expect(t, err == nil, "cannot list %s: %v", folder, err) { return }
	cases := 0
	for entry in entries {
		name, is_case := strings.substring_to(entry.name, len(entry.name) - len(".aasm"))
		if !is_case || !strings.has_suffix(entry.name, ".aasm") { continue }
		cases += 1
		source, _ := read_file(t, "tests", "fixtures", "ir", entry.name)
		want, ok := read_file(t, "tests", "fixtures", "ir", strings.concatenate({name, ".ir"}, context.temp_allocator))
		if !ok { continue }
		module, diagnostics := ir.check(source, context.temp_allocator)
		if !expect(t, len(diagnostics) == 0, "%s:\n%s", entry.name, rendered(entry.name, source, diagnostics)) { continue }
		got := dump_module(module)
		expect(t, got == want, "%s lowers to:\n%s\nexpected (%s.ir):\n%s", entry.name, got, name, want)
	}
	expect(t, cases >= 2, "only %d cases in %s", cases, folder)
}

// Each case of tests/fixtures/ir with a NAME.cfg beside it: the graph of
// every function with a body is NAME.cfg (its blocks, edges, dominators and
// live registers), and each block's dominators are those of the definition,
// worked out here apart from ir.cfg: a dominates b when no path from the
// entry reaches b without passing through a.
@(private = "file")
test_ir_cfg :: proc(t: ^T) {
	folder, _ := os.join_path({t.root, "tests", "fixtures", "ir"}, context.temp_allocator)
	entries, err := os.read_all_directory_by_path(folder, context.temp_allocator)
	if !expect(t, err == nil, "cannot list %s: %v", folder, err) { return }
	cases := 0
	for entry in entries {
		name, is_case := strings.substring_to(entry.name, len(entry.name) - len(".cfg"))
		if !is_case || !strings.has_suffix(entry.name, ".cfg") { continue }
		cases += 1
		want, _ := read_file(t, "tests", "fixtures", "ir", entry.name)
		source, ok := read_file(t, "tests", "fixtures", "ir", strings.concatenate({name, ".aasm"}, context.temp_allocator))
		if !ok { continue }
		module, diagnostics := ir.check(source, context.temp_allocator)
		if !expect(t, len(diagnostics) == 0, "%s.aasm:\n%s", name, rendered(entry.name, source, diagnostics)) { continue }
		b := strings.builder_make(context.temp_allocator)
		for f in module.functions {
			if !f.defined { continue }
			g := ir.cfg(f, context.temp_allocator)
			dump_cfg(&b, f, g)
			for x in 0 ..< len(g.blocks) {
				for y in 0 ..< len(g.blocks) {
					want := g.blocks[y].reachable && (x == y || !reaches_without(g, x, y))
					expect(t, ir.dominates(g, x, y) == want, "%s: b%d dominates b%d is %v", f.name, x, y, !want)
				}
			}
		}
		got := strings.to_string(b)
		expect(t, got == want, "%s's graph:\n%s\nexpected (%s):\n%s", name, got, entry.name, want)
	}
	expect(t, cases >= 1, "no case in %s", folder)
}

// Whether a path from the entry reaches block to without passing through
// block avoid (the entry itself counts as passed).
@(private = "file")
reaches_without :: proc(g: ir.Cfg, avoid, to: int) -> bool {
	if avoid == 0 { return false }
	seen := make([]bool, len(g.blocks), context.temp_allocator)
	stack := make([dynamic]int, context.temp_allocator)
	append(&stack, 0)
	seen[0] = true
	for len(stack) > 0 {
		b := pop(&stack)
		if b == to { return true }
		for s in g.blocks[b].succs {
			if s == avoid || seen[s] { continue }
			seen[s] = true
			append(&stack, s)
		}
	}
	return false
}

// A function's graph as tests/fixtures/ir/*.cfg writes it: a line a block,
// with its instructions, the blocks it goes on to (end for the closing }),
// its immediate dominator and the registers live into and out of it.
@(private = "file")
dump_cfg :: proc(b: ^strings.Builder, f: ir.Function, g: ir.Cfg) {
	fmt.sbprintfln(b, "fn %s%s", f.name, " exits" if g.exits else "")
	fmt.sbprint(b, "  order")
	for o in g.order {
		fmt.sbprintf(b, " b%d", o)
	}
	strings.write_byte(b, '\n')
	for block, i in g.blocks {
		fmt.sbprintf(b, "  b%d %d..%d ->", i, block.start, block.end)
		for s in block.succs {
			fmt.sbprintf(b, " b%d", s)
		}
		if block.exits { strings.write_string(b, " end") }
		if len(block.succs) == 0 && !block.exits { strings.write_string(b, " -") }
		if block.reachable {
			fmt.sbprintf(b, "; idom b%d", block.idom)
		} else {
			strings.write_string(b, "; unreachable")
		}
		dump_set(b, "in", f, block.live_in)
		dump_set(b, "out", f, block.live_out)
		strings.write_byte(b, '\n')
	}
}

@(private = "file")
dump_set :: proc(b: ^strings.Builder, what: string, f: ir.Function, s: ir.Reg_Set) {
	fmt.sbprintf(b, "; %s", what)
	any := false
	for r in 0 ..< len(f.registers) {
		if !ir.reg_in(s, ir.Reg(r)) { continue }
		fmt.sbprintf(b, " %s", f.registers[r].name)
		any = true
	}
	if !any { strings.write_string(b, " -") }
}

// semantics.md CF-6: a type mistake on a line no path reaches is reported,
// and the lines no path reaches give no E0524 or E0707, through aasm check
// (tests/fixtures/flow/unreachable).
@(private = "file")
test_ir_unreachable_checked :: proc(t: ^T) {
	if !needs_processes(t) { return }
	want := read_file(t, "tests", "fixtures", "flow", "unreachable.stderr") or_else ""
	folder, _ := os.join_path({t.root, "tests", "fixtures", "flow"}, context.temp_allocator)
	result := aasm_in(t, folder, "check", "unreachable.aasm")
	expect(t, result.code == syntax.EXIT_ERRORS && result.output == want, "exit %d, standard error:\n%s\nexpected:\n%s", result.code, result.output, want)
	expect(t, strings.count(want, " error ") == 1 && strings.contains(want, " error E0501: "), "unreachable.stderr is not the one E0501:\n%s", want)
}

// M3's fixtures of tests/fixtures/syntax through aasm check's
// stages: every diagnostic left is E0905, a memory operand, data or a
// region with a range, so each operation, label and jump in them checks,
// and the functions with none of those also verify.
@(private = "file")
test_ir_examples :: proc(t: ^T) {
	for name in ([]string{"branches", "loops", "ops-m3", "sum-loop"}) {
		file := strings.concatenate({name, ".aasm"}, context.temp_allocator)
		source := read_file(t, "tests", "fixtures", "syntax", file) or_continue
		_, diagnostics := ir.check(source, context.temp_allocator)
		left := 0
		for d in diagnostics {
			left += 0 if d.code == .E0905 else 1
		}
		expect(t, left == 0, "%s:\n%s", file, rendered(file, source, diagnostics))
	}
}

// ir.mnemonic names each instruction of tests/fixtures/ir/flow.aasm as its
// line writes it: every condition of jCC and setCC, jz and jnz, the rest.
@(private = "file")
test_ir_mnemonic :: proc(t: ^T) {
	source := read_file(t, "tests", "fixtures", "ir", "flow.aasm") or_else ""
	module, diagnostics := ir.check(source, context.temp_allocator)
	if !expect(t, len(diagnostics) == 0, "%s", rendered("flow.aasm", source, diagnostics)) { return }
	seen := 0
	for f in module.functions {
		for ins in f.body {
			line := source[ins.span.start:ins.span.end]
			end := strings.index_any(line, " .")
			written := line[:end] if end >= 0 else line
			got := ir.mnemonic(ins, context.temp_allocator)
			expect(t, got == written, "%s: %q is named %q", f.name, line, got)
			seen += 1
		}
	}
	expect(t, seen > 0, "flow.aasm has no instruction")
}

// Every certain fix of a diagnostics case, applied, takes its diagnostic away
// and brings no code of its stage that was not there.
@(private = "file")
test_ir_fixes :: proc(t: ^T) {
	folder, _ := os.join_path({t.root, "tests", "fixtures", "diagnostics"}, context.temp_allocator)
	codes, err := os.read_all_directory_by_path(folder, context.temp_allocator)
	if !expect(t, err == nil, "cannot list %s: %v", folder, err) { return }
	applied := 0
	for code in codes {
		entries, _ := os.read_all_directory_by_path(code.fullpath, context.temp_allocator)
		for entry in entries {
			if !strings.has_suffix(entry.name, ".aasm") { continue }
			source, _ := read_file(t, "tests", "fixtures", "diagnostics", code.name, entry.name)
			_, before := ir.check(source, context.temp_allocator)
			for d in before {
				fix, has := d.fix.?
				if !has || !fix.certain { continue }
				fixed := apply(source, fix.edits)
				_, after := ir.check(fixed, context.temp_allocator)
				expect(t, count(after, d.code) < count(before, d.code), "%s: the fix of %v at %d leaves it:\n%s", entry.name, d.code, d.span.start, fixed)
				for a in after {
					same_stage := syntax.CATALOGUE[a.code].stage == syntax.CATALOGUE[d.code].stage
					expect(t, !same_stage || count(before, a.code) > 0, "%s: the fix of %v brings %v:\n%s", entry.name, d.code, a.code, fixed)
				}
				applied += 1
			}
		}
	}
	expect(t, applied >= 4, "only %d certain fixes in the cases", applied)
}

// Each fixture of docs/diagnostics.md whose code aasm gives is a case: its
// source is the case's file, byte for byte, and its text form the case's
// .stderr.
@(private = "file")
test_ir_docs :: proc(t: ^T) {
	doc, ok := read_file(t, "docs", "diagnostics.md")
	if !ok { return }
	MARK :: "\n<!-- fixture: diag-"
	checked := 0
	for rest := doc; strings.contains(rest, MARK); {
		rest = rest[strings.index(rest, MARK) + len(MARK):]
		code := rest[:5]
		folder, _ := os.join_path({t.root, "tests", "fixtures", "diagnostics", code}, context.temp_allocator)
		if !os.exists(folder) { continue }
		file := rest[strings.index(rest, "-->\n") + 4:]
		file = file[:strings.index_byte(file, ',')]
		source := block(rest, "```aasm\n")
		text := block(rest, "```text\n")
		have, _ := read_file(t, "tests", "fixtures", "diagnostics", code, file)
		expect(t, have == source, "%s/%s is not the source docs/diagnostics.md shows", code, file)
		stderr, _ := read_file(t, "tests", "fixtures", "diagnostics", code, strings.concatenate({file[:len(file) - len(".aasm")], ".stderr"}, context.temp_allocator))
		expect(t, stderr == text, "%s's text form is not the one docs/diagnostics.md shows", file)
		checked += 1
	}
	expect(t, checked >= 1, "no fixture of docs/diagnostics.md is a case")
}

// The text of the first block of text that starts with fence.
@(private = "file")
block :: proc(text, fence: string) -> string {
	body := text[strings.index(text, fence) + len(fence):]
	return body[:strings.index(body, "```\n")]
}

// aasm check: a clean file says nothing, a syntax error stops before resolve,
// and a construct this aasm cannot do yet (E0905), a wrong command line or a
// file that cannot be read exits 2.
@(private = "file")
test_ir_cli :: proc(t: ^T) {
	if !needs_processes(t) { return }
	folder, _ := os.join_path({t.root, "tests", "fixtures", "ir"}, context.temp_allocator)
	clean := aasm_in(t, folder, "check", "slice.aasm")
	expect(t, clean.code == syntax.EXIT_OK && clean.output == "", "a clean file: exit %d\n%s", clean.code, clean.output)
	syntactic := aasm_in(t, folder, "check", "../syntax/errors/e0204.aasm")
	exits(t, syntactic, syntax.EXIT_ERRORS, " error E0204: ")
	exits(t, aasm_in(t, folder, "check", "../diagnostics/E0905/declarations.aasm"), syntax.EXIT_TOOL, " error E0905: ")
	exits(t, aasm(t, "check"), syntax.EXIT_TOOL, "aasm check takes one file")
	exits(t, aasm(t, "check", "--json", "x.aasm"), syntax.EXIT_TOOL, "aasm check takes one file")
	exits(t, aasm(t, "check", "--json"), syntax.EXIT_TOOL, "aasm check takes one file")
	exits(t, aasm_in(t, folder, "check", "missing.aasm"), syntax.EXIT_TOOL, "missing.aasm:1:1: error E0901: cannot read missing.aasm")
}

// The module as tests/fixtures/ir writes it: each constant and function, a
// function's registers and contract, and its body, one instruction a line.
dump_module :: proc(m: ir.Module) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintfln(&b, "module %s", m.name)
	for c in m.constants {
		fmt.sbprintfln(&b, "const %s %s 0x%X", c.name, ir.TYPE_NAMES[c.type], c.bits)
	}
	for f in m.functions {
		fmt.sbprintf(&b, "fn %s %v", f.name, f.convention)
		if f.entry { strings.write_string(&b, " entry") }
		if symbol, exported := f.export.?; exported { fmt.sbprintf(&b, " export=%s", symbol) }
		if f.fp == .Reassociate { strings.write_string(&b, " reassociate") }
		strings.write_byte(&b, '\n')
		for r in f.registers {
			fmt.sbprintfln(&b, "  %v %s:%s", r.kind, r.name, ir.TYPE_NAMES[r.type])
		}
		dump_effect(&b, "reads", f, f.reads)
		dump_effect(&b, "writes", f, f.writes)
		if !f.defined { continue }
		for ins, i in f.body {
			dump_labels(&b, f, i)
			strings.write_string(&b, "  ")
			fmt.sbprint(&b, ins.op)
			if ins.policy != .None { fmt.sbprintf(&b, ".%v", ins.policy) }
			if ins.op == .Jump || ins.op == .Set { fmt.sbprintf(&b, ".%v", ins.condition) }
			if ins.op == .Call { fmt.sbprintf(&b, " %s", m.functions[ins.callee].name) }
			if ins.op == .Jump || ins.op == .Jmp { fmt.sbprintf(&b, " %s", f.labels[ins.label].name) }
			for o in ins.dests {
				fmt.sbprintf(&b, " %s", f.registers[o.reg].name)
			}
			if len(ins.dests) > 0 || len(ins.sources) > 0 { strings.write_string(&b, " <-") }
			for o in ins.sources {
				switch v in o.value {
				case ir.Reg:
					fmt.sbprintf(&b, " %s", f.registers[v].name)
				case ir.Immediate:
					fmt.sbprintf(&b, " 0x%X", v.bits)
				}
			}
			strings.write_byte(&b, '\n')
		}
		dump_labels(&b, f, len(f.body))
	}
	return strings.to_string(b)
}

// The labels that name the instruction at index at, one a line.
@(private = "file")
dump_labels :: proc(b: ^strings.Builder, f: ir.Function, at: int) {
	for label in f.labels {
		if label.at == at { fmt.sbprintfln(b, "%s:", label.name) }
	}
}

@(private = "file")
dump_effect :: proc(b: ^strings.Builder, what: string, f: ir.Function, e: ir.Effect) {
	if !e.declared { return }
	fmt.sbprintf(b, "  %s", what)
	if e.any { strings.write_string(b, " any") }
	if !e.any && len(e.regions) == 0 { strings.write_string(b, " none") }
	for r in e.regions {
		fmt.sbprintf(b, " %s", f.registers[r.param].name)
	}
	strings.write_byte(b, '\n')
}
