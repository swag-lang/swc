# Images and codecs

[[Pixel.Image]] is the center of the CPU image API. It owns its storage and carries
the geometry and [[Pixel.PixelFormat]] needed to interpret every row.

## Choose where image processing runs

An image can use a compute device independently of the renderer and window system.
The eager `image.invert()` runs on the CPU. The fallible overload of [[Pixel.Image.invert]]
takes a [[Swag.ComputePlacement]] and returns the placement used. Auto currently uses the
same CPU implementation. A forced GPU call supports all packed integer formats with exact
results. It also supports binary16 and binary32 formats with finite samples in [0, 1] and
premultiplied colors at most their alpha. Float GPU inversion requires strict 32-bit shader
controls. Alpha is preserved bit for bit. Color samples can differ from the CPU by one
binary16 step or an absolute 1e-6 in binary32.

```swag
using Pixel

var image = Image.create(320, 180, .RGBA8)
image.fill(Color.fromRgb(24, 32, 48))
let placement = try image.invert(.Auto)
```

With `.Gpu`, the operation can borrow an open [[Gpu.VulkanDevice]] or open one for the call.
It requires a hardware compute device. If the device is unavailable or the operation fails,
the image keeps its input pixels.

[[Pixel.Image.gamma]], [[Pixel.Image.contrast]], [[Pixel.Image.lightness]] and [[Pixel.Image.fade]]
accept GPU placement in every straight packed integer layout. The table maps preserve the
native rounding and alpha. Fade can use a separate curve for each color channel.

[[Pixel.Image.setAlpha]] and [[Pixel.Image.setChannel]] accept the same placement. Straight RGBF16,
RGBAF16, RGBF32 and RGBAF32 support Color and Alpha channel sources on GPU. Binary16 NaNs
follow the native rounding, and binary32 writes preserve stored sample bits. Premultiplied RGBA8,
BGRA8 and GrayAlpha8 can replace alpha on GPU using native rounding for the associated colors.
Premultiplied RGBA16 and GrayAlpha16 also replace alpha exactly on devices with strict float32
controls. A zero old alpha clears hidden color during reassociation.
GPU channel edits support straight RGB, BGR, RGBA and BGRA byte layouts and straight
RGB16 and RGBA16. Straight GrayAlpha8 and GrayAlpha16 support alpha writes. These paths preserve
unselected samples and use the native rounding for channel means.

[[Pixel.Image.applyKernel]] and [[Pixel.Image.withKernelApplied]] support the predefined
3-by-3 and 5-by-5 kernels on straight RGB8, BGR8, RGBA8 and BGRA8. They repeat the nearest
pixel at the border and preserve center alpha. RGB8, BGR8 and signed or unnormalized kernels
match the CPU exactly. Nonnegative normalized kernels with alpha weight colors by source alpha
and stay within one color byte of the CPU. A fully transparent neighborhood keeps its center color.

[[Pixel.Image.mix]] and [[Pixel.Image.mixed]] support Copy and SourceOver on straight RGBA8
and BGRA8, including when the images use different byte orders. Copy also accepts any matching
packed format and alpha association. The GPU uses the native bottom-left placement and clipping.
Copy and pixels outside the region match exactly. SourceOver matches CPU alpha exactly and stays within one color
sample unit of the CPU.

[[Pixel.Image.colorize]] uses the same hue and saturation palette and byte rounding on
both processors for straight RGBA8 and BGRA8. Finite hue, saturation and strength values
are clamped to [0, 1]. Both full and fractional strengths preserve alpha exactly.

[[Pixel.Image.keyOutGround]] supports straight RGBA8 and BGRA8 on the GPU. It projects
each source color onto the declared ground-to-foreground axis and multiplies that
coverage by the source alpha. The GPU uses native alpha cutoffs to match the CPU's
byte rounding exactly.

[[Pixel.Image.setTransparentColor]] supports RGBA8, BGRA8 and GrayAlpha8 in either alpha
association, plus straight GrayAlpha16, RGBA16, RGBAF16 and RGBAF32. It performs native
unassociation when needed and assigns the new color to zero-alpha pixels with exact bytes.

[[Pixel.Image.fillGradient]] supports horizontal GPU gradients in every packed format by
repeating one native row. Four-corner gradients on straight RGBA8 and BGRA8 use strict
32-bit interpolation when the device supports it. Other compute devices can use the
same exact colors from a palette when the palette and its column indices fit within
8 MiB and half the output size. The four corners follow the same picture coordinates
as the eager call.

[[Pixel.Image.fillHsl]] supports the six one-axis modes on every packed format, plus
the GreenBlue, RedBlue and RedGreen planes on non-grayscale packed formats. The GPU
assembles native row and column samples to preserve byte rounding, orientation and
full opacity.

[[Pixel.Image.convertTo]], [[Pixel.Image.convertedTo]] and [[Pixel.Image.convertedSamplesTo]]
support GPU conversion between straight RGB8, BGR8, RGBA8, BGRA8, Gray8 and GrayAlpha8.
The GPU also supports premultiplied channel changes, gray replication and alpha removal
to RGB. These paths preserve the CPU's byte rounding and color encoding.
Straight RGB and RGBA can also convert between 8- and 16-bit integer storage. Straight gray can
convert to 8- or 16-bit gray or RGB. These paths preserve alpha insertion and exact integer
rounding. Straight RGB to gray involving a 16-bit layout needs strict binary32 controls.
Premultiplied RGB reduction to gray uses CPU placement.

[[Pixel.Image.grayscale]] supports full conversion and fractional blends on straight RGB8, BGR8,
RGBA8 and BGRA8 with native byte weights and rounding. Straight RGB16 and RGBA16 use native
luminance and rounding on a device with strict float32 controls. Premultiplied RGBA8,
BGRA8, RGBA16, GrayAlpha8 and GrayAlpha16 use the same controls for nonzero blends and match
native sample codes. Straight RGBF32
and RGBAF32 also match native values for finite color samples in [-1, 1]. Their nonzero blends
require strict float32 controls and retain the original alpha bits. Straight Gray and GrayAlpha
at either integer depth retain their existing pixels. [[Pixel.Image.convertAlphaTo]]
and [[Pixel.Image.convertedAlphaTo]] change alpha association on RGBA8, BGRA8 and GrayAlpha8
with the native byte rounding. RGBA16 and GrayAlpha16 also support both directions with
strict float32 controls. These conversions preserve the raw alpha code and the metadata.

[[Pixel.Image.fill]] and [[Pixel.Image.clear]] also accept placement for all packed image
formats. Their GPU path uses the original color encoding and writes the new samples without
uploading the existing image.

The fallible overload of [[Pixel.Image.orient]] also accepts the placement. It can apply any
EXIF orientation to packed images on the GPU, including the formats that store individual
pixels in one, two or three bytes. It preserves the encoded samples and updates dimensions
and EXIF Orientation in the same way as the eager operation. The copied form
[[Pixel.Image.oriented]] accepts placement too. [[Pixel.Image.flip]], [[Pixel.Image.mirror]],
[[Pixel.Image.rotate]] and their copied forms use the same packed permutation and retain EXIF metadata.

