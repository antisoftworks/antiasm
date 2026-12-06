// The MSF container: a superblock, a stream directory, and streams spread
// over fixed-size blocks.
package pdb

import "base:runtime"

@(private)
MSF_MAGIC :: "Microsoft C/C++ MSF 7.00\r\n\x1aDS\x00\x00\x00"

// The size of a stream that does not exist.
@(private)
NIL_SIZE :: 0xFFFF_FFFF

@(private)
Reader :: struct {
	file:        []byte,
	allocator:   runtime.Allocator,
	err:         Error,
	block_size:  int,
	block_count: int,
	directory:   []byte,
	sizes:       []byte, // the directory's stream sizes, 4 bytes each
	blocks:      []int, // where each stream's block numbers start in the directory
	names:       []byte, // the /names string buffer, within names_stream
	names_stream: []byte,
	names_index: int, // the stream number of /names
	sections:    []byte, // the section headers, 40 bytes each
	files:       [dynamic]string,
	file_names:  [dynamic]u32, // the /names offset of each of files
	lines:       [dynamic]Line,
	ranges:      [dynamic]Range,
}

// Reading moves a cursor over the bytes of one structure; base is where those
// bytes start in their stream, for the offset an Error gives.
@(private)
Cursor :: struct {
	data:   []byte,
	at:     int,
	stream: int,
	base:   int,
	what:   string,
}

@(private)
fail :: proc(r: ^Reader, kind: Error_Kind, what: string, stream, offset: int) -> bool {
	r.err = Error{kind, what, stream, offset}
	return false
}

@(private)
fail_at :: proc(r: ^Reader, c: ^Cursor, kind: Error_Kind) -> bool {
	return fail(r, kind, c.what, c.stream, c.base + c.at)
}

@(private)
take :: proc(r: ^Reader, c: ^Cursor, n: int) -> (bytes: []byte, ok: bool) {
	if n > len(c.data) - c.at { return nil, fail_at(r, c, .Truncated) }
	bytes = c.data[c.at:][:n]
	c.at += n
	return bytes, true
}

@(private)
skip :: proc(r: ^Reader, c: ^Cursor, n: int) -> bool {
	_ = take(r, c, n) or_return
	return true
}

@(private)
take_u16 :: proc(r: ^Reader, c: ^Cursor) -> (value: u16, ok: bool) {
	bytes := take(r, c, 2) or_return
	return u16(bytes[0]) | u16(bytes[1]) << 8, true
}

@(private)
take_u32 :: proc(r: ^Reader, c: ^Cursor) -> (value: u32, ok: bool) {
	bytes := take(r, c, 4) or_return
	return u32_at(bytes, 0), true
}

// The bytes up to a NUL, and the NUL.
@(private)
take_c_string :: proc(r: ^Reader, c: ^Cursor) -> (text: string, ok: bool) {
	for i in c.at ..< len(c.data) {
		if c.data[i] == 0 {
			text = string(c.data[c.at:i])
			c.at = i + 1
			return text, true
		}
	}
	return "", fail_at(r, c, .Truncated)
}

@(private)
u32_at :: proc(bytes: []byte, at: int) -> u32 {
	return u32(bytes[at]) | u32(bytes[at + 1]) << 8 | u32(bytes[at + 2]) << 16 | u32(bytes[at + 3]) << 24
}

@(private)
u16_at :: proc(bytes: []byte, at: int) -> u16 {
	return u16(bytes[at]) | u16(bytes[at + 1]) << 8
}

@(private)
alloc_bytes :: proc(r: ^Reader, n: int, what: string, stream: int) -> (bytes: []byte, ok: bool) {
	err: runtime.Allocator_Error
	bytes, err = make([]byte, n, r.allocator)
	if err != nil { return nil, fail(r, .Out_Of_Memory, what, stream, 0) }
	return bytes, true
}

