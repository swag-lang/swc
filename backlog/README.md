# Backlog

The backlog lists unfinished work only. Remove an entry as soon as its outcome is complete,
invalid, or no longer wanted. Git is the history; do not keep completed entries, dated updates,
campaign logs, or summaries of shipped work here.

An entry may record a failed attempt only when it changes the next useful action. Keep that note
short and put it beside `Next:`. Do not preserve a sequence of experiments or validation results.

`repo.prompts.md` is the exception: it contains copy-pasteable prompts for long campaigns. Keep
campaign instructions and the current baseline needed to run them there; keep campaign results in
their proper reports and Git history.

## Domain files

Each domain has one `<scope>[.<subscope>...].md` file, named for where the work will be fixed.
Use the narrowest real owner. Examples include `std.truetype`, `std.pixel.image`,
`app.scope.midi`, and `std.gui.markdown`. Cross-cutting operating-system portability belongs
in [platform.portability.md](platform.portability.md).

Design specifications and images live in [docs/design/](../docs/design/README.md). Their
unfinished work follows the same domain file format as the rest of the backlog.

Everything about the compiler, `swc`, is in [std.compiler.md](std.compiler.md): its commands, its semantic
layer, its safety rules, its backends and its optimizer. Entries name `swc`, its commands and its sources only.


The table below is a navigation index, ordered by file name. Add or remove a row with its domain
file. Do not add status, dates, or progress summaries to the index.

