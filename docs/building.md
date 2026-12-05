# Building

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
