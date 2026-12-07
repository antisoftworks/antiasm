// The x64 instruction table and encoder (src/target/x64): byte-exact fixtures
// for every form and register, the choice between forms, the encodings that
// do not exist, the table against the SDM's rows, and the flag rules FLAG-2
// and FLAG-5 of docs/semantics.md; and the independent decoder
// (src/target/x64/decode), which must read every fixture back.
package testing

import "core:fmt"
import "core:os"
import "core:reflect"
import "core:strconv"
import "core:strings"

import "../target/x64"
import "../target/x64/decode"

add_x64_tests :: proc(suite: ^Suite) {
	add(suite, "x64.forms", test_x64_forms)
	add(suite, "x64.select", test_x64_select)
	add(suite, "x64.rejects", test_x64_rejects)
	add(suite, "x64.byte-registers", test_x64_byte_registers)
	add(suite, "x64.prologue", test_x64_prologue)
	add(suite, "x64.decode.round-trip", test_x64_decode_round_trip)
	add(suite, "x64.decode.mismatch", test_x64_decode_mismatch)
	add(suite, "x64.decode.edges", test_x64_decode_edges)
	add(suite, "x64.decode.extent", test_x64_decode_extent)
	add(suite, "tables.cite-matches-encoding", test_tables_cite)
	add(suite, "tables.flags-per-form", test_tables_flags)
	add(suite, "tables.no-control-state", test_tables_control_state)
}

// The form fixtures, one file per mnemonic under tests/fixtures/x64/forms.
@(private = "file")
FORM_FIXTURES := [?]string{"mov", "add", "sub", "push", "pop", "call", "ret", "jo", "jb", "ud2"}

// One line of an x64 fixture: bytes and, after "#", the instruction they
// encode; a further "#" starts a note. A line "## INSTRUCTION" names the form
// of the lines below it by the SDM's Instruction column.
@(private = "file")
X64_Line :: struct {
	line:     int,
	form:     int, // its index in x64.FORMS, -1 before any heading
	bytes:    []byte,
	mnemonic: x64.Mnemonic,
	operands: []x64.Operand,
}

@(private = "file")
read_x64_fixture :: proc(t: ^T, relative: string) -> (lines: [dynamic]X64_Line, ok: bool) {
	path, _ := os.join_path({t.root, "tests", "fixtures", "x64", relative}, context.allocator)
	text, err := os.read_entire_file(path, context.allocator)
	if !expect(t, err == nil, "cannot read %s: %v", path, err) { return }
	form, number := -1, 0
	rest := string(text)
	for full in strings.split_lines_iterator(&rest) {
		number += 1
		if strings.has_prefix(full, "## ") {
			name := strings.trim_space(full[3:])
			form = form_named(name)
			if !expect(t, form >= 0, "%s:%d: no form %q in the table", relative, number, name) { return }
			continue
		}
		code, _, comment := strings.partition(full, "#")
		if strings.trim_space(code) == "" { continue }
		bytes, _, parsed := parse_hex(code)
		if !expect(t, parsed, "%s:%d: bad bytes", relative, number) { return }
		instruction, _, _ := strings.partition(comment, "#")
		mnemonic, operands, problem := parse_x64(strings.trim_space(instruction))
		if !expect(t, problem == "", "%s:%d: %s", relative, number, problem) { return }
		append(&lines, X64_Line{number, form, bytes, mnemonic, operands})
	}
	return lines, true
}

// The form whose Instruction column is name, or -1.
@(private = "file")
form_named :: proc(name: string) -> int {
	for form, i in x64.FORMS {
		if form.instruction == name { return i }
	}
	return -1
}

// "mnemonic operand, operand" in Intel order: registers by name, integers in
// decimal or 0x hex with an optional "-", [rip], [rip + N], [rip - N], and
// next, next+N, next-N for a rel32 counted from the end of the instruction.
@(private = "file")
parse_x64 :: proc(text: string) -> (mnemonic: x64.Mnemonic, operands: []x64.Operand, problem: string) {
	name, _, rest := strings.partition(text, " ")
	found: bool
	mnemonic, found = reflect.enum_from_name(x64.Mnemonic, strings.to_upper(name))
	if !found { return mnemonic, nil, fmt.tprintf("unknown mnemonic %q", name) }
	list := make([dynamic]x64.Operand)
	if strings.trim_space(rest) != "" {
		for part in strings.split(rest, ",") {
			operand, ok := parse_x64_operand(strings.trim_space(part))
			if !ok { return mnemonic, nil, fmt.tprintf("cannot read the operand %q", part) }
			append(&list, operand)
		}
	}
	return mnemonic, list[:], ""
}

@(private = "file")
parse_x64_operand :: proc(text: string) -> (operand: x64.Operand, ok: bool) {
	if register, named := reflect.enum_from_name(x64.Register, strings.to_upper(text)); named {
		return register, true
	}
	if strings.has_prefix(text, "[") && strings.has_suffix(text, "]") {
		inside := strings.trim_space(text[1:len(text) - 1])
		if !strings.has_prefix(inside, "rip") { return }
		offset := strings.trim_space(inside[3:])
		if offset == "" { return x64.Rip_Relative{}, true }
		if offset[0] != '+' && offset[0] != '-' { return }
		value, number := parse_number(strings.trim_space(offset[1:]))
		if offset[0] == '-' { value = -value }
		if !number || value < i64(min(i32)) || value > i64(max(i32)) { return }
		return x64.Rip_Relative{i32(value)}, true
	}
	if strings.has_prefix(text, "next") {
		offset := strings.trim_space(text[4:])
		if offset == "" { return x64.Relative{}, true }
		if offset[0] != '+' && offset[0] != '-' { return }
		value, number := parse_number(strings.trim_space(offset[1:]))
		if offset[0] == '-' { value = -value }
		if !number || value < i64(min(i32)) || value > i64(max(i32)) { return }
		return x64.Relative{i32(value)}, true
	}
	value, number := parse_number(text)
	return x64.Immediate(value), number
}

// Any 64-bit pattern: 0xFEDCBA9876543210 is the i64 with those bits.
@(private = "file")
parse_number :: proc(text: string) -> (value: i64, ok: bool) {
	digits := strings.trim_prefix(text, "-")
	magnitude: u64
	magnitude, ok = strconv.parse_u64(digits)
	value = i64(magnitude)
	if len(digits) < len(text) { value = -value }
	return
}

@(private = "file")
hex :: proc(bytes: []byte) -> string {
	b := strings.builder_make()
	for byte_, i in bytes {
		if i > 0 { strings.write_byte(&b, ' ') }
		fmt.sbprintf(&b, "%02X", byte_)
	}
	return strings.to_string(b)
}

@(private = "file")
expect_bytes :: proc(t: ^T, file: string, line: X64_Line, encoded: x64.Encoded) {
	encoded := encoded
	got := encoded.bytes[:encoded.length]
	expect(t, string(got) == string(line.bytes), "%s:%d: encoded %s, the fixture says %s", file, line.line, hex(got), hex(line.bytes))
}

