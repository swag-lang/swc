// @LICENCE: LGPL-2.1-or-later
// @ORIGIN: FFmpeg n7.1, libavcodec/rv40.c and rv40dsp.c
// @MODIFIED: 2026-10-27, Swag scalar filter over owned picture planes.
// @NOTICE: THIRDPARTY.md#ffmpeg-realvideo-decoder
#global #[Swag.StrictSafety]
#global namespace RealVideo
#global internal

using Core, Core.Math

private const DitherP: [16] u8 = [64, 80, 32, 96, 48, 80, 64, 48, 80, 64, 80, 48, 96, 32, 80, 64]
private const DitherQ: [16] u8 = [64, 48, 96, 32, 80, 48, 48, 64, 64, 64, 80, 48, 32, 96, 48, 64]

#[Swag.Inline]
private func loadEdgeRow(source: [..] const u8, at: u64)->Simd.S16x8
{
    let low = cast(u64, Slice.loadAt!{u32}(source, at))
    return cast #bit(Simd.S16x8, Simd.widenLow(cast #bit(Simd.U8x16, Simd.splat(low))))
}

#[Swag.Inline]
private func loadLowEdge8(source: [..] const u8, at: u64)->Simd.U8x16
{
    return cast #bit(Simd.U8x16, Simd.splat(Slice.loadAt!{u64}(source, at)))
}

