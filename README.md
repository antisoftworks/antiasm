# AntiASM

**Assembly that large language models can write whole programs in, and that runs faster than compiled code.**

By [antisoftworks.com](https://antisoftworks.com). Early days: this repository holds the plan, and the first code is on its way.

---

## The idea

Compilers exist because writing assembly by hand is slow, error-prone and hard to keep track of. Large language models change that. They do not mind writing many lines, and they can try one version of a loop against another all day. What holds them back is the tooling. Plain assembly gives them no types, no checks and no way to see a large program without reading all of it, and every one of those lines costs tokens.

AntiASM is a toolchain for assembly as an LLM would want it:

- **Typed, portable assembly.** Each line is one machine operation, with nothing hidden. Values have types and widths, registers are named by meaning, and the tool assigns the real registers and stack frames. One source builds for Windows, Linux and macOS, on x86-64 and ARM64.
- **Exact assembly where it counts.** Inside any function you can drop down to the exact instructions of one processor for a hot loop. The tool checks that those instructions do only what their block says they do.
- **Contracts on every function.** Each function says what it takes, what it returns, what it changes and which processor features it needs. A model working on one function reads the contracts of the functions it calls, not their bodies.
- **Small conversations.** Tools to find, read and patch a single function, block or instruction by its ID. Diagnostics are short and point to the exact span. Edits are atomic and checked. Measured goal: half the tokens of editing whole files, with the same correctness.
- **Evidence, not claims.** Every program can run in a reference interpreter and natively, and the two are compared. A speed-up counts only when a reproducible benchmark shows it, with a confidence interval. A passing test is never called a proof.
- **Everything our own.** The parser, instruction encoder and decoder, executable writers, linker and debug info are all written from the published specifications, with no outside assembler, linker or library.

## Where it stands

| Milestone | What it brings |
|---|---|
| M0 | Repository, toolchain, this page |
| M1 | The language: syntax, semantics, diagnostics |
| M2 | First Windows executable built from AntiASM source |
| M3 | Branches, loops, memory, calls, stack unwinding |
| M4 | Object files, our own linker, AntiASM code called from Odin programs |
| M5 | The LLM tools, over the Model Context Protocol and the command line |
| M6 | Debug info and readable crash reports |
| M7–M8 | The optimizer and per-processor tuning, measured |
| M9 | A whole real program written in AntiASM |
| M10 | First release, Windows x64 |
| M11–M13 | Linux x64, macOS ARM64, Linux ARM64 |
| M14–M16 | Libraries: ready-made APIs for games and networking (Vulkan, SDL3, Box2D, QUIC and more), so a model reads a contract instead of a header |

Nightly builds will appear under [Releases](https://github.com/antisoftworks/antiasm/releases) as soon as there is something to run. The library plan is in [docs/VENDOR.md](docs/VENDOR.md).

The full plan is in [docs/PLAN.md](docs/PLAN.md). Why it looks the way it does is in [docs/REVIEW.md](docs/REVIEW.md), and the decisions are in [docs/DECISIONS.md](docs/DECISIONS.md). Evidence for each milestone goes into [STATUS.md](STATUS.md) as it lands.

## Building

AntiASM is written in [Odin](https://odin-lang.org). The exact compiler is pinned in `toolchain.lock`. How to fetch and check it: [docs/building.md](docs/building.md). Build instructions arrive with the first code in M0 and M2.

## Contributing

Pull requests are welcome once M2 lands. Each one gets an automatic review. Changes that add an outside dependency, change a calling convention without a boundary test, or claim a speed-up without a reproducible benchmark will be asked to add what is missing.

## Licence

Apache License 2.0. See [LICENSE](LICENSE). Programs you build with AntiASM are yours.
