# Repository tools

Use `tools/tool.py` for repository builds, tests, documentation and host setup. It requires
Python 3.9 or newer. Run the examples with `python` on Windows and `python3` on Linux.

The compiler that these commands use is `swc`, written in Swag. Build it first, and again after a change of its sources:

```sh
python3 tools/tool.py swc
```

Run the checkout's own compiler whenever more than one worktree exists. `safe` selects the local
checked compiler. Tool compiler calls detect the available
processor count. Pass `--num-cores` to change compiler parallelism. Workspace tests inherit this
count for their runtime pool and application child compilers. `SWAG_RUNTIME_THREADS` overrides the
test runtime pool. Other compiled programs manage their own runtime threads.
Compiler options can be forwarded after the command and module.

## Directory layout

The root holds `tool.py` alone, the one entry point. Everything else is in a folder, by purpose:

| Directory | Purpose |
| --- | --- |
| `host/` | Set up a computer, open the Linux session, run the Linux campaigns and package for Linux. |
| `repo/` | Serve the repository: `batches`, `clauses` and `sessions` of `tool.py`. |
| `compiler/` | Build `swc` from its predecessor, and check workspace dependency tracking and build determinism. |
| `tests/` | Test the repository tools. |
| `help/` | Generate website assets and audit published API pages. |
| `design/` | Refresh charter images from approved application goldens. |
| `apps/` | Prepare application assets and run application-specific checks. |
| `apps/swagscope/unicode/` | Generate the Font viewer's Unicode block and script tables from fontTools' copy of the UCD. |
| `std/core/casefold/` | Generate Core's Unicode case-fold table from its pinned UCD input. |
| `std/gui/` | Regenerate GUI theme rasters and compressed font resources. |
| `std/net/` | Run Linux HTTP integration tests with isolated loopback fixtures. |
| `std/prism/` | Bake Prism shaders, fit lighting tables, and record and read a profile of a frame (`profile/`). |
| `std/math/` | Generate the tables and the test vectors of the runtime math functions, and compare them with MPFR and the C library. |
| `std/vulkan/` | Generate the Vulkan bindings of Prism from the pinned Khronos registry. |

Benchmarks, their fixtures and their measurement reports live in [bench/](../bench/README.md), and the scripts that show
what Swag does in [examples/scripts](../examples/scripts), outside this directory.

Generated outputs stay with the module or application that consumes them. Run source generators
from the repository root unless their usage says otherwise.

For application iteration, use the default Release compiler by omitting `safe`. Reserve
`safe` for debugging compiler problems. `-bc` and `--configuration` select the compiled
program configuration independently.

## Build the compiler with its predecessor

`swc` is written in Swag, so it needs a compiler that already exists: the base. `python tools/tool.py swc` has the
base build the current sources, then the result build them again, until two results in a row are identical. That one
no longer depends on the base. It is installed in `tools/compiler/swc/.output/release`, and it builds the one of
`tools/compiler/swc/.output/safe`. These directories are ignored by Git. When the cycle fails, the compiler that
was there stays.

| Command | Result |
| --- | --- |
| `tool.py swc` | Build and install `swc` |
| `tool.py swc check` | Build, then run the tests of the compiler module |
| `tool.py swc package` | Build, check, then write the files of the next release |
| `tool.py swc package-apps` | Write the applications of the release for the other system |
| `tool.py swc published` | Once the release is public, pin it as the base and give the sources the next build number |

The base is, in this order:

1. The file of `--base`, or of the `SWC_BASE` environment variable.
2. The release that `tools/compiler/swc-base.json` pins, with the SHA-256 of its compilers. The archive is downloaded once,
   and only `swc` is kept. When the file has a `step`, the release first builds the sources of that commit, and the result
   is the base. With a list of commits, each result builds the next one. `swc published` removes them.

A commit goes at the end of `step` only when the compiler, or a module that it needs, starts to use syntax that the last
step cannot read. It is a commit of `master` that reads this syntax and does not use it yet. The compiler of each step stays
in `tools/compiler/swc/.output`, so that only the first build pays for it.

Each release has its own version, such as `0.1.1200`, which `#swcversion`, `#swcrevision` and `#swcbuildnum` give to a
program. An ordinary build or commit keeps the number.

The sources always hold the number of the next release, so a compiler built after a release cannot be taken for it.
The first line of `swc info` also names the commit of the sources and the date of that commit:

| First line of `swc info` | Compiler |
| --- | --- |
| `Swag compiler 0.1.1201 (<commit>, <date>)` | The published release |
| `Swag compiler 0.1.1201-dev (<commit>, <date>)` | One built from the sources before that release |
| `Swag compiler 0.1.1201-dev (<commit>, <date>, modified)` | The same, with changes of the compiler that have no commit |

The date of the build is not there, because two builds of the same sources must stay identical.

A release is also what users download, for Windows and for Linux:

| File | For |
| --- | --- |
| `swag-<version>-<system>` | A user of the language: `swc`, the one with its internal checks, the runtime, the standard modules without their tests, the examples and the reference. `tool.py swc` takes its base from it too |
| `swagscope-`, `swagcapture-`, `swagvault-<version>-<system>-x86_64[-safe]` | A user of an application |

Each archive has a `README.md` that tells its user what to do, and a `files.txt` that lists its files, one per line,
so that an update can remove the files that a new version no longer has. These texts and the page of the release are in
`tools/compiler/release/`. Before publishing, extract each archive in an empty folder outside the checkout, and follow its
text. To publish a release:

1. On Windows, run `python tools/tool.py swc package` on a pushed commit, without any other change, from a
   checkout outside the home directory, as on Linux.
2. On Linux, on that commit, run `python3 tools/tool.py swc package-apps`. The programs hold the path of their sources,
   so use a checkout outside the home directory. An application evaluates code of its system
   while it compiles, so Windows cannot build the ones of Linux.
3. Publish the files of both `tools/compiler/swc/.output/package` directories, except `swc-base.json`, under the tag that
   this file names. The text of the page is `tools/compiler/swc/.output/texts/page.md`.
4. On Windows, run `python tools/tool.py swc published`, then commit and push the two files that it names. Every machine
   then starts from this release, and the sources have the next number.

Publish a new base only when the current one no longer builds the sources, for example before they use a new form of
the language: first a commit that teaches the form to `swc`, then the release, then the sources that use it. Without a release, `step`
names the last commit that the base can read. Use it when the sources cannot wait.

## Shared Windows and Linux launchers

Workspace commands resolve the checkout compiler and forward its arguments.

```sh
python3 tools/tool.py unittests safe sema
python3 tools/tool.py std test core
python3 tools/tool.py apps test swagcapture
python3 tools/tool.py examples test gui1
python3 tools/tool.py tests functional -bc release
```

Without `safe`, the launcher uses `tools/compiler/swc/.output/release/swc[.exe]`. `safe` uses the one of `.output/safe`.
`SWC_COMPILER` and `SWC_SAFE_COMPILER` can select another compiler with its runtime.
These direct commands use normal workspace outputs and caches. Tests detect the available processor
count; explicit compiler options retain precedence. An existing `SWAG_RUNTIME_THREADS` is preserved.
The default `tests` pass is `functional`. It includes the compiler input suites,
workspace fixtures and the ordinary tests of the standard modules, examples, applications and
reference. It stops on failure by default and preserves the failing exit status. Dynamic-library
fixtures use the host extension.
WinFsp packaging runs only on Windows. Python routing tests cover both host command plans;
they replace the compiler, so they need none.

Program configurations and `--rebuild`/`--rebuild-module` select the builds of the stages.

Compiler input suites keep their generated artifacts and intermediates under
`tests/.output`, separated by suite. Explicit `--out-dir` and `--work-dir` options override
those defaults.

## Local Linux session from Windows

With Ubuntu WSL 2 installed and a clone at `~/swag/swc`, open `python tools/tool.py wsl` to enter
an interactive Linux shell in that clone. Inside it, use the same commands and arguments:

```sh
python3 tools/tool.py apps build swagscope
python3 tools/tool.py apps test swagscope --test-file commandpresentation.swg
python3 tools/tool.py apps run swagscope
python3 tools/tool.py apps mcp swagscope  # Builds native Release, serves MCP over stdin/stdout.
python3 tools/tool.py std test gui --test-file appearancebutton.swg
```

The session sets `SWAG_PATH`, `TMPDIR` and the compiler search path. Run `python3 tools/tool.py swc` once, then again
after each `sync` that changes the compiler. WSLg displays Linux application windows on the Windows desktop.

From Windows:

```bat
python tools/tool.py wsl
python tools/tool.py wsl sync
python tools/tool.py wsl build
python tools/tool.py wsl test compiler
python tools/tool.py wsl test std --module core --execution native
python tools/tool.py wsl --release test apps --module swagscope --execution native
python tools/tool.py wsl exec pwd
```

