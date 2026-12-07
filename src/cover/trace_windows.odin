// Runs a program under the Windows debug API with a one-time breakpoint (an
// INT3 byte) on given addresses of its image, and records which were reached.
// Each breakpoint puts its byte back the first time it is reached, so a line
// costs one stop however often it runs. The programs it starts are debugged
// too, and those that run the same image get the same breakpoints: the tests
// run aasm itself as a program. Everything runs hidden, in a job (src/process).
package cover

import "base:runtime"
import "core:os"
import "core:slice"
import win "core:sys/windows"
import "core:time"

import "../debug/pdb"
import "../process"

@(private = "file")
EXCEPTION_DEBUG_EVENT :: 1
@(private = "file")
CREATE_THREAD_DEBUG_EVENT :: 2
@(private = "file")
CREATE_PROCESS_DEBUG_EVENT :: 3
@(private = "file")
EXIT_THREAD_DEBUG_EVENT :: 4
@(private = "file")
EXIT_PROCESS_DEBUG_EVENT :: 5
@(private = "file")
LOAD_DLL_DEBUG_EVENT :: 6

@(private = "file")
DBG_CONTINUE :: 0x00010002
@(private = "file")
DBG_EXCEPTION_NOT_HANDLED :: 0x80010001
@(private = "file")
EXCEPTION_BREAKPOINT :: 0x80000003
@(private = "file")
CONTEXT_CONTROL :: 0x00100001 // CONTEXT_AMD64 | 1: rip, rsp, flags

@(private = "file")
Exception_Info :: struct {
	record:      win.EXCEPTION_RECORD,
	first_chance: u32,
}

@(private = "file")
Create_Process_Info :: struct {
	file, process, thread: win.HANDLE,
	image_base:            rawptr,
	debug_info_offset:     u32,
	debug_info_size:       u32,
	thread_local_base:     rawptr,
	start_address:         rawptr,
	image_name:            rawptr,
	unicode:               u16,
}

@(private = "file")
Create_Thread_Info :: struct {
	thread:            win.HANDLE,
	thread_local_base: rawptr,
	start_address:     rawptr,
}

@(private = "file")
Load_Dll_Info :: struct {
	file:              win.HANDLE,
	base:              rawptr,
	debug_info_offset: u32,
	debug_info_size:   u32,
	image_name:        rawptr,
	unicode:           u16,
}

// DEBUG_EVENT of the Windows SDK (minwinbase.h), for x64.
@(private = "file")
Debug_Event :: struct {
	code:       u32,
	process_id: u32,
	thread_id:  u32,
	using _:    struct #raw_union {
		exception:      Exception_Info,
		create_thread:  Create_Thread_Info,
		create_process: Create_Process_Info,
		exit_code:      u32, // of EXIT_THREAD and EXIT_PROCESS
		load_dll:       Load_Dll_Info,
	},
}
#assert(size_of(Debug_Event) == 176)

// GetThreadContext wants its CONTEXT 16-byte aligned.
@(private = "file")
Aligned_Context :: struct #align (16) {
	using c: win.CONTEXT,
}

foreign import kernel32 "system:Kernel32.lib"

@(private = "file", default_calling_convention = "system")
foreign kernel32 {
	WaitForDebugEvent      :: proc(event: ^Debug_Event, milliseconds: u32) -> win.BOOL ---
	ContinueDebugEvent     :: proc(process_id, thread_id, status: u32) -> win.BOOL ---
	DebugActiveProcessStop :: proc(process_id: u32) -> win.BOOL ---
	FlushInstructionCache  :: proc(process: win.HANDLE, base: rawptr, size: uint) -> win.BOOL ---
}

// A process being debugged.
@(private = "file")
Debuggee :: struct {
	process:      win.HANDLE, // the debug API's, closed by it
	base:         u64, // where its image is loaded
	ours:         bool, // it runs the traced image, so it has the breakpoints
	moved:        bool, // it has the stubs, at the traced program's rva, and the moves
	threads:      map[u32]win.HANDLE,
	loader_break: bool, // the loader's own breakpoint was passed
}

@(private = "file")
Debugger :: struct {
	root:       u32, // the traced program's process id
	code:       []byte, // its code, from the first run or procedure to the end of the last
	first:      u32, // the rva code starts at
	points:     []Breakpoint,
	procedures: []pdb.Range, // those holding the runs at points
	trace:      ^Trace, // its branches are those of the runs at points
	moves:      []Move, // of its branches, when its stubs are in
	stubs:      []byte, // their code, without breakpoints
	stubs_rva:  u32, // where they are, from the image's base
	debuggees:  map[u32]^Debuggee,
	exited:     bool, // the traced program ended
	faults:     Faults,
	allocator:  runtime.Allocator, // of the trace
}


