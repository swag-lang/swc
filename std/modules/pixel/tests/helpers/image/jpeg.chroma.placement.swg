#global private

using Core

internal const JpegChromaFixtures = ["h1v1.jpg", "h2v1.jpg", "h2v2.jpg", "jpeg-440-odd.jpg",
                                     "sampling-thirds.jpg", "sampling-thirds-progressive.jpg",
                                     "separate-scans.jpg", "arithmetic-progressive.jpg",
                                     "restart-rows.jpg", "icc-p3.jpg"]

internal func jpegChromaFixture(chroma: Jpg.EncodeChromaMode, progressive: bool)->Array!{u8} fail
{
    var image = Image.create(29, 19, .RGB8)
    for ref sample, index in image.pixels.toSlice()
    {
        deref sample = cast(u8, (index * 47 + index / 317 + (index % 7) * 67) & 255)
    }
    return try image.encodeToBytes("odd.jpg", Jpg.EncodeOptions{chroma: chroma, progressive: progressive, quality: 89})
}

private func verifyJpegChromaGrid(bytes: [..] const u8, device: Gpu.IDevice) fail
    where waits
{
    let expected = try Image.decode("chroma.jpg", bytes, {yuvPlacement: .Cpu})
    var decoder: Jpg.Decoder
    try decoder.init(bytes, {})
    try decoder.start()
    let grid = try decoder.stageChromaMcus()
    var actual = Image.create(expected.width, expected.height, .BGR8)
    try Jpg.reconstructChromaOnDevice(ref actual, ref grid, device)
    assertExpandedStorage(ref actual, ref expected)
}

internal func verifyJpegChromaKernel(device: Gpu.IDevice) fail
    where waits
{
    for name in JpegChromaFixtures
    {
        let bytes = try File.readAllBytes(getTestFixturePath(name))
        try verifyJpegChromaGrid(bytes.toSlice(), device)
    }

    for chroma in [Jpg.EncodeChromaMode.Yuv444, .Yuv422, .Yuv420]
    {
        for progressive in [false, true]
        {
            let bytes = try jpegChromaFixture(chroma, progressive)
            try verifyJpegChromaGrid(bytes.toSlice(), device)
        }
    }
}
