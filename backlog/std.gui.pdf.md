# PDF Backlog

This backlog covers the PDF family inside `std/gui`: the `Pdf` engine namespace under
`gui/src/controls/pdf` and the `PdfView` widget beside it.

PDF-specific evidence, investigations, and intended outcomes stay together here. Compiler issues belong in [compiler.frontend.md](compiler.frontend.md), [compiler.build.md](compiler.build.md),
[compiler.codegen.md](compiler.codegen.md), or [compiler.optimization.md](compiler.optimization.md). Language changes belong in
[language.design.md](language.design.md).
[README.md](README.md) has the whole layout.


## Entries

### std.gui.pdf.029 — Cancel and bound PDF decoding and rendering

- Evidence: `PdfPageCache.abandonLoad` still waits for the task while it can be inside
  `Reader.loadPage`. Tile rendering has a cancellable path and progressive publication; layered
  Windows bitmap presentation can still dominate an input turn after fence polling moved off it.
- Next: pass a cancellation signal and optional work budget through `decodePage` and rendering,
  checking between content operators and page items. Have the cache signal cancellation on close
  and keep delayed or superseded work from publishing.
- Done when: interruption has its own result, document close returns promptly,
  and a maximized dense page keeps processing input during tile refinement.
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

### std.gui.pdf.010 — Apply PDF text clipping and extend outline rendering

- Evidence: modes 4–6 still use filled fallback and mode 7 remains invisible without applying its
  clip. Some font programs and vertical runs cannot use the outline stroke path. Save and reopen
  preserve modes 0–3, so those fixtures can protect the existing behavior.
- Next: add glyph outlines to the clip for modes 4–7, then extend stroke support to other font
  programs and vertical runs. Preserve text clipping in the writer, including Type3 limitations.
- Done when: clipping modes affect subsequent paint, supported strokes retain width and color,
  and save/reopen preserves those effects or reports the unsupported case.

### std.gui.pdf.019 — Author and save composite PDF fonts beyond Windows-1252

- Evidence: authored and edited text still use the standard faces and Windows-1252. Retained
  horizontal CID runs can preserve their program and mappings, but saving vertical runs fails.
  Inherited CMaps, additional predefined vertical maps, and general GB1 code coverage remain open.
- Next: embed and subset authored TrueType/OpenType programs with Type0, Identity-H, and
  `/ToUnicode`, keeping standard faces as the default. Add independent vertical and inherited
  CMap fixtures before changing their save path.
- Done when: authored non-Latin text remains searchable and copyable, the standard path stays
  font-free by default, supported vertical runs can save, and errors identify unrepresentable text.
- Related: std.gui.pdf.020

### std.gui.pdf.025 — Rebaseline PDF decode cost against MuPDF

- Evidence: the last whole-corpus MuPDF 1.28.2 comparison covered 360 pages across 16 files.
  Its roughly 4.9× ratio predates image sharing and XObject reuse.
- Next: repeat the alternated Release `Reader.open` and `Reader.loadPage` comparison on a quiet
  machine. Separate image decode from page-item preparation inside `decodePage`.
- Done when: the same corpus decodes within twice MuPDF under the same measured conditions.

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

### std.gui.pdf.003 — Preserve PDF annotation flags, clips, and appearance states

- Evidence: normal appearance streams are drawn, but `/NoRotate`, `/NoZoom`, appearance clips
  and optional-content groups remain open. Saving flattens appearances into page content.
- Next: add fixtures for those flags and clips, then retain annotation objects and appearance
  states on save. Treat actions as inert data.
- Done when: flags, clipping, and layer visibility affect annotation rendering, supported
  appearance states survive save/reopen, and existing annotation order and mapping stay intact.

### std.gui.pdf.005 — Extend PDF shading functions, radial geometry, and soft masks

- Evidence: direct shadings cover a bounded Type 2 subset. Concentric radial shadings use the
  gradient brush for axis-aligned uniform transforms and two extended endpoints. Graphics-mask
  groups may flatten to image alpha on save, as on `perf_transparency_soft_masks.pdf`.
- Next: evaluate sampled and stitching functions, add nonconcentric and unextended radial
  shadings, and reuse shading paint in `scn` patterns. Preserve soft masks on shading marks in
  the renderer and writer.
- Done when: supported axial and radial cases honor clips and masks, shading patterns fill paths,
  and the reader reports unsupported shadings by item.
- Related: std.gui.pdf.006, std.gui.pdf.022

### std.gui.pdf.006 — Expand PDF tiling patterns beyond bounded rectangle cells

- Evidence: `pdf.tiling.swg` covers bounded colored cells and uncolored Gray/RGB tints. The
  bounded PaintType 2 path accepts one or two filled rectangles; broader cells remain open.
- Next: reuse the content parser for general cells, then cover nonrectangular clips, overlapping
  tiles, and transforms outside the axis-aligned subset. Use `tiling_patterns_variations.pdf`
  and independent fixture rasters to check matrix and paint semantics.
- Done when: supported colored and uncolored cells preserve clip and paint semantics under the
  pattern matrix and match the reference cases.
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

