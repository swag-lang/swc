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

### std.pixel.image.027 — Decode and encode VarDCT JPEG XL still images

- Evidence: the JXL decoder and encoder handle modular stills. libjxl also reads and writes
  VarDCT photos with adaptive transform sizes and chroma coding.
  [libjxl](https://github.com/libjxl/libjxl/blob/main/README.md)
- Next: start with independent VarDCT stills, comparing transforms and color conversion
  against libjxl before adding a writer and evaluating its quality and size.
- Done when: supported VarDCT stills cover RGB, grayscale, alpha and source color metadata in
  reference tests, and files written by Pixel open in libjxl at the requested fidelity.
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

### std.pixel.image.050 — Expose OpenEXR tiled levels and bounded region decoding

- Evidence: Pixel decodes level zero of tiled single-level, mipmap and ripmap parts.
  The published ILM images `Bonita.exr` (mipmap, round down) and `Kapaa.exr` (ripmap,
  round up) match libOpenEXR's level-zero half-float RGB samples byte for byte.
  OpenEXR also exposes separate horizontal and vertical levels and direct reads of tile windows.
  [ILM reference images](https://github.com/AcademySoftwareFoundation/openexr-images/tree/e38ffb0790f62f05a6f083a6fa4cac150b3b7452/MultiResolution)
  [OpenEXR tiled input API](https://github.com/AcademySoftwareFoundation/openexr/blob/main/src/lib/OpenEXR/ImfTiledInputPart.h)
- Next: index selected-level tile coordinates and size rounding, then expose native level,
  tile and region selection through `ImageReader` for one-level, mipmap and ripmap parts.
- Done when: a caller reads only the needed level and tiles, including incomplete edges
  and both rounding modes, with matched reference pixels and bounded allocations.
- Related: std.pixel.image.039, std.pixel.image.019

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

### std.pixel.image.063 — Read and write JPEG XL animation

- Evidence: Pixel reads modular still frames; `ImageReader` already exposes timed image sets
  for other formats. libjxl publishes displayed frame duration and optional composition.
  [libjxl decoder API](https://github.com/libjxl/libjxl/blob/main/lib/include/jxl/decode.h)
- Next: index modular animation frames, references, crops, blend modes and loop counts using
  the existing timed image-set contract. Reuse this timing model for an encoder.
- Done when: independently encoded animations reproduce frame times, loops and alpha across
  sequential and random reads, and native output plays with the same timing in libjxl.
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

### std.pixel.image.065 — Read BigTIFF, separate planes and tiled regions

- Evidence: `Tiff.Decoder.decodePage` reads 8-bit chunky strips and tiles in classic TIFF,
  including the older strip-offset aliases in the published `cramps-tile.tif`. Its pixels
  match libtiff. Regional reads still require uncompressed upright strips. Libtiff also
  handles 64-bit directories and separate planes.
  [Published tiled artwork](https://raw.githubusercontent.com/OpenImageIO/oiio-images/d13e98f92b4e75ae7cd949cc5aa1df219560fb93/libtiffpic/cramps-tile.tif)
  [Libtiff directory reader](https://github.com/vadz/libtiff/blob/master/libtiff/tif_dirread.c)
- Next: add 64-bit offset and count parsing, decode separate planes, and extend the
  region reader to request only the intersecting tiles.
- Done when: independently generated classic and BigTIFF tiled fixtures expose the correct
  dimensions and tile/plane pixels, including 64-bit offsets, short edge tiles and a cropped read.
- Related: std.pixel.image.038, std.pixel.image.039

### std.pixel.image.066 — Support TIFF sample depths and compression beyond baseline strips

- Evidence: the TIFF decoder accepts 8-bit samples with raw, PackBits or LZW compression.
  Libtiff accepts Deflate and JPEG compression and higher bit depths used by scanned
  documents and scientific images.
  [Libtiff directory reader](https://github.com/vadz/libtiff/blob/master/libtiff/tif_dirread.c)
- Next: reuse the existing Deflate and JPEG decoders for supported strip or tile layouts, and
  add 16-bit Gray, RGB and alpha with the correct predictor and byte order. For bilevel fax
  compression, share the portable CCITT decoder with PDF from a common lower-level module.
- Done when: independent Deflate, JPEG, 16-bit predictor and bilevel fixtures decode within
  codec tolerance and the reader reports the unsupported layouts explicitly.
- Related: std.pixel.image.044, std.pixel.image.065

### std.pixel.image.067 — Read PSB and ZIP-compressed Photoshop data

- Evidence: the PSD reader exposes version-1 RGB or grayscale composites in 8-, 16- and
  32-bit samples with raw or PackBits channels. The published 32-bit road photograph
  `psd_rgb_32.psd` matches psd-tools sample for sample. The 8- and 16-bit layer reader
  also accepts ZIP channels, while PSB and ZIP composites remain unsupported.
  [Published 32-bit Photoshop file](https://raw.githubusercontent.com/OpenImageIO/oiio-images/d13e98f92b4e75ae7cd949cc5aa1df219560fb93/psd/psd_rgb_32.psd)
  [ImageMagick PSD reader](https://github.com/ImageMagick/ImageMagick/blob/main/coders/psd.c)
- Next: add PSB field sizes and ZIP/ZIP-prediction channel reconstruction, keeping the
  composite and layer payloads separately addressable.
- Done when: independent PSB and ZIP PSD fixtures expose the reference composite and raster
  layers, with 8- and 16-bit samples and correct bounds around partially clipped layers.
- Related: std.pixel.image.036, std.pixel.image.038

### std.pixel.image.068 — Preserve Photoshop layer masks and color-model information

- Evidence: the layer selector exposes independent 8- and 16-bit rasters. The merged
  8-bit RGB reader removes the white matte when the file marks a composite transparency
  channel, as in the [RetroArch Ozone cursor](https://raw.githubusercontent.com/libretro/retroarch-assets/b44ba03e1b9191d290f5d64ab474e18bc6b261f8/src/ozone/cursor_static_dark.psd).
  Floating-point layers, PSD layer masks, Photoshop color modes beyond RGB/gray, layer blend state and
  effects are outside the current decoder contract. ImageMagick reads opacity masks and
  CMYK layers.
  [ImageMagick PSD reader](https://github.com/ImageMagick/ImageMagick/blob/main/coders/psd.c)
- Next: expose layer visibility, masks and blend information as descriptors, then decode a
  masked RGB layer and an ICC-tagged CMYK composite.
- Done when: an inspector can select a layer or its mask and read original bounds and blend
  state, a tagged CMYK preview matches the reference conversion within tolerance, and
  unsupported effects remain visible as unsupported descriptors.
- Related: std.pixel.image.019, std.pixel.image.067

### std.pixel.image.069 — Expose and select OpenEXR channel groups and samples

- Evidence: Pixel reads the unqualified RGB, RGBA or Y channels of the default view in
  single-part multiview files. On the published photos `LosPadres.exr` and `Fog.exr`, every default-view
  half-float sample matches libOpenEXR. `Pixel.Exr.readWindows` exposes both original windows,
  and the opt-in display projection matches libOpenEXR on Weta Digital's `composited.exr`.
  The default color projection accepts a standard `Z` plane alongside color, as in
  `Spirals.exr`. Named view and AOV selection, typed depth reads, UINT and subsampled
  channels remain unavailable.
  [OpenEXR multiview originals](https://github.com/AcademySoftwareFoundation/openexr-images/tree/e38ffb0790f62f05a6f083a6fa4cac150b3b7452/MultiView)
  [Weta Digital flattened sample](https://github.com/AcademySoftwareFoundation/openexr-images/tree/e38ffb0790f62f05a6f083a6fa4cac150b3b7452/v2/LowResLeftView)
  [OpenEXR header API](https://github.com/AcademySoftwareFoundation/openexr/blob/main/src/lib/OpenEXR/ImfHeader.h)
- Next: publish channel descriptors, including view/layer membership and sampling, then
  read selected floating-point and UINT channels into typed buffers.
- Done when: an EXR with AOV groups and offset data windows returns the requested original
  samples without implicitly mixing groups or clamping values for display.
- Related: std.pixel.001, std.pixel.image.050

### std.pixel.image.070 — Decode remaining production OpenEXR compression methods

- Evidence: the OpenEXR decoder accepts raw, RLE, ZIP and PIZ for flat parts, PXR24 for
  unit-sampled HALF/FLOAT, and B44/B44A for unit-sampled HALF without `pLinear` and
  stored FLOAT planes. ILM's published `Cannon.exr` (B44) and `Spirals.exr` (PXR24)
  match libOpenEXR's decoded color samples. `Spirals.exr` includes edge tiles, a FLOAT
  depth plane, and different data and display windows. B44/B44A with `pLinear` HALF
  channels, DWA and HTJ2K remain unsupported.
  [ILM B44 original](https://raw.githubusercontent.com/AcademySoftwareFoundation/openexr-images/e38ffb0790f62f05a6f083a6fa4cac150b3b7452/ScanLines/Cannon.exr)
  [ILM PXR24 original](https://raw.githubusercontent.com/AcademySoftwareFoundation/openexr-images/e38ffb0790f62f05a6f083a6fa4cac150b3b7452/Tiles/Spirals.exr)
  [OpenEXR header API](https://github.com/AcademySoftwareFoundation/openexr/blob/main/src/lib/OpenEXR/ImfHeader.h)
- Next: cover the B44 linear lookup and survey production artwork for DWA files
  that can isolate reconstruction from image layout.
- Done when: the selected encodings match reference output within codec tolerance for
  scanline and tiled parts, and unsupported encodings remain explicit.
- Related: std.pixel.image.036, std.pixel.image.050, std.pixel.image.069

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

### std.pixel.image.073 — Decode signed BC4/BC5 and expose compressed BC6H texture payloads

- Evidence: the DDS and KTX2 CPU paths reconstruct unsigned and signed BC6H as RGBF16.
  The published DirectX MiniEngine [Atrium lighting cubemap](https://raw.githubusercontent.com/microsoft/DirectX-Graphics-Samples/f07dd946f12850a735847a3eff51e1245a2327aa/MiniEngine/ModelViewer/Textures/Atrium_diffuseIBL.dds)
  has six faces and eight mip levels. Its samples match bcdec, including highlights above 1.
  The compressed upload path accepts unsigned BC4/BC5 and BC7. DirectXTex also decodes
  signed BC4/BC5 and preserves compressed BC6H.
  [DirectXTex](https://github.com/microsoft/DirectXTex/blob/main/README.md)
- Next: add signed normalized BC4/BC5 reconstruction and preserve the original BC6H block
  payload on the compressed texture path when the renderer supports it.
- Done when: signed normal-map fixtures match reference samples including odd edge blocks,
  and BC6H uploads agree with the half-float CPU fallback at the same face and mip level.
- Related: std.pixel.002, std.pixel.image.042

### std.pixel.image.074 — Write indexed PNG with an explicit palette policy

- Evidence: the PNG reader expands palette files, and the still encoder writes grayscale and
  true color with optional alpha. Palette decisions are currently private to other encoders.
  [PNG reference writer](https://github.com/pnggroup/libpng/blob/libpng18/pngwrite.c)
- Next: accept a caller palette or select an exact palette when colors fit, then add a separate
  opt-in quantization mode with explicit alpha handling.
- Done when: low-color fixtures write compact indexed PNGs with exact decoded RGBA, palette
  bit depths are selected correctly, and quantized output meets a declared distortion limit.

### std.pixel.image.075 — Read deep OpenEXR data with bounded sample counts

- Evidence: the OpenEXR parser rejects deep parts. OpenEXR exposes separate deep input with
  per-pixel sample counts and channel samples.
  [OpenEXR deep tiled input API](https://github.com/AcademySoftwareFoundation/openexr/blob/main/src/lib/OpenEXR/ImfDeepTiledInputPart.h)
- Next: specify a typed sample result and optional projection for deep scanline and tiled
  parts, bounding the aggregate count before allocating channel data.
- Done when: a sparse deep fixture preserves the reference channel and depth samples and
  its projection, and a declared count beyond the caller's budget is rejected before allocation.
- Related: std.pixel.image.036, std.pixel.image.050, std.pixel.image.069

### std.pixel.image.076 — Complete JPEG XL modular prediction and sample precision

- Evidence: the still decoder supports local prediction and single-group squeeze, with
  multi-group squeeze, global predicted palettes and floating-point samples unavailable.
  Three predictive modular photo derivatives take 2.94–3.20 ms CPU against libjxl 0.11.1's
  2.28–2.36 ms. [libjxl](https://github.com/libjxl/libjxl/blob/main/README.md)
- Next: cover multi-group color and prediction with independent fixtures, checking current
  modular output precision and costs before extending floating-point support.
- Done when: the added modular transforms and sample variants match the reference and the
  remaining measured time on predictive stills has an explained, isolated cost.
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
