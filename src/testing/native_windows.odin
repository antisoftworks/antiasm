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
	SetProcessMitigationPolicy :: proc(policy: i32, buffer: rawptr, length: uint) -> win.BOOL ---
}

// PROCESS_MITIGATION_POLICY.ProcessDynamicCodePolicy and its ProhibitDynamicCode
// flag (winnt.h).
@(private = "file")
DYNAMIC_CODE_POLICY :: 2
@(private = "file")
PROHIBIT_DYNAMIC_CODE :: 1

foreign import native_imagehlp "system:Imagehlp.lib"

@(private, default_calling_convention = "system")
foreign native_imagehlp {
	CheckSumMappedFile :: proc(base: rawptr, length: u32, header_sum, check_sum: ^u32) -> rawptr ---
}

// Windows' own checksum of an image (imagehlp's CheckSumMappedFile), the
// oracle for the PE writer's. ok is false when Windows finds no PE headers.
system_checksum :: proc(image: []byte) -> (sum: u32, ok: bool) {
	in_header: u32
	ok = CheckSumMappedFile(raw_data(image), u32(len(image)), &in_header, &sum) != nil
	return
}

// From here on this process may make no memory executable, so that
// call_returning_u32 is refused by Windows itself (the failing suite).
@(private)
forbid_dynamic_code :: proc() -> bool {
	flags: u32 = PROHIBIT_DYNAMIC_CODE
	return bool(SetProcessMitigationPolicy(DYNAMIC_CODE_POLICY, &flags, size_of(flags)))
}

// Calls code as a function of the Windows x64 "c" convention that takes
// nothing and returns a u32. A fixture that faults takes the process with it.
call_returning_u32 :: proc(code: []byte) -> (value: u32, ok: bool) {
	result, _, called := call_at(code, 0, {})
	return u32(result), called
}

// Calls code, entered at the offset entry, as a function of the Windows x64
// "c" convention that takes four u64 and returns a u64; a function of fewer
// parameters or narrower ones reads only what it takes of RCX, RDX, R8, R9
// and RAX. When an exception stops it, fault says which and where, and the
// call returns to its caller as if the function had: the function must then
// have taken nothing from the stack, as a leaf with no frame and no saved
// registers, so that its return address is at RSP; a UD2 of a .trap check
// stops such a function this way. Otherwise fault is {0, -1}. The runner has
// one thread, so every exception while the function runs is the function's.
call_at :: proc(code: []byte, entry: int, args: [4]u64) -> (value: u64, fault: Fault, ok: bool) {
	fault = {0, -1}
	if len(code) == 0 { return }
	memory := win.VirtualAlloc(nil, uint(len(code)), win.MEM_COMMIT | win.MEM_RESERVE, win.PAGE_READWRITE)
	if memory == nil { return }

	mem.copy(memory, raw_data(code), len(code))
	old: win.DWORD
	if win.VirtualProtect(memory, uint(len(code)), win.PAGE_EXECUTE_READ, &old) {
		FlushInstructionCache(win.GetCurrentProcess(), memory, uint(len(code)))
		running = {uintptr(memory), {0, -1}}
		value, ok = run(&([^]byte)(memory)[entry], args)
		fault = running.fault
	}
	win.VirtualFree(memory, 0, win.MEM_RELEASE)
	return
}

// The exception that stopped a function call_at ran: its code
// (EXCEPTION_RECORD.ExceptionCode, as STATUS_ILLEGAL_INSTRUCTION for a UD2)
// and the offset in the code it was raised at.
Fault :: struct {
	code: u32,
	at:   int,
}

// Calls the function at entry with the handler of call_at in place.
@(private = "file")
run :: proc(entry: rawptr, args: [4]u64) -> (value: u64, ok: bool) {
	handler := win.AddVectoredExceptionHandler(1, stopped)
	if handler == nil { return } // cover: off (allocation failure)
	function := cast(proc "c" (a, b, c, d: u64) -> u64)entry
	value = function(args[0], args[1], args[2], args[3])
	win.RemoveVectoredExceptionHandler(handler)
	return value, true
}

// Where the code call_at runs starts, and what stopped it.
@(private = "file")
running: struct {
	start: uintptr,
	fault: Fault,
}

// The vectored exception handler of call_at, in place only while a function
// runs: it records the exception and returns from the function, which has
// left its return address at RSP.
@(private = "file")
stopped :: proc "system" (info: ^win.EXCEPTION_POINTERS) -> win.LONG {
	c := info.ContextRecord
	running.fault = {u32(info.ExceptionRecord.ExceptionCode), int(uintptr(c.Rip) - running.start)}
	c.Rip = (^win.DWORD64)(uintptr(c.Rsp))^
	c.Rsp += 8
	return win.EXCEPTION_CONTINUE_EXECUTION
}
