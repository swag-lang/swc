//! Format: 8-bit VP9 intra pictures.
//! Role: Applies the in-loop edge filter after all intra prediction has completed.
//
#global namespace Vp9
#global internal

using Core.Math

private const FilterWidth4  = cast(u8, LoopWidth.Four)
private const FilterWidth8  = cast(u8, LoopWidth.Eight)
private const FilterWidth16 = cast(u8, LoopWidth.Sixteen)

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

private func filterKeyEdge(pixel: [*] u8, across: s32, width: u8, limits: *const LoopThresholds)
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

    if width != FilterWidth4 and
       max(pVariation, qVariation) <= 1 and
       max(abs(p3 - p0), abs(p2 - p0)) <= 1 and
       max(abs(q3 - q0), abs(q2 - q0)) <= 1
    {
        if width == FilterWidth16 and filterWideLoopEdge(pixel, across, p0, q0)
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
private func loadLoopRow!{Count: u32}(source: [*] const u8)->Simd.S16x8
{
    let bits = Count == 4 ? cast(u64, cast([*] const u32, source)[0]) : cast([*] const u64, source)[0]
    return cast #bit(Simd.S16x8, Simd.widenLow(cast #bit(Simd.U8x16, Simd.splat(bits))))
}

#[Swag.Inline]
private func storeLoopRow!{Count: u32}(destination: [*] u8, values: Simd.S16x8)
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

#[Swag.Inline]
private func narrowLoopMask(variation, left, right, delta, outerDelta: Simd.S16x8, limits: *const LoopThresholds)->Simd.U16x8
{
    let inside = Simd.splat(cast(s16, limits.inside))
    return (max(variation, max(left, right)) <= inside) &
           ((2 * abs(delta) + (abs(outerDelta) >> 1)) <= Simd.splat(cast(s16, limits.edge)))
}

#[Swag.Inline]
private func narrowLoopAdjustment(delta, outerDelta: Simd.S16x8, high: Simd.U16x8)->Simd.S16x8
{
    let signedMin = Simd.splat(-128_s16)
    let signedMax = Simd.splat(127_s16)
    let outer     = Simd.select(high, max(min(outerDelta, signedMax), signedMin), Simd.splat(0_s16))
    return max(min(outer + 3 * delta, signedMax), signedMin)
}

// Adjacent columns share thresholds and each lane filters its own narrow edge.
private func filterHorizontalNarrow!{Count: u32}(pixel: [*] u8, stride: s32, limits: *const LoopThresholds)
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
    let delta     = q0 - p0
    let active    = narrowLoopMask(variation, left, right, delta, p1 - q1, limits)
    if not (Simd.bitmask(active) & Lanes)
    {
        return
    }

    let high       = variation > Simd.splat(cast(s16, limits.high))
    let signedMax  = Simd.splat(127_s16)
    let zero       = Simd.splat(0_s16)
    let adjustment = narrowLoopAdjustment(delta, p1 - q1, high)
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

#[Swag.Inline]
private func loadLoopEdgeBytes(source: [*] const u8)->Simd.U8x16
{
    return cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, source)[0]))
}

#[Swag.Inline]
private func widenLoopColumn!{Column: u32}(columns: Simd.U32x4)->Simd.S16x8
{
    let bytes = cast #bit(Simd.U8x16, Simd.permute(columns, Simd.splat(Column)))
    return cast #bit(Simd.S16x8, Simd.widenLow(bytes))
}

