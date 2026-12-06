# Pixel Backlog

This backlog covers the module-wide rendering, effects, image transformations, surface,
texture-sampling, vector-output, and geometry contracts of `std/pixel`. Image decoding, encoding,
metadata, multi-image input, and SVG decoding live in [std.pixel.image.md](std.pixel.image.md).

Evidence, investigations, and intended outcomes owned by `bin/std/modules/pixel` stay together in
these two scopes. Compiler issues belong in [compiler.frontend.md](compiler.frontend.md), [compiler.build.md](compiler.build.md),
[compiler.codegen.md](compiler.codegen.md), or [compiler.optimization.md](compiler.optimization.md). Language changes belong in
[language.design.md](language.design.md). Font parsing and shaping belongs in
[std.truetype.md](std.truetype.md). Platform renderer selection belongs in
[platform.portability.md](platform.portability.md). [README.md](README.md) has the whole layout.

Entries stay in one flat list. Delete an entry when it
ships; history lives in Git, not here.

## Entries

### std.pixel.044 — Tessellation can fault on a nested textured clip

- Evidence: the tessellation fallback for a PDF image clipped by two overlapping curved
  paths can fault inside `Tessellate.addEdgeEvent` after mapping the intersection into
  the image's nonuniform local coordinates. This reproduces on the Linux Release
  baseline at `838d348519` and at `8f3ae068e1adb6113ae2ac496b540af9391a9cbc`;
  on the latter, the seven existing PDF clip tests pass before the reproducer faults in JIT.
- Next: isolate the constrained-edge traversal on that contour and route failed
  sweeps to the existing slab tessellation.
- Done when: all renderers draw the clipped image, including a fractional boundary,
  and the spline and hole tessellation tests continue to pass.

### std.pixel.039 — GPU glyph output can vary by one antialiasing level

- Evidence: `text.drawingorder.swg` is exact on the CPU renderer. On Linux's offscreen OpenGL
  renderer, the isolated native test reproducibly differs after warming the atlas with
  `"The quick brown fox jumps over the lazy dog, 0123456789."`: pixel (130, 53) is
  `0xff262626` instead of `0xff252525`. The test now keeps CPU RGB and all alpha comparisons
  exact, while allowing at most one byte of RGB rounding on GPU; the focused test passes both
  renderers with that bound. Geometry, glyph presence and alpha remain strict.
- Next: compare the glyph's atlas cell, UV interpolation and MSDF sampling to determine whether
  this is expected hardware rounding or atlas-placement leakage.
- Done when: repeated draws match exactly across atlas warm orders, or an isolated shader-level
  probe demonstrates why the one-byte GPU tolerance is necessary.

### std.pixel.037 — Linux offscreen UI references differ consistently on the baseline

- Evidence: the GPU/Mesa golden campaign on Linux produces 6 GUI, 21 Capture and 7 Vault
  mismatches, mostly menus and floating surfaces. All 34 actual images are byte-identical with
  and without the HTML viewport-gutter correction. Scope's selected menu, details, framing and
  narrow-search actuals also match the unchanged baseline byte for byte. A second campaign
  proves the Markdown typography/image captures match the baseline byte for byte too. The
  complete Scope pass can stall in `explorer.swg:41` while enumerating the fixture folder;
  selecting other golden owners separately allows the document captures to complete. These references were
  left untouched; the HTML documentation reference is the sole changed GUI capture.
- Next: reduce one stable menu/background difference and compare recorded colors, rasterization
  and backend readback against the reference platform before changing any expected image.
- Done when: the differences have a demonstrated cause and supported backends pass their
  declared tolerances with independently reviewed references.

### std.pixel.036 — Scaled comic reference differs across offscreen backends

- Evidence: Scope's unchanged `viewer.comic.page` reference differs on Linux by 41 pixels beyond
  the OpenGL tolerance and 11,719 pixels in exact CPU comparison. The CPU result is byte-identical
  with and without the RTF image-loader refactor, isolating this from that reader change.
- Next: compare the fitted source/destination rectangles and recorded image sampling against the
  reference, then isolate fitting, sampling and readback with the same comic fixture. Keep the
  existing reference until the discrepancy is explained.
- Done when: the comic capture and a reduced sampling case pass on the supported backends under
  the declared sampler tolerance without retries or unreviewed reference replacement.

### std.pixel.035 — Diagnose intermittent incomplete OpenGL frames in offscreen tests

- Evidence: a Swag Scope Markdown golden sometimes has zero alpha across its outline and torn RGB text. Reading the same render target again still returns zero alpha; the CPU renderer draws the panel correctly. In the reproduced run, `RenderOgl.recoverLostDevice` returned false with `deviceResets == 0`, unlike the earlier reset described in std.gui.057. A following full repaint can produce the expected image.
- Evidence: the Windows Release hairline parity test returned an empty antialiased GPU image; `RenderOgl.recoverLostDevice` confirmed a device reset immediately after that scene. The same focused parity case passed under Xvfb with Mesa llvmpipe. Windows logged `dlidusb4.dll` and the USB 5K Graphic Docking device offline at 10:23 and 10:40 during the investigation. The parity helper now reports the reset separately from pixel divergence; the relationship to DisplayLink is supported by the coincident event, but the driver's reset trigger remains unknown.
- Next: in a focused hairline run, use different clears for the aliased and antialiased scenes to identify stale pixels. On the first bad frame, check whether readback overwrote its destination, then inspect the recorded overlap commands, uploaded vertices, bound draw framebuffer, and color mask. Use the same boundary diagnostics for the Scope capture. Fix the failing boundary and keep comparing the first render.
- Done when: a focused reproducer identifies the faulty boundary, its correction keeps the outline opaque and its text intact, and the existing Swag Scope and Pixel golden suites pass.
- Related: std.gui.057

