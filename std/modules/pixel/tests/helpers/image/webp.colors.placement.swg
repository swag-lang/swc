#global private

using Core

internal const Vp8ColorFixtures = ["vp8-row-window.webp", "video-001.lossy.webp", "rows.lossy-with-alpha.webp",
                                   "blue-purple-pink-large.normal-filter.lossy.webp",
                                   "blue-purple-pink-large.simple-filter.lossy.webp",
                                   "blue-purple-pink-large.no-filter.lossy.webp"]

internal func vp8PlacementImage()->Image
{
    var image = Image.create(37, 19, .RGBA8)
    for ref sample, index in image.pixels.toSlice()
    {
        deref sample = cast(u8, (index * 47 + index / 317 + (index % 7) * 67) & 255)
    }

    return image
}

internal func verifyVp8ColorKernel(device: Gpu.IDevice) fail
    where waits
{
    for name in Vp8ColorFixtures
    {
        let bytes = try File.readAllBytes(getTestFixturePath(name))
        let expected = try Image.decode("colors.webp", bytes.toSlice(), {yuvPlacement: .Cpu})
        let container = try Webp.parseContainer(bytes.toSlice())
        var decoder: Webp.Vp8Decoder
        try Webp.vp8DecodeFrameHeader(ref decoder, container.image.data)
        try Webp.vp8ParseHeaders(ref decoder)
        var alphaStorage: Array!{u8}
        var alpha: [..] const u8 = []
        if container.alpha.kind
        {
            alpha = try Webp.vp8DecodeAlpha(container.alpha.data, expected.width, expected.height, ref alphaStorage)
        }

        var actual = Image.create(expected.width, expected.height, .RGBA8)
        try Webp.vp8DecodeRows(ref decoder, alpha, ref actual, 1, keepPlanes: true)
        try Webp.convertVp8RgbaOnDevice(ref decoder, alpha, ref actual, device)
        assertExpandedStorage(ref actual, ref expected)
    }
}
