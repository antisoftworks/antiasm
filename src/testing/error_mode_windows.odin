// The error mode of a program this one starts: whether it puts up an error box
// when it crashes.
package testing

import win "core:sys/windows"

import "../process"

foreign import error_mode_ntdll "system:ntdll.lib"
foreign import error_mode_kernel32 "system:Kernel32.lib"

@(private = "file", default_calling_convention = "system")
foreign error_mode_ntdll {
	NtQueryInformationProcess :: proc(process: win.HANDLE, class: i32, info: rawptr, length: u32, returned: ^u32) -> i32 ---
}

@(private = "file", default_calling_convention = "system")
foreign error_mode_kernel32 {
	GetErrorMode :: proc() -> u32 ---
	SetErrorMode :: proc(mode: u32) -> u32 ---
}

// PROCESSINFOCLASS ProcessDefaultHardErrorMode. The mode it gives has the
// bits of SetErrorMode, with SEM_FAILCRITICALERRORS the other way round.
@(private = "file")
DEFAULT_HARD_ERROR_MODE :: 12

// Starts exe, suspended, and reads its error mode: quiet when it was made with
// no error box, kept when starting it left the mode here as it was.
@(private)
started_error_mode :: proc(exe: string) -> (quiet, kept: bool) {
	// From a mode with boxes, whatever this program was started with.
	old := SetErrorMode(0)
	before := GetErrorMode()
	child, _ := process.start({exe, "version"}, false)
	// What is left when the mode cannot be read: not quiet.
	mode: u32 = process.SEM_FAILCRITICALERRORS
	NtQueryInformationProcess(child.process, DEFAULT_HARD_ERROR_MODE, &mode, size_of(mode), nil)
	process.close(&child)
	wanted: u32 = process.SEM_FAILCRITICALERRORS | process.SEM_NOGPFAULTERRORBOX
	quiet, kept = (mode ~ process.SEM_FAILCRITICALERRORS) & wanted == wanted, GetErrorMode() == before
	SetErrorMode(old)
	return
}
