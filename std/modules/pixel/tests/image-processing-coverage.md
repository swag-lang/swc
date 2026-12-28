# Pixel image processing coverage

This inventory tracks native and physical GPU coverage by operation family. The reference is
the documented API generated from Pixel. The existing native implementation is the oracle.
A row remains open until its supported modes, formats, encodings, alpha associations, regions
and destination forms have parity fixtures and a recorded physical GPU run. A mode which
intentionally runs on the host is labeled host. SoftGpu validates SPIR-V behavior and does
not supply physical GPU evidence.

## Image methods

| Public methods | Coverage dimensions and CPU oracle | GPU status and evidence |
| --- | --- | --- |
| `invert` | `src/image/filter/invert.swg` and the eager inversion test. Every packed format, straight and premultiplied alpha, full image, in place. Require exact integer samples, exact alpha, and color tolerance of one binary16 step or absolute 1e-6 in binary32. | GPU supports all ten packed integer formats and all eight float formats for [0, 1] samples with premultiplied colors at most alpha. Float execution requires the strict FP32 device controls. SoftGpu covers odd grids, all 16-bit integer grayscale codes, all 8-bit premultiplied sample/alpha pairs, normalized binary16 edge cases, and invalid float rejection before publication. Vulkan tests check placement, sample parity, metadata and validation or typed capability rejection. Physical run and out-of-range float support remain open. |
| `contrast`, `gamma` | `src/image/filter/contrast.swg`, `gamma.swg` and their eager tests. Cover clamped factors, all byte codes and alpha, other depths and premultiplied inputs. | Straight RGBA8 and BGRA8 use a compute lookup pass and the same table as CPU. Exact SoftGpu parity at seven settings per filter. The hardware test checks all byte values, actual hardware placement and validation. Physical run and remaining formats open. |
| `setAlpha`, `setChannel` | `src/image/filter/setchannel.swg` and the eager channel test. Include all value sources, mask combinations and format-specific mean rounding. | Straight RGBA8 and BGRA8 use a guarded 2D compute pass. SoftGpu checks exact bytes for each value source and channel selection. Physical Vulkan and other formats remain open. |
| `lightness`, `grayscale` | `src/image/filter` and the eager color-adjustment tests. Cover signed offsets, full conversion, fractional blends and alpha. | Lightness, full grayscale and fractional blends on straight RGBA8 and BGRA8 match native bytes on SoftGpu, including odd widths and unmodified alpha. Physical execution and other layouts remain open. |
| `clear`, `colorize`, `fade`, `fill`, `fillGradient`, `fillHsl`, `fillNoise`, `keyOutGround`, `setTransparentColor` | `src/image/filter` and `cases/functional/image/filter`. Include packed and logical pixel paths, transparent alpha, palette and gradient endpoints, noise seeds, full and clipped extents where accepted. Preserve per-operation rounding and unmodified channels. | Open. |
| `convertAlphaTo`, `convertColorEncoding`, `convertedAlphaTo`, `convertedSamplesTo`, `convertedTo`, `convertIccToSrgb`, `convertTo`, `convertToDisplayColors` | `src/image/transform/setalphamode.swg`, `setpixelformat.swg`, `src/image/colorencoding.swg`, `iccconvert.swg`, and `displaycolors.swg`. Cross packed representations and alpha modes. Include ICC input, linear floats and encoded sRGB, clipping, zero alpha and metadata rules. Cover both copied and in-place results. | Open. |
| `crop`, `cropped` | `src/image/transform/crop.swg` and `cases/functional/image/transform/crop.swg`. Verify clamped, clipped, odd, one-pixel and full extents, bottom-up rows, exact regions and metadata for all 18 packed formats. | The GPU shares the packed permutation pass with EXIF orientation. Both copied and in-place variants support a rectangle or four coordinates. The hardware test checks placement and byte parity. Physical run open. |
| `expand`, `expanded`, `flip`, `flipped`, `mirror`, `mirrored`, `oriented`, `rotate`, `rotated` | `src/image/transform` and `cases/functional/image/transform`. Verify raw pixel permutations, bottom-up rows, exact regions and metadata for all coordinate modes. Use documented interpolation tolerance when an operation samples neighbors. | Open. |
| `orient` | `src/image/transform/orient.swg` and the eager orientation tests. All 18 packed formats, EXIF codes 1 to 8, unchanged out-of-range values and swaps of width and height. Preserve packed sample bytes, alpha association and encoding. Reset only the EXIF Orientation field after turning. | GPU permutation runs through ComputeContext. SoftGpu passed exact parity for five dimensions including thin and odd images across all formats. The hardware test checks placement, bytes, geometry and metadata. Physical run and selectable copied form are open. |
| `resize`, `resized`, `resizedInto` | `src/image/transform/resize.swg`. Every mode, identity, odd and thin extents, explicit and aspect-preserving dimensions, differing alpha modes and reused destination storage. Resize tolerance at most one integer unit or 1e-6 for RGBAF32, with exact alpha where the CPU contract requires it. | Nearest runs on the packed compute transfer for all 18 packed formats and is exact on SoftGpu, including a coordinate product beyond 32 bits. Bilinear, bicubic, Gaussian, quadratic, Hermite, Hamming, Catmull-Rom and area use two resident passes with the CPU's ordered weights on straight RGBA8 and BGRA8, normalized straight RGBAF32 and premultiplied RGBAF32 with RGB magnitude up to 65,504. Each mode checks exact alpha, RGB within one byte or 1e-6 for straight floats, bit-exact premultiplied floats and subnormals. Vulkan without strict float32 controls refuses weighted modes. Other formats, wider inputs and qualifying physical-device validation remain open. |
| `cover`, `covered`, `fitInside`, `fittedInside`, `halve`, `halved` | `src/image/transform/resize.swg`, `halfsize.swg`, `fittorect.swg`. Every resize mode, identity, odd and thin extents, clipping and fill, premultiplied alpha, reused destination. Resize tolerance at most one integer unit or 1e-6 for RGBAF32, with exact alpha where the CPU contract requires it. | Open. |
| `applyKernel`, `withKernelApplied`, `mix`, `mixed` | `src/image/filter/applykernel.swg`, `src/image/transform/mix.swg`. All predefined convolution kernels, boundary pixels, composition order, alpha and region overlap. Preserve each rounded result within its stated tolerance. | Open. |
| `histogram` | `src/image/stats/histogram.swg` and `cases/functional/image.stats.histogram.swg`. Compare exact bins, clipped pixel counts and native summaries with whole, clamped and empty regions. | Straight RGBA8 and BGRA8 count in a GPU dispatch with integer atomics. An exhaustive CPU check compares all byte luminance bins, including exact ties. SoftGpu compares all bins and statistics across representative thresholds and regions. Physical run, other formats and selectable incremental `ImageHistogram.add` remain open. |
| `evaluateCropScore`, `inspected`, `sampleRange`, `smartCrop`, `smartCropRect` | `src/image/stats`, `src/image/transform/smartcrop*.swg`. Empty and clipped regions, float and integer samples, histogram masks and repeated accumulations, flat or tied maps, exact bin counts and selected coordinates. | Open. |
| `pixelColor`, `transformPixels`, `visitPixels` | `src/image/image.swg`. Raw and logical samples, storage layout, indexed writes, visitor ordering, side effects and captures. Arbitrary host callbacks remain host. Prove device compatibility before placing any portable callback. | Portable callbacks and batched access open. Single scalar observations use host visibility. |
| `decode`, `encode`, `encodeToBytes`, `fromDataUri`, `load`, `save` | `src/image/decode`, `src/image/encode`, `cases/functional/image`. Separate pixel stages from container parsing, metadata and I/O. Use exact decoded samples for lossless modes and existing fixture tolerances for lossy output. | Pixel stages open by codec and variant. Parsing, stream and file operations are host. |
| `fromTexelReadback` | `src/image/rendertarget.swg` and `cases/functional/image/texelreadback.swg`. Cover image channel encoding, texture formats, row order and pixel conversion. | Open for device conversion and conversion chains. Creation of host storage is host. |
| `aspectRatio`, `canLoad`, `canSave`, `create`, `decodableFormats`, `describe`, `encodableFormats`, `hasDisplayColors`, `isSquare`, `isValid`, `layout`, `opDrop`, `opPostCopy`, `opVisit`, `registerDecoder`, `registerEncoder`, `release`, `setColorEncoding`, `tryDetectFormat` | Geometry, encoding declarations, host allocation and lifetime, codec registry and format detection. Treat pixel copies performed by creation or ownership moves according to the host visibility contract. | Host. |

