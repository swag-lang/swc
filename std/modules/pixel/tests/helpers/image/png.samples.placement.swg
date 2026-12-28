#global private

using Core

internal const PngSampleFormats: [6] PixelFormat = [.Gray8, .RGB8, .Gray16, .GrayAlpha16, .RGB16, .RGBA16]

internal func pngSampleHasKey(format: PixelFormat)->bool
{
    return format == .Gray8 or format == .RGB8 or format == .Gray16 or format == .RGB16
}

private func pngSampleKey(format: PixelFormat)->[3] u32
{
    if format.bitDepth() == 16
    {
        return [0x4029_u32, 0xA35A, 0xFEEC]
    }
    return [0x29_u32, 0x5A, 0xEC]
}

internal func pngSampleFixtureImage(format: PixelFormat, width: s32 = 19, height: s32 = 5)->Image
{
    var image = Image.create(width, height, format)
    let bytes = image.pixels.toSlice()
    let channels = cast(u64, format.channels())
    let bits = format.bitDepth()
    let key = pngSampleKey(format)
    for pixel in cast(u64, width) * cast(u64, height)
    {
        for channel in channels
        {
            // Include exact key hits and cases where only one low sample bit differs.
            let value = pngSampleHasKey(format) and pixel % 5 <= 1
                ? key[channel] ^ (pixel % 5 == 1 and channel == channels - 1 ? 1_u32 : 0_u32)
                : cast(u32, (pixel * 8719 + channel * 33101 + 273) & 65535)
            let sample = pixel * channels + channel
            if bits == 16
            {
                Math.writeLittleEndian(bytes, sample * 2, cast(u16, value))
            }
            else
            {
                bytes[sample] = cast(u8, value & 255)
            }
        }
    }
    return image
}

internal func appendPngSampleChunk(result: *Array!{u8}, kind: string, bytes: [..] const u8)
{
    result.addBigEndian(cast(u32, bytes.count))
    result.add(kind)
    result.add(bytes)
    var crc: Hash.Crc32
    crc.update(kind)
    crc.update(bytes)
    result.addBigEndian(crc.value())
}

internal func pngSampleFixture(image: *const Image, withKey, interlace: bool)->Array!{u8} fail
{
    let encoded = try image.encodeToBytes("samples.png", Png.EncodeOptions{interlace: interlace})
    if not withKey
    {
        return encoded
    }

    var result: Array!{u8}
    var key: Array!{u8}
    let values = pngSampleKey(image.pixelFormat)
    for channel in image.pixelFormat.channels()
    {
        key.addBigEndian(cast(u16, values[channel]))
    }
    // Insert the color key immediately after the always-present IHDR chunk.
    result.add(encoded.toSlice()[until 33])
    appendPngSampleChunk(ref result, "tRNS", key.toSlice())
    result.add(encoded.toSlice()[33 to])
    return result
}

internal func pngPackedKeyFixture(depth: u8, rowFilter: u8 = 0)->Array!{u8} fail
{
    var result: Array!{u8}
    result.add([137_u8, 80, 78, 71, 13, 10, 26, 10])
    let header = [0_u8, 0, 0, 5, 0, 0, 0, 1, depth, 0, 0, 0, 0]
    appendPngSampleChunk(ref result, "IHDR", header)
    appendPngSampleChunk(ref result, "tRNS", [0_u8, 1])
    // First pixel is gray zero. The second matches the key at every packed depth.
    let row = [rowFilter, cast(u8, 1_u32 << (8 - depth * 2)), 0, 0]
    let rowBytes = cast(u64, (5 * cast(u32, depth) + 7) / 8)
    var zlib: Compress.ZLib
    let packed = try zlib.compress(row[until rowBytes + 1], .Default)
    appendPngSampleChunk(ref result, "IDAT", packed.toSlice())
    appendPngSampleChunk(ref result, "IEND", "")
    return result
}

private func pngSampleIdat(file: [..] const u8)->u64
{
    var offset = 8_u64
    while not Slice.equals(file[offset + 4 until offset + 8], "IDAT")
    {
        offset += 12 + Math.readBigEndian!{u32}(file, offset)
    }
    return offset
}

