# Diagnostics, catalogue v0

This is catalogue v0 of the diagnostics that `aasm` gives for the language of docs/language.md (grammar v0). It says how a diagnostic is shaped, as text and as JSON, how big one may be, the one rule on shortening, and every code of v0 with its message and its fix. `aasm explain CODE` prints the entry of this file for that code.

A diagnostic is written for a model first and a person second. It is short, it points at the exact bytes, and where the right edit is known it carries that edit, so a model can apply it without reading the file again.

## Contents

1. [A diagnostic](#a-diagnostic)
2. [Spans](#spans)
3. [Fixes](#fixes)
4. [The text form](#the-text-form)
5. [The JSON form](#the-json-form)
6. [The budget](#the-budget)
7. [Never shortened silently](#never-shortened-silently)
8. [Order, recovery and exit codes](#order-recovery-and-exit-codes)
9. [Codes](#codes)
10. [The catalogue](#the-catalogue)
11. [Fixtures](#fixtures)

## A diagnostic

Every diagnostic has these parts. The first six are always there.

| Part | What it is |
|---|---|
| code | `E` and four digits for an error, `W` and four digits for a warning. Stable for ever ([Codes](#codes)). |
| severity | `error` (the file is not built) or `warning` (it is built). `--deny-warnings` turns warnings into errors for the exit code only; their code and severity stay. |
| stage | Where it was found: `lex`, `parse`, `resolve`, `check`, `verify` or `emit` ([Order](#order-recovery-and-exit-codes)). |
| span | The exact bytes the diagnostic is about ([Spans](#spans)). |
| message | One line, starting in lower case, with no full stop at the end. Built from the code's template in [the catalogue](#the-catalogue) by filling its `{placeholders}`. |
| args | The values that filled the placeholders, by name. The names are part of the code's contract; the wording around them is not. |
| fix | Zero or one fix: a set of exact edits ([Fixes](#fixes)). |
| notes | Zero or more secondary spans, each with a one-line message (`first declared here`, `the clobbers are here`). |

## Spans

- A span is a file and a range of bytes in it: a start and an end, the end not included. A span of no bytes (start equal to end) marks a point, and is used for insertions.
- A position is given three ways at once: `line` and `col`, both counted from 1, and `byte`, the offset from the start of the file counted from 0.
- `col` counts bytes, not characters or display cells. A tab is one column. Outside strings and comments the source is ASCII ([language.md](language.md#lexical-grammar)), so there a byte is a character.
- The file is named as the command line or the `use` line named it, with `/` on every system.
- A span covers the smallest whole token or group the diagnostic is about: the register name, the whole memory operand with its brackets, the attribute line from `#` to its last character. Never a whole line when one token is meant.

## Fixes

A fix is a list of edits. Each edit is a span and the text that replaces those bytes:

- **insert**: the span is a point and the text is not empty,
- **delete**: the span is not empty and the text is,
- **replace**: neither is empty.

The text is exact: the bytes that go into the file, with no placeholder and nothing left to fill in. The edits of one fix never overlap, are listed in file order, and are applied together. An edit may be in another file than the diagnostic (adding `#export` to the function a `use`d module declares, E0308); the edit's span names that file.

Every fix says whether it is **certain**:

- `certain: true`: applying it keeps everything the author evidently meant and changes nothing else that a caller or a reader can see. `aasm fix` applies certain fixes by itself. Example: adding `ymm2` to the clobbers of a block that writes ymm2 (E0412).
- `certain: false`: a likely edit, exact like the other kind, but a guess or a change to a contract that someone must choose. It is shown, never applied by itself. Example: replacing an unknown name with the one name in scope that is one letter away (E0301).

A code gives a fix only where the catalogue says it does. Where more than one edit could be right and none is likely, there is no fix, and the message or a note says what the choices are.

Applying a certain fix must remove its diagnostic and must not bring a new error from the same stage. Every certain fix has a fixture that checks both.

## The text form

`aasm check`, `aasm build` and the other commands print diagnostics to standard error in this form. It is mockup A's form (docs/mockups/syntax/a/6-diagnostic.txt), picked with the syntax (D14).

```text
FILE:LINE:COL: SEVERITY CODE: MESSAGE
N | SOURCE LINE
  | MARKS
fix: EDIT
N | SOURCE LINE AFTER THE FIX
  | MARKS
note: FILE:LINE:COL: MESSAGE
```

- The first line is the header. `FILE:LINE:COL` is the span's start.
- Under it, the source line of the span, after a gutter `N | `, and a mark line with `^` under each byte of the span. A span of no bytes gets one `^` before the byte it points at. A span over several lines shows its first line, then `  | ... K lines ...`, then its last line; the marks run to the end of the first line and from the start of the last one.
- In the echoed source each tab is shown as four spaces and the marks follow that. Line and column in the header and in the edits stay in bytes.
- The gutter is as wide as the largest line number the diagnostic shows, so the `|` stand in one column.
- A fix starts `fix:` when it is certain and `maybe:` when it is not. One edit is written on that line:
  - `insert "TEXT" at LINE:COL`
  - `delete LINE:COL-LINE:COL`
  - `replace LINE:COL-LINE:COL with "TEXT"`
- An edit in another file has `FILE:` before its position. TEXT is written with the escapes of the language's strings (`\n`, `\t`, `\"`, `\\`, `\xHH`), so it is always one line.
- Under one edit comes the changed line as it reads after the fix, with `+` under the new bytes, or, for a delete, the line before it with `-` under the bytes that go.
- A fix of several edits is `fix: K edits` followed by one indented line per edit, with no echo.
- Each note is one line with no echo.
- Nothing else is printed: no colour codes when standard error is not a terminal, no blank line between diagnostics, no banner.

## The JSON form

`--json` prints one JSON object per line (JSON Lines) to standard output: one line per diagnostic, then one summary line. The engine and the MCP server (M5) give the same objects.

- UTF-8, no byte-order mark, LF after each line, no spaces outside strings.
- Keys always in this order, so the same run gives the same bytes: `code`, `severity`, `stage`, `span`, `message`, `args`, `fix`, `notes`, and `omitted` only when something was left out ([Never shortened silently](#never-shortened-silently)).
- `span` is `{"file":F,"start":POS,"end":POS}` and a position is `{"line":L,"col":C,"byte":B}`.
- `args` is an object of strings, in the order the template names them. `{}` when the template has none.
- `fix` is `null`, or `{"certain":BOOL,"edits":[{"span":SPAN,"text":T}, ...]}`.
- `notes` is a list of `{"span":SPAN,"message":M}`, `[]` when there are none.
- The summary line is `{"summary":{"errors":E,"warnings":W,"shown":S,"omitted":O}}`. It is always the last line, also when the run stopped early, so a reader knows the list is whole when `omitted` is 0.

A diagnostic in JSON, as one line (fixture `diag-E0412` below):

```json
{"code":"E0412","severity":"error","stage":"check","span":{"file":"demo.aasm","start":{"line":8,"col":9,"byte":178},"end":{"line":8,"col":13,"byte":182}},"message":"x64 block writes ymm2, which is not in its clobbers","args":{"reg":"ymm2"},"fix":{"certain":true,"edits":[{"span":{"file":"demo.aasm","start":{"line":6,"col":54,"byte":128},"end":{"line":6,"col":54,"byte":128}},"text":"ymm2, "}]},"notes":[]}
```

## The budget

Each diagnostic has a budget, so a model that reads a hundred of them pays for a hundred short ones. The budget is in bytes and lines, because those are exact and checked by `aasm test`. Tokens are measured on top by the token benchmark (M5); mockup A's diagnostic, the shape above, measured 149 tokens.

| What | Budget |
|---|---|
| A message template, before its placeholders are filled | 80 bytes |
| A placeholder's value in the text form | 64 bytes |
| An echoed source line | 100 display columns |
| Echoed lines for the span | 2, plus the `... K lines ...` line |
| A fix in the text form | 1 edit with its 2 echo lines, or up to 8 edits of one line each |
| A fix in either form | 16 edits and 512 bytes of edit text in all |
| Notes | 2 in the text form, 8 in JSON |
| A whole diagnostic in the text form | 12 lines and 1 KiB |
| A whole diagnostic in JSON | 2 KiB |

A whole run has no budget of its own on the command line: `aasm check` prints every diagnostic unless `--max N` is given. Through the engine and the MCP server a response has the protocol's budget (1 KiB by default, docs/handoff/PROTOCOL.md), filled with whole diagnostics only.

The template budget is checked against this catalogue by a test, so a message can only grow by a change to this file.

## Never shortened silently

**Rule: a diagnostic is never shortened without saying so, where it is shortened, by how much, and how to get the rest.** The code, severity, span, the message's own words, `args` in JSON, and the text of every edit are never shortened at all. What the budget may shorten, and the mark it leaves:

| Over budget | Text form | JSON |
|---|---|---|
| A placeholder's value longer than 64 bytes | its first 48 bytes, then `...(+N bytes)` | whole in `args`; the message has the same mark |
| An echoed line wider than 100 columns | a window around the span, with `...` at each end that was cut | no echo in JSON |
| More notes than the budget | `note: +N more (aasm explain CODE --at FILE:LINE:COL)` | `"omitted":{"notes":N}` |
| A fix over its budget | `fix: K edits, B bytes, not shown: aasm fix FILE --code CODE --at LINE:COL` | `"fix":{"certain":C,"edits":null}` and `"omitted":{"edits":K,"edit_bytes":B}` |
| Diagnostics after `--max N` | a last line `... N more (E errors, W warnings)` | the summary's `omitted` |
| Diagnostics past a response budget | a continuation cursor | `{"more":N,"cursor":"..."}` before the summary |

- A run or a response is cut only between whole diagnostics, never inside one. A single diagnostic bigger than a response's budget is sent whole, alone, and the response says it is over budget.
- A fix that is withheld is still exact: `aasm fix` with the given arguments applies precisely the edits that would have been shown.
- An echo is not part of the diagnostic's data. Shortening one never hides a byte that the span or a fix needs, because both are given by position.
- Every mark above has a fixture with an over-budget input. A test fails when any shortened output lacks its mark, or when a byte is missing that no mark accounts for.

## Order, recovery and exit codes

- Diagnostics are sorted by file in the order the files were read, then by the span's start byte, then by code. The same input gives the same output, byte for byte.
- Stages run in order: `lex`, `parse`, `resolve` (names, modules, imports, labels), `check` (types, operands, operations, constants, layouts, contracts, L0 blocks against the instruction tables), `verify` (facts about paths: every result written, every read after a write, memory against `#reads` and `#writes`) and `emit` (the output laid out: every fixup against the final addresses). A declaration with an error from an earlier stage is not checked by a later one, so one mistake gives one diagnostic, not a cascade.
- After a syntax error the parser skips to the next top-level declaration and reports nothing in the text it skipped. The skipped declaration is said once, as a note on the error: `note: rest of sum8 not checked`.
- An unknown name is reported at its first use in each function. Further uses in that function are counted in one note (`note: used 3 more times in sum8`), not dropped.
- Exit codes: 0 with no errors, 1 when there is at least one error (or a warning under `--deny-warnings`), 2 when the tool could not do its work (a bad command line, E09xx).

## Codes

- A code is `E` or `W` and four digits. The first two digits are the area, below. Within an area codes are given in order and never reused.
- A code is never renumbered and never given another meaning. Its message's wording may be improved; its placeholders, their names in `args`, its severity and whether it has a fix may change only by a new code. A code that is no longer given stays in the catalogue, marked retired.
- Warnings share the number space of errors: `W0416` sits in the L0 area beside `E0412`, and no `E0416` will ever exist.
- Every code the tool can give has its entry here, and every entry here is given by the tool once its stage exists. A test reads this file and checks both ways.

| Area | Codes | About |
|---|---|---|
| File and lexical | 01xx | bytes, characters, literals |
| Syntax | 02xx | the grammar of language.md |
| Names and modules | 03xx | declarations, `use`, imports, labels, `#entry` |
| L0 blocks | 04xx | x64 blocks, their clauses, the instruction tables |
| Operations | 05xx | L1 operations, operands, types, suffixes |
| Constants, data, layouts | 06xx | constant values, data, layout fields |
| Functions and contracts | 07xx | calls, results, contracts and their checks |
| Output | 08xx | executables and objects: their layout and fixups |
| Tool | 09xx | files the tool cannot read, limits, internal faults |

## The catalogue

Each row gives the code, the stage, the message template (with `{placeholders}` that become `args`), and the fix: **certain**, **maybe**, or none (`·`), with what the fix does.

### 01xx File and lexical

| Code | Stage | Message | Fix |
|---|---|---|---|
| E0101 | lex | `file is not valid UTF-8` | · |
| E0102 | lex | `file starts with a byte-order mark` | certain: delete the 3 bytes |
| E0103 | lex | `file has {count} carriage returns; lines end in LF` | certain: delete each CR (withheld past 16, see the budget) |
| E0104 | lex | `NUL byte in file` | · |
| E0105 | lex | `non-ASCII character {char} outside a string or comment` | · |
| E0106 | lex | `character {char} is not part of the language` | · |
| E0107 | lex | `decimal literal {text} has a leading zero` | · (octal or decimal is not known; the note shows both spellings) |
| E0108 | lex | `number literal {text} has a _ separator, not in v0` | certain: delete the `_` |
| E0109 | lex | `{prefix} literal has no digits` | · |
| E0110 | lex | `float literal {text} needs a digit after the point` | certain: insert `0` |
| E0111 | lex | `string is not closed before the end of the line` | · |
| E0112 | lex | `unknown escape {escape} in a string` | · |
| E0113 | lex | `control byte {hex} in a string` | certain: replace it with its `\xHH` escape |
| E0114 | lex | `space after {mark} in {kind}` | certain: delete the space |

### 02xx Syntax

| Code | Stage | Message | Fix |
|---|---|---|---|
| E0201 | parse | `expected {expected}, found {found}` | · |
| E0202 | parse | `file must start with a module line` | · |
| E0203 | parse | `use line after a declaration; use lines follow the module line` | certain: move the line up (a delete and an insert) |
| E0204 | parse | `{open} is not closed` | · (a note marks where it opened) |
| E0205 | parse | `{close} closes nothing` | · |
| E0206 | parse | `attribute {attr} is written twice` | certain when both are the same: delete the second; else · |
| E0207 | parse | `unknown attribute {attr}` | maybe: the one known attribute one letter away |
| E0208 | parse | `attribute {attr} is not allowed on {kind}` | · |
| E0209 | parse | `L0 clause {clause} is out of order or repeated; order: in, out, scratch, clobber` | certain when only the order is wrong: put the clauses in order |
| E0210 | parse | `{word} is a reserved word and cannot be a name` | · |
| E0211 | parse | `{word} is kept for a later version and is not in v0` | · |
| E0212 | parse | `call is not allowed in an L0 block in v0` | · |

### 03xx Names and modules

| Code | Stage | Message | Fix |
|---|---|---|---|
| E0301 | resolve | `unknown name {name}` | maybe: the one name in scope one edit away |
| E0302 | resolve | `{name} is declared twice in module {module}` | · (a note marks the first) |
| E0303 | resolve | `{name} in {fn} repeats a top-level name of the module` | · |
| E0304 | resolve | `label {label} is declared twice in {fn}` | · |
| E0305 | resolve | `unknown label {label}` | maybe: the one label of the function one edit away |
| E0306 | resolve | `use path {path} names no readable file` | · |
| E0307 | resolve | `use cycle: {cycle}` | · |
| E0308 | resolve | `{module}.{name} is not exported` | maybe: insert `#export` in that module |
| E0309 | resolve | `unknown calling convention {conv}; it is win64, c or vectorcall` | maybe: the one convention one edit away |
| E0310 | resolve | `#entry is on both {fn} and {other}` | · |
| E0311 | resolve | `the program has no #entry function` | · |
| E0312 | resolve | `{name} is declared twice in {fn}` | · (a note marks the first) |

### 04xx L0 blocks

| Code | Stage | Message | Fix |
|---|---|---|---|
| E0401 | check | `unknown x64 mnemonic {mnemonic}` | maybe: the one mnemonic one edit away |
| E0402 | check | `{mnemonic} has no form for operands {operands}` | · (`aasm explain E0402 --at` lists the forms) |
| E0403 | check | `{mnemonic} needs CPU feature {feature}, not in #cpu of {fn}` | maybe: add it to `#cpu` (it changes the contract) |
| E0404 | check | `x64 block reads {reg}, which is not in its in clause` | certain: insert it in `in` |
| E0405 | check | `x64 block writes {reg}, which is not in out or scratch` | · (out or scratch is the author's choice) |
| E0406 | check | `{name} in the {clause} clause is not a register of {fn}` | · |
| E0407 | check | `{name} and {other} are both pinned to {reg}` | · |
| E0408 | check | `{reg} cannot be pinned` | · |
| E0409 | check | `x64 block changes rsp, which v0 does not allow` | · |
| E0410 | check | `jump to {label}, which is outside the x64 block` | · |
| E0411 | check | `x64 block reads {reg} before anything in it sets it` | · |
| E0412 | check | `x64 block writes {reg}, which is not in its clobbers` | certain: insert it in `clobber` |
| E0413 | check | `x64 block leaves upper vector halves dirty; {hi} is not in its clobbers` | certain: insert `ymm.hi` or `zmm.hi` in `clobber` |
| E0414 | check | `x64 block changes the flags; flags is not in its clobbers` | certain: insert `flags` in `clobber` |
| E0415 | check | `memory operand has no width; write a suffix such as .u32` | · |
| W0416 | check | `clobber lists {reg}, which the block never writes` | certain: delete it from `clobber` |
| E0417 | check | `{name} is {type} and cannot sit in {reg}` | · |
| E0418 | check | `{name} is in out but the block never writes it` | · |
| W0419 | check | `{name} is in in but the block never reads it` | certain: delete it from `in` |
| E0420 | check | `{insn} reads {flag}, which {prev} leaves undefined` | · (a note marks `{prev}`; semantics.md FLAG-3) |
| E0421 | check | `{insn} needs {align}-byte alignment; {operand} is not known to have it` | · (semantics.md ALN-4) |

### 05xx Operations

| Code | Stage | Message | Fix |
|---|---|---|---|
| E0501 | check | `{op} needs one type: {a} is {ta}, {b} is {tb}` | · |
| E0502 | check | `{op} does not take {type}` | · |
| E0503 | check | `{cc} compares {kind} values, but {a} is {type}` | maybe: the condition with the same meaning for the other signedness (`jb` to `jl`) |
| E0504 | check | `{value} does not fit {type}` | · |
| E0505 | check | `the destination of {op} must be a register` | · |
| E0506 | check | `{op} needs .wrap or .trap` | · (the note says what each does) |
| E0507 | check | `{op} needs a width suffix; no register gives the memory width` | · |
| E0508 | check | `suffix {suffix} says nothing here` | certain: delete the suffix |
| E0509 | check | `suffix {suffix} disagrees with {reg}, which is {type}` | · |
| E0510 | check | `unknown operation {op}` | maybe: the one operation one edit away |
| E0511 | check | `{op} takes {expected} operands, {found} given` | · |
| E0512 | check | `memory operand has a shape v0 does not allow: {why}` | · |
| E0513 | check | `memory operand is not in the order base, index, displacement` | certain: replace it with its parts in that order |
| E0514 | check | `scale {scale} is not 1, 2, 4 or 8` | · |
| E0515 | check | `index {index} is {type}; an index is a 64-bit integer` | · |
| E0516 | check | `base {base} is {type}; a base is a ptr, a data name or a slot` | · |
| E0517 | check | `{op} needs {dest} wider than {src}` | · |
| E0518 | check | `trunc needs {dest} narrower than {src}` | · |
| E0519 | check | `bitcast needs one width: {dest} is {td}, {src} is {ts}` | · |
| E0520 | check | `lea needs a ptr destination and a register base` | · |
| E0521 | check | `{name} has no address; & takes data, a slot or a function` | · |
| E0522 | check | `{name} is a slot; use it as [{name}] or &{name}` | maybe: replace with `[{name}]` |
| E0523 | check | `{op} on {type} is not in L1 v0; use an x64 block` | · |
| E0524 | verify | `{name} is read before it is written on some path` | · (a note marks the path's start) |
| E0525 | check | `{op} needs a u8 destination, {dest} is {type}` | · |
| E0526 | check | `the first operand of {op} must be a register` | · |
| E0527 | check | `store to {name}, which is rodata` | · |
| E0528 | check | `shift count {count} is not below {width}, the width of {type}` | · (semantics.md SH-3) |
| E0529 | check | `{op} by the constant 0 always traps` | · (semantics.md DIV-5) |

### 06xx Constants, data, layouts

| Code | Stage | Message | Fix |
|---|---|---|---|
| E0601 | check | `{name} is {value}, which does not fit {type}` | · |
| E0602 | check | `{name} is not a constant and cannot be used in a constant expression` | · |
| E0603 | check | `constant cycle: {cycle}` | · |
| E0604 | check | `{name} is {type}, but {expected} is needed here` | · |
| E0605 | check | `{kind} literal where {type} is needed` | · |
| E0606 | check | `alignment {value} is not a power of two` | · |
| E0607 | check | `field {field} at {offset} is not aligned to {align}` | · |
| E0608 | check | `field {field} overlaps {other}` | · |
| E0609 | check | `field {field} ends at {end}, past the size {size}` | · |
| E0610 | check | `size {size} is not a multiple of the alignment {align}` | · |
| E0611 | check | `field {field} is before {other} but at a higher offset` | certain: move the field lines into offset order |
| E0612 | check | `layout {layout} contains itself` | · |
| E0613 | check | `element {index} is {value}, which does not fit {type}` | · |
| E0614 | check | `{name} has size 0` | · |
| E0615 | check | `{fn} takes {kind}, and {name} is not one` | · |
| E0616 | check | `layout {layout} has no field {field}` | maybe: the one field one edit away |

### 07xx Functions and contracts

| Code | Stage | Message | Fix |
|---|---|---|---|
| E0701 | verify | `result {name} is not written on every path to ret` | · (a note marks the ret) |
| E0702 | check | `{fn} takes {expected} arguments, {found} given` | · |
| E0703 | check | `argument {index} of {fn} is {type}; parameter {param} is {ptype}` | · |
| E0704 | check | `{fn} gives {expected} results, {found} destinations given` | · |
| E0705 | check | `result {index} of {fn} is {type}; destination {dest} is {dtype}` | · |
| E0706 | check | `#entry function {fn} must take no parameters and return one u32` | · |
| E0707 | verify | `the body of {fn} can reach its end without ret` | · |
| E0708 | verify | `{fn} reads {region}, outside its #reads` | · (a note marks the contract line) |
| E0709 | verify | `{fn} writes {region}, outside its #writes` | · (a note marks the contract line) |
| E0710 | check | `{callee} needs CPU feature {feature}, not in #cpu of {fn}` | maybe: add it to `#cpu` |
| E0711 | verify | `{arg} is not known to be aligned to {align}, as {callee} requires` | · |
| E0712 | verify | `{fn} changes {reg}, beyond its #clobber` | · |
| E0713 | check | `#align names {name}, which is not a ptr parameter` | · |
| E0714 | check | `region {name} is not a ptr parameter or a data name` | · |
| E0715 | check | `region bound uses {name}, which is not a parameter or a constant` | · |
| E0716 | check | `unknown CPU feature {feature}` | maybe: the one feature one edit away |
| E0717 | check | `convention {conv} cannot pass {type} on {target}` | · |
| E0718 | check | `{fn} and {other} export the same symbol {symbol}` | · |

### 08xx Output

| Code | Stage | Message | Fix |
|---|---|---|---|
| E0801 | emit | `{kind} fixup at {place} to {target} needs {value}, out of its range` | · (the span is the instruction whose operand holds the fixup; `{place}` is its field, as `.text+0xB`, `{target}` a DLL's function, as `kernel32.dll!ExitProcess`, or a place in the code, `{value}` the distance in signed hexadecimal) |

### 09xx Tool

| Code | Stage | Message | Fix |
|---|---|---|---|
| E0901 | lex | `cannot read {path}: {reason}` | · |
| E0902 | lex | `{path} is {size} bytes; v0 reads files up to 16 MiB` | · |
| E0903 | emit | `the image would be {size} bytes, past the 4 GiB a PE image can hold` | · (`{size}`: in memory, in decimal) |
| E0904 | any | `out of memory while {doing}` | · |
| E0905 | check | `{construct} is not supported by this aasm yet` | · (a construct of grammar v0 past the slice the checker holds, DECISIONS.md D19, or past what the Win64 lowering of the slice lowers: float and vector registers, a fifth parameter, a second result, a spill, D20. `aasm build` also gives it for a call to, or an `#entry` on, a function with no body, as there is no linker yet (D23). All report it at stage `check`. Each story that widens one of them takes its part away.) |
| E0999 | any | `internal error in {where}; this is a bug in aasm` | · (the tool also sends its own failure report) |

## Fixtures

Each example is a source file and the output `aasm check` must give for it, in both forms, byte for byte. They become fixtures under tests/fixtures/diagnostics/ (`<!-- fixture: NAME -->`) when the checker that gives the code exists (AA-2.x); each names its source file, its text output and its JSON output. Applying the fix of a certain one must give a file that checks with no diagnostic of that code.

<!-- fixture: diag-E0412 -->
demo.aasm, a certain fix with one insert:

```aasm
module demo

sum8 :: fn(p: ptr, n: u64) -> (s: u32)
	#cpu avx2
	[i: u64] {
	x64 [in p, n; out s; scratch i; clobber ymm0, ymm1, ymm.hi, flags] {
		vpxor ymm0, ymm0, ymm0
		vpxor ymm2, ymm2, ymm2
		xor i, i
	.loop:
		vpaddd ymm0, ymm0, [p + i*4]
		add i, 8
		cmp i, n
		jb .loop
		vextracti128 xmm1, ymm0, 1
		vpaddd xmm0, xmm0, xmm1
		vmovd s, xmm0
		vzeroupper
	}
	ret
}
```

```text
demo.aasm:8:9: error E0412: x64 block writes ymm2, which is not in its clobbers
8 |         vpxor ymm2, ymm2, ymm2
  |               ^^^^
fix: insert "ymm2, " at 6:54
6 |     x64 [in p, n; out s; scratch i; clobber ymm0, ymm1, ymm2, ymm.hi, flags] {
  |                                                         ++++++
```

```json
{"code":"E0412","severity":"error","stage":"check","span":{"file":"demo.aasm","start":{"line":8,"col":9,"byte":178},"end":{"line":8,"col":13,"byte":182}},"message":"x64 block writes ymm2, which is not in its clobbers","args":{"reg":"ymm2"},"fix":{"certain":true,"edits":[{"span":{"file":"demo.aasm","start":{"line":6,"col":54,"byte":128},"end":{"line":6,"col":54,"byte":128}},"text":"ymm2, "}]},"notes":[]}
{"summary":{"errors":1,"warnings":0,"shown":1,"omitted":0}}
```

<!-- fixture: diag-E0513 -->
order.aasm, a certain fix with one replacement (the rule 19 case of language.md):

```aasm
module order

get :: fn(p: ptr, i: u64) -> (x: u32) {
	mov x, [i*4 + p]
	ret
}
```

```text
order.aasm:4:9: error E0513: memory operand is not in the order base, index, displacement
4 |     mov x, [i*4 + p]
  |            ^^^^^^^^^
fix: replace 4:9-4:18 with "[p + i*4]"
4 |     mov x, [p + i*4]
  |            +++++++++
```

```json
{"code":"E0513","severity":"error","stage":"check","span":{"file":"order.aasm","start":{"line":4,"col":9,"byte":62},"end":{"line":4,"col":18,"byte":71}},"message":"memory operand is not in the order base, index, displacement","args":{},"fix":{"certain":true,"edits":[{"span":{"file":"order.aasm","start":{"line":4,"col":9,"byte":62},"end":{"line":4,"col":18,"byte":71}},"text":"[p + i*4]"}]},"notes":[]}
{"summary":{"errors":1,"warnings":0,"shown":1,"omitted":0}}
```

<!-- fixture: diag-E0301 -->
typo.aasm, a fix that is not certain:

```aasm
module typo

STEP :: u64 8

next :: fn(i: u64) -> (r: u64) {
	mov r, i
	add.wrap r, STPE
	ret
}
```

```text
typo.aasm:7:14: error E0301: unknown name STPE
7 |     add.wrap r, STPE
  |                 ^^^^
maybe: replace 7:14-7:18 with "STEP"
7 |     add.wrap r, STEP
  |                 ++++
```

```json
{"code":"E0301","severity":"error","stage":"resolve","span":{"file":"typo.aasm","start":{"line":7,"col":14,"byte":84},"end":{"line":7,"col":18,"byte":88}},"message":"unknown name STPE","args":{"name":"STPE"},"fix":{"certain":false,"edits":[{"span":{"file":"typo.aasm","start":{"line":7,"col":14,"byte":84},"end":{"line":7,"col":18,"byte":88}},"text":"STEP"}]},"notes":[]}
{"summary":{"errors":1,"warnings":0,"shown":1,"omitted":0}}
```

| Fixture | Shows |
|---|---|
| `diag-E0412` | an insert, a certain fix, the echo of the line after the fix, tabs shown as four spaces |
| `diag-E0513` | a replace of a whole operand, a code with no args |
| `diag-E0301` | a `maybe:` fix, the resolve stage |

The over-budget fixtures (a CR on every line for E0103's withheld fix, a 200-column line for the echo window, a long name for the value mark, three notes for the note mark, `--max 1` for the run mark) are written with the checker that gives each code, as part of the same story.
