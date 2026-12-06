// Building programs with the locked compiler, again only when their sources,
// the compiler or the flags changed: a stamp beside the product holds the
// hash of its inputs.
package toolchain

import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

import "../process"

BUILD_TIMEOUT_MS :: 5 * 60 * 1000

path_of :: proc(parts: ..string) -> string {
	joined, _ := os.join_path(parts, context.temp_allocator)
	return joined
}

sha256_hex :: proc(data: []byte) -> string {
	sum := hash.hash_bytes(.SHA256, data, context.temp_allocator)
	return string(hex.encode(sum, context.temp_allocator))
}

// One hash over a key and every .odin file of the folders.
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

// Builds product with command unless it was already built from the inputs
// key names. problem says what failed, in the temp allocator.
build :: proc(command: []string, product, key: string) -> (problem: string) {
	stamp := fmt.tprintf("%s.stamp", product)
	old, err := os.read_entire_file(stamp, context.temp_allocator)
	if err == nil && string(old) == key && os.is_file(product) { return }
	os.remove(stamp)

	result, ok := process.run(command, BUILD_TIMEOUT_MS, context.temp_allocator)
	if !ok { return fmt.tprintf("could not start %s", command[0]) }
	if result.timed_out || result.code != 0 { return fmt.tprintf("building %s failed with %d\n%s", product, result.code, result.output) }
	if os.write_entire_file(stamp, key) != nil { return fmt.tprintf("cannot write %s", stamp) }
	return
}
