# PDF Backlog

This backlog covers the PDF family inside `std/gui`: the `Pdf` engine namespace under
`gui/src/controls/pdf` and the `PdfView` widget beside it.

PDF-specific evidence, investigations, and intended outcomes stay together here. Compiler issues belong in [compiler.frontend.md](compiler.frontend.md), [compiler.build.md](compiler.build.md),
[compiler.codegen.md](compiler.codegen.md), or [compiler.optimization.md](compiler.optimization.md). Language changes belong in
[language.design.md](language.design.md).
[README.md](README.md) has the whole layout.


## Entries

### std.gui.pdf.029 — A render cannot be cancelled or bounded in time

- Intent: `RenderOptions` bounds the output dimensions and pixel count and nothing else. A page
  with a pathological number of paths can take arbitrarily long. This concerns the headless
  callers — a batch export, a thumbnailer, a test — and, since the viewer decodes pages on a
  worker, the viewer itself: `PdfPageCache.abandonLoad` cannot stop a decode, only wait for it,
  so closing a document while the worker is inside `Reader.loadPage` blocks the GUI thread for
  what remains of that page. A historical measurement put the worst page of an external 90 MB,
  95-page scanned document with 1 073 images at 2.8 s through `Reader.loadPage`; that file is not
  in the stored corpus.
- Evidence: a first paint of a fitted vector map at 3 894 × 2 142 device pixels records
  18.7 million vertices and submits about 448 MB of vertices. At scrollable scales the same
  paint call builds every missing visible tile, and adopting finer geometry can invalidate
  the tiles just presented.
- Interactive zoom steps reuse the fitted raster and the resident tiles until the input
  settles. At the same window size on Wuppertal, median interactive paint time across
  30 steps fell from 1.19 s to 50 ms. The settled images after zooming in and out matched
  the preceding implementation byte for byte. The first exact frame at an uncached
  scale still took 1.18 s because it built all visible tiles in one paint call.
- Evidence: a Release probe prepared Wuppertal at two device pixels per point without
  an active painter. It resolved the shared clips first, then prepared disjoint items
  with one `FillPreparer` per job. Across six passes per variant, median item preparation
  took 388 ms with one job, 150 ms with four and 92 ms with eight. Including the serial
  clip stage, the one- and eight-job medians were 455 and 162 ms. CPU output at
  0.33 pixels per point matched byte for byte with one, four and eight jobs. This phase
  prepares fills and flattens strokes. The viewport still expands the strokes into render
  geometry while recording the tiles.
- Dense decoded pages can now use that parallel preparation before their first fitted
  paint. Wuppertal's fitted recording median fell from 799 to 676 ms across five alternating
  Windows runs. The tile cache keeps the previous zoom within its existing budget. Returning
  from fit to the same enlarged position dropped from 955 to 38 ms, with identical pixels.
- Native Windows now records and rasterizes uncached tiles and complete fitted snapshots of
  dense pages in a worker's offscreen OpenGL context. Across five alternating Wuppertal
  runs at 3 894 × 2 142 device pixels, the median longest window-thread paint turn fell
  from 928 to 14 ms for the first fitted image and from 648 to 15 ms at an uncached zoom.
  Complete images took 1.65 s and 1.41 s respectively, up from 1.41 s and 1.00 s.
  The fitted, enlarged, fitted-return, and enlarged-return captures matched byte for byte.
- The Windows worker now reuses a context that shares textures with the window. It crops the
  fitted image on the GPU and hands the fitted and tiled textures to the window after a fence.
  Five alternating Wuppertal runs at the same size put the median time to the first complete
  image at 1.245 s, down from 1.340 s, and the uncached zoom at 1.133 s, down from 1.216 s.
  The median longest window-thread turn went from 9.3 to 16.2 ms at startup and from 14.8 to
  7.9 ms at the uncached zoom. All four settled captures still matched byte for byte.
- With progressive tiles and nonblocking fences on the receiving context, the first sharp tile
  under the pointer appears in 387 ms and the complete uncached zoom in 982 ms, compared with
  1.34 s and 1.35 s in five alternating Wuppertal runs. The median longest window-thread turn
  rose from 9.6 to 29.8 ms during the partial updates.
- A Wuppertal trace attributed a 44.7 ms window turn to the timer that polled the shared
  fences. The worker now publishes GPU-complete textures, and the window only reads the
  completed count. Presenting the layered Windows bitmap can still dominate a turn.
- Next: give `decodePage` and the render loop the same cancellation signal, checked between
  content-stream operators and between items, and have `PdfPageCache` raise it instead of
  waiting. The Windows worker already publishes individual visible tiles, starting under the
  pointer, while the window uses the previous raster where the new tiles are still pending.
- Done when: a decode and a render both accept a cancellation signal and an optional work
  budget, report an interrupted result distinctly from a failed one, and closing a document
  never waits for a page. A maximized view of a dense vector page keeps processing
  input while it refines the visible tiles.
- Related: std.pixel.020, std.pixel.image.057

### std.gui.pdf.036 — One worker serializes visible-page decoding

- Evidence: `PdfPageCache` owns one `Swag.Task`, one worker `Pdf.Reader` and one pending page.
  Scrolling past a slow page leaves paper placeholders until that worker catches up. A Reader
  is single-threaded; another worker needs its own mapping, object index and resource caches.
- Next: compare a bounded two-worker cache with the current one on a named large scanned
  fixture (the historical 90 MB, 95-page, 1 073-image document is external and not in the stored
  corpus, whose largest file is 2.6 MB; a generated equivalent can be shared with
  std.gui.pdf.031), measuring scroll-to-visible-page latency and the extra reader storage. Preserve
  document-close and cancellation behavior while defining page priority and publication.
- Done when: the comparison establishes a bounded scheduling policy and improves visible-page
  latency on the same fixture without unbounded queues or stale-page publication.
- Related: std.gui.pdf.025, std.gui.pdf.029, std.gui.pdf.037

### std.gui.pdf.031 — Document parsing has no adversarial corpus or overall resource budget

- Evidence: the stored corpus stays below three megabytes per file. Generated tests cover
  cross-reference repair (a blunted `startxref`) and incremental updates
  (`pdf.document.swg`), and filter tests reject a truncated run-length stream. None
  carries a hostile fixture. There is no document-level adversarial matrix for cyclic page
  trees, contradictory lengths, declared-size attacks or very large scans. The parser has local
  depth limits but no overall memory or node budget.
- Next: build the listed malformed-document corpus and define an overall document resource budget
  and a large-scan accounting fixture.
- Done when: a malformed corpus covers truncation, cycles, contradictory lengths and
  declared-size attacks with the expected error for each, a large fixture measures the full-file
  snapshot separately from lazy trailer/page indexing, and the parser refuses to allocate past
  a stated budget.

### std.gui.pdf.017 — Read passive link annotations

- Implemented: `Reader.loadPageLinks` reads annotation bounds, URI strings and local destinations.
  Link bounds and destinations use displayed page coordinates, including CropBox and rotation.
  Direct and named destinations use the same resolver as outline entries.
- Evidence: the synthetic fixtures cover local `GoTo`, named destinations, URI base, page
  deletion and malformed actions. The PDFium comparisons check 121 links after content
  rewrites and 733 links in a metadata-only pass of the OpenMP reference. Actions remain data.
- Related: std.gui.pdf.003, app.scope.pdf.003

### std.gui.pdf.038 — PdfView has no facing-page layout

- Evidence: `PdfPageLayout` exposes Single and Continuous. `PdfView` already shares navigation,
  search, selection, and bounded page residency between them; it cannot place two pages per row.
- Next: add Facing and Continuous Facing through the existing layout and visible-range machinery,
  with an explicit cover-page rule that does not infer reading intent from page dimensions alone.
- Done when: both facing layouts preserve navigation, search, cross-page selection, and cache
  bounds; cover handling, unequal page sizes, gaps, and viewport resizing have regression coverage.
- Related: std.gui.pdf.039

### std.gui.pdf.039 — PdfView cannot fit a selected region to the viewport

- Evidence: `PdfZoomMode` (`controls/pdf/view.swg`) exposes FitPage, FitWidth, and Free; no
  operation derives zoom and scroll position from a selected page-space region.
- Next: define whether Fit Selection accepts text bounds, an explicit rectangle, or both, and
  implement it using the same page-to-viewport transforms as selection and search highlighting.
- Done when: fitting a nonempty region keeps it visible with defined padding, empty selection
  has a defined result, and selection spanning pages works in every supported layout.
- Related: std.gui.pdf.038

### std.gui.pdf.040 — PdfView cannot move a text caret or extend selection from the keyboard

- Evidence: the widget already supports pointer selection across pages, double-click word
  selection, Ctrl+A and Ctrl+C. Arrow keys scroll; they do not move a text caret or extend a
  selection. `pdfview.swg` protects cross-page pointer copy.
- Next: add keyboard movement and selection extension over the existing `PdfTextPosition` model,
  preserving pointer behavior and distinguishing text navigation from viewport scrolling.
- Done when: keyboard selection crosses words, lines, and pages, respects modifiers, reveals
  its caret, and survives lazy page loading with tests at the widget boundary.
- Related: std.gui.pdf.041

### std.gui.pdf.041 — PDF copy has no choice between logical and visual text order

- Evidence: `PdfView.selectedText` joins each selected page's indexed text with line feeds.
  There is one extraction order and no caller-selected copy mode.
- Next: define logical and visual copy orders against the retained glyph/source coordinates,
  including columns, bidirectional runs, and page boundaries, then expose the selected policy.
- Done when: both forms preserve their documented order on independent text fixtures and
  copying a selection retains its exact range across pages.
- Related: std.gui.pdf.040, std.gui.pdf.042

### std.gui.pdf.042 — PdfView has no reflow reading mode

- Evidence: `PdfView` paints positioned page items; zoom and page layout preserve the source
  geometry. Neither the widget nor its text index composes a reading surface whose lines wrap
  to the viewport width.
- Next: define a reading-order contract and the supported text subset before composing a reflow
  surface, retaining a route from reflowed text to its source page and selection coordinates.
- Done when: supported text reflows on resize without losing search or selection, unsupported
  structures have an explicit fallback, and multi-column fixtures protect the chosen order.
- Related: std.gui.pdf.041

### std.gui.pdf.037 — Resident-page memory accounting omits retained resources

- Evidence: `PdfResidentPage.measure` records only `page.memoryUsage()`. The resident entry
  also holds renderer textures, resolved fonts and a lazily built text index. Item accounting
  includes text and path storage but cannot account for those resident resources. An earlier
  eight-page observation reported 18 MB resident while eviction freed 34 MB.
- Next: define which owned and shared allocations the budget covers, account for resident
  resources without double-counting shared typefaces, and compare against measured eviction.
- Done when: decode, first paint, text indexing and zoom update the documented accounting,
  evictions respect that budget, and a measured corpus comparison states the remaining error.
- Related: std.pixel.027, std.gui.pdf.036

### std.gui.pdf.001 — Encrypted documents are refused, including the empty-password case

- Intent: `indexDocument` fails the whole document as soon as an `/Encrypt` entry or a standard
  security handler is seen. Files encrypted with an *empty* user password are rejected along with
  files requiring a password. The reader has no decryption path for either case.
- Next: implement standard-security-handler decryption with distinct empty-password,
  password-required, and malformed-document outcomes.
- Done when: the standard security handler is implemented for revisions 2 through 6 — RC4 40
  and 128 bit, AES-128 and AES-256 — strings and streams are decrypted per object with the correct
  key derivation, a document that opens with the empty user password opens silently, and one that
  needs a real password reports that distinctly from a malformed file so a caller can ask for it.
- Note: this is a decryption capability, not an authoring one. Never weaken, strip, or bypass a
  permission flag the file declares, and keep encryption *writing* out of scope.

### std.gui.pdf.002 — One unsupported construct loses the whole page

- Intent: `loadPage` fails as a unit. A single JBIG2 scan or one JPEG 2000 photograph anywhere in
  a content stream costs the caller the entire page, including the text and vectors that decoded
  perfectly. For a viewer that is the difference between a page with a gap in it and a page that
  will not display. Other unsupported constructs are silently ignored or substituted instead;
  those paths also need an explicit limitation record.
- Next: return safely decoded page items with per-item limitation records instead of discarding the
  whole page for unsupported content.
- Done when: a page decodes as far as it can, each construct it could not represent is
  recorded against the item that needed it with enough detail to name the feature, `Page` exposes
  those limitations to the caller, and a document-level failure is reserved for input that cannot
  be parsed at all.
- Note: the messages reach a user through Swag Scope's failure reporting, so they are user-facing
  English and must read as such.
- Related: std.gui.pdf.011, std.gui.pdf.012, std.gui.pdf.014, std.gui.pdf.015

### std.gui.pdf.010 — Text render modes other than fill and invisible are drawn filled

