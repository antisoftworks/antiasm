# AntiASM plan of record

Supersedes docs/handoff/PLAN.md (kept as the source). Why it differs: docs/REVIEW.md. Decisions: docs/DECISIONS.md. Evidence per milestone: STATUS.md.

## Goal

Whole, large programs written in assembly by LLMs, with tools that keep each model conversation small and cheap, code that is measurably faster than what a compiler gives, and quality that is proven by evidence rather than claimed. Windows x64 first. Then Linux x64, macOS arm64 and Linux arm64.

## Shape

- **L1, portable typed assembly.** The language for whole programs. Each operation is one machine idea: an add, a load, a compare-and-branch, a call. Nothing is hidden: no implicit control flow, allocation or conversion. Values live in typed virtual registers (`u8..u64`, `i8..i64`, `f32`, `f64`, `ptr`, `v128`, `v256`, `v512`). The tool allocates registers, lays out frames and applies the ABI. Width, signedness, wraparound and FP policy are always spelled out.
- **L0, target blocks.** Exact instructions for one target, with physical registers allowed, inside an L1 function. Inputs, outputs and clobbers are declared, and the tool checks them against its own instruction tables. This is where hand-tuned kernels live, one variant per CPU feature set.
- **Contracts on every function.** Arguments, results, clobbers, memory effects (reads, writes, which regions), alignment, CPU features, and whether FP may be reassociated. A model reads the contract, not the body, when it works on a caller.
- **Modules, layouts, data.** Named constants, struct and array layouts with explicit size and alignment, read-only and writable data, strings, imports from the OS by DLL or library and symbol. Shared code is reused through typed templates whose expansions can be queried, never through textual macros.
- **One canonical text form.** `aasm fmt` gives the single layout, so a change is the smallest possible diff.
- **One engine.** CLI, MCP server and optimizer call the same typed operations: query, read, patch, check, verify, build, run, bench, explain, fmt.
- **Own everything.** Lexer, parser, IR, verifier, interpreter, encoder and decoder, PE/COFF/ELF/Mach-O writers, linker, CodeView/DWARF writers and the benchmark harness, all in Odin. No outside libraries, assemblers or linkers.

## Packages

`cmd/aasm` (CLI), `src/syntax` (lexer, parser, formatter, diagnostics), `src/ir` (typed IR, verifier, interpreter), `src/target/x64` (instruction tables, encoder, independent decoder, lowering, Win64 and SysV ABIs), `src/target/a64` (later), `src/format/{pe,coff,elf,macho}`, `src/link`, `src/debug` (CodeView, later DWARF), `src/engine` (the typed operations), `src/mcp`, `src/store` (content-addressed cache and revisions), `src/bench`, `tests/fixtures`. The tool is its own test runner: `aasm test [filter]`.

## Milestones

Every milestone is a few small stories and ends in a show. A design stops at a pick of mockups. A phase passes only when its demo runs through the public CLI.

| # | Milestone | Ends with |
|---|---|---|
| M0 | Repository, toolchain and public page | Public repo with README, CI and review workflows; isolated Odin dev-2026-12 locked; Odin-to-Odin ABI probes recorded; site page picked |
| M1 | The language | Three different syntax mockups, the owner's pick, then grammar v0, the diagnostics catalogue and the semantics notes for the first slice |
| M2 | First executable | `aasm build add.aasm` gives a PE32+ that returns `a+b` as its exit code, checked against the interpreter, with byte-exact fixtures |
| M3 | Control flow, memory, calls | Branches, loops, loads and stores, calls, spills, the verifier, .pdata/.xdata unwind, recursion |
| M4 | Objects, linking, Odin interop | COFF objects, our linker subset, an AntiASM kernel called from an Odin program, a kernel archive with its manifest |
| M5 | The agent workflow | MCP server (spec 2026-07-28) with query, read, patch, verify, build, run; revisions and conflicts; the token benchmark baseline |
| M6 | Debuggable programs | CodeView line and symbol info in a PDB, readable stack traces, structured fault reports from `aasm run` |
| M7 | Performance backend | Indexed IR, linear-scan allocation, dependency graph, scheduling, the paired benchmark harness |
| M8 | Native tuning | Wrapping u32 sum, byte scan and dot product in baseline and feature-qualified variants, CPUID dispatch, beaten antilib baseline measured |
| M9 | A whole program | A real command written entirely in AntiASM (a fast `wc`), measured against the original, shipped as an AntiTerm command |
| M10 | Qualification and first release, Windows | Fuzzed parser and decoder, seeded random programs, interpreter-vs-native, two identical builds, docs, signed release |
| M11 | Linux x64 | ELF writer, SysV ABI, native runs in WSL and on Linux |
| M12 | macOS arm64 | AArch64 tables, encoder and decoder, Apple ABI, Mach-O writer with ad-hoc signing, native runs on the Mac |
| M13 | Linux arm64 | AAPCS64 on ELF, native runs |
| M14 | Library system | Design and tooling for core and vendor libraries (docs/VENDOR.md): package shape, the binding generator, `aasm lib add`, `aasm api` and the MCP lookups |
| M15 | First game libraries | Win32 core, Vulkan from vk.xml, GameInput/XInput, XAudio2, SDL3, Box2D; a small game sample written in AntiASM |
| M16 | First network libraries | Winsock2 with IOCP and Registered I/O, MsQuic, ENet; an echo server and client sample, measured |

Libraries (M14 to M16) start only after M10: the assembler comes first, solid, optimized and LLM-friendly. Game and network libraries come first because they bring the most people.

## Nightly builds

From M0 on, a scheduled workflow publishes the `nightly` pre-release on GitHub whenever main has changed since the last one and CI is green. It rebuilds only then. It carries the binaries of every target qualified so far, a SHA256SUMS file and the commit it was built from, and it replaces the previous nightly's files. Nightlies are unsigned and say so. Tagged releases are signed.

## Measurement

docs/handoff/PERFORMANCE.md stands, with these additions. Every benchmark compares against Odin at `-o:speed` and against Odin's typed asm procedures wherever one exists. Any run that passes 30 s is stopped and recorded as "> 30 s". Performance thresholds are enforced only on a named, stable runner (this PC); GitHub runners check correctness only. Tokens are counted from provider usage on fixed replayed tasks: full-file editing against tool-driven editing, same model, same start.

## Living documents

docs/language.md (grammar, semantics, diagnostics), docs/targets/win64.md (ABI and opcode coverage), docs/formats.md (object, archive and executable subsets and their limits), docs/protocol.md (commands and MCP tools with examples), docs/benchmarks.md (method and provenance), docs/building.md (from a clean checkout), STATUS.md (evidence per milestone).
