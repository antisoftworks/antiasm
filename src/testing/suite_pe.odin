// The PE32+ writer (src/format/pe): whole images byte for byte against the
// fixtures of tests/fixtures/pe (headers, file and section alignment, the
// import tables, fixups), the checksum against Windows' own, the programs run
// by Windows, and every program the writer refuses with its diagnostic.
package testing

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

import "../format/pe"
import "../process"
import "../target/x64"
import "../target/x64/win64"

add_pe_tests :: proc(suite: ^Suite) {
	add(suite, "pe.fixtures", test_pe_fixtures)
	add(suite, "pe.runs", test_pe_runs)
	add(suite, "pe.checksum", test_pe_checksum)
	add(suite, "pe.fixup-range", test_pe_fixup_range)
	add(suite, "pe.rejects", test_pe_rejects)
	add(suite, "pe.too-large", test_pe_too_large)
	add(suite, "pe.out-of-memory", test_pe_out_of_memory)
}

// The programs of the fixtures, by the fixture's name.
@(private = "file")
PE_FIXTURES := [?]string{"exit-42", "imports", "no-imports", "align-0200", "align-1001", "unwind"}

@(private = "file")
KERNEL32_EXIT := [?]pe.Import{{"kernel32.dll", {"ExitProcess"}}}

// Two DLLs, the function called in the second one, after another symbol:
// its slot is the fourth of the address table.
@(private = "file")
TWO_DLLS := [?]pe.Import{{"ntdll.dll", {"RtlGetVersion"}}, {"kernel32.dll", {"GetTickCount", "ExitProcess"}}}

// The program of a fixture, in the temporary allocator.
@(private = "file")
pe_program :: proc(t: ^T, name: string) -> (program: pe.Program, ok: bool) {
	switch name {
	case "exit-42":
		return exit_program(t, KERNEL32_EXIT[:], {0, 0}, 42)
	case "imports":
		return exit_program(t, TWO_DLLS[:], {1, 1}, 7)
	case "no-imports":
		code := make([]byte, 6, context.temp_allocator)
		copy(code, []byte{0xB8, 0x2A, 0x00, 0x00, 0x00, 0xC3}) // mov eax, 42; ret
		return {code = code}, true
	case "align-0200":
		// Code that fills .text's file alignment exactly: no padding.
		code := make([]byte, 0x200, context.temp_allocator)
		for &b in code { b = 0xCC }
		code[0] = 0xC3
		return {code = code, imports = KERNEL32_EXIT[:]}, true
	case "align-1001":
		// One byte past a page: .text takes two pages in memory and nine
		// file alignments; a call to its last byte is the fixup.
		code := make([]byte, 0x1001, context.temp_allocator)
		for &b in code { b = 0xCC }
		copy(code, []byte{0xE8, 0, 0, 0, 0}) // call rel32
		code[0x1000] = 0xC3
		fixups := make([]pe.Fixup, 1, context.temp_allocator)
		fixups[0] = {offset = 1, target = pe.Code_Offset(0x1000)}
		return {code = code, imports = KERNEL32_EXIT[:], fixups = fixups}, true
	case "unwind":
		// win64's entry stub at the start of .text with its unwind data,
		// calling a main after it that returns 42 for ExitProcess.
		stub := win64.entry(context.temp_allocator)
		main := len(stub.code)
		code := make([dynamic]byte, context.temp_allocator)
		append(&code, ..stub.code)
		append(&code, 0xB8, 0x2A, 0x00, 0x00, 0x00, 0xC3) // mov eax, 42; ret
		fixups := make([]pe.Fixup, 2, context.temp_allocator)
		fixups[0] = {offset = stub.main_call, target = pe.Code_Offset(main)}
		fixups[1] = {offset = stub.exit_call, target = pe.Import_Slot{0, 0}}
		functions := make([]pe.Unwind, 1, context.temp_allocator)
		functions[0] = {0, main, stub.unwind}
		return {code = code[:], imports = KERNEL32_EXIT[:], fixups = fixups, functions = functions}, true
	}
	fail(t, "no program for the fixture %q", name)
	return
}

