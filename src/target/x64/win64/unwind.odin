// Unwind data (docs/targets/win64.md, Unwind data): the UNWIND_INFO that
// tells Windows how a function's prologue moved RSP, so that an exception or
// a debugger can walk the stack through it. Format: Microsoft's "x64
// exception handling" (learn.microsoft.com/cpp/build/exception-handling-x64).
package win64

import x64 ".."

// A 64-bit nonvolatile register the prologue pushes (UWOP_PUSH_NONVOL).
Push :: distinct x64.Register

// Bytes the prologue takes from RSP with `sub rsp`, 8 to 128 in steps of 8
// (UWOP_ALLOC_SMALL). More comes with spills, in M3.
Alloc :: distinct int

Prolog_Op :: union {
	Push,
	Alloc,
}

// One instruction of a prologue, and where it ends: the offset from the
// function's start of the byte after it.
Prolog_Step :: struct {
	end: int,
	op:  Prolog_Op,
}

// The operations of an unwind code (UNWIND_CODE.UnwindOp).
@(private = "file")
UWOP_PUSH_NONVOL :: 0
@(private = "file")
UWOP_ALLOC_SMALL :: 2

// The UNWIND_INFO of a function whose prologue is steps, in their order,
// with no frame pointer and no handler: version 1, the prologue's size, one
// unwind code per step, the last step first, padded to an even count. ok is
// false, and nothing is made, when a step is not one this format can say:
// an end not after the step before it or past 255, a register that is not a
// 64-bit general one, an allocation outside 8 to 128 or not a multiple of 8,
// or a step with no op, which reads as an allocation of 0.
unwind_info :: proc(steps: []Prolog_Step, allocator := context.allocator) -> (info: []byte, ok: bool) {
	// Each step's UnwindOp and OpInfo. Ends rise from 1 to at most 255, so a
	// prologue the format can say has at most 255 steps.
	ops: [255]u8
	end := 0
	for s, n in steps {
		if s.end <= end || s.end > 255 { return }
		end = s.end
		if push, is_push := s.op.(Push); is_push {
			if x64.register_width(x64.Register(push)) != 64 { return }
			ops[n] = UWOP_PUSH_NONVOL | x64.register_number(x64.Register(push)) << 4
		} else if size, _ := s.op.(Alloc); size < 8 || size > 128 || size % 8 != 0 {
			return
		} else {
			ops[n] = UWOP_ALLOC_SMALL | u8((int(size) - 8) / 8) << 4
		}
	}
	codes := len(steps) + len(steps) % 2
	info = make([]byte, 4 + 2 * codes, allocator)
	info[0] = 1 // Version 1, no flags
	info[1] = u8(end) // SizeOfProlog
	info[2] = u8(len(steps)) // CountOfCodes, without the padding
	// info[3]: no frame register
	for s, n in steps {
		code := info[4 + 2 * (len(steps) - 1 - n):]
		code[0] = u8(s.end)
		code[1] = ops[n]
	}
	return info, true
}
