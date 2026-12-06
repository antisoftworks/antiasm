// Building test programs with the locked compiler, again only when their
// sources, the compiler or the flags changed. The ABI probes and the PDB
// tests build this way.
package testing

import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

@(private)
BUILD_TIMEOUT_MS :: 5 * 60 * 1000

// The compiler of toolchain.lock; a program with another hash is not run.
@(private)
locked_compiler :: proc(t: ^T) -> (path: string, ok: bool) {
	entry, has_entry := t.pin.platforms["windows-amd64"]
	if !expect(t, has_entry, "toolchain.lock has no compiler for windows-amd64") { return }
	path = path_of(toolchain_root(context.temp_allocator), entry.exe)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if !expect(t, err == nil, "the locked compiler is missing: %s (rune tools/toolchain.rune fetch, see docs/building.md)", path) { return }
	got := sha256_hex(data)
	if !expect(t, got == entry.exe_sha256, "%s is not the locked compiler\nexpected: %s\nactual:   %s", path, entry.exe_sha256, got) { return }
	return path, true
}

@(private)
path_of :: proc(parts: ..string) -> string {
	joined, _ := os.join_path(parts, context.temp_allocator)
	return joined
}

@(private)
sha256_hex :: proc(data: []byte) -> string {
	sum := hash.hash_bytes(.SHA256, data, context.temp_allocator)
	return string(hex.encode(sum, context.temp_allocator))
}

// One hash over a key and every .odin file of the folders.
@(private)
digest :: proc(key: string, folders: []string) -> string {
	context.allocator = context.temp_allocator // all of it, the directory listing's paths too
	all := strings.builder_make()
	fmt.sbprintln(&all, key)
	for folder in folders {
		files, err := os.read_all_directory_by_path(folder, context.temp_allocator)
		if err != nil { continue } // the build then says what is missing
		slice.sort_by(files, proc(a, b: os.File_Info) -> bool { return a.name < b.name })
		for file in files {
			if !strings.has_suffix(file.name, ".odin") { continue }
			data, _ := os.read_entire_file(file.fullpath, context.temp_allocator)
			fmt.sbprintln(&all, file.name, sha256_hex(data))
		}
	}
	return sha256_hex(all.buf[:])
}

// Builds product unless it was already built from the inputs key names.
@(private)
build_once :: proc(t: ^T, command: []string, product, key: string) -> bool {
	stamp := fmt.tprintf("%s.stamp", product)
	old, err := os.read_entire_file(stamp, context.temp_allocator)
	if err == nil && string(old) == key && os.is_file(product) { return true }
	os.remove(stamp)

	result, ok := run_program(command, BUILD_TIMEOUT_MS, context.temp_allocator)
	if !expect(t, ok, "could not start %s", command[0]) { return false }
	if !expect(t, !result.timed_out && result.code == 0, "building %s failed with %d\n%s", product, result.code, result.output) { return false }
	return expect(t, os.write_entire_file(stamp, key) == nil, "cannot write %s", stamp)
}

// A folder under build/, made if it is not there.
@(private)
build_folder :: proc(t: ^T, parts: ..string) -> (folder: string, ok: bool) {
	all := make([dynamic]string, context.temp_allocator)
	append(&all, t.root, "build")
	append(&all, ..parts)
	folder = path_of(..all[:])
	if err := os.make_directory_all(folder); err != nil && !os.is_directory(folder) {
		fail(t, "cannot make %s: %v", folder, err)
		return
	}
	return folder, true
}
