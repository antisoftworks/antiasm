// Building test programs with the locked compiler, again only when their
// sources, the compiler or the flags changed (src/toolchain). The ABI probes,
// the PDB tests and the coverage tests build this way.
package testing

import "core:os"

import "../toolchain"

path_of :: toolchain.path_of

// The compiler of toolchain.lock; a program with another hash is not run.
@(private)
locked_compiler :: proc(t: ^T) -> (path: string, ok: bool) {
	problem: string
	path, _, problem = toolchain.compiler(t.pin)
	return path, expect(t, problem == "", "%s", problem)
}

// Builds product unless it was already built from the inputs key names.
@(private)
build_once :: proc(t: ^T, command: []string, product, key: string) -> bool {
	problem := toolchain.build(command, product, key)
	return expect(t, problem == "", "%s", problem)
}

// A folder under build/, made if it is not there.
@(private)
build_folder :: proc(t: ^T, parts: ..string) -> (folder: string, ok: bool) {
	all := make([dynamic]string, context.temp_allocator)
	append(&all, t.root, "build")
	append(&all, ..parts)
	folder = path_of(..all[:])
	// A folder that is there already, or appears meanwhile, is no error.
	if err := os.make_directory_all(folder); err != nil {
		fail(t, "cannot make %s: %v", folder, err)
		return
	}
	return folder, true
}
