#global #[Swag.StrictSafety]
//! Format: VC-1 (SMPTE ST 421) decoder component.
//! Supported: The coefficients of intra and inter blocks, the prediction of the intra ones, and their four transform sizes.
//! Not supported: This file does not read the modes of macroblocks.
//! Role: This file owns the way from the bits of one block to its samples.
//
#global namespace Vc1
#global internal

using Core, Core.Errors

using Mpeg2

// What one intra block leaves for the ones that predict from it.
struct BlockState
{
    dc:     s16         // Quantized values, after prediction.
    row:    [7] s16     // Of the first row, without the first one.
    column: [7] s16
}

// A neighbour of an intra block that is one too.
private struct IntraNeighbour
{
    #[Swag.View]
    state: maybe *const BlockState
    #[Swag.View]
    macro: maybe *const Macroblock
}

private const TransformSizes = [[8_u64, 8], [8_u64, 4], [4_u64, 8], [4_u64, 4]]

// Position of the first coefficient of a scan that a block of four columns uses, in rows of eight.
#[Swag.Inline]
private func widePosition(position: u32)->u32 => ((position & ~3_u32) << 1) + (position & 3)

private func dcStep(quantizer: u32)->s32
{
    const LastFixed = 4_u32
    if quantizer <= LastFixed
    {
        return quantizer <= 2 ? cast(s32, quantizer) * 2 : 8
    }

    return cast(s32, quantizer / 2 + 6)
}

// Expresses a value quantized with one step in another step, section 8.1.3.7.
private func rescale(value, from, target: s32)->s32
{
    const One = 1_s32 << 18
    return cast(s32, ((cast(s64, Math.clamp(value * from, -2048, 2047)) * ((One + target / 2) / target)) + One / 2) >> 18)
}

impl SliceDecoder
{
    private mtd const neighbour(left, up: s32, block: u32)->IntraNeighbour
        where result from .states or .macroblocks
    {
        let column = .column - left
        let row    = .row - up
        if column < 0 or row < .firstRow
        {
            return {}
        }

        let macro = ref .macroblocks[cast(u64, row * .columns + column)]
        if not (macro.intra & (1_u8 << block))
        {
            return {}
        }

        return {ref .states[cast(u64, ((row & 1) * .columns + column) * 6) + block], macro}
    }

    #[Swag.Inline]
    private mtd state(block: u32)->*BlockState
        where result from .states
        => ref .states[cast(u64, ((.row & 1) * .columns + .column) * 6) + block]

    // Returns the neighbours of a block above, above to the left, and to the left.
    private mtd const neighbours(block: u32)->[3] IntraNeighbour
        where result from .states or .macroblocks
    {
        switch block
        {
        case 0:  return [.neighbour(0, 1, 2), .neighbour(1, 1, 3), .neighbour(1, 0, 1)]
        case 1:  return [.neighbour(0, 1, 3), .neighbour(0, 1, 2), .neighbour(0, 0, 0)]
        case 2:  return [.neighbour(0, 0, 0), .neighbour(1, 0, 1), .neighbour(1, 0, 3)]
        case 3:  return [.neighbour(0, 0, 1), .neighbour(0, 0, 0), .neighbour(0, 0, 2)]
        default: return [.neighbour(0, 1, block), .neighbour(1, 1, block), .neighbour(1, 0, block)]
        }
    }

    // Reports whether an intra block has a neighbour it can predict coefficients from.
    mtd const hasPredictor(block: u32)->bool
    {
        let near = .neighbours(block)
        return near[0].state != null or near[2].state != null
    }

    private mtd const neighbourDc(near: IntraNeighbour, step: s32)->s32
    {
        let state = near.state
        if not state
        {
            return 0
        }

        let from = dcStep(near.macro!.quantizer)
        return from == step ? state.dc : rescale(state.dc, from, step)
    }

    // Reads the difference of the first coefficient, figure 37.
    private mtd readDc(block: u32)->s32 fail
    {
        const Escape = 119
        let table = block < 4 ? ref .tables.lumaDc[.header.dcTable] : ref .tables.chromaDc[.header.dcTable]
        var value = table.read(ref .bits)
        if value < 0
        {
            fail InvalidFormatError{"VC-1 block has an invalid first coefficient"}
        }

        if not value
        {
            return 0
        }

        let quantizer = .macro.quantizer
        if value == Escape
        {
            value = cast(s32, .bits.read(quantizer == 1 ? 10 : (quantizer == 2 ? 9 : 8)))
        }
        else if quantizer == 1
        {
            value = value * 4 + cast(s32, .bits.read(2)) - 3
        }
        else if quantizer == 2
        {
            value = value * 2 + cast(s32, .bits.read(1)) - 1
        }

        return .bits.flag() ? -value : value
    }

