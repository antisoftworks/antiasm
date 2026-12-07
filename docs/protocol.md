# Commands

The engine (src/engine) has the typed operations; the command line calls them, and the MCP server (M5) will call the same ones. This file grows with each. Diagnostics are those of [diagnostics.md](diagnostics.md), in its text form on standard error, or with `--json` in its JSON form on standard output.

With `--json` an answer is one JSON object a line, and the last is always the summary: `{"summary":{"errors":E,"warnings":0,"shown":E,"omitted":0}}`. A wrong command line, and a failure of the tool that has no code (a program that cannot be written, a symbol that is not declared), is a line on standard error, `aasm: ...`, with exit status 2, with or without `--json`.

## build

```text
aasm build FILE [-o PATH] [--json]
```

Checks FILE, lowers it for Windows x64 and writes the program. Without `-o` it is FILE with `.exe` in place of `.aasm`, or after any other name. The source file is never written over. A program with any error is not built (semantics.md ERR-6), and nothing is written. Beyond what `aasm check` finds, a build needs an `#entry` function (E0311) and a body for the entry and for every function called, as there is no linker yet (E0905).

```text
built add.exe (1536 bytes)
```

```json
{"build":{"path":"add.exe","bytes":1536,"sha256":"d4f89396e1644605ee14e4f461441a756c9635e5969b129d08b2ffd0c6614172"}}
```

A fault of the emit stage (E0801, E09xx) has stage `emit`, and its span is the module's name.

## run

```text
aasm run FILE [--timeout MS] [--budget BYTES] [--json]
```

Builds FILE in a temporary folder and runs the program: hidden, in a job that ends whatever it started, with no error box when it crashes. It is stopped after MS milliseconds (30000). Of what it writes to standard output and standard error, the first BYTES (1024, 0 for all) are given, and the count of the rest is said.

aasm exits with the program's own exit code. A trap shows as the code Windows gives it, `0xC000001D` for a `.trap` check (docs/targets/win64.md). A program stopped at its time gives status 2. Since a program may itself exit with 1 or 2, a caller that must tell them apart uses `--json`, where only a program that ran has a `run` line:

```json
{"run":{"exit_code":5,"timed_out":false,"output":"","omitted_bytes":0}}
```

## query

```text
aasm query FILE SYMBOL [--json]
```

What a caller needs of one function or constant, named as declared or as `module.name`: not its body. `reads` and `writes` are the declared contract, or what the tool works out (semantics.md EFF-2): anything, some `ptr` parameters, memory reached through a register no caller can name (`local`), or nothing.

```text
fn-add.aasm:3:1: function add.add
signature: fn(a: u32, b: u32) -> (r: u32)
convention: c
fp: strict
reads: none (worked out)
writes: none (worked out)
instructions: 3
```

```json
{"query":{"id":"add.add","kind":"function","name":"add","span":{"file":"fn-add.aasm","start":{"line":3,"col":1,"byte":12},"end":{"line":3,"col":4,"byte":15}},"convention":"c","params":[{"name":"a","type":"u32"},{"name":"b","type":"u32"}],"results":[{"name":"r","type":"u32"}],"entry":false,"export":null,"fp":"strict","reads":{"declared":false,"any":false,"params":[],"local":false},"writes":{"declared":false,"any":false,"params":[],"local":false},"defined":true,"instructions":3,"calls":[]}}
```

A constant gives `type` and `value`, the value as a string so that 64 bits stay whole. A file with errors gives its diagnostics and no answer.
