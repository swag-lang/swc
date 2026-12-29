#global #[Swag.StrictSafety]
//! Format: VC-1 (SMPTE ST 421) decoder component.
//! Supported: The variable length codes of every profile, for pictures of every coding mode.
//! Not supported: This file does not know what a code stands for.
//! Role: This file owns the code tables in the form they are searched in.
//
#global namespace Vc1
#global internal

using Core, Core.Errors

using Mpeg2

// Zero bytes a payload carries past its end. A block reads less than this between two tests of the end.
const PayloadPadding = 512_u64

// Bits that one access to a table resolves.
private const NodeBits = 9_u32

// Marks an entry that leads to another node: its low bits give the width of the node instead of the
// size of the code, and its high bits where the node starts instead of a value.
private const NodeLink = 0x20_u32

// One set of codes. A code is followed from node to node, each one indexed by its next bits.
struct CodeTable
{
    nodes: Array!{u32}
    width: u32     // Of the first node.
}

impl CodeTable
{
    // Builds the table of the codes `codes`, where a size of zero stands for no code. The value of a
    // code is its index, or the value in `values`.
    mtd build(sizes: [..] const u8, codes: [..] const u32, values: [..] const u32 = [])
        where ends .nodes
    {
        .nodes.clear()
        discard .addNode(sizes, codes, values, 0, 0, ref .width)
    }

    private mtd addNode(sizes: [..] const u8, codes, values: [..] const u32, prefix, prefixSize: u32, width: *u32)->u32
        where ends .nodes
    {
        var longest = 0_u32
        for size, index in sizes where size > prefixSize and codes[index] >> (size - prefixSize) == prefix
        {
            longest = Math.max(longest, cast(u32, size) - prefixSize)
        }

        let bits  = Math.min(longest, NodeBits)
        let start = cast(u32, .nodes.count)
        .nodes.resize(start + (1_u32 << bits))
        for slot in 1_u32 << bits
        {
            .nodes[start + slot] = 0
        }

        for size, index in sizes where size > prefixSize and codes[index] >> (size - prefixSize) == prefix
        {
            let rest = cast(u32, size) - prefixSize
            let code = codes[index] & ((1_u32 << rest) - 1)
            if rest <= bits
            {
                let value = values.count ? values[index] : cast(u32, index)
                let first = start + (code << (bits - rest))
                for slot in 1_u32 << (bits - rest)
                {
                    .nodes[first + slot] = rest | (value << 8)
                }

                continue
            }

            let slot = code >> (rest - bits)
            if not .nodes[start + slot]
            {
                var childWidth = 0_u32
                let child      = .addNode(sizes, codes, values, (prefix << bits) | slot, prefixSize + bits, ref childWidth)
                .nodes[start + slot] = NodeLink | childWidth | (child << 8)
            }
        }

        deref width = bits
        return start
    }

    // Reads one code. The result is negative when the bits begin none.
    #[Swag.Inline]
    mtd const read(bits: *Mpeg2.BitReader)->s32
    {
        let nodes  = .nodes.toSlice()
        var window = bits.window()
        var width  = .width
        var entry  = nodes[window >> (64 - width)]
        while entry & NodeLink
        {
            window      <<= width
            bits.bitPos += width
            width       = entry & 31
            entry       = nodes[(entry >> 8) + (window >> (64 - width))]
        }

        let size = entry & 31
        bits.bitPos += size
        return size ? cast(s32, entry >> 8) : -1
    }
}

// What a coefficient code stands for: the zeros before the coefficient, its level, and the end of the block.
const EventRunMask    = 0x3F_u32
const EventLevelShift = 6_u32
const EventLast       = 0x1000_u32
const EventEscape     = 0x2000_u32

// The codes of the coefficients of one coding set.
struct CoefficientTable
{
    codes:       CodeTable
    levelDeltas: [2, 64] u8     // Largest level of a run, for the coefficients before the last one then for that one.
    runDeltas:   [2, 64] u8     // Largest run of a level.
}

impl CoefficientTable
{
    mtd build(sizes: [..] const u8, codes: [..] const u32, runs, levels: [..] const u8, firstLast: u32)
        where ends .codes.nodes
    {
        var values: Array!{u32}
        for level, index in levels
        {
            let run  = runs[index]
            let last = index >= firstLast ? 1_u64 : 0_u64
            values.add(run | (cast(u32, level) << EventLevelShift) | (last ? EventLast : 0_u32))
            .levelDeltas[last, run] = Math.max(.levelDeltas[last, run], level)
            .runDeltas[last, level] = Math.max(.runDeltas[last, level], run)
        }

        values.add(EventEscape)
        .codes.build(sizes, codes, values.toSlice())
    }
}

// Coding sets, sections 8.1.1.1 and 8.3.4.9. The sets of inter blocks follow those of intra ones.
const SetHighRate   = 0_u32
const SetHighMotion = 1_u32
const SetMidRate    = 2_u32
const SetLowMotion  = 3_u32
const InterSets     = 4_u32

