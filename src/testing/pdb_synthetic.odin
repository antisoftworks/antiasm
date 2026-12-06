// A PDB built field by field for the PDB tests (suite_pdb.odin), small enough
// that the place of every byte is known: blocks of 512 bytes, and these
// streams. MALFORMED changes it in each way the reader must refuse.
//
//   1 PDB info: /LinkInfo (stream 4) and /names (stream 5) in its map
//   2 empty, 4 missing (named as an OMAP stream by some cases)
//   3 DBI: modules A (stream 7), a linker module with no stream, C (stream 8);
//     the optional debug header names the section headers (stream 6)
//   5 /names: "a.odin" at 1, "b.odin" at 8
//   6 section headers: .text at 0x1000, .data at 0x3000
//   7 module A: lines of 0x1010 to 0x1030 in two files, with columns, a
//     hidden line and a line with no code; an ignored subsection; three more
//     lines subsections folded onto 0x1010; the file checksums last
//   8 module C: a line at 0x3000, then a hidden line
package testing

import "../debug/pdb"

@(private)
S_INFO :: 1
@(private)
S_OMAP :: 2
@(private)
S_DBI :: 3
@(private)
S_LINK_INFO :: 4
@(private)
S_NAMES :: 5
@(private)
S_SECTIONS :: 6
@(private)
S_MODULE_A :: 7
@(private)
S_MODULE_C :: 8

@(private)
SYNTHETIC_BLOCK :: 512

@(private)
Pdb_Stream :: struct {
	bytes:   [dynamic]byte,
	missing: bool,
}

@(private)
Pdb_Subsection :: struct {
	kind: u32,
	data: []byte,
}

@(private)
Synthetic :: struct {
	module_a: [dynamic]Pdb_Subsection,
	module_c: [dynamic]Pdb_Subsection,
	streams:  [9]Pdb_Stream,
}

@(private)
Line_Entry :: struct {
	offset, line: u32,
}

@(private)
Line_Block :: struct {
	file:    u32, // the entry's offset in the file checksums
	entries: []Line_Entry,
}

// Everything is in the temporary allocator.
@(private)
synthetic :: proc() -> (s: Synthetic) {
	context.allocator = context.temp_allocator
	s.module_a = make([dynamic]Pdb_Subsection)
	append(&s.module_a, Pdb_Subsection{0xF2, lines_data(0x10, 1, true, 0x20, {0, {{0, 10}, {4, 11}, {4, 12}, {0x10, 0xFEEFEE}}}, {8, {{0x18, 5}}})})
	append(&s.module_a, Pdb_Subsection{0x8000_00F2, transmute([]byte)string("abc")})
	append(&s.module_a, Pdb_Subsection{0xF2, lines_data(0x10, 1, false, 2, {0, {{0, 20}}})})
	append(&s.module_a, Pdb_Subsection{0xF2, lines_data(0x10, 1, false, 4, {0, {{0, 30}}})})
	append(&s.module_a, Pdb_Subsection{0xF2, lines_data(0x10, 1, false, 4, {8, {{0, 10}}})})
	append(&s.module_a, Pdb_Subsection{0xF4, checksums_data(1, 8)})
	s.module_c = make([dynamic]Pdb_Subsection)
	append(&s.module_c, Pdb_Subsection{0xF2, lines_data(0, 2, false, 6, {0, {{0, 1}, {4, 0xF00F00}}})})
	append(&s.module_c, Pdb_Subsection{0xF4, checksums_data(1)})
	build_streams(&s)
	return s
}

@(private)
put :: proc(b: ^[dynamic]byte, values: ..u32) {
	for v in values { append(b, byte(v), byte(v >> 8), byte(v >> 16), byte(v >> 24)) }
}

@(private)
put16 :: proc(b: ^[dynamic]byte, values: ..u16) {
	for v in values { append(b, byte(v), byte(v >> 8)) }
}

@(private)
put_text :: proc(b: ^[dynamic]byte, text: string) {
	append(b, ..transmute([]byte)text)
}

@(private)
put_zeros :: proc(b: ^[dynamic]byte, n: int) {
	for _ in 0 ..< n { append(b, 0) }
}

@(private)
pad4 :: proc(b: ^[dynamic]byte) {
	put_zeros(b, -len(b) & 3)
}

@(private)
set32 :: proc(b: []byte, at: int, v: u32) {
	b[at], b[at + 1], b[at + 2], b[at + 3] = byte(v), byte(v >> 8), byte(v >> 16), byte(v >> 24)
}

