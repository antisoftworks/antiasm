# AntiASM

Typed assembly toolchain for LLM-written programs, in Odin. Public repository: github.com/antisoftworks/antiasm. Nothing internal goes into it: no hostnames, keys, mail or private paths.

- Plan of record: docs/PLAN.md. Why: docs/REVIEW.md. Decisions: docs/DECISIONS.md. Evidence: STATUS.md. The original handoff: docs/handoff/ (its CLAUDE.md mandate still applies, except where DECISIONS.md says otherwise).
- Toolchain: Odin dev-2026-12, isolated and recorded in toolchain.lock. Never the machine's global Odin, never `-o:none`. Work builds use `-o:minimal`, releases and benchmarks `-o:speed`.
- Build: `odin build cmd/aasm -out:build/aasm.exe -o:minimal`. Test: `build/aasm test [filter]`. Run only the tests of what changed.
- Work lands by pull request. CI (.github/workflows/ci.yml) and the Claude review (.github/workflows/claude-review.yml) must be green.
- Main features: `aasm version` says the version and the toolchain pin; `aasm test [filter]` is the test runner (suites in src/testing, byte fixtures in tests/fixtures, ABI probes as `abi.`).
- No outside code, libraries, assemblers or linkers. Development oracles only per D8.
- Scripts, if any are ever needed, are Rune. No Python, no heredocs, no sleeps.
