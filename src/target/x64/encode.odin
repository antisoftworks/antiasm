package x64

// An immediate operand. For an operation narrower than 64 bits it may be
// written signed or unsigned: for 8 bits, -128 to 255.
Immediate :: distinct i64

// A memory operand addressed from the end of the instruction: [rip + disp].
// width and align are as in Memory.
Rip_Relative :: struct {
	disp:  i32,
	width: int,
	align: u8,
}

// A memory operand addressed by registers: [base + index*scale + disp], the
// sum taken mod 2^64 (semantics.md INT-6). base and index are 64-bit
// registers, each of them may be absent, and the index is never RSP; scale is
// 1, 2, 4 or 8 with an index and 0 without one.
//
// width is the bits the instruction accesses there, or 0 when the operand
// does not say and the form decides: an Intel "dword ptr" is width 32. An
// operand of LEA accesses nothing, and its width is 0.
//
// align is what is known of the address's alignment: the count of its low
// bits known to be zero (semantics.md ALN-2), 0 when nothing is known. A form
// whose memory operand must be aligned takes only an operand known to be
// (ALN-4); every other form takes any address (ALN-1).
Memory :: struct {
	base:  Maybe(Register),
	index: Maybe(Register),
	scale: u8,
	disp:  i32,
	width: int,
	align: u8,
}

// A code address counted from the end of the instruction: the target of a
// near call or jump, rel32.
Relative :: struct {
	disp: i32,
}

Operand :: union {
	Register,
	Immediate,
	Memory,
	Rip_Relative,
	Relative,
}

// Why an instruction cannot be encoded, from the least to the most specific.
Error :: enum u8 {
	None,
	No_Form, // no form of the mnemonic takes these operands (E0402)
	Immediate_Range, // a form takes them, but not an immediate this large
	High_Byte_With_Rex, // AH, CH, DH or BH beside an operand that needs a REX prefix
	// A memory operand x64 cannot address: a base or an index that is not a
	// 64-bit register, RSP as the index, a scale other than 1, 2, 4 or 8
	// with an index, or a scale without one.
	Address,
	Unaligned, // the form needs an aligned operand, and this one is not known to be (ALN-4, E0421)
	// Forms of different widths take the operands, and none of them says
	// which: a memory operand of width 0 beside an immediate. Only encode
	// gives it; the operand's width chooses.
	Ambiguous_Width,
}

// The longest x64 instruction (SDM vol. 2, 2.3.11).
MAX_LENGTH :: 15

Encoded :: struct {
	bytes:  [MAX_LENGTH]u8,
	length: int,
}

// Encodes the shortest form of mnemonic that takes the operands; of two of
// the same length, the first in FORMS. form is its index there. On failure
// the error is the most specific one any form gave. Forms that take the
// operands at different widths are Ambiguous_Width: encode never chooses a
// width the operands do not give.
encode :: proc(mnemonic: Mnemonic, operands: ..Operand) -> (best: Encoded, form: int, err: Error) {
	form = -1
	err = .No_Form
	for candidate, i in FORMS {
		if candidate.mnemonic != mnemonic { continue }
		encoded, failed := encode_form(candidate, ..operands)
		if failed != .None {
			err = max(err, failed)
			continue
		}
		if form >= 0 && form_width(candidate) != form_width(FORMS[form]) { return {}, -1, .Ambiguous_Width }
		if form < 0 || encoded.length < best.length { best, form = encoded, i }
	}
	if form >= 0 { err = .None }
	return
}

// The width of the operation: its register's, or its memory operand's.
@(private = "file")
form_width :: proc(form: Form) -> int {
	return KIND_BITS[form.operands[0]]
}

