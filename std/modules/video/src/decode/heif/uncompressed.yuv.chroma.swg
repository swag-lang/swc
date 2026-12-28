//! Format: Planar and semi-planar uncompressed HEIF YCbCr at 4:2:0 and 4:2:2.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

func decodeUncompressedYuvSubsampled!{SampleBytes: u64}(encoded: [..] const u8, origin: u64, raster: *const Layout, budget: u64)->Image fail
{
    let layout = ref raster.uncompressed
    if layout.columns != 1 or layout.rows != 1 or layout.compression.unit == 3 or raster.identityMatrix
    {
        fail UnsupportedFormatError{"HEIF subsampled planes require one tile, a YCbCr matrix, and whole-tile compression"}
    }

    let width  = cast(u64, raster.width)
    let height = cast(u64, raster.height)
    let packed = layout.interleave == .Packed422
    let interleavedChroma = layout.interleave == .Mixed
    if packed and width % 2
    {
        fail UnsupportedFormatError{"HEIF packed 4:2:2 profiles require even width"}
    }

    let chromaWidth  = (width + 1) / 2
    let fullHeight   = layout.sampling == 1
    let chromaHeight = fullHeight ? height : (height + 1) / 2
    let lumaStride   = alignedUncompressedSize(width * SampleBytes * (packed ? 2 : 1), layout.rowAlign)
    let chromaStride = alignedUncompressedSize(chromaWidth * SampleBytes * (interleavedChroma ? 2 : 1), layout.rowAlign)
    let chromaPlanes = packed ? 0_u64 : interleavedChroma ? 1_u64 : 2_u64
    if lumaStride > budget / height
    {
        fail InvalidFormatError{"HEIF subsampled luma rows exceed their storage"}
    }

    let lumaBytes = lumaStride * height
    if chromaPlanes and chromaStride > (budget - lumaBytes) / chromaHeight / chromaPlanes
    {
        fail InvalidFormatError{"HEIF subsampled chroma rows exceed their storage"}
    }

    let chromaBytes = chromaStride * chromaHeight
    let tileBytes   = alignedUncompressedSize(lumaBytes + chromaPlanes * chromaBytes, layout.tileAlign)
    if tileBytes > budget
    {
        fail InvalidFormatError{"HEIF subsampled tile exceeds its storage"}
    }

    var expanded: Array!{u8}
    var input = encoded
    if layout.compression.method
    {
        try expandUncompressedPayload(ref expanded, encoded, origin, ref layout.compression, 1, tileBytes)
        input = expanded.toSlice()
    }

    if input.count != tileBytes
    {
        fail InvalidFormatError{"HEIF subsampled payload does not match its image geometry"}
    }

    let source = input.buffer
    #static if SampleBytes == 2
    {
        return try convertUncompressedYuv16(source, raster, lumaStride, chromaStride, lumaBytes, chromaBytes, interleavedChroma)
    }

    var planes = YuvPlanarView{luma: input, chromaB: input, chromaR: input,
                               width: raster.width, height: raster.height, chromaShift: 1,
                               fullHeightChroma: fullHeight, lumaStride: lumaStride,
                               matrix: raster.matrix, studioRange: raster.hasColor and not raster.fullRange}
    var luma, cb, cr: Array!{u8}
    if packed or interleavedChroma
    {
        let count = chromaWidth * chromaHeight
        cb.reserve(count)
        cr.reserve(count)
        cb.count, cr.count  = count
        planes.chromaB      = cb.toSlice()
        planes.chromaR      = cr.toSlice()
        planes.chromaStride = chromaWidth
    }

    if packed
    {
        let count = width * height
        luma.reserve(count)
        luma.count = count
        let yBytes = luma.storage()
        let bBytes = cb.storage()
        let rBytes = cr.storage()
        let order  = layout.order
        for row in height
        {
            try checkDecodeCancellation()
            let inputRow = source + row * lumaStride
            let yRow     = yBytes + row * width
            let bRow     = bBytes + row * chromaWidth
            let rRow     = rBytes + row * chromaWidth
            splitPacked422(yRow, bRow, rRow, inputRow, chromaWidth, order)
        }

        planes.luma       = luma.toSlice()
        planes.lumaStride = width
    }
    else if interleavedChroma
    {
        let lumaFirst   = layout.order[0] == 0
        let crFirst     = layout.order[2] < layout.order[1]
        let chromaInput = source + (lumaFirst ? lumaBytes : 0)
        let even        = crFirst ? cr.storage() : cb.storage()
        let odd         = crFirst ? cb.storage() : cr.storage()
        for row in chromaHeight
        {
            try checkDecodeCancellation()
            let at = row * chromaWidth
            splitUncompressedChroma(even + at, odd + at, chromaInput + row * chromaStride, chromaWidth)
        }

        planes.luma = input[(lumaFirst ? 0 : chromaBytes) to]
    }
    else
    {
        let offsets = uncompressedPlaneOffsets(layout.order, lumaBytes, chromaBytes)
        planes.luma         = input[offsets[0] to]
        planes.chromaB      = input[offsets[1] to]
        planes.chromaR      = input[offsets[2] to]
        planes.chromaStride = chromaStride
    }

    var image: Image
    planes.convertToRgb(ref image)
    return #move image
}

