#global internal

using Swag, Core

// Folds the color of every pixel into one FNV-1a value.
func hashImage(image: *Image)->u64
{
    var hash = 14695981039346656037_u64
    for y in image.height
    {
        for x in image.width
        {
            hash = (hash ^ cast(u64, image.pixelColor(cast(s32, x), cast(s32, y)).argb)) * #wrap 1099511628211_u64
        }
    }

    return hash
}

// Returns the peak signal-to-noise ratio between two pictures in decibels, 100 when they are identical.
func psnr(actual, expected: Image, withAlpha: bool)->f64
{
    Swag.require(actual.width == expected.width and actual.height == expected.height)
    var squared: f64
    for y in actual.height
    {
        for x in actual.width
        {
            let a = actual.pixelColor(x, y)
            let e = expected.pixelColor(x, y)
            let channels: [4] f64 = [cast(f64, a.r) - e.r, cast(f64, a.g) - e.g, cast(f64, a.b) - e.b, withAlpha ? cast(f64, a.a) - e.a : 0]
            for c in channels
            {
                squared += c * c
            }
        }
    }

    let samples = cast(f64, actual.width) * actual.height * (withAlpha ? 4.0 : 3.0)
    return squared ? 10.0 * Math.log10(255.0 * 255.0 * samples / squared) : 100.0
}

// Reads a whole fixture into memory.
func loadFixtureBytes(fileName: string)->Array!{u8}
{
    return expect File.readAllBytes(getTestFixturePath(fileName))
}

// Stores a big-endian 32-bit word at the byte `offset`, as an ICC profile lays it out.
func putBigEndianWord(buffer: [*] u8, offset: u64, value: u32)
{
    deref cast(*u32, buffer + offset) = Math.nativeToBigEndian(value)
}

