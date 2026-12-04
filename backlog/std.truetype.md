# TrueType Backlog

This backlog covers `std/truetype`, measured against the font libraries it competes with:
FreeType, stb_truetype, HarfBuzz for shaping, and msdfgen for distance fields.

Evidence, investigations, and intended outcomes owned by `bin/std/modules/truetype` stay together
here. Compiler issues belong in [compiler.frontend.md](compiler.frontend.md), [compiler.build.md](compiler.build.md),
[compiler.codegen.md](compiler.codegen.md), or [compiler.optimization.md](compiler.optimization.md). Language changes belong in
[language.design.md](language.design.md). [README.md](README.md) has the whole layout.


## Entries

### std.truetype.002 — WOFF2 containers are rejected

- Evidence: `parse.swg` rejects the `wOF2` tag, and no Brotli decoder exists in `bin/std`.
- Next: add WOFF2 reconstruction and Brotli decompression as a separate format implementation.
- Done when: WOFF2 fonts load through Face with glyph outlines, names, and metrics matching
  reference sfnt reconstruction, and truncated Brotli data or invalid transforms fail cleanly.

### std.truetype.003 — No GSUB single-substitution processing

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

- Next: implement multiple-substitution lookups independently of the single-substitution path.
- Done when: a multiple-substitution fixture expands one glyph into the expected sequence
  without losing source-cluster mapping, independently of single-substitution tests.
- Related: std.truetype.003

### std.truetype.005 — No GSUB alternate-substitution processing

- Next: implement alternate selection with an explicit feature/user-choice contract.
- Done when: a fixture exposes alternate glyph choices under an explicit feature or user
  selection, with a deterministic default and stable cluster mapping.
- Related: std.truetype.003

### std.truetype.006 — No GSUB ligature-substitution processing

- Next: implement ligature substitution for declared features such as `liga`, including
  cluster mapping.
- Done when: a declared `liga` fixture substitutes the expected glyph for a sequence and maps
  the resulting ligature back to every source cluster it covers.
- Related: std.truetype.003

### std.truetype.007 — No GSUB contextual-substitution processing

- Next: implement contextual and chaining-context application over the other supported
  substitution lookups.
- Done when: contextual and chaining lookups apply supported substitutions in font order to
  representative fixtures, while malformed references fail without reading outside table
  bounds.
- Related: std.truetype.003, std.truetype.004, std.truetype.005, std.truetype.006

### std.truetype.008 — Shaping has no decided module boundary

- Next: decide whether shaping stays in `truetype` or becomes a separate module above face
  parsing. Record the ownership and dependency rule before the shaping API expands.
- Done when: a recorded module decision assigns face parsing, shaping state, and Pixel
  consumption without a dependency cycle, and one small public shaping example compiles under
  that boundary.
- Related: std.truetype.003, std.truetype.009, std.truetype.012

### std.truetype.009 — Combining marks ignore GPOS attachment

- Evidence: `gpos.swg` reads pair adjustment only, with no mark-to-base lookups.
- Next: implement mark-to-base positioning so combining accents use the base glyph's anchors.
- Done when: a combining-mark fixture reads GPOS base and mark anchors and places the mark at
  the expected coordinates rather than at the base advance.
- Related: std.truetype.003, std.truetype.010, std.truetype.011

### std.truetype.010 — No GPOS mark-to-ligature attachment

- Next: position marks against the selected component anchors of a ligature glyph.
- Done when: a fixture attaches marks to the selected component anchors of a ligature and
  preserves component and cluster identity through shaping.
- Related: std.truetype.009, std.truetype.006

### std.truetype.011 — No GPOS mark-to-mark attachment

- Next: position one combining mark relative to another independently of base and ligature
  attachment.
- Done when: a fixture places a second combining mark relative to the first mark's anchor, with
  the expected position independent of base and ligature attachment.
- Related: std.truetype.009

### std.truetype.012 — Arabic text is not shaped

- Next: implement Arabic joining forms, direction-aware cluster processing, and required
  feature application end to end.
- Done when: representative Arabic text receives joining forms, direction-aware cluster order,
  and required features with glyph IDs and positions checked against a reference fixture.
- Related: std.truetype.003, std.truetype.009, std.truetype.013, std.truetype.014

### std.truetype.013 — Indic text is not shaped

- Next: implement one explicitly named Indic shaping model, reordering, conjunct formation, and
  required features as its own script-support deliverable.
- Done when: one explicitly named Indic script has tested reordering, conjunct formation,
  required features, and source-cluster mapping against reference shaping output.
- Related: std.truetype.003, std.truetype.009

### std.truetype.014 — Thai marks are not shaped