    // Decodes one intra block and puts its samples in place.
    mtd decodeIntraBlock(block: u32, isCoded, predicts: bool) fail
    {
        let difference = try .readDc(block)
        let near       = .neighbours(block)
        let step       = dcStep(.macro.quantizer)
        var above      = .neighbourDc(near[0], step)
        var corner     = .neighbourDc(near[1], step)
        var left       = .neighbourDc(near[2], step)
        var hasAbove   = near[0].state != null
        var hasLeft    = near[2].state != null
        let isAlone    = not hasAbove and not hasLeft
        if .header.isIntra() and .sequence.profile != .Advanced
        {
            // Section 8.1.3.3 gives the blocks outside such a picture a value of their own.
            let outside = .header.overlaps ? 0_s32 : (1024 + (step >> 1)) / step
            above    = hasAbove ? above : outside
            left     = hasLeft ? left : outside
            corner   = near[1].state != null ? corner : outside
            hasAbove = true
            hasLeft  = true
        }

        // Without a neighbour the direction only chooses a scan, and an interlaced frame has none then.
        let isFromLeft = isAlone or (hasLeft and (not hasAbove or Math.abs(corner - above) <= Math.abs(corner - left)))
        let isDirected = predicts and (not isAlone or .header.coding != .Frame)
        let predictor  = isFromLeft ? left : above
        Slice.clear(.block)
        let state = .state(block)
        state.dc = cast(s16, Math.clamp(predictor + difference, Swag.S16.Min, Swag.S16.Max))
        if isCoded
        {
            var scan: [..] const u8 = NormalScan
            if .header.coding != .Progressive
            {
                scan = Interlaced8x8Scan
            }
            else if not .header.isIntra()
            {
                scan = Inter8x8Scan
            }

            if isDirected and (.header.isIntra() or .header.coding == .Frame)
            {
                scan = isFromLeft ? VerticalScan : HorizontalScan
            }
            else if .header.isIntra() and .header.coding == .Field
            {
                scan = NormalScan
            }

            let set = block < 4 ? .header.lumaSet : .header.chromaSet
            try .readLevels(ref .tables.coefficients[set], scan, 1, 64, false)
        }

        if predicts and not isAlone
        {
            if let source = near[isFromLeft ? 2 : 0].state
            {
                let from = near[isFromLeft ? 2 : 0].macro!.step - 1
                let own  = .macro.step - 1
                for index in 7_u64
                {
                    let level = isFromLeft ? source.column[index] : source.row[index]
                    let at    = isFromLeft ? (index + 1) * 8 : index + 1
                    .block[at] += cast(s16, from == own ? level : rescale(level, from, own))
                }
            }
        }

        for index in 7_u64
        {
            state.row[index]    = .block[index + 1]
            state.column[index] = .block[(index + 1) * 8]
        }

        if isCoded or predicts
        {
            .dequantize()
            .block[0] = cast(s16, Math.clamp(state.dc * step, Swag.S16.Min, Swag.S16.Max))
            inverse(.block, 8, 8)
        }
        else
        {
            .block[0] = cast(s16, Math.clamp(state.dc * step, Swag.S16.Min, Swag.S16.Max))
            inverseFlat(.block)
        }

        .placeIntraBlock(block)
    }

    // Multiplies the coefficients by their quantizer, section 8.1.3.8.
    private mtd dequantize()
    {
        let step  = Math.Simd.splatWide(cast(s32, .macro.step))
        let extra = Math.Simd.splat(.header.isUniform ? 0_s16 : cast(s16, .macro.quantizer))
        let zero  = Math.Simd.splat(0_s16)
        for row in 8_u64
        {
            let levels = Slice.loadAt!{Math.Simd.S16x8}(.block, row * 8)
            let values = Math.Simd.packSigned(Math.Simd.widen(levels) * step)
            let above  = Math.Simd.select(levels > zero, extra, zero)
            let below  = Math.Simd.select(levels < zero, extra, zero)
            Slice.storeAt(.block, row * 8, Math.Simd.subSaturating(Math.Simd.addSaturating(values, above), below))
        }
    }

