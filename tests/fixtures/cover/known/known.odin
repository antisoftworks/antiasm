// The program of the coverage tests (src/testing/suite_cover.odin). They
// build it at -debug -o:minimal and run it under `aasm cover`'s debugger.
//
// Each line that has code in the line table is marked, and only those: run
// with no argument, each line marked "ran" must be reported as run and the
// others as not run, except those under the marker. A line has code where the
// compiler puts it: at -o:minimal a switch's comparisons go to the lines of
// the cases before them, which is why a line that holds code that ran and
// code that did not is not run. With "access" the program writes through a
// nil pointer at the line marked "faults", with "trap" it stops at the line
// marked "traps", with "hang" it waits for ever, and with "busy" eight
// threads start threads for ever, a stream of debug events.
package known

import "base:intrinsics"
import "core:fmt"
import "core:os"
import win "core:sys/windows"

// Called on a second thread, so its breakpoints are reached there.
sum_even :: proc "contextless" (n: int) -> int { // ran
	total := 0
	for i in 0 ..< n { // ran
		if i % 2 == 0 { // ran
			total += i
		}
	} // ran
	return total // ran
}

on_thread :: proc "system" (parameter: rawptr) -> win.DWORD { // ran
	value := (^int)(parameter)
	// The division has a check, and the check's trap does not run.
	value^ = sum_even(value^) / value^ // ran
	return 0 // ran
}

// Its early return is not taken. The returns have no code of their own at
// -o:minimal, and the deferred statement has a copy at each: the one at the
// early return does not run, and so neither does the defer's line.
calls: int

counted :: proc(n: int) -> int { // ran
	defer calls += 1 // not run
	if n < 0 { // ran
		return 0
	}
	return n
}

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

// Only the argument "other" calls it.
tripled :: proc "contextless" (n: int) -> int {
	return n * 3 // not run
}

main :: proc() { // ran
	mode := os.args[1] if len(os.args) > 1 else "" // ran
	switch mode {
	case "access":
		pointer: ^int
		intrinsics.volatile_store(pointer, 1) // faults
	case "trap":
		intrinsics.debug_trap() // traps
	case "hang":
		win.WaitForSingleObject(win.GetCurrentProcess(), win.INFINITE) // not run
	case "busy":
		for _ in 0 ..< 8 { win.CreateThread(nil, 0, churn, nil, 0, nil) } // not run
		win.WaitForSingleObject(win.GetCurrentProcess(), win.INFINITE) // not run
	case "other":
		fmt.println(tripled(len(mode))) // not run
	case:
		value := 10 // ran
		thread := win.CreateThread(nil, 0, on_thread, &value, 0, nil) // ran
		win.WaitForSingleObject(thread, win.INFINITE) // ran
		win.CloseHandle(thread) // ran
		fmt.println("mean", counted(value)) // ran
	}
	if mode == "never" { // cover: off (hardware fault)
		fmt.println("never")
	}
} // ran
