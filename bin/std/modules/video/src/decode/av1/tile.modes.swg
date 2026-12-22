//! Format: AV1 block modes.
//! Role: Reads the choices of each block that precede its residual.
//
#global namespace Av1
#global internal

using Core, Core.Errors, Core.Math

private const FirstCompoundMode = NearestNearestMotion

const CodedIntraModes: [13] IntraMode = [
    .Dc, .Vertical, .Horizontal, .D45, .D135, .D113, .D157, .D203, .D67, .Smooth, .SmoothVertical, .SmoothHorizontal, .Paeth]

// The sizes whose compound and inter-intra predictions can blend along a wedge.
const WedgeSizes: [22] bool = [
    false, false, false, true, true, true, true, true, true, true, false, false, false, false, false, false,
    false, false, true, true, false, false]

#[Swag.Inline]
private func isDirectional(mode: u8)->bool => mode >= 1 and mode <= 8

#[Swag.Inline]
private func isSmooth(mode: u8)->bool => mode >= 9 and mode <= 11

// Undoes the folding that gives small values to segments close to the predicted one.
private func unfoldSegment(value, predicted, count: u32)->u32
{
    if not predicted
    {
        return value
    }

    if predicted + 1 >= count
    {
        return count - value - 1
    }

    let reach = 2 * min(predicted, count - predicted - 1)
    if value <= reach
    {
        return value & 1 ? predicted + ((value + 1) >> 1) : predicted - (value >> 1)
    }

    return 2 * predicted < count ? value : count - value - 1
}

impl Tile
{
    #[Swag.Inline]
    private mtd const segmentFeature(feature: SegmentFeature)->bool => .state.header.segmentFeature(.block.info.segment, feature)

    private mtd readIntraFrameModes() fail
    {
        const ModeContexts: [13] u8 = [0, 1, 2, 3, 4, 4, 4, 4, 3, 0, 1, 2, 0]
        let header = ref .state.header
        let block  = ref .block
        let info   = block.info
        let modes  = ref .symbols.modes
        if header.segmentation.enabled and header.segmentation.precedesSkip
        {
            try .readSegment()
        }

        .readSkip()
        if header.segmentation.enabled and not header.segmentation.precedesSkip
        {
            try .readSegment()
        }

        .storeSegment()
        block.lossless = header.lossless[info.segment]
        .readDirectionalIndex()
        .readDeltas()
        if header.intraCopy and .reader.flag(ref modes.intraCopy[0])
        {
            info.isInter       = true
            info.interpolation = [cast(u8, Interpolation.Bilinear), cast(u8, Interpolation.Bilinear)]
            block.intraCopy    = true
            try .readCopyVector()
            return
        }

        let above = block.above
        let left  = block.left
        let first = ModeContexts[above and not above.isInter ? above.mode : 0]
        let other = ModeContexts[left and not left.isInter ? left.mode : 0]
        info.mode = cast(u8, .reader.read(ref modes.intraFrameMode[first, other, 0], 13))
        .readIntraDetails()
    }

    private mtd readInterFrameModes() fail
    {
        let header = ref .state.header
        let block  = ref .block
        let info   = block.info
        let modes  = ref .symbols.modes
        let above  = block.above
        let left   = block.left
        try .readInterSegment(true)
        .readSkipMode()
        if info.skipMode
        {
            info.skip = true
        }
        else
        {
            .readSkip()
        }

        if not header.segmentation.precedesSkip
        {
            try .readInterSegment(false)
        }

        .storeSegment()
        block.lossless = header.lossless[info.segment]
        .readDirectionalIndex()
        .readDeltas()
        if info.skipMode
        {
            info.isInter = true
        }
        else if .segmentFeature(.Reference)
        {
            info.isInter = header.segmentValue(info.segment, .Reference) != IntraReference
        }
        else if .segmentFeature(.GlobalMotion)
        {
            info.isInter = true
        }
        else
        {
            let aboveIntra = not above or not above.usesReferences()
            let leftIntra  = not left or not left.usesReferences()
            var context: u32
            if above and left
            {
                context = aboveIntra and leftIntra ? 3 : cast(u32, aboveIntra or leftIntra)
            }
            else if above or left
            {
                context = 2 * cast(u32, above ? aboveIntra : leftIntra)
            }

            info.isInter = .reader.flag(ref modes.isInter[context, 0])
        }

        if info.isInter
        {
            try .readInterModes()
        }
        else
        {
            info.mode = cast(u8, .reader.read(ref modes.lumaMode[SizeGroups[info.size], 0], 13))
            .readIntraDetails()
        }
    }

    // Reads what follows the luma mode of an intra block.
    private mtd readIntraDetails()
    {
        let state = .state
        let block = ref .block
        let info  = block.info
        let modes = ref .symbols.modes
        let size  = info.size
        if size >= Block8x8 and isDirectional(info.mode)
        {
            block.angleDelta = cast(s8, cast(s32, .reader.read(ref modes.angleDelta[info.mode - 1, 0], 7)) - 3)
        }

        if block.hasChroma
        {
            let fits = block.lossless ? planeBlockSize(size, state.sequence.shiftX, state.sequence.shiftY) == Block4x4 :
                       max(block.columns, block.rows) <= 8
            block.chromaMode = cast(u8,
                                    fits ? .reader.read(ref modes.chromaModeWithLuma[info.mode, 0], 14) :
                                    .reader.read(ref modes.chromaMode[info.mode, 0], 13))
            info.chromaSmooth = isSmooth(block.chromaMode)
            if block.chromaMode == ChromaFromLuma
            {
                .readAlphas()
            }
            else if size >= Block8x8 and isDirectional(block.chromaMode)
            {
                block.chromaAngleDelta = cast(s8, cast(s32, .reader.read(ref modes.angleDelta[block.chromaMode - 1, 0], 7)) - 3)
            }
        }

        if state.header.screenContentTools and
           size >= Block8x8 and
           max(block.columns, block.rows) <= 16
        {
            .readPalettes()
        }

        if state.sequence.filterIntra and
           not info.mode and
           not info.paletteSizes[0] and
           max(block.columns, block.rows) <= 8
        {
            block.recursive = .reader.flag(ref modes.filterIntra[size, 0])
            if block.recursive
            {
                block.recursiveMode = cast(u8, .reader.read(ref modes.filterIntraMode[0], 5))
            }
        }
    }