### std.pixel.034 — Complete renderer initialization and readback failure recovery

- Evidence: `RenderOgl.initImpl` and built-in texture creation still panic when initial GPU
  resources fail. `RenderOglReadback` marks mapping and fence failures, but some early exits
  leave the corresponding OpenGL error pending. Runtime drawing now reports recoverable
  submission failures; these initialization and asynchronous-transfer boundaries still need
  deterministic allocation, mapping, and fence-failure coverage.
- Next: propagate initialization errors through context creation with complete cleanup, and
  make each asynchronous readback failure consume its own native status before fallback.
  Exercise retry after each injected failure without publishing unverified pixels.
- Done when: initialization and every asynchronous transfer failure have an explicit result,
  clean up their resources, and leave the next renderer operation usable.
- Related: std.gui.057

### std.pixel.011 — Painter paths cannot use polygon boolean operations

- Evidence: `poly/` has boolean operations, but `LinePathList` callers have no supported conversion
  with a shared tolerance, fill rule, scale, and failure contract. `LinePathList.clean` (a
  self-union and normalization) and `LinePathList.intersect` (for the PDF decoder's nested clips,
  taking a fill rule per list) are the only operations exposed; both take already-flattened lists
  and answer a normalized polygonal list.
- Next: define conversion in both directions and expose a two-operand union, difference, and xor
  beside the intersection at the painter-path boundary.
- Done when: curved, holed, touching, self-intersecting, empty, and large-coordinate fixtures
  state their approximation and fill behavior and no caller reimplements flattening.
- Related: std.pixel.008, std.pixel.009

### std.pixel.020 — Measured strokes are not yet what an ordinary stroke does

- Evidence: under `PaintParams.DistanceStrokes` a stroke segment is one quad (`drawpath.swg`)
  carrying the signed distance to its centre line around `StrokeCoverageBias` (`painter.swg`),
  and both backends resolve it the same way. Joins, caps and dash caps still emit a quad plus an
  antialiasing band per edge through `drawJoin`/`drawJoinBevel`/`drawJoinRound`/`drawJoinMiter`,
  which is most of a stroke's cost once joins are not skipped. The flag is opt-in. Only
  `Svg.Drawing.paintImpl` enables it.
- Next: give joins and caps the same signed distance. A join is a wedge whose distance runs
  from its pivot, and a cap is a half disc or a square around it, both affine per triangle.
  Then compare a widget's one-pixel rule at native size with and without the flag before
  considering it as the default.
- Done when: a stroke emits a constant small number of vertices per segment and per join, the
  CPU and OpenGL backends still agree, and `DistanceStrokes` is either the default or has a
  written reason not to be.
- Related: std.pixel.008, std.pixel.026

### std.pixel.031 — Nothing reaches the unordered-intersection path

- Evidence: `Transform.processIntersections` in `poly/clipper.swg` releases the nodes of a
  scanbeam whose intersections cannot be ordered, abandons the sweep, and returns an empty
  solution, which is what the reference library reports as a failed operation. No fixture reaches
  that branch, so neither the release nor the abandonment is covered.
- Next: build the input. The ordering failure needs three or more edges meeting so closely that
  no adjacent pair remains in the sorted edge list, which the union of near-coincident contours
  produces; drive `fixupIntersectionOrder` from a probe until it answers false, then reduce.
- Done when: a test in `poly.clipper.swg` reaches the branch and pins the empty
  solution, or the branch is shown to be unreachable and says so.
- Related: std.pixel.011

### std.pixel.030 — Plain non-copy rectangles still use the general coverage shader

- Evidence: `Painter.fillRectRaw` emits fully covered, device-aligned triangles, but ordinary
  alpha-composited textures and solid widget backgrounds still execute `aa.frag`. That program
  computes coverage derivatives and samples the glyph-mask texture even for these rectangles.
  Replacing it blindly with `simple.frag` changes zero-alpha discard behavior in non-copy blend
  modes, and can override explicit blur, resolve, font, or custom programs.
  The CPU counterpart also remains expensive: a warm 1024x640 Capture lens frame takes about
  278 ms in DevMode and 107 ms in Release while both Gaussian passes hit their cache in under
  1 ms each. The material pass alone takes about 50-60 ms and 9-18 ms respectively; ordinary
  textured batches account for much of the remainder. These are diagnostic scene timings,
  not a portable performance threshold.
- Evidence: the CPU aligned-rectangle path now uses exact packed BGRA8 alpha blending for
  RGB-only masks and parallelizes large row spans. A matched Linux Release 1024 x 1024
  translucent-rectangle comparison measured 59 ms median on the triangle route and 39 ms
  median on the packed route across five runs. Integer-translation 1:1 texture blends now
  reach the existing SIMD blit path; focused 4 x 4 and 1024 x 1024 comparisons preserve
  every output pixel. In two matched Release runs, eight 1024 x 1024 translated texture
  draws took 273-282 ms through triangles and 15 ms through the direct path; eight identity
  draws took 11-12 ms. The Pixel functional and golden suites pass with these changes.
