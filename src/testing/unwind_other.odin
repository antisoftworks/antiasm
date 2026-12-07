#+build !windows, !amd64
package testing

// Windows' reading of unwind data, there only on Windows x64.
Unwind_Entry :: struct {
	begin, end, unwind_info: u32,
}

Unwound :: struct {
	found:    bool,
	entry:    Unwind_Entry,
	base:     u64,
	rip, rsp: u64,
}

Mapped_Image :: struct {
	base: u64,
}

map_image :: proc(path: string) -> (image: Mapped_Image, ok: bool) {
	return
}

unmap_image :: proc(image: Mapped_Image) {}

unwind_at :: proc(image: Mapped_Image, rva: u32, stack: []u64) -> (out: Unwound) {
	return
}
