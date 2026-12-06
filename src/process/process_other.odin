#+build !windows
// Running programs comes with each target's qualification (docs/PLAN.md, M11
// to M13).
package process

Result :: struct {
	code:      int,
	output:    string,
	timed_out: bool,
}

run :: proc(command: []string, timeout_ms: u32, allocator := context.allocator, directory := "") -> (result: Result, ok: bool) {
	return
}