// The code a lowering gives for a program that ends with ExitProcess(code):
// the shadow space the call needs, keeping the stack 16-byte aligned, the
// argument, and the call through the import's slot.
@(private = "file")
exit_program :: proc(t: ^T, imports: []pe.Import, slot: pe.Import_Slot, code: u32) -> (program: pe.Program, ok: bool) {
	bytes := make([dynamic]byte, context.temp_allocator)
	encode(t, &bytes, .SUB, x64.Register.RSP, x64.Immediate(40)) or_return
	encode(t, &bytes, .MOV, x64.Register.ECX, x64.Immediate(code)) or_return
	encode(t, &bytes, .CALL, x64.Rip_Relative{}) or_return
	fixups := make([]pe.Fixup, 1, context.temp_allocator)
	fixups[0] = {offset = len(bytes) - 4, target = slot}
	return {code = bytes[:], imports = imports, fixups = fixups}, true
}

@(private = "file")
encode :: proc(t: ^T, out: ^[dynamic]byte, mnemonic: x64.Mnemonic, operands: ..x64.Operand) -> bool {
	encoded, _, err := x64.encode(mnemonic, ..operands)
	if !expect(t, err == .None, "%v %v: %v", mnemonic, operands, err) { return false }
	append(out, ..encoded.bytes[:encoded.length])
	return true
}

// A whole file of tests/fixtures/pe: hex bytes, "#" comments, and two lines
// that keep a long image readable: "## at OFFSET" says where the next byte
// goes, and "## fill BYTE to OFFSET" repeats BYTE up to OFFSET.
@(private = "file")
read_pe_fixture :: proc(t: ^T, name: string) -> (image: []byte, ok: bool) {
	relative := fmt.tprintf("%s.hex", name)
	path := path_of(t.root, "tests", "fixtures", "pe", relative)
	text, err := os.read_entire_file(path, context.temp_allocator)
	if !expect(t, err == nil, "cannot read %s: %v", path, err) { return }
	out := make([dynamic]byte, context.temp_allocator)
	number := 0
	rest := string(text)
	for full in strings.split_lines_iterator(&rest) {
		number += 1
		if strings.has_prefix(full, "## ") {
			words := strings.fields(full[3:], context.temp_allocator)
			if len(words) == 2 && words[0] == "at" {
				at, parsed := strconv.parse_int(words[1])
				if !expect(t, parsed && at == len(out), "%s:%d: the next byte is at 0x%X", relative, number, len(out)) { return }
			} else if len(words) == 4 && words[0] == "fill" && words[2] == "to" {
				fill, _, good := parse_hex(words[1], context.temp_allocator)
				to, parsed := strconv.parse_int(words[3])
				if !expect(t, good && len(fill) == 1 && parsed && to >= len(out), "%s:%d: bad fill", relative, number) { return }
				for len(out) < to { append(&out, fill[0]) }
			} else {
				fail(t, "%s:%d: unknown line %q", relative, number, full)
				return
			}
			continue
		}
		code, _, _ := strings.partition(full, "#")
		if strings.trim_space(code) == "" { continue }
		bytes, _, parsed := parse_hex(code, context.temp_allocator)
		if !expect(t, parsed, "%s:%d: bad bytes", relative, number) { return }
		append(&out, ..bytes)
	}
	return out[:], true
}

// The image the writer gives for a fixture's program, in the temporary
// allocator.
@(private = "file")
write_fixture_program :: proc(t: ^T, name: string) -> (image: []byte, ok: bool) {
	program := pe_program(t, name) or_return
	err: pe.Error
	image, err = pe.write(program, context.temp_allocator)
	return image, expect(t, err.kind == .None, "%s: %v", name, err)
}

@(private = "file")
test_pe_fixtures :: proc(t: ^T) {
	for name in PE_FIXTURES {
		image := write_fixture_program(t, name) or_continue
		expected := read_pe_fixture(t, name) or_continue
		same_bytes(t, name, image, expected)
	}
}

