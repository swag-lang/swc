# Pixel Image Backlog

This backlog covers image decoding, encoding, metadata, multi-image containers, and SVG input
owned by `bin/std/modules/pixel`. Module-wide rendering, effects, image transformations, surface,
texture-sampling, vector-output, and geometry work lives in [std.pixel.md](std.pixel.md).
Compiler issues belong in [compiler.frontend.md](compiler.frontend.md), [compiler.build.md](compiler.build.md),
[compiler.codegen.md](compiler.codegen.md), or [compiler.optimization.md](compiler.optimization.md). Language changes belong in
[language.design.md](language.design.md). [README.md](README.md) has the whole layout.

PNG decoding includes the 8-bit BGR and premultiplied BGRA CgBI stills distributed with
[iSH build 494](https://github.com/ish-app/ish/releases/tag/builds%2F494).

Entries stay in one flat list. Delete an entry when it
ships; history lives in Git, not here.

## Entries

### std.pixel.image.008 — Render nonconcentric SVG focal circles

- Evidence: SVG samples offset focal points with zero `fr` and interpolates concentric radial
  gradients with two radii. A gradient that combines an offset focus with a positive `fr` uses
  the concentric path. [SVG 2 radial gradients](https://www.w3.org/TR/SVG2/pservers.html#RadialGradients)
- Next: use both circle centers and both radii to select the covering root, then apply spread
  and preserve transparency where the gradient cone has no coverage.
- Done when: nonconcentric focal-radius fixtures match browser rendering on CPU and OpenGL,
  including nested and intersecting circles, transparent regions, and pad, reflect, and repeat.
- Related: std.pixel.image.010, std.pixel.001

### std.pixel.image.010 — Render SVG alpha and luminance masks

- Evidence: the Adwaita 51.0 `video-display.svg` applies `mask="url(#j)"` to one clipped
  group of four white corner marks. A viewBox-sized rectangle has 50% opacity and its
  filter converts it to white while preserving alpha. At the same viewport size, Chromium
  composites every mark at half strength. Scope paints the marks white, matching a Chromium
  diagnostic with only the group mask reference removed.
  [Adwaita icon package, `scalable/devices/video-display.svg`](https://deb.debian.org/debian/pool/main/a/adwaita-icon-theme/adwaita-icon-theme_51.0-1_all.deb)
- Evidence: the parser retains nested group paint ranges in flattened order. Named filter
  graphs and `DstIn` provide primitives for group masking.
- Next: retain mask definitions and group references. Start with the Adwaita luminance mask,
  including its alpha-preserving color matrix, default units, and clip. Rasterize the group
  and mask into bounded tiles, convert luminance and alpha to coverage, then apply `DstIn`
  once to the completed group. Guard mask reference cycles and add explicit alpha masks,
  authored units, bounds, and gradient masks.
- Done when: the four monitor marks match the browser render. Alpha and luminance masks honor
  their coordinate systems, black hides, white reveals, gradients fade continuously, and CPU
  and GPU agree on the declared mask subset.
- Related: std.pixel.image.008, std.pixel.018

### std.pixel.image.019 — Embedded ICC profiles have limited color management

- Evidence: the opt-in sRGB conversion handles only simple power-curve matrix RGB and D50 gray
  profiles. Sampled curves, general parametric curves, LUTs, other gray white points and output
  targets beyond sRGB remain open. Little CMS exposes explicit input and output profiles, tone
  curves and multistage pipelines. [Little CMS API](https://github.com/mm2/Little-CMS/blob/master/include/lcms2.h)
- Next: add sampled and parametric curves and a bounded LUT transform. Define how decode attaches
  ICC data to the shared color-space contract and when conversion is requested.
- Done when: embedded sRGB, Display P3, gray and LUT fixtures convert to a declared destination
  within reference tolerances, and unsupported profiles are reported with original bytes intact.
- Related: std.pixel.001, std.pixel.002, std.pixel.image.044

### std.pixel.image.027 — Encode VarDCT JPEG XL still images

- Evidence: the JXL decoder reads VarDCT pictures and matches libjxl within one 8-bit step.
  The encoder only writes lossless modular pictures.
  [libjxl](https://github.com/libjxl/libjxl/blob/main/README.md)
- Next: write fixed-size transforms with one distance setting, then evaluate quality and size
  against libjxl before adding adaptive transform sizes.
- Done when: RGB, grayscale and alpha files written by Pixel open in libjxl at the requested
  fidelity with a measured size.
- Related: std.pixel.001, std.pixel.image.036, std.pixel.image.063, std.pixel.image.064,
  std.pixel.image.076

### std.pixel.image.036 — Include decoder indexes and scratch in the image memory budget

- Evidence: `DecodeOptions.maxRetainedBytes` already caps encoded input, the public frame
  index, the decoder value, and active animation storage. Decoder-private indexes and scratch
  buffers remain uncharged, so individually legal allocations can exceed the aggregate budget.
- Next: carry the existing budget through decoder-private allocations, with before-allocation
  accounting and releases tied to index, canvas, metadata and scratch lifetimes.
- Done when: built-in decoders observe the same aggregate cap before allocating and a
  multi-image fixture cannot exceed it through several individually legal buffers.
- Related: std.pixel.image.038

### std.pixel.image.038 — Codecs require one complete contiguous input buffer

- Evidence: `IImageDecoder.decode` takes `const [..] u8`; `Image.load` maps the whole file and
  hands one contiguous slice to the decoder (`image/decode/decode.swg`); the incremental logic inside individual codecs is not exposed through the format-neutral API.
  Skia distinguishes incremental and scanline decode, while libvips loaders accept abstract
  sources and sequential access. [libvips format loaders](https://github.com/libvips/libvips/blob/master/libvips/foreign/foreign.c)
- Next: define a seekable/sequential image source contract and decoder lifecycle without making
  every codec pretend it can seek or resume.
- Done when: a caller can probe and decode from file, memory, or a bounded sequential source;
  incremental-capable codecs report incomplete input without losing state; codecs that require
  random access state that requirement explicitly.
- Related: std.pixel.image.039, std.pixel.019

### std.pixel.image.039 — Extend native preview and region decoding

- Evidence: sequential JPEG, still lossy WebP, eligible TIFF/BMP, and a bounded PNG subset have
  reduced paths. PNG still inflates the whole stream; APNG, Adam7, palette, transparency keys,
  and other sample depths use fallback. VP8L needs incremental reverse transforms before a
  sampled result could save work or peak memory. TIFF currently returns no metadata.
- Next: profile embedded JPEG decode separately from SVG parsing. Evaluate independently compressed
  TIFF storage and native OpenEXR tile previews. Carry normalized TIFF metadata through
  previews once std.pixel.image.044 defines it.
- Done when: new codec paths report native reduction versus fallback and preserve the defined
  region/preview pixels within the resampling tolerance with bounded allocations.
- Related: std.pixel.image.038, std.pixel.019

### std.pixel.image.042 — Upload compressed mip chains and select Basis targets

- Evidence: `readCompressedTexture` exposes one owned DDS or KTX2 subresource and OpenGL can
  upload supported BC blocks. The reader and upload contract still need a mip-chain path.
- Next: add mip-chain read and upload, then choose a Basis Universal transcoder against the target
  matrix. Compare Khronos transcode targets and cover format, color, alpha and orientation
  in the fallback. [KTX-Software](https://github.com/KhronosGroup/KTX-Software/blob/main/README.md)
- Done when: supported native blocks or Basis data retain every supplied mip level without RGBA
  expansion, select a supported format deterministically, and have an explicit CPU fallback.
- Related: std.pixel.004, platform.portability.066

### std.pixel.image.044 — Normalize remaining image metadata across codecs

- Evidence: `Exif.orientationOf` and `Exif.captureTimeOf` expose typed EXIF values. Pixel density,
  textual fields, ICC identity and thumbnails still lack a shared codec-independent contract.
- Next: define the missing normalized properties over preserved opaque records, starting with
  density. Verify the load policy for encoded orientation across formats.
- Done when: JPEG, PNG, WebP and TIFF fixtures share a normalized vocabulary, unknown metadata
  round-trips where supported, and orientation is applied exactly once.
- Related: std.pixel.001, std.pixel.image.019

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

### std.pixel.image.048 — Isolate progressive JPEG scan scheduling from entropy size

- Evidence: `testA.jpg` at Q90/Q95 is 1.79%/0.51% larger than Pillow/libjpeg-turbo with matching
  tables and near-identical PSNR, and encodes about 5.2×/5.1× faster. Swag used four scans and
  Pillow ten; their separate contributions to output size remain unknown.
- Next: use libjpeg-turbo with explicit four- and ten-scan scripts on photographs and graphics
  at matched tables and distortion.
- Done when: any targeted size gap is reproducible and the retained change preserves the
  encode-time advantage and verified coefficient/pixel output.

### std.pixel.image.051 — Animated GIF palette quality and sharing need visual validation

- Evidence: screen recordings have no representative comparison of weighted median-cut output
  against the former fixed palette. Dithering and local color tables may trade file size for detail.
- Next: encode the same captures with both algorithms, covering anti-aliased text and gradients.
  Measure output size and inspect banding under the default and dithered settings.
- Done when: representative captures retain text quality and gradient detail at comparable size,
  with still frames preserving exact palettes.

### std.pixel.image.053 — Profile remaining PNG 16-bit and transparency-key paths

- Next: profile current decoding by filter and bit depth, then compare the remaining packed
  16-bit sample and transparency-key paths against scalar forms in one process. Measure Inflate
  independently of image conversion.
- Done when: representative decodes justify each retained conversion kernel, odd and Adam7 tails
  remain exact and bounded, and malformed rows still fail safely.
- Related: std.core.043, std.core.044, compiler.codegen.022

### std.pixel.image.054 — Measure remaining JPEG coefficient and temporary-buffer costs

- Evidence: the 10.5 MP photo and 12.6 MP mosaic take 36.68/51.39 ms in Swag versus 29.94/41.35
  ms in one-core libjpeg-turbo at matched RGB PSNR. Packed transform and quantization accounted
  for 42 of 130 sampled CPU locations. This path also serves Motion JPEG.
- Next: measure temporary storage and coefficient output on camera and desktop workloads.
- Done when: interleaved comparisons reduce camera time at comparable PSNR and packet size,
  with unchanged uniform, saturated, and odd-sized output.
- Related: std.core.042, compiler.codegen.022

### std.pixel.image.055 — Profile residual WebP decoding and decide chroma-upsample policy

- Evidence: with caller-owned output and no fancy upsampling, Swag/libwebp 1.5.0 take
  61.55/64.97 ms on FileSamples and 103.90/101.61 ms on noisy VP8. This mode is pixel-exact;
  ordinary libwebp defaults to a different chroma reconstruction.
- Next: isolate vertical deblocking and residual parsing on photographic and high-entropy inputs.
  Decide whether to expose fancy chroma upsampling separately from the fast matching mode.
- Done when: each hot stage has a measured decision and the covered VP8 and VP8L outputs retain
  predictor, filter, and image-boundary behavior.
- Related: std.core.043, compiler.codegen.022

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
- Related: std.core.044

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

### std.pixel.image.063 — Write JPEG XL animation

- Evidence: `ImageReader` reads JXL animation with frame durations, loops and composition. The
  encoder writes one still picture.
  [libjxl encoder API](https://github.com/libjxl/libjxl/blob/main/lib/include/jxl/encode.h)
- Next: reuse the timed image-set model of the other animation encoders for modular frames,
  starting with full-canvas replacement and adding crops once their size gain is measured.
- Done when: native output plays with the same timing, loops and alpha in libjxl.
- Related: std.pixel.image.027, std.pixel.image.036

### std.pixel.image.064 — Reconstruct original JPEG bytes from JPEG XL

- Evidence: the JXL container path reads codestream boxes and still-image metadata, and does
  not publish reversible original JPEG data. libjxl has a separate JPEG reconstruction event
  and byte output. [libjxl decoder API](https://github.com/libjxl/libjxl/blob/main/lib/include/jxl/decode.h)
- Next: recognize reconstruction metadata and expose an explicit JPEG reconstruction operation
  separate from raster decode and re-encode.
- Done when: supported JPEG fixtures reconstruct byte for byte, including marker order and
  payloads, and an ordinary JXL image reports that no original JPEG is present.
- Related: std.pixel.image.027

### std.pixel.image.066 — Read the remaining old-style JPEG TIFF pages

- Evidence: the TIFF decoder rejects old-style JPEG pages with separate planes or several complete
  streams.
- Next: find a redistributable page of each kind, then decode every stream into its own area.
- Done when: both pages match libtiff.
- Related: std.pixel.image.044

### std.pixel.image.068 — Preserve Photoshop layer masks and blend state

- Evidence: `Psd.Decoder` exposes every raster layer with its own transparency, and skips the mask
  channels -2 and -3, the blend mode, the opacity and the visibility flag of each layer record.
  Spot channels and effects are ignored without a descriptor. CMYK converts without the embedded
  profile. Only 8-bit RGB composites lose the white matte of a marked transparency channel, as in the
  [RetroArch Ozone cursor](https://raw.githubusercontent.com/libretro/retroarch-assets/b44ba03e1b9191d290f5d64ab474e18bc6b261f8/src/ozone/cursor_static_dark.psd).
  [ImageMagick PSD reader](https://github.com/ImageMagick/ImageMagick/blob/main/coders/psd.c)
  Any fourth composite plane is used as transparency, even when the layer count is positive and the
  plane is a saved selection, so `lena-rgbxx.psd` of the FATE suite loses part of its picture.
- Next: expose layer visibility, masks and blend information as descriptors, then decode a
  masked RGB layer and an ICC-tagged CMYK composite.
- Done when: an inspector can select a layer or its mask and read original bounds and blend
  state, a tagged CMYK preview matches the reference conversion within tolerance, and
  unsupported effects remain visible as unsupported descriptors.
- Related: std.pixel.image.019

### std.pixel.image.071 — Develop Fujifilm X-Trans RAF sensor data

- Evidence: the native developed RAF preview reads Bayer data for supported cameras.
  A 6×6 X-Trans CFA is outside that reconstruction. LibRaw separates camera discovery,
  unpacking and preview development across its supported RAW models.
  [LibRaw](https://github.com/LibRaw/LibRaw/blob/master/README.md)
- Next: identify the CFA and sensor layout for one redistributable X-Trans RAF, expose
  the original mosaic and its calibration, then produce a bounded developed preview.
- Done when: the supported fixture's original dimensions, pattern and samples match LibRaw,
  the preview reports its derivation, and embedded previews remain independently selectable.
- Related: std.pixel.image.039, app.scope.image.017

### std.pixel.image.072 — Shape SVG text on a referenced path

- Evidence: `Svg.Drawing` supports ordinary text and styled runs, resolves font families to
  broad generic classes and leaves path-relative text placement open. resvg resolves
  `textPath` and uses glyph-level positioning.
  [resvg text parser](https://github.com/linebender/resvg/blob/main/crates/usvg/src/parser/text.rs)
- Next: resolve authored path references and measure relative glyph positions using the Pixel
  path and font contracts. Carry the caller's permitted font selection into run shaping.
- Done when: a reference fixture matches glyph placement and tangents across a curved path,
  with multiple spans, start offsets and predictable behavior for unavailable fonts and paths.
- Related: std.pixel.009, std.pixel.028, std.truetype.025

### std.pixel.image.073 — Upload signed BC4/BC5 and wide ASTC payloads without decoding

- Evidence: DDS and KTX2 decode every BC, ETC2, EAC and two-dimensional ASTC format on the CPU.
  [[Pixel.CompressedTextureSource]] carries BC1 through BC7, ETC2 RGB8/RGBA8 and ASTC 4x4, so
  signed BC4/BC5, EAC, punch-through ETC2 and the other ASTC footprints reach the renderer
  uncompressed. OpenGL accepts signed RGTC payloads wherever it accepts BC4/BC5.
- Next: add signed BC4/BC5 to the compressed formats, then a footprint for ASTC on devices that
  report the extension.
- Done when: signed normal maps and one wide ASTC texture upload unchanged, and their rendered
  samples agree with the CPU fallback at the same face and mip level.
- Related: std.pixel.002, std.pixel.image.042

### std.pixel.image.076 — Decode JPEG XL float mantissas, HDR transfers and CMYK

- Evidence: the decoder covers the modular and VarDCT tools of libjxl 0.7. It refuses modular
  samples beyond 20 bits, which excludes most lossless 32-bit float pictures, PQ and HLG
  transfers, black extra channels, and primaries other than sRGB without an ICC profile.
  [libjxl](https://github.com/libjxl/libjxl/blob/main/README.md)
- Next: widen the modular predictors for 32-bit samples and measure the cost on ordinary
  pictures. Define how PQ, HLG and CMYK pictures reach the shared pixel formats before
  accepting them.
- Done when: the added sample ranges and color encodings match the reference and predictive
  stills keep their decoding time.
- Related: std.pixel.image.027, std.pixel.image.036

### std.pixel.image.077 — Resolve portable fonts for SVG text

- Evidence: the original Rust Book `trpl04-01.svg` diagram uses `Times,serif`. Chromium
  renders it with installed Liberation Serif. Scope Linux opens the SVG, then aborts while
  looking for `times.ttf` and `segoeui.ttf`. Giving the same binary an isolated working
  directory with `times.ttf` referring to Liberation Serif restores the complete diagram.
  [The Rust Programming Language, figure 4-1](https://raw.githubusercontent.com/rust-lang/book/1fedfc4b96c2017f64ecfcf41a0a07e2e815f24f/src/img/trpl04-01.svg)
- Next: keep explicit `Svg.ParseOptions` font files authoritative. When a default file is
  unavailable, resolve an installed generic family through `Pixel.FontFamily` and reuse the
  selected face for the document. Keep ordinary text, geometry, and font failures independent.
- Done when: the original Rust diagram shows its serif labels and vector geometry on Linux
  without Windows font files. A caller-provided face still wins and a fontless environment
  preserves drawable geometry with a diagnostic identifying the font limitation.
- Related: std.pixel.image.072, platform.portability.016

### std.pixel.image.078 — Render passive XHTML labels inside SVG

- Evidence: the published Tauri architecture diagram carries eleven visible labels in
  SVG `foreignObject` elements with XHTML children. Chromium renders all eleven. Scope
  omits every label. A diagnostic copy that gives the vector shapes explicit presentation
  attributes restores the boxes and arrows in Scope while the unchanged XHTML remains absent.
  [Original Tauri architecture diagram](https://raw.githubusercontent.com/tauri-apps/tauri-docs/710afc1ba7ebe552701c6a5c37320ec0b879436c/src/assets/concept/architecture.svg)
- Next: retain bounded `foreignObject` content and its viewport in SVG paint order. Let the
  caller supply a passive HTML rasterizer for XHTML labels and compose its result through the
  object's transform and clip. Keep embedded scripts and remote resources passive.
- Done when: all eleven authored labels appear in their original boxes, including inherited
  text style, coordinates and clipping. A missing rasterizer or invalid viewport leaves
  the remaining vector drawing visible.
- Related: std.gui.html.009, std.pixel.image.077

### std.pixel.image.079 — Match descendant selectors and selector lists in SVG stylesheets

- Evidence: the Tauri architecture SVG colors its groups with `#container .cluster rect`
  and its nodes with a list of descendant selectors. Scope renders the original groups
  black. A diagnostic that assigns the same declarations through simple classes restores
  the yellow groups and lavender nodes. Adding an unmatched class to the node selector
  list turns only those nodes black again in Scope. Chromium renders all three versions
  identically, with the XHTML labels unchanged.
  [Original Tauri architecture diagram](https://raw.githubusercontent.com/tauri-apps/tauri-docs/710afc1ba7ebe552701c6a5c37320ec0b879436c/src/assets/concept/architecture.svg)
- Next: split selector lists into independent alternatives and match tag, class, and ID
  conditions along the SVG ancestor chain. Preserve rule specificity, source order, and
  inline declarations.
- Done when: the original group and node geometry has the authored fills and strokes,
  comma-separated alternatives apply independently, and existing simple-selector styling
  passes its raster checks.
- Related: std.pixel.image.078

### std.pixel.image.080 — Use document-embedded font faces in SVG

- Evidence: OpenTelemetry’s published context propagation diagram embeds Nunito through
  `@font-face` and a WOFF2 data URL. Chromium chooses that face. Replacing its container
  with the equivalent TrueType program leaves Chromium’s pixels identical. Scope paints
  identical fallback text for both embedded formats. Providing the same Nunito program as
  a local font alias changes the rendered glyphs, isolating the missing document face
  selection from the WOFF2 decoder and the system font fallback.
  [Original OpenTelemetry diagram](https://raw.githubusercontent.com/open-telemetry/opentelemetry.io/17a61dcfe06c68c5028f45d2ecbd90dc9cc46e6d/content/en/docs/concepts/context-propagation/context-propagation-example.svg)
- Next: register bounded `@font-face` data URLs in the SVG document and select a matching
  local face before generic fallback. Reuse the font decoder for supported containers and
  keep resource resolution local. Include WOFF2 when its decoder is available.
- Done when: the TrueType witness selects its embedded face without a caller alias, the
  untouched original selects the same face with WOFF2 support, and unavailable data keeps
  the configured fallback usable.
- Related: std.pixel.image.077, std.truetype.002

### std.pixel.image.081 — Preserve SVG gradient opacity across compound contours

- Evidence: Firefox’s published About logo has a bright wedge in Scope along its upper
  right edge. At the matched viewport, 960 of 1,816 opaque pixels in that part of the
  original differ from Chromium by at least 16 levels in one channel. Removing only
  the tiny second contour of the final translucent gradient path leaves one such pixel.
  An isolated gradient reproduces the wedge over black. A solid fill at the same opacity
  keeps its two contours and matches the browser there.
  [Original Firefox branding SVG](https://raw.githubusercontent.com/mozilla-firefox/firefox/83b2c00a829bad5584e0dc9ce412ce6a18215c93/browser/branding/official/content/about-logo.svg)
- Next: trace gradient fill coverage across SVG contour partitioning and paths sent to
  the painter. Apply the brush over the coverage defined by the complete path and its
  authored fill rule, including small secondary contours and holes.
- Done when: the original logo agrees with the browser in the wedge region and independent
  transparent-gradient cases with holes and small secondary contours retain their winding,
  visible coverage and opacity in CPU and OpenGL rendering.

### std.pixel.image.082 — Stop decoder scratch from faulting fresh pages on every image

- Evidence: decoding the images of three glTF scenes one after another (Release Linux, one
  thread, one run): Sponza, 69 images mostly 1024x1024 baseline JPEG, 498 ms;
  ABeautifulGame, 33 JPEG of 2048x2048 of which 21 progressive, 1 040 ms; FlightHelmet, 15 RGB
  PNG of 2048x2048, 524 ms, and its KTX2 UASTC variant 333 ms. Callgrind puts a progressive
  JPEG at 60% entropy decoding (refinement scans first) and 25% transform and color, a baseline
  one at about 70% entropy decoding, a Paeth-filtered PNG at 65% Inflate (almost only literals,
  3.6 bits each) and 20% unfiltering, and UASTC at 55% block decoding and 14% Zstandard
  literals. These loops are already table driven and vectorized; what is left is latency of the
  bit cursor and register allocation (compiler.codegen.022). Two trials changed no wall time
  and were dropped: storing each UASTC block row as one vector instead of `Memory.copy`, and an
  Inflate table decoding two literals per lookup, which removed 13% of the instructions of a
  normal map but stayed as slow, the dependent lookups being the cost.
- Evidence: page faults are a quarter to a third of the CPU time of an import. Importing
  ABeautifulGame faults 1 005 MB (447 ms of system time against 1.33 s of user time) with its
  images decoded in parallel (std.prism.006), 530 MB when they decode one after another, for
  415 MB of decoded pixels and a 43 MB file. A progressive 4:4:4 JPEG of 2048x2048 allocates
  25 MB of coefficients and clears them; decoding the 21 progressive images of that scene in a
  row faults 548 MB for 280 MB of output and input. A program freeing three 8.4 MB buffers per
  round refaults most of them, because the block-cache budget follows the live bytes, which drop
  as the group is freed (runtime.allocator.005).
- Next: count, with the per-source allocator counters of runtime.allocator.019, which decoder
  buffers refault during a parallel import, then decide between a block cache that keeps a
  freed group and scratch that decoders reuse across images on one worker.
- Done when: importing ABeautifulGame with its images decoded in parallel faults within 10% of
  its decoded pixels and input, with unchanged pixels.
- Related: std.prism.006, std.pixel.image.054, runtime.allocator.005, runtime.allocator.019

### std.pixel.image.083 — Share code between RAW decoder specializations

- Evidence: Scope's Linux Release runtime symbols attribute 1,175,780 code bytes
  to RAW decoders. DNG row rendering accounts for 389,972 bytes across 96 bodies,
  and lossless JPEG accounts for 350,452 bytes across its source file.
- Next: identify the duplicated setup and tails across DNG row variants and
  lossless JPEG predictors. Prototype sharing outside the per-pixel loops.
  Cover full images and thumbnails, with tiled and striped DNG, packed samples,
  color profiles and representative camera lossless JPEG files.
- Done when: Release images shrink and the affected fixtures retain identical
  pixels and error behavior, with no measured decode regression.

### std.pixel.image.084 — Keep BMP and TGA pictures visible when their alpha bits are all zero

- Evidence: these files load with an alpha of zero in every pixel, so nothing is drawn, where Pillow
  shows the picture.
  - 32-bit `BI_RGB` BMP, whose fourth byte is reserved and usually zero: `rgb32.bmp` of the BMP suite and
    FATE's `test32.bmp`. `makeDefaultMasks` in `bmp.swg` reads that byte as alpha.
  - 16-bit TGA with an attribute bit that is never set: `UTC16.TGA` and `CTC16.TGA` of the Truevision
    conformance set, and Pillow's `rgba16.tga`.
- Next: treat the plane as opaque when every alpha is zero and the file does not declare alpha by a mask
  or a V4 header. The TGA extension area states the attribute type; the two conformance files say 2,
  undefined but to be kept.
- Done when: the five files are opaque, a 32-bit BMP with real alpha keeps it, and both rules have
  fixtures.

### std.pixel.image.085 — Convert Adobe YCCK JPEG files to the right colors

- Evidence: a four-component JPEG with Adobe transform 2 comes out with wrong colors. `ycck-odd-grid.jpg`, a
  fixture of this module, was made from a stated formula that gives (0, 43, 86) at its first pixel.
  FFmpeg, Pillow and ImageMagick return (0, 45, 86) within a level, and Pixel (166, 36, 0). Its
  test records the wrong pixels in a CRC. In Pillow's `pil_sample_cmyk.jpg` the red sheet with
  black text turns black and pink. The unconverted CMYK layout (transform 0) is correct.
- Lead: `convertCmykH1V1` in `jpg/transform.swg` assumes that the color conversion already complements the
  inks and that black is stored plainly. Adobe files store all four inks complemented, so both the
  converted colors and black need the other sense. The subsampled path and `Jpg.decodeCmyk`, which PDF
  uses, may share the assumption.
- Next: replace the CRC of `ycck-odd-grid.jpg` by a comparison with its formula, and correct the
  conversion until it passes.
- Done when: both files match Pillow within the tolerance of JPEG, subsampled YCCK does too, and a PDF
  page with a YCCK picture keeps its colors.
- Related: std.pixel.image.019

### std.pixel.image.086 — Decode the JPEG 2000 streams outside the common profile

- Evidence: every stream of the ISO/IEC 15444-4 conformance set that decodes matches OpenJPEG within one
  level. The refused ones need these features:
  - `POC`, `PPM`, `PPT` and other markers of the main header (`p0_03`, `p0_15`, `p1_03`, `p1_05` and their
    HTJ2K twins), and coding parameters changed in a tile header (`p1_02`, `p1_04`, `p1_06`);
  - subsampled components without an sYCC declaration (`p0_02`, `p0_10`, `p1_01`), and components with
    different numbers of resolutions (`p0_05`, `p0_08`);
  - HTJ2K blocks with several cleanup passes (`ds0_ht_04`) or the mixed mode of `ds0_hm_15_b8`;
  - grayscale JP2 files that Pillow opens (`00r0_gray_l`, `00r1_graya_la`), for their channel mapping
    or color space.
- Next: read coding parameters from tile headers, then component subsampling, both of which scanners and
  digital cinema encoders write.
- Done when: every stream of the set matches its reference within the tolerance the standard states, or
  its refusal names the feature.
- Related: std.pixel.image.059

### std.pixel.image.087 — Show the still picture of an animated PNG with damaged animation chunks

- Evidence: a wrong `acTL`, `fcTL` or `fdAT` chunk refuses the whole file, while its default picture is
  a valid PNG that browsers and Pillow show. Pillow's test images hold one file per defect: a chunk
  after `IDAT`, two `acTL`, a gap in the sequence numbers, a wrong frame count.
- Next: when an animation chunk is invalid, ignore the animation, decode the default picture, and let
  `ImageInfo` say that the animation was dropped.
- Done when: those files open as one still picture, and a damaged `IDAT` is still refused.

### std.pixel.image.088 — Decode the remaining JPEG layouts

- Evidence: refused, with the pictures FFmpeg or Pillow shows: RGB and XYB files with subsampled components
  (`george-insect-rgb-xyb.jpg`, two files of FATE's `jpg` folder), which jpegli writes with its XYB option;
  12-bit extended sequential files (`12bpp.jpg`, reported as an invalid Huffman symbol); JPEG-LS
  (`.jls`), used in medical imaging.
- Next: upsample the components of RGB files through the path YCbCr uses, then name the 12-bit
  precision in the refusal.
- Done when: subsampled RGB files match FFmpeg, 12-bit files decode or are refused by name, and
  JPEG-LS has its own entry or a refusal that names it.
- Related: std.pixel.image.066

### std.pixel.image.089 — Read the remaining DDS layouts

- Evidence: these files open in Pillow or FFmpeg and not here.
  - Rows with a declared pitch that the data does not follow ("texture subresource is truncated"):
    `fate_alpha8`, `fate_rgb1555`, `fate_rgb555` and `fate_rgba` of the FATE suite.
  - DXGI typeless formats (`bc4_typeless`, `bc5_typeless`) and DX10 headers with an array size of zero
    (`bc1.dds`, `bc1_typeless.dds`, `bc5_snorm.dds`).
  - Palettes (`fate_pal`, `palette.dds`), `UYVY` and `YUY2`, one bit per pixel, and the `RXGB` layout of
    DXT5 normal maps.
  - `uncompressed_l.dds` opens entirely black: its luminance mask is `0xFF000000` for 8-bit pixels, and
    Pillow ignores the mask.
- Next: use the tight row size when the declared pitch exceeds the data, and ignore a luminance mask that
  lies outside the pixel.
- Done when: the files of the first two groups and the luminance file match Pillow, and each other layout
  decodes or is refused by name.
- Related: std.pixel.image.073

### std.pixel.image.090 — Open the last refused files of the FATE and Pillow image sets

- Evidence: files that both FFmpeg and Pillow, or one of them, open and Pixel refuses, apart from those
  damaged on purpose:
  - BMP: OS/2 version 2 headers (`pal8os2sp.bmp`, `test4os2v2.bmp`), and run-length data that ends early or
    slightly overruns a row;
  - Sun raster: run-length files (`lena-1bit-rle.sun`, `lena-24bit-rle.sun`, `sunraster.im1`);
  - TIFF: an ICC tag of an unexpected type (`hopper.iccprofile_binary.tif`), extra samples in separate
    planes (`separate_planar_extra_samples.tiff`), a wrong count of bits per sample;
  - GIF: frames that reach outside the canvas (`test_extents*.gif`), and files without a color table;
  - PNG: a `tRNS` key above the bit depth (`1_trns.png`);
  - EXR: a scanline offset table of zeros (`rgb_scanline_zip1_half_float_zero_offsets.exr`), which an
    interrupted render leaves;
  - FITS: a gzip file that exceeds the inflate limit (`m13_gzip.fits`).
- Next: start with the OS/2 headers, the Sun run-length files and the EXR offset table, whose content is
  complete.
- Done when: each file opens like the reference, or its refusal states why it cannot.
- Related: std.pixel.image.066

### std.pixel.image.091 — Choose which remaining image formats to read

- Evidence: no decoder claims these formats of the FATE and Pillow sets: Apple icons (ICNS), IFF ILBM,
  JPEG XS, Autodesk FLI and FLC, Windows metafiles (WMF and EMF), Alias PIX, PICtor, FlashPix, X-Face,
  and the SPIDER, MSP, IM, FTEX and WAL files Pillow reads.
- Decision: which ones to read. ICNS is the only one still produced by current software, and most of
  its large entries are PNG or JPEG 2000 streams that Pixel already decodes. Metafiles are the pictures
  Office documents embed.
- Next: read ICNS entries as sizes of one image, as ICO entries are, then decide on the others.
- Done when: every format above has its own entry, a decoder, or a recorded choice to leave it out.
- Related: std.pixel.image.088