// Checks that decoding `bytes` as `name` fails because they do not follow the format.
func requireInvalidImage(name: string, bytes: [..] const u8)
{
    var error: Swag.Error
    discard catch Image.decode(name, bytes) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// Steps a xorshift generator, which places reproducible corruptions.
func nextRandom(state: *u32)->u32
{
    deref state ^= deref state << 13
    deref state ^= deref state >> 17
    deref state ^= deref state << 5
    return deref state
}

const PackedRearrangeTestFormats = [PixelFormat.Gray8, .GrayAlpha8, .RGB8, .BGR8, .RGBA8, .BGRA8, .Gray16, .GrayAlpha16,
                           .GrayF16, .GrayAlphaF16, .GrayF32, .GrayAlphaF32, .RGB16, .RGBA16, .RGBF16, .RGBAF16,
                           .RGBF32, .RGBAF32]

func rearrangeInput(format: PixelFormat, width, height: s32)->Image
{
    var image = Image.create(width, height, format, alphaMode: format.hasAlpha() ? .Premultiplied : .Straight)
    for i in image.pixels.count
    {
        image.pixels[i] = cast #wrap(u8, 151 * i + 37)
    }
    if format.isFloat()
    {
        image.setColorEncoding(.Linear)
    }

    // Little-endian TIFF orientation 6, with a one-byte EXIF wrapper.
    var record: ImageMetadata
    record.signature = 1
    record.tag = "Exif"
    record.value.add([0_u8, 0x49, 0x49, 0x2A, 0, 8, 0, 0, 0, 1, 0,
                      0x12, 1, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0])
    image.metadata.add(#move record)
    return image
}

func assertRearrangedImage(actual, reference: *const Image)
{
    Swag.require(actual.width == reference.width and actual.height == reference.height)
    Swag.require(actual.rowStride == reference.rowStride and actual.pixelFormat == reference.pixelFormat)
    Swag.require(actual.alphaMode == reference.alphaMode and actual.colorEncoding == reference.colorEncoding)
    Swag.require(Slice.equals(actual.pixels.toSlice(), reference.pixels.toSlice()))
    Swag.require(actual.metadata.count == 1 and reference.metadata.count == 1)
    Swag.require(Slice.equals(actual.metadata[0].value.toSlice(), reference.metadata[0].value.toSlice()))
}

const ContrastTestFactors: [7] f32 = [-2, -1, -0.5, 0, 0.5, 1, 2]
const GammaTestLevels: [7] f32 = [-1, 0, 0.3, 1, 2.2, 5, 10]

func colorTableInput(format: PixelFormat)->Image
{
    var image = Image.create(17, 17, format)
    for i in image.pixels.count / 4
    {
        let index = 4 * i
        image.pixels[index]     = cast #wrap(u8, 151 * i + 37)
        image.pixels[index + 1] = cast #wrap(u8, 191 * i + 77)
        image.pixels[index + 2] = cast #wrap(u8, 229 * i + 93)
        image.pixels[index + 3] = cast #wrap(u8, 177 * i + 53)
    }
    return image
}

const CropTestRegions: [5] struct { x, y, width, height: s32 } =
[
    {0, 0, 17, 9},
    {2, -3, 11, 5},
    {-3, 3, 7, 7},
    {81, 19, 9, 6},
    {13, 1, 17, 3},
]

const ByteHistogramTestOptions: [4] ImageHistogramOptions =
[
    {},
    {region: {2.1, 3.5, 48, 49.75}, thresholds: {64.0 / 255.0, 191.0 / 255.0}},
    {region: {-9, -5, 12, 16}, thresholds: {0.5, 0.5}},
    {region: {129, 691, 8, 9}},
]

func histogramTieInput(format: PixelFormat)->Image
{
    var image = Image.create(57, 60, format)
    image.fill(Color.fromArgb(255_u8, 255_u8, 255_u8, 255_u8))
    var pixel: u64
    for red in 256_u32
    {
        for green in 256_u32
        {
            let blue = ((7500 - (1063 * red + 3576 * green) % 5000) * 3241) % 5000
            if blue >= 256
            {
                continue
            }

            let offset = pixel * 4
            image.pixels[offset]     = cast(u8, format == .RGBA8 ? red : blue)
            image.pixels[offset + 1] = cast(u8, green)
            image.pixels[offset + 2] = cast(u8, format == .RGBA8 ? blue : red)
            image.pixels[offset + 3] = cast #wrap(u8, pixel)
            pixel += 1
        }
    }

    Swag.require(pixel == 3368)
    return image
}

func assertHistogramsMatch(actual, reference: *const ImageHistogram)
{
    Swag.require(actual.pixelFormat == reference.pixelFormat and actual.pixelCount == reference.pixelCount)
    Swag.require(actual.shadowPixels == reference.shadowPixels and actual.highlightPixels == reference.highlightPixels)
    Swag.require(actual.nonFinitePixels == reference.nonFinitePixels)
    for channel, index in reference.channels
    {
        let compared = ref actual.channels[index]
        Swag.require(Slice.equals(channel.bins.toSlice(), compared.bins.toSlice()))
        Swag.require(channel.count == compared.count and channel.mean == compared.mean)
        Swag.require(channel.minimum == compared.minimum and channel.maximum == compared.maximum)
        Swag.require(channel.shadows == compared.shadows and channel.highlights == compared.highlights)
    }
}

const NearestTestExtents = [[1, 1], [17, 9], [0, 1], [23, 0], [7, 29], [19, 13]]

func weightedResizeInput(format: PixelFormat, alphaMode = AlphaMode.Straight)->Image
{
    if format == .RGBA8 or format == .BGRA8
    {
        return colorTableInput(format)
    }

    var image = Image.create(17, 9, format, alphaMode: alphaMode)
    image.setColorEncoding(.Linear)
    let bytes = image.pixels.toSlice()
    let stride = cast(u64, image.bytesPerPixel)
    for i in image.byteCount / stride
    {
        let red   = (cast(f32, (37 * i) % 257) - 128.0) / 128.0
        let green = (cast(f32, (101 * i) % 257) - 128.0) / 128.0
        let blue  = (cast(f32, (151 * i) % 257) - 128.0) / 128.0
        let alpha = i < 3 ? cast #bit(f32, cast(u32, i)) : cast(f32, (97 * i) % 257) / 256.0
        let exposure = alphaMode == .Premultiplied ? 32752.0_f32 * alpha : 1.0_f32
        if format == .RGBF32
        {
            Slice.storeAt(bytes, i * stride, red)
            Slice.storeAt(bytes, i * stride + 4, green)
            Slice.storeAt(bytes, i * stride + 8, i < 3 ? cast #bit(f32, 0x80000000_u32 + cast(u32, i)) : blue)
        }
        else
        {
            Slice.storeAt(bytes, i * stride, cast(Math.Simd.F32x4, [red * exposure, green * exposure, blue * exposure, alpha]))
        }
    }

    return image
}

func assertWeightedResize(actual, reference: *const Image)
{
    Swag.require(actual.width == reference.width and actual.height == reference.height)
    Swag.require(actual.pixelFormat == reference.pixelFormat and actual.alphaMode == reference.alphaMode)
    Swag.require(actual.colorEncoding == reference.colorEncoding)
    let samples  = actual.pixels.toSlice()
    let expected = reference.pixels.toSlice()
    if reference.pixelFormat == .RGBA8 or reference.pixelFormat == .BGRA8
    {
        for byte, index in samples
        {
            let delta = Math.abs(cast(s32, byte) - cast(s32, expected[index]))
            Swag.require(index % 4 == 3 ? delta == 0 : delta <= 1)
        }
        return
    }

    for index in samples.count / 4
    {
        let a = Slice.loadAt!{f32}(samples, index * 4)
        let b = Slice.loadAt!{f32}(expected, index * 4)
        let exact = reference.pixelFormat == .RGBF32 or reference.pixelFormat == .GrayF32 or index % 4 == 3 or reference.alphaMode == .Premultiplied
        let agrees = exact ? cast #bit(u32, a) == cast #bit(u32, b) : Math.abs(a - b) <= 1.0e-6_f32
        if not agrees
        {
            Console.printf("weighted resize %x% sample % actual % (%) expected % (%)\n", actual.width, actual.height,
                           index, a, cast #bit(u32, a), b, cast #bit(u32, b))
        }
        Swag.require(agrees)
    }
}

const InvertIntegerFormats = [PixelFormat.BGR8, .BGRA8, .RGB8, .RGBA8, .Gray8, .GrayAlpha8, .Gray16, .GrayAlpha16, .RGB16, .RGBA16]

func packedInvertTestImage(format: PixelFormat, alphaMode: AlphaMode, width, height: s32)->Image
{
    var image = Image.create(width, height, format, alphaMode: alphaMode)
    if format.bitDepth() == 8
    {
        for i in image.pixels.count
        {
            image.pixels[i] = cast #wrap(u8, 193 * i + 71 * (i / 19))
        }
    }
    else
    {
        for i in image.pixels.count / 2
        {
            let sample = cast #wrap(u16, 3623 * i + 911 * (i / 17))
            Slice.storeAt(image.pixels.toSlice(), 2 * i, sample)
        }
    }
    return image
}

func verifyPackedChannelWrites(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    const Formats = [PixelFormat.RGB8, .BGR8, .RGB16, .RGBA16, .GrayAlpha8, .GrayAlpha16]
    const Masks = [Image.ChannelMode.Red, .Green, .Blue, .Alpha, .RGB, .RGBA]
    for format in Formats
    {
        let bits = format.bitDepth()
        let channels = cast(u32, format.channels())
        let height = bits == 16 ? 257 : 17
        var input = Image.create(bits == 16 ? 257 : 17, height, format)
        input.setColorEncoding(.Srgb)
        input.metadata.add({tag: "packed channels", signature: 37})
        let pixels = input.pixels.toSlice()
        for pixel in cast(u32, input.width * input.height)
        {
            for channel in channels
            {
                let code = pixel * (151 + channel * 12) + channel * 2771
                let index = pixel * channels + channel
                if bits == 16
                {
                    Slice.storeAt(pixels, 2 * index, cast #wrap(u16, code))
                }
                else
                {
                    pixels[index] = cast #wrap(u8, code)
                }
            }
        }

        for mask in Masks where not format.isGrayscale() or mask == .Alpha
        {
            for source in #typeof(Image.ChannelValueMode)
            {
                var expected = input
                expected.setChannel(mask, source, 173)
                var actual = input
                let before = cast(u64, actual.pixels.buffer)
                if let adapter = hardware
                {
                    Swag.require((try actual.setChannel(mask, source, 173, .Gpu, adapter)) == .Gpu)
                }
                else
                {
                    try actual.setChannelGpu(mask, source, 173, device)
                }
                Swag.require(cast(u64, actual.pixels.buffer) == before)
                assertRearrangedImage(ref actual, ref expected)
                Swag.require(actual.metadata[0].signature == 37)
            }
        }

        if format.hasAlpha()
        {
            var expected = input
            expected.setAlpha(133)
            var actual = input
            if let adapter = hardware
            {
                Swag.require((try actual.setAlpha(133, .Gpu, adapter)) == .Gpu)
            }
            else
            {
                try actual.setChannelGpu(.Alpha, .Color, 133, device)
            }
            assertRearrangedImage(ref actual, ref expected)
            Swag.require(actual.metadata[0].signature == 37)
        }
    }
}

func verifyPackedGrayscaleGpu(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    for format in [PixelFormat.RGB8, .BGR8]
    {
        for width in [1, 2, 3, 7, 17, 257]
        {
            let input = byteKernelTestImage(format, width, 3)
            for blend in [-1_f32, 0, 0.002, 0.37, 0.5, 0.998, 1, 1.2]
            {
                var expected = input
                expected.grayscale(blend)
                var actual = input
                let storage = actual.pixels.storage()
                if let adapter = hardware
                {
                    Swag.require((try actual.grayscale(blend, .Gpu, adapter)) == .Gpu)
                }
                else
                {
                    try actual.grayscaleGpu(device, blend)
                }
                Swag.require(actual.pixels.storage() == storage and actual.metadata[0].signature == 7)
                assertRearrangedImage(ref actual, ref expected)
            }
        }
    }
}

func floatChannelInput(format: PixelFormat)->Image
{
    const Singles = [0_u32, 0x80000000, 1, 0x80000001, 0x00800000, 0xBF7FFFFF, 0x3F800000,
                     0x7F7FFFFF, 0xFF7FFFFF, 0x7F800000, 0xFF800000, 0x7F800001, 0xFFC10003]
    const Halves = [0_u16, 0x8000, 1, 0x8001, 0x0400, 0xBC01, 0x3C00, 0x7BFF,
                    0xFBFF, 0x7C00, 0xFC00, 0x7C01, 0xFE03]
    var image = Image.create(13, 7, format)
    image.metadata.add({tag: "channel input", value: "kept", signature: 372})
    let bytes = image.pixels.toSlice()
    let half = format.bitDepth() == 16
    let size = half ? 2_u64 : 4_u64
    for i in bytes.count / size
    {
        if half
        {
            Slice.storeAt(bytes, i * size, Halves[(i + i / 7) % Halves.count])
        }
        else
        {
            Slice.storeAt(bytes, i * size, Singles[(i + i / 7) % Singles.count])
        }
    }
    return image
}

func verifyFloatChannelWrites(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    for format in [PixelFormat.RGBF16, .RGBAF16, .RGBF32, .RGBAF32]
    {
        let input = floatChannelInput(format)
        for mask in [Image.ChannelMode.Green, .Alpha, .RGBA]
        {
            for mode in [Image.ChannelValueMode.Color, .Alpha]
            {
                var expected = input
                expected.setChannel(mask, mode, 127)
                var actual = input
                let pixels = actual.pixels.buffer
                if let borrowed = hardware
                {
                    Swag.require((try actual.setChannel(mask, mode, 127, .Gpu, borrowed)) == .Gpu)
                }
                else
                {
                    try actual.setChannelGpu(mask, mode, 127, device)
                }
                assertExpandedStorage(ref actual, ref expected)
                Swag.require(actual.pixels.buffer == pixels)
            }
        }

        if format.hasAlpha()
        {
            var expected = input
            expected.setAlpha(63)
            var actual = input
            if let borrowed = hardware
            {
                Swag.require((try actual.setAlpha(63, .Gpu, borrowed)) == .Gpu)
            }
            else
            {
                try actual.setChannelGpu(.Alpha, .Color, 63, device)
            }
            assertExpandedStorage(ref actual, ref expected)
        }
    }
}

func verifyAssociatedAlphaWrites(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    for format in [PixelFormat.RGBA8, .BGRA8, .GrayAlpha8]
    {
        var input = associatedAdjustmentRamp(format).resized(257, 257, .Nearest)
        input.metadata.add({tag: "alpha input", value: "kept", signature: 97})
        for value in [0_u8, 73, 255]
        {
            var expected = input
            expected.setAlpha(value)
            var actual = input
            let pixels = actual.pixels.buffer
            if let borrowed = hardware
            {
                Swag.require((try actual.setAlpha(value, .Gpu, borrowed)) == .Gpu)
            }
            else
            {
                try actual.setChannelGpu(.Alpha, .Color, value, device)
            }
            assertExpandedStorage(ref actual, ref expected)
            Swag.require(actual.pixels.buffer == pixels)
        }

        var rejected = input
        var failure: Swag.Error
        discard catch rejected.setChannelGpu(.RGB, .Color, 93, device) into failure
        Swag.require(failure.value() is ImageProcessingError)
        assertExpandedStorage(ref rejected, ref input)
    }
}
