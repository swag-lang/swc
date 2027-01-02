---
name: modify-swag-codebase
description: Modify, refactor, fix, test, and validate the Swag compiler repository. Use whenever changing the sources of the compiler, Swag language features, unit tests, examples, build scripts, or other code in this repository; it enforces root-cause fixes and test placement.
---

# Modify The Swag Codebase

Fix the root cause of every problem. Do not introduce hacks or workarounds.

## Start Every Session From The Current Master

At the start of every new or resumed session in this repository, before reading project files for
the task, synchronize the main checkout to the current remote `master`. Do not assume the branch
or commit selected by the environment is current.

1. Confirm the checkout root and inspect `git status --short --branch` before changing branches.
2. Run `git fetch origin master` so `origin/master` reflects the remote head. If fetching fails,
   do not claim the checkout is current; stop and report that synchronization could not be verified.
3. Ensure the main checkout is on local `master`. If it does not exist, create it tracking
   `origin/master`. If the environment starts on `work` or another branch, switch to `master`;
   never treat that branch as the task baseline.
4. Fast-forward local `master` to `origin/master` with `git merge --ff-only origin/master`.
   Never reset or rebase local history to force the match.
5. Verify `git rev-parse HEAD` equals `git rev-parse origin/master` before inspecting or changing
   project files.

Preserve uncommitted changes when switching branches. Do not stash, rebase, reset, or delete
branches to force synchronization. If local changes block a requested push, save the task diff
outside the checkout, restore only its changed paths to the current `HEAD`, fast-forward `master`,
and reapply the diff with conflict detection. Resolve conflicts by preserving upstream behavior and
the user's task changes. If the remote advances after a local task commit, merge fetched
`origin/master` into local `master` and keep both histories. An explicit user request to push
authorizes this synchronization and conflict resolution; do not ask separately whether to merge or
sync. Ask only if a conflict cannot be resolved safely. If no push or publish was requested,
preserve all changes and ask the user before taking this path. Do not delete a noncanonical branch
such as `work`; it may contain work that must be preserved.

The repository root `AGENTS.md` requires this check for every repository session. This skill gives
the exact safe procedure whenever it is loaded for a code, review, or validation task.

The repository is written in English. Every comment, identifier, message, and
documentation line — in the compiler sources, in the Swag workspaces, and in every other file —
is English; never leave French (or any other language) in the tree, whatever the
language of the conversation.

## Keep Agent Working Files Outside The Checkout

Put temporary reproducers, probe scripts, logs, response files, API snapshots, baseline compiler
copies, and experimental build outputs in a session-specific directory outside every checkout,
for example under the operating system's temporary directory. Resolve that directory to an
absolute path before writing files. An ignored directory inside the repository is not a scratch
directory: do not use the repository root, a Swag workspace, its `.tmp/`, or a nested checkout-shaped tree
for agent working files, and do not add ignore rules to hide them.

Keep the project's normal build outputs in their established locations. For a preserved or
instrumented compiler, place its copy outside the checkout and configure its resource paths
explicitly; `swc` finds the checkout from its own directory or from the current one.
To build another version of `swc`, give `swc build` an `--out-dir` outside the checkout.
Run temporary reproducers from the external scratch directory, with absolute compiler and source
paths, and set output/cache directories where supported so default paths cannot create artifacts
in the checkout. Permanent regression tests and deliberately maintained result artifacts belong
in their documented repository locations.

Before finishing, inspect `git status --short --untracked-files=all` and remove or move only the
working files created by the current task, including ignored scratch files. Preserve unrelated
files and the user's normal build outputs. Do not move a file still being written by a running
command; relocate it when that command finishes.

## Place Every Worktree Beside The Main Checkout