// Four rows share thresholds. The low four lanes carry the same column across them.
private func filterVerticalEdge!{Wide: bool}(pixel: [*] u8, stride: u32, limits: *const LoopThresholds)
{
    let source = pixel - 4
    let row0   = loadLoopEdgeBytes(source)
    let row1   = loadLoopEdgeBytes(source + stride)
    let row2   = loadLoopEdgeBytes(source + stride * 2)
    let row3   = loadLoopEdgeBytes(source + stride * 3)
    let top    = cast #bit(Simd.U16x8, Simd.interleaveLow(row0, row1))
    let bottom = cast #bit(Simd.U16x8, Simd.interleaveLow(row2, row3))
    let left   = cast #bit(Simd.U32x4, Simd.interleaveLow(top, bottom))
    let right  = cast #bit(Simd.U32x4, Simd.interleaveHigh(top, bottom))

    let p2        = widenLoopColumn!{1}(left)
    let p1        = widenLoopColumn!{2}(left)
    let p0        = widenLoopColumn!{3}(left)
    let q0        = widenLoopColumn!{0}(right)
    let q1        = widenLoopColumn!{1}(right)
    let q2        = widenLoopColumn!{2}(right)
    let variation = max(abs(p1 - p0), abs(q1 - q0))
    let p3        = widenLoopColumn!{0}(left)
    let leftStep  = max(abs(p3 - p2), abs(p2 - p1))
    let q3        = widenLoopColumn!{3}(right)
    let rightStep = max(abs(q3 - q2), abs(q2 - q1))
    let delta     = q0 - p0
    let active    = narrowLoopMask(variation, leftStep, rightStep, delta, p1 - q1, limits)
    if not Simd.anyTrue(active)
    {
        return
    }

    let high       = variation > Simd.splat(cast(s16, limits.high))
    let signedMax  = Simd.splat(127_s16)
    let zero       = Simd.splat(0_s16)
    let adjustment = narrowLoopAdjustment(delta, p1 - q1, high)
    let rightShift = min(adjustment + 4, signedMax) >> 3
    let leftShift  = min(adjustment + 3, signedMax) >> 3
    let sideShift  = Simd.select(active & ~high, (rightShift + 1) >> 1, zero)
    let newP1      = p1 + sideShift
    let newP0      = p0 + Simd.select(active, leftShift, zero)
    let newQ0      = q0 - Simd.select(active, rightShift, zero)
    let newQ1      = q1 - sideShift
    #static if Wide
    {
        let flatLeft  = max(abs(p3 - p0), abs(p2 - p0))
        let flatRight = max(abs(q3 - q0), abs(q2 - q0))
        let flat      = active & (max(variation, max(flatLeft, flatRight)) <= Simd.splat(1_s16))
        if Simd.anyTrue(flat)
        {
            let sumP   = p3 + p2 + p1 + p0 + 4
            let sumQ   = q3 + q2 + q1 + q0 + 4
            let wideP2 = (sumP + 2 * p3 + p2 + q0) >> 3
            let wideP1 = (sumP + p3 + p1 + q0 + q1) >> 3
            let wideP0 = (sumP + p0 + q0 + q1 + q2) >> 3
            let wideQ0 = (sumQ + q0 + p2 + p1 + p0) >> 3
            let wideQ1 = (sumQ + q3 + q1 + p1 + p0) >> 3
            let wideQ2 = (sumQ + 2 * q3 + q2 + p0) >> 3

            // Recover each row as four bytes followed by two. The two outer samples
            // and every lane rejected by the threshold test keep their original values.
            let colP2      = Simd.select(flat, wideP2, p2)
            let colP1      = Simd.select(flat, wideP1, newP1)
            let colP0      = Simd.select(flat, wideP0, newP0)
            let colQ0      = Simd.select(flat, wideQ0, newQ0)
            let colQ1      = Simd.select(flat, wideQ1, newQ1)
            let colQ2      = Simd.select(flat, wideQ2, q2)
            let first      = cast #bit(Simd.U16x8, Simd.interleaveLow(Simd.packUnsigned(colP2, colP2), Simd.packUnsigned(colP1, colP1)))
            let middle     = cast #bit(Simd.U16x8, Simd.interleaveLow(Simd.packUnsigned(colP0, colP0), Simd.packUnsigned(colQ0, colQ0)))
            let last       = cast #bit(Simd.U16x8, Simd.interleaveLow(Simd.packUnsigned(colQ1, colQ1), Simd.packUnsigned(colQ2, colQ2)))
            let wideRows   = cast #bit(Simd.U32x4, Simd.interleaveLow(first, middle))
            let wideOutput = pixel - 3
            cast([*] u32, wideOutput)[0]                  = wideRows[0]
            cast([*] u32, wideOutput + stride)[0]         = wideRows[1]
            cast([*] u32, wideOutput + stride * 2)[0]     = wideRows[2]
            cast([*] u32, wideOutput + stride * 3)[0]     = wideRows[3]
            cast([*] u16, wideOutput + 4)[0]              = last[0]
            cast([*] u16, wideOutput + stride + 4)[0]     = last[1]
            cast([*] u16, wideOutput + stride * 2 + 4)[0] = last[2]
            cast([*] u16, wideOutput + stride * 3 + 4)[0] = last[3]
            return
        }
    }

    let leftPair  = cast #bit(Simd.U16x8, Simd.interleaveLow(Simd.packUnsigned(newP1, newP1), Simd.packUnsigned(newP0, newP0)))
    let rightPair = cast #bit(Simd.U16x8, Simd.interleaveLow(Simd.packUnsigned(newQ0, newQ0), Simd.packUnsigned(newQ1, newQ1)))
    let rows      = cast #bit(Simd.U32x4, Simd.interleaveLow(leftPair, rightPair))
    let output    = pixel - 2
    cast([*] u32, output)[0] = rows[0]
    cast([*] u32, output + stride)[0]     = rows[1]
    cast([*] u32, output + stride * 2)[0] = rows[2]
    cast([*] u32, output + stride * 3)[0] = rows[3]
}

