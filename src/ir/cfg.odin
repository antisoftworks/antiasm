// The control-flow graph of a body (semantics.md CF-1 to CF-8): its basic
// blocks, the edges between them, which blocks a path from the first line
// reaches, their dominators, and the registers live into and out of each.
// verify proves its path rules on it, and the lowerings, the allocator and
// explain read it.
package ir

// A block is a run of instructions that only its first one is jumped to and
// only its last one jumps from: [start, end) of the body.
Block :: struct {
	start, end: int,
	succs:      []int, // the blocks a path goes on to, the jump's target last
	preds:      []int, // in the order of the blocks
	exits:      bool, // a path goes on past it to the closing } (CF-3)
	reachable:  bool, // a path from the first line comes here (CF-6)
	idom:       int, // the immediate dominator; the entry is its own, and an unreachable block has -1
	live_in:    Reg_Set, // the registers read on some path from here before they are written
	live_out:   Reg_Set,
}

Cfg :: struct {
	blocks:   []Block, // in the order of the body; the entry is block 0
	block_of: []int, // the block of each instruction
	order:    []int, // the reachable blocks in reverse postorder from the entry
	exits:    bool, // a path from the first line reaches the closing }
}

// The graph of f's body. An empty body has no block, and its one path runs
// to the closing }.
cfg :: proc(f: Function, allocator := context.allocator) -> (g: Cfg) {
	context.allocator = allocator
	n := len(f.body)
	g.block_of = make([]int, n)
	if n == 0 {
		g.exits = true
		return
	}
	// A block starts at the first line, at every line a label names, and
	// after every jump, ret and trap.
	leader := make([]bool, n, context.temp_allocator)
	leader[0] = true
	for label in f.labels {
		if label.at < n { leader[label.at] = true }
	}
	for ins, i in f.body {
		if i + 1 < n && (ins.op in ENDS_PATH || ins.op == .Jump) { leader[i + 1] = true }
	}
	blocks := make([dynamic]Block)
	for i in 0 ..< n {
		if leader[i] { append(&blocks, Block{start = i, idom = -1}) }
		blocks[len(blocks) - 1].end = i + 1
		g.block_of[i] = len(blocks) - 1
	}
	g.blocks = blocks[:]

	preds := make([][dynamic]int, len(g.blocks), context.temp_allocator)
	for &b, i in g.blocks {
		last := f.body[b.end - 1]
		succs := make([dynamic]int)
		edge :: proc(g: Cfg, b: ^Block, succs: ^[dynamic]int, at: int) {
			if at == len(g.block_of) {
				b.exits = true
				return
			}
			to := g.block_of[at]
			for s in succs {
				if s == to { return }
			}
			append(succs, to)
		}
		if last.op not_in ENDS_PATH { edge(g, &b, &succs, b.end) }
		if last.op == .Jmp || last.op == .Jump { edge(g, &b, &succs, f.labels[last.label].at) }
		b.succs = succs[:]
		for s in b.succs {
			append(&preds[s], i)
		}
	}
	for &b, i in g.blocks {
		b.preds = preds[i][:]
	}

	// Reverse postorder of the blocks the entry reaches, by an explicit
	// stack: a body may hold more blocks than the thread's stack has frames.
	order := make([dynamic]int)
	Visit :: struct {
		block, next: int,
	}
	stack := make([dynamic]Visit, context.temp_allocator)
	g.blocks[0].reachable = true
	append(&stack, Visit{0, 0})
	for len(stack) > 0 {
		top := &stack[len(stack) - 1]
		b := g.blocks[top.block]
		if top.next == len(b.succs) {
			append(&order, top.block)
			pop(&stack)
			continue
		}
		s := b.succs[top.next]
		top.next += 1
		if g.blocks[s].reachable { continue }
		g.blocks[s].reachable = true
		append(&stack, Visit{s, 0})
	}
	for i in 0 ..< len(order) / 2 {
		order[i], order[len(order) - 1 - i] = order[len(order) - 1 - i], order[i]
	}
	g.order = order[:]
	for b in g.blocks {
		g.exits ||= b.reachable && b.exits
	}
	dominators(&g)
	liveness(&g, f)
	return
}

