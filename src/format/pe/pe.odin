// The PE32+ writer (src/format/pe): a Windows x64 console program from its
// machine code, the functions it imports by name and the fixups between them.
// The layout is the usual one (docs/formats.md): the MS-DOS header and stub,
// the PE headers, then .text and, when there are imports, .rdata. Format:
// Microsoft's "PE Format" (learn.microsoft.com/windows/win32/debug/pe-format).
package pe

import "core:fmt"

// Functions imported by name from one DLL.
Import :: struct {
	dll:     string, // "kernel32.dll"
	symbols: []string, // "ExitProcess"
}

// The import address table's entry for imports[dll].symbols[symbol]: the
// address of the function once the loader has filled it in.
Import_Slot :: struct {
	dll, symbol: int,
}

// An offset in the code, up to and including its end.
Code_Offset :: distinct int

Target :: union {
	Import_Slot,
	Code_Offset,
}

// A 32-bit field in the code that gets the distance from the field's end to
// target + addend, as a rip-relative operand or a near call does when the
// field ends its instruction (COFF's IMAGE_REL_AMD64_REL32). An instruction
// with an immediate after the field has the immediate's size taken off the
// addend.
Fixup :: struct {
	offset: int, // of the field in the code
	target: Target,
	addend: i64,
}

// The unwind data of one function of the code: its RUNTIME_FUNCTION entry in
// .pdata, and its UNWIND_INFO in .xdata, which the target made (Windows x64
// exception handling, learn.microsoft.com/cpp/build/exception-handling-x64).
Unwind :: struct {
	begin, end: int, // offsets in the code: the function's first byte and the one after its last
	info:       []byte, // UNWIND_INFO, a multiple of 4 bytes
}

Program :: struct {
	code:      []byte,
	entry:     int, // an offset in the code
	imports:   []Import,
	fixups:    []Fixup, // in order of offset, none overlapping
	functions: []Unwind, // in order of begin, none overlapping
}

// Why a program cannot be written. A correct program can meet the first
// three: a fixup out of range (E0801), an image too large (E0903), no memory
// (E0904). The others are faults of what made the program (E0999).
Error_Kind :: enum u8 {
	None,
	Fixup_Range, // a fixup's distance does not fit in 32 bits
	Too_Large, // the image would pass 4 GiB, the reach of its 32-bit sizes
	Out_Of_Memory,
	Entry_Outside, // the entry is not an offset in the code
	Fixup_Outside, // a fixup's field is not wholly in the code
	Fixup_Order, // a fixup starts before the end of the one before it
	Target_Outside, // a fixup refers to no import slot or to no offset of the code
	Name_Invalid, // a DLL or symbol name is empty or holds a NUL
	Unwind_Outside, // a function of the unwind data is empty or not wholly in the code
	Unwind_Order, // a function of the unwind data starts before the end of the one before it
	Unwind_Info, // an UNWIND_INFO is not a whole number of 4-byte units, at least one
}

Error :: struct {
	kind:  Error_Kind,
	index: int, // the fixup, the import (Name_Invalid) or the function (Unwind_*) at fault
	// Fixup_Range: the distance the field would need; Too_Large: the size
	// the image would have in memory
	value: i128,
}

IMAGE_BASE :: 0x1_4000_0000
SECTION_ALIGNMENT :: 0x1000
FILE_ALIGNMENT :: 0x200

// Where the image keeps each part, in the file and in memory (RVA).
TEXT_RVA :: SECTION_ALIGNMENT
// The MS-DOS header and its stub, then "PE\0\0" (e_lfanew).
PE_OFFSET :: 0x80
OPTIONAL_HEADER_OFFSET :: PE_OFFSET + 4 + size_of(Coff_Header)
// Where CheckSum sits in the file; it counts as zero when summed.
CHECKSUM_OFFSET :: OPTIONAL_HEADER_OFFSET + int(offset_of(Optional_Header, checksum))
SECTION_TABLE_OFFSET :: OPTIONAL_HEADER_OFFSET + size_of(Optional_Header)
// The headers fit in one file alignment with one or two sections.
HEADERS_SIZE :: FILE_ALIGNMENT
#assert(SECTION_TABLE_OFFSET + 2 * size_of(Section_Header) <= HEADERS_SIZE)

