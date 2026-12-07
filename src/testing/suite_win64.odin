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
import "core:os"
import "core:strings"

import "../format/pe"
import "../ir"
import "../ir/interp"
import "../process"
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
	add(suite, "win64.unwind", test_win64_unwind)
	add(suite, "win64.entry", test_win64_entry)
	add(suite, "win64.entry.runs", test_win64_entry_runs)
	add(suite, "win64.entry.lookup", test_win64_entry_lookup)
}

// UNWIND_INFO byte for byte, from the x64 exception handling documentation:
// the stub's one allocation, a prologue of two pushes and an allocation
// (the codes last step first, padded to an even count), an empty prologue,
// and each step the format cannot say refused.
@(private = "file")
test_win64_unwind :: proc(t: ^T) {
	Case :: struct {
		name:  string,
		steps: []win64.Prolog_Step,
		want:  []byte, // nil: refused
	}
	cases := [?]Case{
		{"the stub's", {{4, win64.Alloc(40)}}, {1, 4, 1, 0, 0x04, 0x42, 0, 0}},
		// push rbx (53), push r12 (41 54), sub rsp, 32 (48 83 EC 20)
		{"two pushes and 32", {{1, win64.Push(.RBX)}, {3, win64.Push(.R12)}, {7, win64.Alloc(32)}}, {1, 7, 3, 0, 0x07, 0x32, 0x03, 0xC0, 0x01, 0x30, 0, 0}},
		{"8 and 128, the edges", {{4, win64.Alloc(8)}, {255, win64.Alloc(128)}}, {1, 255, 2, 0, 0xFF, 0xF2, 0x04, 0x02}},
		{"no prologue", {}, {1, 0, 0, 0}},
		{"an end at 0", {{0, win64.Push(.RBX)}}, nil},
		{"an end not after the one before", {{2, win64.Push(.RBX)}, {2, win64.Push(.RSI)}}, nil},
		{"an end past 255", {{256, win64.Alloc(8)}}, nil},
		{"a 32-bit register", {{1, win64.Push(.EBX)}}, nil},
		{"an allocation of 0", {{4, win64.Alloc(0)}}, nil},
		{"an allocation of 136", {{4, win64.Alloc(136)}}, nil},
		{"an allocation of 12", {{4, win64.Alloc(12)}}, nil},
		{"a step with no op", {{4, nil}}, nil},
	}
	for c in cases {
		info, ok := win64.unwind_info(c.steps, context.temp_allocator)
		if c.want == nil {
			expect(t, !ok && info == nil, "%s: made %v, expected a refusal", c.name, info)
		} else if expect(t, ok, "%s: refused", c.name) {
			same_bytes(t, c.name, info, c.want)
		}
	}
}

// The stub byte for byte, and where its two fields and its prologue are.
@(private = "file")
test_win64_entry :: proc(t: ^T) {
	stub := win64.entry(context.temp_allocator)
	want := []byte{
		0x48, 0x83, 0xEC, 0x28, //            sub rsp, 40
		0xE8, 0, 0, 0, 0, //                  call main
		0x89, 0xC1, //                        mov ecx, eax
		0xFF, 0x15, 0, 0, 0, 0, //            call [rip + slot]
		0x0F, 0x0B, //                        ud2
	}
	same_bytes(t, "the entry stub", stub.code, want)
	expect(t, stub.main_call == 5 && stub.exit_call == 0xD, "the fields at 0x%X and 0x%X, expected 0x5 and 0xD", stub.main_call, stub.exit_call)
	same_bytes(t, "the stub's UNWIND_INFO", stub.unwind, []byte{1, 4, 1, 0, 0x04, 0x42, 0, 0})

	// The stub's constants are what the encoder and unwind_info give: each
	// instruction, its two fields at the ends of the calls, and the
	// prologue's one step.
	encoded := make([dynamic]byte, context.temp_allocator)
	ends: [5]int
	Instruction :: struct {
		mnemonic: x64.Mnemonic,
		operands: [2]x64.Operand,
		count:    int,
	}
	instructions := [5]Instruction{
		{.SUB, {x64.Register.RSP, x64.Immediate(win64.ENTRY_FRAME)}, 2},
		{.CALL, {x64.Relative{}, nil}, 1},
		{.MOV, {x64.Register.ECX, x64.Register.EAX}, 2},
		{.CALL, {x64.Rip_Relative{}, nil}, 1},
		{.UD2, {}, 0},
	}
	for &ins, n in instructions {
		e, _, err := x64.encode(ins.mnemonic, ..ins.operands[:ins.count])
		expect(t, err == .None, "%v does not encode: %v", ins.mnemonic, err)
		append(&encoded, ..e.bytes[:e.length])
		ends[n] = len(encoded)
	}
	same_bytes(t, "the stub as the encoder gives it", stub.code, encoded[:])
	expect(t, stub.main_call == ends[1] - 4 && stub.exit_call == ends[3] - 4, "the fields at 0x%X and 0x%X, the calls end at 0x%X and 0x%X", stub.main_call, stub.exit_call, ends[1], ends[3])
	steps := [?]win64.Prolog_Step{{ends[0], win64.Alloc(win64.ENTRY_FRAME)}}
	info, said := win64.unwind_info(steps[:], context.temp_allocator)
	if expect(t, said, "unwind_info refuses the stub's prologue") {
		same_bytes(t, "the stub's UNWIND_INFO as unwind_info gives it", stub.unwind, info)
	}
}

