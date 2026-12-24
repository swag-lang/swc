//! Format: VP9 tile partitions.
//! Role: Walks the partition tree of a tile and reads the coding choices of each block.
//
#global namespace Vp9
#global internal

using Core, Core.Errors, Core.Math

// Reads one tile at a time. Tiles of different columns share no state but the frame, and may run together.
struct Tile
{
    state:          *FrameState
    reader:         RangeReader
    search:         MotionSearch
    above:          maybe *BlockInfo     // The neighbors that supply contexts to the current block.
    left:           maybe *BlockInfo
    leftPartitions: [8] u8
    leftResiduals:  [3, 16] u8
    coefficients:   [1024] s32     // Zero between two transforms.
    scratch:        PredictionScratch
    counts:         SymbolCounts
}

// The largest dimension of a block selects its luma mode probabilities in inter frames.
private const ModeGroups = [0_u8, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3, 3]

// Probabilities of the partitions in intra frames, four contexts for each block size from 8x8 to 64x64.
private const IntraPartitionProbabilities: [16, 3] u8 = [
    [158, 97, 94], [93, 24, 99], [85, 119, 44], [62, 59, 67],
    [149, 53, 53], [94, 20, 48], [83, 53, 24], [52, 18, 18],
    [150, 40, 39], [78, 12, 26], [67, 33, 11], [24, 7, 5],
    [174, 35, 49], [68, 11, 27], [57, 15, 9], [12, 3, 3]]

func readPartition(reader: *RangeReader, probabilities: [*] const u8, hasRight, hasBottom: bool)->Partition fail
{
    // The frame edge forces a split in the direction that leaves it.
    if not hasBottom
    {
        return hasRight and not (try reader.read(probabilities[1])) ? .Horizontal : .Split
    }

    if not hasRight
    {
        return try reader.read(probabilities[2]) ? .Split : .Vertical
    }

    const Partitions = [Partition.None, .Horizontal, .Vertical, .Split]
    return Partitions[try readTree(reader, PartitionTree.buffer, probabilities)]
}

private func readIntraMode(reader: *RangeReader, probabilities: [*] const u8)->IntraMode fail
{
    const Modes = [IntraMode.Dc, .Vertical, .Horizontal, .D45, .D135, .D117, .D153, .D207, .D63, .TrueMotion]
    return Modes[try readTree(reader, IntraModeTree.buffer, probabilities)]
}

