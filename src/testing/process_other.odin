#+build !windows
// Running programs for tests comes with each target's qualification
// (docs/PLAN.md, M11 to M13).
package testing

Result :: struct {
	code:      int,
	output:    string,
	timed_out: bool,
}

run_program :: proc(command: []string, timeout_ms: u32, allocator := context.allocator) -> (result: Result, ok: bool) {
	return
}