- Next: implement Thai mark ordering and positioning independently of Arabic and Indic support.
- Done when: Thai marks are ordered and positioned for representative base and stacked-mark
  sequences with glyph IDs and offsets checked against reference fixtures.
- Related: std.truetype.009

### std.truetype.015 — Variable fonts load only at their default instance

- Evidence: TrueType opens the default outlines. The CFF2 decoder uses the default normalized
  coordinates and SFNT advances. The Source Sans 3 and Source Serif 4 fixtures cover local
  subroutines, multiple variation data records, and font dictionary selection. Axis selection
  and metric variation remain unavailable.
- Next: read `fvar` axes and apply `gvar` deltas to TrueType outlines for a named instance.
  Extend CFF2 blending to use the selected coordinates, including `avar` normalization and
  `HVAR` metrics.
- Done when: default and non-default instances of representative TrueType and CFF2 variable
  fonts produce expected outlines and metrics across supported axes, with invalid variation
  tables rejected.

### std.truetype.016 — Color glyph rendering is opt-in

- Evidence: `Face.loadColorGlyph` composites ordered version-0 layers from `COLR` versions 0 and 1
  with `CPAL` version-0 or version-1 colors. `loadChar` and `loadGlyph(..., .Render)` remain
  grayscale operations, so a caller must choose the color path and palette explicitly.
- Next: integrate palette and color-glyph selection into a higher-level text or emoji drawing path.
- Done when: the chosen text or emoji presentation is rendered in color automatically by that path,
  while ordinary monochrome glyph rendering remains available.
- Related: std.truetype.017, std.truetype.018, std.truetype.019

### std.truetype.017 — No `sbix` color bitmap strikes

- Next: decode and select `sbix` strikes independently of layered COLR glyphs.
- Done when: a fixture selects the documented `sbix` bitmap strike for requested pixel sizes,
  decodes its image, and falls back predictably when no usable strike exists.
- Related: std.truetype.016, std.truetype.018

### std.truetype.018 — No CBDT/CBLC color bitmap strikes

- Next: decode and select CBDT/CBLC strikes independently of Apple's `sbix` container.
- Done when: a fixture selects and decodes the expected CBDT/CBLC color strike across requested
  sizes, including a malformed-table failure case.
- Related: std.truetype.016, std.truetype.017

### std.truetype.019 — No SVG glyph table

- Next: parse and render the OpenType SVG table through Pixel's SVG support, with explicit
  recursion and resource limits.
- Done when: an OpenType SVG glyph renders through Pixel with the expected bounds and colors,
  while external resources, recursive references, and oversized data are bounded or rejected.
- Related: std.truetype.016, std.pixel.image.008

### std.truetype.021 — TrueType bytecode hinting

- Evidence: `Face.hintVertical` is a vertical hinting heuristic, not the TrueType interpreter;
  `fpgm`, `prep` and `cvt ` are not executed. At the display densities this renderer targets,
  full bytecode hinting buys progressively less, so this stays last.
- Next: none until a measured rendering defect at a target density justifies a bounded
  interpreter.
- Done when: a bounded TrueType bytecode interpreter executes fpgm, prep, and glyph
  instructions for representative hinted fixtures with expected pixel outlines, and malformed
  programs fail safely.

---

### std.truetype.022 — TrueType raster and MSDF kernels remain scalar

- Evidence: ordinary SDF already evaluates two F64 sample positions through
  `closestEdgeDistances` and `insideMask`; MSDF and analytic raster coverage remain separate scalar
  implementations.
- Evidence: grayscale scanline bands cull unrelated edges while preserving
  contour order, and the 64 px raster workload takes 12–50% less time across
  TrueType and CFF fixtures. The measured bitmap bytes are unchanged.
- Evidence: SDF rows discard edges beyond the encoded distance range.
  At 64 px and spread 8, the measured fields render 64–74% faster with
  identical bytes.
- Evidence: a repeated-render comparison on seven public Latin and CJK fonts at 20, 64, and 128 px
  shows face-owned scratch reuse improving Swag's median by 13.5%, 7.1%, and 3.3%; the bitmap
  fingerprints stay identical and 20 of 21 cases improve. FreeType 2.14.3 without hinting is still
  faster in 16 of those 21 cases. Outline loading takes 0.5–2.1 µs per glyph, leaving rasterization
  as the measured runtime gap.
- Evidence: scanline rasterization now buckets edge indices by the exact row interval they touch,
  preserving contour order while avoiding repeated scans of edges outside each row. A controlled
  Release A/B on 53 public font fixtures (318 outline/bitmap cases at 20, 64, and 128 px) produced
  identical Swag fingerprints in all cases. On the merged Release compiler, bitmap medians improved
  7.1% at 64 px and 8.8% at 128 px; 122 of 159 bitmap cases improved. At 20 px the median regressed
  1.4%, so small glyphs remain an optimization target. Outline-only timings were within measurement
  noise.