- Evidence: scissored and target-clipped BGRA8 Copy blits now keep the direct row-copy path.
  A matched Linux Release probe with five samples of eight 768 x 768 scissored copies into a
  1024 x 1024 target measured a 1.7 ms median on the direct path and 289 ms on the triangle
  fallback. The focused case compares the clipped draws against explicit source crops and
  verifies pixels outside each clip remain untouched.
- Evidence: OpenGL now routes only full-coverage solid-color rectangles under Alpha blending
  through `shaderSimple`, restoring the AA program immediately after each batch. Clipping,
  overlap and alpha-replay passes, other blend modes, texture brushes, mixed geometry and
  non-default shaders remain on the general program. Nine paired Mesa Release runs measured
  1.674 ms versus 1.412 ms for the 128-rectangle solid Alpha batch (15.7% lower), with exact
  output including zero-alpha sources and the following AA draw. Recording 4096 rectangles
  plus 1024 AA lines showed no stable regression (+0.8% median). Pixel's 33 OpenGL integration
  tests pass; 61 focused painter and CPU-render tests pass. A separate viewport-cache probe
  removed 128 of 385 viewport calls per stream but was 4.0% slower over 28 exact-output samples,
  so that change was rejected.
- Evidence: OpenGL now skips consecutive active texture unit selections inside a painter
  submission and invalidates the mirror at each submission boundary, so public GL state changes
  between draws remain visible. A 256-textured-rectangle workload matched the CPU renderer
  exactly; on 21 warm samples from three paired Release runs, the median fell from 2.795 ms to
  2.668 ms (4.6%). The focused external-state integration test and all 34 OpenGL integrations
  pass.
- Evidence: full-coverage texture rectangles under Alpha now use `shaderSimple` when the AA
  shader is active and clipping, overlap and alpha-replay paths are inactive. Brush UV and size
  uniforms are mirrored to the temporary shader, which restores AA before subsequent geometry.
  The integration test checks transparent texels, FillSubRect, clipping and a following AA path;
  GPU output is byte-exact against the AA path, with CPU parity on the texture and clipped areas.
  Nine paired Mesa Release runs measured 7.3% lower time for eight separate textured draws,
  2.9% lower for texture/AA alternation and 6.6% lower for alternating textures and font draws.
  A single texture draw showed no reliable gain; each eligible draw adds two program transitions
  and 20 uniform writes. The 35 OpenGL integrations pass.
- Evidence: full-coverage solid rectangles under Copy now also use `shaderSimple` when clipping,
  overlap and alpha replay are inactive. A 8,192-rectangle 8 × 8 grid repeats its 256 × 256
  surface eight times with varying RGBA values, including zero alpha. Two interleaved Mesa Release
  series measured baseline/simple medians of 5,145/3,540 µs and 5,815.5/4,328.5 µs, with 10 of
  12 blocks faster. CPU and OpenGL readbacks were byte-exact at hash `3060326535016842021`; the
  gain is established for this Copy-heavy workload.
- Evidence: `Painter.fillRectRaw` now reserves the six vertices of an aligned rectangle once and
  updates one batch's bounds from its four corners, preserving the previous vertex bytes and
  coverage flags. Five interleaved Release pairs of 20,000 solid 7 × 9 rectangles reduced recording
  time by a median 20.9% (four pairs improved 21.9–24.7%, the fifth 7.5%). All ten runs produced
  the same packed vertex hash and exact CPU pixels; the offscreen OpenGL readback matched CPU at
  zero channel delta.
- Evidence: `Painter.setState` now emits a clip rectangle only when clip activation or the active
  surface-space rectangle changes. A Release workload with 4,096 same-clip state restores drops
  `SetClippingRect` commands from 4,097 to 1 and total commands from 12,296 to 8,200; seven
  interleaved B-C-C-B blocks measured an 11.0% median recording-time reduction. CPU and OpenGL
  transition scenes (including an active parent clip across a retained layer), the existing CPU
  clipping cases, and mask/layer OpenGL cases preserve exact pixels across baseline and candidate.
- Evidence: `Painter` now omits repeated blend-mode commands within a submission and invalidates
  that memo when shader parameters, clipping-mask passes, overlap handling, or render-target
  transitions can mutate blend state. Five interleaved Release pairs of 5,000 push/restore draws
  reduced the recording median from 1,713 µs to 1,183 µs (30.9%) and removed 10,000 redundant
  commands; target-heavy control streams retained the same command count. CPU byte hashes and
  OpenGL layer, mask, and overlap scenes matched their references. Four layer-recording goldens
  now omit only the redundant Alpha commands.
- Next: profile the remaining triangle-routed textured and complex-shading batches against the
  direct copy and blend paths. Establish exact equivalence for the safe blend and clip-mask
  combinations, then select the cheapest correct program centrally. Include extra program
  switches in the cost rather than counting fragment instructions alone.
  Profile CPU sampling, color modulation, coverage and blending separately. Packing all four
  bilinear channels into U32 SIMD preserved the reference pixels but did not demonstrate a frame
  gain under shared-machine load; inspect its final instructions and use matched load before
  revisiting it. Preserve the two 16.16 quantization steps covered by `render.bilinear.swg`.
- Done when: the safe cases have a measured program-selection policy, transparent-texel and
  clip-mask regressions cover its boundaries, and native CPU/GPU comparisons preserve output.

### std.pixel.029 — OpenGL glyph atlases retain a complete CPU pixel copy