    // Reads coefficients in the order of `scan` until the one that states it is the last.
    // `dequantizes` tells to multiply each by its quantizer at once.
    private mtd readLevels(table: *const CoefficientTable, scan: [..] const u8, first, count: u32, dequantizes: bool, isNarrow = false) fail
    {
        let step  = cast(s32, .macro.step)
        let extra = .header.isUniform ? 0_s32 : cast(s32, .macro.quantizer)
        var at    = first
        for
        {
            let event = table.codes.read(ref .bits)
            if event < 0
            {
                fail InvalidFormatError{"VC-1 block has an invalid coefficient code"}
            }

            var run    = cast(u32, event) & EventRunMask
            var level  = (event >> EventLevelShift) & 0x3F
            var isLast = cast(u32, event) & EventLast != 0
            if cast(u32, event) & EventEscape
            {
                let escaped = try .readEscape(table)
                run    = escaped.run
                level  = escaped.level
                isLast = escaped.isLast
            }

            if .bits.flag()
            {
                level = -level
            }

            // The fixed codes state the sign before the level.
            if .fixedLevelSize
            {
                level = level < 0 ? -cast(s32, .bits.read(.fixedLevelSize)) : cast(s32, .bits.read(.fixedLevelSize))
                .fixedLevelSize = 0
            }

            at += run
            if at >= count
            {
                fail InvalidFormatError{"VC-1 block has too many coefficients"}
            }

            let position = isNarrow ? widePosition(scan[at]) : cast(u32, scan[at])
            if dequantizes and level
            {
                level = level * step + (level > 0 ? extra : -extra)
            }

            .block[position] = cast(s16, Math.clamp(level, Swag.S16.Min, Swag.S16.Max))
            at += 1
            if isLast
            {
                return
            }
        }
    }

    // Reads a coefficient that has no code of its own, up to its sign, table 58 and figure 41.
    private mtd readEscape(table: *const CoefficientTable)->struct {run: u32, level: s32, isLast: bool} fail
    {
        let isLevel = .bits.flag()
        if not isLevel and not .bits.flag()
        {
            let isLast = .bits.flag()
            if not .levelSize
            {
                .readEscapeSizes()
            }

            let run = .bits.read(.runSize)
            .fixedLevelSize = .levelSize
            return {run, 1, isLast}
        }

        let event = table.codes.read(ref .bits)
        if event < 0 or cast(u32, event) & EventEscape
        {
            fail InvalidFormatError{"VC-1 block has an invalid coefficient code"}
        }

        let run    = cast(u32, event) & EventRunMask
        let level  = (event >> EventLevelShift) & 0x3F
        let isLast = cast(u32, event) & EventLast != 0
        let last   = isLast ? 1_u64 : 0_u64
        if isLevel
        {
            return {run, level + table.levelDeltas[last, run], isLast}
        }

        return {run + table.runDeltas[last, level] + 1, level, isLast}
    }

    // Tables 59, 60 and 61.
    private mtd readEscapeSizes()
    {
        const LastConservative = 7
        if .header.quantizer <= LastConservative or .header.altEdges or .header.eachQuantizer
        {
            .levelSize = .bits.read(3)
            if not .levelSize
            {
                .levelSize = .bits.read(2) + 8
            }
        }
        else
        {
            .levelSize = readZeros(ref .bits, 6) + 2
        }

        .runSize = .bits.read(2) + 3
    }

