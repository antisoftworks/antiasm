package x64

// The instruction table: every form the encoder knows, each taken from its
// row of the Intel 64 and IA-32 Architectures Software Developer's Manual,
// volume 2, revision 325383-093 of September 2026 (FLAG-2), whose Opcode and
// Instruction columns it cites. The r/m operands of mov, add and sub take registers in this table;
// their memory forms come with the loads and stores of M3.

Mnemonic :: enum u8 {
	MOV,
	ADD,
	SUB,
	PUSH,
	POP,
	CALL,
	RET,
	JO,
	JB,
	UD2,
}

// What an operand of a form must be. A register kind takes any register of
// its width; an accumulator kind takes only that register; RM64 takes a
// 64-bit register or [rip + disp32]; Rel32 takes a code address counted from
// the end of the instruction. An immediate kind narrower than the operation
// is sign-extended to it.
Kind :: enum u8 {
	None,
	R8,
	R16,
	R32,
	R64,
	RM64,
	Rel32,
	AL,
	AX,
	EAX,
	RAX,
	Imm8,
	Imm16,
	Imm32,
	Imm64,
}

// The width of each kind in bits.
@(rodata)
KIND_BITS := [Kind]int {
	.None  = 0,
	.R8    = 8,
	.R16   = 16,
	.R32   = 32,
	.R64   = 64,
	.RM64  = 64,
	.Rel32 = 32,
	.AL    = 8,
	.AX    = 16,
	.EAX   = 32,
	.RAX   = 64,
	.Imm8  = 8,
	.Imm16 = 16,
	.Imm32 = 32,
	.Imm64 = 64,
}

// Where the operands go: the SDM's Op/En column.
Encoding :: enum u8 {
	ZO, // no operands
	D,  // a code offset after the opcode: cd, a rel32
	I,  // the accumulator, which the opcode implies, and an immediate
	M,  // the first operand in ModRM.rm; ModRM.reg holds the form's digit
	MI, // as M, followed by an immediate
	MR, // the first operand in ModRM.rm, the second in ModRM.reg
	O,  // the first operand in the opcode's low three bits
	OI, // as O, followed by an immediate
}

// The status flags (SDM vol. 1, 3.4.3.1).
Status_Flag :: enum u8 {
	CF,
	PF,
	AF,
	ZF,
	SF,
	OF,
}

// What a form does to one status flag, as the SDM's "Flags Affected" says.
Flag_Effect :: enum u8 {
	Kept,
	Result, // set according to the result
}

Form :: struct {
	mnemonic:    Mnemonic,
	operands:    [2]Kind,
	encoding:    Encoding,
	escape:      bool, // the opcode is in the two-byte map, after 0F
	opcode:      u8,
	digit:       u8, // ModRM.reg for M and MI
	rex_w:       bool,
	flags:       [Status_Flag]Flag_Effect,
	// The SDM's row: its Opcode and Instruction columns.
	sdm_opcode:  string,
	instruction: string,
}

// MOV, PUSH, POP, CALL, RET, Jcc and UD2: "Flags Affected: None."
@(private = "file")
KEPT :: [Status_Flag]Flag_Effect {
	.CF = .Kept,
	.PF = .Kept,
	.AF = .Kept,
	.ZF = .Kept,
	.SF = .Kept,
	.OF = .Kept,
}

// ADD and SUB: "The OF, SF, ZF, AF, CF, and PF flags are set according to the
// result."
@(private = "file")
ARITHMETIC :: [Status_Flag]Flag_Effect {
	.CF = .Result,
	.PF = .Result,
	.AF = .Result,
	.ZF = .Result,
	.SF = .Result,
	.OF = .Result,
}

