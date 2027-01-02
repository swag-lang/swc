# Swag Scope Shared Viewer Backlog

This backlog covers contracts, behavior, coverage, and product boundaries shared by several
Swag Scope viewers. A capability owned by one viewer lives in its `app.scope.<viewer>.md` file;
window lifecycle and document management live in [app.scope.md](app.scope.md), while operating-system
integration belongs to [platform.portability.md](platform.portability.md). Reusable engine work remains in the owning standard-module backlog.

## Product boundaries and reference products

Most of the 29 file readers registered by `createViewerPluginRegistry` name a reference product in
their own backlog file. The references are feature inventories for local, read-only opening, reading,
navigation and inspection; the referenced product may also edit, synchronize or use cloud services.
Swag Scope is a read-only viewer: it will not create or edit publication content, notes, highlights
or annotations. Pre-authored EPUB Media Overlay audio is a reading feature; writing bookmarks into
the publication and text-to-speech are out of scope, not parity gaps or planned work. The proposed
resume position belongs to Swag's app-owned state; visual navigation aids do not change the book.
The market documentation was last checked on 2026-12-10. Current implementation details are in the
[application README](../apps/modules/swagscope/README.md).

The product gate applies to every viewer: one offline executable; all shipped decoders and viewers
implemented in Swag; no separately installed codec, renderer, helper binary or service; bounded
opening and scrolling; visible unsupported-content diagnostics. `app.scope.viewers.009` calls for
cold-open, first-content, adjacent-file and memory measurements on real licensed fixtures alongside
the named reference. `app.scope.viewers.014` covers clean-machine single-executable delivery.

The first priority is opening and reading large files in already registered formats. Reader
fidelity and common navigation follow, then advanced inspection and new format selectors.

## Reading-first delivery plan

Complete the formats already registered before adding more. A format counts as readable only when
its primary content opens in the intended order, navigation works, search or selection works where
meaningful, large or damaged input remains bounded, and unsupported content is named rather than
silently omitted. The [fixture matrix](../apps/modules/swagscope/tests/README.md)
records named and real-world variants; app.scope.viewers.009 tracks the remaining behavior and
performance checks per format. Implement every viewer and decoder in Swag without external viewer
libraries. Ship the built-in readers in one executable, with no separately installed codecs,
viewer packages, helper binaries, or network service required to open supported local files.