private func pngSampleScanlines(file: [..] const u8)->Array!{u8} fail
{
    var compressed: Array!{u8}
    var offset = pngSampleIdat(file)
    while Slice.equals(file[offset + 4 until offset + 8], "IDAT")
    {
        let length = cast(u64, Math.readBigEndian!{u32}(file, offset))
        compressed.add(file[offset + 8 until offset + 8 + length])
        offset += length + 12
    }

    var zlib: Compress.ZLib
    return try zlib.decompress(compressed.toSlice(), 256 * 1024)
}

internal func invalidAdam7SampleFilter(file: [..] const u8)->Array!{u8} fail
{
    var rows = try pngSampleScanlines(file)
    rows[0] = 5
    var zlib: Compress.ZLib
    let data = try zlib.compress(rows.toSlice(), .Default)

    var result: Array!{u8}
    result.add(file[until pngSampleIdat(file)])
    appendPngSampleChunk(ref result, "IDAT", data.toSlice())
    appendPngSampleChunk(ref result, "IEND", "")
    return result
}

internal func pngRgba16Adam7AnimationFixture()->Array!{u8} fail
{
    let first = pngSampleFixtureImage(.RGBA16)
    var second = first
    second.pixels[10] ^= 57
    second.pixels[178] ^= 127

    let path = makeTempImagePath(".apng", prefix: "png-placement-")
    defer discard catch File.delete(path)
    var writer = try Png.AnimationWriter.create(path, first.width, first.height, {
        png: {interlace: true}, pixelFormat: .RGBA16})
    try writer.addFrame(first, 17)
    try writer.addFrame(second, 21)
    try writer.end()
    return try File.readAllBytes(path)
}

internal func verifyPngSamplesKernel(device: Gpu.IDevice) fail
    where waits
{
    const Sizes: [5][2] s32 = [[1, 1], [1, 9], [3, 5], [19, 9], [53, 17]]
    for format in PngSampleFormats
    {
        let bits = format.bitDepth()
        let channels = cast(u32, format.channels())
        for size in Sizes
        {
            let input = pngSampleFixtureImage(format, size[0], size[1])
            for adam7 in [false, true]
            {
                let layout = Png.packedPngLayout(cast(u32, input.width), cast(u32, input.height), bits * channels, adam7)
                for hasKey in [false, true] where hasKey ? pngSampleHasKey(format) : bits == 16
                {
                    let fixture = try pngSampleFixture(ref input, hasKey, adam7)
                    let native = try Image.decode("samples.png", fixture.toSlice(), {samplePlacement: .Cpu})
                    let filtered = try pngSampleScanlines(fixture.toSlice())
                    var samples: Array!{u8}
                    samples.resize(layout.count)
                    try Png.defilterPackedPng(filtered.toSlice(), samples.toSlice(), layout.rows, cast(u32, input.height))

                    var output = Image.create(native.width, native.height, native.pixelFormat)
                    let conversion = Png.SampleConversion{sourceChannels: channels, sampleBits: bits, hasKey: hasKey,
                                                          adam7: adam7, key: pngSampleKey(format)}
                    try Png.convertSamplesOnDevice(ref output, samples.toSlice(), conversion, device)
                    assertExpandedStorage(ref output, ref native)
                }
            }
        }
    }

    for depth in [1_u8, 2, 4]
    {
        let fixture = try pngPackedKeyFixture(depth)
        let native = try Image.decode("packed.png", fixture.toSlice(), {samplePlacement: .Cpu})
        let key = 255_u32 / ((1 << depth) - 1)
        let conversion = Png.SampleConversion{sourceChannels: 1, sampleBits: 8, hasKey: true, key: [key, 0, 0]}
        var output = Image.create(5, 1, .GrayAlpha8)
        try Png.convertSamplesOnDevice(ref output, [0_u8, cast(u8, key), 0, 0, 0], conversion, device)
        assertExpandedStorage(ref output, ref native)
    }
}