// The forms, in the order encode tries them: of two encodings of the same
// length the first is taken, so the sign-extended imm8 forms stand before the
// accumulator forms, as other x64 assemblers choose.
@(rodata)
FORMS := [?]Form {
	// MOV, Move. Flags affected: none.
	{.MOV, {.R8, .R8}, .MR, false, 0x88, 0, false, KEPT, "88 /r", "MOV r/m8, r8"},
	{.MOV, {.R16, .R16}, .MR, false, 0x89, 0, false, KEPT, "89 /r", "MOV r/m16, r16"},
	{.MOV, {.R32, .R32}, .MR, false, 0x89, 0, false, KEPT, "89 /r", "MOV r/m32, r32"},
	{.MOV, {.R64, .R64}, .MR, false, 0x89, 0, true, KEPT, "REX.W + 89 /r", "MOV r/m64, r64"},
	{.MOV, {.R8, .Imm8}, .OI, false, 0xB0, 0, false, KEPT, "B0+ rb ib", "MOV r8, imm8"},
	{.MOV, {.R16, .Imm16}, .OI, false, 0xB8, 0, false, KEPT, "B8+ rw iw", "MOV r16, imm16"},
	{.MOV, {.R32, .Imm32}, .OI, false, 0xB8, 0, false, KEPT, "B8+ rd id", "MOV r32, imm32"},
	{.MOV, {.R64, .Imm32}, .MI, false, 0xC7, 0, true, KEPT, "REX.W + C7 /0 id", "MOV r/m64, imm32"},
	{.MOV, {.R64, .Imm64}, .OI, false, 0xB8, 0, true, KEPT, "REX.W + B8+ rd io", "MOV r64, imm64"},

	// ADD, Add.
	{.ADD, {.R16, .Imm8}, .MI, false, 0x83, 0, false, ARITHMETIC, "83 /0 ib", "ADD r/m16, imm8"},
	{.ADD, {.R32, .Imm8}, .MI, false, 0x83, 0, false, ARITHMETIC, "83 /0 ib", "ADD r/m32, imm8"},
	{.ADD, {.R64, .Imm8}, .MI, false, 0x83, 0, true, ARITHMETIC, "REX.W + 83 /0 ib", "ADD r/m64, imm8"},
	{.ADD, {.AL, .Imm8}, .I, false, 0x04, 0, false, ARITHMETIC, "04 ib", "ADD AL, imm8"},
	{.ADD, {.AX, .Imm16}, .I, false, 0x05, 0, false, ARITHMETIC, "05 iw", "ADD AX, imm16"},
	{.ADD, {.EAX, .Imm32}, .I, false, 0x05, 0, false, ARITHMETIC, "05 id", "ADD EAX, imm32"},
	{.ADD, {.RAX, .Imm32}, .I, false, 0x05, 0, true, ARITHMETIC, "REX.W + 05 id", "ADD RAX, imm32"},
	{.ADD, {.R8, .Imm8}, .MI, false, 0x80, 0, false, ARITHMETIC, "80 /0 ib", "ADD r/m8, imm8"},
	{.ADD, {.R16, .Imm16}, .MI, false, 0x81, 0, false, ARITHMETIC, "81 /0 iw", "ADD r/m16, imm16"},
	{.ADD, {.R32, .Imm32}, .MI, false, 0x81, 0, false, ARITHMETIC, "81 /0 id", "ADD r/m32, imm32"},
	{.ADD, {.R64, .Imm32}, .MI, false, 0x81, 0, true, ARITHMETIC, "REX.W + 81 /0 id", "ADD r/m64, imm32"},
	{.ADD, {.R8, .R8}, .MR, false, 0x00, 0, false, ARITHMETIC, "00 /r", "ADD r/m8, r8"},
	{.ADD, {.R16, .R16}, .MR, false, 0x01, 0, false, ARITHMETIC, "01 /r", "ADD r/m16, r16"},
	{.ADD, {.R32, .R32}, .MR, false, 0x01, 0, false, ARITHMETIC, "01 /r", "ADD r/m32, r32"},
	{.ADD, {.R64, .R64}, .MR, false, 0x01, 0, true, ARITHMETIC, "REX.W + 01 /r", "ADD r/m64, r64"},

	// SUB, Subtract.
	{.SUB, {.R16, .Imm8}, .MI, false, 0x83, 5, false, ARITHMETIC, "83 /5 ib", "SUB r/m16, imm8"},
	{.SUB, {.R32, .Imm8}, .MI, false, 0x83, 5, false, ARITHMETIC, "83 /5 ib", "SUB r/m32, imm8"},
	{.SUB, {.R64, .Imm8}, .MI, false, 0x83, 5, true, ARITHMETIC, "REX.W + 83 /5 ib", "SUB r/m64, imm8"},
	{.SUB, {.AL, .Imm8}, .I, false, 0x2C, 0, false, ARITHMETIC, "2C ib", "SUB AL, imm8"},
	{.SUB, {.AX, .Imm16}, .I, false, 0x2D, 0, false, ARITHMETIC, "2D iw", "SUB AX, imm16"},
	{.SUB, {.EAX, .Imm32}, .I, false, 0x2D, 0, false, ARITHMETIC, "2D id", "SUB EAX, imm32"},
	{.SUB, {.RAX, .Imm32}, .I, false, 0x2D, 0, true, ARITHMETIC, "REX.W + 2D id", "SUB RAX, imm32"},
	{.SUB, {.R8, .Imm8}, .MI, false, 0x80, 5, false, ARITHMETIC, "80 /5 ib", "SUB r/m8, imm8"},
	{.SUB, {.R16, .Imm16}, .MI, false, 0x81, 5, false, ARITHMETIC, "81 /5 iw", "SUB r/m16, imm16"},
	{.SUB, {.R32, .Imm32}, .MI, false, 0x81, 5, false, ARITHMETIC, "81 /5 id", "SUB r/m32, imm32"},
	{.SUB, {.R64, .Imm32}, .MI, false, 0x81, 5, true, ARITHMETIC, "REX.W + 81 /5 id", "SUB r/m64, imm32"},
	{.SUB, {.R8, .R8}, .MR, false, 0x28, 0, false, ARITHMETIC, "28 /r", "SUB r/m8, r8"},
	{.SUB, {.R16, .R16}, .MR, false, 0x29, 0, false, ARITHMETIC, "29 /r", "SUB r/m16, r16"},
	{.SUB, {.R32, .R32}, .MR, false, 0x29, 0, false, ARITHMETIC, "29 /r", "SUB r/m32, r32"},
	{.SUB, {.R64, .R64}, .MR, false, 0x29, 0, true, ARITHMETIC, "REX.W + 29 /r", "SUB r/m64, r64"},

	// PUSH, Push Word, Doubleword, or Quadword Onto the Stack, and POP, Pop a
	// Value From the Stack: 64 bits wide by default in 64-bit mode. Flags
	// affected: none.
	{.PUSH, {.R64, .None}, .O, false, 0x50, 0, false, KEPT, "50+rd", "PUSH r64"},
	{.POP, {.R64, .None}, .O, false, 0x58, 0, false, KEPT, "58+ rd", "POP r64"},

	// CALL, Call Procedure, and RET, Return From Procedure: flags change only
	// with a task switch, which 64-bit mode does not have.
	{.CALL, {.Rel32, .None}, .D, false, 0xE8, 0, false, KEPT, "E8 cd", "CALL rel32"},
	{.CALL, {.RM64, .None}, .M, false, 0xFF, 2, false, KEPT, "FF /2", "CALL r/m64"},
	{.RET, {.None, .None}, .ZO, false, 0xC3, 0, false, KEPT, "C3", "RET"},

	// Jcc, Jump if Condition Is Met, near: JO jumps when OF is set, JB when
	// CF is. "Flags Affected: None."
	{.JO, {.Rel32, .None}, .D, true, 0x80, 0, false, KEPT, "0F 80 cd", "JO rel32"},
	{.JB, {.Rel32, .None}, .D, true, 0x82, 0, false, KEPT, "0F 82 cd", "JB rel32"},

	// UD2, Undefined Instruction: raises #UD, always. "Flags Affected: None."
	{.UD2, {.None, .None}, .ZO, true, 0x0B, 0, false, KEPT, "0F 0B", "UD2"},
}
