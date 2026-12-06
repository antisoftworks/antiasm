// Exact integers for constant expressions (semantics.md VAL-4): a constant
// is worked out with no limit on its size, and only its result is held to
// its type.
package ir

import "core:math/big"

// core:math/big fails only when it cannot allocate here: every number it is
// given was made by these procedures, and a source of at most 16 MiB cannot
// make one past its limit of digits. Without memory aasm cannot go on.
@(private = "file")
must :: proc(err: big.Error) {
	if err != nil { panic("out of memory while working out a constant") } // cover: off (allocation failure)
}

exact_from :: proc(value: $T) -> ^big.Int {
	r := new(big.Int)
	must(big.int_set_from_integer(r, value))
	return r
}

// digits in base 2, 10 or 16, with no prefix.
exact_parse :: proc(digits: string, base: i8) -> ^big.Int {
	r := new(big.Int)
	must(big.int_atoi(r, digits, base))
	return r
}

exact_add :: proc(a, b: ^big.Int) -> ^big.Int {
	r := new(big.Int)
	must(big.int_add(r, a, b))
	return r
}

exact_sub :: proc(a, b: ^big.Int) -> ^big.Int {
	r := new(big.Int)
	must(big.int_sub(r, a, b))
	return r
}

exact_mul :: proc(a, b: ^big.Int) -> ^big.Int {
	r := new(big.Int)
	must(big.int_mul(r, a, b))
	return r
}

exact_neg :: proc(a: ^big.Int) -> ^big.Int {
	r := new(big.Int)
	must(big.int_neg(r, a))
	return r
}

exact_less :: proc(a, b: ^big.Int) -> bool {
	c, err := big.int_compare(a, b)
	must(err)
	return c < 0
}

exact_text :: proc(a: ^big.Int) -> string {
	s, err := big.int_itoa_string(a)
	must(err)
	return s
}

// The low 64 bits of a, which is from 0 to 2^64-1.
exact_bits :: proc(a: ^big.Int) -> u64 {
	bits, err := big.int_get_u64(a)
	must(err)
	return bits
}
