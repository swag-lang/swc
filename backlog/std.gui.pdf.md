# PDF Backlog

This backlog covers the PDF family inside `std/gui`: the `Pdf` engine namespace under
`gui/src/controls/pdf` and the `PdfView` widget beside it.

PDF-specific evidence, investigations, and intended outcomes stay together here. Compiler issues belong in [std.compiler.md](std.compiler.md). Language changes belong in
[language.design.md](language.design.md).
[README.md](README.md) has the whole layout.


## Entries

### std.gui.pdf.001 — Complete PDF password encoding and encrypted repair coverage

- Tags: #test #conformance #security #i18n #pdf
- Evidence: `Reader.open` accepts entered user passwords for Standard revisions 2–6, including
  AES-256. Independently encrypted fixtures verify missing, rejected and accepted credentials,
  metadata and later-page text. The fixtures use an ASCII password. The legacy path uses
  PDFDocEncoding and the AES-256 path uses the supplied UTF-8 bytes. A generated file with an
  empty password also opens without its cross-reference table, by the object numbers of the repair scan. [PDFium password and permission APIs](https://github.com/chromium/pdfium/blob/main/public/fpdfview.h).
- Next: add independently authored non-ASCII credentials and check the normalization required
  for revision 6. Repair an encrypted file with object streams and an entered password.
- Done when: supported credentials open on the same fixtures as the reference reader, and a
  repaired encrypted file keeps the object identity required to recover its readable content.
- Related: std.gui.pdf.050

### std.gui.pdf.002 — Diagnose remaining silent omissions and unsafe PDF stream gaps

- Tags: #feature #investigate #conformance #security #robustness #rendering #pdf
- Evidence: partial pages report missing shadings, invalid pattern resources, failed soft masks,
  missing text clip outlines and font substitutes. The Scope information sheet names those kinds
  of omissions. A stray delimiter at the top level has a bounded extent and clears pending
  operands before decoding resumes. A malformed nested operand or inline image with no dependable
  end still preserves the readable prefix.
- Next: diagnose partially painted Type 3 glyphs, unsupported stroke patterns and masks that can
  be approximated only, and use additional bounds verified against fixed render fixtures.
- Done when: fixtures retain readable text and vectors beside all reported omission kinds,
  search and copy preserve the readable runs, and decoding continues only at a known boundary.
- Related: std.gui.pdf.011, std.gui.pdf.012, std.gui.pdf.014, std.gui.pdf.015


### std.gui.pdf.003 — Preserve PDF annotation flags, transformed clips, and appearances

- Tags: #bug #feature #conformance #rendering #pdf
- Evidence: `appendAnnotationAppearances` reads normal appearance streams and selects `/AS` when
  `/AP /N` is a state dictionary. Its form clip is an axis-aligned transformed bound. `/NoRotate`,
  `/NoZoom` and optional visibility remain open, and saving flattens appearances into page content.
- On physical page 18 of Artifex's Ghostscript color manual, Okular draws three red rectangles
  around figure references using `/Border [0 0 1]` and `/C [1 0 0]`. Scope previously omitted
  those marks. Solid rectangular link borders with an explicit RGB color now render when `/AP`
  and `/BS` are absent. Appearance streams retain precedence and link destinations stay intact.
  [Artifex Ghostscript color manual](https://raw.githubusercontent.com/ArtifexSoftware/ghostpdl/45f5dd5660d4ceabdc51171dde95daabd376e6c9/doc/GS9_Color_Management.pdf)
- A highlight annotation without `/AP`, as ReportLab writes it, paints nothing in Scope where
  Poppler draws the yellow band.
- `appendAnnotationAppearances` stops after the first 128 entries of a page's `/Annots`, links
  included, and reports no omission: later appearances (form values, stamps) silently vanish.
- Next: remove the 128-annotation limit with a fixture that has more, then paint text markup
  annotations that carry no appearance from their `/QuadPoints` and `/C`.
  Add fixtures for view and print flags and non-axis-aligned appearance clips, then retain
  annotation objects and their original appearance states on save. Cover `/BS`, dashed and
  rounded borders, and the remaining annotation color forms.
- Done when: flags, transformed clipping and layer visibility affect output, supported appearance
  states survive save/reopen, and existing annotation order and mapping stay intact.
- Related: std.gui.pdf.008, std.gui.pdf.047

### std.gui.pdf.005 — Extend PDF shading functions, radial geometry, and soft masks

- Tags: #feature #conformance #rendering #pdf
- Evidence: direct shadings cover Type 2 functions, Type 3 stitchings of Type 2 pieces (with
  Encode reversal and hard steps), and sampled (Type 0), PostScript calculator (Type 4) and nested
  stitching functions, which are approximated by up to 256 linear pieces split where a straight
  line leaves the curve by a 256th (`synthetic-shading-functions.pdf`, within 6 levels of
  `pdftoppm -r 72`; a saved copy writes the pieces, not the original function), and `/PatternType 2` patterns selected by `scn` paint their
  shading through filled paths (`synthetic-shading-patterns.pdf`, mean pixel difference 1.8
  against `pdftoppm -r 72`). Concentric radial shadings use the gradient brush for axis-aligned
  uniform transforms, as a ring or disc when an end is not extended (`synthetic-pattern-text.pdf`);
  a hard radial stitch step is aliased where Poppler is not. Text filled with a shading or tiling
  pattern paints the pattern through the glyph outlines (modes 0 only, fonts whose outlines
  resolve). Graphics-mask groups may flatten to image alpha on save, as on
  `perf_transparency_soft_masks.pdf`. Supported axial and concentric radial fills under an active
  alpha or luminosity mask now composite color and coverage at up to two samples per point and
  2,048 pixels per side. The fitted view, tiles and PNG export reuse that raster with the original
  shaped clip. Saving retains the masked result as an image. An unreadable mask stays diagnosable
  without showing the shading at full strength.
- Type 4 meshes (Matplotlib's Gouraud triangles) and nonconcentric circles (Cairo's radial
  gradients) are reported as omissions, and a stroke selected with a shading pattern paints
  nothing, where Poppler draws all three.
- Next: add nonconcentric radial, function-based and mesh shadings, antialias hard stitch steps, apply shading patterns to
  strokes and other text modes, honor a shading pattern's own `/ExtGState`, and retain vector
  shading and original function objects on save.
- Done when: supported axial and radial cases honor clips and masks at full output resolution,
  shading patterns fill and stroke paths and text, and the reader reports unsupported shadings by item.
- Related: std.gui.pdf.006, std.gui.pdf.022

### std.gui.pdf.006 — Expand PDF tiling patterns beyond bounded rectangle cells

- Tags: #bug #feature #investigate #conformance #rendering #pdf
- Evidence: `pdf.tiling.swg` covers bounded colored cells and uncolored Gray/RGB tints through
  a rectangle fast path, and general content-stream cells (multi-color, stroked, uncolored,
  overlapping XStep/YStep, turned matrices, non-rectangular fill paths) through a replay of the
  cell per tile (`synthetic-tiling-patterns.pdf`, mean difference 11 against `pdftoppm -r 72`,
  the rest being Poppler's one-pixel tile-grid shift and edge blending). A colored pattern needing more
  than 4096 tiles in one content stream, or a very fine one, paints the color its cell averages
  to (`synthetic-tiling-fine.pdf`, within 1 level of `pdftoppm -r 72` on average); an uncolored
  fine pattern still paints nothing, which the white-and-black cell render does not explain yet. Patterns fill text in mode 0 through its outlines but do not apply to strokes.
- Next: find why an uncolored cell renders empty in the averaging step, repeat a rasterized cell
  instead of one flat color for mid-size patterns, accept pattern strokes and text, and use
  `tiling_patterns_variations.pdf` and independent rasters to check phase against the reference.
- Done when: pattern fills of any tile count degrade gracefully, strokes and text accept
  patterns, and the reference cases match.
- Related: std.gui.pdf.005

### std.gui.pdf.007 — A soft-masked text run takes one coverage for the whole run

- Tags: #bug #design #conformance #rendering #pdf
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

### std.gui.pdf.008 — Apply PDF optional-content usage rules and session overrides

- Tags: #feature #conformance #rendering #api #pdf
- Evidence: rendering, search and copy use `/BaseState`, `/ON` and `/OFF` for marked content
  and `/OC` on objects, with the standard membership policies. Usage applications, visibility
  expressions and session overrides remain unsupported. Alexander Grahn's *The animate Package*
  uses both a screen and a print group with the same text and declares `/AS` rules for viewing,
  printing and export. Use its first page to distinguish event-specific visibility from the
  catalog's default state.
  [Author's original PDF](https://raw.githubusercontent.com/agrahn/animate/0b553a67a44dedc0e8870599b57774461cdf74d3/animate.pdf)
  · [PDF.js optional-content viewer](https://github.com/mozilla/pdf.js/blob/master/web/pdf_layer_viewer.js).
- Next: resolve visibility expressions and event-specific usage, then let the view override a
  layer's state for the session. Invalidate the affected page and text indexes together.
- Done when: print output follows its authored state and user overrides affect what is painted,
  searched and copied consistently.
- Related: app.scope.pdf.006


### std.gui.pdf.010 — Apply PDF text clipping and extend outline rendering

- Tags: #feature #conformance #rendering #font #pdf
- Evidence: on physical page 167 of Adobe's PDF Reference 1.0, Figure 12.4 uses mode 7
  and an embedded Type 1C glyph to limit a red image to the contours of the letter L. Okular
  renders the letter. Scope previously painted the entire red rectangle. Modes 4 to 7 now apply
  the combined contours of a complete text object backed by embedded fonts, horizontal or
  vertical (glyphs at the run's vertical origins), from `ET` until the graphics state restores
  its preceding clip. Modes 5 and 6 draw their stroke over the outlines like modes 1 and 2
  (`synthetic-text-modes.pdf`). Unresolved glyphs retain the previous rendering. Save writes the
  paint of modes 4 to 6 as modes 0 to 2 and mode 7 as invisible text, because the marks the clip
  cut keep their resolved clip path. With a non-embedded standard-14 font, mode 7 followed by
  `sh` clips to the substitute face's outlines placed at the item's advances
  (`synthetic-text-clip.pdf`, mean difference 2.1); a code without a substitute glyph, and a
  vertical run without an embedded program, leave the clip unresolved.
  [Adobe PDF Reference 1.0](https://raw.githubusercontent.com/adobe/dc-acrobat-sdk-docs/5dfd7142be9b37fdfcd3e6d223ff1aca4c1af170/docs/pdfstandards/pdfreference1.0.pdf)
- Next: resolve vertical runs of substitute faces and unresolved substitute codes, Type3
  glyphs, and write the text clip itself (the original mode) instead of lowering it.
- Done when: clipping modes affect subsequent paint, supported strokes retain width and color,
  and save/reopen preserves those effects or reports the unsupported case.

### std.gui.pdf.011 — Type3 glyph coverage is partial

- Tags: #feature #conformance #rendering #font #pdf
- Evidence: playback handles single-fill `d0` and `d1` glyphs, including bounded Flate
  stencils. On physical page 3 of Artifex's GhostPDL manual, Okular renders the round
  list bullets from a Type3 glyph that paints one inline 30 × 32 one-bit mask. Scope
  previously fell back to an accent at each bullet. The bounded `d1` path now reads an
  unfiltered one-bit inline stencil under the glyph's image matrix, including inverse
  decode, and caches the resulting shape. Glyph-local resources, additional image filters
  and programs with more than one paint operation remain incomplete.
  [Artifex GhostPDL manual](https://raw.githubusercontent.com/ArtifexSoftware/ghostpdl/45f5dd5660d4ceabdc51171dde95daabd376e6c9/doc/pclxps/ghostpdl.pdf)
- Next: cover additional stream filters and glyphs using resources, general matrices or multiple
  paint operations. Keep unsupported bitmap forms on the fallback path.
- Done when: Type3 glyphs use supported content operations under their own resources and matrix
  and preserve advance, search text, inherited opacity for colored `d0` and current fill for `d1`.

### std.gui.pdf.012 — Finish PDF DCT parameters and decode-range coverage

- Tags: #feature #test #conformance #rendering #image #pdf
- Evidence: direct Gray, RGB, and CMYK paths apply `/Decode`, including covered color keys and
  device CMYK soft and stencil masks. The terminal DCT filter reads its own parameters through
  wrappers. Other DCT parameters and ICC-resolved color paths still need coverage.
- Next: add fixtures that vary the remaining DCT parameters and `/Decode` ranges in resolved
  color spaces, including masked inputs, then compare them to an independent reader.
- Done when: supported DCT paths honor ranges, masks, and color-space parameters and clearly
  identify unsupported combinations.
- Related: std.gui.pdf.002

### std.gui.pdf.014 — Decode additional PDF JBIG2 dictionaries and regions

- Tags: #feature #conformance #security #image #pdf
- Evidence: current references cover bounded MMR and arithmetic generic regions, template 0 and
  2 arithmetic dictionaries, and MMR halftones with OR composition. Standard Huffman tables now
  cover direct symbols in raw or MMR collective bitmaps and horizontal text with left-reference
  corners, including local and global dictionaries in the same strip.
- Next: add explicit Huffman tables and refinements, arithmetic halftones and remaining
  composition modes, template 1 and 3 dictionaries, and right-corner or transposed text placement.
- Done when: independent public references cover these regions, shared dictionary combinations,
  and bounded rejection of unsupported inputs.
- Related: std.gui.pdf.002, std.gui.pdf.015

### std.gui.pdf.015 — Extend PDF JPEG 2000 beyond bounded device and tint layouts

- Tags: #feature #conformance #rendering #image #pdf
- Evidence: direct device spaces and some bounded tint functions already decode. The two-ink
  DeviceN control uses a constant-zero tint. General DeviceN, custom ink profiles, and other
  component layouts still need fixtures. Reduced previews are independent of full-size loading.
- Next: add general DeviceN and custom profile cases and isolate additional component layouts and
  calculator operators. Compare source planes with OpenJPEG and rendered pixels with a reference.
- Done when: those layouts preserve colors and alpha through reading and saving, and unsupported
  combinations remain explicit and bounded.
- Related: std.gui.pdf.002.

### std.gui.pdf.018 — Expose common Dublin Core fields from PDF XMP

- Tags: #feature #conformance #api #pdf
- Evidence: `Reader.loadXmpPacket` exposes the packet and `Document` preserves it when saving;
  callers still need to parse it to get common fields. Swag Scope has its own UTF-8 reader of
  these fields (`readXmp` in `apps/modules/swagscope/src/mediainfo.swg`).
- Next: move that typed reading behind the engine API and expose common Dublin Core values while
  preserving the original packet bytes and encoding.
- Done when: focused fixtures expose the selected fields, maintain packet round trips, and
  handle absent or malformed optional metadata explicitly.

### std.gui.pdf.019 — Author and save composite PDF fonts beyond Windows-1252

- Tags: #feature #conformance #i18n #api #font #pdf
- Evidence: authored and edited text still use the standard faces and Windows-1252. Retained
  horizontal CID runs can preserve their program and mappings, but saving vertical runs fails.
  Inherited CMaps, additional predefined vertical maps, and general GB1 code coverage remain open.
- Next: embed and subset authored TrueType/OpenType programs with Type0, Identity-H, and
  `/ToUnicode`, keeping standard faces as the default. Add independent vertical and inherited
  CMap fixtures before changing their save path.
- Done when: authored non-Latin text remains searchable and copyable, the standard path stays
  font-free by default, supported vertical runs can save, and errors identify unrepresentable text.
- Related: std.gui.pdf.020

### std.gui.pdf.020 — Merge, split and reorder PDF page object graphs

- Tags: #feature #conformance #api #pdf
- Evidence: `Document.addPage` and `removePage` operate on decoded pages. Saving rewrites their
  content from items. There is no object-level import, insert or reorder operation.
  [Apache PDFBox PDFMergerUtility](https://github.com/apache/pdfbox/blob/trunk/pdfbox/src/main/java/org/apache/pdfbox/multipdf/PDFMergerUtility.java).
- Next: copy and renumber page objects and their resource graphs without redrawing, then add
  insert-at-index and reorder operations with a policy for destinations and inherited attributes.
- Done when: pages from two independent documents can be split, inserted and reordered while
  preserving their compatible content streams, resources and page geometry. Removed-page
  destinations have a defined result, and an independent reader verifies the merged result.
- Related: std.gui.pdf.019, std.gui.pdf.024

### std.gui.pdf.022 — Retain graphical soft masks without expanding encoded PDF images

- Tags: #feature #optim #conformance #memory #image #pdf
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

- Tags: #feature #conformance #api #pdf
- Next: add compressed object streams behind the existing binary cross-reference stream and
  incremental saves for documents opened from files. The full rewrite limitation is tracked in
  std.gui.pdf.020.
- Done when: independent readers resolve objects in compressed streams and a file-based save
  appends a valid update while preserving the original byte prefix.
- Related: std.gui.pdf.020

### std.gui.pdf.025 — Rebaseline PDF decode cost against MuPDF

- Tags: #optim #test #pdf
- Evidence: the last whole-corpus MuPDF 1.28.2 comparison covered 360 pages across 16 files.
  Its roughly 4.9× ratio predates image sharing and XObject reuse.
- Next: repeat the alternated Release `Reader.open` and `Reader.loadPage` comparison on a quiet
  machine. Separate image decode from page-item preparation inside `decodePage`.
- Done when: the same corpus decodes within twice MuPDF under the same measured conditions.

### std.gui.pdf.029 — Cancel and bound PDF decoding and rendering

- Tags: #optim #security #robustness #concurrency #ui #pdf
- Evidence: page and text workers own the authenticated snapshot and parser independently of
  the viewer. Closing or replacing a document detaches those workers and prevents late
  publication. Scrolling outside the visible page range and its neighbors requests cancellation
  of a superseded decode. Decode checks cancellation between content operators and at major
  parsing and decode boundaries and reports a typed result even when a read allows partial pages.
  Initial page preparation checks cancellation between shapes. Zoom preparation still joins to
  protect resident page geometry, and native Windows raster teardown still joins its executor
  before releasing surfaces.
- Next: establish a work budget inside expensive individual image, font and path operations.
  Bound the remaining preparation and raster waits, and measure layered Windows bitmap presentation
  during dense tile refinement.
- Done when: dense decode, preparation and presentation each honor their budget and a maximized
  dense page keeps processing input throughout tile refinement.
- Related: std.pixel.020, std.pixel.image.057

### std.gui.pdf.030 — Corpus rendering has no fixed page goldens

- Tags: #test #rendering #pdf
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

### std.gui.pdf.031 — Define a document-wide PDF resource budget

- Tags: #design #security #memory #api #pdf
- Evidence: the corpus is small. Generated tests cover cross-reference repair and incremental
  updates, and filter tests cover truncated input. Per-operation limits exist, but opening and
  indexing have no single contract for aggregate resource use.
- Next: measure mapped snapshot size separately from indexes, decoded objects and pages. Add
  small recovery and resource-limit cases and a generated large-scan fixture to exercise the
  documented limits.
- Done when: callers can distinguish bounded refusal from format failure, lazy access remains
  available for valid large files and the accounting covers nested resource families.

### std.gui.pdf.036 — One worker serializes visible-page decoding

- Tags: #optim #concurrency #ui #pdf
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

### std.gui.pdf.037 — Account for all retained PDF page resources

- Tags: #bug #memory #gpu #pdf
- Evidence: `PdfResidentPage.measure` records `Page.memoryUsage`. `PdfPageCache.memoryUsage`
  adds the cached text paint bounds and tile paint index. It does not consistently include the
  text search index, resolved font storage, fitted output, tiles and textures.
- Next: state which CPU and GPU allocations the budget covers, and include each retained resource
  without double-counting shared typefaces. Measure the accounting before and after eviction.
- Done when: decode, first paint, text indexing and zoom update the documented accounting,
  eviction respects it outside pinned pages, and a corpus comparison states the remaining error.
- Related: std.pixel.027, std.gui.pdf.036

### std.gui.pdf.039 — PdfView cannot fit a selected region to the viewport

- Tags: #feature #ui #api #pdf
- Evidence: `PdfZoomMode` (`controls/pdf/view.swg`) exposes FitPage, FitWidth, and Free; no
  operation derives zoom and scroll position from a selected page-space region.
- Next: define whether Fit Selection accepts text bounds, an explicit rectangle, or both, and
  implement it using the same page-to-viewport transforms as selection and search highlighting.
- Done when: fitting a nonempty region keeps it visible with defined padding, empty selection
  has a defined result, and selection spanning pages works in every supported layout.

### std.gui.pdf.040 — PdfView cannot move a text caret or extend selection from the keyboard

- Tags: #feature #ui #a11y #pdf
- Evidence: the widget already supports pointer selection across pages, double-click word
  selection, Ctrl+A and Ctrl+C. Arrow keys scroll; they do not move a text caret or extend a
  selection. `pdfview.swg` protects cross-page pointer copy.
- Next: add keyboard movement and selection extension over the existing `PdfTextPosition` model,
  preserving pointer behavior and distinguishing text navigation from viewport scrolling.
- Done when: keyboard selection crosses words, lines, and pages, respects modifiers, reveals
  its caret, and survives lazy page loading with tests at the widget boundary.
- Related: std.gui.pdf.041

### std.gui.pdf.041 — PDF copy has no choice between logical and visual text order

- Tags: #feature #design #ui #i18n #api #pdf
- Evidence: `PdfView.selectedText` joins each selected page's indexed text with line feeds in
  one extraction order. On physical page 2 of Adobe's PDF Library SDK datasheet, Scope copies
  `Adobe PDF Library SDK benefits Functionality` on one line and interleaves the sidebar with
  the body. The authored structure and Okular's selection copy finish the sidebar's platform
  list before the `Functionality` heading. The original PDF has
  SHA-256 `d9c432767e3f75e09c93f652e7904271cfdcf565b05fb471e3ee3683e46507f8`.
  [Adobe PDF Library SDK datasheet](https://raw.githubusercontent.com/adobe/dc-acrobat-sdk-docs/5dfd7142be9b37fdfcd3e6d223ff1aca4c1af170/docs/pdflsdk/pdfldatasheet.pdf)
- Next: define logical and visual copy orders against the retained glyph/source coordinates,
  including columns, bidirectional runs, and page boundaries. Prefer authored text order when
  available and let callers select the policy.
- Done when: both forms preserve their documented order on independent text fixtures and
  copying a selection retains its exact range across pages.
- Related: std.gui.pdf.040, std.gui.pdf.042, std.gui.pdf.049

### std.gui.pdf.042 — PdfView has no reflow reading mode

- Tags: #feature #design #ui #rendering #a11y #pdf
- Evidence: `PdfView` paints positioned page items; zoom and page layout preserve the source
  geometry. Neither the widget nor its text index composes a reading surface whose lines wrap
  to the viewport width.
- Next: define a reading-order contract and the supported text subset before composing a reflow
  surface, retaining a route from reflowed text to its source page and selection coordinates.
- Done when: supported text reflows on resize without losing search or selection, unsupported
  structures have an explicit fallback, and multi-column fixtures protect the chosen order.
- Related: std.gui.pdf.041, std.gui.pdf.049

### std.gui.pdf.043 — Store a page item's representation in a tagged union

- Tags: #refactor #memory #language #pdf
- Evidence: `Pdf.Item` keeps its text (`String` and two arrays), path (`LinePathList`) and image
  (`Image`) storage alive whatever its `kind`, and its accessors test `kind` by hand
  ([item.swg](../std/modules/gui/src/controls/pdf/item.swg)).
- Next: move the text, path and image members under `union(ItemKind)`, keeping the transform,
  colors, clip, blend and mask beside it; turn `createText`, `createPath` and `createImage` into
  case transitions and the `kind` tests into `is` and `switch`; run the PDF tests and the Swag
  Scope PDF viewer tests.
- Done when: an item holds only its own kind's storage, and the PDF module and viewer tests pass.
- Related: language.design.055.

### std.gui.pdf.044 — Profile remaining PDF tint and 16-bit CMYK key conversion

- Tags: #optim #simd #rendering #image #pdf
- Evidence: packed device, indexed and mask paths already cover the common fixtures. Public
  indexed, RGB16, CMYK, and ICCBased loads can beat PDFium end to end even though Swag eagerly
  materializes decoded pixels. Measure conversion separately to determine its share.
- Next: benchmark ICC/tint conversions and the generic 16-bit CMYK color-key path before
  vectorizing. Retain the scalar tail and verify inclusive sample keys before `/Decode` mapping.
- Done when: remaining bit-depth, mask, decode-range and indexed-space fixtures preserve pixels,
  and separate conversion benchmarks justify any retained kernel.
- Related: std.core.042, std.core.044, std.core.047.

### std.gui.pdf.045 — Reduce remaining PDFium rendering gaps on reference pages

- Tags: #optim #conformance #rendering #pdf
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

### std.gui.pdf.047 — Extend the inert annotation and AcroForm inventory

- Tags: #feature #conformance #api #pdf
- Evidence: `Reader.loadInventory` lists every annotation with subtype, displayed bounds,
  contents, author, name, date, flags and appearance presence, and every AcroForm terminal field
  with its qualified name, kind, inherited flags, saved text or state, choices and widget page.
  It also lists signature values as stored, JavaScript actions without their text, optional
  content groups and the permission flags, decrypting strings of RC4 and AES files, and runs no action.
  Markup geometry (`/QuadPoints`, `/C`, `/IRT` replies, popups), multi-value choices, rich text,
  radio-button groups with several widgets and the `/MK` and `/DA` presentation of a widget are
  not read. PDF.js exposes these.
  [PDF.js annotation layer](https://github.com/mozilla/pdf.js/blob/master/src/display/annotation_layer.js).
- Next: add markup geometry and reply relationships, multi-select values and radio groups, and
  verify field values against Poppler on a file produced by a third-party form tool.
- Done when: callers can inspect highlight geometry, reply threads, multi-select and radio values
  of fixtures from independent producers, with actions and dynamic content still inert.
- Related: std.gui.pdf.003, app.scope.pdf.006

### std.gui.pdf.048 — Read portfolio structure and related files of PDF attachments

- Tags: #feature #conformance #security #api #pdf
- Evidence: `Reader.loadInventory` enumerates catalog, associated-file and file-attachment
  annotation embedded files with their authored name, description, media type, size,
  modification date and relationship, and `Reader.readAttachment` returns the decoded bytes
  with an optional size bound. A bounded read supports only raw or single-Flate streams. A
  portfolio's `/Collection` schema and folder tree, related-file arrays (`/RF`), checksums and
  per-attachment URL file specifications are not read.
  [PDF.js attachment viewer](https://github.com/mozilla/pdf.js/blob/master/web/pdf_attachment_viewer.js).
- Next: read the portfolio folder hierarchy and schema, verify `/CheckSum` when present, and
  support bounded reads of other lossless filters.
- Done when: a portfolio fixture lists its folder structure, a stored checksum is compared with
  the extracted bytes, and bounded reads accept every lossless filter the unbounded read supports.
- Related: app.scope.pdf.006

### std.gui.pdf.049 — Read tagged PDF structure and replacement text

- Tags: #feature #conformance #a11y #api #pdf
- Evidence: `loadPageText` builds a geometry-ordered `TextIndex`. `decodePage` has no marked-content
  text mapping or structure-tree reader, so semantic roles, `/ActualText` and `/Alt` cannot guide
  copy, reading order or assistive output. [PDF.js structure tree](https://github.com/mozilla/pdf.js/blob/master/web/struct_tree_layer_builder.js).
- Next: expose the page's role tree and map marked content to existing page text and geometry.
  Preserve coordinate-based fallback for untagged and partially tagged pages.
- Done when: fixtures cover tagged columns, lists, ligatures with replacement text, image
  descriptions and untagged fallback, and structure locators reveal the corresponding marks.
- Related: std.gui.pdf.041, std.gui.pdf.042

### std.gui.pdf.050 — Verify queued PDF workers across file replacement and close

- Tags: #test #validate #concurrency #windows #pdf
- Evidence: a held native page worker still owns the original snapshot when the viewer closes
  and opens its replacement. The replacement supplies the presented geometry and searchable text,
  and the old worker is released after it exits. Existing tests also replace an encrypted file
  before forking and remove an encrypted PDF while its open viewer searches the second page.
- Next: exercise the same replacement with a held native tile on a real Windows surface.
- Done when: each published page or tile belongs to the opened snapshot, and a delayed worker
  releases the old snapshot without publishing after close.
- Related: std.gui.pdf.029, std.gui.pdf.036

### std.gui.pdf.051 — Composite isolated and knockout PDF transparency groups

- Tags: #bug #feature #conformance #rendering #pdf
- Evidence: isolated RGB groups composite overlapping marks against transparent coverage before
  applying the outer opacity, mask and blend mode. A render that needs the isolated result stores
  at most two samples per PDF point and reduces density to fit 2,048 pixels per side. Normal
  source-over groups with no outer compositing effect keep their vectors. Raster work is also
  limited per page. Partial reads report a fallback when the budget is exhausted or a knockout
  group uses ordinary overlap. Text runs remain available for selection and search.
- Next: retain vector group marks when zoom or export needs more resolution, support non-isolated
  backdrop composition and knockout, and honor the group's authored blending color space.
- Done when: isolated and nonisolated groups blend against the expected backdrop, knockout marks
  affect only their group, and nested groups and soft masks agree with an independent renderer
  across tile and full-page output.
  [PDF.js group evaluation](https://github.com/mozilla/pdf.js/blob/master/src/core/evaluator.js).
- Related: std.gui.pdf.005, std.gui.pdf.007, std.gui.pdf.022

### std.gui.pdf.053 — Extend PDF vector spot colors beyond sampled CMYK separations

- Tags: #feature #conformance #rendering #image #pdf
- Evidence: a vector `Separation` with a single-input, first-order sampled function now uses its
  authored `DeviceCMYK` alternate. The Pantone logo on page 1 of two Adobe guides renders blue
  in Scope and Okular. Scope uses its existing device CMYK conversion, which yields a lighter
  blue than Okular on these pages. The sampled route accepts up to 4,096 samples and either an
  unfiltered stream or a direct Flate filter without parameters. Other vector tint functions and
  multiple ink components still use the neutral fallback.
  [Adobe XMP Toolkit SDK Programmer’s Guide](https://raw.githubusercontent.com/adobe/XMP-Toolkit-SDK/7093513bd3caaad29da01db0f275d88a39d6bcc2/docs/XMPProgrammersGuide.pdf)
  · [Adobe Partner’s Guide to XMP for Dynamic Media](https://raw.githubusercontent.com/adobe/XMP-Toolkit-SDK/7093513bd3caaad29da01db0f275d88a39d6bcc2/docs/DynamicMediaXMPPartnerGuide.pdf)
  · [Okular](https://okular.kde.org/)
- Next: cover additional vector alternate spaces and tint-function types, then evaluate multiple
  input channels in `DeviceN`. Apply the document's color calibration to vector alternates.
- Done when: vector fills and strokes reproduce their authored tint across the supported
  alternate spaces, calibrated colors agree with an independent renderer, and malformed tint
  data leaves a readable page with bounded decoding work.
- Related: std.gui.pdf.015, std.gui.pdf.044, std.gui.pdf.045

### std.gui.pdf.054 — Calibrate PDF DeviceCMYK rendering

- Tags: #bug #conformance #rendering #image #pdf
- Evidence: Figure 3 on physical page 18 of the Ghostscript color manual uses a DeviceCMYK
  vector fill beside an authored DeviceRGB control. At the center of the lower oval Scope gives
  RGB `(0, 25, 230)` and Okular gives `(42, 62, 146)`. Both show `(37, 64, 143)` at the center
  of the upper RGB oval. The PDF declares no output intent, so the difference exposes the
  readers' conversion defaults. The image and vector colors should be able to share a
  declared conversion when the document or caller provides one.
  [Artifex Ghostscript color manual](https://raw.githubusercontent.com/ArtifexSoftware/ghostpdl/45f5dd5660d4ceabdc51171dde95daabd376e6c9/doc/GS9_Color_Management.pdf)
- Next: distinguish document output intents and default color spaces from the viewer's fallback
  profiles. Use the same declared source and display profiles for vector and image conversion,
  and preserve the existing fallback when profiles are unavailable.
- Done when: a shared profile reproduces reference CMYK swatches within a measured tolerance
  in vector fills, images and exported page pixels, with a documented fallback for uncalibrated
  files and a DeviceRGB control that preserves its source colors.
- Related: std.gui.pdf.044, std.gui.pdf.053, std.pixel.image.019

### std.gui.pdf.055 — Match Poppler's image sampling phase and downscale coverage

- Tags: #bug #conformance #rendering #image #pdf
- Evidence: `synthetic-image-sampling.pdf`, `synthetic-image-smooth.pdf` and `pdf.interpolation.swg`
  show the CPU path reproducing Poppler's Splash sampling: images with a soft mask, color key,
  stencil mask or rotation replicate from a fourfold magnification (any upscale for stencils),
  smaller enlargements and `/Interpolate true` sample at `i * source / device` with no half-pixel
  offset, and turned images are point sampled with hard edges (or prescaled smoothly when they
  ask for it), all within antialiasing differences of `pdftoppm -r 72`. A turned image's bounds
  can differ from Poppler's by a pixel at the edge. The CPU export path reduces opaque images that
  shrink on both axes with an area filter. The fitted and tiled viewer now filters opaque scans
  before uploading the device-sized texture, including quarter-turn placements. Eligible smooth
  enlargements use the same source sampling phase as the CPU export. The Vulkan interpolation
  test checks scan coverage, the enlargement phase and the replacement texture after zooming.
- Next: compare obliquely turned images and images with one shrinking axis against Poppler, then
  choose the coverage filter for those placements. Capture masked scans separately to establish
  the expected treatment of color-key and soft-mask edges.
- Done when: scan strokes remain legible down to thumbnail size for upright and turned images,
  and supported mask edges match the independent reference in fitted and tiled views.
- Related: std.gui.pdf.045

### std.gui.pdf.056 — Open large PDFs without copying the entire file before first paint

- Tags: #optim #design #memory #startup #pdf
- Evidence: the mapped PDF reader copies the complete source into a private snapshot before
  indexing the PDF or decoding its first visible page. The snapshot keeps pages, text and
  printing consistent if the original file changes.
- Next: measure copy time and bytes read separately on local and mounted inputs. Evaluate cheap
  immutable snapshots where the platform supports them and bounded reads from a revision-checked
  source where it does not.
- Done when: the first page can render without a full upfront copy on supported storage, and
  replacement, truncation or modification cannot mix revisions across page workers or printing.
- Related: std.gui.pdf.029, std.gui.pdf.031, std.gui.pdf.050, app.scope.viewers.009

### std.gui.pdf.057 — Map non-embedded Symbol and ZapfDingbats text to its characters

- Tags: #bug #conformance #rendering #i18n #font #pdf
- Evidence: text set in a non-embedded ZapfDingbats or Symbol font, as in ReportLab check boxes,
  shows the Latin letters of its codes (`nnnnnnn`) instead of the symbols they select.
- Next: decode both standard fonts through their built-in encodings to Unicode, then draw the
  characters with a fallback face that has them.
- Done when: such text shows, copies and searches as its symbols, and a character without a glyph
  is reported instead of shown as another one.

### std.gui.pdf.058 — Explain a wrong fill inside an isolated PDF group

- Tags: #bug #investigate #rendering #pdf
- Evidence: on a Cairo-generated page, a path of short lines and circle curves filled inside an
  isolated group at half opacity covers a large trapezoid reaching the corner of the path's bounds.
  Poppler fills a thin sliver there. The cause is unknown.
- Next: reduce the path to a one-page fixture outside and inside the group, to tell a Pixel fill
  defect from a group raster one.
- Done when: the reduced page matches Poppler and a test covers the cause.
- Related: std.gui.pdf.051

### std.gui.pdf.059 — Profile the JBIG2 bitmap pages, 40 times slower than PDFium

- Tags: #optim #investigate #image #pdf
- Evidence: in [the PDF benchmark](../bench/pdf-benchmark/reports/results.md), the `bitmap-*` pages of
  PDF.js, such as `bitmap-mmr.pdf`, take about 145 ms in Swag and 3.5 ms in PDFium. The stage that costs
  is not known.
- Next: measure open, load and render on one of these pages, then profile the dominant stage.
- Done when: the cost is explained, and reduced or recorded as intended.
- Related: std.gui.pdf.014, std.gui.pdf.025