// Writes program as an executable image in allocator.
write :: proc(program: Program, allocator := context.allocator) -> (image: []byte, err: Error) {
	layout: Layout
	if layout, err = lay_out(program); err.kind != .None { return }
	if err = check(program, layout); err.kind != .None { return }

	buffer, failed := make([]byte, layout.file_size, allocator)
	if failed != nil { return nil, {kind = .Out_Of_Memory} }
	write_headers(buffer, program, layout)
	copy(buffer[HEADERS_SIZE:], program.code)
	if len(program.imports) > 0 { write_imports(buffer[layout.rdata_file:], program.imports, layout) }
	write_unwind(buffer[layout.rdata_file:], program.functions, layout)

	text := buffer[HEADERS_SIZE:][:len(program.code)]
	for fixup in program.fixups {
		rva, _ := target_rva(program, fixup.target, layout) // found: check looked
		put(text[fixup.offset:], u32le(u32(i32(distance(fixup, rva)))))
	}

	put(buffer[CHECKSUM_OFFSET:], u32le(checksum(buffer)))
	return buffer, {}
}

// The image's checksum, as Windows' CheckSumMappedFile gives it: the sum of
// its 16-bit little-endian words with each carry added back in, the CheckSum
// field counted as zero, plus the length of the image.
checksum :: proc(image: []byte) -> u32 {
	sum: u32
	for i := 0; i < len(image); i += 2 {
		word := u32(image[i])
		if i + 1 < len(image) { word |= u32(image[i + 1]) << 8 }
		if i >= CHECKSUM_OFFSET && i < CHECKSUM_OFFSET + 4 { word = 0 }
		sum += word
		sum = (sum & 0xFFFF) + (sum >> 16)
	}
	return sum + u32(len(image))
}

// The diagnostic of docs/diagnostics.md for err: its code, its arguments by
// name, and its message, all in allocator.
Arg :: struct {
	name, value: string,
}

Diagnostic :: struct {
	code:    string,
	args:    []Arg,
	message: string,
}

diagnose :: proc(program: Program, err: Error, allocator := context.allocator) -> Diagnostic {
	context.allocator = allocator
	location: string
	switch err.kind {
	case .Fixup_Range:
		fixup := program.fixups[err.index]
		// check found the target before it measured the fixup, so one that is
		// not an import slot is an offset of the code, which fmt writes as the
		// value the union holds.
		target: string
		if slot, imported := fixup.target.(Import_Slot); imported {
			target = fmt.aprintf("%s!%s", program.imports[slot.dll].dll, program.imports[slot.dll].symbols[slot.symbol])
		} else {
			target = fmt.aprintf(".text+0x%X", fixup.target)
		}
		args := make([]Arg, 4)
		args[0] = {"kind", "rel32"}
		args[1] = {"place", fmt.aprintf(".text+0x%X", fixup.offset)}
		args[2] = {"target", target}
		args[3] = {"value", hex(err.value)}
		message := fmt.aprintf("%s fixup at %s to %s needs %s, out of its range", args[0].value, args[1].value, args[2].value, args[3].value)
		return {"E0801", args, message}
	case .Entry_Outside:
		location = fmt.aprintf("the PE writer: the entry %s is outside the code", hex(i128(program.entry)))
	case .Fixup_Outside:
		location = fmt.aprintf("the PE writer: fixup %d at %s is not wholly in the code", err.index, hex(i128(program.fixups[err.index].offset)))
	case .Fixup_Order:
		location = fmt.aprintf("the PE writer: fixup %d starts before the end of fixup %d", err.index, err.index - 1)
	case .Target_Outside:
		location = fmt.aprintf("the PE writer: fixup %d refers to nothing in the image", err.index)
	case .Name_Invalid:
		location = fmt.aprintf("the PE writer: import %d has an empty name or a NUL in one", err.index)
	case .Unwind_Outside:
		f := program.functions[err.index]
		location = fmt.aprintf("the PE writer: function %d of the unwind data, %s to %s, is empty or not wholly in the code", err.index, hex(i128(f.begin)), hex(i128(f.end)))
	case .Unwind_Order:
		location = fmt.aprintf("the PE writer: function %d of the unwind data starts before the end of function %d", err.index, err.index - 1)
	case .Unwind_Info:
		location = fmt.aprintf("the PE writer: the UNWIND_INFO of function %d has %d bytes, where 4 or more in fours are needed", err.index, len(program.functions[err.index].info))
	case .Too_Large:
		args := make([]Arg, 1)
		args[0] = {"size", fmt.aprintf("%d", err.value)}
		return {"E0903", args, fmt.aprintf("the image would be %s bytes, past the 4 GiB a PE image can hold", args[0].value)}
	case .Out_Of_Memory:
		args := make([]Arg, 1)
		args[0] = {"doing", "writing the PE image"}
		return {"E0904", args, fmt.aprintf("out of memory while %s", args[0].value)}
	case .None:
		location = "the PE writer: no error"
	}
	args := make([]Arg, 1)
	args[0] = {"where", location}
	return {"E0999", args, fmt.aprintf("internal error in %s; this is a bug in aasm", location)}
}

