package cover

import "core:fmt"

// A name for n; only there to show the gate on changed lines.
signed_name :: proc(n: int) -> string {
	if n < 0 {
		return fmt.tprintf("minus %d", -n)
	}
	return fmt.tprintf("%d", n)
}
