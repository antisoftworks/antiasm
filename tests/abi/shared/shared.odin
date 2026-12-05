// Types and sentinels shared by the two sides of the ABI probes.
//
// Every value is different from every other one, in every byte, so a
// parameter that arrives in the wrong slot, is truncated, is widened with the
// wrong extension, or has its halves swapped never matches by chance.
package abi_shared

// Integer sentinels: a distinct byte pattern per position.
I0 :: i64(0x1122_3344_5566_7701)
I1 :: i64(0x2132_4354_6576_8702)
I2 :: i64(0x3142_5364_7586_9703)
I3 :: i64(0x4152_6374_8596_A704)
I4 :: i64(0x5162_7384_95A6_B705)
I5 :: i64(0x6172_8394_A5B6_C706)
I6 :: i64(0x7182_93A4_B5C6_D707)
I7 :: i64(-0x0E1D_2C3B_4A59_6879)

// Floating-point sentinels: not integers, not symmetric, signs mixed.
F0 :: f64(1.0625)
F1 :: f64(-2.1875)
F2 :: f64(3.40625)
F3 :: f64(-4.578125)
F4 :: f64(5.6953125)
F5 :: f64(-6.80859375)
F6 :: f64(7.919921875)
F7 :: f64(-8.0302734375)

// Narrow sentinels with the top bit set, to catch the wrong extension.
U8  :: u8(0xA5)
I8  :: i8(-0x5B)
U16 :: u16(0xB4C3)
I16 :: i16(-0x3C4B)
U32 :: u32(0xC3D2_E1F0)
I32 :: i32(-0x2D1E_0F01)
G32 :: f32(-9.140625)
H32 :: f32(10.2578125)

// Aggregates, one per Win64 size class.
S1  :: struct { a: u8 }
S2  :: struct { a: u8, b: u8 }
S3  :: struct { a, b, c: u8 }
S4  :: struct { a: u16, b: u16 }
S5  :: struct #packed { a: u32, b: u8 }
S8  :: struct { a: u32, b: u32 }
S12 :: struct { a, b, c: u32 }
S16 :: struct { a, b: u64 }
S24 :: struct { a, b, c: u64 }
F2S :: struct { a, b: f32 }        // 8 bytes of floats
D1S :: struct { a: f64 }           // one double
D2S :: struct { a, b: f64 }        // 16 bytes of doubles
HVA4 :: struct { a, b, c, d: #simd[4]f32 } // homogeneous vector aggregate
HFA4 :: struct { a, b, c, d: f32 }  // homogeneous float aggregate

V4F  :: #simd[4]f32
V2D  :: #simd[2]f64
V4I  :: #simd[4]i32
V8F  :: #simd[8]f32

s1  :: proc "contextless" () -> S1  { return {0xA7} }
s2  :: proc "contextless" () -> S2  { return {0xB1, 0x2C} }
s3  :: proc "contextless" () -> S3  { return {0xC1, 0x3D, 0x5E} }
s4  :: proc "contextless" () -> S4  { return {0xD1E2, 0x1F2A} }
s5  :: proc "contextless" () -> S5  { return {0xE1F2_0314, 0x9B} }
s8  :: proc "contextless" () -> S8  { return {0xF102_1324, 0x3546_5768} }
s12 :: proc "contextless" () -> S12 { return {0x0A1B_2C3D, 0x4E5F_6071, 0x8293_A4B5} }
s16 :: proc "contextless" () -> S16 { return {0x1A2B_3C4D_5E6F_7081, 0x92A3_B4C5_D6E7_F809} }
s24 :: proc "contextless" () -> S24 { return {0x0102_0304_0506_0708, 0x1112_1314_1516_1718, 0xA1A2_A3A4_A5A6_A7A8} }
f2s :: proc "contextless" () -> F2S { return {G32, H32} }
d1s :: proc "contextless" () -> D1S { return {F6} }
d2s :: proc "contextless" () -> D2S { return {F2, F7} }
hfa4 :: proc "contextless" () -> HFA4 { return {1.5, -2.25, 3.125, -4.0625} }

v4f :: proc "contextless" (k: f32) -> V4F { return {1.5 + k, -2.25 - k, 3.125 + k, -4.0625 - k} }
v2d :: proc "contextless" (k: f64) -> V2D { return {F0 + k, F5 - k} }
v4i :: proc "contextless" (k: i32) -> V4I { return {0x1A2B_3C4D + k, -0x2B3C_4D5E - k, 0x3C4D_5E6F + k, -0x4D5E_6F70 - k} }
v8f :: proc "contextless" (k: f32) -> V8F { return {1.5 + k, -2.5 - k, 3.5 + k, -4.5 - k, 5.25 + k, -6.25 - k, 7.75 + k, -8.75 - k} }
hva4 :: proc "contextless" () -> HVA4 { return {v4f(10), v4f(20), v4f(30), v4f(40)} }

// Bytewise equality, so padding-free aggregates and vectors compare exactly.
same :: proc "contextless" (a, b: $T) -> bool {
	a, b := a, b
	x := transmute([size_of(T)]u8)a
	y := transmute([size_of(T)]u8)b
	return x == y
}

// Bit i of a mask is set when parameter i arrived wrong.
bit :: proc "contextless" (ok: bool, i: uint) -> u64 {
	return 0 if ok else u64(1) << i
}