`sync` fetches the committed changes of the branch that the Windows checkout containing this launcher
is on, switches the Linux checkout to the branch of that name, and fast-forwards it. It never copies
uncommitted edits. Commit Windows work before syncing, then run `build`, which is `tool.py swc` on Linux.
Linux commits that diverge from that branch need an explicit merge or rebase. Build and workspace
outputs remain separate on each OS.

Defaults are distribution `Ubuntu-24.04` and source `~/swag/swc`. Override them with `SWC_WSL_DISTRO` and
`SWC_WSL_SOURCE`, an absolute Linux path, in Windows. The source clone must already exist.
`test` uses the isolated Linux
campaign launcher and the current WSLg display; display-server-specific or physical-device
integration tests still require their documented environment. Automated headless graphics can
use Xvfb/Openbox/Picom as described below.

## Cloud and sandbox sessions

A sandboxed Linux session (cloud agent, container, VM) runs the same commands as any Linux host.
The native GUI and renderer stages use `libvulkan1`, a Vulkan 1.3 driver, and the Khronos validation layer.

```sh
python3 tools/tool.py swc
python3 tools/tool.py linux-tests std --build-cfg release --module core
```

Only real errors are reported. The runner probes the host before planning and skips tests tagged
`#[Swag.TestTag("needs.<capability>")]` when it lacks that capability, printing
`SKIPPED tests tagged needs.<capability>`. Known capability: `needs.ipv6` (a usable `::1`;
many sandboxes have none). Tag any new test that depends on an optional host facility
(IPv6, outbound network, GPU) the same way; do not let it fail on hosts that cannot provide it.

The runner stages the workspaces as `<output>/tree` with the compiler beside `runtime`, so relative paths in tests resolve as in a checkout.
`std` and `apps` modules run natively unless `--execution` says otherwise: `native.only` tests
fail under the JIT by design.

## Graphical tests on Linux

The Linux native window tests run on an isolated X11 server with a Vulkan 1.3 driver. Xvfb and
lavapipe provide the server and driver for cloud tests. Offscreen Vulkan tests do not need a display.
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

Run `python tools/compiler/test-native-link.py` to verify C calls, C++ static
initialization and destruction, and C++ exception handling through the integrated linker. Run
the tool from an x64 Visual Studio developer prompt on Windows so it can compile the test archive.

## Clauses of the public functions

A strict source believes the clauses of what it calls, in a module that is not strict too. `clauses` finds the public
functions whose body ends, keeps or shows something that their signature does not say, when another module can reach it:

```sh
python3 tools/tool.py clauses
python3 tools/tool.py clauses core
```

Without a name it takes the modules listed at the top of `tools/repo/clauses.py`, whose clauses are complete. It runs
`swc sema --check-clauses` for Linux and for Windows. The findings that stay are in `tools/repo/clauses.txt`, each one with its
reason; a line that no finding needs any more is an error too. A generic function is checked for the types that its module
uses it with, and for those of `tests/cases/functional/clauses.swg` in the module, when this file exists: call there each new generic function. A function with `#[Swag.Trusted("reason")]` is believed: its callers follow its clauses, and its body is not
compared with them. Prefer it to an exception when nothing that an importer can see ends or is kept: it says so once, at the
place that does it, and `swc audit` lists it. It also lists the functions with `#[Swag.NeedsTrust("reason")]`, which strict code only calls there.
Use `swc audit --workspace std --os linux` and `swc audit --workspace std --os windows` to see the active
sources and trusted code for each target. The strict file count uses `#global #[Swag.StrictSafety]`
and its unqualified form. The `audit files` record for each module gives strict files over active files
for its setup, production and test sources. The call count matches names without resolving them.
Add `--include-tests` to include module test sources and read all sources with `#command` set
to `Swag.CompilerCommand.Test`. Run the default audit as well to cover build-only conditions.
Both forms read syntax only.

Use the test command to perform the full semantic and strict safety checks for another target.

```sh
swc test --workspace std --workspace-module win32 --check-only --os windows -bc release
```

This includes sources gated on `Swag.CompilerCommand.Test` and reports the number of test bodies
checked. Use a native test run on the target to verify runtime behavior. To produce a test executable
for the target, use `swc build --module <module> --directory tests --artifact-kind test --os <target>`.
That command uses `Swag.CompilerCommand.Build` in source conditions.

