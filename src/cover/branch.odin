// Branch coverage (docs/QUALITY.md): the conditional jumps in the counted
// code, found with our own decoder, and which ways each went. The debugger
// puts a breakpoint where a way of a jump lands when only that way goes there.
// A way that shares its landing gets one of its own: the jump is moved, with
// the few instructions around it that nothing else leads into, into stubs
// beside the image, where each way first reaches a place of its own (Move).
// Each way then stops the program once at most. The jumps the compiler adds
// on its own do not count (Branch.guard): on an enum no value takes their
// other way; on a number one can, which the review checks (D21). A jump that
// cannot be moved keeps a breakpoint of its own until its other ways have
// gone; there the debugger moves the thread on as the jump would, by the
// flags.
package cover

import "core:encoding/endian"
import "core:slice"

INT3 :: 0xCC

// The bytes of a JMP rel32 (E9 cd).
JMP_SIZE :: 5

import "../debug/pdb"
import "../target/x64/decode"

// The two ways a conditional jump goes on.
Way :: enum u8 {
	Jumped, // to its target
	Fell, // to the next instruction
}
Ways :: bit_set[Way;u8]

// A conditional jump in a run of code.
Branch :: struct {
	rva:       u32,
	length:    u8,
	condition: u8, // the tttn of its opcode (SDM vol. 2, B.1.4.7, table B-1)
	offset:    i32, // from the next instruction to its target
	alone:     Ways, // the ways with a Landing
	watch:     Ways, // the ways that count and have no Landing: the jump keeps its breakpoint until they went
	went:      Ways, // the ways it went under the debugger
	moving:    [2]u32, // the bytes that move with it into the stubs, from and to, when it can be moved (Move); else 0 and 0
	guard:     bool, // one the compiler adds on its own, whose ways do not count (guards_table, guards_shift)
}

// A conditional jump of a counted line: the ways that count, those that do
// not go to a trap, and those it went.
Jump_State :: struct {
	rva:         u32,
	counts, ran: Ways,
}

// Where a way of a conditional jump lands when no other instruction goes
// there: reaching it means the jump went that way.
Landing :: struct {
	rva:    u32,
	branch: u32, // its index in the branches
	way:    Way,
}

