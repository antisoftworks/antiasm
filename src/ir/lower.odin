// The tree to the IR: the resolve and check stages of docs/diagnostics.md.
// Names are resolved (03xx), and types, operands, operations, constants and
// contracts are checked (05xx, 06xx, 07xx). A declaration that gets a
// diagnostic here is marked, and verify leaves it (docs/diagnostics.md,
// Order).
package ir

import "core:fmt"
import "core:math/big"
import "core:slice"
import "core:strings"

import "../syntax"

@(private)
Lowerer :: struct {
	source:      string,
	module_name: string,
	diagnostics: [dynamic]syntax.Diagnostic,
	top:         map[string]Top, // the top-level names, each declared once
	constants:   [dynamic]Constant_State,
	working:     [dynamic]string, // the constants being worked out, for E0603
	functions:   [dynamic]Function,
	definitions: [dynamic]Definition, // the declaration of each of functions
	entry:       Maybe(string), // the function with #entry, once one is seen
}

@(private)
Top :: struct {
	what:  string, // the kind of thing it is, for E0604: a type, or data, a layout, an import
	index: int, // in constants or functions
	kind:  enum u8 {
		Constant,
		Function,
		Data, // data or rodata
		Other,
	},
	span:  Span, // the name where it is declared
}

// A function's declaration: what it says, and where it is.
@(private)
Definition :: struct {
	fn:   syntax.Function,
	span: Span, // the whole declaration
}

@(private)
Constant_State :: struct {
	name:  syntax.Name,
	decl:  syntax.Constant,
	type:  Type,
	state: enum u8 {
		Waiting,
		Done,
		Failed,
	},
	value: ^big.Int, // when done: the exact value, read in its type
	bits:  u64, // and its bits
}

// Where an expression or operand is read: the function whose registers and
// labels are in scope (none in a constant), the declaration it belongs to,
// and its unknown names and labels, each reported once per declaration
// (docs/diagnostics.md, Order).
@(private)
Scope :: struct {
	function: ^Function,
	decl:     string,
	unknown:  ^[dynamic]Unknown,
	labels:   ^[dynamic]Unknown,
}

@(private)
Unknown :: struct {
	name:  syntax.Name,
	again: [dynamic]Span, // the later uses
}

// The L1 operations of language.md past the IR (ir.odin), each named as
// E0905 names it: lea takes a memory operand, which AA-3.3 brings.
@(private)
LATER_MNEMONICS := [?]string{"lea"}

// The L1 operations of language.md the IR holds; with LATER_MNEMONICS, every
// one, for E0510's fix.
@(private)
MNEMONICS := [?]string {
	"mov", "add", "sub", "mul", "div", "rem", "neg", "and", "or", "xor", "not",
	"shl", "shr", "sar", "rol", "ror", "movzx", "movsx", "trunc", "bitcast",
	"ret", "call", "trap", "jmp", "jz", "jnz",
	"je", "jne", "jb", "jbe", "ja", "jae", "jl", "jle", "jg", "jge",
	"sete", "setne", "setb", "setbe", "seta", "setae", "setl", "setle", "setg", "setge",
}

@(private)
CONVENTIONS := [?]string{"c", "win64", "vectorcall"}

// The module of file, which parsed with no diagnostic, and the diagnostics of
// resolve and check, in the order they were found.
lower :: proc(file: syntax.File, source: string, allocator := context.allocator) -> (module: Module, diagnostics: []syntax.Diagnostic) {
	context.allocator = allocator
	l := Lowerer{source = source, module_name = file.module.text}
	for u in file.uses {
		later(&l, "use of another module", u.span)
	}
	declare(&l, file.decls)
	for &c in l.constants {
		constant_value(&l, &c)
	}
	for &f, i in l.functions {
		body(&l, &f, l.definitions[i])
	}
	hold_back(&l, file.decls)
	constants := make([dynamic]Constant)
	for c in l.constants {
		if c.state == .Done { append(&constants, Constant{c.name.text, c.type, c.bits, c.name.span}) }
	}
	return {l.module_name, constants[:], l.functions[:], file.module.span}, l.diagnostics[:]
}

// Every top-level name, and the signature and contract of every function, so
// that a body can name what comes after it.
@(private)
declare :: proc(l: ^Lowerer, decls: []syntax.Decl) {
	for d in decls {
		if first, twice := l.top[d.name.text]; twice {
			report(l, .E0302, d.name.span, {{"name", d.name.text}, {"module", l.module_name}}, note = {first.span, "first declared here"})
			continue
		}
		top := Top{span = d.name.span, kind = .Other}
		switch k in d.kind {
		case syntax.Constant:
			top.kind, top.index = .Constant, len(l.constants)
			top.what = k.type.text
			append(&l.constants, Constant_State{name = d.name, decl = k, type = type_named(k.type.text)})
		case syntax.Function:
			top.kind, top.index = .Function, len(l.functions)
			top.what = "a function"
			append(&l.functions, Function{name = d.name.text, span = d.name.span})
			append(&l.definitions, Definition{k, d.span})
		case syntax.Data:
			top.kind = .Data
			top.what = "data" if k.writable else "rodata"
			later(l, top.what, d.name.span)
		case syntax.Layout:
			top.what = "a layout"
			later(l, top.what, d.name.span)
		case syntax.Import:
			top.what = "an import"
			later(l, top.what, d.name.span)
		}
		l.top[d.name.text] = top
	}
	for &f, i in l.functions {
		before := len(l.diagnostics)
		signature(l, &f, l.definitions[i])
		f.rejected = len(l.diagnostics) > before
	}
}