// The superblock and the stream directory.
@(private)
read_msf :: proc(r: ^Reader) -> bool {
	c := Cursor{data = r.file, stream = -1, what = "MSF superblock"}
	magic := take(r, &c, len(MSF_MAGIC)) or_return
	if string(magic) != MSF_MAGIC { return fail(r, .Not_Msf, c.what, -1, 0) }
	block_size := take_u32(r, &c) or_return
	switch block_size {
	case 512, 1024, 2048, 4096, 8192, 16384, 32768:
	case:
		return fail(r, .Bad_Value, "MSF block size", -1, c.at - 4)
	}
	skip(r, &c, 4) or_return // the free block map's block
	block_count := take_u32(r, &c) or_return
	directory_size := take_u32(r, &c) or_return
	skip(r, &c, 4) or_return // unused
	map_block := take_u32(r, &c) or_return

	r.block_size = int(block_size)
	r.block_count = int(block_count)
	if r.block_count * r.block_size > len(r.file) {
		return fail(r, .Truncated, "MSF blocks", -1, len(r.file))
	}
	if int(map_block) >= r.block_count { return fail(r, .Bad_Block, "MSF block map", -1, c.at - 4) }

	// The block map holds the directory's block numbers; it is one block.
	directory_blocks := (int(directory_size) + r.block_size - 1) / r.block_size
	if directory_blocks * 4 > r.block_size {
		return fail(r, .Bad_Value, "MSF directory size", -1, c.at - 12)
	}
	block_map := r.file[int(map_block) * r.block_size:][:directory_blocks * 4]
	r.directory = gather(r, block_map, int(directory_size), "stream directory", -1) or_return

	d := Cursor{data = r.directory, stream = -1, what = "stream directory"}
	stream_count := take_u32(r, &d) or_return
	r.sizes = take(r, &d, int(stream_count) * 4) or_return
	starts, err := make([]int, stream_count, r.allocator)
	if err != nil { return fail(r, .Out_Of_Memory, d.what, -1, 0) }
	r.blocks = starts
	for i in 0 ..< int(stream_count) {
		r.blocks[i] = d.at
		size := u32_at(r.sizes, i * 4)
		if size == NIL_SIZE { continue }
		count := (int(size) + r.block_size - 1) / r.block_size
		// A stream has no more blocks than the file: what is read stays
		// no bigger than the file.
		if count > r.block_count { return fail(r, .Bad_Value, "stream size", -1, 4 + i * 4) }
		skip(r, &d, count * 4) or_return
	}
	return true
}

// size bytes from the blocks numbered in block_list.
@(private)
gather :: proc(r: ^Reader, block_list: []byte, size: int, what: string, stream: int) -> (data: []byte, ok: bool) {
	data = alloc_bytes(r, size, what, stream) or_return
	for at := 0; at < size; at += r.block_size {
		block := int(u32_at(block_list, at / r.block_size * 4))
		if block >= r.block_count {
			delete(data, r.allocator)
			return nil, fail(r, .Bad_Block, what, stream, at)
		}
		copy(data[at:], r.file[block * r.block_size:][:min(r.block_size, size - at)])
	}
	return data, true
}

// A copy of stream number index, which the caller deletes.
@(private)
read_stream :: proc(r: ^Reader, index: int, what: string) -> (data: []byte, ok: bool) {
	if index >= len(r.blocks) { return nil, fail(r, .Missing_Stream, what, index, 0) }
	size := u32_at(r.sizes, index * 4)
	if size == NIL_SIZE { return nil, fail(r, .Missing_Stream, what, index, 0) }
	return gather(r, r.directory[r.blocks[index]:], int(size), what, index)
}

// The size of stream number index, 0 when it does not exist.
@(private)
stream_size :: proc(r: ^Reader, index: int) -> int {
	if index >= len(r.blocks) { return 0 }
	size := u32_at(r.sizes, index * 4)
	return 0 if size == NIL_SIZE else int(size)
}

@(private)
free_scratch :: proc(r: ^Reader) {
	delete(r.directory, r.allocator)
	delete(r.blocks, r.allocator)
	delete(r.names_stream, r.allocator)
	delete(r.sections, r.allocator)
	delete(r.file_names)
}
