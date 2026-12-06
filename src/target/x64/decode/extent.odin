// The length of an instruction, whichever it is, and where control goes after
// it: what `aasm cover` needs to find the conditional jumps in a compiler's
// code and the ways into each instruction. It reads the legacy and REX
// prefixes (SDM vol. 2, 2.1.1 and 2.2.1), the one-byte, two-byte and
// three-byte opcode maps of appendix A (tables A-2 to A-5), ModRM, SIB and
// displacements (2.1.5, tables 2-2 and 2-3) and immediates. VEX, EVEX and XOP
// instructions, 3DNow!, and the jumps whose effect depends on more than the
// status flags (LOOP, JRCXZ, XBEGIN) or differs between Intel and AMD processors (a
// jump or call with 66, near or far) are Not_Decoded, so that no jump is passed over.
package decode

// Where control goes after an instruction.
Flow :: enum u8 {
	Next, // to the next instruction
	Conditional, // Jcc: to the next instruction or to its target
	Jump, // JMP rel8 or rel32: to its target
	Call, // CALL rel32: to its target, which returns to the next instruction
	Call_Indirect, // CALL r/m: to an address it reads, which returns to the next instruction
	Indirect, // JMP r/m: to an address it reads
	Stop, // RET and UD2: to no place in this code
}

// What an instruction is, as far as its length and its flow go.
Extent :: struct {
	length:    int,
	flow:      Flow,
	condition: u8, // of a Jcc, its tttn (SDM vol. 2, B.1.4.7, table B-1)
	offset:    i32, // of a Jcc, a JMP or a CALL: from the next instruction to its target
	rip:       u8, // where an operand [rip + disp32] has its displacement; 0 for none
}

// What follows an opcode, and what the opcode does to the flow.
@(private = "file")
Shape :: enum u8 {
	Invalid, // not an instruction in 64-bit mode, or not one read here
	Prefix,
	Plain, // nothing
	ModRM,
	Ib,
	Iz, // a word with 66 and no REX.W, else a doubleword
	Iv, // B8+: a quadword with REX.W, else as Iz
	Iw_Ib, // ENTER
	Moffs, // A0 to A3: a quadword address, a doubleword with 67
	ModRM_Ib,
	ModRM_Iz,
	Pop, // 8F: ModRM, whose reg must be 0; else it is XOP
	Move, // C6 and C7: ModRM, whose reg must be 0 (MOV r/m, imm), and ib or iz; reg 7 is XABORT and XBEGIN, a jump when a transaction aborts
	Group3, // F6 and F7: ModRM, and an immediate when reg is 0 or 1 (TEST)
	Group5, // FF: ModRM; reg 2 and 3 are CALL r/m, 4 and 5 JMP r/m
	Jump8, // Jcc rel8
	Jump32, // 0F 80+: Jcc rel32
	Short, // JMP rel8
	Near32, // CALL and JMP rel32
	Return, // RET
	Return_Iw, // RET imm16
	Trap, // UD2
	Extract, // 0F 78: VMREAD, ModRM; with 66 or F2, EXTRQ and INSERTQ, ModRM and two immediates
	Escape, // 0F
}

