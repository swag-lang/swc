#global internal
#global namespace Vp8
#global #[Swag.StrictSafety]

using Core, Core.Errors

const DefaultIntraLuma:   [4] u8 = [112, 86, 140, 37]
const DefaultIntraChroma: [3] u8 = [162, 101, 204]
private const Intra4x4Probabilities: [9] u8 = [120, 90, 79, 133, 87, 85, 80, 111, 151]

struct ReferencePlanes
{
    y:  Array!{u8}
    cb: Array!{u8}
    cr: Array!{u8}
}

impl ReferencePlanes
{
    mtd exchange(planes: *Webp.Vp8Planes)
        where ends me
        where ends planes
    {
        swap(ref .y, ref planes.y)
        swap(ref .cb, ref planes.cb)
        swap(ref .cr, ref planes.cr)
    }
}

struct PredictionProbabilities
{
    luma:   [4] u8      = DefaultIntraLuma
    chroma: [3] u8      = DefaultIntraChroma
    motion: [2] [19] u8 = DefaultMotionProbabilities
}

struct InterHeader
{
    signBias:     [4] bool
    probIntra:    u8
    probLast:     u8
    probGolden:   u8
    updateGolden: u8
    updateAlt:    u8
    refreshLast:  bool
}

struct Prediction
{
    pictures:      [4] ReferencePlanes
    references:    [4] u8
    haveKey:       bool
    probabilities: PredictionProbabilities
    segments:      Array!{u8}
    above:         Array!{MotionBlock}
}

impl Prediction
{
    // One of four buffers is always unused by the three logical reference slots.
    mtd const freePicture()->u8
    {
        if .haveKey
        {
            for index in 4_u8
            {
                if index != .references[LastReference] and
                   index != .references[GoldenReference] and
                   index != .references[AlternateReference]
                {
                    return index
                }
            }
        }

        return 0
    }

    mtd setKey(current: u8)
    {
        .references    = [current, current, current, current]
        .probabilities = {}
        .haveKey       = true
    }

    // Decode the current picture before updating any reference. All three copy targets
    // are taken from the old reference slots so simultaneous updates cannot alias.
    mtd updateReferences(header: InterHeader, current: u8)
    {
        let old = [current, .references[LastReference], .references[GoldenReference], .references[AlternateReference]]
        .references[GoldenReference]    = old[header.updateGolden]
        .references[AlternateReference] = old[header.updateAlt]
        if header.refreshLast
        {
            .references[LastReference] = current
        }
    }

    mtd decodePicture(state: *Webp.Vp8Decoder, current: u8) fail
        where state.firstPart.data keeps state.source
        where state.otherParts keeps state.source
    {
        .above.fill({})
        let savedTokens        = state.tokenProb
        let savedProbabilities = .probabilities
        let header             = try .readHeaders(state)
        if state.firstPart.unexpectedEnd
        {
            fail InvalidFormatError{"VP8 data ends inside the control partition"}
        }

        state.upMb.fill({})
        for row in state.mbHeight
        {
            state.leftMb = {}
            var left, aboveLeft: MotionBlock
            for column in state.mbWidth
            {
                let above = ref .above[column]
                let index = row * state.mbWidth + column
                state.segment = state.segmentHeader.useSegment ? cast(s32, .segments[index]) : 0
                if state.segmentHeader.updateMap
                {
                    Webp.vp8ReadSegment(state)
                    .segments[index] = cast(u8, state.segment)
                }

                let partition = ref state.firstPart
                let skipped   = state.useSkipProb and partition.readBit(state.skipProb)
                var block: MotionBlock
                if partition.readBit(header.probIntra)
                {
                    var reference = LastReference
                    if partition.readBit(header.probLast)
                    {
                        reference = partition.readBit(header.probGolden) ? AlternateReference : GoldenReference
                    }

                    block = readMotion(partition,
                                       ref .probabilities.motion,
                                       ref header.signBias,
                                       above,
                                       ref left,
                                       ref aboveLeft,
                                       reference,
                                       row,
                                       column,
                                       state.mbHeight,
                                       state.mbWidth)
                    state.usePredY16 = block.mode != .Split
                }
                else
                {
                    .readIntraModes(state)
                    block.mode = state.usePredY16 ? .Intra : .Intra4x4
                }

                let noResidual = Webp.vp8DecodeMacroblockResidual(state, column, row, skipped)
                if block.reference == IntraReference
                {
                    Webp.vp8PrepareYbr(state, column, row)
                    Webp.vp8ReconstructMacroblock(state, column, row)
                }
                else
                {
                    predictInter(state, ref .pictures[.references[block.reference]], ref block, column, row)
                    addInterResidual(state)
                }

                Webp.vp8StoreMacroblock(state, column, row)
                state.perMbFilterParams[index] = filterParameter(state, ref block, noResidual)
                aboveLeft   = deref above
                deref above = block
                left        = block
            }

            try Webp.vp8CheckPartitions(state)
            if row
            {
                Webp.vp8ApplyFilter(state, row - 1)
            }
        }

        Webp.vp8ApplyFilter(state, state.mbHeight - 1)
        if not state.refreshEntropy
        {
            state.tokenProb = savedTokens
            .probabilities  = savedProbabilities
        }

        .updateReferences(header, current)
    }

