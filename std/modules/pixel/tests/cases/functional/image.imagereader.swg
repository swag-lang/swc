#global private

using Swag, Core, Core.Errors

struct ImageReaderMismatchDecoder {}

impl IImageDecoder for ImageReaderMismatchDecoder
{
    mtd impl format()->ImageFormat => {"Reader mismatch", ".readermismatch"}

    mtd impl decode(_: [..] const u8, options: DecodeOptions)->Image fail
    {
        if options.decodePixels
        {
            return Image.create(2, 1, .BGRA8)
        }

        return Image.create(1, 1, .RGBA8)
    }
}

struct ImageReaderBroadSignatureDecoder {}

impl IImageDecoder for ImageReaderBroadSignatureDecoder
{
    mtd impl format()->ImageFormat => {"Broad signature fixture", ".sigbroad"}

    mtd impl decode(_: [..] const u8, _: DecodeOptions)->Image fail
    {
        var image = Image.create(1, 1, .RGBA8)
        image.fill(Argb.Red)
        return image
    }
}

impl IImageSignatureProbe for ImageReaderBroadSignatureDecoder
{
    mtd impl matchesSignature(bytes: [..] const u8)->bool =>
        bytes.count >= 3 and bytes[0] == 'S' and bytes[1] == 'I' and bytes[2] == 'G'
}

struct ImageReaderSpecificSignatureDecoder {}

impl IImageDecoder for ImageReaderSpecificSignatureDecoder
{
    mtd impl format()->ImageFormat => {"Specific signature fixture", ".sigspecific"}

    mtd impl decode(_: [..] const u8, _: DecodeOptions)->Image fail
    {
        var image = Image.create(1, 1, .RGBA8)
        image.fill(Argb.Green)
        return image
    }
}

impl IImageSignatureProbe for ImageReaderSpecificSignatureDecoder
{
    mtd impl matchesSignature(bytes: [..] const u8)->bool =>
        bytes.count >= 4 and
        bytes[0] == 'S' and
        bytes[1] == 'I' and
        bytes[2] == 'G' and
        bytes[3] == 'B'
}

struct ImageReaderMixedDepthDecoder {}
var g_ExpectedProbeBytes: maybe [*] const u8

impl IImageDecoder for ImageReaderMixedDepthDecoder
{
    mtd impl format()->ImageFormat => {"Mixed-depth animation", ".mixeddepthanimation"}
    mtd impl decode(_: [..] const u8, _: DecodeOptions)->Image fail => Image.create(1, 1, .RGBA8)
}

impl IImageSetDecoder for ImageReaderMixedDepthDecoder
{
    mtd impl open(bytes: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
    {
        if g_ExpectedProbeBytes
        {
            Swag.require(bytes.buffer == g_ExpectedProbeBytes)
            Swag.require(not options.decodePixels and not options.decodeMetadata)
        }

        var result: #returntype
        result.canvasWidth  = 1
        result.canvasHeight = 1
        result.frames.add(ImageFrameInfo{kind: .Animation, width: 1, height: 1, pixelFormat: .RGBA8})
        result.frames.add(ImageFrameInfo{kind: .Animation, width: 1, height: 1, pixelFormat: .RGBA16})
        return result
    }

    mtd impl readFrame(index: u32, _: DecodeOptions)->Image fail
    {
        if index == 0
        {
            var result = Image.create(1, 1, .RGBA8)
            result.fill(Argb.Black)
            return result
        }

        var result   = Image.create(1, 1, .RGBA16)
        let channels = cast([*] u16, result.pixels.storage())
        channels[0] = 0x1234
        channels[1] = 0x5678
        channels[2] = 0x9ABC
        channels[3] = 0xFFFF
        return result
    }
}

struct ImageReaderRgba8OverDecoder {}

impl IImageDecoder for ImageReaderRgba8OverDecoder
{
    mtd impl format()->ImageFormat => {"RGBA8 animation blend", ".rgba8animationblend"}
    mtd impl decode(_: [..] const u8, _: DecodeOptions)->Image fail => Image.create(9, 1, .RGBA8)
}

impl IImageSetDecoder for ImageReaderRgba8OverDecoder
{
    mtd impl open(_: [..] const u8, _: DecodeOptions)->ImageSetInfo fail
    {
        var result: #returntype
        result.canvasWidth  = 9
        result.canvasHeight = 1
        result.frames.add(ImageFrameInfo{kind: .Animation, width: 9, height: 1, blend: .Replace})
        result.frames.add(ImageFrameInfo{kind: .Animation, width: 9, height: 1, blend: .Over})
        return result
    }