    private mtd readAlphas()
    {
        let modes = ref .symbols.modes
        let signs = .reader.read(ref modes.lumaScaleSigns[0], 8) + 1
        let kinds: [2] u32 = [signs / 3, signs % 3]     // Zero, negative or positive.
        for plane in 2_u32 where kinds[plane]
        {
            let context   = (kinds[plane] - 1) * 3 + kinds[1 - plane]
            let magnitude = cast(s32, .reader.read(ref modes.lumaScale[context, 0], 16)) + 1
            .block.alphas[plane] = kinds[plane] == 1 ? -magnitude : magnitude
        }
    }

    private mtd readSkip()
    {
        let block = ref .block
        if .state.header.segmentation.precedesSkip and .segmentFeature(.Skip)
        {
            block.info.skip = true
            return
        }

        let above   = block.above
        let left    = block.left
        let context = cast(u32, above and above.skip) + cast(u32, left and left.skip)
        block.info.skip = .reader.flag(ref .symbols.modes.skip[context, 0])
    }

    private mtd readSkipMode()
    {
        let block    = ref .block
        let excluded = not .state.header.skipMode or
                       block.columns < 2 or
                       block.rows < 2 or
                       .segmentFeature(.Skip) or
                       .segmentFeature(.Reference) or
                       .segmentFeature(.GlobalMotion)
        if excluded
        {
            return
        }

        let above   = block.above
        let left    = block.left
        let context = cast(u32, above and above.skipMode) + cast(u32, left and left.skipMode)
        block.info.skipMode = .reader.flag(ref .symbols.modes.skipMode[context, 0])
    }

    // Reads a segment, or takes the predicted one for a block without residual.
    private mtd readSegment() fail
    {
        let block  = ref .block
        let above  = block.above
        let left   = block.left
        var corner = NoBlock
        if above and left
        {
            corner = .state.grid.at(block.column - 1, block.row - 1).segment
        }

        var predicted: u32
        if above and left
        {
            predicted = corner == above.segment ? above.segment : left.segment
        }
        else if above
        {
            predicted = above.segment
        }
        else if left
        {
            predicted = left.segment
        }

        if block.info.skip
        {
            block.info.segment = cast(u8, predicted)
            return
        }

        var context: u32
        if above and left
        {
            let matches = cast(u32, corner == above.segment) + cast(u32, corner == left.segment) + cast(u32, above.segment == left.segment)
            context = matches == 3 ? 2 : min(matches, 1_u32)
        }

        let count   = .state.header.segmentation.lastActive + 1
        let segment = unfoldSegment(.reader.read(ref .symbols.modes.segment[context, 0], 8), predicted, count)
        if segment >= count
        {
            fail InvalidFormatError{"AV1 block has a segment out of range"}
        }

        block.info.segment = cast(u8, segment)
    }

    // Returns the smallest segment the block covers in the map of the primary reference.
    private mtd inheritedSegment()->u8
    {
        let state    = .state
        let block    = ref .block
        let previous = state.primarySegments
        if not previous
        {
            return 0
        }

        var result = 7_u8
        for row in block.knownRows
        {
            let line = previous + cast(u64, block.row + row) * state.grid.columns + block.column
            for column in block.knownColumns
            {
                result = min(result, line[column])
            }
        }

        return result
    }

    private mtd readInterSegment(beforeSkip: bool) fail
    {
        let segmentation = ref .state.header.segmentation
        let block        = ref .block
        let info         = block.info
        if not segmentation.enabled
        {
            return
        }

        if not segmentation.updateMap
        {
            info.segment = .inheritedSegment()
            return
        }

        if beforeSkip and not segmentation.precedesSkip
        {
            return
        }

        var predicted: bool
        let follows = beforeSkip or not info.skip
        if segmentation.temporalUpdate and follows
        {
            let context = cast(u32, .abovePredicted[block.column]) + .leftPredicted[block.row & 31]
            predicted = .reader.flag(ref .symbols.modes.segmentPredicted[context, 0])
        }

        if predicted
        {
            info.segment = .inheritedSegment()
        }
        else
        {
            try .readSegment()
        }

        Memory.set(.abovePredicted.storage() + block.column, cast(u8, predicted), block.columns)
        Memory.set(cast([*] u8, ref .leftPredicted[block.row & 31]), cast(u8, predicted), block.rows)
    }

    private mtd storeSegment()
    {
        let state = .state
        if not state.header.segmentation.enabled
        {
            return
        }

        let block   = ref .block
        let picture = unwrap state.picture
        for row in block.knownRows
        {
            Memory.set(picture.segments.storage() + cast(u64, block.row + row) * state.grid.columns + block.column, block.info.segment, block.knownColumns)
        }
    }