@(private)
set16 :: proc(b: []byte, at: int, v: u16) {
	b[at], b[at + 1] = byte(v), byte(v >> 8)
}

// A lines subsection; every entry is marked a statement, which the reader
// must mask off.
@(private)
lines_data :: proc(offset: u32, section: u16, columns: bool, code_size: u32, blocks: ..Line_Block) -> []byte {
	b := make([dynamic]byte, context.temp_allocator)
	put(&b, offset)
	put16(&b, section, 1 if columns else 0)
	put(&b, code_size)
	entry_size := 12 if columns else 8
	for block in blocks {
		put(&b, block.file, u32(len(block.entries)), u32(12 + len(block.entries) * entry_size))
		for e in block.entries { put(&b, e.offset, e.line | 0x8000_0000) }
		if columns {
			for _ in block.entries { put16(&b, 1, 2) }
		}
	}
	return b[:]
}

// File checksum entries with no checksum, for files at these /names offsets.
@(private)
checksums_data :: proc(names: ..u32) -> []byte {
	b := make([dynamic]byte, context.temp_allocator)
	for name in names {
		put(&b, name)
		put16(&b, 0) // checksum size and kind
		pad4(&b)
	}
	return b[:]
}

@(private)
module_bytes :: proc(subsections: []Pdb_Subsection) -> [dynamic]byte {
	b := make([dynamic]byte, context.temp_allocator)
	put(&b, 4) // the C13 symbols signature
	for sub in subsections {
		put(&b, sub.kind, u32(len(sub.data)))
		append(&b, ..sub.data)
		pad4(&b)
	}
	return b
}

@(private)
module_record :: proc(b: ^[dynamic]byte, stream: u16, c13_size: int, name, object: string) {
	put(b, 0)
	put_zeros(b, 28) // the first section contribution
	put16(b, 0, stream)
	put(b, 4 if stream != 0xFFFF else 0, 0, u32(c13_size))
	put16(b, 1, 0)
	put(b, 0, 0, 0)
	put_text(b, name)
	put_text(b, "\x00")
	put_text(b, object)
	put_text(b, "\x00")
	pad4(b)
}

@(private)
build_streams :: proc(s: ^Synthetic) {
	context.allocator = context.temp_allocator
	for &stream in s.streams { stream = {bytes = make([dynamic]byte)} }
	s.streams[S_LINK_INFO].missing = true

	info := &s.streams[S_INFO].bytes
	put(info, 20000404, 0x5F5F_5F5F, 1)
	put_zeros(info, 16) // the GUID
	put(info, 17)
	put_text(info, "/LinkInfo\x00/names\x00")
	put(info, 2, 4, 1, 0b1010, 0) // size, capacity, the present set, no deleted set
	put(info, 0, S_LINK_INFO, 10, S_NAMES)

	names := &s.streams[S_NAMES].bytes
	put(names, 0xEFFE_EFFE, 1, 15)
	put_text(names, "\x00a.odin\x00b.odin\x00")
	put(names, 0, 0) // no hash buckets, no names counted

	sections := &s.streams[S_SECTIONS].bytes
	for section in ([]struct {
			name:    string,
			address: u32,
		}{{".text\x00\x00\x00", 0x1000}, {".data\x00\x00\x00", 0x3000}}) {
		put_text(sections, section.name)
		put(sections, 0x100, section.address)
		put_zeros(sections, 24)
	}

	s.streams[S_MODULE_A].bytes = module_bytes(s.module_a[:])
	s.streams[S_MODULE_C].bytes = module_bytes(s.module_c[:])

	modules := make([dynamic]byte)
	module_record(&modules, S_MODULE_A, len(s.streams[S_MODULE_A].bytes) - 4, "ab.obj", "a.obj")
	module_record(&modules, 0xFFFF, 0, "* Linker *", "")
	module_record(&modules, S_MODULE_C, len(s.streams[S_MODULE_C].bytes) - 4, "c.obj", "c.obj")

	dbi := &s.streams[S_DBI].bytes
	put(dbi, 0xFFFF_FFFF, 19990903, 1)
	put16(dbi, 0xFFFF, 0, 0xFFFF, 0, 0xFFFF, 0)
	put(dbi, u32(len(modules)), 4, 0, 0, 0, 0, 22, 0) // substream sizes, MFC, optional, EC
	put16(dbi, 0, 0x8664)
	put(dbi, 0)
	append(dbi, ..modules[:])
	put(dbi, 0xF12E_BA2D) // the section contributions' version
	for i in 0 ..< 11 {
		switch i {
		case 4:
			put16(dbi, S_LINK_INFO) // an OMAP stream that is missing
		case 5:
			put16(dbi, S_SECTIONS)
		case:
			put16(dbi, 0xFFFF)
		}
	}
}

