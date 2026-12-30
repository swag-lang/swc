# Tooling Backlog

The build, the sandbox, and the test harness — everything that surrounds the compiler rather than
being compiled by it.

[README.md](README.md) defines the shared backlog conventions.

### repo.tooling.003 — Matroska timing and display-size cases lack reproducible fixtures

- Tags: #test #video
- Evidence: `matroska.swg` covers the absent-display-size fallback and non-square geometry
  in an in-memory track. The file-backed reader still lacks small authored fixtures whose
  timestamps disagree with `DefaultDuration` or whose display size differs from storage.
- Next: write a small Swag or Python producer that emits an EBML document element by element,
  so a test can request exactly the header a defect needs. This is test tooling: `std/video`
  writes no Matroska.
- Done when: a checked-in producer reproducibly creates both small header cases and tests
  verify timestamp-derived frame rate and non-square display geometry without private media.

### repo.tooling.008 — Record module timings with load observed during each sample

- Tags: #optim #test #build #compiler #tooling
- Evidence: GUI rebuild samples varied more than fivefold when the measurement mixed different
  system load and compiler paths. A peak-memory increase and a documentation slowdown remain
  unconfirmed under a controlled load.
- Next: time GUI, Pixel and OGL directly and record system CPU deltas during each sample.
  Match warm dependencies, affinity and compiler options between paired runs. Repeat
  documentation and `--optimizer-stats` runs under their own stated controls.
- Done when: GUI, Pixel, and OGL regressions can be assessed with repeatable paired module
  timings and memory peaks, and a disturbed sample is identified in the record.
- Related: std.compiler.073

### repo.tooling.010 — Separate cross-language build scenarios from compiler throughput

- Tags: #optim #test #build #compiler #tooling
- Evidence: warm toolchain caches, dependency verification and linking can dominate a small
  build. C++ processes included headers and Swag collects runtime sources. Native executables
  and managed bytecode exercise distinct output paths.
- Next: define versioned scenarios for application rebuilds with prepared dependencies,
  dependency rebuilds, and a real source edit. Keep bytecode and native outputs distinct.
  Generate temporary equivalent sources at several sizes with minimal imports. Time semantic
  checking, object generation and linking where supported. Record cache policy, flags, worker
  counts, repetitions and dispersion with every scenario.
