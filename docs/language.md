# The AntiASM language, grammar v0

This is grammar v0 of the language, for the first slices (M2 and M3). It covers the syntax, the one canonical layout that `aasm fmt` produces, and the reserved words. What the operations mean (wraparound, extension, shifts, division, flags, memory, FP, errors) is in docs/semantics.md (AA-1.4). The diagnostics and their codes are in docs/diagnostics.md (AA-1.3). M3's delta (AA-3.1) adds the sections on control flow, memory operands, calls and clobbers, with their examples. It changes one rule of the grammar: in an L0 block a register pinned by `out` or `scratch` is declared by its binding, so `clobber` no longer lists it and listing it again is E0422 (L0 blocks, D24).

The syntax is mockup A, "Lines" (docs/mockups/syntax/a-lines.html), picked at the M1 gate (D14). Declarations take Odin's shape. Lines are in Intel order, destination first. Typed virtual registers are declared once, and an L0 target block is written with the same kind of line inside `x64 [...] { }`.

Every construct below has a short example. Each example is a whole file and later becomes a parser fixture with the name in the comment above it (`<!-- fixture: NAME -->`, under tests/fixtures/syntax/). Every example is already in canonical form, so it is also a fixture for `aasm fmt`, which must give back the same bytes.

## Contents

1. [Notation](#notation)
2. [Lexical grammar](#lexical-grammar)
3. [Files and modules](#files-and-modules)
4. [Types and typed virtual registers](#types-and-typed-virtual-registers)
5. [Constants](#constants)
6. [Data](#data)
7. [Layouts](#layouts)
8. [Imports](#imports)
9. [Functions](#functions)
10. [Contracts](#contracts)
11. [Bodies, labels and instructions](#bodies-labels-and-instructions)
12. [Operations of M2 and M3](#operations-of-m2-and-m3)
13. [Control flow](#control-flow)
14. [Memory operands](#memory-operands)
15. [Calls](#calls)
16. [Clobbers](#clobbers)
17. [Codes of M3's delta](#codes-of-m3s-delta)
18. [L0 blocks](#l0-blocks)
19. [The canonical layout](#the-canonical-layout)
20. [Reserved words](#reserved-words)
21. [Not in v0](#not-in-v0)
22. [Fixtures](#fixtures)

## Notation

The grammar is written in EBNF: `=` defines, `;` ends a rule, `|` separates choices, `[ x ]` is optional, `{ x }` repeats zero or more times, `( x )` groups, and quoted text is written as it stands. Rule names are in `lower_snake_case`. Token names are in `UPPER_CASE`.

`NL` is the end of a line. A newline is a token only where the grammar writes `NL`: at the end of a declaration, of a layout field, of an import entry and of a body line. Inside a function header (from `fn` up to `---` or `{`), inside `( )`, `[ ]` and an L0 block's clause list, a newline is whitespace. Blank lines and comments may stand between any two lines.

## Lexical grammar

A source file is UTF-8 with no byte-order mark. Lines end in LF. A CR is an error, and so is a NUL byte or invalid UTF-8. Outside strings and comments only ASCII is allowed. Everything is case-sensitive.

```ebnf
IDENT     = letter { letter | digit | "_" } ;
letter    = "A".."Z" | "a".."z" | "_" ;
digit     = "0".."9" ;
INT       = dec_int | hex_int | bin_int ;
dec_int   = "0" | "1".."9" { digit } ;
hex_int   = "0x" hex_digit { hex_digit } ;
hex_digit = digit | "A".."F" | "a".."f" ;
bin_int   = "0b" ( "0" | "1" ) { "0" | "1" } ;
FLOAT     = digit { digit } "." digit { digit } [ ( "e" | "E" ) [ "+" | "-" ] digit { digit } ] ;
STRING    = '"' { str_char | escape } '"' ;
str_char  = any UTF-8 character except '"', "\", LF and the controls U+0000..U+001F and U+007F ;
escape    = "\n" | "\t" | "\r" | "\0" | "\\" | '\"' | "\x" hex_digit hex_digit ;
ATTR      = "#" IDENT ;                       (* no space after # *)
LABEL     = "." IDENT ;                       (* no space after . *)
COMMENT   = "//" { any character except LF } ;
punct     = "::" | ":" | "," | ";" | "(" | ")" | "[" | "]" | "{" | "}"
          | "->" | "---" | "@" | "+" | "-" | "*" | "&" | "." | "=" ;
```

- A decimal integer has no leading zero, so `010` is an error, never an octal number. Integers have no `_` separators in v0.
- An integer literal has no type of its own. It takes the type of the place it is used and must fit it. For a signed type, a hexadecimal or binary literal is the bit pattern of that width (`0xFFFFFFFF` in an `i32` is -1), and a decimal literal must be in the type's range (`-1` is written with a minus).
- A float literal always has digits on both sides of the point. In v0 floats appear only in data and constants.
- Whitespace is space and tab. A comment runs to the end of its line and is kept by `aasm fmt`.
- A `.` written straight after an identifier, a `)` or a `]` joins two names (`Buf.len`, `kernel32.WriteFile`, `add.wrap`, `ymm.hi`). A `.` anywhere else starts a LABEL (`.loop`). The longest token wins: `---` before `-`, `->` before `-`, `::` before `:`.
- In the same way, a `[` written straight after an identifier opens that name's region in a contract (`a[0 : n*4]`). A `[` after whitespace, a newline or other punctuation opens a locals list, a memory operand or an array type. So in a header, `#reads b` followed by `[i: u64] {` is a whole-object region and then the locals, never the region `b[i : u64]`.

<!-- fixture: lex-literals -->
```aasm
module lex_literals

// Literals of every kind.
DEC :: u64 4096
HEX :: u32 0xFFFFFFF5
BIN :: u8 0b1010
NEG :: i32 -12
HALF :: f64 0.5
TINY :: f32 1.0e-6
HUGE :: f64 6.02e+23
greeting :: rodata "tab\there, quote \", byte \x7F, end\n"
```

## Files and modules

One file is one module. Its first line names it. `use` makes another AntiASM module's exported declarations visible as `name.decl`.

```ebnf
file       = module_decl { use_decl } { top_decl } ;
module_decl = "module" IDENT NL ;
use_decl   = "use" IDENT STRING NL ;          (* STRING: path of the .aasm file, relative to this one, with / *)
top_decl   = import_decl
           | IDENT "::" ( const_decl | data_decl | layout_decl | fn_decl ) ;
```

- Top-level names are unique within the module. A function's own names (parameters, results, locals, labels) must not repeat a top-level name of the module, so nothing is shadowed.
- A declaration is private to its module unless it carries `#export` (functions) ([Contracts](#contracts)).
- `use` paths are relative to the file that names them and are written with `/` on every system.

<!-- fixture: module-use -->
```aasm
module app
use text "lib/text.aasm"

main :: fn() -> (code: u32)
	#entry
	{
	call code, text.count_lines(nil, 0)
	ret
}
```

## Types and typed virtual registers

```ebnf
reg_type    = int_type | "f32" | "f64" | "ptr" | "v128" | "v256" | "v512" ;
int_type    = "u8" | "u16" | "u32" | "u64" | "i8" | "i16" | "i32" | "i64" ;
scalar_type = int_type | "f32" | "f64" | "ptr" ;
mem_type    = scalar_type | "[" expr "]" mem_type | IDENT ;   (* IDENT: a layout *)
```

- A virtual register holds one value of one `reg_type`. It is declared once in its function: as a parameter, as a result, or as a local in the function's `[ ]` list. Its type never changes, and the width of every line that uses it comes from that declaration.
- `ptr` is an address, 64 bits on every target of v0. `nil` is the null `ptr`.
- `[N]T` is an array of N elements of T. It appears in layouts, data and stack slots, never as a register type.
- A local declared `slot T` is not a register. It is stack memory of type T whose address is taken with `&name` and whose contents are read and written through memory operands (`[name]`, `[name + 8]`). The tool places it in the frame with T's alignment.
- No value changes type by itself. Every conversion is an operation (`movzx`, `movsx`, `trunc`, `bitcast`).

<!-- fixture: registers -->
```aasm
module registers

widths :: fn(a: u8, b: i16, c: u64, d: ptr) -> (r: u64) [x: u32, y: i64, buf: slot [64]u8, v: slot u32] {
	movzx x, a
	movsx y, b
	bitcast r, y
	add.wrap r, c
	mov.u32 [v], 0
	mov.u8 [buf + 63], 0
	ret
}
```

## Constants

```ebnf
const_decl = scalar_type expr NL ;
expr       = term { ( "+" | "-" ) term } ;
term       = unary { "*" unary } ;
unary      = [ "-" ] primary ;
primary    = INT | FLOAT | IDENT [ "." IDENT ] | "(" expr ")"
           | "len" "(" IDENT ")" | "size_of" "(" IDENT ")" | "align_of" "(" IDENT ")" ;
```

- A named constant always has a type, and it is used only where that exact type is expected.
- In a constant, `expr` may use literals, other constants, `Layout.field` (the field's byte offset), `size_of(L)` and `align_of(L)` of a layout, and `len(d)` (the size in bytes of a data declaration). These last four are untyped like literals. The value is worked out at build time with exact integer arithmetic, and a result that does not fit the type is an error.
- The same `expr` rule is used for immediates, memory operands and contract regions, where it may also name registers ([Bodies](#bodies-labels-and-instructions), [Contracts](#contracts)).

<!-- fixture: const -->
```aasm
module consts

Pair :: layout #size 16 #align 8 {
	a: u64 @0,
	b: u64 @8,
}

STD_OUTPUT_HANDLE :: u32 0xFFFFFFF5
PAGE :: u64 4096
TWO_PAGES :: u64 PAGE*2
PAIR_B :: u64 Pair.b
PAIR_BYTES :: u64 size_of(Pair)
```

## Data

```ebnf
data_decl  = ( "rodata" | "data" ) [ "#align" expr ] data_value NL ;
data_value = STRING
           | scalar_type expr
           | scalar_type "[" expr { "," expr } "]"
           | "zero" expr ;                          (* that many zero bytes *)
```

- `rodata` is read-only, `data` is writable. A string is its bytes exactly, with no terminating NUL added: write `\0` if one is wanted.
- The default alignment is the element type's own (1 for strings and `zero`). `#align` raises it to a power of two.
- A data name is an address. It is used as `&name`, as the base of a memory operand (`[table + i*4]`), and in `len(name)`.

<!-- fixture: data -->
```aasm
module datas

hello :: rodata "hello\n"
path :: rodata "C:/temp/x.txt\0"
primes :: rodata u32 [2, 3, 5, 7, 11]
ratio :: rodata f64 0.25
counter :: data u64 0
scratch :: data #align 64 zero 4096
```

## Layouts

```ebnf
layout_decl = "layout" "#size" expr "#align" expr "{" NL { field } "}" NL ;
field       = IDENT ":" mem_type "@" expr "," NL ;
```

- Size, alignment and every field's offset are written out. Nothing is padded or reordered by the tool.
- Fields are written in increasing offset order. Each field must sit at an offset that is a multiple of its type's alignment, must not overlap another field, and must end within the size. The size is a multiple of the alignment. Each of these is a diagnostic, never a silent fix.
- A layout's name is a type for fields, slots and arrays. `Layout.field` is the field's offset in bytes, an untyped constant. `size_of` and `align_of` give the size and the alignment.

<!-- fixture: layout -->
```aasm
module layouts

Buf :: layout #size 32 #align 8 {
	data: ptr @0,
	len: u64 @8,
	cap: u64 @16,
	flags: u32 @24,
}

Pair :: layout #size 72 #align 8 {
	name: [8]u8 @0,
	first: Buf @8,
	second: Buf @40,
}

buf_len :: fn(b: ptr) -> (n: u64) {
	mov n, [b + Buf.len]
	ret
}
```

## Imports

```ebnf
import_decl = "import" IDENT STRING "{" NL { import_fn } "}" NL ;    (* STRING: the library, as the OS names it *)
import_fn   = IDENT "::" "fn" STRING params [ "->" reg_type ] NL ;   (* STRING: the calling convention *)
```

- An import names a library of the operating system and the functions taken from it. On Windows the library is a DLL. The functions are called as `library.Function`.
- The calling convention is always written: `"win64"`, `"c"` (the target's C convention, which is win64 on Windows) or `"vectorcall"`.
- Parameter names are required, because they are the documentation a model reads. An imported function returns at most one value, written as a bare type.

<!-- fixture: import -->
```aasm
module hello

import kernel32 "kernel32.dll" {
	GetStdHandle :: fn "win64" (which: u32) -> ptr
	WriteFile :: fn "win64" (file: ptr, buf: ptr, len: u32, written: ptr, overlapped: ptr) -> u32
	ExitProcess :: fn "win64" (code: u32)
}

STD_OUTPUT_HANDLE :: u32 0xFFFFFFF5
hello :: rodata "hello\n"

say_hello :: fn() -> (ok: u32) [h: ptr, written: slot u32] {
	call h, kernel32.GetStdHandle(STD_OUTPUT_HANDLE)
	call ok, kernel32.WriteFile(h, &hello, len(hello), &written, nil)
	ret
}
```

## Functions

```ebnf
fn_decl  = "fn" [ STRING ] params [ "->" results ] { attribute } fn_rest ;
fn_rest  = "---" NL                                  (* no body here: defined in another object *)
         | [ locals ] "{" NL body "}" NL ;
params   = "(" [ param { "," param } ] ")" ;
results  = "(" param { "," param } ")" ;
param    = IDENT ":" reg_type ;
locals   = "[" local { "," local } "]" ;
local    = IDENT ":" ( reg_type | "slot" mem_type ) ;
```

- Parameters, results and locals are the function's virtual registers. Results are named registers: `ret` returns the values they hold, and each one must be written on every path to every `ret`.
- The optional STRING is the calling convention. Without it, a function uses the target's C convention (`"c"`), so it can be called from Odin through `foreign import`. `"vectorcall"` may be written. `aasm fmt` removes a written `"c"`, because it is the default.
- A function with `---` has no body in this file. Its contract is what callers and the checker rely on ([Contracts](#contracts)).

<!-- fixture: fn-add -->
```aasm
module add

add :: fn(a: u32, b: u32) -> (r: u32) {
	mov r, a
	add.wrap r, b
	ret
}

main :: fn() -> (code: u32)
	#entry
	{
	call code, add(2, 3)
	ret
}
```

This is the program of milestone M2: `aasm build add.aasm` gives an executable whose exit code is 5.

<!-- fixture: fn-results -->
```aasm
module divmod

divmod :: fn(a: u64, b: u64) -> (q: u64, r: u64) {
	mov q, a
	div q, b
	mov r, a
	rem r, b
	ret
}

use_both :: fn(x: u64) -> (s: u64) [q: u64, r: u64] {
	call (q, r), divmod(x, 10)
	mov s, q
	add.wrap s, r
	ret
}
```

## Contracts

The contract is the function's attributes. A model reads the contract, not the body, when it works on a caller.

```ebnf
attribute  = "#entry"
           | "#export" [ STRING ]                       (* STRING: the linker symbol; default the function's name *)
           | "#reads" regions
           | "#writes" regions
           | "#align" align_item { "," align_item }
           | "#cpu" IDENT { "," IDENT }
           | "#fp" ( "strict" | "reassociate" )
           | "#clobber" clobber { "," clobber } ;
regions    = "none" | "any" | region { "," region } ;
region     = IDENT [ "[" expr ":" expr "]" ] ;          (* "[" straight after the name, see Lexical grammar *)
align_item = IDENT expr ;                                (* a ptr parameter and a power of two *)
clobber    = phys_reg | "flags" | IDENT "." IDENT ;      (* ymm.hi, zmm.hi, win64.volatile, sysv.volatile *)
```

| Attribute | Says | When left out |
|---|---|---|
| `#entry` | The program starts here. The function takes no parameters and returns one `u32`, the exit code. One per program. | Not an entry. |
| `#export` | Visible to modules that `use` this one, and a linker symbol for Odin and other objects. | Private to the module. |
| `#reads`, `#writes` | The memory the function may read or write. Region bounds may name parameters, and are read at entry. | With a body: worked out by the tool, and a caller sees what it found. With `---`: `any`. |
| `#align` | The alignment a pointer parameter has at entry. The caller must meet it. | Alignment 1. |
| `#cpu` | The CPU features the body may use (`avx2`, `fma`, `bmi2`, `popcnt`, `lzcnt`, `sse4_1`, `sse4_2`, `avx512f`, ...). A caller without them is rejected. | The target's baseline only (SSE2 on x64). |
| `#fp` | Whether FP operations may be reordered. | `strict`: in the order written. |
| `#clobber` | Physical registers and state a call may change. | The calling convention's volatile set. A body that changes more is rejected. |

A region names a `ptr` parameter or a data declaration. `a[x : y]` is the bytes from offset x up to, not including, offset y. A data name without a range is the whole declaration. A parameter without a range is any memory reached through it, of unknown extent.

Each attribute appears at most once. The checker holds the body to its contract and every caller to the callee's contract.

<!-- fixture: contract -->
```aasm
module kernels

dot_f32 :: fn(a: ptr, b: ptr, n: u64) -> (d: f32)
	#export
	#reads a[0 : n*4], b[0 : n*4]
	#writes none
	#align a 32, b 32
	#cpu avx2, fma
	#fp reassociate
	#clobber win64.volatile
	---

fill :: fn(p: ptr, n: u64, v: u8) ---

table :: rodata u8 [1, 2, 4, 8]

first_scaled :: fn(src: ptr) -> (r: u64)
	#reads src, table
	#writes none
	[x: u8] {
	mov x, [src]
	movzx.u8 r, [table + 2]
	ret
}
```

## Bodies, labels and instructions

```ebnf
body      = { label_line | instr NL | l0_block } ;
label_line = LABEL ":" NL ;
instr     = call | IDENT { "." IDENT } [ operand { "," operand } ] ;   (* mnemonic with its suffixes *)
call      = "call" [ dests "," ] callee "(" [ operand { "," operand } ] ")" ;
dests     = IDENT | "(" IDENT { "," IDENT } ")" ;
callee    = IDENT [ "." IDENT ] ;                     (* a function, module.function or library.Function *)
operand   = expr | mem | "&" IDENT | "nil" | LABEL ;
mem       = "[" expr "]" ;
```

- One line is one operation, in Intel order: the destination first, and it is also the first source. `add.wrap s, x` is s = s + x, wrapping.
- A suffix after the mnemonic says the policy (`.wrap`, `.trap`) or the width of memory when no register operand gives it (`mov.u32 [p], 0`, `movzx.u8 x, [p]`). Suffixes are never optional where they say something and never allowed where they don't.
- A memory operand is `[base + index*scale + disp]`. The base is a `ptr` register, a data name or a slot. The index is a 64-bit integer register, the scale is 1, 2, 4 or 8 and written only when it isn't 1, and the displacement is a constant `expr` (literals, constants, `Layout.field`). Each part is optional, but there is a base or a displacement. The checker rejects any other shape.
- An immediate operand is a constant `expr` and takes the type of the other operand.
- `&name` is the address of a data declaration, a slot or a function, as a `ptr`.
- Labels are local to their function. A label line stands one indentation level left of the lines it labels.
- `call` arguments match the callee's parameters in number and type exactly. Results go to `dests` in order. A call with no results has no `dests`.

<!-- fixture: sum-loop -->
```aasm
module sum

sum_u32 :: fn(p: ptr, n: u64) -> (s: u32) [i: u64, x: u32] {
	mov s, 0
	mov i, 0
	jae i, n, .done
.loop:
	mov x, [p + i*4]
	add.wrap s, x
	add.wrap i, 1
	jb i, n, .loop
.done:
	ret
}
```

<!-- fixture: memory -->
```aasm
module memory

Buf :: layout #size 32 #align 8 {
	data: ptr @0,
	len: u64 @8,
	cap: u64 @16,
	flags: u32 @24,
}

table :: rodata u16 [10, 20, 30, 40]
total :: data u64 0

push_byte :: fn(b: ptr, v: u8) -> (ok: u8) [d: ptr, n: u64, c: u64, w: u64] {
	mov n, [b + Buf.len]
	mov c, [b + Buf.cap]
	setb ok, n, c
	jz ok, .full
	mov d, [b + Buf.data]
	mov [d + n], v
	add.wrap n, 1
	mov [b + Buf.len], n
	mov.u32 [b + Buf.flags], 0
	movzx.u16 w, [table + 6]
	lea d, [d + n*2 - 1]
	mov [total], w
.full:
	ret
}
```

## Operations of M2 and M3

These are all the L1 operations of v0. `d` is the destination register, `s` a source register or immediate, `m` a memory operand. Unless the table says otherwise, all register operands have the same type. What each one does at the edges (overflow, shift counts, division by zero) is defined in docs/semantics.md; no operation has undefined behaviour.

| Operation | Form | Types | Slice | Example |
|---|---|---|---|---|
| copy | `mov d, s` | any register type; `s` of the same type | M2 | `mov r, a` |
| add | `add.wrap d, s` / `add.trap d, s` | integers | M2 | `add.wrap s, x` |
| subtract | `sub.wrap d, s` / `sub.trap d, s` | integers | M2 | `sub.wrap n, 1` |
| return | `ret` | | M2 | `ret` |
| call | `call [dests,] f(args)` | as the callee's signature | M2 (AntiASM functions), M3 (imports) | `call code, add(2, 3)` |
| multiply | `mul.wrap d, s` / `mul.trap d, s` | integers | M3 | `mul.wrap x, 3` |
| divide, remainder | `div d, s`, `rem d, s` | integers; signed by the type | M3 | `div q, b` |
| negate | `neg.wrap d` / `neg.trap d` | signed integers | M3 | `neg.wrap y` |
| bitwise | `and d, s`, `or d, s`, `xor d, s`, `not d` | integers | M3 | `xor h, k` |
| shift | `shl d, s`, `shr d, s` (logical), `sar d, s` (arithmetic) | integers; `s` any integer type | M3 | `shr x, 3` |
| rotate | `rol d, s`, `ror d, s` | integers; `s` any integer type | M3 | `rol h, 5` |
| zero-extend | `movzx d, s` / `movzx.T d, m` | `d` wider than `s` (or `T`) | M3 | `movzx x, a` |
| sign-extend | `movsx d, s` / `movsx.T d, m` | `d` wider than `s` (or `T`) | M3 | `movsx y, b` |
| truncate | `trunc d, s` | `d` narrower integer | M3 | `trunc c, w` |
| reinterpret | `bitcast d, s` | same width: integers, `ptr`, `f32`/`u32`, `f64`/`u64` | M3 | `bitcast r, y` |
| load | `mov d, m` | the width is `d`'s, so no suffix | M3 | `mov x, [p + i*4]` |
| store | `mov m, s` / `mov.T m, imm` | the width is `s`'s, or `T` for an immediate | M3 | `mov [d + n], v` |
| address | `lea d, m` | `d` is `ptr`; `m` has a register base | M3 | `lea d, [d + n*2 - 1]` |
| jump | `jmp .l` | | M3 | `jmp .loop` |
| compare and branch | `jCC a, b, .l` | integers or `ptr`; `a` a register | M3 | `jb i, n, .loop` |
| test and branch | `jz a, .l`, `jnz a, .l` | integers or `ptr` | M3 | `jz ok, .full` |
| compare and set | `setCC d, a, b` | `d` is `u8` (0 or 1); `a`, `b` as for `jCC` | M3 | `setb ok, n, c` |
| trap | `trap` | | M3 | `trap` |

Conditions `CC`, as on x64, so the signedness is in the name and checked against the operands' type:

| CC | Means | Operands |
|---|---|---|
| `e`, `ne` | equal, not equal | any integer or `ptr` |
| `b`, `be`, `a`, `ae` | below, below or equal, above, above or equal | unsigned integers or `ptr` |
| `l`, `le`, `g`, `ge` | less, less or equal, greater, greater or equal | signed integers |

L1 has no flags. A compare is always joined to its branch or its set.

<!-- fixture: ops-m3 -->
```aasm
module ops

hash :: fn(p: ptr, n: u64) -> (h: u32) [i: u64, k: u32] {
	mov h, 2166136261
	mov i, 0
	jz n, .done
.loop:
	movzx.u8 k, [p + i]
	xor h, k
	mul.wrap h, 16777619
	rol h, 5
	add.wrap i, 1
	jne i, n, .loop
.done:
	jnz h, .ok
	trap
.ok:
	ret
}

// Every L1 operation of v0 once, except call (fn-add, import).
every_op :: fn(a: i64, b: i64, p: ptr) -> (r: i64) [u: u64, w: u32, c: u8, q: ptr] {
	mov r, a
	add.wrap r, b
	add.trap r, 1
	sub.wrap r, b
	sub.trap r, 1
	mul.wrap r, 3
	mul.trap r, b
	div r, 7
	rem r, 5
	neg.wrap r
	neg.trap r
	and r, 0xFF
	or r, b
	xor r, a
	not r
	shl r, 2
	sar r, 1
	bitcast u, r
	shr u, 3
	rol u, 7
	ror u, 7
	trunc w, u
	movzx u, w
	movsx r, w
	trunc c, w
	mov [p], c
	movsx.i8 r, [p]
	lea q, [p + 8]
	mov.u32 [q], 0
	sete c, a, b
	jne a, b, .ne
	jmp .after
.ne:
	jl a, b, .after
	jle a, b, .after
	jg a, b, .after
	jge a, b, .after
	jb u, 10, .after
	jbe u, 10, .after
	ja u, 10, .after
	jae u, 10, .after
	je a, b, .after
	jz c, .after
	jnz c, .after
	trap
.after:
	ret
}

clamp :: fn(x: i64, lo: i64, hi: i64) -> (r: i64) {
	mov r, x
	jge r, lo, .not_low
	mov r, lo
.not_low:
	jle r, hi, .end
	mov r, hi
.end:
	ret
}
```

## Control flow

M3's delta (AA-3.1). A body runs its lines in order. Only `jmp`, the conditional jumps, `ret` and `trap` change that, and there is nothing else: no loop statement, no `if`, no jump through a register. What a path, a join and a loop mean is docs/semantics.md, CF-1 to CF-8.

- `jmp .l` always goes to `.l`. `jCC a, b, .l`, `jz a, .l` and `jnz a, .l` go to `.l` when the condition holds and on to the next line when it does not. `ret`, `trap` and `jmp` never go on to the next line.
- Every path from the first line ends in a `ret` or a `trap`. A body that can reach its closing `}` is rejected (E0707), and so is a jump to a label that stands just before it.
- A label names the next line that is an operation. Several labels in a row name the same line. A label is a target only of the jumps in its own function, or its own L0 block: a jump from L1 to a label inside a block is E0305, and one from a block to a label outside it is E0410. A jump's last operand is a label, never a register (E0604).
- A loop is a jump back to an earlier label. The usual shapes are a test before the loop and one at its bottom (`sum-loop`, `triangle`), or a test at the top and a `jmp` back (`find_byte`, `copy_down`). The tool never assumes a loop ends (semantics.md CF-5).
- In `jCC a, b, .l` and `setCC d, a, b`, `a` is a register (E0526). `b` is a register of `a`'s type, an immediate that fits that type (E0504), or `nil` when `a` is a `ptr`. An integer literal is never compared with a `ptr` (E0605). `jz a` is `je a, 0`, and for a `ptr` `je a, nil`. `setCC`'s destination may be one of its own operands: both are read before it is written.
- A line that no path reaches is checked like any other line (names, types, operands), but the path rules do not look at it, and it is not built (CF-6).

<!-- fixture: branches -->
```aasm
module branches

// The index of the first byte of p[0 : n] equal to c, or n when there is none.
find_byte :: fn(p: ptr, n: u64, c: u8) -> (at: u64)
	#reads p[0 : n]
	#writes none
	[x: u8] {
	mov at, n
	je p, nil, .done
	mov at, 0
.loop:
	jae at, n, .done
	mov x, [p + at]
	je x, c, .done
	add.wrap at, 1
	jmp .loop
.done:
	ret
}

// -1, 0 or 1 by the sign of a, with each condition against an immediate.
sign :: fn(a: i32) -> (s: i32) {
	mov s, 0
	je a, 0, .done
	mov s, 1
	jg a, 0, .done
	mov s, -1
.done:
	ret
}

// 1 when lo <= x < hi as unsigned numbers, else 0.
in_range :: fn(x: u64, lo: u64, hi: u64) -> (r: u8) [above: u8, below: u8] {
	setae above, x, lo
	setb below, x, hi
	mov r, above
	and r, below
	ret
}

// The end of a run: a trap ends a path as ret does.
checked_index :: fn(i: u64, n: u64) -> (r: u64) {
	jb i, n, .ok
	trap
.ok:
	mov r, i
	ret
}
```

<!-- fixture: loops -->
```aasm
module loops

// 1 + 2 + ... + n, counting down; 0 for n = 0. Traps on overflow.
triangle :: fn(n: u64) -> (s: u64) [i: u64] {
	mov s, 0
	mov i, n
	jz i, .done
.loop:
	add.trap s, i
	sub.wrap i, 1
	jnz i, .loop
.done:
	ret
}

// The set bits of the bytes p[0 : n], in two loops, one inside the other.
popcount_bytes :: fn(p: ptr, n: u64) -> (c: u64)
	#reads p[0 : n]
	#writes none
	[i: u64, b: u8, t: u8, w: u64] {
	mov c, 0
	mov i, 0
	jae i, n, .done
.bytes:
	mov b, [p + i]
.bits:
	jz b, .next
	mov t, b
	and t, 1
	movzx w, t
	add.wrap c, w
	shr b, 1
	jmp .bits
.next:
	add.wrap i, 1
	jb i, n, .bytes
.done:
	ret
}

// Copies n bytes from src to dst, last byte first, so an overlap with dst
// above src is copied right.
copy_down :: fn(dst: ptr, src: ptr, n: u64)
	#reads src[0 : n]
	#writes dst[0 : n]
	[i: u64, b: u8] {
	mov i, n
.loop:
	jz i, .done
	sub.wrap i, 1
	mov b, [src + i]
	mov [dst + i], b
	jmp .loop
.done:
	ret
}
```

## Memory operands

M3's delta (AA-3.1). The grammar of a memory operand is in [Bodies](#bodies-labels-and-instructions). This section says every shape it may take, where it may stand and how wide its access is. What an access does is docs/semantics.md, MEM-1 to MEM-14.

| Shape | Example | Base |
|---|---|---|
| base | `[p]` | a `ptr` register, a data name or a slot |
| base and displacement | `[p + 4]`, `[p - 4]`, `[b + Buf.len]` | as above |
| base and index | `[p + i]` | as above |
| base, scaled index | `[p + i*4]` | as above |
| base, scaled index and displacement | `[p + j*4 + Item.value]`, `[table + i*4]` | as above |
| displacement alone | `[0x7FFE0000]` | none: an absolute address, from -2^31 to 2^31-1 |

- The parts stand in the order base, index, displacement (E0513). The base is a `ptr` register, a data name or a slot (E0516). The index is a `u64` or `i64` register, read as its 64 bits (E0515). The scale is 1, 2, 4 or 8, written after the index (`i*4`) and left out when it is 1 (E0514). The displacement is a constant `expr` of literals, constants, `Layout.field`, `size_of`, `align_of` and `len`, joined by `+`, `-` and `*` (`[table + LAST*4]`). A product tells its kind by its names: one with a register in it is the index and its scale, one of constants only is part of the displacement. The displacement is worked out exactly and must lie from -2^31 to 2^31-1 (E0512). Any other shape, such as two indexes, an index subtracted, or a register multiplied by a register, is E0512.
- A line is one access, not always one instruction. On Win64 a data name is reached relative to RIP, and that form takes no index, so a data base with an index (`[table + i*4]`) is built as a `lea` of the data's address into a register the tool picks, then the access through it. The image is placed anywhere in the address space (high-entropy ASLR), so a 32-bit absolute address of data is never used. docs/targets/win64.md writes the sequence down with AA-3.3.
- In L1, memory operands stand in four operations only: `mov` (a load, or a store, never both: no line copies memory to memory), the source of `movzx.T` and `movsx.T`, and the source of `lea`. Anywhere else, an arithmetic source, a compare, a call argument, is rejected (E0530): load the value into a register first. L0 blocks are not held to this: an x64 line takes any memory operand its form allows, as `vpaddd ymm0, ymm0, [p + i*4]` and `add.u32 [p], 1` do.
- A load is as wide as its destination's type. A store is as wide as its source: a register's type, 8 bytes for `nil` and `&name`, or the suffix for an immediate (`mov.u32 [p], 0`, E0507 when it is missing). A suffix where a register, `nil` or `&name` gives the width is E0508.
- `lea d, m` computes the address of `m` and touches no memory. `d` is a `ptr` and the base of `m` a `ptr` register (E0520). The address of data or a slot is `&name`, and a place inside one is `&name` in a register and then `lea`.
- A slot is used only in a memory operand or as `&name` (E0522). A store to `rodata` named in the operand is E0527.

<!-- fixture: addressing -->
```aasm
module addressing

Item :: layout #size 16 #align 8 {
	key: u64 @0,
	value: u32 @8,
	tag: u8 @12,
}

table :: rodata u32 [1, 2, 4, 8, 16]
counts :: data u64 [0, 0, 0, 0]
LAST :: u64 4

// Every shape of a memory operand once, as a load, a store or an address.
shapes :: fn(p: ptr, i: u64, j: i64) -> (r: u64) [q: ptr, x: u32, y: u64, b: u8, items: slot [4]Item] {
	mov x, [p]
	mov x, [0x7FFE0000]
	mov x, [p + 4]
	mov x, [p - 4]
	mov x, [p + i]
	mov x, [p + i*4]
	mov x, [p + j*4 + Item.value]
	mov x, [table + i*4]
	mov x, [table + LAST*4]
	mov [items + Item.value], x
	mov.u64 [items + Item.key], 0
	mov.u8 [items + i*8 + Item.tag], 7
	mov y, [counts + i*8]
	add.wrap y, 1
	mov [counts + i*8], y
	lea q, [p + i*8 + 16]
	mov [q], p
	mov [q + 8], nil
	mov q, &items
	movzx.u8 r, [q + Item.tag]
	movsx.i8 y, [p + j]
	add.wrap r, y
	mov b, [items + 12]
	movzx y, b
	add.wrap r, y
	ret
}
```

## Calls

M3's delta (AA-3.1). A call is one line: `call [dests,] f(args)`. What it does, step by step, is docs/semantics.md, CALL-1 to CALL-9.

- The callee is a function of this module, `module.function` of a module that is `use`d (E0308 if it is not exported), or `library.Function` of an import. Calls may be recursive, directly or through other functions.
- Each argument is a register, an immediate, a constant, `&name` or `nil`, never a memory operand (E0530). Arguments match the parameters in number (E0702) and type (E0703). An immediate takes its parameter's type and must fit it (E0504). One register may be passed several times.
- The destinations match the results in number (E0704) and type (E0705). A result cannot be dropped: each one goes to a register. The destinations are different registers (E0719). A destination may also be an argument, as in `call n, next(n)`: the arguments are read before the call and the results written after it.
- Every register of the caller that is not a destination keeps its value across the call (semantics.md EFF-5).
- The language puts no limit on how many parameters a function has. The convention decides where each one goes: on Win64 the first four in registers and the rest on the stack.
- The callee's contract is checked at the call: `#cpu` (E0710), `#align` (E0711) and the memory it reads and writes (E0708, E0709, semantics.md EFF-1 to EFF-4).

<!-- fixture: calls -->
```aasm
module calls

import kernel32 "kernel32.dll" {
	CreateFileA :: fn "win64" (name: ptr, access: u32, share: u32, security: ptr, disposition: u32, flags: u32, template_file: ptr) -> ptr
	CloseHandle :: fn "win64" (handle: ptr) -> u32
}

GENERIC_READ :: u32 0x80000000
OPEN_EXISTING :: u32 3
path :: rodata "C:/temp/x.txt\0"

// Recursion: each call has its own registers and slots.
gcd :: fn(a: u64, b: u64) -> (g: u64) [r: u64] {
	mov g, a
	jz b, .done
	mov r, a
	rem r, b
	call g, gcd(b, r)
.done:
	ret
}

// Two functions that call each other.
is_even :: fn(n: u64) -> (e: u8) [m: u64] {
	mov e, 1
	jz n, .done
	mov m, n
	sub.wrap m, 1
	call e, is_odd(m)
.done:
	ret
}

is_odd :: fn(n: u64) -> (o: u8) [m: u64] {
	mov o, 0
	jz n, .done
	mov m, n
	sub.wrap m, 1
	call o, is_even(m)
.done:
	ret
}

// Six parameters: the last two are passed on the stack on Win64.
mix :: fn(a: u64, b: u64, c: u64, d: u64, e: u64, f: u64) -> (r: u64) {
	mov r, a
	add.wrap r, b
	xor r, c
	add.wrap r, d
	xor r, e
	add.wrap r, f
	ret
}

// Arguments as registers, immediates, constants, addresses and nil; a
// destination that is also an argument; a call with no destination.
callers :: fn(x: u64) -> (y: u64, ok: u32) [h: ptr, kept: u64, cell: slot u64] {
	mov kept, x
	call y, mix(x, 1, 2, 3, 4, x)
	call y, mix(y, y, y, y, y, kept)
	mov [cell], y
	call bump(&cell)
	mov y, [cell]
	call h, kernel32.CreateFileA(&path, GENERIC_READ, 0, nil, OPEN_EXISTING, 0, nil)
	call ok, kernel32.CloseHandle(h)
	ret
}

bump :: fn(p: ptr)
	#reads p[0 : 8]
	#writes p[0 : 8]
	[v: u64] {
	mov v, [p]
	add.wrap v, 1
	mov [p], v
	ret
}
```

## Clobbers

M3's delta (AA-3.1). `#clobber` on a function says which physical state a call to it may change: registers, `flags`, and `ymm.hi` or `zmm.hi` for the upper halves of the vector registers. In L1 it changes speed, never meaning: every virtual register keeps its value across every call, whatever the callee clobbers (semantics.md EFF-5). The rules are docs/semantics.md, CLOB-1 to CLOB-5.

- Without `#clobber`, a function clobbers its convention's volatile set, which is `win64.volatile` for `"c"`, `"win64"` and `"vectorcall"` on Windows (semantics.md CLOB-1). An import always clobbers its convention's whole set.
- A `#clobber` lists only members of that set, one by one or as `win64.volatile`. A register the convention keeps for the caller (`rbx`, `rsi`, `rdi`, `rbp`, `r12` to `r15`, `xmm6` to `xmm15`) is rejected (E0720), so a function never breaks its convention for a caller outside AntiASM.
- A narrower `#clobber` is a promise AntiASM callers use: they may keep values in the registers it leaves out across the call, with no save.
- For a function with a body, the tool counts what the body changes by name: the registers its results come back in, `flags` (every body changes them), what each of its L0 blocks writes, pins or lists in `clobber`, the argument registers of each call it makes (the convention fixes them), and the clobbers of each function it calls. One of these that is volatile and outside its `#clobber` is rejected (E0712). One that the convention keeps (an L0 block that writes `rbx`) is saved in the prologue and restored before each `ret`, as the convention asks of every function. The registers the tool picks for its own values are its business: it restores before `ret` any it uses outside `#clobber`.
- A function with `---` is held to nothing here: the tool relies on its `#clobber` as written, and the object that defines it must keep it.

<!-- fixture: clobbers -->
```aasm
module clobbers

// A contract narrower than the convention: a caller may keep its values in
// every volatile register but rax, rdx and the flags across a call to it.
low_bits :: fn(x: u64, n: u8) -> (r: u64)
	#clobber rax, rdx, flags
	[c: u64] {
	movzx c, n
	mov r, x
	and r, c
	ret
}

// Its own contract holds what low_bits names, rcx and rdx that its calls
// pass arguments in, and r8 for its own values, so s may stay in a
// register across the second call.
twice :: fn(a: u64, b: u64) -> (r: u64)
	#clobber rax, rcx, rdx, r8, flags
	[s: u64, t: u64] {
	call s, low_bits(a, 15)
	call t, low_bits(b, 15)
	mov r, s
	add.wrap r, t
	ret
}

// The high 64 bits of x * k. The block pins its outputs to rax and rdx, so
// the function changes both, and its #clobber holds them.
mul_high :: fn(x: u64, k: u64) -> (h: u64)
	#clobber rax, rdx, flags
	[lo: u64] {
	x64 [in x, k; out lo = rax, h = rdx; clobber flags] {
		mov rax, x
		mul k
	}
	ret
}

// Declared here, defined in another object: the tool relies on its #clobber.
fast_hash :: fn(p: ptr, n: u64) -> (h: u64)
	#reads p[0 : n]
	#writes none
	#clobber rax, rcx, rdx, r8, xmm0, xmm1, flags
	---
```

## Codes of M3's delta

The delta needs four codes the catalogue does not have yet. Their numbers are taken here, so the stories that bring them cannot collide. Each story adds its code to docs/diagnostics.md and src/syntax/diagnostic.odin with the cases of tests/fixtures/diagnostics/CODE/, as every code has them.

| Code | Stage | Message | Fix | Story |
|---|---|---|---|---|
| E0422 | check | `{reg} is pinned to {name}; clobber does not list it again` | certain: delete it from `clobber` | AA-8.7 |
| E0530 | check | `{op} takes no memory operand here; load it into a register first` | · | AA-3.3 |
| E0719 | check | `destination {dest} is given twice in the call to {fn}` | · | AA-3.4 |
| E0720 | check | `#clobber of {fn} names {reg}, which {conv} keeps for the caller` | maybe: delete it from `#clobber` | AA-3.4 |

## L0 blocks

An L0 block holds exact instructions for one target inside an L1 function. In v0 the target is x64.

```ebnf
l0_block  = "x64" "[" l0_clause { ";" l0_clause } "]" "{" NL { l0_line } "}" NL ;
l0_clause = ( "in" | "out" | "scratch" ) l0_bind { "," l0_bind }
          | "clobber" clobber { "," clobber } ;
l0_bind   = IDENT [ "=" phys_reg ] ;
l0_line   = label_line | instr NL ;      (* no call in v0 *)
phys_reg  = the x64 register names of Reserved words ;
```

- `in` lists the function's virtual registers the block reads, `out` those it writes, and `scratch` locals it uses as temporaries. The tool gives each one a physical register. `name = reg` pins it to one (`n = rcx` for a shift count in `cl`).
- `clobber` lists every other physical register the block writes, by name or as an instruction's implicit operand, `flags` if it changes them, and `ymm.hi` or `zmm.hi` if it leaves the upper halves of the vector registers dirty. The tool checks the block's instructions against its own instruction tables, and a write to something not declared is an error (piece 6 of the mockups shows E0412).
- A register pinned by `out` or `scratch` is declared by its binding. The block may write it by name (`mov rax, x`) or through an implicit operand (`mul` writes `rax` and `rdx`) with no entry in `clobber`, and `clobber` does not list it again (E0422). A register pinned by `in` holds that input: writing it by name writes the input, as writing the name would.
- Each binding has a register of its own for the whole block. The tool never gives an unpinned binding a register that another binding is pinned to or that `clobber` lists, so in `mul_high` (the fixture `clobbers`) `k` never sits in `rax` or `rdx`, and `mov rax, x` cannot overwrite it before `mul k` reads it. Two bindings pinned to one register are rejected (E0407).
- A pinned register counts as changed by the function, whatever its clause: the tool moves an input into it, or the block writes it (semantics.md CLOB-3).
- Each clause appears at most once, in the order `in`, `out`, `scratch`, `clobber`. Empty clauses are left out.
- Inside the block, operands are x64 registers, the block's virtual registers, immediates, memory operands and the block's own labels. Labels are local to the block and must not repeat a label of the function.
- Mnemonics are the x64 ones in Intel order. A memory operand whose width no register gives takes a suffix, as an L1 store of an immediate does (`mov.u32 [p], 0`): `add.u32 [p], 1`.
- Instructions beyond the target's baseline need the function's `#cpu`.

<!-- fixture: l0-x64 -->
```aasm
module avx

// n is a multiple of 8, above 0.
sum8_avx2 :: fn(p: ptr, n: u64) -> (s: u32)
	#cpu avx2
	[i: u64] {
	x64 [in p, n; out s; scratch i; clobber ymm0, ymm1, ymm.hi, flags] {
		vpxor ymm0, ymm0, ymm0
		xor i, i
	.loop:
		vpaddd ymm0, ymm0, [p + i*4]
		add i, 8
		cmp i, n
		jb .loop
		vextracti128 xmm1, ymm0, 1
		vpaddd xmm0, xmm0, xmm1
		vpshufd xmm1, xmm0, 0x4E
		vpaddd xmm0, xmm0, xmm1
		vpshufd xmm1, xmm0, 0xB1
		vpaddd xmm0, xmm0, xmm1
		vmovd s, xmm0
		vzeroupper
	}
	ret
}

shift_left :: fn(x: u64, n: u8) -> (r: u64) {
	x64 [in x, n = rcx; out r; clobber flags] {
		mov r, x
		shl r, cl
	}
	ret
}
```

## The canonical layout

`aasm fmt` turns any file that parses into the one layout below. It changes only spacing, line breaks, the case of hexadecimal digits, the order of attributes and the spelling of a few things that have two spellings. It never reorders declarations, fields, locals, lines or the parts of an operand, and it never changes what a file means. It works on the syntax alone, with no name resolution, so it also formats a file that does not yet check. Running it twice gives the same bytes as running it once. A change made by a person or a model and then formatted is the smallest diff the change allows.

Files

1. UTF-8 without a byte-order mark, LF line ends, exactly one LF at the end of the file, no trailing spaces or tabs.
2. Indentation is tabs only, one per level. Spaces never indent.
3. No line is ever wrapped or joined to fit a width. There is no width limit, so an edit never moves a neighbouring line.

Blank lines

4. No blank line at the start of the file. The `module` line and the `use` lines stand together, followed by one blank line.
5. Exactly one blank line between two top-level declarations. The one exception: constants and data declarations, which are one line each, may stand in a group with no blank line between them. `fmt` keeps such a group as written and puts one blank line around it.
6. Inside a body, a run of blank lines becomes one. A body never starts or ends with a blank line, and neither do layouts and imports.

Declarations

7. `name :: ` with one space on each side of `::`.
8. A function with no attributes has its header on one line, ending in ` ---` or in ` [locals] {` or ` {`.
9. A function with attributes has its signature alone on the first line. Each attribute follows on its own line, one tab in, in this order: `#entry`, `#export`, `#reads`, `#writes`, `#align`, `#cpu`, `#fp`, `#clobber`. Then `---` or `[locals] {` or `{` stands on its own line, one tab in. Adding or removing one attribute is then a one-line diff. (The mockup's piece 4 wrote `#cpu avx2` on the signature line. That is the one place the canonical form differs from the picked mockup.)
10. The body's lines are one tab in. The closing `}` is at the start of its line. Labels are one level left of their lines: at the start of the line in a function, one tab in inside an L0 block.
11. Layout fields and import entries are one per line, one tab in. Every field ends in `,`, and import entries have no trailing comma.
12. The default convention `"c"` is removed from a function. A convention that is written stands after `fn` with one space on each side: `fn "win64" (which: u32)`. Without one, `fn(` has no space.
13. No results: no `->`. No parameters: `fn()`.

Spacing

14. One space after every `,` and `;`, none before. `name: type` has no space before `:` and one after.
15. One space on each side of `->`, `=` and of binary `+` and `-`. No space around `*`. No space inside `( )` and `[ ]`. A region is `a[0 : n*4]`, with one space on each side of its `:`.
16. One space between a mnemonic and its first operand. `@` in a field has one space before it and none after: `len: u64 @8`.
17. A trailing comment stands one space after the code. A comment line takes the indentation of the line below it. A comment inside a construct that `fmt` joins onto one line (a function header, a list in `( )` or `[ ]`) ends that line; when two would end the same line, the earlier one stands above it.

Spelling

18. Hexadecimal digits are upper case after a lower-case `0x`: `0xFFFFFFF5`. Leading zeros of hexadecimal and binary literals are kept, because they show a width. Decimal stays decimal and hexadecimal stays hexadecimal.
19. In a memory operand, `fmt` drops a written `*1` and writes a negative displacement as `- 8`, never `+ -8`. It keeps the order of the parts as written, because which part is the base can only be told from the names' types. The order to write is base, then index with its scale, then displacement (`[p + i*4 + 8]`). `aasm check`, which knows the types, gives a fix with the exact replacement when an operand is written in another order.
20. Strings keep printable ASCII and other UTF-8 as they are and use `\n`, `\t`, `\r`, `\0`, `\\` and `\"` for those characters. Every other control byte is `\xHH` with upper-case digits.

A file that parses but is not canonical:

<!-- fixture: fmt-in -->
```aasm
module   fmt_demo
Buf::layout #size 16 #align 8 {
  data:ptr@0,
  len : u64 @ 8,
}
MASK::u32 0xffff
f :: fn "c" (b:ptr, i:u64)->(n:u64) #cpu popcnt #reads b[0:16] [q:ptr] {

	mov n,[b+Buf.len]
	lea q,[b+i*1+ -8]   // the byte before


   .done:
	ret
}
```

What `aasm fmt` makes of it:

<!-- fixture: fmt-out -->
```aasm
module fmt_demo

Buf :: layout #size 16 #align 8 {
	data: ptr @0,
	len: u64 @8,
}

MASK :: u32 0xFFFF

f :: fn(b: ptr, i: u64) -> (n: u64)
	#reads b[0 : 16]
	#cpu popcnt
	[q: ptr] {
	mov n, [b + Buf.len]
	lea q, [b + i - 8] // the byte before

.done:
	ret
}
```

## Reserved words

These may not be used as names anywhere.

- Declarations: `module`, `use`, `import`, `fn`, `layout`, `nil`, `call`.
- Types: `u8`, `u16`, `u32`, `u64`, `i8`, `i16`, `i32`, `i64`, `f32`, `f64`, `ptr`, `v128`, `v256`, `v512`.
- Target blocks: `x64`, and `a64` for the later AArch64 blocks.
- x64 registers: `rax rbx rcx rdx rsi rdi rbp rsp r8`…`r15`, `eax ebx ecx edx esi edi ebp esp r8d`…`r15d`, `ax bx cx dx si di bp sp r8w`…`r15w`, `al bl cl dl sil dil bpl spl ah bh ch dh r8b`…`r15b`, `rip`, `xmm0`…`xmm31`, `ymm0`…`ymm31`, `zmm0`…`zmm31`, `k0`…`k7`.
- Kept for later: `template`, `if`, `else`, `while`, `struct`, `union`, `enum`, `true`, `false`.

These are keywords only in the place named, and names everywhere else (a layout may have fields called `data`, `len` and `flags`, as `Buf` does):

- `rodata`, `data`: straight after `::`. `zero`, `#align`: in a data declaration.
- `slot`: after `:` in a function's locals.
- `len`, `size_of`, `align_of`: when `(` follows.
- `in`, `out`, `scratch`, `clobber`: in an L0 block's clause list.
- `flags`: in a clobber list.
- `none`, `any`, `strict`, `reassociate`: in a contract attribute.
- `volatile` and `hi` after a `.` in a clobber (`win64.volatile`, `ymm.hi`).

Mnemonics and their suffixes are not reserved. They are read as mnemonics only at the start of a body line, so a function may be called `add`. Attribute names follow `#` and need no reserving.

## Not in v0

Each of these comes in the story named, as a delta to this file:

- FP arithmetic, conversions and compares, and vector operations in L1 (M8). In v0, `f32`, `f64` and vector registers are moved, loaded, stored and passed, and computed on only in L0 blocks.
- Indirect calls through a `ptr`, with a function type, and jumps through a register or a table (M4 or later, by a delta of their own; M3 needs neither, DECISIONS.md D24). `&f` already gives a function's address, to hand to the operating system.
- Tail calls, imports with a variable number of arguments (`printf`), and calls inside L0 blocks.
- Initialised data of a layout type, and arrays of layouts in data (AA-3.7 if needed).
- Typed templates and their expansions (M5 or later, by its own design and pick).
- AArch64 `a64` blocks (M12), AVX-512 masks and broadcasts in L0 (M8).

## Fixtures

Every fenced `aasm` example above is a fixture for the parser (AA-2.2) and for `aasm fmt` (AA-2.1). Every one must parse with no diagnostics. Every one except `fmt-in` must format to itself, byte for byte, and `fmt-in` must format to `fmt-out`. They are checked for parsing only: whether a body keeps its contract is the verifier's work (AA-2.3), with fixtures of its own.

| Fixture | Construct |
|---|---|
| `lex-literals` | integer, float and string literals, escapes, comments |
| `module-use` | `module`, `use`, a call into another module |
| `registers` | register types, locals, slots, conversions |
| `const` | constants and constant expressions |
| `data` | `rodata`, `data`, arrays, `zero`, `#align` |
| `layout` | layouts, array and layout fields, a field offset |
| `import` | an OS import and calls to it with `&`, `len` and `nil` |
| `fn-add` | the M2 program, `#entry` |
| `fn-results` | several results, a call with several destinations |
| `contract` | every contract attribute, a function with no body, whole-object regions followed by locals |
| `sum-loop` | labels and compare-and-branch |
| `memory` | loads, stores, `lea`, width suffixes, data and layout operands |
| `ops-m3` | every L1 operation and every condition |
| `branches` | compares against registers, immediates and `nil`, `setCC`, a path that ends in `trap` |
| `loops` | a loop tested at the bottom, two loops one inside the other, a loop tested at the top |
| `addressing` | every shape of a memory operand, stores of `nil` and a `ptr`, `&` of a slot |
| `calls` | recursion, two functions that call each other, six parameters, every kind of argument, a destination that is also an argument, imports with seven parameters |
| `clobbers` | a `#clobber` narrower than the convention, its caller, an L0 block that pins `rax` and `rdx`, a function with `---` |
| `l0-x64` | L0 blocks, clauses, a pinned register |
| `fmt-in`, `fmt-out` | the canonical layout |
