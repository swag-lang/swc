# Repository tools

Use `tools/tool.py` for repository builds, tests, documentation and host setup. It requires
Python 3.9 or newer. Run the examples with `python` on Windows and `python3` on Linux.

Two compilers exist during the switch. `swcs`, written in Swag, is the one that these commands use.
`swc`, the C++ one, is the fallback. Everything that serves only `swc` is under [src/](../src/): its project, its
build tools in `src/tools/` and its backlog in `src/backlog/`.

Build `swcs` first, and again after a change of its sources:

```sh
python3 tools/tool.py swcs
```

Run the checkout's own compiler whenever more than one worktree exists. `dm` selects the local
DevMode compiler. Tool compiler calls detect the available
processor count. Pass `--num-cores` to change compiler parallelism. Workspace tests inherit this
count for their runtime pool and application child compilers. `SWAG_RUNTIME_THREADS` overrides the
test runtime pool. Other compiled programs manage their own runtime threads.
Compiler options can be forwarded after the command and module.

## Directory layout

The root contains the command runner and its host helpers. Other tools are grouped by purpose:

| Directory | Purpose |
| --- | --- |
| `apps/swagscope/unicode/` | Generate the Font viewer's Unicode block and script tables from fontTools' copy of the UCD. |
| `std/core/casefold/` | Generate Core's Unicode case-fold table from its pinned UCD input. |
| `std/gui/` | Regenerate GUI theme rasters and compressed font resources. |
| `std/net/` | Run Linux HTTP integration tests with isolated loopback fixtures. |
| `std/prism/` | Bake Prism shaders, fit lighting tables, and prepare model fixtures. |
| `std/math/` | Generate the tables and the test vectors of the runtime math functions, and compare them with MPFR and the C library. |
| `std/ogl/` | Generate the OpenGL extension entry points of Pixel from their signature list. |
| `std/vulkan/` | Generate the Vulkan bindings of Prism from the pinned Khronos registry. |
| `apps/` | Prepare application assets and run application-specific checks. |
| `help/` | Generate website assets and audit published API pages. |
| `design/` | Refresh charter images from approved application goldens. |
| `compiler/` | Build `swcs` from its predecessor, and check workspace dependency tracking and build determinism. |
| `tests/` | Test the repository tools. |

Benchmarks, their measurement reports and the TagBin reference codec live in [bench/](../bench/README.md), outside this directory.

Generated outputs stay with the module or application that consumes them. Run source generators
from the repository root unless their usage says otherwise.

For application iteration, use the default Release compiler by omitting `dm`. Reserve
`swc.dm.exe` for debugging compiler problems. `-bc` and `--configuration` select the compiled
program configuration independently.

## Build the compiler with its predecessor

`swcs` is written in Swag, so it needs a compiler that already exists: the base. `python tools/tool.py swcs` has the
base build the current sources, then the result build them again, until two results in a row are identical. That one
no longer depends on the base. It is installed in `tools/compiler/swcs/.output/release`, and it builds the one of
`tools/compiler/swcs/.output/devmode`. These directories are ignored by Git. When the cycle fails, the compiler that
was there stays.

| Command | Result |
| --- | --- |
| `tool.py swcs` | Build and install `swcs` |
| `tool.py swcs check` | Build, then run the tests of the compiler module |
| `tool.py swcs package` | Increment the build number of `swcs`, check it, then write the files of the next release |
| `tool.py swcs package-apps` | Write the applications of the release for the other system |

The base is, in this order:

1. The file of `--base`, or of the `SWCS_BASE` environment variable.
2. The release that `tools/compiler/swcs-base.json` pins, with the SHA-256 of its compilers. The archive is downloaded once,
   and only `swcs` is kept.
3. `bin/swc[.exe]`, when no release is pinned.

Each release has its own version, such as `0.1.1198`, which `#swcversion`, `#swcrevision` and `#swcbuildnum` give to a
program. An ordinary build or commit keeps the number.

A release is also what users download, for Windows and for Linux:

| File | For |
| --- | --- |
| `swag-<version>-<system>` | A user of the language: `swcs`, the one with its internal checks, and the whole `bin/` directory. `tool.py swcs` takes its base from it too |
| `swagscope-`, `swagcapture-`, `swagvault-<version>-<system>[-devmode]` | A user of an application |

Each archive has a `README.md` that tells its user what to do. These texts and the page of the release are in
`tools/compiler/release/`. Before publishing, extract each archive in an empty folder outside the checkout, and follow its
text. To publish a release:

1. On Windows, run `python tools/tool.py swcs package`. It writes the new build number in
   `bin/std/modules/compiler/src/version.swg`. Commit and push that file.
2. On Linux, on that commit, run `python3 tools/tool.py swcs package-apps`. The programs hold the path of their sources,
   so use a checkout outside the home directory. An application evaluates code of its system
   while it compiles, so Windows cannot build the ones of Linux.
3. Publish the files of both `tools/compiler/swcs/.output/package` directories, except `swcs-base.json`, under the tag that
   this file names. The text of the page is `tools/compiler/swcs/.output/texts/page.md`.
4. Copy `swcs-base.json` to `tools/compiler/` and commit it. Every machine then starts from this release.