- Evidence: `GlyphAtlas.data` retains every bitmap/MSDF page after upload. `RenderCpu` samples
  those bytes directly. OpenGL uploads the bounding rectangle of appended glyphs. In a cold
  32 px MSDF run, two pages retained 512 KiB; adding five glyphs copied 22.7 KiB and uploaded a
  95.9 KiB rectangle. A packed staging buffer would reduce that incremental upload, but measured
  only about 0.4 ms saved on Mesa and would add temporary memory without freeing the CPU pages.
- Next: measure retained atlas bytes in a long document session and investigate whether OpenGL
  can rebuild uploaded pages after context loss from glyph descriptors alone. Keep full pages for
  CPU rendering; do not add compact staging unless it also enables a measured host-memory saving.
- Done when: OpenGL releases uploaded staging pixels without changing bitmap/MSDF output,
  fallback fonts, mipmap padding, or context/resource lifetime; CPU rendering remains unchanged
  and the measured host-memory saving justifies the additional ownership machinery.

### std.pixel.045 — Every MSDF glyph update rebuilds the full atlas mip chain

- Evidence: `RenderOgl` used to call `glGenerateMipmap` after every dirty atlas upload. The active
  `font_msdf.frag` reads atlas dimensions at level 0 and fetches all four samples with
  `texelFetch(..., 0)`, so no mip level participates in rendering. Pixel now keeps only level 0,
  selects `GL_LINEAR`, and skips the full mip rebuild. The `font.sampler.ogl` regression checks that
  level 0 exists and level 1 does not; the shared text parity scene covers plain MSDF,
  outline/glow, bevel, and shadow. On llvmpipe, three paired runs measured a median incremental
  glyph upload/draw of 528/44 µs, 566/56 µs, and 493/46 µs (baseline/candidate), an 11.5×
  median-of-medians speedup. All 15 incremental-batch hashes and four MSDF effect-scene hashes
  matched exactly. The timing is specific to the software renderer; level-0-only shader access is
  the correctness basis for omitting the unused levels.
- Done when: the OpenGL atlas contains only the levels its active shader reads, and font sampling
  plus the shared MSDF parity scenes remain unchanged.

### std.pixel.028 — Fallback selection does not yet preserve shaping clusters

- Evidence: `Font.resolveRune` and `Painter.shapeRunInto` now resolve missing Unicode scalars,
  including supplementary-plane values, and preserve each glyph's face through measurement and
  drawing. The current shaper still emits one glyph per scalar: a base plus combining mark,
  a variation selector, or an emoji ZWJ sequence can require one fallback face for the whole
  cluster instead. Rune fallback alone neither performs those substitutions nor positions marks.
- Next: connect fallback selection to the shaping boundary decided in std.truetype.008. Try a
  face against a complete cluster, preserve source byte ranges, and define the unresolved-cluster
  policy alongside variation selectors and default-ignorable characters.
- Done when: combining-mark, variation-selector, and ZWJ fixtures retain cluster identity
  across fallback, shaping, selection, and bitmap/MSDF rebuilding.
- Related: std.truetype.008, std.truetype.009, std.truetype.016

### std.pixel.027 — Dynamically registered typefaces cannot be released before module shutdown

- Evidence: `TypeFace.create` and `load` return process-cache-owned pointers valid until module
  shutdown, with no unregister operation. PDF pages borrow those pointers; their embedded font
  program keys are already cached. Opening unrelated documents can grow the table for the
  process lifetime, even after their page caches close.
- Evidence: automatic system fallback also loads candidate faces into this process cache. A
  first unsupported scalar can visit every installed family; the rune result is cached, but
  candidate font programs remain retained even when none covers that scalar.
- Next: index character coverage without retaining every candidate font program, and define
  releasable registration ownership alongside existing borrowed process-cache pointers.
  Account for renderer glyph caches and shared users before giving a document a
  release operation; never invalidate a pointer covered by the current lifetime contract.
- Done when: dynamically registered faces can be reclaimed after their final owner releases
  them, cached glyph resources cannot retain stale pointers, and repeated PDF open/close tests
  show bounded growth while existing process-lifetime callers retain their documented behavior.
- Related: std.gui.pdf.037

### std.pixel.026 — Stroking a page costs four times filling the same geometry

- Evidence: a fill keeps its tessellation, so a page drawn again only appends vertices. A
  stroke rebuilds every frame a quad per segment and a join between each pair, two triangles
  plus a band along each outer edge, which is eighteen vertices against six for the segment on
  a flattened curve. On a page of about 5 000 glyph-sized contours, stroking records several
  times slower than filling, and the joins are about half of a stroke's recording.
- Evidence: skipping sub-pixel joins at normal scale scallops rounded corners (focus-ring and
  stroke goldens catch it). Drawing document strokes under
  [[Pixel.PaintParams.DistanceStrokes]] saves little and changes document ink, so neither is
  acceptable.
- Next: lay a contour's stroke down as one mitered ribbon rather than a quad per segment plus
  joins, the way [[Pixel.Painter.fillPath]]'s antialiasing band shares mitered corners between
  adjacent edges. Only a turn past the miter limit keeps a join.
- Done when: stroking a page costs the same order as filling the same contours, and a page of
  a few thousand stroked marks records in single-digit milliseconds on a warm cache.
- Related: std.gui.pdf.030, std.pixel.020

