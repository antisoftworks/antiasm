package x64

// An immediate operand. For an operation narrower than 64 bits it may be
// written signed or unsigned: for 8 bits, -128 to 255.
Immediate :: distinct i64

// A memory operand addressed from the end of the instruction: [rip + disp].
Rip_Relative :: struct {
	disp: i32,
}

// A code address counted from the end of the instruction: the target of a
// near call or jump, rel32.
Relative :: struct {
	disp: i32,
}

Operand :: union {
	Register,
	Immediate,
	Rip_Relative,
	Relative,
}

// Why an instruction cannot be encoded, from the least to the most specific.
Error :: enum u8 {
	None,
	No_Form, // no form of the mnemonic takes these operands (E0402)
	Immediate_Range, // a form takes them, but not an immediate this large
	High_Byte_With_Rex, // AH, CH, DH or BH beside an operand that needs a REX prefix
}

// The longest x64 instruction (SDM vol. 2, 2.3.11).
MAX_LENGTH :: 15

Encoded :: struct {
	bytes:  [MAX_LENGTH]u8,
	length: int,
}

// Encodes the shortest form of mnemonic that takes the operands; of two of
// the same length, the first in FORMS. form is its index there. On failure
// the error is the most specific one any form gave.
encode :: proc(mnemonic: Mnemonic, operands: ..Operand) -> (best: Encoded, form: int, err: Error) {
	form = -1
	err = .No_Form
	for candidate, i in FORMS {
		if candidate.mnemonic != mnemonic { continue }
		encoded, failed := encode_form(candidate, ..operands)
		if failed != .None {
			err = max(err, failed)
		} else if form < 0 || encoded.length < best.length {
			best, form = encoded, i
		}
	}
	if form >= 0 { err = .None }
	return
}

// Encodes the operands in the one form given.
encode_form :: proc(form: Form, operands: ..Operand) -> (out: Encoded, err: Error) {
	if len(operands) > len(form.operands) { return {}, .No_Form }

	// The first operand's register goes into ModRM.rm or the opcode, the
	// second's into ModRM.reg; an accumulator goes nowhere.
	width := KIND_BITS[form.operands[0]]
	registers: [2]Maybe(Register)
	immediate: Maybe(Immediate)
	rip: Maybe(Rip_Relative)
	relative: Relative // the target of a Rel32, the one operand of D
	out_of_range := false
	for kind, i in form.operands {
		operand: Operand
		if i < len(operands) { operand = operands[i] }
		switch kind {
		case .None:
			if operand != nil { return {}, .No_Form }
		case .R8, .R16, .R32, .R64:
			r, is_register := operand.(Register)
			if !is_register || register_width(r) != KIND_BITS[kind] { return {}, .No_Form }
			registers[i] = r
		case .RM64:
			if r, is_register := operand.(Register); is_register && register_width(r) == 64 {
				registers[i] = r
			} else if address, relative := operand.(Rip_Relative); relative {
				rip = address
			} else {
				return {}, .No_Form
			}
		case .Rel32:
			target, is_relative := operand.(Relative)
			if !is_relative { return {}, .No_Form }
			relative = target
		case .AL, .AX, .EAX, .RAX:
			r, is_register := operand.(Register)
			if !is_register || register_width(r) != KIND_BITS[kind] || register_number(r) != 0 { return {}, .No_Form }
		case .Imm8, .Imm16, .Imm32, .Imm64:
			value, is_immediate := operand.(Immediate)
			if !is_immediate { return {}, .No_Form }
			if !immediate_fits(i64(value), KIND_BITS[kind], width) { out_of_range = true }
			immediate = value
		}
	}
	if out_of_range { return {}, .Immediate_Range }

	// REX is 0100WRXB: W for a 64-bit operation, R and B for the fourth bit of
	// the registers in ModRM.reg and in ModRM.rm or the opcode (SDM vol. 2,
	// 2.2.1.2).
	rex := u8(0x40)
	if form.rex_w { rex |= 0x08 }
	needed := form.rex_w
	high_byte := false
	low_number, reg_number: u8
	if r, named := registers[0].?; named {
		low_number = register_number(r)
		if low_number >= 8 { rex |= 0x01 }
		needed ||= needs_rex(r)
		high_byte ||= is_high_byte(r)
	}
	if r, named := registers[1].?; named {
		reg_number = register_number(r)
		if reg_number >= 8 { rex |= 0x04 }
		needed ||= needs_rex(r)
		high_byte ||= is_high_byte(r)
	}
	if needed && high_byte { return {}, .High_Byte_With_Rex }

	// The operand-size prefix, then REX, which comes last before the opcode
	// (SDM vol. 2, 2.1.1 and 2.2.1).
	if width == 16 { emit(&out, 0x66) }
	if needed { emit(&out, rex) }
	// The two-byte map's escape (SDM vol. 2, 2.1.2).
	if form.escape { emit(&out, 0x0F) }

	// ModRM: mod 11 names a register in rm; mod 00 with rm 101 is
	// [rip + disp32] in 64-bit mode (SDM vol. 2, 2.1.5 and 2.2.1.6).
	switch form.encoding {
	case .ZO, .I:
		emit(&out, form.opcode)
	case .D:
		emit(&out, form.opcode)
		emit_little_endian(&out, i64(relative.disp), 4)
	case .O, .OI:
		emit(&out, form.opcode + (low_number & 7))
	case .MR:
		emit(&out, form.opcode)
		emit(&out, 0xC0 | (reg_number & 7) << 3 | (low_number & 7))
	case .M, .MI:
		emit(&out, form.opcode)
		if address, relative := rip.?; relative {
			emit(&out, form.digit << 3 | 0x05)
			emit_little_endian(&out, i64(address.disp), 4)
		} else {
			emit(&out, 0xC0 | form.digit << 3 | (low_number & 7))
		}
	}

	if value, has := immediate.?; has {
		emit_little_endian(&out, i64(value), KIND_BITS[form.operands[1]] / 8)
	}
	return out, .None
}

// Whether value is an immediate of bits for an operation of width: written
// in width bits signed or unsigned and, when bits is narrower, the same once
// sign-extended from bits.
@(private = "file")
immediate_fits :: proc(value: i64, bits, width: int) -> bool {
	value := value
	if width < 64 {
		if value < -(i64(1) << uint(width - 1)) || value > (i64(1) << uint(width)) - 1 { return false }
		value = (value << uint(64 - width)) >> uint(64 - width)
	}
	return bits >= width || (value >= -(i64(1) << uint(bits - 1)) && value < i64(1) << uint(bits - 1))
}

@(private = "file")
emit :: proc(out: ^Encoded, b: u8) {
	out.bytes[out.length] = b
	out.length += 1
}

@(private = "file")
emit_little_endian :: proc(out: ^Encoded, value: i64, count: int) {
	for i in 0 ..< count {
		emit(out, u8(u64(value) >> uint(8 * i)))
	}
}
