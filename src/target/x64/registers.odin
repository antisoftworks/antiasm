// The x64 instruction table and encoder (docs/PLAN.md, src/target/x64).
package x64

// The general-purpose registers. In each width they are in the order of
// their numbers, the value that goes into ModRM.reg, ModRM.rm or the low
// three bits of the opcode with the REX bit above it (Intel SDM vol. 2,
// 3.1.1.1, table 3-1, and 2.2.1.2, table 2-4), so a register's number is its
// place in its group of sixteen.
Register :: enum u8 {
	RAX, RCX, RDX, RBX, RSP, RBP, RSI, RDI, R8, R9, R10, R11, R12, R13, R14, R15,
	EAX, ECX, EDX, EBX, ESP, EBP, ESI, EDI, R8D, R9D, R10D, R11D, R12D, R13D, R14D, R15D,
	AX, CX, DX, BX, SP, BP, SI, DI, R8W, R9W, R10W, R11W, R12W, R13W, R14W, R15W,
	AL, CL, DL, BL, SPL, BPL, SIL, DIL, R8B, R9B, R10B, R11B, R12B, R13B, R14B, R15B,
	// The legacy high bytes. They take the numbers 4 to 7, which name SPL,
	// BPL, SIL and DIL instead as soon as an instruction has a REX prefix, so
	// no instruction with a REX prefix can name them (SDM vol. 2, 2.2.1.2).
	AH, CH, DH, BH,
}

// The register's width in bits.
register_width :: proc(r: Register) -> int {
	switch {
	case r <= .R15:
		return 64
	case r <= .R15D:
		return 32
	case r <= .R15W:
		return 16
	}
	return 8
}

// The register's number, 0 to 15.
register_number :: proc(r: Register) -> u8 {
	if is_high_byte(r) { return u8(r - .AH) + 4 }
	return u8(r) % 16
}

is_high_byte :: proc(r: Register) -> bool {
	return r >= .AH
}

// Whether naming the register takes a REX prefix: for its fourth bit, or to
// mean SPL, BPL, SIL or DIL rather than a high byte.
needs_rex :: proc(r: Register) -> bool {
	return register_number(r) >= 8 || (r >= .SPL && r <= .DIL)
}
