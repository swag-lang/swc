#global #[Swag.StrictSafety]
//! Format: H.265/HEVC decoder component.
//! Supported: Progressive YCbCr and monochrome pictures up to sixteen bits, I/P/B slices, tiles, wavefronts, dependent slice segments, PCM and lossless units, both in-loop filters, and the range extension tools.
//! Not supported: separate colour planes, and the multilayer, 3D, and screen content extensions.
//! Role: This file owns coding tree and coding unit syntax, prediction units, and the residual quadtree.
//
#global namespace Hevc
#global internal

using Core, Core.Errors

// Table 8-2: the three directional modes a chroma block may take instead of the luma one, plus
// the diagonal it falls back to when the chosen one is already the luma mode.
const ChromaModeCandidates: [4] u8 = [IntraPlanar, 26, 10, IntraDc]
const IntraAngular34 = 34_u8

// Chroma directional mode remapping for the rectangular 4:2:2 sampling grid, Table 8-2.
private const ChromaMode422: [35] u8 = [0, 1, 2, 2, 2, 2, 3, 5, 7, 8, 10, 12, 13, 15, 17, 18, 19, 20,
                                        21, 22, 23, 23, 24, 24, 25, 25, 26, 27, 27, 28, 28, 29, 29, 30, 31]

impl Decoder
{
    // Decodes one coding tree unit, clause 7.3.8.2.
    mtd codingTreeUnit() fail
        where waits
    {
        let sps  = unwrap .activeSps
        let xCtb = cast(s32, ((.ctbAddrRs % sps.widthInCtbs) << sps.ctbLog2Size))
        let yCtb = cast(s32, ((.ctbAddrRs / sps.widthInCtbs) << sps.ctbLog2Size))

        if .header.saoLuma or .header.saoChroma
        {
            try .readSaoParameters(xCtb >> sps.ctbLog2Size, yCtb >> sps.ctbLog2Size)
        }

        try .codingQuadtree(xCtb, yCtb, sps.ctbLog2Size, 0)
    }

    // Walks the coding quadtree of one coding tree block, clause 7.3.8.4.
    mtd codingQuadtree(x0, y0: s32, log2CbSize, depth: u32) fail
        where waits
    {
        let sps  = unwrap .activeSps
        let pps  = unwrap .activePps
        let size = 1_s32 << log2CbSize

        var split = log2CbSize > sps.minCbLog2Size
        if x0 + size <= cast(s32, sps.width) and
           y0 + size <= cast(s32, sps.height) and
           log2CbSize > sps.minCbLog2Size
        {
            var context = 0_u32
            if .isAvailable(x0, y0, x0 - 1, y0) and cast(u32, .ctDepth[.blockIndex(x0 - 1, y0)]) > depth
            {
                context += 1
            }

            if .isAvailable(x0, y0, x0, y0 - 1) and cast(u32, .ctDepth[.blockIndex(x0, y0 - 1)]) > depth
            {
                context += 1
            }

            split = .cabac.decision(CtxSplitCuFlag + context) != 0
        }

        // A quantization group is the unit one delta may be sent for, clause 7.4.9.4.
        if pps.cuQpDeltaEnabled and log2CbSize >= sps.ctbLog2Size - pps.diffCuQpDeltaDepth
        {
            .isCuQpDeltaCoded = false
            .cuQpDeltaVal     = 0
            .beginQuantizationGroup(x0, y0)
        }

        if header.cuChromaQpOffsetEnabled and log2CbSize >= sps.ctbLog2Size - pps.diffCuChromaQpOffsetDepth
        {
            .isCuChromaQpOffsetCoded = false
        }

        if not split
        {
            try .codingUnit(x0, y0, log2CbSize, depth)
            return
        }

        let half = size >> 1
        try .codingQuadtree(x0, y0, log2CbSize - 1, depth + 1)
        if x0 + half < cast(s32, sps.width)
        {
            try .codingQuadtree(x0 + half, y0, log2CbSize - 1, depth + 1)
        }

        if y0 + half < cast(s32, sps.height)
        {
            try .codingQuadtree(x0, y0 + half, log2CbSize - 1, depth + 1)
        }

        if x0 + half < cast(s32, sps.width) and y0 + half < cast(s32, sps.height)
        {
            try .codingQuadtree(x0 + half, y0 + half, log2CbSize - 1, depth + 1)
        }
    }

