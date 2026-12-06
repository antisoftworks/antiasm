// The tests of src/debug/pdb. A PDB from the locked compiler is checked
// against the program it describes; a PDB built here field by field is read
// into an exact table; and each way the reader refuses a file has its case,
// with the error it must give.
package testing

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"

import "../debug/pdb"
import "../process"
import "../toolchain"

add_pdb_tests :: proc(suite: ^Suite) {
	add(suite, "pdb.compiled.procedures", test_pdb_procedures)
	add(suite, "pdb.compiled.damaged", test_pdb_damaged)
	add(suite, "pdb.synthetic.table", test_pdb_table)
	add(suite, "pdb.synthetic.malformed", test_pdb_malformed)
	add(suite, "pdb.synthetic.cut-headers", test_pdb_cut_headers)
	add(suite, "pdb.synthetic.cut-records", test_pdb_cut_records)
	add(suite, "pdb.synthetic.block-sizes", test_pdb_block_sizes)
	add(suite, "pdb.synthetic.out-of-memory", test_pdb_out_of_memory)
	add(suite, "pdb.read-file.missing", test_pdb_missing_file)
	add(suite, "pdb.describe", test_pdb_describe)
}

// The PDB of tests/fixtures/pdb/lines, built at -debug -o:minimal, and the
// program's output: each procedure's address in the image.
@(private = "file")
compiled_pdb :: proc(t: ^T) -> (pdb_path, output: string, ok: bool) {
	if ODIN_OS != .Windows || ODIN_ARCH != .amd64 {
		skip(t, "the locked compiler writes PDBs on Windows x64")
		return
	}
	compiler := locked_compiler(t) or_return
	os.unset_env("ODIN_ROOT") // the compiler reads base and core from its own folder
	folder := build_folder(t, "pdb") or_return
	source := path_of(t.root, "tests", "fixtures", "pdb", "lines")
	exe := path_of(folder, "lines.exe")
	flags := []string{"-debug", "-o:minimal"}
	key := fmt.tprintf("%s %s", t.pin.platforms["windows-amd64"].exe_sha256, strings.join(flags, " ", context.temp_allocator))
	command := []string{compiler, "build", source, flags[0], flags[1], "-vet", "-strict-style", fmt.tprintf("-out:%s", exe)}
	build_once(t, command, exe, toolchain.digest(key, {source})) or_return

	result, started := process.run({exe}, 30_000, context.temp_allocator)
	if !expect(t, started, "could not start %s", exe) { return }
	if !expect(t, !result.timed_out && result.code == 0, "%s exits with %d\n%s", exe, result.code, result.output) { return }
	return path_of(folder, "lines.pdb"), result.output, true
}

// Every procedure the program names starts at its "name :: proc" line or the
// line after, and its code is covered by its own lines from end to end.
@(private = "file")
test_pdb_procedures :: proc(t: ^T) {
	pdb_path, output, built := compiled_pdb(t)
	if !built { return }
	source_path := path_of(t.root, "tests", "fixtures", "pdb", "lines", "lines.odin")
	source, read_err := os.read_entire_file(source_path, context.temp_allocator)
	if !expect(t, read_err == nil, "cannot read %s", source_path) { return }
	source_lines := strings.split_lines(string(source), context.temp_allocator)

	table, err := pdb.read_file(pdb_path)
	defer pdb.destroy(table)
	if !expect(t, err.kind == .None, "%s", pdb.describe(err, context.temp_allocator)) { return }

	named := 0
	rest := output
	for row in strings.split_lines_iterator(&rest) {
		fields := strings.fields(row, context.temp_allocator)
		if len(fields) != 2 { continue } // the line of results
		named += 1
		name := fields[0]
		rva, parsed := strconv.parse_uint(fields[1], 10)
		if !expect(t, parsed, "the program printed %q", row) { continue }
		check_procedure(t, table, source_path, source_lines, name, u32(rva))
	}
	expect(t, named == 6, "the program named %d procedures, not 6:\n%s", named, output)
}