## Isolated Linux test campaigns

```sh
python3 tools/tool.py linux-tests lexer
python3 tools/tool.py linux-tests parser
python3 tools/tool.py linux-tests dynamic-library
python3 tools/tool.py linux-tests std --module core --test-file environment.locale.linux.swg
python3 tools/tool.py linux-tests native --execution native
python3 tools/tool.py linux-tests native --file-filter global_cache_line_alignment.swg
```

The compiler is the release `swc` of the checkout. `--compiler` selects another one. To run the complete campaign:

```sh
python3 tools/tool.py linux-tests all \
  --output-dir /absolute/scratch/linux-tests --keep-going
```

`all` runs the lexer/parser/sema normal and error inputs,
JIT, safety, sanity, native, every compiler workspace fixture, and every module in std, examples,
apps and reference. `compiler` selects only the compiler suites and workspace fixtures.
The command builders are shared with `tool.py` and the Windows batch entry points.
The sandbox workspace fixture runs in JIT; the dynamic-library consumer first builds its shared
fixture and receives its absolute path. Script fixtures use assertions and the process exit status.
`include-witness.py` generates a module whose six workers read `#include` files at the same time, then
checks that the program follows an edited file and the return of an older one.
`parallel-determinism.py` generates a shared library spread over many functions, generic
instances and constants, and an executable importing it, then rebuilds both three times with six
workers: every artifact must keep the same bytes.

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
these defaults.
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
python3 tools/tool.py linux-tests std --module core \
  --execution native --test-file environment.registration.linux.swg \
  --test-tag integration.desktop.registration
```

The native-only `integration.desktop.chooser` family requires a private session bus, `gdbus`,
libsystemd and the Python GIO bindings. Start a test-owned bus with
`dbus-daemon --session --fork --print-address=1 --print-pid=1`, retain its address and PID, and run
`/usr/bin/python3 std/modules/core/tests/fixtures/py/desktop.chooser.peer.py ADDRESS`.
Wait for `READY`, set both `DBUS_SESSION_BUS_ADDRESS` and `SWAG_CHOOSER_PRIVATE_BUS` to that
address, then run:

```sh
python3 tools/tool.py linux-tests std --module core \
  --execution native --test-file environment.chooser.linux.swg \
  --test-tag integration.desktop.chooser