    // Decodes one coding unit, clause 7.3.8.5.
    mtd codingUnit(x0, y0: s32, log2CbSize, depth: u32) fail
        where waits
    {
        let sps    = unwrap .activeSps
        let pps    = unwrap .activePps
        let header = ref .header
        let nCbS   = 1_s32 << log2CbSize

        var bypass = false
        if pps.transquantBypassEnabled
        {
            bypass = .cabac.decision(CtxCuTransquantBypassFlag) != 0
        }

        .isExactUnit = bypass

        var skip = false
        if header.sliceType != SliceTypeI
        {
            var context = 0_u32
            if .isAvailable(x0, y0, x0 - 1, y0) and .skipFlag[.blockIndex(x0 - 1, y0)] != 0
            {
                context += 1
            }

            if .isAvailable(x0, y0, x0, y0 - 1) and .skipFlag[.blockIndex(x0, y0 - 1)] != 0
            {
                context += 1
            }

            skip = .cabac.decision(CtxCuSkipFlag + context) != 0
        }

        if bypass
        {
            .markExactBlocks(x0, y0, nCbS)
        }

        .fillBlocks(.ctDepth, x0, y0, nCbS, cast(u8, depth))
        .fillBlocks(.skipFlag, x0, y0, nCbS, skip ? 1_u8 : 0_u8)

        // A coding block boundary is a transform block boundary and a prediction block boundary
        // whatever the unit turns out to hold, clauses 8.7.2.2 and 8.7.2.3. A unit that codes no
        // residual never reaches the transform tree, so the mark belongs here.
        .markEdges(x0, y0, nCbS, nCbS, EdgeTransformLeft | EdgePredictionLeft, EdgeTransformTop | EdgePredictionTop)

        if skip
        {
            .fillBlocks(.predMode, x0, y0, nCbS, ModeSkip)
            .fillBlocks(.intraModeY, x0, y0, nCbS, IntraDc)
            var mergeIdx = 0_u32
            if header.maxNumMergeCand > 1
            {
                mergeIdx = .readMergeIdx()
            }

            let motion = .deriveMergeMotion(x0, y0, nCbS, x0, y0, nCbS, nCbS, 0, Part2Nx2N, mergeIdx)
            .storeMotion(x0, y0, nCbS, nCbS, ref motion)
            .interPredict(x0, y0, nCbS, nCbS, ref motion)
            .finishCodingUnit(x0, y0, nCbS)
            return
        }

        var isIntra = header.sliceType == SliceTypeI
        if header.sliceType != SliceTypeI
        {
            isIntra = .cabac.decision(CtxPredModeFlag) != 0
        }

        var partMode = Part2Nx2N
        if not isIntra or log2CbSize == sps.minCbLog2Size
        {
            partMode = .readPartMode(isIntra, log2CbSize, sps)
        }

        .fillBlocks(.predMode, x0, y0, nCbS, isIntra ? ModeIntra : ModeInter)
        if isIntra and
           partMode == Part2Nx2N and
           sps.pcmEnabled and
           log2CbSize >= sps.pcmLog2MinSize and
           log2CbSize <= sps.pcmLog2MaxSize and
           .cabac.terminate()
        {
            try .rawCodingUnit(x0, y0, nCbS)
            return
        }

        if isIntra
        {
            if partMode == PartNxN and log2CbSize != sps.minCbLog2Size
            {
                fail InvalidFormatError{"HEVC intra coding unit splits a block that may not be split"}
            }

            try .intraCodingUnit(x0, y0, log2CbSize, partMode, bypass)
            return
        }

        try .interCodingUnit(x0, y0, log2CbSize, partMode, bypass)
    }

    private mtd markExactBlocks(x0, y0, size: s32)
    {
        let blocks = cast(u64, size) >> MinBlockLog2
        let origin = .edgeFlags[.blockIndex(x0, y0) until]
        for row in blocks
        {
            for column in blocks
            {
                origin[row * .gridWidth + column] |= BlockIsExact
            }
        }
    }

    // Copies the samples of a coding unit that stores them raw, clauses 7.3.8.7 and 8.4.4.1.
    private mtd rawCodingUnit(x0, y0, size: s32) fail
    {
        let sps   = unwrap .activeSps
        let frame = unwrap .current
        var reader: BitReader
        reader.init(.cabac.unreadBytes())
        for component in sps.chromaArrayType ? 3_u32 : 1_u32
        {
            let scaleX    = component ? sps.subWidthC : 1_u32
            let scaleY    = component ? sps.subHeightC : 1_u32
            let width     = cast(u32, size) / scaleX
            let height    = cast(u32, size) / scaleY
            let codedBits = component ? sps.pcmBitDepthChroma : sps.pcmBitDepthLuma
            if component and not frame.chromaWidth
            {
                // Opacity uses luma alone.
                for _ in width * height
                {
                    reader.skip(codedBits)
                }

                continue
            }

            let shift   = (component ? sps.bitDepthChroma : sps.bitDepthLuma) - codedBits
            let stride  = component ? frame.strideChroma : frame.strideLuma
            let left    = cast(u64, (x0 / cast(s32, scaleX)) + cast(s32, FramePadding))
            let top     = cast(u64, (y0 / cast(s32, scaleY)) + cast(s32, FramePadding))
            let plane   = component == 0 ? frame.luma.toSlice() : component == 1 ? frame.chromaB.toSlice() : frame.chromaR.toSlice()
            let samples = plane[top * stride + left until]
            for row in cast(u64, height)
            {
                for column in cast(u64, width)
                {
                    samples[row * stride + column] = cast(u16, reader.read(codedBits) << shift)
                }
            }
        }

        if reader.overran
        {
            fail InvalidFormatError{"HEVC raw block runs past the end of its slice segment"}
        }

        try .cabac.resume((reader.bitPos + 7) >> 3)
        if sps.pcmLoopFilterDisabled
        {
            .markExactBlocks(x0, y0, size)
        }

        .fillBlocks(.intraModeY, x0, y0, size, IntraDc)
        .finishCodingUnit(x0, y0, size)
    }