private func filterKeyPlane!{Masked: bool, PerSegment: bool}(data: [*] u8, stride, width, height, superblock: u32, chroma: bool, limits: *const LoopThresholds, mask: maybe *const LoopEdgeGrid)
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
                        let entry = mask!.vertical[edgeY * mask!.columns + edgeX]
                        if entry
                        {
                            let size       = PerSegment ? entry & LoopWidthMask : entry
                            let edgeLimits = PerSegment ? ref cast([*] const LoopThresholds, limits)[entry >> LoopSegmentShift] : limits
                            let section    = pixels + cast(u64, segment * 4) * stride
                            if size == FilterWidth4
                            {
                                filterVerticalEdge!{false}(section, stride, edgeLimits)
                            }
                            else if PerSegment and size == FilterWidth8
                            {
                                filterVerticalEdge!{true}(section, stride, edgeLimits)
                            }
                            else
                            {
                                for row in 4_u64
                                {
                                    filterKeyEdge(section + row * stride, 1, size, edgeLimits)
                                }
                            }
                        }
                    }
                }
                else if wide
                {
                    for row in rows
                    {
                        filterKeyEdge(pixels + cast(u64, row) * stride, 1, FilterWidth8, limits)
                    }
                }
                else
                {
                    for group in rows / 4
                    {
                        filterVerticalEdge!{false}(pixels + cast(u64, group * 4) * stride, stride, limits)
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
                        let entry = mask!.horizontal[edgeY * mask!.columns + edgeX]
                        if entry
                        {
                            let size       = PerSegment ? entry & LoopWidthMask : entry
                            let edgeLimits = PerSegment ? ref cast([*] const LoopThresholds, limits)[entry >> LoopSegmentShift] : limits
                            let section    = pixels + segment * 4
                            if size == FilterWidth4
                            {
                                filterHorizontalNarrow!{4}(section, cast(s32, stride), edgeLimits)
                            }
                            else
                            {
                                for column in 4_u64
                                {
                                    filterKeyEdge(section + column, cast(s32, stride), size, edgeLimits)
                                }
                            }
                        }
                    }
                }
                else if wide
                {
                    for column in filteredColumns
                    {
                        filterKeyEdge(pixels + column, cast(s32, stride), FilterWidth8, limits)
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

#[Swag.Inline]
private func filterKeyChroma!{Masked: bool, PerSegment: bool}(frame: *PlanarFrame, columns, rows: u32, limits: *const LoopThresholds, masks: maybe *const KeyLoopMasks)
{
    filterKeyPlane!{Masked, PerSegment}(frame.chromaB.storage(), frame.strideChroma, columns * 4, rows * 4, 32, true, limits, Masked ? ref masks!.chroma : null)
    filterKeyPlane!{Masked, PerSegment}(frame.chromaR.storage(), frame.strideChroma, columns * 4, rows * 4, 32, true, limits, Masked ? ref masks!.chroma : null)
}

#[Swag.Inline]
private func filterKeyPlanes!{Masked: bool, PerSegment: bool}(frame: *PlanarFrame, columns, rows: u32, limits: *const LoopThresholds, masks: maybe *const KeyLoopMasks, workers: u32)
{
    const MinParallelBlocks = 1024_u32
    if workers > 1 and columns * rows >= MinParallelBlocks
    {
        // Tile reconstruction has joined. Each plane keeps its own complete edge order,
        // with one chroma job sharing only the immutable thresholds and masks.
        var jobs: Swag.TaskGroup
        jobs.spawn(func|frame, columns, rows, limits, masks|()
        {
            filterKeyChroma!{Masked, PerSegment}(frame, columns, rows, limits, masks)
        })
        filterKeyPlane!{Masked, PerSegment}(frame.luma.storage(), frame.strideLuma, columns * 8, rows * 8, 64, false, limits, Masked ? ref masks!.luma : null)

        // The group drains before any borrowed plane, mask or threshold storage may move.
        return
    }

    filterKeyPlane!{Masked, PerSegment}(frame.luma.storage(), frame.strideLuma, columns * 8, rows * 8, 64, false, limits, Masked ? ref masks!.luma : null)
    filterKeyChroma!{Masked, PerSegment}(frame, columns, rows, limits, masks)
}

func filterKeyPicture(frame: *PlanarFrame, columns, rows: u32, filter: *const LoopFilter, masks: maybe *const KeyLoopMasks = null, workers: u32 = 1)
{
    let base  = cast(s32, filter.level)
    let delta = filter.deltaEnabled ? cast(s32, filter.refDeltas[0]) * (1 << (base >> 5)) : 0_s32
    let level = clamp(base + delta, 0, 63)
    if not level
    {
        return
    }

    let limits = keyLoopThresholds(level, cast(s32, filter.sharpness))
    if masks
    {
        filterKeyPlanes!{true, false}(frame, columns, rows, ref limits, masks, workers)
    }
    else
    {
        filterKeyPlanes!{false, false}(frame, columns, rows, ref limits, null, workers)
    }
}

#[Swag.Inline]
private func keyLoopThresholds(level, sharpness: s32)->LoopThresholds
{
    let reduced = level >> (cast(s32, sharpness > 0) + cast(s32, sharpness > 4))
    let inside  = max(1, sharpness ? min(reduced, 9 - sharpness) : reduced)
    return {inside: inside, edge: 2 * (level + 2) + inside, high: level >> 4}
}

func keySegmentFilterLevels(filter: *const LoopFilter, segmentation: *const Segmentation)->[8] u8
{
    var result: [8] u8
    let base = cast(s32, filter.level)
    if not base
    {
        return result
    }

    let delta = filter.deltaEnabled ? cast(s32, filter.refDeltas[0]) * (1 << (base >> 5)) : 0_s32
    for segment in result.count
    {
        let feature = segmentation.features[segment, 1]
        let level   = feature.enabled ? clamp((segmentation.absolute ? 0_s32 : base) + feature.value, 0, 63) : base
        result[segment] = cast(u8, clamp(level + delta, 0, 63))
    }

    return result
}

func filterSegmentedKeyPicture(frame: *PlanarFrame, columns, rows: u32, sharpness: u8, levels: *const ([8] u8), masks: *const KeyLoopMasks, workers: u32 = 1)
{
    var limits: [8] LoopThresholds
    for segment in limits.count
    {
        limits[segment] = keyLoopThresholds(cast(s32, (deref levels)[segment]), cast(s32, sharpness))
    }

    filterKeyPlanes!{true, true}(frame, columns, rows, ref limits[0], masks, workers)
}
