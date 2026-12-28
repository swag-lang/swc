# Pixel Backlog

This backlog covers the module-wide rendering, effects, image transformations, surface,
texture-sampling, vector-output, and geometry contracts of `std/pixel`. Image decoding, encoding,
metadata, multi-image input, and SVG decoding live in [std.pixel.image.md](std.pixel.image.md).

Evidence, investigations, and intended outcomes owned by `std/modules/pixel` stay together in
these two scopes. Compiler issues belong in [std.compiler.md](std.compiler.md). Language changes belong in
[language.design.md](language.design.md). Font parsing and shaping belongs in
[std.truetype.md](std.truetype.md). Platform renderer selection belongs in
[platform.portability.md](platform.portability.md). [README.md](README.md) has the whole layout.

Entries stay in one flat list. Delete an entry when it
ships; history lives in Git, not here.

## Entries

### std.pixel.001 — Images and rendering have no complete color-space contract

- Tags: #feature #design #conformance #gpu #rendering #api #image
- Evidence: `Image.colorEncoding` tells linear light from sRGB values, and linear images are encoded
  when they become integer samples or textures. Primaries are still unstated: every decoder converts
  to sRGB or leaves its samples as they are. Float TIFF, PFM, FITS, RLA and most integer files stay
  `Unspecified`. Brushes, gradients, blending, texture interpolation, render targets, and surfaces
  still work on encoded values, and Prism samples linear color textures as if they were encoded.
- Next: add the primaries, the default assumptions, and the working space for each operation.
  Connect the existing limited ICC parser after defining how profiles accompany images and
  renderer resources.
- Done when: an image and a surface each declare their color space, conversion is explicit,
  linear-light and encoded-space operations are intentionally distinguished, and CPU/GPU fixtures
  catch dark-edge and gradient errors.
- Related: std.pixel.015, std.pixel.016, std.pixel.image.019, std.pixel.002, std.pixel.003

### std.pixel.002 — No wide-gamut surface contract

- Tags: #feature #design #gpu #rendering #api #image
- Evidence: float and 16-bit images can store values precisely, but painter targets remain RGBA8
  and no image, texture, or display surface can declare Display P3 or Rec.2020 primaries.
- Next: make wide-gamut image/texture/render-target formats and output conversion part of the
  renderer capability contract.
- Done when: Display P3 content retains out-of-sRGB colors through load, effects, composition,
  and presentation on a capable surface, with a defined conversion on an sRGB surface.
- Related: std.pixel.001, std.pixel.image.019, std.pixel.003, platform.portability.066

### std.pixel.003 — No HDR presentation and tone-mapping path

- Tags: #feature #design #gpu #rendering #api #image
- Evidence: half/full-float CPU images retain extended values, and linear light has its reference
  white at one, but render targets are RGBA8 and renderers clip light at one, without tone mapping.
  No API carries mastering/content-light metadata, display capability, or tone-map policy.
  Direct2D's advanced-color sample uses an FP16 pipeline and explicit display adaptation.
- Next: define scRGB/PQ/HLG representation boundaries, scene/display luminance units, FP16 surface
  capabilities, metadata ownership, and HDR-to-SDR fallback before choosing a tone mapper.
- Done when: an HDR fixture reaches a capable display without clipping, produces a stable SDR
  rendering through an explicit tone mapper, and never silently treats encoded PQ as linear RGB.
- Related: std.pixel.001, std.pixel.image.019, std.pixel.002, std.screen.005

### std.pixel.004 — Painter texture sampling stops at nearest and bilinear

