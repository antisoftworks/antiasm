// The typed operations of AntiASM (docs/PLAN.md, Packages), which the command
// line and later the MCP server both call. This file: a source file built
// into a Windows x64 program.
package engine

import "core:fmt"
import "core:os"
import "core:strings"

import "../format/pe"
import "../ir"
import "../syntax"
import "../target/x64/win64"
import "../toolchain"

// A source file read and checked.
Checked :: struct {
	text:        string, // "" when it could not be read
	module:      ir.Module,
	diagnostics: []syntax.Diagnostic,
}

// Reads the file at path and checks it. file is how diagnostics name it.
check :: proc(path, file: string, allocator := context.allocator) -> (checked: Checked) {
	context.allocator = allocator
	text, problem := syntax.read_source(path, file)
	if d, failed := problem.?; failed {
		checked.diagnostics = make([]syntax.Diagnostic, 1)
		checked.diagnostics[0] = d
		return
	}
	checked.text = text
	checked.module, checked.diagnostics = ir.check(text)
	return
}

// A program's image, or why there is none: diagnostics of the source, or a
// fault of the emit stage (docs/diagnostics.md, 08xx and 09xx).
Image :: struct {
	bytes:       []byte,
	diagnostics: []syntax.Diagnostic,
	fault:       Maybe(pe.Diagnostic),
}

@(private)
IMPORTS := [?]pe.Import{{"kernel32.dll", {"ExitProcess"}}}

// The program of a module that checks with no diagnostic: its functions
// lowered and assembled, then the entry stub, which calls the #entry function
// and gives what it returns to ExitProcess. limit is the most code the
// assembly may give, and image_allocator holds the image.
image :: proc(m: ir.Module, allocator := context.allocator, limit := win64.REACH, image_allocator := context.allocator) -> (out: Image) {
	context.allocator = allocator
	found := make([dynamic]syntax.Diagnostic)
	entry := -1
	for f, i in m.functions {
		if f.entry { entry = i }
	}
	if entry < 0 { append(&found, syntax.diagnostic(.E0311, m.span, {})) }
	functions, unlowered := win64.lower(m)
	append(&found, ..unlowered)
	// There is no linker yet (M4), so every function called, and the entry,
	// has its body here.
	if entry >= 0 && !m.functions[entry].defined {
		append(&found, syntax.diagnostic(.E0905, m.functions[entry].span, {{"construct", "an #entry function with no body"}}))
	}
	for f in m.functions {
		for ins in f.body {
			if ins.op != .Call || m.functions[ins.callee].defined { continue }
			construct := fmt.aprintf("a call to a function with no body (%s)", m.functions[ins.callee].name)
			append(&found, syntax.diagnostic(.E0905, ins.span, {{"construct", construct}}))
		}
	}
	if len(found) > 0 {
		syntax.sort_diagnostics(found[:])
		out.diagnostics = found[:]
		return
	}

	assembly, failure := win64.assemble(m, functions, allocator, limit)
	if failure.error != .None {
		// A 16 MiB source cannot reach the limit of a rel32, so either failure
		// is a fault of aasm.
		where_ := fmt.aprintf("the x64 assembly: %v", failure.error)
		args := make([]pe.Arg, 1)
		args[0] = {"where", where_}
		out.fault = pe.Diagnostic{"E0999", args, fmt.aprintf("internal error in %s; this is a bug in aasm", where_)}
		return
	}

	stub := win64.entry()
	code := make([dynamic]byte)
	append(&code, ..assembly.code)
	at := len(code)
	append(&code, ..stub.code)
	fixups := make([]pe.Fixup, 2)
	fixups[0] = {offset = at + stub.main_call, target = pe.Code_Offset(assembly.starts[entry])}
	fixups[1] = {offset = at + stub.exit_call, target = pe.Import_Slot{0, 0}}
	unwind := make([]pe.Unwind, 1)
	unwind[0] = {at, len(code), stub.unwind}
	program := pe.Program{code = code[:], entry = at, imports = IMPORTS[:], fixups = fixups, functions = unwind}
	bytes, err := pe.write(program, image_allocator)
	if err.kind != .None {
		out.fault = pe.diagnose(program, err)
		return
	}
	out.bytes = bytes
	return
}

// What `build` did: the checked source, the program, and when there is one,
// whether it was written.
Built :: struct {
	source:  Checked,
	image:   Image,
	problem: string, // why the program was not written
	sha256:  string, // of the program written
}

// Builds the file at path into the program output. A file with any
// diagnostic is not built (semantics.md ERR-6), and nothing is written.
build :: proc(path, file, output: string, allocator := context.allocator) -> (built: Built) {
	context.allocator = allocator
	built.source = check(path, file)
	if len(built.source.diagnostics) > 0 { return }
	built.image = image(built.source.module)
	if built.image.bytes == nil { return }
	if same_file(path, output) {
		built.problem = fmt.aprintf("%s is the source file; name another output with -o", output)
		return
	}
	if err := os.write_entire_file(output, built.image.bytes); err != nil {
		built.problem = fmt.aprintf("cannot write %s: %s", output, os.error_string(err))
		return
	}
	built.sha256 = strings.clone(toolchain.sha256_hex(built.image.bytes))
	return
}

// Where `build` writes when no output is named: the source's name with .exe in
// place of .aasm, or with .exe after any other name.
default_output :: proc(path: string, allocator := context.allocator) -> string {
	return strings.concatenate({strings.trim_suffix(path, ".aasm"), ".exe"}, allocator)
}

// Whether both name one file that is there. Windows names differ in case only
// for one file.
@(private = "file")
same_file :: proc(a, b: string) -> bool {
	first, first_err := os.stat(a, context.temp_allocator)
	second, second_err := os.stat(b, context.temp_allocator)
	if first_err != nil || second_err != nil { return false }
	if ODIN_OS == .Windows { return strings.equal_fold(first.fullpath, second.fullpath) }
	return first.fullpath == second.fullpath // cover: off (other platform)
}