Every git worktree created for a working branch lives directly in the directory that holds the
main checkout (`C:/Perso/swag-lang` on the owner's machine), named `swc-<topic>-<date>`, for
example `C:/Perso/swag-lang/swc-tagged-union-20261024`. Never create one under `%LOCALAPPDATA%`,
the temporary directory, or a session directory: the owner must see every working branch in one
folder and in `git worktree list`, and remove them easily.

Once a branch is merged or abandoned, remove its worktree with `git worktree remove` and delete
its branch. Do not leave a worktree or a branch behind when the work it holds is finished.

## Keep The Compiler Version Stable During Ordinary Changes

[version.swg](../../../std/modules/compiler/src/version.swg) holds the version that a program can read.
Keep its build number during ordinary source changes, including optimization iterations: only
`python tools/tool.py swc published` increments it, once a release is public.

When a changed compiler may produce different cached artifacts, isolate or clear the affected
caches before validating it against an older binary's output. The compiler cache can be cleared
with `swc clean --cache`; use the checkout-local compiler and avoid deleting another
session's live artifacts. A stable build number alone cannot distinguish those binaries, so do
not trust a cached result as evidence of the new compiler's behavior.

## Consume Official Native Wrappers

Native implementation files and integration tests call the repository's official binding
modules (`win32`, `gdi32`, `ogl`, and the other dedicated ABI modules). Never redeclare an
operating-system function, foreign attribute, or foreign library locally, even inside an
approved `.win32.swg` backend. Search the owning module first; add missing bindings there,
preserving the native ABI and the module's error contract, then use them from the consumer.
Keep native constants and ABI types with those bindings too.

The runtime bootstrap cannot depend on the standard library, and language/compiler tests or
reference pages demonstrating foreign imports test that syntax itself; those are deliberate
boundaries, not precedents for applications. Review `docs/portability.md` when changing a binding or native backend.

## Improve The Platform Along The Way

Treat every repository task, especially every Swag programming task, as an opportunity to
improve, debug, or optimize `std`, the compiler, and the language itself. Do not normalize an
awkward library API, a compiler defect, a missed optimization, or a suspicious language rule as a
local workaround merely because the original request exposed it indirectly.

- Investigate the underlying platform when Swag code is unexpectedly awkward, fragile, slow, or
  impossible to express cleanly.
- Fix a discovered issue in the current change when it is sufficiently understood, relevant to
  the task, and can be validated without making the change unsafe or incoherent.
- Record the issue in the matching `backlog/<area>.md` when it is uncertain, requires broader
  design work, or should be handled separately. Include evidence and a concrete next action; do not
  record vague wishes.
- Search the whole backlog before adding an entry. Enrich an existing item instead of creating a
  duplicate.
- Give the new entry the next file-scoped identifier for its domain. See the rule below.
- Keep the entry focused on unfinished work. Do not add dated updates, completed milestones,
  campaign logs, or validation history; Git records those changes.

The backlog is not a promise that every observed lead will be implemented, and not a substitute for
fixing a root cause that is already safe and in scope.

## Never Hard-Code A Maximum

A fixed number may be a **minimum**, so that work always advances on any machine. It is never a maximum of what a
machine may do: a limit that suits one computer wastes a larger one and overloads a smaller one. This covers
memory budgets, bytes or items per frame, threads, operations in flight, queue depths and cache sizes, on every
operating system, processor, graphics device and amount of memory.

- Derive each such limit from what the machine has or does: free memory (`Swag.workPressure`), processors
  (`Hardware.processorCount`), the budget of the device heaps, or a measured rate such as
  `VulkanDevice.streamCopyRate`. Keep the constant as its floor, and name it `Min…`.
- Bound time by a share of the real frame, not by a count of items.
- A limit that the user sets stays exactly what they set.
- A number that no machine changes is not such a limit: a file format, a shader layout, a quality tolerance, the
  largest input that a parser accepts from an untrusted file. Say in its comment what fixes it.
- When you meet a hard-coded maximum in the code you change, remove it with the change, or record it in the backlog.

## Number Every Entry

Every backlog entry carries a stable, file-scoped identifier in its heading:

```
### <scope>[.<subscope>...].NNN — A short, descriptive title
```

The identifier is how an entry is named everywhere else — in conversation, in a commit message, in
another backlog entry, in a code comment. A title, position, or next action can change; the
identifier does not.

- Fully scope every domain file from its broadest real owner to its most specific domain. Use as
  many dot-separated segments as clarity requires, but never invent an ownership level: the whole
  `std/truetype` module is `std.truetype`; general `std/pixel` work is `std.pixel` while its
  image-specific decoder and encoder work is `std.pixel.image`; the HTML subsystem inside `std/gui`
  is `std.gui.html`; and the MIDI viewer inside Swag Scope is `app.scope.midi`.
- Derive the prefix from the complete domain file name without `.md`:
  `app.scope.midi.md` owns `app.scope.midi.*`.
- Use exactly three digits. Allocate one more than the greatest suffix ever used in that file;
  deleted suffixes remain retired. The README is an index and contract, not a counter registry.
- Never renumber or reuse an identifier while an entry remains in its file. If an entry moves to a
  different domain, allocate the destination file's next suffix and update every live reference
  and Markdown fragment in the same change.
- When the domain itself is renamed, preserve its numeric suffixes, change every identifier prefix
  with the file, and update every live reference and Markdown fragment in the same change.
- Keep one flat list per domain. The backlog imposes no timestamp or priority ordering; the
  campaign prompt chooses the next item from its evidence and `Next:` action.
- When investigation becomes implementation, update `Next` and `Done when` in place. Never
  mint a second entry merely to represent the same work at a later maturity.

## Keep One Backlog Per Domain

The whole backlog lives in [backlog/](../../../backlog/) — nowhere else. Each domain has one file
that contains only unresolved outcomes and the minimum evidence needed to act. Read
[backlog/README.md](../../../backlog/README.md) for the inventory and entry format.

- `backlog/std.compiler.md`, `std.gui.html.md`,
  `app.scope.midi.md`, and their peers are split by the domain where the issue will be
  investigated or fixed, not by the task that noticed it.
- `backlog/platform.portability.md` is the cross-domain exception: every operating-system backend, product
  port, target integration, and Windows-bound contract that must be made portable lives there.
- Evidence and intent are properties of an entry, not different storage classes. Use `Next:` for the smallest useful investigation or implementation step and `Done when:` for
  the observable condition that lets the entry be deleted. Include a failed attempt only when it
  changes the next step, and keep that note beside `Next:`.

Create a new file only when a real cluster forms; a category holding one entry costs more to
navigate than it saves.

The backlog holds only what is *not done*. When a task resolves, invalidates, or completes an
entry, delete it — or cut it down to the part that genuinely remains. Never keep completed work as
a record: history lives in Git. When evidence changes the next action, rewrite the same entry in
place and keep its identifier.

## Establish The Applicable Rules

1. Read [the design of the compiler](../../../docs/design/compiler/README.md) before changing its module.
   Compare its time and its peak memory before and after a change to a stage that every build runs. Give each
   iteration cap, search window and growth limit of the optimizer a named constant with its purpose.
2. Read [../write-swag-compiler-messages/SKILL.md](../write-swag-compiler-messages/SKILL.md) before changing any English text emitted to users.
3. Inspect nearby code and tests before deciding where the change belongs.
4. Preserve unrelated working-tree changes.
5. Before finishing Swag changes, review the formatted code for reading effort as well as needless ceremony using
   [write-idiomatic-swag-code](../write-idiomatic-swag-code/SKILL.md): direct receivers and returns,
   optional calls, declaration-bound `with`, readable expression bodies, and flat modifier groups.
   Check logical paragraphs, dense expressions, useful phase comments, and coherent sibling groups
   function by function, then at module level. Fewer lines alone are not an improvement. Keep names
   and scopes that carry meaning or preserve evaluation, ownership, or the tested syntax.

## Add Tests At The Correct Boundary

Two test surfaces exist, and they are not interchangeable:

| Surface | Location | What belongs there |
| --- | --- | --- |
| Language suites | `tests/<suite>/` | The language and the compiler, reduced to a standalone source |
| Module tests | `<module>/tests/` | The behavior a module of a Swag workspace or application publishes, and the internals of the compiler module |

`unittests` names the language suites and nothing else. A module never has one: its tests live in
`tests/`, beside `src/`, whether the module sits under `std/modules` or under `apps`.

- Add relevant tests for every new Swag language feature under the appropriate `tests` folder.
- Put the tests of the internals of the compiler in `std/modules/compiler/tests`.
- Keep each individual test below 40 seconds of runtime, excluding compilation time.
- Judge a test by assertions on its result. Measure execution time outside the test runner's cases.
  Use timestamps or a controlled clock as inputs when testing time-dependent behavior. Let the
  launcher enforce hang timeouts.
- Exercise behavior at its real boundary instead of manufacturing a source test for a command-line, linker, backend, runtime, or internal-only path.

### Lay Out A Module's Tests The Same Way Every Time

Every module in the Swag workspaces — standard library and application alike — uses one
layout. A new module copies it without deciding anything:

```
<module>/
    module.swg
    datas/                     Resources the built program loads at run time (icons, lang, ...)
    src/                       The implementation, and nothing else
        <area>/...
        testing/               PUBLIC test-support API, shipped and documented like the rest
    tests/                     Test-only sources and data; never shipped
        cases/                 Categorized test sources
            functional/        Ordinary behavior tests
            golden/            Maintained text and image comparisons
            integration/       Native-host, driver, hardware and external contracts
            stress/            Large-volume, scale and lifecycle checks
            journeys/          Native application plans driven through in-process actions
            desktop/           Native application plans driven by OS pointer and keyboard input
        helpers/               Shared test-only source helpers
        fixtures/              Immutable inputs grouped by file extension; never compiled
        goldens/               Recorded expectations, '.txt' and '.png'; never compiled
```

- **`src/` holds only what the module ships.** Every source below it is compiled by every command.
  Never put a test, a test helper or a test input there. A module that exists only to be tested,
  such as a fixture module of the `workspace` suite, has `tests/` and no `src/`.
- **`tests/` is the only test root.** The compiler adds it to the module's own sources for `test`,
  `format` and `syntax`, and leaves it out of `build`, `run`, `sema`, `doc` and `smoke`. Test
  sources therefore see the module's private declarations, need no `#command` guard, and never reach
  a shipped artifact. Do not nest a `unittests/` folder inside it. Put ordinary, golden, external
  integration and stress tests under `tests/cases/<type>/`, including application journeys in
  `cases/journeys/` and OS input journeys in `cases/desktop/`. Preserve an area folder below a
  category when that helps organize a large module. A smoke test is a bounded startup check run by
  the workspace smoke command, not a directory for user journeys.
- **Every source under `tests/cases/` is a test case source.** Its category directory identifies the
  test type; its filename names the subject and ends in `.swg`. Shared helpers live in
  `tests/helpers/`. A file-wide `#global if` states only a real host or tag requirement, such as
  `#global if #os == Swag.TargetOs.Linux`.
- **Separate test natures into dedicated files.** The directory carries the test type, so the
  filename describes only the subject and optional platform qualifiers, ending in `.swg`:

  | File | Contract |
  | --- | --- |
  | `functional/<subject>.swg` | Ordinary functional, model, decoder, command or layout assertions |
  | `golden/<subject>.swg` | Tests that generate or compare maintained text/image goldens |
  | `integration/<contract>.swg` | Native-host, driver, hardware or external contracts |
  | `journeys/<plan>.swg` | Application-wide user journeys driven through in-process actions |
  | `desktop/<plan>.swg` | Portable application journeys driven by simulated native pointer and keyboard input |
  | `stress/<subject>.swg` | Large-volume, scale and lifecycle checks |

  Name an application journey for its full user task, such as `journeys/browsemedialibrary.swg`,
  not `functional/explorer.swg` merely because it starts in Explorer: opening a viewer and
  returning belong to the same journey. State the user's task and checkpoints in the test. Keep
  exactly one `#test` in each `cases/journeys/` or `cases/desktop/` file. Keep persistent golden
  comparisons in golden files; integration tests may compare live pixels or save diagnostic
  captures without becoming golden tests. Do not mix test types in one file. Platform qualifiers
  remain part of the subject, as in `integration/presentation.win32.swg`.
  Filenames describe the subject; directories classify the test and tags select execution. Keep
  `golden` on golden tests and an explicit `integration.*` tag on integration tests. A rename alone does not
  make a native test safe for the default campaign.
  Apply this layout to new files and split an existing mixed file when changing its test
  organization. Move shared setup to the `helpers.swg` at the relevant test root rather
  than duplicating setup or widening production APIs only to support the split. Update source
  filters and documented commands with every rename.
- **`helpers.swg` is the only name for shared test setup**. Keep shared helpers under
  `tests/helpers/`. Use fixture directories for input files and test peers.
- **`src/testing/` holds test support that is part of the module's public API** — the `Testing`
  namespace consumers import, such as `Gui.Testing` and `Pixel.Testing`. It ships in every
  configuration and is documented like any other family. Keeping it out of `tests/` is what makes
  `tests/` mean exactly "not shipped".
- **`datas/` beside a module's `module.swg` is the program's own resources, never test data.**
  Tests get their inputs from `tests/fixtures/`.

### Keep Module Test Fixtures Self-Contained

- Put immutable test inputs under `tests/fixtures/<extension>/`. Use lowercase, descriptive
  names and retain the real extension. Keep scripts that tests launch as peers under the same
  fixture root, and put developer entry points under `tools/`.
- Keep generated expectations in `goldens/`. A source document, image, font, archive, or other
  input remains test data even when a golden image is produced from it.
- Resolve fixture paths from `testSourceRoot()` so categorized module tests work from every
  worktree and current directory.
- **A test reads fixtures only from its own module's `fixtures/`.** Reaching across modules or
  workspaces with `../..` couples two suites' file layouts and makes a rename in one break the
  other; copy the fixture instead, and let the copy be a fixture rather than a shared asset.
- **A fixture is never present-or-absent.** A test that returns early when its fixture is missing
  reports success while proving nothing; a missing fixture must fail the test.
- **A test never depends on a font installed on the machine.** A test run has no system fonts:
  `Pixel.FontFamily.hasSystemFontAccess` is false in a process started with `swag.test`, so every
  family lookup, enumeration and glyph fallback answers as if none were installed. Load the faces
  a test needs from its module's `fixtures/`, and give a font cache its fallback faces with
  `FontCache.setFallbackTypeFaces`. Only a case about the system font boundary itself calls
  `Pixel.FontFamily.setSystemFontAccess(true)`; it carries the `integration.fonts` tag and turns
  the access off again with a `defer`. Never record a golden with the access on.
- **A Swag source can be a fixture.** The compiler never collects sources below `tests/fixtures/`
  or `tests/goldens/`, so a `.swg` input placed there is read as data, like any other file.

## Close Every Downstream Regression With A Suite Test

`tests` is the net. A compiler defect that a script, an example, an application or a
`std` module exposed is a defect the suites should have caught first, and the fix is not
finished until they would.

- Add the test to the suite that could have seen it: `lexer`, `parser` and `sema` for a
  diagnostic, `jit` for compile-time execution, `safety` and `sanity` for a guard, `native` for
  emitted code, `workspace` for anything crossing a module boundary.
- Watch it fail without the fix before keeping it. A test that passes either way records nothing.
- Reduce it to the language construct. A suite source is standalone: a case that still needs
  `gui` to reproduce is a `std` test, not a suite test.
- Record an entry in [std.compiler.md](../../../backlog/std.compiler.md) when the case genuinely does not reduce, saying why. That is the only accepted outcome other than a
  new test.

This is also what makes validation cheaper over time. As long as a class of regression can only be
caught by running thirty-one examples for seven minutes, that is what every campaign has to keep
doing; once the suites hold it, twenty seconds answer the same question.

## Select Validation From Behavior

Before choosing or running any build, test, program configuration, consumer, smoke, or golden
check, read and follow
[validate-swag-changes](../validate-swag-changes/SKILL.md). It owns the validation matrix and the
stopping rule.

`python tools/tool.py tests functional` runs the compiler input suites and ordinary workspace tests. It no longer
runs the backlog, third-party-notice, native-import, or bespoke workspace cache/layout audits.
Use the focused suites and their `--file-filter` or `--test-file` controls for change validation.

## Launch Every Executable Through Its Tool

Never start a built binary by its path. What it needs beside it is not its own code — an
executable that names no link kind takes its dependencies' code in and runs alone — but the
files it reads while it runs: icons, translations, fixtures, and whatever else the module
publishes. Start it from its output directory and it comes up without them, which reads
exactly like the bug you were about to investigate.

One executable still needs libraries beside it: one whose import closure names
`link: "shared-library"`. Its module file says so, and the link places them there.

The tools place the runtime files first, then launch:

```
python tools/tool.py examples [safe] run <example>
python tools/tool.py apps [safe] run <module>
python tools/tool.py scripts [safe] run <script>
```

The same rule holds when driving a program from a helper script, a debugger, or a screenshot
harness: point it at the tool, not at the `.exe`.

## Measure Windows From A DPI-Aware Probe

Swag surfaces are per-monitor DPI aware, so their rectangles are physical pixels. A probe that
is not aware reads them back divided by the display scale, because Windows virtualizes window
coordinates for unaware callers. On a 150% display a correct 1650x1185 window then reads as
1100x790 — exactly the logical size the application asked for, which reads like a scaling bug
that is not there.

Call `user32!SetProcessDPIAware()` before the first measurement in any PowerShell, script, or
tool that queries `GetWindowRect`, captures a window, or compares a size against what the code
requested. `GetDpiForWindow` is not a control: it answers the window's own DPI whatever the
caller's awareness, so it reads 144 next to a virtualized rectangle and makes the pair look
consistent.

Match the marshalling too when enumerating windows: `GetClassNameW` through an ANSI-marshalled
buffer returns the first character only, so `Swag.Gui.Surface` arrives as `S`.

## Finish Cleanly

Remove temporary files and folders created during investigation or validation.

At the end of every work session, explicitly inspect test source trees for ignored build
artifacts, because `git status` does not report them. Remove test-created folders that landed
outside the intended output or temporary roots. Both `tests/.output` and
`tests/workspace/.output` are canonical output roots owned by the test tooling; keep them.
Only investigate other nested `.output` folders under test fixtures or source directories, and
confirm that each candidate is misplaced generated output rather than an intentional fixture
before deleting it.

```powershell
Get-ChildItem tests -Directory -Recurse -Force -Filter .output
```

Before returning control, prune noise from the working tree so the modified-file list only
contains real changes:

- Revert any file you touched that ended up with no intended content change.
- Revert any file whose ONLY difference is line endings (a CRLF file that became LF-only).
  Bulk tools run here — `sed -i`, some formatters — silently rewrite CRLF to LF, which shows
  up as a spurious modification.

Detect the line-ending-only cases and restore them. Note the trap: `git diff` NORMALIZES
line endings (this repo checks out CRLF via `.gitattributes eol=crlf`), so a file that is
only CRLF-vs-LF different is INVISIBLE to `git diff` yet still shows in `git status`. Detect
via `git status`, not `git diff`:

```bash
# Modified per `git status` MINUS files with a real content diff == line-ending-only.
# Restore those with checkout (safe: they carry no content change).
git status --porcelain | grep -E '^ ?M ' | sed 's/^...//' | sort > /tmp/_mod
git diff --name-only | sort > /tmp/_real
comm -23 /tmp/_mod /tmp/_real | tr '\n' '\0' | xargs -0 -r git checkout --
```

Do this in one batched `git checkout` (per-file git calls over a large tree time out).

Then report the validations run and any checks that could not be completed.
