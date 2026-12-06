// Tests of the Win64 lowering (src/target/x64/win64): each case of
// tests/fixtures/win64 against its dump, every instruction it gives encoded,
// the stack at every call and return worked out again from the instructions
// alone, the leaf functions run natively against the interpreter, and the
// signatures and allocations the slice cannot lower, each with its
// diagnostic.
package testing

import "base:intrinsics"
import "core:fmt"
import "core:strings"

import "../ir"
import "../ir/interp"
import "../syntax"
import "../target/x64"
import "../target/x64/win64"

add_win64_tests :: proc(suite: ^Suite) {
	add(suite, "win64.lower", test_win64_lower)
	add(suite, "win64.stack", test_win64_stack)
	add(suite, "win64.native", test_win64_native)
	add(suite, "win64.probe", test_win64_probe)
	add(suite, "win64.rejects", test_win64_rejects)
}

// The cases that lower, each with its NAME.lower.
@(private = "file")
LOWERED := [?]string{"leaf", "calls", "native", "probe"}

// A case of tests/fixtures/win64, checked and lowered.
@(private = "file")
lowered :: proc(t: ^T, name: string) -> (module: ir.Module, functions: []win64.Function, ok: bool) {
	file := strings.concatenate({name, ".aasm"}, context.temp_allocator)
	source := read_file(t, "tests", "fixtures", "win64", file) or_return
	diagnostics: []syntax.Diagnostic
	module, diagnostics = ir.check(source, context.temp_allocator)
	if !expect(t, len(diagnostics) == 0, "%s does not check:\n%s", file, rendered(file, source, diagnostics)) { return }
	functions, diagnostics = win64.lower(module, context.temp_allocator)
	if !expect(t, len(diagnostics) == 0, "%s does not lower:\n%s", file, rendered(file, source, diagnostics)) { return }
	return module, functions, true
}

// Each case lowers to its NAME.lower, and every x64 instruction in it is one
// the encoder takes.
@(private = "file")
test_win64_lower :: proc(t: ^T) {
	for name in LOWERED {
		module, functions := lowered(t, name) or_continue
		want := read_file(t, "tests", "fixtures", "win64", strings.concatenate({name, ".lower"}, context.temp_allocator)) or_continue
		got := dump_lowered(module, functions)
		expect(t, got == want, "%s.aasm lowers to:\n%s\nexpected (%s.lower):\n%s", name, got, name, want)
		for f in functions {
			for ins in f.code {
				n := ins.op.(win64.Native) or_continue
				_, _, err := x64.encode(n.mnemonic, ..n.operands[:n.count])
				expect(t, err == .None, "%s: %s does not encode: %v", module.functions[f.index].name, native_text(n), err)
			}
		}
	}
}

// The stack of every lowered function, followed from its instructions alone:
// RSP is 8 below a multiple of 16 on entry, a multiple of 16 at every call
// with 32 bytes taken below what the prologue pushed, and back where it was
// at every ret. Only push, pop and RSP's own sub and add move it, and every
// nonvolatile register the code names is one the prologue pushes.
@(private = "file")
test_win64_stack :: proc(t: ^T) {
	calls := 0
	for name in LOWERED {
		module, functions := lowered(t, name) or_continue
		for f in functions {
			fn := module.functions[f.index].name
			depth, pushed, taken := 8, 0, 0
			pushes: bit_set[x64.Register]
			for ins in f.code {
				switch op in ins.op {
				case win64.Call:
					expect(t, depth % 16 == 0, "%s: RSP is %d below a multiple of 16 at a call", fn, depth % 16)
					expect(t, taken >= win64.SHADOW, "%s: %d bytes below the saved registers at a call, not 32", fn, taken)
					calls += 1
				case win64.Trap:
				case win64.Native:
					switch op.mnemonic {
					case .PUSH:
						depth += 8
						pushed += 1
						pushes += {op.operands[0].(x64.Register)}
					case .POP:
						depth -= 8
					case .SUB, .ADD:
						if op.operands[0] != x64.Operand(x64.Register.RSP) { break }
						amount := int(op.operands[1].(x64.Immediate))
						if op.mnemonic == .SUB { amount = -amount }
						depth -= amount
						taken -= amount
					case .RET:
						expect(t, depth == 8, "%s: ret with RSP %d away from where it came in", fn, depth - 8)
					case .MOV, .CALL:
					}
					native := op
					for operand in native.operands[:native.count] {
						r := operand.(x64.Register) or_continue
						expect(t, r != .RSP || op.mnemonic == .SUB || op.mnemonic == .ADD, "%s: %s moves RSP", fn, native_text(op))
						expect(t, !nonvolatile(r) || x64.Register(x64.register_number(r)) in pushes, "%s: %s names %v, which it did not save", fn, native_text(op), r)
					}
				}
			}
			expect(t, pushed == len(f.saved), "%s: %d pushes for %d saved registers", fn, pushed, len(f.saved))
		}
	}
	expect(t, calls >= 4, "only %d calls in the cases", calls)
}

