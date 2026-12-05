// The toolchain pin of toolchain.lock (docs/building.md).
package testing

import "core:encoding/json"
import "core:os"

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
toolchain_root :: proc(allocator := context.allocator) -> string {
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