// The MSF file: the superblock, two free block maps, the block map, the
// directory, then each stream's blocks in turn.
@(private)
assemble :: proc(s: ^Synthetic) -> [dynamic]byte {
	blocks_of :: proc(size: int) -> int { return (size + SYNTHETIC_BLOCK - 1) / SYNTHETIC_BLOCK }
	listed := 0
	for stream in s.streams { listed += 0 if stream.missing else blocks_of(len(stream.bytes)) }
	directory_size := 4 + 4 * len(s.streams) + 4 * listed
	next := 4 + blocks_of(directory_size)

	directory := make([dynamic]byte, context.temp_allocator)
	put(&directory, u32(len(s.streams)))
	for stream in s.streams { put(&directory, 0xFFFF_FFFF if stream.missing else u32(len(stream.bytes))) }
	first_block := make([]int, len(s.streams), context.temp_allocator)
	for stream, i in s.streams {
		first_block[i] = next
		if stream.missing { continue } // a missing stream has no block list
		for _ in 0 ..< blocks_of(len(stream.bytes)) {
			put(&directory, u32(next))
			next += 1
		}
	}

	file := make([dynamic]byte, next * SYNTHETIC_BLOCK, context.temp_allocator)
	copy(file[:], "Microsoft C/C++ MSF 7.00\r\n\x1aDS\x00\x00\x00")
	set32(file[:], 32, SYNTHETIC_BLOCK)
	set32(file[:], 36, 1) // the free block map
	set32(file[:], 40, u32(next))
	set32(file[:], 44, u32(directory_size))
	set32(file[:], 52, 3) // the block map
	for i in 0 ..< blocks_of(directory_size) { set32(file[:], 3 * SYNTHETIC_BLOCK + 4 * i, u32(4 + i)) }
	copy(file[4 * SYNTHETIC_BLOCK:], directory[:])
	for stream, i in s.streams {
		if !stream.missing { copy(file[first_block[i] * SYNTHETIC_BLOCK:], stream.bytes[:]) }
	}
	return file
}

// Module A as one lines subsection, and the default file checksums unless
// checksums is false.
@(private)
only_lines :: proc(s: ^Synthetic, lines: []byte, checksums := true) {
	clear(&s.module_a)
	append(&s.module_a, Pdb_Subsection{0xF2, lines})
	if checksums { append(&s.module_a, Pdb_Subsection{0xF4, checksums_data(1, 8)}) }
}

// The bytes of a lines subsection's header, then those given.
@(private)
lines_header_and :: proc(offset: u32, flags: u16, code_size: u32, rest: ..u32) -> []byte {
	b := make([dynamic]byte, context.temp_allocator)
	put(&b, offset)
	put16(&b, 1, flags)
	put(&b, code_size)
	put(&b, ..rest)
	return b[:]
}

@(private)
Malformed :: struct {
	name:    string,
	modules: proc(s: ^Synthetic), // changes module A's subsections
	streams: proc(s: ^Synthetic), // changes the streams' bytes
	file:    proc(file: ^[dynamic]byte), // changes the MSF file
	want:    pdb.Error, // none for a file that must be read
}