// The conditional jumps in the runs of code at points, read with our own
// decoder from code, which holds the image from first on, by rva. Each run
// must be whole instructions the decoder reads; when one is not, bad is the
// rva of the instruction that cannot be read or that runs past the run's end.
//
// The procedures holding the runs are read whole too, to count the ways into
// each instruction: from the instruction before it unless that one jumps or
// returns, from each jump to it, and from callers at a procedure's start. A
// procedure counts only when all of it is instructions the decoder reads and
// none jumps to an address it reads (a jump table); then a way of a jump in it
// whose landing has no other way in has a Landing, and reaching it is enough.
// That a compiler does not jump into the middle of another procedure is taken
// as given.
find_branches :: proc(points: []Breakpoint, procedures: []pdb.Range, code: []byte, first: u32, allocator := context.allocator) -> (branches: []Branch, landings: []Landing, bad: u32, ok: bool) {
	found := make([dynamic]Branch, allocator)
	starts_of_runs := make([dynamic]u32, context.temp_allocator) // where the runs' instructions start, run after run
	run_of := make([dynamic][2]int, context.temp_allocator) // each branch's run in starts_of_runs, up to the branch
	for point in points {
		lowest := len(starts_of_runs)
		end := point.rva + point.size
		for at := point.rva; at < end; {
			extent, err := decode.extent(code[at - first:end - first])
			if err != .None {
				delete(found)
				return nil, nil, at, false
			}
			append(&starts_of_runs, at)
			if extent.flow == .Conditional {
				append(&found, Branch{rva = at, length = u8(extent.length), condition = extent.condition, offset = extent.offset})
				append(&run_of, [2]int{lowest, len(starts_of_runs)})
			}
			at += u32(extent.length)
		}
	}

	// The ways in, counted up to 2, and the instructions of the procedures
	// that count. One past the end too, where what moves with a jump ends at
	// the latest.
	ways := make([]u8, len(code) + 1, context.temp_allocator)
	known := make([]bool, len(code), context.temp_allocator)
	before := make([]u32, len(code), context.temp_allocator) // the instruction before, in its procedure
	movable := make([]u8, len(code) + 1, context.temp_allocator) // the length of an instruction that only goes on to the next and is not a CALL or an INT3, else 0
	starts := make([dynamic]u32, context.temp_allocator)
	add :: proc(ways: []u8, first, rva: u32, count: u8 = 1) {
		if rva >= first && int(rva - first) < len(ways) { ways[rva - first] = min(ways[rva - first] + count, 2) }
	}
	for procedure in procedures {
		clear(&starts)
		end := procedure.rva + procedure.size
		closed := true
		add(ways, first, procedure.rva, 2)
		for at := procedure.rva; at < end; {
			extent, err := decode.extent(code[at - first:end - first])
			if err != .None || extent.flow == .Indirect {
				closed = false
				break
			}
			if len(starts) > 0 { before[at - first] = starts[len(starts) - 1] }
			if extent.flow == .Next && code[at - first] != INT3 { movable[at - first] = u8(extent.length) }
			append(&starts, at)
			next := at + u32(extent.length)
			target := next + cast(u32)extent.offset
			switch extent.flow {
			case .Next, .Call, .Call_Indirect:
				add(ways, first, next) // a call returns there
			case .Conditional:
				add(ways, first, next)
				add(ways, first, target)
			case .Jump:
				add(ways, first, target)
			case .Indirect, .Stop:
			}
			at = next
		}
		if closed { for at in starts { known[at - first] = true } }
	}

	found_landings := make([dynamic]Landing, allocator)
	claimed: u32 // where what moves with the jumps so far ends; the jumps are in order
	flow := Flow{ways, known, before}
	for &branch, i in found {
		run := starts_of_runs[run_of[i][0]:run_of[i][1]]
		branch.guard = guards_table(code, first, branch) || guards_shift(code, first, run, branch, flow)
		next := branch.rva + u32(branch.length)
		// A jump as long as a JMP rel32 moves alone, whatever leads where.
		if next - branch.rva >= JMP_SIZE { branch.moving = {branch.rva, next} }
		if known[branch.rva - first] {
			for way in Way {
				rva := next + cast(u32)branch.offset if way == .Jumped else next
				if rva < first || int(rva - first) >= len(code) || !known[rva - first] || ways[rva - first] != 1 { continue }
				branch.alone += {way}
				append(&found_landings, Landing{rva, u32(i), way})
			}
			// What moves with it, until a JMP rel32 fits: back from the jump
			// while the instruction there has only the way in from the one
			// before, and not into what moves with the jump before it; then on
			// from the jump while the instruction there has only the way in
			// from the jump falling or the one before. There is always one
			// before: a procedure's first instruction has two ways in.
			from, to := branch.rva, next
			for to - from < JMP_SIZE && ways[from - first] == 1 && movable[before[from - first] - first] != 0 && before[from - first] >= claimed {
				from = before[from - first]
			}
			for to - from < JMP_SIZE && ways[to - first] == 1 && movable[to - first] != 0 {
				to += u32(movable[to - first])
			}
			if to - from >= JMP_SIZE { branch.moving = {from, to} }
		}
		claimed = max(claimed, branch.moving[1])
	}
	slice.sort_by(found_landings[:], proc(a, b: Landing) -> bool { return a.rva < b.rva })
	return found[:], found_landings[:], 0, true
}

// The landing at rva.
landing_at :: proc(landings: []Landing, rva: u32) -> (index: int, found: bool) {
	return slice.binary_search_by(landings, rva, proc(landing: Landing, rva: u32) -> slice.Ordering {
		return slice.cmp(landing.rva, rva)
	})
}

// A conditional jump moved out of line with the instructions that move with
// it (Branch.moving): before it, those that only the one before each leads
// into; after it, those that only it, falling, and the one before each lead
// into. In their place goes a JMP rel32 to their copy in the stubs, and the
// rest of their bytes become INT3. In the stubs the instructions before it
// run as they did; then the jump, as a Jcc rel32, goes to the JMP of its
// Jumped way, which goes on to its target, or falls into the copy of the
// instructions after it and a JMP to where they end. The JMP of its Jumped
// way and the first byte past its Jcc are each reached only by that way.
Move :: struct {
	branch: u32, // its index in the branches
	from:   u32, // the rva of the first instruction moved
	at:     u32, // the rva of its copy in the stubs
	ways:   [Way]u32, // the rva in the stubs each way goes to first
	jump:   [JMP_SIZE]byte, // the JMP to the copy, for its place
}

