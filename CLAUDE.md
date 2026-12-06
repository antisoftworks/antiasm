# AntiASM

Typed assembly toolchain for LLM-written programs, in Odin. Public repository: github.com/antisoftworks/antiasm. Nothing internal goes into it: no hostnames, keys, mail or private paths.

- Plan of record: docs/PLAN.md. Why: docs/REVIEW.md. Decisions: docs/DECISIONS.md. Evidence: STATUS.md. The original handoff: docs/handoff/ (its CLAUDE.md mandate still applies, except where DECISIONS.md says otherwise).
- Toolchain: Odin dev-2026-12, isolated and recorded in toolchain.lock. Never the machine's global Odin, never `-o:none`. Work builds use `-o:minimal`, releases and benchmarks `-o:speed`.
- Build: `odin build cmd/aasm -out:build/aasm.exe -o:minimal`. Test: `build/aasm test [filter]`. Run only the tests of what changed.
- Work lands by pull request. CI (.github/workflows/ci.yml) and the Claude review (.github/workflows/claude-review.yml) must be green.
- Main features: `aasm version` says the version and the toolchain pin; `aasm test [filter]` is the test runner (suites in src/testing, byte fixtures in tests/fixtures, ABI probes as `abi.`); `aasm cover [filter] --files PATH` runs those tests under the Windows debug API and reports the lines of PATH that did not run, and with `--changed BASE` only the lines changed since the copy in BASE (src/cover, docs/QUALITY.md); `aasm fmt FILE` prints FILE in the one canonical layout of docs/language.md, or its diagnostics (src/syntax: the lexer, the formatter and the text form of docs/diagnostics.md).
- Shared bases: src/toolchain (the pin, the repository root, the locked compiler, builds again only on changed inputs), src/process (hidden runs in a job, and the debugged start `aasm cover` uses), src/target/x64 (the instruction table, each form citing its SDM row, and the encoder; its coverage is in docs/targets/win64.md).
- No outside code, libraries, assemblers or linkers. Development oracles only per D8.
- Quality bar (D15, docs/QUALITY.md). No slop. Every change brings 100% line and branch coverage of what it adds or changes in src/ and cmd/ (the test suites src/testing/suite_*.odin aside, D18), measured by `aasm cover`. An exclusion is a `// cover: off (REASON)` marker that the review checks. Every instruction form has a byte-exact fixture, every diagnostic code a test that triggers it, and every semantic rule, relocation type and ABI case a test. Note: `-debug` alone means `-o:none`, so always pass `-o:minimal` with it.
- Scripts, if any are ever needed, are Rune. No Python, no heredocs, no sleeps.