The fallible overloads of [[Pixel.Image.crop]] and [[Pixel.Image.cropped]] take the same
placement policy. They use the same clamped rectangle on both processors. The copied form
returns the image and the placement used. Cropping preserves the encoded samples and metadata.

The fallible overload of [[Pixel.Image.histogram]] returns the histogram and the placement used.
The forced GPU path counts straight packed integer formats with the same luma bins, clipping
thresholds and clamped regions as the eager CPU path. RGB16 and RGBA16 require a device with
strict float32 controls. A cancelled GPU call returns an error before publishing counts.

The fallible [[Pixel.Image.resize]], [[Pixel.Image.resized]] and [[Pixel.Image.resizedInto]]
overloads support forced GPU placement. A zero width or height derives that dimension from
the source aspect ratio. Nearest preserves all packed source bytes. Weighted modes support
straight RGBA8 and BGRA8, GrayF32, RGBF32 and RGBAF32. GrayF32 and RGBF32 use the same
accumulation as the CPU for samples in [-1, 1]. GrayF32 also rounds the luminance after each
pass, matching the native stored value. RGBAF32 alpha lies in [0, 1], and straight RGB lies
in [-1, 1].
Premultiplied float RGB may range from -65,504 to 65,504 and is filtered in its stored
association. The GPU uses the CPU weights and rounding order and requires strict 32-bit
floating-point controls. Unsupported formats or capabilities give an error. Cpu and Auto retain
the native resize modes and format support. [[Pixel.Image.fitInside]] and
[[Pixel.Image.fittedInside]] select a supported resize mode. [[Pixel.Image.cover]] and
[[Pixel.Image.covered]] support GPU nearest sampling with the resized intermediate on the device
and weighted modes that compute only the final box.

[[Pixel.Image.applyKernel]] supports predefined kernels on straight Gray8, Gray16, GrayAlpha8
and GrayAlpha16 with strict float32 controls. The device uses native rounding, retains the
center alpha and preserves the allocation for in-place calls.

[[Pixel.Image.expand]] and [[Pixel.Image.expanded]] can change any packed image's margins
on the GPU. They use the eager fill color encoding and preserve every retained sample
exactly. Negative margins trim the corresponding edges. If the margins remove every
source pixel, the result consists of the fill color.

[[Pixel.Image.halve]] and [[Pixel.Image.halved]] support GPU 2-by-2 box filtering on every
packed 8-bit and 16-bit integer layout. The filter uses complete boxes starting at the
bottom-left pixel. RGB8, BGR8 and premultiplied RGBA8/BGRA8 match the CPU exactly. Straight
samples weight colors by alpha. Quantization differences are bounded to one stored sample unit.
RGB and RGBA in F16 and F32 use strict float32 controls and keep the native operation order.
The GPU checks finite samples from complete boxes, magnitudes up to a quarter of the largest
finite F32 value, and straight alpha in [0, 1] before publishing.

Use [[Pixel.ImageBatch]] to record a sequence and run it against an image. The batch borrows its
input while it runs and owns no device. Gpu placement keeps crops, resize, color adjustments,
convolution and a terminal histogram resident until the result is needed. Crop and nearest resize
accept packed images. The other GPU stages use straight RGBA8 or BGRA8, and weighted resize
requires strict float32 controls. A forced GPU batch checks its steps before opening a device. GPU permutations and nearest resize use two
buffers sized for the largest alternate stage. Auto uses the CPU without a profile. A caller
can provide a measured `Swag.ComputeProfile` to let the batch consider GPU execution and an
`ImageBatchTrace` to inspect the actual choice, transfers, passes and waits.

`batch.grayscale(factor)` blends straight RGBA8 or BGRA8 toward grayscale on the GPU with the
same byte results as `Image.grayscale`. It uses the intermediate image already on the device.

```swag
using Pixel

var batch: ImageBatch
batch.crop(2, 1, 12, 7)
batch.resize(19, 11)
batch.gamma(2.2)
let result = try batch.runWithHistogram(ref image)
```

Use `batch.runTiled(ref image, budgetBytes: 64 * 1024, placement: .Gpu)` for a local
sequence of gamma, contrast and inversion on straight RGBA8 or BGRA8. It applies the composed
table with the same three reusable upload, storage and readback buffers per tile. The budget counts
these buffers and the lookup table. The returned host image is published after all tiles complete.
Auto with a profile includes each tile submission in its estimate and can restart from the source
on CPU after a GPU failure. The trace reports tile count and peak requested tile buffer bytes.

The headless `pixel-compute-batch.swgs` example runs this sequence with an explicit placement
policy and checks it against native processing. Run it in Auto or require compatible hardware.

```text
python tools/tool.py scripts run pixel-compute-batch -bc release
python tools/tool.py scripts run pixel-compute-batch -bc release --run-arg gpu
```

[[Pixel.Image.sampleRange]] can reduce a region of a packed floating-point image on the GPU with
either alpha association. The two finite extrema include the nominal interval. For premultiplied
images the GPU removes alpha weighting with the same binary32 rounding as the CPU.

[[Pixel.Image.inspected]] can render RGBA8 and BGRA8 on the GPU in channel, composite and opaque
views with either alpha association. Other packed integer layouts support those views with straight
alpha. GrayAlpha8 also supports premultiplied samples. Luminance works with byte RGB/RGBA when
clipping marks are disabled and with integer gray formats with or without marks.
Straight packed F16 and F32 images support the channel, composite and opaque views. Clipping is decided in the original sample domain before
linear light is shown in sRGB. CPU and GPU agree on all returned bytes, including how undefined
samples and infinities are displayed. [[Pixel.ImageHistogram.add]] accepts placement when
accumulating regions of the same straight packed integer formats supported by the histogram overload.

[[Pixel.YuvPlanarView.convertToRgb]] and [[Pixel.YuvPlanarView.convertToImage]] use the same
fixed-point matrix and chroma interpolation on CPU and GPU. A GPU call keeps the input planes
read-only and returns only the completed packed image.

`ImageStatistics.extractHaarFeatures` accepts a processor choice for straight RGBA8 and BGRA8.
A GPU with strict float32 controls resamples a grayscale thumbnail, decomposes its bands in one
submission, and reads only the final coefficients. Cpu and Auto use the native path.

`Image.smartCropRect` accepts a processor choice for Entropy and Attention. A hardware GPU can
count the Entropy candidate strip histograms or blur the Attention map, with strict float32
controls required for the blur. The host prepares the thumbnail and applies the original score and
tie rules. Center and None use geometric placement without opening a device.

Use `first.runPair(ref image, ref second, .Gpu)` to run two independent batches on one source.
The GPU uploads the source once, reuses temporary buffers across branches and returns both output
images after one submission and wait. Auto uses the combined workload when a measured profile
is supplied. If that device attempt fails, both branches restart from the original source on CPU.

