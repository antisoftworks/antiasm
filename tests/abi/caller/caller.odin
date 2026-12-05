// The caller side of the ABI probes. It calls the callee DLL (built from
// ../callee by `aasm test abi`) with asymmetric sentinels and checks what
// comes back. One table row per case; the exit code is 1 when any case fails.
//
//   caller [FILTER]   run only the cases whose name contains FILTER
package abi_caller

import "core:fmt"
import "core:os"
import "core:strings"
import s "../shared"

// Where `aasm test abi` puts the import library; each build variant names its own.
CALLEE_LIB :: #config(ABI_CALLEE_LIB, "../../../build/abi/minimal/callee.lib")

foreign import callee { CALLEE_LIB }

@(default_calling_convention = "c")
foreign callee {
	c_int8           :: proc(a, b, c, d, e, f, g, h: i64) -> u64 ---
	c_fp8            :: proc(a, b, c, d, e, f, g, h: f64) -> u64 ---
	c_mixed          :: proc(a: i32, b: f64, c: i64, d: f32, e: u8, f: f64, g: i16, h: f32) -> u64 ---
	c_narrow         :: proc(a: u8, b: i8, c: u16, d: i16, e: u8, f: i8, g: u16, h: i16, i: u32, j: i32) -> u64 ---
	c_ret_i64        :: proc() -> i64 ---
	c_ret_u8         :: proc() -> u8 ---
	c_ret_i16        :: proc() -> i16 ---
	c_ret_i32        :: proc() -> i32 ---
	c_ret_f32        :: proc() -> f32 ---
	c_ret_f64        :: proc() -> f64 ---
	c_ret_ptr        :: proc(p: rawptr) -> rawptr ---
	c_agg_args_small :: proc(a: s.S1, b: s.S2, c: s.S4, d: s.S8, e: s.S1, f: s.S2, g: s.S4, h: s.S8) -> u64 ---
	c_agg_args_odd   :: proc(a: s.S3, b: s.S5, c: s.S12, d: s.S16, e: s.S3, f: s.S5, g: s.S12, h: s.S16, i: s.S24, j: s.S24) -> u64 ---
	c_agg_args_fp    :: proc(a: s.F2S, b: s.D1S, c: s.D2S, d: s.HFA4, e: s.F2S, f: s.D1S, g: s.D2S, h: s.HFA4) -> u64 ---
	c_ret_s1         :: proc() -> s.S1 ---
	c_ret_s2         :: proc() -> s.S2 ---
	c_ret_s3         :: proc() -> s.S3 ---
	c_ret_s4         :: proc() -> s.S4 ---
	c_ret_s5         :: proc() -> s.S5 ---
	c_ret_s8         :: proc() -> s.S8 ---
	c_ret_s12        :: proc() -> s.S12 ---
	c_ret_s16        :: proc() -> s.S16 ---
	c_ret_s24        :: proc() -> s.S24 ---
	c_ret_f2s        :: proc() -> s.F2S ---
	c_ret_d1s        :: proc() -> s.D1S ---
	c_ret_d2s        :: proc() -> s.D2S ---
	c_ret_s24_args   :: proc(a, b, c, d: i64) -> s.S24 ---
	c_simd_args      :: proc(a: s.V4F, b: s.V2D, c: s.V4I, d: s.V4F, e: s.V2D, f: s.V4I) -> u64 ---
	c_simd_mixed     :: proc(a: i64, b: s.V4F, c: f64, d: s.V2D, e: i32, f: s.V4F) -> u64 ---
	c_simd256_args   :: proc(a: s.V8F, b: i64, c: s.V8F, d: f64, e: s.V8F) -> u64 ---
	c_ret_v4f        :: proc() -> s.V4F ---
	c_ret_v2d        :: proc() -> s.V2D ---
	c_ret_v4i        :: proc() -> s.V4I ---
	c_ret_v8f        :: proc() -> s.V8F ---
}

