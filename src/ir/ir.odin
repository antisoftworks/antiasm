// The typed IR of AntiASM (docs/PLAN.md, Packages): a module's constants and
// functions with their typed virtual registers, contracts and bodies, lowered
// from the syntax tree by lower and checked by verify. Every name is resolved:
// an operand is a register or an immediate in the bits of its type, a call
// names its callee by index. Every instruction keeps the span of its line and
// every operand the span of its bytes, so later stages report on the source.
//
// v0 of the IR held the first slice of docs/PLAN.md, M2: integer constants,
// functions in one module, and the operations mov, add, sub, call and ret.
// AA-3.2 adds every L1 operation of M3 on registers and immediates, labels
// and jumps (docs/language.md, Operations of M2 and M3, Control flow); a body
// is then a graph of blocks (cfg.odin). What the tree holds past that is
// rejected by lower with E0905, never passed over (DECISIONS.md D19): memory
// operands, lea, data, slots and L0 blocks, each taken away by its story.
package ir

import "base:intrinsics"
import "core:strings"

import "../syntax"

Span :: syntax.Span

Type :: enum u8 {
	U8,
	U16,
	U32,
	U64,
	I8,
	I16,
	I32,
	I64,
	F32,
	F64,
	Ptr,
	V128,
	V256,
	V512,
}

// The spelling of each type, as docs/language.md writes it.
TYPE_NAMES := [Type]string {
	.U8   = "u8",
	.U16  = "u16",
	.U32  = "u32",
	.U64  = "u64",
	.I8   = "i8",
	.I16  = "i16",
	.I32  = "i32",
	.I64  = "i64",
	.F32  = "f32",
	.F64  = "f64",
	.Ptr  = "ptr",
	.V128 = "v128",
	.V256 = "v256",
	.V512 = "v512",
}

// The width of every type in bits.
TYPE_BITS := [Type]uint {
	.U8   = 8,
	.U16  = 16,
	.U32  = 32,
	.U64  = 64,
	.I8   = 8,
	.I16  = 16,
	.I32  = 32,
	.I64  = 64,
	.F32  = 32,
	.F64  = 64,
	.Ptr  = 64,
	.V128 = 128,
	.V256 = 256,
	.V512 = 512,
}

is_integer :: proc(t: Type) -> bool {
	return t <= .I64
}

is_signed :: proc(t: Type) -> bool {
	return t >= .I8 && t <= .I64
}

// A virtual register: its index in its function's registers.
Reg :: distinct int

Reg_Kind :: enum u8 {
	Param,
	Result,
	Local,
}

Register :: struct {
	name: string,
	type: Type,
	kind: Reg_Kind,
	span: Span, // its name where it is declared
}

// An immediate: the bits of the value in the type of its place, zero above
// the type's width.
Immediate :: struct {
	bits: u64,
}

// Every operand is a register or an immediate: Value has no nil, and code that
// has ruled out a register reads the immediate without asking again (the
// interpreter's read, the Win64 lowering's operand). A third kind stops the
// build here, so that code is looked at.
Value :: union #no_nil {
	Reg,
	Immediate,
}
#assert(intrinsics.type_union_variant_count(Value) == 2, "a value not a register is no longer always an immediate")

Operand :: struct {
	value: Value,
	span:  Span,
}

// What an instruction writes: always a register.
Dest :: struct {
	reg:  Reg,
	span: Span,
}

Op :: enum u8 {
	Mov,
	Add,
	Sub,
	Call,
	Ret,
	Mul,
	Div,
	Rem,
	Neg,
	And,
	Or,
	Xor,
	Not,
	Shl,
	Shr,
	Sar,
	Rol,
	Ror,
	Movzx,
	Movsx,
	Trunc,
	Bitcast,
	Jmp, // jmp .l
	Jump, // jCC a, b, .l; jz and jnz as je and jne against 0 (semantics.md CMP-6)
	Set, // setCC d, a, b
	Trap,
}

// The mnemonic of each operation, as docs/language.md writes it; jump and
// set stand for their conditions.
OP_NAMES := [Op]string {
	.Mov     = "mov",
	.Add     = "add",
	.Sub     = "sub",
	.Call    = "call",
	.Ret     = "ret",
	.Mul     = "mul",
	.Div     = "div",
	.Rem     = "rem",
	.Neg     = "neg",
	.And     = "and",
	.Or      = "or",
	.Xor     = "xor",
	.Not     = "not",
	.Shl     = "shl",
	.Shr     = "shr",
	.Sar     = "sar",
	.Rol     = "rol",
	.Ror     = "ror",
	.Movzx   = "movzx",
	.Movsx   = "movsx",
	.Trunc   = "trunc",
	.Bitcast = "bitcast",
	.Jmp     = "jmp",
	.Jump    = "jCC",
	.Set     = "setCC",
	.Trap    = "trap",
}

