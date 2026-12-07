// The headers and the import tables of the image, field by field as winnt.h
// and Microsoft's "PE Format" name them.
package pe

import "core:mem"

// The MS-DOS header (IMAGE_DOS_HEADER). Its fields describe the stub after it
// as an MS-DOS program of 0x80 bytes; e_lfanew points to the PE headers.
@(private)
Dos_Header :: struct #packed {
	magic:             [2]u8, // "MZ"
	last_page_bytes:   u16le, // e_cblp
	pages:             u16le, // e_cp
	relocations:       u16le,
	header_paragraphs: u16le,
	min_alloc:         u16le, // paragraphs the program needs beyond its file
	max_alloc:         u16le,
	ss, sp:            u16le,
	checksum:          u16le,
	ip, cs:            u16le,
	relocation_table:  u16le, // e_lfarlc
	overlay:           u16le,
	reserved:          [4]u16le,
	oem_id, oem_info:  u16le,
	reserved2:         [10]u16le,
	pe_offset:         u32le, // e_lfanew
}
#assert(size_of(Dos_Header) == 0x40)

// The stub MS-DOS runs: it prints why it cannot run the program and exits
// with 1. 8086 code, then the text the print call reads, up to its "$".
@(private)
DOS_STUB := [?]u8{
	0x0E, //               push cs
	0x1F, //               pop ds
	0xBA, 0x0E, 0x00, //   mov dx, 0x000E: the text, after these 14 bytes
	0xB4, 0x09, //         mov ah, 9: print the text at ds:dx
	0xCD, 0x21, //         int 0x21
	0xB8, 0x01, 0x4C, //   mov ax, 0x4C01: exit with 1
	0xCD, 0x21, //         int 0x21
	'T', 'h', 'i', 's', ' ', 'p', 'r', 'o', 'g', 'r', 'a', 'm', ' ', 'c', 'a', 'n', 'n', 'o', 't', ' ',
	'b', 'e', ' ', 'r', 'u', 'n', ' ', 'i', 'n', ' ', 'D', 'O', 'S', ' ', 'm', 'o', 'd', 'e', '.',
	'\r', '\r', '\n', '$',
}
#assert(size_of(Dos_Header) + len(DOS_STUB) <= PE_OFFSET)

// IMAGE_FILE_HEADER.
@(private)
Coff_Header :: struct #packed {
	machine:              u16le,
	sections:             u16le,
	time_date_stamp:      u32le,
	symbol_table:         u32le,
	symbols:              u32le,
	optional_header_size: u16le,
	characteristics:      u16le,
}
#assert(size_of(Coff_Header) == 20)

@(private)
Data_Directory :: struct #packed {
	rva, size: u32le,
}

// IMAGE_OPTIONAL_HEADER64.
@(private)
Optional_Header :: struct #packed {
	magic:                    u16le,
	linker_major:             u8,
	linker_minor:             u8,
	code_size:                u32le,
	initialized_data_size:    u32le,
	uninitialized_data_size:  u32le,
	entry:                    u32le,
	code_base:                u32le,
	image_base:               u64le,
	section_alignment:        u32le,
	file_alignment:           u32le,
	os_major, os_minor:       u16le,
	image_major, image_minor: u16le,
	subsystem_major:          u16le,
	subsystem_minor:          u16le,
	win32_version:            u32le,
	image_size:               u32le,
	headers_size:             u32le,
	checksum:                 u32le,
	subsystem:                u16le,
	dll_characteristics:      u16le,
	stack_reserve:            u64le,
	stack_commit:             u64le,
	heap_reserve:             u64le,
	heap_commit:              u64le,
	loader_flags:             u32le,
	directory_count:          u32le,
	directories:              [16]Data_Directory,
}
#assert(size_of(Optional_Header) == 240)

// IMAGE_SECTION_HEADER.
@(private)
Section_Header :: struct #packed {
	name:                [8]u8,
	virtual_size:        u32le,
	rva:                 u32le,
	raw_size:            u32le,
	raw_offset:          u32le,
	relocations_offset:  u32le,
	line_numbers_offset: u32le,
	relocation_count:    u16le,
	line_number_count:   u16le,
	characteristics:     u32le,
}
#assert(size_of(Section_Header) == 40)

// IMAGE_IMPORT_DESCRIPTOR.
@(private)
Import_Descriptor :: struct #packed {
	lookup_table:    u32le, // OriginalFirstThunk
	time_date_stamp: u32le,
	forwarder_chain: u32le,
	name:            u32le,
	address_table:   u32le, // FirstThunk
}
#assert(size_of(Import_Descriptor) == 20)

@(private = "file")
MACHINE_AMD64 :: 0x8664
@(private = "file")
FILE_EXECUTABLE_IMAGE :: 0x0002
@(private = "file")
FILE_LARGE_ADDRESS_AWARE :: 0x0020
@(private = "file")
MAGIC_PE32_PLUS :: 0x20B
@(private = "file")
SUBSYSTEM_WINDOWS_CUI :: 3
// ASLR above 4 GiB, ASLR, data never executable, and no Remote Desktop
// compatibility shims, which a program of today never needs (link.exe sets
// this last one on every program too).
@(private = "file")
DLL_HIGH_ENTROPY_VA :: 0x0020
@(private = "file")
DLL_DYNAMIC_BASE :: 0x0040
@(private = "file")
DLL_NX_COMPAT :: 0x0100
@(private = "file")
DLL_TERMINAL_SERVER_AWARE :: 0x8000
@(private = "file")
DIRECTORY_IMPORT :: 1
@(private = "file")
DIRECTORY_EXCEPTION :: 3
@(private = "file")
DIRECTORY_IAT :: 12
@(private = "file")
SECTION_CODE :: 0x0000_0020
@(private = "file")
SECTION_INITIALIZED_DATA :: 0x0000_0040
@(private = "file")
SECTION_EXECUTE :: 0x2000_0000
@(private = "file")
SECTION_READ :: 0x4000_0000

