// The program of the coverage tests (src/testing/suite_cover.odin). They
// build it at -debug -o:minimal and run it under `aasm cover`'s debugger.
//
// Each line that has code in the line table is marked, and only those: run
// with no argument, each line marked "ran" must be reported as run and the
// others as not run, except those under the marker. A line has code where the
// compiler puts it: at -o:minimal a switch's comparisons go to the lines of
// the cases before them, which is why a line that holds code that ran and
// code that did not is not run. Each line with a conditional jump says, after
// its mark, how its jumps went: both ways, never, one way, or "over a trap"
// when one way goes to the trap of a check and only the other counts. The
// switch's comparisons are why the lines of its cases jump. The `if` in
// sum_even picks a value with no jump, and the one in spin never jumps over
// its body. With "child" it starts itself, or with a path the program there,
// with the argument "version" (the default case here) or the one after the
// path, as a second program, and waits for it. With "call" and an address in
// hex it calls that address, where there is no code. With "access" the program writes through a
// nil pointer at the line marked "faults", with "trap" it stops at the line
// marked "traps", with "unwind" it reads through nil in read_flag, in code
// moved into the stubs, and its handler says whether Windows had unwind data
// there, with "hang" it waits for ever, and with "busy" eight
// threads start threads for ever, a stream of debug events.
package known

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strconv"
import win "core:sys/windows"

// Called on a second thread, so its breakpoints are reached there.
sum_even :: proc "contextless" (n: int) -> int { // ran
	total := 0
	for i in 0 ..< n { // ran, jumps both ways
		if i % 2 == 0 { // ran
			total += i
		}
	} // ran
	return total // ran
}

on_thread :: proc "system" (parameter: rawptr) -> win.DWORD { // ran
	value := (^int)(parameter)
	// The division has a check, and the check's trap does not run.
	value^ = sum_even(value^) / value^ // ran, jumps over a trap
	return 0 // ran
}

// Its early return is not taken. The returns have no code of their own at
// -o:minimal, and the deferred statement has a copy at each: the one at the
// early return does not run, and so neither does the defer's line.
calls: int

counted :: proc(n: int) -> int { // ran
	defer calls += 1 // not run
	if n < 0 { // ran, jumps one way
		return 0
	}
	return n
}

// Its `if` never jumps over its body, the way that lands where the body ends
// too. The tests count how often the program stops for it: once with the
// jump moved into the stubs, on every pass without them.
SPINS :: 5000
always := true
spins: int

spin :: proc(n: int) { // ran
	for _ in 0 ..< n { // ran, jumps both ways
		if intrinsics.volatile_load(&always) { // ran, jumps one way
			spins += 1 // ran
		}
	} // ran
} // ran

// Its jumps come between the calls that compare strings, with no room around
// them for a JMP: they cannot move into the stubs and keep breakpoints of
// their own, the stubs placed or not.
named: int

count_named :: proc(names: []string) { // ran
	for name in names { // ran, jumps both ways
		if name == "a" || name == "" || name == "." { // ran, jumps both ways
			named += 1 // ran
		}
	} // ran
} // ran

// Only the argument "busy" starts them: eight threads that each start threads
// for ever, so a debug event always waits.
idle :: proc "system" (parameter: rawptr) -> win.DWORD { return 0 } // not run

churn :: proc "system" (parameter: rawptr) -> win.DWORD { // not run
	// The loop's jump back is on its closing brace.
	for { // not run
		thread := win.CreateThread(nil, 0, idle, nil, 0, nil) // not run
		win.WaitForSingleObject(thread, win.INFINITE) // not run
		win.CloseHandle(thread) // not run
	} // not run
}

// Only the argument "unwind" calls them. read_flag reads through nil, and the
// read moves into the stubs with the jump after it, as spin's does. The
// handler sees the fault first and exits with 3 when Windows has unwind data
// where it happened, 4 when it has none: none would be there in the stubs.
foreign import kernel32 "system:Kernel32.lib"
@(default_calling_convention = "system")
foreign kernel32 {
	RtlLookupFunctionEntry :: proc(pc: u64, base: ^u64, history: rawptr) -> rawptr ---
}

read_flag :: proc(flag: ^bool) { // not run
	if intrinsics.volatile_load(flag) { // not run, jumps never
		spins += 1 // not run
	}
	// A call, so that read_flag has a frame, and so unwind data.
	win.GetCurrentProcessId() // not run
} // not run

on_fault :: proc "system" (info: ^win.EXCEPTION_POINTERS) -> win.LONG { // not run
	base: u64 // not run
	entry := RtlLookupFunctionEntry(u64(info.ContextRecord.Rip), &base, nil) // not run
	win.ExitProcess(3 if entry != nil else 4) // not run
}

// Only the argument "other" calls it.
tripled :: proc "contextless" (n: int) -> int {
	return n * 3 // not run
}

main :: proc() { // ran
	mode := os.args[1] if len(os.args) > 1 else "" // ran, jumps one way
	switch mode {
	case "access":
		pointer: ^int
		intrinsics.volatile_store(pointer, 1) // faults, jumps one way
	case "trap":
		intrinsics.debug_trap() // traps, jumps one way
	case "unwind":
		win.AddVectoredExceptionHandler(1, on_fault) // not run
		read_flag(nil) // not run, jumps one way
	case "hang":
		win.WaitForSingleObject(win.GetCurrentProcess(), win.INFINITE) // not run, jumps one way
	case "busy":
		for _ in 0 ..< 8 { win.CreateThread(nil, 0, churn, nil, 0, nil) } // not run, jumps never
		win.WaitForSingleObject(win.GetCurrentProcess(), win.INFINITE) // not run, jumps one way
	case "other":
		fmt.println(tripled(len(mode))) // not run, jumps one way
	case "child":
		// Hidden, with no console window, writing where this program writes.
		startup := win.STARTUPINFOW { // not run
			cb         = size_of(win.STARTUPINFOW),
			dwFlags    = win.STARTF_USESTDHANDLES,
			hStdInput  = win.GetStdHandle(win.STD_INPUT_HANDLE),
			hStdOutput = win.GetStdHandle(win.STD_OUTPUT_HANDLE),
			hStdError  = win.GetStdHandle(win.STD_ERROR_HANDLE),
		}
		child: win.PROCESS_INFORMATION // not run
		program := os.args[2] if len(os.args) > 2 else os.args[0] // not run, jumps never
		argument := os.args[3] if len(os.args) > 3 else "version" // not run, jumps never
		command := win.utf8_to_wstring(fmt.tprintf("\"%s\" %s", program, argument)) // not run
		win.CreateProcessW(nil, command, nil, nil, true, win.CREATE_NO_WINDOW, nil, nil, &startup, &child) // not run
		win.WaitForSingleObject(child.hProcess, win.INFINITE) // not run, jumps one way
	case "call":
		address, _ := strconv.parse_u64_of_base(os.args[2], 16) // not run
		target := transmute(proc "contextless" ())uintptr(address)
		target() // not run, jumps one way
	case:
		value := 10 // ran
		thread := win.CreateThread(nil, 0, on_thread, &value, 0, nil) // ran
		win.WaitForSingleObject(thread, win.INFINITE) // ran
		win.CloseHandle(thread) // ran
		fmt.println("mean", counted(value)) // ran
		spin(SPINS) // ran
		count_named({"a", "b", "", ".", "c"}) // ran
	}
	if mode == "never" { // cover: off (hardware fault)
		fmt.println("never")
	}
} // ran