    // Decodes the differences of one inter block and adds them to its prediction.
    mtd decodeInterBlock(block: u32) fail
    {
        const TransformOf = [Transform8x8, Transform8x4, Transform8x4, Transform8x4, Transform4x8, Transform4x8, Transform4x8, Transform4x4]
        const PartsOf     = [1_u32, 2, 1, 3, 2, 1, 3, 0]
        let set       = .quantizerClass()
        var transform = .header.transform
        var parts     = 0_u32
        if .header.fixedTransform
        {
            parts = transform == Transform8x8 ? 1 : 0
        }
        else
        {
            var choice = .transformChoice & 7
            if .transformChoice < 8 and not .isFirstBlock
            {
                let entry = .tables.blockTransform[set].read(ref .bits)
                if entry < 0
                {
                    fail InvalidFormatError{"VC-1 block has an invalid transform"}
                }

                choice = cast(u32, entry)
            }

            transform = TransformOf[choice]
            parts     = PartsOf[choice]
            if .transformChoice >= 8 and not .isFirstBlock and transform != Transform8x8
            {
                parts = 0
            }
        }

        .isFirstBlock = false
        if not parts
        {
            if transform == Transform4x4
            {
                let entry = .tables.subblocks[set].read(ref .bits)
                if entry <= 0
                {
                    fail InvalidFormatError{"VC-1 block has an invalid set of coded parts"}
                }

                // The first part stands in the highest bit.
                let coded = cast(u32, entry)
                parts = (coded >> 3) | ((coded >> 1) & 2) | ((coded << 1) & 4) | ((coded << 3) & 8)
            }
            else
            {
                parts = .bits.flag() ? (.bits.flag() ? 1_u32 : 2_u32) : 3_u32
            }
        }

        let isAdvanced         = .sequence.profile == .Advanced ? 1_u64 : 0_u64
        let isProgressive      = .header.coding == .Progressive
        var scan: [..] const u8 = isProgressive ? Inter8x8Scan : Interlaced8x8Scan
        var count              = 64_u32
        switch transform
        {
        case Transform8x4:
            count = 32
            scan  = isProgressive ? Inter8x4Scans[isAdvanced] : Interlaced8x4Scan

        case Transform4x8:
            count = 32
            scan  = isProgressive ? Inter4x8Scans[isAdvanced] : Interlaced4x8Scan

        case Transform4x4:
            count = 16
            scan  = isProgressive ? Inter4x4Scan : Interlaced4x4Scan

        default:
            break
        }

        let width    = TransformSizes[transform][0]
        let height   = TransformSizes[transform][1]
        let place    = .placeOf(block)
        let isNarrow = width == 4
        for part in 4_u32 where parts & (1_u32 << part)
        {
            Slice.clear(.block)
            try .readLevels(ref .tables.coefficients[.header.chromaSet], scan, 0, count, true, isNarrow)
            inverse(.block, width, height)
            let x = isNarrow ? cast(u64, part & 1) * 4 : 0
            let y = transform == Transform4x4 ? cast(u64, part >> 1) * 4 : (transform == Transform8x4 ? cast(u64, part) * 4 : 0)
            addDifferences(.targets[place.plane][place.at + y * place.stride + x to], place.stride, .block, width, height)
        }

        // The loop filter asks which quarters have differences.
        const Quarters = [[0_u8, 15, 15, 15], [0_u8, 3, 12, 15], [0_u8, 5, 10, 15]]
        .macro.transforms[block] = transform
        .macro.coded[block]      = transform == Transform4x4 ? cast(u8, parts) : Quarters[transform][parts]
    }

    // Returns the tables that the quantizer of the picture selects, sections 7.1.3.11 and 7.1.4.16.
    mtd const quantizerClass()->u64 => .header.quantizer < 5 ? 0_u64 : (.header.quantizer < 13 ? 1_u64 : 2_u64)

    // Reads TTMB when the macroblock has one.
    mtd readTransform() fail
    {
        .isFirstBlock = true
        if .header.fixedTransform
        {
            return
        }

        let entry = .tables.macroblockTransform[.quantizerClass()].read(ref .bits)
        if entry < 0
        {
            fail InvalidFormatError{"VC-1 macroblock has an invalid transform"}
        }

        .transformChoice = cast(u32, entry)
    }

    // Returns where the samples of a block stand.
    #[Swag.Inline]
    private mtd const placeOf(block: u32)->struct {plane, at, stride: u64}
    {
        if block >= 4
        {
            let plane  = cast(u64, block - 3)
            let stride = .strides[plane]
            return {plane, cast(u64, .row) * 8 * stride + cast(u64, .column) * 8, stride}
        }

        let stride = .strides[0]
        let start  = cast(u64, .row) * 16 * stride + cast(u64, .column) * 16 + (block & 1) * 8
        if .macro.isFieldTransform
        {
            return {0, start + (block >> 1) * stride, stride * 2}
        }

        return {0, start + (block >> 1) * 8 * stride, stride}
    }

    private mtd placeIntraBlock(block: u32)
    {
        if .smooths
        {
            let plane   = block < 4 ? 0_u64 : cast(u64, block - 3)
            let size    = plane ? 8_u64 : 16_u64
            let isSplit = .macro.isFieldTransform and not plane
            let stride  = .frame.stride(plane)
            var target  = cast(u64, .row) * size * stride + cast(u64, .column) * size
            var step    = stride
            if not plane
            {
                target += (block & 1) * 8 + (block >> 1) * (isSplit ? stride : stride * 8)
                step   = isSplit ? stride * 2 : stride
            }

            for row in 8_u64
            {
                let at = target + row * step
                Slice.copy(.differences[plane][at until at + 8], .block[row * 8 until row * 8 + 8])
            }

            return
        }

        let place     = .placeOf(block)
        let isShifted = .header.isIntra() and .sequence.profile != .Advanced
        storeSamples(.targets[place.plane][place.at to], place.stride, .block, 8, isShifted ? 0 : 128)
    }
}