    private mtd readDirectionalIndex()
    {
        let state  = .state
        let header = ref state.header
        let block  = ref .block
        if block.info.skip or not header.directional.enabled
        {
            return
        }

        let columns = (header.columns + 15) >> 4
        let rows    = (header.rows + 15) >> 4
        let first   = block.column >> 4
        let top     = block.row >> 4
        if state.directionalIndices[cast(u64, top) * columns + first] >= 0
        {
            return
        }

        let index = cast(s8, .reader.literal(header.directional.indexBits))
        for row in top until min(top + ((block.rows + 15) >> 4), rows)
        {
            for column in first until min(first + ((block.columns + 15) >> 4), columns)
            {
                state.directionalIndices[cast(u64, row) * columns + column] = index
            }
        }
    }

    // Reads the change of the quantizer and of the filter levels at the start of a superblock.
    private mtd readDeltas()
    {
        let state  = .state
        let header = ref state.header
        let block  = ref .block
        let modes  = ref .symbols.modes
        let size   = state.sequence.largeSuperblocks ? Block128x128 : Block64x64
        let reads  = .readsDeltas and not (block.size == size and block.info.skip)
        .readsDeltas = false
        if not reads
        {
            return
        }

        let change = .readDelta(ref modes.deltaQuantizer[0])
        if change
        {
            .quantizer = cast(u32, clamp(cast(s32, .quantizer) + change * (1_s32 << header.quantizerDeltaShift), 1, 255))
            .updateFactors()
        }

        if header.filterDeltas
        {
            let count = header.filterDeltasPerEdge ? (state.sequence.monochrome ? 2_u32 : 4_u32) : 1_u32
            for index in count
            {
                let step = .readDelta(header.filterDeltasPerEdge ? ref modes.deltaFilters[index, 0] : ref modes.deltaFilter[0])
                .filterDeltas[index] = cast(s8, clamp(.filterDeltas[index] + step * (1_s32 << header.filterDeltaShift), -63, 63))
            }
        }
    }

    private mtd readDelta(table: [*] u16)->s32
    {
        var magnitude = .reader.read(table, 4)
        if magnitude == 3
        {
            let width = .reader.literal(3) + 1
            magnitude = .reader.literal(width) + (1_u32 << width) + 1
        }

        return magnitude and .reader.half() ? -cast(s32, magnitude) : cast(s32, magnitude)
    }

    mtd updateFactors()
    {
        let header       = ref .state.header
        let quantization = ref header.quantization
        let depth        = .state.sequence.bitDepth
        for segment in 8_u32
        {
            let index = cast(s32, header.quantizerIndex(segment, .quantizer))
            .factors[segment, 0, 0] = dcFactor(index + quantization.lumaDc, depth)
            .factors[segment, 0, 1] = acFactor(index, depth)
            for plane in 2_u32
            {
                .factors[segment, plane + 1, 0] = dcFactor(index + quantization.chromaDc[plane], depth)
                .factors[segment, plane + 1, 1] = acFactor(index + quantization.chromaAc[plane], depth)
            }
        }
    }

    // Reads the vector of a block that copies from the current frame.
    private mtd readCopyVector() fail
    {
        let block  = ref .block
        let search = ref .search
        search.find(block.column, block.row, block.columns, block.rows, [IntraReference, NoReference])
        var predicted = search.stack[0].vectors[0]
        if predicted.isZero()
        {
            predicted = search.stack[1].vectors[0]
        }

        if predicted.isZero()
        {
            const Delay = 256_u32     // Samples a decoder may still have in its filters.
            let side = .state.sequence.largeSuperblocks ? 32_u32 : 16_u32
            if block.row < search.firstRow + side
            {
                predicted = {0, cast(s16, -cast(s32, side * 4 + Delay) * 8)}
            }
            else
            {
                predicted = {cast(s16, -cast(s32, side * 4) * 8), 0}
            }
        }

        predicted = {predicted.row & ~7, predicted.column & ~7}
        block.info.motion[0] = try .readVector(predicted, ref .symbols.modes.copyMotion)
        try .checkCopyVector()
    }

    // Accepts a copy only from what is decoded and past the reach of the filters.
    private mtd checkCopyVector() fail
    {
        let state    = .state
        let sequence = ref state.sequence
        let search   = ref .search
        let block    = ref .block
        let vector   = block.info.motion[0]
        let width    = cast(s32, block.columns * 4)
        let height   = cast(s32, block.rows * 4)
        var top      = cast(s32, block.row * 4) + (vector.row >> 3)
        var left     = cast(s32, block.column * 4) + (vector.column >> 3)
        let bottom   = top + height
        let right    = left + width
        if block.hasChroma
        {
            left -= width < 8 and sequence.shiftX ? 4 : 0
            top  -= height < 8 and sequence.shiftY ? 4 : 0
        }

        let isInside = not ((vector.row | vector.column) & 7) and
                       top >= cast(s32, search.firstRow * 4) and
                       left >= cast(s32, search.firstColumn * 4) and
                       bottom <= cast(s32, search.endRow * 4) and
                       right <= cast(s32, search.endColumn * 4)
        if isInside
        {
            const Delay = 4_s32     // In squares of 64 samples.
            let sideLog2     = sequence.largeSuperblocks ? 7_u8 : 6_u8
            let activeRow    = cast(s32, block.row * 4) >> sideLog2
            let activeColumn = cast(s32, block.column * 4) >> 6
            let sourceRow    = (bottom - 1) >> sideLog2
            let sourceColumn = (right - 1) >> 6
            let across       = cast(s32, (search.endColumn - search.firstColumn - 1) >> 4) + 1
            let active       = activeRow * across + activeColumn
            let source       = sourceRow * across + sourceColumn
            let slope        = 1 + Delay + cast(s32, sequence.largeSuperblocks)
            if source < active - Delay and
               sourceRow <= activeRow and
               sourceColumn < activeColumn - Delay + slope * (activeRow - sourceRow)
            {
                return
            }
        }

        fail InvalidFormatError{"AV1 block copies samples that are not decoded"}
    }