@(private)
signature :: proc(l: ^Lowerer, f: ^Function, d: Definition) {
	fn := d.fn
	registers := make([dynamic]Register)
	add_registers(l, f, &registers, fn.params, .Param)
	add_registers(l, f, &registers, fn.results, .Result)
	for local in fn.locals.? or_else nil {
		if local.slot {
			later(l, "a slot", local.name.span)
			continue
		}
		add_register(l, f, &registers, local.name, local.type.element.text, .Local)
	}
	f.params, f.results = len(fn.params), len(fn.results)
	if conv, written := fn.convention.?; written {
		f.convention = convention(l, conv)
	}
	for a in fn.attributes {
		attribute(l, f, fn, a)
	}
	_, f.defined = fn.body.?
	f.end = {d.span.end - 1, d.span.end} if f.defined else fn.opening
}

@(private)
add_registers :: proc(l: ^Lowerer, f: ^Function, registers: ^[dynamic]Register, params: []syntax.Param, kind: Reg_Kind) {
	for p in params {
		add_register(l, f, registers, p.name, p.type.text, kind)
	}
}

@(private)
add_register :: proc(l: ^Lowerer, f: ^Function, registers: ^[dynamic]Register, name: syntax.Name, type: string, kind: Reg_Kind) {
	// A register named twice is still added, so the signature keeps its
	// shape and its callers are checked against it.
	if r, twice := register_named(f.registers, name.text); twice {
		report(l, .E0312, name.span, {{"name", name.text}, {"fn", f.name}}, note = {f.registers[r].span, "first declared here"})
	} else if _, top := l.top[name.text]; top {
		report(l, .E0303, name.span, {{"name", name.text}, {"fn", f.name}})
	}
	append(registers, Register{name.text, type_named(type), kind, name.span})
	f.registers = registers[:]
}

@(private)
convention :: proc(l: ^Lowerer, written: syntax.String_Literal) -> Convention {
	for c, i in CONVENTIONS {
		if written.value == c { return Convention(i) }
	}
	fix: Maybe(syntax.Fix)
	if near, found := one_edit_away(written.value, CONVENTIONS[:]); found {
		fix = maybe_replace(written.span, fmt.aprintf("%q", near))
	}
	report(l, .E0309, written.span, {{"conv", written.value}}, fix)
	return .C
}

@(private)
attribute :: proc(l: ^Lowerer, f: ^Function, fn: syntax.Function, a: syntax.Attribute) {
	switch a.kind {
	case .Entry:
		f.entry = true
		results := result_regs(f^)
		if f.params != 0 || len(results) != 1 || results[0].type != .U32 {
			report(l, .E0706, fn.header, {{"fn", f.name}})
		}
		if other, seen := l.entry.?; seen {
			report(l, .E0310, a.span, {{"fn", f.name}, {"other", other}})
		} else {
			l.entry = f.name
		}
	case .Export:
		symbol, named := a.symbol.?
		f.export = symbol.value if named else f.name
	case .Reads:
		f.reads = effect(l, f, a)
	case .Writes:
		f.writes = effect(l, f, a)
	case .Fp:
		f.fp = .Reassociate if word_of(a) == "reassociate" else .Strict
	case .Align, .Cpu, .Clobber:
		later(l, syntax.ATTRIBUTE_NAMES[a.kind], a.span)
	}
}

// The word of an attribute, or "" when it has none: #reads and #writes may
// have none, #fp always has its mode, strict or reassociate.
@(private)
word_of :: proc(a: syntax.Attribute) -> string {
	if word, said := a.word.?; said { return word.text }
	return ""
}

@(private)
effect :: proc(l: ^Lowerer, f: ^Function, a: syntax.Attribute) -> Effect {
	e := Effect{declared = true, span = a.span}
	if word := word_of(a); word != "" {
		e.any = word == "any"
		return e
	}
	regions := make([dynamic]Region)
	for r in a.regions {
		if _, ranged := r.range.?; ranged {
			later(l, "a region with a range", r.name.span)
			continue
		}
		if reg, found := register_named(f.registers, r.name.text); found && int(reg) < f.params && f.registers[reg].type == .Ptr {
			append(&regions, Region{reg, r.name.span})
		} else if top, declared := l.top[r.name.text]; declared && top.kind == .Data {
			later(l, "a region over data", r.name.span)
		} else {
			report(l, .E0714, r.name.span, {{"name", r.name.text}})
		}
	}
	e.regions = regions[:]
	return e
}

@(private)
body :: proc(l: ^Lowerer, f: ^Function, d: Definition) {
	lines, defined := d.fn.body.?
	if !defined { return }
	unknown := make([dynamic]Unknown)
	unknown_labels := make([dynamic]Unknown)
	s := Scope{function = f, decl = f.name, unknown = &unknown, labels = &unknown_labels}
	before := len(l.diagnostics)
	// Every label first, so that a jump may name one further down.
	labels := make([dynamic]Label)
	for line in lines {
		k := line.(syntax.Label_Line) or_continue
		if first, twice := label_named(labels[:], k.label.text); twice {
			report(l, .E0304, k.label.span, {{"label", k.label.text}, {"fn", f.name}}, note = {labels[first].span, "first declared here"})
			continue
		}
		append(&labels, Label{k.label.text, -1, k.label.span})
	}
	f.labels = labels[:]
	out := make([dynamic]Instruction)
	for line in lines {
		switch k in line {
		case syntax.Label_Line:
			// A label names the next line that is an operation (CF-1).
			at, _ := label_named(f.labels, k.label.text)
			if f.labels[at].at < 0 { f.labels[at].at = len(out) }
		case syntax.L0_Block:
			later(l, "an x64 block", k.header)
		case syntax.Instruction:
			if ins, ok := instruction(l, f, s, k); ok { append(&out, ins) }
		case syntax.Call:
			if ins, ok := call(l, f, s, k); ok { append(&out, ins) }
		}
	}
	report_unknown(l, s)
	f.body = out[:]
	f.rejected ||= len(l.diagnostics) > before
}