// Every register a kind takes.
@(private = "file")
registers_of :: proc(kind: x64.Kind) -> (set: bit_set[x64.Register]) {
	switch kind {
	case .R8, .R16, .R32, .R64, .RM64:
		for r in x64.Register {
			if x64.register_width(r) == x64.KIND_BITS[kind] { set += {r} }
		}
	case .AL:
		set = {.AL}
	case .AX:
		set = {.AX}
	case .EAX:
		set = {.EAX}
	case .RAX:
		set = {.RAX}
	case .None, .Rel32, .Imm8, .Imm16, .Imm32, .Imm64:
	}
	return
}

// Every form has fixtures, every register of each register operand appears
// in them, and every line encodes to its bytes in its form.
@(private = "file")
test_x64_forms :: proc(t: ^T) {
	context.allocator = context.temp_allocator
	Seen :: struct {
		lines:     int,
		registers: [2]bit_set[x64.Register],
		rip:       bool,
		backward:  bool, // a negative rel32
		forward:   bool, // a positive one
	}
	seen: [len(x64.FORMS)]Seen
	for name in FORM_FIXTURES {
		file := fmt.tprintf("forms/%s.hex", name)
		lines, ok := read_x64_fixture(t, file)
		if !ok { return }
		for line in lines {
			if !expect(t, line.form >= 0, "%s:%d: bytes before any \"## \" heading", file, line.line) { continue }
			form := x64.FORMS[line.form]
			if !expect(t, line.mnemonic == form.mnemonic, "%s:%d: %v under %s", file, line.line, line.mnemonic, form.instruction) { continue }
			encoded, err := x64.encode_form(form, ..line.operands)
			if !expect(t, err == .None, "%s:%d: %s refused it: %v", file, line.line, form.instruction, err) { continue }
			expect_bytes(t, file, line, encoded)
			s := &seen[line.form]
			s.lines += 1
			for operand, slot in line.operands {
				#partial switch o in operand {
				case x64.Register:
					s.registers[slot] += {o}
				case x64.Rip_Relative:
					s.rip = true
				case x64.Relative:
					s.backward ||= o.disp < 0
					s.forward ||= o.disp > 0
				}
			}
		}
	}
	for form, i in x64.FORMS {
		s := seen[i]
		if !expect(t, s.lines > 0, "%s (%s) has no fixture", form.instruction, form.sdm_opcode) { continue }
		for kind, slot in form.operands {
			missing := registers_of(kind) - s.registers[slot]
			expect(t, missing == {}, "%s, operand %d: no fixture for %v", form.instruction, slot + 1, missing)
		}
		if form.operands[0] == .RM64 { expect(t, s.rip, "%s has no fixture with [rip + disp32]", form.instruction) }
		if form.operands[0] == .Rel32 { expect(t, s.backward && s.forward, "%s has no fixture that goes back and one that goes on", form.instruction) }
	}
}

// encode takes the shortest form, and the first in the table of two as short.
@(private = "file")
test_x64_select :: proc(t: ^T) {
	context.allocator = context.temp_allocator
	lines, ok := read_x64_fixture(t, "select.hex")
	if !ok { return }
	for line in lines {
		encoded, _, err := x64.encode(line.mnemonic, ..line.operands)
		if !expect(t, err == .None, "select.hex:%d: refused: %v", line.line, err) { continue }
		expect_bytes(t, "select.hex", line, encoded)
	}
}

// Instructions x64 has no encoding for, each with the reason given.
@(private = "file")
test_x64_rejects :: proc(t: ^T) {
	context.allocator = context.temp_allocator
	Reject :: struct {
		text: string,
		want: x64.Error,
	}
	rejects := []Reject {
		// A REX prefix turns the numbers of AH, CH, DH and BH into SPL, BPL,
		// SIL and DIL (SDM vol. 2, 2.2.1.2).
		{"mov ah, sil", .High_Byte_With_Rex},
		{"mov spl, bh", .High_Byte_With_Rex},
		{"mov dh, dil", .High_Byte_With_Rex},
		{"add ah, r8b", .High_Byte_With_Rex},
		{"add bpl, ah", .High_Byte_With_Rex},
		{"sub r9b, ch", .High_Byte_With_Rex},
		// Operands of different widths, or of kinds no form takes.
		{"mov rax, ecx", .No_Form},
		{"mov al, ax", .No_Form},
		{"add eax, cx", .No_Form},
		{"sub r8w, r8d", .No_Form},
		{"add rax, [rip + 8]", .No_Form},
		{"mov 1, rax", .No_Form},
		// ADD and SUB have forms whose first operand is the accumulator; an
		// immediate there is not one.
		{"add 1, 2", .No_Form},
		{"sub 1, al", .No_Form},
		{"mov rax", .No_Form},
		{"mov", .No_Form},
		{"mov rax, rcx, rdx", .No_Form},
		// In 64-bit mode PUSH and POP of a register are 64 bits wide; 32
		// bits cannot be encoded, and 16 and 8 are not in the table.
		{"push eax", .No_Form},
		{"push ax", .No_Form},
		{"push al", .No_Form},
		{"push 1", .No_Form},
		{"pop [rip]", .No_Form},
		{"call eax", .No_Form},
		{"call 1", .No_Form},
		{"call", .No_Form},
		{"call rax, rcx", .No_Form},
		{"ret rax", .No_Form},
		{"ret 8", .No_Form},
		// A rel32 is a code address, never an immediate, a register or memory,
		// and nothing else takes one.
		{"jo 8", .No_Form},
		{"jb rax", .No_Form},
		{"jo [rip]", .No_Form},
		{"jb", .No_Form},
		{"jo next, next", .No_Form},
		{"ud2 next", .No_Form},
		{"ud2 1", .No_Form},
		{"mov rax, next", .No_Form},
		{"add eax, next+1", .No_Form},
		{"push next", .No_Form},
		// Immediates larger than their operation, or than any of its forms.
		{"mov al, 256", .Immediate_Range},
		{"mov al, -129", .Immediate_Range},
		{"mov ax, 65536", .Immediate_Range},
		{"mov ax, -32769", .Immediate_Range},
		{"mov eax, 0x100000000", .Immediate_Range},
		{"mov eax, -0x80000001", .Immediate_Range},
		{"add rax, 0x80000000", .Immediate_Range},
		{"add rax, -0x80000001", .Immediate_Range},
		{"add r8, 0xFFFFFFFF", .Immediate_Range},
		{"add ax, -32769", .Immediate_Range},
		{"sub al, 256", .Immediate_Range},
		{"sub eax, 0x100000000", .Immediate_Range},
	}
	for reject in rejects {
		mnemonic, operands, problem := parse_x64(reject.text)
		if !expect(t, problem == "", "%q: %s", reject.text, problem) { continue }
		_, form, err := x64.encode(mnemonic, ..operands)
		expect(t, err == reject.want && form == -1, "%q: %v (form %d), not %v", reject.text, err, form, reject.want)
	}

	// One form named: an imm8 that is sign-extended must fit in 8 bits signed
	// once the operation's width has been applied.
	Named :: struct {
		form: string,
		text: string,
		want: x64.Error,
	}
	named := []Named {
		{"ADD r/m32, imm8", "add eax, 128", .Immediate_Range},
		{"ADD r/m32, imm8", "add eax, -129", .Immediate_Range},
		{"ADD r/m32, imm8", "add eax, 0xFFFFFF80", .None},
		{"ADD r/m16, imm8", "add ax, 0xFF80", .None},
		{"ADD r/m16, imm8", "add ax, 0xFF7F", .Immediate_Range},
		{"MOV r/m64, imm32", "mov rax, 0x80000000", .Immediate_Range},
		{"MOV r/m64, imm32", "mov rax, -0x80000000", .None},
		{"MOV r/m8, r8", "mov al, 1", .No_Form},
		{"RET", "ret", .None},
		{"UD2", "ud2", .None},
		{"CALL rel32", "call rax", .No_Form},
		{"CALL r/m64", "call next", .No_Form},
	}
	for n in named {
		index := form_named(n.form)
		if !expect(t, index >= 0, "no form %q", n.form) { continue }
		mnemonic, operands, problem := parse_x64(n.text)
		if !expect(t, problem == "" && mnemonic == x64.FORMS[index].mnemonic, "%q: %s", n.text, problem) { continue }
		_, err := x64.encode_form(x64.FORMS[index], ..operands)
		expect(t, err == n.want, "%q as %s: %v, not %v", n.text, n.form, err, n.want)
	}
}

