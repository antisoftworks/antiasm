// The Odin-to-Odin ABI probes (docs/targets/win64-abi-probes.md). The callee
// (tests/abi/callee) is built as a DLL and the caller (tests/abi/caller) as a
// program that imports it, so every probed call crosses a real unit boundary.
// Each is built with the locked compiler (build.odin).
package testing

import "core:fmt"
import "core:os"
import "core:strings"

import "../process"
import "../toolchain"

add_abi_tests :: proc(suite: ^Suite) {
	add(suite, "abi.minimal", proc(t: ^T) { run_probes(t, "minimal", {"-o:minimal"}) })
	add(suite, "abi.speed", proc(t: ^T) { run_probes(t, "speed", {"-o:speed"}) })
	// Without AVX, 256-bit vectors are lowered differently.
	add(suite, "abi.v3-minimal", proc(t: ^T) { run_probes(t, "v3-minimal", {"-o:minimal", "-microarch:x86-64-v3"}) })
	add(suite, "abi.v3-speed", proc(t: ^T) { run_probes(t, "v3-speed", {"-o:speed", "-microarch:x86-64-v3"}) })
}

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

	build, made := build_folder(t, "abi", variant)
	if !made { return }
	shared := path_of(t.root, "tests", "abi", "shared")
	callee := path_of(t.root, "tests", "abi", "callee")
	caller := path_of(t.root, "tests", "abi", "caller")
	dll := path_of(build, "callee.dll")
	exe := path_of(build, "abi-caller.exe")

	key := fmt.tprintf("%s %s", t.pin.platforms["windows-amd64"].exe_sha256, strings.join(flags, " "))
	callee_key := toolchain.digest(key, {callee, shared})
	args := make([dynamic]string)
	append(&args, compiler, "build", callee, "-build-mode:dll", fmt.tprintf("-out:%s", dll), "-vet", "-strict-style")
	append(&args, ..flags)
	if !build_once(t, args[:], dll, callee_key) { return }

	clear(&args)
	// The import library, from the caller's folder.
	lib := fmt.tprintf("-define:ABI_CALLEE_LIB=../../../build/abi/%s/callee.lib", variant)
	append(&args, compiler, "build", caller, fmt.tprintf("-out:%s", exe), lib, "-vet", "-strict-style")
	append(&args, ..flags)
	if !build_once(t, args[:], exe, toolchain.digest(callee_key, {caller, shared})) { return }

	result, ok := process.run({exe}, 30_000)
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