- Intent: `Tr` is stored and then only consulted to detect the invisible modes 3 and 7. Mode 1
  paints outlined text, mode 2 fills and strokes it, and modes 4 through 7 add the run to the clip
  path — the standard way to fill text with an image or a gradient. Modes 1, 2, 4, 5 and 6 are
  drawn as a plain fill; mode 7 paints nothing but also contributes no clip. Outlined display type
  therefore renders solid, and subsequent content ignores the missing text clip.
- The reader retains exact fill and stroke flags for all eight modes. The public Chromium
  `pdfium-text-render-mode.pdf` fixture covers the nonvertical standard Helvetica fill and stroke
  cases; glyph outlines use the PDF stroke color, width, cap, join and dash settings. A focused
  native test verifies that stroke-only text produces CPU pixels, and checks all mode flags.
  For substitute glyph outlines, the dash phase is converted from PDF text space to the
  1000-unit contour space; dash pattern entries remain ratios of the stroke width. A focused
  test compares identical 300 pt glyphs at phase 0 and 1 and requires a nonzero raster shift
  no larger than two pixels. The unscaled phase produces a five-pixel shift and fails.
  Other font programs and vertical runs keep the old filled fallback when their stroke cannot use
  that outline path. Modes 4–6 retain the old filled fallback, and mode 7 stays invisible; all four
  record that the text clip remains unapplied. Type3 clipping is not implemented. Authored text
  defaults to fill.
- At 1200 and 2400 px, the public fixture dimensions match PDFium. RGB MAE is 0.726 and 0.737
  levels (maximum channel difference 255); Swag takes 1.049 and 5.953 ms, versus PDFium's 1.198
  and 4.171 ms. The coarse 32 × 32 ink-presence check differs because the page contains only two
  small text runs.
- Saving and reloading preserves render modes 0–3, including stroke color, width, cap, join, and
  dash settings. A native roundtrip test checks fill, stroke, fill-and-stroke, and invisible text.
  Clipping modes still save using the reader's visible-fill or invisible fallback because text
  clips are not represented by the writer.
- Next: apply modes 4–7 glyph outlines to the clip, then support stroke painting for other font
  programs and vertical runs and preserve text clipping when saving.
- Done when: an item carries its render mode, stroke and fill-and-stroke modes paint with the
  stroke color and width, and the clipping modes contribute the run's outline to the clip.

### std.gui.pdf.019 — Text output cannot leave Windows-1252 and the fourteen standard faces

- Decoded text outside Windows-1252 can keep its horizontal CID TrueType program, glyph
  mapping and Unicode map when saved. This allows the FileSamples Wingdings and Symbol runs
  to be saved with the original font bytes and extracted characters.
- Horizontal CID TrueType fonts can also name a local Encoding CMap with one- and
  two-byte codes. The reader uses the physical code width for text and resolves CID
  addresses for glyphs and metrics. The writer preserves the original streams,
  CID map and code sequence. The Mozilla mixed document draws its 50 horizontal
  runs. Three source documents keep their PDFium and Swag rasters on save at
  600, 1200, and 2400 px. Inherited CMaps remain open.
- The reader places Identity-V runs and printable ASCII through UniGB-UTF16-V
  using CID vertical advances and origins. Vertical TJ adjustments, text bounds,
  selection and extraction follow the vertical baselines. Saving a page that
  still contains vertical runs reports an error before creating the destination.
  Other predefined vertical CMaps and general GB1 code coverage remain open.
- Authored text and edited runs still use Windows-1252 and the standard faces. The writer
  cannot author new runs in Greek, Cyrillic, Hebrew, CJK or emoji.
- Next: embed and subset TrueType/OpenType fonts with composite encoding and `ToUnicode` while
  retaining standard faces as the default.
- Done when: a TrueType or OpenType program can be embedded, subset to the glyphs used, with a
  Type0 composite font, an Identity-H encoding and a `/ToUnicode` map so the output stays
  searchable and copyable; the standard faces remain the default so a Latin document still carries
  no font program; and a character that cannot be represented is reported with enough context to
  name it.
- Related: std.gui.pdf.020, std.gui.pdf.021

### std.gui.pdf.025 — Decoding a page costs five times what MuPDF charges for it

- Evidence: a historical comparison with MuPDF 1.28.2 over the whole corpus, in release,
  alternated and best of three, measured `Reader.open` and `Reader.loadPage`, which are what
  [[Gui.PdfView]] runs. Opening the sixteen files cost 7.8 ms against 16.0 ms, the first page
  of each document about 2.4x MuPDF, and walking all 360 pages about 4.9x. A profile from that
  time put most of `decodePage` in the content parser, with images dominating (71% for 150
  draws) ahead of text (12% for 163 000 runs). The decoder has changed since.
- A first text-only scan of `sample3.pdf` now takes 1.62 ms on page 1 and 2.16 ms on page 13,
  down from 4.42 and 5.17 ms on one CPU. Search reads the character mappings and widths,
  and the full page finishes loading the embedded font program. Measure full page loading
  separately, since it still needs the outline data.
- Parser stream slices borrow the owned file snapshot for the reader lifetime. Inline images
  borrow only during decoding. The wide JPEG requests 1.43 MB less reallocation during load,
  and 900 inline images avoid 901 reallocations. Twelve rasters and five saved PDFs keep their
  bytes. Reader and editable-document lifetime tests overwrite their original inputs.
- Image, form and page consumers use a borrowed stream view when they need no owned
  buffer. The 3200 by 2200 unfiltered RGB control skips a 21.12 MB copy. Load CPU
  drops from 12.65 to 7.56 ms and total CPU from 26.60 to 20.45 ms, with identical
  pixels. PDFium takes 36.93 ms in the same one-core series.
- Repeated form XObjects reuse their decoded operator stream within a 4 MiB budget.
  Resources, transforms, and painting run for every placement. The 4,310-placement
  fixture loads in 21.07 instead of 33.90 ms of CPU time. At 1200 px, total time goes
  from 128.27 to 120.88 ms, against PDFium at 124.64 ms. Thirteen paired rasters match.
- Repeated small numeric Forms can also reuse their tokenized operators. The
  compact cache keeps each placement's graphics state and resource lookups.
  The 1200 px Form fixture loads in 19.48 instead of 22.70 ms of CPU time,
  against 34.25 ms for PDFium's load phase. At 2400 px, load drops from 22.09
  to 19.67 ms. Sixteen paired bitmaps and item counts match.
- Repeated `Do` names share the resolved XObject within a content stream's
  resources. The 3,000-placement control loads in 2.57 instead of 3.16 ms.
  The repeated stencil control loads in 2.98 instead of 3.37 ms. Ten rasters
  and extracted texts match.
- Next: rebaseline against MuPDF on a quiet machine by the same alternated method, then use
  accumulators inside `decodePage` to split image cost between the decode and the copy an
  image item takes (std.gui.pdf.026).
- Done when: the corpus decodes within twice MuPDF, measured the same way.
- Related: std.gui.pdf.026

### std.gui.pdf.030 — Corpus rendering has no fixed page goldens

- Evidence: `pdf.corpus.swg` renders pages and asserts `image.isValid()`. The two golden-tagged
  cases in `pdf.prepare.swg` compare prepared and unprepared renders of the same corpus page,
  so they prove preparation parity but also pass if both paths acquire the same rendering defect.
  The PDF corpus has no fixed page expectations spanning its document families.
- Intent: protect the decoded output against an independently reviewed stored image, including a
  regression that paints a valid page entirely black.
- Next: add independently reviewed fixed page goldens spanning the PDF corpus families and a
  valid-but-black-page regression.
- Done when: a representative page from each corpus family has a golden, the fixtures that
  exercise text, images, strokes and forms compare rendered output rather than model fields, and a
  round trip through the writer is judged on its rendered result.
- Related: std.gui.pdf.021

### std.gui.pdf.007 — A soft-masked text run takes one coverage for the whole run

- Intent: a graphics-state `/SMask` now reaches every mark, but a text run cannot take a coverage
  that varies across it: a run is drawn from the glyph atlas, which is the one texture the painter
  samples for it, so the mask is folded in as its mean over the run's box. That is exact for the
  uniform mask a faded layer uses and an approximation for a gradient crossing a line of text.
- Evidence: `maskItem` in `decode.swg` branches on the item kind — a path takes the coverage as an
  anchored texture brush, an image takes it in its own alpha channel, and only text averages it.
- Next: decide where the exact form belongs. Either the painter grows a second texture unit a text
  run can be modulated by, or a masked run is rasterized into an image item, which costs the run
  its resolution independence in the viewer.
- Done when: a gradient crossing a line of text darkens the letters it crosses rather than the
  whole run equally, or the entry is rewritten around a decision that says it may not.

### std.gui.pdf.003 — Annotation appearance streams are never drawn

- The reader paints direct `/AP/N` Form streams after page content and selects a state stream by
  `/AS` when `/N` is a state dictionary. The transformed appearance `/BBox` is fitted to `/Rect`,
  then page crop and rotation are applied. Invisible, hidden, and no-view annotations are skipped;
  invalid or absent appearances are not synthesized. Work is bounded to the first 128 page
  annotations.
- A native fixture checks a nonzero BBox origin, nonidentity Matrix, a state dictionary, and a
  hidden annotation. FileSamples `sample2.pdf` provides a public check: its pinned page has 17
  normal appearances, including direct streams and `/AS` state dictionaries. The first-page
  benchmark at 1200 px adds three path items and one text item; Swag takes 6.71 ms after the
  appearance pass versus 6.02 ms before, and PDFium takes 6.13 ms. Sampled ink counts are 154 for
  Swag and 165 for PDFium; the benchmark does not initialize PDFium's interactive form renderer.
- Saving flattens the decoded appearance items into page content; it does not preserve the
  annotation objects or their state.
- Next: cover `/NoRotate` and `/NoZoom`, appearance clips and optional-content groups, then retain
  annotation objects and appearance states when saving.
- Done when: the normal appearance stream of each annotation is drawn in annotation order
  after the page content, with its `/Rect` to `/BBox` mapping and `/Matrix` applied, hidden and
  no-view flags honoured, and annotations without an appearance stream skipped rather than
  synthesized.
- Note: draw appearances only. Never execute an `/AA`, an `/A` action, or embedded JavaScript.
- Related: std.gui.pdf.017

### std.gui.pdf.005 — Shading coverage is limited to selected direct shadings

- The reader paints direct axial shadings with linear Type 2 functions in DeviceGray, DeviceRGB,
  or DeviceCMYK. The current clip, shading bounding box, and endpoint extension delimit the paint.
  The writer emits the retained function and placement as PDF shading resources.
  PDFium renders eight classic and seven binary cross-reference round trips identically at three
  sizes, including affine placement, cropped pages, clips, and constant opacity.
- The direct CMYK Type 2 path applies all four output ranges and adds gradient stops at each
  ink-plus-black conversion crossover. Its focused fixture checks eight range clamps and three
  CMYK-to-RGB breakpoints; save and reload preserve the rendered pixel checksum.
- Concentric radial shadings with two extended endpoints and a linear Type 2 function reuse
  the gradient brush under axis-aligned uniform transforms. This also supplies coverage from
  32 luminosity masks in `perf_transparency_soft_masks.pdf`.
- The graphics-mask writer still flattens those masks to image alpha. On that public page,
  the 134,357-byte source saved to 957,573 bytes before radial support and to 976,699 bytes
  after. The two Flate RGB streams and the alpha-text mask are byte-identical across those
  saves. Only the previously empty luminosity mask gains nonzero samples. PDFium's mean RGB
  difference between the source and saved page at 2400 px is 1.175 levels and the corrected
  luminosity tile interiors differ by at most four levels. Retaining graphics mask groups
  with the shared JPEG would avoid this existing image expansion (std.gui.pdf.022).
- Next: evaluate sampled and stitching functions, support nonconcentric and unextended radial
  shadings, and reuse shading paint in patterns selected with `scn`. Support a soft mask on a
  shading mark in the renderer and writer.
- Done when: axial and radial shadings paint through the current clip with their supported functions,
  shading patterns fill paths, and an unsupported shading is reported per item.
- Related: std.gui.pdf.006

### std.gui.pdf.006 — Tiling pattern support is incomplete

- Intent: a type 1 pattern is a content stream tiled over a region — hatching in engineering
  drawings and texture fills in presentations. The reader paints only a bounded subset.
- `colorkeymask.pdf` paints one visible image cell through a colored tiling pattern.
  Invoking the same RGB image stream and color key under the original rectangular clip
  restores all 70 sampled ink positions in Swag. In PDFium, the direct invocation
  matches the pattern pixel for pixel at 2400 px, with a one-column alignment difference
  at 400 and 1200 px. The cell uses the initial page or Form coordinate system.
- `tiling_patterns_variations.pdf` exercises the supported colored subset: opaque single-rectangle
  cells with solid Gray, RGB, or CMYK fills, non-overlapping tiles, and axis-aligned positive
  transforms. Across five placements at 400, 800, 1200, and 2400 px, expansion matches the
  same-engine direct-rectangle raster pixel for pixel. PDFium's pattern raster matches its own
  expanded-rectangle reference at those sizes. Whole-page comparisons at 1200 and 2400 px agree
  on dimensions and sampled ink presence; Swag takes 3.52 and 12.49 ms, PDFium 2.63 and 9.28 ms.
  Painted cells are expanded under rectangular clips; unsupported cells remain on the existing
  fallback path.
