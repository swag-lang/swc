//! Format: Sixteen-bit uncompressed HEIF with subsampled chroma.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

private struct YuvWordLayout
{
    y, cb, cr:     [*] const u8
    lumaStride, chromaStride, chromaStep: u64
    width, height: s32
}

private struct YuvWordFactors
{
    luma, offset, red, greenCb, greenCr, blue: s64
}

private func yuvWordFactors(matrix: YuvMatrix, studio: bool)->YuvWordFactors
{
    // BT.601, BT.709, and BT.2020 coefficients in 16.16 fixed point. Studio-level
    // luma spans 219 × 256 values and chroma spans 224 × 256 around code 32768.
    switch #complete matrix
    {
    case .Bt601:
        return studio ? YuvWordFactors{76607, 4096, 105006, -25775, -53487, 132718} : YuvWordFactors{65536, 0, 91881, -22553, -46802, 116130}

    case .Bt709:
        return studio ? YuvWordFactors{76607, 4096, 117948, -14030, -35061, 138979} : YuvWordFactors{65536, 0, 103206, -12276, -30679, 121609}

    case .Bt2020:
        return studio ? YuvWordFactors{76607, 4096, 110443, -12325, -42793, 140911} : YuvWordFactors{65536, 0, 96639, -10784, -37444, 123299}

    case .Identity:
        unreachable     // Items of RGB components are read apart.
    }
}

func convertUncompressedYuv16(input: [*] const u8, raster: *const Layout, lumaStride, chromaStride, lumaBytes, chromaBytes: u64, mixed: bool)->Image fail
{
    let layout   = ref raster.uncompressed
    let vertical = layout.sampling == 2
    if (raster.width & 1) or (vertical and (raster.height & 1))
    {
        fail UnsupportedFormatError{"HEIF sixteen-bit chroma subsampling requires even subsampled dimensions"}
    }

    var source = YuvWordLayout{y: input, cb: input, cr: input, lumaStride: lumaStride, chromaStride: chromaStride,
                               chromaStep: mixed ? 4_u64 : 2_u64, width: raster.width, height: raster.height}
    if mixed
    {
        let yFirst = layout.order[0] == 0
        let bFirst = layout.order[1] < layout.order[2]
        let chroma = input + (yFirst ? lumaBytes : 0)
        source.y  = input + (yFirst ? 0 : chromaBytes)
        source.cb = chroma + (bFirst ? 0 : 2)
        source.cr = chroma + (bFirst ? 2 : 0)
    }
    else
    {
        let offsets = uncompressedPlaneOffsets(layout.order, lumaBytes, chromaBytes)
        source.y  = input + offsets[0]
        source.cb = input + offsets[1]
        source.cr = input + offsets[2]
    }

    let factors = yuvWordFactors(raster.matrix, raster.hasColor and not raster.fullRange)
    if layout.littleEndian
    {
        return vertical ? (try convertYuvWordRows!{true, true}(ref source, ref factors)) :
               (try convertYuvWordRows!{true, false}(ref source, ref factors))
    }

    return vertical ? (try convertYuvWordRows!{false, true}(ref source, ref factors)) :
           (try convertYuvWordRows!{false, false}(ref source, ref factors))
}

#[Swag.Inline]
private func readYuvWord!{Little: bool}(input: [*] const u8)->u32
{
    #static if Little
    {
        return cast(u32, input[0]) | (cast(u32, input[1]) << 8)
    }
    else
    {
        return (cast(u32, input[0]) << 8) | input[1]
    }
}

private struct YuvWordChromaPair
{
    cb, cr: u32
}

#[Swag.Inline]
private func loadYuvWordChroma!{Little: bool, Vertical: bool}(cb, cr, cbNext, crNext: [*] const u8, at: u64)->YuvWordChromaPair
{
    let b = readYuvWord!{Little}(cb + at)
    let r = readYuvWord!{Little}(cr + at)
    #static if Vertical
    {
        return {3 * b + readYuvWord!{Little}(cbNext + at), 3 * r + readYuvWord!{Little}(crNext + at)}
    }
    else
    {
        return {b, r}
    }
}

