// Runs a program under the Windows debug API with a one-time breakpoint (an
// INT3 byte) on given addresses of its image, and records which were reached.
// Each breakpoint puts its byte back the first time it is reached, so a line
// costs one stop however often it runs. The programs it starts are debugged
// too, and those that run the same image get the same breakpoints: the tests
// run aasm itself as a program. Everything runs hidden, in a job (src/process).
package cover

import "core:os"
import "core:slice"
import win "core:sys/windows"
import "core:time"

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
INT3 :: 0xCC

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
	original:     []byte, // the byte under each breakpoint
	threads:      map[u32]win.HANDLE,
	loader_break: bool, // the loader's own breakpoint was passed
}

@(private = "file")
Debugger :: struct {
	root:      u32, // the traced program's process id
	code:      []byte, // its code from the first breakpoint to the end of the last run
	points:    []Breakpoint,
	trace:     ^Trace,
	debuggees: map[u32]^Debuggee,
	exited:    bool, // the traced program ended
	faults:    Faults,
}

// Runs command with a one-time breakpoint at each of points (by rva, each once)
// of its image, and stops it after timeout_ms, however many debug events it
// makes. faults are the calls made to fail, for the tests.
trace :: proc(command: []string, points: []Breakpoint, timeout_ms: u32, allocator := context.allocator, faults := Faults{}) -> (result: Trace, err: Trace_Error) {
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
		trace     = &result,
		debuggees = make(map[u32]^Debuggee, context.temp_allocator),
		faults    = faults,
	}
	deadline := time.tick_add(time.tick_now(), time.Duration(timeout_ms) * time.Millisecond)
	grace := time.tick_add(deadline, process.GRACE_MS * time.Millisecond)
	for !d.exited && err == .None {
		now := time.tick_now()
		if !result.timed_out && time.tick_diff(now, deadline) <= 0 {
			result.timed_out = true
			win.TerminateProcess(child.process, 1)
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
	result.output, read_err = process.output(child, allocator)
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

// A breakpoint of ours goes on where it stopped, once its byte is back. The
// loader's first breakpoint goes on too. Any other exception goes to the
// program, and one the traced program does not handle is its crash; a crash
// of a program it started is for it to see.
@(private = "file")
exception :: proc(d: ^Debugger, debuggee: ^Debuggee, event: ^Debug_Event) -> (status: u32, err: Trace_Error) {
	record := event.exception.record
	address := u64(uintptr(record.ExceptionAddress))
	rva, in_image := rva_of(debuggee.base, address)
	if record.ExceptionCode == EXCEPTION_BREAKPOINT {
		index, found := find(d.points, rva)
		if debuggee.ours && in_image && found {
			d.trace.hit[index] = true
			// Code that holds an INT3 of its own stops there as it would without us.
			if debuggee.original[index] != INT3 {
				if !resume_at(debuggee, event.thread_id, address, debuggee.original[index], d.faults) { return DBG_CONTINUE, .Cannot_Resume }
				return DBG_CONTINUE, .None
			}
		} else if !debuggee.loader_break {
			debuggee.loader_break = true
			return DBG_CONTINUE, .None
		}
	}
	if event.exception.first_chance == 0 && event.process_id == d.root {
		d.trace.crashed = true
		d.trace.crash = Crash{record.ExceptionCode, address, rva, in_image}
	}
	return DBG_EXCEPTION_NOT_HANDLED, .None
}

@(private = "file")
rva_of :: proc(base, address: u64) -> (rva: u32, ok: bool) {
	if address < base || address - base > u64(max(u32)) { return }
	return u32(address - base), true
}

// Puts the breakpoints in, from one read and one write of the code their runs
// span, and finds the runs that are a lone UD2. The traced program's code is
// kept; a program it starts gets the breakpoints only when its code there is
// the same, that is when it runs the same image.
@(private = "file")
insert :: proc(d: ^Debugger, debuggee: ^Debuggee, root: bool) -> Trace_Error {
	if len(d.points) == 0 { return .None }
	first, end := d.points[0].rva, d.points[0].rva
	for point in d.points { end = max(end, point.rva + max(point.size, 1)) }
	code := make([]byte, end - first, context.temp_allocator)
	at := rawptr(uintptr(debuggee.base + u64(first)))
	read := win.ReadProcessMemory(debuggee.process, at, raw_data(code), uint(len(code)), nil)
	if root {
		if !read { return .Cannot_Set_Breakpoints }
		d.code = slice.clone(code, context.temp_allocator)
	} else if !read || !slice.equal(code, d.code) {
		return .None
	}
	debuggee.ours = true
	debuggee.original = make([]byte, len(d.points), context.temp_allocator)
	for point, i in d.points {
		run := code[point.rva - first:][:point.size]
		d.trace.trap[i] = len(run) == 2 && run[0] == 0x0F && run[1] == 0x0B
		debuggee.original[i] = code[point.rva - first]
		code[point.rva - first] = INT3
	}
	if .Write_Code in d.faults || !win.WriteProcessMemory(debuggee.process, at, raw_data(code), uint(len(code)), nil) { return .Cannot_Set_Breakpoints }
	FlushInstructionCache(debuggee.process, at, uint(len(code)))
	return .None
}

// Puts the code's byte back and moves the thread back onto it.
@(private = "file")
resume_at :: proc(debuggee: ^Debuggee, thread_id: u32, address: u64, original: byte, faults: Faults) -> bool {
	at := rawptr(uintptr(address))
	restored := original
	if .Restore_Code in faults || !win.WriteProcessMemory(debuggee.process, at, &restored, 1, nil) { return false }
	FlushInstructionCache(debuggee.process, at, 1)
	thread := debuggee.threads[thread_id]
	registers := Aligned_Context{c = {ContextFlags = CONTEXT_CONTROL}}
	if .Read_Registers in faults || !win.GetThreadContext(thread, &registers.c) { return false }
	registers.Rip = address
	return .Write_Registers not_in faults && bool(win.SetThreadContext(thread, &registers.c))
}