@(default_calling_convention = "vectorcall")
foreign callee {
	vc_int8       :: proc(a, b, c, d, e, f, g, h: i64) -> u64 ---
	vc_fp8        :: proc(a, b, c, d, e, f, g, h: f64) -> u64 ---
	vc_mixed      :: proc(a: i32, b: f64, c: i64, d: f32, e: u8, f: f64, g: i16, h: f32) -> u64 ---
	vc_simd8      :: proc(a: s.V4F, b: s.V2D, c: s.V4I, d: s.V4F, e: s.V2D, f: s.V4I, g: s.V4F, h: s.V2D) -> u64 ---
	vc_simd_mixed :: proc(a: i64, b: s.V4F, c: f64, d: s.V2D, e: i32, f: s.V4F, g: i64, h: s.V4I) -> u64 ---
	vc_simd256    :: proc(a: s.V8F, b: i64, c: s.V8F, d: f64, e: s.V8F, f: s.V8F, g: s.V8F, h: s.V8F, i: s.V8F) -> u64 ---
	vc_agg        :: proc(a: s.S8, b: s.HFA4, c: s.S16, d: s.HVA4, e: s.D2S) -> u64 ---
	vc_ret_f64    :: proc() -> f64 ---
	vc_ret_i64    :: proc() -> i64 ---
	vc_ret_v4f    :: proc() -> s.V4F ---
	vc_ret_v2d    :: proc() -> s.V2D ---
	vc_ret_v8f    :: proc() -> s.V8F ---
	vc_ret_hfa4   :: proc() -> s.HFA4 ---
	vc_ret_hva4   :: proc() -> s.HVA4 ---
	vc_ret_s24    :: proc() -> s.S24 ---
}

// The control: a vectorcall callee declared with the wrong convention. "c"
// passes each 128-bit vector by reference, vectorcall expects the first six in
// XMM0-5, so the callee must see them wrong. It proves the probes can fail.
// It calls a symbol of its own: a second declaration of vc_simd8 with another
// convention would be merged into the first by the compiler. vectorcall names
// are decorated with the bytes of their parameters (8 x 16 = 128).
@(default_calling_convention = "c")
foreign callee {
	@(link_name = "ctl_vc_simd8@@128")
	vc_simd8_called_as_c :: proc(a: s.V4F, b: s.V2D, c: s.V4I, d: s.V4F, e: s.V2D, f: s.V4I, g: s.V4F, h: s.V2D) -> u64 ---
}

filter: string
ran, failed: int

// A mask case: the callee's mask must be zero.
mask :: proc(name, conv, what: string, got: u64) {
	report(name, conv, what, got == 0, fmt.tprintf("mask %#x", got))
}

// A return case: the value must equal its sentinel byte for byte.
ret :: proc(name, conv, what: string, got, want: $T) {
	report(name, conv, what, s.same(got, want), fmt.tprintf("got %v, want %v", got, want))
}

report :: proc(name, conv, what: string, ok: bool, detail: string) {
	ran += 1
	if ok {
		fmt.printfln("| %s | %s | %s | pass |", name, conv, what)
	} else {
		failed += 1
		fmt.printfln("| %s | %s | %s | FAIL: %s |", name, conv, what, detail)
	}
}

want :: proc(name: string) -> bool {
	return filter == "" || strings.contains(name, filter)
}

