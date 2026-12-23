#global internal

using Swag, Core, Pixel

// Builds an encoder input from the RGB bytes `colorAt` gives for each column and row.
//
// Row zero is the first row of the picture bytes, which is the bottom one on screen.
func h264TestFrame(width, height: s32, colorAt: func||(u64, u64)->Color)->Nv12Frame fail
{
    var rgb: Array!{u8}
    rgb.reserve(cast(u64, width) * cast(u64, height) * 3)
    for y in cast(u64, height)
    {
        for x in cast(u64, width)
        {
            let color = colorAt(x, y)
            rgb.add([color.r, color.g, color.b])
        }
    }

    let image = Image.create(width, height, .RGB8, rgb.toSlice())
    var result: Nv12Frame
    try result.convertFrom(ref image)
    return result
}

// Builds a repeating color ramp, displaced and wrapped by `shiftX` and `shiftY`.
func h264ScrolledFrame(width, height: s32, shiftX = 0_u64, shiftY = 0_u64)->Nv12Frame fail
{
    let colorAt = func|width = cast(u64, width), height = cast(u64, height), shiftX, shiftY|(x, y: u64)->Color
    {
        let sampleX = (x + shiftX) % width
        let sampleY = (y + shiftY) % height
        return Color.fromRgb(cast(u8, (sampleX * 7 + sampleY * 3) & 255),
                             cast(u8, (sampleX * 5 + sampleY * 11) & 255),
                             cast(u8, (sampleX * 13 + sampleY * 2) & 255))
    }

    return try h264TestFrame(width, height, colorAt)
}

// Builds a mosaic of flat 4x4 gray tiles, each raised by `bright` levels.
func h264TiledFrame(width, height: s32, bright = 0_s32)->Nv12Frame fail
{
    let colorAt = func|bright|(x, y: u64)->Color
    {
        let value = cast(u8, 30 + cast(s32, (x / 4 * 17 + y / 4 * 31) % 160) + bright)
        return Color.fromRgb(value, value, value)
    }

    return try h264TestFrame(width, height, colorAt)
}

// Builds a detailed picture whose neighbouring blocks never repeat, so motion has one exact match.
func h264TexturedFrame(width, height: s32)->Nv12Frame fail
{
    let colorAt = func(x, y: u64)->Color
    {
        return Color.fromRgb(cast(u8, (x * 73 + y * 29 + x * y * 3) & 255),
                             cast(u8, (x * 31 + y * 97 + x * y * 5) & 255),
                             cast(u8, (x * 53 + y * 17 + x * y * 7) & 255))
    }

    return try h264TestFrame(width, height, colorAt)
}

// Returns whether two decoded pictures hold the same samples.
func isSamePlanarPicture(a, b: *const PlanarFrame)->bool
{
    return a.width == b.width and
           a.height == b.height and
           Slice.equals(a.luma.toSlice(), b.luma.toSlice()) and
           Slice.equals(a.chromaB.toSlice(), b.chromaB.toSlice()) and
           Slice.equals(a.chromaR.toSlice(), b.chromaR.toSlice())
}

// Requires a decoded picture to hold exactly the samples that were encoded.
func requireEncodedSamples(original: *const Nv12Frame, decoded: *const PlanarFrame)
{
    Swag.require(decoded.width == original.width and decoded.height == original.height)
    Swag.require(Slice.equals(decoded.luma.toSlice(), original.luma()))
    let uv = original.chroma()
    for index in decoded.chromaB.count
    {
        Swag.require(decoded.chromaB[index] == uv[index * 2])
        Swag.require(decoded.chromaR[index] == uv[index * 2 + 1])
    }
}

impl Nv12Frame
{
    // Reuses the reader's decoded planes as the next encoder input, without an RGB roundtrip.
    mtd setDecoded(frame: *const PlanarFrame)
    {
        .width  = frame.width
        .height = frame.height
        let lumaSize = cast(u64, .width) * cast(u64, .height)
        .bytes.resize(lumaSize + lumaSize / 2)
        Memory.copy(.bytes.storage(), frame.luma.storage(), lumaSize)
        for pixel in lumaSize / 4
        {
            .bytes[lumaSize + pixel * 2]     = frame.chromaB[pixel]
            .bytes[lumaSize + pixel * 2 + 1] = frame.chromaR[pixel]
        }
    }

    // Copies `source` displaced by 16 columns and 8 rows, leaving the uncovered border black.
    mtd setDisplaced(source: *const Nv12Frame)
    {
        .width  = source.width
        .height = source.height
        let width   = cast(u64, .width)
        let height  = cast(u64, .height)
        let uvStart = width * height
        .bytes.resize(uvStart + uvStart / 2)
        Memory.clear(.bytes.storage(), uvStart)
        for index in uvStart / 2
        {
            .bytes[uvStart + index] = 128
        }

        let original = source.bytes.storage()
        let shifted  = .bytes.storage()
        for row in 8_u64 until height
        {
            Memory.copy(shifted + row * width + 16, original + (row - 8) * width, width - 16)
        }

        for row in 4_u64 until height / 2
        {
            Memory.copy(shifted + uvStart + row * width + 16, original + uvStart + (row - 4) * width, width - 16)
        }
    }
}

impl Nv12Frame
{
    // Adds `deltaU` and `deltaV` to every chroma sample.
    mtd tintChroma(deltaU, deltaV: s32)
    {
        let start = cast(u64, .width) * cast(u64, .height)
        for index in (.bytes.count - start) / 2
        {
            let offset = start + index * 2
            .bytes[offset]     = cast(u8, cast(s32, .bytes[offset]) + deltaU)
            .bytes[offset + 1] = cast(u8, cast(s32, .bytes[offset + 1]) + deltaV)
        }
    }
}