Publish a new base only when the current one no longer builds the sources, for example before they use a new form of
the language: first a commit that teaches the form to `swcs`, then the release, then the sources that use it.

Do not alternate the two compilers in one checkout. They write in the same `.output` directories, and `swc` can
take a library of `swcs` for its own (std.compiler.042).

## Shared Windows and Linux launchers

Workspace commands resolve the checkout compiler and forward its arguments.

```sh
python3 tools/tool.py unittests dm sema
python3 tools/tool.py std test core
python3 tools/tool.py apps test swagcapture
python3 tools/tool.py examples test gui1
python3 tools/tool.py tests functional -bc release
```

Without `dm`, the launcher uses `tools/compiler/swcs/.output/release/swcs[.exe]`. `dm` uses the one of `devmode`.
`SWC_COMPILER` and `SWC_DEVMODE_COMPILER` can select another compiler with its runtime, such as `bin/swc[.exe]`
and `bin/swc.dm[.exe]`.
These direct commands use normal workspace outputs and caches. Tests detect the available processor
count; explicit compiler options retain precedence. An existing `SWAG_RUNTIME_THREADS` is preserved.
The default `tests` pass is `functional`. It includes the C++ tests with `dm`
when `SWC_DEVMODE_COMPILER` names the C++ compiler, compiler input suites,
workspace fixtures and the ordinary tests of the standard modules, examples, applications and
reference. It stops on failure by default and preserves the failing exit status. Dynamic-library
fixtures use the host extension.
WinFsp packaging runs only on Windows. Python routing tests cover both host command plans;
the PowerShell probes under `tools/tests` exercise the runner against a native Windows compiler stand-in.

Program configurations and `--rebuild`/`--rebuild-module` select the Swag stages' builds.
Internal C++ tests manage their own compiled fixtures and rebuilds.

Compiler input suites keep their generated artifacts and intermediates under
`bin/unittests/.output`, separated by suite. Explicit `--out-dir` and `--work-dir` options override
those defaults.

## Local Linux session from Windows

With Ubuntu WSL 2 installed and a clone at `~/swag/swc`, open `python tools/tool.py wsl` to enter
an interactive Linux shell in that clone. Inside it, use the same commands and arguments:

```sh
python3 tools/tool.py apps build swagscope
python3 tools/tool.py apps test swagscope --test-file commandpresentation.swg
python3 tools/tool.py apps run swagscope
python3 tools/tool.py std test gui --test-file appearancebutton.swg
```

The session sets `SWAG_PATH`, `SWC_BUILD_DIR`, `TMPDIR` and the compiler search path. Run `python3 tools/tool.py swcs` once, then again
after each `sync` that changes the compiler.
 WSLg displays Linux application windows on the Windows desktop.

From Windows:

```bat
python tools/tool.py wsl
python tools/tool.py wsl sync
python tools/tool.py wsl build
python tools/tool.py wsl --release build
python tools/tool.py wsl test compiler
python tools/tool.py wsl test std --module core --execution native
python tools/tool.py wsl --release test apps --module swagscope --execution native
python tools/tool.py wsl exec pwd
```

`sync` fetches committed `master` changes from the Windows checkout containing this launcher,
then fast-forwards the Linux checkout. It never copies uncommitted edits. Commit Windows work
before syncing, then build the Linux compiler. Linux commits that diverge from Windows `master`
need an explicit merge or rebase. Build and workspace outputs remain separate on each OS.

Defaults are distribution `Ubuntu-24.04`, source `~/swag/swc` and build directory `~/swag/build`.
Override them with `SWC_WSL_DISTRO`, `SWC_WSL_SOURCE` and `SWC_WSL_BUILD` in Windows; source/build
values are absolute Linux paths. The source clone and GCC 14 dependencies must already exist.
`build` refreshes the runtime beside the selected compiler. `test` uses the isolated Linux
campaign launcher and the current WSLg display; display-server-specific or physical-device
integration tests still require their documented environment. Automated headless graphics can
use Xvfb/Openbox/Picom as described below.

## Cloud and sandbox sessions

A sandboxed Linux session (cloud agent, container, VM) runs the same commands as any Linux host.
One-time prerequisites: `g++-14` (GCC 13 lacks `<print>`) and `libegl1` for the GUI and renderer
stages (`apt-get install -y g++-14 libegl1`).

```sh
python3 tools/tool.py compiler --build-dir /abs/build --configuration devmode --cxx g++-14
python3 tools/tool.py linux-tests std --compiler /abs/build/devmode/swc.dm --build-cfg release --module core
```

Only real errors are reported. The runner probes the host before planning and skips tests tagged
`#[Swag.TestTag("needs.<capability>")]` when it lacks that capability, printing
`SKIPPED tests tagged needs.<capability>`. Known capability: `needs.ipv6` (a usable `::1`;
many sandboxes have none). Tag any new test that depends on an optional host facility
(IPv6, outbound network, GPU) the same way; do not let it fail on hosts that cannot provide it.

