# Pixel Image Backlog

This backlog covers image decoding, encoding, metadata, multi-image containers, and SVG input
owned by `bin/std/modules/pixel`. Module-wide rendering, effects, image transformations, surface,
texture-sampling, vector-output, and geometry work lives in [std.pixel.md](std.pixel.md).
Compiler issues belong in [compiler.frontend.md](compiler.frontend.md), [compiler.build.md](compiler.build.md),
[compiler.codegen.md](compiler.codegen.md), or [compiler.optimization.md](compiler.optimization.md). Language changes belong in
[language.design.md](language.design.md). [README.md](README.md) has the whole layout.

Entries stay in one flat list. Delete an entry when it
ships; history lives in Git, not here.

## Entries

### std.pixel.image.038 — Codecs require one complete contiguous input buffer

- Evidence: `IImageDecoder.decode` takes `const [..] u8`; `Image.load` maps the whole file and
  hands one contiguous slice to the decoder (`image/decode/decode.swg`); the incremental logic inside individual codecs is not exposed through the format-neutral API.
  Skia distinguishes incremental and scanline decode, while libvips loaders accept abstract
  sources and sequential access.
- Next: define a seekable/sequential image source contract and decoder lifecycle without making
  every codec pretend it can seek or resume.
- Done when: a caller can probe and decode from file, memory, or a bounded sequential source;
  incremental-capable codecs report incomplete input without losing state; codecs that require
  random access state that requirement explicitly.
- Related: std.pixel.image.039, std.pixel.019

### std.pixel.image.008 — Radial gradients lose their focus and elliptical space

- Evidence: the parser reads `fx`, `fy`, and `fr`, but resolves radial paints with equal
  `gradientStart` and `gradientEnd`. The radial sampler uses only `gradientStart` and scalar radii. Object-bounding-box gradients over non-square bounds are consequently sampled as circles.
- Next: define distinct focus/center semantics for the existing gradient endpoints and add a
  gradient-space transform, then implement the two-point
  conical equation in both samplers.
- Done when: focal and focal-radius fixtures match browser rendering, a wide
  object-bounding-box radial is elliptical, and CPU/OpenGL parity covers inside, edge, and
  out-of-circle focal points.
- Related: std.pixel.image.010, std.pixel.001

### std.pixel.image.042 — GPU-compressed texture data cannot reach the GPU compressed

- Evidence: BC1 through BC5 and BC7 are decoded to RGBA8; KTX2 BasisLZ, ETC, ASTC, and BC6H
  are unsupported; `IRenderer.addImage` accepts decoded `Image` or a planar `YuvPlanarView` (4:2:0 or 4:4:4). KTX2 is designed for
  per-level streaming and Basis Universal transcoding to a GPU-native block format.
- Evidence: `ImageReader.readCompressedTexture` exposes owned BC1 through BC5 and BC7 blocks from
  indexed DDS and KTX2 subresources. KTX2 Zstandard and ZLIB levels are bounded by
  `maxDecodedBytes`; selected array layers remain valid after reader close and match the ordinary
  pixel path.
- Evidence: `CompressedTextureSource.upload` offers a CPU decode fallback, while OpenGL uploads
  linear straight-alpha BC1/BC2/BC3 (DXT1/DXT3/DXT5) blocks with S3TC, BC4/BC5 with RGTC, and BC7
  with BPTC when the backend supports them. BC4 swizzles red to grayscale. Unsupported color,
  alpha, orientation, or backend combinations use decoded pixels.
- Next: add a mip-chain source/upload path, then choose a Basis Universal transcoder from the target
  matrix.
- Done when: a KTX2 Basis or supported native-block fixture uploads without an RGBA expansion,
  chooses a supported target deterministically, preserves mip levels, and has an explicit CPU
  fallback.
- Related: std.pixel.004, platform.portability.066

### std.pixel.image.036 — Decoding has no cumulative resource budget

- Evidence: `DecodeOptions` now bounds encoded bytes, frame count, pixels per image/canvas, and
  bytes per pixel buffer. `image.imagereader.swg` protects these limits, including cyclic TIFF
  indexes and oversized DDS arrays. Those ceilings do not account for the aggregate live storage
  of encoded bytes, indexes, metadata, animation canvases, saved disposal frames, and decoder
  scratch buffers; no shared budget follows that storage through a decode.
- Next: define a cumulative allocation budget carried by the reader and its decoder, retaining the
  existing per-image limits and accounting for temporary as well as retained storage.
- Done when: every built-in decoder reserves against that budget before allocating, releases
  its charge with the storage, and adversarial multi-image and metadata fixtures prove that several
  individually legal buffers cannot exceed the caller's total limit.

### std.pixel.image.039 — Extend native region and scale decoding

- Evidence: `ImageReader` can report native region support and request a crop with optional point
  subsampling. Uncompressed BMP/DIB and upright TIFF strips without a predictor read the relevant
  row spans or samples directly. Scope uses this path for large stills and thumbnails.
- Evidence: Release measurements on the 5,184 × 3,456 BMP and TIFF samples under Windows put a
  1,037 × 692 overview at about 8 ms and a 512 × 512 region below 1 ms (seven-run medians with a
  warm source for the overview and region). Full decode takes about 37 ms for BMP and 49 ms for TIFF.
- Evidence: lowering the TIFF strip-parallel threshold to 256 KiB cuts four-worker LZW/Predictor=2
  multi-strip decode wall time by 51–61% on 288–818 KiB inputs in 15 paired runs, with exact
  output pixels. The 818 KiB sample takes 0.885 ms in Swag versus 3.171 ms for direct LibTIFF
  `TIFFReadEncodedStrip` calls; the latter excludes image allocation and conversion. An 818 KiB
  single-strip control is unchanged; a 196 KiB multi-strip control and the 288 KiB sample at one
  worker are also within 1.5% of baseline. A FileSamples-derived 320 × 300, four-strip LZW fixture
  exercises the public `Image.load` route and matches an independent ImageMagick/LibTIFF raster
  exactly. On a generated 320 × 300 RGBA8 LZW image with Predictor=2 and four strips, 21 paired
  runs reduce median wall time from 0.645 to 0.316 ms, with identical CRC-64 in every run.
- Evidence: an external manuscript gallery embeds JPEG photographs in roughly 1 MiB SVGs.
  Preparing two such drawings takes roughly 1–2 seconds each in devmode even for a 280-pixel
  thumbnail; `Svg.Parser.loadImage` always decodes the photograph at its full resolution.
- Evidence: `Jpg.decodePreview` exposes a filtered whole-image JPEG preview at quarter or eighth
  linear scale and reports unsupported scan layouts through `fail`. `ImageReader.readPreview`
  requests a no-upscale maximum side, reports native reduction or full-decode fallback, and preserves
  `readRegion`'s centre-point sampling contract. JPEG provides native previews for supported
  sequential scan layouts; other codecs and unsupported JPEG layouts use the full-decode resize path.
- Evidence: still lossy VP8 WebP now emits native quarter or eighth previews while decoding its
  YUV rows; animation and VP8L continue through the full-decode fallback.
- Evidence: VP8L reconstructs LZ77-dependent pixels and reverses predictor/color-indexing transforms
  only after decoding the full raster, so sampling its output would not reduce decode work or peak
  memory. Keep it reported as `FullDecodeFallback` unless the decoder gains an incremental transform path.
- Evidence: static PNG now samples noninterlaced 8-bit, non-palette images without `tRNS` into a
  reduced output while retaining only one reconstructed row. It still inflates the complete zlib
  scanline stream; APNG, Adam7, palette, `tRNS`, and other sample depths use the normal fallback.
- Evidence: uncompressed BMP and eligible TIFF pages use native region decoders for quarter-scale
  `ImageReader` previews. TIFF decoding currently returns no metadata, so previews preserve the
  existing empty metadata result; adding TIFF metadata extraction remains a separate contract.
- Evidence: `Svg.ParseOptions.rasterPreviewMaxSide` opts SVG raster placements into
  `ImageReader.readPreview`; zero keeps full-resolution loading. Larger later rasterization scales
  the bounded preview up, and unsupported codecs still decode fully before resizing.
- Next: add native preview capabilities for other codecs, define TIFF metadata extraction and
  ownership before preserving those records in previews, profile the embedded JPEG decode
  separately from SVG parsing, then evaluate independently compressed TIFF storage and tiled OpenEXR.
- Done when: a caller can request a bounded thumbnail or region, determine whether the codec
  honored it natively, and receive the same pixels as the defined full-decode fallback within the
  stated resampling tolerance.
- Related: std.pixel.image.038, std.pixel.019

### std.pixel.image.057 — SVG CPU rasterization is far slower than resvg

