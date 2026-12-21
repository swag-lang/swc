# Tooling Backlog

The build, the sandbox, and the test harness — everything that surrounds the compiler rather than
being compiled by it.

[README.md](README.md) defines the shared backlog conventions.

### repo.tooling.003 — Matroska timing and display-size cases lack reproducible fixtures

- Evidence: `matroska.swg` covers the absent-display-size fallback and non-square geometry
  in an in-memory track. The file-backed reader still lacks small authored fixtures whose
  timestamps disagree with `DefaultDuration` or whose display size differs from storage.
- Next: write a small Swag or Python producer that emits an EBML document element by element,
  so a test can request exactly the header a defect needs. This is test tooling: `std/video`
  writes no Matroska.
- Done when: a checked-in producer reproducibly creates both small header cases and tests
  verify timestamp-derived frame rate and non-square display geometry without private media.

### repo.tooling.005 — An incremental Release build can mix two versions of the diagnostic table

- Evidence: a warm Release object tree linked `SemaClone.obj` older than `Errors.Sema.inc`.
  Inserting an ID shifted nearby printed diagnostics, and recompiling that translation unit
  restored them. `DiagnosticTypes.h` includes the ID catalogs, while `.msg` files supply text.
- Next: reproduce a catalog edit over a warm Release object tree and inspect the MSBuild tracked
  reads for `DiagnosticTypes.h`, its `.inc` catalogs, and the affected translation units. Distinguish
  an identifier insertion in `.inc` from a message-only edit in `.msg`, then fix the dependency
  that fails to invalidate.
- Done when: an incremental Release build after ids are added to an `.inc` catalog either
  recompiles what depends on them, or cannot produce a binary whose reported id and printed text
  disagree.

### repo.tooling.007 — Separate formatter input preparation from formatter cost

- Evidence: formatting a fresh private copy spends most sampled worker time opening files (`SourceFile::loadContent`, mostly
  `NtCreateFile`). Formatting the original sources spends most of it in `Formatter::prepare`,
  with little in indentation. Sharing the indentation pass's two line-column computations
  gave no measurable gain and was removed. Do not retry it without a new profile.
- Next: measure fresh-copy and original-source formatting separately, attribute the opening
  delay externally, and profile the formatter's dominant passes before choosing another change.
- Done when: the campaign distinguishes input-opening cost from formatting CPU and a retained
  optimization has an order-alternated speed gain with identical output and measured memory.

### repo.tooling.008 — Record module timings with load observed during each sample

- Evidence: GUI rebuild samples varied more than fivefold when the measurement mixed different
  system load and compiler paths. A peak-memory increase and a documentation slowdown remain
  unconfirmed under a controlled load.
- Next: time GUI, Pixel and OGL directly and record system CPU deltas during each sample.
  Match warm dependencies, affinity and compiler options between paired runs. Repeat
  documentation and `--optimizer-stats` runs under their own stated controls.
- Done when: GUI, Pixel, and OGL regressions can be assessed with repeatable paired module
  timings and memory peaks, and a disturbed sample is identified in the record.
- Related: compiler.optimization.029

### repo.tooling.009 — Measure Release LTO build cost and compiler throughput

- Evidence: Release currently disables whole-program optimization and link-time code
  generation (`swc.vcxproj`, also documented in `tools/README.md`). Earlier LTCG links took
  several minutes, including after a change to one semantic-analysis source; those observations
  are not a current comparison of compiler throughput, memory and incremental build cost.
- Next: measure compiler throughput, binary size, peak memory and incremental link time with
  and without LTO under comparable load; consider a separate fast-iteration build if the costs
  outweigh the measured compiler throughput benefit.
- Done when: comparable measurements support the Release policy and any fast-iteration option
  has an explicit place in the build workflow.

### repo.tooling.010 — Separate cross-language build scenarios from compiler throughput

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

- Evidence: Capture and Scope have native document journeys. Vault's tagged Windows resident
  journey checks the hub, while its container and privileged mount tests use separate boundaries.
  [Application scenarios](../docs/testing/application-scenarios.md)
- Next: drive Vault's normal create, close and reopen commands over a temporary vault, with real
  services, presentation checkpoints and stage deadlines. Keep driver, mount and elevation checks
  in the privileged integration campaign.
- Done when: `integration.application.journey` selects a deterministic Vault lifecycle test,
  failures name the stage and ordinary tests remain usable without desktop or privileges.

### repo.tooling.013 — Measure reliable agent changes on repository tasks

- Next: freeze tasks with independent behavioral tests for adding an enum case, changing an
  overload, repairing an invalidated borrow, preserving a destination on file failure and
  reproducing a native test failure. Include code that compiles but violates the requirement.
  Run paired trials across multiple agents at matched tool and time budgets.
- Done when: the campaign reports first-patch and final behavioral success, false greens,
  repair attempts, time to verified success and use of unchecked assertions or escape
  hatches. Use the results to rank migrations with compatibility costs, including generic
  delimiters, multidimensional array forms, conditional chains and control-body delimiters.
- Related: compiler.query.002, compiler.command.test.001.

### repo.tooling.014 — Report equivalent test campaign outcomes on both hosts

- Evidence: `tools/linux-tests.py` records a JSON stage plan and report. The shared `tools/tool.py`
  builds stage commands for both hosts, but its normal Windows launch prints stage outcomes only
  to the terminal. [CTest JUnit reports](https://cmake.org/cmake/help/latest/manual/ctest.1.html#cmdoption-ctest-output-junit)
- Next: expose the same optional machine-readable stage report through the shared launcher and
  preserve the existing compiler record format. Include selected settings and state for stages
  skipped, stopped, timed out or failed.
- Done when: both hosts emit the same schema with exact commands, durations, outcome and log
  paths for attempted stages, and a partial run identifies every remaining stage.
- Related: compiler.command.test.001, platform.portability.001

### repo.tooling.015 — Probe shaderc for the tests that compile shaders

- Evidence: `tools/linux-tests.py` skips tests tagged `needs.<capability>` for the capabilities it
  probes (for example IPv6), and the Prism CPU device tests need `libshaderc.so.1` or
  `shaderc_shared.dll`. A host without it fails them instead of skipping them, and the Windows
  launcher has no probe.
- Next: add a `shaderc` probe on both hosts, tag the tests that compile shaders `needs.shaderc`,
  and print the same skip line.
- Done when: a host without shaderc reports those tests skipped and every other test passes.
- Related: std.prism.validation.003