// Runs command with a one-time breakpoint at each of points (by rva, each once)
// of its image, and others for the branches of their runs (branch.odin), which
// procedures hold. It stops it after timeout_ms, however many debug events it
// makes. faults are the calls made to fail, for the tests.
trace :: proc(command: []string, points: []Breakpoint, procedures: []pdb.Range, timeout_ms: u32, allocator := context.allocator, faults := Faults{}) -> (result: Trace, err: Trace_Error) {
	// One block for both, so it is all or nothing.
	flags, alloc_err := make([]bool, 2 * len(points), allocator)
	if alloc_err != nil { return {}, .Out_Of_Memory }
	result.hit, result.trap = flags[:len(points)], flags[len(points):]

	child, started := process.start(command, true)
	if !started {
		delete(flags, allocator)
		return {}, .Cannot_Start
	}
	defer process.close(&child)
	win.ResumeThread(child.thread)

	d := Debugger {
		root      = child.id,
		points    = points,
		procedures = procedures,
		trace     = &result,
		debuggees = make(map[u32]^Debuggee, context.temp_allocator),
		faults    = faults,
		allocator = allocator,
	}
	deadline := time.tick_add(time.tick_now(), time.Duration(timeout_ms) * time.Millisecond)
	grace := time.tick_add(deadline, process.GRACE_MS * time.Millisecond)
	for !d.exited && err == .None {
		now := time.tick_now()
		if !result.timed_out && time.tick_diff(now, deadline) <= 0 {
			result.timed_out = true
			if .Terminate not_in d.faults { win.TerminateProcess(child.process, 1) }
		}
		left := time.tick_diff(now, grace if result.timed_out else deadline)
		if result.timed_out && left <= 0 { break } // it did not end: closing its job ends it
		event: Debug_Event
		if !WaitForDebugEvent(&event, u32(max(time.duration_milliseconds(left), 0))) { continue }
		status: u32
		status, err = handle(&d, &event)
		ContinueDebugEvent(event.process_id, event.thread_id, status)
	}
	for id in d.debuggees { DebugActiveProcessStop(id) }
	read_err: os.Error
	result.output, _, read_err = process.output(child, allocator)
	if read_err != nil && err == .None { err = .Cannot_Read_Output }
	return
}

@(private = "file")
handle :: proc(d: ^Debugger, event: ^Debug_Event) -> (status: u32, err: Trace_Error) {
	status = DBG_CONTINUE
	debuggee := d.debuggees[event.process_id]
	switch event.code {
	case CREATE_PROCESS_DEBUG_EVENT:
		debuggee = new(Debuggee, context.temp_allocator)
		debuggee^ = {
			process = event.create_process.process,
			base    = u64(uintptr(event.create_process.image_base)),
			threads = make(map[u32]win.HANDLE, context.temp_allocator),
		}
		debuggee.threads[event.thread_id] = event.create_process.thread
		d.debuggees[event.process_id] = debuggee
		win.CloseHandle(event.create_process.file)
		err = insert(d, debuggee, event.process_id == d.root)
	case CREATE_THREAD_DEBUG_EVENT:
		debuggee.threads[event.thread_id] = event.create_thread.thread
	case EXIT_THREAD_DEBUG_EVENT:
		delete_key(&debuggee.threads, event.thread_id)
	case LOAD_DLL_DEBUG_EVENT:
		win.CloseHandle(event.load_dll.file)
	case EXIT_PROCESS_DEBUG_EVENT:
		delete_key(&d.debuggees, event.process_id)
		if event.process_id == d.root {
			d.trace.exit_code = event.exit_code
			d.exited = true
		}
	case EXCEPTION_DEBUG_EVENT:
		status, err = exception(d, debuggee, event)
	}
	return
}

