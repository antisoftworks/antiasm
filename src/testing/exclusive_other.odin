#+build !windows
// Running programs, and so line coverage, comes with each target's
// qualification (docs/PLAN.md, M11 to M13); until then nothing is held open.
package testing

@(private)
open_exclusive :: proc(path: string) -> (handle: rawptr, ok: bool) {
	return
}

@(private)
close_exclusive :: proc(handle: rawptr) {}
