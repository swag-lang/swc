# Tools of the C++ compiler

Everything here serves `swc-cpp`, the earlier compiler in C++, and goes away with `src/`. The repository uses
`swc`, which [tools/README.md](../../tools/README.md) describes.

## Build

On Windows, `python tools/tool.py compiler --configuration devmode` builds the DevMode compiler
and `--configuration release` builds the Release compiler. Both use MSBuild with the x64 C++
toolset. The project detects the processor count. Set `SWC_COMPILE_JOBS` to override it.
On Linux, use `python3 tools/tool.py compiler --build-dir <path> --configuration devmode`
with GCC 14 or later.

DevMode keeps assertions, compiler validators, race checks, allocator checks and C++ tests.
Fields maintained only for debugger inspection are disabled by default in both compiler builds.
For an interactive C++ debugging session, manually set `SWC_DEBUG_MODE` to `1` in `src/pch.h`
and rebuild the compiler. This restores reference debug pointers, token locations and AST
visitor inspection fields. Reset it to `0` and rebuild when finished. There is no additional
build configuration or executable; compiler PDB settings remain a separate manual choice.
This define concerns debugging the compiler itself; the compiler's `--debug` option concerns
debug information in the Swag program it generates.

## Linux compiler build

```sh
python3 tools/tool.py compiler --build-dir /absolute/path/outside/checkout --configuration devmode
```

This incremental GNU Make build reuses the compiler source inventory in `src/swc.vcxproj` and selects
Linux OS leaves. It requires GCC 14 or later, supports `--configuration release`, `--cxx`, and
`--jobs` (default: detected processor count). Objects,
dependency files, the precompiled header and the executable remain under the supplied build
directory.
DevMode and Release compilers build on Linux x86-64. The target defaults to the compiler host:
Linux selects the System V C ABI; `--os linux` and `--os windows` override that choice. JIT execution, ELF
executables, GNU static archives and shared modules are available, including transitive imports
and shared runtime initialization. `swc-cpp` links ELF executables, shared libraries and
archives itself. An installed compiler needs the Linux runtime libraries but no `cc`, assembler,
`ar`, or external linker. GCC is needed to build `swc-cpp` itself, not to use it. Shared libraries are position-independent and reject dynamic
text relocations; relocated constants become read-only after loading. Native `--debug` emits DWARF 4
source lines, functions, basic types and recorded stack-home variables. Dedicated executable/shared
fixtures pass readelf/addr2line checks, and GDB stepping and variable inspection work. Optimized-away
variables and richer debug records remain unsupported. Runtime panic traces resolve function names
and recorded source locations across executables, static archives and shared libraries without
`--debug`; stripping `.swagdbg` removes those runtime frame names. Without `--debug`, final ELF
executables and shared libraries omit `.symtab` and `.strtab`; dynamic symbols, unwind data and
`.swagdbg` remain available. Finalization also removes unused file space left by merging runtime
symbol contributions, without moving loaded bytes or virtual addresses.
For smaller native images, `--no-runtime-symbols` omits `.swagdbg` from executable and shared-library
outputs on Linux and Windows. Panic messages remain available, but runtime traces no longer include
function names or source locations. The default keeps the table.
Linux executable builds reuse eligible self-contained function objects from
`<name>.incremental.elfcache` in the work directory. The cache
checks compiler identity, IR/ABI fingerprints, recorded source coordinates and payload integrity;
`--rebuild`, `--debug`, tests and compile-time native imports disable it. Publication follows a successful
link. Executables with static dependencies also retain a checksummed `<name>.relink.elfcache`: when
only a native dependency changes, the workspace relinks the saved objects against current libraries.
Compiler/API/configuration changes or missing/damaged cache inputs fall back to compilation.

An externally built compiler needs `runtime` beside its executable. `SWAG_PATH` supplies the
standard-module fallback; it does not redirect runtime lookup. From the repository root, prepare
the runtime and invoke Linux workspaces directly:

