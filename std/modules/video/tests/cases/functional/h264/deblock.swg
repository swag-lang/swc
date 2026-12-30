#global internal

using Core

const DeblockTestStride = 16_u64

func referenceFilterLumaHorizontal(pix: [*] u8, strengths: *const H264.EdgeStrength, indexA, alpha, beta: s32)
{
    for lane in 16_u64
    {
        let bs = strengths.bs[lane / 4]
        if bs == 0
        {
            continue
        }

        H264.filterLuma((pix + lane - 4 * DeblockTestStride)[0 until 7 * DeblockTestStride + 1], DeblockTestStride, 1, bs, indexA, alpha, beta)
    }
}

func referenceFilterChromaHorizontal(pix: [*] u8, strengths: *const H264.EdgeStrength, indexA, alpha, beta: s32)
{
    for lane in 8_u64
    {
        let bs = strengths.bs[lane / 2]
        if bs == 0
        {
            continue
        }

        H264.filterChroma((pix + lane - 2 * DeblockTestStride)[0 until 3 * DeblockTestStride + 1], DeblockTestStride, 1, bs, indexA, alpha, beta)
    }
}

func assertDeblockHorizontalCase(seed: u64, indexA: s32, strengths: *const H264.EdgeStrength)
{
    var expected: [128] u8
    var actual:   [128] u8
    for index in 128_u32
    {
        let value = cast(u8, ((index * (seed * 14 + 1) + seed * 29 + 7) & 255))
        expected[index] = value
        actual[index]   = value
    }

    let alpha = cast(s32, H264.DeblockAlpha[cast(u64, indexA)])
    let beta  = cast(s32, H264.DeblockBeta[cast(u64, indexA)])
    referenceFilterLumaHorizontal(expected.buffer + 4 * DeblockTestStride, strengths, indexA, alpha, beta)
    if strengths.bs[0] == 4 or strengths.bs[1] == 4 or strengths.bs[2] == 4 or strengths.bs[3] == 4
    {
        H264.filterLumaStrongHorizontal(actual, DeblockTestStride, strengths, indexA, alpha, beta)
    }
    else
    {
        H264.filterLumaWeakHorizontal(actual, DeblockTestStride, strengths, indexA, alpha, beta)
    }

    Swag.require(Slice.equals(expected, actual))

    referenceFilterChromaHorizontal(expected.buffer + 4 * DeblockTestStride, strengths, indexA, alpha, beta)
    if strengths.bs[0] == 4 or strengths.bs[1] == 4 or strengths.bs[2] == 4 or strengths.bs[3] == 4
    {
        H264.filterChromaStrongHorizontal(actual[2 * DeblockTestStride until], DeblockTestStride, strengths, indexA, alpha, beta)
    }
    else
    {
        H264.filterChromaWeakHorizontal(actual[2 * DeblockTestStride until], DeblockTestStride, strengths, indexA, alpha, beta)
    }

    Swag.require(Slice.equals(expected, actual))
}

#test
{
    const Indices = [16_s32, 24, 32, 40, 51]
    var strengths: H264.EdgeStrength
    for seed in 16_u64
    {
        for indexA in Indices
        {
            for bs0 in 5_u32
            {
                for bs1 in 5_u32
                {
                    for bs2 in 5_u32
                    {
                        for bs3 in 5_u32
                        {
                            strengths.bs = [bs0, bs1, bs2, bs3]
                            assertDeblockHorizontalCase(seed, indexA, ref strengths)
                        }
                    }
                }
            }
        }
    }
}