Use `ImageGraph.mix(base, overlay, x, y).run(ref image, .Auto)` to run two batches and copy
the overlay result onto the base. Set `mode: .SourceOver` to blend RGBA8 or BGRA8
with exact alpha and at most one unit of color error on GPU. Both images must use the same
alpha association, either straight or premultiplied. The graph owns both recipes.
Its GPU branches share the input, keep intermediate pixels on device and download only the
joined image. Supply `shared: prefix` to run a batch once before both branches, for example
when both paths need the same blurred crop. Auto can run the entire graph on CPU.

The processor overload of `Image.convertColorEncoding` converts straight GrayF16, GrayAlphaF16,
RGBF16 and RGBAF16 between linear light and sRGB. GPU transfer preserves the native result for
every binary16 encoding, including exceptional values and alpha. Auto and changes to the encoding
label alone use the CPU.

`HdrColor.convert` can convert integer grayscale PQ and HLG to exact linear binary16 with a GPU
lookup. PQ RGB and BGR use the same native transfer values and color matrix with strict
float32 controls. The source metadata is retained. Auto and Cpu run the full native conversion.

An explicit processor choice on `Image.convertIccToSrgb` and `Image.convertToDisplayColors`
can apply a grayscale ICC profile to straight Gray8, GrayAlpha8, Gray16 and GrayAlpha16.
The CPU prepares the native transfer table. The GPU applies the table to the grayscale samples
and preserves every alpha sample. Pixel and metadata changes publish together when the image is ready.
Auto and Cpu use the native path.

## Load, transform, save

Set `DecodeOptions.orientationPlacement` to select the processor for turning decoded TIFF and
JPEG XL frames upright. The default runs on CPU. `.Gpu` uses the packed permutation after the
codec has validated and decoded the frame. Metadata-only reads, frames already upright and
native TIFF region decoding do not start a GPU operation.

Set `DecodeOptions.yuvPlacement` to select the processor for DDS YUY2/UYVY, standard
eight-bit JPEG YCbCr and WebP VP8 pixel conversion in `Image.decode` and `ImageReader`.
DDS validates and
unpacks rows on the CPU. JPEG decodes entropy and applies the inverse DCT on the CPU.
The GPU expands JPEG chroma with native nearest sampling and writes byte-exact BGR8.
Grayscale, raw RGB samples, CMYK, lossless and higher-depth JPEG, and the dedicated reduced
preview decoder use their CPU paths. WebP reconstructs and filters VP8 planes on the CPU.
The GPU converts a still picture or animation frame to exact RGBA8 and copies decoded alpha.
Animation composition, VP8L output and dedicated reduced previews use the CPU. `.Auto` and
`.Cpu` work without a graphics driver. `.Gpu` requires hardware when the conversion runs.

Set `DecodeOptions.palettePlacement` to choose the processor for turning PNG and APNG
palette indices into RGB8 or RGBA8. The GPU can unpack noninterlaced one-, two- and
four-bit rows before mapping their indices. The CPU unfilters and validates each row
and prepares the Adam7 layout. Metadata-only reads need no device.

Set `DecodeOptions.samplePlacement` for expansion of noninterlaced packed grayscale,
conversion of 16-bit byte order, and grayscale or RGB transparency keys. Keyed conversion
preserves native samples and uses the complete 16-bit key where present. The CPU
validates and unfilters the scanlines and expands packed Adam7 samples before scattering
their rows. `.Gpu` requires hardware when a conversion runs. `.Auto` and `.Cpu` also work
without a driver.

Set `DecodeOptions.blockPlacement` to expand unsigned BC1 through BC5 and BC7 blocks in
DDS, KTX, KTX2 and PVR textures to RGBA8 on a hardware GPU. `Image.decode`, `ImageReader` and
`Ktx2Levels.decodeLevel` accept it and preserve the CPU decoder's bytes, including clipped
edge blocks, row orientation and alpha association. Use
`CompressedTextureSource.decode(.Gpu)` for owned unsigned BC1 through BC5, BC6H, BC7,
ETC2 RGB/RGBA or ASTC 4 × 4 LDR blocks.
Signed BC4 and BC5 in DDS, KTX and KTX2 expand to GrayF16 and RGBF16 respectively.
Signed and unsigned BC6H retain linear RGBF16 output and its exact HDR sample bits.
Unsigned EAC R11 and RG11 in KTX, KTX2 and PVR expand to Gray16 and RGB16. Signed
EAC in KTX and KTX2 expands to GrayF16 and RGBF16. ETC1-compatible RGB, ETC2 RGB,
ETC2 punch-through and ETC2 RGBA in the containers that store them expand to RGBA8.
First-generation PVRTC at two or four bits per pixel expands to RGBA8 in KTX and PVR,
including wrapped neighboring blocks in textures whose dimensions are powers of two.
ASTC parses and unpacks block weights, partitions and endpoints on the CPU.
The selected GPU synthesizes RGBA8 for LDR or RGBAF16 for HDR, including linear and
logarithmic channels with the native interpolation and packing rules. KTX2 UASTC LDR
uses the exact CPU transcode to ASTC before GPU synthesis. KTX2 BasisLZ decodes
ETC1S codebooks and slices on the CPU. The GPU gathers RGBA8 from the native RGB
palette and the alpha slice’s green channel. Direct decoding, reader frames and
separately loaded levels keep the same RGBA8 samples and alpha association.
These conversions preserve the native decoder's exact sample bits.
`.Auto` and `.Cpu` use the native decoder and work without a graphics driver.
Metadata reads, compressed payload reads and KTX2 supercompression run on the CPU.
Forcing block expansion on other compressed formats in these APIs returns a typed error.

The filename extension selects the decoder or encoder. Built-in decoding covers BMP,
DDS, EXR, GIF, ICO, JPEG, KTX2, PNG, PSD, QOI, TGA, TIFF, WebP, and camera RAW
previews. PSD and camera RAW have no built-in encoders.
Image codecs are implemented in Swag. External codecs serve as test and benchmark references.
The lossless WebP encoder accepts Gray8 and GrayAlpha8 directly, including exact alpha.
[[Pixel.Webp.EncodeOptions]] also selects lossy VP8 for RGB8, BGR8, RGBA8,
BGRA8, Gray8, and GrayAlpha8, with 4:2:0 chroma and quality from 0 to 100.
VP8 output stores the alpha samples exactly. The default writes lossless VP8L.
In lossless mode, `compactLossless` can select an adaptive packet for RGB8 or
BGR8 images of at least 262,144 pixels. It selects the packet only when it
reduces the file size. Encoding takes longer, and decoding time depends on
how well the adaptive codes match the image.
Still WebP encoding also copies the first `ICC`, `Exif`, and `XMP` metadata
records into their RIFF chunks; other metadata records are ignored. ICC precedes
the image chunks, while `Exif` and `XMP` follow them.
In lossy mode, `compactLossy` evaluates a second coefficient-probability model
and keeps its VP8 stream only when the complete file is smaller. It costs an
extra encode pass and preserves the same decoded pixels.
`adaptiveLossyPrediction` compares all ten VP8 predictors for 4×4 luma blocks
and keeps its VP8 stream only when the complete file is smaller. It can take several
times as long to encode, and the selected stream can decode to different pixels than
default VP8 encoding.

