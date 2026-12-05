# Decisions

Each decision gives its reason and what it replaces. Later decisions are added at the end.

| # | Date | Decision | Why |
|---|---|---|---|
| D1 | 2026-12-05 | The repository is github.com/antisoftworks/antiasm. It is public and it is where work lands. Changes come as pull requests, reviewed by the Claude review workflow and merged after green CI. | The owner asked for it to be public under the antisoftworks organization. Pull-request review needs GitHub to be where the work lands. |
| D2 | 2026-12-05 | Odin dev-2026-12 (709b1cf), kept in an isolated toolchain folder for this repository only and recorded in toolchain.lock. Work builds use `-o:minimal`, releases and benchmarks `-o:speed` as one module, never `-o:none`. | The handoff asks for the latest release. The global pin (dev-2026-10) stays untouched for every other project, and this project's ABI probes count as the measurement for moving the other machines. |
| D3 | 2026-12-05 | Two levels: L1, portable typed assembly, and L0, exact target blocks with checked clobbers. | Whole programs across four targets need one source. Hot kernels need exact control. See REVIEW.md, point 2. |
| D4 | 2026-12-05 | The CLI is `aasm`, and source files end in `.aasm`. | Short, distinct from `as` and `nasm`, and it matches the product name. |
| D5 | 2026-12-05 | The tool is its own test runner (`aasm test`). CI calls only `odin build` and `aasm test`. | No shell, Python or heredoc in CI, and the same tests run the same way on every system. |
| D6 | 2026-12-05 | MCP is pinned to specification revision 2026-07-28. | The newest published revision (checked 2026-12-05). |
| D7 | 2026-12-05 | The Claude review uses anthropics/claude-code-action@v1 with a subscription OAuth token, on `pull_request` (opened, synchronize). It has contents read, pull-requests write and issues write, and skips forks. It never runs on `pull_request_target`. | Safe review of outside contributions on a public repository. |
| D8 | 2026-12-05 | XED, llvm-mc and objdump are allowed only as optional development oracles. Our own decoder is the oracle in CI. | Independent cross-checks without depending on them. |
| D9 | 2026-12-05 | Licence: Apache-2.0. | An explicit patent grant suits a compiler and optimizer, and it is widely accepted for public toolchains. Programs that AntiASM produces are not covered by it. |
| D10 | 2026-12-05 | The language syntax is chosen by the owner from three mockups (M1 pick) before any parser code. | The global rule on design picks. |
| D11 | 2026-12-05 | Core and vendor libraries (docs/VENDOR.md) become milestones M14 to M16, after M10. Game and network libraries come first, and bindings are generated from machine-readable descriptions where these exist. | The owner: they save the most tokens and bring the most people, but only once the assembler is rock solid. |
| D12 | 2026-12-05 | Nightly binary pre-releases on GitHub, built only when main has changed and CI is green. They are unsigned, with SHA256SUMS. | The owner asked for automatic nightly releases. Building only on change follows the rebuild rule. |
| D13 | 2026-12-05 | CI fetches the compiler with one short inline step that reads toolchain.lock and checks the SHA-256 of the archive and of the compiler. | Rune has no public Windows download, so a hosted runner cannot run tools/toolchain.rune. The step holds no value of its own. It gives way to the script when Rune can be fetched on a runner. |
| D14 | 2026-12-05 | The language syntax is mockup A, Lines (docs/mockups/syntax/a-lines.html): Odin's shape for declarations, Intel-order lines, virtual registers declared once. Grammar v0 is docs/language.md. The canonical form puts each attribute on its own line, as piece 5 does, where piece 4 had one on the signature line. | The pick gate of M1 (D10) chose A, the option that keeps the existing style, after 30 minutes without another answer. One attribute per line keeps a contract change to a one-line diff. |
