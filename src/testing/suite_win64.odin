// Tests of the Win64 lowering and assembly (src/target/x64/win64): each case
// of tests/fixtures/win64 against its dump, every instruction it gives
// encoded, the stack at every call and return worked out again from the
// instructions alone, the assembled code read back by the decoder, the
// functions run natively against the interpreter, .trap checks included, and
// the signatures and allocations the slice cannot lower, each with its
// diagnostic.
package testing

import "base:intrinsics"
import "core:fmt"
import "core:strings"

import "../ir"
import "../ir/interp"
import "../syntax"
import "../target/x64"
import "../target/x64/decode"
import "../target/x64/win64"

add_win64_tests :: proc(suite: ^Suite) {
	add(suite, "win64.lower", test_win64_lower)
	add(suite, "win64.stack", test_win64_stack)
	add(suite, "win64.assemble", test_win64_assemble)
	add(suite, "win64.native", test_win64_native)
	add(suite, "win64.probe", test_win64_probe)
	add(suite, "win64.traps", test_win64_traps)
	add(suite, "win64.rejects", test_win64_rejects)
}

// The cases that lower, each with its NAME.lower and its NAME.code.
@(private = "file")
LOWERED := [?]string{"leaf", "calls", "native", "probe", "traps"}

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
					case .MOV, .CALL, .JO, .JB, .UD2:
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

// Every function of the native case, assembled by win64.assemble and called
// from Odin through the C convention with its four arguments in RCX, RDX, R8
// and R9, gives in RAX what the interpreter gives. The arguments carry noise
// above their width, which Win64 leaves undefined and the function must not
// read. The callers among them run their callees natively too, through the
// CALL rel32 the assembly resolved.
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
	code, assembly, assembled := linked(t, module, functions)
	if !assembled { return }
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
			got, fault, called := call_at(code, assembly.starts[f.index], args)
			if !called {
				skip(t, "this system cannot run x64 code natively")
				return
			}
			got &= mask(win64.width(target.registers[target.params].type))
			expect(t, fault.at == -1 && got == want, "%s%v gives 0x%X natively (%v), 0x%X in the interpreter", target.name, args, got, fault, want)
			ran += 1
		}
	}
	expect(t, ran >= 28 && called_out >= 4, "only %d native runs, with %d calls in the code", ran, called_out)
}

// The functions as win64.assemble gives them, linked as an executable would
// be: each call left for a linker goes to a thunk of its own after the code,
// `jmp [rip + 0]` (FF 25 /4 with a zero disp32) and the address it jumps to,
// as a call to an import goes through the import's thunk. Every function
// without a body is the probe.
@(private = "file")
linked :: proc(t: ^T, module: ir.Module, functions: []win64.Function) -> (code: []byte, assembly: win64.Assembly, ok: bool) {
	failure: win64.Failure
	assembly, failure = win64.assemble(module, functions, context.temp_allocator)
	if !expect(t, failure.error == .None, "the module does not assemble: %v", failure) { return }
	out := make([dynamic]byte, context.temp_allocator)
	append(&out, ..assembly.code)
	address := u64(uintptr(rawptr(probe)))
	for fixup in assembly.fixups {
		thunk := len(out)
		append(&out, 0xFF, 0x25, 0, 0, 0, 0)
		for i in 0 ..< 8 {
			append(&out, u8(address >> uint(8 * i)))
		}
		disp := u32(i32(thunk - (fixup.at + 4)))
		for i in 0 ..< 4 {
			out[fixup.at + i] = u8(disp >> uint(8 * i))
		}
	}
	return out[:], assembly, true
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
	code, assembly, assembled := linked(t, module, functions)
	if !assembled { return }
	NOISE :: [4]u64{0x1111_2222_3333_4444, 0x5555_6666_7777_8888, 0x9999_AAAA_BBBB_CCCC, 0xDDDD_EEEE_FFFF_0000}
	ran := 0
	for f in functions {
		for x in ([?]u64{0, 7, 0xFFFF_FFFF_FFFF_FFFF}) {
			args := NOISE
			args[0] = x
			probed.calls = 0
			got, fault, called := call_at(code, assembly.starts[f.index], args)
			if !called {
				skip(t, "this system cannot run x64 code natively")
				return
			}
			name := module.functions[f.index].name
			expect(t, fault.at == -1 && probed.calls == 1, "%s(0x%X): the probe ran %d times (%v)", name, x, probed.calls, fault)
			expect(t, probed.rsp_mod == 8, "%s(0x%X): RSP was %d past a multiple of 16 at the call", name, x, (probed.rsp_mod + 8) % 16)
			expect(t, probed.args == {x, 0xFFFF_FFFE, 200, 0xFFFF}, "%s(0x%X): the probe got %X", name, x, probed.args)
			expect(t, got == (x ~ PROBE_KEY) + x, "%s(0x%X) gives 0x%X, not 0x%X", name, x, got, (x ~ PROBE_KEY) + x)
			ran += 1
		}
	}
	expect(t, ran == 6 && len(assembly.fixups) == 2, "%d probe runs, not 6, through %d thunks, not 2", ran, len(assembly.fixups))
}

