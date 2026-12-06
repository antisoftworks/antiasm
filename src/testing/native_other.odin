#+build !windows, !amd64
package testing

// Native calls on this target come with its qualification.
call_returning_u32 :: proc(code: []byte) -> (value: u32, ok: bool) {
	return
}

system_checksum :: proc(image: []byte) -> (sum: u32, ok: bool) {
	return
}

@(private)
forbid_dynamic_code :: proc() -> bool {
	return false
}