The TIFF decoder reads strips, tiles and separate planes in classic TIFF and BigTIFF. It accepts
bilevel to 16-bit unsigned integers and 16-, 24-, 32- and 64-bit floating point samples, in grayscale,
palette, RGB, CMYK, YCbCr and Lab. Blocks can use CCITT fax, LZW, PackBits, Deflate, LZMA,
Zstandard, LERC, JPEG, JPEG 2000 or WebP compression. Missing samples of a LERC block become
transparent, or not a number in a floating-point image without alpha. Signed integers and unsigned integers of 24, 32 or
64 bits become full floats: grayscale samples, such as elevations, keep their value, and RGB and alpha
samples are divided by their largest value.

SGI LogLuv pages become linear RGB floats with Rec. 709 primaries, and LogL pages become luminance
floats. The 4-bit ThunderScan and 2-bit NeXT grayscale compressions are read as well.

FITS images and grayscale TIFF measurements often lie far outside the displayable range.
[[Pixel.DecodeOptions.useDisplayRange]] maps them to it, leaving aside the missing value that a TIFF
page declares, and [[Pixel.readDisplayRange]] returns the original bounds.
The TIFF encoder writes every packed [[Pixel.PixelFormat]] at its own depth, with the first `ICC`
metadata record. [[Pixel.Tiff.EncodeOptions]] selects no compression, PackBits, LZW or Deflate.

The OpenEXR encoder keeps full-float samples and writes every other format as half floats.
[[Pixel.Exr.EncodeOptions]] selects its compression, which is off by default. `Rle`, `Zips`, `Zip`,
`Piz` and `Zstd` are lossless. `Pxr24` rounds full floats to 24 bits, and `B44` and `B44A` store half
floats at a fixed rate with a small loss. `Dwaa` and `Dwab` make the smallest files: they round the
frequencies of color channels, by an amount that `dwaLevel` sets, and keep alpha and other channels exact.