// The bytes of a move in the stubs besides the copies: the Jcc rel32 and two
// JMP rel32.
MOVE_SIZE :: 6 + 2 * JMP_SIZE

// The moves of the branches that watch a way and can be moved, and the code
// of the stubs, which go at rva stubs. code holds the image from first on.
// Every [rip + disp32] operand copied is moved so that it names what it did.
// The landings are those of the ways each move watches, at their first byte in
// the stubs, in order. ok is false when a distance does not fit in 32 bits.
move_branches :: proc(branches: []Branch, code: []byte, first, stubs: u32, allocator := context.allocator) -> (moves: []Move, bytes: []byte, landings: []Landing, ok: bool) {
	list := make([dynamic]Move, allocator)
	found := make([dynamic]Landing, allocator)
	out := make([dynamic]byte, allocator)
	ok = true
	for branch, i in branches {
		if branch.watch == {} || branch.moving == {} { continue }
		from, to := branch.moving[0], branch.moving[1]
		next := branch.rva + u32(branch.length)
		at := stubs + u32(len(out))
		copy_code(&out, code, first, from, branch.rva, at, &ok)
		jcc := stubs + u32(len(out))
		fell := jcc + 6
		jumped := fell + (to - next) + JMP_SIZE
		append(&out, 0x0F, 0x80 | branch.condition)
		put_rel32(&out, i64(jumped) - i64(fell), &ok)
		copy_code(&out, code, first, next, to, fell, &ok)
		append(&out, 0xE9)
		put_rel32(&out, i64(to) - i64(jumped), &ok)
		append(&out, 0xE9)
		put_rel32(&out, i64(next) + i64(branch.offset) - i64(jumped + JMP_SIZE), &ok)
		move := Move{branch = u32(i), from = from, at = at, ways = {.Jumped = jumped, .Fell = fell}}
		move.jump[0] = 0xE9
		to_copy := rel32(i64(at) - i64(from + JMP_SIZE), &ok)
		copy(move.jump[1:], to_copy[:])
		append(&list, move)
		// The way that falls comes first in the stubs.
		for way in ([]Way{.Fell, .Jumped}) {
			if way in branch.watch { append(&found, Landing{move.ways[way], u32(i), way}) }
		}
	}
	if !ok {
		delete(list)
		delete(out)
		delete(found)
		return nil, nil, nil, false
	}
	return list[:], out[:], found[:], true
}

// Appends the instructions of code from rva from to rva to, whole ones as
// find_branches read them, for rva at, with their [rip + disp32] operands
// moved to name what they did.
@(private = "file")
copy_code :: proc(out: ^[dynamic]byte, code: []byte, first, from, to, at: u32, ok: ^bool) {
	for rva := from; rva < to; {
		extent, _ := decode.extent(code[rva - first:to - first])
		start := len(out)
		append(out, ..code[rva - first:][:extent.length])
		if extent.rip != 0 {
			spot := out[start + int(extent.rip):][:4]
			disp, _ := endian.get_i32(spot, .Little)
			moved := rel32(i64(disp) + i64(from) - i64(at), ok)
			copy(spot, moved[:])
		}
		rva += u32(extent.length)
	}
}

// distance as a rel32, little-endian; ok becomes false when it does not fit.
@(private = "file")
rel32 :: proc(distance: i64, ok: ^bool) -> [4]byte {
	if distance != i64(i32(distance)) { ok^ = false }
	return transmute([4]byte)i32le(distance)
}

@(private = "file")
put_rel32 :: proc(out: ^[dynamic]byte, distance: i64, ok: ^bool) {
	bytes := rel32(distance, ok)
	append(out, ..bytes[:])
}

// Puts the JMP of each move in the place of what it moved, in code, which
// holds the image from first on, and INT3 in the rest of those bytes.
patch_moves :: proc(moves: []Move, branches: []Branch, code: []byte, first: u32) {
	for move in moves {
		moving := branches[move.branch].moving
		place := code[moving[0] - first:moving[1] - first]
		jump := move.jump
		copy(place, jump[:])
		slice.fill(place[JMP_SIZE:], INT3)
	}
}

