#global #[Swag.StrictSafety]
//! Format: H.265/HEVC decoder component.
//! Supported: Progressive YCbCr and monochrome pictures up to sixteen bits, I/P/B slices, tiles, wavefronts, dependent slice segments, PCM and lossless units, both in-loop filters, and the range extension tools.
//! Not supported: separate colour planes, and the multilayer, 3D, and screen content extensions.
//! Role: This file owns video, sequence, and picture parameter-set parsing and capability checks.
//
#global namespace Hevc
#global internal

using Core, Core.Errors

// The largest coding tree block the format allows, and the smallest coding block, in luma samples.
const MaxCtbLog2SizeY      = 6_u32
const MinCbLog2SizeAllowed = 3_u32

// The first profile whose streams use the extension fields of the parameter sets.
private const ProfileRangeExtensions = 4_u32

// A short-term reference picture set holds at most sixteen pictures, clause 7.4.8.
const MaxRefPics = 16_u32

// One short-term reference picture set, after the inter-set prediction of clause 7.4.8 is resolved.
//
// The two halves are kept in the order the standard builds the lists in: `negative` counts down
// from the current picture and `positive` counts up, both by increasing distance.
struct ShortTermRps
{
    negativeCount: u32
    positiveCount: u32
    negativeDelta: [MaxRefPics] s32      // Picture order count deltas, most recent first.
    positiveDelta: [MaxRefPics] s32      // Picture order count deltas, nearest first.
    negativeUsed:  [MaxRefPics] bool     // Whether the current picture may predict from it.
    positiveUsed:  [MaxRefPics] bool
}

impl ShortTermRps
{
    mtd const totalCount()->u32 => .negativeCount + .positiveCount

    // Counts the pictures of this set the current picture is allowed to predict from.
    mtd const usedCount()->u32
    {
        var count = 0_u32
        for index in .negativeCount where .negativeUsed[index]
        {
            count += 1
        }

        for index in .positiveCount where .positiveUsed[index]
        {
            count += 1
        }

        return count
    }
}

// The quantization matrices of clause 7.3.4, expanded to the sample grid.
//
// Four transform sizes carry six matrices each, except the 32x32 size where only the two luma
// matrices exist in 4:2:0. A stream that enables scaling lists without sending any uses the
// default matrices of Tables 7-5 and 7-6.
struct ScalingLists
{
    // Indexed as [sizeId][matrixId][coefficient], in up-right diagonal scan order.
    lists: [4, 6, 64] u8

    // The replacement direct-current coefficient of the 16x16 and 32x32 matrices.
    dc: [2, 6] u8
}

impl ScalingLists
{
    // Fills every matrix with the default of Tables 7-5 and 7-6.
    mtd setDefaults()
    {
        for matrixId in 6_u32
        {
            for index in 16_u32
            {
                .lists[0, matrixId, index] = DefaultScalingList4x4[index]
            }

            for sizeId in 1 until 4_u32
            {
                for index in 64_u32
                {
                    .lists[sizeId, matrixId, index] = matrixId < 3 ? DefaultScalingListIntra[index] : DefaultScalingListInter[index]
                }
            }
        }

        for sizeId in 2_u32
        {
            for matrixId in 6_u32
            {
                .dc[sizeId, matrixId] = 16
            }
        }
    }

