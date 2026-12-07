// An x64 decoder written from the Intel 64 and IA-32 Architectures Software
// Developer's Manual, volume 2, revision 325383-093 (chapter 2 for prefixes,
// REX, ModRM, displacements and immediates; the opcode tables of MOV, ADD,
// SUB, PUSH, POP, CALL, RET, Jcc and UD2), not from the encoder's table, so
// that it can check the encoder: what encode gives must decode to the same
// instruction.
//
// It reads the rows of those instructions, and of LEA, whose operands are
// registers, immediates, memory in any 64-bit addressing of ModRM and SIB
// (tables 2-2 and 2-3) or a rel32 (of Jcc, only JO and JB). Any opcode
// outside these rows, and an address-size prefix, are Not_Decoded.
package decode

import x64 ".."

Error :: enum u8 {
	None,
	Truncated, // the bytes end inside the instruction
	Too_Long, // past the 15 bytes an instruction may have (SDM vol. 2, 2.3.11)
	Not_Decoded, // not one of the rows this decoder reads
}

Instruction :: struct {
	mnemonic: x64.Mnemonic,
	size:     int, // the operand size in bits, which an immediate is taken at
	operands: [2]x64.Operand,
	count:    int,
	length:   int, // the bytes it took
}

@(private)
LONGEST :: 15

// The registers by number, the value of ModRM.reg, ModRM.rm or the opcode's
// low three bits with the REX bit above it (SDM vol. 2, 3.1.1.1, table 3-1,
// and 2.2.1.2, table 2-4).
@(private = "file", rodata)
QUADWORD := [16]x64.Register {
	.RAX, .RCX, .RDX, .RBX, .RSP, .RBP, .RSI, .RDI,
	.R8, .R9, .R10, .R11, .R12, .R13, .R14, .R15,
}

@(private = "file", rodata)
DOUBLEWORD := [16]x64.Register {
	.EAX, .ECX, .EDX, .EBX, .ESP, .EBP, .ESI, .EDI,
	.R8D, .R9D, .R10D, .R11D, .R12D, .R13D, .R14D, .R15D,
}

@(private = "file", rodata)
WORD := [16]x64.Register {
	.AX, .CX, .DX, .BX, .SP, .BP, .SI, .DI,
	.R8W, .R9W, .R10W, .R11W, .R12W, .R13W, .R14W, .R15W,
}

// With any REX prefix, byte registers 4 to 7 are SPL, BPL, SIL and DIL.
@(private = "file", rodata)
BYTE_WITH_REX := [16]x64.Register {
	.AL, .CL, .DL, .BL, .SPL, .BPL, .SIL, .DIL,
	.R8B, .R9B, .R10B, .R11B, .R12B, .R13B, .R14B, .R15B,
}

// Without one, they are AH, CH, DH and BH, and there are only eight.
@(private = "file", rodata)
BYTE_WITHOUT_REX := [8]x64.Register{.AL, .CL, .DL, .BL, .AH, .CH, .DH, .BH}

// The Op/En column: where the operands are.
@(private = "file")
Operand_Encoding :: enum u8 {
	ZO, // none
	D, // a code offset, cd: a rel32 from the end of the instruction
	I, // the accumulator, implied, and an immediate
	O, // a register in the opcode's low three bits
	OI, // as O, and an immediate
	M, // ModRM.rm; ModRM.reg is the opcode's digit
	MI, // as M, and an immediate
	MR, // ModRM.rm, then ModRM.reg
	RM, // ModRM.reg, then ModRM.rm
}

// The encodings that end in an immediate (the Op/En columns I, OI and MI).
// Looked up rather than compared: compared, the compiler folds the test into
// the jump table of `encoding == .MR`, which sends MI straight to the
// immediate, so the comparison's own way for MI is one no bytes can take.
@(private = "file", rodata)
IMMEDIATE := [Operand_Encoding]bool {
	.ZO = false,
	.D  = false,
	.I  = true,
	.O  = false,
	.OI = true,
	.M  = false,
	.MI = true,
	.MR = false,
	.RM = false,
}

