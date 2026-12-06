// The streams that lead to the line tables: the PDB info stream's named
// streams (for /names), the DBI stream (its module list and the section
// headers), and each module's C13 subsections.
package pdb

import "core:strings"

@(private)
STREAM_INFO :: 1
@(private)
STREAM_DBI :: 3

// A stream number that names no stream.
@(private)
NIL_STREAM :: 0xFFFF

@(private)
NAMES_SIGNATURE :: 0xEFFE_EFFE
@(private)
NAMES_HEADER_SIZE :: 12 // signature, hash version, buffer size

// Fixed sizes, from dbi.h and cvinfo.h.
@(private)
INFO_HEADER_SIZE :: 28 // version, signature, age, GUID
@(private)
SECTION_HEADER_SIZE :: 40 // IMAGE_SECTION_HEADER

// Indexes into the DBI's optional debug header.
@(private)
DEBUG_OMAP_FROM_SOURCE :: 4
@(private)
DEBUG_SECTION_HEADERS :: 5

// C13 subsection kinds (DEBUG_S_* in cvinfo.h).
@(private)
SUBSECTION_IGNORE :: 0x8000_0000
@(private)
SUBSECTION_LINES :: 0xF2
@(private)
SUBSECTION_CHECKSUMS :: 0xF4

@(private)
LINES_HAVE_COLUMNS :: 0x0001
@(private)
LINE_NUMBER_MASK :: 0x00FF_FFFF
// Line numbers that mark code the debugger steps over, not source lines.
@(private)
LINE_HIDDEN_ENTER :: 0xFE_EFEE
@(private)
LINE_HIDDEN_LEAVE :: 0xF0_0F00

@(private)
read_tables :: proc(r: ^Reader) -> bool {
	read_msf(r) or_return
	read_names(r) or_return
	return read_dbi(r)
}

// The /names string table, found through the PDB info stream's map of
// named streams.
@(private)
read_names :: proc(r: ^Reader) -> bool {
	info := read_stream(r, STREAM_INFO, "PDB info stream") or_return
	defer delete(info, r.allocator)
	c := Cursor{data = info, stream = STREAM_INFO, what = "PDB info header"}
	skip(r, &c, INFO_HEADER_SIZE) or_return

	c.what = "named stream map"
	string_size := take_u32(r, &c) or_return
	strings_base := c.at
	names := take(r, &c, int(string_size)) or_return
	skip(r, &c, 8) or_return // the hash table's size and capacity
	present_words := take_u32(r, &c) or_return
	present := take(r, &c, int(present_words) * 4) or_return
	deleted_words := take_u32(r, &c) or_return
	skip(r, &c, int(deleted_words) * 4) or_return

	// One key and value for each bit set in the present set, in the bits'
	// order: the key is where the name starts, the value its stream. Each
	// pass clears the lowest bit set.
	for bits in present {
		for set := bits; set != 0; set &= set - 1 {
			key := take_u32(r, &c) or_return
			value := take_u32(r, &c) or_return
			name := c_string_at(r, names, key, "named stream map", STREAM_INFO, strings_base) or_return
			if name == "/names" { return read_string_table(r, int(value)) }
		}
	}
	return fail(r, .Missing_Stream, "/names", -1, 0)
}

@(private)
read_string_table :: proc(r: ^Reader, index: int) -> bool {
	r.names_stream = read_stream(r, index, "/names") or_return
	r.names_index = index
	c := Cursor{data = r.names_stream, stream = index, what = "/names header"}
	signature := take_u32(r, &c) or_return
	if signature != NAMES_SIGNATURE { return fail(r, .Bad_Value, c.what, index, 0) }
	skip(r, &c, 4) or_return // the hash's version
	size := take_u32(r, &c) or_return
	r.names = take(r, &c, int(size)) or_return
	return true
}

// The NUL-ended string at offset in table; base is where table starts in its
// stream.
@(private)
c_string_at :: proc(r: ^Reader, table: []byte, offset: u32, what: string, stream, base: int) -> (text: string, ok: bool) {
	if int(offset) >= len(table) { return "", fail(r, .Bad_Value, what, stream, base) }
	c := Cursor{data = table, at = int(offset), stream = stream, base = base, what = what}
	return take_c_string(r, &c)
}

