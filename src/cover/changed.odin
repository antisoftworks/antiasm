// The lines a change adds or touches, for `aasm cover --changed BASE`: BASE
// holds the sources as they were before the change, and a line of a file as it
// is now is changed unless the longest common subsequence of the two files'
// lines keeps it (Myers' greedy algorithm). So aasm reads no repository and
// runs no other program for it, whatever the history is kept in.
package cover

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

import "../toolchain"

// What counts of the chosen files: every line, or with only set the lines
// marked in lines, by path from the root.
Changed :: struct {
	only:  bool,
	lines: map[string][]bool,
}

// The changed lines of every chosen file, against the file of the same path in
// base; a file base does not have is new. In the temp allocator.
read_changes :: proc(root, base: string, chosen: []string) -> (changed: Changed, problem: string) {
	context.allocator = context.temp_allocator
	changed = {only = true, lines = make(map[string][]bool)}
	for path in chosen {
		if path == "" || path in changed.lines { continue }
		new_text, old_text: []byte
		if new_text, problem = read_source(toolchain.path_of(root, path)); problem != "" { return }
		before := toolchain.path_of(base, path)
		if os.exists(before) {
			if old_text, problem = read_source(before); problem != "" { return }
		}
		changed.lines[path] = changed_lines(string(old_text), string(new_text), context.temp_allocator)
	}
	return
}

@(private = "file")
read_source :: proc(path: string) -> (text: []byte, problem: string) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil { return nil, fmt.tprintf("cannot read %s: %v", path, err) }
	return data, ""
}

// Per line of new, 1-based (item 0 is no line): whether old does not have it
// at that place. A "\r" before the end of a line is not part of it.
changed_lines :: proc(old, new: string, allocator := context.allocator) -> []bool {
	context.allocator = context.temp_allocator
	a: []string = strings.split_lines(old)
	b: []string = strings.split_lines(new)
	changed := make([]bool, len(b) + 1, allocator)

	// What both start and end with is kept; Myers works on what is between.
	head := 0
	for head < len(a) && head < len(b) && a[head] == b[head] { head += 1 }
	tail := 0
	for tail < len(a) - head && tail < len(b) - head && a[len(a) - 1 - tail] == b[len(b) - 1 - tail] { tail += 1 }
	mark_inserted(a[head:len(a) - tail], b[head:len(b) - tail], changed[head + 1:])
	return changed
}

// Sets inserted[y] for each line b[y] that a shortest edit script from a to b
// inserts.
@(private = "file")
mark_inserted :: proc(a, b: []string, inserted: []bool) {
	// furthest[most + k] is how far into a the best path on diagonal k (x - y)
	// reached. before[d] keeps diagonals -d to d of it as they were after
	// d - 1 edits, for the way back.
	most := len(a) + len(b)
	furthest := make([]int, 2 * most + 2)
	before := make([dynamic][]int)
	// Taking all of a out and putting all of b in is len(a) + len(b) edits,
	// so the search ends at the end of both by then.
	edits := 0
	search: for ;; edits += 1 {
		append(&before, slice.clone(furthest[most - edits:most + edits + 1]))
		for k := -edits; k <= edits; k += 2 {
			x := furthest[most + k + 1] if goes_down(furthest, most, k, edits) else furthest[most + k - 1] + 1
			y := x - k
			for x < len(a) && y < len(b) && a[x] == b[y] {
				x += 1
				y += 1
			}
			furthest[most + k] = x
			if x >= len(a) && y >= len(b) { break search }
		}
	}

	// Back from the end: each step down was a line of b put in.
	x, y := len(a), len(b)
	for d := edits; d > 0; d -= 1 {
		reached := before[d]
		k := x - y
		down := goes_down(reached, d, k, d)
		from := k + 1 if down else k - 1
		x = reached[d + from]
		y = x - from
		if down { inserted[y] = true }
	}
}

// Whether the path to diagonal k with this many edits comes from the diagonal
// above (a line of b put in) rather than the one below (a line of a taken
// out). Diagonal 0 is at reached[zero].
@(private = "file")
goes_down :: proc(reached: []int, zero, k, edits: int) -> bool {
	return k == -edits || (k != edits && reached[zero + k - 1] < reached[zero + k + 1])
}