// The vertical kernels filter sixteen (eight for chroma) lines across a vertical edge; the
// scalar per-line filters of the decoder are the reference. The buffer is a small plane with
// sixteen lines of the test stride, the edge sitting in the middle of each line.
func assertDeblockVerticalCase(seed: u64, indexA: s32, strengths: *const H264.EdgeStrength)
{
    const Lines  = 16_u64
    const Stride = 32_u64
    var expected: [Lines * Stride] u8
    var actual:   [Lines * Stride] u8
    for index in Lines * Stride
    {
        let value = cast(u8, ((index * (seed * 11 + 3) + seed * 17 + 5) & 255))
        expected[index] = value
        actual[index]   = value
    }

    let alpha = cast(s32, H264.DeblockAlpha[cast(u64, indexA)])
    let beta  = cast(s32, H264.DeblockBeta[cast(u64, indexA)])

    // Luma: four strengths, four lines each.
    var reference = expected.buffer + 8
    for segment in 4_u64
    {
        let bs = strengths.bs[segment]
        for _ in 4
        {
            if bs != 0
            {
                H264.filterLuma((reference - 4)[0 until 8], 1, Stride, bs, indexA, alpha, beta)
            }

            reference += Stride
        }
    }

    H264.filterLumaVertical(actual[4 until], Stride, strengths, indexA, alpha, beta)
    Swag.require(Slice.equals(expected, actual))

    // Chroma: four strengths, two lines each, on the same samples.
    reference = expected.buffer + 8
    for segment in 4_u64
    {
        let bs = strengths.bs[segment]
        for _ in 2
        {
            if bs != 0
            {
                H264.filterChroma((reference - 2)[0 until 4], 1, Stride, bs, indexA, alpha, beta)
            }

            reference += Stride
        }
    }

    if strengths.bs[0] < 4 and strengths.bs[1] < 4 and strengths.bs[2] < 4 and strengths.bs[3] < 4
    {
        H264.filterChromaWeakVertical(actual[6 until], Stride, strengths, indexA, alpha, beta)
    }
    else
    {
        H264.filterChromaStrongVertical(actual[6 until], Stride, strengths, indexA, alpha, beta)
    }

    Swag.require(Slice.equals(expected, actual))
}

#test
{
    const Indices = [16_s32, 24, 32, 40, 51]
    var strengths: H264.EdgeStrength
    for seed in 16_u64
    {
        for indexA in Indices
        {
            for bs0 in 5_u32
            {
                for bs1 in 5_u32
                {
                    for bs2 in 5_u32
                    {
                        for bs3 in 5_u32
                        {
                            strengths.bs = [bs0, bs1, bs2, bs3]
                            assertDeblockVerticalCase(seed, indexA, ref strengths)
                        }
                    }
                }
            }
        }
    }
}

// Apply the expected edges directly with the scalar line filters of section 8.7.2.
// The masks and the independently calculated QPs come from the case, before looking
// at the decoder's macroblock metadata. Each bit selects an edge in luma coordinates.
private func referenceIntra420Edges(frame: *H264.Frame, plane, verticalMask, horizontalMask: u32, leftQp, topQp, innerQp, alphaOffset, betaOffset: s32)
{
    let stride = frame.planeStride(plane)
    let side   = plane == 0 ? 16_s32 : 8_s32
    let origin = frame.pixPlane(plane, side, side)
    for direction in 2_u64
    {
        let mask = direction == 0 ? verticalMask : horizontalMask
        let step = direction == 0 ? 1_u64 : stride
        let line = direction == 0 ? stride : 1_u64
        for edge in 4_u32 where mask & (1_u32 << edge)
        {
            if plane != 0 and edge & 1 != 0
            {
                continue
            }

            let qp     = edge != 0 ? innerQp : direction == 0 ? leftQp : topQp
            let indexA = qp + alphaOffset
            let alpha  = cast(s32, H264.DeblockAlpha[cast(u64, indexA)])
            let beta   = cast(s32, H264.DeblockBeta[cast(u64, (qp + betaOffset))])
            let bs     = edge == 0 ? 4_u32 : 3_u32
            let pix    = origin + cast(u64, edge) * cast(u64, side / 4) * step
            for lane in cast(u64, side)
            {
                if plane == 0
                {
                    H264.filterLuma((pix + lane * line - 4 * step)[0 until 7 * step + 1], step, line, bs, indexA, alpha, beta)
                }
                else
                {
                    H264.filterChroma((pix + lane * line - 2 * step)[0 until 3 * step + 1], step, line, bs, indexA, alpha, beta)
                }
            }
        }
    }
}

