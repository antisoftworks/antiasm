# Building

AntiASM builds on Windows x64 today. You need Git, [Rune](https://antisoftworks.com/rune), and Visual Studio or its Build Tools with the C++ workload (Odin uses its linker).

## From a clean checkout

In PowerShell:

```
git clone https://github.com/antisoftworks/antiasm
cd antiasm
rune tools/toolchain.rune fetch
$odin = rune tools/toolchain.rune path
mkdir build
& $odin build cmd/aasm -out:build/aasm.exe -o:minimal
build\aasm.exe version
build\aasm.exe test
```

Work builds use `-o:minimal`, releases and benchmarks `-o:speed`, never `-o:none`. `ODIN_ROOT`, if set, must be cleared first so the compiler reads its own `core`.

## Tests

`aasm` is its own test runner:

```
aasm test               # every test
aasm test fixture       # those whose names contain "fixture"
aasm test abi --list    # their names, without running them
```

Each test prints one line (`pass`, `FAIL` or `skip`), with details of a failure indented below it. The exit status is 0 when all pass, 1 when a test failed, and 2 for wrong use or when no test matches. The repository is found from the current folder upwards; `--root DIR` names another. A leak or a bad free fails the test that made it.

| Names | What they check |
|---|---|
| `runner.` | the runner itself |
| `cli.` | the command line, by running `aasm` |
| `toolchain.` | `aasm` was built with the locked compiler |
| `fixture.` | byte fixtures in `tests/fixtures`; `fixture.x64.return-constant` calls its machine code natively |
| `abi.` | the [ABI probes](targets/win64-abi-probes.md); these build with the locked compiler, so it must be fetched |
| `pdb.` | the PDB line-table reader (`src/debug/pdb`): a synthetic PDB, every malformed form it refuses, and `pdb.compiled.` on a PDB the locked compiler writes for `tests/fixtures/pdb/lines` |
| `pe.` | the PE32+ writer (`src/format/pe`, [formats.md](formats.md)): whole images against `tests/fixtures/pe`, the checksum against Windows' own, two programs run by Windows, and every program it refuses with its diagnostic |
| `native.` | programs built with `aasm build`, run by Windows and compared with the interpreter (`native.slice.`), and the diagnostics of wrong ones |

CI (`.github/workflows/ci.yml`) runs the same build and `aasm test` on Windows for every pull request.

## The toolchain

AntiASM is built with one exact Odin compiler, recorded in `toolchain.lock`. It lives in a folder of its own, so another Odin on the same machine is never touched or used.

The script that handles it is written in [Rune](https://antisoftworks.com/rune). From the repository's root:

```
rune tools/toolchain.rune fetch   # download, verify, unpack, check
rune tools/toolchain.rune         # check the installed compiler against the lock
rune tools/toolchain.rune path    # the compiler's path
```

`fetch` keeps what already matches. Otherwise it downloads the archive named in the lock from Odin's GitHub release, refuses it unless its SHA-256 is the locked one, and unpacks it with the system's `curl` and `tar`.

The toolchain folder:

| System | Folder |
|---|---|
| Windows | `%LOCALAPPDATA%\antiasm\toolchain` |
| Linux | `$XDG_DATA_HOME/antiasm/toolchain` (`~/.local/share/antiasm/toolchain`) |
| macOS | `~/Library/Application Support/antiasm/toolchain` |

`ANTIASM_TOOLCHAIN` or `--root DIR` names another folder. The lock has a Windows x64 compiler today; the other targets get theirs when they are qualified.

## What the check proves

Each mismatch is printed with the expected and the actual value, and the exit code is 1.

- The compiler's SHA-256. A program with another hash is not run.
- `odin version`, word for word, and its commit against the lock's commit. Odin prints the path it was run by in front; the lock writes only the file's name there.
- `odin root`: the compiler reads `base` and `core` from its own folder. `ODIN_ROOT` is ignored.
- Every file of `base` and `core`, by count and by one SHA-256 over their paths and hashes, sorted by path.

The compiler, `base` and `core` hashes in the lock were taken from an unpacked tree that was compared, file by file, with a second unpacking of the archive whose SHA-256 the lock records. They therefore come from one archive.

## Changing the compiler

A refresh is deliberate: a new tag, commit, asset hash, tree hashes and date in `toolchain.lock`, recorded in DECISIONS.md. It invalidates cached objects, generated bindings and earlier ABI qualification.

## Tests of the script

```
rune tools/toolchain_test.rune [FILTER]
```
