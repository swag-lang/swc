# Pixel Image Backlog

This backlog covers image decoding, encoding, metadata, multi-image containers, and SVG input
owned by `std/modules/pixel`. Module-wide rendering, effects, image transformations, surface,
texture-sampling, vector-output, and geometry work lives in [std.pixel.md](std.pixel.md).
Compiler issues belong in [std.compiler.md](std.compiler.md). Language changes belong in
[language.design.md](language.design.md). [README.md](README.md) has the whole layout.

PNG decoding includes the 8-bit BGR and premultiplied BGRA CgBI stills distributed with
[iSH build 494](https://github.com/ish-app/ish/releases/tag/builds%2F494).

Entries stay in one flat list. Delete an entry when it
ships; history lives in Git, not here.

## Entries

### std.pixel.image.019 — Embedded ICC profiles have limited color management

- Tags: #bug #feature #conformance #rendering #image
- Evidence: the conversion to sRGB reads matrix, sampled, parametric and lookup-table profiles of RGB and
  gray pictures, and CMYK profiles of PSD, JPEG and TIFF, within one step of Little CMS. Still open:
  black point compensation, output spaces beyond sRGB, the profiles of CMYK JPEG XR and JPEG 2000 files,
  12-bit and lossless CMYK JPEG, and a PNG `iCCP` chunk, which decode does not attach. Neither the `cICP`, `gAMA` and `cHRM`
  chunks of PNG nor the color space that EXIF names are read. Scope converts what the decoders attach.
  Floating-point pictures are not converted. Large pictures with a lookup profile go through a grid of 33 points per
  channel, which differs from the exact transform by up to twelve steps of eight bits at the edge of the gamut
  (`image.displaycolors.swg` checks both ways against each other).
  [Little CMS API](https://github.com/mm2/Little-CMS/blob/master/include/lcms2.h)
- Next: attach the PNG profile in the decoder. Inflate it with a size limit, check its length and its
  color space against the picture, and compare the conversion with Little CMS. Then take the CMYK
  profiles of JPEG XR and JPEG 2000, 12-bit and lossless CMYK JPEG, and black point compensation.
- Done when: every format that carries a profile attaches it, and a PNG picture in Display P3 shows in Scope
  as it does in Chrome.
- Related: std.pixel.001, std.pixel.002, std.pixel.image.044

### std.pixel.image.027 — Encode VarDCT JPEG XL still images

- Tags: #feature #conformance #image
- Evidence: the JXL decoder reads VarDCT pictures and matches libjxl within one 8-bit step.
  The encoder only writes lossless modular pictures and animations.
  [libjxl](https://github.com/libjxl/libjxl/blob/main/README.md)
- Next: write fixed-size transforms with one distance setting, then evaluate quality and size
  against libjxl before adding adaptive transform sizes.
- Done when: RGB, grayscale and alpha files written by Pixel open in libjxl at the requested
  fidelity with a measured size.
- Related: std.pixel.001, std.pixel.image.036

### std.pixel.image.036 — Include decoder indexes and scratch in the image memory budget

- Tags: #bug #security #memory #api #image
- Evidence: `DecodeOptions.maxRetainedBytes` already caps encoded input, the public frame
  index, the decoder value, and active animation storage. Decoder-private indexes and scratch
  buffers remain uncharged, so individually legal allocations can exceed the aggregate budget.
- Next: carry the existing budget through decoder-private allocations, with before-allocation
  accounting and releases tied to index, canvas, metadata and scratch lifetimes.
- Done when: built-in decoders observe the same aggregate cap before allocating and a
  multi-image fixture cannot exceed it through several individually legal buffers.
- Related: std.pixel.image.038

### std.pixel.image.038 — Codecs require one complete contiguous input buffer

- Tags: #feature #design #memory #api #image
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

- Tags: #feature #optim #memory #image
- Evidence: sequential JPEG, still lossy WebP, eligible TIFF/BMP, and a bounded PNG subset have
  reduced paths. PNG still inflates the whole stream; APNG, Adam7, palette, transparency keys,
  and other sample depths use fallback. VP8L needs incremental reverse transforms before a
  sampled result could save work or peak memory. TIFF previews return no metadata.
- Next: profile embedded JPEG decode separately from SVG parsing. Evaluate independently compressed
  TIFF storage and native OpenEXR tile previews. Carry TIFF metadata, which a
  full decode now returns, through previews.
- Done when: new codec paths report native reduction versus fallback and preserve the defined
  region/preview pixels within the resampling tolerance with bounded allocations.
- Related: std.pixel.image.038, std.pixel.019

### std.pixel.image.042 — Upload compressed mip chains and select Basis targets

- Tags: #feature #conformance #gpu #api #image
- Evidence: `readCompressedTexture` exposes one owned DDS or KTX2 subresource and OpenGL can
  upload supported BC blocks. The reader and upload contract still need a mip-chain path.
- Next: add mip-chain read and upload, then choose a Basis Universal transcoder against the target
  matrix. Compare Khronos transcode targets and cover format, color, alpha and orientation
  in the fallback. [KTX-Software](https://github.com/KhronosGroup/KTX-Software/blob/main/README.md)
- Done when: supported native blocks or Basis data retain every supplied mip level without RGBA
  expansion, select a supported format deterministically, and have an explicit CPU fallback.
- Related: std.pixel.004, platform.portability.066

### std.pixel.image.044 — Normalize remaining image metadata across codecs

- Tags: #feature #conformance #api #image
- Evidence: `Metadata.densityOf`, `textOf`, `xmpOf` and `thumbnailOf` read the records of JPEG, PNG,
  WebP, TIFF, JPEG XL, BMP and PSD, and the encoders of the first five exchange density, EXIF, XMP and
  comments. Pillow reads back the same values from the files that Pixel converts. Three parts are missing:
  the texts inside an XMP packet; the density of JPEG 2000, JPEG XR and PCX files; and the ICC
  profile of PNG, whose encoder still writes an `ICC` record as a `tEXt` chunk with binary content.
  JPEG leaves out an XMP packet that exceeds one segment.
- Next: write and read the PNG `iCCP` chunk with std.pixel.image.019, then read `dc:title`,
  `dc:description`, `dc:creator` and `dc:rights` when no other record has the text.
- Done when: a profile survives JPEG to PNG to JPEG byte for byte, and a photo that carries its
  description only in XMP answers `Metadata.textOf`.
- Related: std.pixel.001, std.pixel.image.019

### std.pixel.image.047 — Improve lossy WebP mode choice and alpha file size

- Tags: #optim #conformance #image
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

- Tags: #optim #investigate #image
- Evidence: `testA.jpg` at Q90/Q95 is 1.79%/0.51% larger than Pillow/libjpeg-turbo with matching
  tables and near-identical PSNR, and encodes about 5.2×/5.1× faster. Swag used four scans and
  Pillow ten; their separate contributions to output size remain unknown.
- Next: use libjpeg-turbo with explicit four- and ten-scan scripts on photographs and graphics
  at matched tables and distortion.
- Done when: any targeted size gap is reproducible and the retained change preserves the
  encode-time advantage and verified coefficient/pixel output.

### std.pixel.image.051 — Animated GIF palette quality and sharing need visual validation

- Tags: #optim #test #validate #rendering #image
- Evidence: screen recordings have no representative comparison of weighted median-cut output
  against the former fixed palette. Dithering and local color tables may trade file size for detail.
- Next: encode the same captures with both algorithms, covering anti-aliased text and gradients.
  Measure output size and inspect banding under the default and dithered settings.
- Done when: representative captures retain text quality and gradient detail at comparable size,
  with still frames preserving exact palettes.

### std.pixel.image.053 — Profile remaining PNG 16-bit and transparency-key paths

- Tags: #optim #simd #image
- Next: profile current decoding by filter and bit depth, then compare the remaining packed
  16-bit sample and transparency-key paths against scalar forms in one process. Measure Inflate
  independently of image conversion.
- Done when: representative decodes justify each retained conversion kernel, odd and Adam7 tails
  remain exact and bounded, and malformed rows still fail safely.
- Related: std.core.043, std.core.044, std.compiler.082

### std.pixel.image.054 — Measure remaining JPEG coefficient and temporary-buffer costs

- Tags: #optim #memory #simd #video #image
- Evidence: the 10.5 MP photo and 12.6 MP mosaic take 36.68/51.39 ms in Swag versus 29.94/41.35
  ms in one-core libjpeg-turbo at matched RGB PSNR. Packed transform and quantization accounted
  for 42 of 130 sampled CPU locations. This path also serves Motion JPEG.
- Next: measure temporary storage and coefficient output on camera and desktop workloads.
- Done when: interleaved comparisons reduce camera time at comparable PSNR and packet size,
  with unchanged uniform, saturated, and odd-sized output.
- Related: std.core.042, std.compiler.082

### std.pixel.image.055 — Profile residual WebP decoding and decide chroma-upsample policy

- Tags: #optim #design #simd #image
- Evidence: with caller-owned output and no fancy upsampling, Swag/libwebp 1.5.0 take
  61.55/64.97 ms on FileSamples and 103.90/101.61 ms on noisy VP8. This mode is pixel-exact;
  ordinary libwebp defaults to a different chroma reconstruction.
- Next: isolate vertical deblocking and residual parsing on photographic and high-entropy inputs.
  Decide whether to expose fancy chroma upsampling separately from the fast matching mode.
- Done when: each hot stage has a measured decision and the covered VP8 and VP8L outputs retain
  predictor, filter, and image-boundary behavior.
- Related: std.core.043, std.compiler.082

### std.pixel.image.056 — Remaining palette lookups need a profitable packed strategy

- Tags: #optim #simd #image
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

- Tags: #optim #rendering #image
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

- Tags: #optim #test #validate #windows #image
- Evidence: the original Windows Release decode lagged ImageMagick on both fixtures, while
  the revised paths beat the local reference in the Linux follow-up.
- Next: rerun the interleaved comparison on Windows with the original EXR and GIF files and
  verify the decoded pixel checksums against the baseline.
- Done when: both revised decoders preserve the baseline pixels and meet the original Windows
  reference timings on these fixtures.

### std.pixel.image.059 — Measure high-quality JPEG 2000 Tier-1 coding at matched fidelity

- Tags: #optim #test #memory #image
- Evidence: the one-core synthetic 2048 × 1536 comparison gives 1,521.5 ms for Swag versus
  1,621.9 ms for OpenJPEG at roughly 52.4 dB PSNR. Photographic and lossless cases need separate
  matched measurements. The flags-reuse candidate has no measurement after a build
  exceeded host memory limits.
- Next: profile high-quality Tier-1 coding against OpenJPEG on photos and lossless controls at
  matched fidelity. Measure peak memory and output size with CPU and wall time.
- Done when: high-quality and lossless cases meet measured reference times with independently
  verified reconstruction and bounded memory.

### std.pixel.image.060 — Measure animated WebP encoding across frame changes

- Tags: #optim #test #image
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

### std.pixel.image.068 — Remove the white matte of translucent CMYK Photoshop composites

- Tags: #bug #validate #conformance #rendering #image
- Evidence: gray and RGB composites lose the white that Photoshop mixes into translucent pixels, at every
  depth. A CMYK composite keeps it: the only reference with merged transparency,
  `cmyk-blend-modes.psd` of [psd-tools](https://github.com/psd-tools/psd-tools), stores bare paper
  under clear pixels and has no translucent one, so it does not show how the inks are mixed.
- Next: get a CMYK document with a soft edge over transparency, saved by Photoshop, and compare its
  composite with its layer.
- Done when: that composite decodes to the colors of its layer, or the file shows that it has no matte.

### std.pixel.image.073 — Upload signed BC4/BC5 and wide ASTC payloads without decoding

- Tags: #feature #conformance #gpu #api #image
- Evidence: DDS and KTX2 decode every BC, ETC2, EAC and two-dimensional ASTC format on the CPU.
  [[Pixel.CompressedTextureSource]] carries BC1 through BC7, ETC2 RGB8/RGBA8 and ASTC 4x4, so
  signed BC4/BC5, EAC, punch-through ETC2 and the other ASTC footprints reach the renderer
  uncompressed. OpenGL accepts signed RGTC payloads wherever it accepts BC4/BC5.
  Not started. The changes needed: `CompressedTextureFormat` gets `BC4Signed` and `BC5Signed`, which
  `TextureBlocks` already decodes (to half floats, not to 8 bits), and which turn their rows like the unsigned ones; ASTC gets block
  dimensions in `CompressedTextureSource`, since `compressedBlockByteCount` assumes blocks of 4 by 4;
  the `readCompressed` of DDS, KTX, KTX2, PVR and ASTC map their formats to them.
- Next: add signed BC4/BC5 to the compressed formats, then a footprint for ASTC on devices that
  report the extension.
- Done when: signed normal maps and one wide ASTC texture upload unchanged, and their rendered
  samples agree with the CPU fallback at the same face and mip level.
- Related: std.pixel.002, std.pixel.image.042

### std.pixel.image.077 — Resolve portable fonts for SVG text

- Tags: #bug #crash #robustness #rendering #i18n #linux #image #font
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

### std.pixel.image.078 — Render passive XHTML labels inside SVG

- Tags: #feature #conformance #security #rendering #image #html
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

### std.pixel.image.080 — Use WOFF2 font faces embedded in SVG

- Tags: #feature #conformance #rendering #image #font
- Evidence: SVG text uses the TrueType, OpenType and WOFF faces of `@font-face` data URLs, and passes a
  WOFF2 one over. OpenTelemetry's published context propagation diagram embeds Nunito in WOFF2, so it
  keeps the fallback face.
  [Original OpenTelemetry diagram](https://raw.githubusercontent.com/open-telemetry/opentelemetry.io/17a61dcfe06c68c5028f45d2ecbd90dc9cc46e6d/content/en/docs/concepts/context-propagation/context-propagation-example.svg)
- Next: accept WOFF2 in `Svg.FontFaces` when std.truetype.002 reads it.
- Done when: the original diagram selects its embedded Nunito.
- Related: std.pixel.image.077, std.truetype.002

### std.pixel.image.082 — Stop decoder scratch from faulting fresh pages on every image

- Tags: #optim #memory #concurrency #image
- Evidence: decoding the images of three glTF scenes one after another (Release Linux, one
  thread, one run): Sponza, 69 images mostly 1024x1024 baseline JPEG, 498 ms;
  ABeautifulGame, 33 JPEG of 2048x2048 of which 21 progressive, 1 040 ms; FlightHelmet, 15 RGB
  PNG of 2048x2048, 524 ms, and its KTX2 UASTC variant 333 ms. Callgrind puts a progressive
  JPEG at 60% entropy decoding (refinement scans first) and 25% transform and color, a baseline
  one at about 70% entropy decoding, a Paeth-filtered PNG at 65% Inflate (almost only literals,
  3.6 bits each) and 20% unfiltering, and UASTC at 55% block decoding and 14% Zstandard
  literals. These loops are already table driven and vectorized; what is left is latency of the
  bit cursor and register allocation (std.compiler.012). Two trials changed no wall time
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

- Tags: #optim #refactor #dedup #memory #build #image
- Evidence: Scope's Linux Release runtime symbols attribute 1,175,780 code bytes
  to RAW decoders. DNG row rendering accounts for 389,972 bytes across 96 bodies,
  and lossless JPEG accounts for 350,452 bytes across its source file.
- Next: identify the duplicated setup and tails across DNG row variants and
  lossless JPEG predictors. Prototype sharing outside the per-pixel loops.
  Cover full images and thumbnails, with tiled and striped DNG, packed samples,
  color profiles and representative camera lossless JPEG files.
- Done when: Release images shrink and the affected fixtures retain identical
  pixels and error behavior, with no measured decode regression.

### std.pixel.image.098 — Draw the metafile records that `Metafile.convert` simplifies

- Tags: #feature #conformance #rendering #image
- Evidence: `src/metafile/` reads WMF, EMF and EMF+ and names what it leaves out in
  `Metafile.Omission`. These records have no exact drawing: raster operations that invert what is
  below them, which use white paper; flood fills; patterned and parallel-line pens, custom line caps
  and their EMF+ equivalents, which become plain lines; tiled brushes over more than 4,096 pixels a
  side; EMF+ image effects; glyph numbers of a font that is not installed; and bitmaps copied from the
  screen of the program that wrote the file. Text of another code page than Windows-1252 needs the
  `decodeText` of the caller, which Scope supplies.
- Next: collect published files that need one of them before adding it.
- Done when: a published sample that needs one of these records is drawn, or the entry is closed for lack
  of one.
- Related: app.scope.pptx.008

### std.pixel.image.099 — Match the remaining SVG style conditions

- Tags: #feature #conformance #rendering #image
- Evidence: on random stylesheets, `StyleSheet` agrees with Chromium on tags, classes, combinators, `:not`,
  `:is`, `:where`, the `:nth-` and `-of-type` pseudo-classes, namespace prefixes of elements, escapes,
  `@media`, `@supports` and `@layer`. A selector with `:has`, `:empty`, `:lang`, `:link`, `:nth-child(n of S)`,
  or a namespace or an escape in an attribute condition matches nothing. `@supports` accepts any property
  name and value without a foreign vendor prefix, such as `(x:y)`.
- Next: collect published drawings that need one of them before adding it.
- Done when: the forms that published drawings use match Chromium, or the entry is closed for lack of one.

### std.pixel.image.100 — Composite the opacity of an SVG element once

- Tags: #bug #conformance #rendering #image
- Evidence: `opacity` multiplies the alpha of each fill, stroke, and child. Where they overlap, the
  picture is darker than in Chromium, which paints the element or the group whole and then fades it:
  a rectangle with `opacity='.4'`, a fill and a stroke shows its fill through half of the stroke.
  A filter also reads the faded inks, so a merge of an offset copy with its source shows both.
- Evidence: when a document repeats an identifier, an element outside `defs` does not hide a later one
  inside `defs` from a `use`. Chromium takes the first.
- Next: when an element with an opacity paints more than one overlapping ink, record its range like a
  mask does and fade the composed picture; keep the present path for a single ink.
- Done when: a stroked shape and a group of overlapping shapes match Chromium at partial opacity, and
  drawings whose groups do not overlap keep their paint time.

### std.pixel.image.101 — One CSS value and color parser for SVG and HTML

- Tags: #refactor #dedup #conformance #image #html
- Next: move color, number, length and escape reading into Pixel and use it from both engines; then
  compare their selector matchers.
- Done when: the same CSS color gives the same pixels in SVG and HTML, with one named color table.
- Evidence: two parsers and two 148-name tables exist; SVG lacks `hwb`, `lab`, `oklab` and
  `color-mix`.
- Related: std.pixel.054

### std.pixel.image.102 — Share the block texture decoders with SoftGpu

- Tags: #dedup #test #conformance #image
- Next: expose per-block BCn, BC6H, BC7, ETC2 and ASTC decoding, or add a cross test comparing it
  with the Prism SoftGpu decoders.
- Done when: one implementation remains, or a test pins the two bit for bit where their rules agree.
- Evidence: about 2000 lines are written twice; bit exactness has not been compared.

### std.pixel.image.103 — Let PDF use the TIFF LZW and run-length decoders

- Tags: #optim #refactor #dedup #image #pdf #archive
- Next: support unknown output size and `EarlyChange` in the TIFF decoder, then review PackBits and
  the 16-bit horizontal predictor.
- Done when: PDF streams decode through Pixel.
- Evidence: `gui/src/controls/pdf/filters.swg` has a simpler and slower LZW.

### std.pixel.image.104 — Expose the same processor choice for pixel work inside image codecs

- Tags: #feature #test #conformance #security #gpu #image
- Evidence: DecodeOptions.orientationPlacement selects the packed orientation pass for TIFF and JPEG XL
  through Image.decode and ImageReader. The tests cover round-tripped frames, metadata-only reads,
  bounded or tiled decoding, and Auto and forced GPU without a driver. DecodeOptions.yuvPlacement
  reuses YuvPlanarView for byte-exact DDS YUY2/UYVY upsampling and RGB conversion. DDS parsing, row
  unpacking and metadata probes remain on the host. Fixtures exercise both byte orders and odd widths.
  The same option selects final eight-bit JPEG YCbCr output. The CPU resolves markers, entropy and
  inverse DCT and stages native MCU rows. The GPU applies the shared fixed-point JPEG matrix and
  native nearest chroma sampling to write byte-exact BGR8. Software tests cover common and unusual
  sampling grids, progressive and arithmetic coding, restart markers and clipped rows. The
  no-driver process checks metadata probes, Auto and typed strict failure. Native raw RGB,
  grayscale, CMYK, higher precision and reduced previews retain their codec semantics.
  WebP VP8 uses the same placement option for exact 4:2:0 reconstruction to RGBA8. The
  original row pipeline finishes prediction and loop filtering on the CPU. The GPU applies
  the native integer matrix and copies decoded per-pixel alpha. Fixtures cover serial and
  parallel row pipelines, loop-filter modes, odd sizes, and hardware animation frame reads.
  Metadata, VP8L, reduced previews and animation composition use CPU paths.
  DecodeOptions.blockPlacement expands unsigned BC1 through BC5 DDS pixels to RGBA8 exactly with the
  shared TextureBlocks decoder. Partial blocks and both row directions match the native oracle under
  SoftGpu and Vulkan software. DDS metadata and compressed reads stay on the CPU. Headless tests
  exercise Auto and typed forced-placement failures. The hardware suite covers Image.decode,
  ImageReader and RXGB's channel order. KTX2 uses the same block placement for whole files, reader
  frames and Ktx2Levels.decodeLevel. CompressedTextureSource.decode(placement) selects it for owned
  blocks. KTX2 metadata, block extraction, and zlib or Zstandard decompression stay on the CPU.
  Native regressions cover both row directions, alpha association, separate level storage, typed
  failures for unsupported compressed formats, and Auto and forced GPU without a driver. The shared
  KTX/PVR surface decoder also uses this placement for unsigned BC1–BC5. Both KTX header byte
  orders and PVR v2 and v3 keep native metadata, orientation and owned-block behavior.
  Signed BC4 and BC5 in DDS, KTX and KTX2 now expand to native-exact GrayF16/RGBF16 using
  integer interpolation and word packing. Tests cover every normalization ratio, both selector
  modes and row directions, clipped blocks and odd half-float tails under SoftGpu and Vulkan software.
  The same kernel also expands signed and unsigned EAC R11/RG11 in KTX/KTX2 and unsigned EAC in
  PVR. It shares the CPU modifier tables and integer UNORM conversion. SoftGpu and Vulkan software
  check all modifier tables, multiplier values, column-major selectors, and odd word tails.
  ETC2 RGB, punch-through and RGBA share the native color decoder and expansion rules. The
  shader clips partial blocks and uses the same EAC alpha quantization as CPU decoding.
  KTX, KTX2, PVR and owned ETC2 RGB/RGBA have physical integration fixtures. BC7 shares its
  mode, partition, endpoint and index arithmetic with the CPU decoder and keeps the CPU SIMD
  fast path for mode 6. Its shader reads four 32-bit words. SoftGpu and Vulkan software match a
  pre-change CPU checksum, all eight modes, clipped edges and reserved zero prefixes. BC6H
  shares all fourteen endpoint layouts and the word reader with the CPU and BC7 paths. It
  writes linear RGBF16 bits with 32-bit integer shader operations and pads odd rows only
  during GPU staging. Pre-change native checksums cover signed and unsigned endpoints,
  and software device tests include clipped rows and every reserved prefix. PVRTC4 RGB and RGBA
  share endpoint expansion, modulation tables and Morton ordering between CPU and shader.
  Software device tests cover both storage orderings, padded minimum sizes, rectangular wrap seams,
  forced opaque and punch-through alpha, and the checked-in PVR decoder fixture. The same shader
  expands 2-bit PVRTC RGB/RGBA with direct weights or horizontal, vertical and four-way
  interpolation across wrapped neighboring blocks. CPU and shader share the checkerboard
  mode bits and rounding. Native, SoftGpu and Vulkan software checks include both PVR fixtures.
  ASTC LDR decodes block modes, partitions, endpoints and weights on the CPU. It uploads compact
  records, then synthesizes exact RGBA8 on the GPU for all supported 2D footprints. Tests cover
  legal color blocks, dual-plane weights, constant and invalid blocks, and clipped edge texels.
  ASTC HDR prepares full endpoint words and logarithmic-channel masks on CPU and synthesizes
  exact RGBAF16 on GPU. Parity covers all HDR endpoint modes, mixed logarithmic and normalized
  channels, both weight planes and raw half bits from void extents. KTX2 UASTC LDR now
  prepares ASTC blocks with the exact CPU transcode and synthesizes GPU pixels. All 19 modes
  match native texels, with both orientations, clipped blocks and unchanged alpha association.
  Whole-file, reader and separate-level hardware tests include plain and Zstandard levels.
  KTX2 BasisLZ ETC1S now entropy-decodes the existing codebooks and slice indices on the CPU.
  The GPU gathers exact native RGB and alpha levels from the packed palette records. Tests cover
  opaque mip chains, clipped alpha blocks, both orientations and the missing-driver contract.
  Compressed extraction continues to transcode to the selected device block format on the CPU.
- PNG and APNG indexed frames accept `DecodeOptions.palettePlacement`. The CPU validates
  and unfilters each pass. The GPU expands interlaced and noninterlaced 1/2/4-bit rows and maps palette
  indices to exact RGB8 or RGBA8. Native, SoftGpu and Vulkan software checks include active
  indices with invalid terminal padding, incomplete palettes and the large one-bit CPU fast path.
  `DecodeOptions.samplePlacement` selects packed grayscale expansion, 16-bit
  byte order, and exact gray or RGB transparency keys. Tests cover all five predictors, keyed
  and native 16-bit layouts, odd packed tails, metadata and strict failure without a driver.
  Adam7 gathers the owning pass per pixel and writes each packed output word once. It covers
  low-depth samples, eight-bit indexed or transparency-keyed samples and all supported sixteen-bit
  color and alpha layouts. The CPU reconstructs each pass using the native row filters.
- `DecodeOptions.frameCompositionPlacement` selects exact APNG and WebP Replace for straight
  RGBA8 or BGRA8 and source-over for straight RGBA8 on RGBA8 canvases. One device is opened
  per read or replay. Tests cover every source and destination alpha pair, repeated blending,
  disposal, nonsequential reads, metadata-only probes, unsupported storage and restart after
  a strict failure following an already cached frame.
- `Png.encodeWithPlacement` applies the native-selected row filters on the GPU for direct,
  noninterlaced Gray, GrayAlpha, RGB and RGBA at 8 or 16 bits. Tests compare all five filters,
  network byte order, encoded bytes, and native Auto without loading Vulkan. The CPU retains
  filter scoring, Deflate and container writing. Other encode layouts use the native path.
- Next: isolate dependent scanline prediction and disposal, and extend encoder stages. Extend animation
  composition to more storage formats with the same exact replay contract. The codec stage table in
  `std/modules/pixel/tests/image-processing-coverage.md` tracks
  native predictors, transforms, color conversion, animation and encoding. Measure texture
  transcode, codebook decoding and CPU staging separately from GPU synthesis. Record physical
  device timings and transfer counts under std.pixel.064.
- Thread the caller’s Auto, Cpu or Gpu policy through internal image operations. Keep file access,
  container parsing, metadata and validation on the host. Distinguish those stages from actual pixel
  processing in traces. Validate dimensions, pitches, offsets, allocation limits and truncated input
  before issuing work. Share CPU and GPU primitives with Pixel and avoid a second set of color
  conversions.
- Cover lossless reference pixels exactly, lossy fixtures within existing codec bounds, malformed input,
  animation disposal, metadata retention and no-driver use. Report any unsupported forced stage before
  publishing a partial result. Record unresolved pixel stages individually.
- Done when: the inventory accounts for all codec pixel stages with native and physical-device tests.
  Auto decodes and encodes on CPU-only machines, strict requests are observable, and existing
  malformed-input and resource-bound tests remain effective.
- Related: std.pixel.image.102, std.pixel.060, std.pixel.064