// tests/fixtures/win64/entry.aasm made into a program: its functions as
// win64.assemble gives them, then the stub, which is the entry, calling the
// #entry function and ExitProcess, with the stub's unwind data. main and
// the stub, by their offsets in the code, are returned with it.
@(private = "file")
Entry_Program :: struct {
	program:    pe.Program,
	stub, main: int,
	exit_code:  u32, // what the interpreter says main returns
}

@(private = "file")
ENTRY_IMPORTS := [?]pe.Import{{"kernel32.dll", {"ExitProcess"}}}

@(private = "file")
entry_program :: proc(t: ^T) -> (out: Entry_Program, ok: bool) {
	module, functions := lowered(t, "entry") or_return
	assembly, failure := win64.assemble(module, functions, context.temp_allocator)
	if !expect(t, failure.error == .None && len(assembly.fixups) == 0, "entry.aasm assembles to %v with %d calls left", failure, len(assembly.fixups)) { return }
	entry := -1
	for f, n in module.functions {
		if f.entry { entry = n }
	}
	outcome := interp.run(module, entry, nil, allocator = context.temp_allocator)
	out.exit_code = u32(outcome.(interp.Results).values[0])

	stub := win64.entry(context.temp_allocator)
	code := make([dynamic]byte, context.temp_allocator)
	append(&code, ..assembly.code)
	out.stub = len(code)
	out.main = assembly.starts[entry]
	append(&code, ..stub.code)
	fixups := make([]pe.Fixup, 2, context.temp_allocator)
	fixups[0] = {offset = out.stub + stub.main_call, target = pe.Code_Offset(out.main)}
	fixups[1] = {offset = out.stub + stub.exit_call, target = pe.Import_Slot{0, 0}}
	unwind := make([]pe.Unwind, 1, context.temp_allocator)
	unwind[0] = {out.stub, len(code), stub.unwind}
	out.program = {code = code[:], entry = out.stub, imports = ENTRY_IMPORTS[:], fixups = fixups, functions = unwind}
	return out, true
}

// The program written to build/win64/NAME.exe.
@(private = "file")
entry_exe :: proc(t: ^T, e: Entry_Program, name: string) -> (path: string, ok: bool) {
	image, err := pe.write(e.program, context.temp_allocator)
	if !expect(t, err.kind == .None, "the program is not written: %v", err) { return }
	folder := build_folder(t, "win64") or_return
	path = path_of(folder, name)
	if write_err := os.write_entire_file(path, image); !expect(t, write_err == nil, "cannot write %s: %v", path, write_err) { return }
	return path, true
}

