// Lowering of the IR's first slice (src/ir, DECISIONS.md D19) to x64 under
// the Windows x64 calling convention (docs/targets/win64.md, Lowering).
//
// Parameters arrive in RCX, RDX, R8 and R9 and the result leaves in RAX, for
// the "c", "win64" and "vectorcall" conventions alike: in the slice every
// value is an integer or a ptr, which all three pass in the same positional
// slots. Allocation is trivial, as the slice allows: a function has no
// branches, so each virtual register keeps one x64 register for the whole
// function. At every call the stack is 16-byte aligned with 32 bytes of
// shadow space below the return address. What the slice's lowering cannot
// pass, return or keep in a register is E0905, never built wrong.
//
// A call names its callee by index, and a .trap operation's check is one
// instruction that names the flag it reads: placing the code and choosing
// how a trap shows natively (ERR-4) are the assembly's (assemble.odin), not
// the lowering's.
package win64

import "base:intrinsics"
import "core:fmt"

import "../../../ir"
import "../../../syntax"
import x64 ".."

// The registers of the first four parameter positions.
@(rodata)
ARGUMENTS := [4]x64.Register{.RCX, .RDX, .R8, .R9}

RESULT :: x64.Register.RAX

// Holds an immediate no form of an operation takes. It is volatile, so no
// function saves it, and it is never allocated.
SCRATCH :: x64.Register.R11

// What a function that calls nothing keeps its locals in, before it takes a
// register it has to save. RAX and the parameters' registers come first, as
// the result and the parameters take them.
@(rodata)
VOLATILE := [?]x64.Register{.RAX, .RCX, .RDX, .R8, .R9, .R10}

// The registers a callee must give back as it found them, RSP aside. A
// function that calls keeps every value in these, as a call may change all
// the others.
@(rodata)
NONVOLATILE := [?]x64.Register{.RBX, .RSI, .RDI, .R12, .R13, .R14, .R15, .RBP}

// The space a caller leaves below the return address for the callee's four
// register parameters.
SHADOW :: 32

// One x64 instruction, as x64.encode takes it: the operands past count are
// nil.
Native :: struct {
	mnemonic: x64.Mnemonic,
	operands: [2]x64.Operand,
	count:    int,
}

// A near call to the function at this index of the module.
Call :: struct {
	callee: int,
}

// The status flag a .trap check reads: OF for a signed type, CF for an
// unsigned one or a ptr.
Trap_Flag :: enum u8 {
	OF,
	CF,
}

// A .trap operation's check: the operation before it overflowed when this
// flag is set, and then the program traps with kind overflow (semantics.md
// INT-2). The assembly makes it a jump to a UD2 of its own (assemble.odin).
Trap :: struct {
	flag: Trap_Flag,
}

// Every instruction is one of the three, never none.
Op :: union #no_nil {
	Native,
	Call,
	Trap,
}

Instruction :: struct {
	op:   Op,
	span: ir.Span, // the line of the IR it comes from; the function's name for the prologue
}

Function :: struct {
	index: int, // in the module's functions
	homes: []x64.Register, // the 64-bit register of each virtual register
	saved: []x64.Register, // the nonvolatile registers the prologue pushes, in order
	frame: int, // what the prologue then takes from RSP
	code:  []Instruction,
}

// The functions of the module that have a body, lowered. The module is one
// `ir.check` gave no diagnostic for. With any diagnostic, nothing is lowered.
lower :: proc(m: ir.Module, allocator := context.allocator) -> (functions: []Function, diagnostics: []syntax.Diagnostic) {
	context.allocator = allocator
	found := make([dynamic]syntax.Diagnostic)
	// A function whose signature the slice cannot lower is not lowered, nor
	// is one that calls it; the others still are, for their own diagnostics.
	passable := make([]bool, len(m.functions), context.temp_allocator)
	for f, i in m.functions {
		before := len(found)
		signature(&found, f)
		passable[i] = len(found) == before
	}
	lowered := make([dynamic]Function)
	for f, i in m.functions {
		if !f.defined || !passable[i] { continue }
		if out, ok := function(&found, m, i, passable); ok { append(&lowered, out) }
	}
	if len(found) > 0 {
		syntax.sort_diagnostics(found[:])
		return nil, found[:]
	}
	return lowered[:], nil
}

