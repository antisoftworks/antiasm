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
	result, called := call_with_four(code, {})
	return u32(result), called
}

// Calls code as a function of the Windows x64 "c" convention that takes four
// u64 and returns a u64; a function of fewer parameters or narrower ones
// reads only what it takes of RCX, RDX, R8 and R9 and RAX.
call_with_four :: proc(code: []byte, args: [4]u64) -> (value: u64, ok: bool) {
	return call_at(code, 0, nil, args)
}

// As call_with_four, entered at the offset entry of code. Each address is
// written as the 8 bytes at its place: where code is, plus its offset.
call_at :: proc(code: []byte, entry: int, addresses: []Address, args: [4]u64) -> (value: u64, ok: bool) {
	if len(code) == 0 { return }
	memory := win.VirtualAlloc(nil, uint(len(code)), win.MEM_COMMIT | win.MEM_RESERVE, win.PAGE_READWRITE)
	if memory == nil { return }
	defer win.VirtualFree(memory, 0, win.MEM_RELEASE)

	mem.copy(memory, raw_data(code), len(code))
	bytes := ([^]byte)(memory)
	for a in addresses {
		target := u64(uintptr(memory)) + u64(a.offset)
		mem.copy(&bytes[a.place], &target, 8)
	}
	old: win.DWORD
	if !win.VirtualProtect(memory, uint(len(code)), win.PAGE_EXECUTE_READ, &old) { return }
	FlushInstructionCache(win.GetCurrentProcess(), memory, uint(len(code)))

	function := cast(proc "c" (a, b, c, d: u64) -> u64)rawptr(&bytes[entry])
	return function(args[0], args[1], args[2], args[3]), true
}