The runner stages `bin/` as `<output>/bin` with the compiler beside `runtime`, and the few `src/`
inputs tests read under `<output>/src`, so relative paths in tests resolve as in a checkout.
`std` and `apps` modules run natively unless `--execution` says otherwise: `native.only` tests
fail under the JIT by design.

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
and shared runtime initialization. `swc` links ELF executables, shared libraries and
archives itself. An installed compiler needs the Linux runtime libraries but no `cc`, assembler,
`ar`, or external linker. GCC is needed to build `swc` itself, not to use it. Shared libraries are position-independent and reject dynamic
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
SWAG_PATH="$PWD/bin" /absolute/build/devmode/swc.dm build \
  --workspace bin/std --workspace-module pixel
SWAG_PATH="$PWD/bin" /absolute/build/devmode/swc.dm test \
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
  WindowsSDKVersion=10.0.26100.0 wine /absolute/build/windows/release/swc.exe build \
  --workspace 'Z:\absolute\repo\bin\apps' --workspace-module swagscope \
  -bc release --rebuild
```

Use the version directory present under the SDK's `Lib` directory. Both `um/x64` and `ucrt/x64`
import libraries are needed. Wine maps absolute Linux paths through drive `Z:` by default. This
produces the normal Windows application, including every viewer; Wine is part of the build host,
not an application dependency. Runtime checks under Wine do not replace tests on a Windows machine.

The OpenGL integration tests need an X11 display, libEGL.so.1, libGL.so.1,
EGL_EXT_platform_xcb and OpenGL 3.3 compatibility support. They pass with Xvfb and Mesa software
rendering; physical GPU coverage is separate. Core, TrueType and Pixel (with its OpenGL bindings) build on Linux.
GUI integration runs under Xvfb/Openbox with a compositor. Capture, Scope and Vault pass native graphical smokes;
complete application workflows and physical desktop/GPU validation remain.

## Link a native C or C++ library into an executable

Declare the library's C entry points with `#[Swag.Foreign(..., callconv: .C)]`. For a C++ library,
export those entry points with `extern "C"`. The `link` attribute can name a host archive by its
absolute path. On Windows, compile the C++ archive with `/MT` and pass
`--tag Swag.StaticWindowsRuntime` to select the static MSVC runtime and its startup code.
For a workspace build, pass `--tag "Swag.StaticWindowsRuntime: string = appname"` to select it
only for the executable whose artifact name is `appname`.
On Linux, declare the C++ runtime libraries with `#foreignlib`. Use `--rebuild-module` when
replacing a native archive used by a workspace executable.

Run `python tools/compiler/test-native-link.py --swc <compiler>` to verify C calls, C++ static
initialization and destruction, and C++ exception handling through the integrated linker. Run
the tool from an x64 Visual Studio developer prompt on Windows so it can compile the test archive.

## Isolated Linux test campaigns

```sh
python3 tools/tool.py linux-tests lexer --compiler /absolute/build/devmode/swc.dm
python3 tools/tool.py linux-tests parser --compiler /absolute/build/devmode/swc.dm
python3 tools/tool.py linux-tests cpp --compiler /absolute/build/devmode/swc.dm
python3 tools/tool.py linux-tests dynamic-library --compiler /absolute/build/devmode/swc.dm
python3 tools/tool.py linux-tests std --compiler /absolute/build/devmode/swc.dm --module core --test-file environment.locale.linux.swg
python3 tools/tool.py linux-tests native --compiler /absolute/build/devmode/swc.dm --execution native
python3 tools/tool.py linux-tests native --compiler /absolute/build/devmode/swc.dm --file-filter global_cache_line_alignment.swg
```

To run the complete campaign, provide both compiler executables. The C++ stage uses DevMode;
all other stages use the selected main compiler (Release is recommended for applications):

```sh
python3 tools/tool.py linux-tests all --compiler /absolute/build/release/swc \
  --dev-compiler /absolute/build/devmode/swc.dm \
  --output-dir /absolute/scratch/linux-tests --keep-going
```

`all` runs the portability check, C++ filesystem tests, lexer/parser/sema normal and error inputs,
JIT, safety, sanity, native, every compiler workspace fixture, and every module in std, examples,
apps and reference. `compiler` selects only the compiler suites and workspace fixtures.
The command builders are shared with `tool.py` and the Windows batch entry points.
The sandbox workspace fixture runs in JIT; the dynamic-library consumer first builds its shared
fixture and receives its absolute path. Script fixtures use assertions and the process exit status.
`include-witness.py` generates a module whose six workers record `#include` dependencies at the
same time, then checks the artifact manifest and that editing an included file, or restoring an
older copy of it, rebuilds the module. A
development compiler also gets `--dev-include-rendezvous 6`, which makes those workers enter the
registration together, so a registration without its lock fails the compiler's race check.
`parallel-determinism.py` generates a shared library spread over many functions, generic
instances and constants, and an executable importing it, then rebuilds both three times with six
workers: every artifact must keep the same bytes. The artifact manifest's read times are not
compared.

The launcher stages this checkout's sources, runtime, fixtures and compilers in a new external
folder. It isolates caches with `TMPDIR`.
Campaigns reuse dependencies only within that fresh snapshot; focused selections force rebuilds.
Each compiler invocation has a 900-second timeout (`--timeout` overrides it). The test process of
a workspace module has a 1200-second limit; `--run-timeout` overrides it, for example for the
whole `integration.renderer.vulkan` selection of `prism` on lavapipe, and then the default
compiler timeout grows by the same amount. Timeout cleanup stops
the owned process tree, including native tests that create separate sessions.
Sources, caches, one log per stage, `plan.json` and `report.json` remain in the printed directory
on success or failure. `--output-dir` must not exist and must be outside the checkout. Without
it, a new temporary directory is retained. `--keep-going` continues independent stages after
errors; a dependent stage whose prerequisite failed is reported as blocked. Any failure, timeout,
blocked stage or unfinished campaign returns a nonzero status. `--dry-run` records the plan
without executing tests.