// What the slice cannot pass or return: a register that is not an integer
// or a ptr, a fifth parameter, which goes on the stack, and a second result,
// as one register returns one value. Callers rely on the signature, so every
// function is checked, with a body or without.
@(private = "file")
signature :: proc(found: ^[dynamic]syntax.Diagnostic, f: ir.Function) {
	for r in f.registers {
		if r.type != .Ptr && !ir.is_integer(r.type) {
			later(found, fmt.aprintf("the %s register %s", ir.TYPE_NAMES[r.type], r.name), r.span)
		}
	}
	if f.params > len(ARGUMENTS) {
		later(found, "a fifth parameter (Win64 passes it on the stack)", f.registers[len(ARGUMENTS)].span)
	}
	if f.results > 1 {
		later(found, "a second result (Win64 returns one, in rax)", f.registers[f.params + 1].span)
	}
}

// The operations of the IR this lowering takes: those of M2's slice.
@(private = "file")
LOWERED :: bit_set[ir.Op]{.Mov, .Add, .Sub, .Call, .Ret}

@(private = "file")
later :: proc(found: ^[dynamic]syntax.Diagnostic, construct: string, span: ir.Span) {
	append(found, syntax.diagnostic(.E0905, span, {{"construct", construct}}))
}

@(private = "file")
Lowering :: struct {
	module:   ir.Module,
	function: ir.Function,
	calls:    bool,
	homes:    []x64.Register,
	saved:    []x64.Register,
	frame:    int,
	code:     [dynamic]Instruction,
	span:     ir.Span,
}

@(private = "file")
function :: proc(found: ^[dynamic]syntax.Diagnostic, m: ir.Module, index: int, passable: []bool) -> (out: Function, ok: bool) {
	f := m.functions[index]
	l := Lowering{module = m, function = f, span = f.span}
	// The operations M3 adds to the IR are lowered by its x64 stories; a
	// body that has one is E0905 until then (D20).
	for ins in f.body {
		if ins.op in LOWERED { continue }
		later(found, fmt.aprintf("%s in the Win64 lowering", ir.mnemonic(ins)), ins.span)
		return
	}
	for ins in f.body {
		if ins.op != .Call { continue }
		if !passable[ins.callee] { return }
		l.calls = true
	}
	if !allocate(found, &l) { return }

	// Win64 enters with RSP 8 below a multiple of 16, the return address
	// pushed. Each push takes 8 more; a caller needs RSP a multiple of 16 at
	// its call and the shadow space free below the return address.
	if l.calls { l.frame = SHADOW + (8 if len(l.saved) % 2 == 0 else 0) }

	for r in l.saved {
		native(&l, .PUSH, r)
	}
	if l.frame > 0 { native(&l, .SUB, x64.Register.RSP, x64.Immediate(l.frame)) }
	if l.calls {
		for p in 0 ..< f.params {
			bits := width(f.registers[p].type)
			native(&l, .MOV, at_width(l.homes[p], bits), at_width(ARGUMENTS[p], bits))
		}
	}
	for ins in f.body {
		l.span = ins.span
		instruction(&l, ins)
	}
	return Function{index, l.homes, l.saved, l.frame, l.code[:]}, true
}

