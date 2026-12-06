// Reads the line tables of a PDB into a table from addresses to files and
// lines: the MSF container, the PDB info stream's /names, the DBI stream's
// module list and section headers, and each module's C13 line subsections.
// `aasm cover` (docs/QUALITY.md) puts its breakpoints from this table.
//
// Everything read is checked before it is used. A malformed or truncated PDB
// gives an Error that names the structure at fault and where it is, never a
// crash, and every allocation failure comes back as .Out_Of_Memory.
//
// The format is Microsoft's, as published in github.com/microsoft/microsoft-pdb
// (PDB/msf/msf.cpp, PDB/dbi/dbi.h, include/cvinfo.h) and in LLVM's PDB
// documentation (llvm.org/docs/PDB).
package pdb

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"

// A run of code that belongs to one source line.
Line :: struct {
	rva:  u32, // the first byte of its code, relative to the image base
	size: u32, // its bytes of code
	file: int, // into Table.files
	line: u32, // 1-based
}

// The code that one lines subsection covers. Compilers write one per
// procedure, so a Range is where a procedure's code lies.
Range :: struct {
	rva:  u32,
	size: u32,
}

Table :: struct {
	files:     []string, // as the compiler wrote them, each once
	lines:     []Line, // by rva; never empty, never a hidden line
	ranges:    []Range, // by rva
	allocator: runtime.Allocator,
}

Error_Kind :: enum u8 {
	None,
	Cannot_Read, // the file cannot be read
	Not_Msf, // no MSF 7.00 signature
	Truncated, // a structure runs past the end of what holds it
	Bad_Block, // a block number past the file's last block
	Bad_Value, // a field holds a value the format does not allow
	Missing_Stream, // a stream the line table needs is not there
	Unsupported, // a valid form this reader does not read
	Out_Of_Memory,
}

// What went wrong, and where. offset counts bytes from the start of what
// holds the structure: the file for the superblock, the stream directory for
// its own fields, otherwise stream number `stream`.
Error :: struct {
	kind:   Error_Kind,
	what:   string, // the structure at fault, such as "DBI header"
	stream: int, // -1 for the file and the stream directory
	offset: int,
}

@(private)
KIND_TEXT := [Error_Kind]string {
	.None           = "no error",
	.Cannot_Read    = "cannot be read",
	.Not_Msf        = "is not an MSF 7.00 file",
	.Truncated      = "runs past the end of what holds it",
	.Bad_Block      = "names a block past the end of the file",
	.Bad_Value      = "holds a value the format does not allow",
	.Missing_Stream = "is missing",
	.Unsupported    = "is in a form this reader does not read",
	.Out_Of_Memory  = "could not be read: out of memory",
}

// One line, such as "pdb: DBI header (stream 3, byte 0) is in a form this
// reader does not read".
describe :: proc(err: Error, allocator := context.allocator) -> string {
	if err.stream < 0 {
		return fmt.aprintf("pdb: %s (byte %d) %s", err.what, err.offset, KIND_TEXT[err.kind], allocator = allocator)
	}
	return fmt.aprintf("pdb: %s (stream %d, byte %d) %s", err.what, err.stream, err.offset, KIND_TEXT[err.kind], allocator = allocator)
}

read_file :: proc(path: string, allocator := context.allocator) -> (table: Table, err: Error) {
	data, read_err := os.read_entire_file(path, allocator)
	if read_err != nil { return {}, Error{kind = .Cannot_Read, what = path, stream = -1} }
	defer delete(data, allocator)
	return read(data, allocator)
}

// Reads the line tables of the PDB in data. The table is allocated with
// allocator and does not refer to data.
read :: proc(data: []byte, allocator := context.allocator) -> (table: Table, err: Error) {
	r := Reader {
		file      = data,
		allocator = allocator,
	}
	r.files.allocator = allocator
	r.file_names.allocator = allocator
	r.lines.allocator = allocator
	r.ranges.allocator = allocator
	defer free_scratch(&r)

	if !read_tables(&r) {
		for name in r.files { delete(name, allocator) }
		delete(r.files)
		delete(r.lines)
		delete(r.ranges)
		return {}, r.err
	}
	sort_lines(r.lines[:])
	sort_ranges(r.ranges[:])
	return Table{files = r.files[:], lines = r.lines[:], ranges = r.ranges[:], allocator = allocator}, {}
}

destroy :: proc(table: Table) {
	for name in table.files { delete(name, table.allocator) }
	delete(table.files, table.allocator)
	delete(table.lines, table.allocator)
	delete(table.ranges, table.allocator)
}

// The line whose code holds rva.
lookup :: proc(table: Table, rva: u32) -> (line: Line, ok: bool) {
	// The first line that starts after rva; the one before it may hold rva.
	low, high := 0, len(table.lines)
	for low < high {
		middle := low + (high - low) / 2
		if table.lines[middle].rva <= rva {
			low = middle + 1
		} else {
			high = middle
		}
	}
	if low == 0 { return }
	line = table.lines[low - 1]
	if rva - line.rva >= line.size { return {}, false }
	return line, true
}

// In place, with no allocation. Code folded by the linker gives two entries
// one address; size, then file and line, keep their order the same every time.
@(private)
sort_lines :: proc(lines: []Line) {
	slice.sort_by(lines, proc(a, b: Line) -> bool {
		if a.rva != b.rva { return a.rva < b.rva }
		if a.size != b.size { return a.size < b.size }
		if a.file != b.file { return a.file < b.file }
		return a.line < b.line
	})
}

@(private)
sort_ranges :: proc(ranges: []Range) {
	slice.sort_by(ranges, proc(a, b: Range) -> bool {
		if a.rva != b.rva { return a.rva < b.rva }
		return a.size < b.size
	})
}
