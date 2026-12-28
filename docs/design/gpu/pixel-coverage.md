# Pixel processing coverage

This matrix records the CPU behavior to preserve and the fixtures to use when adding windowless
device execution. Each row is open for physical GPU execution. Close a row after the native CPU
and physical device results agree, Auto passes with Vulkan unavailable, and a trace identifies the
actual backend for each stage. Record device, kernel, transfers, submissions and waits with that
trace. Use SoftGpu and lavapipe for additional comparisons.

Check the `Image` names and overload counts against the generated API after a public API change.
Windows-only entries participate when the generated API includes them.

```sh
python tools/tool.py docs --workspace std --workspace-module pixel --doc-output-dir /path/to/pixel-api
python tools/std/gpu/pixel-coverage.py /path/to/pixel-api/std.pixel.html
```

Pass `--os windows` when checking a Windows API page generated on Linux.

An `Image` uses tightly packed, bottom-up rows. Packed formats are BGR8, BGRA8, RGB8, RGBA8,
Gray8, GrayAlpha8, Gray16, GrayAlpha16, GrayF16, GrayAlphaF16, GrayF32, GrayAlphaF32, RGB16,
RGBA16, RGBF16, RGBAF16, RGBF32 and RGBAF32. Alpha is straight or premultiplied where stored.
Color encoding is Unspecified or sRGB, with Linear available on floating-point formats. Include
zero alpha and HDR samples outside [0, 1] where allowed. Planar layouts and texture readback have
their own stride contracts.

## Eager image operations

CPU fixture paths below are relative to `std/modules/pixel/tests/cases/functional/`. A fixture can
cover a subset of its row. The comparison column defines what to verify when extending coverage.