### std.pixel.019 — Image pipelines always materialize full intermediates

- Evidence: `ImageReader` can produce tiles for addressable BMP and TIFF data (std.pixel.image.039).
  The eager crop/resize/filter implementations still use complete buffers and have no streaming
  sink, so a sequence of local operations requires whole-image storage.
- Next: measure real large-image consumers, then design a read-only region producer and streaming
  sink for the subset of local operations that can be tiled; keep global analyses such as
  `Image.smartCrop` explicitly separate.
- Done when: a crop/resize/color pipeline over an image larger than RAM has bounded measured
  peak memory, deterministic edge halos, parallel tile execution, and the same output as the eager
  path within stated tolerance.
- Related: std.pixel.image.038, std.pixel.image.039

### std.pixel.014 — No composable transform effect node

- Evidence: painter transforms affect drawing state and eager image transforms materialize pixels;
  neither provides an affine node that consumes another effect result with explicit sampling,
  cropping, and tiling.
- Next: make translation the first case of an affine transform node, with crop and tile policy in
  options rather than separate hard-wired evaluation paths.
- Done when: an input can be translated, scaled, rotated, cropped, and tiled while bounds and
  sampling remain deterministic on both renderers.
- Related: std.pixel.012, std.pixel.004, app.capture.004

### std.pixel.022 — Measure whether the clipper should join contours during the sweep

- Evidence: `poly/clipper.swg` follows Clipper 6.4.2 and defers contour stitching to
  `joinCommonEdges`, `joinPoints` and `joinHorz`, where past correctness defects were found.
  The file keeps reference-compatible internals so comparisons remain possible.
- Next: instrument the join post-pass on a real document page and the existing glyph/overlapping
  polygon workloads. Establish its share of work before evaluating an in-sweep joining design.
  Preserve degenerate contours, holes and fill-rule behavior in any reduced prototype.
- Done when: the joining strategy is either changed with behavioral parity and measured
  benefit, or retained for a measured reason. Intersection-discovery complexity is a separate lead.
- Related: std.pixel.011, std.pixel.031, std.pixel.024

### std.pixel.024 — No workload establishes the clipper intersection sort's worst-case cost

- Evidence: `Transform.buildIntersectList` discovers crossings with a bubble sort of the active
  edge list. Historical exact counters recorded 1.16 passes per scanbeam for glyph offsets and
  2.65 for forty overlapping 40-gons. These nearly sorted workloads do not establish whether a
  more general sort would pay for itself.
- Next: reduce a valid contour set that drives quadratic intersection discovery and measure its
  prevalence among filled vector-art consumers. Compare work counts and peak storage against a
  replacement without losing the existing nearly sorted fast case.
- Done when: a representative worst-case fixture justifies and protects a change, or the
  current algorithm is retained with a documented bound for the supported workload.
- Related: std.pixel.022, std.pixel.031

### std.pixel.004 — Painter texture sampling stops at nearest and bilinear

- Evidence: `InterpolationMode` has only `Pixel` and `Linear`; generic textures have no mip chain,
  cubic reconstruction, anisotropic policy, or explicit edge mode. Minified or oblique content
  therefore aliases, while large magnification cannot select a higher-quality reconstruction.
- Evidence: a document page is where this is worst, because a photograph is placed at whatever size
  the page chose. A 2382x3071 illustration drawn over 350 points, rendered at 1.5 pixels per point,
  is a four-and-a-half-to-one minification: bilinear reads four texels of the twenty under each
  pixel. Against MuPDF over the same page, that page's mean absolute channel difference is 6.6 and
  0.45% of its pixels differ by more than 96 — visible as a moiré across the fine brushwork, where
  the pages with no photograph on them differ by antialiasing alone. Selecting `Linear` over the
  `Pixel` default took that page from 7.4 and 0.73%, so the remaining half of the gap is the
  missing prefilter rather than the reconstruction.
- Next: define sampling as a value contract separating reconstruction filter, mip selection, and
  edge behavior; implement one CPU/GPU cubic mode and mipmapped linear minification before
  considering anisotropy.
- Done when: scale-up, scale-down, tiled edges, and oblique-transform fixtures select the same
  declared sampler on both backends, and mip use has measured aliasing and memory behavior.
- Related: std.pixel.014, std.pixel.image.041, std.pixel.image.042

### std.pixel.001 — Images and rendering have no color-space contract

- Evidence: `PixelFormat` describes channels and precision but not primaries or transfer function.
  Brushes, gradients, blending, interpolation, filters, textures, render targets, and surfaces
  therefore cannot distinguish sRGB-encoded values from linear-light values.
- Next: define immutable color-space identity, default assumptions, conversion points, and the
  working space for every operation family before adding profile parsing.
- Done when: an image and a surface each declare their color space, conversion is explicit,
  linear-light and encoded-space operations are intentionally distinguished, and CPU/GPU fixtures
  catch dark-edge and gradient errors.
- Related: std.pixel.015, std.pixel.016, std.pixel.image.019, std.pixel.002, std.pixel.003

### std.pixel.002 — No wide-gamut surface contract

- Evidence: float and 16-bit images can store values precisely, but painter targets remain RGBA8
  and no image, texture, or display surface can declare Display P3 or Rec.2020 primaries.
- Next: make wide-gamut image/texture/render-target formats and output conversion part of the
  renderer capability contract.
- Done when: Display P3 content retains out-of-sRGB colors through load, effects, composition,
  and presentation on a capable surface, with a defined conversion on an sRGB surface.
