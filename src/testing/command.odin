// `aasm test [FILTER]`: its options, the suites and the run.
package testing

import "base:runtime"
import "core:fmt"
import "core:io"
import "core:os"
import "core:strings"

import "../toolchain"

// exe_allocator holds this program's path, which the tests run.
command :: proc(args: []string, pin: toolchain.Pin, version: string, out, errors: io.Writer, exe_allocator: runtime.Allocator) -> int {
	filter, root: string
	list, filtered, failing: bool
	for i := 0; i < len(args); i += 1 {
		switch a := args[i]; {
		case a == "--list":
			list = true
		case a == "--failing-suite":
			failing = true
		case a == "--root":
			if i + 1 >= len(args) { return complain(errors, "--root needs a folder") }
			i += 1
			root = args[i]
		case strings.has_prefix(a, "-"):
			return complain(errors, fmt.tprintf("unknown option %q (aasm help)", a))
		case filtered:
			return complain(errors, "aasm test takes one filter")
		case:
			filter, filtered = a, true
		}
	}

	// The tests run this program as a person runs it.
	exe, err := os.get_executable_path(exe_allocator)
	if err != nil { return complain(errors, fmt.tprintf("cannot find this program: %v", err)) }

	suite: Suite
	defer destroy(&suite)
	if failing {
		add_failing_tests(&suite)
	} else {
		add_bootstrap_tests(&suite)
		add_abi_tests(&suite)
		add_pdb_tests(&suite)
		add_cover_tests(&suite)
		add_changed_tests(&suite)
		add_x64_tests(&suite)
		add_pe_tests(&suite)
		add_syntax_tests(&suite)
		add_parse_tests(&suite)
		add_ir_tests(&suite)
		add_interp_tests(&suite)
		add_win64_tests(&suite)
		add_engine_tests(&suite)
		add_native_tests(&suite)
	}

	// The repository is looked for from --root, or from here, upwards.
	from := root
	if from == "" { from = "." }
	found, has_root := toolchain.find_root(from, context.temp_allocator)
	if !has_root { return complain(errors, fmt.tprintf("no toolchain.lock in %s or above it (--root DIR)", from)) }

	if list {
		named := 0
		for test in suite.tests {
			if !matches(test.name, filter) { continue }
			fmt.wprintln(out, test.name)
			named += 1
		}
		if named == 0 { return complain(errors, fmt.tprintf("no test matches %q", filter)) }
		return EXIT_OK
	}

	return run(suite, filter, T{root = found, exe = exe, pin = pin, version = version}, out)
}

@(private = "file")
complain :: proc(errors: io.Writer, message: string) -> int {
	fmt.wprintfln(errors, "aasm: %s", message)
	return EXIT_USAGE
}