    // Decodes the prediction and residual of an intra coding unit.
    private mtd intraCodingUnit(x0, y0: s32, log2CbSize, partMode: u32, bypass: bool) fail
    {
        let sps  = unwrap .activeSps
        let nCbS = 1_s32 << log2CbSize

        // The four blocks of a split unit each state their own mode; a whole unit states one.
        let split  = partMode == PartNxN
        let blocks = split ? 2_u32 : 1_u32
        let pbSize = split ? nCbS >> 1 : nCbS

        var previousFlag: [4] bool
        var candidate:    [4] u32
        for j in blocks
        {
            for i in blocks
            {
                previousFlag[j * 2 + i] = .cabac.decision(CtxPrevIntraLumaPredFlag) != 0
            }
        }

        for j in blocks
        {
            for i in blocks
            {
                let slot = j * 2 + i
                if previousFlag[slot]
                {
                    // Truncated Rice with a maximum of two, whose bins after the first bypass.
                    var index = 0_u32
                    if .cabac.bypass() != 0
                    {
                        index = 1
                        if .cabac.bypass() != 0
                        {
                            index = 2
                        }
                    }

                    candidate[slot] = index
                }
                else
                {
                    candidate[slot] = 32 + .cabac.bypassBits(5)
                }
            }
        }

        var modes: [4] u8
        for j in blocks
        {
            for i in blocks
            {
                let slot = j * 2 + i
                let x    = x0 + cast(s32, i) * pbSize
                let y    = y0 + cast(s32, j) * pbSize
                modes[slot] = .deriveIntraLumaMode(x, y, candidate[slot])
                .fillBlocks(.intraModeY, x, y, pbSize, modes[slot])
            }
        }

        var chromaMode = IntraDc
        if sps.chromaArrayType
        {
            chromaMode = .readChromaMode(modes[0])
            if sps.chromaFormatIdc == 2
            {
                chromaMode = ChromaMode422[chromaMode]
            }
            else if split and sps.chromaFormatIdc == 3
            {
                // Each 4:4:4 prediction unit has its own chroma mode.
                for index in 3_u32
                {
                    .splitChromaModes[index] = .readChromaMode(modes[index + 1])
                }
            }
        }

        let maxDepth = sps.maxTrafoDepthIntra + (split ? 1_u32 : 0_u32)

        try .transformTree(x0, y0, x0, y0, log2CbSize, 0, 0, parentCbfCb: 0, parentCbfCr: 0, maxTrafoDepth: maxDepth, isIntra: true, intraSplit: split, bypass: bypass, partMode: partMode, chromaMode: chromaMode)
        .finishCodingUnit(x0, y0, nCbS)
    }

    #[Swag.Inline]
    private mtd readChromaMode(lumaMode: u8)->u8
    {
        if .cabac.decision(CtxIntraChromaPredMode) == 0
        {
            return lumaMode
        }

        let mode = ChromaModeCandidates[.cabac.bypassBits(2)]
        return mode == lumaMode ? IntraAngular34 : mode
    }

    // Derives one luma intra prediction mode from its neighbours, clause 8.4.2.
    private mtd deriveIntraLumaMode(x, y: s32, code: u32)->u8
    {
        let sps = unwrap .activeSps

        var candidateA = IntraDc
        if .isAvailable(x, y, x - 1, y) and .predMode[.blockIndex(x - 1, y)] == ModeIntra
        {
            candidateA = .intraModeY[.blockIndex(x - 1, y)]
        }

        var candidateB = IntraDc
        if .isAvailable(x, y, x, y - 1) and .predMode[.blockIndex(x, y - 1)] == ModeIntra
        {
            // A block above the coding tree block row would have to be kept for a whole picture
            // row, so the standard refuses it rather than storing it.
            if (y - 1) >= ((y >> sps.ctbLog2Size) << sps.ctbLog2Size)
            {
                candidateB = .intraModeY[.blockIndex(x, y - 1)]
            }
        }

        var most: [3] u8
        if candidateA == candidateB
        {
            if candidateA < 2
            {
                most[0] = IntraPlanar
                most[1] = IntraDc
                most[2] = IntraAngular26
            }
            else
            {
                most[0] = candidateA
                most[1] = cast(u8, (2 + ((cast(u32, candidateA) + 29) % 32)))
                most[2] = cast(u8, (2 + ((cast(u32, candidateA) - 2 + 1) % 32)))
            }
        }
        else
        {
            most[0] = candidateA
            most[1] = candidateB
            if candidateA != IntraPlanar and candidateB != IntraPlanar
            {
                most[2] = IntraPlanar
            }
            else if candidateA != IntraDc and candidateB != IntraDc
            {
                most[2] = IntraDc
            }
            else
            {
                most[2] = IntraAngular26
            }
        }

        if code < 32
        {
            return most[code]
        }

        // The remaining mode is stated as an index into the modes the three candidates leave.
        var sorted = most
        for outer in 3_u32
        {
            for inner in outer + 1 until 3_u32
            {
                if sorted[inner] < sorted[outer]
                {
                    let swap = sorted[outer]
                    sorted[outer] = sorted[inner]
                    sorted[inner] = swap
                }
            }
        }

        var mode = cast(u8, (code - 32))
        for index in 3_u32
        {
            if mode >= sorted[index]
            {
                mode += 1
            }
        }

        return mode
    }

