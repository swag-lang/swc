#global internal
#global namespace Vp8

using Core, Math.Simd

// The eight interpolation phases from RFC 6386, section 18.2. The horizontal pass
// clips to bytes before the vertical pass uses those samples.
private const SubpixelTaps: [8] [6] s32 = [
    [0, 0, 128, 0, 0, 0],
    [0, -6, 123, 12, -1, 0],
    [2, -11, 108, 36, -8, 1],
    [0, -9, 93, 50, -6, 0],
    [3, -16, 77, 77, -16, 3],
    [0, -6, 50, 93, -9, 0],
    [1, -8, 36, 108, -11, 2],
    [0, -1, 12, 123, -6, 0]]

// Versions 1 through 3 use the two center taps for bilinear motion compensation.
private const BilinearTaps: [8] [6] s32 = [
    [0, 0, 128, 0, 0, 0],
    [0, 0, 112, 16, 0, 0],
    [0, 0, 96, 32, 0, 0],
    [0, 0, 80, 48, 0, 0],
    [0, 0, 64, 64, 0, 0],
    [0, 0, 48, 80, 0, 0],
    [0, 0, 32, 96, 0, 0],
    [0, 0, 16, 112, 0, 0]]

#[Swag.Inline]
private func(SIZE: s32) tapProduct(source: const [*] u8, weight: s32)->S16x8
{
    var values: U8x16
    #static if SIZE == 4
    {
        values = cast #bit(U8x16, splat(cast(const [*] u32, source)[0]))
    }
    else
    {
        values = cast #bit(U8x16, splat(cast(const [*] u64, source)[0]))
    }

    return cast #bit(S16x8, widenLow(values)) * cast(s16, weight)
}

#[Swag.Inline]
private func(SIZE: s32) filterSamples(source: const [*] u8, step: s32, taps: const [*] s32)->S16x8
{
    // Include the two negative products before accumulating the positive ones.
    // Saturation at 32767 still rounds to the same clipped sample, 255.
    let negative = tapProduct!{SIZE}(source + step, taps[1]) + tapProduct!{SIZE}(source + 4 * step, taps[4])
    var result   = negative + 64_s16
    result = addSaturating(result, tapProduct!{SIZE}(source, taps[0]))
    result = addSaturating(result, tapProduct!{SIZE}(source + 2 * step, taps[2]))
    result = addSaturating(result, tapProduct!{SIZE}(source + 3 * step, taps[3]))
    result = addSaturating(result, tapProduct!{SIZE}(source + 5 * step, taps[5]))
    return result >> 7
}

#[Swag.Inline]
private func(SIZE: s32) filterSpan(destination: [*] u8, source: const [*] u8, step: s32, taps: const [*] s32)
{
    let first = filterSamples!{SIZE}(source, step, taps)
    #static if SIZE == 16
    {
        let second = filterSamples!{SIZE}(source + 8, step, taps)
        store(destination, packUnsigned(first, second))
    }
    else if SIZE == 8
    {
        storeLow8(destination, packUnsigned(first, first))
    }
    else
    {
        storeLow4(destination, packUnsigned(first, first))
    }
}

private func(SIZE: s32) interpolateBlock(destination: [*] u8, source: const [*] u8, stride, rows, x, y, phaseX, phaseY: s32, bilinear: bool)
{
    const ScratchStride     = 16
    const DestinationStride = 32
    let insideX = x >= 0 and x <= stride - SIZE
    if not phaseX and not phaseY and insideX and y >= 0 and y <= rows - SIZE
    {
        let first = source + y * stride + x
        for row in SIZE
        {
            Memory.copy(destination + row * DestinationStride, first + row * stride, cast(u64, SIZE))
        }

        return
    }

    var horizontal: [21] [ScratchStride] u8
    let horizontalTaps = bilinear ? &BilinearTaps[phaseX][0] : &SubpixelTaps[phaseX][0]
    let xTaps          = cast(const [*] s32, horizontalTaps)
    let start          = phaseY ? -2 : 0
    let end            = phaseY ? SIZE + 3 : SIZE
    let insideTaps     = x >= 2 and x <= stride - SIZE - 3
    for row in start until end
    {
        let line = source + Math.clamp(y + row, 0, rows - 1) * stride
        let out  = phaseY ? cast([*] u8, &horizontal[row - start][0]) : destination + row * DestinationStride
        if not phaseX and insideX
        {
            Memory.copy(out, line + x, cast(u64, SIZE))
        }
        else if not phaseX
        {
            for column in SIZE
            {
                out[column] = line[Math.clamp(x + column, 0, stride - 1)]
            }
        }
        else if insideTaps
        {
            filterSpan!{SIZE}(out, line + x - 2, 1, xTaps)
        }
        else
        {
            for column in SIZE
            {
                var value = 64
                for tap in 6
                {
                    value += xTaps[tap] * cast(s32, line[Math.clamp(x + column + tap - 2, 0, stride - 1)])
                }

                out[column] = Webp.vp8Clip8(value >> 7)
            }
        }
    }

    if phaseY
    {
        let verticalTaps = bilinear ? &BilinearTaps[phaseY][0] : &SubpixelTaps[phaseY][0]
        let yTaps        = cast(const [*] s32, verticalTaps)
        for row in SIZE
        {
            let out = destination + row * DestinationStride
            filterSpan!{SIZE}(out, &horizontal[row][0], ScratchStride, yTaps)
        }
    }
}