@(private)
label_named :: proc(labels: []Label, name: string) -> (index: int, found: bool) {
	for label, i in labels {
		if label.name == name { return i, true }
	}
	return
}

@(private)
instruction :: proc(l: ^Lowerer, f: ^Function, s: Scope, ins: syntax.Instruction) -> (out: Instruction, ok: bool) {
	op := ins.mnemonic.text
	out.span = ins.span
	out.op = op_named(op)
	switch op {
	case "mov", "movzx", "movsx", "trunc", "bitcast":
		// A load or a store, whose suffix gives the width of memory, is
		// AA-3.3's.
		for o in ins.operands {
			if m, is_memory := o.(syntax.Memory); is_memory {
				later(l, "a memory operand", m.span)
				return
			}
		}
		no_suffix(l, ins.suffixes)
		if op == "mov" { return binary(l, f, s, ins, out) }
		return conversion(l, f, s, ins, out)
	case "add", "sub", "mul":
		out.policy = policy(l, ins)
		return binary(l, f, s, ins, out)
	case "div", "rem", "and", "or", "xor":
		no_suffix(l, ins.suffixes)
		out = binary(l, f, s, ins, out) or_return
		// A constant divisor of 0 always traps (semantics.md DIV-5).
		if d, constant := out.sources[0].value.(Immediate); constant && d.bits == 0 && (out.op == .Div || out.op == .Rem) {
			report(l, .E0529, out.sources[0].span, {{"op", op}})
			return out, false
		}
		return out, true
	case "neg":
		out.policy = policy(l, ins)
		return unary(l, f, s, ins, out)
	case "not":
		no_suffix(l, ins.suffixes)
		return unary(l, f, s, ins, out)
	case "shl", "shr", "sar", "rol", "ror":
		no_suffix(l, ins.suffixes)
		return shift(l, f, s, ins, out)
	case "jmp":
		no_suffix(l, ins.suffixes)
		operand_count(l, ins, 1) or_return
		out.label = label_operand(l, s, ins.operands[0]) or_return
		return out, true
	case "jz", "jnz":
		// jz a is je a, 0, and jnz a is jne a, 0 (CMP-6).
		out.op, out.condition = .Jump, .E if op == "jz" else .Ne
		no_suffix(l, ins.suffixes)
		operand_count(l, ins, 2) or_return
		a, _ := compared(l, f, s, ins.mnemonic, out.condition, ins.operands[0]) or_return
		out.sources = slice.clone([]Operand{a, {Immediate{0}, {a.span.end, a.span.end}}})
		out.label = label_operand(l, s, ins.operands[1]) or_return
		return out, true
	case "ret", "trap":
		no_suffix(l, ins.suffixes)
		return out, operand_count(l, ins, 0)
	}
	if c, is_jump := condition_of(op, "j"); is_jump {
		out.op, out.condition = .Jump, c
		no_suffix(l, ins.suffixes)
		operand_count(l, ins, 3) or_return
		out.sources = compare(l, f, s, ins.mnemonic, c, ins.operands[0], ins.operands[1]) or_return
		out.label = label_operand(l, s, ins.operands[2]) or_return
		return out, true
	}
	if c, is_set := condition_of(op, "set"); is_set {
		out.op, out.condition = .Set, c
		no_suffix(l, ins.suffixes)
		operand_count(l, ins, 3) or_return
		dest := destination(l, s, op, ins.operands[0]) or_return
		// setCC writes 1 or 0 into a u8 (CMP-2).
		if type := f.registers[dest.reg].type; type != .U8 {
			report(l, .E0525, dest.span, {{"op", op}, {"dest", f.registers[dest.reg].name}, {"type", TYPE_NAMES[type]}})
			return
		}
		out.sources = compare(l, f, s, ins.mnemonic, c, ins.operands[1], ins.operands[2]) or_return
		out.dests = slice.clone([]Dest{dest})
		return out, true
	}
	if slice.contains(LATER_MNEMONICS[:], op) {
		later(l, op, ins.mnemonic.span)
		return
	}
	fix: Maybe(syntax.Fix)
	known := slice.concatenate([][]string{MNEMONICS[:], LATER_MNEMONICS[:]})
	if near, found := one_edit_away(op, known); found {
		fix = maybe_replace(ins.mnemonic.span, near)
	}
	report(l, .E0510, ins.mnemonic.span, {{"op", op}}, fix)
	return
}

// The operation of a mnemonic of the IR's own; .Mov for any other, which the
// caller has ruled out or changes.
@(private)
op_named :: proc(mnemonic: string) -> (op: Op) {
	for name, o in OP_NAMES {
		if name == mnemonic { op = o }
	}
	return
}

// The condition of a mnemonic prefix + CC: jb, setge.
@(private)
condition_of :: proc(mnemonic, prefix: string) -> (c: Condition, ok: bool) {
	if !strings.has_prefix(mnemonic, prefix) { return }
	for name, k in CONDITION_NAMES {
		if mnemonic[len(prefix):] == name { c, ok = k, true }
	}
	return
}