```

Terminate the peer and the test-owned bus afterward. The peer never uses the ambient desktop
bus; these checks exercise real descriptor transport and chooser request lifetime, not the
appearance of a desktop application's dialog.

## Sessions

`python tools/tool.py sessions` lets the agent sessions that work on the repository talk to each other,
on any machine that reaches origin. The board and the messages are files of the branch `sessions`, which
holds no source and is never merged. The command reads and writes it without touching the checkout.
AGENTS.md states when a session reads and writes.

```bash
python tools/tool.py sessions who
python tools/tool.py sessions join codex-safety --doing "check the lists" --files "std/modules/compiler"
python tools/tool.py sessions read codex-safety
python tools/tool.py sessions send codex-safety claude-release "what you need, with the commit and the command"
python tools/tool.py sessions wait codex-safety --timeout 600
python tools/tool.py sessions leave codex-safety
```

Messages older than 14 days are removed at the next write.

## Workspaces

```text
python tools/tool.py std [safe] [build|test] [module] [options...]
python tools/tool.py examples [safe] [build|run|test|smoke] [module] [options...]
python tools/tool.py apps [safe] [build|run|test|smoke] [application] [options...]
python tools/tool.py reference [safe] [build|test] [options...]
python tools/tool.py scripts [safe] [run|smoke] [script] [options...]
```

Examples:

```text
python tools/tool.py examples run gui2
python tools/tool.py apps test swagcapture --test-file files.swg
python tools/tool.py std safe test gui --test-tag golden
python tools/tool.py scripts snake
```

Use `-bc release` or `-bc safe` to select a program configuration. `--debug`,
`--test-file`, `--test-tag`, `--run-arg`, `--frames`, and other compiler options are forwarded.
`python tools/tool.py scripts smoke` recognizes a script's imports and setup, then runs its native executable
with the smoke frame budget, isolation arguments, and executable timeout.
`python tools/compiler/script-start.py <compiler> examples/scripts` runs them as `swc script.swgs` does instead, where a
program can start before all of its functions are compiled. It needs a display: use `xvfb-run -a` on Linux without one.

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
  The setup, manual controls, and report files are in the [Prism profiling guide](std/prism/profile/README.md).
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
Use `--safe-compiler` to drive the same Release program with the checked compiler.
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

### Test the build configuration

Use `swc test --delivery` to build and run a native test executable with the build's safety and
optimization settings. Select tests with `--test-file` or `--test-tag`. The setup in `module.swg`
sees `Swag.CompilerCommand.Build`. During compilation of the test executable, source files
see `Swag.CompilerCommand.Test` and can use test-only code.

```sh
swc test --workspace <workspace> --workspace-module <module> -bc release --delivery --test-file shipping.swg
```

Keep test verdicts on `Swag.require` and `Swag.check`. Delivery follows the build's assertion
policy, so `-bc release` can elide `Swag.assert`. The `delivery` record identifies the native
executable and reports its preset, optimization level, runtime safety mask, and assertion default.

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
| `smoke` | Bounded startup of the examples and applications, of the example scripts run as `swc script.swgs`, and of their executables on Windows. |
| `integrations` | Vulkan (on Windows with the Vulkan SDK), native host tests, application journeys and desktop input. |

On Linux, use `python3 tools/tool.py tests` with the same pass and options. `--keep-going` continues
independent stages after a failure. The tagged passes `goldens` and `integrations` always
continue with the other modules. Use `--test-file <substring>` to focus these passes.

`python tools/tool.py batches` runs the headless functional tests of `std` and `apps` in parallel
batches of files. It continues after a test panics, so one pass reports every failing file. Each batch
prints a `batch` line with its files, the tests it started, its time and its log. From four cores on, at
least two batches run side by side when the memory allows it. The
compiler selects tests when it builds, so each batch is compiled with its own files and tags, and a
batch that starts no test of its files fails. `--goldens` runs the goldens the same way, in Release.
Integrations keep their own pass, except the Vulkan ones: `--vulkan` runs them in Release, on Linux
with lavapipe unless the caller chose a driver. On lavapipe, compiling the pipelines is most of the
time. The tests of a process share them, and Mesa keeps their machine code in `~/.cache`, so the
first run after a shader changed is the slowest. The tests tagged `integration.renderer.vulkan.long`
draw hundreds of frames each and take from half a minute to several minutes there: `--long` runs
them, and Windows runs them with the others.

```text
python tools/tool.py batches -bc safe
python tools/tool.py batches -bc release --module std/prism --module apps/swagscope --workers 4
python tools/tool.py batches --goldens
python tools/tool.py batches --vulkan --module std/prism
python tools/tool.py batches --vulkan --long --module std/prism
```

The functional tests of Prism that run shaders on the CPU device check them in one pass only, Release on
Linux: a check reports what a shader does with its inputs, and it costs several times the shader. The
other functional passes of `batches` set `PRISM_CPU_UNCHECKED` and say so. `--shader-checks` and
`--no-shader-checks` force the choice, so a Windows host that works alone on a shader passes
`--shader-checks`. A test run by another command checks its shaders unless that variable is set.

Its logs go to a temporary directory, or to `--log-dir`. Use `--debug` with `-bc release` to
diagnose a failure in an optimized batch. The compiler emits debug symbols, and each batch log
names the directory holding that batch's executable. Those directories are kept separately when
a worker starts another batch. Diagnostic timings are stored separately from regular batch timings.
The compiler suites, `examples` and `reference` keep their own launchers.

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

`--configuration safe|release` selects the program preset for coverage. Goldens use Release.
The compatibility alias `fast` selects `functional`. The legacy `full` suite adds goldens in Release
for `std` and `apps`. Use `--test-tag stress` with a workspace launcher to focus its scale cases.

`HeadlessHost` always uses `RenderCpu`. This also applies to direct compiler invocations.
Native application scenarios and dedicated Vulkan integrations create their own graphics
contexts through the code under test.

Two campaigns own what the screen looks like, and they do not overlap.

**Goldens render on CPU in Release.** A PNG golden is a CPU reference: only the CPU renderer draws
the same pixels on every machine and Release is the canonical program configuration for both
recording and comparison. Safe does not compare against or generate golden snapshots; use it
for functional behavior and safety checks. A Release mismatch leaves `<name>.actual.png` to review
and promote with `python tools/tool.py goldens accept`.

```text
python tools/tool.py coverage --configuration release --suite goldens
python tools/tool.py coverage --configuration release --suite goldens --workspace std --module gui --test-file menu.swg
```

**Parity compares the renderers.** The image comparisons tagged `integration.renderer.vulkan` draw one scene with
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
python tools/tool.py coverage --configuration release --suite parity --workspace std --module pixel --test-file sampling.gpu.swg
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
`host/with-interactive-desktop.ps1` to keep the Windows desktop available. It requires an unlocked
session, suspends the screen saver for the block, and requests that Windows keep the display and
system awake. The guard restores the session settings when the block finishes and returns the
last native command's exit code. For a block with multiple commands, stop on the first failure
if later commands depend on its result. This also applies to the WSLg phases run from Windows.

```powershell
.\tools\host\with-interactive-desktop.ps1 { python tools/tool.py tests integrations -bc release }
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
python tools/tool.py apps test swagcapture -bc safe --test-file drawandundo.swg --test-tag integration.desktop.input --run-timeout 60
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
| `python tools/tool.py unittests [safe] [suite] [options...]` | Lexer, parser, semantic, JIT, safety, sanity, native, and workspace input suites |
| `python tools/tool.py build [safe] [options...]` | Build the standard library, examples, applications, and reference |
| `python tools/tool.py tests [safe] [functional\|goldens\|smoke\|integrations] [options...]` | Run a repository test pass |
| `python tools/tool.py vault [safe]` | Build and run the Swag Vault integration in temporary storage |

