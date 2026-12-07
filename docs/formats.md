# Formats

The executable, object and archive formats AntiASM writes, the subset of each, and its limits. Each is our own writer, checked byte for byte against fixtures written by hand from the format's specification.

## PE32+ executables (src/format/pe)

A Windows x64 console program, from its machine code, the functions it imports from DLLs by name, and the fixups between them (`pe.write`). Specification: Microsoft's [PE Format](https://learn.microsoft.com/en-us/windows/win32/debug/pe-format). Fixtures: tests/fixtures/pe; tests: `aasm test pe.`.

### Layout

| File offset | What | In memory (RVA) |
|---|---|---|
| 0x000 | MS-DOS header (`e_lfanew` 0x80) and the usual stub, which prints "This program cannot be run in DOS mode." | |
| 0x080 | `PE\0\0`, the COFF file header, the PE32+ optional header, the section table | 0x0000 |
| 0x200 | `.text`: the code, padded to the file alignment | 0x1000 |
| after it | `.rdata`: the import tables and the unwind data, when there are any | the next page |

- File alignment 0x200, section alignment 0x1000, image base 0x140000000. The headers take one file alignment.
- Machine AMD64; characteristics EXECUTABLE_IMAGE and LARGE_ADDRESS_AWARE. No time stamp, so the same program gives the same bytes.
- Subsystem WINDOWS_CUI, operating system and subsystem version 6.0. DllCharacteristics HIGH_ENTROPY_VA, DYNAMIC_BASE, NX_COMPAT and TERMINAL_SERVER_AWARE. Stack and heap: 1 MiB reserved, 4 KiB committed.
- CheckSum: the sum Windows' CheckSumMappedFile gives (16-bit words with the carries added back, the field itself as zero, plus the file's length), checked against it by `pe.checksum`.
- `.rdata` holds, in this order: the import address table (each DLL's slots, then a zero), the import directory (one descriptor per DLL, then a zero one), the lookup tables (8-byte aligned), the hint and name entries (hint 0, each padded to an even length), the DLL names. The Import and IAT data directories point into it. Then, when the program has unwind data, aligned to 4: each function's UNWIND_INFO as the target made it (.xdata), then one RUNTIME_FUNCTION per function (.pdata: its first byte, the byte after its last, its UNWIND_INFO, all RVAs), to which the Exception directory points. Windows finds the entries there as it finds them in a separate .pdata section; `win64.entry.lookup` checks it with RtlLookupFunctionEntry.

### Unwind data

`Program.functions` holds, in order of their first byte and not overlapping, each function's offsets in the code and its UNWIND_INFO, a whole number of 4-byte units (the format's own size). The writer reads nothing in it; win64 makes it (docs/targets/win64.md, Unwind data).

### Fixups

A fixup is a 32-bit field in the code that gets the distance from the field's end to its target plus an addend, as a rip-relative operand or a near call does (COFF's IMAGE_REL_AMD64_REL32). A target is a slot of the import address table or an offset in the code, up to its end. Fixups come in order of offset and do not overlap.

### Limits and errors

- A distance outside -2^31 to 2^31 - 1 is E0801 (docs/diagnostics.md), with the distance it would need.
- An image that would pass 4 GiB in memory, the reach of the format's 32-bit sizes, is E0903, with its size. No memory to write it is E0904.
- Faults of what made the program are E0999: an entry outside the code, a field not wholly in the code, fixups out of order or overlapping, a target that does not exist, an empty DLL or function name or one with a NUL, a function of the unwind data that is empty, not wholly in the code or before the end of the one before it, an UNWIND_INFO of no bytes or not in fours.
- Not in v0: imports by ordinal, data sections of the program's own, base relocations (no absolute addresses yet), exception handlers (the unwind data has none), debug data (M6), resources, TLS.
