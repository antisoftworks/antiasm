# Quality bar

Owner, 2026-12-05: "do not accept slop. Everything we add to our assembler must have 100% test coverage."

The model is SQLite, which has 100% branch coverage. On top of that comes LLVM's habit of a test for every instruction encoding, and Cranelift's differential fuzzing, which runs the same generated programs in an interpreter and natively and checks that they agree.

## Coverage

- 100% of lines and of branches in `src/` and `cmd/` that a change adds or touches (the tests in src/testing aside, D17), measured by `aasm cover` on the tests that change brings. CI fails below that.
- CI runs `aasm cover` on every package at 100%: src/cover, src/process, src/toolchain and cmd. A package joins when it gets there (src/debug/pdb: 320 of 322). src/testing is measured and reported in STATUS.md but not gated (D17): the lines it misses report a failing test, and run only when one fails.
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

`aasm cover [FILTER] [--files PATH]... [--json] [--budget BYTES]` builds `cmd/aasm` at `-debug -o:minimal` into build/cover (again only when a source, toolchain.lock or the compiler changed), runs `aasm test FILTER` with it as a debugged child (hidden, in a job), and counts the files at or under each `--files` path (default `src` and `cmd`). A `--files` path is cleaned (`./src` is `src`) and must stay under the root. It exits 0 only when the tests pass, nothing crashes, a line was counted and every counted line ran. A crash in the child is reported with its exception code and line.

- A line has code where the compiler's line table puts it, and a line ran only when every run of its code ran. One run is not enough: at `-o:minimal` a `switch`'s comparisons go to the line of the case before them, so that line has code that runs although its own statement does not.
- A `defer` has a copy of its code at every exit after it (each `return` and `or_return`), so its line ran only when every one of those exits was taken by a test.
- A `return` of constants has no code of its own at `-o:minimal`, so `if c { return K }` on one line counts as run when only `c` ran. Until branches are counted (AA-2.6) the review checks that a test takes each such return; calls of the system that cannot fail on their own are made to fail through `cover.trace`'s faults, as SQLite does with its file system calls.
- The lone `UD2` a check jumps to (division by zero) is not counted: no test reaches it without a crash.
- The programs the tests start are debugged too, and those whose code is the same as aasm's get the same breakpoints: the CLI tests run aasm as a program, and its lines count.
- A procedure that nothing refers to is not in the image, so its lines are neither run nor missed.