// Whether r, at any width, is one of the registers a callee must keep.
@(private = "file")
nonvolatile :: proc(r: x64.Register) -> bool {
	for n in win64.NONVOLATILE {
		if x64.register_number(r) == x64.register_number(n) && !x64.is_high_byte(r) { return true }
	}
	return false
}

// Every function of the native case, encoded and called from Odin through
// the C convention with its four arguments in RCX, RDX, R8 and R9, gives in
// RAX what the interpreter gives. The arguments carry noise above their
// width, which Win64 leaves undefined and the function must not read. The
// callers among them run their callees natively too: until the assembly of
// AA-2.7a, the test makes each Call `mov r11, ADDRESS` and `call r11`, R11
// being the lowering's scratch, which holds nothing at a call.
@(private = "file")
test_win64_native :: proc(t: ^T) {
	module, functions, ok := lowered(t, "native")
	if !ok { return }
	ARGS :: [?][4]u64 {
		{0, 0, 0, 0},
		{1, 2, 3, 4},
		{0xFFFFFFFFFFFFFFFF, 0x8000000000000000, 0x7FFFFFFFFFFFFFFF, 1},
		{0xA5A5A5A5_12345678, 0x5A5A5A5A_87654321, 0xDEADBEEF_0000FFFF, 0x01234567_89ABCDEF},
	}
	code, offsets, addresses, assembled_ok := assembled(t, module, functions)
	if !assembled_ok { return }
	ran, called_out := 0, 0
	for f in functions {
		target := module.functions[f.index]
		for ins in f.code {
			if _, is_call := ins.op.(win64.Call); is_call { called_out += 1 }
		}
		for args in ARGS {
			masked := make([]u64, target.params, context.temp_allocator)
			for p in 0 ..< target.params {
				masked[p] = args[p] & mask(win64.width(target.registers[p].type))
			}
			outcome := interp.run(module, f.index, masked, allocator = context.temp_allocator)
			want := outcome.(interp.Results).values[0]
			got, called := call_at(code, offsets[f.index], addresses, args)
			if !called {
				skip(t, "this system cannot run x64 code natively")
				return
			}
			got &= mask(win64.width(target.registers[target.params].type))
			expect(t, got == want, "%s%v gives 0x%X natively, 0x%X in the interpreter", target.name, args, got, want)
			ran += 1
		}
	}
	expect(t, ran >= 28 && called_out >= 4, "only %d native runs, with %d calls in the code", ran, called_out)
}

