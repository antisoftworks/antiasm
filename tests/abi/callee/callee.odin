// The callee side of the ABI probes, built as its own DLL so every call from
// the caller crosses a real unit boundary and cannot be inlined.
//
// An argument probe returns a mask: bit i is set when parameter i arrived
// different from its sentinel. A return probe returns its sentinel.
package abi_callee

import s "../shared"

// ---- "c" convention: scalars ---------------------------------------------

// Four integer registers, then the stack.
@(export) c_int8 :: proc "c" (a, b, c, d, e, f, g, h: i64) -> u64 {
	return s.bit(a == s.I0, 0) | s.bit(b == s.I1, 1) | s.bit(c == s.I2, 2) | s.bit(d == s.I3, 3) |
	       s.bit(e == s.I4, 4) | s.bit(f == s.I5, 5) | s.bit(g == s.I6, 6) | s.bit(h == s.I7, 7)
}

// Four XMM registers, then the stack.
@(export) c_fp8 :: proc "c" (a, b, c, d, e, f, g, h: f64) -> u64 {
	return s.bit(a == s.F0, 0) | s.bit(b == s.F1, 1) | s.bit(c == s.F2, 2) | s.bit(d == s.F3, 3) |
	       s.bit(e == s.F4, 4) | s.bit(f == s.F5, 5) | s.bit(g == s.F6, 6) | s.bit(h == s.F7, 7)
}

// Integer and FP interleaved: Win64 gives each position one slot.
@(export) c_mixed :: proc "c" (a: i32, b: f64, c: i64, d: f32, e: u8, f: f64, g: i16, h: f32) -> u64 {
	return s.bit(a == s.I32, 0) | s.bit(b == s.F0, 1) | s.bit(c == s.I2, 2) | s.bit(d == s.G32, 3) |
	       s.bit(e == s.U8, 4) | s.bit(f == s.F5, 5) | s.bit(g == s.I16, 6) | s.bit(h == s.H32, 7)
}

// Narrow integers, in registers and on the stack.
@(export) c_narrow :: proc "c" (a: u8, b: i8, c: u16, d: i16, e: u8, f: i8, g: u16, h: i16, i: u32, j: i32) -> u64 {
	return s.bit(a == s.U8, 0) | s.bit(b == s.I8, 1) | s.bit(c == s.U16, 2) | s.bit(d == s.I16, 3) |
	       s.bit(e == s.U8, 4) | s.bit(f == s.I8, 5) | s.bit(g == s.U16, 6) | s.bit(h == s.I16, 7) |
	       s.bit(i == s.U32, 8) | s.bit(j == s.I32, 9)
}

// ---- "c" convention: returns ---------------------------------------------

@(export) c_ret_i64 :: proc "c" () -> i64 { return s.I7 }
@(export) c_ret_u8  :: proc "c" () -> u8  { return s.U8 }
@(export) c_ret_i16 :: proc "c" () -> i16 { return s.I16 }
@(export) c_ret_i32 :: proc "c" () -> i32 { return s.I32 }
@(export) c_ret_f32 :: proc "c" () -> f32 { return s.G32 }
@(export) c_ret_f64 :: proc "c" () -> f64 { return s.F7 }
@(export) c_ret_ptr :: proc "c" (p: rawptr) -> rawptr { return rawptr(uintptr(p) + 0x31) }

// ---- "c" convention: aggregates ------------------------------------------
// Each one is passed twice: in a register position and past the fourth slot.

@(export) c_agg_args_small :: proc "c" (a: s.S1, b: s.S2, c: s.S4, d: s.S8, e: s.S1, f: s.S2, g: s.S4, h: s.S8) -> u64 {
	return s.bit(s.same(a, s.s1()), 0) | s.bit(s.same(b, s.s2()), 1) | s.bit(s.same(c, s.s4()), 2) | s.bit(s.same(d, s.s8()), 3) |
	       s.bit(s.same(e, s.s1()), 4) | s.bit(s.same(f, s.s2()), 5) | s.bit(s.same(g, s.s4()), 6) | s.bit(s.same(h, s.s8()), 7)
}

@(export) c_agg_args_odd :: proc "c" (a: s.S3, b: s.S5, c: s.S12, d: s.S16, e: s.S3, f: s.S5, g: s.S12, h: s.S16, i: s.S24, j: s.S24) -> u64 {
	return s.bit(s.same(a, s.s3()), 0) | s.bit(s.same(b, s.s5()), 1) | s.bit(s.same(c, s.s12()), 2) | s.bit(s.same(d, s.s16()), 3) |
	       s.bit(s.same(e, s.s3()), 4) | s.bit(s.same(f, s.s5()), 5) | s.bit(s.same(g, s.s12()), 6) | s.bit(s.same(h, s.s16()), 7) |
	       s.bit(s.same(i, s.s24()), 8) | s.bit(s.same(j, s.s24()), 9)
}