// A breakpoint of ours goes on: at a run, once its byte is back, and at a
// conditional jump that keeps one, where the jump goes. One in the stubs is
// on the copy of an instruction, and stands for that instruction, or on the
// JMP of a way. The loader's first breakpoint goes on too. Any other exception
// goes to the program, and one the traced program does not handle is its
// crash, at the instruction it stands for; a crash of a program it started
// is for it to see.
@(private = "file")
exception :: proc(d: ^Debugger, debuggee: ^Debuggee, event: ^Debug_Event) -> (status: u32, err: Trace_Error) {
	record := event.exception.record
	address := u64(uintptr(record.ExceptionAddress))
	rva, in_image := rva_of(debuggee.base, address)
	in_stubs := debuggee.moved && rva - d.stubs_rva < u32(len(d.stubs))
	stands_for := from_stubs(d.moves, d.trace.branches, rva) if in_stubs else rva
	// A fault in a moved instruction would be dispatched from the stubs, which
	// have no unwind data: the program's handlers and its unwinding would see
	// a frame that is not there. So the move's instructions go back into the
	// image, and the instruction runs again there and faults as it would
	// without us; a fault leaves nothing done. Only the JMPs and the Jcc in the
	// stubs are not copies, and none of them faults.
	if record.ExceptionCode != EXCEPTION_BREAKPOINT && event.exception.first_chance != 0 && in_stubs {
		if !put_back_move(d, debuggee, event.thread_id, rva, stands_for) { return DBG_CONTINUE, .Cannot_Resume }
		return DBG_CONTINUE, .None
	}
	if record.ExceptionCode == EXCEPTION_BREAKPOINT {
		index, found := find(d.points, stands_for)
		here := branches_in(d.trace.branches, rva, 1)
		landing, landed := landing_at(d.trace.landings, stands_for)
		// Each of the three is at an rva of our code or stubs, so the
		// address is in them: whether ntdll's lies within 4 GiB of the
		// image, as rva_of reads it, is up to ASLR and changes nothing here.
		if debuggee.ours && (found || len(here) > 0 || landed) {
			d.trace.stops += 1
			if found { d.trace.hit[index] = true }
			if landed {
				way := d.trace.landings[landing]
				d.trace.branches[way.branch].went += {way.way}
			}
			// Code that holds an INT3 of its own stops there as it would without us.
			clean := d.stubs[rva - d.stubs_rva] if in_stubs else d.code[rva - d.first]
			if clean != INT3 {
				if !go_on(d, debuggee, event.thread_id, address, clean, here) { return DBG_CONTINUE, .Cannot_Resume }
				return DBG_CONTINUE, .None
			}
		} else if !debuggee.loader_break {
			debuggee.loader_break = true
			return DBG_CONTINUE, .None
		}
	}
	if event.exception.first_chance == 0 && event.process_id == d.root {
		d.trace.crashed = true
		d.trace.crash = Crash{record.ExceptionCode, address, stands_for, in_image}
	}
	return DBG_EXCEPTION_NOT_HANDLED, .None
}

@(private = "file")
rva_of :: proc(base, address: u64) -> (rva: u32, ok: bool) {
	if address < base || address - base > u64(max(u32)) { return }
	return u32(address - base), true
}