The BMP decoder also accepts packed `.dib` bitmaps. The JPEG decoder accepts `.jpe`,
`.jfif`, `.jif`, `.jfi`, and `.jps` in addition to `.jpg` and `.jpeg`. A `.jps` file
loads as one stored JPEG image with its stereo layout intact. JPEG scans can use Huffman or
arithmetic coding, and can hold the color components together or apart. Twelve-bit JPEG and
lossless JPEG of nine to sixteen bits return `Gray16` or `RGB16`, with the range of their samples
scaled to sixteen bits. TIFF strips and tiles can hold these frames too. The TGA decoder also
accepts `.icb`, `.vda`, and `.vst`.
[[Pixel.Jpg.EncodeOptions]] writes 8-bit grayscale and RGB JPEG. Set
`progressive` to write the DC scan first and one AC scan per component.
RGB encoding supports 4:4:4, 4:2:2, and 4:2:0 sampling.
Wireless Bitmap files (`.wbmp` and `.wbm`) decode type 0 monochrome pixels into Gray8.
X Bitmap (`.xbm`) accepts LSB-first byte arrays and older 16-bit word arrays.
Netpbm decoding covers PBM, PGM, PPM, PAM and PFM, including 16-bit integer samples,
alpha in PAM and linear floating-point samples in PFM.
[[Pixel.Pfm.EncodeOptions]] writes GrayF32 and RGBF32 in either byte order.
PFM output preserves the stored floating-point bits.
PBM, PGM and PPM export binary bitmap, grayscale and RGB. PAM also writes
alpha, and `.pnm` selects grayscale or RGB according to the source image.
PCX reads monochrome, indexed, grayscale and three-plane RGB images. The writer uses RLE
for RGB8, BGR8, and Gray8. [[Pixel.Pcx.EncodeOptions.monochrome]] stores black and white
Gray8 samples as one bit each, with a set bit representing white as in FFmpeg.
ImageMagick 7.1.1 uses the opposite polarity for one-bit PCX.
Sun Rasterfile (`.ras`, `.sun`, `.sunras`) supports monochrome, indexed, grayscale
and true-color images with raw or byte-run storage.
Radiance (`.hdr`, `.rgbe`) decodes RGBE into linear RGBF32. DPX (`.dpx`) opens
uncompressed single-element grayscale, RGB, RGBA and ABGR in either byte order.
The decoder supports bilevel grayscale, 8/10/12/16-bit integer samples, IEEE 32-bit
float samples, and the stored orientation. [[Pixel.Dpx.EncodeOptions]] selects
8-, 10-, 12-, or 16-bit integer output, byte order, and the 10/12-bit packing.
Cineon 4.5 (`.cin`) decodes unsigned interleaved grayscale and RGB films in both
byte orders at 8, 10, 12, and 16 bits, with their stored orientation. Its output
preserves the printing-density codes for subsequent color conversion.
[[Pixel.Cineon.EncodeOptions]] writes 8-, 10-, 12-, or 16-bit grayscale or RGB.
The encoder can select byte order and dense packing for 10- or 12-bit samples.
SGI (`.sgi`, `.rgb`, `.rgba`, `.bw`) reads and writes 8- and 16-bit grayscale, RGB,
and RGBA. [[Pixel.Sgi.EncodeOptions]] selects verbatim channel planes or RLE scanlines.
X Window Dump (`.xwd`) opens indexed and packed true-color ZPixmap data.
Wavefront RLA (`.rla`) imports the active window from Wavefront rendered images, with grayscale or
RGB color and an optional matte. It preserves up to 16 bits of unsigned
integer precision and accepts little-endian 32-bit floating samples written
by IMGLIB and OpenImageIO. The decoder reads the first image and skips
auxiliary channels. Field-rendered images are unsupported.
FITS (`.fits`, `.fts`, `.fit`, `.fz`) opens grayscale primary images, IMAGE extensions,
and tile-compressed image tables. It applies the stored scale and zero offset.
Three-plane primary images use the planar RGB convention. IMAGE extensions declare
that convention with `CTYPE3='RGB'`. The reader supports Rice integer, PLIO_1 mask,
HCOMPRESS_1 with optional smoothing, and lossless GZIP_1 or GZIP_2 tiles.
Quantized floating-point tiles support
native FITS scales and offsets, both subtractive dithering modes, and lossless
GZIP fallback tiles. An image reader browses compatible image HDUs
as pages in file order and displays their extension names and versions.
The `.fits`, `.fit`, and `.fts` writers store a primary grayscale or RGB image
as 8-bit integers, unsigned 16-bit integers, or 32-bit floating-point samples.
The `.fz` writer uses Rice for integers and lossless GZIP_1 for floating-point samples.
Pass [[Pixel.Fits.EncodeOptions]] to select a compression method and the number of
rows per tile. The writer supports RICE_1, PLIO_1 and HCOMPRESS_1 for integers,
and lossless GZIP_1 or GZIP_2 for integers and floating-point samples. PLIO_1 stores
unsigned grayscale or RGB masks in lossless runs. HCOMPRESS_1 uses integer
tiles of at least four columns and four rows.
MNG (`.mng`) opens full-canvas PNG and JNG frames
and simple MNG-LC animation with framing delays, alpha and loops. JNG (`.jng`) opens
sequential or progressive 8-bit JPEG color with PNG or JPEG alpha. Dual-precision
JNG uses its 8-bit JPEG stream.
X PixMap (`.xpm`, `.picon`) decodes XPM3 C arrays and XPM2 text with X11 colors
and transparent pixels.
Brother PES and PEC (`.pes`, `.pec`) rasterize the stitch paths as a transparent RGBA8
preview using the built-in or stored thread colors.
Macintosh PICT (`.pict`, `.pct`) opens version 2 RGB and RGBA pictures with one
full-frame component PackBits raster.
WordPerfect Graphics (`.wpg`) opens the first raster in WPG1 and WPG2 files.
Windows metafiles (`.wmf`, `.emf`) are drawings, and the codec rasterizes them at the size that they
state. [[Pixel.Metafile.convert]] returns the same drawing as an SVG document, which stays sharp at any
size, and names what it leaves out. It reads placeable and plain WMF, EMF, and EMF+ records.
GIMP XCF (`.xcf`) renders visible 8-bit RGB, grayscale, and indexed layers in
versions 0 through 23. Version 12 or later can also render RGB and grayscale
with unsigned 16-bit or 32-bit samples and 16-bit or 32-bit floating-point
samples. Floating-point output is linear RGBA and preserves extended RGB
values. The decoder applies nested groups, masks, normal pass-through, offsets,
opacity, supported blend modes, and Source Clip or Intersection compositing.
Pass-through groups support opacity, masks, and clipping, and isolated groups
support the same separable RGB blend modes as layers.
Layer and group projection also includes HSV, HSL, luminance, CIE LCH,
Color Erase, Erase, Merge, and Split.
Older projects also support the legacy HSV and HSL component modes.
Dissolve uses a deterministic pattern at the layer's canvas position.
Floating selections render on their associated raster layer or mask before
compositing. Both layer and group masks can receive a floating selection.
Non-destructive filters must be inactive.
Seattle FilmWorks (`.sfw`) reads SFW94A JPEG pictures in their display orientation.
Kodak Photo CD (`.pcd`) opens the Base image with its stored rotation and converts
PhotoYCC into RGB8. An image reader can select Image Pac resolutions through 16Base
or browse Photo CD Overview album pages.
JPEG 2000 (`.jp2`, `.j2k`, `.j2c`, `.jpc`) and its high-throughput form (`.jph`, `.jhc`) decode
gray and RGB images up to 16 bits per component, with explicitly defined straight alpha. JP2 also decodes enumerated
sYCC with per-component precision and 4:4:4, 4:2:2, or 4:2:0 sampling. JP2 palettes
can expand indexed components to gray or RGB and combine them with straight alpha.
It supports reversible 5/3 and irreversible 9/7 transforms, all five Part 1 packet
orders and changes of packet progression, multiple quality layers, multiple
tile parts, and main-header maximum-shift regions of interest.
[[Pixel.Jp2.loadPreview]] can decode a reduced resolution for a thumbnail or an
initial preview. [[Pixel.Jp2.decodeIndependentComponents]] returns one to five
independent 8-bit components from a raw codestream, including full-sampling data.
[[Pixel.Jp2.decodeSubsampledComponents]] returns the same component layout when
the raw codestream uses subsampling. Both leave color interpretation to the caller.
[[Pixel.Jp2.EncodeOptions]] writes 8- or 16-bit grayscale and RGB as `.jp2`,
`.j2k`, `.j2c`, or `.jpc`. The default lossless compression uses the reversible
5/3 transform and can include straight alpha in `.jp2`. Lossy grayscale and RGB
use the 9/7 transform with a quality setting from 1 to 100. A lossy `.jp2`
can keep its straight alpha component exact with the 5/3 transform. Both modes
expose square tile size and maximum decomposition levels.
JPEG XL (`.jxl`) opens lossy and lossless grayscale and RGB pictures with optional
alpha, as bare codestreams or boxed files with complete or numbered partial
codestreams. Integer samples up to 8 bits decode to 8-bit storage and deeper ones
to 16-bit storage; half and float samples keep their type. The reader applies
layers, patches, splines, synthetic noise, upsampling, and spot colors, and it
opens JPEG files repacked without loss. Pictures stored in the internal
perceptual color space convert to sRGB primaries, and other pictures must use sRGB
primaries, D65 grayscale, or an embedded ICC profile. [[Pixel.ImageReader]] reads
animations with their durations and loop count, and each frame arrives composed on
the full canvas. Container EXIF, gamma and ICC profile bytes are available in image
metadata and can be written back. The reader applies the codestream orientation to the raster
and reports upright dimensions when probing. The writer carries a recognized
EXIF Orientation into the codestream. It produces lossless modular Gray, GrayAlpha, RGB,
or RGBA with 8- or 16-bit samples. It can index 8-bit RGB or RGBA images
with a shared reversible palette. Perceptual quantizer and hybrid log-gamma transfers,
CMYK pictures, lossless float samples with a full mantissa, and lossy
writing require additional codec support. When a file was made from a JPEG without
loss, [[Pixel.Jxl.reconstructJpeg]] gives back the bytes of that JPEG, and
[[Pixel.Jxl.hasOriginalJpeg]] tells whether a file allows it.
JPEG XR (`.jxr`, `.wdp`, `.hdp`) opens bilevel, grayscale, and RGB images, including
4:2:0 and 4:2:2 chroma. It reads tiled spatial and frequency streams, separate or
interleaved alpha, and 8-bit, 16-bit, half-float, or float sample storage.
CMYK and CMYKA render to RGB or RGBA. Images with additional independent
components display their available grayscale or first three color components.
Packed RGB555 and RGB565 expand to RGB8, while RGB101010 expands to RGB16.
Fixed-point and RGBE pictures convert to floating-point output.
Windows Imaging Component layouts include premultiplied RGBA8 and RGB
with a padding sample in the integer and floating layouts.
The JPEG XR writer accepts unsigned 8- and 16-bit Gray, RGB, or RGBA,
including BGR8 and BGRA8, and Gray, RGB, or RGBA in half- or full-float
storage. Full floats use the JPEG XR representation with 13 fraction
bits. Half-float negative zero is stored as zero. Large images use
independent tiles, and RGBA stores a separate alpha plane.
The writer also accepts GrayAlpha integer and floating samples, with alpha
stored in the same codestream or as a separate plane.
[[Pixel.Jxr.EncodeOptions]] controls color quantization, overlap, bilevel
Gray8, and integer RGB/RGBA 4:2:2 or 4:2:0 sampling. Its `frequency` flag
groups packets by band. `trimFlexbits` from 1 to 15 reduces the precision of
high-frequency color coefficients. Band selection can write DC, low frequency,
and high frequency independently of the optional refinement bits. Alpha stays exact. The `packing` option
writes RGB555, RGB565, or RGB101010 from unsigned RGB samples, or RGBE from
RGBF32. The `fixedPoint` option writes signed 16- or 32-bit fixed-point samples
from floating-point input. The default writes lossless spatial tiles. The reader
and writer preserve ICC and XMP image metadata.

