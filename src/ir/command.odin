// `aasm check FILE`: the file's diagnostics, from every stage that exists, on
// standard error (docs/diagnostics.md).
package ir

import "base:runtime"
import "core:bufio"
import "core:fmt"
import "core:io"
import "core:strings"

import "../syntax"

// The module of source and its diagnostics, sorted. A file with a syntax
// error is not lowered: the parser leaves its failed declarations out of the
// tree, and their names would come back as unknown names.
check :: proc(source: string, allocator := context.allocator) -> (module: Module, diagnostics: []syntax.Diagnostic) {
	context.allocator = allocator
	file, syntactic := syntax.parse(source)
	if len(syntactic) > 0 { return {}, syntactic }
	module, diagnostics = lower(file, source)
	all := make([dynamic]syntax.Diagnostic)
	append(&all, ..diagnostics)
	append(&all, ..verify(module))
	syntax.sort_diagnostics(all[:])
	return module, all[:]
}

command :: proc(args: []string, errors: io.Writer, allocator: runtime.Allocator) -> int {
	context.allocator = allocator
	buffered: bufio.Writer
	bufio.writer_init(&buffered, errors, 1 << 16)
	defer bufio.writer_destroy(&buffered)
	defer bufio.writer_flush(&buffered)
	report := bufio.writer_to_writer(&buffered)

	if len(args) != 1 || strings.has_prefix(args[0], "-") {
		fmt.wprintln(report, "aasm: aasm check takes one file (aasm help)")
		return syntax.EXIT_TOOL
	}
	file, _ := strings.replace_all(args[0], "\\", "/")
	source, problem := syntax.read_source(args[0], file)
	if d, failed := problem.?; failed {
		syntax.render(report, file, "", {d})
		return syntax.EXIT_TOOL
	}
	_, diagnostics := check(source)
	if len(diagnostics) == 0 { return syntax.EXIT_OK }
	syntax.render(report, file, source, diagnostics)
	// E09xx: the tool could not do its work (docs/diagnostics.md, Order).
	for d in diagnostics {
		if strings.has_prefix(fmt.tprint(d.code), "E09") { return syntax.EXIT_TOOL }
	}
	return syntax.EXIT_ERRORS
}