// Every pair of byte registers in the three register-to-register byte forms:
// legal unless a high byte meets a register that needs REX, and then two
// bytes, or three with REX.
@(private = "file")
test_x64_byte_registers :: proc(t: ^T) {
	takes_rex :: proc(r: x64.Register) -> bool {
		return r >= .SPL && r <= .R15B
	}
	high :: proc(r: x64.Register) -> bool {
		return r >= .AH && r <= .BH
	}
	for name in ([]string{"MOV r/m8, r8", "ADD r/m8, r8", "SUB r/m8, r8"}) {
		form := x64.FORMS[form_named(name)]
		for a in x64.Register.AL ..= x64.Register.BH {
			for b in x64.Register.AL ..= x64.Register.BH {
				encoded, err := x64.encode_form(form, a, b)
				rex := takes_rex(a) || takes_rex(b)
				if (high(a) || high(b)) && rex {
					expect(t, err == .High_Byte_With_Rex, "%s %v, %v: %v", name, a, b, err)
				} else {
					want := 3 if rex else 2
					expect(t, err == .None && encoded.length == want, "%s %v, %v: %v, %d bytes", name, a, b, err, encoded.length)
				}
			}
		}
	}
}

// A Windows x64 function with a frame, each line encoded by encode and the
// whole called natively.
@(private = "file")
test_x64_prologue :: proc(t: ^T) {
	context.allocator = context.temp_allocator
	lines, ok := read_x64_fixture(t, "prologue.hex")
	if !ok { return }
	code := make([dynamic]byte)
	for line in lines {
		encoded, _, err := x64.encode(line.mnemonic, ..line.operands)
		if !expect(t, err == .None, "prologue.hex:%d: refused: %v", line.line, err) { return }
		expect_bytes(t, "prologue.hex", line, encoded)
		append(&code, ..encoded.bytes[:encoded.length])
	}
	if ODIN_OS != .Windows || ODIN_ARCH != .amd64 {
		skip(t, "the call is Windows x64 code")
		return
	}
	value, called := call_returning_u32(code[:])
	if !expect(t, called, "the code could not be loaded") { return }
	expect(t, value == 42, "returned %d, not 42", value)
}

// The SDM's Opcode and Instruction columns of each form, read again, give its
// encoding, opcode, digit, REX.W, operand kinds and immediate size.
@(private = "file")
test_tables_cite :: proc(t: ^T) {
	context.allocator = context.temp_allocator
	for form in x64.FORMS {
		rex_w, in_opcode, has_opcode, escape, relative := false, false, false, false, false
		opcode: u8
		digit := -1
		modrm_reg := false
		immediate := 0
		for token in strings.fields(form.sdm_opcode) {
			switch token {
			case "REX.W":
				rex_w = true
			case "+":
			case "/r":
				modrm_reg = true
			case "/0", "/1", "/2", "/3", "/4", "/5", "/6", "/7":
				digit = int(token[1] - '0')
			case "ib":
				immediate = 8
			case "iw":
				immediate = 16
			case "id":
				immediate = 32
			case "io":
				immediate = 64
			case "cd":
				relative = true
			case "0F":
				// The two-byte map's escape, before the opcode.
				expect(t, !has_opcode && !escape, "%s: 0F after the opcode in %q", form.instruction, form.sdm_opcode)
				escape = true
			case "rb", "rw", "rd", "ro":
				expect(t, in_opcode, "%s: %s without an opcode+", form.instruction, token)
			case:
				hex_part, plus, register_part := strings.partition(token, "+")
				value, parsed := strconv.parse_uint(hex_part, 16)
				if !expect(t, len(hex_part) == 2 && parsed && !has_opcode, "%s: cannot read %q in %q", form.instruction, token, form.sdm_opcode) { continue }
				opcode, has_opcode = u8(value), true
				in_opcode = plus != ""
				expect(t, register_part == "" || register_part == "rd", "%s: %q", form.instruction, token)
			}
		}

		encoding: x64.Encoding
		switch {
		case relative:
			encoding = .D
		case in_opcode:
			encoding = .OI if immediate > 0 else .O
		case modrm_reg:
			encoding = .MR
		case digit >= 0:
			encoding = .MI if immediate > 0 else .M
		case immediate > 0:
			encoding = .I
		case:
			encoding = .ZO
		}
		expect(t, has_opcode && opcode == form.opcode, "%s: opcode %02X, the SDM says %q", form.instruction, form.opcode, form.sdm_opcode)
		expect(t, encoding == form.encoding, "%s: %v, the SDM says %v", form.instruction, form.encoding, encoding)
		expect(t, rex_w == form.rex_w, "%s: REX.W %v, the SDM says %v", form.instruction, form.rex_w, rex_w)
		expect(t, escape == form.escape, "%s: escape %v, the SDM says %v", form.instruction, form.escape, escape)
		expect(t, relative == (form.operands[0] == .Rel32), "%s: %v, the SDM says cd %v", form.instruction, form.operands[0], relative)
		expect(t, digit < 0 || u8(digit) == form.digit, "%s: digit %d, the SDM says %d", form.instruction, form.digit, digit)
		got_immediate := 0
		if form.operands[1] >= .Imm8 { got_immediate = x64.KIND_BITS[form.operands[1]] }
		expect(t, got_immediate == immediate, "%s: an immediate of %d bits, the SDM says %d", form.instruction, got_immediate, immediate)

		// The Instruction column: the mnemonic, then the operands' kinds.
		name, _, rest := strings.partition(form.instruction, " ")
		expect(t, name == fmt.tprint(form.mnemonic), "%s is in the table as %v", form.instruction, form.mnemonic)
		words := strings.split(rest, ",") if rest != "" else []string{}
		expect(t, len(words) == count_operands(form), "%s has %d operands in the table", form.instruction, count_operands(form))
		for raw, slot in words {
			if slot >= len(form.operands) { break }
			kind := form.operands[slot]
			word := strings.trim_space(raw)
			in_rm := strings.has_prefix(word, "r/m")
			want := KIND_WORDS[kind]
			if in_rm && kind >= .R8 && kind <= .R64 { want = fmt.tprintf("r/m%d", x64.KIND_BITS[kind]) }
			expect(t, word == want, "%s, operand %d: %v in the table", form.instruction, slot + 1, kind)
			rm_slot := slot == 0 && (form.encoding == .M || form.encoding == .MI || form.encoding == .MR)
			expect(t, in_rm == rm_slot, "%s, operand %d: %s, but the table's %v puts it elsewhere", form.instruction, slot + 1, word, form.encoding)
		}
	}
}