| Operation and mode | Formats, alpha and encoding | Region and destination | CPU fixture and comparison |
| --- | --- | --- | --- |
| `Image.invert` | All packed formats and their valid alpha and encoding combinations | Whole image in place, including the empty image | `image/filter/invert.formats.swg` checks `maximum - sample` on straight integer color and `alpha - sample` on premultiplied storage. Floating samples use 1 as the straight maximum. Compare integer and half samples exactly, f32 color within 1e-6 and f32 alpha by bits. Preserve metadata, encoding, association and geometry. `image.simd.tail.swg` adds straight byte widths around vector boundaries. |
| `Image.fill`, `Image.fillGradient` (2 overloads) with two or four corners, `Image.fillHsl` with each `FillHslType`, `Image.clear` | All packed formats, including color arguments in linear images | Whole image in place, gradient corners and interior coordinates | `image/filter/fill.swg`, `fillgradient.swg`, `fillhsl.swg` in the same directory. Check direct fill samples, interpolation, alpha and bottom-up row orientation. |
| `Image.colorize`, `Image.contrast`, `Image.fade`, `Image.gamma`, `Image.grayscale`, `Image.lightness` | All packed formats, both alpha modes where stored, byte and logical-sample paths | Whole image in place | The matching `image/filter/` cases and `image.format.swg`. Compare stored samples, neutral settings, clamp and rounding boundaries, and retained alpha. |
| `Image.fillNoise` | All packed formats and generator configurations supported by `Noise.FastNoise` | Whole image in place | `image/filter/noise.swg`. Fix the seed and compare samples and the map from coordinates to generator input. |
| `Image.keyOutGround`, `Image.setAlpha`, `Image.setChannel`, `Image.setTransparentColor` | All packed formats, channel masks and value modes, including formats without alpha and premultiplied images | Whole image in place | The matching `image/filter/` cases. Check zero and partial coverage, missing channels, exact alpha, and conversion to straight alpha where specified. |
| `Image.convertAlphaTo`, `Image.convertedAlphaTo` | Alpha-bearing packed formats, both associations and all valid encodings. Include no-alpha calls. | Whole image in place or returned copy | `image.format.swg`. Compare stored samples at zero, partial and full alpha with the input intact for the copy. |
| `Image.convertTo`, `Image.convertedTo`, `Image.convertedSamplesTo` | Every packed input and output class, both associations, linear-to-integer encoding and raw conversion | Whole image in place or returned copy | `image.format.swg`, `image/colorencoding.swg`, `image/transform/setpixelformat.swg`. Compare ordering, gray weighting, alpha, clipping, rounding and encoding. |
| `Image.convertColorEncoding`, `Image.convertIccToSrgb`, `Image.convertToDisplayColors`, `Image.hasDisplayColors` | Supported packed inputs, grayscale and RGB ICC profiles, straight and premultiplied alpha, linear and encoded inputs | Whole image in place or predicate | `image/colorencoding.swg`, `image.icc.swg`, `image.displaycolors.swg`. Keep declared sample ranges, transfer curves, profile behavior, alpha and metadata. |
| `Image.resize`, `Image.resized`, `Image.resizedInto` | All packed formats and valid alpha and encoding. Nearest, Bilinear, Bicubic, Gaussian, Quadratic, Hermite, Hamming, CatmullRom and Area. | Whole image in place, returned copy or reusable destination, including a zero requested dimension | `image/transform/resize.swg`. Exact nearest copies and sizes, filtered integer error at most one sample unit and RGBAF32 error at most 1e-6. Check alpha, aspect rounding, one-pixel sides and non-aliasing. |
| `Image.crop` (2 overloads) and `Image.cropped` (2 overloads) with coordinates or rectangle, `Image.expand`, `Image.expanded` | All packed formats and valid alpha and encoding | Top-left region, in place or returned copy. Include out-of-bounds clipping, signed margins and new border color. | `image/transform/crop.swg`, `image/transform/expand.swg`. Compare exact copied samples, dimensions, and fill on new borders. |
| `Image.flip`, `Image.flipped`, `Image.mirror`, `Image.mirrored`, `Image.rotate`, `Image.rotated`, `Image.orient`, `Image.oriented` | All packed formats, unchanged stored alpha and encoding, every rotation and EXIF orientation | Whole image in place or returned copy | `image/transform/flip.swg`, `mirror.swg`, `turn.swg`, `transform.swg` in the same directory. Compare exact permutations and orientation metadata. |
| `Image.halve`, `Image.halved`, `Image.fitInside`, `Image.fittedInside`, `Image.cover`, `Image.covered` | All packed formats and valid alpha and encoding. Fit and cover accept the resize modes. | Whole image in place or returned copy, including odd sizes and aspect-ratio adjustments | `image/transform/halfsize.swg`, `image/transform/fittorect.swg`. Check odd edges, alpha weighting, size and the applicable resize error bounds. |
| `Image.mix`, `Image.mixed` in Copy and SourceOver modes | Packed source and destination pairs. SourceOver requires a source with alpha. | Clipped bottom-left placement, in place or returned copy | `image/transform/mix.swg`. Compare raw copies on equal layouts and logical alpha compositing on mixed layouts. |
| `Image.applyKernel`, `Image.withKernelApplied` | All packed formats, all predefined kernels and valid custom kernels. Positive and signed coefficients use different alpha paths. | Whole image with clamped neighborhoods, in place or returned copy | `image/filter/applykernel.swg`. Compare the scalar stencil at corners and edges, divisor, signed clipping, and alpha. |
| `Image.pixelColor`, `Image.opVisit`, `Image.visitPixels`, `Image.transformPixels` | Stored bytes for iteration and callback operations. Straight 8-bit result for `pixelColor`, with linear display conversion. | Clamped coordinates or visited buffer indices. `visitPixels` supports a positive stride, `transformPixels` gives one writable pixel per invocation. | `image.visitpixels.swg`, `image.format.swg`, `image/colorencoding.swg`. Compare coordinate mapping, exact visits, per-pixel isolation and color conversion. Record which callback bodies can run on a device. |

## Statistics and content-aware transforms

| Operation and mode | Formats, alpha and encoding | Region and destination | CPU fixture and comparison |
| --- | --- | --- | --- |
| `Image.sampleRange`, `Image.histogram`, `ImageHistogram.add` | Packed formats, selected channels, float sample range, clipping thresholds and alpha | Whole image or clipped region, returned values or existing histogram | `image.stats.histogram.swg`. Exact bins, overflow behavior, range extrema and consistent clipping threshold decisions. |
| `Image.inspected` | Packed images, every rendition and clipping option, including linear and transparent samples | Whole image to new display image | `image.stats.histogram.swg`, `image/colorencoding.swg`. Compare displayed channels and clipping marks for each rendition. |
| `ImageStatistics.extractHaarFeatures`, `compareHaarCoefficients`, `haarCompareTo` and their `quick` variants | Supported packed source and grayscale working image | Whole-image samples or coefficient arrays to features or similarity values | `image.stats.haar.swg`. Compare coefficient order, pass normalization and final distances. |
| `Image.smartCropRect` with Attention, Entropy, Center or None, `Image.evaluateCropScore`, `Image.smartCrop` | Packed sources, alpha in analysis, declared options and aspect ratios | Full-image analysis, candidate rectangle, or in-place crop | `image/transform/smartcrop.swg`. Compare chosen bounds, ties, map scores and clipped results. |