- Evidence: interleaving each scanline's area and cover accumulators into one `RasterCell` buffer
  replaces two row clears with one and keeps the values consumed together in one allocation. A
  repeated Release A/B on `48dbcde3` with the same 53 fixtures and 318 cases (7 paired batches,
  11 samples each) kept every Swag fingerprint identical. Bitmap median time improved 1.3% overall
  (111/159 cases faster), including 1.2% at 20 px, 1.3% at 64 px, and 1.4% at 128 px. CJK
  common, CJK extension, and kana/hangul bitmap medians improved 1.3%, 0.5%, and 1.9%. Outline-only
  timing shifted by -0.4% median and is not affected by the buffer; treat that as measurement noise.
- Evidence: storing each non-horizontal edge's clipped first and last row during the bucket-count
  pass avoids repeating two floor/ceil conversions and clamps during the scatter pass. The
  repeated Release A/B on the same fixtures (7 paired batches, 11 samples each) kept all 318
  fingerprints identical. Relative to the interleaved-cell baseline, bitmap median time improved
  1.0% overall (99/159 cases faster), with gains of 1.8%, 0.8%, and 1.4% at 20, 64, and 128 px.
  CJK common, CJK extension, and kana/hangul bitmap medians improved 1.3%, 0.6%, and 0.5%.
  Outline-only timing shifted by -0.3% median and is unrelated to the cached rows.
- Evidence: storing the edge winding sign when the flattened edge is created avoids rechecking its
  endpoints in every scanline cell. A Release A/B on the same 53 public fonts and 318 cases (7
  paired batches, 11 samples each) kept all fingerprints identical. Bitmap median time improved
  2.1% overall (122/159 cases faster), with gains of 2.1%, 2.9%, and 1.4% at 20, 64, and 128 px.
  CJK common, extension, and kana/hangul bitmap medians improved 1.6%, 3.7%, and 2.2%.
  Outline-only timing shifted by 0.3% median. The added sign occupies 8 bytes per edge.
- Evidence: precomputing the inverse edge height as well preserved all 318 fingerprints, but its
  additional 8 bytes per edge produced only a 0.5% median bitmap gain against the winding cache
  (94/159 cases faster), with no measurable median improvement at 20 px. It was not retained.
- Evidence: replacing the cached winding sign with the signed inverse edge height reuses the same
  8-byte field and avoids a division for every edge-row intersection. Two independent Release A/B
  runs against the winding-cache version, each with 53 public fonts, 318 cases, 7 paired batches,
  and 11 samples, preserved all fingerprints. Bitmap medians improved 1.8% and 2.0% (124/159 and
  128/159 cases faster); the median gains at 20, 64, and 128 px were 1.6%, 1.0%, and 2.3% in the
  first run and 1.6%, 2.1%, and 1.9% in the repeat. CJK common, extension, and kana/hangul improved
  1.3%, 1.1%, and 0.7% in the first run, and 1.8%, 0.4%, and 2.2% in the repeat.
- Evidence: removing the positive-height guard from `accumulateSpan` is safe because its only call
  receives edges from their cached, clipped scanline interval. Two independent Release A/B runs
  retained all 318 fingerprints and improved bitmap medians by 0.66% and 0.35% (93/159 and 85/159
  cases faster). The per-size medians were positive in both runs, ranging from 0.08% to 0.92%.
- Evidence: replacing the per-pixel coverage clamp branch with `Math.min(1.0, abs(value))` kept all
  318 fingerprints identical in two independent Release A/B runs. Bitmap medians improved 2.38%
  and 1.92% (126/159 cases faster in both runs). At 20, 64, and 128 px the median gains were
  0.92%, 1.84%, and 3.51% in the first run, and 0.15%, 2.30%, and 3.07% in the repeat. CJK common,
  extension, and kana/hangul bitmap medians improved 2.09%, 2.39%, and 2.07% in the first run and
  2.24%, 1.82%, and 2.48% in the repeat. Repeating against the previous rasterizer with compiler
  `3dcab10a3a` kept all 318 fingerprints identical and improved the bitmap median by 2.43% (118/159
  cases faster), including 2.74% at 64 px and 2.92% at 128 px.
- Evidence: inlining the quadratic and cubic flatness predicates keeps all 318 fingerprints
  identical and improves the bitmap median by 2.07% and 2.05% in two Release A/B runs on the 53-font
  matrix (115/159 and 108/159 cases faster). Median gains at 20, 64, and 128 px are 2.83%, 2.05%,
  and 1.76% in the first run and 0.54%, 2.28%, and 2.56% in the repeat. CJK common, extension, and
  kana/hangul bitmap medians improve 1.23%, 2.68%, and 1.80% in the first run and 0.92%, 2.74%, and
  1.98% in the repeat. A paired 256/512 px subset gains 0.39% and 1.31% median across eight font
  families, with 4/8 and 6/8 family wins.