    // Decodes the prediction and residual of an inter coding unit.
    private mtd interCodingUnit(x0, y0: s32, log2CbSize, partMode: u32, bypass: bool) fail
    {
        let sps     = unwrap .activeSps
        let nCbS    = 1_s32 << log2CbSize
        let half    = nCbS >> 1
        let quarter = nCbS >> 2

        .fillBlocks(.intraModeY, x0, y0, nCbS, IntraDc)

        var merge2Nx2N = false
        switch partMode
        {
        case Part2Nx2N:
            merge2Nx2N = try .predictionUnit(x0, y0, nCbS, x0, y0, nCbS, nCbS, 0, partMode)

        case Part2NxN:
            discard try .predictionUnit(x0, y0, nCbS, x0, y0, nCbS, half, 0, partMode)
            discard try .predictionUnit(x0, y0, nCbS, x0, y0 + half, nCbS, half, 1, partMode)

        case PartNx2N:
            discard try .predictionUnit(x0, y0, nCbS, x0, y0, half, nCbS, 0, partMode)
            discard try .predictionUnit(x0, y0, nCbS, x0 + half, y0, half, nCbS, 1, partMode)

        case Part2NxnU:
            discard try .predictionUnit(x0, y0, nCbS, x0, y0, nCbS, quarter, 0, partMode)
            discard try .predictionUnit(x0, y0, nCbS, x0, y0 + quarter, nCbS, nCbS - quarter, 1, partMode)

        case Part2NxnD:
            discard try .predictionUnit(x0, y0, nCbS, x0, y0, nCbS, nCbS - quarter, 0, partMode)
            discard try .predictionUnit(x0, y0, nCbS, x0, y0 + nCbS - quarter, nCbS, quarter, 1, partMode)

        case PartnLx2N:
            discard try .predictionUnit(x0, y0, nCbS, x0, y0, quarter, nCbS, 0, partMode)
            discard try .predictionUnit(x0, y0, nCbS, x0 + quarter, y0, nCbS - quarter, nCbS, 1, partMode)

        case PartnRx2N:
            discard try .predictionUnit(x0, y0, nCbS, x0, y0, nCbS - quarter, nCbS, 0, partMode)
            discard try .predictionUnit(x0, y0, nCbS, x0 + nCbS - quarter, y0, quarter, nCbS, 1, partMode)

        default:
            discard try .predictionUnit(x0, y0, nCbS, x0, y0, half, half, 0, partMode)
            discard try .predictionUnit(x0, y0, nCbS, x0 + half, y0, half, half, 1, partMode)
            discard try .predictionUnit(x0, y0, nCbS, x0, y0 + half, half, half, 2, partMode)
            discard try .predictionUnit(x0, y0, nCbS, x0 + half, y0 + half, half, half, 3, partMode)
        }

        // A whole unit taken from a merge candidate carries its residual flag implicitly.
        var hasResidual = true
        if not (partMode == Part2Nx2N and merge2Nx2N)
        {
            hasResidual = .cabac.decision(CtxRqtRootCbf) != 0
        }

        if hasResidual
        {
            // The depth an inter unit may reach is the one the sequence states, and nothing else:
            // the forced first split of clause 7.4.9.8 is an inferred flag, not an extra depth.
            // Granting it a depth here makes the tree read a `split_transform_flag` the encoder
            // never wrote, and every bin after it is then read against the wrong syntax.
            try .transformTree(x0, y0, x0, y0, log2CbSize, 0, 0, parentCbfCb: 0, parentCbfCr: 0, maxTrafoDepth: sps.maxTrafoDepthInter, isIntra: false, intraSplit: false, bypass: bypass, partMode: partMode, chromaMode: IntraDc)
        }

        .finishCodingUnit(x0, y0, nCbS)
    }