| File | Area |
| --- | --- |
| [app.capture.md](app.capture.md) | Swag Capture |
| [app.scope.archive.md](app.scope.archive.md) | Swag Scope archive viewer |
| [app.scope.audio.md](app.scope.audio.md) | Swag Scope audio viewer |
| [app.scope.binary.md](app.scope.binary.md) | Swag Scope structured binary viewer |
| [app.scope.code.md](app.scope.code.md) | Swag Scope code viewer |
| [app.scope.comic.md](app.scope.comic.md) | Swag Scope comic book viewer |
| [app.scope.config.md](app.scope.config.md) | Swag Scope configuration viewer |
| [app.scope.diff.md](app.scope.diff.md) | Swag Scope diff viewer |
| [app.scope.diskusage.md](app.scope.diskusage.md) | Swag Scope disk usage viewer |
| [app.scope.docx.md](app.scope.docx.md) | Swag Scope DOCX viewer |
| [app.scope.epub.md](app.scope.epub.md) | Swag Scope EPUB viewer |
| [app.scope.files.md](app.scope.files.md) | Swag Scope instant file name index |
| [app.scope.font.md](app.scope.font.md) | Swag Scope font viewer |
| [app.scope.hexa.md](app.scope.hexa.md) | Swag Scope hexadecimal viewer |
| [app.scope.html.md](app.scope.html.md) | Swag Scope HTML viewer |
| [app.scope.image.md](app.scope.image.md) | Swag Scope image viewer |
| [app.scope.json.md](app.scope.json.md) | Swag Scope JSON viewer |
| [app.scope.log.md](app.scope.log.md) | Swag Scope log viewer |
| [app.scope.markdown.md](app.scope.markdown.md) | Swag Scope Markdown viewer |
| [app.scope.md](app.scope.md) | Swag Scope shell and document lifecycle |
| [app.scope.midi.md](app.scope.midi.md) | Swag Scope MIDI viewer |
| [app.scope.model.md](app.scope.model.md) | Swag Scope 3D model viewer |
| [app.scope.notebook.md](app.scope.notebook.md) | Swag Scope notebook viewer |
| [app.scope.odg.md](app.scope.odg.md) | Swag Scope OpenDocument Drawing viewer |
| [app.scope.odp.md](app.scope.odp.md) | Swag Scope ODP viewer |
| [app.scope.ods.md](app.scope.ods.md) | Swag Scope ODS viewer |
| [app.scope.odt.md](app.scope.odt.md) | Swag Scope ODT viewer |
| [app.scope.pdf.md](app.scope.pdf.md) | Swag Scope PDF viewer |
| [app.scope.pptx.md](app.scope.pptx.md) | Swag Scope PPTX viewer |
| [app.scope.rtf.md](app.scope.rtf.md) | Swag Scope RTF viewer |
| [app.scope.search.md](app.scope.search.md) | Swag Scope content search across files |
| [app.scope.subtitle.md](app.scope.subtitle.md) | Swag Scope subtitle viewer |
| [app.scope.table.md](app.scope.table.md) | Swag Scope table viewer |
| [app.scope.text.md](app.scope.text.md) | Swag Scope plain text viewer |
| [app.scope.trace.md](app.scope.trace.md) | Swag Scope performance trace viewer |
| [app.scope.video.md](app.scope.video.md) | Swag Scope video viewer |
| [app.scope.viewers.md](app.scope.viewers.md) | Contracts shared by Swag Scope viewers |
| [app.scope.xlsx.md](app.scope.xlsx.md) | Swag Scope XLSX viewer |
| [app.scope.xml.md](app.scope.xml.md) | Swag Scope XML viewer |
| [app.vault.md](app.vault.md) | Swag Vault |
| [design.gpu.md](design.gpu.md) | Portable compute, shader integration and GPU resource scheduling |
| [design.multiview.md](design.multiview.md) | Swag Scope tabs, split views, comparison and synchronized grids |
| [design.safety.md](design.safety.md) | Strict safety: the guarantee, its checkers and the migration of the workspaces |
| [design.silence.md](design.silence.md) | Silence charter migration: themes, controls, dialogs and applications in the Swag workspaces |
| [language.design.md](language.design.md) | Swag language and syntax |
| [language.parallelism.md](language.parallelism.md) | Native concurrency and parallelism |
| [platform.portability.md](platform.portability.md) | Operating-system ports and portable contracts |
| [repo.prompts.md](repo.prompts.md) | Prompts for long-running campaigns |
| [repo.tooling.md](repo.tooling.md) | Build and test tools |
| [runtime.allocator.md](runtime.allocator.md) | Runtime allocator |
| [std.assets.md](std.assets.md) | Asset pipeline in `std/prism`: streaming, packs and cooking |
| [std.audio.md](std.audio.md) | `std/audio` |
| [std.compiler.md](std.compiler.md) | `std/compiler` and `swc`, the Swag compiler |
| [std.core.md](std.core.md) | `std/core` |
| [std.gui.html.md](std.gui.html.md) | HTML engine in `std/gui` |
| [std.gui.markdown.md](std.gui.markdown.md) | Markdown engine in `std/gui` |
| [std.gui.md](std.gui.md) | `std/gui` |
| [std.gui.pdf.md](std.gui.pdf.md) | PDF engine and view in `std/gui` |
| [std.net.md](std.net.md) | `std/net` |
| [std.neural.md](std.neural.md) | `std/neural` local neural network inference |
| [std.pixel.image.md](std.pixel.image.md) | Image codecs and SVG decoding in `std/pixel` |
| [std.pixel.md](std.pixel.md) | `std/pixel` |
| [std.prism.animation.md](std.prism.animation.md) | Prism animation, deformation and crowds |
| [std.prism.atmosphere.md](std.prism.atmosphere.md) | Prism sky, atmosphere and clouds |
| [std.prism.frame.md](std.prism.frame.md) | Prism frame graph, RenderWorld, large worlds, scheduling and game engine integration |
| [std.prism.geometry.md](std.prism.geometry.md) | Prism virtualized geometry |
| [std.prism.gi.md](std.prism.gi.md) | Prism global illumination |
| [std.prism.gpu.md](std.prism.gpu.md) | Prism graphics backend and GPU abstraction |
| [std.prism.import.md](std.prism.import.md) | Prism scene import, reimport and asset cooking |
| [std.prism.materials.md](std.prism.materials.md) | Prism materials and transparency |
| [std.prism.md](std.prism.md) | Prism renderer, devices, scene, import, and backlog index |
| [std.prism.particles.md](std.prism.particles.md) | Prism particle simulation and rendering |
| [std.prism.postprocess.md](std.prism.postprocess.md) | Prism post-processing and display |
| [std.prism.shaders.md](std.prism.shaders.md) | Prism shaders, GPU compiler and pipeline preparation |
| [std.prism.shadows.md](std.prism.shadows.md) | Prism shadows and light shapes |
| [std.prism.streaming.md](std.prism.streaming.md) | Prism streaming and cooking |
| [std.prism.validation.md](std.prism.validation.md) | Prism validation and benchmarks |
| [std.screen.md](std.screen.md) | `std/screen` live acquisition |
| [std.softgpu.md](std.softgpu.md) | Deterministic software GPU (`Prism.SoftGpu`, in `std/prism`) |
| [std.truetype.md](std.truetype.md) | `std/truetype` |
| [std.video.md](std.video.md) | `std/video` |

## Entry format

Every entry has a stable file-scoped identifier. Never renumber or reuse an identifier. A deleted
identifier stays retired; a moved entry receives the next identifier in its destination file and
all live links are updated.

Keep the entry list in ascending order by numeric identifier. Append each new entry after the
last entry in its destination file, before any closing reference section. Use the highest number
ever issued for that file plus one, including retired numbers. Check Git history when allocating
an identifier, especially after removing entries. This applies to design campaigns too. Keep the
numbered campaign prompts in `repo.prompts.md` in ascending order and append new prompts at the end.