// d, s: a destination register and a source of its type. Every operation
// but mov takes integers only (E0502).
@(private)
binary :: proc(l: ^Lowerer, f: ^Function, s: Scope, ins: syntax.Instruction, with: Instruction) -> (out: Instruction, ok: bool) {
	out = with
	op := ins.mnemonic.text
	operand_count(l, ins, 2) or_return
	dest := destination(l, s, op, ins.operands[0]) or_return
	type := f.registers[dest.reg].type
	if out.op != .Mov && !is_integer(type) {
		report(l, .E0502, dest.span, {{"op", op}, {"type", TYPE_NAMES[type]}})
		return out, false
	}
	source := value(l, s, ins.operands[1], type) or_return
	if r, is_reg := source.value.(Reg); is_reg && f.registers[r].type != type {
		report(l, .E0501, {dest.span.start, source.span.end}, {{"op", op}, {"a", f.registers[dest.reg].name}, {"ta", TYPE_NAMES[type]}, {"b", f.registers[r].name}, {"tb", TYPE_NAMES[f.registers[r].type]}})
		return out, false
	}
	out.dests = slice.clone([]Dest{dest})
	out.sources = slice.clone([]Operand{source})
	return out, true
}

// neg d and not d: an integer register, and for neg a signed one
// (semantics.md INT-4).
@(private)
unary :: proc(l: ^Lowerer, f: ^Function, s: Scope, ins: syntax.Instruction, with: Instruction) -> (out: Instruction, ok: bool) {
	out = with
	op := ins.mnemonic.text
	operand_count(l, ins, 1) or_return
	dest := destination(l, s, op, ins.operands[0]) or_return
	type := f.registers[dest.reg].type
	if out.op == .Neg && !is_signed(type) || !is_integer(type) {
		report(l, .E0502, dest.span, {{"op", op}, {"type", TYPE_NAMES[type]}})
		return out, false
	}
	out.dests = slice.clone([]Dest{dest})
	return out, true
}

// shl, shr, sar, rol and ror d, c: an integer register shifted by a count of
// any integer type (semantics.md SH-1). A constant count, read in d's type,
// is below d's width (SH-3, E0528).
@(private)
shift :: proc(l: ^Lowerer, f: ^Function, s: Scope, ins: syntax.Instruction, with: Instruction) -> (out: Instruction, ok: bool) {
	out = with
	op := ins.mnemonic.text
	operand_count(l, ins, 2) or_return
	dest := destination(l, s, op, ins.operands[0]) or_return
	type := f.registers[dest.reg].type
	if !is_integer(type) {
		report(l, .E0502, dest.span, {{"op", op}, {"type", TYPE_NAMES[type]}})
		return out, false
	}
	count := value(l, s, ins.operands[1], type) or_return
	if r, is_reg := count.value.(Reg); is_reg {
		if t := f.registers[r].type; !is_integer(t) {
			report(l, .E0502, count.span, {{"op", op}, {"type", TYPE_NAMES[t]}})
			return out, false
		}
	} else {
		#no_type_assert c := count.value.(Immediate) // not a register, so an immediate (Value)
		if width := TYPE_BITS[type]; c.bits >= u64(width) {
			// The count as written, and the unsigned value SH-1 compares
			// when that is not how it was written (-1, a constant's name).
			text := l.source[count.span.start:count.span.end]
			if unsigned := fmt.aprint(c.bits); unsigned != text {
				text = fmt.aprintf("%s (%s as unsigned)", text, unsigned)
			}
			report(l, .E0528, count.span, {{"count", text}, {"width", fmt.aprint(width)}, {"type", TYPE_NAMES[type]}})
			return out, false
		}
	}
	out.dests = slice.clone([]Dest{dest})
	out.sources = slice.clone([]Operand{count})
	return out, true
}

// movzx, movsx, trunc and bitcast d, s (semantics.md EXT-1 to EXT-5): an
// immediate source takes d's type, as every immediate takes the type of the
// other operand.
@(private)
conversion :: proc(l: ^Lowerer, f: ^Function, s: Scope, ins: syntax.Instruction, with: Instruction) -> (out: Instruction, ok: bool) {
	out = with
	op := ins.mnemonic.text
	operand_count(l, ins, 2) or_return
	dest := destination(l, s, op, ins.operands[0]) or_return
	td := f.registers[dest.reg].type
	if out.op != .Bitcast && !is_integer(td) {
		report(l, .E0502, dest.span, {{"op", op}, {"type", TYPE_NAMES[td]}})
		return out, false
	}
	source := value(l, s, ins.operands[1], td) or_return
	ts := td
	if r, is_reg := source.value.(Reg); is_reg { ts = f.registers[r].type }
	name, text := f.registers[dest.reg].name, l.source[source.span.start:source.span.end]
	both := Span{dest.span.start, source.span.end}
	if out.op != .Bitcast {
		if !is_integer(ts) {
			report(l, .E0502, source.span, {{"op", op}, {"type", TYPE_NAMES[ts]}})
			return out, false
		}
		if out.op == .Trunc && TYPE_BITS[td] >= TYPE_BITS[ts] {
			report(l, .E0518, both, {{"dest", name}, {"src", text}})
			return out, false
		}
		if out.op != .Trunc && TYPE_BITS[td] <= TYPE_BITS[ts] {
			report(l, .E0517, both, {{"op", op}, {"dest", name}, {"src", text}})
			return out, false
		}
	} else {
		if TYPE_BITS[td] != TYPE_BITS[ts] {
			report(l, .E0519, both, {{"dest", name}, {"td", TYPE_NAMES[td]}, {"src", text}, {"ts", TYPE_NAMES[ts]}})
			return out, false
		}
		if !bitcast_pair(td, ts) {
			report(l, .E0502, both, {{"op", op}, {"type", fmt.aprintf("%s to %s", TYPE_NAMES[ts], TYPE_NAMES[td])}})
			return out, false
		}
	}
	out.dests = slice.clone([]Dest{dest})
	out.sources = slice.clone([]Operand{source})
	return out, true
}