    private mtd readVector(predicted: MotionVector, symbols: *MotionSymbols)->MotionVector fail
    {
        const Limit = 1_s32 << 14
        let joint  = .reader.read(ref symbols.joint[0], 4)
        var row    = cast(s32, predicted.row)
        var column = cast(s32, predicted.column)
        if joint >= 2
        {
            row += .readVectorPart(ref symbols.components[0])
        }

        if joint & 1
        {
            column += .readVectorPart(ref symbols.components[1])
        }

        if abs(row) >= Limit or abs(column) >= Limit
        {
            fail InvalidFormatError{"AV1 motion vector is too long"}
        }

        return {cast(s16, row), cast(s16, column)}
    }

    private mtd readVectorPart(symbols: *MotionComponentSymbols)->s32
    {
        let header   = ref .state.header
        let reader   = ref .reader
        let negative = reader.flag(ref symbols.sign[0])
        let level    = reader.read(ref symbols.classes[0], 11)
        var whole: u32
        var base:  u32
        var fraction = 3_u32
        var eighth   = 1_u32
        if not level
        {
            whole = cast(u32, reader.flag(ref symbols.class0[0]))
            if not header.integerMotion
            {
                fraction = reader.read(ref symbols.class0Fraction[whole, 0], 4)
                eighth   = header.highPrecisionMotion ? cast(u32, reader.flag(ref symbols.class0High[0])) : 1
            }
        }
        else
        {
            base = 2_u32 << (level + 2)
            for index in level
            {
                whole |= cast(u32, reader.flag(ref symbols.bits[index, 0])) << index
            }

            if not header.integerMotion
            {
                fraction = reader.read(ref symbols.fraction[0], 4)
                eighth   = header.highPrecisionMotion ? cast(u32, reader.flag(ref symbols.high[0])) : 1
            }
        }

        let magnitude = cast(s32, base + ((whole << 3) | (fraction << 1) | eighth) + 1)
        return negative ? -magnitude : magnitude
    }

    private mtd readInterModes() fail
    {
        let block  = ref .block
        let info   = block.info
        let modes  = ref .symbols.modes
        let search = ref .search
        .readReferences()
        search.find(block.column, block.row, block.columns, block.rows, info.references)
        if info.skipMode
        {
            info.mode = NearestNearestMotion
        }
        else if .segmentFeature(.Skip) or .segmentFeature(.GlobalMotion)
        {
            info.mode = GlobalMotionMode
        }
        else if info.isCompound()
        {
            const Contexts: [3, 5] u8 = [[0, 1, 1, 1, 1], [1, 2, 3, 4, 4], [4, 4, 5, 6, 7]]
            let context = Contexts[search.referenceContext >> 1, min(search.newContext, 4_u32)]
            info.mode = FirstCompoundMode + cast(u8, .reader.read(ref modes.compoundMode[context, 0], 8))
        }
        else if not .reader.flag(ref modes.newMotion[search.newContext, 0])
        {
            info.mode = NewMotion
        }
        else if not .reader.flag(ref modes.globalMotion[search.globalContext, 0])
        {
            info.mode = GlobalMotionMode
        }
        else
        {
            info.mode = .reader.flag(ref modes.referenceMotion[search.referenceContext, 0]) ? NearMotion : NearestMotion
        }

        let candidate = .readCandidate()
        try .assignVectors(candidate)
        .readInterIntra()
        .readMotionKind()
        .readCompoundKind()
        .readInterpolation()
    }

    // Reads which candidate of the search the block starts from.
    private mtd readCandidate()->u32
    {
        let mode   = .block.info.mode
        let isNew  = mode == NewMotion or mode == NewNewMotion
        let isNear = mode == NearMotion or
                     mode == NearNearMotion or
                     mode == NearNewMotion or
                     mode == NewNearMotion
        if not isNew and not isNear
        {
            return 0
        }

        let first = cast(u32, isNear)
        for index in first until first + 2
        {
            if .search.count <= index + 1 or not .reader.flag(ref .symbols.modes.motionIndex[.search.candidateContext(index), 0])
            {
                return index
            }
        }

        return first + 2
    }

    private mtd assignVectors(candidate: u32) fail
    {
        // How each vector of a compound mode comes from the search: the closest, another, the global one or a new one.
        const Parts: [8, 2] u8 = [
            [NearestMotion, NearestMotion],
            [NearMotion, NearMotion],
            [NearestMotion, NewMotion],
            [NewMotion, NearestMotion],
            [NearMotion, NewMotion],
            [NewMotion, NearMotion],
            [GlobalMotionMode, GlobalMotionMode],
            [NewMotion, NewMotion]]
        let info   = .block.info
        let search = ref .search
        for list in info.isCompound() ? 2_u32 : 1_u32
        {
            let mode = info.isCompound() ? Parts[info.mode - FirstCompoundMode, list] : info.mode
            if mode == GlobalMotionMode
            {
                info.motion[list] = search.frameMotion.vectors[list]
                continue
            }

            let index     = mode == NearestMotion or (mode == NewMotion and search.count <= 1) ? 0 : candidate
            let predicted = search.stack[index].vectors[list]
            info.motion[list] = mode == NewMotion ? try .readVector(predicted, ref .symbols.modes.motion) : predicted
        }
    }