- Next: support uncolored patterns and general cell content, then patterns with non-rectangular
  clips, overlap, or transforms outside the current axis-aligned subset.
- Done when: colored and uncolored tiling cells render through the shared content parser under
  the pattern matrix, preserve clipping and paint semantics, and agree with PDFium across public
  pattern fixtures.
- Related: std.gui.pdf.005

### std.gui.pdf.008 — Optional content is always drawn

- Intent: `BDC`, `BMC` and `EMC` fall through the content switch and `/OC` on an XObject is not
  read, so every optional content group is painted whatever its default configuration says. A
  drawing exported with construction layers off shows them on, and a multi-language artwork shows
  every language at once.
- Next: read the default optional-content configuration and apply visibility to marked content and
  `XObjects`.
- Done when: the catalog's `/OCProperties` default configuration decides which groups are
  visible, marked-content sections and XObjects belonging to a hidden group are skipped, and the
  group list is exposed so a caller can override the configuration.

### std.gui.pdf.011 — Type3 glyph coverage is partial

- Evidence: a colored `d0` glyph with a single fill is replayed through the content parser with
  its font matrix, text transform and inherited opacity. Glyph-space widths determine
  advance, and the original text remains available for search and selection.
- The public `type3_d0_alpha.pdf` page takes 4.38 instead of 51.95 ms of one-core CPU
  time at 2400 px, and 20.99 instead of 192.71 ms at 4800 px. PDFium takes 12.62 and
  65.52 ms in the same series. At 2400 px, all 5,760,000 pixels match Poppler and
  Ghostscript. PDFium and PDF.js render the colored glyph opaque. Swag inherits the
  nonstroking alpha in effect for the glyph, as for the other filled shapes on the page.
- A `d1` glyph with a single fill takes the current fill color. Flate stencil streams have a
  fixed inflate limit, and each validated stencil is parsed into reusable glyph geometry. The
  CPU renderer shares flattened outlines across placements at the same scale and orientation.
  The public Mozilla case draws 5,319 glyphs and its 2400 px mean RGB difference
  from PDFium falls from 31.63 to 2.65. Unclipped placements share the original
  outline. In the paired 2400 px series, load falls from 10.38 to 3.67 ms and
  the whole page takes 52.77 instead of 63.11 ms. PDFium takes 48.95 ms.
  The two Swag variants produce the same bitmap and saved PDF bytes.
- Next: cover general font matrices, more stream filters and glyphs using resources or multiple
  paint operations. Documents produced by older TeX toolchains often need bitmap glyphs.
- Done when: Type3 glyphs can use the supported content-stream operations under their own resources
  and font matrices, with the proper advance and color for both `d0` and `d1`.

### std.gui.pdf.012 — The `/Decode` array is not applied to a DCT image

- Evidence: direct, unmasked `DeviceCMYK` DCT images use the declared ink ranges before
  conversion to screen colours. The decoder handles subsampled four-component JPEG streams
  and a default-range stream survives saving with its original JPEG bytes. The 62-page check
  gains the public `cmykjpeg.pdf` page and improves the explicitly inverted stress page's
  mean RGB difference against PDFium from 20.40 to 12.49 channel levels. The other 60 pages
  have the same bitmap checksums in that comparison.
- Direct grayscale and RGB JPEGs also apply the declared component ranges before composition.
  The public mask page's mean RGB difference against PDFium drops from 8.64 to 1.25 levels.
  A large default JPEG soft mask loads in 16.29 ms, down from 24.15 ms, with the same raster.
- Direct grayscale and RGB DCT color keys now test the decoded JPEG samples before color
  mapping. The inverted grayscale fixture matches PDFium pixel for pixel. The partial-range
  RGB fixture's mean channel difference against PDFium drops from 62.31 to 0.47 levels.
- Composing the keyed RGB samples straight into RGBA reduces load on the large JPEG key
  fixture from 75.08 to 56.47 ms against the new key-aware reader, with identical Swag pixels.
- A resource name that resolves to `DeviceGray` or `DeviceRGB` uses the same range and color-key
  handling as its literal space. The progressive gray fixture takes 36.43 ms at 1200 px, down
  from 40.79 ms. Cached samples are scoped to the resource dictionary that resolved the name.
- RGB JPEGs with `ColorTransform 0` use the stored components as RGB when no Adobe APP14
  marker supplies the conversion. The 4:4:4 and 4:2:0 fixtures fall from about 90 to below
  0.4 levels of mean channel error against PDFium. The terminal DCT filter also reads its
  own parameters when another filter wraps it.
- CMYK masks and other DCT parameter values remain open. Direct CMYK refers to device colours
  without an ICC transform.
- Done when: each DCT image path honours `/Decode` with coverage for ranges, masks and
  colour spaces.
- Related: std.gui.pdf.002

- DeviceCMYK JPEGs apply the same ink mapping with a soft or stencil mask as without
  one. The external-mask identity case reduces mean RGB error against PDFium from
  59.36 to 4.63 byte levels. The fractional-range case reduces error from 26.32 to 7.71
  while keeping its original mask coverage. Four unrelated rasters retain their checksums.

### std.gui.pdf.014 — JBIG2 support needs additional region types

- Intent: `JBIG2Decode` is the modern successor to CCITT for scanned text, and is what recent
  scanner firmware and PDF optimizers emit.
- The decoder reads immediate generic MMR regions in bounded, sequential PDF streams.
  The public PDF.js `bitmap-mmr.pdf` matches all 159,600 decoded samples in PDFium.
  The 399 by 400 page differs by at most two channel levels on 105 rendered pixels.
  A three-region composition with unaligned offsets matches the reference raster exactly.
- Generic arithmetic template 0 shares the MQ decoder with JPEG 2000. It decodes packed
  context windows and batches identical decisions without changing the arithmetic state.
  Six images match the PDFium source samples. On the 8.4 MP stress file, the optimized
  1200 px result takes 23.82 ms of CPU time against 49.00 ms for PDFium. The two measured
  image sizes preserve the Swag bitmap bytes across the MQ change.
- Generic arithmetic templates 1 through 3 and striped pages also decode. The three
  template fixtures match 478,800 raw PDFium samples. The three stripe fixtures
  match their raw PDFium bitmaps, including an initially unknown page height.
- A compatible full-page region transfers its bitmap into the result. The 8.4 MP
  control takes 21.82 instead of 23.98 ms at 1200 px, and 38.86 instead of 41.72 ms
  at 2400 px, with unchanged pixels.
- Direct arithmetic template-zero dictionaries feed horizontal text regions with a
  top-left anchor. The public symbol page matches all 159,600 decoded PDFium pixels.
- Those dictionaries can come from a bounded `/JBIG2Globals` stream. The ISO 32000-1
  example with ASCIIHex globals matches all 3,432 PDFium pixels. Two shared-dictionary
  controls using direct and Flate global streams also match.
- Direct arithmetic template 2 dictionaries and bottom-left text placement now decode the
  public PDF.js `jbig2_symbol_offset.pdf` image. All 1,848 native samples match PDFium,
  including the final partial byte of every packed row. The focused test rejects eight
  unsupported dictionary or placement flag variants and keeps the remaining pixel budget intact.
- Local MMR pattern dictionaries and immediate MMR halftones with OR composition on white
  decode the public `bitmap-halftone-10bpp-mmr.pdf`. The 625-pattern atlas and ten Gray-code
  planes match all 159,600 decoded samples in PDFium and MuPDF. The page takes 1.81 ms
  against PDFium at 3.51 ms at 1200 px, and 6.19 against 16.14 ms at 2400 px.
  The original and skewed grid examples retain their complete JBIG2 streams on save.
- Next: add Huffman coding, refinements, arithmetic halftones and other halftone composition
  modes, template 1 and 3 dictionaries, and right-corner or transposed text placement.
- Done when: those procedures and regions with multiple dictionaries match independent
  samples in public PDFs.
- Related: std.gui.pdf.002, std.gui.pdf.015

### std.gui.pdf.015 — JPEG 2000 support needs more color layouts

- PDF image XObjects use the native Pixel decoder for grayscale and RGB JPEG 2000. It
  reads boxed and raw codestreams, straight embedded alpha, separate masks, and packets
  split across interleaved tile parts.
- Three formerly rejected public pages render at 1200 px. The PDFBox gray page takes
  4.20 ms against PDFium at 3.97 ms, the PDFBox RGB page takes 9.61 against 16.00 ms,
  and the PDF.js reset-probability page takes 2.98 against 1.98 ms. The decoded PDFBox
  images differ by at most one sample level from OpenJPEG and PDFium.
- Embedded alpha mode 2 restores straight colors using the declared matte or black. All
  eight decoded samples in the PDF.js fixture match PDF.js, and the rendered pixel centers
  differ by at most one level per channel.
- Four co-sampled eight-bit CMYK components decode with independent PDF soft masks.
  On the PDFBox reference, 369 of 2,440,044 source components differ from OpenJPEG
  by one level and the alpha array is identical. The DeviceCMYK to RGB conversion
  uses the same mapping as other Swag PDF ink planes and differs from PDFium.
- A synthetic ICCBased `/N 4` image follows the DeviceCMYK conversion path and preserves
  its decoded RGB pixels through save and reopen; the comparison covers all six pixels.
- SIMD inverse color transforms reduce the CMYK witness from 22.45 to 10.67 ms
  of CPU time against PDFium at 29.58 ms, with identical Swag pixels at 1200 px.
  Packed gray output lowers the public grayscale witness from 4.37 to 3.13 ms,
  against PDFium at 3.23 ms in that separate 1200 px series.
- Single-component Separation images can apply a Type 2 tint function into DeviceRGB.
  A sample lookup preserves the declared domain, range, and color key. The 3K tint
  fixture loads in 12.73 instead of 49.09 ms of CPU time. The 1200 px page takes
  21.75 ms against PDFium at 26.21 ms. Across the four tint fixtures, mean RGB
  error against PDFium falls to 0.0004 to 0.215 levels.
- Sampled Separation functions interpolate a bounded Type 0 table into
  DeviceRGB. The 1.84-megapixel control loads in 2.14 instead of 15.62 ms at
  1200 px and takes 5.91 ms total, against 12.78 ms in PDFium. Mean RGB error
  against PDFium falls from 99.325 to 0.022 levels. The controls cover Flate,
  inversion, color keys and declared encode and decode ranges.
- DeviceGray alternates use one byte per sample for the same Type 0 tables
  and for exponential Type 2 functions. The 1.84-megapixel gray control loads
  in 2.03 instead of 16.33 ms and takes 6.23 ms total at 1200 px, against
  13.35 ms in PDFium. Mean RGB error against PDFium falls to 0.028 levels.
- Separation images with DeviceGray or DeviceRGB alternates can evaluate bounded
  Type 4 arithmetic tint functions once per packed sample value. The public
  color-space page takes 20.72 instead of 22.41 ms at 1200 px, against 65.88 ms
  in PDFium. Its 560 by 360 decoded image matches all 604,800 RGB channel values
  in PDFium. General calculator operators and DeviceN remain open.
- Single-tile 8-bit JPEG 2000 can align independently sampled components
  to the reference grid, including a nonzero origin. A declared DeviceRGB or
  DeviceGray space selects the interpretation. The two-ink DeviceN control
  uses a bounded constant-zero tint expression with an RGB alternate.
  The four Mozilla images match PDF.js and the OpenJPEG component oracle.
  On save, the three device-space codestreams keep their bytes and the DeviceN
  image keeps its raster through RGB Flate. General DeviceN, custom ink profiles
  and other component layouts remain open.
- Related: std.gui.pdf.002.

- `Reader.renderPage` can opt in to reduced JPEG 2000 previews. The reader chooses
  the native resolution level from the placement's two device axes and caches up
  to 16 MiB and 256 previews. Ordinary page loading retains the original pixels.
  At 1200 px, `zoo1` takes 392.63 instead of 919.18 ms cold, against PDFium at
  345.88 ms. The same image placed four times takes 147.08 instead of 969.46 ms,
  against PDFium at 352.38 ms. PDFBox native controls and all three FileSamples
  keep their rasters with the new API. The benchmark generator pins the input.

### std.gui.pdf.018 — Expose XMP metadata

- `Document` reads page labels and preserves the Info values of `/CreationDate` and `/ModDate`
  as their original PDF text, including optional components and time zone notation. Six public
  documents retain their date values after saving, and 565 labels match PDFium on eight PDFs.
- `Reader.loadXmpPacket` reads the optional `/Metadata` stream without loading a page.
  `Document` preserves the packet bytes in classic and binary cross-reference saves,
  including source encodings and padding. The public controls and a Flate packet keep
  their decoded bytes and their PDFium rasters.
- Next: surface common Dublin Core fields.