For `.crw`, `.cr2`, `.cr3`, `.nef`, `.nrw`, `.arw`, `.srf`, `.sr2`, `.raf`, `.pef`, `.erf`, `.orf`, `.rw2`, `.rwl`,
`.srw`, `.mrw`, `.x3f`, `.3fr`, `.fff`, `.iiq`, `.dcr`, `.kdc`, and `.dng`, [[Pixel.Image.load]] loads
supported embedded previews in their stored orientation, preferring the largest JPEG.
Leica RWL uses the same TIFF-derived preview layout as Panasonic RW2.
Epson ERF opens its MakerNote JPEG and uncompressed RGB thumbnail. Nikon NEF and NRW
can select reduced uncompressed RGB thumbnails for smaller preview requests.
COOLPIX P7100 NRW also opens its JPEGs with camera-specific trailing data.
Fujifilm XF10 RAF can develop a calibrated half-resolution Bayer preview when its
embedded JPEG is unavailable. A reduced preview can read only the required samples.
Fujifilm X-Trans RAF can develop a calibrated preview at one third of the sensor resolution.
[[Pixel.Raw.loadFujifilmSensor]] reads the original X-Trans samples of packed 12- and 14-bit files
and of losslessly compressed ones, with their 6x6 color pattern, black levels and white balance.
Legacy Olympus ORF develops a calibrated half-resolution preview when the camera shares
only a small thumbnail and the reader asks for a larger picture.
[[Pixel.Raw.loadNikonSensor]] reads the original Bayer samples of supported
packed, Huffman-coded and High Efficiency Nikon NEF profiles, as well as packed P1000 and P7100 NRW,
with their CFA pattern and orientation.
Nikon Z6III High Efficiency SDR, D6 packed 12/14-bit NEF, Z6 14-bit lossy NEF,
and COOLPIX P1000 NRW can develop a Bayer preview when their embedded previews are
absent and the camera calibration is available. Nikon D4S sRGB small NEF can
develop the packed YCbCr image at its stored dimensions.
[[Pixel.Raw.loadEpsonSensor]] reads the original Bayer samples of supported Epson
R-D1 ERF files. The R-D1 can also develop a calibrated half-resolution preview
when its embedded previews are unavailable.
[[Pixel.Raw.loadSonySensor]] reads the original camera-linearized Bayer samples of
14-bit Sony ARW2 files with their CFA pattern and orientation. It supports a
single packed strip with complete 32-sample groups.
It also reconstructs four-component lossless JPEG Bayer tiles in Sony ARW files.
The same API reads uncompressed 14-bit Sony Bayer strips directly.
Sony DSLR-A330 ARW supplies the original 12-bit samples from its column-predicted sensor strip.
Sony DSC-R1 SR2 supplies 14-bit uncompressed sensor words and its GRBG CFA.
Sony DSC-F828 SRF supplies 14-bit sensor words and the camera’s four-color RGBE CFA.
Sony α7 III ARW can develop a calibrated half-resolution preview when its embedded
previews are unavailable. A reduced preview can read only the required sensor rows.
Sony ZV-E1 develops a calibrated half-resolution preview from its lossless Bayer tiles.
Sony α7R III develops a half-resolution preview directly from its uncompressed 14-bit Bayer strip
using its recorded crop and calibration.
Sony DSLR-A330 develops a calibrated half-resolution preview from its column-predicted sensor
with its recorded white balance and a crop from its camera profile.
Sony α7S ARW2 and DSC-R1 SR2 develop calibrated previews using their recorded
white balance and sensor levels. Their active sensor margins come from their camera profiles.
DNG also supports reduced uncompressed 8-bit sRGB previews in TIFF strips. Hasselblad 3FR and FFF
and Phase One IIQ support stored 8-bit TIFF RGB previews with the camera's rendered colors.
Kodak DCR supports 16-bit RGB thumbnails and Kodak 65000 RGB and YCbCr previews. Odd YCbCr
image dimensions are rounded up to retain complete chroma cells. Kodak KDC supports
standard embedded JPEGs and reduced uncompressed RGB8 previews.
[[Pixel.Raw.loadPreview]] reports the preview's origin, orientation, and encoded size, and can
request a smaller preview for a thumbnail.
For supported JPEG layouts, `rasterSide` can also reduce the decoded raster size.
The loader uses the container's directory offsets to access the preview directly.
It also recognizes JPEG previews in supported Nikon, Olympus, Pentax, Samsung, and Sigma
maker notes and in Ricoh DNG private data.
Nikon Scan NEFs can reference the stored JPEG from outside the declared maker note.
[[Pixel.Raw.loadPentaxSensor]] reads the original Huffman-coded 12-bit K10D and 14-bit K-5 Bayer mosaics.
The K10D and K-5 develop calibrated half-resolution previews when their stored previews are unavailable.
[[Pixel.Raw.loadCanonSensor]] reads the original 12- or 14-bit Bayer mosaic and CFA from
supported Canon CR2 lossless JPEG strips, including multi-slice sensor layouts.
EOS 350D, 5D Mark II, 5D Mark IV and 5DS can develop calibrated half-resolution previews
when their stored previews are unavailable.
Canon EOS 40D sRAW can develop a calibrated color preview at its stored dimensions.

A DNG without a stored preview can supply a half-resolution sRGB image from calibrated
2×2 Bayer data. The sensor path accepts uncompressed 8- to 16-bit samples or independent
lossless JPEG images in strips or tiles, up to 16,384 blocks. Lossless JPEG supports one or
two interleaved components and row-aligned restart intervals.
The sensor path uses an in-file camera neutral and a color or forward matrix profile.
Paired profiles can use Standard A, D50, and D65 calibration illuminants. Any camera
calibration matrix must be the identity, and the crop must have even dimensions.
The preview supports linear embedded hue/saturation maps and SDR tone curves. It applies
WarpRectilinear and GainMap from the post-demosaic operation list in file order on the preview
raster. Required operations from other stages and other required operation types are reported
as unsupported.
The preview reader also supports the companded RGB LinearRaw layout used by Apple ProRAW.
It accepts 12-bit, three-component lossless JPEG tiles using predictor seven without restart
intervals or point transforms. It applies the linearization table, camera white balance,
version-one profile gain table and SDR tone curve to the center sample of each 2×2 region.
This path accepts even dimensions and requires the complete image area without crop or opcodes.

The result is identified as `Pixel.Raw.PreviewFormat.Developed`. A nonzero `rasterSide`
can request a smaller image directly from supported Bayer or LinearRaw data.
Use [[Pixel.Raw.loadPreviewWithProgress]] to receive a smaller developed Bayer image before the
full preview. Both Bayer images reuse the decoded sensor samples.

```swag
using Pixel

var image = try Image.load("portrait.png")
image.crop(40, 20, 640, 640)
image.resize(256, 256, .Bilinear)
try image.save("avatar.png")
```

`crop`, `resize`, `flip`, filters, and channel operations mutate the image. This
makes a processing pipeline read naturally and avoids a chain of short-lived image
values.