// How the SDM's Instruction column writes each kind. Where the register is
// in ModRM.rm it writes r/m8 to r/m64, which in this table take registers
// only, except RM64.
@(private = "file")
KIND_WORDS := [x64.Kind]string {
	.None  = "",
	.R8    = "r8",
	.R16   = "r16",
	.R32   = "r32",
	.R64   = "r64",
	.RM64  = "r/m64",
	.Rel32 = "rel32",
	.AL    = "AL",
	.AX    = "AX",
	.EAX   = "EAX",
	.RAX   = "RAX",
	.Imm8  = "imm8",
	.Imm16 = "imm16",
	.Imm32 = "imm32",
	.Imm64 = "imm64",
}

@(private = "file")
count_operands :: proc(form: x64.Form) -> (count: int) {
	for kind in form.operands {
		if kind != .None { count += 1 }
	}
	return
}

// The SDM's "Flags Affected" of each mnemonic: the status flags set according
// to the result; the others are not affected. CALL and RET change flags only
// with a task switch, which 64-bit mode does not have; Jcc and UD2 affect
// none.
@(private = "file")
SDM_FLAGS := [x64.Mnemonic]bit_set[x64.Status_Flag] {
	.MOV  = {},
	.ADD  = {.OF, .SF, .ZF, .AF, .CF, .PF},
	.SUB  = {.OF, .SF, .ZF, .AF, .CF, .PF},
	.PUSH = {},
	.POP  = {},
	.CALL = {},
	.RET  = {},
	.JO   = {},
	.JB   = {},
	.UD2  = {},
}

// The status flags' bits in RFLAGS (SDM vol. 1, figure 3-8), and DF's.
@(private = "file")
FLAG_BITS := [x64.Status_Flag]u32 {
	.CF = 0x001,
	.PF = 0x004,
	.AF = 0x010,
	.ZF = 0x040,
	.SF = 0x080,
	.OF = 0x800,
}
@(private = "file")
STATUS_BITS :: u32(0x8D5)
@(private = "file")
DF_BIT :: u32(0x400)
// Bit 1 of RFLAGS is always 1.
@(private = "file")
RESERVED_BIT :: u32(0x2)

// FLAG-2: each form's flag effects are the SDM's for its mnemonic, and, run
// natively, each form leaves the flags it keeps as they were and sets the
// others as its operation's result says.
@(private = "file")
test_tables_flags :: proc(t: ^T) {
	context.allocator = context.temp_allocator
	for form in x64.FORMS {
		results: bit_set[x64.Status_Flag]
		for effect, flag in form.flags {
			if effect == .Result { results += {flag} }
		}
		expect(t, results == SDM_FLAGS[form.mnemonic], "%s: %v set by the result, the SDM says %v", form.instruction, results, SDM_FLAGS[form.mnemonic])
	}
	if ODIN_OS != .Windows || ODIN_ARCH != .amd64 {
		skip(t, "the native half is Windows x64 code")
		return
	}

	values := []u64 {
		0, 1, 0x0F, 0x7F, 0x80, 0xFF, 0x7FFF, 0x8000, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF,
		0x7FFF_FFFF_FFFF_FFFF, 0x8000_0000_0000_0000, max(u64),
	}
	immediates := []i64{0, 1, -1, 0x0F, 0x7F, -0x80, 0x7FFF, -0x8000, 0x7FFF_FFFF, -0x8000_0000}
	for form in x64.FORMS {
		if !runs_alone(form) { continue }
		width := x64.KIND_BITS[form.operands[0]]
		destination := register_numbered(form.operands[0], 0)
		for a in values {
			if form.operands[1] >= .Imm8 {
				for value in immediates {
					instruction, err := x64.encode_form(form, destination, x64.Immediate(value))
					if err != .None { continue }
					if !check_flags(t, form, instruction, a, u64(value), width) { return }
				}
			} else {
				for b in values {
					instruction, err := x64.encode_form(form, destination, register_numbered(form.operands[1], 1))
					if !expect(t, err == .None, "%s: %v", form.instruction, err) { return }
					if !check_flags(t, form, instruction, a, b, width) { return }
				}
			}
		}
	}
}

// The forms the native checks run between two other instructions: all but
// those that move the stack or leave the code.
@(private = "file")
runs_alone :: proc(form: x64.Form) -> bool {
	return form.mnemonic == .MOV || form.mnemonic == .ADD || form.mnemonic == .SUB
}

// The register of kind numbered n: 0 for RAX's family, 1 for RCX's.
@(private = "file")
register_numbered :: proc(kind: x64.Kind, n: u8) -> x64.Register {
	for r in x64.Register {
		if x64.register_width(r) == x64.KIND_BITS[kind] && x64.register_number(r) == n && !x64.is_high_byte(r) { return r }
	}
	return .RAX
}

// Runs the instruction with RAX = a, RCX = b and each of two sets of status
// flags, and compares the flags after it with the table's effects; false
// stops the caller at the first wrong run.
@(private = "file")
check_flags :: proc(t: ^T, form: x64.Form, instruction: x64.Encoded, a, b: u64, width: int) -> bool {
	for before in ([]u32{RESERVED_BIT, RESERVED_BIT | STATUS_BITS}) {
		after, called := run_for_flags(instruction, a, b, before)
		if !expect(t, called, "%s: the code could not be loaded", form.instruction) { return false }
		want := arithmetic_flags(form.mnemonic, a, b, width)
		for effect, flag in form.flags {
			if effect == .Kept { want = want &~ FLAG_BITS[flag] | before & FLAG_BITS[flag] }
		}
		got := after & (STATUS_BITS | DF_BIT)
		if !expect(t, got == want, "%s, a %X, b %X, flags %03X before: %03X after, the table says %03X", form.instruction, a, b, before, got, want) { return false }
	}
	return true
}

