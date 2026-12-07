// The toolchain pin of toolchain.lock (docs/building.md), the repository it
// belongs to, and the locked compiler.
package toolchain

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"

Platform_Pin :: struct {
	exe:        string, // the compiler's path under the toolchain folder
	exe_sha256: string,
}

Pin :: struct {
	tag:       string,
	commit:    string,
	platforms: map[string]Platform_Pin,
}

parse_pin :: proc(data: []byte, allocator := context.allocator) -> (pin: Pin, ok: bool) {
	if json.unmarshal(data, &pin, allocator = allocator) != nil { return {}, false }
	return pin, pin.tag != "" && len(pin.commit) >= 7
}

// The folder of the locked compiler, as tools/toolchain.rune chooses it.
folder :: proc(allocator := context.allocator) -> string {
	if set := os.get_env("ANTIASM_TOOLCHAIN", allocator); set != "" { return set }
	parts: []string
	when ODIN_OS == .Windows {
		parts = {os.get_env("LOCALAPPDATA", context.temp_allocator), "antiasm", "toolchain"}
	} else when ODIN_OS == .Darwin {
		parts = {os.get_env("HOME", context.temp_allocator), "Library", "Application Support", "antiasm", "toolchain"}
	} else {
		data := os.get_env("XDG_DATA_HOME", context.temp_allocator)
		if data == "" {
			data, _ = os.join_path({os.get_env("HOME", context.temp_allocator), ".local", "share"}, context.temp_allocator)
		}
		parts = {data, "antiasm", "toolchain"}
	}
	joined, _ := os.join_path(parts, allocator)
	return joined
}

// The repository's root: from, or the nearest folder above it, that holds
// toolchain.lock. So aasm works from any folder of the repository.
find_root :: proc(from: string, allocator := context.allocator) -> (root: string, ok: bool) {
	dir, err := os.get_absolute_path(from, context.temp_allocator)
	if err != nil { return }
	for {
		lock, _ := os.join_path({dir, "toolchain.lock"}, context.temp_allocator)
		if os.is_file(lock) {
			root, err = os.get_absolute_path(dir, allocator)
			return root, err == nil
		}
		parent := filepath.dir(dir)
		// The top: a drive's root is its own parent; a device's or a share's
		// root has none, its whole path being its volume.
		if parent == dir || parent == "" { return }
		dir = parent
	}
}

// The compiler of toolchain.lock for this system, and its SHA-256, which a
// build's inputs name. A program with another hash is not run: problem then
// says why, in the temp allocator.
compiler :: proc(pin: Pin) -> (path, sha256, problem: string) {
	entry, has_entry := pin.platforms["windows-amd64"]
	if !has_entry { return "", "", "toolchain.lock has no compiler for windows-amd64" }
	path = path_of(folder(context.temp_allocator), entry.exe)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil { return "", "", fmt.tprintf("the locked compiler is missing: %s (rune tools/toolchain.rune fetch, see docs/building.md)", path) }
	got := sha256_hex(data)
	if got != entry.exe_sha256 { return "", "", fmt.tprintf("%s is not the locked compiler\nexpected: %s\nactual:   %s", path, entry.exe_sha256, got) }
	return path, got, ""
}