// The operations whose destination is also their first source.
READS_DEST :: bit_set[Op]{.Add, .Sub, .Mul, .Div, .Rem, .Neg, .And, .Or, .Xor, .Not, .Shl, .Shr, .Sar, .Rol, .Ror}

// The operations after which the next line does not run (semantics.md CF-2).
ENDS_PATH :: bit_set[Op]{.Jmp, .Ret, .Trap}

// The condition of a compare, as x64 names it (docs/language.md): e and ne
// compare the bits, b to ae unsigned values, l to ge signed ones.
Condition :: enum u8 {
	E,
	Ne,
	B,
	Be,
	A,
	Ae,
	L,
	Le,
	G,
	Ge,
}

CONDITION_NAMES := [Condition]string {
	.E  = "e",
	.Ne = "ne",
	.B  = "b",
	.Be = "be",
	.A  = "a",
	.Ae = "ae",
	.L  = "l",
	.Le = "le",
	.G  = "g",
	.Ge = "ge",
}

// An instruction's mnemonic as its line wrote it: jz and jnz are jumps on E
// and Ne whose zero was not written, so its span is empty.
mnemonic :: proc(ins: Instruction, allocator := context.allocator) -> string {
	#partial switch ins.op {
	case .Jump:
		zero := ins.sources[1].span
		if zero.start == zero.end { return "jz" if ins.condition == .E else "jnz" }
		return strings.concatenate({"j", CONDITION_NAMES[ins.condition]}, allocator)
	case .Set:
		return strings.concatenate({"set", CONDITION_NAMES[ins.condition]}, allocator)
	}
	return OP_NAMES[ins.op]
}

// What add, sub, mul and neg do with a result that does not fit
// (semantics.md INT-1, INT-2).
Policy :: enum u8 {
	None,
	Wrap,
	Trap,
}

// One operation. Most have one destination and one source, and for those of
// READS_DEST the destination is also the first source; neg and not have no
// other. A call has its destinations and its arguments in the order written.
// A jump has its label and, when conditional, its two operands; setCC its
// destination and its two operands. ret and trap have nothing.
Instruction :: struct {
	op:        Op,
	policy:    Policy,
	condition: Condition, // jump and set
	dests:     []Dest,
	sources:   []Operand,
	callee:    int, // call: the index of the function in Module.functions
	label:     int, // jmp and jump: the index of the label in Function.labels
	span:      Span, // the whole line
}

// A label of a body: the instruction it names, len(body) for one that
// stands just before the closing } (semantics.md CF-3).
Label :: struct {
	name: string, // with its dot
	at:   int,
	span: Span,
}

Convention :: enum u8 {
	C,
	Win64,
	Vectorcall,
}

Fp :: enum u8 {
	Strict,
	Reassociate,
}

// A memory region of a contract that v0 of the IR holds: a ptr parameter,
// any memory reached through it (docs/language.md, Contracts).
Region :: struct {
	param: Reg,
	span:  Span,
}

// What a function may read or what it may write. A function written with a
// contract has it declared; one with a body and none has what verify works
// out from the body; one written with --- and none has any (semantics.md
// EFF-2).
Effect :: struct {
	declared: bool,
	span:     Span, // the attribute, when declared
	any:      bool,
	regions:  []Region, // none when not any and empty
}

Function :: struct {
	name:       string,
	span:       Span, // the name
	end:        Span, // the closing } of the body, or the ---
	convention: Convention,
	entry:      bool,
	export:     Maybe(string), // the linker symbol
	fp:         Fp,
	registers:  []Register, // the parameters, then the results, then the locals
	params:     int, // how many of the registers are parameters
	results:    int, // and how many results follow them
	reads:      Effect,
	writes:     Effect,
	defined:    bool, // it has a body here; a function written with --- has none
	body:       []Instruction,
	labels:     []Label, // in the order written
	rejected:   bool, // resolve or check gave a diagnostic on it: verify leaves it, and nothing builds it
}

Constant :: struct {
	name: string,
	type: Type,
	bits: u64,
	span: Span,
}

Module :: struct {
	name:      string,
	constants: []Constant,
	functions: []Function,
	span:      Span, // the name on the module line
}

param_regs :: proc(f: Function) -> []Register {
	return f.registers[:f.params]
}

result_regs :: proc(f: Function) -> []Register {
	return f.registers[f.params:f.params + f.results]
}
