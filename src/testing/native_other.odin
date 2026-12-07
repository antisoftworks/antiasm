#+build !windows, !amd64
package testing

// Native calls on this target come with its qualification.
call_returning_u32 :: proc(code: []byte) -> (value: u32, ok: bool) {
	return
}

call_at :: proc(code: []byte, entry: int, args: [4]u64) -> (value: u64, fault: Fault, ok: bool) {
	return 0, {0, -1}, false
}

// What stops a function call_at runs: an exception's code, and where.
Fault :: struct {
	code: u32,
	at:   int,
}

system_checksum :: proc(image: []byte) -> (sum: u32, ok: bool) {
	return
}

@(private)
forbid_dynamic_code :: proc() -> bool {
	return false
}
