// A source file built into a folder of its own and run there, hidden, with a
// deadline and a bound on what is kept of its output.
package engine

import "core:fmt"
import "core:os"
import "core:path/filepath"

import "../process"

DEFAULT_TIMEOUT_MS :: 30_000
DEFAULT_BUDGET :: 1024

Ran :: struct {
	built:   Built,
	problem: string, // why there is no folder to build in
	read:    bool, // what the program wrote was read
	left:    string, // why the folder is still there
	result:  process.Result,
}

// Builds the file at path and runs the program until it ends or timeout_ms
// passes. budget is the most bytes of its output kept, 0 for all. temp is
// where the program's folder is made, "" for the system's place.
run :: proc(path, file: string, timeout_ms: u32, budget: int, temp := "", allocator := context.allocator) -> (ran: Ran) {
	context.allocator = allocator
	folder, err := os.make_directory_temp(temp, "aasm-run-*", allocator)
	if err != nil {
		ran.problem = fmt.aprintf("cannot make a folder to build in: %s", os.error_string(err))
		return
	}
	name := default_output(filepath.base(file))
	exe, _ := os.join_path({folder, name}, allocator)
	ran.built = build(path, file, exe)
	if ran.built.sha256 != "" { ran.result, ran.read = process.run({exe}, timeout_ms, allocator, "", budget if budget > 0 else -1) }
	ran.left = remove_folder(folder)
	return
}

// Removes folder with all in it; why not, when it is still there.
remove_folder :: proc(folder: string, allocator := context.allocator) -> string {
	if err := os.remove_all(folder); err != nil { return fmt.aprintf("cannot remove %s: %s", folder, os.error_string(err), allocator = allocator) }
	return ""
}