    // Counts how often the neighbors use the references from `first` to `last`.
    private mtd countReferences(first, last: s8)->u32
    {
        var count: u32
        for list in 2_u32
        {
            if .block.above
            {
                let reference = .block.above.references[list]
                count += cast(u32, reference >= first and reference <= last)
            }

            if .block.left
            {
                let reference = .block.left.references[list]
                count += cast(u32, reference >= first and reference <= last)
            }
        }

        return count
    }

    // Compares how often the neighbors use two groups of references.
    private mtd referenceContext(first, last, otherFirst, otherLast: s8)->u32
    {
        let count = .countReferences(first, last)
        let other = .countReferences(otherFirst, otherLast)
        return count < other ? 0 : (count == other ? 1 : 2)
    }

    private mtd readReferences()
    {
        let header = ref .state.header
        let block  = ref .block
        let info   = block.info
        if info.skipMode
        {
            info.references = header.skipModeReferences
            return
        }

        if .segmentFeature(.Reference)
        {
            info.references = [cast(s8, header.segmentValue(info.segment, .Reference)), NoReference]
            return
        }

        if .segmentFeature(.Skip) or .segmentFeature(.GlobalMotion)
        {
            info.references = [LastReference, NoReference]
            return
        }

        let modes  = ref .symbols.modes
        let reader = ref .reader
        if header.choosesCompound and
           min(block.columns, block.rows) >= 2 and
           reader.flag(ref modes.compound[.compoundContext(), 0])
        {
            .readCompoundReferences()
            return
        }

        info.references[1] = NoReference
        if reader.flag(ref modes.singleReference[.referenceContext(LastReference, GoldenReference, BackwardReference, AlternateReference), 0, 0])
        {
            if reader.flag(ref modes.singleReference[.referenceContext(BackwardReference, Alternate2Reference, AlternateReference, AlternateReference), 1, 0])
            {
                info.references[0] = AlternateReference
                return
            }

            let second = reader.flag(ref modes.singleReference[.referenceContext(BackwardReference, BackwardReference, Alternate2Reference, Alternate2Reference), 5, 0])
            info.references[0] = second ? Alternate2Reference : BackwardReference
            return
        }

        if reader.flag(ref modes.singleReference[.referenceContext(LastReference, Last2Reference, Last3Reference, GoldenReference), 2, 0])
        {
            let second = reader.flag(ref modes.singleReference[.referenceContext(Last3Reference, Last3Reference, GoldenReference, GoldenReference), 4, 0])
            info.references[0] = second ? GoldenReference : Last3Reference
            return
        }

        let second = reader.flag(ref modes.singleReference[.referenceContext(LastReference, LastReference, Last2Reference, Last2Reference), 3, 0])
        info.references[0] = second ? Last2Reference : LastReference
    }

    private mtd readCompoundReferences()
    {
        let modes      = ref .symbols.modes
        let reader     = ref .reader
        let references = ref .block.info.references
        if not reader.flag(ref modes.compoundReferenceKind[.compoundReferenceContext(), 0])
        {
            // Both references lie on the same side of the frame.
            if reader.flag(ref modes.oneSidedReference[.referenceContext(LastReference, GoldenReference, BackwardReference, AlternateReference), 0, 0])
            {
                deref references = [BackwardReference, AlternateReference]
                return
            }

            if not reader.flag(ref modes.oneSidedReference[.referenceContext(Last2Reference, Last2Reference, Last3Reference, GoldenReference), 1, 0])
            {
                deref references = [LastReference, Last2Reference]
                return
            }

            let golden = reader.flag(ref modes.oneSidedReference[.referenceContext(Last3Reference, Last3Reference, GoldenReference, GoldenReference), 2, 0])
            deref references = [LastReference, golden ? GoldenReference : Last3Reference]
            return
        }

        var first: s8
        if reader.flag(ref modes.compoundForward[.referenceContext(LastReference, Last2Reference, Last3Reference, GoldenReference), 0, 0])
        {
            let golden = reader.flag(ref modes.compoundForward[.referenceContext(Last3Reference, Last3Reference, GoldenReference, GoldenReference), 2, 0])
            first = golden ? GoldenReference : Last3Reference
        }
        else
        {
            let second = reader.flag(ref modes.compoundForward[.referenceContext(LastReference, LastReference, Last2Reference, Last2Reference), 1, 0])
            first = second ? Last2Reference : LastReference
        }

        var last = AlternateReference
        if not reader.flag(ref modes.compoundBackward[.referenceContext(BackwardReference, Alternate2Reference, AlternateReference, AlternateReference), 0, 0])
        {
            let second = reader.flag(ref modes.compoundBackward[.referenceContext(BackwardReference, BackwardReference, Alternate2Reference, Alternate2Reference), 1, 0])
            last = second ? Alternate2Reference : BackwardReference
        }

        deref references = [first, last]
    }