### std.gui.pdf.020 — Pages cannot be merged, split, or reordered without being redrawn

- Intent: `Document` can add and remove whole `Page` values, but a page loaded from a reader has
  been decoded into items and can only be written back through the writer — which re-encodes its
  some text with a standard face and rewrites supported items through std.gui.pdf.021.
  Merging two documents and splitting one are the two most common things anyone does to a PDF, and
  neither can be done here without degrading the pages. There is also no insert-at-index and no
  reorder.
- Next: copy and renumber page object graphs without redrawing and add insert-at-index and reorder
  operations.
- Done when: a page can be copied from one document to another at the object level — its
  content streams, resources and font programs carried across unchanged and renumbered — a page
  can be inserted at a position and moved, and a merge of two files that this module can open
  produces pages byte-identical in content to their sources.
- Related: std.gui.pdf.019, std.gui.pdf.024

### std.gui.pdf.021 — Preserve fill rules, clipping, and text placements when saving

- Implemented: the writer emits even-odd fill operators and retains eligible embedded font codes
  and per-code `TJ` positions. Adjacent runs can share `BT`, `ET`, and `Tf`, with a `Tm` for each
  placement. `sample3.pdf` saves in 16.17 instead of 17.30 ms and uses 891 text blocks instead
  of 14,979. The comparison preserves 89 PDFium page rasters and 418,044 character positions.
- The writer encloses item clips in `q` and `Q`, with `W` or `W*` for the clipping rule. Adjacent
  items can share a clip. The repeated clip control saves in 1.07 instead of 2.35 ms. The
  public map at one pixel per point has 307 pixels that differ from its PDFium source raster,
  down from 46,640. The cumulative RGB error falls from 7,571,012 to 445 levels.
- The writer records constant fill and stroke alpha and the supported blend
  modes in page ExtGState resources. A mixed clipping, line, text, and image
  control with byte-aligned alpha matches PDFium at 1x, 2x, and 4x. On the
  public blend page, cumulative RGB error against the source falls from
  69,463,771 to 267,917 levels at 1x. The opaque controls keep their bytes.
- The reader applies line caps, joins, miter limits and dash patterns from
  ExtGState, including partial state changes. On the 5,000-stroke control,
  page load takes 15.08 instead of 15.66 ms. At 1x, cumulative RGB error
  against PDFium falls from 10,450,026 to 30,949 levels.
- Simple standard-font runs retain the source advances with character and word spacing
  or `TJ` adjustments. Three controls match their PDFium source rasters at three sizes.
  On the custom-width control, the largest saved glyph position error falls from
  0.828 to 0.000015 points.
- Pages without CID fonts can share their standard-font resource dictionary. The
  2,200-page label control shrinks from 953,328 to 894,002 bytes and keeps its rasters.
- Related: std.gui.pdf.019, std.gui.pdf.030

### std.gui.pdf.022 — Preserve encoded and natural-depth images

- Intent: preserve the original encoded samples and natural depth when the PDF can carry them.
  Retaining a source JPEG avoids expensive recompression, and an indexed image can use its palette.
- Evidence: shared image objects
  cut save time from 1,410 to 197 ms on eight pages using one photo. The output shrinks
  from 9.81 to 1.23 MB. PDFium renders every saved page identically. Opaque images
  skip compression of redundant soft masks.
- Evidence: one-bit gray streams
  cut save time from 125 to 51 ms on the PDF.js bilevel scan. The output renders
  identically through PDFium.
- Evidence: PNG Sub prediction
  brings the large smooth RGB case from 135 to 65 ms to save and cuts its size
  from 1.23 to 0.63 MB. The saved pages retain their PDFium rasters.
- Evidence: retained RGB JPEG streams
  cut the large public JPEG save from 588 to 0.58 ms and reduce the output from
  11.95 to 1.43 MB. Both public RGB JPEG pages render exactly as the originals
  through PDFium.
- Retaining a CMYK JPEG and its inverted ink ranges brings the public CMYK stress page
  from 223 to 0.20 ms to save and from 5.47 to 0.83 MB. PDFium renders the saved page
  byte for byte like the source.
- Retaining indexed Flate images and device palettes brings the public indexed fixture
  from 65.56 to 0.15 ms to save and from 355 to 275 kB. PDFium renders the saved page
  pixel for pixel like the source. Different palettes for equal packed samples keep distinct
  image objects.
- Gray and RGB JPEG streams with default or inverted component directions also survive saving.
  Three public-derived range variants save in 0.14–0.46 ms, down from 104–557 ms, with
  unchanged raw JPEG bytes and PDFium raster. A fourth case retains explicit interpolation.
- JPEGs with direct gray or RGB color keys retain their original compressed data and mask
  bounds. Three derived fixtures save in 0.18–0.46 ms, down from 175–572 ms. PDFium renders
  the stored JPEGs identically at scales 1 and 0.44, and differing keys remain distinct. A named
  RGB space with a color key also retains its JPEG, taking 0.62 ms to save instead of 358 ms.
- Newly authored opaque images with 2, 4, 16, or 256 colors use their exact palette when
  it pays to store one. Save CPU time falls by 39 to 49 percent on the four fixtures, and the
  encoded streams reconstruct the original RGB samples. The large photo keeps the same bytes
  and takes 367 ms of save CPU time with either writer.
- The writer transfers large newly compressed images and masks to the file flush. The large
  authored photo takes 364 ms of save CPU time, down from 377 ms in an interleaved tmpfs series.
  The seven measured PDFs have identical bytes.
- Sampling compressed rows can choose the Up predictor for images with vertically repeated
  samples. The large photo takes 322 ms of save CPU time, down from 377 ms, and its PDF shrinks
  from 11.95 to 11.41 MB. The column fixture takes 8.02 instead of 82.88 ms. The twelve
  compared files retain their PDFium rasters.
- A simple DCT stream with explicit `ColorTransform` retains its JPEG and metadata. The
  two keyed RGB fixtures save in 0.74 to 0.75 ms, down from 358 to 423 ms, with identical
  PDFium rasters at scales 1 and 0.44. Distinct transform, decode and interpolation
  settings keep separate image objects.
- A soft-masked RGB JPEG with fractional `/Decode` ranges and explicit `/ColorTransform 0`
  retains its DCT bytes, soft-mask bytes and `/Matte` through save and reload. The six decode
  bounds and disabled interpolation also survive, and the reopened decoded pixels match exactly.
  On a generated 2048-by-1024 color photo with a JPEG soft mask, one-core Release save CPU falls
  from a 383 ms median to 0.192 ms over 14 warmed writes. The output shrinks from 7.50 to 2.79 MB.
- Packed BGR rows use the Pixel channel shuffle and fully written sample buffers start
  uninitialized. The large photo takes 313 instead of 343 ms of encode CPU time. The
  progressive RGB control takes 108 instead of 115 ms to save. Twelve PDFs keep the same bytes.
- Simple JPEG images with grayscale JPEG soft masks retain both streams and their metadata.
  `sample1.pdf` saves in 1.48 instead of 50.34 ms and shrinks from 917 to 557 kB.
  A separate 4K case with a differently sized mask takes 0.68 instead of 171.38 ms.
  Four isolated image pages retain the same PDFium pixels at scales 1 and 0.44.
- Large image and mask sample streams can compress independent Deflate fragments on the
  runtime workers and write them in order. With two workers the large photo saves in
  193 instead of 309 ms of elapsed time and uses 343 instead of 309 ms of CPU time.
  Its file adds 357 bytes and peak save RSS rises by about 9 MiB. The progressive
  RGB image saves in 61 instead of 106 ms. The decoded samples and PDFium rasters match.
- Device images and soft masks can also retain a direct Flate stream in either object. The
  public soft-mask page saves in 0.66 instead of 58.18 ms. The resulting 2.31 MB preserves
  the source streams, while recompression produces 1.50 MB. PDFium produces identical
  rasters at scales 0.25, 0.44, 1, and 2. Derived JPEG/Flate pairs save in about 0.16 ms.
- Supported JPEG and Flate soft masks also retain `/Matte`. The isolated FileSamples
  photograph saves in 0.13 instead of 0.81 ms. Its twenty occurrences preserve the
  original encoded samples and matte. Five isolated fixtures have identical PDFium
  rasters at scales 0.25, 0.44, 1, and 2. A derived RGB case saves in 0.26 instead of
  7.13 ms and retains its 415 kB source representation, compared with 186 kB after
  recompression.
- Large Up-predicted image streams use a faster Deflate match search when four sampled row
  bands predict comparable compression. The photo takes 246 instead of 304 ms of save CPU
  time with one worker and 158 instead of 191 ms elapsed with two. The file grows by
  about 0.4 percent. The three changed documents keep identical image samples and PDFium
  rasters. The compared grayscale, Flate and retained JPEG files keep their bytes.
- Page operator streams of at least 16 KiB use a shorter Deflate search. Save CPU falls
  from 56.83 to 47.89 ms on the thin-line page and from 46.18 to 34.59 ms on the
  forms page. All 76 rewritten corpus documents preserve their decompressed operators.
  The largest file growth is 1.80 percent. Nine timed cases keep their PDFium rasters.
  Streams with at least 512 KiB of generated operators use level 3 on path-only pages
  and level 4 on mixed pages. Across 15 Release saves on five path-heavy public PDFs,
  level 3 reduces median encode CPU by 14–23 percent against level 4: operators 26.510
  to 21.995 ms, polygons 46.537 to 40.112 ms, map 29.606 to 22.933 ms, hairlines
  32.217 to 27.580 ms, and graphics states 38.832 to 30.096 ms. Files grow 2.35–7.68
  percent. The decompressed operators match and PDFium renders all five outputs
  pixel-identically at scale 0.2. Mixed `pdfbox-survey.pdf` keeps level 4 and its
  output size (126,868 bytes) is unchanged.
- Path-only operator streams from 512 KiB to 1 MiB use Deflate level 2. In an
  18-PDF survey, three pages switch: operators, curves and map use 13.9, 18.6
  and 24.1 percent less save CPU for 1.69, 2.50 and 1.32 percent larger files.
  The other 13 successful outputs remain byte-identical; all 40 nonempty page
  streams decompress identically. PDFium pixels match at 1200 and 2400 px for
  all three changed outputs, and Swag CRCs match. Hairlines stay at level 3
  after a level 2 trial grew their output by 11.7 percent.
- Filled, unstroked paths omit an explicit final line to the contour start when
  `h` supplies the same closing edge. On the operators and polygons PDFs this
  removes 6,357 and 12,000 lines, reduces output size by 7.45 and 8.07 percent,
  and reduces encode CPU by 9.04 and 9.67 percent (13 paired Release runs x3).
  Decompressed streams otherwise match; Swag and PDFium rasters stay pixel-exact.
  Map, hairline and graphics-state controls remain exact with 0.28-1.5 percent
  CPU variation.
- The writer emits single-digit font resource names directly. Save CPU falls from 23.29
  to 18.37 ms on `sample3.pdf` and from 48.25 to 40.89 ms on the AGG curve document.
  All eight timed documents retain their complete PDF bytes.
- Canonical CMYK JPEGs retain their original streams and external grayscale masks.
  An implicit-range control saves in 0.71 instead of 127.56 ms of CPU time and shrinks
  from 2.96 to 1.36 MB. A mixed-inversion case with a JPEG mask takes 0.34 instead of
  168.42 ms. Three controls preserve source dictionaries, streams and PDFium rasters.
- Packed alpha scans stop testing grayscale after finding color, then one packed pass
  extracts RGB and alpha rows. The 4K opaque RGBA photograph saves in 255.28 instead of
  284.85 ms with the scan alone. A follow-up against that scan brings the partially
  transparent photograph from 293.38 to 261.14 ms. Six files and their PDFium rasters
  retain the same bytes across both changes.
- Authored gray and RGB images preserve native 16-bit words in PDF byte order. Alpha
  uses its own 16-bit mask when needed. Floating-point inputs convert to normalized
  16-bit samples after undoing premultiplication. Seven reference images preserve
  their expected sample planes and PDFium rasters, including the public 900 by 1160
  RGB16 control. Seven existing eight-bit outputs retain identical PDF bytes.
- Packed Gray8 and GrayAlpha8 rows classify samples and write PDF bilevel bytes directly.
  The public-derived monochrome scan saves in 8.82 instead of 29.16 ms. The same kind
  of scan with alpha takes 19.68 instead of 41.82 ms. A gray scan with alpha goes
  from 172.12 to 153.23 ms. Each eight-file comparison retains the PDF bytes and rasters.
- Explicit default or inverted device Decode ranges can retain unwrapped Flate and
  CCITT streams up to eight bits per sample. CPU save time on the two-bit gray control
  falls from 27.21 to 0.096 ms, and the RGB image with a soft mask takes 0.293 instead
  of 100.18 ms. Four sources retain their dictionaries, payloads and PDFium rasters.