- Tags: #feature #gpu #rendering #api #image
- Evidence: `InterpolationMode` has only `Pixel` and `Linear`; generic textures have no mip chain,
  cubic reconstruction, anisotropic policy, or explicit edge mode. Minified or oblique content
  therefore aliases, while large magnification cannot select a higher-quality reconstruction.
  [Skia sampling options](https://github.com/google/skia/blob/main/include/core/SkSamplingOptions.h)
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
- Related: std.pixel.014, std.pixel.image.042

### std.pixel.005 — No painter-native PDF output

- Tags: #feature #dedup #design #api #pdf
- Evidence: the PDF writer lives above Pixel in `std/gui` and cannot consume an arbitrary painter
  recording while preserving paths and text. PDF output from the print dialog rasterizes each
  sheet at 300 DPI, so printed text cannot be searched or selected and vector detail is lost.
- Next: decide whether to move that writer below both consumers or implement a painter command
  visitor over it; do not create a second unrelated PDF serializer.
- Done when: supported paths, text, clipping, transforms, and raster images remain native PDF
  objects, unsupported effects have a documented raster fallback, and printing no longer depends
  on GUI internals.
- Related: std.pixel.006, std.pixel.007, std.pixel.046, app.capture.001, std.gui.030

### std.pixel.006 — No arbitrary painter-to-SVG output

- Tags: #feature #design #rendering #api #image
- Evidence: `Svg.Document` serializes its own narrow shape model, not a completed painter command
  stream containing text, clips, layers, textures, and blend modes.
- Next: define a painter recording visitor and explicit vector/raster fallback policy shared with
  PDF where the formats permit it.
- Done when: portable painter commands serialize to SVG with preserved vector geometry and
  text, and unsupported operations rasterize only their minimal affected bounds.
- Related: std.pixel.005

### std.pixel.007 — No PostScript output

- Tags: #feature #design #validate
- Evidence: printing targets may still require PostScript, but neither the PDF writer nor Pixel has
  such a surface.
- Next: validate an actual consumer and target before committing an implementation; if justified,
  define it as a distinct backend over the same recording visitor.
- Done when: either a named target proves unnecessary and the entry is removed, or that target
  receives a conforming document with explicit raster fallbacks.
- Related: std.pixel.005

### std.pixel.008 — No path trimming effect

- Tags: #feature #rendering #api
- Evidence: dashing exists, but a caller cannot retain only a normalized or absolute arc-length
  interval of a path for reveal animation, progress strokes, or motion graphics.
- Next: implement trimming over the public measurement contract from std.pixel.009, including
  wrapped and closed intervals.
- Done when: line, quadratic, cubic, arc, multi-contour, closed, empty, and wrapped paths trim
  with stated tolerance and preserve contour direction.
- Related: std.pixel.009, std.pixel.010, std.pixel.011

### std.pixel.009 — No public path measurement

- Tags: #feature #api
- Evidence: flattening computes private segment geometry, but callers cannot obtain total length or
  sample a point and tangent at distance.
- Next: expose an immutable measurement object or operation with declared flattening tolerance and
  contour selection.
- Done when: total length and clamped point/tangent sampling cover every segment kind, empty and
  zero-length contours, and repeated sampling does not re-flatten the path.
- Related: std.pixel.008

### std.pixel.010 — No corner path effect

- Tags: #feature #rendering #api
- Evidence: rounded rectangles are primitives, but arbitrary polyline/path corners cannot be
  replaced by tangent arcs before stroking or filling.
- Next: define radius clamping, open/closed contour behavior, and curve-corner policy, then produce
  a new path without mutating the source.
- Done when: acute, obtuse, short-edge, open, closed, and self-intersecting fixtures have stable
  geometry and preserve winding where defined.
- Related: std.pixel.008, std.pixel.009

### std.pixel.011 — Painter paths cannot use polygon boolean operations

- Tags: #feature #dedup #api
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

### std.pixel.012 — No public image-filter graph

- Tags: #feature #design #gpu #rendering #api #image
- Evidence: blur and shadow are layer operations, and SVG evaluates a private linear subset. There
  is no public DAG that applies effects to rendered content, shares an intermediate, or feeds one
  result to several consumers. `ImageGraph.mix` now supports two immutable `ImageBatch` branches
  sharing one source and joining with Copy or straight byte SourceOver. Skia's filter contract
  maps crop bounds through node inputs.
  [Skia image filters](https://github.com/google/skia/blob/main/include/effects/SkImageFilters.h)
- Next: define graph inputs, immutable node ownership, bounds propagation, evaluation, temporary
  target lifetime, caching, color-space transitions, and backend fallback independently of the
  concrete node catalogue.
- Use the same Auto, Cpu and Gpu processing policy as eager Image calls. Resolve placement for the
  whole graph before execution, preserve fan-out and reject unsupported forced GPU nodes by name.
  Exercise a shared blur feeding two consumers on a machine without Vulkan and on hardware.
- Done when: one graph can branch and rejoin, evaluates identically on CPU and GPU, allocates
  only propagated bounds, reuses unchanged intermediates, and cannot retain a dead render target.
- Related: std.pixel.013, std.pixel.014, std.pixel.015, std.pixel.016, std.pixel.017,
  std.pixel.001, std.pixel.018, std.pixel.063

### std.pixel.013 — No composable blur effect node

- Tags: #feature #gpu #rendering #api #image
- Evidence: `Layer.applyBlur` and `Painter.setBlurShader` cannot consume another graph node or
  publish their result to multiple consumers.
- Next: implement a separable blur node over std.pixel.012 with declared edge and crop behavior.
- Done when: blur composes with offset, blend, and merge, propagates its expanded bounds, and
  CPU/Vulkan parity covers transparent edges and large radii.
- Related: std.pixel.012, app.capture.004

### std.pixel.014 — No composable transform effect node

- Tags: #feature #rendering #api #image
- Evidence: painter transforms affect drawing state and eager image transforms materialize pixels;
  neither provides an affine node that consumes another effect result with explicit sampling,
  cropping, and tiling.
- Next: make translation the first case of an affine transform node, with crop and tile policy in
  options rather than separate hard-wired evaluation paths.
- Done when: an input can be translated, scaled, rotated, cropped, and tiled while bounds and
  sampling remain deterministic on both renderers.
- Related: std.pixel.012, std.pixel.004, app.capture.004

### std.pixel.015 — No composable color-matrix effect node

- Tags: #feature #rendering #api #image
- Evidence: eager image filters change individual channels, but no rendered input can receive a
  4x5 RGBA matrix inside an effect graph.
- Next: add the node with explicit straight/premultiplied and working-space behavior.
- Done when: the node represents saturation, grayscale, channel exchange, tint, and alpha
  scaling without special cases, and agrees on CPU and GPU in the chosen working space.
- Related: std.pixel.012, std.pixel.001

### std.pixel.016 — No composable blend effect node

- Tags: #feature #rendering #api #image
- Evidence: painter blend modes combine a new draw with the active target; they cannot combine two
  named effect results without caller-managed render targets.
- Next: expose two graph inputs, the painter's complete artistic blend family, and a clear input
  order and alpha contract.
- Done when: every portable painter blend mode combines two graph branches with parity and
  color-space tests.
- Related: std.pixel.012, std.pixel.001

### std.pixel.017 — No composable merge effect node

- Tags: #feature #rendering #api #image
- Evidence: callers must currently build an ordered source-over merge as a chain of manual layers
  or pairwise blends.
- Next: add an ordered variadic graph node with empty and single-input semantics.
- Done when: zero, one, and many inputs have specified bounds and ownership, and a shared input
  is evaluated once even when several merge branches reference it.
- Related: std.pixel.012

### std.pixel.018 — The effect baseline stops before masks and spatial filters

- Tags: #feature #design #conformance #rendering #api #image
- Evidence: Direct2D's standard effect set includes alpha mask, convolution, morphology,
  displacement, transfer curves, and lighting. Pixel has eager `applyKernel`. The SVG reader
  evaluates a private graph on the CPU, in the axes of the filtered element and in bounded tiles, with
  sRGB or linear light, named inputs, flood, color matrix, offset, Gaussian blur, drop shadow, merge,
  all the composite operators, and the normal, multiply, screen, darken and lighten blends.
- Evidence: an SVG filter with another primitive or blend mode, or with
  `primitiveUnits='objectBoundingBox'`, leaves its element unfiltered. The `x`, `y`, `width` and
  `height` of a primitive are ignored. One paint computes at most 128 million samples of masks and
  filters, about twenty seconds, and leaves out the elements beyond.
- Next: after std.pixel.012 lands, rank the missing node families against SVG filters, capture
  effects, and image-editor consumers; commit only the smallest coherent v1 set and map SVG filter
  references onto the same DAG.
- Done when: the v1 node matrix records support, fallback, bounds, and color behavior for CPU
  and GPU, and SVG no longer maintains a separate effect execution model.
- Related: std.pixel.012, std.pixel.001

### std.pixel.019 — Image pipelines always materialize full intermediates

- Tags: #feature #optim #design #memory #api #image
- Evidence: `ImageReader` can produce tiles for addressable BMP and TIFF data (std.pixel.image.039).
  The eager crop/resize/filter implementations still use complete buffers and have no streaming
  sink, so a sequence of local operations requires whole-image storage.
- Next: measure real large-image consumers, then design a read-only region producer and streaming
  sink for the subset of local operations that can be tiled. Bound CPU staging and device allocations
  separately, carry halo and dirty regions through the resident scheduler in std.pixel.063, test
  tiles that cross workgroup boundaries and compare forced CPU and GPU on hardware. Repeat with
  Auto and Cpu without a driver. Keep global analyses such as `Image.smartCrop` explicitly separate.
- Done when: a crop/resize/color pipeline over an image larger than RAM has bounded measured
  peak memory, deterministic edge halos, parallel tile execution, and the same output as the eager
  path within stated tolerance.
- Related: std.pixel.image.038, std.pixel.image.039

### std.pixel.020 — Measured strokes are not yet what an ordinary stroke does

- Tags: #feature #optim #gpu #rendering
- Evidence: under `PaintParams.DistanceStrokes` a stroke segment is one quad (`drawpath.swg`)
  carrying the signed distance to its centre line around `StrokeCoverageBias` (`painter.swg`),
  and both backends resolve it the same way. Joins, caps and dash caps still emit a quad plus an
  antialiasing band per edge through `drawJoin`/`drawJoinBevel`/`drawJoinRound`/`drawJoinMiter`,
  which is most of a stroke's cost once joins are not skipped. The flag is opt-in. Only
  `Svg.Drawing.paintImpl` enables it.
- Evidence: on fitted Wuppertal at 3 894 × 2 142 device pixels, strokes account for
  16.63 of the 18.68 million recorded vertices. The decoded page has 374,232 line
  segments, 147,568 curves and zero raster image items. Enabling measured strokes drops
  the frame to 11.96 million vertices, but changes 787,462 pixels. Turning off vector
  antialiasing drops it to 6.36 million vertices and changes 1,160,757 pixels.
- Next: give joins and caps the same signed distance. A join is a wedge whose distance runs
  from its pivot, and a cap is a half disc or a square around it, both affine per triangle.
  Then compare a widget's one-pixel rule at native size with and without the flag before
  considering it as the default. Measure packing the existing quads with shared vertices and
  unchanged triangle order and coverage for callers that require pixel-identical strokes.
- Done when: a stroke emits a constant small number of vertices per segment and per join, the
  CPU and Vulkan backends still agree, and `DistanceStrokes` is either the default or has a
  written reason not to be.
- Related: std.pixel.008, std.pixel.026

### std.pixel.022 — Measure whether the clipper should join contours during the sweep

- Tags: #optim #investigate #rendering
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

- Tags: #optim #test #rendering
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

### std.pixel.026 — Stroking a page costs four times filling the same geometry

- Tags: #optim #gpu #rendering #pdf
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

### std.pixel.027 — Dynamically registered typefaces cannot be released before module shutdown

- Tags: #feature #design #memory #api #font #pdf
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

### std.pixel.028 — Fallback selection does not yet preserve shaping clusters

- Tags: #bug #feature #rendering #i18n #font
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
- Related: std.truetype.008, std.truetype.009

### std.pixel.030 — Choose cheaper shaders for remaining triangle-routed rectangles

- Tags: #optim #gpu #rendering
- Evidence: remaining textured and complex-shading rectangles can still reach coverage work in
  `aa.frag`. `simple.frag` differs on transparent texels in some blend modes; explicit blur,
  resolve, font and custom programs need their existing behavior.
- Next: profile triangle-routed batches against direct copy and blend routes, counting program
  switches. Prove transparent-texel and clip-mask equivalence for each safe case. On CPU, profile
  sampling, modulation, coverage and blend separately. Packed U32 bilinear arithmetic kept pixels
  exact but needs matched-load evidence; preserve the two 16.16 steps in `render.bilinear.swg`.
- Done when: a central selection policy measurably improves safe cases and exact boundary
  regressions pass on native CPU and GPU.

### std.pixel.031 — Nothing reaches the unordered-intersection path

- Tags: #test #investigate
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

### std.pixel.034 — Complete renderer initialization and readback failure recovery

- Tags: #bug #robustness #gpu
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

### std.pixel.036 — Scaled comic reference differs across offscreen backends

- Tags: #bug #test #investigate #rendering #linux #image
- Evidence: Scope's unchanged `viewer.comic.page` reference differs on Linux by 41 pixels beyond
  the OpenGL tolerance and 11,719 pixels in exact CPU comparison. The CPU result is byte-identical
  with and without the RTF image-loader refactor, isolating this from that reader change.
- Next: compare the fitted source/destination rectangles and recorded image sampling against the
  reference, then isolate fitting, sampling and readback with the same comic fixture. Keep the
  existing reference until the discrepancy is explained.
- Done when: the comic capture and a reduced sampling case pass on the supported backends under
  the declared sampler tolerance without retries or unreviewed reference replacement.

### std.pixel.037 — Linux offscreen UI references differ consistently on the baseline

- Tags: #bug #test #investigate #ui #rendering #linux
- Evidence: Linux Mesa goldens diverged from the stored GUI, Capture and Vault references
  on menus and floating surfaces. The same 34 mismatches reproduce independently of HTML
  viewport changes. A full Scope run can stall enumerating the fixture folder, so reduce
  one stable mismatch in a focused native case.
- Next: reduce one stable menu/background difference and compare recorded colors, rasterization
  and backend readback against the reference platform before changing any expected image.
- Done when: the differences have a demonstrated cause and supported backends pass their
  declared tolerances with independently reviewed references.

### std.pixel.038 — A hatch has a different period on the two renderers at a fractional content scale

- Tags: #bug #conformance #gpu #rendering
- Evidence: at 1.25 content scale, the CPU lays out an eight-unit hatch as a ten-device-pixel
  period. OpenGL draws an eight-pixel period despite describing the pattern in the same path
  units. Applying the fractional scale to the dedicated hatch scene gave 424 differing pixels.
- Next: find which side follows the contract of a hatch brush at a content scale that is not one,
  starting from the uniforms the OpenGL tile path receives for that draw; fix the other side and
  add the scaled scene to `hatch.parity.ogl.swg`.
- Done when: a scaled hatch scene passes in the dedicated parity suite and a focused
  renderer comparison covers the affected Capture task tile.

### std.pixel.039 — GPU glyph output can vary by one antialiasing level

- Tags: #test #investigate #gpu #rendering #linux #font
- Evidence: the Linux offscreen OpenGL `text.drawingorder.swg` fixture can differ by one
  RGB level after warming the glyph atlas with a different run. CPU RGB, all alpha and
  glyph geometry remain exact. The GPU fixture permits that one level until isolated.
- Next: compare the glyph's atlas cell, UV interpolation and MSDF sampling to determine whether
  this is expected hardware rounding or atlas-placement leakage.
- Done when: repeated draws match exactly across atlas warm orders, or an isolated shader-level
  probe demonstrates why the one-byte GPU tolerance is necessary.

### std.pixel.040 — Half-size and gradient paths still have unoptimized scalar work

- Tags: #optim #simd #image
- Evidence: formats outside packed RGB/BGR, RGBA/BGRA and RGBAF32 half-size paths use generic
  reads and writes. Four-corner and logical-pixel gradients operate one pixel at a time.
- Next: measure packed byte-color half-size rows against their scalar paths, accelerate the
  remaining gradients, and compare packed source-over with the row-wise scalar path.
- Done when: each retained kernel beats callback dispatch and existing behavior holds for supported
  formats, alpha, odd widths, stride, overlap and tails.
- Related: std.core.042, std.core.043, std.compiler.082

### std.pixel.041 — Vectorize the remaining convolution, resize, smart-crop and Haar kernels

- Tags: #optim #simd #image
- Evidence: formats beyond RGBAF32 and straight RGBA8/BGRA8 resize still use generic pixel access.
  Convolution interiors, smart-crop maps and the contiguous Haar passes remain candidates.
- Next: accelerate convolution interiors, remaining horizontal/vertical resampling, integral-image
  box output, Sobel/normalization maps and contiguous Haar passes. Keep scalar borders and costly
  gathers where they perform better.
- Done when: representative large images show per-stage gains. Preserve the existing resize
  bounds of one integer unit or 1e-6 for RGBAF32, exact 8-bit alpha and odd-width fusion parity.
- Related: std.core.044, std.compiler.082

### std.pixel.042 — Add profitable packed paths to the remaining image filters

- Tags: #optim #simd #image
- Evidence: straight-byte `colorize` at strength 1 has a direct byte HSL table. Intermediate
  strength showed no consistent gain from that change.
- Next: evaluate gathered tables and vector math for gamma, contrast, fade, intermediate-strength
  colorize, HSL and noise without weakening the existing output contract.
- Done when: filters declare exact or bounded-error parity, feature dispatch selects only
  profitable variants, and each variant retains a scalar fallback.
- Related: std.core.042, std.core.044, std.core.047

### std.pixel.043 — Extend packed CPU spans to remaining blend and shading cases

- Tags: #optim #simd #rendering
- Evidence: full-coverage fills, select copy formats and axis-aligned gradients already have
  span paths. General texture, MSDF and more complex gradients retain per-pixel work, and
  translucent blending must preserve its rounding. Packed expansion for scaled RGB8/BGR8/Gray8
  was slower in the prior Release comparison.
- Next: profile remaining cases by program, blend and source format. Measure gather-dependent
  sampling independently and specialize only profitable spans.
- Done when: retained paths improve measured renderer/application work and preserve clip and
  layer boundaries and exact pixels or a documented numeric tolerance.
- Related: std.core.042, std.core.044, std.core.047, std.core.049

### std.pixel.044 — Tessellation can fault on a nested textured clip

- Tags: #bug #crash #robustness #rendering #pdf
- Evidence: the tessellation fallback for a PDF image clipped by two overlapping curved
  paths can fault inside `Tessellate.addEdgeEvent` after mapping the intersection into
  the image's nonuniform local coordinates. This reproduces on the Linux Release
  baseline at `838d348519` and at `8f3ae068e1adb6113ae2ac496b540af9391a9cbc`;
  on the latter, the seven existing PDF clip tests pass before the reproducer faults in JIT.
- Progress: two circular clips over a 110 by 80 image reproduce a repeating triangle walk.
  The collinearity tolerance admitted vertices beyond the remaining constrained segment.
  The sweep now requires progress along that segment and uses the slab fill when it fails.
- Done when: all renderers draw the clipped image, including a fractional boundary,
  and the spline and hole tessellation tests continue to pass.

### std.pixel.046 — Record reusable renderer-independent paint commands

- Tags: #feature #design #rendering #api
- Evidence: a `Painter` records work for its associated renderer and can emit backend-specific
  scan commands. Cached document geometry is reused, but callers cannot freeze and replay the
  drawing on another renderer or iterate the original paths and text. Skia records an
  immutable picture separately from its destination.
  [Skia picture recorder](https://github.com/google/skia/blob/main/include/core/SkPictureRecorder.h)
- Next: define a high-level recording contract for geometry, paints, text, transforms and
  clips, with explicit ownership for referenced images and fonts. Replay through existing
  recording paths before attempting cross-frame caching.
- Done when: a captured subscene replays at different scales and on both backends with the same
  bounds and declared output tolerance, while a vector visitor retains paths and text.
- Related: std.pixel.005, std.pixel.006, std.pixel.049

### std.pixel.047 — Return stroked outlines and test geometry against the actual paint shape

- Tags: #feature #api
- Evidence: `LinePathList.offset` expands polygonal contours, while `Painter.drawPath` builds
  cap, join, dash and outline geometry for submission. No public method returns that styled
  silhouette, and contour containment alone cannot identify painted stroke coverage. Qt
  exposes a fillable path from its stroker alongside containment queries.
  [Qt painter path and stroker](https://github.com/qt/qtbase/blob/dev/src/gui/painting/qpainterpath.cpp)
- Next: expose the measured stroke silhouette under the same tolerance and transform rules as
  drawing, and provide fill-rule and stroke containment over its geometry.
- Done when: representative dashed, capped, outlined and mitered paths return expected
  containment at visible edges, including holes, open contours and fractional scales.
- Related: std.pixel.009, std.pixel.011, std.pixel.020, std.pixel.026

### std.pixel.048 — Borrow packed pixels with stride, orientation and explicit allocation bounds

- Tags: #feature #safety #memory #api #image
- Evidence: `Image` owns tightly packed bottom-up rows. The renderer accepts borrowed strided
  YUV planes, while packed upload requires an owned `Image` or tightly packed bytes.
  Skia's pixmap borrows pixels with independent row stride and exposes subviews.
  [Skia pixmap](https://github.com/google/skia/blob/main/include/core/SkPixmap.h)
- Next: introduce checked packed image views with read-only and writable contracts, capacity,
  stride, row order and alpha mode. Start with subviews, renderer upload and copy into an
  owned image while keeping memory ownership with the caller.
- Done when: padded top-down native buffers, existing bottom-up images and bounded subregions
  upload identically without a full repack, and invalid or overflowing ranges are rejected.
- Related: std.pixel.019, std.screen.001

### std.pixel.049 — Scope antialiased path clips with nested intersection and difference

- Tags: #feature #gpu #rendering #api
- Evidence: `Painter` has a rectangular clip stack and a coverage region assembled from
  additive or subtractive draws. There is no push/pop operation for antialiased path clips;
  PDF currently computes path intersections before drawing. Skia combines path clips under
  intersect or difference within its save/restore stack.
  [Skia canvas clipping](https://github.com/google/skia/blob/main/include/core/SkCanvas.h)
- Next: define the lifetime and combination of nested coverage clips, including transforms
  captured when a clip is pushed and behavior when a layer is entered or left.
- Done when: nested curved intersection and difference render consistently on CPU and GPU,
  and restoring a clip restores its original coverage across layers and transforms.
- Related: std.pixel.011, std.pixel.044

### std.pixel.050 — Update changed texture regions without reuploading the full image

- Tags: #feature #optim #gpu #api #image
- Evidence: `IRenderer.updateTexture` replaces a texture's complete storage. The Vulkan glyph cache
  already uploads a region through its private atlas path. Skia supports source
  subset operations and explicit input row stride.
  [Skia pixmap subsets](https://github.com/google/skia/blob/main/include/core/SkPixmap.h)
- Next: expose checked partial uploads in texture coordinates, carrying strides through the
  packed pixel-view contract. Define how a partial write affects mip levels and what backend
  failure means for texture validity.
- Done when: updating adjacent rectangles reproduces a full upload, untouched pixels remain
  intact, padded input works, and large textures transfer only the selected rectangles.
- Related: std.pixel.004, std.pixel.048

### std.pixel.051 — Draw bounded indexed meshes with vertex color and texture coordinates

- Tags: #feature #gpu #rendering #api
- Evidence: painter paths tessellate into internal triangle batches, but portable callers
  cannot submit an indexed 2D mesh. Skia accepts explicit indexed vertices, optional texture
  coordinates and per-vertex color through its canvas.
  [Skia vertex drawing](https://github.com/google/skia/blob/main/include/core/SkCanvas.h)
- Next: expose a checked mesh draw operation over the existing triangle batch contract,
  defining interpolation, transform, clip and blend behavior for optional vertex attributes.
- Done when: a shaded surface and deformed texture render consistently on the CPU and GPU,
  and degenerate meshes, invalid indices and incompatible texture resources have defined results.
- Related: std.pixel.004, std.pixel.046

### std.pixel.054 — Publish the color transfer and Lab conversions

- Tags: #refactor #dedup #conformance #api #image
- Next: make sRGB to linear (both directions) and Lab D50 to sRGB public, then migrate the Gui,
  Prism and XCF copies; offer a gamma-correct mip reduction with them.
- Done when: CPU code outside shaders and SIMD kernels has no private transfer curve or Lab matrix.
- Evidence: the sRGB curve is copied about a dozen times, Lab three times with different constants,
  and only the Prism cooker reduces mips in linear light.

### std.pixel.055 — One planar YUV conversion in both directions

- Tags: #feature #refactor #dedup #api #video #image
- Next: give Pixel matrix and range parameters for YUV to RGB and RGB to YUV, and use it for Y4M,
  NV12 and the bitmap subtitle colors.
- Done when: codec-mandated kernels are the only other matrices.
- Evidence: four 8-bit YUV to RGB matrices exist, Y4M is BT.601 only with its own SIMD path, and RGB
  to YUV has no Pixel service.

### std.pixel.056 — One rule for luminance and contrasting ink

- Tags: #dedup #design #rendering #api #image
- Next: choose the weights of `grayscaleValue`, `Image.grayscale` and black or white ink, and
  migrate the Gui, Capture and Scope copies to `Color`.
- Done when: the same color gives the same gray and ink everywhere.
- Evidence: BT.601 and BT.709 weights are mixed, inside Pixel too.

### std.pixel.057 — Round the gray case of HSL

- Tags: #bug #dedup #rendering #image
- Next: round in `Color.setHsl` when saturation is zero and remove the two Scope workarounds.
- Done when: a test gets the same rounding for gray and colored inputs.
- Evidence: the gray branch truncates; the PPTX theme and XLSX cell colors special-case it.

### std.pixel.058 — Reuse Pixel for curves, compositing and reductions

- Tags: #refactor #dedup #rendering #image
- Next: replace the private arc-to-Bezier, cubic evaluation, premultiply, source-over and nearest or
  bilinear reductions of Scope, Capture, Gui, HEIF overlays and the Haar statistics where their
  results allow it.
- Done when: each remaining copy states why it differs.
- Evidence: Linux Gui premultiplies by truncation; the Haar reduction aliases although an area
  resize exists.

### std.pixel.060 — Run all local image filters and color conversions on either processor

- Tags: #feature #test #conformance #gpu #simd #image
- Evidence: all ten packed integer formats use GPU inversion with exact byte parity, and all eight
  normalized float formats have GPU shaders with explicit rounding and capability checks. Fill and
  clear cover all packed formats. Straight RGBA8 and BGRA8 also support gamma, contrast, fade,
  grayscale, lightness and channel writes.
- Next: cover the remaining depths, alpha associations and domains in local filters, then add
  colorize, gradients, keying and transparency operations.
- Seeded FastNoise runs all eight kinds on strict-FP32 compute devices for straight RGBA8 and BGRA8.
  It keeps the native bottom-up coordinates and signed seed, repeats exactly on a device and preserves
  alpha. CPU and GPU RGB differ by at most one byte. SoftGpu verifies repeats and bounds, and Vulkan
  without strict FP32 controls gives a typed decline. Extend the format and strict physical-device
  coverage. Compare wider fractal settings against the CPU before raising the 32-octave and gain bounds.
- Packed byte format conversion matches the native RGB/BGR and gray matrix, including native
  luminance rounding ties. Premultiplied channel changes, gray replication and alpha removal to
  RGB use the same stored color and alpha rules. Straight RGB/RGBA and gray inputs also support
  exact 8/16-bit conversion where the destination remains color or the source is gray. Extend
  premultiplied, floating-point and linear-light variants. Straight RGB to gray involving
  a 16-bit layout now runs on strict float32 devices with the native component values,
  Rec. 709 coefficients and independent alpha quantization. Straight
  half-float gray and RGB color transfer now uses exact packed sample tables on GPU, with and
  without alpha. The grayscale integer ICC path uses the same lookup kernel. Add RGB ICC,
  float32 transfer and premultiplied coverage. Gamma, contrast, lightness and fade provide exact
  GPU table maps for every straight packed integer layout. Tests compare all byte and word codes
  including odd rows, color encoding and alpha. Gamma, Contrast and Lightness also map
  premultiplied RGBA8, BGRA8 and GrayAlpha8 through an exact color-by-alpha table. Strict FP32
  grayscale blends on premultiplied RGBA8, BGRA8, RGBA16, GrayAlpha8 and GrayAlpha16 match
  the native luminance and quantization and preserve stored alpha. Straight RGBF32 and RGBAF32 grayscale use strict FP32 and match the
  native blend for finite colors in [-1, 1], including opposite signs and subnormals.
  Premultiplied GrayAlpha16 and RGBA16 support exact replacement alpha
  with native saturation and luminance rounding. Nonzero replacement uploads a single 256 KiB
  normalization table and uses strict FP32 arithmetic. The same shader converts between both
  alpha associations on these formats with exact stored alpha and native color samples. Wider
  curves and float adjustments stay open.
  Planar PQ and HLG display conversion uses native coded rows and strict device transfer, gamut
  conversion and packing. Alpha is exact and a per-pixel check bounds RGB to one byte before
  publishing. Chroma reconstruction and native Auto remain available on a machine without Vulkan.
- Cover setAlphaMode, setPixelFormat, packed rows, color transfer, ICC transforms, HDR, display range and
  planar YUV conversion using the existing CPU definitions. Preserve channel order, premultiplication at
  zero alpha, clipping, rounding, out-of-range floats and padded rows. Define seed and coordinate mapping
  for stochastic effects. Do not silently change existing randomness. Keep profitable CPU SIMD paths and
  share the math across targets.
- Use tests/cases/functional/image/filter and colorencoding plus fixtures for gray, straight and
  premultiplied RGBA/BGRA, higher depth and floats. Check unchanged alpha and padding exactly. Exercise
  unsupported formats and in-place operations under allocation failure.
- Done when: each local or color row in the inventory has a real GPU trace and a CPU reference test over
  odd dimensions and format variants, including seeded repeatability and documented numeric bounds. Auto
  passes the same tests with no loader.
- Related: std.pixel.001, std.pixel.042, std.pixel.image.019

### std.pixel.061 — Run geometric transforms, resampling and spatial kernels on either processor

- Tags: #feature #test #memory #gpu #image
- Evidence: packed crop, EXIF orientation, flip, mirror, rotate, nearest resize and nearest fit/cover
  all share the windowless pixel-map shader. Weighted resize shares the native separable contribution
  tables for the current byte and float RGBA variants and handles copy, in-place and output forms.
  Straight GrayF32 in [-1, 1] stores four bytes per intermediate pixel and matches native bits
  after grayscale luminance rounding in both passes. Fit and weighted cover reuse this path.
- Next: implement weighted covering without intermediate readback, add half-size and margin fill,
  and extend the format matrix. Keep separate evidence for devices with strict float controls.
- Use logical grids and immutable neighborhood sources. Stage overlapping results before publishing.
  Respect current edge policies, kernel weights, signed offsets, normalization, alpha and destination
  reuse. Cover canvas copies, region clipping and composition. Combine with the shared graph for blur and
  other spatial effects. Preserve CPU implementations for headless use.
- Test 1 by N, N by 1, odd sizes, padded strides, transparent borders, negative or clipped regions,
  strongly asymmetric scale, tile boundaries and identity transforms. Keep exact permutations and 8-bit
  alpha. For resize enforce existing bounds of one integer unit or 1e-6 for RGBAF32, or stricter
  operation contracts.
- Done when: all spatial rows run on hardware and CPU with identical dimensions and region semantics.
  Check all three resize forms, matching eager and tiled output, and a complete no-driver chain.
- Related: std.compiler.134, std.pixel.019, std.pixel.041, std.pixel.063

### std.pixel.062 — Process global statistics and content-aware crops on CPU and GPU

- Tags: #feature #test #concurrency #gpu #image
- Evidence: regional byte histogram accumulation, straight packed float sample ranges, and
  byte and float inspection have GPU paths with transactional host publication. Haar extraction
  resamples straight RGBA8 and BGRA8 and keeps the full decomposition resident until one final
  coefficient observation. Its native and SoftGpu fixtures compare all coefficients and count the
  actual submissions and copies. The device path requires strict float32 controls.
- Next: cover more histogram storage formats, association modes, color luminance with clipping
  marks and in wide integer and float formats, and content-aware crop stages. Grayscale float
  luminance uses inverse native display and clipping tables, exact for every binary16 code and
  the tested binary32 display boundaries. Keep counter overflow and cancellation failures transactional.
- Use deterministic merge and tie rules. Keep exact bin counts, thresholds, channel masks and crop
  coordinates. Check counter overflow, flat images, all samples in one bin, empty or clipped regions,
  floats, odd dimensions and identical scores at different coordinates. Define pass boundaries for
  full-image normalization. Keep intermediate maps resident and return only the requested statistics or
  final image.
- Done when: the matrix covers every statistics and content-aware operation. Forced hardware trace
  includes both map and reduction work, CPU-only runs need no device, and a change of tile or group size
  does not move a selected crop or change exact counts.
- Related: language.parallelism.021, std.pixel.041

### std.pixel.063 — Keep Pixel image chains resident and recover without double mutation

- Tags: #feature #optim #robustness #memory #gpu #api #image
- Evidence: reusable ImageBatch keeps crop, nearest and weighted resize, byte color adjustments,
  convolution and terminal histogram resident. Two alternating buffers bound memory for long map
  chains. Optional Auto profiles use measured costs and can recover an unpublished image on device
  failure. A trace reports placement and actual device work.
- Next: extend graph joins to further formats and keep track of host and device versions. Keep
  single eager calls synchronous.
- An explicit `ImageBatch.runPair` now records two branches from one immutable upload, reuses their
  alternate image slots and publishes both results after a single submit, readback and wait. CPU,
  software Vulkan and a no-driver Auto retry validate the shared-source contract.
- `ImageGraph.mix` owns two batches and records their Copy or straight byte SourceOver join on the
  same device. The branches share the upload, retain the first result until the join, and publish
  only the final image.
  An optional shared batch runs once before both branches. SoftGpu and software Vulkan cover
  clipped RGB8, RGBA8 and Gray16, aliased branches and a shared blur with independently shaped
  consumers. The missing-driver Auto fixture verifies whole-graph retry.
- `ImageBatch.runTiled` bounds upload, storage, readback and table bytes for straight RGBA8/BGRA8
  gamma, contrast and invert chains. A single convolution uses row stripes with the required
  neighboring rows, observes only each stripe's interior and preserves native edge behavior.
  The trace reports the actual overlap bytes, buffer peak, copies and waits. Tests cover signed
  kernels, alpha-weighted blur and fallback after a private stripe has completed. Extend this
  scheduling to chains of spatial filters and keep the same transactional publication contract.
- Track host and device versions, borrowed textures, row pitch, dirty regions and last use. A host read
  waits only for the required output. A host write invalidates stale device regions. Reuse compatible
  textures across painter and image processing on the same device. Do not require a render target for
  standalone use. Budget tiles, staging and scratch space separately. Preserve zero initialization on
  partial writes.
- Preflight strict Gpu across all nodes. For Auto choose a CPU segment or whole CPU chain when
  appropriate. Keep a recoverable input and unpublished output before retrying a failed GPU batch. Never
  replay a committed invert, noise effect or accumulated histogram. If recovery is impossible, keep
  infallible work on CPU and return an error for an explicit fallible batch.
- Done when: a resident chain has no full intermediate host round trips and no per-pass host waits.
  Verify output after a host edit, device loss, allocation failure, cancellation, target destruction and
  resize. Test exactly-once mutation, bounded memory and headless Auto with no Vulkan.
- Related: design.gpu.015, std.pixel.012, std.pixel.019, std.pixel.050

### std.pixel.064 — Prove end-to-end Pixel processing coverage including machines without graphics hardware

- Tags: #test #validate #robustness #gpu #linux #windows #image
- Next: Turn the open rows of `std/modules/pixel/tests/image-processing-coverage.md` into parameterized tests. Run each
  family against a native CPU oracle, Auto without Vulkan, Auto with hardware and strict Gpu with proof
  of execution. Use SoftGpu or lavapipe for additional SPIR-V checks only.
- Test separate processes with missing loader, no adapters, software-only driver, absent capabilities and
  no display. Verify Cpu never attempts loader access. Auto must still produce usable outputs. Strict Gpu
  must fail cleanly without mutating input. On real devices require hardware for every supported
  processing operation. For each gap keep an actionable row and a named follow-up until resolved.
- Measure end-to-end small, HD, 4K and memory-limited tiled workflows on integrated and discrete devices.
  Include cold setup, warm latency, bytes moved, peak memory and time to consumption. Preserve CPU
  goldens. Document policy selection, ownership, tolerances, no-driver behavior and runnable headless
  examples in Pixel help.
- Done when: every processing row, including eager and batch forms and codec pixel stages, has CPU and
  hardware evidence on compatible devices. The complete CPU and Auto suites pass without a GPU or Vulkan
  installation. No skipped or silently emulated hardware row is counted as coverage.
- Related: design.gpu.016, std.pixel.060, std.pixel.061, std.pixel.062, std.pixel.063,
  std.pixel.image.104