`std`, `examples`, `apps`, `reference` and `workspace` accept an optional `--module`.
Repeat `--test-file` or `--test-tag` to select tests without dropping implementation files.
`--file-filter` narrows standalone compiler-suite inputs. `--build-cfg` selects the program
configuration independently of the compiler executable. Standard/application campaigns run
native tests; examples, reference and the native language suite run both execution modes.
For compatibility, a focused `std --module` runs both modes by default. `--execution` overrides
these defaults. The focused `cpp` suite requires DevMode; add `--dev-full` for filesystem tests.
`dynamic-library` selects just shared-library preparation and its native consumer.

The Linux `all` campaign includes ordinary, golden and stress cases. Cases tagged `integration.*`
are opt-in. Select them with `--test-tag` and supply their external services or
hardware. Platform guards restrict native API tests to their owning operating system.
Golden failures are never promoted or ignored; `SWAG_GOLDEN_CONTINUE=1` is rejected.
GUI and GPU-backed golden cases need an X11 display and the libraries described above.
Set the launcher's `TMPDIR` to an external disk directory if the system temporary directory is
memory-backed. A runnable campaign does not imply every Linux test currently passes.

The Linux desktop-registration integration is native-only because its peer is the generated
executable. It uses private XDG directories and needs GIO, `gio`, `/usr/bin/env`, `chmod` and
`update-mime-database`; it never changes the current user's associations:

```sh
python3 tools/tool.py linux-tests std --compiler /absolute/build/devmode/swc.dm --module core \
  --execution native --test-file environment.registration.linux.swg \
  --test-tag integration.desktop.registration
```

The native-only `integration.desktop.chooser` family requires a private session bus, `gdbus`,
libsystemd and the Python GIO bindings. Start a test-owned bus with
`dbus-daemon --session --fork --print-address=1 --print-pid=1`, retain its address and PID, and run
`/usr/bin/python3 bin/std/modules/core/tests/fixtures/py/desktop.chooser.peer.py ADDRESS`.
Wait for `READY`, set both `DBUS_SESSION_BUS_ADDRESS` and `SWAG_CHOOSER_PRIVATE_BUS` to that
address, then run:

```sh
python3 tools/tool.py linux-tests std --compiler /absolute/build/devmode/swc.dm --module core \
  --execution native --test-file environment.chooser.linux.swg \
  --test-tag integration.desktop.chooser
```

