#+build windows amd64
// Calls fixture bytes natively: copied into fresh memory that is writable and
// then executable, never both.
package testing

import "core:mem"
import win "core:sys/windows"

foreign import native_kernel32 "system:Kernel32.lib"

@(private, default_calling_convention = "system")
foreign native_kernel32 {
	FlushInstructionCache :: proc(process: win.HANDLE, base: rawptr, size: uint) -> win.BOOL ---
}

// Calls code as a function of the Windows x64 "c" convention that takes
// nothing and returns a u32. A fixture that faults takes the process with it.
call_returning_u32 :: proc(code: []byte) -> (value: u32, ok: bool) {
	if len(code) == 0 { return }
	memory := win.VirtualAlloc(nil, uint(len(code)), win.MEM_COMMIT | win.MEM_RESERVE, win.PAGE_READWRITE)
	if memory == nil { return }
	defer win.VirtualFree(memory, 0, win.MEM_RELEASE)

	mem.copy(memory, raw_data(code), len(code))
	old: win.DWORD
	if !win.VirtualProtect(memory, uint(len(code)), win.PAGE_EXECUTE_READ, &old) { return }
	FlushInstructionCache(win.GetCurrentProcess(), memory, uint(len(code)))

	function := cast(proc "c" () -> u32)memory
	return function(), true
}
