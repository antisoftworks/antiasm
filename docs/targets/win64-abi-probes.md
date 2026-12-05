# Windows x64 ABI probes: Odin to Odin

Story AA-0.3. Rules and findings: [win64.md](win64.md).

## How they run

```
aasm test abi              # all four builds
aasm test abi.v3-speed     # one of them
build\abi\minimal\abi-caller.exe [FILTER]    # the table of one build, by case
```

The builds are `abi.minimal`, `abi.speed`, `abi.v3-minimal` and `abi.v3-speed` (see Results). The `v3` ones are skipped on a processor without AVX2.

The caller (`tests/abi/caller`) and the callee (`tests/abi/callee`) are separate Odin units. The callee is built as a DLL, and the caller links to it through its import library, so every probed call crosses a real boundary and cannot be inlined. Both are built with the locked compiler: the test refuses a compiler whose SHA-256 is not the one in `toolchain.lock`. Each side is built again only when its sources, the compiler or the flags change.

Every argument carries an asymmetric sentinel: a different value in every position and in every byte, with signs mixed and the top bits of narrow integers set. An argument in the wrong slot, cut short, extended the wrong way, or with its halves swapped therefore never matches. For an argument case the callee returns a mask with one bit per parameter that arrived wrong. For a return case the caller compares the result byte for byte.

The **control** calls a vectorcall callee through a `"c"` declaration and must see the mismatch. It shows that the probes can fail. Its first version did not fail. The generated assembly showed why: the compiler had merged two foreign declarations of the same symbol (finding 2 in win64.md). The control now has a symbol of its own.

## Results

Run on 2026-12-05 on Windows 11 x64, natively, with Odin dev-2026-12 (709b1cf). There were four builds:

- **minimal**: `-o:minimal`
- **speed**: `-o:speed`
- **v3 minimal**: `-o:minimal -microarch:x86-64-v3`
- **v3 speed**: `-o:speed -microarch:x86-64-v3`

All 50 cases pass in all four builds (exit code 0 for each). Lowering details were read from `odin build -build-mode:asm` output: positional slots, by-reference vectors, the hidden return pointer in RCX, HFA and HVA results in XMM0-3, and YMM registers with AVX. Those details are in win64.md.