@(private)
read_dbi :: proc(r: ^Reader) -> bool {
	dbi := read_stream(r, STREAM_DBI, "DBI stream") or_return
	defer delete(dbi, r.allocator)
	c := Cursor{data = dbi, stream = STREAM_DBI, what = "DBI header"}
	// Only the DBI of VC 4.1 and later starts with -1.
	signature := take_u32(r, &c) or_return
	if signature != 0xFFFF_FFFF { return fail(r, .Unsupported, c.what, STREAM_DBI, 0) }
	skip(r, &c, 20) or_return // version, age, global and public streams, builds, symbol records
	module_size := take_u32(r, &c) or_return
	contribution_size := take_u32(r, &c) or_return
	section_map_size := take_u32(r, &c) or_return
	file_info_size := take_u32(r, &c) or_return
	type_server_size := take_u32(r, &c) or_return
	skip(r, &c, 4) or_return // the MFC type server
	optional_size := take_u32(r, &c) or_return
	ec_size := take_u32(r, &c) or_return
	skip(r, &c, 8) or_return // flags, machine, padding

	// The substreams, in this order.
	c.what = "DBI module list"
	modules_base := c.at
	modules := take(r, &c, int(module_size)) or_return
	c.what = "DBI substreams"
	skip(r, &c, int(contribution_size) + int(section_map_size) + int(file_info_size) + int(type_server_size) + int(ec_size)) or_return
	c.what = "DBI optional debug header"
	optional_base := c.at
	optional := take(r, &c, int(optional_size)) or_return

	read_sections(r, optional, optional_base) or_return
	return read_modules(r, modules, modules_base)
}

// The section headers that turn a section and offset into an address.
@(private)
read_sections :: proc(r: ^Reader, optional: []byte, base: int) -> bool {
	// An OMAP means the image was rewritten after linking, and its
	// addresses are not those of the line tables.
	if len(optional) >= (DEBUG_OMAP_FROM_SOURCE + 1) * 2 {
		omap := int(u16_at(optional, DEBUG_OMAP_FROM_SOURCE * 2))
		if omap != NIL_STREAM && stream_size(r, omap) > 0 {
			return fail(r, .Unsupported, "OMAP address map", omap, 0)
		}
	}
	if len(optional) < (DEBUG_SECTION_HEADERS + 1) * 2 {
		return fail(r, .Missing_Stream, "section headers", STREAM_DBI, base + len(optional))
	}
	index := int(u16_at(optional, DEBUG_SECTION_HEADERS * 2))
	r.sections = read_stream(r, index, "section headers") or_return
	if len(r.sections) % SECTION_HEADER_SIZE != 0 {
		return fail(r, .Truncated, "section headers", index, len(r.sections) / SECTION_HEADER_SIZE * SECTION_HEADER_SIZE)
	}
	return true
}

// The module list: a record for each object file the program was linked
// from, naming the stream that holds its symbols and lines.
@(private)
read_modules :: proc(r: ^Reader, modules: []byte, base: int) -> bool {
	c := Cursor{data = modules, stream = STREAM_DBI, base = base, what = "DBI module"}
	for c.at < len(c.data) {
		skip(r, &c, 34) or_return // unused, the first section contribution, flags
		stream := take_u16(r, &c) or_return
		symbols_size := take_u32(r, &c) or_return
		c11_size := take_u32(r, &c) or_return
		c13_size := take_u32(r, &c) or_return
		skip(r, &c, 16) or_return // file count, padding, unused, two name indexes
		take_c_string(r, &c) or_return // the module's name
		take_c_string(r, &c) or_return // its object file's name
		skip(r, &c, -c.at & 3) or_return // to 4 bytes
		if stream == NIL_STREAM { continue } // a module with no symbols or lines
		read_module(r, int(stream), int(symbols_size), int(c11_size), int(c13_size)) or_return
	}
	return true
}

@(private)
read_module :: proc(r: ^Reader, index, symbols_size, c11_size, c13_size: int) -> bool {
	data := read_stream(r, index, "module stream") or_return
	defer delete(data, r.allocator)
	c := Cursor{data = data, stream = index, what = "module stream"}
	skip(r, &c, symbols_size) or_return
	if c11_size != 0 { return fail(r, .Unsupported, "C11 line numbers", index, c.at) }
	base := c.at
	c.what = "C13 line information"
	c13 := take(r, &c, c13_size) or_return

	// The file checksums can come after the lines that refer to them.
	checksums: Subsection
	walk := Cursor{data = c13, stream = index, base = base, what = "C13 subsection"}
	for subsection in next_subsection(r, &walk) {
		if subsection.kind == SUBSECTION_CHECKSUMS { checksums = subsection }
	}
	if r.err.kind != .None { return false }

	walk.at = 0
	for subsection in next_subsection(r, &walk) {
		if subsection.kind == SUBSECTION_LINES { read_lines(r, subsection, checksums) or_return }
	}
	return r.err.kind == .None
}

@(private)
Subsection :: struct {
	kind:   u32,
	data:   []byte,
	stream: int, // the module stream
	base:   int, // where data starts in it
}

// The next subsection that is not marked to be ignored; at the end, or on an
// error in r.err, ok is false.
@(private)
next_subsection :: proc(r: ^Reader, c: ^Cursor) -> (subsection: Subsection, ok: bool) {
	for c.at < len(c.data) {
		kind := take_u32(r, c) or_return
		size := take_u32(r, c) or_return
		base := c.base + c.at
		// Each subsection is padded to 4 bytes.
		data := take(r, c, (int(size) + 3) &~ 3) or_return
		if kind & SUBSECTION_IGNORE != 0 { continue }
		return Subsection{kind, data[:size], c.stream, base}, true
	}
	return
}