// Table A-2, in 64-bit mode.
@(private = "file", rodata)
ONE_BYTE := [256]Shape {
	0x00 ..= 0x03 = .ModRM, 0x04 = .Ib, 0x05 = .Iz, 0x06 ..= 0x07 = .Invalid,
	0x08 ..= 0x0B = .ModRM, 0x0C = .Ib, 0x0D = .Iz, 0x0E = .Invalid, 0x0F = .Escape,
	0x10 ..= 0x13 = .ModRM, 0x14 = .Ib, 0x15 = .Iz, 0x16 ..= 0x17 = .Invalid,
	0x18 ..= 0x1B = .ModRM, 0x1C = .Ib, 0x1D = .Iz, 0x1E ..= 0x1F = .Invalid,
	0x20 ..= 0x23 = .ModRM, 0x24 = .Ib, 0x25 = .Iz, 0x26 = .Prefix, 0x27 = .Invalid,
	0x28 ..= 0x2B = .ModRM, 0x2C = .Ib, 0x2D = .Iz, 0x2E = .Prefix, 0x2F = .Invalid,
	0x30 ..= 0x33 = .ModRM, 0x34 = .Ib, 0x35 = .Iz, 0x36 = .Prefix, 0x37 = .Invalid,
	0x38 ..= 0x3B = .ModRM, 0x3C = .Ib, 0x3D = .Iz, 0x3E = .Prefix, 0x3F = .Invalid,
	0x40 ..= 0x4F = .Prefix, // REX
	0x50 ..= 0x5F = .Plain,
	0x60 ..= 0x62 = .Invalid, // 62 is EVEX
	0x63 = .ModRM, 0x64 ..= 0x67 = .Prefix,
	0x68 = .Iz, 0x69 = .ModRM_Iz, 0x6A = .Ib, 0x6B = .ModRM_Ib, 0x6C ..= 0x6F = .Plain,
	0x70 ..= 0x7F = .Jump8,
	0x80 = .ModRM_Ib, 0x81 = .ModRM_Iz, 0x82 = .Invalid, 0x83 = .ModRM_Ib,
	0x84 ..= 0x8E = .ModRM, 0x8F = .Pop,
	0x90 ..= 0x99 = .Plain, 0x9A = .Invalid, 0x9B ..= 0x9F = .Plain,
	0xA0 ..= 0xA3 = .Moffs, 0xA4 ..= 0xA7 = .Plain, 0xA8 = .Ib, 0xA9 = .Iz, 0xAA ..= 0xAF = .Plain,
	0xB0 ..= 0xB7 = .Ib, 0xB8 ..= 0xBF = .Iv,
	0xC0 ..= 0xC1 = .ModRM_Ib, 0xC2 = .Return_Iw, 0xC3 = .Return,
	0xC4 ..= 0xC5 = .Invalid, // VEX
	0xC6 ..= 0xC7 = .Move, 0xC8 = .Iw_Ib, 0xC9 = .Plain,
	0xCA = .Return_Iw, 0xCB = .Return, 0xCC = .Plain, 0xCD = .Ib, 0xCE = .Invalid, 0xCF = .Return, // RETF, IRET
	0xD0 ..= 0xD3 = .ModRM, 0xD4 ..= 0xD6 = .Invalid, 0xD7 = .Plain, 0xD8 ..= 0xDF = .ModRM, // D8 to DF: x87
	0xE0 ..= 0xE3 = .Invalid, // LOOPNE, LOOPE, LOOP, JRCXZ
	0xE4 ..= 0xE7 = .Ib, 0xE8 ..= 0xE9 = .Near32, 0xEA = .Invalid, 0xEB = .Short, 0xEC ..= 0xEF = .Plain,
	0xF0 = .Prefix, 0xF1 = .Plain, 0xF2 ..= 0xF3 = .Prefix, 0xF4 ..= 0xF5 = .Plain,
	0xF6 ..= 0xF7 = .Group3, 0xF8 ..= 0xFD = .Plain, 0xFE = .ModRM, 0xFF = .Group5,
}

// Table A-3, after 0F; 38 and 3A lead to tables A-4 and A-5.
@(private = "file", rodata)
TWO_BYTE := [256]Shape {
	0x00 ..= 0x03 = .ModRM, 0x04 = .Invalid, 0x05 ..= 0x06 = .Plain, 0x07 = .Return, // SYSRET
	0x08 ..= 0x09 = .Plain, 0x0A = .Invalid,
	0x0B = .Trap, 0x0C = .Invalid, 0x0D = .ModRM, 0x0E ..= 0x0F = .Invalid, // 0F 0F is 3DNow!
	0x10 ..= 0x23 = .ModRM, 0x24 ..= 0x27 = .Invalid, 0x28 ..= 0x2F = .ModRM,
	0x30 ..= 0x34 = .Plain, 0x35 = .Return, // SYSEXIT
	0x36 = .Invalid, 0x37 = .Plain, 0x38 = .Escape, 0x39 = .Invalid,
	0x3A = .Escape, 0x3B ..= 0x3F = .Invalid,
	0x40 ..= 0x6F = .ModRM,
	0x70 ..= 0x73 = .ModRM_Ib, 0x74 ..= 0x76 = .ModRM, 0x77 = .Plain, 0x78 = .Extract, 0x79 = .ModRM,
	0x7A ..= 0x7B = .Invalid, 0x7C ..= 0x7F = .ModRM,
	0x80 ..= 0x8F = .Jump32,
	0x90 ..= 0x9F = .ModRM,
	0xA0 ..= 0xA2 = .Plain, 0xA3 = .ModRM, 0xA4 = .ModRM_Ib, 0xA5 = .ModRM, 0xA6 ..= 0xA7 = .Invalid,
	0xA8 ..= 0xAA = .Plain, 0xAB = .ModRM, 0xAC = .ModRM_Ib, 0xAD ..= 0xAF = .ModRM,
	0xB0 ..= 0xB9 = .ModRM, 0xBA = .ModRM_Ib, 0xBB ..= 0xC1 = .ModRM,
	0xC2 = .ModRM_Ib, 0xC3 = .ModRM, 0xC4 ..= 0xC6 = .ModRM_Ib, 0xC7 = .ModRM, 0xC8 ..= 0xCF = .Plain,
	0xD0 ..= 0xFF = .ModRM,
}

