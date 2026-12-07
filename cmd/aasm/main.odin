// aasm, the AntiASM command line (docs/PLAN.md).
package main

import "core:fmt"
import "core:os"

import "../../src/cover"
import "../../src/engine"
import "../../src/ir"
import "../../src/syntax"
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
      --failing-suite         run, instead, the tests that fail on purpose, which
                              the runner's own test checks
      --root DIR              the repository (default: found from this folder upwards)
  aasm cover [FILTER]         run those tests under the debugger (Windows x64) and
                              report the lines of code that did not run
      --files PATH            count the files at or under PATH, from the root;
                              repeatable (default: src and cmd)
      --changed BASE          count only the lines changed since BASE, a copy of
                              the repository from before the change
      --json                  one JSON object
      --budget BYTES          cut the list of files to fit (default 1024, 0: all)
      --root DIR              the repository
      lines are left out with "// cover: off (REASON)", REASON being one of
      other platform, allocation failure, hardware fault; the test suites
      (src/testing/suite_*.odin) are measured and not gated (docs/QUALITY.md)
  aasm fmt FILE               FILE in the one canonical layout, on standard output;
                              its diagnostics, if any, on standard error
  aasm check FILE             FILE's diagnostics from every stage (lex, parse,
                              resolve, check, verify) on standard error
  aasm build FILE             FILE as a Windows x64 program, FILE with .exe in place
                              of .aasm
      -o PATH                 the program to write
      --json                  one JSON object a line
  aasm run FILE               build FILE in a temporary folder and run it, hidden;
                              aasm exits with the program's exit code
      --timeout MS            stop it after MS milliseconds (default 30000)
      --budget BYTES          the most output kept (default 1024, 0: all)
      --json                  one JSON object a line
  aasm query FILE SYMBOL      a function's contract or a constant's value
      --json                  one JSON object a line
  aasm help                   this text

exit status: 0 done, 1 a test failed (aasm cover: or a gated line did not run,
or a marker is wrong; aasm fmt, check, build and query: the file has errors), 2 wrong
use, no test matches, a file that cannot be read, or aasm run: a program stopped at
its time`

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
		return testing.command(args[1:], pin, VERSION, os.to_stream(os.stdout), os.to_stream(os.stderr), context.temp_allocator)
	case "fmt":
		return syntax.command(args[1:], os.to_stream(os.stdout), os.to_stream(os.stderr), context.temp_allocator)
	case "check":
		return ir.command(args[1:], os.to_stream(os.stderr), context.temp_allocator)
	case "build", "run", "query":
		return engine.command(args[0], args[1:], os.to_stream(os.stdout), os.to_stream(os.stderr), context.temp_allocator)
	case "cover":
		return cover.command(args[1:], pin, os.to_stream(os.stdout), os.to_stream(os.stderr))
	}
	return usage_error(fmt.tprintf("unknown command %q (aasm help)", args[0]))
}

usage_error :: proc(message: string) -> int {
	fmt.eprintfln("aasm: %s", message)
	return testing.EXIT_USAGE
}