The module leaves these formats out on purpose: IFF ILBM, JPEG-LS (`.jls`), JPEG XS, Autodesk FLI and FLC,
Alias PIX, PICtor, FlashPix, X-Face, SPIDER, MSP, IM, FTEX and WAL.

## Read animations and image sets

[[Pixel.ImageReader]] owns its encoded input and exposes the container through
[[Pixel.ImageSetInfo]]. Its [[Pixel.ImageFrameInfo]] entries distinguish timed
animation frames from document pages, icon variants, raster layers, and texture
subresources. Reading an index returns an independently owned [[Pixel.Image]].

Set `DecodeOptions.frameCompositionPlacement` to choose the processor for compositing APNG
and WebP frame rectangles. `.Gpu` replaces straight RGBA8 or BGRA8 and blends straight
RGBA8 over an RGBA8 canvas with exact colors and alpha. One device serves each read or
replay that performs GPU composition. Frame disposal and metadata reads use native
processing. `.Auto` and `.Cpu` also work without a graphics driver.

```swag
var reader = try ImageReader.load("animation.webp")
for index in reader.info.frames.count
{
    let description = ref reader.info.frames[index]
    var image = try reader.read(cast(u32, index))
    // Animation clients display this canvas for description.durationSeconds.
}
```

| Container | Indexed images |
|---|---|
| GIF | Animation frames, with palettes, transparency, delays, disposal, and loops |
| PNG/APNG | Animation frames, including partial rectangles, alpha blending, and restore-previous disposal |
| WebP | VP8 and VP8L animation frames, alpha, frame rectangles, durations, and loops |
| TIFF | Pages in the linked directory chain of classic TIFF and BigTIFF files |
| ICO/CUR | Every PNG or supported DIB entry; the largest entry is the representative |
| ICNS | Every icon of 1 to 32 bits per pixel with its mask, PNG or JPEG 2000; the largest icon is the representative |
| DDS/KTX2/KTX/PVR | Mip levels, array layers, cube faces, and volume slices in supported pixel/block formats |
| ASTC | Slices of a texture file with two-dimensional blocks |
| OpenEXR | Each part's layers, views, remaining channels, and mipmap or ripmap levels |
| PSD | The composite, then each nonempty raster layer and its masks, then each extra channel; nothing is blended |
| Other registered codecs | One representative image, without an additional interface requirement |

Animation reads return complete canvases in `RGBA8`, or `RGBA16` for 16-bit PNG.
Frame rectangles use top-left coordinates. Encoded durations remain in seconds,
including zero for unspecified delays; clients choose their fallback duration.
The loop count means total plays, with zero for unlimited playback. GIF repeat
counts are converted to this convention. Forward reads reuse the canvas; backward
seeks replay the necessary frames. Pixels are not cached by the reader.

In an OpenEXR part, the unqualified channels come first, followed by each layer or view
that holds colors, then every remaining channel, such as depth, as a gray image. The frame name joins
the part and layer names. Luminance with subsampled chroma becomes RGB, and integer samples become
full floats. Frames of a part with several levels carry their horizontal level number, and their
dimensions tell ripmap levels apart. Deep parts are flattened: colors accumulate from the nearest
sample behind the transparency of the others, and other channels show the nearest sample.

[[Pixel.Exr.ChannelReader]] reads the stored samples instead. It lists the parts, channels and levels, then
returns any selection of channels in the original half, float or integer type. An optional region
restricts the work to the blocks it touches. Deep parts hold any number of samples per pixel, which
[[Pixel.Exr.ChannelReader.readDeep]] returns with the position of each pixel's first sample.

```swag
let reader  = try Exr.ChannelReader.load("render.exr")
let samples = try reader.read(0, ["Z", "id"])
let depth   = samples[0].floats()
let objects = samples[1].integers()
```

[[Pixel.Exr.encodeChannels]] writes such channels, in one or several parts. Every channel has its own sample
type and fills the data window of its part. Dots in a name group channels into layers.

```swag
let channels: [2] Exr.ChannelSource = [
    {"Z", .Float, samples[0].bytes.toSlice()},
    {"id", .Uint, samples[1].bytes.toSlice()}]
let parts: [1] Exr.PartSource = [{"data", reader.parts[0].windows, channels, {compression: .Zip}}]
let file = try Exr.encodeChannels(parts)
```

Use [[Pixel.Png.AnimationWriter]] to stream lossless 8- or 16-bit RGBA animation
to an APNG file. Supply one canvas image and a rational duration per frame. The
writer encodes the changed rectangle of each subsequent frame and keeps the
first frame readable by a static PNG decoder.

Use [[Pixel.Jxl.AnimationWriter]] to stream a lossless JPEG XL animation. Supply one canvas
image and a positive duration in milliseconds per frame. [[Pixel.Jxl.AnimationOptions]] sets the
loop count and the 8- or 16-bit gray or RGB samples to store. Enable
[[Pixel.Jxl.AnimationOptions.cropChangedFrames]] when only a part of the canvas changes. Call
[[Pixel.Jxl.AnimationWriter.end]] to write the last frame.

Use [[Pixel.Mng.AnimationWriter]] to stream a lossless MNG-LC animation with full-canvas
PNG frames. Supply one canvas image and a positive duration in milliseconds per frame.
[[Pixel.Mng.AnimationOptions]] sets the loop count and PNG encoding options. Call
[[Pixel.Mng.AnimationWriter.end]] after the final frame. To write a still MNG image,
save with the `.mng` extension and optional [[Pixel.Png.EncodeOptions]].

Use [[Pixel.Tiff.PageWriter]] to write several images to one TIFF file. Pages can differ in size,
format and compression, and each can carry the name that [[Pixel.ImageReader]] lists. Call
[[Pixel.Tiff.PageWriter.end]] to close the file.

Use [[Pixel.Webp.AnimationWriter]] to stream full-canvas VP8L or VP8 frames
to an animated WebP file. Supply one canvas image and a duration in milliseconds
per frame. [[Pixel.Webp.AnimationOptions]] selects the loop count and compression.
Both modes preserve alpha. Enable [[Pixel.Webp.AnimationOptions.cropChangedFrames]]
for animations with localized changes. Call [[Pixel.Webp.AnimationWriter.end]] to
finalize the file.

[[Pixel.Image.load]] and [[Pixel.Image.decode]] retain a still-image contract:
the first composited GIF/WebP frame, the PNG default image (which can be a separate
APNG poster), the first TIFF page or EXR part, the PSD composite, the largest icon
entry, or the base texture's first subresource. Unsupported compression and
unsupported channel layouts still fail explicitly.

[[Pixel.DecodeOptions]] bounds encoded bytes, indexed frames, pixels per image,
and decoded buffer size. The reader checks geometry before pixel allocation;
zero removes a particular limit. KTX2 supercompression also applies the byte limit
to the whole inflated level. `decodePixels: false` indexes and probes geometry
without allocating image pixels. Metadata remains optional and owned by the image.