Terminate the peer and the test-owned bus afterward. The peer never uses the ambient desktop
bus; these checks exercise real descriptor transport and chooser request lifetime, not the
appearance of a desktop application's dialog.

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
`swc`, execute Swag sources, or establish Linux target-ABI support. See
[the capability inventory](../bin/PORTABILITY.md#host-capability-inventory) and
[the portability backlog](../backlog/platform.portability.md) for the remaining boundaries.

## Workspaces

```text
python tools/tool.py std [dm] [build|test] [module] [options...]
python tools/tool.py examples [dm] [build|run|test|smoke] [module] [options...]
python tools/tool.py apps [dm] [build|run|test|smoke] [application] [options...]
python tools/tool.py reference [dm] [build|test] [options...]
python tools/tool.py scripts [dm] [run|smoke] [script] [options...]
```

Examples:

```text
python tools/tool.py examples run gui2
python tools/tool.py apps test swagcapture --test-file files.swg
python tools/tool.py std dm test gui --test-tag golden
python tools/tool.py scripts snake
```

Use `-bc release` or `-bc devmode` to select a program configuration. `--debug`,
`--test-file`, `--test-tag`, `--run-arg`, `--frames`, and other compiler options are forwarded.
`python tools/tool.py scripts smoke` recognizes a script's imports and setup, then runs its native executable
with the smoke frame budget, isolation arguments, and executable timeout.

`python3 tools/design/refresh-charter-images.py` refreshes the Swag Scope pictures of the Silence charter in
`docs/design/silence/imgs/` from the golden renders of `golden/charter.swg` (generated
fixtures, 1280 x 800) and the home golden; run
`python3 tools/tool.py apps test swagscope --test-file charter.swg --test-tag golden -bc release`
first. It fails without copying when a golden is missing; `--check` compares only.

### Application MCP

Each installed application serves MCP over standard input and output when launched with
`--mcp`. Use the absolute paths to the installed executables in the client's configuration.
For example, Codex accepts the following entries in `config.toml`.

```toml
[mcp_servers.swagcapture]
command = "/path/to/swagcapture"
args = ["--mcp"]

[mcp_servers.swagscope]
command = "/path/to/swagscope"
args = ["--mcp"]

[mcp_servers.swagvault]
command = "/path/to/swagvault"
args = ["--mcp"]
```

On Windows use the paths to the corresponding `.exe` files. Run the client in the desktop
session that owns the windows and mounts. The tools describe their input schemas through
`tools/list`.

All three servers expose their shared command catalog through `list_commands` and
`run_command`. Use `list_commands` with an optional `query` or `target` to discover stable names,
descriptions, argument help and contextual examples. Pass the `name`, optional `target`, and
optional `arguments` to `run_command`: a JSON object with the names, types and accepted values
that `list_commands` describes for each command.

The default target, `app`, follows the active application context. A `queued` result means the
GUI event was posted and the application handles any dialog the operation opens. Capture and
Scope open a window for the MCP session when needed. A request to an explicit module target
returns that command's result.

To turn an open model by 20 degrees in Scope, call `run_command` with these arguments.

```json
{"name":"prism.view.camera.move","arguments":{"yawDegrees":20}}
```

- **Swag Capture** provides `get_foreground_window` and `capture`. Use a native window ID on
  Windows or a rectangle in physical screen pixels. Choose PNG or silent MP4 with the output
  extension. The result gives the local path and dimensions and, for video, the frame counts.
  The destination must be new. A recording accepts 1 to 120 seconds.
- **Swag Scope** provides `inspect_file` and `open_files`. The latter opens a window in the MCP
  session. Its optional `rect` uses physical screen pixels. To control a model, open it and poll
  `get_camera` until the status is `ready`. Run `prism.view.camera.move` for relative motion or
  `prism.view.camera.set` for an absolute pose. Use the typed options listed in the command's help.
  Pass the view's `commandTarget` from `get_camera` or `list_commands` to run Prism commands
  against that view. Then compare the returned revision with `displayedRevision` when checking
  that the updated pose was painted. `prism.view.frameStats` returns the last measured frame's
  CPU jobs and GPU passes. Use `prism.view.camera.get` to read the pose, `prism.view.status` for
  render progress, and `prism.view.cookStats` for resource preparation. Use `prism.view.pick`
  with `--x` and `--y`. Pass `displayedRequest` from `get_camera` as `--frame` to require
  that exact displayed frame.
  Use `prism.view.profile.toggle` to start or stop a capture of the selected view's CPU tasks and GPU passes.
  Read its progress and Perfetto timeline path with `prism.view.profile`.
  Start with `["--duration-ms=3000"]`, then poll with no arguments until the report is ready.
  The setup, manual controls, and report files are in the [Prism profiling guide](std/prism/profile.md).
  Scope also provides commands for model playback and diagnostic display.
- **Swag Vault** uses its running desktop instance. `list_mounts` omits container and
  destination paths in Privacy Mode. `request_mount` and `request_unmount` accept a container
  path and return a request ID when queued. `get_operation` reports the latest request's state,
  including access pending in the window, busy, canceled, mounted, and unmounted. Enter access
  details in Vault. Ordinary unmount preserves the existing open-handle policy.

`python tools/apps/swagcapture/capture-web.py` runs the Windows browser/video/audio integration for Swag Capture
on an interactive desktop with Chrome. Use `--browser <executable>` to select its installation.
It serves the owned `webcapture.webm` fixture over loopback HTTP, records six seconds through
the native selector and recording HUD, reopens the saved capture, and plays it in the editor.
The browser is paused and muted before a second WASAPI loopback checks the editor's actual
440 Hz output through a full playback loop and pause. Every MP4 picture is decoded and the
native presentation bitmap is checked.
This is an in-process application integration; external mouse hit testing is not covered.
The runner explicitly enables real screen pixels (`swag.capture.native-screen=true`) and
native audio output (`swag.audio.native-output=true`); ordinary tests retain their simulated
desktop and silent engine. Files and settings stay sandboxed. The runner waits for the source
tone to disappear from the measured output before checking replay. The runner owns and removes
its temporary browser profile;
`test.log`, `browser.json`, `sandbox/web.mp4`, decoded pictures and the editor screenshot
remain in the printed temporary evidence directory, or the external directory passed with
`--output`. This integration is opt-in and is not part of ordinary coverage.

For a native 1080p performance check, supply `--width 1920 --height 1080 --media <movie.mp4>`
and `--stall-ms 0 --max-missed-frames 2`. The source must itself be 1920 by 1080 and contain the
440 Hz reference sound. The run reports fresh and repeated slots, readback and encoder work,
queue wait, and sound losses; the missed-slot budget makes a throughput regression fail.
Use `--devmode-compiler` to drive the same Release program with `swc.dm.exe`.
Use `--capture-mode monitor --width 3200 --height 1800 --duration 60` to record the
monitor containing the browser fixture for one minute. `--capture-mode desktop` records
every connected screen; both modes decode the first and last frames and report DXGI work
and missed frame slots. Long runs keep their MP4 in the printed sandbox without making a
second in-memory copy. `--video-quality maximum|balanced|compact` tests the three recording
settings; Balanced is the application default.
Add `--motion-stress` to animate a dense pattern across the browser viewport, then
use `--max-missed-frames` to gate sustained high-motion capture. The runner keeps
the browser video and its reference sound under that pattern. Keep the Windows desktop
unlocked and dismiss the screen saver: DXGI cannot duplicate its output while that desktop
is active, and the full-screen scenario stops after three failed source reads.
`tools/apps/swagcapture/capture-web-source.py --input <1080p-movie> --output <external-source.mp4> --start 30`
prepares an eight-second native-resolution excerpt and reference sound with PyAV and NumPy,
using the codec's automatic thread selection. One reproducible source is Blender Foundation's
[Sintel trailer](https://download.blender.org/durian/trailer/sintel_trailer-1080p.mp4).
Download and generate this media outside the checkout; it is not shipped with the application.

For module and application tests, `--test-file` and `--test-tag` select which tests execute; the complete
owning module is still compiled. Module and application tests run with a twenty-minute `--run-timeout` unless one is given:
the compiler's five-minute default suits one program, not a whole suite in one process. Standard module and application tests use native executables,
which the compiler reuses while their inputs and dependencies are unchanged. Standard module
tests override the library artifact kind only for the selected test module; dependencies retain
their normal library artifacts. Add `--test-jit --no-test-native` to exercise the JIT explicitly.
Compiler JIT suites and reference tests retain their existing execution modes.
Workspace test launchers set `SWAG_RUNTIME_THREADS` from
`--num-cores`, or the detected processor count, unless that environment variable is already
defined. The setting is local to the launcher and its children. Application helper processes
inherit the same count when testing the entire application workspace.
`--all-cfg` and `apps run --async` are not supported by the workspace runner; run each configuration
separately.
For a selected workspace module, `--rebuild-module` forces only that module and reuses
current dependencies. `--rebuild` forces the module and its dependency closure.

### Limit runtime threads

Set `SWAG_RUNTIME_THREADS` before launching a compiled program or its test executable:

```powershell
$env:SWAG_RUNTIME_THREADS = '2'
python tools/tool.py apps test swagcapture --test-file files.swg
# An already built test executable honors the same variable when launched from its prepared directory.
.\app.test.exe
Remove-Item Env:SWAG_RUNTIME_THREADS
```

The runtime reads the ceiling once when it starts the process pool. It limits the shared
pool used by tasks and `parallel for`, including later `Swag.setWorkerCount()` requests and work
submitted by shared libraries. The main thread, dedicated executors, and foreign-library threads
are additional; this is a pool-size ceiling, not a CPU percentage or a process-wide thread limit.
Unset, empty, or `0` keeps the automatic hardware policy. Other values must contain up to ten
decimal digits with a value from 1 through 4294967295; malformed or overflowing values stop the
program when the pool starts.
The hardware and runtime maximum still apply. Existing binaries need to be rebuilt with this
runtime before they honor the variable.

## Compiler suites and campaigns

### Repository test passes

```text
python tools/tool.py tests functional -bc release
python tools/tool.py tests goldens
python tools/tool.py tests smoke -bc release
python tools/tool.py tests integrations -bc release
```

| Pass | Coverage |
| --- | --- |
| `functional` (default) | Compiler suites and workspace tests, including `stress` cases. Goldens and opt-in integrations have dedicated passes. |
| `goldens` | Every `golden` case, with exact CPU references in Release. |
| `smoke` | Bounded startup of the examples and applications, plus the example scripts on Windows. |
| `integrations` | OpenGL, Vulkan (on Windows with the Vulkan SDK), native host tests, application journeys and desktop input. |

On Linux, use `python3 tools/tool.py tests` with the same pass and options. `--keep-going` continues
independent stages after a failure. The tagged passes `goldens` and `integrations` always
continue with the other modules. Use `--test-file <substring>` to focus these passes.

`python tools/tool.py batches` runs the headless functional tests of `std` and `apps` in parallel
batches of files. It continues after a test panics, so one pass reports every failing file. It
builds each test executable first. `--goldens` runs the goldens the same way, in Release.
Integrations keep their own pass, except the Vulkan ones: `--vulkan` runs them in Release, on Linux
with lavapipe unless the caller chose a driver. On lavapipe, compiling the pipelines is most of the
time. The tests of a process share them, and Mesa keeps their machine code in `~/.cache`, so the
first run after a shader changed is the slowest. The tests tagged `integration.renderer.vulkan.long`
draw hundreds of frames each and take from half a minute to several minutes there: `--long` runs
them, and Windows runs them with the others.

```text
python tools/tool.py batches -bc devmode
python tools/tool.py batches -bc release --module std/prism --module apps/swagscope --workers 4
python tools/tool.py batches --goldens
python tools/tool.py batches --vulkan --module std/prism
python tools/tool.py batches --vulkan --long --module std/prism
```

Its logs go to a temporary directory, or to `--log-dir`. The compiler suites, `examples` and
`reference` keep their own launchers.

`python tools/tool.py tests integrations --list` lists integration tags and their source modules for the host.
The default groups need a compatible graphical session. Use `--test-tag integration.<name>` to
select explicit groups in place of the defaults. The compiler applies the case guards at build time.
Specialized integrations may also need fixtures, compile-time `--tag` options, privileges or hardware.
Use the documented launchers for capture fixtures and privileged Vault scenarios.

### Focused application and rendering coverage

`python tools/tool.py coverage` selects `functional` by default. Use `--workspace std|apps --module <name>` and
`--test-file <substring>` to focus `functional`, `goldens` or `parity`.

```text
python tools/tool.py coverage --configuration release --suite functional --workspace apps --module swagscope
python tools/tool.py coverage --configuration release --suite goldens --workspace std --module gui
python tools/tool.py std test video -bc release --test-tag stress
python tools/tool.py coverage --configuration release --suite parity
```

`--configuration devmode|release` selects the program preset for coverage. Goldens use Release.
The compatibility alias `fast` selects `functional`. The legacy `full` suite adds goldens in Release
for `std` and `apps`. Use `--test-tag stress` with a workspace launcher to focus its scale cases.

`HeadlessHost` always uses `RenderCpu`. This also applies to direct compiler invocations.
Native application scenarios and dedicated OpenGL integrations create their own graphics
contexts through the code under test.

Two campaigns own what the screen looks like, and they do not overlap.

**Goldens render on CPU in Release.** A PNG golden is a CPU reference: only the CPU renderer draws
the same pixels on every machine and Release is the canonical program configuration for both
recording and comparison. DevMode does not compare against or generate golden snapshots; use it
for functional behavior and safety checks. A Release mismatch leaves `<name>.actual.png` to review
and promote with `python tools/tool.py goldens accept`.

```text
python tools/tool.py coverage --configuration release --suite goldens
python tools/tool.py coverage --configuration release --suite goldens --workspace std --module gui --test-file menu.swg
```

**Parity compares the renderers.** Tests tagged `integration.renderer.opengl` draw one scene with
`RenderCpu` and with the GPU renderer and compare the two images through
`Pixel.Testing.assertRenderersAgree`. That comparison accepts what separates one graphics device
from another: three levels on every channel anywhere, for rounding in blending, and 35% of the
contrast around the pixel, for antialiasing and filtering. A flat area therefore only gets the
rounding slack, while a shape that moved by a pixel, lost a stroke or changed color costs the
whole contrast and is a difference; rejected pixels count only when they form a shape. A
difference leaves `<name>.parity.cpu.png` and `<name>.parity.gpu.png` beside the goldens of the
test. Neither is a reference: a real divergence is fixed in the renderer, the GPU being presumed
right, and the scene that showed it stays as its regression test.

```text
python tools/tool.py coverage --configuration release --suite parity
python tools/tool.py coverage --configuration release --suite parity --workspace std --module pixel --test-file sampling.ogl.swg
```

Keep test surfaces proportional to the assertion. Decoder and cache tests should use compact
images and scenes that still exercise every branch and keep all compared content visible.
Reserve large images for explicit dimension, tiling, DPI, memory-budget and stress boundaries;
do not repeat a desktop-sized render merely to check that a decoded page is valid. Goldens
should show the smallest complete, readable surface that owns the regression. Changing their
size still requires reviewing each new reference.

Use `HeadlessHost.renderSettled(wnd)` to finish animations and capture their final frame.
It avoids repainting an unchanged frame after `settleAnimations`. Keep explicit consecutive
`render` calls when repainting or retained caches are the behavior under test.

Tag inclusion is an exact match. Repeating `--test-tag` forms a union; `--test-tag !golden`
excludes that tag, with exclusions taking precedence. Exclusions alone retain ordinary tests
and do not enable `integration.*`. File filters still intersect the tag selection. Filters
affect execution and reuse the same native test artifact; they do not remove implementation
sources or rebuild a smaller test binary.

### Application journeys and desktop input

For a local Prompt 1 validation phase, wrap the PowerShell command block with
`with-interactive-desktop.ps1` to keep the Windows desktop available. It requires an unlocked
session, suspends the screen saver for the block, and requests that Windows keep the display and
system awake. The guard restores the session settings when the block finishes and returns the
last native command's exit code. For a block with multiple commands, stop on the first failure
if later commands depend on its result. This also applies to the WSLg phases run from Windows.

```powershell
.\tools\with-interactive-desktop.ps1 { python tools/tool.py tests integrations -bc release }
```

`python tools/tool.py apps smoke` is the bounded startup check of the shipped executable. User journeys belong
in `<application>/tests/cases/journeys/<plan>.swg`, tagged `integration.application.journey`. They use the ordinary
test runner; integration tags keep them out of default headless tests. See
[the scenario contract](../docs/testing/application-scenarios.md) for fixtures, checkpoints, and coverage limits.
Simulated native pointer and keyboard plans live in `tests/cases/desktop/<plan>.swg` and use
the `integration.desktop.input` tag.

On Windows, run native scenarios on the normal interactive desktop:

```powershell
python tools/tool.py apps test swagscope -bc release --test-file browsemedialibrary.swg --test-tag integration.application.journey --run-timeout 60
python tools/tool.py apps test swagscope -bc release --test-file playrecentvideo.swg --test-tag integration.application.journey --run-timeout 60
python tools/tool.py apps test swagcapture -bc devmode --test-file drawandundo.swg --test-tag integration.desktop.input --run-timeout 60
python tools/tool.py std test gui -bc release --test-file presentation.win32.swg --test-tag integration.host.windows --run-timeout 60
```

On Linux, run `integration.desktop.input` on a private display. WSLg does not give the keyboard
focus to a window that a test opens, so those scenarios fail there:

```sh
Xvfb :77 -screen 0 1920x1200x24 +extension GLX +extension COMPOSITE &
export DISPLAY=:77 XDG_SESSION_TYPE=x11
unset WAYLAND_DISPLAY
openbox &
picom --backend xrender &
python3 tools/tool.py tests integrations -bc release --keep-going
```

These commands show real windows and may take focus. Application journeys call input handlers;
desktop input journeys send operating-system pointer and keyboard input. Keep native presentation,
monitor configuration, and ordinary window
visibility in the reproduction boundary. Use `python tools/tool.py apps smoke swagscope -bc release` for
the shipped executable's startup smoke. `--run-timeout` bounds the test process; each individual
journey must still finish within its own deadline below 40 seconds.

For a standalone Windows Scope release, audit the built executable and stage it in a new directory.

```powershell
python tools/apps/swagscope/audit-release.py C:\staging\scope --stage-from C:\build\swagscope.exe
```

Prism's shader compiler is part of the executable, so a Scope build links no C++ archive and needs
no Vulkan SDK.

```text
python tools/tool.py apps build swagscope -bc release
```

The parent staging directory must exist. Pass only the directory to recheck a staged release.
The audit checks the one-file manifest and the normal and delay-loaded PE import names against
the Windows libraries and API sets. Run the shipped executable separately on a
clean offline Windows profile, opening the viewer fixtures without placing them beside it.

| Launcher | Purpose |
| --- | --- |
| `python tools/tool.py unittests [dm] [suite] [options...]` | C++, lexer, parser, semantic, JIT, safety, sanity, native, and workspace input suites |
| `python tools/tool.py build [dm] [options...]` | Build the standard library, examples, applications, and reference |
| `python tools/tool.py tests [dm] [functional\|goldens\|smoke\|integrations] [options...]` | Run a repository test pass |
| `python tools/tool.py vault [dm]` | Build and run the Swag Vault integration in temporary storage |

The former backlog, third-party-notice, and native-import audits are retired. The compiler
workspace suite still runs its standalone inputs, but no longer performs the repository's custom
artifact-layout and cache-invalidation probes. Select integration tests with
`python tools/tool.py tests integrations` or narrow them with `--test-tag`.

`python tools/tool.py unittests` applies `-bc` to Swag programs only; internal C++ tests use the DevMode compiler's
own configuration. Parallel C++ fixtures and their child compilers inherit `--num-cores`.
Fixtures that specifically test sequential behavior keep one worker.
The workspace suite builds its dynamically loaded DLL before running its
consumer. Runner option routing, failure propagation, and fixture ordering are covered by
`powershell -NoProfile -ExecutionPolicy Bypass -File tools/tests/unittests.ps1`.

## Maintenance

| Launcher | Purpose |
| --- | --- |
| `python tools/tool.py format [dm] [options...]` | Format sources under `bin/` |
| `python tools/tool.py docs [dm] [options...]` | Regenerate the standard-library and language-reference pages in `bin/help/` |
| `python tools/tool.py goldens [dm] test [options...]` | Run tests tagged `golden` with the program built as Release |
| `python tools/tool.py goldens accept` | Promote every reviewed pending `.actual.txt` and `.actual.png` under `bin/` |
| `python tools/tool.py setup` | Configure the user environment for this checkout |
| `python3 tools/tool.py package-linux` | Stage built Capture or Scope ELF, sibling libraries, desktop entry and icon in a tar archive |
| `../bench/edit-build-benchmark/run.py` | Compare compilers on clean, unchanged and one-edit `core` builds: wall time, peak memory, identity and an unchanged-compiler noise floor |
| `std/prism/fit-ltc.py fit` / `std/prism/fit-ltc.py check` | Fit Prism's GGX table of linearly transformed cosines, or check one against brute-force integration (needs numpy and scipy); provenance in `bin/std/modules/prism/src/lighting/tables/README.md` |

The golden campaign discovers `golden` tags in module case sources under `tests/cases/` and skips workspaces
that declare no golden tests; quoted tags in reference prose do not select a workspace. Its argument forwarding and failure propagation are checked by the Python runner tests.

On Windows, `setup` adds the checkout's `bin/` to the user `PATH` and
sets `SWAG_PATH` to `bin/`. Run it again to refresh an existing setup, then open a new terminal.

On Linux, `python3 tools/tool.py setup --status` reports whether the current Bash or Zsh profile has a setup
block. Run `python3 tools/tool.py setup --install` to select this checkout's compiler. Use `--compiler /absolute/path/to/swc` or pass a `swc.dm`
binary to select a specific build. The script updates only its marked block in `~/.bashrc` or `~/.zshrc`,
and `python3 tools/tool.py setup --remove` removes it. Open a new shell after either change. The compiler path
and this checkout's `bin/` directory are refreshed when setup is rerun after moving the checkout.
These shells do not execute `.swgs` files directly; run `swc file.swgs` or `swc.dm file.swgs`.

To stage a Linux GUI build without changing the host system, run
`python3 tools/tool.py package-linux swagcapture --build-dir /path/to/executable/release/x86_64 --output /tmp/swagcapture-linux.tar.gz`.
The default install prefix is `/usr/local`; `--prefix` selects another absolute prefix. The archive
contains the ELF and any published sibling `.so` files under `libexec/swag/`, a desktop entry, and
the shipped 512 px icon. Scope is also supported. A clean-target launch and dependency audit are
still required before release.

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
