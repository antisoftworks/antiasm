# Status

## 2026-12-05: planning

- Handoff reviewed (docs/REVIEW.md), plan of record written (docs/PLAN.md), decisions recorded (docs/DECISIONS.md).
- Checked: Odin's Latest release is dev-2026-12 (709b1cf510c95f4890976aae2f57e06e2efde230), and the newest MCP specification revision is 2026-07-28.
- Not yet: toolchain.lock, ABI probes, any code. Next action: M0 stories AA-0.2 and AA-0.3.
- Supported targets: none yet.
- GitHub: the Claude app is installed on the organization and the CLAUDE_CODE_OAUTH_TOKEN secret is set (2026-12-05). This change is the first pull request, and it checks the review workflow.

## 2026-12-05: toolchain (AA-0.2)

- Odin dev-2026-12 isolated and locked (toolchain.lock, windows-amd64). `rune tools/toolchain.rune fetch` downloads, verifies, unpacks and checks it; see docs/building.md.
- `rune tools/toolchain_test.rune`: 8 of 8 pass on Windows x64, including a wrong version, another compiler, another core and a wrong archive.
- Failing cases: none. Not yet: a locked compiler for Linux or macOS (the check says so there), ABI probes. Next action: AA-0.3 and AA-0.4.

## 2026-12-05: Win64 ABI probes (AA-0.3)

- Odin newsletter of December 2026 read; what it says on SIMD passing, Win64, vectorcall and fastcall is in docs/targets/win64.md with its link.
- `rune tests/abi/run.rune`: 50 Odin-to-Odin cases (`"c"` and `"vectorcall"`; scalars across the register/stack boundary, mixed integer and FP positions, returns, aggregates by size class, 128- and 256-bit vectors, HFA and HVA, and a control that must see a convention mismatch) pass on Windows x64 at `-o:minimal`, `-o:speed`, and both again with `-microarch:x86-64-v3`. Results: docs/targets/win64-abi-probes.md.
- Found (from the generated code, not yet run against non-Odin code): 256-bit vectorcall parameters take YMM registers, as Microsoft documents, only with AVX enabled; two foreign declarations of one symbol with different conventions are merged silently.
- Failing cases: none. Not yet: emitted machine code on one side of the probes (needs the encoder), `aasm test abi` (AA-0.4). Supported targets: none qualified yet. Next action: AA-0.4.

## 2026-12-05: bootstrap (AA-0.4)

- `aasm version` and `aasm test [filter]` (src/testing, cmd/aasm). First fixture: tests/fixtures/x64/return-constant.hex, 6 bytes of x64 called natively, returns 42.
- The ABI probes now run as `aasm test abi` (tests/abi/run.rune is gone).
- `aasm test`: 17 of 17 pass on Windows x64 with Odin dev-2026-12, built at -o:minimal. cmd/aasm type-checks for linux_amd64, linux_arm64 and darwin_arm64.
- CI: .github/workflows/ci.yml on windows-latest (DECISIONS.md D13).
- Failing cases: none. Supported targets: none qualified yet. Next action: AA-0.6 and AA-0.9, then M1.

## 2026-12-05: main protected and mirrored (AA-0.6)

- main requires a pull request and the checks `windows-x64` and `review`, for administrators too; force pushes and deletion are refused. Read back with `gh api` (docs/repository.md).
- tools/mirror.rune fetches a copy and never pushes. `rune tools/mirror_test.rune`: 5 of 5 pass on Windows x64. A mirror on the maintainer's git server runs it every 15 minutes.
- Found: the review check passed twice on pull request 5 without posting a comment. The check now fails in that case.
- Failing cases: none. Supported targets: none qualified yet. Next action: AA-0.9, then M1.

## 2026-12-05: nightly builds (AA-0.9)

- .github/workflows/nightly.yml: every day and by hand. It skips when main is the commit of the last nightly or CI has not passed on it; otherwise it builds `aasm` at `-o:speed`, runs `aasm test`, and only then replaces `aasm-windows-x64.zip` and `SHA256SUMS` in the `nightly` pre-release. The notes name the commit and say the build is unsigned.
- `aasm test` on a `-o:speed` build: 17 of 17 pass on Windows x64.
- Seen on GitHub: with a failing fixture the build job failed at its tests and publish was skipped, with no release made (run 47539059456, on a temporary branch); the first run on main published the `nightly` pre-release of 44aa8b6 (run 47539367673) and the next one skipped (run 47539499531).
- Failing cases: none. Supported targets: none qualified yet. Next action: M1.

## 2026-12-05: syntax mockups (AA-1.1)