## Other image entry points

| Public surface | Coverage dimensions and CPU oracle | GPU status and evidence |
| --- | --- | --- |
| `ImageBatch` | `cases/functional/image/imagebatch.swg` checks reusable sequences against the eager CPU references. It covers interleaved byte gamma and crops, nearest and CPU weighted resize, clamped output, metadata ownership and invalid recipes. | Packed crop and nearest, plus straight RGBA8/BGRA8 gamma and terminal histogram, run in one resident batch. SoftGpu verifies exact parity for the supported sequence and actual submission/copy counts. GPU weighted stages, broader formats and hardware validation remain open. |
| `ImageCanvas` and painter effects over an image | `src/image/canvas.swg`, `src/painter`, renderer and parity fixtures. Cover clear, canvas copies, region clipping, target sampling and changes to alpha by effect composition. | Windowless Pixel compute coverage open. Existing GPU rendering parity is separate. |
| `ImageHistogram` and `ImageStatistics` | `src/image/stats/histogram.swg` and `haar.swg`. Cover additive histograms, level ranges, full and quick variants, odd sizes, repeatability and ties. Preserve exact integer counts. | Open. |
| `HdrColor`, `HdrPlanarView`, and `YuvPlanarView` | `src/image/hdrcolor.swg`, `hdrplanar.swg`, `yuvplanar.swg`. Cover chroma layouts, range and transfer selections, odd widths, strides and row subsets. Compare against CPU rounding and gamut bounds. | Windowless processing parity open. Existing painter YUV and HDR shaders are a reference for reusable work. |
| `CompressedTextureSource` and block codecs | `src/image/compressedtexture.swg`, `src/image/encode/textureblocks.*.swg`, `cases/functional/image/blocks`. Cover block shape, format, subresource orientation, dimensions crossing block edges, and exact or lossy fixture limits. | Compute API coverage open. Existing `RenderGpu` block unpacking is a candidate for reuse. |
| `ImageReader`, `ImageFileDecoder`, `ImageFileEncoder`, `IImageDecoder`, `IImageEncoder`, `IImageSetDecoder`, `ImageCodecs` | `src/image/imagereader.swg`, `filecodecs.swg`, codec fixtures. Compare whole image, preview, region, animated disposal, planar output and compression stages. Bounds and preflight apply to malformed data before GPU work. | Open by pixel stage. Format selection, stream mapping, parsing, metadata and lifecycle are host. |

## Resident processing

The crop, nearest resize, gamma and histogram chain keeps intermediate pixels in
device storage. The SoftGpu regression checks one source image upload, four dispatches,
one submission and two final copies for the image and the 5,128-byte counters. Both copies
land in one readback buffer which the host maps once. The gamma table and integer histogram state are
separate small uploads. An empty clipped histogram region needs no counters or histogram
copy. The hardware integration case checks the same outputs and the Vulkan validation layer.

## Check for newly exposed Image methods

Generate the Pixel API into a scratch directory and run the inventory check against that page.

```text
python tools/tool.py docs --workspace std --workspace-module pixel --doc-output-dir /tmp/pixel-api
python std/modules/pixel/tests/check-image-processing-coverage.py /tmp/pixel-api/std.pixel.html
```

Record new overloads, modes and formats in the relevant row when changing an existing method.
This check verifies documented method names. Parity and placement tests verify execution.
