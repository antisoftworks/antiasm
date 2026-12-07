// The entry stub (docs/targets/win64.md, Entry): where Windows starts the
// program. It calls the module's #entry function and passes the u32 it
// returns to kernel32!ExitProcess, and it has unwind data of its own, so a
// walk of the stack from main reaches through it to Windows.
package win64

// The stub's code and the two places in it that the image fills in.
Entry :: struct {
	code:      []byte,
	main_call: int, // the rel32 of `call main`: main's address less the end of the call, main_call + 4
	exit_call: int, // the disp32 of `call [rip + disp32]`: ExitProcess's import slot less exit_call + 4
	unwind:    []byte, // the UNWIND_INFO of the whole stub
}

// Bytes the stub takes from RSP: Windows enters it 8 below a multiple of 16,
// as after a call, so 40 leaves RSP aligned at its calls with the 32 bytes
// of shadow space each callee may use.
ENTRY_FRAME :: SHADOW + 8

// The stub, a fixed sequence. `win64.entry` checks that x64.encode gives
// each of these instructions and unwind_info this UNWIND_INFO.
@(rodata, private = "file")
ENTRY_CODE := [?]u8{
	0x48, 0x83, 0xEC, ENTRY_FRAME, // sub rsp, 40: the prologue
	0xE8, 0, 0, 0, 0, //              call main: the exit code in EAX, a u32 (#entry)
	0x89, 0xC1, //                    mov ecx, eax
	0xFF, 0x15, 0, 0, 0, 0, //        call [rip + slot]: ExitProcess, which does not return
	0x0F, 0x0B, //                    ud2: so nothing runs past it
}

// Version 1, a prologue of 4 bytes, one code: at 4, UWOP_ALLOC_SMALL of
// (4 + 1) * 8 = 40, padded to an even count.
@(rodata, private = "file")
ENTRY_UNWIND := [?]u8{1, 4, 1, 0, 0x04, 0x42, 0, 0}

// The stub, its code and unwind data copied into allocator.
entry :: proc(allocator := context.allocator) -> Entry {
	code := make([]byte, len(ENTRY_CODE), allocator)
	copy(code, ENTRY_CODE[:])
	unwind := make([]byte, len(ENTRY_UNWIND), allocator)
	copy(unwind, ENTRY_UNWIND[:])
	return {code, 5, 0xD, unwind}
}