- Evidence: a Release benchmark measured `Svg.Drawing.parse` and `Svg.Drawing.rasterize(..., 1)`
  separately on the four Filesamples SVGs. It used the same output dimensions as Scope's pixel
  image path, capped at 2048 px on the longest side, and compared against [resvg 0.50.0](https://github.com/linebender/resvg/releases/tag/v0.50.0)
  with `--perf`. Both engines ran on the CPU; seven repetitions were summarized by their medians.
  File reading, PNG saving, GUI startup, and presentation were excluded. The totals below are
  medians of each run's parse-plus-raster time, so they need not equal the sum of the two phase
  medians.

  | SVG source | Output px | SwagScope parse / raster / total ms | resvg parse / render / total ms | Total ratio |
  | --- | ---: | ---: | ---: | ---: |
  | `sample_640×426.svg` (119,951 B) | 640 × 426 | 10.106 / 128.033 / 138.530 | 1.970 / 5.530 / 7.540 | 18.4× |
  | `sample_1280×853.svg` (453,031 B) | 1280 × 853 | 35.700 / 2104.275 / 2146.360 | 7.580 / 21.340 / 28.620 | 75.0× |
  | `sample_1920×1280.svg` (1,067,956 B) | 1920 × 1280 | 21.591 / 502.368 / 526.270 | 19.180 / 47.450 / 66.890 | 7.9× |
  | `sample_5184×3456.svg` (7,905,340 B) | 2048 × 1365 | 182.785 / 4431.484 / 4619.600 | 150.440 / 254.660 / 406.530 | 11.4× |

  The largest phase gaps are rasterization: 23×, 99×, 11×, and 17× respectively. Source byte
  size alone does not predict the cost; the 453 KiB sample takes about 2.1 s to rasterize, while
  the 1.07 MiB sample takes about 0.50 s. The four inputs contain no `<text>`, `<image>`, or
  `<filter>` elements, so these timings isolate geometric SVG work and do not cover those paths.
  This is a direct Pixel API benchmark of the parse and CPU raster operations used by Scope when
  pixels are needed, not a measurement of GUI open time; Scope's normal vector view is not
  rasterized to a full-size bitmap. The source files are in the sibling
  `filesamples/samples/image/svg` corpus. SHA-256 fingerprints, in table order:
  `6c080cb0dcdb660db9e2865e0d3349f3263183e58c9345cc6122a4130ea3c8a5`,
  `00d622cf6ab0ef73e48d203d90adeab659776b6d3b1958dc71042a836694fa6a`,
  `d6012d46eab66404f9c2c450942dc8874ba6fe057774a38ba19b9fa570062a2d`,
  `bf29681a8b952f06b8d5a61a4ac5a18e0194e9f6a207e57ab6ab9b32f4e64801`.
  Benchmark host: Windows 11 x64, Intel Core Ultra 9 185H. The comparison measures this corpus
  and these output sizes only; it does not establish whole-format correctness or universal speed.
- Evidence: Linux Release one-worker medians for the four originals are 14.36×, 6.39×, 3.95× and 5.93×
  resvg. The largest remaining absolute gap is the 7.9 MiB sample. Its raster profile spans
  triangle drawing, contour intersection tests, transforms and scan edge construction.
- Evidence: comparison with resvg attributes most of the remaining gap to the ordinary fill path. Routing eligible black fills
  through the existing scan converter closes 68–98% of the time gap on these inputs and
  changes alpha coverage. The two largest paths in the 7.9 MiB file already scan-convert.
- Evidence: direct CPU composition brings the largest original down to 359 ms against 269 ms for resvg on the Linux host. The
  other originals take 1.00× to 1.39× as long as resvg. Scope also uses the path for eligible
  thumbnails at its existing sample count.
- Evidence: an active-edge prototype improved the generated dense fill and slowed the largest original. Contour culling and
  short-line sorting improved the original corpus with matching raster checksums.
- Evidence: phase measurements put most of the largest original's first raster in flattening and crossing collection.
  Parallel row resolution complements the reduction in work per contour. At four workers,
  Swag is faster on three originals and takes 263 ms against resvg's 255 ms on the largest.
- Evidence: parallel contour preparation cuts the largest four-worker thumbnail by 18% with identical pixels. Swag leads resvg
  on all four original bitmaps with four workers on Linux. At one worker, the mid-size
  and largest files still spend more time rasterizing than resvg.
- Evidence: medium scan line sorting cuts the 1920 × 1280 single-worker raster phase by 11%. Full-width scan strips save work
  on the largest bitmap but change coverage within the second horizontal tile.
- Evidence: shared contour traversal retains tile-local rounding but adds enough work to slow the four-worker bitmap.
- Evidence: cached scan sample positions cut the largest four-worker raster phase from 134 to 124 ms with matching pixels. A
  prototype storing four crossings in the sample record reduced the one-worker
  raster time on the largest bitmap.
- Evidence: sparse and dense scan comparisons show a gain from inline buffers on sparse rows and slower parallel scans on the largest
  original. A shared crossing store also slowed its one-worker bitmap. The short integer path
  cut the largest original's parse time in repeated one-worker runs.
- Evidence: matched stroke widths
  isolate the gap for hairlines. The CPU readback change
  removes intermediate matte copies and preserves the tested tile bytes.
- Evidence: direct scan conversion on color mattes
  cuts the 16,000-path color fixture from 1088 to 396 ms with identical pixels.
  resvg takes 570 ms. Clipped curves drop from 66 to 18 ms against 17 ms for
  resvg. Thin and dashed strokes still spend time generating and scanning their
  outline fragments.
- Evidence: deferred stroke metrics
  reduce first raster time for undashed strokes without changing the tested pixels.
- Evidence: shared projection across scan bands
  cuts the two-color compound fill from 806 to 96 ms at one worker with matching pixels.
  resvg takes 50 ms on the same input.
- Evidence: shared CPU matte sampling for bitmaps
  brings a public embedded 16-bit PNG from 619 to 24 ms at 1200 px.
  resvg takes 70 ms. The maximum premultiplied RGBA difference is two levels
  and the existing color-and-clip case keeps its CRC-64.
- Evidence: shared supersampled mattes
  reduce duplicate raster work in the colored stroke and clip fixtures at two samples per axis.
- Evidence: parallel scan bands
  cut the colored compound fill from 104 to 45 ms at four workers with matching
  pixels. resvg takes 55 ms with the same CPU affinity.
- Evidence: horizontal contour rejection
  reduces the colored compound fill from 99 to 64 ms at one worker and from 48 to
  39 ms at four workers with matching pixels.
- Evidence: contour lookup by scan band
  reduces the short-contour compound fill from 62 to 54 ms at one worker and from
  44 to 37 ms at four workers. The tall-contour fallback retains its pixels.
- Evidence: stencil-bounded scan fills
  reduce the three narrow-mask fixtures from 104–136 ms to 4–13 ms at one worker
  with unchanged pixels. resvg takes 1–10 ms on the same fixtures.
- Evidence: skipping clipped crossings
  reduces the same three masks by 1–2 ms on one logical CPU with exact coverage.
- Evidence: inline affine mapping in the parser
  reduces largest-original parse time from 66 to 59 ms on one logical CPU.
- Evidence: direct axis-aligned projection during scan-contour collection reduces the
  5184×3456 SVG's 1280×853 cache raster from 117.47 to 100.79 ms at four workers
  and from 195.07 to 173.31 ms at one worker, with all 132 before/after raster
  checksums identical. On Scope's 1280×813 viewport, seven-pair cold-open medians
  fall from 442.7 to 416.6 ms at one worker and from 374.6 to 332.2 ms at four.
  The four-window captures are pixel-identical. Warm-cache results are mixed:
  essentially flat at one worker and noisier/slower at four. The matched resvg
  ratios are 1.50× and 1.22× for the candidate, including Scope's extra UI work.
- Evidence: deferred X projection for axis-aligned nonuniform contours cuts the 5184×3456 SVG's
  1280×853 cache raster by 14.23% at one worker (177.439 to 150.315 ms) and 25.87% at
  four workers (98.438 to 74.342 ms), across 22 paired measurements; all 132 raster CRCs
  match. The first implementation differed by one alpha level after FMA contraction; the
  retained version preserves the projection rounding and adds regression cases for sample-row
  boundaries, clipped rows, nonfinite vertices and exact projected crossings. Pixel scan/SVG
  tests pass 25/25 in Release and DevMode.
- Evidence: on the current CPU path, Scope opens the same SVG in 405.8 ms cold
  at one worker and 302.7 ms at four, against 273.3 and 279.8 ms for resvg 0.50.0
  on the same viewport and CPU affinity. Seven paired runs give cold ratios of
  1.48× and 1.10×. Warm Scope opens in 197.8 and 161.0 ms; repaints take 66.7
  and 27.0 ms. Four captured RGBA images match exactly, with mean luminance error
  0.8033/255 against resvg. Scope timing includes classification, load and first paint.
- Evidence: a standalone 32×24 fixture combines translated `viewBox`, anisotropic scaling, both
  winding rules, off-canvas contours and a tangent on a tile boundary. Tiled Swag matches its
  preprojected equivalent byte for byte (CRC64 `4167578383279702343`); 31 SVG/scan tests pass
  in Release and DevMode. resvg also renders both authored and preprojected inputs identically;
  mean alpha difference vs Swag is 0.268/255 across the fixture.
- Evidence: SVG size parsing rejects a literal width of `1e39` and a required `viewBox` dimension
  of `1e400`; both `Svg.parseImageSize` and `Svg.Drawing.parse` report the existing system error.
- Evidence: on `b52ecfca40`, Scope opens the same 1280×813 view in 380.531 ms cold at one
  worker and 281.659 ms at four, against 306.57 and 275.20 ms for resvg 0.50.0. Seven paired
  runs give cold ratios of 1.252 and 0.984; at four workers the two renderers are effectively
  at parity. Cache raster phases take 146.519 and 84.586 ms, down 17.9% and 22.9% from the
  preceding head. Four Scope captures are pixel-identical to the prior renderer path; CRC64
  is `11048181049020156867`, and mean luminance error vs resvg remains 0.8033/255.
- Evidence: on `39773bdeb8`, seven fresh cold E2E pairs give Scope 397.317/288.017 ms at
  one/four workers and resvg 277.34/281.46 ms on the same viewport and CPU affinity. The
  paired ratios are 1.417× and 1.023×. Scope cache PNG writing shows no measurable change
  after the filter scorer: 21.725/20.142 ms versus 21.386/20.437 ms at one/four workers,
  within run variation. Four captures keep the same pixel SHA, CRC64 and MAE as before.
- Evidence: at source `64895237d5`, five Scope/resvg E2E pairs for the 7.9 MiB SVG show
  that disabling PNG row filtering for the display cache lowers Scope cold medians from
  425.6 to 386.5 ms at one worker and 379.5 to 320.1 ms at four; cache size falls from
  479,614 to 440,581 bytes. Scope capture CRC64 remains `9958913099586742104` and MAE
  versus resvg is 0.8515/255. The earlier compiler build was used for this timing campaign;
  the cache regression passes 9/9 with the current compiler. The resvg medians vary between
  campaigns, so the four-worker relative ratio does not show a reliable gain.
- Evidence: direct bounds updates on flattened points
  reduce the largest-original raster time from 174 to 157 ms on one logical CPU
  and from 124 to 116 ms on four, with unchanged pixels.
- Evidence: parallel batches of color fills
  reduce the 16,000-shape fixture from 233 to 120 ms and the stroke fixture from
  64 to 44 ms at four workers with unchanged pixels.
- Evidence: short stroke runs
  reduce the 0.5 px case from 15.69 to 11.84 ms and the 4 px case from
  19.36 to 15.16 ms at four workers with unchanged pixels.
- Evidence: parallel single-ink bitmap rendering
  reduces the largest original from 203 to 152 ms at four workers with the same
  pixels. Its four-worker thumbnail drops from 148 to 126 ms.
- Evidence: cubic allocations and control bounds
  reduce parsing the largest original from 61 to 48 ms at four workers with
  unchanged raster CRC-64s.
- Evidence: packed gradient spans
  reduce 420 overlapping gradient paths from 188 to 115 ms on one logical CPU.
  resvg takes 30 ms. Scalar paint quantization and CRC-64s remain identical.
- Evidence: parallel medium gradient ranges
  reduce the same fixture from 112 to 77 ms at four workers. The bitmap
  and public controls retain their CRC-64s.
- Evidence: matched CPU budgets
  put all four Scope bitmaps ahead of resvg at one, two, and four logical CPUs.
  The largest full-size raster is slower at one CPU and faster at two and four.
- Evidence: packed monochrome compositing
  reduces the 5184-pixel native bitmap from 391 to 382 ms at one CPU and
  from 180 to 172 ms at four, with identical pixels.
- Evidence: binary stop lookup for long CPU gradients preserves hard transitions and
  the authored order of unsorted brush stops. In eleven interleaved Release runs,
  the 96-stop fixture drops from 167.0 to 140.4 ms on one logical CPU, 119.6 to
  108.3 ms on two, and 103.0 to 96.2 ms on four. resvg 0.50.0 takes 54.5,
  56.2 and 57.6 ms on the same CPU budgets. The hard-stop fixture drops
  from 94.4 to 84.6 ms on four. The compared Swag raster checksums match.
- Evidence: packed gradient tint and coverage reduce the 420-path fixture from
  121.0 to 110.7 ms on one logical CPU, 101.9 to 92.1 ms on two, and 78.0 to
  73.2 ms on four, with identical pixels. The 96-stop fixture drops from
  96.8 to 84.0 ms at four, against 53.7 ms for resvg 0.50.0.
- Evidence: packed linear and radial gradient coordinates reduce the 420-path
  fixture from 102.8 to 76.9 ms on one logical CPU, 84.4 to 70.4 ms on two,
  and 72.4 to 60.9 ms on four. resvg 0.50.0 takes 29.8, 32.0, and 31.6 ms.
  The 132 comparisons across one and four Swag workers have identical pixels.
- The embedded image fixture exercises default centered `meet`, explicit alignment,
  transformed `slice`, and `none`. The mean premultiplied RGBA error against
  resvg 0.50.0 drops from 36.21 to 0.09 levels per channel and the alpha masks
  agree. Six public `meet` and `slice` fixtures also agree within 0.6 levels per
  channel on average.
- Direct SVG path output reduces four 15,360-contour encoding cases from
  52.8 to 3.6 ms for integer paths, 73.4 to 15.1 ms for cubics, 282.3 to
  107.7 ms for flattened paths, and 77.2 to 25.8 ms for separate shapes.
  The eleven interleaved Release runs exclude disk I/O. The four SVG outputs
  and their resvg renders match their respective baselines. The flattened
  baseline includes the correction that writes the coordinate after `M` or `L`.
  Regression tests cover locale, large coordinates, and flattened curves.
- Color tracing gathers opacity during the first image pass and traces each
  color inside its coverage bounds. The 24-color sparse fixture drops from
  68.3 to 1.7 ms, the repeated-color fixture from 20.5 to 12.8 ms, and the
  monochrome fixture from 3.37 to 2.81 ms. All 135 SVG output comparisons
  and the six resvg render comparisons are byte-identical.
- Consecutive gradient draws share row jobs and keep painting order within
  each row. Four-worker medians drop from 60.9 to 35.5 ms for 420 paths,
  from 71.2 to 42.7 ms for 96 stops, and from 62.0 to 38.3 ms for hard
  stops. resvg takes 29.7, 56.7, and 44.4 ms on the same affinities. The
  132 before/after raster comparisons match, including one-worker output.
- Repeated embedded images bypass the URI hash on an exact consecutive hit.
  On 16 placements of the same 1.1 MiB PNG data URI, parse time drops from
  8.28 to 5.00 ms at one worker and from 7.84 to 5.04 ms at four. An alternating
  long-URI control retains its parse time. Eight raster comparisons match,
  and a regression distinguishes equal-length URIs with identical tails.
- The SVG reader accepts XML whitespace before attribute equals signs and
  resolves named and numeric character references in text and spans. The
  whitespace fixture agrees with resvg pixel for pixel. Each renderer gives
  identical output for the two equivalent spellings of the text fixture.
- Evidence: a Windows Release probe compared one coalesced viewport render with four
  independent quadrants, each with a private drawing, using the same four-worker pool.
  On the 5184 × 3456 original rendered at 2048 × 1365, the three-pass medians were
  135 ms coalesced, 207 ms for sequential quadrants and 84 ms for concurrent quadrants.
  Adding the drawing copies brought the concurrent median to 170 ms. The quadrants
  changed 438 pixels compared with the coalesced image. The 1280 × 853 original
  changed 62 pixels. Share prepared geometry and keep sample coordinates fixed before
  replacing the current viewport coalescing with independent jobs.
- Next: reduce the remaining gradient, stroke, clip, and single-CPU full-size
  raster costs. Rerun the original Windows comparison at one worker and at
  the runtime default.
- Done when: the original corpus meets agreed parse and raster budgets against resvg and the
  renderer's verified output behavior is preserved.
- Related: std.pixel.image.039, app.scope.image.010

### std.pixel.image.026 — Expand native AVIF beyond monochrome still writing

- Evidence: the public AVIF writer and reader are provided by `std.video`; Pixel registers the
  still-image reader with its raster formats. The Swag writer reuses the ISO BMFF item builder
  and emits an AV1 Main monochrome
  key image for 1 to 1024 pixels per dimension. Untagged Gray8 blocks with up to eight shades are
  exact. Blocks with more shades use a local palette. Libdav1d, libaom and Pillow/libavif reproduce
  the expected pixels in all 23 cases. The three photos measure 37.03, 39.41 and 42.14 dB PSNR.
  The corresponding reader accepts the constrained palette key frame, including blocks with
  all-zero 4×4 transform coefficients. Twenty-three Swag files and four independent libaom
  files reproduce the expected raster. Scope registers the reader with its raster formats.
  Compile-time palette ranks and a buffered arithmetic reader reduce CPU time by 66.7–82.2%.
  The same 64×64 libaom file reads in 84 versus 87 µs with libavif and dav1d. The 1024-square
  Swag stream takes 32.79 versus 34.88 ms, while two photos take 3.30 versus 3.04 ms and
  6.21 versus 5.71 ms. At exact Gray8 output, writing the 1024-square palette takes 37.28
  versus 265.63 ms in libavif with libaom speed 10. Libavif's synthetic files are 12–23%
  smaller than Swag's. On the photo with identical quantized pixels Swag writes 74,553
  bytes in 8.75 ms, versus 99,045 bytes in 54.94 ms.
  Vector palette decisions take the same 1024-square stream to 20.92–21.58 ms CPU
  versus 32.61–32.74 ms with libavif and dav1d on two affinities. A paired photo
  comparison takes 5.42 versus 5.76 ms. The writer's sparse histograms and vector
  index selection preserve all 23 tested files and reduce the 1024-square encode
  from 40.39 to 33.64 ms, versus 282.94 ms in general AV1 lossless mode.
  The 511 × 369 photo takes 6.72 versus 53.24 ms on equally quantized pixels.
  Native RGB8 uses AV1 High 4:4:4 identity color and a local palette. Swag, libaom
  and dav1d reproduce the same quantized raster on 14 cases. Eight independently
  muxed libaom files verify the reader. Twenty-three Gray8 packets remain identical.
  On three RGB photos at matched PSNR, Swag takes 1.17, 8.96 and 16.37 ms CPU versus
  2.39, 8.94 and 18.37 ms with libaom. Their file sizes are 11.7, 82.8 and 164.5 kB
  versus 9.3, 25.3 and 48.2 kB. For the 64 × 64 screen case, exact output takes
  0.174 versus 4.585 ms with libaom's palette setting and 4572 versus 4619 bytes.
  Swag reads the same RGB screen stream in 0.175 versus 0.224 ms with
  libavif and dav1d. Adaptation of the palette entropy models reduces the two
  large photo payloads by 6.65% and 8.24% on identical pixels. At 35.33 and
  39.00 dB, optional compact mode writes 59,261 and 120,979 bytes versus
  25,300 and 48,200 in libaom. Its encodes take 11.76 and 23.91 ms CPU,
  versus 9.62 and 18.25 ms in libaom. The default takes 8.42 and 17.56 ms.
  The single-tile writer reaches 4096 pixels per side and 8,912,896 pixels.
  UHD RGB8 and the exact Gray8 area limit round-trip through the public writer
  and decoder, dav1d, and libaom without changing the source samples.
  Gray10 and Gray12 read independent libaom palette files and reproduce
  dav1d's normalized samples. Gray16 input writes 10-bit monochrome. The
  exact 1024 × 768 Gray10 case takes 16.68 ms CPU and 99,597 bytes against
  137.23 ms and 186,063 bytes with libaom speed 10. Normalizing output with
  table entries reduces Gray10 decode from 18.58 to 17.46 ms versus 16.49 ms
  with dav1d on the same packet in a separate series. The compact photo
  refit reaches 56,264 and 115,720 bytes at 35.332 and 38.999 dB. The matched
  libaom controls still yield smaller files.
- Next: expand AV1 still decoding and encoding to other predictors, nonzero transforms, color
  sampling, 10- and 12-bit samples, alpha, metadata, HDR and WCG color, layers, and sequences.
- Done when: 8/10/12-bit still fixtures with and without alpha decode and round-trip within
  codec tolerance, malformed containers obey shared limits, and unsupported sequence/HDR features
  are reported rather than silently flattened.
- Related: std.pixel.001, std.pixel.003, std.pixel.image.036

### std.pixel.image.027 — Expand and accelerate native JPEG XL

- Evidence: the Swag modular reader and lossless writer handle unsigned grayscale and RGB with
  optional alpha. Independent libjxl 0.11.1 cases verify ten sample/layout combinations,
  including 10-, 12-, and 16-bit samples and shared palettes across groups. The FileSamples PNG
  derivative matches exactly when decoded from libjxl lossless efforts 1–5 and 7.
  The 640 × 426 photo takes 8.26 ms CPU to encode in the initial serial Swag prototype versus
  1.52 ms in libjxl effort 1, with 419,607 versus 428,451 bytes. Decoding the same libjxl packet
  takes 15.41 versus 13.38 ms. Group scheduling and simpler residual emission reduce the Swag
  wall time and preserve packet bytes. Indexing repeated colors reduces the 267 × 261
  alpha case from 141,729 to 21,989 bytes, against 30,999 in libjxl. It encodes in
  0.63 ms versus 0.87 ms and both read the same packet exactly. The 257-color case
  takes 95,857 versus 126,164 bytes and 3.14 versus 1.30 ms. The writer now also
  preserves EXIF and explicit transfer gamma. Using the modular stream ID
  for group-specific prediction contexts also reproduces the libjxl effort-9
  FileSamples packet exactly. All eight independent orientation cases match
  FFmpeg's pixel output, including the 12-bit alpha fixture. Three independent
  high-effort RGB inputs with an explicit palette and a subsequent reversible
  color transform reproduce all source samples. Embedded ICC is read and written in
  Swag. Three procedural 37 × 23 cases with RGB ICC v2 and v4 profiles round-trip
  with exact pixels and original profile bytes in both Swag and libjxl 0.11.1.
  A sparse codebook reduces encoding from 0.22 to 0.09 ms CPU, versus 2.80–2.84 ms
  for libjxl effort 1 on those inputs. The same source packets decode in 0.11–0.12
  versus 0.13–0.15 ms. The Swag packets are 2008–2011 versus 2641–2654 bytes.
  A shared lookup combines short gradient residual tokens with their suffix bits.
  In 15 paired runs, the same libjxl effort-1 FileSamples packet reads in
  7.64 ms CPU versus 12.05 ms before and 11.67 ms with libjxl. The RGBA
  control reads in 1.42 versus 1.91 and 2.36 ms. Both produce identical pixels.
  A cached single-property gradient tree reduces the effort-2 FileSamples
  stream from 48.54 to 21.27 ms on one core, versus 12.25 ms for libjxl.
  Packed rANS slots further reduce the same effort-2 packet from 22.78 to
  17.72 ms in a separate series. The weighted-only tree takes 56.18 ms on the
  effort-3 packet versus 85.91 ms before and 39.76 ms in libjxl.
  Single-group modular squeeze decodes four procedural layouts and six libjxl
  effort profiles with the same pixels as FFmpeg. On the 181 × 113 photo,
  native decode takes 2.98 and 9.00 ms at efforts 2 and 9, versus 1.45 and 2.87 ms.
  Local prediction trees, implicit entries and predictive delta palettes read four
  additional libjxl files with exact pixels. The procedural 23 × 13 delta case
  takes 0.090 versus 0.173 ms CPU. Three 181 × 113 photo derivatives take
  2.94–3.20 ms CPU versus 2.28–2.36 ms with libjxl.
- Next: profile the remaining modular output cost, add further color and prediction modes,
  and implement VarDCT, animation, and JPEG reconstruction in Swag.
- Done when: lossy and lossless still fixtures across supported precision and alpha decode and
  encode, color metadata reaches std.pixel.001, and unsupported animation/layer features fail
  explicitly.
- Related: std.pixel.001, std.pixel.image.036

### std.pixel.image.041 — Texture subresources cannot expose their encoded block payload

- Evidence: `ImageReader` now indexes DDS/KTX2 mip levels, array layers, cubemap faces, and volume
  slices; array, cube, volume, and zlib-KTX2 fixtures cover independent reads. Its public read still
  returns decoded pixels. The original compressed block format and payload cannot be obtained for
  one indexed subresource without reparsing the container outside the reader.
### std.pixel.image.047 — Extend lossy WebP encoding and measure compression tradeoffs

- Evidence: the opaque RGB8 VP8 path exposes a quality setting and keeps VP8L
  as the default. Both Swag and libwebp decode its test images. On the 4275 × 2451
  FileSamples photo at 37.66 versus 37.64 dB RGB PSNR, Swag spends 140.22 ms CPU
  versus 156.63 ms for libwebp 1.6 method 0 and writes 804,094 versus 757,430 bytes.
  Lossy output with exact alpha is available for packed RGB, BGR and gray.
  At 36.27 and 36.26 dB RGB PSNR on a grayscale alpha case, Swag spends
  36% of libwebp's CPU time and writes 49,344 versus 50,488 bytes. An alpha
  photo at 31.00 versus 30.97 dB uses 45% of the CPU and 107,706 versus
  98,596 bytes. The procedural UI fixture is 107,502 versus 50,192 bytes at
  28.83 dB and takes 60% of libwebp's CPU time.
  SIMD alpha extraction and the gray-only transform save 8.19% CPU on
  the full GrayAlpha8 photo, 5.40% in Gray8, and 3.04% in RGBA8 across
  31 paired runs with identical encoded bytes.
  For a 64-color VP8L input, specializing palette collection and packed rows brings
  Linux Release encoding from 5.23 to 3.74 ms with an identical 4,832-byte bitstream.
  Libwebp 1.6 preset 0 takes 22.72 ms and writes 4,282 bytes with the same pixels.
  An alpha Huffman table selected from sampled predicted residuals reduces the alpha
  photo from 2,802,412 to 2,669,036 bytes with the same decoded pixels. One-core medians
  are 11.16 to 10.62 ms. Libwebp 1.6 preset 0 takes 83.84 ms and writes 2,318,262 bytes.
  The alpha UI sample falls from 173,200 to 165,304 bytes with stable encode time.
  Choosing horizontal prediction for the 640 × 426 FileSamples photograph reduces the VP8L
  output from 458,084 to 430,276 bytes. Paired one-core encode time falls by 7.8% and decode
  time falls from 4.95 to 4.66 ms, with identical pixels. Libwebp 1.6 preset 0 writes 392,988
  bytes in about 10 ms in the same benchmark harness. Native Gray8 and
  GrayAlpha8 inputs avoid caller expansion to RGB or RGBA. A large Gray8
  photo drops from 61.32 to 48.29 ms and from 5,424,318 to 3,252,404 bytes,
  with exact pixels. Libwebp takes 402.39 ms and writes 3,992,824 bytes.
  A large GrayAlpha8 photo writes 32.7% fewer bytes at comparable encode time.
  Fusing grayscale preparation with prediction lowers the large Gray8 encode
  from 49.74 to 39.89 ms wall time, and the large GrayAlpha8 from 39.46 to
  34.46 ms process CPU. The output bytes match before and after the fusion.
  Batching the 18 zero-probability VP8 macroblock control decisions preserves
  every packet byte. Across 21 paired runs, median Gray8 UI encode time falls
  5.1–5.4% and GrayAlpha8 UI falls 3.2–4.1%; Gray8/GrayAlpha8 photo medians
  fall 1.5–2.3% at one and four workers. RGB photo and noisy Gray/GrayAlpha
  controls show no clear timing signal. All seven streams match byte for byte
  across variants and worker counts, and the first partition is checked at four
  macroblock counts and qualities 0, 80 and 100.
  A shorter writer path for grayscale runs saves another 7.7% CPU time on
  the large Gray8 photo and 11.9% on the large GrayAlpha8 photo, with identical
  encoded bytes. A chroma profile preserving compact decoder lookup pairs
  reduces encode CPU by 11–21% and output size by 8–15% on three additional
  camera photos. Their decoded pixels match and paired load times vary from
  −1.69% to +1.00% depending on the photo. Compact Gray8 residuals save
  22–46 MiB on the 10.5–16.1 MP images. Swag encodes the 10.5 MP Gray8 photo
  in 30.16 ms versus 438.58 ms for libwebp preset 0, with 18.5% fewer bytes.
  The 16.1 MP GrayAlpha8 case goes from 50.10 to 34.20 ms wall time on
  three workers. Process CPU rises by 11.8% and peak RSS by 972 KiB.
  The still encoder preserves ICC, EXIF and XMP metadata in VP8L/VP8 output.
  Combined metadata round-trips across lossless/lossy and RGB/RGBA inputs;
  odd ICC and XMP payloads exercise RIFF padding.
  A deterministic 256 × 160 interface-style fixture measures the existing size/quality
  tradeoff: qualities 40, 70 and 95 encode to 1,610, 2,458 and 4,676 bytes with
  RGB mean absolute errors of 4.643, 2.627 and 0.883. No `cwebp`/`dwebp` CLI is installed;
  Pillow 12.3.0 with libwebp 1.6.0 provides the external comparison.
  `compactLossy` collects coefficient token frequencies, retries with image-specific
  probabilities, scores each probability update against its signaling cost, and keeps
  the candidate only when the complete RIFF file is smaller. On the same interface
  fixture it reduces size by 39–50% at qualities 40/70/95 (986/1,380/2,324 bytes),
  with identical reconstructed pixels and mean absolute errors of 4.643/2.627/0.883.
  The 8-bit safety margin over estimated signaling cost beat tested margins 0, 2 and 4
  on this fixture at all three qualities; the final full-file size check remains in place.
  A paired 50-run Release measurement at quality 70 took about 14–16 ms for the standard
  path and 29–30 ms for compact encoding. On a JPEG RGB photo and a WebP alpha photo at
  quality 75, compact output is 19.3% and 3.9% smaller with identical decoded pixels.
  For external context, Pillow 12.3.0 with libwebp 1.6.0 method 0 encodes the interface
  fixture at qualities 40/70/95 to 694/818/1,202 bytes with mean absolute errors
  1.604/1.150/0.888; Swag's compact quality-95 output is 2,324 bytes at 0.883 error.
  On a separate deterministic 800 × 600 UI fixture and a 1,200 × 704 photo, Swag's
  standard lossy output is 2.1–5.0 times the size of libwebp method 0 at matched RGB
  PSNR. Compact output cuts Swag's size by 25–38% on the UI and 8–26% on the photo
  across qualities 30–90, with identical PSNR. At matched PSNR it remains 146–212%
  larger on the UI and 33–38% larger on high-quality photos. Swag's standard path
  encodes faster at the measured points; compact costs about twice the time. Margin 8
  reduces those larger fixture files by another 0.03–0.24% compared with margin 2.
  Against Pillow/libwebp method 4 at near-identical PSNR, entropy-only compact output
  is 4.2× and 5.3× larger on the UI at Q80 and Q90. Method 6 makes those photo files
  1.5–1.8× smaller than entropy-only compact output at matched Q80/Q90 PSNR.
  The initial four-mode `adaptiveLossyPrediction` experiment tested DC, TM, VE and HE
  on each 4×4 luma block and kept its stream only when the complete VP8 output was
  smaller. On the
  800 × 600 UI, Q70/Q80/Q90 sizes fall 66.7/70.0/69.9% to 7,608/8,442/12,318 bytes;
  PSNR rises 1.38/0.27/0.17 dB. On the 1,200 × 704 photo, sizes fall 26.4/28.8/29.8%
  to 63,366/81,702/115,840 bytes and PSNR rises 0.47/0.18/0.01 dB. With
  `compactLossy`, the photo sizes are 56,686/70,260/93,208 bytes at the same adaptive
  reconstructions. At Q80, the combined UI output is 6,856 bytes versus libwebp method
  0's 7,562 bytes at matching PSNR; the photo is 70,260 versus 69,090 bytes. Pillow/
  libwebp 1.6 and Swag both decode the Q90 streams. A metadata
  round-trip also exposed uninitialized VP8X reserved bytes in the header writer;
  it now clears those three bytes and the test checks them.
  The mode search is slower: paired Release medians at Q80 were 3.00/9.02/21.06 ms
  for standard/adaptive/adaptive+compact UI encoding and 11.64/26.63/57.60 ms on the photo.
  The current opt-in search also evaluates the six directional luma modes (RD, VR, LD,
  VL, HD, HU) using the same residual-SSE ranking and complete-file size gate. Tests
  decode a forced directional stream, check adaptive plus compact pixel consistency,
  and preserve exact alpha on odd 129 × 65 RGBA and GrayAlpha inputs. The measured
  results above are from the four-mode version; the ten-mode size, distortion and CPU
  comparison shows changes relative to the four-mode candidate: UI size/PSNR changes are
  +3.1%/+0.485 dB, +12.7%/−0.069 dB and +2.0%/+0.070 dB at Q70/Q80/Q90. Photo changes
  are −3.7%/+0.063 dB, −3.5%/+0.006 dB and −4.1%/+0.001 dB. Pillow/libwebp 1.6 decodes
  all six ten-mode streams. Paired Release medians are 12.55/13.14/13.03 ms on the UI
  and 29.75/37.00/55.92 ms on the photo; at Q80, the four-mode path measured 9.02 and
  26.63 ms. The Q80 UI trades 12.7% more bytes for 0.069 dB less PSNR, while photo
  output is 3.5% smaller at nearly identical PSNR.
  At Q80, adding `compactLossy` to the ten-mode output preserves its decoded pixels and
  reduces size by 20.5% on UI (9,518 to 7,566 bytes) and 12.9% on photo (78,842 to
  68,710 bytes). Pillow/libwebp 1.6 decodes both streams. At matched PSNR, these are
  0.1% larger than libwebp on UI and 0.6% smaller on photo. The combined encoder takes
  31.80 ms and 75.62 ms Release median, about twice the ten-mode adaptive-only path.
- Next: evaluate coefficient-aware mode costs as a separate experiment, then measure
  the ten-mode tradeoffs on more alpha and odd-dimension photo fixtures.
- Done when: opaque and alpha photographic fixtures encode at bounded quality settings,
  metadata behavior is explicit, and decoded distortion/size regressions are measured.
- Related: std.pixel.001

### std.pixel.image.050 — Tiled and multi-resolution OpenEXR images are rejected

- Evidence: OpenEXR tiles provide random rectangular access and can carry mipmap or ripmap levels,
  but Pixel accepts scanline images only. This blocks native region/scale decode even when the file
  already contains the needed subdivision and resolution.
- Next: extend `ImageReader`'s index to tiled RGB(A)/Y input and the region contract from
  std.pixel.image.039, including one-level, mipmap, and ripmap indexing.
- Done when: callers can inspect levels and decode a selected tile or bounded region without
  materializing the base image, with reference fixtures for incomplete edge tiles and both level
  rounding modes.
- Related: std.pixel.image.039, std.pixel.019

### std.pixel.image.044 — Orientation and common metadata have no typed contract

- Evidence: `ImageMetadata` preserves opaque byte records and `Exif.decode` provides readable TIFF,
  photo, and GPS fields, but callers cannot ask for normalized
  EXIF orientation, pixel density, capture time, textual fields, ICC identity, or a thumbnail.
  Loading a camera image therefore does not say whether its pixel rows are already display-ready.
- Evidence: TIFF tag 34675 now appears in `Image.metadata` as the shared signature-0 `ICC` record.
  Full decode, metadata-only decode, and native reduced preview preserve its exact bytes in both
  byte orders; `decodeMetadata` and `maxRetainedBytes` still apply.
- Next: define normalized cross-format properties over the preserved opaque records, beginning with
  encoded orientation and density, and decide whether load applies orientation or only reports it.
- Done when: JPEG, PNG, WebP, and TIFF fixtures expose the same normalized property vocabulary,
  unknown metadata still round-trips where supported, and orientation is applied exactly once.
- Related: std.pixel.001, std.pixel.image.019

### std.pixel.image.010 — SVG masks are not parsed

- Evidence: clipping supplies binary geometry coverage, but SVG masks require a rendered alpha or
  luminance image. `Layer` and `DstIn` provide most of the composition path, yet no resolve turns
  mask luminance into the alpha consumed by `DstIn`.
- Evidence: `Svg.Drawing.items` is a flat paint-order list and `DrawingItem` carries a per-item clip,
  but no grouped item range. Applying a mask to a group therefore needs an explicit paint-range
  representation and off-screen group composition; attaching a clip to each child would lose
  alpha coverage and group compositing semantics.
- Evidence: the parser now retains nested group paint ranges with their first item, item count, and
  parent group. The existing flattened paint order and current rendering behavior are unchanged.
- Next: retain renderable paint-order ranges for mask definitions, parse `mask-type="alpha"` and
  a mask reference on groups, and apply `DstIn` once to each flattened group. Keep the off-screen
  target bounded to the current raster tile, add a reference-cycle guard, and define the initial
  supported mask children and coordinate unit explicitly. Add luminance resolve and
  `maskUnits`/`maskContentUnits` after alpha masks work.
- Done when: alpha and luminance masks honor their coordinate systems, black hides, white
  reveals, gradients fade continuously, unresolved references leave content unmasked, and both
  renderers agree.
- Related: std.pixel.image.008, std.pixel.018

### std.pixel.image.019 — Embedded ICC profiles have limited color management

- Evidence: `Image.convertIccToSrgb` interprets v2/v4 RGB matrix profiles with simple power
  curves and D50 grayscale profiles with a simple power curve. It accepts direct ICC metadata and
  reassembles ordered JPEG APP2 segments; conversion is opt-in and removes the consumed profile.
  The shared parser also handles rendered TIFF RAW previews. Lookup-table profiles, sampled curves,
  non-D50 gray profiles, automatic decode-time conversion, and destinations other than sRGB remain
  unsupported.
- Next: add sampled and parametric tone curves and a bounded LUT transform, then define how decoded
  ICC data attaches to the module's color-space contract without making conversion implicit.
- Done when: embedded sRGB, Display P3, grayscale, and one LUT-profile fixture convert to a
  declared destination with reference tolerances, while unsupported profiles are reported without
  discarding their bytes.
- Related: std.pixel.001, std.pixel.002, std.pixel.image.044

### std.pixel.image.048 — Tune progressive JPEG file size

- Evidence: the progressive option emits a DC scan and one AC scan per
  component. The 182 verified JPEG results match their sequential counterparts
  coefficient for coefficient and pixel for pixel in libjpeg-turbo and Pillow.
  They include Gray8 and all RGB subsampling modes. With four scans and
  matching quantization tables on FileSamples, Swag takes 1.39 ms CPU versus
  2.94 ms in libjpeg-turbo 3.2.1 and writes 143,419 versus 123,494 bytes.
  A 10 MP photo measures 44.35 versus 89.13 ms and 2,480,024 versus 2,470,917
  bytes. The paired comparisons are within 0.14 dB RGB PSNR.
  A direct path for large uniform blocks reduces progressive desktop CPU
  time from 5.69 to 1.21 ms in 4:2:0 and from 7.15 to 1.33 ms in 4:2:2.
  All 182 regression streams remain byte-identical.
  The encoder now combines AC end-of-band runs and adapts Huffman codes to each
  image. At matched RGB PSNR against libjpeg-turbo 3.2.1, the FileSamples JPG
  encodes 2.03× faster in 4:2:0 and 2.08× faster in 4:2:2, with files 0.74% and
  1.31% larger. The FileSamples JFIF and a textured 10 MP photo encode 1.82×
  and 1.84× faster, with files 0.13% and 0.11% smaller. All 182 regression
  cases reproduce the same coefficients and decoded pixels. The 10 MP case
  uses about 22 MiB more peak memory. Larger images above 262,144 coded
  blocks use streaming entropy output.
- Next: measure higher-quality progressive scan arrangements on photographs and
  graphics at matching distortion.

### std.pixel.image.051 — Animated GIF palette quality and sharing need visual validation

- Evidence: `Gif.AnimationWriter` now uses up to 256 exact colours or a weighted median-cut
  palette built from the frame's colours. Ordered dithering is optional and off by default.
  The first frame supplies a global colour table, reused by later frames whose colours are all
  present in it; other frames write local tables. Quality and output size have not been measured on a
  representative screen-recording corpus.
- Next: compare anti-aliased text and gradients against the former fixed palette on the same
  captures and measure file size on representative animations.
- Done when: a screen recording with anti-aliased text exports without visible banding at a size
  comparable to the former encoder, and still frames keep their exact palette.
---

### std.pixel.image.053 — Remaining PNG sample conversion needs a current profile

- Evidence: packed bit expansion, encoder filter/scoring kernels, decoder Up/Average/Paeth
  and Sub for 1/2/3/4/6/8-byte pixels exist (`defilterSubRow` in `decode/png/filter.swg`);
  `image.png.swg` compares Sub against scalar recurrence across strides 1 through 8.
  Gray and palette conversion have thresholded packed-word paths. Native 16-bit samples
  without transparency keys are byte-swapped eight at a time, and grayscale keys
  are compared eight at a time; RGB keys are compared two pixels at a time. Earlier rejections of other packed
  Sub and gray shuffles predate cross-module SIMD inlining and do not settle the current cost.
- Evidence: keyed Gray8, RGB8 and RGB16 conversion now reconstructs samples at the end of
  the final output buffer and expands forward in place. Eleven fixtures match every output
  byte; PNG/Adam7/JNG pass 63 tests in Release and DevMode. Peak RSS falls by 64 MiB on
  4097×2731 RGB16, 8 MiB on 2049×1367 RGB8 and 2.62 MiB on Gray8. Full RGB16 decode time
  drops 23–26% and RGB8 photo decode 16–17%; Gray8 timing remains within noise.
- Evidence: adaptive PNG encoding scores None, Sub, Up, Average and Paeth in one SIMD pass.
  In 33 paired runs, RGB photo encoding is 1.5–1.6% faster; RGBA8 gradients are 3.0–3.2%
  faster, RGBA16 gradients 1.5–2.3%, and Adam7 0.3–1.4%. UI results vary by worker count.
  All 1,712 checked encodes are byte-identical; PNG/Adam7/JNG pass 63 tests in both Release
  and DevMode. Score regression coverage spans 1–8 bytes per pixel, misaligned samples and
  scalar/vector tails.
- Evidence: noninterlaced 16-bit PNG rows are scored in native byte order, then residual bytes are
  permuted into PNG order while storing None/Sub/Up rows. Nine configurations gain 2.2% on
  complete encoding at both worker counts (12.1–14.4% on row preparation); stored rows gain
  6.6–8.9%, repeated Up rows 3.8–5.9%. All 1,116 A/B encodes are byte-identical and the
  same filter/pixel output is verified. PNG/Adam7/JNG pass 64 tests in Release and DevMode;
  the regression covers 2/4/6/8 bytes per pixel, signed byte extremes and odd widths.
- Evidence: Adam7 scatters four pixels per iteration for one-byte pixels. Across seven affected
  fixtures (1-bit grayscale, palette and Gray8), decoding is 10.0% faster at one worker and
  9.7% at four; PNG+Adam7/JNG pass 65 tests in Release and DevMode. All 1,996 checked
  decodes match byte for byte and five fixtures match independent oracles. Multibyte and
  non-Adam7 controls remain within measurement noise.
- Next: profile current decoding by filter and bit depth, then compare the remaining packed 16-bit
  sample and transparency-key paths against their scalar forms in the same process. Keep Inflate's
  share separate from image conversion so a microkernel gain has an end-to-end
  interpretation.
- Done when: remaining paths have a measured decision, odd/Adam7 tails and malformed rows
  retain bounds protection, and every retained kernel improves representative decoding.
- Related: std.core.043, std.core.044, compiler.codegen.022.

### std.pixel.image.054 — Reduce the remaining JPEG encode cost on textured photographs

- Evidence: using equality masks before the zigzag shift cuts paired CPU time
  by 10.2% on 1080p BGRA camera input at quality 95, across 21 runs with one
  worker. Wall time falls by 6.8%. Other RGB and BGRA inputs range from a 0.9%
  gain to a 1.8% CPU increase. All 640 controlled JPEG packets remain identical.
  The shared path also writes Motion JPEG in AVI and MP4.
- Evidence: the forward transform and quantization use packed lanes. Packed channel
  differences reduce the camera clip's CPU time by 1.3–7.8% in the confirmation run.
  At 45.60 dB RGB PSNR, Swag spends 1.46× libjpeg-turbo 3.2.1's process CPU time
  and emits within 1.1% of its bytes.
- Evidence: specializing the luma and chroma tables and sharing AC code emission
  reduces 1080p camera Q95 RGB CPU time by 3.1–10.1% in three paired passes.
  The 11-pair run measures 2.2% lower Q80 RGB and 4.4% lower Q80 BGRA CPU time.
  Q95 BGRA is within 0.8% in that run. The focused desktop pass measures 0.0%
  change at Q80 and 0.7% higher time at Q95. All 768 checked packets remain
  identical, including the eight DCT basis fixture frames in four packed layouts.
  At 44.56 dB RGB PSNR on the 1080p camera, Swag takes 7.85 ms CPU per picture,
  FFmpeg 9.1 takes 12.94 ms, and libjpeg-turbo 3.2.1 takes 6.64 ms at interpolated
  reference settings. Swag emits 7.1% more bytes than FFmpeg and 3.4% fewer than
  turbo. At 49.06 dB, Swag takes 9.04 ms and turbo takes 7.43 ms, with 2.6% fewer
  Swag bytes. FFmpeg reaches 45.37 dB in the setup used for the comparison.
- Evidence: opt-in 4:2:0 and 4:2:2 use a box filter over converted chroma.
  On twelve 1080p camera pictures at 42.80 dB RGB PSNR in 4:2:0, Swag takes
  6.05 ms CPU per picture, FFmpeg 9.1 takes 16.94 ms, and libjpeg-turbo 3.2.1
  takes 6.04 ms. The two references interpolate settings at that quality and
  write 70,148 and 75,355 bytes per picture versus 74,343 for Swag. Five
  one-core runs include RGB conversion and packet output. The 4:2:2 run at
  43.18 dB measured 9.07, 17.36, and 6.00 ms respectively, with 13.2% more bytes
  than FFmpeg and 1.3% fewer than turbo.
- Evidence: the 4:2:0 camera sweep on the same twelve 1080p pictures gives
  43.65 dB RGB PSNR and 165,332 bytes per picture with FFmpeg 9.1 Q1 and an
  explicit minimum quantizer of 1. Its default minimum gives the same packets
  at Q1 and Q2, at 43.32 dB and 99,978 bytes per picture. Five one-worker runs
  reproduce the prior Q2, Q3, and Q5 packets. The explicit Q1 point leaves
  gaps of 2.56 and 3.72 dB to Swag Q80 and Q95 with these conversion settings.
- Evidence: a planar input replay reproduces the inline FFmpeg 9.1 Q1/Q2
  packet hashes. With the same JPEG encoder and Swag's precomputed YCbCr
  samples, Q1 rises from 43.65 to 45.98 dB RGB PSNR on those twelve pictures.
  The remaining gap to Swag Q80 is 0.23 dB. Changing just Cb and Cr to Swag's
  samples gives 45.94 dB. Adding one, with saturation, to both FFmpeg chroma
  planes gives 45.75 dB. With accurate rounding enabled, area and bicubic
  conversion differ by 0.013 dB. These controls identify the conversion's
  chroma values as the main source of the original gap. Libjpeg-turbo 3.2.1
  with those same Swag samples and Q80 quantization tables gives 46.14 dB
  compared with Swag's 46.21 dB.
- Landed: folding the luma offset into the fixed-point rounding term removes
  one packed subtraction per eight samples. The 1080p 4:2:0 Q20 case uses 3.62%
  and 8.09% less paired CPU time in two runs. The identical-binary brackets
  vary by −0.39% and −2.41%. The 960 JPEG packets and 32 AVI and MP4 cases
  remain byte-identical. All 54 native JPEG tests pass in Release.
- Evidence: a dedicated loader for complete 4:2:2 coding units reduces CPU and wall
  time by 6.8% and 6.9% on 1080p Q80 BGRA and by 6.6% and 6.7% on a 640×360
  Q80 desktop clip in a 21-pair confirmation. The matched 650×370 partial-block and
  4:4:4 controls fall within the variation of runs of the same baseline. The 960
  regression packets remain identical, including all 4:4:4 controls and the odd-edge
  samples in all four packed layouts.
  At 46.63 dB RGB PSNR on one core, the new 4:2:2 path measures 8.55 ms CPU per
  picture versus 8.42 ms for libjpeg-turbo 3.2.1, with 7.4% fewer bytes.
- Evidence: complete interior coding units now use the same direct loaders
  in odd and even images. In 17 paired CPU runs, FileSamples and camera
  4:2:0 improve by 9–10% and 4:2:2 by 5–6%. All 360 tested packets in four
  layouts, three sampling modes and three qualities match the prior encoder.
  Pixel and both Motion JPEG container test suites pass.
- Evidence: sampling activity once on large subsampled images enables skipping
  the transform on flat coding units. A BGRA desktop image takes 1.27 ms in
  4:2:0 and 1.46 ms in 4:2:2, against 5.38 and 6.43 ms for libjpeg-turbo at the
  same PSNR. Paired CPU time falls by 77–81%. Photo and noise controls range
  from a 3.24% gain to 0.31% higher time. All 396 test packets remain identical.
- Evidence: sharing pairs in the RGB conversion saves another 3.42% CPU on
  the 10.48 MP photo in 4:2:0 and 6.44% on the smaller 4:4:4 photo. At
  50.549 dB, Swag takes 35.23 ms CPU versus 27.62 ms for libjpeg-turbo 3.2.1
  on the 10.48 MP photo. Encoded sizes differ by 0.16%.
  Direct packed transposition reduces 4:2:2 CPU by 2.74% on that photo
  and 3.48% on a 12.6 MP photo mosaic in 31 paired runs. The 4:2:0
  controls vary within 1.05%. Across 182 sequential and progressive
  cases the encoded bytes match the previous Swag encoder.
  Bounded 4:2:2 fragments preserve the sequential bytes and reduce 10.5 MP
  photo wall time from 43.33 to 23.47 ms with four workers at the same
  quantization. Libjpeg-turbo takes 34.56 ms. At 50.847 dB RGB PSNR,
  Swag takes 21.75 ms versus 36.17 ms with 3.53% more bytes.
  Parallel CPU is 11.42% higher than the single-worker Swag baseline
  in that comparison. Peak RSS adds under 0.8 MiB on the photographs
  and 8.3 MiB on the noisy quality-100 control.
  Pairing 4:2:0 chroma reduces CPU 2.00% on the 10.5 MP photo and 1.24%
  on the 12.6 MP mosaic, with identical output across 52 interleaved
  pairs. At the same PSNR these still take 36.27 and 50.28 ms versus
  28.35 and 40.81 ms in libjpeg-turbo on one core.
- Evidence: sharing rounded chroma intermediates in complete 4:2:0 units
  reduces CPU by 3.66% on the 10.5 MP photo, 3.27% on the 12.6 MP mosaic,
  and 4.86% on the 17.7 MP RGBA control. At matched RGB PSNR the first
  two take 36.68 and 51.39 ms versus 29.94 and 41.35 ms in libjpeg-turbo,
  with 0.16% and 0.21% more bytes. The paired output stays identical in
  all 182 sequential and 182 progressive cases. Reusing the 4:2:0 chroma
  terms on both output rows saves 1.21%, 2.25%, and 3.19% CPU on the photo,
  mosaic, and UI inputs with identical decoded bytes.
- Next: the packed transform and quantization accounted for 42 of 130 sampled
  CPU locations. Measure the remaining temporary storage and coefficient output
  costs on camera and desktop workloads.
- Done when: at comparable RGB PSNR and packet size, camera encode time falls in
  an interleaved A/B and uniform, saturated and odd-sized inputs retain their output.
- Related: std.core.042, compiler.codegen.022.

### std.pixel.image.055 — Remaining WebP decode stages need performance decisions

- Evidence: grouping each eight-pixel BT.601 conversion and simplifying the VP8
  interval normalization reduce one-core FileSamples lossy encode time from
  137.58 to 105.55 ms CPU. The paired reduction is 24.61%. At 37.66 dB
  versus 37.65 dB, libwebp 1.6 method 0 takes 157.71 ms and writes 757,430
  bytes versus 804,094 bytes in Swag. Eleven images across Q0, Q55, Q90,
  and Q100 and 168 layout and boundary checks preserve the Swag file bytes.
  Palette expansion fused into single-group VP8L decoding reduces the
  brushed-metal 1024-square texture from 6.53 to 3.26 ms CPU on the same
  packet. Libwebp takes 7.30 ms with fresh allocation and 6.11 ms with a
  reused output buffer. The crop improves 48.52%. Twenty texture and
  alpha outputs are pixel-exact, with the existing uniform-index shortcuts
  retained for their specialized streams. On libwebp's multi-group packet
  of the same texture, Swag takes 4.66 ms after direct palette expansion
  versus 7.96 ms before and 8.28/7.95 ms in libwebp with fresh/reused output.
  The second Swag run measures 7.76 to 4.57 ms and a 40.50% gain on the odd crop.
  On the same group-coded noise raster, the native path takes 1.08 ms after
  sharing equivalent byte codebooks, versus 2.70 ms before and 2.04 ms in libwebp
  with reusable output. SIMD writing of direct literals keeps the same packets.
  In the integrated comparison, it reduces grass-texture encoding from 7.39 to
  4.63 ms and RGBA noise from 0.63 to 0.53 ms, versus 4.50 ms for libwebp on
  noise with a 0.26% smaller file. The native grass packet holds 4.29 MB versus
  3.28 MB in libwebp. The same group-coded RGBA noise from libwebp reads in
  6.69 versus 15.16 ms before mixed-table dispatch and 10.50 ms with libwebp
  reusing its output buffer. On the native RGB grass stream, batched short
  green codes take 3.88 versus 13.49 ms, against 19.00 ms in reusable libwebp.
  Sixteen rasters match exactly. The synthetic all-long-green control is 2.65%
  slower in a paired comparison.
  The optional compact VP8L packet writes the grass raster in 3,252,002 bytes,
  down from 4,287,682, compared with 3,278,400 in libwebp preset 0. The optional
  path takes 14.15 ms versus 4.65 ms in the standard native encoder and
  52.67 ms in libwebp. Native decode takes 20.61 versus 4.17 ms on the Swag
  packets. On brick, the optional mode reduces 2,131,718 to 1,656,960 bytes
  in 11.05 ms versus 40.42 ms and 1,634,102 bytes in libwebp. Native decode
  takes 14.03 versus 17.95 ms on the Swag packets. The Olympus, small grass
  and metal controls keep their standard packets. All decoded pixels agree.
  The FileSamples VP8 stream decodes to the same RGBA in 69.26 ms CPU,
  versus 70.95 ms in libwebp with output allocation and 59.36 ms with a
  reused buffer. Residual token parsing accounts for 46% of Swag's sampled
  CPU locations on this file and 69% on the detailed photo control.
- Evidence: the lossy FileSamples path uses batched entropy input, packed normal deblocking
  and YUV conversion, and dedicated DC-only reconstruction. Lossless decoding uses batched
  Huffman input, packed copies and subtract-green, and reconstructs predictor pixels as packed
  RGBA words. Dispatching the predictor per tile and vectorizing spans further reduced VP8L
  decode time. The three original VP8L fixtures take 1.6–1.9× libwebp's time in that comparison.
  Bounded VP8 row storage, specialized coefficient reads, SIMD inverse transforms, and
  shared filter loads brought the opaque FileSamples image from 232 to 136 ms thread CPU
  against 100 ms for libwebp. The measured output CRC64 is unchanged.
  The VP8 normal filter now processes horizontal luma edges 16 pixels at a time and
  filters both chroma planes together. The decoder reuses intra-mode row state, decodes
  compressed alpha directly, and uses packed horizontal and vertical alpha unfilters.
  VP8L combines the red, blue, and alpha lookups for groups with short enough literal codes
  and reads and writes color-cache pixels as packed RGBA words.
  Loading only the neighbors used by each VP8 4x4 prediction mode lowered the FileSamples
  RGBA decode from 68.52 to 67.27 ms thread CPU in Linux Release, with identical output.
  Libwebp 1.6.0 with nearest chroma and caller-owned RGBA storage took 56.67 ms.
  A detailed VP8 photo took 64.40 ms for Swag and 56.21 ms for libwebp. The independent
  repeat also found a FileSamples gain. Lossless photo alpha remains slower at 33.84
  vs 28.47 ms, as does noisy VP8L at 3.56 vs 3.09 ms.
  Packing the residual contexts and coefficient masks lowers FileSamples from 69.31 to
  66.76 ms in a 21-pair comparison, with libwebp at 56.15 ms and unchanged RGBA output.
  An instrumented Release build attributes 33.6 ms of FileSamples and 50.4 ms of the
  detailed VP8 photo to residual parsing.
  Branching on the last code in the lower arithmetic interval keeps the branch decision
  through normalization. A 21-pair run shows 6.26 percent lower FileSamples CPU time,
  8.01 percent lower detailed-photo time, and unchanged RGBA output.
  Bounded secondary Huffman tables and direct LZ77 extra-bit reads reduce lossless
  Image.load medians from 34.47 to 33.58 ms on the alpha photo, 25.38 to 24.39 ms on
  the square photo, and 2.63 to 2.46 ms on odd-width RGBA noise. Libwebp takes 29.63,
  21.80 and 2.36 ms respectively. Fifteen decoded fixtures match libwebp and the
  previous decoder. The 2,600-group fixture adds 516 KiB of median peak RSS. The
  two large photos and RGBA noise also improve through ImageReader. The green
  secondary table can consume the primary prefix and matched suffix together.
  Five photos and alpha images improve by 3.1–4.8% with exact pixels and the
  2,600-group fixture uses the same median resident memory. Building canonical
  Huffman trees by code length lowers the 64, 1,024 and 2,600-group fixtures
  from 3.03, 49.19 and 117.53 ms to 1.73, 26.47 and 61.92 ms with exact
  output. Libwebp 1.6 takes 53.00 ms at 2,600 groups. Tracking the last coded
  residual position reduces the FileSamples lossy Image.load time by 1.62%
  across 46 paired runs, with exact pixels. Swag and libwebp take 69.62 and
  69.11 ms with newly allocated RGBA output. Libwebp takes 58.33 ms with a
  reused buffer. The alpha photo takes 20.56 ms with Swag and 27.98 or
  26.00 ms with libwebp under the respective allocation policy.
  Linux advises the kernel on full pages inside lossy default-allocator output
  allocations of at least 16 MiB. On the 10.47 MP FileSamples image this lowers
  cold RGBA thread CPU from 72.26 to 64.81 ms and minor page faults from
  10,471 to 763 in a 21-pair run. Warm CPU is 61.17 versus 60.74 ms and
  resident memory is about 46 MiB in both cases. Nine decoded fixtures match
  libwebp 1.6.0 with nearest chroma.
- Evidence: keeping VP8 range, bit reservoir and bit count in macroblock-local state
  across residual coefficient blocks lowers Release decode CPU by 1.82% on the
  4275 x 2451 FileSamples image and 2.24% on a 2048 x 1536 noisy VP8 fixture
  (45 paired runs, five decodes per run; bootstrap 95% ratio intervals 0.973–0.989
  and 0.972–0.985). Baseline and candidate RGBA outputs match byte for byte. Swag
  also matches libwebp 1.5.0 exactly when `no_fancy_upsampling=1`; the ordinary
  libwebp default uses fancy chroma upsampling and is not a matching pixel mode.
  Against the no-fancy API with caller-owned output, Swag takes 61.55 versus
  64.97 ms on FileSamples and 103.90 versus 101.61 ms on noisy VP8.
- Next: profile vertical deblocking and remaining residual-parser work on
  photographic and high-entropy inputs. Decide whether fancy chroma upsampling
  should be exposed separately from the fast, pixel-compatible mode.
- Evidence: SIMD matte readback
  brings the public SVG with an embedded 16-bit PNG from 23 to 16 ms,
  and leaves all 24 SVG rasters identical. Dense stroke coverage still dominates
  the generated stroke page.
- Done when: remaining hot stages have measured decisions and lossy and lossless output is
  preserved at the tested predictor, filter, and image boundaries.
- Related: std.core.043, compiler.codegen.022.

### std.pixel.image.056 — Remaining palette lookups need a profitable packed strategy

- Evidence: BMP/TGA 16-bit expansion, TGA row reversal and RLE spans, RGB/BGR channel shuffles,
  GIF palette expansion and fixed quantization, and PNG packed-word palette tables already have
  bulk implementations.
  Palette lookup still has no general gather/shuffle strategy that beats those direct tables.
- Evidence: a 16-entry SSSE3 PNG table shuffle lost (2.97x RGB, 1.83x RGBA) while SIMD
  wrappers were still cross-module calls; PNG's packed-u32 lookup beat the gather
  prototype. Neither result settles every palette size or target.
- Next: profile the remaining indexed layouts before selecting gather or shuffle, preserve the
  existing small-image setup thresholds, and compare against current packed-word tables.
- Done when: each remaining indexed path has a measured dispatch decision and covers palette
  size, transparency and tails without invalid reads or changes to decoded pixels.
- Related: std.core.044.

### std.pixel.image.058 — EXR and GIF need a Windows FileSamples rerun

- Evidence: the original Windows Release decode lagged ImageMagick on both fixtures, while
  the revised paths beat the local reference in the Linux follow-up.
- Next: rerun the interleaved comparison on Windows with the original EXR and GIF files and
  verify the decoded pixel checksums against the baseline.
- Done when: both revised decoders preserve the baseline pixels and meet the original Windows
  reference timings on these fixtures.

### std.pixel.image.059 — Reduce JPEG 2000 encoding time at matched fidelity

- Evidence: on a deterministic 2048 × 1536 RGB fixture, one-core in-memory Swag quality 75
  encodes in a median 1,521.5 ms (95% bootstrap interval 1,508.7–1,528.2 ms) and writes
  8,937,782 bytes. ImageMagick 7.1.1 Q16 / OpenJPEG 2.5.3 at quality 58 takes 1,621.9 ms
  (1,610.1–1,637.0 ms) and writes 9,502,236 bytes. The measured PSNRs are 52.483 dB for
  Swag and 52.380 dB for OpenJPEG; the bootstrap interval for OpenJPEG's relative time is
  5.55–7.95% slower. This is a synthetic fixture and a single matched operating point.
- Evidence: a flags-reuse encoder optimization is prepared, but the Pixel candidate rebuild
  was killed by the host memory limit, so no candidate result is available yet.
- Evidence: the native 9/7 forward transform processes four columns at a time
  and lifts contiguous rows with SIMD. In a one-core paired Release comparison,
  both FileSamples-derived photos at quality 25 encode 41–44% faster. A 16-bit
  gray fixture improves 7.3% at quality 50. The two photos at quality 75 improve
  1.2% and 3.9%. Each encoded file and decoded raster is identical to the
  previous Swag output. The lossless encoder uses the existing 5/3 transform.
  With lossy color and reversible alpha, sixteen 8- and 16-bit variants
  round-trip every alpha sample in Swag and OpenJPEG 2.5.4. The two
  decoders differ by at most one 8-bit or five 16-bit color codes.
- Next: profile high-quality Tier-1 coding against OpenJPEG at matched RGB PSNR
  and compare peak memory and output size alongside CPU and wall time.
- Done when: high-quality and lossless cases meet the current reference times
  with independently verified reconstruction and bounded memory.

### std.pixel.image.060 — Measure animated WebP encoding across frame changes

- Evidence: animated VP8 and VP8L output supports frame delays and loops.
  Encoding only changed rectangles lowers the VP8 desktop test from 10.34
  to 2.23 ms CPU and its file from 97,440 to 17,720 bytes. The paired
  libwebp 1.6 result takes 3.62 ms and 12,562 bytes at matching RGB PSNR
  within 0.03 dB. Lossless output on the same sequence takes 0.35 versus
  3.04 ms and writes 16,044 versus 18,444 bytes with identical RGBA.
- Next: compare rectangle choice and size on partially changing photos,
  transparent artwork, and long-duration captures.
- Done when: measured rectangle choices account for CPU, file size, alpha,
  and pixel distortion across the frame corpus.