// One x64 register for each virtual register. In a function that calls
// nothing the parameters stay where they arrive and the result is made in
// RAX; the other registers take what is free, volatile first. In one that
// calls, every register is nonvolatile.
@(private = "file")
allocate :: proc(found: ^[dynamic]syntax.Diagnostic, l: ^Lowering) -> bool {
	f := l.function
	l.homes = make([]x64.Register, len(f.registers))
	taken: bit_set[x64.Register]
	first := 0
	free := make([dynamic]x64.Register, context.temp_allocator)
	if !l.calls {
		for p in 0 ..< f.params {
			l.homes[p] = ARGUMENTS[p]
			taken += {ARGUMENTS[p]}
		}
		if f.results == 1 {
			l.homes[f.params] = RESULT
			taken += {RESULT}
		}
		first = f.params + f.results
		append(&free, ..VOLATILE[:])
	}
	append(&free, ..NONVOLATILE[:])
	saved := make([dynamic]x64.Register)
	next := 0
	for r in first ..< len(f.registers) {
		for next < len(free) && (free[next] in taken) {
			next += 1
		}
		if next == len(free) {
			later(found, fmt.aprintf("spilling register %s to the stack", f.registers[r].name), f.registers[r].span)
			return false
		}
		l.homes[r] = free[next]
		taken += {free[next]}
		if next >= len(free) - len(NONVOLATILE) { append(&saved, free[next]) }
	}
	l.saved = saved[:]
	return true
}

@(private = "file")
instruction :: proc(l: ^Lowering, ins: ir.Instruction) {
	f := l.function
	#partial switch ins.op {
	case .Mov:
		d := ins.dests[0].reg
		bits := width(f.registers[d].type)
		native(l, .MOV, at_width(l.homes[d], bits), operand(l, ins.sources[0].value, bits))
	case .Add, .Sub:
		d := ins.dests[0].reg
		type := f.registers[d].type
		bits := width(type)
		mnemonic := x64.Mnemonic.ADD if ins.op == .Add else .SUB
		source := operand(l, ins.sources[0].value, bits)
		// add and sub take at most a sign-extended imm32 at 64 bits.
		if value, immediate := source.(x64.Immediate); immediate && bits == 64 && i64(i32(value)) != i64(value) {
			native(l, .MOV, SCRATCH, value)
			source = SCRATCH
		}
		native(l, mnemonic, at_width(l.homes[d], bits), source)
		if ins.policy == .Trap { emit(l, Trap{Trap_Flag.OF if ir.is_signed(type) else .CF}) }
	case .Call:
		callee := l.module.functions[ins.callee]
		for arg, i in ins.sources {
			bits := width(callee.registers[i].type)
			native(l, .MOV, at_width(ARGUMENTS[i], bits), operand(l, arg.value, bits))
		}
		emit(l, Call{ins.callee})
		for dest in ins.dests {
			d := dest.reg
			bits := width(f.registers[d].type)
			native(l, .MOV, at_width(l.homes[d], bits), at_width(RESULT, bits))
		}
	case .Ret:
		if f.results == 1 && l.calls {
			bits := width(f.registers[f.params].type)
			native(l, .MOV, at_width(RESULT, bits), at_width(l.homes[f.params], bits))
		}
		if l.frame > 0 { native(l, .ADD, x64.Register.RSP, x64.Immediate(l.frame)) }
		#reverse for r in l.saved {
			native(l, .POP, r)
		}
		native(l, .RET)
	}
}

@(private = "file")
operand :: proc(l: ^Lowering, v: ir.Value, bits: int) -> x64.Operand {
	if r, is_register := v.(ir.Reg); is_register { return at_width(l.homes[r], bits) }
	#no_type_assert immediate := v.(ir.Immediate) // not a register, so an immediate (ir.Value)
	return x64.Immediate(i64(immediate.bits))
}

@(private = "file")
native :: proc(l: ^Lowering, mnemonic: x64.Mnemonic, operands: ..x64.Operand) {
	n := Native{mnemonic = mnemonic, count = len(operands)}
	copy(n.operands[:], operands)
	emit(l, n)
}

@(private = "file")
emit :: proc(l: ^Lowering, op: Op) {
	append(&l.code, Instruction{op, l.span})
}

// The width of a register of the slice in bits: an integer's, or 64 for a
// ptr.
width :: proc(t: ir.Type) -> int {
	if t == .Ptr { return 64 }
	return int(ir.TYPE_BITS[t])
}

// The register of the same number as the 64-bit register r, bits wide: the
// groups of x64.Register run 64, 32, 16 and 8 bits, sixteen each.
at_width :: proc(r: x64.Register, bits: int) -> x64.Register {
	group := 3 - int(intrinsics.count_trailing_zeros(uint(bits / 8)))
	return x64.Register(int(r) + 16 * group)
}
