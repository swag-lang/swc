#global private

using Core

internal struct PngPackedFixture
{
    encoded, unfiltered: Array!{u8}
    colors: [256] u32
}

private func packedPngFilter(kind: u8, left, above, aboveLeft: u8)->u8
{
    switch kind
    {
    case 0: return 0
    case 1: return left
    case 2: return above
    case 3: return cast(u8, (cast(u32, left) + above) / 2)
    default: return Png.filterPaeth(left, above, aboveLeft)
    }
}

internal func pngPackedRowsFixture(width: u8, depth: u8, indexed, alpha: bool, invalid = false)->PngPackedFixture fail
{
    const Height = 5_u8
    let bits = cast(u32, depth)
    let maximum = (1_u32 << bits) - 1
    let perByte = 8 / bits
    let rowBytes = (cast(u64, width) * bits + 7) / 8
    // Keep an incomplete palette and set padding bits to indexes outside it.
    let entries = indexed ? maximum : maximum + 1
    var result: #returntype
    result.unfiltered.resize(rowBytes * Height)
    let rows = result.unfiltered.toSlice()
    for ref byte in rows
    {
        deref byte = 255
    }

    var filtered: Array!{u8}
    for y in cast(u64, Height)
    {
        let start = (Height - 1 - y) * rowBytes
        let row = rows[start until start + rowBytes]
        for x in cast(u32, width)
        {
            let at = x / perByte
            let shift = 8 - (x % perByte + 1) * bits
            let index = invalid and x == width - 1 ? maximum : (x * 3 + cast(u32, y) * 5 + x / 7) % entries
            let value = (cast(u32, row[at]) & ~(maximum << shift)) | (index << shift)
            row[at] = cast(u8, value)
        }

        let kind = cast(u8, y)
        filtered.add(kind)
        for column in rowBytes
        {
            let left = column ? row[column - 1] : 0_u8
            let above = y ? rows[start + rowBytes + column] : 0_u8
            let aboveLeft = y and column ? rows[start + rowBytes + column - 1] : 0_u8
            filtered.add(row[column] - #wrap packedPngFilter(kind, left, above, aboveLeft))
        }
    }

    result.encoded.add([137_u8, 80, 78, 71, 13, 10, 26, 10])
    let header = [0_u8, 0, 0, width, 0, 0, 0, Height, depth, indexed ? 3_u8 : 0_u8, 0, 0, 0]
    appendPngSampleChunk(ref result.encoded, "IHDR", header)
    if indexed
    {
        var palette: Array!{u8}
        for index in entries
        {
            let r = ((index * 23 + 5) & 255)
            let g = ((index * 197 + 101) & 255)
            let b = ((index * 49 + 21) & 255)
            let a = alpha and index == 0 ? 37_u32 : 255_u32
            palette.add([cast(u8, r), cast(u8, g), cast(u8, b)])
            result.colors[index] = r | (g << 8) | (b << 16) | (a << 24)
        }
        appendPngSampleChunk(ref result.encoded, "PLTE", palette.toSlice())
        if alpha
        {
            appendPngSampleChunk(ref result.encoded, "tRNS", [37_u8])
        }
    }
    else if alpha
    {
        appendPngSampleChunk(ref result.encoded, "tRNS", [0_u8, 1])
    }

    var zlib: Compress.ZLib
    let bytes = try zlib.compress(filtered.toSlice(), .Default)
    appendPngSampleChunk(ref result.encoded, "IDAT", bytes.toSlice())
    appendPngSampleChunk(ref result.encoded, "IEND", "")
    return result
}

internal func verifyPngPackedKernel(device: Gpu.IDevice) fail
    where waits
{
    for width in [1_u8, 5, 9, 17, 45, 99]
    {
        for depth in [1_u8, 2, 4]
        {
            for indexed in [false, true]
            {
                for alpha in [false, true]
                {
                    let fixture = try pngPackedRowsFixture(width, depth, indexed, alpha)
                    let native = try Image.decode("packed.png", fixture.encoded.toSlice())
                    var result = Image.create(native.width, native.height, native.pixelFormat)
                    if indexed
                    {
                        try Png.expandPaletteOnDevice(ref result, fixture.unfiltered.toSlice(), ref fixture.colors, device, depth)
                    }
                    else
                    {
                        let key = 255_u32 / ((1 << depth) - 1)
                        let conversion = Png.SampleConversion{sourceChannels: 1, sampleBits: 8, packedDepth: depth,
                                                              hasKey: alpha, key: [key, 0, 0]}
                        try Png.convertSamplesOnDevice(ref result, fixture.unfiltered.toSlice(), conversion, device)
                    }

                    assertExpandedStorage(ref result, ref native)
                }
            }
        }
    }
}
