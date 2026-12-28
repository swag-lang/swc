//! Format: YCbCr 4:4:4 uncompressed HEIF image data.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

struct UncompressedYuvTiles
{
    width, height, bytes, lineStride, componentStride: u64
    planar: bool
}

func decodeUncompressedYuv444(input: [..] const u8, raster: *const Layout, tiling: *const UncompressedYuvTiles)->Image fail
{
    if raster.identityMatrix
    {
        fail UnsupportedFormatError{"HEIF YCbCr uncompressed items require a non-identity color matrix"}
    }

    let layout = ref raster.uncompressed
    let width  = cast(u64, raster.width)
    let source = input.buffer
    var planes = YuvPlanarView{luma: input, chromaB: input, chromaR: input,
                               width: raster.width, height: raster.height, chromaShift: 0,
                               matrix: raster.matrix, studioRange: raster.hasColor and not raster.fullRange}
    let hasAlpha = layout.channels == 4
    var alpha    = source
    var alphaStride: u64
    var storage:     [4] Array!{u8}
    if tiling.planar and layout.columns == 1 and layout.rows == 1
    {
        // A single tile already presents the original three top-down planes, including padding.
        planes.luma    = input[layout.order[0] * tiling.componentStride to]
        planes.chromaB = input[layout.order[1] * tiling.componentStride to]
        planes.chromaR = input[layout.order[2] * tiling.componentStride to]
        planes.lumaStride, planes.chromaStride = tiling.lineStride
        if hasAlpha
        {
            alpha       = source + layout.order[3] * tiling.componentStride
            alphaStride = tiling.lineStride
        }
    }
    else
    {
        let count = width * cast(u64, raster.height)
        for channel in cast(u64, layout.channels)
        {
            storage[channel].reserve(count)
            storage[channel].count = count
        }

        let luma = storage[0].storage()
        let cb   = storage[1].storage()
        let cr   = storage[2].storage()
        let a    = storage[3].storage()
        if hasAlpha
        {
            alpha       = a
            alphaStride = width
        }

        planes.luma    = storage[0].toSlice()
        planes.chromaB = storage[1].toSlice()
        planes.chromaR = storage[2].toSlice()
        planes.lumaStride, planes.chromaStride = width
        for tileY in cast(u64, layout.rows)
        {
            for tileX in cast(u64, layout.columns)
            {
                try checkDecodeCancellation()
                let inputTile  = source + (tileY * layout.columns + tileX) * tiling.bytes
                let outputTile = tileY * tiling.height * width + tileX * tiling.width
                for y in tiling.height
                {
                    let row = inputTile + y * tiling.lineStride
                    let at  = outputTile + y * width
                    if tiling.planar
                    {
                        Memory.copy(luma + at, row + layout.order[0] * tiling.componentStride, tiling.width)
                        Memory.copy(cb + at, row + layout.order[1] * tiling.componentStride, tiling.width)
                        Memory.copy(cr + at, row + layout.order[2] * tiling.componentStride, tiling.width)
                        if hasAlpha
                        {
                            Memory.copy(a + at, row + layout.order[3] * tiling.componentStride, tiling.width)
                        }
                    }
                    else if hasAlpha
                    {
                        splitPackedYuva444(luma + at, cb + at, cr + at, a + at, row, tiling.width, ref layout.order)
                    }
                    else
                    {
                        splitPackedYuv444(luma + at, cb + at, cr + at, row, tiling.width, ref layout.order)
                    }
                }
            }
        }
    }

    var image: Image
    planes.convertToRgb(ref image)
    if hasAlpha
    {
        try copyUncompressedYuvaAlpha(ref image, alpha, alphaStride)
    }

    return #move image
}

private struct PackedYuvShuffle
{
    first, middle, last: Math.Simd.U8x16
}

private func buildPackedYuvShuffles()->[3] PackedYuvShuffle
{
    var result: #returntype
    for channel in 3
    {
        var masks: [3][16] u8
        for ref mask in masks
        {
            for i in 16
            {
                (deref mask)[i] = 128
            }
        }

        for column in 16
        {
            let index = 3 * column + channel
            masks[index / 16][column] = cast(u8, index % 16)
        }

        result[channel] = {cast(Math.Simd.U8x16, masks[0]), cast(Math.Simd.U8x16, masks[1]), cast(Math.Simd.U8x16, masks[2])}
    }

    return result
}

private const PackedYuvShuffles = #run buildPackedYuvShuffles()

#[Swag.Inline]
private func unpackYuvChannel(first, middle, last: Math.Simd.U8x16, pattern: *const PackedYuvShuffle)->Math.Simd.U8x16
{
    return Math.Simd.shuffle(first, pattern.first) |
           Math.Simd.shuffle(middle, pattern.middle) |
           Math.Simd.shuffle(last, pattern.last)
}

private func splitPackedYuv444(luma, cb, cr: [*] u8, input: [*] const u8, width: u64, order: *const ([4] u8))
{
    let yOrder = (deref order)[0]
    let bOrder = (deref order)[1]
    let rOrder = (deref order)[2]

    // Each group of 16 pixels spans three 16-byte source blocks.
    let yPattern = PackedYuvShuffles[yOrder]
    let bPattern = PackedYuvShuffles[bOrder]
    let rPattern = PackedYuvShuffles[rOrder]
    var x: u64
    while x + 16 <= width
    {
        let at     = input + 3 * x
        let first  = Math.Simd.load(at)
        let middle = Math.Simd.load(at + 16)
        let last   = Math.Simd.load(at + 32)
        Math.Simd.store(luma + x, unpackYuvChannel(first, middle, last, ref yPattern))
        Math.Simd.store(cb + x, unpackYuvChannel(first, middle, last, ref bPattern))
        Math.Simd.store(cr + x, unpackYuvChannel(first, middle, last, ref rPattern))
        x += 16
    }

    while x < width
    {
        let at = input + 3 * x
        luma[x] = at[yOrder]
        cb[x]   = at[bOrder]
        cr[x]   = at[rOrder]
        x       += 1
    }
}
