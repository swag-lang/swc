#global private

using Core

internal struct PngPackedFixture
{
    encoded, unfiltered, compressed: Array!{u8}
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

private struct PngFixturePass
{
    width, height, x, y, dx, dy: u64
    bottomUp: bool
}

private func appendPngFixturePass(result: *PngPackedFixture, filtered: *Array!{u8}, pass: PngFixturePass,
                                 bits, entries: u32, invalid: bool, width, height: u8)
{
    let maximum = (1_u32 << bits) - 1
    let perByte = 8 / bits
    let stride = (pass.width * bits + 7) / 8
    let first = result.unfiltered.count
    result.unfiltered.resize(first + stride * pass.height)
    let rows = result.unfiltered.toSlice()[first to]
    for ref byte in rows
    {
        deref byte = 255
    }

    for y in pass.height
    {
        let start = (pass.bottomUp ? pass.height - 1 - y : y) * stride
        let actualY = y * pass.dy + pass.y
        let row = rows[start until start + stride]
        for x in pass.width
        {
            let at = x / perByte
            let shift = 8 - (x % perByte + 1) * bits
            let actualX = x * pass.dx + pass.x
            let corrupt = invalid and actualX == width - 1 and actualY == height - 1
            let index = corrupt ? maximum : cast(u32, (actualX * 3 + actualY * 5 + actualX / 7) % entries)
            row[at] = cast(u8, (cast(u32, row[at]) & ~(maximum << shift)) | (index << shift))
        }

        let kind = cast(u8, actualY % 5)
        filtered.add(kind)
        let prior = pass.bottomUp ? start + stride : (y ? start - stride : 0_u64)
        for column in stride
        {
            let left = column ? row[column - 1] : 0_u8
            let above = y ? rows[prior + column] : 0_u8
            let aboveLeft = y and column ? rows[prior + column - 1] : 0_u8
            filtered.add(row[column] - #wrap packedPngFilter(kind, left, above, aboveLeft))
        }
    }
}

internal func pngPackedRowsFixture(width: u8, depth: u8, indexed, alpha: bool, invalid = false,
                                  height: u8 = 5, adam7 = false)->PngPackedFixture fail
{
    let bits = cast(u32, depth)
    let maximum = (1_u32 << bits) - 1
    // Keep an incomplete palette and set padding bits to indexes outside it.
    let entries = indexed ? maximum : maximum + 1
    var result: #returntype
    var filtered: Array!{u8}
    if adam7
    {
        const Passes: [7][4] u64 = [[0, 0, 8, 8], [4, 0, 8, 8], [0, 4, 4, 8], [2, 0, 4, 4],
                                    [0, 2, 2, 4], [1, 0, 2, 2], [0, 1, 1, 2]]
        for pass in Passes
        {
            let x  = pass[0]
            let y  = pass[1]
            let dx = pass[2]
            let dy = pass[3]
            if x >= width or y >= height
            {
                continue
            }

            let layout = PngFixturePass{width: (width - x + dx - 1) / dx, height: (height - y + dy - 1) / dy,
                                        x: x, y: y, dx: dx, dy: dy}
            appendPngFixturePass(ref result, ref filtered, layout, bits, entries, invalid, width, height)
        }
    }
    else
    {
        let layout = PngFixturePass{width: width, height: height, dx: 1, dy: 1, bottomUp: true}
        appendPngFixturePass(ref result, ref filtered, layout, bits, entries, invalid, width, height)
    }

    result.encoded.add([137_u8, 80, 78, 71, 13, 10, 26, 10])
    let header = [0_u8, 0, 0, width, 0, 0, 0, height, depth, indexed ? 3_u8 : 0_u8, 0, 0, cast(u8, adam7)]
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
    result.compressed = try zlib.compress(filtered.toSlice(), .Default)
    appendPngSampleChunk(ref result.encoded, "IDAT", result.compressed.toSlice())
    appendPngSampleChunk(ref result.encoded, "IEND", "")
    return result
}

private func writePackedFrameControl(output: *Array!{u8}, sequence, width, height, x, y: u32)
{
    var control: [26] u8
    Math.writeBigEndian(control, 0, sequence)
    Math.writeBigEndian(control, 4, width)
    Math.writeBigEndian(control, 8, height)
    Math.writeBigEndian(control, 12, x)
    Math.writeBigEndian(control, 16, y)
    Math.writeBigEndian(control, 20, 17_u16)
    Math.writeBigEndian(control, 22, 1000_u16)
    appendPngSampleChunk(output, "fcTL", control)
}

internal func pngPackedAdam7Animation(depth: u8, indexed: bool)->Array!{u8} fail
{
    let first = try pngPackedRowsFixture(17, depth, indexed, true, height: 13, adam7: true)
    let second = try pngPackedRowsFixture(9, depth, indexed, true, height: 7, adam7: true)
    let original = first.encoded.toSlice()
    var offset = 8_u64
    while not Slice.equals(original[offset + 4 until offset + 8], "IDAT")
    {
        offset += 12 + Math.readBigEndian!{u32}(original, offset)
    }
    var result: Array!{u8}
    result.add(original[until offset])
    appendPngSampleChunk(ref result, "acTL", [0_u8, 0, 0, 2, 0, 0, 0, 0])
    writePackedFrameControl(ref result, 0, 17, 13, 0, 0)
    appendPngSampleChunk(ref result, "IDAT", first.compressed.toSlice())
    writePackedFrameControl(ref result, 1, 9, 7, 3, 2)
    var next: Array!{u8}
    next.addBigEndian(2_u32)
    next.add(second.compressed.toSlice())
    appendPngSampleChunk(ref result, "fdAT", next.toSlice())
    appendPngSampleChunk(ref result, "IEND", "")
    return result
}

private func verifyOnePackedPng(device: Gpu.IDevice, width, height, depth: u8, indexed, alpha, adam7: bool) fail
    where waits
{
    let fixture = try pngPackedRowsFixture(width, depth, indexed, alpha, height: height, adam7: adam7)
    let native = try Image.decode("packed.png", fixture.encoded.toSlice())
    let layout = Png.packedPngLayout(width, height, depth, adam7)
    var zlib: Compress.ZLib
    let filtered = try zlib.decompress(fixture.compressed.toSlice(), 16384)
    var rows: Array!{u8}
    rows.resize(layout.count)
    try Png.defilterPackedPng(filtered.toSlice(), rows.toSlice(), layout.rows, height)
    Swag.require(Slice.equals(rows.toSlice(), fixture.unfiltered.toSlice()))
    var result = Image.create(native.width, native.height, native.pixelFormat)
    if indexed
    {
        try Png.expandPaletteOnDevice(ref result, rows.toSlice(), ref fixture.colors, device, depth, adam7)
    }
    else
    {
        let key = 255_u32 / ((1 << depth) - 1)
        let conversion = Png.SampleConversion{sourceChannels: 1, sampleBits: 8, packedDepth: depth,
                                              hasKey: alpha, adam7: adam7, key: [key, 0, 0]}
        try Png.convertSamplesOnDevice(ref result, rows.toSlice(), conversion, device)
    }
    assertExpandedStorage(ref result, ref native)
}

internal func verifyPngPackedKernel(device: Gpu.IDevice) fail
    where waits
{
    for width in [1_u8, 5, 9, 17, 45, 99]
    {
        let paletteHeight = width == 1 ? 1_u8 : 13_u8
        try verifyOnePackedPng(device, width, paletteHeight, 8, true, false, true)
        try verifyOnePackedPng(device, width, paletteHeight, 8, true, true, true)
        for depth in [1_u8, 2, 4]
        {
            for indexed in [false, true]
            {
                for alpha in [false, true]
                {
                    try verifyOnePackedPng(device, width, 5, depth, indexed, alpha, false)
                    let height = width == 1 ? 1_u8 : (width == 5 ? 2_u8 : 13_u8)
                    try verifyOnePackedPng(device, width, height, depth, indexed, alpha, true)
                }
            }
        }
    }
}
