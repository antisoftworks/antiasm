// aasm, the AntiASM command line (docs/PLAN.md).
package main

import "core:fmt"
import "core:os"
import "core:strings"

import "../../src/cover"
import "../../src/testing"
import "../../src/toolchain"

VERSION :: "0.0.1"

// The pin this aasm was built for.
LOCK := #load("../../toolchain.lock")

USAGE :: `aasm ` + VERSION + `, the AntiASM toolchain. https://github.com/antisoftworks/antiasm

usage:
  aasm version                the version and the toolchain pin
  aasm test [FILTER]          run the tests whose names contain FILTER
      --list                  name them without running them
      --root DIR              the repository (default: found from this folder upwards)
  aasm cover [FILTER]         run those tests under the debugger (Windows x64) and
                              report the lines of code that did not run
      --files PATH            count the files at or under PATH, from the root;
                              repeatable (default: src and cmd)
      --json                  one JSON object
      --budget BYTES          cut the list of files to fit (default 1024, 0: all)
      --root DIR              the repository
      lines are left out with "// cover: off (REASON)", REASON being one of
      other platform, allocation failure, hardware fault (docs/QUALITY.md)
  aasm help                   this text

exit status: 0 done, 1 a test failed (aasm cover: or a line did not run, or a
marker is wrong), 2 wrong use or no test matches`

main :: proc() {
	os.exit(dispatch(os.args[1:]))
}

dispatch :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln(USAGE)
		return testing.EXIT_USAGE
	}
	// The built-in lock is the repository's, which toolchain.pin reads, so only
	// memory can fail here.
	pin, ok := toolchain.parse_pin(LOCK, context.temp_allocator)
	if !ok { return usage_error("the built-in toolchain.lock cannot be read") } // cover: off (allocation failure)

	switch args[0] {
	case "version", "--version":
		fmt.printfln("aasm %s", VERSION)
		fmt.printfln("toolchain: Odin %s (%s)", pin.tag, pin.commit[:7])
		return testing.EXIT_OK
	case "help", "--help", "-h":
		fmt.println(USAGE)
		return testing.EXIT_OK
	case "test":
		return test_command(args[1:], pin)
	case "cover":
		return cover.command(args[1:], pin, os.to_stream(os.stdout), os.to_stream(os.stderr))
	}
	return usage_error(fmt.tprintf("unknown command %q (aasm help)", args[0]))
}

usage_error :: proc(message: string) -> int {
	fmt.eprintfln("aasm: %s", message)
	return testing.EXIT_USAGE
}

test_command :: proc(args: []string, pin: toolchain.Pin) -> int {
	filter, root: string
	list, filtered: bool
	for i := 0; i < len(args); i += 1 {
		switch a := args[i]; {
		case a == "--list":
			list = true
		case a == "--root":
			if i + 1 >= len(args) { return usage_error("--root needs a folder") }
			i += 1
			root = args[i]
		case strings.has_prefix(a, "-"):
			return usage_error(fmt.tprintf("unknown option %q (aasm help)", a))
		case filtered:
			return usage_error("aasm test takes one filter")
		case:
			filter, filtered = a, true
		}
	}

	// The tests run this program as a person runs it. Windows names its own
	// program to it in all cases; only memory for the name can fail.
	exe, err := os.get_executable_path(context.temp_allocator)
	if err != nil { return usage_error(fmt.tprintf("cannot find this program: %v", err)) } // cover: off (allocation failure)

	suite: testing.Suite
	defer testing.destroy(&suite)
	testing.add_bootstrap_tests(&suite)
	testing.add_abi_tests(&suite)
	testing.add_pdb_tests(&suite)
	testing.add_cover_tests(&suite)

	// The repository is looked for from --root, or from here, upwards.
	from := root
	if from == "" { from = "." }
	found, has_root := toolchain.find_root(from, context.temp_allocator)
	if !has_root { return usage_error(fmt.tprintf("no toolchain.lock in %s or above it (--root DIR)", from)) }

	if list {
		named := 0
		for test in suite.tests {
			if !testing.matches(test.name, filter) { continue }
			fmt.println(test.name)
			named += 1
		}
		if named == 0 { return usage_error(fmt.tprintf("no test matches %q", filter)) }
		return testing.EXIT_OK
	}

	base := testing.T{root = found, exe = exe, pin = pin, version = VERSION}
	return testing.run(suite, filter, base, os.to_stream(os.stdout))
}