private func predictUnshifted(state: *Webp.Vp8Decoder, reference: const *ReferencePlanes, column, row: s32)
{
    let yStride = state.yStride
    let yOffset = (row * yStride + column) * 16
    let ySource = reference.y.storage() + yOffset
    for line in 16
    {
        Math.Simd.store(&state.ybr[line + 1][8], Math.Simd.load(ySource + line * yStride))
    }

    let cStride = state.cStride
    let cOffset = (row * cStride + column) * 8
    let cbSource = reference.cb.storage() + cOffset
    let crSource = reference.cr.storage() + cOffset
    for line in 8
    {
        let at = line * cStride
        cast([*] u64, &state.ybr[line + 18][8])[0] = cast(const [*] u64, cbSource + at)[0]
        cast([*] u64, &state.ybr[line + 18][24])[0] = cast(const [*] u64, crSource + at)[0]
    }
}

func predictInter(state: *Webp.Vp8Decoder, reference: const *ReferencePlanes, block: const *MotionBlock, column, row: s32)
{
    func(SIZE: s32) luma(state: *Webp.Vp8Decoder, reference: const *ReferencePlanes, localX, localY, column, row: s32, vector: MotionVector, bilinear: bool)
    {
        let x   = column * 16 + localX + (vector.x >> 2)
        let y   = row * 16 + localY + (vector.y >> 2)
        let dst = cast([*] u8, &state.ybr[1 + localY][8 + localX])
        interpolateBlock!{SIZE}(dst, reference.y.storage(), state.yStride, state.mbHeight * 16, x, y, (vector.x & 3) << 1, (vector.y & 3) << 1, bilinear)
    }

    func(SIZE: s32) chroma(state: *Webp.Vp8Decoder, reference: const *ReferencePlanes, localX, localY, column, row: s32, vector: MotionVector, bilinear: bool)
    {
        let x         = column * 8 + localX + (vector.x >> 3)
        let y         = row * 8 + localY + (vector.y >> 3)
        let cb        = cast([*] u8, &state.ybr[18 + localY][8 + localX])
        let cr        = cast([*] u8, &state.ybr[18 + localY][24 + localX])
        let phaseMask = state.header.version == 3 ? 0 : 7
        interpolateBlock!{SIZE}(cb, reference.cb.storage(), state.cStride, state.mbHeight * 8, x, y, vector.x & phaseMask, vector.y & phaseMask, bilinear)
        interpolateBlock!{SIZE}(cr, reference.cr.storage(), state.cStride, state.mbHeight * 8, x, y, vector.x & phaseMask, vector.y & phaseMask, bilinear)
    }

    if block.mode == .Zero
    {
        predictUnshifted(state, reference, column, row)
        return
    }

    let bilinear = state.header.version != 0
    if block.mode != .Split
    {
        luma!{16}(state, reference, 0, 0, column, row, block.vector, bilinear)
        chroma!{8}(state, reference, 0, 0, column, row, block.vector, bilinear)
        return
    }

    for index in 16
    {
        luma!{4}(state, reference, (index % 4) * 4, (index / 4) * 4, column, row, block.vectors[index], bilinear)
    }

    for index in 4
    {
        let at     = (index / 2) * 8 + (index % 2) * 2
        let vy     = block.vectors[at].y + block.vectors[at + 1].y + block.vectors[at + 4].y + block.vectors[at + 5].y
        let vx     = block.vectors[at].x + block.vectors[at + 1].x + block.vectors[at + 4].x + block.vectors[at + 5].x
        let vector = MotionVector{(vy + (vy < 0 ? 1 : 2)) >> 2, (vx + (vx < 0 ? 1 : 2)) >> 2}
        chroma!{4}(state, reference, (index % 2) * 4, (index / 2) * 4, column, row, vector, bilinear)
    }
}

func addInterResidual(state: *Webp.Vp8Decoder)
{
    var coded = state.nzDcMask | state.nzAcMask
    while coded
    {
        let block = cast(s32, Math.trailingZeros(coded))
        var y: s32
        var x: s32
        if block < 16
        {
            y = 1 + (block / 4) * 4
            x = 8 + (block % 4) * 4
        }
        else
        {
            y = 18 + ((block / 2) & 1) * 4
            x = (block < 20 ? 8 : 24) + (block & 1) * 4
        }

        if state.nzAcMask & (1_u32 << block)
        {
            Webp.vp8InverseDct4(state, y, x, block * 16)
        }
        else
        {
            Webp.vp8InverseDct4Dc(state, y, x, block * 16)
        }

        coded &= coded - 1
    }
}