// The status flags ADD or SUB of width bits sets (SDM vol. 1,
// 3.4.3.1) for first and second, and none for MOV.
@(private = "file")
arithmetic_flags :: proc(mnemonic: x64.Mnemonic, first, second: u64, width: int) -> (flags: u32) {
	if mnemonic == .MOV { return }
	mask := max(u64) if width == 64 else (u64(1) << uint(width)) - 1
	top := u64(1) << uint(width - 1)
	a, b := first & mask, second & mask
	result: u64
	carry, overflow: bool
	if mnemonic == .ADD {
		result = (a + b) & mask
		carry = result < a
		overflow = (~(a ~ b) & (a ~ result) & top) != 0
	} else {
		result = (a - b) & mask
		carry = a < b
		overflow = ((a ~ b) & (a ~ result) & top) != 0
	}
	ones := 0
	for i in 0 ..< 8 { ones += int(result >> uint(i) & 1) }
	if carry { flags |= FLAG_BITS[.CF] }
	if ones % 2 == 0 { flags |= FLAG_BITS[.PF] }
	if (a ~ b ~ result) & 0x10 != 0 { flags |= FLAG_BITS[.AF] }
	if result == 0 { flags |= FLAG_BITS[.ZF] }
	if result & top != 0 { flags |= FLAG_BITS[.SF] }
	if overflow { flags |= FLAG_BITS[.OF] }
	return
}

// mov rax, a; mov rcx, b; push FLAGS; popfq; the instruction; pushfq;
// pop rax; ret: RFLAGS's low 32 bits after the instruction.
@(private = "file")
run_for_flags :: proc(instruction: x64.Encoded, a, b: u64, flags: u32) -> (after: u32, ok: bool) {
	instruction := instruction
	load := x64.FORMS[form_named("MOV r64, imm64")]
	load_a, _ := x64.encode_form(load, x64.Register.RAX, x64.Immediate(i64(a)))
	load_b, _ := x64.encode_form(load, x64.Register.RCX, x64.Immediate(i64(b)))
	code := make([dynamic]byte)
	append(&code, ..load_a.bytes[:load_a.length])
	append(&code, ..load_b.bytes[:load_b.length])
	// PUSH imm32 (68 id), then POPF (9D): RFLAGS from the stack.
	append(&code, 0x68, u8(flags), u8(flags >> 8), u8(flags >> 16), u8(flags >> 24), 0x9D)
	append(&code, ..instruction.bytes[:instruction.length])
	// PUSHF (9C), POP RAX (58), RET (C3).
	append(&code, 0x9C, 0x58, 0xC3)
	return call_returning_u32(code[:])
}

// The SDM's instructions that write DF or MXCSR (FLAG-5): none may be in the
// table.
@(private = "file")
CONTROL_WRITERS := [?]string {
	"CLD", "STD", "POPF", "POPFD", "POPFQ", "IRET", "IRETD", "IRETQ", "SYSRET", "SYSEXIT",
	"LDMXCSR", "VLDMXCSR", "FXRSTOR", "FXRSTOR64", "XRSTOR", "XRSTOR64", "XRSTORS", "XRSTORS64",
}

// FLAG-5: no form writes DF or MXCSR. No mnemonic of the table is one that
// does, and, run natively, no form changes DF or MXCSR.
@(private = "file")
test_tables_control_state :: proc(t: ^T) {
	context.allocator = context.temp_allocator
	for mnemonic in x64.Mnemonic {
		name := fmt.tprint(mnemonic)
		for writer in CONTROL_WRITERS {
			expect(t, name != writer, "%s writes DF or MXCSR and is in the table", name)
		}
	}
	if ODIN_OS != .Windows || ODIN_ARCH != .amd64 {
		skip(t, "the native half is Windows x64 code")
		return
	}

	// PUSH RAX (50), STMXCSR [RSP] (0F AE /3, ModRM 1C, SIB 24), POP RAX (58),
	// RET (C3): MXCSR.
	READ_MXCSR :: [?]byte{0x50, 0x0F, 0xAE, 0x1C, 0x24, 0x58, 0xC3}
	read := READ_MXCSR
	baseline, called := call_returning_u32(read[:])
	if !expect(t, called, "the code could not be loaded") { return }
	for form in x64.FORMS {
		if !runs_alone(form) { continue }
		second: x64.Operand = register_numbered(form.operands[1], 1)
		if form.operands[1] >= .Imm8 { second = x64.Immediate(1) }
		instruction, err := x64.encode_form(form, register_numbered(form.operands[0], 0), second)
		if !expect(t, err == .None, "%s: %v", form.instruction, err) { continue }

		code := make([dynamic]byte)
		append(&code, ..instruction.bytes[:instruction.length])
		append(&code, ..read[:])
		mxcsr, ran := call_returning_u32(code[:])
		expect(t, ran && mxcsr == baseline, "%s: MXCSR %X after it, %X before", form.instruction, mxcsr, baseline)

		flags, loaded := run_for_flags(instruction, 1, 1, RESERVED_BIT)
		expect(t, loaded && flags & DF_BIT == 0, "%s set DF", form.instruction)
	}
}

// Every x64 fixture of encoded instructions: the form fixtures, which hold
// every form of the table, and the sequences.
@(private = "file")
DECODE_FIXTURES := [?]string {
	"forms/mov.hex",
	"forms/add.hex",
	"forms/sub.hex",
	"forms/push.hex",
	"forms/pop.hex",
	"forms/call.hex",
	"forms/ret.hex",
	"forms/jo.hex",
	"forms/jb.hex",
	"forms/ud2.hex",
	"select.hex",
	"prologue.hex",
	"return-constant.hex",
}

// Why the bytes do not decode, all of them, to the instruction; "" when they
// do. An immediate is compared in the operand size the decoder found, so
// "mov al, 255" and "mov al, -1" are the same instruction; the registers fix
// that size.
@(private = "file")
round_trip :: proc(bytes: []byte, mnemonic: x64.Mnemonic, operands: []x64.Operand) -> string {
	decoded, err := decode.decode(bytes)
	if err != .None { return fmt.tprintf("does not decode: %v", err) }
	got := decoded.operands[:decoded.count]
	if decoded.length != len(bytes) { return fmt.tprintf("%v %v takes %d of the %d bytes", decoded.mnemonic, got, decoded.length, len(bytes)) }
	same := decoded.mnemonic == mnemonic && len(got) == len(operands)
	for operand, i in operands {
		if !same { break }
		same = same_operand(got[i], operand, decoded.size)
	}
	if !same { return fmt.tprintf("decodes to %v %v (%d bits)", decoded.mnemonic, got, decoded.size) }
	return ""
}