```markdown
### <scope>[.<subscope>...].NNN — Short unfinished outcome

- Tags: #nature #concern #domain
- Next: the smallest concrete action that moves the work forward
- Done when: an observable condition for deleting this entry
- Evidence: the current fact that makes the work necessary (when useful)
- Related: <other-scope>.NNN (when applicable)
```

Prefer one independently finishable outcome per entry. `Next:` must name an action, not a broad
wish. `Done when:` must say what observable result lets the entry disappear. Keep evidence to the
minimum needed to choose or execute that action. Put useful dependencies in `Related:`. Do not add
timestamps, status fields, completed milestones, validation logs, or free-standing progress
sections.

Search the whole backlog before adding an entry. Update an existing entry when the same work
changes direction. Delete it when it is done, disproved, or dropped. The former repository
backlog validator was retired with the Swag tool scripts; review numeric order, identifier
uniqueness, links, related entries, and this index against the contract above.

## Tags

Every entry starts with a `Tags:` line, so one subject can be gathered across all the domain files.
To list the headings of the entries that carry a tag:

```bash
grep -h -B2 '^- Tags:.*#dedup' backlog/*.md | grep '^###'
```

To require two tags:

```bash
awk '/^### /{h=$0} /^- Tags:/ && /#crash/ && /#windows/ {print h}' backlog/*.md
```

Use only the tags below, in the order of these tables. An entry may carry any number of them. Add a
tag to a table before using it, and only when it gathers entries that no existing tag and no file
name already gathers. Update the tags when the entry changes direction.

Nature of the work, at least one:

| Tag | Meaning |
| --- | --- |
| `#bug` | something behaves wrongly today (wrong result, wrong rendering, broken contract) |
| `#crash` | crash, memory fault, hang, deadlock or endless loop, together with `#bug` |
| `#feature` | a missing capability to add |
| `#optim` | speed, latency, throughput, memory or size to improve or measure for that purpose |
| `#refactor` | restructure without changing behavior (simplify, move ownership, clean up) |
| `#dedup` | the same algorithm or mechanism exists more than once, or should be shared |
| `#design` | a decision or a contract is still open (API shape, language rule, architecture choice) |
| `#test` | tests, fixtures, coverage, benchmarks or validation tooling to add or repair |
| `#flaky` | intermittent or load dependent failure |
| `#validate` | must be checked on real hardware, another OS, a reference product or real data |
| `#investigate` | an observation not explained yet; the first step is finding the cause |
| `#doc` | documentation |

Concerns, every one that applies:

| Tag | Meaning |
| --- | --- |
| `#conformance` | fidelity to a file format, standard or reference implementation |
| `#security` | untrusted input, resource limits, sandbox, credentials, trust decisions |
| `#safety` | the language safety guarantee, its checkers, memory safety |
| `#dataloss` | user data can be lost or corrupted |
| `#robustness` | error handling, recovery, cancellation, device loss, diagnostics of failures |
| `#memory` | memory footprint, allocations, budgets, leaks |
| `#concurrency` | threads, jobs, scheduling, races, atomics |
| `#gpu` | GPU work, shaders and Vulkan |
| `#simd` | vectorization, CPU kernels |
| `#ui` | what the user sees or does in an interface (interaction, layout, controls) |
| `#rendering` | pixels produced by a renderer, rasterizer, layout engine or viewer |
| `#i18n` | Unicode, text shaping, locale, languages, time zones |
| `#a11y` | accessibility |
| `#api` | public API of a module |
| `#language` | the Swag language itself, its syntax or semantics |
| `#startup` | startup or first-open latency |
| `#linux` | specific to Linux |
| `#windows` | specific to Windows |
| `#build` | build, packaging, distribution, tooling |

Subject domains, every one the entry is about:

| Tag | Meaning |
| --- | --- |
| `#audio` | sound, music, MIDI, speech |
| `#video` | video decoding, encoding, playback, recording |
| `#image` | raster images, SVG, image codecs, color processing |
| `#font` | fonts, glyphs, typography, text shaping |
| `#pdf` | PDF reading, writing, printing to PDF |
| `#html` | HTML, CSS, EPUB markup |
| `#markdown` | Markdown |
| `#office` | DOCX, XLSX, PPTX, OpenDocument, RTF |
| `#archive` | archives, compression formats, packs as containers |
| `#3d` | 3D scenes, models, materials, geometry, lighting |
| `#net` | networking, HTTP, downloads |
| `#compiler` | the swc compiler and its optimizer, backends, semantic layer |
| `#tooling` | developer tools (swc commands, diagnostics, formatter, editor and agent support, test runners) |
| `#streaming` | asset streaming, cooking, residency, caches |