// Encodes the operands in the one form given.
encode_form :: proc(form: Form, operands: ..Operand) -> (out: Encoded, err: Error) {
	if len(operands) > len(form.operands) { return {}, .No_Form }

	// Each operand's register by its place; an accumulator goes nowhere.
	width := KIND_BITS[form.operands[0]]
	registers: [2]Maybe(Register)
	address: Operand // the memory operand, Memory or Rip_Relative
	immediate: Maybe(Immediate)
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
		case .RM8, .RM16, .RM32, .RM64, .M:
			if r, is_register := operand.(Register); is_register {
				// An r/m kind takes a register of its width; M takes none.
				if register_width(r) != KIND_BITS[kind] { return {}, .No_Form }
				registers[i] = r
				continue
			}
			bits, align, is_memory := memory_operand(operand)
			if !is_memory || (bits != 0 && bits != KIND_BITS[kind]) { return {}, .No_Form }
			if align < form.align { return {}, .Unaligned }
			address = operand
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

	// From here registers[0] is the register in ModRM.rm or the opcode and
	// registers[1] the one in ModRM.reg: the first operand and the second,
	// but the other way round for RM.
	if form.encoding == .RM { registers[0], registers[1] = registers[1], registers[0] }

	// REX is 0100WRXB: W for a 64-bit operation, R for the fourth bit of the
	// register in ModRM.reg, X for the index's, B for that of the register in
	// ModRM.rm, the opcode or the base (SDM vol. 2, 2.2.1.2).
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
	if m, is_memory := address.(Memory); is_memory {
		if !addressable(m) { return {}, .Address }
		if base, has_base := m.base.?; has_base && register_number(base) >= 8 { rex |= 0x01 }
		if index, has_index := m.index.?; has_index && register_number(index) >= 8 { rex |= 0x02 }
		needed ||= rex & 0x03 != 0
	}
	if needed && high_byte { return {}, .High_Byte_With_Rex }

	// The operand-size prefix, then REX, which comes last before the opcode
	// (SDM vol. 2, 2.1.1 and 2.2.1).
	if width == 16 { emit(&out, 0x66) }
	if needed { emit(&out, rex) }
	// The two-byte map's escape (SDM vol. 2, 2.1.2).
	if form.escape { emit(&out, 0x0F) }

	switch form.encoding {
	case .ZO, .I:
		emit(&out, form.opcode)
	case .D:
		emit(&out, form.opcode)
		emit_little_endian(&out, i64(relative.disp), 4)
	case .O, .OI:
		emit(&out, form.opcode + (low_number & 7))
	case .MR, .RM:
		emit(&out, form.opcode)
		emit_modrm(&out, reg_number, low_number, address)
	case .M, .MI:
		emit(&out, form.opcode)
		emit_modrm(&out, form.digit, low_number, address)
	}

	if value, has := immediate.?; has {
		emit_little_endian(&out, i64(value), KIND_BITS[form.operands[1]] / 8)
	}
	return out, .None
}

// The width and known alignment of a memory operand; is_memory is false for
// any other operand.
@(private = "file")
memory_operand :: proc(operand: Operand) -> (width: int, align: u8, is_memory: bool) {
	#partial switch m in operand {
	case Memory:
		return m.width, m.align, true
	case Rip_Relative:
		return m.width, m.align, true
	}
	return
}

// Whether x64 can address m in 64-bit mode without an address-size prefix
// (SDM vol. 2, 2.1.5, tables 2-2 and 2-3): 64-bit registers, no RSP index,
// and a scale exactly when there is an index.
@(private = "file")
addressable :: proc(m: Memory) -> bool {
	if base, has_base := m.base.?; has_base && register_width(base) != 64 { return false }
	index, has_index := m.index.?
	if !has_index { return m.scale == 0 }
	if register_width(index) != 64 || index == .RSP { return false }
	return m.scale == 1 || m.scale == 2 || m.scale == 4 || m.scale == 8
}

// ModRM, then SIB and the displacement for memory (SDM vol. 2, 2.1.5, tables
// 2-2 and 2-3, and 2.2.1.6). reg goes into ModRM.reg; without a memory
// operand, mod 11 names the register rm.
//
// mod 00 with rm 101 is [rip + disp32] in 64-bit mode, so a base of RBP or
// R13 (low bits 101) with no displacement takes mod 01 and a disp8 of 0. rm
// 100 means a SIB follows, so a base of RSP or R12 (low bits 100) takes a
// SIB whose index is 100, none. In the SIB, base 101 with mod 00 means no
// base and a disp32, which is how [index*scale + disp32] and [disp32] are
// written, the latter with index 100 too.
@(private = "file")
emit_modrm :: proc(out: ^Encoded, reg_number, rm: u8, address: Operand) {
	reg := (reg_number & 7) << 3
	#partial switch m in address {
	case Rip_Relative:
		emit(out, reg | 0x05)
		emit_little_endian(out, i64(m.disp), 4)
	case Memory:
		base, has_base := m.base.?
		index, has_index := m.index.?
		low := register_number(base) & 7
		mod: u8
		switch {
		case !has_base:
			mod = 0 // with the SIB's base 101: a disp32 and no base
		case m.disp == 0 && low != 5:
			mod = 0
		case m.disp >= -128 && m.disp <= 127:
			mod = 1
		case:
			mod = 2
		}
		if has_base && !has_index && low != 4 {
			emit(out, mod << 6 | reg | low)
		} else {
			emit(out, mod << 6 | reg | 0x04)
			sib := u8(0x20) // index 100: none
			if has_index { sib = SCALE_BITS[m.scale] << 6 | (register_number(index) & 7) << 3 }
			emit(out, sib | (low if has_base else 0x05))
		}
		if mod == 1 {
			emit_little_endian(out, i64(m.disp), 1)
		} else if mod == 2 || !has_base {
			emit_little_endian(out, i64(m.disp), 4)
		}
	case:
		emit(out, 0xC0 | reg | (rm & 7))
	}
}

// SIB.scale for a scale of 1, 2, 4 and 8.
@(private = "file", rodata)
SCALE_BITS := [9]u8{1 = 0, 2 = 1, 4 = 2, 8 = 3}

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