- References: [compiler-benchmark](https://github.com/nordlow/compiler-benchmark) separates
  synthetic checking, compilation and linking;
  [rustc-perf](https://github.com/rust-lang/rustc-perf/blob/main/collector/README.md) separates
  profiles and full/incremental scenarios for the same compiler family.
- Done when: the report identifies each timing's artifact and dependency state, never mixes
  incompatible scenarios in one speedup, and compiler-throughput claims use controlled size
  scaling rather than small application build minima.

### repo.tooling.012 — Exercise the Vault create, close and reopen journey

- Tags: #test #ui #tooling
- Evidence: Capture and Scope have native document journeys. Vault's tagged Windows resident
  journey checks the hub, while its container and privileged mount tests use separate boundaries.
  [Application scenarios](../docs/testing/application-scenarios.md)
- Next: drive Vault's normal create, close and reopen commands over a temporary vault, with real
  services, presentation checkpoints and stage deadlines. Keep driver, mount and elevation checks
  in the privileged integration campaign.
- Done when: `integration.application.journey` selects a deterministic Vault lifecycle test,
  failures name the stage and ordinary tests remain usable without desktop or privileges.

### repo.tooling.013 — Measure reliable agent changes on repository tasks

- Tags: #test #language #compiler #tooling
- Next: freeze tasks with independent behavioral tests for adding an enum case, changing an
  overload, repairing an invalidated borrow, preserving a destination on file failure and
  reproducing a native test failure. Include code that compiles but violates the requirement.
  Run paired trials across multiple agents at matched tool and time budgets.
- Done when: the campaign reports first-patch and final behavioral success, false greens,
  repair attempts, time to verified success and use of unchecked assertions or escape
  hatches. Use the results to rank migrations with compatibility costs, including generic
  delimiters, multidimensional array forms, conditional chains and control-body delimiters.
- Related: std.compiler.056, std.compiler.061.

### repo.tooling.014 — Report equivalent test campaign outcomes on both hosts

- Tags: #test #build #tooling
- Evidence: `tools/host/linux-tests.py` records a JSON stage plan and report. The shared `tools/tool.py`
  builds stage commands for both hosts, but its normal Windows launch prints stage outcomes only
  to the terminal. [CTest JUnit reports](https://cmake.org/cmake/help/latest/manual/ctest.1.html#cmdoption-ctest-output-junit)
- Next: expose the same optional machine-readable stage report through the shared launcher and
  preserve the existing compiler record format. Include selected settings and state for stages
  skipped, stopped, timed out or failed.
- Done when: both hosts emit the same schema with exact commands, durations, outcome and log
  paths for attempted stages, and a partial run identifies every remaining stage.
- Related: std.compiler.061, platform.portability.001

### repo.tooling.016 — Make `batches` run every test that it counts

- Tags: #bug #test #build #tooling
- Evidence: `python3 tools/tool.py batches --module std/truetype` prints `32 passed, 0 failed`, and the module has 252
  tests. The tool builds the test program with one file as filter, then chooses the others when it runs. A program
  that `swc` builds holds only the tests chosen at build time, and ignores `swag.test-file=` and `swag.test-tag=`. The
  Vulkan pass of `prism` uses this tool: do not trust it before this is corrected.
- Next: make the test programs obey these two arguments, natively and with the JIT. Build with all the tests, and fail
  when the batches together do not run them all.
- Evidence: on 2026-12-24 the session "Release officielle GitHub" saw the same on Windows, and changed
  `tools/repo/test-batches.py` in a local commit that is not pushed yet: each batch builds its own tests, and one that runs
  none fails. Do not correct it a second time. The same session takes app.scope.043, app.scope.video.023 and
  app.scope.viewers.024.
- Done when: the tool runs the 252 tests, and fails when a batch chooses nothing.

### repo.tooling.017 — Check on Windows the programs that end their global variables

- Tags: #test #validate #windows
- Evidence: the `opDrop` of the global variables runs at the end of the program. On Linux this showed that `audio`
  left its engine running, which blocked the program. Nothing ran on Windows with this change.
- Evidence: the `opDrop` of the global variables runs at the end of the program. On Windows, in release and devmode, a
  DLL with such a variable loads and closes twice and drops it each time, and the test programs of `swagcapture`,
  `swagvault` and `swagscope` end without an error.
- Next: with the compiler of `master`, close `swagcapture`, `swagvault` and `swagscope`, and run their tests. Load and
  close a DLL that has a global variable with `opDrop`.
- Done when: each of them ends by itself, without an error.
- Related: std.compiler.099

### repo.tooling.018 — Finish removing what makes a test depend on the load or the machine

- Tags: #test #flaky #tooling
- Evidence: `events.swg` of `gui` (near line 395) overlaps work for 20 ms, the tray tests pace at 500 ms and the idle
  session test at 60 ms; the busy wait of the `memory_model` reference, the unseeded random of the example smokes, the
  opt-in time budgets of `webcapture`, and the FAudio underrun timing remain.
- Evidence: `filebrowserctrl.swg` and `library.swg` of Swag Capture read `DateTime.now()`; `encoder.slices.swg` needs more
  than one processor; XAudio2 and installed-font tests are opt-in; `requireNoKeptBlock` of `prism` loops.
- Evidence: tests use the real desktop (screen integration), a just closed port as a refused connection, IPv6 and
  multicast, and on Linux `http_proxy`. Some bounded loops remain where each turn is synchronous.
- Evidence: only part of the golden coverage gaps of the document viewers, `prism` and its importers is closed.
- Evidence: the changes of Linux-only test files were not run, and a Linux semantic check reported `Sync.Event` not found
  in `core/tests/cases/integration/thread/event.linux.swg`.
- Next: take the cases that decide a result first (timed overlaps, clock reads), then the coverage gaps.
- Done when: no test result depends on elapsed time, the date or what is installed, unless the test says that it skips.

### repo.tooling.019 — Compile the code samples of the documentation

- Tags: #docs #test #tooling
- Evidence: nothing compiles the `swag` fences of the documentation comments and of `std/modules/*/help`. A pass by hand
  over the 260 samples of the runtime and of the modules that the applications use found fifteen that no longer compiled:
  a removed `do`, `for count` without a binding, `->string?`, `Encoder!{Serialization}.Write.Xml`, `return` in `#main`, an
  ambiguous `Point`, samples of another type.
- Evidence: a sample often starts from names of its context (`view`, `painter`), so half of them need declarations to
  compile. Unused results are normal in a sample.
- Next: let a fence state its context, for example as hidden lines that the generator leaves out, then have
  `tools/tool.py docs` give each fence to `swc sema`.
- Done when: a sample that stops compiling fails the generation of the documentation, and names its file and line.
