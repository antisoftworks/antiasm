// `aasm cover [FILTER]` (docs/QUALITY.md): builds aasm at -debug -o:minimal,
// runs `aasm test FILTER` with it under the debugger, and reports which lines
// of the counted files ran.
package cover

import "core:fmt"
import "core:io"
import "core:os"
import "core:path/slashpath"
import "core:strconv"
import "core:strings"

import "../debug/pdb"
import "../toolchain"

// The exit codes of `aasm cover`, as of `aasm test`.
EXIT_OK :: 0
EXIT_FAILED :: 1
EXIT_USAGE :: 2

// How long the tests may run under the debugger.
TIMEOUT_MS :: 10 * 60 * 1000

Options :: struct {
	filter:  string,
	json:    bool,
	budget:  int, // bytes; 0 for no limit
	files:   []string, // what counts: paths from the root, with forward slashes
	changed: string, // the sources before a change: only its lines count; "" for all
	root:    string,
	build:   string, // the folder of the debug build
}

// The options of args, or what is wrong with them.
parse_arguments :: proc(args: []string) -> (options: Options, problem: string) {
	options.budget = DEFAULT_BUDGET
	options.root = "."
	files := make([dynamic]string, context.temp_allocator)
	filtered := false
	for i := 0; i < len(args); i += 1 {
		switch a := args[i]; {
		case a == "--json":
			options.json = true
		case a == "--budget" || a == "--files" || a == "--changed" || a == "--root":
			if i + 1 >= len(args) { return {}, fmt.tprintf("%s needs a value", a) }
			i += 1
			switch value := args[i]; a {
			case "--budget":
				budget, ok := strconv.parse_int(value, 10)
				if !ok || budget < 0 { return {}, fmt.tprintf("--budget takes a number of bytes, not %q", value) }
				options.budget = budget
			case "--files":
				path := slashpath.clean(forward(value), context.temp_allocator)
				if path == "." || path == ".." || strings.has_prefix(path, "../") || slashpath.is_abs(path) || strings.contains_rune(path, ':') {
					return {}, fmt.tprintf("--files takes a file or folder under the root, such as src/cover, not %q", value)
				}
				append(&files, path)
			case "--changed":
				options.changed = value
			case:
				options.root = value
			}
		case strings.has_prefix(a, "-"):
			return {}, fmt.tprintf("unknown option %q (aasm help)", a)
		case filtered:
			return {}, "aasm cover takes one filter"
		case:
			options.filter, filtered = a, true
		}
	}
	if len(files) == 0 { append(&files, "src", "cmd") }
	options.files = files[:]
	return
}

command :: proc(args: []string, pin: toolchain.Pin, out, errors: io.Writer) -> int {
	options, problem := parse_arguments(args)
	if problem != "" { return complain(errors, EXIT_USAGE, problem) }
	root, found := toolchain.find_root(options.root, context.temp_allocator)
	if !found { return complain(errors, EXIT_USAGE, fmt.tprintf("no toolchain.lock in %s or above it (--root DIR)", options.root)) }
	options.root = root
	options.build = toolchain.path_of(root, "build", "cover")
	if options.changed != "" {
		if options.changed, problem = find_base(root, options.changed); problem != "" { return complain(errors, EXIT_USAGE, problem) }
	}
	return measure(options, pin, out, errors)
}

// The folder of --changed. It must be another copy of the repository: against
// the repository itself nothing has changed, and every change would pass.
@(private = "file")
find_base :: proc(root, value: string) -> (base, problem: string) {
	absolute, err := os.get_absolute_path(value, context.temp_allocator)
	if err != nil || !os.is_file(toolchain.path_of(absolute, "toolchain.lock")) {
		return "", fmt.tprintf("--changed takes a copy of the repository as it was before the change, and there is no toolchain.lock in %q", value)
	}
	if strings.equal_fold(forward(absolute), forward(root)) { return "", fmt.tprintf("--changed %q is this repository, not a copy from before the change", value) }
	return absolute, ""
}