    // Decodes one prediction unit and predicts its samples, clause 7.3.8.6.
    //
    // Returns whether the unit took its motion from a merge candidate, which is what decides
    // whether the coding unit still states a residual flag.
    private mtd predictionUnit(xCb, yCb, nCbS, xPb, yPb, nPbW, nPbH: s32, partIdx, partMode: u32)->bool fail
    {
        let header = ref .header

        let merge = .cabac.decision(CtxMergeFlag) != 0
        if merge
        {
            var mergeIdx = 0_u32
            if header.maxNumMergeCand > 1
            {
                mergeIdx = .readMergeIdx()
            }

            let motion = .deriveMergeMotion(xCb, yCb, nCbS, xPb, yPb, nPbW, nPbH, partIdx, partMode, mergeIdx)
            .storeMotion(xPb, yPb, nPbW, nPbH, ref motion)
            .markEdges(xPb, yPb, nPbW, nPbH, EdgePredictionLeft, EdgePredictionTop)
            .interPredict(xPb, yPb, nPbW, nPbH, ref motion)
            return true
        }

        var motion: PuMotion

        // Which lists the block predicts from, Table 9-47.
        var predFlags = 1_u8
        if header.sliceType == SliceTypeB
        {
            if nPbW + nPbH != 12
            {
                let depth = cast(u32, .ctDepth[.blockIndex(xPb, yPb)])
                if .cabac.decision(CtxInterPredIdc + depth) != 0
                {
                    predFlags = 3
                }
                else
                {
                    predFlags = .cabac.decision(CtxInterPredIdc + 4) != 0 ? 2_u8 : 1_u8
                }
            }
            else
            {
                predFlags = .cabac.decision(CtxInterPredIdc + 4) != 0 ? 2_u8 : 1_u8
            }
        }

        motion.predFlags = predFlags
        for list in ListCount
        {
            if (cast(u32, predFlags) & (1_u32 << list)) == 0
            {
                motion.refIdx[list] = -1
                continue
            }

            var refIdx = 0_u32
            if header.numRefIdx[list] > 1
            {
                refIdx = .readRefIdx(header.numRefIdx[list])
            }

            if refIdx >= header.numRefIdx[list]
            {
                fail InvalidFormatError{"HEVC prediction unit selects a reference past the end of its list"}
            }

            motion.refIdx[list] = cast(s8, refIdx)

            var difference: [2] s32
            if list == 1 and header.mvdL1Zero and predFlags == 3
            {
                difference[0] = 0
                difference[1] = 0
            }
            else
            {
                difference = .readMotionDifference()
            }

            let mvpFlag   = .cabac.decision(CtxMvpFlag)
            let predictor = .derivePredictor(xCb, yCb, nCbS, xPb, yPb, nPbW, nPbH, partIdx, list, cast(s32, refIdx), mvpFlag)

            // The sum wraps in sixteen bits, clause 8-133.
            for component in 2_u32
            {
                let sum = (cast(s32, predictor[component]) + difference[component] + 65536) & 0xFFFF
                motion.mv[list, component] = cast(s16, (sum >= 32768 ? sum - 65536 : sum))
            }
        }

        .storeMotion(xPb, yPb, nPbW, nPbH, ref motion)
        .markEdges(xPb, yPb, nPbW, nPbH, EdgePredictionLeft, EdgePredictionTop)
        .interPredict(xPb, yPb, nPbW, nPbH, ref motion)
        return false
    }

    // Reads one merge index, clause 9.3.3.2 with a truncated Rice binarization.
    private mtd readMergeIdx()->u32
    {
        if .cabac.decision(CtxMergeIdx) == 0
        {
            return 0
        }

        var index = 1_u32
        while index + 1 < .header.maxNumMergeCand and .cabac.bypass() != 0
        {
            index += 1
        }

        return index
    }

    // Reads one reference index, whose first two bins carry a context.
    private mtd readRefIdx(count: u32)->u32
    {
        if .cabac.decision(CtxRefIdx) == 0
        {
            return 0
        }

        if count == 2
        {
            return 1
        }

        if .cabac.decision(CtxRefIdx + 1) == 0
        {
            return 1
        }

        var index = 2_u32
        while index + 1 < count and .cabac.bypass() != 0
        {
            index += 1
        }

        return index
    }

    // Reads one motion vector difference, clause 7.3.8.9.
    private mtd readMotionDifference()->[2] s32
    {
        var greater0, greater1: [2] bool
        for component in 2_u32
        {
            greater0[component] = .cabac.decision(CtxAbsMvdGreater0Flag) != 0
        }

        for component in 2_u32
        {
            if greater0[component]
            {
                greater1[component] = .cabac.decision(CtxAbsMvdGreater1Flag) != 0
            }
        }

        var result: #returntype
        for component in 2_u32
        {
            if not greater0[component]
            {
                continue
            }

            var magnitude = 1_u32
            if greater1[component]
            {
                magnitude = 2 + .readExpGolomb(1)
            }

            let negative = .cabac.bypass() != 0
            result[component] = negative ? -cast(s32, magnitude) : cast(s32, magnitude)
        }

        return result
    }

    // Reads one bypass-coded Exp-Golomb value of order `order`, clause 9.3.3.3.
    private mtd readExpGolomb(order: u32)->u32
    {
        var length = 0_u32
        while length < 24 and .cabac.bypass() != 0
        {
            length += 1
        }

        let escape = ((1_u32 << length) - 1) << order
        return escape + .cabac.bypassBits(order + length)
    }