- Opaque eight-bit Gray and RGB JPEG 2000 can retain their codestream and interpolation
  setting. The two PDFBox images save in 0.088 and 0.084 ms of CPU time, down from 3.50
  and 9.73 ms. Four sources preserve their dictionaries, codestreams, and PDFium rasters.
  Two synthetic gradient codestreams retain their original file sizes. Recomposing those
  gradients as Flate produced files about 0.21 and 0.51 MB smaller.
- Direct opaque one-bit JBIG2 can retain its original stream and declared sample
  direction. The public codec fixture saves in 0.111 instead of 10.34 ms of CPU time
  and shrinks from 31,895 to 9,978 bytes. Five retained samples, dictionaries, and
  PDFium rasters match. A 23 by 23 fixture grows by 41 bytes against Flate.
- Stroke styles write their operands directly and keep the active page state while it
  remains valid. Direct emission lowers thin-line save CPU from 49.24 to 34.98 ms.
  A follow-up against that writer saves in 30.17 instead of 33.48 ms and loads in
  19.57 instead of 24.68 ms. Effective stroke events and eight PDFium rasters match.
- Sixteen-bit image rows and masks can use PNG Up with their original sample depth.
  The public RGB16 case takes 40.39 instead of 108.77 ms of save CPU time and
  shrinks from 1.47 to 1.13 MB with identical decoded samples and PDFium pixels.
  The writer expands the owned buffer in place for row tags. The large RGB8
  photograph takes 234.75 instead of 251.24 ms and peak RSS falls from 137 to
  104 MiB in that comparison. Seven outputs keep their PDF bytes.
- Sixteen-bit Up rows test a stronger Deflate search on sampled bands. The public
  RGB16 output shrinks from 1.13 to 1.04 MB and its Inflate CPU time falls
  from 12.07 to 8.27 ms. Save CPU rises from 40.96 to 42.13 ms. Sub rows also
  write into their owned buffer. The large RGB8 Sub photo retains its PDF bytes
  and saves with about 34 MiB less peak RSS.
- Direct unmasked Gray and RGB JPEGs retain fractional decode bounds and source bytes.
  The public-derived large RGB case saves in 0.503 instead of 429.47 ms of CPU time
  and shrinks from 14.37 to 1.43 MB. Four sources preserve exact PDFium pixels at
  scales 0.25, 0.44, and 1. Distinct bounds and explicit interpolation stay separate.
- Pages with no items omit the optional content stream. Saving 2,200 blank pages
  takes 0.61 instead of 11.13 ms and writes 262,139 instead of 526,139 bytes.
  In the in-memory comparison, Swag encodes in 0.66 ms and PDFium generates
  and saves in 2.62 ms. A mixed document preserves page labels, links, nonempty
  content streams and the five PDFium rasters.
- Page dictionaries, references, and stream lengths emit their decimal tokens directly.
  Saving 2,200 pages containing four lines takes 23.39 instead of 30.10 ms of CPU
  time. Eight files retain their bytes and pypdf verifies 4,533 pages and streams.
  The writer also defers image checksums until distinct owners need comparison.
  The large fractional-range JPEG takes 0.21 instead of 0.31 ms to save. Five
  JPEG files retain their bytes and PDFium rasters.
- Gray Flate soft masks also retain native 1-, 2-, 4- and 16-bit streams. The
  wide PNG-predicted case saves in 0.045 instead of 18.57 ms and shrinks
  from 184,703 to 104,026 bytes. A JPEG paired with a wide mask saves in
  0.030 instead of 8.39 ms. Thirty paired PDFium renders retain exact pixels
  including `/Matte`. The retained two- and four-bit examples stay near
  their source sizes of 82 to 84 kB. Recompression produces 27 to 28 kB.
- The writer reuses formatted media boxes across consecutive pages. Saving
  50,000 pages takes 11.92 instead of 16.33 ms. The 2,200-page controls take
  0.42 instead of 0.59 ms for one size and 0.48 instead of 0.60 ms for
  alternating sizes. The six output files keep their bytes.
- Repeated image placements share one XObject name per page and write their
  `Do` instructions directly. On the repeated-image control, 3,000 draws
  target the same images, save takes 2.87 instead of 4.14 ms, and output
  falls from 55,839 to 31,955 bytes with the same PDFium raster.
- Image deduplication groups candidates by payload size before computing checksums.
  An image catalogue saves in 0.64 instead of 0.76 ms of CPU time. The editable
  repeated-image case saves in 10.07 instead of 12.63 ms. Eight compared PDFs
  retain their bytes. Equal-size streams with different pixel formats stay separate.
- Coordinate decimals emit fractional digits in pairs. A vector control saves in
  13.49 instead of 13.81 ms, and eight PDFs retain their bytes. Preformatted byte
  color components take the thin-line fixture from 30.66 to 29.61 ms, with
  all 256 channel values and nine PDFs byte-identical. Adjacent text runs reuse
  the nonstroking color. In its paired series, `sample3.pdf` saves in 16.43
  instead of 17.58 ms. Nine PDFium rasters, text and character positions match.
- Eligible one-bit Flate stencils keep their encoded samples, decode ranges, and
  predictor settings. Each placement restores its own fill color. The public
  700-placement page saves in about 1.5 instead of 47.25 ms of CPU time. Six
  distinct codestreams and shared resource names reduce the output from 464,995
  to 20,199 bytes. The source and rewritten PDFium rasters match at three scales.
  Constant alpha and blend modes can retain the same stencils through ExtGState.
  The 700-placement transparency control takes 1.43 instead of 32.67 ms to save
  and falls from 318,577 to 20,894 bytes. Its six Flate streams and the PDFium
  source raster at three scales match. Graphical soft masks keep their rendered coverage.
- Three batches of two saves on CPU 2 compare Swag `Document.encode()` with PDFium
  `FPDF_SaveAsCopy` on pinned public PDFs after the December 4 master sync. On `pdfbox-jpeg.pdf`, Swag takes 0.030 ms and
  writes 41,127 bytes; PDFium takes 0.075 ms and writes 41,187 bytes. Both outputs reopen
  with one page. On `perf_paths_operators.pdf`, PDFium writes 243,034 bytes, the input
  size, in 0.070 ms; Swag rebuilds the model into 349,966 bytes in 21.995 ms, and both
  outputs reopen with one page. This measures the respective API paths, not equal amounts
  of work: PDFium copies existing source objects while Swag decodes and rewrites them.
  The Python `FPDF_FILEWRITE` callback to a byte array versus a `memfd` shifts measured CPU by
  0.015 ms on `pdfbox-jpeg.pdf` (0.091 vs 0.106 ms) and 0.008 ms on the operator fixture
  (0.065 vs 0.073 ms), a material share of small-PDF save time.
- Next: retain fractional JPEG ranges with soft masks and explicit color transforms.
- Done when: an image whose source is already a JPEG is passed through as `DCTDecode`, a
  bilevel or small-palette image is written at its natural depth or through an indexed space, and
  an image written more than once shares one object.

### std.gui.pdf.023 — Write PDF metadata and navigation

- Implemented: the writer emits URI and local page links, outline trees, page labels, and Info
  dates. Page removal preserves document order and remaps local destinations and labels.
  Outline entries preserve Unicode titles, depth and expansion state. Local positions use XYZ.
- Evidence: 739 outline entries match PDFium on ten public documents, with position
  differences at most 0.000061 pt. Four no-outline controls keep their complete PDF bytes.
- Related: std.gui.pdf.017, std.gui.pdf.018

### std.gui.pdf.024 — The writer lacks object streams and incremental saves

- `Document.encode` and `Document.save` can select a binary cross-reference stream.
  The existing overloads use the classic table. On 50,000 pages, the stream takes
  12.61 instead of 14.02 ms to save and reduces the PDF from 6,078,151 to 5,378,155
  bytes. Ten PDFium and pypdf controls validate the references and document prefix.
- Next: add compressed object streams and incremental append-only saves for documents
  opened from files. The current writer re-emits the document, as tracked in std.gui.pdf.020.
- Done when: objects can be written into object streams behind a cross-reference stream, and a
  document opened from a file can be saved as an incremental update that appends rather than
  rewrites.
- Related: std.gui.pdf.020

### std.gui.pdf.026 — An image is copied once per page item that shows it

- Evidence: shared decoded images
  take 16 warmed loads of the same large JPEG page from 228 to 0.072 ms and
  lower peak memory from 624,876 to 79,212 KiB. Pages keep their own references
  and isolate page-specific alpha edits.
- Evidence: sharing device images across page resources
  reduces four warmed page loads on the public shared-resource document from 49 to 1.8 ms.
  Named spaces keep their resource context and all 52 supported rasters match.
- Image stencil XObjects reuse decoded coverage across fill colors and share
  their tinted image when the paint and retention mode match. On the public page
  with 700 placements, load falls from 7.05 to 3.59 ms in the 2400 px series.
  Ten bitmaps and object counts match. Both caches use the document image budget.
- Related: std.gui.pdf.025.

### std.gui.pdf.043 — Store a page item's representation in a tagged union

- Evidence: `Pdf.Item` keeps its text (`String` and two arrays), path (`LinePathList`) and image
  (`Image`) storage alive whatever its `kind`, and its accessors test `kind` by hand
  ([item.swg](../bin/std/modules/gui/src/controls/pdf/item.swg)).
- Next: move the text, path and image members under `union(ItemKind)`, keeping the transform,
  colors, clip, blend and mask beside it; turn `createText`, `createPath` and `createImage` into
  case transitions and the `kind` tests into `is` and `switch`; run the PDF tests and the Swag
  Scope PDF viewer tests.
- Done when: an item holds only its own kind's storage, and the PDF module and viewer tests pass.
- Related: language.design.055.

---

### std.gui.pdf.044 — PDF packed samples and mask composition remain scalar

- Evidence: default 8-bit gray/CMYK conversion, standard soft masks, single-component color
  keys, RGB/alpha composition and one-bit mask expansion already have packed paths in
  `decode.image.swg`. Different-size masks use exact quotient-and-remainder coordinates.
  Non-default decode arrays, other sample widths and remaining composition paths still need
  separate profiling and vectorization.
- Indexed RGB images expand 8-bit palettes in four-pixel stores. Four-bit palettes can
  look up each nibble pair and keep row padding out of the decoded samples. In separate
  paired 2400 px series, the 8-bit pass lowers public indexed-image load from 8.78 to
  7.14 ms, and the 4-bit pass lowers it from 7.00 to 3.95 ms. The latter takes
  28.49 ms total against 47.26 ms in PDFium. All paired Swag rasters match.
- Inverting complete RGB samples in a packed pass and resolving color-key bounds once per
  image reduces load on the public mask fixture from 58.49 to 27.48 ms. Its matching CPU
  total goes from 73.41 to 43.38 ms against PDFium's 58.06 ms, with identical Swag pixels.
- Reusing decoded RGB and grayscale mask buffers cuts load CPU from 18.47 to 17.26 ms
  on the public image soft-mask fixture and 58.94 to 50.58 ms on a 4K Flate mask.
  The seven measured rasters match the original output.
- Composing mismatched JPEG and mask dimensions directly into RGBA reduces load CPU from
  69.00 to 62.62 ms on the 4K case with a 1267 by 1473 mask. The 1200 px bitmap takes
  66.78 ms across open, load and render, down from 82.10 ms, with identical pixels.
- Packed 8-bit RGB color-key comparisons reduce load CPU from 21.67 to 18.96 ms on the
  public masks page. The 4K JPEG with selectively inverted keyed channels goes from 63.86 to
  55.35 ms overall. The six measured rasters match the original output.
- Packed mask group coverage reads BGRA red, green and blue in their logical order. The
  saturated luminosity fixture differs from PDFium by at most one channel level, down from
  49. The expanded 130-page corpus retains its existing bitmap checksums.
- Grayscale JPEGs with masks keep one-channel samples until the final packed RGBA write.
  The 4K fractional-range fixture loads in 54.33 ms of CPU time, down from 85.87 ms.
  Its 1200 px bitmap takes 79.58 instead of 107.20 ms overall with the same pixels.
- A direct DCT filter can borrow the parser stream during page load. Loading 400 short JPEGs
  takes 5.40 instead of 5.57 ms of CPU time and removes four reallocations per image. The
  eight compared Swag rasters and three rewritten documents keep their previous bytes.
- Restoring straight colors from a soft-mask `/Matte` reduces the extracted FileSamples
  photograph from 0.642 to 0.008 levels of mean channel error against PDFium. A lookup
  table preserves exact integer rounding and saves about 22 ms of CPU over scalar
  division on a three-megapixel image. Four pages without a matte keep their checksums.
- Grayscale 1- and 8-bit image samples stay in one channel until the final packed write.
  On 4K fixtures, grayscale loads take 28.22 instead of 36.01 ms of CPU with a Flate
  soft mask and 23.69 instead of 29.97 ms with one-bit color samples. The eight-bit
  fixture requests about 38 MB less reallocation. All ten rasters are identical.