- Three syntaxes written out for the same six pieces (sum loop, layout, Win32 import and call, L0 block with clobbers, contract, diagnostic): docs/mockups/syntax, pages a-lines.html (existing style), b-ssa.html and c-sexpr.html.
- Tokens counted from provider usage with `rune docs/mockups/syntax/measure.rune` (tokens.json), the same on Opus 5.5, Sonnet 5.5 and Haiku 5.5: whole set A 1,095, B 1,023, C 1,038; source alone A 946, B 964, C 958.
- Failing cases: none. Supported targets: none qualified yet. Next action: the owner's pick, then AA-1.2 for the syntax picked. Nothing is built on the syntax before it (D10).

## 2026-12-05: grammar v0 (AA-1.2)

- Mockup A, Lines, was picked at the gate (D14).
- docs/language.md: EBNF for the lexical grammar, modules and `use`, typed virtual registers and slots, constants, data, layouts, imports, functions, contracts, bodies and labels, the L1 operations of M2 and M3 with their conditions, and x64 L0 blocks; the canonical layout of `aasm fmt` in 20 rules; the reserved and contextual words; what is not in v0.
- 16 examples, each a whole file named as a fixture (`<!-- fixture: NAME -->`) for the parser (AA-2.2) and the formatter (AA-2.1), including a non-canonical input and its canonical output.
- Not checked by a program yet: there is no parser before AA-2.1 and AA-2.2, whose done-when is that every example parses and formats to itself.
- Failing cases: none. Supported targets: none qualified yet. Next action: AA-1.3 (diagnostics catalogue) and AA-1.4 (semantics notes).

## 2026-12-05: diagnostics catalogue v0 (AA-1.3)

- docs/diagnostics.md: the parts of a diagnostic (code, severity, stage, span, message, args, fix, notes), spans in line, column and byte, fixes as exact edits marked certain or maybe, the text form of mockup A, the JSON Lines form with a summary line, the budget per diagnostic, the rule that nothing is shortened without a mark, order and recovery, exit codes, and 120 codes in 8 areas.
- 3 examples named as fixtures (`diag-E0412`, `diag-E0513`, `diag-E0301`), source with its text and JSON output. Their spans and marks, and every template against the 80-byte budget, were counted once by hand-run throwaway checks, not kept; the checks that bind are the fixture test and the catalogue test that the document asks for with the checker (AA-2.x).
- Not checked by a program yet: there is no checker before AA-2.x, which turns the examples into fixtures under tests/fixtures/diagnostics/.
- Failing cases: none. Supported targets: none qualified yet. Next action: AA-1.4 (semantics notes).

## 2026-12-05: semantics notes v0 (AA-1.4)

- docs/semantics.md: 81 rules with stable IDs in 13 areas: the three outcomes (a result, a named trap, or a rejection; no undefined behaviour), values, integer wraparound and `.trap`, sign and zero extension, shifts (count mod N, constant counts of N or more rejected), division (truncating, rem MIN by -1 is 0, div traps), compares, flags (none visible in L1, exact per the SDM in L0), memory and live regions, alignment, aliasing, the memory effects of calls, FP (strict by default, reassociation opt-in, NaN bits per target), and seven trap kinds with precise traps.
- Every rule is listed against the tests that will check it and the story that writes them. New stories for tests no story held: AA-3.9 (interpreter for the M3 operations), AA-8.7 (L0 block checker), AA-8.8 (FP delta in L1) and AA-8.9 (FP in the interpreter).
- docs/diagnostics.md: four codes the rules need, E0420, E0421, E0528 and E0529.
- Not checked by a program yet: there is no interpreter before AA-2.4.
- Failing cases: none. Supported targets: none qualified yet. Next action: the M1 show.

## 2026-12-05: a green review check means a review was posted (B583)