private func assertIntra420Edges(transform8: bool, idc: u8, leftSlice, topSlice: u16, verticalMask, horizontalMask: u32, lowQp = false)
{
    var expected, actual: H264.Frame
    expected.prepare(2, 2, 1)
    actual.prepare(2, 2, 1)
    var sps: H264.Sps
    sps.mbWidth         = 2
    sps.mbHeight        = 2
    sps.chromaFormat    = 1
    sps.chromaArrayType = 1
    var pps: H264.Pps
    let chromaOffset = lowQp ? 12_s32 : -4_s32
    pps.chromaQpOffset = [chromaOffset, chromaOffset]
    var dec: H264.Decoder
    dec.sps     = ref sps
    dec.pps     = ref pps
    dec.current = ref actual
    dec.mbInfo.resize(4)
    dec.mbInfo[1].class   = H264.MbClassInter
    dec.mbInfo[1].qp      = lowQp ? 24 : 46
    dec.mbInfo[1].sliceId = topSlice
    dec.mbInfo[2].class   = H264.MbClassInter
    dec.mbInfo[2].qp      = lowQp ? 18 : 14
    dec.mbInfo[2].sliceId = leftSlice
    let info = ref dec.mbInfo[3]
    info.class        = transform8 ? H264.MbClassIntra8x8 : H264.MbClassIntra4x4
    info.transform8x8 = transform8
    info.qp           = lowQp ? 12 : 28
    info.sliceId      = 1
    info.deblockIdc   = idc
    info.alphaOffset  = lowQp ? 2 : 4
    info.betaOffset   = -2

    // In left, top, inner order. Table 8-15 maps chroma before averaging at the boundary.
    for plane in 3_u32
    {
        let extent = plane == 0 ? 32_s32 : 16_s32
        for y in extent
        {
            for x in extent
            {
                let pattern = (x / 4) * 7 + (y / 4) * 5 + ((x / 4 * 3 + y / 4 * 5 + cast(s32, plane) * 7) & 7)
                let sample  = cast(u8, (40 + pattern + ((x + y + cast(s32, plane)) & 1)))
                expected.pixPlane(plane, x, y)[0] = sample
                actual.pixPlane(plane, x, y)[0]   = sample
            }
        }

        let leftQp  = plane == 0 ? (lowQp ? 15 : 21) : (lowQp ? 27 : 17)
        let topQp   = plane == 0 ? (lowQp ? 18 : 37) : (lowQp ? 29 : 31)
        let innerQp = plane == 0 ? (lowQp ? 12 : 28) : 24
        referenceIntra420Edges(ref expected, plane, verticalMask, horizontalMask, leftQp, topQp, innerQp, info.alphaOffset, info.betaOffset)
    }

    H264.deblockMb(ref dec, 1, 1)
    Swag.require(Slice.equals(expected.luma.toSlice(), actual.luma.toSlice()))
    Swag.require(Slice.equals(expected.cb.toSlice(), actual.cb.toSlice()))
    Swag.require(Slice.equals(expected.cr.toSlice(), actual.cr.toSlice()))
}

#test
{
    // An enabled slice filters across both inter neighbours even when their slice IDs differ.
    assertIntra420Edges(transform8: false, idc: 0, leftSlice: 2, topSlice: 2, verticalMask: 15, horizontalMask: 15)

    // Deblocking mode 2 can suppress either outer edge. An 8x8 transform also suppresses
    // the two odd luma edges, leaving just the centre of the macroblock.
    assertIntra420Edges(transform8: true, idc: 2, leftSlice: 1, topSlice: 2, verticalMask: 5, horizontalMask: 4)
    assertIntra420Edges(transform8: false, idc: 2, leftSlice: 2, topSlice: 1, verticalMask: 14, horizontalMask: 15)

    // Inner luma is below threshold while the positive chroma offset keeps chroma active.
    assertIntra420Edges(transform8: false, idc: 0, leftSlice: 1, topSlice: 1, verticalMask: 15, horizontalMask: 15, lowQp: true)
    assertIntra420Edges(transform8: false, idc: 1, leftSlice: 1, topSlice: 1, verticalMask: 0, horizontalMask: 0)
}
