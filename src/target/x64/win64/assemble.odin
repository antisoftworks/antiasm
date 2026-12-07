// Assembly of the lowered functions (lower.odin) into x64 code
// (docs/targets/win64.md, Assembly): every instruction encoded, the functions
// one after the other in the order they were lowered, each Call a CALL rel32
// and each Trap a jump to a UD2 of its own after its function's code.
package win64

import "../../../ir"
import x64 ".."

// A call whose callee has no body here. The rel32 at `at` must hold the
// callee's address less the end of the call, at + 4: whoever places the
// callee (the linker, or the thunk of an import) writes it.
Fixup :: struct {
	at:     int,
	callee: int, // in the module's functions
}

// The UD2 of one .trap check, and the operation it stands for: a native run
// that stops on the UD2 at `at` trapped with kind overflow in that operation
// (semantics.md INT-2, ERR-4).
Trap_Site :: struct {
	at:       int,
	function: int, // in the module's functions
	span:     ir.Span,
}

Assembly :: struct {
	code:   []byte,
	starts: []int, // where each of the module's functions begins; -1 for one without a body
	fixups: []Fixup, // the calls to functions without a body
	traps:  []Trap_Site, // in the order of the code
}

// The jump a check takes when its flag is set.
@(rodata)
JUMP := [Trap_Flag]x64.Mnemonic {
	.OF = .JO,
	.CF = .JB,
}

// Why a module could not be assembled.
Error :: enum u8 {
	None,
	Not_Encoded, // an instruction no form of the encoder takes: a fault of the lowering
	Too_Large, // more code than a rel32 reaches across
}

Failure :: struct {
	error:    Error,
	function: int, // in the module's functions, for Not_Encoded; else -1
	span:     ir.Span, // the operation the instruction comes from, for Not_Encoded
}

// The most code a rel32 reaches across: within it, every offset is at most
// this far from every other.
REACH :: int(max(i32))

// The functions of one module, as `lower` gave them, in one piece of code.
// A call to a function with a body here is resolved; one to a function
// without is left as a Fixup. Each check jumps, when its flag is set, to a
// UD2 that only it leads to, placed after the last instruction of its
// function, so that the address of the fault names the operation. An
// instruction the encoder refuses, or more code than limit, is a Failure and
// no code.
assemble :: proc(m: ir.Module, functions: []Function, allocator := context.allocator, limit := REACH) -> (out: Assembly, failure: Failure) {
	context.allocator = allocator
	code := make([dynamic]byte)
	starts := make([]int, len(m.functions))
	for &start in starts {
		start = -1
	}
	calls := make([dynamic]Fixup, context.temp_allocator)
	fixups := make([dynamic]Fixup)
	traps := make([dynamic]Trap_Site)
	checks := make([dynamic]Trap_Site, context.temp_allocator) // the jumps of one function: where each rel32 is
	for f in functions {
		starts[f.index] = len(code)
		clear(&checks)
		// The function's instructions, then one UD2 for each check met in
		// them, all through the one encoding below.
		for i := 0; i < len(f.code) + len(checks); i += 1 {
			op: Op = Native{mnemonic = .UD2}
			span: ir.Span
			if i < len(f.code) {
				op, span = f.code[i].op, f.code[i].span
			} else {
				span = checks[i - len(f.code)].span
			}
			n := instruction_of(op)
			at := len(code)
			encoded, _, err := x64.encode(n.mnemonic, ..n.operands[:n.count])
			if err != .None { return {}, {.Not_Encoded, f.index, span} }
			append(&code, ..encoded.bytes[:encoded.length])
			if i >= len(f.code) {
				patch(code[:], checks[i - len(f.code)].at, at)
				append(&traps, Trap_Site{at, f.index, span})
			} else if call, is_call := op.(Call); is_call {
				append(&calls, Fixup{len(code) - 4, call.callee})
			} else if _, is_trap := op.(Trap); is_trap {
				append(&checks, Trap_Site{len(code) - 4, f.index, span})
			}
		}
	}
	if len(code) > limit { return {}, {.Too_Large, -1, {}} }
	for c in calls {
		if starts[c.callee] < 0 {
			append(&fixups, c)
		} else {
			patch(code[:], c.at, starts[c.callee])
		}
	}
	return {code[:], starts, fixups[:], traps[:]}, {.None, -1, {}}
}

// The x64 instruction an Op is: a Call is a CALL and a Trap a jump on its
// flag, each to a rel32 written once its target is known. Tested one kind at
// a time: a switch would bound the union's tag before its jump table, a way
// no Op takes.
@(private = "file")
instruction_of :: proc(op: Op) -> Native {
	if n, native := op.(Native); native { return n }
	if _, is_call := op.(Call); is_call { return {.CALL, {x64.Relative{}, nil}, 1} }
	#no_type_assert trap := op.(Trap) // neither of the others, so a Trap (Op)
	return {JUMP[trap.flag], {x64.Relative{}, nil}, 1}
}

// Writes the rel32 at `at` so that it reaches target, both offsets in the
// same code, which `assemble` keeps within REACH.
@(private = "file")
patch :: proc(code: []byte, at, target: int) {
	disp := u32(i32(target - (at + 4)))
	for i in 0 ..< 4 {
		code[at + i] = u8(disp >> uint(8 * i))
	}
}
