// The handles this process holds: the way a test sees that a call left none
// open.
package testing

import win "core:sys/windows"

foreign import handles_kernel32 "system:Kernel32.lib"

@(private = "file", default_calling_convention = "system")
foreign handles_kernel32 {
	GetProcessHandleCount :: proc(process: win.HANDLE, count: ^win.DWORD) -> win.BOOL ---
}

// How many handles this process holds; ok is false when Windows does not say.
@(private)
open_handles :: proc() -> (count: u32, ok: bool) {
	ok = bool(GetProcessHandleCount(win.GetCurrentProcess(), &count))
	return
}