main :: proc() {
	if len(os.args) > 1 { filter = os.args[1] }
	fmt.println("| case | convention | what | result |")
	fmt.println("|---|---|---|---|")

	// "c": scalars
	if want("c_int8") { mask("c_int8", "c", "8 x i64: RCX RDX R8 R9, then 4 on the stack", c_int8(s.I0, s.I1, s.I2, s.I3, s.I4, s.I5, s.I6, s.I7)) }
	if want("c_fp8") { mask("c_fp8", "c", "8 x f64: XMM0-3, then 4 on the stack", c_fp8(s.F0, s.F1, s.F2, s.F3, s.F4, s.F5, s.F6, s.F7)) }
	if want("c_mixed") { mask("c_mixed", "c", "i32 f64 i64 f32, u8 f64 i16 f32: positional slots", c_mixed(s.I32, s.F0, s.I2, s.G32, s.U8, s.F5, s.I16, s.H32)) }
	if want("c_narrow") { mask("c_narrow", "c", "u8 i8 u16 i16, u8 i8 u16 i16 u32 i32, top bits set", c_narrow(s.U8, s.I8, s.U16, s.I16, s.U8, s.I8, s.U16, s.I16, s.U32, s.I32)) }

	// "c": returns
	if want("c_ret_i64") { ret("c_ret_i64", "c", "return i64 (RAX)", c_ret_i64(), s.I7) }
	if want("c_ret_u8") { ret("c_ret_u8", "c", "return u8", c_ret_u8(), s.U8) }
	if want("c_ret_i16") { ret("c_ret_i16", "c", "return i16", c_ret_i16(), s.I16) }
	if want("c_ret_i32") { ret("c_ret_i32", "c", "return i32", c_ret_i32(), s.I32) }
	if want("c_ret_f32") { ret("c_ret_f32", "c", "return f32 (XMM0)", c_ret_f32(), s.G32) }
	if want("c_ret_f64") { ret("c_ret_f64", "c", "return f64 (XMM0)", c_ret_f64(), s.F7) }
	if want("c_ret_ptr") {
		p := rawptr(uintptr(0x7FF0_1234_5678))
		ret("c_ret_ptr", "c", "pointer in, pointer out", c_ret_ptr(p), rawptr(uintptr(p) + 0x31))
	}

	// "c": aggregates by size class, each in a register slot and on the stack
	if want("c_agg_args_small") {
		mask("c_agg_args_small", "c", "structs of 1 2 4 8 bytes, slots 1-4 and 5-8",
			c_agg_args_small(s.s1(), s.s2(), s.s4(), s.s8(), s.s1(), s.s2(), s.s4(), s.s8()))
	}
	if want("c_agg_args_odd") {
		mask("c_agg_args_odd", "c", "structs of 3 5 12 16 24 bytes (by reference), slots 1-4 and 5-10",
			c_agg_args_odd(s.s3(), s.s5(), s.s12(), s.s16(), s.s3(), s.s5(), s.s12(), s.s16(), s.s24(), s.s24()))
	}
	if want("c_agg_args_fp") {
		mask("c_agg_args_fp", "c", "{f32,f32} {f64} {f64,f64} {4 x f32}, slots 1-4 and 5-8",
			c_agg_args_fp(s.f2s(), s.d1s(), s.d2s(), s.hfa4(), s.f2s(), s.d1s(), s.d2s(), s.hfa4()))
	}
	if want("c_ret_s1") { ret("c_ret_s1", "c", "return struct of 1 byte", c_ret_s1(), s.s1()) }
	if want("c_ret_s2") { ret("c_ret_s2", "c", "return struct of 2 bytes", c_ret_s2(), s.s2()) }
	if want("c_ret_s3") { ret("c_ret_s3", "c", "return struct of 3 bytes", c_ret_s3(), s.s3()) }
	if want("c_ret_s4") { ret("c_ret_s4", "c", "return struct of 4 bytes", c_ret_s4(), s.s4()) }
	if want("c_ret_s5") { ret("c_ret_s5", "c", "return struct of 5 bytes, packed {u32,u8} (hidden pointer)", c_ret_s5(), s.s5()) }
	if want("c_ret_s8") { ret("c_ret_s8", "c", "return struct of 8 bytes", c_ret_s8(), s.s8()) }
	if want("c_ret_s12") { ret("c_ret_s12", "c", "return struct of 12 bytes (hidden pointer)", c_ret_s12(), s.s12()) }
	if want("c_ret_s16") { ret("c_ret_s16", "c", "return struct of 16 bytes (hidden pointer)", c_ret_s16(), s.s16()) }
	if want("c_ret_s24") { ret("c_ret_s24", "c", "return struct of 24 bytes (hidden pointer)", c_ret_s24(), s.s24()) }
	if want("c_ret_f2s") { ret("c_ret_f2s", "c", "return {f32,f32}", c_ret_f2s(), s.f2s()) }
	if want("c_ret_d1s") { ret("c_ret_d1s", "c", "return {f64}", c_ret_d1s(), s.d1s()) }
	if want("c_ret_d2s") { ret("c_ret_d2s", "c", "return {f64,f64} (hidden pointer)", c_ret_d2s(), s.d2s()) }
	if want("c_ret_s24_args") {
		ret("c_ret_s24_args", "c", "hidden return pointer, then 4 x i64 (shifted one slot)", c_ret_s24_args(s.I0, s.I1, s.I2, s.I3), s.s24())
	}

	// "c": SIMD
	if want("c_simd_args") {
		mask("c_simd_args", "c", "6 x 128-bit vectors (4xf32 2xf64 4xi32)",
			c_simd_args(s.v4f(0), s.v2d(1), s.v4i(2), s.v4f(3), s.v2d(4), s.v4i(5)))
	}
	if want("c_simd_mixed") {
		mask("c_simd_mixed", "c", "i64 v4f f64 v2d i32 v4f",
			c_simd_mixed(s.I0, s.v4f(1), s.F2, s.v2d(3), s.I32, s.v4f(5)))
	}
	if want("c_simd256_args") {
		mask("c_simd256_args", "c", "8xf32 i64 8xf32 f64 8xf32 (256-bit)",
			c_simd256_args(s.v8f(0), s.I1, s.v8f(2), s.F3, s.v8f(4)))
	}
	if want("c_ret_v4f") { ret("c_ret_v4f", "c", "return 4 x f32", c_ret_v4f(), s.v4f(7)) }
	if want("c_ret_v2d") { ret("c_ret_v2d", "c", "return 2 x f64", c_ret_v2d(), s.v2d(7)) }
	if want("c_ret_v4i") { ret("c_ret_v4i", "c", "return 4 x i32", c_ret_v4i(), s.v4i(7)) }
	if want("c_ret_v8f") { ret("c_ret_v8f", "c", "return 8 x f32 (256-bit)", c_ret_v8f(), s.v8f(7)) }

	// "vectorcall"
	if want("vc_int8") { mask("vc_int8", "vectorcall", "8 x i64: RCX RDX R8 R9, then the stack", vc_int8(s.I0, s.I1, s.I2, s.I3, s.I4, s.I5, s.I6, s.I7)) }
	if want("vc_fp8") { mask("vc_fp8", "vectorcall", "8 x f64: XMM0-3 by position, then the stack", vc_fp8(s.F0, s.F1, s.F2, s.F3, s.F4, s.F5, s.F6, s.F7)) }
	if want("vc_mixed") { mask("vc_mixed", "vectorcall", "i32 f64 i64 f32, u8 f64 i16 f32", vc_mixed(s.I32, s.F0, s.I2, s.G32, s.U8, s.F5, s.I16, s.H32)) }
	if want("vc_simd8") {
		mask("vc_simd8", "vectorcall", "8 x 128-bit vectors: XMM0-5, then by reference",
			vc_simd8(s.v4f(0), s.v2d(1), s.v4i(2), s.v4f(3), s.v2d(4), s.v4i(5), s.v4f(6), s.v2d(7)))
	}
	if want("vc_simd_mixed") {
		mask("vc_simd_mixed", "vectorcall", "i64 v4f f64 v2d i32 v4f i64 v4i",
			vc_simd_mixed(s.I0, s.v4f(1), s.F2, s.v2d(3), s.I32, s.v4f(5), s.I6, s.v4i(7)))
	}
	if want("vc_simd256") {
		mask("vc_simd256", "vectorcall", "7 x 256-bit vectors with i64 and f64 between",
			vc_simd256(s.v8f(0), s.I1, s.v8f(2), s.F3, s.v8f(4), s.v8f(5), s.v8f(6), s.v8f(7), s.v8f(8)))
	}
	if want("vc_agg") {
		mask("vc_agg", "vectorcall", "struct 8, HFA {4 x f32}, struct 16, HVA {4 x v4f}, {f64,f64}",
			vc_agg(s.s8(), s.hfa4(), s.s16(), s.hva4(), s.d2s()))
	}
	if want("vc_ret_f64") { ret("vc_ret_f64", "vectorcall", "return f64", vc_ret_f64(), s.F7) }
	if want("vc_ret_i64") { ret("vc_ret_i64", "vectorcall", "return i64", vc_ret_i64(), s.I7) }
	if want("vc_ret_v4f") { ret("vc_ret_v4f", "vectorcall", "return 4 x f32 (XMM0)", vc_ret_v4f(), s.v4f(9)) }
	if want("vc_ret_v2d") { ret("vc_ret_v2d", "vectorcall", "return 2 x f64 (XMM0)", vc_ret_v2d(), s.v2d(9)) }
	if want("vc_ret_v8f") { ret("vc_ret_v8f", "vectorcall", "return 8 x f32 (YMM0)", vc_ret_v8f(), s.v8f(9)) }
	if want("vc_ret_hfa4") { ret("vc_ret_hfa4", "vectorcall", "return HFA {4 x f32}", vc_ret_hfa4(), s.hfa4()) }
	if want("vc_ret_hva4") { ret("vc_ret_hva4", "vectorcall", "return HVA {4 x v4f}", vc_ret_hva4(), s.hva4()) }
	if want("vc_ret_s24") { ret("vc_ret_s24", "vectorcall", "return struct of 24 bytes", vc_ret_s24(), s.s24()) }

	// Control: a convention mismatch must be seen in the first six vectors.
	if want("control_vc_called_as_c") {
		got := vc_simd8_called_as_c(s.v4f(0), s.v2d(1), s.v4i(2), s.v4f(3), s.v2d(4), s.v4i(5), s.v4f(6), s.v2d(7))
		report("control_vc_called_as_c", "c caller, vectorcall callee", "the mismatch must be detected (mask of the first six non-zero)",
			got & 0x3F != 0, fmt.tprintf("mask %#x: the mismatch went unseen", got))
	}

	fmt.printfln("\n%d cases, %d failed", ran, failed)
	if ran == 0 {
		fmt.eprintln("no case matches the filter")
		os.exit(2)
	}
	os.exit(1 if failed > 0 else 0)
}