// The rva in the stubs of the copy of the instruction at rva, when it was
// moved: as far as the jump, or after it.
to_stubs :: proc(moves: []Move, branches: []Branch, rva: u32) -> (copy_rva: u32, moved: bool) {
	i, found := slice.binary_search_by(moves, rva, proc(move: Move, rva: u32) -> slice.Ordering { return slice.cmp(move.from, rva) })
	if !found {
		if i == 0 { return 0, false }
		i -= 1
	}
	move := moves[i]
	branch := branches[move.branch]
	next := branch.rva + u32(branch.length)
	switch {
	case rva <= branch.rva:
		return move.at + (rva - move.from), true
	case rva >= next && rva < branch.moving[1]:
		return move.ways[.Fell] + (rva - next), true
	}
	return 0, false
}

// What rva in the stubs stands for: the instruction of the image its copy was
// made from. The Jcc rel32 is the copy of the jump, so its first byte stands
// for the jump (a line breakpoint on a moved jump goes there); the JMPs, and
// the bytes of the Jcc after its first, stand for themselves. rva must be in
// the stubs.
from_stubs :: proc(moves: []Move, branches: []Branch, rva: u32) -> u32 {
	move := moves[move_holding(moves, rva)]
	branch := branches[move.branch]
	next := branch.rva + u32(branch.length)
	switch {
	case rva - move.at <= branch.rva - move.from:
		return move.from + (rva - move.at)
	case rva - move.ways[.Fell] < branch.moving[1] - next:
		return next + (rva - move.ways[.Fell])
	}
	return rva
}

// The index of the move whose part of the stubs holds rva, which must be in
// the stubs.
move_holding :: proc(moves: []Move, rva: u32) -> int {
	i, found := slice.binary_search_by(moves, rva, proc(move: Move, rva: u32) -> slice.Ordering { return slice.cmp(move.at, rva) })
	return i if found else i - 1
}

// The bytes to put back in the image where move took its instructions from,
// so that they run there again: those instructions as they were (code holds
// the image from first on), with an INT3 wherever a breakpoint still waits in
// them: a run's start not reached yet (points, hit), a landing whose way has
// not gone, and the jump itself while a way it watches has not, as a jump that
// was not moved keeps one.
put_back :: proc(move: Move, branches: []Branch, points: []Breakpoint, hit: []bool, landings: []Landing, code: []byte, first: u32, allocator := context.allocator) -> []byte {
	branch := branches[move.branch]
	bytes := slice.clone(code[move.from - first:branch.moving[1] - first], allocator)
	for &b, i in bytes {
		rva := move.from + u32(i)
		point, found := find(points, rva)
		landing, landed := landing_at(landings, rva)
		if found && !hit[point] || landed && landings[landing].way not_in branches[landings[landing].branch].went { b = INT3 }
	}
	if !(branch.watch <= branch.went) { bytes[branch.rva - move.from] = INT3 }
	return bytes
}

// The bytes of the stubs move_branches makes of branches.
stubs_size :: proc(branches: []Branch) -> (size: int) {
	for branch in branches {
		if branch.watch != {} && branch.moving != {} { size += int(branch.moving[1] - branch.moving[0] - u32(branch.length)) + MOVE_SIZE }
	}
	return
}

// A region of a process's address space, as VirtualQueryEx gives it.
Region :: struct {
	base, size: u64,
	free:       bool,
}

// How far above the image's base the stubs may end, so that every rel32
// between them and the image's code fits.
STUBS_REACH :: 1 << 30

// The allocation granularity of Windows: where a reservation may start.
@(private = "file")
GRANULARITY :: 0x10000

// The rva of the first place above base, at a multiple of GRANULARITY, where
// size bytes fit in one free region and end within STUBS_REACH of base; 0,
// where the image itself is, when there is none.
pick_place :: proc(regions: []Region, base, size: u64) -> u32 {
	for region in regions {
		start := (region.base + GRANULARITY - 1) &~ (GRANULARITY - 1)
		if region.free && start + size <= region.base + region.size && start + size - base <= STUBS_REACH { return u32(start - base) }
	}
	return 0
}

// The bits of the status flags in RFLAGS (SDM vol. 1, 3.4.3.1).
@(private = "file")
CF :: 1 << 0
@(private = "file")
PF :: 1 << 2
@(private = "file")
ZF :: 1 << 6
@(private = "file")
SF :: 1 << 7
@(private = "file")
OF :: 1 << 11

