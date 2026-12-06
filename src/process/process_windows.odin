// Runs a program hidden (CREATE_NO_WINDOW), inside a job that ends it and
// everything it started, with its stdout and stderr captured. The tests,
// the cached builds and `aasm cover`'s debugger start programs this way.
package process

import "core:os"
import "core:strings"
import win "core:sys/windows"

Result :: struct {
	code:      int,
	output:    string, // stdout and stderr, in the order written
	timed_out: bool,
}

// A program started suspended, not yet running. close ends it if it still runs.
Child :: struct {
	process, thread: win.HANDLE,
	id:              u32,
	job:             win.HANDLE,
	capture:         ^os.File,
	capture_path:    string,
}

@(private)
JOB_LIMIT_KILL_ON_CLOSE :: 0x00002000
@(private)
JOB_EXTENDED_LIMIT_INFORMATION :: 9
// How long a stopped program has to go.
GRACE_MS :: 5000

@(private)
Job_Basic_Limits :: struct {
	per_process_time, per_job_time: i64,
	flags:                          u32,
	min_working_set:                uint,
	max_working_set:                uint,
	active_process_limit:           u32,
	affinity:                       uint,
	priority_class:                 u32,
	scheduling_class:               u32,
}

@(private)
Job_Extended_Limits :: struct {
	basic:               Job_Basic_Limits,
	io_counters:         [6]u64,
	process_memory:      uint,
	job_memory:          uint,
	peak_process_memory: uint,
	peak_job_memory:     uint,
}

foreign import kernel32 "system:Kernel32.lib"

@(private, default_calling_convention = "system")
foreign kernel32 {
	CreateJobObjectW         :: proc(attributes: rawptr, name: cstring16) -> win.HANDLE ---
	SetInformationJobObject  :: proc(job: win.HANDLE, class: i32, info: rawptr, length: u32) -> win.BOOL ---
	AssignProcessToJobObject :: proc(job, process: win.HANDLE) -> win.BOOL ---
}

// The command line as the C runtime splits it again.
command_line :: proc(command: []string, allocator := context.allocator) -> string {
	b := make([dynamic]byte, allocator)
	for arg, i in command {
		if i > 0 { append(&b, ' ') }
		append(&b, '"')
		slashes := 0
		for c in transmute([]byte)arg {
			if c == '\\' {
				slashes += 1
			} else {
				if c == '"' {
					for _ in 0 ..= slashes { append(&b, '\\') }
				}
				slashes = 0
			}
			append(&b, c)
		}
		for _ in 0 ..< slashes { append(&b, '\\') }
		append(&b, '"')
	}
	return string(b[:])
}

// Starts command suspended in its job; debug makes this thread its debugger
// (DEBUG_ONLY_THIS_PROCESS), so the programs it starts are not debugged.
// ok is false when it could not be started.
start :: proc(command: []string, debug: bool) -> (child: Child, ok: bool) {
	temp := os.temp_dir(context.temp_allocator) or_else "."
	capture, create_err := os.create_temp_file(temp, "aasm-*.out")
	if create_err != nil { return }
	child.capture = capture
	child.capture_path = strings.clone(os.name(capture), context.temp_allocator)

	handle := win.HANDLE(os.fd(capture))
	win.SetHandleInformation(handle, win.HANDLE_FLAG_INHERIT, win.HANDLE_FLAG_INHERIT)

	child.job = CreateJobObjectW(nil, nil)
	limits := Job_Extended_Limits{basic = {flags = JOB_LIMIT_KILL_ON_CLOSE}}
	if child.job == nil || !SetInformationJobObject(child.job, JOB_EXTENDED_LIMIT_INFORMATION, &limits, size_of(limits)) {
		close(&child)
		return
	}

	startup := win.STARTUPINFOW{
		cb         = size_of(win.STARTUPINFOW),
		dwFlags    = win.STARTF_USESTDHANDLES,
		hStdOutput = handle,
		hStdError  = handle,
	}
	flags: win.DWORD = win.CREATE_NO_WINDOW | win.CREATE_SUSPENDED
	if debug { flags |= win.DEBUG_ONLY_THIS_PROCESS }
	info: win.PROCESS_INFORMATION
	line := win.utf8_to_wstring(command_line(command, context.temp_allocator), context.temp_allocator)
	if !win.CreateProcessW(nil, line, nil, nil, true, flags, nil, nil, &startup, &info) {
		close(&child)
		return
	}
	child.process, child.thread, child.id = info.hProcess, info.hThread, info.dwProcessId
	// Never run outside the job.
	if !AssignProcessToJobObject(child.job, child.process) {
		win.TerminateProcess(child.process, 1)
		close(&child)
		return
	}
	return child, true
}

// What the program wrote, read after it has ended.
output :: proc(child: Child, allocator := context.allocator) -> string {
	data, err := os.read_entire_file(child.capture_path, allocator)
	if err != nil { return "" }
	return string(data)
}

// Ends the program if it still runs, with everything it started, and removes
// its capture.
close :: proc(child: ^Child) {
	if child.thread != nil { win.CloseHandle(child.thread) }
	if child.process != nil { win.CloseHandle(child.process) }
	if child.job != nil { win.CloseHandle(child.job) }
	// Closed before it is removed: Windows keeps an open file.
	if child.capture != nil {
		os.close(child.capture)
		os.remove(child.capture_path)
	}
	child^ = {}
}

// Runs command to its end or until timeout_ms, when it is stopped. ok is
// false when it could not be started.
run :: proc(command: []string, timeout_ms: u32, allocator := context.allocator) -> (result: Result, ok: bool) {
	child := start(command, false) or_return
	defer close(&child)
	win.ResumeThread(child.thread)

	if win.WaitForSingleObject(child.process, timeout_ms) != win.WAIT_OBJECT_0 {
		result.timed_out = true
		win.TerminateProcess(child.process, 1)
		win.WaitForSingleObject(child.process, GRACE_MS)
	}
	code: win.DWORD
	win.GetExitCodeProcess(child.process, &code)
	result.code = int(i32(code))
	result.output = output(child, allocator)
	return result, true
}