### std.gui.pdf.012 — Finish PDF DCT parameters and decode-range coverage

- Evidence: direct Gray, RGB, and CMYK paths apply `/Decode`, including covered color keys and
  device CMYK soft and stencil masks. The terminal DCT filter reads its own parameters through
  wrappers. Other DCT parameters and ICC-resolved color paths still need coverage.
- Next: add fixtures that vary the remaining DCT parameters and `/Decode` ranges in resolved
  color spaces, including masked inputs, then compare them to an independent reader.
- Done when: supported DCT paths honor ranges, masks, and color-space parameters and clearly
  identify unsupported combinations.
- Related: std.gui.pdf.002

### std.gui.pdf.014 — Decode additional PDF JBIG2 dictionaries and regions

- Evidence: current references cover bounded MMR and arithmetic generic regions, template 0 and
  2 symbol dictionaries, and MMR halftones with OR composition. Other dictionary and placement
  forms can be isolated against those controls.
- Next: add Huffman coding, refinements, arithmetic halftones and remaining composition modes,
  template 1 and 3 dictionaries, and right-corner or transposed text placement.
- Done when: independent public references cover these regions, shared dictionary combinations,
  and bounded rejection of unsupported inputs.
- Related: std.gui.pdf.002, std.gui.pdf.015

### std.gui.pdf.015 — Extend PDF JPEG 2000 beyond bounded device and tint layouts

- Evidence: direct device spaces and some bounded tint functions already decode. The two-ink
  DeviceN control uses a constant-zero tint. General DeviceN, custom ink profiles, and other
  component layouts still need fixtures. Reduced previews are independent of full-size loading.
- Next: add general DeviceN and custom profile cases and isolate additional component layouts and
  calculator operators. Compare source planes with OpenJPEG and rendered pixels with a reference.
- Done when: those layouts preserve colors and alpha through reading and saving, and unsupported
  combinations remain explicit and bounded.
- Related: std.gui.pdf.002.

### std.gui.pdf.018 — Expose common Dublin Core fields from PDF XMP

- Evidence: `Reader.loadXmpPacket` exposes the packet and `Document` preserves it when saving;
  callers still need to parse it to get common fields.
- Next: expose common Dublin Core values while preserving the original packet bytes and encoding.
- Done when: focused fixtures expose the selected fields, maintain packet round trips, and
  handle absent or malformed optional metadata explicitly.

### std.gui.pdf.020 — Pages cannot be merged, split, or reordered without being redrawn

- Intent: `Document` can add and remove whole `Page` values. Saving a decoded page rewrites its
  content from items and can re-encode text with a standard face.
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

### std.gui.pdf.022 — Retain graphical soft masks without expanding encoded PDF images

- Evidence: `pdf.dctmaskwrite.swg` already covers a retained JPEG with fractional `/Decode`,
  explicit `/ColorTransform`, and an image `/SMask`. The remaining case is a graphics-state
  mask group, such as the painted luminosity masks in `perf_transparency_soft_masks.pdf`.
  Flattening that group to image alpha can expand an otherwise retained image.
- Next: retain the graphical mask group and its placement independently of the encoded image.
  Compare saved objects and coverage against the public fixture and a synthetic shared image.
- Done when: encoding preserves reusable image bytes and supported mask groups without expanding
  them into per-placement image alpha, while saved rasters preserve their coverage.
- Related: std.gui.pdf.005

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

### std.gui.pdf.044 — Profile remaining PDF tint and 16-bit CMYK key conversion

- Evidence: packed device, indexed and mask paths already cover the common fixtures. Public
  indexed, RGB16, CMYK, and ICCBased loads can beat PDFium end to end even though Swag eagerly
  materializes decoded pixels. Measure conversion separately to determine its share.
- Next: benchmark ICC/tint conversions and the generic 16-bit CMYK color-key path before
  vectorizing. Retain the scalar tail and verify inclusive sample keys before `/Decode` mapping.
- Done when: remaining bit-depth, mask, decode-range and indexed-space fixtures preserve pixels,
  and separate conversion benchmarks justify any retained kernel.
- Related: std.core.042, std.core.044, std.core.047.

### std.gui.pdf.045 — Reduce remaining PDFium rendering gaps on reference pages

- Evidence: fitted Scope rendering at 900 × 600 with three Linux CPU workers takes about 505 ms
  on the 4,000-stroke PDF.js curves and 337 ms on the nested-clip fixture. Scope records triangles;
  the bitmap-export benchmark uses scanlines, so compare both paths at matched viewports.
- Next: rebaseline first-page open, load and paint separately on the three FileSamples and the
  dense curve and clip controls. Measure identical viewports before changing the viewer path,
  compare compound stroke and transformed text work, and retain exact coverage and cached text
  selection geometry. Keep PDFium runs interleaved at matched BGRA output and CPU settings.
- Done when: each remaining first-page gap has a stage-level explanation and the dominant work
  is within 1.25× of the equivalent PDFium render or a concrete fidelity/resource tradeoff
  justifies the remainder.
- Related: app.scope.viewers.009.
