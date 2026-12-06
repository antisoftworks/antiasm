// `aasm fmt FILE`: the file in canonical form on standard output, or its
// diagnostics on standard error.
package syntax

import "base:runtime"
import "core:bufio"
import "core:fmt"
import "core:io"
import "core:os"
import "core:strings"

// The exit codes of docs/diagnostics.md, Order, recovery and exit codes.
EXIT_OK :: 0
EXIT_ERRORS :: 1
EXIT_TOOL :: 2

command :: proc(args: []string, out, errors: io.Writer, allocator: runtime.Allocator) -> int {
	context.allocator = allocator
	// Diagnostics are written in many small pieces: buffered, a run of
	// millions of them costs one system call per block, not per piece.
	buffered: bufio.Writer
	bufio.writer_init(&buffered, errors, 1 << 16)
	defer bufio.writer_destroy(&buffered)
	defer bufio.writer_flush(&buffered)
	report := bufio.writer_to_writer(&buffered)

	if len(args) != 1 || strings.has_prefix(args[0], "-") {
		fmt.wprintln(report, "aasm: aasm fmt takes one file (aasm help)")
		return EXIT_TOOL
	}
	file, _ := strings.replace_all(args[0], "\\", "/")
	source, problem := read_source(args[0], file)
	if d, failed := problem.?; failed {
		render(report, file, "", {d})
		return EXIT_TOOL
	}
	text, diagnostics := format(source)
	if len(diagnostics) > 0 {
		render(report, file, source, diagnostics)
		return EXIT_ERRORS
	}
	fmt.wprint(out, text)
	return EXIT_OK
}

// The file's bytes, or E0901 or E0902.
read_source :: proc(path, file: string) -> (source: string, problem: Maybe(Diagnostic)) {
	info, err := os.stat(path, context.allocator)
	if err != nil { return "", cannot_read(file, err) }
	if info.size > MAX_SOURCE {
		return "", diagnostic(.E0902, {}, {{"path", file}, {"size", fmt.aprintf("%d", info.size)}})
	}
	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil { return "", cannot_read(file, read_err) }
	return string(data), nil
}

@(private = "file")
cannot_read :: proc(file: string, err: os.Error) -> Diagnostic {
	return diagnostic(.E0901, {}, {{"path", file}, {"reason", os.error_string(err)}})
}