    mtd impl readFrame(index: u32, _: DecodeOptions)->Image fail
    {
        const Background: [36] u8 = [
            90, 80, 70, 0, 31, 69, 101, 177, 60, 255, 31, 17, 100, 23, 5, 0,
            20, 40, 60, 255, 227, 99, 73, 180, 151, 157, 163, 0, 173, 179, 181, 0, 191, 193, 197, 0]
        const Foreground: [36] u8 = [
            17, 19, 23, 0, 29, 31, 37, 0, 41, 43, 47, 255, 53, 59, 61, 255,
            220, 100, 40, 128, 67, 71, 73, 0, 79, 83, 89, 0, 97, 101, 103, 255, 107, 109, 113, 255]
        return Image.create(9, 1, .RGBA8, index == 0 ? Background : Foreground)
    }
}

struct ImageReaderDecoderAllocatorProbe
{
    upstream:        IAllocator
    decoder:         maybe *void
    ownsDecoder:     bool
    releasedDecoder: bool
    releasedForeign: bool
}

impl IAllocator for ImageReaderDecoderAllocatorProbe
{
    mtd impl alloc(request: *AllocatorRequest)   => .upstream.alloc(request)
    mtd impl realloc(request: *AllocatorRequest) => .upstream.realloc(request)

    mtd impl free(request: *AllocatorRequest)
    {
        if request.address == .decoder
        {
            if .ownsDecoder
            {
                .releasedDecoder = true
            }
            else
            {
                .releasedForeign = true
                return
            }
        }

        .upstream.free(request)
    }
}

#test
{
    var reader = expect ImageReader.load(getTestFixturePath("imageset-restore.apng"))
    let pixels = expect File.readAllBytes(getTestFixturePath("imageset-restore.apng.rgba"))
    Swag.require(reader.info.frames.count == 4 and reader.info.frames[2].disposal == .Previous)
    for index in [0_u32, 1, 2, 3, 1, 3]
    {
        let image = expect reader.read(index)
        Swag.require(Memory.compare(image.pixels.storage(), pixels.storage() + cast(u64, index) * 64, 64) == 0)
    }

    var poster = expect ImageReader.load(getTestFixturePath("imageset-poster.apng"))
    Swag.require(poster.info.frames.count == 2)
    let animated = expect poster.read(0)
    let still    = expect Image.load(getTestFixturePath("imageset-poster.apng"))
    Swag.require(still.pixelColor(0, 0).r == 255 and animated.pixelColor(0, 0).a == 0)
}

// Metadata remains optional for both still PNG and WebP animation readers.
#test
{
    var source = Image.create(2, 2, .RGBA8)
    source.fill(Argb.White)
    var metadata: ImageMetadata
    metadata.signature = 1
    metadata.tag       = "Exif"
    const ExifBytes: [26] u8 = ['I', 'I', 42, 0, 8, 0, 0, 0, 1, 0, 18, 1, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0]
    metadata.value.add(ExifBytes)
    source.metadata.add(metadata)
    let encoded = expect source.encode("metadata.png")
    let decoded = expect Image.decode("metadata.png", encoded.toSlice())
    Swag.require(decoded.metadata.count == 1 and decoded.metadata[0].signature == 1)
    let properties = expect Exif.decode(decoded.metadata[0].toSlice())
    Swag.require(properties.count == 1 and properties[0].value == "6")

    var webp = expect File.readAllBytes(getTestFixturePath("imageset-animation.webp"))
    webp[20] |= 8
    webp.add("EXIF")
    webp.add([26_u8, 0, 0, 0])
    webp.add(ExifBytes)
    deref cast(*u32, (webp.storage() + 4)) = cast(u32, webp.count) - 8
    for enabled in [false, true]
    {
        var reader = expect ImageReader.decode("metadata.webp", webp.toSlice(), {decodeMetadata: enabled})
        let frame  = expect reader.read(2)
        Swag.require(frame.metadata.count == (enabled ? 1_u64 : 0_u64))
        if enabled
        {
            Swag.require(frame.metadata[0].isTag("Exif") and frame.metadata[0].value.count == 26)
        }
    }
}

// Cyclic page chains and oversized indexed containers fail during indexing.
#test
{
    var tiff    = expect File.readAllBytes(getTestFixturePath("imageset-pages-raw.tiff"))
    let first   = deref cast(*const u32, (tiff.storage() + 4))
    let entries = deref cast(*const u16, (tiff.storage() + first))
    deref cast(*u32, (tiff.storage() + first + 2 + cast(u64, entries) * 12)) = first
    var cycleErrorOutcome: Swag.Error
    var reader: #decltype(expect ImageReader.decode("cycle.tiff", tiff.toSlice()))
    catch { reader = try ImageReader.decode("cycle.tiff", tiff.toSlice()) } into cycleErrorOutcome
    let cycleError = cycleErrorOutcome.value()
    Swag.require(cycleError != null)
    var dds = expect File.readAllBytes(getTestFixturePath("imageset-array.dds"))
    deref cast(*u32, (dds.storage() + 140)) = Swag.U32.Max
    var arrayErrorOutcome: Swag.Error
    catch { reader = try ImageReader.decode("oversized.dds", dds.toSlice()) } into arrayErrorOutcome
    let arrayError = arrayErrorOutcome.value()
    Swag.require(arrayError != null)
}

// Reference canvases use Pillow's raw decoders and source-over compositor, independently of Pixel.
#test
{
    for extension in ["webp", "apng", "gif"]
    {
        let name     = Format.toString("imageset-animation.%", extension)
        var reader   = expect ImageReader.load(getTestFixturePath(name.toString()))
        let expected = expect File.readAllBytes(getTestFixturePath(Format.toString("%.rgba", name.toString()).toString()))
        Swag.require(reader.info.frames.count == 3)
        Swag.require(reader.info.canvasWidth == 4 and reader.info.canvasHeight == 4)
        Swag.require(reader.info.frames[0].durationSeconds == 0.04)
        Swag.require(reader.info.frames[1].durationSeconds == 0.12)
        Swag.require(reader.info.frames[2].durationSeconds == 0.08)
        Swag.require(reader.info.loopCount == (extension == "gif" ? 2 : 1))
        for index in [0_u32, 1, 2, 2, 0, 2, 1, 0]
        {
            let frame = expect reader.read(index)
            Swag.require(frame.width == 4 and frame.height == 4 and frame.pixelFormat == .RGBA8)
            Swag.require(Memory.compare(frame.pixels.storage(), expected.storage() + cast(u64, index) * 64, 64) == 0)
        }

        let retained = expect reader.read(2)
        reader.close()
        reader.close()
        Swag.require(not reader.isOpen() and retained.isValid())
        requireError(try reader.read(0))
    }
}

#test
{
    for compression in ["raw", "packbits", "tiff-lzw"]
    {
        var reader = expect ImageReader.load(getTestFixturePath(Format.toString("imageset-pages-%.tiff", compression).toString()))
        Swag.require(reader.info.frames.count == 3)
        Swag.require(reader.info.frames[0].kind == .Page)
        for index in [2_u32, 0, 1]
        {
            let image  = expect reader.read(index)
            let width  = index == 0 ? 2 : (index == 1 ? 4 : 1)
            let height = index == 0 ? 3 : (index == 1 ? 2 : 1)
            Swag.require(image.width == width and image.height == height)
            let expected: [3] u32 = [0xFFFF0000, 0xFF008000, 0xFF0000FF]
            Swag.require(image.pixelColor(0, 0).argb == expected[index])
        }
    }

    var icons = expect ImageReader.load(getTestFixturePath("imageset-icons.ico"))
    Swag.require(icons.info.frames.count == 2 and icons.info.representativeIndex == 1)
    let small = expect icons.read(0)
    let large = expect icons.read(1)
    Swag.require(small.width == 2 and large.width == 4)
    Swag.require(small.pixelColor(0, 0).argb == 0xFFFF0000 and large.pixelColor(0, 0).argb == 0xFF0000FF)
}

#test
{
    for extension in ["dds", "ktx2"]
    {
        for variant in ["array", "cube", "volume"]
        {
            var reader = expect ImageReader.load(getTestFixturePath(Format.toString("imageset-%.%", variant, extension).toString()))
            let count  = variant == "array" ? 4_u64 : (variant == "cube" ? 12_u64 : 3_u64)
            Swag.require(reader.info.frames.count == count)
            for index in range(0_u64, count).reversed()
            {
                let info  = ref reader.info.frames[index]
                let image = expect reader.read(cast(u32, index))
                Swag.require(info.kind == .Texture and image.width == cast(s32, (2 >> info.level)))
                Swag.require(image.pixelColor(0, 0).r == 20 + index * 10)
                Swag.require(image.pixelColor(0, 0).g == 40 and image.pixelColor(0, 0).b == 60)
            }
        }
    }

    var compressed = expect ImageReader.load(getTestFixturePath("imageset-zlib.ktx2"))
    Swag.require(compressed.info.frames.count == 4)
    let last = expect compressed.read(3)
    Swag.require(last.width == 1 and last.pixelColor(0, 0).r == 50)
}

#test
{
    var reader = expect ImageReader.load(getTestFixturePath("imageset-parts.exr"))
    Swag.require(reader.info.frames.count == 2)
    Swag.require(reader.info.frames[1].name == "Part 2")
    for index in [1_u32, 0, 1]
    {
        let image = expect reader.read(index)
        Swag.require(image.width == (index ? 3 : 2) and image.pixelFormat == .RGBF32)
        let samples = cast([*] const f32, image.pixels.storage())
        Swag.require(samples[0] == 1.0 + index and samples[1] == 0.5 and samples[2] == 0.25)
    }
}

#test
{
    for compression in 4
    {
        var reader = expect ImageReader.load(getTestFixturePath(Format.toString("imageset-layers-%.psd", compression).toString()))
        Swag.require(reader.info.frames.count == 3 and reader.info.representativeIndex == 0)
        Swag.require(reader.info.frames[1].kind == .Layer and reader.info.frames[2].name == "Layer 2")
        let composite = expect reader.read(0)
        let second    = expect reader.read(2)
        let first     = expect reader.read(1)
        Swag.require(composite.width == 4 and composite.pixelColor(0, 0).argb == 0xFFFF0000)
        Swag.require(first.width == 2 and first.pixelColor(0, 0).argb == 0xFFFF0000)
        Swag.require(second.width == 2 and second.pixelColor(0, 0).argb == 0x8000FF00)
    }
}

// The same reader handles single images, metadata-only reads, ownership, and limits.
#test
{
    var source = Image.create(2, 2, .RGBA8)
    source.fill(Argb.Red)
    let encoded = expect source.encode("still.bmp")
    var reader  = expect ImageReader.decode("still.bmp", nnBytes(encoded.toSlice()))
    Swag.require(reader.info.frames.count == 1)
    let decoded = expect reader.read(0)
    Swag.require(decoded.pixelColor(0, 0).argb == 0xFFFF0000)
    requireError(try reader.read(1))

    for name in ["imageset-animation.webp", "imageset-animation.apng", "imageset-animation.gif", "imageset-pages-raw.tiff", "imageset-icons.ico", "generated-icons.icns", "imageset-array.dds", "imageset-array.ktx2", "imageset-parts.exr", "imageset-layers-0.psd"]
    {
        var probe = expect ImageReader.load(getTestFixturePath(name), {decodePixels: false})
        let image = expect probe.read(0)
        Swag.require(image.width > 0 and image.height > 0 and image.pixels.isEmpty())
        var frameErrorOutcome: Swag.Error
        var limited: #decltype(expect ImageReader.load(getTestFixturePath(name), {maxFrames: 1}))
        catch { limited = try ImageReader.load(getTestFixturePath(name), {maxFrames: 1}) } into frameErrorOutcome
        let frameError = frameErrorOutcome.value()
        Swag.require(frameError != null)
        var pixelErrorOutcome: Swag.Error
        catch { limited = try ImageReader.load(getTestFixturePath(name), {maxPixels: 1}) } into pixelErrorOutcome
        let pixelError = pixelErrorOutcome.value()
        Swag.require(pixelError != null)
        var inputErrorOutcome: Swag.Error
        catch { limited = try ImageReader.load(getTestFixturePath(name), {maxInputBytes: 4}) } into inputErrorOutcome
        let inputError = inputErrorOutcome.value()
        Swag.require(inputError != null)
        let bytes = expect File.readAllBytes(getTestFixturePath(name))
        let header = expect ImageReader.probe(name, bytes.toSlice())
        Swag.require(header.representativeIndex == probe.info.representativeIndex)
        Swag.require(header.canvasWidth == probe.info.canvasWidth and header.canvasHeight == probe.info.canvasHeight)
        Swag.require(header.frames.count == probe.info.frames.count)
        for ref frame, index in header.frames
        {
            let expected = ref probe.info.frames[index]
            Swag.require(frame.width == expected.width and frame.height == expected.height and frame.pixelFormat == expected.pixelFormat)
        }

        for length in [0_u64, 4, 12]
        {
            var truncatedErrorOutcome: Swag.Error
            catch { limited = try ImageReader.decode(name, Swag.makeSlice(bytes.storage(), length)) } into truncatedErrorOutcome
            let truncatedError = truncatedErrorOutcome.value()
            Swag.require(truncatedError != null)
        }
    }
}

// Built-in content signatures override a misleading filename extension in both decode paths.
#test
{
    var source = Image.create(2, 2, .RGBA8)
    source.fill(Argb.Red)
    var png        = expect source.encode("signature.png")
    let bytes      = nnBytes(png.toSlice())
    var format     = ImageFormat{"", ""}
    let recognized = Image.tryDetectFormat(bytes[until 8], ref format)
    Swag.require(recognized and format.matches("picture.png"))
    Swag.require(not Image.tryDetectFormat(bytes[until 7]))
    let decoded = expect Image.decode("misleading.bmp", bytes)
    Swag.require(decoded.pixelColor(0, 0).argb == 0xFFFF0000)
    var reader = expect ImageReader.decode("misleading.bmp", bytes)
    let image  = expect reader.read(0)
    Swag.require(image.pixelColor(0, 0).argb == 0xFFFF0000)

    var options: DecodeOptions
    options.maxRetainedBytes = 1
    requireError(try ImageReader.decode("still.bmp", bytes, options), UnsupportedFormatError)
}

// Custom probes take precedence over a wrong extension, use the extension to resolve ties, and reject ambiguity.
#test
{
    Image.registerDecoder!{ImageReaderBroadSignatureDecoder}()
    Image.registerDecoder!{ImageReaderSpecificSignatureDecoder}()

    const BroadOnly: [4] u8 = ['S', 'I', 'G', 'A']
    var format     = ImageFormat{"", ""}
    let recognized = Image.tryDetectFormat(BroadOnly, ref format)
    Swag.require(recognized and format.matches("picture.sigbroad"))
    let decoded = expect Image.decode("wrong.bmp", nnBytes(BroadOnly))
    Swag.require(decoded.pixelColor(0, 0).argb == 0xFFFF0000)

    const Ambiguous: [4] u8 = ['S', 'I', 'G', 'B']
    let recognizedAmbiguous = Image.tryDetectFormat(Ambiguous, ref format)
    Swag.require(not recognizedAmbiguous and format.matches("picture.sigbroad"))
    let hinted = expect Image.decode("tied.sigspecific", nnBytes(Ambiguous))
    Swag.require(hinted.pixelColor(0, 0).argb == 0xFF008000)

    requireError(try Image.decode("tied.unknown", nnBytes(Ambiguous)), InvalidFormatError)
}

// Two-character signatures alone do not claim ordinary text with the same beginning.
#test
{
    var source = Image.create(2, 2, .RGBA8)
    source.fill(Argb.Red)
    let bmp    = expect source.encode("signature.bmp")
    var format = ImageFormat{"", ""}
    let bitmap = Image.tryDetectFormat(nnBytes(bmp.toSlice()), ref format)
    Swag.require(bitmap and format.matches("picture.bmp"))

    let pixmap = Image.tryDetectFormat("P3\n# red sample\n1 1\n255\n255 0 0\n", ref format)
    Swag.require(pixmap and format.matches("picture.ppm"))
    let anymap = Image.tryDetectFormat("P7\nWIDTH 1\nHEIGHT 1\nDEPTH 1\nMAXVAL 255\nENDHDR\n.", ref format)
    Swag.require(anymap and format.matches("picture.pam"))
    Swag.require(not Image.tryDetectFormat("BM was the original label on this folder."))
    Swag.require(not Image.tryDetectFormat("P3 describes the third practice."))
    Swag.require(not Image.tryDetectFormat("P3 1 2 copies are in the folder."))
    Swag.require(not Image.tryDetectFormat("P7 WIDTH lists the page width.\n"))
    Swag.require(not Image.tryDetectFormat("P3\n1"))
    Swag.require(not Image.tryDetectFormat(""))
}

// A reader rejects a decoder whose pixel output differs from its indexed frame.
#test
{
    Image.registerDecoder!{ImageReaderMismatchDecoder}()
    var reader = expect ImageReader.decode("image.readermismatch", "input")
    var errorOutcome: Swag.Error
    var image:        #decltype(expect reader.read(0))
    catch { image = try reader.read(0) } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

// Byte alpha endpoints preserve the same pixels around the ordinary partial-alpha blend.
#test
{
    Image.registerDecoder!{ImageReaderRgba8OverDecoder}()
    var reader  = expect ImageReader.decode("image.rgba8animationblend", "input")
    let initial = expect reader.read(0)
    Swag.require(initial.pixels[0] == 90 and initial.pixels[3] == 0)

    let image = expect reader.read(1)
    const Expected: [36] u8 = [
        0, 0, 0, 0, 31, 69, 101, 177, 41, 43, 47, 255, 53, 59, 61, 255,
        120, 70, 50, 255, 227, 99, 73, 180, 0, 0, 0, 0, 97, 101, 103, 255, 107, 109, 113, 255]
    Swag.require(Memory.compare(image.pixels.storage(), Expected, Expected.count) == 0)
}

// A high-precision later animation frame keeps its channels in the composited canvas.
#test
{
    Image.registerDecoder!{ImageReaderMixedDepthDecoder}()
    var reader   = expect ImageReader.decode("image.mixeddepthanimation", "input")
    let image    = expect reader.read(1)
    let channels = cast([*] const u16, image.pixels.storage())
    Swag.require(image.pixelFormat == .RGBA16)
    Swag.require(channels[0] == 0x1234 and
                 channels[1] == 0x5678 and
                 channels[2] == 0x9ABC and
                 channels[3] == 0xFFFF)

    var probeReader = expect ImageReader.decode("image.mixeddepthanimation", "input", {decodePixels: false})
    let probe       = expect probeReader.read(0)
    Swag.require(probe.width == 1 and
                 probe.height == 1 and
                 probe.pixelFormat == .RGBA16 and
                 probe.pixels.isEmpty())
}

// Closing a reader uses the allocator that created its persistent decoder.
#test
{
    var source = Image.create(2, 2, .RGBA8)
    source.fill(Argb.Red)
    let bytes = expect source.encode("image.bmp")
    var ownerBacking, currentBacking: Swag.Allocator
    ownerBacking.setup()
    currentBacking.setup()
    defer ownerBacking.releaseAll()
    defer currentBacking.releaseAll()
    var ownerProbe   = ImageReaderDecoderAllocatorProbe{upstream: ref ownerBacking}
    var currentProbe = ImageReaderDecoderAllocatorProbe{upstream: ref currentBacking}

    let context = Swag.getContext()
    let previousAllocator = context.allocator
    defer context.allocator = previousAllocator
    let owner:   IAllocator = ref ownerProbe
    let current: IAllocator = ref currentProbe
    context.allocator = owner

    let ownerBaseline   = ownerBacking.stats().countAlloc
    let currentBaseline = currentBacking.stats().countAlloc
    var reader          = expect ImageReader.decode("image.bmp", nnBytes(bytes.toSlice()))
    ownerProbe.decoder     = reader.decoder
    currentProbe.decoder   = reader.decoder
    ownerProbe.ownsDecoder = true
    let activeOwnerAllocations = ownerBacking.stats().countAlloc
    Swag.require(activeOwnerAllocations > ownerBaseline)
    Swag.require(currentBacking.stats().countAlloc == currentBaseline)

    context.allocator = current
    reader.close()
    Swag.require(ownerProbe.releasedDecoder)
    Swag.require(not currentProbe.releasedForeign)
    Swag.require(ownerBacking.stats().countAlloc < activeOwnerAllocations)
    Swag.require(currentBacking.stats().countAlloc == currentBaseline)
}

// A true half-byte rounds up in SIMD lanes and in the scalar tail.
#test
{
    const Width  = 11
    const Source = 0x6683_9758_u32
    const Behind = 0x8227_F767_u32
    const Result = 0xB45B_C15F_u32
    var source, behind: [Width] u32
    for x in Width
    {
        source[x] = Source
        behind[x] = Behind
    }

    ImageReader.blendRgba8Row(Slice.asBytes(source[0 to]), Slice.asMutableBytes(behind[0 to]), Width)
    for x in Width
    {
        Swag.require(behind[x] == Result)
    }
}

// Packed animation blending rounds source-over to the nearest byte and clears hidden colors.
#test
{
    const Width = 11
    var source, behind, expected: [Width] u32
    var state = 0x819CF293_u32
    for a in 256
    {
        for b in 256
        {
            for x in Width
            {
                state = state * #wrap 1664525 + #wrap 1013904223
                let sourceAlpha = x == 1 ? 0_u32 : (x == 4 ? 255_u32 : cast(u32, a))
                source[x] = (sourceAlpha << 24) | ((state >> 3) & 0xFFFFFF)
                state     = state * #wrap 1664525 + #wrap 1013904223
                behind[x] = (cast(u32, b) << 24) | ((state >> 3) & 0xFFFFFF)
            }

            let input  = cast([*] const u8, source.buffer)
            let canvas = cast([*] u8, behind.buffer)
            let output = cast([*] u8, expected.buffer)
            for x in Width
            {
                let foregroundWeight = (source[x] >> 24) * 255
                let backgroundWeight = (behind[x] >> 24) * (255 - (source[x] >> 24))
                let weight = foregroundWeight + backgroundWeight
                expected[x] = 0
                if not weight
                {
                    continue
                }

                expected[x] = (((weight * 2 + 255) / 510) << 24)
                for channel in 3
                {
                    let shift      = channel * 8
                    let foreground = (source[x] >> shift) & 255
                    let background = (behind[x] >> shift) & 255
                    let numerator  = foreground * foregroundWeight + background * backgroundWeight
                    let rounded    = (numerator * 2 + weight) / (weight * 2)
                    expected[x] |= rounded << shift
                }
            }

            ImageReader.blendRgba8Row(Swag.makeSlice(input, Width * 4), Swag.makeSlice(canvas, Width * 4), Width)
            Swag.require(Memory.compare(output, canvas, Width * 4) == 0)
        }
    }
}

// A metadata probe gives a multi-image decoder the caller's original bytes and uses the same limits.
#test
{
    Image.registerDecoder!{ImageReaderMixedDepthDecoder}()

    let bytes: [4] u8 = [2, 0, 0, 0]
    g_ExpectedProbeBytes = bytes.buffer
    defer g_ExpectedProbeBytes = null
    let info = expect ImageReader.probe("sample.mixeddepthanimation", bytes)
    Swag.require(info.frames.count == 2 and info.frames[1].pixelFormat == .RGBA16)
    requireError(try ImageReader.probe("sample.mixeddepthanimation", bytes, {maxFrames: 1}), UnsupportedFormatError)
    requireError(try ImageReader.probe("sample.mixeddepthanimation", bytes, {maxInputBytes: 3}), UnsupportedFormatError)
    requireError(try ImageReader.probe("sample.mixeddepthanimation", bytes, {maxRetainedBytes: #sizeof(ImageFrameInfo)}), UnsupportedFormatError)
}
