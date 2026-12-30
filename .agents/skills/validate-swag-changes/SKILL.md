---
name: validate-swag-changes
description: Select, run, and report the smallest sufficient builds and tests for a Swag repository change. Use whenever planning validation, compiling swc, choosing devmode/release configurations, deciding whether dedicated debug-information tests need --debug, selecting compiler suites or bin module/application tests, focusing #test execution by source file or tag, choosing concrete consumers, reviewing text or image goldens, or deciding whether a broad repository campaign is justified.
---

# Validate Swag Changes

Prove the behavior that moved with the cheapest boundary that can observe it. Do not infer a
campaign mechanically from changed paths and do not run every configuration by habit. Scheduled
full campaigns provide periodic breadth; change validation provides precise evidence.

Before selecting or running any validation, confirm the checkout is on `master` and that its tip
matches freshly fetched `origin/master`, following
[Start Every Session From The Current Master](../modify-swag-codebase/SKILL.md#start-every-session-from-the-current-master).
Never validate a task from an environment-provided `work` branch or stale checkout. If local task
changes block fast-forwarding for a task the user explicitly asked to push, preserve their diff
outside the checkout, fast-forward `master`, reapply and resolve it as described in
[modify-swag-codebase](../modify-swag-codebase/SKILL.md), then validate the resulting current
checkout. If the remote advances after a local task commit, merge `origin/master` into local
`master`, preserving both histories, then validate. Do not ask separately whether to sync or merge.
For other tasks, stop validation and preserve local changes if synchronization cannot be done
safely.

Follow the external scratch-directory rule in
[modify-swag-codebase](../modify-swag-codebase/SKILL.md) for every campaign: logs, temporary
workspaces, before/after snapshots, compiler copies, and experimental outputs stay outside the
checkout, even when an in-tree path is ignored by Git. Check the command's working directory and
default output paths before launching a temporary reproducer.

## Make Three Independent Decisions

Inspect the final diff and decide, in order:

1. Which compiler executable must drive validation: the devmode `swc`, the release one, or both.
2. Which compiled-program configuration can execute the changed path. Choose `devmode`, `release`,
   `release-safe`, or a justified combination. Select `--debug` independently for a dedicated
   debug-information test.
3. Which smallest behavioral boundary observes the change: one test file of the compiler module, compiler source
   file, module test file, application consumer, smoke, generated diff, or golden.

`dm` chooses the devmode `swc`. `-bc release` chooses the configuration of the
Swag program the compiler builds. Routine validation in the Swag workspaces uses the release `swc`
and explicitly selects the Release program configuration. The release campaign also
uses the Release compiler. A local Windows session checks only what Windows alone can prove, in
`release`, and a Linux session runs the rest, the `devmode` functional tests included. See [Prompt 9](../../../backlog/repo.prompts.md#9-official-release-release).

Cloud and sandbox Linux sessions use the same commands (see "Cloud and sandbox sessions" in
`tools/README.md`): build with `g++-14`, install `libegl1`, run `python3 tools/tool.py linux-tests`. The runner
skips tests tagged `needs.<capability>` (for example `needs.ipv6`) on hosts that lack the
capability, so every reported failure is a real one. Tag any new test that needs an optional host
facility; never accept a failure caused by the sandbox.

Write the intended validation before launching it. Add a surface only when the changed behavior
can reach it.

## Choose The Compiler Executable

- Use the release `swc` by default for builds and tests in the Swag workspaces. Select the compiled program
  configuration separately with `-bc` or `--configuration`.
- Use the devmode `swc` (`dm`) when debugging compiler problems, including compiler
  source changes that need its assertions and safety guards. For Release-only failures, or shipped compiler
  time, memory and size, use the release one. `python tools/tool.py swc` builds both.
- Treat a new possible deadlock, race, use-after-lifetime, or timing-dependent ordering as an
  architecture change. Exercise the failing path with real parallelism and repeat the focused
  reproducer when timing is part of the risk. Compare compiler executables if the evidence
  points to a compiler defect.
- Do not build the Release compiler merely because the program configuration is `release`.

## Choose Program Configurations

The registered presets are the contract:

| Configuration | Relevant properties | Select it for |
| --- | --- | --- |
| `devmode` | Faster compilation with runtime safety and static sanity checks. Allocator safety and diagnostics capabilities are enabled by default. | Focused diagnosis with runtime guards |
| `release` | Full optimization, static sanity checks, and aggressive floating-point assumptions. Runtime guards and allocator capabilities are off by default. | Repository health and routine workspace validation |
| `release-safe` | Full optimization with runtime safety and static sanity checks. Allocator safety and diagnostics capabilities are enabled by default. NaN and infinity keep their meaning. | Default compiler preset and guarded delivery |

Ordinary `swc test` enables `.Assert` by default in every preset. `swc test --delivery` runs
selected tests from a native executable with the build's safety and optimization settings. The
module setup sees `Swag.CompilerCommand.Build`, and test sources see `Swag.CompilerCommand.Test`.
Local `Swag.Safety` overrides apply in both modes. Keep test verdicts on `Swag.require` and `Swag.check`.

No preset emits CodeView or PDB information by default. `--debug` is an orthogonal output
request, not a third configuration: use it only for the dedicated compiler unit tests that inspect
debug symbols, types, source checksums, line mappings, breakpoint addresses, or PDB consumption.
Do not add it to examples, standard modules, applications, the reference, workspace tests, or a
whole language suite merely to keep debug-information generation exercised.

Apply these reductions:

- Start with `release` when the code path exists in every preset. Compare with `devmode`
  on the smallest reproducer when the failure may depend on the Release program configuration.
- For an optimization or micro-pass change, use `release` when it executes the pass. Add
  another preset only when it exercises a distinct relevant path.
- For runtime safety guards use `devmode`, or `release-safe` to exercise full optimization with the
  guards still enabled.
- For static sanity analysis, one representative configuration is enough unless the rule reads a
  configuration value or interacts with optimized lowering.
- For allocator behavior exposed through an explicit build setting or tag, enable that setting in
  the focused allocator test; use `devmode` for the normal guarded allocator path.
- Add a second configuration only for an actual semantic branch, preset difference, or known
  configuration-sensitive regression. `--all-cfg` is not a confidence shortcut.

## Choose The Smallest Boundary

### Use The Development Coverage Modes

For routine `std` and `apps` feedback, use the `functional` pass. It selects headless
functional tests, including `stress` cases, and excludes tests tagged `golden`. Narrow a wider
feedback run to the owning workspace and module:

```text
python tools/tool.py coverage --configuration release --suite functional --workspace std --module gui
python tools/tool.py coverage --configuration release --suite functional --workspace apps --module swagscope
```

During a change, prefer the exact test file first. Run the module's `functional` selection when several
test families or shared state changed. These modes do not replace the compiler suites under
`python tools/tool.py unittests` when compiler behavior changed.

Tag a test `stress` when its contract depends on deliberately large synthetic inputs, scale limits,
large corpora, dimensions, memory bounds or sustained streaming work. Keep a small counterpart when
it can prove the ordinary behavior. Use `--test-file` on the owning workspace launcher to select an
individual case or `--test-tag stress` to select the module's scale cases. A test's duration alone
does not make it a stress case.

`HeadlessHost` always uses the CPU renderer in coverage suites and direct compiler tests.
Use `goldens` when changes can reach snapshots beyond a confidently bounded set.
Use `python tools/tool.py tests` with `functional`, `goldens`, `smoke` or `integrations` for a
repository-wide campaign. Select each pass for the behavior it covers. The `parity` coverage suite
selects tests tagged `integration.renderer.opengl` that exercise the renderers directly.
Run the Vulkan integrations of Prism with `python tools/tool.py batches --vulkan --module std/prism`.
Tag a Vulkan test `integration.renderer.vulkan.long` when it takes more than 30 seconds on lavapipe.
Open its device with `openTestDevice`, which shares the native device and its pipelines.

### Generated-code optimizations

For an optimization that can change generated code, select the affected workload and callers
from existing applications, modules or language tests. Use a fresh equivalent example in external
scratch storage when isolating an operation or comparing against another compiler. Include an
independent code shape reached by the same rule and a counterexample when applicable.

Preserve the baseline compiler and runtime before rebuilding. Use the same sources, inputs,
program configuration and worker count for both revisions, force regeneration and isolate caches.
Verify outputs with a focused test or checksum. Check final disassembly with the platform's
disassembler and use `--print-micro` to explain Swag lowering. Inspect the changed executed paths
and shared callees, including changes with equal instruction totals. Compare memory traffic, calls,
branches, spills and dependency chains per iteration or call. Resolve hot-path losses or explain
the trade with its execution counts.

Follow [Prompt 2](../../../backlog/repo.prompts.md#2-generated-code-performance-performance) for comparisons
with production compilers on matching contracts. Static evidence can justify keeping a change.
A runtime gain needs a controlled before/after measurement on the affected workload.

### Non-executable changes

- Documentation-only compiler work (`src/doc` of the compiler module, the `doc` command, or its private helpers): build
  Release, run `python tools/tool.py docs -bc release`, and inspect the generated HTML diff. Run no GUI
  campaign unless another command path changed.
- Formatter-only compiler work (`src/format` of the compiler module, the `format` command, or its private helpers): build
  Release, run `swc format` on `std`, `apps`, `examples`, `reference`, `runtime` and `tests`, and inspect the source diff. That full formatting result
  is the test; do not add compiler suites or format unrelated repository trees.
- Repository prose, backlog, or skill-only work: run the relevant static validator or search and
  inspect the diff. No compiler build is evidence for prose.
- Tool-only work: invoke the changed command with `-h` when it provides usage, then run
  the narrowest harmless command that reaches the edited branch. Do not run the complete
  `python tools/tool.py tests` campaign merely because a launcher changed.

### Compiler and runtime changes

| Changed behavior | First boundary |
| --- | --- |
| any part of the compiler module | its functional tests, with `python tools/tool.py std test compiler --test-file <file>` |
| lexing | `lexer` suite, focused with `--file-filter` when one standalone input proves it |
| parsing | `parser` suite, focused with `--file-filter` |
| semantic analysis or diagnostics | `sema` suite, focused with `--file-filter` |
| compile-time/JIT execution | `jit` suite |
| runtime safety insertion or panic | `safety` suite in a guarded configuration |
| static sanity analysis | `sanity` suite |
| native lowering, micro backend, ABI, or emitted code | `native` suite in a configuration that executes the path |
| module graph, import, cache, workspace, publication, or cross-module artifact lifetime | `workspace` suite or its exact workspace module reproducer |
| linker, PE/PDB, or debug information | focused tests of the compiler module, `native` suite, plus one real linked consumer when the contract crosses the linker |
| driver command or process launch | the exact command boundary; add a suite only if the defect reduces to it |

In the compiler module, `codeview.swg` and `elf.debug*.swg` own the records, types and line mappings;
`pdb.swg` and `driver.debug.linux.swg` own the file that a debugger reads. They enable debug information
explicitly. Keep that opt-in inside these tests: do not
forward `--debug` to `python tools/tool.py unittests`, because that would compile unrelated suites with debug
information too.

Run the regression file first. Extend to its suite only when neighboring cases share the changed
mechanism. Extend to a linked application, reference, or workspace only when the contract crosses
that boundary.

Changes under `runtime` follow behavior, not directory: allocator changes use allocator
tests, panic/safety changes use safety tests, ABI/startup changes use native tests, and lifecycle
across modules uses the workspace suite.

### Standard modules, applications, examples, and the reference

For Prism frame timing, use `prism.view.profile` to capture CPU jobs and GPU passes. Open its
`timeline.json` in Perfetto and compare **Frames** with **Prism CPU** and **Prism GPU**.
See the [Prism profiling guide](../../../tools/std/prism/profile/README.md#read-the-timeline).

- Test the owning `std` module. Test an importer only when changing public behavior, ABI,
  exported representation, shared runtime state, or a path the owning module cannot activate.
  Do not walk every importer mechanically.
- After changing a public function of `core`, `net`, `truetype`, `audio`, `video`, `screen` or `pixel`, or what it
  calls, run `python tools/tool.py clauses <module>` before a push: it takes a few seconds, and finds an effect that
  the signature does not say. A strict source believes these clauses. Correct the signature, and do not add an
  exception for a finding that is true.
- In an application, run the test file that owns the behavior. Add `build` for module setup,
  packaging, resources, or link changes. Add `smoke` for startup, main-loop, or
  packaged-runtime changes. A local model or widget edit does not require all three.
- Select application journeys by `--test-tag integration.application.journey`, optionally narrowed
  by their `cases/journeys/<plan>.swg` file. Select desktop input journeys with
  `--test-tag integration.desktop.input` and their `cases/desktop/<plan>.swg` file. These are ordinary `#test` functions running
  the native application lifecycle, separate from the workspace's bounded startup `smoke` command. Name and
  select the plan, not the control where the first action happens. On Windows, run native
  journeys on the normal interactive desktop through `python tools/tool.py apps test` or `python tools/tool.py std test`.
  Keep the real windows, compositor, and event loop in the test boundary. Keep functional,
  golden, external integration and stress tests in their respective `cases/<type>/` directories;
  keep application journeys in `cases/journeys/` and desktop input journeys in `cases/desktop/`. Filenames
  end in `.swg` without a type suffix. Tags select execution.
- Smoke only the changed example or script when its value is that the real program starts.
- Test one reference page with `--file-filter` when it is self-contained. Test the complete
  reference for syntax changes, shared reference infrastructure, or cross-page declarations.
- Use a full application or repository campaign only for a genuinely cross-cutting change or an
  explicitly requested periodic validity pass.

## Focus Test Files Without Dropping Implementation

Use `--test-file <substring>` for `std`, application, example, or reference modules. It
compiles the whole owning module and executes only `#test` functions whose source path matches.
Repeat it to select a union:

```text
python tools/tool.py std dm test gui --test-file htmlview.swg
python tools/tool.py std dm test gui --test-file htmlview.swg --test-file markdownview.swg
python tools/tool.py apps test swagscope --test-file cases/functional/viewers/video/video.swg
```

Use `--file-filter` only for standalone compiler-suite inputs or a self-contained reference page.
It removes non-matching source inputs, so it is unsafe for a module test that needs implementation
files outside the test file. Repeated filters intersect: every substring must occur in the input
path. Prefer a filename substring; a path substring must use the host's directory separators.
Check the reported input and test counts so an empty selection cannot serve as validation.

Prefer a named application test file over all GUI tests:

- HTML parser/layout/rendering: `gui`'s `htmlview.swg`, then Swag Scope's
  `viewer.html.swg` as the concrete file-viewer consumer; do not run the rest of GUI.
- Markdown parser/layout/rendering: `gui`'s `markdownview.swg`, then
  `viewer.markdown.swg` as the concrete viewer consumer.
- Video codecs/streaming: the matching `video` file (`avi.swg`, `y4m.swg`, or
  `streaming.swg`), then Swag Scope's `cases/functional/viewers/video/video.swg` as the concrete player.
- Dialog composition: `dialogs.charter.swg`, `dialogs.layout.swg`, and the exact dialog
  test such as `messagedlg.swg`; use `gui9` only for the required visual inspection.

These are examples of the rule, not a closed routing table. Follow the call path to the nearest
consumer that activates the changed behavior.

## Treat Goldens As Behavioral Evidence

- Size each fixture for the behavior it proves. Prefer compact functional images and scenes,
  keeping every asserted form visible, and the smallest complete, readable surface for a
  golden. Keep dedicated large-resolution, DPI, tiling and memory-budget tests where size is
  the contract. Do not shrink those boundaries, remove assertions, or loosen tolerances to
  improve a suite's timing. Use `HeadlessHost.renderSettled` for a final capture; retain repeated
  `render` calls when repaint or cache behavior is what the test proves.
- Any change to rendering, layout, typography, themes, icons, image decoding, or paint commands
  must run the exact test files that own affected text or PNG goldens.
- Every `#test` that records or compares a text or PNG golden must carry
  `#[Swag.TestTag("golden")]`. The tag, rather than the source filename or assertion helper, is
  what makes the test part of the complete golden campaign.
- Run `python tools/tool.py goldens test -bc release` whenever the change can reach more golden owners than can
  be bounded confidently from the call path. Shared rendering, layout, typography, theme, icon,
  decoding, compositing, or paint primitives require this complete golden-only pass. It selects
  every `golden`-tagged test, continues across failing modules, and reports all `.actual` files
  without promoting them.
- A PNG golden is a CPU reference. Record, compare and replace it using CPU pixels. Run golden tests through
  `python tools/tool.py coverage --configuration release --suite goldens`, narrowed with `--workspace`, `--module` and
  `--test-file`, or through `python tools/tool.py std`/`python tools/tool.py apps ... --test-tag golden`.
- What a GPU draws is checked by the renderer parity campaign, not by goldens: tests tagged
  `integration.renderer.opengl` draw one scene with both renderers and compare them through
  `Pixel.Testing.assertRenderersAgree`, whose tolerance follows local contrast so it holds on any
  graphics device. Run `python tools/tool.py coverage --configuration release --suite parity` when a renderer, a shader, a
  sampler or a paint primitive changes. A divergence is a defect: reduce it to a small parity
  scene, watch that scene fail, fix the renderer (the GPU is presumed right, so the CPU renderer
  is the one brought to it), keep the scene as the regression test, and record again the goldens
  the fix moves. Keep dedicated parity scenes strict by using odd picture sizes and positions off
  pixel centres where needed to avoid ties at a texel boundary.
- A golden mismatch fails its test through `Swag.check`, which lets the test go on: one run
  writes every `.actual` a change moved, and the run stays red until each is promoted or fixed.
- Inspect every produced `.actual.txt` or `.actual.png` before promotion. A changed pixel outside
  the intended part is a regression or a new finding, not noise.
- Cover each rendering branch that the change reaches. Across one visual test family, rotate Encre
  and Papier across sibling scenarios and capture each state once. Do not duplicate the same
  composition in both themes, including for contrast or palette selection: assert those roles
  directly. Give theme-switching behavior its own distinct scenario instead of a duplicate pair.
  Pick the palette arbitrarily once per golden test, keep it fixed across runs, and cover the
  other palette in different tests. Never loop over palettes inside the same golden test.
- A focused change with a bounded owner may stop at its exact golden files. Do not replace the
  complete golden-only pass with representative samples when a shared primitive or uncertain
  reach can affect additional snapshots.
- Promote reviewed outputs with `python tools/tool.py goldens`; never update a golden merely to make a
  test green.

## Escalate Only On Evidence

Escalate when a focused result reveals a broader contract, the diff changes shared declarations
or artifact layout, the reproducer depends on concurrency or configuration, or no narrower test
can observe the behavior. Do not escalate because a test is cheap, because the change is in the compiler, or
because a path map would have selected it.

After a late focused fix, rerun the failing boundary and any later evidence invalidated by that
fix. Keep earlier independent green evidence.

Stop when every changed behavior has a regression boundary, all selected configurations and
compiler executables are green, affected goldens were inspected, and the final diff adds no
unvalidated path. Report exactly what ran, with compiler executable, program configuration,
filters, and any intentionally unrun broader campaign.
