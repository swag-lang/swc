//! Format: 8-bit VP9 intra pictures using transforms through 16x16 in one tile.
//! Role: Applies the in-loop edge filter after all intra prediction has completed.
//
#global namespace Vp9
#global internal

using Core.Math

private struct LoopThresholds
{
    inside: s32
    edge:   s32
    high:   s32
}

private func filterWideLoopEdge(pixel: [*] u8, across, p0, q0: s32)->bool
{
    var values: [16] s32
    for index in 16_s32
    {
        values[index] = pixel[(index - 8) * across]
    }

    for index in 4_s32
    {
        if abs(values[index] - p0) > 1 or abs(values[12 + index] - q0) > 1
        {
            return false
        }
    }

    // Slide a 15-sample window using repeated endpoints and double its center tap.
    var sum = 7 * values[0]
    for index in 1_s32 until 9
    {
        sum += values[index]
    }
    for index in 1_s32 until 15
    {
        pixel[(index - 8) * across] = cast(u8, (sum + values[index] + 8) >> 4)
        sum += values[min(index + 8, 15)] - values[max(index - 7, 0)]
    }

    return true
}

private func filterKeyEdge(pixel: [*] u8, across: s32, width: LoopWidth, limits: const *LoopThresholds)
{
    let p3         = cast(s32, pixel[-4 * across])
    let p2         = cast(s32, pixel[-3 * across])
    let p1         = cast(s32, pixel[-2 * across])
    let p0         = cast(s32, pixel[-across])
    let q0         = cast(s32, pixel[0])
    let q1         = cast(s32, pixel[across])
    let q2         = cast(s32, pixel[2 * across])
    let q3         = cast(s32, pixel[3 * across])
    let pVariation = abs(p1 - p0)
    let qVariation = abs(q1 - q0)
    if max(pVariation, qVariation) > limits.inside or
       max(abs(p3 - p2), abs(p2 - p1)) > limits.inside or
       max(abs(q3 - q2), abs(q2 - q1)) > limits.inside or
       2 * abs(p0 - q0) + abs(p1 - q1) / 2 > limits.edge
    {
        return
    }

    if width != .Four and
       max(pVariation, qVariation) <= 1 and
       max(abs(p3 - p0), abs(p2 - p0)) <= 1 and
       max(abs(q3 - q0), abs(q2 - q0)) <= 1
    {
        if width == .Sixteen and filterWideLoopEdge(pixel, across, p0, q0)
        {
            return
        }

        pixel[-3 * across] = cast(u8, (3 * p3 + 2 * p2 + p1 + p0 + q0 + 4) >> 3)
        pixel[-2 * across] = cast(u8, (2 * p3 + p2 + 2 * p1 + p0 + q0 + q1 + 4) >> 3)
        pixel[-across]     = cast(u8, (p3 + p2 + p1 + 2 * p0 + q0 + q1 + q2 + 4) >> 3)
        pixel[0]           = cast(u8, (p2 + p1 + p0 + 2 * q0 + q1 + q2 + q3 + 4) >> 3)
        pixel[across]      = cast(u8, (p1 + p0 + q0 + 2 * q1 + q2 + 2 * q3 + 4) >> 3)
        pixel[2 * across]  = cast(u8, (p0 + q0 + q1 + 2 * q2 + 3 * q3 + 4) >> 3)
        return
    }

    let high       = max(pVariation, qVariation) > limits.high
    let outer      = high ? clamp(p1 - q1, -128, 127) : 0_s32
    let adjustment = clamp(outer + 3 * (q0 - p0), -128, 127)
    let right      = clamp(adjustment + 4, -128, 127) >> 3
    let left       = clamp(adjustment + 3, -128, 127) >> 3
    pixel[-across] = cast(u8, clamp(p0 + left, 0, 255))
    pixel[0]       = cast(u8, clamp(q0 - right, 0, 255))
    if not high
    {
        let side = (right + 1) >> 1
        pixel[-2 * across] = cast(u8, clamp(p1 + side, 0, 255))
        pixel[across]      = cast(u8, clamp(q1 - side, 0, 255))
    }
}