// The extent of the instruction at the start of code.
extent :: proc(code: []byte) -> (out: Extent, err: Error) {
	r := Reader{code = code}
	sixteen, address32, rex_w, not_equal := false, false, false, false
	opcode := next(&r) or_return
	shape := ONE_BYTE[opcode]
	// A REX counts only right before the opcode (2.2.1).
	for shape == .Prefix {
		sixteen ||= opcode == 0x66
		address32 ||= opcode == 0x67
		not_equal ||= opcode == 0xF2
		rex_w = opcode & 0xF8 == 0x48
		opcode = next(&r) or_return
		shape = ONE_BYTE[opcode]
	}
	if shape == .Escape {
		opcode = next(&r) or_return
		shape = TWO_BYTE[opcode]
		if shape == .Escape {
			// 0F 38 is followed by ModRM; 0F 3A by ModRM and an ib.
			shape = .ModRM if opcode == 0x38 else .ModRM_Ib
			skip(&r, 1) or_return
		}
	}
	// With REX.W the operand size is 64 and a 66 is ignored (vol. 1, 3.6.1).
	word := 2 if sixteen && !rex_w else 4
	// Prefix and Escape were followed above.
	#partial switch shape {
	case .Invalid:
		return {}, .Not_Decoded
	case .Plain:
	case .ModRM:
		skip_modrm(&r, &out) or_return
	case .Ib:
		skip(&r, 1) or_return
	case .Iz:
		skip(&r, word) or_return
	case .Iv:
		skip(&r, 8 if rex_w else word) or_return
	case .Iw_Ib:
		skip(&r, 3) or_return
	case .Moffs:
		skip(&r, 4 if address32 else 8) or_return
	case .Extract:
		skip_modrm(&r, &out) or_return
		if sixteen || not_equal { skip(&r, 2) or_return }
	case .ModRM_Ib:
		skip_modrm(&r, &out) or_return
		skip(&r, 1) or_return
	case .ModRM_Iz:
		skip_modrm(&r, &out) or_return
		skip(&r, word) or_return
	case .Move:
		if (skip_modrm(&r, &out) or_return) != 0 { return {}, .Not_Decoded }
		skip(&r, 1 if opcode == 0xC6 else word) or_return
	case .Pop:
		if (skip_modrm(&r, &out) or_return) != 0 { return {}, .Not_Decoded }
	case .Group3:
		if (skip_modrm(&r, &out) or_return) < 2 { skip(&r, 1 if opcode == 0xF6 else word) or_return }
	case .Group5:
		reg := skip_modrm(&r, &out) or_return
		if sixteen && reg >= 2 && reg <= 5 { return {}, .Not_Decoded }
		switch reg {
		case 2, 3: out.flow = .Call_Indirect
		case 4, 5: out.flow = .Indirect
		}
	case .Return:
		out.flow = .Stop
	case .Return_Iw:
		skip(&r, 2) or_return
		out.flow = .Stop
	case .Trap:
		out.flow = .Stop
	case .Short:
		if sixteen { return {}, .Not_Decoded }
		out.offset = i32(little_endian(&r, 1) or_return)
		out.flow = .Jump
	case .Near32:
		if sixteen { return {}, .Not_Decoded }
		out.offset = i32(little_endian(&r, 4) or_return)
		out.flow = .Call if opcode == 0xE8 else .Jump
	case .Jump8, .Jump32:
		if sixteen { return {}, .Not_Decoded }
		out.offset = i32(little_endian(&r, 1 if shape == .Jump8 else 4) or_return)
		out.flow = .Conditional
		out.condition = opcode & 0x0F
	}
	out.length = r.at
	return
}

// Skips ModRM and what it says follows it, a SIB and a displacement, and
// gives ModRM.reg. Where the operand is [rip + disp32], out.rip says where
// the displacement is.
@(private = "file")
skip_modrm :: proc(r: ^Reader, out: ^Extent) -> (reg: u8, err: Error) {
	modrm := next(r) or_return
	mode, rm := modrm >> 6, modrm & 7
	if mode == 3 { return modrm >> 3 & 7, .None }
	base := rm
	if rm == 4 { base = (next(r) or_return) & 7 }
	switch {
	case mode == 1:
		skip(r, 1) or_return
	case mode == 2, base == 5:
		// mod 00 with rm 101 is [rip + disp32] (2.2.1.6), with a SIB base of
		// 101 [index + disp32].
		if mode == 0 && rm == 5 { out.rip = u8(r.at) }
		skip(r, 4) or_return
	}
	return modrm >> 3 & 7, .None
}

@(private = "file")
skip :: proc(r: ^Reader, count: int) -> Error {
	for _ in 0 ..< count { next(r) or_return }
	return .None
}