    private mtd readHeaders(state: *Webp.Vp8Decoder)->InterHeader fail
        where state.firstPart.data keeps state.source
        where state.otherParts keeps state.source
    {
        func referenceSource(partition: *Webp.Vp8Partition, refresh: bool, slot: u8)->u8 fail
        {
            if refresh
            {
                return IntraReference
            }

            switch partition.readUint(128, 2)
            {
            case 0:  return slot
            case 1:  return LastReference
            case 2:  return slot == GoldenReference ? AlternateReference : GoldenReference
            default: fail InvalidFormatError{"VP8 picture uses a reserved reference copy command"}
            }
        }

        const TagSize = 3_u32
        let partition = ref state.firstPart
        partition.init(state.source[TagSize until TagSize + state.header.firstPartSize])
        Webp.vp8ParseSegmentHeader(state)
        Webp.vp8ParseFilterHeader(state)
        try Webp.vp8ParseOtherPartitions(state, TagSize + state.header.firstPartSize)
        Webp.vp8ParseQuant(state)

        var header: #returntype
        let refreshGolden = partition.readBit(128)
        let refreshAlt    = partition.readBit(128)
        header.updateGolden                 = try referenceSource(partition, refreshGolden, GoldenReference)
        header.updateAlt                    = try referenceSource(partition, refreshAlt, AlternateReference)
        header.signBias[GoldenReference]    = partition.readBit(128)
        header.signBias[AlternateReference] = partition.readBit(128)
        state.refreshEntropy                = partition.readBit(128)
        header.refreshLast                  = partition.readBit(128)
        Webp.vp8ParseTokenProbabilities(state)
        Webp.vp8ParseSkipProbability(state)
        header.probIntra  = cast(u8, partition.readUint(128, 8))
        header.probLast   = cast(u8, partition.readUint(128, 8))
        header.probGolden = cast(u8, partition.readUint(128, 8))
        if partition.readBit(128)
        {
            for index in 4
            {
                .probabilities.luma[index] = cast(u8, partition.readUint(128, 8))
            }
        }

        if partition.readBit(128)
        {
            for index in 3
            {
                .probabilities.chroma[index] = cast(u8, partition.readUint(128, 8))
            }
        }

        for component in 2
        {
            for index in 19 where partition.readBit(MotionUpdateProbabilities[component][index])
            {
                .probabilities.motion[component][index] = Math.max(1_u8, cast(u8, partition.readUint(128, 7) << 1))
            }
        }

        return header
    }

    private mtd readIntraModes(state: *Webp.Vp8Decoder)
    {
        let partition = ref state.firstPart
        let luma      = .probabilities.luma
        state.usePredY16 = true
        state.predY16    = Webp.VP8_PRED_DC
        if partition.readBit(luma[0])
        {
            if not partition.readBit(luma[1])
            {
                state.predY16 = partition.readBit(luma[2]) ? Webp.VP8_PRED_HE : Webp.VP8_PRED_VE
            }
            else if not partition.readBit(luma[3])
            {
                state.predY16 = Webp.VP8_PRED_TM
            }
            else
            {
                state.usePredY16 = false
                for row in 4
                {
                    for column in 4
                    {
                        state.predY4[row][column] = Webp.vp8ReadPredY4(partition, Intra4x4Probabilities)
                    }
                }
            }
        }

        let chroma = .probabilities.chroma
        state.predC8 = Webp.VP8_PRED_DC
        if partition.readBit(chroma[0])
        {
            state.predC8 = Webp.VP8_PRED_VE
            if partition.readBit(chroma[1])
            {
                state.predC8 = partition.readBit(chroma[2]) ? Webp.VP8_PRED_TM : Webp.VP8_PRED_HE
            }
        }
    }
}

private func filterParameter(state: *const Webp.Vp8Decoder, block: *const MotionBlock, noResidual: bool)->Webp.Vp8FilterParam
{
    var level = cast(s32, state.filterHeader.level)
    if state.segmentHeader.useSegment
    {
        let adjustment = cast(s32, state.segmentHeader.filterStrength[state.segment])
        level = state.segmentHeader.relativeDelta ? level + adjustment : adjustment
    }

    if state.filterHeader.useDelta
    {
        level += cast(s32, state.filterHeader.referenceDelta[block.reference])
        switch #complete block.mode
        {
        case .Intra:    break
        case .Intra4x4: level += cast(s32, state.filterHeader.modeDelta[0])
        case .Zero:     level += cast(s32, state.filterHeader.modeDelta[1])
        case .Vector:   level += cast(s32, state.filterHeader.modeDelta[2])
        case .Split:    level += cast(s32, state.filterHeader.modeDelta[3])
        }
    }

    if level <= 0
    {
        return {}
    }

    level = Math.min(level, 63)
    let sharpness = cast(s32, state.filterHeader.sharpness)
    var limit     = level
    if sharpness
    {
        limit >>= sharpness > 4 ? 2 : 1
        limit = Math.min(limit, 9 - sharpness)
    }

    limit = Math.max(limit, 1)
    let variance = level >= 40 ? 3 : (level >= 20 ? 2 : (level >= 15 ? 1 : 0))
    return {level: cast(u8, 2 * level + limit), iLevel: cast(u8, limit), hLevel: cast(u8, variance),
            inner: not noResidual or block.mode == .Intra4x4 or block.mode == .Split}
}