- Related: std.pixel.001, std.pixel.image.019, std.pixel.003, platform.portability.066

### std.pixel.003 — No HDR presentation and tone-mapping path

- Evidence: half/full-float CPU images retain extended values, but render targets are RGBA8 and no
  API carries transfer function, reference white, mastering/content-light metadata, display
  capability, or tone-map policy. Direct2D's advanced-color sample uses an FP16 pipeline and
  explicit display adaptation.
- Next: define scRGB/PQ/HLG representation boundaries, scene/display luminance units, FP16 surface
  capabilities, metadata ownership, and HDR-to-SDR fallback before choosing a tone mapper.
- Done when: an HDR fixture reaches a capable display without clipping, produces a stable SDR
  rendering through an explicit tone mapper, and never silently treats encoded PQ as linear RGB.
- Related: std.pixel.001, std.pixel.image.019, std.pixel.002, std.pixel.image.026

### std.pixel.012 — No public image-filter graph

- Evidence: blur and shadow are layer operations, and SVG evaluates a private linear subset. There
  is no public DAG that applies effects to rendered content, shares an intermediate, or feeds one
  result to several consumers. Skia's filter contract recursively maps bounds through a DAG.
- Next: define graph inputs, immutable node ownership, bounds propagation, evaluation, temporary
  target lifetime, caching, color-space transitions, and backend fallback independently of the
  concrete node catalogue.
- Done when: one graph can branch and rejoin, evaluates identically on CPU and GPU, allocates
  only propagated bounds, reuses unchanged intermediates, and cannot retain a dead render target.
- Related: std.pixel.013, std.pixel.014, std.pixel.015, std.pixel.016, std.pixel.017,
  std.pixel.001, std.pixel.018

### std.pixel.013 — No composable blur effect node

- Evidence: `Layer.applyBlur` and `Painter.setBlurShader` cannot consume another graph node or
  publish their result to multiple consumers.
- Next: implement a separable blur node over std.pixel.012 with declared edge and crop behavior.
- Done when: blur composes with offset, blend, and merge, propagates its expanded bounds, and
  CPU/OpenGL parity covers transparent edges and large radii.
- Related: std.pixel.012, app.capture.004

### std.pixel.015 — No composable color-matrix effect node

- Evidence: eager image filters change individual channels, but no rendered input can receive a
  4x5 RGBA matrix inside an effect graph.
- Next: add the node with explicit straight/premultiplied and working-space behavior.
- Done when: the node represents saturation, grayscale, channel exchange, tint, and alpha
  scaling without special cases, and agrees on CPU and GPU in the chosen working space.
- Related: std.pixel.012, std.pixel.001

### std.pixel.016 — No composable blend effect node

- Evidence: painter blend modes combine a new draw with the active target; they cannot combine two
  named effect results without caller-managed render targets.
- Next: expose two graph inputs, the painter's complete artistic blend family, and a clear input
  order and alpha contract.
- Done when: every portable painter blend mode combines two graph branches with parity and
  color-space tests.
- Related: std.pixel.012, std.pixel.001

### std.pixel.017 — No composable merge effect node

- Evidence: callers must currently build an ordered source-over merge as a chain of manual layers
  or pairwise blends.
- Next: add an ordered variadic graph node with empty and single-input semantics.
- Done when: zero, one, and many inputs have specified bounds and ownership, and a shared input
  is evaluated once even when several merge branches reference it.
- Related: std.pixel.012

### std.pixel.018 — The effect baseline stops before masks and spatial filters

- Evidence: Direct2D's standard effect set includes alpha mask, convolution, morphology,
  displacement, transfer curves, and lighting. Pixel has eager `applyKernel`, but the planned graph
  covers only blur, transform, color matrix, blend, and merge; SVG also cannot model `in`, `in2`,
  named `result` values, `filterUnits`, or `primitiveUnits`.
- Evidence: `Svg.Drawing.paintFilteredShape` allocates its layer at the scaled view-box size
  for each filtered shape that meets the clip.
- Next: after std.pixel.012 lands, rank the missing node families against SVG filters, capture
  effects, and image-editor consumers; commit only the smallest coherent v1 set and map SVG filter
  references onto the same DAG. Propagate the viewport back through filter offsets and blur to
  bound the input and intermediate targets for cropped SVG rasters.
- Done when: the v1 node matrix records support, fallback, bounds, and color behavior for CPU
  and GPU, and SVG no longer maintains a separate effect execution model.
- Related: std.pixel.012, std.pixel.image.010, std.pixel.001

### std.pixel.005 — No painter-native PDF output

- Evidence: the PDF writer lives above Pixel in `std/gui` and cannot consume an arbitrary painter
  recording while preserving paths and text. PDF output from the print dialog rasterizes each
  sheet at 300 DPI, so printed text cannot be searched or selected and vector detail is lost.
- Next: decide whether to move that writer below both consumers or implement a painter command
  visitor over it; do not create a second unrelated PDF serializer.
- Done when: supported paths, text, clipping, transforms, and raster images remain native PDF
  objects, unsupported effects have a documented raster fallback, and printing no longer depends
  on GUI internals.
- Related: std.pixel.006, std.pixel.007, app.capture.001, std.gui.030

### std.pixel.006 — No arbitrary painter-to-SVG output

- Evidence: `Svg.Document` serializes its own narrow shape model, not a completed painter command
  stream containing text, clips, layers, textures, and blend modes.