1. **Fast large-file reading.** Open a useful first viewport with bounded input and CPU work.
   Prioritize the [table viewer](app.scope.table.md#appscopetable001--keep-navigation-and-analysis-responsive-while-large-tables-index),
   [DOCX](app.scope.docx.md#appscopedocx011--present-the-first-page-of-a-large-docx-before-projecting-the-full-body)
   and [ODT](app.scope.odt.md#appscopeodt006--present-the-first-page-of-a-large-odt-before-projecting-the-full-body),
   and [EPUB](app.scope.epub.md#appscopeepub004--load-spine-items-and-their-resources-on-demand).
   Use the same qualification for PPTX, ODP/ODG, XLSX/ODS, PDF, archives, images,
   text, and traces. Measure cold first content, bytes read before it, peak memory, distant
   navigation and cancellation in app.scope.viewers.009.
2. **Document fidelity.** Compare real Word, Excel, PowerPoint, LibreOffice and PDF files on the
   same corpus under app.scope.viewers.009. Start with authored pages and repeated sections in
   [DOCX](app.scope.docx.md) and [ODT](app.scope.odt.md), saved worksheet geometry and charts in
   [XLSX](app.scope.xlsx.md) and [ODS](app.scope.ods.md), and masters and drawings in
   [PPTX](app.scope.pptx.md), [ODP](app.scope.odp.md), and [Draw](app.scope.odg.md). Keep the document ahead of its raw
   archive view. Include partial PDF rendering, bounded loading and explicit omissions in the
   comparison. [File Viewer Plus 7 documents and formats](https://fileviewerplus.com/support/supported_file_formats)
3. **PDF navigation, output and shared printing.** Extend the shared print path in
   app.scope.viewers.002 and make the listed components navigable in [PDF](app.scope.pdf.md). Use
   mixed text and scanned PDFs to establish search coverage before taking up OCR. Keep
   [EPUB](app.scope.epub.md) and [CBZ](app.scope.comic.md) spread layouts in their reader plans. [File Viewer Plus PDF controls](https://fileviewerplus.com/support/pdf_files),
   [scan and OCR workflow](https://fileviewerplus.com/whats_new)
4. **Formats that block opening.** Finish the ZIP integrity work and cover the remaining
   7z and RAR variants under [Archive](app.scope.archive.md). Track the supported variants
   of HEIF, AVIF, JPEG XL and camera RAW in [Image](app.scope.image.md). Files whose picture
   codec is unavailable can already open their playable audio in [Sound](app.scope.audio.md).
   [File Viewer Plus formats](https://fileviewerplus.com/file_types)
5. **Multi-file reading.** Extend multipage PDF and Office previews under app.scope.viewers.015.
   Compare folder search and preview navigation from the same directory and keep first-content
   latency, cancellation, keyboard use, Encre and Papier in the acceptance checks.
   [File Viewer Plus workspace](https://fileviewerplus.com/features), [folder search and previews](https://fileviewerplus.com/whats_new)

Additional format families are tracked by app.scope.viewers.022. Editing and batch conversion
are separate product capabilities.

## Entries

### app.scope.viewers.002 — Paginate additional Scope formats

- Tags: #feature #pdf #office
- Evidence: Print paginates PDF, source text, hexadecimal, XLSX and ODS worksheets, PPTX, ODP and ODG
  pages, DOCX, ODT, RTF, HTML, Markdown and subtitle cues, and pictures print at full resolution.
  EPUB, comics, tables, notebooks, binary reports and the other readers print only an image of the
  visible view (`viewerprinting.swg`). The Markdown projection reads up to 1 MiB of source, keeps
  formulas as source text and replaces images without embedded data by their alternative text.
  Subtitle printing uses at most 1 MiB and drops authored styling and annotations. PDF export stores
  raster pages. Workbook-authored print settings are app.scope.xlsx.028.
- Next: paginate EPUB, comics and tables, then the other readers that print their visible view. Qualify authored Word and Writer page settings,
  bounded local resources and print styles for HTML, and formula layout for Markdown.
- Done when: each of those viewers can preview and print a range spanning content beyond
  its current position, with the applicable actual-size and fit-to-page choices.
- Related: std.gui.030, platform.portability.086

### app.scope.viewers.003 — Per-file viewer state is incomplete or pixel-based

- Tags: #feature #ui
- Evidence: `ViewerReadingState` keeps logical positions for PDF, EPUB, HTML, comics, hexadecimal,
  presentations and drawings, sound, MIDI and video. Text, code, Markdown, DOCX, ODT, RTF, tables,
  notebooks and archives still use scroll pixels found by child-index paths. It records no active
  worksheet for XLSX or ODS. No command resets saved viewer preferences.
- Next: use stable logical positions where readers expose them. Keep per-viewer persisted fields
  explicit and preserve file identity and privacy checks.
- Done when: viewers with logical addresses recover them across reflow, obsolete identity cannot
  transfer state to a replacement, and one command resets the current viewer or all preferences.

### app.scope.viewers.004 — Long viewer operations have no common progress and cancellation contract

- Tags: #feature #refactor #design #robustness #concurrency
- Evidence: `Viewer.LifecycleApi.readLoadingProgress` names a phase for PDF, images, EPUB, comics,
  PPTX, ODP, ODG, MIDI, video and 3D models. The table, XLSX, ODS, DOCX, ODT, RTF, archive, sound,
  text, Markdown, binary, notebook, subtitle, trace, hex and font readers report none.
- Next: adopt progress for the long operations of the other readers, and define shared cancellation
  actions, partial-publication rules and terminal statuses for parsing, analysis and rendering.
- Done when: opening and analysis operations remain interruptible, replacement files retire old
  work promptly, the overlay names the current phase, and cancellation never becomes an error.
- Related: std.gui.pdf.029

### app.scope.viewers.005 — Add permission, append, and snapshot policies to automatic reload

- Tags: #feature #robustness
- Evidence: `ViewerFileWatch` uses native identity to detect replacement. A background probe
  distinguishes a regular file it cannot open for reading from a missing target. The current view
  remains usable through temporary loss of access, and polling reloads when the source returns.
  For a local UTF-8 log up to 1 MiB, the watcher can verify growth against a SHA-256 of every
  previous byte. Follow Log advances from the tail after a verified append. Scrolling away keeps
  the reading position on reload. A rewrite with a larger size remains ordinary growth.
- Next: let other viewers declare reload, append-following, or labelled snapshot behavior. Extend
  following beyond the fixed 1 MiB `AppendVerificationLimit` with a revision-aware streaming cursor.
- Done when: atomic replacement, append, truncation, deletion and permission loss are
  distinguished, reload preserves a valid logical position, and each reader states whether
  live following is supported.
- Related: app.scope.hexa.008

### app.scope.viewers.006 — File facts have no common host-wide inspection contract

- Tags: #feature #design #ui
- Evidence: the information sheet shows how the active viewer was offered. For a directly opened
  file, classification on the worker also captures the size and available timestamps. The sheet
  keeps those facts if the file disappears and avoids pairing a link's timestamp with its target's
  length. The information sheet can calculate, cancel and copy SHA-256 for a directly opened
  regular file. It checks the opened revision before publishing the digest. Copy File Properties
  copies the exact byte size and available UTC timestamps for the opened file or the filesystem
  item selected in Explorer's information sheet. The size and last modification fields can also
  be selected in the sheet with the pointer or arrow keys and copied as exact bytes or UTC time.
- Next: extend the selected Explorer item's read-only facts with its available item kind, link
  status and access state. Keep filesystem facts distinct from facts decoded from file content,
  and link viewer properties and warnings to the content they describe.
- Done when: selected-item facts can be inspected and copied without changing the item, unknown
  and unavailable facts are explicit, detection explains its evidence separately from decoding,
  hashing can be cancelled, and viewer properties link to source content.
- Related: app.scope.image.003

### app.scope.viewers.007 — Expose a semantic model for custom-painted viewers

- Tags: #feature #ui #a11y #audio #video
- Evidence: the hexadecimal grid, MIDI piano roll, image surface and font character map and details
  implement `Gui.Accessibility.ISource`. The sound waveform and the video surface do not.
- Next: add models and keyboard fixtures for waveforms and video overlays, then expose the models
  through the platform bridge in platform.portability.048.
- Done when: each viewer has an accessibility fixture, all actions are keyboard reachable,
  focus order is stable, animation and playback state are announced without flooding, and the
  shipped platform bridge exposes the same model.
- Related: platform.portability.048, app.scope.hexa.014

| Viewer surface | Semantic children and values | Keyboard operations to expose |
| --- | --- | --- |
| Audio waveform | Timeline with duration, playhead and selected interval. Give visible markers their names and times. | Seek, change the selected interval, move to a marker, play or pause, adjust volume. |
| Video surface | Graphic with title and frame dimensions, alongside a timeline, transport controls, and a named caption track when present. | Play or pause, seek or step a frame, adjust volume, select captions, enter or exit full screen. |

Expose visible children and keep the focused item addressable when it scrolls out of view. Derive
each child's identity from its logical address and its bounds from the current layout. Use the same
state and applicability as the named commands. Report focus, selection, and playback-state changes
immediately, and coalesce elapsed-time updates independently of painting.

### app.scope.viewers.008 — Viewer commands need consistent discovery and state

- Tags: #refactor #ui
- Evidence: Keyboard Shortcuts lists application commands and the named actions of the active viewer,
  and the command route resolves them with typed arguments. Some compact-menu, key and pointer
  actions still call the viewer operation directly, without the applicability of a named command.
- Next: align viewer-specific navigation keys and direct pointer actions with the named commands
  where they still call the underlying viewer operation.
- Done when: every non-pointer-only action can be found and invoked by name, and the lens,
  compact controls, menus, and key handlers share its applicability and presentation.
- Related: app.scope.hexa.016

### app.scope.viewers.009 — Complete the cross-viewer content and resource matrix

- Tags: #optim #test #robustness #a11y
- Evidence: the fixture matrix checks first-viewer selection and image decoding. The native Office
  journey checks visible content and navigation in Word, Excel, PowerPoint, Draw and PDF. On
  Linux Release at `677526a0fe`, three native journeys timed the open request through the first
  visible reader. The medians of 15 reopens per fixture were 74 ms for DOCX, 107 ms for XLSX,
  75 ms for PPTX and 76 ms for PDF. First opens across the journeys took 82 to 506 ms. One XLSX
  reopen took 1.26 seconds. This measures the window, classification and reader together under
  ordinary filesystem caching.
  The FileSamples `.erf` contains raw RGB bytes. An authentic Epson R-D1 sample from the
  format_parser corpus opened in Scope at 640 × 424 in a Linux Release run and decoded a
  12-bit 3040 × 2024 sensor mosaic. Its redistribution terms remain unverified. Raw.pixls.us
  catalog item 2680 has a separately recorded CC0 licence and checksum.
  [FileSamples mirror](https://github.com/Shin-Aska/image-extension-dataset/tree/501d37367cceafbeaa0aff739ec29cc1d8c1dd2f/files)
  [R-D1 test source](https://github.com/WeTransfer/format_parser/blob/c8c8661041c9e0698d0d2acc6516d87707844fa7/spec/fixtures/ERF/RAW_EPSON_RD1.ERF)
  [CC0 R-D1 manifest](https://github.com/ktnyt/Loupe/blob/b3ea98f53e691b2ed69101828942fe35662bdf46/docs/raw-sample-manifest.json)
- Next: start the large-file checks with CSV/TSV, PPTX and EPUB. Pair small and large inputs
  with the same first content, a far-end jump, and a replacement during opening or indexing.
  Map fixtures to content assertions, resource ceilings, interaction, accessibility, themes/DPI
  and visual states. Extend the cases to the other existing readers, including the redistributable
  R-D1 preview and sensor fixture. For DOCX, include generated and Word-authored input, supported
  and disclosed-unsupported fields, safe and rejected links, malformed package parts, bounded
  loading and replacement.
  Compare DOCX, XLSX, PPTX and PDF with File Viewer Plus 7 on matched inputs and machine.
  Measure cold/warm first content, cancellation, peak resident memory, and bytes read before
  first content. Keep decoder costs separate and establish absolute thresholds before gating.
- Done when: both themes exercise every registered viewer, licences and unsupported variants
  are recorded, and focused suites catch format-choice, resource, latency, accessibility, and
  cancellation regressions.

### app.scope.viewers.011 — Attacker-controlled decoders share the application process

- Tags: #feature #security #robustness
- Evidence: every registered viewer decodes in the process that owns the window, history, clipboard
  and user token, so read-only and offline do not contain a parser defect. Swag Scope for Linux
  x86-64 has a sandboxed QOI worker mode (`viewers/image/worker*.swg`) with integration tests, but
  the application never launches or supervises it.
- Next: supervise this worker from Scope and opt a bounded QOI preview into the isolated route.
  Verify cancellation and failure publication through the live reader.
- Done when: decoder crash, hang, resource exhaustion, and malformed output cannot terminate or
  corrupt the main window; the worker cannot open arbitrary paths, write, use the network, or spawn
  processes; results are versioned and size-checked; cancellation kills only the affected job; and
  failure leaves the file available through bounded hexadecimal inspection.
- Related: app.scope.viewers.004, app.scope.viewers.009, platform.portability.040,
  platform.portability.072

The host opens the source and grants reads by offset and length against that open file. It passes
the format hint, source length, and resource limits to the worker. Requests carry a protocol version
and a job ID. A render request names the page or frame, region, and maximum output dimensions.
The worker reports metadata, a bounded raster, or a typed outcome tied to that job ID.

Validate ranges, message sizes, dimensions, and pixel stride before allocating or publishing data.
Retire the job on cancellation, timeout, or process exit, and discard late messages. The worker
gets no window, clipboard, history, writable path, or ambient file authority. Require operating
system enforcement for file, network, subprocess, CPU, and memory limits before starting the
decoder. Exercise crash, timeout, cancellation, and invalid response handling with a test worker
and open one ordinary file through the real decoder before enabling it in the application.

### app.scope.viewers.013 — Recognize more media from a bounded file prefix

- Tags: #feature #audio #video #image
- Evidence: the picture, video and sound registries route distinctive signatures without a claimed
  extension. The video probe reads 4,096 bytes and covers Y4M, AVI, ISO-BMFF with a supported video
  track, Matroska and WebM, FLV, ASF, MXF, IVF, AV1 OBU, MPEG-4 Part 2, MPEG program and transport
  streams. Raw H.264, H.265 and Motion JPEG readers implement no signature probe, and metadata
  beyond the prefix is found only for claimed extensions.
- Next: compare the remaining extension-only variants, including metadata outside the prefix.
  Keep ambiguous input available through extension or manual selection.
- Done when: recognizable variants open through their offered viewer after renaming, and tests
  verify that still images, audio-only files, and unrelated text do not claim a video reader.
- Related: app.scope.image.001

### app.scope.viewers.014 — Verify the standalone Windows release

- Tags: #test #validate #windows #build
- Evidence: the [Windows artifact audit](../tools/apps/swagscope/audit-release.py) checks an otherwise
  empty staging directory and the PE imports. An x64 Release at `9e1c5ecd6b` passed it and opened
  the 26 readers then registered under Wine 10 without network. The registry now holds 29, and no
  release gate runs the audit.
- Next: repeat the audit and opening checks on clean offline Windows, including after a reboot,
  and wire the import and single-file checks into the release gate. Keep any parser worker
  as a mode of the same executable.
- Done when: one `swagscope.exe` with no adjacent payload opens representative fixtures for all
  registered viewers offline, including after a clean reboot; a release gate checks its
  import closure and installed-file manifest, and no reader calls an external decoder or service.
- Related: app.scope.viewers.009, app.scope.viewers.011

### app.scope.viewers.015 — Widen Explorer thumbnails past their size and page limits

- Tags: #feature #optim #ui #office #archive
- Evidence: every registered reader draws its own thumbnail in the chosen theme. Rich documents,
  presentations and workbooks above a package limit scaled to the machine (16 MiB at least) have
  none, nor do structured binary reports above a fixed 4 MiB and archives above a fixed 8 MiB. The
  archive thumbnail reads ZIP alone. The information sheet scrolls through the first four pages of
  a selected PDF of at most 128 MiB, while Office documents show one page.
- Next: draw archive thumbnails through the shared archive reader so TAR, 7z, RAR, CAB and ISO show
  their entries. Read the first page of an Office package without a whole-file limit, then give
  the scrollable preview an Office page provider.
- Done when: each format of a registered reader shows its content or a declared neutral preview,
  whatever the size of the file. First-visible-preview latency, cancellation, damaged-file fallback
  and both themes have focused coverage, and a multipage preview releases stale requests when the
  selected file changes.
- Related: app.scope.archive.015, app.scope.viewers.009

### app.scope.viewers.017 — Bound regular-expression search in viewer-owned content

- Tags: #feature #optim #security #robustness
- Evidence: `ViewerRegexSearch` or an explicit `RegExpSearchBudget` bounds file search, Explorer
  filtering, text documents, comparison, EPUB, HTML, subtitles and table column filters. A viewer
  without `reportRegexSearch` gets an expression compiled by `collectViewerMatches` with no compile
  limit and searched with no work or stack budget: table cells, XLSX and ODS, traces and PDF.
- Next: give that host route and `Gui.PdfView.collectTextMatches` the shared limits and statuses,
  then measure cancellation from the request through file I/O, engine shutdown and publication.
- Done when: each search path declares its memory, work, stack, and result limits. Replacement
  cancels obsolete queries within the measured latency, nonzero spans advance deterministically,
  and resource exhaustion has its own status.
- Related: app.scope.viewers.004, app.scope.viewers.009

### app.scope.viewers.020 — Bound sibling and retained container previews and expose member provenance

- Tags: #feature #security #memory #archive
- Evidence: Explorer composes a nested archive path and caps the number and extracted size of
  ancestors on each active route. The information sheet shows the member path, compression,
  exact sizes, stored range and checksum where available. ZIP, uncompressed TAR and standalone
  GZIP have source ranges. A member of TAR.GZ has no independent packed range or checksum.
  A shared per-window pool covers archive siblings, nested previews and navigation history. It
  reserves at most 32 temporary files, 512 MiB of scratch and 1 GiB of estimated in-flight decode
  work. Explorer reuses one indexed TAR.GZ revision of up to 16 MiB of expanded data within the
  same scratch budget. Device identity and version guard reuse, and clearing caches invalidates
  pending publication. Abandoned history branches release their reservations. Archive previews
  carry the immediate parent's open-file revision, logical path, member metadata and route
  budget into the information sheet and nested navigation. Preview extraction checks the listed
  revision before using source ranges. Binary bounds RIFF and RIFX records by the declared
  parent range. Its SCC records lead to the stored bytes, including when the preview decompresses
  those bytes. ICO and CUR entries expose source payload ranges after validating the directory.
  The reconstructed preview's size is a derived value without a source range.
- Next: qualify reconstructed Binary report assets and the remaining container families. Extend
  incremental TAR.GZ reads above the cache cap.
- Done when: sibling previews and history stay within the declared shared scratch and work
  budgets. Users can inspect the member's compression, source range and checksum where available,
  and extraction remains an explicit action using safe destination names.
- Related: app.scope.archive.001

### app.scope.viewers.021 — Explain partial, unsupported and damaged content consistently

- Tags: #refactor #robustness #ui
- Evidence: `FailureDiagnostic` gives the host a category and decoder detail for most readers.
  `RichDocumentPage` (DOCX, ODT, RTF, shortcuts), sound, code, binary and some subtitle paths still
  hand `services.failed` a plain string. Partial content in PDF, Office, RTF and notebooks uses
  viewer-specific surfaces.
- Next: adopt structured diagnostics in other readers and define partial and cancelled outcomes
  with locations where available. Let Open With show the claimed format, diagnostic and fallback.
- Done when: equivalent failures across documents, media and archives give consistent reason,
  location where known, and remaining choices without hiding recoverable content or changing
  the file. Fixture cases cover incomplete, unsupported, damaged and cancelled reads.
- Related: app.scope.viewers.004, app.scope.viewers.006, app.scope.viewers.009

### app.scope.viewers.022 — Qualify additional reader families with representative local files

- Tags: #feature #design #investigate #pdf #office
- Evidence: mail, XPS, DjVu, DICOM, Visio, Project and ASCII DXF files have only Text, Code, Archive
  or optional `Binary` reports, not dedicated reading surfaces. DWG and binary DXF have generic
  Binary and Hex fallbacks. File Viewer Plus lists mail, XPS and CAD among its families, and
  SumatraPDF reads XPS and DjVu. [File Viewer Plus format list](https://fileviewerplus.com/support/supported_file_formats), [SumatraPDF](https://github.com/sumatrapdfreader/sumatrapdf)
- Next: record for each family the useful read-only tasks and the parser, navigation, safety and
  fidelity requirements, and decide which gets a reader. Start with XPS: add fitted page
  navigation, local images and glyphs, and selectable text when Unicode text is available.
- Done when: each family has a documented route to a named reader backlog or a stated product
  boundary. Its examples identify primary content, navigation and inspectable omissions.
- Related: app.scope.viewers.009, app.scope.viewers.011

#### Qualification limits

Current `Binary` coverage and fixture provenance are in the
[fixture notes](../apps/modules/swagscope/tests/README.md#swag-scope-fixture-sources-and-licences).
XPS preview stops at filled polygons on the first two pages. DjVu inspection reads structure without
rendering pages; keep external files and indirect bundles outside the first slice. DICOM previews one
native monochrome Explicit VR Little Endian frame; keep headerless files, clinical workflows, patient
data and network retrieval outside. The `.mpp` schedule reader needs a redistributable specimen.
Keep binary DXF, DWG, external references, 3D and editing outside a first CAD slice. Mail excludes
account access, remote resources and active HTML; archived HTML resources belong to
[app.scope.html.004](app.scope.html.md).

Record each fixture's exact variant, licence, source or generation method and checksum. Keep
product parsing offline in Swag, and carry the byte limits and cancellation contract from
app.scope.viewers.011 into any reader work.

### app.scope.viewers.023 — Open flat and template OpenDocument files

- Tags: #feature #conformance #office
- Evidence: the ODF readers claim `.odt`, `.ods`, `.odp`, `.odg` and `.fodg`. Flat `.fodt`, `.fods` and
  `.fodp` files and `.ott`, `.ots`, `.otp` and `.otg` templates hold the same content, but no reader
  claims them. Draw already reads the flat form.
- Next: accept the template media types and suffixes in each reader, then share Draw's flat XML
  loading with the text, spreadsheet and presentation readers.
- Done when: a flat and a template fixture of each family open in the reader of their packaged form,
  with the same limits and with macros and external resources inert.

### app.scope.viewers.024 — Let the tests of the model view pass on a loaded machine

- Tags: #test #flaky #linux #3d
- Owner: the session "Release officielle GitHub", which changes the tests whose result depends on the load.
- Evidence: 11 tests tagged `integration.renderer.vulkan`, on Linux with the software driver, on one
  processor and a load of 11 to 25, gave 0 good runs of 20 on b49ca94cdc, from early images taken for
  the requested one and from short time limits in the tests. The short limits are now
  `Threading.waitUntil`, and `showModelFrame` and `awaitRequestedFrame` wait for a frame asked for
  after the change. The tagged tests have not been run since.
- Next: run the tests tagged `integration.renderer.vulkan` in release and safe beside other heavy
  programs (3 failed in safe before the change).
- Done when: the tests tagged `integration.renderer.vulkan` pass in both configurations beside four other heavy programs.

### app.scope.viewers.025 — One Wingdings mapping for all office viewers

- Tags: #bug #dedup #conformance #font #office
- Next: check the two tables against the font and keep one.
- Done when: DOCX, RTF and PPTX show the same glyph for every code, with a test.
- Evidence: `docx/symbols.swg` and `datas/codepages.bin` differ on 35 of the 55 codes DOCX maps.

### app.scope.viewers.026 — One DrawingML color and line resolver

- Tags: #bug #dedup #conformance #rendering #office
- Next: check against Office the tint color space and the `dot` pattern, then move the resolver to
  `viewers/package`.
- Done when: a slide shape, its chart and a worksheet shape resolve the same color and dash.
- Evidence: PPTX tints in linear light and XLSX in sRGB without `prstClr`, `scrgbClr` and `hslClr`;
  `dot` is [1,1] in PPTX and [1,3] in XLSX.

### app.scope.viewers.027 — One chart model for the office viewers

- Tags: #refactor #dedup #rendering #office
- Next: give PPTX and XLSX one `c:chartSpace` parser and model, starting with a shared axis step,
  then converge the painters.
- Done when: a chart fix is made once.
- Evidence: two engines exist and the 1/2/5 axis step is written three times, the trace timeline
  included.
- Related: app.scope.viewers.026

## Format coverage

`Today` uses **full** for a dedicated renderer, **structure** for a decoded `Binary` tree,
**signature** for identification and entropy only, **text** or **code** for those fallbacks, and
**none** for no format-specific interpretation beyond generic byte inspection. The owning backlog is linked from each unfinished row.

#### Text and documents

| Family | Extensions | Today | Missing | Entry |
| --- | --- | --- | --- | --- |
| Plain text | `.txt` | full, streamed | non-resident ranges | [app.scope.text.005](app.scope.text.md) |
| Key/value configuration | `.ini` `.cfg` `.conf` `.properties` `.env` | code and raw text, plus filtered section/key outline for `.ini` and `.properties` | additional suffixes, dialects and richer section navigation | [app.scope.config.002](app.scope.config.md) |
| Other encodings | UTF-16/32, Windows-1252 | full, detected and overridable | legacy encodings and diagnostics | [app.scope.text.004](app.scope.text.md) |
| Source code | registered extensions, common build/config names, and shebang scripts | full, lexer coloring, explained detection, symbol outline for ten languages | outlines for other languages, folding, overview | [app.scope.code.001](app.scope.code.md), [app.scope.code.002](app.scope.code.md), [app.scope.code.003](app.scope.code.md) |
| Markdown | `.md` `.markdown` | rendered and raw text with a filterable heading outline that follows the reading position | synchronized source, resource diagnostics | [app.scope.markdown.001](app.scope.markdown.md) |
| HTML | `.html` `.htm` `.xhtml` | rendered, code, and raw text | DOM/source/resource inspection; advanced engine layout | [app.scope.html.002](app.scope.html.md), [HTML roadmap](std.gui.html.md) |
| Archived HTML | `.mht` `.mhtml` | generic fallbacks | qualify a local page and embedded resources in the format matrix | [app.scope.viewers.009](app.scope.viewers.md), [app.scope.html.004](app.scope.html.md) |
| JSON and JSON Lines | `.json` `.jsonl` | Code with a foldable outline, source jumps and copied JSON Pointers for bounded strict JSON | tree filtering, pointer jumps into the tree, large and malformed inputs, JSON Lines, schema facts | [app.scope.json.001](app.scope.json.md) |
| XML | `.xml` `.xsd` `.xsl` `.xslt` | Code with a bounded namespace-aware UTF-8 element and attribute tree, source jumps, attribute values and copied names, values and paths | text, comments, CDATA and processing instructions, bounded path selection, large and damaged inputs | [app.scope.xml.001](app.scope.xml.md) |
| YAML | `.yaml` `.yml` | code and raw text | typed tree and paths | [app.scope.config.001](app.scope.config.md) |
| TOML | `.toml` | Code with bounded table and key paths, typed values, exact source ranges and source fallback | collection expansion, arrays of tables, additional scalar forms, diagnostics and schemas | [app.scope.config.001](app.scope.config.md) |
| Diff and patch | `.diff` `.patch` | Code with unified-patch highlighting, a filterable file and hunk outline and an alternate raw Text view | old and new line numbers, intraline and side-by-side views | [app.scope.diff.001](app.scope.diff.md) |
| Log | `.log` | streamed text, event list with severity groups, event, error and warning jumps, a zoomable timeline by severity, optional opening at the end and bounded live follow on UTF-8 logs | rotation, queries, fields, timelines across files | [app.scope.log.002](app.scope.log.md), [app.scope.log.003](app.scope.log.md), [app.scope.log.004](app.scope.log.md), [app.scope.log.005](app.scope.log.md) |
| Subtitles | `.srt` `.vtt` `.ass` `.ssa` `.lrc` `.sub` | searchable cue timeline, overlap markers, cue-aware copy/export with parser-loss counts, authored WebVTT IDs and timing settings | source/styled modes, media check | [app.scope.subtitle.002](app.scope.subtitle.md), [app.scope.subtitle.003](app.scope.subtitle.md) |
| Tabular text | `.csv` `.tsv` `.tab` | progressive opening, background row-window previews, stable sort on several columns, combined column filters, column layout, cell search and CSV, TSV and JSON Lines export, plus raw text | bounded decoding of unusually large records, cancellable column profiles and frequencies, dialect controls and declared column types | [app.scope.table.001](app.scope.table.md), [app.scope.table.002](app.scope.table.md) |
| PDF | `.pdf` | page rendering with bounded isolated transparency groups, axial and radial shadings with supported soft masks, and supported JBIG2 Huffman symbol dictionaries, bookmarks, page-label navigation, page rotation, facing pages, responsive page thumbnails in the outline, bounded page-range PNG export and markers for omitted content where bounds are known and cancellation on document close | opening without a full upfront copy, table selection, component navigation and layer toggles | [std.gui.pdf.002](std.gui.pdf.md), [std.gui.pdf.005](std.gui.pdf.md), [std.gui.pdf.014](std.gui.pdf.md), [app.scope.pdf.006](app.scope.pdf.md), [app.scope.pdf.009](app.scope.pdf.md), [std.gui.pdf.056](std.gui.pdf.md) |
| DOCX | `.docx`, `.docm`, `.dotx`, `.dotm` | inherited typography, styled headings/outline, paragraphs, tables, pictures, numbered/bulleted lists, default, first and even headers and footers, tracked body changes, referenced footnotes/endnotes, automatic footnote continuations at measured line breaks and across compatible authored page breaks, odd and even section starts, comments anchored to their ranges with replies, text boxes, shapes, groups, charts and wrapped pictures, nested tables, vertical merges across grid spans, equations and safe HTTP(S)/mailto hyperlinks | first-page loading of some long documents with notes or tables, multi-column sections, more complete page-number fields, tight wrapping, SmartArt and WordArt, finer equation layout | [app.scope.docx.001](app.scope.docx.md), [app.scope.docx.002](app.scope.docx.md), [app.scope.docx.003](app.scope.docx.md), [app.scope.docx.004](app.scope.docx.md), [app.scope.docx.011](app.scope.docx.md), [app.scope.docx.014](app.scope.docx.md) |
| XLSX | `.xlsx`, `.xlsm`, `.xltx`, `.xltm` | virtual sheets, authored geometry, row/column defaults, common styles, styled blank regions, frozen panes, displayed-value search, charts, pivot tables, filters, conditional formats, sparklines, validation lists, drawings and notes, worker-loaded package facts, active-sheet-first opening, bounded cross-sheet source ranges, saved rectangular print areas, repeated title rows, and supported paper orientation and margins | broader chart, drawing and worksheet fidelity, streaming large source XML parts | [app.scope.xlsx.001](app.scope.xlsx.md), [app.scope.xlsx.008](app.scope.xlsx.md), [app.scope.xlsx.028](app.scope.xlsx.md), [app.scope.xlsx.029](app.scope.xlsx.md) |
| PPTX | `.pptx`, `.ppsx`, `.pptm` | first visible slide before full deck decode, fitted slides, basic geometry with rotation and flips for supported shapes and text, nested groups, simple solid connectors, static tables with horizontal and vertical merges, bar/column/line/area/scatter/pie/doughnut charts with stacking, smoothing, theme colors, axes, legends and labels, cached column and line combos with separate value axes, supported label overrides per data point, inherited solid or stretched duotone theme backgrounds, picture, tiled, pattern and gradient backgrounds, inherited bullets and numbering, turned text, title list, slide gallery in the outline, text and notes modes, search across slides; VBA remains inert; legacy presentations and templates receive explicit rejection | table style families other than Medium 2 and legacy `hMerge`, complex grouped geometry, additional combo chart families, advanced chart label placement and text effects such as shadows and outlines, master ornaments and full-screen reading | [app.scope.pptx.002](app.scope.pptx.md), [app.scope.pptx.004](app.scope.pptx.md), [app.scope.pptx.006](app.scope.pptx.md), [app.scope.pptx.008](app.scope.pptx.md), [app.scope.pptx.009](app.scope.pptx.md), [app.scope.pptx.010](app.scope.pptx.md), [app.scope.pptx.013](app.scope.pptx.md) |
| ODT | `.odt` | styled prose, headings and outline, lists, simple tables, pictures, linked notes and comments, tracked changes and first pages shown while a long text is read | first rows of a very long leading table, authored pages and drawing anchors | [app.scope.odt.001](app.scope.odt.md), [app.scope.odt.003](app.scope.odt.md), [app.scope.odt.006](app.scope.odt.md) |
| ODG | `.odg` `.fodg` | fitted drawing pages, named outline, groups with absolute child bounds, rotated and sheared shapes, open and curved paths, polygons, partial ellipses, custom shapes with a saved path, straight, curved and multi-segment connectors, text frames, solid paint, raster pictures, visible layers and static masters | mixed page sizes, captions, measure lines, 3D scenes, bitmap backgrounds, shadows and exact font metrics | [app.scope.odg.001](app.scope.odg.md) |
| ODS | `.ods` | native sheets, saved formatted values and number styles, inherited cell paint, common geometry, charts, pictures, shapes, conditional formats, sparklines, validation lists, notes and displayed-value search | selected-sheet loading, remaining number styles and drawings and exact geometry | [app.scope.ods.001](app.scope.ods.md), [app.scope.ods.003](app.scope.ods.md), [app.scope.ods.004](app.scope.ods.md) |
| ODP | `.odp` | fitted slides, basic styles/masters, positioned text/pictures, tables, charts, custom shapes, outline levels, basic fitted bitmap backgrounds, title list, text and notes modes, search across slides | remaining background styles, posters, media and animations, master placeholders and lazy slides | [app.scope.odp.001](app.scope.odp.md), [app.scope.odp.003](app.scope.odp.md) |
| Legacy Office | `.doc` `.xls` `.ppt` | legacy signature, no document projection | container stream inventory and a separate reader decision | [app.scope.binary.016](app.scope.binary.md), [app.scope.viewers.022](app.scope.viewers.md) |
| EPUB | `.epub` | chapters, EPUB 2/3 contents, landmarks, footnote navigation, book/chapter search, flow and bounded pagination, resume and SMIL Media Overlay audio | fixed-layout spreads, active print-page labels, cue highlighting, lazy extraction, named bookmarks and declared accessibility | [app.scope.epub.001](app.scope.epub.md), [app.scope.epub.002](app.scope.epub.md), [app.scope.epub.004](app.scope.epub.md), [app.scope.epub.006](app.scope.epub.md) |
| Comic book | `.cbz` | natural-order single image pages, page jump, ComicInfo reading-direction default and revision-checked resume | spreads, continuous scroll and bookmarks | [app.scope.comic.001](app.scope.comic.md), [app.scope.comic.002](app.scope.comic.md) |
| RTF | `.rtf` | sheets with running texts, tables, lists, notes, comments and PNG/JPEG pictures | columns, positioned frames and drawn shapes | [app.scope.rtf.003](app.scope.rtf.md) |
| Mail | `.eml` `.emlx` `.msg` `.oft` `.tnef` `winmail.dat` | `.eml` and `.emlx` open as text with a Binary envelope and attachment report; Outlook messages and TNEF open in Binary with the same groups | attachment preview, HTML and RTF bodies, extended DIFAT messages | [app.scope.viewers.022](app.scope.viewers.md) |
| Notebook | `.ipynb` | ordered Markdown/code cells, plain text outputs/errors, bounded PNG/JPEG outputs and direct Markdown attachments, flat saved tables, heading outline, search of cells and outputs | metadata, complex saved tables and reference-style attachments | [app.scope.notebook.001](app.scope.notebook.md), [app.scope.notebook.003](app.scope.notebook.md) |
| reStructuredText, AsciiDoc | `.rst` `.adoc` | text | — | — |

#### Images

| Family | Extensions | Today | Missing | Entry |
| --- | --- | --- | --- | --- |
| Raster | `.bmp` `.gif` `.ico` `.jpg` `.png` `.qoi` `.tga` `.webp` | full | pixel, histogram, comparison, progressive huge-image tools | [app.scope.image.001](app.scope.image.md) |
| TIFF | `.tif` `.tiff` `.btf` `.tf8` | classic TIFF and BigTIFF strips, tiles and planes, old-style JPEG, with page selection | signed and 32-bit integer samples | [app.scope.viewers.009](app.scope.viewers.md) |
| Vector | `.svg` | rendered paths, gradients and supported text | — | — |
| Windows metafiles | `.wmf` `.emf` | placeable and plain WMF, EMF and EMF+ as vector drawings, with pens, brushes, paths, clipping, text and bitmaps | records without an exact drawing | [std.pixel.image.098](std.pixel.image.md) |
| Metadata | EXIF, ICC, XMP | PNG text and EXIF; JPEG/WebP ICC color space, PCS and `desc`/`mluc` names; namespace-qualified XMP title, creator, description, rights, subject, dates and creator tool | other ICC formats, other XMP schemas, color management | [app.scope.image.003](app.scope.image.md) |
| Apple icons | `.icns` | Every icon from 1 to 32 bits with its mask, ARGB, PNG and JPEG 2000 entries as sizes of one image | Dark and selected variants, writing | — |
| Netpbm | `.pnm` `.pbm` `.pgm` `.ppm` `.pam` `.pfm` | ASCII and packed bitmaps, integer grayscale and RGB up to 16 bits, PAM alpha, floating point PFM | multiple images in one stream | — |
| Legacy raster | `.pcx` `.ras` `.sun` `.sunras` `.xbm` `.wbmp` `.wbm` | PCX monochrome, palette and RGB, PCX monochrome and RGB or gray writing, raw and byte-run Sun raster, X10/X11 and WBMP type 0 monochrome | PCX DCX and CGA palette controls | — |
| SGI and X Window Dump | `.sgi` `.rgb` `.rgba` `.bw` `.xwd` | SGI raw and RLE grayscale, RGB and RGBA; XWD indexed and packed RGB ZPixmap | XWD XY pixmaps and DirectColor ramps | [app.scope.viewers.009](app.scope.viewers.md) |
| FITS | `.fits` `.fts` `.fit` `.fz` | Compatible primary and IMAGE HDU rasters, tiled Rice, GZIP, HCOMPRESS and PLIO, quantized floats, scale, offset and names, primary and tiled writing | Higher-dimensional data | [app.scope.viewers.009](app.scope.viewers.md) |
| MNG and JNG | `.mng` `.jng` | Full-canvas PNG and JNG frames, MNG-LC delays and loops, PNG and JPEG alpha, native MNG-LC and JNG writing | Object composition, partial frames and JNG with only 12-bit JPEG | [app.scope.viewers.009](app.scope.viewers.md) |
| XPM and PICON | `.xpm` `.picon` | XPM2 text and XPM3 C arrays, X11 colors and transparency | XPM1 | [app.scope.viewers.009](app.scope.viewers.md) |
| Brother embroidery | `.pes` `.pec` | Transparent stitch previews with thread changes and jump commands | Design editing and conversion | [app.scope.viewers.009](app.scope.viewers.md) |
| Macintosh QuickDraw | `.pict` `.pct` | PICT v2 full-frame RGB and RGBA component PackBits raster | Drawing commands, indexed pictures, PICT v1 and embedded JPEG | [app.scope.viewers.009](app.scope.viewers.md) |
| JPEG 2000 | `.jp2` `.j2k` `.j2c` `.jpc` `.jph` `.jhc` | Part 1 and high-throughput gray, RGB, CMYK, CIELab and sYCC 4:4:4, 4:2:2 or 4:2:0 with straight alpha, indexed palettes, all packet orders and progression changes, tile parts and 5/3 or 9/7 | Part 2 | [app.scope.viewers.009](app.scope.viewers.md) |
| JPEG XR | `.jxr` `.wdp` `.hdp` | Bilevel, grayscale, RGB, 4:2:0 and 4:2:2, spatial or frequency packets, separate or interleaved alpha, CMYK and independent components, packed RGB, integer and floating samples, integer, floating, and bilevel writing with 4:2:2 and 4:2:0, optional frequency packets and flexbit trimming | Image sequences and other encoding layouts | [app.scope.viewers.009](app.scope.viewers.md) |
| Seattle FilmWorks | `.sfw` | SFW94A embedded JPEG pictures | SFW93A and PWP albums | [app.scope.viewers.009](app.scope.viewers.md) |
| Kodak Photo CD | `.pcd` | Image Pac levels through 16Base, stored orientation and Photo CD Overview pages | 64Base | [app.scope.viewers.009](app.scope.viewers.md) |
| WordPerfect Graphics | `.wpg` | First indexed or RGB raster in WPG1 and WPG2 | Vector records and image transforms | [app.scope.viewers.009](app.scope.viewers.md) |
| HEIF | `.heic` `.heif` `.hif` `.hej2k` `.heics` `.heifs` | Native HEVC and AV1 stills, grids, overlays and identity-derived items, JPEG and JPEG 2000 items, 8- and 16-bit uncompressed gray, RGB and YCbCr with alpha, Deflate and zlib, thumbnails, PQ and HLG stills as linear light, clean apertures, rotation and mirroring. The image registry opens the first displayable image of supported HEVC sequences, and Video reads the track | HEVC writing | [std.video.056](std.video.md) |
| AVIF | `.avif` `.avifs` | SDR, PQ and HLG stills and image sequences of 8, 10 and 12 bits, RGB, YUV and monochrome, with alpha, grids and overlays. Palette writing of Gray8, Gray10, Gray12 and RGB8 | Transform-coded and alpha writing | [std.video.045](std.video.md) |
| JPEG XL | `.jxl` | Modular and VarDCT pictures and animations, up to 32-bit float samples, PQ, HLG, wide-gamut and CMYK colors, lossless palette, direct or animated writing of gray and RGB with alpha, EXIF, ICC and gamma, and the original JPEG of repacked files through `Jxl.reconstructJpeg` | VarDCT writing | [std.pixel.image.027](std.pixel.image.md) |
| Digital film | `.dpx` `.cin` | DPX single-element gray, RGB and alpha, and Cineon 4.5 interleaved gray and RGB | Multiple elements, DPX RLE and YCbCr, and Cineon line-interleaved or signed samples | [app.scope.viewers.009](app.scope.viewers.md) |
| High dynamic range | `.exr` `.hdr` `.rgbe` | EXR parts, layers, views, channels and levels as indexed images, Radiance RGBE in linear RGBF32 | EXR HTJ2K; Radiance XYZE | [Image codec backlog](std.pixel.image.md) |
| Wavefront rendered raster | `.rla` | Active window, grayscale or RGB with optional matte, unsigned integers through 16 bits and little-endian 32-bit floats | Auxiliary channels, additional images, field rendering and RPF validation | [app.scope.viewers.009](app.scope.viewers.md) |
| Layered | `.psd` `.psb` `.xcf` | PSD composite, layers and masks with their blend state, XCF v0 through v23 projection, RGB and gray through 32-bit integer or float, nested groups, masks, modern blends and supported clip modes | PSD spot channels and effect settings, and unsupported XCF floating selections and effects | [std.pixel.image.068](std.pixel.image.md), [app.scope.viewers.009](app.scope.viewers.md) |
| GPU textures | `.dds` `.ktx2` | indexed levels, layers, faces, slices and visible-first bounded thumbnails; BC, ETC2, EAC, ASTC and packed-pixel decode and owned compressed payloads | mip-chain upload and Basis Universal | [std.pixel.image.042](std.pixel.image.md), [std.pixel.image.073](std.pixel.image.md) |
| Camera RAW | `.crw` `.cr2` `.cr3` `.nef` `.nrw` `.arw` `.srf` `.sr2` `.raf` `.pef` `.erf` `.orf` `.rw2` `.rwl` `.srw` `.mrw` `.x3f` `.3fr` `.fff` `.iiq` `.dcr` `.kdc` `.dng` | embedded previews, calibrated DNG Bayer with uncompressed and lossless JPEG strips and tiles, companded Apple ProRAW LinearRaw development, and supported Sony, Nikon, Canon, Pentax, Epson, Olympus and Fujifilm sensor paths | additional sensor layouts and operations | [app.scope.image.010](app.scope.image.md) |

#### Audio and video

| Family | Extensions | Today | Missing | Entry |
| --- | --- | --- | --- | --- |
| WAV PCM and float | `.wav` | full, streamed | professional transport/analysis | [app.scope.audio.001](app.scope.audio.md) |
| Raw YUV4MPEG2 video | `.y4m` | full, silent, streamed by frame | the format carries no sound | — |
| Motion JPEG video | `.avi` `.mp4` `.m4v` `.mov` | full with supported container audio and generic chroma sampling | professional transport/inspection | [app.scope.video.001](app.scope.video.md) |
| Compressed audio | `.mp3` `.mp2` `.flac` `.aac` `.latm` `.loas` `.ac3` `.eac3` `.ec3` `.dts` `.dtshd` `.ogg` `.oga` `.opus` `.mka` `.wv` `.ape` | full, streamed | professional transport, DTS Express | [app.scope.audio.001](app.scope.audio.md), [std.audio.030](std.audio.md), [std.audio.024](std.audio.md) |
| Core Audio | `.caf` | full, streamed | iLBC, USAC and low-delay AAC packets, surround Opus, markers and loops | [std.audio.026](std.audio.md), [std.audio.027](std.audio.md) |
| AIFF and AIFF-C | `.aiff` `.aif` `.aifc` | full, streamed | block compression, markers and loops | [std.audio.026](std.audio.md) |
| MP4 and Matroska audio | `.m4a` `.m4b` `.mkv` `.webm` | `.m4a` / `.m4b` with any codec of the audio module, and any playable sound of a file whose picture is absent or unavailable | MP4 tags | [std.video.059](std.video.md), [app.scope.audio.008](app.scope.audio.md) |
| Video containers | `.mp4` `.mkv` `.webm` `.mov` `.avi` | AVI structure; others identified | ISO-BMFF and EBML trees | [app.scope.binary.011](app.scope.binary.md) |
| Video playback | `.avi` `.mp4` `.m4v` `.mov` `.3gp` `.f4v` `.mkv` `.webm` `.ts` `.m2ts` `.mts` `.mpg` `.mpeg` `.vob` `.m2v` `.ivf` `.obu` `.flv` `.wmv` `.asf` `.mxf` `.h264` `.hevc` `.mjpeg` | Motion JPEG, uncompressed AVI, H.264, H.265, VP9, AV1, MPEG-1, MPEG-2, MPEG-4 Part 2, VC-1, ProRes and DNxHD, plus VP8 and RV40 in supported Matroska/WebM paths; indexed MP4 frame rank, playback/raw PTS and authored sync status | professional transport/inspection, choice of a transport stream program | [app.scope.video.001](app.scope.video.md), [app.scope.video.002](app.scope.video.md), [app.scope.video.022](app.scope.video.md) |
| MIDI | `.mid` `.midi` | piano roll, playback and structure | loop and rate, event lanes, scalable timeline, optional score | [app.scope.midi.002](app.scope.midi.md), [app.scope.midi.014](app.scope.midi.md) |

#### 3D models

| Family | Extensions | Today | Missing | Entry |
| --- | --- | --- | --- | --- |
| Scenes and meshes | `.gltf` `.glb` `.obj` `.fbx` `.dae` `.zae` `.3ds` `.usd` `.usda` `.usdc` `.usdz` `.3mf` `.stl` `.ply` | rendered with camera, light and inspection modes, animation clips and thumbnails of triangle scenes | node tree and material facts, animation timeline, point cloud thumbnails | [app.scope.model.003](app.scope.model.md), [app.scope.model.007](app.scope.model.md), [app.scope.model.006](app.scope.model.md) |

#### Binaries, containers, and developer artifacts

| Family | Extensions | Today | Missing | Entry |
| --- | --- | --- | --- | --- |
| Windows images | `.exe` `.dll` `.sys` | structure | — | — |
| COFF and archives | `.obj` `.lib` `.a` | structure | — | — |
| ELF and Mach-O | `.so` `.elf` `.dylib` | structure | — | — |
| WebAssembly | `.wasm` | structure | — | — |
| RIFF | `.wav` `.avi` | structure | — | — |
| Swag chunk container | `.scc` | structure through `Core.Scc` | — | — |
| ZIP family | `.zip` `.jar` `.apk` `.vsix` | tree, stored/Deflate previews, bounded nested preview routes and cancellable per-entry ZIP verification with local header and data descriptor checks | member provenance, shared sibling/history budget and encrypted variants | [app.scope.viewers.020](app.scope.viewers.md), [app.scope.archive.002](app.scope.archive.md) |
| TAR and gzip | `.tar` `.gz` `.tgz` `.tar.gz` `.tar.zst` `.tzst` `.tar.bz2` `.tbz2` `.tar.xz` `.txz` `.deb` | listed and previewable through Archive, with CRC-32 validation of concatenated GZIP members; `.deb` lists its outer members only | repeated TAR.GZ member access and streaming of large compressed TAR | [app.scope.archive.003](app.scope.archive.md), [app.scope.archive.001](app.scope.archive.md) |
| Other archives | `.7z` `.rar` `.cab` `.cpio` `.iso` standalone `.zst` `.bz2` `.xz` | listed and previewable through Archive: 7z (LZMA, LZMA2, Deflate, bzip2, BCJ and delta filters), stored RAR4 and independent compressed RAR5 members, CAB (stored, MSZIP, LZX), ISO 9660 (Joliet, Rock Ridge), cpio, bare compressed streams; `.msi` stays binary identification | compressed RAR4, solid/multi-volume/encrypted RAR5, 7z PPMd/BCJ2/AES, Quantum CAB, El Torito, UDF | [app.scope.archive.012](app.scope.archive.md), [app.scope.archive.013](app.scope.archive.md), [app.scope.archive.005](app.scope.archive.md) |
| TrueType fonts | `.ttf` `.ttc` | specimen, collection-face selector, character map, glyph details with baseline and advance guides, and Unicode coverage | specimen metric guides, shaping inspection | [app.scope.font.006](app.scope.font.md), [app.scope.font.007](app.scope.font.md) |
| CFF and web fonts | `.otf` `.woff` `.woff2` | CFF/CFF2 OpenType specimen; WOFF1 specimen and routing | WOFF2 support | [std.truetype.002](std.truetype.md) |
| Program databases | `.pdb` | signature | MSF streams and CodeView match | [app.scope.binary.014](app.scope.binary.md) |
| Databases | `.sqlite` `.db` | SQLite header facts and bounded schema object catalogue with source offsets | catalogue overflow/UTF-16, DDL and bounded table browse | [app.scope.binary.012](app.scope.binary.md) |
| Certificates and keys | `.pem` `.der` `.crt` `.p12` | printable PEM as text; binary inspection otherwise | ASN.1 and X.509 decode | [app.scope.binary.013](app.scope.binary.md) |
| Managed code | `.class` `.dex` | signature | bounded class and method inventory | [app.scope.binary.017](app.scope.binary.md) |
| Performance traces | Chrome Trace Event `.json` / `.json.gz`, `.perfetto-trace`, `.pftrace` | timeline, event inspection, measured range analysis, scoped occurrence search, pinned and filtered tracks, frame timing diagnostics, counter charts with measured extrema, recorded links between tracks, and helper-backed native Perfetto import | standalone native import | [app.scope.trace.md](app.scope.trace.md) |
| Crash dumps | `.dmp` | none | — | — |
| Disk images | `.iso` `.vhd` | `.iso` through Archive; `.vhd` none | VHD, El Torito and UDF | [app.scope.archive.005](app.scope.archive.md) |
| Shortcuts | `.lnk` `.url` `.website` `.desktop` `.webloc` `.inetloc` `.fileloc` | reading page with target, launch settings and recorded origin; target opened in Scope or the browser | — | — |
| Unknown | any | size and entropy; signature only when recognized | — | — |

---
