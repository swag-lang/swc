#global #[Swag.StrictSafety]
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

private func makeTapPairs(taps: [8] [6] s32)->[8] [3] S8x16
{
    func weights(first, second: s32)->S8x16
    {
        let pair = cast(u16, (first & 255) | ((second & 255) << 8))
        return cast #bit(S8x16, splat(pair))
    }

    var result: #returntype

    // Phase zero is copied and its weight of 128 is outside the signed byte range.
    for phase in 1 until 8
    {
        result[phase][0] = weights(taps[phase][1], taps[phase][2])
        result[phase][1] = weights(taps[phase][3], taps[phase][4])
        result[phase][2] = weights(taps[phase][0], taps[phase][5])
    }

    return result
}

private const SubpixelPairs = #run makeTapPairs(SubpixelTaps)
private const BilinearPairs = #run makeTapPairs(BilinearTaps)

#[Swag.Inline]
private func tapBytes!{SIZE: s32}(source: [..] const u8, offset: u64)->U8x16
{
    #static if SIZE == 4
    {
        return cast #bit(U8x16, splat(Slice.loadAt!{u32}(source, offset)))
    }

    return cast #bit(U8x16, splat(Slice.loadAt!{u64}(source, offset)))
}

#[Swag.Inline]
private func filterSamples!{SIZE: s32}(source: [..] const u8, step: u64, weights: *const ([3] S8x16))->S16x8
{
    // Pair each negative tap with one positive tap. The last pair is nonnegative,
    // so early positive saturation of the first two pairs still clips to byte 255.
    let first  = mulAddPairs(interleaveLow(tapBytes!{SIZE}(source, step), tapBytes!{SIZE}(source, 2 * step)), (deref weights)[0])
    let second = mulAddPairs(interleaveLow(tapBytes!{SIZE}(source, 3 * step), tapBytes!{SIZE}(source, 4 * step)), (deref weights)[1])
    let outer  = mulAddPairs(interleaveLow(tapBytes!{SIZE}(source, 0), tapBytes!{SIZE}(source, 5 * step)), (deref weights)[2])
    return addSaturating(addSaturating(first, second), outer + 64_s16) >> 7
}