#[Swag.Inline]
private func writeYuvWordPixel(output: [*] u16, lumaSample: u32, cb, cr: s64, factors: *const YuvWordFactors)
{
    let luma  = Math.max(0_s64, cast(s64, lumaSample) - factors.offset)
    let value = luma * factors.luma + 32768
    output[0] = cast(u16, Math.clamp((value + factors.red * cr) >> 16, 0_s64, 65535_s64))
    output[1] = cast(u16, Math.clamp((value + factors.greenCb * cb + factors.greenCr * cr) >> 16, 0_s64, 65535_s64))
    output[2] = cast(u16, Math.clamp((value + factors.blue * cb) >> 16, 0_s64, 65535_s64))
}

#[Swag.Inline]
private func interpolateEightYuvWords!{Little: bool, Vertical: bool}(first, next: [*] const u8)->Math.Simd.U16x8
{
    using Math.Simd
    const Middle = cast(U32x4, [1_u32, 2, 3, 4])
    const Right  = cast(U32x4, [2_u32, 3, 4, 5])
    const Odd    = cast(U16x8, [4_u16, 5, 6, 7, 0, 0, 0, 0])
    let source = loadYuvWords!{Little}(first)
    var low    = widenLow(source)
    var high   = widenHigh(source)
    #static if Vertical
    {
        let adjacent = loadYuvWords!{Little}(next)
        low  = 3_u32 * low + widenLow(adjacent)
        high = 3_u32 * high + widenHigh(adjacent)
    }

    let middle = 3_u32 * permute2(low, high, Middle) + (Vertical ? 8_u32 : 2_u32)
    let shift  = Vertical ? 4_u32 : 2_u32
    let even   = cast #bit(S32x4, (middle + low) >> shift)
    let odd    = cast #bit(S32x4, (middle + permute2(low, high, Right)) >> shift)
    let pairs  = packUnsigned(even, odd)
    return interleaveLow(pairs, permute(pairs, Odd))
}

private func convertYuvWordRows!{Little: bool, Vertical: bool}(source: *const YuvWordLayout, factors: *const YuvWordFactors)->Image fail
{
    var result        = Image.create(source.width, source.height, .RGB16)
    let width         = cast(u64, source.width)
    let height        = cast(u64, source.height)
    let chromaHeight  = Vertical ? source.height / 2 : source.height
    let vectorFactors = makeYuvWordVectorFactors(factors)
    let widthInPairs  = width / 2

    for y in height
    {
        try checkDecodeCancellation()
        let row          = cast(s32, Vertical ? y / 2 : y)
        let aboveOrBelow = Math.clamp(row + ((y & 1) ? 1 : -1), 0, chromaHeight - 1)
        let chromaRow    = cast(u64, row) * source.chromaStride
        let adjacentRow  = cast(u64, aboveOrBelow) * source.chromaStride
        let yRow         = source.y + y * source.lumaStride
        let cbRow        = source.cb + chromaRow
        let crRow        = source.cr + chromaRow
        let cbNext       = source.cb + adjacentRow
        let crNext       = source.cr + adjacentRow
        let output       = cast([*] u16, result.pixels.storage() + (height - 1 - y) * cast(u64, result.rowStride))
        let rounding     = Vertical ? 8_u32 : 2_u32
        let shift        = Vertical ? 4_u32 : 2_u32
        var center       = loadYuvWordChroma!{Little, Vertical}(cbRow, crRow, cbNext, crNext, 0)
        var previous     = center
        var column: u64
        while column < widthInPairs
        {
            if column == 1 and source.chromaStep == 2 and column + 7 <= widthInPairs
            {
                // The input vector includes the previous chroma sample and enough lookahead.
                while column + 7 <= widthInPairs
                {
                    let at   = (column - 1) * 2
                    let cb   = interpolateEightYuvWords!{Little, Vertical}(cbRow + at, cbNext + at)
                    let cr   = interpolateEightYuvWords!{Little, Vertical}(crRow + at, crNext + at)
                    let luma = loadYuvWords!{Little}(yRow + 4 * column)
                    convertEightYuvWords(cast([*] u8, output + 6 * column), luma, cb, cr, ref vectorFactors)
                    column += 4
                }

                previous = loadYuvWordChroma!{Little, Vertical}(cbRow, crRow, cbNext, crNext, (column - 1) * 2)
                center   = loadYuvWordChroma!{Little, Vertical}(cbRow, crRow, cbNext, crNext, column * 2)
            }

            var next = center
            if column + 1 < widthInPairs
            {
                next = loadYuvWordChroma!{Little, Vertical}(cbRow, crRow, cbNext, crNext, (column + 1) * source.chromaStep)
            }

            let b  = 3 * center.cb + rounding
            let r  = 3 * center.cr + rounding
            let b0 = cast(s64, (b + previous.cb) >> shift) - 32768
            let r0 = cast(s64, (r + previous.cr) >> shift) - 32768
            let b1 = cast(s64, (b + next.cb) >> shift) - 32768
            let r1 = cast(s64, (r + next.cr) >> shift) - 32768
            writeYuvWordPixel(output + 6 * column, readYuvWord!{Little}(yRow + 4 * column), b0, r0, factors)
            writeYuvWordPixel(output + 6 * column + 3, readYuvWord!{Little}(yRow + 4 * column + 2), b1, r1, factors)
            previous = center
            center   = next
            column   += 1
        }
    }

    return #move result
}

