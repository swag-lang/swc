# TrueType Backlog

This backlog covers `std/truetype`, measured against the font libraries it competes with:
FreeType, stb_truetype, HarfBuzz for shaping, and msdfgen for distance fields.

Evidence, investigations, and intended outcomes owned by `std/modules/truetype` stay together
here. Compiler issues belong in [std.compiler.md](std.compiler.md). Language changes belong in
[language.design.md](language.design.md). [README.md](README.md) has the whole layout.


## Entries

### std.truetype.002 — WOFF2 containers are rejected

- Tags: #feature #conformance #rendering #font #archive
- Evidence: `Face` and `FontSource` normalize WOFF1 through `inflateWoff`. WOFF2 needs
  `Compress.Brotli.decompress` and reconstruction of transformed `glyf`, `loca` and `hmtx` tables.
  [FreeType WOFF2 loader](https://github.com/freetype/freetype/blob/master/src/sfnt/sfwoff2.c)
- Packaging evidence: the 14 built-in GUI faces present in Scope's Linux Release
  image total 2,143,700 bytes with the current zlib encoding. An independent WOFF2
  encode of each face totals 1,537,252 bytes, before decoder and metadata costs.
  Check first-frame font loading and outline, metrics and raster parity before
  switching built-in faces.
- Next: add WOFF2 directory and table reconstruction, then run
  those bytes through the normal sfnt face, collection and metadata entry points.
- Done when: standalone and collection fixtures match reference sfnt outlines, names and metrics,
  and truncated Brotli data or invalid transforms fail cleanly.

### std.truetype.003 — No GSUB single-substitution processing

- Tags: #feature #conformance #i18n #font
- Evidence: `GSUB` is not read. `src/gpos.swg` handles only pair adjustment, but it already has
  coverage tables and class definitions in both formats, value-record decoding, and
  extension-lookup resolution, all of which GSUB reuses.
- Next: implement single-substitution lookups over that lookup navigation, with unsupported
  lookup kinds reported or documented.
- Done when: a font fixture applies single-substitution lookups through the shaping API with
  the expected glyph IDs and clusters, while unsupported lookup kinds have an explicit result.
- Related: std.truetype.008, std.truetype.004, std.truetype.005, std.truetype.006,
  std.truetype.007

### std.truetype.004 — No GSUB multiple-substitution processing

- Tags: #feature #conformance #i18n #font
- Next: implement multiple-substitution lookups independently of the single-substitution path.
- Done when: a multiple-substitution fixture expands one glyph into the expected sequence
  without losing source-cluster mapping, independently of single-substitution tests.
- Related: std.truetype.003

### std.truetype.005 — No GSUB alternate-substitution processing

- Tags: #feature #conformance #i18n #api #font
- Next: implement alternate selection with an explicit feature/user-choice contract.
- Done when: a fixture exposes alternate glyph choices under an explicit feature or user
  selection, with a deterministic default and stable cluster mapping.
- Related: std.truetype.003

### std.truetype.006 — No GSUB ligature-substitution processing

- Tags: #feature #conformance #i18n #font
- Next: implement ligature substitution for declared features such as `liga`, including
  cluster mapping.
- Done when: a declared `liga` fixture substitutes the expected glyph for a sequence and maps
  the resulting ligature back to every source cluster it covers.
- Related: std.truetype.003

### std.truetype.007 — No GSUB contextual-substitution processing

- Tags: #feature #conformance #i18n #font
- Next: implement contextual and chaining-context application over the other supported
  substitution lookups.
- Done when: contextual and chaining lookups apply supported substitutions in font order to
  representative fixtures, while malformed references fail without reading outside table
  bounds.
- Related: std.truetype.003, std.truetype.004, std.truetype.005, std.truetype.006

### std.truetype.008 — Shaping has no decided module boundary

- Tags: #design #i18n #api #font
- Next: decide whether shaping stays in `truetype` or becomes a separate module above face
  parsing. Record the ownership and dependency rule before the shaping API expands.
- Done when: a recorded module decision assigns face parsing, shaping state, and Pixel
  consumption without a dependency cycle, and one small public shaping example compiles under
  that boundary.
- Related: std.truetype.003, std.truetype.009, std.truetype.012

### std.truetype.009 — Combining marks ignore GPOS attachment

- Tags: #feature #conformance #rendering #i18n #font
- Evidence: `gpos.swg` reads pair adjustment only, with no mark-to-base lookups.
- Next: implement mark-to-base positioning so combining accents use the base glyph's anchors.
- Done when: a combining-mark fixture reads GPOS base and mark anchors and places the mark at
  the expected coordinates rather than at the base advance.
- Related: std.truetype.003, std.truetype.010, std.truetype.011

### std.truetype.010 — No GPOS mark-to-ligature attachment

- Tags: #feature #conformance #i18n #font
- Next: position marks against the selected component anchors of a ligature glyph.
- Done when: a fixture attaches marks to the selected component anchors of a ligature and
  preserves component and cluster identity through shaping.
- Related: std.truetype.009, std.truetype.006

### std.truetype.011 — No GPOS mark-to-mark attachment

- Tags: #feature #conformance #i18n #font
- Next: position one combining mark relative to another independently of base and ligature
  attachment.
- Done when: a fixture places a second combining mark relative to the first mark's anchor, with
  the expected position independent of base and ligature attachment.
- Related: std.truetype.009

### std.truetype.012 — Arabic text is not shaped

- Tags: #feature #rendering #i18n #font
- Evidence: with the published Amiri Regular face at 64 px, Scope Linux Release draws
  `سلام` as isolated forms in input order. FreeType with RAQM and HarfBuzz draws the
  right-to-left sequence with the joined initial and medial forms and lam-alef shaping.
  [Amiri Regular](https://github.com/google/fonts/blob/0971bed9ebd93c249db44ee5a31ec097da47fe24/ofl/amiri/Amiri-Regular.ttf)
- Next: implement Arabic joining forms, direction-aware cluster processing, and required
  feature application end to end.
- Done when: representative Arabic text receives joining forms, direction-aware cluster order,
  and required features with glyph IDs and positions checked against a reference fixture.
- Related: std.truetype.003, std.truetype.009, std.truetype.013, std.truetype.014

### std.truetype.013 — Indic text is not shaped

- Tags: #feature #i18n #font
- Next: implement one explicitly named Indic shaping model, reordering, conjunct formation, and
  required features as its own script-support deliverable.
- Done when: one explicitly named Indic script has tested reordering, conjunct formation,
  required features, and source-cluster mapping against reference shaping output.
- Related: std.truetype.003, std.truetype.009

### std.truetype.014 — Thai marks are not shaped

- Tags: #feature #i18n #font
- Next: implement Thai mark ordering and positioning independently of Arabic and Indic support.
- Done when: Thai marks are ordered and positioned for representative base and stacked-mark
  sequences with glyph IDs and offsets checked against reference fixtures.
- Related: std.truetype.009

### std.truetype.015 — Variable fonts load only at their default instance

- Tags: #feature #conformance #rendering #font
- Evidence: TrueType opens the default outlines. The CFF2 decoder uses the default normalized
  coordinates and SFNT advances. The Source Sans 3 and Source Serif 4 fixtures cover local
  subroutines, multiple variation data records, and font dictionary selection. Axis selection
  and metric variation remain unavailable.
- Next: read `fvar` axes and apply `gvar` deltas to TrueType outlines for a named instance.
  Extend CFF2 blending to use the selected coordinates, including `avar` normalization and
  `HVAR` metrics. Apply `VVAR` and `MVAR` where a selected design changes vertical or global metrics.
- Done when: default and non-default instances of representative TrueType and CFF2 variable
  fonts produce expected outlines and metrics across supported axes, with invalid variation
  tables rejected.

### std.truetype.017 — No `sbix` color bitmap strikes

- Tags: #feature #conformance #rendering #image #font
- Next: decode and select `sbix` strikes independently of layered COLR glyphs.
- Done when: a fixture selects the documented `sbix` bitmap strike for requested pixel sizes,
  decodes its image, and falls back predictably when no usable strike exists.
- Related: std.truetype.018

### std.truetype.018 — No CBDT/CBLC color bitmap strikes

- Tags: #feature #conformance #rendering #image #font
- Next: decode and select CBDT/CBLC strikes independently of Apple's `sbix` container.
- Done when: a fixture selects and decodes the expected CBDT/CBLC color strike across requested
  sizes, including a malformed-table failure case.
- Related: std.truetype.017

### std.truetype.019 — No SVG glyph table

- Tags: #feature #conformance #security #rendering #image #font
- Next: parse and render the OpenType SVG table through Pixel's SVG support, with explicit
  recursion and resource limits.
- Done when: an OpenType SVG glyph renders through Pixel with the expected bounds and colors,
  while external resources, recursive references, and oversized data are bounded or rejected.
- Related: std.pixel.001

### std.truetype.021 — TrueType bytecode hinting

- Tags: #feature #conformance #rendering #font
- Evidence: `Face.hintVertical` is a vertical hinting heuristic, not the TrueType interpreter;
  `fpgm`, `prep` and `cvt ` are not executed. FreeType exposes hinting and no-hinting load modes.
  [FreeType glyph loading](https://github.com/freetype/freetype/blob/master/include/freetype/freetype.h)
- Next: compare small hinted sizes against FreeType, measuring the prominent stems and advance
  differences across Latin and CJK fixtures before choosing the interpreter scope.
- Done when: a bounded interpreter covers the justified fixtures with expected pixel outlines
  and advances and rejects malformed instruction data safely, or the measurements close the item.

### std.truetype.022 — Reduce high-ppem raster cost and evaluate multi-point MSDF

- Tags: #optim #investigate #rendering #font
- Evidence: the paired FreeType 2.14.3 no-hinting comparison at 256 and 512 px gives median
  Swag/FreeType ratios of 1.13 and 1.59; the 20–128 px matrix gives 0.66. At 512 px, Lato
  Greek/Cyrillic, DejaVu Sans Latin, and Source Sans 3 Latin have the largest gaps. In a separate
  159-case comparison, 48 outline CRCs differ despite equal point totals, mostly at 64 px.
- Next: profile high-ppem curve flattening and per-edge accumulation, including CJK and Latin.
  Isolate the coordinate differences and benchmark multi-point MSDF distance separately.
- Done when: raster and MSDF benchmark decisions cover small and large glyphs and goldens stay
  within declared coverage and distance tolerances.
- Related: std.core.044, std.core.047.

### std.truetype.023 — Large CJK fonts spend most of their open time acquiring outlines

- Tags: #optim #startup #font
- Evidence: Swag leads Pillow 12.3.0 with FreeType 2.14.3 on 128 of 167 single-worker
  pathname cases at 20 ppem. The remaining 39 include 38 CJK cases. The largest gaps
  are on standalone files whose required `glyf` outlines occupy 97–98.4% of their bytes.
  The comparison checks glyph indices, advances, bitmap dimensions, and pixel checksums
  between Swag builds.
- Evidence: Pillow and native FreeType can map the file and read the glyph on demand.
  With independent whole-file copies in a 28-case native comparison of additional CJK
  fixtures, Swag leads 12 of 19 standalone cases and all nine collection cases. Swag
  can copy only the selected collection member. Five large standalone losses range
  from 1.4% to 5.4% with equal copies. File edits remain a test of snapshot isolation.
- Evidence: four requested workers cut open and render time by 19–43% across 16 cases
  eligible for parallel reads. OverlayFS on the measured host rejects reflink.
- Next: compare acquisition on a filesystem that supports independent snapshots and
  compare worker scaling at equal copied byte counts on the remaining standalone cases.
- Done when: Swag opens and renders the six original CJK fixture scenarios faster than
  the FreeType pathname probe while preserving independent face bytes and matching Swag
  glyph indices, advances, bitmap dimensions, and checksums.

### std.truetype.024 — Interpret COLR v1 paint graphs

- Tags: #feature #conformance #security #rendering #image #font
- Evidence: `readColorGlyphLayers` reads the v0-compatible records of a COLR v1 table. It
  does not traverse the v1 paint graph. FreeType exposes the paint root, transforms, nested
  layers, composite modes and gradient stops to the renderer.
  [FreeType color glyph API](https://github.com/freetype/freetype/blob/master/include/freetype/ftcolor.h)
- Next: parse and validate glyph paint graphs, then decide which operations run in TrueType and
  which are consumed by Pixel. Bound paint depth, node count and recursive glyph references.
- Done when: a v1-only glyph with a transform, gradient and nested composite renders with the
  intended palette and bounds, v0 fallback remains usable, and recursive paint data is rejected.
- Related: std.truetype.015

### std.truetype.025 — Resolve OpenType script, language and feature settings for shaping runs

- Tags: #feature #conformance #i18n #api #font
- Evidence: `gpos.swg` collects every lookup referenced by the `kern` feature in the feature
  list. `Face` exposes no script or language selection, required features or user feature ranges.
  HarfBuzz resolves script, language and feature tags as part of the OpenType shaping plan.
  [HarfBuzz OpenType layout API](https://github.com/harfbuzz/harfbuzz/blob/main/src/hb-ot-layout.h)
- Next: define the shaping input after the module boundary decision. Resolve ScriptList, LangSys
  and required or optional feature lookups in font order for the requested run and feature ranges.
- Done when: a font with distinct language features and a per-range ligature toggle matches
  a HarfBuzz glyph-and-cluster trace, and missing script and language tags have defined fallback.
- Related: std.truetype.003, std.truetype.006, std.truetype.008

### std.truetype.026 — Read glyph classes, lookup filters and ligature carets from GDEF

- Tags: #feature #conformance #i18n #font
- Evidence: the face parser lacks a `GDEF` reader. HarfBuzz exposes glyph classes, mark
  attachment information and ligature carets to shaping and caret clients.
  [HarfBuzz OpenType layout API](https://github.com/harfbuzz/harfbuzz/blob/main/src/hb-ot-layout.h)
- Next: read glyph and mark attachment classes, mark filtering sets and caret lists. Use the
  classes and sets for lookup flags before expanding contextual shaping.
- Done when: a lookup with ignored marks preserves mark clusters, a filtering-set fixture
  retains the expected marks, and caret positions inside a ligature match reference output.
- Related: std.truetype.006, std.truetype.007, std.truetype.009, std.truetype.025

### std.truetype.027 — Apply single, cursive and contextual GPOS adjustments

- Tags: #feature #conformance #rendering #i18n #font
- Evidence: `gpos.swg` returns horizontal pair advance changes. HarfBuzz's OpenType shaping
  pass applies positioning lookups to glyph runs and resolves attachment chains.
  [HarfBuzz OpenType shaping](https://github.com/harfbuzz/harfbuzz/blob/main/src/hb-ot-shape.cc)
- Next: expose the complete advance and placement values to shaped runs. Add single and cursive
  positioning, then apply those and pair adjustments through contextual lookups.
- Done when: fixtures match HarfBuzz offsets and advances for single adjustment, joined cursive
  glyphs and contextual placement, including the second glyph's adjustment in a pair.
- Related: std.truetype.009, std.truetype.012, std.truetype.025, std.truetype.026

### std.truetype.028 — Shape vertical OpenType runs

- Tags: #feature #conformance #rendering #i18n #font
- Evidence: `Face.getVerticalMetrics` reads vertical advance and top side bearing from `vmtx`.
  The module exposes no vertical run, glyph origins or `vert` feature application. HarfBuzz
  shapes top-to-bottom runs with vertical glyph advances and origins.
  [HarfBuzz OpenType shaping](https://github.com/harfbuzz/harfbuzz/blob/main/src/hb-ot-shape.cc)
- Next: expose vertical origins including `VORG` for CFF faces and apply vertical substitutions
  and positioning to a top-to-bottom shaping run.
- Done when: a Japanese fixture positions vertical alternates and preserved clusters with
  reference glyph IDs, origins and advances, including a face that lacks explicit vertical metrics.
- Related: std.truetype.003, std.truetype.015, std.truetype.025, std.truetype.027

### std.truetype.029 — Check the remaining concurrent font fixtures in strict mode

- Tags: #test #safety #concurrency #font
- Evidence: `tests/cases/functional/containers/concurrent.swg` holds the three remaining cases. The worker
  callbacks load faces through a shared source and can wait for WOFF preparation. The CFF name-cache test
  passes a typed fixture through the native thread's context and waits at a semaphore.
- Evidence: adding the strict marker reports escaping executor captures and undeclared waits.
  The native CFF lookup also reinterprets an untyped thread context and waits without a limit.
  The remaining allocator scenario forms an `IAllocator` whose lifetime the checker cannot prove.
- Next: express the wait and capture contracts for the worker and native thread callbacks while preserving
  the two-worker barriers and the assertions about shared cache identity and allocator lifetime.
- Done when: the file has `#[Swag.StrictSafety]` and all three original concurrent scenarios pass natively.
- Related: design.safety.005, design.safety.008