// The first byte where got differs from expected, and how many differ.
same_bytes :: proc(t: ^T, name: string, got, expected: []byte) {
	if !expect(t, len(got) == len(expected), "%s: %d bytes, the fixture has %d", name, len(got), len(expected)) { return }
	first, count := -1, 0
	for i in 0 ..< len(got) {
		if got[i] == expected[i] { continue }
		if first < 0 { first = i }
		count += 1
	}
	if first >= 0 {
		fail(t, "%s: %d bytes differ, the first at 0x%X: %02X, the fixture %02X", name, count, first, got[first], expected[first])
	}
}

// Windows loads the images and runs them: they end through the import
// they call, with the exit code they pass it.
@(private = "file")
test_pe_runs :: proc(t: ^T) {
	if ODIN_OS != .Windows || ODIN_ARCH != .amd64 {
		skip(t, "these are Windows x64 programs")
		return
	}
	folder, made := build_folder(t, "pe")
	if !made { return }
	Run :: struct {
		name: string,
		code: int,
	}
	runs := [?]Run{{"exit-42", 42}, {"imports", 7}, {"unwind", 42}}
	for run in runs {
		image := write_fixture_program(t, run.name) or_continue
		path := path_of(folder, fmt.tprintf("%s.exe", run.name))
		if err := os.write_entire_file(path, image); !expect(t, err == nil, "cannot write %s: %v", path, err) { continue }
		result, started := process.run({path}, 30_000, context.temp_allocator)
		if !expect(t, started, "%s did not start", path) { continue }
		expect(t, !result.timed_out && result.code == run.code, "%s: exit code %d, timed out %v; expected %d", run.name, result.code, result.timed_out, run.code)
	}
}

// The writer's checksum is Windows' own, on every fixture's image and on one
// of an odd length.
@(private = "file")
test_pe_checksum :: proc(t: ^T) {
	if ODIN_OS != .Windows || ODIN_ARCH != .amd64 {
		skip(t, "the oracle is Windows' imagehlp")
		return
	}
	for name in PE_FIXTURES {
		image := write_fixture_program(t, name) or_continue
		written := u32(image[pe.CHECKSUM_OFFSET]) | u32(image[pe.CHECKSUM_OFFSET + 1]) << 8 | u32(image[pe.CHECKSUM_OFFSET + 2]) << 16 | u32(image[pe.CHECKSUM_OFFSET + 3]) << 24
		system, ok := system_checksum(image)
		expect(t, ok && written == system, "%s: written 0x%08X, Windows 0x%08X (%v)", name, written, system, ok)

		// For an odd length Windows reads a whole last word, one byte past the
		// end: that byte is a zero of the slice's backing, so the oracle reads
		// only bytes the test set.
		backing := make([]byte, len(image) + 2, context.temp_allocator)
		odd := backing[:len(image) + 1]
		copy(odd, image)
		odd[len(image)] = 0xA5
		system, ok = system_checksum(odd)
		ours := pe.checksum(odd)
		expect(t, ok && ours == system, "%s and one byte: 0x%08X, Windows 0x%08X (%v)", name, ours, system, ok)
	}
	_, found := system_checksum(make([]byte, 0x400, context.temp_allocator))
	expect(t, !found, "Windows found PE headers in zeros")
}

