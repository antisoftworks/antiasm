# Quality bar

Owner, 2026-12-05: "do not accept slop. Everything we add to our assembler must have 100% test coverage."

The model is SQLite, which has 100% branch coverage. On top of that comes LLVM's habit of a test for every instruction encoding, and Cranelift's differential fuzzing, which runs the same generated programs in an interpreter and natively and checks that they agree.

## Coverage

- 100% of lines and of branches in `src/` and `cmd/` that a change adds or touches (the test suites aside, D18), measured by `aasm cover`. CI fails below that.
- On a pull request CI runs `aasm cover --changed build/base`, build/base being a checkout of the base commit, and fails when a gated line the change adds or touches did not run; the report names each one.
- CI also runs `aasm cover` on all of `src/` and `cmd/`, at 100%. Only the test suites' own files (src/testing/suite_*.odin) are measured and not gated, whole (D18): their assertion messages run only when a test fails, and nothing else calls their helpers. The runner beside them is gated; its failure reports are proven by the failing suite (`aasm test --failing-suite`), run in a child by `runner.failing-suite`.
- An exclusion is a `// cover: off (REASON)` marker on the line or block. The only accepted reasons are code for another platform, an allocation failure that cannot be forced, and a hardware fault, written `other platform`, `allocation failure` and `hardware fault`; any other reason, or a marker of another shape, fails `aasm cover`. After code, a marker excludes that line; alone on its line, the next line with code; when that line ends in `{`, its whole block. Any line comment whose text starts with `cover:` is read as a marker. The review checks every marker, and their number is reported in STATUS.md at each milestone.
- Branch coverage counts both directions of every conditional jump. Until our own decoder reads conditional jumps (AA-2.6), only lines are counted, and branches are added then.
- Later: MC/DC for the verifier and the encoder's operand checks, and mutation testing of the encoder (each changed byte or rule must make a test fail).

## Completeness, which counts more than the percentage

- Every instruction form in the tables has a byte-exact fixture and a decoder round trip.
- Every diagnostic code has a fixture that triggers it, with its exact span.
- Every semantic rule in docs/semantics.md, every relocation type and every ABI case has a test.
- The random-program differential test (interpreter against native) runs in CI with a fixed seed set, and continuously on the named runner.

## No slop

A change goes back when it has any of these:

- dead code, an unused parameter or import, a commented-out block
- a stub, a TODO path, or a "for now", "temporary" or "simplified" branch
- copy-pasted logic that should be one procedure
- a test that only checks that something ran, a weakened or deleted assertion, or a skipped test
- an error swallowed, or a failure turned into a default value
- a comment that explains what the code says rather than why
- a name that hides what the thing is, or an abbreviation found nowhere else in the code
- a speed claim with no benchmark, or a correctness claim with no test

## How coverage is measured

Odin itself only offers hooks on procedure entry and exit (core:debug/trace), not line coverage. `aasm cover` is our own tool. It runs a test build (`-debug -o:minimal`) under the Windows debug API, reads the PDB's line table, puts a one-time breakpoint on the first instruction of every line, and records which lines were hit. It answers with the uncovered lines of the changed files, within the usual response budget. Linux (DWARF, ptrace) and macOS follow with their ports.

`aasm cover [FILTER] [--files PATH]... [--changed BASE] [--json] [--budget BYTES]` builds `cmd/aasm` at `-debug -o:minimal` into build/cover (again only when a source, toolchain.lock or the compiler changed), runs `aasm test FILTER` with it as a debugged child (hidden, in a job), and counts the files at or under each `--files` path (default `src` and `cmd`). A `--files` path is cleaned (`./src` is `src`) and must stay under the root. It exits 0 only when the tests pass, nothing crashes, a gated line was counted and every gated line that counts ran. A crash in the child is reported with its exception code and line.

With `--changed BASE`, BASE being a copy of the repository from before a change (it has a toolchain.lock, and is not the repository itself), only the changed lines count: those of each file that the longest common subsequence with the file of the same path in BASE does not keep, and every line of a file BASE does not have. A "\r" at a line's end is no change. A change with no line of code passes, as long as the counted files have code.

- A line has code where the compiler's line table puts it, and a line ran only when every run of its code ran. One run is not enough: at `-o:minimal` a `switch`'s comparisons go to the line of the case before them, so that line has code that runs although its own statement does not.
- A `defer` has a copy of its code at every exit after it (each `return` and `or_return`), so its line ran only when every one of those exits was taken by a test.
- An `if` that only picks between two computed values can compile to a conditional move, and then the lines of the two choices have no code of their own: a gate on lines cannot see that one was never taken. Branches (AA-2.6) can.
- A `return` of constants has no code of its own at `-o:minimal`, so `if c { return K }` on one line counts as run when only `c` ran. Until branches are counted (AA-2.6) the review checks that a test takes each such return; calls of the system that cannot fail on their own are made to fail through `cover.trace`'s faults, as SQLite does with its file system calls.
- The lone `UD2` a check jumps to (division by zero) is not counted: no test reaches it without a crash.
- The programs the tests start are debugged too, and those whose code is the same as aasm's get the same breakpoints: the CLI tests run aasm as a program, and its lines count.
- A procedure that nothing refers to is not in the image, so its lines are neither run nor missed.
