// The program of the PDB line-table tests (src/testing/suite_pdb.odin). They
// build it with the locked compiler at -debug -o:minimal, run it, and check
// the PDB's line table against what it prints: each procedure's address
// relative to the image, one "name rva" line each.
//
// The tests find each procedure here by its "name :: proc" line and its
// closing brace at the start of a line, and every return statement in it must
// have code. Keep that shape when changing this file.
package lines

import "core:fmt"
import win "core:sys/windows"

add :: proc "contextless" (a, b: int) -> int {
	return a + b
}

sum_to :: proc "contextless" (n: int) -> int {
	total := 0
	for i in 1 ..= n {
		total += i
	}
	return total
}

fibonacci :: proc "contextless" (n: int) -> int {
	if n < 2 {
		return n
	}
	return fibonacci(n - 1) + fibonacci(n - 2)
}

sign :: proc "contextless" (n: int) -> string {
	switch {
	case n < 0:
		return "negative"
	case n == 0:
		return "zero"
	}
	return "positive"
}

Point :: struct {
	x, y: f64,
}

scaled :: proc "contextless" (p: Point, by: f64) -> Point {
	return Point{p.x * by, p.y * by}
}

main :: proc() {
	base := uintptr(win.GetModuleHandleW(nil))
	procedures := [?]struct {
		name:    string,
		address: rawptr,
	} {
		{"add", rawptr(add)},
		{"sum_to", rawptr(sum_to)},
		{"fibonacci", rawptr(fibonacci)},
		{"sign", rawptr(sign)},
		{"scaled", rawptr(scaled)},
		{"main", rawptr(main)},
	}
	for p in procedures {
		fmt.printfln("%s %d", p.name, uintptr(p.address) - base)
	}
	// Each is called, so its code is what runs.
	p := scaled({1, 2}, f64(add(1, 1)))
	fmt.printfln("check %d %d %s %v", sum_to(10), fibonacci(10), sign(-3), p)
}