// E0801: a rel32 fixup takes distances from -2^31 to 2^31 - 1 and refuses
// the one past each end, with the distance it would need, even one no i64
// holds.
@(private = "file")
test_pe_fixup_range :: proc(t: ^T) {
	program, made := pe_program(t, "exit-42")
	if !made { return }
	field := program.fixups[0].offset
	// From the field's end, the slot is this far away.
	base := i64(0x2000 - (0x1000 + field + 4))

	cases := [?]struct {
		addend:  i64,
		value:   i128, // 0 for a distance that fits
		written: [4]byte,
	}{
		{i64(max(i32)) - base, 0, {0xFF, 0xFF, 0xFF, 0x7F}},
		{i64(max(i32)) - base + 1, i128(max(i32)) + 1, {}},
		{i64(min(i32)) - base, 0, {0x00, 0x00, 0x00, 0x80}},
		{i64(min(i32)) - base - 1, i128(min(i32)) - 1, {}},
		{max(i64), i128(max(i64)) + i128(base), {}},
		{min(i64), i128(min(i64)) + i128(base), {}},
	}
	for &c in cases {
		fixups := []pe.Fixup{{offset = field, target = program.fixups[0].target, addend = c.addend}}
		changed := program
		changed.fixups = fixups
		image, err := pe.write(changed, context.temp_allocator)
		if c.value == 0 {
			if !expect(t, err.kind == .None, "addend %d: %v", c.addend, err) { continue }
			got := image[pe.HEADERS_SIZE + field:][:4]
			expect(t, string(got) == string(c.written[:]), "addend %d: wrote % X, expected % X", c.addend, got, c.written)
		} else {
			expect(t, image == nil && err == pe.Error{kind = .Fixup_Range, index = 0, value = c.value}, "addend %d: %v", c.addend, err)
		}
	}

	// The diagnostic, to an import and to an offset in the code.
	changed := program
	changed.fixups = []pe.Fixup{{offset = field, target = program.fixups[0].target, addend = i64(max(i32)) - base + 1}}
	_, err := pe.write(changed, context.temp_allocator)
	expect_diagnostic(t, changed, err, "E0801", "rel32 fixup at .text+0xB to kernel32.dll!ExitProcess needs 0x80000000, out of its range")
	d := pe.diagnose(changed, err, context.temp_allocator)
	expected_args := [?]pe.Arg{{"kind", "rel32"}, {"place", ".text+0xB"}, {"target", "kernel32.dll!ExitProcess"}, {"value", "0x80000000"}}
	expect(t, len(d.args) == len(expected_args), "%d args", len(d.args))
	for a, i in d.args {
		expect(t, i < len(expected_args) && a == expected_args[i], "arg %d: %v", i, a)
	}

	changed.fixups = []pe.Fixup{{offset = field, target = pe.Code_Offset(3), addend = i64(min(i32))}}
	_, err = pe.write(changed, context.temp_allocator)
	expect_diagnostic(t, changed, err, "E0801", "rel32 fixup at .text+0xB to .text+0x3 needs -0x8000000C, out of its range")
}

@(private = "file")
expect_diagnostic :: proc(t: ^T, program: pe.Program, err: pe.Error, code, message: string) {
	d := pe.diagnose(program, err, context.temp_allocator)
	expect(t, d.code == code && d.message == message, "%v: %s %q, expected %s %q", err, d.code, d.message, code, message)
}