@(private = "file")
check_procedure :: proc(t: ^T, table: pdb.Table, source_path: string, source_lines: []string, name: string, rva: u32) {
	// 1-based lines: the declaration and its closing brace.
	first, last: int
	for text, i in source_lines {
		if first == 0 && strings.has_prefix(text, fmt.tprintf("%s :: proc", name)) { first = i + 1 }
		if first != 0 && text == "}" {
			last = i + 1
			break
		}
	}
	if !expect(t, first != 0 && last != 0, "%s is not in %s", name, source_path) { return }

	// A procedure with no prologue starts with its first statement's code.
	line, found := pdb.lookup(table, rva)
	if !expect(t, found, "%s at %x has no line", name, rva) { return }
	expect(t, same_file(table.files[line.file], source_path), "%s at %x is in %s, not %s", name, rva, table.files[line.file], source_path)
	expect(t, int(line.line) == first || int(line.line) == first + 1, "%s at %x starts at line %d, not %d or %d", name, rva, line.line, first, first + 1)

	code: pdb.Range
	for r in table.ranges {
		if r.rva == rva { code = r }
	}
	if !expect(t, code.size > 0, "no lines subsection starts at %s (%x)", name, rva) { return }
	// Its lines follow one another with no gap, from its first byte to its last.
	next := code.rva
	for l in table.lines {
		if l.rva < code.rva || l.rva >= code.rva + code.size { continue }
		expect(t, same_file(table.files[l.file], source_path), "%s has code from %s:%d", name, table.files[l.file], l.line)
		expect(t, int(l.line) >= first && int(l.line) <= last, "%s has code at line %d, outside %d to %d", name, l.line, first, last)
		expect(t, l.rva == next, "%s: line %d starts at %x, not %x", name, l.line, l.rva, next)
		next = l.rva + l.size
	}
	expect(t, next == code.rva + code.size, "%s: its lines end at %x, its code at %x", name, next, code.rva + code.size)
}

// Windows paths: either slash, any case.
@(private = "file")
same_file :: proc(a, b: string) -> bool {
	clean_a, _ := strings.replace_all(a, "/", "\\", context.temp_allocator)
	clean_b, _ := strings.replace_all(b, "/", "\\", context.temp_allocator)
	return strings.equal_fold(clean_a, clean_b)
}

// The compiled PDB cut short and with bytes changed: the reader answers each
// with a table or an error, and never crashes or leaks.
@(private = "file")
test_pdb_damaged :: proc(t: ^T) {
	pdb_path, _, built := compiled_pdb(t)
	if !built { return }
	data, read_err := os.read_entire_file(pdb_path, context.temp_allocator)
	if !expect(t, read_err == nil, "cannot read %s", pdb_path) { return }

	for k in 1 ..< 64 {
		size := len(data) * k / 64
		_, err := pdb.read(data[:size])
		expect(t, err.kind == .Truncated && err.what == "MSF blocks", "cut to %d bytes: %v", size, err)
	}

	// The superblock, the directory, and bytes spread over the file.
	block_size := int(u32le_at(data, 32))
	directory := int(u32le_at(data, int(u32le_at(data, 52)) * block_size)) * block_size
	places := make([dynamic]int, context.temp_allocator)
	for i in 0 ..< 56 { append(&places, i) }
	for i in 0 ..< 256 { append(&places, directory + i) }
	for i in 0 ..< 64 { append(&places, len(data) * i / 64 + 17) }
	refused := 0
	for at in places {
		old := data[at]
		data[at] = ~old
		table, err := pdb.read(data)
		data[at] = old
		if err.kind == .None {
			pdb.destroy(table)
		} else {
			refused += 1
		}
	}
	// Changing the signature alone refuses the file 32 times.
	expect(t, refused >= 32, "only %d of %d changed files were refused", refused, len(places))
}

@(private = "file")
u32le_at :: proc(data: []byte, at: int) -> u32 {
	return u32(data[at]) | u32(data[at + 1]) << 8 | u32(data[at + 2]) << 16 | u32(data[at + 3]) << 24
}

// The synthetic PDB, read: folded code, columns, hidden lines and lines with
// no code, a second file, an ignored subsection, a module with no stream.
@(private = "file")
test_pdb_table :: proc(t: ^T) {
	s := synthetic()
	table, err := pdb.read(assemble(&s)[:])
	defer pdb.destroy(table)
	if !expect(t, err.kind == .None, "%s", pdb.describe(err, context.temp_allocator)) { return }

	expect(t, len(table.files) == 2 && table.files[0] == "a.odin" && table.files[1] == "b.odin", "files: %v", table.files)
	lines := []pdb.Line {
		{0x1010, 2, 0, 20},
		{0x1010, 4, 0, 10},
		{0x1010, 4, 0, 30},
		{0x1010, 4, 1, 10},
		{0x1014, 0xC, 0, 12},
		{0x1028, 8, 1, 5},
		{0x3000, 4, 0, 1},
	}
	expect(t, slices_equal(table.lines, lines), "lines:\n%v\nexpected:\n%v", table.lines, lines)
	ranges := []pdb.Range{{0x1010, 2}, {0x1010, 4}, {0x1010, 4}, {0x1010, 0x20}, {0x3000, 6}}
	expect(t, slices_equal(table.ranges, ranges), "ranges:\n%v\nexpected:\n%v", table.ranges, ranges)

	Lookup :: struct {
		rva:   u32,
		found: bool,
		line:  u32,
	}
	lookups := []Lookup {
		{0x100F, false, 0}, // before the first line
		{0x1015, true, 12},
		{0x101F, true, 12},
		{0x1020, false, 0}, // a hidden line's code
		{0x102F, true, 5},
		{0x1030, false, 0},
		{0x3003, true, 1},
		{0x3004, false, 0}, // a hidden line's code, to the end
		{0x3006, false, 0}, // after the last line
	}
	for want in lookups {
		line, found := pdb.lookup(table, want.rva)
		expect(t, found == want.found && line.line == want.line, "lookup %x: %v %v", want.rva, line, found)
	}
	_, found := pdb.lookup({}, 0)
	expect(t, !found, "a line in an empty table")
}

