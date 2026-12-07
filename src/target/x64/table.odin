package x64

// The instruction table: every form the encoder knows, each taken from its
// row of the Intel 64 and IA-32 Architectures Software Developer's Manual,
// volume 2, revision 325383-093 of September 2026 (FLAG-2), whose Opcode and
// Instruction columns it cites.

Mnemonic :: enum u8 {
	MOV,
	LEA,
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
// its width; an r/m kind, a register of its width or a memory operand
// (Memory or Rip_Relative) of its width or of width 0; M, a memory operand
// that is not accessed, of width 0, as LEA's; an accumulator kind takes only
// that register; Rel32 takes a code address counted from the end of the
// instruction. An immediate kind narrower than the operation is sign-extended
// to it.
Kind :: enum u8 {
	None,
	R8,
	R16,
	R32,
	R64,
	RM8,
	RM16,
	RM32,
	RM64,
	M,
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
	.RM8   = 8,
	.RM16  = 16,
	.RM32  = 32,
	.RM64  = 64,
	.M     = 0,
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
	RM, // the first operand in ModRM.reg, the second in ModRM.rm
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
	// The alignment the memory operand must be known to have, as a count of
	// low zero bits: 4 for an instruction that faults on an address that is
	// not a multiple of 16 (semantics.md ALN-4). 0 for every form of this
	// table, which all take any address (ALN-1).
	align:       u8,
}

// MOV, LEA, PUSH, POP, CALL, RET, Jcc and UD2: "Flags Affected: None."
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
	{.MOV, {.RM8, .R8}, .MR, false, 0x88, 0, false, KEPT, "88 /r", "MOV r/m8, r8", 0},
	{.MOV, {.RM16, .R16}, .MR, false, 0x89, 0, false, KEPT, "89 /r", "MOV r/m16, r16", 0},
	{.MOV, {.RM32, .R32}, .MR, false, 0x89, 0, false, KEPT, "89 /r", "MOV r/m32, r32", 0},
	{.MOV, {.RM64, .R64}, .MR, false, 0x89, 0, true, KEPT, "REX.W + 89 /r", "MOV r/m64, r64", 0},
	{.MOV, {.R8, .Imm8}, .OI, false, 0xB0, 0, false, KEPT, "B0+ rb ib", "MOV r8, imm8", 0},
	{.MOV, {.R16, .Imm16}, .OI, false, 0xB8, 0, false, KEPT, "B8+ rw iw", "MOV r16, imm16", 0},
	{.MOV, {.R32, .Imm32}, .OI, false, 0xB8, 0, false, KEPT, "B8+ rd id", "MOV r32, imm32", 0},
	{.MOV, {.RM64, .Imm32}, .MI, false, 0xC7, 0, true, KEPT, "REX.W + C7 /0 id", "MOV r/m64, imm32", 0},
	{.MOV, {.R64, .Imm64}, .OI, false, 0xB8, 0, true, KEPT, "REX.W + B8+ rd io", "MOV r64, imm64", 0},
	// Loads, and stores of an immediate: for two registers, or a register and
	// its immediate, the forms above are as short or shorter and come first.
	{.MOV, {.R8, .RM8}, .RM, false, 0x8A, 0, false, KEPT, "8A /r", "MOV r8, r/m8", 0},
	{.MOV, {.R16, .RM16}, .RM, false, 0x8B, 0, false, KEPT, "8B /r", "MOV r16, r/m16", 0},
	{.MOV, {.R32, .RM32}, .RM, false, 0x8B, 0, false, KEPT, "8B /r", "MOV r32, r/m32", 0},
	{.MOV, {.R64, .RM64}, .RM, false, 0x8B, 0, true, KEPT, "REX.W + 8B /r", "MOV r64, r/m64", 0},
	{.MOV, {.RM8, .Imm8}, .MI, false, 0xC6, 0, false, KEPT, "C6 /0 ib", "MOV r/m8, imm8", 0},
	{.MOV, {.RM16, .Imm16}, .MI, false, 0xC7, 0, false, KEPT, "C7 /0 iw", "MOV r/m16, imm16", 0},
	{.MOV, {.RM32, .Imm32}, .MI, false, 0xC7, 0, false, KEPT, "C7 /0 id", "MOV r/m32, imm32", 0},

	// LEA, Load Effective Address: the address of m, which is not accessed,
	// truncated to the register's width. Flags affected: none.
	{.LEA, {.R16, .M}, .RM, false, 0x8D, 0, false, KEPT, "8D /r", "LEA r16, m", 0},
	{.LEA, {.R32, .M}, .RM, false, 0x8D, 0, false, KEPT, "8D /r", "LEA r32, m", 0},
	{.LEA, {.R64, .M}, .RM, false, 0x8D, 0, true, KEPT, "REX.W + 8D /r", "LEA r64, m", 0},

	// ADD, Add.
	{.ADD, {.RM16, .Imm8}, .MI, false, 0x83, 0, false, ARITHMETIC, "83 /0 ib", "ADD r/m16, imm8", 0},
	{.ADD, {.RM32, .Imm8}, .MI, false, 0x83, 0, false, ARITHMETIC, "83 /0 ib", "ADD r/m32, imm8", 0},
	{.ADD, {.RM64, .Imm8}, .MI, false, 0x83, 0, true, ARITHMETIC, "REX.W + 83 /0 ib", "ADD r/m64, imm8", 0},
	{.ADD, {.AL, .Imm8}, .I, false, 0x04, 0, false, ARITHMETIC, "04 ib", "ADD AL, imm8", 0},
	{.ADD, {.AX, .Imm16}, .I, false, 0x05, 0, false, ARITHMETIC, "05 iw", "ADD AX, imm16", 0},
	{.ADD, {.EAX, .Imm32}, .I, false, 0x05, 0, false, ARITHMETIC, "05 id", "ADD EAX, imm32", 0},
	{.ADD, {.RAX, .Imm32}, .I, false, 0x05, 0, true, ARITHMETIC, "REX.W + 05 id", "ADD RAX, imm32", 0},
	{.ADD, {.RM8, .Imm8}, .MI, false, 0x80, 0, false, ARITHMETIC, "80 /0 ib", "ADD r/m8, imm8", 0},
	{.ADD, {.RM16, .Imm16}, .MI, false, 0x81, 0, false, ARITHMETIC, "81 /0 iw", "ADD r/m16, imm16", 0},
	{.ADD, {.RM32, .Imm32}, .MI, false, 0x81, 0, false, ARITHMETIC, "81 /0 id", "ADD r/m32, imm32", 0},
	{.ADD, {.RM64, .Imm32}, .MI, false, 0x81, 0, true, ARITHMETIC, "REX.W + 81 /0 id", "ADD r/m64, imm32", 0},
	{.ADD, {.RM8, .R8}, .MR, false, 0x00, 0, false, ARITHMETIC, "00 /r", "ADD r/m8, r8", 0},
	{.ADD, {.RM16, .R16}, .MR, false, 0x01, 0, false, ARITHMETIC, "01 /r", "ADD r/m16, r16", 0},
	{.ADD, {.RM32, .R32}, .MR, false, 0x01, 0, false, ARITHMETIC, "01 /r", "ADD r/m32, r32", 0},
	{.ADD, {.RM64, .R64}, .MR, false, 0x01, 0, true, ARITHMETIC, "REX.W + 01 /r", "ADD r/m64, r64", 0},
	{.ADD, {.R8, .RM8}, .RM, false, 0x02, 0, false, ARITHMETIC, "02 /r", "ADD r8, r/m8", 0},
	{.ADD, {.R16, .RM16}, .RM, false, 0x03, 0, false, ARITHMETIC, "03 /r", "ADD r16, r/m16", 0},
	{.ADD, {.R32, .RM32}, .RM, false, 0x03, 0, false, ARITHMETIC, "03 /r", "ADD r32, r/m32", 0},
	{.ADD, {.R64, .RM64}, .RM, false, 0x03, 0, true, ARITHMETIC, "REX.W + 03 /r", "ADD r64, r/m64", 0},

	// SUB, Subtract.
	{.SUB, {.RM16, .Imm8}, .MI, false, 0x83, 5, false, ARITHMETIC, "83 /5 ib", "SUB r/m16, imm8", 0},
	{.SUB, {.RM32, .Imm8}, .MI, false, 0x83, 5, false, ARITHMETIC, "83 /5 ib", "SUB r/m32, imm8", 0},
	{.SUB, {.RM64, .Imm8}, .MI, false, 0x83, 5, true, ARITHMETIC, "REX.W + 83 /5 ib", "SUB r/m64, imm8", 0},
	{.SUB, {.AL, .Imm8}, .I, false, 0x2C, 0, false, ARITHMETIC, "2C ib", "SUB AL, imm8", 0},
	{.SUB, {.AX, .Imm16}, .I, false, 0x2D, 0, false, ARITHMETIC, "2D iw", "SUB AX, imm16", 0},
	{.SUB, {.EAX, .Imm32}, .I, false, 0x2D, 0, false, ARITHMETIC, "2D id", "SUB EAX, imm32", 0},
	{.SUB, {.RAX, .Imm32}, .I, false, 0x2D, 0, true, ARITHMETIC, "REX.W + 2D id", "SUB RAX, imm32", 0},
	{.SUB, {.RM8, .Imm8}, .MI, false, 0x80, 5, false, ARITHMETIC, "80 /5 ib", "SUB r/m8, imm8", 0},
	{.SUB, {.RM16, .Imm16}, .MI, false, 0x81, 5, false, ARITHMETIC, "81 /5 iw", "SUB r/m16, imm16", 0},
	{.SUB, {.RM32, .Imm32}, .MI, false, 0x81, 5, false, ARITHMETIC, "81 /5 id", "SUB r/m32, imm32", 0},
	{.SUB, {.RM64, .Imm32}, .MI, false, 0x81, 5, true, ARITHMETIC, "REX.W + 81 /5 id", "SUB r/m64, imm32", 0},
	{.SUB, {.RM8, .R8}, .MR, false, 0x28, 0, false, ARITHMETIC, "28 /r", "SUB r/m8, r8", 0},
	{.SUB, {.RM16, .R16}, .MR, false, 0x29, 0, false, ARITHMETIC, "29 /r", "SUB r/m16, r16", 0},
	{.SUB, {.RM32, .R32}, .MR, false, 0x29, 0, false, ARITHMETIC, "29 /r", "SUB r/m32, r32", 0},
	{.SUB, {.RM64, .R64}, .MR, false, 0x29, 0, true, ARITHMETIC, "REX.W + 29 /r", "SUB r/m64, r64", 0},
	{.SUB, {.R8, .RM8}, .RM, false, 0x2A, 0, false, ARITHMETIC, "2A /r", "SUB r8, r/m8", 0},
	{.SUB, {.R16, .RM16}, .RM, false, 0x2B, 0, false, ARITHMETIC, "2B /r", "SUB r16, r/m16", 0},
	{.SUB, {.R32, .RM32}, .RM, false, 0x2B, 0, false, ARITHMETIC, "2B /r", "SUB r32, r/m32", 0},
	{.SUB, {.R64, .RM64}, .RM, false, 0x2B, 0, true, ARITHMETIC, "REX.W + 2B /r", "SUB r64, r/m64", 0},

	// PUSH, Push Word, Doubleword, or Quadword Onto the Stack, and POP, Pop a
	// Value From the Stack: 64 bits wide by default in 64-bit mode. Flags
	// affected: none.
	{.PUSH, {.R64, .None}, .O, false, 0x50, 0, false, KEPT, "50+rd", "PUSH r64", 0},
	{.POP, {.R64, .None}, .O, false, 0x58, 0, false, KEPT, "58+ rd", "POP r64", 0},

	// CALL, Call Procedure, and RET, Return From Procedure: flags change only
	// with a task switch, which 64-bit mode does not have.
	{.CALL, {.Rel32, .None}, .D, false, 0xE8, 0, false, KEPT, "E8 cd", "CALL rel32", 0},
	{.CALL, {.RM64, .None}, .M, false, 0xFF, 2, false, KEPT, "FF /2", "CALL r/m64", 0},
	{.RET, {.None, .None}, .ZO, false, 0xC3, 0, false, KEPT, "C3", "RET", 0},

	// Jcc, Jump if Condition Is Met, near: JO jumps when OF is set, JB when
	// CF is. "Flags Affected: None."
	{.JO, {.Rel32, .None}, .D, true, 0x80, 0, false, KEPT, "0F 80 cd", "JO rel32", 0},
	{.JB, {.Rel32, .None}, .D, true, 0x82, 0, false, KEPT, "0F 82 cd", "JB rel32", 0},

	// UD2, Undefined Instruction: raises #UD, always. "Flags Affected: None."
	{.UD2, {.None, .None}, .ZO, true, 0x0B, 0, false, KEPT, "0F 0B", "UD2", 0},
}