- TIFF prediction restores whole samples in place, including packed 1-, 2- and 4-bit
  rows and 16-bit carries. Seven Flate, LZW and wrapped streams match their unpredicted
  controls. The 3K RGB fixture loads in 22.83 instead of 28.06 ms of CPU time and needs
  about 19 MB less reallocation. PNG and six control rasters keep their checksums.
- Filter dispatch keeps compact codes and borrows the stored bytes for the first filter.
  A 3K ASCII85/Flate image loads in 23.40 instead of 27.31 ms of CPU time. A Flate
  image declaring Predictor 1 loads in 12.68 instead of 14.39 ms and requests 26 MB
  less reallocation. Eleven controls, including 900 inline images, keep their checksums.
- Eight-bit TIFF prediction uses packed, in-place prefix sums. The grayscale 4K fixture
  loads in 9.16 instead of 35.84 ms of CPU time. The 3K RGB fixture loads in 11.27
  instead of 24.10 ms. Both complete pages beat PDFium in that one-core series and
  retain their previous rasters. The PNG predictor control also retains its raster.
- Grayscale 2-, 4- and 16-bit samples use packed expansion or SIMD quantization. One-core
  total CPU drops from 219 to 17 ms for the 3K inverted two-bit image and from 221
  to 26 ms for the four-bit image with a soft mask. PDFium takes 44 and 65 ms.
  The grayscale 16-bit case takes 58 instead of 269 ms, against PDFium at 114 ms.
  Nine rasters and four encoded documents preserve their previous bytes.
- Lookup tables remap custom grayscale and RGB device ranges while testing color keys
  against the original samples. The eight-bit RGB control loads in 8.74 instead of
  192.04 ms of CPU time. The grayscale-with-mask case loads in 9.14 instead of 105.97 ms.
  Eight rasters and four encoded documents preserve their previous bytes.
- Unsubsampled CMYK JPEGs with fractional ranges apply the four ink tables before the
  packed light conversion. The masked control loads in 30.10 instead of 45.88 ms of
  one-core CPU time. The opaque control loads in 23.42 instead of 39.04 ms. Nine
  paired pages keep their bitmap checksums, including YCCK and RGB controls.
- CIE Lab conversion finds the exact eight-bit gamma thresholds once and reuses the
  decoded sample levels for Lab8 images. The 3K control takes 102.16 ms of one-core
  CPU time including page open and bitmap rendering, down from 164.29 ms with the
  gamma table alone. PDFium takes 131.90 ms. Custom ranges take 88.10 instead of
  148.76 ms, against PDFium at 139.94 ms. Six paired rasters keep their checksums.
- Sixteen-bit RGB tables apply each device decode range during packed conversion.
  The custom-range case loads in 12.43 instead of 23.44 ms of CPU time. A follow-up
  SIMD comparison against the native 16-bit color key takes the combined case from
  17.58 to 12.28 ms of load. At 1200 px it takes 17.60 ms end to end against
  PDFium at 36.80 ms. Eight paired bitmaps keep their checksums.
- CMYK16 color-key coverage now checks inclusive bounds, single-channel misses, original samples
  before a nontrivial `/Decode` array, and save/reopen pixels. A fused conversion-and-key pass
  was measured on a generated 8-megapixel image: three interleaved one-core series measured
  303.74 ms before and 303.54 ms after, with identical raster CRCs. The difference is within
  run-to-run noise, so the extra pass was discarded.
- Gray color keys compare packed native 1-, 2-, 4- and 16-bit samples. The one-bit
  key fixture loads in 20.23 instead of 63.24 ms of CPU time. A packed lookup
  also applies fractional Gray decode ranges through four bits. The two-bit
  case loads in 7.83 instead of 62.93 ms and renders in 12.97 ms end to end
  at 1200 px, against PDFium at 42.44 ms. Twelve paired rasters keep their
  checksums, including keyed, masked, and default-range controls.
- Owned PNG Up data can restore rows in place and use a bounded Inflate size estimate.
  The large photo loads in 85.92 instead of 93.88 ms, and the wide RGBA case
  loads in 7.09 instead of 10.68 ms. Opaque eight-bit device rows can also
  reuse the decoded allocation. The public gray image loads in 11.75 instead
  of 13.48 ms and uses about 8 MiB less peak RSS. The paired rasters match.
- Packed two- and four-bit mask expansion and wide quantization use SIMD before
  alpha composition. A retained 2573 by 1561 wide mask loads in 32.28 instead
  of 42.83 ms. The two-bit case takes 11.77 instead of 23.75 ms and the
  four-bit case takes 12.88 instead of 24.94 ms. The compared rasters match.
- Eight-bit DeviceCMYK color-key bounds compare four pixels per SIMD group, with a scalar tail.
  A 5-by-2 PDF image fixture checks inclusive per-channel ranges, clipped bounds, impossible
  ranges and exact alpha values.
  On a generated 2048-by-1024 Flate image, one-core Release page-load CPU falls from 35.91 to
  4.53 ms over six repeats. The before and after Swag render CRC-32 values match.
- JPEG DeviceCMYK `/Mask` keys compare the four decoded ink samples before PDF `/Decode` ranges,
  including Adobe YCCK. The 11-by-13 subsampled CMYK fixture checks exact per-channel hits,
  one-channel misses and matching BGRA colors; YCCK checks full-range and impossible keys.
  The YCCK BGRA writer advances 32 bytes per eight-pixel group and matches the unkeyed colors.
- Next: profile the remaining ICC/tint conversions and generic 16-bit CMYK color-key path before
  vectorizing. Public indexed, RGB16, CMYK, and ICCBased fixtures are already faster than PDFium
  end to end, though Swag eagerly materializes their decoded pixels.
- Done when: PDF image fixtures preserve pixels across remaining bit depths, masks, decode
  arrays, and indexed spaces, with separate conversion benchmarks.
- Related: std.core.042, std.core.044, std.core.047.

### std.gui.pdf.045 — First-page rendering trails PDFium on FileSamples

- Evidence: a Linux x86-64 Release recheck at `3bb8cc76d7` used one Swag worker
  and nine interleaved runs after warm-up. Both paths materialized a BGRA bitmap with a 1200 px
  long side. PDFium 159.0.8149.0 used its raw bitmap API. Times are medians in milliseconds.

  | Fixture | Swag open | Swag load | Swag render | Swag total | PDFium total |
  | --- | ---: | ---: | ---: | ---: | ---: |
  | `sample1.pdf` | 0.49 | 16.27 | 61.07 | 77.79 | 29.54 |
  | `sample2.pdf` | 0.19 | 3.05 | 20.21 | 23.64 | 4.66 |
  | `sample3.pdf` | 1.08 | 7.00 | 47.74 | 55.81 | 11.02 |

  On `sample1`, Swag spends 14.6 ms building the images during page load and 18.4 ms shading
  textured triangles. PDFium decodes the image pixels during rendering. Its native profile shows
  JPEG entropy decoding, AVX2 IDCT and color conversion, and scanline resampling. On `sample2`,
  Swag spends 7.6 ms shading textured triangles and 5.8 ms shading bitmap glyphs.

  On `sample3`, Swag records commands in 18.6 ms, including 12.3 ms for glyph cache misses,
  and executes them in 24.5 ms. It submits about 53,000 solid triangles. The three pages produce
  603, 845 and 937 Swag text items versus 166, 33 and 142 PDFium text objects. The PDF parser
  emits one item per string inside a `TJ` array. PDFium's profile shows FreeType and AGG
  scanline compositing, while Swag runs a triangle pipeline for those draws.

  Rendering the same `sample3` page again still rebuilt 433 glyph cache entries. A diagnostic
  variant that retained the CPU renderer cut that repaint from 45.8 to 31.4 ms with the same
  raster CRC-32. `PdfView` already keeps its renderer and page textures and prepares geometry on
  a worker, outside this bitmap benchmark. At 2400 px, an experimental bitmap-only font policy
  cut the Swag raster time on `sample1` from about 304 to 154 ms and on `sample3` from 130 to 66 ms.
  The pixel checksums changed. The automatic font policy selects MSDF at larger device sizes,
  which made MSDF shading alone cost 133 ms on `sample1` at that scale.
