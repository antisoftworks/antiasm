// The verify stage of docs/diagnostics.md: facts about the paths of a body's
// graph (cfg.odin) from its first line. No path reaches the closing }
// (E0707). Every register is written before it is read (E0524), and every
// result before ret (E0701), on every path: where paths join, a register
// counts as written only when each path that arrives wrote it (semantics.md
// CF-4, VAL-5). The memory a body reaches through its calls lies in its
// #reads and #writes (E0708, E0709). Lines no path reaches are left out of
// all of these (CF-6). L1 has no operation that moves the stack: the frame
// is the tool's (docs/language.md), so the stack is the same on every path
// into a join and at every ret by construction, and the one way a path can
// leave it unbalanced is to run off the end of the body without ret, which
// is E0707.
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
		g := cfg(f)
		path(&diagnostics, f, g)
		contract(&diagnostics, m, f, g, f.reads, reads, .E0708)
		contract(&diagnostics, m, f, g, f.writes, writes, .E0709)
	}
	return diagnostics[:]
}

@(private = "file")
path :: proc(diagnostics: ^[dynamic]syntax.Diagnostic, f: Function, g: Cfg) {
	if g.exits { append(diagnostics, syntax.diagnostic(.E0707, f.end, {{"fn", f.name}})) }
	written := written_into(f, g)
	Pass :: struct {
		diagnostics: ^[dynamic]syntax.Diagnostic,
		state:       Reg_Set,
		reported:    []bool,
		note:        syntax.Note,
	}
	p := Pass{diagnostics = diagnostics, reported = make([]bool, len(f.registers)), note = {f.span, "the path starts here"}}
	missing := make([]bool, len(f.registers))
	for b, i in g.blocks {
		if !b.reachable { continue }
		p.state = written[i]
		for ins in f.body[b.start:b.end] {
			if ins.op == .Ret {
				for r in f.params ..< f.params + f.results {
					if reg_in(p.state, Reg(r)) || missing[r] { continue }
					missing[r] = true
					d := syntax.diagnostic(.E0701, f.registers[r].span, {{"name", f.registers[r].name}})
					d.notes = slice.clone([]syntax.Note{{ins.span, "ret is here"}})
					append(diagnostics, d)
				}
				continue
			}
			read :: proc(f: Function, p: ^Pass, r: Reg, span: Span) {
				if reg_in(p.state, r) || p.reported[r] { return }
				p.reported[r] = true
				d := syntax.diagnostic(.E0524, span, {{"name", f.registers[r].name}})
				d.notes = slice.clone([]syntax.Note{p.note})
				append(p.diagnostics, d)
			}
			if ins.op in READS_DEST { read(f, &p, ins.dests[0].reg, ins.dests[0].span) }
			for o in ins.sources {
				if r, is_reg := o.value.(Reg); is_reg { read(f, &p, r, o.span) }
			}
			for d in ins.dests {
				reg_add(p.state, d.reg)
			}
		}
	}
}

// The registers written on every path into each block: at the entry the
// parameters, and elsewhere what every reachable predecessor had written at
// its end, worked out in reverse postorder until nothing changes. A block not
// yet reached in the working counts as having written every register, so it
// holds nothing back from a join.
@(private = "file")
written_into :: proc(f: Function, g: Cfg) -> []Reg_Set {
	registers := len(f.registers)
	into := make([]Reg_Set, len(g.blocks))
	out := make([]Reg_Set, len(g.blocks))
	for i in 0 ..< len(g.blocks) {
		into[i], out[i] = reg_set(registers), reg_set(registers)
		slice.fill(out[i], ~u64(0))
	}
	for r in 0 ..< f.params {
		reg_add(into[0], Reg(r))
	}
	for changed := true; changed; {
		changed = false
		for b in g.order {
			if b != 0 {
				slice.fill(into[b], ~u64(0))
				for p in g.blocks[b].preds {
					for &w, k in into[b] {
						w &= out[p][k]
					}
				}
			}
			next := slice.clone(into[b], context.temp_allocator)
			for ins in f.body[g.blocks[b].start:g.blocks[b].end] {
				for d in ins.dests {
					reg_add(next, d.reg)
				}
			}
			changed ||= !slice.equal(next, out[b])
			copy(out[b], next)
		}
	}
	return into
}

Direction :: enum u8 {
	Reads,
	Writes,
}

// What a caller sees of a function's reads or writes: anything, or the
// memory reached through some of its parameters and, when local, through a
// local register of its own or of a function it calls, which no caller can
// name. A function lower rejected with no contract is not known, and calls to
// it are not checked.
Reach :: struct {
	known:  bool,
	any:    bool,
	local:  bool,
	params: []bool,
}

// Each function's reach in one direction: its contract when it has one, any
// for --- with none (semantics.md EFF-2), and for a body with none what its
// calls reach, worked out until nothing changes. A call no path reaches
// reaches nothing (semantics.md CF-6).
effects :: proc(m: Module, direction: Direction) -> []Reach {
	reach := make([]Reach, len(m.functions))
	graphs := make([]Cfg, len(m.functions), context.temp_allocator)
	for f, i in m.functions {
		graphs[i] = cfg(f, context.temp_allocator)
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
			for ins, k in f.body {
				if ins.op != .Call || !reached(graphs[i], k) { continue }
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
contract :: proc(diagnostics: ^[dynamic]syntax.Diagnostic, m: Module, f: Function, g: Cfg, e: Effect, reach: []Reach, code: syntax.Code) {
	if !e.declared || e.any { return }
	attribute := "#reads is here" if code == .E0708 else "#writes is here"
	outside :: proc(diagnostics: ^[dynamic]syntax.Diagnostic, f: Function, e: Effect, code: syntax.Code, attribute: string, ins: Instruction, region: string) {
		d := syntax.diagnostic(code, ins.span, {{"fn", f.name}, {"region", region}})
		d.notes = slice.clone([]syntax.Note{{e.span, attribute}})
		append(diagnostics, d)
	}
	for ins, i in f.body {
		if ins.op != .Call || !reached(g, i) || !reach[ins.callee].known { continue }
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