func decodeUncompressedYuv444Words(input: [..] const u8, raster: *const Layout, tiling: *const UncompressedYuvTiles)->Image fail
{
    if raster.identityMatrix
    {
        fail UnsupportedFormatError{"HEIF YCbCr uncompressed items require a non-identity color matrix"}
    }

    if raster.uncompressed.channels == 4
    {
        return raster.uncompressed.littleEndian ? (try decodeYuv444WordTiles!{true, true}(input, raster, tiling)) :
               (try decodeYuv444WordTiles!{false, true}(input, raster, tiling))
    }

    return raster.uncompressed.littleEndian ? (try decodeYuv444WordTiles!{true, false}(input, raster, tiling)) :
           (try decodeYuv444WordTiles!{false, false}(input, raster, tiling))
}

private func decodeYuv444WordTiles!{Little: bool, Alpha: bool}(input: [..] const u8, raster: *const Layout, tiling: *const UncompressedYuvTiles)->Image fail
{
    let layout        = ref raster.uncompressed
    let factors       = yuvWordFactors(raster.matrix, raster.hasColor and not raster.fullRange)
    let channels      = Alpha ? 4_u64 : 3_u64
    let step          = tiling.planar ? 2_u64 : 2 * channels
    let component     = tiling.planar ? tiling.componentStride : 2_u64
    let yOffset       = layout.order[0] * component
    let cbOffset      = layout.order[1] * component
    let crOffset      = layout.order[2] * component
    let alphaOffset   = layout.order[3] * component
    let vectorFactors = makeYuvWordVectorFactors(ref factors)
    let height        = cast(u64, raster.height)
    var result        = Image.create(raster.width, raster.height, Alpha ? .RGBA16 : .RGB16)
    let stride        = cast(u64, result.rowStride)
    for tileY in cast(u64, layout.rows)
    {
        for tileX in cast(u64, layout.columns)
        {
            try checkDecodeCancellation()
            let sourceTile = input.buffer + (tileY * layout.columns + tileX) * tiling.bytes
            let xOffset    = tileX * tiling.width * 2 * channels
            for row in tiling.height
            {
                let source    = sourceTile + row * tiling.lineStride
                let outputRow = height - 1 - (tileY * tiling.height + row)
                let output    = cast([*] u16, result.pixels.storage() + outputRow * stride + xOffset)
                var column: u64
                if tiling.planar
                {
                    while column + 8 <= tiling.width
                    {
                        let at = source + column * 2
                        let y  = loadYuvWords!{Little}(at + yOffset)
                        let cb = loadYuvWords!{Little}(at + cbOffset)
                        let cr = loadYuvWords!{Little}(at + crOffset)
                        #static if Alpha
                        {
                            let a = loadYuvWords!{Little}(at + alphaOffset)
                            convertEightYuvaWords(output + 4 * column, y, cb, cr, a, ref vectorFactors)
                        }
                        else
                        {
                            convertEightYuvWords(cast([*] u8, output + 3 * column), y, cb, cr, ref vectorFactors)
                        }

                        column += 8
                    }
                }

                while column < tiling.width
                {
                    let at     = source + column * step
                    let y      = readYuvWord!{Little}(at + yOffset)
                    let cb     = cast(s64, readYuvWord!{Little}(at + cbOffset)) - 32768
                    let cr     = cast(s64, readYuvWord!{Little}(at + crOffset)) - 32768
                    let target = output + channels * column
                    writeYuvWordPixel(target, y, cb, cr, ref factors)
                    #static if Alpha
                    {
                        target[3] = cast(u16, readYuvWord!{Little}(at + alphaOffset))
                    }

                    column += 1
                }
            }
        }
    }

    return #move result
}