// Whether a Jcc of condition jumps with flags in RFLAGS. The condition's
// three high bits name a test of the flags, and its low bit negates it.
jumps :: proc(condition: u8, flags: u64) -> bool {
	less := (flags & SF != 0) != (flags & OF != 0)
	holds: bool
	switch condition >> 1 {
	case 0: holds = flags & OF != 0 // O
	case 1: holds = flags & CF != 0 // B
	case 2: holds = flags & ZF != 0 // E
	case 3: holds = flags & (CF | ZF) != 0 // BE
	case 4: holds = flags & SF != 0 // S
	case 5: holds = flags & PF != 0 // P
	case 6: holds = less // L
	case: holds = less || flags & ZF != 0 // LE
	}
	return holds != (condition & 1 != 0)
}

// The branches whose rva is in [rva, rva + size).
branches_in :: proc(branches: []Branch, rva, size: u32) -> []Branch {
	first, _ := slice.binary_search_by(branches, rva, proc(branch: Branch, rva: u32) -> slice.Ordering {
		return slice.cmp(branch.rva, rva)
	})
	last := first
	for last < len(branches) && branches[last].rva - rva < size { last += 1 }
	return branches[first:last]
}

// Which ways of branch count and which it went. A way to the lone UD2 that a
// check of the compiler jumps to does not count, as that run's line does
// not: no test reaches it without a crash. Nor do the ways of a guard the
// compiler adds (Branch.guard): on an enum no value takes its other way; on a
// number one can, which the review checks (D21). The target is taken modulo
// 2^32, which names no other run: a rel32 reaches 2 GiB at most.
jump_state :: proc(branch: Branch, points: []Breakpoint, trace: Trace) -> (state: Jump_State) {
	state.rva = branch.rva
	if branch.guard { return }
	next := branch.rva + u32(branch.length)
	if !trap_at(points, trace, next + cast(u32)branch.offset) { state.counts += {.Jumped} }
	if !trap_at(points, trace, next) { state.counts += {.Fell} }
	state.ran = branch.went & state.counts
	return
}

@(private = "file")
trap_at :: proc(points: []Breakpoint, trace: Trace, rva: u32) -> bool {
	index, found := find(points, rva)
	return found && trace.trap[index]
}

// How many instructions after a jump guards_table reads for the jump table.
@(private = "file")
GUARD_REACH :: 6

// Whether branch is the jump the compiler puts before a jump table, to where
// a value past the table's last entry goes: a JA or JAE whose next
// instructions, none of them a jump, load the table's address RIP-relative
// and end in a JMP to an address read. A switch on an enum gets one even
// when it has a case for every value, and then no value goes that way. On a
// switch on a number it is the way of a value with no case, which the review
// checks a test takes (docs/QUALITY.md).
guards_table :: proc(code: []byte, first: u32, branch: Branch) -> bool {
	if branch.condition | 4 != 0x7 { return false } // only 3 (AE) and 7 (A) give 7
	table := false
	at := int(branch.rva + u32(branch.length) - first)
	for _ in 0 ..< GUARD_REACH {
		extent, err := decode.extent(code[min(at, len(code)):])
		if err != .None || extent.flow != .Next && extent.flow != .Indirect { return false }
		if extent.flow == .Indirect { return table }
		op := opcode_of(code[at:]).op
		table ||= op == 0x8D && extent.rip != 0 // LEA r, [rip + disp32]
		at += extent.length
	}
	return false
}