@(private = "file")
same_operand :: proc(decoded, want: x64.Operand, size: int) -> bool {
	switch d in decoded {
	case x64.Register:
		w, is := want.(x64.Register)
		return is && d == w
	case x64.Rip_Relative:
		w, is := want.(x64.Rip_Relative)
		return is && d == w
	case x64.Relative:
		w, is := want.(x64.Relative)
		return is && d == w
	case x64.Immediate:
		w, is := want.(x64.Immediate)
		mask := ~u64(0) >> uint(64 - size)
		return is && u64(d) & mask == u64(w) & mask
	}
	return false
}

// AA-2.6: every fixture line decodes, all its bytes, to the instruction its
// comment names.
@(private = "file")
test_x64_decode_round_trip :: proc(t: ^T) {
	context.allocator = context.temp_allocator
	decoded := 0
	for file in DECODE_FIXTURES {
		lines, ok := read_x64_fixture(t, file)
		if !ok { return }
		for line in lines {
			problem := round_trip(line.bytes, line.mnemonic, line.operands)
			expect(t, problem == "", "%s:%d: %s %s", file, line.line, hex(line.bytes), problem)
			decoded += 1
		}
	}
	expect(t, decoded > len(x64.FORMS), "only %d lines decoded", decoded)
}

// A decoding that differs from the fixture in any part fails the round trip.
@(private = "file")
test_x64_decode_mismatch :: proc(t: ^T) {
	context.allocator = context.temp_allocator
	Wrong :: struct {
		bytes: string,
		text:  string,
	}
	wrongs := []Wrong {
		{"89 C8", "mov eax, edx"}, // another register
		{"89 C8", "mov ecx, eax"}, // the operands swapped
		{"89 C8", "mov ax, cx"}, // another size
		{"89 C8", "add eax, ecx"}, // another mnemonic
		{"89 C8", "mov eax"}, // fewer operands
		{"C3", "ret rax"}, // more
		{"B0 05", "mov al, 6"}, // another immediate
		{"B0 05", "mov al, cl"}, // a register for an immediate
		{"48 B8 FF FF FF FF 00 00 00 00", "mov rax, -1"}, // the same in 32 bits, not in 64
		{"FF 15 08 00 00 00", "call [rip + 4]"}, // another displacement
		{"FF 15 08 00 00 00", "call rax"}, // a register for memory
		{"FF D0", "call [rip]"}, // memory for a register
		{"89 C8 C3", "mov eax, ecx"}, // a byte left over
		{"89", "mov eax, ecx"}, // too few bytes
		{"E8 08 00 00 00", "call next+4"}, // another rel32
		{"E8 00 00 00 00", "call [rip]"}, // memory for a rel32
		{"FF 15 00 00 00 00", "call next"}, // a rel32 for memory
		{"0F 80 00 00 00 00", "jb next"}, // another condition
		{"0F 0B", "ret"}, // another instruction
	}
	for wrong in wrongs {
		bytes, _, parsed := parse_hex(wrong.bytes)
		mnemonic, operands, problem := parse_x64(wrong.text)
		if !expect(t, parsed && problem == "", "%q, %q: %s", wrong.bytes, wrong.text, problem) { continue }
		expect(t, round_trip(bytes, mnemonic, operands) != "", "%s passed as %q", wrong.bytes, wrong.text)
	}
}

// The SDM's rules at the edges of the rows: prefixes, REX, the sizes they
// give, memory, and the bytes the decoder refuses.
@(private = "file")
test_x64_decode_edges :: proc(t: ^T) {
	context.allocator = context.temp_allocator
	Edge :: struct {
		bytes: string,
		text:  string, // the instruction, or "" when want is an error
		size:  int,
		want:  decode.Error,
	}
	edges := []Edge {
		// A REX followed by another prefix is ignored, and of two REX the
		// last counts (2.2.1).
		{"48 66 89 C8", "mov ax, cx", 16, .None},
		{"41 48 89 C8", "mov rax, rcx", 64, .None},
		// REX.W wins over 66 (2.2.1.2); REX.X has no index to extend.
		{"66 48 89 C8", "mov rax, rcx", 64, .None},
		{"4A 89 C8", "mov rax, rcx", 64, .None},
		// Byte operations: 66 and REX.W do not change their size; any REX
		// makes 4 to 7 SPL to DIL.
		{"66 88 C8", "mov al, cl", 8, .None},
		{"48 88 C8", "mov al, cl", 8, .None},
		{"40 B4 01", "mov spl, 1", 8, .None},
		{"B4 01", "mov ah, 1", 8, .None},
		// Rows of the same opcodes at other sizes.
		{"C7 C0 01 00 00 00", "mov eax, 1", 32, .None},
		{"66 C7 C0 01 00", "mov ax, 1", 16, .None},
		{"B8 FF FF FF FF", "mov eax, 0xFFFFFFFF", 32, .None},
		{"66 50", "push ax", 16, .None},
		{"66 41 58", "pop r8w", 16, .None},
		{"48 50", "push rax", 64, .None},
		{"66 48 5D", "pop rbp", 64, .None},
		{"48 FF D0", "call rax", 64, .None},
		// [rip + disp32] in any r/m, before an immediate; REX.B does not
		// change it (2.2.1.6).
		{"89 05 08 00 00 00", "mov [rip + 8], eax", 32, .None},
		{"81 05 F8 FF FF FF 01 00 00 00", "add [rip - 8], 1", 32, .None},
		{"41 FF 15 00 00 00 00", "call [rip]", 64, .None},
		// A rel32 after the opcode; REX.W wins over 66 for near jumps and
		// calls, and UD2 is UD2 whatever its prefixes.
		{"48 E8 08 00 00 00", "call next+8", 64, .None},
		{"66 48 E8 08 00 00 00", "call next+8", 64, .None},
		{"66 48 0F 80 F0 FF FF FF", "jo next-16", 64, .None},
		{"41 0F 82 00 01 00 00", "jb next+256", 64, .None},
		{"66 0F 0B", "ud2", 16, .None},
		{"48 0F 0B", "ud2", 64, .None},
		// Bytes that end too soon.
		{"0F", "", 0, .Truncated},
		{"E8 00 00", "", 0, .Truncated},
		{"0F 82 00 00 00", "", 0, .Truncated},
		{"", "", 0, .Truncated},
		{"66", "", 0, .Truncated},
		{"48", "", 0, .Truncated},
		{"89", "", 0, .Truncated},
		{"FF 15 00 00", "", 0, .Truncated},
		{"B8 01 00", "", 0, .Truncated},
		{"48 B8 01 00 00 00 00 00 00", "", 0, .Truncated},
		// More than 15 bytes (2.3.11).
		{"66 66 66 66 66 66 66 66 66 66 66 66 66 66 66", "", 0, .Too_Long},
		{"66 66 66 66 66 66 66 66 66 66 66 66 66 66 89 C8", "", 0, .Too_Long},
		{"40 40 40 40 40 40 40 40 40 40 40 B8 01 00 00 00", "", 0, .Too_Long},
		// Not among the rows: another opcode, prefix or digit, other
		// addressing, and near branches with 66.
		{"90", "", 0, .Not_Decoded},
		{"F3 C3", "", 0, .Not_Decoded},
		{"83 C8 01", "", 0, .Not_Decoded},
		{"80 F8 01", "", 0, .Not_Decoded},
		{"C7 C8 01 00 00 00", "", 0, .Not_Decoded},
		{"FF D8", "", 0, .Not_Decoded},
		{"89 45 08", "", 0, .Not_Decoded},
		{"89 04 24", "", 0, .Not_Decoded},
		{"89 00", "", 0, .Not_Decoded},
		{"66 FF D0", "", 0, .Not_Decoded},
		{"66 C3", "", 0, .Not_Decoded},
		{"66 E8 00 00 00 00", "", 0, .Not_Decoded},
		{"66 0F 80 00 00 00 00", "", 0, .Not_Decoded},
		{"66 0F 82 00 00 00 00", "", 0, .Not_Decoded},
		{"0F 84 00 00 00 00", "", 0, .Not_Decoded}, // je: a row not read yet
		{"0F 05", "", 0, .Not_Decoded}, // syscall
	}
	for edge in edges {
		bytes: []byte
		if edge.bytes != "" {
			parsed: bool
			bytes, _, parsed = parse_hex(edge.bytes)
			if !expect(t, parsed, "%q: bad bytes", edge.bytes) { continue }
		}
		decoded, err := decode.decode(bytes)
		if edge.want != .None {
			expect(t, err == edge.want, "%s: %v, not %v", edge.bytes, err, edge.want)
			continue
		}
		mnemonic, operands, problem := parse_x64(edge.text)
		if !expect(t, problem == "", "%q: %s", edge.text, problem) { continue }
		problem = round_trip(bytes, mnemonic, operands)
		expect(t, problem == "" && decoded.size == edge.size, "%s as %q: %s, %d bits", edge.bytes, edge.text, problem, decoded.size)
	}
}

