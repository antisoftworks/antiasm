# Semantics, v0

What every L1 operation of grammar v0 means, at every edge, and what the tool may and may not assume about a program. The syntax is in docs/language.md and the diagnostics and their codes are in docs/diagnostics.md. The interpreter (AA-2.4) is this file made executable. Where the two disagree, one of them has a bug, and it is fixed with a test. This file changes only by a delta (AA-3.1 for M3, AA-8.8 for FP in L1). M3's delta added CMP-5 to CMP-7, the CF, CALL and CLOB rules, MEM-10 to MEM-14 and ERR-8; ERR-5 now names ERR-8's fourth end, and no other rule that was there changed.

Each rule has an ID (`INT-2`). Like a diagnostic code, an ID is never renumbered and never given another meaning. Each rule names the tests that will check it, with the story that writes them. [Rules against tests](#rules-against-tests) lists them all in one table.

## Contents

1. [Three outcomes, no fourth](#three-outcomes-no-fourth) (G)
2. [Values and types](#values-and-types) (VAL)
3. [Integer arithmetic](#integer-arithmetic) (INT)
4. [Extension, truncation, reinterpretation](#extension-truncation-reinterpretation) (EXT)
5. [Shifts and rotates](#shifts-and-rotates) (SH)
6. [Division and remainder](#division-and-remainder) (DIV)
7. [Compares and branches](#compares-and-branches) (CMP)
8. [Control flow](#control-flow) (CF)
9. [Flags](#flags) (FLAG)
10. [Memory](#memory) (MEM)
11. [Alignment](#alignment) (ALN)
12. [Aliasing](#aliasing) (ALI)
13. [Memory effects of calls](#memory-effects-of-calls) (EFF)
14. [Calls](#calls) (CALL)
15. [Clobbers](#clobbers) (CLOB)
16. [Floating point](#floating-point) (FP)
17. [Errors and traps](#errors-and-traps) (ERR)
18. [Rules against tests](#rules-against-tests)

Notation: N is the width in bits of the type in question. MIN and MAX are the smallest and largest values of a signed type: -2^(N-1) and 2^(N-1)-1. "Mod 2^N" keeps the low N bits.

## Three outcomes, no fourth

- **G-1.** Every operation, for every input, has exactly one of three outcomes:
  1. a **result**: defined register values and defined memory;
  2. a **trap** of a named kind ([Errors and traps](#errors-and-traps));
  3. a **rejection** before anything is built: a diagnostic with its code.

  There is no undefined behaviour, no unspecified value and no choice left open to an implementation. Where the targets differ, this file picks one meaning and the lowering makes every target give it. There is one exception, named where it stands: the bits of a NaN result (FP-4), which follow the target and are written down per target.
- **G-2.** The tool translates faithfully. It never assumes what the source does not prove: not that an add does not overflow, that an address is in bounds, that two pointers differ, that a loop ends, or that a value is not NaN. A transformation is allowed only when it gives the same results, the same traps at the same instructions and the same memory effects for every input.
- **G-3.** The interpreter is the reference. A native run of a program must give the results, the trap kind at the same instruction, and the memory contents that the interpreter gives. Two things are not compared, and both are named: the values of addresses (MEM-2), and the program errors that only the interpreter checks (ERR-3).
- **G-4.** A program error the interpreter finds (ERR-3) is a bug in the program, not in the tool. Native code still does exactly the access that is written and nothing else.
- **G-5.** v0 has one thread (MEM-9).

## Values and types

- **VAL-1.** An integer register of N bits holds a pattern of N bits. Unsigned types read it as 0 to 2^N-1. Signed types read it as two's complement, MIN to MAX. There are no hidden upper bits: a `u8` register holds 8 bits, whichever physical register the tool gives it.
- **VAL-2.** A `ptr` holds 64 bits, any pattern. It is an address only when it is used as one. `nil` is 0. Pointers compare as unsigned numbers.
- **VAL-3.** `f32` and `f64` hold 32 and 64 bits, `v128`, `v256` and `v512` hold 128, 256 and 512 bits. Moving, loading, storing, passing, returning and `bitcast` never change a bit, NaN payloads and signalling NaNs included.
- **VAL-4.** A literal takes the type of its place and must fit it (E0504, E0601). For a signed type a hexadecimal or binary literal is the bit pattern (`0xFFFFFFFF` in an `i32` is -1). Constant expressions are worked out with exact integer arithmetic, and a result that does not fit its type is rejected (E0601). An integer literal is never a `ptr` (E0605): `nil`, `&name` and `ptr` registers are.
- **VAL-5.** No register is ever read before it has a value: a read before a write on some path is rejected (E0524), and so is a result not written on every path to `ret` (E0701).
- **VAL-6.** The register operands of an operation have one type unless language.md's table says otherwise (E0501). Nothing converts by itself.

## Integer arithmetic

- **INT-1.** `.wrap`: `add`, `sub`, `mul` and `neg` give the exact result mod 2^N. The bits are the same whether the type is signed or unsigned.
- **INT-2.** `.trap`: the exact result, read in the type's own range. If it fits, it is the result. If it does not, the operation traps with kind `overflow` and the destination is not written (ERR-2). For each operation:

  | Operation | Unsigned traps when | Signed traps when |
  |---|---|---|
  | `add.trap d, s` | d + s > MAX (a carry out) | d + s < MIN or > MAX |
  | `sub.trap d, s` | d < s (a borrow) | d - s < MIN or > MAX |
  | `mul.trap d, s` | d * s > MAX (the high half is not zero) | d * s < MIN or > MAX |
  | `neg.trap d` | (not allowed, INT-4) | d = MIN |

- **INT-3.** There is no default policy: `add`, `sub`, `mul` and `neg` without `.wrap` or `.trap` are rejected (E0506).
- **INT-4.** `neg` takes signed types only (E0502). `neg.wrap` of MIN is MIN.
- **INT-5.** `and`, `or`, `xor` and `not` work on the bits. Signedness does not change them.
- **INT-6.** Address arithmetic wraps. `lea d, [base + index*scale + disp]` gives (base + index * scale + disp) mod 2^64, never traps and never touches memory. The index is read as its 64 bits, so an `i64` index of -1 and a `u64` index of 2^64-1 give the same address. The displacement is a constant from -2^31 to 2^31-1; any other is rejected (E0512, why: `displacement {d} is outside -2^31 .. 2^31-1`). Every memory operand's address is worked out the same way (MEM-1).

## Extension, truncation, reinterpretation

- **EXT-1.** `movzx d, s` puts the M bits of `s` in the low bits of `d` and zeros above them. `d` must be wider (E0517). `movzx.T d, m` reads the size of T from memory. It works on the bits: a signed source is not sign-extended.
- **EXT-2.** `movsx d, s` puts the M bits of `s` in the low bits of `d` and copies the top bit of `s` into every bit above. `d` must be wider (E0517). It also works on the bits: `movsx` of a `u8` holding 0x80 into an `i32` gives -128.
- **EXT-3.** `trunc d, s` keeps the low N bits of `s`. `d` must be narrower (E0518). It never traps. A checked narrowing is written out:

  ```aasm
  	jbe w, 0xFFFFFFFF, .fits
  	trap
  .fits:
  	trunc x, w
  ```

- **EXT-4.** `bitcast d, s` keeps every bit and changes only the type. The widths must be the same (E0519). The pairs allowed are integers of one width with each other, `ptr` with `u64` and `i64`, `f32` with `u32`, and `f64` with `u64`.
- **EXT-5.** `movzx`, `movsx` and `trunc` take integer types only (E0502). A `ptr` changes type only through `bitcast`.
- **EXT-6.** Nothing else converts. Signed to unsigned of the same width is a `bitcast`.

## Shifts and rotates

- **SH-1.** The count of `shl`, `shr`, `sar`, `rol` and `ror` may have any integer type. Its bits are read as unsigned, and only the count mod N is used, where N is the width of the destination. N is a power of two, so this is the low log2(N) bits of the count: a `u32` shifted by 33 is shifted by 1, and an `i8` count of -1 shifts a `u64` by 63.
- **SH-2.** With c = count mod N: `shl` moves the bits up by c and fills with zeros. `shr` moves them down by c and fills with zeros. `sar` moves them down by c and fills with copies of the top bit. `rol` and `ror` rotate by c. A count of 0 leaves the value as it is. All five work on the bits: `shr` on a signed register is a logical shift, and `sar` on an unsigned one copies its top bit.
- **SH-3.** A constant count of N or more is rejected (E0528), because taking it mod N would quietly turn `shl x, 64` into nothing.
- **SH-4.** Shifts and rotates never trap. Bits shifted out are lost: `shl` is not a checked multiply.

Why mod N: it is what both targets' 32- and 64-bit shift instructions do, so a shift by a register stays one instruction. 8- and 16-bit shifts take one extra `and` of the count on x64, which the lowering adds. A program that wants every bit shifted out for a count of N or more compares first:

```aasm
	mov r, 0
	jae n, 64, .done
	mov r, x
	shl r, n
.done:
```

## Division and remainder

- **DIV-1.** Unsigned: `div d, s` gives floor(d / s). `rem d, s` gives d - s * floor(d / s), which is from 0 to s-1.
- **DIV-2.** Signed: `div` rounds toward zero. `rem` takes the sign of the dividend, or is 0, and d = s * q + r always holds.

  | d | s | div | rem |
  |---|---|---|---|
  | 7 | 2 | 3 | 1 |
  | 7 | -2 | -3 | 1 |
  | -7 | 2 | -3 | -1 |
  | -7 | -2 | 3 | -1 |

- **DIV-3.** A divisor of 0 traps with kind `divide`, for `div` and `rem`, signed and unsigned.
- **DIV-4.** Signed MIN divided by -1: the quotient, 2^(N-1), does not fit, so `div` traps with kind `overflow`. The remainder, 0, fits, so `rem` of MIN by -1 is 0. On x64, `idiv` faults on both, so for a divisor that is not a constant the lowering tests for -1 before a signed `rem` (one compare and branch). On AArch64, `sdiv` gives MIN and does not trap on 0, so the lowering adds both traps there.
- **DIV-5.** A constant divisor of 0 is rejected (E0529). A constant divisor other than 0 and -1 needs no test at run time.
- **DIV-6.** `div` and `rem` have no `.wrap` or `.trap`: DIV-3 and DIV-4 are their only failures, and they always trap.

## Compares and branches

- **CMP-1.** `jCC` and `setCC` compare two values of one type. The condition carries the signedness: `b`, `be`, `a`, `ae` compare unsigned, `l`, `le`, `g`, `ge` compare signed, and `e`, `ne` compare the bits. The condition is checked against the type (E0503). A `ptr` compares unsigned.
- **CMP-2.** `setCC` writes 1 when the condition holds and 0 when it does not, into a `u8` (E0525).
- **CMP-3.** `jz` and `jnz` test an integer or a `ptr` for zero (for a `ptr`, for `nil`).
- **CMP-4.** A compare never traps and has no effect besides its branch or its set.
- **CMP-5.** The first operand `a` is a register (E0526). The second, `b`, is a register of `a`'s type, an immediate read in `a`'s type (VAL-4: it must fit, E0504, and a hexadecimal one is a bit pattern), or `nil` when `a` is a `ptr`. An integer literal is never compared with a `ptr` (E0605). Both are read once, when the line runs.
- **CMP-6.** `jz a` is `je a, 0`, `jnz a` is `jne a, 0`, and for a `ptr` the 0 is `nil`.
- **CMP-7.** `setCC d, a, b` reads `a` and `b` before it writes `d`, so `d` may be one of them: `setb x, x, y` with `x` a `u8` compares the old `x`.

## Control flow

M3's delta (AA-3.1). What a path is, for the checker, the verifier, the interpreter and every lowering. language.md's [Control flow](language.md#control-flow) gives the syntax.

- **CF-1.** A call starts at the first line of the body. After a line runs, the next line in the text runs, unless the line is one of those of CF-2. A label line is no operation: it names the next line that is one.
- **CF-2.** `jmp .l` goes to `.l`. A conditional jump (`jCC`, `jz`, `jnz`) goes to its label when its condition holds and to the next line when it does not. `ret` returns, `trap` traps (ERR-1), and neither goes on.
- **CF-3.** Every path from the first line ends in `ret` or `trap`. A body that can reach its closing `}`, by running past its last line or by a jump to a label that stands just before it, is rejected (E0707). There is no implicit `ret`.
- **CF-4.** Where paths join, at a line reached from more than one line, each register holds the value the path that arrived gave it, and memory holds what that path stored. Nothing else is merged: there are no flags (FLAG-1) and no hidden state. The checker counts a register as written at a join only when every path to it has written it (VAL-5, E0524).
- **CF-5.** A loop is a jump back to a line that has already run. The tool never assumes that a loop ends (G-2): it keeps a loop with no exit, never removes it, and does not treat the lines after it as reached. A loop is a valid program whether or not it ends. In one thread, a loop that waits for memory to change and does not store to it waits for ever: the tool may read those bytes once (MEM-8), and another thread's stores are not in v0 (MEM-9).
- **CF-6.** A line that no path from the first line reaches is checked for its names, types and operands like any other, so a mistake in it is still reported. The path rules (CF-3, VAL-5, EFF-3's proofs) do not look at it, it never runs, and the lowering need not emit it.
- **CF-7.** A jump never traps and changes no register and no memory (CMP-4). Its condition reads its operands once, when it runs.
- **CF-8.** A label's name is local to its function, and an L0 block's labels to the block (language.md). A jump from L1 into an L0 block, or out of one, is rejected (E0305, E0410). A jump's target is always a label, never a register (E0604).

## Flags

- **FLAG-1.** L1 has no flags. No L1 operation reads or writes a flag that a program can see, and a compare is always joined to its branch or its set (language.md). The lowering uses the target's flags as it likes between the instructions it emits, and no L1 rule depends on what it does with them.
- **FLAG-2.** L0 flags are exact. Each x64 instruction sets, clears, keeps or leaves undefined each status flag (CF, PF, AF, ZF, SF, OF) exactly as the Intel SDM, volume 2, says for that instruction and that form. The tool's instruction tables record this per form and cite the SDM revision they were taken from.
- **FLAG-3.** At the entry of an L0 block, every status flag is unknown. A flag the SDM leaves undefined after an instruction is unknown from there on. An instruction that reads an unknown flag is rejected: E0411 when nothing in the block has set it yet, E0420 when an earlier instruction left it undefined (for example `jz` after `mul`).
- **FLAG-4.** Nothing after a block can read its flags. A block that changes any status flag lists `flags` in its clobbers (E0414), and a block that lists it without changing one gets W0416.
- **FLAG-5.** The control state is fixed. The direction flag is clear at every block's entry and exit, and MXCSR holds its default: round to nearest even, every exception masked, FTZ and DAZ off. v0's instruction tables have no instruction that changes them: `std`, `popf`, `ldmxcsr`, `vldmxcsr`, `fxrstor`, `xrstor` and the x87 instructions are not in them, so writing one gives E0401. A delta that adds one of them first adds its rule here.
- **FLAG-6.** The interpreter does not run L0 blocks in v0 (ERR-5). A function with an L0 block is checked natively against a reference written in L1 or in Odin, over the same inputs (the kernels of M8).

## Memory

- **MEM-1.** Memory is one flat space of bytes with 64-bit addresses. Every target in the plan is little-endian: a value of k bytes at address A has its lowest byte at A. A memory operand's address is computed as INT-6 says.
- **MEM-2.** The tool places data, slots and the stack. Their addresses are not part of a program's meaning: they differ between the interpreter and a native run, and between builds of different programs. A program may compare and subtract addresses inside one region. Tests never compare address values. The order of data declarations in memory is not given either, so reading past the end of one into the next is a program error (MEM-7).
- **MEM-3.** A load reads as many bytes as the destination's type has (8 for a `ptr`). A store writes as many as the source's type has, or as the suffix says for an immediate. The bytes go unchanged in both directions (VAL-3).
- **MEM-4.** The **live regions** are the memory a program may touch:
  - each data declaration, for the whole run. `rodata` is read-only;
  - each slot, from its function's entry until that call returns, a fresh one for every call;
  - memory handed in from outside: the regions of an exported function's contract when the caller is not AntiASM code (Odin, the test harness), and memory a modelled import returns (ERR-5).
- **MEM-5.** An access is defined when all its bytes lie in one live region, and that region is writable if the access is a store. A load then gives the bytes last stored there, or the declared value of data. A store replaces exactly its own bytes. Accesses of different widths that overlap see each other's bytes in the order MEM-1 gives.
- **MEM-6.** A slot's bytes have no value until the first store to them in that call. Loading one before then is a program error of kind `uninit` (ERR-3). Data declarations always start with their declared value.
- **MEM-7.** Any other access is a program error of kind `memory` (ERR-3): a byte outside every live region, a slot after its call has returned, or a store to `rodata`. A store to `rodata` named in the operand is rejected before that (E0527). Natively the access happens as written: it faults if the page is not mapped or is read-only, and otherwise reads or writes whatever the process has there.
- **MEM-8.** In v0 all memory is ordinary memory: there is no `volatile` and no device memory. The tool may remove, merge or move a load or a store only when every later reader still sees the same bytes, counting a callee's reads by its contract (EFF-1) and the caller's reads after `ret` through the parameters and data.
- **MEM-9.** v0 has one thread: no atomics, fences or threads. If Odin calls into AntiASM code from two threads at once, those calls must not touch the same bytes where one of them writes, and the contracts show what each touches. Atomics and the memory order come with threads, in a delta of their own before the runtime of M9.

- **MEM-10.** (M3's delta, AA-3.1.) An L1 memory operand stands only in `mov` (as its destination, a store, or its source, a load, never both), as the source of `movzx.T` and `movsx.T`, and as the source of `lea`. Anywhere else it is rejected (E0530). So every L1 line makes at most one access to memory, and an access is always a whole load or a whole store: no L1 operation reads, changes and writes memory in one line. L0 lines take any memory operand their x64 form allows (FLAG-2 and the tables say what each does), and E0530 is never given in an L0 block.
- **MEM-11.** The address of `[base + index*scale + disp]` is worked out as INT-6 says, from the registers' values when the line runs. A data name or a slot as the base gives its address; an index is read as its 64 bits, so an `i64` index may be negative. The displacement is a constant from -2^31 to 2^31-1 (E0512). How a target reaches the address does not change it: on Win64 a data base with an index takes a RIP-relative `lea` into a register first (language.md, Memory operands), and that is still one access.
- **MEM-12.** The width of an access: a load, its destination's type; a store, its source's type, 8 bytes for `nil` (all zero) and for `&name`, or the suffix `T` for an immediate, which must fit T (E0504). The suffix is written exactly when nothing else gives the width (E0507, E0508), and it agrees with a register that does (E0509).
- **MEM-13.** `lea` reads only registers. It never touches memory and never traps, whatever address it gives, live or not (INT-6). The first access through that address is what MEM-5 and MEM-7 judge.
- **MEM-14.** `&slot` is the slot's address while its call runs. A callee may read and write through it as its contract allows (EFF-1). After the call that owns the slot returns, any access through that address is `memory` (MEM-7).

## Alignment

- **ALN-1.** In L1 every load and store is defined at any address. Alignment changes speed, never meaning. The lowering uses instructions that accept any alignment (on x64 the unaligned forms, such as `movdqu`, for vectors) unless it knows the address is aligned.
- **ALN-2.** The tool knows a pointer's alignment as its count of known zero low bits. It knows it for data declarations (their alignment), slots (their type's), parameters with `#align`, and what comes from them: adding a multiple of the alignment (`lea`, a constant displacement, a scaled index), and a `bitcast` to an integer, an `and` with a constant mask and a `bitcast` back.
- **ALN-3.** `#align p A` is the caller's promise that p mod A = 0 at entry. A caller in AntiASM must prove it (E0711). For a caller outside AntiASM the interpreter checks it at entry, with kind `contract` (ERR-3). Native code relies on it.
- **ALN-4.** In L0, an instruction whose memory form needs alignment (`movdqa`, `movaps`, `vmovdqa`, `vmovntdq` and the others the tables mark) is rejected on an operand the tool cannot prove aligned (E0421). So no aligned-only instruction can fault natively.
- **ALN-5.** Data and slots get their declared alignment in every build. Layouts are never padded or reordered (language.md).
- **ALN-6.** At every call the stack is aligned as the target's ABI asks: 16 bytes on Win64 and on SysV. An L0 block cannot change `rsp` (E0409).

## Aliasing

- **ALI-1.** Any two memory operands may refer to the same bytes. The tool assumes they do not only when it proves it: two different data declarations or slots, or one base with byte ranges that do not overlap. There is no rule by type (any bytes may be read as any type), no `restrict`, and nothing is assumed from names.
- **ALI-2.** In one thread, loads and stores take effect in the order written. The tool may reorder two accesses only when both are loads or ALI-1 proves them apart.
- **ALI-3.** A store of a `u32` and a load of one of its bytes see each other, little-endian:

  ```aasm
  	mov.u32 [p], 0x11223344
  	movzx.u8 x, [p + 1]   // x is 0x33
  ```

## Memory effects of calls

- **EFF-1.** A call reads only what its callee's `#reads` names and writes only what its `#writes` names, as bound at the call (bounds are read from the arguments at entry, with exact arithmetic), plus the callee's own slots. All other memory is as it was before the call.
- **EFF-2.** `none` is nothing. `any` is anything the program can reach. A function with a body and no `#reads` or `#writes` has what the tool works out from its body, and callers see that. A function declared with `---` and no contract has `any`, and so does every import.
- **EFF-3.** A contract binds both sides. The caller promises that every byte of each region with a range is live (MEM-4) for the whole call, and writable for `#writes`. The callee promises to stay inside its regions. The verifier proves what it can (E0708, E0709). The interpreter checks the rest at run time with kind `contract`: at the call, each region must lie in live memory, and in the callee, each access must lie in its own regions.
- **EFF-4.** A region `a[x : y]` with y < x, or one that ends past 2^64, is the caller's error: kind `contract` at the call.
- **EFF-5.** A call may change the physical registers in its callee's clobbers and nothing else. Every virtual register of the caller keeps its value. A body that changes more than its contract says is rejected (E0712, E0412).

## Calls

M3's delta (AA-3.1). What `call [dests,] f(args)` does, step by step. language.md's [Calls](language.md#calls) gives the syntax.

- **CALL-1.** At the call, every argument is read first, all of them before the callee starts: a register's value, an immediate in its parameter's type (it must fit, E0504), `&name`'s address or `nil`. A register passed twice gives the same value twice. No argument is a memory operand (MEM-10). The number and types must match (E0702, E0703).
- **CALL-2.** The callee runs with registers of its own. Its parameters hold the arguments, its results and locals have no value yet (VAL-5), and its slots are fresh (MEM-4). Nothing of the caller is visible to it but memory, within its contract (EFF-1).
- **CALL-3.** When the callee returns, its results are written to the destinations in order, all at once. The destinations are different registers (E0719), and a destination may also have been an argument: it was read in CALL-1, before it is written. Every other register of the caller holds what it held before the call (EFF-5).
- **CALL-4.** A trap in the callee ends the program there (ERR-2). Nothing returns to the caller and no destination is written.
- **CALL-5.** Calls may be recursive, directly or through other functions. Each call has its own registers and slots, and how deep calls may nest is ERR-7.
- **CALL-6.** A call to an import follows the import's written convention. Its contract is `any` for reads and writes (EFF-2) and its convention's whole volatile set for clobbers (CLOB-1). The interpreter runs an import only through a model of it, and ends `unmodelled` at one it has no model of (ERR-5).
- **CALL-7.** At every call the callee's contract binds the caller: its `#cpu` must be in the caller's (E0710), each `#align` must be proved (ALN-3, E0711), and its regions hold as EFF-1 to EFF-4 say.
- **CALL-8.** The language puts no limit on the number of parameters. The convention places them: on Win64 the first four in RCX, RDX, R8 and R9 (XMM0 to XMM3 for floats) and the rest on the stack, as docs/targets/win64.md says. A limit of one target's lowering is E0905 until its story lifts it (D20's fifth parameter: AA-3.4).
- **CALL-9.** Not in v0: calls through a `ptr`, tail calls (a `call` followed by `ret` is a call and a return), imports with a variable number of arguments, and calls inside L0 blocks (E0212).

## Clobbers

M3's delta (AA-3.1). Which physical state a call may change, and how a function's `#clobber` is held to its body. language.md's [Clobbers](language.md#clobbers) gives the syntax.

- **CLOB-1.** A function's clobbers are the physical registers, `flags` and the upper vector halves (`ymm.hi`, `zmm.hi`) a call to it may change. Without `#clobber` they are its convention's volatile set. On Windows, `"c"`, `"win64"` and `"vectorcall"` share one set, `win64.volatile`: RAX, RCX, RDX, R8 to R11; XMM0 to XMM5; XMM16 to XMM31 with their YMM and ZMM; the upper halves of every YMM and ZMM register; K0 to K7; and the status flags. Everything else, RBX, RSI, RDI, RBP, RSP, R12 to R15 and XMM6 to XMM15, the callee keeps. The direction flag and MXCSR are fixed (FLAG-5) and are no one's clobber.
- **CLOB-2.** A `#clobber` names only members of its convention's volatile set (E0720). A function therefore never changes a register its convention keeps, and every caller outside AntiASM, which knows only the convention, stays right.
- **CLOB-3.** For a function with a body, these count as changed: the registers its results come back in, `flags` (every body changes them), every register an L0 block of it writes, pins (in any clause, language.md L0 blocks) or lists in `clobber` (`ymm.hi` and `zmm.hi` included), the argument registers of every call it makes (its convention fixes them, so they are not the tool's choice: in `call r, g(x, 7)` under Win64 the body writes RCX and RDX), and the clobbers of every function it calls, as their contracts give them. One of these that is volatile and outside its `#clobber` is rejected (E0712). One that the convention keeps (an L0 block that writes RBX) is saved in the prologue and restored before each `ret`, as the convention asks of every function. The registers the tool picks for the function's own values are its own choice: it restores, before each `ret`, any of them outside `#clobber`.
- **CLOB-4.** A function with `---` is not checked here: the tool relies on its `#clobber` as written, and the object that defines it must keep it.
- **CLOB-5.** Clobbers change speed, never meaning. In L1 every virtual register keeps its value across every call (EFF-5): the tool keeps the values live across a call out of the callee's clobbers, or saves them around it. A narrower `#clobber` only lets it save less. The interpreter has no physical registers, so CLOB-1 and CLOB-3 are tested natively and by the checker, CLOB-2 by the checker alone (E0720), and CLOB-4 not here: the object that defines the function keeps its `#clobber` where it is built.

## Floating point

In v0, `f32` and `f64` are moved, loaded, stored, passed and bitcast (VAL-3), and computed on only in L0 blocks. The rules below hold for L0 now and for L1's FP operations when the M8 delta brings them (AA-8.8).

- **FP-1.** Numbers are IEEE 754-2019 binary32 and binary64. Each operation's result is correctly rounded to its own type, ties to even. Subnormal numbers are kept: there is no flush to zero. FP exceptions are masked, so no FP operation ever traps, and the exception flags are not visible in L1.
- **FP-2.** `#fp strict`, the default: every operation happens as written, in the order written, and each result is rounded to its type before the next operation uses it. There is no contraction (a*b+c is two roundings unless the program writes an fma), no reassociation, no wider precision in between (no x87), and no estimate instructions in place of a division or a square root. The results are the same bits on every target and in the interpreter, except the bits of a NaN (FP-4).
- **FP-3.** `#fp reassociate`, opt-in per function: the tool may also treat + and * as associative and commutative, so it may regroup a sum or a product in any tree, across vector lanes and loop iterations. It may fuse a*b+c into one fma when `fma` is in `#cpu`. Nothing else: it may not assume values are not NaN or infinite, flush to zero, change the rounding, use estimates, or move an operation across a call or a trap. Results may differ from strict ones in the low bits.
- **FP-4.** Whether a result is NaN follows IEEE 754. Its bits follow the target, and docs/targets/ states them for each target:
  - x64: with a NaN operand, the result is the first source operand's NaN if it is one, else the second's, made quiet. An invalid operation with no NaN operand gives the default NaN: 0xFFC00000 for `f32`, 0xFFF8000000000000 for `f64`.
  - AArch64 (default-NaN mode off): a signalling NaN operand wins over a quiet one, the first such operand's NaN is the result, made quiet. The default NaN is 0x7FC00000 for `f32` and 0x7FF8000000000000 for `f64`.

  The interpreter follows the rule of the target it runs for. This is the one place where a result depends on the target (G-1).
- **FP-5.** The policy belongs to the function. A strict function called from a reassociating one stays strict, and when the tool inlines, each body keeps its own policy.
- **FP-6.** A float literal is rounded to its type, to nearest, ties to even. A literal that is not zero but rounds to zero or to infinity is rejected (E0601). v0 has no literal for NaN or infinity: write the bits as an integer in data and load them into an FP register.
- **FP-7.** Conversions and compares come with the M8 delta and follow G-1: a float-to-integer conversion that is out of range or of a NaN will trap or saturate as a suffix written by the program says, and a compare will say in its name whether it is ordered. AA-8.8 fixes the spelling and adds the rules here.
- **FP-8.** Tests: strict results are compared bit for bit with the interpreter. Reassociated results are compared with the interpreter's strict result within the error bound the test states, and the kernels of M8 state theirs (AA-8.5).

## Errors and traps

- **ERR-1.** The kinds:

  | Kind | Raised by | Rule | Seen natively |
  |---|---|---|---|
  | `trap` | the `trap` operation | | always |
  | `overflow` | a `.trap` operation whose result does not fit; signed `div` of MIN by -1 | INT-2, DIV-4 | always |
  | `divide` | `div` or `rem` by 0 | DIV-3 | always |
  | `memory` | an access outside the live regions, or a store to `rodata` | MEM-7 | only when the page is not mapped or is read-only |
  | `uninit` | a load of slot bytes never stored in that call | MEM-6 | never |
  | `contract` | a region or an alignment a contract promises and the run breaks | ALN-3, EFF-3, EFF-4 | never |
  | `stack` | calls nested past the limit | ERR-7 | when the stack runs out |

- **ERR-2.** Traps are precise. A trap happens at its instruction: every earlier operation has taken effect, no later one has, and its destination is not written. The program stops there. v0 has no handlers and no unwinding to a catch. The tool never removes an operation that may trap, and never moves one across a store, a call or another operation that may trap, unless it proves that it cannot trap.
- **ERR-3.** `memory`, `uninit`, `contract` and `stack` are **program errors**. The interpreter always finds them. Native code does what is written and may go on. A program that has one is wrong, and a test that meets one reports the program, not the tool (G-4).
- **ERR-4.** How each kind shows in a native run is the lowering's choice, written in docs/targets/win64.md (AA-2.7 and the M3 stories). The fault report (AA-6.2) names the kind, the instruction ID and the source span, so a native run and the interpreter can be compared on both.
- **ERR-5.** The interpreter ends a run in one of three ways, or in a fourth, `budget`, that ERR-8 adds: with the results (the exit code for `#entry`), with a trap (its kind, the function, the instruction ID and the span), or as `unmodelled` when it reaches an L0 block or an import it has no model of. `unmodelled` is not a trap of the program but a limit of the reference, and a test that meets it fails as a mistake in the test.
- **ERR-6.** A program with any error diagnostic is not built (exit code 1, docs/diagnostics.md). Warnings do not stop the build unless `--deny-warnings` is given.
- **ERR-7.** The interpreter limits how deep calls nest (100,000 by default, set with `--max-depth`) and stops past it with kind `stack`. A native run has the stack the target gives (1 MiB reserved on Windows by default), so the two limits differ, and a program that reaches either one is tested natively only.

- **ERR-8.** (M3's delta, AA-3.1.) A loop need not end (CF-5), so the interpreter also counts the operations a run carries out. Past its limit (1,000,000,000 by default, set with `--max-steps`) it stops and ends as `budget`. Like `unmodelled` (ERR-5), `budget` is a limit of the reference, not a trap of the program, and a test that meets it fails as a mistake in the test.

## Rules against tests

Every rule above has the tests below. A name is what `aasm test` will run (`interp.` for the interpreter, `native.` for native runs compared with it, `opt.` for the optimizer, `tables.` and `abi.` as now), and `diag-Ennnn` is the diagnostics fixture of that code. The story is the one that writes the test, and its done-when includes it. The interpreter's cases run every integer type, `u8` to `u64` and `i8` to `i64`, at 0, 1, MAX, MIN and the values next to each limit.

| Rule | Tests | Story |
|---|---|---|
| G-1 | `interp.ops.every-op-defined`: `every_op` of language.md over the boundary values, each run ends in a result or a named trap | AA-3.9 |
| G-2 | `opt.keeps-traps`, `opt.keeps-memory-order`, `opt.strict-fp-order` | AA-7.3 |
| G-3 | `native.slice.add-boundaries` | AA-2.11 |
| G-3 | `native.random.seeds` (1000 seeds), `native.recursion` | AA-3.8 |
| G-4, ERR-3 | `interp.err.program-errors-reported` | AA-3.9 |
| VAL-1 | `interp.val.width-held`: a `u8` add wraps at 8 bits whatever register holds it | AA-2.4 |
| VAL-2 | `interp.val.ptr-unsigned` | AA-3.9 |
| VAL-3 | `interp.val.fp-bits-kept`: signalling NaN payloads through mov, load, store, call and bitcast | AA-3.9 |
| VAL-3 | `native.val.fp-bits-kept` | AA-3.8 |
| VAL-4 | `interp.val.literal-bits` | AA-2.4 |
| VAL-4 | `diag-E0504`, `diag-E0601`, `diag-E0605` | AA-2.3 |
| VAL-5 | `diag-E0524`, `diag-E0701` | AA-2.3 |
| VAL-6 | `diag-E0501` | AA-2.3 |
| INT-1 | `interp.int.add-wrap`, `interp.int.sub-wrap` | AA-2.4 |
| INT-1 | `interp.int.mul-wrap`, `interp.int.neg-wrap` | AA-3.9 |
| INT-2 | `interp.int.add-trap`, `interp.int.sub-trap`: every row of the table at its limits, the destination unchanged | AA-2.4 |
| INT-2 | `interp.int.mul-trap`, `interp.int.neg-trap` | AA-3.9 |
| INT-3 | `diag-E0506` | AA-2.3 |
| INT-4 | `interp.int.neg-min-wrap` | AA-3.9 |
| INT-4 | `diag-E0502` (neg of an unsigned type) | AA-3.2 |
| INT-5 | `interp.int.bitwise` | AA-3.9 |
| INT-6 | `interp.int.lea-wraps` | AA-3.9 |
| INT-6 | `diag-E0512` (displacement out of range) | AA-3.3 |
| EXT-1 | `interp.ext.movzx`, register and memory forms | AA-3.9 |
| EXT-2 | `interp.ext.movsx`, register and memory forms | AA-3.9 |
| EXT-3 | `interp.ext.trunc`, `interp.ext.checked-narrowing` (the example) | AA-3.9 |
| EXT-4 | `interp.ext.bitcast` | AA-3.9 |
| EXT-1 to EXT-5 | `diag-E0517`, `diag-E0518`, `diag-E0519`, `diag-E0502` (movzx of a `ptr`) | AA-3.2 |
| EXT-6 | `diag-E0501` (a `mov` from an `i32` to a `u32`) | AA-2.3 |
| SH-1, SH-2 | `interp.sh.count-mod` (counts 0, 1, N-1, N, N+1, 255 and negative counts of every type), `interp.sh.shr-sar`, `interp.sh.rotate` | AA-3.9 |
| SH-1 | `native.sh.narrow-count`: 8- and 16-bit shifts by counts of N and more | AA-3.8 |
| SH-3 | `diag-E0528` | AA-3.2 |
| SH-4 | `interp.sh.never-traps` | AA-3.9 |
| DIV-1 | `interp.div.unsigned` | AA-3.9 |
| DIV-2 | `interp.div.signed`: the table's four rows and the limits | AA-3.9 |
| DIV-3 | `interp.div.by-zero`: `div` and `rem`, signed and unsigned | AA-3.9 |
| DIV-4 | `interp.div.min-by-minus-one`: `div` traps `overflow`, `rem` gives 0 | AA-3.9 |
| DIV-3, DIV-4 | `native.div.edges`: the same cases with a constant and with a register divisor | AA-3.8 |
| DIV-3 | the divide-by-zero fault report fixture | AA-6.2 |
| DIV-5 | `diag-E0529` | AA-3.2 |
| DIV-6 | `diag-E0508` (`div.trap`) | AA-3.2 |
| CMP-1 | `interp.cmp.conditions`: all ten conditions at the limits of every type and on `ptr` | AA-3.9 |
| CMP-1 | `diag-E0503` | AA-3.2 |
| CMP-2 | `interp.cmp.set`, `diag-E0525` | AA-3.9, AA-3.2 |
| CMP-3 | `interp.cmp.zero-and-nil` | AA-3.9 |
| CMP-4 | `interp.cmp.no-effect`: memory and every other register unchanged | AA-3.9 |
| FLAG-1 | none in the interpreter (L1 has nothing to test); the lowering's use of flags is covered by `native.random.seeds` | AA-3.8 |
| FLAG-2 | `tables.flags-per-form`: each form's flag effects against the SDM, for the forms of each table | AA-2.5, AA-8.2 |
| FLAG-3 | `diag-E0411` (a flag at block entry), `diag-E0420` | AA-8.7 |
| FLAG-4 | `diag-E0414`, `diag-W0416` | AA-8.7 |
| FLAG-5 | `tables.no-control-state`: no form in the tables writes DF or MXCSR | AA-2.5 |
| FLAG-6, ERR-5 | `interp.err.unmodelled`: an L0 block and an unmodelled import | AA-3.9 |
| MEM-1, MEM-5 | `interp.mem.little-endian`, `interp.mem.overlap` | AA-3.9 |
| MEM-2 | `interp.mem.gap-between-regions`: reading one byte past a data declaration is `memory` | AA-3.9 |
| MEM-3 | `interp.mem.widths`: every type loaded and stored | AA-3.9 |
| MEM-3, MEM-5 | `x64.memory.native`: every memory form of `mov`, `add` and `sub` reads or writes exactly its width, little-endian | AA-3.3 |
| MEM-4, MEM-7 | `interp.mem.out-of-region`: past the end of data, a slot after its call returned, a store to `rodata` through a `ptr` | AA-3.9 |
| MEM-7 | `diag-E0527` | AA-3.3 |
| MEM-7 | the access-violation fault report fixture | AA-6.2 |
| MEM-6 | `interp.mem.slot-uninit` | AA-3.9 |
| MEM-8, ALI-2 | `opt.keeps-memory-order` | AA-7.3 |
| G-5, MEM-9 | none until threads (their delta brings the tests) | |
| ALN-1 | `interp.mem.unaligned`: every type at offsets 0 to 7 | AA-3.9 |
| ALN-1 | `native.mem.unaligned` | AA-3.8 |
| ALN-2, ALN-3 | `diag-E0711` | AA-3.4 |
| ALN-3 | `interp.contract.align-at-entry` | AA-3.9 |
| ALN-4 | `diag-E0421` | AA-8.7 |
| ALN-1, ALN-4 | `x64.alignment`: every form of the x64 table takes any address, and a form that needs alignment refuses memory not known to have it | AA-3.3 |
| ALN-5 | `abi.data-and-slot-alignment` | AA-3.7 |
| ALN-6 | `abi.stack-aligned-at-call` | AA-3.6 |
| ALI-1, ALI-3 | `interp.mem.alias` (the example, and a copy between overlapping buffers) | AA-3.9 |
| EFF-1 | `interp.contract.memory-kept` | AA-3.9 |
| EFF-2 | `diag-E0708`, `diag-E0709` | AA-2.3 |
| EFF-3, EFF-4 | `interp.contract.region-at-call`, `interp.contract.access-outside` | AA-3.9 |
| EFF-5 | `diag-E0712` | AA-3.4 |
| EFF-5 | `diag-E0412` | AA-8.7 |
| FP-1, FP-2 | `interp.fp.strict-order`, `interp.fp.rounding`, `interp.fp.subnormal` | AA-8.9 |
| FP-3 | `opt.fp-reassociate-only-opt-in` | AA-8.5 |
| FP-4 | `interp.fp.nan-x64` | AA-8.9 |
| FP-4 | `interp.fp.nan-a64` | M12 (a story of its own when M12 is planned) |
| FP-5 | `opt.fp-policy-per-function` | AA-8.5 |
| FP-6 | `diag-E0601` (float literals) | AA-3.7 |
| FP-7 | written with the delta | AA-8.8 |
| FP-8 | the dot-product kernel's bound | AA-8.5 |
| ERR-1, ERR-2 | `interp.err.precise`: the store before a trap is kept, the one after is not, the destination is unchanged | AA-3.9 |
| ERR-2 | `opt.keeps-traps` | AA-7.3 |
| ERR-4 | the fault report fixtures, one per kind seen natively | AA-6.2 |
| ERR-6 | `cli.build-refuses-errors` | AA-2.10 |
| ERR-7 | `interp.err.stack-depth` | AA-3.9 |

The rules of M3's delta (AA-3.1). Its examples, the fixtures `branches`, `loops`, `addressing`, `calls` and `clobbers` of language.md, already parse and format to themselves (`syntax.parse.examples`, `syntax.fmt.examples`); each story below also runs them through its own stage.

| Rule | Tests | Story |
|---|---|---|
| CMP-5 | `diag-E0526` (an immediate first operand), `diag-E0504` (an immediate that does not fit), `diag-E0605` (a `ptr` against a literal) | AA-3.2 |
| CMP-5, CMP-6 | `interp.cmp.immediates-and-nil`: every condition against an immediate at the limits of its type, and `je`, `jz` of a `ptr` against `nil` | AA-3.9 |
| CMP-7 | `interp.cmp.set-onto-operand` | AA-3.9 |
| CF-1, CF-2 | `interp.cf.paths`: the fixtures `branches` and `loops` over chosen inputs, each result against the one written in the test | AA-3.9 |
| CF-3 | `diag-E0707`: past the last line, and a jump to a label before `}` | AA-3.2 |
| CF-4 | `diag-E0524`: a register written on one path of two into a join, and on both | AA-3.2 |
| CF-5 | `opt.keeps-endless-loop` | AA-7.3 |
| CF-5, ERR-8 | `interp.err.step-budget`: a loop with no exit ends as `budget` at the limit set | AA-3.9 |
| CF-6 | `ir.unreachable-checked`: a type mistake on a line no path reaches is reported, and the line gives no E0524 or E0707 | AA-3.2 |
| CF-7 | `interp.cf.jump-effects`: a taken and an untaken jump of each condition leave every register, `flags` and memory as they were, and a jump whose operand the line before it changed reads the new value once | AA-3.9 |
| CF-8 | `diag-E0305` (a jump from L1 into an L0 block), `diag-E0604` (a jump to a register) | AA-3.2 |
| CF-8 | `diag-E0410` (a jump from an L0 block to a label outside it) | AA-8.7 |
| CF-1 to CF-8 | `native.random.seeds`: the random programs have loops, joins and unreachable lines | AA-3.8 |
| MEM-10 | `diag-E0530`: an arithmetic source, a compare, a call argument and a copy from memory to memory | AA-3.3 |
| MEM-11 | `win64.addressing`: each shape of the fixture `addressing` encoded, against its bytes in tests/fixtures/win64; a data base with an index as its `lea` and access | AA-3.3 |
| INT-6, MEM-11 | `x64.addressing.native`: `lea` of every addressing shape gives base + index*scale + disp mod 2^64 natively | AA-3.3 |
| MEM-11 | `diag-E0512`, `diag-E0513`, `diag-E0514`, `diag-E0515`, `diag-E0516` | AA-3.3 |
| MEM-12 | `diag-E0507`, `diag-E0508`, `diag-E0509`; `interp.mem.widths` (stores of `nil` and `&name` too) | AA-3.3, AA-3.9 |
| MEM-13 | `interp.mem.lea-no-access`: `lea` to an address in no live region, then no access | AA-3.9 |
| MEM-14 | `interp.mem.out-of-region` (a slot after its call returned, through `&slot`) | AA-3.9 |
| CALL-1, CALL-3 | `interp.call.arguments-then-results`: a destination that is an argument, a register passed twice | AA-3.9 |
| CALL-3 | `diag-E0719` | AA-3.4 |
| CALL-2, CALL-5 | `interp.call.recursion`: `gcd`, `is_even` and `is_odd` of the fixture `calls`, fresh slots in every call | AA-3.9 |
| CALL-4 | `interp.call.trap-in-callee`: no destination written, the trap's function is the callee | AA-3.9 |
| CALL-6 | `native.import-calls`: a program built by `aasm build` calls kernel32 through its import table (formats.md), CreateFileA with seven parameters on a path that does not exist, and its result is checked against the one written in the test. D23 refuses a call to a function written with `---`, which an import is not | AA-3.4 |
| CALL-7 | `diag-E0710`, `diag-E0711` | AA-3.4 |
| CALL-9 | `syntax.diagnostics` (e0212: a call in an L0 block) | AA-2.1 |
| CALL-9 | `diag-E0604`: a call through a register, one of type `ptr` added to the case of a `u32` | AA-2.3, AA-3.4 |
| CALL-9 | none for tail calls and variadic imports: a `call` then `ret` is two lines CALL-1 and CALL-2 already test, and the import grammar has no way to write a variable number of arguments | |
| CALL-8 | `native.call.stack-arguments`: five, six and seven parameters, native against the interpreter | AA-3.4 |
| CLOB-1, CLOB-3, CLOB-5 | `native.clobber-kept`: every register outside a callee's `#clobber` holds its value after the call, the fixture `clobbers` and the convention's own set | AA-3.4 |
| CLOB-2 | `diag-E0720` | AA-3.4 |
| CLOB-3 | `diag-E0712`: a block's clobber, a block's pinned register, a callee's clobber, an argument register of a call, a result register and `flags`, each outside `#clobber` | AA-3.4 |
| CLOB-3 | `win64.prologue-saves`: a block that writes RBX, and allocated registers outside `#clobber`, saved and restored | AA-3.5 |
| CLOB-4 | none: the object that defines the function is tested where it is built | |