- The follow-up against `bbb9380105` measured the same files on Linux with one Swag worker pinned
  to one CPU. The numbers are medians in milliseconds of 14 interleaved measurements per
  variant after warm-up. Each measurement reopened the file and materialized page one as BGRA.

  | Fixture | 1200 px Swag before | Swag after | PDFium 159 | 2400 px Swag before | Swag after | PDFium 159 |
  | --- | ---: | ---: | ---: | ---: | ---: | ---: |
  | `sample1.pdf` | 86.62 | 57.50 | 28.50 | 318.11 | 142.90 | 44.27 |
  | `sample2.pdf` | 24.00 | 16.70 | 5.83 | 94.71 | 52.40 | 12.67 |
  | `sample3.pdf` | 53.16 | 44.75 | 11.60 | 155.71 | 90.63 | 19.95 |

  The CPU renderer now blends bitmap glyph masks directly in SIMD spans, shades interior
  texture spans with the original bilinear weights, and accumulates stroke coverage without
  entering the general fragment shader. MSDF taps convert packed atlas texels and floor their
  coordinates with SIMD. PDF text decoding retains the Unicode text, font codes and advances
  in the same pass. At 1200 px all three complete images match the baseline byte for byte.
  At 2400 px the PDF bitmap export uses device-sized bitmap glyphs for eligible axis-aligned
  runs. That changes some text pixels and avoids the cost of constructing and sampling MSDFs.

  AGG composites coverage spans. On `sample3`, most of Swag's 53,000 path triangles came
  from eight thin strokes with a 0.14-point on/off dash pattern. At 1200 px a repeat spans
  about 0.4 pixels. Averaging the coverage made those rules visibly lighter in a test. The
  exact stroke path still generates their geometry. A timing probe measured about 5 ms
  recording paths, 7–8 ms rasterizing stroke overlaps, and 14–15 ms recording text.
  [PDFium AGG backend](https://pdfium.googlesource.com/pdfium/+/refs/heads/chromium/8164/core/fxge/agg/cfx_agg_devicedriver.cpp)

  On `sample1`, page loading still takes about 16 ms, including about 12 ms in the JPEG
  stream read and decode. Swag materializes the images and their mask at the stored
  resolution. PDFium can defer JPEG decoding until render and uses a decoder that
  exposes scanlines. [PDFium JPEG decoding](https://github.com/chromium/pdfium/blob/main/core/fxcodec/jpeg/jpegmodule.cpp)
- Against `eab46cd563`, the sampled stroke optimizations take `sample3.pdf` from 46.09
  to 43.75 ms at 1200 px and from 77.51 to 74.89 ms at 2400 px. The same one-core
  PDFium 159 runs take 11.96 and 18.71 ms. These are medians of 14 interleaved
  measurements after warm-up. Both paths reopen the file and materialize the first
  page as BGRA each time.

  At 1200 px, about 21,000 of the 50,500 solid-stroke triangles on that page have no
  pixel centre inside their axis-aligned bounds. The CPU renderer rejects those
  triangles before accumulating coverage and uses the painter's recorded extrema to
  bound axis-aligned batches. Short spans reuse their edge values for coverage. The
  raster comparison matches byte for byte on every FileSamples document at 600,
  1200, and 2400 px. Timing changes on `sample1.pdf` and `sample2.pdf` were small.
  The painter still emits the full dash geometry. Caching character-to-glyph
  lookups during PDF recording showed little benefit in isolation.
- A comparison covered 31 pages at 1200 px, including 26 public PDFs. Swag's packed grayscale
  conversion cuts the PDF.js one-bit scan from 422 to 121 ms with the same bitmap CRC-32.
  PDFium takes 26 ms. On the PDFBox JPEG and scan, most of the remaining time is in
  scaled image painting. The curves fixture submits about 3.15 million stroke
  triangles. Nested clips add polygon intersection at load and stencil writes at render.
  The transformed-text fixture spends about 0.79 s in MSDF triangle draws.
- Device-space clip intersection brings the 1200 px public clip fixture from 244 to 54 ms end to end. Loading
  takes about 8 ms in both engines. PDFium takes 43 ms total. The curved strokes
  fixture remains dominated by multi-segment and dashed stroke geometry.
- Separable image resampling takes the PDFBox JPEG from about 38 to 12 ms and its bilevel scan from 46 to 11 ms
  at 1200 px. PDFium takes 4 and 2 ms respectively. Texture rendering remains the
  largest Swag cost for those two pages.
- Packed joins and dashes take the dense 1200 px curve page from 1531 to 898 ms. PDFium takes 343 ms.
  The CPU painter blends the union of stroke bodies, caps and joins once per
  path, moving the curve fixture's mean RGB closer to PDFium. The geometry walk
  still creates every dash outline and the rasterizer samples four subrows.
- The CPU scanline path sorts rows with up to four stroke intervals using fixed comparison
  networks, and caches each edge's reciprocal vertical span to replace per-subrow divisions.
  Five batches of three interleaved one-core runs on `perf_paths_curves.pdf` render at 2400 px
  in 708.35 ms versus 723.07 ms before; PDFium takes 535.22 ms. At 1200 px the totals are
  334.91 versus 333.99 ms, with PDFium at 248.63 ms. Swag raster CRC-32 values remain identical
  at both sizes.
- The public `jbig2_symbol_offset.pdf` now loads and renders with dimensions and sampled ink
  presence matching PDFium at 1200 px (0.743 versus 0.860 ms total). Its 132-by-14 decoded
  source image matches every PDFium sample; the final rendered bitmap CRCs differ.
- Indexed image decoding
  brings the 1200 px indexed stress page from 389 to 55 ms. Palette conversion
  now happens once per entry. The page loads in 20 ms, down from 356 ms.
  PDFium takes 34 ms total. All 43 supported cases retain their bitmap CRC-32.
- Sixteen-bit RGB images
  take the PDF.js fixture from 130 to 49 ms total at 1200 px. SIMD quantization
  cuts load from 98 to 18 ms with identical RGB. PDFium takes 20 ms.
- SIMD for cached image rows
  reduces the 2400 px PDFBox scan from 42 to 28 ms. PDFium takes 6 ms.
  All 43 supported pages retain the same bitmap CRC-32.
- Transformed glyph outlines
  take the transformed text fixture from 974 to 389 ms at 1200 px and from
  5133 to 1372 ms at 2400 px. PDFium takes 163 and 292 ms. Cached glyph
  outlines improve mean RGB agreement and preserve PDF advances.
- Applying soft mask coverage
  brings the transformed mask fixture from 927 to 174 ms at 1200 px.
  PDFium takes 106 ms. The 43 supported cases keep their bitmap checksums.
- Shared PNG predictor kernels
  take the public Flate predictor page from 107 to 71 ms at 1200 px and reduce
  loading from 68 to 37 ms. PDFium takes 48 ms overall. All 43 supported cases
  retain their bitmap checksums.
- Reusing translated soft masks
  cuts load from 69 to 38 ms on the transformed mask fixture. At 1200 px the
  total goes from 174 to 113 ms against PDFium's 94 ms. All 43 supported cases
  retain their bitmap checksums.
- Packed sampling for reduced images
  cuts 2400 px render time on the transformed mask fixture from 233 to
  111 ms and brings the total from 274 to 161 ms against PDFium's 233 ms.
  All 43 supported cases retain their bitmap checksums.
- The 62-page comparison
  now measures FileSamples at 28.21, 9.56 and 21.72 ms at 1200 px. In the same
  series PDFium takes 25.35, 4.54 and 11.00 ms. Swag is ahead on the large CCITT,
  bilevel and gray scans at both tested sizes. The two new image paths preserve
  every supported Swag raster checksum. The remaining curve and transformed-text
  gaps call for reducing compound stroke and glyph scan conversion work. Keeping
  encoded images available could let bitmap rendering decode at the requested size.
- Merging equally oriented intervals in the CPU scan converter reduces the compound curve
  page from 688 to 645 ms at 1200 px and from 1484 to 1405 ms at 2400 px. In the same
  one-core series PDFium takes 231 and 448 ms. At 1200 px, 60 of 61 supported pages keep
  their previous bitmap checksum. The remaining forms page differs by at most one byte per
  color channel because overlapping spans add their coverage in a different order.
- Scan conversion of transformed substitute glyphs takes the transformed-text stress page
  from 296 to 184 ms at 1200 px and from 1168 to 313 ms at 2400 px. PDFium takes 147 and
  236 ms in the same one-core series. Before the change, the MSDF shader alone takes about
  0.95 s at 2400 px. In the expanded comparison at 1200 px all other 86 supported pages keep
  their checksums. The stress page's mean RGB difference from PDFium is 21.61 to 21.56 at
  1200 px and 17.11 to 17.30 at 2400 px out of 255 levels.
- Collecting stroke fragments directly as intervals and merging neighboring overlaps takes
  the dense curve page from 663 to 465 ms at 1200 px and from 1419 to 948 ms at 2400 px.
  PDFium takes 277 and 448 ms in those series. Of 88 pages, 87 keep their bitmap checksums
  and the remaining forms page differs by one level in one pixel. The native stroke comparison
  goes from 34.86 to 29.77 ms against AGG's 19.27 ms with the same Swag coverage.
- Borrowing single-Flate inputs and reserving a bounded raster row estimate takes the
  public RGB16 page from 12.44 to 9.51 ms of load and from 21.53 to 19.29 ms total.
  The same runs measure PDFium at 16.69 ms. Seven tested pages keep their bitmap checksums.
- Scan conversion and an opaque RGB span compositor reduce the advanced blend-mode page
  from 315 to 248 ms in the first series, then from 195 to 90 ms in the opaque-span series.
  PDFium takes 81 ms in the latter. Mean RGB difference from PDFium changes from 2.52 to
  2.44 levels at 1200 px. The group and graphics-state controls retain identical pixels.
- Packed constant CCITT tables take the six-image CCITT fixture from 0.178 to 0.107 ms
  of load, and the large fax page from 5.95 to 5.74 ms. The three measured rasters are exact
  matches for the previous Swag output.
- Keeping short separable resampling tables on the stack allows smaller axis-aligned
  images to use the packed CPU sampler. At 1200 px, the stencil page changes from 113 to
  45 ms, inline images from 62 to 31 ms, and repeated images from 82 to 54 ms. PDFium takes
  24, 14 and 71 ms in the same series. Image differences are at most one level per channel.
- Transferring the opaque CPU surface to the PDF bitmap result removes a full-frame copy.
  The 130 measured rasters match at 1200 px. At 2400 px, `sample2.pdf` goes from 21.35 to
  16.16 ms, and the rotated PDFBox page goes from 18.89 to 12.98 ms. PDFium takes 6.61
  and 2.04 ms in the same comparison.
- Matching the source image and the sampled soft mask addresses lets repeated translated forms
  share the composed pixels. The 48-image public fixture takes 18.39 ms at 1200 px, down from
  100.50 ms in the same series. Load time drops from 67.08 to 5.93 ms. PDFium takes 81.18 ms
  overall. All 130 pages retain their bitmap checksums in the expanded comparison.
- Initializing opaque frame storage with its PDF background removes a redundant clear.
  The median page takes 0.15 ms less at 1200 px across the 130-page corpus. The rotated
  PDFBox page takes 11.53 ms instead of 12.95 ms at 2400 px, with unchanged pixels.
- Short stroke rows keep four intervals beside their count and reuse overflow storage.
  The dense curves page has 5.14 million intervals at 2400 px, and only 4.6 percent of
  nonempty subrows have more than four. The page takes 936 instead of 972 ms in the same
  paired series, and 130 corpus rasters match their previous checksums at 1200 px.
- Recording a complete square- or round-capped dash as one contour leaves fewer short
  overlaps for the CPU scan converter. The dense curves page takes 417 instead of 470 ms
  at 1200 px and 844 instead of 936 ms at 2400 px. PDFium takes 238 and 468 ms in the
  same comparisons. At 1200 px, 129 of 130 rasters are identical, and the dense curves
  page differs by one level on 37 pixels. At 2400 px, the curves page differs by one
  level on 89 pixels.
- The CPU surface allocates its stencil on the first clipping region. At 2400 px,
  `sample2.pdf` takes 14.99 instead of 16.08 ms of CPU time and the rotated PDFBox page
  takes 10.31 instead of 11.51 ms. All 151 matched rasters keep their checksums at 1200 px.
- CPU texture lookups check the expected slot for consecutively allocated handles. The
  page renderer releases its local textures together. On the 700-stencil page, total
  CPU time goes from 44.53 to 40.64 ms at 1200 px and from 112.80 to 100.71 ms at 2400 px.
  The six paired pages at each size keep their bitmap checksums.
- Setting the opaque output alpha directly replaces a full-page raster draw. At 2400 px,
  CPU time goes from 34.09 to 31.72 ms on `sample1.pdf`, from 15.22 to 13.62 ms on
  `sample2.pdf`, and from 102.48 to 95.23 ms on the 700-stencil page. All 153 matched
  pages at 1200 px and six paired pages at 2400 px keep their bitmap checksums.
- Affine bitmap glyphs trim each row to the triangle edges and sample the atlas four texels
  at a time. At 1200 px, draw CPU time on the transformed text page drops from 177.77
  to 159.80 ms. At 2400 px it drops from 310.72 to 289.58 ms. In the same series, PDFium
  draws the page in 130.27 and 249.74 ms. All 153 matched page bitmaps at 1200 px and
  six paired bitmaps at 2400 px keep their checksums.
- Moving the image in each render branch avoids a deep copy from the result ternary.
  At 2400 px, the PDFBox JPEG 2000 gray page takes 3.47 instead of 8.82 ms of CPU time
  against PDFium at 4.41 ms. Swag render CPU drops from 7.32 to 1.95 ms. Twelve paired
  rasters match, including polygon, stacked rectangle, interpolation, and mask controls.
- Affine glyph outlines now scan-convert up to 512 device pixels. In a one-core 4800 px
  series, `sample1.pdf` goes from 150.78 to 68.44 ms of CPU time against PDFium at 83.80 ms,
  and `sample3.pdf` goes from 128.72 to 56.51 ms against 37.71 ms. The transformed text
  stress page goes from 10.49 s to 530.20 ms against 427.58 ms. At 1200 px, 158 matched
  bitmaps keep their checksums. At 4800 px, the two FileSamples include changed glyph
  edges and their mean RGB errors against PDFium rise by less than 0.003 levels. The
  stress page mean error falls from 17.54 to 17.49 levels.
- Uniform packed backgrounds use a bulk byte fill. In fifteen paired CPU samples,
  `sample1.pdf` goes from 63.35 to 61.49 ms at 4800 px, and the 2400 px
  `sample3.pdf` goes from 20.42 to 19.20 ms. Ten paired bitmaps keep their checksums.
- SIMD maps the four vertices of stroke quadrilaterals onto device sample rows together.
  Ten paired runs take the dense curves page from 386.28 to 354.96 ms at 1200 px and
  from 824.37 to 748.62 ms at 2400 px. PDFium takes 204.45 and 457.10 ms in those
  series. The six focus pages at each size keep their checksums.
- Decoding dense ASCII85 blocks four groups at a time takes the 1200 px wrapped Flate
  page from 38.80 to 32.00 ms of CPU time and the 80-column variant from 43.28
  to 34.37 ms. PDFium takes 41.44 and 39.73 ms. Seven paired bitmaps retain their
  checksums, including a narrow-line control and a wrapped JPEG.
- Linear textures with advanced blend modes batch their bilinear samples on the
  CPU and composite directly into the opaque backdrop. `blendmode.pdf` takes
  21.48 instead of 33.34 ms at 1200 px and 82.28 instead of 128.21 ms at
  2400 px. PDFium takes 16.93 and 37.57 ms. All 183 supported Swag bitmaps in
  the 1200 px corpus keep their checksums. Eight focus rasters match at 2400 px.
- Advanced blending batches four samples on the opaque BGRA CPU surface.
  Solid spans with identical covered backdrops share the scalar result. Other
  spans keep scalar quantization for channels near integer boundaries. At
  2400 px, the blend chart takes 206.46 instead of 285.80 ms and the knockout
  page takes 18.46 instead of 44.48 ms. PDFium takes 241.91 and 34.71 ms.
  All 220 supported Swag bitmaps and item counts match at 1200 and 2400 px.
- Advanced CPU textures evaluate the four adjacent texture coordinates in SIMD.
  In paired runs, `blendmode.pdf` takes 12.51 instead of 19.75 ms at 1200 px
  and 41.67 instead of 68.76 ms at 2400 px. PDFium takes 17.77 and 36.44 ms.
  All 220 supported Swag bitmaps and item counts match at each size.
- The corpus adds 15 public Chromium PDFium fixtures with 19 selected pages. All
  pages render in both engines. The vertical-text fixture now draws two runs and
  extracts `Hello World!`. At 1200 px, render dominates the total times of the
  rotated-text and split-stream fixtures, at 9.40 and 15.55 ms against PDFium
  at 1.56 and 4.43 ms.
- A second Chromium PDFium group adds 12 documents and 15 selected pages for
  rotated images, reflected text, crop boxes and Form XObjects. Both engines
  render all 15 pages, and 14 agree on dimensions and sampled ink presence.
  The multiple-widget document exercises a difference in annotation appearance.
- Substitute text that uses glyph outlines reads the same reference advances without
  generating an MSDF atlas. At 1200 px, the Chromium rotated-text fixture takes
  1.24 instead of 7.23 ms and split-stream text takes 3.53 instead of 15.27 ms.
  PDFium takes 1.50 and 3.78 ms. All 202 supported corpus bitmaps and seven
  focus bitmaps at 2400 px retain their checksums.
- The PDF parser copies name spans, reads fixed-width cross-reference rows with
  SIMD, and resolves a leaf page's own boxes and resources when they are needed.
  In separate paired runs, the 50,000-entry xref opens in 2.08 instead of
  3.63 ms, and deferring leaf fields takes the thesis PDF from 1.08 to 0.79 ms
  of open CPU time and from 11,416 to 9,512 KiB peak RSS. The xref and leaf
  comparisons retain their bitmap checksums.
- Stream terminators and trailing cross-reference markers use Core's byte search.
  The 917 kB fallback stream with no declared length loads in 0.89 instead of
  3.07 ms. Binary xref streams borrow unfiltered bytes and reserve the first
  simple range from the available rows. The raw reference opens in 0.64 instead
  of 0.96 ms, the Flate case in 0.96 instead of 1.28 ms, and `sample3.pdf` in
  0.59 instead of 0.64 ms. Sixteen paired bitmaps match.
- The installed font catalog sorts once after adding a directory. On the first
  render in a fresh process at 2400 px, `sample3.pdf` takes 81.46 instead of
  120.55 ms against 23.54 ms in PDFium. The split-stream text page takes 75.75
  instead of 115.29 ms. Twelve paired Swag rasters and item counts match at
  1200 and 2400 px. These measurements omit the usual initial render for both engines.
- Plain-text extraction skips unused path construction and computes reading order
  without allocating per-character boxes. In separate paired runs, the hairline
  fixture takes 5.16 instead of 9.22 ms to extract, and the transformed-text
  fixture takes 4.63 instead of 6.44 ms with the lighter text index. The ordered
  text matches on eleven controls. The selection index keeps character geometry.
- Native module interfaces carry the copy, move, and drop hooks needed by hidden
  fields in public types. Releasing a loaded PDF page now releases its image
  reference. After seven renders of the 40,000 × 512 JPEG, RSS falls from
  432,280 to 70,872 KiB at 1200 px and from 436,504 to 74,904 KiB at 2400 px.
  The 1200 px load takes 12.18 instead of 31.02 ms in one paired series.
  At 2400 px the two load medians are both around 28.5 ms. Ten paired bitmaps
  and decoded object counts match. A two-module test checks copy, move and drop.
- A content stream can reuse the decoded image when its inline JPEG dictionary
  and bytes repeat. At 1200 px, the 900-image fixture loads in 3.53 instead
  of 7.79 ms and takes 21.14 ms total, against PDFium at 13.68 ms. At 2400 px
  it takes 41.59 instead of 46.12 ms total, against PDFium at 27.01 ms.
  Twelve paired bitmaps and object counts match, including all FileSamples.
- The CPU renderer shares one bilinear sampling pass for the two interior triangles
  of a small axis-aligned texture rectangle. At 2400 px, render takes 31.61
  instead of 40.70 ms on the inline-image page and 62.61 instead of 92.29 ms
  on the stencil page. Twelve paired bitmaps match. The raster test also covers
  five source formats, fractional transforms, clipping and translucent texels.
- Fractional texture edges batch four coverage and bilinear samples in SIMD.
  At 2400 px, render takes 25.16 instead of 31.48 ms on the inline-image page
  and 56.25 instead of 63.37 ms on the stencil page. PDFium takes 52.46 ms on
  that stencil page. Eleven paired bitmaps match, including clipped textures
  with fractional coverage, source alpha and opacity.
- Larger clipped texture rectangles use the shared bilinear pass when both
  triangles already use the separable grid. In paired 2400 px renders, the image
  masks page takes 28.58 instead of 43.94 ms, and the soft-mask page takes 45.41
  instead of 60.24 ms. PDFium takes 56.05 ms on the soft-mask page. The 14 paired
  bitmaps match, including wide JPEG, stencil and fractional placement controls.
- Affine image spans reuse the fractional edge sampler for groups of four
  interior pixels. The public rotated-image page takes 1.68 instead of 6.21 ms
  at 1200 px and 5.71 instead of 25.25 ms at 2400 px. PDFium takes 3.58 and
  13.03 ms. All 16 paired bitmaps match, including masks and all FileSamples.
- Small borrowed textures with uniform RGB can interpolate their alpha alone.
  The 2400 px stencil page takes 55.57 instead of 58.48 ms to render, against
  52.56 ms in PDFium. Twelve paired bitmaps and item counts match.
- The nearest CPU image sampler batches affine texels. Axis-aligned rectangles
  can share the sampled columns and rows when both triangles select the same
  texels after rounding. With nearest sampling on the inline-image fixture,
  the rectangle pass takes 28.48 instead of 40.30 ms at 2400 px. The 94 paired
  rasters match, as do the threshold controls at three scales.
- Larger nearest-sampled rectangles can share the same row and column tables.
  At 2400 px, the JBIG2 template 2 page takes 5.29 instead of 26.93 ms, against
  PDFium at 13.41 ms. The JPEG 2000 sampling page takes 5.79 instead of 23.30 ms,
  against PDFium at 7.81 ms. All 220 paired Swag rasters and item counts match
  at both 1200 and 2400 px.
- Opaque CPU pages use nearest sampling for sufficiently enlarged small RGB
  or gray images without a true interpolation hint. This brings the public
  inline-image total from 26.42 to 25.41 ms at 2400 px, against PDFium at 25.54 ms.
  The mean RGB difference against PDFium falls from 8.93 to 3.72 levels.
  Saved images preserve explicit true and false hints, including after two saves.
  That round-trip control matches the original PDFium raster at three scales.
- SIMD decodes dense ASCIIHex blocks, including common byte-spaced data. On the
  dense image fixture, load takes 8.52 instead of 40.33 ms of CPU time. The 80-column
  variant takes 8.72 instead of 42.43 ms to load. Their 1200 px totals are 13.79 and
  16.31 ms, against PDFium at 52.34 and 53.78 ms. Five painted fixtures and three
  controls keep their bitmaps, including wrapped Flate and JPEG images.
- LZW dictionaries refer to words already written to the decoded output. An RGB
  page with EarlyChange 0 loads in 25.77 instead of 46.28 ms of CPU time. On
  the deep-chain fixture, load falls from 29.66 to 2.41 ms and the 1200 px
  total is 6.96 ms, against PDFium at 36.23 ms. Nine paired bitmaps match.
- PDF paths keep their authored dash lengths when a contour ends partway through
  the pattern. The painter can skip perimeter measurement for these strokes.
  On the dense curves page, CPU time falls from 376.01 to 333.37 ms at 1200 px
  and from 798.15 to 749.06 ms at 2400 px. The 2400 px repeat takes 775.86
  and 775.46 ms. Mean RGB error against PDFium falls from 15.46 to 8.56 levels
  at 1200 px and from 12.15 to 3.39 at 2400 px.
- A pinned corpus at `acaedd659c` measures 171 pages from 106 PDFs. At 1200 px, 169
  pages render at matched dimensions, 66 are faster in Swag and 90 fall within
  1.25 times PDFium. The median time ratio is 1.17. At 2400 px, 69 are faster,
  99 fall within 1.25 times, and the median ratio is 1.14. Both engines use CPU
  BGRA surfaces and one logical CPU. [Reproduce the comparison](../tools/pdf-benchmark/README.md)
- On the 2400 px dense curve page, native AGG takes 705.48 ms of raster CPU time
  on the 571,312 projected contours Swag supplies. Given the authored curves and
  stroke styles, AGG builds 77,757 contours and takes 351.22 ms including geometry
  preparation. The two paths apply different tessellation and edge coverage.
  PDFium takes 477.51 ms for the whole page in the corresponding one-core
  series. The number of stroke fragments is a major cost before pixel blending.
- Short fixed dash runs can share one outline across their caps and joins.
  The 2400 px curves page records 436,932 contours and 2,038,712 vertices,
  down from 579,290 contours and 2,398,348 vertices in the paired build.
  Its CPU time goes from 345.05 to 321.88 ms at 1200 px and from 778.73 to
  748.39 ms at 2400 px. PDFium takes 214.64 and 487.72 ms in these series.
  At 4800 px, Swag takes 2.23 instead of 2.43 seconds, against 1.22 seconds.
  At 2400 px, 846 of 4,452,000 pixels differ from the prior Swag raster by
  one level. Mean RGB error against PDFium remains 3.249 levels. The stroke
  walk buffers at most four segments before using the individual fragments.
- RunLength packets write repeated bytes in one bulk operation. The gray test takes
  7.21 instead of 33.63 ms of load and 14.58 ms end to end at 1200 px, against
  PDFium at 24.52 ms. The mixed RGB page loads in 9.41 instead of 31.16 ms,
  and the literal control stays at 3.20 ms. Seven paired bitmaps match.
- Even-odd scanlines fill paired crossings after sorting. The public Type3 stencil
  page takes 50.04 instead of 51.79 ms of CPU time at 2400 px. The compound
  SVG stencil test takes 16.91 instead of 17.68 ms. Both retain their rasters,
  including crossings at equal X and adjoining edges.
- The follow-up at `a219434a48` adds 14 public PDF.js documents and covers 186 pages
  from 120 PDFs. At 1200 px, 172 pages agree on bitmap dimensions and sampled
  ink presence. Swag is faster on 70 and the median ratio is 1.17. At 2400 px,
  174 pages meet that check, Swag is faster on 65, and the median ratio is 1.14.
  The expanded corpus includes CMYK function shading pages.
- Large axis-aligned glyphs use their contours once they exceed 256 device pixels.
  In the solid-text variant of the Mozilla embedded-font page, total CPU falls
  from 262.88 to 3.78 ms at 2400 px and from 1045.55 to 16.27 ms at 4800 px.
  PDFium takes 4.30 and 21.79 ms. At 4800 px, mean RGB error against PDFium
  falls from 0.311 to 0.024 levels. The original patterns are tracked in
  std.gui.pdf.005 and std.gui.pdf.006.
- Reflected text can use outlines at the same sizes as other transformed text.
  The Chromium quarter-turn and upside-down page takes 1.32 instead of 9.90 ms
  at 1200 px, against PDFium at 1.54 ms. At 2400 px it takes 8.41 instead of
  29.18 ms, against PDFium at 3.99 ms. Its mean RGB difference against PDFium
  changes by less than 0.005 levels at both sizes. All six rasters from the
  other rotated-text page and FileSamples 1 and 3 match their Swag baselines.
- Open fixed dash runs apply caps where the painted intervals begin and end. The
  phased butt and square controls match PDFium at 1x and 4x. The maximum
  rounding difference on the round control is 20 levels at 4x. The dense
  curve page mean RGB difference at 2400 px falls from 3.39 to 3.25 levels.
- The comparison on `6d75ddda43` covers 222 selected pages across 149 PDFs.
  Both engines complete 220. At 1200 px, 209 pages agree on bitmap dimensions and
  sampled ink presence. Swag is faster on 93, and its median time relative to PDFium
  is 1.04. At 2400 px, the check includes 211 pages, Swag is faster on 86, and the
  median ratio is 1.13. The coarse check leaves pixel fidelity to separate comparisons.
  Each series uses CPU BGRA rendering on one logical CPU and six measured repeats.
  [Reproduce the corpus runs](../tools/pdf-benchmark/README.md)
- In a paired CPU comparison from `975e5900be` to `892e4c5f43`, the transformed-text
  fixture at 4800 px goes from 10.97 seconds to 532 ms, against PDFium at 465 ms.
  The 4,000-stroke curves page goes from 2.57 to 2.21 seconds, against 1.07 seconds.
  An instrumented 2400 px run of the curves page spends 167 ms recording commands
  and 525 ms executing the raster pass in the median measured wall-clock profile.
- A native AGG microbenchmark on `892e4c5f43` measures 1,200 fills on an opaque
  1200 by 900 BGRA surface. The Swag triangle route takes 67.37 ms, the scanline
  route 15.18 ms, and AGG 10.09 ms. The stroke workload takes 18.60 ms in Swag
  including 4.29 ms of recording, and 14.68 ms in AGG including stroke preparation.
- PaintType 2 tiling patterns now cover bounded PaintType 1-shaped cells containing one or two
  filled rectangles, with inherited DeviceGray or DeviceRGB `scn` colors. `pdf.tiling.swg`
  checks the Gray tint, two separated RGB bands across two tiles, exact rendered pixels, save and
  reopen, and rejection of cells with three rectangles. The public PDF.js
  `tiling_patterns_variations.pdf` now decodes its two-band `P5` pattern; at 1200 px and six
  interleaved samples, dimensions and sampled ink match PDFium. Swag takes 3.87 ms total against
  2.58 ms for PDFium on this small page; this campaign expands format coverage, not throughput.
- The fitted Scope view still takes about 505 ms for the 4,000-stroke PDF.js curves and 337 ms
  for the nested-clip fixture at 900 by 600 on the Linux CPU renderer with three workers.
  The viewer records triangles, while the bitmap-export benchmark above uses the scanline path.
  Measure identical viewports before changing the viewer path, and retain exact coverage and
  the cached geometry used by text selection.
- Done when: the first-page gap has a stage-level explanation and the dominant work is within 1.25×
  of an equivalent PDFium render, or a concrete fidelity or safety tradeoff justifies the remainder.
- Related: app.scope.viewers.009.