// Puts the breakpoints in, from one read and one write of the code their runs
// and procedures span, and one write of the stubs. The traced program's code
// is kept. Its conditional jumps are found in it, and those that watch a way
// and can be moved are moved into stubs placed beside its image; its runs that
// are a lone UD2 are found. A program it starts gets the breakpoints only when
// its code there is the same, that is when it runs the same image, and the
// moves only when its stubs can go at the same rva; else those jumps keep
// breakpoints of their own.
@(private = "file")
insert :: proc(d: ^Debugger, debuggee: ^Debuggee, root: bool) -> Trace_Error {
	if len(d.points) == 0 { return .None }
	first, end := d.points[0].rva, d.points[0].rva
	for point in d.points { end = max(end, point.rva + max(point.size, 1)) }
	for procedure in d.procedures {
		first = min(first, procedure.rva)
		end = max(end, procedure.rva + procedure.size)
	}
	code := make([]byte, end - first, context.temp_allocator)
	at := rawptr(uintptr(debuggee.base + u64(first)))
	read := win.ReadProcessMemory(debuggee.process, at, raw_data(code), uint(len(code)), nil)
	if root {
		if !read { return .Cannot_Set_Breakpoints }
		d.code, d.first = slice.clone(code, context.temp_allocator), first
		whole: bool
		d.trace.branches, d.trace.landings, d.trace.undecoded, whole = find_branches(d.points, d.procedures, code, first, d.allocator)
		if !whole { return .Cannot_Decode }
		for point, i in d.points {
			run := code[point.rva - first:][:point.size]
			d.trace.trap[i] = len(run) == 2 && run[0] == 0x0F && run[1] == 0x0B
		}
		for &branch in d.trace.branches { branch.watch = jump_state(branch, d.points, d.trace^).counts - branch.alone }
		placed: bool
		d.stubs_rva, placed = place_stubs(d, debuggee, uint(stubs_size(d.trace.branches)), true)
		if placed { move(d) }
		debuggee.moved = len(d.moves) > 0
	} else {
		if .Read_Child_Code in d.faults { read = false }
		if !read || !slice.equal(code, d.code) { return .None }
		_, debuggee.moved = place_stubs(d, debuggee, uint(len(d.stubs)), false)
	}
	debuggee.ours = true
	stubs := slice.clone(d.stubs, context.temp_allocator) if debuggee.moved else nil
	moves := d.moves if debuggee.moved else nil
	for point in d.points { set_breakpoint(d, code, stubs, moves, point.rva) }
	for branch in d.trace.branches {
		// A moved jump has none of its own: its ways' JMPs are landings.
		if branch.watch != {} && (branch.moving == {} || !debuggee.moved) { set_breakpoint(d, code, stubs, moves, branch.rva) }
	}
	for landing in d.trace.landings { set_breakpoint(d, code, stubs, moves, landing.rva) }
	patch_moves(moves, d.trace.branches, code, first)

	stubs_at := rawptr(uintptr(debuggee.base + u64(d.stubs_rva)))
	code_written := bool(win.WriteProcessMemory(debuggee.process, at, raw_data(code), uint(len(code)), nil))
	stubs_written := len(stubs) == 0 || bool(win.WriteProcessMemory(debuggee.process, stubs_at, raw_data(stubs), uint(len(stubs)), nil))
	if .Write_Code in d.faults { code_written = false }
	if .Write_Stubs in d.faults { stubs_written = false }
	if !code_written || !stubs_written { return .Cannot_Set_Breakpoints }
	FlushInstructionCache(debuggee.process, at, uint(len(code)))
	FlushInstructionCache(debuggee.process, stubs_at, uint(len(stubs)))
	return .None
}

// Moves the traced program's jumps that watch a way and can be moved into its
// stubs: the moves, the stubs' code, and the landings of the ways they watch.
// Those follow the image's, in order, as the stubs lie above the image.
// move_branches' ok is not looked at, as it cannot be false here: the stubs
// end within STUBS_REACH (1 GiB) of the image's base (pick_place), above the
// code, and every address a moved instruction names is in the image, so no
// distance between the stubs and the image comes near 2 GiB. Were one past
// it, move_branches would give no moves, and each jump would keep a
// breakpoint of its own, which counts the same.
@(private = "file")
move :: proc(d: ^Debugger) {
	moved: []Landing
	d.moves, d.stubs, moved, _ = move_branches(d.trace.branches, d.code, d.first, d.stubs_rva, d.allocator)
	landings := make([dynamic]Landing, 0, len(d.trace.landings) + len(moved), d.allocator)
	append(&landings, ..d.trace.landings)
	append(&landings, ..moved)
	delete(d.trace.landings, d.allocator)
	delete(moved, d.allocator)
	d.trace.landings = landings[:]
}

// Puts an INT3 where the breakpoint for rva goes: on a JMP of a way in the
// stubs; on the copy of the instruction at rva in the stubs when it is moved;
// else at rva in code, unless it is a JMP of a way and the debuggee has no
// stubs.
@(private = "file")
set_breakpoint :: proc(d: ^Debugger, code, stubs: []byte, moves: []Move, rva: u32) {
	if rva - d.stubs_rva < u32(len(stubs)) {
		stubs[rva - d.stubs_rva] = INT3
	} else if copy_rva, moved := to_stubs(moves, d.trace.branches, rva); moved {
		stubs[copy_rva - d.stubs_rva] = INT3
	} else if rva - d.first < u32(len(code)) {
		code[rva - d.first] = INT3
	}
}