    private mtd compoundContext()->u32
    {
        let above = .block.above
        let left  = .block.left
        if above and left
        {
            if not above.isCompound() and not left.isCompound()
            {
                return cast(u32, isBackward(above.references[0]) != isBackward(left.references[0]))
            }

            if not above.isCompound()
            {
                return 2 + cast(u32, isBackward(above.references[0]) or not above.usesReferences())
            }

            if not left.isCompound()
            {
                return 2 + cast(u32, isBackward(left.references[0]) or not left.usesReferences())
            }

            return 4
        }

        let other = above ? above : left
        if not other
        {
            return 1
        }

        return other.isCompound() ? 3 : cast(u32, isBackward(other.references[0]))
    }

    private mtd compoundReferenceContext()->u32
    {
        let above      = .block.above
        let left       = .block.left
        let aboveInter = above and above.usesReferences()
        let leftInter  = left and left.usesReferences()
        let abovePair  = above and above.isCompound()
        let leftPair   = left and left.isCompound()
        let aboveSided = isOneSided(above)
        let leftSided  = isOneSided(left)
        if above and left and aboveInter and leftInter
        {
            let first = above.references[0]
            let other = left.references[0]
            let same  = cast(u32, isBackward(first) == isBackward(other))
            if not abovePair and not leftPair
            {
                return 1 + 2 * same
            }

            if not abovePair
            {
                return leftSided ? 3 + same : 1
            }

            if not leftPair
            {
                return aboveSided ? 3 + same : 1
            }

            if not aboveSided and not leftSided
            {
                return 0
            }

            return aboveSided and leftSided ? 3 + cast(u32, (first == BackwardReference) == (other == BackwardReference)) : 2
        }

        if above and left
        {
            return abovePair ? 1 + 2 * cast(u32, aboveSided) : (leftPair ? 1 + 2 * cast(u32, leftSided) : 2)
        }

        return abovePair ? 4 * cast(u32, aboveSided) : (leftPair ? 4 * cast(u32, leftSided) : 2)
    }

    private mtd readInterIntra()
    {
        let block = ref .block
        let info  = block.info
        let modes = ref .symbols.modes
        let size  = info.size
        if info.skipMode or
           not .state.sequence.interIntra or
           info.isCompound() or
           size < Block8x8 or
           size > Block32x32
        {
            return
        }

        let context = SizeGroups[size] - 1
        if not .reader.flag(ref modes.interIntra[context, 0])
        {
            return
        }

        block.interIntra     = true
        block.interIntraMode = cast(u8, .reader.read(ref modes.interIntraMode[context, 0], 4))
        info.references[1]   = IntraReference
        block.usesWedge      = .reader.flag(ref modes.wedgeInterIntra[size, 0])
        if block.usesWedge
        {
            block.wedge = .reader.read(ref modes.wedgeIndex[size, 0], 16)
        }
    }

    private mtd readMotionKind()
    {
        let header = ref .state.header
        let block  = ref .block
        let info   = block.info
        let modes  = ref .symbols.modes
        if info.skipMode or
           not header.switchesMotionKind or
           min(block.columns, block.rows) < 2 or
           info.references[1] != NoReference
        {
            return
        }

        if not header.integerMotion and
           info.mode == GlobalMotionMode and
           header.globalMotion[info.references[0]].kind > .Translation
        {
            return
        }

        if not .search.hasOverlap()
        {
            return
        }

        .search.findSamples(info.motion[0])
        if header.integerMotion or
           not .search.sampleCount or
           not header.warpedMotion or
           .state.isScaled(info.references[0])
        {
            block.motionKind = .reader.flag(ref modes.overlapped[info.size, 0]) ? .Overlapped : .Simple
            return
        }

        const Kinds = [MotionKind.Simple, .Overlapped, .Warped]
        block.motionKind = Kinds[.reader.read(ref modes.motionKind[info.size, 0], 3)]
    }

    private mtd readCompoundKind()
    {
        let state = .state
        let block = ref .block
        let info  = block.info
        let modes = ref .symbols.modes
        info.compoundIndex = 1
        if info.skipMode or not info.isCompound()
        {
            return
        }

        if state.sequence.maskedCompound
        {
            let context = min(5_u32, neighborGroup(block.above) + neighborGroup(block.left))
            info.compoundGroup = cast(u8, .reader.flag(ref modes.compoundGroup[context, 0]))
        }

        if not info.compoundGroup
        {
            if state.sequence.distanceCompound
            {
                let header   = ref state.header
                let forward  = abs(state.sequence.distance(header.orderHints[info.references[0]], header.orderHint))
                let backward = abs(state.sequence.distance(header.orderHints[info.references[1]], header.orderHint))
                let context  = (forward == backward ? 3_u32 : 0_u32) + neighborIndex(block.above) + neighborIndex(block.left)
                info.compoundIndex = cast(u8, .reader.flag(ref modes.compoundIndex[context, 0]))
            }

            block.compound = info.compoundIndex ? .Average : .Distance
            return
        }

        if WedgeSizes[info.size] and not .reader.flag(ref modes.compoundKind[info.size, 0])
        {
            block.compound    = .Wedge
            block.wedge       = .reader.read(ref modes.wedgeIndex[info.size, 0], 16)
            block.invertsMask = .reader.half()
            return
        }

        block.compound    = .Difference
        block.invertsMask = .reader.half()
    }

