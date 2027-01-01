# Campaign Prompts

Ten long campaigns, one prompt each, ready to copy into a fresh session. A campaign is a target
reached over many rounds, not a single task: each prompt states the goal, the evidence to collect,
the loop to run, the rules to keep, and the condition under which it may end. Every prompt starts by
pointing at the common rules below, so it can be pasted alone. Numbers quoted in a prompt are
historical context unless the prompt says otherwise; measure again when a campaign needs them.

Each campaign has a name. To start one, ask for it by that name, as in "run the `release` prompt" or "lance le prompt
watch"; its number works too.

| Name | Campaign | Target |
| --- | --- | --- |
| `watch` | [1. Continuous watch of master](#1-continuous-watch-of-master-watch) | Judge each change as it lands on master, and get its regressions fixed |
| `performance` | [2. Generated-code performance](#2-generated-code-performance-performance) | Lead every benchmark program, and lower the run time that safety adds in `release-safe` |
| `safety` | [3. Strict safety across all Swag code](#3-strict-safety-across-all-swag-code-safety) | Migrate all Swag code to strict safety, improve the compiler as needed, and make strict the default |
| `compile-speed` | [4. Compilation speed](#4-compilation-speed-compile-speed) | The fastest thing that does this work |
| `compile-memory` | [5. Compiler memory](#5-compiler-memory-compile-memory) | A fraction of the resident set, at the same speed |
| `compiler-health` | [6. Compiler code health](#6-compiler-code-health-compiler-health) | Apply risk-free mechanical cleanup to swc itself |
| `swag-health` | [7. Swag code health](#7-swag-code-health-swag-health) | Review runtime and app-used standard modules, including APIs |
| `exe-size` | [8. Executable size](#8-executable-size-exe-size) | Reduce Release executable size across Linux and Windows without losing speed or safety |
| `release` | [9. Official release](#9-official-release-release) | Validate a frozen snapshot of master and publish it as the next official release |
| `safety-inference` | [10. Safety without annotations](#10-safety-without-annotations-safety-inference) | Rust-class guarantees with nothing for the user to write |

Assign an idea by its intended result. A faster compiler belongs to 4; a mechanically equivalent
cleanup of swc belongs to 6, even in the same file. Campaigns 4 and 5 constrain each other: speed
must not cost memory and memory must not cost speed, so measure both before claiming a
quantitative win. Campaign 7 covers `runtime/` and the standard modules used by shipped
applications, in substance and presentation alike; a formatter pass alone completes neither.

The compiler of every campaign is `swc`, written in Swag: its module is `std/modules/compiler` and its
program is `tools/compiler/swc`. `python tools/tool.py swc` builds it with its predecessor, in release and in
devmode, and the other commands of `tools/tool.py` use it. Open work of the compiler is in
[std.compiler.md](std.compiler.md).

## Common rules

These rules apply to every campaign. A prompt that departs from one says so explicitly.

- Work in the main checkout on `master`, as AGENTS.md requires, with its checkout-local compiler.
  Preserve unrelated uncommitted work. Prefix every campaign commit with `[prompt N]`. Campaigns 1
  and 9 depart from this: the first works in a clone of its own, the second on a frozen branch
  shared by a Windows session and a Linux one.
- Sessions talk to each other: follow "Talking To The Other Sessions" of AGENTS.md from the start of the
  campaign to its end, with a name that says the campaign, such as `claude-release`. Read the messages
  between two steps and before every push. What no running session can take goes to the backlog of the
  domain, committed and pushed; read the backlog regularly for what was left for you.
- Start from existing evidence and make the first useful edit promptly. Do not open with a full
  baseline build, whole test sequence, tree-wide sweep, or complete benchmark; run a command first
  only when it reproduces a specific failure or answers the next implementation question.
- Work in coherent batches. Do not rebuild or retest after each edit or failed hypothesis; rebuild
  early only when the next edit depends on current compiler output, generated code, a crash, or a
  diagnostic. When the batch is complete, inspect the diff, build only the programs whose inputs
  changed, and run the smallest focused check that can catch its regression, following
  validate-swag-changes. Reverted trials need no validation. Commit each retained batch with its
  tests and documentation.
- Rotate an unrelated focused check every few retained batches. Run broad suites,
  cross-configuration checks, and full measurements about every five retained batches, after a
  change whose risk calls for them, and before a final claim that depends on them. Keep evidence
  tied to the revision actually tested.
- Fix every concrete defect, failing test, regression, broken consumer, or incorrect contract the
  campaign finds, whoever introduced it: reduce it, repair the root cause, add focused regression
  coverage, and commit the repair as its own batch. Do not label it pre-existing or out of scope,
  and do not park it in the backlog or the report. A prompt's restrictions on planned work never
  prevent such a repair. A failed idea with no defect is simply reverted. A genuine external
  blocker is described precisely and does not complete the campaign.
- Keep the build number of `std/modules/compiler/src/version.swg` unchanged: only
  `python tools/tool.py swc published` increments it, once a release is public. Clear the kept code of the scripts with
  `swc clean --cache` when an older binary's artifacts would make validation unsafe. Keep logs, probes, and campaign state
  outside the checkout.
- The backlog records unresolved work. Add an entry only for a
  new, concrete, actionable issue not already recorded; update one only when new evidence changes
  its next action; delete it as soon as its outcome is complete, disproved, or unwanted. Follow
  [backlog numbering](README.md#entry-format) when appending entries. Record results in the
  campaign report and Git history.

---

## 1. Continuous watch of master (`watch`)

```
Read and follow the common rules in backlog/repo.prompts.md.
Goal: watch everything that lands on origin/master, find the regressions it brings while it is
fresh, and get them fixed. This is the continuous integration of the repository. Running this
prompt authorizes pushing fixes to origin/master. It never publishes a release, which is
Prompt 9, and it has no end: it stops when the owner stops it.

Its own checkout

   Sessions work in the main checkout while this one runs. Work in a dedicated clone of the
   repository outside it, on master, with its own compiler, outputs and caches, and on Linux in
   a WSL clone of its own, selected with SWC_WSL_SOURCE. Never switch, build or write in the
   checkout of another session. Keep the state of the watch outside every checkout: the last
   commit judged, the checks run on it with their results, and the failures still open.

Watch loop

   1. Wait for origin/master to move past the last commit judged. Wait with a background
      watcher that asks the remote every few minutes and wakes the session on a change. Do not
      keep the session busy while nothing happens.
   2. Fast-forward to the new head. Judge all the commits that arrived as one batch: never fall
      behind by testing each of them in turn.
   3. Choose the checks from what the batch changed, as validate-swag-changes states, and run
      them on the hosts and program configurations that the change can reach. Use the commands of
      the shared build and test pass of Prompt 9. When a batch changes the compiler, the runtime
      or core, or says nothing about its reach, run the broad pass.
   4. Between two batches, when master is quiet, run what the recent batches did not: the other
      configuration, the other host, the goldens, the smoke tests and the integrations, so that
      everything is covered at least once a day of activity. Native integrations take the mouse
      and the keyboard: on Windows, run them only while the owner leaves the desktop free; on
      Linux, run them on the private display.
   5. Record what was judged, then wait again.

A failure

   - Confirm it: run the failing check alone, again. A result that changes from one run to the
     next is a defect of its test or of its subject, and is handled like one.
   - Find the commit that brought it. Fetch again: master may already have fixed it.
   - When the session that wrote that commit is still running and can be reached, send it the
     commit, the command, the host, the configuration and the output, and let it fix. Do not
     change the same files meanwhile. Look again after its next push.
   - Otherwise, or when no fix follows in reasonable time, fix it: the root cause, with focused
     regression coverage, as its own commit with the [prompt 1] prefix. Never weaken, skip or
     delete a check to make it pass; when a check is wrong, say why in the commit.
   - Fetch before pushing. Merge origin/master when it has moved, run the focused check again,
     and push.
   - A failure that cannot be fixed now goes to the backlog of its domain, with the commit that
     brought it and the command that shows it, and is pushed, so that other sessions read it.

Progress report

   After each batch, state the range of commits judged, the checks run, what failed, who was
   told, what was fixed and pushed, and what is not covered yet.
```

---

## 2. Generated-code performance (`performance`)

```
Read and follow the common rules in backlog/repo.prompts.md.
Read AGENTS.md, its applicable skills, docs/design/compiler/README.md, and the open work in
backlog/std.compiler.md, starting with std.compiler.012 and std.compiler.050. Read
bench/codegen-benchmark/README.md. Running this prompt authorizes pushing each validated batch to
origin/master, without asking again. It never publishes a release, which is Prompt 9.

Make the programs that swc generates faster, with two tracks that run at the same time, each held
by its own agent:

  - speed: the quality and the run time of the generated code in release, until Swag is ahead on
    100% of the programs of the benchmark;
  - safety cost: the run time of the same programs in release-safe, and so the time that runtime
    safety adds to release.

Choose work by its impact on real callers and by how widely the mechanism applies.

TWO TRACKS, TWO AGENTS

The session that runs this prompt coordinates. It starts one agent per track at once, gives each
one this prompt and the name of its track, keeps both at work, and starts again an agent that
stops before the campaign ends. Neither track waits for the other, and neither is a step to do
after the other. A harness without agents runs one session per track.

  - Departing from the common rules, each agent works on master in a clone of its own, made from
    the main checkout and outside it, with its own compiler, outputs and caches. It never builds
    or writes in the checkout of the other.
  - The coordinator brings each validated batch into master of the main checkout as soon as it
    arrives, and pushes it to origin/master at once, before taking the next one. Batches are never
    held back for the end of the campaign. Fetch before pushing; when origin/master has moved,
    merge it, run the focused check of the batch again, then push. Each agent merges that master
    before its next batch. After a merge of both tracks, verify again the outputs of the programs
    that both can reach.
  - Each agent has its own session name, such as claude-performance-speed and
    claude-performance-safety, and states the compiler files that it is about to change. When the
    same pass serves both tracks, one agent owns it at a time.
  - On a shared host, no timing overlaps a build, a test or a timing of the other agent: take a
    lock that both see, outside the checkouts, around each measurement.

TARGET OF THE SPEED TRACK

The programs are all those of bench/codegen-benchmark, kernels and programs alike, including any
added later. Swag is ahead on a program when its release build takes less time than the fastest
reference build of that program that the benchmark runs, on the same host, and repeated
measurements distinguish the difference from parity. A tie is not a lead. Report every program
where Swag is not ahead, with its ratio to the fastest reference, and start the next round from
that list. No change to a benchmark program, to its input, or to the flags of a reference, and no
eligibility fitted to one program, counts toward the target.

TARGET OF THE SAFETY COST TRACK

For each program, record the time in release, the time in release-safe and their ratio. Start
from the largest ratios and from the checks that execute most in real consumers. Lower the
release-safe time: prove a check once in place of at each turn, remove one that the program
already decides, make the remaining ones cheaper, and let loops that carry checks keep the
optimizations of release, such as vectors, unrolling and inlining.

A check is removed only when a proof shows that it cannot fail. Every fault that release-safe
reports today is still reported, before the effect that it protects. Each batch that removes or
moves a check comes with tests of both halves: a case that must still trap and a case whose check
may go. Never lower the cost by turning a guard off, by adding an attribute or #wrap to the
measured source, or by changing what release-safe means. A faster release must not be read as a
lower safety cost: state both times with the ratio.

CHOOSE THE NEXT GAP

Start with a hot path in an existing application, standard module, runtime service or real
consumer. Use a current profile, an existing reproducible input or concrete missed code shape
to pick one cost and one hypothesis. Look at the whole executed path, including work done by
its callees. Prefer comparisons with existing implementations when they perform the same
operation under comparable contracts.

When a direct comparison is hard to isolate, write a small equivalent example in Swag and the
comparison language in an external scratch directory. Generate its inputs for this investigation.
Start with ordinary idiomatic source to see what automatic optimization can do. Keep the real
caller in the validation when a reduced example omits important data flow or register pressure.
Use independent inputs and another caller or code shape where the rule should apply. Try a
counterexample where it must not apply. Keep only durable regression tests for the language or
backend behavior in the compiler suites.

Both tracks follow this section and the next ones. Rotate through integer and floating-point
loops, irregular branches, SIMD, memory access, aggregate values, allocation, native and foreign
calls, and cross-module optimization. Cover real lengths, data distributions, unaligned inputs,
short tails and different alias relationships when these conditions change the executed path.
Preserve the program's observable behavior.

COMPARE PRODUCTION COMPILERS

Use current available production compilers for the operation and target. Compare GCC and
Clang/LLVM on Linux and MSVC and clang-cl on Windows where relevant. Include Rust, Zig, Go,
Swift or a managed runtime when its shipped code is a useful peer. Record exact versions,
flags, ABI, ISA, integer and floating-point policy, safety, allocation, reclamation and worker
count. Compare under matching contracts first. Report separately any tuned library, explicit
SIMD, different runtime or best shipping configuration that changes those contracts.
Describe missing tools or platforms precisely.

Verify the same outputs or checksums before comparing execution. Look at the final native
disassembly, and at the IR of swc before and after its optimizer to explain the Swag lowering. Identify the actual inlined or
out-of-line region, trip counts, dependencies, loads, stores, spills, calls and branches.
Weight the changed path by its executions. Check matching and mismatching inputs and shared
paths reached by the change. Instruction counts and assembly similarity alone do not establish
a speedup. A different algorithm, allocator or runtime can explain a product gap without
pointing to a backend rewrite.

WORK IN FOCUSED ROUNDS

  1. State the observed cost, the relevant compiler reference, the general property that
     could remove the cost, and the observable behavior that the property preserves.
  2. Preserve the baseline swc outside the checkout, and the revision of its sources. Capture
     the baseline code of the target and the reachable hot paths relevant to the mechanism.
     Keep sources, options and inputs identical across Swag revisions. Force regeneration
     and isolate caches and output directories. Keep build and toolchain identities.
  3. Edit the responsible lowering, analysis, allocation, instruction selection, encoding
     or layout mechanism. Keep the proof general. Benchmark names, source locations and
     constants fitted to one sample cannot decide eligibility. Explain the analysis cost.
  4. Rebuild once for the coherent batch. Run the smallest focused correctness checks and
     verify output for the compared inputs. Inspect changed final code in the target,
     independent caller and counterexample, including reachable shared runtime paths,
     changes with equal counts and functions added or removed by inlining.
  5. Retain a batch only when it removes executed work or shortens a dependency on the hot
     path without a reproducible regression. Include an explicit trip-count weighting for
     any instruction, throughput, register or memory trade. Commit it with a `[prompt 2]`
     prefix and the evidence in the commit body.
     Continue with another credible gap if the current mechanism does not help.

EVERY OPTIMIZATION SERVES EVERY PROGRAM

An optimization that only reaches benchmark programs is forbidden, whatever its gain and however
correct its proof. Before committing an optimization, build with the compiler of before and with
the new one, in release and in release-safe, swc itself, the applications and the examples, and
compare the code. When none of these programs changes, drop the optimization. A counter in the
new pass, printed by a throwaway build of the compiler, names the functions that it changed.
Then write the same computation again as another ordinary program: other names, types, sizes and
order of the operands, local data in place of global data. The optimization must reach it too.

A pass that lists the exact instructions, counts or blocks of one loop, or that writes another
algorithm in place of the one that it recognizes, fails this rule. Find the smaller property that
the loop shares with other code, or leave the gap and report it. The commit body names the real
functions that changed. "Only one benchmark binary changes" is the reason to drop a batch, not
evidence of its safety. The same rule removes an optimization that is already in the compiler.

MEASURE AT USEFUL BOUNDARIES

Static evidence and correctness can justify landing a batch on a busy machine. Label that
result as unconfirmed until a runtime comparison resolves it. When useful, compare preserved
executables on the same host, using the same inputs and measurement boundary. Warm both
versions, pin comparable cores when possible, alternate the order, include unchanged-binary
controls and retain every sample with the host and toolchain details. Avoid overlapping
the timing with this session's builds and tests. Repeat a clear slowdown in an independent
block. Revise or revert a reproducible regression, including layout regressions established
from the emitted bytes and actual hot path.

At a session milestone repeat the selected real consumers and focused cases on the combined
revision when comparable timing is available. Reproduce commands and input generation in the
session report with the tested revisions, output checks, hashes, static work and sample
dispersion. Keep a case set fixed across any before/after comparison and report per-case
ratios before any aggregate. Record exactly which measurements remain pending.

GLOBAL RESULT

The coordinator states the global result regularly: after each push, and at least once an hour
while the agents work. It gives:

  - the programs where Swag is ahead, out of the total, and each program where it is not, with
    its ratio to the fastest reference;
  - the time of release-safe over release, as the geometric mean, the median and the worst
    programs;
  - what changed since the previous report, the batches pushed, and the revision and date of the
    complete measurement that the figures come from. Say which gains that measurement does not
    include yet.

UPDATE THE BENCHMARK RESULTS

The published results come only from a complete measurement: every program, in release, in
release-safe and with every reference, on one revision of origin/master and one host, in one
run. Never replace some rows with a later measurement or mix revisions. If
bench/codegen-benchmark/run.py cannot time release-safe in that run, teach it first.

Make a complete measurement about every five retained batches, after a gain or a loss that
changes the global result, and at the end. Each one updates reports/results.md and
reports/swag-75.html of bench/codegen-benchmark, and
reference/modules/web/src/performance.md, with the revision, host, compiler versions, CPU pinning
and run count. Commit them as their own batch and push them. Neither agent builds or times
anything else while it runs.

WHEN THE CAMPAIGN ENDS

The campaign ends when a complete measurement on the combined revision of both tracks shows
Swag ahead on 100% of the programs, and its results are published and pushed. Until then,
both tracks keep working: a round without a gain, a hard program or a small remaining gap is not
a reason to stop. The safety cost track then finishes its batch and records what release-safe
still adds, program by program. Only a cutoff that the owner asked for, or an external blocker
described precisely, stops the campaign earlier, and neither completes it.

Leave the best validated revision pushed and identify pending work. The backlog holds only
open, actionable decisions. Keep completed investigations in Git history and the session report,
which gives for each track what was gained and what remains.
```

---

## 3. Strict safety across all Swag code (`safety`)

```
Read and follow the common rules in backlog/repo.prompts.md and AGENTS.md. Read the applicable
skills, docs/design/safety/README.md, docs/design/safety/migration.md, backlog/design.safety.md,
backlog/std.compiler.md and the strict safety reference. Use their existing open entries and gates.

GOAL

Migrate all Swag code in the repository to strict safety, including runtime, the compiler and its
program, every standard and application module, examples, reference code, scripts, setup files,
and tests. Cover target-specific and configuration-specific sources as well as shipped code.
Improve the compiler and the language when valid code cannot be checked or when a safety rule is
incomplete. Finish by making strict safety the compiler default for new and existing code; do not
stop at converting a selection of bin modules or at adding file markers.

THE WORK

  1. Start from the existing migration backlog and a concrete unresolved case. Use the audit and
     the commands in tools/README.md to establish the remaining active sources and trust boundaries
     for Linux and Windows, both default and --include-tests. Audit counts are syntax inventories,
     not proof that a body was checked. Identify other workspaces, scripts and conditional sources
     that the audit does not cover and validate them at their actual build or test boundary.
  2. Migrate coherent batches in dependency order, preserving behavior. Check the actual bodies
     under strict safety, including test bodies and target-specific paths. Do not equate an attribute
     count, a successful production build, or a call to an unchecked body with full coverage.
     Compiler tests deliberately exercising non-strict behavior or expected diagnostics remain
     explicit test fixtures and must be accounted for separately, not silently counted as migrated.
  3. Classify each diagnostic: fix a real program defect at its source; fix the compiler for a valid
     program it wrongly rejects; fix a missing or unsound rule in the checker. Reduce compiler cases
     into focused accepting and rejecting tests, including cross-module contracts where relevant.
     Do not weaken safety checks, hide failures, or add trust merely to make a source compile.
  4. Review every trusted boundary and its reason, including foreign code and trusted contracts;
     keep it narrow and verify what strict callers may rely on. Do not claim checked safety for code
     whose body is trusted or unavailable. Preserve existing behavior and tests, and measure costs
     against the safety design's limits when a change can affect them.
  5. Once the checker and migration gates are met, implement and test strict as the default in the
     compiler. Resolve the compatibility policy in design.safety.002 explicitly; do not silently
     leave existing sources outside the default. Update the audit, reference, tooling and migration
     instructions to describe and verify the actual default. Preserve tests of intentional opt-out
     or legacy behavior if the chosen policy permits it.

Work in validated batches and keep the relevant backlog entries current. Coordinate affected files
and compiler work with the other sessions. Run focused checks for each batch, and expand to the
full applicable target, configuration, workspace and test coverage before claiming completion.
The campaign is not complete while sources, checker holes, unreviewed trust, target checks or the
default transition remain outstanding. Report exact remaining coverage and blockers; do not call a
migration complete based on marker counts alone.
```

---

## 4. Compilation speed (`compile-speed`)

```
Read and follow the common rules in backlog/repo.prompts.md.

This is a code-iteration campaign for statically proven compiler savings. Its measurement rule
overrides the common rules' measurement milestones for planned speed work: do not run
an initial baseline, A/B timings, a profiler, or a broad workload check at milestones or before
committing. Collect elapsed-time, CPU and peak-memory measurements in a separate focused
investigation when they are needed. If a change needs timing to establish that it saves work, discard it and
try a change whose saving can be proved from the code.

You are running a compiler-speed campaign on swc. Read AGENTS.md and the skills it points to first.
Search `backlog/std.compiler.md` for unresolved entries, such as 013, 024, 025, 029 and 030,
about compilation time or compiler work. Confirm each lead against current code, and check Git
history and any available prior reports before repeating an experiment. Start editing compiler
code after this review.

CORRECTNESS REFERENCE

Validate planned speed work with the devmode swc, whose guards show an invalid access that the
release one hides. Use a recent green run as the correctness reference. swc builds itself, so
three generations must also be identical, with one thread and with several.

GOAL

Make the compiler implementation itself faster. The result must perform the same compilation work
in less wall time and process CPU: faster lexing and parsing, faster semantic analysis, less
contention, fewer locks, better scaling with the compiler worker count, cheaper lowering and JIT
preparation, faster backend optimization, register allocation and encoding, fewer redundant walks
and lookups, or cheaper allocation and data structures on those paths.

This campaign is not an incremental-build, cache, manifest, artifact-reuse, relink, module-format,
documentation or formatting campaign. Do not claim a win by skipping compiler work, reusing a
previous invocation's result, changing invalidation, avoiding linking, or moving time outside the
measured command. The same source inputs must go through the same required compiler phases and
produce equivalent output. A cache or pipeline change belongs to another campaign even if it
improves one of the edit-loop numbers below.

Targets, with the release swc and six workers:

  - Full `std/core` build: under 1.0 s.
  - Hello world, source to linked executable: under 50 ms.

swc compiles a program from its sources each time, so a build after the edit of one file is a full
build. Measure the present values once, separately, before any claim. A quantitative comparison needs
matched revisions and inputs. Keep the generated program's runtime comparisons in prompt 2.

STRUCTURAL EVIDENCE

Use existing profiles to choose a path, then establish each saving from code: fewer traversals,
calls, allocations, lookups, or synchronization steps for equivalent inputs and output. Do not add
profiling-only branches to the compiler. Investigate uncertain timing, scaling, CPU and peak-memory
tradeoffs separately on the affected consumer when needed.

THE LOOP — PRIORITIZE CODE ITERATIONS

  1. Use a recent profile to select one costly internal stage. Give one concrete hypothesis and a
     predicted effect; spend minutes, not hours, on investigation before the first edit.
  2. Group related edits into a coherent code batch. Inspect the final diff for equivalent output
     and a clear reduction in compiler work, then rebuild swc once for the batch. Rebuild
     earlier only when compiler output determines the next edit. Discard an uncertain tradeoff
     rather than timing it in this campaign.
  3. Retain a structurally proven saving after its focused correctness check. Record the operation
     removed without assigning a percentage or claiming a measured speedup. At a milestone,
     review accumulated changes for hidden CPU, memory, and generated-code tradeoffs; send any
     change that needs measurement to its owning campaign.
  4. Before retaining a speed batch, use a focused check with the devmode swc that exercises it.
     Broader checks follow the common milestone and risk rules.
  5. Keep failed experiments out of retained batches; summarize their reason briefly so the same
     dead end is not retried.

Aim for several distinct code hypotheses per work session. If most elapsed time is going to tests,
report writing or log collection, stop the optional work and return to code.

OPTIMIZE THE COMPILER, IN THIS ORDER OF EVIDENCE

Choose the next item from existing profiles and structural evidence, not from this list's order:

  1. Lexer and parser: byte/token scanning, source traversal, token storage, hashing, allocation,
     repeated decoding and syntax-tree construction.
  2. Semantic analysis: symbol and type lookup, overload/generic work, substitute chains, repeated
     AST walks, compile-time dependency discovery and JIT preparation.
  3. Scheduling and synchronization: the stages that still run on one thread, job granularity,
     barriers, contention, false sharing and serial critical paths. Preserve deterministic compiler behavior;
     investigate changes that depend on scaling measurements separately.
  4. Lowering and backend: construction and verification of the IR, convergence of the optimizer
     passes, repeated analyses, optimizer data structures, register allocation, instruction
     selection, encoding and object construction.
  5. Allocation and locality inside those phases: reuse capacity, shrink hot records, release
     phase-local storage and replace pointer-heavy structures when existing evidence attributes
     the cost. Investigate uncertain memory/CPU trades separately.

Optimize algorithms and implementation, not generated program quality. If a backend change alters
emitted code, prove the code is equivalent and use static generated-code inspection; defer any
uncertain quality tradeoff to campaign 2.

DO NOT STOP AT THE FIRST FAILURE

Many valid improvements will land below the noise floor. Retain
a correctness-certified change when its mechanical proof shows less compiler work. Accumulate
these small savings and measure aggregate timing separately. Label an unmeasured
saving as structural, without a percentage claim. Revert speculative rewrites and unjustified
complexity quickly, then try the next idea.

The campaign can claim its structural work complete when no concrete statically provable compiler
saving remains. Report speed targets and guardrails as unverified until comparable measurements
are available. One difficult optimization avenue does not end this one.

RULES

  - Never trade correctness for speed.
  - Preserve generated-code quality by static inspection; leave uncertain tradeoffs to campaign 2.
  - Preserve memory behavior where code inspection can prove it. Investigate uncertain tradeoffs
    on the affected consumer separately.
  - Do not make quantitative speed or memory claims from structural evidence alone.

REPORT

After each retained batch, give the changed code and its structural effect in a short summary. At
a milestone, report retained batches and tests; quote historical targets only as context. Report
rejected ideas in a sentence each. Do not commit raw logs or long chronological notes.
```

---

## 5. Compiler memory (`compile-memory`)

```
Read and follow the common rules in backlog/repo.prompts.md.

You are running a memory campaign on swc. Read AGENTS.md and the skills it points to first, then
docs/design/compiler/README.md and backlog/std.compiler.md.

Use the last accepted memory and compile-time measurements as context. Start with the highest
attributed memory cost and edit before launching a broad test or measurement run. When a retained
batch needs a quantitative comparison, measure its affected workload against a fresh baseline in
the same session, recording peak working set and wall time together.

GOAL

Make swc need a fraction of what it needs today, at the same speed. Memory is what bounds how many
modules can compile at once, and it is what makes the difference between a language you can run as
a script and one you cannot.

Measure the peak of a `core` build in devmode with six workers, and of a hello build, before choosing a
reduction. Compare production compilers on equivalent real or temporary
sources when the artifact, toolchain state and work performed support the comparison.

Targets:

  - core build under 250 MB in devmode.
  - Hello world under 50 MB.
  - Use at most the peak memory of a comparable production compiler on matched source builds.
  - Compile time unchanged, measured, not assumed.

MAKE THE NUMBER ATTRIBUTABLE WHEN CHOOSING A LEVER

Start with a census of the owners of the memory at the peak. Compare requested
bytes, committed bytes and peak working set as distinct measurements. Use an external heap
profile on one affected workload when existing owner data cannot identify the next lever.

TWO SUSPECTS WORTH CHECKING EARLY

Neither is confirmed on swc:

  - Little is released between stages. Once the IR exists, the trees, the tokens and the semantic records
    may still be resident for the whole program.
  - The IR and the machine code of each function may be retained until the file is written, rather than
    freed as each function finishes.

Inspect the relevant ownership and lifetime code before changing either. Use focused accounting
when source inspection cannot establish which one matters.

THE LOOP

  1. Choose an attributable block from existing evidence; use one focused profile only if needed
     to distinguish candidate blocks. Name why it remains alive at peak.
  2. Group related lifetime or representation edits into one coherent batch. Free the block
     earlier, store it smaller, or do not build it at all - in that order of preference.
     "Do not build it" is usually the real answer and usually the one that gets skipped.
  3. Build once when the batch is ready, then run its smallest focused correctness check. Fix any
     failure before retaining it; do not run the full compiler sequence for each small edit.
  4. Measure peak AND wall time on the affected workload when the batch's benefit or speed cost
     cannot be established from source. Compare with a baseline from the same measurement session.
     A memory win that costs speed is not a win here.
  5. At a measurement milestone, compare the devmode and release swc on the affected workloads as needed
     for a quantitative campaign claim; record peak memory and wall time together.

DO NOT STOP AT THE FIRST FAILURE

Freeing something early will crash the compiler the first time, because something downstream still
reads it. That is the expected outcome, not a reason to abandon the lever: it identifies the real
lifetime of the data, which is the information you were after. Find the reader, decide whether it
should be reading that at that point, and either move the free or restructure the reader.

Expect to be wrong about which subsystem dominates. The accounting exists precisely because
everyone's intuition here has been wrong before.

The campaign ends when the four targets are met with compile time unchanged. It does not end
because one attempt to free the AST early crashed, or because one subsystem turned out to be
smaller than expected.

RULES

  - Peak working set is the number, not allocations or bytes requested.
  - Compile time is a hard constraint. Measure it alongside memory when judging a retained memory
    gain, using order-alternated medians for quantitative claims rather than timing every edit.
  - Check the allocators that the compiler uses, those of `runtime` and of Core. Track address
    reservations, committed pages and working set separately, including pages that have been decommitted.
  - Coordinate with campaign 4 on parallel stages: each one can multiply the peak by the number of its
    threads. Evaluate its structural changes together with this campaign's at
    the next measurement milestone.

REPORT

Peak memory per workload as a table, current versus target, next to wall time for the same
workload - always both, so a trade is visible the moment it happens.
```

---

## 6. Compiler code health (`compiler-health`)

```
Read and follow the common rules in backlog/repo.prompts.md.

You are running a mechanical code-health campaign on the swc compiler itself. Read AGENTS.md and
the skills it points to first, especially modify-swag-codebase, write-idiomatic-swag-code,
design-swag-bin-modules and validate-swag-changes, then docs/design/compiler/README.md. This is an
implementation campaign, not an audit, but its safety boundary is absolute: make only changes whose
semantic equivalence can be established directly from the source. If a proposed improvement needs
design judgment, changes a contract, or carries any plausible regression risk, leave it unchanged
and report it as an unattempted design idea. A concrete defect discovered while inspecting or
validating the source still follows the common repair rule.

SCOPE

Restrict edits to std/modules/compiler, its tests and helpers, and tools/compiler/swc. Exclude
language behavior, the public API of the module, diagnostic wording, command-line behavior, serialized
formats, ABI, runtime contracts and cache formats.

Remove references from the compiler to specific content of the repository, such as an example, a reference
page, an application or a standard module that happens to exercise it. The compiler must not know which
sample exercises it. Keep the paths that a contract needs, such as those of the runtime and of the standard
library, and the ones of test fixtures. Replace a special case with the existing general contract only when
source inspection proves equivalent behavior.

Keep each layer to its own work, as docs/design/compiler/README.md states: another program can take only the
parser, or the interpreter. Remove references to x64 outside src/backend/x64 and its direct integration, and
a use of the driver by a layer below it, where an existing interface makes that mechanically equivalent. Do
not disguise x64 work behind a new generic name or change the supported target contract.

Campaign 4 owns changes intended to reduce compile time, CPU work, contention, or memory traffic
on compilation paths, with measurements and performance guardrails. This campaign owns source
quality and dependency boundaries, with a source-based equivalence argument. Do not claim a prompt
6 gain from faster compilation, and do not move a performance hypothesis into this campaign to
avoid measuring it. If a cleanup exposes a separate speed opportunity, leave that opportunity for
campaign 4.

The campaign covers these mechanical improvements:

  - Dependencies: remove unused imports and `using`; keep private what only one file or one layer needs;
    break needless cycles between files; separate stable enums, keys and lightweight records from the
    services that use them; split a file that holds unrelated responsibilities.
  - Code reduction: the campaign's first priority, ahead of diff size. Remove exact duplication,
    near-identical copies that differ only in spelling, a local binding, an assertion or a diagnostic
    id, redundant wrappers, repeated declarations, unreachable duplication after an unconditional
    exit, and equivalent boilerplate. A file-local helper written a second time in another file is
    already the defect: collapse the whole family the moment a twin turns up. Finding the shared
    version a home is part of the work, not a reason to stop: put it on the type it interrogates, in the
    namespace that owns the area, in Core when it is general, or in a new cohesive file, whichever reads
    best. When the copies are not textually identical, unify them on the strictest behavior any copy has:
    an assertion present in one and absent from another is kept. That is a deliberate behavioral
    change, so validate it and say so in the report; if the assertion then fires, it has found a
    real defect and you fix it in a separate focused repair batch.
  - Simplification: simplify control flow, expressions, local initialization, and helper structure
    only when evaluation order, conversions, overflow behavior, lifetime, ownership, allocation,
    synchronization, and generated code remain unchanged.
  - Naming: perform complete, mechanical renames of private or internal identifiers when the new
    name is materially clearer. Do not rename public symbols, externally visible strings, files
    consumed by tools, reflection targets, configuration keys, or compatibility surfaces.
  - Comments: remove stale, duplicated, or narrating comments, above all those that explain the code by
    a history it no longer has; correct comments that no longer match the code; and add
    concise English comments for non-obvious invariants, ownership, lifetimes, concurrency assumptions,
    binary layout, or intentionally unusual low-level code. Never use comments to excuse unclear code
    that can be made clear mechanically.
  - Local consistency: align nearby code with established repository idioms, reuse an existing
    equivalent helper of the module or of Core, and remove obsolete workarounds whose cause no longer
    exists.

HARD SAFETY BOUNDARY

Preserve observable behavior exactly. In particular, do not change algorithms, public or internal
contracts, record layout, field order, interface dispatch, ownership, allocation count,
locking, atomics, error propagation, evaluation order, integer or
floating-point semantics, generated machine code intentionally selected by the implementation, or
hot-path work. A behavioral defect discovered during the campaign is handled as a separate focused
repair batch under the common rules, with its own regression test; it is not disguised as a
mechanical cleanup.

Introduce a shared helper or a method on the owning type when real call sites can share it. A
reduction must stay as direct to read and as fast to run as the original, but a qualified call site, a
call-site sweep, or one more file is an acceptable price for deleting a copy.

Do not apply unreviewed bulk edits, blanket formatting, speculative modernizations, global
search-and-replace without symbol verification, warning suppressions, or cosmetic churn. When
equivalence is not obvious in the diff, the edit is out of scope.

DISCOVERY

Build a short source-based inventory before editing. Look for cycles between files, a layer that uses
one above it, repeated code sequences, trivial wrappers, stale comments, unclear private names and
redundant branches. Compiler warnings may supply leads, but no tool diagnostic is authority and no
tool-specific report is the campaign's completion gate.

Prioritize changes with broad maintenance value. Prefer a small, mechanically provable diff, but
never drop a duplication because collapsing it touches many call sites: a qualification sweep is
mechanical and belongs in the campaign. Group the inventory into coherent batches such as one
family of helpers, one internal rename, or one duplication pattern. A duplication spanning two
subsystems is still collapsed, at the boundary they already share; only a genuine compatibility
decision is grounds to skip.

THE LOOP — PRIORITIZE CODE ITERATIONS

  1. Select one small source-quality issue from the inventory. Read its affected declarations,
     definitions, and callers. State the equivalence argument and the exact
     dependency, duplication, repository reference, or misplaced x64 dependency being removed. Spend
     minutes, not hours, investigating before the first edit.
  2. Make the smallest complete edit. Keep lightweight types by value. Search for all exact references and update them in the same batch.
  3. Inspect the completed batch's diff. Reject unrelated formatting, line-ending churn,
     reordered code, or an edit whose safety depends on an assumption not visible in the source.
  4. Choose the evidence for the changed surface: `python tools/tool.py swc` for code, whose program
     must have the same behavior, or a static diff check for comments.
     Use a focused test when moved or refactored behavior has a meaningful test seam. Broader
     checks follow the common milestone and risk rules.
  5. Retain only changes whose equivalence argument remains clear after review.

Aim for several distinct code hypotheses per work session. Keep batches small and reviewable and
return to code promptly after the next decision boundary. The campaign may be broad in aggregate,
but each transformation must remain locally obvious.

EVIDENCE

Run `python tools/tool.py swc check` when a mechanical batch crosses several layers or files that a
system selects. The files that swc writes for one unchanged program must stay identical. Do not run performance measurements for a purely
mechanical cleanup; if an edit needs benchmarking to establish equivalence, it is outside this
campaign's mechanical work.

THE CAMPAIGN MAY END ONLY WHEN

  - Every retained edit belongs to one of the categories above and is demonstrably
    behavior-preserving, except where a deliberate unification onto the strictest copy is reported
    as such.
  - No family of duplicated definitions is knowingly left standing. Each one is collapsed, or
    reported with the specific contract, layout, or behavioral difference that blocks it. A
    call-site sweep, a namespace qualification, or the need to choose a home are not such reasons.
  - Each new file has one cohesive purpose.
  - No incomplete rename, stale reference, generated file, line-ending-only change, or misplaced output remains.
  - The validation selected from the final diff is green after the last source edit.
  - Mechanical batches contain only the intended code-health changes; defect repairs are separate
    focused batches.

Do not claim completion for design ideas deliberately left outside the mechanical boundary. Those
are unattempted ideas, not encountered defects. Duplication is not one
of them: a surviving copy is a failure of this campaign unless a contract, a layout, or a
behavioral difference genuinely blocks it, and the report must name which.

REPORT

Report the starting and final commits, coherent cleanup batches, important
dependency reductions, comments added or removed, internal renames, code reductions, skipped
non-mechanical findings, files changed, and every validation command with its
result. Report structural dependency counts when useful, but no timing or memory measurements.
```

---

## 7. Swag code health (`swag-health`)

```
Read and follow the common rules in backlog/repo.prompts.md.

You are running the Swag code-health campaign for `runtime/` and the standard modules under
`std/modules/` that shipped applications use, directly or through module dependencies. Improve
both their substance and presentation, just as prompt 6 cleans up swc itself. Read AGENTS.md, then
the skills modify-swag-codebase, validate-swag-changes, write-idiomatic-swag-code and its
references/readability.md, design-swag-bin-modules, and write-swag-public-api-docs. Read
tools/README.md, backlog/README.md, and the relevant domain backlogs. Apply the application,
visual identity, theme, dialog, compiler message, and syntax-reflection skills whenever a batch
enters their scope. The common rules govern commits and defect repair for the entire campaign,
including presentation-only batches.

GOAL

Make the runtime and app-used standard modules the reference showcase for the Swag language, in
both substance and form. A reader should be able to copy its code and learn the best current
language idioms, clear design, safe resource handling, coherent APIs, and readable layout. This is
an implementation campaign: clean up, improve, refactor, simplify, and finish the code, its public
contracts, and the way it reads. An inventory of problems alone does not satisfy the goal.

Quality is judged by correctness, clarity, consistency, useful API completeness, visual reading
effort, and the code a caller actually writes. Shorter code is valuable when it expresses the
same intent more clearly; line count, uniform shapes, and use of the newest syntax are not goals
of their own. Keep already clear code unchanged; do not manufacture churn to demonstrate progress.

SCOPE: RUNTIME AND STANDARD MODULES USED BY APPS

The in-scope code is `runtime/`, its tests and helpers under `tests/native/runtime/`,
and the transitive dependency closure of the `std/modules/` modules imported by shipped
applications in `apps/`. Determine that closure from application module descriptors and
sources, then follow declared and conditional imports among standard modules. Record the resulting
module list in campaign state so the scope is reproducible. The current shipped-app closure is
`core`, `pixel`, `gui`, `audio`, `video`, `truetype`, `net`, `screen`, `win32`, and `linux`;
recompute it if application or module imports change. Include each in-scope module's project-owned
implementation, module descriptor, public API and module-owned tests and test helpers. Use
application sources only to discover dependencies and check real caller contracts;
do not review or change application implementation.

Applications, examples, standalone scripts and tools, language-reference pages, compiler suites
other than the runtime-owned tests above, and standard modules outside the application dependency
closure are out of scope. Do not add them to active coverage. Discover source and test directories
within each included module from the actual tree; do not assume a fixed layout. Preserve each test's
purpose, including intentionally awkward or invalid fixture code.

Keep a coverage table outside every checkout with one row per source file, its area and API
families, separate semantic and visual review status, findings, retained changes, validation,
and remaining work. For each review dimension use pending, reviewed unchanged, changed and
validated, or excluded with a precise reason. Every project-owned source must receive both
reviews; a pattern search or formatter pass alone is not review. Read complete functions and
related operations, then their neighbours and module entry points. Inspect public declarations
together with implementations, documentation, tests, and representative callers. Inspect every
member of a repeated family before marking that family complete.

Classify generated sources, vendored sources, binary assets, fixtures, and compilation artifacts
inside the selected modules explicitly. Review project-owned generation inputs in those modules
and regenerate derived output through its owning tool. Do not hand-edit generated output. Preserve
upstream code and fixtures whose unusual form is intentional. Justify exclusions individually and
keep them separate from reviewed counts.

RESUME A PREVIOUS PASS

Keep durable campaign state in a session directory outside every checkout, such as
$env:TEMP/swag-code-health-YYYYMMDD. Store coverage.json and validation-summary.json there, with
the current_commit, per-file review evidence, and exact validation commands and
results. Update both after every validated batch. On resumption, load the matching session state
before making a fresh inventory. Compare the
recorded revision and file contents with the current base; retain only evidence that still applies,
and return changed or uncertain files to pending in each affected review dimension.

If resuming an older swc-readability-* session, import its per-file visual evidence after checking
it against current sources. Its reviewed files still need semantic review, and its excluded
unittest files join the full inventory as pending; old formatter runs do not prove visual review.
Inspect any pending.patch against its recorded base before restoring it as unvalidated work.
If no prior state exists, record that this is a new pass. Keep campaign state and routine progress
out of the backlog, following the common rules.

PRIORITIZE BROAD VALUE, THEN REVIEW COMPLETE AREAS

Start from existing evidence and make a useful edit promptly, as the common rules require.
Build the inventory incrementally; do not delay implementation for a whole-tree opening sweep.
Inspect recurring reading obstacles and existing formatter rules when they offer broad value.
Consider a global formatter improvement only when syntax and layout can decide it, authored
intent is preserved, and the pattern recurs across many files. Measure candidate counts and
inspect representative positive and negative cases before changing a rule. Inspect every changed
file and confirm second-pass stability afterward. Keep focused formatter regression coverage,
including single-line-argument-column-limit when affected. A formatter cannot choose business
phases, invent useful names, extract helpers, or judge whether a purpose comment helps.

Prefer broad, low-noise improvements over scattered cosmetic edits. Start deep reviews at public
APIs and important internal paths in the selected standard modules and runtime. Let concrete
defects and high-value evidence adjust this order without dropping any in-scope area from coverage.

WHAT TO IMPROVE - SUBSTANCE

  - Idiomatic Swag: apply the current language reference and write-idiomatic-swag-code to value
    returns, inference, ownership and moves, borrowing, cleanup, error propagation, interfaces,
    iteration, collections, pattern matching, and compile-time facilities where they improve the
    code. Replace stale idioms and unnecessary low-level work with existing language or library
    facilities. Do not imitate another language or introduce clever syntax without reader value.
  - Simplification: remove dead code, redundant state, needless temporaries and wrappers, repeated
    conversions, unnecessary nesting, and duplicate implementations. Collapse real duplication at
    its owning abstraction; keep algorithms and invariants visible. Prefer a cohesive helper or
    type over copy-paste, but do not create a framework for hypothetical callers.
  - Structure: give modules, types, functions, and files a clear responsibility. Separate reusable
    library behavior from application policy, keep implementation details private, clarify names,
    reduce unnecessary dependencies, and align related implementations around one consistent design.
  - Correctness and resources: inspect bounds, empty inputs, overflow, partial failure, allocation,
    ownership, view lifetime, cleanup, cancellation, and concurrency where present. Preserve
    evaluation order and numeric semantics during cleanup. Fix discovered behavioral defects at
    their root and add regression coverage at the owning boundary.
  - API quality: review whole operation families for naming, symmetry, useful completeness, type
    consistency, parameter order, defaults, mutability, ownership, borrowing, lifetime, allocation,
    failure behavior, and module boundaries. Verify contracts through real caller code. Simplify
    awkward caller sequences, remove accidental public surface, and fill demonstrated gaps without
    speculative API growth. Make error behavior predictable and failure states well defined.
  - API changes: make a deliberate before/after contract decision and assess compatibility. Update
    module-owned tests, documentation, and comments in the same batch. Use application call sites
    as read-only contract evidence; preserve compatibility for them, or report a required migration
    as blocked because application implementation is outside this prompt's scope. Do not leave
    half-renamed families or compatibility wrappers with no concrete requirement.
  - Teaching quality: code samples in in-scope module documentation must show the recommended way
    to solve their problem. Keep them small and complete, with correct failure handling and
    resource cleanup. Public module documentation must explain contracts, edge cases, and
    ownership, and use examples that compile against the final API. Replace stale or narrating
    comments with clear code or concise explanations of the reason behind a non-obvious choice.
  - Efficiency: remove demonstrably unnecessary copying, allocation, repeated work, or poor data
    structure choices. Measure changes whose performance depends on workload; preserve deliberate
    fast paths unless evidence supports the replacement. Do not trade clarity for speculative speed.

WHAT TO IMPROVE - PRESENTATION

  - Group related statements into paragraphs. Add one blank line when the purpose changes;
    remove blanks that scatter one calculation, initialization, guard group, or cleanup pair.
  - Give substantial phases a short, accurate purpose comment when it helps the reader breathe.
    Keep the comment attached to the following code. Remove obsolete or narrating comments;
    avoid banners, commentary quotas, and numbered descriptions of every statement.
  - Make long statements readable by breaking at argument, parameter, condition, or component
    boundaries. Aim near 100 columns and review lines over 120, with justified exceptions for
    indivisible literals, meaningful data rows, and imposed signatures. Layout changes must
    preserve every operator, parenthesis, operand, and their order. Do not split strings or
    change literal contents just to satisfy a width target.
  - Keep short, obvious accessors and delegations compact. Expand existing braced bodies when
    signature and body together become hard to read. Do not pack substantial logic onto one line
    merely because it is one statement or a neighbour is compact.
  - Keep sibling declarations of one purpose together; separate unrelated groups and let the
    formatter align them. A presentation-only edit preserves declaration order, useful names,
    and type boundaries. A deliberate reorganization belongs in a refactoring batch.
  - Re-read the entire function after formatting, then its neighbours and module entry points.
    Balance horizontal density against vertical sprawl. Return to difficult functions after a
    later batch to check that the layout still reads naturally. Do not oscillate between equally
    readable layouts. Names, width searches, and the optional readability rubric find candidates;
    none proves that a function has been understood.

DISTINGUISH THE KIND OF CHANGE

Presentation-only batches change whitespace, layout, and ordinary explanatory comments while
preserving logic. Renames, helper extraction, new locals or with blocks, expression-body rewrites,
reordered declarations or imports, and API changes are also in scope for this campaign, but they
are refactors or contract changes and require the corresponding review and validation. Keep
behavioral defect repairs in separate focused batches under the common rules. Do not disguise
a semantic change as formatting or defer a concrete defect to a separate visual campaign.

Swag layout and comments can be significant. Preserve token boundaries, source-sensitive macros,
#curlocation and line-number expectations, directive and attribute attachment, generated-code
inputs, documentation contracts, diagnostic markers, formatter controls, and fixture text.
An ordinary comment must not accidentally become documentation for another declaration. Preserve
literal bytes, including multiline strings, during layout changes. Equal non-whitespace text
alone does not prove equivalence: newlines can affect parsing and source locations. Revert any
cleanup whose equivalence is uncertain, then investigate its contract before attempting a refactor.
If a formatter blocks useful layout, reduce and fix its owning rule with focused coverage instead
of adding filler to defeat it.

THE LOOP

  1. Pick one cohesive area or cross-module API family from the coverage table. Read its full
     implementation and callers, establish the current contract, and identify semantic weaknesses
     and visual reading obstacles. Review complete functions and related operations.
  2. State the intended improvement and the narrowest validation that observes it. Distinguish
     presentation-only changes, behavior-preserving refactors, bug fixes, and public contract changes.
  3. Implement the complete improvement, including in-scope consumers, module-owned tests, and
     documentation. Search the repository for stale names, duplicated alternatives, and obsolete
     usage patterns. Keep unrelated cleanup in separate, reviewable batches.
  4. Format selected files with the checkout-local compiler, inspect every resulting change, and
     confirm a second pass is stable. Review correctness, idiomatic language use, ownership, API
     consistency, teaching value, and reading effort. Re-read formatted functions beyond the diff.
     Remove cosmetic churn, accidental generated changes, and line-ending noise. Preserve fixture
     intent; fix or report an unresolved formatter conflict rather than accepting a harmful rewrite.
  5. Run the validation selected by validate-swag-changes: the owning module's focused tests,
     compiler regression boundary or an affected module-owned test. A shipped application may be
     built only when needed to verify a standard-module compatibility contract; do not inspect or
     change its implementation as campaign work.
     Do not rebuild the compiler for comments and whitespace alone. Exercise source-sensitive
     inputs when affected and inspect documentation output when comments can reach it. Add
     configurations, compiler builds, and broader coverage only when the changed behavior requires
     them. Inspect affected goldens; never weaken tests or promote differences merely to pass.
  6. Update semantic and visual coverage and validation evidence, and commit the retained
     batch. Continue through every remaining area. A green build,
     one cleaned module, or a large diff does not mean the whole tree has been reviewed.

IMPROVE THE PLATFORM WHEN IT GETS IN THE WAY

When idiomatic Swag is awkward because of a library defect, compiler defect, or missing language
capability, investigate the cause. Fix discovered defects with focused regression coverage under
the common rules; do not spread local workarounds across the Swag workspaces. Surface syntax changes require
reference and editor updates. If a missing capability requires a design decision, keep that
separate from a concrete defect and do not claim the affected area is complete until the decision
and implementation are resolved.

THE CAMPAIGN MAY END ONLY WHEN

  - Every project-owned Swag source and public API family in `runtime/`, its runtime-owned
    tests and helpers, and the recorded app-used standard-module dependency closure has received
    semantic and visual review, with explicit per-file coverage and justified exclusions for
    generated or upstream material and intentional fixtures. No in-scope directory is silently
    omitted.
  - Every actionable improvement found in scope is implemented and validated; every remaining
    design or external blocker is identified precisely and prevents a claim of full completion.
  - In-scope APIs, implementations, module-owned tests and documentation agree, with no stale
    names, partial migration, unexplained duplicate implementation, or obsolete recommended idiom.
  - A final reread finds no further justified visual improvement in the reviewed code. Formatting
    is stable, and presentation-only batches preserve logic and source-sensitive behavior.
  - Validation selected from the complete final diff is green, including affected consumers and
    inspected golden outputs. No disabled test, weakened assertion, or unreviewed golden hides a
    regression. Earlier evidence is rerun when a later change invalidates it.
  - Required generated documentation is current, and no temporary output, accidental upstream edit,
    or line-ending-only change remains in the final diff.

Do not stop after the easy style fixes or the first directory. Continue until the coverage table
accounts for all in-scope code in both dimensions. If completion is blocked, deliver the validated
improvements and state exactly what remains. If the user specifies a time limit, stop at that
limit and report reviewed and unreviewed areas; elapsed time does not establish whole-tree coverage.
Never claim that the in-scope runtime and standard modules are complete on the strength of a sample
or a formatter invocation.

REPORT

Report the starting and final commits, the app-used standard-module closure, reviewed areas, unchanged areas
and exclusions, meaningful before/after examples explaining both design and reading benefits,
refactorings and simplifications,
API contract changes and caller migrations, defects fixed, platform findings, documentation updates,
and every validation command and result. Include the final semantic and visual coverage table and
any remaining blockers or uncertain cases so the whole-tree review can be verified.
```


---

## 8. Executable size (`exe-size`)

```
Read and follow the common rules in backlog/repo.prompts.md.
Read AGENTS.md, the applicable skills, tools/README.md, docs/design/compiler/README.md, and the open work
in backlog/std.compiler.md, starting with std.compiler.037, and in the relevant application and module
backlogs.

Reduce the size of Release executables produced by Swag on Linux and Windows. Use all three
official applications — Swag Capture, Swag Vault, and Swag Scope — as real consumers. Prefer
improvements shared by both operating systems and by multiple applications. Also create small,
temporary applications outside the checkout when needed to compare executable size with
other compilers under equivalent build settings and workloads.

The campaign may change compiler code, application Swag code, or Swag source in modules the apps
use. Choose work by measured bytes in the final executable, not by source-line counts, object-file
size, or an intermediate artifact alone. Keep each app's behavior and shipped features intact.
Do not trade away execution speed or DevMode safety: bounds checks, runtime guards, diagnostics,
and other safety behavior stay enabled in their intended configurations. An optimization is kept
only when focused correctness checks pass and measurements show no reproducible runtime slowdown
in affected consumers. Measure compilation time as well as binary size when the change adds
compile-time work. A worthwhile size reduction may justify some extra compile time, but seek and
measure compiler optimizations that compensate for that cost.

Prioritize opportunities expected to remove at least 1 MiB from a representative executable, or
to accumulate that scale across the three official applications. Treat smaller reductions as
diagnostic evidence unless they are a necessary part of a larger change. Do not spend campaign
time shipping isolated sub-megabyte savings while a credible multi-megabyte opportunity remains.

BASELINES AND COMPARISONS

  - Record the starting revision and exact swc, target, configuration, and relevant flags. swc links
    the files itself. Capture byte sizes for each official Release executable on Linux and Windows.
    Keep the app source and build inputs fixed in every before/after comparison.
  - Compare final Release artifacts with the same stripping, debug-info, runtime, and hardening
    policy. Record file bytes and useful PE/ELF section totals; distinguish packaged files from
    the executable itself. Do not compare unlike configurations as if they were equivalent.
  - Keep Swag sources identical across Swag revisions. For cross-language comparisons, match
    operations, inputs, target ABI, runtime and link requirements wherever possible. Record
    compiler versions, flags, linked runtime and remaining differences before comparing sizes.
  - Preserve baseline executables, source revisions, inputs and logs outside the checkout. Use
    the same host and measurement boundary for runtime comparisons, warm both binaries, alternate
    order, and include unchanged-binary controls. Do not overlap timing with builds or tests.
    Repeat a suspected slowdown in an independent block.

WORK IN FOCUSED CAMPAIGNS

  1. Start from the user's size concern or existing measurements. Identify which executable
     sections, linked modules, static data, generated code, or compiler output dominate the bytes.
     Prefer an opportunity that benefits both Linux and Windows or more than one official app.
  2. Make one coherent change at a time. Build only the affected Release consumers and run the
     smallest focused correctness checks, including DevMode checks whenever safety behavior is
     touched. Compare outputs and runtime on the same inputs. Broad app and module validation is a
     milestone after several retained batches, after a risky change, and before the final report.
  3. Keep a batch only when its byte savings are durable and its runtime and safety constraints
     hold. Include compiler build-time effects and the method used to isolate caches and compare
     outputs. If the idea regresses performance or safety, revise or revert it before retaining
     the batch.
  4. Commit every focused-validated batch with a `[prompt 8]` prefix and integrate or push it as
     soon as the campaign protocol allows. Continue from the combined revision and remeasure only
     work invalidated by integration.

Continue while the requested time budget permits and a material, credible opportunity remains.
Honor the requested cutoff. Leave the best validated revision integrated, report exact before/after
sizes for all three apps on both systems, runtime and DevMode evidence, compilation-time effects,
other-compiler comparisons, commits, and any unmeasured platform or open opportunity. Elapsed time
alone does not complete the campaign.
```

---

## 9. Official release (`release`)

```
Read and follow the common rules in backlog/repo.prompts.md.
Goal: publish a new, validated official release of Swag on GitHub. Running this prompt
authorizes pushing to origin and publishing the release. The campaign ends with it.

Two sessions run the campaign side by side:

- the Windows session is local, on the owner's machine. It owns the release: the frozen base, the only
  branch that is released, the commits sent to origin/master and the publication. It runs only what
  Windows alone can prove;
- the Linux session runs in a cloud sandbox or on a native Linux host. It runs every check that does not
  depend on Windows, and the whole Linux validation.

The owner starts both with this prompt. A session knows its role from its host. Their names are
claude-release-win and claude-release-linux, and they follow "Talking To The Other Sessions" of AGENTS.md:
a message gives the commit, the command and the result. This checkout belongs to the release while it
runs. Prompt 1, the continuous watch of master, works in a clone of its own, but see "Sparing the Windows
machine" below.

Frozen base

   master moves all the time, so a campaign that follows it never ends. Synchronize once, at
   the start, then never again.

   - The Windows session, at the start, fetches origin, creates the local branch release-campaign from
     origin/master, switches the main checkout to it, records that commit as the base of the campaign,
     pushes the branch as origin/release/<version> and tells the Linux session. A resumed session stays on
     this branch: the synchronization that AGENTS.md asks for at the start of a session does not apply
     while this branch exists.
   - The Linux session starts from origin/release/<version>, never from origin/master. It commits its fixes
     on a branch of its own that its sandbox lets it push, and sends the commits to the Windows session,
     which is the only one to write origin/release/<version> and to send fixes to origin/master.
   - The Windows session takes each Linux fix with git cherry-pick -x, pushes origin/release/<version> and
     tells the Linux session, which merges that branch into its own.
   - From then on, never merge, rebase or pull origin/master into the campaign, whatever lands
     there. git fetch is only for reading it and for cherry-picking.
   - Fix every problem of the campaign on the campaign branch. Before writing a fix, look at
     whether origin/master already has one: if it does, bring that commit alone with
     git cherry-pick -x, never the commits around it.
   - Send each fix that origin/master lacks to origin/master: in a temporary worktree of the
     fetched origin/master, outside the checkout, cherry-pick the campaign commit, resolve it
     there, run the focused check that covers it, and push. Then remove the worktree. Nothing
     comes back from there into the campaign. A fix that no longer applies to master is
     adapted there, or recorded in its backlog when master made it moot.
   - The validated revision is the head of origin/release/<version>. A commit of origin/master that
     was not cherry-picked is left for the next release, however useful it looks.

Use the release swc for campaign builds and tests in the Swag workspaces. Treat the compiler executable
and the program configuration as independent choices when diagnosing a failure.

Who checks what

   | Check | Linux session | Windows session |
   | --- | --- | --- |
   | swc check, builds of the workspaces, core with --debug | yes | yes, release only |
   | Functional tests, release | yes | yes |
   | Functional tests, devmode | yes | no |
   | Goldens, rendered on the CPU | yes | no |
   | Smoke | yes | yes, release only |
   | Vulkan integrations, on lavapipe | yes | no |
   | Native host, application journeys, desktop input | yes | yes, release only |
   | Format, generated documentation, links, backlog | yes | no |
   | Documentation measurements (benchmarks) | no | yes |
   | Packages | swc package-apps | swc package, publication |

   What the Windows column leaves out is not run on Windows, even to confirm a Linux result, except
   one focused test for a failure that only Windows shows. The final report and the release notes
   say that Vulkan was validated on lavapipe only.

Sparing the Windows machine

   This machine stops with a blue screen (0x9F, 0x119, both in the graphics stack) under a long heavy
   load. A release that does less and ends is better than one that restarts the machine.

   - Run one heavy command at a time: one build, one test pass or one benchmark, never two, and no
     subagent that builds or tests. Ask the other sessions, the watch of Prompt 1 included, to run
     nothing on this machine until the release is public.
   - Limit the load: -j 8 on the tool.py commands, and --workers 2 for batches.
   - No Vulkan integration and no golden pass on Windows. Run the integrations by tag, one tag per
     command, and leave a pause between two passes that open windows:

       python tools/tool.py tests integrations -bc release -j 8 --test-tag integration.host.windows
       python tools/tool.py tests integrations -bc release -j 8 --test-tag integration.application.journey
       python tools/tool.py tests integrations -bc release -j 8 --test-tag integration.desktop.input

   - Keep the state of the campaign on disk, outside the checkout and outside temporary folders, in
     $HOME/swag-release/<version>/progress.md: the base, the head, each command with its result, and
     the command about to start, written before it starts. Commit each fix as soon as its focused check
     passes.
   - At the start of a session, read that file and the last bug checks:
     Get-WinEvent -FilterHashtable @{LogName='System'; ProviderName='Microsoft-Windows-WER-SystemErrorReporting'}.
     After a crash, resume at the command that was running, with a smaller scope (one module or one
     target). A command that stopped the machine twice is not run again: record it, have the Linux
     session cover what it can, and ask the owner before publishing without it.

Execution order

The two sessions work at the same time, each on its own steps.

1. Prepare once, in each session.

   Read AGENTS.md, modify-swag-codebase, validate-swag-changes, and the applicable launcher
   guidance in tools/README.md. Set up the frozen base described above. Record the base
   commit, git status, existing local changes, and toolchain versions. Preserve local work.
   Keep logs outside the checkout.
   Review the dependency layers described in docs/portability.md when a change touches native imports.
   Record the hash of the release swc of each host, both built from the same committed sources.

2. Linux session: run shared steps A and B, the smoke tests and the integrations, on the private
   display described in tools/README.md. Run repository maintenance except the measurements. Commit
   each fix with the [prompt 9] prefix and send it to the Windows session as soon as its focused check
   passes, so that the Windows passes meet it early.
3. Windows session: run shared step A, then step B, then the host integrations. Compile the core
   standard module once with `--debug` to verify debug output generation; this is a compilation check,
   not an additional test pass. Run the native passes through tools\host\with-interactive-desktop.ps1
   in PowerShell, one guarded block per pass. The guard suppresses the screen saver and requests an
   awake display and system for the duration of the block, then restores the previous state. Keep
   manual locking and managed policies in force. If the desktop becomes unavailable, record the
   affected checks and resume them on the active desktop.
4. Windows session: measure the documentation figures once every other Windows check is green.
5. Verify the final revision. Each fix is committed on the campaign branch, then each session repeats
   only the checks that the fix can reach, on its own host. If Swag Capture changed, finish with
   python tools/tool.py apps build swagcapture -bc release in the main checkout. Run git
   diff --check and git status --short --branch. The validation is complete when every check of the
   table applies to the final committed tree, both sessions have reported their results on that
   commit, all discovered defects are resolved, and master is clean.
6. Publish an official release on GitHub from that validated commit, as described in
   Release below. The campaign ends once the release is public, the base is pinned on it
   on origin/master and the campaign branch is removed.

When a session is unavailable, finish independent work in the other one and record exactly which
checks remain pending. Do not publish a release while any check is pending, failing or blocked.

Shared build and test pass

   A. Build swc and run the tests of its module, then build std, examples, apps and reference
      in that order. Start with the aggregate commands below. The
      workspaces handle dependency builds, including the runtime. Test-only fixtures,
      scripts and expected diagnostics are covered at the test or smoke boundary that
      knows how to validate them.

   B. Run the functional and golden passes separately. The functional pass includes scale cases.
      Run lexer, parser, sema, jit, safety, sanity, native and workspace fixtures with the
      release swc. Use the tests of the compiler module as a focused check for a suspected
      compiler defect.
      Headless fixtures always render on CPU. Run the golden pass once, on Linux, in release,
      the configuration selected by the golden launcher.
      Clear any golden-continue override. Finish independent groups after a failure, then narrow
      the failing or unvisited scope.
      Run the headless std and apps tests through `tool.py batches`, which replaces their part of
      the functional pass, and the goldens through `tool.py batches --goldens`. A module's own test process stops at the first panic and hides every
      failure after it. Batches run in parallel, continue after a failure and report every failing
      file in one pass. Collect that list, fix it as a batch, then rerun the affected modules with
      --module. A panic still hides the later tests of its own file, so rerun that file after the
      fix. Lower --workers when another heavy pass shares the machine.

   Windows session

     A. python tools/tool.py swc check
        python tools/tool.py build -bc release -j 8
        python tools/tool.py std build core -bc release --debug -j 8
     B. python tools/tool.py batches -bc release --workers 2
        python tools/tool.py unittests -bc release --keep-going -j 8
        python tools/tool.py examples test -bc release -j 8
        python tools/tool.py reference test -bc release -j 8

   Linux session

     A. python3 tools/tool.py swc check
        python3 tools/tool.py <workspace> build -bc release
        Run the workspace command in order for std, examples, apps and reference.
        python3 tools/tool.py std build core -bc release --debug
     B. For release, then devmode:
        python3 tools/tool.py batches -bc <configuration>
        python3 tools/tool.py unittests -bc <configuration> --keep-going
        python3 tools/tool.py examples test -bc <configuration>
        python3 tools/tool.py reference test -bc <configuration>
        Then, once:
        python3 tools/tool.py batches --goldens

   tools/README.md says which base builds swc on a machine that has none.

Failure diagnosis and reruns

   Start each pass at the aggregate level. If it fails, use the existing output to find
   the failing workspace or compiler suite. Continue independent checks and collect
   failures before editing. The Windows aggregate build stops at the first failing
   workspace. Resume the unvisited workspaces with their aggregate build commands.
   After a failed test stage, use the runner output to identify any unvisited coverage.

   Narrow only as far as needed to reproduce and diagnose the failure.

   - For a workspace or suite, run python tools/tool.py <workspace> build|test -bc <configuration>, or
     python tools/tool.py unittests <suite> -bc <configuration> --keep-going.
   - For a module, run python tools/tool.py <workspace> build|test <module> -bc <configuration>.
   - For a file, append --test-file <path fragment> to a workspace test. For a standalone
     compiler-suite input, use --file-filter <path fragment> on unittests instead.
   - For a case, use an existing sufficiently narrow --test-tag within the selected file,
     or reduce the case in a temporary reproducer while retaining the failing boundary.
     Check that filtered runs actually select the intended input or test.

   Use the equivalent tool.py commands on Linux. Reproduce on the failing host with the
   original program configuration. If a compiler defect is suspected, switch only the focused
   reproducer to the devmode swc, which dm selects. Keep the same -bc value to test the
   same program configuration. Compare configurations on the focused reproducer when relevant.
   Confirm the correction in each affected configuration and resume from the affected stage.
   Use assertions and runner status to validate tests. Keep test code free of prints, log
   checks and output files used as pass markers.

   Group failures by root cause. Fix them in batches, add focused regression coverage where
   needed, and verify the failing boundary first. Rebuild swc only when the batch
   changes its inputs. Rerun failed, newly
   unblocked, unvisited and invalidated work. A workspace-only fix ordinarily affects its
   own checks and any affected consumers. Broaden reruns when the change can reach shared
   behavior or the impact is uncertain. Keep independent green evidence. Investigate
   intermittent failures with a bounded reproducer. Review a golden mismatch before any
   promotion.

   Before retrying a pass, use the existing per-test results for the same host and program
   configuration to select the failed and unvisited cases. Add previously passing cases only
   when a specific change invalidated their result. For integration retries, use `--test-file`
   or `--test-tag` to select that scope, including when a desktop input test was blocked.

Host integrations

   Run these after the functional passes, in release only. Use a compatible graphical session for
   smoke, native application and OpenGL tests.

   On Windows, inside the local desktop guard, run the smoke pass, then the three integration
   commands of "Sparing the Windows machine":

     .\tools\host\with-interactive-desktop.ps1 { python tools/tool.py tests smoke -bc release -j 8 --keep-going }

   On Linux:

     python3 tools/tool.py tests smoke -bc release --keep-going
     python3 tools/tool.py tests integrations -bc release

   The smoke pass checks bounded startup for examples and apps, plus scripts on Windows.
   Select individual targets to diagnose failures.
   Record missing prerequisites as blockers. Add a specialized integration when a
   discovered failure or changed contract needs it.

Repository maintenance

   - Run python tools/tool.py format. Review the diff and verify that a second pass changes nothing.
   - Run python tools/tool.py docs -bc release to generate std and reference help. Review the diff and
     verify idempotence with a second generation. On a Linux-only host, use Release format
     -d <workspace> and doc --workspace <std or reference>
     --doc-output-dir site -bc release for target-specific validation. The
     canonical help publication also needs the mixed-target sequence in python tools/tool.py docs.
   - Review backlog entries and actionable TODO/FIXME/HACK/XXX markers. Keep the backlog
      limited to unresolved outcomes and remove completed or disproved entries. Clean only
      reviewed generated residue. Preserve canonical test output roots and pre-existing work.

Documentation

   Before packaging, check that what a reader reaches from the main README.md is true of the
   version being released. Follow every link of that file, and the links of the pages it leads
   to, down to the whole tree: reference pages, tools/README.md, bench/README.md, the READMEs
   of the applications and of the archives, and the design documents. Check the commands, the
   names, the paths, the counts, the version numbers, the pictures and the stated limits
   against the code, and run the commands that a reader is told to run. Fix what is wrong, and
   record in a backlog what cannot be fixed now.

   Measure again at every release what the documentation states as measured, and above all
   reference/modules/web/src/performance.md (compile times and execution times). Run the backend
   benchmark, bench/codegen-benchmark, with the compiler being released, on a machine that
   runs nothing else, as its README states. Replace the report in its reports folder, then
   the figures and the text of the page from that report, including where swc is behind.
   Do the same with the other benchmarks of bench/ whose figures a page quotes. Never publish
   a release with figures of an older version presented as current.

Release

   Follow the release steps of tools/README.md, which own the details.

   - Push the campaign branch as origin/release/<version>, without merging anything into it.
     Its head, the validated commit, and the version of its version.swg are the ones
     released. origin/master being ahead of it is expected and changes nothing.
   - Skip the release, and say so, when nothing has been committed since the published
     release other than the pin of the base and the next build number.
   - On Windows, run python tools/tool.py swc package on that commit, with a clean checkout.
   - The Linux session runs python3 tools/tool.py swc package-apps on the same commit, from a
     checkout outside the home directory, which the tool refuses, and hands its files to the Windows
     session, for instance through a draft release. When it cannot hand them over, the Windows
     session runs the same command in WSL, alone on the machine, in a clone outside the home
     directory whose HEAD it verifies.
   - Extract every archive of both package directories into an empty folder outside the
     checkout and follow its README.md. A failure is a defect: fix it, validate, push and
     package again.
   - Create the GitHub release with gh, under the tag swc-<version> on the released commit,
     titled Swag <version>, with tools/compiler/swc/.output/texts/page.md as its notes and
     every file of both package directories except swc-base.json as its assets. Verify with
     gh release view that it is public and holds all of them.
   - On Windows, run python tools/tool.py swc published, commit the two files it names with
     the [prompt 9] prefix, and send that commit to origin/master like any fix.
   - Check that every fix of the campaign is on origin/master or recorded in a backlog. Then
     switch the main checkout to master, fast-forward it to origin/master, and delete the
     local release-campaign branch. The tag keeps the released commit.

Progress and final report

   Keep one progress row per aggregate command with its host, compiler, program configuration
   and status. Expand that row only for failures, blockers, or unvisited coverage. Record
   the current command and the next one. When reporting test counts, use runner evidence
   and count reruns separately. Keep validation checks separate from test-case totals.

   Report the final revision and the hash of each swc, the result of each pass, the focused reruns,
   the URL of the release, and any blockers. If work remains, record the exact next command and resume from it.
```

---

## 10. Safety without annotations (`safety-inference`)

```
Read and follow the common rules in backlog/repo.prompts.md.

You are running a long campaign on Swag's safety guarantees. Read AGENTS.md and the skills it
points to first, then docs/design/compiler/README.md, backlog/std.compiler.md, and the language
reference page reference/modules/language/src/013_004_borrowing.swg, which states what the
language currently guarantees.

Keep durable module-boundary probes in tests. For an outside scratch module, verify the
selected compiler and its resource root so `swag@std` resolves to the intended checkout.

Use the latest accepted green campaign as the starting correctness reference. Begin with the
smallest positive and negative tests for the first selected rule; do not run a full baseline suite
before editing.

GOAL

Bring Swag to Rust-class memory safety WITHOUT asking the user to annotate anything. No lifetime
parameters, no borrow syntax, no ownership sigils beyond what already exists. The compiler infers
what it needs from the code as written, or it says nothing. That constraint is the whole point of
the campaign: the value is a guarantee that costs the reader no syntax.

The classes that must be caught at compile time, with no annotation:

  - Use after free, use after move.
  - A view (string, slice, pointer into a container) read after the storage it views was moved,
    reallocated, or dropped.
  - A container mutated while a view into it is live - iterator invalidation.
  - A borrow escaping the scope that owns it, including through a return value, an out parameter,
    a container store, or a captured closure.

The current tests exercise all four classes. Open ownership, escape and invalidation cases are
tracked in backlog/std.compiler.md and backlog/language.design.md. The borrow rules live in
std/modules/compiler/src/analysis (borrowanalyzer.swg and its neighbours), are always on, and consult no attribute and no build
configuration - they are the language, and the reference says so. What stays under
#[Swag.Sanity] is the other half: the analyses of the IR that PROVE a runtime fault (division by
zero, overflow, null dereference, constant out-of-bounds, undefined read, use after free, use
after move), in valueanalyzer.swg and releaseanalyzer.swg of the same directory. Tests live in tests/sanity - borrow_escape,
borrow_invalidation, collection_mutation - and tests/safety.

Read those entries before choosing a round. Exercise both missed faults and incorrect rejections.

THE LOOP

For each coherent batch of related checks, in this order, and do not skip step 1:

  1. Write the tests first, both halves. The positives that MUST fire, in tests/sanity,
     and - this is the half that decides whether the check is usable - the negatives that must
     stay SILENT: an interface or pointer to the value itself, a method that only reads or assigns
     fields, a view rebound after the container grew, a container of views whose owner outlives
     them. A check with no negative tests is a check that will be turned off.
  2. Implement the smallest analysis for the batch. Inspect related edits together, then build
     once and run the focused positive and negative tests. Rebuild sooner only when the next edit
     depends on the compiler's actual verdict.
  3. Exercise one affected consumer early when the rule crosses a module boundary. At a milestone
     after several retained batches, after a rule with unusually broad reach, and before claiming
     the rule works across the repository, sweep the whole tree for false positives: python tools/tool.py build, python tools/tool.py std, python tools/tool.py apps, python tools/tool.py examples, and python tools/tool.py reference. Include test bodies: a build-only sweep misses them, including the
     standard-library cases that have exposed false positives. A clean sweep becomes evidence only
     after the check is proved to fire.
  4. Triage every hit, one at a time, into exactly one of two buckets: a real defect in the Swag workspaces (fix
     it, it is a genuine find) or a false positive (fix the analysis). There is no third bucket.
  5. Never silence a false positive by narrowing the check until it stops firing. That is how a
     check ends up complete and useless, firing on nothing. If a shape genuinely cannot be judged,
     say so as a finding and leave the check firing on what it can prove.
  6. Before claiming a new always-on guarantee across the tree, run the relevant DevMode,
     configuration, and Release sequences and confirm both firing cases and clean consumers.

DO NOT STOP AT THE FIRST FAILURE

A new check that lights up forty call sites across the Swag workspaces has not failed - it has just started. Work
the list down. Expect several rounds where the analysis gets weaker before it gets stronger, and
expect at least one shape that needs a piece of information sema does not currently keep. When
that happens, the answer is usually to extend the summary that already crosses module boundaries
(#[Swag.BorrowSummary]), not to give up on the shape.

A campaign milestone ends when the retained classes are caught, the whole tree is clean, and what
the language guarantees is written down in the reference. An individual batch needs focused
evidence and can be committed before that milestone. The campaign does not end because a check was
noisy, because one shape needed information that was not there, or because a sweep came back with
hits.

RULES

  - Zero annotations. If a check can only be made sound by asking the user to write something, it
    is out of scope - say so and record why.
  - False positives are the only thing that can kill this. Weigh every design choice by what it
    would reject that is correct.
  - Test summaries that cross a module boundary with fixtures under tests and verify
    the standard-library resolution for outside scratch probes.
  - A clean sweep is only evidence once you have proved the check fires. Plant a deliberate fault
    in a module that imports std, watch it be reported, then remove it - a check that silently
    reaches nothing looks exactly like a clean tree.
  - A language rule must reach the same verdict in every build configuration, so never branch it on
    something the configuration also drives. Testing '#[Inline]' is the trap: it reads like a
    property of the callee and behaves like a property of the build, and it made a view visible in
    devmode and invisible in release. Ask what actually happened to the call instead of asking
    what was requested. Run the focused cases with
    `-bc release` and `-bc devmode` explicitly.
  - Compile time is a constraint: a whole-program analysis that doubles sema is not acceptable.
    Measure it.
  - Every defect the analysis finds in the Swag workspaces gets fixed in the same campaign. That is the proof the
    check is worth having.

REPORT

Per round: the check, the tests added, the sweep result, every hit and which bucket it went in. At
the end: what the language now guarantees, always-on, with no annotation - written as prose a user
could read.
```

---