```sh
mkdir -p /absolute/build/devmode/runtime
cp -a bin/runtime/. /absolute/build/devmode/runtime/
SWAG_PATH="$PWD/bin" /absolute/build/devmode/swc-cpp.dm build \
  --workspace bin/std --workspace-module pixel
SWAG_PATH="$PWD/bin" /absolute/build/devmode/swc-cpp.dm test \
  --workspace bin/std --workspace-module pixel \
  --artifact-kind executable --no-test-jit --test-tag integration.renderer.opengl
```

To build complete Windows applications from Linux, run a Windows compiler under Wine. Compile-time
module functions then execute in the same Windows environment as their imported DLLs. The Linux
compiler's `--os windows` emits PE output, but cannot execute arbitrary Windows foreign calls or load
Windows modules for compile-time evaluation.

`linux-build.py --target windows` builds the Release Windows compiler with LLVM-MinGW, using the
same source manifest. It links the C++ runtime into the compiler; only Windows
system DLLs are needed to run it. Install LLVM-MinGW and Wine outside the checkout, then use:

```sh
python3 tools/tool.py compiler --build-dir /absolute/build --configuration release \
  --target windows --cxx /absolute/llvm-mingw/bin/x86_64-w64-mingw32-clang++
mkdir -p /absolute/build/windows/release/runtime
cp -a bin/runtime/. /absolute/build/windows/release/runtime/
SWAG_PATH='Z:\absolute\repo\bin' WindowsSdkDir='Z:\absolute\windows-sdk' \
  WindowsSDKVersion=10.0.26100.0 wine /absolute/build/windows/release/swc-cpp.exe build \
  --workspace 'Z:\absolute\repo\bin\apps' --workspace-module swagscope \
  -bc release --rebuild
```

Use the version directory present under the SDK's `Lib` directory. Both `um/x64` and `ucrt/x64`
import libraries are needed. Wine maps absolute Linux paths through drive `Z:` by default. This
produces the normal Windows application, including every viewer; Wine is part of the build host,
not an application dependency. Runtime checks under Wine do not replace tests on a Windows machine.

## Linux host primitives

```sh
python3 tools/tool.py linux-host --configuration devmode
python3 tools/tool.py linux-host --configuration release
```

This focused Linux x86-64 boundary builds the implemented C++ host services
adapters with a C++23 compiler and library (GCC 14 or later), then runs their native tests.
Use `--cxx /path/to/compiler` to select the compiler. The current baseline is glibc 2.36 and
Linux 5.9 with pidfds, subreapers and `close_range` permitted. Compilation is sequential. Builds
and fixtures use a temporary directory outside the checkout and are removed on completion.

The tests cover executable-page publication and patching, page protection, concurrent proximity
allocations, arena exhaustion, release, mapped-cache lifetime across replacement and unlink,
common file I/O and atomic publication, directory-lock aliases and replacement, TLS isolation,
shared-library loading, terminal capabilities/redirection, native stack capture and ELF symbols,
guarded signal stacks and stack overflow, generated DWARF frames and registration lifetime,
C++ cleanup across generated frames (ordinary exceptions and repeated hardware faults),
process arguments/output, timeouts and descendant cleanup after caller death or callback failure,
file-user diagnostics (including mappings without descriptors), safe diagnostic reads, and explicitly
configured Windows cross-toolchain discovery. These discovery fixtures validate paths and failures,
not execution of Windows linker tools or production of a runnable Linux artifact.
A separate fixture prevents CPU detection from initializing and verifies that the startup guard
rejects the host before C++ constructors run, even when built for x86-64-v3. A native C++ shared-library fixture
is built in the external temporary directory; it does not stand in for the Swag foreign-call ABI.
`devmode` enables host assertions; `release` checks optimized code without those assertions.
These are host-test build modes, not Swag program configurations. This launcher does not build
`swc-cpp`, execute Swag sources, or establish Linux target-ABI support. See
[the capability inventory](../../bin/PORTABILITY.md#host-capability-inventory) and
[the portability backlog](../../backlog/platform.portability.md) for the remaining boundaries.