    private mtd readInterpolation()
    {
        let state  = .state
        let header = ref state.header
        let block  = ref .block
        let info   = block.info
        if header.interpolation != SwitchableInterpolation
        {
            let kind = cast(u8, header.interpolation)
            info.interpolation = [kind, kind]
            return
        }

        var needed = not info.skipMode and block.motionKind != .Warped
        if needed and
           min(block.columns, block.rows) >= 2 and
           (info.mode == GlobalMotionMode or info.mode == GlobalGlobalMotion)
        {
            needed = header.globalMotion[info.references[0]].kind == .Translation or
                     (info.isCompound() and header.globalMotion[info.references[1]].kind == .Translation)
        }

        if not needed
        {
            return
        }

        for direction in state.sequence.dualFilter ? 2_u32 : 1_u32
        {
            let above   = .neighborInterpolation(block.above, direction)
            let left    = .neighborInterpolation(block.left, direction)
            let shared  = left == above ? left : (left == 3 ? above : (above == 3 ? left : 3))
            let context = (direction * 2 + cast(u32, info.isCompound())) * 4 + shared
            info.interpolation[direction] = cast(u8, .reader.read(ref .symbols.modes.interpolation[context, 0], 3))
        }

        if not state.sequence.dualFilter
        {
            info.interpolation[1] = info.interpolation[0]
        }
    }

    private mtd neighborInterpolation(neighbor: maybe *BlockInfo, direction: u32)->u32
    {
        let reference = .block.info.references[0]
        if not neighbor or (neighbor.references[0] != reference and neighbor.references[1] != reference)
        {
            return 3
        }

        return neighbor.interpolation[direction]
    }

    // Reads the transform sizes of the luma of a block, and leaves them to its neighbors and the filters.
    private mtd readTransforms()
    {
        let block   = ref .block
        let info    = block.info
        let largest = LargestTransforms[info.size]
        let chosen  = .state.header.choosesTransformSize and info.size != Block4x4 and not block.lossless
        block.transform = block.lossless ? .Size4x4 : largest
        if chosen and info.isInter and not info.skip
        {
            let columns = 1_u32 << (TransformWidthLog2[cast(u32, largest)] - 2)
            let rows    = 1_u32 << (TransformHeightLog2[cast(u32, largest)] - 2)
            var row: u32
            while row < block.rows
            {
                var column: u32
                while column < block.columns
                {
                    .readTransformTree(block.column + column, block.row + row, largest, 0)
                    column += columns
                }

                row += rows
            }

            return
        }

        if chosen and not (info.isInter and info.skip)
        {
            .readTransformDepth(largest)
        }

        let transform = block.transform
        let columns   = 1_u8 << (TransformWidthLog2[cast(u32, transform)] - 2)
        let rows      = 1_u8 << (TransformHeightLog2[cast(u32, transform)] - 2)
        let skips     = info.skip and info.isInter
        Memory.set(.aboveTransforms.storage() + block.column, skips ? cast(u8, block.columns) : columns, block.columns)
        Memory.set(cast([*] u8, ref .leftTransforms[block.row & 31]), skips ? cast(u8, block.rows) : rows, block.rows)
        .storeTransform(block.column, block.row, block.knownColumns, block.knownRows, transform)
    }

    #[Swag.Inline]
    private mtd storeTransform(column, row, columns, rows: u32, transform: TransformSize)
    {
        let stride = .state.grid.columns
        for line in rows
        {
            Memory.set(cast([*] u8, .state.transforms.storage() + cast(u64, row + line) * stride + column), cast(u8, transform), columns)
        }
    }

    private mtd readTransformDepth(largest: TransformSize)
    {
        let block      = ref .block
        let above      = block.above
        let left       = block.left
        let widthLog2  = cast(u32, TransformWidthLog2[cast(u32, largest)])
        let heightLog2 = cast(u32, TransformHeightLog2[cast(u32, largest)])
        let width      = above ? (above.isInter ? above.columns() : .aboveTransforms[block.column]) : 0
        let height     = left ? (left.isInter ? left.rows() : .leftTransforms[block.row & 31]) : 0
        let context    = cast(u32, width >= 1_u32 << (widthLog2 - 2)) + cast(u32, height >= 1_u32 << (heightLog2 - 2))
        let modes      = ref .symbols.modes

        // The most splits a block could take select the table.
        var depth: u32
        switch max(widthLog2, heightLog2) - 2
        {
        case 1:  depth = cast(u32, .reader.flag(ref modes.transform8[context, 0]))
        case 2:  depth = .reader.read(ref modes.transform16[context, 0], 3)
        case 3:  depth = .reader.read(ref modes.transform32[context, 0], 3)
        default: depth = .reader.read(ref modes.transform64[context, 0], 3)
        }

        for depth
        {
            block.transform = SplitTransforms[cast(u32, block.transform)]
        }
    }

    private mtd readTransformTree(column, row: u32, size: TransformSize, depth: u32)
    {
        let grid = ref .state.grid
        if column >= grid.columns or row >= grid.rows
        {
            return
        }

        let columns = 1_u32 << (TransformWidthLog2[cast(u32, size)] - 2)
        let rows    = 1_u32 << (TransformHeightLog2[cast(u32, size)] - 2)
        if size != .Size4x4 and depth < 2
        {
            let block   = ref .block
            let above   = cast(u32, .aboveTransforms[column] < columns)
            let left    = cast(u32, .leftTransforms[row & 31] < rows)
            let largest = min(max(block.columns, block.rows), 16_u32)
            let context = cast(u32, max(columns, rows) != largest) * 3 + (4 - (31 - Swag.leadingZeros(largest))) * 6 + above + left
            if .reader.flag(ref .symbols.modes.transformSplit[context, 0])
            {
                let part       = SplitTransforms[cast(u32, size)]
                let partWidth  = 1_u32 << (TransformWidthLog2[cast(u32, part)] - 2)
                let partHeight = 1_u32 << (TransformHeightLog2[cast(u32, part)] - 2)
                var y: u32
                while y < rows
                {
                    var x: u32
                    while x < columns
                    {
                        .readTransformTree(column + x, row + y, part, depth + 1)
                        x += partWidth
                    }

                    y += partHeight
                }

                return
            }
        }

        .block.transform = size
        Memory.set(.aboveTransforms.storage() + column, cast(u8, columns), columns)
        Memory.set(cast([*] u8, ref .leftTransforms[row & 31]), cast(u8, rows), rows)
        .storeTransform(column, row, min(columns, grid.columns - column), min(rows, grid.rows - row), size)
    }