// Windows runs the program: the stub calls main, and main's u32, all 32
// bits of it, is the exit code ExitProcess is given, as the interpreter has
// main return.
@(private = "file")
test_win64_entry_runs :: proc(t: ^T) {
	if ODIN_OS != .Windows || ODIN_ARCH != .amd64 {
		skip(t, "this is a Windows x64 program")
		return
	}
	e, made := entry_program(t)
	if !made { return }
	expect(t, e.exit_code == 0x12345678, "the interpreter gives 0x%X, the fixture means 0x12345678", e.exit_code)
	path, written := entry_exe(t, e, "entry.exe")
	if !written { return }
	result, started := process.run({path}, 30_000, context.temp_allocator)
	if !expect(t, started, "%s did not start", path) { return }
	expect(t, !result.timed_out && u32(result.code) == e.exit_code, "exit code 0x%X, timed out %v; expected 0x%X", result.code, result.timed_out, e.exit_code)
}

// Windows' loader maps the program, and RtlLookupFunctionEntry finds the
// stub's RUNTIME_FUNCTION from any byte of the stub, and none in main, which
// is a leaf with no unwind data. RtlVirtualUnwind then walks out of the stub
// as its UNWIND_INFO says: from inside main's call, past the prologue, 40
// bytes and the return address; from the stub's first byte, before the
// prologue ran, the return address alone.
@(private = "file")
test_win64_entry_lookup :: proc(t: ^T) {
	if ODIN_OS != .Windows || ODIN_ARCH != .amd64 {
		skip(t, "the oracle is Windows' own unwinder")
		return
	}
	_, refused := map_image(`\\?\nothing\here.exe`)
	expect(t, !refused, "Windows mapped an image that is not there")

	e, made := entry_program(t)
	if !made { return }
	path, written := entry_exe(t, e, "entry-lookup.exe")
	if !written { return }
	image, mapped := map_image(path)
	if !expect(t, mapped, "Windows does not map %s", path) { return }
	defer unmap_image(image)

	RETURN :: 0x7FFE_1234_5678
	stack: [8]u64
	stack[0] = RETURN // what Windows' call pushed, as the stub begins
	stack[5] = RETURN // and where it is after sub rsp, 40
	start := u32(pe.TEXT_RVA + e.stub)
	end := u32(pe.TEXT_RVA + len(e.program.code))
	base := u64(uintptr(raw_data(stack[:])))

	before := unwind_at(image, start, stack[:])
	if expect(t, before.found, "no function found at the stub's first byte, 0x%X", start) {
		expect(t, before.entry == {start, end, before.entry.unwind_info}, "the stub's entry is %v, expected 0x%X to 0x%X", before.entry, start, end)
		expect(t, before.base == image.base, "found in the image at 0x%X, not 0x%X", before.base, image.base)
		expect(t, before.rip == RETURN && before.rsp == base + 8, "unwound from the first byte to RIP 0x%X RSP +%d, expected 0x%X +8", before.rip, before.rsp - base, u64(RETURN))
	}
	// Inside the stub, where main returns to: after `call main`.
	inside := unwind_at(image, start + u32(win64.entry(context.temp_allocator).main_call + 4), stack[:])
	if expect(t, inside.found, "no function found where main returns to") {
		expect(t, inside.entry == before.entry, "a second entry, %v", inside.entry)
		expect(t, inside.rip == RETURN && inside.rsp == base + 48, "unwound from inside to RIP 0x%X RSP +%d, expected 0x%X +48", inside.rip, inside.rsp - base, u64(RETURN))
	}
	last := unwind_at(image, end - 1, stack[:])
	expect(t, last.found && last.entry == before.entry, "the stub's last byte: %v", last)
	in_main := unwind_at(image, u32(pe.TEXT_RVA + e.main), stack[:])
	expect(t, !in_main.found, "a function found in main, which has no unwind data: %v", in_main.entry)
	past := unwind_at(image, end, stack[:])
	expect(t, !past.found, "a function found past the stub: %v", past.entry)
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
					case .MOV, .LEA, .CALL, .JO, .JB, .UD2:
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
	CASES :: [?]string{"signatures", "spills", "operations"}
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
		case x64.Memory:
			strings.write_string(&out, x64_memory_text(o))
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