@(private = "file")
slices_equal :: proc(a, b: []$E) -> bool {
	if len(a) != len(b) { return false }
	for item, i in a {
		if item != b[i] { return false }
	}
	return true
}

@(private = "file")
test_pdb_malformed :: proc(t: ^T) {
	for c in MALFORMED {
		s := synthetic()
		if c.modules != nil { c.modules(&s) }
		build_streams(&s)
		if c.streams != nil { c.streams(&s) }
		file := assemble(&s)
		if c.file != nil { c.file(&file) }
		table, err := pdb.read(file[:])
		pdb.destroy(table)
		expect(t, err == c.want, "%s:\n  got  %v\n  want %v", c.name, err, c.want)
	}
}

// The PDB info stream, the DBI stream and /names cut inside each field of
// their headers that MALFORMED does not already cut: the error names the structure
// and the field's place, and the stream read before it is freed.
@(private = "file")
test_pdb_cut_headers :: proc(t: ^T) {
	Cut :: struct {
		stream, length: int,
		what:           string,
		at:             int, // where the field starts
	}
	cuts := []Cut {
		// The named stream map: the strings' size and bytes, the table's
		// size and capacity, the present set, the deleted set, and a value.
		{S_INFO, 30, "named stream map", 28},
		{S_INFO, 40, "named stream map", 32},
		{S_INFO, 52, "named stream map", 49},
		{S_INFO, 59, "named stream map", 57},
		{S_INFO, 63, "named stream map", 61},
		{S_INFO, 67, "named stream map", 65},
		{S_INFO, 83, "named stream map", 81},
		// The DBI header: the signature, the version to the symbol records,
		// each substream's size, the MFC type server and the padding.
		{S_DBI, 2, "DBI header", 0},
		{S_DBI, 22, "DBI header", 4},
		{S_DBI, 26, "DBI header", 24},
		{S_DBI, 30, "DBI header", 28},
		{S_DBI, 34, "DBI header", 32},
		{S_DBI, 38, "DBI header", 36},
		{S_DBI, 46, "DBI header", 44},
		{S_DBI, 50, "DBI header", 48},
		{S_DBI, 54, "DBI header", 52},
		{S_DBI, 60, "DBI header", 56},
		// The /names header: its signature, the hash's version and the
		// strings' size.
		{S_NAMES, 2, "/names header", 0},
		{S_NAMES, 6, "/names header", 4},
		{S_NAMES, 10, "/names header", 8},
	}
	for cut in cuts {
		s := synthetic()
		resize(&s.streams[cut.stream].bytes, cut.length)
		refused_with(t, assemble(&s)[:], {.Truncated, cut.what, cut.stream, cut.at}, cut)
	}
	// A deleted set that says it is longer than the stream.
	s := synthetic()
	set32(s.streams[S_INFO].bytes[:], 65, 100)
	refused_with(t, assemble(&s)[:], {.Truncated, "named stream map", S_INFO, 69}, "the deleted set")
}

// The MSF superblock and module A's record in the DBI module list, cut inside
// each field the other tests leave whole: the error names the structure and
// the field's place.
@(private = "file")
test_pdb_cut_records :: proc(t: ^T) {
	// After the magic: the block size, the free block map, the block count,
	// the directory's size, an unused word and the block map.
	for at in ([]int{32, 36, 40, 44, 48, 52}) {
		s := synthetic()
		file := assemble(&s)
		resize(&file, at + 2)
		refused_with(t, file[:], {.Truncated, "MSF superblock", -1, at}, at)
	}
	// Module A's record starts at 64 in the DBI stream and is cut by a
	// shorter module list; the section contributions grow by what the list
	// loses, so the optional debug header stays at 300. Its stream, the
	// sizes of its symbols, C11 and C13 lines, the 16 bytes after them, its
	// name at 128 and the padding to 4 bytes at 141.
	Record_Cut :: struct {
		length, at: int,
	}
	for cut in ([]Record_Cut{{35, 98}, {38, 100}, {42, 104}, {46, 108}, {50, 112}, {66, 128}, {77, 141}}) {
		s := synthetic()
		set32(s.streams[S_DBI].bytes[:], 24, u32(cut.length))
		set32(s.streams[S_DBI].bytes[:], 28, u32(4 + 232 - cut.length))
		refused_with(t, assemble(&s)[:], {.Truncated, "DBI module", S_DBI, cut.at}, cut)
	}
}

