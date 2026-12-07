// The interpreter of the typed IR: docs/semantics.md made executable, and the
// reference every native run is compared with (semantics.md G-3). It runs v0
// of the IR (DECISIONS.md D19): mov, add and sub with their policies, call
// and ret.
//
// A run ends in one of three ways (semantics.md ERR-5): with the results, with
// a trap of a named kind at one instruction, or as unmodelled when it reaches
// a function it has no body for. Calls do not nest on aasm's own stack: the
// frames are kept in a list, so the depth limit (ERR-7) is the interpreter's
// and never the host's.
package interp

import "base:intrinsics"
import "base:runtime"

import "../../ir"

// The kinds a trap of v0 can have (semantics.md ERR-1). v0 of the IR has no
// trap operation, division or memory, so overflow and stack are the only two.
Trap_Kind :: enum u8 {
	Overflow,
	Stack,
}

// The spelling of each kind, as semantics.md ERR-1 writes it.
TRAP_NAMES := [Trap_Kind]string {
	.Overflow = "overflow",
	.Stack    = "stack",
}

// Where a run trapped: the kind, the function, the instruction's index in its
// body (its ID) and the span of its line (semantics.md ERR-5), and the
// registers of that function's call as the trap left them: every earlier
// operation has taken effect and the trapping one has not (ERR-2).
Trap :: struct {
	kind:        Trap_Kind,
	function:    int,
	instruction: int,
	span:        ir.Span,
	registers:   []u64,
}

// A run reached a function written with --- (semantics.md ERR-5): the
// function it called, and the call. When the function run is itself one,
// there is no call: function and instruction are -1 and span is its name.
// A run that reaches an operation of M3 this interpreter does not run yet
// (AA-3.9) ends here too, with callee -1, at that operation.
Unmodelled :: struct {
	callee:      int,
	function:    int,
	instruction: int,
	span:        ir.Span,
}

// The results of the function run, in order, each the bits of its type with
// zeros above its width.
Results :: struct {
	values: []u64,
}

Outcome :: union {
	Results,
	Trap,
	Unmodelled,
}

// How deep calls may nest by default (semantics.md ERR-7).
MAX_DEPTH :: 100_000

// One call in progress: its function, the next instruction, and where its
// registers start in the register file.
@(private = "file")
Frame :: struct {
	function: int,
	next:     int,
	base:     int,
}

// Runs function of module with args, the bits of its parameters in order.
// The module is one ir.check gave no error for, and args has one value per
// parameter, zero above its width. The frame of the function run counts as
// depth 1, and it always has its frame: a max_depth below 1 counts as 1. The
// results are allocated with allocator.
run :: proc(module: ir.Module, function: int, args: []u64, max_depth := MAX_DEPTH, allocator := context.allocator) -> Outcome {
	if f := module.functions[function]; !f.defined {
		return Unmodelled{function, -1, -1, f.span}
	}
	file := make([dynamic]u64)
	frames := make([dynamic]Frame)
	defer delete(file)
	defer delete(frames)

	push(&file, &frames, module, function)
	copy(file[:], args)

	for {
		frame := &frames[len(frames) - 1]
		f := module.functions[frame.function]
		at := frame.next
		ins := f.body[at]
		frame.next += 1
		regs := file[frame.base:]

		switch ins.op {
		case .Mov:
			regs[ins.dests[0].reg] = read(regs, ins.sources[0])
		case .Add, .Sub:
			dest := ins.dests[0].reg
			bits, fits := arithmetic(ins.op, f.registers[dest].type, regs[dest], read(regs, ins.sources[0]))
			if !fits && ins.policy == .Trap {
				return trap(.Overflow, frame^, at, ins.span, regs[:len(f.registers)], allocator)
			}
			regs[dest] = bits
		case .Call:
			callee := module.functions[ins.callee]
			if !callee.defined {
				return Unmodelled{ins.callee, frame.function, at, ins.span}
			}
			if len(frames) >= max_depth {
				return trap(.Stack, frame^, at, ins.span, regs[:len(f.registers)], allocator)
			}
			// push may move the file, so the caller's registers are found
			// again after it. The arguments go to the callee's parameters.
			caller := frame.base
			push(&file, &frames, module, ins.callee)
			callee_base := len(file) - len(callee.registers)
			for source, i in ins.sources {
				file[callee_base + i] = read(file[caller:], source)
			}
		case .Ret:
			results := file[frame.base + f.params:][:f.results]
			if len(frames) == 1 {
				out := make([]u64, len(results), allocator)
				copy(out, results)
				return Results{out}
			}
			caller := &frames[len(frames) - 2]
			call := module.functions[caller.function].body[caller.next - 1]
			for dest, i in call.dests {
				file[caller.base + int(dest.reg)] = results[i]
			}
			resize(&file, frame.base)
			pop(&frames)
		case .Mul, .Div, .Rem, .Neg, .And, .Or, .Xor, .Not, .Shl, .Shr, .Sar, .Rol, .Ror, .Movzx, .Movsx, .Trunc, .Bitcast, .Jmp, .Jump, .Set, .Trap:
			return Unmodelled{-1, frame.function, at, ins.span}
		}
	}
}

@(private = "file")
trap :: proc(kind: Trap_Kind, frame: Frame, at: int, span: ir.Span, regs: []u64, allocator: runtime.Allocator) -> Trap {
	kept := make([]u64, len(regs), allocator)
	copy(kept, regs)
	return Trap{kind, frame.function, at, span, kept}
}

// What run allocated for an outcome: the results, or a trap's registers.
// Unmodelled holds nothing run allocated. The switch names only the kinds
// that hold memory, so a new kind stops the build here to be looked at.
destroy :: proc(o: Outcome, allocator := context.allocator) {
	#assert(intrinsics.type_union_variant_count(Outcome) == 3, "a new kind of outcome: free here what it holds")
	#partial switch v in o {
	case Results:
		delete(v.values, allocator)
	case Trap:
		delete(v.registers, allocator)
	}
}

// A new frame for function, its registers zero at the end of the file.
@(private = "file")
push :: proc(file: ^[dynamic]u64, frames: ^[dynamic]Frame, module: ir.Module, function: int) {
	append(frames, Frame{function = function, base = len(file)})
	resize(file, len(file) + len(module.functions[function].registers))
}

@(private = "file")
read :: proc(regs: []u64, o: ir.Operand) -> u64 {
	if r, is_reg := o.value.(ir.Reg); is_reg { return regs[r] }
	#no_type_assert immediate := o.value.(ir.Immediate) // not a register, so an immediate (ir.Value)
	return immediate.bits
}

// d op s in type t (semantics.md INT-1, INT-2): the result mod 2^N, and
// whether the exact result, read in t's own range, fits it.
@(private = "file")
arithmetic :: proc(op: ir.Op, t: ir.Type, d, s: u64) -> (bits: u64, fits: bool) {
	n := ir.TYPE_BITS[t]
	mask := ~u64(0) >> (64 - n)
	if ir.is_signed(t) {
		a, b := signed(d, n), signed(s, n)
		exact := a + b if op == .Add else a - b
		limit := i128(1) << (n - 1)
		return u64(exact) & mask, exact >= -limit && exact < limit
	}
	a, b := u128(d), u128(s)
	if op == .Add { return u64(a + b) & mask, a + b <= u128(mask) }
	return u64(a - b) & mask, a >= b
}

// The bits of an n-bit register read as two's complement.
@(private = "file")
signed :: proc(bits: u64, n: uint) -> i128 {
	return i128(i64(bits << (64 - n)) >> (64 - n))
}