| case | convention | what | minimal | speed | v3 minimal | v3 speed |
|---|---|---|---|---|---|---|
| c_int8 | c | 8 x i64: RCX RDX R8 R9, then 4 on the stack | pass | pass | pass | pass |
| c_fp8 | c | 8 x f64: XMM0-3, then 4 on the stack | pass | pass | pass | pass |
| c_mixed | c | i32 f64 i64 f32, u8 f64 i16 f32: positional slots | pass | pass | pass | pass |
| c_narrow | c | u8 i8 u16 i16, u8 i8 u16 i16 u32 i32, top bits set | pass | pass | pass | pass |
| c_ret_i64 | c | return i64 (RAX) | pass | pass | pass | pass |
| c_ret_u8 | c | return u8 | pass | pass | pass | pass |
| c_ret_i16 | c | return i16 | pass | pass | pass | pass |
| c_ret_i32 | c | return i32 | pass | pass | pass | pass |
| c_ret_f32 | c | return f32 (XMM0) | pass | pass | pass | pass |
| c_ret_f64 | c | return f64 (XMM0) | pass | pass | pass | pass |
| c_ret_ptr | c | pointer in, pointer out | pass | pass | pass | pass |
| c_agg_args_small | c | structs of 1 2 4 8 bytes, slots 1-4 and 5-8 | pass | pass | pass | pass |
| c_agg_args_odd | c | structs of 3 5 12 16 24 bytes (by reference), slots 1-4 and 5-10 | pass | pass | pass | pass |
| c_agg_args_fp | c | {f32,f32} {f64} {f64,f64} {4 x f32}, slots 1-4 and 5-8 | pass | pass | pass | pass |
| c_ret_s1 | c | return struct of 1 byte | pass | pass | pass | pass |
| c_ret_s2 | c | return struct of 2 bytes | pass | pass | pass | pass |
| c_ret_s3 | c | return struct of 3 bytes | pass | pass | pass | pass |
| c_ret_s4 | c | return struct of 4 bytes | pass | pass | pass | pass |
| c_ret_s5 | c | return struct of 5 bytes, packed {u32,u8} (hidden pointer) | pass | pass | pass | pass |
| c_ret_s8 | c | return struct of 8 bytes | pass | pass | pass | pass |
| c_ret_s12 | c | return struct of 12 bytes (hidden pointer) | pass | pass | pass | pass |
| c_ret_s16 | c | return struct of 16 bytes (hidden pointer) | pass | pass | pass | pass |
| c_ret_s24 | c | return struct of 24 bytes (hidden pointer) | pass | pass | pass | pass |
| c_ret_f2s | c | return {f32,f32} | pass | pass | pass | pass |
| c_ret_d1s | c | return {f64} | pass | pass | pass | pass |
| c_ret_d2s | c | return {f64,f64} (hidden pointer) | pass | pass | pass | pass |
| c_ret_s24_args | c | hidden return pointer, then 4 x i64 (shifted one slot) | pass | pass | pass | pass |
| c_simd_args | c | 6 x 128-bit vectors (4xf32 2xf64 4xi32) | pass | pass | pass | pass |
| c_simd_mixed | c | i64 v4f f64 v2d i32 v4f | pass | pass | pass | pass |
| c_simd256_args | c | 8xf32 i64 8xf32 f64 8xf32 (256-bit) | pass | pass | pass | pass |
| c_ret_v4f | c | return 4 x f32 | pass | pass | pass | pass |
| c_ret_v2d | c | return 2 x f64 | pass | pass | pass | pass |
| c_ret_v4i | c | return 4 x i32 | pass | pass | pass | pass |
| c_ret_v8f | c | return 8 x f32 (256-bit) | pass | pass | pass | pass |
| vc_int8 | vectorcall | 8 x i64: RCX RDX R8 R9, then the stack | pass | pass | pass | pass |
| vc_fp8 | vectorcall | 8 x f64: XMM0-3 by position, then the stack | pass | pass | pass | pass |
| vc_mixed | vectorcall | i32 f64 i64 f32, u8 f64 i16 f32 | pass | pass | pass | pass |
| vc_simd8 | vectorcall | 8 x 128-bit vectors: XMM0-5, then by reference | pass | pass | pass | pass |
| vc_simd_mixed | vectorcall | i64 v4f f64 v2d i32 v4f i64 v4i | pass | pass | pass | pass |
| vc_simd256 | vectorcall | 7 x 256-bit vectors with i64 and f64 between | pass | pass | pass | pass |
| vc_agg | vectorcall | struct 8, HFA {4 x f32}, struct 16, HVA {4 x v4f}, {f64,f64} | pass | pass | pass | pass |
| vc_ret_f64 | vectorcall | return f64 | pass | pass | pass | pass |
| vc_ret_i64 | vectorcall | return i64 | pass | pass | pass | pass |
| vc_ret_v4f | vectorcall | return 4 x f32 (XMM0) | pass | pass | pass | pass |
| vc_ret_v2d | vectorcall | return 2 x f64 (XMM0) | pass | pass | pass | pass |
| vc_ret_v8f | vectorcall | return 8 x f32 (YMM0) | pass | pass | pass | pass |
| vc_ret_hfa4 | vectorcall | return HFA {4 x f32} | pass | pass | pass | pass |
| vc_ret_hva4 | vectorcall | return HVA {4 x v4f} | pass | pass | pass | pass |
| vc_ret_s24 | vectorcall | return struct of 24 bytes | pass | pass | pass | pass |
| control_vc_called_as_c | c caller, vectorcall callee | the mismatch must be detected (mask of the first six non-zero) | pass | pass | pass | pass |

## Not covered yet

- Machine code that AntiASM emits on one side, with each side replaced in turn: preserved registers, stack alignment and shadow space (from the encoder milestone on).
- Unsupported signature classes that must give a diagnostic: these need the language (AntiASM's side).
- Linux (SysV) and macOS (AArch64): when those targets are taken up.
- Win32 `fastcall`: not a target.