// A signed value in hexadecimal: 0x80000000, -0x80000001.
@(private = "file")
hex :: proc(value: i128) -> string {
	if value < 0 { return fmt.aprintf("-0x%X", -value) }
	return fmt.aprintf("0x%X", value)
}

// Where each part of the image goes. Offsets in .rdata count from its start.
@(private)
Layout :: struct {
	text_raw:   int, // .text's size in the file
	rdata_rva:  int,
	rdata_file: int, // where .rdata starts in the file
	rdata_size: int, // its bytes before the file alignment's padding
	rdata_raw:  int,
	image_size: int, // SizeOfImage
	file_size:  int,
	// In .rdata: the import address table, the import directory, the lookup
	// tables (a copy of the address table that the loader keeps), the hints
	// and names, the DLL names.
	slots:      int, // entries of the address table, each DLL's ended by a zero
	directory:  int,
	lookup:     int,
	names:      int,
	dll_names:  int,
	// Then the unwind data: each function's UNWIND_INFO (.xdata), 4-byte
	// aligned, then the RUNTIME_FUNCTION entries (.pdata) the Exception
	// directory points to.
	xdata:      int,
	pdata:      int,
}

// IMAGE_RUNTIME_FUNCTION_ENTRY.
@(private)
Runtime_Function :: struct #packed {
	begin, end, unwind_info: u32le, // RVAs
}
#assert(size_of(Runtime_Function) == 12)

@(private)
lay_out :: proc(program: Program) -> (layout: Layout, err: Error) {
	names_size := 0
	dll_names_size := 0
	for i in program.imports {
		layout.slots += len(i.symbols) + 1
		dll_names_size += len(i.dll) + 1
		// A hint, the name, its NUL, and a byte to keep the next one even.
		for s in i.symbols { names_size += align(2 + len(s) + 1, 2) }
	}

	if len(program.imports) > 0 {
		layout.directory = 8 * layout.slots
		layout.lookup = align(layout.directory + size_of(Import_Descriptor) * (len(program.imports) + 1), 8)
		layout.names = layout.lookup + 8 * layout.slots
		layout.dll_names = layout.names + names_size
		layout.rdata_size = layout.dll_names + dll_names_size
	}
	if len(program.functions) > 0 {
		layout.xdata = align(layout.rdata_size, 4)
		layout.pdata = layout.xdata
		for f in program.functions { layout.pdata += len(f.info) } // each a multiple of 4: check refuses others
		layout.rdata_size = layout.pdata + size_of(Runtime_Function) * len(program.functions)
	}

	layout.text_raw = align(len(program.code), FILE_ALIGNMENT)
	layout.rdata_rva = TEXT_RVA + align(len(program.code), SECTION_ALIGNMENT)
	layout.rdata_file = HEADERS_SIZE + layout.text_raw
	layout.rdata_raw = align(layout.rdata_size, FILE_ALIGNMENT)
	layout.image_size = layout.rdata_rva + align(layout.rdata_size, SECTION_ALIGNMENT)
	layout.file_size = layout.rdata_file + layout.rdata_raw
	if layout.image_size > int(max(u32)) { return layout, {kind = .Too_Large, value = i128(layout.image_size)} }
	return layout, {}
}

