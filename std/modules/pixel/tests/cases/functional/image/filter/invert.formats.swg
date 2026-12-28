#global private

using Swag, Core

func makeInvertImage(format: PixelFormat, mode: AlphaMode, encoding: ColorEncoding)->Image
{
    with var image = Image.create(5, 3, format, alphaMode: mode)
    {
        .setColorEncoding(encoding)
        var metadata: ImageMetadata
        metadata.signature = 42
        metadata.tag       = "invert"
        metadata.value.add(0x5A_u8)
        .metadata.add(#move metadata)
        return image
    }
}

func checkInvertSamples!{Sample}(image: *Image, expected: [..] const u8)
{
    let layout   = image.layout()
    let encoding = image.colorEncoding
    let channels = cast(u64, layout.pixelFormat.channels())
    let hasAlpha = layout.pixelFormat.hasAlpha()
    image.invert()

    Swag.require(image.width == layout.width and image.height == layout.height)
    Swag.require(image.rowStride == layout.rowStride and image.byteCount == expected.count)
    Swag.require(image.pixelFormat == layout.pixelFormat and
                 image.alphaMode == layout.alphaMode and
                 image.colorEncoding == encoding)
    Swag.require(image.metadata.count == 1)
    Swag.require(image.metadata[0].signature == 42 and image.metadata[0].isTag("invert"))
    Swag.require(image.metadata[0].value.count == 1 and image.metadata[0].value[0] == 0x5A)

    for sample in expected.count / #sizeof(Sample)
    {
        let offset = sample * #sizeof(Sample)
        let got    = Slice.loadAt!{Sample}(image.pixels.toSlice(), offset)
        let want   = Slice.loadAt!{Sample}(expected, offset)
        #static if Sample == f32
        {
            let alpha   = hasAlpha and (sample + 1) % channels == 0
            let matches = alpha ? cast #bit(u32, got) == cast #bit(u32, want) : Math.abs(got - want) <= 1e-6
        }
        else
        {
            let matches = got == want
        }

        if not matches
        {
            Console.printf("invert format %, alpha %, encoding %, pixel %, channel %: expected %, got %\n",
                           layout.pixelFormat,
                           layout.alphaMode,
                           encoding,
                           sample / channels,
                           sample % channels,
                           want,
                           got)
            Swag.require(false)
        }
    }
}

func checkIntegerInvert!{Sample}(format: PixelFormat, mode: AlphaMode, encoding: ColorEncoding, maxSample: Sample)
{
    var image = makeInvertImage(format, mode, encoding)
    var expected: Array!{u8}
    expected.resize(image.byteCount)

    let channels = cast(u64, format.channels())
    let hasAlpha = format.hasAlpha()
    let maximum  = cast(u64, maxSample)
    for pixel in image.byteCount / image.bytesPerPixel
    {
        let alpha = maximum * (pixel % 4) / 3
        let limit = mode == .Premultiplied ? alpha : maximum
        for channel in channels
        {
            let isAlpha = hasAlpha and channel + 1 == channels
            let color   = limit * ((pixel + channel) % 5) / 4
            let offset  = (pixel * channels + channel) * #sizeof(Sample)
            Slice.storeAt(image.pixels.toSlice(), offset, cast(Sample, isAlpha ? alpha : color))
            Slice.storeAt(expected.toSlice(), offset, cast(Sample, isAlpha ? alpha : limit - color))
        }
    }

    checkInvertSamples!{Sample}(ref image, expected.toSlice())
}

func checkFloatInvert!{Sample}(format: PixelFormat, mode: AlphaMode, encoding: ColorEncoding)
{
    func encode(value: f32)->Sample
    {
        #static if Sample == f32
        {
            return value
        }
        else
        {
            return floatToHalf(value)
        }
    }

    const StraightColor: [5] f32 = [-0.5, 0, 0.25, 1, 1.5]
    const Coverage:      [4] f32 = [0, 0.25, 0.5, 1]
    var image = makeInvertImage(format, mode, encoding)
    var expected: Array!{u8}
    expected.resize(image.byteCount)

    let channels = cast(u64, format.channels())
    let hasAlpha = format.hasAlpha()
    for pixel in image.byteCount / image.bytesPerPixel
    {
        let alpha = Coverage[pixel % Coverage.count]
        let limit = mode == .Premultiplied ? alpha : 1.0
        for channel in channels
        {
            let isAlpha = hasAlpha and channel + 1 == channels
            let pattern = (pixel + channel) % StraightColor.count
            let color   = mode == .Premultiplied ? limit * cast(f32, pattern) * 0.25 : StraightColor[pattern]
            let offset  = (pixel * channels + channel) * #sizeof(Sample)
            Slice.storeAt(image.pixels.toSlice(), offset, encode(isAlpha ? alpha : color))
            Slice.storeAt(expected.toSlice(), offset, encode(isAlpha ? alpha : limit - color))
        }
    }

    checkInvertSamples!{Sample}(ref image, expected.toSlice())
}

// Match every packed format, alpha association and encoding against stored samples.
#test
{
    let descriptor = assume cast(*const TypeInfoEnum, #typeof(PixelFormat))
    var scenarios  = 0
    for item in unwrap descriptor.values
    {
        let format = deref cast(*const PixelFormat, unwrap item.value)
        if not format.isPacked()
        {
            continue
        }

        for mode in [AlphaMode.Straight, .Premultiplied] where mode == .Straight or format.hasAlpha()
        {
            for encoding in [ColorEncoding.Unspecified, .Srgb, .Linear] where encoding != .Linear or format.isFloat()
            {
                scenarios += 1
                if format.isFloat()
                {
                    switch format.bitDepth()
                    {
                    case 16: checkFloatInvert!{u16}(format, mode, encoding)
                    case 32: checkFloatInvert!{f32}(format, mode, encoding)
                    default: Swag.require(false, "add an invert oracle for this floating sample depth")
                    }
                }
                else
                {
                    switch format.bitDepth()
                    {
                    case 8:  checkIntegerInvert(format, mode, encoding, 255_u8)
                    case 16: checkIntegerInvert(format, mode, encoding, 65535_u16)
                    default: Swag.require(false, "add an invert oracle for this integer sample depth")
                    }
                }
            }
        }
    }

    Swag.require(scenarios == 66, "update the Pixel coverage matrix when the packed format inventory changes")
}

#test
{
    var image: Image
    image.invert()
    Swag.require(image.width == 0 and image.height == 0 and image.pixels.isEmpty())
}