// Decodes the instruction at the start of code.
decode :: proc(code: []byte) -> (out: Instruction, err: Error) {
	r := Reader{code = code}

	// Prefixes (2.1.1, 2.2.1): 66 makes the operand size 16 bits. A REX
	// counts only right before the opcode; one followed by another prefix is
	// ignored.
	sixteen := false
	rex: u8
	opcode := next(&r) or_return
	for opcode == 0x66 || opcode & 0xF0 == 0x40 {
		if opcode == 0x66 {
			sixteen = true
			rex = 0
		} else {
			rex = opcode
		}
		opcode = next(&r) or_return
	}
	has_rex := rex != 0
	rex_w := rex & 0x08 != 0
	rex_r := (rex & 0x04) << 1 // REX.R, REX.X and REX.B as the fourth bit of a number
	rex_x := (rex & 0x02) << 2
	rex_b := (rex & 0x01) << 3

	// REX.W makes it 64 bits whatever 66 says (2.2.1.2).
	size := 64 if rex_w else (16 if sixteen else 32)
	encoding: Operand_Encoding
	switch opcode {
	case 0x88:
		out.mnemonic, encoding, size = .MOV, .MR, 8
	case 0x89:
		out.mnemonic, encoding = .MOV, .MR
	case 0x8A:
		out.mnemonic, encoding, size = .MOV, .RM, 8
	case 0x8B:
		out.mnemonic, encoding = .MOV, .RM
	case 0x8D:
		// LEA's second operand must be memory; a register there is #UD.
		out.mnemonic, encoding = .LEA, .RM
	case 0xC6:
		out.mnemonic, encoding, size = .MOV, .MI, 8
	case 0xB0 ..= 0xB7:
		out.mnemonic, encoding, size = .MOV, .OI, 8
	case 0xB8 ..= 0xBF:
		out.mnemonic, encoding = .MOV, .OI
	case 0xC7:
		out.mnemonic, encoding = .MOV, .MI
	case 0x00:
		out.mnemonic, encoding, size = .ADD, .MR, 8
	case 0x01:
		out.mnemonic, encoding = .ADD, .MR
	case 0x02:
		out.mnemonic, encoding, size = .ADD, .RM, 8
	case 0x03:
		out.mnemonic, encoding = .ADD, .RM
	case 0x04:
		out.mnemonic, encoding, size = .ADD, .I, 8
	case 0x05:
		out.mnemonic, encoding = .ADD, .I
	case 0x28:
		out.mnemonic, encoding, size = .SUB, .MR, 8
	case 0x29:
		out.mnemonic, encoding = .SUB, .MR
	case 0x2A:
		out.mnemonic, encoding, size = .SUB, .RM, 8
	case 0x2B:
		out.mnemonic, encoding = .SUB, .RM
	case 0x2C:
		out.mnemonic, encoding, size = .SUB, .I, 8
	case 0x2D:
		out.mnemonic, encoding = .SUB, .I
	case 0x80:
		// Immediate group 1: ModRM.reg picks the operation (table A-6).
		encoding, size = .MI, 8
	case 0x81, 0x83:
		encoding = .MI
	case 0x50 ..= 0x57, 0x58 ..= 0x5F:
		// PUSH and POP of a register are 64 or 16 bits in 64-bit mode; 32
		// cannot be encoded.
		out.mnemonic = .PUSH if opcode < 0x58 else .POP
		encoding = .O
		size = 16 if sixteen && !rex_w else 64
	case 0xFF, 0xC3:
		// Near CALL and RET take 64 bits. With 66 Intel processors still
		// take 64 and AMD processors 16, so those bytes are not decoded.
		if sixteen && !rex_w { return {}, .Not_Decoded }
		out.mnemonic = .CALL if opcode == 0xFF else .RET
		encoding = .M if opcode == 0xFF else .ZO
		size = 64
	case 0xE8:
		// CALL rel32: the same 66 rule as for the other near CALL.
		if sixteen && !rex_w { return {}, .Not_Decoded }
		out.mnemonic, encoding, size = .CALL, .D, 64
	case 0x0F:
		// The two-byte map (table A-3).
		second := next(&r) or_return
		switch second {
		case 0x0B:
			// UD2 raises #UD whatever its prefixes say.
			out.mnemonic, encoding = .UD2, .ZO
		case 0x80, 0x82:
			// JO and JB rel32 (Jcc, 0F 80 and 0F 82 cd): near jumps take 64
			// bits, and with 66 the processors differ as for CALL.
			if sixteen && !rex_w { return {}, .Not_Decoded }
			out.mnemonic = .JO if second == 0x80 else .JB
			encoding, size = .D, 64
		case:
			return {}, .Not_Decoded
		}
	case:
		return {}, .Not_Decoded
	}

	switch encoding {
	case .ZO:
	case .D:
		disp := little_endian(&r, 4) or_return
		out.operands[0] = x64.Relative{i32(disp)}
		out.count = 1
	case .I:
		out.operands[0] = register(0, size, false)
		out.count = 1
	case .O, .OI:
		out.operands[0] = register(opcode & 7 | rex_b, size, has_rex)
		out.count = 1
	case .M, .MI, .MR, .RM:
		modrm := next(&r) or_return
		reg := (modrm >> 3) & 7
		switch opcode {
		case 0x80, 0x81, 0x83:
			switch reg {
			case 0:
				out.mnemonic = .ADD
			case 5:
				out.mnemonic = .SUB
			case:
				return {}, .Not_Decoded
			}
		case 0xC6, 0xC7:
			if reg != 0 { return {}, .Not_Decoded }
		case 0xFF:
			if reg != 2 { return {}, .Not_Decoded }
		case 0x8D:
			if modrm >> 6 == 3 { return {}, .Not_Decoded }
		}
		// The operand in ModRM.rm accesses the operation's size; LEA's
		// accesses nothing.
		rm: x64.Operand
		if modrm >> 6 == 3 {
			rm = register(modrm & 7 | rex_b, size, has_rex)
		} else {
			rm = address(&r, modrm, rex_x, rex_b, 0 if opcode == 0x8D else size) or_return
		}
		out.operands[0] = rm
		out.count = 1
		if encoding == .MR {
			out.operands[1] = register(reg | rex_r, size, has_rex)
			out.count = 2
		} else if encoding == .RM {
			out.operands[0] = register(reg | rex_r, size, has_rex)
			out.operands[1] = rm
			out.count = 2
		}
	}

	// ib, iw, id or io, after any displacement: 83 /digit ib is
	// sign-extended, B8+ takes io with REX.W, and no other immediate is wider
	// than 32 bits.
	if IMMEDIATE[encoding] {
		bytes := min(size, 32) / 8
		if opcode == 0x83 { bytes = 1 }
		if opcode >= 0xB8 && opcode <= 0xBF { bytes = size / 8 }
		value := little_endian(&r, bytes) or_return
		out.operands[out.count] = x64.Immediate(value)
		out.count += 1
	}
	out.size = size
	out.length = r.at
	return
}

