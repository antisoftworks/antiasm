// What a caller needs to know of one declaration: its contract, not its body
// (docs/PLAN.md, Shape).
package engine

import "core:fmt"
import "core:strings"

import "../ir"
import "../syntax"

// A register of a signature.
Value :: struct {
	name, type: string,
}

// What a caller sees of a function's reads or writes (semantics.md EFF-2).
Reach :: struct {
	declared: bool, // written in the source; otherwise worked out
	any:      bool,
	params:   []string, // the ptr parameters it reaches through
	local:    bool, // and through registers no caller can name
}

Symbol :: struct {
	id:              string, // module.name
	name:            string,
	span:            syntax.Span, // the name where it is declared
	constant:        bool,
	type, value:     string, // a constant's
	convention:      string,
	params, results: []Value,
	entry:           bool,
	export:          Maybe(string),
	fp:              string,
	reads, writes:   Reach,
	defined:         bool,
	instructions:    int,
	calls:           []string, // each function it calls, once
}

CONVENTIONS := [ir.Convention]string {
	.C          = "c",
	.Win64      = "win64",
	.Vectorcall = "vectorcall",
}

FP := [ir.Fp]string {
	.Strict      = "strict",
	.Reassociate = "reassociate",
}

// The function or constant of a checked module that name says, either as
// declared or as module.name.
query :: proc(m: ir.Module, name: string, allocator := context.allocator) -> (symbol: Symbol, found: bool) {
	context.allocator = allocator
	short := name
	if len(name) > len(m.name) && strings.has_prefix(name, m.name) && name[len(m.name)] == '.' { short = name[len(m.name) + 1:] }
	for c in m.constants {
		if c.name != short { continue }
		symbol = {id = fmt.aprintf("%s.%s", m.name, c.name), name = c.name, span = c.span, constant = true, type = ir.TYPE_NAMES[c.type], value = number(c.type, c.bits)}
		return symbol, true
	}
	for f, i in m.functions {
		if f.name != short { continue }
		symbol = {
			id         = fmt.aprintf("%s.%s", m.name, f.name),
			name       = f.name,
			span       = f.span,
			convention = CONVENTIONS[f.convention],
			params     = values(ir.param_regs(f)),
			results    = values(ir.result_regs(f)),
			entry      = f.entry,
			export     = f.export,
			fp         = FP[f.fp],
			reads      = reach(m, i, .Reads),
			writes     = reach(m, i, .Writes),
			defined    = f.defined,
		}
		symbol.instructions = len(f.body)
		symbol.calls = calls(m, f)
		return symbol, true
	}
	return
}

// The names the module declares, for the answer to one it does not.
names :: proc(m: ir.Module, allocator := context.allocator) -> string {
	all := make([dynamic]string, allocator)
	for c in m.constants { append(&all, c.name) }
	for f in m.functions { append(&all, f.name) }
	return strings.join(all[:], ", ", allocator)
}

// A constant's value as its type reads it.
@(private = "file")
number :: proc(type: ir.Type, bits: u64) -> string {
	if !ir.is_signed(type) { return fmt.aprintf("%d", bits) }
	shift := 64 - ir.INTEGER_BITS[type]
	return fmt.aprintf("%d", i64(bits << shift) >> shift)
}

@(private = "file")
values :: proc(registers: []ir.Register) -> []Value {
	out := make([]Value, len(registers))
	for r, i in registers { out[i] = {r.name, ir.TYPE_NAMES[r.type]} }
	return out
}

@(private = "file")
reach :: proc(m: ir.Module, index: int, direction: ir.Direction) -> (out: Reach) {
	f := m.functions[index]
	seen := ir.effects(m, direction)[index]
	e := f.reads if direction == .Reads else f.writes
	params := make([dynamic]string)
	for through, k in seen.params {
		if through { append(&params, f.registers[k].name) }
	}
	return {e.declared, seen.any, params[:], seen.local}
}

@(private = "file")
calls :: proc(m: ir.Module, f: ir.Function) -> []string {
	out := make([dynamic]string)
	seen := make([]bool, len(m.functions))
	for ins in f.body {
		if ins.op != .Call || seen[ins.callee] { continue }
		seen[ins.callee] = true
		append(&out, m.functions[ins.callee].name)
	}
	return out[:]
}
