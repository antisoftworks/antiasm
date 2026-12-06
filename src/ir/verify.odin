// The verify stage of docs/diagnostics.md: facts about paths. Every register
// is written before it is read (E0524), every result is written on every
// path to ret (E0701), no body reaches its end without ret (E0707), and the
// memory a body reaches through its calls lies in its #reads and #writes
// (E0708, E0709). v0's bodies are straight lines (ir.odin), so the one path
// of a body runs from its entry to its first ret.
package ir

import "core:fmt"
import "core:slice"

import "../syntax"

// The diagnostics of verify for every function that lower did not reject.
verify :: proc(m: Module, allocator := context.allocator) -> []syntax.Diagnostic {
	context.allocator = allocator
	diagnostics := make([dynamic]syntax.Diagnostic)
	reads, writes := effects(m, .Reads), effects(m, .Writes)
	for f in m.functions {
		if f.rejected || !f.defined { continue }
		path(&diagnostics, f)
		contract(&diagnostics, m, f, f.reads, reads, .E0708)
		contract(&diagnostics, m, f, f.writes, writes, .E0709)
	}
	return diagnostics[:]
}

@(private = "file")
path :: proc(diagnostics: ^[dynamic]syntax.Diagnostic, f: Function) {
	written := make([]bool, len(f.registers))
	reported := make([]bool, len(f.registers))
	for i in 0 ..< f.params {
		written[i] = true
	}
	start := syntax.Note{f.span, "the path starts here"}
	read :: proc(diagnostics: ^[dynamic]syntax.Diagnostic, f: Function, written, reported: []bool, start: syntax.Note, r: Reg, span: Span) {
		if written[r] || reported[r] { return }
		reported[r] = true
		d := syntax.diagnostic(.E0524, span, {{"name", f.registers[r].name}})
		d.notes = slice.clone([]syntax.Note{start})
		append(diagnostics, d)
	}
	for ins in f.body {
		if ins.op == .Add || ins.op == .Sub { read(diagnostics, f, written, reported, start, ins.dests[0].reg, ins.dests[0].span) }
		for o in ins.sources {
			if r, is_reg := o.value.(Reg); is_reg { read(diagnostics, f, written, reported, start, r, o.span) }
		}
		for d in ins.dests {
			written[d.reg] = true
		}
		if ins.op != .Ret { continue }
		for i in f.params ..< f.params + f.results {
			if written[i] { continue }
			d := syntax.diagnostic(.E0701, f.registers[i].span, {{"name", f.registers[i].name}})
			d.notes = slice.clone([]syntax.Note{{ins.span, "ret is here"}})
			append(diagnostics, d)
		}
		return
	}
	append(diagnostics, syntax.diagnostic(.E0707, f.end, {{"fn", f.name}}))
}

@(private = "file")
Direction :: enum u8 {
	Reads,
	Writes,
}

// What a caller sees of a function's reads or writes: anything, or the
// memory reached through some of its parameters and, when local, through a
// local register of its own or of a function it calls, which no caller can
// name. A function lower rejected with no contract is not known, and calls to
// it are not checked.
@(private = "file")
Reach :: struct {
	known:  bool,
	any:    bool,
	local:  bool,
	params: []bool,
}

// Each function's reach in one direction: its contract when it has one, any
// for --- with none (semantics.md EFF-2), and for a body with none what its
// calls reach, worked out until nothing changes.
@(private = "file")
effects :: proc(m: Module, direction: Direction) -> []Reach {
	reach := make([]Reach, len(m.functions))
	for f, i in m.functions {
		e := f.reads if direction == .Reads else f.writes
		reach[i] = {known = e.declared || !f.rejected, any = e.any || !e.declared && !f.defined, params = make([]bool, f.params)}
		for r in e.regions {
			reach[i].params[r.param] = true
		}
	}
	for changed := true; changed; {
		changed = false
		for f, i in m.functions {
			e := f.reads if direction == .Reads else f.writes
			if e.declared || !f.defined || !reach[i].known { continue }
			for ins in f.body {
				if ins.op != .Call { continue }
				callee := reach[ins.callee]
				if !callee.known {
					reach[i].known, changed = false, true
					break
				}
				changed ||= take(&reach[i], f, callee, ins.sources)
			}
		}
	}
	return reach
}

// Adds to r what a call with args reaches of callee, in the caller's terms:
// anything when the callee reaches anything, through a parameter of the
// caller, or local when the callee reaches through a register the caller's
// callers cannot name (a local of the callee's, or one of the caller's).
@(private = "file")
take :: proc(r: ^Reach, f: Function, callee: Reach, args: []Operand) -> (changed: bool) {
	if r.any { return }
	if callee.any {
		r.any = true
		return true
	}
	local := callee.local
	for through, k in callee.params {
		reg, is_reg := args[k].value.(Reg)
		if !through || !is_reg { continue }
		if int(reg) >= f.params {
			local = true
			continue
		}
		changed ||= !r.params[reg]
		r.params[reg] = true
	}
	changed ||= local && !r.local
	r.local ||= local
	return
}

// The calls of f against its declared effect e: E0708 or E0709 for each
// region a call reaches that is shown to lie outside e. The verifier proves
// what it can and the interpreter checks the rest (semantics.md EFF-3): a
// region through a local register is outside only a contract of none.
@(private = "file")
contract :: proc(diagnostics: ^[dynamic]syntax.Diagnostic, m: Module, f: Function, e: Effect, reach: []Reach, code: syntax.Code) {
	if !e.declared || e.any { return }
	attribute := "#reads is here" if code == .E0708 else "#writes is here"
	outside :: proc(diagnostics: ^[dynamic]syntax.Diagnostic, f: Function, e: Effect, code: syntax.Code, attribute: string, ins: Instruction, region: string) {
		d := syntax.diagnostic(code, ins.span, {{"fn", f.name}, {"region", region}})
		d.notes = slice.clone([]syntax.Note{{e.span, attribute}})
		append(diagnostics, d)
	}
	for ins in f.body {
		if ins.op != .Call || !reach[ins.callee].known { continue }
		callee := reach[ins.callee]
		if callee.any {
			outside(diagnostics, f, e, code, attribute, ins, "any")
			continue
		}
		if callee.local && len(e.regions) == 0 {
			outside(diagnostics, f, e, code, attribute, ins, fmt.aprintf("memory %s reaches through a local", m.functions[ins.callee].name))
		}
		for through, k in callee.params {
			reg, is_reg := ins.sources[k].value.(Reg)
			if !through || !is_reg { continue }
			listed := false
			for r in e.regions {
				listed ||= r.param == reg
			}
			if listed || int(reg) >= f.params && len(e.regions) > 0 { continue }
			outside(diagnostics, f, e, code, attribute, ins, f.registers[reg].name)
		}
	}
}
