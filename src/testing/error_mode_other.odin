#+build !windows
// Running programs comes with each target's qualification (docs/PLAN.md, M11
// to M13).
package testing

@(private)
started_error_mode :: proc(exe: string) -> (quiet, kept: bool) {
	return
}
