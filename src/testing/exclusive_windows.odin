// Holding a file or a folder open so that no other open of it succeeds: the
// way a test makes reading it fail.
package testing

import win "core:sys/windows"

@(private)
open_exclusive :: proc(path: string) -> (handle: rawptr, ok: bool) {
	name := win.utf8_to_wstring(path, context.temp_allocator)
	handle = win.CreateFileW(name, win.GENERIC_READ, 0, nil, win.OPEN_EXISTING, win.FILE_FLAG_BACKUP_SEMANTICS, nil)
	return handle, handle != win.INVALID_HANDLE_VALUE
}

@(private)
close_exclusive :: proc(handle: rawptr) {
	win.CloseHandle(win.HANDLE(handle))
}