// The immediate dominator of each reachable block, by the iterative method
// of Cooper, Harvey and Kennedy ("A Simple, Fast Dominance Algorithm",
// 2001): each block's dominator is the meeting point, in the dominator tree
// built so far, of its reachable predecessors, until nothing changes.
@(private = "file")
dominators :: proc(g: ^Cfg) {
	rank := make([]int, len(g.blocks), context.temp_allocator) // place in g.order
	for b, i in g.order {
		rank[b] = i
	}
	g.blocks[0].idom = 0
	for changed := true; changed; {
		changed = false
		for b in g.order[1:] {
			idom := -1
			for p in g.blocks[b].preds {
				if g.blocks[p].idom < 0 { continue }
				idom = p if idom < 0 else meet(g^, rank, p, idom)
			}
			changed ||= g.blocks[b].idom != idom
			g.blocks[b].idom = idom
		}
	}
}

// The nearest block that dominates both a and b in the tree built so far.
@(private = "file")
meet :: proc(g: Cfg, rank: []int, a, b: int) -> int {
	a, b := a, b
	for a != b {
		for rank[a] > rank[b] { a = g.blocks[a].idom }
		for rank[b] > rank[a] { b = g.blocks[b].idom }
	}
	return a
}

// Whether a path from the first line reaches the instruction at i.
reached :: proc(g: Cfg, i: int) -> bool {
	return g.blocks[g.block_of[i]].reachable
}

// Whether block a dominates block b: every path from the entry to b passes
// through a. Only a reachable block is dominated.
dominates :: proc(g: Cfg, a, b: int) -> bool {
	if !g.blocks[b].reachable { return false }
	for b := b; ; b = g.blocks[b].idom {
		if b == a { return true }
		if b == 0 { return false }
	}
}

// The registers each block reads before it writes them (use) and those it
// writes (def), then live-in = use + (live-out - def) and live-out the union
// of the successors' live-in, until nothing changes. ret reads the results,
// which the caller receives.
@(private = "file")
liveness :: proc(g: ^Cfg, f: Function) {
	registers := len(f.registers)
	uses := make([]Reg_Set, len(g.blocks), context.temp_allocator)
	defs := make([]Reg_Set, len(g.blocks), context.temp_allocator)
	for &b, i in g.blocks {
		uses[i] = reg_set(registers, context.temp_allocator)
		defs[i] = reg_set(registers, context.temp_allocator)
		b.live_in = reg_set(registers)
		b.live_out = reg_set(registers)
		Sets :: struct {
			uses, defs: Reg_Set,
		}
		for ins in f.body[b.start:b.end] {
			read :: proc(f: Function, s: Sets, r: Reg) {
				if !reg_in(s.defs, r) { reg_add(s.uses, r) }
			}
			for_reads(f, ins, Sets{uses[i], defs[i]}, read)
			for d in ins.dests {
				reg_add(defs[i], d.reg)
			}
		}
	}
	for changed := true; changed; {
		changed = false
		#reverse for b, i in g.blocks {
			for s in b.succs {
				reg_union(b.live_out, g.blocks[s].live_in)
			}
			for w in 0 ..< len(b.live_in) {
				next := uses[i][w] | b.live_out[w] &~ defs[i][w]
				changed ||= next != b.live_in[w]
				b.live_in[w] = next
			}
		}
	}
}

// Calls read for each register ins reads, in the order it reads them: the
// destination first for the operations of READS_DEST, then the sources, and
// for ret every result.
for_reads :: proc(f: Function, ins: Instruction, data: $T, read: proc(f: Function, data: T, r: Reg)) {
	if ins.op in READS_DEST { read(f, data, ins.dests[0].reg) }
	for o in ins.sources {
		if r, is_reg := o.value.(Reg); is_reg { read(f, data, r) }
	}
	if ins.op != .Ret { return }
	for r in f.params ..< f.params + f.results {
		read(f, data, Reg(r))
	}
}

// A set of a function's registers, one bit each.
Reg_Set :: []u64

reg_set :: proc(registers: int, allocator := context.allocator) -> Reg_Set {
	return make([]u64, (registers + 63) / 64, allocator)
}

reg_in :: proc(s: Reg_Set, r: Reg) -> bool {
	return s[r / 64] >> uint(r % 64) & 1 == 1
}

reg_add :: proc(s: Reg_Set, r: Reg) {
	s[r / 64] |= 1 << uint(r % 64)
}

@(private = "file")
reg_union :: proc(into, from: Reg_Set) {
	for w, i in from {
		into[i] |= w
	}
}