// The pairs of one width bitcast takes (EXT-4): integers with each other,
// ptr with u64 and i64, f32 with u32 and f64 with u64, either way.
@(private)
bitcast_pair :: proc(a, b: Type) -> bool {
	if is_integer(a) && is_integer(b) { return true }
	PAIRS :: [?][2]Type{{.Ptr, .U64}, {.Ptr, .I64}, {.F32, .U32}, {.F64, .U64}}
	allowed := false
	for p in PAIRS {
		allowed ||= p == {a, b} || p == {b, a}
	}
	return allowed
}

// The two operands of jCC and setCC (semantics.md CMP-1, CMP-5): a register
// whose type the condition takes, and a register of its type, an immediate
// that fits it, or nil for a ptr.
@(private)
compare :: proc(l: ^Lowerer, f: ^Function, s: Scope, mnemonic: syntax.Name, c: Condition, a, b: syntax.Operand) -> (sources: []Operand, ok: bool) {
	first, type := compared(l, f, s, mnemonic, c, a) or_return
	second := value(l, s, b, type) or_return
	if r, is_reg := second.value.(Reg); is_reg && f.registers[r].type != type {
		a := l.source[first.span.start:first.span.end] // compared gives a register by its name
		report(l, .E0501, {first.span.start, second.span.end}, {{"op", mnemonic.text}, {"a", a}, {"ta", TYPE_NAMES[type]}, {"b", f.registers[r].name}, {"tb", TYPE_NAMES[f.registers[r].type]}})
		return
	}
	return slice.clone([]Operand{first, second}), true
}

// The first operand of a compare: a register (E0526) of an integer type or
// ptr whose signedness the condition carries (E0503, with the condition of
// the same meaning for the other signedness as a fix). A ptr compares
// unsigned.
@(private)
compared :: proc(l: ^Lowerer, f: ^Function, s: Scope, mnemonic: syntax.Name, c: Condition, a: syntax.Operand) -> (out: Operand, type: Type, ok: bool) {
	span := operand_span(a)
	if _, is_memory := a.(syntax.Memory); is_memory {
		later(l, "a memory operand", span)
		return
	}
	r: Reg
	found := false
	if e, is_expr := a.(syntax.Expr); is_expr {
		if name, plain := plain_name(e); plain {
			r, found = register_named(f.registers, name.text)
			if _, top := l.top[name.text]; !found && !top {
				unknown(s, name)
				return
			}
		}
	}
	if !found {
		report(l, .E0526, span, {{"op", mnemonic.text}})
		return
	}
	type = f.registers[r].type
	if !is_integer(type) && type != .Ptr {
		report(l, .E0502, span, {{"op", mnemonic.text}, {"type", TYPE_NAMES[type]}})
		return
	}
	signed := c >= .L
	if c > .Ne && signed != is_signed(type) {
		other := Condition(int(c) - 4) if signed else Condition(int(c) + 4)
		prefix := mnemonic.text[:len(mnemonic.text) - len(CONDITION_NAMES[c])]
		fix := maybe_replace(mnemonic.span, strings.concatenate({prefix, CONDITION_NAMES[other]}))
		report(l, .E0503, span, {{"cc", mnemonic.text}, {"kind", "signed" if signed else "unsigned"}, {"a", f.registers[r].name}, {"type", TYPE_NAMES[type]}}, fix)
		return
	}
	return {r, span}, type, true
}

// The label a jump names (semantics.md CF-8): one of its function's, else
// E0305. A name or any other operand where the label goes is E0604.
@(private)
label_operand :: proc(l: ^Lowerer, s: Scope, operand: syntax.Operand) -> (index: int, ok: bool) {
	span := operand_span(operand)
	what := "an immediate"
	switch o in operand {
	case syntax.Name:
		if at, found := label_named(s.function.labels, o.text); found { return at, true }
		unknown_label(s, o)
		return
	case syntax.Expr:
		if name, plain := plain_name(o); plain {
			if r, found := register_named(s.function.registers, name.text); found {
				what = TYPE_NAMES[s.function.registers[r].type]
			} else if top, declared := l.top[name.text]; declared {
				what = top.what
			} else {
				unknown(s, name)
				return
			}
		}
	case syntax.Memory:
		what = "a memory operand"
	case syntax.Address:
		what = "an address"
	case syntax.Nil:
		what = "a ptr"
	}
	report(l, .E0604, span, {{"name", l.source[span.start:span.end]}, {"type", what}, {"expected", "a label"}})
	return
}

// add, sub, mul and neg take one of .wrap and .trap (E0506), and nothing
// else (E0508).
@(private)
policy :: proc(l: ^Lowerer, ins: syntax.Instruction) -> Policy {
	for s, i in ins.suffixes {
		if s.text == "wrap" || s.text == "trap" {
			no_suffix(l, ins.suffixes[i + 1:])
			no_suffix(l, ins.suffixes[:i])
			return .Wrap if s.text == "wrap" else .Trap
		}
	}
	no_suffix(l, ins.suffixes)
	report(l, .E0506, ins.mnemonic.span, {{"op", ins.mnemonic.text}}, note = {ins.mnemonic.span, ".wrap keeps the result mod 2^N; .trap traps when it does not fit"})
	return .None
}

// Each of suffixes says nothing here: E0508, with the certain fix that
// deletes it and its dot.
@(private)
no_suffix :: proc(l: ^Lowerer, suffixes: []syntax.Name) {
	for s in suffixes {
		dot := Span{s.span.start - 1, s.span.end}
		report(l, .E0508, s.span, {{"suffix", strings.concatenate({".", s.text})}}, syntax.Fix{true, syntax.edits({{dot, ""}})})
	}
}

