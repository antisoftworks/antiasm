# Quality bar

Owner, 2026-12-05: "do not accept slop. Everything we add to our assembler must have 100% test coverage."

The model is SQLite, which has 100% branch coverage. On top of that comes LLVM's habit of a test for every instruction encoding, and Cranelift's differential fuzzing, which runs the same generated programs in an interpreter and natively and checks that they agree.

## Coverage

- 100% of lines and of branches in `src/` and `cmd/` that a change adds or touches, measured by `aasm cover` on the tests that change brings. CI fails below that.
- An exclusion is a `// cover: off (REASON)` marker on the line or block. The only accepted reasons are code for another platform, an allocation failure that cannot be forced, and a hardware fault. The review checks every marker, and their number is reported in STATUS.md at each milestone.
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
