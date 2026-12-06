#+build !windows
// Linux (ptrace, DWARF) and macOS come with their ports (docs/QUALITY.md).
package cover

trace :: proc(command: []string, points: []Breakpoint, timeout_ms: u32, allocator := context.allocator) -> (result: Trace, err: Trace_Error) {
	return {}, .Unsupported
}
