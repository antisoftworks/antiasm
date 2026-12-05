# Syntax mockups (AA-1.1)

Three different syntaxes for the language, written out for the same set, for the owner to pick one (D10). Nothing is built on the syntax before the pick. Grammar v0 (AA-1.2) is written for the one picked.

**Picked: A · Lines** ([D14](../../DECISIONS.md)). The language is [docs/language.md](../../language.md). Its canonical form differs from the mockup in one place: piece 4 wrote `#cpu avx2` on the signature line, and `aasm fmt` puts each attribute on its own line. B and C are kept as the record of the choice.

| Page | Idea |
|---|---|
| [a-lines.html](a-lines.html) | **A · Lines** (existing style): Odin's own shape around Intel-order lines, as Odin's asm procedures read today. |
| [b-ssa.html](b-ssa.html) | **B · SSA**: every value named once, types on every operation, block parameters instead of phi. |
| [c-sexpr.html](c-sexpr.html) | **C · S-expressions**: everything a bracketed form, structured control flow, no labels in L1. |

## The set

The same six pieces in each design, in `a/`, `b/` and `c/`:

1. `1-sum.txt`: a wrapping u32 sum loop.
2. `2-layout.txt`: a struct layout and a load of one field.
3. `3-win32.txt`: imports from kernel32.dll, a read-only string, and a call with five arguments.
4. `4-l0.txt`: an L0 x64 block (AVX2) with its inputs, output, scratch and clobbers declared.
5. `5-contract.txt`: a function contract on a declaration with no body.
6. `6-diagnostic.txt`: the diagnostic the tool prints after `vpxor ymm2, ymm2, ymm2` is added to the block in 4 without adding ymm2 to its clobbers. Its line and column numbers refer to pieces 1 to 5 joined into one file with a blank line between them, after that edit.

The pages show these files as they are.

## Tokens

Counted from the provider's usage, never estimated: `rune docs/mockups/syntax/measure.rune` from the repository's root sends each text once through `claude -p` with no tools and a one-line system prompt, and takes the input the provider reports, less the same request without the text. Results are in [tokens.json](tokens.json). The script measures again only when a set, the script or the models change.

Measured on 5 December 2026 with Claude Code 2.1.337. Opus 5.5, Sonnet 5.5 and Haiku 5.5 gave the same counts:

| Piece | A · Lines | B · SSA | C · S-expr |
|---|---:|---:|---:|
| 1 · Sum loop | 129 | 164 | 118 |
| 2 · Layout | 109 | 97 | 103 |
| 3 · Win32 import and call | 253 | 245 | 253 |
| 4 · L0 block | 342 | 349 | 364 |
| 5 · Contract | 113 | 109 | 120 |
| 6 · Diagnostic | 149 | 59 | 80 |
| **Source alone (1–5)** | **946** | 964 | 958 |
| **Whole set** | 1,095 | **1,023** | 1,038 |

The source of the three is within 2%. The diagnostic's form makes most of the difference, and any of the three could print either form. Pros and cons for models and for people are on each page.