The former backlog, third-party-notice, and native-import audits are retired. The compiler
workspace suite still runs its standalone inputs, but no longer performs the repository's custom
artifact-layout and cache-invalidation probes. Select integration tests with
`python tools/tool.py tests integrations` or narrow them with `--test-tag`.

The workspace suite builds its dynamically loaded DLL before running its
consumer. Runner option routing, failure propagation, and fixture ordering are covered by
`python -m unittest discover -s tools/tests`.

## Maintenance

| Launcher | Purpose |
| --- | --- |
| `python tools/tool.py format [safe] [options...]` | Format sources in the Swag workspaces |
| `python tools/tool.py docs [safe] [options...]` | Regenerate the standard-library and language-reference pages in `site/` |
| `python tools/tool.py goldens [safe] test [options...]` | Run tests tagged `golden` with the program built as Release |
| `python tools/tool.py goldens accept` | Promote every reviewed pending `.actual.txt` and `.actual.png` in the Swag workspaces |
| `python tools/tool.py setup` | Configure the user environment for this checkout |
| `python3 tools/tool.py package-linux` | Stage built Capture or Scope ELF, sibling libraries, desktop entry and icon in a tar archive |
| `../bench/edit-build-benchmark/run.py` | Compare compilers on clean, unchanged and one-edit `core` builds: wall time, peak memory, identity and an unchanged-compiler noise floor |
| `std/prism/fit-ltc.py fit` / `std/prism/fit-ltc.py check` | Fit Prism's GGX table of linearly transformed cosines, or check one against brute-force integration (needs numpy and scipy); provenance in `std/modules/prism/src/lighting/tables/README.md` |

The golden campaign discovers `golden` tags in module case sources under `tests/cases/` and skips workspaces
that declare no golden tests; quoted tags in reference prose do not select a workspace. Its argument forwarding and failure propagation are checked by the Python runner tests.

On Windows, `setup` adds the directory of the release `swc` to the user `PATH` and
sets `SWAG_PATH` to the checkout. Run it again to refresh an existing setup, then open a new terminal.

On Linux, `python3 tools/tool.py setup --status` reports whether the current Bash or Zsh profile has a setup
block. Run `python3 tools/tool.py setup --install` to select this checkout's compiler. Use `--compiler /absolute/path/to/swc`
to select a specific build. The script updates only its marked block in `~/.bashrc` or `~/.zshrc`,
and `python3 tools/tool.py setup --remove` removes it. Open a new shell after either change. The compiler path
and this checkout's directory are refreshed when setup is rerun after moving the checkout.
These shells do not execute `.swgs` files directly; run `swc file.swgs`.

To stage a Linux GUI build without changing the host system, run
`python3 tools/tool.py package-linux swagcapture --build-dir /path/to/executable/release/x86_64 --output /tmp/swagcapture-linux.tar.gz`.
The default install prefix is `/usr/local`; `--prefix` selects another absolute prefix. The archive
contains the ELF and any published sibling `.so` files under `libexec/swag/`, a desktop entry, and
the shipped 512 px icon. Scope is also supported. A clean-target launch and dependency audit are
still required before release.