- Next: define a painter recording visitor and explicit vector/raster fallback policy shared with
  PDF where the formats permit it.
- Done when: portable painter commands serialize to SVG with preserved vector geometry and
  text, and unsupported operations rasterize only their minimal affected bounds.
- Related: std.pixel.005

### std.pixel.007 — No PostScript output

- Evidence: printing targets may still require PostScript, but neither the PDF writer nor Pixel has
  such a surface.
- Next: validate an actual consumer and target before committing an implementation; if justified,
  define it as a distinct backend over the same recording visitor.
- Done when: either a named target proves unnecessary and the entry is removed, or that target
  receives a conforming document with explicit raster fallbacks.
- Related: std.pixel.005

### std.pixel.008 — No path trimming effect

- Evidence: dashing exists, but a caller cannot retain only a normalized or absolute arc-length
  interval of a path for reveal animation, progress strokes, or motion graphics.
- Next: implement trimming over the public measurement contract from std.pixel.009, including
  wrapped and closed intervals.
- Done when: line, quadratic, cubic, arc, multi-contour, closed, empty, and wrapped paths trim
  with stated tolerance and preserve contour direction.
- Related: std.pixel.009, std.pixel.010, std.pixel.011

### std.pixel.009 — No public path measurement

- Evidence: flattening computes private segment geometry, but callers cannot obtain total length or
  sample a point and tangent at distance.
- Next: expose an immutable measurement object or operation with declared flattening tolerance and
  contour selection.
- Done when: total length and clamped point/tangent sampling cover every segment kind, empty and
  zero-length contours, and repeated sampling does not re-flatten the path.
- Related: std.pixel.008

### std.pixel.010 — No corner path effect

- Evidence: rounded rectangles are primitives, but arbitrary polyline/path corners cannot be
  replaced by tangent arcs before stroking or filling.
- Next: define radius clamping, open/closed contour behavior, and curve-corner policy, then produce
  a new path without mutating the source.
- Done when: acute, obtuse, short-edge, open, closed, and self-intersecting fixtures have stable
  geometry and preserve winding where defined.
- Related: std.pixel.008, std.pixel.009

---

### std.pixel.038 — A hatch has a different period on the two renderers at a fractional content scale

- Evidence: An earlier application parity sweep found a difference in Capture
  `tasks.frame.fr.papier`. It shows a
  `DiagonalForwardLight` chip on a scaled display: `RenderCpu` lays the pattern out in path
  units, so its eight-unit period covers ten device pixels at 1.25 and lands unevenly, while the
  GPU draws it with an even eight-pixel period. The scene of `hatch.parity.ogl.swg` reproduces it
  when the painter is given `setContentScale(1.25)` and the cells are divided by that scale:
  424 pixels differ. `RenderCpu.samplePaintBatch` takes `floor(paintPos - boundRect) mod 8`; the
  OpenGL tile path divides the same path-space distance by the texture size, which should give
  the same ten-pixel period, so where the GPU loses the scale is not understood yet. Scope
  `viewer.odt.reading.encre` differs on five pixels at the end of a one-pixel rule.
- Next: find which side follows the contract of a hatch brush at a content scale that is not one,
  starting from the uniforms the OpenGL tile path receives for that draw; fix the other side and
  add the scaled scene to `hatch.parity.ogl.swg`.
- Done when: a scaled hatch scene passes in the dedicated parity suite and a focused
  renderer comparison covers the thin rule in Scope.

---

### std.pixel.040 — Half-size and gradient paths still have unoptimized scalar work

- Evidence: RGB/BGR and RGBA/BGRA half-size paths use packed parallel row loops; RGBAF32 now
  uses a direct row path with byte-exact parity against the generic read/write reference on even
  and odd dimensions. On 64 reductions of a 1920 × 1080 image, its native median fell from 421 ms
  to 40 ms and JIT median from 1,530 ms to 126 ms. Other formats still use generic pixel reads
  and writes. The two-color legacy gradient computes one row and copies it, while the four-corner
  and logical-pixel paths still process pixels individually. Fill already copies rows.
- Next: compare packed byte-color half-size rows and the remaining gradient work against
  their scalar paths, and a packed source-over kernel against its row-wise scalar implementation.
- Done when: supported pixel formats, alpha preservation, odd widths, stride, overlap, and tails
  match existing behavior and each retained kernel beats callback dispatch.
- Related: std.core.042, std.core.043, compiler.codegen.022.

### std.pixel.041 — Convolution, resize, smart-crop, and Haar kernels remain scalar

- Evidence: RGBAF32 horizontal and vertical resampling now bypass per-pixel format dispatch. Four
  bicubic 640 × 480 to 1024 × 768 resizes measured a native median of 237 ms before and 151 ms
  after, and a JIT median of 569 ms before and 348 ms after. Straight RGBA8 and BGRA8 resize now
  fuse byte-to-premultiplied-float input and float-to-straight-byte output. For bicubic 1920 × 1080
  to 1280 × 720, native medians improved 27–40% across opaque and variable-alpha inputs; all output
  bytes matched the generic reference in the four benchmark workloads, including transparent
  pixels. The broader resize matrix bounds integer components to one unit and RGBAF32 to 1e-6;
  8-bit alpha remains exact. Dedicated odd-width RGBA8/BGRA8 fusion cases remain byte-exact.
  Other formats still use the generic pixel path. The 2D Haar transform reuses one scratch buffer
  across rows and columns; five alternating Release native pairs of 1,000 128 × 128 transforms
  improved from 88–97 ms to 63–67 ms with bit-exact output.
