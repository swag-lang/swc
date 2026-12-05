# Build Swag from source

`swc` is a C++ application with no LLVM inside, and it builds in a few minutes on
either supported host: Windows first, then Linux below. On Windows, MSBuild and `swc.sln` are the maintained path. On
Linux, a script generates a GNU Make build from the same source list. Once built, the
compiler needs nothing from the toolchain that produced it.

## Windows

### Prerequisites

Install Visual Studio 2026 or its standalone Build Tools with:

- the Desktop development with C++ workload;
- the MSVC `v145` x64/x86 toolset;
- Windows SDK `10.0.26100.0`.

The exact toolset and SDK are pinned in `swc.vcxproj`. If MSBuild reports that
either component is missing, install that component through Visual Studio
Installer before changing the project target.

### Build the compiler

Open a Developer PowerShell for Visual Studio, change to the repository root,
and build the release configuration:

```text
msbuild swc.sln /m /p:Configuration=Release /p:Platform=x64
```

The solution also opens directly in Visual Studio. Select `x64` and the desired
configuration, then build the `swc` project.

| Configuration | Output | Purpose |
|---|---|---|
| `Release` | `bin/swc.exe` | Compiler used by applications and normal repository tools |
| `DevMode` | `bin/swc.dm.exe` | Compiler with internal validation and C++ unit tests enabled |

All intermediate C++ files stay under the repository's `.tmp/x64` tree.

### Register the checkout

Run this once from the repository root:

```text
tools\setup.bat
```

Open a new terminal afterward. The script adds `bin` to the user `PATH` and sets
`SWAG_PATH`. `swc.exe` finds
its runtime and standard workspace beside itself; with more than one checkout,
run each one's tools with its own `bin\swc.exe` so both come from that tree.

Verify both the compiler and native toolchain:

```text
swc help
swc new module hello
swc run -w hello -m hello
```

## Linux

The Linux build needs a Linux x86-64 host with GCC 14 or later (C++23), glibc 2.36 or
later, and Linux 5.9 or later. Build the release compiler outside the checkout, copy the
runtime beside it, and register it in your Bash or Zsh profile:

```text
python3 tools/linux-build.py --build-dir "$HOME/swc-build/release" --configuration release
cp -a bin/runtime/. "$HOME/swc-build/release/runtime/"
tools/setup.sh --install --compiler "$HOME/swc-build/release/swc"
```

Use `--configuration devmode` for the compiler with internal validation, which produces
`swc.dm`. The script is incremental, so repeating it rebuilds only what changed, and
`--jobs` sets the parallelism. GCC is needed to build `swc` and not to use it: ELF
executables, shared libraries and static archives are linked inside the compiler.

Open a new shell and verify the result:

```text
swc help
swc new module hello
swc run -w hello -m hello
```

`tools/tool.py` is the shared engine behind the Windows `.bat` launchers, so the
commands in the next section run on Linux as `python3 tools/tool.py <command>` with the
same arguments. For the Windows toolchain from Linux, WSL, and cross-compilation, see
`tools/README.md` in the repository.

## Validate repository changes

Build `DevMode` before using the `dm` form of a tool. The narrow commands are
useful while iterating:

| Command | Scope |
|---|---|
| `tools\unittests.bat dm cpp` | Internal C++ unit tests |
| `tools\unittests.bat dm lexer` | Lexer source tests and expected diagnostics |
| `tools\unittests.bat dm parser` | Parser source tests and expected diagnostics |
| `tools\unittests.bat dm sema` | Semantic source tests and expected diagnostics |
| `tools\unittests.bat dm jit` | JIT execution tests |
| `tools\unittests.bat dm native` | Native code generation and execution tests |
| `tools\reference.bat dm test` | Executable language reference |
| `tools\tests.bat dm` | Default DevMode test suite |

The repository's [agent guide](https://github.com/swag-lang/swc/blob/master/AGENTS.md)
defines the required validation sequence for each change type.

## Regenerate the website

After a DevMode build, regenerate the complete documentation site with:

```text
tools\help.bat dm
```

On Linux, run the two `swc doc` commands that the launcher wraps:

```text
swc.dm doc --workspace bin/std --doc-output-dir bin/help --rebuild
swc.dm doc --workspace bin/reference --doc-output-dir bin/help --rebuild
```

Either route writes the documentation to `bin/help/`, beside the compiler and standard modules.
Open `bin/help/index.html` to browse it locally.

It rebuilds the brand assets, standard-library API pages, runtime API,
language reference, and editorial pages. It deletes existing root HTML files in
`bin/help` first, so edit their sources under `bin/reference`, `bin/runtime`,
`bin/std`, or `bin/examples` rather than editing generated HTML.
