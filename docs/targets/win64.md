# Windows x64

What AntiASM relies on for Windows x64. The calling-convention evidence is in [win64-abi-probes.md](win64-abi-probes.md). Opcode coverage is added here as the encoder grows.

## The compiler this is measured against

Odin dev-2026-12 (709b1cf510c95f4890976aae2f57e06e2efde230), the one in `toolchain.lock`. A refresh of the compiler invalidates everything below until the probes have run again (docs/building.md).

## What Odin's December 2026 newsletter says

Source: [Odin newsletter, December 2026](https://odin-lang.org/news/newsletter-2026-12/), read on 2026-12-05.

Under "Odin release highlights", one point covers calling conventions. In short: the ABI now matches MSVC and clang, with `proc "vectorcall"`, an MSVC-compatible Win32 `fastcall`, and SIMD vectors passed correctly on SysV and Win64.

Nothing else in the newsletter covers SIMD passing, Win64, vectorcall, fastcall, the `"c"` convention or aggregates by value. It gives no rules and no examples. So the rules below come from Microsoft's documentation of the x64 and vectorcall conventions.

What the probes can and cannot show: both sides are Odin, built by one compiler, so a pass shows that Odin agrees with itself. An error made the same way on both sides goes unseen. Agreement with MSVC is shown here only by reading the compiler's generated code (`odin build -build-mode:asm`) against Microsoft's documentation. It is not proven by a run against independently produced code. That comes when AntiASM's encoder replaces one side.

- **SIMD passing on Win64.** The newsletter says it is now correct. The generated code for `"c"` agrees with the documentation: 128-bit and 256-bit vectors go by reference in the parameter's slot, and a 128-bit result comes back in XMM0. 256-bit results have been checked only from Odin to Odin.
- **vectorcall.** The newsletter says it is new or now MSVC-compatible. The generated code agrees with the documented positional rules: vectors and HVAs in XMM0-5 or YMM0-5, HVA and HFA results in XMM0-3, and symbol decoration `name@@bytes`. There is one condition: 256-bit vectors take YMM registers only when AVX is enabled for the build.
- **fastcall.** The newsletter's change is to Win32 (x86) `fastcall`. On x64 MSVC treats `__fastcall` as the default x64 convention. AntiASM does not target Win32, so `fastcall` is not probed. It would be probed only if Win32 ever became a target.

## Calling conventions AntiASM uses with Odin

- Exported kernels use an explicit `"c"` or `"vectorcall"` convention and fixed-width types (docs/handoff/TOOLCHAIN.md). Odin's own convention, `context`, slices, unions and allocators stay inside Odin.
- `"c"` on Win64 has four positional slots: RCX, RDX, R8, R9 for integers and pointers, XMM0-3 for floats. Each position uses exactly one slot, whatever kind the other positions are. From the fifth position on, arguments go on the stack after 32 bytes of shadow space. Aggregates of 1, 2, 4 or 8 bytes are passed by value in their slot. Every other size, and every vector, is passed by reference to a copy the caller makes. Aggregate results of 1, 2, 4 or 8 bytes come back in RAX, even when they hold floats (`{f32,f32}` and `{f64}` were seen in RAX in the generated code). Larger ones are written through a hidden pointer that the caller passes in RCX, which pushes every argument one slot to the right, and RAX returns that pointer. Only scalar floats and 128-bit vectors come back in XMM0.
- `"vectorcall"` keeps the same positional integer slots, but floats, vectors and HVAs may use XMM0-5 or YMM0-5. Vectors past the sixth go by reference. HVA and HFA results come back in XMM0-3. The symbol is decorated as `name@@N`, where N is the bytes of the parameters, so a foreign declaration from AntiASM must link to the decorated name.

## Lowering

src/target/x64/win64 lowers the IR's first slice (D19) to x64 instructions. It is the same for `"c"`, `"win64"` and `"vectorcall"`, because the slice only has integers and `ptr`, and all three conventions pass those the same way.

- Parameters 1 to 4 arrive in RCX, RDX, R8 and R9, at their own width. The result goes back in RAX, also at its own width. Win64 leaves the bits above that width undefined, so the code never reads them. `win64.native` checks this by calling each lowered function from Odin with noise above every argument's width and comparing the result with the interpreter. The code is the assembly's (below), so its callers run their callees natively too, through the `call rel32` it resolved. That proves the caller's side, with arguments in RCX to R9, the result from RAX and values kept across the call. `win64.probe` points the callers of probe.aasm at an Odin function outside AntiASM, through a thunk of its own as a call to an import goes: `jmp [rip + 0]` and the function's address, the rel32 of the call written by the test as a linker would. It checks that RSP is 8 below a multiple of 16 on entry, reads its narrow arguments at their own widths with noise above them, and writes all 32 bytes of shadow space. A caller with the wrong frame parity fails it, and one that leaves no shadow space crashes.
- Allocation is simple, because the slice has no branches: each virtual register keeps one x64 register for the whole function.
  - A function that calls nothing keeps its parameters where they arrive and builds its result in RAX. Its other registers take the volatile registers left free (RAX, RCX, RDX, R8, R9 and R10, so the argument registers a function does not use as well), and only then the nonvolatile ones.
  - A function that calls keeps every value in the nonvolatile registers: RBX, RSI, RDI, R12 to R15, then RBP.
  - R11 is never allocated. It holds a 64-bit immediate that `add` or `sub` cannot take as a sign-extended imm32.
- The prologue pushes the nonvolatile registers the function uses. A function that calls then subtracts 32 or 40 from RSP, whichever leaves RSP a multiple of 16 with the 32-byte shadow space below the return address. Each `ret` undoes this in reverse order: `add rsp`, the pops, `ret`. These are the shapes Windows unwind data describes. `win64.stack` follows RSP through every lowered function from its instructions alone.
- A call moves its arguments into RCX to R9 at the callee's parameter widths. After the call, the result is copied from RAX into the destination register.
- Two operations stay symbolic in the lowering and become code in the assembly. `Call` names its callee by index. `Trap` comes after an `add.trap` or `sub.trap` and names the flag it reads: OF for a signed type, CF for an unsigned type or `ptr`.
- Not lowered yet, each one E0905 when lowered (D20): a register of a float or vector type, a fifth parameter (Win64 passes it on the stack), a second result (Win64 returns one, in RAX), and a function needing more registers than are free (spilling). Since AA-3.2.1 also any operation M3 added to the IR (everything but `mov`, `add`, `sub`, `call` and `ret`: `mul`, `div`, `rem`, `neg`, the logic, shift and rotate operations, `movzx`, `movsx`, `trunc`, `bitcast`, `setCC`, `trap`, `jmp`, `jz`, `jnz` and every `jCC`), named as its line writes it (`jg in the Win64 lowering`, tests/fixtures/win64/rejected/operations); M3's x64 stories lower them. The cases are in tests/fixtures/win64/rejected (`win64.rejects`).

## Assembly

`win64.assemble` (src/target/x64/win64/assemble.odin) puts the lowered functions of a module into one piece of code, one after the other, every instruction encoded by `x64.encode`.

- A `Call` is `call rel32` (`E8 cd`). A call to a function with a body in the module is resolved: its rel32 reaches the callee's first byte. A call to a function without one (written with `---`) holds zero and is returned as a fixup, the offset of its rel32 and the callee's index, for the linker to fill, through the import's thunk when the callee is an import.
- A `Trap` is `jo rel32` for OF or `jb rel32` for CF (`0F 80 cd`, `0F 82 cd`), to a `ud2` (`0F 0B`) of its own. The UD2s of a function follow its last instruction, in the order of their checks, so no path falls into them: only their jump reaches each one. Each comes back as a trap site, its offset, the function and the span of the `.trap` operation.
- `win64.assemble` reads every case of tests/fixtures/win64 back with the decoder against its NAME.code: each instruction at its offset with its bytes, the offset each rel32 reaches, the fixups and the trap sites. It also checks that every resolved call reaches the first byte of a function, that every jump reaches a UD2 of its own function after its last `ret`, and that one jump reaches each UD2. `assemble` gives no code and a `Failure` for an instruction the encoder refuses (named by its function and operation) or for more code than a rel32 reaches across (2 GiB); the test makes both happen.

### How overflow shows natively (ERR-4)

A `.trap` operation whose result does not fit its type stops the program on the UD2 of that operation: the processor raises #UD, and Windows reports `STATUS_ILLEGAL_INSTRUCTION` (0xC000001D) at that UD2's address. As each check has its own UD2, the address names the operation, and the trap site gives the function and the span; that is what the fault report of AA-6.2 will read. The destination register already holds the wrapped result at that point, but nothing reads it: the trap ends the run (ERR-2 holds for what a program can observe).

`INTO`, the instruction made for this, is invalid in 64-bit mode, and one shared UD2 per function would lose which operation trapped. A call to a runtime routine would need a runtime and a frame at every check. The jump's cost when not taken is not measured yet; that comes with the benchmark harness (M7).

`win64.traps` runs every function of tests/fixtures/win64/traps.aasm natively, `add.trap` and `sub.trap` at each integer type, two checks in one function and one with a 64-bit immediate, with operands at and past the edges of each type's range and noise above their width: 3107 runs give the interpreter's result and 943 stop on the UD2 of the operation where the interpreter traps. The test catches the illegal instruction with a vectored exception handler that returns from the function (each is a leaf without a frame); a jump on the wrong flag, or a `ret` in place of the UD2, fails it.

## Entry

`win64.entry` (src/target/x64/win64/entry.odin) gives the code Windows starts a program at, a fixed sequence that `win64.entry` checks against `x64.encode` and `unwind_info`. It calls the module's `#entry` function, which takes nothing and returns a `u32` (language.md), and passes that `u32` to `kernel32!ExitProcess`:

| Bytes | Instruction | |
|---|---|---|
| `48 83 EC 28` | `sub rsp, 40` | Windows enters 8 below a multiple of 16; 40 leaves RSP aligned at both calls, with 32 bytes of shadow space |
| `E8 cd` | `call main` | the rel32 at offset 5, for the image to resolve |
| `89 C1` | `mov ecx, eax` | the whole `u32` is defined, so no extension is needed |
| `FF 15 cd` | `call [rip + slot]` | ExitProcess's import slot, the disp32 at offset 0xD |
| `0F 0B` | `ud2` | ExitProcess does not return; nothing runs past it |

The stub has unwind data: its `sub rsp, 40` is one `UWOP_ALLOC_SMALL`, so a walk of the stack from main goes through the stub to Windows. `win64.entry.runs` builds tests/fixtures/win64/entry.aasm into a program, Windows runs it, and its exit code is main's `0x12345678`, all 32 bits, as the interpreter has it. `win64.entry.lookup` has the loader map the program (`LoadLibraryExW` with `DONT_RESOLVE_DLL_REFERENCES`, which runs nothing of it), and `RtlLookupFunctionEntry` finds the stub's entry from its first, an inner and its last byte, and none in main or past the stub; `RtlVirtualUnwind` then gives the caller's RIP and RSP + 8 from the first byte (before the prologue ran) and RSP + 48 from where main returns to. Without the Exception directory, or with an allocation of 32 in the unwind code, it fails.

## Unwind data

`win64.unwind_info` (unwind.odin) writes the UNWIND_INFO of a prologue given as its steps, each a push of a 64-bit register (`UWOP_PUSH_NONVOL`) or an allocation of 8 to 128 bytes (`UWOP_ALLOC_SMALL`), with the offset where each ends: version 1, no flags, no frame register, the codes last step first and padded to an even count ([x64 exception handling](https://learn.microsoft.com/cpp/build/exception-handling-x64)). These are the prologues the lowering gives. A step the format cannot say (an end not after the one before or past 255, a register narrower than 64 bits, another allocation, no op) gives nothing. `win64.unwind` checks the bytes of four prologues and the eight refusals. Unwind data for the lowered functions, larger allocations (`UWOP_ALLOC_LARGE`) and saved registers in a frame come with M3.

## Found by the probes (Odin-specific)

1. **256-bit vectors need AVX in the build.** With the default micro-architecture, Odin passes a `#simd[8]f32` vectorcall parameter as two XMM registers, using two positions. With `-microarch:x86-64-v3` it uses one YMM register, which is what Microsoft documents (seen in the generated code, not yet run against non-Odin code). Odin to Odin, both work. To interoperate with MSVC or clang, or with AntiASM's own emitted code, a 256-bit vectorcall interface must be built with AVX enabled.
2. **One foreign symbol, one convention.** Two `foreign` declarations of the same link name with different conventions are merged silently: the second declaration is called with the first one's convention. AntiASM-generated bindings must declare each symbol once. The probes' control case uses its own symbol for this reason.

Both observations are recorded against dev-2026-12. They are checked again on every compiler refresh.

## Opcode coverage

The table is src/target/x64/table.odin. Each form cites its row of the Intel SDM, volume 2, revision 325383-093 (the PDF 325383-093-sdm-vol-2abcd.pdf of 2026-09-24, the current one on [Intel's SDM page](https://www.intel.com/content/www/us/en/developer/articles/technical/intel-sdm.html) when read on 2026-12-06): the Opcode and Instruction columns, which `tables.cite-matches-encoding` reads again against the encoding. Every form has byte-exact fixtures in tests/fixtures/x64/forms, with every register of each register operand (`x64.forms`).

| Mnemonic | Forms | Flags |
|---|---|---|
| `mov` | r/m8..r/m64 from a register, a store (`88`, `89`); r8..r64 from r/m of their width, a load (`8A`, `8B`); r8..r32 from an immediate of their width (`B0+`, `B8+`); r/m8..r/m32 from an immediate of their width (`C6 /0`, `C7 /0`); r/m64 from a sign-extended imm32 (`REX.W C7 /0`); r64 from an imm64 (`REX.W B8+`) | none |
| `lea` | r16..r64 from the address of m, which is not accessed (`8D`) | none |
| `add`, `sub` | r/m from a register (`00`/`01`, `28`/`29`); a register from r/m (`02`/`03`, `2A`/`2B`); r/m from a sign-extended imm8 (`83`); AL/AX/EAX/RAX from an immediate (`04`/`05`, `2C`/`2D`); r/m8..r/m64 from an immediate (`80`, `81`) | OF, SF, ZF, AF, CF, PF from the result |
| `push`, `pop` | r64 (`50+`, `58+`) | none |
| `call` | rel32, from the end of the call (`E8 cd`); r/m64 (`FF /2`) | none |
| `ret` | near (`C3`) | none |
| `jo`, `jb` | rel32, from the end of the jump (`0F 80 cd`, `0F 82 cd`), when OF or CF is set | none, reads OF or CF |
| `ud2` | (`0F 0B`): raises #UD | none |

- `encode` takes the shortest form of an instruction, and of two as short the first in the table, so `add eax, 1` is `83 C0 01` and `add eax, 1000` is `05 E8 03 00 00` (tests/fixtures/x64/select.hex). It never changes the instruction: `mov rax, 5` stays a 64-bit move (`48 C7 C0 05 00 00 00`), not `mov eax, 5`. Nor does it choose a width the operands do not give: memory beside an immediate needs its width (`mov dword [rcx], 5`), or it is `Ambiguous_Width`.
- An r/m operand is a register of its width, or memory: `x64.Memory`, `[base + index*scale + disp]` with 64-bit registers, either of them absent, a scale of 1, 2, 4 or 8 with an index, and a displacement from -2^31 to 2^31-1; or `x64.Rip_Relative`, `[rip + disp32]`. Both carry the width they access (0 when the form decides) and the alignment known of the address, as known zero low bits (semantics.md ALN-2). The encoder gives the shortest ModRM, SIB and displacement (SDM vol. 2, 2.1.5, tables 2-2 and 2-3): no displacement for 0, a disp8 for -128 to 127, else a disp32. RSP and R12 as a base take a SIB, RBP and R13 a disp8 of 0, an index with no base a disp32, and `[disp32]` alone a SIB with neither (the 64-bit `mod 00 rm 101` is RIP-relative). tests/fixtures/x64/addressing.hex has every shape; `x64.addressing.every` encodes and decodes every base, index, scale and displacement edge; `x64.addressing.native` runs `lea` of each shape of the fixture and compares the address with base + index*scale + disp mod 2^64 (INT-6); `x64.memory.native` runs every memory form of `mov`, `add` and `sub` against a buffer and checks the bytes it reads and writes (MEM-3).
- Alignment (semantics.md ALN-1, ALN-4): every form of the table takes any address. A form records the alignment its memory operand must be known to have (`align`, in zero bits; none needs any yet), and the encoder refuses an operand not known to have it as `Unaligned`, the code E0421 will report, so an aligned-only instruction such as `movdqa` can never fault natively once it is in the table. `x64.alignment` checks both.
- Refused: AH, CH, DH or BH beside a register or memory that needs REX (SPL to DIL, R8B to R15B, R8 to R15 as a base or index); operands of different widths; immediates that fit no form, such as `add rax, 0x80000000`; 32-bit `push` and `pop`; memory x64 cannot address in 64-bit mode (`Address`: RSP as an index, a scale of 3, registers narrower than 64 bits, which take the address-size prefix); `lea` of a register.
- The decoder, src/target/x64/decode, is written from the SDM's chapter 2 and opcode rows, not from this table, and is the encoder's oracle in CI (D8). It reads the rows of these opcodes with register, immediate, memory and rel32 operands, at every operand size the prefixes give (so also `push r16`, `mov [rip + 8], eax`), memory in every 64-bit addressing of ModRM and SIB, also the longer encodings the encoder does not give (`8B 40 00` is `mov eax, [rax]`), and `ud2` whatever its prefixes. The address-size prefix `67`, `lea` of a register, and near `call`, `ret`, `jo` and `jb` with `66` and no REX.W, where Intel and AMD processors differ, are `Not_Decoded`. Fixtures write a rel32 as `next+N`, `next` being the end of the instruction. `x64.decode.round-trip` decodes every line of every x64 fixture back to the instruction it names. Beside it, `decode.extent` gives the length of any instruction of the one-byte, two-byte and three-byte maps (appendix A) where a conditional jump goes, whether it goes on, jumps, calls, jumps to an address it reads or stops, and where a `[rip + disp32]` displacement sits, for `aasm cover`'s branches and the code it moves; VEX, EVEX, XOP, 3DNow!, LOOP, JRCXZ, XBEGIN and XABORT, and jumps or calls with `66` are `Not_Decoded`; EXTRQ and INSERTQ are read with their two immediates. `x64.decode.extent` checks each shape, the refusals, and that every proper start of an instruction is `Truncated`.
- No form writes DF or MXCSR (FLAG-5, `tables.no-control-state`). Each form's flags are checked against the SDM and, natively, against the processor (FLAG-2, `tables.flags-per-form`).
