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

### std.pixel.image.042 — Upload compressed mip chains and select Basis targets

- Evidence: `readCompressedTexture` exposes one owned DDS or KTX2 subresource and OpenGL can
  upload supported BC blocks. The reader and upload contract still need a mip-chain path.
- Next: add mip-chain read and upload, then choose a Basis Universal transcoder against the target
  matrix. Cover unsupported backend, color, alpha, and orientation combinations in the fallback.
- Done when: supported native blocks or Basis data retain every supplied mip level without RGBA
  expansion, select a supported format deterministically, and have an explicit CPU fallback.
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

### std.pixel.image.039 — Extend native preview and region decoding

- Evidence: sequential JPEG, still lossy WebP, eligible TIFF/BMP, and a bounded PNG subset have
  reduced paths. PNG still inflates the whole stream; APNG, Adam7, palette, transparency keys,
  and other sample depths use fallback. VP8L needs incremental reverse transforms before a
  sampled result could save work or peak memory. TIFF currently returns no metadata.
- Next: profile embedded JPEG decode separately from SVG parsing. Evaluate independently compressed
  TIFF storage, tiled OpenEXR, and other preview paths. Define TIFF metadata ownership before
  attaching it to previews.
- Done when: new codec paths report native reduction versus fallback and preserve the defined
  region/preview pixels within the resampling tolerance with bounded allocations.
- Related: std.pixel.image.038, std.pixel.019

### std.pixel.image.057 — Reduce remaining SVG CPU rasterization cost against resvg

- Evidence: on Windows, the four FileSamples SVGs showed the largest gaps in CPU rasterization.
  They contain no text, image, or filter elements. At 2048 × 1365, independent concurrent tiles
  took 84 ms versus 135 ms coalesced, but 170 ms with drawing copies and 438 changed pixels.
  Keep sample coordinates fixed and share prepared geometry before retrying independent jobs.
- Next: rerun `Svg.Drawing.parse` and CPU `rasterize` separately against resvg 0.50.0 `--perf`
  on `filesamples/samples/image/svg`, capping the longest side at 2048. Use one worker and the
  runtime default. Profile gradients, strokes, clipping, and large full-size raster work.
- Done when: matched-output parse and raster comparisons establish the remaining budgets and
  any retained change preserves verified output and coordinate behavior.
- Related: std.pixel.image.039, app.scope.image.010

### std.pixel.image.027 — Extend JPEG XL beyond supported modular stills

- Evidence: three small predictive modular photo derivatives take 2.94–3.20 ms CPU versus
  2.28–2.36 ms with libjxl 0.11.1. The existing independent effort and sample-precision fixtures
  provide a reference for modular changes.
- Next: profile modular output, cover additional color and prediction modes, and implement
  VarDCT, animation, and JPEG reconstruction in Swag.
- Done when: lossy and lossless stills cover supported precision and alpha, color metadata reaches
  std.pixel.001, and unsupported animation/layer features fail explicitly.
- Related: std.pixel.001, std.pixel.image.036

### std.pixel.image.047 — Improve lossy WebP mode choice and alpha file size

- Evidence: at matched PSNR the odd 400 × 301 alpha photo remains 6.5%/15.1% larger than libwebp
  at Q80/Q90, and the 75 × 100 alpha UI control remains about 55% larger. Preserve exact alpha.
- Next: compare residual-SSE mode choice with a top-two rate-distortion estimate in `encodeVp8Plane`.
  Reuse quantized levels to estimate `putBlock` and mode bits with active probabilities and contexts,
  and retain the winner's levels for writing. Compare complete RIFF size, PSNR, and CPU on UI,
  opaque photo, and odd-sized alpha fixtures before addressing remaining alpha size gaps.
- Done when: quality and distortion/size regressions are measured, and the retained choices
  improve representative matched-quality cases with explicit metadata behavior.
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

### std.pixel.image.048 — Isolate progressive JPEG scan scheduling from entropy size

- Evidence: `testA.jpg` at Q90/Q95 is 1.79%/0.51% larger than Pillow/libjpeg-turbo with matching
  tables and near-identical PSNR, and encodes about 5.2×/5.1× faster. Swag used four scans and
  Pillow ten; their separate contributions to output size remain unknown.
- Next: use libjpeg-turbo with explicit four- and ten-scan scripts on photographs and graphics
  at matched tables and distortion.
- Done when: any targeted size gap is reproducible and the retained change preserves the
  encode-time advantage and verified coefficient/pixel output.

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

### std.pixel.image.053 — Profile remaining PNG 16-bit and transparency-key paths

- Next: profile current decoding by filter and bit depth, then compare the remaining packed
  16-bit sample and transparency-key paths against scalar forms in one process. Measure Inflate
  independently of image conversion.
- Done when: representative decodes justify each retained conversion kernel, odd and Adam7 tails
  remain exact and bounded, and malformed rows still fail safely.
- Related: std.core.043, std.core.044, compiler.codegen.022.

### std.pixel.image.054 — Measure remaining JPEG coefficient and temporary-buffer costs

- Evidence: the 10.5 MP photo and 12.6 MP mosaic take 36.68/51.39 ms in Swag versus 29.94/41.35
  ms in one-core libjpeg-turbo at matched RGB PSNR. Packed transform and quantization accounted
  for 42 of 130 sampled CPU locations. This path also serves Motion JPEG.
- Next: measure temporary storage and coefficient output on camera and desktop workloads.
- Done when: interleaved comparisons reduce camera time at comparable PSNR and packet size,
  with unchanged uniform, saturated, and odd-sized output.
- Related: std.core.042, compiler.codegen.022.

### std.pixel.image.055 — Profile residual WebP decoding and decide chroma-upsample policy

- Evidence: with caller-owned output and no fancy upsampling, Swag/libwebp 1.5.0 take
  61.55/64.97 ms on FileSamples and 103.90/101.61 ms on noisy VP8. This mode is pixel-exact;
  ordinary libwebp defaults to a different chroma reconstruction.
- Next: isolate vertical deblocking and residual parsing on photographic and high-entropy inputs.
  Decide whether to expose fancy chroma upsampling separately from the fast matching mode.
- Done when: each hot stage has a measured decision and the covered VP8 and VP8L outputs retain
  predictor, filter, and image-boundary behavior.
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

### std.pixel.image.059 — Measure high-quality JPEG 2000 Tier-1 coding at matched fidelity

- Evidence: the one-core synthetic 2048 × 1536 comparison gives 1,521.5 ms for Swag versus
  1,621.9 ms for OpenJPEG at roughly 52.4 dB PSNR. Photographic and lossless cases need separate
  matched measurements. The flags-reuse candidate has no measurement after a build
  exceeded host memory limits.
- Next: profile high-quality Tier-1 coding against OpenJPEG on photos and lossless controls at
  matched fidelity. Measure peak memory and output size with CPU and wall time.
- Done when: high-quality and lossless cases meet measured reference times with independently
  verified reconstruction and bounded memory.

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