- .github/review-check.jq holds the verdict, with 17 cases in `rune tools/review_check_test.rune`, passing on Windows, Linux and macOS (#14).
- No model run (#16, run 47557378246): the first attempt failed, and the second passed after a review by hand of that commit. Before, such a run was green with no review (run 47538458138 on #5).
- Not tried: a pull request from a fork.

## 2026-12-06: PDB line tables (AA-2.0a)

- src/debug/pdb reads the MSF container, /names, the DBI module list and section headers, and each module's C13 lines into an address-to-file-and-line table (`pdb.read`, `pdb.lookup`). It refuses C11 lines, an OMAP and pre-VC4.1 DBI as unsupported.
- `aasm test pdb`: 7 tests, all passing on Windows x64. `pdb.compiled.procedures` builds tests/fixtures/pdb/lines with the locked compiler at `-debug -o:minimal`: each of its 6 procedures starts at its declaration or first statement, and its own lines cover its code end to end. `pdb.compiled.damaged` cuts that PDB at 63 lengths and flips 376 bytes: errors or tables, no crash, no leak. 55 synthetic malformed cases (2 of them valid forms that must be read) each give their exact error; every allocation failing in turn gives Out_Of_Memory with nothing leaked.
- Coverage of src/debug/pdb: every line reached by these cases, checked by reading each branch against them, until `aasm cover` (AA-2.0) measures it. No exclusion markers.
- At `-o:minimal` a return statement can have no code of its own (fibonacci's `return n`), so the test does not ask for it.

## 2026-12-06: line coverage (AA-2.0b)

- `aasm cover [FILTER] [--files PATH]... [--json] [--budget BYTES]` builds cmd/aasm at `-debug -o:minimal` into build/cover (again only when its inputs change), runs `aasm test FILTER` under the Windows debug API (hidden, DEBUG_PROCESS, CREATE_NO_WINDOW, made inside a kill-on-close job, waiting only on debug events) with a one-time INT3 at the start of every run of code that src/debug/pdb finds for the counted files, and reports per file the lines that did not run. A crash is reported with its exception code and line. The programs the tests start are debugged too, and those whose code is the same as aasm's get the same breakpoints. `--files` paths are cleaned and must stay under the root. Exit 0 only when the tests pass, nothing crashes, a line was counted and every counted line ran.
- `// cover: off (REASON)`: line, next line or block; the three reasons of docs/QUALITY.md, and any other is an error with its line.
- A line ran only when every run of its code ran (docs/QUALITY.md): a switch's comparisons and the copies of a `defer` at each exit would otherwise show untested code as run. The trap a check jumps to is not counted.
- `aasm test cover.`: 27 tests on Windows x64, among them tests/fixtures/cover/known (a program whose every line with code is marked run or not run, checked line by line, on two threads), an access fault and a trap in the child, the time limit (also for eight threads that make debug events without end), a program that cannot start, each debugger call made to fail (`cover.trace` faults), unreadable sources and a folder with no code. `toolchain.` 4 and `process.` 4 more (no folder for the output or no memory to name it, output that cannot be read).
- `aasm cover --files src/cover --files src/process --files src/toolchain --files cmd`: 598 of 598 lines, 2 exclusion markers (cmd/aasm/main.odin: the built-in lock and the program's own path, both `allocation failure`); CI runs it, 7 s with the builds cached. src/process and src/toolchain moved out of src/testing for it (`aasm test` and `aasm cover` share them).
- Measured, not gated: src/debug/pdb 320 of 322 lines; the two missed are `defer` lines in lines.odin (64, 115) with 18 `or_return` exits no test takes. src/testing 1137 of 1166: the lines missed report a failing test (or skip on a processor with no AVX2).
- Not counted: a procedure nothing refers to (it is not in the image). Supported targets: Windows x64; Linux and macOS with their ports.
- Failing cases: none. Next action: the untested exits of src/debug/pdb; branches with AA-2.6.

## 2026-12-06: the coverage gate (AA-2.0c)

- `aasm cover --changed BASE` counts only the lines changed since the copy of the repository in BASE (its own diff, no repository read). CI runs it on every pull request against a checkout of the base commit, then runs `aasm cover` on all of src and cmd (D18).
- D18 narrows D17: only src/testing/suite_*.odin is measured and not gated. `aasm test --failing-suite` runs three tests that fail on purpose; `runner.failing-suite` runs them in a child and checks every line of the report and the exit code 1.
- src/debug/pdb is at 100% (`pdb.synthetic.cut-headers` takes the exits of lines.odin that no test took) and gated. The marker on cmd/aasm/main.odin for this program's own path is gone: `aasm test` moved to src/testing/command.odin and `cli.no-own-path` tests that failure.
- `aasm test`: 69 of 69 pass on Windows x64, at `-o:minimal` and `-o:speed`.
- Coverage (`aasm cover --budget 0`): 1367 of 1367 gated lines (100%) in 20 files. Cover markers: 1 (cmd/aasm/main.odin, the built-in lock, `allocation failure`). Measured, not gated: 1068 of 1094 lines of the test suites.
- Failing cases: none. Not yet: branches (AA-2.6). Supported targets: Windows x64. Next action: AA-2.1 and AA-2.2.

## 2026-12-06: x64 instruction table and encoder (AA-2.5)

- src/target/x64: 43 forms of mov, add, sub, push, pop, call and ret, each citing its Intel SDM row (vol. 2, order 325383, Opcode and Instruction columns), with its operands, encoding, REX.W and flag effects. `encode` takes the shortest form, `encode_form` one named form. Refused, with the reason: a high byte beside a register that needs REX, operands no form takes (E0402), an immediate too large. Listed in docs/targets/win64.md.
- Fixtures: tests/fixtures/x64/forms (every form, every register of each register operand, the REX edge cases r8-r15 and spl, bpl, sil, dil), select.hex (the form chosen), prologue.hex (push rbp, mov rbp, rsp, push r12, sub rsp, ..., ret, called natively: 42).
- Tests: x64.forms, x64.select, x64.rejects, x64.byte-registers (every pair of the 20 byte registers), x64.prologue, tables.cite-matches-encoding, tables.flags-per-form (FLAG-2: against the SDM, and natively for every mov, add and sub form over edge values with all status flags clear and set), tables.no-control-state (FLAG-5: no DF or MXCSR writer in the table, and natively DF and MXCSR unchanged). All 8 pass on Windows x64 at -o:minimal. x64.forms was seen to fail on a changed byte and on a missing register, tables.cite-matches-encoding on a wrong opcode, tables.flags-per-form on wrong flag effects, both against the SDM and natively. cmd/aasm type-checks for linux_amd64, linux_arm64 and darwin_arm64.
- Coverage: `aasm cover x64 --changed` against main: 86 of 86 changed gated lines (100%), no markers.
- SDM revision: 325383-093, dated 2026-09-24, the one Intel's SDM page offered on 2026-12-06 (the page read, the PDF's name and date from its headers). Unchecked: the text of each cited row against that PDF, line by line. Failing cases: none. Not yet: memory operands of mov, add and sub (M3), the decoder round trip (AA-2.6). Supported targets: Windows x64. Next action: AA-2.6.

## 2026-12-06: independent x64 decoder (AA-2.6.1)

- src/target/x64/decode: `decode` reads one instruction of the rows of mov, add, sub, push, pop, call and ret from the Intel SDM (vol. 2, 325383-093: prefixes, REX, ModRM, displacements, immediates), with its own register tables and none of the encoder's. Errors: `Truncated`, `Too_Long` (past 15 bytes), `Not_Decoded` (other opcodes, digits, prefixes and addressing, and near call and ret with 66).
- Tests: `x64.decode.round-trip` decodes every line of the 10 x64 fixtures (every form of the table) back to the instruction its comment names, all its bytes, immediates compared at the decoded operand size; `x64.decode.mismatch` shows 14 wrong decodings fail it (register, order, size, mnemonic, operand count, immediate, displacement, kind, a byte left over, too few); `x64.decode.edges` holds 40 cases of the SDM's rules (REX before 66 ignored, the last REX counts, REX.W over 66, REX.X and REX.B on rip ignored, byte registers with and without REX, rip in any r/m before an immediate) and of each error. Seen to fail: the round trip with SUB 29 decoded as ADD. tests/fixtures/x64/return-constant.hex now names its instructions in the x64 fixture layout.
- `aasm test x64.`: 9 of 9 pass on Windows x64 at -o:minimal. cmd/aasm type-checks for linux_amd64, linux_arm64 and darwin_arm64. Coverage: `aasm cover x64. --files src/target/x64/decode`: 87 of 87 lines (100%), no markers.
- Failing cases: none. Not yet: conditional jumps and branch coverage (AA-2.6), memory addressing (M3). Supported targets: Windows x64.

## 2026-12-06: PE32+ console executable writer (AA-2.8.1)

- src/format/pe: `pe.write` gives a Windows x64 console program from its code, its imports by name and its rel32 fixups (to an import slot or an offset in the code): the MS-DOS header and stub, the COFF and PE32+ headers, .text, and .rdata with the import address table, directory, lookup tables, hints and names. File alignment 0x200, section alignment 0x1000, image base 0x140000000, no time stamp; DYNAMIC_BASE, HIGH_ENTROPY_VA, NX_COMPAT and TERMINAL_SERVER_AWARE; the checksum. Layout and limits: docs/formats.md.
- A fixup whose distance does not fit in 32 bits is refused with E0801 (new: area 08xx Output and stage `emit` in docs/diagnostics.md), with the distance it would need; an image past 4 GiB is E0903 and no memory E0904 (new, 09xx); every other refusal (entry, field or target outside, fixups out of order, a bad name) is E0999.
- Fixtures, written by hand from the specification: tests/fixtures/pe/exit-42 (kernel32!ExitProcess(42), every field named), imports (two DLLs, the fourth slot), no-imports (one section), align-0200 (code of exactly one file alignment), align-1001 (one byte past a page, and a fixup into the code).
- Tests: `pe.fixtures` (5 images byte for byte), `pe.runs` (Windows runs exit-42 and imports: exit codes 42 and 7), `pe.checksum` (equal to imagehlp CheckSumMappedFile on every image and on each with an odd length), `pe.fixup-range` (both ends of the range taken and the one past each refused, addends beyond i64 reported exactly, the diagnostic and its args), `pe.rejects` (17 programs refused, each with its E0999 message, and the two edges that are not: a fixup to the end of the code, a DLL with no functions), `pe.too-large`, `pe.out-of-memory`. 7 of 7 pass on Windows x64 at -o:minimal; `cli.` and `runner.` pass. Seen to fail: all fixtures and the checksum oracle with NX_COMPAT cleared and with one bit of the checksum sum changed. cmd/aasm type-checks for linux_amd64, linux_arm64 and darwin_arm64.
- Coverage: `aasm cover pe. --changed` against main: 148 of 148 changed gated lines (100%), no markers; src/format/pe 143 of 143 lines.
- Unchecked: whether Windows moves the image away from its preferred base (it has no base relocations, and no absolute address needs one yet). Failing cases: none. Supported targets: Windows x64. Next action: the rest of M2, `aasm build add.aasm` lowering to code that this writes.

## 2026-12-06: lexer and canonical formatter (AA-2.1.1)

- src/syntax: `lex` gives every token of docs/language.md with its byte span and the 01xx diagnostics; `format` gives the canonical layout (the 20 rules) or the 02xx diagnostics, following the grammar without building a tree (the parser and tree are AA-2.2); `render` writes the text form of docs/diagnostics.md (the echo with its 100-column window, fixes with the line after them, the fix budget, notes past two counted). `aasm fmt FILE` prints the canonical text, or the diagnostics on standard error and exits 1; a file it cannot read is E0901, one past 16 MiB E0902, exit 2.
- Fixtures: the 16 examples of language.md as tests/fixtures/syntax/NAME.aasm, and 33 malformed files in tests/fixtures/syntax/errors with their expected standard error, byte for byte, together giving every 01xx and 02xx code.
- Tests: `syntax.examples` (each fixture is its example in language.md), `syntax.fmt.examples` (each formats to itself, fmt-in to fmt-out, and again to itself), `syntax.tokens` (32 tokens of every kind and their spans), `syntax.diagnostics` (aasm fmt on each error file), `syntax.catalogue` (every code's stage and template is its row in diagnostics.md), `syntax.fixes` (each certain fix applied removes its diagnostic and brings no new code), `syntax.damaged` (every example cut at every byte and each byte replaced by 13 others: no crash, and text it gives formats to itself), `syntax.render`, `syntax.fmt.cli`, `syntax.fmt.files`, `syntax.fmt.layout`. 11 of 11 pass on Windows x64 at -o:minimal; `cli.` and `runner.` pass. cmd/aasm type-checks for linux_amd64, linux_arm64 and darwin_arm64.
- Found and fixed while reviewing the expected outputs: a fix that put the L0 clauses in order took its span after sorting them; a control byte right after `\` in a string had a certain fix that made `\\x01`.
- Coverage: `aasm cover syntax. --changed` against main: 1133 of 1133 changed gated lines (100%), no markers.
- The renderer finds positions from a line index and echoes only the characters near the mark, and writes each diagnostic as it is made, so its time grows with the diagnostics, not with diagnostics times the file. No speed figure is claimed: there is no paired benchmark yet (docs/PERFORMANCE.md).
- language.md rule 17 now says where a comment inside a joined header or list goes. E0108's template says "number literal": a float's `_` is reported too. Unchecked: echo columns for wide (CJK) characters, which count as one; out of memory. Failing cases: none. Supported targets: Windows x64. Next action: AA-2.2, the parser and its tree.

## 2026-12-06: parser to the syntax tree (AA-2.2.1)

- src/syntax/parse.odin: `parse` gives the syntax tree of src/syntax/tree.odin (declarations, layouts, imports, functions with their contract attributes, locals, body lines, L0 blocks with their clauses, operands, and expressions as terms of factors; every declaration, line, operand, attribute, clause, field, name, type, literal, expression and factor with its byte span) and the 02xx diagnostics. A declaration with an error is left out of the tree. The grammar is read once: `aasm fmt` now prints the tree (format.odin), so the formatter and the parser cannot disagree.
- Recovery: one diagnostic per broken declaration, none in the text skipped. Two fixes to what AA-2.1 did: an error at the end of a line no longer swallows the declaration on the next line (`D :: u32` then `last :: fn() ---` lost `last`), and a body, layout or import whose `}` is missing ends at the next top-level declaration with E0204, which then parses (before, its first line was read as an instruction and the declaration was lost). In an import, an unindented `NAME :: fn "conv" (params)` line stays an entry unless what follows its params starts a function (`-> (`, an attribute, `[`, `{` or `---`); then it ends the import with E0204 and parses as a function (errors/e0204-import-fn.aasm). Landed on main as ce003ce (pull request 27).
- Fixtures: tests/fixtures/syntax/NAME.tree, the tree of each example of language.md written out (fmt-in has fmt-out's), read against its source by hand; errors/recovery.aasm (six errors in six declarations, seven good declarations around them, none reported) and errors/e0204-import.aasm, with their standard error byte for byte.
- Tests: `syntax.parse.examples` (each example parses with no diagnostic to its .tree, and its formatted text to the same tree), `syntax.parse.spans` (27 spans: the module, a use and its path, a layout, a field and its type, an import and its entry, a constant, a data declaration, a function's header, two attributes, its locals opening and a local's type, a label, an instruction, a memory operand, its address and a factor, a call, an address argument and `nil`, an L0 block's header, a clause and a line, and a whole function), `syntax.parse.constructs` (groups, builtins, floats, memory with `+ -` and `*1`, grouped call destinations, `nil` and labels as arguments, `#export` with a symbol, a convention, `zero` data, a header over lines), `syntax.parse.recovery` (the codes in order, the declarations kept, a lexical error stops the parser). `syntax.damaged` now also checks that each of its 10,000+ damaged inputs that formats keeps its tree. 15 of 15 `syntax` tests pass on Windows x64 at -o:minimal, every existing error fixture unchanged; `cli.` and `runner.` pass. cmd/aasm type-checks for linux_amd64, linux_arm64 and darwin_arm64.
- Coverage: `aasm cover syntax --changed` against main: 962 of 962 changed gated lines (100%), no markers; src/syntax 1493 of 1493 lines.
- Failing cases: none. Supported targets: Windows x64. Next action: AA-2.3 (the verifier, on this tree) and the rest of M2.

## 2026-12-06: typed IR and its verifier (AA-2.3.1)

- src/ir: `lower` resolves and checks the syntax tree into the typed IR of ir.odin (a module's integer constants and its functions, each with typed virtual registers, a calling convention, `#entry`, `#export`, `#fp`, `#reads` and `#writes`, and a body of `mov`, `add`/`sub` `.wrap`/`.trap`, `call` and `ret` with every name resolved and every immediate in the bits of its type). `verify` checks the one path of each body: a register read before it is written (E0524), a result not written at `ret` (E0701), a body that reaches its end (E0707), and calls against `#reads` and `#writes` (E0708, E0709), with the effects of a function without a contract worked out from its calls, recursion included. Constants are exact (core:math/big): `u8 2^64*2^64*2^64 - 2^64*2^64*2^64 + 7` is 7.
- `aasm check FILE`: the diagnostics of every stage on standard error, exit 0, 1, or 2 for a bad command line, an unreadable file or an E09xx. 31 codes given: E0301 to E0303, E0309, E0310, E0312 (new: a register declared twice), E0501, E0502, E0504 to E0506, E0508 (with its certain fix), E0510, E0511, E0524, E0601 to E0605, E0701 to E0709, E0714, and E0905 (new: what grammar v0 allows past the slice, DECISIONS.md D19). E0905 diagnostics echo their line; only E0901 and E0902 have no source to show.
- Fixtures: tests/fixtures/diagnostics/CODE/*.aasm with their standard error byte for byte, 35 cases read by hand, among them the semantics.md fixtures of AA-2.3 (`diag-E0504`, `diag-E0601`, `diag-E0605`, `diag-E0524`, `diag-E0701`, `diag-E0501` with the `mov` from an `i32` to a `u32`, `diag-E0506`, `diag-E0708`, `diag-E0709`) and E0301's typo.aasm of docs/diagnostics.md; tests/fixtures/ir/fn-add and slice with their IR dumps, every value worked out by hand.
- Tests: `diag-CODE` for each of the 31 codes (every case through `aasm check`), `ir.lower`, `ir.fixes` (each certain fix applied removes its code and brings none of its stage), `ir.docs` (the doc's fixture is the case), `ir.cli`. 35 of 35 pass on Windows x64 at -o:minimal; `syntax.` (15), `runner` and `cli` pass. cmd/aasm type-checks for linux_amd64, linux_arm64 and darwin_arm64. `aasm test` now gives each test its name (`T.name`).
- Review (#29): a region a callee reaches through a local register (its own or one of its callees') is outside only a `#reads none` or `#writes none` contract, as for a local of the caller (D19, EFF-3); E0506 says what `.wrap` and `.trap` do; `aasm check` exits 2 when an E09xx is given; a declaration with a resolve error gets none of its check codes (docs/diagnostics.md, Order; fixture E0301/unchecked). Fixtures E0709/writes, E0709/unknown, E0506/policy, E0705/desttype and E0706/entry follow.
- Coverage: `aasm cover ir. --changed` against main: 662 of 662 changed gated lines (100%); src/ir 658 of 658. One marker: `allocation failure` on core:math/big's error (src/ir/exact.odin).
- Not yet: the JSON form of the fixtures (with `aasm check --json`), labels and branches, memory, data, layouts, imports, modules and L0 blocks in the IR (E0905 until their M3 stories). Failing cases: none. Supported targets: Windows x64. Next action: AA-2.4 (the interpreter, on this IR) and AA-2.7.

## 2026-12-06: IR interpreter, the correctness oracle (AA-2.4.1)

- src/ir/interp: `run` runs a function of a module `ir.check` passed, with its arguments as bits, and ends in one of the three ways of semantics.md ERR-5: the results (each the bits of its type), a trap (kind `overflow` or `stack`, the function, the instruction's index and span, and the registers of that call as the trap left them, the destination unwritten, ERR-2), or unmodelled at a call of a function written with `---` (or when the function run is one). It runs all of v0 of the IR: `mov`, `add` and `sub` with `.wrap` (mod 2^N, INT-1) and `.trap` (the exact result read in the type's own range, INT-2), `call` and `ret`. Calls are frames in a list, not host recursion, so the depth limit (100,000 by default, ERR-7) is the interpreter's own.
- Tests: the six semantics.md names for AA-2.4, `interp.val.width-held` (a `u8` add wraps at 8 bits through calls), `interp.val.literal-bits` (hexadecimal in a signed type, negative literals, an exact constant expression, an immediate source), `interp.int.add-wrap`, `interp.int.sub-wrap`, `interp.int.add-trap` and `interp.int.sub-trap` (every integer type, every pair of 0, 1, 2, MAX-1, MAX, MIN, MIN+1, -2 and -1, expected values from carry and sign bits, apart from the interpreter's 128-bit arithmetic; a trap at its line with the registers unchanged); and `interp.call.results` (tests/fixtures/ir/slice.aasm run), `interp.call.unmodelled` and `interp.err.stack-depth` (written ahead of AA-3.9, which keeps `interp.err.unmodelled` for L0 blocks; the limit is pinned at both edges: `twice` nests two frames, traps at a limit of 1 and runs at 2). Fixtures tests/fixtures/interp/calls.aasm and literal-bits.aasm, both in the canonical form of `aasm fmt`. 9 of 9 pass on Windows x64 at -o:minimal; `ir.`, `runner` and `cli` pass. cmd/aasm type-checks for linux_amd64, linux_arm64 and darwin_arm64. A mutation of the trap limits (`a > b`, `exact <= limit`) fails `interp.int.add-trap` and `interp.int.sub-trap`.
- Coverage: `aasm cover interp. --changed` against main: 78 of 78 changed gated lines (100%), no markers; src/ir/interp 77 of 77.
- Not yet: an `aasm run` command, the operations of M3 (AA-3.9). Failing cases: none. Supported targets: Windows x64. Next action: AA-2.7 and the native comparison of AA-2.11.

## 2026-12-06: Win64 lowering for the first slice (AA-2.7.1)

- src/target/x64/win64: `lower` turns a module `ir.check` passed into x64 instructions for each function with a body. Arguments go in RCX, RDX, R8 and R9 and the result in RAX, at their own widths. Each virtual register gets one register for the whole function: volatile first in a leaf, nonvolatile in a function that calls, R11 as scratch for wide immediates. A function that calls has RSP 16-byte aligned with 32 bytes of shadow space at every call. Calls and `.trap` checks stay symbolic (`Call`, `Trap`) until AA-2.7a (D20). docs/targets/win64.md, Lowering.
- Diagnostics (E0905, from the lowering, not `aasm check`, D20): float and vector registers, a fifth parameter, a second result, spilling. A function that calls one with such a signature is not lowered.
- Tests: `win64.lower` (tests/fixtures/win64 leaf, calls and native against their .lower dumps, and every instruction encoded), `win64.stack` (RSP followed from the instructions alone: 16-byte alignment and 32 bytes of shadow at each call, back at each ret, only pushed nonvolatile registers named), `win64.native` (every function of native.aasm called from Odin with noise above each argument's width, 28 runs equal to the interpreter, two callers among them running their callees through `mov r11, ADDRESS; call r11` until AA-2.7a), `win64.probe` (two callers of an Odin function that checks RSP on entry, its narrow arguments with noise above them, and writes the whole shadow space; 6 runs), `win64.rejects` (two cases, seven diagnostics). 5 of 5 pass on Windows. Checked by breaking it on purpose: swapping R8 and R9 fails `win64.native`, so does keeping a caller's value in R10 across a call, the wrong frame parity fails `win64.stack` and `win64.probe`, and no shadow space makes `win64.probe` crash.
- Coverage: `aasm cover win64 --changed` against main covers 146 of 148 changed gated lines. The other two, the new body of `call_returning_u32` in src/testing/native_windows.odin, run under `aasm cover fixture.`. CI's whole-repository `aasm cover` is green. src/target/x64/win64: 139 of 139, no markers.
- Not yet: the bytes. CALL rel32, JO and JB rel32, UD2 and the assembly that places the code are story AA-2.7a, now a dependency of AA-2.9. Failing cases: none. Supported targets: Windows x64. Next action: AA-2.7a.

## 2026-12-06: branch coverage (AA-2.6b.1)

- `aasm cover` counts both ways of every conditional jump of the counted lines, found with our own decoder (`decode.extent`, which now also says where a `[rip + disp32]` displacement sits, and tells a CALL through memory from a JMP through it). Reports give `N of M branches` and, per file, the line of each jump with `never reached`, `never jumped` or `always jumped`. Both CI gates count branches: `--changed` every way on a changed line, the whole run every way outside the 23 files of `BRANCHES_OWED` (D21).
- Speed: a jump that still has a way to see is moved, with the instructions around it that nothing else leads into, into stubs beside the image, where each way stops the program once. A hot loop no longer stops it on every pass: `cover.trace.stubs` checks that the known fixture's loop of 5000 passes stops the program fewer than 500 times with the stubs and more than 5000 times without. A fault in a moved instruction runs again from the image, which has the unwind data the stubs lack (`cover.trace.unwind`: a handler of the known fixture finds it). No timing is claimed (no paired benchmark of docs/PERFORMANCE.md was run).
- The jumps the compiler adds on its own (the bound before a jump table, the guard after a shift by CL) do not count; neither does a way into a lone UD2.
- Tests: `cover.branch.find` (ways in, landings, what moves with a jump, two jumps that would share bytes, both compiler guards, with what Odin gives for `{way}` and for `x >> n` and near misses of each, among them a user's `c < 32` after a shift on the same line, whose CMP reads another slot, and the count stored at the end of the line before), `cover.branch.conditions`, `x64.decode.extent` (rip, Call_Indirect, jumps and calls through ModRM with 66 refused, EXTRQ and INSERTQ read, XBEGIN refused), `cover.trace.stubs` (the known fixture's hot loop: under SPINS/10 stops with the stubs, over SPINS without, the same lines and ways either way, landings in order), `cover.trace.child-stubs` (a started program gets the stubs, or breakpoints when they cannot go there; one of another image or whose code cannot be read gets none), `cover.trace.undecoded`, the trace faults (with the stubs' write), and `cover.report.*` with owed branches. `aasm test`: 159 of 159 pass on Windows x64.
- Coverage (`aasm cover --budget 0`): 4516 of 4516 gated lines (100%), 500 of 500 gated branches (100%), owed 2900 of 3040 branches of 23 files. `aasm cover --changed` against main: 476 of 476 changed lines, 457 of 457 branches. Cover markers: unchanged.
- Failing cases: none. Not yet: the 140 owed ways, tasks AA-2.6b.2 to AA-2.6b.8, each taking its files off `BRANCHES_OWED`. A way of trace_windows.odin that went in some runs and not others (whether ntdll lay within 4 GiB of the image, by ASLR) is fixed, and so is one of toolchain/build.odin (owed) that varied with what build/ held: `toolchain.build.refused` now sets up each state of the stamp and the product. Supported targets: Windows x64. Next action: AA-2.6b.2.

## 2026-12-06: src/cover's owed branches (AA-2.6b.2)

- Every way of src/cover's conditional jumps runs: changed, command, marker, report and trace_windows are off `BRANCHES_OWED`, which now lists 18 files.
- Ways no input can take were written away, not tested: the edit search of changed.odin ends only by its break, report.odin looks a file's changed lines up once (the lookup that could miss runs when every line counts), marker.odin finds `//` and `/*` with `has_prefix` (the `&&` chain tested `c == '/'` again where it always held), and build_aasm makes the build folder only when it is not one, with the compiler's hash from `toolchain.compiler`, which now returns it.
- Tests: `cover.markers.literals-and-comments` (a brace followed by code, a lone and a last `/`, a literal and a block comment that do not end), `cover.command.arguments` (`--files ..`), `cover.command.nothing-counted` (a second run into the same build folder builds nothing again), `cover.changed.wrong-base` (a path with no absolute form), `cover.report.json` (a backslash), `cover.report.text` (nothing to list under a head over the budget, where the count of `fit` ends with its loop), `toolchain.compiler.found`, and on the known fixture `cover.trace.trap-unwatched` (an INT3 with no breakpoint of ours), `cover.trace.crash-outside` (calls to 0 and to the kernel's half), `cover.trace.child-crash` (a started program's crash is its own) and `cover.trace.time-limit-no-end` (with the new fault `Terminate`: the grace ends the wait). `aasm test`: 165 of 165 pass on Windows x64; the other targets type-check.
- Coverage (`aasm cover --budget 0`): 4600 of 4600 gated lines, 1131 of 1131 gated branches, owed 2380 of 2499 branches of 18 files. `aasm cover --changed` against main: 15 of 15 changed lines, 18 of 18 branches. Cover markers: unchanged.
- Failing cases: none. Not yet: 119 owed ways, tasks AA-2.6b.3 to AA-2.6b.8. Supported targets: Windows x64. Next action: AA-2.6b.3.
