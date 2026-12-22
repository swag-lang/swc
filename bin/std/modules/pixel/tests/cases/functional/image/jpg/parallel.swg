using Swag, Core

// A smooth picture with a band of noise gives the parts of a scan unequal lengths. The width and
// the height leave a partial MCU at both edges.
private func unevenImage(format: PixelFormat)->Image
{
    const Width  = 1031
    const Height = 523
    var image  = Image.create(Width, Height, .RGB8)
    var state  = 0x2545_F491_u32
    let pixels = image.pixels.storage()
    for y in Height
    {
        for x in Width
        {
            state = state * #wrap 1664525 + #wrap 1013904223
            let noise = y > 180 and y < 260 ? cast(s32, state >> 27) : 0
            let pixel = pixels + (y * Width + x) * 3
            pixel[0] = cast(u8, (x / 5 + noise) & 255)
            pixel[1] = cast(u8, (y / 3 + x / 9) & 255)
            pixel[2] = cast(u8, (200 - y / 4 + noise) & 255)
        }
    }

    image.convertTo(format)
    return image
}

// A fill byte in front of the last marker is valid. It hides the length of the scan, so that
// the decoder reads the codes in one part.
private func withFillByte(bytes: [..] const u8)->Array!{u8}
{
    var result: #returntype
    result.add(bytes[until bytes.count - 2])
    result.add(0xFF_u8)
    result.add(bytes[bytes.count - 2 to])
    return result
}

#test
{
    let colors = unevenImage(.RGB8)
    let gray   = unevenImage(.Gray8)
    for source, plane in [ref colors, ref gray]
    {
        for chroma in [Jpg.EncodeChromaMode.Yuv444, .Yuv422, .Yuv420]
        {
            for quality in [30_u8, 97]
            {
                let sequential  = expect source.encodeToBytes("parallel.jpg", Jpg.EncodeOptions{quality, chroma})
                let progressive = expect source.encodeToBytes("parallel.jpg", Jpg.EncodeOptions{quality, chroma, true})
                let whole       = withFillByte(sequential.toSlice())
                let options     = DecodeOptions{keepJpegGrayscale: plane == 1}
                let expected    = expect Image.decode("parallel.jpg", whole.toSlice(), options)
                for bytes in [ref sequential, ref progressive]
                {
                    let actual = expect Image.decode("parallel.jpg", bytes.toSlice(), options)
                    Swag.require(actual.width == source.width and actual.height == source.height)
                    Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
                }

                var rgb, expectedRgb: Image
                expect Jpg.decodeRgbInto(ref rgb, sequential.toSlice())
                expect Jpg.decodeRgbInto(ref expectedRgb, whole.toSlice())
                Swag.require(Slice.equals(rgb.pixels.toSlice(), expectedRgb.pixels.toSlice()))
            }
        }
    }
}

// Pillow 13.0.0 stored these coefficients in ten scans, five of which refine earlier ones.
// The checksum comes from the serial decoder.
#test
{
    let image = expect Image.load(getTestFixturePath("progressive-refinement-rows.jpg"))
    Swag.require(image.width == 1031 and image.height == 263 and image.pixelFormat == .BGR8)
    Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == 2623754895)
}

// A damaged stream fails in the same way whether or not workers share it.
#test
{
    let image = unevenImage(.RGB8)
    for progressive in [false, true]
    {
        let bytes = expect image.encodeToBytes("damaged.jpg", Jpg.EncodeOptions{quality: 80, progressive: progressive})
        var errorOutcome: Swag.Error
        catch { discard try Image.decode("damaged.jpg", bytes.toSlice()[until bytes.count / 2]) } into errorOutcome
        Swag.require(errorOutcome.value() is InvalidFormatError)
    }
}
