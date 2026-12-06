#+build !windows
// Linux (ptrace, DWARF) and macOS come with their ports (docs/QUALITY.md).
package cover

import "../debug/pdb"

trace :: proc(command: []string, points: []Breakpoint, procedures: []pdb.Range, timeout_ms: u32, allocator := context.allocator, faults := Faults{}) -> (result: Trace, err: Trace_Error) {
	return {}, .Unsupported
}
