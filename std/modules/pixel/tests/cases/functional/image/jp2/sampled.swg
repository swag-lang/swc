#global #[Swag.StrictSafety]
#global private

using Core

// A lossless ramp on a 2×2 component grid with reference-grid origin (1, 1).
#test
{
    const Source = "/0//UQApAAAAAAAJAAAABwAAAAEAAAABAAAACQAAAAcAAAAAAAAAAAABBwIC/1IADAAAAAEAAQQEAAH/XAAHQEBISFD/ZAAlAAFDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjP/kAAKAAAAAAAhAAH/k8+0DAj8r8B8IUHzhAAGvwmn31//2Q=="
    let encoded = expect Base64.decode(Source)
    let samples = expect Jp2.decodeSubsampledComponents(encoded.toSlice(), 8, 6, 1)
    Swag.require(samples.count == 8 * 6)
    for y in 6_u64
    {
        let sy = Math.max(1_u64, (y + 1) / 2) - 1
        for x in 8_u64
        {
            let sx = Math.max(1_u64, (x + 1) / 2) - 1
            Swag.require(samples[(5 - y) * 8 + x] == 16 + 7 * sx + 19 * sy)
        }
    }

    requireError(try Jp2.decodeSubsampledComponents(encoded.toSlice(), 7, 6, 1), Errors.InvalidFormatError)
    requireError(try Jp2.decodeSubsampledComponents(encoded.toSlice(), 8, 6, 2), Errors.UnsupportedFormatError)
}

const HalfChroma   = "/0//UQAvAAAAAAAIAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAADBwEBBwICBwIC/1IADAAEAAEAAgQEAAH/XAAKQEBISFBISFD/UwAJAQAABAQAAf9dAAUBQED/UwAJAgABBAQAAf9dAAgCQEBISFD/kAAKAAAAAABTAAH/k8fUCgiWf+UfwHwhwPkBwfUCAA2IXwsLfxCAyM/A+QRD6giD6gcfbuq++dwZrx/DPA5fp9w/IwN1h5GBC4DPtBABzWBRgP/Z"
const HalfChannels = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAABKanAyaAAAABZpaGRyAAAACAAAAAgAAwcHAAAAAAAOY29scgQAAGFueQAAAA9jb2xyAQAAAAAAEAAAAA9jb2xyAQAAAAAAEgAAANFqcDJj/0//UQAvAAAAAAAIAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAADBwEBBwICBwIC/1IADAAEAAEAAgQEAAH/XAAKQEBISFBISFD/UwAJAQAABAQAAf9dAAUBQED/UwAJAgABBAQAAf9dAAgCQEBISFD/kAAKAAAAAABTAAH/k8fUCgiWf+UfwHwhwPkBwfUCAA2IXwsLfxCAyM/A+QRD6giD6gcfbuq++dwZrx/DPA5fp9w/IwN1h5GBC4DPtBABzWBRgP/Z"

func lumaRamp(x, y: s32)->s32 => 71 + (x * 3 + y * 5) % 44

// The components have one, two and three resolutions, and the last two are constant at half size. In a raw
// codestream they are color differences of 128 and 228.
#test
{
    let bytes = expect Base64.decode(HalfChroma)
    let image = expect Image.decode("chroma.j2k", bytes.toSlice())
    assertImage(image, 8, 8, .RGB8)
    for y in 8
    {
        for x in 8
        {
            let luma = lumaRamp(x, y)
            assertPixel(image, x, y, Color.fromRgb(cast(u8, luma + 140), cast(u8, luma - 71), cast(u8, luma)))
        }
    }

    // The components also decode without an interpretation as colors.
    let samples = expect Jp2.decodeIndependentComponents(bytes.toSlice(), 8, 8, 3)
    Swag.require(samples.count == 8 * 8 * 3)
    for y in 8
    {
        for x in 8
        {
            let at = cast(u64, (7 - y) * 8 + x) * 3
            Swag.require(samples[at] == lumaRamp(x, y) and samples[at + 1] == 128 and samples[at + 2] == 228)
        }
    }
}

// The container declares RGB in its second color specification. Its first one has an unknown method, and the
// third one is ignored.
#test
{
    let bytes = expect Base64.decode(HalfChannels)
    let image = expect Image.decode("channels.jp2", bytes.toSlice())
    assertImage(image, 8, 8, .RGB8)
    for y in 8
    {
        for x in 8
        {
            assertPixel(image, x, y, Color.fromRgb(cast(u8, lumaRamp(x, y)), 128, 228))
        }
    }
}

// An image has the size of its components when they all skip the same samples.
#test
{
    const Source = "/0//UQApAAAAAAAJAAAABwAAAAEAAAABAAAACQAAAAcAAAAAAAAAAAABBwIC/1IADAAAAAEAAQQEAAH/XAAHQEBISFD/ZAAlAAFDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjP/kAAKAAAAAAAhAAH/k8+0DAj8r8B8IUHzhAAGvwmn31//2Q=="
    let bytes = expect Base64.decode(Source)
    let image = expect Image.decode("half.j2k", bytes.toSlice())
    assertImage(image, 4, 3, .Gray8)
    for y in 3_u64
    {
        for x in 4_u64
        {
            Swag.require(image.pixels[(2 - y) * 4 + x] == 16 + 7 * x + 19 * y)
        }
    }
}