// Programs no correct lowering gives: each refused before anything is
// written, with E0999 naming the fault.
@(private = "file")
test_pe_rejects :: proc(t: ^T) {
	program, made := pe_program(t, "exit-42")
	if !made { return }
	field := program.fixups[0].offset
	slot := program.fixups[0].target
	code_len := len(program.code)

	Case :: struct {
		program: pe.Program,
		err:     pe.Error,
		location:  string,
	}
	cases := make([dynamic]Case, context.temp_allocator)
	with_entry :: proc(p: pe.Program, entry: int) -> pe.Program {
		p := p
		p.entry = entry
		return p
	}
	with_fixups :: proc(p: pe.Program, fixups: ..pe.Fixup) -> pe.Program {
		p := p
		p.fixups = make([]pe.Fixup, len(fixups), context.temp_allocator)
		copy(p.fixups, fixups)
		return p
	}
	with_imports :: proc(p: pe.Program, imports: ..pe.Import) -> pe.Program {
		p := p
		p.imports = make([]pe.Import, len(imports), context.temp_allocator)
		copy(p.imports, imports)
		return p
	}

	// The code is 15 bytes, so its offsets are 0 to 0xE.
	append(&cases, Case{with_entry(program, -1), {kind = .Entry_Outside}, "the PE writer: the entry -0x1 is outside the code"})
	append(&cases, Case{with_entry(program, code_len), {kind = .Entry_Outside}, "the PE writer: the entry 0xF is outside the code"})
	append(&cases, Case{{}, {kind = .Entry_Outside}, "the PE writer: the entry 0x0 is outside the code"})

	append(&cases, Case{with_fixups(program, {offset = -1, target = slot}), {kind = .Fixup_Outside}, "the PE writer: fixup 0 at -0x1 is not wholly in the code"})
	append(&cases, Case{with_fixups(program, {offset = code_len - 3, target = slot}), {kind = .Fixup_Outside}, "the PE writer: fixup 0 at 0xC is not wholly in the code"})
	append(&cases, Case{with_fixups(program, {offset = 0, target = slot}, {offset = 3, target = slot}), {kind = .Fixup_Order, index = 1}, "the PE writer: fixup 1 starts before the end of fixup 0"})
	append(&cases, Case{with_fixups(program, {offset = field, target = slot}, {offset = field, target = slot}), {kind = .Fixup_Order, index = 1}, "the PE writer: fixup 1 starts before the end of fixup 0"})

	nothing := "the PE writer: fixup 0 refers to nothing in the image"
	for target in ([?]pe.Target{pe.Import_Slot{-1, 0}, pe.Import_Slot{1, 0}, pe.Import_Slot{0, -1}, pe.Import_Slot{0, 1}, pe.Code_Offset(-1), pe.Code_Offset(code_len + 1), nil}) {
		append(&cases, Case{with_fixups(program, {offset = field, target = target}), {kind = .Target_Outside}, nothing})
	}

	invalid := "the PE writer: import %d has an empty name or a NUL in one"
	append(&cases, Case{with_imports(program, {"", {"ExitProcess"}}), {kind = .Name_Invalid}, fmt.tprintf(invalid, 0)})
	append(&cases, Case{with_imports(program, {"kernel32.dll", {"ExitProcess"}}, {"ntdll.dll", {"Rtl\x00GetVersion"}}), {kind = .Name_Invalid, index = 1}, fmt.tprintf(invalid, 1)})
	append(&cases, Case{with_imports(program, {"kernel32.dll", {"ExitProcess", ""}}), {kind = .Name_Invalid}, fmt.tprintf(invalid, 0)})

	with_functions :: proc(p: pe.Program, functions: ..pe.Unwind) -> pe.Program {
		p := p
		p.functions = make([]pe.Unwind, len(functions), context.temp_allocator)
		copy(p.functions, functions)
		return p
	}
	info := []byte{1, 0, 0, 0}
	outside := "the PE writer: function %d of the unwind data, %s to %s, is empty or not wholly in the code"
	append(&cases, Case{with_functions(program, {-1, 4, info}), {kind = .Unwind_Outside}, fmt.tprintf(outside, 0, "-0x1", "0x4")})
	append(&cases, Case{with_functions(program, {4, 4, info}), {kind = .Unwind_Outside}, fmt.tprintf(outside, 0, "0x4", "0x4")})
	append(&cases, Case{with_functions(program, {6, 4, info}), {kind = .Unwind_Outside}, fmt.tprintf(outside, 0, "0x6", "0x4")})
	append(&cases, Case{with_functions(program, {0, 4, info}, {4, code_len + 1, info}), {kind = .Unwind_Outside, index = 1}, fmt.tprintf(outside, 1, "0x4", "0x10")})
	append(&cases, Case{with_functions(program, {0, 8, info}, {7, 12, info}), {kind = .Unwind_Order, index = 1}, "the PE writer: function 1 of the unwind data starts before the end of function 0"})
	short := "the PE writer: the UNWIND_INFO of function %d has %d bytes, where 4 or more in fours are needed"
	append(&cases, Case{with_functions(program, {0, 4, nil}), {kind = .Unwind_Info}, fmt.tprintf(short, 0, 0)})
	append(&cases, Case{with_functions(program, {0, 4, info}, {4, 8, []byte{1, 0, 0, 0, 0, 0}}), {kind = .Unwind_Info, index = 1}, fmt.tprintf(short, 1, 6)})

	for c, i in cases {
		image, err := pe.write(c.program, context.temp_allocator)
		if !expect(t, image == nil && err == c.err, "case %d: %v, expected %v", i, err, c.err) { continue }
		expect_diagnostic(t, c.program, err, "E0999", fmt.tprintf("internal error in %s; this is a bug in aasm", c.location))
	}

	// What a fixup to the end of the code and a DLL with no symbols give is
	// an image.
	edges := with_imports(with_fixups(program, {offset = field, target = pe.Code_Offset(code_len)}), {"kernel32.dll", {"ExitProcess"}}, {"ntdll.dll", {}})
	_, err := pe.write(edges, context.temp_allocator)
	expect(t, err.kind == .None, "a fixup to the end of the code, a DLL with no symbols: %v", err)

	// Functions that touch, the last ending with the code, give an image
	// whose .pdata has an entry for each, in their order.
	adjacent := with_functions(program, {0, 4, info}, {4, code_len, []byte{1, 2, 0, 0, 3, 4, 5, 6}})
	image: []byte
	image, err = pe.write(adjacent, context.temp_allocator)
	if expect(t, err.kind == .None, "functions that touch: %v", err) {
		// .rdata at 0x400: the import tables to 0x463, .xdata at 0x464,
		// 4 then 8 bytes, and .pdata at 0x470.
		want := []byte{
			1, 0, 0, 0, 1, 2, 0, 0, 3, 4, 5, 6,
			0x00, 0x10, 0, 0, 0x04, 0x10, 0, 0, 0x64, 0x20, 0, 0,
			0x04, 0x10, 0, 0, 0x0F, 0x10, 0, 0, 0x68, 0x20, 0, 0,
		}
		same_bytes(t, "functions that touch", image[0x464:][:len(want)], want)
	}

	// Unwind data and no imports: .rdata is written for it alone, .xdata at
	// its start, and the Exception directory points to .pdata after it.
	leaf := pe.Program{code = []byte{0xB8, 0x2A, 0x00, 0x00, 0x00, 0xC3}} // mov eax, 42; ret
	image, err = pe.write(with_functions(leaf, {0, 6, info}), context.temp_allocator)
	if expect(t, err.kind == .None, "unwind data without imports: %v", err) {
		same_bytes(t, "NumberOfSections", image[0x86:][:2], []byte{2, 0})
		directories := []byte{
			0, 0, 0, 0, 0, 0, 0, 0, //                      import: none
			0, 0, 0, 0, 0, 0, 0, 0, //                      resource
			0x04, 0x20, 0, 0, 0x0C, 0, 0, 0, //             exception: .pdata at 0x2004, one entry
		}
		same_bytes(t, "the data directories", image[0x110:][:len(directories)], directories)
		rdata := []byte{
			0x2E, 0x72, 0x64, 0x61, 0x74, 0x61, 0, 0, //    .rdata
			0x10, 0, 0, 0, 0x00, 0x20, 0, 0, //             16 bytes at 0x2000
			0x00, 0x02, 0, 0, 0x00, 0x04, 0, 0, //          one file alignment at 0x400
		}
		same_bytes(t, "the .rdata section header", image[0x1B0:][:len(rdata)], rdata)
		data := []byte{
			1, 0, 0, 0, //                                  .xdata
			0x00, 0x10, 0, 0, 0x06, 0x10, 0, 0, 0x00, 0x20, 0, 0, // .pdata
		}
		same_bytes(t, ".rdata", image[0x400:][:len(data)], data)
	}

	expect_diagnostic(t, program, {}, "E0999", "internal error in the PE writer: no error; this is a bug in aasm")
}

// An image past 4 GiB is refused before its code is read: the code here is a
// slice longer than the memory behind it, which nothing reads.
@(private = "file")
test_pe_too_large :: proc(t: ^T) {
	one: [1]byte
	program := pe.Program {
		code = transmute([]byte)runtime.Raw_Slice{data = &one, len = 0xFFFF_F000},
	}
	image, err := pe.write(program, context.temp_allocator)
	// The headers' page and the code's 0xFFFFF000 bytes: 0x100000000.
	expect(t, image == nil && err == pe.Error{kind = .Too_Large, value = 0x1_0000_0000}, "%v", err)
	expect_diagnostic(t, program, err, "E0903", "the image would be 4294967296 bytes, past the 4 GiB a PE image can hold")
}

@(private = "file")
test_pe_out_of_memory :: proc(t: ^T) {
	program, made := pe_program(t, "exit-42")
	if !made { return }
	failing := Failing_Allocator{backing = context.allocator}
	image, err := pe.write(program, failing_allocator(&failing))
	expect(t, image == nil && err == pe.Error{kind = .Out_Of_Memory}, "%v", err)
	expect_diagnostic(t, program, err, "E0904", "out of memory while writing the PE image")
}
