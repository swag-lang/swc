# Build Swag from source

`swcs`, the Swag compiler, is written in Swag, with no LLVM inside. It needs a compiler that already
exists to be built the first time: `swc`, the earlier one in C++. Both build on either supported host:
Windows first, then Linux below. On Windows, MSBuild and `src/swc.sln` are the maintained path. On
Linux, a script generates a GNU Make build from the same source list. Once built, the
compiler needs nothing from the toolchain that produced it.

## Windows

### Prerequisites

Install Visual Studio 2026 or its standalone Build Tools with:

- the Desktop development with C++ workload;
- the MSVC `v145` x64/x86 toolset;
- Windows SDK `10.0.26100.0`.

The exact toolset and SDK are pinned in `src/swc.vcxproj`. If MSBuild reports that
either component is missing, install that component through Visual Studio
Installer before changing the project target.

### Build the C++ compiler

Open a Developer PowerShell for Visual Studio, change to the repository root,
and build the release configuration:

```text
msbuild src/swc.sln /m /p:Configuration=Release /p:Platform=x64
```

The solution also opens directly in Visual Studio. Select `x64` and the desired
configuration, then build the `swc` project.

| Configuration | Output | Purpose |
|---|---|---|
| `Release` | `bin/swc.exe` | Compiler that builds the first `swcs` |
| `DevMode` | `bin/swc.dm.exe` | Compiler with internal validation and C++ unit tests enabled |

All intermediate C++ files stay under the repository's `.tmp/x64` tree.

### Build `swcs`

Run this from the repository root, and again after a change of the compiler:

```text
python tools/tool.py swcs
```

The earlier compiler builds the sources, then the result builds them again until two results in a row are
identical. The last one is installed in `tools/compiler/swcs/.output/release`, and one with internal
validation in `tools/compiler/swcs/.output/devmode`.

### Register the checkout

Run this once from the repository root:

```text
python tools/tool.py setup
```

Open a new terminal afterward. The script adds the compiler to the user `PATH`. `swcs.exe` finds the runtime and the standard library of
the checkout that holds it; with more than one checkout, run each one's tools with its own compiler.

Verify both the compiler and native toolchain:

```text
swcs help
swcs new module hello
swcs run -w hello -m hello
```

## Linux

The Linux build needs a Linux x86-64 host with GCC 14 or later (C++23), glibc 2.36 or
later, and Linux 5.9 or later. Build the C++ compiler outside the checkout, copy the runtime beside it, let it
build `swcs`, and register the result in your Bash or Zsh profile:

```text
python3 tools/tool.py compiler --build-dir "$HOME/swc-build/release" --configuration release
cp -a bin/runtime/. "$HOME/swc-build/release/runtime/"
python3 tools/tool.py swcs --base "$HOME/swc-build/release/swc"
python3 tools/tool.py setup --install --compiler "$PWD/tools/compiler/swcs/.output/release/swcs"
```

Use `--configuration devmode` for the compiler with internal validation, which produces
`swc.dm`. The script is incremental, so repeating it rebuilds only what changed, and
`--jobs` sets the parallelism. GCC is needed for this first build and not to use `swcs`: ELF
executables, shared libraries and static archives are linked inside the compiler.

Open a new shell and verify the result:

```text
swcs help
swcs new module hello
swcs run -w hello -m hello
```

The repository runner is `tools/tool.py`. Use `python` on Windows and `python3` on Linux
with the same arguments. For the Windows toolchain from Linux, WSL, and cross-compilation, see
`tools/README.md` in the repository.

## Validate your build

`python tools/tool.py unittests dm cpp` runs the internal tests of `swc`, `python tools/tool.py swcs check` those of `swcs`, and `python tools/tool.py tests dm` runs the
default campaign. The repository's
[agent guide](https://github.com/swag-lang/swc/blob/master/AGENTS.md) states which validation fits
which kind of change.

## Regenerate the website

After a DevMode build, regenerate the complete documentation site with:

```text
python tools/tool.py docs dm
```

Use `python3 tools/tool.py docs dm` on Linux. Open `bin/help/index.html` to browse the
generated standard-library and runtime APIs, language reference, and editorial pages.
Edit the sources under `bin/reference`, `bin/runtime`, `bin/std`, or `bin/examples`.
For a focused rebuild, pass `--workspace std` or `--workspace reference`, optionally
with `--workspace-module <name>`.
