#+build !windows, !amd64
package testing

// Native calls on this target come with its qualification.
call_returning_u32 :: proc(code: []byte) -> (value: u32, ok: bool) {
	return
}

call_with_four :: proc(code: []byte, args: [4]u64) -> (value: u64, ok: bool) {
	return
}

call_at :: proc(code: []byte, entry: int, addresses: []Address, args: [4]u64) -> (value: u64, ok: bool) {
	return
}

system_checksum :: proc(image: []byte) -> (sum: u32, ok: bool) {
	return
}

@(private)
forbid_dynamic_code :: proc() -> bool {
	return false
}
