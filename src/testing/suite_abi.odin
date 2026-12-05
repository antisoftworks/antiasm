// The Odin-to-Odin ABI probes (docs/targets/win64-abi-probes.md). The callee
// (tests/abi/callee) is built as a DLL and the caller (tests/abi/caller) as a
// program that imports it, so every probed call crosses a real unit boundary.
// Each is built with the locked compiler, and again only when its sources, the
// compiler or the flags changed.
package testing

import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

add_abi_tests :: proc(suite: ^Suite) {
	add(suite, "abi.minimal", proc(t: ^T) { run_probes(t, "minimal", {"-o:minimal"}) })
	add(suite, "abi.speed", proc(t: ^T) { run_probes(t, "speed", {"-o:speed"}) })
	// Without AVX, 256-bit vectors are lowered differently.
	add(suite, "abi.v3-minimal", proc(t: ^T) { run_probes(t, "v3-minimal", {"-o:minimal", "-microarch:x86-64-v3"}) })
	add(suite, "abi.v3-speed", proc(t: ^T) { run_probes(t, "v3-speed", {"-o:speed", "-microarch:x86-64-v3"}) })
}

@(private = "file")
BUILD_TIMEOUT_MS :: 5 * 60 * 1000

@(private = "file")
run_probes :: proc(t: ^T, variant: string, flags: []string) {
	if ODIN_OS != .Windows || ODIN_ARCH != .amd64 {
		skip(t, "these probes are for Windows x64")
		return
	}
	if strings.has_prefix(variant, "v3") && !has_avx2() {
		skip(t, "this processor has no AVX2")
		return
	}

	context.allocator = context.temp_allocator
	compiler, found := locked_compiler(t)
	if !found { return }
	os.unset_env("ODIN_ROOT") // the compiler reads base and core from its own folder

	build := path_of(t.root, "build", "abi", variant)
	if err := os.make_directory_all(build); err != nil && !os.is_directory(build) {
		fail(t, "cannot make %s: %v", build, err)
		return
	}
	shared := path_of(t.root, "tests", "abi", "shared")
	callee := path_of(t.root, "tests", "abi", "callee")
	caller := path_of(t.root, "tests", "abi", "caller")
	dll := path_of(build, "callee.dll")
	exe := path_of(build, "abi-caller.exe")

	key := fmt.tprintf("%s %s", t.pin.platforms["windows-amd64"].exe_sha256, strings.join(flags, " "))
	callee_key := digest(key, {callee, shared})
	args := make([dynamic]string)
	append(&args, compiler, "build", callee, "-build-mode:dll", fmt.tprintf("-out:%s", dll), "-vet", "-strict-style")
	append(&args, ..flags)
	if !build_once(t, args[:], dll, callee_key) { return }

	clear(&args)
	// The import library, from the caller's folder.
	lib := fmt.tprintf("-define:ABI_CALLEE_LIB=../../../build/abi/%s/callee.lib", variant)
	append(&args, compiler, "build", caller, fmt.tprintf("-out:%s", exe), lib, "-vet", "-strict-style")
	append(&args, ..flags)
	if !build_once(t, args[:], exe, digest(callee_key, {caller, shared})) { return }

	result, ok := run_program({exe}, 30_000)
	if !expect(t, ok, "could not start %s", exe) { return }
	if result.timed_out {
		fail(t, "the probes ran past 30 s and were stopped (> 30 s)")
	} else if result.code != 0 {
		// The failing rows and the total; the passing rows say nothing.
		said := strings.builder_make()
		rest := result.output
		for line in strings.split_lines_iterator(&rest) {
			if line == "" || (strings.has_prefix(line, "|") && !strings.contains(line, "FAIL")) { continue }
			fmt.sbprintln(&said, line)
		}
		fail(t, "the probes exit with %d\n%s", result.code, strings.to_string(said))
	}
}

// The compiler of toolchain.lock; a program with another hash is not run.
@(private = "file")
locked_compiler :: proc(t: ^T) -> (path: string, ok: bool) {
	entry, has_entry := t.pin.platforms["windows-amd64"]
	if !expect(t, has_entry, "toolchain.lock has no compiler for windows-amd64") { return }
	path = path_of(toolchain_root(), entry.exe)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if !expect(t, err == nil, "the locked compiler is missing: %s (rune tools/toolchain.rune fetch, see docs/building.md)", path) { return }
	got := sha256_hex(data)
	if !expect(t, got == entry.exe_sha256, "%s is not the locked compiler\nexpected: %s\nactual:   %s", path, entry.exe_sha256, got) { return }
	return path, true
}

@(private = "file")
path_of :: proc(parts: ..string) -> string {
	joined, _ := os.join_path(parts, context.temp_allocator)
	return joined
}

@(private = "file")
sha256_hex :: proc(data: []byte) -> string {
	sum := hash.hash_bytes(.SHA256, data, context.temp_allocator)
	return string(hex.encode(sum, context.temp_allocator))
}

// One hash over a key and every .odin file of the folders.
@(private = "file")
digest :: proc(key: string, folders: []string) -> string {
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
@(private = "file")
build_once :: proc(t: ^T, command: []string, product, key: string) -> bool {
	stamp := fmt.tprintf("%s.stamp", product)
	old, err := os.read_entire_file(stamp, context.temp_allocator)
	if err == nil && string(old) == key && os.is_file(product) { return true }
	os.remove(stamp)

	result, ok := run_program(command, BUILD_TIMEOUT_MS)
	if !expect(t, ok, "could not start %s", command[0]) { return false }
	if !expect(t, !result.timed_out && result.code == 0, "building %s failed with %d\n%s", product, result.code, result.output) { return false }
	return expect(t, os.write_entire_file(stamp, key) == nil, "cannot write %s", stamp)
}