#[Swag.Inline]
private func(Count: u32) loadLoopRow(source: const [*] u8)->Simd.S16x8
{
    let bits = Count == 4 ? cast(u64, cast(const [*] u32, source)[0]) : cast(const [*] u64, source)[0]
    return cast #bit(Simd.S16x8, Simd.widenLow(cast #bit(Simd.U8x16, Simd.splat(bits))))
}

#[Swag.Inline]
private func(Count: u32) storeLoopRow(destination: [*] u8, values: Simd.S16x8)
{
    let bytes = Simd.packUnsigned(values, values)
    if Count == 4
    {
        Simd.storeLow4(destination, bytes)
    }
    else
    {
        Simd.storeLow8(destination, bytes)
    }
}

// Adjacent columns share thresholds and each lane filters its own narrow edge.
private func(Count: u32) filterHorizontalNarrow(pixel: [*] u8, stride: s32, limits: const *LoopThresholds)
{
    const Lanes = (1_u32 << Count) - 1
    let p2 = loadLoopRow!{Count}(pixel - 3 * stride)
    let p1 = loadLoopRow!{Count}(pixel - 2 * stride)
    let p0 = loadLoopRow!{Count}(pixel - stride)
    let q0 = loadLoopRow!{Count}(pixel)
    let q1 = loadLoopRow!{Count}(pixel + stride)
    let q2 = loadLoopRow!{Count}(pixel + 2 * stride)

    let variation = max(abs(p1 - p0), abs(q1 - q0))
    let left      = max(abs(loadLoopRow!{Count}(pixel - 4 * stride) - p2), abs(p2 - p1))
    let right     = max(abs(loadLoopRow!{Count}(pixel + 3 * stride) - q2), abs(q2 - q1))
    let inside    = Simd.splat(cast(s16, limits.inside))
    let delta     = q0 - p0
    let active    = (max(variation, max(left, right)) <= inside) &
                    ((2 * abs(delta) + (abs(p1 - q1) >> 1)) <= Simd.splat(cast(s16, limits.edge)))
    if not (Simd.bitmask(active) & Lanes)
    {
        return
    }

    let high       = variation > Simd.splat(cast(s16, limits.high))
    let signedMin  = Simd.splat(-128_s16)
    let signedMax  = Simd.splat(127_s16)
    let zero       = Simd.splat(0_s16)
    let outer      = Simd.select(high, max(min(p1 - q1, signedMax), signedMin), zero)
    let adjustment = max(min(outer + 3 * delta, signedMax), signedMin)
    let rightShift = min(adjustment + 4, signedMax) >> 3
    let leftShift  = min(adjustment + 3, signedMax) >> 3
    storeLoopRow!{Count}(pixel - stride, p0 + Simd.select(active, leftShift, zero))
    storeLoopRow!{Count}(pixel, q0 - Simd.select(active, rightShift, zero))
    let sidePixels = active & ~high
    if Simd.bitmask(sidePixels) & Lanes
    {
        let sideShift = Simd.select(sidePixels, (rightShift + 1) >> 1, zero)
        storeLoopRow!{Count}(pixel - 2 * stride, p1 + sideShift)
        storeLoopRow!{Count}(pixel + stride, q1 - sideShift)
    }
}