// AA-2.6b: the length of instructions of every shape the opcode maps give
// (SDM vol. 2, appendix A), where control goes after each, and the bytes
// refused. Every proper start of a whole instruction is Truncated.
@(private = "file")
test_x64_decode_extent :: proc(t: ^T) {
	context.allocator = context.temp_allocator
	Case :: struct {
		bytes:  string,
		extent: decode.Extent, // when want is .None
		want:   decode.Error,
	}
	cases := []Case {
		{"90", {length = 1}, .None}, // nop
		{"F3 C3", {length = 2, flow = .Stop}, .None}, // rep ret
		{"C2 08 00", {length = 3, flow = .Stop}, .None}, // ret 8
		{"04 01", {length = 2}, .None}, // add al, 1
		{"05 01 00 00 00", {length = 5}, .None}, // add eax, 1
		{"66 66 05 01 00", {length = 5}, .None}, // add ax, 1, with 66 twice
		{"C8 10 00 00", {length = 4}, .None}, // enter 16, 0
		// Far and interrupt returns and the returns from a system call go to
		// an address they read, never on.
		{"CA 08 00", {length = 3, flow = .Stop}, .None}, // retf 8
		{"CB", {length = 1, flow = .Stop}, .None}, // retf
		{"48 CB", {length = 2, flow = .Stop}, .None}, // retfq
		{"CF", {length = 1, flow = .Stop}, .None}, // iretd
		{"48 CF", {length = 2, flow = .Stop}, .None}, // iretq
		{"0F 07", {length = 2, flow = .Stop}, .None}, // sysret
		{"48 0F 07", {length = 3, flow = .Stop}, .None}, // sysretq
		{"0F 35", {length = 2, flow = .Stop}, .None}, // sysexit
		{"0F 05", {length = 2}, .None}, // syscall: the kernel comes back after it
		{"0F 34", {length = 2}, .None}, // sysenter: taken as going on, which only adds a way in
		{"CC", {length = 1}, .None}, // int3
		{"B8 01 00 00 00", {length = 5}, .None}, // mov eax, 1
		{"66 B8 01 00", {length = 4}, .None}, // mov ax, 1
		{"48 B8 01 00 00 00 00 00 00 00", {length = 10}, .None}, // mov rax, 1
		{"48 66 B8 01 00", {length = 5}, .None}, // a REX before another prefix is ignored: mov ax, 1
		{"A1 00 10 00 00 00 00 00 00", {length = 9}, .None}, // mov eax, [0x1000]
		{"67 66 A1 00 10 00 00", {length = 7}, .None}, // mov ax, [0x1000], a 32-bit address
		// ModRM, SIB and displacements (tables 2-2 and 2-3).
		{"89 C8", {length = 2}, .None}, // mov eax, ecx
		{"8B 00", {length = 2}, .None}, // mov eax, [rax]
		{"8B 45 08", {length = 3}, .None}, // mov eax, [rbp + 8]
		{"8B 85 00 01 00 00", {length = 6}, .None}, // mov eax, [rbp + 256]
		{"8B 05 00 01 00 00", {length = 6, rip = 2}, .None}, // mov eax, [rip + 256]
		{"48 8B 05 00 01 00 00", {length = 7, rip = 3}, .None}, // mov rax, [rip + 256]
		{"C7 05 00 01 00 00 01 00 00 00", {length = 10, rip = 2}, .None}, // mov dword [rip + 256], 1: the immediate follows
		{"0F B6 05 00 01 00 00", {length = 7, rip = 3}, .None}, // movzx eax, byte [rip + 256]
		{"8B 04 24", {length = 3}, .None}, // mov eax, [rsp]
		{"8B 04 25 00 01 00 00", {length = 7}, .None}, // mov eax, [256]
		{"8B 44 24 08", {length = 4}, .None}, // mov eax, [rsp + 8]
		{"8B 84 24 00 01 00 00", {length = 7}, .None}, // mov eax, [rsp + 256]
		{"83 C0 01", {length = 3}, .None}, // add eax, 1
		{"81 C0 00 01 00 00", {length = 6}, .None}, // add eax, 256
		// With REX.W a 66 does not shorten the immediate (SDM vol. 1, 3.6.1).
		{"66 48 05 00 01 00 00", {length = 7}, .None}, // add rax, 256
		{"66 48 81 C0 00 01 00 00", {length = 8}, .None}, // add rax, 256
		{"66 48 69 C0 00 01 00 00", {length = 8}, .None}, // imul rax, rax, 256
		{"66 48 C7 C0 01 00 00 00", {length = 8}, .None}, // mov rax, 1
		{"66 48 F7 C0 01 00 00 00", {length = 8}, .None}, // test rax, 1
		{"66 48 B8 01 00 00 00 00 00 00 00", {length = 11}, .None}, // mov rax, 1
		{"48 66 81 C0 00 01", {length = 6}, .None}, // a REX before the 66 is ignored: add ax, 256
		{"66 81 C0 00 01", {length = 5}, .None}, // add ax, 256
		{"C7 45 F8 01 00 00 00", {length = 7}, .None}, // mov dword [rbp - 8], 1
		{"C6 45 F8 01", {length = 4}, .None}, // mov byte [rbp - 8], 1
		{"66 C7 45 F8 01 00", {length = 6}, .None}, // mov word [rbp - 8], 1
		{"8F C0", {length = 2}, .None}, // pop rax
		{"F6 C0 01", {length = 3}, .None}, // test al, 1
		{"F7 C0 01 00 00 00", {length = 6}, .None}, // test eax, 1
		{"66 F7 C0 01 00", {length = 5}, .None}, // test ax, 1
		{"F6 D8", {length = 2}, .None}, // neg al
		{"F7 D8", {length = 2}, .None}, // neg eax
		{"FF C0", {length = 2}, .None}, // inc eax
		{"66 FF C0", {length = 3}, .None}, // inc ax
		{"66 FF F0", {length = 3}, .None}, // push ax
		{"FF D0", {length = 2, flow = .Call_Indirect}, .None}, // call rax
		{"FF 1C 24", {length = 3, flow = .Call_Indirect}, .None}, // call far [rsp]
		{"FF 15 00 01 00 00", {length = 6, flow = .Call_Indirect, rip = 2}, .None}, // call [rip + 256]
		{"FF E0", {length = 2, flow = .Indirect}, .None}, // jmp rax
		{"FF 24 C5 00 01 00 00", {length = 7, flow = .Indirect}, .None}, // jmp [rax * 8 + 256]
		{"FF 2D 00 01 00 00", {length = 6, flow = .Indirect, rip = 2}, .None}, // jmp far [rip + 256]
		// The two-byte and three-byte maps.
		{"0F 0B", {length = 2, flow = .Stop}, .None}, // ud2
		{"0F 05", {length = 2}, .None}, // syscall
		{"0F B6 C1", {length = 3}, .None}, // movzx eax, cl
		{"0F 1F 44 00 00", {length = 5}, .None}, // nop dword [rax + rax]
		{"F3 0F 1E FA", {length = 4}, .None}, // endbr64
		{"0F A4 C1 04", {length = 4}, .None}, // shld ecx, eax, 4
		{"0F 78 C1", {length = 3}, .None}, // vmread rcx, rax
		{"66 0F 78 C1 08 10", {length = 6}, .None}, // extrq xmm1, 8, 16
		{"F2 0F 78 C1 08 10", {length = 6}, .None}, // insertq xmm0, xmm1, 8, 16
		{"66 0F 79 C1", {length = 4}, .None}, // extrq xmm0, xmm1
		{"F2 0F 79 C1", {length = 4}, .None}, // insertq xmm0, xmm1
		{"0F C2 C1 00", {length = 4}, .None}, // cmpeqps xmm0, xmm1, whose opcode is RET's
		{"66 0F 38 00 C1", {length = 5}, .None}, // pshufb xmm0, xmm1
		{"66 0F 3A 0F C1 08", {length = 6}, .None}, // palignr xmm0, xmm1, 8
		// Jumps and calls.
		{"74 02", {length = 2, flow = .Conditional, condition = 4, offset = 2}, .None}, // je +2
		{"7F FE", {length = 2, flow = .Conditional, condition = 0xF, offset = -2}, .None}, // jg -2
		{"0F 85 F0 FF FF FF", {length = 6, flow = .Conditional, condition = 5, offset = -16}, .None}, // jne -16
		{"0F 80 00 01 00 00", {length = 6, flow = .Conditional, condition = 0, offset = 256}, .None}, // jo +256
		{"EB FB", {length = 2, flow = .Jump, offset = -5}, .None}, // jmp -5
		{"E9 00 01 00 00", {length = 5, flow = .Jump, offset = 256}, .None}, // jmp +256
		{"E8 00 FF FF FF", {length = 5, flow = .Call, offset = -256}, .None}, // call -256
		// Refused: not in 64-bit mode, VEX, EVEX, XOP and 3DNow!, jumps
		// that read RCX, and jumps and calls with 66.
		{"06", {}, .Not_Decoded},
		{"0F 04", {}, .Not_Decoded},
		{"C5 F8 77", {}, .Not_Decoded},
		{"C4 E2 79 18 C0", {}, .Not_Decoded},
		{"62 F1 7C 48 28 C1", {}, .Not_Decoded},
		{"8F E8 78 C2 C1 00", {}, .Not_Decoded},
		{"0F 0F C1 B4", {}, .Not_Decoded},
		{"E3 05", {}, .Not_Decoded},
		{"E2 05", {}, .Not_Decoded},
		{"66 74 02", {}, .Not_Decoded},
		{"66 0F 84 00 01", {}, .Not_Decoded},
		{"66 E8 00 01", {}, .Not_Decoded},
		{"66 EB 02", {}, .Not_Decoded},
		{"66 FF D0", {}, .Not_Decoded}, // call ax on AMD
		{"66 FF 1C 24", {}, .Not_Decoded},
		{"66 FF E0", {}, .Not_Decoded},
		{"66 FF 2C 24", {}, .Not_Decoded},
		{"C7 F8 00 01 00 00", {}, .Not_Decoded}, // xbegin +256: to its target when the transaction aborts
		{"66 C7 F8 00 01", {}, .Not_Decoded},
		{"C6 F8 01", {}, .Not_Decoded}, // xabort 1
		// Cut short: EXTRQ with one of its two immediates.
		{"66 0F 78 C1 08", {}, .Truncated},
		// More than 15 bytes (2.3.11).
		{"66 66 66 66 66 66 66 66 66 66 66 66 66 66 66", {}, .Too_Long},
		{"66 66 66 66 66 66 66 66 66 66 66 66 66 05 01 00", {}, .Too_Long},
	}
	starts := 0
	for c in cases {
		bytes, _, parsed := parse_hex(c.bytes)
		if !expect(t, parsed, "%q: bad bytes", c.bytes) { continue }
		got, err := decode.extent(bytes)
		if c.want != .None {
			expect(t, err == c.want, "%s: %v, not %v", c.bytes, err, c.want)
			continue
		}
		expect(t, err == .None && got == c.extent, "%s: %v %v, not %v", c.bytes, got, err, c.extent)
		for end in 0 ..< len(bytes) {
			_, err = decode.extent(bytes[:end])
			expect(t, err == .Truncated, "%s cut to %d bytes: %v", c.bytes, end, err)
			starts += 1
		}
	}
	expect(t, starts > len(cases), "only %d starts", starts)
}