// Whether branch is the jump the compiler puts after a shift by CL, so that a
// count past the width gives 0, as Odin's shifts do: a JB or JAE on CMP CL,
// ECX or RCX with the shift's width (8, 16, 32 or 64), with only MOVs between
// them, after a SHL, SHR or SAR by CL in the same run, with only MOVs and
// zeroing XORs between them; run holds where the run's instructions start,
// the jump last. The CMP must test the shift's count: RCX is not written
// between them, or once, by a load from the stack slot the count was in at
// the shift (holds_count), as Odin reloads it; flow says what leads where. A
// count that is an enum value, as in `{way}` or `way in ways`, is never past
// the width; a count that is a number can be, which the review checks a test
// takes (docs/QUALITY.md).
guards_shift :: proc(code: []byte, first: u32, run: []u32, branch: Branch, flow: Flow) -> bool {
	if branch.condition | 1 != 0x3 { return false } // only 2 (B) and 3 (AE) give 3
	width: byte // the CMP's immediate, once it is found
	compared: i32 // the width of the register the CMP reads, in bytes
	reload: Slot // where RCX was loaded from between the shift and the CMP, once reloaded
	reloaded: bool
	for i := len(run) - 2; i >= 0; i -= 1 {
		instruction := code[run[i] - first:run[i + 1] - first]
		p := opcode_of(instruction)
		reg := p.modrm >> 3 & 7
		switch {
		case width == 0 && (p.op == 0x80 || p.op == 0x83) && p.modrm == 0xF9 && p.rex & 1 == 0: // CMP CL, ECX or RCX, ib; REX.B would make it R9
			width = p.imm
			compared = 1 if p.op == 0x80 else 8 if p.rex & 8 != 0 else 2 if p.sixteen else 4
		case width == 0 && p.op & 0xFC == 0x88: // a MOV after the CMP leaves its flags
		case width == 0:
			return false
		case p.op | 1 == 0xD3 && reg >= 4: // D2 and D3 /4 to /7: SHL, SHR, SAL and SAR by CL
			if width != (8 if p.op == 0xD2 else 64 if p.rex & 8 != 0 else 16 if p.sixteen else 32) { return false }
			return !reloaded || holds_count(code, first, run[:i + 1], reload, flow)
		case p.op | 2 == 0x33 && p.modrm >> 6 == 3 && reg == p.modrm & 7 && p.rex >> 2 & 1 == p.rex & 1: // XOR r, r (31 and 33), which zeroes r
			if reg == RCX && p.rex & 1 == 0 { return false }
		case p.op & 0xFC == 0x88: // MOV, 88 to 8B
			e := effect_of(instruction)
			if e.reg == RCX {
				// Only one load of CL, ECX or RCX (8A or 8B /1, not CH) from a stack slot, at least as wide as what the CMP reads.
				if reloaded || p.op & 2 == 0 || reg != RCX || !e.slot || e.at.width < compared { return false }
				reload, reloaded = e.at, true
			} else if e.stored && reloaded && (!e.slot || may_alias(e.at, reload)) {
				return false // a store before the reload to where it reads
			}
		case:
			return false
		}
	}
	return false
}

// Where the instructions of the procedures read whole are led into from, as
// find_branches counts it.
Flow :: struct {
	ways:   []u8, // the ways into the instruction at each byte, up to 2
	known:  []bool, // the instructions of the procedures read whole
	before: []u32, // the instruction before each, in its procedure
}

// Whether RCX held the value of slot at the shift by CL that ends run: going
// back from it, a MOV loaded RCX from slot or stored it there, at the slot's
// width, and nothing after that wrote RCX or memory that may be the slot.
// Only instructions effect_of reads may come between, and each goes on to the
// next. The way back goes on past the run's first instruction, as Odin may
// store the count at the end of the line before, but only in a procedure read
// whole and while the instruction reached has no way in but from the one
// before it. Inside the run, in such a procedure, that holds too; in another
// it is taken as given within the run, as the line's code is one piece.
@(private = "file")
holds_count :: proc(code: []byte, first: u32, run: []u32, slot: Slot, flow: Flow) -> bool {
	at := run[len(run) - 1]
	for i := len(run) - 2; ; i -= 1 {
		into := at - first
		if flow.known[into] && flow.ways[into] != 1 || !flow.known[into] && i < 0 { return false }
		back := run[i] if i >= 0 else flow.before[into]
		instruction := code[back - first:into]
		e := effect_of(instruction)
		p := opcode_of(instruction)
		if p.op & 0xFC == 0x88 && e.slot && e.at == slot && p.modrm >> 3 & 7 == RCX && p.rex & 4 == 0 { return true } // MOV CL, ECX or RCX to or from slot
		if !e.known || e.reg == RCX || e.stored && (!e.slot || may_alias(e.at, slot)) { return false }
		at = back
	}
}

// The number of RCX, and of CL and ECX in it, in ModRM and opcodes.
@(private = "file")
RCX :: 1

// A stack slot: width bytes at [RSP + disp] or [RBP + disp] (base 4 or 5).
@(private = "file")
Slot :: struct {
	base:  byte,
	disp:  i32,
	width: i32,
}