// Every offset, index and name is checked before anything is written.
@(private)
check :: proc(program: Program, layout: Layout) -> Error {
	if program.entry < 0 || program.entry >= len(program.code) { return {kind = .Entry_Outside} }
	for i, n in program.imports {
		if !valid_name(i.dll) { return {kind = .Name_Invalid, index = n} }
		for s in i.symbols {
			if !valid_name(s) { return {kind = .Name_Invalid, index = n} }
		}
	}
	end := 0
	for fixup, n in program.fixups {
		if fixup.offset < 0 || fixup.offset > len(program.code) - 4 { return {kind = .Fixup_Outside, index = n} }
		if fixup.offset < end { return {kind = .Fixup_Order, index = n} }
		end = fixup.offset + 4
		rva, found := target_rva(program, fixup.target, layout)
		if !found { return {kind = .Target_Outside, index = n} }
		value := distance(fixup, rva)
		if value < i128(min(i32)) || value > i128(max(i32)) { return {kind = .Fixup_Range, index = n, value = value} }
	}
	end = 0
	for f, n in program.functions {
		if f.begin < 0 || f.begin >= f.end || f.end > len(program.code) { return {kind = .Unwind_Outside, index = n} }
		if f.begin < end { return {kind = .Unwind_Order, index = n} }
		end = f.end
		if len(f.info) == 0 || len(f.info) % 4 != 0 { return {kind = .Unwind_Info, index = n} }
	}
	return {}
}

// Writes each function's UNWIND_INFO and its RUNTIME_FUNCTION entry into
// rdata, which is zero there.
@(private = "file")
write_unwind :: proc(rdata: []byte, functions: []Unwind, layout: Layout) {
	info := layout.xdata
	for f, n in functions {
		copy(rdata[info:], f.info)
		put(rdata[layout.pdata + n * size_of(Runtime_Function):], Runtime_Function{
			begin = u32le(TEXT_RVA + f.begin),
			end = u32le(TEXT_RVA + f.end),
			unwind_info = u32le(layout.rdata_rva + info),
		})
		info += len(f.info)
	}
}

// The distance a fixup's field gets to its target's rva, wide enough that no
// addend wraps it.
@(private = "file")
distance :: proc(fixup: Fixup, rva: i64) -> i128 {
	return i128(rva) + i128(fixup.addend) - i128(TEXT_RVA + fixup.offset + 4)
}

@(private = "file")
valid_name :: proc(name: string) -> bool {
	if len(name) == 0 { return false }
	for c in transmute([]byte)name {
		if c == 0 { return false }
	}
	return true
}

// The address a fixup's distance is measured to, before its addend, and
// whether the target is in the image: an import slot of the program, or an
// offset of its code up to and including its end. Each DLL has its symbols'
// slots and a zero after them; there are few DLLs, so they are counted here
// rather than kept.
@(private = "file")
target_rva :: proc(program: Program, target: Target, layout: Layout) -> (rva: i64, found: bool) {
	if slot, imported := target.(Import_Slot); imported {
		if slot.dll < 0 || slot.dll >= len(program.imports) || slot.symbol < 0 || slot.symbol >= len(program.imports[slot.dll].symbols) { return }
		index := slot.symbol
		for i in program.imports[:slot.dll] { index += len(i.symbols) + 1 }
		return i64(layout.rdata_rva + 8 * index), true
	}
	offset, in_code := target.(Code_Offset)
	if !in_code || offset < 0 || int(offset) > len(program.code) { return }
	return i64(TEXT_RVA + int(offset)), true
}
