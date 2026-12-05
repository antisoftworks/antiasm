// Runs a program for a test: hidden (CREATE_NO_WINDOW), its output captured,
// stopped with every program it started when the time runs out.
package testing

import "core:os"
import "core:strings"
import win "core:sys/windows"

Result :: struct {
	code:      int,
	output:    string, // stdout and stderr, in the order written
	timed_out: bool,
}

@(private)
JOB_LIMIT_KILL_ON_CLOSE :: 0x00002000
@(private)
JOB_EXTENDED_LIMIT_INFORMATION :: 9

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
@(private)
command_line :: proc(command: []string) -> string {
	b: [dynamic]byte
	b.allocator = context.temp_allocator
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

// ok is false when the program could not be started.
run_program :: proc(command: []string, timeout_ms: u32, allocator := context.allocator) -> (result: Result, ok: bool) {
	temp := os.temp_dir(context.temp_allocator) or_else "."
	capture, create_err := os.create_temp_file(temp, "aasm-*.out")
	if create_err != nil { return }
	capture_path := strings.clone(os.name(capture), context.temp_allocator)
	// Closed before it is removed: Windows keeps an open file.
	defer {
		os.close(capture)
		os.remove(capture_path)
	}

	handle := win.HANDLE(os.fd(capture))
	win.SetHandleInformation(handle, win.HANDLE_FLAG_INHERIT, win.HANDLE_FLAG_INHERIT)

	job := CreateJobObjectW(nil, nil)
	if job == nil { return }
	defer win.CloseHandle(job) // ends anything still running in it
	limits := Job_Extended_Limits{basic = {flags = JOB_LIMIT_KILL_ON_CLOSE}}
	if !SetInformationJobObject(job, JOB_EXTENDED_LIMIT_INFORMATION, &limits, size_of(limits)) { return }

	startup := win.STARTUPINFOW{
		cb         = size_of(win.STARTUPINFOW),
		dwFlags    = win.STARTF_USESTDHANDLES,
		hStdOutput = handle,
		hStdError  = handle,
	}
	process: win.PROCESS_INFORMATION
	line := win.utf8_to_wstring(command_line(command), context.temp_allocator)
	started := win.CreateProcessW(
		nil, line, nil, nil, true,
		win.CREATE_NO_WINDOW | win.CREATE_SUSPENDED,
		nil, nil, &startup, &process,
	)
	if !started { return }
	defer {
		win.CloseHandle(process.hThread)
		win.CloseHandle(process.hProcess)
	}
	if !AssignProcessToJobObject(job, process.hProcess) {
		win.TerminateProcess(process.hProcess, 1) // never run outside the job
		return
	}
	win.ResumeThread(process.hThread)

	if win.WaitForSingleObject(process.hProcess, timeout_ms) != win.WAIT_OBJECT_0 {
		result.timed_out = true
		win.TerminateProcess(process.hProcess, 1)
		win.WaitForSingleObject(process.hProcess, 5000)
	}
	code: win.DWORD
	win.GetExitCodeProcess(process.hProcess, &code)
	result.code = int(i32(code))

	data, read_err := os.read_entire_file(capture_path, allocator)
	if read_err == nil { result.output = string(data) }
	return result, true
}