impl Tile
{
    // Decodes the superblocks of one tile.
    mtd decode(bytes: [..] const u8, firstColumn, endColumn, firstRow, endRow: u32) fail
        where .reader.bytes keeps bytes
    {
        .reader = try startRangeReader(bytes)
        .search.firstColumn = firstColumn * 8
        .search.endColumn   = min(endColumn * 8, .state.columns)
        for row in firstRow until endRow
        {
            Memory.set(ref .leftPartitions[0], 6, 8)
            Memory.clear(ref .leftResiduals[0, 0], #sizeof(.leftResiduals))
            for column in firstColumn until endColumn
            {
                try .readPartitions(column * 8, row * 8, 3)
            }
        }
    }

    // Reads a square of `level`, zero for 8x8 through three for 64x64.
    private mtd readPartitions(column, row, level: u32) fail
    {
        let state = .state
        if column >= state.columns or row >= state.rows
        {
            return
        }

        let cells     = 1_u32 << level
        let half      = cells / 2
        let hasRight  = column + half < state.columns
        let hasBottom = row + half < state.rows
        let above     = state.abovePartitions.storage() + column
        let left      = .leftPartitions.buffer + (row & 7)
        let context   = cast(u32, above[0] < level + 3) + 2 * cast(u32, left[0] < level + 3) + level * 4
        let partition = try readPartition(ref .reader,
                                          state.intraOnly ? cast([*] const u8, IntraPartitionProbabilities.buffer) + context * 3 : cast([*] const u8, ref state.context.partition[context, 0]),
                                          not half or hasRight,
                                          not half or hasBottom)
        if state.counting
        {
            .counts.partition[context, cast(u32, partition)] += 1
        }

        if partition == .Split and half
        {
            try .readPartitions(column, row, level - 1)
            try .readPartitions(column + half, row, level - 1)
            try .readPartitions(column, row + half, level - 1)
            try .readPartitions(column + half, row + half, level - 1)
            return
        }

        let size = partitionedSize(level, partition)
        try .decodeBlock(column, row, size)
        if half and partition == .Horizontal and hasBottom
        {
            try .decodeBlock(column, row + half, size)
        }
        else if half and partition == .Vertical and hasRight
        {
            try .decodeBlock(column + half, row, size)
        }

        let split = level + 2
        Memory.set(above, cast(u8, partition == .Vertical or partition == .Split ? split : split + 1), cells)
        Memory.set(left, cast(u8, partition == .Horizontal or partition == .Split ? split : split + 1), cells)
    }

    private mtd decodeBlock(column, row: u32, size: u8) fail
    {
        let state   = .state
        let columns = min(cast(u32, BlockColumns[size]), state.columns - column)
        let rows    = min(cast(u32, BlockRows[size]), state.rows - row)
        .above = row ? state.grid.at(column, row - 1) : null
        .left  = column > .search.firstColumn ? state.grid.at(column - 1, row) : null
        let block = state.grid.place(column, row, columns, rows)
        deref block    = BlockInfo{size: size, references: [IntraReference, NoReference]}
        .search.column = column
        .search.row    = row
        .search.size   = size

        var inter: bool
        if state.intraOnly
        {
            block.segment = try .readIntraSegment(columns, rows)
            block.skip    = try .readSkip(block)
            try .readTransformSize(block, true)
            try .readIntraFrameModes(block)
        }
        else
        {
            try .readInterSegment(block, columns, rows)
            block.skip = try .readSkip(block)
            inter      = try .readIsInter(block)
            try .readTransformSize(block, not block.skip or not inter)
            if inter
            {
                try .readReferences(block)
                try .readMotion(block)
            }
            else
            {
                try .readIntraModes(block)
            }
        }

        let chromaTransform = state.chromaTransforms[size]
        if chromaTransform == NoChromaTransform
        {
            fail InvalidFormatError{"VP9 block has no valid shape for the chroma sampling"}
        }

        block.chromaTransform = min(block.transform, chromaTransform)
        if state.bitDepth == 8
        {
            try .reconstruct!{u8}(block, columns, rows)
        }
        else
        {
            try .reconstruct!{u16}(block, columns, rows)
        }

        block.filterLevel = state.filterLevels[block.segment, block.references[0], cast(u32, inter and block.interMode != .Zero)]
    }

    private mtd readSegment()->u8 fail
    {
        return cast(u8, try readTree(ref .reader, SegmentTree.buffer, ref .state.layout.segmentation.treeProbs[0]))
    }

    private mtd storeSegment(segment: u8, columns, rows: u32)
    {
        let state = .state
        for line in rows
        {
            Memory.set(state.segments + (.search.row + line) * state.columns + .search.column, segment, columns)
        }
    }

    // Copies the part of the preceding map a block covers and returns its smallest segment.
    private mtd inheritSegment(columns, rows: u32)->u8
    {
        let previous = .state.previousSegments
        if not previous
        {
            .storeSegment(0, columns, rows)
            return 0
        }

        var result = 7_u8
        for line in rows
        {
            let offset = (.search.row + line) * .state.columns + .search.column
            for index in columns
            {
                let segment = previous[offset + index]
                .state.segments[offset + index] = segment
                result = min(result, segment)
            }
        }

        return result
    }

    private mtd readIntraSegment(columns, rows: u32)->u8 fail
    {
        let segmentation = ref .state.layout.segmentation
        if not segmentation.enabled
        {
            return 0
        }

        if not segmentation.updateMap
        {
            discard .inheritSegment(columns, rows)
            return 0
        }

        let segment = try .readSegment()
        .storeSegment(segment, columns, rows)
        return segment
    }

    private mtd readInterSegment(block: *BlockInfo, columns, rows: u32) fail
    {
        let segmentation = ref .state.layout.segmentation
        if not segmentation.enabled
        {
            return
        }

        block.segment = .inheritSegment(columns, rows)
        if not segmentation.updateMap
        {
            return
        }

        if segmentation.temporalUpdate
        {
            let above   = .above
            let left    = .left
            let context = cast(u32, above and above.segmentPredicted) + cast(u32, left and left.segmentPredicted)
            block.segmentPredicted = try .reader.read(segmentation.predProbs[context])
        }

        if not block.segmentPredicted
        {
            block.segment = try .readSegment()
        }

        .storeSegment(block.segment, columns, rows)
    }

    #[Swag.Inline]
    private mtd const segmentFeature(block: *const BlockInfo, index: u32)->SegmentFeature
    {
        let segmentation = ref .state.layout.segmentation
        return segmentation.enabled ? segmentation.features[block.segment, index] : SegmentFeature{}
    }

    private mtd readSkip(block: *const BlockInfo)->bool fail
    {
        if .segmentFeature(block, 3).enabled
        {
            return true
        }

        let above   = .above
        let left    = .left
        let context = cast(u32, above and above.skip) + cast(u32, left and left.skip)
        let skip    = try .reader.read(.state.context.skip[context])
        if .state.counting
        {
            .counts.skip[context, cast(u32, skip)] += 1
        }

        return skip
    }

    private mtd readTransformSize(block: *BlockInfo, coded: bool) fail
    {
        let largest = LargestTransform[block.size]
        let mode    = .state.compressed.transformMode
        if mode != TransformSelect or not coded or not largest
        {
            block.transform = min(largest, cast(u8, min(mode, 3_u32)))
            return
        }

        let above     = .above
        let left      = .left
        var aboveSize = cast(u32, above and not above.skip ? above.transform : largest)
        var leftSize  = cast(u32, left and not left.skip ? left.transform : largest)
        aboveSize = above ? aboveSize : leftSize
        leftSize  = left ? leftSize : aboveSize

        let context       = cast(u32, aboveSize + leftSize > largest)
        let probabilities = cast([*] const u8, ref .state.context.transform[largest - 1, context, 0])
        while block.transform < largest and try .reader.read(probabilities[block.transform])
        {
            block.transform += 1
        }

        if .state.counting
        {
            .counts.transform[largest - 1, context, block.transform] += 1
        }
    }

    private mtd readIntraFrameModes(block: *BlockInfo) fail
    {
        // Neighboring modes, inside the block or out, select the probabilities.
        let above = .above
        let left  = .left
        for quarter in 4_u32
        {
            if block.size >= 2 and quarter & 1
            {
                block.intraModes[quarter] = block.intraModes[quarter - 1]
                continue
            }

            if (block.size == 1 or block.size >= Size8x8) and quarter & 2
            {
                block.intraModes[quarter] = block.intraModes[quarter - 2]
                continue
            }

            let aboveMode = quarter & 2 ? block.intraModes[quarter - 2] : (above ? above.intraModes[quarter + 2] : .Dc)
            let leftMode  = quarter & 1 ? block.intraModes[quarter - 1] : (left ? left.intraModes[quarter + 1] : .Dc)
            block.intraModes[quarter] = try readIntraMode(ref .reader, cast([*] const u8, KeyLumaModeProbs.buffer) + (cast(u32, aboveMode) * 10 + cast(u32, leftMode)) * 9)
        }

        block.chromaMode = try readIntraMode(ref .reader, cast([*] const u8, KeyChromaModeProbs.buffer) + cast(u32, block.intraModes[3]) * 9)
    }

    private mtd readIntraModes(block: *BlockInfo) fail
    {
        let state = .state
        let group = cast(u32, ModeGroups[block.size])
        for quarter in 4_u32
        {
            if block.size >= 2 and quarter & 1
            {
                block.intraModes[quarter] = block.intraModes[quarter - 1]
                continue
            }

            if (block.size == 1 or block.size >= Size8x8) and quarter & 2
            {
                block.intraModes[quarter] = block.intraModes[quarter - 2]
                continue
            }

            let mode = try readIntraMode(ref .reader, ref state.context.lumaMode[group, 0])
            block.intraModes[quarter] = mode
            if state.counting
            {
                .counts.lumaMode[group, cast(u32, mode)] += 1
            }
        }

        let luma = cast(u32, block.intraModes[3])
        block.chromaMode    = try readIntraMode(ref .reader, ref state.context.chromaMode[luma, 0])
        block.interpolation = .Switchable
        if state.counting
        {
            .counts.chromaMode[luma, cast(u32, block.chromaMode)] += 1
        }
    }

    private mtd readIsInter(block: *const BlockInfo)->bool fail
    {
        let feature = .segmentFeature(block, 2)
        if feature.enabled
        {
            return feature.value != 0
        }

        let above      = .above
        let left       = .left
        let aboveIntra = above and not above.isInter()
        let leftIntra  = left and not left.isInter()
        var context: u32
        if above and left
        {
            context = aboveIntra and leftIntra ? 3 : cast(u32, aboveIntra or leftIntra)
        }
        else
        {
            context = 2 * cast(u32, aboveIntra or leftIntra)
        }

        let inter = try .reader.read(.state.context.intraInter[context])
        if .state.counting
        {
            .counts.intraInter[context, cast(u32, inter)] += 1
        }

        return inter
    }

    private mtd readReferences(block: *BlockInfo) fail
    {
        let state   = .state
        let feature = .segmentFeature(block, 2)
        if feature.enabled
        {
            block.references = [cast(s8, feature.value), NoReference]
            return
        }

        let above    = .above
        let left     = .left
        var compound = state.compressed.referenceMode == .Compound
        if state.compressed.referenceMode == .Select
        {
            let context = compoundContext(above, left, state.fixedReference)
            compound = try .reader.read(state.context.compound[context])
            if state.counting
            {
                .counts.compound[context, cast(u32, compound)] += 1
            }
        }

        if compound
        {
            let fixedSide    = cast(u32, state.signBias[state.fixedReference])
            let variableSide = 1 - fixedSide
            let context      = compoundReferenceContext(above, left, state, variableSide)
            let second       = cast(u32, try .reader.read(state.context.compoundReference[context]))
            block.references[fixedSide]    = state.fixedReference
            block.references[variableSide] = state.variableReferences[second]
            if state.counting
            {
                .counts.compoundReference[context, second] += 1
            }

            return
        }

        let context = lastReferenceContext(above, left)
        let other   = try .reader.read(state.context.singleReference[context, 0])
        if state.counting
        {
            .counts.singleReference[context, 0, cast(u32, other)] += 1
        }

        if not other
        {
            block.references[0] = LastReference
            return
        }

        let goldenContext = goldenReferenceContext(above, left)
        let alternate     = try .reader.read(state.context.singleReference[goldenContext, 1])
        block.references[0] = alternate ? AltReference : GoldenReference
        if state.counting
        {
            .counts.singleReference[goldenContext, 1, cast(u32, alternate)] += 1
        }
    }

    private mtd readInterMode(context: u32)->InterMode fail
    {
        const Modes = [InterMode.Nearest, .Near, .Zero, .New]
        let symbol = try readTree(ref .reader, InterModeTree.buffer, ref .state.context.interMode[context, 0])
        if .state.counting
        {
            .counts.interMode[context, symbol] += 1
        }

        return Modes[symbol]
    }

    private mtd readInterpolation()->Interpolation fail
    {
        let state = .state
        if state.layout.interpolation != .Switchable
        {
            return state.layout.interpolation
        }

        let above       = .above
        let left        = .left
        let aboveFilter = above ? above.interpolation : .Switchable
        let leftFilter  = left ? left.interpolation : .Switchable
        let context     = leftFilter == aboveFilter or aboveFilter == .Switchable ? contextOf(leftFilter) :
                          (leftFilter == .Switchable ? contextOf(aboveFilter) : 3)
        const Filters = [Interpolation.Regular, .Smooth, .Sharp]
        let symbol = try readTree(ref .reader, InterpolationTree.buffer, ref state.context.interpolation[context, 0])
        if state.counting
        {
            .counts.interpolation[context, symbol] += 1
        }

        return Filters[symbol]
    }

    private mtd readMotion(block: *BlockInfo) fail
    {
        let state     = .state
        let precise   = state.layout.highPrecisionMotion
        let sides     = block.isCompound() ? 2_u32 : 1_u32
        let context   = .search.modeContext()
        let fixedZero = .segmentFeature(block, 3).enabled
        if block.size >= Size8x8
        {
            block.interMode     = fixedZero ? .Zero : (try .readInterMode(context))
            block.interpolation = try .readInterpolation()
            if block.interMode == .Zero
            {
                return
            }

            // The predictions of both references precede the differences.
            let near = block.interMode == .Near
            for side in sides
            {
                let found = .search.find(block.references[side], -1, near ? 2 : 1)
                block.vectors[0, side] = lowerPrecision(found[cast(u32, near)], precise)
            }

            for side in sides
            {
                if block.interMode == .New
                {
                    block.vectors[0, side] = try .readVector(block.vectors[0, side])
                }

                for quarter in 1_u32 until 4
                {
                    block.vectors[quarter, side] = block.vectors[0, side]
                }
            }

            return
        }

        if fixedZero
        {
            fail InvalidFormatError{"VP9 segment skip needs inter blocks of at least 8x8 samples"}
        }

        block.interpolation = try .readInterpolation()
        var best:    [2] MotionVector
        var hasBest: bool
        for quarter in 4_u32
        {
            // One vector covers both columns, or both rows, of a partly divided block.
            if block.size == 2 and quarter & 1
            {
                block.vectors[quarter, 0] = block.vectors[quarter - 1, 0]
                block.vectors[quarter, 1] = block.vectors[quarter - 1, 1]
                continue
            }

            if block.size == 1 and quarter & 2
            {
                block.vectors[quarter, 0] = block.vectors[quarter - 2, 0]
                block.vectors[quarter, 1] = block.vectors[quarter - 2, 1]
                continue
            }

            let mode = try .readInterMode(context)
            block.interMode = mode
            if mode == .New and not hasBest
            {
                hasBest = true
                for side in sides
                {
                    best[side] = lowerPrecision(.search.find(block.references[side], -1, 1)[0], precise)
                }
            }

            for side in sides
            {
                switch mode
                {
                case .Nearest, .Near: block.vectors[quarter, side] = .findQuarter(block, quarter, side, mode == .Near)
                case .New:  block.vectors[quarter, side] = try .readVector(best[side])
                case .Zero: block.vectors[quarter, side] = {}
                }
            }
        }
    }

    // Finds the vector a quarter of a divided block reuses, from the quarters before it and then around.
    private mtd const findQuarter(block: *const BlockInfo, quarter, side: u32, near: bool)->MotionVector
    {
        let reference = block.references[side]
        if not quarter
        {
            return .search.find(reference, 0, near ? 2 : 1)[cast(u32, near)]
        }

        let nearest = block.vectors[quarter == 3 ? 2_u32 : 0_u32, side]
        if not near
        {
            return nearest
        }

        if quarter == 3
        {
            for earlier in [1_u32, 0]
            {
                if not block.vectors[earlier, side].equals(nearest)
                {
                    return block.vectors[earlier, side]
                }
            }
        }

        for candidate in .search.find(reference, cast(s32, quarter), 2)
        {
            if not candidate.equals(nearest)
            {
                return candidate
            }
        }

        return {}
    }

    private mtd readVector(prediction: MotionVector)->MotionVector fail
    {
        let precise = usesHighPrecision(prediction, .state.layout.highPrecisionMotion)
        let joint   = try readTree(ref .reader, MotionJointTree.buffer, ref .state.context.motionJoint[0])
        if .state.counting
        {
            .counts.motionJoint[joint] += 1
        }

        // The joint tells which components differ from the prediction: horizontal, vertical or both.
        let row    = prediction.row + (joint >= 2 ? (try .readComponent(0, precise)) : 0_s32)
        let column = prediction.column + (joint & 1 ? (try .readComponent(1, precise)) : 0_s32)
        if abs(row) >= 1 << 14 or abs(column) >= 1 << 14
        {
            fail InvalidFormatError{"VP9 motion vector exceeds the range of the format"}
        }

        return {row: cast(s16, row), column: cast(s16, column)}
    }

    private mtd readComponent(index: u32, precise: bool)->s32 fail
    {
        let probabilities = ref .state.context.motionComponents[index]
        let reader        = ref .reader
        let negative      = try reader.read(probabilities.sign)
        let class         = try readTree(reader, MotionClassTree.buffer, ref probabilities.classes[0])
        var integer: u32
        if class
        {
            for bit in class
            {
                integer |= cast(u32, try reader.read(probabilities.bits[bit])) << bit
            }
        }
        else
        {
            integer = cast(u32, try reader.read(probabilities.class0))
        }

        let fraction = try readTree(reader, FractionTree.buffer, class ? ref probabilities.fraction[0] : ref probabilities.class0Fraction[integer, 0])
        let high     = not precise or (try reader.read(class ? probabilities.high : probabilities.class0High))
        if .state.counting
        {
            // The last bit counts as set when it is not coded.
            let counts = ref .counts.motionComponents[index]
            counts.sign[cast(u32, negative)] += 1
            counts.classes[class] += 1
            if class
            {
                for bit in class
                {
                    counts.bits[bit, (integer >> bit) & 1] += 1
                }

                counts.fraction[fraction]    += 1
                counts.high[cast(u32, high)] += 1
            }
            else
            {
                counts.class0[integer] += 1
                counts.class0Fraction[integer, fraction] += 1
                counts.class0High[cast(u32, high)]       += 1
            }
        }

        let base      = class ? 2_u32 << (class + 2) : 0_u32
        let magnitude = cast(s32, base + (integer << 3 | fraction << 1 | cast(u32, high)) + 1)
        return negative ? -magnitude : magnitude
    }
}

#[Swag.Inline]
private func contextOf(filter: Interpolation)->u32
{
    return min(cast(u32, filter), 3_u32)
}