// Writes the headers of program into the first HEADERS_SIZE bytes of image,
// which are zero; the checksum is left for last.
@(private)
write_headers :: proc(image: []byte, program: Program, layout: Layout) {
	put(image, Dos_Header{
		magic = {'M', 'Z'},
		last_page_bytes = PE_OFFSET,
		pages = 1,
		header_paragraphs = size_of(Dos_Header) / 16,
		min_alloc = 0x10, // 256 bytes for the stack below
		max_alloc = 0xFFFF,
		sp = 0x100,
		relocation_table = size_of(Dos_Header),
		pe_offset = PE_OFFSET,
	})
	copy(image[size_of(Dos_Header):], DOS_STUB[:])
	copy(image[PE_OFFSET:], "PE\x00\x00")

	imports := len(program.imports) > 0
	rdata := layout.rdata_size > 0 // imports, unwind data or both
	put(image[PE_OFFSET + 4:], Coff_Header{
		machine = MACHINE_AMD64,
		sections = 2 if rdata else 1,
		optional_header_size = size_of(Optional_Header),
		characteristics = FILE_EXECUTABLE_IMAGE | FILE_LARGE_ADDRESS_AWARE,
	})

	optional := Optional_Header{
		magic = MAGIC_PE32_PLUS,
		code_size = u32le(layout.text_raw),
		initialized_data_size = u32le(layout.rdata_raw),
		entry = u32le(TEXT_RVA + program.entry),
		code_base = TEXT_RVA,
		image_base = IMAGE_BASE,
		section_alignment = SECTION_ALIGNMENT,
		file_alignment = FILE_ALIGNMENT,
		os_major = 6,
		subsystem_major = 6,
		image_size = u32le(layout.image_size),
		headers_size = HEADERS_SIZE,
		subsystem = SUBSYSTEM_WINDOWS_CUI,
		dll_characteristics = DLL_HIGH_ENTROPY_VA | DLL_DYNAMIC_BASE | DLL_NX_COMPAT | DLL_TERMINAL_SERVER_AWARE,
		stack_reserve = 0x10_0000,
		stack_commit = 0x1000,
		heap_reserve = 0x10_0000,
		heap_commit = 0x1000,
		directory_count = len(Optional_Header{}.directories),
	}
	if imports {
		rva := u32le(layout.rdata_rva)
		optional.directories[DIRECTORY_IMPORT] = {rva + u32le(layout.directory), u32le(size_of(Import_Descriptor) * (len(program.imports) + 1))}
		optional.directories[DIRECTORY_IAT] = {rva, u32le(8 * layout.slots)}
	}
	if len(program.functions) > 0 {
		optional.directories[DIRECTORY_EXCEPTION] = {u32le(layout.rdata_rva + layout.pdata), u32le(size_of(Runtime_Function) * len(program.functions))}
	}
	put(image[OPTIONAL_HEADER_OFFSET:], optional)

	put(image[SECTION_TABLE_OFFSET:], Section_Header{
		name = {'.', 't', 'e', 'x', 't', 0, 0, 0},
		virtual_size = u32le(len(program.code)),
		rva = TEXT_RVA,
		raw_size = u32le(layout.text_raw),
		raw_offset = HEADERS_SIZE,
		characteristics = SECTION_CODE | SECTION_EXECUTE | SECTION_READ,
	})
	if rdata {
		put(image[SECTION_TABLE_OFFSET + size_of(Section_Header):], Section_Header{
			name = {'.', 'r', 'd', 'a', 't', 'a', 0, 0},
			virtual_size = u32le(layout.rdata_size),
			rva = u32le(layout.rdata_rva),
			raw_size = u32le(layout.rdata_raw),
			raw_offset = u32le(layout.rdata_file),
			characteristics = SECTION_INITIALIZED_DATA | SECTION_READ,
		})
	}
}

// Writes the import tables into rdata, which is zero: the address table, the
// directory with its zero entry at the end, the lookup tables, the hints and
// names, and the DLL names. Both tables hold each name's RVA until the loader
// puts the function's address into the address table.
@(private)
write_imports :: proc(rdata: []byte, imports: []Import, layout: Layout) {
	slot := 0
	name := layout.names
	dll_name := layout.dll_names
	for i, n in imports {
		put(rdata[layout.directory + n * size_of(Import_Descriptor):], Import_Descriptor{
			lookup_table = u32le(layout.rdata_rva + layout.lookup + 8 * slot),
			name = u32le(layout.rdata_rva + dll_name),
			address_table = u32le(layout.rdata_rva + 8 * slot),
		})
		copy(rdata[dll_name:], i.dll)
		dll_name += len(i.dll) + 1

		for s in i.symbols {
			entry := u64le(layout.rdata_rva + name)
			put(rdata[8 * slot:], entry)
			put(rdata[layout.lookup + 8 * slot:], entry)
			// The hint, an index into the DLL's export names, stays 0: the
			// loader then looks the name up.
			copy(rdata[name + 2:], s)
			name += align(2 + len(s) + 1, 2)
			slot += 1
		}
		slot += 1 // the zero that ends this DLL's tables
	}
}

// value rounded up to a multiple of alignment, a power of two.
@(private)
align :: proc(value, alignment: int) -> int {
	return (value + alignment - 1) & ~(alignment - 1)
}

// value's bytes at the start of b, little-endian as its type says.
@(private)
put :: proc(b: []byte, value: $T) {
	value := value
	copy(b[:size_of(T)], mem.ptr_to_bytes(&value))
}