## Image boundaries and multi-stage work

| Operation and mode | Formats, alpha and encoding | Region and destination | CPU fixture and comparison |
| --- | --- | --- | --- |
| `YuvPlanarView.convertToRgb`, `convertToImage`, `convertRowsToRgb` | Yuv420, Yuv422 and Yuv444 with their row strides and color conversion rules | Whole frame or half-open row range into an image | `yuv.parallel.swg`. Check odd chroma edges, padded rows, exact selected ranges and untouched rows outside the range. |
| `HdrPlanarView.convertToLinear`, `HdrDisplay.convertToPlanes`, `convertToImage`, `HdrColor` conversion and row writes | Coded planes at supported depths, transfer functions and primaries, including linear floating and encoded display outputs | Whole frame or one row into an image or caller planes | `hdrplanar.swg`, `image.hdr.swg`, `image/colorencoding.swg`. Check sample ranges, matrix and transfer rounding, plane strides and untouched padding. |
| `PackedPixel.swapRedBlue24Row`, `restoreHorizontalDeltasInPlace` | 24-bit rows or supported packed pixel byte strides | One row into a destination or in place | `image.simd.tail.swg`, `image/png/png.swg`. Compare exact packed bytes, tails, invalid lengths and overlap rules. |
| `Image.fromTexelReadback`, `CompressedTextureSource.decode`, `turnTopDown`, `encode`, `encodeBc1`, `encodeNormalPlanes` | Supported texel and block layouts, channel maps, alpha and encoding | Whole texture, block-edge extents, padded readback rows and orientation | `image/texelreadback.swg`, `image/blocks/`, `image/dds/`, `image/ktx2/`. Check exact layout and row mapping, and use each block format's decoded error bounds. |
| `ImageCanvas.create` by size or source image, `clear`, `toImage`, painter compositing and backdrop effects | Canvas-compatible color and texture formats, image alpha, blend and effect modes | Canvas and effect regions into a canvas or image, with clipped bounds | `image.canvas.swg`, `render/`, integration `backdropeffect.gpu.swg` and painter parity cases. Match CPU images before counting a renderer-backed effect as windowless compute. |
| Codec pixel stages reached through `Image.decode` (2 overloads), `Image.load`, `Image.fromDataUri`, `Image.encode`, `Image.encodeToBytes`, `Image.save`, `ImageReader.read`, `readRegion`, `readPreview`, `readCompressedTexture` and file-codec entry points | Each codec's supported gray, indexed, planar, RGB, alpha, HDR and block representations | Whole raster, cropped or sampled region, frame rectangles, rows and tiles | Image fixtures by codec. Compare predictor and color transforms, reconstruction, frame composition, resampling, quantization and oriented output. Use bit-exact lossless fixtures and codec-specific lossy bounds. |
| Resident crop, resize, invert, convolution and histogram, including shared branch output | Packed inputs, exact integer samples or operation-specific floating tolerance | Tiles with halos into staged results and reused destinations | Use the eager CPU chain as oracle. Check one final publication, intermediate reuse, bounded memory, host edits and dependency-only waits. |

Geometry and lifetime operations `Image.describe`, `Image.create`, `Image.layout`, `Image.isValid`,
`Image.aspectRatio`, `Image.isSquare`, `Image.release`, `Image.opDrop`, `Image.opPostCopy` and
metadata-only `Image.setColorEncoding` keep their host contracts. The same applies to codec enquiries
`Image.canLoad`, `Image.canSave`, `Image.tryDetectFormat`, `Image.decodableFormats` and
`Image.encodableFormats`, registration using `Image.registerDecoder` (2 overloads) or
`Image.registerEncoder` (2 overloads), and native handles from `Image.toHicon` (Windows) and
`Image.from` (2 overloads, Windows). I/O, container parsing, metadata access and explicit texture
upload keep their host or device boundaries.