// Whether a and b may be the same memory: they overlap, or their bases
// differ, as RBP may point into the stack RSP does.
@(private = "file")
may_alias :: proc(a, b: Slot) -> bool {
	return a.base != b.base || a.disp < b.disp + b.width && b.disp < a.disp + a.width
}

// What an instruction writes, for the few that holds_count and guards_shift
// read: the MOVs 88 to 8B and B0 to BF, the arithmetic 00 to 3B with ModRM,
// and IMUL by an immediate (69, 6B).
@(private = "file")
Effect :: struct {
	known:  bool, // it is one of those
	reg:    int, // the general register it writes (8 to 15 with REX), CH to BH as their whole register; else -1
	stored: bool, // it writes memory
	at:     Slot, // the memory it reads or writes, when that is a stack slot
	slot:   bool, // at holds it
}

@(private = "file")
effect_of :: proc(bytes: []byte) -> (e: Effect) {
	p := opcode_of(bytes)
	e.reg = -1
	mod := p.modrm >> 6
	width := i32(8 if p.rex & 8 != 0 else 2 if p.sixteen else 4)
	reg := int(p.modrm >> 3 & 7) + (8 if p.rex & 4 != 0 else 0)
	rm := int(p.modrm & 7) + (8 if p.rex & 1 != 0 else 0)
	switch {
	case p.op & 0xFC == 0x88, p.op < 0x40 && p.op & 7 < 4: // MOV, and ADD to CMP: 88 to 8B, 00 to 03 ... 38 to 3B
		if p.op & 1 == 0 { width = 1 }
		switch {
		case p.op >> 3 == 7: // CMP writes neither
		case p.op & 2 != 0: e.reg = reg
		case mod == 3: e.reg = rm
		case: e.stored = true
		}
	case p.op == 0x69 || p.op == 0x6B: // IMUL r, r/m, imm
		e.reg = reg
	case p.op & 0xF0 == 0xB0: // MOV r, imm: B0 to BF
		if p.op < 0xB8 { width = 1 }
		e.reg = int(p.op & 7) + (8 if p.rex & 1 != 0 else 0)
		mod = 3
	case:
		return
	}
	e.known = true
	if width == 1 && p.rex == 0 && e.reg >= 4 { e.reg -= 4 } // AH, CH, DH and BH: without REX, reg is 7 at most
	if mod != 3 { e.at, e.slot = slot_of(bytes, p, width) }
	return
}

// The memory operand of an instruction with ModRM and memory (mod 0 to 2),
// when it is a stack slot: [RSP + disp] (SIB 24, no REX.X or REX.B) or
// [RBP + disp] (no REX.B), disp 8 or 32 bits. The instruction is whole, as
// decode.extent read it, so its SIB and displacement are there.
@(private = "file")
slot_of :: proc(bytes: []byte, p: Opcode, width: i32) -> (slot: Slot, ok: bool) {
	mod, rm := p.modrm >> 6, p.modrm & 7
	at := p.at + 2 // past the ModRM
	if mod == 0 || p.rex & 1 != 0 || rm != 4 && rm != 5 { return }
	if rm == 4 {
		if bytes[at] != 0x24 || p.rex & 2 != 0 { return }
		at += 1
	}
	disp := i32(i8(bytes[at])) if mod == 1 else i32(endian.unchecked_get_u32le(bytes[at:]))
	return {base = rm, disp = disp, width = width}, true
}

// The opcode of an instruction, past its 66 and REX prefixes.
@(private = "file")
Opcode :: struct {
	op, modrm, imm: byte, // the opcode, and the two bytes after it: ModRM and an immediate where it has them, else 0
	rex:            byte, // its REX prefix, else 0
	sixteen:        bool, // it has a 66 prefix
	at:             int, // where the opcode is in the instruction
}

@(private = "file")
opcode_of :: proc(bytes: []byte) -> (o: Opcode) {
	i := 0
	for ; bytes[i] == 0x66 || bytes[i] & 0xF0 == 0x40; i += 1 {
		if bytes[i] == 0x66 { o.sixteen = true } else { o.rex = bytes[i] }
	}
	o.op = bytes[i]
	o.at = i
	o.modrm = bytes[i + 1] if i + 1 < len(bytes) else 0
	o.imm = bytes[i + 2] if i + 2 < len(bytes) else 0
	return
}
