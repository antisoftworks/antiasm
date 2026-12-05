# Libraries: core and vendor

Owner, 2026-12-05: libraries like Odin's vendor collection, "one of the greatest additions for saving tokens. When we have an api to use instead of having to look at the code." Game and network libraries come first, because they bring the most people. None of this starts before the assembler itself is rock solid, optimized and LLM-friendly: after M10.

## Why it saves tokens

A model that calls Vulkan should read one contract: the signature, types, constants, which arguments may be null, what it writes and which errors it returns. It should not read a header, the registry or example code. Each library ships as contracts and layouts that `aasm api LIB SYMBOL` answers in a few lines. The MCP server exposes the same answers, so a model looks up exactly the call it needs.

## Two kinds

- **core**: first-party libraries written in AntiASM. Allocators, arrays and hash maps, strings and UTF-8, formatting, hashing, sorting, SIMD memory routines, threads and atomics, time. Each one is benchmarked against the Odin and C equivalents.
- **vendor**: bindings to libraries outside us, loaded from the system or a shipped DLL or shared object: contracts, struct layouts, enums and constants, imports. Wherever the library publishes a machine-readable description (Vulkan's vk.xml, Microsoft's Win32 metadata), the bindings are generated from it by our own generator. Each one records its source, version, licence and date.

The handoff's rule against library linkage applies to the toolchain itself. Programs written in AntiASM may import system and vendor libraries through these bindings.

## Package shape (design in M14)

`vendor/NAME/` holds `NAME.aasm` (contracts, layouts, constants, imports), `manifest` (upstream version, source URL and hash of the description it was generated from, licence, platforms, how the library is loaded) and `tests/` (layout sizes and offsets checked against the upstream headers, plus one call that runs natively). `aasm lib add NAME` brings one into a project. `aasm api NAME [SYMBOL]` answers one contract.

## First wave: games and networking (M15 to M16)

| Library | What it gives | Platforms | Licence (to verify before use) |
|---|---|---|---|
| Win32 core (kernel32, user32, gdi32) | Windows, messages, files, threads; the base for everything on Windows | Windows | System API; Win32 metadata MIT |
| Vulkan | GPU graphics and compute, generated from vk.xml | Windows, Linux, (macOS through MoltenVK) | Registry Apache-2.0 |
| Direct3D 12 and DXGI | Native Windows graphics | Windows | System API; metadata MIT |
| GameInput and XInput | Gamepads and input devices | Windows | System API |
| XAudio2 and WASAPI | Low-latency game audio | Windows | System API |
| Winsock2 with IOCP and Registered I/O | High-throughput sockets | Windows | System API |
| MsQuic | QUIC and HTTP/3 transport | Windows, Linux, macOS | MIT |
| SDL3 | Windows, input, audio and GPU on every platform | all | zlib |
| Box2D v3 | 2D physics with a C API | all | MIT |
| ENet | Reliable UDP for games | all | MIT |

## Second wave

| Library | What it gives | Licence (to verify) |
|---|---|---|
| io_uring (syscalls), epoll | Fast I/O on Linux | Kernel ABI |
| kqueue, Metal | macOS I/O and graphics | System API |
| GameNetworkingSockets | Valve's game transport | BSD-3-Clause |
| Jolt Physics (through its C API) | 3D physics | MIT |
| zstd, LZ4 | Fast compression for assets and the network | BSD |
| Tracy client | Frame profiling | BSD-3-Clause |
| cimgui (Dear ImGui) | Debug and tool interfaces | MIT |
| Windows CNG (bcrypt), SChannel | Hashing, crypto and TLS from the system | System API |
| WinHTTP | HTTP client on Windows | System API |
| OpenXR | VR and AR runtimes | Apache-2.0 |

Steamworks and other SDKs whose terms limit redistribution or need an account are not on these lists. If ever wanted, they are judged one at a time.