// All the functions in one piece of code, each at its offset. Until the
// assembly of AA-2.7a, each Call becomes `mov r11, ADDRESS` and `call r11`
// (R11 being the lowering's scratch, which holds nothing at a call): to the
// callee's offset, written by call_at, or for a function without a body to
// the probe.
@(private = "file")
assembled :: proc(t: ^T, module: ir.Module, functions: []win64.Function) -> (code: []byte, offsets: []int, addresses: []Address, ok: bool) {
	out := make([dynamic]byte, context.temp_allocator)
	offsets = make([]int, len(module.functions), context.temp_allocator)
	calls := make([dynamic][2]int, context.temp_allocator) // where an address goes, and its callee
	for f in functions {
		offsets[f.index] = len(out)
		for ins in f.code {
			n: win64.Native
			switch op in ins.op {
			case win64.Native:
				n = op
			case win64.Call:
				// An immediate that needs all 64 bits, so the form is B8+ io.
				address := x64.Immediate(0x7FFF_FFFF_FFFF_FFFF)
				if !module.functions[op.callee].defined { address = x64.Immediate(uintptr(rawptr(probe))) }
				far, _, far_err := x64.encode(.MOV, x64.Register.R11, address)
				if !expect(t, far_err == .None, "mov r11, 0x%X does not encode: %v", i64(address), far_err) { return }
				append(&out, ..far.bytes[:far.length])
				if module.functions[op.callee].defined { append(&calls, [2]int{len(out) - 8, op.callee}) }
				n = {mnemonic = .CALL, operands = {x64.Register.R11, nil}, count = 1}
			case win64.Trap:
				fail(t, "%s: a native case has a .trap", module.functions[f.index].name)
				return
			}
			encoded, _, err := x64.encode(n.mnemonic, ..n.operands[:n.count])
			if !expect(t, err == .None, "%s: %s does not encode: %v", module.functions[f.index].name, native_text(n), err) { return }
			append(&out, ..encoded.bytes[:encoded.length])
		}
	}
	addresses = make([]Address, len(calls), context.temp_allocator)
	for c, i in calls {
		addresses[i] = {c[0], offsets[c[1]]}
	}
	return out[:], offsets, addresses, true
}

// What the probe saw at its last call.
@(private = "file")
Probe :: struct {
	args:    [4]u64,
	rsp_mod: uintptr, // RSP modulo 16 on entry
	calls:   int,
}

@(private = "file")
probed: Probe

@(private = "file")
PROBE_KEY :: 0x5A5A_5A5A_5A5A_5A5A

// The function without a body of tests/fixtures/win64/probe.aasm, outside
// AntiASM: it records its arguments at their widths and RSP on entry, where
// Win64 has the return address 8 below a multiple of 16, and writes all 32
// bytes of shadow space above it, which a caller that left none would lose
// values to.
@(private = "file")
probe :: proc "c" (a: u64, b: i32, c: u8, d: u16) -> u64 {
	at := uintptr(intrinsics.address_of_return_address())
	probed = {{a, u64(u32(b)), u64(c), u64(d)}, at % 16, probed.calls + 1}
	shadow := ([^]u64)(rawptr(at + 8))
	for i in 0 ..< 4 {
		shadow[i] = 0xCCCC_CCCC_CCCC_CCCC
	}
	return a ~ PROBE_KEY
}

// The lowered callers of probe.aasm called natively, with noise in every
// argument register: the probe sees RSP 8 below a multiple of 16 on entry,
// its arguments at their own widths, and its writes to the shadow space
// change nothing the callers keep.
@(private = "file")
test_win64_probe :: proc(t: ^T) {
	module, functions, ok := lowered(t, "probe")
	if !ok { return }
	code, offsets, addresses, assembled_ok := assembled(t, module, functions)
	if !assembled_ok { return }
	NOISE :: [4]u64{0x1111_2222_3333_4444, 0x5555_6666_7777_8888, 0x9999_AAAA_BBBB_CCCC, 0xDDDD_EEEE_FFFF_0000}
	ran := 0
	for f in functions {
		for x in ([?]u64{0, 7, 0xFFFF_FFFF_FFFF_FFFF}) {
			args := NOISE
			args[0] = x
			probed.calls = 0
			got, called := call_at(code, offsets[f.index], addresses, args)
			if !called {
				skip(t, "this system cannot run x64 code natively")
				return
			}
			name := module.functions[f.index].name
			expect(t, probed.calls == 1, "%s(0x%X): the probe ran %d times", name, x, probed.calls)
			expect(t, probed.rsp_mod == 8, "%s(0x%X): RSP was %d past a multiple of 16 at the call", name, x, (probed.rsp_mod + 8) % 16)
			expect(t, probed.args == {x, 0xFFFF_FFFE, 200, 0xFFFF}, "%s(0x%X): the probe got %X", name, x, probed.args)
			expect(t, got == (x ~ PROBE_KEY) + x, "%s(0x%X) gives 0x%X, not 0x%X", name, x, got, (x ~ PROBE_KEY) + x)
			ran += 1
		}
	}
	expect(t, ran == 6, "%d probe runs, not 6", ran)
}

