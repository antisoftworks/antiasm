#+build windows amd64
// Windows' own reading of an image's unwind data, the oracle for the PE
// writer's .pdata and .xdata and for win64's UNWIND_INFO: the image mapped by
// the loader, its functions found by RtlLookupFunctionEntry, and a frame
// unwound by RtlVirtualUnwind.
package testing

import win "core:sys/windows"

foreign import unwind_kernel32 "system:Kernel32.lib"

@(private = "file", default_calling_convention = "system")
foreign unwind_kernel32 {
	LoadLibraryExW :: proc(name: win.LPCWSTR, file: win.HANDLE, flags: win.DWORD) -> win.HMODULE ---
	FreeLibrary :: proc(module: win.HMODULE) -> win.BOOL ---
	RtlLookupFunctionEntry :: proc(pc: u64, image_base: ^u64, history: rawptr) -> ^Unwind_Entry ---
	RtlVirtualUnwind :: proc(handler_type: u32, image_base, pc: u64, entry: ^Unwind_Entry, ctx: ^win.CONTEXT, handler_data: ^rawptr, establisher_frame: ^u64, pointers: rawptr) -> rawptr ---
}

// Map the image and its sections, but run nothing of it and load none of
// its imports (winbase.h).
@(private = "file")
DONT_RESOLVE_DLL_REFERENCES :: 0x1
// RtlVirtualUnwind's handler type: no handler is wanted (winnt.h).
@(private = "file")
UNW_FLAG_NHANDLER :: 0

// A RUNTIME_FUNCTION as Windows found it, its addresses relative to the image.
Unwind_Entry :: struct {
	begin, end, unwind_info: u32,
}

// What a RUNTIME_FUNCTION lookup and an unwind of one frame from it gave.
Unwound :: struct {
	found:    bool,
	entry:    Unwind_Entry,
	base:     u64, // the image the function was found in
	rip, rsp: u64, // the frame's caller, after the unwind
}

// The executable at path, mapped by the loader as it maps a program, as long
// as the image is wanted. ok is false when Windows does not map it.
Mapped_Image :: struct {
	module: win.HMODULE,
	base:   u64,
}

map_image :: proc(path: string) -> (image: Mapped_Image, ok: bool) {
	module := LoadLibraryExW(win.utf8_to_wstring(path, context.temp_allocator), nil, DONT_RESOLVE_DLL_REFERENCES)
	if module == nil { return }
	return {module, u64(uintptr(module))}, true
}

unmap_image :: proc(image: Mapped_Image) {
	FreeLibrary(image.module)
}

// Asks Windows for the function at rva of image and unwinds one frame of it:
// RIP at rva, RSP at the start of stack, which holds what the frame's
// prologue left there.
unwind_at :: proc(image: Mapped_Image, rva: u32, stack: []u64) -> (out: Unwound) {
	base: u64
	entry := RtlLookupFunctionEntry(image.base + u64(rva), &base, nil)
	if entry == nil { return }
	out.found = true
	out.entry = entry^
	out.base = base
	ctx: Unwind_Context
	ctx.Rip = image.base + u64(rva)
	ctx.Rsp = u64(uintptr(raw_data(stack)))
	handler_data: rawptr
	frame: u64
	RtlVirtualUnwind(UNW_FLAG_NHANDLER, base, ctx.Rip, entry, &ctx.c, &handler_data, &frame, nil)
	out.rip = ctx.Rip
	out.rsp = ctx.Rsp
	return
}

// RtlVirtualUnwind, as GetThreadContext, wants its CONTEXT 16-byte aligned.
@(private = "file")
Unwind_Context :: struct #align (16) {
	using c: win.CONTEXT,
}