private struct SplitYuvWordFactor
{
    integral, fraction: s32
}

private struct YuvWordVectorFactors
{
    luma, red, greenCb, greenCr, blue: SplitYuvWordFactor
    offset: s32
}

private func splitYuvWordFactor(value: s64)->SplitYuvWordFactor
{
    let integral = (value + 32768) >> 16
    return {cast(s32, integral), cast(s32, value - (integral << 16))}
}

private func makeYuvWordVectorFactors(factors: *const YuvWordFactors)->YuvWordVectorFactors
{
    return {splitYuvWordFactor(factors.luma), splitYuvWordFactor(factors.red),
            splitYuvWordFactor(factors.greenCb), splitYuvWordFactor(factors.greenCr),
            splitYuvWordFactor(factors.blue), cast(s32, factors.offset)}
}

#[Swag.Inline]
private func loadYuvWords!{Little: bool}(input: [*] const u8)->Math.Simd.U16x8
{
    using Math.Simd
    let words = load(cast([*] const u16, input))
    #static if Little == Core.BIG_ENDIAN
    {
        return (words << 8) | (words >> 8)
    }
    else
    {
        return words
    }
}

private struct RgbWordVectors
{
    r, g, b: Math.Simd.S32x4
}

#[Swag.Inline]
private func convertFourYuvWords(y, cb, cr: Math.Simd.U32x4, factors: *const YuvWordVectorFactors)->RgbWordVectors
{
    using Math.Simd
    let luma = Math.max(cast #bit(S32x4, y) - factors.offset, splat(0_s32))
    let u    = cast #bit(S32x4, cb) - 32768_s32
    let v    = cast #bit(S32x4, cr) - 32768_s32

    // Split each coefficient at the closest integer. The signed fractional sum
    // fits 32-bit lanes for all supported matrices and remains combined until rounding.
    let integer  = luma * factors.luma.integral
    let fraction = luma * factors.luma.fraction + 32768_s32
    let r        = integer + v * factors.red.integral + ((fraction + v * factors.red.fraction) >> 16)
    let g        = integer + u * factors.greenCb.integral + v * factors.greenCr.integral +
                   ((fraction + u * factors.greenCb.fraction + v * factors.greenCr.fraction) >> 16)
    let b = integer + u * factors.blue.integral + ((fraction + u * factors.blue.fraction) >> 16)
    return {r, g, b}
}

#[Swag.Inline]
private func convertEightYuvWords(output: [*] u8, y, cb, cr: Math.Simd.U16x8, factors: *const YuvWordVectorFactors)
{
    using Math.Simd
    let low  = convertFourYuvWords(widenLow(y), widenLow(cb), widenLow(cr), factors)
    let high = convertFourYuvWords(widenHigh(y), widenHigh(cb), widenHigh(cr), factors)
    let r    = packUnsigned(low.r, high.r)
    let g    = packUnsigned(low.g, high.g)
    let b    = cast #bit(U8x16, packUnsigned(low.b, high.b))
    storeEightRgbWords(output, r, g, b, 0)
}

#[Swag.Inline]
private func convertEightYuvaWords(output: [*] u16, y, cb, cr, alpha: Math.Simd.U16x8, factors: *const YuvWordVectorFactors)
{
    using Math.Simd
    let low    = convertFourYuvWords(widenLow(y), widenLow(cb), widenLow(cr), factors)
    let high   = convertFourYuvWords(widenHigh(y), widenHigh(cb), widenHigh(cr), factors)
    let r      = packUnsigned(low.r, high.r)
    let g      = packUnsigned(low.g, high.g)
    let b      = packUnsigned(low.b, high.b)
    let rg0    = cast #bit(U32x4, interleaveLow(r, g))
    let rg1    = cast #bit(U32x4, interleaveHigh(r, g))
    let ba0    = cast #bit(U32x4, interleaveLow(b, alpha))
    let ba1    = cast #bit(U32x4, interleaveHigh(b, alpha))
    let pixels = cast([*] u32, output)
    store(pixels, interleaveLow(rg0, ba0))
    store(pixels + 4, interleaveHigh(rg0, ba0))
    store(pixels + 8, interleaveLow(rg1, ba1))
    store(pixels + 12, interleaveHigh(rg1, ba1))
}
