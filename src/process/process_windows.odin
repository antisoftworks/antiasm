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
	omitted:   int, // bytes of it past the limit asked for, not read
	timed_out: bool,
	started:   bool, // it ran, whether or not what it wrote can be read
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
// SetErrorMode's flags (winbase.h): no box for a critical error or a crash.
SEM_FAILCRITICALERRORS :: 0x0001
SEM_NOGPFAULTERRORBOX :: 0x0002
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

// ProcThreadAttributeValue(ProcThreadAttributeJobList, input) of the Windows
// SDK (processthreadsapi.h).
@(private)
PROC_THREAD_ATTRIBUTE_JOB_LIST :: 0x0002000D

// Room for a list of one attribute; InitializeProcThreadAttributeList refuses
// one too small, and then nothing starts.
@(private)
Attribute_List :: struct #align (8) {
	bytes: [64]byte,
}

// The calls of start made to fail, for the tests. Each is given what Windows
// refuses, so the call itself fails.
Fault :: enum u8 {
	Create_Job, // making the job: a name in a namespace that is not there
	Limit_Job, // making it end its programs when it is closed: no room for the limits
	List_Attributes, // making the program's list of attributes: no room for it
	Join_Job, // naming the job in that list: no room for its handle
}
Faults :: bit_set[Fault]

foreign import kernel32 "system:Kernel32.lib"

@(private, default_calling_convention = "system")
foreign kernel32 {
	CreateJobObjectW        :: proc(attributes: rawptr, name: cstring16) -> win.HANDLE ---
	SetInformationJobObject :: proc(job: win.HANDLE, class: i32, info: rawptr, length: u32) -> win.BOOL ---
	SetErrorMode            :: proc(mode: u32) -> u32 ---
	GetErrorMode            :: proc() -> u32 ---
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
					// The backslashes before a quote are doubled, and the quote escaped.
					for _ in 0 ..< slashes { append(&b, '\\') }
					append(&b, '\\')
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

// Starts command suspended in its job; debug makes this thread the debugger
// of it and of the programs it starts (DEBUG_PROCESS). It runs in directory,
// or in this program's working folder when that is "".
// ok is false when it could not be started. faults are the calls made to fail,
// for the tests.
start :: proc(command: []string, debug: bool, directory := "", faults := Faults{}) -> (child: Child, ok: bool) {
	// The system's folder for temporary files, which Windows can fail to name
	// ("" with no error).
	temp, temp_err := os.temp_dir(context.temp_allocator)
	if temp_err != nil || temp == "" { return }
	capture, create_err := os.create_temp_file(temp, "aasm-*.out")
	if create_err != nil { return }
	child.capture = capture
	child.capture_path = strings.clone(os.name(capture), context.temp_allocator)

	handle := win.HANDLE(os.fd(capture))
	win.SetHandleInformation(handle, win.HANDLE_FLAG_INHERIT, win.HANDLE_FLAG_INHERIT)

	job_name: cstring16 = win.L(`aasm\no-such-namespace`) if .Create_Job in faults else nil
	child.job = CreateJobObjectW(nil, job_name)
	limits := Job_Extended_Limits{basic = {flags = JOB_LIMIT_KILL_ON_CLOSE}}
	limits_size: u32 = 0 if .Limit_Job in faults else size_of(limits)

	// The program is made inside its job, so it never runs outside it.
	attributes: Attribute_List
	size: uint = 0 if .List_Attributes in faults else size_of(attributes)
	handle_size: uint = 0 if .Join_Job in faults else size_of(win.HANDLE)
	listed := win.InitializeProcThreadAttributeList(&attributes, 1, 0, &size)
	startup := win.STARTUPINFOEXW{
		StartupInfo = {
			cb         = size_of(win.STARTUPINFOEXW),
			dwFlags    = win.STARTF_USESTDHANDLES,
			hStdOutput = handle,
			hStdError  = handle,
		},
		lpAttributeList = &attributes,
	}
	flags: win.DWORD = win.CREATE_NO_WINDOW | win.CREATE_SUSPENDED | win.EXTENDED_STARTUPINFO_PRESENT
	if debug { flags |= win.DEBUG_PROCESS }
	info: win.PROCESS_INFORMATION
	line := win.utf8_to_wstring(command_line(command, context.temp_allocator), context.temp_allocator)
	folder: win.wstring = nil if directory == "" else win.utf8_to_wstring(directory, context.temp_allocator)
	// A program that crashes ends with its code and no error box: it takes the
	// error mode its starter has when it is made, and aasm keeps its own.
	mode := GetErrorMode()
	SetErrorMode(mode | SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX)
	started :=
		child.job != nil &&
		SetInformationJobObject(child.job, JOB_EXTENDED_LIMIT_INFORMATION, &limits, limits_size) &&
		listed &&
		win.UpdateProcThreadAttribute(&attributes, 0, PROC_THREAD_ATTRIBUTE_JOB_LIST, &child.job, handle_size, nil, nil) &&
		win.CreateProcessW(nil, line, nil, nil, true, flags, nil, folder, &startup.StartupInfo, &info)
	// Once the program is made, its list is no longer needed.
	SetErrorMode(mode)
	if listed { win.DeleteProcThreadAttributeList(&attributes) }
	if !started {
		close(&child)
		return
	}
	child.process, child.thread, child.id = info.hProcess, info.hThread, info.dwProcessId
	return child, true
}

// What the program wrote, read after it has ended, from the start of its
// capture: all of it, or its first limit bytes with the count of the rest.
output :: proc(child: Child, allocator := context.allocator, limit := -1) -> (text: string, omitted: int, err: os.Error) {
	size := os.file_size(child.capture) or_return
	kept := int(size) if limit < 0 else min(int(size), limit)
	data := make([]byte, kept, allocator) or_return
	read, read_err := os.read_at(child.capture, data, 0)
	return string(data[:read]), int(size) - read, read_err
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
// false when it could not be started or what it wrote cannot be read.
// At most limit bytes of what it wrote are kept, all of them when limit < 0.
run :: proc(command: []string, timeout_ms: u32, allocator := context.allocator, directory := "", limit := -1) -> (result: Result, ok: bool) {
	child := start(command, false, directory) or_return
	result.started = true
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
	read_err: os.Error
	result.output, result.omitted, read_err = output(child, allocator, limit)
	return result, read_err == nil
}