func uncompressedPlaneOffsets(positions: [4] u8, lumaBytes, chromaBytes: u64)->[3] u64
{
    var offsets: #returntype
    offsets[0] = positions[0] * chromaBytes
    offsets[1] = positions[1] > positions[0] ? lumaBytes : 0
    offsets[2] = positions[2] > positions[0] ? lumaBytes : 0
    if positions[1] < positions[2]
    {
        offsets[2] += chromaBytes
    }
    else
    {
        offsets[1] += chromaBytes
    }

    return offsets
}

private func splitUncompressedChroma(even, odd: [*] u8, input: [*] const u8, count: u64)
{
    let mask = Math.Simd.splat(255_u16)
    var x: u64
    while x + 16 <= count
    {
        let words = cast([*] const u16, input + 2 * x)
        let first = Math.Simd.load(words)
        let next  = Math.Simd.load(words + 8)
        let low   = Math.Simd.packUnsigned(cast #bit(Math.Simd.S16x8, first & mask), cast #bit(Math.Simd.S16x8, next & mask))
        let high  = Math.Simd.packUnsigned(cast #bit(Math.Simd.S16x8, first >> 8), cast #bit(Math.Simd.S16x8, next >> 8))
        Math.Simd.store(even + x, Core.BIG_ENDIAN ? high : low)
        Math.Simd.store(odd + x, Core.BIG_ENDIAN ? low : high)
        x += 16
    }

    while x < count
    {
        even[x] = input[2 * x]
        odd[x]  = input[2 * x + 1]
        x       += 1
    }
}

#[Swag.Inline]
private func gatherPacked422Luma(first, next, order: Math.Simd.U8x16)->Math.Simd.U8x16
{
    let left  = cast #bit(Math.Simd.U64x2, Math.Simd.shuffle(first, order))
    let right = cast #bit(Math.Simd.U64x2, Math.Simd.shuffle(next, order))
    return cast #bit(Math.Simd.U8x16, Math.Simd.interleaveLow(left, right))
}

#[Swag.Inline]
private func gatherPacked422Chroma(first, second, third, fourth, order: Math.Simd.U8x16)->Math.Simd.U8x16
{
    let a     = cast #bit(Math.Simd.U32x4, Math.Simd.shuffle(first, order))
    let b     = cast #bit(Math.Simd.U32x4, Math.Simd.shuffle(second, order))
    let c     = cast #bit(Math.Simd.U32x4, Math.Simd.shuffle(third, order))
    let d     = cast #bit(Math.Simd.U32x4, Math.Simd.shuffle(fourth, order))
    let left  = cast #bit(Math.Simd.U64x2, Math.Simd.interleaveLow(a, b))
    let right = cast #bit(Math.Simd.U64x2, Math.Simd.interleaveLow(c, d))
    return cast #bit(Math.Simd.U8x16, Math.Simd.interleaveLow(left, right))
}

private func splitPacked422(luma, cb, cr: [*] u8, input: [*] const u8, count: u64, order: [4] u8)
{
    let y0     = order[0]
    let y1     = order[3]
    let b      = order[1]
    let r      = order[2]
    let yOrder = cast(Math.Simd.U8x16, [y0, y1, y0 + 4, y1 + 4, y0 + 8, y1 + 8, y0 + 12, y1 + 12,
                                        128, 128, 128, 128, 128, 128, 128, 128])
    let bOrder = cast(Math.Simd.U8x16, [b, b + 4, b + 8, b + 12, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128])
    let rOrder = cast(Math.Simd.U8x16, [r, r + 4, r + 8, r + 12, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128])
    var x: u64
    while x + 16 <= count
    {
        let at     = input + 4 * x
        let first  = Math.Simd.load(at)
        let second = Math.Simd.load(at + 16)
        let third  = Math.Simd.load(at + 32)
        let fourth = Math.Simd.load(at + 48)
        Math.Simd.store(luma + 2 * x, gatherPacked422Luma(first, second, yOrder))
        Math.Simd.store(luma + 2 * x + 16, gatherPacked422Luma(third, fourth, yOrder))
        Math.Simd.store(cb + x, gatherPacked422Chroma(first, second, third, fourth, bOrder))
        Math.Simd.store(cr + x, gatherPacked422Chroma(first, second, third, fourth, rOrder))
        x += 16
    }

    while x < count
    {
        let group = input + 4 * x
        luma[2 * x]     = group[y0]
        luma[2 * x + 1] = group[y1]
        cb[x]           = group[b]
        cr[x]           = group[r]
        x               += 1
    }
}
