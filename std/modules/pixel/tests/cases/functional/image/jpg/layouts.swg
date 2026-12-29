#global #[Swag.StrictSafety]
#global private

using Core

// Inserts marker segments right after the start of the image.
func insertSegments(name: string, segments: [..] const u8)->Array!{u8}
{
    let bytes = expect File.readAllBytes(getTestFixturePath(name))
    var result: #returntype
    result.add(bytes.toSlice()[until 2])
    result.add(segments)
    result.add(bytes.toSlice()[2 until])
    return result
}

// Direct RGB components can be subsampled like luma and chroma, in one or several scans.
#test
{
    const DirectRgb: [16] u8 = [0xFF, 0xEE, 0, 14, 'A', 'd', 'o', 'b', 'e', 0, 100, 0, 0, 0, 0, 0]
    for name in ["h2v1.jpg", "h2v2.jpg", "restart-sequential.jpg", "restart-progressive.jpg"]
    {
        let stored    = expect File.readAllBytes(getTestFixturePath(name))
        let expected  = expect Image.decode(name, stored.toSlice(), {keepJpegRgbSamples: true})
        let converted = expect Image.decode(name, stored.toSlice())
        let image     = expect Image.decode(name, insertSegments(name, DirectRgb).toSlice())
        Swag.require(image.width == expected.width and image.height == expected.height)
        Swag.require(Slice.equals(image.pixels.toSlice(), expected.pixels.toSlice()))
        Swag.require(not Slice.equals(image.pixels.toSlice(), converted.pixels.toSlice()))
    }
}

// The usual Huffman table of twelve-bit images lists sixteen categories, whose last one stays unused.
#test
{
    const Table: [22] u8 = [0xFF, 0xC4, 0, 20, 3, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 16]
    let expected = expect Image.load(getTestFixturePath("deep-sequential.jpg"))
    let image    = expect Image.decode("deep.jpg", insertSegments("deep-sequential.jpg", Table).toSlice())
    Swag.require(Slice.equals(image.pixels.toSlice(), expected.pixels.toSlice()))
}

// JPEG-LS shares the file extension of some archives, and its refusal names it.
#test
{
    const Stream: [27] u8 = [0xFF, 0xD8, 0xFF, 0xF7, 0, 11, 8, 0, 1, 0, 1, 1, 1, 0x11, 0,
                             0xFF, 0xDA, 0, 8, 1, 1, 0, 0, 0, 0, 0xFF, 0xD9]
    requireError(try Image.decode("lossless.jpg", Stream), Errors.UnsupportedFormatError, "JPEG-LS compression is not supported")
}