    // Fills every matrix with sixteen, which is what a stream without scaling lists uses.
    mtd setFlat()
    {
        Memory.set(ref .lists, 16, #sizeof(.lists))
        Memory.set(ref .dc, 16, #sizeof(.dc))
    }

    // Reads one `scaling_list_data` structure, clause 7.3.4.
    mtd read(reader: *BitReader, fullChroma: bool) fail
    {
        for sizeId in 4_u32
        {
            var matrixId = 0_u32
            while matrixId < 6
            {
                // Only the two luma matrices are sent for the 32x32 size.
                let step = sizeId == 3 ? 3_u32 : 1_u32
                if reader.bit() == 0
                {
                    // A matrix that predicts from an earlier one, or from the default when the
                    // delta selects itself.
                    let delta = reader.ue()
                    if delta > matrixId / step
                    {
                        fail InvalidFormatError{"HEVC scaling list refers to a matrix that does not precede it"}
                    }

                    if delta == 0
                    {
                        .setDefaultMatrix(sizeId, matrixId)
                    }
                    else
                    {
                        let source = matrixId - delta * step
                        for index in 64_u32
                        {
                            .lists[sizeId, matrixId, index] = .lists[sizeId, source, index]
                        }

                        if sizeId > 1
                        {
                            .dc[sizeId - 2, matrixId] = .dc[sizeId - 2, source]
                        }
                    }
                }
                else
                {
                    let count    = sizeId == 0 ? 16_u32 : 64_u32
                    var nextCoef = 8_s32
                    if sizeId > 1
                    {
                        let dcMinus8 = reader.se()
                        if dcMinus8 < -7 or dcMinus8 > 247
                        {
                            fail InvalidFormatError{"HEVC scaling list direct-current coefficient is out of range"}
                        }

                        .dc[sizeId - 2, matrixId] = cast(u8, (dcMinus8 + 8))
                        nextCoef = dcMinus8 + 8
                    }

                    for index in count
                    {
                        nextCoef = (nextCoef + reader.se() + 256) % 256
                        .lists[sizeId, matrixId, index] = cast(u8, nextCoef)
                    }
                }

                matrixId += step
            }
        }

        if reader.overran
        {
            fail InvalidFormatError{"HEVC scaling list data is truncated"}
        }

        // A 32x32 chroma block in 4:4:4 uses the corresponding 16x16 matrix's values.
        if fullChroma
        {
            for matrixId in [1_u32, 2, 4, 5]
            {
                for index in 64_u32
                {
                    .lists[3, matrixId, index] = .lists[2, matrixId, index]
                }

                .dc[1, matrixId] = .dc[0, matrixId]
            }
        }
    }

    // Restores one matrix to the default of Tables 7-5 and 7-6.
    private mtd setDefaultMatrix(sizeId, matrixId: u32)
    {
        if not sizeId
        {
            for index in 16_u32
            {
                .lists[0, matrixId, index] = DefaultScalingList4x4[index]
            }

            return
        }

        for index in 64_u32
        {
            .lists[sizeId, matrixId, index] = matrixId < 3 ? DefaultScalingListIntra[index] : DefaultScalingListInter[index]
        }

        if sizeId > 1
        {
            .dc[sizeId - 2, matrixId] = 16
        }
    }
}

// One sequence parameter set, clause 7.3.2.2.1, with the variables clause 7.4.3.2.1 derives.
struct Sps
{
    valid: bool

    chromaFormatIdc:           u32
    separateColour:            bool
    width:                     u32     // pic_width_in_luma_samples.
    height:                    u32     // pic_height_in_luma_samples.
    cropLeft:                  u32
    cropRight:                 u32
    cropTop:                   u32
    cropBottom:                u32
    bitDepthLuma:              u32
    bitDepthChroma:            u32
    vpsId:                     u32
    log2MaxPocLsb:             u32
    maxDecPicBuffering:        u32
    maxNumReorder:             u32
    maxLatencyIncreasePlusOne: u32

    minCbLog2Size:      u32     // MinCbLog2SizeY.
    ctbLog2Size:        u32     // CtbLog2SizeY.
    minTbLog2Size:      u32     // MinTbLog2SizeY.
    maxTbLog2Size:      u32     // MaxTbLog2SizeY.
    maxTrafoDepthInter: u32
    maxTrafoDepthIntra: u32

    scalingListEnabled:    bool
    ampEnabled:            bool
    saoEnabled:            bool
    pcmEnabled:            bool
    pcmBitDepthLuma:       u32
    pcmBitDepthChroma:     u32
    pcmLog2MinSize:        u32
    pcmLog2MaxSize:        u32
    pcmLoopFilterDisabled: bool

    numShortTermRps: u32
    shortTermRps:    [65] ShortTermRps

    longTermRefPics:       bool
    numLongTermRefPicsSps: u32
    ltPocLsbSps:           [32] u32
    ltUsedByCurrSps:       [32] bool

    temporalMvpEnabled:      bool
    strongIntraSmoothing:    bool
    hasVideoSignal:          bool     // The full-range flag is explicitly present.
    fullRange:               bool
    chromaLocation:          ChromaLocation
    transferCharacteristics: u8  = 2     // H.273 transfer_characteristics; 2 means unspecified.
    colourPrimaries:         u8  = 2     // H.273 colour_primaries; 2 means unspecified.
    matrixCoefficients:      u8  = 2     // H.273 matrix_coefficients; 2 means unspecified.
    sampleAspectWidth:       u32 = 1
    sampleAspectHeight:      u32 = 1
    fieldSequence:           bool
    vuiTimingPresent:        bool
    vuiTimeScale:            u32
    vuiTicksPerPicture:      u64

    // Clause 7.4.3.2.2: the range extensions, which Main 10 leaves off.
    transformSkipRotation:    bool
    transformSkipContext:     bool
    implicitRdpcm:            bool
    explicitRdpcm:            bool
    extendedPrecision:        bool
    hasExtensions:            bool     // The profile gives a meaning to the extension fields.
    residualExtensions:       bool     // One of the tools that change how residuals are read or rebuilt.
    intraSmoothingDisabled:   bool
    highPrecisionOffsets:     bool
    persistentRiceAdaptation: bool
    cabacBypassAlignment:     bool
    wideResiduals:            bool     // Coefficients or samples exceed the lanes of the usual transforms.

    scalingLists: ScalingLists

    // Derived geometry.
    ctbSize:         u32
    minCbSize:       u32
    widthInCtbs:     u32
    heightInCtbs:    u32
    sizeInCtbs:      u32
    widthInMinCbs:   u32
    heightInMinCbs:  u32
    widthInMinTbs:   u32
    heightInMinTbs:  u32
    qpBdOffsetY:     s32
    qpBdOffsetC:     s32
    subWidthC:       u32
    subHeightC:      u32
    chromaArrayType: u32
}

impl Sps
{
    // Returns the visible picture size after the conformance window is applied.
    mtd const visibleWidth()->u32  => .width - (.cropLeft + .cropRight) * .subWidthC
    mtd const visibleHeight()->u32 => .height - (.cropTop + .cropBottom) * .subHeightC

    // Returns how many bits the magnitude of a coefficient takes, equations 8-300 and 8-304.
    mtd const log2TransformRange(component: u32)->u32
    {
        let bitDepth = component ? .bitDepthChroma : .bitDepthLuma
        return .extendedPrecision ? Math.max(Log2TransformRange, bitDepth + 6) : Log2TransformRange
    }

    // Reads one sequence parameter set, clause 7.3.2.2.1.
    mtd read(reader: *BitReader) fail
    {
        .sampleAspectWidth  = 1
        .sampleAspectHeight = 1
        .vpsId = reader.read(4)
        let maxSubLayersMinus1 = reader.read(3)
        discard reader.bit()

        // The first profiles leave the extension bits, and whatever follows them, without a meaning.
        .hasExtensions = (try readProfileTierLevel(reader, maxSubLayersMinus1)) >= ProfileRangeExtensions

        discard reader.ue()
        .chromaFormatIdc = reader.ue()
        if .chromaFormatIdc == 3
        {
            .separateColour = reader.bit() != 0
        }

        if .chromaFormatIdc > 3 or .separateColour
        {
            fail UnsupportedFormatError{"HEVC decoder accepts YCbCr with jointly coded color planes"}
        }

        .subWidthC       = .chromaFormatIdc == 1 or .chromaFormatIdc == 2 ? 2 : 1
        .subHeightC      = .chromaFormatIdc == 1 ? 2 : 1
        .chromaArrayType = .chromaFormatIdc

        .width  = reader.ue()
        .height = reader.ue()

        if .width > 16384 or .height > 16384
        {
            fail UnsupportedFormatError{"HEVC picture exceeds the supported size"}
        }

        if reader.bit()
        {
            .cropLeft   = reader.ue()
            .cropRight  = reader.ue()
            .cropTop    = reader.ue()
            .cropBottom = reader.ue()
        }

        let lumaMinus8   = reader.ue()
        let chromaMinus8 = reader.ue()
        if lumaMinus8 > 8 or chromaMinus8 > 8
        {
            fail InvalidFormatError{"HEVC sequence declares a bit depth over sixteen"}
        }

        .bitDepthLuma   = lumaMinus8 + 8
        .bitDepthChroma = chromaMinus8 + 8

        let log2MaxPocLsbMinus4 = reader.ue()
        if log2MaxPocLsbMinus4 > 12
        {
            fail InvalidFormatError{"HEVC picture order count range is out of bounds"}
        }

        .log2MaxPocLsb = log2MaxPocLsbMinus4 + 4

        let subLayerOrdering = reader.bit() != 0
        for _ in (subLayerOrdering ? 0_u32 : maxSubLayersMinus1) to maxSubLayersMinus1
        {
            .maxDecPicBuffering        = reader.ue() + 1
            .maxNumReorder             = reader.ue()
            .maxLatencyIncreasePlusOne = reader.ue()
        }

        .minCbLog2Size      = reader.ue() + 3
        .ctbLog2Size        = .minCbLog2Size + reader.ue()
        .minTbLog2Size      = reader.ue() + 2
        .maxTbLog2Size      = .minTbLog2Size + reader.ue()
        .maxTrafoDepthInter = reader.ue()
        .maxTrafoDepthIntra = reader.ue()
        if .ctbLog2Size > MaxCtbLog2SizeY or
           .minCbLog2Size < MinCbLog2SizeAllowed or
           .minCbLog2Size > .ctbLog2Size
        {
            fail InvalidFormatError{"HEVC coding block sizes are out of range"}
        }

        if .maxTbLog2Size > 5 or .minTbLog2Size < 2 or .minTbLog2Size > .maxTbLog2Size
        {
            fail InvalidFormatError{"HEVC transform block sizes are out of range"}
        }

        .scalingListEnabled = reader.bit() != 0
        .scalingLists.setFlat()
        if .scalingListEnabled
        {
            .scalingLists.setDefaults()
            if reader.bit()
            {
                try .scalingLists.read(reader, .chromaFormatIdc == 3)
            }
        }

        .ampEnabled = reader.bit() != 0
        .saoEnabled = reader.bit() != 0
        .pcmEnabled = reader.bit() != 0
        if .pcmEnabled
        {
            .pcmBitDepthLuma       = reader.read(4) + 1
            .pcmBitDepthChroma     = reader.read(4) + 1
            .pcmLog2MinSize        = reader.ue() + 3
            .pcmLog2MaxSize        = .pcmLog2MinSize + reader.ue()
            .pcmLoopFilterDisabled = reader.bit() != 0
            if .pcmBitDepthLuma > .bitDepthLuma or
               .pcmBitDepthChroma > .bitDepthChroma or
               .pcmLog2MaxSize > Math.min(.ctbLog2Size, 5)
            {
                fail InvalidFormatError{"HEVC sequence declares impossible raw blocks"}
            }
        }

        .numShortTermRps = reader.ue()
        if .numShortTermRps > 64
        {
            fail InvalidFormatError{"HEVC sequence declares too many short-term reference picture sets"}
        }

        for index in .numShortTermRps
        {
            try readShortTermRps(reader, .shortTermRps, index, .numShortTermRps)
        }

        .longTermRefPics = reader.bit() != 0
        if .longTermRefPics
        {
            .numLongTermRefPicsSps = reader.ue()
            if .numLongTermRefPicsSps > 32
            {
                fail InvalidFormatError{"HEVC sequence declares too many long-term reference pictures"}
            }

            for index in .numLongTermRefPicsSps
            {
                .ltPocLsbSps[index]     = reader.read(.log2MaxPocLsb)
                .ltUsedByCurrSps[index] = reader.bit() != 0
            }
        }

        .temporalMvpEnabled   = reader.bit() != 0
        .strongIntraSmoothing = reader.bit() != 0

        // Video usability information carries the range and colour matrix used when the decoded
        // planes are presented. The rest is walked far enough to reach the following syntax.
        if reader.bit()
        {
            try readVuiParameters(reader, maxSubLayersMinus1, me)
        }

        if reader.bit()
        {
            let rangeExtension = reader.bit() != 0
            discard reader.read(2)
            let screenContent = reader.bit() != 0
            discard reader.read(4)

            if rangeExtension and .hasExtensions
            {
                .transformSkipRotation    = reader.bit() != 0
                .transformSkipContext     = reader.bit() != 0
                .implicitRdpcm            = reader.bit() != 0
                .explicitRdpcm            = reader.bit() != 0
                .extendedPrecision        = reader.bit() != 0
                .intraSmoothingDisabled   = reader.bit() != 0
                .highPrecisionOffsets     = reader.bit() != 0
                .persistentRiceAdaptation = reader.bit() != 0
                .cabacBypassAlignment     = reader.bit() != 0
            }

            // The multilayer and 3D extensions say nothing about the base layer.
            if screenContent and .hasExtensions
            {
                fail UnsupportedFormatError{"HEVC screen content extensions are not supported"}
            }

            .residualExtensions = .transformSkipRotation or
                                  .transformSkipContext or
                                  .implicitRdpcm or
                                  .explicitRdpcm or
                                  .persistentRiceAdaptation or
                                  .cabacBypassAlignment
        }

        .wideResiduals      = .extendedPrecision or isDeepSample(.bitDepthLuma) or isDeepSample(.bitDepthChroma)
        .residualExtensions = .residualExtensions or .wideResiduals

        if reader.overran
        {
            fail InvalidFormatError{"HEVC sequence parameter set is truncated"}
        }

        .derive()
        try .validate()
        .valid = true
    }

    // Computes the geometry clause 7.4.3.2.1 derives from the coded sizes.
    private mtd derive()
    {
        .ctbSize        = 1_u32 << .ctbLog2Size
        .minCbSize      = 1_u32 << .minCbLog2Size
        .widthInCtbs    = (.width + .ctbSize - 1) / .ctbSize
        .heightInCtbs   = (.height + .ctbSize - 1) / .ctbSize
        .sizeInCtbs     = .widthInCtbs * .heightInCtbs
        .widthInMinCbs  = .width / .minCbSize
        .heightInMinCbs = .height / .minCbSize
        .widthInMinTbs  = .width >> .minTbLog2Size
        .heightInMinTbs = .height >> .minTbLog2Size
        .qpBdOffsetY    = cast(s32, (.bitDepthLuma - 8)) * 6
        .qpBdOffsetC    = cast(s32, (.bitDepthChroma - 8)) * 6
    }

    // Rejects a sequence this decoder cannot reconstruct.
    private mtd const validate() fail
    {
        if not .width or not .height
        {
            fail InvalidFormatError{"HEVC sequence declares an empty picture"}
        }

        if .width % .minCbSize or .height % .minCbSize
        {
            fail InvalidFormatError{"HEVC picture size is not a multiple of the minimum coding block"}
        }

        if .maxDecPicBuffering > 16
        {
            fail InvalidFormatError{"HEVC decoded picture buffer exceeds sixteen pictures"}
        }

        let cropWidth  = (cast(u64, .cropLeft) + cast(u64, .cropRight)) * cast(u64, .subWidthC)
        let cropHeight = (cast(u64, .cropTop) + cast(u64, .cropBottom)) * cast(u64, .subHeightC)
        if cropWidth >= cast(u64, .width) or cropHeight >= cast(u64, .height)
        {
            fail InvalidFormatError{"HEVC conformance window leaves no visible picture"}
        }
    }
}

// One picture parameter set, clause 7.3.2.3.1.
struct Pps
{
    valid: bool

    spsId:                       u32
    dependentSliceSegments:      bool
    outputFlagPresent:           bool
    numExtraSliceHeaderBits:     u32
    signDataHiding:              bool
    cabacInitPresent:            bool
    numRefIdxL0Default:          u32
    numRefIdxL1Default:          u32
    initQp:                      s32
    constrainedIntraPred:        bool
    transformSkipEnabled:        bool
    cuQpDeltaEnabled:            bool
    diffCuQpDeltaDepth:          u32
    cbQpOffset:                  s32
    crQpOffset:                  s32
    sliceChromaQpOffsetsPresent: bool
    weightedPred:                bool
    weightedBipred:              bool
    transquantBypassEnabled:     bool
    tilesEnabled:                bool
    entropyCodingSync:           bool
    numTileColumns:              u32  = 1
    numTileRows:                 u32  = 1
    uniformSpacing:              bool = true
    columnWidth:                 [32] u32
    rowHeight:                   [32] u32
    loopFilterAcrossTiles:       bool = true
    loopFilterAcrossSlices:      bool
    deblockingControlPresent:    bool
    deblockingOverrideEnabled:   bool
    deblockingDisabled:          bool
    betaOffsetDiv2:              s32
    tcOffsetDiv2:                s32
    scalingListDataPresent:      bool
    listsModificationPresent:    bool
    log2ParallelMergeLevel:      u32
    sliceHeaderExtension:        bool

    // Clause 7.3.2.3.2: the range extensions.
    log2MaxTransformSkipSize:  u32 = 2
    crossComponentPrediction:  bool
    chromaQpOffsetListEnabled: bool
    diffCuChromaQpOffsetDepth: u32
    chromaQpOffsetListLen:     u32
    cbQpOffsetList:            [6] s32
    crQpOffsetList:            [6] s32
    log2SaoOffsetScaleLuma:    u32
    log2SaoOffsetScaleChroma:  u32
    extendedContexts:          bool     // The slices read syntax only the range extensions have.

    scalingLists: ScalingLists

    // Derived tile geometry, clause 6.5.1.
    colBoundary: [33] u32
    rowBoundary: [33] u32
}

impl Pps
{
    // Reads one picture parameter set, clause 7.3.2.3.1.
    //
    // `sps` is the sequence this set refers to, which the caller resolved from the identifier the
    // set carries: the tile geometry cannot be derived without it.
    mtd read(reader: *BitReader, sps: *const Sps) fail
    {
        .spsId = reader.ue()
        .dependentSliceSegments  = reader.bit() != 0
        .outputFlagPresent       = reader.bit() != 0
        .numExtraSliceHeaderBits = reader.read(3)
        .signDataHiding          = reader.bit() != 0
        .cabacInitPresent        = reader.bit() != 0
        let numRefIdxL0DefaultMinus1 = reader.ue()
        if numRefIdxL0DefaultMinus1 >= MaxRefPics
        {
            fail InvalidFormatError{"HEVC picture parameter set declares too many default reference pictures"}
        }

        .numRefIdxL0Default = numRefIdxL0DefaultMinus1 + 1

        let numRefIdxL1DefaultMinus1 = reader.ue()
        if numRefIdxL1DefaultMinus1 >= MaxRefPics
        {
            fail InvalidFormatError{"HEVC picture parameter set declares too many default reference pictures"}
        }

        .numRefIdxL1Default   = numRefIdxL1DefaultMinus1 + 1
        .initQp = reader.se() + 26
        .constrainedIntraPred = reader.bit() != 0
        .transformSkipEnabled = reader.bit() != 0
        .cuQpDeltaEnabled     = reader.bit() != 0
        if .cuQpDeltaEnabled
        {
            .diffCuQpDeltaDepth = reader.ue()
        }

        .cbQpOffset                  = reader.se()
        .crQpOffset                  = reader.se()
        .sliceChromaQpOffsetsPresent = reader.bit() != 0
        .weightedPred                = reader.bit() != 0
        .weightedBipred              = reader.bit() != 0
        .transquantBypassEnabled     = reader.bit() != 0
        .tilesEnabled                = reader.bit() != 0
        .entropyCodingSync           = reader.bit() != 0
        if .tilesEnabled
        {
            let numTileColumnsMinus1 = reader.ue()
            let numTileRowsMinus1    = reader.ue()
            if numTileColumnsMinus1 >= Swag.U32.Max or numTileRowsMinus1 >= Swag.U32.Max
            {
                fail InvalidFormatError{"HEVC tile count overflows its syntax bias"}
            }

            .numTileColumns = numTileColumnsMinus1 + 1
            .numTileRows    = numTileRowsMinus1 + 1
            if .numTileColumns > 32 or .numTileRows > 32
            {
                fail UnsupportedFormatError{"HEVC picture declares more than thirty-two tile rows or columns"}
            }

            .uniformSpacing = reader.bit() != 0
            if not .uniformSpacing
            {
                for index in .numTileColumns - 1
                {
                    let columnWidthMinus1 = reader.ue()
                    if columnWidthMinus1 >= Swag.U32.Max
                    {
                        fail InvalidFormatError{"HEVC tile column width overflows its syntax bias"}
                    }

                    .columnWidth[index] = columnWidthMinus1 + 1
                }

                for index in .numTileRows - 1
                {
                    let rowHeightMinus1 = reader.ue()
                    if rowHeightMinus1 >= Swag.U32.Max
                    {
                        fail InvalidFormatError{"HEVC tile row height overflows its syntax bias"}
                    }

                    .rowHeight[index] = rowHeightMinus1 + 1
                }
            }

            .loopFilterAcrossTiles = reader.bit() != 0
        }

        .loopFilterAcrossSlices   = reader.bit() != 0
        .deblockingControlPresent = reader.bit() != 0
        if .deblockingControlPresent
        {
            .deblockingOverrideEnabled = reader.bit() != 0
            .deblockingDisabled        = reader.bit() != 0
            if not .deblockingDisabled
            {
                .betaOffsetDiv2 = reader.se()
                .tcOffsetDiv2   = reader.se()
            }
        }

        .scalingListDataPresent = reader.bit() != 0
        .scalingLists = sps.scalingLists
        if .scalingListDataPresent
        {
            try .scalingLists.read(reader, sps.chromaFormatIdc == 3)
        }

        .listsModificationPresent = reader.bit() != 0
        .log2ParallelMergeLevel   = reader.ue() + 2
        .sliceHeaderExtension     = reader.bit() != 0

        if reader.bit()
        {
            let rangeExtension = reader.bit() != 0
            discard reader.read(2)
            let screenContent = reader.bit() != 0
            discard reader.read(4)
            if rangeExtension and sps.hasExtensions
            {
                if .transformSkipEnabled
                {
                    let log2MaxTransformSkipSizeMinus2 = reader.ue()
                    if log2MaxTransformSkipSizeMinus2 > sps.maxTbLog2Size - 2
                    {
                        fail InvalidFormatError{"HEVC transform skip size exceeds the sequence transform size"}
                    }

                    .log2MaxTransformSkipSize = log2MaxTransformSkipSizeMinus2 + 2
                }

                .crossComponentPrediction  = reader.bit() != 0
                .chromaQpOffsetListEnabled = reader.bit() != 0
                if .chromaQpOffsetListEnabled
                {
                    .diffCuChromaQpOffsetDepth = reader.ue()
                    .chromaQpOffsetListLen     = reader.ue() + 1
                    if .chromaQpOffsetListLen > 6 or .diffCuChromaQpOffsetDepth > sps.ctbLog2Size - sps.minCbLog2Size
                    {
                        fail InvalidFormatError{"HEVC chroma quantization offset list is out of range"}
                    }

                    for index in .chromaQpOffsetListLen
                    {
                        .cbQpOffsetList[index] = reader.se()
                        .crQpOffsetList[index] = reader.se()
                    }
                }

                .log2SaoOffsetScaleLuma   = reader.ue()
                .log2SaoOffsetScaleChroma = reader.ue()
            }

            if screenContent and sps.hasExtensions
            {
                fail UnsupportedFormatError{"HEVC screen content extensions are not supported"}
            }

            if .crossComponentPrediction and sps.chromaArrayType != 3
            {
                fail InvalidFormatError{"HEVC cross-component prediction needs 4:4:4 sampling"}
            }

            if .log2SaoOffsetScaleLuma > Math.max(sps.bitDepthLuma, 10_u32) - 10 or
               .log2SaoOffsetScaleChroma > Math.max(sps.bitDepthChroma, 10_u32) - 10
            {
                fail InvalidFormatError{"HEVC sample adaptive offset scale exceeds its depth limit"}
            }
        }

        if reader.overran
        {
            fail InvalidFormatError{"HEVC picture parameter set is truncated"}
        }

        if .initQp < -sps.qpBdOffsetY or .initQp > 51
        {
            fail InvalidFormatError{"HEVC initial quantization parameter is out of range"}
        }

        .extendedContexts = sps.explicitRdpcm or .crossComponentPrediction or .chromaQpOffsetListEnabled
        try .deriveTiles(sps)
        .valid = true
    }

    // Computes the tile column and row boundaries of clause 6.5.1, in coding tree blocks.
    private mtd deriveTiles(sps: *const Sps) fail
    {
        if .numTileColumns > sps.widthInCtbs or .numTileRows > sps.heightInCtbs
        {
            fail InvalidFormatError{"HEVC tile count exceeds the picture's coding tree block dimensions"}
        }

        if .uniformSpacing
        {
            for index in .numTileColumns + 1
            {
                .colBoundary[index] = index * sps.widthInCtbs / .numTileColumns
            }

            for index in .numTileRows + 1
            {
                .rowBoundary[index] = index * sps.heightInCtbs / .numTileRows
            }

            return
        }

        .colBoundary[0] = 0
        var columnWidth = 0_u64
        for index in .numTileColumns - 1
        {
            columnWidth += cast(u64, .columnWidth[index])
            if columnWidth >= cast(u64, sps.widthInCtbs)
            {
                fail InvalidFormatError{"HEVC tile columns exceed the picture width"}
            }

            .colBoundary[index + 1] = cast(u32, columnWidth)
        }

        .colBoundary[.numTileColumns] = sps.widthInCtbs

        .rowBoundary[0] = 0
        var rowHeight = 0_u64
        for index in .numTileRows - 1
        {
            rowHeight += cast(u64, .rowHeight[index])
            if rowHeight >= cast(u64, sps.heightInCtbs)
            {
                fail InvalidFormatError{"HEVC tile rows exceed the picture height"}
            }

            .rowBoundary[index + 1] = cast(u32, rowHeight)
        }

        .rowBoundary[.numTileRows] = sps.heightInCtbs
    }

    // Returns the tile a coding tree block belongs to, or zero when the picture is one tile.
    mtd const tileOf(ctbX, ctbY: u32)->u32
    {
        if not .tilesEnabled
        {
            return 0
        }

        var column = 0_u32
        while column + 1 < .numTileColumns and ctbX >= .colBoundary[column + 1]
        {
            column += 1
        }

        var row = 0_u32
        while row + 1 < .numTileRows and ctbY >= .rowBoundary[row + 1]
        {
            row += 1
        }

        return row * .numTileColumns + column
    }
}

// Reads and discards one `profile_tier_level` structure, clause 7.3.3.
//
// Returns the profile, which says whether the extensions of the parameter sets mean anything. The
// rest does not change how a conforming stream decodes, and is skipped.
func readProfileTierLevel(reader: *BitReader, maxSubLayersMinus1: u32)->u32 fail
{
    // The profile, tier and constraint flags take eighty-eight bits whatever the profile, and the
    // level identifier eight more.
    let profile = (reader.read(32) >> 24) & 31
    discard reader.read(32)
    discard reader.read(24)
    discard reader.read(8)

    var profilePresent, levelPresent: [8] bool
    for index in maxSubLayersMinus1
    {
        profilePresent[index] = reader.bit() != 0
        levelPresent[index]   = reader.bit() != 0
    }

    if maxSubLayersMinus1 > 0
    {
        for _ in maxSubLayersMinus1 until 8_u32
        {
            discard reader.read(2)
        }
    }

    for index in maxSubLayersMinus1
    {
        if profilePresent[index]
        {
            discard reader.read(32)
            discard reader.read(32)
            discard reader.read(24)
        }

        if levelPresent[index]
        {
            discard reader.read(8)
        }
    }

    if reader.overran
    {
        fail InvalidFormatError{"HEVC profile, tier and level structure is truncated"}
    }

    return profile
}

// Reads one short-term reference picture set into `sets[index]`, clause 7.3.7.
//
// A set may state its pictures directly, or predict them from an earlier set by shifting every
// delta by one picture order count difference; the prediction is resolved here so nothing
// downstream has to know which spelling the stream used.
func readShortTermRps(reader: *BitReader, sets: [..] ShortTermRps, index, count: u32) fail
{
    var target: ShortTermRps

    var interPrediction = false
    if index != 0
    {
        interPrediction = reader.bit() != 0
    }

    if not interPrediction
    {
        let negative = reader.ue()
        let positive = reader.ue()
        if negative > MaxRefPics or positive > MaxRefPics or negative + positive > MaxRefPics
        {
            fail InvalidFormatError{"HEVC reference picture set holds too many pictures"}
        }

        target.negativeCount = negative
        target.positiveCount = positive

        var previous = 0_s32
        for entry in negative
        {
            previous -= cast(s32, (reader.ue() + 1))
            target.negativeDelta[entry] = previous
            target.negativeUsed[entry]  = reader.bit() != 0
        }

        previous = 0
        for entry in positive
        {
            previous += cast(s32, (reader.ue() + 1))
            target.positiveDelta[entry] = previous
            target.positiveUsed[entry]  = reader.bit() != 0
        }

        sets[index] = target
        if reader.overran
        {
            fail InvalidFormatError{"HEVC reference picture set is truncated"}
        }

        return
    }

    var deltaIdx = 1_u32
    if index == count
    {
        deltaIdx = reader.ue() + 1
    }

    if deltaIdx > index
    {
        fail InvalidFormatError{"HEVC reference picture set predicts from a set that does not precede it"}
    }

    let sign        = reader.bit()
    let absDelta    = cast(s32, (reader.ue() + 1))
    let deltaRps    = sign ? -absDelta : absDelta
    let source      = ref sets[index - deltaIdx]
    let sourceTotal = source.totalCount()

    var used, useDelta: [MaxRefPics + 1] bool
    for entry in sourceTotal + 1
    {
        used[entry]     = reader.bit() != 0
        useDelta[entry] = true
        if not used[entry]
        {
            useDelta[entry] = reader.bit() != 0
        }
    }

    // Clause 7.4.8, equation 7-61: the pictures of the source set, shifted by `deltaRps`, keep
    // their order once split back into the two halves by sign.
    var negativeCount = 0_u32
    for entry in source.positiveCount
    {
        let index2 = source.positiveCount - 1 - entry
        let delta  = source.positiveDelta[index2] + deltaRps
        if delta < 0 and useDelta[source.negativeCount + index2]
        {
            if negativeCount >= MaxRefPics
            {
                fail InvalidFormatError{"HEVC predicted reference picture set holds too many pictures"}
            }

            target.negativeDelta[negativeCount] = delta
            target.negativeUsed[negativeCount]  = used[source.negativeCount + index2]
            negativeCount += 1
        }
    }

    if deltaRps < 0 and useDelta[sourceTotal]
    {
        if negativeCount >= MaxRefPics
        {
            fail InvalidFormatError{"HEVC predicted reference picture set holds too many pictures"}
        }

        target.negativeDelta[negativeCount] = deltaRps
        target.negativeUsed[negativeCount]  = used[sourceTotal]
        negativeCount += 1
    }

    for entry in source.negativeCount
    {
        let delta = source.negativeDelta[entry] + deltaRps
        if delta < 0 and useDelta[entry]
        {
            if negativeCount >= MaxRefPics
            {
                fail InvalidFormatError{"HEVC predicted reference picture set holds too many pictures"}
            }

            target.negativeDelta[negativeCount] = delta
            target.negativeUsed[negativeCount]  = used[entry]
            negativeCount += 1
        }
    }

    var positiveCount = 0_u32
    for entry in source.negativeCount
    {
        let index2 = source.negativeCount - 1 - entry
        let delta  = source.negativeDelta[index2] + deltaRps
        if delta > 0 and useDelta[index2]
        {
            if positiveCount >= MaxRefPics
            {
                fail InvalidFormatError{"HEVC predicted reference picture set holds too many pictures"}
            }

            target.positiveDelta[positiveCount] = delta
            target.positiveUsed[positiveCount]  = used[index2]
            positiveCount += 1
        }
    }

    if deltaRps > 0 and useDelta[sourceTotal]
    {
        if positiveCount >= MaxRefPics
        {
            fail InvalidFormatError{"HEVC predicted reference picture set holds too many pictures"}
        }

        target.positiveDelta[positiveCount] = deltaRps
        target.positiveUsed[positiveCount]  = used[sourceTotal]
        positiveCount += 1
    }

    for entry in source.positiveCount
    {
        let delta = source.positiveDelta[entry] + deltaRps
        if delta > 0 and useDelta[source.negativeCount + entry]
        {
            if positiveCount >= MaxRefPics
            {
                fail InvalidFormatError{"HEVC predicted reference picture set holds too many pictures"}
            }

            target.positiveDelta[positiveCount] = delta
            target.positiveUsed[positiveCount]  = used[source.negativeCount + entry]
            positiveCount += 1
        }
    }

    if negativeCount > MaxRefPics or positiveCount > MaxRefPics
    {
        fail InvalidFormatError{"HEVC predicted reference picture set holds too many pictures"}
    }

    target.negativeCount = negativeCount
    target.positiveCount = positiveCount
    sets[index] = target

    if reader.overran
    {
        fail InvalidFormatError{"HEVC reference picture set is truncated"}
    }
}

// Reads the presentation fields of one `vui_parameters` structure and skips the rest, clause E.2.1.
func readVuiParameters(reader: *BitReader, maxSubLayersMinus1: u32, sps: *Sps) fail
{
    if reader.bit()
    {
        readSampleAspectRatio(reader, sps)
    }

    if reader.bit()
    {
        discard reader.bit()
    }

    if reader.bit()
    {
        discard reader.read(3)
        sps.hasVideoSignal = true
        sps.fullRange      = reader.bit() != 0
        if reader.bit()
        {
            sps.colourPrimaries         = cast(u8, reader.read(8))
            sps.transferCharacteristics = cast(u8, reader.read(8))
            sps.matrixCoefficients      = cast(u8, reader.read(8))
        }
    }

    if reader.bit()
    {
        sps.chromaLocation = chromaLocationOf(reader.ue())
        discard reader.ue()
    }

    discard reader.bit()
    sps.fieldSequence = reader.bit() != 0
    discard reader.bit()
    if reader.bit()
    {
        discard reader.ue()
        discard reader.ue()
        discard reader.ue()
        discard reader.ue()
    }

    sps.vuiTimingPresent = reader.bit() != 0
    if sps.vuiTimingPresent
    {
        let ticks = cast(u64, reader.read(32))
        sps.vuiTimeScale = reader.read(32)
        let ticksPerPoc = reader.bit() ? cast(u64, reader.ue()) + 1 : 1
        sps.vuiTicksPerPicture = ticks * ticksPerPoc

        if reader.bit()
        {
            try skipHrdParameters(reader, maxSubLayersMinus1)
        }
    }

    if reader.bit()
    {
        discard reader.bit()
        discard reader.bit()
        discard reader.bit()
        discard reader.ue()
        discard reader.ue()
        discard reader.ue()
        discard reader.ue()
        discard reader.ue()
    }

    if reader.overran
    {
        fail InvalidFormatError{"HEVC video usability information is truncated"}
    }
}

// Reads the H.264/HEVC Table E-1 sample aspect ratio from a VUI.
func readSampleAspectRatio(reader: *BitReader, sps: *Sps)
{
    let aspect = reader.read(8)
    switch aspect
    {
    case 1:
        sps.sampleAspectWidth  = 1
        sps.sampleAspectHeight = 1

    case 2:
        sps.sampleAspectWidth  = 12
        sps.sampleAspectHeight = 11

    case 3:
        sps.sampleAspectWidth  = 10
        sps.sampleAspectHeight = 11

    case 4:
        sps.sampleAspectWidth  = 16
        sps.sampleAspectHeight = 11

    case 5:
        sps.sampleAspectWidth  = 40
        sps.sampleAspectHeight = 33

    case 6:
        sps.sampleAspectWidth  = 24
        sps.sampleAspectHeight = 11

    case 7:
        sps.sampleAspectWidth  = 20
        sps.sampleAspectHeight = 11

    case 8:
        sps.sampleAspectWidth  = 32
        sps.sampleAspectHeight = 11

    case 9:
        sps.sampleAspectWidth  = 80
        sps.sampleAspectHeight = 33

    case 10:
        sps.sampleAspectWidth  = 18
        sps.sampleAspectHeight = 11

    case 11:
        sps.sampleAspectWidth  = 15
        sps.sampleAspectHeight = 11

    case 12:
        sps.sampleAspectWidth  = 64
        sps.sampleAspectHeight = 33

    case 13:
        sps.sampleAspectWidth  = 160
        sps.sampleAspectHeight = 99

    case 14:
        sps.sampleAspectWidth  = 4
        sps.sampleAspectHeight = 3

    case 15:
        sps.sampleAspectWidth  = 3
        sps.sampleAspectHeight = 2

    case 16:
        sps.sampleAspectWidth  = 2
        sps.sampleAspectHeight = 1

    case 255:
        let width  = reader.read(16)
        let height = reader.read(16)
        if width != 0 and height != 0
        {
            sps.sampleAspectWidth  = width
            sps.sampleAspectHeight = height
        }
    }
}

// Reads and discards one `hrd_parameters` structure, clause E.2.2.
func skipHrdParameters(reader: *BitReader, maxSubLayersMinus1: u32) fail
{
    var nalHrd, vclHrd, subPicParams = false
    nalHrd = reader.bit() != 0
    vclHrd = reader.bit() != 0
    if nalHrd or vclHrd
    {
        subPicParams = reader.bit() != 0
        if subPicParams
        {
            discard reader.read(8)
            discard reader.read(5)
            discard reader.bit()
            discard reader.read(5)
        }

        discard reader.read(4)
        discard reader.read(4)
        if subPicParams
        {
            discard reader.read(4)
        }

        discard reader.read(5)
        discard reader.read(5)
        discard reader.read(5)
    }

    for _ in maxSubLayersMinus1 + 1
    {
        let fixedRateGeneral = reader.bit() != 0
        var fixedRateWithin  = fixedRateGeneral
        if not fixedRateGeneral
        {
            fixedRateWithin = reader.bit() != 0
        }

        var lowDelay = false
        var cpbCount = 1_u32
        if fixedRateWithin
        {
            discard reader.ue()
        }
        else
        {
            lowDelay = reader.bit() != 0
        }

        if not lowDelay
        {
            cpbCount = reader.ue() + 1
        }

        if cpbCount > 32
        {
            fail InvalidFormatError{"HEVC hypothetical reference decoder declares too many buffers"}
        }

        for pass in 2_u32
        {
            if (pass == 0 and not nalHrd) or (pass == 1 and not vclHrd)
            {
                continue
            }

            for _ in cpbCount
            {
                discard reader.ue()
                discard reader.ue()
                if subPicParams
                {
                    discard reader.ue()
                    discard reader.ue()
                }

                discard reader.bit()
            }
        }
    }

    if reader.overran
    {
        fail InvalidFormatError{"HEVC hypothetical reference decoder parameters are truncated"}
    }
}