@(private)
operand_count :: proc(l: ^Lowerer, ins: syntax.Instruction, expected: int) -> bool {
	if len(ins.operands) == expected { return true }
	report(l, .E0511, ins.span, {{"op", ins.mnemonic.text}, {"expected", fmt.aprint(expected)}, {"found", fmt.aprint(len(ins.operands))}})
	return false
}

// The register an operation writes (E0505 for anything else).
@(private)
destination :: proc(l: ^Lowerer, s: Scope, op: string, operand: syntax.Operand) -> (out: Dest, ok: bool) {
	span := operand_span(operand)
	if e, is_expr := operand.(syntax.Expr); is_expr {
		if name, plain := plain_name(e); plain {
			return register_operand(l, s, op, name)
		}
	}
	report(l, .E0505, span, {{"op", op}})
	return
}

// A name written as a destination: a register, else E0505 or E0301.
@(private)
register_operand :: proc(l: ^Lowerer, s: Scope, op: string, name: syntax.Name) -> (out: Dest, ok: bool) {
	if r, found := register_named(s.function.registers, name.text); found {
		return {r, name.span}, true
	}
	if _, top := l.top[name.text]; top {
		report(l, .E0505, name.span, {{"op", op}})
	} else {
		unknown(s, name)
	}
	return
}

// An operand that is read, in the type of its place: a register of any type
// (the caller holds it to its type), or an immediate.
@(private)
value :: proc(l: ^Lowerer, s: Scope, operand: syntax.Operand, type: Type) -> (out: Operand, ok: bool) {
	span := operand_span(operand)
	switch o in operand {
	case syntax.Expr:
		if name, plain := plain_name(o); plain {
			if r, found := register_named(s.function.registers, name.text); found { return {r, name.span}, true }
		}
		if !is_integer(type) && type != .Ptr {
			later(l, fmt.aprintf("an immediate of type %s", TYPE_NAMES[type]), span)
			return
		}
		v, pattern := expression(l, s, o, type) or_return
		bits, fits := fit(v, type, pattern)
		if !fits {
			report(l, .E0504, span, {{"value", exact_text(v)}, {"type", TYPE_NAMES[type]}})
			return
		}
		return {Immediate{bits}, span}, true
	case syntax.Nil:
		if type == .Ptr { return {Immediate{0}, span}, true }
		report(l, .E0605, span, {{"kind", "nil"}, {"type", TYPE_NAMES[type]}})
	case syntax.Memory:
		later(l, "a memory operand", span)
	case syntax.Address:
		later(l, "an address", span)
	case syntax.Name:
		report(l, .E0604, span, {{"name", o.text}, {"type", "a label"}, {"expected", TYPE_NAMES[type]}})
	}
	return
}

@(private)
call :: proc(l: ^Lowerer, f: ^Function, s: Scope, c: syntax.Call) -> (out: Instruction, ok: bool) {
	out = {op = .Call, span = c.span}
	if second, through := c.callee.second.?; through {
		later(l, "a call through a module or an import", {c.callee.first.span.start, second.span.end})
		return
	}
	callee_name := c.callee.first
	callee: ^Function
	if r, found := register_named(f.registers, callee_name.text); found {
		report(l, .E0604, callee_name.span, {{"name", callee_name.text}, {"type", TYPE_NAMES[f.registers[r].type]}, {"expected", "a function"}})
		return
	} else if top, declared := l.top[callee_name.text]; !declared {
		unknown(s, callee_name)
		return
	} else if top.kind != .Function {
		report(l, .E0604, callee_name.span, {{"name", callee_name.text}, {"type", top.what}, {"expected", "a function"}})
		return
	} else {
		out.callee = top.index
		callee = &l.functions[top.index]
	}
	params, results := param_regs(callee^), result_regs(callee^)
	ok = true
	if len(c.args) != len(params) {
		report(l, .E0702, c.span, {{"fn", callee.name}, {"expected", fmt.aprint(len(params))}, {"found", fmt.aprint(len(c.args))}})
		ok = false
	} else {
		args := make([]Operand, len(params))
		for a, i in c.args {
			arg, lowered := value(l, s, a, params[i].type)
			if r, is_reg := arg.value.(Reg); lowered && is_reg && f.registers[r].type != params[i].type {
				report(l, .E0703, arg.span, {{"index", fmt.aprint(i + 1)}, {"fn", callee.name}, {"type", TYPE_NAMES[f.registers[r].type]}, {"param", params[i].name}, {"ptype", TYPE_NAMES[params[i].type]}})
				lowered = false
			}
			args[i] = arg
			ok &&= lowered
		}
		out.sources = args
	}
	if len(c.dests) != len(results) {
		report(l, .E0704, c.span, {{"fn", callee.name}, {"expected", fmt.aprint(len(results))}, {"found", fmt.aprint(len(c.dests))}})
		return out, false
	}
	dests := make([]Dest, len(results))
	for name, i in c.dests {
		dest, lowered := register_operand(l, s, "call", name)
		if lowered && f.registers[dest.reg].type != results[i].type {
			report(l, .E0705, name.span, {{"index", fmt.aprint(i + 1)}, {"fn", callee.name}, {"type", TYPE_NAMES[results[i].type]}, {"dest", name.text}, {"dtype", TYPE_NAMES[f.registers[dest.reg].type]}})
			lowered = false
		}
		dests[i] = dest
		ok &&= lowered
	}
	out.dests = dests
	return
}