[[Pixel.Metadata]] reads the records of any codec under the same names: the density in pixels per
inch, the title, description, author, copyright, software and comment, the XMP packet, and the EXIF
preview. [[Pixel.Metadata.setDensity]] changes the density. JPEG, PNG, WebP, TIFF and JPEG XL exchange
their density, EXIF fields and XMP packets when a picture is saved in another format, and BMP keeps
the density. TIFF and JPEG XL decoders turn the pixels upright and report no orientation; the other
decoders keep the stored pixels, and [[Pixel.Exif.orientationOf]] tells how to turn them.

User-registered decoder types can implement [[Pixel.IImageSetDecoder]] alongside
[[Pixel.IImageDecoder]]. The reader owns the bytes borrowed by `open`, keeps the
decoder at a stable address, and performs common animation compositing. `readFrame`
returns an uncomposited rectangle and must accept any indexed frame number.

## Choose a pixel format

Use [[Pixel.PixelFormat]] `RGBA8` for general-purpose color with alpha and `RGB8`
when opacity is guaranteed. `RGB16`/`RGBA16` retain normalized 16-bit samples;
the `F16` and `F32` families retain HDR values. Each precision also has compact
`Gray` and `GrayAlpha` storage for masks, distance fields, and luminance images.
Query [[Pixel.PixelFormat.bitsPerPixel]],
[[Pixel.PixelFormat.channels]], and [[Pixel.PixelFormat.hasAlpha]] when generic code
must adapt to the encoding.

All packed formats can be converted with [[Pixel.Image.convertTo]] or copied with
[[Pixel.Image.convertedTo]]. Converting to an integer format clamps and quantizes;
converting to grayscale uses luminance; adding alpha creates opaque samples; removing
alpha discards it. Floating-point conversions preserve finite HDR values until an
integer destination requires clamping.

Packed image and texture storage supports these precisions. Painter render targets remain
straight-alpha `RGBA8`; convert their readback explicitly when a high-precision processing
pipeline is required.

[[Pixel.AlphaMode]] records whether stored colors are straight or premultiplied.
Use [[Pixel.Image.convertAlphaTo]] when crossing an API boundary with a different
alpha convention. Filters and resampling preserve this association, and encoders
write straight-alpha file samples.

| Field | Meaning |
|---|---|
| `width`, `height` | Image extent in pixels |
| `rowStride` | Byte stride of one tightly packed row |
| `pixels` | Owned bytes, bottom row first |
| `pixelFormat` | Encoding of each pixel |
| `alphaMode` | Straight or premultiplied alpha association |
| `metadata` | Codec metadata preserved when supported; [[Pixel.Metadata.densityOf]] and [[Pixel.Metadata.textOf]] read it whatever the format |

> WARNING: Low-level access through `pixels` must honor `pixelFormat`,
> `bytesPerPixel`, `rowStride`, and the bottom-up row order.
> Prefer the typed image operations unless direct byte access is required.

## Codec precision

PNG preserves 8- and 16-bit grayscale or RGB samples with optional alpha. EXR
preserves half- and full-float Y, YA, RGB, and RGBA scanlines with its lossless compressions. DDS and KTX2 preserve
their supported uncompressed integer and floating layouts; their decoders also read
packed 16- and 32-bit colors and BC1 through BC7 textures, and KTX2 also reads ETC2, EAC and
two-dimensional ASTC blocks of every size. KTX 1 and PowerVR files carry the same layouts, with
ETC1 and first-generation PVRTC blocks, and `.astc` files decode in the LDR profile. Other general-purpose codecs convert to
the nearest supported 8-bit RGB/RGBA representation.

Texture samples keep their range. Signed channels, BC6H, HDR ASTC and packed floats become
half floats, 16-bit signed channels become full floats, and EAC and 10-bit colors become 16-bit
samples. A two-channel signed or EAC texture stores its channels in red and green, with zero blue.

The PSD decoder imports the flattened composite of PSD and PSB files, and [[Pixel.ImageReader]]
also indexes their raster layers. It reads bitmap, grayscale, duotone, indexed, RGB, CMYK and Lab
documents in raw, PackBits or ZIP form. Grayscale and RGB keep 8-, 16- and 32-bit samples. CMYK
follows the lookup table of an embedded profile, with the relative colorimetric intent, and converts
by plain arithmetic without one. Duotone shows its gray plane. A multichannel document prints its
inks over white paper, with the color and opacity that it gives to each one.

The composite keeps its merged transparency. Saved selections and spot inks stay out of it: each one is
an [[Pixel.ImageFrameKind.Channel]] frame with its name, after the layers, and
[[Pixel.ImageChannelState]] tells its role and its color. The channels of a multichannel document are
such frames too. Gray and RGB composites lose the white that Photoshop mixes into translucent pixels.

Layers and masks decode as stored. Each mask is an [[Pixel.ImageFrameKind.Mask]] frame after its
layer, with its own rectangle. A layer that also has a vector mask stores two: the joined mask, then
the user mask alone. [[Pixel.ImageLayerState]] gives the visibility, opacity, blend mode, clipping and
mask rules, with the density and feather that decoding does not apply. A layer with effects keeps their
settings in its metadata, as one record for each block of the document, tagged with its key (`lfx2`).

## Encoding options

[[Pixel.Png.EncodeOptions]] can store a PNG with a palette of up to 256 colors.
[[Pixel.Png.PaletteMode]] selects the policy. `Exact` keeps every color and falls back
to true color when the image has too many. `Quantized` approximates the image with the
requested number of colors, including translucent ones, and spreads the error unless
dithering is off. The encoder picks indexes of 1, 2, 4, or 8 bits.

[[Pixel.Png.encodeWithPlacement]] can apply the chosen scanline filters on a hardware GPU for
noninterlaced direct Gray, GrayAlpha, RGB and RGBA at 8 or 16 bits. The CPU chooses the filters,
compresses the residuals and writes PNG chunks and metadata. Auto and Cpu run the native encoder.

```swag
let encoded = try Png.encodeWithPlacement(image, {filterPlacement: .Gpu})
```

Save with the `.jng` extension to write eight-bit JPEG color or grayscale with
lossless Deflate alpha when present. [[Pixel.Jng.EncodeOptions]] controls color
quality and sampling independently from alpha compression.

Pass the encoder-specific options value as the second argument of
[[Pixel.Image.save]]. A null option value selects the encoder defaults. Decode
limits and requested output behavior belong in [[Pixel.DecodeOptions]] when loading
untrusted or unusually large files.

```swag
try image.save("photo.jpg", Jpg.EncodeOptions{quality: 80, chroma: .Yuv420})
```

[[Pixel.Jpg.EncodeOptions]] defaults to 4:4:4, with one sample of each component per pixel.
4:2:2 averages chroma over horizontal pairs and 4:2:0 averages over 2×2 groups.
A group at the edge repeats the last column or row when the image side is odd.
JPEG accepts Gray8 as a single-component image. RGB8, BGR8, RGBA8 and BGRA8
write three color components. JPEG encoding discards alpha.

Set `progressive: true` to send the DC coefficients in the first scan and then
write one scan of AC coefficients per component. This preserves the quality and
chroma settings. The default writes a sequential JPEG.

```swag
try image.save("photo.jpg", Jpg.EncodeOptions{quality: 85, chroma: .Yuv420, progressive: true})
```