// The markers are checked first, then aasm is built and its tests run.
measure :: proc(options: Options, pin: toolchain.Pin, out, errors: io.Writer) -> int {
	exclusions := make(map[string][]Exclusion, context.temp_allocator)
	for path in options.files {
		full := toolchain.path_of(options.root, path)
		if !os.exists(full) { return complain(errors, EXIT_USAGE, fmt.tprintf("--files %s: there is no such file or folder in %s", path, options.root)) }
		if problem := scan_path(options.root, full, &exclusions); problem != "" { return complain(errors, EXIT_FAILED, problem) }
	}

	exe, problem := build_aasm(options, pin)
	if problem != "" { return complain(errors, EXIT_FAILED, problem) }
	table, err := pdb.read_file(toolchain.path_of(options.build, "aasm.pdb"), context.temp_allocator)
	if err.kind != .None { return complain(errors, EXIT_FAILED, pdb.describe(err, context.temp_allocator)) }

	chosen := choose(table.files, options.root, options.files)
	changed: Changed
	if options.changed != "" {
		if changed, problem = read_changes(options.root, options.changed, chosen); problem != "" { return complain(errors, EXIT_FAILED, problem) }
	}
	points := breakpoints(table, chosen)
	procedures := procedures_of(table.ranges, points)
	tests := []string{exe, "test", options.filter, "--root", options.root}
	result, trace_err := trace(tests, points, procedures, TIMEOUT_MS, context.temp_allocator)
	if trace_err != .None { return complain(errors, EXIT_FAILED, trace_problem(trace_err, result, table, chosen)) }

	report := collect(line_states(table, chosen, points, result), exclusions, result, table, chosen, changed, BRANCHES_OWED[:])
	if options.json {
		write_json(out, report, options.budget)
	} else {
		write_text(out, report, options.budget)
	}
	return exit_status(report)
}

@(private = "file")
complain :: proc(errors: io.Writer, code: int, message: string) -> int {
	fmt.wprintfln(errors, "aasm: %s", message)
	return code
}

// The markers of every .odin file at or under path, by their path from root.
@(private = "file")
scan_path :: proc(root, path: string, exclusions: ^map[string][]Exclusion) -> (problem: string) {
	if os.is_directory(path) {
		entries, err := os.read_all_directory_by_path(path, context.temp_allocator)
		if err != nil { return fmt.tprintf("cannot read %s: %v", path, err) }
		for entry in entries {
			if problem = scan_path(root, entry.fullpath, exclusions); problem != "" { return }
		}
		return
	}
	if !strings.has_suffix(path, ".odin") { return }
	source, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil { return fmt.tprintf("cannot read %s: %v", path, err) }
	relative := forward(path)[len(root) + 1:]
	found, marker := scan_markers(string(source), context.temp_allocator)
	if marker.message != "" { return fmt.tprintf("%s:%d: %s", relative, marker.line, marker.message) }
	exclusions[relative] = found
	return
}

// cmd/aasm at -debug -o:minimal in options.build, again only when a source of
// src/ or cmd/, toolchain.lock or the compiler changed.
@(private = "file")
build_aasm :: proc(options: Options, pin: toolchain.Pin) -> (exe, problem: string) {
	compiler, compiler_sha256: string
	if compiler, compiler_sha256, problem = toolchain.compiler(pin); problem != "" { return }
	// Made only when it is not there: an existing folder is an error of
	// make_directory_all on some systems and not on others.
	if !os.is_directory(options.build) {
		if err := os.make_directory_all(options.build); err != nil { return "", fmt.tprintf("cannot make %s: %v", options.build, err) }
	}
	lock_path := toolchain.path_of(options.root, "toolchain.lock")
	lock, err := os.read_entire_file(lock_path, context.temp_allocator)
	if err != nil { return "", fmt.tprintf("cannot read %s: %v", lock_path, err) }

	folders := make([dynamic]string, context.temp_allocator)
	source_folders(toolchain.path_of(options.root, "src"), &folders)
	source_folders(toolchain.path_of(options.root, "cmd"), &folders)
	key := fmt.tprintf("%s -debug -o:minimal %s", compiler_sha256, toolchain.sha256_hex(lock))

	exe = toolchain.path_of(options.build, "aasm.exe")
	os.unset_env("ODIN_ROOT") // the compiler reads base and core from its own folder
	build := []string{compiler, "build", toolchain.path_of(options.root, "cmd", "aasm"), "-debug", "-o:minimal", fmt.tprintf("-out:%s", exe)}
	return exe, toolchain.build(build, exe, toolchain.digest(key, folders[:]))
}

// folder and every folder under it.
@(private = "file")
source_folders :: proc(folder: string, folders: ^[dynamic]string) {
	append(folders, folder)
	entries, _ := os.read_all_directory_by_path(folder, context.temp_allocator) // one that cannot be read fails the build
	for entry in entries {
		if entry.type == .Directory { source_folders(entry.fullpath, folders) }
	}
}
