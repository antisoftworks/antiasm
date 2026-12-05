# Review of the handoff (2026-12-05)

The handoff (docs/handoff/) is a sound plan for an optimizing kernel assembler. It is not yet a plan for the goal it serves: whole, large programs written in assembly by LLMs. This note says what holds, what is wrong or missing, and what the plan in docs/PLAN.md changes. Every claim below was checked as noted; what was not checked says so.

## What holds

- Odin as the host language, own code only, no shelled-out assembler or linker, deterministic offline builds.
- An interpreter as the correctness oracle, byte-exact encoding fixtures, native execution required before a target counts as qualified.
- One engine behind the CLI, the MCP adapter and the optimizer.
- Keeping estimates, measurements, test evidence and proofs apart; never calling a passing test run a proof.
- Paired benchmarks with a bootstrap interval and a promotion rule. Tokens measured as a cost of their own.
- Superoptimization deferred until there is an honest baseline to beat.

## Checked facts

- Odin's release marked Latest is dev-2026-12, published 2026-12-01, commit 709b1cf510c95f4890976aae2f57e06e2efde230 (seen with `gh release list` and `gh api` on 2026-12-05). The Windows asset odin-windows-amd64-dev-2026-12.zip has sha256 d2eb99e4...ddaea8 per GitHub's digest; the lock is written once it has been downloaded and hashed here.
- This PC's Odin is dev-2026-10-nightly:84bc3fc (`odin version`).
- The newest MCP specification revision is 2026-07-28 (the schema folder of modelcontextprotocol/modelcontextprotocol lists 2024-11-05 to 2026-07-28 and draft).
- Unchecked: the December newsletter's text on SIMD passing, vectorcall and fastcall. Story AA-0.3 reads it and records what it says.

## What is wrong or missing

1. **There is no language.** The handoff names a grammar for "one typed function with add and return" and nothing more. Writing large programs needs modules, named constants, struct and array layouts, data and read-only sections, strings, imports from the OS, a first-party runtime (memory, files, console, threads, time), and a way to share code between functions without textual macros that hide what runs. The language is the product. It gets its own milestone, designed first, with mockups for the owner to pick from.
2. **Portable assembly or target assembly: it has to be both.** Typed virtual registers that the tool allocates, plus a later AArch64 port, mean the main language is a portable typed assembly: one operation is one machine idea, with no hidden control flow, allocation or calls. Hand-tuned kernels still need exact instructions for one target. The plan has two levels: L1, portable typed assembly that is the default for whole programs, and L0, target blocks with exact instructions and physical registers whose clobbers the tool checks. Without L1, every program would be written three times, once per target.
3. **Windows needs unwind data from day one.** Every x64 function that calls something or moves the stack must have .pdata and .xdata, or stack walks, exceptions and crash reports break. The handoff says "unwinding where supported". The plan emits it in the first slice that has a non-leaf function.
4. **No debug information.** Without CodeView line and symbol data (PDB) and DWARF or Mach-O equivalents later, nobody can debug an assembly program or read a crash report. Added as its own milestone, before the performance work.
5. **Mach-O binaries on Apple silicon must be code-signed** (ad-hoc at least) or the kernel will not run them. That is not mentioned. It goes into the macOS milestone.
6. **Hardening flags.** Emitted PE files set DYNAMICBASE, HIGH_ENTROPY_VA, NXCOMPAT and a proper checksum by default. Tiny hand-made executables are also a known trigger for antivirus heuristics; the PE writer follows the normal section layout, and the release builds are signed.
7. **The first slice is too big for one task.** Grammar, parser, typed IR, interpreter, lowering, encoder, PE writer, CLI and fixtures in one step goes against small tasks. It is split into thirteen stories, each with its own test.
8. **Prior art in our own code was not consulted.**
   - Odin now has typed inline assembly procedures with symbolic operands, scratch registers and declared clobbers, and one of our games already uses them for its movement loop, keeping assembly only where it measures faster. That is the baseline AntiASM has to beat or justify itself against: AntiASM's case is whole programs, LLM-sized tools, checked contracts and measured variants, not single hot loops.
   - One of our products already has x86-64 and AArch64 JIT emitters written in Odin. They are studied before our encoder is written, and that product may later move onto AntiASM's encoder.
   - Our shared library has hand-specialized x86 scanning code. It is the first real customer for an AntiASM kernel, linked into an Odin program.
9. **Interop with Odin is the first real use.** Our products are Odin. AntiASM objects must link into an Odin program through `foreign import` with the C calling convention. This comes before any whole-program work, so value shows early.
10. **The token story needs more than an MCP adapter.** It also needs: one canonical text form with a formatter, so diffs stay minimal; stable IDs for functions, blocks and instructions; contracts (arguments, results, clobbers, memory effects, CPU features) that let a model reason about one function without reading its callers; short diagnostics with a code, the exact span and a suggested fix; and `explain` cards for one block with liveness and register pressure. The token benchmark is set up early (M5), not left for qualification.
11. **The rules this project lives under differ from the handoff.**
    - "Obtain the owner's decision" now means the organizer's decision (global rule of 2026-11-12). Only passwords, payments, signatures and design picks are the owner's.
    - Our global Odin pin is dev-2026-10. The handoff wants the latest release. Both are met by an isolated toolchain for this repository only, never installed over the pin. Its ABI probes also count as the measurement for moving all three machines later.
    - `-o:none` is never used (it miscompiles core:crypto with the pinned compiler). Work builds use `-o:minimal`, releases `-o:speed`.
    - No Python, no heredocs, no sleeps. The tool is its own test runner (`aasm test`), so CI needs no scripts at all. Any script we do need is Rune.
12. **The project is public.** The plan, code and fixtures go to github.com/antisoftworks/antiasm. Nothing internal goes in: no hostnames, keys, staging details or the owner's mail. The AntiMail project holds the internal side.
13. **Pull-request review by Claude on a public repository** carries prompt-injection risk from outside contributors. The workflow runs on `pull_request` (never `pull_request_target`), skips forks (the action's default), has only read access to code plus write for comments, and never sees a secret on a fork's run. Merging stays behind green CI and the organizer.
14. **Development oracles.** XED, llvm-mc and objdump are useful to cross-check encodings. They are allowed only as optional development checks, never in the shipped tool or the default build. Our own independent decoder is the oracle in CI.
15. **Timing data.** uops.info tables may not be imported until their terms are read and recorded. The first cost model is built from our own measurements (nanoBench-style dependent and independent chains run by our harness).

## Outcome

docs/PLAN.md replaces docs/handoff/PLAN.md as the plan of record. The handoff stays as written, as the source it came from. Decisions taken are in docs/DECISIONS.md.
