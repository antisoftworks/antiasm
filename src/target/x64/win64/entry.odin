// The entry stub (docs/targets/win64.md, Entry): where Windows starts the
// program. It calls the module's #entry function and passes the u32 it
// returns to kernel32!ExitProcess, and it has unwind data of its own, so a
// walk of the stack from main reaches through it to Windows.
package win64

import x64 ".."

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

// The stub:
//
//	sub rsp, 40           ; the prologue, the stub's only unwind code
//	call main             ; the exit code in EAX, a u32 (#entry)
//	mov ecx, eax
//	call [rip + slot]     ; ExitProcess, which does not return
//	ud2                   ; so nothing runs past it
//
// The encodings are fixed: the encoder takes each of them.
entry :: proc(allocator := context.allocator) -> Entry {
	context.allocator = allocator
	code := make([dynamic]byte)
	add :: proc(code: ^[dynamic]byte, mnemonic: x64.Mnemonic, operands: ..x64.Operand) -> int {
		encoded, _, _ := x64.encode(mnemonic, ..operands)
		append(code, ..encoded.bytes[:encoded.length])
		return len(code)
	}
	prolog := add(&code, .SUB, x64.Register.RSP, x64.Immediate(ENTRY_FRAME))
	main_call := add(&code, .CALL, x64.Relative{}) - 4
	add(&code, .MOV, x64.Register.ECX, x64.Register.EAX)
	exit_call := add(&code, .CALL, x64.Rip_Relative{}) - 4
	add(&code, .UD2)
	steps := [?]Prolog_Step{{prolog, Alloc(ENTRY_FRAME)}}
	unwind, _ := unwind_info(steps[:]) // one allocation of 40 at 4: always one it can say
	return {code[:], main_call, exit_call, unwind}
}