@(export) c_agg_args_fp :: proc "c" (a: s.F2S, b: s.D1S, c: s.D2S, d: s.HFA4, e: s.F2S, f: s.D1S, g: s.D2S, h: s.HFA4) -> u64 {
	return s.bit(s.same(a, s.f2s()), 0) | s.bit(s.same(b, s.d1s()), 1) | s.bit(s.same(c, s.d2s()), 2) | s.bit(s.same(d, s.hfa4()), 3) |
	       s.bit(s.same(e, s.f2s()), 4) | s.bit(s.same(f, s.d1s()), 5) | s.bit(s.same(g, s.d2s()), 6) | s.bit(s.same(h, s.hfa4()), 7)
}

@(export) c_ret_s1  :: proc "c" () -> s.S1  { return s.s1() }
@(export) c_ret_s2  :: proc "c" () -> s.S2  { return s.s2() }
@(export) c_ret_s3  :: proc "c" () -> s.S3  { return s.s3() }
@(export) c_ret_s4  :: proc "c" () -> s.S4  { return s.s4() }
@(export) c_ret_s5  :: proc "c" () -> s.S5  { return s.s5() }
@(export) c_ret_s8  :: proc "c" () -> s.S8  { return s.s8() }
@(export) c_ret_s12 :: proc "c" () -> s.S12 { return s.s12() }
@(export) c_ret_s16 :: proc "c" () -> s.S16 { return s.s16() }
@(export) c_ret_s24 :: proc "c" () -> s.S24 { return s.s24() }
@(export) c_ret_f2s :: proc "c" () -> s.F2S { return s.f2s() }
@(export) c_ret_d1s :: proc "c" () -> s.D1S { return s.d1s() }
@(export) c_ret_d2s :: proc "c" () -> s.D2S { return s.d2s() }

// A hidden return pointer shifts the integer arguments by one slot.
@(export) c_ret_s24_args :: proc "c" (a, b, c, d: i64) -> s.S24 {
	r := s.s24()
	if a != s.I0 { r.a = 0 }
	if b != s.I1 { r.b = 0 }
	if c != s.I2 { r.c = 0 }
	if d != s.I3 { r.a = 1 }
	return r
}

// ---- "c" convention: SIMD ------------------------------------------------

@(export) c_simd_args :: proc "c" (a: s.V4F, b: s.V2D, c: s.V4I, d: s.V4F, e: s.V2D, f: s.V4I) -> u64 {
	return s.bit(s.same(a, s.v4f(0)), 0) | s.bit(s.same(b, s.v2d(1)), 1) | s.bit(s.same(c, s.v4i(2)), 2) |
	       s.bit(s.same(d, s.v4f(3)), 3) | s.bit(s.same(e, s.v2d(4)), 4) | s.bit(s.same(f, s.v4i(5)), 5)
}

@(export) c_simd_mixed :: proc "c" (a: i64, b: s.V4F, c: f64, d: s.V2D, e: i32, f: s.V4F) -> u64 {
	return s.bit(a == s.I0, 0) | s.bit(s.same(b, s.v4f(1)), 1) | s.bit(c == s.F2, 2) |
	       s.bit(s.same(d, s.v2d(3)), 3) | s.bit(e == s.I32, 4) | s.bit(s.same(f, s.v4f(5)), 5)
}

@(export) c_simd256_args :: proc "c" (a: s.V8F, b: i64, c: s.V8F, d: f64, e: s.V8F) -> u64 {
	return s.bit(s.same(a, s.v8f(0)), 0) | s.bit(b == s.I1, 1) | s.bit(s.same(c, s.v8f(2)), 2) |
	       s.bit(d == s.F3, 3) | s.bit(s.same(e, s.v8f(4)), 4)
}

@(export) c_ret_v4f :: proc "c" () -> s.V4F { return s.v4f(7) }
@(export) c_ret_v2d :: proc "c" () -> s.V2D { return s.v2d(7) }
@(export) c_ret_v4i :: proc "c" () -> s.V4I { return s.v4i(7) }
@(export) c_ret_v8f :: proc "c" () -> s.V8F { return s.v8f(7) }

// ---- "vectorcall" --------------------------------------------------------

@(export) vc_int8 :: proc "vectorcall" (a, b, c, d, e, f, g, h: i64) -> u64 {
	return s.bit(a == s.I0, 0) | s.bit(b == s.I1, 1) | s.bit(c == s.I2, 2) | s.bit(d == s.I3, 3) |
	       s.bit(e == s.I4, 4) | s.bit(f == s.I5, 5) | s.bit(g == s.I6, 6) | s.bit(h == s.I7, 7)
}

