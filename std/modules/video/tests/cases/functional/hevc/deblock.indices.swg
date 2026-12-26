#global private

enum EdgeCause
{
    Intra
    Residual
    DifferentMotion
    CloseMotion
    OtherSlicePicture     // The same index names another picture in the second slice.
    OtherSliceIndex       // Another index names the same picture in the second slice.
}

enum PictureBoundary
{
    Ctb
    TileBlocked
    TileAllowed
    SliceBlocked
    SliceAllowed
}

// The P-side state and QP belong to the previous grid column or row.
#test
{
    const Side = 64_s32
    for vertical in [false, true]
    {
        for bitDepth in [8_u32, 10, 12]
        {
            for boundary in [PictureBoundary.Ctb, .TileBlocked, .TileAllowed, .SliceBlocked, .SliceAllowed]
            {
                for cause in [EdgeCause.Intra, .Residual, .DifferentMotion, .CloseMotion, .OtherSlicePicture, .OtherSliceIndex]
                {
                    var sps: Hevc.Sps
                    sps.width        = Side
                    sps.height       = Side
                    sps.ctbLog2Size  = 5
                    sps.ctbSize      = 32
                    sps.widthInCtbs  = 2
                    sps.heightInCtbs = 2
                    sps.sizeInCtbs   = 4
                    sps.subWidthC    = 1
                    sps.subHeightC   = 1
                    sps.bitDepthLuma = bitDepth

                    var frame: Hevc.Frame
                    frame.prepare(ref sps, monochrome: true)
                    let low  = cast(u16, (100_u32 << (bitDepth - 8)))
                    let high = cast(u16, (104_u32 << (bitDepth - 8)))
                    for row in Side
                    {
                        for column in Side
                        {
                            frame.lumaAtMutable(column, row)[0] = (vertical ? column : row) < 32 ? low : high
                        }
                    }

                    var pps:     Hevc.Pps
                    var decoder: Hevc.Decoder
                    pps.tilesEnabled          = boundary == .TileAllowed or boundary == .TileBlocked
                    pps.loopFilterAcrossTiles = boundary == .TileAllowed
                    decoder.activeSps         = ref sps
                    decoder.activePps         = ref pps
                    decoder.current           = ref frame
                    decoder.gridWidth         = 16
                    decoder.gridHeight        = 16
                    decoder.edgeFlags         = Hevc.Decoder.sized(ref decoder.tables.edgeFlags, 256)
                    decoder.predMode          = Hevc.Decoder.sized(ref decoder.tables.predMode, 256)
                    decoder.cbfLuma           = Hevc.Decoder.sized(ref decoder.tables.cbfLuma, 256)
                    decoder.qpY               = Hevc.Decoder.sized(ref decoder.tables.qpY, 256)
                    decoder.motion            = Hevc.Decoder.sized(ref decoder.tables.motion, 256)
                    decoder.ctbRsToTs         = Hevc.Decoder.sized(ref decoder.tables.ctbRsToTs, 4)
                    decoder.tileId            = Hevc.Decoder.sized(ref decoder.tables.tileId, 4)
                    decoder.ctbSliceAddr      = Hevc.Decoder.sized(ref decoder.tables.ctbSliceAddr, 4)
                    decoder.ctbSliceIndex     = Hevc.Decoder.sized(ref decoder.tables.ctbSliceIndex, 4)
                    decoder.ctbRsToTs[1]      = 2
                    decoder.ctbRsToTs[2]      = 1
                    decoder.ctbRsToTs[3]      = 3
                    decoder.tables.sliceParams.add(Hevc.SliceDeblock{false, true, 0, 0})
                    decoder.sliceParams = decoder.tables.sliceParams.toSlice()
                    decoder.tables.sliceParams.add(Hevc.SliceDeblock{false, boundary == .SliceAllowed, 0, 0})
                    decoder.sliceParams = decoder.tables.sliceParams.toSlice()

                    decoder.sliceParams[0].refPoc[0, 1] = 8
                    decoder.sliceParams[1].refPoc[0, 0] = 8

                    let x    = vertical ? 32_s32 : 12_s32
                    let y    = vertical ? 12_s32 : 32_s32
                    let xP   = vertical ? x - 1 : x
                    let yP   = vertical ? y : y - 1
                    let ctbQ = decoder.ctbAddressRs(x, y)
                    let q    = decoder.blockIndex(x, y)
                    let p    = decoder.blockIndex(xP, yP)
                    if pps.tilesEnabled
                    {
                        decoder.tileId[decoder.ctbRsToTs[ctbQ]] = 1
                    }

                    if boundary == .SliceAllowed or boundary == .SliceBlocked
                    {
                        decoder.ctbSliceAddr[ctbQ]  = cast(u32, ctbQ)
                        decoder.ctbSliceIndex[ctbQ] = 1
                    }

                    let changesSlice = boundary == .SliceAllowed or boundary == .SliceBlocked
                    decoder.edgeFlags[q] = vertical ? Hevc.EdgeTransformLeft : Hevc.EdgeTransformTop
                    decoder.qpY[p]       = 40
                    decoder.qpY[q]       = 40
                    switch cause
                    {
                    case .Intra:
                        decoder.predMode[p] = Hevc.ModeIntra

                    case .Residual:
                        decoder.cbfLuma[p] = 1

                    case .DifferentMotion, .CloseMotion:
                        decoder.motion[p].predFlags = 1
                        decoder.motion[q].predFlags = 1
                        decoder.motion[p].refIdx    = [changesSlice ? 1_s8 : 0, 0]
                        decoder.motion[q].refIdx    = [0, 0]
                        decoder.motion[p].mv[0, 0]  = cause == .DifferentMotion ? 4 : 3

                    case .OtherSlicePicture, .OtherSliceIndex:
                        decoder.motion[p].predFlags = 1
                        decoder.motion[q].predFlags = 1
                        decoder.motion[p].refIdx    = [cause == .OtherSliceIndex ? 1_s8 : 0, 0]
                        decoder.motion[q].refIdx    = [0, 0]
                    }

                    decoder.deblockPicture()
                    var isDifferent = cause != .CloseMotion
                    if cause == .OtherSlicePicture
                    {
                        isDifferent = changesSlice
                    }
                    else if cause == .OtherSliceIndex
                    {
                        isDifferent = not changesSlice
                    }

                    let filtered = boundary != .TileBlocked and boundary != .SliceBlocked and isDifferent
                    Swag.require((frame.lumaAtMutable(xP, yP)[0] != low or frame.lumaAtMutable(x, y)[0] != high) == filtered)
                }
            }
        }
    }
}