    private mtd readRestorationUnits(column, row, side: u32)
    {
        let state    = .state
        let header   = ref state.header
        let sequence = ref state.sequence
        for plane in state.planeCount() where header.restoration.kinds[plane] != .None
        {
            let grid        = ref state.restoration[plane]
            let shiftX      = plane ? sequence.shiftX : 0
            let shiftY      = plane ? sequence.shiftY : 0
            let sizeLog2    = header.restoration.unitSizeLog2[plane]
            let height      = 4_u32 >> shiftY
            let size        = 1_u32 << sizeLog2
            let top         = (row * height + size - 1) >> sizeLog2
            let bottom      = min(grid.rows, ((row + side) * height + size - 1) >> sizeLog2)
            let numerator   = (4_u32 >> shiftX) * header.superresDenominator
            let denominator = size * 8
            let left        = (column * numerator + denominator - 1) / denominator
            let right       = min(grid.columns, ((column + side) * numerator + denominator - 1) / denominator)
            for unitRow in top until bottom
            {
                for unitColumn in left until right
                {
                    .readRestorationUnit(plane, header.restoration.kinds[plane], ref grid.units[cast(u64, unitRow) * grid.columns + unitColumn])
                }
            }
        }
    }

    private mtd readRestorationUnit(plane: u32, kind: RestorationKind, unit: *RestorationUnit)
    {
        let modes = ref .symbols.modes
        switch kind
        {
        case .Wiener:
            unit.kind = .reader.flag(ref modes.wiener[0]) ? .Wiener : .None

        case .SelfGuided:
            unit.kind = .reader.flag(ref modes.selfGuided[0]) ? .SelfGuided : .None

        default:
            const Kinds = [RestorationKind.None, .Wiener, .SelfGuided]
            unit.kind = Kinds[.reader.read(ref modes.restoration[0], 3)]
        }

        if unit.kind == .Wiener
        {
            const Least: [3] s32 = [-5, -23, -17]
            const Most:  [3] s32 = [10, 8, 46]
            let reference = ref .wienerReference[plane]
            for pass in 2_u32
            {
                let taps: [*] s8 = pass ? ref reference.horizontal[0] : ref reference.vertical[0]
                let kept: [*] s8 = pass ? ref unit.filter.horizontal[0] : ref unit.filter.vertical[0]
                for index in cast(u32, plane != 0) until 3
                {
                    taps[index] = cast(s8, .readNear(Least[index], Most[index], index + 1, taps[index]))
                    kept[index] = taps[index]
                }
            }
        }
        else if unit.kind == .SelfGuided
        {
            unit.set = cast(u8, .reader.literal(4))
            let reference: [*] s8 = ref .guidedReference[plane, 0]

            // The last sets leave out one of the passes.
            let first = unit.set >= 10 and unit.set <= 13 ? 0 : .readNear(-96, 31, 4, reference[0])
            let other = unit.set >= 14 ? clamp(128 - first, -32, 95) : .readNear(-32, 95, 4, reference[1])
            reference[0] = cast(s8, first)
            reference[1] = cast(s8, other)
            unit.weights = [cast(s8, first), cast(s8, other)]
        }
    }

    // Reads a value from `least` to `most` that is likely close to `reference`.
    private mtd readNear(least, most: s32, widthLog2: u32, reference: s32)->s32
    {
        let count  = cast(u32, most - least + 1)
        let center = cast(u32, reference - least)
        var base: u32
        var width  = widthLog2
        var value  = 0_u32
        while true
        {
            if count <= base + (3_u32 << width)
            {
                value = base + .reader.bounded(count - base)
                break
            }

            if not .reader.half()
            {
                value = base + .reader.literal(width)
                break
            }

            let step = 1_u32 << width
            width += cast(u32, base != 0)
            base  += step
        }

        value = center * 2 <= count ? recenter(center, value) : count - 1 - recenter(count - 1 - center, value)
        return cast(s32, value) + least
    }
}

#[Swag.Inline]
private func isBackward(reference: s8)->bool => reference >= BackwardReference

// Whether a neighbor uses two references of the same side.
private func isOneSided(neighbor: maybe *BlockInfo)->bool
{
    return neighbor and
           neighbor.isCompound() and
           isBackward(neighbor.references[0]) == isBackward(neighbor.references[1])
}

private func neighborGroup(neighbor: maybe *BlockInfo)->u32
{
    if not neighbor
    {
        return 0
    }

    return neighbor.isCompound() ? cast(u32, neighbor.compoundGroup) : (neighbor.references[0] == AlternateReference ? 3 : 0)
}

private func neighborIndex(neighbor: maybe *BlockInfo)->u32
{
    if not neighbor
    {
        return 0
    }

    return neighbor.isCompound() ? cast(u32, neighbor.compoundIndex) : cast(u32, neighbor.references[0] == AlternateReference)
}