#[Swag.Inline]
private func filterSpan!{SIZE: s32}(destination: [..] u8, source: [..] const u8, step: u64, weights: *const ([3] S8x16))
{
    let first = filterSamples!{SIZE}(source, step, weights)
    #static if SIZE == 16
    {
        let second = filterSamples!{SIZE}(source[8 to], step, weights)
        Slice.storeAt(destination, 0, packUnsigned(first, second))
    }
    else if SIZE == 8
    {
        Slice.storeAt(destination, 0, (cast #bit(U64x2, packUnsigned(first, first)))[0])
    }
    else
    {
        Slice.storeAt(destination, 0, (cast #bit(U32x4, packUnsigned(first, first)))[0])
    }
}

private func interpolateBlock!{SIZE: s32}(destination: [..] u8, source: [..] const u8, stride, rows, x, y, phaseX, phaseY: s32, bilinear: bool)
{
    const ScratchStride     = 16
    const DestinationStride = 32
    let insideX = x >= 0 and x <= stride - SIZE
    if not phaseX and not phaseY and insideX and y >= 0 and y <= rows - SIZE
    {
        let first = cast(u64, y * stride + x)
        for row in SIZE
        {
            let from = first + cast(u64, row * stride)
            Slice.copy(destination[row * DestinationStride until row * DestinationStride + SIZE], source[from until from + cast(u64, SIZE)])
        }

        return
    }

    var horizontal: [21 * ScratchStride] u8
    let xTaps      = bilinear ? BilinearTaps[phaseX][0 to] : SubpixelTaps[phaseX][0 to]
    let xPairs     = bilinear ? BilinearPairs[phaseX] : SubpixelPairs[phaseX]
    let start      = phaseY ? -2 : 0
    let end        = phaseY ? SIZE + 3 : SIZE
    let insideTaps = x >= 2 and x <= stride - SIZE - 3
    for row in start until end
    {
        let from = cast(u64, Math.clamp(y + row, 0, rows - 1) * stride)
        let line = source[from until from + cast(u64, stride)]
        let out  = phaseY ? horizontal[(row - start) * ScratchStride until (row - start) * ScratchStride + SIZE] : destination[row * DestinationStride until row * DestinationStride + SIZE]
        if not phaseX and insideX
        {
            Slice.copy(out, line[x until x + SIZE])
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
            filterSpan!{SIZE}(out, line[x - 2 to], 1, ref xPairs)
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
        let yPairs = bilinear ? BilinearPairs[phaseY] : SubpixelPairs[phaseY]
        for row in SIZE
        {
            filterSpan!{SIZE}(destination[row * DestinationStride until row * DestinationStride + SIZE], horizontal[row * ScratchStride to], ScratchStride, ref yPairs)
        }
    }
}

private func predictUnshifted(state: *Webp.Vp8Decoder, reference: *const ReferencePlanes, column, row: s32)
{
    let yStride = state.yStride
    let yOffset = cast(u64, (row * yStride + column) * 16)
    let ySource = reference.y.toSlice()
    for line in 16
    {
        Slice.storeAt(state.ybr[line + 1][0 to], 8, Slice.loadAt!{U8x16}(ySource, yOffset + cast(u64, line) * cast(u64, yStride)))
    }

    let cStride  = state.cStride
    let cOffset  = cast(u64, (row * cStride + column) * 8)
    let cbSource = reference.cb.toSlice()
    let crSource = reference.cr.toSlice()
    for line in 8
    {
        let at     = cOffset + cast(u64, line) * cast(u64, cStride)
        let target = state.ybr[line + 18][0 to]
        Slice.storeAt(target, 8, Slice.loadAt!{u64}(cbSource, at))
        Slice.storeAt(target, 24, Slice.loadAt!{u64}(crSource, at))
    }
}

func predictInter(state: *Webp.Vp8Decoder, reference: *const ReferencePlanes, block: *const MotionBlock, column, row: s32)
{
    func luma!{SIZE: s32}(state: *Webp.Vp8Decoder, reference: *const ReferencePlanes, localX, localY, column, row: s32, vector: MotionVector, bilinear: bool)
    {
        let x   = column * 16 + localX + (vector.x >> 2)
        let y   = row * 16 + localY + (vector.y >> 2)
        let dst = Slice.asMutableBytes(state.ybr)[(1 + localY) * 32 + 8 + localX to]
        interpolateBlock!{SIZE}(dst, reference.y.toSlice(), state.yStride, state.mbHeight * 16, x, y, (vector.x & 3) << 1, (vector.y & 3) << 1, bilinear)
    }

    func chroma!{SIZE: s32}(state: *Webp.Vp8Decoder, reference: *const ReferencePlanes, localX, localY, column, row: s32, vector: MotionVector, bilinear: bool)
    {
        let x         = column * 8 + localX + (vector.x >> 3)
        let y         = row * 8 + localY + (vector.y >> 3)
        let cb        = Slice.asMutableBytes(state.ybr)[(18 + localY) * 32 + 8 + localX to]
        let cr        = Slice.asMutableBytes(state.ybr)[(18 + localY) * 32 + 24 + localX to]
        let phaseMask = state.header.version == 3 ? 0 : 7
        interpolateBlock!{SIZE}(cb, reference.cb.toSlice(), state.cStride, state.mbHeight * 8, x, y, vector.x & phaseMask, vector.y & phaseMask, bilinear)
        interpolateBlock!{SIZE}(cr, reference.cr.toSlice(), state.cStride, state.mbHeight * 8, x, y, vector.x & phaseMask, vector.y & phaseMask, bilinear)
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