    // Reads one partition mode, clause 9.3.3.7.
    private mtd readPartMode(isIntra: bool, log2CbSize: u32, sps: *const Sps)->u32
    {
        if .cabac.decision(CtxPartMode) != 0
        {
            return Part2Nx2N
        }

        if isIntra
        {
            return PartNxN
        }

        let smallest   = log2CbSize == sps.minCbLog2Size
        let horizontal = .cabac.decision(CtxPartMode + 1) != 0

        if not smallest
        {
            if not sps.ampEnabled
            {
                return horizontal ? Part2NxN : PartNx2N
            }

            if .cabac.decision(CtxPartMode + 3) != 0
            {
                return horizontal ? Part2NxN : PartNx2N
            }

            let second = .cabac.bypass() != 0
            if horizontal
            {
                return second ? Part2NxnD : Part2NxnU
            }

            return second ? PartnRx2N : PartnLx2N
        }

        if horizontal
        {
            return Part2NxN
        }

        if log2CbSize == 3
        {
            return PartNx2N
        }

        return .cabac.decision(CtxPartMode + 2) != 0 ? PartNx2N : PartNxN
    }

    // Records the quantization parameter of a finished coding unit over the blocks it covers.
    private mtd finishCodingUnit(x0, y0, nCbS: s32)
    {
        .fillBlocks(.qpY, x0, y0, nCbS, cast #bit(u8, cast(s8, .currentQp)))
        .qpYPrev = .currentQp
    }

    // Walks the residual quadtree of one coding unit, clause 7.3.8.8.
    mtd transformTree(x0, y0, xBase, yBase: s32, log2TrafoSize, trafoDepth, blkIdx: u32, parentCbfCb, parentCbfCr: u32, maxTrafoDepth: u32, isIntra, intraSplit, bypass: bool, partMode: u32, chromaMode: u8) fail
    {
        let sps = unwrap .activeSps

        var split = false
        if log2TrafoSize <= sps.maxTbLog2Size and
           log2TrafoSize > sps.minTbLog2Size and
           trafoDepth < maxTrafoDepth and
           not (intraSplit and not trafoDepth)
        {
            split = .cabac.decision(CtxSplitTransformFlag + 5 - log2TrafoSize) != 0
        }
        else
        {
            // Clause 7.4.9.8: a block larger than the largest transform, or the first depth of a
            // split intra unit, splits without saying so.
            let interSplit = not isIntra and sps.maxTrafoDepthInter == 0 and partMode != Part2Nx2N and not trafoDepth
            split = log2TrafoSize > sps.maxTbLog2Size or (intraSplit and not trafoDepth) or interSplit
        }

        // A 4:2:2 transform unit has one square chroma block per vertical half. At the
        // smallest parent size its four 4x4 luma children share this same pair of flags.
        var cbfCb = parentCbfCb
        var cbfCr = parentCbfCr
        if sps.chromaArrayType and (log2TrafoSize > 2 or sps.chromaFormatIdc == 3)
        {
            let chromaPair = sps.chromaFormatIdc == 2 and (not split or log2TrafoSize == 3)
            cbfCb = 0
            cbfCr = 0
            if not trafoDepth or parentCbfCb
            {
                cbfCb = .readChromaCbf(trafoDepth, chromaPair)
            }

            if not trafoDepth or parentCbfCr
            {
                cbfCr = .readChromaCbf(trafoDepth, chromaPair)
            }
        }

        if split
        {
            let half     = 1_s32 << (log2TrafoSize - 1)
            let ownModes = intraSplit and not trafoDepth and sps.chromaFormatIdc == 3
            try .transformTree(x0, y0, x0, y0, log2TrafoSize - 1, trafoDepth + 1, 0, cbfCb, cbfCr, maxTrafoDepth, isIntra, intraSplit, bypass, partMode, chromaMode)
            try .transformTree(x0 + half, y0, x0, y0, log2TrafoSize - 1, trafoDepth + 1, 1, cbfCb, cbfCr, maxTrafoDepth, isIntra, intraSplit, bypass, partMode, ownModes ? .splitChromaModes[0] : chromaMode)
            try .transformTree(x0, y0 + half, x0, y0, log2TrafoSize - 1, trafoDepth + 1, 2, cbfCb, cbfCr, maxTrafoDepth, isIntra, intraSplit, bypass, partMode, ownModes ? .splitChromaModes[1] : chromaMode)
            try .transformTree(x0 + half, y0 + half, x0, y0, log2TrafoSize - 1, trafoDepth + 1, 3, cbfCb, cbfCr, maxTrafoDepth, isIntra, intraSplit, bypass, partMode, ownModes ? .splitChromaModes[2] : chromaMode)
            return
        }

        var cbfLuma = true
        if isIntra or trafoDepth != 0 or cbfCb or cbfCr
        {
            cbfLuma = .cabac.decision(CtxCbfLuma + (trafoDepth == 0 ? 1_u32 : 0_u32)) != 0
        }

        try .transformUnit(x0, y0, xBase, yBase, log2TrafoSize, blkIdx, cbfLuma, cbfCb, cbfCr, isIntra, bypass, chromaMode)
    }

    #[Swag.Inline]
    private mtd readChromaCbf(depth: u32, pair: bool)->u32
    {
        let context = CtxCbfChroma + depth
        let first   = .cabac.decision(context)
        return pair ? first | (.cabac.decision(context) << 1) : first
    }

    // Decodes one transform unit and reconstructs its samples, clause 7.3.8.10.
    mtd transformUnit(x0, y0, xBase, yBase: s32, log2TrafoSize, blkIdx: u32, cbfLuma: bool, cbfCb, cbfCr: u32, isIntra, bypass: bool, chromaMode: u8) fail
    {
        let sps  = unwrap .activeSps
        let pps  = unwrap .activePps
        let size = 1_s32 << log2TrafoSize

        // Subsampled 4x4 luma siblings share their parent's chroma. In 4:4:4
        // every transform unit owns its chroma, including the 4x4 leaves.
        let shiftX         = sps.subWidthC == 1 ? 0_u32 : 1_u32
        let shiftY         = sps.subHeightC == 1 ? 0_u32 : 1_u32
        let sharedChroma   = log2TrafoSize == 2 and shiftX != 0
        let log2ChromaSize = sharedChroma ? 2_u32 : log2TrafoSize - shiftX
        let xChroma        = sharedChroma ? xBase : x0
        let chromaTop      = sharedChroma ? yBase : y0
        let hasChroma      = sps.chromaArrayType != 0 and (not sharedChroma or blkIdx == 3)

        if cbfLuma or cbfCb or cbfCr
        {
            if pps.cuQpDeltaEnabled and not .isCuQpDeltaCoded
            {
                .readQuantizationDelta()
            }

            if .header.cuChromaQpOffsetEnabled and
               (cbfCb or cbfCr) and
               not bypass and
               not .isCuChromaQpOffsetCoded
            {
                .readChromaQpOffset()
            }
        }

        .cbfLumaAt(x0, y0, size, cbfLuma)
        .markEdges(x0, y0, size, size, EdgeTransformLeft, EdgeTransformTop)

        // Luma.
        var block: TransformBlock
        block.x         = x0
        block.y         = y0
        block.size      = cast(u32, size)
        block.log2Size  = log2TrafoSize
        block.component = 0
        block.isIntra   = isIntra
        block.bypass    = bypass
        block.qp        = .currentQp + sps.qpBdOffsetY

        let lumaMode = cast(u32, .intraModeY[.blockIndex(x0, y0)])
        if isIntra
        {
            .intraPredict(x0, y0, x0, y0, log2TrafoSize, 0, lumaMode)
        }

        if cbfLuma
        {
            let read = try .readResidual(log2TrafoSize, 0, lumaMode, isIntra, bypass)
            block.transformSkip = read.transformSkip
            block.rdpcmMode     = read.rdpcmMode
            block.lastX         = read.lastX
            block.lastY         = read.lastY
            .reconstructResidual(ref block)
        }

        // Cross-component prediction carries part of the luma residual over to chroma. An intra
        // block allows it only when chroma takes the luma mode, clause 7.3.8.12.
        let isCrossPredicted = pps.crossComponentPrediction and
                               cbfLuma and
                               (not isIntra or cast(u32, chromaMode) == lumaMode)
        if isCrossPredicted
        {
            Slice.copy(.lumaResidual[until cast(u64, block.size) * block.size], .residual[until cast(u64, block.size) * block.size])
        }

        if isIntra
        {
            .addResidual(ref block, cbfLuma)
        }
        else if cbfLuma
        {
            .addResidualInPlace(ref block)
        }

        if not hasChroma
        {
            return
        }

        // Chroma, in its own sample grid.
        let chromaSize = 1_s32 << log2ChromaSize
        let chroma422  = sps.chromaFormatIdc == 2
        let subBlocks  = chroma422 ? 2_u32 : 1_u32
        if not .current!.chromaWidth
        {
            // Opacity uses luma alone. Chroma coefficients still advance the CABAC stream.
            for component in 1 to 2_u32
            {
                let flags = component == 1 ? cbfCb : cbfCr
                if isCrossPredicted
                {
                    discard .readResidualScale(component - 1)
                }

                for index in subBlocks where (flags & (1_u32 << index)) != 0
                {
                    discard try .readResidual(log2ChromaSize, component, cast(u32, chromaMode), isIntra, bypass)
                }
            }

            return
        }

        for component in 1 to 2_u32
        {
            let flags = component == 1 ? cbfCb : cbfCr
            let scale = isCrossPredicted ? .readResidualScale(component - 1) : 0_s32
            for index in subBlocks
            {
                var coded   = (flags & (1_u32 << index)) != 0
                let yChroma = chromaTop + cast(s32, index) * chromaSize
                var chroma: TransformBlock
                chroma.x         = xChroma
                chroma.y         = yChroma
                chroma.size      = cast(u32, chromaSize)
                chroma.log2Size  = log2ChromaSize
                chroma.component = component
                chroma.isIntra   = isIntra
                chroma.bypass    = bypass
                chroma.qp        = .chromaQp(component) + sps.qpBdOffsetC

                if isIntra
                {
                    .intraPredict(xChroma >> shiftX, yChroma >> shiftY, xChroma, yChroma, log2ChromaSize, component, cast(u32, chromaMode))
                }

                if coded
                {
                    let read = try .readResidual(log2ChromaSize, component, cast(u32, chromaMode), isIntra, bypass)
                    chroma.transformSkip = read.transformSkip
                    chroma.rdpcmMode     = read.rdpcmMode
                    chroma.lastX         = read.lastX
                    chroma.lastY         = read.lastY
                    .reconstructResidual(ref chroma)
                }

                if scale
                {
                    .addLumaResidual(chroma.size * chroma.size, scale, replaces: not coded)
                    coded = true
                }

                if isIntra
                {
                    .addResidual(ref chroma, coded)
                }
                else if coded
                {
                    .addResidualInPlace(ref chroma)
                }
            }
        }
    }

    #[Swag.Inline]
    private mtd readResidual(log2TrafoSize, component, predModeIntra: u32, isIntra, bypass: bool)->ResidualResult fail
    {
        if .activeSps!.wideResiduals
        {
            return try .residualCoding!{true}(log2TrafoSize, component, predModeIntra, isIntra, bypass)
        }

        return try .residualCoding!{false}(log2TrafoSize, component, predModeIntra, isIntra, bypass)
    }

    // Reads how much of the luma residual one chroma component takes, in eighths, clause 7.3.8.12.
    private mtd readResidualScale(chroma: u32)->s32
    {
        var magnitude = 0_u32
        while magnitude < 4 and .cabac.decision(CtxLog2ResScaleAbs + 4 * chroma + magnitude) != 0
        {
            magnitude += 1
        }

        if not magnitude
        {
            return 0
        }

        let scale = 1_s32 << (magnitude - 1)
        return .cabac.decision(CtxResScaleSignFlag + chroma) ? -scale : scale
    }

    // Adds the scaled luma residual to a chroma one, equation 7-85.
    private mtd addLumaResidual(count: u32, scale: s32, replaces: bool)
    {
        // The shift up by one depth and down by the other loses no bit when it only goes one way.
        let sps  = unwrap .activeSps
        let up   = Math.max(sps.bitDepthChroma, sps.bitDepthLuma) - sps.bitDepthLuma
        let down = Math.max(sps.bitDepthChroma, sps.bitDepthLuma) - sps.bitDepthChroma
        for index in count
        {
            let luma      = (.lumaResidual[index] << up) >> down
            let predicted = (scale * luma) >> 3
            .residual[index] = replaces ? predicted : .residual[index] + predicted
        }
    }

    // Selects the chroma quantization offsets of a coding unit, clause 7.3.8.14.
    private mtd readChromaQpOffset()
    {
        let pps = unwrap .activePps
        .isCuChromaQpOffsetCoded = true
        .cuChromaQpOffset        = [0, 0]
        if not .cabac.decision(CtxCuChromaQpOffsetFlag)
        {
            return
        }

        var index = 0_u32
        while index + 1 < pps.chromaQpOffsetListLen and .cabac.decision(CtxCuChromaQpOffsetIdx) != 0
        {
            index += 1
        }

        .cuChromaQpOffset = [pps.cbQpOffsetList[index], pps.crQpOffsetList[index]]
    }

    // Reads one quantization parameter delta, clause 7.3.8.12.
    private mtd readQuantizationDelta()
    {
        .isCuQpDeltaCoded = true

        var prefix = 0_u32
        while prefix < 5 and .cabac.decision(CtxCuQpDeltaAbs + (prefix ? 1_u32 : 0_u32)) != 0
        {
            prefix += 1
        }

        var magnitude = prefix
        if prefix > 4
        {
            magnitude = 5 + .readExpGolomb(0)
        }

        if magnitude != 0 and .cabac.bypass() != 0
        {
            .cuQpDeltaVal = -cast(s32, magnitude)
        }
        else
        {
            .cuQpDeltaVal = cast(s32, magnitude)
        }

        .refreshQp()
    }

    // Records whether one transform block held luma coefficients, which the loop filter reads.
    private mtd cbfLumaAt(x0, y0, size: s32, coded: bool)
    {
        .fillBlocks(.cbfLuma, x0, y0, size, coded ? 1_u8 : 0_u8)
    }

    // Writes one value over every four-sample block a square region covers.
    //
    // A region is a power of two blocks wide, so a row is one store of that width up to eight
    // blocks and whole words past it.
    private mtd fillBlocks!{T}(grid: [..] T, x0, y0, size: s32, value: u8)
    {
        let blocks  = cast(u32, size) >> MinBlockLog2
        let stride  = cast(u64, .gridWidth)
        let pattern = cast(u64, value) * 0x0101010101010101
        var at      = .blockIndex(x0, y0)
        switch blocks
        {
        case 1:
            grid[at] = cast #bit(T, value)

        case 2:
            for _ in 2
            {
                Slice.storeAt(grid, at, cast #wrap(u16, pattern))
                at += stride
            }

        case 4:
            for _ in 4
            {
                Slice.storeAt(grid, at, cast #wrap(u32, pattern))
                at += stride
            }

        default:
            for _ in blocks
            {
                for word in cast(u64, blocks >> 3)
                {
                    Slice.storeAt(grid, at + word * 8, pattern)
                }

                at += stride
            }
        }
    }
}
