using Core

const FloatInspectionRenditions = [ImageRendition.Composite, .Opaque, .Red, .Green, .Blue, .Alpha]
const FloatInspectionFormats = [PixelFormat.GrayF16, .GrayAlphaF16, .RGBF16, .RGBAF16,
                                .GrayF32, .GrayAlphaF32, .RGBF32, .RGBAF32]

func floatInspectionFixture(format: PixelFormat, encoding: ColorEncoding)->Image
{
    var image = Image.create(17, 7, format)
    image.setColorEncoding(encoding)
    const Samples = [0x0000_0000_u32, 0x8000_0000, 0x0000_0001, 0x8000_0001,
                     0x3380_0000, 0xB380_0000, 0x3B4D_2E1C, 0x3E7F_FFFF,
                     0x3E80_0000, 0x3E80_0001, 0x3EFF_FFFF, 0x3F00_0000,
                     0x3F00_0001, 0x3F40_0000, 0x3F7F_FFFF, 0x3F80_0000,
                     0x3F80_0001, 0x3FC0_0000, 0xBF80_0000, 0x7F80_0000,
                     0xFF80_0000, 0x7F80_0001, 0x7FC0_0000, 0xFFC0_0000]
    let sampleBytes = format.bitDepth() / 8
    for i in image.pixels.count / sampleBytes
    {
        let bits = Samples[(17 * i + i / Samples.count) % Samples.count]
        let index = i * sampleBytes
        if sampleBytes == 2
        {
            Slice.storeAt(image.pixels.toSlice(), index, floatToHalf(cast #bit(f32, bits)))
        }
        else
        {
            Slice.storeAt(image.pixels.toSlice(), index, bits)
        }
    }

    return image
}

func associatedInspectionFixture(format: PixelFormat, exhaustive: bool)->Image
{
    var image = Image.create(exhaustive ? 256 : 17, exhaustive ? 256 : 17, format, alphaMode: .Premultiplied)
    for i in image.pixels.count / 4
    {
        let color = cast #wrap(u8, 151 * i + 37)
        let at = i * 4
        image.pixels[at]     = color
        image.pixels[at + 1] = cast #wrap(u8, 229 * i + 79)
        image.pixels[at + 2] = cast #wrap(u8, 103 * i + 71)
        image.pixels[at + 3] = cast #wrap(u8, exhaustive ? i / 256 : 17 * i + 19)
    }
    return image
}

func verifyPackedIntegerInspection(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    const Formats = [PixelFormat.RGB8, .BGR8, .Gray8, .GrayAlpha8, .Gray16, .GrayAlpha16, .RGB16, .RGBA16]
    const Modes = [ImageRendition.Composite, .Opaque, .Red, .Green, .Blue, .Alpha, .Luminance]
    for format in Formats
    {
        let bits = format.bitDepth()
        let channels = cast(u32, format.channels())
        for alphaMode in [AlphaMode.Straight, .Premultiplied] where alphaMode == .Straight or format == .GrayAlpha8
        {
            let dimension = bits == 16 or alphaMode == .Premultiplied ? 257 : 17
            var image = Image.create(dimension, dimension, format, alphaMode: alphaMode)
            image.setColorEncoding(.Srgb)
            let data = image.pixels.toSlice()
            for pixel in cast(u32, image.width * image.height)
            {
                for channel in channels
                {
                    let index = pixel * channels + channel
                    let sample = alphaMode == .Premultiplied and channel != 0 ? pixel >> 8 : pixel * 17 + channel * 2279
                    if bits == 8
                    {
                        data[index] = cast #wrap(u8, sample)
                    }
                    else
                    {
                        Slice.storeAt(data, index * 2, cast #wrap(u16, sample))
                    }
                }
            }

            for mode in Modes
            {
                if mode == .Luminance and bits == 16 and not format.isGrayscale()
                {
                    continue
                }

                for marks in [false, true] where not marks or mode != .Luminance or format.isGrayscale()
                {
                    let inspection = ImageInspection{rendition: mode, markClipping: marks, thresholds: {0.24373, 0.75631},
                                                     shadowColor: Color.fromArgb(7_u8, 193_u8, 31_u8, 99_u8),
                                                     highlightColor: Color.fromArgb(11_u8, 131_u8, 97_u8, 55_u8)}
                    let native = image.inspected(inspection)
                    var result: Image
                    if let adapter = hardware
                    {
                        let run = try image.inspected(inspection, .Gpu, adapter)
                        Swag.require(run.placement == .Gpu)
                        result = run.image
                    }
                    else
                    {
                        result = try image.inspectedGpu(inspection, device)
                    }

                    Swag.require(result.pixelFormat == .RGBA8 and result.alphaMode == .Straight and result.colorEncoding == .Srgb)
                    Swag.require(Slice.equals(result.pixels.toSlice(), native.pixels.toSlice()))
                }
            }
        }
    }
}

func verifyFloatGrayLuminance(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    const Formats = [PixelFormat.GrayF16, .GrayAlphaF16, .GrayF32, .GrayAlphaF32]
    for format in Formats
    {
        let channels = cast(u32, format.channels())
        let half = format.bitDepth() == 16
        for encoding in [ColorEncoding.Srgb, .Linear]
        {
            var image = half ? Image.create(257, 257, format) : Image.create(11, 259, format)
            image.setColorEncoding(encoding)
            let data = image.pixels.toSlice()
            for i in cast(u32, image.width * image.height)
            {
                if half
                {
                    Slice.storeAt(data, i * channels * 2, cast #wrap(u16, i))
                    if channels == 2
                    {
                        Slice.storeAt(data, (i * channels + 1) * 2, cast #wrap(u16, i * 19))
                    }
                    continue
                }

                let level = i / 11
                const Focus = [0x0000_0006_u32, 0x3E80_0000, 0x3F00_0000, 0x3F40_0000]
                var center: u32
                if level < Focus.count
                {
                    center = Focus[level]
                }
                else
                {
                    // Exercise both sides of every display byte boundary in float32.
                    let byte = cast(u8, level - Focus.count + 1)
                    var low = 0_u32
                    var high = 0x3F80_0000_u32
                    while low < high
                    {
                        let middle = low + (high - low) / 2
                        let sample = cast #bit(f32, middle)
                        let display = encoding == .Linear ? linearToSrgbByte(sample) : normalizedToU8(sample)
                        if display < byte
                        {
                            low = middle + 1
                        }
                        else
                        {
                            high = middle
                        }
                    }
                    center = low
                }
                Slice.storeAt(data, i * channels * 4, center - 5 + i % 11)
                if channels == 2
                {
                    Slice.storeAt(data, (i * channels + 1) * 4, 0x7FC0_0000_u32)
                }
            }

            let extremes = floatInspectionFixture(format, encoding)
            let nan = cast #bit(f32, 0x7FC0_0000_u32)
            let infinity = cast #bit(f32, 0x7F80_0000_u32)
            for source in [image, extremes]
            {
                for settings in [ImageInspection{rendition: .Luminance},
                                 {rendition: .Luminance, markClipping: true, thresholds: {0.25, 0.75}},
                                 {rendition: .Luminance, markClipping: true, thresholds: {0.5, 0.5}},
                                 {rendition: .Luminance, markClipping: true, thresholds: {nan, infinity}},
                                 {rendition: .Luminance, markClipping: true, thresholds: {-infinity, nan}}]
                {
                    let native = source.inspected(settings)
                    var actual: Image
                    if let adapter = hardware
                    {
                        let run = try source.inspected(settings, .Gpu, adapter)
                        Swag.require(run.placement == .Gpu)
                        actual = run.image
                    }
                    else
                    {
                        actual = try source.inspectedGpu(settings, device)
                    }
                    Swag.require(actual.colorEncoding == .Srgb and actual.alphaMode == .Straight)
                    Swag.require(Slice.equals(actual.pixels.toSlice(), native.pixels.toSlice()),
                                 Format.toString("% % %", format, encoding, settings).toString())
                }
            }
        }
    }
}

func verifyFloatColorLuminance(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    let features = device.features()
    let settings = ImageInspection{rendition: .Luminance}
    if not (features.float32Rte and features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve)
    {
        let source = Image.create(2, 1, .RGBF32)
        if let adapter = hardware
        {
            requireError(try source.inspected(settings, .Gpu, adapter), ImageProcessingError)
        }
        else
        {
            requireError(try source.inspectedGpu(settings, device), ImageProcessingError)
        }
        return
    }

    for format in [PixelFormat.RGBF16, .RGBAF16, .RGBF32, .RGBAF32]
    {
        let bytes = format.bitDepth() / 8
        let channels = cast(u32, format.channels())
        for encoding in [ColorEncoding.Srgb, .Linear]
        {
            var image = Image.create(17, 509, format)
            image.setColorEncoding(encoding)
            let data = image.pixels.toSlice()
            for i in cast(u32, data.count / bytes)
            {
                let code = (i * 6053 + i / channels * 5639) & 0xFFFF
                var value = cast(f32, code) / 65535.0
                switch i % 19
                {
                case 0: value = cast #bit(f32, 0xFFC0_0001_u32)
                case 1: value = cast #bit(f32, 0x8000_0000_u32)
                case 2: value = cast #bit(f32, 0x0000_0001_u32)
                case 3: value = 1
                default: break
                }
                if bytes == 2
                {
                    Slice.storeAt(data, i * bytes, floatToHalf(value))
                }
                else
                {
                    Slice.storeAt(data, i * bytes, value)
                }
            }

            let expected = image.inspected(settings)
            var actual: Image
            if let adapter = hardware
            {
                let result = try image.inspected(settings, .Gpu, adapter)
                Swag.require(result.placement == .Gpu)
                actual = result.image
            }
            else
            {
                actual = try image.inspectedGpu(settings, device)
            }
            Swag.require(actual.width == image.width and actual.height == image.height and actual.colorEncoding == .Srgb)
            for value, at in expected.pixels.toSlice()
            {
                let allowed = at % 4 == 3 ? 0_s32 : 1_s32
                Swag.require(Math.abs(cast(s32, value) - cast(s32, actual.pixels[at])) <= allowed)
            }

            // Values outside the supported range fail after shader observation.
            if bytes == 2
            {
                Slice.storeAt(data, 0, floatToHalf(-0.25))
            }
            else
            {
                Slice.storeAt(data, 0, cast #bit(f32, 0x7F80_0000_u32))
            }
            let before = image
            if let adapter = hardware
            {
                requireError(try image.inspected(settings, .Gpu, adapter), ImageProcessingError)
            }
            else
            {
                requireError(try image.inspectedGpu(settings, device), ImageProcessingError)
            }
            Swag.require(Slice.equals(image.pixels.toSlice(), before.pixels.toSlice()))
        }
    }
}