// Reserves size bytes for the stubs in debuggee, executable: for the traced
// program in the first place above its image where they fit (pick_place),
// for a program it starts at the same rva. Size 0 places none. The address
// space is read up to STUBS_REACH, whether or not a query fails.
@(private = "file")
place_stubs :: proc(d: ^Debugger, debuggee: ^Debuggee, size: uint, root: bool) -> (rva: u32, ok: bool) {
	rva = d.stubs_rva
	if root {
		regions := make([dynamic]Region, context.temp_allocator)
		for at := debuggee.base; at - debuggee.base < STUBS_REACH; {
			info: win.MEMORY_BASIC_INFORMATION
			win.VirtualQueryEx(debuggee.process, rawptr(uintptr(at)), &info, size_of(info))
			region := Region{u64(uintptr(info.BaseAddress)), u64(info.RegionSize), info.State == win.MEM_FREE}
			append(&regions, region)
			at = max(at + PAGE_SIZE, region.base + region.size)
		}
		rva = pick_place(regions[:], debuggee.base, u64(size))
	}
	at := rawptr(uintptr(debuggee.base + u64(rva)))
	got := win.VirtualAllocEx(debuggee.process, at, size, win.MEM_RESERVE | win.MEM_COMMIT, win.PAGE_EXECUTE_READWRITE)
	if (Fault.Place_Stubs if root else Fault.Place_Child_Stubs) in d.faults { got = nil }
	return rva, got == at
}

@(private = "file")
PAGE_SIZE :: 0x1000

// Puts the instructions of the move whose stubs hold rva back in debuggee's
// image (put_back), and the thread that faulted at rva onto the instruction
// it stands for there. The jump then keeps a breakpoint of its own in this
// program until it has gone each way it watches; the stubs stay, for the
// threads that are in them.
@(private = "file")
put_back_move :: proc(d: ^Debugger, debuggee: ^Debuggee, thread_id: u32, rva, stands_for: u32) -> bool {
	move := d.moves[move_holding(d.moves, rva)]
	bytes := put_back(move, d.trace.branches, d.points, d.trace.hit, d.trace.landings, d.code, d.first, context.temp_allocator)
	at := rawptr(uintptr(debuggee.base + u64(move.from)))
	written := win.WriteProcessMemory(debuggee.process, at, raw_data(bytes), uint(len(bytes)), nil)
	if .Put_Back_Code in d.faults { written = false }
	if !written { return false }
	FlushInstructionCache(debuggee.process, at, uint(len(bytes)))
	registers: Aligned_Context
	thread, read := read_registers(d, debuggee, thread_id, &registers, .Put_Back_Registers)
	if !read { return false }
	registers.Rip = debuggee.base + u64(stands_for)
	return bool(win.SetThreadContext(thread, &registers.c))
}

// Reads the RIP, RSP and flags (CONTEXT_CONTROL) of debuggee's thread
// thread_id into registers, with the thread's handle from its create event,
// which comes before every other event of it. With fault, the thread is
// looked up as 0, which no thread is, so its handle is missing and the read
// fails: how the tests make that fail.
@(private = "file")
read_registers :: proc(d: ^Debugger, debuggee: ^Debuggee, thread_id: u32, registers: ^Aligned_Context, fault: Fault) -> (thread: win.HANDLE, ok: bool) {
	thread = debuggee.threads[0 if fault in d.faults else thread_id]
	registers.c.ContextFlags = CONTEXT_CONTROL
	return thread, bool(win.GetThreadContext(thread, &registers.c))
}

// Moves the thread stopped at address on. Where a run starts it goes on
// there, with the clean byte back. At a conditional jump it goes where the
// jump would by its flags, and the breakpoint stays until the jump has gone
// each way it watches.
@(private = "file")
go_on :: proc(d: ^Debugger, debuggee: ^Debuggee, thread_id: u32, address: u64, clean: byte, here: []Branch) -> bool {
	registers: Aligned_Context
	thread, read := read_registers(d, debuggee, thread_id, &registers, .Read_Registers)
	if !read { return false }
	registers.Rip = address
	restore := true
	for &jump in here {
		next := address + u64(jump.length)
		jumped := jumps(jump.condition, u64(registers.EFlags))
		jump.went += Ways{.Jumped} if jumped else Ways{.Fell}
		registers.Rip = next + u64(i64(jump.offset)) if jumped else next
		restore = jump.watch <= jump.went
	}
	if restore {
		at := rawptr(uintptr(address))
		original := clean
		restored := win.WriteProcessMemory(debuggee.process, at, &original, 1, nil)
		if .Restore_Code in d.faults { restored = false }
		if !restored { return false }
		FlushInstructionCache(debuggee.process, at, 1)
	}
	written := win.SetThreadContext(thread, &registers.c)
	if .Write_Registers in d.faults { written = false }
	return bool(written)
}