// The .trap checks run natively (semantics.md INT-2, ERR-4): each function of
// the traps case, called with operands at and past the edges of its type's
// range and noise above their width, gives the interpreter's result where it
// fits, and where it does not stops on the UD2 of the very operation the
// interpreter traps in. A check stops a leaf without a frame, so the
// function returns to its caller from there (call_at).
@(private = "file")
test_win64_traps :: proc(t: ^T) {
	module, functions, ok := lowered(t, "traps")
	if !ok { return }
	code, assembly, assembled := linked(t, module, functions)
	if !assembled { return }
	EDGES :: [?]u64 {
		0, 1, 2, 0x7F, 0x80, 0xFF, 0x7FFF, 0x8000, 0xFFFF, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF,
		0x7FFF_FFFF_FFFF_FFFF, 0x8000_0000_0000_0000, 0xFFFF_FFFF_FFFF_FFFF,
	}
	NOISE :: u64(0xA5A5_A5A5_A5A5_A5A5)
	fits, trapped := 0, 0
	for f in functions {
		target := module.functions[f.index]
		if !expect(t, f.frame == 0 && len(f.saved) == 0, "%s keeps a frame, which a trap would leave behind", target.name) { continue }
		result := mask(win64.width(target.registers[target.params].type))
		for x in EDGES {
			for y in EDGES {
				args: [4]u64
				masked := make([]u64, target.params, context.temp_allocator)
				for p in 0 ..< target.params {
					bits := mask(win64.width(target.registers[p].type))
					masked[p] = (x if p == 0 else y) & bits
					args[p] = masked[p] | NOISE &~ bits
				}
				got, fault, called := call_at(code, assembly.starts[f.index], args)
				if !called {
					skip(t, "this system cannot run x64 code natively")
					return
				}
				switch outcome in interp.run(module, f.index, masked, allocator = context.temp_allocator) {
				case interp.Results:
					expect(t, fault.at == -1 && got & result == outcome.values[0], "%s%v gives 0x%X natively (%v), 0x%X in the interpreter", target.name, masked, got & result, fault, outcome.values[0])
					fits += 1
				case interp.Trap:
					site, found := site_at(assembly.traps, fault.at)
					expect(t, fault.code == STATUS_ILLEGAL_INSTRUCTION && found && site.function == f.index && site.span == outcome.span, "%s%v: the interpreter traps at %v, natively the fault is %v (%v)", target.name, masked, outcome.span, fault, site)
					trapped += 1
				case interp.Unmodelled:
					fail(t, "%s%v is unmodelled", target.name, masked)
				}
			}
		}
	}
	expect(t, fits >= 3000 && trapped >= 900, "only %d runs that fit and %d that trap", fits, trapped)

	// A fault that is no check's is told apart by its code: a load from
	// address 0 (mov rax, [0]; ret) stops on its first byte with an access
	// violation.
	LOAD_NULL :: [?]byte{0x48, 0x8B, 0x04, 0x25, 0, 0, 0, 0, 0xC3}
	load := LOAD_NULL
	_, fault, _ := call_at(load[:], 0, {})
	expect(t, fault == {STATUS_ACCESS_VIOLATION, 0}, "a load from address 0 stops with %v, not an access violation at 0", fault)
}

// The exception codes of Windows (ntstatus.h) a test looks for.
@(private = "file")
STATUS_ILLEGAL_INSTRUCTION :: u32(0xC000001D)
@(private = "file")
STATUS_ACCESS_VIOLATION :: u32(0xC0000005)

@(private = "file")
site_at :: proc(sites: []win64.Trap_Site, at: int) -> (site: win64.Trap_Site, found: bool) {
	for s in sites {
		if s.at == at { return s, true }
	}
	return
}

