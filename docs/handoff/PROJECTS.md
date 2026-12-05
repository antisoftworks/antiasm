# Reference projects and specifications
Study upstream designs independently. These links do not grant approval to embed code, datasets, build tools or runtime services. Trace architecture rules to primary manuals and record provenance for measurements.

| Area | Project | What to learn / boundary |
|---|---|---|
| Host | [Odin](https://github.com/odin-lang/Odin) | Compiler release, core APIs, calling convention changes. Pin the verified compiler. |
| Machine IR | [AsmJit](https://github.com/asmjit/asmjit) | Compare virtual registers, function frames and layered emitters. Implement our own subset in Odin. |
| Encoding | [Intel XED](https://github.com/intelxed/xed) | Operand forms, encoding constraints, implicit register and flag effects; useful independent development oracle. |
| Assembly and object output | [NASM](https://www.nasm.us/docs.php) | Study addressing, relocation expressions and format distinctions. |
| Linker and debug metadata | [LLVM including LLD](https://github.com/llvm/llvm-project) | Study fixups, section layout, symbols and unwind handling. |
| Binary contract | [PE/COFF](https://learn.microsoft.com/en-us/windows/win32/debug/pe-format), [Windows x64 ABI](https://learn.microsoft.com/en-us/cpp/build/x64-calling-convention), [Arm ABI](https://github.com/ARM-software/abi-aa) | Normative inputs for independent format and call-boundary implementations. |
| Instruction timings | [uops.info](https://uops.info/) | Distinguish operand-pair latency, throughput and execution-port demand. Record data rights before importing any tables. |
| Pipeline model | [uiCA](https://github.com/andreas-abel/uiCA), [llvm-mca](https://llvm.org/docs/CommandGuide/llvm-mca.html) | Basic-block predictions and model boundaries; uiCA's cache-hit assumption matters. |
| Hardware measurements | [nanoBench](https://github.com/andreas-abel/nanoBench), [Google Benchmark](https://github.com/google/benchmark) | Independent/dependent chains, repetitions and noise. Use a first-party user-mode harness. |
| Scheduling | [SLOTHY](https://github.com/slothy-optimizer/slothy) | Study constraint-based scheduling and allocation for hot assembly kernels. Budget search offline. |
| Search and proof | [STOKE](https://github.com/StanfordPL/stoke), [Alive2](https://github.com/AliveToolkit/alive2) | Candidate generation and translation validation. Alive2 reasons about LLVM IR; machine-code proofs need machine semantics. |
| SIMD and dispatch | [Highway](https://github.com/google/highway), [VOLK](https://github.com/gnuradio/volk) | Study portable kernels, variant packaging and selection per machine. |
| Agent editing | [Serena](https://github.com/oraios/serena) | Symbol-addressed edits and bounded retrieval. Extend the concept to instruction/block IDs. |
| Execution feedback | [GDB-MCP](https://github.com/birdeclipse/gdb-mcp) | Study structured stepping and inspection; design the first runner around controlled fixtures. |
| LLM evaluation | [GenerativeCompilation](https://github.com/mgrainger87/GenerativeCompilation) | Compare generated code against a compiler and functional tests. Keep benchmark inputs separate from tuning inputs. |
| Agent transport | [MCP specification](https://modelcontextprotocol.io/specification) | Implement the subset negotiated by Claude; version protocol fixtures. |

Prioritize ABI/format references and the encoder first, then correctness evidence, then measured throughput. Defer superoptimization until there is an honest baseline to beat.