@(private = "file")
mask :: proc(bits: int) -> u64 {
	return ~u64(0) >> uint(64 - bits)
}

// Each case of tests/fixtures/win64/rejected checks with no diagnostic and
// gives in lowering exactly its NAME.stderr.
@(private = "file")
test_win64_rejects :: proc(t: ^T) {
	CASES :: [?]string{"signatures", "spills"}
	for name in CASES {
		file := strings.concatenate({name, ".aasm"}, context.temp_allocator)
		source := read_file(t, "tests", "fixtures", "win64", "rejected", file) or_continue
		want := read_file(t, "tests", "fixtures", "win64", "rejected", strings.concatenate({name, ".stderr"}, context.temp_allocator)) or_continue
		module, checked := ir.check(source, context.temp_allocator)
		if !expect(t, len(checked) == 0, "%s does not check:\n%s", file, rendered(file, source, checked)) { continue }
		functions, diagnostics := win64.lower(module, context.temp_allocator)
		got := rendered(file, source, diagnostics)
		expect(t, functions == nil && got == want, "%s gives:\n%s\nexpected (%s.stderr):\n%s", file, got, name, want)
	}
}

// The lowered functions as text: each function's saved registers, frame and
// homes, then its instructions in Intel order.
@(private = "file")
dump_lowered :: proc(m: ir.Module, functions: []win64.Function) -> string {
	out := strings.builder_make(context.temp_allocator)
	for f in functions {
		source := m.functions[f.index]
		fmt.sbprintf(&out, "fn %s frame=%d saved=", source.name, f.frame)
		for r, i in f.saved {
			fmt.sbprintf(&out, "%s%s", "," if i > 0 else "", register_text(r))
		}
		strings.write_string(&out, "\n")
		if len(source.registers) > 0 {
			strings.write_string(&out, " ")
			for r, i in source.registers {
				fmt.sbprintf(&out, " %s=%s", r.name, register_text(f.homes[i]))
			}
			strings.write_string(&out, "\n")
		}
		for ins in f.code {
			switch op in ins.op {
			case win64.Native:
				fmt.sbprintf(&out, "  %s\n", native_text(op))
			case win64.Call:
				fmt.sbprintf(&out, "  call %s\n", m.functions[op.callee].name)
			case win64.Trap:
				fmt.sbprintf(&out, "  trap.%s\n", strings.to_lower(fmt.tprint(op.flag), context.temp_allocator))
			}
		}
	}
	return strings.to_string(out)
}

@(private = "file")
native_text :: proc(n: win64.Native) -> string {
	out := strings.builder_make(context.temp_allocator)
	strings.write_string(&out, strings.to_lower(fmt.tprint(n.mnemonic), context.temp_allocator))
	n := n
	for operand, i in n.operands[:n.count] {
		strings.write_string(&out, " " if i == 0 else ", ")
		switch o in operand {
		case x64.Register:
			strings.write_string(&out, register_text(o))
		case x64.Immediate:
			fmt.sbprintf(&out, "%d", i64(o))
		case x64.Rip_Relative:
			fmt.sbprintf(&out, "[rip + %d]", o.disp)
		}
	}
	return strings.to_string(out)
}

@(private = "file")
register_text :: proc(r: x64.Register) -> string {
	return strings.to_lower(fmt.tprint(r), context.temp_allocator)
}