// The memory operand of a ModRM whose mod is not 11, with its SIB and its
// displacement, of width bits (2.1.5, tables 2-2 and 2-3, and 2.2.1.6).
@(private = "file")
address :: proc(r: ^Reader, modrm, rex_x, rex_b: u8, width: int) -> (operand: x64.Operand, err: Error) {
	mod := modrm >> 6
	base := modrm & 7
	if mod == 0 && base == 5 {
		// [rip + disp32] in 64-bit mode, whatever REX.B says.
		disp := little_endian(r, 4) or_return
		return x64.Rip_Relative{disp = i32(disp), width = width}, .None
	}
	m := x64.Memory{width = width}
	if base == 4 {
		// rm 100: a SIB follows. Index 100 without REX.X is none, and the
		// scale is then not used; with REX.X it is R12.
		sib := next(r) or_return
		index := (sib >> 3) & 7 | rex_x
		if index != 4 {
			m.index = QUADWORD[index]
			m.scale = 1 << (sib >> 6)
		}
		base = sib & 7
	}
	// Base 101 with mod 00, which only a SIB can give here, is no base and a
	// disp32, whatever REX.B says; so R13 as a base takes a displacement.
	no_base := mod == 0 && base == 5
	if !no_base { m.base = QUADWORD[base | rex_b] }
	count := 4 if no_base else 0
	switch mod {
	case 1:
		count = 1
	case 2:
		count = 4
	}
	disp := little_endian(r, count) or_return
	m.disp = i32(disp)
	return m, .None
}

@(private = "file")
register :: proc(number: u8, size: int, has_rex: bool) -> x64.Register {
	switch size {
	case 64:
		return QUADWORD[number]
	case 32:
		return DOUBLEWORD[number]
	case 16:
		return WORD[number]
	}
	if has_rex { return BYTE_WITH_REX[number] }
	return BYTE_WITHOUT_REX[number]
}

@(private)
Reader :: struct {
	code: []byte,
	at:   int,
}

@(private)
next :: proc(r: ^Reader) -> (b: u8, err: Error) {
	if r.at == LONGEST { return 0, .Too_Long }
	if r.at == len(r.code) { return 0, .Truncated }
	b = r.code[r.at]
	r.at += 1
	return
}

// count bytes, least significant first, sign-extended to 64 bits.
@(private)
little_endian :: proc(r: ^Reader, count: int) -> (value: i64, err: Error) {
	for i in 0 ..< count {
		b := next(r) or_return
		value |= i64(b) << uint(8 * i)
	}
	shift := uint(64 - 8 * count)
	return value << shift >> shift, .None
}