// A constant's value, worked out once (E0601). It is failed while it is
// worked out, so a cycle (E0603, found in named) fails each of its constants.
@(private)
constant_value :: proc(l: ^Lowerer, c: ^Constant_State) -> (value: ^big.Int, ok: bool) {
	if c.state != .Waiting { return c.value, c.state == .Done }
	c.state = .Failed
	append(&l.working, c.name.text)
	defer pop(&l.working)
	unknown := make([dynamic]Unknown)
	s := Scope{decl = c.name.text, unknown = &unknown}
	k := c.decl
	if !is_integer(c.type) {
		later(l, fmt.aprintf("a constant of type %s", k.type.text), k.type.span)
		return
	}
	v, pattern, computed := expression(l, s, k.value, c.type)
	report_unknown(l, s)
	if !computed { return }
	bits, fits := fit(v, c.type, pattern)
	if !fits {
		report(l, .E0601, k.value.span, {{"name", c.name.text}, {"value", exact_text(v)}, {"type", k.type.text}})
		return
	}
	c.state, c.bits = .Done, bits
	c.value = read_as(bits, c.type)
	return c.value, true
}

// The exact value of a constant expression in type, and whether it is a lone
// hexadecimal or binary literal, which a signed type reads as its bit
// pattern (semantics.md VAL-4).
@(private)
expression :: proc(l: ^Lowerer, s: Scope, e: syntax.Expr, type: Type) -> (v: ^big.Int, pattern: bool, ok: bool) {
	ok = true
	for t in e.terms {
		product: ^big.Int
		for f in t.factors {
			fv, fok := factor(l, s, f, type)
			ok &&= fok
			if !ok { continue }
			product = fv if product == nil else exact_mul(product, fv)
		}
		if !ok { continue }
		switch {
		case v == nil:
			v = product
		case t.minus:
			v = exact_sub(v, product)
		case:
			v = exact_add(v, product)
		}
	}
	if !ok { return }
	only := e.terms[0].factors[0]
	written_as_bits := strings.has_prefix(only.text, "0x") || strings.has_prefix(only.text, "0b")
	pattern = len(e.terms) == 1 && len(e.terms[0].factors) == 1 && only.kind == .Int && !only.negative && written_as_bits
	return v, pattern, true
}

@(private)
factor :: proc(l: ^Lowerer, s: Scope, f: syntax.Factor, type: Type) -> (v: ^big.Int, ok: bool) {
	switch f.kind {
	case .Int:
		if type == .Ptr {
			report(l, .E0605, f.span, {{"kind", "integer"}, {"type", "ptr"}})
			return
		}
		v = literal(f.text)
	case .Float:
		report(l, .E0605, f.span, {{"kind", "float"}, {"type", TYPE_NAMES[type]}})
		return
	case .Name:
		v = named(l, s, f, type) or_return
	case .Len, .Size_Of, .Align_Of:
		later(l, strings.to_lower(fmt.aprint(f.kind)), f.span)
		return
	case .Group:
		v, _ = expression(l, s, f.group^, type) or_return
	}
	if f.negative { v = exact_neg(v) }
	return v, true
}

// The value of a constant named in an expression of type.
@(private)
named :: proc(l: ^Lowerer, s: Scope, f: syntax.Factor, type: Type) -> (v: ^big.Int, ok: bool) {
	name := f.name.first
	if field, dotted := f.name.second.?; dotted {
		later(l, "a layout field", {name.span.start, field.span.end})
		return
	}
	not_constant := false
	if s.function != nil {
		_, not_constant = register_named(s.function.registers, name.text)
	}
	top, declared := l.top[name.text]
	if not_constant || declared && top.kind != .Constant {
		report(l, .E0602, name.span, {{"name", name.text}})
		return
	}
	if !declared {
		unknown(s, name)
		return
	}
	if from, cycle := slice.linear_search(l.working[:], name.text); cycle {
		path := strings.join(l.working[from:], " -> ")
		report(l, .E0603, name.span, {{"cycle", strings.concatenate({path, " -> ", name.text})}})
		return
	}
	c := &l.constants[top.index]
	if c.type != type {
		report(l, .E0604, name.span, {{"name", name.text}, {"type", TYPE_NAMES[c.type]}, {"expected", TYPE_NAMES[type]}})
		return
	}
	return constant_value(l, c)
}

// An integer literal as the lexer took it: decimal, 0x or 0b.
@(private)
literal :: proc(text: string) -> ^big.Int {
	if strings.has_prefix(text, "0x") { return exact_parse(text[2:], 16) }
	if strings.has_prefix(text, "0b") { return exact_parse(text[2:], 2) }
	return exact_parse(text, 10)
}

// The bits of v in type, when it fits: unsigned from 0 to 2^N-1, signed from
// MIN to MAX, or, for a bit pattern, from 0 to 2^N-1.
@(private)
fit :: proc(v: ^big.Int, type: Type, pattern: bool) -> (bits: u64, ok: bool) {
	n := TYPE_BITS[type]
	top := exact_from(u128(1) << n) // 2^N
	low := exact_from(0)
	high := top
	if is_signed(type) && !pattern {
		half := exact_from(u128(1) << (n - 1))
		low, high = exact_neg(half), half
	}
	if exact_less(v, low) || !exact_less(v, high) { return }
	// A negative value's bits are its value plus 2^N.
	if exact_less(v, exact_from(0)) { return exact_bits(exact_add(v, top)), true }
	return exact_bits(v), true
}

// bits read in type: two's complement for a signed type.
@(private)
read_as :: proc(bits: u64, type: Type) -> ^big.Int {
	n := TYPE_BITS[type]
	if is_signed(type) && bits >> (n - 1) & 1 == 1 {
		return exact_sub(exact_from(bits), exact_from(u128(1) << n))
	}
	return exact_from(bits)
}

// A plain name, alone in its expression: a register, or a constant.
@(private)
plain_name :: proc(e: syntax.Expr) -> (name: syntax.Name, ok: bool) {
	if len(e.terms) != 1 || len(e.terms[0].factors) != 1 { return }
	f := e.terms[0].factors[0]
	_, dotted := f.name.second.?
	if f.kind != .Name || f.negative || dotted { return }
	return f.name.first, true
}