// A lines subsection: the code of one contribution, and blocks of line
// entries, each for one file. A line's code runs from its offset to the next
// line's, the last one's to the end of the contribution.
@(private)
read_lines :: proc(r: ^Reader, subsection: Subsection, checksums: Subsection) -> bool {
	c := Cursor{data = subsection.data, stream = subsection.stream, base = subsection.base, what = "lines subsection"}
	offset := take_u32(r, &c) or_return
	section := take_u16(r, &c) or_return
	flags := take_u16(r, &c) or_return
	code_size := take_u32(r, &c) or_return
	start := address(r, &c, section, offset, code_size) or_return
	if _, err := append(&r.ranges, Range{start, code_size}); err != nil { return fail_at(r, &c, .Out_Of_Memory) }

	entry_size := 12 if flags & LINES_HAVE_COLUMNS != 0 else 8
	// A line is kept once the next one says where its code ends.
	pending: Line
	has_pending: bool
	last_offset: u32
	for c.at < len(c.data) {
		c.what = "line block"
		block_at := c.at
		file_id := take_u32(r, &c) or_return
		count := take_u32(r, &c) or_return
		block_size := take_u32(r, &c) or_return
		if int(block_size) != 12 + int(count) * entry_size { return fail(r, .Bad_Value, c.what, c.stream, c.base + block_at + 8) }
		entries := take(r, &c, int(count) * 8) or_return
		skip(r, &c, int(block_size) - 12 - int(count) * 8) or_return // the columns
		file := file_of(r, checksums, file_id, &c, block_at) or_return
		for i in 0 ..< int(count) {
			line_offset := u32_at(entries, i * 8)
			if line_offset < last_offset || line_offset >= code_size {
				return fail(r, .Bad_Value, "line offset", c.stream, c.base + block_at + 12 + i * 8)
			}
			last_offset = line_offset
			if has_pending { keep_line(r, &c, pending, start + line_offset) or_return }
			pending = Line{rva = start + line_offset, file = file, line = u32_at(entries, i * 8 + 4) & LINE_NUMBER_MASK}
			has_pending = true
		}
	}
	if has_pending { keep_line(r, &c, pending, start + code_size) or_return }
	return true
}

// Keeps line, whose code ends at end, unless it has no code or is hidden.
@(private)
keep_line :: proc(r: ^Reader, c: ^Cursor, line: Line, end: u32) -> bool {
	line := line
	line.size = end - line.rva
	if line.size == 0 || line.line == LINE_HIDDEN_ENTER || line.line == LINE_HIDDEN_LEAVE { return true }
	if _, err := append(&r.lines, line); err != nil { return fail_at(r, c, .Out_Of_Memory) }
	return true
}

// The address of offset in section, for a contribution of size bytes.
@(private)
address :: proc(r: ^Reader, c: ^Cursor, section: u16, offset, size: u32) -> (rva: u32, ok: bool) {
	count := len(r.sections) / SECTION_HEADER_SIZE
	if section == 0 || int(section) > count { return 0, fail(r, .Bad_Value, "section number", c.stream, c.base + 4) }
	// IMAGE_SECTION_HEADER: its VirtualAddress is at byte 12.
	virtual_address := u32_at(r.sections, (int(section) - 1) * SECTION_HEADER_SIZE + 12)
	if u64(virtual_address) + u64(offset) + u64(size) > u64(max(u32)) {
		return 0, fail(r, .Bad_Value, "contribution address", c.stream, c.base)
	}
	return virtual_address + offset, true
}

// The index into r.files of the file whose checksum entry is at id.
@(private)
file_of :: proc(r: ^Reader, checksums: Subsection, id: u32, c: ^Cursor, block_at: int) -> (file: int, ok: bool) {
	// An entry starts with the /names offset of its file's name.
	if int(id) + 4 > len(checksums.data) { return 0, fail(r, .Bad_Value, "file id", c.stream, c.base + block_at) }
	name_at := u32_at(checksums.data, int(id))
	for known, i in r.file_names {
		if known == name_at { return i, true }
	}
	name := c_string_at(r, r.names, name_at, "file name", r.names_index, NAMES_HEADER_SIZE) or_return
	copied, err := strings.clone(name, r.allocator)
	if err != nil { return 0, fail(r, .Out_Of_Memory, "file name", r.names_index, 0) }
	if _, err = append(&r.files, copied); err != nil {
		delete(copied, r.allocator)
		return 0, fail(r, .Out_Of_Memory, "file name", r.names_index, 0)
	}
	if _, err = append(&r.file_names, name_at); err != nil {
		return 0, fail(r, .Out_Of_Memory, "file name", r.names_index, 0)
	}
	return len(r.files) - 1, true
}