private func(Masked: bool) filterKeyPlane(data: [*] u8, stride, width, height, superblock: u32, chroma: bool, limits: const *LoopThresholds, mask: const *LoopEdgeGrid?)
{
    for blockY in (height + superblock - 1) / superblock
    {
        let startY = cast(u32, blockY) * superblock
        let rows   = min(height - startY, superblock)
        for blockX in (width + superblock - 1) / superblock
        {
            let startX  = cast(u32, blockX) * superblock
            let columns = min(width - startX, superblock)
            let start   = data + cast(u64, startY) * stride + startX

            // Work through each superblock's vertical edges before its horizontal edges.
            for edge in (startX ? 0_u32 : 1_u32) until columns / 4
            {
                let column = cast(u32, edge) * 4
                let pixels = start + column
                let wide   = (startX + column) % 32 == 0
                if Masked
                {
                    let edgeX = (startX + column) / 4
                    for segment in rows / 4
                    {
                        let edgeY = startY / 4 + cast(u32, segment)
                        let size  = mask!.vertical[edgeY * mask!.columns + edgeX]
                        if size != .None
                        {
                            let section = pixels + cast(u64, segment * 4) * stride
                            for row in 4_u64
                            {
                                filterKeyEdge(section + row * stride, 1, size, limits)
                            }
                        }
                    }
                }
                else
                {
                    for row in rows
                    {
                        filterKeyEdge(pixels + cast(u64, row) * stride, 1, wide ? .Eight : .Four, limits)
                    }
                }
            }

            for edge in (startY ? 0_u32 : 1_u32) until rows / 4
            {
                let row    = cast(u32, edge) * 4
                let pixels = start + cast(u64, row) * stride
                let wide   = (startY + row) % 32 == 0

                // A cropped 4:2:0 chroma group has no inner vertical edge.
                // The filter mask also clears that group's inner horizontal edge.
                let clippedOddChroma = chroma and width % 8 != 0 and (startY + row) % 8 != 0 and startX + columns == width
                let filteredColumns  = clippedOddChroma ? columns - 4 : columns
                if Masked
                {
                    let edgeY = (startY + row) / 4
                    for segment in filteredColumns / 4
                    {
                        let edgeX = startX / 4 + cast(u32, segment)
                        let size  = mask!.horizontal[edgeY * mask!.columns + edgeX]
                        if size != .None
                        {
                            let section = pixels + segment * 4
                            if size == .Four
                            {
                                filterHorizontalNarrow!{4}(section, cast(s32, stride), limits)
                            }
                            else
                            {
                                for column in 4_u64
                                {
                                    filterKeyEdge(section + column, cast(s32, stride), size, limits)
                                }
                            }
                        }
                    }
                }
                else if wide
                {
                    for column in filteredColumns
                    {
                        filterKeyEdge(pixels + column, cast(s32, stride), .Eight, limits)
                    }
                }
                else
                {
                    for group in filteredColumns / 8
                    {
                        filterHorizontalNarrow!{8}(pixels + group * 8, cast(s32, stride), limits)
                    }

                    if filteredColumns & 4
                    {
                        filterHorizontalNarrow!{4}(pixels + filteredColumns - 4, cast(s32, stride), limits)
                    }
                }
            }
        }
    }
}

func filterKeyPicture(frame: *PlanarFrame, columns, rows: u32, filter: const *LoopFilter, masks: const *KeyLoopMasks? = null)
{
    let base  = cast(s32, filter.level)
    let delta = filter.deltaEnabled ? cast(s32, filter.refDeltas[0]) * (1 << (base >> 5)) : 0_s32
    let level = clamp(base + delta, 0, 63)
    if not level
    {
        return
    }

    let sharpness = cast(s32, filter.sharpness)
    let reduced   = level >> (cast(s32, sharpness > 0) + cast(s32, sharpness > 4))
    let inside    = max(1, sharpness ? min(reduced, 9 - sharpness) : reduced)
    let limits    = LoopThresholds{inside: inside, edge: 2 * (level + 2) + inside, high: level >> 4}
    if masks
    {
        filterKeyPlane!{true}(frame.luma.storage(), frame.strideLuma, columns * 8, rows * 8, 64, false, &limits, &masks.luma)
        filterKeyPlane!{true}(frame.chromaB.storage(), frame.strideChroma, columns * 4, rows * 4, 32, true, &limits, &masks.chroma)
        filterKeyPlane!{true}(frame.chromaR.storage(), frame.strideChroma, columns * 4, rows * 4, 32, true, &limits, &masks.chroma)
    }
    else
    {
        filterKeyPlane!{false}(frame.luma.storage(), frame.strideLuma, columns * 8, rows * 8, 64, false, &limits, null)
        filterKeyPlane!{false}(frame.chromaB.storage(), frame.strideChroma, columns * 4, rows * 4, 32, true, &limits, null)
        filterKeyPlane!{false}(frame.chromaR.storage(), frame.strideChroma, columns * 4, rows * 4, 32, true, &limits, null)
    }
}