struct CodeTables
{
    intraPattern:        CodeTable
    interPattern:        [4] CodeTable
    interlacedPattern:   [8] CodeTable
    lumaDc:              [2] CodeTable
    chromaDc:            [2] CodeTable
    motion:              [4] CodeTable
    oneFieldMotion:      [4] CodeTable
    twoFieldMotion:      [8] CodeTable
    mixedMode:           [8] CodeTable
    singleMode:          [8] CodeTable
    fourVectorMode:      [4] CodeTable
    frameMode:           [4] CodeTable
    fourBlocks:          [4] CodeTable
    twoBlocks:           [4] CodeTable
    macroblockTransform: [3] CodeTable
    blockTransform:      [3] CodeTable
    subblocks:           [3] CodeTable
    tile:                CodeTable
    coefficients:        [8] CoefficientTable
}

impl CodeTables
{
    mtd build()
        where ends .twoFieldMotion
        where ends .twoBlocks
        where ends .tile.nodes
        where ends .subblocks
        where ends .singleMode
        where ends .oneFieldMotion
        where ends .motion
        where ends .mixedMode
        where ends .macroblockTransform
        where ends .lumaDc
        where ends .intraPattern.nodes
        where ends .interlacedPattern
        where ends .interPattern
        where ends .frameMode
        where ends .fourVectorMode
        where ends .fourBlocks
        where ends .coefficients
        where ends .chromaDc
        where ends .blockTransform
    {
        .intraPattern.build(IntraPatternSizes, IntraPatternCodes)
        .tile.build(TileSizes, TileCodes)
        for ref table, index in .interPattern
        {
            table.build(InterPatternSizes[index], InterPatternCodes[index])
        }

        for ref table, index in .interlacedPattern
        {
            table.build(InterlacedPatternSizes[index], InterlacedPatternCodes[index])
        }

        for ref table, index in .lumaDc
        {
            table.build(LumaDcSizes[index], LumaDcCodes[index])
        }

        for ref table, index in .chromaDc
        {
            table.build(ChromaDcSizes[index], ChromaDcCodes[index])
        }

        for ref table, index in .motion
        {
            table.build(MotionSizes[index], MotionCodes[index])
        }

        for ref table, index in .oneFieldMotion
        {
            table.build(OneFieldMotionSizes[index], OneFieldMotionCodes[index])
        }

        for ref table, index in .twoFieldMotion
        {
            table.build(TwoFieldMotionSizes[index], TwoFieldMotionCodes[index])
        }

        for ref table, index in .mixedMode
        {
            table.build(MixedModeSizes[index], MixedModeCodes[index])
        }

        for ref table, index in .singleMode
        {
            table.build(SingleModeSizes[index], SingleModeCodes[index])
        }

        for ref table, index in .fourVectorMode
        {
            table.build(FourVectorFrameModeSizes[index], FourVectorFrameModeCodes[index])
        }

        for ref table, index in .frameMode
        {
            table.build(FrameModeSizes[index], FrameModeCodes[index])
        }

        for ref table, index in .fourBlocks
        {
            table.build(FourBlockPatternSizes[index], FourBlockPatternCodes[index])
        }

        for ref table, index in .twoBlocks
        {
            table.build(TwoBlockPatternSizes[index], TwoBlockPatternCodes[index])
        }

        for ref table, index in .macroblockTransform
        {
            table.build(MacroblockTransformSizes[index], MacroblockTransformCodes[index])
        }

        for ref table, index in .blockTransform
        {
            table.build(BlockTransformSizes[index], BlockTransformCodes[index])
        }

        for ref table, index in .subblocks
        {
            table.build(SubblockPatternSizes[index], SubblockPatternCodes[index])
        }

        .coefficients[SetHighRate].build(HighRateIntraSizes, HighRateIntraCodes, HighRateIntraRuns, HighRateIntraLevels, HighRateIntraLast)
        .coefficients[SetHighMotion].build(HighMotionIntraSizes, HighMotionIntraCodes, HighMotionIntraRuns, HighMotionIntraLevels, HighMotionIntraLast)
        .coefficients[SetMidRate].build(MidRateIntraSizes, MidRateIntraCodes, MidRateIntraRuns, MidRateIntraLevels, MidRateIntraLast)
        .coefficients[SetLowMotion].build(LowMotionIntraSizes, LowMotionIntraCodes, LowMotionIntraRuns, LowMotionIntraLevels, LowMotionIntraLast)
        .coefficients[SetHighRate + InterSets].build(HighRateInterSizes, HighRateInterCodes, HighRateInterRuns, HighRateInterLevels, HighRateInterLast)
        .coefficients[SetHighMotion + InterSets].build(HighMotionInterSizes, HighMotionInterCodes, HighMotionInterRuns, HighMotionInterLevels, HighMotionInterLast)
        .coefficients[SetMidRate + InterSets].build(MidRateInterSizes, MidRateInterCodes, MidRateInterRuns, MidRateInterLevels, MidRateInterLast)
        .coefficients[SetLowMotion + InterSets].build(LowMotionInterSizes, LowMotionInterCodes, LowMotionInterRuns, LowMotionInterLevels, LowMotionInterLast)
    }
}