#[Swag.Inline]
private func loadEdgeSamples!{Vertical: bool, Column: u64}(source: [..] const u8, at, stride: u64, left, right: Simd.U8x16)->Simd.S16x8
{
    #static if Vertical
    {
        let columns = Column < 4 ? left : right
        let samples = cast(u64, cast #bit(Simd.U32x4, columns)[Column & 3])
        return cast #bit(Simd.S16x8, Simd.widenLow(cast #bit(Simd.U8x16, Simd.splat(samples))))
    }
    else
    {
        return loadEdgeRow(source, at + Column * stride - 4 * stride)
    }
}

#[Swag.Inline]
private func storeEdgeRows(destination: [..] u8, at, stride: u64, a, b, c, d: Simd.S16x8)
{
    let ab   = Simd.interleaveLow(Simd.packUnsigned(a, a), Simd.packUnsigned(b, b))
    let cd   = Simd.interleaveLow(Simd.packUnsigned(c, c), Simd.packUnsigned(d, d))
    let rows = cast #bit(Simd.U32x4, Simd.interleaveLow(cast #bit(Simd.U16x8, ab), cast #bit(Simd.U16x8, cd)))
    Slice.storeAt(destination, at, rows[0])
    Slice.storeAt(destination, at + stride, rows[1])
    Slice.storeAt(destination, at + stride * 2, rows[2])
    Slice.storeAt(destination, at + stride * 3, rows[3])
}

// Writes the four low samples of one edge row.
#[Swag.Inline]
private func storeEdge(destination: [..] u8, at: u64, samples: Simd.S16x8)
{
    Slice.storeAt(destination, at, cast #bit(Simd.U32x4, Simd.packUnsigned(samples, samples))[0])
}

// Work on the four independent sample positions along the edge.
private func filterPackedEdge!{Vertical: bool}(source: [..] u8, at, stride: u64, dither: u64, limitQ, limitP, alpha, beta, beta2: s32, chroma, edge: bool)
{
    var left, right: Simd.U8x16
    #static if Vertical
    {
        // Transpose four rows so that each four-byte lane describes one column.
        // Each filtered column is an internal edge with four stored samples on both sides.
        let ab = Simd.interleaveLow(loadLowEdge8(source, at - 4), loadLowEdge8(source, at + stride - 4))
        let cd = Simd.interleaveLow(loadLowEdge8(source, at + stride * 2 - 4), loadLowEdge8(source, at + stride * 3 - 4))
        left  = cast #bit(Simd.U8x16, Simd.interleaveLow(cast #bit(Simd.U16x8, ab), cast #bit(Simd.U16x8, cd)))
        right = cast #bit(Simd.U8x16, Simd.interleaveHigh(cast #bit(Simd.U16x8, ab), cast #bit(Simd.U16x8, cd)))
    }

    let previousRow      = at - stride
    let nextRow          = at + stride
    let outerPreviousRow = previousRow - stride
    let p0               = loadEdgeSamples!{Vertical, 3}(source, at, stride, left, right)
    let q0               = loadEdgeSamples!{Vertical, 4}(source, at, stride, left, right)
    let zero             = Simd.splat(0_s16)
    let delta            = q0 - p0
    if not Simd.anyTrue(delta != zero)
    {
        return
    }

    let p1      = loadEdgeSamples!{Vertical, 2}(source, at, stride, left, right)
    let q1      = loadEdgeSamples!{Vertical, 5}(source, at, stride, left, right)
    let filterP = Math.abs(cast(s32, Simd.sum(p1 - p0))) < beta * 4
    let filterQ = Math.abs(cast(s32, Simd.sum(q1 - q0))) < beta * 4
    if not filterP and not filterQ
    {
        return
    }

    if edge and filterP and filterQ
    {
        let p2 = loadEdgeSamples!{Vertical, 1}(source, at, stride, left, right)
        let q2 = loadEdgeSamples!{Vertical, 6}(source, at, stride, left, right)
        if Math.abs(cast(s32, Simd.sum(p1 - p2))) < beta2 and
           Math.abs(cast(s32, Simd.sum(q1 - q2))) < beta2
        {
            let flags  = (Math.abs(delta) * cast(s16, alpha)) >> 7
            let active = (flags <= Simd.splat(1_s16)) & (delta != zero)
            if not Simd.anyTrue(active)
            {
                return
            }

            // Both the weighted samples and rounding fit in signed 16-bit lanes.
            let p3      = loadEdgeSamples!{Vertical, 0}(source, at, stride, left, right)
            let q3      = loadEdgeSamples!{Vertical, 7}(source, at, stride, left, right)
            let ditherP = loadEdgeRow(DitherP, dither)
            let ditherQ = loadEdgeRow(DitherQ, dither)
            let limit   = Simd.splat(cast(s16, (((limitP + limitQ) >> 1) + 3)))
            let clamp   = flags != zero
            let centre  = 26 * (p0 + q0)
            let firstP  = (25 * (p2 + q1) + 26 * p1 + centre + ditherP) >> 7
            let firstQ  = (25 * (p1 + q2) + 26 * q1 + centre + ditherQ) >> 7
            let innerP  = Simd.select(clamp, Math.clamp(firstP, p0 - limit, p0 + limit), firstP)
            let innerQ  = Simd.select(clamp, Math.clamp(firstQ, q0 - limit, q0 + limit), firstQ)

            let secondP = (25 * (p3 + q0) + 26 * (p2 + p1 + innerP) + ditherP) >> 7
            let secondQ = (25 * (p0 + q3) + 26 * (q2 + q1 + innerQ) + ditherQ) >> 7
            let outerP  = Simd.select(clamp, Math.clamp(secondP, p1 - limit, p1 + limit), secondP)
            let outerQ  = Simd.select(clamp, Math.clamp(secondQ, q1 - limit, q1 + limit), secondQ)

            let newP0 = Simd.select(active, innerP, p0)
            let newQ0 = Simd.select(active, innerQ, q0)
            let newP1 = Simd.select(active, outerP, p1)
            let newQ1 = Simd.select(active, outerQ, q1)
            #static if not Vertical
            {
                storeEdge(source, previousRow, newP0)
                storeEdge(source, at, newQ0)
                storeEdge(source, outerPreviousRow, newP1)
                storeEdge(source, nextRow, newQ1)
            }

            if not chroma
            {
                let thirdP = (25 * innerP + 26 * outerP + 51 * p2 + 26 * p3 + 64) >> 7
                let thirdQ = (25 * innerQ + 26 * outerQ + 51 * q2 + 26 * q3 + 64) >> 7
                let newP2  = Simd.select(active, thirdP, p2)
                let newQ2  = Simd.select(active, thirdQ, q2)
                #static if Vertical
                {
                    storeEdgeRows(source, at - 4, stride, p3, newP2, newP1, newP0)
                    storeEdgeRows(source, at, stride, newQ0, newQ1, newQ2, q3)
                }
                else
                {
                    storeEdge(source, outerPreviousRow - stride, newP2)
                    storeEdge(source, nextRow + stride, newQ2)
                }
            }
            else
            {
                #static if Vertical
                {
                    storeEdgeRows(source, at - 2, stride, newP1, newP0, newQ0, newQ1)
                }
            }

            return
        }
    }

    let both    = filterP and filterQ
    let flags   = (Math.abs(delta) * cast(s16, alpha)) >> 7
    let allowed = (flags <= Simd.splat(cast(s16, (3 - cast(s32, both))))) & (delta != zero)
    if not Simd.anyTrue(allowed)
    {
        return
    }

    let amount     = (cast(s32, filterP) + cast(s32, filterQ) + ((limitP + limitQ) >> 1) + 1) >> (both ? 0 : 1)
    let limit      = Simd.splat(cast(s16, amount))
    let bound      = Simd.splat(cast(s16, beta))
    let weighted   = (delta << 2) + (both ? p1 - q1 : zero)
    let adjustment = Math.clamp((weighted + 4) >> 3, -limit, limit)
    let shift      = Simd.select(allowed, adjustment, zero)
    let resultP    = p0 + shift
    let resultQ    = q0 - shift
    var sideP      = p1
    var sideQ      = q1
    #static if not Vertical
    {
        storeEdge(source, previousRow, resultP)
        storeEdge(source, at, resultQ)
    }

    if filterP
    {
        let reach     = p1 - loadEdgeSamples!{Vertical, 1}(source, at, stride, left, right)
        let active    = allowed & (Math.abs(reach) <= bound)
        let limitLeft = Simd.splat(cast(s16, (both ? limitP : limitP >> 1)))
        let variation = Math.clamp((p1 - p0 + reach - adjustment) >> 1, -limitLeft, limitLeft)
        let result    = p1 - Simd.select(active, variation, zero)
        #static if Vertical
        {
            sideP = result
        }
        else
        {
            storeEdge(source, outerPreviousRow, result)
        }
    }

    if filterQ
    {
        let reach      = q1 - loadEdgeSamples!{Vertical, 6}(source, at, stride, left, right)
        let active     = allowed & (Math.abs(reach) <= bound)
        let limitRight = Simd.splat(cast(s16, (both ? limitQ : limitQ >> 1)))
        let variation  = Math.clamp((q1 - q0 + reach + adjustment) >> 1, -limitRight, limitRight)
        let result     = q1 - Simd.select(active, variation, zero)
        #static if Vertical
        {
            sideQ = result
        }
        else
        {
            storeEdge(source, nextRow, result)
        }
    }

    #static if Vertical
    {
        storeEdgeRows(source, at - 2, stride, sideP, resultP, resultQ, sideQ)
    }
}

private func edgeFilter(src: [..] u8, at, stride: u64, dither: u64, limitQ, limitP, alpha, beta, beta2: s32, chroma, edge, vertical: bool)
{
    if vertical
    {
        filterPackedEdge!{true}(src, at, stride, dither, limitQ, limitP, alpha, beta, beta2, chroma, edge)
    }
    else
    {
        filterPackedEdge!{false}(src, at, stride, dither, limitQ, limitP, alpha, beta, beta2, chroma, edge)
    }
}

func filterFrame(frame: *Frame)
{
    for row in frame.rows
    {
        for column in frame.columns
        {
            let block = ref frame.blocks[row * frame.columns + column]
            if block.kind <= Intra16 or block.kind == Mixed16
            {
                block.cbp     |= 65535
                block.deblock = 65535
            }

            if block.kind <= Intra16
            {
                block.cbp |= 0xFF0000
            }
        }

        for column in frame.columns
        {
            let index      = row * frame.columns + column
            let quant      = frame.blocks[index].quant
            let alpha      = Alpha[quant]
            let beta       = Beta[quant]
            let betaY      = beta * (frame.planes[0].width * frame.planes[0].height <= 176 * 144 ? 4 : 3)
            var strong: [4] bool
            var clips:  [4] s32
            var cbp:    [4] u32
            var masks:  [4] u32
            var chroma: [4][2] u32
            let neighbours = [index, index - frame.columns, index - 1, index + frame.columns]
            let available  = [true, row > 0, column > 0, row + 1 < frame.rows]
            for i in 4_u32
            {
                let kind = available[i] ? frame.blocks[neighbours[i]].kind : frame.blocks[index].kind
                strong[i] = kind <= Intra16 or kind == Mixed16
                clips[i]  = FilterClip[(strong[i] ? 64 : 32) + quant]
                if available[i]
                {
                    let block = ref frame.blocks[neighbours[i]]
                    cbp[i]       = block.cbp & 65535
                    masks[i]     = block.deblock
                    chroma[i][0] = (block.cbp >> 16) & 15
                    chroma[i][1] = (block.cbp >> 20) & 15
                }
            }

            let all = masks[0] | (masks[3] << 16)
            var horizontalMask = all | ((cbp[0] << 4) & ~15_u32) | ((cbp[1] & 0xF000) >> 12)
            var verticalMask   = all | ((cbp[0] << 1) & ~0x1111_u32) | ((cbp[2] & 0x8888) >> 3)
            if column == 0
            {
                verticalMask &= ~0x1111_u32
            }

            if row == 0
            {
                horizontalMask &= ~15_u32
            }

            if row + 1 == frame.rows or strong[0] or strong[3]
            {
                horizontalMask &= ~(15_u32 << 16)
            }

            for y in 4_s32
            {
                for x in 4_s32
                {
                    let bit         = cast(u32, (y * 4 + x))
                    let currentClip = (all & (1 << bit)) != 0 ? clips[0] : 0
                    let dither      = y > 0 ? y * 4 + x : x * 4
                    let plane       = ref frame.planes[0]
                    let dst         = plane.offset(cast(s32, column) * 16 + x * 4, cast(s32, row) * 16 + y * 4)
                    let step        = cast(u64, plane.stride)
                    if (horizontalMask & (16 << bit)) != 0
                    {
                        edgeFilter(plane.pixels.toSlice(), dst + 4 * step, step, cast(u64, dither), (all & (16 << bit)) != 0 ? clips[0] : 0, currentClip, alpha, beta, betaY, false, false, false)
                    }

                    if (verticalMask & (1 << bit)) != 0 and (x > 0 or not (strong[0] or strong[2]))
                    {
                        let leftClip = x == 0 ? ((masks[2] & (8 << cast(u32, (y * 4)))) != 0 ? clips[2] : 0) : ((all & (1 << (bit - 1))) != 0 ? clips[0] : 0)
                        edgeFilter(plane.pixels.toSlice(), dst, step, cast(u64, dither), currentClip, leftClip, alpha, beta, betaY, false, false, true)
                    }

                    if y == 0 and (horizontalMask & (1 << bit)) != 0 and (strong[0] or strong[1])
                    {
                        edgeFilter(plane.pixels.toSlice(), dst, step, cast(u64, dither), currentClip, (masks[1] & (4096 << bit)) != 0 ? clips[1] : 0, alpha, beta, betaY, false, true, false)
                    }

                    if x == 0 and (verticalMask & (1 << bit)) != 0 and (strong[0] or strong[2])
                    {
                        edgeFilter(plane.pixels.toSlice(), dst, step, cast(u64, dither), currentClip, (masks[2] & (8 << cast(u32, (y * 4)))) != 0 ? clips[2] : 0, alpha, beta, betaY, false, true, true)
                    }
                }
            }

            for channel in 2_u32
            {
                let allChroma = (chroma[3][channel] << 4) | chroma[0][channel]
                var vm        = allChroma | ((chroma[0][channel] << 1) & ~5_u32) | ((chroma[2][channel] & 10) >> 1)
                var hm        = allChroma | ((chroma[1][channel] & 12) >> 2) | (chroma[0][channel] << 2)
                if column == 0
                {
                    vm &= ~5_u32
                }

                if row == 0
                {
                    hm &= ~3_u32
                }

                if row + 1 == frame.rows or strong[0] or strong[3]
                {
                    hm &= ~(3_u32 << 4)
                }

                let plane = ref frame.planes[channel + 1]
                for y in 2_s32
                {
                    for x in 2_s32
                    {
                        let bit  = cast(u32, (x + y * 2))
                        let dst  = plane.offset(cast(s32, column) * 8 + x * 4, cast(s32, row) * 8 + y * 4)
                        let step = cast(u64, plane.stride)
                        let clip = (allChroma & (1 << bit)) != 0 ? clips[0] : 0
                        if (hm & (4 << bit)) != 0
                        {
                            edgeFilter(plane.pixels.toSlice(), dst + 4 * step, step, cast(u64, x * 8), (allChroma & (4 << bit)) != 0 ? clips[0] : 0, clip, alpha, beta, beta * 3, true, false, false)
                        }

                        if (vm & (1 << bit)) != 0 and (x > 0 or not (strong[0] or strong[2]))
                        {
                            let leftClip = x == 0 ? ((chroma[2][channel] & (1 << cast(u32, (2 * y + 1)))) != 0 ? clips[2] : 0) : ((allChroma & (1 << (bit - 1))) != 0 ? clips[0] : 0)
                            edgeFilter(plane.pixels.toSlice(), dst, step, cast(u64, y * 8), clip, leftClip, alpha, beta, beta * 3, true, false, true)
                        }

                        if y == 0 and (hm & (1 << bit)) != 0 and (strong[0] or strong[1])
                        {
                            edgeFilter(plane.pixels.toSlice(), dst, step, cast(u64, x * 8), clip, (chroma[1][channel] & (4 << bit)) != 0 ? clips[1] : 0, alpha, beta, beta * 3, true, true, false)
                        }

                        if x == 0 and (vm & (1 << bit)) != 0 and (strong[0] or strong[2])
                        {
                            edgeFilter(plane.pixels.toSlice(), dst, step, cast(u64, y * 8), clip, (chroma[2][channel] & (1 << cast(u32, (2 * y + 1)))) != 0 ? clips[2] : 0, alpha, beta, beta * 3, true, true, true)
                        }
                    }
                }
            }
        }
    }
}