- Next: vectorize interior convolution, horizontal/vertical resampling for remaining formats,
  integral-image box output, Sobel/normalization maps, and contiguous Haar passes while keeping
  borders and unfavorable gathers scalar.
- Done when: golden images remain within the declared numeric tolerance and representative
  large-image workloads show per-stage gains.
- Related: std.core.044, compiler.codegen.022.

### std.pixel.042 — LUT and transcendental image filters have no packed path

- Evidence: straight-byte `colorize` at strength 1 now writes a byte HSL table directly, with exact
  output and alpha checks across RGB8, BGR8, RGBA8 and BGRA8. Paired Release native 4096 × 4096
  measurements per call fell from 40.5 to 32.1 ms for RGB8 and 38.8 to 32.2 ms for BGRA8; strength
  0.5 showed no consistent change.
- Next: use gathered tables or vector math to accelerate gamma, contrast, fade, intermediate-strength
  colorize, HSL, and noise kernels without weakening their output contract merely to fit today's
  instruction set.
- Done when: each filter declares exact or bounded-error parity, uses the profitable gather/math
  path under feature dispatch, and retains a scalar fallback.
- Related: std.core.042, std.core.044, std.core.047.

### std.pixel.043 — CPU span packing stops before translucent blending and complex shading

- Evidence: `rendercpu.swg` already clears packed spans, evaluates four edge samples, and writes
  full covered constant-color BGRA groups with channel masks. Its translucent alpha path keeps
  scalar float rounding, and gradient, MSDF and general texture shading retain per-pixel work.
- Evidence: aligned `RGBA8`, `RGB8`, `BGR8` and `Gray8` copy rectangles also used to fall through
  triangle rasterization even though their mapping is one texel per device pixel. They now reuse
  the clipped direct-copy path: RGBA reorders four pixels at a time into the `BGRA8` target, while
  24-bit and gray inputs expand with a short scalar row loop. Clipped channel and alpha checks
  cover the conversions. A Linux Release run of eight 1024x768 `RGB8` copies measured 8.2 ms
  through the direct path and 143.3 ms through triangle sampling across two direct and one fallback
  sample. A staged-buffer SIMD conversion measured 10.9 ms on the same workload, so the scalar
  expansion stays in place.
- Evidence: nearest `Copy` rectangles that scale a texture still rasterized two triangles and
  shaded every covered pixel. The direct rectangle path now maps clipped destination pixel centers
  with the renderer's 1/256-quantized nearest rule and copies the selected texels into `BGRA8`.
  The 3x2-to-7x5 clipped regression checks that mapping. Eight Linux Release copies from 640x480 to
  1024x768 measured 10.2 ms direct versus 115.5 ms through triangle sampling. Hoisting the x/y
  scale factors first reduced the direct route from 35.6 ms to 30.4 ms median; caching the x map
  once per rectangle reduced it again to a 10.2 ms median across three runs.
- Evidence: nearest `Alpha` draws of straight `BGRA8` and `RGBA8` textures now use the same scaled
  texel map and blend into the clipped `BGRA8` target while preserving its alpha channel; an active
  white matte receives the same blend. A clipped RGBA8 3x2-to-7x5 comparison checks channel-mask
  parity. Eight Linux Release draws of a 640x480 texture to 1024x768 measured a 17.4 ms direct
  median versus 192.8 ms through triangle sampling across three runs.
- Evidence: two-stop gradient samples bypass the ordered-stop search while preserving the same
  endpoint handling and interpolation function. Eight Linux Release draws of a 1024x640 gradient
  measured a 31.3 ms median, down from 42.0 ms across three matched runs.
- Evidence: clipped horizontal two-stop gradient rectangles precompute the visible color row and
  reuse it across destination rows with the existing packed Alpha blend. The scissored Repeat-gradient
  test compares RGB output against the general triangle route and verifies the masked alpha byte.
  Eight Linux Release draws at 1024x640 measured a 5.6 ms median, down from 31.3 ms through
  triangle sampling across three runs.
- Evidence: axis-aligned vertical two-stop gradient rectangles now sample once per destination row
  and reuse the packed color across its span. Eight Linux Release draws at 1024x640 measured a 4 ms
  median, down from 33 ms through the RGB-only triangle route across three runs.
- Evidence: scaled nearest `BGRA8` and `RGBA8` copies gather four source texels per SIMD store,
  swapping red and blue for RGBA sources; `RGB8`, `BGR8` and `Gray8` retain scalar expansion after
  a three-run Release comparison found the attempted packed expansion slower. Clipped 3x2-to-7x5
  and 5x3-to-11x7 tests check exact source texels across the formats. Eight Linux Release `BGRA8`
  draws from 640x480 to 1024x768 measured a 4 ms median, down from 9 ms with the same source map
  and scalar writes across three runs.
- Next: extend profitable horizontal spans to those remaining cases, specializing by program,
  blending and format rather than adding branches to one universal loop.
- Done when: clip and layer boundaries remain exact, byte/golden parity or a deliberately
  specified numeric tolerance protects rounding, and stage and application benchmarks justify
  each retained path. Gather-dependent sampling needs its own measured decision.
- Related: std.core.042, std.core.044, std.core.047, std.core.049.