// Each block size MSF allows passes the superblock's check, and the sizes
// beside each of them, below them and past them are refused.
@(private = "file")
test_pdb_block_sizes :: proc(t: ^T) {
	sizes := []u32{0, 256, 511, 512, 513, 1023, 1024, 1025, 2047, 2048, 2049, 4095, 4096, 4097, 8191, 8192, 8193, 16383, 16384, 16385, 32767, 32768, 32769, 65536, 0xFFFF_FFFF}
	for size in sizes {
		s := synthetic()
		file := assemble(&s)
		set32(file[:], 32, size)
		table, err := pdb.read(file[:])
		pdb.destroy(table)
		allowed := size >= 512 && size <= 32768 && size & (size - 1) == 0
		refused := err == pdb.Error{.Bad_Value, "MSF block size", -1, 32}
		expect(t, refused != allowed, "block size %d: %v", size, err)
	}
}

@(private = "file")
refused_with :: proc(t: ^T, file: []byte, want: pdb.Error, name: any) {
	table, err := pdb.read(file)
	pdb.destroy(table)
	expect(t, err == want, "%v:\n  got  %v\n  want %v", name, err, want)
}

// Every allocation the reader makes fails in turn: each gives
// .Out_Of_Memory and frees what it had, until the read succeeds. Once in the
// synthetic PDB, and once with module A a single line, which is kept only at
// the end of its subsection, as the first line of the table.
@(private = "file")
test_pdb_out_of_memory :: proc(t: ^T) {
	for one_line in ([]bool{false, true}) {
		s := synthetic()
		if one_line {
			only_lines(&s, lines_data(0x10, 1, false, 4, {0, {{0, 1}}}))
			build_streams(&s)
		}
		if !reads_with_each_allocation_failing(t, assemble(&s)[:], one_line) { return }
	}
}

// Whether reading file fails with .Out_Of_Memory for each count of
// allocations that succeed before the rest fail, until enough read it.
@(private = "file")
reads_with_each_allocation_failing :: proc(t: ^T, file: []byte, name: any) -> bool {
	for n in 0 ..< 1000 {
		failing := Failing_Allocator{backing = context.allocator, left = n}
		table, err := pdb.read(file, failing_allocator(&failing))
		if err.kind == .None {
			pdb.destroy(table)
			return expect(t, n >= 7, "%v: the read succeeded with %d allocations", name, n)
		}
		if !expect(t, err.kind == .Out_Of_Memory, "%v: with %d allocations: %v", name, n, err) { return false }
	}
	fail(t, "%v: the read needs more than 1000 allocations", name)
	return false
}

@(private)
Failing_Allocator :: struct {
	backing: mem.Allocator,
	left:    int, // allocations before they fail
}

@(private)
failing_allocator :: proc(f: ^Failing_Allocator) -> mem.Allocator {
	return {procedure = failing_allocator_proc, data = f}
}

@(private)
failing_allocator_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Failing_Allocator)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.left == 0 { return nil, .Out_Of_Memory }
		f.left -= 1
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, location)
}

@(private = "file")
test_pdb_missing_file :: proc(t: ^T) {
	path := path_of(t.root, "tests", "fixtures", "pdb", "missing.pdb")
	table, err := pdb.read_file(path)
	pdb.destroy(table)
	expect(t, err == pdb.Error{kind = .Cannot_Read, what = path, stream = -1}, "%v", err)
}

@(private = "file")
test_pdb_describe :: proc(t: ^T) {
	in_stream := pdb.describe({kind = .Unsupported, what = "DBI header", stream = 3, offset = 0}, context.temp_allocator)
	expect(t, in_stream == "pdb: DBI header (stream 3, byte 0) is in a form this reader does not read", "%q", in_stream)
	in_file := pdb.describe({kind = .Truncated, what = "MSF blocks", stream = -1, offset = 4096}, context.temp_allocator)
	expect(t, in_file == "pdb: MSF blocks (byte 4096) runs past the end of what holds it", "%q", in_file)
}
