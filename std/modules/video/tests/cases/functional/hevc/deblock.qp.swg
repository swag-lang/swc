#global private

#[Swag.NoCopy]
struct DeblockQpPicture
{
    sps:     Hevc.Sps
    pps:     Hevc.Pps
    frame:   Hevc.Frame
    decoder: Hevc.Decoder
}

impl DeblockQpPicture
{
    mtd initialize(vertical: bool, edge: s32, betaOffset: s8)
    {
        .sps.width           = 32
        .sps.height          = 32
        .sps.ctbLog2Size     = 5
        .sps.ctbSize         = 32
        .sps.widthInCtbs     = 1
        .sps.heightInCtbs    = 1
        .sps.sizeInCtbs      = 1
        .sps.subWidthC       = 2
        .sps.subHeightC      = 2
        .sps.chromaArrayType = 1
        .sps.bitDepthLuma    = 8
        .sps.bitDepthChroma  = 8
        .frame.prepare(ref .sps)

        for y in 32_s32
        {
            for x in 32_s32
            {
                .frame.lumaAtMutable(x, y)[0] = (vertical ? x : y) < edge ? 100 : 102
            }
        }

        for plane in 2_u32
        {
            for y in 16_s32
            {
                for x in 16_s32
                {
                    .frame.chromaAtMutable(plane, x, y)[0] = (vertical ? x : y) < edge / 2 ? 100 : 102
                }
            }
        }

        .decoder.activeSps     = ref .sps
        .decoder.activePps     = ref .pps
        .decoder.current       = ref .frame
        .decoder.gridWidth     = 8
        .decoder.gridHeight    = 8
        .decoder.edgeFlags     = Hevc.Decoder.sized(ref .decoder.tables.edgeFlags, 64)
        .decoder.predMode      = Hevc.Decoder.sized(ref .decoder.tables.predMode, 64)
        .decoder.qpY           = Hevc.Decoder.sized(ref .decoder.tables.qpY, 64)
        .decoder.ctbSliceIndex = Hevc.Decoder.sized(ref .decoder.tables.ctbSliceIndex, 1)
        .decoder.tables.sliceParams.add(Hevc.SliceDeblock{false, true, betaOffset, 0})
        .decoder.sliceParams = .decoder.tables.sliceParams.toSlice()

        let x = vertical ? edge : 8
        let y = vertical ? 8 : edge
        let p = .decoder.blockIndex(vertical ? x - 1 : x, vertical ? y : y - 1)
        let q = .decoder.blockIndex(x, y)
        .decoder.edgeFlags[q] = vertical ? Hevc.EdgePredictionLeft : Hevc.EdgePredictionTop
        .decoder.predMode[q]  = Hevc.ModeIntra
        .decoder.qpY[p]       = 14
        .decoder.qpY[q]       = 17
    }
}

// The odd sum rounds to QP 16, where luma beta is first nonzero and the intra tc index is 18.
// A non-aligned chroma edge keeps only luma. Lowering beta keeps only chroma.
#test
{
    for vertical in [false, true]
    {
        for path in 3_s32
        {
            let edge       = path == 0 ? 8_s32 : 16_s32
            let betaOffset = path == 1 ? -1_s8 : 0_s8
            var picture: DeblockQpPicture
            picture.initialize(vertical, edge, betaOffset)
            picture.decoder.deblockPicture()

            let x = vertical ? edge : 8
            let y = vertical ? 8 : edge
            let p = picture.frame.lumaAtMutable(vertical ? x - 1 : x, vertical ? y : y - 1)[0]
            let q = picture.frame.lumaAtMutable(x, y)[0]
            Swag.require(p == (path == 1 ? 100 : 101))
            Swag.require(q == (path == 1 ? 102 : 101))

            let cx = x / 2
            let cy = y / 2
            for plane in 2_u32
            {
                let cp = picture.frame.chromaAtMutable(plane, vertical ? cx - 1 : cx, vertical ? cy : cy - 1)[0]
                let cq = picture.frame.chromaAtMutable(plane, cx, cy)[0]
                Swag.require(cp == (path == 0 ? 100 : 101))
                Swag.require(cq == (path == 0 ? 102 : 101))
            }
        }
    }
}