// Offsets in the comments are those of the layout above.
@(private)
MALFORMED := [?]Malformed {
	// The superblock and the directory.
	{name = "msf.short", file = proc(f: ^[dynamic]byte) { resize(f, 10) }, want = {.Truncated, "MSF superblock", -1, 0}},
	{name = "msf.signature", file = proc(f: ^[dynamic]byte) { f[0] = 'X' }, want = {.Not_Msf, "MSF superblock", -1, 0}},
	{name = "msf.block-size", file = proc(f: ^[dynamic]byte) { set32(f[:], 32, 1000) }, want = {.Bad_Value, "MSF block size", -1, 32}},
	{name = "msf.blocks-past-end", file = proc(f: ^[dynamic]byte) { set32(f[:], 40, 12) }, want = {.Truncated, "MSF blocks", -1, 11 * 512}},
	{name = "msf.block-map", file = proc(f: ^[dynamic]byte) { set32(f[:], 52, 11) }, want = {.Bad_Block, "MSF block map", -1, 52}},
	{name = "msf.directory-size", file = proc(f: ^[dynamic]byte) { set32(f[:], 44, 512 * 129) }, want = {.Bad_Value, "MSF directory size", -1, 44}},
	{name = "msf.directory-block", file = proc(f: ^[dynamic]byte) { set32(f[:], 3 * 512, 11) }, want = {.Bad_Block, "stream directory", -1, 0}},
	{name = "msf.directory-short", file = proc(f: ^[dynamic]byte) { set32(f[:], 44, 2) }, want = {.Truncated, "stream directory", -1, 0}},
	{name = "msf.stream-count", file = proc(f: ^[dynamic]byte) { set32(f[:], 4 * 512, 1000) }, want = {.Truncated, "stream directory", -1, 4}},
	// Stream 1's size, then the block list of stream 8, the last.
	{name = "msf.stream-size", file = proc(f: ^[dynamic]byte) { set32(f[:], 4 * 512 + 8, 512 * 12) }, want = {.Bad_Value, "stream size", -1, 8}},
	{name = "msf.block-list", file = proc(f: ^[dynamic]byte) { set32(f[:], 44, 60) }, want = {.Truncated, "stream directory", -1, 60}},
	{name = "msf.stream-block", file = proc(f: ^[dynamic]byte) { set32(f[:], 4 * 512 + 44, 11) }, want = {.Bad_Block, "DBI stream", S_DBI, 0}},

	// The PDB info stream and /names. The named stream map's strings start
	// at 32; its second entry is at 77.
	{name = "info.missing", streams = proc(s: ^Synthetic) { s.streams[S_INFO].missing = true }, want = {.Missing_Stream, "PDB info stream", S_INFO, 0}},
	{name = "info.short", streams = proc(s: ^Synthetic) { resize(&s.streams[S_INFO].bytes, 10) }, want = {.Truncated, "PDB info header", S_INFO, 0}},
	{name = "names-map.cut", streams = proc(s: ^Synthetic) { resize(&s.streams[S_INFO].bytes, 80) }, want = {.Truncated, "named stream map", S_INFO, 77}},
	{name = "names-map.key-past", streams = proc(s: ^Synthetic) { set32(s.streams[S_INFO].bytes[:], 77, 17) }, want = {.Bad_Value, "named stream map", S_INFO, 32}},
	{name = "names-map.key-unended", streams = proc(s: ^Synthetic) { s.streams[S_INFO].bytes[48] = 'x' }, want = {.Truncated, "named stream map", S_INFO, 42}},
	{name = "names-map.no-names", streams = proc(s: ^Synthetic) { set32(s.streams[S_INFO].bytes[:], 61, 0b10) }, want = {.Missing_Stream, "/names", -1, 0}},
	{name = "names.missing", streams = proc(s: ^Synthetic) { set32(s.streams[S_INFO].bytes[:], 81, 99) }, want = {.Missing_Stream, "/names", 99, 0}},
	{name = "names.signature", streams = proc(s: ^Synthetic) { set32(s.streams[S_NAMES].bytes[:], 0, 0) }, want = {.Bad_Value, "/names header", S_NAMES, 0}},
	{name = "names.size", streams = proc(s: ^Synthetic) { set32(s.streams[S_NAMES].bytes[:], 8, 100) }, want = {.Truncated, "/names header", S_NAMES, 12}},

	// The DBI stream: its header is 64 bytes, the module list 232, the
	// section contributions 4, then the optional debug header at 300.
	{name = "dbi.missing", streams = proc(s: ^Synthetic) { s.streams[S_DBI].missing = true }, want = {.Missing_Stream, "DBI stream", S_DBI, 0}},
	{name = "dbi.old", streams = proc(s: ^Synthetic) { set32(s.streams[S_DBI].bytes[:], 0, 1) }, want = {.Unsupported, "DBI header", S_DBI, 0}},
	{name = "dbi.short", streams = proc(s: ^Synthetic) { resize(&s.streams[S_DBI].bytes, 40) }, want = {.Truncated, "DBI header", S_DBI, 40}},
	{name = "dbi.module-list", streams = proc(s: ^Synthetic) { set32(s.streams[S_DBI].bytes[:], 24, 1000) }, want = {.Truncated, "DBI module list", S_DBI, 64}},
	{name = "dbi.substreams", streams = proc(s: ^Synthetic) { set32(s.streams[S_DBI].bytes[:], 28, 1000) }, want = {.Truncated, "DBI substreams", S_DBI, 296}},
	{name = "dbi.optional", streams = proc(s: ^Synthetic) { set32(s.streams[S_DBI].bytes[:], 48, 100) }, want = {.Truncated, "DBI optional debug header", S_DBI, 300}},
	{
		name = "dbi.omap",
		streams = proc(s: ^Synthetic) {
			set16(s.streams[S_DBI].bytes[:], 308, S_OMAP)
			put(&s.streams[S_OMAP].bytes, 0x1000, 0x1000)
		},
		want = {.Unsupported, "OMAP address map", S_OMAP, 0},
	},
	{name = "dbi.omap-empty", streams = proc(s: ^Synthetic) { set16(s.streams[S_DBI].bytes[:], 308, S_OMAP) }},
	{name = "dbi.omap-past-directory", streams = proc(s: ^Synthetic) { set16(s.streams[S_DBI].bytes[:], 308, 99) }},
	{name = "dbi.no-optional", streams = proc(s: ^Synthetic) { set32(s.streams[S_DBI].bytes[:], 48, 0) }, want = {.Missing_Stream, "section headers", S_DBI, 300}},
	{name = "dbi.optional-short", streams = proc(s: ^Synthetic) { set32(s.streams[S_DBI].bytes[:], 48, 10) }, want = {.Missing_Stream, "section headers", S_DBI, 310}},
	{name = "sections.missing", streams = proc(s: ^Synthetic) { set16(s.streams[S_DBI].bytes[:], 310, S_LINK_INFO) }, want = {.Missing_Stream, "section headers", S_LINK_INFO, 0}},
	{name = "sections.size", streams = proc(s: ^Synthetic) { put_zeros(&s.streams[S_SECTIONS].bytes, 5) }, want = {.Truncated, "section headers", S_SECTIONS, 80}},

	// The module list: A at 64, the linker module at 144, C at 220. The
	// section contributions grow by what the list loses, so the optional
	// debug header stays where it was.
	{
		name = "module.record-cut",
		streams = proc(s: ^Synthetic) {
			set32(s.streams[S_DBI].bytes[:], 24, 100)
			set32(s.streams[S_DBI].bytes[:], 28, 136)
		},
		want = {.Truncated, "DBI module", S_DBI, 144},
	},
	{
		name = "module.name-unended",
		streams = proc(s: ^Synthetic) {
			set32(s.streams[S_DBI].bytes[:], 24, 231)
			set32(s.streams[S_DBI].bytes[:], 28, 5)
		},
		want = {.Truncated, "DBI module", S_DBI, 290},
	},
	{name = "module.stream-missing", streams = proc(s: ^Synthetic) { set16(s.streams[S_DBI].bytes[:], 98, 20) }, want = {.Missing_Stream, "module stream", 20, 0}},
	{name = "module.symbols", streams = proc(s: ^Synthetic) { set32(s.streams[S_DBI].bytes[:], 100, 1000) }, want = {.Truncated, "module stream", S_MODULE_A, 0}},
	{name = "module.c11", streams = proc(s: ^Synthetic) { set32(s.streams[S_DBI].bytes[:], 104, 4) }, want = {.Unsupported, "C11 line numbers", S_MODULE_A, 4}},
	{name = "module.c13", streams = proc(s: ^Synthetic) { set32(s.streams[S_DBI].bytes[:], 108, 1000) }, want = {.Truncated, "C13 line information", S_MODULE_A, 4}},

	// Module A's subsections: the last, the file checksums, starts at 240.
	{name = "subsection.header", streams = proc(s: ^Synthetic) { set32(s.streams[S_DBI].bytes[:], 108, 238) }, want = {.Truncated, "C13 subsection", S_MODULE_A, 240}},
	{name = "subsection.size", streams = proc(s: ^Synthetic) { set32(s.streams[S_MODULE_A].bytes[:], 244, 100) }, want = {.Truncated, "C13 subsection", S_MODULE_A, 248}},
	{name = "subsection.size-cut", streams = proc(s: ^Synthetic) { set32(s.streams[S_DBI].bytes[:], 108, 242) }, want = {.Truncated, "C13 subsection", S_MODULE_A, 244}},

	// Module A as one lines subsection, whose bytes start at 12.
	{name = "lines.offset", modules = proc(s: ^Synthetic) { only_lines(s, lines_header_and(0x10, 0, 4)[:2]) }, want = {.Truncated, "lines subsection", S_MODULE_A, 12}},
	{name = "lines.section", modules = proc(s: ^Synthetic) { only_lines(s, lines_header_and(0x10, 0, 4)[:5]) }, want = {.Truncated, "lines subsection", S_MODULE_A, 16}},
	{name = "lines.flags", modules = proc(s: ^Synthetic) { only_lines(s, lines_header_and(0x10, 0, 4)[:7]) }, want = {.Truncated, "lines subsection", S_MODULE_A, 18}},
	{name = "lines.header", modules = proc(s: ^Synthetic) { only_lines(s, lines_header_and(0x10, 0, 4)[:8]) }, want = {.Truncated, "lines subsection", S_MODULE_A, 20}},
	{name = "lines.no-blocks", modules = proc(s: ^Synthetic) { only_lines(s, lines_header_and(0x10, 0, 4)) }},
	{name = "block.file", modules = proc(s: ^Synthetic) { only_lines(s, lines_header_and(0x10, 0, 4, 0)[:14]) }, want = {.Truncated, "line block", S_MODULE_A, 24}},
	{name = "lines.section-zero", modules = proc(s: ^Synthetic) { only_lines(s, lines_data(0x10, 0, false, 4, {0, {{0, 1}}})) }, want = {.Bad_Value, "section number", S_MODULE_A, 16}},
	{name = "lines.section-past", modules = proc(s: ^Synthetic) { only_lines(s, lines_data(0x10, 3, false, 4, {0, {{0, 1}}})) }, want = {.Bad_Value, "section number", S_MODULE_A, 16}},
	{name = "lines.address", modules = proc(s: ^Synthetic) { only_lines(s, lines_data(0xFFFF_F000, 1, false, 4, {0, {{0, 1}}})) }, want = {.Bad_Value, "contribution address", S_MODULE_A, 12}},
	{name = "block.header", modules = proc(s: ^Synthetic) { only_lines(s, lines_header_and(0x10, 0, 4, 0)) }, want = {.Truncated, "line block", S_MODULE_A, 28}},
	{name = "block.size-cut", modules = proc(s: ^Synthetic) { only_lines(s, lines_header_and(0x10, 0, 4, 0, 1)) }, want = {.Truncated, "line block", S_MODULE_A, 32}},
	{name = "block.size", modules = proc(s: ^Synthetic) { only_lines(s, lines_header_and(0x10, 0, 4, 0, 1, 21, 0, 1)) }, want = {.Bad_Value, "line block", S_MODULE_A, 32}},
	{name = "block.entries", modules = proc(s: ^Synthetic) { only_lines(s, lines_header_and(0x10, 0, 4, 0, 2, 28, 0, 1)) }, want = {.Truncated, "line block", S_MODULE_A, 36}},
	{name = "block.columns", modules = proc(s: ^Synthetic) { only_lines(s, lines_header_and(0x10, 1, 4, 0, 1, 24, 0, 1)) }, want = {.Truncated, "line block", S_MODULE_A, 44}},
	{name = "file.id", modules = proc(s: ^Synthetic) { only_lines(s, lines_data(0x10, 1, false, 4, {100, {{0, 1}}})) }, want = {.Bad_Value, "file id", S_MODULE_A, 24}},
	{name = "file.no-checksums", modules = proc(s: ^Synthetic) { only_lines(s, lines_data(0x10, 1, false, 4, {0, {{0, 1}}}), false) }, want = {.Bad_Value, "file id", S_MODULE_A, 24}},
	{
		name = "file.name-past",
		modules = proc(s: ^Synthetic) {
			clear(&s.module_a)
			append(&s.module_a, Pdb_Subsection{0xF2, lines_data(0x10, 1, false, 4, {0, {{0, 1}}})})
			append(&s.module_a, Pdb_Subsection{0xF4, checksums_data(100)})
		},
		want = {.Bad_Value, "file name", S_NAMES, 12},
	},
	// The NUL after "b.odin", at 26 in /names.
	{name = "file.name-unended", streams = proc(s: ^Synthetic) { s.streams[S_NAMES].bytes[26] = 'x' }, want = {.Truncated, "file name", S_NAMES, 20}},
	{name = "line.order", modules = proc(s: ^Synthetic) { only_lines(s, lines_data(0x10, 1, false, 8, {0, {{4, 1}, {0, 2}}})) }, want = {.Bad_Value, "line offset", S_MODULE_A, 44}},
	{name = "line.past-code", modules = proc(s: ^Synthetic) { only_lines(s, lines_data(0x10, 1, false, 4, {0, {{4, 1}}})) }, want = {.Bad_Value, "line offset", S_MODULE_A, 36}},
}