register_named :: proc(registers: []Register, name: string) -> (r: Reg, found: bool) {
	for reg, i in registers {
		if reg.name == name { return Reg(i), true }
	}
	return
}

@(private)
operand_span :: proc(operand: syntax.Operand) -> (span: Span) {
	switch o in operand {
	case syntax.Expr:
		span = o.span
	case syntax.Memory:
		span = o.span
	case syntax.Address:
		span = o.span
	case syntax.Nil:
		span = o.span
	case syntax.Name:
		span = o.span
	}
	return
}

// The type of a name the parser took as a type (language.md, reg_type).
@(private)
type_named :: proc(text: string) -> (type: Type) {
	for name, t in TYPE_NAMES {
		if name == text { type = t }
	}
	return
}

@(private)
unknown :: proc(s: Scope, name: syntax.Name) {
	for &u in s.unknown {
		if u.name.text == name.text {
			append(&u.again, name.span)
			return
		}
	}
	append(s.unknown, Unknown{name = name})
}

@(private)
unknown_label :: proc(s: Scope, label: syntax.Name) {
	unknown(Scope{unknown = s.labels}, label)
}

// E0301 at the first use of each unknown name of the declaration, and E0305
// of each unknown label, the later uses counted in a note, with the one name
// in scope, or label of the function, one edit away as a fix.
@(private)
report_unknown :: proc(l: ^Lowerer, s: Scope) {
	in_scope := make([dynamic]string)
	for name in l.top {
		append(&in_scope, name)
	}
	labels := make([dynamic]string)
	if s.function != nil {
		for r in s.function.registers {
			append(&in_scope, r.name)
		}
		for label in s.function.labels {
			append(&labels, label.name)
		}
		report_unknowns(l, s.decl, .E0305, "label", s.labels^, labels[:])
	}
	report_unknowns(l, s.decl, .E0301, "name", s.unknown^, in_scope[:])
}

@(private)
report_unknowns :: proc(l: ^Lowerer, decl: string, code: syntax.Code, arg: string, unknown: [dynamic]Unknown, in_scope: []string) {
	for u in unknown {
		fix: Maybe(syntax.Fix)
		if near, found := one_edit_away(u.name.text, in_scope); found {
			fix = maybe_replace(u.name.span, near)
		}
		d := syntax.diagnostic(code, u.name.span, {{arg, u.name.text}})
		d.fix = fix
		if len(u.again) > 0 {
			times := "time" if len(u.again) == 1 else "times"
			d.notes = slice.clone([]syntax.Note{{u.again[0], fmt.aprintf("used %d more %s in %s", len(u.again), times, decl)}})
		}
		append(&l.diagnostics, d)
	}
}

// The one candidate one edit away from name, an edit being one byte put in,
// taken out or changed, or two neighbours swapped.
one_edit_away :: proc(name: string, candidates: []string) -> (near: string, found: bool) {
	for c in candidates {
		if !one_edit(name, c) { continue }
		if found { return "", false }
		near, found = c, true
	}
	return
}

@(private)
one_edit :: proc(a, b: string) -> bool {
	if len(a) == len(b) {
		differ := 0
		first := -1
		for i in 0 ..< len(a) {
			if a[i] != b[i] {
				differ += 1
				if first < 0 { first = i }
			}
		}
		if differ == 1 { return true }
		// Two that differ are next to each other and swapped only when
		// each is the other's: then nothing else differs.
		return differ == 2 && a[first] == b[first + 1] && a[first + 1] == b[first]
	}
	short, long := a, b
	if len(a) > len(b) { short, long = b, a }
	if len(long) - len(short) != 1 { return false }
	i := 0
	for i < len(short) && short[i] == long[i] { i += 1 }
	return short[i:] == long[i + 1:]
}

@(private)
maybe_replace :: proc(span: Span, text: string) -> syntax.Fix {
	return {false, syntax.edits({{span, text}})}
}

// A declaration with a resolve error is not checked (docs/diagnostics.md,
// Order): resolve and check run together, line by line, so the check codes
// of such a declaration are taken back here. Its function stays rejected.
@(private)
hold_back :: proc(l: ^Lowerer, decls: []syntax.Decl) {
	resolved := make([]bool, len(decls))
	for d in l.diagnostics {
		if syntax.CATALOGUE[d.code].stage != .Resolve { continue }
		for decl, i in decls {
			resolved[i] ||= within(d.span, decl.span)
		}
	}
	kept := 0
	next: for d in l.diagnostics {
		if syntax.CATALOGUE[d.code].stage == .Check {
			for decl, i in decls {
				if resolved[i] && within(d.span, decl.span) { continue next }
			}
		}
		l.diagnostics[kept] = d
		kept += 1
	}
	resize(&l.diagnostics, kept)
}

@(private)
within :: proc(inner, outer: Span) -> bool {
	return inner.start >= outer.start && inner.end <= outer.end
}

// E0905: what the tree holds past the IR's slice (ir.odin).
@(private)
later :: proc(l: ^Lowerer, construct: string, span: Span) {
	report(l, .E0905, span, {{"construct", construct}})
}

@(private)
report :: proc(l: ^Lowerer, code: syntax.Code, span: Span, args: []syntax.Arg, fix: Maybe(syntax.Fix) = nil, note: Maybe(syntax.Note) = nil) {
	d := syntax.diagnostic(code, span, args)
	d.fix = fix
	if n, noted := note.?; noted { d.notes = slice.clone([]syntax.Note{n}) }
	append(&l.diagnostics, d)
}