- Evidence: comparing this Release build with FreeType 2.14.3 without hinting over the same 53
  fixtures gives 130/159 bitmap wins (median Swag/FreeType ratio 0.66) and 158/159 outline wins;
  outline point counts match in all 159 cases. Bitmap wins are 44/53 at 20 px, 46/53 at 64 px, and
  40/53 at 128 px. CJK common and extension each win all 18 cases, while kana/hangul wins 14/18.
- Evidence: rebuilding with compiler `99489e4154` keeps the A/B fingerprints identical and improves
  bitmap medians by 1.95% (122/159 cases faster), including 2.44%, 2.02%, and 1.39% at 20, 64, and
  128 px. Against FreeType 2.14.3 without hinting, this build wins 134/159 bitmap cases (median
  ratio 0.66) and all 159 outline cases; point counts match. CJK common and extension each win 18/18
  bitmap cases, and kana/hangul wins 15/18. At 256/512 px the paired eight-family subset changes by
  -1.89% and +0.48% median, with 2/8 and 6/8 family wins, so high-ppem performance remains mixed.
- Evidence: the resulting Release build was compared with FreeType 2.14.3 without hinting over the
  same 53 public font fixtures and 318 outline/bitmap cases. Swag was faster in 129/159 bitmap cases
  (median time ratio 0.65) and 157/159 outline cases; outline point counts matched in all 159.
  Bitmap wins were 44/53 at 20 px (median ratio 0.47), 45/53 at 64 px (0.64), and 40/53 at 128 px
  (0.83). Swag led in all 18 CJK common cases and all 18 CJK extension cases, with median ratios
  0.49 and 0.52; it led in 15/18 kana/hangul cases (median ratio 0.67).
- Evidence: rebuilding the current rasterizer with compiler `3dcab10a3a` and repeating the FreeType
  matrix produced 133/159 bitmap wins (median ratio 0.70) and 158/159 outline wins. Swag won 46/53,
  46/53, and 41/53 bitmap cases at 20, 64, and 128 px, with median ratios 0.50, 0.67, and 0.84.
  It remained faster in all CJK common and extension cases (median ratios 0.55 and 0.51) and in
  15/18 kana/hangul cases (median ratio 0.62).
- Evidence: a paired 256/512 px comparison of 32-glyph subsets from eight font families found the
  coverage-clamp change faster in 6/8 families at both sizes, with median gains of 5.2% and 5.9%
  against the preceding rasterizer. Swag remains slower than FreeType in five of the eight 256 px
  families and six of eight at 512 px (median Swag/FreeType ratios 1.07 and 1.62), so high-ppem
  raster complexity remains an optimization target.
- Evidence: against FreeType 2.14.3 with hinting disabled, Swag was faster in 124 of 159 bitmap
  cases in the first compiler build. Repeating with the merged Release compiler gave 119 of 159
  wins (median time ratio 0.75). Outline point totals matched in all 159 cases; raw outline CRCs
  matched in 111 cases and differed in 48 despite matching point totals, mostly at 64 px. The
  differing outline coordinates need separate investigation before claiming byte parity with
  FreeType. On the CJK common, extension, and kana/hangul groups, the candidate's median bitmap
  time ratios were 0.57, 0.54, and 0.71 respectively. The comparisons use 7 timed samples per
  process and are exploratory; the Swag A/B measurements are paired across 5 batches.
- Evidence: a high-ppem comparison of 128 sampled glyphs from eight public font/region pairs,
  paired over 7 batches against FreeType 2.14.3 without hinting, gives median Swag/FreeType bitmap
  ratios of 1.13 at 256 px and 1.59 at 512 px; Swag is faster in 3/8 and 1/8 pairs respectively.
  At 512 px the largest gaps are Lato Greek/Cyrillic (3.17), DejaVu Sans Latin (2.12), and Source
  Sans 3 Latin (1.88). This larger sample confirms high-ppem rasterization as the main remaining
  runtime gap; the 20–128 px fixture matrix still has a 0.66 median ratio.
- Next: profile high-ppem curve flattening and per-edge cell accumulation, especially CJK and Latin
  at 256–512 px. Continue with multi-point MSDF distance evaluation as a separate benchmark.
- Done when: glyph goldens stay within a declared coverage/distance tolerance and raster and
  MSDF are benchmarked separately across small and large glyphs.
- Related: std.core.044, std.core.047.

### std.truetype.023 — Large CJK fonts spend most of their open time acquiring outlines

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