// vectorcall passes up to six FP/vector values in XMM0-5.
@(export) vc_fp8 :: proc "vectorcall" (a, b, c, d, e, f, g, h: f64) -> u64 {
	return s.bit(a == s.F0, 0) | s.bit(b == s.F1, 1) | s.bit(c == s.F2, 2) | s.bit(d == s.F3, 3) |
	       s.bit(e == s.F4, 4) | s.bit(f == s.F5, 5) | s.bit(g == s.F6, 6) | s.bit(h == s.F7, 7)
}

@(export) vc_mixed :: proc "vectorcall" (a: i32, b: f64, c: i64, d: f32, e: u8, f: f64, g: i16, h: f32) -> u64 {
	return s.bit(a == s.I32, 0) | s.bit(b == s.F0, 1) | s.bit(c == s.I2, 2) | s.bit(d == s.G32, 3) |
	       s.bit(e == s.U8, 4) | s.bit(f == s.F5, 5) | s.bit(g == s.I16, 6) | s.bit(h == s.H32, 7)
}

@(export) vc_simd8 :: proc "vectorcall" (a: s.V4F, b: s.V2D, c: s.V4I, d: s.V4F, e: s.V2D, f: s.V4I, g: s.V4F, h: s.V2D) -> u64 {
	return s.bit(s.same(a, s.v4f(0)), 0) | s.bit(s.same(b, s.v2d(1)), 1) | s.bit(s.same(c, s.v4i(2)), 2) | s.bit(s.same(d, s.v4f(3)), 3) |
	       s.bit(s.same(e, s.v2d(4)), 4) | s.bit(s.same(f, s.v4i(5)), 5) | s.bit(s.same(g, s.v4f(6)), 6) | s.bit(s.same(h, s.v2d(7)), 7)
}

@(export) vc_simd_mixed :: proc "vectorcall" (a: i64, b: s.V4F, c: f64, d: s.V2D, e: i32, f: s.V4F, g: i64, h: s.V4I) -> u64 {
	return s.bit(a == s.I0, 0) | s.bit(s.same(b, s.v4f(1)), 1) | s.bit(c == s.F2, 2) | s.bit(s.same(d, s.v2d(3)), 3) |
	       s.bit(e == s.I32, 4) | s.bit(s.same(f, s.v4f(5)), 5) | s.bit(g == s.I6, 6) | s.bit(s.same(h, s.v4i(7)), 7)
}

@(export) vc_simd256 :: proc "vectorcall" (a: s.V8F, b: i64, c: s.V8F, d: f64, e: s.V8F, f: s.V8F, g: s.V8F, h: s.V8F, i: s.V8F) -> u64 {
	return s.bit(s.same(a, s.v8f(0)), 0) | s.bit(b == s.I1, 1) | s.bit(s.same(c, s.v8f(2)), 2) | s.bit(d == s.F3, 3) |
	       s.bit(s.same(e, s.v8f(4)), 4) | s.bit(s.same(f, s.v8f(5)), 5) | s.bit(s.same(g, s.v8f(6)), 6) |
	       s.bit(s.same(h, s.v8f(7)), 7) | s.bit(s.same(i, s.v8f(8)), 8)
}

@(export) vc_agg :: proc "vectorcall" (a: s.S8, b: s.HFA4, c: s.S16, d: s.HVA4, e: s.D2S) -> u64 {
	return s.bit(s.same(a, s.s8()), 0) | s.bit(s.same(b, s.hfa4()), 1) | s.bit(s.same(c, s.s16()), 2) |
	       s.bit(s.same(d, s.hva4()), 3) | s.bit(s.same(e, s.d2s()), 4)
}

// The control's own symbol (the caller declares it with "c" on purpose). It
// needs a name of its own: two foreign declarations of one symbol with
// different conventions are merged by the compiler into the first one.
@(export) ctl_vc_simd8 :: proc "vectorcall" (a: s.V4F, b: s.V2D, c: s.V4I, d: s.V4F, e: s.V2D, f: s.V4I, g: s.V4F, h: s.V2D) -> u64 {
	return vc_simd8(a, b, c, d, e, f, g, h)
}

@(export) vc_ret_f64  ::proc "vectorcall" () -> f64    { return s.F7 }
@(export) vc_ret_i64  :: proc "vectorcall" () -> i64    { return s.I7 }
@(export) vc_ret_v4f  :: proc "vectorcall" () -> s.V4F  { return s.v4f(9) }
@(export) vc_ret_v2d  :: proc "vectorcall" () -> s.V2D  { return s.v2d(9) }
@(export) vc_ret_v8f  :: proc "vectorcall" () -> s.V8F  { return s.v8f(9) }
@(export) vc_ret_hfa4 :: proc "vectorcall" () -> s.HFA4 { return s.hfa4() }
@(export) vc_ret_hva4 :: proc "vectorcall" () -> s.HVA4 { return s.hva4() }
@(export) vc_ret_s24  :: proc "vectorcall" () -> s.S24  { return s.s24() }
