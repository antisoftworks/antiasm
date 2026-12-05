package testing

import "core:os"
import "core:path/filepath"

// The repository's root: from, or the nearest folder above it, that holds
// toolchain.lock. So `aasm test` works from any folder of the repository.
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
		if parent == dir || parent == "" || parent == "." { return }
		dir = parent
	}
}