// Each case assembled and read back by the independent decoder
// (src/target/x64/decode) gives its NAME.code: each function's instructions
// at their offsets, a rel32 with the offset it reaches, then the calls left
// for a linker and the UD2 of each .trap check with the operation it stands
// for. Every resolved call reaches the first byte of a function, every check
// jumps to a UD2 that only it reaches, after its function's last ret, and
// every call left for a linker holds zero.
@(private = "file")
test_win64_assemble :: proc(t: ^T) {
	for name in LOWERED {
		module, functions := lowered(t, name) or_continue
		source := read_file(t, "tests", "fixtures", "win64", strings.concatenate({name, ".aasm"}, context.temp_allocator)) or_continue
		want := read_file(t, "tests", "fixtures", "win64", strings.concatenate({name, ".code"}, context.temp_allocator)) or_continue
		assembly, failure := win64.assemble(module, functions, context.temp_allocator)
		if !expect(t, failure.error == .None, "%s.aasm does not assemble: %v", name, failure) { continue }
		got := dump_code(t, name, module, source, functions, assembly) or_continue
		expect(t, got == want, "%s.aasm assembles to:\n%s\nexpected (%s.code):\n%s", name, got, name, want)
	}

	// What cannot be assembled gives no code: an instruction no form takes,
	// named by its function and operation, and more code than the limit, the
	// reach of a rel32 (here the traps case, with a limit a byte below it).
	module, functions, traps_ok := lowered(t, "traps")
	if !traps_ok { return }
	whole, _ := win64.assemble(module, functions, context.temp_allocator)
	big, too_large := win64.assemble(module, functions, context.temp_allocator, limit = len(whole.code) - 1)
	expect(t, too_large == {.Too_Large, -1, {}} && big.code == nil, "%d bytes past a limit of %d give %v", len(whole.code), len(whole.code) - 1, too_large)
	_, fits := win64.assemble(module, functions, context.temp_allocator, limit = len(whole.code))
	expect(t, fits.error == .None, "%d bytes within a limit of as many give %v", len(whole.code), fits)

	broken := make([]win64.Function, len(functions), context.temp_allocator)
	copy(broken, functions)
	last := &broken[len(broken) - 1]
	code := make([]win64.Instruction, len(last.code), context.temp_allocator)
	copy(code, last.code)
	code[1].op = win64.Native{.UD2, {x64.Register.RAX, nil}, 1}
	last.code = code
	refused, not_encoded := win64.assemble(module, broken, context.temp_allocator)
	expect(t, not_encoded == {.Not_Encoded, last.index, code[1].span} && refused.code == nil, "ud2 rax in %s gives %v", module.functions[last.index].name, not_encoded)
}

@(private = "file")
dump_code :: proc(t: ^T, name: string, m: ir.Module, source: string, functions: []win64.Function, a: win64.Assembly) -> (text: string, ok: bool) {
	out := strings.builder_make(context.temp_allocator)
	jumped := make(map[int]int, context.temp_allocator) // how many jumps reach each UD2
	for f, i in functions {
		start := a.starts[f.index]
		end := len(a.code) if i + 1 == len(functions) else a.starts[functions[i + 1].index]
		last_ret := start
		reached := make([dynamic]int, context.temp_allocator) // where the function's jumps go
		fmt.sbprintf(&out, "fn %s\n", m.functions[f.index].name)
		for at := start; at < end; {
			d, err := decode.decode(a.code[at:end])
			if !expect(t, err == .None, "%s: %s at %04X does not decode: %v", name, m.functions[f.index].name, at, err) { return }
			n := win64.Native{d.mnemonic, d.operands, d.count}
			fmt.sbprintf(&out, "  %04X  %-26s  %s", at, code_bytes(a.code[at:at + d.length]), native_text(n))
			if target, relative := d.operands[0].(x64.Relative); relative {
				reach := at + d.length + int(target.disp)
				fmt.sbprintf(&out, "  (%04X)", reach)
				#partial switch d.mnemonic {
				case .CALL:
					expect(t, is_start(a.starts, reach) || (target.disp == 0 && is_fixup(a.fixups, at + 1)), "%s: the call at %04X reaches %04X, no function", name, at, reach)
				case:
					_, site := site_at(a.traps, reach)
					expect(t, site && reach < end, "%s: the jump at %04X reaches %04X, no UD2 of its function", name, at, reach)
					append(&reached, reach)
					jumped[reach] += 1
				}
			}
			if d.mnemonic == .RET { last_ret = at }
			strings.write_string(&out, "\n")
			at += d.length
		}
		for reach in reached {
			expect(t, reach > last_ret, "%s: a jump reaches %04X, before the last ret of its function at %04X", name, reach, last_ret)
		}
	}
	for fixup in a.fixups {
		fmt.sbprintf(&out, "fixup %04X %s\n", fixup.at, m.functions[fixup.callee].name)
	}
	for site in a.traps {
		fmt.sbprintf(&out, "trap %04X %s: %s\n", site.at, m.functions[site.function].name, source[site.span.start:site.span.end])
		expect(t, jumped[site.at] == 1, "%s: %d jumps reach the UD2 at %04X", name, jumped[site.at], site.at)
	}
	return strings.to_string(out), true
}

@(private = "file")
is_start :: proc(starts: []int, at: int) -> bool {
	for s in starts {
		if s == at { return true }
	}
	return false
}

@(private = "file")
is_fixup :: proc(fixups: []win64.Fixup, at: int) -> bool {
	for f in fixups {
		if f.at == at { return true }
	}
	return false
}

@(private = "file")
code_bytes :: proc(bytes: []byte) -> string {
	out := strings.builder_make(context.temp_allocator)
	for b, i in bytes {
		fmt.sbprintf(&out, "%s%02X", " " if i > 0 else "", b)
	}
	return strings.to_string(out)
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
		case x64.Relative:
			fmt.sbprintf(&out, "next%+d", o.disp)
		}
	}
	return strings.to_string(out)
}

@(private = "file")
register_text :: proc(r: x64.Register) -> string {
	return strings.to_lower(fmt.tprint(r), context.temp_allocator)
}
